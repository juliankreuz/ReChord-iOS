import AVFoundation
import Foundation
import ImageIO
import ReChordCore

extension AudioTagEditor {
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

    static func locateFlacSignature(in bytes: [UInt8]) throws -> Int {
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

    static func parseFlacHeaderBounds(in bytes: [UInt8]) throws -> (header: Data, audioStartOffset: Int) {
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

    static func buildUpdatedFlacHeader(_ headerData: Data, tags: AudioTagPayload) throws -> Data {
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

    struct ParsedVorbisBlock {
        let vendor: Data
        let unmanagedComments: [Data]
        let payload: AudioTagPayload
    }

    static func parseVorbisCommentBlock(_ bytes: [UInt8]) -> ParsedVorbisBlock {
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
                case "ALBUMARTIST", "ALBUM_ARTIST": if result.albumArtist.isEmpty { result.albumArtist = val }
                case "ALBUM": result.album = val
                case "DATE", "YEAR": if result.year.isEmpty { result.year = val }
                case "TRACKNUMBER": result.trackNumber = val
                case "DISCNUMBER": result.discNumber = val
                case "GENRE": result.genre = val
                default: break
                }
            } else {
                if key == "LYRICS" {
                    result.lyrics = val
                }
                unmanaged.append(Data(rawSlice))
            }
        }
        return ParsedVorbisBlock(vendor: vendor, unmanagedComments: unmanaged, payload: result)
    }

