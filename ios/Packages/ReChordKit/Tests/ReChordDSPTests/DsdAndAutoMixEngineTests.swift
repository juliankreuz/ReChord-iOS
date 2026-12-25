import Foundation
import Testing
@testable import ReChordCore
@testable import ReChordDSP

@Suite("Phase 4 DSD/DoP Decimator & AutoMix Signalsmith Engine")
struct Phase4DSPTests {

    @Test("DsdFormat parses 92-byte DSF header and calculates decimation & DoP carrier rate")
    func dsfHeaderParsing() throws {
        var header = Data(repeating: 0, count: 92)
        header.replaceSubrange(0..<4, with: Data("DSD ".utf8))
        header.replaceSubrange(28..<32, with: Data("fmt ".utf8))
        // formatVersion = 1, formatID = 0
        header[40] = 1
        // channels = 2 (offset 52)
        header[52] = 2
        // bitRate = 2_822_400 (0x002B1100 LE) at offset 56
        let rate: UInt32 = 2_822_400
        for i in 0..<4 { header[56 + i] = UInt8((rate >> (i * 8)) & 0xFF) }
        // bitsPerSample = 1 (LSB first) at offset 60
        header[60] = 1
        // sampleCount = 28224 (10 ms) at offset 64
        let samples: UInt64 = 28_224
        for i in 0..<8 { header[64 + i] = UInt8((samples >> (i * 8)) & 0xFF) }
        // blockBytes = 4096 at offset 72
        let block: UInt32 = 4096
        for i in 0..<4 { header[72 + i] = UInt8((block >> (i * 8)) & 0xFF) }
        // data chunk
        header.replaceSubrange(80..<84, with: Data("data".utf8))
        let dataChunkSize: UInt64 = 12 + 8192
        for i in 0..<8 { header[84 + i] = UInt8((dataChunkSize >> (i * 8)) & 0xFF) }

        let format = try DsdFormat.parseDSFHeader(header)
        #expect(format.container == .dsf)
        #expect(format.channels == 2)
        #expect(format.decimation == 16)
        #expect(format.filterTaps == 512)
        #expect(format.dsdMultipleName == "DSD64")
        #expect(format.dopCarrierSampleRateHz == 176_400)
        #expect(format.leastSignificantBitFirst)
    }

    @Test("Native C++17 DsdPcmDecimator decimates DSD64 silence (0x69) to near-zero 176.4 kHz PCM")
    func dsd64NativeDecimation() throws {
        let totalSamples: Int64 = 16_384 // 2048 bytes per channel -> 1024 PCM frames
        let format = try DsdFormat(
            container: .dff,
            bitRate: 2_822_400,
            channels: 2,
            sampleCount: totalSamples,
            dataOffset: 0,
            dataBytes: 4096
        )
        let decimator = try DsdPcmDecimator(format: format)
        // 0x69 (01101001) is the canonical DSD digital-silence alternating bit pattern
        let silenceBlock = [UInt8](repeating: 0x69, count: 4096)
        var pcm = [Float](repeating: 0, count: 4096)
        let frames = try decimator.decode(interleavedMsbBytes: silenceBlock, into: &pcm)
        let flushed = try decimator.decode(interleavedMsbBytes: nil, into: &pcm)
        #expect(frames + flushed == Int(format.pcmFrames))
        for sample in pcm.prefix(frames * 2) {
            #expect(abs(sample) < 0.05)
        }
    }

    @Test("DoPFramer encodes alternating 0x05 / 0xFA markers and reverses LSB-first bits")
    func dopFramingAndBitReversal() {
        #expect(DoPFramer.reverseBits(0b10110000) == 0b00001101)
        var framer = DoPFramer()
        let pcm = framer.encodeStereo(
            leftBytes: [0x12, 0x34, 0x56, 0x78],
            rightBytes: [0xAB, 0xCD, 0xEF, 0x01]
        )
        #expect(pcm.count == 4)
        #expect(UInt32(bitPattern: pcm[0]) == 0x051234)
        #expect(UInt32(bitPattern: pcm[1]) == 0x05ABCD)
        #expect(UInt32(bitPattern: pcm[2]) == 0xFA5678)
        #expect(UInt32(bitPattern: pcm[3]) == 0xFAEF01)
    }

    @Test("AutoMixPlanner beat-matches compatible BPMs (including half/double time) and verifies equal-power crossfade")
    func autoMixPlanningAndLoopMixBridge() throws {
        let out = TrackAnalysisResult(
            duration: 200, bpm: 120.0, beatInterval: 0.5, firstBeat: 0, beatConfidence: 0.9,
            key: "8A", keyConfidence: 0.9, audibleStartTime: 0, mixInTime: 8, mixOutTime: 185,
            introEndTime: 16, outroStartTime: 180, contentEndTime: 199, loudnessLufs: -14,
            peakDbfs: -1, dynamicRangeDb: 8, vocalProbability: 0.2, beats: [], downbeats: [], phraseBoundaries: []
        )
        let inc = TrackAnalysisResult(
            duration: 210, bpm: 61.5, beatInterval: 0.975, firstBeat: 0, beatConfidence: 0.85,
            key: "8A", keyConfidence: 0.8, audibleStartTime: 0, mixInTime: 12, mixOutTime: 195,
            introEndTime: 16, outroStartTime: 190, contentEndTime: 209, loudnessLufs: -14,
            peakDbfs: -1, dynamicRangeDb: 8, vocalProbability: 0.2, beats: [], downbeats: [], phraseBoundaries: []
        )
        let plan = AutoMixPlanner.planTransition(outgoing: out, incoming: inc, outgoingDurationSeconds: 200)
        #expect(plan.isBeatMatched)
        #expect(abs(plan.incomingBpm - 123.0) < 0.01)
        #expect(plan.tempoMatchRatio > 0.94 && plan.tempoMatchRatio < 1.06)

        let mid = AutoMixPlan.equalPowerGains(progress: 0.5)
        #expect(abs((mid.outgoing * mid.outgoing + mid.incoming * mid.incoming) - 1.0) < 0.001)

        // Verify C++17 Signalsmith LoopMix handle creates, prepares, renders, and destroys cleanly under ASan
        let bridge = try #require(LoopMixRendererBridge(sampleRate: 48_000))
        bridge.prepare()
        var outBuf = [Float](repeating: 0, count: 512 * 2)
        bridge.render(frame: bridge.firstFrame, into: &outBuf, frameCount: 512)
    }
}
