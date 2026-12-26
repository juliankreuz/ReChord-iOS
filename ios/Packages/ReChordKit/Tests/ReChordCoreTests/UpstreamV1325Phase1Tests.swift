import Foundation
import Testing
@testable import ReChordCore
@testable import ReChordSkinMath

@Suite("Upstream v1.32.5 Phase 1 — Core Models, Parsers, Settings & Backup")
struct UpstreamV1325Phase1Tests {

    // MARK: - 1. PEQ Parser & Serialization

    @Test("PeqProfileParser parses Equalizer APO / AutoEQ .txt with BOM, # Name:, commas, kHz, OFF & 20-band cap")
    func peqParserApoTxt() {
        var lines = [
            "\u{FEFF}# Name: Sennheiser HD 600 (Oratory1990)",
            "Preamp: -6,2 dB",
            "Filter 1: ON LSC Fc 105 Hz Gain 5,5 dB Q 0,71",
            "Filter 2: OFF PK Fc 200 Hz Gain -3.0 dB Q 1.4",
            "Filter 3: ON PK Fc 1,5 kHz Gain -2.5 dB Q 2.0",
            "Filter 4: ON NOTCH Fc 500 Hz Gain -10 dB Q 10.0",
            "Filter 5: ON HSC Fc 10 kHz Gain 2.0 dB Q 0.7",
        ]
        // Add 22 more PK filters to verify 20-band hard cap (3 valid above + 17 = 20).
        for idx in 6...27 {
            lines.append("Filter \(idx): ON PK Fc \(100 + idx * 50) Hz Gain 1.0 dB Q 1.5")
        }
        let result = PeqProfileParser.parse(lines.joined(separator: "\n"), fallbackName: "Fallback")
        guard case .success(let profiles) = result else {
            Issue.record("Expected .success, got \(result)")
            return
        }
        #expect(profiles.count == 1)
        let profile = profiles[0]
        #expect(profile.name == "Sennheiser HD 600 (Oratory1990)")
        #expect(abs(profile.preampDb - (-6.2)) < 0.001)
        #expect(profile.bands.count == PeqProfileParser.maxParametricBands)
        #expect(profile.bands[0].kind == .lowShelf)
        #expect(abs(profile.bands[0].frequencyHz - 105) < 0.01)
        #expect(abs(profile.bands[0].gainDb - 5.5) < 0.01)
        #expect(abs(profile.bands[0].q - 0.71) < 0.01)
        #expect(profile.bands[1].kind == .bell)
        #expect(abs(profile.bands[1].frequencyHz - 1_500) < 0.01)
        #expect(abs(profile.bands[1].gainDb - (-2.5)) < 0.01)
        #expect(profile.bands[2].kind == .highShelf)
        #expect(abs(profile.bands[2].frequencyHz - 10_000) < 0.01)
    }

    @Test("PeqProfileParser parses Poweramp single & multi-profile JSON and handles errors")
    func peqParserPowerampJson() {
        let json = """
        [
          {
            "name": "IEM Harman",
            "preamp": -4.5,
            "bands": [
              { "type": 4, "frequency": 80, "gain": 3.5, "q": 0.7 },
              { "type": 3, "frequency": 3000, "gain": -2.0, "q": 2.2, "enabled": true },
              { "type": 3, "frequency": 6000, "gain": -8.0, "q": 4.0, "enabled": false },
              { "type": "high_shelf", "frequency": 12000, "gain": 1.5, "q": 0.8 }
            ]
          },
          {
            "name": "Studio Reference",
            "bands": [
              { "type": 5, "frequency": 8000, "gain": -1.5, "q": 0.71 }
            ]
          }
        ]
        """
        guard case .success(let profiles) = PeqProfileParser.parse(json) else {
            Issue.record("Expected Poweramp JSON parse success")
            return
        }
        #expect(profiles.count == 2)
        #expect(profiles[0].name == "IEM Harman")
        #expect(abs(profiles[0].preampDb - (-4.5)) < 0.001)
        #expect(profiles[0].bands.count == 3)
        #expect(profiles[0].bands[0].kind == .lowShelf)
        #expect(profiles[0].bands[1].kind == .bell)
        #expect(profiles[0].bands[2].kind == .highShelf)
        #expect(profiles[1].name == "Studio Reference")
        #expect(profiles[1].bands.count == 1)
        #expect(profiles[1].bands[0].kind == .highShelf)

        if case .failure = PeqProfileParser.parse("   ") {
            // expected
        } else {
            Issue.record("Expected failure on empty text")
        }
        if case .failure = PeqProfileParser.parse("{ invalid json") {
            // expected
        } else {
            Issue.record("Expected failure on malformed JSON")
        }
    }

