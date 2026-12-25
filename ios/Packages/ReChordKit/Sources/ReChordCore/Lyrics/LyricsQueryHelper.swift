import Foundation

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
