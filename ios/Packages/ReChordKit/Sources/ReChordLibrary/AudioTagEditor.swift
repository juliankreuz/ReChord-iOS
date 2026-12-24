// ReChordLibrary — Atomic local audio metadata tag reader & crash-safe streaming writer
// (FLAC Vorbis Comment & MP3 ID3v2.3/v2.4).
// Preserves all unmanaged frames/comments (including embedded APIC artwork and ReplayGain),
// streams audio payloads in fixed chunks, validates read-back before atomic swap, and refuses
// writes to CUE-split backing images.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import AVFoundation
import Foundation
import ImageIO
import ReChordCore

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

public enum AudioTagEditorError: Error, Sendable, LocalizedError {
    case unsupportedFormat(String)
    case malformedContainer(String)
    case ioFailed(String)
    case cueSplitTrackUnsupported
    case readBackVerificationFailed(String)
    case sourceModifiedConcurrently

    public var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let ext):
            return "Tag editing is not supported for .\(ext) files."
        case .malformedContainer(let msg):
            return "Audio container header is malformed: \(msg)"
        case .ioFailed(let msg):
            return "File I/O error: \(msg)"
        case .cueSplitTrackUnsupported:
            return "CUE-split tracks share a single album image file and cannot be edited individually."
        case .readBackVerificationFailed(let msg):
            return "Tag verification failed before saving: \(msg)"
        case .sourceModifiedConcurrently:
            return "The audio file was modified while saving tags. Please try again."
        }
    }
}

public enum AudioTagEditor {
    private static let streamChunkBytes = 256 * 1024
    private static let maxHeaderBufferBytes = 64 * 1024 * 1024 // 64 MiB safety cap for embedded cover art headers
    private static let managedVorbisKeys: Set<String> = ["TITLE", "ARTIST", "ALBUM", "DATE", "YEAR", "TRACKNUMBER"]
    private static let managedID3FrameIDs: Set<String> = ["TIT2", "TPE1", "TALB", "TYER", "TDRC", "TRCK"]

    /// Returns true if the file's extension supports lossless in-place tag editing.
    public static func canWrite(url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return ext == "flac" || ext == "mp3"
    }

    /// Returns true if the given song is a standalone local FLAC/MP3 (never a CUE-split track).
    public static func canEditTags(for song: Song) -> Bool {
        guard !song.isCueSplitTrack, let url = song.localURL else { return false }
        return canWrite(url: url)
    }

    /// Reads tags off the main thread from a local FLAC, MP3, or AVFoundation-supported audio file.
    /// Streams only the metadata header for FLAC/MP3 rather than loading the entire audio file into RAM.
    public static func readTags(from url: URL) async throws -> AudioTagPayload {
        let ext = url.pathExtension.lowercased()
        if ext == "flac" {
            return try await Task.detached(priority: .userInitiated) {
                let (header, _) = try readFlacHeaderSection(from: url)
                return try readFlacVorbisComments(header)
            }.value
        }
        if ext == "mp3" {
            let id3: AudioTagPayload? = try await Task.detached(priority: .userInitiated) {
                let (header, _) = try readID3HeaderSection(from: url)
                guard !header.isEmpty else { return nil }
                return readID3v2Tags(header)
            }.value
            if let id3 {
                return id3
            }
        }
        return await readViaAVAsset(url: url)
    }

