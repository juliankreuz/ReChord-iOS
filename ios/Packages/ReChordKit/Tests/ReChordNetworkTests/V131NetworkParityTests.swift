// ReChordNetworkTests — Unit tests for ReChord v1.31.0 network parity.
// Covers Discord OAuth2 PKCE + callback validation + presence formatting,
// PlaylistMembershipIndex optimistic mutation TTL & duplicate counting,
// and InnerTubeClient Scotty cover upload helpers.

import Foundation
import Testing
@testable import ReChordCore
@testable import ReChordNetwork

@Suite("ReChord v1.31.0 Network Parity")
struct V131NetworkParityTests {

    // MARK: - Discord OAuth2 PKCE & Presence Formatter

    @Test("DiscordOAuthClient generates RFC 7636 S256 PKCE pairs and validates callback state")
    func discordPKCEAndCallback() throws {
        let session = try #require(DiscordOAuthClient.startAuthorizationSession())
        let comps = try #require(URLComponents(url: session.authorizeURL, resolvingAgainstBaseURL: false))
        let items = Dictionary(uniqueKeysWithValues: (comps.queryItems ?? []).map { ($0.name, $0.value ?? "") })

        #expect(items["client_id"] == DiscordApplication.clientId)
        #expect(items["code_challenge_method"] == "S256")
        #expect(items["code_challenge"] == DiscordOAuthClient.s256Challenge(for: session.codeVerifier))
        #expect(items["redirect_uri"] == DiscordApplication.redirectURI)
        #expect(items["scope"] == DiscordApplication.scopes)

        let goodCallback = try #require(
            URL(string: "rechord-auth://discord/callback?code=abc123&state=\(session.state)")
        )
        #expect(DiscordOAuthClient.parseCallback(url: goodCallback, expectedState: session.state) == .code("abc123"))

        let badState = try #require(
            URL(string: "rechord-auth://discord/callback?code=abc123&state=tampered")
        )
        #expect(DiscordOAuthClient.parseCallback(url: badState, expectedState: session.state) == .invalidState)

        let denied = try #require(
            URL(string: "rechord-auth://discord/callback?error=access_denied&state=\(session.state)")
        )
        #expect(DiscordOAuthClient.parseCallback(url: denied, expectedState: session.state) == .error("access_denied"))
    }

    @Test("DiscordPresenceFormatter includes or omits active output device per setting")
    func discordPresenceOutputDeviceToggle() {
        let hiRes = PlaybackAudioFormat(
            codecName: "FLAC",
            sourceSampleRateHz: 96_000,
            outputSampleRateHz: 96_000,
            sourceBitDepth: 24,
            routeKind: .usbDAC,
            outputPortName: "Chord Mojo 2"
        )
        let withoutDevice = DiscordPresenceFormatter.formatAudioSummary(format: hiRes, showOutputDevice: false)
        let withDevice = DiscordPresenceFormatter.formatAudioSummary(format: hiRes, showOutputDevice: true)

        #expect(withoutDevice == "FLAC · 24-bit · 96 kHz")
        #expect(withDevice == "FLAC · 24-bit · 96 kHz · Chord Mojo 2")
    }

    // MARK: - PlaylistMembershipIndex

    @Test("PlaylistMembershipIndex overlays optimistic adds/removes and expires stale pending entries")
    func playlistMembershipIndexOverlayAndTTL() {
        var index = PlaylistMembershipIndex()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        index.updateServerSnapshot(playlistId: "PL123", videoIds: ["v1", "v2"])
        #expect(index.contains(videoId: "v1", in: "PL123", now: t0) == true)
        #expect(index.contains(videoId: "v3", in: "PL123", now: t0) == false)

        // Optimistic add of v3 survives before TTL
        index.recordMutation(playlistId: "PL123", videoIds: ["v3"], kind: .add, now: t0)
        #expect(index.contains(videoId: "v3", in: "PL123", now: t0.addingTimeInterval(10)) == true)
        #expect(index.duplicateCount(of: ["v1", "v3", "v4"], in: "PL123", now: t0.addingTimeInterval(10)) == 2)
        #expect(index.nonDuplicateVideoIds(from: ["v1", "v3", "v4"], for: "PL123", now: t0.addingTimeInterval(10)) == ["v4"])

        // Optimistic remove of v1 masks server snapshot until TTL expires
        index.recordMutation(playlistId: "PL123", videoIds: ["v1"], kind: .remove, now: t0.addingTimeInterval(5))
        #expect(index.contains(videoId: "v1", in: "PL123", now: t0.addingTimeInterval(20)) == false)

        // After 45s TTL, stale optimistic mutations expire back to server snapshot
        let afterTTL = t0.addingTimeInterval(60)
        #expect(index.contains(videoId: "v3", in: "PL123", now: afterTTL) == false)
        #expect(index.contains(videoId: "v1", in: "PL123", now: afterTTL) == true)
    }

    // MARK: - InnerTube Playlist Cover Upload Helpers

    @Test("InnerTubeClient Scotty cover upload helpers validate host allowlist and parse blob IDs")
    func scottyUploadHelpers() {
        #expect(InnerTubeClient.canonicalPlaylistId("VLPLabc123") == "PLabc123")
        #expect(InnerTubeClient.canonicalPlaylistId("PLabc123") == "PLabc123")

        #expect(InnerTubeClient.isAllowedUploadUrl("https://music.youtube.com/playlist_image_upload/playlist_custom_thumbnail") == true)
        #expect(InnerTubeClient.isAllowedUploadUrl("https://upload.youtube.com/upload") == true)
        #expect(InnerTubeClient.isAllowedUploadUrl("http://music.youtube.com/upload") == false)
        #expect(InnerTubeClient.isAllowedUploadUrl("https://evil.example.com/upload") == false)

        let directJSON = #"{"encryptedBlobId":"BLOB_XYZ_99"}"#
        #expect(InnerTubeClient.parseScottyBlobId(directJSON) == "BLOB_XYZ_99")

        let xssiPrefixed = ")]}'\n{\"encryptedBlobId\":\"BLOB_XSSI_1\"}"
        #expect(InnerTubeClient.parseScottyBlobId(xssiPrefixed) == "BLOB_XSSI_1")

        let action = InnerTubeClient.buildSetCustomThumbnailAction(blobId: "BLOB_XYZ_99")
        #expect((action["action"] as? String) == "ACTION_SET_CUSTOM_THUMBNAIL")
    }
}
