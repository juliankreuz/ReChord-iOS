// ReChordDSPTests — Real-time C++17 Spatial Audio (Stereo Widener) DSP unit tests.
// Verifies bypass transparency, M/S side widening + 15 ms delayed crossfeed,
// soft limiter ceiling, NaN/Inf sanitization, high sample rates, and planar/interleaved parity.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Testing
@testable import ReChordDSP

@Suite("RealtimeSpatialAudio C++17 DSP")
struct SpatialAudioDspTests {

    private func allFinite(_ samples: [Float]) -> Bool {
        samples.allSatisfy(\.isFinite)
    }

    private func rms(_ samples: [Float], skip: Int = 512) -> Double {
        guard samples.count > skip else { return 0 }
        var sum = 0.0
        for i in skip..<samples.count {
            let v = Double(samples[i])
            sum += v * v
        }
        return sqrt(sum / Double(samples.count - skip))
    }

    @Test("Bypass mode leaves planar and interleaved buffers bit-for-bit identical")
    func bypassPreservesInput() {
        let spatial = RealtimeSpatialAudio(sampleRate: 48_000)
        #expect(!spatial.isEnabled)

        let frames = 1024
        let origL: [Float] = (0..<frames).map { Float(sin(2.0 * Double.pi * 440.0 * Double($0) / 48_000.0)) * 0.4 }
        let origR: [Float] = (0..<frames).map { Float(cos(2.0 * Double.pi * 660.0 * Double($0) / 48_000.0)) * 0.3 }
        var left = origL
        var right = origR

        left.withUnsafeMutableBufferPointer { lBuf in
            right.withUnsafeMutableBufferPointer { rBuf in
                spatial.processPlanar(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: frames)
            }
        }
        #expect(left == origL)
        #expect(right == origR)

        var interleaved = [Float](repeating: 0, count: frames * 2)
        for i in 0..<frames {
            interleaved[i * 2] = origL[i]
            interleaved[i * 2 + 1] = origR[i]
        }
        let origInterleaved = interleaved
        interleaved.withUnsafeMutableBufferPointer { buf in
            spatial.processInterleaved(buf.baseAddress!, frameCount: frames)
        }
        #expect(interleaved == origInterleaved)
    }

    @Test("Enabled widener boosts stereo side energy while keeping output finite and bounded")
    func stereoWideningIncreasesSideEnergy() {
        let sr = 48_000.0
        let frames = 4096
        let spatial = RealtimeSpatialAudio(sampleRate: sr)
        spatial.setEnabled(true)
        #expect(spatial.isEnabled)

        // Stereo source with distinct L and R frequencies (clear non-zero side channel)
        var left: [Float] = (0..<frames).map { Float(sin(2.0 * Double.pi * 440.0 * Double($0) / sr)) * 0.15 }
        var right: [Float] = (0..<frames).map { Float(sin(2.0 * Double.pi * 660.0 * Double($0) / sr)) * 0.15 }
        let inSide = zip(left, right).map { 0.5 * ($0 - $1) }
        let inSideRms = rms(inSide)

        left.withUnsafeMutableBufferPointer { lBuf in
            right.withUnsafeMutableBufferPointer { rBuf in
                spatial.processPlanar(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: frames)
            }
        }

        let outSide = zip(left, right).map { 0.5 * ($0 - $1) }
        let outSideRms = rms(outSide)
        #expect(outSideRms > inSideRms * 1.4)
        #expect(allFinite(left))
        #expect(allFinite(right))
    }

    @Test("Soft peak limiter enforces ceiling <= 0.99 on hot overdrive inputs")
    func softLimiterCapsHotInput() {
        let sr = 48_000.0
        let frames = 2048
        let spatial = RealtimeSpatialAudio(sampleRate: sr)
        spatial.setEnabled(true)

        var left: [Float] = (0..<frames).map { Float(sin(2.0 * Double.pi * 1_000.0 * Double($0) / sr)) * 2.0 }
        var right: [Float] = (0..<frames).map { -Float(sin(2.0 * Double.pi * 1_000.0 * Double($0) / sr)) * 2.0 }

        left.withUnsafeMutableBufferPointer { lBuf in
            right.withUnsafeMutableBufferPointer { rBuf in
                spatial.processPlanar(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: frames)
            }
        }

        let peakL = left.map(abs).max() ?? 0
        let peakR = right.map(abs).max() ?? 0
        #expect(peakL <= 0.99)
        #expect(peakR <= 0.99)
        #expect(peakL > 0.5)
    }

