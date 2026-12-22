// ReChordCoreTests — Comprehensive unit tests for ReChord v1.31.0 iOS parity.
// Covers Speaker skin geometry & physics, VideoBoxLayoutMath, SecureDnsConfig,
// TrackMatcher strictness & official counterpart, LyricsQueryHelper, QueueTier party sharing,
// ReChordVersion, and ReChordBackupCodec v1 roundtrip with all v1.31.0 settings.

import Foundation
import Testing
@testable import ReChordCore

@Suite("ReChord v1.31.0 Core Parity")
struct V131ParityTests {

    // MARK: - ReChordVersion

    @Test("ReChordVersion exposes 1.31.0 fallback and formatted identifiers")
    func versionConstants() {
        #expect(ReChordVersion.marketingVersion == "1.31.0")
        #expect(ReChordVersion.userAgent == "ReChord/v1.31.0")
        #expect(ReChordVersion.displayLabel.contains("1.31.0"))
        #expect(ReChordVersion.backupVersionName == "1.31.0-ios")
    }

    // MARK: - Speaker Skin Geometry & Physics

    @Test("Speaker skin metadata flags match deck semantics")
    func speakerSkinMetadata() {
        #expect(NowPlayingSkin.allCases.contains(.speaker))
        #expect(NowPlayingSkin.speaker.isDeck == true)
        #expect(NowPlayingSkin.speaker.holdsStillOnSwipe == true)
        #expect(NowPlayingSkin.default.isDeck == false)
        #expect(NowPlayingSkin.vinyl.holdsStillOnSwipe == false)
    }

    @Test("SpeakerDriverGeometry portrait close-up and full-view framing remain inside stage")
    func speakerGeometryPortraitAndFullView() {
        let stage = SkinSize(width: 402, height: 500)
        let closeup = SpeakerDriverGeometry(stageSize: stage, mountTopInset: 54, landscape: false, whole: false)
        let full = SpeakerDriverGeometry(stageSize: stage, mountTopInset: 54, landscape: false, whole: true)

        #expect(closeup.radius > full.radius)
        #expect(full.center.y - full.radius >= 0)
        #expect(full.center.x > 0 && full.center.x < stage.width)
        #expect(SpeakerDriverGeometry.screwAngles.count == 8)

        // Knob point at 0 and 1 sits on the arc and projects back monotonically
        let p0 = closeup.knobPoint(progress: 0.0)
        let p5 = closeup.knobPoint(progress: 0.5)
        let p1 = closeup.knobPoint(progress: 1.0)
        #expect(closeup.isOnArc(p5, tolerance: 24))
        #expect(closeup.progress(at: p0) <= 0.05)
        #expect(abs(closeup.progress(at: p5) - 0.5) < 0.08)
        #expect(closeup.progress(at: p1) >= 0.95)
    }

    @Test("SpeakerDriverGeometry landscape centers cleanly inside stage")
    func speakerGeometryLandscape() {
        let stage = SkinSize(width: 460, height: 390)
        let geom = SpeakerDriverGeometry(stageSize: stage, mountTopInset: 16, landscape: true, whole: false)
        #expect(geom.radius > 80)
        #expect(geom.center.y > 0 && geom.center.y < stage.height)
    }

    @Test("SpeakerSpringPhysics & SpeakerFollowerPhysics clamp and settle smoothly")
    func speakerPhysics() {
        var spring = SpeakerSpringPhysics()
        spring.kick(strength: 2.0)
        for _ in 0..<20 {
            spring.step(dt: 1.0 / 60.0, rest: 0.0)
            #expect(spring.position >= SpeakerSpringPhysics.minExcursion)
            #expect(spring.position <= SpeakerSpringPhysics.maxExcursion)
        }
        // Settles back toward rest over time
        for _ in 0..<180 {
            spring.step(dt: 1.0 / 60.0, rest: 0.0)
        }
        #expect(abs(spring.position) < 0.05)

        var follower = SpeakerFollowerPhysics()
        #expect(follower.isSettled)
        follower.step(dt: 1.0 / 60.0, target: 0.8)
        #expect(follower.position > 0 && follower.position < 0.8)
        #expect(!follower.isSettled)
        for _ in 0..<240 {
            follower.step(dt: 1.0 / 60.0, target: 0.0)
        }
        #expect(follower.isSettled)
        follower.reset()
        #expect(follower.position == 0)
        #expect(follower.isSettled)
    }

