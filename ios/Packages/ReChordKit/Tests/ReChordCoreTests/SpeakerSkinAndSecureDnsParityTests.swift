// ReChordCoreTests — Comprehensive unit tests for ReChord v1.32.1–v1.32.3 core parity.
// Covers CleartextGuard, NativeCoverAspectMath, DragOnlyVolumeMath, MQA passthrough fidelity & badges,
// TrackSourceKind.qobuz, and AppSettings / ReChordBackupCodec v1 round-trip.

import Foundation
import Testing
@testable import ReChordCore
import ReChordSkinMath

@Suite("ReChord v1.32.3 Core Parity")
struct V1323ParityTests {

    // MARK: - CleartextGuard

    @Test("CleartextGuard permits HTTPS and private/LAN/Tailscale/loopback/local HTTP hosts")
    func cleartextGuardPermitsPrivateAndHttps() throws {
        let allowed = [
            "https://music.example.com/jellyfin",
            "https://8.8.8.8/api",
            "http://localhost:8096",
            "http://127.0.0.1:8096",
            "http://[::1]:8096",
            "http://10.0.0.5:8096",
            "http://172.16.0.1:8096",
            "http://172.31.255.254:8096",
            "http://192.168.1.50:8096",
            "http://169.254.1.10:8096",
            "http://100.64.0.1:8096",
            "http://100.127.255.254:8096",
            "http://nas.local:8096",
            "http://jellyfin.tail1234.ts.net:8096",
            "http://media.lan:8096",
            "http://box.home.arpa:8096",
            "http://mediaserver:8096",
            "http://[fd12:3456:789a::1]:8096",
            "http://[fe80::1]:8096",
        ]
        for raw in allowed {
            let url = try #require(URL(string: raw))
            #expect(CleartextGuard.isAllowed(url) == true, "Expected allowed: \(raw)")
        }
    }

    @Test("CleartextGuard rejects public HTTP hosts, integer/hex IPs, and non-HTTP schemes")
    func cleartextGuardRejectsPublicCleartext() throws {
        let rejected = [
            "http://music.example.com:8096",
            "http://8.8.8.8:8096",
            "http://100.63.255.255:8096",
            "http://100.128.0.1:8096",
            "http://172.15.0.1:8096",
            "http://172.32.0.1:8096",
            "http://134744072:8096",
            "http://0x08080808:8096",
            "http://[2001:4860:4860::8888]:8096",
            "ftp://192.168.1.50/music",
        ]
        for raw in rejected {
            let url = try #require(URL(string: raw))
            #expect(CleartextGuard.isAllowed(url) == false, "Expected rejected: \(raw)")
        }
        #expect(CleartextGuard.isPrivateOrLocalHost("") == false)
        #expect(CleartextGuard.isPrivateOrLocalHost("mediaserver.") == false)
        #expect(CleartextGuard.isPrivateOrLocalHost(".local") == false)
        #expect(CleartextGuard.isPrivateOrLocalHost(".lan") == false)
        #expect(CleartextGuard.isPrivateOrLocalHost("localhost%25.attacker.com") == false)
        #expect(CleartextGuard.isPrivateOrLocalHost("localhost%.attacker.com") == false)
        #expect(CleartextGuard.isPrivateOrLocalHost("localhost%.attacker.com:80") == false)
        #expect(CleartextGuard.isPrivateOrLocalHost("attacker%.example.com:80") == false)
        #expect(CleartextGuard.isPrivateOrLocalHost("::1\0.attacker.com") == false)
        #expect(CleartextGuard.isPrivateOrLocalHost("::ffff:8.8.8.8") == false)
        #expect(CleartextGuard.isPrivateOrLocalHost("::ffff:192.168.1.2") == true)
        #expect(CleartextGuard.isPrivateOrLocalHost("::ffff:127.0.0.1") == true)
        #expect(CleartextGuard.isPrivateOrLocalHost("0000:0000:0000:0000:0000:0000:0000:0001") == true)
        #expect(CleartextGuard.isPrivateOrLocalHost("fe80::1%en0") == true)
        if let encodedHost = URL(string: "http://localhost%25.attacker.com:8096") {
            #expect(CleartextGuard.isAllowed(encodedHost) == false)
        }
        if let encodedZoneColon = URL(string: "http://localhost%25.attacker.com%3a/") {
            #expect(CleartextGuard.isAllowed(encodedZoneColon) == false)
        }
        if let encodedNul = URL(string: "http://%3a%3a1%00.attacker.com/") {
            #expect(CleartextGuard.isAllowed(encodedNul) == false)
        }
        if let encodedIPv6RegName = URL(string: "http://%3a%3a1%25.attacker.com/") {
            #expect(CleartextGuard.isAllowed(encodedIPv6RegName) == false)
        }
        if let encodedLinkLocalRegName = URL(string: "http://fe80%3a%3a1%25foo.attacker.com/") {
            #expect(CleartextGuard.isAllowed(encodedLinkLocalRegName) == false)
        }
        let zonedLinkLocal = try #require(URL(string: "http://[fe80::1%25en0]:8096/"))
        #expect(CleartextGuard.isAllowed(zonedLinkLocal) == true)
        let uncompressedLoopback = try #require(URL(string: "http://[0000:0000:0000:0000:0000:0000:0000:0001]:8096"))
        #expect(CleartextGuard.isAllowed(uncompressedLoopback) == true)
    }

