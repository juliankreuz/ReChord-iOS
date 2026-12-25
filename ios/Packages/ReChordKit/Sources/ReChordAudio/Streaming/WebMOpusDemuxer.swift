// ReChordAudio — Progressive WebM/Matroska Opus demuxer & CoreAudio Opus decoder.
// Enables native YouTube Music Opus (`audio/webm; codecs="opus"`, itag 251) streaming through
// AVAudioEngine + lock-free PlaybackRenderState (with full EQ, ReplayGain, Spectrum, and seeking)
// using Apple's built-in AudioToolbox `kAudioFormatOpus` AudioConverter with zero external C deps.
// Strictly keeps all locks, disk I/O, and network I/O off the real-time audio render callback.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import AudioToolbox
import AVFAudio
import CryptoKit
import Darwin
import Foundation
import OSLog
import ReChordCore

// MARK: - Parsed WebM / Opus Header Metadata

/// Parsed track and container metadata from a WebM/Matroska `A_OPUS` stream.
public struct WebMOpusHeaderInfo: Sendable, Equatable {
    public let audioTrackNumber: UInt64
    public let channelCount: Int
    public let sampleRateHz: Int
    public let preSkipSamples48k: Int
    public let outputGainLinear: Float
    public let timestampScaleNs: UInt64
    public let durationSeconds: Double?
    public let firstClusterOffset: Int64

    public init(
        audioTrackNumber: UInt64 = 1,
        channelCount: Int = 2,
        sampleRateHz: Int = 48_000,
        preSkipSamples48k: Int = 312,
        outputGainLinear: Float = 1.0,
        timestampScaleNs: UInt64 = 1_000_000,
        durationSeconds: Double? = nil,
        firstClusterOffset: Int64 = 0
    ) {
        self.audioTrackNumber = audioTrackNumber
        self.channelCount = channelCount
        self.sampleRateHz = sampleRateHz
        self.preSkipSamples48k = preSkipSamples48k
        self.outputGainLinear = outputGainLinear
        self.timestampScaleNs = timestampScaleNs
        self.durationSeconds = durationSeconds
        self.firstClusterOffset = firstClusterOffset
    }
}

/// One demuxed raw Opus packet extracted from a WebM Cluster block.
public struct WebMOpusPacket: Sendable, Equatable {
    public let timestampMs: Double
    public let data: Data
    public let frameCount48k: Int

    public init(timestampMs: Double, data: Data, frameCount48k: Int) {
        self.timestampMs = timestampMs
        self.data = data
        self.frameCount48k = frameCount48k
    }
}

// MARK: - Pure EBML / Matroska WebM Opus Demuxer (Unit-Testable)

/// Pure byte-level EBML/Matroska demuxer for `A_OPUS` WebM streams and RFC 6716 Opus TOC frame counting.
public enum WebMOpusDemuxer {
    // Standard Matroska / WebM EBML Element IDs (marker bit preserved)
    public static let idEBML: UInt32 = 0x1A45DFA3
    public static let idSegment: UInt32 = 0x18538067
    public static let idInfo: UInt32 = 0x1549A966
    public static let idTimestampScale: UInt32 = 0x2AD7B1
    public static let idDuration: UInt32 = 0x4489
    public static let idTracks: UInt32 = 0x1654AE6B
    public static let idTrackEntry: UInt32 = 0xAE
    public static let idTrackNumber: UInt32 = 0xD7
    public static let idTrackType: UInt32 = 0x83
    public static let idCodecID: UInt32 = 0x86
    public static let idCodecPrivate: UInt32 = 0x63A2
    public static let idAudio: UInt32 = 0xE1
    public static let idSamplingFrequency: UInt32 = 0xB5
    public static let idChannels: UInt32 = 0x9F
    public static let idCluster: UInt32 = 0x1F43B675
    public static let idClusterTimestamp: UInt32 = 0xE7
    public static let idSimpleBlock: UInt32 = 0xA3
    public static let idBlockGroup: UInt32 = 0xA0
    public static let idBlock: UInt32 = 0xA1

