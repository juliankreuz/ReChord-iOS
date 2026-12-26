import Foundation
import Testing
@testable import ReChordCore
import ReChordSkinMath
@testable import ReChordNetwork

@Suite("Phase 3 Synced Lyrics Parsers & Engine")
struct LyricsEngineTests {

    @Test("Apple TTML parser merges adjacent syllable spans, extracts x-bg vocals, skips translations, and aligns duets")
    func ttmlSyllablesDuetAndBackground() {
        let ttml = """
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata">
          <body>
            <div>
              <p begin="1.000" end="3.000" ttm:agent="v1">
                <span begin="1.000" end="1.200">e</span><span begin="1.200" end="1.800">nough</span>
                <span begin="1.900" end="2.300">love</span>
                <span ttm:role="x-bg"><span begin="2.400" end="2.900">(ooh)</span></span>
                <span ttm:role="x-translation">ignored translation</span>
              </p>
              <p begin="10.500" end="12.000" ttm:agent="v2">
                <span begin="10.500" end="11.000">answer</span>
                <span begin="11.100" end="11.900">back</span>
              </p>
            </div>
          </body>
        </tt>
        """

        let lines = LyricsParser.parseTTML(ttml)
        // Line 0 (v1), Gap between 3.0s and 10.5s (7.5s >= 6s), Line 2 (v2)
        #expect(lines.count == 3)
        #expect(lines[0].text == "enough love")
        #expect(lines[0].alignment == .start)
        #expect(lines[0].words.count == 2)
        #expect(lines[0].words[0].text == "enough")
        #expect(lines[0].words[0].syllables.count == 2)
        #expect(lines[0].background?.text == "(ooh)")
        #expect(!lines[0].text.contains("ignored"))

        // Check syllable sweep interpolation on "enough" (e: 1000..1200, nough: 1200..1800)
        let midFirstSyl = lines[0].words[0].charsSung(at: 1100)
        #expect(midFirstSyl > 0.4 && midFirstSyl < 0.6)
        let midSecondSyl = lines[0].words[0].charsSung(at: 1500)
        #expect(midSecondSyl > 3.4 && midSecondSyl < 3.6)

        // Instrumental gap inserted automatically
        #expect(lines[1].isGap)

        // Second voice aligned trailing
        #expect(lines[2].text == "answer back")
        #expect(lines[2].alignment == .end)
    }

    @Test("Enhanced LRC parses word-level angle-bracket timestamps and HTML entities")
    func enhancedLrcWordSync() {
        let raw = """
        [00:12.50]<00:12.50>Rock &amp; <00:13.00>Roll <00:13.60>Night
        [00:16.00]<00:16.00>Forever
        """
        let lines = LyricsParser.parseAuto(raw)
        #expect(lines.count == 3) // Leading gap (0..12.5s) + 2 lines
        #expect(lines[0].isGap)
        #expect(lines[1].isWordSynced)
        #expect(lines[1].words.count == 3)
        #expect(lines[1].words[0].text == "Rock &")
        #expect(lines[1].words[1].startMs == 13_000)
    }

    @Test("Standard LRC expands multi-timestamp lines and applies [offset] tag")
    func standardLrcMultiTimestampAndOffset() {
        let raw = """
        [offset:500]
        [00:01.00][00:05.00]Chorus line
        [00:03.00]Verse line
        """
        let lines = LyricsParser.parseLrc(raw)
        #expect(lines.count == 3)
        #expect(lines[0].timeMs == 1_500)
        #expect(lines[0].text == "Chorus line")
        #expect(lines[1].timeMs == 3_500)
        #expect(lines[2].timeMs == 5_500)
        #expect(lines[2].text == "Chorus line")
    }

    @Test("Karaoke QRC/YRC parses millisecond line and word spans")
    func karaokeLrcParsing() {
        let raw = "[1000,2500](1000,500)Hello (1500,900)World"
        #expect(LyricsParser.looksLikeKaraokeLrc(raw))
        let lines = LyricsParser.parseAuto(raw)
        #expect(lines.count == 1)
        #expect(lines[0].words.count == 2)
        #expect(lines[0].words[0].text == "Hello")
        #expect(lines[0].words[1].endMs == 2_400)
    }

