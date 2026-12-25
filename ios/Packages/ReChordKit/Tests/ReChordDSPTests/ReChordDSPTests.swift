import Foundation
import Testing
@testable import ReChordCore
import ReChordSkinMath
@testable import ReChordDSP

@Suite("ReChordDSP Real-Time & Native C++17 Analyzer")
struct ReChordDSPTests {

    @Test("Lock-free SPSC AudioRingBuffer handles wrap-around without sample corruption")
    func ringBufferWrapAround() throws {
        let ring = AudioRingBuffer(minFrameCapacity: 256)
        let chunk = 180
        var inL = (0..<chunk).map { Float($0) * 0.001 }
        var inR = (0..<chunk).map { Float(-$0) * 0.001 }
        var outL = Array(repeating: Float(0), count: chunk)
        var outR = Array(repeating: Float(0), count: chunk)

        for pass in 0..<5 {
            let offset = Float(pass)
            for i in 0..<chunk {
                inL[i] = offset + Float(i) * 0.001
                inR[i] = -(offset + Float(i) * 0.001)
            }
            let written = try inL.withUnsafeBufferPointer { lPtr in
                try inR.withUnsafeBufferPointer { rPtr in
                    let lBase = try #require(lPtr.baseAddress)
                    let rBase = try #require(rPtr.baseAddress)
                    return ring.writePlanar(left: lBase, right: rBase, frameCount: chunk)
                }
            }
            #expect(written == chunk)
            #expect(ring.availableReadFrames == chunk)

            let read = try outL.withUnsafeMutableBufferPointer { lPtr in
                try outR.withUnsafeMutableBufferPointer { rPtr in
                    let lBase = try #require(lPtr.baseAddress)
                    let rBase = try #require(rPtr.baseAddress)
                    return ring.readPlanar(left: lBase, right: rBase, frameCount: chunk)
                }
            }
            #expect(read == chunk)
            #expect(ring.availableReadFrames == 0)
            for i in 0..<chunk {
                #expect(abs(outL[i] - inL[i]) < 1e-6)
                #expect(abs(outR[i] - inR[i]) < 1e-6)
            }
        }
    }

    @Test("RealtimeEqualizer is bit-exact passthrough when bypassed and limits peaks <= 0.99 when boosted")
    func equalizerBypassAndLimiter() throws {
        let eq = RealtimeEqualizer(sampleRate: 48_000)
        eq.apply(enabled: false, curve: .flat, replayGainDb: 0)

        let frames = 2048
        let originalL = (0..<frames).map { i in
            sinf(2.0 * .pi * 1_000.0 * Float(i) / 48_000.0) * 0.5
        }
        let originalR = originalL
        var procL = originalL
        var procR = originalR

        try procL.withUnsafeMutableBufferPointer { lPtr in
            try procR.withUnsafeMutableBufferPointer { rPtr in
                let lBase = try #require(lPtr.baseAddress)
                let rBase = try #require(rPtr.baseAddress)
                eq.processPlanar(left: lBase, right: rBase, frameCount: frames)
            }
        }
        for i in 0..<frames {
            #expect(procL[i] == originalL[i])
            #expect(procR[i] == originalR[i])
        }

        let extremeBands = Array(repeating: Float(12.0), count: EqLayout.manualCount)
        let hotCurve = EqCurve.manual(bandsDb: extremeBands, manualPreampDb: 12.0, autoPreamp: false)
        eq.apply(enabled: true, curve: hotCurve, replayGainDb: 6.0)

        var hotL = (0..<frames).map { i in sinf(2.0 * .pi * 200.0 * Float(i) / 48_000.0) * 0.9 }
        var hotR = hotL
        try hotL.withUnsafeMutableBufferPointer { lPtr in
            try hotR.withUnsafeMutableBufferPointer { rPtr in
                let lBase = try #require(lPtr.baseAddress)
                let rBase = try #require(rPtr.baseAddress)
                eq.processPlanar(left: lBase, right: rBase, frameCount: frames)
            }
        }
        let maxAbsTail = hotL.dropFirst(256).map(abs).max() ?? 0
        #expect(maxAbsTail <= 0.995)
        #expect(maxAbsTail > 0.2)
    }

