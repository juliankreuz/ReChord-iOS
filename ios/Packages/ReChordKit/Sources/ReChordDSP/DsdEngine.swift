// ReChordDSP — Native DSD64-DSD1024 header parser, Blackman-sinc FIR decimator, and DoP v1.1 framer.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import ReChordLoopMixC

public enum DsdContainer: String, Sendable, Equatable, Codable {
    case dsf
    case dff
}

public enum DsdError: Error, Sendable, Equatable {
    case invalidHeader(String)
    case unsupportedBitRate(Int)
    case unsupportedChannelCount(Int)
    case decoderInitFailed
    case invalidBlock
}

/// Describes one DSD stream (.dsf or .dff) and its 176.4 kHz PCM decimation geometry.
public struct DsdFormat: Sendable, Equatable {
    public static let pcmOutputRateHz = 176_400
    public static let supportedBitRates: [Int] = [
        2_822_400,  // DSD64
        5_644_800,  // DSD128
        11_289_600, // DSD256
        22_579_200, // DSD512
        45_158_400, // DSD1024
    ]

    public let container: DsdContainer
    public let bitRate: Int
    public let channels: Int
    public let sampleCount: Int64
    public let dataOffset: Int64
    public let dataBytes: Int64
    public let leastSignificantBitFirst: Bool
    public let blockBytes: Int

    public init(
        container: DsdContainer,
        bitRate: Int,
        channels: Int,
        sampleCount: Int64,
        dataOffset: Int64,
        dataBytes: Int64,
        leastSignificantBitFirst: Bool = false,
        blockBytes: Int = 4096
    ) throws {
        guard Self.supportedBitRates.contains(bitRate) else {
            throw DsdError.unsupportedBitRate(bitRate)
        }
        guard (1...2).contains(channels) else {
            throw DsdError.unsupportedChannelCount(channels)
        }
        guard sampleCount > 0,
              sampleCount <= Int64.max / 16,
              dataOffset >= 0,
              dataBytes > 0,
              blockBytes > 0 else {
            throw DsdError.invalidHeader("Invalid DSD sample/data/block range.")
        }
        self.container = container
        self.bitRate = bitRate
        self.channels = channels
        self.sampleCount = sampleCount
        self.dataOffset = dataOffset
        self.dataBytes = dataBytes
        self.leastSignificantBitFirst = leastSignificantBitFirst
        self.blockBytes = blockBytes
    }

    public var decimation: Int { bitRate / Self.pcmOutputRateHz }
    public var pcmFrames: Int64 { (sampleCount + Int64(decimation) - 1) / Int64(decimation) }
    public var durationSeconds: Double { Double(sampleCount) / Double(bitRate) }
    public var bytesPerChannel: Int64 { (sampleCount + 7) / 8 }
    public var filterTaps: Int { 512 * (bitRate / 2_822_400) }
    public var dsdMultipleName: String { "DSD\(bitRate / 44_100)" }

    /// Required PCM carrier rate for DoP v1.1 (16 DSD bits per PCM frame per channel).
    public var dopCarrierSampleRateHz: Int { bitRate / 16 }

