import Foundation
import ReChordCore
@testable import ReChordNetwork
import Testing

@Suite("Phase 3 — ListenBrainz & Discord 1:1 Parity")
struct Phase3SocialParityTests {

    // MARK: - ListenBrainz Tests

    @Test("Primary artist extraction strips joint credits while preserving single bands")
    func listenBrainzPrimaryArtist() {
        #expect(ListenBrainzClient.primaryArtist(from: "Daft Punk, Pharrell Williams") == "Daft Punk")
        #expect(ListenBrainzClient.primaryArtist(from: "Simon & Garfunkel") == "Simon")
        #expect(ListenBrainzClient.primaryArtist(from: "YOASOBI ＆ Ayase") == "YOASOBI")
        #expect(ListenBrainzClient.primaryArtist(from: "AC/DC") == "AC/DC")
        #expect(ListenBrainzClient.primaryArtist(from: "  Radiohead  ") == "Radiohead")
    }

    @Test("ListenBrainz eligibility matches 50% / 4-minute / natural-end rule")
    func listenBrainzEligibility() {
        #expect(ListenBrainzClient.qualifiesAsListen(ended: true, playedMs: 0, durationMs: 20_000))
        #expect(!ListenBrainzClient.qualifiesAsListen(ended: false, playedMs: 0, durationMs: 200_000))
        #expect(!ListenBrainzClient.qualifiesAsListen(ended: false, playedMs: 99_999, durationMs: 200_000))
        #expect(ListenBrainzClient.qualifiesAsListen(ended: false, playedMs: 100_000, durationMs: 200_000))
        #expect(ListenBrainzClient.qualifiesAsListen(ended: false, playedMs: 240_000, durationMs: 600_000))
        #expect(!ListenBrainzClient.qualifiesAsListen(ended: false, playedMs: 239_999, durationMs: 600_000))
        #expect(!ListenBrainzClient.qualifiesAsListen(ended: false, playedMs: 60_000, durationMs: nil))
        #expect(ListenBrainzClient.qualifiesAsListen(ended: false, playedMs: 240_000, durationMs: nil))
    }

