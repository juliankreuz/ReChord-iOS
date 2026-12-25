// ReChordCoreTests — Wave 1 regression tests for safe numeric conversions, lyrics fuzzing,
// structural StreamFormatProbe accuracy, locale-independent TrackMatcher, stats safety,
// EQ curve validation, and NowPlayingSkinMath non-finite resilience.

import Foundation
import Testing
@testable import ReChordCore
import ReChordSkinMath

@Suite("Wave 1 Core Hardening & Crash Regression")
struct Wave1CoreHardeningTests {

    @Test("ReChordSafeMath handles NaN, ±Inf, IEEE-754 Int64.max boundary, and saturating arithmetic")
    func safeMathBoundaries() {
        #expect(ReChordSafeMath.safeInt64(.nan, default: 42) == 42)
        #expect(ReChordSafeMath.safeInt64(.infinity) == 0)
        #expect(ReChordSafeMath.safeInt64(-.infinity, min: -10, max: 10, default: -5) == -5)
        #expect(ReChordSafeMath.safeInt64(Double(Int64.max)) == Int64.max)
        #expect(ReChordSafeMath.safeInt64(Double(Int64.min)) == Int64.min)
        #expect(ReChordSafeMath.safeInt64(1e300) == Int64.max)
        #expect(ReChordSafeMath.safeInt64(-1e300) == Int64.min)
        #expect(ReChordSafeMath.safeRoundedInt(1e30, min: 0, max: 999) == 999)

        #expect(ReChordSafeMath.saturatingAdd(Int64.max, 1) == Int64.max)
        #expect(ReChordSafeMath.saturatingAdd(Int64.min, -1) == Int64.min)
        #expect(ReChordSafeMath.saturatingSubtract(Int64.min, 1) == Int64.min)
        #expect(ReChordSafeMath.saturatingSubtract(Int64.max, -1) == Int64.max)
        #expect(ReChordSafeMath.formatPlaybackTime(.nan) == "0:00")
        #expect(ReChordSafeMath.formatPlaybackTime(1e30) == "99:59:59")
    }

    @Test("LyricsParser handles adversarial TTML/LRC timestamps, huge offsets, and deeply nested JSON")
    func lyricsParserFuzzing() {
        #expect(LyricsParser.parseTTMLTime("NaNs") == nil)
        #expect(LyricsParser.parseTTMLTime("infs") == nil)
        #expect(LyricsParser.parseTTMLTime("1e308s") != nil)
        #expect(LyricsParser.parseTTMLTime("1e308:1e308:1e308") != nil)
        #expect(LyricsParser.parseTTMLTime("-5s") == nil)

        // Huge LRC [offset:...] must clamp and never overflow Int64
        let lrc = "[offset:9223372036854775807]\n[00:10.00]Hello World"
        let lines = LyricsParser.parseLrc(lrc)
        #expect(lines.count == 1)
        #expect(lines[0].timeMs <= 3_610_000)

        // Deeply nested JSON (depth > 16) must terminate safely without stack overflow
        var nested = "\"[00:01.00]Deep\""
        for _ in 0..<40 {
            nested = "{\"data\":\(nested)}"
        }
        let parsed = LyricsParser.parseAuto(nested)
        #expect(parsed.isEmpty)
    }

