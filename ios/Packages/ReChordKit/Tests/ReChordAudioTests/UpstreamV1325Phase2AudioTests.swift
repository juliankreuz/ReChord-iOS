// ReChordAudioTests — Phase 2 tests for Speed/Pitch/Concert Tuning engine wiring,
// Pure Path bypass, RemoteStreamPlayer paused rate guard, and Automix #140 re-anchoring & seek re-arm.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Testing
@testable import ReChordAudio
@testable import ReChordCore
@testable import ReChordDSP

@Suite("Phase 2 — Speed/Pitch Engine & Automix #140 Runtime")
struct UpstreamV1325Phase2AudioTests {

    @MainActor
    private func makeEngine() -> (ReChordPlayerEngine, String) {
        let suite = "rechord.audio.v1325.p2.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        let settings = AppSettings(defaults: defaults)
        let engine = ReChordPlayerEngine(settings: settings, deferAudioSetup: true)
        return (engine, suite)
    }

    private func makeSong(_ id: String, duration: Double = 200) -> Song {
        Song(
            videoId: id,
            title: "Track \(id)",
            artist: "Artist",
            durationSeconds: duration,
            sourceKind: .youtube
        )
    }

    @Test("Speed, Pitch, and Concert Tuning deduct fidelity on CoreAudio and bypass cleanly under Pure Path")
    @MainActor
    func speedPitchAndPurePathBypass() {
        let (engine, suite) = makeEngine()
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

        engine.usingRemoteTransport = false
        // Disable Auto Pure Path first so USB DAC route runs normal DSP path before testing bypass
        engine.settings.usbDacAutoPurePath = false
        engine.settings.purePathBitPerfect = false
        engine.activeFormat = PlaybackAudioFormat(
            codecName: "FLAC",
            sourceSampleRateHz: 48_000,
            outputSampleRateHz: 48_000,
            sourceBitDepth: 24,
            outputBitDepth: 32,
            routeKind: .usbDAC,
            outputPortName: "USB DAC",
            systemOutputVolume: 1.0
        )

        // Enable 1.25x speed + A4=432 Hz concert tuning
        engine.settings.playbackSpeed = 1.25
        engine.settings.concertTuning = .a4_432
        engine.applyPlaybackTuning()

        #expect(abs(engine.effectivePlaybackSpeed - 1.25) < 0.001)
        #expect(abs(engine.effectivePlaybackPitchCents - ConcertTuning.a4_432.pitchCents) < 0.01)
        #expect(engine.isEffectiveSpeedPitchActive == true)
        #expect(engine.fidelityAssessment.activeEffects.contains("Speed & Pitch"))
        #expect(engine.fidelityAssessment.deductions.contains { $0.label == "Speed & Pitch" && $0.points == 8 })
        #expect(engine.remotePlayer.desiredPlaybackRate == 1.25)

        // Engage manual Pure Path -> effective speed resets to 1.0x, pitch to 0 cents, fidelity clears deduction
        engine.settings.purePathBitPerfect = true
        engine.applyOutputRoutingSettings()

        #expect(engine.effectivePlaybackSpeed == 1.0)
        #expect(engine.effectivePlaybackPitchCents == 0.0)
        #expect(engine.isEffectiveSpeedPitchActive == false)
        #expect(engine.remotePlayer.desiredPlaybackRate == 1.0)
        #expect(!engine.fidelityAssessment.activeEffects.contains("Speed & Pitch"))
        #expect(engine.fidelityAssessment.deductions.isEmpty)
        #expect(engine.fidelityAssessment.score == 100)
        #expect(engine.activeSpeedPitchStatusLabel == "Bypassed")

        // Engage Auto Pure Path on USB DAC (with manual toggle off) -> also bypasses Speed & Pitch cleanly
        engine.settings.purePathBitPerfect = false
        engine.settings.usbDacAutoPurePath = true
        engine.applyOutputRoutingSettings()

        #expect(engine.isEffectivePurePathActive == true)
        #expect(engine.effectivePlaybackSpeed == 1.0)
        #expect(engine.effectivePlaybackPitchCents == 0.0)
        #expect(engine.isEffectiveSpeedPitchActive == false)
        #expect(engine.fidelityAssessment.score == 100)
        #expect(engine.activeSpeedPitchStatusLabel == "Bypassed")
    }

