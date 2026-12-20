// ReChordLibrary — Atomic local audio metadata tag reader & crash-safe writer (FLAC Vorbis Comment & MP3 ID3v2).
// Writes to a sibling temporary file and atomically swaps via `replaceItemAt` so lossy/lossless files never corrupt.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import AVFoundation
import Foundation

public struct AudioTagPayload: Sendable, Equatable {
    public var title: String
    public var artist: String
    public var album: String
    public var year: String
    public var trackNumber: String

    public init(
        title: String = "",
        artist: String = "",
        album: String = "",
        year: String = "",
        trackNumber: String = ""
    ) {
        self.title = title
        self.artist = artist
        self.album = album
        self.year = year
        self.trackNumber = trackNumber
    }
}

public enum AudioTagEditorError: Error, Sendable {
    case unsupportedFormat(String)
    case malformedContainer(String)
    case ioFailed(String)
}

public enum AudioTagEditor {

    /// Reads tags from a local FLAC, MP3, or AVFoundation-supported audio file.
    public static func readTags(from url: URL) async throws -> AudioTagPayload {
        let ext = url.pathExtension.lowercased()
        if ext == "flac" {
            let data = try Data(contentsOf: url)
            return try readFlacVorbisComments(data)
        }
        if ext == "mp3" {
            let data = try Data(contentsOf: url)
            if let id3 = readID3v2Tags(data) {
                return id3
            }
        }
        return await readViaAVAsset(url: url)
    }

