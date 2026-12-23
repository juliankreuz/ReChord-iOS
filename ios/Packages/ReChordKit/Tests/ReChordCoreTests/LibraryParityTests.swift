// ReChordCoreTests — Unit tests for Replay credit cards, PlaylistPrivacy, and ImportedPlaylistStore.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Testing
@testable import ReChordCore

@Suite("Library Parity Core Tests")
struct LibraryParityTests {
    @Test("PlaylistPrivacy cases and API values match YouTube Music")
    func playlistPrivacyValues() {
        #expect(PlaylistPrivacy.allCases == [.private, .unlisted, .public])
        #expect(PlaylistPrivacy.private.apiValue == "PRIVATE")
        #expect(PlaylistPrivacy.unlisted.apiValue == "UNLISTED")
        #expect(PlaylistPrivacy.public.apiValue == "PUBLIC")
        #expect(PlaylistPrivacy.private.localizationKey == "playlist_privacy_private")
        #expect(PlaylistPrivacy.unlisted.localizationKey == "playlist_privacy_unlisted")
        #expect(PlaylistPrivacy.public.localizationKey == "playlist_privacy_public")
    }

    @Test("ReplaySummary formatters match Android ReplayModel formatting")
    func replaySummaryFormatters() {
        #expect(ReplaySummary.formatMinutes(seconds: 0) == "0")
        #expect(ReplaySummary.formatMinutes(seconds: 3_660) == "61")
        #expect(ReplaySummary.formatMinutes(seconds: 75_000) == "1,250")
        #expect(ReplaySummary.formatMinutes(seconds: -50) == "0")
        #expect(ReplaySummary.formatMinutes(seconds: .nan) == "0")

        #expect(ReplaySummary.formatListeningDuration(seconds: 45 * 60) == "45 min")
        #expect(ReplaySummary.formatListeningDuration(seconds: 125 * 60) == "2h 5m")
        #expect(ReplaySummary.formatListeningDuration(seconds: 1_500 * 60) == "1,500 min")

        #expect(ReplaySummary.formatMemberSince(monthKey: "2026-04") == "04/26")
        #expect(ReplaySummary.formatMemberSince(monthKey: "2025-12") == "12/25")
        #expect(ReplaySummary.formatMemberSince(monthKey: "2026-13") == nil)
        #expect(ReplaySummary.formatMemberSince(monthKey: "bad") == nil)
    }

    @Test("ReplaySummary heroCards orders 4 cards and omits empty categories")
    func replayHeroCardsOrderingAndOmission() {
        let empty = ReplaySummary(
            totalPlays: 0,
            totalMinutes: 0,
            monthCount: 0,
            topTracks: [],
            topArtists: []
        )
        #expect(empty.isEmpty)
        #expect(empty.heroCards().isEmpty)

        let artURL = URL(string: "https://example.com/art.jpg")
        let songEntry = ListeningEntry(
            videoId: "vid1",
            title: "Midnight City",
            artist: "M83",
            albumName: "Hurry Up, We're Dreaming",
            thumbnailURL: artURL,
            playCount: 12,
            totalSeconds: 2_880
        )
        let artistSummary = ArtistListenSummary(
            artist: "M83",
            playCount: 12,
            totalSeconds: 2_880,
            artworkURL: artURL
        )
        let albumSummary = AlbumListenSummary(
            albumName: "Hurry Up, We're Dreaming",
            artist: "M83",
            artworkURL: artURL,
            playCount: 12,
            totalSeconds: 2_880
        )

        let fullSummary = ReplaySummary(
            totalPlays: 12,
            totalMinutes: 48,
            monthCount: 1,
            topTracks: [songEntry],
            topArtists: [artistSummary],
            topAlbums: [albumSummary],
            totalSeconds: 2_880,
            memberSince: "04/26"
        )

        let fullCards = fullSummary.heroCards()
        #expect(fullCards.map(\.kind) == [.minutes, .topSong, .topArtist, .topAlbum])
        #expect(fullCards[0].value == "48")
        #expect(fullCards[1].value == "Midnight City")
        #expect(fullCards[2].value == "M83")
        #expect(fullCards[3].value == "Hurry Up, We're Dreaming")

        let noAlbumSummary = ReplaySummary(
            totalPlays: 12,
            totalMinutes: 48,
            monthCount: 1,
            topTracks: [songEntry],
            topArtists: [artistSummary],
            topAlbums: [],
            totalSeconds: 2_880
        )
        #expect(noAlbumSummary.heroCards().map(\.kind) == [.minutes, .topSong, .topArtist])
    }

