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

// MARK: - CoreAudio Opus Packet Decoder (AudioConverter)

/// Wraps Apple's built-in `AudioToolbox` `kAudioFormatOpus` decoder to convert raw Opus packets
/// into non-interleaved Float32 PCM at the active `AVAudioEngine` hardware sample rate.
public final class CoreAudioOpusDecoder {
    private var converter: AudioConverterRef?
    public let inputChannels: Int
    public let outputSampleRate: Double
    private let outputGainLinear: Float

    private final class InputContext {
        var packetBuffer: UnsafeMutableRawPointer?
        var packetCapacity: Int = 0
        var packetLength: Int = 0
        let packetDescPtr: UnsafeMutablePointer<AudioStreamPacketDescription>
        var consumed = false

        init() {
            packetDescPtr = UnsafeMutablePointer<AudioStreamPacketDescription>.allocate(capacity: 1)
            packetDescPtr.initialize(to: AudioStreamPacketDescription())
        }

        deinit {
            packetBuffer?.deallocate()
            packetDescPtr.deinitialize(count: 1)
            packetDescPtr.deallocate()
        }

        func storePacket(_ data: Data, frameCount48k: Int) {
            let count = data.count
            if count > packetCapacity {
                packetBuffer?.deallocate()
                let newCap = max(count, 2048)
                packetBuffer = UnsafeMutableRawPointer.allocate(byteCount: newCap, alignment: 16)
                packetCapacity = newCap
            }
            if let dst = packetBuffer, count > 0 {
                data.withUnsafeBytes { raw in
                    if let src = raw.baseAddress {
                        memcpy(dst, src, count)
                    }
                }
            }
            packetLength = count
            packetDescPtr.pointee = AudioStreamPacketDescription(
                mStartOffset: 0,
                mVariableFramesInPacket: UInt32(max(120, frameCount48k)),
                mDataByteSize: UInt32(count)
            )
            consumed = false
        }
    }

    private let context = InputContext()
    private let outputABL: UnsafeMutableAudioBufferListPointer

    public init(inputChannels: Int, outputSampleRate: Double, outputGainLinear: Float = 1.0) throws {
        guard (1...2).contains(inputChannels),
              outputSampleRate.isFinite,
              outputSampleRate >= 8_000,
              outputSampleRate <= 384_000 else {
            throw RemoteLosslessStreamError.coreAudioFormatFailed(kAudio_ParamError)
        }
        self.inputChannels = inputChannels
        self.outputSampleRate = outputSampleRate
        self.outputGainLinear = outputGainLinear.isFinite ? outputGainLinear : 1.0
        self.outputABL = AudioBufferList.allocate(maximumBuffers: self.inputChannels)

        var outASBD = AudioStreamBasicDescription(
            mSampleRate: self.outputSampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsNonInterleaved | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: 4,
            mChannelsPerFrame: UInt32(self.inputChannels),
            mBitsPerChannel: 32,
            mReserved: 0
        )

        var created: AudioConverterRef?
        // Try variable frames-per-packet first (handles 2.5–60 ms Opus frames), then 960-frame standard fallback.
        var status: OSStatus = kAudioConverterErr_FormatNotSupported
        for fpp in [UInt32(0), UInt32(960)] {
            var inASBD = AudioStreamBasicDescription(
                mSampleRate: 48_000,
                mFormatID: kAudioFormatOpus,
                mFormatFlags: 0,
                mBytesPerPacket: 0,
                mFramesPerPacket: fpp,
                mBytesPerFrame: 0,
                mChannelsPerFrame: UInt32(self.inputChannels),
                mBitsPerChannel: 0,
                mReserved: 0
            )
            status = AudioConverterNew(&inASBD, &outASBD, &created)
            if status == noErr, created != nil {
                break
            }
        }
        guard status == noErr, let conv = created else {
            // `deinit` runs because all stored properties are initialized; `deinit` is the sole owner of `outputABL`.
            throw RemoteLosslessStreamError.coreAudioFormatFailed(status)
        }
        self.converter = conv
    }

    deinit {
        if let conv = converter {
            AudioConverterDispose(conv)
        }
        free(outputABL.unsafeMutablePointer)
    }

    public func reset() {
        if let conv = converter {
            AudioConverterReset(conv)
        }
    }