    /// Atomically updates tags in-place for FLAC (Vorbis Comment) and MP3 (ID3v2.3).
    public static func writeTags(_ tags: AudioTagPayload, to url: URL) throws {
        let ext = url.pathExtension.lowercased()
        let original = try Data(contentsOf: url)
        let updated: Data
        switch ext {
        case "flac":
            updated = try rewriteFlacVorbisComments(original, tags: tags)
        case "mp3":
            updated = rewriteID3v23(original, tags: tags)
        default:
            throw AudioTagEditorError.unsupportedFormat(ext)
        }

        let tempURL = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).rechord-tmp-\(UUID().uuidString)")
        do {
            try updated.write(to: tempURL, options: .atomic)
            _ = try FileManager.default.replaceItemAt(url, withItemAt: tempURL)
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            throw AudioTagEditorError.ioFailed(error.localizedDescription)
        }
    }

    // MARK: - FLAC VORBIS_COMMENT (RFC 9639)

    public static func readFlacVorbisComments(_ data: Data) throws -> AudioTagPayload {
        guard data.count >= 8, String(data: data[0..<4], encoding: .ascii) == "fLaC" else {
            throw AudioTagEditorError.malformedContainer("Missing fLaC signature.")
        }
        var offset = 4
        while offset + 4 <= data.count {
            let headerByte = data[offset]
            let isLast = (headerByte & 0x80) != 0
            let blockType = headerByte & 0x7F
            let blockLen = (Int(data[offset + 1]) << 16) | (Int(data[offset + 2]) << 8) | Int(data[offset + 3])
            offset += 4
            guard offset + blockLen <= data.count else {
                throw AudioTagEditorError.malformedContainer("Truncated FLAC metadata block.")
            }
            if blockType == 4 { // VORBIS_COMMENT
                return parseVorbisCommentBlock(data[offset..<(offset + blockLen)])
            }
            offset += blockLen
            if isLast { break }
        }
        return AudioTagPayload()
    }

    public static func rewriteFlacVorbisComments(_ data: Data, tags: AudioTagPayload) throws -> Data {
        guard data.count >= 8, String(data: data[0..<4], encoding: .ascii) == "fLaC" else {
            throw AudioTagEditorError.malformedContainer("Missing fLaC signature.")
        }

        struct Block {
            let type: UInt8
            let payload: Data
        }

        var blocks: [Block] = []
        var offset = 4
        var audioStartOffset = data.count

        while offset + 4 <= data.count {
            let headerByte = data[offset]
            let isLast = (headerByte & 0x80) != 0
            let blockType = headerByte & 0x7F
            let blockLen = (Int(data[offset + 1]) << 16) | (Int(data[offset + 2]) << 8) | Int(data[offset + 3])
            offset += 4
            guard offset + blockLen <= data.count else {
                throw AudioTagEditorError.malformedContainer("Truncated FLAC metadata block.")
            }
            let payload = Data(data[offset..<(offset + blockLen)])
            if blockType != 4 { // Replace existing VORBIS_COMMENT
                blocks.append(Block(type: blockType, payload: payload))
            }
            offset += blockLen
            if isLast {
                audioStartOffset = offset
                break
            }
        }

        let newVorbis = buildVorbisCommentBlock(tags: tags)
        // Insert VORBIS_COMMENT right after STREAMINFO (index 1 if present)
        let insertIdx = blocks.isEmpty ? 0 : 1
        blocks.insert(Block(type: 4, payload: newVorbis), at: insertIdx)

        var output = Data("fLaC".utf8)
        for (idx, blk) in blocks.enumerated() {
            let isLast = (idx == blocks.count - 1)
            let len = blk.payload.count
            guard len <= 0xFFFFFF else {
                throw AudioTagEditorError.malformedContainer("Metadata block exceeds 16 MB FLAC limit.")
            }
            output.append(blk.type | (isLast ? 0x80 : 0x00))
            output.append(UInt8((len >> 16) & 0xFF))
            output.append(UInt8((len >> 8) & 0xFF))
            output.append(UInt8(len & 0xFF))
            output.append(blk.payload)
        }
        // Preserve compressed audio frames bit-identically
        if audioStartOffset < data.count {
            output.append(data[audioStartOffset..<data.count])
        }
        return output
    }

    private static func parseVorbisCommentBlock(_ slice: Data) -> AudioTagPayload {
        let bytes = Array(slice)
        var pos = 0
        guard pos + 4 <= bytes.count else { return AudioTagPayload() }
        let vendorLen = Int(readUInt32LE(bytes, at: pos))
        pos += 4 + vendorLen
        guard pos + 4 <= bytes.count else { return AudioTagPayload() }
        let count = Int(readUInt32LE(bytes, at: pos))
        pos += 4

        var result = AudioTagPayload()
        for _ in 0..<min(count, 512) {
            guard pos + 4 <= bytes.count else { break }
            let len = Int(readUInt32LE(bytes, at: pos))
            pos += 4
            guard pos + len <= bytes.count else { break }
            let comment = String(bytes: bytes[pos..<(pos + len)], encoding: .utf8) ?? ""
            pos += len
            guard let eq = comment.firstIndex(of: "=") else { continue }
            let key = comment[..<eq].uppercased()
            let val = String(comment[comment.index(after: eq)...])
            switch key {
            case "TITLE": result.title = val
            case "ARTIST": result.artist = val
            case "ALBUM": result.album = val
            case "DATE", "YEAR": if result.year.isEmpty { result.year = val }
            case "TRACKNUMBER": result.trackNumber = val
            default: break
            }
        }
        return result
    }

    private static func buildVorbisCommentBlock(tags: AudioTagPayload) -> Data {
        var data = Data()
        let vendor = Data("ReChord iOS".utf8)
        appendUInt32LE(&data, UInt32(vendor.count))
        data.append(vendor)

        var comments: [String] = []
        if !tags.title.isEmpty { comments.append("TITLE=\(tags.title)") }
        if !tags.artist.isEmpty { comments.append("ARTIST=\(tags.artist)") }
        if !tags.album.isEmpty { comments.append("ALBUM=\(tags.album)") }
        if !tags.year.isEmpty { comments.append("DATE=\(tags.year)") }
        if !tags.trackNumber.isEmpty { comments.append("TRACKNUMBER=\(tags.trackNumber)") }

        appendUInt32LE(&data, UInt32(comments.count))
        for c in comments {
            let utf8 = Data(c.utf8)
            appendUInt32LE(&data, UInt32(utf8.count))
            data.append(utf8)
        }
        return data
    }

    // MARK: - MP3 ID3v2.3 / v2.4

    public static func readID3v2Tags(_ data: Data) -> AudioTagPayload? {
        guard data.count >= 10, String(data: data[0..<3], encoding: .ascii) == "ID3" else {
            return nil
        }
        let version = data[3]
        let tagSize = decodeSynchsafe(data[6], data[7], data[8], data[9])
        let end = min(data.count, 10 + tagSize)
        var offset = 10
        var result = AudioTagPayload()

        while offset + 10 <= end {
            let frameId = String(data: data[offset..<(offset + 4)], encoding: .ascii) ?? ""
            if frameId.trimmingCharacters(in: .controlCharacters).isEmpty { break }
            let frameSize: Int
            if version == 4 {
                frameSize = decodeSynchsafe(data[offset + 4], data[offset + 5], data[offset + 6], data[offset + 7])
            } else {
                frameSize = (Int(data[offset + 4]) << 24) | (Int(data[offset + 5]) << 16)
                    | (Int(data[offset + 6]) << 8) | Int(data[offset + 7])
            }
            offset += 10
            guard frameSize > 0, offset + frameSize <= end else { break }
            let frameData = data[offset..<(offset + frameSize)]
            offset += frameSize

            if let text = decodeID3TextFrame(frameData) {
                switch frameId {
                case "TIT2": result.title = text
                case "TPE1": result.artist = text
                case "TALB": result.album = text
                case "TYER", "TDRC": if result.year.isEmpty { result.year = text }
                case "TRCK": result.trackNumber = text
                default: break
                }
            }
        }
        return result
    }

    public static func rewriteID3v23(_ data: Data, tags: AudioTagPayload) -> Data {
        var audioOffset = 0
        if data.count >= 10, String(data: data[0..<3], encoding: .ascii) == "ID3" {
            let tagSize = decodeSynchsafe(data[6], data[7], data[8], data[9])
            audioOffset = min(data.count, 10 + tagSize)
        }

        var frames = Data()
        let pairs: [(String, String)] = [
            ("TIT2", tags.title),
            ("TPE1", tags.artist),
            ("TALB", tags.album),
            ("TDRC", tags.year),
            ("TRCK", tags.trackNumber),
        ]
        for (id, value) in pairs where !value.isEmpty {
            let payload = Data([0x03]) + Data(value.utf8) // UTF-8 encoding byte (ID3v2.4)
            frames.append(Data(id.utf8))
            frames.append(contentsOf: encodeSynchsafe(payload.count))
            frames.append(contentsOf: [0x00, 0x00])
            frames.append(payload)
        }

        var output = Data("ID3".utf8)
        output.append(contentsOf: [0x04, 0x00, 0x00]) // ID3v2.4.0, no flags
        output.append(contentsOf: encodeSynchsafe(frames.count))
        output.append(frames)
        if audioOffset < data.count {
            output.append(data[audioOffset..<data.count])
        }
        return output
    }

    private static func decodeID3TextFrame(_ slice: Data) -> String? {
        guard let first = slice.first else { return nil }
        let body = slice.dropFirst()
        let str: String?
        switch first {
        case 0x00: str = String(data: body, encoding: .isoLatin1)
        case 0x01: str = String(data: body, encoding: .utf16)
        case 0x02: str = String(data: body, encoding: .utf16BigEndian)
        case 0x03: str = String(data: body, encoding: .utf8)
        default: str = String(data: body, encoding: .utf8)
        }
        return str?.trimmingCharacters(in: CharacterSet(charactersIn: "\0").union(.whitespacesAndNewlines))
    }

    private static func decodeSynchsafe(_ b0: UInt8, _ b1: UInt8, _ b2: UInt8, _ b3: UInt8) -> Int {
        (Int(b0 & 0x7F) << 21) | (Int(b1 & 0x7F) << 14) | (Int(b2 & 0x7F) << 7) | Int(b3 & 0x7F)
    }

    private static func encodeSynchsafe(_ value: Int) -> [UInt8] {
        [
            UInt8((value >> 21) & 0x7F),
            UInt8((value >> 14) & 0x7F),
            UInt8((value >> 7) & 0x7F),
            UInt8(value & 0x7F),
        ]
    }

    private static func readUInt32LE(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    private static func appendUInt32LE(_ data: inout Data, _ value: UInt32) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 24) & 0xFF))
    }

    private static func readViaAVAsset(url: URL) async -> AudioTagPayload {
        let asset = AVURLAsset(url: url)
        var payload = AudioTagPayload()
        guard let items = try? await asset.load(.commonMetadata) else { return payload }
        for item in items {
            guard let key = item.commonKey,
                  let val = try? await item.load(.stringValue) else { continue }
            switch key {
            case .commonKeyTitle: payload.title = val
            case .commonKeyArtist: payload.artist = val
            case .commonKeyAlbumName: payload.album = val
            case .commonKeyCreationDate: payload.year = val
            default: break
            }
        }
        return payload
    }
}