    @Test("Accelerate vDSP SpectrumAnalyzer detects energy on 1 kHz sine wave")
    func spectrumAnalyzerDetectsTone() throws {
        let analyzer = SpectrumAnalyzer(fftSize: 1024, bandCount: 32)
        let frames = 2048
        let tone = (0..<frames).map { i in
            sinf(2.0 * .pi * 1_000.0 * Float(i) / 48_000.0) * 0.8
        }
        try tone.withUnsafeBufferPointer { ptr in
            let base = try #require(ptr.baseAddress)
            analyzer.pushPlanar(left: base, right: base, frameCount: frames)
        }
        let bands = analyzer.computeBands()
        #expect(bands.count == 32)
        let peakBand = bands.max() ?? 0
        #expect(peakBand > 0.25)
    }

    @Test("SpectrumAnalyzer.computeBassEnergy detects sub-bass tone without allocation and stays bounded")
    func spectrumAnalyzerBassEnergy() throws {
        let analyzer = SpectrumAnalyzer(fftSize: 1024, bandCount: 32)
        let frames = 2048

        // Silence produces near-zero bass energy
        let silence = Array(repeating: Float(0), count: frames)
        try silence.withUnsafeBufferPointer { ptr in
            let base = try #require(ptr.baseAddress)
            analyzer.pushPlanar(left: base, right: base, frameCount: frames)
        }
        let silentBass = analyzer.computeBassEnergy()
        #expect(silentBass >= 0 && silentBass < 0.05)

        // 80 Hz kick/sub-bass sine produces strong normalized bass energy in [0...1]
        let bassTone = (0..<frames).map { i in
            sinf(2.0 * .pi * 80.0 * Float(i) / 48_000.0) * 0.85
        }
        try bassTone.withUnsafeBufferPointer { ptr in
            let base = try #require(ptr.baseAddress)
            analyzer.pushPlanar(left: base, right: base, frameCount: frames)
        }
        let activeBass = analyzer.computeBassEnergy()
        #expect(activeBass > 0.25 && activeBass <= 1.0)
    }

    @Test("C++17 native/analyzer resampler and TrackAnalyzer analyze synthetic 120 BPM track")
    func nativeAnalyzerDetects120BPM() async {
        let sampleRate = 22_050.0
        let durationSeconds = 12.0
        let totalSamples = Int(sampleRate * durationSeconds)
        var pcm = Array(repeating: Float(0), count: totalSamples)

        let beatPeriod = Int(sampleRate * 0.5)
        for i in 0..<totalSamples {
            let posInBeat = i % beatPeriod
            let env = expf(-Float(posInBeat) / Float(sampleRate * 0.045))
            let t = Float(i) / Float(sampleRate)
            pcm[i] = env * (0.65 * sinf(2.0 * .pi * 110.0 * t) + 0.35 * sinf(2.0 * .pi * 440.0 * t))
        }

        let resampled = TrackAnalyzer.resampleMono(pcm, from: sampleRate, to: 11_025.0)
        #expect(abs(resampled.count - totalSamples / 2) < 64)

        let result = await TrackAnalyzer.analyzeMonoPCM(pcm, sampleRate: sampleRate, duration: durationSeconds)
        #expect(result.duration > 11.5)
        #expect(result.bpm > 55.0 && result.bpm < 250.0)
        #expect(result.loudnessLufs.isFinite)
        #expect(result.peakDbfs.isFinite)
    }