    // MARK: - NativeCoverAspectMath

    @Test("NativeCoverAspectMath fits artwork inside bounds, clamps extremes, and guards non-finite values")
    func nativeCoverAspectMathBoundsAndClamping() {
        let square = NativeCoverAspectMath.fitNativeAspectBox(maxWidth: 320, maxHeight: 320, aspect: 1.0)
        #expect(abs(square.width - 320) < 0.001)
        #expect(abs(square.height - 320) < 0.001)

        // 16:9 widescreen inside 320x320 -> width 320, height 180
        let wide = NativeCoverAspectMath.fitNativeAspectBox(maxWidth: 320, maxHeight: 320, aspect: 16.0 / 9.0)
        #expect(abs(wide.width - 320) < 0.001)
        #expect(abs(wide.height - 180) < 0.001)
        #expect(wide.width <= 320 && wide.height <= 320)

        // Portrait 2:3 inside 320x300 -> height 300, width 200
        let portrait = NativeCoverAspectMath.fitNativeAspectBox(maxWidth: 320, maxHeight: 300, aspect: 2.0 / 3.0)
        #expect(abs(portrait.height - 300) < 0.001)
        #expect(abs(portrait.width - 200) < 0.001)

        // Extreme wide aspect clamped to maxAspect (2.5)
        let ultraWide = NativeCoverAspectMath.fitNativeAspectBox(maxWidth: 250, maxHeight: 250, aspect: 10.0)
        #expect(abs(ultraWide.width - 250) < 0.001)
        #expect(abs(ultraWide.height - 100) < 0.001)

        // Extreme tall aspect clamped to minAspect (0.45)
        let ultraTall = NativeCoverAspectMath.fitNativeAspectBox(maxWidth: 200, maxHeight: 200, aspect: 0.1)
        #expect(abs(ultraTall.height - 200) < 0.001)
        #expect(abs(ultraTall.width - 90) < 0.001)

        // Nil or non-finite aspect falls back to 1:1
        let fallback = NativeCoverAspectMath.fitNativeAspectBox(maxWidth: 300, maxHeight: 240, aspect: nil)
        #expect(abs(fallback.width - 240) < 0.001)
        #expect(abs(fallback.height - 240) < 0.001)

        let nanAspect = NativeCoverAspectMath.fitNativeAspectBox(maxWidth: 300, maxHeight: 240, aspect: .nan)
        #expect(abs(nanAspect.width - 240) < 0.001)

        // Zero / non-finite container bounds return 0x0
        let zero = NativeCoverAspectMath.fitNativeAspectBox(maxWidth: 0, maxHeight: 300, aspect: 1.5)
        #expect(zero == SkinSize(width: 0, height: 0))
        let inf = NativeCoverAspectMath.fitNativeAspectBox(maxWidth: .infinity, maxHeight: 300, aspect: 1.5)
        #expect(inf == SkinSize(width: 0, height: 0))
    }

    // MARK: - DragOnlyVolumeMath