    @Test("Remote transport deducts Speed & Pitch only when playback speed is modified")
    @MainActor
    func remoteTransportSpeedFidelity() {
        let (engine, suite) = makeEngine()
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

        engine.usingRemoteTransport = true
        engine.activeFormat = PlaybackAudioFormat(
            codecName: "AAC",
            sourceSampleRateHz: 48_000,
            outputSampleRateHz: 48_000,
            routeKind: .wiredHeadphones
        )

        // Pitch-only change on AVPlayer remote transport cannot shift pitch -> no false deduction
        engine.settings.playbackSpeed = 1.0
        engine.settings.playbackPitchSemitones = 3.0
        engine.applyPlaybackTuning()
        #expect(engine.isEffectiveSpeedPitchActive == false)
        #expect(!engine.fidelityAssessment.activeEffects.contains("Speed & Pitch"))

        // Speed change on AVPlayer remote transport IS active -> honestly reports deduction
        engine.settings.playbackSpeed = 1.5
        engine.applyPlaybackTuning()
        #expect(engine.isEffectiveSpeedPitchActive == true)
        #expect(engine.fidelityAssessment.activeEffects.contains("Speed & Pitch"))
        #expect(engine.fidelityAssessment.effectsBypassed == false)
        #expect(engine.remotePlayer.desiredPlaybackRate == 1.5)
    }

    @Test("Flat 20-band PEQ profile bypasses both C++ PeakLimiter and Equalizer fidelity deduction")
    @MainActor
    func flatPeqNoFidelityDeduction() {
        let (engine, suite) = makeEngine()
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

        engine.usingRemoteTransport = false
        let flatProfile = PeqProfile(
            id: "flat-peq",
            name: "Flat",
            preampDb: 0,
            bands: [ParametricBand(kind: .bell, frequencyHz: 1_000, gainDb: 0, q: 1.0)]
        )
        engine.settings.importPeqProfiles([flatProfile])
        engine.settings.eqEnabled = true
        engine.settings.eqMode = .parametric
        engine.syncDspSettings()
        #expect(!engine.fidelityAssessment.activeEffects.contains("Parametric EQ"))

        // Bit-exact passthrough check: a hot 0.995 sample must pass unmodified when curve is flat
        var l: [Float] = [0.995, -0.995]
        var r: [Float] = [0.995, -0.995]
        l.withUnsafeMutableBufferPointer { lp in
            r.withUnsafeMutableBufferPointer { rp in
                engine.renderState.eq.processPlanar(left: lp.baseAddress!, right: rp.baseAddress!, frameCount: 2)
            }
        }
        #expect(l == [0.995, -0.995])
        #expect(r == [0.995, -0.995])

        // Activate a non-flat PEQ profile -> EQ deduction appears
        let activeProfile = PeqProfile(
            id: "warm-peq",
            name: "Warm",
            preampDb: -3,
            bands: [ParametricBand(kind: .lowShelf, frequencyHz: 105, gainDb: 4, q: 0.71)]
        )
        engine.settings.importPeqProfiles([activeProfile])
        engine.syncDspSettings()
        #expect(engine.fidelityAssessment.activeEffects.contains("Parametric EQ"))
    }