    /// Decodes a single raw Opus packet into planar stereo Float32 arrays (`left`, `right`).
    /// Returns the number of decoded output frames written at `outputSampleRate`.
    public func decodePacket(
        _ packet: Data,
        frameCount48k: Int,
        leftOut: inout [Float],
        rightOut: inout [Float]
    ) -> Int {
        guard let converter, !packet.isEmpty else { return 0 }
        let expectedOutFrames = max(
            128,
            Int(ceil(Double(max(frameCount48k, 960)) * (outputSampleRate / 48_000.0))) + 64
        )
        if leftOut.count < expectedOutFrames {
            leftOut = [Float](repeating: 0, count: expectedOutFrames)
        }
        if rightOut.count < expectedOutFrames {
            rightOut = [Float](repeating: 0, count: expectedOutFrames)
        }

        context.storePacket(packet, frameCount48k: frameCount48k)

        var ioPackets = UInt32(expectedOutFrames)
        let ablPtr = outputABL

        let status: OSStatus = leftOut.withUnsafeMutableBufferPointer { lBuf in
            rightOut.withUnsafeMutableBufferPointer { rBuf in
                ablPtr[0] = AudioBuffer(
                    mNumberChannels: 1,
                    mDataByteSize: UInt32(expectedOutFrames * MemoryLayout<Float>.size),
                    mData: lBuf.baseAddress
                )
                if inputChannels >= 2 {
                    ablPtr[1] = AudioBuffer(
                        mNumberChannels: 1,
                        mDataByteSize: UInt32(expectedOutFrames * MemoryLayout<Float>.size),
                        mData: rBuf.baseAddress
                    )
                }
                return AudioConverterFillComplexBuffer(
                    converter,
                    Self.inputDataProc,
                    Unmanaged.passUnretained(context).toOpaque(),
                    &ioPackets,
                    ablPtr.unsafeMutablePointer,
                    nil
                )
            }
        }

        // Note: CoreAudio returns `noMoreDataStatus` (our sentinel "no more input for this packet") after draining decoded frames.
        guard (status == noErr || status == Self.noMoreDataStatus), ioPackets > 0 else {
            return 0
        }

        let produced = Int(ioPackets)
        if inputChannels == 1 {
            for i in 0..<produced {
                rightOut[i] = leftOut[i]
            }
        }
        if abs(outputGainLinear - 1.0) > 0.001 {
            let g = outputGainLinear
            for i in 0..<produced {
                leftOut[i] *= g
                rightOut[i] *= g
            }
        }
        return produced
    }

    private static let noMoreDataStatus: OSStatus = 0x6E6F6D72 // 'nomr'

    private static let inputDataProc: AudioConverterComplexInputDataProc = {
        _, ioNumberDataPackets, ioData, outDataPacketDescription, inUserData in
        guard let inUserData else {
            ioNumberDataPackets.pointee = 0
            return noMoreDataStatus
        }
        let ctx = Unmanaged<InputContext>.fromOpaque(inUserData).takeUnretainedValue()
        if ctx.consumed || ctx.packetLength == 0 || ctx.packetBuffer == nil {
            ioNumberDataPackets.pointee = 0
            return noMoreDataStatus
        }
        ctx.consumed = true
        ioNumberDataPackets.pointee = 1
        let abl = UnsafeMutableAudioBufferListPointer(ioData)
        abl[0].mNumberChannels = 0
        abl[0].mDataByteSize = UInt32(ctx.packetLength)
        abl[0].mData = ctx.packetBuffer
        if let outDesc = outDataPacketDescription {
            outDesc.pointee = ctx.packetDescPtr
        }
        return noErr
    }
}

// MARK: - Progressive Disk-Backed WebM Opus HTTP Streamer

