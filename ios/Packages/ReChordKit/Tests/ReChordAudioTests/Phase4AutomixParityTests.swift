// ReChordAudioTests — Phase 4 Automix [BETA] 1:1 Android parity unit tests.
// Covers Automix visual math, Camelot key wheel, MixTransitionViewModel, lock-free DualDeckMixState,
// video/party/Pure Path runtime guards, scrub cancellation, and seamless dual-deck handoff offsets.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Testing
@testable import ReChordAudio
@testable import ReChordCore
@testable import ReChordDSP

@Suite("Phase 4 Automix [BETA] Parity")
struct Phase4AutomixParityTests {

    @MainActor
    private func makeEngine() -> (ReChordPlayerEngine, String) {
        let suite = "rechord.audio.phase4.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        let settings = AppSettings(defaults: defaults)
        let engine = ReChordPlayerEngine(settings: settings)
        return (engine, suite)
    }

    private func makeSong(_ id: String, title: String? = nil, duration: Double = 210) -> Song {
        Song(
            videoId: id,
            title: title ?? "Track \(id)",
            artist: "ReChord Artist",
            durationSeconds: duration,
            sourceKind: .youtube
        )
    }

    @Test("AutomixPerformanceMode localization keys, thread counts, and preview labels match catalog")
    func performanceModeCatalogKeys() {
        #expect(AutomixPerformanceMode.efficient.titleLocalizationKey == "automix_mode_efficient")
        #expect(AutomixPerformanceMode.balanced.titleLocalizationKey == "automix_mode_balanced")
        #expect(AutomixPerformanceMode.performance.titleLocalizationKey == "automix_mode_performance")
        #expect(AutomixPerformanceMode.efficient.previewLabelKey == "automix_preview_perf_efficient")
        #expect(AutomixPerformanceMode.balanced.previewLabelKey == "automix_preview_perf_balanced")
        #expect(AutomixPerformanceMode.performance.previewLabelKey == "automix_preview_perf_performance")
        #expect(AutomixPerformanceMode.efficient.inferenceThreads == 1)
        #expect(AutomixPerformanceMode.balanced.inferenceThreads == 2)
        #expect(AutomixPerformanceMode.performance.inferenceThreads == 4)
        #expect(AutomixPerformanceMode.efficient.yieldsToPlayback == true)
        #expect(AutomixPerformanceMode.performance.yieldsToPlayback == false)
    }

    @Test("AutomixArtworkRevealMath smoothstep, blur fade-out, and preset envelopes stay strictly bounded")
    func artworkRevealAndPresetMath() {
        #expect(AutomixArtworkRevealMath.easedReveal(progress: 0.0) == 0.0)
        #expect(AutomixArtworkRevealMath.easedReveal(progress: 0.5) == 0.5)
        #expect(AutomixArtworkRevealMath.easedReveal(progress: 1.0) == 1.0)
        #expect(AutomixArtworkRevealMath.easedReveal(progress: .nan) == 0.0)

        // Blur is strictly 0 under Reduce Motion or past 82% reveal
        #expect(AutomixArtworkRevealMath.incomingBlurRadius(eased: 0.3, reduceMotion: true, maxRadius: 8.0) == 0.0)
        #expect(AutomixArtworkRevealMath.incomingBlurRadius(eased: 0.85, reduceMotion: false, maxRadius: 8.0) == 0.0)
        let earlyBlur = AutomixArtworkRevealMath.incomingBlurRadius(eased: 0.2, reduceMotion: false, maxRadius: 8.0)
        let midBlur = AutomixArtworkRevealMath.incomingBlurRadius(eased: 0.5, reduceMotion: false, maxRadius: 8.0)
        #expect(earlyBlur > midBlur && midBlur > 0.0)

        for preset in AutomixStylePreset.allCases {
            for step in 0...10 {
                let x = Double(step) / 10.0
                let env = AutomixArtworkRevealMath.styleEnvelopePair(preset: preset, x: x)
                #expect(env.outgoing >= 0.0 && env.outgoing <= 1.0)
                #expect(env.incoming >= 0.0 && env.incoming <= 1.0)

                let gains = AutomixArtworkRevealMath.audioCrossfadeGains(preset: preset, progress: x)
                #expect(gains.outgoing >= 0.0 && gains.outgoing <= 1.0)
                #expect(gains.incoming >= 0.0 && gains.incoming <= 1.0)
            }
            let startGains = AutomixArtworkRevealMath.audioCrossfadeGains(preset: preset, progress: 0.0)
            let endGains = AutomixArtworkRevealMath.audioCrossfadeGains(preset: preset, progress: 1.0)
            #expect(startGains.outgoing > 0.9)
            #expect(startGains.incoming < 0.05)
            #expect(endGains.outgoing < 0.05)
            #expect(endGains.incoming > 0.9)
        }
    }