    @Test("StreamFormatProbe rejects false ALAC on 'Palace' AAC M4A, Ogg comment 'FLAC', huge AIFF exponents, and detects large-ID3 FLAC")
    func streamFormatProbeAccuracyAndSafety() throws {
        // 1. AAC M4A with structural moov/trak/mdia/minf/stbl/stsd(mp4a) AND "Palace" in udta metadata
        func mp4Box(_ fourcc: String, _ body: [UInt8]) -> [UInt8] {
            let size = UInt32(8 + body.count)
            return [
                UInt8((size >> 24) & 0xFF), UInt8((size >> 16) & 0xFF),
                UInt8((size >> 8) & 0xFF), UInt8(size & 0xFF),
            ] + Array(fourcc.utf8) + body
        }
        let ftyp = mp4Box("ftyp", Array("M4A ".utf8) + [0, 0, 0, 0] + Array("M4A mp42isom".utf8))
        let mp4aEntry = mp4Box("mp4a", [UInt8](repeating: 0, count: 28))
        let stsd = mp4Box("stsd", [0, 0, 0, 0, 0, 0, 0, 1] + mp4aEntry)
        let stbl = mp4Box("stbl", stsd)
        let minf = mp4Box("minf", stbl)
        let mdia = mp4Box("mdia", minf)
        let trak = mp4Box("trak", mdia)
        let udta = mp4Box("udta", Array("Title: The Palace of Dreams (alac acoustic)".utf8))
        let moov = mp4Box("moov", trak + udta)
        let aacWithPalace = Data(ftyp + moov)

        let probedAac = StreamFormatProbe.probe(data: aacWithPalace)
        #expect(probedAac?.codecName == "AAC")
        #expect(probedAac?.isLossless == false)

        // 2. Ogg Vorbis with "FLAC" in comment text MUST report VORBIS (lossy), not FLAC
        var oggVorbis = [UInt8](repeating: 0, count: 27)
        oggVorbis.replaceSubrange(0..<4, with: Array("OggS".utf8))
        oggVorbis[26] = 1 // 1 page segment
        oggVorbis.append(30) // segment length
        oggVorbis.append(0x01)
        oggVorbis.append(contentsOf: Array("vorbis".utf8))
        oggVorbis.append(contentsOf: Array("ENCODER=Converted from FLAC".utf8))
        let probedOgg = StreamFormatProbe.probe(data: Data(oggVorbis))
        #expect(probedOgg?.codecName == "VORBIS")
        #expect(probedOgg?.isLossless == false)

        // 3. AIFF with maximum finite IEEE-80 exponent (0x7FFE) must not trap
        var badAiff = Data("FORM".utf8)
        badAiff.append(contentsOf: [0x00, 0x00, 0x00, 0x26])
        badAiff.append(contentsOf: "AIFFCOMM".utf8)
        badAiff.append(contentsOf: [0x00, 0x00, 0x00, 0x12]) // COMM len 18
        badAiff.append(contentsOf: [0x00, 0x02])             // 2 ch
        badAiff.append(contentsOf: [0x00, 0x00, 0x00, 0x10]) // sample frames
        badAiff.append(contentsOf: [0x00, 0x10])             // 16-bit
        badAiff.append(contentsOf: [0x7F, 0xFE, 0xFF, 0xFF, 0xFF, 0xFF, 0x00, 0x00, 0x00, 0x00]) // huge exp
        let probedAiff = StreamFormatProbe.probe(data: badAiff)
        #expect(probedAiff?.codecName == "AIFF")
        #expect(probedAiff?.sampleRateHz == nil)

        // 4. Local FLAC file preceded by an 80 KB ID3v2 tag (>64 KB default probe window)
        let id3TagBodySize = 80_000
        let s0 = UInt8((id3TagBodySize >> 21) & 0x7F)
        let s1 = UInt8((id3TagBodySize >> 14) & 0x7F)
        let s2 = UInt8((id3TagBodySize >> 7) & 0x7F)
        let s3 = UInt8(id3TagBodySize & 0x7F)
        var largeId3Flac = Data([0x49, 0x44, 0x33, 0x03, 0x00, 0x00, s0, s1, s2, s3])
        largeId3Flac.append(Data(repeating: 0, count: id3TagBodySize))
        // Append FLAC header (24-bit / 96 kHz / 2ch)
        largeId3Flac.append(contentsOf: [0x66, 0x4C, 0x61, 0x43, 0x80, 0x00, 0x00, 0x22])
        largeId3Flac.append(contentsOf: [UInt8](repeating: 0, count: 10))
        let sr96: UInt32 = 96_000
        largeId3Flac.append(contentsOf: [
            UInt8((sr96 >> 12) & 0xFF),
            UInt8((sr96 >> 4) & 0xFF),
            UInt8(((sr96 & 0x0F) << 4) | (1 << 1) | ((23 >> 4) & 0x01)),
            UInt8((23 & 0x0F) << 4),
            0, 0, 0, 0,
        ])
        largeId3Flac.append(contentsOf: [UInt8](repeating: 0, count: 16))

        let tempFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("id3_large_flac_\(UUID().uuidString).flac")
        try largeId3Flac.write(to: tempFile)
        defer { try? FileManager.default.removeItem(at: tempFile) }

        let probedFile = StreamFormatProbe.probe(fileURL: tempFile)
        #expect(probedFile?.codecName == "FLAC")
        #expect(probedFile?.isLossless == true)
        #expect(probedFile?.sampleRateHz == 96_000)
        #expect(probedFile?.bitDepth == 24)
    }

    @Test("TrackMatcher folds ASCII 'I' locale-independently and resists Int.max duration overflow")
    func trackMatcherLocaleAndOverflowSafety() {
        let target = TrackMatcher.Target(
            title: "INITIALIZE (LIVE)",
            artist: "IRON MAIDEN",
            durationSeconds: Int.max - 1
        )
        let candidate = TrackMatcher.Candidate(
            id: "c1",
            title: "initialize (live)",
            artist: "iron maiden",
            durationSeconds: Int.max - 1
        )
        let matched = TrackMatcher.best(candidates: [candidate], target: target)
        #expect(matched?.id == "c1")

        let counterpart = TrackMatcher.bestOfficialCounterpart(candidates: [candidate], target: target)
        #expect(counterpart?.id == "c1")
    }

