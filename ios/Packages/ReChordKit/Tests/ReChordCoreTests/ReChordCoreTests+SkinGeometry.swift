import Foundation
import Testing
@testable import ReChordCore
import ReChordSkinMath

extension ReChordCoreTests {
    // MARK: - Now Playing Skin Settings, Backup v1 Compatibility & Physics/Geometry Tests

    @Test("AppSettings and ReChordBackupCodec v1 round-trip skin appearance prefs and tolerate legacy snapshots")
    @MainActor
    func skinSettingsAndBackupV1Compatibility() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("rechord_skin_backup_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteSrc = "rechord.skin.src.\(UUID().uuidString)"
        let suiteDst = "rechord.skin.dst.\(UUID().uuidString)"
        let defaultsSrc = UserDefaults(suiteName: suiteSrc) ?? .standard
        let defaultsDst = UserDefaults(suiteName: suiteDst) ?? .standard
        defer {
            defaultsSrc.removePersistentDomain(forName: suiteSrc)
            defaultsDst.removePersistentDomain(forName: suiteDst)
        }

        let src = AppSettings(defaults: defaultsSrc)
        src.nowPlayingSkin = .tapeDeck
        src.vinylFullDisc = true
        src.vinylCustomColorHex = "#C2412D"
        src.tapeDeckWholeReels = true
        src.tapeDeckReelsLevel = true
        src.tapeDeckCustomColorHex = "#2E6A8E"
        src.posterInteractiveLyrics = false

        let reloaded = AppSettings(defaults: defaultsSrc)
        #expect(reloaded.vinylFullDisc)
        #expect(reloaded.vinylCustomColorHex == "#C2412D")
        #expect(reloaded.tapeDeckReelsLevel)
        #expect(reloaded.tapeDeckCustomColorHex == "#2E6A8E")
        #expect(!reloaded.posterInteractiveLyrics)

        let stats = ListeningStatsStore(storageURL: tempDir.appendingPathComponent("stats.json"))
        let exported = ReChordBackupCodec.exportSnapshot(settings: src, stats: stats)
        let data = try ReChordBackupCodec.encode(exported)
        let decoded = try ReChordBackupCodec.decode(data)

        let dst = AppSettings(defaults: defaultsDst)
        let dstStats = ListeningStatsStore(storageURL: tempDir.appendingPathComponent("dst_stats.json"))
        _ = ReChordBackupCodec.apply(decoded, to: dst, stats: dstStats)

        #expect(dst.nowPlayingSkin == .tapeDeck)
        #expect(dst.vinylFullDisc)
        #expect(dst.vinylCustomColorHex == "#C2412D")
        #expect(dst.tapeDeckWholeReels)
        #expect(dst.tapeDeckReelsLevel)
        #expect(dst.tapeDeckCustomColorHex == "#2E6A8E")
        #expect(!dst.posterInteractiveLyrics)

        // Legacy v1 JSON without the new optional keys must still decode cleanly
        var jsonObj = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        if var settingsDict = jsonObj["settings"] as? [String: Any] {
            settingsDict.removeValue(forKey: "vinylFullDisc")
            settingsDict.removeValue(forKey: "vinylCustomColorHex")
            settingsDict.removeValue(forKey: "tapeDeckCustomColorHex")
            settingsDict.removeValue(forKey: "posterInteractiveLyrics")
            settingsDict.removeValue(forKey: "tapeDeckReelsLevel")
            jsonObj["settings"] = settingsDict
        }
        let legacyData = try JSONSerialization.data(withJSONObject: jsonObj)
        let legacyDecoded = try ReChordBackupCodec.decode(legacyData)
        #expect(legacyDecoded.settings["tapeDeckReelsLevel"] == nil)
        #expect(legacyDecoded.settings["vinylCustomColorHex"] == nil)
    }