    @Test("AutomixCamelotKey resolves standard pitch/mode strings and Camelot notation")
    func camelotKeyResolution() {
        #expect(AutomixCamelotKey.resolve("8A")?.code == "8A")
        #expect(AutomixCamelotKey.resolve("12b")?.code == "12B")
        #expect(AutomixCamelotKey.resolve("Am")?.code == "8A")
        #expect(AutomixCamelotKey.resolve("C major")?.code == "8B")
        #expect(AutomixCamelotKey.resolve("F#m")?.code == "11A")
        #expect(AutomixCamelotKey.resolve("Bb major")?.code == "6B")
        #expect(AutomixCamelotKey.resolve("") == nil)
        #expect(AutomixCamelotKey.resolve("13A") == nil)
    }

    @Test("MixTransitionViewModel builds deterministic 3-band waveforms, beat marks, and fader curves")
    func mixTransitionViewModelBuild() {
        let outSong = makeSong("out1", title: "Midnight Drive", duration: 220)
        let inSong = makeSong("in2", title: "Neon Horizon", duration: 205)
        let summary = AutomixUpcomingSummary(
            outgoingSongId: outSong.videoId,
            incomingSongId: inSong.videoId,
            incomingTitle: inSong.title,
            incomingArtist: inSong.artist,
            outgoingBpm: 124.0,
            incomingBpm: 126.0,
            outgoingMixOutSeconds: 206.0,
            incomingMixInSeconds: 6.0,
            crossfadeDurationSeconds: 8.0,
            style: .djBlend,
            preset: .clubBlend,
            isBeatMatched: true,
            bassSwap: true,
            filterSweep: false,
            loudnessGainOutDb: -0.5,
            loudnessGainInDb: 0.4,
            harmonicScore: 0.9,
            harmonicCompatible: true
        )

        let vm1 = MixTransitionViewModel.build(
            outgoingSong: outSong,
            incomingSong: inSong,
            outgoingDurationSeconds: 220,
            incomingDurationSeconds: 205,
            summary: summary,
            outgoingKey: "Am",
            incomingKey: "Em",
            analysing: false
        )
        let vm2 = MixTransitionViewModel.build(
            outgoingSong: outSong,
            incomingSong: inSong,
            outgoingDurationSeconds: 220,
            incomingDurationSeconds: 205,
            summary: summary,
            outgoingKey: "Am",
            incomingKey: "Em",
            analysing: false
        )

        #expect(vm1 == vm2)
        #expect(vm1.outgoing.waveLow.count == 72)
        #expect(vm1.incoming.waveMid.count == 72)
        #expect(vm1.fadeOut.count >= 24)
        #expect(vm1.fadeIn.count >= 24)
        #expect(vm1.beats >= 8)
        #expect(vm1.outEndSeconds > vm1.outStartSeconds)
        #expect(vm1.harmonicCompatible == true)
    }

