// ReChordCoreTests — Unit tests for CanvasArtwork, animated cover art settings/backup round-trip,
// and QueueEngine.buildOneOffQueue (Search queue isolation parity).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Testing
@testable import ReChordCore

@Suite("CanvasArtwork, Animated Settings & One-Off Queue Parity")
struct FiveFixesCoreTests {

    @Test("CanvasArtwork selects portrait vs square URL and walks fallback chain without loops")
    func canvasArtworkPreferredAndFallbackChain() throws {
        let square = try #require(URL(string: "https://example.com/square.m3u8"))
        let portrait = try #require(URL(string: "https://example.com/portrait.m3u8"))
        let fallback = try #require(URL(string: "https://example.com/raw.m3u8"))

        let art = CanvasArtwork(
            url: square,
            fallbackURL: fallback,
            portraitURL: portrait,
            title: "Track",
            artist: "Artist",
            source: .apple
        )

        #expect(art.preferredURL(preferPortrait: true) == portrait)
        #expect(art.preferredURL(preferPortrait: false) == square)

        // Portrait fails -> falls back to square -> square fails -> falls back to explicit fallback -> stops.
        #expect(art.nextFallbackURL(after: portrait) == square)
        #expect(art.nextFallbackURL(after: square) == fallback)
        #expect(art.nextFallbackURL(after: fallback) == nil)
    }

    @Test("CanvasArtwork without portraitURL returns square URL even when preferPortrait is true")
    func canvasArtworkWithoutPortrait() throws {
        let square = try #require(URL(string: "https://example.com/square.mp4"))
        let art = CanvasArtwork(url: square, source: .tidal)

        #expect(art.preferredURL(preferPortrait: true) == square)
        #expect(art.nextFallbackURL(after: square) == nil)
    }

    @Test("CanvasArtwork cleans YouTube Music packaging noise and verifies matches including - EP/- Single and Unicode")
    func canvasArtworkCleanupAndMatching() throws {
        #expect(CanvasArtwork.cleanTitleForLookup("01 - Blinding Lights (Official Video) | 4K") == "Blinding Lights")
        #expect(CanvasArtwork.cleanTitleForLookup("Something [Official Audio]") == "Something")
        #expect(CanvasArtwork.cleanArtistForLookup("The Weeknd feat. Daft Punk") == "The Weeknd")
        #expect(CanvasArtwork.cleanArtistForLookup("NAYEON; TWICE") == "NAYEON")

        let url = try #require(URL(string: "https://mvod.itunes.apple.com/square.m3u8"))
        let nayeonEP = CanvasArtwork(
            url: url,
            title: "Something",
            artist: "NAYEON",
            album: "NA - EP",
            source: .apple
        )
        #expect(nayeonEP.matches(wantTitle: "Something (Official Audio)", wantArtist: "NAYEON", wantAlbum: "NA") == true)
        #expect(nayeonEP.matches(wantTitle: "Something", wantArtist: "NAYEON", wantAlbum: "Different Album") == false)
        #expect(nayeonEP.matches(wantTitle: "ABCD", wantArtist: "NAYEON", wantAlbum: "NA") == false)
        #expect(nayeonEP.matches(wantTitle: "Something", wantArtist: "Other Artist", wantAlbum: "NA") == false)

        let korean = CanvasArtwork(
            url: url,
            title: "밤편지",
            artist: "아이유",
            album: "Palette",
            source: .apple
        )
        #expect(korean.matches(wantTitle: "밤편지 (Official Video)", wantArtist: "아이유", wantAlbum: "Palette") == true)
        #expect(korean.matches(wantTitle: "좋은 날", wantArtist: "아이유", wantAlbum: "Palette") == false)
    }