    /// Parses a standard DSF file header (DSD chunk + fmt chunk + data chunk header = 92 bytes).
    public static func parseDSFHeader(_ header: Data) throws -> DsdFormat {
        guard header.count >= 92 else {
            throw DsdError.invalidHeader("DSF header shorter than 92 bytes.")
        }
        let base = header.startIndex
        let dsdMagic = String(data: header[base..<(base + 4)], encoding: .ascii)
        let fmtMagic = String(data: header[(base + 28)..<(base + 32)], encoding: .ascii)
        let dataMagic = String(data: header[(base + 80)..<(base + 84)], encoding: .ascii)
        guard dsdMagic == "DSD ", fmtMagic == "fmt ", dataMagic == "data" else {
            throw DsdError.invalidHeader("Missing DSF chunk markers.")
        }

        let dsdChunkSize = readUInt64LE(header, at: 4)
        let fmtChunkSize = readUInt64LE(header, at: 32)
        if dsdChunkSize != 0 && dsdChunkSize < 28 {
            throw DsdError.invalidHeader("Invalid DSF DSD chunk size.")
        }
        if fmtChunkSize != 0 && fmtChunkSize < 52 {
            throw DsdError.invalidHeader("Invalid DSF fmt chunk size.")
        }

        let formatVersion = readUInt32LE(header, at: 40)
        let formatID = readUInt32LE(header, at: 44)
        let channels = Int(readUInt32LE(header, at: 52))
        let bitRate = Int(readUInt32LE(header, at: 56))
        let bitsPerSample = Int(readUInt32LE(header, at: 60))
        guard let sampleCount = Int64(exactly: readUInt64LE(header, at: 64)) else {
            throw DsdError.invalidHeader("DSF sampleCount exceeds Int64 range.")
        }
        let blockBytes = Int(readUInt32LE(header, at: 72))
        guard let dataChunkSize = Int64(exactly: readUInt64LE(header, at: 84)),
              dataChunkSize >= 12 else {
            throw DsdError.invalidHeader("Invalid DSF data chunk size.")
        }

        guard formatVersion == 1, formatID == 0 else {
            throw DsdError.invalidHeader("Unsupported DSF format version/ID.")
        }
        guard bitsPerSample == 1 || bitsPerSample == 8 else {
            throw DsdError.invalidHeader("Invalid DSF bit order.")
        }
        let payloadBytes = dataChunkSize - 12
        return try DsdFormat(
            container: .dsf,
            bitRate: bitRate,
            channels: channels,
            sampleCount: sampleCount,
            dataOffset: 92,
            dataBytes: payloadBytes,
            leastSignificantBitFirst: bitsPerSample == 1,
            blockBytes: blockBytes
        )
    }

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        let base = data.startIndex + offset
        var value: UInt32 = 0
        for i in 0..<4 {
            value |= UInt32(data[base + i]) << (i * 8)
        }
        return value
    }

    private static func readUInt64LE(_ data: Data, at offset: Int) -> UInt64 {
        let base = data.startIndex + offset
        var value: UInt64 = 0
        for i in 0..<8 {
            value |= UInt64(data[base + i]) << (i * 8)
        }
        return value
    }
}

/// Blackman-windowed 48 kHz sinc low-pass filter removing ultrasonic DSD noise shaping before 176.4 kHz decimation.
public enum DsdFilter {
    public static let cutoffHz: Double = 48_000.0

    public static func coefficients(for format: DsdFormat) -> [Double] {
        let taps = format.filterTaps
        let bitRate = Double(format.bitRate)
        let cutoff = cutoffHz / bitRate
        let half = Double(taps - 1) / 2.0
        var kernel = [Double](repeating: 0, count: taps)
        var sum = 0.0
        for i in 0..<taps {
            let x = Double(i) - half
            let window = 0.42 - 0.5 * cos(2.0 * .pi * Double(i) / Double(taps - 1))
                + 0.08 * cos(4.0 * .pi * Double(i) / Double(taps - 1))
            let sinc = abs(x) < 1e-12 ? (2.0 * cutoff) : (sin(2.0 * .pi * cutoff * x) / (.pi * x))
            let val = sinc * window
            kernel[i] = val
            sum += val
        }
        if sum != 0 {
            for i in 0..<taps { kernel[i] /= sum }
        }
        return kernel
    }
}

/// Swift 6 RAII wrapper around the native C++17 `ReChordDsdDecimator`.
/// Single-threaded decode ownership (call from one decoder queue at a time).
public final class DsdPcmDecimator: @unchecked Sendable {
    public let format: DsdFormat
    private var handle: OpaquePointer?

    public init(format: DsdFormat) throws {
        self.format = format
        let taps = DsdFilter.coefficients(for: format)
        let created: OpaquePointer? = taps.withUnsafeBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return nil }
            return rechord_dsd_create(
                Int32(format.channels),
                Int32(format.decimation),
                format.sampleCount,
                base,
                Int32(taps.count)
            )
        }
        guard let created else {
            throw DsdError.decoderInitFailed
        }
        self.handle = created
    }

    deinit {
        if let handle {
            rechord_dsd_destroy(handle)
        }
    }

    public func reset(bytePosition: Int64 = 0, outputFrame: Int64 = 0) {
        guard let handle, bytePosition >= 0, outputFrame >= 0 else { return }
        withExtendedLifetime(self) {
            rechord_dsd_reset(handle, bytePosition, outputFrame)
        }
    }

    /// Decodes interleaved MSB-first DSD bytes into interleaved float32 PCM frames (176.4 kHz).
    /// Passing an empty array `[]` is a no-op returning `0`; pass `nil` at EOF to flush the remaining FIR tail.
    public func decode(interleavedMsbBytes bytes: [UInt8]?, into output: inout [Float]) throws -> Int {
        guard let handle else { throw DsdError.decoderInitFailed }
        guard let maxOutputFloats = Int32(exactly: output.count), maxOutputFloats > 0 else {
            throw DsdError.invalidBlock
        }
        let produced: Int32
        if let bytes {
            if bytes.isEmpty {
                return 0
            }
            guard let byteCount = Int32(exactly: bytes.count) else {
                throw DsdError.invalidBlock
            }
            produced = withExtendedLifetime(self) {
                bytes.withUnsafeBufferPointer { inPtr in
                    guard let inBase = inPtr.baseAddress else { return -1 }
                    return output.withUnsafeMutableBufferPointer { outPtr in
                        guard let outBase = outPtr.baseAddress else { return -1 }
                        return rechord_dsd_decode(
                            handle,
                            inBase,
                            byteCount,
                            outBase,
                            maxOutputFloats
                        )
                    }
                }
            }
        } else {
            produced = withExtendedLifetime(self) {
                output.withUnsafeMutableBufferPointer { outPtr in
                    guard let outBase = outPtr.baseAddress else { return -1 }
                    return rechord_dsd_decode(handle, nil, 0, outBase, maxOutputFloats)
                }
            }
        }
        guard produced >= 0 else {
            throw DsdError.invalidBlock
        }
        return Int(produced)
    }
}

