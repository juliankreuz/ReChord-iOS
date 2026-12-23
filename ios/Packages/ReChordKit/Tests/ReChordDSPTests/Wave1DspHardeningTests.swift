// ReChordDSPTests — Wave 1 regression tests for real-time audio safety, lock-free DSP,
// DSD/DoP framing, SpectrumAnalyzer bounds, and generation-tagged transport atomics.

import Foundation
import Testing
@testable import ReChordCore
@testable import ReChordDSP

@Suite("Wave 1 DSP & Real-Time Audio Safety")
struct Wave1DspHardeningTests {

    @Test("AudioRingBuffer consumer-owned reset flushes queued frames safely across wrap-around")
    func ringBufferConsumerFlushAndWrapAround() {
        let ring = AudioRingBuffer(minFrameCapacity: 256)
        let leftIn = [Float](repeating: 0.25, count: 192)
        let rightIn = [Float](repeating: -0.25, count: 192)
        var leftOut = [Float](repeating: 0, count: 256)
        var rightOut = [Float](repeating: 0, count: 256)

        // Write 192 frames, then read 128 frames to advance read/write indices.
        let w1 = leftIn.withUnsafeBufferPointer { l in
            rightIn.withUnsafeBufferPointer { r in
                ring.writePlanar(left: l.baseAddress!, right: r.baseAddress!, frameCount: 192)
            }
        }
        #expect(w1 == 192)

        let r1 = leftOut.withUnsafeMutableBufferPointer { l in
            rightOut.withUnsafeMutableBufferPointer { r in
                ring.readPlanar(left: l.baseAddress!, right: r.baseAddress!, frameCount: 128)
            }
        }
        #expect(r1 == 128)
        #expect(ring.availableReadFrames == 64)

        // Request flush from control thread, then apply on consumer thread.
        ring.reset()
        ring.applyPendingFlush()
        #expect(ring.availableReadFrames == 0)

        // Write fresh marker frames after flush (wraps around capacity 256).
        let freshL = (0..<160).map { Float($0) * 0.001 }
        let freshR = (0..<160).map { Float($0) * -0.001 }
        let w2 = freshL.withUnsafeBufferPointer { l in
            freshR.withUnsafeBufferPointer { r in
                ring.writePlanar(left: l.baseAddress!, right: r.baseAddress!, frameCount: 160)
            }
        }
        #expect(w2 == 160)

        let r2 = leftOut.withUnsafeMutableBufferPointer { l in
            rightOut.withUnsafeMutableBufferPointer { r in
                ring.readPlanar(left: l.baseAddress!, right: r.baseAddress!, frameCount: 160)
            }
        }
        #expect(r2 == 160)
        #expect(abs(leftOut[0] - freshL[0]) < 1e-6)
        #expect(abs(leftOut[159] - freshL[159]) < 1e-6)
        #expect(abs(rightOut[159] - freshR[159]) < 1e-6)

        // Negative frame counts must safely return 0.
        let negW = leftIn.withUnsafeBufferPointer { l in
            rightIn.withUnsafeBufferPointer { r in
                ring.writePlanar(left: l.baseAddress!, right: r.baseAddress!, frameCount: -8)
            }
        }
        let negR = leftOut.withUnsafeMutableBufferPointer { l in
            rightOut.withUnsafeMutableBufferPointer { r in
                ring.readPlanar(left: l.baseAddress!, right: r.baseAddress!, frameCount: -8)
            }
        }
        #expect(negW == 0)
        #expect(negR == 0)
    }

