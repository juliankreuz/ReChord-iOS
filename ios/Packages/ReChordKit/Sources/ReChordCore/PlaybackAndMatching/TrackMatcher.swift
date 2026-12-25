// ReChordCore — Cross-catalogue track identity matcher for Direct Source Stream & Seamless Upgrade.
// Ported from Android ReChord's TrackMatcher to guarantee exact recording matches across addons.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation

/// Pure-Swift cross-catalogue track identity matcher.
/// Rejects wrong versions (remix, live, karaoke, instrumental, slowed, cover, etc.),
/// unrelated artists, and mismatched runtimes so Direct Source Stream never plays the wrong track.
public enum TrackMatcher: Sendable {

    /// Target track metadata to match against external addon candidates.
    public struct Target: Sendable, Hashable {
        public let title: String
        public let artist: String
        public let albumName: String?
        public let durationSeconds: Int?

        public init(
            title: String,
            artist: String,
            albumName: String? = nil,
            durationSeconds: Int? = nil
        ) {
            self.title = title
            self.artist = artist
            self.albumName = albumName
            self.durationSeconds = durationSeconds
        }

        public init(song: Song) {
            self.title = song.title
            self.artist = song.artist
            self.albumName = song.albumName
            if let dur = song.durationSeconds, dur.isFinite, dur > 0 {
                self.durationSeconds = ReChordSafeMath.safeRoundedInt(dur, min: 1, max: 86_400 * 7)
            } else {
                self.durationSeconds = nil
            }
        }
    }

    /// Lightweight candidate representation for addon search items.
    public struct Candidate: Sendable, Hashable {
        public let id: String
        public let title: String
        public let artist: String
        public let albumName: String?
        public let durationSeconds: Int?
        public let isLossless: Bool
        public let isHiRes: Bool

        public init(
            id: String,
            title: String,
            artist: String,
            albumName: String? = nil,
            durationSeconds: Int? = nil,
            isLossless: Bool = false,
            isHiRes: Bool = false
        ) {
            self.id = id
            self.title = title
            self.artist = artist
            self.albumName = albumName
            self.durationSeconds = durationSeconds
            self.isLossless = isLossless
            self.isHiRes = isHiRes
        }
    }

    /// Parsed representation of a track title.
    public struct TitleParts: Sendable, Hashable {
        public let core: String
        public let words: [String]
        public let versions: Set<String>
        public let context: Set<String>
    }

    // MARK: - Search Query Generation

    /// Ordered search queries for querying an external addon catalogue.
    public static func queries(for target: Target) -> [String] {
        let title = searchableTitle(target.title, artist: target.artist)
        let primary = primaryArtist(target.artist)
        guard !title.isEmpty else { return [] }

        var results: [String] = []
        if !primary.isEmpty {
            results.append("\(primary) \(title)")
            results.append("\(title) \(primary)")
        }
        results.append(title)

        // Deduplicate preserving order
        var seen = Set<String>()
        return results.filter { query in
            let key = query.lowercased()
            return seen.insert(key).inserted
        }
    }

    /// The cleaned title suitable for search queries (packaging stripped, version markers kept).
    public static func searchableTitle(_ title: String, artist: String = "") -> String {
        let parsed = parseTitle(title, artist: artist)
        let combined = parsed.words + parsed.versions.sorted()
        let joined = combined.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return joined.isEmpty ? title.trimmingCharacters(in: .whitespacesAndNewlines) : joined
    }

    /// Parity alias for Android `TrackMatcher.titleQuery(target)`.
    public static func titleQuery(_ target: Target) -> String {
        searchableTitle(target.title, artist: target.artist)
    }

    /// The first credited artist for catalogue lookup.
    public static func primaryArtist(_ artist: String) -> String {
        let names = artistNames(artist)
        guard let first = names.first else { return "" }
        return youtubeTypeLabels.contains(first) ? "" : first
    }

