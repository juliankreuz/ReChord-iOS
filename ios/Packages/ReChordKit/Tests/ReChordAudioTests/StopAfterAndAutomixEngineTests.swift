// ReChordAudioTests — Unit tests for Stop After Selected Track (#137), Smart Queue Ordering (#133),
// and video-upload seamless quality upgrade gating (v1.32.4 parity).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Testing
@testable import ReChordAudio
@testable import ReChordCore
@testable import ReChordDSP

@Suite("ReChord v1.32.4 Audio Engine Parity")
struct StopAfterAndAutomixEngineTests {

    @MainActor
    private func makeEngine() -> (ReChordPlayerEngine, String) {
        let suite = "rechord.audio.v1324.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        let settings = AppSettings(defaults: defaults)
        let engine = ReChordPlayerEngine(settings: settings)
        return (engine, suite)
    }

    private func makeSong(
        _ id: String,
        title: String? = nil,
        album: String? = nil,
        isVideoOrigin: Bool = false
    ) -> Song {
        Song(
            videoId: id,
            title: title ?? "Song \(id)",
            artist: "Artist",
            durationSeconds: 210,
            albumName: album,
            isVideoOrigin: isVideoOrigin,
            sourceKind: .youtube
        )
    }

    @Test("Stop after selected track toggles, reconciles on queue mutations, and stops only on natural advance")
    @MainActor
    func stopAfterTrackLifecycle() {
        let (engine, suite) = makeEngine()
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

        let s1 = makeSong("t1", title: "First")
        let s2 = makeSong("t2", title: "Second")
        let s3 = makeSong("t3", title: "Third")
        engine.queue = QueueEngine.startContext(songs: [s1, s2, s3], startIndex: 0)

        let entry2 = engine.queue.items[1]
        engine.toggleStopAfterTrack(entryId: entry2.id, title: entry2.title)
        #expect(engine.isStopAfterTrack(entryId: entry2.id) == true)
        #expect(engine.isSleepTimerActive == true)
        #expect(engine.sleepTimerStopAfterTitle == "Second")

        // Toggle same entry again disarms it
        engine.toggleStopAfterTrack(entryId: entry2.id, title: entry2.title)
        #expect(engine.isStopAfterTrack(entryId: entry2.id) == false)
        #expect(engine.isSleepTimerActive == false)

        // Arm stop after current track (s1) -> natural skipNext(manual: false) pauses and clears target
        let entry1 = engine.queue.items[0]
        engine.toggleStopAfterTrack(entryId: entry1.id, title: entry1.title)
        engine.isPlaying = true
        engine.skipNext(manual: false)
        #expect(engine.isPlaying == false)
        #expect(engine.queue.currentIndex == 0)
        #expect(engine.sleepTimerStopAfterEntryId == nil)

        // Arm stop after current track again -> manual skipNext(manual: true) advances past it and clears target
        engine.toggleStopAfterTrack(entryId: entry1.id, title: entry1.title)
        engine.skipNext(manual: true)
        #expect(engine.queue.currentIndex == 1)
        #expect(engine.sleepTimerStopAfterEntryId == nil)

        // Arm stop after entry3, then remove entry3 -> reconcile clears stop-after
        let entry3 = engine.queue.items[2]
        engine.toggleStopAfterTrack(entryId: entry3.id, title: entry3.title)
        #expect(engine.sleepTimerStopAfterEntryId == entry3.id)
        engine.removeFromQueue(at: 2)
        #expect(engine.sleepTimerStopAfterEntryId == nil)
    }

    @Test("Smart queue ordering preserves userQueue items and never scrambles unshuffled single-album queues")
    @MainActor
    func smartQueueOrderingGuards() {
        let (engine, suite) = makeEngine()
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

        engine.settings.automixEnabled = true
        engine.settings.automixSmartQueueOrder = true

        // 1. Single album, unshuffled -> order must stay untouched
        let a1 = makeSong("a1", album: "Discovery")
        let a2 = makeSong("a2", album: "Discovery")
        let a3 = makeSong("a3", album: "Discovery")
        engine.queue = QueueEngine.startContext(songs: [a1, a2, a3], startIndex: 0)
        engine.storeAutomixAnalysis(TrackAnalysisResult(bpm: 120, beatConfidence: 0.9, key: "C major", keyConfidence: 0.9), for: "a1")
        engine.storeAutomixAnalysis(TrackAnalysisResult(bpm: 170, beatConfidence: 0.9, key: "F# major", keyConfidence: 0.9), for: "a2")
        engine.storeAutomixAnalysis(TrackAnalysisResult(bpm: 121, beatConfidence: 0.9, key: "C major", keyConfidence: 0.9), for: "a3")

        engine.applySmartQueueOrderingIfEligible()
        #expect(engine.queue.items.map(\.videoId) == ["a1", "a2", "a3"])

        // 2. Mixed albums + pinned .userQueue -> userQueue stays pinned right after current; context reorders by BPM/key
        let m1 = makeSong("m1", album: "Mix A")
        let m2 = makeSong("m2", album: "Mix B")
        let m3 = makeSong("m3", album: "Mix C")
        let pinned = makeSong("u1", album: "User Pick")
        var state = QueueEngine.startContext(songs: [m1, m2, m3], startIndex: 0)
        state = QueueEngine.playNext(pinned, in: state)
        engine.queue = state

        engine.storeAutomixAnalysis(TrackAnalysisResult(bpm: 120, beatConfidence: 0.9, key: "C major", keyConfidence: 0.9), for: "u1")
        engine.storeAutomixAnalysis(TrackAnalysisResult(bpm: 175, beatConfidence: 0.9, key: "F# major", keyConfidence: 0.9), for: "m2")
        engine.storeAutomixAnalysis(TrackAnalysisResult(bpm: 121, beatConfidence: 0.9, key: "G major", keyConfidence: 0.9), for: "m3")

        engine.applySmartQueueOrderingIfEligible()
        #expect(engine.queue.items.map(\.videoId) == ["m1", "u1", "m3", "m2"])
    }