/// DoP v1.1 (DSD over PCM) encoder for bit-perfect CoreAudio USB-C / Lightning DAC playback.
/// Packs two consecutive MSB-first DSD bytes per channel into a 24-bit integer container
/// prefixed with alternating 0x05 / 0xFA marker bytes in the most-significant byte.
public struct DoPFramer: Sendable {
    private var markerToggle = false
    private var pendingLeft: UInt8?
    private var pendingRight: UInt8?

    public init() {}

    public mutating func reset() {
        markerToggle = false
        pendingLeft = nil
        pendingRight = nil
    }

    /// Encodes planar left & right MSB-first DSD byte streams (carrying trailing odd bytes across chunks)
    /// into interleaved 32-bit signed integers carrying 24-bit DoP words in bits `[31:8]` when `leftJustifiedIn32Bit == true`,
    /// or bits `[23:0]` (optionally sign-extended when `signExtend24Bit == true`) otherwise.
    public mutating func encodeStereo(
        leftBytes: [UInt8],
        rightBytes: [UInt8],
        leftJustifiedIn32Bit: Bool = false,
        signExtend24Bit: Bool = false
    ) -> [Int32] {
        let effectiveLeft: [UInt8]
        if let carryL = pendingLeft {
            effectiveLeft = [carryL] + leftBytes
            pendingLeft = nil
        } else {
            effectiveLeft = leftBytes
        }
        let effectiveRight: [UInt8]
        if let carryR = pendingRight {
            effectiveRight = [carryR] + rightBytes
            pendingRight = nil
        } else {
            effectiveRight = rightBytes
        }

        let commonCount = min(effectiveLeft.count, effectiveRight.count)
        let pairCount = commonCount / 2
        if commonCount % 2 == 1 {
            pendingLeft = effectiveLeft[pairCount * 2]
            pendingRight = effectiveRight[pairCount * 2]
        }

        var pcm = [Int32](repeating: 0, count: pairCount * 2)

        for i in 0..<pairCount {
            let marker: UInt32 = markerToggle ? 0xFA : 0x05
            markerToggle.toggle()

            let l0 = UInt32(effectiveLeft[i * 2])
            let l1 = UInt32(effectiveLeft[i * 2 + 1])
            let r0 = UInt32(effectiveRight[i * 2])
            let r1 = UInt32(effectiveRight[i * 2 + 1])

            let lWord24 = (marker << 16) | (l0 << 8) | l1
            let rWord24 = (marker << 16) | (r0 << 8) | r1

            if leftJustifiedIn32Bit {
                pcm[i * 2] = Int32(bitPattern: lWord24 << 8)
                pcm[i * 2 + 1] = Int32(bitPattern: rWord24 << 8)
            } else if signExtend24Bit {
                pcm[i * 2] = Int32(bitPattern: lWord24 << 8) >> 8
                pcm[i * 2 + 1] = Int32(bitPattern: rWord24 << 8) >> 8
            } else {
                // Low-aligned 24-bit DoP word in bits [23:0].
                pcm[i * 2] = Int32(bitPattern: lWord24)
                pcm[i * 2 + 1] = Int32(bitPattern: rWord24)
            }
        }
        return pcm
    }

    /// Reverses bit order of a byte (used when converting LSB-first DSF bytes to MSB-first DoP/FIR order).
    public static func reverseBits(_ byte: UInt8) -> UInt8 {
        var b = byte
        b = ((b & 0xF0) >> 4) | ((b & 0x0F) << 4)
        b = ((b & 0xCC) >> 2) | ((b & 0x33) << 2)
        b = ((b & 0xAA) >> 1) | ((b & 0x55) << 1)
        return b
    }
}
