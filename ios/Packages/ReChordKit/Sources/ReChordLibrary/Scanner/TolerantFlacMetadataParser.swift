import AVFAudio
import AVFoundation
import Foundation
import Observation
import ReChordCore

// MARK: - Tolerant Padded FLAC Metadata & Frame Sync Parser (Upstream v1.31.0 Parity)

/// Parsed STREAMINFO and Vorbis Comment metadata recovered from a FLAC file,
/// including files with stray leading zero-padding or prepended ID3v2 headers.
public struct FlacParsedMetadata: Sendable, Equatable {
    public let sampleRateHz: Int?
    public let bitDepth: Int?
    public let channelCount: Int?
    public let durationSeconds: Double?
    public let title: String?
    public let artist: String?
    public let albumName: String?
    public let albumArtist: String?
    public let genre: String?
    public let year: Int?
    public let releaseDate: String?
    public let trackNumber: Int?
    public let discNumber: Int?
    public let firstAudioFrameOffset: Int?
    public let isMqa: Bool
    public let mqaOriginalSampleRateHz: Int?

    public init(
        sampleRateHz: Int?,
        bitDepth: Int?,
        channelCount: Int?,
        durationSeconds: Double?,
        title: String?,
        artist: String?,
        albumName: String?,
        albumArtist: String?,
        genre: String?,
        year: Int?,
        releaseDate: String? = nil,
        trackNumber: Int?,
        discNumber: Int?,
        firstAudioFrameOffset: Int?,
        isMqa: Bool = false,
        mqaOriginalSampleRateHz: Int? = nil
    ) {
        self.sampleRateHz = sampleRateHz
        self.bitDepth = bitDepth
        self.channelCount = channelCount
        self.durationSeconds = durationSeconds
        self.title = title
        self.artist = artist
        self.albumName = albumName
        self.albumArtist = albumArtist
        self.genre = genre
        self.year = year
        self.releaseDate = releaseDate
        self.trackNumber = trackNumber
        self.discNumber = discNumber
        self.firstAudioFrameOffset = firstAudioFrameOffset
        self.isMqa = isMqa
        self.mqaOriginalSampleRateHz = mqaOriginalSampleRateHz
    }
}

public enum TolerantFlacMetadataParser: Sendable {
    private static let maxHeaderScanBytes = 256 * 1024
    private static let maxVorbisBlockBytes = 2 * 1024 * 1024
    private static let flacMagic: [UInt8] = [0x66, 0x4C, 0x61, 0x43] // "fLaC"

