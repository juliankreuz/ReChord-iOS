// ReChordCoreTests — Phase 1 Parity Foundation tests (Apple Watch rename, fresh-install EQ default,
// ReplayGain.smart, playbackFadeMs migration, AutomixPerformanceMode, Discord settings, backup v1).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Testing
@testable import ReChordCore

@Suite("Phase 1 — Parity Foundation (Settings, Models, Backup & Localization)")
struct Phase1ParityFoundationTests {

    @Test("Fresh install defaults: eqMode is .dynamic, Automix/Discord/Playback defaults match Android")
    @MainActor
    func freshInstallDefaults() {
        let suite = "rechord.phase1.fresh.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        #expect(settings.eqMode == .dynamic)
        #expect(settings.eqUseTonePad == true)
        #expect(settings.automixPerformanceMode == .balanced)
        #expect(settings.automixArtTransition == true)
        #expect(settings.automixMiniArtTransition == true)
        #expect(settings.loudnessOffOnSpeaker == true)
        #expect(settings.playbackFadeMs == 0)
        #expect(settings.playbackFade == false)
        #expect(settings.discordRpcEnabled == true)
        #expect(settings.discordUseDetails == false)
        #expect(settings.discordShowAudioQuality == true)
        #expect(settings.discordShowOutputDevice == true)
        #expect(settings.discordAdvancedMode == false)
        #expect(settings.discordButton1Visible == true)
        #expect(settings.discordButton2Visible == true)
        #expect(settings.discordInfoDismissed == false)
    }

    @Test("Returning user EQ mode & legacy eqUseTonePad / playbackFade migrations remain intact")
    @MainActor
    func legacyMigrationsAndPersistence() {
        let suite = "rechord.phase1.migrate.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        // Legacy install with eqUseTonePad = false and playbackFade = true
        defaults.set(false, forKey: "rechord.eq.useTonePad")
        defaults.set(true, forKey: "rechord.audio.playbackFade")
        let migrated = AppSettings(defaults: defaults)
        #expect(migrated.eqMode == .manual)
        #expect(migrated.playbackFadeMs == 200)
        #expect(migrated.playbackFade == true)

        // Switching to parametric persists across relaunch (never forced back to dynamic)
        migrated.eqMode = .parametric
        migrated.playbackFadeMs = 640 // snaps to 600
        #expect(migrated.playbackFadeMs == 600)
        migrated.playbackFadeMs = 1_500 // clamps to 1000
        #expect(migrated.playbackFadeMs == 1_000)
        migrated.playbackFade = false
        #expect(migrated.playbackFadeMs == 0)

        let relaunched = AppSettings(defaults: defaults)
        #expect(relaunched.eqMode == .parametric)
        #expect(relaunched.playbackFadeMs == 0)
        #expect(relaunched.playbackFade == false)
    }

    @Test("ReplayGainMode.smart, AutomixPerformanceMode, and custom EQ preset rename")
    @MainActor
    func enumModelsAndPresetRename() {
        #expect(ReplayGainMode.allCases == [.off, .track, .album, .smart])
        #expect(ReplayGainMode.fromStored("SMART") == .smart)
        #expect(ReplayGainMode.fromStored("track") == .track)
        #expect(ReplayGainMode.fromStored("unknown") == nil)

        #expect(AutomixPerformanceMode.efficient.inferenceThreads == 1)
        #expect(AutomixPerformanceMode.efficient.yieldsToPlayback == true)
        #expect(AutomixPerformanceMode.balanced.inferenceThreads == 2)
        #expect(AutomixPerformanceMode.balanced.yieldsToPlayback == false)
        #expect(AutomixPerformanceMode.performance.inferenceThreads == 4)
        #expect(AutomixPerformanceMode.fromStored("performance") == .performance)

        let suite = "rechord.phase1.preset.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)

        let p1 = settings.saveCustomPreset(name: "Warm")!
        _ = settings.saveCustomPreset(name: "Bright")!
        #expect(settings.renameCustomPreset(id: p1.id, newName: "   ") == false)
        #expect(settings.renameCustomPreset(id: p1.id, newName: "bright") == false)
        #expect(settings.renameCustomPreset(id: p1.id, newName: "Late Night Warm") == true)
        #expect(settings.customEqPresets.first(where: { $0.id == p1.id })?.name == "Late Night Warm")
    }

