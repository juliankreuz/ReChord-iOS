// CoreAudio kAudioFormatOpus packet decoder (AudioConverter wrapper).
import AudioToolbox
import AVFAudio
import CryptoKit
import Darwin
import Foundation
import OSLog
import ReChordCore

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
