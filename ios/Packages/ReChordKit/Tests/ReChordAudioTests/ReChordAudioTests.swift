import AVFAudio
import Foundation
import Testing
@testable import ReChordAudio
@testable import ReChordCore

@Suite("ReChordAudio Transport & Lock-Free Render State")
struct ReChordAudioTests {

    @Test("PlaybackClock clamps progress cleanly between 0 and 1")
    @MainActor
    func playbackClockProgress() {
        let clock = PlaybackClock()
        #expect(clock.progress == 0)

        clock.reset(duration: 200)
        clock.currentTime = 50
        #expect(abs(clock.progress - 0.25) < 1e-6)

        clock.currentTime = 999
        #expect(clock.progress == 1.0)
    }

    @Test("Lock-free PlaybackRenderState renders silence when paused and advances frames when playing")
    func renderStateLifecycle() throws {
        let state = PlaybackRenderState(sampleRate: 48_000)
        let gen = state.configureTrack(sampleRate: 48_000, startFrame: 0, totalFrames: 1024)
        #expect(gen == 1)

        let frames = 512
        let srcL = Array(repeating: Float(0.25), count: frames)
        let srcR = Array(repeating: Float(-0.25), count: frames)
        _ = try srcL.withUnsafeBufferPointer { lPtr in
            try srcR.withUnsafeBufferPointer { rPtr in
                let lBase = try #require(lPtr.baseAddress)
                let rBase = try #require(rPtr.baseAddress)
                return state.ring.writePlanar(left: lBase, right: rBase, frameCount: frames)
            }
        }

        var outL = Array(repeating: Float(1), count: frames)
        var outR = Array(repeating: Float(1), count: frames)

        try outL.withUnsafeMutableBufferPointer { lPtr in
            try outR.withUnsafeMutableBufferPointer { rPtr in
                let lBase = try #require(lPtr.baseAddress)
                let rBase = try #require(rPtr.baseAddress)
                state.render(frameCount: frames, leftOut: lBase, rightOut: rBase)
            }
        }
        #expect(outL.allSatisfy { $0 == 0 })
        #expect(state.ring.availableReadFrames == frames)

        state.setPlaying(true)
        try outL.withUnsafeMutableBufferPointer { lPtr in
            try outR.withUnsafeMutableBufferPointer { rPtr in
                let lBase = try #require(lPtr.baseAddress)
                let rBase = try #require(rPtr.baseAddress)
                state.render(frameCount: frames, leftOut: lBase, rightOut: rBase)
            }
        }
        #expect(abs(outL[0] - 0.25) < 1e-5)
        #expect(abs(outR[0] - (-0.25)) < 1e-5)
        let snap = state.playbackSnapshot()
        #expect(snap.isPlaying)
        #expect(!snap.reachedEnd)
        #expect(abs(snap.seconds - (512.0 / 48_000.0)) < 1e-6)

        state.markEOF(generation: gen)
        try outL.withUnsafeMutableBufferPointer { lPtr in
            try outR.withUnsafeMutableBufferPointer { rPtr in
                let lBase = try #require(lPtr.baseAddress)
                let rBase = try #require(rPtr.baseAddress)
                state.render(frameCount: frames, leftOut: lBase, rightOut: rBase)
            }
        }
        #expect(state.playbackSnapshot().reachedEnd)
    }

    @Test("ReChordPlayerEngine updates queue and Pure Path bypasses active EQ in fidelity assessment")
    @MainActor
    func playerEngineQueueAndPurePath() {
        let suiteName = "rechord.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        settings.applyPreset(.bassBoost)
        let engine = ReChordPlayerEngine(settings: settings)
        #expect(engine.fidelityAssessment.activeEffects.contains("12-Band Equalizer"))

        settings.purePathBitPerfect = true
        engine.syncDspSettings()
        #expect(engine.fidelityAssessment.effectsBypassed)
        #expect(engine.fidelityAssessment.activeEffects.isEmpty)

        let s1 = Song(videoId: "t1", title: "One", artist: "A")
        let s2 = Song(videoId: "t2", title: "Two", artist: "B")
        engine.playCollection([s1, s2], startIndex: 0)
        #expect(engine.queue.items.count == 2)
        #expect(engine.currentSong?.videoId == "t1")
        #expect(engine.lastError != nil)

        engine.cycleRepeatMode()
        #expect(engine.queue.repeatMode == .all)
    }

