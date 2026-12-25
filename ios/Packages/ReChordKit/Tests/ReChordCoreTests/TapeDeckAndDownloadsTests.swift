// ReChordCoreTests — Deterministic tests for Tape Deck rolling path/physics, DownloadPathTemplate, and backup round-trip.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import ReChordCore
import ReChordSkinMath
import Testing

@Suite("Tape Deck Rolling Math & Download Path Templates")
struct TapeDeckAndDownloadsTests {
    // MARK: - Tape Deck Continuous Path & Rolling Physics

    @Test("TapeDeckPhysics advances tapeTravelRadii while playing, scrubs, and coasts to rest")
    func tapeDeckPhysicsTravelAndCoast() {
        let geometry = TapeReelsGeometry(
            stageSize: SkinSize(width: 390, height: 520),
            layout: .portrait
        )
        var physics = TapeDeckPhysics()
        #expect(!physics.isMoving)
        #expect(physics.tapeTravelRadii == 0)

        // Step 60 frames of playback (1 second)
        for _ in 0..<60 {
            physics.step(
                dt: 1.0 / 60.0,
                isPlaying: true,
                isScrubbing: false,
                progress: 0.35,
                geometry: geometry
            )
        }
        #expect(physics.isMoving)
        #expect(physics.tapeTravelRadii > 0.3)
        #expect(physics.supplyAngleDeg < 0)
        #expect(physics.takeUpAngleDeg < 0)
        #expect(physics.rollerAngleDeg > 0)

        let travelAfterPlay = physics.tapeTravelRadii
        // Scrubbing moves tapeTravelRadii cleanly too
        physics.applyScrubDelta(radians: -0.5, progress: 0.35, geometry: geometry)
        #expect(physics.tapeTravelRadii != travelAfterPlay)

        // Coast down after pause reaches rest cleanly (isMoving == false so TimelineView can drop to 0 Hz)
        for _ in 0..<180 {
            physics.step(
                dt: 1.0 / 60.0,
                isPlaying: false,
                isScrubbing: false,
                progress: 0.35,
                geometry: geometry
            )
        }
        #expect(!physics.isMoving)
        #expect(physics.linearSpeed == 0)
    }

    @Test("Continuous tape path produces valid 359-degree wrapped geometry across all 4 layouts")
    func continuousTapePathAllLayouts() {
        let cases: [(TapeReelLayoutMode, SkinSize)] = [
            (.portrait, SkinSize(width: 390, height: 520)),
            (.level, SkinSize(width: 844, height: 390)),
            (.staggered, SkinSize(width: 844, height: 390)),
            (.cropped, SkinSize(width: 420, height: 320)),
        ]
        for (layout, size) in cases {
            let geometry = TapeReelsGeometry(stageSize: size, layout: layout)
            let spec = geometry.continuousTapePath(progress: 0.42)
            #expect(spec != nil, "Expected non-nil continuousTapePath for \(layout)")
            if let spec {
                #expect(spec.supplyWrapSweepDeg == -TapeReelsGeometry.packWrapDegrees)
                #expect(spec.takeUpWrapSweepDeg == -TapeReelsGeometry.packWrapDegrees)
                #expect(spec.supplyTurnRadius > 0)
                #expect(spec.takeUpTurnRadius > 0)
                #expect(spec.steps.count == geometry.tapeNodes.count)
                #expect(spec.supplyExit.x.isFinite && spec.supplyExit.y.isFinite)
                #expect(spec.takeUpEntry.x.isFinite && spec.takeUpEntry.y.isFinite)
            }
        }
    }

