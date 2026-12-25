import Foundation
import Testing
@testable import ReChordCore
import ReChordSkinMath

extension ReChordCoreTests {
    // MARK: - Full-Bleed Artwork, SearchHistoryStore & PosterExpressiveMath Tests

    @Test("AppSettings.fullBleedArtwork defaults to true, persists, and stays v1 backup compatible")
    @MainActor
    func fullBleedArtworkPersistenceAndBackupCompatibility() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord_fullbleed_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteA = "rechord.fullbleed.a.\(UUID().uuidString)"
        let suiteB = "rechord.fullbleed.b.\(UUID().uuidString)"
        let suiteLegacy = "rechord.fullbleed.legacy.\(UUID().uuidString)"
        let defaultsA = UserDefaults(suiteName: suiteA) ?? .standard
        let defaultsB = UserDefaults(suiteName: suiteB) ?? .standard
        let defaultsLegacy = UserDefaults(suiteName: suiteLegacy) ?? .standard
        defer {
            defaultsA.removePersistentDomain(forName: suiteA)
            defaultsB.removePersistentDomain(forName: suiteB)
            defaultsLegacy.removePersistentDomain(forName: suiteLegacy)
        }

        let src = AppSettings(defaults: defaultsA)
        #expect(src.fullBleedArtwork)
        src.fullBleedArtwork = false

        let reloaded = AppSettings(defaults: defaultsA)
        #expect(!reloaded.fullBleedArtwork)

        let stats = ListeningStatsStore(storageURL: tempDir.appendingPathComponent("stats.json"))
        let exported = ReChordBackupCodec.exportSnapshot(settings: src, stats: stats)
        let data = try ReChordBackupCodec.encode(exported)
        let decoded = try ReChordBackupCodec.decode(data)

        let dst = AppSettings(defaults: defaultsB)
        #expect(dst.fullBleedArtwork)
        _ = ReChordBackupCodec.apply(decoded, to: dst, stats: ListeningStatsStore(storageURL: tempDir.appendingPathComponent("dst.json")))
        #expect(!dst.fullBleedArtwork)

