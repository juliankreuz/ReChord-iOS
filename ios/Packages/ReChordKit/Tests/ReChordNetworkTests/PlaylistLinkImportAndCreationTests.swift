// ReChordNetworkTests — Unit tests for multi-service playlist link parsing, HTML extraction,
// optimistic playlist creation, and local fallback storage.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Testing
@testable import ReChordCore
@testable import ReChordNetwork

@Suite("Playlist Link Import & Creation Tests")
struct PlaylistLinkImportAndCreationTests {
    @Test("Extracts valid Spotify playlist IDs from URLs and URIs")
    func spotifyLinkExtraction() {
        #expect(
            PlaylistLinkImporter.extractSpotifyPlaylistId(
                from: "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M?si=abc123"
            ) == "37i9dQZF1DXcBWIGoYBM5M"
        )
        #expect(
            PlaylistLinkImporter.extractSpotifyPlaylistId(
                from: "https://open.spotify.com/intl-es/playlist/37i9dQZF1DXcBWIGoYBM5M"
            ) == "37i9dQZF1DXcBWIGoYBM5M"
        )
        #expect(
            PlaylistLinkImporter.extractSpotifyPlaylistId(
                from: "spotify:playlist:37i9dQZF1DXcBWIGoYBM5M"
            ) == "37i9dQZF1DXcBWIGoYBM5M"
        )
        #expect(PlaylistLinkImporter.extractSpotifyPlaylistId(from: "https://open.spotify.com/playlist/tooShort") == nil)
        #expect(PlaylistLinkImporter.extractSpotifyPlaylistId(from: "https://evil.example.com/playlist/37i9dQZF1DXcBWIGoYBM5M") == nil)
    }

    @Test("Extracts YouTube playlist IDs and rejects RD radio mixes")
    func youtubeLinkExtraction() {
        #expect(
            PlaylistLinkImporter.extractYouTubePlaylistId(
                from: "https://music.youtube.com/playlist?list=PL1234567890abcdef"
            ) == "PL1234567890abcdef"
        )
        #expect(
            PlaylistLinkImporter.extractYouTubePlaylistId(
                from: "https://www.youtube.com/playlist?list=OLAK5uy_k12345"
            ) == "OLAK5uy_k12345"
        )
        #expect(
            PlaylistLinkImporter.extractYouTubePlaylistId(
                from: "https://music.youtube.com/playlist?list=RDCLAK5uy_radio"
            ) == nil
        )
        #expect(
            PlaylistLinkImporter.extractYouTubePlaylistId(
                from: "http://music.youtube.com/playlist?list=PL12345"
            ) == nil
        )
    }

    @Test("Validates Apple Music playlist URLs")
    func appleMusicLinkValidation() throws {
        let valid1 = try #require(URL(string: "https://music.apple.com/us/playlist/today-hits/pl.f4d106fed2bd41149aaacabb233eb5eb"))
        let valid2 = try #require(URL(string: "https://music.apple.com/gb/playlist/chill/pl.u-abc123XYZ"))
        let invalidAlbum = try #require(URL(string: "https://music.apple.com/us/album/foo/12345"))
        let invalidHost = try #require(URL(string: "https://example.com/us/playlist/foo/pl.12345"))

        #expect(PlaylistLinkImporter.isAppleMusicPlaylistURL(valid1))
        #expect(PlaylistLinkImporter.isAppleMusicPlaylistURL(valid2))
        #expect(!PlaylistLinkImporter.isAppleMusicPlaylistURL(invalidAlbum))
        #expect(!PlaylistLinkImporter.isAppleMusicPlaylistURL(invalidHost))
    }

    @Test("Parses Spotify embed __NEXT_DATA__ HTML")
    func spotifyEmbedHTMLParsing() throws {
        let html = """
        <html><body>
        <script id="__NEXT_DATA__" type="application/json">
        {
          "props": {
            "pageProps": {
              "state": {
                "data": {
                  "entity": {
                    "name": "Late Night Coding",
                    "trackList": [
                      { "title": "Nightcall", "subtitle": "Kavinsky", "duration": 258000 },
                      { "title": "Resonance", "artists": [{ "name": "HOME" }], "durationMs": 212000 }
                    ]
                  }
                },
                "settings": {
                  "session": { "accessToken": "anon_tok_123" }
                }
              }
            }
          }
        }
        </script>
        </body></html>
        """

        let parsed = try PlaylistLinkImporter.parseSpotifyEmbedHTML(html)
        #expect(parsed.title == "Late Night Coding")
        #expect(parsed.accessToken == "anon_tok_123")
        #expect(parsed.tracks.count == 2)
        #expect(parsed.tracks[0] == PlaylistImportTrack(title: "Nightcall", artist: "Kavinsky", durationMs: 258_000))
        #expect(parsed.tracks[1] == PlaylistImportTrack(title: "Resonance", artist: "HOME", durationMs: 212_000))

        #expect(throws: PlaylistLinkImportError.self) {
            _ = try PlaylistLinkImporter.parseSpotifyEmbedHTML("<html>no script</html>")
        }
    }

    @Test("Parses Apple Music serialized-server-data HTML and flags partial playlists")
    func appleMusicHTMLParsing() throws {
        let html = """
        <html><body>
        <script type="application/json" id="serialized-server-data">
        [
          {
            "data": {
              "sections": [
                {
                  "itemKind": "containerDetailHeaderLockup",
                  "items": [
                    { "title": "Acoustic Mornings", "trackCount": 25 }
                  ]
                },
                {
                  "itemKind": "trackLockup",
                  "items": [
                    { "title": "Holocene", "artistName": "Bon Iver", "duration": 336000 },
                    { "title": "Bloom", "subtitleLinks": [{ "title": "The Paper Kites" }], "duration": "210000" }
                  ]
                }
              ]
            }
          }
        ]
        </script>
        </body></html>
        """

        let parsed = try PlaylistLinkImporter.parseAppleMusicHTML(html)
        #expect(parsed.title == "Acoustic Mornings")
        #expect(parsed.partial == true)
        #expect(parsed.tracks.count == 2)
        #expect(parsed.tracks[0] == PlaylistImportTrack(title: "Holocene", artist: "Bon Iver", durationMs: 336_000))
        #expect(parsed.tracks[1] == PlaylistImportTrack(title: "Bloom", artist: "The Paper Kites", durationMs: 210_000))
    }

    @Test("publishCreatedPlaylist prepends to Playlists shelf and seeds membership")
    @MainActor
    func optimisticPlaylistPublication() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord_online_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let importedStore = ImportedPlaylistStore(storageURL: dir.appendingPathComponent("imported.json"))
        let store = OnlineMusicStore(importedPlaylists: importedStore)
        let track = Song(videoId: "vid_abc", title: "Sunset", artist: "The Midnight", durationSeconds: 200)

        let col1 = store.publishCreatedPlaylist(playlistId: "PL_TEST_1", title: "Road Trip", songs: [track])
        #expect(col1.browseId == "VLPL_TEST_1")
        #expect(store.libraryShelves.first?.id == "FEmusic_liked_playlists")
        #expect(store.libraryShelves.first?.items.count == 1)
        #expect(store.playlistMembership.contains(videoId: "vid_abc", in: "PL_TEST_1"))

        // Re-publishing same playlist ID replaces rather than duplicating.
        _ = store.publishCreatedPlaylist(playlistId: "VLPL_TEST_1", title: "Road Trip Updated", songs: [track])
        #expect(store.libraryShelves.first?.items.count == 1)
        #expect(store.libraryShelves.first?.items.first?.title == "Road Trip Updated")
    }

    @Test("createPlaylistWithImportedSongs falls back to on-device storage when signed out")
    @MainActor
    func signedOutImportSavesLocally() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord_import_fallback_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let importedStore = ImportedPlaylistStore(storageURL: dir.appendingPathComponent("imported.json"))
        let store = OnlineMusicStore(importedPlaylists: importedStore)
        let s1 = Song(videoId: "v1", title: "One", artist: "Artist", durationSeconds: 180)
        let s2 = Song(videoId: "v2", title: "Two", artist: "Artist", durationSeconds: 190)

        let result = await store.createPlaylistWithImportedSongs(
            title: "My Import",
            privacy: .private,
            songs: [s1, s1, s2]
        )

        #expect(result.savedLocally == true)
        #expect(result.addedCount == 2)
        #expect(result.localPlaylist?.songs.map(\.videoId) == ["v1", "v2"])
        #expect(store.importedPlaylists.playlists.count == 1)
        #expect(result.browseId == store.importedPlaylists.playlists.first?.browseId)
    }
}
