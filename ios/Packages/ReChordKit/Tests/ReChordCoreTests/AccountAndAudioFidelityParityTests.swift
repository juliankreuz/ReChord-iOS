// ReChordCoreTests — Unit tests for ReChord v1.32.0 core parity.
// Covers LocalGenreSplitter, FIFO Add-to-Queue / Play-Next QueueEngine rules,
// global lyrics offset clamping & backup round-trip, SpeakerDriverGeometry.coneMoved,
// ReChordVersion 1.32.5, and Song.isYouTubeTrack.

import Foundation
import Testing
@testable import ReChordCore
import ReChordSkinMath

@Suite("ReChord v1.32.0 Core Parity")
struct V132ParityTests {

    private func sampleSong(_ id: String, sourceKind: TrackSourceKind = .youtube) -> Song {
        Song(
            videoId: id,
            title: "Track \(id)",
            artist: "Artist",
            sourceKind: sourceKind
        )
    }

    // MARK: - Version & Track Source Classification

    @Test("ReChordVersion reports 1.32.5 fallback")
    func versionIs1325() {
        #expect(ReChordVersion.fallbackMarketingVersion == "1.32.5")
        #expect(ReChordVersion.marketingVersion == "1.32.5")
        #expect(ReChordVersion.buildNumber == "4")
        #expect(ReChordVersion.userAgent == "ReChord/v1.32.5")
        #expect(ReChordVersion.backupVersionName == "1.32.5-ios")
    }

    @Test("Song.isYouTubeTrack distinguishes YouTube tracks from Jellyfin/WebDAV/SMB/local sources")
    func songIsYouTubeTrack() {
        #expect(sampleSong("dQw4w9WgXcQ", sourceKind: .youtube).isYouTubeTrack == true)
        #expect(sampleSong("jellyfin:abc123", sourceKind: .jellyfin).isYouTubeTrack == false)
        #expect(sampleSong("jellyfin:abc123", sourceKind: .youtube).isYouTubeTrack == false)
        #expect(sampleSong(" jellyfin:abc123 ", sourceKind: .youtube).isYouTubeTrack == false)
        #expect(sampleSong("webdav:123", sourceKind: .webdav).isYouTubeTrack == false)
        #expect(sampleSong("smb:123", sourceKind: .smb).isYouTubeTrack == false)
        #expect(sampleSong("local:123", sourceKind: .local).isYouTubeTrack == false)
        #expect(sampleSong("file:///music/a.flac", sourceKind: .youtube).isYouTubeTrack == false)
        #expect(sampleSong("jiosaavn:123", sourceKind: .jiosaavn).isYouTubeTrack == false)
        #expect(sampleSong("addon:123", sourceKind: .addon).isYouTubeTrack == false)
        #expect(sampleSong("cue::a::1", sourceKind: .local).isYouTubeTrack == false)
        #expect(sampleSong("bad/slash", sourceKind: .youtube).isYouTubeTrack == false)
        #expect(sampleSong("   ", sourceKind: .youtube).isYouTubeTrack == false)
    }

    // MARK: - LocalGenreSplitter

    @Test("LocalGenreSplitter splits multi-genre tags while preserving tight slash compounds")
    func localGenreSplitterRules() {
        #expect(LocalGenreSplitter.split(nil) == [])
        #expect(LocalGenreSplitter.split("") == [])
        #expect(LocalGenreSplitter.split("   ") == [])
        #expect(LocalGenreSplitter.split(" ; | , // / ") == [])

        // Single genre fast path
        #expect(LocalGenreSplitter.split("Jazz") == ["Jazz"])
        #expect(LocalGenreSplitter.split("  Indie Rock  ") == ["Indie Rock"])

        // Tight slash compounds stay intact
        #expect(LocalGenreSplitter.split("R&B/Soul") == ["R&B/Soul"])
        #expect(LocalGenreSplitter.split("Hip-Hop/Rap") == ["Hip-Hop/Rap"])
        #expect(LocalGenreSplitter.split("Singer/Songwriter") == ["Singer/Songwriter"])

        // Explicit delimiters split
        #expect(LocalGenreSplitter.split("Rock; Pop; Jazz") == ["Rock", "Pop", "Jazz"])
        #expect(LocalGenreSplitter.split("Rock, Pop, Jazz") == ["Rock", "Pop", "Jazz"])
        #expect(LocalGenreSplitter.split("Rock|Pop|Jazz") == ["Rock", "Pop", "Jazz"])
        #expect(LocalGenreSplitter.split("Rock\0Pop\0Jazz") == ["Rock", "Pop", "Jazz"])
        #expect(LocalGenreSplitter.split("Rock // Pop // Jazz") == ["Rock", "Pop", "Jazz"])
        #expect(LocalGenreSplitter.split("Rock//Pop") == ["Rock", "Pop"])
        #expect(LocalGenreSplitter.split("Rock / Pop / Jazz") == ["Rock", "Pop", "Jazz"])

        // Mixed compound + explicit delimiter
        #expect(LocalGenreSplitter.split("R&B/Soul; Hip-Hop/Rap, Pop") == ["R&B/Soul", "Hip-Hop/Rap", "Pop"])

        // Edge delimiter trimming and case-insensitive dedup preserving first-seen casing
        #expect(LocalGenreSplitter.split(",Rock; rock; ROCK; /Pop/") == ["Rock", "Pop"])
        #expect(LocalGenreSplitter.split("Electronic / electronic // Ambient") == ["Electronic", "Ambient"])
    }

