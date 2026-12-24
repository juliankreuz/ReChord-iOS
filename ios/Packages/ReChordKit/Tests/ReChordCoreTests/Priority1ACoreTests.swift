// ReChordCoreTests — Unit tests for Stage 1 (Priority 1A) & Stage 2 (Priority 1B) core models.
// Covers maxStreamAudioCacheMb clamping/persistence/backup round-trip, Song.isExplicit backward-compatible
// Codable decoding, and QueueEngine visibleQueueIndices/mapVisibleMove history filtering.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Testing
@testable import ReChordCore

@Suite("Priority 1A/1B Core Parity Tests")
struct Priority1ACoreTests {

    @Test("AppSettings clamps and persists maxStreamAudioCacheMb within [128, 10240] MB")
    @MainActor
    func streamAudioCacheLimitClampingAndPersistence() {
        let suiteName = "rechord.test.p1a.cachelimit.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        #expect(AppSettings.clampStreamAudioCacheMb(0) == 128)
        #expect(AppSettings.clampStreamAudioCacheMb(64) == 128)
        #expect(AppSettings.clampStreamAudioCacheMb(512) == 512)
        #expect(AppSettings.clampStreamAudioCacheMb(99_999) == 10_240)

        let settings = AppSettings(defaults: defaults)
        #expect(settings.maxStreamAudioCacheMb == 512)

        settings.maxStreamAudioCacheMb = 10
        #expect(settings.maxStreamAudioCacheMb == 128)

        settings.maxStreamAudioCacheMb = 2048
        #expect(settings.maxStreamAudioCacheMb == 2048)

        let reloaded = AppSettings(defaults: defaults)
        #expect(reloaded.maxStreamAudioCacheMb == 2048)
    }

    @Test("ReChordBackupCodec v1 round-trips maxStreamAudioCacheMb and remains backward-compatible when omitted")
    @MainActor
    func backupRoundTripsStreamAudioCacheLimit() throws {
        let srcSuite = "rechord.test.p1a.bkp.src.\(UUID().uuidString)"
        let dstSuite = "rechord.test.p1a.bkp.dst.\(UUID().uuidString)"
        let srcDefaults = UserDefaults(suiteName: srcSuite)!
        let dstDefaults = UserDefaults(suiteName: dstSuite)!
        defer {
            srcDefaults.removePersistentDomain(forName: srcSuite)
            dstDefaults.removePersistentDomain(forName: dstSuite)
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord-p1a-bkp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let srcSettings = AppSettings(defaults: srcDefaults)
        srcSettings.maxStreamAudioCacheMb = 1024
        srcSettings.cacheStreamedAudio = false
        let srcStats = ListeningStatsStore(storageURL: tempDir.appendingPathComponent("src.json"))

        let snapshot = ReChordBackupCodec.exportSnapshot(settings: srcSettings, stats: srcStats)
        let encoded = try ReChordBackupCodec.encode(snapshot)
        let decoded = try ReChordBackupCodec.decode(encoded)

        let dstSettings = AppSettings(defaults: dstDefaults)
        let dstStats = ListeningStatsStore(storageURL: tempDir.appendingPathComponent("dst.json"))
        _ = ReChordBackupCodec.apply(decoded, to: dstSettings, stats: dstStats)

        #expect(dstSettings.maxStreamAudioCacheMb == 1024)
        #expect(dstSettings.cacheStreamedAudio == false)

        // Legacy v1 backup without maxStreamAudioCacheMb must decode cleanly and keep existing setting.
        let legacyPayload = """
        {
          "app": "rechord",
          "version": 1,
          "versionName": "1.32.0",
          "exportedAt": "2026-12-24T00:00:00Z",
          "settings": {
            "cacheStreamedAudio": { "type": "bool", "value": "true" }
          },
          "listening": []
        }
        """.data(using: .utf8)!
        let legacyDecoded = try ReChordBackupCodec.decode(legacyPayload)
        _ = ReChordBackupCodec.apply(legacyDecoded, to: dstSettings, stats: dstStats)
        #expect(dstSettings.cacheStreamedAudio == true)
        #expect(dstSettings.maxStreamAudioCacheMb == 1024)
    }

    @Test("Song.isExplicit decodes true when present and defaults to false for legacy payloads")
    func songIsExplicitCodableCompatibility() throws {
        let explicitSong = Song(
            videoId: "exp-1",
            title: "Explicit Track",
            artist: "Artist",
            isExplicit: true
        )
        let encoded = try JSONEncoder().encode(explicitSong)
        let decodedExplicit = try JSONDecoder().decode(Song.self, from: encoded)
        #expect(decodedExplicit.isExplicit == true)

        // Legacy JSON missing `isExplicit` must still decode with `isExplicit == false`.
        var obj = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        obj.removeValue(forKey: "isExplicit")
        let legacyData = try JSONSerialization.data(withJSONObject: obj)
        let decodedLegacy = try JSONDecoder().decode(Song.self, from: legacyData)
        #expect(decodedLegacy.isExplicit == false)
    }

    @Test("QueueEngine.visibleQueueIndices hides played history when showHistory is false")
    func visibleQueueIndicesFiltering() {
        #expect(QueueEngine.visibleQueueIndices(itemCount: 0, currentIndex: nil, showHistory: true) == [])
        #expect(QueueEngine.visibleQueueIndices(itemCount: 5, currentIndex: 2, showHistory: true) == [0, 1, 2, 3, 4])
        #expect(QueueEngine.visibleQueueIndices(itemCount: 5, currentIndex: 2, showHistory: false) == [2, 3, 4])
        #expect(QueueEngine.visibleQueueIndices(itemCount: 5, currentIndex: 0, showHistory: false) == [0, 1, 2, 3, 4])
        #expect(QueueEngine.visibleQueueIndices(itemCount: 5, currentIndex: nil, showHistory: false) == [0, 1, 2, 3, 4])
        #expect(QueueEngine.visibleQueueIndices(itemCount: 5, currentIndex: 99, showHistory: false) == [])
    }

    @Test("QueueEngine.mapVisibleMove maps SwiftUI List offsets accurately when history is hidden")
    func mapVisibleMoveWithHiddenHistory() {
        // Queue has 5 tracks [0,1,2,3,4], currentIndex == 2 -> visibleIndices == [2, 3, 4]
        let visible = QueueEngine.visibleQueueIndices(itemCount: 5, currentIndex: 2, showHistory: false)
        #expect(visible == [2, 3, 4])

        // Moving visible offset 0 (real index 2) down past end (destinationOffset = 3 -> target visible offset 2 -> real 4)
        let down = QueueEngine.mapVisibleMove(visibleIndices: visible, sourceOffset: 0, destinationOffset: 3)
        #expect(down?.from == 2)
        #expect(down?.to == 4)

        // Moving visible offset 2 (real index 4) up to top of visible slice (destinationOffset = 0 -> real 2)
        let up = QueueEngine.mapVisibleMove(visibleIndices: visible, sourceOffset: 2, destinationOffset: 0)
        #expect(up?.from == 4)
        #expect(up?.to == 2)

        // Out-of-bounds source returns nil safely
        #expect(QueueEngine.mapVisibleMove(visibleIndices: visible, sourceOffset: 5, destinationOffset: 0) == nil)
        #expect(QueueEngine.mapVisibleMove(visibleIndices: [], sourceOffset: 0, destinationOffset: 0) == nil)
    }
}