    @Test("VinylPlatterPhysics preserves phase on pause, matches Android 28 deg/s cadence, and VinylTonearmGeometry round-trips progress")
    func vinylPhysicsAndTonearmGeometry() {
        #expect(VinylPlatterPhysics.nominalVelocityDegPerSec == 28.0)
        var physics = VinylPlatterPhysics()
        for _ in 0..<60 {
            physics.step(dt: 1.0 / 60.0, isPlaying: true)
        }
        let angleBeforePause = physics.angleDegrees
        #expect(angleBeforePause > 15.0)
        #expect(angleBeforePause < 28.5)
        #expect(physics.angularVelocityDegPerSec > 27.0)
        #expect(physics.angularVelocityDegPerSec <= 28.05)

        // Pausing must coast forward gently without ever snapping back to 0°
        for _ in 0..<90 {
            physics.step(dt: 1.0 / 60.0, isPlaying: false)
        }
        #expect(physics.angleDegrees >= angleBeforePause)
        #expect(physics.angularVelocityDegPerSec == 0.0)

        // Tonearm geometry: stylus points at outer & inner groove radii and round-trips progress
        for (size, landscape, fullDisc) in [
            (SkinSize(width: 390, height: 500), false, false),
            (SkinSize(width: 780, height: 360), true, false),
            (SkinSize(width: 780, height: 360), true, true),
        ] {
            let geo = VinylTonearmGeometry(stageSize: size, landscape: landscape, fullDisc: fullDisc)
            let outerTip = geo.stylusPoint(forProgress: 0.0)
            let midTip = geo.stylusPoint(forProgress: 0.5)
            let innerTip = geo.stylusPoint(forProgress: 1.0)

            #expect(abs(outerTip.distance(to: geo.pivot) - geo.armLength) < 1e-4)
            #expect(abs(innerTip.distance(to: geo.pivot) - geo.armLength) < 1e-4)
            #expect(abs(geo.progress(forTouchPoint: outerTip) - 0.0) < 0.02)
            #expect(abs(geo.progress(forTouchPoint: midTip) - 0.5) < 0.02)
            #expect(abs(geo.progress(forTouchPoint: innerTip) - 1.0) < 0.02)
            #expect(geo.isInTonearmScrubZone(point: midTip, currentProgress: 0.5))
            // Far left side of platter must NOT claim tonearm scrub so track-swipe works
            let farLeft = SkinPoint(x: 8, y: size.height * 0.5)
            #expect(!geo.isInTonearmScrubZone(point: farLeft, currentProgress: 0.5))
        }
    }

    @Test("PosterRimGeometry projects touches accurately and emits outward unit normals")
    func posterRimGeometryPortraitAndSideways() {
        let portrait = PosterRimGeometry(size: SkinSize(width: 390, height: 480), sideways: false)
        let midPt = portrait.point(at: 0.5)
        let proj = portrait.project(SkinPoint(x: midPt.x, y: midPt.y + 8.0))
        #expect(abs(proj.progress - 0.5) < 0.02)
        #expect(proj.distance <= PosterRimGeometry.touchTolerance)

        let farAway = portrait.project(SkinPoint(x: 195, y: 120))
        #expect(farAway.distance > PosterRimGeometry.touchTolerance)

        let anchors = portrait.visualizerAnchors(count: 32)
        #expect(anchors.count == 32)
        for anchor in anchors {
            let normLen = (anchor.nx * anchor.nx + anchor.ny * anchor.ny).squareRoot()
            #expect(abs(normLen - 1.0) < 1e-4)
            #expect(anchor.ny > 0) // Portrait rim bars point downward away from artwork
        }

        let sideways = PosterRimGeometry(size: SkinSize(width: 420, height: 360), sideways: true)
        let sideAnchors = sideways.visualizerAnchors(count: 32)
        #expect(sideAnchors.count == 32)
        for anchor in sideAnchors {
            let normLen = (anchor.nx * anchor.nx + anchor.ny * anchor.ny).squareRoot()
            #expect(abs(normLen - 1.0) < 1e-4)
            #expect(anchor.nx > 0) // Landscape sideways rim bars point rightward away from artwork
        }
    }

    @Test("PosterRimGeometry portrait rim is a sloped sweep (lowest left, rising right), not a symmetric U")
    func posterRimGeometryIsSlopedNotU() {
        let rim = PosterRimGeometry(size: SkinSize(width: 390, height: 420), sideways: false)
        let left = rim.point(at: 0.0)
        let mid = rim.point(at: 0.5)
        let right = rim.point(at: 1.0)
        #expect(abs(left.x - 0) < 1e-6)
        #expect(abs(right.x - 390) < 1e-6)
        // Lowest at the left (largest y), rising monotonically toward the right.
        #expect(left.y > mid.y)
        #expect(mid.y > right.y)
        #expect(left.y - right.y > 40)
        var previousY = left.y
        for i in 1...20 {
            let y = rim.point(at: Double(i) / 20.0).y
            #expect(y <= previousY + 1e-6)
            previousY = y
        }
        // Outward normal stays unit length and points downward away from the cover.
        let n = rim.outwardNormal(at: 0.5)
        #expect(abs((n.x * n.x + n.y * n.y).squareRoot() - 1.0) < 1e-6)
        #expect(n.y > 0)
        // Rim must never dip past the stage bottom (footer reserved for timestamps).
        #expect(left.y < 420 - PosterRimGeometry.portraitFooter(forHeight: 420) + 1e-6)
    }