    @Test("PeqProfile Android JSON encode and strict decode round-trip")
    func peqAndroidJsonRoundTrip() {
        let profile = PeqProfile(
            id: "peq_hd600",
            name: "HD 600",
            preampDb: -5.4,
            bands: [
                ParametricBand(kind: .lowShelf, frequencyHz: 105, gainDb: 5.5, q: 0.71),
                ParametricBand(kind: .bell, frequencyHz: 3_200, gainDb: -2.0, q: 1.8),
                ParametricBand(kind: .highShelf, frequencyHz: 10_000, gainDb: 1.5, q: 0.7),
            ]
        )
        let encoded = PeqProfile.encodeAndroidJSONString([profile])
        let decoded = PeqProfile.decodeAndroidJSONStringStrict(encoded)
        #expect(decoded == [profile])
        #expect(PeqProfile.decodeAndroidJSONStringStrict("[]") == [])
        #expect(PeqProfile.decodeAndroidJSONStringStrict("{not-an-array}") == nil)
        #expect(PeqProfile.decodeAndroidJSONStringStrict("corrupt") == nil)
    }

    // MARK: - 2. EqCurve Parametric & Custom Preset Matching

    @Test("EqCurve.parametric applies auto-preamp only when profile preamp is ~0 dB and never double-attenuates")
    func eqCurveParametricPreamp() {
        let boostedNoPreamp = PeqProfile(
            id: "p1",
            name: "Bass Boost PEQ",
            preampDb: 0.0,
            bands: [
                ParametricBand(kind: .bell, frequencyHz: 100, gainDb: 6.0, q: 1.0),
                ParametricBand(kind: .bell, frequencyHz: 120, gainDb: 4.0, q: 1.0),
            ]
        )
        let autoCurve = EqCurve.parametric(profile: boostedNoPreamp, autoPreamp: true)
        #expect(autoCurve.activeSlotCount == EqLayout.maxSlots)
        #expect(autoCurve.preampDb < -3.0)
        #expect(!autoCurve.isEffectivelyFlat)

        let noAutoCurve = EqCurve.parametric(profile: boostedNoPreamp, autoPreamp: false)
        #expect(abs(noAutoCurve.preampDb) < 0.001)

        let explicitPreamp = PeqProfile(
            id: "p2",
            name: "AutoEQ Explicit",
            preampDb: -6.4,
            bands: [
                ParametricBand(kind: .bell, frequencyHz: 100, gainDb: 6.0, q: 1.0),
            ]
        )
        let honored = EqCurve.parametric(profile: explicitPreamp, autoPreamp: true)
        #expect(abs(honored.preampDb - (-6.4)) < 0.001)
        #expect(EqCurve.parametric(profile: nil).isEffectivelyFlat)
        #expect(EqCurve.flat.isEffectivelyFlat)
    }

    @Test("CustomEqualizerPreset.matches compares normalized 12-band curve and preamp")
    func customPresetMatching() {
        let preset = CustomEqualizerPreset(
            name: "Late Night",
            bandsDb: [2, 1.5, 1, 0, 0, 0, 0, 0, -1, -1.5, -2, -2.5],
            preampDb: -1.5
        )
        #expect(preset.matches(bandsDb: [2, 1.5, 1, 0, 0, 0, 0, 0, -1, -1.5, -2, -2.5], preampDb: -1.5))
        #expect(!preset.matches(bandsDb: [2, 1.5, 1, 0, 0, 0, 0, 0, -1, -1.5, -2, -2.5], preampDb: 0.0))
        #expect(!preset.matches(bandsDb: EqualizerPreset.flat.bandsDb, preampDb: -1.5))
    }

    // MARK: - 3. PlaybackTuning & ConcertTuning