    @Test("LyricsPlus v2 JSON decodes structured syllable arrays and merges adjacent syllables")
    func lyricsPlusV2Decoding() throws {
        let json = """
        {
          "lyrics": [
            {
              "time": 2000,
              "duration": 1800,
              "text": "beautiful day",
              "syllabus": [
                {"time": 2000, "duration": 300, "text": "beau"},
                {"time": 2300, "duration": 400, "text": "ti"},
                {"time": 2700, "duration": 400, "text": "ful "},
                {"time": 3200, "duration": 600, "text": "day"}
              ]
            }
          ]
        }
        """
        let lines = try #require(LyricsService.decodeLyricsPlusJSON(json))
        #expect(lines.count == 1)
        #expect(lines[0].words.count == 2)
        #expect(lines[0].words[0].text == "beautiful")
        #expect(lines[0].words[0].syllables.count == 3)
        #expect(lines[0].words[1].text == "day")
    }

    @Test("LyricsResult binary search respects per-song timing offset")
    func activeLineBinarySearchWithOffset() {
        let lines = [
            LyricLine(id: 0, timeMs: 1_000, text: "First"),
            LyricLine(id: 1, timeMs: 4_000, text: "Second"),
            LyricLine(id: 2, timeMs: 8_000, text: "Third"),
        ]
        let result = LyricsResult(songId: "song-1", lines: lines, provider: .lrcLib)
        #expect(result.activeLineIndex(at: 500) == nil)
        #expect(result.activeLineIndex(at: 1_000) == 0)
        #expect(result.activeLineIndex(at: 3_900) == 0)
        #expect(result.activeLineIndex(at: 3_900, offsetMs: 200) == 1)
        #expect(result.activeLineIndex(at: 8_100, offsetMs: -250) == 1)
    }

    @Test("LyricsRomanizer detects non-Latin scripts accurately and skips Latin/accented lyrics")
    func romanizerScriptDetection() {
        #expect(!LyricsRomanizer.hasNonLatinLetters(["Hello world", "Café naïve łódź tiếng Việt"]))
        #expect(LyricsRomanizer.hasNonLatinLetters(["夜に駆ける"]))
        #expect(LyricsRomanizer.hasNonLatinLetters(["사랑해"]))
        #expect(LyricsRomanizer.hasNonLatinLetters(["Привет мир"]))
        #expect(LyricsRomanizer.hasNonLatinLetters(["مرحبا"]))
        #expect(LyricsRomanizer.hasNonLatinLetters(["नमस्ते"]))
        #expect(LyricsRomanizer.hasNonLatinLetters(["สวัสดี"]))
    }

    @Test("LyricsRomanizer splitMarked handles standard, Chinese double-open, and non-ASCII digit markers")
    func romanizerSplitMarked() {
        let std = "Yoru ni kakeru\n\u{E000}0001\u{E001}\nShizumu you ni"
        #expect(LyricsRomanizer.splitMarked(std) == ["Yoru ni kakeru", "Shizumu you ni"])

        let chineseVariant = "Ni hao\n\u{E000}0001\u{E000}\nShi jie"
        #expect(LyricsRomanizer.splitMarked(chineseVariant) == ["Ni hao", "Shi jie"])

        let nonAsciiDigits = "Namaste\n\u{E000}०००१\u{E001}\nDuniya"
        #expect(LyricsRomanizer.splitMarked(nonAsciiDigits) == ["Namaste", "Duniya"])
    }

