// ReChordCore — Synced lyrics models & multi-format parsers (TTML, Enhanced LRC, LRC, QRC/YRC).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation

/// One separately timed syllable slice inside a `LyricWord`.
public struct LyricSyllable: Sendable, Hashable, Codable {
    public let startMs: Int64
    public let endMs: Int64
    public let startChar: Int
    public let endChar: Int

    public init(startMs: Int64, endMs: Int64, startChar: Int, endChar: Int) {
        self.startMs = startMs
        self.endMs = max(startMs, endMs)
        self.startChar = startChar
        self.endChar = endChar
    }

    public static func normalized(_ parts: [LyricSyllable], length: Int) -> [LyricSyllable] {
        let usable = parts
            .filter { $0.endChar > $0.startChar && $0.startChar < length }
            .sorted { $0.startChar < $1.startChar }
        guard usable.count >= 2 else { return [] }
        return usable.enumerated().map { idx, part in
            let nextStart = (idx + 1 < usable.count) ? usable[idx + 1].startChar : length
            return LyricSyllable(
                startMs: part.startMs,
                endMs: max(part.startMs, part.endMs),
                startChar: idx == 0 ? 0 : part.startChar,
                endChar: min(length, max(part.startChar + 1, nextStart))
            )
        }
    }
}

/// One timed word of a lyric line, optionally holding finer syllable timing.
public struct LyricWord: Sendable, Hashable, Codable {
    public let startMs: Int64
    public let endMs: Int64
    public let text: String
    public let syllables: [LyricSyllable]

    public init(startMs: Int64, endMs: Int64, text: String, syllables: [LyricSyllable] = []) {
        self.startMs = startMs
        self.endMs = max(startMs, endMs)
        self.text = text
        self.syllables = syllables
    }

    /// Returns the fractional number of characters sung at `positionMs` (0...text.count).
    public func charsSung(at positionMs: Int64) -> Double {
        let len = Double(text.count)
        guard len > 0 else { return 0 }
        if positionMs <= startMs { return 0 }
        if positionMs >= endMs { return len }
        if syllables.isEmpty {
            let span = Double(max(1, endMs - startMs))
            return Double(positionMs - startMs) / span * len
        }
        for syl in syllables {
            if positionMs < syl.startMs {
                return Double(syl.startChar)
            }
            if positionMs < syl.endMs {
                let span = Double(max(1, syl.endMs - syl.startMs))
                let through = Double(positionMs - syl.startMs) / span
                return Double(syl.startChar) + through * Double(syl.endChar - syl.startChar)
            }
        }
        return len
    }

    /// Fraction [0, 1] of this word sung at `positionMs`.
    public func progress(at positionMs: Int64) -> Double {
        guard !text.isEmpty else { return 0 }
        return min(1, max(0, charsSung(at: positionMs) / Double(text.count)))
    }
}

/// Duet vocal side alignment (Apple TTML `ttm:agent` support).
public enum LyricAlignment: String, Sendable, Hashable, Codable {
    case start
    case end
}

/// A single line of lyrics (plain, line-synced, or word/syllable-synced).
public final class LyricLine: Identifiable, Sendable, Hashable, Codable {
    public let id: Int
    public let timeMs: Int64
    public let text: String
    public let words: [LyricWord]
    public let sungUntilMs: Int64?
    public let background: LyricLine?
    public let alignment: LyricAlignment

    public init(
        id: Int = 0,
        timeMs: Int64,
        text: String,
        words: [LyricWord] = [],
        sungUntilMs: Int64? = nil,
        background: LyricLine? = nil,
        alignment: LyricAlignment = .start
    ) {
        self.id = id
        self.timeMs = timeMs
        self.text = text
        self.words = words
        self.sungUntilMs = sungUntilMs
        self.background = background
        self.alignment = alignment
    }

    public var isGap: Bool { text.isEmpty }
    public var isWordSynced: Bool { !words.isEmpty }

    public var endMs: Int64 {
        if let lastWord = words.last {
            return max(timeMs, lastWord.endMs)
        }
        return sungUntilMs ?? ReChordSafeMath.saturatingAdd(timeMs, 4_000)
    }

    public func withIndex(_ newId: Int, alignment: LyricAlignment? = nil) -> LyricLine {
        LyricLine(
            id: newId,
            timeMs: timeMs,
            text: text,
            words: words,
            sungUntilMs: sungUntilMs,
            background: background,
            alignment: alignment ?? self.alignment
        )
    }

    public static func == (lhs: LyricLine, rhs: LyricLine) -> Bool {
        lhs.id == rhs.id &&
            lhs.timeMs == rhs.timeMs &&
            lhs.text == rhs.text &&
            lhs.words == rhs.words &&
            lhs.sungUntilMs == rhs.sungUntilMs &&
            lhs.background == rhs.background &&
            lhs.alignment == rhs.alignment
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(timeMs)
        hasher.combine(text)
        hasher.combine(alignment)
    }
}

public enum LyricsDisplayMode: String, Sendable, Equatable {
    case original
    case romanized
    case translated
}