    @Test("RealtimeEqualizer recomputes coefficients on sample-rate change and sanitizes NaN/Inf")
    func eqSampleRateRecomputeAndNaNResilience() {
        let eq = RealtimeEqualizer(sampleRate: 48_000)
        // Boost low shelf (slot 0 = 32 Hz) +6 dB
        var bands = Array(repeating: Float(0), count: EqLayout.manualCount)
        bands[0] = 6.0
        let curve = EqCurve.manual(bandsDb: bands, manualPreampDb: 0, autoPreamp: false)
        eq.apply(enabled: true, curve: curve, replayGainDb: 0)

        // Switch sample rate to 96 kHz — coefficients must be recomputed cleanly.
        eq.setSampleRate(96_000)
        eq.setSampleRate(.nan)
        eq.setSampleRate(-48_000)

        // Feed NaN and Inf followed by valid sine wave: output must stay finite and recover.
        var left = [Float](repeating: 0, count: 256)
        var right = [Float](repeating: 0, count: 256)
        left[0] = .nan
        right[0] = .infinity
        left[1] = -.infinity
        right[1] = .nan
        for i in 2..<256 {
            let s = sin(2.0 * Float.pi * 60.0 * Float(i) / 96_000.0) * 0.25
            left[i] = s
            right[i] = s
        }
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                eq.processPlanar(left: l.baseAddress!, right: r.baseAddress!, frameCount: 256)
                eq.processPlanar(left: l.baseAddress!, right: r.baseAddress!, frameCount: -4)
            }
        }
        for i in 0..<256 {
            #expect(left[i].isFinite)
            #expect(right[i].isFinite)
            #expect(abs(left[i]) <= 1.05)
            #expect(abs(right[i]) <= 1.05)
        }
    }

    @Test("HeardBassAnalyzer produces bounded finite loudness and recovers from NaN/Inf input")
    func heardBassNaNResilience() {
        let bass = HeardBassAnalyzer()
        var samples = [Float](repeating: 0, count: 1024)
        samples[0] = .nan
        samples[1] = .infinity
        for i in 2..<1024 {
            samples[i] = sin(2.0 * Float.pi * 60.0 * Float(i) / 48_000.0) * 0.5
        }
        samples.withUnsafeBufferPointer { ptr in
            bass.observePlanar(left: ptr.baseAddress!, right: ptr.baseAddress!, frameCount: 1024, sampleRate: 48_000, firstFrameTimeUs: 1_000_000)
            bass.observePlanar(left: ptr.baseAddress!, right: nil, frameCount: -10, sampleRate: 48_000, firstFrameTimeUs: 1_000_000)
        }
        let reading = bass.readBass(atTimeUs: 1_010_000)
        #expect(reading.isFinite)
        #expect(reading >= 0.0 && reading <= 1.0)
    }

    @Test("SpectrumAnalyzer rounds non-power-of-two fftSize safely and guards negative frameCount")
    func spectrumAnalyzerPowerOfTwoBounds() {
        let analyzer = SpectrumAnalyzer(fftSize: 800, bandCount: 32)
        #expect(analyzer.fftSize == 1024)

        let tiny = SpectrumAnalyzer(fftSize: 17, bandCount: 4)
        #expect(tiny.fftSize == 256)
        #expect(tiny.bandCount == 8)

        let huge = SpectrumAnalyzer(fftSize: 1_000_000, bandCount: 512)
        #expect(huge.fftSize == 16_384)
        #expect(huge.bandCount == 128)

        let buf = [Float](repeating: 0.1, count: 1024)
        buf.withUnsafeBufferPointer { ptr in
            analyzer.pushPlanar(left: ptr.baseAddress!, right: ptr.baseAddress!, frameCount: -16)
            analyzer.pushPlanar(left: ptr.baseAddress!, right: ptr.baseAddress!, frameCount: 1024)
        }
        let bands = analyzer.computeBands()
        #expect(bands.count == 32)
        #expect(bands.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1 })
        let bass = analyzer.computeBassEnergy()
        #expect(bass.isFinite && bass >= 0 && bass <= 1)
    }

    @Test("AtomicTransportCounters ignores stale-generation EOF and advances only matching generation")
    func transportGenerationIsolation() {
        let counters = AtomicTransportCounters(sampleRate: 48_000)
        let gen1 = counters.configure(sampleRate: 48_000, startFrame: 0, totalFrames: 48_000)
        counters.setPlaying(true)
        counters.advanceRendered(frames: 4_800, generation: gen1)
        let snap1 = counters.snapshot()
        #expect(abs(snap1.seconds - 0.1) < 1e-4)
        #expect(!snap1.reachedEnd)

        // Reconfigure to generation 2 (simulating a seek or track skip).
        let gen2 = counters.configure(sampleRate: 48_000, startFrame: 96_000, totalFrames: 240_000)
        #expect(gen2 > gen1)

        // Stale gen1 EOF and rendered frames MUST be ignored!
        counters.advanceRendered(frames: 48_000, generation: gen1)
        counters.markEOF(generation: gen1)
        counters.checkEOFEnd(generation: gen1)
        let snapAfterStale = counters.snapshot()
        #expect(abs(snapAfterStale.seconds - 2.0) < 1e-4)
        #expect(!snapAfterStale.reachedEnd)

        // Matching gen2 EOF transitions reachedEnd cleanly.
        counters.markEOF(generation: gen2)
        counters.checkEOFEnd(generation: gen2)
        let snapAfterGen2 = counters.snapshot()
        #expect(snapAfterGen2.reachedEnd)
    }

    @Test("DSF header parser rejects malformed headers, supports non-zero Data slice startIndex, and DoPFramer carries odd bytes")
    func dsfAndDopHardening() throws {
        // Build valid 92-byte DSF header preceded by 16 junk bytes to test non-zero Data.startIndex slice.
        var header = Data(repeating: 0, count: 92)
        header.replaceSubrange(0..<4, with: Data("DSD ".utf8))
        header.replaceSubrange(28..<32, with: Data("fmt ".utf8))
        header[40] = 1
        header[52] = 2
        let rate: UInt32 = 2_822_400
        for i in 0..<4 { header[56 + i] = UInt8((rate >> (i * 8)) & 0xFF) }
        header[60] = 1
        let samples: UInt64 = 28_224
        for i in 0..<8 { header[64 + i] = UInt8((samples >> (i * 8)) & 0xFF) }
        let block: UInt32 = 4096
        for i in 0..<4 { header[72 + i] = UInt8((block >> (i * 8)) & 0xFF) }
        header.replaceSubrange(80..<84, with: Data("data".utf8))
        let dataChunkSize: UInt64 = 12 + 8192
        for i in 0..<8 { header[84 + i] = UInt8((dataChunkSize >> (i * 8)) & 0xFF) }

        let padded = Data(repeating: 0xAA, count: 16) + header
        let slice = padded[16..<108]
        #expect(slice.startIndex == 16)
        let parsed = try DsdFormat.parseDSFHeader(slice)
        #expect(parsed.channels == 2)
        #expect(parsed.sampleCount == 28_224)

        // Reject sampleCount = UInt64.max
        var hugeSamples = header
        for i in 0..<8 { hugeSamples[64 + i] = 0xFF }
        #expect(throws: DsdError.self) {
            _ = try DsdFormat.parseDSFHeader(hugeSamples)
        }

        // Reject blockBytes == 0
        var zeroBlock = header
        for i in 0..<4 { zeroBlock[72 + i] = 0 }
        #expect(throws: DsdError.self) {
            _ = try DsdFormat.parseDSFHeader(zeroBlock)
        }

        // Reject dataChunkSize < 12
        var badDataChunk = header
        for i in 0..<8 { badDataChunk[84 + i] = 0 }
        badDataChunk[84] = 8
        #expect(throws: DsdError.self) {
            _ = try DsdFormat.parseDSFHeader(badDataChunk)
        }

        // DsdPcmDecimator.decode([]) must return 0 without flushing EOF.
        let dec = try DsdPcmDecimator(format: parsed)
        var pcm = [Float](repeating: 0, count: 256)
        let emptyFrames = try dec.decode(interleavedMsbBytes: [], into: &pcm)
        #expect(emptyFrames == 0)

        // DoPFramer carries odd trailing byte seamlessly into the next chunk.
        var framer = DoPFramer()
        let chunk1 = framer.encodeStereo(leftBytes: [0x12, 0x34, 0x56], rightBytes: [0xAB, 0xCD, 0xEF])
        #expect(chunk1.count == 2) // 1 stereo frame (2 Int32 samples)
        #expect(UInt32(bitPattern: chunk1[0]) == 0x051234)
        #expect(UInt32(bitPattern: chunk1[1]) == 0x05ABCD)

        let chunk2 = framer.encodeStereo(leftBytes: [0x78], rightBytes: [0x01])
        #expect(chunk2.count == 2) // combines carried 0x56+0x78 and 0xEF+0x01
        #expect(UInt32(bitPattern: chunk2[0]) == 0xFA5678)
        #expect(UInt32(bitPattern: chunk2[1]) == 0xFAEF01)
    }

    @Test("AutoMixPlanner and TrackAnalyzer handle non-finite inputs cleanly")
    func autoMixAndAnalyzerNonFiniteGuards() async {
        let plan = AutoMixPlanner.planTransition(
            outgoing: nil,
            incoming: nil,
            outgoingDurationSeconds: .nan,
            defaultCrossfadeSeconds: -.infinity
        )
        #expect(plan.outgoingMixOutSeconds.isFinite && plan.outgoingMixOutSeconds >= 0)
        #expect(plan.incomingMixInSeconds.isFinite && plan.incomingMixInSeconds >= 0)
        #expect(plan.crossfadeDurationSeconds.isFinite && plan.crossfadeDurationSeconds >= 2.0)
        #expect(plan.tempoMatchRatio.isFinite && plan.tempoMatchRatio == 1.0)
        #expect(!plan.isBeatMatched)

        let gains = AutoMixPlan.equalPowerGains(progress: .nan)
        #expect(gains.outgoing.isFinite && gains.incoming.isFinite)

        let emptyAnalysis = await TrackAnalyzer.analyzeMonoPCM([], sampleRate: .nan, duration: .infinity)
        #expect(emptyAnalysis == .empty)
    }
}
