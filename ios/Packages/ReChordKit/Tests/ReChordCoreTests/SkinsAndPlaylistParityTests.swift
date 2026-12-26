// ReChordCoreTests — Unit tests for Vinyl/TapeDeck/Speaker/Default skin parity, per-skin hideVolumeBar,
// backup round-trip, PlaylistTrackCountParser, and zero-size skin geometry safety.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import ReChordSkinMath
import Testing
@testable import ReChordCore

@Suite("Skin Appearance Parity, Playlist Counts & Zero-Size Geometry Safety")
struct SkinsAndPlaylistParityTests {

    @Test("VinylFinish exposes Android's 16 procedural finishes and migrates legacy color-named raw values")
    func vinylFinishCountAndLegacyMigration() {
        #expect(VinylFinish.allCases.count == 16)
        #expect(VinylFinish.allCases.contains(.plain))
        #expect(VinylFinish.allCases.contains(.translucent))
        #expect(VinylFinish.allCases.contains(.pictureDisc))
        #expect(VinylFinish.allCases.contains(.goldRecord))
        #expect(VinylFinish.allCases.contains(.triColor))

        // Legacy color-named raw values migrate losslessly
        let classic = VinylFinish.migrateLegacyPreset("classicBlack")
        #expect(classic?.finish == .plain)
        #expect(classic?.colorMode == .black)

        let ruby = VinylFinish.migrateLegacyPreset("crimsonRuby")
        #expect(ruby?.finish == .plain)
        #expect(ruby?.colorMode == .custom)
        #expect(ruby?.customHex != nil)

        let gold = VinylFinish.migrateLegacyPreset("goldMetallic")
        #expect(gold?.finish == .goldRecord)

        #expect(VinylFinish.fromStored("PICTURE_DISC") == .pictureDisc)
        #expect(VinylFinish.fromStored("goldMetallic") == .goldRecord)
    }

    @Test("TapeDeckFinish exposes Android's 5 finishes and migrates legacy raw values")
    func tapeDeckFinishCountAndLegacyMigration() {
        #expect(TapeDeckFinish.allCases.count == 5)
        #expect(TapeDeckFinish.allCases == [.aluminum, .black, .gold, .chrome, .smoked])
        #expect(TapeDeckFinish.fromStored("brushedSilver") == .aluminum)
        #expect(TapeDeckFinish.fromStored("matteGraphite") == .black)
        #expect(TapeDeckFinish.fromStored("champagneGold") == .gold)
        #expect(TapeDeckFinish.fromStored("smokedClear") == .smoked)
    }

    @Test("AppSettings persists per-skin hideVolumeBar, Vinyl/TapeDeck/Default appearance, and round-trips through backup v1")
    @MainActor
    func skinSettingsPersistenceAndBackupRoundTrip() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord_skins_backup_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteSrc = "rechord.skins.src.\(UUID().uuidString)"
        let suiteDst = "rechord.skins.dst.\(UUID().uuidString)"
        let defaultsSrc = UserDefaults(suiteName: suiteSrc) ?? .standard
        let defaultsDst = UserDefaults(suiteName: suiteDst) ?? .standard
        defer {
            defaultsSrc.removePersistentDomain(forName: suiteSrc)
            defaultsDst.removePersistentDomain(forName: suiteDst)
        }

        let src = AppSettings(defaults: defaultsSrc)
        src.playerTheme = .legacy
        src.spotifyCanvasAutoHide = true
        src.vinylFinish = .splatter
        src.vinylColorMode = .custom
        src.vinylCustomColorHex = "#C93B2B"
        src.vinylSecondaryColorHex = "#F0C84B"
        src.vinylFullDisc = true
        src.tapeDeckFinish = .chrome
        src.tapeDeckCover = .wholeReel
        src.tapeDeckColorMode = .custom
        src.tapeDeckCustomColorHex = "#2E6F95"
        src.tapeColor = .black

        // Per-skin hideVolumeBar independence
        src.setHideVolumeBar(false, for: .default)
        src.setHideVolumeBar(true, for: .vinyl)
        src.setHideVolumeBar(false, for: .poster)
        src.setHideVolumeBar(true, for: .tapeDeck)
        src.setHideVolumeBar(true, for: .speaker)

        let reloaded = AppSettings(defaults: defaultsSrc)
        #expect(reloaded.playerTheme == .legacy)
        #expect(reloaded.spotifyCanvasAutoHide)
        #expect(reloaded.vinylFinish == .splatter)
        #expect(reloaded.vinylColorMode == .custom)
        #expect(reloaded.vinylCustomColorHex == "#C93B2B")
        #expect(reloaded.vinylSecondaryColorHex == "#F0C84B")
        #expect(reloaded.vinylFullDisc)
        #expect(reloaded.tapeDeckFinish == .chrome)
        #expect(reloaded.tapeDeckCover == .wholeReel)
        #expect(reloaded.tapeDeckColorMode == .custom)
        #expect(reloaded.tapeDeckCustomColorHex == "#2E6F95")
        #expect(reloaded.tapeColor == .black)
        #expect(!reloaded.hideVolumeBar(for: .default))
        #expect(reloaded.hideVolumeBar(for: .vinyl))
        #expect(!reloaded.hideVolumeBar(for: .poster))
        #expect(reloaded.hideVolumeBar(for: .tapeDeck))
        #expect(reloaded.hideVolumeBar(for: .speaker))

