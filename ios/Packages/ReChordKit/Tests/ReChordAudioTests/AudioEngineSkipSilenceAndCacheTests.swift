// ReChordAudioTests — Unit tests for Stage 1 (Priority 1A) & Stage 2 (Priority 1B) audio features.
// Covers SkipSilenceProcessor (leading/mid-track trimming, short-rest preservation, micro-fades,
// mono-alias safety), SkipSilenceTimelineSync (non-premature clock advancement), StreamAudioCache
// (store/hit, WebM flag, lossless preservation, LRU eviction, orphan cleanup), and ReChordPlayerEngine
// (syncDspSettings, playResetsShuffle, continueNextAlbum).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Synchronization
import Testing
@testable import ReChordAudio
@testable import ReChordCore

@Suite("Priority 1A/1B Audio Engine, Skip Silence & Stream Cache Tests")
struct Priority1AAudioTests {

    // MARK: - SkipSilenceProcessor

    @Test("SkipSilenceProcessor trims leading silence (>125ms) and preserves audible audio with fade-in")
    func skipSilenceTrimsLeadingSilence() {
        var processor = SkipSilenceProcessor()
        let sr = 48_000.0
        // 500 ms silence (24,000 frames) + 100 ms loud tone (4,800 frames)
        let silenceFrames = 24_000
        let audioFrames = 4_800
        let total = silenceFrames + audioFrames
        var left = [Float](repeating: 0, count: total)
        var right = [Float](repeating: 0, count: total)
        for i in silenceFrames..<total {
            left[i] = 0.5
            right[i] = 0.5
        }

        let result = left.withUnsafeMutableBufferPointer { lBuf in
            right.withUnsafeMutableBufferPointer { rBuf in
                processor.processInPlace(
                    left: lBuf.baseAddress!,
                    right: rBuf.baseAddress!,
                    frameCount: total,
                    sampleRate: sr,
                    enabled: true
                )
            }
        }

        // Leading grace is 125 ms (6,000 frames), so ~18,000 frames must be skipped.
        #expect(result.skippedFrames > 14_000)
        #expect(result.emittedFrames + result.skippedFrames == total)
        #expect(result.emittedFrames >= audioFrames)

        // First audible sample after skip should be faded in from 0 (click-free raised cosine).
        let firstAudibleIdx = result.emittedFrames - audioFrames
        #expect(abs(left[firstAudibleIdx]) < 0.01)
        // Steady-state tone after 10ms fade-in (480 frames) should be full 0.5 amplitude.
        #expect(abs(left[result.emittedFrames - 1] - 0.5) < 0.001)
    }

    @Test("SkipSilenceProcessor preserves short mid-track musical rests (<250ms) and skips long pauses (>250ms)")
    func skipSilencePreservesShortRestAndSkipsLongPause() {
        let sr = 48_000.0
        let audioLen = 4_800 // 100 ms

        // 1) Short 150 ms rest (7,200 frames < 250 ms = 12,000 frames) must NOT be skipped.
        do {
            var processor = SkipSilenceProcessor()
            let shortRest = 7_200
            let total = audioLen + shortRest + audioLen
            var left = [Float](repeating: 0, count: total)
            var right = [Float](repeating: 0, count: total)
            for i in 0..<audioLen { left[i] = 0.4; right[i] = 0.4 }
            for i in (audioLen + shortRest)..<total { left[i] = 0.4; right[i] = 0.4 }

            let result = left.withUnsafeMutableBufferPointer { lBuf in
                right.withUnsafeMutableBufferPointer { rBuf in
                    processor.processInPlace(
                        left: lBuf.baseAddress!,
                        right: rBuf.baseAddress!,
                        frameCount: total,
                        sampleRate: sr,
                        enabled: true
                    )
                }
            }
            #expect(result.skippedFrames == 0)
            #expect(result.emittedFrames == total)
        }

        // 2) Long 600 ms silence (28,800 frames > 250 ms) MUST skip the excess beyond grace period.
        do {
            var processor = SkipSilenceProcessor()
            let longRest = 28_800
            let total = audioLen + longRest + audioLen
            var left = [Float](repeating: 0, count: total)
            var right = [Float](repeating: 0, count: total)
            for i in 0..<audioLen { left[i] = 0.4; right[i] = 0.4 }
            for i in (audioLen + longRest)..<total { left[i] = 0.4; right[i] = 0.4 }

            let result = left.withUnsafeMutableBufferPointer { lBuf in
                right.withUnsafeMutableBufferPointer { rBuf in
                    processor.processInPlace(
                        left: lBuf.baseAddress!,
                        right: rBuf.baseAddress!,
                        frameCount: total,
                        sampleRate: sr,
                        enabled: true
                    )
                }
            }
            #expect(result.skippedFrames >= 14_000)
            #expect(result.emittedFrames + result.skippedFrames == total)
        }
    }