    /// Reads an EBML Element ID (1–4 bytes, preserving leading marker bit).
    public static func readElementID(from bytes: [UInt8], at offset: Int) -> (id: UInt32, length: Int)? {
        guard offset >= 0, offset < bytes.count else { return nil }
        let first = bytes[offset]
        guard first != 0 else { return nil }
        let length = first.leadingZeroBitCount + 1
        guard length >= 1, length <= 4, offset + length <= bytes.count else { return nil }
        var value: UInt32 = 0
        for i in 0..<length {
            value = (value << 8) | UInt32(bytes[offset + i])
        }
        return (value, length)
    }

    /// Reads an EBML VINT data size (1–8 bytes, stripping leading marker bit).
    /// Returns `size == nil` when the size encodes Matroska's "unknown size" (all data bits 1).
    public static func readVINTSize(from bytes: [UInt8], at offset: Int) -> (size: UInt64?, length: Int)? {
        guard offset >= 0, offset < bytes.count else { return nil }
        let first = bytes[offset]
        guard first != 0 else { return nil }
        let length = first.leadingZeroBitCount + 1
        guard length >= 1, length <= 8, offset + length <= bytes.count else { return nil }
        let mask: UInt8 = length == 8 ? 0 : UInt8(0xFF >> length)
        var value = UInt64(first & mask)
        var allOnes = (first & mask) == mask
        for i in 1..<length {
            let b = bytes[offset + i]
            value = (value << 8) | UInt64(b)
            if b != 0xFF { allOnes = false }
        }
        return (allOnes ? nil : value, length)
    }

    /// Reads a signed EBML VINT used in EBML lacing deltas.
    public static func readSignedVINT(from bytes: [UInt8], at offset: Int) -> (value: Int64, length: Int)? {
        guard let (rawSize, len) = readVINTSize(from: bytes, at: offset), let unsigned = rawSize else {
            return nil
        }
        let bias: Int64 = (Int64(1) << (7 * len - 1)) - 1
        return (Int64(unsigned) - bias, len)
    }

    /// Reads a big-endian unsigned integer of length 1...8 bytes.
    public static func readUIntBE(_ bytes: [UInt8], at offset: Int, length: Int) -> UInt64 {
        guard offset >= 0, length > 0, length <= 8, offset + length <= bytes.count else { return 0 }
        var out: UInt64 = 0
        for i in 0..<length {
            out = (out << 8) | UInt64(bytes[offset + i])
        }
        return out
    }

    /// Reads a big-endian IEEE-754 float (4 or 8 bytes).
    public static func readFloatBE(_ bytes: [UInt8], at offset: Int, length: Int) -> Double {
        guard offset >= 0 else { return 0 }
        if length == 4, offset + 4 <= bytes.count {
            let bits = UInt32(readUIntBE(bytes, at: offset, length: 4))
            return Double(Float(bitPattern: bits))
        }
        if length == 8, offset + 8 <= bytes.count {
            let bits = readUIntBE(bytes, at: offset, length: 8)
            return Double(bitPattern: bits)
        }
        return 0
    }

    /// Computes exact 48 kHz PCM frame count for a raw Opus packet per RFC 6716 Section 3.1 & 3.2.
    public static func opusPacketFrameCount48k(_ packet: Data) -> Int {
        guard !packet.isEmpty else { return 0 }
        let toc = packet[packet.startIndex]
        let config = Int(toc >> 3)
        let frameSamples: Int
        switch config {
        case 0, 4, 8, 12: frameSamples = 480     // 10 ms
        case 1, 5, 9, 13: frameSamples = 960     // 20 ms
        case 2, 6, 10, 14: frameSamples = 1920   // 40 ms
        case 3, 7, 11, 15: frameSamples = 2880   // 60 ms
        case 16, 20, 24, 28: frameSamples = 120  // 2.5 ms
        case 17, 21, 25, 29: frameSamples = 240  // 5 ms
        case 18, 22, 26, 30: frameSamples = 480  // 10 ms
        case 19, 23, 27, 31: frameSamples = 960  // 20 ms
        default: frameSamples = 960
        }

        let code = toc & 0x03
        let frameCount: Int
        switch code {
        case 0:
            frameCount = 1
        case 1, 2:
            frameCount = 2
        default:
            guard packet.count >= 2 else { return frameSamples }
            let countByte = packet[packet.index(after: packet.startIndex)]
            frameCount = max(1, min(48, Int(countByte & 0x3F)))
        }
        // RFC 6716 caps any single Opus packet to 120 ms (5760 samples at 48 kHz).
        return min(5_760, frameSamples * frameCount)
    }

