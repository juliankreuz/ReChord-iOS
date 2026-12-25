import AVFAudio
import AVFoundation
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
        for _ in 0..<50 where !engine.isAudioHardwareSuspendedForIdle {
            try await Task.sleep(for: .milliseconds(20))
        }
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

    @Test("ReChordPlayerEngine preserves bitrate and Dolby Atmos across route snapshots and supports CoreAudio lossless codecs")
    @MainActor
    func routeSnapshotPreservationAndProgressiveCodecSupport() throws {
        let suiteName = "rechord.route.preserve.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        let engine = ReChordPlayerEngine(settings: settings)
        engine.activeFormat = PlaybackAudioFormat(
            codecName: "E-AC-3",
            sourceSampleRateHz: 48_000,
            sourceBitDepth: 16,
            bitrateKbps: 768,
            isDolbyAtmos: true
        )
        engine.updateActiveRouteSnapshot()
        #expect(engine.activeFormat.codecName == "E-AC-3")
        #expect(engine.activeFormat.bitrateKbps == 768)
        #expect(engine.activeFormat.isDolbyAtmos == true)
        #expect(engine.activeFormat.qualityTier(isUpgrading: false) == .dolbyAtmos)

        // CoreAudio progressive streaming supports real lossless codecs only
        #expect(ProgressiveLosslessStream.supportsCoreAudioStreaming(codecName: "FLAC"))
        #expect(ProgressiveLosslessStream.supportsCoreAudioStreaming(codecName: "ALAC"))
        #expect(ProgressiveLosslessStream.supportsCoreAudioStreaming(codecName: "WAV"))
        #expect(ProgressiveLosslessStream.supportsCoreAudioStreaming(codecName: "AIFF"))
        #expect(!ProgressiveLosslessStream.supportsCoreAudioStreaming(codecName: "AAC"))
        #expect(!ProgressiveLosslessStream.supportsCoreAudioStreaming(codecName: "MP3"))
        #expect(!ProgressiveLosslessStream.supportsCoreAudioStreaming(codecName: "OPUS"))

        // Real CoreAudio decode smoke test on a generated 24-bit / 48 kHz WAV file
        let tempWav = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord_coreaudio_smoke_\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: tempWav) }

        let sampleRate = 48_000.0
        let channels: AVAudioChannelCount = 2
        let frameCount: AVAudioFrameCount = 1024
        let outSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 24,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let audioFile = try AVAudioFile(forWriting: tempWav, settings: outSettings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let writeFormat = try #require(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: channels))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: writeFormat, frameCapacity: frameCount))
        buffer.frameLength = frameCount
        if let ch0 = buffer.floatChannelData?[0], let ch1 = buffer.floatChannelData?[1] {
            for i in 0..<Int(frameCount) {
                let v = Float(sin(2.0 * .pi * 440.0 * Double(i) / sampleRate) * 0.25)
                ch0[i] = v
                ch1[i] = v
            }
        }
        try audioFile.write(from: buffer)

        let probed = StreamFormatProbe.probe(fileURL: tempWav)
        #expect(probed?.codecName == "WAV")
        #expect(probed?.isLossless == true)
        #expect(probed?.sampleRateHz == 48_000)
        #expect(probed?.bitDepth == 24)
    }

    @Test("AVAudioSourceNode render block executes off main thread without Swift 6 actor queue trap")
    func sourceNodeRendersOffMainThread() async throws {
        let format = try #require(
            AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: false)
        )
        let renderState = PlaybackRenderState(sampleRate: 48_000)
        _ = renderState.configureTrack(sampleRate: 48_000, startFrame: 0, totalFrames: 4_800)
        let tone = [Float](repeating: 0.25, count: 1024)
        tone.withUnsafeBufferPointer { ptr in
            if let base = ptr.baseAddress {
                _ = renderState.ring.writePlanar(left: base, right: base, frameCount: 1024)
            }
        }
        renderState.setPlaying(true)

        let renderedSample = try await Task.detached(priority: .userInitiated) { () -> Float in
            let engine = AVAudioEngine()
            let node = ReChordPlayerEngine.makeSourceNode(format: format, renderState: renderState)
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, format: format)
            try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)
            try engine.start()
            defer { engine.stop() }

            let outBuffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512))
            let status = try engine.renderOffline(512, to: outBuffer)
            #expect(status == .success)
            return outBuffer.floatChannelData?[0][0] ?? 0
        }.value

        #expect(abs(renderedSample - 0.25) < 0.05)
        let snap = renderState.playbackSnapshot()
        #expect(snap.seconds > 0)
    }

    @Test("RemoteStreamPlayer KVO and seek completion helpers execute off main thread without Swift 6 queue trap")
    func remoteStreamPlayerCallbacksOffMainThread() async throws {
        // Exercise nonisolated AVPlayerItem KVO + AVPlayer.seek completion off the main thread
        let tempWav = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord_kvo_seek_\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: tempWav) }

        let sampleRate = 48_000.0
        let outSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let audioFile = try AVAudioFile(forWriting: tempWav, settings: outSettings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let writeFormat = try #require(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: writeFormat, frameCapacity: 4_800))
        buffer.frameLength = 4_800
        try audioFile.write(from: buffer)

        let seekCompleted = await Task.detached(priority: .userInitiated) { () -> Bool in
            let item = AVPlayerItem(url: tempWav)
            let obs = RemoteStreamPlayer.observeItemStatus(item) { _, _ in }
            defer { obs.invalidate() }

            let player = AVPlayer(playerItem: item)
            return await withCheckedContinuation { continuation in
                RemoteStreamPlayer.seekPlayer(player, to: CMTime(seconds: 0.05, preferredTimescale: 600)) { finished in
                    continuation.resume(returning: finished)
                }
            }
        }.value

        // On headless macOS / SwiftPM, seek completes cleanly without crashing on actor isolation
        _ = seekCompleted
    }

    @Test("Track switch cancels previous resolve and pause during buffering prevents late playback start")
    @MainActor
    func trackSwitchAndPauseWhileBufferingDoNotStickPlaying() async throws {
        let suiteName = "rechord.audio.switch.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        let engine = ReChordPlayerEngine(settings: settings)
        let track1 = Song(videoId: "trk1", title: "Track 1", artist: "Artist A", durationSeconds: 180, sourceKind: .youtube)
        let track2 = Song(videoId: "trk2", title: "Track 2", artist: "Artist B", durationSeconds: 200, sourceKind: .youtube)

        var resolvedIds: [String] = []
        engine.remoteStreamResolver = { song in
            resolvedIds.append(song.videoId)
            try await Task.sleep(for: .milliseconds(250))
            return RemoteAudioSource(
                url: URL(string: "https://example.invalid/\(song.videoId).m4a")!,
                codecName: "AAC",
                bitrateKbps: 128,
                sourceKind: .youtube,
                sourceName: "YouTube Music"
            )
        }

        // Start track 1 -> immediately enters buffering with wantsPlayback = true, isPlaying = false
        engine.playCollection([track1, track2], startIndex: 0)
        #expect(engine.currentSong?.videoId == "trk1")
        #expect(engine.isBuffering == true)
        #expect(engine.wantsPlayback == true)
        #expect(engine.isPlaying == false)

        // Switch to track 2 mid-buffer -> still cleanly buffering track 2, never stuck playing track 1
        engine.skipNext(manual: true)
        #expect(engine.currentSong?.videoId == "trk2")
        #expect(engine.isBuffering == true)
        #expect(engine.wantsPlayback == true)
        #expect(engine.isPlaying == false)

        // Pause while buffering (via togglePlayPause) must cancel buffering & clear wantsPlayback
        engine.togglePlayPause()
        #expect(engine.wantsPlayback == false)
        #expect(engine.isBuffering == false)
        #expect(engine.isPlaying == false)

        // Wait past resolver sleep duration to prove cancelled resolve never flips isPlaying back to true
        try await Task.sleep(for: .milliseconds(320))
        #expect(engine.isPlaying == false)
        #expect(engine.wantsPlayback == false)
        #expect(resolvedIds.contains("trk1"))
    }

    @Test("skipNext at end of queue invokes music-only autoplayRefillProvider and appends autoplay tier tracks")
    @MainActor
    func skipNextEndOfQueueTriggersMusicAutoplayRefill() async throws {
        let suiteName = "rechord.audio.autoplay.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        settings.dontRepeatSongs = false
        let engine = ReChordPlayerEngine(settings: settings)
        let seed = Song(videoId: "seed1", title: "Seed Song", artist: "Seed Artist", durationSeconds: 180, sourceKind: .youtube)
        let refill = Song(videoId: "auto1", title: "Autoplay Song", artist: "Other Artist", durationSeconds: 210, isVideo: false, sourceKind: .youtube)

        var refillCalledWithSeed: String?
        engine.autoplayRefillProvider = { seedSong, _ in
            refillCalledWithSeed = seedSong.videoId
            return [refill]
        }
        engine.remoteStreamResolver = { song in
            // Keep resolver pending so we don't try to open a live network URL in unit tests
            try await Task.sleep(for: .seconds(5))
            return RemoteAudioSource(url: URL(string: "https://example.invalid/\(song.videoId).m4a")!)
        }

        engine.playCollection([seed], startIndex: 0)
        engine.skipNext(manual: true)

        try await Task.sleep(for: .milliseconds(80))
        #expect(refillCalledWithSeed == "seed1")
        #expect(engine.queue.items.count == 2)
        #expect(engine.queue.items[1].videoId == "auto1")
        #expect(engine.queue.items[1].queueTier == .autoplay)
        #expect(engine.currentSong?.videoId == "auto1")

        engine.stop()
    }
}