    @Test("SkipSilenceProcessor handles aliased mono buffers (left == right) safely without double-fading")
    func skipSilenceMonoAliasSafety() {
        var processor = SkipSilenceProcessor()
        let sr = 48_000.0
        let total = 24_000 + 4_800
        var mono = [Float](repeating: 0, count: total)
        for i in 24_000..<total { mono[i] = 0.5 }

        // Reference stereo run with separate buffers
        var refProcessor = SkipSilenceProcessor()
        var refL = mono
        var refR = mono
        let refResult = refL.withUnsafeMutableBufferPointer { lBuf in
            refR.withUnsafeMutableBufferPointer { rBuf in
                refProcessor.processInPlace(
                    left: lBuf.baseAddress!,
                    right: rBuf.baseAddress!,
                    frameCount: total,
                    sampleRate: sr,
                    enabled: true
                )
            }
        }

        let monoResult = mono.withUnsafeMutableBufferPointer { buf in
            processor.processInPlace(
                left: buf.baseAddress!,
                right: buf.baseAddress!,
                frameCount: total,
                sampleRate: sr,
                enabled: true
            )
        }

        #expect(monoResult == refResult)
        for i in 0..<monoResult.emittedFrames {
            #expect(abs(mono[i] - refL[i]) < 1e-6)
        }
    }

    @Test("SkipSilenceProcessor bypasses completely when disabled")
    func skipSilenceBypassWhenDisabled() {
        var processor = SkipSilenceProcessor()
        let total = 48_000
        var left = [Float](repeating: 0, count: total)
        var right = [Float](repeating: 0, count: total)

        let result = left.withUnsafeMutableBufferPointer { lBuf in
            right.withUnsafeMutableBufferPointer { rBuf in
                processor.processInPlace(
                    left: lBuf.baseAddress!,
                    right: rBuf.baseAddress!,
                    frameCount: total,
                    sampleRate: 48_000,
                    enabled: false
                )
            }
        }
        #expect(result.emittedFrames == total)
        #expect(result.skippedFrames == 0)
    }

    // MARK: - SkipSilenceTimelineSync

    @Test("SkipSilenceTimelineSync delays skipped-frame clock advancement until preceding audio renders")
    func skipTimelineDelaysClockUntilTriggerPasses() {
        let sync = SkipSilenceTimelineSync()
        sync.reset(generation: 7)

        // Producer writes 10,000 audible frames, then skips 20,000 silent frames, then writes 5,000 more.
        sync.recordProduced(frames: 10_000, generation: 7)
        sync.recordSkipped(frames: 20_000, generation: 7)
        sync.recordProduced(frames: 5_000, generation: 7)

        // Consumer renders 4,000 frames: trigger (10,000) not reached yet -> 0 skipped drained.
        #expect(sync.consumeAndDrainSkipped(renderedFrames: 4_000, generation: 7) == 0)
        // Consumer renders 5,999 more (total 9,999): still not reached.
        #expect(sync.consumeAndDrainSkipped(renderedFrames: 5_999, generation: 7) == 0)
        // Consumer renders 1 more frame (total 10,000): trigger reached -> drains all 20,000 skipped frames!
        #expect(sync.consumeAndDrainSkipped(renderedFrames: 1, generation: 7) == 20_000)
        // Subsequent drains yield 0.
        #expect(sync.consumeAndDrainSkipped(renderedFrames: 5_000, generation: 7) == 0)

        // Stale generation calls are ignored safely.
        sync.recordSkipped(frames: 9_999, generation: 6)
        #expect(sync.consumeAndDrainSkipped(renderedFrames: 0, generation: 7) == 0)
        #expect(sync.consumeAndDrainSkipped(renderedFrames: 0, generation: 6) == 0)
    }

    // MARK: - StreamAudioCache

