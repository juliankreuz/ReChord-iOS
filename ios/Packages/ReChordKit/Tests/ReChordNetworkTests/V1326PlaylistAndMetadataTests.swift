// ReChordNetworkTests — Unit tests for v1.32.6 Playlist Link Import (#150: Qobuz, Deezer,
// URL extraction, positive-only cache, loose match) and Qobuz/Jellyfin releaseDate propagation (#92/#143).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Testing
@testable import ReChordCore
@testable import ReChordNetwork

@Suite("v1.32.6 Playlist Link Import (#150) & Release Date Metadata")
struct V1326PlaylistAndMetadataTests {

    private actor CallCounter {
        private(set) var count = 0
        func increment() { count += 1 }
    }

    @Test("extractSupportedUrl pulls clean playlist links out of share text and trailing punctuation")
    func extractSupportedUrlFromShareText() {
        let shareText = "Check out this playlist: https://open.qobuz.com/playlist/12345678! Enjoy."
        #expect(PlaylistLinkImporter.extractSupportedUrl(from: shareText) == "https://open.qobuz.com/playlist/12345678")

        let deezerShare = "Listen on Deezer (https://www.deezer.com/us/playlist/908622995)."
        #expect(PlaylistLinkImporter.extractSupportedUrl(from: deezerShare) == "https://www.deezer.com/us/playlist/908622995")

        let spotifyUri = "Here: spotify:playlist:37i9dQZF1DXcBWIGoYBM5M,"
        #expect(PlaylistLinkImporter.extractSupportedUrl(from: spotifyUri) == "spotify:playlist:37i9dQZF1DXcBWIGoYBM5M")

        #expect(PlaylistLinkImporter.isExternalPlaylistLink("https://open.qobuz.com/playlist/12345678") == true)
        #expect(PlaylistLinkImporter.isExternalPlaylistLink("https://dzr.page.link/abc123XYZ") == true)
        #expect(PlaylistLinkImporter.isExternalPlaylistLink("https://example.com/playlist/123") == false)
    }

    @Test("Extracts Qobuz and Deezer playlist IDs and detects Deezer short links")
    func qobuzAndDeezerIdExtraction() throws {
        #expect(PlaylistLinkImporter.extractQobuzPlaylistId(from: "https://open.qobuz.com/playlist/23456789") == "23456789")
        #expect(PlaylistLinkImporter.extractQobuzPlaylistId(from: "https://play.qobuz.com/playlist/98765432?foo=bar") == "98765432")
        #expect(PlaylistLinkImporter.extractQobuzPlaylistId(from: "https://evil.example.com/playlist/23456789") == nil)

        #expect(PlaylistLinkImporter.extractDeezerPlaylistId(from: "https://www.deezer.com/en/playlist/908622995") == "908622995")
        #expect(PlaylistLinkImporter.extractDeezerPlaylistId(from: "https://deezer.com/playlist/908622995") == "908622995")
        #expect(PlaylistLinkImporter.extractDeezerPlaylistId(from: "https://www.deezer.com/en/album/908622995") == nil)

        let shortURL = try #require(URL(string: "https://link.deezer.com/s/31abcDEF"))
        let badURL = try #require(URL(string: "https://example.com/s/31abcDEF"))
        #expect(PlaylistLinkImporter.isDeezerShortLinkURL(shortURL) == true)
        #expect(PlaylistLinkImporter.isDeezerShortLinkURL(badURL) == false)
    }

