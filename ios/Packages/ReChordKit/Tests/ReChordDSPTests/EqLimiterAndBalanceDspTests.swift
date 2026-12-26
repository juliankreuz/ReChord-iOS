// ReChordDSPTests — Real-time C++17 Equalizer Peak Limiter toggle & Stereo Balance pan tests.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Testing
@testable import ReChordCore
@testable import ReChordDSP

@Suite("Phase 1 — C++17 Equalizer Limiter & Stereo Balance DSP")
struct EqLimiterAndBalanceDspTests {

    private func makeSine(freqHz: Double, sampleRate: Double, frameCount: Int, amplitude: Float) -> [Float] {
        (0..<frameCount).map { i in
            amplitude * Float(sin(2.0 * Double.pi * freqHz * Double(i) / sampleRate))
        }
    }

    private func peakAbs(_ samples: [Float]) -> Float {
        samples.reduce(0) { max($0, abs($1)) }
    }

    @Test("Stereo balance pans L/R matching Android EqualizerProcessor formula (min(1, 1-b), min(1, 1+b))")
    func stereoBalancePanning() {
        let frames = 512
        let eq = RealtimeEqualizer(sampleRate: 48_000)
        let source = makeSine(freqHz: 1_000, sampleRate: 48_000, frameCount: frames, amplitude: 0.4)

        // Hard left (-1.0): Left = 1.0x, Right = 0.0x
        eq.apply(enabled: true, curve: .flat, replayGainDb: 0, limiterEnabled: true, balance: -1.0)
        var left = source
        var right = source
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                eq.processPlanar(left: l.baseAddress!, right: r.baseAddress!, frameCount: frames)
            }
        }
        #expect(abs(peakAbs(left) - 0.4) < 0.005)
        #expect(peakAbs(right) < 1e-6)

        // Hard right (+1.0): Left = 0.0x, Right = 1.0x
        eq.apply(enabled: true, curve: .flat, replayGainDb: 0, limiterEnabled: true, balance: 1.0)
        left = source
        right = source
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                eq.processPlanar(left: l.baseAddress!, right: r.baseAddress!, frameCount: frames)
            }
        }
        #expect(peakAbs(left) < 1e-6)
        #expect(abs(peakAbs(right) - 0.4) < 0.005)

        // Half right (+0.5): Left = 0.5x (0.2), Right = 1.0x (0.4)
        eq.apply(enabled: true, curve: .flat, replayGainDb: 0, limiterEnabled: true, balance: 0.5)
        left = source
        right = source
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                eq.processPlanar(left: l.baseAddress!, right: r.baseAddress!, frameCount: frames)
            }
        }
        #expect(abs(peakAbs(left) - 0.2) < 0.005)
        #expect(abs(peakAbs(right) - 0.4) < 0.005)

        // NaN balance safely falls back to center (0.0)
        eq.apply(enabled: true, curve: .flat, replayGainDb: 0, limiterEnabled: true, balance: .nan)
        left = source
        right = source
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                eq.processPlanar(left: l.baseAddress!, right: r.baseAddress!, frameCount: frames)
            }
        }
        #expect(abs(peakAbs(left) - 0.4) < 0.005)
        #expect(abs(peakAbs(right) - 0.4) < 0.005)
    }

    @Test("Peak limiter toggle clamps hot peaks when enabled and preserves headroom when disabled")
    func peakLimiterToggle() {
        let frames = 1024
        let eq = RealtimeEqualizer(sampleRate: 48_000)
        let hotCurve = EqCurve.manual(bandsDb: Array(repeating: 0, count: 12), manualPreampDb: 12.0, autoPreamp: false)
        let source = makeSine(freqHz: 440, sampleRate: 48_000, frameCount: frames, amplitude: 0.5)

        // Limiter ON: +12 dB (~4x -> 2.0 peak) must be clamped to <= 0.99
        eq.apply(enabled: true, curve: hotCurve, replayGainDb: 0, limiterEnabled: true, balance: 0)
        var leftOn = source
        var rightOn = source
        leftOn.withUnsafeMutableBufferPointer { l in
            rightOn.withUnsafeMutableBufferPointer { r in
                eq.processPlanar(left: l.baseAddress!, right: r.baseAddress!, frameCount: frames)
            }
        }
        #expect(peakAbs(leftOn) <= 0.99)
        #expect(peakAbs(rightOn) <= 0.99)
        #expect(peakAbs(leftOn) > 0.90)

        // Limiter OFF: +12 dB (~3.98x -> ~1.99 peak) passes un-limited
        eq.apply(enabled: true, curve: hotCurve, replayGainDb: 0, limiterEnabled: false, balance: 0)
        var leftOff = source
        var rightOff = source
        leftOff.withUnsafeMutableBufferPointer { l in
            rightOff.withUnsafeMutableBufferPointer { r in
                eq.processPlanar(left: l.baseAddress!, right: r.baseAddress!, frameCount: frames)
            }
        }
        #expect(peakAbs(leftOff) > 1.8)
        #expect(peakAbs(rightOff) > 1.8)
        #expect(leftOff.allSatisfy { $0.isFinite })
        #expect(rightOff.allSatisfy { $0.isFinite })
    }
}