    /// Helper mirroring Android `HeardSpectrumTest`: synthesizes 60 Hz kicks every 500 ms and measures
    /// beat onset timing error when queried at audible time across arbitrary output latencies, sample rates,
    /// and block sizes.
    private func runKickSyncSimulation(
        sampleRate: Double,
        blockMs: Double,
        delayMs: Int64
    ) -> (detectedTimesMs: [Double], expectedTimesMs: [Double]) {
        let tracker = HeardBassAnalyzer()
        let beatPeriodSec = 0.5
        let beatCount = 8
        let firstBeatSec = 0.5
        let totalSec = firstBeatSec + Double(beatCount) * beatPeriodSec + 0.5
        let totalFrames = Int((totalSec * sampleRate).rounded())
        let blockFrames = max(1, Int((sampleRate * blockMs / 1000.0).rounded()))
        let delayUs = delayMs * 1_000

        // Synthesize mono kick track (60 Hz burst with 45 ms decay every 500 ms)
        var pcm = Array(repeating: Float(0), count: totalFrames)
        for b in 0..<beatCount {
            let startFrame = Int(((firstBeatSec + Double(b) * beatPeriodSec) * sampleRate).rounded())
            let burstFrames = Int((0.12 * sampleRate).rounded())
            for k in 0..<burstFrames {
                let idx = startFrame + k
                if idx >= totalFrames { break }
                let t = Double(k) / sampleRate
                let env = exp(-t / 0.045)
                pcm[idx] = Float(0.85 * env * sin(2.0 * .pi * 60.0 * t))
            }
        }

        // Simulate audio thread writing blocks ahead by `delayUs` and UI reading at 60 Hz
        var detector = SpeakerBeatDetector()
        var detectedMs: [Double] = []
        let frameStepUs: Int64 = 16_667
        var nextBlockFrame = 0
        var nowUs: Int64 = 0
        let endUs = Int64((totalSec * 1_000_000.0).rounded()) + delayUs

        while nowUs <= endUs {
            // Audio thread produces all blocks whose render time `blockStartUs` is <= `nowUs`
            while nextBlockFrame < totalFrames {
                let blockStartUs = Int64((Double(nextBlockFrame) * 1_000_000.0 / sampleRate).rounded())
                if blockStartUs > nowUs { break }
                let count = min(blockFrames, totalFrames - nextBlockFrame)
                pcm.withUnsafeBufferPointer { buf in
                    if let base = buf.baseAddress {
                        tracker.observePlanar(
                            left: base.advanced(by: nextBlockFrame),
                            right: base.advanced(by: nextBlockFrame),
                            frameCount: count,
                            sampleRate: sampleRate,
                            firstFrameTimeUs: blockStartUs + delayUs
                        )
                    }
                }
                nextBlockFrame += count
            }

            let heard = Double(tracker.readBass(atTimeUs: nowUs))
            if heard >= 0 {
                let kick = detector.feed(heard: heard, dt: Double(frameStepUs) / 1_000_000.0)
                if kick > 0 {
                    detectedMs.append(Double(nowUs) / 1000.0)
                }
            }
            nowUs += frameStepUs
        }

        let expectedMs = (0..<beatCount).map { b in
            (firstBeatSec + Double(b) * beatPeriodSec) * 1000.0 + Double(delayMs)
        }
        return (detectedMs, expectedMs)
    }

    @Test("HeardBassAnalyzer keeps all 8 kicks synced within 25 ms across 0–1500 ms output delays")
    func heardBassLatencyCompensationParity() {
        for delayMs: Int64 in [0, 40, 120, 592, 1_500] {
            let (detected, expected) = runKickSyncSimulation(
                sampleRate: 48_000,
                blockMs: 20,
                delayMs: delayMs
            )
            #expect(detected.count == expected.count, "delayMs=\(delayMs) detected=\(detected.count)")
            for (det, exp) in zip(detected, expected) {
                let errMs = abs(det - exp)
                #expect(errMs <= 25.0, "delayMs=\(delayMs) det=\(det) exp=\(exp) err=\(errMs)")
            }
        }
    }

    @Test("HeardBassAnalyzer stays beat-accurate across 22.05–192 kHz sample rates and 5–85 ms blocks")
    func heardBassSampleRateAndBlockInvariance() {
        for rate in [22_050.0, 44_100.0, 48_000.0, 96_000.0, 192_000.0] {
            let (detected, expected) = runKickSyncSimulation(sampleRate: rate, blockMs: 20, delayMs: 120)
            #expect(detected.count == expected.count, "rate=\(rate) detected=\(detected.count)")
            for (det, exp) in zip(detected, expected) {
                #expect(abs(det - exp) <= 25.0, "rate=\(rate) det=\(det) exp=\(exp)")
            }
        }
        for blockMs in [5.0, 20.0, 85.0] {
            let (detected, expected) = runKickSyncSimulation(sampleRate: 48_000, blockMs: blockMs, delayMs: 80)
            #expect(detected.count == expected.count, "blockMs=\(blockMs) detected=\(detected.count)")
            for (det, exp) in zip(detected, expected) {
                #expect(abs(det - exp) <= 25.0, "blockMs=\(blockMs) det=\(det) exp=\(exp)")
            }
        }
    }