    @Test("StreamAudioCache stores hits, routes WebM flags, preserves lossless over lossy, enforces LRU, and cleans orphan .part files")
    func streamAudioCacheLifecycleAndLRU() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord-stream-cache-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Plant an orphaned .part file before cache init to verify startup cleanup.
        let orphan = dir.appendingPathComponent(".stale-crash.part")
        try Data("orphan".utf8).write(to: orphan)

        let cache = StreamAudioCache(directory: dir, maxBytes: 2_500)

        // 1) Store WebM Opus track (1,000 bytes)
        let webmData = Data(repeating: 0xAA, count: 1_000)
        let webmURL = await cache.storeStreamData(
            webmData,
            videoId: "vid-1",
            mimeType: "audio/webm; codecs=\"opus\"",
            codecName: "Opus",
            bitrateKbps: 160,
            isLossless: false
        )
        #expect(webmURL != nil)
        #expect(!FileManager.default.fileExists(atPath: orphan.path))

        let hit1 = await cache.cachedEntry(for: "vid-1")
        #expect(hit1?.entry.requiresWebMOpusStreamer == true)
        #expect(hit1?.entry.isLossless == false)
        #expect(await cache.diskUsageBytes() == 1_000)

        // 2) Upgrade vid-1 to lossless FLAC (1,000 bytes) -> replaces WebM entry
        let flacData = Data(repeating: 0xBB, count: 1_000)
        _ = await cache.storeStreamData(
            flacData,
            videoId: "vid-1",
            mimeType: "audio/flac",
            codecName: "FLAC",
            bitrateKbps: 1411,
            sampleRateHz: 44_100,
            bitDepth: 16,
            isLossless: true
        )
        let upgraded = await cache.cachedEntry(for: "vid-1")
        #expect(upgraded?.entry.isLossless == true)
        #expect(upgraded?.entry.requiresWebMOpusStreamer == false)
        #expect(upgraded?.fileURL.pathExtension == "flac")

        // 3) Attempting to overwrite lossless vid-1 with lossy AAC must keep lossless entry intact
        _ = await cache.storeStreamData(
            Data(repeating: 0xCC, count: 900),
            videoId: "vid-1",
            mimeType: "audio/mp4",
            codecName: "AAC",
            bitrateKbps: 128,
            isLossless: false
        )
        let stillLossless = await cache.cachedEntry(for: "vid-1")
        #expect(stillLossless?.entry.isLossless == true)
        #expect(stillLossless?.entry.codecName == "FLAC")

        // 4) LRU eviction: budget is 2,500 bytes. Add vid-2 (1,000) and vid-3 (1,000) -> oldest (vid-1) evicted.
        try await Task.sleep(for: .milliseconds(15))
        _ = await cache.storeStreamData(
            Data(repeating: 0x11, count: 1_000),
            videoId: "vid-2",
            mimeType: "audio/mp4",
            codecName: "AAC",
            bitrateKbps: 256
        )
        try await Task.sleep(for: .milliseconds(15))
        _ = await cache.storeStreamData(
            Data(repeating: 0x22, count: 1_000),
            videoId: "vid-3",
            mimeType: "audio/mp4",
            codecName: "AAC",
            bitrateKbps: 256
        )

        #expect(await cache.diskUsageBytes() <= 2_500)
        #expect(await cache.cachedEntry(for: "vid-1") == nil)
        #expect(await cache.cachedEntry(for: "vid-2") != nil)
        #expect(await cache.cachedEntry(for: "vid-3") != nil)

        // 5) remove(videoId:) and clearAll()
        await cache.remove(videoId: "vid-2")
        #expect(await cache.cachedEntry(for: "vid-2") == nil)
        #expect(await cache.entryCount() == 1)

