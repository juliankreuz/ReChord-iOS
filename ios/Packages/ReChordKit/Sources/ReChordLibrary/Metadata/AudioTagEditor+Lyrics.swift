// ReChordLibrary — Embedded lyrics reader (FLAC Vorbis, MP3 ID3v2 USLT/TXXX, AVAsset)
// and crash-safe streaming lyrics writer (FLAC & MP3) preserving all existing tags & artwork.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import AVFoundation
import Foundation
import ReChordCore

extension AudioTagEditor {
    public static let maxEmbeddedLyricsChars = LyricsSerializer.maxLyricsChars * 2
    static let managedVorbisLyricsKeys: Set<String> = [
        "LYRICS",
        "UNSYNCEDLYRICS",
        "UNSYNCED LYRICS",
        LyricsSerializer.wordLyricsTagField.uppercased(),
    ]

    /// Returns true if the given song supports atomic lossless in-file lyrics embedding
    /// (`.flac`, `.mp3`, `.m4a`, `.m4b`, `.mp4`, `.alac`, `.webm`, `.ogg`, `.oga`, `.opus`).
    public static func canEmbedLyrics(for song: Song) -> Bool {
        guard !LyricsSerializer.isCueVirtualSlice(song), !song.isCueSplitTrack, let url = song.localURL else {
            return false
        }
        return canWrite(url: url)
    }

    // MARK: - Embedded Lyrics Reading