    @Test("SpeakerPaletteRGB blends deterministically across Paper, Woven, Aluminum and all color modes")
    func speakerPaletteRGBResolution() {
        let albumTint = SpeakerRGB(r: 0.85, g: 0.20, b: 0.35)
        let paperGraphite = SpeakerPaletteRGB.resolve(
            finish: .paper,
            colorMode: .graphite,
            customColorHex: nil,
            albumPrimaryRGB: albumTint
        )
        let wovenGraphite = SpeakerPaletteRGB.resolve(
            finish: .woven,
            colorMode: .graphite,
            customColorHex: nil,
            albumPrimaryRGB: albumTint
        )
        let aluminumGraphite = SpeakerPaletteRGB.resolve(
            finish: .aluminum,
            colorMode: .graphite,
            customColorHex: nil,
            albumPrimaryRGB: albumTint
        )
        // Distinct cone colors across all 3 finishes
        #expect(paperGraphite.cone != wovenGraphite.cone)
        #expect(wovenGraphite.cone != aluminumGraphite.cone)
        #expect(aluminumGraphite.cone.r > paperGraphite.cone.r)

        // Album mode actually blends album primary tint (never snaps to endpoint)
        let paperAlbum = SpeakerPaletteRGB.resolve(
            finish: .paper,
            colorMode: .album,
            customColorHex: nil,
            albumPrimaryRGB: albumTint
        )
        #expect(paperAlbum.cone.r > 0.5 && paperAlbum.cone.r < albumTint.r)
        #expect(paperAlbum.cone.quantizedRGB24 != paperGraphite.cone.quantizedRGB24)

        // Custom hex parses valid #RRGGBB and falls back safely on invalid input
        let customValid = SpeakerPaletteRGB.resolve(
            finish: .paper,
            colorMode: .custom,
            customColorHex: "#FF8000",
            albumPrimaryRGB: albumTint
        )
        #expect(customValid.cone.quantizedRGB24 == 0xFF8000)

        let customInvalid = SpeakerPaletteRGB.resolve(
            finish: .paper,
            colorMode: .custom,
            customColorHex: "not-a-hex",
            albumPrimaryRGB: albumTint
        )
        #expect(customInvalid == paperGraphite)
    }

    // MARK: - VideoBoxLayoutMath

    @Test("VideoBoxLayoutMath fits 1:1 square and original aspect ratios with clamping")
    func videoBoxSizing() {
        let square = VideoBoxLayoutMath.computeVideoBoxSize(
            maxWidth: 370,
            maxHeight: 420,
            videoAspect: 16.0 / 9.0,
            square: true
        )
        #expect(abs(square.width - 370) < 0.01)
        #expect(abs(square.height - 370) < 0.01)

        let wide = VideoBoxLayoutMath.computeVideoBoxSize(
            maxWidth: 360,
            maxHeight: 400,
            videoAspect: 16.0 / 9.0,
            square: false
        )
        #expect(abs(wide.width - 360) < 0.01)
        #expect(abs(wide.height - 202.5) < 0.05)

        // Clamps ultra-wide (> 2.6) and ultra-tall (< 0.45)
        let ultraWide = VideoBoxLayoutMath.computeVideoBoxSize(
            maxWidth: 260,
            maxHeight: 260,
            videoAspect: 5.0,
            square: false
        )
        #expect(abs((ultraWide.width / ultraWide.height) - VideoBoxLayoutMath.maxAspect) < 0.01)

        let ultraTall = VideoBoxLayoutMath.computeVideoBoxSize(
            maxWidth: 260,
            maxHeight: 260,
            videoAspect: 0.1,
            square: false
        )
        #expect(abs((ultraTall.width / ultraTall.height) - VideoBoxLayoutMath.minAspect) < 0.01)
    }