    @Test("Parses Deezer playlist JSON, next cursor, and private error 800")
    func deezerJsonParsing() throws {
        let validJSON = """
        {
          "title": "Audiophile Essentials",
          "nb_tracks": 2,
          "picture_xl": "https://cdn-images.dzcdn.net/cover-xl.jpg",
          "tracks": {
            "data": [
              { "title": "Time", "duration": 413, "artist": { "name": "Pink Floyd" } }
            ],
            "next": "https://api.deezer.com/playlist/123/tracks?index=1"
          }
        }
        """
        let page = try PlaylistLinkImporter.parseDeezerPlaylist(validJSON)
        #expect(page.title == "Audiophile Essentials")
        #expect(page.coverUrl == "https://cdn-images.dzcdn.net/cover-xl.jpg")
        #expect(page.expectedTotal == 2)
        #expect(page.nextUrl == "https://api.deezer.com/playlist/123/tracks?index=1")
        #expect(page.tracks.count == 1)
        #expect(page.tracks[0] == PlaylistImportTrack(title: "Time", artist: "Pink Floyd", durationMs: 413_000))

        let page2JSON = """
        {
          "data": [
            { "title": "Money", "duration": 382, "artist": { "name": "Pink Floyd" } }
          ]
        }
        """
        let nextResult = try PlaylistLinkImporter.parseDeezerTracksPage(page2JSON)
        #expect(nextResult.tracks.count == 1)
        #expect(nextResult.tracks[0].title == "Money")
        #expect(nextResult.nextUrl == nil)

        let privateJSON = """
        { "error": { "type": "DataException", "message": "no data", "code": 800 } }
        """
        #expect(throws: PlaylistLinkImportError.self) {
            _ = try PlaylistLinkImporter.parseDeezerPlaylist(privateJSON)
        }
    }

    @Test("Spotify embed detailed parser extracts coverUrl alongside tracks")
    func spotifyEmbedDetailedCover() throws {
        let html = """
        <html><body>
        <script id="__NEXT_DATA__" type="application/json">
        {
          "props": {
            "pageProps": {
              "state": {
                "data": {
                  "entity": {
                    "name": "Acoustic Morning",
                    "coverArt": {
                      "sources": [
                        { "url": "https://i.scdn.co/image/cover300", "width": 300 },
                        { "url": "https://i.scdn.co/image/cover640", "width": 640 }
                      ]
                    },
                    "trackList": [
                      { "title": "Holocene", "subtitle": "Bon Iver", "duration": 336000 }
                    ]
                  }
                }
              }
            }
          }
        }
        </script>
        </body></html>
        """
        let parsed = try PlaylistLinkImporter.parseSpotifyEmbedHTMLDetailed(html)
        #expect(parsed.title == "Acoustic Morning")
        #expect(parsed.coverUrl == "https://i.scdn.co/image/cover640")
        #expect(parsed.tracks.count == 1)
    }

    @Test("PlaylistMatchCache caches positive results only and never caches nil misses")
    func positiveOnlyMatchCache() async throws {
        let cache = PlaylistMatchCache()
        let counter = CallCounter()
        let hitSong = Song(videoId: "yt_hit", title: "Hit", artist: "Artist", thumbnailURL: nil)

        let firstMiss = try await cache.resolve(key: "miss_key", cachePositive: true) {
            await counter.increment()
            return nil
        }
        let secondMiss = try await cache.resolve(key: "miss_key", cachePositive: true) {
            await counter.increment()
            return hitSong
        }
        #expect(firstMiss == nil)
        #expect(secondMiss == hitSong)
        #expect(await counter.count == 2)

        // Positive result is cached; third call returns cached song without invoking operation.
        let cached = try await cache.resolve(key: "miss_key", cachePositive: true) {
            await counter.increment()
            return nil
        }
        #expect(cached == hitSong)
        #expect(await counter.count == 2)
    }

    @Test("QobuzTrack.Album decodes release_date_original and JellyfinConfig propagates releaseDate")
    func qobuzAndJellyfinReleaseDatePropagation() throws {
        let qobuzJSON = """
        {
          "id": 999,
          "title": "Daft Punk Track",
          "duration": 240,
          "album": {
            "id": "alb1",
            "title": "Random Access Memories",
            "release_date_original": "2013-05-17"
          }
        }
        """
        let decoded = try JSONDecoder().decode(QobuzTrack.self, from: Data(qobuzJSON.utf8))
        #expect(decoded.album?.releaseDateOriginal == "2013-05-17")

        let jellySong = JellyfinConfig.songFromFields(
            baseURL: "https://media.example.com",
            itemId: "item1",
            title: "Solar Power",
            artist: "Lorde",
            albumName: "Solar Power",
            albumArtist: "Lorde",
            runTimeTicks: 1_930_000_000,
            primaryImageTag: nil,
            albumId: "alb2",
            albumPrimaryImageTag: nil,
            container: "flac",
            genre: "Pop",
            year: 2021,
            releaseDate: "2021-08-20T00:00:00.0000000Z",
            sampleRateHz: 44_100,
            bitDepth: 16,
            channels: 2,
            discNumber: 1,
            trackNumber: 1
        )
        #expect(jellySong.releaseDate == "2021-08-20")
        #expect(jellySong.year == 2021)
    }
}
