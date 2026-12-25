// ReChordCoreTests — Comprehensive unit tests for ReChord v1.31.0 iOS parity.
// Covers Speaker skin geometry & physics, VideoBoxLayoutMath, SecureDnsConfig,
// TrackMatcher strictness & official counterpart, LyricsQueryHelper, QueueTier party sharing,
// ReChordVersion, and ReChordBackupCodec v1 roundtrip with all v1.31.0 settings.

import Foundation
import Testing
@testable import ReChordCore
import ReChordSkinMath

@Suite("ReChord v1.31.0 Core Parity")
struct V131ParityTests {

    // MARK: - ReChordVersion

    @Test("ReChordVersion exposes current fallback and formatted identifiers")
    func versionConstants() {
        #expect(ReChordVersion.marketingVersion == ReChordVersion.fallbackMarketingVersion)
        #expect(ReChordVersion.userAgent == "ReChord/v\(ReChordVersion.marketingVersion)")
        #expect(ReChordVersion.displayLabel.contains(ReChordVersion.marketingVersion))
        #expect(ReChordVersion.backupVersionName == "\(ReChordVersion.marketingVersion)-ios")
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

    @Test("SpeakerDriverGeometry landscape close-up and full modes match Android SpeakerGeometry 1:1")
    func speakerGeometryLandscape() {
        // Landscape 50% deck pane (~404 × 409 pt)
        let stage = SkinSize(width: 404, height: 409)
        let closeUp = SpeakerDriverGeometry(stageSize: stage, mountTopInset: 0, landscape: true, whole: false, full: false)
        #expect(abs(closeUp.radius - min(stage.height * 0.56, stage.width * 0.62)) < 0.01)
        #expect(closeUp.center.x < stage.width * 0.25)
        #expect(abs(closeUp.center.y - stage.height * 0.50) < 0.01)
        #expect(closeUp.arc == .cropped)
        #expect(closeUp.screwTurn == 0.0)

        let full = SpeakerDriverGeometry(stageSize: stage, mountTopInset: 0, landscape: true, whole: true, full: true)
        #expect(abs(full.radius - min(stage.height * 0.48, stage.width * 0.405)) < 0.01)
        #expect(full.center.x - full.radius >= stage.width * 0.02)
        #expect(full.center.x + full.radius <= stage.width)
        #expect(full.center.y - full.radius >= 0)
        #expect(full.center.y + full.radius <= stage.height)
        #expect(full.arc == .full)
        #expect(full.screwTurn == -12.5)
    }

    @Test("SpeakerDriverGeometry surroundCrest, punchStrength, and white palette fallback match Android")
    func speakerSurroundPunchAndPaletteParity() {
        #expect(abs(SpeakerDriverGeometry.surroundCrest(push: 0.0) - 0.5) < 0.001)
        #expect(SpeakerDriverGeometry.surroundCrest(push: 1.0) < 0.5)
        #expect(SpeakerDriverGeometry.surroundCrest(push: -1.0) > 0.5)
        #expect(SpeakerDriverGeometry.surroundCrest(push: 10.0) == 0.25)
        #expect(SpeakerDriverGeometry.surroundCrest(push: -10.0) == 0.65)

        let g = SpeakerDriverGeometry(stageSize: SkinSize(width: 400, height: 800), centered: true)
        #expect(g.punchStrength(at: g.center) == 1.0)
        #expect(g.punchStrength(at: g.point(atAngle: 0, distance: g.capRadius)) == 1.0)
        let rimPunch = g.punchStrength(at: g.point(atAngle: 90, distance: g.coneRadius * 0.99))
        #expect(rimPunch >= 0.54 && rimPunch <= 0.60)
        #expect(g.punchStrength(at: g.point(atAngle: 90, distance: g.arcRadius)) == 0.0)

        let whiteFallback = SpeakerPaletteRGB.resolve(
            finish: .paper,
            colorMode: .album,
            customColorHex: nil,
            albumPrimaryRGB: SpeakerRGB(r: 1.0, g: 1.0, b: 1.0)
        )
        let graphiteFallback = SpeakerPaletteRGB.resolve(
            finish: .paper,
            colorMode: .album,
            customColorHex: nil,
            albumPrimaryRGB: SpeakerRGB(r: 0.369, g: 0.373, b: 0.439)
        )
        #expect(whiteFallback == graphiteFallback)
    }

    @Test("VinylDiscSwapMath computes physical lift, stride, shadow spread, and swipe lift ramp")
    func vinylDiscSwapMathParity() {
        let seated = VinylDiscSwapMath.discTransform(
            slot: 0,
            normalizedOffset: 0,
            stageWidth: 400,
            platterRadius: 200,
            landscape: false,
            dropElevation: 0
        )
        #expect(seated.translationX == 0)
        #expect(seated.translationY == 0)
        #expect(seated.scale == 1.0)
        #expect(seated.shadowAlpha == 1.0)
        #expect(seated.shadowScale == 1.0)
        #expect(seated.sheenAlpha == 1.0)

        let liftedPortrait = VinylDiscSwapMath.discTransform(
            slot: 1,
            normalizedOffset: 0,
            stageWidth: 400,
            platterRadius: 200,
            landscape: false,
            dropElevation: 1.0
        )
        #expect(abs(liftedPortrait.translationX - 400 * 1.64) < 0.01)
        #expect(abs(liftedPortrait.translationY - (-36.0)) < 0.01)
        #expect(abs(liftedPortrait.scale - 1.05) < 0.001)
        #expect(abs(liftedPortrait.shadowAlpha - 0.68) < 0.001)
        #expect(abs(liftedPortrait.shadowScale - 1.09) < 0.001)
        #expect(liftedPortrait.shadowShiftX > 0 && liftedPortrait.shadowShiftY > 0)
        #expect(liftedPortrait.sheenAlpha == 0.0)

        let liftedLandscape = VinylDiscSwapMath.discTransform(
            slot: -1,
            normalizedOffset: 0,
            stageWidth: 420,
            platterRadius: 190,
            landscape: true,
            dropElevation: 1.0
        )
        #expect(abs(liftedLandscape.translationX - (-420 * 1.06)) < 0.01)

        // Swipe lift ramps smoothly at 1.6x offset and clamps to 1.0
        #expect(abs(VinylDiscSwapMath.currentDropElevation(incomingDrop: 0, outgoingLift: 0, swipeNormalizedOffset: 0.25) - 0.4) < 0.001)
        #expect(VinylDiscSwapMath.currentDropElevation(incomingDrop: 0, outgoingLift: 0, swipeNormalizedOffset: -0.8) == 1.0)
    }

    @Test("SpeakerSwapCurve follows 820ms Android power-down, screen swap, anticipation, and landing")
    func speakerSwapCurveParity() {
        let start = SpeakerSwapCurve(t: 0.0)
        #expect(start.powerDown == 1.0)
        #expect(start.glow == 1.0)
        #expect(start.screenOld == 1.0)
        #expect(start.screenNew == 0.0)
        #expect(start.anticipation == 0.0)

        let midDark = SpeakerSwapCurve(t: 0.42)
        #expect(midDark.powerDown == 0.0)
        #expect(abs(midDark.glow - 0.4) < 0.001)
        #expect(midDark.screenOld == 0.0)
        #expect(midDark.screenNew == 0.0)

        let pulling = SpeakerSwapCurve(t: 0.70)
        #expect(pulling.anticipation < -0.1)
        #expect(pulling.screenNew > 0.0 && pulling.screenNew < 1.0)

        let landed = SpeakerSwapCurve(t: SpeakerSwapCurve.landsT)
        #expect(landed.powerDown == 1.0)
        #expect(landed.screenNew == 1.0)
        #expect(landed.anticipation == 0.0)

        let done = SpeakerSwapCurve(t: 1.0)
        #expect(done.glow == 1.0)
        #expect(done.screenNew == 1.0)
    }

    @Test("QueueState.previousSong resolves neighbor correctly for off and repeat-all modes")
    func queueStatePreviousSong() {
        let a = Song(videoId: "a", title: "A", artist: "Art")
        let b = Song(videoId: "b", title: "B", artist: "Art")
        let c = Song(videoId: "c", title: "C", artist: "Art")

        let middle = QueueState(items: [a, b, c], currentIndex: 1, repeatMode: .off)
        #expect(middle.previousSong?.videoId == "a")
        #expect(middle.nextSong?.videoId == "c")

        let atStartOff = QueueState(items: [a, b, c], currentIndex: 0, repeatMode: .off)
        #expect(atStartOff.previousSong == nil)

        let atStartAll = QueueState(items: [a, b, c], currentIndex: 0, repeatMode: .all)
        #expect(atStartAll.previousSong?.videoId == "c")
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

        let tempStatsDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord_v131_stats_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempStatsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempStatsDir) }