    @Test("DualDeckMixState mixes outgoing and incoming buffers lock-free with soft ceiling and clean disarm")
    func dualDeckRealtimeMixing() {
        let dual = DualDeckMixState(minFrameCapacity: 4_096)
        dual.prepareForNewMix()

        let frameCount = 256
        let inDeckL = [Float](repeating: 0.4, count: frameCount)
        let inDeckR = [Float](repeating: -0.4, count: frameCount)
        let written = inDeckL.withUnsafeBufferPointer { lPtr in
            inDeckR.withUnsafeBufferPointer { rPtr in
                dual.secondaryRing.writePlanar(left: lPtr.baseAddress!, right: rPtr.baseAddress!, frameCount: frameCount)
            }
        }
        #expect(written == frameCount)

        dual.updateGains(outgoing: 0.5, incoming: 0.5, bassSwap: 0.0, filterSweep: 0.0, active: true)
        #expect(dual.isActive == true)

        var outL = [Float](repeating: 0.6, count: frameCount)
        var outR = [Float](repeating: 0.2, count: frameCount)
        outL.withUnsafeMutableBufferPointer { lPtr in
            outR.withUnsafeMutableBufferPointer { rPtr in
                dual.mixInPlace(leftOut: lPtr.baseAddress!, rightOut: rPtr.baseAddress!, frameCount: frameCount, sampleRate: 48_000)
            }
        }

        // Expected: L = 0.6 * 0.5 + 0.4 * 0.5 = 0.5; R = 0.2 * 0.5 + (-0.4) * 0.5 = -0.1
        #expect(abs(outL[frameCount - 1] - 0.5) < 0.01)
        #expect(abs(outR[frameCount - 1] - (-0.1)) < 0.01)
        #expect(dual.renderedMixedFrames == Int64(frameCount))

        dual.disarm()
        #expect(dual.isActive == false)
        #expect(dual.renderedMixedFrames == 0)
    }

    @Test("ReChordPlayerEngine blocks Automix under Pure Path, Music Video, and Listen Together party")
    @MainActor
    func runtimeGuardsAndScrubCancel() {
        let (engine, suite) = makeEngine()
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

        engine.settings.automixEnabled = true
        engine.settings.purePathBitPerfect = false
        #expect(engine.isAutomixCurrentlyAllowed == true)

        engine.setVideoDisplayActive(true)
        #expect(engine.isAutomixBlockedByVideo == true)
        #expect(engine.isAutomixCurrentlyAllowed == false)
        engine.setVideoDisplayActive(false)
        #expect(engine.isAutomixCurrentlyAllowed == true)

        engine.isInListenTogetherParty = true
        #expect(engine.isAutomixBlockedByParty == true)
        #expect(engine.isAutomixCurrentlyAllowed == false)
        engine.isInListenTogetherParty = false
        #expect(engine.isAutomixCurrentlyAllowed == true)

        engine.settings.purePathBitPerfect = true
        #expect(engine.isAutomixCurrentlyAllowed == false)
        engine.settings.purePathBitPerfect = false

        // Scrub cancellation clears active visual state and disarms secondary deck
        let s1 = makeSong("a1")
        let s2 = makeSong("b2")
        engine.automixVisualState = AutomixVisualState(
            generation: 1,
            outgoingSong: s1,
            incomingSong: s2,
            phase: .mixing,
            progress: 0.45,
            swapFraction: 0.5,
            stylePreset: .auto,
            outgoingBpm: 122,
            incomingBpm: 124,
            outgoingKey: "8A",
            incomingKey: "9A",
            crossfadeDurationSeconds: 8.0
        )
        engine.cancelAutomixVisualForScrub()
        #expect(engine.automixVisualState == nil)

        // Pending handoff offset is consumed strictly once for the matching incoming videoId
        engine.automixPendingStartOffsetSongId = s2.videoId
        engine.automixPendingStartOffsetSeconds = 7.25
        #expect(engine.consumePendingAutomixStartOffset(for: s2) == 7.25)
        #expect(engine.consumePendingAutomixStartOffset(for: s2) == 0.0)

        // Mismatched track clears any stale pending offset so aborted handoffs never leak into later tracks
        engine.automixPendingStartOffsetSongId = s2.videoId
        engine.automixPendingStartOffsetSeconds = 5.5
        #expect(engine.consumePendingAutomixStartOffset(for: s1) == 0.0)
        #expect(engine.consumePendingAutomixStartOffset(for: s2) == 0.0)
    }
}