    /// Whether `artist` carries a usable artist credit rather than a blank or placeholder label.
    public static func hasKnownArtist(_ artist: String) -> Bool {
        let normalized = normalize(artist).trimmingCharacters(in: .whitespacesAndNewlines)
        if normalized.isEmpty || unknownArtists.contains(normalized) || youtubeTypeLabels.contains(normalized) {
            return false
        }
        return !artistNames(artist).isEmpty
    }

    /// Picks the best official audio/video counterpart for `target` from `candidates`.
    /// Rejects unknown-artist targets, wrong versions, mismatched artists, and extreme duration
    /// mismatches (`<60s` vs `>=120s`, or `>3x` ratio).
    public static func bestOfficialCounterpart(candidates: [Candidate], target: Target) -> Candidate? {
        let wanted = parseTitle(target.title, artist: target.artist)
        guard !wanted.core.isEmpty, hasKnownArtist(target.artist) else { return nil }

        let scored: [(Candidate, Int)] = candidates.compactMap { candidate in
            let got = parseTitle(candidate.title, artist: candidate.artist)
            let coreMatches = wanted.core == got.core
                || romajiOf(wanted.core) == romajiOf(got.core)
                || isCrossScriptTranslationMatch(wanted, got)
            guard coreMatches else { return nil }

            let albumMarks = albumVersionMarkers(candidate.albumName)
            let effectiveVersions = got.versions
                .union(albumMarks.intersection(noVocalTakes))
                .union(albumMarks.intersection(wanted.versions))
            guard wanted.versions == effectiveVersions else { return nil }

            guard sharesArtist(wanted: target.artist, got: candidate.artist),
                  let artistPts = artistScore(wanted: target.artist, got: candidate.artist) else {
                return nil
            }

            if let expectedSec = target.durationSeconds, expectedSec > 0,
               let actualSec = candidate.durationSeconds, actualSec > 0 {
                if (actualSec < 60 && expectedSec >= 120) || (expectedSec < 60 && actualSec >= 120) {
                    return nil
                }
                let lo = Int64(min(expectedSec, actualSec))
                let hi = Int64(max(expectedSec, actualSec))
                if lo <= Int64.max / 3 && hi > lo * 3 {
                    return nil
                }
            }

            let durationPts: Int
            if let expectedSec = target.durationSeconds, expectedSec > 0 {
                if let actualSec = candidate.durationSeconds, actualSec > 0 {
                    let rawDiff = ReChordSafeMath.saturatingSubtract(Int64(expectedSec), Int64(actualSec))
                    let diff64 = rawDiff == Int64.min ? Int64.max : abs(rawDiff)
                    durationPts = -Int(min(diff64, 1_000_000))
                } else {
                    durationPts = -120
                }
            } else {
                durationPts = 0
            }

            return (candidate, artistPts * 1_000 + durationPts)
        }

        return scored.max { lhs, rhs in lhs.1 < rhs.1 }?.0
    }

    // MARK: - Ranking & Scoring

    /// Returns the best matching candidate for `target`, or `nil` if none qualifies.
    public static func best(
        candidates: [Candidate],
        target: Target,
        driftSeconds: Int = 12
    ) -> Candidate? {
        ranked(candidates: candidates, target: target, driftSeconds: driftSeconds).first
    }

    /// Fallback matcher for YouTube video uploads when YouTube Music's official Songs catalog has no match.
    ///
    /// Keeps strict title and version-marker parity (rejecting covers, remixes, live, karaoke, and
    /// instrumentals unless asked for), while allowing `"Artist - Title"` / `"Title - Artist"` uploads
    /// on record-label or third-party channels when the title itself credits `target.artist`, and
    /// tolerating music-video intros/outros up to 90s (`videoDurationLimitSeconds`).
    public static func bestVideoFallback(
        candidates: [Candidate],
        target: Target
    ) -> Candidate? {
        let wanted = parseTitle(target.title, artist: target.artist)
        guard !wanted.core.isEmpty else { return nil }
        let scored: [(Candidate, Int)] = candidates.compactMap { candidate in
            guard let pts = videoFallbackScore(candidate: candidate, target: target, wanted: wanted) else {
                return nil
            }
            return (candidate, pts)
        }
        return scored.sorted { $0.1 > $1.1 }.first?.0
    }