    @Test("ListenBrainz token validation response parser handles valid, invalid, and malformed JSON")
    func listenBrainzTokenValidationParsing() {
        let validData = Data(#"{"valid": true, "user_name": "audiophile_dev", "code": 200}"#.utf8)
        #expect(ListenBrainzClient.parseValidationResponse(validData) == .valid(username: "audiophile_dev"))

        let invalidData = Data(#"{"valid": false, "message": "Token invalid"}"#.utf8)
        #expect(ListenBrainzClient.parseValidationResponse(invalidData) == .invalid)

        let badData = Data("not-json".utf8)
        if case .networkError = ListenBrainzClient.parseValidationResponse(badData) {
            // expected
        } else {
            Issue.record("Expected networkError for malformed validation JSON")
        }
    }

    @Test("ListenBrainz payload includes position_ms for playing_now and start_ms/end_ms for single")
    func listenBrainzPayloadFields() throws {
        let playingNowData = try ListenBrainzClient.buildPayloadData(
            listenType: "playing_now",
            artist: "M83",
            track: "Midnight City",
            album: "Hurry Up, We're Dreaming",
            durationSeconds: 243,
            listenedAtSeconds: nil,
            positionMs: 12_500
        )
        let playingNowJSON = try #require(JSONSerialization.jsonObject(with: playingNowData) as? [String: Any])
        #expect(playingNowJSON["listen_type"] as? String == "playing_now")
        let pnPayload = try #require((playingNowJSON["payload"] as? [[String: Any]])?.first)
        let pnMeta = try #require(pnPayload["track_metadata"] as? [String: Any])
        let pnInfo = try #require(pnMeta["additional_info"] as? [String: Any])
        #expect(pnInfo["position_ms"] as? Int64 == 12_500 || pnInfo["position_ms"] as? Int == 12_500)
        #expect(pnInfo["duration_ms"] as? Int == 243_000)
        #expect(pnMeta["release_name"] as? String == "Hurry Up, We're Dreaming")

        let singleData = try ListenBrainzClient.buildPayloadData(
            listenType: "single",
            artist: "M83",
            track: "Midnight City",
            album: nil,
            durationSeconds: 243,
            listenedAtSeconds: 1_750_000_000,
            startMs: 1_750_000_000_000,
            endMs: 1_750_000_243_000
        )
        let singleJSON = try #require(JSONSerialization.jsonObject(with: singleData) as? [String: Any])
        let sPayload = try #require((singleJSON["payload"] as? [[String: Any]])?.first)
        #expect((sPayload["listened_at"] as? NSNumber)?.int64Value == 1_750_000_000)
        let sInfo = try #require((sPayload["track_metadata"] as? [String: Any])?["additional_info"] as? [String: Any])
        #expect((sInfo["start_ms"] as? NSNumber)?.int64Value == 1_750_000_000_000)
        #expect((sInfo["end_ms"] as? NSNumber)?.int64Value == 1_750_000_243_000)
    }

    // MARK: - Discord Formatting & Security Tests

    @Test("Discord artwork source parses both canonical Android and legacy iOS keys")
    func discordArtworkSourceParsing() {
        #expect(DiscordArtworkSource.fromStored("auto") == .auto)
        #expect(DiscordArtworkSource.fromStored("apple_music") == .appleMusic)
        #expect(DiscordArtworkSource.fromStored("apple") == .appleMusic)
        #expect(DiscordArtworkSource.fromStored("deezer") == .deezer)
        #expect(DiscordArtworkSource.fromStored("youtube_music") == .youtubeMusic)
        #expect(DiscordArtworkSource.fromStored("youtube") == .youtubeMusic)
        #expect(DiscordArtworkSource.fromStored("off") == .off)
        #expect(DiscordArtworkSource.fromStored("unknown") == .auto)
    }

    @Test("Discord template variables, field sanitization, and speed-adjusted timestamps")
    func discordFormattingAndTimestamps() {
        let song = Song(
            videoId: "dQw4w9WgXcQ",
            title: "Never Gonna Give You Up",
            artist: "Rick Astley",
            durationSeconds: 213,
            albumName: "Whenever You Need Somebody"
        )
        #expect(
            DiscordRPCFormatter.resolveVariables("Play {song_name} by {artist_name} ({album_name})", song: song)
                == "Play Never Gonna Give You Up by Rick Astley (Whenever You Need Somebody)"
        )
        #expect(DiscordRPCFormatter.watchURL(for: song) == "https://music.youtube.com/watch?v=dQw4w9WgXcQ")
        #expect(DiscordRPCFormatter.sanitizePresenceField("X") == "X\u{200B}")
        #expect(DiscordRPCFormatter.sanitizePresenceField("   ") == nil)
        #expect(DiscordRPCFormatter.titleWithPlaybackRate("Track", playbackSpeed: 1.0) == "Track")
        #expect(DiscordRPCFormatter.titleWithPlaybackRate("Track", playbackSpeed: 1.5) == "Track [1.50x]")

        let ts = DiscordRPCFormatter.computeTimestamps(
            nowMs: 1_000_000,
            positionMs: 60_000,
            durationMs: 180_000,
            songDurationMs: 180_000,
            playbackSpeed: 2.0
        )
        #expect(ts.startMs == 970_000)
        #expect(ts.endMs == 1_060_000)
    }

    @Test("Discord public HTTP URL filter rejects LAN, loopback, and link-local hosts")
    func discordPublicURLFilter() {
        #expect(DiscordRPCFormatter.isPublicHTTPURL("https://lh3.googleusercontent.com/cover.jpg"))
        #expect(!DiscordRPCFormatter.isPublicHTTPURL("http://localhost:8096/Items/1/Images/Primary"))
        #expect(!DiscordRPCFormatter.isPublicHTTPURL("http://192.168.1.42:8096/cover.jpg"))
        #expect(!DiscordRPCFormatter.isPublicHTTPURL("http://10.0.0.5/cover.jpg"))
        #expect(!DiscordRPCFormatter.isPublicHTTPURL("http://172.16.4.1/cover.jpg"))
        #expect(!DiscordRPCFormatter.isPublicHTTPURL("http://nas.local/music/cover.jpg"))
        #expect(!DiscordRPCFormatter.isPublicHTTPURL("http://[::1]/cover.jpg"))
        #expect(!DiscordRPCFormatter.isPublicHTTPURL("file:///var/mobile/cover.jpg"))
        #expect(
            DiscordRPCFormatter.normalizeArtworkURL("https://i.ytimg.com/vi_webp/dQw4w9WgXcQ/maxresdefault.webp")
                == "https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg"
        )
    }