    @Test("NaN and Inf inputs are sanitized without poisoning delay history")
    func sanitizesNonFiniteSamples() {
        let spatial = RealtimeSpatialAudio(sampleRate: 48_000)
        spatial.setEnabled(true)

        var left: [Float] = [.nan, .infinity, -.infinity, 0.25, 0.25, 0.25, 0.25, 0.25]
        var right: [Float] = [.infinity, .nan, 0.25, -.infinity, -0.25, -0.25, -0.25, -0.25]
        left.withUnsafeMutableBufferPointer { lBuf in
            right.withUnsafeMutableBufferPointer { rBuf in
                spatial.processPlanar(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: lBuf.count)
            }
        }

        #expect(allFinite(left))
        #expect(allFinite(right))

        // Follow-up block should also remain completely finite after 15 ms delay readout
        var followL = [Float](repeating: 0.1, count: 1024)
        var followR = [Float](repeating: -0.1, count: 1024)
        followL.withUnsafeMutableBufferPointer { lBuf in
            followR.withUnsafeMutableBufferPointer { rBuf in
                spatial.processPlanar(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: lBuf.count)
            }
        }
        #expect(allFinite(followL))
        #expect(allFinite(followR))
    }

    @Test("Planar and interleaved entry points produce identical output")
    func planarMatchesInterleaved() {
        let sr = 48_000.0
        let frames = 2048
        let spatialPlanar = RealtimeSpatialAudio(sampleRate: sr)
        let spatialInterleaved = RealtimeSpatialAudio(sampleRate: sr)
        spatialPlanar.setEnabled(true)
        spatialInterleaved.setEnabled(true)

        var left: [Float] = (0..<frames).map { Float(sin(2.0 * Double.pi * 330.0 * Double($0) / sr)) * 0.25 }
        var right: [Float] = (0..<frames).map { Float(cos(2.0 * Double.pi * 550.0 * Double($0) / sr)) * 0.22 }
        var interleaved = [Float](repeating: 0, count: frames * 2)
        for i in 0..<frames {
            interleaved[i * 2] = left[i]
            interleaved[i * 2 + 1] = right[i]
        }

        left.withUnsafeMutableBufferPointer { lBuf in
            right.withUnsafeMutableBufferPointer { rBuf in
                spatialPlanar.processPlanar(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: frames)
            }
        }
        interleaved.withUnsafeMutableBufferPointer { buf in
            spatialInterleaved.processInterleaved(buf.baseAddress!, frameCount: frames)
        }

        for i in 0..<frames {
            #expect(abs(left[i] - interleaved[i * 2]) < 1e-6)
            #expect(abs(right[i] - interleaved[i * 2 + 1]) < 1e-6)
        }
    }

    @Test("Supports sample rate reconfiguration up to 384 kHz safely")
    func supportsHighSampleRatesUpTo384kHz() {
        let spatial = RealtimeSpatialAudio(sampleRate: 44_100)
        spatial.setEnabled(true)

        for rate in [44_100.0, 48_000.0, 96_000.0, 192_000.0, 384_000.0] {
            spatial.setSampleRate(rate)
            spatial.resetState()
            var left = [Float](repeating: 0.2, count: 1024)
            var right = [Float](repeating: -0.15, count: 1024)
            left.withUnsafeMutableBufferPointer { lBuf in
                right.withUnsafeMutableBufferPointer { rBuf in
                    spatial.processPlanar(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: 1024)
                }
            }
            #expect(allFinite(left))
            #expect(allFinite(right))
        }
    }
}