    private static func videoFallbackScore(
        candidate: Candidate,
        target: Target,
        wanted: TitleParts
    ) -> Int? {
        let gotByChannel = parseTitle(candidate.title, artist: candidate.artist)
        let gotByTarget = parseTitle(candidate.title, artist: target.artist)
        let got: TitleParts
        if titleCoreMatches(wanted, gotByChannel) {
            got = gotByChannel
        } else if titleCoreMatches(wanted, gotByTarget) {
            got = gotByTarget
        } else {
            return nil
        }

        let albumMarks = albumVersionMarkers(candidate.albumName)
        let effectiveVersions = got.versions
            .union(albumMarks.intersection(noVocalTakes))
            .union(albumMarks.intersection(wanted.versions))
        guard wanted.versions == effectiveVersions else { return nil }

        let channelArtist = hasKnownArtist(target.artist)
            ? artistScore(wanted: target.artist, got: candidate.artist)
            : nil
        let titleArtist = channelArtist == nil
            && titleCreditsArtist(rawTitle: candidate.title, targetArtist: target.artist, wantedCore: wanted.core)
        guard channelArtist != nil || titleArtist else { return nil }

        var durationBonus = 0
        if let expected = target.durationSeconds, expected > 0,
           let actual = candidate.durationSeconds, actual > 0 {
            let rawDiff = ReChordSafeMath.saturatingSubtract(Int64(expected), Int64(actual))
            let diff64 = rawDiff == Int64.min ? Int64.max : abs(rawDiff)
            if diff64 > Int64(videoDurationLimitSeconds) {
                return nil
            }
            let diff = Int(diff64)
            if diff <= 3 {
                durationBonus = 40
            } else if diff <= 30 {
                durationBonus = max(0, 20 - diff / 2)
            } else {
                durationBonus = 0
            }
        }

        let artistPoints: Int
        if let channelArtist {
            artistPoints = channelArtist + videoChannelBonus
        } else {
            artistPoints = videoTitleArtistBonus
        }

        var albumBonus = 0
        if let targetAlbum = cleanAlbumName(target.albumName),
           let candidateAlbum = cleanAlbumName(candidate.albumName),
           !targetAlbum.isEmpty, !candidateAlbum.isEmpty {
            if targetAlbum == candidateAlbum {
                albumBonus = 15
            } else if targetAlbum.contains(candidateAlbum) || candidateAlbum.contains(targetAlbum) {
                albumBonus = 8
            }
        }

        let contextBonus = wanted.context.intersection(got.context).isEmpty ? 0 : 10
        return 100 + artistPoints + durationBonus + albumBonus + contextBonus
    }

    private static func titleCoreMatches(_ wanted: TitleParts, _ got: TitleParts) -> Bool {
        guard !got.core.isEmpty else { return false }
        return wanted.core == got.core
            || romajiOf(wanted.core) == romajiOf(got.core)
            || isCrossScriptTranslationMatch(wanted, got)
    }