        // Backup v1 round-trip
        let stats = ListeningStatsStore(storageURL: tempDir.appendingPathComponent("stats.json"))
        let exported = ReChordBackupCodec.exportSnapshot(settings: src, stats: stats)
        let data = try ReChordBackupCodec.encode(exported)
        let decoded = try ReChordBackupCodec.decode(data)

        let dst = AppSettings(defaults: defaultsDst)
        let dstStats = ListeningStatsStore(storageURL: tempDir.appendingPathComponent("dst_stats.json"))
        _ = ReChordBackupCodec.apply(decoded, to: dst, stats: dstStats)

        #expect(dst.playerTheme == .legacy)
        #expect(dst.spotifyCanvasAutoHide)
        #expect(dst.vinylFinish == .splatter)
        #expect(dst.vinylColorMode == .custom)
        #expect(dst.vinylCustomColorHex == "#C93B2B")
        #expect(dst.vinylSecondaryColorHex == "#F0C84B")
        #expect(dst.vinylFullDisc)
        #expect(dst.tapeDeckFinish == .chrome)
        #expect(dst.tapeDeckCover == .wholeReel)
        #expect(dst.tapeDeckColorMode == .custom)
        #expect(dst.tapeDeckCustomColorHex == "#2E6F95")
        #expect(dst.tapeColor == .black)
        #expect(!dst.hideVolumeBar(for: .default))
        #expect(dst.hideVolumeBar(for: .vinyl))
        #expect(!dst.hideVolumeBar(for: .poster))
        #expect(dst.hideVolumeBar(for: .tapeDeck))
        #expect(dst.hideVolumeBar(for: .speaker))
    }

    @Test("PlaylistTrackCountParser parses song/track counts, ignores standalone years, and formats dynamic headers")
    func playlistTrackCountParser() {
        #expect(PlaylistTrackCountParser.parseCount(from: "42 songs") == 42)
        #expect(PlaylistTrackCountParser.parseCount(from: "1 song") == 1)
        #expect(PlaylistTrackCountParser.parseCount(from: "100+ tracks") == 100)
        #expect(PlaylistTrackCountParser.parseCount(from: "1,234 songs") == 1234)
        #expect(PlaylistTrackCountParser.parseCount(from: "3.5K songs") == 3500)
        #expect(PlaylistTrackCountParser.parseCount(from: "Playlist · 18 songs · 1h 4m") == 18)
        #expect(PlaylistTrackCountParser.parseCount(from: "2024 - 18 songs") == 18)
        #expect(PlaylistTrackCountParser.parseCount(from: "2024 18 songs") == 18)
        #expect(PlaylistTrackCountParser.parseCount(from: "Auto playlist") == nil)
        #expect(PlaylistTrackCountParser.parseCount(from: "2024") == nil)
        #expect(PlaylistTrackCountParser.parseCount(from: "2024 Soundtrack") == nil)
        #expect(PlaylistTrackCountParser.parseCount(from: "Untitled 2024") == nil)
        #expect(PlaylistTrackCountParser.parseCount(from: "") == nil)

        #expect(PlaylistTrackCountParser.formatShelfTrackCount(count: 1) == "1 song")
        #expect(PlaylistTrackCountParser.formatShelfTrackCount(count: 15) == "15 songs")
        #expect(PlaylistTrackCountParser.formatShelfTrackCount(count: 100, hasMore: true) == "100+ songs")

        #expect(
            PlaylistTrackCountParser.formatPlaylistSubtitle(
                trackCount: 1,
                hasMore: false,
                totalDurationSeconds: 185,
                prefix: "Playlist"
            ) == "Playlist · 1 track · 3m"
        )
        #expect(
            PlaylistTrackCountParser.formatPlaylistSubtitle(
                trackCount: 100,
                hasMore: true,
                totalDurationSeconds: 3 * 3600 + 25 * 60,
                prefix: "Playlist"
            ) == "Playlist · 100+ tracks · 3h 25m"
        )
    }

    @Test("TapeReelsGeometry handles zero and tiny stage sizes without NaN or infinite coordinates")
    func tapeReelsZeroSizeSafety() {
        let edgeSizes = [
            SkinSize(width: 0, height: 0),
            SkinSize(width: 1, height: 1),
            SkinSize(width: 0, height: 300),
            SkinSize(width: 300, height: 0),
        ]
        for size in edgeSizes {
            for layout in [TapeReelLayoutMode.portrait, .level, .staggered, .cropped] {
                let geo = TapeReelsGeometry(stageSize: size, layout: layout)
                #expect(geo.supply.x.isFinite && geo.supply.y.isFinite)
                #expect(geo.takeUp.x.isFinite && geo.takeUp.y.isFinite)
                #expect(geo.radius.isFinite && geo.radius >= 0)
                #expect(geo.hubRadius.isFinite && geo.hubRadius >= 0)
            }
        }
    }
}