    @Test("PosterRimGeometry sideways rim runs bottom to top, leaning toward the left at the bottom")
    func posterRimGeometrySidewaysRunsBottomToTop() {
        let rim = PosterRimGeometry(size: SkinSize(width: 420, height: 360), sideways: true)
        let start = rim.point(at: 0.0)
        let end = rim.point(at: 1.0)
        let coverW = 420.0 - PosterRimGeometry.sidewaysGutter
        #expect(abs(start.y - 360) < 1e-6)
        #expect(abs(end.y - 0) < 1e-6)
        #expect(abs(end.x - coverW * 0.90) < 1e-6)
        #expect(abs(start.x - coverW * 0.66) < 1e-6)
        #expect(start.x < end.x)
        // Tangent points upward (negative y) and normal points right.
        #expect(rim.unitTangent(at: 0.5).y < 0)
        #expect(rim.outwardNormal(at: 0.5).x > 0)
    }

    @Test("PosterRimGeometry offsets seek rim outward by 9 pt and projects touches onto the offset curve")
    func posterRimGeometrySeekGapAndProjection() {
        let portrait = PosterRimGeometry(size: SkinSize(width: 390, height: 420), sideways: false)
        let coverMid = portrait.point(at: 0.5)
        let seekMid = portrait.seekPoint(at: 0.5)
        #expect(abs(seekMid.x - coverMid.x) < 1e-6)
        #expect(abs((seekMid.y - coverMid.y) - PosterRimGeometry.seekRimGap) < 1e-6)
        let projP = portrait.projectSeekRim(seekMid)
        #expect(abs(projP.progress - 0.5) < 0.02)
        #expect(projP.distance < 0.5)

        let anchorsP = portrait.visualizerAnchors(count: 16, seekGap: PosterRimGeometry.seekRimGap)
        #expect(anchorsP.count == 16)
        let firstCover = portrait.point(at: 0.04 + (0.96 - 0.04) * 0.5 / 16.0)
        #expect(abs((anchorsP[0].y - firstCover.y) - PosterRimGeometry.seekRimGap) < 1e-6)

        let sideways = PosterRimGeometry(size: SkinSize(width: 420, height: 360), sideways: true)
        let sideCover = sideways.point(at: 0.5)
        let sideSeek = sideways.seekPoint(at: 0.5)
        #expect(abs((sideSeek.x - sideCover.x) - PosterRimGeometry.seekRimGap) < 1e-6)
        #expect(abs(sideSeek.y - sideCover.y) < 1e-6)
        let projS = sideways.projectSeekRim(sideSeek)
        #expect(abs(projS.progress - 0.5) < 0.02)
        #expect(projS.distance < 0.5)
    }

    @Test("PlayerOrientationOverride toggles cleanly and restores upright portrait when resetting from landscape")
    func playerOrientationOverrideTransitions() {
        #expect(PlayerOrientationOverride.toggled(currentlyLandscape: false) == .landscape)
        #expect(PlayerOrientationOverride.toggled(currentlyLandscape: true) == .portrait)

        // Resetting when already automatic is a no-op.
        #expect(PlayerOrientationOverride.none.resetRestoreTarget(deviceIsLandscape: false) == nil)
        #expect(PlayerOrientationOverride.none.resetRestoreTarget(deviceIsLandscape: true) == nil)

        // Resetting an active landscape lock while device is upright/unknown restores portrait.
        #expect(PlayerOrientationOverride.landscape.resetRestoreTarget(deviceIsLandscape: false) == .portrait)
        #expect(PlayerOrientationOverride.landscape.resetRestoreTarget(deviceIsLandscape: true) == .landscape)

        // Resetting an active portrait lock follows physical device orientation.
        #expect(PlayerOrientationOverride.portrait.resetRestoreTarget(deviceIsLandscape: true) == .landscape)
        #expect(PlayerOrientationOverride.portrait.resetRestoreTarget(deviceIsLandscape: false) == .portrait)
    }

