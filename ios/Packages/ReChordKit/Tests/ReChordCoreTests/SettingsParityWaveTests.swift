// ReChordCoreTests — Settings & Integrations 17-item parity regression tests.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Testing
@testable import ReChordCore

@Suite("Settings & Integrations Parity")
struct SettingsParityWaveTests {

    @Test("JioSaavn defaults to disabled and round-trips when explicitly enabled")
    @MainActor
    func jioSaavnDisabledByDefault() {
        let suiteName = "com.rechord.tests.parity.jiosaavn.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let fresh = AppSettings(defaults: defaults)
        #expect(fresh.jioSaavnEnabled == false)

        fresh.jioSaavnEnabled = true
        let reloaded = AppSettings(defaults: defaults)
        #expect(reloaded.jioSaavnEnabled == true)
    }

    @Test("StreamingAudioQuality exposes 4-rung bestFirst ladder and migrates legacy auto to lossless")
    @MainActor
    func streamingAudioQualityLadderAndMigration() throws {
        #expect(StreamingAudioQuality.bestFirst == [.lossless, .high, .medium, .low])
        #expect(StreamingAudioQuality.fromStored("auto") == .lossless)
        #expect(StreamingAudioQuality.fromStored("AUTO") == .lossless)
        #expect(StreamingAudioQuality.fromStored("lossless") == .lossless)
        #expect(StreamingAudioQuality.fromStored("normal") == .medium)
        #expect(StreamingAudioQuality.fromStored("unknown") == nil)

        // JSON decoding of legacy "auto" string
        let decoded = try JSONDecoder().decode(StreamingAudioQuality.self, from: Data("\"auto\"".utf8))
        #expect(decoded == .lossless)

        // AppSettings migrates persisted "auto" cleanly
        let suiteName = "com.rechord.tests.parity.quality.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set("auto", forKey: "rechord.audio.wifiQuality")
        let settings = AppSettings(defaults: defaults)
        #expect(settings.wifiAudioQuality == .lossless)
        #expect(settings.mobileAudioQuality == .medium)
    }

    @Test("AppIconOption maps default to nil and round-trips all 9 iOS alternate icons")
    func appIconOptionMapping() {
        #expect(AppIconOption.allCases.count == 9)
        #expect(AppIconOption.default.alternateIconName == nil)
        #expect(AppIconOption.fromAlternateIconName(nil) == .default)
        #expect(AppIconOption.fromAlternateIconName("") == .default)
        #expect(AppIconOption.fromAlternateIconName("UnknownIcon") == .default)

        for option in AppIconOption.allCases where option != .default {
            #expect(option.alternateIconName == option.rawValue)
            #expect(AppIconOption.fromAlternateIconName(option.alternateIconName) == option)
            #expect(!option.previewImageName.isEmpty)
        }
    }

    @Test("ReChordBackupCodec v1 round-trips all new Settings parity preferences")
    @MainActor
    func backupCodecRoundTripsNewSettings() throws {
        let srcSuite = "com.rechord.tests.parity.backup.src.\(UUID().uuidString)"
        let dstSuite = "com.rechord.tests.parity.backup.dst.\(UUID().uuidString)"
        let srcDefaults = try #require(UserDefaults(suiteName: srcSuite))
        let dstDefaults = try #require(UserDefaults(suiteName: dstSuite))
        defer {
            srcDefaults.removePersistentDomain(forName: srcSuite)
            dstDefaults.removePersistentDomain(forName: dstSuite)
        }

        let src = AppSettings(defaults: srcDefaults)
        src.jioSaavnEnabled = true
        src.wifiAudioQuality = .medium
        src.mobileAudioQuality = .low
        src.sourceUpgradeSlackSeconds = 12
        src.appFontStyle = .legacy
        src.disableBlendEffects = true
        src.liquidGlassEnabled = false
        src.artistSignaturesEnabled = false
        src.appIconOption = .neonCyan
        src.libraryScrollStyle = .scrollBar
        src.filterNonMusicAudio = false
        src.streamAudioCacheUnlimited = true
        src.showCacheFolder = true
        src.replayGenresEnabled = false
        src.smartVersionAlignment = false
        src.showBestPart = false
        src.appleWatchSyncEnabled = false
        src.appleWatchShowLyrics = false

        let statsDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: statsDir, withIntermediateDirectories: true)
        let stats = ListeningStatsStore(storageURL: statsDir.appendingPathComponent("stats.json"))
        defer { try? FileManager.default.removeItem(at: statsDir) }

        let snapshot = ReChordBackupCodec.exportSnapshot(settings: src, stats: stats)
        let encoded = try ReChordBackupCodec.encode(snapshot)
        let decoded = try ReChordBackupCodec.decode(encoded)

        let dst = AppSettings(defaults: dstDefaults)
        _ = ReChordBackupCodec.apply(decoded, to: dst, stats: stats, listeningMode: .merge)

        #expect(dst.jioSaavnEnabled == true)
        #expect(dst.wifiAudioQuality == .medium)
        #expect(dst.mobileAudioQuality == .low)
        #expect(dst.sourceUpgradeSlackSeconds == 12)
        #expect(dst.appFontStyle == .legacy)
        #expect(dst.disableBlendEffects == true)
        #expect(dst.liquidGlassEnabled == false)
        #expect(dst.artistSignaturesEnabled == false)
        #expect(dst.appIconOption == .neonCyan)
        #expect(dst.libraryScrollStyle == .scrollBar)
        #expect(dst.filterNonMusicAudio == false)
        #expect(dst.streamAudioCacheUnlimited == true)
        #expect(dst.showCacheFolder == true)
        #expect(dst.replayGenresEnabled == false)
        #expect(dst.smartVersionAlignment == false)
        #expect(dst.showBestPart == false)
        #expect(dst.appleWatchSyncEnabled == false)
        #expect(dst.appleWatchShowLyrics == false)
    }

    @Test("effectiveLocalMinDurationSeconds returns 0 when filterNonMusicAudio is disabled")
    @MainActor
    func effectiveLocalMinDurationRespectsFilterToggle() throws {
        let suiteName = "com.rechord.tests.parity.localfilter.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        #expect(settings.filterNonMusicAudio == true)
        #expect(settings.localMinDurationSeconds == 15)
        #expect(settings.effectiveLocalMinDurationSeconds == 15)

        settings.filterNonMusicAudio = false
        #expect(settings.effectiveLocalMinDurationSeconds == 0)

        settings.localMinDurationSeconds = 45
        #expect(settings.effectiveLocalMinDurationSeconds == 0)

        settings.filterNonMusicAudio = true
        #expect(settings.effectiveLocalMinDurationSeconds == 45)
    }
}