    @Test("DragOnlyVolumeMath clamps every step with zero edge dead-zone, supports RTL, and filters vertical swipes")
    func dragOnlyVolumeMathBehavior() {
        let up = DragOnlyVolumeMath.stepRelativeSlider(current: 0.5, dragDeltaPx: 50, widthPx: 200)
        #expect(abs(up - 0.75) < 0.0001)

        let pegged = DragOnlyVolumeMath.stepRelativeSlider(current: 0.9, dragDeltaPx: 100, widthPx: 200)
        #expect(pegged == 1.0)
        let reversed = DragOnlyVolumeMath.stepRelativeSlider(current: pegged, dragDeltaPx: -20, widthPx: 200)
        #expect(abs(reversed - 0.9) < 0.0001)

        let rtl = DragOnlyVolumeMath.stepRelativeSlider(current: 0.5, dragDeltaPx: -40, widthPx: 200, isRTL: true)
        #expect(abs(rtl - 0.7) < 0.0001)

        #expect(DragOnlyVolumeMath.stepRelativeSlider(current: 0.4, dragDeltaPx: 30, widthPx: 0) == 0.4)
        #expect(DragOnlyVolumeMath.stepRelativeSlider(current: 0.4, dragDeltaPx: .nan, widthPx: 200) == 0.4)

        #expect(DragOnlyVolumeMath.shouldEngageHorizontalDrag(translationX: 3, translationY: 0) == false)
        #expect(DragOnlyVolumeMath.shouldEngageHorizontalDrag(translationX: 12, translationY: 20) == false)
        #expect(DragOnlyVolumeMath.shouldEngageHorizontalDrag(translationX: 12, translationY: 12) == false)
        #expect(DragOnlyVolumeMath.shouldEngageHorizontalDrag(translationX: 12, translationY: 4) == true)
        #expect(DragOnlyVolumeMath.shouldEngageHorizontalDrag(translationX: -14, translationY: 5) == true)
        #expect(DragOnlyVolumeMath.shouldEngageHorizontalDrag(translationX: .nan, translationY: 0) == false)
    }

    // MARK: - MQA Passthrough Fidelity & Song Badges

    @Test("AudioFidelity flags MQA passthrough only when native USB bit-perfect path is intact")
    func mqaPassthroughFidelity() {
        let bitPerfectMqa = AudioFidelity.assess(AudioFidelity.Inputs(
            routeKind: .usbDAC,
            outputPortName: "Reference DAC",
            sourceSampleRateHz: 48_000,
            outputSampleRateHz: 48_000,
            sourceBitDepth: 24,
            outputBitDepth: 24,
            dspBypassed: true,
            systemOutputVolume: 1.0,
            purePathRequested: true,
            isMqa: true,
            mqaOriginalSampleRateHz: 192_000
        ))
        #expect(bitPerfectMqa.isMqaPassthrough == true)
        #expect(bitPerfectMqa.score == 100)
        #expect(bitPerfectMqa.verification == .nativeRateMatch)

        let resampledMqa = AudioFidelity.assess(AudioFidelity.Inputs(
            routeKind: .usbDAC,
            outputPortName: "Reference DAC",
            sourceSampleRateHz: 44_100,
            outputSampleRateHz: 48_000,
            sourceBitDepth: 24,
            outputBitDepth: 24,
            dspBypassed: true,
            systemOutputVolume: 1.0,
            purePathRequested: true,
            isMqa: true,
            mqaOriginalSampleRateHz: 88_200
        ))
        #expect(resampledMqa.isMqaPassthrough == false)

        let bluetoothMqa = AudioFidelity.assess(AudioFidelity.Inputs(
            routeKind: .bluetooth,
            outputPortName: "Headphones",
            sourceSampleRateHz: 48_000,
            outputSampleRateHz: 48_000,
            dspBypassed: true,
            systemOutputVolume: 1.0,
            purePathRequested: true,
            isMqa: true,
            mqaOriginalSampleRateHz: 96_000
        ))
        #expect(bluetoothMqa.isMqaPassthrough == false)

        let mqaSong = Song(
            videoId: "local:mqa1",
            title: "Master Track",
            artist: "Studio",
            sourceKind: .local,
            codecName: "FLAC",
            sampleRateHz: 48_000,
            bitDepth: 24,
            isMqa: true,
            mqaOriginalSampleRateHz: 192_000
        )
        #expect(mqaSong.technicalBadgeText?.contains("MQA") == true)
        #expect(mqaSong.technicalBadgeText?.contains("192") == true)
    }