    @Test("ConcertTuning ratios, cents, PlaybackTuning clamping, defaults & formatting")
    func playbackTuningMath() {
        #expect(abs(ConcertTuning.standard440.pitchRatio - 1.0) < 1e-6)
        #expect(abs(ConcertTuning.a4_432.pitchRatio - (432.0 / 440.0)) < 1e-6)
        let expected528 = Float(528.0 / (440.0 * pow(2.0, 3.0 / 12.0)))
        #expect(abs(ConcertTuning.c5_528.pitchRatio - expected528) < 1e-6)
        #expect(abs(ConcertTuning.a4_432.pitchCents - (-31.7666)) < 0.02)
        #expect(abs(ConcertTuning.c5_528.pitchCents - 15.637) < 0.02)

        #expect(ConcertTuning.fromStored("A4_432") == .a4_432)
        #expect(ConcertTuning.fromStored("C5_528") == .c5_528)
        #expect(ConcertTuning.fromStored("STANDARD_440") == .standard440)

        #expect(PlaybackTuning.clampSpeed(.nan) == 1.0)
        #expect(PlaybackTuning.clampSpeed(0.1) == 0.5)
        #expect(PlaybackTuning.clampSpeed(4.0) == 2.0)
        #expect(PlaybackTuning.clampSemitones(.infinity) == 0.0)
        #expect(PlaybackTuning.clampSemitones(-24) == -12.0)
        #expect(PlaybackTuning.clampSemitones(18) == 12.0)

        #expect(PlaybackTuning.isDefault(speed: 1.0, semitones: 0.0, tuning: .standard440))
        #expect(!PlaybackTuning.isDefault(speed: 1.25, semitones: 0.0, tuning: .standard440))
        #expect(!PlaybackTuning.isDefault(speed: 1.0, semitones: 0.0, tuning: .a4_432))

        #expect(abs(PlaybackTuning.effectivePitch(semitones: 12, tuning: .standard440) - 2.0) < 1e-5)
        #expect(abs(PlaybackTuning.effectivePitchCents(semitones: 2, tuning: .standard440) - 200.0) < 0.1)

        #expect(PlaybackTuning.formatSpeed(1.0) == "1.0×")
        #expect(PlaybackTuning.formatSpeed(1.25) == "1.25×")
        #expect(PlaybackTuning.formatSemitones(0.0) == "0 st")
        #expect(PlaybackTuning.formatSemitones(2.0) == "+2 st")
        #expect(PlaybackTuning.formatSemitones(-1.5) == "-1.5 st")
        #expect(PlaybackTuning.formatSummary(speed: 1.0, semitones: 0, tuning: .standard440) == "1.0×")
        #expect(PlaybackTuning.formatSummary(speed: 1.25, semitones: 0, tuning: .a4_432) == "1.25× · 432 Hz")
        #expect(PlaybackTuning.formatSummary(speed: 1.0, semitones: 2, tuning: .c5_528) == "+2 st · 528 Hz")
    }

    // MARK: - 4. AudioFidelity Speed & Pitch Deduction

    @Test("AudioFidelity deducts 8 points for Speed & Pitch and zeroes it under Pure Path DSP bypass")
    func audioFidelitySpeedPitch() {
        let active = AudioFidelity.assess(AudioFidelity.Inputs(
            routeKind: .wiredHeadphones,
            sourceSampleRateHz: 48_000,
            outputSampleRateHz: 48_000,
            dspBypassed: false,
            speedPitchActive: true
        ))
        #expect(active.score == 92)
        #expect(active.activeEffects.contains("Speed & Pitch"))
        #expect(active.deductions.contains(AudioFidelity.Deduction(label: "Speed & Pitch", points: 8)))

        let bypassed = AudioFidelity.assess(AudioFidelity.Inputs(
            routeKind: .usbDAC,
            sourceSampleRateHz: 96_000,
            outputSampleRateHz: 96_000,
            dspBypassed: true,
            speedPitchActive: true
        ))
        #expect(bypassed.score == 100)
        #expect(bypassed.deductions.isEmpty)
        #expect(bypassed.isBitPerfectCandidate)
    }

    // MARK: - 5. LyricsSerializer