    // MARK: - SecureDnsConfig

    @Test("SecureDnsConfig validates custom HTTPS URLs and bypasses LAN/local hosts")
    func secureDnsValidationAndBypass() {
        #expect(SecureDnsMode.cloudflare.endpointURLString == "https://cloudflare-dns.com/dns-query")
        #expect(!SecureDnsMode.cloudflare.bootstrapIPs.isEmpty)
        #expect(SecureDnsMode.off.endpointURLString == nil)

        #expect(SecureDnsConfig.normalizeCustomURL("https://dns.example.com/dns-query")?.host == "dns.example.com")
        #expect(SecureDnsConfig.normalizeCustomURL("http://dns.example.com/dns-query") == nil)
        #expect(SecureDnsConfig.normalizeCustomURL("https://user:pass@dns.example.com/dns-query") == nil)
        #expect(SecureDnsConfig.normalizeCustomURL("https://bad host/dns-query") == nil)
        #expect(SecureDnsConfig.normalizeCustomURL("") == nil)

        #expect(SecureDnsConfig.shouldBypassSecureDns(hostname: "localhost") == true)
        #expect(SecureDnsConfig.shouldBypassSecureDns(hostname: "nas.local") == true)
        #expect(SecureDnsConfig.shouldBypassSecureDns(hostname: "192.168.1.50") == true)
        #expect(SecureDnsConfig.shouldBypassSecureDns(hostname: "dns.example.com", customDoHHost: "dns.example.com") == true)
        #expect(SecureDnsConfig.shouldBypassSecureDns(hostname: "music.youtube.com") == false)
    }

    // MARK: - TrackMatcher Hardening

    @Test("TrackMatcher rejects unknown artists, loose title containment, and duration-mismatched counterparts")
    func trackMatcherHardening() {
        #expect(TrackMatcher.hasKnownArtist("Radiohead") == true)
        #expect(TrackMatcher.hasKnownArtist("Unknown Artist") == false)
        #expect(TrackMatcher.hasKnownArtist("Various Artists") == false)
        #expect(TrackMatcher.hasKnownArtist("   ") == false)

        // Loose substring containment ("Love You" vs "Love You So") must not score as a match
        let target = TrackMatcher.Target(title: "Love You", artist: "Artist A", durationSeconds: 200)
        let wrongCand = TrackMatcher.Candidate(
            id: "wrong",
            title: "Love You So",
            artist: "Artist A",
            durationSeconds: 200
        )
        let exactCand = TrackMatcher.Candidate(
            id: "exact",
            title: "Love You",
            artist: "Artist A",
            durationSeconds: 201
        )
        #expect(TrackMatcher.best(candidates: [wrongCand], target: target) == nil)
        #expect(TrackMatcher.best(candidates: [wrongCand, exactCand], target: target)?.id == "exact")

        // Official counterpart rejects short clip (<60s) against full song (>=120s)
        let shortClipTarget = TrackMatcher.Target(title: "Midnight City", artist: "M83", durationSeconds: 32)
        let fullSong = TrackMatcher.Candidate(
            id: "full",
            title: "Midnight City",
            artist: "M83",
            durationSeconds: 243
        )
        #expect(TrackMatcher.bestOfficialCounterpart(candidates: [fullSong], target: shortClipTarget) == nil)
    }

    // MARK: - LyricsQueryHelper

    @Test("LyricsQueryHelper cleans titles/artists and emits karaoke fallback queries")
    func lyricsQueryHelper() {
        #expect(LyricsQueryHelper.forLyricsSearch("Bohemian Rhapsody (Official Music Video) (feat. Guest)") == "Bohemian Rhapsody")
        #expect(LyricsQueryHelper.forLyricsSearch("Bohemian Rhapsody (Remastered)") == "Bohemian Rhapsody (Remastered)")
        #expect(LyricsQueryHelper.artistForLyricsSearch("Queen - Topic") == "Queen")
        #expect(LyricsQueryHelper.isKaraokeTitle("My Way (Karaoke Version)") == true)
        #expect(LyricsQueryHelper.isKaraokeTitle("My Way") == false)

        let fallbacks = LyricsQueryHelper.karaokeFallbackQueries(
            title: "My Way (Karaoke Version)",
            artist: "Karaoke Stars"
        )
        #expect(!fallbacks.isEmpty)
        #expect(fallbacks.first?.title == "My Way")
    }

