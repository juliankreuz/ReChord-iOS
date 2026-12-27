// ReChordLibrary — Atomic local audio metadata tag reader & crash-safe writer
// (FLAC Vorbis Comment, MP3 ID3v2.3/v2.4, MP4/M4A iTunes atoms, WebM Matroska Tags/Attachments).
// Preserves all unmanaged frames/comments/atoms (including ReplayGain), validates read-back
// before atomic swap, and refuses writes to CUE-split backing images.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import AVFoundation
import Foundation
import ImageIO
import ReChordCore
import UniformTypeIdentifiers

public struct AudioTagPayload: Sendable, Equatable {
    public var title: String
    public var artist: String
    public var album: String
    public var year: String
    public var trackNumber: String
    public var albumArtist: String
    public var genre: String
    public var discNumber: String
    public var lyrics: String

    public init(
        title: String = "",
        artist: String = "",
        album: String = "",
        year: String = "",
        trackNumber: String = "",
        albumArtist: String = "",
        genre: String = "",
        discNumber: String = "",
        lyrics: String = ""
    ) {
        self.title = title
        self.artist = artist
        self.album = album
        self.year = year
        self.trackNumber = trackNumber
        self.albumArtist = albumArtist
        self.genre = genre
        self.discNumber = discNumber
        self.lyrics = lyrics
    }

