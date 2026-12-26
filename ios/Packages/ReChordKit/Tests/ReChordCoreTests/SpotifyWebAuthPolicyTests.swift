// ReChordCoreTests — Unit tests for Spotify WebView login allowlist, domain scoping, and sp_dc parsing.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Testing
@testable import ReChordCore

@Suite("Spotify Web Auth Policy")
struct SpotifyWebAuthPolicyTests {

    @Test("Login URL targets Spotify Accounts with open.spotify.com redirect")
    func loginURLTargetsSpotifyAccounts() {
        let url = SpotifyWebAuthPolicy.loginURL
        #expect(url.scheme == "https")
        #expect(url.host == "accounts.spotify.com")
        #expect(url.path == "/login")
        #expect(url.absoluteString.contains("open.spotify.com"))
    }

    @Test("Allowed login URLs strictly enforce HTTPS and trusted host suffixes")
    func allowedLoginURLPolicy() throws {
        let allowed = [
            "https://accounts.spotify.com/en/login",
            "https://open.spotify.com/",
            "https://challenge.spotify.com/verify",
            "https://accounts.google.com/o/oauth2/auth",
            "https://appleid.apple.com/auth/authorize",
            "https://m.facebook.com/login.php",
            "https://encore.scdn.co/bundle.js",
        ]
        for raw in allowed {
            let url = try #require(URL(string: raw))
            #expect(SpotifyWebAuthPolicy.isAllowedLoginURL(url), "Expected \(raw) to be allowed")
        }

        let blocked = [
            "http://accounts.spotify.com/login",
            "http://open.spotify.com/",
            "https://spotify.com.evil.example/login",
            "https://notspotify.com/",
            "https://example.com/",
            "javascript:alert(1)",
        ]
        for raw in blocked {
            let url = try #require(URL(string: raw))
            #expect(!SpotifyWebAuthPolicy.isAllowedLoginURL(url), "Expected \(raw) to be blocked")
        }
    }

    @Test("Web player detection matches HTTPS open.spotify.com and accounts.spotify.com status landing")
    func webPlayerURLDetection() throws {
        #expect(SpotifyWebAuthPolicy.isSpotifyWebPlayerURL(try #require(URL(string: "https://open.spotify.com/"))))
        #expect(SpotifyWebAuthPolicy.isSpotifyWebPlayerURL(try #require(URL(string: "https://open.spotify.com/collection/playlists"))))
        #expect(SpotifyWebAuthPolicy.isSpotifyWebPlayerURL(try #require(URL(string: "https://accounts.spotify.com/en/status"))))
        #expect(!SpotifyWebAuthPolicy.isSpotifyWebPlayerURL(try #require(URL(string: "https://accounts.spotify.com/login"))))
        #expect(!SpotifyWebAuthPolicy.isSpotifyWebPlayerURL(try #require(URL(string: "http://open.spotify.com/"))))
    }

    @Test("Spotify session domain matcher isolates Spotify cookies from YouTube, Qobuz, and Discord")
    func spotifySessionDomainIsolation() {
        #expect(SpotifyWebAuthPolicy.isSpotifySessionDomain(".spotify.com"))
        #expect(SpotifyWebAuthPolicy.isSpotifySessionDomain("open.spotify.com"))
        #expect(SpotifyWebAuthPolicy.isSpotifySessionDomain("accounts.spotify.com"))
        #expect(SpotifyWebAuthPolicy.isSpotifySessionDomain(".scdn.co"))

        #expect(!SpotifyWebAuthPolicy.isSpotifySessionDomain(".youtube.com"))
        #expect(!SpotifyWebAuthPolicy.isSpotifySessionDomain("music.youtube.com"))
        #expect(!SpotifyWebAuthPolicy.isSpotifySessionDomain(".google.com"))
        #expect(!SpotifyWebAuthPolicy.isSpotifySessionDomain("play.qobuz.com"))
        #expect(!SpotifyWebAuthPolicy.isSpotifySessionDomain("discord.com"))
        #expect(!SpotifyWebAuthPolicy.isSpotifySessionDomain("evil-spotify.com"))
    }

    @Test("extractSpDcToken extracts only Spotify-scoped non-empty sp_dc cookies")
    func extractSpDcTokenFiltersDomains() {
        let cookies: [(name: String, value: String, domain: String)] = [
            (name: "sp_dc", value: "evil-token", domain: "evil.example.com"),
            (name: "sp_t", value: "other-value", domain: ".spotify.com"),
            (name: "sp_dc", value: "   ", domain: ".spotify.com"),
            (name: "sp_dc", value: "AQB_valid_token_123", domain: ".spotify.com"),
        ]
        #expect(SpotifyWebAuthPolicy.extractSpDcToken(from: cookies) == "AQB_valid_token_123")

        let onlyForeign: [(name: String, value: String, domain: String)] = [
            (name: "sp_dc", value: "foreign", domain: ".google.com"),
            (name: "sp_dc", value: "cdn_cookie", domain: ".scdn.co"),
            (name: "sp_dc", value: "bad value; injected", domain: ".spotify.com"),
        ]
        #expect(SpotifyWebAuthPolicy.extractSpDcToken(from: onlyForeign) == nil)
    }