    /// Parses MQA identity and original studio sample rate from lowercased Vorbis comments.
    public static func parseMqaInfo(comments: [String: String]) -> (isMqa: Bool, originalSampleRateHz: Int?) {
        let lowercased = Dictionary(comments.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { first, _ in first })
        let encoder = lowercased["encoder"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let mqa = lowercased["mqaencoder"] != nil || encoder.lowercased().hasPrefix("mqaencode")
        guard mqa else { return (false, nil) }
        let origRate = lowercased["originalsamplerate"]
            .flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .flatMap { $0 > 0 ? $0 : nil }
        return (true, origRate)
    }

    public static func parse(fileURL: URL) -> FlacParsedMetadata? {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return nil }
        defer { try? handle.close() }
        let fileSize = (try? handle.seekToEnd()) ?? 0
        guard fileSize >= 8 else { return nil }
        try? handle.seek(toOffset: 0)

        // Seek past arbitrarily large prepended ID3v2 headers (>256 KB) before scanning for `fLaC`.
        var scanStart: UInt64 = 0
        if let probe = try? handle.read(upToCount: 10), probe.count == 10 {
            let p = [UInt8](probe)
            if p[0] == 0x49 && p[1] == 0x44 && p[2] == 0x33 {
                let ver = p[3]
                let flags = p[5]
                let id3Size = UInt64((Int(p[6] & 0x7F) << 21) | (Int(p[7] & 0x7F) << 14) | (Int(p[8] & 0x7F) << 7) | Int(p[9] & 0x7F))
                let footerLen: UInt64 = (ver == 4 && (flags & 0x10) != 0) ? 10 : 0
                let afterId3 = 10 + id3Size + footerLen
                if afterId3 + 4 <= fileSize {
                    scanStart = afterId3
                }
            }
        }

        try? handle.seek(toOffset: scanStart)
        let probeWindowLen = Int(min(UInt64(131_076), fileSize - scanStart))
        guard probeWindowLen >= 4,
              let windowData = try? handle.read(upToCount: probeWindowLen) else {
            return nil
        }
        let windowBytes = [UInt8](windowData)
        guard windowBytes.count >= 4 else { return nil }
        var relativeMagic: Int?
        for idx in 0...(windowBytes.count - 4) {
            if windowBytes[idx] == flacMagic[0]
                && windowBytes[idx + 1] == flacMagic[1]
                && windowBytes[idx + 2] == flacMagic[2]
                && windowBytes[idx + 3] == flacMagic[3] {
                relativeMagic = idx
                break
            }
        }
        guard let rel = relativeMagic else { return nil }

        var offset = scanStart + UInt64(rel) + 4
        var sampleRateHz: Int?
        var bitDepth: Int?
        var channelCount: Int?
        var durationSeconds: Double?
        var title: String?
        var artist: String?
        var albumName: String?
        var albumArtist: String?
        var genre: String?
        var year: Int?
        var releaseDate: String?
        var trackNumber: Int?
        var discNumber: Int?
        var isMqa = false
        var mqaOriginalSampleRateHz: Int?
        var metadataBlocksVisited = 0

        // Structurally seek past arbitrarily large PICTURE/PADDING blocks without capping at 256 KB.
        while offset + 4 <= fileSize && metadataBlocksVisited < 64 {
            metadataBlocksVisited += 1
            try? handle.seek(toOffset: offset)
            guard let hdr = try? handle.read(upToCount: 4), hdr.count == 4 else { break }
            let h = [UInt8](hdr)
            let isLast = (h[0] & 0x80) != 0
            let blockType = h[0] & 0x7F
            let blockLength = (Int(h[1]) << 16) | (Int(h[2]) << 8) | Int(h[3])
            offset += 4
            guard blockLength >= 0, offset + UInt64(blockLength) <= fileSize else { break }

            if blockType == 0 && blockLength >= 34 {
                if let si = try? handle.read(upToCount: 34), si.count >= 18 {
                    let b = [UInt8](si)
                    let sr = (Int(b[10]) << 12) | (Int(b[11]) << 4) | (Int(b[12]) >> 4)
                    let ch = ((Int(b[12]) >> 1) & 0x07) + 1
                    let bps = (((Int(b[12]) & 0x01) << 4) | (Int(b[13]) >> 4)) + 1
                    let totalSamples: UInt64 = (UInt64(b[13] & 0x0F) << 32)
                        | (UInt64(b[14]) << 24)
                        | (UInt64(b[15]) << 16)
                        | (UInt64(b[16]) << 8)
                        | UInt64(b[17])
                    if sr > 0 { sampleRateHz = sr }
                    if ch > 0 { channelCount = ch }
                    if bps > 0 { bitDepth = bps }
                    if sr > 0 && totalSamples > 0 {
                        durationSeconds = Double(totalSamples) / Double(sr)
                    }
                }
            } else if blockType == 4 && blockLength <= maxVorbisBlockBytes {
                if let vcData = try? handle.read(upToCount: blockLength), vcData.count == blockLength {
                    let vcBytes = [UInt8](vcData)
                    let comments = parseVorbisComments(bytes: vcBytes, start: 0, length: blockLength)
                    if title == nil { title = comments["title"] }
                    if artist == nil { artist = comments["artist"] }
                    if albumName == nil { albumName = comments["album"] }
                    if albumArtist == nil { albumArtist = comments["albumartist"] ?? comments["album_artist"] }
                    if genre == nil { genre = comments["genre"] }
                    if let rawDate = comments["date"] ?? comments["originaldate"] ?? comments["year"] {
                        let parsedDate = ReleaseDateParser.parseReleaseDate(rawDate)
                        releaseDate = ReleaseDateParser.preferMoreSpecific(releaseDate, parsedDate)
                        if year == nil {
                            year = ReleaseDateParser.parseYear(parsedDate ?? rawDate)
                        }
                    }
                    if trackNumber == nil, let rawTrack = comments["tracknumber"] {
                        let head = rawTrack.split(separator: "/").first.map(String.init) ?? rawTrack
                        if let n = Int(head.trimmingCharacters(in: .whitespaces)), n > 0 { trackNumber = n }
                    }
                    if discNumber == nil, let rawDisc = comments["discnumber"] {
                        let head = rawDisc.split(separator: "/").first.map(String.init) ?? rawDisc
                        if let n = Int(head.trimmingCharacters(in: .whitespaces)), n > 0 { discNumber = n }
                    }
                    let mqaInfo = parseMqaInfo(comments: comments)
                    if mqaInfo.isMqa {
                        isMqa = true
                        mqaOriginalSampleRateHz = mqaInfo.originalSampleRateHz ?? mqaOriginalSampleRateHz
                    }
                }
            }

            offset += UInt64(blockLength)
            if isLast { break }
        }

        var audioFrameOffset: Int?
        if offset < fileSize {
            try? handle.seek(toOffset: offset)
            let frameScanLen = Int(min(UInt64(131_072), fileSize - offset))
            if frameScanLen >= 6, let frameData = try? handle.read(upToCount: frameScanLen) {
                if let relFrame = findValidFlacFrameOffset(in: [UInt8](frameData), startingAt: 0),
                   let absFrame = Int(exactly: offset + UInt64(relFrame)) {
                    audioFrameOffset = absFrame
                }
            }
        }

        return FlacParsedMetadata(
            sampleRateHz: sampleRateHz,
            bitDepth: bitDepth,
            channelCount: channelCount,
            durationSeconds: durationSeconds,
            title: title,
            artist: artist,
            albumName: albumName,
            albumArtist: albumArtist,
            genre: genre,
            year: year,
            releaseDate: releaseDate,
            trackNumber: trackNumber,
            discNumber: discNumber,
            firstAudioFrameOffset: audioFrameOffset,
            isMqa: isMqa,
            mqaOriginalSampleRateHz: mqaOriginalSampleRateHz
        )
    }

