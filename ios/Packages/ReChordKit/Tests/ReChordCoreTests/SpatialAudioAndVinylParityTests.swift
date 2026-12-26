// ReChordCoreTests — Unit tests for Spatial Audio settings/backup/fidelity,
// JioSaavn default-disabled state, Vinyl tonearm mistouch prevention + relative scrub,
// and seamless vinyl spindle hole dock transition curves.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import ReChordSkinMath
import Testing
@testable import ReChordCore

@Suite("Spatial Audio, JioSaavn Default, & Vinyl Polish")
struct SpatialAudioAndVinylParityTests {

    @Test("AppSettings.spatialAudio and jioSaavnEnabled default to false and spatialAudio round-trips through backup v1")
    @MainActor
    func settingsDefaultsAndBackupRoundTrip() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord_spatial_backup_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteSrc = "rechord.spatial.src.\(UUID().uuidString)"
        let suiteDst = "rechord.spatial.dst.\(UUID().uuidString)"
        let suiteSnake = "rechord.spatial.snake.\(UUID().uuidString)"
        let defaultsSrc = UserDefaults(suiteName: suiteSrc) ?? .standard
        let defaultsDst = UserDefaults(suiteName: suiteDst) ?? .standard
        let defaultsSnake = UserDefaults(suiteName: suiteSnake) ?? .standard
        defer {
            defaultsSrc.removePersistentDomain(forName: suiteSrc)
            defaultsDst.removePersistentDomain(forName: suiteDst)
            defaultsSnake.removePersistentDomain(forName: suiteSnake)
        }

        let src = AppSettings(defaults: defaultsSrc)
        #expect(!src.spatialAudio)
        #expect(!src.jioSaavnEnabled)

        src.spatialAudio = true
        let reloaded = AppSettings(defaults: defaultsSrc)
        #expect(reloaded.spatialAudio)

        let stats = ListeningStatsStore(storageURL: tempDir.appendingPathComponent("stats.json"))
        let exported = ReChordBackupCodec.exportSnapshot(settings: src, stats: stats)
        let data = try ReChordBackupCodec.encode(exported)
        let decoded = try ReChordBackupCodec.decode(data)

        let dst = AppSettings(defaults: defaultsDst)
        let dstStats = ListeningStatsStore(storageURL: tempDir.appendingPathComponent("dst_stats.json"))
        _ = ReChordBackupCodec.apply(decoded, to: dst, stats: dstStats)
        #expect(dst.spatialAudio)