    /// Parses an `OpusHead` CodecPrivate blob (RFC 7845 Section 5.1).
    public static func parseOpusHead(_ bytes: [UInt8]) -> (channels: Int, preSkip: Int, sampleRate: Int, gainLinear: Float)? {
        guard bytes.count >= 19 else { return nil }
        let magic = Array("OpusHead".utf8)
        for i in 0..<8 where bytes[i] != magic[i] {
            return nil
        }
        let channels = max(1, min(2, Int(bytes[9])))
        let preSkip = Int(UInt16(bytes[10]) | (UInt16(bytes[11]) << 8))
        let inputRate = Int(
            UInt32(bytes[12])
                | (UInt32(bytes[13]) << 8)
                | (UInt32(bytes[14]) << 16)
                | (UInt32(bytes[15]) << 24)
        )
        let gainRaw = Int16(bitPattern: UInt16(bytes[16]) | (UInt16(bytes[17]) << 8))
        let gainDb = Double(gainRaw) / 256.0
        let gainLinear = Float(pow(10.0, gainDb / 20.0))
        return (channels, preSkip, inputRate > 0 ? inputRate : 48_000, gainLinear)
    }

    /// Parses WebM Segment header (`Info` + `Tracks`) up to the first `Cluster`.
    public static func parseHeader(from data: Data) -> WebMOpusHeaderInfo? {
        let bytes = [UInt8](data)
        var pos = 0

        // 1. EBML header
        guard let (ebmlId, ebmlIdLen) = readElementID(from: bytes, at: pos),
              ebmlId == idEBML,
              let (ebmlSizeOpt, ebmlSizeLen) = readVINTSize(from: bytes, at: pos + ebmlIdLen),
              let ebmlSize = ebmlSizeOpt,
              ebmlSize <= UInt64(bytes.count) else {
            return nil
        }
        let headerHeaderLen = ebmlIdLen + ebmlSizeLen
        guard Int(ebmlSize) <= bytes.count - headerHeaderLen else { return nil }
        pos += headerHeaderLen + Int(ebmlSize)
        guard pos < bytes.count else { return nil }

        // 2. Segment element
        guard let (segId, segIdLen) = readElementID(from: bytes, at: pos),
              segId == idSegment,
              let (segSizeOpt, segSizeLen) = readVINTSize(from: bytes, at: pos + segIdLen) else {
            return nil
        }
        pos += segIdLen + segSizeLen
        let segmentEnd: Int
        if let segSize = segSizeOpt {
            segmentEnd = min(bytes.count, pos + Int(min(segSize, UInt64(Int.max / 2))))
        } else {
            segmentEnd = bytes.count
        }

        var timestampScaleNs: UInt64 = 1_000_000
        var rawDuration: Double? = nil
        var foundOpusTrack = false
        var trackNumber: UInt64 = 1
        var channels = 2
        var sampleRate = 48_000
        var preSkip = 312
        var gainLinear: Float = 1.0
        var firstClusterOffset: Int64 = -1

        while pos < segmentEnd {
            let elemStart = pos
            guard let (elemId, idLen) = readElementID(from: bytes, at: pos),
                  let (elemSizeOpt, sizeLen) = readVINTSize(from: bytes, at: pos + idLen) else {
                break
            }
            let payloadStart = pos + idLen + sizeLen
            if elemId == idCluster {
                firstClusterOffset = Int64(elemStart)
                break
            }
            guard let elemSize = elemSizeOpt else { break }
            let payloadEnd = payloadStart + Int(min(elemSize, UInt64(Int.max / 2)))
            guard payloadEnd <= segmentEnd else { break }

            if elemId == idInfo {
                parseInfo(
                    bytes: bytes,
                    start: payloadStart,
                    end: payloadEnd,
                    timestampScaleNs: &timestampScaleNs,
                    rawDuration: &rawDuration
                )
            } else if elemId == idTracks {
                parseTracks(
                    bytes: bytes,
                    start: payloadStart,
                    end: payloadEnd,
                    foundOpus: &foundOpusTrack,
                    trackNumber: &trackNumber,
                    channels: &channels,
                    sampleRate: &sampleRate,
                    preSkip: &preSkip,
                    gainLinear: &gainLinear
                )
            }

            pos = payloadEnd
        }

        guard foundOpusTrack else { return nil }
        let durationSeconds: Double? = rawDuration.flatMap { raw in
            guard raw.isFinite, raw > 0 else { return nil }
            let seconds = raw * Double(timestampScaleNs) / 1_000_000_000.0
            guard seconds.isFinite, seconds > 0, seconds <= 86_400.0 * 7 else { return nil }
            return seconds
        }
        return WebMOpusHeaderInfo(
            audioTrackNumber: trackNumber,
            channelCount: channels,
            sampleRateHz: sampleRate > 0 ? sampleRate : 48_000,
            preSkipSamples48k: preSkip,
            outputGainLinear: gainLinear,
            timestampScaleNs: timestampScaleNs,
            durationSeconds: durationSeconds,
            firstClusterOffset: firstClusterOffset >= 0 ? firstClusterOffset : Int64(pos)
        )
    }