public enum LyricsRomanizationState: Sendable, Equatable {
    case idle
    case loading
    case ready([LyricLine])
    case alreadyRomanized
}

public enum LyricsRomanizationResult: Sendable, Equatable {
    case romanized(lines: [LyricLine], sourceLanguage: String, fromCache: Bool)
    case alreadyRomanized
    case unavailable
}

/// Resolves primary and secondary lyric tracks for Full Lyrics, Poster, and Share Cards.
/// Matches Android `resolveLyricsLines(original, activeSecondary, swap)`.
public enum LyricsLineResolver {
    public static func resolve(
        original: [LyricLine],
        activeSecondary: [LyricLine]?,
        swap: Bool
    ) -> (primary: [LyricLine], subLines: [LyricLine]?) {
        guard let activeSecondary else { return (original, nil) }
        return swap ? (activeSecondary, original) : (original, activeSecondary)
    }
}

public enum LyricsProviderKind: String, CaseIterable, Identifiable, Sendable, Codable {
    case auto
    case localLrc
    case betterLyrics
    case lyricsPlus
    case simpMusic
    case lrcLib

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: return "Auto (Best)"
        case .localLrc: return "Local .lrc"
        case .betterLyrics: return "BetterLyrics"
        case .lyricsPlus: return "LyricsPlus"
        case .simpMusic: return "SimpMusic"
        case .lrcLib: return "LRCLIB"
        }
    }
}

public struct LyricsResult: Sendable, Equatable {
    public let songId: String
    public let lines: [LyricLine]
    public let provider: LyricsProviderKind
    public let isSynced: Bool
    public let isWordSynced: Bool

    public init(songId: String, lines: [LyricLine], provider: LyricsProviderKind) {
        self.songId = songId
        self.lines = lines.enumerated().map { idx, line in line.withIndex(idx) }
        self.provider = provider
        self.isWordSynced = lines.contains(where: \.isWordSynced)
        self.isSynced = isWordSynced || lines.contains(where: { $0.timeMs > 0 || $0.sungUntilMs != nil })
    }

    /// O(log N) binary search for the active line index at `positionMs` + user `offsetMs`.
    public func activeLineIndex(at positionMs: Int64, offsetMs: Int64 = 0) -> Int? {
        guard isSynced, !lines.isEmpty else { return nil }
        let adjusted = positionMs + offsetMs
        guard adjusted >= lines[0].timeMs else { return nil }

        var lo = 0
        var hi = lines.count - 1
        var best = 0
        while lo <= hi {
            let mid = (lo + hi) >> 1
            if lines[mid].timeMs <= adjusted {
                best = mid
                lo = mid + 1
            } else {
                hi = mid - 1
            }
        }
        return best
    }
}

// MARK: - Unified Multi-Format Lyrics Parser

public enum LyricsParser {
    private static let instrumentalGapThresholdMs: Int64 = 6_000

    /// Unwraps JSON envelopes if needed and auto-detects TTML, Karaoke QRC/YRC, Enhanced LRC, LRC, or plain text.
    public static func parseAuto(_ raw: String) -> [LyricLine] {
        guard let content = unwrapJSONEnvelope(raw) else { return [] }
        let unescaped = unescapeTtmlIfNeeded(content)
        let trimmed = unescaped.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let lines: [LyricLine]
        if trimmed.localizedCaseInsensitiveContains("<tt") || trimmed.localizedCaseInsensitiveContains("http://www.w3.org/ns/ttml") {
            lines = parseTTML(trimmed)
        } else if looksLikeKaraokeLrc(trimmed) {
            lines = parseKaraokeLrc(trimmed)
        } else if trimmed.hasPrefix("<") {
            lines = []
        } else {
            let enhanced = parseEnhancedLrc(trimmed)
            if !enhanced.isEmpty {
                lines = enhanced
            } else {
                let standard = parseLrc(trimmed)
                lines = standard.isEmpty ? parsePlain(trimmed) : standard
            }
        }
        guard lines.contains(where: { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            return []
        }
        return reindex(lines)
    }

    // MARK: - LRC & Enhanced LRC

    /// Parses standard `[mm:ss.xx]` LRC (including multi-timestamp lines & `[offset:...]`).
    public static func parseLrc(_ raw: String) -> [LyricLine] {
        let decoded = decodeHTMLEntities(raw)
        var globalOffsetMs: Int64 = 0
        var results: [LyricLine] = []

        let tagPattern = #"\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]"#
        guard let tagRegex = try? NSRegularExpression(pattern: tagPattern) else { return [] }

        for rawLine in decoded.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }

            // Check [offset:...]
            if line.lowercased().hasPrefix("[offset:"), line.hasSuffix("]") {
                let inner = line.dropFirst(8).dropLast()
                if let ms = Int64(inner.trimmingCharacters(in: .whitespaces)) {
                    globalOffsetMs = max(-3_600_000, min(3_600_000, ms))
                }
                continue
            }

            let nsLine = line as NSString
            let matches = tagRegex.matches(in: line, range: NSRange(location: 0, length: nsLine.length))
            guard !matches.isEmpty else { continue }

            let lastEnd = matches.last.map { $0.range.location + $0.range.length } ?? 0
            let lyricText = nsLine.substring(from: lastEnd).trimmingCharacters(in: .whitespaces)

            for m in matches {
                guard let ts = parseTimestampMatch(nsLine: nsLine, match: m) else { continue }
                let adjusted = max(0, ReChordSafeMath.saturatingAdd(ts, globalOffsetMs))
                results.append(LyricLine(timeMs: adjusted, text: lyricText))
            }
        }

