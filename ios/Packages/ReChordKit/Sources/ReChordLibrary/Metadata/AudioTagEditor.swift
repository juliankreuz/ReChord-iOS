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
    static let streamChunkBytes = 256 * 1024
    static let maxHeaderBufferBytes = 64 * 1024 * 1024 // 64 MiB safety cap for embedded cover art headers
    static let managedVorbisKeys: Set<String> = ["TITLE", "ARTIST", "ALBUM", "DATE", "YEAR", "TRACKNUMBER"]
    static let managedID3FrameIDs: Set<String> = ["TIT2", "TPE1", "TALB", "TYER", "TDRC", "TRCK"]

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

    static func imageDimensions(for imageData: Data) -> (width: Int, height: Int) {
        guard let source = CGImageSourceCreateWithData(imageData as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return (0, 0)
        }
        let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        return (max(0, w), max(0, h))
    }
}