    /// Parses one `SimpleBlock` or `Block` payload into 1+ raw Opus packets (supporting all Matroska lacing modes).
    public static func parseBlockPackets(
        payload: [UInt8],
        expectedTrack: UInt64,
        clusterTimestampMs: Double,
        timestampScaleNs: UInt64
    ) -> [WebMOpusPacket] {
        guard let (trackNumOpt, trackLen) = readVINTSize(from: payload, at: 0),
              let trackNum = trackNumOpt,
              trackNum == expectedTrack,
              trackLen + 3 <= payload.count else {
            return []
        }

        let relRaw = (UInt16(payload[trackLen]) << 8) | UInt16(payload[trackLen + 1])
        let relSigned = Int16(bitPattern: relRaw)
        let flags = payload[trackLen + 2]
        let lacing = (flags >> 1) & 0x03
        let scaleMs = Double(timestampScaleNs) / 1_000_000.0
        let baseTimestampMs = clusterTimestampMs + Double(relSigned) * scaleMs
        let frameStart = trackLen + 3
        guard frameStart < payload.count else { return [] }

        switch lacing {
        case 0:
            let data = Data(payload[frameStart..<payload.count])
            return [WebMOpusPacket(
                timestampMs: baseTimestampMs,
                data: data,
                frameCount48k: opusPacketFrameCount48k(data)
            )]

        case 1: // Xiph lacing
            guard frameStart < payload.count else { return [] }
            let frameCount = Int(payload[frameStart]) + 1
            var cursor = frameStart + 1
            var sizes: [Int] = []
            sizes.reserveCapacity(frameCount)
            var sumSizes = 0
            if frameCount >= 2 {
                for _ in 0..<(frameCount - 1) {
                    var size = 0
                    var terminated = false
                    while cursor < payload.count {
                        let b = Int(payload[cursor])
                        cursor += 1
                        let (nextSize, ov) = size.addingReportingOverflow(b)
                        guard !ov, nextSize <= payload.count - cursor else { return [] }
                        size = nextSize
                        if b < 255 {
                            terminated = true
                            break
                        }
                    }
                    guard terminated else { return [] }
                    let (nextSum, sumOv) = sumSizes.addingReportingOverflow(size)
                    guard !sumOv, nextSum <= payload.count - cursor else { return [] }
                    sizes.append(size)
                    sumSizes = nextSum
                }
            }
            let lastSize = payload.count - cursor - sumSizes
            guard lastSize >= 0 else { return [] }
            sizes.append(lastSize)
            return sliceLacedPackets(payload: payload, start: cursor, sizes: sizes, baseTimestampMs: baseTimestampMs)

        case 2: // Fixed-size lacing
            guard frameStart < payload.count else { return [] }
            let frameCount = Int(payload[frameStart]) + 1
            let cursor = frameStart + 1
            let remaining = payload.count - cursor
            guard remaining > 0, remaining % frameCount == 0 else { return [] }
            let frameSize = remaining / frameCount
            let sizes = [Int](repeating: frameSize, count: frameCount)
            return sliceLacedPackets(payload: payload, start: cursor, sizes: sizes, baseTimestampMs: baseTimestampMs)

        case 3: // EBML lacing
            guard frameStart < payload.count else { return [] }
            let frameCount = Int(payload[frameStart]) + 1
            var cursor = frameStart + 1
            if frameCount == 1 {
                let remaining = payload.count - cursor
                guard remaining > 0 else { return [] }
                return sliceLacedPackets(payload: payload, start: cursor, sizes: [remaining], baseTimestampMs: baseTimestampMs)
            }
            guard let (firstSizeOpt, firstLen) = readVINTSize(from: payload, at: cursor),
                  let firstSize = firstSizeOpt else {
                return []
            }
            cursor += firstLen
            guard cursor <= payload.count, firstSize <= UInt64(payload.count - cursor) else { return [] }
            let firstSizeInt = Int(firstSize)
            var sizes: [Int] = [firstSizeInt]
            sizes.reserveCapacity(frameCount)
            var prevSize = Int64(firstSizeInt)
            var sumSizes = firstSizeInt
            if frameCount > 2 {
                for _ in 1..<(frameCount - 1) {
                    guard let (delta, dLen) = readSignedVINT(from: payload, at: cursor) else { return [] }
                    cursor += dLen
                    guard cursor <= payload.count else { return [] }
                    let (nextSize64, ov) = prevSize.addingReportingOverflow(delta)
                    guard !ov, nextSize64 >= 0, nextSize64 <= Int64(payload.count - cursor) else { return [] }
                    prevSize = nextSize64
                    let frameSize = Int(nextSize64)
                    let (nextSum, sumOv) = sumSizes.addingReportingOverflow(frameSize)
                    guard !sumOv, nextSum <= payload.count - cursor else { return [] }
                    sizes.append(frameSize)
                    sumSizes = nextSum
                }
            }
            let lastSize = payload.count - cursor - sumSizes
            guard lastSize >= 0 else { return [] }
            sizes.append(lastSize)
            return sliceLacedPackets(payload: payload, start: cursor, sizes: sizes, baseTimestampMs: baseTimestampMs)

        default:
            return []
        }
    }

