// ReChordDSPTests — Unit tests for v1.32.4 AutoMix presets, attenuation-only loudness leveling,
// and harmonic key-clash dampening.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Testing
@testable import ReChordCore
@testable import ReChordDSP

@Suite("ReChord v1.32.4 AutoMix DSP Parity")
struct AutoMixV1324Tests {

    private func makeAnalysis(
        bpm: Double = 124.0,
        key: String = "C major",
        keyConfidence: Double = 0.85,
        loudnessLufs: Double = -10.0,
        mixIn: Double = 4.0,
        mixOut: Double = 180.0
    ) -> TrackAnalysisResult {
        TrackAnalysisResult(
            bpm: bpm,
            beatConfidence: 0.9,
            key: key,
            keyConfidence: keyConfidence,
            mixInTime: mixIn,
            mixOutTime: mixOut,
            loudnessLufs: loudnessLufs,
            vocalProbability: 0.1
        )
    }

    @Test("Loudness matching is strictly attenuation-only within [-6.0, 0.0] dB")
    func attenuationOnlyLoudnessMatch() {
        let loud = makeAnalysis(loudnessLufs: -6.0)
        let quiet = makeAnalysis(loudnessLufs: -16.0)

        let (outDb, inDb) = AutoMixPlanner.computeTransitionLoudnessMatchDb(outgoing: loud, incoming: quiet)
        #expect(outDb == -6.0) // clamped to max -6 dB attenuation
        #expect(inDb == 0.0)   // never boosts quieter side

        let (outDb2, inDb2) = AutoMixPlanner.computeTransitionLoudnessMatchDb(outgoing: quiet, incoming: loud)
        #expect(outDb2 == 0.0)
        #expect(inDb2 == -6.0)

        // Small difference (< 0.5 dB deadband) yields 0 dB on both sides
        let nearlyEqual = makeAnalysis(loudnessLufs: -6.3)
        let (deadOut, deadIn) = AutoMixPlanner.computeTransitionLoudnessMatchDb(outgoing: loud, incoming: nearlyEqual)
        #expect(deadOut == 0.0)
        #expect(deadIn == 0.0)
    }

    @Test("All 5 AutomixStylePresets shape transition style, filter sweep, and bass swap appropriately")
    func allFiveStylePresets() {
        let out = makeAnalysis(bpm: 122.0, key: "C major", loudnessLufs: -8.0)
        let inc = makeAnalysis(bpm: 124.0, key: "G major", loudnessLufs: -12.0)

        let club = AutoMixPlanner.planTransition(
            outgoing: out,
            incoming: inc,
            outgoingDurationSeconds: 200,
            options: AutomixOptions(preset: .clubBlend, loudnessMatchEnabled: true, harmonicAwareEnabled: true)
        )
        #expect(club.transitionStyle == .djBlend)
        #expect(club.bassSwap == true)
        #expect(club.isBeatMatched == true)
        #expect(club.harmonicCompatible == true)
        #expect(club.outgoingGainDb == -4.0)
        #expect(club.incomingGainDb == 0.0)

        let rise = AutoMixPlanner.planTransition(
            outgoing: out,
            incoming: inc,
            outgoingDurationSeconds: 200,
            options: AutomixOptions(preset: .rise, loudnessMatchEnabled: true, harmonicAwareEnabled: true)
        )
        #expect(rise.transitionStyle == .djFilter)
        #expect(rise.filterSweep > 0.05)

        let fade = AutoMixPlanner.planTransition(
            outgoing: out,
            incoming: inc,
            outgoingDurationSeconds: 200,
            options: AutomixOptions(preset: .fade, loudnessMatchEnabled: false, harmonicAwareEnabled: true)
        )
        #expect(fade.transitionStyle == .equalPowerFade)
        #expect(fade.isBeatMatched == false)
        #expect(fade.bassSwap == false)
        #expect(fade.tempoMatchRatio == 1.0)
        #expect(fade.outgoingGainDb == 0.0)

        let smooth = AutoMixPlanner.planTransition(
            outgoing: out,
            incoming: inc,
            outgoingDurationSeconds: 200,
            options: AutomixOptions(preset: .smooth, loudnessMatchEnabled: true, harmonicAwareEnabled: true)
        )
        #expect(smooth.stylePreset == .smooth)
        #expect(smooth.crossfadeDurationSeconds >= 4.0)

        let auto = AutoMixPlanner.planTransition(
            outgoing: out,
            incoming: inc,
            outgoingDurationSeconds: 200,
            options: AutomixOptions(preset: .auto, loudnessMatchEnabled: true, harmonicAwareEnabled: true)
        )
        #expect(auto.stylePreset == .auto)
        #expect(auto.isBeatMatched == true)
    }

    @Test("Harmonic key clash shortens transition overlap and disables beatmatch when harmonicAwareEnabled")
    func harmonicClashDampening() {
        let cMajor = makeAnalysis(bpm: 124.0, key: "C major", keyConfidence: 0.9)
        let fSharpMajor = makeAnalysis(bpm: 124.0, key: "F# major", keyConfidence: 0.9)

        let awarePlan = AutoMixPlanner.planTransition(
            outgoing: cMajor,
            incoming: fSharpMajor,
            outgoingDurationSeconds: 200,
            options: AutomixOptions(preset: .auto, loudnessMatchEnabled: true, harmonicAwareEnabled: true)
        )
        #expect(awarePlan.harmonicCompatible == false)
        #expect(awarePlan.crossfadeDurationSeconds <= 4.0)
        #expect(awarePlan.isBeatMatched == false)

        let ignoredPlan = AutoMixPlanner.planTransition(
            outgoing: cMajor,
            incoming: fSharpMajor,
            outgoingDurationSeconds: 200,
            options: AutomixOptions(preset: .auto, loudnessMatchEnabled: true, harmonicAwareEnabled: false)
        )
        #expect(ignoredPlan.isBeatMatched == true)
    }
}