    @Test("LyricsSerializer formats standard LRC, enhanced A2 LRC with <R> and syllables, plain text & sidecar names")
    func lyricsSerializerFormatting() {
        let word1 = LyricWord(
            startMs: 12_340,
            endMs: 12_900,
            text: "hello",
            syllables: [
                LyricSyllable(startMs: 12_340, endMs: 12_600, startChar: 0, endChar: 2),
                LyricSyllable(startMs: 12_600, endMs: 12_900, startChar: 2, endChar: 5),
            ]
        )
        let word2 = LyricWord(startMs: 12_950, endMs: 13_400, text: "world")
        let line1 = LyricLine(timeMs: 12_340, text: "hello world", words: [word1, word2], alignment: .end)
        let line2 = LyricLine(timeMs: 5_000, text: "intro")

        let lrc = LyricsSerializer.toLrc([line1, line2])
        #expect(lrc == "[00:05.00]intro\n[00:12.34]hello world")

        let enhanced = LyricsSerializer.toEnhancedLrc([line1])
        #expect(enhanced == "[00:12.34]<R><00:12.34>he<00:12.60>llo <00:12.95>world <00:13.40>")

        let plain = [LyricLine(timeMs: 0, text: "Unsynced line")]
        #expect(LyricsSerializer.toLrc(plain) == "Unsynced line")
        #expect(LyricsSerializer.toEnhancedLrc(plain).isEmpty)
        #expect(LyricsSerializer.formatSyncedLrc(plain) == nil)
        #expect(LyricsSerializer.formatPlainText([line2, line1]) == "intro\nhello world")

        let localSong = Song(
            videoId: "local_1",
            title: "Track: 1/2",
            artist: "Artist",
            localURL: URL(fileURLWithPath: "/Music/01 - My Song.flac")
        )
        #expect(!LyricsSerializer.isCueVirtualSlice(localSong))
        #expect(LyricsSerializer.sidecarFilename(for: localSong, extension: "lrc") == "01 - My Song.lrc")

        let cueSong = Song(
            videoId: "local_album.flac#cue:2",
            title: "Part: Two/Final",
            artist: "Artist",
            localURL: URL(fileURLWithPath: "/Music/Album.flac"),
            cueStartSeconds: 120,
            cueEndSeconds: 240
        )
        #expect(LyricsSerializer.isCueVirtualSlice(cueSong))
        #expect(LyricsSerializer.sidecarFilename(for: cueSong, extension: ".txt") == "Part_ Two_Final.txt")
    }

    // MARK: - 6. 3-Line Lyrics Resolver & Poster Math

    @Test("LyricsLineResolver.resolveMulti and PosterExpressiveMath.prepareLines stack and deduplicate up to 3 lines")
    func threeLineLyricsAndPosterMath() {
        let orig = [LyricLine(timeMs: 1_000, text: "こんにちは")]
        let rom = [LyricLine(timeMs: 1_000, text: "konnichiwa")]
        let trans = [LyricLine(timeMs: 1_000, text: "hello")]

        let normal = LyricsLineResolver.resolveMulti(original: orig, romanized: rom, translated: trans, swap: false)
        #expect(normal.primary.first?.text == "こんにちは")
        #expect(normal.subTracks.count == 2)
        #expect(normal.subTracks[0].isRomanization && abs(normal.subTracks[0].alpha - 0.74) < 0.001)
        #expect(!normal.subTracks[1].isRomanization && abs(normal.subTracks[1].alpha - 0.56) < 0.001)

        let swapped = LyricsLineResolver.resolveMulti(original: orig, romanized: rom, translated: trans, swap: true)
        #expect(swapped.primary.first?.text == "hello")
        #expect(swapped.subTracks.count == 2)
        #expect(!swapped.subTracks[0].isRomanization && abs(swapped.subTracks[0].alpha - 0.74) < 0.001)
        #expect(swapped.subTracks[1].isRomanization && abs(swapped.subTracks[1].alpha - 0.62) < 0.001)

        // Duplicate sub-lines (case-insensitive) are filtered out in Poster prepareLines
        let dupSub = [LyricsSubTrack(lines: [LyricLine(timeMs: 1_000, text: "  KONNICHIWA ")], alpha: 0.56, isRomanization: false)]
        let prepared = PosterExpressiveMath.prepareLines(lines: orig, subTracks: normal.subTracks + dupSub)
        #expect(prepared.count == 1)
        #expect(prepared[0].subTexts.count == 2)
        #expect(prepared[0].subTexts[0].text == "konnichiwa")
        #expect(prepared[0].subTexts[1].text == "hello")

        #expect(PosterExpressiveMath.posterBlockFits(widestWord: 180, fitWidth: 200, primaryHeight: 80, subsHeight: 40, maxHeight: 120))
        #expect(!PosterExpressiveMath.posterBlockFits(widestWord: 210, fitWidth: 200, primaryHeight: 80, subsHeight: 40, maxHeight: 120))
        #expect(!PosterExpressiveMath.posterBlockFits(widestWord: 180, fitWidth: 200, primaryHeight: 80, subsHeight: 45, maxHeight: 120))
    }