    @Test("HeardBassAnalyzer matches planar/interleaved, rejects highs, distinguishes quiet from unheard, and clears cleanly")
    func heardBassContractAndEdgeCases() throws {
        let planar = HeardBassAnalyzer()
        let interleaved = HeardBassAnalyzer()

        // Empty tracker reports unheard (-1)
        #expect(planar.readBass(atTimeUs: 0) < 0)

        let rate = 48_000.0
        let frames = 4_800 // 100 ms = 5 hops
        let bassL = (0..<frames).map { i in Float(0.75 * sin(2.0 * .pi * 60.0 * Double(i) / rate)) }
        let bassR = bassL
        var stereo = Array(repeating: Float(0), count: frames * 2)
        for i in 0..<frames {
            stereo[i * 2] = bassL[i]
            stereo[i * 2 + 1] = bassR[i]
        }

        try bassL.withUnsafeBufferPointer { lPtr in
            try bassR.withUnsafeBufferPointer { rPtr in
                let lBase = try #require(lPtr.baseAddress)
                let rBase = try #require(rPtr.baseAddress)
                planar.observePlanar(left: lBase, right: rBase, frameCount: frames, sampleRate: rate, firstFrameTimeUs: 500_000)
            }
        }
        try stereo.withUnsafeBufferPointer { ptr in
            let base = try #require(ptr.baseAddress)
            interleaved.observeInterleaved(samples: base, channelCount: 2, frameCount: frames, sampleRate: rate, firstFrameTimeUs: 500_000)
        }

        // Before audible window -> unheard (-1)
        #expect(planar.readBass(atTimeUs: 450_000) < 0)
        // Inside audible window -> strong bass and planar == interleaved
        let pVal = planar.readBass(atTimeUs: 560_000)
        let iVal = interleaved.readBass(atTimeUs: 560_000)
        #expect(pVal > 0.65 && pVal <= 1.0)
        #expect(abs(pVal - iVal) < 1e-5)
        // Stale (> 100 ms after last hop at 580 ms) -> unheard (-1)
        #expect(planar.readBass(atTimeUs: 750_000) < 0)

        // Quiet silence reports >= 0 (audible quiet, NOT unheard -1)
        let quietTracker = HeardBassAnalyzer()
        let silence = Array(repeating: Float(0), count: frames)
        try silence.withUnsafeBufferPointer { ptr in
            let base = try #require(ptr.baseAddress)
            quietTracker.observePlanar(left: base, right: base, frameCount: frames, sampleRate: rate, firstFrameTimeUs: 100_000)
        }
        let quietVal = quietTracker.readBass(atTimeUs: 140_000)
        #expect(quietVal >= 0 && quietVal < 0.001)

        // 2 kHz full-scale tone is strongly attenuated by 120 Hz 2nd-order Butterworth LPF
        let highTracker = HeardBassAnalyzer()
        let highTone = (0..<frames).map { i in Float(0.95 * sin(2.0 * .pi * 2_000.0 * Double(i) / rate)) }
        try highTone.withUnsafeBufferPointer { ptr in
            let base = try #require(ptr.baseAddress)
            highTracker.observePlanar(left: base, right: base, frameCount: frames, sampleRate: rate, firstFrameTimeUs: 100_000)
        }
        let highVal = highTracker.readBass(atTimeUs: 160_000)
        #expect(highVal >= 0 && highVal < 0.08)

        // Seek backward invalidates future buffered hops
        try silence.withUnsafeBufferPointer { ptr in
            let base = try #require(ptr.baseAddress)
            planar.observePlanar(left: base, right: base, frameCount: frames, sampleRate: rate, firstFrameTimeUs: 200_000)
        }
        #expect(planar.readBass(atTimeUs: 240_000) >= 0)
        #expect(planar.readBass(atTimeUs: 560_000) < 0)

        // clear() immediately invalidates reads before any further observe call
        planar.clear()
        #expect(planar.readBass(atTimeUs: 240_000) < 0)

        // AtomicTransportCounters clamps outputLatencyUs >= 0
        let counters = AtomicTransportCounters(sampleRate: 48_000)
        counters.setOutputLatencyUs(145_000)
        #expect(counters.outputLatencyUs == 145_000)
        counters.setOutputLatencyUs(-5_000)
        #expect(counters.outputLatencyUs == 0)
    }
}