        results.sort { $0.timeMs < $1.timeMs }
        return reindex(insertInstrumentalGaps(results))
    }

    /// Parses Enhanced LRC (`[mm:ss.xx] <mm:ss.xx>word <mm:ss.xx>word`).
    public static func parseEnhancedLrc(_ raw: String) -> [LyricLine] {
        let decoded = decodeHTMLEntities(raw)
        let lineTagPattern = #"^\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\](.*)$"#
        let wordTagPattern = #"<(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?>([^<]*)"#
        guard let lineRegex = try? NSRegularExpression(pattern: lineTagPattern),
              let wordRegex = try? NSRegularExpression(pattern: wordTagPattern) else {
            return []
        }

        var parsed: [LyricLine] = []
        var foundAnyWordSync = false

        for rawLine in decoded.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let nsLine = trimmed as NSString
            guard let lineMatch = lineRegex.firstMatch(in: trimmed, range: NSRange(location: 0, length: nsLine.length)),
                  let lineStart = parseTimestampMatch(nsLine: nsLine, match: lineMatch) else {
                continue
            }
            let body = nsLine.substring(with: lineMatch.range(at: 4))
            let nsBody = body as NSString
            let wordMatches = wordRegex.matches(in: body, range: NSRange(location: 0, length: nsBody.length))

            if wordMatches.isEmpty {
                let text = body.trimmingCharacters(in: .whitespaces)
                parsed.append(LyricLine(timeMs: lineStart, text: text))
                continue
            }

            foundAnyWordSync = true
            var rawWords: [(startMs: Int64, text: String)] = []
            for wm in wordMatches {
                guard let wStart = parseTimestampMatch(nsLine: nsBody, match: wm) else { continue }
                let wText = nsBody.substring(with: wm.range(at: 4))
                rawWords.append((wStart, wText))
            }

            var words: [LyricWord] = []
            for idx in rawWords.indices {
                let start = rawWords[idx].startMs
                let end = (idx + 1 < rawWords.count)
                    ? max(start + 80, rawWords[idx + 1].startMs)
                    : start + 500
                let clean = rawWords[idx].text.trimmingCharacters(in: .whitespaces)
                guard !clean.isEmpty else { continue }
                words.append(LyricWord(startMs: start, endMs: end, text: clean))
            }

            if !words.isEmpty {
                let fullText = words.map(\.text).joined(separator: " ")
                let begin = min(lineStart, words[0].startMs)
                parsed.append(LyricLine(timeMs: begin, text: fullText, words: words))
            }
        }

        guard foundAnyWordSync else { return [] }
        parsed.sort { $0.timeMs < $1.timeMs }
        return reindex(insertInstrumentalGaps(parsed))
    }

    // MARK: - Karaoke LRC (QQ QRC / NetEase YRC)

    public static func looksLikeKaraokeLrc(_ raw: String) -> Bool {
        let pattern = #"^\[\d{1,8},\d{1,8}\].*\(\d{1,8},\d{1,8}(?:,-?\d{1,8})?\)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return false }
        for line in raw.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if regex.firstMatch(in: trimmed, range: NSRange(location: 0, length: (trimmed as NSString).length)) != nil {
                return true
            }
        }
        return false
    }

    public static func parseKaraokeLrc(_ raw: String) -> [LyricLine] {
        let linePattern = #"^\[(\d{1,8}),(\d{1,8})\](.*)$"#
        let wordPattern = #"\((\d{1,8}),(\d{1,8})(?:,-?\d{1,8})?\)([^()]*)"#
        guard let lineRegex = try? NSRegularExpression(pattern: linePattern),
              let wordRegex = try? NSRegularExpression(pattern: wordPattern) else {
            return []
        }

        var lines: [LyricLine] = []
        for rawLine in raw.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            let nsLine = trimmed as NSString
            guard let lm = lineRegex.firstMatch(in: trimmed, range: NSRange(location: 0, length: nsLine.length)),
                  let lineStart = Int64(nsLine.substring(with: lm.range(at: 1))),
                  let lineDur = Int64(nsLine.substring(with: lm.range(at: 2))) else {
                continue
            }
            let body = nsLine.substring(with: lm.range(at: 3))
            let nsBody = body as NSString
            let wms = wordRegex.matches(in: body, range: NSRange(location: 0, length: nsBody.length))
            var words: [LyricWord] = []
            for wm in wms {
                guard let wStart = Int64(nsBody.substring(with: wm.range(at: 1))),
                      let wDur = Int64(nsBody.substring(with: wm.range(at: 2))) else {
                    continue
                }
                let txt = nsBody.substring(with: wm.range(at: 3)).trimmingCharacters(in: .whitespaces)
                guard !txt.isEmpty else { continue }
                words.append(LyricWord(startMs: wStart, endMs: wStart + max(1, wDur), text: txt))
            }
            guard !words.isEmpty else { continue }
            lines.append(
                LyricLine(
                    timeMs: min(lineStart, words[0].startMs),
                    text: words.map(\.text).joined(separator: " "),
                    words: words,
                    sungUntilMs: lineStart + max(1, lineDur)
                )
            )
        }
        lines.sort { $0.timeMs < $1.timeMs }
        return reindex(insertInstrumentalGaps(lines))
    }

    // MARK: - Apple Music TTML Parser (Foundation XMLParser, zero external dependencies)

    public static func parseTTML(_ ttml: String) -> [LyricLine] {
        guard let data = ttml.data(using: .utf8) else { return [] }
        let delegate = TTMLXMLParserDelegate()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = false
        parser.shouldReportNamespacePrefixes = false
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        guard parser.parse() else { return [] }

        let sorted = delegate.paragraphs.sorted { $0.line.timeMs < $1.line.timeMs }
        // Resolve duet agent alignment: first distinct agent -> .start, second -> .end
        var agentSides: [String: LyricAlignment] = [:]
        var nextIsEnd = false
        var aligned: [LyricLine] = []
        for entry in sorted {
            let side: LyricAlignment
            if let agent = entry.agent, !agent.isEmpty {
                if let existing = agentSides[agent] {
                    side = existing
                } else {
                    let assigned: LyricAlignment = nextIsEnd ? .end : .start
                    agentSides[agent] = assigned
                    nextIsEnd = true
                    side = assigned
                }
            } else {
                side = .start
            }
            aligned.append(entry.line.withIndex(aligned.count, alignment: side))
        }
        // Only apply duet split when there are actually >= 2 distinct voices
        if agentSides.count < 2 {
            aligned = aligned.map { $0.withIndex($0.id, alignment: .start) }
        }
        return reindex(insertInstrumentalGaps(aligned))
    }

    // MARK: - Plain Text

    public static func parsePlain(_ raw: String) -> [LyricLine] {
        let lower = raw.lowercased()
        if lower.contains("lyrics not found") || lower.contains("lyrics unavailable") {
            return []
        }
        let tagRegex = try? NSRegularExpression(pattern: #"^\[[A-Za-z]+:.*\]$"#)
        var lines: [LyricLine] = []
        for rawLine in decodeHTMLEntities(raw).components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            if let tagRegex,
               tagRegex.firstMatch(in: trimmed, range: NSRange(location: 0, length: (trimmed as NSString).length)) != nil {
                continue
            }
            lines.append(LyricLine(id: lines.count, timeMs: 0, text: trimmed))
        }
        return lines
    }

    // MARK: - Helpers

    public static func decodeHTMLEntities(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
    }

    private static func unescapeTtmlIfNeeded(_ value: String) -> String {
        value.localizedCaseInsensitiveContains("&lt;tt") ? decodeHTMLEntities(value) : value
    }

    private static func unwrapJSONEnvelope(_ raw: String) -> String? {
        var value = raw.replacingOccurrences(of: "\u{FEFF}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("```") {
            var rows = value.components(separatedBy: .newlines)
            if !rows.isEmpty { rows.removeFirst() }
            if rows.last?.trimmingCharacters(in: .whitespaces) == "```" { rows.removeLast() }
            value = rows.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !value.isEmpty else { return nil }
        guard let data = value.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) else {
            return value
        }
        return extractFromJSON(json, depth: 0)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let contentKeys = [
        "ttml", "ttmlContent", "lyrics", "lrc", "content", "text",
        "syncedLyrics", "plainLyrics", "line", "lines", "lyric",
        "data", "result", "response",
    ]

    private static let maxJSONExtractionDepth = 16

    private static func extractFromJSON(_ obj: Any, depth: Int) -> String? {
        guard depth < maxJSONExtractionDepth else { return nil }
        if let str = obj as? String {
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            if let data = trimmed.data(using: .utf8),
               let nested = try? JSONSerialization.jsonObject(with: data),
               !(nested is String) {
                return extractFromJSON(nested, depth: depth + 1)
            }
            return trimmed.isEmpty ? nil : trimmed
        }
        if let arr = obj as? [Any] {
            let parts = arr.compactMap { extractFromJSON($0, depth: depth + 1) }
            return parts.isEmpty ? nil : parts.joined(separator: "\n")
        }
        if let dict = obj as? [String: Any] {
            if (dict["isError"] as? Bool) == true || (dict["ok"] as? Bool) == false {
                return nil
            }
            if let err = dict["error"], !(err is NSNull) {
                if let errBool = err as? Bool, errBool { return nil }
                if let errStr = err as? String, !errStr.isEmpty, errStr.lowercased() != "false" { return nil }
                if err is [String: Any] { return nil }
            }
            for key in contentKeys {
                if let val = dict[key], let extracted = extractFromJSON(val, depth: depth + 1), !extracted.isEmpty {
                    return extracted
                }
            }
            if let meta = dict["metadata"] as? [String: Any], let extracted = extractFromJSON(meta, depth: depth + 1) {
                return extracted
            }
        }
        return nil
    }

    private static func parseTimestampMatch(nsLine: NSString, match: NSTextCheckingResult) -> Int64? {
        guard match.numberOfRanges >= 4 else { return nil }
        guard let minutes = Int64(nsLine.substring(with: match.range(at: 1))),
              let seconds = Int64(nsLine.substring(with: match.range(at: 2))) else {
            return nil
        }
        var millis: Int64 = 0
        let fracRange = match.range(at: 3)
        if fracRange.location != NSNotFound && fracRange.length > 0 {
            let frac = nsLine.substring(with: fracRange)
            if let val = Int64(frac) {
                switch frac.count {
                case 1: millis = val * 100
                case 2: millis = val * 10
                default: millis = val
                }
            }
        }
        return minutes * 60_000 + seconds * 1_000 + millis
    }

    static func parseTTMLTime(_ raw: String?) -> Int64? {
        guard let raw else { return nil }
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        let maxTimeMs: Int64 = 86_400_000 * 7
        if s.hasSuffix("ms"), let val = Double(s.dropLast(2)), val.isFinite, val >= 0 {
            return ReChordSafeMath.safeRoundedInt64(val, min: 0, max: maxTimeMs)
        }
        if s.hasSuffix("s"), let val = Double(s.dropLast()), val.isFinite, val >= 0 {
            let ms = val * 1_000
            guard ms.isFinite else { return maxTimeMs }
            return ReChordSafeMath.safeRoundedInt64(ms, min: 0, max: maxTimeMs)
        }
        let parts = s.split(separator: ":")
        if parts.count == 1, let secs = Double(parts[0]), secs.isFinite, secs >= 0 {
            let ms = secs * 1_000
            guard ms.isFinite else { return maxTimeMs }
            return ReChordSafeMath.safeRoundedInt64(ms, min: 0, max: maxTimeMs)
        }
        if parts.count == 2,
           let mins = Double(parts[0]), mins.isFinite, mins >= 0,
           let secs = Double(parts[1]), secs.isFinite, secs >= 0 {
            let ms = (mins * 60 + secs) * 1_000
            guard ms.isFinite else { return maxTimeMs }
            return ReChordSafeMath.safeRoundedInt64(ms, min: 0, max: maxTimeMs)
        }
        if parts.count == 3,
           let hrs = Double(parts[0]), hrs.isFinite, hrs >= 0,
           let mins = Double(parts[1]), mins.isFinite, mins >= 0,
           let secs = Double(parts[2]), secs.isFinite, secs >= 0 {
            let ms = (hrs * 3600 + mins * 60 + secs) * 1_000
            guard ms.isFinite else { return maxTimeMs }
            return ReChordSafeMath.safeRoundedInt64(ms, min: 0, max: maxTimeMs)
        }
        return nil
    }

    /// Inserts instrumental break markers where there is a >= 6s silent pause between lines.
    static func insertInstrumentalGaps(_ lines: [LyricLine]) -> [LyricLine] {
        guard lines.count >= 2 else { return lines }
        var output: [LyricLine] = []
        output.reserveCapacity(lines.count + 4)

        if let first = lines.first, !first.isGap, first.timeMs >= instrumentalGapThresholdMs {
            output.append(LyricLine(timeMs: 0, text: "", sungUntilMs: first.timeMs))
        }

        for i in lines.indices {
            let current = lines[i]
            output.append(current)
            if i + 1 < lines.count, !current.isGap {
                let next = lines[i + 1]
                if !next.isGap {
                    let gapStart = current.endMs
                    if ReChordSafeMath.saturatingSubtract(next.timeMs, gapStart) >= instrumentalGapThresholdMs {
                        output.append(LyricLine(timeMs: gapStart, text: "", sungUntilMs: next.timeMs))
                    }
                }
            }
        }
        return output
    }

    private static func reindex(_ lines: [LyricLine]) -> [LyricLine] {
        lines.enumerated().map { idx, line in line.withIndex(idx) }
    }
}