    // MARK: - Qobuz Track Source & Backup Round-Trip

    @Test("Song.isYouTubeTrack treats qobuz tracks and qobuz: prefixes as non-YouTube")
    func qobuzTrackSourceClassification() {
        let qobuzTrack = Song(
            videoId: "qobuz:12345678",
            title: "Lossless Song",
            artist: "Hi-Res Artist",
            sourceKind: .qobuz
        )
        #expect(qobuzTrack.isYouTubeTrack == false)

        let prefixedAsYouTube = Song(
            videoId: "qobuz:12345678",
            title: "Lossless Song",
            artist: "Hi-Res Artist",
            sourceKind: .youtube
        )
        #expect(prefixedAsYouTube.isYouTubeTrack == false)
    }

    @MainActor
    @Test("ReChordBackupCodec v1 round-trips v1.32.1-v1.32.3 settings and Android snake_case aliases")
    func backupRoundTripV1323Settings() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord_v1323_backup_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let srcSuite = "rechord.test.v1323.src.\(UUID().uuidString)"
        let srcDefaults = try #require(UserDefaults(suiteName: srcSuite))
        defer { srcDefaults.removePersistentDomain(forName: srcSuite) }
        let srcSettings = AppSettings(defaults: srcDefaults)
        srcSettings.nativeAspectArtwork = true
        srcSettings.fullBleedDetailArtwork = false
        srcSettings.detailMeshBackground = false
        srcSettings.qobuzEnabled = false

        let srcStats = ListeningStatsStore(storageURL: tempDir.appendingPathComponent("src_stats.json"))
        let snapshot = ReChordBackupCodec.exportSnapshot(settings: srcSettings, stats: srcStats)
        let encoded = try ReChordBackupCodec.encode(snapshot)
        let decoded = try ReChordBackupCodec.decode(encoded)

        let dstSuite = "rechord.test.v1323.dst.\(UUID().uuidString)"
        let dstDefaults = try #require(UserDefaults(suiteName: dstSuite))
        defer { dstDefaults.removePersistentDomain(forName: dstSuite) }
        let dstSettings = AppSettings(defaults: dstDefaults)
        let dstStats = ListeningStatsStore(storageURL: tempDir.appendingPathComponent("dst_stats.json"))

        _ = ReChordBackupCodec.apply(decoded, to: dstSettings, stats: dstStats)
        #expect(dstSettings.nativeAspectArtwork == true)
        #expect(dstSettings.fullBleedDetailArtwork == false)
        #expect(dstSettings.detailMeshBackground == false)
        #expect(dstSettings.qobuzEnabled == false)

        // Verify snake_case Android backup compatibility
        let aliasSuite = "rechord.test.v1323.alias.\(UUID().uuidString)"
        let aliasDefaults = try #require(UserDefaults(suiteName: aliasSuite))
        defer { aliasDefaults.removePersistentDomain(forName: aliasSuite) }
        let aliasSettings = AppSettings(defaults: aliasDefaults)

        let androidJson = """
        {
          "app": "rechord",
          "version": 1,
          "versionName": "1.32.3",
          "exportedAt": "2026-12-25T00:00:00Z",
          "settings": {
            "native_aspect_artwork": { "type": "bool", "value": "true" },
            "full_bleed_detail_artwork": { "type": "bool", "value": "false" },
            "detail_mesh_background": { "type": "bool", "value": "false" },
            "qobuz_enabled": { "type": "bool", "value": "false" }
          },
          "listening": []
        }
        """
        let fromAndroid = try ReChordBackupCodec.decode(Data(androidJson.utf8))
        _ = ReChordBackupCodec.apply(fromAndroid, to: aliasSettings, stats: dstStats)
        #expect(aliasSettings.nativeAspectArtwork == true)
        #expect(aliasSettings.fullBleedDetailArtwork == false)
        #expect(aliasSettings.detailMeshBackground == false)
        #expect(aliasSettings.qobuzEnabled == false)
    }
}