    private static func sliceLacedPackets(
        payload: [UInt8],
        start: Int,
        sizes: [Int],
        baseTimestampMs: Double
    ) -> [WebMOpusPacket] {
        var out: [WebMOpusPacket] = []
        out.reserveCapacity(sizes.count)
        var cursor = start
        var tsMs = baseTimestampMs
        for size in sizes {
            guard size > 0, cursor + size <= payload.count else { break }
            let data = Data(payload[cursor..<(cursor + size)])
            let frames = opusPacketFrameCount48k(data)
            out.append(WebMOpusPacket(timestampMs: tsMs, data: data, frameCount48k: frames))
            tsMs += Double(frames) / 48.0
            cursor += size
        }
        return out
    }

    private static func parseInfo(
        bytes: [UInt8],
        start: Int,
        end: Int,
        timestampScaleNs: inout UInt64,
        rawDuration: inout Double?
    ) {
        var pos = start
        while pos < end {
            guard let (id, idLen) = readElementID(from: bytes, at: pos),
                  let (sizeOpt, sizeLen) = readVINTSize(from: bytes, at: pos + idLen),
                  let size = sizeOpt else {
                break
            }
            let pStart = pos + idLen + sizeLen
            let pEnd = pStart + Int(size)
            guard pEnd <= end else { break }
            if id == idTimestampScale {
                let scale = readUIntBE(bytes, at: pStart, length: Int(size))
                if scale > 0 { timestampScaleNs = scale }
            } else if id == idDuration {
                let dur = readFloatBE(bytes, at: pStart, length: Int(size))
                if dur > 0 { rawDuration = dur }
            }
            pos = pEnd
        }
    }