// MARK: - TTML XMLParser Delegate

private final class TTMLXMLParserDelegate: NSObject, XMLParserDelegate {
    struct ParsedParagraph {
        let line: LyricLine
        let agent: String?
    }

    private enum Piece {
        case span(startMs: Int64, endMs: Int64, text: String)
        case space
    }

    private struct ActiveSpan {
        let startMs: Int64?
        let endMs: Int64?
        let isSkipped: Bool
        let isBackground: Bool
        var hasTimedChild: Bool = false
        var text: String = ""
    }

    var paragraphs: [ParsedParagraph] = []

    private var inParagraph = false
    private var paragraphBegin: Int64?
    private var paragraphEnd: Int64?
    private var paragraphAgent: String?
    private var paragraphIsBackground = false
    private var paragraphPlainText = ""
    private var bgPlainText = ""
    private var leadPieces: [Piece] = []
    private var bgPieces: [Piece] = []
    private var hasTimedLeadSpan = false
    private var hasTimedBgSpan = false
    private var spanStack: [ActiveSpan] = []

    private static let skippedRoles: Set<String> = ["x-translation", "x-roman"]

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String]
    ) {
        let local = elementName.split(separator: ":").last.map(String.init)?.lowercased() ?? elementName.lowercased()

        if local == "p" {
            inParagraph = true
            paragraphBegin = LyricsParser.parseTTMLTime(attributeDict["begin"])
            paragraphEnd = LyricsParser.parseTTMLTime(attributeDict["end"])
            paragraphAgent = qualifiedAttr(attributeDict, name: "ttm:agent")
            paragraphIsBackground = qualifiedAttr(attributeDict, name: "ttm:role")?.lowercased() == "x-bg"
            paragraphPlainText = ""
            bgPlainText = ""
            leadPieces = []
            bgPieces = []
            hasTimedLeadSpan = false
            hasTimedBgSpan = false
            spanStack = []
            return
        }

        guard inParagraph, local == "span" else { return }

        let role = qualifiedAttr(attributeDict, name: "ttm:role")?.lowercased() ?? ""
        let parentSkipped = spanStack.last?.isSkipped ?? false
        let parentBg = spanStack.last?.isBackground ?? paragraphIsBackground
        let isSkipped = parentSkipped || Self.skippedRoles.contains(role)
        let isBg = parentBg || role == "x-bg"

        let start = LyricsParser.parseTTMLTime(attributeDict["begin"])
        let end = LyricsParser.parseTTMLTime(attributeDict["end"])
        if start != nil, !spanStack.isEmpty {
            spanStack[spanStack.count - 1].hasTimedChild = true
        }
        spanStack.append(ActiveSpan(startMs: start, endMs: end, isSkipped: isSkipped, isBackground: isBg))
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard inParagraph else { return }
        if let last = spanStack.last {
            if last.isSkipped { return }
            spanStack[spanStack.count - 1].text += string
            if string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && string.contains(where: \.isWhitespace) {
                if last.hasTimedChild {
                    if last.isBackground { bgPieces.append(.space) } else { leadPieces.append(.space) }
                }
            }
        } else {
            if paragraphIsBackground {
                bgPlainText += string
                if string.contains(where: \.isWhitespace) {
                    bgPieces.append(.space)
                }
            } else {
                paragraphPlainText += string
                if string.contains(where: \.isWhitespace) {
                    leadPieces.append(.space)
                }
            }
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let local = elementName.split(separator: ":").last.map(String.init)?.lowercased() ?? elementName.lowercased()

        if local == "span", inParagraph, let finished = spanStack.popLast() {
            if !finished.isSkipped && !finished.hasTimedChild {
                let rawText = finished.text
                let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
                if let start = finished.startMs {
                    if !trimmed.isEmpty {
                        let end = finished.endMs ?? (start + 350)
                        let hadLeadingSpace = rawText.first?.isWhitespace == true
                        let hadTrailingSpace = rawText.last?.isWhitespace == true
                        if finished.isBackground {
                            hasTimedBgSpan = true
                            if hadLeadingSpace { bgPieces.append(.space) }
                            bgPieces.append(.span(startMs: start, endMs: max(start, end), text: trimmed))
                            if hadTrailingSpace { bgPieces.append(.space) }
                        } else {
                            hasTimedLeadSpan = true
                            if hadLeadingSpace { leadPieces.append(.space) }
                            leadPieces.append(.span(startMs: start, endMs: max(start, end), text: trimmed))
                            if hadTrailingSpace { leadPieces.append(.space) }
                        }
                    }
                } else if !rawText.isEmpty {
                    // Preserve untimed <span> text in both plain and mixed timed paragraphs.
                    let hadLeadingSpace = rawText.first?.isWhitespace == true
                    let hadTrailingSpace = rawText.last?.isWhitespace == true
                    if finished.isBackground {
                        bgPlainText += rawText
                        if !trimmed.isEmpty {
                            let anchor = lastEndMs(in: bgPieces) ?? paragraphBegin ?? 0
                            if hadLeadingSpace { bgPieces.append(.space) }
                            bgPieces.append(.span(startMs: anchor, endMs: anchor, text: trimmed))
                            if hadTrailingSpace { bgPieces.append(.space) }
                        }
                    } else if !spanStack.isEmpty {
                        spanStack[spanStack.count - 1].text += rawText
                    } else {
                        paragraphPlainText += rawText
                        if !trimmed.isEmpty {
                            let anchor = lastEndMs(in: leadPieces) ?? paragraphBegin ?? 0
                            if hadLeadingSpace { leadPieces.append(.space) }
                            leadPieces.append(.span(startMs: anchor, endMs: anchor, text: trimmed))
                            if hadTrailingSpace { leadPieces.append(.space) }
                        }
                    }
                }
            }
            return
        }

        if local == "p", inParagraph {
            inParagraph = false
            let leadWords = hasTimedLeadSpan ? mergePieces(leadPieces) : []
            let bgWords = hasTimedBgSpan ? mergePieces(bgPieces) : []
            let bgTrimmed = bgPlainText.trimmingCharacters(in: .whitespacesAndNewlines)
            let bgLine: LyricLine? = {
                if !bgWords.isEmpty {
                    return LyricLine(
                        timeMs: bgWords[0].startMs,
                        text: bgWords.map(\.text).joined(separator: " "),
                        words: bgWords
                    )
                }
                if !bgTrimmed.isEmpty, let begin = paragraphBegin {
                    let end = paragraphEnd.flatMap { $0 > begin ? $0 : nil }
                    return LyricLine(timeMs: begin, text: bgTrimmed, sungUntilMs: end)
                }
                return nil
            }()

            if leadWords.isEmpty {
                let trimmed = paragraphPlainText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty, let begin = paragraphBegin {
                    let end = paragraphEnd.flatMap { $0 > begin ? $0 : nil }
                    let line = LyricLine(timeMs: begin, text: trimmed, sungUntilMs: end, background: bgLine)
                    paragraphs.append(ParsedParagraph(line: line, agent: paragraphAgent))
                } else if let bgLine {
                    let begin = paragraphBegin ?? bgLine.timeMs
                    let end = paragraphEnd.flatMap { $0 > begin ? $0 : nil } ?? bgLine.sungUntilMs
                    let line = LyricLine(
                        timeMs: begin,
                        text: bgLine.text,
                        words: bgLine.words,
                        sungUntilMs: end
                    )
                    paragraphs.append(ParsedParagraph(line: line, agent: paragraphAgent))
                }
            } else {
                let begin = min(paragraphBegin ?? leadWords[0].startMs, leadWords[0].startMs)
                let line = LyricLine(
                    timeMs: begin,
                    text: leadWords.map(\.text).joined(separator: " "),
                    words: leadWords,
                    sungUntilMs: paragraphEnd,
                    background: bgLine
                )
                paragraphs.append(ParsedParagraph(line: line, agent: paragraphAgent))
            }
        }
    }

    private func lastEndMs(in pieces: [Piece]) -> Int64? {
        for piece in pieces.reversed() {
            if case .span(_, let endMs, _) = piece {
                return endMs
            }
        }
        return nil
    }

    private func qualifiedAttr(_ attrs: [String: String], name: String) -> String? {
        if let exact = attrs[name], !exact.isEmpty { return exact }
        let local = name.split(separator: ":").last.map(String.init) ?? name
        if let localVal = attrs[local], !localVal.isEmpty { return localVal }
        for (k, v) in attrs where !v.isEmpty && (k.hasSuffix(":\(local)") || k == local) {
            return v
        }
        return nil
    }

    /// Adjacent spans with no whitespace between them become syllables of a single `LyricWord`.
    private func mergePieces(_ pieces: [Piece]) -> [LyricWord] {
        var words: [LyricWord] = []
        var run: [(startMs: Int64, endMs: Int64, text: String)] = []

        func flush() {
            guard !run.isEmpty else { return }
            var combined = ""
            var syllables: [LyricSyllable] = []
            for part in run {
                let startChar = combined.count
                combined += part.text
                let endChar = combined.count
                syllables.append(
                    LyricSyllable(startMs: part.startMs, endMs: part.endMs, startChar: startChar, endChar: endChar)
                )
            }
            let norm = LyricSyllable.normalized(syllables, length: combined.count)
            let startMs = run.first?.startMs ?? 0
            let endMs = run.last?.endMs ?? startMs
            words.append(LyricWord(startMs: startMs, endMs: max(startMs, endMs), text: combined, syllables: norm))
            run.removeAll(keepingCapacity: true)
        }

        for piece in pieces {
            switch piece {
            case .space:
                flush()
            case .span(let s, let e, let t):
                run.append((s, e, t))
            }
        }
        flush()
        return words
    }
}