    /// Reads embedded lyrics off the main thread from FLAC / Ogg / Opus (`RECHORD_LYRICS` / `LYRICS` / `UNSYNCEDLYRICS`),
    /// MP3 (`TXXX:RECHORD_LYRICS` / `USLT`), WebM/Matroska (`LYRICS`), MP4/M4A/M4B/ALAC (`©lyr`), or AVFoundation-supported containers.
    /// Prefers word-timed `RECHORD_LYRICS` over standard lyrics. Fails closed (`nil`) on missing/corrupt data.
    public static func readEmbeddedLyrics(from url: URL) async -> String? {
        let ext = url.pathExtension.lowercased()
        if ext == "flac" {
            let flacResult: String? = await Task.detached(priority: .userInitiated) {
                guard let (header, _) = try? readFlacHeaderSection(from: url) else { return nil }
                return readFlacEmbeddedLyrics(header)
            }.value
            if let flacResult {
                return flacResult
            }
        } else if ext == "mp3" {
            let mp3Result: String? = await Task.detached(priority: .userInitiated) {
                guard let (header, _) = try? readID3HeaderSection(from: url), !header.isEmpty else { return nil }
                return readID3v2EmbeddedLyrics(header)
            }.value
            if let mp3Result {
                return mp3Result
            }
        } else if ext == "webm" {
            return await Task.detached(priority: .userInitiated) {
                guard let rawLyrics = readMatroskaTags(from: url)?.lyrics else { return nil }
                return sanitizedLyrics(rawLyrics)
            }.value
        } else if ext == "ogg" || ext == "oga" || ext == "opus" {
            return await Task.detached(priority: .userInitiated) {
                guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]) else { return nil }
                return readOggEmbeddedLyrics(data)
            }.value
        } else if ext == "m4a" || ext == "mp4" || ext == "m4b" || ext == "alac" {
            let mp4Result: String? = await Task.detached(priority: .userInitiated) {
                guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]),
                      let rawLyrics = readMP4Tags(data)?.lyrics else { return nil }
                return sanitizedLyrics(rawLyrics)
            }.value
            if let mp4Result {
                return mp4Result
            }
        }
        return await readLyricsViaAVAsset(url: url)
    }

    /// Pure in-memory FLAC Vorbis Comment embedded lyrics extractor.
    public static func readFlacEmbeddedLyrics(_ rawData: Data) -> String? {
        let bytes = [UInt8](rawData)
        guard let flacOffset = try? locateFlacSignature(in: bytes) else { return nil }
        var offset = flacOffset + 4
        while offset + 4 <= bytes.count {
            let headerByte = bytes[offset]
            let isLast = (headerByte & 0x80) != 0
            let blockType = headerByte & 0x7F
            let blockLen = (Int(bytes[offset + 1]) << 16) | (Int(bytes[offset + 2]) << 8) | Int(bytes[offset + 3])
            offset += 4
            guard offset + blockLen <= bytes.count else { return nil }
            if blockType == 4 {
                return extractVorbisLyrics(Array(bytes[offset..<(offset + blockLen)]))
            }
            offset += blockLen
            if isLast { break }
        }
        return nil
    }

    /// Pure in-memory MP3 ID3v2.3/v2.4 embedded lyrics extractor (`TXXX:RECHORD_LYRICS` preferred over `USLT`).
    public static func readID3v2EmbeddedLyrics(_ rawData: Data) -> String? {
        let bytes = [UInt8](rawData)
        guard bytes.count >= 10, bytes[0] == 0x49, bytes[1] == 0x44, bytes[2] == 0x33 else {
            return nil
        }
        let version = bytes[3]
        let flags = bytes[5]
        guard version == 3 || version == 4, (flags & 0x80) == 0 else {
            return nil
        }
        let tagSize = decodeSynchsafe(bytes[6], bytes[7], bytes[8], bytes[9])
        let end = min(bytes.count, 10 + tagSize)
        var offset = 10

        if (flags & 0x40) != 0 {
            guard offset + 4 <= end else { return nil }
            if version == 4 {
                let extSize = decodeSynchsafe(bytes[offset], bytes[offset + 1], bytes[offset + 2], bytes[offset + 3])
                guard extSize >= 6, offset + extSize <= end else { return nil }
                offset += extSize
            } else {
                let extSize = readUInt32BE(bytes, at: offset)
                guard extSize >= 0, offset + 4 + extSize <= end else { return nil }
                offset += 4 + extSize
            }
        }

        let wordField = LyricsSerializer.wordLyricsTagField.uppercased()
        var wordLyrics: String?
        var usltLyrics: String?

        while offset + 10 <= end {
            if bytes[offset] == 0x00 { break }
            guard let frameId = String(bytes: bytes[offset..<(offset + 4)], encoding: .ascii),
                  isValidID3FrameID(frameId) else {
                break
            }
            let frameSize = (version == 4)
                ? decodeSynchsafe(bytes[offset + 4], bytes[offset + 5], bytes[offset + 6], bytes[offset + 7])
                : readUInt32BE(bytes, at: offset + 4)
            let frameHeaderOffset = offset
            offset += 10
            guard frameSize > 0, offset + frameSize <= end else { break }
            let frameEnd = offset + frameSize

            if let bodyRange = id3FrameBodyRange(
                bytes: bytes,
                frameHeaderOffset: frameHeaderOffset,
                frameSize: frameSize,
                version: version
            ) {
                let frameData = Array(bytes[bodyRange])
                if frameId == "TXXX" {
                    if let (desc, val) = decodeID3TXXX(frameData),
                       desc.uppercased() == wordField,
                       let cleaned = sanitizedLyrics(val) {
                        wordLyrics = cleaned
                    }
                } else if frameId == "USLT", usltLyrics == nil {
                    if let decoded = decodeID3USLT(frameData),
                       let cleaned = sanitizedLyrics(decoded) {
                        usltLyrics = cleaned
                    }
                }
            }
            offset = frameEnd
        }
        return wordLyrics ?? usltLyrics
    }

    // MARK: - Embedded Lyrics Writing

    /// Atomically embeds lyrics off the main thread into standalone FLAC (`LYRICS` + optional `RECHORD_LYRICS`)
    /// or MP3 (`USLT` + optional `TXXX:RECHORD_LYRICS`) while preserving all existing tags, artwork, and audio bytes.
    public static func writeLyrics(
        plainOrSynced: String,
        enhancedLrc: String? = nil,
        to url: URL,
        for song: Song? = nil
    ) async throws {
        if let song, song.isCueSplitTrack || LyricsSerializer.isCueVirtualSlice(song) {
            throw AudioTagEditorError.cueSplitTrackUnsupported
        }
        let ext = url.pathExtension.lowercased()
        guard canWrite(url: url) else {
            throw AudioTagEditorError.unsupportedFormat(ext)
        }
        let trimSet = CharacterSet(charactersIn: "\0").union(.whitespacesAndNewlines)
        let cleanPlain = plainOrSynced.trimmingCharacters(in: trimSet)
        guard !cleanPlain.isEmpty else {
            throw AudioTagEditorError.malformedContainer("Lyrics text is empty.")
        }
        guard cleanPlain.count <= maxEmbeddedLyricsChars else {
            throw AudioTagEditorError.malformedContainer("Lyrics text exceeds maximum allowed length.")
        }
        let cleanEnhanced: String? = {
            guard let raw = enhancedLrc?.trimmingCharacters(in: trimSet),
                  !raw.isEmpty,
                  raw.count <= maxEmbeddedLyricsChars else {
                return nil
            }
            return raw
        }()
        let expectedReadBack = cleanEnhanced ?? cleanPlain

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
                .appendingPathComponent(".\(url.lastPathComponent).rechord-lyr-tmp-\(UUID().uuidString)")
            var swapSucceeded = false
            defer {
                if !swapSucceeded {
                    try? fm.removeItem(at: tempURL)
                }
            }

            if ext == "m4a" || ext == "mp4" || ext == "m4b" || ext == "alac" || ext == "webm" || ext == "ogg" || ext == "oga" || ext == "opus" {
                guard initialSize <= Self.maxInMemoryContainerBytes else {
                    throw AudioTagEditorError.malformedContainer("Container exceeds 256 MB in-memory lyrics rewrite ceiling.")
                }
                let raw: Data
                do {
                    raw = try Data(contentsOf: url, options: [.mappedIfSafe])
                } catch {
                    throw AudioTagEditorError.ioFailed(error.localizedDescription)
                }
                let updated: Data
                if ext == "webm" {
                    updated = try rewriteMatroskaLyrics(raw, lyrics: expectedReadBack)
                } else if ext == "ogg" || ext == "oga" || ext == "opus" {
                    updated = try rewriteOggLyrics(raw, plainOrSynced: cleanPlain, enhancedLrc: cleanEnhanced)
                } else {
                    updated = try rewriteMP4Lyrics(raw, lyrics: expectedReadBack)
                }
                do {
                    try updated.write(to: tempURL, options: .atomic)
                } catch {
                    throw AudioTagEditorError.ioFailed(error.localizedDescription)
                }
                let writtenSize = ((try? fm.attributesOfItem(atPath: tempURL.path))?[.size] as? NSNumber)?.uint64Value ?? 0
                guard writtenSize == UInt64(updated.count) else {
                    throw AudioTagEditorError.readBackVerificationFailed("Written \(ext.uppercased()) temp file size mismatch.")
                }
                let verifyData: Data
                do {
                    verifyData = try Data(contentsOf: tempURL, options: [.mappedIfSafe])
                } catch {
                    throw AudioTagEditorError.readBackVerificationFailed("Failed to read back written \(ext.uppercased()) file: \(error.localizedDescription)")
                }
                if ext == "webm" {
                    guard let verified = readMatroskaTags(verifyData)?.lyrics,
                          sanitizedLyrics(verified) == expectedReadBack else {
                        throw AudioTagEditorError.readBackVerificationFailed("WebM lyrics did not match written payload.")
                    }
                } else if ext == "ogg" || ext == "oga" || ext == "opus" {
                    guard readOggEmbeddedLyrics(verifyData) == expectedReadBack else {
                        throw AudioTagEditorError.readBackVerificationFailed("Ogg/Opus lyrics did not match written payload.")
                    }
                } else {
                    guard let verified = readMP4Tags(verifyData)?.lyrics,
                          sanitizedLyrics(verified) == expectedReadBack else {
                        throw AudioTagEditorError.readBackVerificationFailed("MP4 lyrics did not match written payload.")
                    }
                }
            } else {
                let newHeader: Data
                let audioOffset: UInt64

                switch ext {
                case "flac":
                    let (headerData, offset) = try readFlacHeaderSection(from: url)
                    guard offset < initialSize else {
                        throw AudioTagEditorError.malformedContainer("FLAC file contains no audio frames.")
                    }
                    newHeader = try buildUpdatedFlacLyricsHeader(
                        headerData,
                        plainOrSynced: cleanPlain,
                        enhancedLrc: cleanEnhanced
                    )
                    audioOffset = offset
                case "mp3":
                    let (headerData, offset) = try readID3HeaderSection(from: url)
                    guard offset < initialSize else {
                        throw AudioTagEditorError.malformedContainer("MP3 file contains no audio frames.")
                    }
                    newHeader = try buildUpdatedID3LyricsHeader(
                        headerData,
                        plainOrSynced: cleanPlain,
                        enhancedLrc: cleanEnhanced
                    )
                    audioOffset = offset
                default:
                    throw AudioTagEditorError.unsupportedFormat(ext)
                }

                let expectedAudioBytes = initialSize - audioOffset
                let expectedFinalSize = UInt64(newHeader.count) + expectedAudioBytes

                do {
                    guard fm.createFile(atPath: tempURL.path, contents: nil) else {
                        throw AudioTagEditorError.ioFailed("Unable to create temporary file for atomic lyrics write.")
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

                // Read-back verification BEFORE touching the original file.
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
                    guard readFlacEmbeddedLyrics(verifyHeader) == expectedReadBack else {
                        throw AudioTagEditorError.readBackVerificationFailed("FLAC lyrics did not match written payload.")
                    }
                case "mp3":
                    let (verifyHeader, verifyAudioOffset) = try readID3HeaderSection(from: tempURL)
                    guard verifyAudioOffset == UInt64(newHeader.count) else {
                        throw AudioTagEditorError.readBackVerificationFailed("ID3 audio offset changed on read-back.")
                    }
                    guard readID3v2EmbeddedLyrics(verifyHeader) == expectedReadBack else {
                        throw AudioTagEditorError.readBackVerificationFailed("ID3 lyrics did not match written payload.")
                    }
                default:
                    break
                }
            }

            // Confirm the source file was not concurrently modified while streaming.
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

    /// Pure in-memory FLAC lyrics rewriter (preserving all metadata blocks, Vorbis comments, artwork & audio frames).
    public static func rewriteFlacLyrics(
        _ rawData: Data,
        plainOrSynced: String,
        enhancedLrc: String? = nil
    ) throws -> Data {
        let bytes = [UInt8](rawData)
        let (headerOnly, audioStartOffset) = try parseFlacHeaderBounds(in: bytes)
        guard audioStartOffset < bytes.count else {
            throw AudioTagEditorError.malformedContainer("FLAC container contains no audio frames.")
        }
        let trimSet = CharacterSet(charactersIn: "\0").union(.whitespacesAndNewlines)
        var output = try buildUpdatedFlacLyricsHeader(
            headerOnly,
            plainOrSynced: plainOrSynced.trimmingCharacters(in: trimSet),
            enhancedLrc: enhancedLrc?.trimmingCharacters(in: trimSet)
        )
        output.append(contentsOf: bytes[audioStartOffset..<bytes.count])
        return output
    }

    /// Pure in-memory MP3 ID3v2.3/v2.4 lyrics rewriter (preserving all non-lyrics frames & audio frames).
    public static func rewriteID3v2Lyrics(
        _ rawData: Data,
        plainOrSynced: String,
        enhancedLrc: String? = nil
    ) throws -> Data {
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
        let trimSet = CharacterSet(charactersIn: "\0").union(.whitespacesAndNewlines)
        var output = try buildUpdatedID3LyricsHeader(
            existingHeader,
            plainOrSynced: plainOrSynced.trimmingCharacters(in: trimSet),
            enhancedLrc: enhancedLrc?.trimmingCharacters(in: trimSet)
        )
        if audioOffset < bytes.count {
            output.append(contentsOf: bytes[audioOffset..<bytes.count])
        }
        return output
    }

    // MARK: - Header Builders & Parsers

    static func buildUpdatedFlacLyricsHeader(
        _ headerData: Data,
        plainOrSynced: String,
        enhancedLrc: String?
    ) throws -> Data {
        guard !plainOrSynced.isEmpty else {
            throw AudioTagEditorError.malformedContainer("Lyrics text is empty.")
        }
        let bytes = [UInt8](headerData)
        let flacStart = try locateFlacSignature(in: bytes)

        struct Block {
            let type: UInt8
            let payload: Data
        }

        var blocks: [Block] = []
        var existingVorbisBytes: [UInt8]?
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
                if existingVorbisBytes == nil {
                    existingVorbisBytes = slice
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

        let newVorbis = buildVorbisCommentWithLyrics(
            existingBytes: existingVorbisBytes,
            plainOrSynced: plainOrSynced,
            enhancedLrc: enhancedLrc
        )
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

    private static func buildVorbisCommentWithLyrics(
        existingBytes: [UInt8]?,
        plainOrSynced: String,
        enhancedLrc: String?
    ) -> Data {
        var vendor = Data("ReChord iOS".utf8)
        var preserved: [Data] = []

        if let bytes = existingBytes, bytes.count >= 8 {
            var pos = 0
            let vendorLen = Int(readUInt32LE(bytes, at: pos))
            pos += 4
            if vendorLen >= 0, pos + vendorLen + 4 <= bytes.count {
                if vendorLen > 0 {
                    vendor = Data(bytes[pos..<(pos + vendorLen)])
                }
                pos += vendorLen
                let count = min(Int(readUInt32LE(bytes, at: pos)), 65_536)
                pos += 4
                for _ in 0..<count {
                    guard pos + 4 <= bytes.count else { break }
                    let len = Int(readUInt32LE(bytes, at: pos))
                    pos += 4
                    guard len >= 0, pos + len <= bytes.count else { break }
                    let rawSlice = bytes[pos..<(pos + len)]
                    pos += len
                    if let comment = String(bytes: rawSlice, encoding: .utf8),
                       let eq = comment.firstIndex(of: "=") {
                        let key = comment[..<eq].uppercased()
                        if managedVorbisLyricsKeys.contains(key) {
                            continue
                        }
                    }
                    preserved.append(Data(rawSlice))
                }
            }
        }

        preserved.append(Data("LYRICS=\(plainOrSynced)".utf8))
        if let enhanced = enhancedLrc, !enhanced.isEmpty {
            preserved.append(Data("\(LyricsSerializer.wordLyricsTagField)=\(enhanced)".utf8))
        }

        var data = Data()
        appendUInt32LE(&data, UInt32(vendor.count))
        data.append(vendor)
        appendUInt32LE(&data, UInt32(preserved.count))
        for comment in preserved {
            appendUInt32LE(&data, UInt32(comment.count))
            data.append(comment)
        }
        return data
    }

    static func buildUpdatedID3LyricsHeader(
        _ existingHeaderData: Data,
        plainOrSynced: String,
        enhancedLrc: String?
    ) throws -> Data {
        guard !plainOrSynced.isEmpty else {
            throw AudioTagEditorError.malformedContainer("Lyrics text is empty.")
        }
        let bytes = [UInt8](existingHeaderData)
        var targetVersion: UInt8 = 4
        var preservedFrames = Data()
        let wordField = LyricsSerializer.wordLyricsTagField.uppercased()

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

                var shouldDrop = (frameId == "USLT")
                if frameId == "TXXX",
                   let bodyRange = id3FrameBodyRange(
                       bytes: bytes,
                       frameHeaderOffset: offset,
                       frameSize: frameSize,
                       version: version
                   ) {
                    let payloadSlice = Array(bytes[bodyRange])
                    if let (desc, _) = decodeID3TXXX(payloadSlice), desc.uppercased() == wordField {
                        shouldDrop = true
                    }
                }
                if !shouldDrop {
                    preservedFrames.append(contentsOf: bytes[offset..<(offset + frameTotal)])
                }
                offset += frameTotal
            }
        }

        var frames = preservedFrames
        let usltPayload = encodeID3USLT(lyrics: plainOrSynced, version: targetVersion)
        appendID3Frame(id: "USLT", payload: usltPayload, version: targetVersion, to: &frames)

        if let enhanced = enhancedLrc, !enhanced.isEmpty {
            let txxxPayload = encodeID3TXXX(
                description: LyricsSerializer.wordLyricsTagField,
                value: enhanced,
                version: targetVersion
            )
            appendID3Frame(id: "TXXX", payload: txxxPayload, version: targetVersion, to: &frames)
        }

        guard frames.count <= 0x0FFFFFFF else {
            throw AudioTagEditorError.malformedContainer("ID3v2 tag exceeds 256 MiB synchsafe limit.")
        }

        var output = Data("ID3".utf8)
        output.append(contentsOf: [targetVersion, 0x00, 0x00])
        output.append(contentsOf: encodeSynchsafe(frames.count))
        output.append(frames)
        return output
    }

    /// Computes the decoded body range of an ID3v2.3/v2.4 frame after skipping optional grouping
    /// and data-length-indicator prefix bytes; returns `nil` for unsupported compressed/encrypted/unsynced frames.
    static func id3FrameBodyRange(
        bytes: [UInt8],
        frameHeaderOffset offset: Int,
        frameSize: Int,
        version: UInt8
    ) -> Range<Int>? {
        guard offset + 10 + frameSize <= bytes.count, frameSize > 0 else { return nil }
        let flagByte1 = bytes[offset + 9]
        var bodyStart = offset + 10
        let frameEnd = bodyStart + frameSize

        if version == 3 {
            let compressed = (flagByte1 & 0x80) != 0
            let encrypted = (flagByte1 & 0x40) != 0
            let grouped = (flagByte1 & 0x20) != 0
            if compressed || encrypted { return nil }
            if grouped { bodyStart += 1 }
        } else {
            let grouped = (flagByte1 & 0x40) != 0
            let compressed = (flagByte1 & 0x08) != 0
            let encrypted = (flagByte1 & 0x04) != 0
            let unsynced = (flagByte1 & 0x02) != 0
            let hasDataLength = (flagByte1 & 0x01) != 0
            if compressed || encrypted || unsynced { return nil }
            if grouped { bodyStart += 1 }
            if hasDataLength { bodyStart += 4 }
        }
        guard bodyStart < frameEnd else { return nil }
        return bodyStart..<frameEnd
    }

    private static func appendID3Frame(id: String, payload: Data, version: UInt8, to frames: inout Data) {
        frames.append(contentsOf: id.utf8)
        if version == 4 {
            frames.append(contentsOf: encodeSynchsafe(payload.count))
        } else {
            frames.append(contentsOf: encodeUInt32BE(payload.count))
        }
        frames.append(contentsOf: [0x00, 0x00])
        frames.append(payload)
    }

    private static func encodeID3USLT(lyrics: String, version: UInt8) -> Data {
        var payload = Data()
        if version == 4 {
            payload.append(0x03) // UTF-8
            payload.append(contentsOf: "eng".utf8)
            payload.append(0x00) // empty description terminator
            payload.append(contentsOf: lyrics.utf8)
        } else {
            payload.append(0x01) // UTF-16 with BOM
            payload.append(contentsOf: "eng".utf8)
            payload.append(contentsOf: [0x00, 0x00]) // empty UTF-16 description terminator
            payload.append(contentsOf: [0xFF, 0xFE]) // LE BOM
            if let utf16 = lyrics.data(using: .utf16LittleEndian) {
                payload.append(utf16)
            }
        }
        return payload
    }

    private static func encodeID3TXXX(description: String, value: String, version: UInt8) -> Data {
        var payload = Data()
        if version == 4 {
            payload.append(0x03)
            payload.append(contentsOf: description.utf8)
            payload.append(0x00)
            payload.append(contentsOf: value.utf8)
        } else {
            payload.append(0x01)
            payload.append(contentsOf: [0xFF, 0xFE])
            if let descBytes = description.data(using: .utf16LittleEndian) {
                payload.append(descBytes)
            }
            payload.append(contentsOf: [0x00, 0x00])
            payload.append(contentsOf: [0xFF, 0xFE])
            if let valBytes = value.data(using: .utf16LittleEndian) {
                payload.append(valBytes)
            }
        }
        return payload
    }

    private static func extractVorbisLyrics(_ bytes: [UInt8]) -> String? {
        var pos = 0
        guard pos + 4 <= bytes.count else { return nil }
        let vendorLen = Int(readUInt32LE(bytes, at: pos))
        pos += 4
        guard vendorLen >= 0, pos + vendorLen + 4 <= bytes.count else { return nil }
        pos += vendorLen
        let count = min(Int(readUInt32LE(bytes, at: pos)), 65_536)
        pos += 4

        let wordField = LyricsSerializer.wordLyricsTagField.uppercased()
        var wordLyrics: String?
        var standardLyrics: String?
        var unsyncedLyrics: String?

        for _ in 0..<count {
            guard pos + 4 <= bytes.count else { break }
            let len = Int(readUInt32LE(bytes, at: pos))
            pos += 4
            guard len >= 0, pos + len <= bytes.count else { break }
            let rawSlice = bytes[pos..<(pos + len)]
            pos += len
            guard let comment = String(bytes: rawSlice, encoding: .utf8),
                  let eq = comment.firstIndex(of: "=") else {
                continue
            }
            let key = comment[..<eq].uppercased()
            let val = String(comment[comment.index(after: eq)...])
            switch key {
            case wordField:
                if wordLyrics == nil { wordLyrics = sanitizedLyrics(val) }
            case "LYRICS":
                if standardLyrics == nil { standardLyrics = sanitizedLyrics(val) }
            case "UNSYNCEDLYRICS", "UNSYNCED LYRICS":
                if unsyncedLyrics == nil { unsyncedLyrics = sanitizedLyrics(val) }
            default:
                break
            }
        }
        return wordLyrics ?? standardLyrics ?? unsyncedLyrics
    }

    private static func decodeID3USLT(_ bytes: [UInt8]) -> String? {
        guard bytes.count >= 5 else { return nil }
        let encoding = bytes[0]
        // Bytes 1..3 are the 3-char ISO-639-2 language code; content descriptor starts at byte 4.
        let descStart = 4
        guard let textStart = findID3StringTerminatorEnd(in: bytes, from: descStart, encoding: encoding),
              textStart < bytes.count else {
            return nil
        }
        return decodeID3EncodedBytes(Data(bytes[textStart..<bytes.count]), encoding: encoding)
    }

    static func decodeID3TXXX(_ bytes: [UInt8]) -> (description: String, value: String)? {
        guard bytes.count >= 3 else { return nil }
        let encoding = bytes[0]
        let descStart = 1
        guard let valueStart = findID3StringTerminatorEnd(in: bytes, from: descStart, encoding: encoding) else {
            return nil
        }
        let termWidth = (encoding == 0x01 || encoding == 0x02) ? 2 : 1
        let descEnd = max(descStart, valueStart - termWidth)
        let desc = decodeID3EncodedBytes(Data(bytes[descStart..<descEnd]), encoding: encoding) ?? ""
        guard valueStart < bytes.count else { return (desc, "") }
        let val = decodeID3EncodedBytes(Data(bytes[valueStart..<bytes.count]), encoding: encoding) ?? ""
        return (desc, val)
    }

    private static func findID3StringTerminatorEnd(in bytes: [UInt8], from start: Int, encoding: UInt8) -> Int? {
        if encoding == 0x01 || encoding == 0x02 {
            var i = start
            while i + 1 < bytes.count {
                if bytes[i] == 0x00 && bytes[i + 1] == 0x00 {
                    return i + 2
                }
                i += 2
            }
            return nil
        } else {
            var i = start
            while i < bytes.count {
                if bytes[i] == 0x00 {
                    return i + 1
                }
                i += 1
            }
            return nil
        }
    }

    private static func decodeID3EncodedBytes(_ data: Data, encoding: UInt8) -> String? {
        let str: String?
        switch encoding {
        case 0x00:
            str = String(data: data, encoding: .isoLatin1)
        case 0x01:
            str = String(data: data, encoding: .utf16) ?? String(data: data, encoding: .utf16LittleEndian)
        case 0x02:
            str = String(data: data, encoding: .utf16BigEndian)
        case 0x03:
            str = String(data: data, encoding: .utf8)
        default:
            str = String(data: data, encoding: .utf8)
        }
        return str?.trimmingCharacters(in: CharacterSet(charactersIn: "\0").union(.whitespacesAndNewlines))
    }

    private static func readLyricsViaAVAsset(url: URL) async -> String? {
        let asset = AVURLAsset(url: url)
        let wordField = LyricsSerializer.wordLyricsTagField.uppercased()
        if let formats = try? await asset.load(.availableMetadataFormats) {
            var standardLyrics: String?
            for format in formats {
                guard let items = try? await asset.loadMetadata(for: format) else { continue }
                for item in items {
                    let keyStr = (item.key as? String)?.uppercased() ?? ""
                    let idStr = item.identifier?.rawValue.uppercased() ?? ""
                    if keyStr == wordField || idStr.hasSuffix(wordField) {
                        if let val = try? await item.load(.stringValue),
                           let cleaned = sanitizedLyrics(val) {
                            return cleaned
                        }
                    } else if standardLyrics == nil,
                              item.identifier == .iTunesMetadataLyrics || keyStr == "©LYR" || keyStr == "LYRICS" {
                        if let val = try? await item.load(.stringValue),
                           let cleaned = sanitizedLyrics(val) {
                            standardLyrics = cleaned
                        }
                    }
                }
            }
            if let standardLyrics {
                return standardLyrics
            }
        }
        if let raw = try? await asset.load(.lyrics), let cleaned = sanitizedLyrics(raw) {
            return cleaned
        }
        return nil
    }

    static func sanitizedLyrics(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\0").union(.whitespacesAndNewlines))
        guard !trimmed.isEmpty else { return nil }
        if trimmed.count <= maxEmbeddedLyricsChars {
            return trimmed
        }
        return String(trimmed.prefix(maxEmbeddedLyricsChars))
    }
}