    // MARK: - v1.32.0 Queue Engine FIFO Rules

    @Test("Play Next inserts at head and Add to Queue appends FIFO to .userQueue ahead of .context and .autoplay")
    func queueEnginePlayNextAndAddToQueueFifo() {
        let context = (1...3).map { sampleSong("ctx-\($0)") }
        var state = QueueEngine.startContext(songs: context, startIndex: 0)
        state = QueueEngine.appendAutoplay([sampleSong("auto-1")], in: state)

        // Add to queue inserts FIFO before upcoming context
        state = QueueEngine.addToQueue(sampleSong("q-1"), in: state)
        state = QueueEngine.addToQueue(sampleSong("q-2"), in: state)
        #expect(state.items.map(\.videoId) == ["ctx-1", "q-1", "q-2", "ctx-2", "ctx-3", "auto-1"])
        #expect(state.items[1].queueTier == .userQueue)
        #expect(state.items[2].queueTier == .userQueue)

        // Play Next inserts at head (right after current), ahead of existing userQueue
        state = QueueEngine.playNext(sampleSong("next-1"), in: state)
        state = QueueEngine.playNext(sampleSong("next-2"), in: state)
        #expect(state.items.map(\.videoId) == ["ctx-1", "next-2", "next-1", "q-1", "q-2", "ctx-2", "ctx-3", "auto-1"])

        // Another Add to Queue appends to the tail of the userQueue block, still before ctx-2
        state = QueueEngine.addToQueue(sampleSong("q-3"), in: state)
        #expect(state.items.map(\.videoId) == ["ctx-1", "next-2", "next-1", "q-1", "q-2", "q-3", "ctx-2", "ctx-3", "auto-1"])
        for idx in 1...5 {
            #expect(state.items[idx].queueTier == .userQueue)
        }
        #expect(state.items[6].queueTier == .context)
        #expect(state.items[8].queueTier == .autoplay)
    }

    @Test("Both Play Next and Add to Queue stay pinned ahead of shuffled context tracks")
    func queueEnginePinsUserQueueAcrossShuffle() {
        let context = (1...10).map { sampleSong("ctx-\($0)") }
        var state = QueueEngine.startContext(songs: context, startIndex: 0)
        state = QueueEngine.addToQueue(sampleSong("q-1"), in: state)
        state = QueueEngine.addToQueue(sampleSong("q-2"), in: state)
        state = QueueEngine.playNext(sampleSong("next-1"), in: state)

        let shuffled = QueueEngine.toggleShuffle(in: state)
        #expect(shuffled.isShuffled)
        #expect(Array(shuffled.items.prefix(4).map(\.videoId)) == ["ctx-1", "next-1", "q-1", "q-2"])

        let restored = QueueEngine.toggleShuffle(in: shuffled)
        #expect(!restored.isShuffled)
        #expect(Array(restored.items.prefix(4).map(\.videoId)) == ["ctx-1", "next-1", "q-1", "q-2"])
        #expect(Array(restored.items.dropFirst(4).map(\.videoId)) == (2...10).map { "ctx-\($0)" })
    }

    @Test("findUserQueueInsertionIndex places addToQueue before legacy .appendQueue entries")
    func findUserQueueInsertionIndexBeforeLegacyAppend() {
        var ctx1 = sampleSong("ctx-1"); ctx1.queueTier = .context
        var u1 = sampleSong("u-1"); u1.queueTier = .userQueue
        var legacy = sampleSong("legacy-1"); legacy.queueTier = .appendQueue
        var ctx2 = sampleSong("ctx-2"); ctx2.queueTier = .context
        let timeline = [ctx1, u1, legacy, ctx2]

        #expect(QueueEngine.findUserQueueInsertionIndex(timeline: timeline, currentIndex: 0, isNext: true) == 1)
        #expect(QueueEngine.findUserQueueInsertionIndex(timeline: timeline, currentIndex: 0, isNext: false) == 2)
    }

    // MARK: - Global Lyrics Offset & Backup Round-Trip

