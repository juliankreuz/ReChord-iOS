// ReChordAudioTests — Unit tests for race-free cold-start PersistedQueueStore (Android f4443265 parity).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Testing
@testable import ReChordAudio
@testable import ReChordCore

@Suite("Cold-Start PersistedQueueStore & Restore Gate")
struct PersistedQueueStoreTests {

    private func makeTempStoreURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord_queue_test_\(UUID().uuidString)")
            .appendingPathComponent("queue_state_v1.json")
    }

    private func makeSong(id: String, local: Bool) -> Song {
        Song(
            videoId: id,
            title: "Track \(id)",
            artist: "Artist",
            thumbnailURL: nil,
            durationSeconds: 200,
            localURL: local ? URL(fileURLWithPath: "/tmp/\(id).flac") : nil,
            sourceKind: local ? .local : .youtube
        )
    }

    @Test("Pre-restore save with allowBeforeRestore == false never wipes an existing persisted queue")
    func restoreGatePreventsStartupWipe() async throws {
        let fileURL = makeTempStoreURL()
        defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }

        // Seed disk with a saved queue from a previous app session.
        let writer = PersistedQueueStore(storageURL: fileURL)
        let savedQueue = QueueEngine.startContext(
            songs: [makeSong(id: "a", local: true), makeSong(id: "b", local: true)],
            startIndex: 1,
            shuffle: false,
            repeatMode: .all
        )
        let snapshot = try #require(PersistedQueueSnapshot.from(queue: savedQueue, positionSeconds: 42.5))
        await writer.save(snapshot, allowBeforeRestore: true)

        // Simulate a cold launch: a fresh store receives an empty background save BEFORE loadForColdStart.
        let coldStartStore = PersistedQueueStore(storageURL: fileURL)
        await coldStartStore.save(nil, allowBeforeRestore: false)

        let restored = await coldStartStore.loadForColdStart(localOnly: false)
        let pair = try #require(restored)
        #expect(pair.queue.items.map(\.videoId) == ["a", "b"])
        #expect(pair.queue.currentIndex == 1)
        #expect(pair.queue.repeatMode == .all)
        #expect(abs(pair.positionSeconds - 42.5) < 0.001)
    }

    @Test("Snapshot filters online tracks safely in Local Only mode and resets position if active track was filtered")
    func localOnlyRestoreFiltering() throws {
        let songs = [
            makeSong(id: "yt1", local: false),
            makeSong(id: "loc1", local: true),
            makeSong(id: "yt2", local: false),
            makeSong(id: "loc2", local: true),
        ]
        let queueOnLocal = QueueEngine.startContext(songs: songs, startIndex: 3, shuffle: false, repeatMode: .off)
        let snapOnLocal = try #require(PersistedQueueSnapshot.from(queue: queueOnLocal, positionSeconds: 88.0))
        let restoredLocal = try #require(snapOnLocal.restoredQueue(localOnly: true))
        #expect(restoredLocal.queue.items.map(\.videoId) == ["loc1", "loc2"])
        #expect(restoredLocal.queue.currentIndex == 1)
        #expect(abs(restoredLocal.positionSeconds - 88.0) < 0.001)

        let queueOnOnline = QueueEngine.startContext(songs: songs, startIndex: 0, shuffle: false, repeatMode: .off)
        let snapOnOnline = try #require(PersistedQueueSnapshot.from(queue: queueOnOnline, positionSeconds: 55.0))
        let restoredFallback = try #require(snapOnOnline.restoredQueue(localOnly: true))
        #expect(restoredFallback.queue.items.map(\.videoId) == ["loc1", "loc2"])
        #expect(restoredFallback.queue.currentIndex == 0)
        #expect(restoredFallback.positionSeconds == 0)
    }

    @Test("ReChordPlayerEngine restores persisted queue paused without waking audio and respects prior user mutation")
    @MainActor
    func engineColdStartRestoreAndMutationGuard() async throws {
        let fileURL = makeTempStoreURL()
        defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }

        let seedStore = PersistedQueueStore(storageURL: fileURL)
        let seedQueue = QueueEngine.startContext(
            songs: [makeSong(id: "s1", local: true), makeSong(id: "s2", local: true)],
            startIndex: 1,
            shuffle: false,
            repeatMode: .one
        )
        let snap = try #require(PersistedQueueSnapshot.from(queue: seedQueue, positionSeconds: 64.0))
        await seedStore.save(snap, allowBeforeRestore: true)

        let suiteName = "com.rechord.tests.persistedqueue.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = AppSettings(defaults: defaults)

        let engineStore = PersistedQueueStore(storageURL: fileURL)
        let engine = ReChordPlayerEngine(settings: settings, deferAudioSetup: true, queueStore: engineStore)
        await engine.restorePersistedQueueIfNeeded()

        #expect(engine.isPlaying == false)
        #expect(engine.wantsPlayback == false)
        #expect(engine.queue.items.map(\.videoId) == ["s1", "s2"])
        #expect(engine.queue.currentIndex == 1)
        #expect(engine.queue.repeatMode == .one)
        #expect(abs(engine.clock.currentTime - 64.0) < 0.01)

        // Seeking while unloaded updates pending restored offset without setting needsSeekOnResume.
        engine.seek(to: 120.0)
        #expect(abs(engine.clock.currentTime - 120.0) < 0.01)
        #expect(engine.needsSeekOnResume == false)
        #expect(engine.consumePendingRestoredStartOffset(for: engine.queue.items[1]) == 120.0)

        // If user clears or mutates queue before restore runs on a fresh engine, restore does not overwrite it.
        let engine2Store = PersistedQueueStore(storageURL: fileURL)
        let engine2 = ReChordPlayerEngine(settings: settings, deferAudioSetup: true, queueStore: engine2Store)
        engine2.didMutateQueueSinceLaunch = true
        await engine2.restorePersistedQueueIfNeeded()
        #expect(engine2.queue.items.isEmpty)
    }
}
