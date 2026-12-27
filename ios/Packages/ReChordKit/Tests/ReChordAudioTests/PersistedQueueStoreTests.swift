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

    @Test("PersistedQueueStore drops stale out-of-order generation writes and recovers cleanly from corrupt JSON")
    func generationOrderingAndCorruptRecovery() async throws {
        let fileURL = makeTempStoreURL()
        defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }

        // Seed corrupt JSON and verify loadForColdStart returns nil yet still opens the write gate.
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{corrupt".utf8).write(to: fileURL)
        let store = PersistedQueueStore(storageURL: fileURL)
        let corruptResult = await store.loadForColdStart(localOnly: false)
        #expect(corruptResult == nil)

        let qNew = QueueEngine.startContext(songs: [makeSong(id: "new", local: true)], startIndex: 0, shuffle: false, repeatMode: .off)
        let qOld = QueueEngine.startContext(songs: [makeSong(id: "old", local: true)], startIndex: 0, shuffle: false, repeatMode: .off)
        let snapNew = try #require(PersistedQueueSnapshot.from(queue: qNew, positionSeconds: 12.0))
        let snapOld = try #require(PersistedQueueSnapshot.from(queue: qOld, positionSeconds: 3.0))

        // Newer generation arrives first; older generation arriving later must NOT overwrite disk.
        await store.save(snapNew, allowBeforeRestore: false, generation: 5)
        await store.save(snapOld, allowBeforeRestore: false, generation: 4)
        await store.save(nil, allowBeforeRestore: false, generation: 3)

        let reloaded = try #require(await PersistedQueueStore(storageURL: fileURL).loadForColdStart(localOnly: false))
        #expect(reloaded.queue.items.map(\.videoId) == ["new"])
    }

    @Test("Engine persist guard prevents wiping disk between actor restore and MainActor queue apply")
    @MainActor
    func coldStartEnginePersistGuardPreventsWipeBeforeMainActorApply() async throws {
        let fileURL = makeTempStoreURL()
        defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }

        let seedStore = PersistedQueueStore(storageURL: fileURL)
        let seedQueue = QueueEngine.startContext(
            songs: [makeSong(id: "keep1", local: true), makeSong(id: "keep2", local: true)],
            startIndex: 0,
            shuffle: false,
            repeatMode: .off
        )
        let snap = try #require(PersistedQueueSnapshot.from(queue: seedQueue, positionSeconds: 33.0))
        await seedStore.save(snap, allowBeforeRestore: true)

        let suiteName = "com.rechord.tests.persistedqueue.race.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = AppSettings(defaults: defaults)

        let sharedStore = PersistedQueueStore(storageURL: fileURL)
        let engine = ReChordPlayerEngine(settings: settings, deferAudioSetup: true, queueStore: sharedStore)

        // Simulate the exact cold-start race window: actor has finished loadForColdStart (opening
        // its own gate), while MainActor has not yet applied restored queue / set hasCompletedColdStartRestore.
        let preloaded = await sharedStore.loadForColdStart(localOnly: false)
        #expect(preloaded != nil)
        #expect(engine.hasCompletedColdStartRestore == false)
        #expect(engine.queue.items.isEmpty)

        // Background lifecycle flush arriving in this window MUST be ignored instead of persisting empty queue.
        engine.persistQueueNow()
        #expect(engine.queuePersistTask == nil)
        await engine.queuePersistTask?.value

        engine.schedulePersistQueue(fromUserMutation: false, immediate: true)
        #expect(engine.queuePersistTask == nil)
        await engine.queuePersistTask?.value

        let stillOnDisk = try #require(await PersistedQueueStore(storageURL: fileURL).loadForColdStart(localOnly: false))
        #expect(stillOnDisk.queue.items.map(\.videoId) == ["keep1", "keep2"])
        #expect(abs(stillOnDisk.positionSeconds - 33.0) < 0.01)
    }

    private actor ResolverGate {
        private var entered = false
        private var enterWaiters: [CheckedContinuation<Void, Never>] = []
        private var outcome: Result<RemoteAudioSource, Error>?
        private var outcomeWaiters: [CheckedContinuation<RemoteAudioSource, Error>] = []

        func waitInsideResolver() async throws -> RemoteAudioSource {
            entered = true
            let ew = enterWaiters
            enterWaiters.removeAll()
            for w in ew { w.resume() }

            if let outcome {
                return try outcome.get()
            }
            return try await withCheckedThrowingContinuation { cont in
                if let outcome {
                    cont.resume(with: outcome)
                } else {
                    outcomeWaiters.append(cont)
                }
            }
        }

        func waitUntilEntered() async {
            if entered { return }
            await withCheckedContinuation { cont in
                if entered { cont.resume() } else { enterWaiters.append(cont) }
            }
        }

        func finish(with result: Result<RemoteAudioSource, Error>) {
            outcome = result
            let waiters = outcomeWaiters
            outcomeWaiters.removeAll()
            for w in waiters { w.resume(with: result) }
        }
    }

    @Test("Seeking during in-flight remote resolve is preserved on error and consumed when resolve finishes")
    @MainActor
    func inFlightResolveSeekPreservedOnErrorAndConsumedOnCompletion() async throws {
        let fileURL = makeTempStoreURL()
        defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }

        let suiteName = "com.rechord.tests.persistedqueue.seek.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = AppSettings(defaults: defaults)

        let onlineSong = makeSong(id: "yt_inflight", local: false)
        let seedStore = PersistedQueueStore(storageURL: fileURL)
        let seedQueue = QueueEngine.startContext(songs: [onlineSong], startIndex: 0, shuffle: false, repeatMode: .off)
        let snap = try #require(PersistedQueueSnapshot.from(queue: seedQueue, positionSeconds: 64.0))
        await seedStore.save(snap, allowBeforeRestore: true)

        let engine = ReChordPlayerEngine(settings: settings, deferAudioSetup: true, queueStore: PersistedQueueStore(storageURL: fileURL))
        await engine.restorePersistedQueueIfNeeded()

        // Part 1: Resolve fails after user seeks in-flight -> new seek offset (145s) must NOT be clobbered back to 64s.
        let failGate = ResolverGate()
        engine.remoteStreamResolver = { _ in
            try await failGate.waitInsideResolver()
        }
        engine.resume()
        await failGate.waitUntilEntered()

        engine.seek(to: 145.0)
        #expect(engine.pendingRestoredStartOffset?.videoId == "yt_inflight")
        #expect(abs((engine.pendingRestoredStartOffset?.seconds ?? 0) - 145.0) < 0.01)

        await failGate.finish(with: .failure(URLError(.notConnectedToInternet)))
        await engine.resolveTask?.value

        #expect(engine.pendingRestoredStartOffset?.videoId == "yt_inflight")
        #expect(abs((engine.pendingRestoredStartOffset?.seconds ?? 0) - 145.0) < 0.01)
        #expect(abs(engine.clock.currentTime - 145.0) < 0.01)

        // Part 2: Resolve fails after user seeks back to 0:00 in-flight -> 0:00 must NOT snap back to 145s.
        let zeroGate = ResolverGate()
        engine.remoteStreamResolver = { _ in
            try await zeroGate.waitInsideResolver()
        }
        engine.resume()
        await zeroGate.waitUntilEntered()

        engine.seek(to: 0.0)
        await zeroGate.finish(with: .failure(URLError(.notConnectedToInternet)))
        await engine.resolveTask?.value

        #expect(engine.pendingRestoredStartOffset?.videoId == "yt_inflight")
        #expect(abs((engine.pendingRestoredStartOffset?.seconds ?? -1) - 0.0) < 0.01)
        #expect(abs(engine.clock.currentTime - 0.0) < 0.01)

        // Part 3: Resolve completes after user seeks in-flight -> pending offset (175s) must be consumed.
        let completeGate = ResolverGate()
        engine.remoteStreamResolver = { _ in
            try await completeGate.waitInsideResolver()
        }
        engine.resume()
        await completeGate.waitUntilEntered()

        engine.seek(to: 175.0)
        let missingLocal = URL(fileURLWithPath: "/nonexistent/rechord_test_missing_\(UUID().uuidString).flac")
        await completeGate.finish(with: .success(RemoteAudioSource(url: missingLocal, codecName: "FLAC")))
        await engine.resolveTask?.value

        #expect(engine.pendingRestoredStartOffset == nil)
        engine.stop()
    }

    @Test("Unloaded remote seek updates pending offset, stop() clears it, and refreshMetadataInQueue clears cached artwork ID")
    @MainActor
    func unloadedRemoteSeekStopAndMetadataRefresh() async throws {
        let fileURL = makeTempStoreURL()
        defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }

        let suiteName = "com.rechord.tests.persistedqueue.edge.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = AppSettings(defaults: defaults)

        let onlineSong = makeSong(id: "yt_cold", local: false)
        let seedStore = PersistedQueueStore(storageURL: fileURL)
        let seedQueue = QueueEngine.startContext(songs: [onlineSong], startIndex: 0, shuffle: false, repeatMode: .off)
        let snap = try #require(PersistedQueueSnapshot.from(queue: seedQueue, positionSeconds: 64.0))
        await seedStore.save(snap, allowBeforeRestore: true)

        let engine = ReChordPlayerEngine(settings: settings, deferAudioSetup: true, queueStore: PersistedQueueStore(storageURL: fileURL))
        await engine.restorePersistedQueueIfNeeded()

        // Simulate failed/cancelled remote resolve leaving usingRemoteTransport == true with nil audioPlayer.
        engine.usingRemoteTransport = true
        engine.seek(to: 118.0)
        #expect(engine.pendingRestoredStartOffset?.videoId == "yt_cold")
        #expect(abs((engine.pendingRestoredStartOffset?.seconds ?? 0) - 118.0) < 0.01)

        // refreshMetadataInQueue invalidates cachedNowPlayingArtworkSongId for the active song.
        engine.cachedNowPlayingArtworkSongId = "yt_cold"
        let updatedSong = onlineSong.applyingTagUpdates(title: "Renamed Track")
        engine.refreshMetadataInQueue(for: [updatedSong])
        #expect(engine.currentSong?.title == "Renamed Track")
        #expect(engine.cachedNowPlayingArtworkSongId == nil)

        // stop() clears pendingRestoredStartOffset so fresh playback starts from 0:00.
        engine.stop()
        #expect(engine.pendingRestoredStartOffset == nil)
    }
}