    public static func parse(data: Data) -> FlacParsedMetadata? {
        let bytes = [UInt8](data)
        guard let magicOffset = findFlacMagicOffset(in: bytes) else { return nil }

        var offset = magicOffset + 4
        var sampleRateHz: Int?
        var bitDepth: Int?
        var channelCount: Int?
        var durationSeconds: Double?
        var title: String?
        var artist: String?
        var albumName: String?
        var albumArtist: String?
        var genre: String?
        var year: Int?
        var releaseDate: String?
        var trackNumber: Int?
        var discNumber: Int?
        var isMqa = false
        var mqaOriginalSampleRateHz: Int?
        var metadataBlocksVisited = 0

        while offset + 4 <= bytes.count && metadataBlocksVisited < 64 {
            metadataBlocksVisited += 1
            let headerByte = bytes[offset]
            let isLast = (headerByte & 0x80) != 0
            let blockType = headerByte & 0x7F
            let blockLength = (Int(bytes[offset + 1]) << 16)
                | (Int(bytes[offset + 2]) << 8)
                | Int(bytes[offset + 3])
            offset += 4

            guard blockLength >= 0, offset + blockLength <= bytes.count else { break }

            if blockType == 0 && blockLength >= 34 {
                // STREAMINFO (RFC 9639 §8.2)
                let sr = (Int(bytes[offset + 10]) << 12)
                    | (Int(bytes[offset + 11]) << 4)
                    | (Int(bytes[offset + 12]) >> 4)
                let ch = ((Int(bytes[offset + 12]) >> 1) & 0x07) + 1
                let bps = (((Int(bytes[offset + 12]) & 0x01) << 4)
                    | (Int(bytes[offset + 13]) >> 4)) + 1
                let totalSamples: UInt64 = (UInt64(bytes[offset + 13] & 0x0F) << 32)
                    | (UInt64(bytes[offset + 14]) << 24)
                    | (UInt64(bytes[offset + 15]) << 16)
                    | (UInt64(bytes[offset + 16]) << 8)
                    | UInt64(bytes[offset + 17])

                if sr > 0 { sampleRateHz = sr }
                if ch > 0 { channelCount = ch }
                if bps > 0 { bitDepth = bps }
                if sr > 0 && totalSamples > 0 {
                    durationSeconds = Double(totalSamples) / Double(sr)
                }
            } else if blockType == 4 && blockLength <= maxVorbisBlockBytes {
                // VORBIS_COMMENT
                let comments = parseVorbisComments(bytes: bytes, start: offset, length: blockLength)
                if title == nil { title = comments["title"] }
                if artist == nil { artist = comments["artist"] }
                if albumName == nil { albumName = comments["album"] }
                if albumArtist == nil { albumArtist = comments["albumartist"] ?? comments["album_artist"] }
                if genre == nil { genre = comments["genre"] }
                if let rawDate = comments["date"] ?? comments["originaldate"] ?? comments["year"] {
                    let parsedDate = ReleaseDateParser.parseReleaseDate(rawDate)
                    releaseDate = ReleaseDateParser.preferMoreSpecific(releaseDate, parsedDate)
                    if year == nil {
                        year = ReleaseDateParser.parseYear(parsedDate ?? rawDate)
                    }
                }
                if trackNumber == nil, let rawTrack = comments["tracknumber"] {
                    let head = rawTrack.split(separator: "/").first.map(String.init) ?? rawTrack
                    if let n = Int(head.trimmingCharacters(in: .whitespaces)), n > 0 { trackNumber = n }
                }
                if discNumber == nil, let rawDisc = comments["discnumber"] {
                    let head = rawDisc.split(separator: "/").first.map(String.init) ?? rawDisc
                    if let n = Int(head.trimmingCharacters(in: .whitespaces)), n > 0 { discNumber = n }
                }
                let mqaInfo = parseMqaInfo(comments: comments)
                if mqaInfo.isMqa {
                    isMqa = true
                    mqaOriginalSampleRateHz = mqaInfo.originalSampleRateHz ?? mqaOriginalSampleRateHz
                }
            }

            offset += blockLength
            if isLast { break }
        }

        let audioFrameOffset = findValidFlacFrameOffset(in: bytes, startingAt: offset)
        return FlacParsedMetadata(
            sampleRateHz: sampleRateHz,
            bitDepth: bitDepth,
            channelCount: channelCount,
            durationSeconds: durationSeconds,
            title: title,
            artist: artist,
            albumName: albumName,
            albumArtist: albumArtist,
            genre: genre,
            year: year,
            releaseDate: releaseDate,
            trackNumber: trackNumber,
            discNumber: discNumber,
            firstAudioFrameOffset: audioFrameOffset,
            isMqa: isMqa,
            mqaOriginalSampleRateHz: mqaOriginalSampleRateHz
        )
    }