    static func buildMergedVorbisCommentBlock(existing: ParsedVorbisBlock?, tags: AudioTagPayload) -> Data {
        var data = Data()
        let vendor = existing?.vendor ?? Data("ReChord iOS".utf8)
        appendUInt32LE(&data, UInt32(vendor.count))
        data.append(vendor)

        var comments: [Data] = []
        if !tags.title.isEmpty { comments.append(Data("TITLE=\(tags.title)".utf8)) }
        if !tags.artist.isEmpty { comments.append(Data("ARTIST=\(tags.artist)".utf8)) }
        if !tags.albumArtist.isEmpty { comments.append(Data("ALBUMARTIST=\(tags.albumArtist)".utf8)) }
        if !tags.album.isEmpty { comments.append(Data("ALBUM=\(tags.album)".utf8)) }
        if !tags.year.isEmpty { comments.append(Data("DATE=\(tags.year)".utf8)) }
        if !tags.trackNumber.isEmpty { comments.append(Data("TRACKNUMBER=\(tags.trackNumber)".utf8)) }
        if !tags.discNumber.isEmpty { comments.append(Data("DISCNUMBER=\(tags.discNumber)".utf8)) }
        if !tags.genre.isEmpty { comments.append(Data("GENRE=\(tags.genre)".utf8)) }
        if !tags.lyrics.isEmpty { comments.append(Data("LYRICS=\(tags.lyrics)".utf8)) }
        if let preserved = existing?.unmanagedComments {
            for raw in preserved {
                if !tags.lyrics.isEmpty,
                   let str = String(data: raw, encoding: .utf8),
                   let eq = str.firstIndex(of: "="),
                   managedVorbisLyricsKeys.contains(str[..<eq].uppercased()) {
                    continue
                }
                comments.append(raw)
            }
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
        var id3PrimaryDate: String?
        var id3FallbackDate: String?
        var id3Tdat: String?
        var rawYearText: String?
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
                if frameId == "USLT" {
                    if let lyr = decodeID3UsltFrame(frameData), result.lyrics.isEmpty {
                        result.lyrics = lyr
                    }
                } else if let text = decodeID3TextFrame(frameData) {
                    switch frameId {
                    case "TIT2": result.title = text
                    case "TPE1": result.artist = text
                    case "TPE2": result.albumArtist = text
                    case "TALB": result.album = text
                    case "TYER", "TDRC":
                        if rawYearText == nil { rawYearText = text }
                        id3PrimaryDate = ReleaseDateParser.preferMoreSpecific(id3PrimaryDate, text)
                    case "TDRL":
                        id3FallbackDate = ReleaseDateParser.preferMoreSpecific(id3FallbackDate, text)
                    case "TDAT":
                        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty { id3Tdat = trimmed }
                    case "TRCK": result.trackNumber = text
                    case "TPOS": result.discNumber = text
                    case "TCON": result.genre = text
                    default: break
                    }
                }
            }
            offset = frameEnd
        }
        if let resolvedDate = ReleaseDateParser.resolveID3ReleaseDate(
            primary: id3PrimaryDate,
            fallback: id3FallbackDate,
            tdat: id3Tdat
        ) {
            result.year = resolvedDate
        } else if let rawYearText {
            result.year = rawYearText
        }
        return result
    }

    /// Rewrites MP3 ID3v2.3/v2.4 tags while preserving every unmanaged frame (including `APIC` artwork,
    /// `TXXX`, etc.) byte-for-byte. Fails closed on unsupported/malformed headers.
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

    static func buildUpdatedID3Header(_ existingHeaderData: Data, tags: AudioTagPayload) throws -> Data {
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
                var dropForLyrics = (!tags.lyrics.isEmpty && frameId == "USLT")
                if !tags.lyrics.isEmpty,
                   frameId == "TXXX",
                   let bodyRange = id3FrameBodyRange(
                       bytes: bytes,
                       frameHeaderOffset: offset,
                       frameSize: frameSize,
                       version: version
                   ),
                   let (desc, _) = decodeID3TXXX(Array(bytes[bodyRange])),
                   desc.uppercased() == LyricsSerializer.wordLyricsTagField.uppercased() {
                    dropForLyrics = true
                }
                if !managedID3FrameIDs.contains(frameId) && !dropForLyrics {
                    // Copy unmanaged frame header + flags + payload verbatim (e.g., APIC, TXXX, existing USLT).
                    preservedFrames.append(contentsOf: bytes[offset..<(offset + frameTotal)])
                }
                offset += frameTotal
            }
        }

        var frames = Data()
        var pairs: [(String, String)] = [
            ("TIT2", tags.title),
            ("TPE1", tags.artist),
            ("TPE2", tags.albumArtist),
            ("TALB", tags.album),
            ("TRCK", tags.trackNumber),
            ("TPOS", tags.discNumber),
            ("TCON", tags.genre),
        ]
        let trimmedDate = tags.year.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedDate.isEmpty {
            if targetVersion == 3 {
                // ID3v2.3 specifies 4-digit TYER + 4-digit TDAT ("DDMM").
                if let parsed = ReleaseDateParser.parseReleaseDate(trimmedDate) {
                    let parts = parsed.split(separator: "-")
                    if let y = parts.first {
                        pairs.append(("TYER", String(y)))
                    }
                    if parts.count == 3 {
                        pairs.append(("TDAT", "\(parts[2])\(parts[1])"))
                    }
                } else {
                    pairs.append(("TYER", trimmedDate))
                }
            } else {
                let canonical = ReleaseDateParser.parseReleaseDate(trimmedDate) ?? trimmedDate
                pairs.append(("TDRC", canonical))
            }
        }
        for (id, value) in pairs where !value.isEmpty {
            let payload = encodeID3TextPayload(value, targetVersion: targetVersion)
            appendID3Frame(&frames, id: id, payload: payload, targetVersion: targetVersion)
        }
        if !tags.lyrics.isEmpty {
            let usltPayload = encodeID3UsltPayload(tags.lyrics, targetVersion: targetVersion)
            appendID3Frame(&frames, id: "USLT", payload: usltPayload, targetVersion: targetVersion)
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

    private static func encodeID3TextPayload(_ value: String, targetVersion: UInt8) -> Data {
        if targetVersion == 3 {
            var p = Data([0x01, 0xFF, 0xFE])
            if let utf16 = value.data(using: .utf16LittleEndian) {
                p.append(utf16)
            }
            return p
        } else {
            return Data([0x03]) + Data(value.utf8)
        }
    }

    private static func encodeID3UsltPayload(_ lyrics: String, targetVersion: UInt8) -> Data {
        if targetVersion == 3 {
            // encoding (0x01 UTF-16) + "eng" + empty UTF-16LE descriptor (BOM + \0\0) + UTF-16LE lyrics
            var p = Data([0x01])
            p.append(contentsOf: "eng".utf8)
            p.append(contentsOf: [0xFF, 0xFE, 0x00, 0x00, 0xFF, 0xFE])
            if let utf16 = lyrics.data(using: .utf16LittleEndian) {
                p.append(utf16)
            }
            return p
        } else {
            // encoding (0x03 UTF-8) + "eng" + empty descriptor (0x00) + UTF-8 lyrics
            var p = Data([0x03])
            p.append(contentsOf: "eng".utf8)
            p.append(0x00)
            p.append(Data(lyrics.utf8))
            return p
        }
    }

    private static func appendID3Frame(_ frames: inout Data, id: String, payload: Data, targetVersion: UInt8) {
        frames.append(contentsOf: id.utf8)
        if targetVersion == 4 {
            frames.append(contentsOf: encodeSynchsafe(payload.count))
        } else {
            frames.append(contentsOf: encodeUInt32BE(payload.count))
        }
        frames.append(contentsOf: [0x00, 0x00])
        frames.append(payload)
    }

    static func decodeID3UsltFrame(_ slice: Data) -> String? {
        let bytes = [UInt8](slice)
        // Minimum: 1 byte encoding + 3 bytes language + 1 byte descriptor terminator
        guard bytes.count >= 5 else { return nil }
        let encoding = bytes[0]
        var pos = 4
        if encoding == 0x01 || encoding == 0x02 {
            // Skip 2-byte null-terminated content descriptor
            while pos + 1 < bytes.count {
                if bytes[pos] == 0x00 && bytes[pos + 1] == 0x00 {
                    pos += 2
                    break
                }
                pos += 2
            }
        } else {
            while pos < bytes.count {
                if bytes[pos] == 0x00 {
                    pos += 1
                    break
                }
                pos += 1
            }
        }
        guard pos < bytes.count else { return nil }
        let body = Data(bytes[pos..<bytes.count])
        let str: String?
        switch encoding {
        case 0x00: str = String(data: body, encoding: .isoLatin1)
        case 0x01: str = String(data: body, encoding: .utf16)
        case 0x02: str = String(data: body, encoding: .utf16BigEndian)
        case 0x03: str = String(data: body, encoding: .utf8)
        default: str = String(data: body, encoding: .utf8)
        }
        return str?.trimmingCharacters(in: CharacterSet(charactersIn: "\0").union(.whitespacesAndNewlines))
    }

    static func isValidID3FrameID(_ id: String) -> Bool {
        id.count == 4 && id.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 0x41 && scalar.value <= 0x5A) // A-Z
                || (scalar.value >= 0x30 && scalar.value <= 0x39) // 0-9
        }
    }

    static func decodeID3TextFrame(_ slice: Data) -> String? {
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

    static func decodeSynchsafe(_ b0: UInt8, _ b1: UInt8, _ b2: UInt8, _ b3: UInt8) -> Int {
        (Int(b0 & 0x7F) << 21) | (Int(b1 & 0x7F) << 14) | (Int(b2 & 0x7F) << 7) | Int(b3 & 0x7F)
    }

    static func encodeSynchsafe(_ value: Int) -> [UInt8] {
        [
            UInt8((value >> 21) & 0x7F),
            UInt8((value >> 14) & 0x7F),
            UInt8((value >> 7) & 0x7F),
            UInt8(value & 0x7F),
        ]
    }

    static func readUInt32BE(_ bytes: [UInt8], at offset: Int) -> Int {
        (Int(bytes[offset]) << 24)
            | (Int(bytes[offset + 1]) << 16)
            | (Int(bytes[offset + 2]) << 8)
            | Int(bytes[offset + 3])
    }

    static func encodeUInt32BE(_ value: Int) -> [UInt8] {
        [
            UInt8((value >> 24) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8(value & 0xFF),
        ]
    }

    static func readUInt32LE(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    static func appendUInt32LE(_ data: inout Data, _ value: UInt32) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 24) & 0xFF))
    }

    static func readViaAVAsset(url: URL) async -> AudioTagPayload {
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
            case .commonKeyType: payload.genre = val
            default: break
            }
        }
        return payload
    }
}