    @Test("TapeReelsGeometry never crosses tape ribbon across all 4 layouts and TapeDeckPhysics/Scrub behave accurately")
    func tapeDeckGeometryPhysicsAndScrub() {
        func segmentsCross(_ a: SkinPoint, _ b: SkinPoint, _ c: SkinPoint, _ d: SkinPoint) -> Bool {
            func ccw(_ p1: SkinPoint, _ p2: SkinPoint, _ p3: SkinPoint) -> Bool {
                (p3.y - p1.y) * (p2.x - p1.x) > (p2.y - p1.y) * (p3.x - p1.x)
            }
            return (ccw(a, c, d) != ccw(b, c, d)) && (ccw(a, b, c) != ccw(a, b, d))
        }

        #expect(TapeReelLayoutMode.resolve(landscape: false, wholeReels: true, reelsLevel: true) == .portrait)
        #expect(TapeReelLayoutMode.resolve(landscape: true, wholeReels: false, reelsLevel: true) == .cropped)
        #expect(TapeReelLayoutMode.resolve(landscape: true, wholeReels: true, reelsLevel: false) == .staggered)
        #expect(TapeReelLayoutMode.resolve(landscape: true, wholeReels: true, reelsLevel: true) == .level)

        let configs: [(TapeReelLayoutMode, SkinSize)] = [
            (.portrait, SkinSize(width: 390, height: 520)),
            (.cropped, SkinSize(width: 800, height: 400)),
            (.staggered, SkinSize(width: 800, height: 400)),
            (.level, SkinSize(width: 800, height: 400)),
        ]

        for (mode, size) in configs {
            let geo = TapeReelsGeometry(stageSize: size, layout: mode)
            let expectedMinPoints = (mode == .staggered || mode == .cropped) ? 4 : 5
            for p in stride(from: 0.0, through: 1.0, by: 0.25) {
                let pts = geo.tapeRibbonPoints(progress: p)
                #expect(pts.count >= expectedMinPoints)
                for i in 0..<(pts.count - 1) where i + 2 < pts.count - 1 {
                    for j in (i + 2)..<(pts.count - 1) {
                        #expect(!segmentsCross(pts[i], pts[i + 1], pts[j], pts[j + 1]))
                    }
                }
            }
        }

        // TapeDeckPhysics: near start (progress = 0.05), take-up pack is smaller so take-up spins faster than supply
        let levelGeo = TapeReelsGeometry(stageSize: SkinSize(width: 800, height: 400), layout: .level)
        var tapePhysics = TapeDeckPhysics()
        for _ in 0..<60 {
            tapePhysics.step(dt: 1.0 / 60.0, isPlaying: true, isScrubbing: false, progress: 0.05, geometry: levelGeo)
        }
        #expect(abs(tapePhysics.takeUpAngleDeg) > abs(tapePhysics.supplyAngleDeg))
        let supplyBeforePause = tapePhysics.supplyAngleDeg
        for _ in 0..<60 {
            tapePhysics.step(dt: 1.0 / 60.0, isPlaying: false, isScrubbing: false, progress: 0.05, geometry: levelGeo)
        }
        // Continues gently without resetting to 0°
        #expect(abs(tapePhysics.supplyAngleDeg) >= abs(supplyBeforePause))
        #expect(tapePhysics.linearSpeed < 5.0)

        // TapeReelScrubSession: hit-test, horizontal swipe yield, and multi-revolution unwrapped scrub
        let hit = TapeReelScrubSession.reelAt(point: levelGeo.supply + SkinPoint(x: 20, y: 0), geometry: levelGeo)
        #expect(hit?.0 == .supply)

        // Pure horizontal drag on the horizontal midline must yield to track-swipe (returns false)
        let midlinePoint = levelGeo.supply + SkinPoint(x: levelGeo.radius * 0.7, y: 0)
        #expect(!TapeReelScrubSession.turnsReel(
            delta: SkinPoint(x: 30, y: 2),
            touchPoint: midlinePoint,
            reelCenter: levelGeo.supply
        ))

        // Vertical tangential drag on the right edge of the reel must claim rotational scrub (returns true)
        #expect(TapeReelScrubSession.turnsReel(
            delta: SkinPoint(x: 2, y: -24),
            touchPoint: midlinePoint,
            reelCenter: levelGeo.supply
        ))

        // Multi-revolution counter-clockwise scrub across ±π advances progress cleanly
        let r = levelGeo.radius * 0.7
        var session = TapeReelScrubSession(
            reel: .supply,
            reelCenter: levelGeo.supply,
            touchPoint: levelGeo.supply + SkinPoint(x: r, y: 0),
            startProgress: 0.25
        )
        for stepIdx in 1...36 {
            let theta = -Double(stepIdx) * (2.0 * .pi / 36.0) // 1 full CCW revolution
            let pt = SkinPoint(x: levelGeo.supply.x + cos(theta) * r, y: levelGeo.supply.y + sin(theta) * r)
            _ = session.update(touchPoint: pt)
        }
        let expected = 0.25 + (1.0 / TapeReelScrubSession.revolutionsPerFullTrack)
        #expect(abs(session.currentProgress - expected) < 0.02)
    }

}