    @Test("ListeningStatsStore sanitizes NaN/Inf plays and merges duplicate monthKeys safely")
    @MainActor
    func listeningStatsHardening() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("stats_wave1_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = ListeningStatsStore(storageURL: tempDir.appendingPathComponent("stats.json"))
        let badSong = Song(videoId: "nan-1", title: "NaN Track", artist: "Artist", durationSeconds: .nan)
        store.recordPlay(song: badSong, listenedSeconds: .infinity)
        store.recordPlay(song: badSong, listenedSeconds: .nan)

        let summary = store.summary
        #expect(summary.totalSeconds.isFinite)
        #expect(summary.totalMinutes >= 0)
        #expect(ReplaySummary.formatMinutes(seconds: .greatestFiniteMagnitude) != "")

        // Duplicate monthKeys in replaceAll must merge cleanly instead of trapping.
        let b1 = ListeningMonthBucket(monthKey: "2026-05", totalPlays: 2, totalSeconds: 300)
        let b2 = ListeningMonthBucket(monthKey: "2026-05", totalPlays: 3, totalSeconds: .nan)
        store.replaceAll(with: [b1, b2])
        #expect(store.buckets.count == 1)
        #expect(store.buckets[0].totalPlays == 5)
        #expect(store.buckets[0].totalSeconds == 300)

        // Verify JSON persistence succeeded even after NaN/Inf inputs.
        let encoded = try JSONEncoder().encode(store.buckets)
        #expect(!encoded.isEmpty)
    }

    @Test("LibrarySortEngine, Song.formattedDuration, EqCurve, and NowPlayingSkinMath resist NaN/Inf and mismatched arrays")
    func sortDurationEqAndSkinMathHardening() {
        // LibrarySortEngine with NaN durations
        let songs = [
            Song(videoId: "a", title: "A", artist: "X", durationSeconds: .nan),
            Song(videoId: "b", title: "B", artist: "X", durationSeconds: 180),
            Song(videoId: "c", title: "C", artist: "X", durationSeconds: .infinity),
            Song(videoId: "d", title: "D", artist: "X", durationSeconds: 90),
        ]
        let sorted = LibrarySortEngine.sortSongs(songs, by: LibrarySortOption(field: .duration, direction: .ascending))
        #expect(sorted.count == 4)

        let hugeSong = Song(videoId: "huge", title: "Huge", artist: "X", durationSeconds: 1e30)
        #expect(!hugeSong.formattedDuration.isEmpty)

        // EqCurve.of with short arrays & non-finite values
        let curve = EqCurve.of(gainsDb: [.nan, 6.0], qs: [-1.0, .infinity])
        #expect(curve.gainsDb.count == EqLayout.slotCount)
        #expect(curve.qs.count == EqLayout.slotCount)
        #expect(curve.preampDb.isFinite)

        // PosterExpressiveMath with mismatched parallel array lengths
        let entry = PosterLineEntry(line: LyricLine(timeMs: 1_000, text: "Hi"), isBackground: false)
        let interludes = PosterExpressiveMath.interludes(entries: [entry, entry], ends: [], enterAts: [], duet: false, rtl: false)
        #expect(interludes.isEmpty)
        let overlaps = PosterExpressiveMath.overlaps(entries: [entry, entry], ends: [])
        #expect(overlaps == [false, false])
        let exits = PosterExpressiveMath.exitTimes(entries: [entry, entry], ends: [], enterAts: [], interludes: [], overlaps: [])
        #expect(exits.count == 2)

        // SpeakerArc & TapeReelScrubSession with NaN/Inf/huge angles
        #expect(SpeakerArc.full.progress(forAngle: .nan) == 0.0)
        #expect(SpeakerArc.full.progress(forAngle: .infinity) == 0.0)
        let hugeAngleProgress = SpeakerArc.full.progress(forAngle: 1e12)
        #expect(hugeAngleProgress >= 0.0 && hugeAngleProgress <= 1.0)

        var scrub = TapeReelScrubSession(
            reel: .supply,
            reelCenter: SkinPoint(x: 100, y: 100),
            touchPoint: SkinPoint(x: 150, y: 100),
            startProgress: 0.5
        )
        let resNaN = scrub.update(touchPoint: SkinPoint(x: .nan, y: .infinity))
        #expect(resNaN.progress.isFinite && resNaN.deltaRadians == 0.0)

        // Speaker physics & beat detector with NaN/Inf
        var spring = SpeakerSpringPhysics()
        spring.kick(strength: .nan)
        spring.step(dt: .infinity, rest: .nan)
        #expect(spring.position.isFinite)

        var detector = SpeakerBeatDetector()
        #expect(detector.feed(heard: .nan, dt: 0.016) == 0.0)
        #expect(detector.feed(heard: 0.5, dt: .infinity) == 0.0)
        #expect(SpeakerBeatDetector.fallbackKick(seconds: .nan) == 0.6)
        #expect(SpeakerBeatDetector.fallbackKick(seconds: 1e30) >= 0.6)
    }
}