    /// Scans past leading zero-padding or prepended ID3v2 tags to locate the `fLaC` stream marker.
    public static func findFlacMagicOffset(in bytes: [UInt8]) -> Int? {
        guard bytes.count >= 4 else { return nil }
        var start = 0
        // Skip prepended ID3v2 header if present (`ID3` + version(2) + flags(1) + synchsafe size(4))
        if bytes.count >= 10 && bytes[0] == 0x49 && bytes[1] == 0x44 && bytes[2] == 0x33 {
            let size = (Int(bytes[6] & 0x7F) << 21)
                | (Int(bytes[7] & 0x7F) << 14)
                | (Int(bytes[8] & 0x7F) << 7)
                | Int(bytes[9] & 0x7F)
            let afterId3 = 10 + size
            if afterId3 <= bytes.count - 4 {
                start = afterId3
            }
        }
        let scanLimit = min(bytes.count - 4, start + 131_072)
        guard start <= scanLimit else { return nil }
        for idx in start...scanLimit {
            if bytes[idx] == flacMagic[0]
                && bytes[idx + 1] == flacMagic[1]
                && bytes[idx + 2] == flacMagic[2]
                && bytes[idx + 3] == flacMagic[3] {
                return idx
            }
        }
        return nil
    }

    /// Scans past stray pre-frame zero-padding to locate the first RFC 9639 CRC-8-verified FLAC audio frame.
    public static func findValidFlacFrameOffset(in bytes: [UInt8], startingAt start: Int = 0) -> Int? {
        guard start >= 0, bytes.count - start >= 6 else { return nil }
        let limit = min(bytes.count - 5, start + 131_072)
        guard start < limit else { return nil }
        for i in start..<limit {
            if isValidFlacFrameHeader(bytes: bytes, offset: i, limit: bytes.count) {
                return i
            }
        }
        return nil
    }