    @Test("RemoteStreamPlayer.setPlaybackSpeed clamps bounds and never auto-starts an attached paused AVPlayer")
    @MainActor
    func remoteStreamPlayerPausedSpeedGuard() {
        let remote = RemoteStreamPlayer()
        defer { remote.stop() }

        remote.setPlaybackSpeed(3.5)
        #expect(remote.desiredPlaybackRate == PlaybackTuning.speedMax)

        remote.setPlaybackSpeed(0.1)
        #expect(remote.desiredPlaybackRate == PlaybackTuning.speedMin)

        remote.setPlaybackSpeed(.nan)
        #expect(remote.desiredPlaybackRate == PlaybackTuning.speedDefault)

        // Attach a paused AVPlayer and mutate speed -> defaultRate updates, rate stays 0 (never auto-starts)
        let dummySource = RemoteAudioSource(url: URL(fileURLWithPath: "/dev/null"))
        remote.load(source: dummySource, autoPlay: false)
        #expect(remote.audioPlayer != nil)
        remote.setPlaybackSpeed(1.35)
        #expect(remote.desiredPlaybackRate == 1.35)
        #expect(remote.audioPlayer?.defaultRate == 1.35)
        #expect(remote.audioPlayer?.rate == 0)
    }

    @Test("Automix #140 re-anchors late cue, latches monotonic ramp, and re-arms cleanly on seek")
    @MainActor
    func automixLateReanchorAndSeekRearm() {
        let (engine, suite) = makeEngine()
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

        let s1 = makeSong("track-a", duration: 200)
        let s2 = makeSong("track-b", duration: 210)
        engine.queue = QueueEngine.startContext(songs: [s1, s2], startIndex: 0)
        engine.clock.duration = 200
        engine.settings.automixEnabled = true
        engine.settings.purePathBitPerfect = false

        // Plan has early mixOut at 180..186s; suppose user / late plan arrives at 195s (5s left >= 2.5s)
        engine.automixActivePlan = AutoMixPlan(
            outgoingBpm: 120,
            incomingBpm: 120,
            outgoingMixOutSeconds: 180,
            incomingMixInSeconds: 0,
            crossfadeDurationSeconds: 6,
            tempoMatchRatio: 1.0,
            isBeatMatched: true,
            transitionStyle: .djBlend
        )

        // First tick at 195s -> re-anchors window to [195, 200] (5s fade) and latches it
        engine.updateAutomixClockTick(currentTime: 195.0, duration: 200.0)
        #expect(engine.automixActiveWindow?.reanchored == true)
        #expect(engine.automixActiveWindow?.startSeconds == 195.0)
        #expect(engine.automixActiveWindow?.endSeconds == 200.0)
        #expect(engine.automixLiveStatus != nil)
        let progress1 = engine.automixLiveStatus?.progress ?? -1
        #expect(progress1 < 0.05)

        // Second tick at 197.5s -> latched window advances progress cleanly to ~0.50 (NOT pinned at 0!)
        engine.updateAutomixClockTick(currentTime: 197.5, duration: 200.0)
        let progress2 = engine.automixLiveStatus?.progress ?? -1
        #expect(progress2 > 0.45 && progress2 < 0.55)

        // Record arm failures and verify bounded retry exhaustion
        engine.recordAutomixArmFailure(pairKey: "track-a->track-b", now: 100)
        #expect(engine.canAttemptAutomixArm(pairKey: "track-a->track-b", now: 101) == false)
        #expect(engine.canAttemptAutomixArm(pairKey: "track-a->track-b", now: 104) == true)
        engine.recordAutomixArmFailure(pairKey: "track-a->track-b", now: 104)
        #expect(engine.canAttemptAutomixArm(pairKey: "track-a->track-b", now: 200) == false)

        // Seeking backward clears latched window, clears live status, resets retries, and restores unity gain
        engine.automixTransitionTriggeredForSongId = s1.id
        engine.seek(to: 60.0)
        #expect(engine.automixActiveWindow == nil)
        #expect(engine.automixLiveStatus == nil)
        #expect(engine.automixTransitionTriggeredForSongId == nil)
        #expect(engine.canAttemptAutomixArm(pairKey: "track-a->track-b", now: 100) == true)
        #expect(engine.currentAppOutputGain == 1.0)
    }
}
