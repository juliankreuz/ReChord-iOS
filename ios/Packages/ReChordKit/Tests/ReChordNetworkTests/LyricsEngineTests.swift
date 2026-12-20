import Foundation
import Testing
@testable import ReChordCore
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
}
