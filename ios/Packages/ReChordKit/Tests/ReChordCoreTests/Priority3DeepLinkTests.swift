// ReChordCoreTests — Unit tests for single-App-ID `rechord://` and `rechord-preview://` deep-link parsing & Local Only gating.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Testing
@testable import ReChordCore

@Suite("Priority 3 — rechord:// Deep-Link Parser & Security")
struct Priority3DeepLinkTests {

    @Test("Party deep links parse path and query variants with optional server URL")
    func partyDeepLinks() throws {
        let simple = try #require(URL(string: "rechord://party/ab12cd"))
        #expect(ReChordDeepLink.parse(simple) == .party(code: "AB12CD", serverURL: nil))

        let withServer = try #require(URL(string: "rechord://party/XYZ789?server=https%3A%2F%2Fparty.example.com"))
        #expect(
            ReChordDeepLink.parse(withServer)
                == .party(code: "XYZ789", serverURL: "https://party.example.com")
        )

        let queryCode = try #require(URL(string: "rechord://listen-together?code=q9w8e7"))
        #expect(ReChordDeepLink.parse(queryCode) == .party(code: "Q9W8E7", serverURL: nil))
    }

    @Test("Track deep links parse track, play, and watch?v= forms")
    func trackDeepLinks() throws {
        let track = try #require(URL(string: "rechord://track/dQw4w9WgXcQ"))
        #expect(ReChordDeepLink.parse(track) == .track(videoId: "dQw4w9WgXcQ"))

        let play = try #require(URL(string: "rechord://play/abc_123-XYZ"))
        #expect(ReChordDeepLink.parse(play) == .track(videoId: "abc_123-XYZ"))

        let watch = try #require(URL(string: "rechord://watch?v=9bZkp7q19f0"))
        #expect(ReChordDeepLink.parse(watch) == .track(videoId: "9bZkp7q19f0"))
    }

    @Test("Collection deep links parse album, playlist, and artist IDs")
    func collectionDeepLinks() throws {
        let album = try #require(URL(string: "rechord://album/MPREb_123456"))
        #expect(ReChordDeepLink.parse(album) == .collection(kind: .album, browseId: "MPREb_123456"))

        let playlist = try #require(URL(string: "rechord://playlist/VLPL_abc-123"))
        #expect(ReChordDeepLink.parse(playlist) == .collection(kind: .playlist, browseId: "VLPL_abc-123"))

        let artist = try #require(URL(string: "rechord://artist/UC1234567890"))
        #expect(ReChordDeepLink.parse(artist) == .collection(kind: .artist, browseId: "UC1234567890"))

        let queryPlaylist = try #require(URL(string: "rechord://playlist?list=PL999"))
        #expect(ReChordDeepLink.parse(queryPlaylist) == .collection(kind: .playlist, browseId: "PL999"))
    }

    @Test("Playlist link import deep links require safe http(s) URL without credentials")
    func importDeepLinks() throws {
        let target = "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M"
        let encoded = try #require(target.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed))
        let valid = try #require(URL(string: "rechord://import?url=\(encoded)"))
        #expect(ReChordDeepLink.parse(valid) == .importPlaylist(url: try #require(URL(string: target))))

        let alias = try #require(URL(string: "rechord://import-playlist?url=\(encoded)"))
        #expect(ReChordDeepLink.parse(alias) == .importPlaylist(url: try #require(URL(string: target))))

        // Reject dangerous schemes, missing host, extra path segments, control chars, and embedded credentials
        let badSchemes = [
            "rechord://import?url=javascript:alert(1)",
            "rechord://import?url=file:///etc/passwd",
            "rechord://import?url=https://user:pass@open.spotify.com/playlist/123",
            "rechord://import/extra?url=https://open.spotify.com/playlist/123",
            "rechord://import/%20?url=https://open.spotify.com/playlist/123",
            "rechord://import?url=https%3A%2F%2Fopen.spotify.com%2Fplaylist%2F123%00",
            "rechord://import?url=",
        ]
        for raw in badSchemes {
            let url = try #require(URL(string: raw))
            #expect(ReChordDeepLink.parse(url) == nil, "Expected nil for \(raw)")
        }
    }

    @Test("Tab deep links support rechord://tab/<name> and bare rechord://<name>")
    func tabDeepLinks() throws {
        #expect(ReChordDeepLink.parse(try #require(URL(string: "rechord://tab/home"))) == .tab(.home))
        #expect(ReChordDeepLink.parse(try #require(URL(string: "rechord://tab/library"))) == .tab(.library))
        #expect(ReChordDeepLink.parse(try #require(URL(string: "rechord://tab/local"))) == .tab(.local))
        #expect(ReChordDeepLink.parse(try #require(URL(string: "rechord://tab/search"))) == .tab(.search))
        #expect(ReChordDeepLink.parse(try #require(URL(string: "rechord://local"))) == .tab(.local))
        #expect(ReChordDeepLink.parse(try #require(URL(string: "rechord://library"))) == .tab(.library))
        #expect(ReChordDeepLink.parse(try #require(URL(string: "rechord://tab/settings"))) == nil)
        #expect(ReChordDeepLink.parse(try #require(URL(string: "rechord://local/extra"))) == nil)
    }

    @Test("Preview scheme rechord-preview:// parses routes identically and fails closed on bad inputs")
    func previewSchemeDeepLinks() throws {
        #expect(
            ReChordDeepLink.parse(try #require(URL(string: "rechord-preview://tab/local")))
                == .tab(.local)
        )
        #expect(
            ReChordDeepLink.parse(try #require(URL(string: "rechord-preview://track/dQw4w9WgXcQ")))
                == .track(videoId: "dQw4w9WgXcQ")
        )
        #expect(
            ReChordDeepLink.parse(try #require(URL(string: "RECHORD-PREVIEW://party/ab12cd")))
                == .party(code: "AB12CD", serverURL: nil)
        )
        #expect(
            ReChordDeepLink.parse(try #require(URL(string: "rechord-preview://track/..")))
                == nil
        )
        #expect(
            ReChordDeepLink.parse(try #require(URL(string: "rechord-dev://tab/local")))
                == nil
        )
    }

    @Test("Malformed schemes, path traversal, server injection, and invalid codes fail closed")
    func malformedInputsFailClosed() throws {
        let invalidURLs = [
            "rechord-auth://callback?code=123456",
            "https://rechord.app/party/ABCDEF",
            "file:///tmp/track.flac",
            "rechord://",
            "rechord://unknown/123",
            "rechord://user:pass@party/ABCDEF",
            "rechord://party:8080/ABCDEF",
            "rechord://party/ABC",          // too short
            "rechord://party/ABCDEFG",      // too long
            "rechord://party/AB-12!",       // non-alphanumeric
            "rechord://party/ABCDEF/extra", // extra path segment
            "rechord://party/ABCDEF?server=javascript:alert(1)",
            "rechord://party/ABCDEF?server=file:///etc/passwd",
            "rechord://party/ABCDEF?server=https://user:pass@evil.example.com",
            "rechord://party/ABCDEF?server=https%3A%2F%2Fevil.example.com%3Fx%3D1",
            "rechord://party/ABCDEF?server=https%3A%2F%2Fevil.example.com%2F%00",
            "rechord://track/.",            // single-dot traversal
            "rechord://track/..",           // path traversal
            "rechord://track/%20/dQw4w9WgXcQ",
            "rechord://track/foo/bar",      // extra segment
            "rechord://album/.",            // single-dot traversal
            "rechord://album/a..b",         // path traversal substring
            "rechord://artist/bad$id",      // disallowed character
        ]
        for raw in invalidURLs {
            let url = try #require(URL(string: raw))
            #expect(ReChordDeepLink.parse(url) == nil, "Expected nil for \(raw)")
        }
    }

    @Test("Online-mode requirement accurately gates online routes while allowing tab switches")
    func requiresOnlineModeClassification() throws {
        let spotifyURL = try #require(URL(string: "https://open.spotify.com/playlist/123"))
        #expect(ReChordDeepLink.party(code: "AB12CD", serverURL: nil).requiresOnlineMode == true)
        #expect(ReChordDeepLink.track(videoId: "dQw4w9WgXcQ").requiresOnlineMode == true)
        #expect(ReChordDeepLink.collection(kind: .album, browseId: "MPREb_1").requiresOnlineMode == true)
        #expect(ReChordDeepLink.importPlaylist(url: spotifyURL).requiresOnlineMode == true)
        #expect(ReChordDeepLink.tab(.local).requiresOnlineMode == false)
        #expect(ReChordDeepLink.tab(.home).requiresOnlineMode == false)
    }

    @Test("ReChordDeepLinkRequest assigns unique IDs for repeated identical links")
    func requestUniqueness() {
        let first = ReChordDeepLinkRequest(link: .tab(.local))
        let second = ReChordDeepLinkRequest(link: .tab(.local))
        #expect(first.id != second.id)
        #expect(first.link == second.link)
    }
}