    @Test("Tape Deck transport run, head/sensor alignment, and flush capstan/pinch geometry hold across all 4 layouts")
    func tapeDeckTransportRunAndHardwareGeometry() {
        let cases: [(TapeReelLayoutMode, SkinSize, Double)] = [
            (.portrait, SkinSize(width: 390, height: 520), -1.0),
            (.level, SkinSize(width: 844, height: 390), 1.0),
            (.staggered, SkinSize(width: 844, height: 390), 1.0),
            (.cropped, SkinSize(width: 380, height: 360), 1.0),
        ]
        for (layout, size, expectedNormalSign) in cases {
            let geometry = TapeReelsGeometry(stageSize: size, layout: layout)
            #expect(geometry.partUnit > 10.0, "partUnit must be positive in \(layout)")
            let runLen = (geometry.runEnd - geometry.runStart).length
            #expect(runLen > 20.0, "Straight tape run must have non-trivial length in \(layout)")
            #expect(geometry.runNormalSign == expectedNormalSign, "Unexpected runNormalSign for \(layout)")

            // Head and sensor centers must lie accurately along the straight tape run
            let expectedHead = geometry.runStart + (geometry.runEnd - geometry.runStart) * geometry.headAlong
            let expectedSensor = geometry.runStart + (geometry.runEnd - geometry.runStart) * geometry.sensorAlong
            #expect((geometry.headCenter - expectedHead).length < 1e-6)
            #expect((geometry.sensorCenter - expectedSensor).length < 1e-6)

            if layout == .portrait {
                #expect(!geometry.hasTransport)
                #expect(geometry.capstan == nil)
                #expect(geometry.pinch == nil)
                #expect(geometry.guideRadius > 0)
            } else {
                #expect(geometry.hasTransport)
                #expect(geometry.capstanGap != nil)
                if let gap = geometry.capstanGap, let capstan = geometry.capstan, let pinch = geometry.pinch {
                    #expect(abs(capstan.x - gap.x) < 1e-6)
                    #expect(abs((gap.y - capstan.y) - geometry.capstanRadius) < 1e-6)
                    #expect(abs(pinch.x - gap.x) < 1e-6)
                    #expect(abs((pinch.y - gap.y) - geometry.pinchRadius) < 1e-6)
                }
            }
        }
    }

    // MARK: - DownloadPathTemplate Validation & Rendering

    @Test("DownloadPathTemplate validates presets, errors, and playlist-tag warning")
    func downloadPathTemplateValidation() {
        for preset in DownloadPathTemplate.songPresets {
            let result = DownloadPathTemplate.validate(preset, isPlaylist: false)
            #expect(result.isValid, "Song preset should be valid: \(preset)")
            #expect(result.error == nil)
        }
        for preset in DownloadPathTemplate.playlistPresets {
            let result = DownloadPathTemplate.validate(preset, isPlaylist: true)
            #expect(result.isValid, "Playlist preset should be valid: \(preset)")
            #expect(result.error == nil)
        }

        #expect(DownloadPathTemplate.validate("   ").error == .empty)
        #expect(DownloadPathTemplate.validate("{artist}/{title").error == .unclosedBrace)
        #expect(DownloadPathTemplate.validate("{artist}/title}").error == .strayClosingBrace)
        #expect(DownloadPathTemplate.validate("{artist}/{a{b}}").error == .nestedBrace)
        #expect(DownloadPathTemplate.validate("{artist}/{}").error == .emptyTag)
        #expect(DownloadPathTemplate.validate("{artist}/{bogus}/{title}").error == .unknownTag(found: "bogus", suggestion: nil))
        #expect(DownloadPathTemplate.validate("{artist}/{track} - {title}").error == .unknownTag(found: "track", suggestion: "tracknumber"))
        #expect(DownloadPathTemplate.validate("/{artist}/{title}").error == .leadingSlash)
        #expect(DownloadPathTemplate.validate("{artist}/{title}/").error == .trailingSlash)
        #expect(DownloadPathTemplate.validate("{artist}//{title}").error == .emptySegment)
        #expect(DownloadPathTemplate.validate("{artist}\\{title}").error == .illegalCharacter("\\"))
        #expect(DownloadPathTemplate.validate("../{title}").error == .parentTraversal)
        #expect(DownloadPathTemplate.validate("C:/{title}").error == .driveOrSchemePrefix)
        #expect(DownloadPathTemplate.validate("{artist}/static_name").error == .missingUniqueTag)

        let warningResult = DownloadPathTemplate.validate("{playlist}/{artist} - {title}", isPlaylist: false)
        #expect(warningResult.isValid)
        #expect(warningResult.warning == .playlistTagInSongTemplate)
    }