// MARK: - Lyrics Query Cleaning & Karaoke Fallback (Upstream v1.31.0 LyricsQuery.kt Parity)

/// Pure query-cleaning and karaoke fallback helpers for lyrics providers.
public enum LyricsQueryHelper: Sendable {
    /// Strips upload packaging & featuring credits while keeping recording version markers
    /// (Remix, Acoustic, Live, Remastered, Sped Up) intact so lyrics never match the wrong cut.
    public static func forLyricsSearch(_ rawTitle: String) -> String {
        var name = rawTitle
        for pattern in creditPatterns {
            name = replacing(pattern, in: name, with: " ")
        }
        let collapsed = replacing(#"\s+"#, in: name, with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: ",-–—"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return collapsed.isEmpty ? rawTitle.trimmingCharacters(in: .whitespacesAndNewlines) : collapsed
    }

    /// Trims `" - Topic"` off auto-generated YouTube artist channel names.
    public static func artistForLyricsSearch(_ rawArtist: String) -> String {
        let trimmed = rawArtist.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasSuffix(" - Topic") {
            let stripped = String(trimmed.dropLast(" - Topic".count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !stripped.isEmpty { return stripped }
        }
        return trimmed
    }

    /// True when a YouTube upload title explicitly identifies a karaoke / backing track
    /// (e.g. `"Song (Karaoke Version)"`, `"Artist - Song - Karaoke"`, `"[Minus One]"`).
    public static func isKaraokeTitle(_ title: String) -> Bool {
        firstMatch(karaokeIndicatorPattern, in: title) != nil
    }

    /// Secondary fallback `(title, artist)` pairs for karaoke uploads whose channel name is a
    /// karaoke producer (Sing King, KaraFun, CoversPH, etc.). Returns `[]` for non-karaoke titles.
    public static func karaokeFallbackQueries(title: String, artist: String) -> [(title: String, artist: String)] {
        guard isKaraokeTitle(title) else { return [] }

        let styleArtist = firstCaptureGroup(styleOfArtistPattern, in: title)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfEmpty

        var stripped = title
        for pattern in karaokeStripPatterns {
            stripped = replacing(pattern, in: stripped, with: " ")
        }
        stripped = forLyricsSearch(stripped)
        stripped = replacing(#"[\s,|/\-–—]+$"#, in: stripped, with: "")
        stripped = replacing(#"\s+"#, in: stripped, with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stripped.isEmpty else { return [] }

        let cleanArtist = artistForLyricsSearch(artist)
        let uploaderIsKaraoke = cleanArtist.isEmpty || firstMatch(karaokeUploaderPattern, in: cleanArtist) != nil

        var results: [(title: String, artist: String)] = []
        var seen = Set<String>()
        func appendUnique(_ t: String, _ a: String) {
            let key = "\(t)\u{001F}\(a)"
            if seen.insert(key).inserted {
                results.append((title: t, artist: a))
            }
        }

        if let styleArtist {
            appendUnique(stripped, styleArtist)
        }

        let parts = splitOnce(stripped, matching: #"\s+[-–—|]\s+"#)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if parts.count == 2 && uploaderIsKaraoke {
            // Covers both "Artist - Song (Karaoke)" and "Song - Artist (Karaoke)".
            appendUnique(parts[1], parts[0])
            appendUnique(parts[0], parts[1])
        }

        if !uploaderIsKaraoke && !cleanArtist.isEmpty {
            appendUnique(stripped, cleanArtist)
        } else if results.isEmpty {
            appendUnique(stripped, "")
        }

        return results
    }

    private static let karaokeIndicatorPattern =
        #"(?i)\b(karaoke|minus\s*one|off\s*vocal|no\s*vocals?|sing\s*along|backing\s*track)\b"#

    private static let styleOfArtistPattern =
        #"(?i)[(\[]\s*(?:in\s+the\s+style\s+of|originally\s+performed\s+by|as\s+made\s+famous\s+by)\s+([^)\]]+?)\s*[)\]]"#

    private static let karaokeUploaderPattern =
        #"(?i)\b(karaoke|sing\s*king|karafun|coversph|minus\s*one|backing\s*tracks?|instrumental|piano\s*version|acoustic\s*karaoke|cc\s*karaoke)\b"#

    private static let karaokeStripPatterns: [String] = [
        styleOfArtistPattern,
        #"(?i)\s*[(\[（][^)\]）]*\b(?:karaoke|minus\s*one|off\s*vocal|no\s*vocals?|sing\s*along|backing\s*track|instrumental)\b[^)\]）]*[)\]）]"#,
        #"(?i)\s*[-–—|]\s*(?:[^-–—|]*\b)?(?:karaoke|minus\s*one|off\s*vocal|no\s*vocals?|sing\s*along|backing\s*track)(?:\s+version)?\s*$"#,
        #"(?i)\s+\b(?:karaoke(?:\s+version)?|minus\s*one|off\s*vocal|no\s*vocals?|sing\s*along|backing\s*track)\s*$"#,
    ]

    private static let creditPatterns: [String] = [
        #"(?i)\s*[(\[]\s*(feat|ft|featuring|with)\b[^)\]]*[)\]]"#,
        #"(?i)\s+(feat|ft|featuring)\.?\s+.*$"#,
        #"(?i)\s*[(\[]\s*(official\s*)?(music\s*)?(video|audio|visuali[sz]er|lyrics?\s*video|lyrics?|m/?v|hd|hq|4k|full\s*song)\s*[)\]]"#,
        #"(?i)\s*[(\[]\s*official\s*[)\]]"#,
    ]

    private static func replacing(_ pattern: String, in text: String, with replacement: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: replacement)
    }

    private static func firstMatch(_ pattern: String, in text: String) -> NSTextCheckingResult? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.firstMatch(in: text, range: range)
    }

    private static func firstCaptureGroup(_ pattern: String, in text: String) -> String? {
        guard let match = firstMatch(pattern, in: text),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[range])
    }

    private static func splitOnce(_ text: String, matching pattern: String) -> [String] {
        guard let match = firstMatch(pattern, in: text),
              let range = Range(match.range, in: text) else {
            return [text]
        }
        return [String(text[..<range.lowerBound]), String(text[range.upperBound...])]
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