    @Test("AudioTrackDecoder adaptive sleep cuts paused & active wakeups while preserving bit-perfect headroom")
    func decoderAdaptivePowerSleep() {
        // Paused: sleeps 150 ms (~95% fewer wakeups than 8 ms polling, well under 384 kHz ring duration)
        let pausedSleep = AudioTrackDecoder.idleSleepInterval(isPlaying: false, bufferedFrames: 100_000, sampleRate: 48_000)
        #expect(pausedSleep >= 0.14 && pausedSleep <= 0.20)

        // Playing at 48 kHz with ~2s buffered: caps at 60 ms
        let active48k = AudioTrackDecoder.idleSleepInterval(isPlaying: true, bufferedFrames: 96_000, sampleRate: 48_000)
        #expect(abs(active48k - 0.060) < 1e-6)

        // Playing at 384 kHz with low buffer (16k frames = ~41 ms): tightens near 12 ms floor to prevent underrun
        let active384kLow = AudioTrackDecoder.idleSleepInterval(isPlaying: true, bufferedFrames: 16_000, sampleRate: 384_000)
        #expect(active384kLow >= 0.012 && active384kLow <= 0.020)
    }

    @Test("ReChordPlayerEngine suspends audio hardware after idle pause grace window and detaches video off-screen")
    @MainActor
    func playerEngineIdleHardwareReleaseAndLazyVideo() async throws {
        let suiteName = "rechord.power.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        let engine = ReChordPlayerEngine(settings: settings)
        engine.idleHardwareReleaseDelay = .milliseconds(40)

        #expect(!engine.isAudioHardwareSuspendedForIdle)
        engine.pause()
        try await Task.sleep(for: .milliseconds(120))
        #expect(engine.isAudioHardwareSuspendedForIdle)

        // Lazy video must stay nil until explicitly requested while foregrounded
        engine.setVideoDisplayActive(false)
        #expect(engine.activeVideoPlayer == nil)
        engine.setAppForeground(false)
        #expect(!engine.isAppForeground)
        engine.setAppForeground(true)
        #expect(engine.isAppForeground)
    }

    @Test("Sleep timer presets, end-of-track stop, clearQueue, and RemoteAudioSource videoHeaders behave cleanly")
    @MainActor
    func sleepTimerClearQueueAndVideoHeaders() throws {
        let suiteName = "rechord.sleep.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        let engine = ReChordPlayerEngine(settings: settings)

        let s1 = Song(videoId: "q1", title: "First", artist: "Artist")
        let s2 = Song(videoId: "q2", title: "Second", artist: "Artist")
        let s3 = Song(videoId: "q3", title: "Third", artist: "Artist")
        engine.playCollection([s1, s2, s3], startIndex: 0)
        #expect(engine.queue.items.count == 3)

        engine.setSleepTimer(.minutes(15))
        #expect(engine.isSleepTimerActive)
        #expect(engine.sleepTimerRemainingSeconds > 800)
        #expect(engine.sleepTimerStatusLabel != nil)

        engine.setSleepTimer(.endOfTrack)
        #expect(engine.sleepTimerEndOfTrack)
        #expect(engine.sleepTimerStatusLabel == "End of track")

        // Automatic advance when sleepTimerEndOfTrack is set must pause instead of advancing
        engine.skipNext(manual: false)
        #expect(!engine.sleepTimerEndOfTrack)
        #expect(engine.currentSong?.videoId == "q1")
        #expect(!engine.isPlaying)

        engine.cancelSleepTimer()
        #expect(!engine.isSleepTimerActive)
        #expect(engine.sleepTimerStatusLabel == nil)

        engine.clearQueue()
        #expect(engine.queue.items.count == 1)
        #expect(engine.queue.currentSong?.videoId == "q1")

        let url = try #require(URL(string: "https://example.com/master.m3u8"))
        let source = RemoteAudioSource(
            url: url,
            videoURL: url,
            videoHeaders: ["User-Agent": "TestAgent"]
        )
        #expect(source.videoHeaders?["User-Agent"] == "TestAgent")
        #expect(source.videoURL == url)
    }

    @Test("Custom sleep timer clamps range, fade-out pauses cleanly, and AudioSessionSupervisor activates off main thread")
    @MainActor
    func customSleepTimerFadeAndAsyncSession() async {
        let suiteName = "rechord.asyncsession.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        settings.sleepTimerFadeOut = true
        let engine = ReChordPlayerEngine(settings: settings)
        engine.sleepTimerFadeDuration = .milliseconds(40)

        engine.setSleepTimer(.minutes(999))
        #expect(engine.sleepTimerRemainingSeconds == 720 * 60)

        engine.setSleepTimer(.minutes(25))
        #expect(engine.sleepTimerRemainingSeconds == 25 * 60)

        await engine.finishSleepTimerPlayback()
        #expect(!engine.isPlaying)

        let supervisor = AudioSessionSupervisor()
        let snapshot = await supervisor.activateAsync(preferredSampleRateHz: 96_000, matchNativeRate: false)
        #expect(snapshot.hardwareSampleRateHz > 0)
        #expect(snapshot.outputChannels >= 1)
        supervisor.deactivate()
    }
}
