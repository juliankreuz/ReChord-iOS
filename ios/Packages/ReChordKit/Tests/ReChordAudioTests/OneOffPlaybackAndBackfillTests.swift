// ReChordAudioTests — Unit tests for ReChordPlayerEngine.playOneOff queue isolation
// and stream-resolution metadata backfill for "Unknown Artist".
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Testing
@testable import ReChordAudio
@testable import ReChordCore

@Suite("One-Off Search Playback & Metadata Backfill")
struct FiveFixesAudioTests {

    @Test("ReChordPlayerEngine.playOneOff keeps upcoming user queue and excludes old search/context items")
    @MainActor
    func playOneOffPreservesUserQueueOnly() throws {
        let suiteName = "com.rechord.tests.oneoff.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        let engine = ReChordPlayerEngine(settings: settings)

        let oldSong = Song(videoId: "old1", title: "Old Track", artist: "Old Artist")
        let oldVideo = Song(videoId: "vid1", title: "Old Video", artist: "Old Artist", isVideo: true)
        let userQueued = Song(videoId: "uq1", title: "User Queued", artist: "Queued Artist")
        let tapped = Song(videoId: "tap1", title: "Tapped Search Song", artist: "Search Artist")

        engine.playCollection([oldSong, oldVideo], startIndex: 0)
        engine.playNext(userQueued)
        engine.playOneOff(tapped)

        #expect(engine.queue.currentIndex == 0)
        #expect(engine.queue.items.map(\.videoId) == ["tap1", "uq1"])
        #expect(engine.queue.items.map(\.queueTier) == [.context, .userQueue])
        #expect(engine.queue.items.contains(where: { $0.isVideo }) == false)
    }

    @Test("ReChordPlayerEngine.backfillMetadataIfNeeded replaces Unknown Artist and preserves real artist")
    @MainActor
    func backfillReplacesUnknownArtistOnly() throws {
        let suiteName = "com.rechord.tests.backfill.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        let engine = ReChordPlayerEngine(settings: settings)

        let unknownSong = Song(videoId: "meta1", title: "Mystery Song", artist: "Unknown Artist")
        engine.playOneOff(unknownSong)

        let streamURL = try #require(URL(string: "https://example.com/audio.m4a"))
        let resolved = RemoteAudioSource(
            url: streamURL,
            resolvedAuthor: "Daft Punk",
            resolvedTitle: "Mystery Song"
        )

        let updated = engine.backfillMetadataIfNeeded(for: unknownSong, from: resolved)
        #expect(updated.artist == "Daft Punk")
        #expect(engine.currentSong?.artist == "Daft Punk")

        // Already-populated valid artist must NOT be overwritten.
        let validSong = Song(videoId: "meta2", title: "Known Song", artist: "The Weeknd")
        engine.playOneOff(validSong)
        let unchanged = engine.backfillMetadataIfNeeded(for: validSong, from: resolved)
        #expect(unchanged.artist == "The Weeknd")
        #expect(engine.currentSong?.artist == "The Weeknd")
    }

    @Test("ReChordPlayerEngine.backfillMetadataIfNeeded inherits and upgrades resolved artwork URLs across sources")
    @MainActor
    func backfillInheritsAndUpgradesArtworkURL() throws {
        let suiteName = "com.rechord.tests.backfill.art.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        let engine = ReChordPlayerEngine(settings: settings, deferAudioSetup: true)

        // 1. Missing thumbnail inherits resolved HTTPS-upgraded artwork URL
        let artless = Song(videoId: "art1", title: "Track One", artist: "Artist", thumbnailURL: nil)
        engine.playOneOff(artless)
        let streamURL = try #require(URL(string: "https://example.com/audio.flac"))
        let httpCover = try #require(URL(string: "http://static.qobuz.com/images/covers/ab/cd/cover_600.jpg"))
        let resolvedQobuz = RemoteAudioSource(
            url: streamURL,
            sourceKind: .qobuz,
            resolvedArtworkURL: httpCover
        )
        let filled = engine.backfillMetadataIfNeeded(for: artless, from: resolvedQobuz)
        #expect(filled.thumbnailURL?.absoluteString == "https://static.qobuz.com/images/covers/ab/cd/cover_600.jpg")
        #expect(engine.currentSong?.thumbnailURL?.absoluteString == "https://static.qobuz.com/images/covers/ab/cd/cover_600.jpg")

        // 2. Qobuz/Addon upgrade replaces lower-res YouTube cover with hi-res Qobuz cover
        let ytCover = try #require(URL(string: "https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg"))
        let ytSong = Song(videoId: "dQw4w9WgXcQ", title: "Track Two", artist: "Artist", thumbnailURL: ytCover)
        engine.playOneOff(ytSong)
        let upgraded = engine.backfillMetadataIfNeeded(for: ytSong, from: resolvedQobuz)
        #expect(upgraded.thumbnailURL?.absoluteString == "https://static.qobuz.com/images/covers/ab/cd/cover_600.jpg")
    }
}