    @Test("DownloadPathTemplate renders album, single, playlist, sanitisation, and collision names")
    func downloadPathTemplateRendering() {
        let albumSong = Song(
            videoId: "abc",
            title: "Weird Fishes / Arpeggi",
            artist: "Radiohead",
            albumName: "In Rainbows",
            sourceKind: .youtube
        )
        let renderedAlbum = DownloadPathTemplate.render(
            template: DownloadPathTemplate.defaultTemplate,
            metadata: DownloadPathTemplate.metadataFor(song: albumSong, trackNumberOverride: 4),
            extension: "flac"
        )
        #expect(renderedAlbum.folders == ["Radiohead", "In Rainbows"])
        #expect(renderedAlbum.fileName == "Radiohead - Weird Fishes Arpeggi.flac")

        // Single without album collapses the empty {album} folder cleanly
        let singleSong = Song(
            videoId: "def",
            title: "Nude",
            artist: "Radiohead",
            albumName: nil,
            sourceKind: .youtube
        )
        let renderedSingle = DownloadPathTemplate.render(
            template: DownloadPathTemplate.defaultTemplate,
            metadata: DownloadPathTemplate.metadataFor(song: singleSong),
            extension: "flac"
        )
        #expect(renderedSingle.folders == ["Radiohead"])
        #expect(renderedSingle.fileName == "Radiohead - Nude.flac")

        // Playlist template includes playlist folder & zero-padded track number
        let renderedPlaylist = DownloadPathTemplate.render(
            template: DownloadPathTemplate.defaultPlaylistTemplate,
            metadata: DownloadPathTemplate.metadataFor(
                song: singleSong,
                playlistTitle: "Late Night Drives",
                trackNumberOverride: 3
            ),
            extension: "flac",
            isPlaylist: true
        )
        #expect(renderedPlaylist.folders == ["Playlists", "Late Night Drives"])
        #expect(renderedPlaylist.fileName == "03 - Radiohead - Nude.flac")

        // Tag insertion helper
        #expect(DownloadPathTemplate.insertTag("title", into: "{artist}/{album}") == "{artist}/{album} {title}")
        #expect(DownloadPathTemplate.insertTag("title", into: "{artist}/") == "{artist}/{title}")

        // Collision numbering
        let existing: Set<String> = ["Track.flac", "Track (2).flac"]
        let nextName = DownloadPathTemplate.nextAvailableName("Track.flac") { existing.contains($0) }
        #expect(nextName == "Track (3).flac")
    }

    // MARK: - Backup Codec Round-Trip for New Download Settings

    @Test("ReChordBackupCodec v1 round-trips download settings and safely falls back customFolder without bookmark")
    @MainActor
    func backupCodecDownloadSettingsRoundTrip() throws {
        let srcSuite = "rechord.test.backup.src.\(UUID().uuidString)"
        let dstSuite = "rechord.test.backup.dst.\(UUID().uuidString)"
        let srcDefaults = UserDefaults(suiteName: srcSuite)!
        let dstDefaults = UserDefaults(suiteName: dstSuite)!
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord-backup-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer {
            srcDefaults.removePersistentDomain(forName: srcSuite)
            dstDefaults.removePersistentDomain(forName: dstSuite)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let srcSettings = AppSettings(defaults: srcDefaults)
        srcSettings.downloadQuality = .lossless
        srcSettings.downloadWifiOnly = false
        srcSettings.downloadSaveMode = .customFolder
        srcSettings.downloadTemplate = "{albumartist}/{album}/{tracknumber} - {title}"
        srcSettings.downloadPlaylistTemplate = "Playlists/{playlist}/{title}"
        srcSettings.syncDownloadedPlaylists = true

        let srcStats = ListeningStatsStore(storageURL: tempDir.appendingPathComponent("src_stats.json"))
        let exported = ReChordBackupCodec.exportSnapshot(settings: srcSettings, stats: srcStats)
        let data = try ReChordBackupCodec.encode(exported)
        let decoded = try ReChordBackupCodec.decode(data)

        let dstSettings = AppSettings(defaults: dstDefaults)
        let dstStats = ListeningStatsStore(storageURL: tempDir.appendingPathComponent("dst_stats.json"))
        _ = ReChordBackupCodec.apply(decoded, to: dstSettings, stats: dstStats)

        #expect(dstSettings.downloadQuality == .lossless)
        #expect(dstSettings.downloadWifiOnly == false)
        // Custom folder cannot port security-scoped bookmarks across installs -> falls back safely to .documentsFiles
        #expect(dstSettings.downloadSaveMode == .documentsFiles)
        #expect(dstSettings.downloadTemplate == "{albumartist}/{album}/{tracknumber} - {title}")
        #expect(dstSettings.downloadPlaylistTemplate == "Playlists/{playlist}/{title}")
        #expect(dstSettings.syncDownloadedPlaylists == true)
    }
}
