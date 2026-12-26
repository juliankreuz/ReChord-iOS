// ReChordDSPTests — Phase 2 tests for 20-band Parametric EQ real-time C++17 DSP,
// wait-free topology reset, and Automix #140 window/retry math.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Testing
@testable import ReChordCore
@testable import ReChordDSP

@Suite("Phase 2 — 20-Band PEQ DSP & Automix #140 Math")
struct ParametricEqDspTests {

    private func rms(_ samples: [Float], skip: Int = 256) -> Float {
        guard samples.count > skip else { return 0 }
        var sum: Double = 0
        for i in skip..<samples.count {
            let v = Double(samples[i])
            sum += v * v
        }
        return Float(sqrt(sum / Double(samples.count - skip)))
    }

    private func makeSine(freqHz: Double, sampleRate: Double, frameCount: Int, amplitude: Float = 0.15) -> [Float] {
        (0..<frameCount).map { i in
            amplitude * Float(sin(2.0 * Double.pi * freqHz * Double(i) / sampleRate))
        }
    }

    @Test("20-band PEQ applies filter in slot 19 (index >= 15) at custom frequency")
    func peq20BandSlot19Response() {
        let sr = 48_000.0
        let frames = 4096
        let eq = RealtimeEqualizer(sampleRate: sr)

        // 19 zero-gain bands followed by slot 19 boosting 4 kHz by +10 dB (autoPreamp disabled so gain is measurable)
        var bands: [ParametricBand] = (0..<19).map { idx in
            ParametricBand(kind: .bell, frequencyHz: Float(60 + idx * 100), gainDb: 0, q: 1.41)
        }
        bands.append(ParametricBand(kind: .bell, frequencyHz: 4_000, gainDb: 10.0, q: 2.0))
        let profile = PeqProfile(id: "peq-20", name: "20-Band Test", preampDb: 0, bands: bands)
        let curve = EqCurve.parametric(profile: profile, autoPreamp: false)
        #expect(curve.activeSlotCount == 20)

        let baseline = makeSine(freqHz: 4_000, sampleRate: sr, frameCount: frames, amplitude: 0.1)
        var left = baseline
        var right = baseline

        eq.apply(enabled: true, curve: curve, replayGainDb: 0)
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                eq.processPlanar(left: l.baseAddress!, right: r.baseAddress!, frameCount: frames)
            }
        }

        let inRms = rms(baseline)
        let outRms = rms(left)
        let gainDb = 20.0 * log10(Double(outRms / max(inRms, 1e-9)))
        // +10 dB peaking bell at 4 kHz should boost close to +10 dB (well above +7 dB)
        #expect(gainDb > 7.5)
        #expect(gainDb < 12.0)
        let leftAllFinite = left.allSatisfy(\.isFinite)
        let rightAllFinite = right.allSatisfy(\.isFinite)
        #expect(leftAllFinite)
        #expect(rightAllFinite)
    }

    @Test("Disabled 20-band PEQ is strictly bit-exact passthrough")
    func disabledPeqBitExactPassthrough() {
        let eq = RealtimeEqualizer(sampleRate: 48_000)
        let profile = PeqProfile(
            id: "peq-bypass",
            name: "Extreme",
            preampDb: -6,
            bands: [
                ParametricBand(kind: .lowShelf, frequencyHz: 100, gainDb: 12, q: 0.707),
                ParametricBand(kind: .highShelf, frequencyHz: 8_000, gainDb: -12, q: 0.707),
            ]
        )
        let curve = EqCurve.parametric(profile: profile, autoPreamp: false)
        eq.apply(enabled: false, curve: curve, replayGainDb: -4.0)

        let originalL: [Float] = [0.123456, -0.654321, 0.9999, -0.000123, 0.42]
        let originalR: [Float] = [-0.222, 0.777, -0.888, 0.0005, -0.31415]
        var left = originalL
        var right = originalR

        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                eq.processPlanar(left: l.baseAddress!, right: r.baseAddress!, frameCount: originalL.count)
            }
        }

        #expect(left == originalL)
        #expect(right == originalR)
    }

    @Test("Topology switch between 12-band, 20-band PEQ, and Tone Pad stays finite and within limiter ceiling")
    func topologySwitchStabilityAndLimiter() {
        let sr = 48_000.0
        let frames = 2048
        let eq = RealtimeEqualizer(sampleRate: sr)

        let manual = EqCurve.manual(bandsDb: [12, 10, 8, 6, 4, 2, 0, -2, -4, -6, 6, 12], manualPreampDb: 6, autoPreamp: false)
        let peqBands: [ParametricBand] = (0..<20).map { i in
            let kind: FilterKind = i == 0 ? .lowShelf : (i == 19 ? .highShelf : .bell)
            let freq = Float(35.0 * pow(1.38, Double(i)))
            return ParametricBand(kind: kind, frequencyHz: min(19_000, freq), gainDb: i % 2 == 0 ? 12 : -8, q: 1.5)
        }
        let peq = EqCurve.parametric(profile: PeqProfile(id: "swap", name: "Swap", preampDb: 0, bands: peqBands), autoPreamp: false)
        let tone = EqCurve.tone(x: 4, y: -3, focused: true)

        for curve in [manual, peq, tone, EqCurve.flat, peq] {
            eq.apply(enabled: true, curve: curve, replayGainDb: 0)
            var left = makeSine(freqHz: 220, sampleRate: sr, frameCount: frames, amplitude: 0.9)
            var right = makeSine(freqHz: 1_500, sampleRate: sr, frameCount: frames, amplitude: 0.9)
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    eq.processPlanar(left: l.baseAddress!, right: r.baseAddress!, frameCount: frames)
                }
            }
            for s in left {
                #expect(s.isFinite)
                #expect(abs(s) <= 0.99)
            }
            for s in right {
                #expect(s.isFinite)
                #expect(abs(s) <= 0.99)
            }
        }

        // Switching 12-band -> Tone Pad -> 12-band on silence must produce zero residual discharge from inactive slots
        eq.apply(enabled: true, curve: manual, replayGainDb: 0)
        var loudL = makeSine(freqHz: 100, sampleRate: sr, frameCount: 512, amplitude: 0.8)
        var loudR = loudL
        loudL.withUnsafeMutableBufferPointer { l in
            loudR.withUnsafeMutableBufferPointer { r in
                eq.processPlanar(left: l.baseAddress!, right: r.baseAddress!, frameCount: 512)
            }
        }
        eq.apply(enabled: true, curve: tone, replayGainDb: 0)
        var silentL = Array(repeating: Float(0), count: 64)
        var silentR = silentL
        silentL.withUnsafeMutableBufferPointer { l in
            silentR.withUnsafeMutableBufferPointer { r in
                eq.processPlanar(left: l.baseAddress!, right: r.baseAddress!, frameCount: 64)
            }
        }
        eq.apply(enabled: true, curve: manual, replayGainDb: 0)
        var afterL = Array(repeating: Float(0), count: 64)
        var afterR = afterL
        afterL.withUnsafeMutableBufferPointer { l in
            afterR.withUnsafeMutableBufferPointer { r in
                eq.processPlanar(left: l.baseAddress!, right: r.baseAddress!, frameCount: 64)
            }
        }
        #expect(afterL.allSatisfy { abs($0) < 1e-6 })
        #expect(afterR.allSatisfy { abs($0) < 1e-6 })
    }

    @Test("AutoMixPlanner.resolveEffectiveSmartWindow preserves normal cues, re-anchors late cues, and drops tiny tails")
    func smartAutomixWindowResolution() {
        // Normal playback well before planned cue: keeps original window without re-anchoring
        let normal = AutoMixPlanner.resolveEffectiveSmartWindow(
            currentTime: 100,
            duration: 200,
            plannedStart: 185,
            plannedEnd: 193,
            plannedFade: 8
        )
        #expect(normal == SmartAutomixWindow(startSeconds: 185, endSeconds: 193, fadeSeconds: 8, reanchored: false))

        // Playhead passed plannedEnd - 2.5s (e.g. 191.5s) with 8.5s remaining until duration=200s -> re-anchors cleanly
        let late = AutoMixPlanner.resolveEffectiveSmartWindow(
            currentTime: 191.5,
            duration: 200,
            plannedStart: 185,
            plannedEnd: 193,
            plannedFade: 8
        )
        #expect(late != nil)
        #expect(late?.reanchored == true)
        #expect(late?.startSeconds == 192.0)
        #expect(late?.endSeconds == 200.0)
        #expect(late?.fadeSeconds == 8.0)

        // Playhead at 196s with 4s remaining (less than 8s plannedFade, >= 2.5s minLateFade) -> clamps fade to 4s
        let shortTail = AutoMixPlanner.resolveEffectiveSmartWindow(
            currentTime: 196,
            duration: 200,
            plannedStart: 185,
            plannedEnd: 193,
            plannedFade: 8
        )
        #expect(shortTail == SmartAutomixWindow(startSeconds: 196, endSeconds: 200, fadeSeconds: 4, reanchored: true))

        // Playhead at 198s with only 2.0s remaining (< 2.5s minLateFade) -> returns nil
        let tooLate = AutoMixPlanner.resolveEffectiveSmartWindow(
            currentTime: 198,
            duration: 200,
            plannedStart: 185,
            plannedEnd: 193,
            plannedFade: 8
        )
        #expect(tooLate == nil)

        // Non-finite inputs return nil safely
        #expect(AutoMixPlanner.resolveEffectiveSmartWindow(currentTime: .nan, duration: 200, plannedStart: 180, plannedEnd: 190, plannedFade: 8) == nil)
    }

    @Test("AutoMixPlanner bounded arm retries and late-buffer timeout grace match Android #140")
    func smartAutomixRetriesAndGrace() {
        #expect(AutoMixPlanner.canAttemptArm(attempts: 0, now: 10, retryAfter: 0) == true)
        #expect(AutoMixPlanner.canAttemptArm(attempts: 1, now: 12, retryAfter: 13) == false)
        #expect(AutoMixPlanner.canAttemptArm(attempts: 1, now: 13, retryAfter: 13) == true)
        #expect(AutoMixPlanner.canAttemptArm(attempts: 2, now: 100, retryAfter: 13) == false)

        // Before deadline -> never timeout
        #expect(AutoMixPlanner.shouldTimeoutArming(now: 9, armDeadline: 10, atFadePoint: true, fadePointReachedAt: 8, isBuffering: false, outgoingRemaining: 10) == false)
        // Past deadline, not buffering -> timeout immediately
        #expect(AutoMixPlanner.shouldTimeoutArming(now: 11, armDeadline: 10, atFadePoint: false, fadePointReachedAt: 0, isBuffering: false, outgoingRemaining: 10) == true)
        // Past deadline, buffering, NOT at fade point yet -> keep waiting
        #expect(AutoMixPlanner.shouldTimeoutArming(now: 11, armDeadline: 10, atFadePoint: false, fadePointReachedAt: 0, isBuffering: true, outgoingRemaining: 10) == false)
        // Past deadline, buffering at fade point within 3s grace and > 2.5s remaining -> keep waiting
        #expect(AutoMixPlanner.shouldTimeoutArming(now: 12, armDeadline: 10, atFadePoint: true, fadePointReachedAt: 10, isBuffering: true, outgoingRemaining: 6) == false)
        // Past grace window -> timeout
        #expect(AutoMixPlanner.shouldTimeoutArming(now: 14, armDeadline: 10, atFadePoint: true, fadePointReachedAt: 10, isBuffering: true, outgoingRemaining: 6) == true)
        // Too little outgoing tail remaining -> timeout immediately
        #expect(AutoMixPlanner.shouldTimeoutArming(now: 11, armDeadline: 10, atFadePoint: true, fadePointReachedAt: 10, isBuffering: true, outgoingRemaining: 2.0) == true)
    }
}