        await cache.clearAll()
        #expect(await cache.entryCount() == 0)
        #expect(await cache.diskUsageBytes() == 0)
    }

    // MARK: - ReChordPlayerEngine Settings Wiring

    @Test("ReChordPlayerEngine.syncDspSettings wires Skip Silence, ReplayGain preamp/clipping, Loudness Normalization, and Pure Path bypass")
    @MainActor
    func playerEngineSyncDspSettings() {
        let suite = "rechord.test.p1a.dsp.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        let engine = ReChordPlayerEngine(settings: settings)
        defer { engine.stop() }

        let songWithRG = Song(
            videoId: "rg-song",
            title: "RG Track",
            artist: "Artist",
            replayGainTrackDb: -2.0,
            replayGainAlbumDb: -4.0
        )
        engine.playCollection([songWithRG], startIndex: 0)

        // 1) ReplayGain Track with +5 dB preamp and preventClipping ON -> (-2 + 5 = +3) capped at 0.0 dB
        settings.purePathBitPerfect = false
        settings.skipSilence = true
        settings.replayGainEnabled = true
        settings.replayGainMode = .track
        settings.replayGainPreampDb = 5.0
        settings.replayGainPreventClipping = true
        engine.syncDspSettings()

        #expect(engine.activeLoudnessSource == "ReplayGain Track")
        #expect(engine.activeLoudnessGainDb == 0.0)

        // 2) Prevent clipping OFF -> full +3.0 dB applied
        settings.replayGainPreventClipping = false
        engine.syncDspSettings()
        #expect(engine.activeLoudnessGainDb == 3.0)

        // 3) ReplayGain OFF + Audio Normalization ON -> bypassed on speaker while loudnessOffOnSpeaker is true, active when false
        settings.replayGainEnabled = false
        settings.audioNormalization = true
        settings.loudnessOffOnSpeaker = true
        engine.syncDspSettings()
        #expect(engine.activeLoudnessSource == nil)
        #expect(engine.activeLoudnessGainDb == nil)

        settings.loudnessOffOnSpeaker = false
        engine.syncDspSettings()
        #expect(engine.activeLoudnessSource == "Loudness Normalization")
        #expect(engine.activeLoudnessGainDb == -2.0)

        // 4) Pure Path Bit-Perfect bypasses all loudness & Skip Silence DSP
        settings.purePathBitPerfect = true
        engine.syncDspSettings()
        #expect(engine.activeLoudnessSource == nil)
        #expect(engine.activeLoudnessGainDb == nil)
    }

    @Test("ReChordPlayerEngine.playCollection honors playResetsShuffle when false")
    @MainActor
    func playerEnginePlayResetsShuffleSetting() {
        let suite = "rechord.test.p1a.shuffle.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        let engine = ReChordPlayerEngine(settings: settings)
        defer { engine.stop() }

        let songsA = (1...5).map { Song(videoId: "a-\($0)", title: "A\($0)", artist: "Artist") }
        let songsB = (1...5).map { Song(videoId: "b-\($0)", title: "B\($0)", artist: "Artist") }

        // Enable shuffle via initial collection
        settings.playResetsShuffle = false
        engine.playCollection(songsA, startIndex: 0, shuffle: true)
        #expect(engine.queue.isShuffled == true)

        // Starting a new collection with shuffle: false must preserve shuffle while playResetsShuffle == false
        engine.playCollection(songsB, startIndex: 0, shuffle: false)
        #expect(engine.queue.isShuffled == true)

        // Turning playResetsShuffle back on resets shuffle on new collection playback
        settings.playResetsShuffle = true
        engine.playCollection(songsA, startIndex: 0, shuffle: false)
        #expect(engine.queue.isShuffled == false)
    }

    @Test("ReChordPlayerEngine.skipNext invokes nextAlbumProvider only on natural end when continueNextAlbum is enabled")
    @MainActor
    func playerEngineContinueNextAlbum() async throws {
        let suite = "rechord.test.p1a.nextalbum.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        settings.continueNextAlbum = true
        let engine = ReChordPlayerEngine(settings: settings)
        defer { engine.stop() }

        let lastSong = Song(videoId: "alb1-last", title: "Outro", artist: "Artist", albumName: "Album 1")
        let nextAlbumTrack = Song(videoId: "alb2-1", title: "Opener", artist: "Artist", albumName: "Album 2")
        engine.playCollection([lastSong], startIndex: 0)

        let callCount = Mutex<Int>(0)
        engine.nextAlbumProvider = { finishedSong in
            #expect(finishedSong.videoId == "alb1-last")
            callCount.withLock { $0 += 1 }
            return [nextAlbumTrack]
        }

        // Manual skip at end of queue must NOT trigger continueNextAlbum
        engine.skipNext(manual: true)
        try await Task.sleep(for: .milliseconds(40))
        #expect(callCount.withLock { $0 } == 0)

        // Natural track end at end of queue MUST invoke nextAlbumProvider and load next album
        engine.skipNext(manual: false)
        for _ in 0..<40 {
            if engine.currentSong?.videoId == "alb2-1" { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(callCount.withLock { $0 } == 1)
        #expect(engine.currentSong?.videoId == "alb2-1")
    }
}
