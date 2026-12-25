import Foundation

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