    // MARK: - QueueTier Party Sharing & Backup Roundtrip

    @Test("QueueTier party sharing respects partyAutoplayEnabled")
    func queueTierPartySharing() {
        #expect(QueueTier.userQueue.isSharedInParty(partyAutoplayEnabled: false) == true)
        #expect(QueueTier.appendQueue.isSharedInParty(partyAutoplayEnabled: false) == true)
        #expect(QueueTier.context.isSharedInParty(partyAutoplayEnabled: false) == false)
        #expect(QueueTier.context.isSharedInParty(partyAutoplayEnabled: true) == false)
        #expect(QueueTier.autoplay.isSharedInParty(partyAutoplayEnabled: false) == false)
        #expect(QueueTier.autoplay.isSharedInParty(partyAutoplayEnabled: true) == true)
    }

    @Test("ReChordBackupCodec v1 roundtrips all v1.31.0 settings safely")
    @MainActor
    func backupRoundtripV131Settings() throws {
        let suiteName = "com.rechord.tests.v131.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("Failed to create isolated UserDefaults")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let src = AppSettings(defaults: defaults)
        src.nowPlayingSkin = .speaker
        src.speakerConeFinish = .aluminum
        src.speakerColorMode = .custom
        src.speakerCustomColorHex = "C89B3C"
        src.speakerFullView = true
        src.speakerMoveWithMusic = false
        src.videoAspectSquare = false
        src.discordShowOutputDevice = true
        src.secureDnsMode = .quad9
        src.secureDnsCustomUrl = "https://dns.example.com/dns-query"

        let snapshot = ReChordBackupCodec.exportSnapshot(settings: src, stats: ListeningStatsStore())
        let data = try ReChordBackupCodec.encode(snapshot)
        let decoded = try ReChordBackupCodec.decode(data)

        #expect(decoded.version == 1)
        #expect(decoded.versionName == ReChordVersion.backupVersionName)

        let dstSuite = "com.rechord.tests.v131.dst.\(UUID().uuidString)"
        guard let dstDefaults = UserDefaults(suiteName: dstSuite) else {
            Issue.record("Failed to create destination UserDefaults")
            return
        }
        defer { dstDefaults.removePersistentDomain(forName: dstSuite) }

        let dst = AppSettings(defaults: dstDefaults)
        _ = ReChordBackupCodec.apply(decoded, to: dst, stats: ListeningStatsStore())

        #expect(dst.nowPlayingSkin == .speaker)
        #expect(dst.speakerConeFinish == .aluminum)
        #expect(dst.speakerColorMode == .custom)
        #expect(dst.speakerCustomColorHex == "C89B3C")
        #expect(dst.speakerFullView == true)
        #expect(dst.speakerMoveWithMusic == false)
        #expect(dst.videoAspectSquare == false)
        #expect(dst.discordShowOutputDevice == true)
        #expect(dst.secureDnsMode == .quad9)
        #expect(dst.secureDnsCustomUrl == "https://dns.example.com/dns-query")
    }

    @Test("SpeakerBeatDetector.reset clears loud track peak history so quieter next tracks still kick")
    func speakerBeatDetectorReset() {
        var detector = SpeakerBeatDetector()
        // Loud track drives adaptive peak up to ~0.95
        for _ in 0..<10 {
            _ = detector.feed(heard: 0.95, dt: 0.02)
        }
        // Drop to quiet pause, then moderate bass on a quieter track
        _ = detector.feed(heard: 0.0, dt: 0.20)
        // Reset on track switch restores sensitivity immediately
        detector.reset()
        #expect(detector.sway == 0)
        let kick = detector.feed(heard: 0.25, dt: 0.02)
        #expect(kick > 0.3)
    }
}