        let srcStats = ListeningStatsStore(storageURL: tempStatsDir.appendingPathComponent("src_stats.json"))
        let snapshot = ReChordBackupCodec.exportSnapshot(settings: src, stats: srcStats)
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
        let dstStats = ListeningStatsStore(storageURL: tempStatsDir.appendingPathComponent("dst_stats.json"))
        _ = ReChordBackupCodec.apply(decoded, to: dst, stats: dstStats)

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

    @Test("VinylDiscSwapTimeline maintains Frame-0 center continuity and smooth 4-beat progression")
    func vinylDiscSwapTimelineFourBeats() {
        let timeline = VinylDiscSwapTimeline(direction: -1, initialDragNorm: nil, initialArmLift: 0.0)
        #expect(timeline.outgoingSlot == -1)
        #expect(timeline.startOffset == 1.0)

        // Frame 0: Outgoing disc MUST remain seated at exact center (slot + offset == 0) with zero flash
        let f0 = timeline.sample(elapsed: 0.0)
        #expect(f0.outgoingVisible == true)
        #expect(abs(Double(f0.outgoingSlot) + f0.carouselOffset) < 1e-9)
        #expect(abs(f0.outgoingLift) < 1e-9)
        #expect(abs(f0.incomingDrop - 1.0) < 1e-9)
        #expect(abs(f0.armTripProgress - 1.0) < 1e-9)
        #expect(abs(f0.armLift) < 1e-9)
        #expect(f0.isFinished == false)

        // Mid-Beat 2 (dual-disc slide): outgoing lifted, carousel halfway to center, arm cleared
        let fSlide = timeline.sample(elapsed: (timeline.liftEnd + timeline.slideEnd) * 0.5)
        #expect(fSlide.outgoingVisible == true)
        #expect(abs(fSlide.outgoingLift - 1.0) < 1e-9)
        #expect(abs(fSlide.carouselOffset - 0.5) < 0.02)
        #expect(abs(fSlide.armTripProgress) < 1e-9)
        #expect(abs(fSlide.armLift - 1.0) < 1e-9)

        // Beat 3 (damped spring drop): outgoing hidden, incoming centered & dropping cleanly in [0, 1]
        let fDropMid = timeline.sample(elapsed: (timeline.slideEnd + timeline.dropEnd) * 0.5)
        #expect(fDropMid.outgoingVisible == false)
        #expect(abs(fDropMid.carouselOffset) < 1e-9)
        #expect(fDropMid.incomingDrop >= 0.0 && fDropMid.incomingDrop < 0.5)
        #expect(fDropMid.recordLanded == false)

        // Beat 4a (tonearm glide): record landed, arm gliding back toward groove
        let fGlide = timeline.sample(elapsed: (timeline.dropEnd + timeline.armGlideEnd) * 0.5)
        #expect(fGlide.recordLanded == true)
        #expect(abs(fGlide.incomingDrop) < 1e-9)
        #expect(fGlide.armTripProgress > 0.3 && fGlide.armTripProgress < 0.7)
        #expect(abs(fGlide.armLift - 1.0) < 1e-9)

        // Beat 4b (needle lower): arm over groove, lowering smoothly
        let fSeat = timeline.sample(elapsed: (timeline.armGlideEnd + timeline.totalDuration) * 0.5)
        #expect(fSeat.recordLanded == true)
        #expect(abs(fSeat.armTripProgress - 1.0) < 1e-9)
        #expect(fSeat.armLift > 0.2 && fSeat.armLift < 0.8)

        // Finished
        let fDone = timeline.sample(elapsed: timeline.totalDuration)
        #expect(fDone.isFinished == true)
        #expect(fDone.armSeated == true)
        #expect(fDone.recordLanded == true)
        #expect(abs(fDone.armLift) < 1e-9)
        #expect(abs(fDone.incomingDrop) < 1e-9)
    }