    @Test("ListeningStatsStore computes memberSince, topAlbums, and artist artwork")
    @MainActor
    func listeningStatsStoreReplayAggregation() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord_stats_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = ListeningStatsStore(storageURL: dir.appendingPathComponent("stats.json"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current

        let jan2025 = try #require(calendar.date(from: DateComponents(year: 2025, month: 1, day: 15)))
        let nov2026 = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 3)))

        let artA = URL(string: "https://example.com/a.jpg")
        let artB = URL(string: "https://example.com/b.jpg")
        let songA = Song(
            videoId: "a1",
            title: "Track A",
            artist: "Artist One",
            thumbnailURL: artA,
            durationSeconds: 240,
            albumName: "Album Alpha"
        )
        let songB = Song(
            videoId: "b1",
            title: "Track B",
            artist: "Artist Two",
            thumbnailURL: artB,
            durationSeconds: 180,
            albumName: "Album Beta"
        )

        store.recordPlay(song: songA, listenedSeconds: 240, at: nov2026)
        store.recordPlay(song: songA, listenedSeconds: 240, at: nov2026)
        store.recordPlay(song: songB, listenedSeconds: 180, at: jan2025)

        let summary = store.summary
        #expect(summary.totalPlays == 3)
        #expect(summary.totalSeconds == 660)
        #expect(summary.memberSince == "01/25")
        #expect(summary.topArtists.first?.artist == "Artist One")
        #expect(summary.topArtists.first?.artworkURL == artA)
        #expect(summary.topAlbums.first?.albumName == "Album Alpha")
        #expect(summary.topAlbums.first?.playCount == 2)
        #expect(summary.topAlbums.first?.artworkURL == artA)
    }

    @Test("ImportedPlaylistStore persists, renames, deletes, and protects corrupt files")
    @MainActor
    func importedPlaylistStoreLifecycleAndWriteLock() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord_imported_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("imported.json")
        let song = Song(videoId: "s1", title: "Sunset", artist: "The Midnight", durationSeconds: 210)

        let store1 = ImportedPlaylistStore(storageURL: fileURL)
        let saved = store1.savePlaylist(title: "   ", songs: [song])
        #expect(saved.title == "Imported Playlist")
        #expect(saved.browseId == "local:playlist:\(saved.id)")
        #expect(saved.artworkSong?.videoId == "s1")

        store1.renamePlaylist(id: saved.id, title: "Synthwave Drive")
        #expect(store1.playlists.first?.title == "Synthwave Drive")

        let store2 = ImportedPlaylistStore(storageURL: fileURL)
        #expect(store2.playlists.count == 1)
        #expect(store2.playlist(forBrowseId: saved.browseId)?.title == "Synthwave Drive")

        store2.deletePlaylist(id: saved.id)
        #expect(store2.playlists.isEmpty)

        let store3 = ImportedPlaylistStore(storageURL: fileURL)
        #expect(store3.playlists.isEmpty)

        // Corrupt file protection: writesLocked must preserve unreadable disk bytes.
        let corruptBytes = Data("{not valid json".utf8)
        try corruptBytes.write(to: fileURL)
        let corruptStore = ImportedPlaylistStore(storageURL: fileURL)
        #expect(corruptStore.playlists.isEmpty)
        _ = corruptStore.savePlaylist(title: "Should Not Clobber Disk", songs: [song])
        let diskAfter = try Data(contentsOf: fileURL)
        #expect(diskAfter == corruptBytes)
    }

    @Test("ListeningStatsStore deferred hydration merges pre-hydration plays and respects clears")
    @MainActor
    func listeningStatsDeferredHydrationMergesWithoutClobbering() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord_stats_deferred_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let statsURL = dir.appendingPathComponent("listening_stats_v1.json")
        let songDisk = Song(videoId: "disk1", title: "Disk Track", artist: "Artist A", durationSeconds: 180)
        let songEarly = Song(videoId: "early1", title: "Early Track", artist: "Artist B", durationSeconds: 200)
        let fixedDate = Date(timeIntervalSince1970: 1_765_000_000)

        let seedStore = ListeningStatsStore(storageURL: statsURL)
        seedStore.recordPlay(song: songDisk, listenedSeconds: 180, at: fixedDate)
        #expect(seedStore.buckets.first?.totalPlays == 1)

        // Deferred load starts empty (no sync disk I/O), records an early play before hydration,
        // and merges both disk + early plays cleanly without overwriting the file with partial state.
        let deferred = ListeningStatsStore(storageURL: statsURL, deferDiskLoad: true)
        #expect(deferred.buckets.isEmpty)
        #expect(deferred.recentPlays.isEmpty)

        deferred.recordPlay(song: songEarly, listenedSeconds: 200, at: fixedDate.addingTimeInterval(60))
        await deferred.hydrateFromDiskIfNeeded()

        #expect(deferred.summary.totalPlays == 2)
        #expect(deferred.recentPlays.count == 2)
        #expect(deferred.recentPlays.first?.song.videoId == "early1")

        // Reload synchronously to confirm the merged state was persisted cleanly.
        let verified = ListeningStatsStore(storageURL: statsURL)
        #expect(verified.summary.totalPlays == 2)
        #expect(verified.recentPlays.count == 2)

        // Clear before hydration must not resurrect disk stats.
        let clearedDeferred = ListeningStatsStore(storageURL: statsURL, deferDiskLoad: true)
        clearedDeferred.clearAll()
        await clearedDeferred.hydrateFromDiskIfNeeded()
        #expect(clearedDeferred.buckets.isEmpty)
        #expect(clearedDeferred.recentPlays.isEmpty)
    }

    @Test("ImportedPlaylistStore deferred hydration merges early saves and preserves corrupt files")
    @MainActor
    func importedPlaylistStoreDeferredHydrationSafety() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord_imported_deferred_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("imported.json")
        let song = Song(videoId: "s1", title: "Sunset", artist: "The Midnight", durationSeconds: 210)

        let seed = ImportedPlaylistStore(storageURL: fileURL)
        let persisted = seed.savePlaylist(title: "Persisted Mix", songs: [song])

        let deferred = ImportedPlaylistStore(storageURL: fileURL, deferDiskLoad: true)
        #expect(deferred.playlists.isEmpty)
        let early = deferred.savePlaylist(title: "Early Launch Mix", songs: [song])
        await deferred.hydrateFromDiskIfNeeded()

        #expect(deferred.playlists.count == 2)
        #expect(deferred.playlists.first?.id == early.id)
        #expect(deferred.playlists.contains(where: { $0.id == persisted.id }))

        let reloaded = ImportedPlaylistStore(storageURL: fileURL)
        #expect(reloaded.playlists.count == 2)

        // Corrupt file protection still holds under deferred hydration.
        let corruptBytes = Data("{corrupt".utf8)
        try corruptBytes.write(to: fileURL)
        let corruptDeferred = ImportedPlaylistStore(storageURL: fileURL, deferDiskLoad: true)
        _ = corruptDeferred.savePlaylist(title: "Must Not Overwrite", songs: [song])
        await corruptDeferred.hydrateFromDiskIfNeeded()
        let diskAfter = try Data(contentsOf: fileURL)
        #expect(diskAfter == corruptBytes)
    }
}
