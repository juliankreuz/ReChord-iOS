// ReChordCore — Pure byte-level audio container & codec prober (Android StreamFormatProbe parity).
// Zero AVFoundation/UIKit dependencies; parses magic bytes & codec headers directly so lossless/Hi-Res
// badges are strictly measured from real stream bytes and never fabricated from requested quality tiers.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation

/// Verified audio stream metadata extracted directly from container/codec header bytes.
public struct ProbedAudioFormat: Sendable, Equatable {
    public let codecName: String
    public let sampleRateHz: Int?
    public let bitDepth: Int?
    public let channelCount: Int?
    public let isLossless: Bool
    public let isDolbyAtmos: Bool
    public let fileExtension: String

    public init(
        codecName: String,
        sampleRateHz: Int? = nil,
        bitDepth: Int? = nil,
        channelCount: Int? = nil,
        isLossless: Bool,
        isDolbyAtmos: Bool = false,
        fileExtension: String
    ) {
        self.codecName = codecName
        self.sampleRateHz = sampleRateHz
        self.bitDepth = bitDepth
        self.channelCount = channelCount
        self.isLossless = isLossless
        self.isDolbyAtmos = isDolbyAtmos
        self.fileExtension = fileExtension
    }
}

/// Deterministic byte-level format prober for local and remote audio streams.
public enum StreamFormatProbe {
    /// Reads up to `maxBytes` (default 64 KB) from a local file URL and probes its true format.
    public static func probe(fileURL: URL, maxBytes: Int = 65_536) -> ProbedAudioFormat? {
        let scoped = fileURL.startAccessingSecurityScopedResource()
        defer {
            if scoped { fileURL.stopAccessingSecurityScopedResource() }
        }
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maxBytes), !data.isEmpty else { return nil }
        return probe(data: data, contentType: nil, url: fileURL)
    }

    /// Probes raw stream header bytes (ideally the first 4–64 KB) with optional HTTP `Content-Type` and URL hints.
    /// Returns `nil` when bytes are unrecognizable (HTML/JSON/truncated/unknown) instead of guessing lossless.
    public static func probe(data: Data, contentType: String? = nil, url: URL? = nil) -> ProbedAudioFormat? {
        guard data.count >= 4 else { return nil }
        let bytes = [UInt8](data)

        // Reject obvious HTML/JSON/XML error bodies immediately.
        if looksLikeTextPayload(bytes) {
            return nil
        }

        // 1. FLAC ("fLaC" + STREAMINFO metadata block)
        if let flac = parseFLAC(bytes) {
            return flac
        }

        // 2. RIFF / WAVE PCM
        if let wav = parseWAV(bytes) {
            return wav
        }

        // 3. FORM / AIFF / AIFC
        if let aiff = parseAIFF(bytes) {
            return aiff
        }

        // 4. DSD (DSF "DSD " or DFF "FRM8")
        if let dsd = parseDSD(bytes) {
            return dsd
        }

        // 5. ISO Base Media / MP4 / M4A (ALAC, Dolby Digital Plus / Atmos ec-3, AC-3, FLAC-in-MP4, AAC mp4a)
        if let mp4 = parseMP4(bytes) {
            return mp4
        }

        // 6. Ogg container (Opus / Vorbis / Ogg-FLAC)
        if let ogg = parseOgg(bytes) {
            return ogg
        }

        // 7. WebM / Matroska (EBML 0x1A45DFA3 — typically Opus on YouTube/InnerTube)
        if bytes.count >= 4,
           bytes[0] == 0x1A, bytes[1] == 0x45, bytes[2] == 0xDF, bytes[3] == 0xA3 {
            let isOpus = containsASCII(bytes, "A_OPUS")
            let isVorbis = containsASCII(bytes, "A_VORBIS")
            let isFLAC = containsASCII(bytes, "A_FLAC")
            if isFLAC {
                return ProbedAudioFormat(codecName: "FLAC", isLossless: true, fileExtension: "flac")
            }
            return ProbedAudioFormat(
                codecName: isOpus ? "OPUS" : (isVorbis ? "VORBIS" : "OPUS"),
                isLossless: false,
                fileExtension: "webm"
            )
        }

        // 8. MP3 (ID3v2 tag or MPEG-1/2 Layer III frame sync) or ADTS AAC
        if let mpeg = parseID3OrMPEG(bytes) {
            return mpeg
        }

        // 9. Strict non-lossless Content-Type fallback only when bytes are headerless elementary frames
        if let ct = contentType?.lowercased() {
            if ct.contains("audio/mpeg") || ct.contains("audio/mp3") {
                return ProbedAudioFormat(codecName: "MP3", isLossless: false, fileExtension: "mp3")
            }
            if ct.contains("audio/aac") || ct.contains("audio/mp4") || ct.contains("audio/m4a") {
                return ProbedAudioFormat(codecName: "AAC", isLossless: false, fileExtension: "m4a")
            }
            if ct.contains("audio/opus") || ct.contains("audio/webm") {
                return ProbedAudioFormat(codecName: "OPUS", isLossless: false, fileExtension: "opus")
            }
            if ct.contains("audio/ogg") {
                return ProbedAudioFormat(codecName: "OGG", isLossless: false, fileExtension: "ogg")
            }
        }

        _ = url
        return nil
    }

    // MARK: - Container / Codec Parsers

    private static func parseFLAC(_ bytes: [UInt8]) -> ProbedAudioFormat? {
        // Handle optional ID3v2 header prepended before "fLaC"
        var offset = 0
        if bytes.count >= 10, bytes[0] == 0x49, bytes[1] == 0x44, bytes[2] == 0x33 { // "ID3"
            let tagSize = (Int(bytes[6] & 0x7F) << 21)
                | (Int(bytes[7] & 0x7F) << 14)
                | (Int(bytes[8] & 0x7F) << 7)
                | Int(bytes[9] & 0x7F)
            offset = 10 + tagSize
        }
        guard offset + 4 <= bytes.count else { return nil }
        guard bytes[offset] == 0x66, bytes[offset + 1] == 0x4C,
              bytes[offset + 2] == 0x61, bytes[offset + 3] == 0x43 else { // "fLaC"
            return nil
        }

        var sampleRate: Int? = nil
        var channels: Int? = nil
        var bitDepth: Int? = nil

        // METADATA_BLOCK_HEADER (4 bytes) + STREAMINFO (34 bytes)
        let blockStart = offset + 4
        if blockStart + 4 + 18 <= bytes.count {
            let blockType = bytes[blockStart] & 0x7F
            let blockLen = (Int(bytes[blockStart + 1]) << 16)
                | (Int(bytes[blockStart + 2]) << 8)
                | Int(bytes[blockStart + 3])
            if blockType == 0 && blockLen >= 18 {
                let si = blockStart + 4
                // STREAMINFO bytes 10..13:
                // 20 bits sample rate, 3 bits (channels - 1), 5 bits (bits per sample - 1), 36 bits total samples
                let b10 = Int(bytes[si + 10])
                let b11 = Int(bytes[si + 11])
                let b12 = Int(bytes[si + 12])
                let b13 = Int(bytes[si + 13])

                let sr = (b10 << 12) | (b11 << 4) | (b12 >> 4)
                let ch = ((b12 >> 1) & 0x07) + 1
                let bps = (((b12 & 0x01) << 4) | (b13 >> 4)) + 1

                if sr >= 8_000 && sr <= 768_000 {
                    sampleRate = sr
                }
                if ch >= 1 && ch <= 8 {
                    channels = ch
                }
                if bps >= 4 && bps <= 32 {
                    bitDepth = bps
                }
            }
        }

        return ProbedAudioFormat(
            codecName: "FLAC",
            sampleRateHz: sampleRate,
            bitDepth: bitDepth,
            channelCount: channels,
            isLossless: true,
            isDolbyAtmos: false,
            fileExtension: "flac"
        )
    }

    private static func parseWAV(_ bytes: [UInt8]) -> ProbedAudioFormat? {
        guard bytes.count >= 12,
              matchesASCII(bytes, at: 0, "RIFF"),
              matchesASCII(bytes, at: 8, "WAVE") else {
            return nil
        }

        var sampleRate: Int? = nil
        var channels: Int? = nil
        var bitDepth: Int? = nil
        var isLossless = true

        var pos = 12
        while pos + 8 <= bytes.count {
            let chunkSize = readUInt32LE(bytes, at: pos + 4)
            if matchesASCII(bytes, at: pos, "fmt "), pos + 24 <= bytes.count {
                let formatTag = readUInt16LE(bytes, at: pos + 8)
                let ch = Int(readUInt16LE(bytes, at: pos + 10))
                let sr = Int(readUInt32LE(bytes, at: pos + 12))
                let bps = Int(readUInt16LE(bytes, at: pos + 22))
                // 1 = PCM, 3 = IEEE Float, 0xFFFE = WAVE_FORMAT_EXTENSIBLE
                isLossless = (formatTag == 1 || formatTag == 3 || formatTag == 0xFFFE)
                if ch >= 1 && ch <= 8 { channels = ch }
                if sr >= 8_000 && sr <= 768_000 { sampleRate = sr }
                if bps >= 8 && bps <= 64 { bitDepth = bps }
                break
            }
            let step = Int(chunkSize) + (Int(chunkSize) % 2)
            if step <= 0 || pos + 8 + step > bytes.count { break }
            pos += 8 + step
        }

        return ProbedAudioFormat(
            codecName: "WAV",
            sampleRateHz: sampleRate,
            bitDepth: bitDepth,
            channelCount: channels,
            isLossless: isLossless,
            isDolbyAtmos: false,
            fileExtension: "wav"
        )
    }

    private static func parseAIFF(_ bytes: [UInt8]) -> ProbedAudioFormat? {
        guard bytes.count >= 12,
              matchesASCII(bytes, at: 0, "FORM"),
              matchesASCII(bytes, at: 8, "AIFF") || matchesASCII(bytes, at: 8, "AIFC") else {
            return nil
        }

        var channels: Int? = nil
        var bitDepth: Int? = nil
        var sampleRate: Int? = nil

        var pos = 12
        while pos + 8 <= bytes.count {
            let chunkSize = Int(readUInt32BE(bytes, at: pos + 4))
            if matchesASCII(bytes, at: pos, "COMM"), pos + 26 <= bytes.count {
                let ch = Int(readUInt16BE(bytes, at: pos + 8))
                let bps = Int(readUInt16BE(bytes, at: pos + 14))
                let sr = parseIEEE80ExtendedSampleRate(bytes, at: pos + 16)
                if ch >= 1 && ch <= 8 { channels = ch }
                if bps >= 8 && bps <= 32 { bitDepth = bps }
                if let sr, sr >= 8_000 && sr <= 768_000 { sampleRate = sr }
                break
            }
            let step = chunkSize + (chunkSize % 2)
            if step <= 0 || pos + 8 + step > bytes.count { break }
            pos += 8 + step
        }

        return ProbedAudioFormat(
            codecName: "AIFF",
            sampleRateHz: sampleRate,
            bitDepth: bitDepth,
            channelCount: channels,
            isLossless: true,
            isDolbyAtmos: false,
            fileExtension: "aiff"
        )
    }

    private static func parseDSD(_ bytes: [UInt8]) -> ProbedAudioFormat? {
        if bytes.count >= 12, matchesASCII(bytes, at: 0, "DSD ") {
            var sampleRate: Int? = nil
            var channels: Int? = nil
            if bytes.count >= 64, matchesASCII(bytes, at: 28, "fmt ") {
                let ch = Int(readUInt32LE(bytes, at: 52))
                let sr = Int(readUInt32LE(bytes, at: 56))
                if ch >= 1 && ch <= 8 { channels = ch }
                if sr >= 2_822_400 { sampleRate = sr }
            }
            return ProbedAudioFormat(
                codecName: "DSD",
                sampleRateHz: sampleRate,
                bitDepth: 1,
                channelCount: channels,
                isLossless: true,
                isDolbyAtmos: false,
                fileExtension: "dsf"
            )
        }
        if bytes.count >= 16, matchesASCII(bytes, at: 0, "FRM8"), matchesASCII(bytes, at: 12, "DSD ") {
            return ProbedAudioFormat(
                codecName: "DSD",
                sampleRateHz: nil,
                bitDepth: 1,
                channelCount: nil,
                isLossless: true,
                isDolbyAtmos: false,
                fileExtension: "dff"
            )
        }
        return nil
    }

    private static func parseMP4(_ bytes: [UInt8]) -> ProbedAudioFormat? {
        guard bytes.count >= 12, matchesASCII(bytes, at: 4, "ftyp") else {
            return nil
        }

        if let alacOffset = findALACConfigOffset(bytes) {
            let cfg = alacOffset
            var bitDepth: Int? = nil
            var channels: Int? = nil
            var sampleRate: Int? = nil
            if cfg + 24 <= bytes.count {
                let bps = Int(bytes[cfg + 5])
                let ch = Int(bytes[cfg + 9])
                let sr = Int(readUInt32BE(bytes, at: cfg + 20))
                if bps == 16 || bps == 20 || bps == 24 || bps == 32 { bitDepth = bps }
                if ch >= 1 && ch <= 8 { channels = ch }
                if sr >= 8_000 && sr <= 384_000 { sampleRate = sr }
            }
            return ProbedAudioFormat(
                codecName: "ALAC",
                sampleRateHz: sampleRate,
                bitDepth: bitDepth,
                channelCount: channels,
                isLossless: true,
                isDolbyAtmos: false,
                fileExtension: "m4a"
            )
        }

        if containsASCII(bytes, "dfLa") || containsASCII(bytes, "fLaC") {
            return ProbedAudioFormat(
                codecName: "FLAC",
                isLossless: true,
                isDolbyAtmos: false,
                fileExtension: "m4a"
            )
        }

        if containsASCII(bytes, "ec-3") || containsASCII(bytes, "dec3") || containsASCII(bytes, "ac-4") {
            return ProbedAudioFormat(
                codecName: "EAC3",
                isLossless: false,
                isDolbyAtmos: true,
                fileExtension: "m4a"
            )
        }
        if containsASCII(bytes, "ac-3") || containsASCII(bytes, "dac3") {
            return ProbedAudioFormat(
                codecName: "AC3",
                isLossless: false,
                isDolbyAtmos: false,
                fileExtension: "m4a"
            )
        }

        if containsASCII(bytes, "dOps") {
            return ProbedAudioFormat(
                codecName: "OPUS",
                isLossless: false,
                isDolbyAtmos: false,
                fileExtension: "m4a"
            )
        }

        return ProbedAudioFormat(
            codecName: "AAC",
            isLossless: false,
            isDolbyAtmos: false,
            fileExtension: "m4a"
        )
    }

    private static func findALACConfigOffset(_ bytes: [UInt8]) -> Int? {
        guard bytes.count >= 36 else { return nil }
        var firstAlacHit: Int? = nil
        for i in 4...(bytes.count - 32) {
            if bytes[i] == 0x61, bytes[i + 1] == 0x6C, bytes[i + 2] == 0x61, bytes[i + 3] == 0x63 { // "alac"
                if firstAlacHit == nil { firstAlacHit = i }
                let boxSize = readUInt32BE(bytes, at: i - 4)
                if boxSize == 36 && i + 8 + 24 <= bytes.count {
                    return i + 8
                }
            }
        }
        if firstAlacHit != nil {
            return bytes.count
        }
        return nil
    }

    private static func parseOgg(_ bytes: [UInt8]) -> ProbedAudioFormat? {
        guard bytes.count >= 28, matchesASCII(bytes, at: 0, "OggS") else { return nil }
        if containsASCII(bytes, "OpusHead") {
            return ProbedAudioFormat(
                codecName: "OPUS",
                sampleRateHz: 48_000,
                isLossless: false,
                isDolbyAtmos: false,
                fileExtension: "opus"
            )
        }
        if containsASCII(bytes, "FLAC") {
            return ProbedAudioFormat(
                codecName: "FLAC",
                isLossless: true,
                isDolbyAtmos: false,
                fileExtension: "oga"
            )
        }
        if containsASCII(bytes, "vorbis") {
            return ProbedAudioFormat(
                codecName: "VORBIS",
                isLossless: false,
                isDolbyAtmos: false,
                fileExtension: "ogg"
            )
        }
        return ProbedAudioFormat(
            codecName: "OGG",
            isLossless: false,
            isDolbyAtmos: false,
            fileExtension: "ogg"
        )
    }

    private static func parseID3OrMPEG(_ bytes: [UInt8]) -> ProbedAudioFormat? {
        if bytes.count >= 10, bytes[0] == 0x49, bytes[1] == 0x44, bytes[2] == 0x33 {
            return ProbedAudioFormat(codecName: "MP3", isLossless: false, fileExtension: "mp3")
        }
        if bytes.count >= 4, bytes[0] == 0xFF, (bytes[1] & 0xE0) == 0xE0 {
            let layerBits = (bytes[1] >> 1) & 0x03
            if layerBits == 0 {
                return ProbedAudioFormat(codecName: "AAC", isLossless: false, fileExtension: "aac")
            }
            return ProbedAudioFormat(codecName: "MP3", isLossless: false, fileExtension: "mp3")
        }
        return nil
    }

    // MARK: - Helpers

    private static func looksLikeTextPayload(_ bytes: [UInt8]) -> Bool {
        var i = 0
        while i < min(bytes.count, 32), (bytes[i] == 0x20 || bytes[i] == 0x09 || bytes[i] == 0x0A || bytes[i] == 0x0D) {
            i += 1
        }
        guard i < bytes.count else { return true }
        let first = bytes[i]
        return first == 0x3C || first == 0x7B || first == 0x5B
    }

    private static func matchesASCII(_ bytes: [UInt8], at offset: Int, _ ascii: String) -> Bool {
        let target = Array(ascii.utf8)
        guard offset >= 0, offset + target.count <= bytes.count else { return false }
        for idx in 0..<target.count {
            if bytes[offset + idx] != target[idx] { return false }
        }
        return true
    }

    private static func containsASCII(_ bytes: [UInt8], _ ascii: String) -> Bool {
        let target = Array(ascii.utf8)
        guard !target.isEmpty, bytes.count >= target.count else { return false }
        let limit = bytes.count - target.count
        for i in 0...limit {
            var matched = true
            for j in 0..<target.count where bytes[i + j] != target[j] {
                matched = false
                break
            }
            if matched { return true }
        }
        return false
    }

    private static func readUInt16LE(_ bytes: [UInt8], at offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    private static func readUInt32LE(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    private static func readUInt16BE(_ bytes: [UInt8], at offset: Int) -> UInt16 {
        (UInt16(bytes[offset]) << 8) | UInt16(bytes[offset + 1])
    }

    private static func readUInt32BE(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        (UInt32(bytes[offset]) << 24)
            | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8)
            | UInt32(bytes[offset + 3])
    }

    private static func parseIEEE80ExtendedSampleRate(_ bytes: [UInt8], at offset: Int) -> Int? {
        guard offset + 10 <= bytes.count else { return nil }
        let expRaw = Int(readUInt16BE(bytes, at: offset)) & 0x7FFF
        let hiMantissa = readUInt32BE(bytes, at: offset + 2)
        guard expRaw != 0, hiMantissa != 0 else { return nil }
        let exponent = expRaw - 16383
        let value = Double(hiMantissa) * pow(2.0, Double(exponent - 31))
        guard value.isFinite, value > 0 else { return nil }
        return Int(value.rounded())
    }
}