    @Test("VinylDiscSwapTimeline handles interactive drag continuation and external track jumps")
    func vinylDiscSwapTimelineDragAndExternal() {
        // Interactive drag release halfway through Next swipe (-0.42): skips Beat 1 lift and continues seamlessly
        let dragTimeline = VinylDiscSwapTimeline(direction: -1, initialDragNorm: -0.42, initialArmLift: 1.0)
        #expect(dragTimeline.isDragContinuation == true)
        #expect(dragTimeline.liftEnd == 0.0)
        let f0 = dragTimeline.sample(elapsed: 0.0)
        #expect(f0.outgoingVisible == true)
        #expect(abs(f0.outgoingLift - 1.0) < 1e-9)
        #expect(abs(f0.carouselOffset - 0.58) < 1e-6)
        #expect(abs(f0.armLift - 1.0) < 1e-9)

        // External track jump (direction 0): no outgoing horizontal disc, drops incoming cleanly onto platter
        let extTimeline = VinylDiscSwapTimeline(direction: 0)
        #expect(extTimeline.outgoingSlot == 0)
        let e0 = extTimeline.sample(elapsed: 0.0)
        #expect(e0.outgoingVisible == false)
        #expect(abs(e0.carouselOffset) < 1e-9)
        #expect(abs(e0.incomingDrop - 1.0) < 1e-9)
        let eDone = extTimeline.sample(elapsed: extTimeline.totalDuration)
        #expect(eDone.isFinished == true)
        #expect(abs(eDone.incomingDrop) < 1e-9)
    }
}
