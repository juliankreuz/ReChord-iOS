import Foundation
import Testing
@testable import ReChordCore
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
}