    @Test("extractSpDcToken ignores expired sp_dc cookies and accepts active or session cookies")
    func extractSpDcTokenFiltersExpiredCookies() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let expired = now.addingTimeInterval(-60)
        let future = now.addingTimeInterval(3600)

        let onlyExpired: [(name: String, value: String, domain: String, expiresDate: Date?)] = [
            (name: "sp_dc", value: "AQB_expired", domain: ".spotify.com", expiresDate: expired),
        ]
        #expect(SpotifyWebAuthPolicy.extractSpDcToken(from: onlyExpired, now: now) == nil)

        let mixed: [(name: String, value: String, domain: String, expiresDate: Date?)] = [
            (name: "sp_dc", value: "AQB_expired", domain: ".spotify.com", expiresDate: expired),
            (name: "sp_dc", value: "AQB_active", domain: ".spotify.com", expiresDate: future),
        ]
        #expect(SpotifyWebAuthPolicy.extractSpDcToken(from: mixed, now: now) == "AQB_active")

        let sessionCookie: [(name: String, value: String, domain: String, expiresDate: Date?)] = [
            (name: "sp_dc", value: "AQB_session", domain: ".spotify.com", expiresDate: nil),
        ]
        #expect(SpotifyWebAuthPolicy.extractSpDcToken(from: sessionCookie, now: now) == "AQB_session")
    }

    @Test("normalizeManualSpDcInput handles bare tokens, Base64 padding, Cookie headers, and rejects malformed pastes")
    func normalizeManualSpDcInput() {
        #expect(SpotifyWebAuthPolicy.normalizeManualSpDcInput("  AQB_raw_token  ") == "AQB_raw_token")
        #expect(SpotifyWebAuthPolicy.normalizeManualSpDcInput("\"AQB_quoted\"") == "AQB_quoted")
        #expect(SpotifyWebAuthPolicy.normalizeManualSpDcInput("AQB_base64_token==") == "AQB_base64_token==")
        #expect(SpotifyWebAuthPolicy.normalizeManualSpDcInput("\"AQB_base64_token==\"") == "AQB_base64_token==")
        #expect(SpotifyWebAuthPolicy.normalizeManualSpDcInput("AQB_base64_token=") == "AQB_base64_token=")
        #expect(
            SpotifyWebAuthPolicy.normalizeManualSpDcInput("sp_t=abc; sp_dc=AQB_from_header; sp_key=xyz")
                == "AQB_from_header"
        )
        #expect(
            SpotifyWebAuthPolicy.normalizeManualSpDcInput("sp_dc=; sp_dc=AQB_after_empty")
                == "AQB_after_empty"
        )
        #expect(
            SpotifyWebAuthPolicy.normalizeManualSpDcInput("Cookie: sp_dc=AQB_from_req_header; sp_key=xyz")
                == "AQB_from_req_header"
        )
        #expect(
            SpotifyWebAuthPolicy.normalizeManualSpDcInput("cookie: sp_dc=AQB_single_req_header==")
                == "AQB_single_req_header=="
        )
        #expect(SpotifyWebAuthPolicy.normalizeManualSpDcInput("sp_dc=AQB_single_pair") == "AQB_single_pair")
        #expect(SpotifyWebAuthPolicy.normalizeManualSpDcInput("sp_t=abc") == nil)
        #expect(SpotifyWebAuthPolicy.normalizeManualSpDcInput("sp_t=abc; sp_key=xyz") == nil)
        #expect(SpotifyWebAuthPolicy.normalizeManualSpDcInput("sp_dc=") == nil)
        #expect(SpotifyWebAuthPolicy.normalizeManualSpDcInput("=") == nil)
        #expect(SpotifyWebAuthPolicy.normalizeManualSpDcInput("==") == nil)
        #expect(SpotifyWebAuthPolicy.normalizeManualSpDcInput("\"==\"") == nil)
        #expect(SpotifyWebAuthPolicy.normalizeManualSpDcInput("AQB_line1\r\nX-Injected: 1") == nil)
        #expect(SpotifyWebAuthPolicy.normalizeManualSpDcInput("AQB token with spaces") == nil)
        #expect(SpotifyWebAuthPolicy.normalizeManualSpDcInput("   ") == nil)
    }
}