    var normalized: AudioTagPayload {
        AudioTagPayload(
            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
            artist: artist.trimmingCharacters(in: .whitespacesAndNewlines),
            album: album.trimmingCharacters(in: .whitespacesAndNewlines),
            year: year.trimmingCharacters(in: .whitespacesAndNewlines),
            trackNumber: trackNumber.trimmingCharacters(in: .whitespacesAndNewlines),
            albumArtist: albumArtist.trimmingCharacters(in: .whitespacesAndNewlines),
            genre: genre.trimmingCharacters(in: .whitespacesAndNewlines),
            discNumber: discNumber.trimmingCharacters(in: .whitespacesAndNewlines),
            lyrics: lyrics.trimmingCharacters(in: .whitespacesAndNewlines)
        )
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
    static let managedVorbisKeys: Set<String> = [
        "TITLE", "ARTIST", "ALBUM", "DATE", "YEAR", "TRACKNUMBER",
        "ALBUMARTIST", "ALBUM_ARTIST", "GENRE", "DISCNUMBER",
    ]
    static let managedID3FrameIDs: Set<String> = [
        "TIT2", "TPE1", "TALB", "TYER", "TDAT", "TDRC", "TDRL", "TRCK",
        "TPE2", "TCON", "TPOS",
    ]

    /// Returns true if the file's extension supports lossless in-place tag & cover-art editing.
    public static func canWrite(url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return ext == "flac" || ext == "mp3" || ext == "m4a" || ext == "mp4"
            || ext == "m4b" || ext == "alac" || ext == "webm"
            || ext == "ogg" || ext == "oga" || ext == "opus"
    }

    /// Returns true if the given song is a standalone local editable audio file (never a CUE-split track).
    public static func canEditTags(for song: Song) -> Bool {
        guard !song.isCueSplitTrack, let url = song.localURL else { return false }
        return canWrite(url: url)
    }

    /// Downscales and re-encodes raw cover artwork bytes to JPEG (quality 0.92, max side 1000 px),
    /// matching Android `MediaTagger.kt` `COVER_MAX_SIDE = 1000`. Falls back to original valid image
    /// bytes if ImageIO encoding is unavailable.
    public static func normalizeCoverImage(
        _ rawData: Data,
        maxSide: Int = 1000
    ) -> (data: Data, isPng: Bool)? {
        guard !rawData.isEmpty, rawData.count <= 15 * 1024 * 1024 else { return nil }
        let clampedSide = max(64, maxSide)
        guard let source = CGImageSourceCreateWithData(rawData as CFData, nil) else {
            return nil
        }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: clampedSide,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
            return nil
        }
        let outData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            outData as CFMutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        let destProps: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.92]
        CGImageDestinationAddImage(dest, cgImage, destProps as CFDictionary)
        guard CGImageDestinationFinalize(dest), outData.length > 0 else {
            return nil
        }
        return (outData as Data, false)
    }

    /// Reads tags off the main thread from a local FLAC, MP3, MP4/M4A, WebM, or AVFoundation audio file.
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
        if ext == "m4a" || ext == "mp4" || ext == "m4b" || ext == "alac" {
            let mp4: AudioTagPayload? = await Task.detached(priority: .userInitiated) {
                guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]) else { return nil }
                return readMP4Tags(data)
            }.value
            if let mp4 {
                return mp4
            }
        }
        if ext == "ogg" || ext == "oga" || ext == "opus" {
            let ogg: AudioTagPayload? = await Task.detached(priority: .userInitiated) {
                readOggTags(from: url)
            }.value
            if let ogg {
                return ogg
            }
        }
        if ext == "webm" {
            let webm: AudioTagPayload? = await Task.detached(priority: .userInitiated) {
                readMatroskaTags(from: url)
            }.value
            if let webm {
                return webm
            }
        }
        return await readViaAVAsset(url: url)
    }

    /// Atomically updates tags off the main thread for FLAC, MP3, MP4/M4A, and WebM files.
    public static func writeTags(_ tags: AudioTagPayload, to url: URL, for song: Song? = nil) async throws {
        try await writeTagsAndArtwork(tags, artworkData: nil, artworkIsPng: false, to: url, for: song)
    }

    /// Atomically embeds or replaces front-cover artwork off the main thread for standalone
    /// FLAC, MP3, MP4/M4A, and WebM files.
    public static func writeArtwork(_ jpegData: Data, to url: URL, for song: Song? = nil) async throws {
        guard !jpegData.isEmpty else {
            throw AudioTagEditorError.malformedContainer("Artwork image data is empty.")
        }
        try await writeTagsAndArtwork(nil, artworkData: jpegData, artworkIsPng: false, to: url, for: song)
    }

    /// Maximum container size (256 MiB) eligible for safe in-memory MP4/M4A/WebM tag rewrites.
    static let maxInMemoryContainerBytes: UInt64 = 256 * 1024 * 1024

    /// Atomically writes tags and/or embedded cover artwork in a single pass off the main thread
    /// with read-back verification before replacing the target file.
    public static func writeTagsAndArtwork(
        _ tags: AudioTagPayload?,
        artworkData: Data?,
        artworkIsPng: Bool = false,
        to url: URL,
        for song: Song? = nil
    ) async throws {
        if let song, song.isCueSplitTrack {
            throw AudioTagEditorError.cueSplitTrackUnsupported
        }
        let ext = url.pathExtension.lowercased()
        guard canWrite(url: url) else {
            throw AudioTagEditorError.unsupportedFormat(ext)
        }
        var effectiveArtworkData: Data?
        var effectiveArtworkIsPng = artworkIsPng
        if let artworkData {
            guard !artworkData.isEmpty else {
                throw AudioTagEditorError.malformedContainer("Artwork image data is empty.")
            }
            guard artworkData.count <= 15 * 1024 * 1024 else {
                throw AudioTagEditorError.malformedContainer("Artwork image exceeds 15 MiB limit.")
            }
            let prepared = try prepareArtworkForEmbedding(artworkData)
            effectiveArtworkData = prepared.data
            effectiveArtworkIsPng = prepared.isPng
        }
        guard tags != nil || effectiveArtworkData != nil else { return }

        let normalizedTags = tags?.normalized
        let finalArtworkData = effectiveArtworkData
        let finalArtworkIsPng = effectiveArtworkIsPng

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

            let tempURL = url.deletingLastPathComponent()
                .appendingPathComponent(".\(url.lastPathComponent).rechord-tmp-\(UUID().uuidString)")
            var swapSucceeded = false
            defer {
                if !swapSucceeded {
                    try? fm.removeItem(at: tempURL)
                }
            }

            switch ext {
            case "flac", "mp3":
                try writeStreamingHeaderFormat(
                    ext: ext,
                    sourceURL: url,
                    tempURL: tempURL,
                    initialSize: initialSize,
                    tags: normalizedTags,
                    artworkData: finalArtworkData,
                    artworkIsPng: finalArtworkIsPng
                )
            case "m4a", "mp4", "m4b", "alac":
                guard initialSize <= Self.maxInMemoryContainerBytes else {
                    throw AudioTagEditorError.malformedContainer("MP4/M4A file exceeds 256 MB in-memory tag rewrite ceiling.")
                }
                let raw: Data
                do {
                    raw = try Data(contentsOf: url, options: [.mappedIfSafe])
                } catch {
                    throw AudioTagEditorError.ioFailed(error.localizedDescription)
                }
                let updated = try rewriteMP4TagsAndArtwork(
                    raw,
                    tags: normalizedTags,
                    artworkData: finalArtworkData,
                    artworkIsPng: finalArtworkIsPng
                )
                do {
                    try updated.write(to: tempURL, options: .atomic)
                } catch {
                    throw AudioTagEditorError.ioFailed(error.localizedDescription)
                }
                let writtenSize = ((try? fm.attributesOfItem(atPath: tempURL.path))?[.size] as? NSNumber)?.uint64Value ?? 0
                guard writtenSize == UInt64(updated.count) else {
                    throw AudioTagEditorError.readBackVerificationFailed("Written MP4 temp file size mismatch.")
                }
                let verifyData: Data
                do {
                    verifyData = try Data(contentsOf: tempURL, options: [.mappedIfSafe])
                } catch {
                    throw AudioTagEditorError.readBackVerificationFailed("Failed to read back written MP4 file: \(error.localizedDescription)")
                }
                if let expectedTags = normalizedTags {
                    guard let verified = readMP4Tags(verifyData),
                          tagsMatchForReadBack(verified: verified, expected: expectedTags, requireNumericIndicesOnly: true) else {
                        throw AudioTagEditorError.readBackVerificationFailed("MP4 tags did not match written payload.")
                    }
                }
                if finalArtworkData != nil, !mp4ContainsArtwork(verifyData) {
                    throw AudioTagEditorError.readBackVerificationFailed("MP4 covr atom missing on read-back.")
                }
            case "ogg", "oga", "opus":
                guard initialSize <= Self.maxInMemoryContainerBytes else {
                    throw AudioTagEditorError.malformedContainer("Ogg/Opus file exceeds 256 MB in-memory tag rewrite ceiling.")
                }
                let raw: Data
                do {
                    raw = try Data(contentsOf: url, options: [.mappedIfSafe])
                } catch {
                    throw AudioTagEditorError.ioFailed(error.localizedDescription)
                }
                let updated = try rewriteOggTagsAndArtwork(
                    raw,
                    tags: normalizedTags,
                    artworkData: finalArtworkData,
                    artworkIsPng: finalArtworkIsPng
                )
                do {
                    try updated.write(to: tempURL, options: .atomic)
                } catch {
                    throw AudioTagEditorError.ioFailed(error.localizedDescription)
                }
                let writtenSize = ((try? fm.attributesOfItem(atPath: tempURL.path))?[.size] as? NSNumber)?.uint64Value ?? 0
                guard writtenSize == UInt64(updated.count) else {
                    throw AudioTagEditorError.readBackVerificationFailed("Written Ogg temp file size mismatch.")
                }
                let verifyData: Data
                do {
                    verifyData = try Data(contentsOf: tempURL, options: [.mappedIfSafe])
                } catch {
                    throw AudioTagEditorError.readBackVerificationFailed("Failed to read back written Ogg file: \(error.localizedDescription)")
                }
                if let expectedTags = normalizedTags {
                    guard let verified = readOggTags(verifyData),
                          tagsMatchForReadBack(verified: verified, expected: expectedTags) else {
                        throw AudioTagEditorError.readBackVerificationFailed("Ogg/Opus tags did not match written payload.")
                    }
                }
                if finalArtworkData != nil, !oggContainsArtwork(verifyData) {
                    throw AudioTagEditorError.readBackVerificationFailed("Ogg/Opus METADATA_BLOCK_PICTURE missing on read-back.")
                }
            case "webm":
                guard initialSize <= Self.maxInMemoryContainerBytes else {
                    throw AudioTagEditorError.malformedContainer("WebM file exceeds 256 MB in-memory tag rewrite ceiling.")
                }
                let raw: Data
                do {
                    raw = try Data(contentsOf: url, options: [.mappedIfSafe])
                } catch {
                    throw AudioTagEditorError.ioFailed(error.localizedDescription)
                }
                let updated = try rewriteMatroskaTagsAndArtwork(
                    raw,
                    tags: normalizedTags,
                    artworkData: finalArtworkData,
                    artworkIsPng: finalArtworkIsPng
                )
                do {
                    try updated.write(to: tempURL, options: .atomic)
                } catch {
                    throw AudioTagEditorError.ioFailed(error.localizedDescription)
                }
                let writtenSize = ((try? fm.attributesOfItem(atPath: tempURL.path))?[.size] as? NSNumber)?.uint64Value ?? 0
                guard writtenSize == UInt64(updated.count) else {
                    throw AudioTagEditorError.readBackVerificationFailed("Written WebM temp file size mismatch.")
                }
                let verifyData: Data
                do {
                    verifyData = try Data(contentsOf: tempURL, options: [.mappedIfSafe])
                } catch {
                    throw AudioTagEditorError.readBackVerificationFailed("Failed to read back written WebM file: \(error.localizedDescription)")
                }
                if let expectedTags = normalizedTags, hasAnyNonEmptyTagField(expectedTags) {
                    guard let verified = readMatroskaTags(verifyData),
                          tagsMatchForReadBack(verified: verified, expected: expectedTags) else {
                        throw AudioTagEditorError.readBackVerificationFailed("WebM tags did not match written payload.")
                    }
                }
                if finalArtworkData != nil, extractMatroskaArtwork(verifyData) == nil {
                    throw AudioTagEditorError.readBackVerificationFailed("WebM cover attachment missing on read-back.")
                }
            default:
                throw AudioTagEditorError.unsupportedFormat(ext)
            }

            // Confirm the source file still exists and was not concurrently modified while writing.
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

    private static func writeStreamingHeaderFormat(
        ext: String,
        sourceURL url: URL,
        tempURL: URL,
        initialSize: UInt64,
        tags: AudioTagPayload?,
        artworkData: Data?,
        artworkIsPng: Bool
    ) throws {
        let fm = FileManager.default
        let newHeader: Data
        let audioOffset: UInt64

        switch ext {
        case "flac":
            let (headerData, offset) = try readFlacHeaderSection(from: url)
            guard offset < initialSize else {
                throw AudioTagEditorError.malformedContainer("FLAC file contains no audio frames.")
            }
            var working = headerData
            if let tags {
                working = try buildUpdatedFlacHeader(working, tags: tags)
            }
            if let artworkData {
                working = try buildUpdatedFlacArtworkHeader(working, imageData: artworkData, isPng: artworkIsPng)
            }
            newHeader = working
            audioOffset = offset
        case "mp3":
            let (headerData, offset) = try readID3HeaderSection(from: url)
            guard offset < initialSize else {
                throw AudioTagEditorError.malformedContainer("MP3 file contains no audio frames.")
            }
            var working = headerData
            if let tags {
                working = try buildUpdatedID3Header(working, tags: tags)
            }
            if let artworkData {
                working = try buildUpdatedID3ArtworkHeader(working, imageData: artworkData, isPng: artworkIsPng)
            }
            newHeader = working
            audioOffset = offset
        default:
            throw AudioTagEditorError.unsupportedFormat(ext)
        }

        let expectedAudioBytes = initialSize - audioOffset
        let expectedFinalSize = UInt64(newHeader.count) + expectedAudioBytes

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
            if let tags {
                let verifyTags = try readFlacVorbisComments(verifyHeader)
                guard tagsMatchForReadBack(verified: verifyTags, expected: tags) else {
                    throw AudioTagEditorError.readBackVerificationFailed("FLAC tags did not match written payload.")
                }
            }
            if artworkData != nil {
                guard flacHeaderContainsPicture(verifyHeader) else {
                    throw AudioTagEditorError.readBackVerificationFailed("FLAC picture block missing on read-back.")
                }
            }
        case "mp3":
            let (verifyHeader, verifyAudioOffset) = try readID3HeaderSection(from: tempURL)
            guard verifyAudioOffset == UInt64(newHeader.count) else {
                throw AudioTagEditorError.readBackVerificationFailed("ID3 audio offset changed on read-back.")
            }
            if let tags {
                let id3MajorVersion: UInt8 = verifyHeader.count >= 4 ? verifyHeader[3] : 4
                guard let verifyTags = readID3v2Tags(verifyHeader),
                      tagsMatchForReadBack(verified: verifyTags, expected: tags, id3MajorVersion: id3MajorVersion) else {
                    throw AudioTagEditorError.readBackVerificationFailed("ID3 tags did not match written payload.")
                }
            }
            if artworkData != nil {
                guard id3HeaderContainsAPIC(verifyHeader) else {
                    throw AudioTagEditorError.readBackVerificationFailed("ID3 APIC frame missing on read-back.")
                }
            }
        default:
            break
        }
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
        var output = try buildUpdatedFlacArtworkHeader(headerOnly, imageData: jpegData, isPng: false)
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
        var output = try buildUpdatedID3ArtworkHeader(existingHeader, imageData: jpegData, isPng: false)
        output.append(contentsOf: bytes[audioOffset...])
        return output
    }

    /// Validates artwork bytes before embedding: JPEG and PNG pass through with exact MIME detection;
    /// WebP/GIF are transcoded to JPEG so container MIME/type codes (`image/jpeg`, `covr` type 13) stay accurate;
    /// unrecognized or undecodable bytes fail closed.
    private static func prepareArtworkForEmbedding(_ rawData: Data) throws -> (data: Data, isPng: Bool) {
        guard rawData.count >= 4 else {
            throw AudioTagEditorError.malformedContainer("Artwork data is not a recognized image format.")
        }
        enum DetectedFormat { case jpeg, png, needsTranscode, unknown }
        let format: DetectedFormat = rawData.withUnsafeBytes { rawBuf in
            let bytes = rawBuf.bindMemory(to: UInt8.self)
            guard bytes.count >= 4 else { return .unknown }
            if bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47 {
                return .png
            }
            if bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF {
                return .jpeg
            }
            if bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x38 {
                return .needsTranscode
            }
            if bytes.count >= 12,
               bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46,
               bytes[8] == 0x57 && bytes[9] == 0x45 && bytes[10] == 0x42 && bytes[11] == 0x50 {
                return .needsTranscode
            }
            return .unknown
        }
        switch format {
        case .png:
            return (rawData, true)
        case .jpeg:
            return (rawData, false)
        case .needsTranscode:
            guard let transcoded = normalizeCoverImage(rawData) else {
                throw AudioTagEditorError.malformedContainer("Artwork image could not be decoded into JPEG or PNG.")
            }
            return transcoded
        case .unknown:
            throw AudioTagEditorError.malformedContainer("Artwork data is not a recognized image format.")
        }
    }

    /// Returns `true` if `data` starts with a recognized JPEG, PNG, WebP, or GIF image signature.
    public static func hasRecognizedImageSignature(_ data: Data) -> Bool {
        guard data.count >= 4 else { return false }
        return data.withUnsafeBytes { rawBuf in
            let bytes = rawBuf.bindMemory(to: UInt8.self)
            guard bytes.count >= 4 else { return false }
            // JPEG: FF D8 FF
            if bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF { return true }
            // PNG: 89 50 4E 47
            if bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47 { return true }
            // GIF: 47 49 46 38 ("GIF8")
            if bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x38 { return true }
            // WebP: RIFF....WEBP
            if bytes.count >= 12,
               bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46,
               bytes[8] == 0x57 && bytes[9] == 0x45 && bytes[10] == 0x42 && bytes[11] == 0x50 {
                return true
            }
            return false
        }
    }

    /// Compares read-back tags against the requested write payload.
    /// Empty `expected.lyrics` preserves existing embedded lyrics on disk, so `verified.lyrics`
    /// is asserted only when `expected.lyrics` is non-empty.
    static func tagsMatchForReadBack(
        verified: AudioTagPayload,
        expected: AudioTagPayload,
        requireNumericIndicesOnly: Bool = false,
        id3MajorVersion: UInt8? = nil
    ) -> Bool {
        let yearMatches: Bool = {
            if verified.year == expected.year { return true }
            guard let id3MajorVersion else { return false }
            let trimmedExpected = expected.year.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedVerified = verified.year.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedVerified == trimmedExpected { return true }
            guard let canonical = ReleaseDateParser.parseReleaseDate(trimmedExpected) else {
                return false
            }
            if id3MajorVersion == 3 {
                // ID3v2.3 stores TYER (YYYY) + TDAT (DDMM), so YYYY-MM persists as YYYY.
                let parts = canonical.split(separator: "-")
                let expectedID3v23 = parts.count == 2 ? String(parts[0]) : canonical
                return trimmedVerified == expectedID3v23
            }
            return trimmedVerified == canonical
        }()
        guard verified.title == expected.title,
              verified.artist == expected.artist,
              verified.album == expected.album,
              yearMatches,
              verified.albumArtist == expected.albumArtist,
              verified.genre == expected.genre else {
            return false
        }
        if requireNumericIndicesOnly {
            guard verified.trackNumber == normalizedMP4IndexPairString(expected.trackNumber),
                  verified.discNumber == normalizedMP4IndexPairString(expected.discNumber) else {
                return false
            }
        } else {
            guard verified.trackNumber == expected.trackNumber,
                  verified.discNumber == expected.discNumber else {
                return false
            }
        }
        if !expected.lyrics.isEmpty && verified.lyrics != expected.lyrics {
            return false
        }
        return true
    }

    static func hasAnyNonEmptyTagField(_ tags: AudioTagPayload) -> Bool {
        !tags.title.isEmpty
            || !tags.artist.isEmpty
            || !tags.album.isEmpty
            || !tags.year.isEmpty
            || !tags.trackNumber.isEmpty
            || !tags.albumArtist.isEmpty
            || !tags.genre.isEmpty
            || !tags.discNumber.isEmpty
            || !tags.lyrics.isEmpty
    }

    private static func normalizedMP4IndexPairString(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let parts = trimmed.split(separator: "/")
        guard let first = parts.first,
              let num = Int(first.trimmingCharacters(in: .whitespaces)),
              num > 0 else {
            return ""
        }
        let clampedNum = min(num, Int(UInt16.max))
        let tot = parts.count > 1 ? (Int(parts[1].trimmingCharacters(in: .whitespaces)) ?? 0) : 0
        let clampedTot = min(max(0, tot), Int(UInt16.max))
        return clampedTot > 0 ? "\(clampedNum)/\(clampedTot)" : String(clampedNum)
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