    @Test("Manual upgradeQuality runs on video-origin songs even though automatic upgrade skips them")
    @MainActor
    func manualUpgradeAllowedForVideoOrigin() async {
        let (engine, suite) = makeEngine()
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

        let videoSong = makeSong("dQw4w9WgXcQ", title: "Live Session", isVideoOrigin: true)
        engine.queue = QueueEngine.startContext(songs: [videoSong], startIndex: 0)

        var resolverCalled = false
        engine.seamlessUpgradeResolver = { song in
            if song.videoId == "dQw4w9WgXcQ" {
                resolverCalled = true
            }
            return nil
        }

        engine.upgradeQuality(for: videoSong)
        await engine.seamlessUpgradeTask?.value
        #expect(resolverCalled == true)
    }

    @Test("AutoMix skips Repeat One, recovers after Pure Path bypass, refreshes on duration shift, and preserves active cache keys")
    @MainActor
    func automixStateMachineAndCacheHardening() {
        let (engine, suite) = makeEngine()
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

        let s1 = makeSong("am1", title: "Track One")
        let s2 = makeSong("am2", title: "Track Two")
        engine.settings.automixEnabled = true
        engine.queue = QueueEngine.startContext(songs: [s1, s2], startIndex: 0)
        engine.clock.duration = 180

        // Repeat One must not plan a self-transition
        engine.queue.repeatMode = .one
        engine.refreshAutomixPlanIfNeeded()
        #expect(engine.automixActivePlan == nil)
        #expect(engine.upcomingAutomixSummary == nil)

        // Normal queue plans transition and updates when measured duration shifts significantly
        engine.queue.repeatMode = .off
        engine.refreshAutomixPlanIfNeeded()
        let initialMixOut = engine.automixActivePlan?.outgoingMixOutSeconds ?? 0
        #expect(initialMixOut > 160 && initialMixOut < 180)

        engine.handleMeasuredDurationUpdate(260)
        let updatedMixOut = engine.automixActivePlan?.outgoingMixOutSeconds ?? 0
        #expect(updatedMixOut > 240)

        // Pure Path clears AutoMix plan; turning Pure Path off recovers it via syncDspSettings()
        engine.settings.purePathBitPerfect = true
        engine.syncDspSettings()
        #expect(engine.automixActivePlan == nil)
        #expect(engine.upcomingAutomixSummary == nil)

        engine.settings.purePathBitPerfect = false
        engine.syncDspSettings()
        #expect(engine.automixActivePlan != nil)
        #expect(engine.upcomingAutomixSummary != nil)

        // 64-entry cache eviction preserves protected active keys
        for idx in 0..<64 {
            engine.storeAutomixAnalysis(
                TrackAnalysisResult(bpm: 120, beatConfidence: 0.9, key: "C major", keyConfidence: 0.9),
                for: "filler_\(idx)"
            )
        }
        engine.storeAutomixAnalysis(
            TrackAnalysisResult(bpm: 124, beatConfidence: 0.9, key: "G major", keyConfidence: 0.9),
            for: "am1",
            preserving: ["am1", "am2"]
        )
        engine.storeAutomixAnalysis(
            TrackAnalysisResult(bpm: 124, beatConfidence: 0.9, key: "D major", keyConfidence: 0.9),
            for: "am2",
            preserving: ["am1", "am2"]
        )
        #expect(engine.automixAnalysisCache["am1"] != nil)
        #expect(engine.automixAnalysisCache["am2"] != nil)

        // Sleep Timer fade-out prevents updateAutomixClockTick from overwriting gain or triggering skipNext
        engine.isPlaying = true
        engine.isSleepTimerFadingOut = true
        engine.applyPlaybackOutputVolume(0.4)
        engine.updateAutomixClockTick(currentTime: 259.5, duration: 260)
        #expect(engine.queue.currentIndex == 0)
        #expect(abs(engine.currentAppOutputGain - 0.4) < 0.01)
        engine.isSleepTimerFadingOut = false

        // stop() resets attenuated output gain back to unity
        engine.applyPlaybackOutputVolume(0.25)
        engine.stop()
        #expect(engine.currentAppOutputGain == 1.0)
    }
}
