// ReChordAudioTests — Priority 2 unit tests for StreamAudioCache snapshot status,
// ReChordPlayerEngine quality override controls, and queue song removal.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Testing
@testable import ReChordAudio
@testable import ReChordCore

@Suite("Priority 2 Audio Actions & Cache Snapshot Tests")
struct Priority2AudioActionsTests {

    @Test("StreamAudioCache.cachedVideoIdsSnapshot reflects stored and removed tracks accurately")
    func streamCacheSnapshotTracksStoreAndRemove() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord-p2-cache-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cache = StreamAudioCache(directory: tempDir)
        let initial = await cache.cachedVideoIdsSnapshot()
        #expect(initial.isEmpty)

        _ = await cache.storeStreamData(
            Data(repeating: 0x55, count: 4096),
            videoId: "vid_alpha_01",
            mimeType: "audio/mp4",
            codecName: "aac",
            bitrateKbps: 256,
            isLossless: false
        )
        let afterStore = await cache.cachedVideoIdsSnapshot()
        #expect(afterStore.contains("vid_alpha_01"))

        await cache.remove(videoId: "vid_alpha_01")
        let afterRemove = await cache.cachedVideoIdsSnapshot()
        #expect(!afterRemove.contains("vid_alpha_01"))
    }

    @Test("ReChordPlayerEngine removeSongsFromQueue removes matching entries safely")
    @MainActor
    func removeSongsFromQueueMatchesLocalAndRemote() {
        let suiteName = "rechord.p2.audio.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        let engine = ReChordPlayerEngine(settings: settings)
        let urlA = URL(fileURLWithPath: "/tmp/a.flac")
        let urlB = URL(fileURLWithPath: "/tmp/b.flac")
        let songA = Song(videoId: "loc-a", title: "Track A", artist: "Artist", localURL: urlA, sourceKind: .local)
        let songB = Song(videoId: "loc-b", title: "Track B", artist: "Artist", localURL: urlB, sourceKind: .local)
        let songOnline = Song(videoId: "yt_12345", title: "Online", artist: "Artist", sourceKind: .youtube)

        engine.queue = QueueState(
            items: [songA, songB, songOnline],
            currentIndex: 1,
            isShuffled: false,
            repeatMode: .off,
            unshuffledContextOrder: [songA.id, songB.id, songOnline.id]
        )

        engine.removeSongsFromQueue(matching: songA)
        #expect(engine.queue.items.count == 2)
        #expect(!engine.queue.items.contains(where: { $0.videoId == "loc-a" }))

        engine.removeSongsFromQueue(matching: songOnline)
        #expect(engine.queue.items.count == 1)
        #expect(engine.queue.items.first?.videoId == "loc-b")
    }

    @Test("ReChordPlayerEngine quality override tracks upgrade and revert state cleanly")
    @MainActor
    func qualityOverrideUpgradeAndRevert() {
        let suiteName = "rechord.p2.quality.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        let engine = ReChordPlayerEngine(settings: settings)
        let song = Song(videoId: "yt_upgrade_test", title: "Test Song", artist: "Artist", sourceKind: .youtube)

        #expect(!engine.isTrackUpgraded(song))

        engine.manualQualityOverrides[song.videoId] = .upgraded
        #expect(engine.isTrackUpgraded(song))

        engine.revertToOriginal(for: song)
        #expect(engine.manualQualityOverrides[song.videoId] == .original)
        #expect(!engine.isTrackUpgraded(song))
    }
}