    @Test("ReChordBackupCodec v1 round-trips all Phase 1 settings and accepts Android snake_case aliases")
    @MainActor
    func backupRoundTripAndAliases() throws {
        let suite1 = "rechord.phase1.bk1.\(UUID().uuidString)"
        let suite2 = "rechord.phase1.bk2.\(UUID().uuidString)"
        let d1 = UserDefaults(suiteName: suite1)!
        let d2 = UserDefaults(suiteName: suite2)!
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("rechord_phase1_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer {
            d1.removePersistentDomain(forName: suite1)
            d2.removePersistentDomain(forName: suite2)
            try? FileManager.default.removeItem(at: tmpDir)
        }

        let src = AppSettings(defaults: d1)
        let stats1 = ListeningStatsStore(storageURL: tmpDir.appendingPathComponent("stats1.json"))
        src.listenBrainzEnabled = true
        src.scrobblePrimaryArtistOnly = true
        src.discordRpcEnabled = false
        src.discordUseDetails = true
        src.discordShowAudioQuality = false
        src.discordAdvancedMode = true
        src.discordActivityName = "ReChord Hi-Fi"
        src.discordButton1Text = "Listen to {song_name}"
        src.discordButton1Visible = true
        src.discordButton2Text = "Get ReChord"
        src.discordButton2Visible = false
        src.replayGainMode = .smart
        src.replayGainPreampDb = 2.5
        src.replayGainPreventClipping = false
        src.loudnessOffOnSpeaker = false
        src.playbackFadeMs = 400
        src.automixPerformanceMode = .performance
        src.automixArtTransition = false
        src.automixMiniArtTransition = false

        let exported = ReChordBackupCodec.exportSnapshot(settings: src, stats: stats1)
        let data = try ReChordBackupCodec.encode(exported)
        let decoded = try ReChordBackupCodec.decode(data)

        let dst = AppSettings(defaults: d2)
        let stats2 = ListeningStatsStore(storageURL: tmpDir.appendingPathComponent("stats2.json"))
        _ = ReChordBackupCodec.apply(decoded, to: dst, stats: stats2)

        #expect(dst.listenBrainzEnabled == true)
        #expect(dst.scrobblePrimaryArtistOnly == true)
        #expect(dst.discordRpcEnabled == false)
        #expect(dst.discordUseDetails == true)
        #expect(dst.discordShowAudioQuality == false)
        #expect(dst.discordAdvancedMode == true)
        #expect(dst.discordActivityName == "ReChord Hi-Fi")
        #expect(dst.discordButton1Text == "Listen to {song_name}")
        #expect(dst.discordButton1Visible == true)
        #expect(dst.discordButton2Text == "Get ReChord")
        #expect(dst.discordButton2Visible == false)
        #expect(dst.replayGainMode == .smart)
        #expect(abs(dst.replayGainPreampDb - 2.5) < 0.001)
        #expect(dst.replayGainPreventClipping == false)
        #expect(dst.loudnessOffOnSpeaker == false)
        #expect(dst.playbackFadeMs == 400)
        #expect(dst.automixPerformanceMode == .performance)
        #expect(dst.automixArtTransition == false)
        #expect(dst.automixMiniArtTransition == false)

        // Android snake_case & legacy bool playbackFade fallback
        let androidBackup = ReChordBackupFile(settings: [
            "replaygain_mode": .string("SMART"),
            "loudness_off_on_speaker": .bool(true),
            "automix_performance_mode": .string("EFFICIENT"),
            "playbackFade": .bool(true),
            "discord_use_details": .bool(false),
        ])
        _ = ReChordBackupCodec.apply(androidBackup, to: dst, stats: stats2)
        #expect(dst.replayGainMode == .smart)
        #expect(dst.loudnessOffOnSpeaker == true)
        #expect(dst.automixPerformanceMode == .efficient)
        #expect(dst.playbackFadeMs == 200)
        #expect(dst.discordUseDetails == false)
    }

    @Test("apple_watch key is renamed to ReChord for Apple Watch across all 20 locales")
    func appleWatchRenamedAllLocales() throws {
        let iosRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let url = iosRoot.appendingPathComponent("App/Localizable.xcstrings")
        let data = try Data(contentsOf: url)
        let root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try #require(root["strings"] as? [String: [String: Any]])
        let watchEntry = try #require(strings["apple_watch"])
        let locs = try #require(watchEntry["localizations"] as? [String: [String: Any]])
        #expect(locs.count == 20)
        for (locale, item) in locs {
            let value = (item["stringUnit"] as? [String: Any])?["value"] as? String ?? ""
            #expect(value.contains("ReChord"), "Locale \(locale) missing ReChord: \(value)")
            #expect(value.contains("Apple Watch"), "Locale \(locale) missing Apple Watch: \(value)")
        }
    }
}