    /// Whether a YouTube upload title explicitly credits `targetArtist` in a dash-separated segment
    /// outside the title itself (e.g. `"Flow G, Hev Abi - Burgis (Official Music Video)"`).
    private static func titleCreditsArtist(
        rawTitle: String,
        targetArtist: String,
        wantedCore: String
    ) -> Bool {
        guard hasKnownArtist(targetArtist) else { return false }
        let normalized = normalize(rawTitle)
        guard normalized.range(of: #"\s+[-–—|]+\s+"#, options: .regularExpression) != nil else {
            return false
        }
        let segments = normalized
            .replacingOccurrences(of: #"\s+[-–—|]+\s+"#, with: "\u{001F}", options: .regularExpression)
            .components(separatedBy: "\u{001F}")
        return segments.contains { segment in
            let cleaned = extractBracketedSegments(from: segment).stripped
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { return false }
            guard parseTitle(cleaned).core != wantedCore else { return false }
            return sharesArtist(wanted: targetArtist, got: cleaned)
        }
    }

    /// Ranks every qualifying candidate for `target`, highest confidence first.
    public static func ranked(
        candidates: [Candidate],
        target: Target,
        driftSeconds: Int = 12
    ) -> [Candidate] {
        let scored: [(Candidate, Int)] = candidates.compactMap { candidate in
            guard let pts = score(candidate: candidate, target: target, driftSeconds: driftSeconds) else {
                return nil
            }
            return (candidate, pts)
        }
        let credited = scored.filter { artistScore(wanted: target.artist, got: $0.0.artist) != nil }
        let pool = credited.isEmpty ? scored : credited
        return pool
            .sorted { lhs, rhs in
                if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
                if lhs.0.isHiRes != rhs.0.isHiRes { return lhs.0.isHiRes }
                if lhs.0.isLossless != rhs.0.isLossless { return lhs.0.isLossless }
                return false
            }
            .map(\.0)
    }

    /// Returns a confidence score for `candidate` matching `target`, or `nil` when rejected.
    public static func score(
        candidate: Candidate,
        target: Target,
        driftSeconds: Int = 12
    ) -> Int? {
        let wanted = parseTitle(target.title, artist: target.artist)
        let got = parseTitle(candidate.title, artist: candidate.artist)
        guard !wanted.core.isEmpty, !got.core.isEmpty else { return nil }

        // 1. Core title identity check (strict exact, katakana/hiragana romaji, or cross-script translation;
        //    loose substring containment is deliberately forbidden so distinct titles never cross-match).
        let titlePoints: Int
        if wanted.core == got.core {
            titlePoints = 100
        } else if romajiOf(wanted.core) == romajiOf(got.core) {
            titlePoints = 92
        } else if isCrossScriptTranslationMatch(wanted, got) {
            titlePoints = 85
        } else {
            return nil
        }

        // 2. Version-marker identity check (never substitute remix/live/instrumental/karaoke/cover)
        let albumMarks = albumVersionMarkers(candidate.albumName)
        let effectiveGotVersions = got.versions
            .union(albumMarks.intersection(noVocalTakes))
            .union(albumMarks.intersection(wanted.versions))
        guard wanted.versions == effectiveGotVersions else {
            return nil
        }

        // 3. Duration drift gate (also rejects 30s previews when target is full-length)
        var durationBonus = 0
        if let expected = target.durationSeconds, expected > 0,
           let actual = candidate.durationSeconds, actual > 0 {
            let rawDiff = ReChordSafeMath.saturatingSubtract(Int64(expected), Int64(actual))
            let diff64 = rawDiff == Int64.min ? Int64.max : abs(rawDiff)
            if diff64 > Int64(max(0, driftSeconds)) {
                return nil
            }
            let diff = Int(diff64)
            if diff <= 2 {
                durationBonus = 40
            } else if diff <= 5 {
                durationBonus = 25
            } else {
                durationBonus = 10 - diff
            }
        }

        // 4. Artist verification
        let artistPts: Int
        if let matchedArtistScore = artistScore(wanted: target.artist, got: candidate.artist) {
            artistPts = matchedArtistScore
        } else if !primaryArtist(target.artist).isEmpty {
            // Allow uncredited/different artist ONLY when exact title + tight runtime (<= 2s)
            guard wanted.core == got.core,
                  let expected = target.durationSeconds, expected > 45,
                  let actual = candidate.durationSeconds, actual > 0 else {
                return nil
            }
            let rawDiff = ReChordSafeMath.saturatingSubtract(Int64(expected), Int64(actual))
            let diff64 = rawDiff == Int64.min ? Int64.max : abs(rawDiff)
            guard diff64 <= 2 else { return nil }
            artistPts = 0
        } else {
            artistPts = 10
        }

        // 5. Album tie-break bonus
        var albumBonus = 0
        if let targetAlbum = cleanAlbumName(target.albumName),
           let candidateAlbum = cleanAlbumName(candidate.albumName),
           !targetAlbum.isEmpty, !candidateAlbum.isEmpty {
            if targetAlbum == candidateAlbum {
                albumBonus = 15
            } else if targetAlbum.contains(candidateAlbum) || candidateAlbum.contains(targetAlbum) {
                albumBonus = 8
            }
        }

        return titlePoints * 10 + artistPts * 20 + durationBonus + albumBonus
    }

    // MARK: - Title & Artist Parsing

    public static func parseTitle(_ rawTitle: String, artist: String = "") -> TitleParts {
        var working = normalize(rawTitle)

        var versions = Set<String>()
        var context = Set<String>()

        // Extract bracketed/parenthesized segments first ("(Official Video)", "[Remix]", "「...」")
        // so trailing "Title - Artist (Official Music Video)" or "Title - Artist (Live)" can still
        // classify the aside AND strip the artist segment cleanly.
        let bracketed = extractBracketedSegments(from: working)
        working = bracketed.stripped
        for segment in bracketed.segments {
            classifyAside(segment, intoVersions: &versions, intoContext: &context)
        }

        // Strip leading "Artist - Title" or trailing "Title - Artist" when artist matches
        if !artist.isEmpty {
            let separators = [" - ", " – ", " — ", " | "]
            for sep in separators {
                if let range = working.range(of: sep) {
                    let prefix = String(working[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                    let remainder = String(working[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                    if !prefix.isEmpty, !remainder.isEmpty {
                        if sharesArtist(wanted: artist, got: prefix) && isArtistOnlySegment(prefix, artist: artist) {
                            working = remainder
                            break
                        } else if sharesArtist(wanted: artist, got: remainder) && isArtistOnlySegment(remainder, artist: artist) {
                            working = prefix
                            break
                        }
                    }
                }
            }
        }

        // Handle dash-separated trailing suffixes like "Song - Acoustic" or "Song - 2023 Remaster"
        if let dashRange = working.range(of: #"\s+[-–—|]+\s+"#, options: .regularExpression) {
            let head = String(working[..<dashRange.lowerBound]).trimmingCharacters(in: .whitespaces)
            let tail = String(working[dashRange.upperBound...]).trimmingCharacters(in: .whitespaces)
            if !head.isEmpty && !tail.isEmpty {
                let tailWords = tokenize(tail)
                let tailHasVersion = tailWords.contains { versionWords.contains($0) }
                let tailIsNoise = !tailWords.isEmpty && tailWords.allSatisfy { noiseWords.contains($0) || isYearToken($0) }
                let tailIsFeaturing = isFeaturingPhrase(tail)
                if tailHasVersion || tailIsNoise || tailIsFeaturing {
                    working = head
                    classifyAside(tail, intoVersions: &versions, intoContext: &context)
                }
            }
        }

        // Strip trailing featuring credits ("feat. ...", "ft. ...", "featuring ...")
        working = stripFeaturing(working)

        // Tokenize core words
        var words = tokenize(working)

        // Peel trailing take markers written bare ("Song Instrumental")
        while let last = words.last, words.count > 1, trailingTakes.contains(last) {
            versions.insert(canonicalVersion(last))
            words.removeLast()
        }

        // Peel trailing packaging noise words ("Song Official Audio")
        while let last = words.last, words.count > 1, trailingNoise.contains(last) {
            words.removeLast()
        }

        let coreWords = words.filter { !joiningWords.contains($0) }
        let finalWords = coreWords.isEmpty ? words : coreWords
        let core = finalWords.map(alnumOnly).joined()

        return TitleParts(
            core: core,
            words: finalWords,
            versions: versions,
            context: context
        )
    }

    public static func sharesArtist(wanted: String, got: String) -> Bool {
        guard hasKnownArtist(wanted), hasKnownArtist(got) else { return false }
        let wantNames = artistNames(wanted)
        let gotNames = artistNames(got)
        guard !wantNames.isEmpty, !gotNames.isEmpty else { return false }
        return wantNames.contains { w in
            gotNames.contains { h in sameArtist(w, h) }
        }
    }

    public static func artistScore(wanted: String, got: String) -> Int? {
        let wantNames = artistNames(wanted)
        let gotNames = artistNames(got)
        guard !wantNames.isEmpty, !gotNames.isEmpty else { return nil }

        var matched = 0
        for w in wantNames {
            if gotNames.contains(where: { sameArtist(w, $0) }) {
                matched += 1
            }
        }
        guard matched > 0 else { return nil }

        let primaryMatch = sameArtist(wantNames[0], gotNames[0]) ? 10 : 0
        let coverage = (matched * 10) / max(wantNames.count, 1)
        return primaryMatch + coverage
    }

    public static func sameArtist(_ lhs: String, _ rhs: String) -> Bool {
        let a = alnumOnly(stripLeadingThe(lhs))
        let b = alnumOnly(stripLeadingThe(rhs))
        guard !a.isEmpty, !b.isEmpty else { return false }
        if a == b { return true }
        let shorter = min(a.count, b.count)
        let longer = max(a.count, b.count)
        guard shorter >= 4, Double(shorter) / Double(longer) >= 0.72 else { return false }
        return a.contains(b) || b.contains(a)
    }

    // MARK: - Internal Normalization Helpers

    private static func normalize(_ text: String) -> String {
        text
            .precomposedStringWithCompatibilityMapping
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "‘", with: "'")
            .replacingOccurrences(of: "“", with: "\"")
            .replacingOccurrences(of: "”", with: "\"")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func extractBracketedSegments(from text: String) -> (stripped: String, segments: [String]) {
        var segments: [String] = []
        var output = ""
        var current = ""
        var depth = 0

        for ch in text {
            if isOpeningBracket(ch) {
                if depth == 0 {
                    current = ""
                } else {
                    current.append(ch)
                }
                depth += 1
            } else if isClosingBracket(ch) && depth > 0 {
                depth -= 1
                if depth == 0 {
                    let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        segments.append(trimmed)
                    }
                    output.append(" ")
                } else {
                    current.append(ch)
                }
            } else if depth > 0 {
                current.append(ch)
            } else {
                output.append(ch)
            }
        }
        if depth > 0, !current.isEmpty {
            output.append(current)
        }
        return (output, segments)
    }

    private static func isOpeningBracket(_ ch: Character) -> Bool {
        ch == "(" || ch == "[" || ch == "「" || ch == "『" || ch == "【" || ch == "〈" || ch == "《"
    }

    private static func isClosingBracket(_ ch: Character) -> Bool {
        ch == ")" || ch == "]" || ch == "」" || ch == "』" || ch == "】" || ch == "〉" || ch == "》"
    }

    private static func classifyAside(
        _ segment: String,
        intoVersions versions: inout Set<String>,
        intoContext context: inout Set<String>
    ) {
        let collapsed = alnumOnly(segment)
        if neutralSegments.contains(collapsed) {
            return
        }
        let tokens = tokenize(segment)
        var foundVersion = false
        for token in tokens {
            if versionWords.contains(token) {
                versions.insert(canonicalVersion(token))
                foundVersion = true
            }
        }
        if !foundVersion && !isFeaturingPhrase(segment) {
            let cleaned = tokens.filter { !noiseWords.contains($0) && !isYearToken($0) }.map(alnumOnly).joined()
            if !cleaned.isEmpty {
                context.insert(cleaned)
            }
        }
    }

    private static func albumVersionMarkers(_ albumName: String?) -> Set<String> {
        guard let albumName, !albumName.isEmpty else { return [] }
        let normalized = normalize(albumName)
        let tokens = tokenize(normalized)
        var marks = Set<String>()
        for token in tokens where versionWords.contains(token) {
            marks.insert(canonicalVersion(token))
        }
        return marks
    }

    private static func cleanAlbumName(_ albumName: String?) -> String? {
        guard let albumName, !albumName.isEmpty else { return nil }
        let normalized = normalize(albumName)
        let words = tokenize(normalized).filter { !albumNoiseWords.contains($0) && !isYearToken($0) }
        return words.map(alnumOnly).joined()
    }

    private static func stripFeaturing(_ text: String) -> String {
        guard let range = text.range(
            of: #"\b(?:feat\.?|ft\.?|featuring|with)\b.*"#,
            options: [.regularExpression, .caseInsensitive]
        ) else {
            return text
        }
        let prefix = String(text[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        return prefix.isEmpty ? text : prefix
    }

    private static func isFeaturingPhrase(_ text: String) -> Bool {
        text.range(
            of: #"^(?:feat\.?|ft\.?|featuring|with)\b"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil
    }

    private static func artistNames(_ raw: String) -> [String] {
        let normalized = normalize(raw)
        guard !normalized.isEmpty else { return [] }
        let pattern = #"\s*(?:[,&/;·|、，×]|\band\b|\bx\b|\bvs\.?\b|\bfeat\.?\b|\bft\.?\b|\bfeaturing\b|\bwith\b)\s*"#
        let placeholder = "\u{001F}"
        let replaced = normalized.replacingOccurrences(of: pattern, with: placeholder, options: .regularExpression)
        return replaced
            .components(separatedBy: placeholder)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !youtubeTypeLabels.contains($0) }
    }

    private static func stripLeadingThe(_ name: String) -> String {
        if name.hasPrefix("the ") {
            return String(name.dropFirst(4))
        }
        return name
    }

    private static func tokenize(_ text: String) -> [String] {
        text
            .replacingOccurrences(of: #"[\s.·~〜/\\\-–—,:]+"#, with: " ", options: .regularExpression)
            .split(separator: " ")
            .map { alnumOnly(String($0)) }
            .filter { !$0.isEmpty }
    }

    private static func alnumOnly(_ text: String) -> String {
        String(text.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    private static func isYearToken(_ token: String) -> Bool {
        guard token.count == 4, let year = Int(token) else { return false }
        return (1900...2099).contains(year)
    }

    /// Converts Hiragana/Katakana to Latin romaji so kana and romaji titles match across catalogues
    /// (e.g. `"カノン"` vs `"Kanon"`), leaving kanji unchanged.
    private static func romajiOf(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { (0x3040...0x30FF).contains($0.value) }) else {
            return text
        }
        let mutable = NSMutableString(string: text)
        CFStringTransform(mutable, nil, kCFStringTransformToLatin, false)
        CFStringTransform(mutable, nil, kCFStringTransformStripCombiningMarks, false)
        return alnumOnly((mutable as String).lowercased())
    }

    private static func isCrossScriptTranslationMatch(_ wanted: TitleParts, _ got: TitleParts) -> Bool {
        if wanted.context.contains(got.core) && isDifferentScript(wanted.core, got.core) {
            return true
        }
        if got.context.contains(wanted.core) && isDifferentScript(wanted.core, got.core) {
            return true
        }
        return false
    }

    private static func isDifferentScript(_ a: String, _ b: String) -> Bool {
        isLatinOnly(a) != isLatinOnly(b)
    }

    private static func isLatinOnly(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { $0.isASCII }
    }

    private static func canonicalVersion(_ token: String) -> String {
        switch token {
        case "remixes", "rmx", "リミックス", "混音", "리믹스":
            return "remix"
        case "acappella", "vocals", "vocal":
            return "acapella"
        case "カラオケ":
            return "karaoke"
        case "インスト":
            return "instrumental"
        case "カバー", "翻唱", "커버":
            return "cover"
        case "ライブ", "现场", "라이브", "concert":
            return "live"
        case "アコースティック", "unplugged":
            return "acoustic"
        case "sessions":
            return "session"
        case "stems":
            return "stem"
        default:
            return token
        }
    }

    // MARK: - Word Sets

    private static let versionWords: Set<String> = [
        "remix", "remixes", "rmx", "refix", "flip", "bootleg", "mashup", "medley",
        "live", "concert", "unplugged", "acoustic", "instrumental", "karaoke",
        "vocals", "vocal", "acapella", "acappella", "backing", "stems", "stem",
        "cover", "demo", "reprise", "remake", "rework", "extended", "edit",
        "version", "mix", "dub", "vip", "session", "sessions",
        "sped", "slowed", "reverb", "nightcore", "lofi", "orchestral", "symphonic",
        "part", "pt", "chapter",
        "カバー", "カラオケ", "リミックス", "ライブ", "アコースティック",
        "インスト", "バージョン", "歌ってみた", "踊ってみた", "弾いてみた",
        "翻唱", "现场", "混音", "커버", "라이브", "리믹스"
    ]

    private static let trailingTakes: Set<String> = [
        "instrumental", "karaoke", "acapella", "acappella", "remix", "rmx", "nightcore"
    ]

    private static let noVocalTakes: Set<String> = [
        "instrumental", "karaoke", "acapella", "acappella", "backing", "stems", "stem"
    ]

    private static let neutralSegments: Set<String> = [
        "albumversion", "originalversion", "originalmix", "singleversion",
        "radioversion", "radioedit", "stereoversion", "monoversion",
        "studioversion", "fullversion", "standardversion", "explicitversion",
        "deluxeversion", "originaltrack"
    ]

    private static let youtubeTypeLabels: Set<String> = [
        "musica", "video", "song", "album", "artista", "artist"
    ]

    private static let unknownArtists: Set<String> = [
        "unknown artist", "unknown", "various artists", "various"
    ]

    private static let noiseWords: Set<String> = [
        "official", "video", "audio", "lyrics", "lyric", "lyrical", "visualizer",
        "song", "songs", "full", "music", "the", "and", "from", "feat", "ft",
        "featuring", "with", "new", "latest", "free", "download", "remaster",
        "remastered", "explicit", "clean", "bonus", "track", "deluxe", "original",
        "album", "single", "hd", "hq", "4k", "mp3"
    ]

    private static let albumNoiseWords: Set<String> = [
        "album", "deluxe", "edition", "expanded", "remaster", "remastered",
        "version", "explicit", "clean", "bonus", "anniversary"
    ]

    private static let trailingNoise: Set<String> = [
        "song", "songs", "video", "audio", "lyrics", "lyric", "lyrical",
        "official", "full", "hd", "hq", "4k", "mp3", "ost", "soundtrack"
    ]

    private static func isArtistOnlySegment(_ segment: String, artist: String) -> Bool {
        let rawWords = tokenize(normalize(segment))
        if rawWords.contains(where: { versionWords.contains($0) }) {
            return false
        }
        let words = rawWords.filter { !artistConnectors.contains($0) && !noiseWords.contains($0) }
        guard !words.isEmpty else { return false }
        let creditedWords = Set(tokenize(normalize(artist)).filter { !artistConnectors.contains($0) })
        return words.allSatisfy { creditedWords.contains($0) }
    }

    private static let joiningWords: Set<String> = ["and"]

    private static let videoDurationLimitSeconds = 90
    private static let videoChannelBonus = 20
    private static let videoTitleArtistBonus = 5

    /// Collaboration glue words ignored when checking whether a dash head is the artist credit.
    private static let artistConnectors: Set<String> = ["x", "and", "feat", "ft", "featuring", "with", "vs"]
}