    @Test("AppSettings clamps globalLyricsOffsetMs and combines with per-song offset within ±5000 ms")
    @MainActor
    func globalLyricsOffsetClamping() {
        let suiteName = "rechord.test.v132.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        #expect(settings.globalLyricsOffsetMs == 0)

        settings.globalLyricsOffsetMs = 9_999
        #expect(settings.globalLyricsOffsetMs == AppSettings.maxLyricsOffsetMs)
        #expect(settings.globalLyricsOffsetMs == 5_000)

        settings.globalLyricsOffsetMs = -9_999
        #expect(settings.globalLyricsOffsetMs == AppSettings.minLyricsOffsetMs)
        #expect(settings.globalLyricsOffsetMs == -5_000)

        settings.globalLyricsOffsetMs = 1_200
        #expect(settings.effectiveLyricsOffsetMs(perSongMs: 300) == 1_500)
        #expect(settings.effectiveLyricsOffsetMs(perSongMs: 4_500) == 5_000)
        // Per-song offset is clamped to ±5000 ms before combining (1200 + (-5000) = -3800)
        #expect(settings.effectiveLyricsOffsetMs(perSongMs: -8_000) == -3_800)
        #expect(settings.effectiveLyricsOffsetMs(perSongMs: Int64.max) == 5_000)

        // Reload from same UserDefaults
        let reloaded = AppSettings(defaults: defaults)
        #expect(reloaded.globalLyricsOffsetMs == 1_200)

        // Combined negative sum clamps at -5000 ms
        settings.globalLyricsOffsetMs = -1_200
        #expect(settings.effectiveLyricsOffsetMs(perSongMs: -4_500) == -5_000)
        #expect(settings.effectiveLyricsOffsetMs(perSongMs: Int64.min) == -5_000)
    }

    @Test("ReChordBackupCodec v1 round-trips globalLyricsOffsetMs and accepts Android lyrics_offset_ms alias")
    @MainActor
    func backupRoundTripsGlobalLyricsOffset() throws {
        let suiteName = "rechord.test.backup.v132.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempStatsDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord_v132_stats_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempStatsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempStatsDir) }

        let sourceSettings = AppSettings(defaults: defaults)
        sourceSettings.globalLyricsOffsetMs = -750
        let srcStats = ListeningStatsStore(storageURL: tempStatsDir.appendingPathComponent("src_stats.json"))
        let snapshot = ReChordBackupCodec.exportSnapshot(settings: sourceSettings, stats: srcStats)
        let data = try ReChordBackupCodec.encode(snapshot)
        let decoded = try ReChordBackupCodec.decode(data)

        let targetSuite = "rechord.test.backup.restore.\(UUID().uuidString)"
        let targetDefaults = UserDefaults(suiteName: targetSuite)!
        defer { targetDefaults.removePersistentDomain(forName: targetSuite) }
        let targetSettings = AppSettings(defaults: targetDefaults)
        let targetStats = ListeningStatsStore(storageURL: tempStatsDir.appendingPathComponent("dst_stats.json"))

        _ = ReChordBackupCodec.apply(decoded, to: targetSettings, stats: targetStats)
        #expect(targetSettings.globalLyricsOffsetMs == -750)

        // Android backup alias `lyrics_offset_ms` + clamping check
        let aliasPayload = """
        {
          "app": "rechord",
          "version": 1,
          "versionName": "1.32.0",
          "exportedAt": "2026-12-24T00:00:00Z",
          "settings": {
            "lyrics_offset_ms": { "type": "int", "value": "12345" }
          },
          "listening": []
        }
        """.data(using: .utf8)!
        let aliasDecoded = try ReChordBackupCodec.decode(aliasPayload)
        _ = ReChordBackupCodec.apply(aliasDecoded, to: targetSettings, stats: targetStats)
        #expect(targetSettings.globalLyricsOffsetMs == 5_000)
    }

    // MARK: - Speaker Cone Redraw Threshold

    @Test("SpeakerDriverGeometry.coneMoved skips sub-quarter-pixel changes and handles edge values")
    func speakerConeMovedThreshold() {
        // 100 px travel: 0.002 delta = 0.20 px (< 0.25) -> false
        #expect(SpeakerDriverGeometry.coneMoved(shown: 0.5, next: 0.502, travelPx: 100.0) == false)
        // 100 px travel: 0.003 delta = 0.30 px (>= 0.25) -> true
        #expect(SpeakerDriverGeometry.coneMoved(shown: 0.5, next: 0.503, travelPx: 100.0) == true)
        // Exact boundary 0.25 px -> true
        #expect(SpeakerDriverGeometry.coneMoved(shown: 0.0, next: 0.0025, travelPx: 100.0) == true)
        // Zero / negative / non-finite travel returns true (fail-open to redraw)
        #expect(SpeakerDriverGeometry.coneMoved(shown: 0.0, next: 0.0, travelPx: 0.0) == true)
        #expect(SpeakerDriverGeometry.coneMoved(shown: 0.0, next: 0.0, travelPx: -5.0) == true)
        // Non-finite next is rejected so NaN never poisons shown state; non-finite shown heals to finite next
        #expect(SpeakerDriverGeometry.coneMoved(shown: 0.0, next: .nan, travelPx: 100.0) == false)
        #expect(SpeakerDriverGeometry.coneMoved(shown: .nan, next: 0.0, travelPx: 100.0) == true)
    }
}