        // Android snake_case key ("spatial_audio") compatibility
        var jsonObj = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        if var settingsDict = jsonObj["settings"] as? [String: Any],
           let spatialEncoded = settingsDict.removeValue(forKey: "spatialAudio") {
            settingsDict["spatial_audio"] = spatialEncoded
            jsonObj["settings"] = settingsDict
        }
        let snakeData = try JSONSerialization.data(withJSONObject: jsonObj)
        let snakeDecoded = try ReChordBackupCodec.decode(snakeData)
        let snakeDst = AppSettings(defaults: defaultsSnake)
        let snakeStats = ListeningStatsStore(storageURL: tempDir.appendingPathComponent("snake_stats.json"))
        _ = ReChordBackupCodec.apply(snakeDecoded, to: snakeDst, stats: snakeStats)
        #expect(snakeDst.spatialAudio)
    }

    @Test("AudioFidelity deducts 8 points for Spatial audio and skips deduction when Pure Path bypasses DSP")
    func audioFidelitySpatialDeduction() {
        let baseline = AudioFidelity.assess(AudioFidelity.Inputs(
            routeKind: .usbDAC,
            sourceSampleRateHz: 96_000,
            outputSampleRateHz: 96_000,
            dspBypassed: false,
            equalizerActive: false,
            spatialActive: false,
            replayGainActive: false
        ))
        let withSpatial = AudioFidelity.assess(AudioFidelity.Inputs(
            routeKind: .usbDAC,
            sourceSampleRateHz: 96_000,
            outputSampleRateHz: 96_000,
            dspBypassed: false,
            equalizerActive: false,
            spatialActive: true,
            replayGainActive: false
        ))
        let purePathBypassed = AudioFidelity.assess(AudioFidelity.Inputs(
            routeKind: .usbDAC,
            sourceSampleRateHz: 96_000,
            outputSampleRateHz: 96_000,
            dspBypassed: true,
            equalizerActive: false,
            spatialActive: true,
            replayGainActive: false
        ))

        #expect(baseline.score - withSpatial.score == 8)
        #expect(withSpatial.deductions.contains { $0.label == "Spatial audio" && $0.points == 8 })
        #expect(purePathBypassed.score == baseline.score)
        #expect(!purePathBypassed.deductions.contains { $0.label == "Spatial audio" })
    }

    @Test("VinylTonearmGeometry restricts scrub zone to headshell/lower neck and relativeProgress avoids touch-down jumps")
    func vinylTonearmMistouchAndRelativeScrub() {
        let geo = VinylTonearmGeometry(
            stageSize: SkinSize(width: 390, height: 500),
            landscape: false,
            fullDisc: false
        )
        let progress = 0.45
        let tip = geo.stylusPoint(forProgress: progress)
        let pivot = geo.pivot

        // Headshell tip (t = 1.0) and lower neck (t = 0.85) must be accepted
        #expect(geo.isInTonearmScrubZone(point: tip, currentProgress: progress))
        let lowerNeck = SkinPoint(
            x: pivot.x + (tip.x - pivot.x) * 0.85,
            y: pivot.y + (tip.y - pivot.y) * 0.85
        )
        #expect(geo.isInTonearmScrubZone(point: lowerNeck, currentProgress: progress))

        // Upper shaft (t = 0.35) and platter center must NOT claim tonearm scrubbing
        let upperShaft = SkinPoint(
            x: pivot.x + (tip.x - pivot.x) * 0.35,
            y: pivot.y + (tip.y - pivot.y) * 0.35
        )
        #expect(!geo.isInTonearmScrubZone(point: upperShaft, currentProgress: progress))
        #expect(!geo.isInTonearmScrubZone(point: geo.platterCenter, currentProgress: progress))

        // Relative scrubbing: touching slightly off-center from stylus must produce ZERO jump at anchor
        let offsetAnchor = SkinPoint(x: tip.x + 18, y: tip.y - 12)
        let atAnchor = geo.relativeProgress(
            startingProgress: progress,
            anchorPoint: offsetAnchor,
            currentPoint: offsetAnchor
        )
        #expect(abs(atAnchor - progress) < 1e-6)

        // Dragging toward inner groove advances progress smoothly without snapping
        let innerTip = geo.stylusPoint(forProgress: 0.75)
        let shiftedCurrent = SkinPoint(
            x: offsetAnchor.x + (innerTip.x - tip.x),
            y: offsetAnchor.y + (innerTip.y - tip.y)
        )
        let moved = geo.relativeProgress(
            startingProgress: progress,
            anchorPoint: offsetAnchor,
            currentPoint: shiftedCurrent
        )
        #expect(moved > progress + 0.1)
        #expect(moved <= 1.0)
    }

    @Test("NowPlayingSheetMotionMath vinyl spindle dock curves stay bounded, monotonic, and NaN-safe")
    func vinylSpindleDockCurves() {
        #expect(NowPlayingSheetMotionMath.dockVinylSpindleScale(openFraction: 0.0) == 0.0)
        #expect(NowPlayingSheetMotionMath.dockVinylSpindleOpacity(openFraction: 0.0) == 0.0)
        #expect(NowPlayingSheetMotionMath.dockVinylSpindleScale(openFraction: 0.45) == 1.0)
        #expect(NowPlayingSheetMotionMath.dockVinylSpindleOpacity(openFraction: 0.45) == 1.0)
        #expect(NowPlayingSheetMotionMath.dockVinylSpindleScale(openFraction: 1.0) == 1.0)
        #expect(NowPlayingSheetMotionMath.dockVinylSpindleOpacity(openFraction: 1.0) == 1.0)
        #expect(NowPlayingSheetMotionMath.dockVinylSpindleScale(openFraction: .nan) == 0.0)
        #expect(NowPlayingSheetMotionMath.dockVinylSpindleOpacity(openFraction: .nan) == 0.0)

        var prevScale = -1.0
        var prevOpacity = -1.0
        for step in 0...20 {
            let f = Double(step) / 20.0
            let scale = NowPlayingSheetMotionMath.dockVinylSpindleScale(openFraction: f)
            let opacity = NowPlayingSheetMotionMath.dockVinylSpindleOpacity(openFraction: f)
            #expect(scale >= prevScale - 1e-9)
            #expect(opacity >= prevOpacity - 1e-9)
            #expect(scale >= 0.0 && scale <= 1.0)
            #expect(opacity >= 0.0 && opacity <= 1.0)
            prevScale = scale
            prevOpacity = opacity
        }
    }
}
