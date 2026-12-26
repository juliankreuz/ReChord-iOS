// ReChordCoreTests — Unit tests for HTTPS artwork normalization, effectiveThumbnailURL fallbacks,
// fresh-install onboarding & audio-only defaults, and backward-compatible backup round-trips.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Testing
@testable import ReChordCore

@Suite("Artwork Normalization, Onboarding & Default Preferences")
struct ArtworkOnboardingAndDefaultsTests {

    @Test("CleartextGuard upgrades public HTTP URLs to HTTPS while preserving HTTPS and private LAN hosts")
    func upgradesPublicHTTPOnly() throws {
        let publicHTTP = try #require(URL(string: "http://static.qobuz.com/images/covers/12/34/cover_600.jpg"))
        let upgraded = CleartextGuard.upgradingPublicHTTPToHTTPS(publicHTTP)
        #expect(upgraded.absoluteString == "https://static.qobuz.com/images/covers/12/34/cover_600.jpg")

        let alreadyHTTPS = try #require(URL(string: "https://lh3.googleusercontent.com/abc=w544-h544"))
        #expect(CleartextGuard.upgradingPublicHTTPToHTTPS(alreadyHTTPS) == alreadyHTTPS)

        let lanHTTP = try #require(URL(string: "http://192.168.1.42:8096/Items/123/Images/Primary"))
        #expect(CleartextGuard.upgradingPublicHTTPToHTTPS(lanHTTP) == lanHTTP)

        let localhostHTTP = try #require(URL(string: "http://localhost:8080/cover.jpg"))
        #expect(CleartextGuard.upgradingPublicHTTPToHTTPS(localhostHTTP) == localhostHTTP)
    }

    @Test("Song.effectiveThumbnailURL upgrades HTTP artwork and falls back to YouTube hqdefault for artless YouTube IDs")
    func effectiveThumbnailURLBehavior() throws {
        let qobuzHTTP = try #require(URL(string: "http://static.qobuz.com/images/covers/ab/cd/1_600.jpg"))
        let qobuzSong = Song(
            videoId: "qobuz:12345",
            title: "Hi-Res Track",
            artist: "Artist",
            thumbnailURL: qobuzHTTP,
            sourceKind: .qobuz
        )
        #expect(qobuzSong.effectiveThumbnailURL?.absoluteString == "https://static.qobuz.com/images/covers/ab/cd/1_600.jpg")

        let artlessYT = Song(
            videoId: "dQw4w9WgXcQ",
            title: "YouTube Track",
            artist: "Artist",
            thumbnailURL: nil,
            sourceKind: .youtube
        )
        #expect(artlessYT.effectiveThumbnailURL?.absoluteString == "https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg")

        let artlessLocal = Song(
            videoId: "local:abc",
            title: "Local Track",
            artist: "Artist",
            thumbnailURL: nil,
            sourceKind: .local
        )
        #expect(artlessLocal.effectiveThumbnailURL == nil)

        let artlessQobuz = Song(
            videoId: "qobuz:99999",
            title: "Qobuz Track",
            artist: "Artist",
            thumbnailURL: nil,
            sourceKind: .qobuz
        )
        #expect(artlessQobuz.effectiveThumbnailURL == nil)
    }

    @Test("Fresh AppSettings defaults to audio-only mode and incomplete onboarding")
    @MainActor
    func freshInstallDefaults() throws {
        let suite = "rechord.test.defaults.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        #expect(settings.preferAudioOnly == true)
        #expect(settings.hasCompletedOnboarding == false)
        #expect(settings.userDisplayName == "")
    }

    @Test("ReChordBackupCodec v1 preserves onboarding state and display name while staying backward-compatible")
    @MainActor
    func backupRoundTripOnboardingFields() throws {
        let suiteA = "rechord.test.backup.onboard.a.\(UUID().uuidString)"
        let suiteB = "rechord.test.backup.onboard.b.\(UUID().uuidString)"
        let defaultsA = try #require(UserDefaults(suiteName: suiteA))
        let defaultsB = try #require(UserDefaults(suiteName: suiteB))
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("rechord-onboard-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer {
            defaultsA.removePersistentDomain(forName: suiteA)
            defaultsB.removePersistentDomain(forName: suiteB)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let source = AppSettings(defaults: defaultsA)
        let sourceStats = ListeningStatsStore(storageURL: tempDir.appendingPathComponent("a.json"), deferDiskLoad: true)
        source.hasCompletedOnboarding = true
        source.userDisplayName = "Julian"
        source.preferAudioOnly = false

        let snapshot = ReChordBackupCodec.exportSnapshot(settings: source, stats: sourceStats)
        let encoded = try ReChordBackupCodec.encode(snapshot)
        let decoded = try ReChordBackupCodec.decode(encoded)

        let restored = AppSettings(defaults: defaultsB)
        let restoredStats = ListeningStatsStore(storageURL: tempDir.appendingPathComponent("b.json"), deferDiskLoad: true)
        #expect(restored.hasCompletedOnboarding == false)
        #expect(restored.userDisplayName == "")
        #expect(restored.preferAudioOnly == true)

        _ = ReChordBackupCodec.apply(decoded, to: restored, stats: restoredStats)
        #expect(restored.hasCompletedOnboarding == true)
        #expect(restored.userDisplayName == "Julian")
        #expect(restored.preferAudioOnly == false)
    }
}