    // MARK: - 7. DetailTrackPlaybackResolver

    @Test("DetailTrackPlaybackResolver preserves full playlist context and exact duplicate occurrence rank")
    func detailTrackPlaybackResolver() {
        let s0 = Song(videoId: "a", title: "Alpha", artist: "X")
        let s1 = Song(videoId: "b", title: "Bravo", artist: "X")
        let s2 = Song(videoId: "a", title: "Alpha", artist: "X") // duplicate without setVideoId
        let s3 = Song(videoId: "c", title: "Charlie", artist: "X")
        let full = [s0, s1, s2, s3]
        let filtered = [s0, s2]

        // Direct overload: tapping 2nd occurrence of "Alpha" resolves to index 2 in fullSongs
        let direct = DetailTrackPlaybackResolver.resolve(
            fullSongs: full,
            displayedSongs: filtered,
            tappedIndex: 1,
            preserveFullContext: true
        )
        #expect(direct.songs.count == 4)
        #expect(direct.startIndex == 2)

        // Indexed overload: resolves via DetailIndexedSong.index
        let indexed = DetailTrackPlaybackResolver.resolve(
            fullSongs: full,
            displayedSongs: filtered,
            matches: [DetailIndexedSong(index: 0, song: s0), DetailIndexedSong(index: 2, song: s2)],
            tappedIndex: 1,
            preserveFullContext: true
        )
        #expect(indexed.songs.count == 4)
        #expect(indexed.startIndex == 2)

        // When preserveFullContext is false, keeps displayedSongs directly
        let narrowed = DetailTrackPlaybackResolver.resolve(
            fullSongs: full,
            displayedSongs: filtered,
            tappedIndex: 1,
            preserveFullContext: false
        )
        #expect(narrowed.songs.count == 2)
        #expect(narrowed.startIndex == 1)
    }

    // MARK: - 8. AppSettings PEQ CRUD, eqMode Sync & Speed/Pitch

    @Test("AppSettings manages PEQ profiles, syncs eqMode with eqUseTonePad & formats route-aware labels")
    @MainActor
    func appSettingsPeqAndTuning() {
        let suiteName = "rechord.test.phase1.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        #expect(settings.eqMode == .dynamic)
        #expect(settings.eqUseTonePad)

        // Sync eqMode <-> eqUseTonePad without clobbering .parametric
        settings.eqUseTonePad = false
        #expect(settings.eqMode == .manual)
        settings.eqUseTonePad = true
        #expect(settings.eqMode == .dynamic)
        settings.eqMode = .parametric
        #expect(!settings.eqUseTonePad)
        #expect(settings.eqMode == .parametric)

        let p1 = PeqProfile(id: "id1", name: "HD 600", preampDb: -4.0, bands: [
            ParametricBand(kind: .bell, frequencyHz: 100, gainDb: 4.0, q: 1.0),
        ])
        let p2 = PeqProfile(id: "id2", name: "Arya", preampDb: -3.0, bands: [
            ParametricBand(kind: .highShelf, frequencyHz: 8_000, gainDb: -2.0, q: 0.7),
        ])
        let imported = settings.importPeqProfiles([p1, p2])
        #expect(imported?.id == "id1")
        #expect(settings.peqProfiles.count == 2)
        #expect(settings.activePeqProfile?.id == "id1")

        // Case-insensitive duplicate rename is rejected; unique rename succeeds
        #expect(!settings.renamePeqProfile(id: "id1", newName: "arya"))
        #expect(settings.renamePeqProfile(id: "id1", newName: "HD 600 Warm"))
        #expect(settings.activePeqProfile?.name == "HD 600 Warm")

        settings.eqEnabled = true
        #expect(settings.activeEqualizerLabel(for: .bluetooth) == "HD 600 Warm")
        let menuStatus = settings.activeEqualizerMenuStatus(for: .bluetooth)
        #expect(menuStatus.value == "PEQ")
        #expect(menuStatus.description == "HD 600 Warm")
        #expect(settings.activeEqualizerLabel(for: .usbDAC) == "Bypassed")

        // Delete active falls back to next available profile
        settings.deletePeqProfile(id: "id1")
        #expect(settings.peqProfiles.count == 1)
        #expect(settings.activePeqProfileId == "id2")

        // Speed & Pitch clamping + route-aware label + reset
        settings.playbackSpeed = 1.25
        settings.playbackPitchSemitones = 2.0
        settings.concertTuning = .a4_432
        #expect(settings.isPlaybackTuningActive)
        #expect(settings.activeSpeedPitchLabel(for: .wiredHeadphones) == "1.25× · +2 st · 432 Hz")
        #expect(settings.activeSpeedPitchLabel(for: .usbDAC) == "Bypassed")

        settings.resetPlaybackTuning()
        #expect(!settings.isPlaybackTuningActive)
        #expect(settings.activeSpeedPitchLabel(for: .wiredHeadphones) == "1.0×")
    }