    @Test("AppSettings and ReChordBackupCodec preserve animated cover art preferences in v1 backup")
    @MainActor
    func animatedCoverArtSettingsBackupRoundTrip() throws {
        let suiteName = "com.rechord.tests.canvas.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        #expect(settings.animatedCoverArt == true)
        #expect(settings.posterAnimatedArtwork == true)
        #expect(settings.canvasOverCellular == false)

        settings.animatedCoverArt = false
        settings.posterAnimatedArtwork = false
        settings.canvasOverCellular = true

        let tempStatsDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord_canvas_stats_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempStatsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempStatsDir) }

        let srcStats = ListeningStatsStore(storageURL: tempStatsDir.appendingPathComponent("src_stats.json"))
        let snapshot = ReChordBackupCodec.exportSnapshot(settings: settings, stats: srcStats)
        let data = try ReChordBackupCodec.encode(snapshot)
        let decoded = try ReChordBackupCodec.decode(data)

        let restoredSuiteName = "com.rechord.tests.canvas.restore.\(UUID().uuidString)"
        let restoredDefaults = try #require(UserDefaults(suiteName: restoredSuiteName))
        defer { restoredDefaults.removePersistentDomain(forName: restoredSuiteName) }

        let restoredSettings = AppSettings(defaults: restoredDefaults)
        let dstStats = ListeningStatsStore(storageURL: tempStatsDir.appendingPathComponent("dst_stats.json"))
        _ = ReChordBackupCodec.apply(decoded, to: restoredSettings, stats: dstStats)

        #expect(restoredSettings.animatedCoverArt == false)
        #expect(restoredSettings.posterAnimatedArtwork == false)
        #expect(restoredSettings.canvasOverCellular == true)
    }

    @Test("QueueEngine.buildOneOffQueue plays tapped song alone while keeping upcoming user queue and dropping old context/videos")
    func oneOffQueueIsolatesTappedSongAndPreservesUserQueue() {
        let ctx1 = Song(videoId: "ctx1", title: "Old Context 1", artist: "Artist A")
        let ctx2 = Song(videoId: "ctx2", title: "Old Context Video", artist: "Artist B", isVideo: true)
        let userQueued = Song(videoId: "usr1", title: "Up Next Pick", artist: "Artist C")
        let appended = Song(videoId: "app1", title: "Added To Queue", artist: "Artist D")
        let autoplay = Song(videoId: "auto1", title: "Old Autoplay", artist: "Artist E")
        let tapped = Song(videoId: "tap1", title: "Search Song", artist: "Artist F")

        var existing = QueueEngine.startContext(songs: [ctx1, ctx2], startIndex: 0)
        existing = QueueEngine.playNext(userQueued, in: existing)
        existing = QueueEngine.addToQueue(appended, in: existing)
        existing = QueueEngine.appendAutoplay([autoplay], in: existing)

        let next = QueueEngine.buildOneOffQueue(from: existing, tappedSong: tapped)
        #expect(next.currentIndex == 0)
        #expect(next.items.map(\.videoId) == ["tap1", "usr1", "app1"])
        #expect(next.items.map(\.queueTier) == [.context, .userQueue, .userQueue])
        #expect(next.items.contains(where: { $0.isVideo }) == false)
    }

    @Test("QueueEngine.buildOneOffQueue skips already-played user-queued items behind currentIndex")
    func oneOffQueueDropsPastUserQueueItems() {
        let pastUser = Song(videoId: "past", title: "Already Played", artist: "Artist", queueTier: .userQueue)
        let current = Song(videoId: "curr", title: "Current", artist: "Artist", queueTier: .context)
        let futureUser = Song(videoId: "fut", title: "Future Queue", artist: "Artist", queueTier: .userQueue)
        let tapped = Song(videoId: "tap", title: "New Pick", artist: "Artist")

        let existing = QueueState(
            items: [pastUser, current, futureUser],
            currentIndex: 1
        )

        let next = QueueEngine.buildOneOffQueue(from: existing, tappedSong: tapped)
        #expect(next.items.map(\.videoId) == ["tap", "fut"])
        #expect(next.items.map(\.queueTier) == [.context, .userQueue])
    }
}
