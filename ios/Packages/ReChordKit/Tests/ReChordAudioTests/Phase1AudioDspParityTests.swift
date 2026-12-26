// ReChordAudioTests — Phase 1 ReplayGain.smart, speaker loudness bypass, and flat-EQ balance activation tests.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Testing
@testable import ReChordAudio
@testable import ReChordCore

@Suite("Phase 1 — ReplayGain.smart, Speaker Loudness & EQ Balance Engine Routing")
struct Phase1AudioDspParityTests {

    @Test("ReplayGainMode.smart selects Album Gain in sequential album queue and Track Gain when shuffled or mixed")
    @MainActor
    func replayGainSmartContext() {
        let suite = "rechord.phase1.rgsmart.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        let engine = ReChordPlayerEngine(settings: settings)
        defer { engine.stop() }

        let a1 = Song(videoId: "a1", title: "Track 1", artist: "Artist", albumName: "Kind of Blue", replayGainTrackDb: -1.5, replayGainAlbumDb: -4.5)
        let a2 = Song(videoId: "a2", title: "Track 2", artist: "Artist", albumName: "Kind of Blue", replayGainTrackDb: -2.0, replayGainAlbumDb: -4.5)
        let b1 = Song(videoId: "b1", title: "Track 3", artist: "Other", albumName: "Different Album", replayGainTrackDb: -3.0, replayGainAlbumDb: -6.0)

        settings.purePathBitPerfect = false
        settings.replayGainPreventClipping = false
        settings.replayGainPreampDb = 0
        settings.replayGainMode = .smart

        // Sequential album queue -> Album Gain (-4.5 dB)
        engine.playCollection([a1, a2], startIndex: 0, shuffle: false)
        engine.syncDspSettings()
        #expect(engine.activeLoudnessSource == "ReplayGain Album")
        #expect(engine.activeLoudnessGainDb == -4.5)

        // Shuffled album queue -> Track Gain (-1.5 dB)
        engine.playCollection([a1, a2], startIndex: 0, shuffle: true)
        engine.syncDspSettings()
        #expect(engine.activeLoudnessSource == "ReplayGain Track")
        #expect(engine.activeLoudnessGainDb == -1.5 || engine.activeLoudnessGainDb == -2.0)

        // Mixed-album sequential queue (a1 next to b1) -> Track Gain (-1.5 dB)
        engine.playCollection([a1, b1], startIndex: 0, shuffle: false)
        engine.syncDspSettings()
        #expect(engine.activeLoudnessSource == "ReplayGain Track")
        #expect(engine.activeLoudnessGainDb == -1.5)
    }

    @Test("Flat EQ curve with non-zero eqBalance still engages realtime stereo balance processing")
    @MainActor
    func flatCurveBalanceStillRuns() {
        let suite = "rechord.phase1.eqbal.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        let engine = ReChordPlayerEngine(settings: settings)
        defer { engine.stop() }

        settings.purePathBitPerfect = false
        settings.eqEnabled = true
        settings.eqMode = .manual
        settings.eqBandsDb = EqualizerPreset.flat.bandsDb
        settings.eqPreampDb = 0
        settings.eqBalance = 1.0 // hard right -> Left should be muted
        engine.syncDspSettings()

        var left = [Float](repeating: 0.5, count: 64)
        var right = [Float](repeating: 0.5, count: 64)
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                engine.renderState.eq.processPlanar(left: l.baseAddress!, right: r.baseAddress!, frameCount: 64)
            }
        }
        let maxL = left.reduce(0) { max($0, abs($1)) }
        let maxR = right.reduce(0) { max($0, abs($1)) }
        #expect(maxL < 1e-6)
        #expect(abs(maxR - 0.5) < 0.01)
    }

    @Test("activeSpeedPitchStatusLabel unifies 1.0x across CoreAudio and remote transport and syncs applyPlaybackTuning")
    @MainActor
    func unifiedSpeedPitchStatusLabel() {
        let suite = "rechord.phase2.speed.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        let engine = ReChordPlayerEngine(settings: settings)
        defer { engine.stop() }

        settings.purePathBitPerfect = false
        engine.activeFormat = PlaybackAudioFormat(
            codecName: "AAC",
            sourceSampleRateHz: 48_000,
            outputSampleRateHz: 48_000,
            routeKind: .wiredHeadphones
        )
        engine.usingRemoteTransport = true
        #expect(engine.activeSpeedPitchStatusLabel == "1.0×")

        settings.playbackSpeed = 1.25
        engine.applyPlaybackTuning()
        #expect(engine.activeSpeedPitchStatusLabel == "1.25×")
        #expect(abs(engine.remotePlayer.desiredPlaybackRate - 1.25) < 0.001)

        settings.purePathBitPerfect = true
        engine.applyOutputRoutingSettings()
        #expect(engine.activeSpeedPitchStatusLabel == "Bypassed")
    }
}