    // MARK: - 9. ReChordBackupCodec Cross-Platform Round-Trip

    @Test("ReChordBackupCodec round-trips PEQ & Speed/Pitch and accepts Android snake_case + legacy 432Hz")
    @MainActor
    func backupCodecCrossPlatformRoundTrip() throws {
        let s1Suite = "rechord.test.backup.src.\(UUID().uuidString)"
        let s2Suite = "rechord.test.backup.dst.\(UUID().uuidString)"
        let d1 = UserDefaults(suiteName: s1Suite)!
        let d2 = UserDefaults(suiteName: s2Suite)!
        let stats1URL = FileManager.default.temporaryDirectory.appendingPathComponent("stats1-\(UUID().uuidString).json")
        let stats2URL = FileManager.default.temporaryDirectory.appendingPathComponent("stats2-\(UUID().uuidString).json")
        defer {
            d1.removePersistentDomain(forName: s1Suite)
            d2.removePersistentDomain(forName: s2Suite)
            try? FileManager.default.removeItem(at: stats1URL)
            try? FileManager.default.removeItem(at: stats2URL)
        }

        let src = AppSettings(defaults: d1)
        let stats1 = ListeningStatsStore(storageURL: stats1URL)
        let profile = PeqProfile(id: "peq_1", name: "IE 600", preampDb: -5.0, bands: [
            ParametricBand(kind: .lowShelf, frequencyHz: 90, gainDb: 3.0, q: 0.71),
        ])
        src.eqEnabled = true
        src.eqMode = .parametric
        src.importPeqProfiles([profile])
        src.playbackSpeed = 1.5
        src.playbackPitchSemitones = -2.0
        src.concertTuning = .c5_528

        let exported = ReChordBackupCodec.exportSnapshot(settings: src, stats: stats1)
        let data = try ReChordBackupCodec.encode(exported)
        let decoded = try ReChordBackupCodec.decode(data)

        let dst = AppSettings(defaults: d2)
        let stats2 = ListeningStatsStore(storageURL: stats2URL)
        _ = ReChordBackupCodec.apply(decoded, to: dst, stats: stats2)
        #expect(dst.eqEnabled)
        #expect(dst.eqMode == .parametric)
        #expect(dst.peqProfiles == [profile])
        #expect(dst.activePeqProfileId == "peq_1")
        #expect(abs(dst.playbackSpeed - 1.5) < 0.001)
        #expect(abs(dst.playbackPitchSemitones - (-2.0)) < 0.001)
        #expect(dst.concertTuning == .c5_528)

        // Android snake_case backup with legacy playback_tuning_432hz + malformed PEQ JSON does NOT clobber existing PEQ or active ID
        let androidBackup = ReChordBackupFile(settings: [
            "equalizer_mode": .string("DYNAMIC"),
            "equalizer_peq_profiles": .string("{malformed"),
            "equalizer_active_peq_id": .string("nonexistent_id"),
            "playback_speed": .float(0.75),
            "playback_pitch_semitones": .float(3.0),
            "playback_tuning_432hz": .bool(true),
        ])
        _ = ReChordBackupCodec.apply(androidBackup, to: dst, stats: stats2)
        #expect(dst.eqMode == .dynamic)
        #expect(dst.eqUseTonePad)
        #expect(dst.peqProfiles == [profile])
        #expect(dst.activePeqProfileId == "peq_1")
        #expect(abs(dst.playbackSpeed - 0.75) < 0.001)
        #expect(abs(dst.playbackPitchSemitones - 3.0) < 0.001)
        #expect(dst.concertTuning == .a4_432)

        // Legacy v1 backup (eqUseTonePad = false, no eqMode) restores .manual even when device is in .parametric
        dst.eqMode = .parametric
        let legacyManualBackup = ReChordBackupFile(settings: [
            "eqUseTonePad": .bool(false),
        ])
        _ = ReChordBackupCodec.apply(legacyManualBackup, to: dst, stats: stats2)
        #expect(dst.eqMode == .manual)
        #expect(!dst.eqUseTonePad)

        // Corrupt non-empty JSON array for PEQ profiles must NOT wipe existing profiles
        let corruptArrayBackup = ReChordBackupFile(settings: [
            "equalizer_peq_profiles": .string("[{\"broken\":true}, 42]"),
        ])
        _ = ReChordBackupCodec.apply(corruptArrayBackup, to: dst, stats: stats2)
        #expect(dst.peqProfiles == [profile])
        #expect(dst.activePeqProfileId == "peq_1")

        // Explicit valid empty array "[]" clears profiles and reconciles activePeqProfileId to nil
        let clearPeqBackup = ReChordBackupFile(settings: [
            "equalizer_peq_profiles": .string("[]"),
        ])
        _ = ReChordBackupCodec.apply(clearPeqBackup, to: dst, stats: stats2)
        #expect(dst.peqProfiles.isEmpty)
        #expect(dst.activePeqProfileId == nil)
    }