        // Legacy v1 snapshot without "fullBleedArtwork" preserves default true
        var raw = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        if var settingsDict = raw["settings"] as? [String: Any] {
            settingsDict.removeValue(forKey: "fullBleedArtwork")
            raw["settings"] = settingsDict
        }
        let legacyData = try JSONSerialization.data(withJSONObject: raw)
        let legacyDecoded = try ReChordBackupCodec.decode(legacyData)
        let legacyDst = AppSettings(defaults: defaultsLegacy)
        _ = ReChordBackupCodec.apply(legacyDecoded, to: legacyDst, stats: ListeningStatsStore(storageURL: tempDir.appendingPathComponent("legacy.json")))
        #expect(legacyDst.fullBleedArtwork)
    }

    @Test("SearchHistoryStore deduplicates case-insensitively, caps at 30, separates queries, and persists")
    @MainActor
    func searchHistoryStoreBehaviorAndPersistence() {
        let suite = "rechord.search.history.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = SearchHistoryStore(defaults: defaults)
        #expect(store.entries.isEmpty)

        store.recordQuery("   ") // ignored
        #expect(store.entries.isEmpty)

        store.recordQuery("Daft Punk", nowMs: 1000)
        store.recordSong(sampleSong("vid-1", title: "Instant Crush"), nowMs: 2000)
        store.recordBrowse(
            type: .album,
            browseId: "MPREb_123",
            title: "Random Access Memories",
            subtitle: "Daft Punk",
            thumbnailURL: "https://example.com/ram.jpg",
            nowMs: 3000
        )
        // Re-recording query with different casing moves it to the top without duplicating
        store.recordQuery("daft punk", nowMs: 4000)

        #expect(store.entries.count == 3)
        #expect(store.entries.first?.type == .query)
        #expect(store.entries.first?.title == "daft punk")
        #expect(store.recentQueries.count == 1)
        #expect(store.entries[1].type == .album)
        #expect(store.entries[2].type == .song)

        // Reload from UserDefaults
        let reloaded = SearchHistoryStore(defaults: defaults)
        #expect(reloaded.entries.count == 3)
        #expect(reloaded.entries.first?.title == "daft punk")

        // Cap at 30 items
        for i in 1...35 {
            reloaded.recordQuery("query-\(i)", nowMs: Int64(5000 + i))
        }
        #expect(reloaded.entries.count == SearchHistoryStore.maxEntries)
        #expect(reloaded.entries.first?.title == "query-35")

        // Remove single entry and clearAll
        if let firstId = reloaded.entries.first?.id {
            reloaded.remove(id: firstId)
        }
        #expect(reloaded.entries.count == SearchHistoryStore.maxEntries - 1)

        reloaded.clearAll()
        #expect(reloaded.entries.isEmpty)
        #expect(SearchHistoryStore(defaults: defaults).entries.isEmpty)
    }

    @Test("PosterExpressiveMath sizes typography, emphasizes words, balances wrapping, clamps stack scale, and detects interludes")
    func posterExpressiveMathParity() {
        // 1. maxBaseFontSize bounds
        #expect(PosterExpressiveMath.maxBaseFontSize(width: 40, height: 60) == 14.0)
        #expect(PosterExpressiveMath.maxBaseFontSize(width: 40, height: 120) == 22.0)
        #expect(PosterExpressiveMath.maxBaseFontSize(width: 1000, height: 1000) == 116.0)
        let normalStage = PosterExpressiveMath.maxBaseFontSize(width: 340, height: 220)
        #expect(normalStage > 80.0 && normalStage <= 116.0)

        // 2. wordScales: first shortest >= 3 chars gets 1.55x; >= 9 gets 0.86x; >= 11 gets 0.74x; single word stays 1.0x
        #expect(PosterExpressiveMath.wordScales(for: ["Echoes"]) == [1.0])
        let scales = PosterExpressiveMath.wordScales(for: ["In", "the", "moonlight", "extraordinary", "sky"])
        // "the" is the first word with len >= 3 and len == 3 ("sky" is also 3, first wins)
        #expect(scales == [1.0, 1.55, 0.86, 0.74, 1.0])

        // 3. balancedPosterWrap avoids awkward orphans when splitting 4 equal words across 2 rows
        let rows = PosterExpressiveMath.balancedPosterWrap(
            wordWidths: [90, 90, 90, 90],
            space: 10,
            fitWidth: 300
        )
        // Greedy would put 3 on row 0 and orphan 1 on row 1; DP balances 2 + 2
        #expect(rows == [0, 0, 1, 1])

        // 4. binarySearchMaxFit converges tightly near threshold
        let fitted = PosterExpressiveMath.binarySearchMaxFit(minSize: 10, maxSize: 100, iterations: 10) { $0 <= 42.5 }
        #expect(fitted <= 42.5 && fitted >= 42.0)

        // 5. stackFitScale clamps within 0.35...1.0
        #expect(PosterExpressiveMath.stackFitScale(heights: [80, 80], holds: [1.0, 1.0], gap: 16, containerHeight: 200) == 1.0)
        let shrunk = PosterExpressiveMath.stackFitScale(heights: [150, 150], holds: [1.0, 1.0], gap: 20, containerHeight: 160)
        #expect(abs(shrunk - 0.5) < 0.01)
        let floored = PosterExpressiveMath.stackFitScale(heights: [500, 500], holds: [1.0, 1.0], gap: 20, containerHeight: 100)
        #expect(floored == 0.35)

        // 6. smootherStepFeatherStops monotonically decreases from 1.0 to 0.0
        let stops = PosterExpressiveMath.smootherStepFeatherStops(fadeStart: 0.58, steps: 10)
        #expect(stops.first?.location == 0.0 && stops.first?.opacity == 1.0)
        #expect(stops.last?.location == 1.0 && stops.last?.opacity == 0.0)
        for i in 1..<stops.count {
            #expect(stops[i].location >= stops[i - 1].location)
            #expect(stops[i].opacity <= stops[i - 1].opacity + 1e-9)
        }

        // 7. RTL detection & CJK sungLength
        #expect(PosterExpressiveMath.isRtlText("مرحبا بالعالم"))
        #expect(!PosterExpressiveMath.isRtlText("Hello world"))
        #expect(PosterExpressiveMath.sungLength("東京") == 6)
        #expect(PosterExpressiveMath.sungLength("Hi") == 2)

        // 8. Interlude detection for >= 4000 ms intro and mid-track gaps
        let entries = PosterExpressiveMath.prepareLines(lines: [
            LyricLine(timeMs: 6_000, text: "First line", sungUntilMs: 8_000),
            LyricLine(timeMs: 15_000, text: "Second line", sungUntilMs: 18_000),
        ])
        let ends: [Int64] = [8_000, 18_000]
        let enterAts = PosterExpressiveMath.enterTimes(for: entries)
        let interludes = PosterExpressiveMath.interludes(
            entries: entries,
            ends: ends,
            enterAts: enterAts,
            duet: false,
            rtl: false
        )
        #expect(interludes.count == 2)
        #expect(interludes[0].afterIndex == -1)
        #expect(interludes[1].afterIndex == 0)
    }

    @Test("StreamFormatProbe parses real FLAC/ALAC/WAV/AAC/Atmos/MP3 headers and rejects HTML or JSON error bodies")
    func streamFormatProbeVerification() {
        // 1. FLAC STREAMINFO: 24-bit / 96 kHz / 2ch
        var flac24_96 = Data([0x66, 0x4C, 0x61, 0x43, 0x80, 0x00, 0x00, 0x22]) // "fLaC" + last-block STREAMINFO len 34
        flac24_96.append(contentsOf: [UInt8](repeating: 0, count: 10)) // min/max block & frame sizes
        // 20-bit sampleRate (96000 = 0x17700), 3-bit channels-1 (1), 5-bit bps-1 (23 = 0x17), 36-bit totalSamples
        let sr96: UInt32 = 96_000
        let b0 = UInt8((sr96 >> 12) & 0xFF)
        let b1 = UInt8((sr96 >> 4) & 0xFF)
        let b2 = UInt8(((sr96 & 0x0F) << 4) | (1 << 1) | ((23 >> 4) & 0x01))
        let b3 = UInt8((23 & 0x0F) << 4)
        flac24_96.append(contentsOf: [b0, b1, b2, b3, 0, 0, 0, 0])
        flac24_96.append(contentsOf: [UInt8](repeating: 0, count: 16)) // MD5
        let probedFlacHiRes = StreamFormatProbe.probe(data: flac24_96)
        #expect(probedFlacHiRes?.codecName == "FLAC")
        #expect(probedFlacHiRes?.isLossless == true)
        #expect(probedFlacHiRes?.sampleRateHz == 96_000)
        #expect(probedFlacHiRes?.bitDepth == 24)
        #expect(probedFlacHiRes?.channelCount == 2)

        // 2. FLAC STREAMINFO: 16-bit / 44.1 kHz / 2ch
        var flac16_44 = Data([0x66, 0x4C, 0x61, 0x43, 0x80, 0x00, 0x00, 0x22])
        flac16_44.append(contentsOf: [UInt8](repeating: 0, count: 10))
        let sr44: UInt32 = 44_100
        flac16_44.append(contentsOf: [
            UInt8((sr44 >> 12) & 0xFF),
            UInt8((sr44 >> 4) & 0xFF),
            UInt8(((sr44 & 0x0F) << 4) | (1 << 1) | ((15 >> 4) & 0x01)),
            UInt8((15 & 0x0F) << 4),
            0, 0, 0, 0,
        ])
        flac16_44.append(contentsOf: [UInt8](repeating: 0, count: 16))
        let probedFlacCD = StreamFormatProbe.probe(data: flac16_44)
        #expect(probedFlacCD?.codecName == "FLAC")
        #expect(probedFlacCD?.isLossless == true)
        #expect(probedFlacCD?.sampleRateHz == 44_100)
        #expect(probedFlacCD?.bitDepth == 16)

        // 3. MP4 with ALAC box + ALACSpecificConfig (24-bit / 48 kHz / 2ch)
        var alacMP4 = Data([0x00, 0x00, 0x00, 0x18])
        alacMP4.append(contentsOf: "ftypM4A ".utf8)
        alacMP4.append(contentsOf: [0, 0, 0, 0])
        alacMP4.append(contentsOf: "M4A ".utf8)
        alacMP4.append(contentsOf: [0x00, 0x00, 0x00, 0x24])
        alacMP4.append(contentsOf: "alac".utf8)
        alacMP4.append(contentsOf: [0, 0, 0, 0]) // fullbox version/flags
        alacMP4.append(contentsOf: [0x00, 0x00, 0x10, 0x00]) // frameLength = 4096
        alacMP4.append(contentsOf: [0x00, 24, 40, 10, 14, 2]) // compatibleVersion, bitDepth=24, pb, mb, kb, numChannels=2
        alacMP4.append(contentsOf: [0x00, 0xFF, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]) // maxRun, maxFrameBytes, avgBitRate
        alacMP4.append(contentsOf: [0x00, 0x00, 0xBB, 0x80]) // sampleRate = 48000
        let probedAlac = StreamFormatProbe.probe(data: alacMP4)
        #expect(probedAlac?.codecName == "ALAC")
        #expect(probedAlac?.isLossless == true)
        #expect(probedAlac?.bitDepth == 24)
        #expect(probedAlac?.sampleRateHz == 48_000)
        #expect(probedAlac?.channelCount == 2)

        // 4. MP4 with mp4a (AAC) MUST report lossy AAC, never lossless
        var aacMP4 = Data([0x00, 0x00, 0x00, 0x14])
        aacMP4.append(contentsOf: "ftypisom".utf8)
        aacMP4.append(contentsOf: [0, 0, 0, 0])
        aacMP4.append(contentsOf: "mp4a".utf8)
        let probedAac = StreamFormatProbe.probe(data: aacMP4, contentType: "audio/mp4")
        #expect(probedAac?.codecName == "AAC")
        #expect(probedAac?.isLossless == false)

        // 5. MP4 with ec-3 (Dolby Atmos / E-AC-3)
        var atmosMP4 = Data([0x00, 0x00, 0x00, 0x14])
        atmosMP4.append(contentsOf: "ftypmp42".utf8)
        atmosMP4.append(contentsOf: [0, 0, 0, 0])
        atmosMP4.append(contentsOf: "ec-3".utf8)
        let probedAtmos = StreamFormatProbe.probe(data: atmosMP4)
        #expect(probedAtmos?.isDolbyAtmos == true)
        #expect(probedAtmos?.isLossless == false)

        // 6. WAV 24-bit / 48 kHz
        var wav = Data("RIFF".utf8)
        wav.append(contentsOf: [0x24, 0x00, 0x00, 0x00])
        wav.append(contentsOf: "WAVEfmt ".utf8)
        wav.append(contentsOf: [16, 0, 0, 0, 1, 0, 2, 0]) // PCM, 2ch
        wav.append(contentsOf: [0x80, 0xBB, 0x00, 0x00]) // 48000 Hz
        wav.append(contentsOf: [0x00, 0x65, 0x04, 0x00, 6, 0, 24, 0]) // byteRate, blockAlign=6, bits=24
        let probedWav = StreamFormatProbe.probe(data: wav)
        #expect(probedWav?.codecName == "WAV")
        #expect(probedWav?.isLossless == true)
        #expect(probedWav?.sampleRateHz == 48_000)
        #expect(probedWav?.bitDepth == 24)

        // 7. ID3 MP3
        let mp3 = Data("ID3\u{03}\u{00}\u{00}\u{00}\u{00}\u{00}\u{00}padding_bytes".utf8)
        let probedMp3 = StreamFormatProbe.probe(data: mp3)
        #expect(probedMp3?.codecName == "MP3")
        #expect(probedMp3?.isLossless == false)

        // 8. HTML / JSON error bodies MUST return nil even if URL ends in .flac
        let htmlErr = Data("<!DOCTYPE html><html><body>403 Forbidden</body></html>".utf8)
        let jsonErr = Data(#"{"error":"rate limited","status":429}"#.utf8)
        let flacURL = URL(string: "https://cdn.example.com/track.flac")
        #expect(StreamFormatProbe.probe(data: htmlErr, contentType: "audio/flac", url: flacURL) == nil)
        #expect(StreamFormatProbe.probe(data: jsonErr, contentType: "audio/flac", url: flacURL) == nil)
    }

    @Test("PlaybackAudioFormat.qualityTier classifies Upgrading, Hi-Res Lossless, Lossless, Dolby Atmos, High Quality, and hidden low-bitrate lossy")
    func audioQualityTierClassification() {
        let hiRes24 = PlaybackAudioFormat(codecName: "FLAC", sourceSampleRateHz: 48_000, sourceBitDepth: 24)
        #expect(hiRes24.qualityTier(isUpgrading: false) == .hiResLossless)
        #expect(hiRes24.qualityTier(isUpgrading: true) == .upgrading)

        let hiRes96 = PlaybackAudioFormat(codecName: "ALAC", sourceSampleRateHz: 96_000, sourceBitDepth: 16)
        #expect(hiRes96.qualityTier(isUpgrading: false) == .hiResLossless)

        let cdLossless = PlaybackAudioFormat(codecName: "FLAC", sourceSampleRateHz: 44_100, sourceBitDepth: 16)
        #expect(cdLossless.qualityTier(isUpgrading: false) == .lossless)

        let atmos = PlaybackAudioFormat(codecName: "E-AC-3", sourceSampleRateHz: 48_000, sourceBitDepth: 16, bitrateKbps: 768, isDolbyAtmos: true)
        #expect(atmos.qualityTier(isUpgrading: false) == .dolbyAtmos)

        let highAac = PlaybackAudioFormat(codecName: "AAC", sourceSampleRateHz: 44_100, sourceBitDepth: 16, bitrateKbps: 320)
        #expect(highAac.qualityTier(isUpgrading: false) == .highQuality)

        let highMp3 = PlaybackAudioFormat(codecName: "MP3", sourceSampleRateHz: 44_100, sourceBitDepth: 16, bitrateKbps: 256)
        #expect(highMp3.qualityTier(isUpgrading: false) == .highQuality)

        let lowAac = PlaybackAudioFormat(codecName: "AAC", sourceSampleRateHz: 44_100, sourceBitDepth: 16, bitrateKbps: 128)
        #expect(lowAac.qualityTier(isUpgrading: false) == .none)
        #expect(PlaybackAudioFormat.empty.qualityTier(isUpgrading: false) == .none)
    }

    @Test("VinylTonearmGeometry matches Android RecordGeometry proportions, top-flush portrait disc, and maxDiscBottom cap")
    func vinylLabelAndGrooveRatios() {
        let fullStage = SkinSize(width: 402, height: 874)
        let geo = VinylTonearmGeometry(
            stageSize: fullStage,
            landscape: false,
            fullDisc: false,
            mountTopInset: 62,
            maxDiscBottom: 568
        )
        #expect(abs(geo.labelRadius - geo.platterRadius * 0.516) < 1e-6)
        #expect(abs(geo.innerGrooveRadius - geo.platterRadius * 0.565) < 1e-6)
        #expect(abs(geo.outerGrooveRadius - geo.platterRadius * 0.952) < 1e-6)
        // Android portrait RecordGeometry: large 0.703*w disc starting flush at y = 0, cropped off left edge
        #expect(abs(geo.platterRadius - fullStage.width * 0.703) < 0.5)
        #expect(abs(geo.platterCenter.y - geo.platterRadius) < 1e-6)
        #expect(geo.platterCenter.x - geo.platterRadius < 0)
        #expect(abs(geo.armLength - geo.platterRadius * 1.39) < 1e-6)
        #expect(geo.pivot.y > 62)

        // Tighter maxDiscBottom caps the portrait disc cleanly above Track Name
        let capped = VinylTonearmGeometry(
            stageSize: fullStage,
            landscape: false,
            fullDisc: false,
            mountTopInset: 62,
            maxDiscBottom: 460
        )
        #expect(abs(capped.platterRadius - 230.0) < 1e-6)
        #expect(abs(capped.platterCenter.y + capped.platterRadius - 460.0) < 1e-6)
    }

    @Test("LyricsLineResolver swaps primary/secondary cleanly and PosterExpressiveMath carries subText & subAlpha")
    func posterRomanizationResolutionAndPrepareLines() {
        let original = [
            LyricLine(
                id: 0,
                timeMs: 1_000,
                text: "夜に駆ける",
                background: LyricLine(id: 100, timeMs: 1_500, text: "ほら", alignment: .end)
            ),
            LyricLine(id: 1, timeMs: 4_000, text: "Yeah"),
        ]
        let romanized = [
            LyricLine(
                id: 0,
                timeMs: 1_000,
                text: "Yoru ni kakeru",
                background: LyricLine(id: 100, timeMs: 1_500, text: "Hora", alignment: .end)
            ),
            LyricLine(id: 1, timeMs: 4_000, text: "Yeah"),
        ]

        let noSec = LyricsLineResolver.resolve(original: original, activeSecondary: nil, swap: true)
        #expect(noSec.primary == original)
        #expect(noSec.subLines == nil)

        let defRes = LyricsLineResolver.resolve(original: original, activeSecondary: romanized, swap: false)
        #expect(defRes.primary == original)
        #expect(defRes.subLines == romanized)

        let swapRes = LyricsLineResolver.resolve(original: original, activeSecondary: romanized, swap: true)
        #expect(swapRes.primary == romanized)
        #expect(swapRes.subLines == original)

        let entries = PosterExpressiveMath.prepareLines(
            lines: defRes.primary,
            subLines: defRes.subLines,
            subAlpha: 0.74
        )
        #expect(entries.count == 3) // Lead 0, Background 0, Lead 1
        #expect(entries[0].line.text == "夜に駆ける")
        #expect(entries[0].subText == "Yoru ni kakeru")
        #expect(abs(entries[0].subAlpha - 0.74) < 1e-9)
        #expect(entries[1].isBackground)
        #expect(entries[1].line.text == "ほら")
        #expect(entries[1].subText == "Hora")
        // Identical subText ("Yeah" == "Yeah") must be suppressed
        #expect(entries[2].line.text == "Yeah")
        #expect(entries[2].subText == nil)
    }

    @Test("AppSettings autoRomanizeLyrics & swapTranslatedLyrics default, persist, and round-trip in v1 backups")
    @MainActor
    func lyricsRomanizationSettingsPersistenceAndBackup() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord-rom-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteSrc = "rechord.rom.src.\(UUID().uuidString)"
        let suiteDst = "rechord.rom.dst.\(UUID().uuidString)"
        let defaultsSrc = UserDefaults(suiteName: suiteSrc) ?? .standard
        let defaultsDst = UserDefaults(suiteName: suiteDst) ?? .standard
        defer {
            defaultsSrc.removePersistentDomain(forName: suiteSrc)
            defaultsDst.removePersistentDomain(forName: suiteDst)
        }

        let src = AppSettings(defaults: defaultsSrc)
        // Fresh-install defaults match Android
        #expect(src.autoRomanizeLyrics == true)
        #expect(src.swapTranslatedLyrics == false)

        src.autoRomanizeLyrics = false
        src.swapTranslatedLyrics = true
        let reloaded = AppSettings(defaults: defaultsSrc)
        #expect(reloaded.autoRomanizeLyrics == false)
        #expect(reloaded.swapTranslatedLyrics == true)

        let stats = ListeningStatsStore(storageURL: tempDir.appendingPathComponent("stats.json"))
        let exported = ReChordBackupCodec.exportSnapshot(settings: src, stats: stats)
        let encoded = try ReChordBackupCodec.encode(exported)
        let decoded = try ReChordBackupCodec.decode(encoded)

        let dst = AppSettings(defaults: defaultsDst)
        let dstStats = ListeningStatsStore(storageURL: tempDir.appendingPathComponent("dst_stats.json"))
        _ = ReChordBackupCodec.apply(decoded, to: dst, stats: dstStats)
        #expect(dst.autoRomanizeLyrics == false)
        #expect(dst.swapTranslatedLyrics == true)
    }

    @Test("TapeReelsGeometry matches Android portrait corner/bottom anchors and preserves landscape unclipped transport")
    func tapeDeckWidenedEndGapsAndUnclippedTransport() {
        let portraitStage = SkinSize(width: 402, height: 874)
        let maxBottom = 568.0
        let portrait = TapeReelsGeometry(stageSize: portraitStage, layout: .portrait, maxBottom: maxBottom)
        // Supply reel sits flush in the upper-right corner (y = radius, cropped off right edge)
        #expect(abs(portrait.supply.y - portrait.radius) < 1e-6)
        #expect(portrait.supply.x + portrait.radius > portraitStage.width)
        // Take-up reel sits directly above Track Name on the lower-left (bottom == maxBottom, cropped off left edge)
        #expect(abs((portrait.takeUp.y + portrait.radius) - maxBottom) < 1e-6)
        #expect(portrait.takeUp.x - portrait.radius < 0)
        // Reels never overlap each other
        #expect(portrait.takeUp.distance(to: portrait.supply) >= portrait.radius * 2.04 - 1e-4)

        for mode in [TapeReelLayoutMode.level, .staggered, .cropped] {
            let size = SkinSize(width: 420, height: 340)
            let geo = TapeReelsGeometry(stageSize: size, layout: mode)
            #expect(geo.hasTransport)
            #expect(geo.takeUp.distance(to: geo.supply) >= geo.radius * 2.0)
            // Transport pinch roller stays strictly inside bottom edge with margin
            if let pinch = geo.pinch {
                #expect(pinch.y + geo.pinchRadius <= size.height - 7.5)
            }
            if mode == .level || mode == .staggered {
                // Whole-reel modes keep positive breathing clearance on both left and right ends
                #expect(geo.supply.x - geo.radius > 0)
                #expect(geo.takeUp.x + geo.radius < size.width)
            }
        }
    }

    @Test("QueueBuilder prefers music over videos, deduplicates recordings across IDs, and caps per-artist repetition")
    func queueBuilderMusicOnlyDedupeAndCaps() {
        let seed = Song(videoId: "s0", title: "Blinding Lights", artist: "The Weeknd", isVideo: false)
        let dupVideoSameRecording = Song(videoId: "v0", title: "Blinding Lights (Official Music Video)", artist: "The Weeknd", isVideo: true)
        let dupReversedArtists = Song(videoId: "a0", title: "Save Your Tears", artist: "Ariana Grande & The Weeknd", isVideo: false)
        let dupReversedArtists2 = Song(videoId: "a1", title: "Save Your Tears (Official Audio)", artist: "The Weeknd, Ariana Grande", isVideo: false)
        let otherVideo = Song(videoId: "v1", title: "Starboy (Official Video)", artist: "The Weeknd", isVideo: true)
        let otherMusic1 = Song(videoId: "m1", title: "After Hours", artist: "Other Artist", isVideo: false)
        let otherMusic2 = Song(videoId: "m2", title: "Faith", artist: "Other Artist", isVideo: false)
        let otherMusic3 = Song(videoId: "m3", title: "Hardest To Love", artist: "Other Artist", isVideo: false)

        let built = QueueBuilder.extend(
            existing: [seed],
            candidates: [
                dupVideoSameRecording,
                dupReversedArtists,
                dupReversedArtists2,
                otherVideo,
                otherMusic1,
                otherMusic2,
                otherMusic3,
            ],
            limit: 10,
            preferVideos: false
        )

        // All videos filtered out when preferVideos == false; same recording deduped; non-seed artist capped at 2
        #expect(built.allSatisfy { !$0.isVideo })
        #expect(built.map(\.videoId) == ["a0", "m1", "m2"])

        var state = QueueEngine.startContext(songs: [seed])
        state = QueueEngine.appendAutoplay(built, in: state)
        #expect(state.items.count == 4)
        #expect(state.items[1].queueTier == .autoplay)
        #expect(state.items[3].queueTier == .autoplay)
    }

    @Test("PlaybackAudioFormat technicalBadgeText and nerdStatsSummary cover standard, lossless, hi-res, and empty formats")
    func playbackAudioFormatBadgeAndNerdStats() {
        let hiRes = PlaybackAudioFormat(
            codecName: "FLAC",
            sourceSampleRateHz: 96_000,
            outputSampleRateHz: 96_000,
            sourceBitDepth: 24,
            outputBitDepth: 24,
            bitrateKbps: 2850,
            channelCount: 2,
            routeKind: .usbDAC,
            outputPortName: "FiiO KA17"
        )
        #expect(hiRes.qualityTier() == .hiResLossless)
        #expect(hiRes.technicalBadgeText == "FLAC · 24-bit · 96 kHz")
        let hiResStats = hiRes.nerdStatsSummary(fidelityScore: 100)
        #expect(hiResStats == "FLAC · 24-bit · 96.0 kHz · 2850 kbps · Stereo → FiiO KA17 (100/100)")

        let standardYT = PlaybackAudioFormat(
            codecName: "AAC",
            sourceSampleRateHz: 44_100,
            bitrateKbps: 128,
            channelCount: 2,
            routeKind: .speaker,
            outputPortName: "iPhone Speaker"
        )
        #expect(standardYT.qualityTier() == .none)
        #expect(standardYT.technicalBadgeText == "AAC · 128 kbps")
        let ytStats = standardYT.nerdStatsSummary()
        #expect(ytStats == "AAC · 44.1 kHz · 128 kbps · Stereo → iPhone Speaker")
        #expect(ytStats?.contains("—") == false)

        let empty = PlaybackAudioFormat.empty
        #expect(empty.qualityTier() == .none)
        #expect(empty.technicalBadgeText == nil)
        #expect(empty.nerdStatsSummary() == nil)
    }

    @Test("Local Music models match Android labels, scan modes, and localization keys")
    func localMusicAndroidParityModels() throws {
        // Scan mode Codable round-trip
        for mode in LocalMusicScanMode.allCases {
            let encoded = try JSONEncoder().encode(mode)
            let decoded = try JSONDecoder().decode(LocalMusicScanMode.self, from: encoded)
            #expect(decoded == mode)
        }
        #expect(LocalMusicScanMode.notConfigured.rawValue == "notConfigured")
        #expect(LocalMusicScanMode.allFolders.rawValue == "allFolders")
        #expect(LocalMusicScanMode.specificFolders.rawValue == "specificFolders")

        // Layout names & keys match Android ("Menu" / "Tabs")
        #expect(LocalMusicLayout.hub.displayName == "Menu")
        #expect(LocalMusicLayout.hub.localizationKey == "local_music_layout_hub")
        #expect(LocalMusicLayout.tabs.displayName == "Tabs")
        #expect(LocalMusicLayout.tabs.localizationKey == "local_music_layout_tabs")

        // Ignore leading articles names & keys match Android ("Off" / "The" / "The, A, An")
        #expect(LocalIgnoreArticlesMode.none.displayName == "Off")
        #expect(LocalIgnoreArticlesMode.none.localizationKey == "local_ignore_articles_off")
        #expect(LocalIgnoreArticlesMode.the.displayName == "The")
        #expect(LocalIgnoreArticlesMode.the.localizationKey == "local_ignore_articles_the")
        #expect(LocalIgnoreArticlesMode.common.displayName == "The, A, An")
        #expect(LocalIgnoreArticlesMode.common.localizationKey == "local_ignore_articles_all")

        // All 12 Local Music categories have unique non-empty localization keys
        let categoryKeys = LocalMusicCategory.allCases.map(\.localizationKey)
        #expect(categoryKeys.count == 12)
        #expect(categoryKeys.allSatisfy { !$0.isEmpty })
        #expect(Set(categoryKeys).count == 12)
        #expect(LocalMusicCategory.hiRes.localizationKey == "local_tab_hi_res")
        #expect(LocalMusicCategory.albumArtists.localizationKey == "local_album_artists")
        #expect(LocalMusicCategory.recentlyAdded.localizationKey == "local_recently_added")
        #expect(LocalMusicCategory.recentlyPlayed.localizationKey == "local_recently_played")
        #expect(LocalMusicCategory.mostPlayed.localizationKey == "local_most_played")
    }
}