    @Test("LyricsRomanizer flatten, rebuild, and retimeWords preserve section headers, background vocals, and Poster word sweep")
    func romanizerFlattenRebuildAndRetime() {
        let original = [
            LyricLine(id: 0, timeMs: 500, text: "[サビ]"),
            LyricLine(
                id: 1,
                timeMs: 1_000,
                text: "夜に駆ける",
                words: [
                    LyricWord(startMs: 1_000, endMs: 1_800, text: "夜に"),
                    LyricWord(startMs: 1_900, endMs: 3_000, text: "駆ける"),
                ],
                background: LyricLine(
                    id: 101,
                    timeMs: 2_500,
                    text: "ほら",
                    words: [LyricWord(startMs: 2_500, endMs: 2_900, text: "ほら")],
                    alignment: .end
                )
            ),
        ]

        let slots = LyricsRomanizer.flatten(original)
        #expect(slots.count == 3)
        #expect(slots[0].sectionHeader == true)
        #expect(slots[0].text == "サビ")
        #expect(slots[2].background == true)

        let rebuilt = LyricsRomanizer.rebuild(
            original: original,
            slots: slots,
            transformed: ["Sabi", "Yoru ni kakeru", "Hora"]
        )
        #expect(rebuilt[0].text == "[Sabi]")
        #expect(rebuilt[1].text == "Yoru ni kakeru")
        #expect(rebuilt[1].words.count == 1)
        #expect(rebuilt[1].words[0].startMs == 1_000)
        #expect(rebuilt[1].words[0].endMs == 3_000)
        #expect(rebuilt[1].background?.text == "Hora")
        #expect(rebuilt[1].background?.words.first?.startMs == 2_500)

        // PosterExpressiveMath.timedWords must split the retimed romanized span across individual words
        let posterWords = PosterExpressiveMath.timedWords(for: rebuilt[1], nextStartMs: 4_000)
        #expect(posterWords.map(\.text) == ["Yoru", "ni", "kakeru"])
        #expect(posterWords.first?.startMs == 1_000)
        #expect(posterWords.last?.endMs == 3_000)
    }