    // MARK: - 10. Edge-Case Regression Tests (Review Findings)

    @Test("Review edge cases: JSON booleans/NSNull, empty secondary tracks, background word sync, dotfiles & relaunch")
    @MainActor
    func reviewRegressionEdgeCases() {
        // 1. Poweramp JSON rejects boolean values for numeric fields & handles NSNull key aliases + ReChord "kind" export
        let trickyJson = """
        {
          "name": "Edge Case",
          "preamp": null,
          "preampDb": -3.0,
          "bands": [
            { "type": true, "frequency": 100, "gain": 2.0, "q": 1.0 },
            { "type": 3, "frequency": true, "gain": 2.0, "q": 1.0 },
            { "kind": "LOW_SHELF", "frequency": null, "freq": 80, "gain": null, "gainDb": 4.0, "q": 0.71 }
          ]
        }
        """
        guard case .success(let parsed) = PeqProfileParser.parse(trickyJson) else {
            Issue.record("Expected tricky JSON to parse valid band while skipping boolean traps")
            return
        }
        #expect(parsed.count == 1)
        #expect(abs(parsed[0].preampDb - (-3.0)) < 0.001)
        #expect(parsed[0].bands.count == 1)
        #expect(parsed[0].bands[0].kind == .lowShelf)
        #expect(abs(parsed[0].bands[0].frequencyHz - 80) < 0.01)
        #expect(abs(parsed[0].bands[0].gainDb - 4.0) < 0.01)

        // 2. Empty secondary arrays must not blank primary lyrics when swap == true
        let orig = [LyricLine(timeMs: 1_000, text: "Keep Me")]
        let resolvedEmpty = LyricsLineResolver.resolveMulti(original: orig, romanized: [], translated: [], swap: true)
        #expect(resolvedEmpty.primary.count == 1)
        #expect(resolvedEmpty.primary[0].text == "Keep Me")
        #expect(resolvedEmpty.subTracks.isEmpty)
        let resolvedSingle = LyricsLineResolver.resolve(original: orig, activeSecondary: [], swap: true)
        #expect(resolvedSingle.primary.count == 1)
        #expect(resolvedSingle.subLines == nil)

        // 3. Background-only word sync, monotonic clamping, 100+ minute clock, emoji syllables & dotfile sanitization
        let bgWord = LyricWord(startMs: 6_005_000, endMs: 6_006_000, text: "echo")
        let bgOnly = LyricLine(
            timeMs: 6_004_000,
            text: "lead",
            sungUntilMs: 6_005_000,
            background: LyricLine(timeMs: 6_005_000, text: "echo", words: [bgWord])
        )
        let enhancedBg = LyricsSerializer.toEnhancedLrc([bgOnly])
        #expect(enhancedBg == "[100:04.00]<100:04.00>lead <100:05.00>echo<100:06.00>")

        let emojiWord = LyricWord(
            startMs: 1_000,
            endMs: 2_000,
            text: "🎵a",
            syllables: [
                LyricSyllable(startMs: 1_000, endMs: 1_500, startChar: 0, endChar: 1),
                LyricSyllable(startMs: 1_500, endMs: 2_000, startChar: 1, endChar: 2),
            ]
        )
        let emojiEnhanced = LyricsSerializer.toEnhancedLrc([LyricLine(timeMs: 1_000, text: "🎵a", words: [emojiWord])])
        #expect(emojiEnhanced == "[00:01.00]<00:01.00>🎵<00:01.50>a <00:02.00>")

        let dotSong = Song(videoId: "x#cue:1", title: "..", artist: "A")
        #expect(LyricsSerializer.sidecarFilename(for: dotSong, extension: "lrc") == "track.lrc")
        let ctrlSong = Song(videoId: "x#cue:2", title: "Hi\0\nThere", artist: "A")
        #expect(LyricsSerializer.sidecarFilename(for: ctrlSong, extension: "") == "Hi__There")
        #expect(LyricsSerializer.formatPlainText(orig, maxChars: -5).isEmpty)

        // 4. PlaybackTuning combined extreme clamping (+12 st + 528 Hz, -12 st + 432 Hz)
        #expect(PlaybackTuning.effectivePitch(semitones: 12, tuning: .c5_528) <= PlaybackTuning.pitchFactorMax)
        #expect(PlaybackTuning.effectivePitch(semitones: -12, tuning: .a4_432) >= PlaybackTuning.pitchFactorMin)
        #expect(PlaybackTuning.effectivePitchCents(semitones: 12, tuning: .c5_528) <= 1_200.0)
        #expect(PlaybackTuning.effectivePitchCents(semitones: -12, tuning: .a4_432) >= -1_200.0)

        // 5. AppSettings importPeqProfiles with empty ID & in-batch duplicate name + UserDefaults relaunch migration
        let suiteName = "rechord.test.phase1.edge.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set(true, forKey: "rechord.eq.useTonePad")
        defaults.set(true, forKey: "rechord.playback.tuning432Hz")
        let migrated = AppSettings(defaults: defaults)
        #expect(migrated.eqMode == .dynamic)
        #expect(migrated.concertTuning == .a4_432)

        let dup1 = PeqProfile(id: "   ", name: "Studio", preampDb: -2.0, bands: [])
        let dup2 = PeqProfile(id: "", name: "studio", preampDb: -5.0, bands: [
            ParametricBand(kind: .bell, frequencyHz: 1_000, gainDb: 3.0, q: 1.0),
        ])
        let imported = migrated.importPeqProfiles([dup1, dup2])
        #expect(imported != nil)
        #expect(!(imported?.id.isEmpty ?? true))
        #expect(abs((imported?.preampDb ?? 0) - (-5.0)) < 0.001)
        #expect(migrated.peqProfiles.count == 1)
        #expect(migrated.activePeqProfileId == imported?.id)

        // Relaunch reads the persisted activePeqProfileId & eqMode cleanly
        migrated.eqMode = .parametric
        let relaunched = AppSettings(defaults: defaults)
        #expect(relaunched.eqMode == .parametric)
        #expect(relaunched.activePeqProfileId == imported?.id)
        #expect(relaunched.peqProfiles.count == 1)

        // 6. EqCurve.isEffectivelyFlat treats NaN as non-flat
        let nanCurve = EqCurve(gainsDb: [.nan], qs: [1.0], preampDb: 0.0, kinds: [.bell], frequenciesHz: [1_000])
        #expect(!nanCurve.isEffectivelyFlat)
    }
}