    @Test("Discord legacy token shape check matches Android validation rules")
    func discordLegacyTokenValidation() {
        let validStandard = String(repeating: "A", count: 24) + "." + String(repeating: "B", count: 6) + "." + String(repeating: "C", count: 27)
        let validMfa = "mfa." + String(repeating: "X", count: 60)
        #expect(DiscordRPCFormatter.isLegacyTokenShape(validStandard))
        #expect(DiscordRPCFormatter.isLegacyTokenShape("\"\(validMfa)\""))
        #expect(!DiscordRPCFormatter.isLegacyTokenShape("too.short.token"))
        #expect(!DiscordRPCFormatter.isLegacyTokenShape(validStandard + " extra"))
        #expect(!DiscordRPCFormatter.isLegacyTokenShape("mfa.has.dot." + String(repeating: "Z", count: 50)))
    }

    @Test("Discord audio quality and output device bottom line formatting")
    func discordAudioQualityFormatting() {
        let hiResUsb = PlaybackAudioFormat(
            codecName: "FLAC",
            sourceSampleRateHz: 96_000,
            sourceBitDepth: 24,
            channelCount: 2,
            routeKind: .usbDAC,
            outputPortName: "FiiO KA17"
        )
        #expect(DiscordRPCFormatter.audioQualityLine(format: hiResUsb) == "Hi-Res · FLAC 24/96k")
        #expect(DiscordRPCFormatter.outputDeviceLabel(format: hiResUsb) == "USB DAC: FiiO KA17")
        #expect(
            DiscordRPCFormatter.presenceBottomLine(format: hiResUsb, showAudioQuality: true, showOutputDevice: true)
                == "Hi-Res · FLAC 24/96k · USB DAC: FiiO KA17"
        )

        let lossySpeaker = PlaybackAudioFormat(
            codecName: "AAC",
            sourceSampleRateHz: 44_100,
            bitrateKbps: 256,
            channelCount: 2,
            routeKind: .speaker,
            outputPortName: "Speaker"
        )
        #expect(DiscordRPCFormatter.audioQualityLine(format: lossySpeaker) == nil)
        #expect(DiscordRPCFormatter.outputDeviceLabel(format: lossySpeaker) == nil)
        #expect(DiscordRPCFormatter.presenceBottomLine(format: lossySpeaker, showAudioQuality: true, showOutputDevice: true) == nil)