    /// Atomically updates tags off the main thread for FLAC (Vorbis Comment) and MP3 (ID3v2.3/v2.4)
    /// using chunked streaming, read-back verification, and `replaceItemAt`.
    public static func writeTags(_ tags: AudioTagPayload, to url: URL, for song: Song? = nil) async throws {
        if let song, song.isCueSplitTrack {
            throw AudioTagEditorError.cueSplitTrackUnsupported
        }
        let ext = url.pathExtension.lowercased()
        guard canWrite(url: url) else {
            throw AudioTagEditorError.unsupportedFormat(ext)
        }
        let normalizedTags = AudioTagPayload(
            title: tags.title.trimmingCharacters(in: .whitespacesAndNewlines),
            artist: tags.artist.trimmingCharacters(in: .whitespacesAndNewlines),
            album: tags.album.trimmingCharacters(in: .whitespacesAndNewlines),
            year: tags.year.trimmingCharacters(in: .whitespacesAndNewlines),
            trackNumber: tags.trackNumber.trimmingCharacters(in: .whitespacesAndNewlines)
        )

        try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let initialAttrs: [FileAttributeKey: Any]
            do {
                initialAttrs = try fm.attributesOfItem(atPath: url.path)
            } catch {
                throw AudioTagEditorError.ioFailed(error.localizedDescription)
            }
            let initialSize = (initialAttrs[.size] as? NSNumber)?.uint64Value ?? 0
            let initialMtime = initialAttrs[.modificationDate] as? Date
            guard initialSize > 0 else {
                throw AudioTagEditorError.malformedContainer("Audio file is empty.")
            }

            let newHeader: Data
            let audioOffset: UInt64

            switch ext {
            case "flac":
                let (headerData, offset) = try readFlacHeaderSection(from: url)
                guard offset < initialSize else {
                    throw AudioTagEditorError.malformedContainer("FLAC file contains no audio frames.")
                }
                newHeader = try buildUpdatedFlacHeader(headerData, tags: normalizedTags)
                audioOffset = offset
            case "mp3":
                let (headerData, offset) = try readID3HeaderSection(from: url)
                guard offset < initialSize else {
                    throw AudioTagEditorError.malformedContainer("MP3 file contains no audio frames.")
                }
                newHeader = try buildUpdatedID3Header(headerData, tags: normalizedTags)
                audioOffset = offset
            default:
                throw AudioTagEditorError.unsupportedFormat(ext)
            }

            let expectedAudioBytes = initialSize - audioOffset
            let expectedFinalSize = UInt64(newHeader.count) + expectedAudioBytes

            let tempURL = url.deletingLastPathComponent()
                .appendingPathComponent(".\(url.lastPathComponent).rechord-tmp-\(UUID().uuidString)")
            var swapSucceeded = false
            defer {
                if !swapSucceeded {
                    try? fm.removeItem(at: tempURL)
                }
            }

            do {
                guard fm.createFile(atPath: tempURL.path, contents: nil) else {
                    throw AudioTagEditorError.ioFailed("Unable to create temporary file for atomic tag write.")
                }
                let outHandle = try FileHandle(forWritingTo: tempURL)
                let inHandle = try FileHandle(forReadingFrom: url)
                defer {
                    try? inHandle.close()
                    try? outHandle.close()
                }

                try outHandle.write(contentsOf: newHeader)
                try inHandle.seek(toOffset: audioOffset)

                var copiedBytes: UInt64 = 0
                while copiedBytes < expectedAudioBytes {
                    let remaining = expectedAudioBytes - copiedBytes
                    let toRead = Int(min(UInt64(streamChunkBytes), remaining))
                    guard let chunk = try inHandle.read(upToCount: toRead), !chunk.isEmpty else {
                        break
                    }
                    try outHandle.write(contentsOf: chunk)
                    copiedBytes += UInt64(chunk.count)
                }
                guard copiedBytes == expectedAudioBytes else {
                    throw AudioTagEditorError.readBackVerificationFailed("Copied audio payload length mismatch.")
                }
                try outHandle.synchronize()
            } catch let err as AudioTagEditorError {
                throw err
            } catch {
                throw AudioTagEditorError.ioFailed(error.localizedDescription)
            }

            // Read-back verification on tempURL BEFORE touching the original file.
            let tempAttrs = try? fm.attributesOfItem(atPath: tempURL.path)
            let actualTempSize = (tempAttrs?[.size] as? NSNumber)?.uint64Value ?? 0
            guard actualTempSize == expectedFinalSize else {
                throw AudioTagEditorError.readBackVerificationFailed("Output file size mismatch.")
            }

            switch ext {
            case "flac":
                let (verifyHeader, verifyAudioOffset) = try readFlacHeaderSection(from: tempURL)
                guard verifyAudioOffset == UInt64(newHeader.count) else {
                    throw AudioTagEditorError.readBackVerificationFailed("FLAC audio offset changed on read-back.")
                }
                let verifyTags = try readFlacVorbisComments(verifyHeader)
                guard verifyTags == normalizedTags else {
                    throw AudioTagEditorError.readBackVerificationFailed("FLAC tags did not match written payload.")
                }
            case "mp3":
                let (verifyHeader, verifyAudioOffset) = try readID3HeaderSection(from: tempURL)
                guard verifyAudioOffset == UInt64(newHeader.count) else {
                    throw AudioTagEditorError.readBackVerificationFailed("ID3 audio offset changed on read-back.")
                }
                guard let verifyTags = readID3v2Tags(verifyHeader), verifyTags == normalizedTags else {
                    throw AudioTagEditorError.readBackVerificationFailed("ID3 tags did not match written payload.")
                }
            default:
                break
            }

            // Confirm the source file still exists and was not concurrently modified while streaming.
            guard let currentAttrs = try? fm.attributesOfItem(atPath: url.path) else {
                throw AudioTagEditorError.sourceModifiedConcurrently
            }
            let currentSize = (currentAttrs[.size] as? NSNumber)?.uint64Value ?? 0
            let currentMtime = currentAttrs[.modificationDate] as? Date
            if currentSize != initialSize || currentMtime != initialMtime {
                throw AudioTagEditorError.sourceModifiedConcurrently
            }

            do {
                _ = try fm.replaceItemAt(url, withItemAt: tempURL)
                swapSucceeded = true
            } catch {
                throw AudioTagEditorError.ioFailed(error.localizedDescription)
            }
        }.value
    }

    /// Atomically embeds or replaces front-cover JPEG artwork off the main thread for standalone
    /// FLAC (`METADATA_BLOCK_PICTURE`, block type 6) and MP3 (`APIC` ID3v2.3/v2.4) files.
    /// Preserves all existing tags and unmanaged blocks/frames, verifies read-back before atomic swap,
    /// and refuses CUE-split tracks.
    public static func writeArtwork(_ jpegData: Data, to url: URL, for song: Song? = nil) async throws {
        if let song, song.isCueSplitTrack {
            throw AudioTagEditorError.cueSplitTrackUnsupported
        }
        let ext = url.pathExtension.lowercased()
        guard canWrite(url: url) else {
            throw AudioTagEditorError.unsupportedFormat(ext)
        }
        guard !jpegData.isEmpty else {
            throw AudioTagEditorError.malformedContainer("Artwork image data is empty.")
        }
        guard jpegData.count <= 15 * 1024 * 1024 else {
            throw AudioTagEditorError.malformedContainer("Artwork image exceeds 15 MiB limit.")
        }

        try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let initialAttrs: [FileAttributeKey: Any]
            do {
                initialAttrs = try fm.attributesOfItem(atPath: url.path)
            } catch {
                throw AudioTagEditorError.ioFailed(error.localizedDescription)
            }
            let initialSize = (initialAttrs[.size] as? NSNumber)?.uint64Value ?? 0
            let initialMtime = initialAttrs[.modificationDate] as? Date
            guard initialSize > 0 else {
                throw AudioTagEditorError.malformedContainer("Audio file is empty.")
            }

            let newHeader: Data
            let audioOffset: UInt64

            switch ext {
            case "flac":
                let (headerData, offset) = try readFlacHeaderSection(from: url)
                guard offset < initialSize else {
                    throw AudioTagEditorError.malformedContainer("FLAC file contains no audio frames.")
                }
                newHeader = try buildUpdatedFlacArtworkHeader(headerData, jpegData: jpegData)
                audioOffset = offset
            case "mp3":
                let (headerData, offset) = try readID3HeaderSection(from: url)
                guard offset < initialSize else {
                    throw AudioTagEditorError.malformedContainer("MP3 file contains no audio frames.")
                }
                newHeader = try buildUpdatedID3ArtworkHeader(headerData, jpegData: jpegData)
                audioOffset = offset
            default:
                throw AudioTagEditorError.unsupportedFormat(ext)
            }

            let expectedAudioBytes = initialSize - audioOffset
            let expectedFinalSize = UInt64(newHeader.count) + expectedAudioBytes

            let tempURL = url.deletingLastPathComponent()
                .appendingPathComponent(".\(url.lastPathComponent).rechord-art-tmp-\(UUID().uuidString)")
            var swapSucceeded = false
            defer {
                if !swapSucceeded {
                    try? fm.removeItem(at: tempURL)
                }
            }

            do {
                guard fm.createFile(atPath: tempURL.path, contents: nil) else {
                    throw AudioTagEditorError.ioFailed("Unable to create temporary file for atomic artwork write.")
                }
                let outHandle = try FileHandle(forWritingTo: tempURL)
                let inHandle = try FileHandle(forReadingFrom: url)
                defer {
                    try? inHandle.close()
                    try? outHandle.close()
                }

                try outHandle.write(contentsOf: newHeader)
                try inHandle.seek(toOffset: audioOffset)

                var copiedBytes: UInt64 = 0
                while copiedBytes < expectedAudioBytes {
                    let remaining = expectedAudioBytes - copiedBytes
                    let toRead = Int(min(UInt64(streamChunkBytes), remaining))
                    guard let chunk = try inHandle.read(upToCount: toRead), !chunk.isEmpty else {
                        break
                    }
                    try outHandle.write(contentsOf: chunk)
                    copiedBytes += UInt64(chunk.count)
                }
                guard copiedBytes == expectedAudioBytes else {
                    throw AudioTagEditorError.readBackVerificationFailed("Copied audio payload length mismatch.")
                }
                try outHandle.synchronize()
            } catch let err as AudioTagEditorError {
                throw err
            } catch {
                throw AudioTagEditorError.ioFailed(error.localizedDescription)
            }

            let tempAttrs = try? fm.attributesOfItem(atPath: tempURL.path)
            let actualTempSize = (tempAttrs?[.size] as? NSNumber)?.uint64Value ?? 0
            guard actualTempSize == expectedFinalSize else {
                throw AudioTagEditorError.readBackVerificationFailed("Output file size mismatch.")
            }

            switch ext {
            case "flac":
                let (verifyHeader, verifyAudioOffset) = try readFlacHeaderSection(from: tempURL)
                guard verifyAudioOffset == UInt64(newHeader.count) else {
                    throw AudioTagEditorError.readBackVerificationFailed("FLAC audio offset changed on read-back.")
                }
                guard flacHeaderContainsPicture(verifyHeader) else {
                    throw AudioTagEditorError.readBackVerificationFailed("FLAC picture block missing on read-back.")
                }
            case "mp3":
                let (verifyHeader, verifyAudioOffset) = try readID3HeaderSection(from: tempURL)
                guard verifyAudioOffset == UInt64(newHeader.count) else {
                    throw AudioTagEditorError.readBackVerificationFailed("ID3 audio offset changed on read-back.")
                }
                guard id3HeaderContainsAPIC(verifyHeader) else {
                    throw AudioTagEditorError.readBackVerificationFailed("ID3 APIC frame missing on read-back.")
                }
            default:
                break
            }

            guard let currentAttrs = try? fm.attributesOfItem(atPath: url.path) else {
                throw AudioTagEditorError.sourceModifiedConcurrently
            }
            let currentSize = (currentAttrs[.size] as? NSNumber)?.uint64Value ?? 0
            let currentMtime = currentAttrs[.modificationDate] as? Date
            if currentSize != initialSize || currentMtime != initialMtime {
                throw AudioTagEditorError.sourceModifiedConcurrently
            }

            do {
                _ = try fm.replaceItemAt(url, withItemAt: tempURL)
                swapSucceeded = true
            } catch {
                throw AudioTagEditorError.ioFailed(error.localizedDescription)
            }
        }.value
    }

    /// Pure in-memory FLAC `METADATA_BLOCK_PICTURE` rewriter (preserving all other metadata blocks & audio frames).
    public static func rewriteFlacArtwork(_ rawData: Data, jpegData: Data) throws -> Data {
        let bytes = [UInt8](rawData)
        let flacStart = try locateFlacSignature(in: bytes)
        var offset = flacStart + 4
        var sawLast = false
        while offset + 4 <= bytes.count {
            let isLast = (bytes[offset] & 0x80) != 0
            let blockLen = (Int(bytes[offset + 1]) << 16) | (Int(bytes[offset + 2]) << 8) | Int(bytes[offset + 3])
            offset += 4
            guard offset + blockLen <= bytes.count else {
                throw AudioTagEditorError.malformedContainer("Truncated FLAC metadata block.")
            }
            offset += blockLen
            if isLast {
                sawLast = true
                break
            }
        }
        guard sawLast else {
            throw AudioTagEditorError.malformedContainer("FLAC container missing terminal metadata block.")
        }
        let headerOnly = Data(bytes[0..<offset])
        var output = try buildUpdatedFlacArtworkHeader(headerOnly, jpegData: jpegData)
        output.append(contentsOf: bytes[offset...])
        return output
    }

    /// Pure in-memory MP3 ID3v2.3/v2.4 `APIC` rewriter (preserving all text/unmanaged frames & audio frames).
    public static func rewriteID3v2Artwork(_ rawData: Data, jpegData: Data) throws -> Data {
        let bytes = [UInt8](rawData)
        var audioOffset = 0
        var existingHeader = Data()
        if bytes.count >= 10, bytes[0] == 0x49, bytes[1] == 0x44, bytes[2] == 0x33 {
            let version = bytes[3]
            let flags = bytes[5]
            let tagSize = decodeSynchsafe(bytes[6], bytes[7], bytes[8], bytes[9])
            let footerLen = (version == 4 && (flags & 0x10) != 0) ? 10 : 0
            let headerEnd = 10 + tagSize + footerLen
            guard headerEnd <= bytes.count else {
                throw AudioTagEditorError.malformedContainer("Truncated ID3v2 header.")
            }
            existingHeader = Data(bytes[0..<headerEnd])
            audioOffset = headerEnd
        }
        var output = try buildUpdatedID3ArtworkHeader(existingHeader, jpegData: jpegData)
        output.append(contentsOf: bytes[audioOffset...])
        return output
    }

    private static func imageDimensions(for imageData: Data) -> (width: Int, height: Int) {
        guard let source = CGImageSourceCreateWithData(imageData as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return (0, 0)
        }
        let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        return (max(0, w), max(0, h))
    }

    private static func buildUpdatedFlacArtworkHeader(_ headerData: Data, jpegData: Data) throws -> Data {
        let bytes = [UInt8](headerData)
        let flacStart = try locateFlacSignature(in: bytes)

        struct Block {
            let type: UInt8
            let payload: Data
        }

        var blocks: [Block] = []
        var offset = flacStart + 4
        var sawStreamInfo = false
        var sawLast = false

        while offset + 4 <= bytes.count {
            let headerByte = bytes[offset]
            let isLast = (headerByte & 0x80) != 0
            let blockType = headerByte & 0x7F
            let blockLen = (Int(bytes[offset + 1]) << 16) | (Int(bytes[offset + 2]) << 8) | Int(bytes[offset + 3])
            offset += 4
            guard offset + blockLen <= bytes.count else {
                throw AudioTagEditorError.malformedContainer("Truncated FLAC metadata block.")
            }
            let slice = Array(bytes[offset..<(offset + blockLen)])
            if blockType == 0 && blockLen >= 34 {
                sawStreamInfo = true
            }
            // Replace existing PICTURE (blockType == 6) blocks; preserve everything else verbatim.
            if blockType != 6 {
                blocks.append(Block(type: blockType, payload: Data(slice)))
            }
            offset += blockLen
            if isLast {
                sawLast = true
                break
            }
        }

        guard sawStreamInfo, sawLast else {
            throw AudioTagEditorError.malformedContainer("FLAC container missing STREAMINFO or terminal metadata block.")
        }

        let dims = imageDimensions(for: jpegData)
        let mime = Data("image/jpeg".utf8)
        var picturePayload = Data()
        picturePayload.append(contentsOf: encodeUInt32BE(3)) // Picture type 3: Cover (front)
        picturePayload.append(contentsOf: encodeUInt32BE(mime.count))
        picturePayload.append(mime)
        picturePayload.append(contentsOf: encodeUInt32BE(0)) // Empty UTF-8 description
        picturePayload.append(contentsOf: encodeUInt32BE(dims.width))
        picturePayload.append(contentsOf: encodeUInt32BE(dims.height))
        picturePayload.append(contentsOf: encodeUInt32BE(24)) // 24-bit color depth
        picturePayload.append(contentsOf: encodeUInt32BE(0)) // Non-indexed
        picturePayload.append(contentsOf: encodeUInt32BE(jpegData.count))
        picturePayload.append(jpegData)

        guard picturePayload.count <= 0xFFFFFF else {
            throw AudioTagEditorError.malformedContainer("Picture block exceeds 16 MB FLAC limit.")
        }
        blocks.append(Block(type: 6, payload: picturePayload))

        var output = Data()
        if flacStart > 0 {
            output.append(contentsOf: bytes[0..<flacStart])
        }
        output.append(contentsOf: "fLaC".utf8)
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
        return output
    }

    private static func buildUpdatedID3ArtworkHeader(_ existingHeaderData: Data, jpegData: Data) throws -> Data {
        let bytes = [UInt8](existingHeaderData)
        var targetVersion: UInt8 = 4
        var preservedFrames = Data()

        if bytes.count >= 10, bytes[0] == 0x49, bytes[1] == 0x44, bytes[2] == 0x33 {
            let version = bytes[3]
            let flags = bytes[5]
            guard version == 3 || version == 4 else {
                throw AudioTagEditorError.unsupportedFormat("ID3v2.\(version)")
            }
            guard (flags & 0x80) == 0 else {
                throw AudioTagEditorError.malformedContainer("Unsynchronised ID3v2 tags are not supported for safe editing.")
            }
            targetVersion = version

            let tagSize = decodeSynchsafe(bytes[6], bytes[7], bytes[8], bytes[9])
            let footerLen = (version == 4 && (flags & 0x10) != 0) ? 10 : 0
            guard 10 + tagSize + footerLen <= bytes.count else {
                throw AudioTagEditorError.malformedContainer("Truncated ID3v2 header.")
            }
            let end = 10 + tagSize
            var offset = 10

            if (flags & 0x40) != 0 {
                guard offset + 4 <= end else {
                    throw AudioTagEditorError.malformedContainer("Truncated ID3v2 extended header.")
                }
                if version == 4 {
                    let extSize = decodeSynchsafe(bytes[offset], bytes[offset + 1], bytes[offset + 2], bytes[offset + 3])
                    guard extSize >= 6, offset + extSize <= end else {
                        throw AudioTagEditorError.malformedContainer("Invalid ID3v2.4 extended header.")
                    }
                    offset += extSize
                } else {
                    let extSize = readUInt32BE(bytes, at: offset)
                    guard extSize >= 0, offset + 4 + extSize <= end else {
                        throw AudioTagEditorError.malformedContainer("Invalid ID3v2.3 extended header.")
                    }
                    offset += 4 + extSize
                }
            }

            while offset + 10 <= end {
                if bytes[offset] == 0x00 { break }
                guard let frameId = String(bytes: bytes[offset..<(offset + 4)], encoding: .ascii),
                      isValidID3FrameID(frameId) else {
                    throw AudioTagEditorError.malformedContainer("Unrecognized ID3v2 frame header while preserving frames.")
                }
                let frameSize = (version == 4)
                    ? decodeSynchsafe(bytes[offset + 4], bytes[offset + 5], bytes[offset + 6], bytes[offset + 7])
                    : readUInt32BE(bytes, at: offset + 4)
                let frameTotal = 10 + frameSize
                guard frameSize > 0, offset + frameTotal <= end else {
                    throw AudioTagEditorError.malformedContainer("Truncated ID3v2 frame \(frameId).")
                }
                // Replace existing APIC frames; preserve all other frames verbatim.
                if frameId != "APIC" {
                    preservedFrames.append(contentsOf: bytes[offset..<(offset + frameTotal)])
                }
                offset += frameTotal
            }
        }

        // APIC payload: encoding(0x00 ISO-8859-1) + "image/jpeg\0" + pictureType(0x03 front cover) + "\0" + jpegData
        var apicPayload = Data([0x00])
        apicPayload.append(contentsOf: "image/jpeg".utf8)
        apicPayload.append(0x00)
        apicPayload.append(0x03)
        apicPayload.append(0x00)
        apicPayload.append(jpegData)

        var frames = preservedFrames
        frames.append(contentsOf: "APIC".utf8)
        if targetVersion == 4 {
            frames.append(contentsOf: encodeSynchsafe(apicPayload.count))
        } else {
            frames.append(contentsOf: encodeUInt32BE(apicPayload.count))
        }
        frames.append(contentsOf: [0x00, 0x00])
        frames.append(apicPayload)

        guard frames.count <= 0x0FFFFFFF else {
            throw AudioTagEditorError.malformedContainer("ID3v2 tag exceeds 256 MiB synchsafe limit.")
        }

        var output = Data("ID3".utf8)
        output.append(contentsOf: [targetVersion, 0x00, 0x00])
        output.append(contentsOf: encodeSynchsafe(frames.count))
        output.append(frames)
        return output
    }

    private static func flacHeaderContainsPicture(_ headerData: Data) -> Bool {
        let bytes = [UInt8](headerData)
        guard let flacStart = try? locateFlacSignature(in: bytes) else { return false }
        var offset = flacStart + 4
        while offset + 4 <= bytes.count {
            let isLast = (bytes[offset] & 0x80) != 0
            let blockType = bytes[offset] & 0x7F
            let blockLen = (Int(bytes[offset + 1]) << 16) | (Int(bytes[offset + 2]) << 8) | Int(bytes[offset + 3])
            offset += 4
            guard offset + blockLen <= bytes.count else { return false }
            if blockType == 6 && blockLen > 32 { return true }
            offset += blockLen
            if isLast { break }
        }
        return false
    }

    private static func id3HeaderContainsAPIC(_ headerData: Data) -> Bool {
        let bytes = [UInt8](headerData)
        guard bytes.count >= 10, bytes[0] == 0x49, bytes[1] == 0x44, bytes[2] == 0x33 else { return false }
        let version = bytes[3]
        let tagSize = decodeSynchsafe(bytes[6], bytes[7], bytes[8], bytes[9])
        let end = min(bytes.count, 10 + tagSize)
        var offset = 10
        while offset + 10 <= end {
            if bytes[offset] == 0x00 { break }
            guard let frameId = String(bytes: bytes[offset..<(offset + 4)], encoding: .ascii),
                  isValidID3FrameID(frameId) else { return false }
            let frameSize = (version == 4)
                ? decodeSynchsafe(bytes[offset + 4], bytes[offset + 5], bytes[offset + 6], bytes[offset + 7])
                : readUInt32BE(bytes, at: offset + 4)
            guard frameSize > 0, offset + 10 + frameSize <= end else { return false }
            if frameId == "APIC" { return true }
            offset += 10 + frameSize
        }
        return false
    }

    // MARK: - Streaming Header Section Readers

    private static func readFlacHeaderSection(from url: URL) throws -> (headerData: Data, audioOffset: UInt64) {
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw AudioTagEditorError.ioFailed(error.localizedDescription)
        }
        defer { try? handle.close() }

        let fileSize = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: 0)
        guard fileSize >= 8 else {
            throw AudioTagEditorError.malformedContainer("FLAC file is too short.")
        }

        // Support optional prepended ID3v2 header before `fLaC`.
        var flacStart: UInt64 = 0
        if let probe = try? handle.read(upToCount: 10), probe.count == 10 {
            let p = [UInt8](probe)
            if p[0] == 0x49 && p[1] == 0x44 && p[2] == 0x33 { // "ID3"
                let id3Ver = p[3]
                let id3Flags = p[5]
                let id3Size = UInt64(decodeSynchsafe(p[6], p[7], p[8], p[9]))
                let footerLen: UInt64 = (id3Ver == 4 && (id3Flags & 0x10) != 0) ? 10 : 0
                let afterId3 = 10 + id3Size + footerLen
                guard afterId3 + 4 <= fileSize else {
                    throw AudioTagEditorError.malformedContainer("Truncated ID3v2 preamble before FLAC.")
                }
                flacStart = afterId3
            }
        }

        try? handle.seek(toOffset: flacStart)
        guard let magic = try? handle.read(upToCount: 4),
              magic.count == 4,
              String(data: magic, encoding: .ascii) == "fLaC" else {
            throw AudioTagEditorError.malformedContainer("Missing fLaC signature.")
        }

        var cursor: UInt64 = flacStart + 4
        var sawStreamInfo = false
        var sawLast = false
        var blockCount = 0

        while cursor + 4 <= fileSize && blockCount < 128 {
            blockCount += 1
            try? handle.seek(toOffset: cursor)
            guard let blkHdr = try? handle.read(upToCount: 4), blkHdr.count == 4 else {
                throw AudioTagEditorError.malformedContainer("Truncated FLAC metadata block header.")
            }
            let b = [UInt8](blkHdr)
            let isLast = (b[0] & 0x80) != 0
            let blockType = b[0] & 0x7F
            let blockLen = UInt64((Int(b[1]) << 16) | (Int(b[2]) << 8) | Int(b[3]))
            cursor += 4
            guard cursor + blockLen <= fileSize else {
                throw AudioTagEditorError.malformedContainer("Truncated FLAC metadata block.")
            }
            if blockType == 0 && blockLen >= 34 {
                sawStreamInfo = true
            }
            cursor += blockLen
            if isLast {
                sawLast = true
                break
            }
        }

        guard sawStreamInfo, sawLast else {
            throw AudioTagEditorError.malformedContainer("FLAC container missing STREAMINFO or terminal metadata block.")
        }
        guard cursor <= UInt64(maxHeaderBufferBytes) else {
            throw AudioTagEditorError.malformedContainer("FLAC metadata header exceeds 64 MiB limit.")
        }

        try? handle.seek(toOffset: 0)
        guard let headerData = try? handle.read(upToCount: Int(cursor)),
              headerData.count == Int(cursor) else {
            throw AudioTagEditorError.ioFailed("Failed to read FLAC metadata header.")
        }
        return (headerData, cursor)
    }

    private static func readID3HeaderSection(from url: URL) throws -> (headerData: Data, audioOffset: UInt64) {
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw AudioTagEditorError.ioFailed(error.localizedDescription)
        }
        defer { try? handle.close() }

        let fileSize = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: 0)
        guard fileSize >= 10, let hdr = try? handle.read(upToCount: 10), hdr.count == 10 else {
            return (Data(), 0)
        }
        let b = [UInt8](hdr)
        guard b[0] == 0x49 && b[1] == 0x44 && b[2] == 0x33 else { // No ID3v2 header yet
            return (Data(), 0)
        }
        let version = b[3]
        let flags = b[5]
        let tagSize = UInt64(decodeSynchsafe(b[6], b[7], b[8], b[9]))
        let footerLen: UInt64 = (version == 4 && (flags & 0x10) != 0) ? 10 : 0
        let totalTagBytes = 10 + tagSize + footerLen
        guard totalTagBytes <= fileSize else {
            throw AudioTagEditorError.malformedContainer("Truncated ID3v2 header exceeds file size.")
        }
        guard totalTagBytes <= UInt64(maxHeaderBufferBytes) else {
            throw AudioTagEditorError.malformedContainer("ID3v2 header exceeds 64 MiB limit.")
        }
        try? handle.seek(toOffset: 0)
        guard let headerData = try? handle.read(upToCount: Int(totalTagBytes)),
              headerData.count == Int(totalTagBytes) else {
            throw AudioTagEditorError.ioFailed("Failed to read ID3v2 header.")
        }
        return (headerData, totalTagBytes)
    }

    // MARK: - FLAC VORBIS_COMMENT (RFC 9639)

    public static func readFlacVorbisComments(_ rawData: Data) throws -> AudioTagPayload {
        let bytes = [UInt8](rawData)
        let flacOffset = try locateFlacSignature(in: bytes)
        var offset = flacOffset + 4
        while offset + 4 <= bytes.count {
            let headerByte = bytes[offset]
            let isLast = (headerByte & 0x80) != 0
            let blockType = headerByte & 0x7F
            let blockLen = (Int(bytes[offset + 1]) << 16) | (Int(bytes[offset + 2]) << 8) | Int(bytes[offset + 3])
            offset += 4
            guard offset + blockLen <= bytes.count else {
                throw AudioTagEditorError.malformedContainer("Truncated FLAC metadata block.")
            }
            if blockType == 4 { // VORBIS_COMMENT
                return parseVorbisCommentBlock(Array(bytes[offset..<(offset + blockLen)])).payload
            }
            offset += blockLen
            if isLast { break }
        }
        return AudioTagPayload()
    }

    public static func rewriteFlacVorbisComments(_ rawData: Data, tags: AudioTagPayload) throws -> Data {
        let bytes = [UInt8](rawData)
        let (headerOnly, audioStartOffset) = try parseFlacHeaderBounds(in: bytes)
        guard audioStartOffset < bytes.count else {
            throw AudioTagEditorError.malformedContainer("FLAC container contains no audio frames.")
        }
        var output = try buildUpdatedFlacHeader(headerOnly, tags: tags)
        output.append(contentsOf: bytes[audioStartOffset..<bytes.count])
        return output
    }

    private static func locateFlacSignature(in bytes: [UInt8]) throws -> Int {
        guard bytes.count >= 8 else {
            throw AudioTagEditorError.malformedContainer("Missing fLaC signature.")
        }
        var start = 0
        if bytes.count >= 10 && bytes[0] == 0x49 && bytes[1] == 0x44 && bytes[2] == 0x33 {
            let id3Ver = bytes[3]
            let id3Flags = bytes[5]
            let id3Size = decodeSynchsafe(bytes[6], bytes[7], bytes[8], bytes[9])
            let footerLen = (id3Ver == 4 && (id3Flags & 0x10) != 0) ? 10 : 0
            let afterId3 = 10 + id3Size + footerLen
            guard afterId3 + 4 <= bytes.count else {
                throw AudioTagEditorError.malformedContainer("Truncated ID3v2 preamble before fLaC.")
            }
            start = afterId3
        }
        guard start + 4 <= bytes.count,
              bytes[start] == 0x66, bytes[start + 1] == 0x4C, bytes[start + 2] == 0x61, bytes[start + 3] == 0x43 else {
            throw AudioTagEditorError.malformedContainer("Missing fLaC signature.")
        }
        return start
    }

    private static func parseFlacHeaderBounds(in bytes: [UInt8]) throws -> (header: Data, audioStartOffset: Int) {
        let flacStart = try locateFlacSignature(in: bytes)
        var offset = flacStart + 4
        var sawStreamInfo = false
        var sawLast = false
        var visited = 0

        while offset + 4 <= bytes.count && visited < 128 {
            visited += 1
            let headerByte = bytes[offset]
            let isLast = (headerByte & 0x80) != 0
            let blockType = headerByte & 0x7F
            let blockLen = (Int(bytes[offset + 1]) << 16) | (Int(bytes[offset + 2]) << 8) | Int(bytes[offset + 3])
            offset += 4
            guard offset + blockLen <= bytes.count else {
                throw AudioTagEditorError.malformedContainer("Truncated FLAC metadata block.")
            }
            if blockType == 0 && blockLen >= 34 {
                sawStreamInfo = true
            }
            offset += blockLen
            if isLast {
                sawLast = true
                break
            }
        }

        guard sawStreamInfo, sawLast else {
            throw AudioTagEditorError.malformedContainer("FLAC container missing STREAMINFO or terminal metadata block.")
        }
        return (Data(bytes[0..<offset]), offset)
    }

    private static func buildUpdatedFlacHeader(_ headerData: Data, tags: AudioTagPayload) throws -> Data {
        let bytes = [UInt8](headerData)
        let flacStart = try locateFlacSignature(in: bytes)

        struct Block {
            let type: UInt8
            let payload: Data
        }

        var blocks: [Block] = []
        var existingVorbis: ParsedVorbisBlock?
        var offset = flacStart + 4
        var sawStreamInfo = false
        var sawLast = false

        while offset + 4 <= bytes.count {
            let headerByte = bytes[offset]
            let isLast = (headerByte & 0x80) != 0
            let blockType = headerByte & 0x7F
            let blockLen = (Int(bytes[offset + 1]) << 16) | (Int(bytes[offset + 2]) << 8) | Int(bytes[offset + 3])
            offset += 4
            guard offset + blockLen <= bytes.count else {
                throw AudioTagEditorError.malformedContainer("Truncated FLAC metadata block.")
            }
            let slice = Array(bytes[offset..<(offset + blockLen)])
            if blockType == 0 && blockLen >= 34 {
                sawStreamInfo = true
            }
            if blockType == 4 {
                if existingVorbis == nil {
                    existingVorbis = parseVorbisCommentBlock(slice)
                }
            } else {
                blocks.append(Block(type: blockType, payload: Data(slice)))
            }
            offset += blockLen
            if isLast {
                sawLast = true
                break
            }
        }

        guard sawStreamInfo, sawLast else {
            throw AudioTagEditorError.malformedContainer("FLAC container missing STREAMINFO or terminal metadata block.")
        }

        let newVorbis = buildMergedVorbisCommentBlock(existing: existingVorbis, tags: tags)
        // Insert VORBIS_COMMENT right after STREAMINFO (index 1 if present)
        let insertIdx = blocks.isEmpty ? 0 : 1
        blocks.insert(Block(type: 4, payload: newVorbis), at: insertIdx)

        var output = Data()
        if flacStart > 0 {
            output.append(contentsOf: bytes[0..<flacStart])
        }
        output.append(contentsOf: "fLaC".utf8)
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
        return output
    }

    private struct ParsedVorbisBlock {
        let vendor: Data
        let unmanagedComments: [Data]
        let payload: AudioTagPayload
    }

    private static func parseVorbisCommentBlock(_ bytes: [UInt8]) -> ParsedVorbisBlock {
        let defaultVendor = Data("ReChord iOS".utf8)
        var pos = 0
        guard pos + 4 <= bytes.count else {
            return ParsedVorbisBlock(vendor: defaultVendor, unmanagedComments: [], payload: AudioTagPayload())
        }
        let vendorLen = Int(readUInt32LE(bytes, at: pos))
        pos += 4
        guard vendorLen >= 0, pos + vendorLen <= bytes.count else {
            return ParsedVorbisBlock(vendor: defaultVendor, unmanagedComments: [], payload: AudioTagPayload())
        }
        let vendor = vendorLen > 0 ? Data(bytes[pos..<(pos + vendorLen)]) : defaultVendor
        pos += vendorLen
        guard pos + 4 <= bytes.count else {
            return ParsedVorbisBlock(vendor: vendor, unmanagedComments: [], payload: AudioTagPayload())
        }
        let count = Int(readUInt32LE(bytes, at: pos))
        pos += 4

        var result = AudioTagPayload()
        var unmanaged: [Data] = []
        let safeCount = min(count, 65_536)
        for _ in 0..<safeCount {
            guard pos + 4 <= bytes.count else { break }
            let len = Int(readUInt32LE(bytes, at: pos))
            pos += 4
            guard len >= 0, pos + len <= bytes.count else { break }
            let rawSlice = bytes[pos..<(pos + len)]
            pos += len
            guard let comment = String(bytes: rawSlice, encoding: .utf8),
                  let eq = comment.firstIndex(of: "=") else {
                unmanaged.append(Data(rawSlice))
                continue
            }
            let key = comment[..<eq].uppercased()
            let val = String(comment[comment.index(after: eq)...])
            if managedVorbisKeys.contains(key) {
                switch key {
                case "TITLE": result.title = val
                case "ARTIST": if result.artist.isEmpty { result.artist = val }
                case "ALBUM": result.album = val
                case "DATE", "YEAR": if result.year.isEmpty { result.year = val }
                case "TRACKNUMBER": result.trackNumber = val
                default: break
                }
            } else {
                unmanaged.append(Data(rawSlice))
            }
        }
        return ParsedVorbisBlock(vendor: vendor, unmanagedComments: unmanaged, payload: result)
    }

    private static func buildMergedVorbisCommentBlock(existing: ParsedVorbisBlock?, tags: AudioTagPayload) -> Data {
        var data = Data()
        let vendor = existing?.vendor ?? Data("ReChord iOS".utf8)
        appendUInt32LE(&data, UInt32(vendor.count))
        data.append(vendor)

        var comments: [Data] = []
        if !tags.title.isEmpty { comments.append(Data("TITLE=\(tags.title)".utf8)) }
        if !tags.artist.isEmpty { comments.append(Data("ARTIST=\(tags.artist)".utf8)) }
        if !tags.album.isEmpty { comments.append(Data("ALBUM=\(tags.album)".utf8)) }
        if !tags.year.isEmpty { comments.append(Data("DATE=\(tags.year)".utf8)) }
        if !tags.trackNumber.isEmpty { comments.append(Data("TRACKNUMBER=\(tags.trackNumber)".utf8)) }
        if let preserved = existing?.unmanagedComments {
            comments.append(contentsOf: preserved)
        }

        appendUInt32LE(&data, UInt32(comments.count))
        for c in comments {
            appendUInt32LE(&data, UInt32(c.count))
            data.append(c)
        }
        return data
    }

    // MARK: - MP3 ID3v2.3 / v2.4

    public static func readID3v2Tags(_ rawData: Data) -> AudioTagPayload? {
        let bytes = [UInt8](rawData)
        guard bytes.count >= 10, bytes[0] == 0x49, bytes[1] == 0x44, bytes[2] == 0x33 else {
            return nil
        }
        let version = bytes[3]
        let flags = bytes[5]
        // Fail closed to AVAsset fallback on unsupported ID3v2.2 or header-level unsynchronisation.
        guard version == 3 || version == 4, (flags & 0x80) == 0 else {
            return nil
        }
        let tagSize = decodeSynchsafe(bytes[6], bytes[7], bytes[8], bytes[9])
        let end = min(bytes.count, 10 + tagSize)
        var offset = 10

        // Skip optional extended header (0x40)
        if (flags & 0x40) != 0 {
            guard offset + 4 <= end else { return nil }
            let extSize: Int
            if version == 4 {
                extSize = decodeSynchsafe(bytes[offset], bytes[offset + 1], bytes[offset + 2], bytes[offset + 3])
                guard extSize >= 6, offset + extSize <= end else { return nil }
                offset += extSize
            } else {
                extSize = readUInt32BE(bytes, at: offset)
                guard extSize >= 0, offset + 4 + extSize <= end else { return nil }
                offset += 4 + extSize
            }
        }

        var result = AudioTagPayload()
        while offset + 10 <= end {
            // Padding starts with 0x00
            if bytes[offset] == 0x00 { break }
            guard let frameId = String(bytes: bytes[offset..<(offset + 4)], encoding: .ascii),
                  isValidID3FrameID(frameId) else {
                break
            }
            let frameSize: Int
            if version == 4 {
                frameSize = decodeSynchsafe(bytes[offset + 4], bytes[offset + 5], bytes[offset + 6], bytes[offset + 7])
            } else {
                frameSize = readUInt32BE(bytes, at: offset + 4)
            }
            let flagByte1 = bytes[offset + 9]
            offset += 10
            guard frameSize > 0, offset + frameSize <= end else { break }
            let frameEnd = offset + frameSize

            // Skip compressed/encrypted/unsynced frame payloads rather than misdecoding garbage.
            var bodyStart = offset
            let isUnsupportedFrame: Bool
            if version == 3 {
                let compressed = (flagByte1 & 0x80) != 0
                let encrypted = (flagByte1 & 0x40) != 0
                let grouped = (flagByte1 & 0x20) != 0
                isUnsupportedFrame = compressed || encrypted
                if grouped { bodyStart += 1 }
            } else {
                let grouped = (flagByte1 & 0x40) != 0
                let compressed = (flagByte1 & 0x08) != 0
                let encrypted = (flagByte1 & 0x04) != 0
                let unsynced = (flagByte1 & 0x02) != 0
                let hasDataLength = (flagByte1 & 0x01) != 0
                isUnsupportedFrame = compressed || encrypted || unsynced
                if grouped { bodyStart += 1 }
                if hasDataLength { bodyStart += 4 }
            }

            if !isUnsupportedFrame && bodyStart < frameEnd {
                let frameData = Data(bytes[bodyStart..<frameEnd])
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
            offset = frameEnd
        }
        return result
    }

    /// Rewrites MP3 ID3v2.3/v2.4 tags while preserving every unmanaged frame (including `APIC` artwork,
    /// `TPE2`, `TPOS`, `TCON`, `USLT`, `TXXX`, etc.) byte-for-byte. Fails closed on unsupported/malformed headers.
    public static func rewriteID3v2(_ rawData: Data, tags: AudioTagPayload) throws -> Data {
        let bytes = [UInt8](rawData)
        var audioOffset = 0
        var existingHeader = Data()

        if bytes.count >= 10, bytes[0] == 0x49, bytes[1] == 0x44, bytes[2] == 0x33 {
            let version = bytes[3]
            let flags = bytes[5]
            let tagSize = decodeSynchsafe(bytes[6], bytes[7], bytes[8], bytes[9])
            let footerLen = (version == 4 && (flags & 0x10) != 0) ? 10 : 0
            let totalTagLen = 10 + tagSize + footerLen
            guard totalTagLen <= bytes.count else {
                throw AudioTagEditorError.malformedContainer("Truncated ID3v2 header exceeds buffer.")
            }
            existingHeader = Data(bytes[0..<totalTagLen])
            audioOffset = totalTagLen
        }

        var output = try buildUpdatedID3Header(existingHeader, tags: tags)
        if audioOffset < bytes.count {
            output.append(contentsOf: bytes[audioOffset..<bytes.count])
        }
        return output
    }

    /// Non-throwing compatibility wrapper around `rewriteID3v2` (returns input unchanged if container is malformed).
    public static func rewriteID3v23(_ data: Data, tags: AudioTagPayload) -> Data {
        (try? rewriteID3v2(data, tags: tags)) ?? data
    }

    private static func buildUpdatedID3Header(_ existingHeaderData: Data, tags: AudioTagPayload) throws -> Data {
        let bytes = [UInt8](existingHeaderData)
        var targetVersion: UInt8 = 4 // Default to ID3v2.4 UTF-8 for previously untagged MP3s
        var preservedFrames = Data()

        if bytes.count >= 10, bytes[0] == 0x49, bytes[1] == 0x44, bytes[2] == 0x33 {
            let version = bytes[3]
            let flags = bytes[5]
            guard version == 3 || version == 4 else {
                throw AudioTagEditorError.unsupportedFormat("ID3v2.\(version)")
            }
            guard (flags & 0x80) == 0 else {
                throw AudioTagEditorError.malformedContainer("Unsynchronised ID3v2 tags are not supported for safe editing.")
            }
            targetVersion = version

            let tagSize = decodeSynchsafe(bytes[6], bytes[7], bytes[8], bytes[9])
            let footerLen = (version == 4 && (flags & 0x10) != 0) ? 10 : 0
            guard 10 + tagSize + footerLen <= bytes.count else {
                throw AudioTagEditorError.malformedContainer("Truncated ID3v2 header.")
            }
            let end = 10 + tagSize
            var offset = 10

            if (flags & 0x40) != 0 {
                guard offset + 4 <= end else {
                    throw AudioTagEditorError.malformedContainer("Truncated ID3v2 extended header.")
                }
                if version == 4 {
                    let extSize = decodeSynchsafe(bytes[offset], bytes[offset + 1], bytes[offset + 2], bytes[offset + 3])
                    guard extSize >= 6, offset + extSize <= end else {
                        throw AudioTagEditorError.malformedContainer("Invalid ID3v2.4 extended header.")
                    }
                    offset += extSize
                } else {
                    let extSize = readUInt32BE(bytes, at: offset)
                    guard extSize >= 0, offset + 4 + extSize <= end else {
                        throw AudioTagEditorError.malformedContainer("Invalid ID3v2.3 extended header.")
                    }
                    offset += 4 + extSize
                }
            }

            while offset + 10 <= end {
                if bytes[offset] == 0x00 { break } // Zero padding
                guard let frameId = String(bytes: bytes[offset..<(offset + 4)], encoding: .ascii),
                      isValidID3FrameID(frameId) else {
                    throw AudioTagEditorError.malformedContainer("Unrecognized ID3v2 frame header while preserving frames.")
                }
                let frameSize = (version == 4)
                    ? decodeSynchsafe(bytes[offset + 4], bytes[offset + 5], bytes[offset + 6], bytes[offset + 7])
                    : readUInt32BE(bytes, at: offset + 4)
                let frameTotal = 10 + frameSize
                guard frameSize > 0, offset + frameTotal <= end else {
                    throw AudioTagEditorError.malformedContainer("Truncated ID3v2 frame \(frameId).")
                }
                if !managedID3FrameIDs.contains(frameId) {
                    // Copy unmanaged frame header + flags + payload verbatim (e.g., APIC, USLT, TXXX, TPE2, TPOS, TCON).
                    preservedFrames.append(contentsOf: bytes[offset..<(offset + frameTotal)])
                }
                offset += frameTotal
            }
        }

        var frames = Data()
        let yearFrameId = (targetVersion == 3) ? "TYER" : "TDRC"
        let pairs: [(String, String)] = [
            ("TIT2", tags.title),
            ("TPE1", tags.artist),
            ("TALB", tags.album),
            (yearFrameId, tags.year),
            ("TRCK", tags.trackNumber),
        ]
        for (id, value) in pairs where !value.isEmpty {
            let payload: Data
            if targetVersion == 3 {
                // Standard ID3v2.3 UTF-16 with LE BOM (full Unicode support)
                var p = Data([0x01, 0xFF, 0xFE])
                if let utf16 = value.data(using: .utf16LittleEndian) {
                    p.append(utf16)
                }
                payload = p
            } else {
                payload = Data([0x03]) + Data(value.utf8) // ID3v2.4 UTF-8
            }
            frames.append(contentsOf: id.utf8)
            if targetVersion == 4 {
                frames.append(contentsOf: encodeSynchsafe(payload.count))
            } else {
                frames.append(contentsOf: encodeUInt32BE(payload.count))
            }
            frames.append(contentsOf: [0x00, 0x00])
            frames.append(payload)
        }
        frames.append(preservedFrames)

        guard frames.count <= 0x0FFFFFFF else {
            throw AudioTagEditorError.malformedContainer("ID3v2 tag exceeds 256 MiB synchsafe limit.")
        }

        var output = Data("ID3".utf8)
        output.append(contentsOf: [targetVersion, 0x00, 0x00])
        output.append(contentsOf: encodeSynchsafe(frames.count))
        output.append(frames)
        return output
    }

    private static func isValidID3FrameID(_ id: String) -> Bool {
        id.count == 4 && id.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 0x41 && scalar.value <= 0x5A) // A-Z
                || (scalar.value >= 0x30 && scalar.value <= 0x39) // 0-9
        }
    }

    private static func decodeID3TextFrame(_ slice: Data) -> String? {
        guard let first = slice.first else { return nil }
        let body = Data(slice.dropFirst())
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

    private static func readUInt32BE(_ bytes: [UInt8], at offset: Int) -> Int {
        (Int(bytes[offset]) << 24)
            | (Int(bytes[offset + 1]) << 16)
            | (Int(bytes[offset + 2]) << 8)
            | Int(bytes[offset + 3])
    }

    private static func encodeUInt32BE(_ value: Int) -> [UInt8] {
        [
            UInt8((value >> 24) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8(value & 0xFF),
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
