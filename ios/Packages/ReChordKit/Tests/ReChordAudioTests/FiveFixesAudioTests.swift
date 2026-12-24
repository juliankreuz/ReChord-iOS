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
}