    @Test("LyricsRomanizer parses Google dt=rm JSON array and rejects malformed payloads")
    func romanizerResponseParsing() throws {
        let json = """
        [
          [
            [null, null, null, "Yoru ni kakeru\\n\\uE0000001\\uE001\\n"],
            [null, null, null, "Shizumu you ni"]
          ],
          null,
          "ja"
        ]
        """
        let parsed = LyricsRomanizer.parseRomanizationResponse(
            data: Data(json.utf8),
            expectedCount: 2,
            payloadLength: 20
        )
        #expect(parsed?.sourceLanguage == "ja")
        #expect(parsed?.texts == ["Yoru ni kakeru", "Shizumu you ni"])

        // Mismatched slot count must be rejected
        #expect(LyricsRomanizer.parseRomanizationResponse(
            data: Data(json.utf8),
            expectedCount: 3,
            payloadLength: 20
        ) == nil)
    }

    @Test("LyricsStore auto-romanizes non-Latin tracks, honors swap, toggles cleanly, and isolates translation mode")
    @MainActor
    func lyricsStoreAutoRomanizeAndToggleStateMachine() async throws {
        final class MockRomanizer: LyricsRomanizing, @unchecked Sendable {
            func romanize(trackId: String, lines: [LyricLine], targetLanguageTag: String) async -> LyricsRomanizationResult {
                guard LyricsRomanizer.hasNonLatinLetters(lines.map(\.text)) else {
                    return .alreadyRomanized
                }
                let mapped = lines.map { line in
                    LyricLine(
                        id: line.id,
                        timeMs: line.timeMs,
                        text: "Yoru ni kakeru",
                        words: LyricsRomanizer.retimeWords(source: line, transformed: "Yoru ni kakeru"),
                        sungUntilMs: line.sungUntilMs,
                        background: line.background,
                        alignment: line.alignment
                    )
                }
                return .romanized(lines: mapped, sourceLanguage: "ja", fromCache: false)
            }
        }

        let store = LyricsStore(romanizer: MockRomanizer())
        store.autoRomanizeEnabled = true
        let jpLine = LyricLine(id: 0, timeMs: 1_000, text: "夜に駆ける")
        store.seedForTesting(
            songId: "jp-1",
            result: LyricsResult(songId: "jp-1", lines: [jpLine], provider: .lrcLib)
        )

        // Allow async romanization task to settle
        for _ in 0..<20 where !store.showingRomanization {
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(store.showingRomanization)
        #expect(abs(store.subAlpha - 0.74) < 1e-9)

        let normal = store.resolvedLines(swapped: false)
        #expect(normal.primary.first?.text == "夜に駆ける")
        #expect(normal.subLines?.first?.text == "Yoru ni kakeru")

        let swapped = store.resolvedLines(swapped: true)
        #expect(swapped.primary.first?.text == "Yoru ni kakeru")
        #expect(swapped.subLines?.first?.text == "夜に駆ける")
        #expect(store.displayedLines.first?.text == "Yoru ni kakeru")

        // Manual toggle off -> original, then back on -> romanized
        store.toggleRomanization()
        #expect(!store.showingRomanization)
        #expect(store.resolvedLines(swapped: false).subLines == nil)

        store.toggleRomanization()
        #expect(store.showingRomanization)

        // Applying translation keeps romanization active simultaneously (v1.32.5 multi-track parity)
        store.applyTranslatedLines([0: "Racing into the night"])
        #expect(store.showingTranslation)
        #expect(store.showingRomanization)
        let multiNormal = store.resolvedMultiLines(swapped: false)
        #expect(multiNormal.primary.first?.text == "夜に駆ける")
        #expect(multiNormal.subTracks.count == 2)
        #expect(multiNormal.subTracks[0].lines.first?.text == "Yoru ni kakeru")
        #expect(multiNormal.subTracks[1].lines.first?.text == "Racing into the night")

        let multiSwapped = store.resolvedMultiLines(swapped: true)
        #expect(multiSwapped.primary.first?.text == "Racing into the night")
        #expect(multiSwapped.subTracks.count == 2)
        #expect(multiSwapped.subTracks[0].lines.first?.text == "夜に駆ける")
        #expect(multiSwapped.subTracks[1].lines.first?.text == "Yoru ni kakeru")

        // Turning off romanization leaves translation active with subAlpha = 0.56
        store.toggleRomanization()
        #expect(!store.showingRomanization)
        #expect(store.showingTranslation)
        #expect(abs(store.subAlpha - 0.56) < 1e-9)
        #expect(store.resolvedLines(swapped: false).subLines?.first?.text == "Racing into the night")
    }

    @Test("LyricsRomanizer on-device fallback produces Japanese Romaji for Kanji+Kana and Latin for Korean/Chinese/Cyrillic")
    func onDeviceRomanizationFallback() {
        let jpLines = [
            LyricLine(id: 0, timeMs: 1_000, text: "夜に駆ける"),
            LyricLine(id: 1, timeMs: 3_000, text: "永遠"),
        ]
        let jpSlots = LyricsRomanizer.flatten(jpLines)
        let jpOutcome = LyricsRomanizer.romanizeOnDeviceFallback(original: jpLines, slots: jpSlots)
        guard case .romanized(let romLines, let lang, _) = jpOutcome else {
            Issue.record("Expected Japanese on-device romanization to succeed")
            return
        }
        #expect(lang == "ja")
        #expect(romLines[0].text.lowercased().contains("yoru"))
        #expect(romLines[0].text.lowercased().contains("kakeru"))
        // Pure-Kanji line in a Japanese song must stay Japanese Romaji ("eien"), not Mandarin Pinyin
        #expect(romLines[1].text.lowercased().contains("eien"))
        #expect(!LyricsRomanizer.hasNonLatinLetters(romLines.map(\.text)))

        let ko = LyricsRomanizer.transliterateOnDevice("사랑해", isJapaneseSong: false)
        #expect(!LyricsRomanizer.hasNonLatinLetters([ko]))
        let ru = LyricsRomanizer.transliterateOnDevice("Привет мир", isJapaneseSong: false)
        #expect(ru.lowercased().contains("privet"))
    }
}