        let atmosBT = PlaybackAudioFormat(
            codecName: "EC-3",
            channelCount: 6,
            routeKind: .bluetooth,
            outputPortName: "AirPods Pro",
            isDolbyAtmos: true
        )
        #expect(DiscordRPCFormatter.audioQualityLine(format: atmosBT) == "◗◖ Dolby Atmos · 6 ch")
        #expect(DiscordRPCFormatter.outputDeviceLabel(format: atmosBT) == "BT: AirPods Pro")
    }

    // MARK: - Discord Artwork Lookup Matching Tests

    @Test("DiscordArtworkLookup cleans tags and matches candidates accurately")
    func discordArtworkLookupMatching() {
        #expect(DiscordArtworkLookup.cleanArtist("Daft Punk (feat. Pharrell Williams)") == "Daft Punk")
        #expect(DiscordArtworkLookup.cleanArtist("Unknown Artist") == "")
        #expect(DiscordArtworkLookup.cleanAlbum("Random Access Memories (Deluxe Edition)") == "Random Access Memories")
        #expect(DiscordArtworkLookup.cleanAlbum("Downloads") == "")
        #expect(
            DiscordArtworkLookup.upgradeITunesArtworkURL("https://is1-ssl.mzstatic.com/image/thumb/x/100x100bb.jpg", sizePx: 500)
                == "https://is1-ssl.mzstatic.com/image/thumb/x/500x500bb.jpg"
        )
        #expect(
            DiscordArtworkLookup.matchesCandidate(
                candArtist: "Daft Punk",
                candAlbum: "Random Access Memories (10th Anniversary Edition)",
                candTrack: "Get Lucky",
                targetArtist: "Daft Punk",
                targetAlbum: "Random Access Memories",
                targetTitle: "Get Lucky"
            )
        )
        #expect(
            !DiscordArtworkLookup.matchesCandidate(
                candArtist: "Different Artist",
                candAlbum: "Random Access Memories",
                candTrack: "Get Lucky",
                targetArtist: "Daft Punk",
                targetAlbum: "Random Access Memories",
                targetTitle: "Get Lucky"
            )
        )
    }

    // MARK: - Discord Gateway Frame Encoding Tests

    @Test("Discord Gateway encodes OAuth Identify, Legacy Identify, Heartbeat, Resume, and Presence frames")
    func discordGatewayFrameEncoding() throws {
        let oauthFrame = try #require(DiscordGatewayClient.encodeIdentifyFrame(token: "abc123", useOAuthBearer: true))
        let oauthJSON = try #require(JSONSerialization.jsonObject(with: Data(oauthFrame.utf8)) as? [String: Any])
        #expect(oauthJSON["op"] as? Int == 2)
        let oauthD = try #require(oauthJSON["d"] as? [String: Any])
        #expect(oauthD["token"] as? String == "Bearer abc123")
        #expect(oauthD["intents"] as? Int == 0)

        let legacyFrame = try #require(DiscordGatewayClient.encodeIdentifyFrame(token: "raw_tok", useOAuthBearer: false, status: "dnd"))
        let legacyJSON = try #require(JSONSerialization.jsonObject(with: Data(legacyFrame.utf8)) as? [String: Any])
        let legacyD = try #require(legacyJSON["d"] as? [String: Any])
        #expect(legacyD["token"] as? String == "raw_tok")
        #expect(legacyD["capabilities"] as? Int == 16381)

        let hbNull = try #require(DiscordGatewayClient.encodeHeartbeatFrame(sequence: 0))
        #expect(hbNull.contains("\"d\":null"))
        let hbSeq = try #require(DiscordGatewayClient.encodeHeartbeatFrame(sequence: 42))
        #expect(hbSeq.contains("\"d\":42"))

        let song = Song(videoId: "dQw4w9WgXcQ", title: "Midnight City", artist: "M83", durationSeconds: 243)
        let req = DiscordGatewayUpdateRequest(
            song: song,
            positionMs: 30_000,
            durationMs: 243_000,
            playbackSpeed: 1.0,
            useDetails: true,
            status: "idle",
            button1Text: "Play {song_name}",
            button1Visible: true,
            button2Text: "Visit ReChord",
            button2Visible: true,
            activityKind: .listening,
            activityName: "ReChord",
            audioQuality: "Hi-Res · FLAC 24/96k"
        )
        let payload = DiscordGatewayClient.buildPresencePayload(from: req, largeImageAsset: "mp:external/abc", nowMs: 1_750_000_000_000)
        #expect(payload.statusDisplayType == 2)
        #expect(payload.activityType == 2)
        #expect(payload.buttons.count == 2)
        #expect(payload.buttons[0].label == "Play Midnight City")

        let presenceText = try #require(DiscordGatewayClient.encodePresenceUpdateFrame(payload))
        let presenceJSON = try #require(JSONSerialization.jsonObject(with: Data(presenceText.utf8)) as? [String: Any])
        #expect(presenceJSON["op"] as? Int == 3)
        let presenceD = try #require(presenceJSON["d"] as? [String: Any])
        #expect(presenceD["status"] as? String == "idle")
        let activities = try #require(presenceD["activities"] as? [[String: Any]])
        #expect(activities.count == 1)
        #expect(activities[0]["status_display_type"] as? Int == 2)

        let clearText = try #require(DiscordGatewayClient.encodePresenceUpdateFrame(.cleared(status: "online")))
        let clearJSON = try #require(JSONSerialization.jsonObject(with: Data(clearText.utf8)) as? [String: Any])
        let clearD = try #require(clearJSON["d"] as? [String: Any])
        #expect((clearD["activities"] as? [Any])?.isEmpty == true)

        // Resume URL validation rejects downgrade/untrusted hosts and clamps heartbeat interval safely
        #expect(
            DiscordGatewayClient.normalizeResumeGatewayURL("wss://gateway-us-east1-b.discord.gg", version: 10)
                == "wss://gateway-us-east1-b.discord.gg/?v=10&encoding=json"
        )
        #expect(
            DiscordGatewayClient.normalizeResumeGatewayURL("ws://gateway.discord.gg", version: 10)
                == "wss://gateway.discord.gg/?v=10&encoding=json"
        )
        #expect(
            DiscordGatewayClient.normalizeResumeGatewayURL("wss://evil.example.com", version: 10)
                == "wss://gateway.discord.gg/?v=10&encoding=json"
        )
        let tinyHb = Data(#"{"heartbeat_interval":1}"#.utf8)
        #expect(DiscordGatewayClient.parseHeartbeatIntervalMs(from: tinyHb) == 5_000)
    }
}