    private static func parseTracks(
        bytes: [UInt8],
        start: Int,
        end: Int,
        foundOpus: inout Bool,
        trackNumber: inout UInt64,
        channels: inout Int,
        sampleRate: inout Int,
        preSkip: inout Int,
        gainLinear: inout Float
    ) {
        var pos = start
        while pos < end {
            guard let (id, idLen) = readElementID(from: bytes, at: pos),
                  let (sizeOpt, sizeLen) = readVINTSize(from: bytes, at: pos + idLen),
                  let size = sizeOpt else {
                break
            }
            let pStart = pos + idLen + sizeLen
            let pEnd = pStart + Int(size)
            guard pEnd <= end else { break }
            if id == idTrackEntry {
                var tNum: UInt64 = 1
                var tType: UInt64 = 0
                var codecId = ""
                var codecPrivate: [UInt8] = []
                var audioCh = 2
                var audioRate = 48_000

                var tPos = pStart
                while tPos < pEnd {
                    guard let (cid, cidLen) = readElementID(from: bytes, at: tPos),
                          let (cSizeOpt, cSizeLen) = readVINTSize(from: bytes, at: tPos + cidLen),
                          let cSize = cSizeOpt else {
                        break
                    }
                    let cStart = tPos + cidLen + cSizeLen
                    let cEnd = cStart + Int(cSize)
                    guard cEnd <= pEnd else { break }
                    switch cid {
                    case idTrackNumber:
                        tNum = readUIntBE(bytes, at: cStart, length: Int(cSize))
                    case idTrackType:
                        tType = readUIntBE(bytes, at: cStart, length: Int(cSize))
                    case idCodecID:
                        codecId = String(bytes: bytes[cStart..<cEnd], encoding: .ascii) ?? ""
                    case idCodecPrivate:
                        codecPrivate = Array(bytes[cStart..<cEnd])
                    case idAudio:
                        var aPos = cStart
                        while aPos < cEnd {
                            guard let (aid, aidLen) = readElementID(from: bytes, at: aPos),
                                  let (aSizeOpt, aSizeLen) = readVINTSize(from: bytes, at: aPos + aidLen),
                                  let aSize = aSizeOpt else {
                                break
                            }
                            let aStart = aPos + aidLen + aSizeLen
                            guard aSize <= UInt64(max(0, cEnd - aStart)) else { break }
                            let aEnd = aStart + Int(aSize)
                            guard aEnd <= cEnd else { break }
                            if aid == idChannels {
                                let rawCh = readUIntBE(bytes, at: aStart, length: Int(aSize))
                                audioCh = max(1, min(2, Int(min(rawCh, 2))))
                            } else if aid == idSamplingFrequency {
                                let rawSr = readFloatBE(bytes, at: aStart, length: Int(aSize))
                                if rawSr.isFinite, rawSr >= 8_000, rawSr <= 384_000 {
                                    audioRate = ReChordSafeMath.safeRoundedInt(
                                        rawSr,
                                        min: 8_000,
                                        max: 384_000,
                                        default: audioRate
                                    )
                                }
                            }
                            aPos = aEnd
                        }
                    default:
                        break
                    }
                    tPos = cEnd
                }

                if tType == 2 && codecId == "A_OPUS" {
                    foundOpus = true
                    trackNumber = tNum
                    channels = audioCh
                    sampleRate = audioRate
                    if let head = parseOpusHead(codecPrivate) {
                        channels = head.channels
                        preSkip = head.preSkip
                        gainLinear = head.gainLinear
                    }
                    return
                }
            }
            pos = pEnd
        }
    }
}