    private static func isValidFlacFrameHeader(bytes: [UInt8], offset: Int, limit: Int) -> Bool {
        guard offset + 6 <= limit else { return false }
        // 14-bit sync code 0x3FFE followed by reserved 0 bit
        guard bytes[offset] == 0xFF, (bytes[offset + 1] & 0xFE) == 0xF8 else { return false }
        let blockSizeCode = (bytes[offset + 2] >> 4) & 0x0F
        let sampleRateCode = bytes[offset + 2] & 0x0F
        let channelAssignment = (bytes[offset + 3] >> 4) & 0x0F
        let sampleSizeCode = (bytes[offset + 3] >> 1) & 0x07
        let reservedLow = bytes[offset + 3] & 0x01
        guard blockSizeCode != 0,
              sampleRateCode != 0x0F,
              channelAssignment <= 0x0A,
              sampleSizeCode != 0x03 && sampleSizeCode != 0x07,
              reservedLow == 0 else {
            return false
        }

        // Decode UTF-8 coded frame/sample number length
        var pos = offset + 4
        guard pos < limit else { return false }
        let first = bytes[pos]
        let extraBytes: Int
        if (first & 0x80) == 0 { extraBytes = 0 }
        else if (first & 0xE0) == 0xC0 { extraBytes = 1 }
        else if (first & 0xF0) == 0xE0 { extraBytes = 2 }
        else if (first & 0xF8) == 0xF0 { extraBytes = 3 }
        else if (first & 0xFC) == 0xF8 { extraBytes = 4 }
        else if (first & 0xFE) == 0xFC { extraBytes = 5 }
        else if first == 0xFE { extraBytes = 6 }
        else { return false }
        pos += 1
        guard pos + extraBytes < limit else { return false }
        for k in 0..<extraBytes {
            guard (bytes[pos + k] & 0xC0) == 0x80 else { return false }
        }
        pos += extraBytes

        if blockSizeCode == 0x06 { pos += 1 }
        else if blockSizeCode == 0x07 { pos += 2 }

        if sampleRateCode == 0x0C { pos += 1 }
        else if sampleRateCode == 0x0D || sampleRateCode == 0x0E { pos += 2 }

        guard pos < limit else { return false }
        let expectedCrc = flacCrc8(bytes: bytes, start: offset, end: pos)
        return bytes[pos] == expectedCrc
    }

    private static func flacCrc8(bytes: [UInt8], start: Int, end: Int) -> UInt8 {
        var crc: UInt8 = 0
        for idx in start..<end {
            crc ^= bytes[idx]
            for _ in 0..<8 {
                if (crc & 0x80) != 0 {
                    crc = (crc << 1) ^ 0x07
                } else {
                    crc <<= 1
                }
            }
        }
        return crc
    }

    private static func parseVorbisComments(bytes: [UInt8], start: Int, length: Int) -> [String: String] {
        let end = start + length
        var pos = start
        guard pos + 4 <= end else { return [:] }
        let vendorLen = readUInt32LE(bytes, at: pos)
        pos += 4
        guard vendorLen <= UInt32(end - pos) else { return [:] }
        pos += Int(vendorLen)

        guard pos + 4 <= end else { return [:] }
        let count = min(readUInt32LE(bytes, at: pos), 256)
        pos += 4

        var result: [String: String] = [:]
        for _ in 0..<count {
            guard pos + 4 <= end else { break }
            let len = readUInt32LE(bytes, at: pos)
            pos += 4
            guard len <= UInt32(end - pos) else { break }
            let slice = bytes[pos..<(pos + Int(len))]
            pos += Int(len)
            if let entry = String(bytes: slice, encoding: .utf8),
               let eq = entry.firstIndex(of: "=") {
                let key = entry[..<eq].lowercased()
                let value = entry[entry.index(after: eq)...].trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty && result[key] == nil {
                    result[key] = value
                }
            }
        }
        return result
    }

    private static func readUInt32LE(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }
}