/// Progressive disk-backed HTTP stream for WebM/Opus (`audio/webm; codecs="opus"`, YouTube itag 251).
/// Downloads on a dedicated serial delegate queue, demuxes EBML Clusters + decodes Opus via CoreAudio
/// on a detached background task, and feeds planar Float32 stereo PCM into the lock-free SPSC ring buffer.
public final class ProgressiveWebMOpusStream: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private static let logger = Logger(subsystem: "com.rechord.app", category: "WebMOpusStream")
    private static let maxCacheBytes: Int64 = 150 * 1024 * 1024 // 150 MB bounded LRU cache
    internal static let defaultMaxDownloadBytes: Int64 = 150 * 1024 * 1024 // 150 MB hard per-track cap
    private static let stalePartFileAgeSeconds: TimeInterval = 3600 // 1 hour orphan sweep threshold
    private static let prepareQueue = DispatchQueue(
        label: "com.rechord.webmopus.prepare",
        qos: .userInitiated,
        attributes: .concurrent
    )
    private static var defaultUserAgent: String { ReChordVersion.userAgent }

    public let sourceURL: URL
    public let headers: [String: String]
    private let maxDownloadBytes: Int64
    private let customSessionConfiguration: URLSessionConfiguration?

    private let condition = NSCondition()
    private var session: URLSession?
    private var dataTask: URLSessionDataTask?
    private let delegateQueue: OperationQueue

    private let cacheDirectory: URL
    private let finalCacheURL: URL
    private let partFileURL: URL

    private var writeFd: Int32 = -1
    private var readFd: Int32 = -1

    private var receivedBytes: Int64 = 0
    private var expectedTotalBytes: Int64 = -1
    private var httpStatusCode: Int?
    private var isFinished: Bool = false
    private var isCancelled: Bool = false
    private var isDownloadSuspended: Bool = false
    private var headerVerified: Bool = false
    private var streamError: Error?
    private var didMoveToFinalCache: Bool = false
    private var parsedHeader: WebMOpusHeaderInfo?

    public convenience init(url: URL, headers: [String: String] = [:]) {
        self.init(
            url: url,
            headers: headers,
            cacheDirectory: nil,
            maxDownloadBytes: Self.defaultMaxDownloadBytes,
            sessionConfiguration: nil
        )
    }

    internal init(
        url: URL,
        headers: [String: String] = [:],
        cacheDirectory: URL? = nil,
        maxDownloadBytes: Int64 = ProgressiveWebMOpusStream.defaultMaxDownloadBytes,
        sessionConfiguration: URLSessionConfiguration? = nil
    ) {
        self.sourceURL = url
        self.headers = headers
        self.maxDownloadBytes = max(1024, maxDownloadBytes)
        self.customSessionConfiguration = sessionConfiguration

        let queue = OperationQueue()
        queue.name = "com.rechord.webmopus.net"
        queue.maxConcurrentOperationCount = 1
        self.delegateQueue = queue

        let dir: URL
        if let cacheDirectory {
            dir = cacheDirectory
        } else {
            let cachesRoot = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            dir = cachesRoot.appendingPathComponent("ReChordOpusCache", isDirectory: true)
        }
        self.cacheDirectory = dir

        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        let hash = digest.map { String(format: "%02x", $0) }.joined()
        self.finalCacheURL = dir.appendingPathComponent("\(hash).webm")
        self.partFileURL = dir.appendingPathComponent("\(hash)-\(UUID().uuidString).webm.part")

        super.init()
    }

    deinit {
        cancel()
        closeFileDescriptors()
    }

    /// Returns true for WebM/Matroska Opus streams that require our EBML demuxer + CoreAudio Opus decoder.
    /// MP4-packaged Opus (`audio/mp4; codecs="opus"`, itag 774) plays natively via `AVPlayer` on iOS 18+.
    public static func shouldUseWebMOpusStreamer(codecName: String, mimeType: String?, url: URL) -> Bool {
        let lowerMime = (mimeType ?? "").lowercased()
        let lowerCodec = codecName.lowercased()
        let ext = url.pathExtension.lowercased()
        if ext == "webm" {
            return true
        }
        if lowerMime.contains("audio/mp4") || lowerMime.contains("mp4a") {
            return false
        }
        if lowerMime.contains("webm") && (lowerMime.contains("opus") || lowerCodec.contains("opus")) {
            return true
        }
        if lowerCodec == "opus" {
            if ext == "m4a" || ext == "mp4" || ext == "caf" {
                return false
            }
            if let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
               let mimeParam = comps.queryItems?.first(where: { $0.name == "mime" })?.value?.lowercased(),
               mimeParam.contains("mp4") {
                return false
            }
            return true
        }
        return false
    }

    public func prepare(minBufferBytes: Int64 = 65_536, timeoutSeconds: Double = 10.0) async throws -> PreparedLosslessStreamInfo {
        let isCacheHit = try beginStreamOrCacheHit()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                Self.prepareQueue.async {
                    do {
                        if !isCacheHit {
                            try self.waitForInitialBuffer(minBytes: minBufferBytes, timeoutSeconds: timeoutSeconds)
                        }
                        let info = try self.probeWebMHeader()
                        continuation.resume(returning: info)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            self.cancel()
        }
    }

    /// Suspends the underlying progressive HTTP download while playback is paused.
    public func suspendDownload() {
        condition.lock()
        let task = (!isCancelled && !isFinished && !isDownloadSuspended) ? dataTask : nil
        if task != nil {
            isDownloadSuspended = true
        }
        condition.unlock()
        task?.suspend()
    }

    /// Resumes a suspended progressive HTTP download when playback resumes or seeks.
    public func resumeDownload() {
        condition.lock()
        let task = (!isCancelled && !isFinished && isDownloadSuspended) ? dataTask : nil
        if task != nil {
            isDownloadSuspended = false
            condition.broadcast()
        }
        condition.unlock()
        task?.resume()
    }

    /// Wakes any blocked reader waiting on progressive download bytes (e.g. on decode task cancellation).
    public func wakeReaders() {
        condition.lock()
        condition.broadcast()
        condition.unlock()
    }

    private func beginStreamOrCacheHit() throws -> Bool {
        if sourceURL.isFileURL {
            let path = sourceURL.path
            guard FileManager.default.fileExists(atPath: path),
                  let attrs = try? FileManager.default.attributesOfItem(atPath: path),
                  let fileSize = attrs[.size] as? Int64,
                  fileSize > 1024 else {
                throw RemoteLosslessStreamError.fileIOFailed("Cached WebM Opus file unavailable.")
            }
            let fd = open(path, O_RDONLY)
            guard fd >= 0 else {
                throw RemoteLosslessStreamError.fileIOFailed("open local WebM failed errno=\(errno)")
            }
            condition.lock()
            self.readFd = fd
            self.receivedBytes = fileSize
            self.expectedTotalBytes = fileSize
            self.isFinished = true
            // Mark final so cancel()/deinit never deletes an externally managed cache file.
            self.didMoveToFinalCache = true
            condition.unlock()
            return true
        }

        try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)

        if FileManager.default.fileExists(atPath: finalCacheURL.path),
           let attrs = try? FileManager.default.attributesOfItem(atPath: finalCacheURL.path),
           let fileSize = attrs[.size] as? Int64,
           fileSize > 1024 {
            let fd = open(finalCacheURL.path, O_RDONLY)
            if fd >= 0 {
                condition.lock()
                self.readFd = fd
                self.receivedBytes = fileSize
                self.expectedTotalBytes = fileSize
                self.isFinished = true
                self.didMoveToFinalCache = true
                condition.unlock()
                try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: finalCacheURL.path)
                return true
            }
        }

        let wfd = open(partFileURL.path, O_CREAT | O_TRUNC | O_WRONLY, 0o644)
        guard wfd >= 0 else {
            throw RemoteLosslessStreamError.fileIOFailed("open write failed errno=\(errno)")
        }
        let rfd = open(partFileURL.path, O_RDONLY)
        guard rfd >= 0 else {
            close(wfd)
            try? FileManager.default.removeItem(at: partFileURL)
            throw RemoteLosslessStreamError.fileIOFailed("open read failed errno=\(errno)")
        }

        condition.lock()
        self.writeFd = wfd
        self.readFd = rfd
        if let clen = Self.extractContentLength(from: sourceURL), clen > 0 {
            self.expectedTotalBytes = clen
        }
        condition.unlock()

        let config = customSessionConfiguration ?? {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 15
            cfg.timeoutIntervalForResource = 600
            return cfg
        }()
        let urlSession = URLSession(configuration: config, delegate: self, delegateQueue: delegateQueue)

        var request = URLRequest(url: sourceURL)
        request.httpMethod = "GET"
        for (k, v) in headers {
            request.setValue(v, forHTTPHeaderField: k)
        }
        if !headers.keys.contains(where: { $0.caseInsensitiveCompare("User-Agent") == .orderedSame }) {
            request.setValue(Self.defaultUserAgent, forHTTPHeaderField: "User-Agent")
        }

        let task = urlSession.dataTask(with: request)
        condition.lock()
        self.session = urlSession
        self.dataTask = task
        condition.unlock()
        task.resume()
        return false
    }

    public func cancel() {
        condition.lock()
        let alreadyCancelled = isCancelled
        isCancelled = true
        let task = dataTask
        let sess = session
        dataTask = nil
        session = nil
        let shouldDeletePart = !didMoveToFinalCache
        condition.broadcast()
        condition.unlock()

        if !alreadyCancelled {
            task?.cancel()
            sess?.invalidateAndCancel()
            if shouldDeletePart {
                try? FileManager.default.removeItem(at: partFileURL)
            }
        }
    }

    /// Runs the progressive EBML demux + CoreAudio Opus decode loop on a dedicated non-cooperative decode queue,
    /// pushing planar Float32 stereo PCM into `renderState.ring`.
    /// Only calls `renderState.markEOF` on clean normal EOF (never on cancel, generation change, or errors).
    func decodeLoop(
        startSeconds: Double,
        targetSampleRate: Double,
        generation: UInt64,
        renderState: PlaybackRenderState,
        cancellationToken: DecodeCancellationToken = DecodeCancellationToken(),
        onDurationUpdated: (@Sendable (Double) -> Void)? = nil,
        onError: (@Sendable (String) -> Void)? = nil
    ) {
        let isAborted: () -> Bool = {
            cancellationToken.isCancelled || renderState.currentGeneration() != generation
        }

        condition.lock()
        let header = parsedHeader
        condition.unlock()

        guard let header else {
            if !isAborted() && !checkCancelled() {
                onError?(currentStreamError()?.localizedDescription ?? "WebM Opus header unavailable.")
            }
            return
        }
        if let dur = header.durationSeconds, dur > 0 {
            onDurationUpdated?(dur)
        }

        let decoder: CoreAudioOpusDecoder
        do {
            decoder = try CoreAudioOpusDecoder(
                inputChannels: header.channelCount,
                outputSampleRate: targetSampleRate,
                outputGainLinear: header.outputGainLinear
            )
        } catch {
            Self.logger.error("CoreAudio Opus decoder init failed: \(error.localizedDescription, privacy: .public)")
            if !isAborted() && !checkCancelled() {
                onError?("CoreAudio Opus decoder init failed: \(error.localizedDescription)")
            }
            return
        }

        let targetMs = ReChordSafeMath.clampedFinite(startSeconds * 1000.0, min: 0, max: 86_400_000.0 * 7, default: 0)
        // Opus pre-roll on seek: start decoding ~80 ms earlier so decoder state converges cleanly
        let decodeFromMs = targetMs > 0.5 ? max(0, targetMs - 80.0) : 0.0
        var remainingPreSkipFrames: Int = targetMs < 0.5
            ? ReChordSafeMath.safeRoundedInt(Double(header.preSkipSamples48k) * (targetSampleRate / 48_000.0), min: 0, max: 1_000_000, default: 0)
            : 0

        var filePos = max(0, header.firstClusterOffset)
        var leftBuf = [Float](repeating: 0, count: 4096)
        var rightBuf = [Float](repeating: 0, count: 4096)
        var skipProcessor = SkipSilenceProcessor()
        let scaleMs = Double(header.timestampScaleNs) / 1_000_000.0
        let maxBlockPayloadBytes: UInt64 = 4 * 1024 * 1024

        var reachedNormalEOF = false

        while !isAborted() && !checkCancelled() {
            guard let (elemId, elemSizeOpt, payloadOffset) = readElementHeader(at: filePos, shouldCancel: isAborted) else {
                if !isAborted() && !checkCancelled() && currentStreamError() == nil {
                    reachedNormalEOF = true
                }
                break
            }

            if elemId != WebMOpusDemuxer.idCluster {
                guard let elemSize = elemSizeOpt,
                      let elemSize64 = Int64(exactly: elemSize) else {
                    if !isAborted() && !checkCancelled() && currentStreamError() == nil {
                        reachedNormalEOF = true
                    }
                    break
                }
                let (nextPos, ov) = payloadOffset.addingReportingOverflow(elemSize64)
                guard !ov, nextPos > filePos else {
                    if !isAborted() && !checkCancelled() && currentStreamError() == nil {
                        reachedNormalEOF = true
                    }
                    break
                }
                filePos = nextPos
                continue
            }

            let clusterEnd: Int64?
            if let elemSize = elemSizeOpt {
                guard let elemSize64 = Int64(exactly: elemSize) else { break }
                let (endPos, ov) = payloadOffset.addingReportingOverflow(elemSize64)
                guard !ov, endPos >= payloadOffset else { break }
                clusterEnd = endPos
            } else {
                clusterEnd = nil
            }
            var clusterPos = payloadOffset
            var clusterTimestampMs: Double = 0

            while !isAborted() && !checkCancelled() {
                if let end = clusterEnd, clusterPos >= end {
                    break
                }
                guard let (childId, childSizeOpt, childPayloadOffset) = readElementHeader(at: clusterPos, shouldCancel: isAborted) else {
                    if !isAborted() && !checkCancelled() && currentStreamError() == nil {
                        reachedNormalEOF = true
                    }
                    filePos = Int64.max
                    break
                }
                // Handle unknown-size Cluster terminating at the next top-level element (e.g. next Cluster or Cues)
                if clusterEnd == nil && (childId == WebMOpusDemuxer.idCluster || childId == 0x1C53BB6B || childId == WebMOpusDemuxer.idSegment) {
                    filePos = clusterPos
                    break
                }
                guard let childSize = childSizeOpt,
                      let childSize64 = Int64(exactly: childSize) else {
                    filePos = Int64.max
                    break
                }
                let (childNextPos, childOv) = childPayloadOffset.addingReportingOverflow(childSize64)
                guard !childOv, childNextPos >= childPayloadOffset else {
                    filePos = Int64.max
                    break
                }

                if childId == WebMOpusDemuxer.idClusterTimestamp {
                    if childSize <= 8,
                       let tsBytes = readExactBytes(at: childPayloadOffset, count: Int(childSize), shouldCancel: isAborted) {
                        let rawTs = WebMOpusDemuxer.readUIntBE(tsBytes, at: 0, length: tsBytes.count)
                        let tsMs = Double(rawTs) * scaleMs
                        if tsMs.isFinite {
                            clusterTimestampMs = tsMs
                        }
                    }
                } else if childId == WebMOpusDemuxer.idSimpleBlock {
                    if childSize <= maxBlockPayloadBytes,
                       let blockBytes = readExactBytes(at: childPayloadOffset, count: Int(childSize), shouldCancel: isAborted) {
                        processBlock(
                            payload: blockBytes,
                            header: header,
                            clusterTimestampMs: clusterTimestampMs,
                            decodeFromMs: decodeFromMs,
                            targetMs: targetMs,
                            targetSampleRate: targetSampleRate,
                            decoder: decoder,
                            remainingPreSkipFrames: &remainingPreSkipFrames,
                            leftBuf: &leftBuf,
                            rightBuf: &rightBuf,
                            skipProcessor: &skipProcessor,
                            generation: generation,
                            renderState: renderState,
                            cancellationToken: cancellationToken
                        )
                    }
                } else if childId == WebMOpusDemuxer.idBlockGroup {
                    if childSize <= maxBlockPayloadBytes,
                       let groupBytes = readExactBytes(at: childPayloadOffset, count: Int(childSize), shouldCancel: isAborted) {
                        var gPos = 0
                        while gPos < groupBytes.count {
                            guard let (gid, gidLen) = WebMOpusDemuxer.readElementID(from: groupBytes, at: gPos),
                                  let (gSizeOpt, gSizeLen) = WebMOpusDemuxer.readVINTSize(from: groupBytes, at: gPos + gidLen),
                                  let gSize = gSizeOpt else {
                                break
                            }
                            let gStart = gPos + gidLen + gSizeLen
                            guard gSize <= UInt64(max(0, groupBytes.count - gStart)) else { break }
                            let gEnd = gStart + Int(gSize)
                            guard gEnd <= groupBytes.count else { break }
                            if gid == WebMOpusDemuxer.idBlock {
                                processBlock(
                                    payload: Array(groupBytes[gStart..<gEnd]),
                                    header: header,
                                    clusterTimestampMs: clusterTimestampMs,
                                    decodeFromMs: decodeFromMs,
                                    targetMs: targetMs,
                                    targetSampleRate: targetSampleRate,
                                    decoder: decoder,
                                    remainingPreSkipFrames: &remainingPreSkipFrames,
                                    leftBuf: &leftBuf,
                                    rightBuf: &rightBuf,
                                    skipProcessor: &skipProcessor,
                                    generation: generation,
                                    renderState: renderState,
                                    cancellationToken: cancellationToken
                                )
                            }
                            gPos = gEnd
                        }
                    }
                }

                clusterPos = childNextPos
            }

            if filePos == Int64.max {
                break
            }
            if let end = clusterEnd {
                filePos = end
            } else if clusterPos > filePos {
                filePos = clusterPos
            }
        }

        if let err = currentStreamError() {
            if !isAborted() && !checkCancelled() {
                onError?(err.localizedDescription)
            }
            return
        }

        if reachedNormalEOF && !isAborted() && !checkCancelled() {
            renderState.markEOF(generation: generation)
        }
    }

    private func processBlock(
        payload: [UInt8],
        header: WebMOpusHeaderInfo,
        clusterTimestampMs: Double,
        decodeFromMs: Double,
        targetMs: Double,
        targetSampleRate: Double,
        decoder: CoreAudioOpusDecoder,
        remainingPreSkipFrames: inout Int,
        leftBuf: inout [Float],
        rightBuf: inout [Float],
        skipProcessor: inout SkipSilenceProcessor,
        generation: UInt64,
        renderState: PlaybackRenderState,
        cancellationToken: DecodeCancellationToken
    ) {
        let packets = WebMOpusDemuxer.parseBlockPackets(
            payload: payload,
            expectedTrack: header.audioTrackNumber,
            clusterTimestampMs: clusterTimestampMs,
            timestampScaleNs: header.timestampScaleNs
        )
        for pkt in packets {
            if cancellationToken.isCancelled || renderState.currentGeneration() != generation || checkCancelled() {
                return
            }
            // Skip packets strictly before our seek pre-roll window
            if pkt.timestampMs + Double(pkt.frameCount48k) / 48.0 < decodeFromMs {
                continue
            }

            let decodedFrames = decoder.decodePacket(
                pkt.data,
                frameCount48k: pkt.frameCount48k,
                leftOut: &leftBuf,
                rightOut: &rightBuf
            )
            guard decodedFrames > 0 else { continue }

            // Drop pre-roll packets before target seek timestamp
            if targetMs > 0.5 && pkt.timestampMs + Double(pkt.frameCount48k) / 48.0 <= targetMs {
                continue
            }

            var startOffset = 0
            if remainingPreSkipFrames > 0 {
                let drop = min(remainingPreSkipFrames, decodedFrames)
                remainingPreSkipFrames -= drop
                startOffset = drop
            }
            let rawFramesToWrite = decodedFrames - startOffset
            guard rawFramesToWrite > 0 else { continue }

            var skipResult = SkipSilenceChunkResult(emittedFrames: rawFramesToWrite, skippedFrames: 0)
            leftBuf.withUnsafeMutableBufferPointer { lPtr in
                rightBuf.withUnsafeMutableBufferPointer { rPtr in
                    guard let lBase = lPtr.baseAddress, let rBase = rPtr.baseAddress else { return }
                    skipResult = skipProcessor.processInPlace(
                        left: lBase.advanced(by: startOffset),
                        right: rBase.advanced(by: startOffset),
                        frameCount: rawFramesToWrite,
                        sampleRate: targetSampleRate,
                        enabled: renderState.isSkipSilenceEnabled
                    )
                }
            }
            let framesToWrite = skipResult.emittedFrames

            if framesToWrite > 0 {
                // Backpressure on SPSC ring buffer (capped threshold prevents deadlock if framesToWrite > ring capacity).
                let waitThreshold = min(framesToWrite, 4096)
                while renderState.ring.availableWriteFrames < waitThreshold {
                    if cancellationToken.isCancelled || renderState.currentGeneration() != generation || checkCancelled() {
                        return
                    }
                    let sleepSec = AudioTrackDecoder.idleSleepInterval(
                        isPlaying: renderState.isPlaying,
                        bufferedFrames: renderState.ring.availableReadFrames,
                        sampleRate: targetSampleRate
                    )
                    Thread.sleep(forTimeInterval: sleepSec)
                }

                var written = 0
                leftBuf.withUnsafeBufferPointer { lPtr in
                    rightBuf.withUnsafeBufferPointer { rPtr in
                        guard let lBase = lPtr.baseAddress, let rBase = rPtr.baseAddress else { return }
                        while written < framesToWrite && !cancellationToken.isCancelled && renderState.currentGeneration() == generation && !checkCancelled() {
                            let n = renderState.ring.writePlanar(
                                left: lBase.advanced(by: startOffset + written),
                                right: rBase.advanced(by: startOffset + written),
                                frameCount: framesToWrite - written
                            )
                            if n > 0 {
                                renderState.skipTimeline.recordProduced(frames: n, generation: generation)
                                written += n
                            }
                            if written < framesToWrite {
                                Thread.sleep(forTimeInterval: renderState.isPlaying ? 0.01 : 0.12)
                            }
                        }
                    }
                }
            }
            if skipResult.skippedFrames > 0 && !cancellationToken.isCancelled && renderState.currentGeneration() == generation && !checkCancelled() {
                renderState.skipTimeline.recordSkipped(frames: skipResult.skippedFrames, generation: generation)
            }
        }
    }

    // MARK: - Progressive File Reader Helpers

    private func readElementHeader(
        at position: Int64,
        shouldCancel: () -> Bool = { false }
    ) -> (id: UInt32, size: UInt64?, payloadOffset: Int64)? {
        guard position >= 0,
              let peek = readAvailableBytes(at: position, maxCount: 16, shouldCancel: shouldCancel),
              !peek.isEmpty else {
            return nil
        }
        guard let (elemId, idLen) = WebMOpusDemuxer.readElementID(from: peek, at: 0),
              let (elemSize, sizeLen) = WebMOpusDemuxer.readVINTSize(from: peek, at: idLen) else {
            return nil
        }
        let (payloadOffset, ov) = position.addingReportingOverflow(Int64(idLen + sizeLen))
        guard !ov else { return nil }
        return (elemId, elemSize, payloadOffset)
    }

    private func readExactBytes(
        at position: Int64,
        count: Int,
        shouldCancel: () -> Bool = { false }
    ) -> [UInt8]? {
        guard count > 0 else { return [] }
        guard let buf = readAvailableBytes(at: position, maxCount: count, shouldCancel: shouldCancel),
              buf.count == count else {
            return nil
        }
        return buf
    }

    private func readAvailableBytes(
        at position: Int64,
        maxCount: Int,
        shouldCancel: () -> Bool = { false }
    ) -> [UInt8]? {
        guard position >= 0, maxCount > 0 else { return nil }
        let (wantedEnd, ov) = position.addingReportingOverflow(Int64(maxCount))
        guard !ov else { return nil }

        condition.lock()
        var lastProgress = receivedBytes
        var stallDeadline = Date().addingTimeInterval(15.0)
        while !isCancelled && !shouldCancel() && streamError == nil && !isFinished && receivedBytes < wantedEnd {
            if isDownloadSuspended {
                stallDeadline = Date().addingTimeInterval(15.0)
            } else if receivedBytes > lastProgress {
                lastProgress = receivedBytes
                stallDeadline = Date().addingTimeInterval(15.0)
            } else if Date() >= stallDeadline {
                streamError = RemoteLosslessStreamError.timeout
                break
            }
            condition.wait(until: Date().addingTimeInterval(0.04))
        }
        if isCancelled || shouldCancel() {
            condition.unlock()
            return nil
        }
        let available = max(Int64(0), receivedBytes - position)
        let toRead = Int(min(Int64(maxCount), available))
        let fd = readFd
        condition.unlock()

        guard toRead > 0, fd >= 0 else { return nil }
        var out = [UInt8](repeating: 0, count: toRead)
        let n = out.withUnsafeMutableBytes { buf -> Int in
            guard let base = buf.baseAddress else { return -1 }
            return Self.preadRetry(fd: fd, buffer: base, count: toRead, offset: off_t(position))
        }
        guard n > 0 else { return nil }
        if n < toRead {
            out.removeSubrange(n..<toRead)
        }
        return out
    }

    // MARK: - Buffering & Header Verification

    private func waitForInitialBuffer(minBytes: Int64, timeoutSeconds: Double) throws {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        condition.lock()
        defer { condition.unlock() }

        while !isCancelled && streamError == nil && !isFinished && receivedBytes < minBytes {
            if Date() >= deadline {
                if receivedBytes >= 8192 {
                    break
                }
                throw RemoteLosslessStreamError.timeout
            }
            condition.wait(until: min(deadline, Date().addingTimeInterval(0.05)))
        }
        if isCancelled { throw RemoteLosslessStreamError.cancelled }
        if let err = streamError { throw err }
        if receivedBytes < 64 {
            throw RemoteLosslessStreamError.nonAudioPayload("empty WebM Opus stream")
        }
    }

    private func probeWebMHeader() throws -> PreparedLosslessStreamInfo {
        condition.lock()
        let fd = readFd
        let available = Int(min(131_072, receivedBytes))
        condition.unlock()

        guard fd >= 0, available >= 32 else {
            throw RemoteLosslessStreamError.nonAudioPayload("short WebM header")
        }
        var headerBytes = [UInt8](repeating: 0, count: available)
        let n = headerBytes.withUnsafeMutableBytes { buf -> Int in
            guard let base = buf.baseAddress else { return -1 }
            return Self.preadRetry(fd: fd, buffer: base, count: available, offset: 0)
        }
        guard n >= 32,
              let info = WebMOpusDemuxer.parseHeader(from: Data(headerBytes.prefix(n))) else {
            throw RemoteLosslessStreamError.nonAudioPayload("not a valid WebM Opus container")
        }

        // Verify CoreAudio can instantiate the Opus AudioConverter right now before reporting ready.
        _ = try CoreAudioOpusDecoder(
            inputChannels: info.channelCount,
            outputSampleRate: Double(info.sampleRateHz),
            outputGainLinear: info.outputGainLinear
        )

        condition.lock()
        self.parsedHeader = info
        self.headerVerified = true
        let promoteNow = (
            self.isFinished
            && self.streamError == nil
            && !self.isCancelled
            && !self.didMoveToFinalCache
            && self.receivedBytes > 0
            && (self.expectedTotalBytes <= 0 || self.receivedBytes == self.expectedTotalBytes)
        )
        if promoteNow {
            self.didMoveToFinalCache = true
        }
        condition.unlock()
        if promoteNow {
            promotePartFileToCache()
        }

        Self.logger.notice("CoreAudio verified WebM Opus: \(info.sampleRateHz, privacy: .public) Hz (\(info.channelCount, privacy: .public)ch, preSkip=\(info.preSkipSamples48k, privacy: .public))")

        return PreparedLosslessStreamInfo(
            codecName: "OPUS",
            sampleRateHz: info.sampleRateHz,
            bitDepth: 0,
            channelCount: info.channelCount,
            durationSeconds: info.durationSeconds,
            isLossless: false,
            isDolbyAtmos: false,
            totalFileFrames: nil
        )
    }

    // MARK: - URLSessionDataDelegate

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let fromURL = task.currentRequest?.url ?? task.originalRequest?.url,
              let toURL = request.url,
              let fromScheme = fromURL.scheme?.lowercased(),
              let toScheme = toURL.scheme?.lowercased(),
              let fromHost = fromURL.host?.lowercased(),
              let toHost = toURL.host?.lowercased() else {
            var sanitized = request
            sanitized.setValue(nil, forHTTPHeaderField: "X-Emby-Token")
            sanitized.setValue(nil, forHTTPHeaderField: "Authorization")
            completionHandler(sanitized)
            return
        }
        let fromPort = fromURL.port ?? (fromScheme == "https" ? 443 : 80)
        let toPort = toURL.port ?? (toScheme == "https" ? 443 : 80)
        if fromScheme != toScheme || fromHost != toHost || fromPort != toPort {
            var sanitized = request
            sanitized.setValue(nil, forHTTPHeaderField: "X-Emby-Token")
            sanitized.setValue(nil, forHTTPHeaderField: "Authorization")
            completionHandler(sanitized)
            return
        }
        completionHandler(request)
    }

    public func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        if let http = response as? HTTPURLResponse {
            condition.lock()
            httpStatusCode = http.statusCode
            if http.expectedContentLength > 0 {
                expectedTotalBytes = http.expectedContentLength
            }
            if !(200...299).contains(http.statusCode) {
                streamError = RemoteLosslessStreamError.httpStatus(http.statusCode)
                isFinished = true
                condition.broadcast()
                condition.unlock()
                completionHandler(.cancel)
                return
            }
            if expectedTotalBytes > maxDownloadBytes {
                streamError = RemoteLosslessStreamError.fileIOFailed("Opus stream exceeds maximum download limit.")
                isFinished = true
                condition.broadcast()
                condition.unlock()
                completionHandler(.cancel)
                return
            }
            condition.broadcast()
            condition.unlock()
        }
        completionHandler(.allow)
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !data.isEmpty else { return }
        condition.lock()
        if isCancelled || writeFd < 0 {
            condition.unlock()
            return
        }
        if receivedBytes + Int64(data.count) > maxDownloadBytes {
            streamError = RemoteLosslessStreamError.fileIOFailed("Opus stream exceeded maximum download limit.")
            isFinished = true
            close(writeFd)
            writeFd = -1
            condition.broadcast()
            condition.unlock()
            dataTask.cancel()
            return
        }
        let fd = writeFd
        condition.unlock()

        var totalWritten = 0
        data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            while totalWritten < data.count {
                let n = Darwin.write(fd, base.advanced(by: totalWritten), data.count - totalWritten)
                if n < 0 {
                    if errno == EINTR { continue }
                    break
                }
                if n == 0 { break }
                totalWritten += n
            }
        }

        var taskToCancel: URLSessionDataTask?
        condition.lock()
        if totalWritten == data.count {
            receivedBytes += Int64(totalWritten)
        } else if !isCancelled {
            streamError = RemoteLosslessStreamError.fileIOFailed("Short write to Opus cache.")
            isFinished = true
            if writeFd >= 0 {
                close(writeFd)
                writeFd = -1
            }
            taskToCancel = dataTask
        }
        condition.broadcast()
        condition.unlock()
        taskToCancel?.cancel()
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        condition.lock()
        if writeFd >= 0 {
            close(writeFd)
            writeFd = -1
        }
        if let error, !isCancelled {
            if streamError == nil {
                streamError = error
            }
        }
        if streamError == nil && !isCancelled && expectedTotalBytes > 0 && receivedBytes != expectedTotalBytes {
            streamError = RemoteLosslessStreamError.fileIOFailed("Truncated WebM Opus download (\(receivedBytes)/\(expectedTotalBytes) bytes).")
        }
        let isCompleteValid = (
            streamError == nil
            && !isCancelled
            && receivedBytes > 0
            && (expectedTotalBytes <= 0 || receivedBytes == expectedTotalBytes)
        )
        isFinished = true
        let shouldPromote = isCompleteValid && headerVerified && !didMoveToFinalCache
        let shouldDeletePart = (!isCompleteValid || isCancelled) && !didMoveToFinalCache
        if shouldPromote {
            didMoveToFinalCache = true
        }
        self.dataTask = nil
        self.session = nil
        self.isDownloadSuspended = false
        condition.broadcast()
        condition.unlock()

        if shouldPromote {
            promotePartFileToCache()
        } else if shouldDeletePart {
            try? FileManager.default.removeItem(at: partFileURL)
        }
        session.finishTasksAndInvalidate()
    }

    private func promotePartFileToCache() {
        try? FileManager.default.removeItem(at: finalCacheURL)
        try? FileManager.default.moveItem(at: partFileURL, to: finalCacheURL)
        Self.evictCacheIfNeeded(in: cacheDirectory)
    }

    private func checkCancelled() -> Bool {
        condition.lock()
        let c = isCancelled
        condition.unlock()
        return c
    }

    private func currentStreamError() -> Error? {
        condition.lock()
        let err = streamError
        condition.unlock()
        return err
    }

    private static func preadRetry(fd: Int32, buffer: UnsafeMutableRawPointer, count: Int, offset: off_t) -> Int {
        while true {
            let n = pread(fd, buffer, count, offset)
            if n < 0 && errno == EINTR { continue }
            return n
        }
    }

    private func closeFileDescriptors() {
        condition.lock()
        if writeFd >= 0 {
            close(writeFd)
            writeFd = -1
        }
        if readFd >= 0 {
            close(readFd)
            readFd = -1
        }
        condition.unlock()
    }

    private static func extractContentLength(from url: URL) -> Int64? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?
            .first(where: { $0.name == "clen" })?
            .value
            .flatMap(Int64.init)
    }

    private static func evictCacheIfNeeded(in directory: URL) {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        var entries: [(url: URL, size: Int64, date: Date)] = []
        var totalSize: Int64 = 0
        let staleCutoff = Date().addingTimeInterval(-stalePartFileAgeSeconds)
        for u in urls {
            let vals = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let date = vals?.contentModificationDate ?? .distantPast
            if u.pathExtension.lowercased().hasSuffix("part") {
                if date < staleCutoff {
                    try? fm.removeItem(at: u)
                }
                continue
            }
            let size = Int64(vals?.fileSize ?? 0)
            entries.append((u, size, date))
            totalSize += size
        }

        guard totalSize > maxCacheBytes else { return }
        let sorted = entries.sorted { $0.date < $1.date }
        for item in sorted {
            try? fm.removeItem(at: item.url)
            totalSize -= item.size
            if totalSize <= (maxCacheBytes * 3) / 4 {
                break
            }
        }
    }
}
