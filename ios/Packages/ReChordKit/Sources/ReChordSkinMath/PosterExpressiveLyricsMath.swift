import Foundation
import ReChordCore

// MARK: - 4. Poster Expressive Lyrics & Full-Bleed Feather Math (Android Parity)

public enum PosterLineSide: Sendable, Equatable {
    case left
    case center
    case right
}

public struct PosterTimedWord: Sendable, Equatable {
    public let text: String
    public let startMs: Int64
    public let endMs: Int64
    public let sungLength: Int

    public init(text: String, startMs: Int64, endMs: Int64) {
        self.text = text
        self.startMs = startMs
        self.endMs = max(ReChordSafeMath.saturatingAdd(startMs, 1), endMs)
        self.sungLength = PosterExpressiveMath.sungLength(text)
    }
}

public struct PosterSubLine: Sendable, Equatable, Hashable {
    public let text: String
    public let alpha: Double

    public init(text: String, alpha: Double) {
        self.text = text
        self.alpha = alpha
    }
}

public struct PosterLineEntry: Sendable, Equatable {
    public let line: LyricLine
    public let subTexts: [PosterSubLine]
    public let isBackground: Bool

    public var subText: String? { subTexts.first?.text }
    public var subAlpha: Double { subTexts.first?.alpha ?? 0.56 }

    public init(
        line: LyricLine,
        subText: String? = nil,
        subAlpha: Double = 0.56,
        isBackground: Bool = false
    ) {
        self.line = line
        self.subTexts = subText.map { [PosterSubLine(text: $0, alpha: subAlpha)] } ?? []
        self.isBackground = isBackground
    }

    public init(
        line: LyricLine,
        subTexts: [PosterSubLine],
        isBackground: Bool = false
    ) {
        self.line = line
        self.subTexts = subTexts
        self.isBackground = isBackground
    }
}

public struct PosterInterlude: Sendable, Equatable {
    public let startMs: Int64
    public let endMs: Int64
    public let afterIndex: Int
    public let side: PosterLineSide

    public init(startMs: Int64, endMs: Int64, afterIndex: Int, side: PosterLineSide) {
        self.startMs = startMs
        self.endMs = endMs
        self.afterIndex = afterIndex
        self.side = side
    }
}

/// Pure deterministic typography, layout, timing, and easing math matching Android
/// `PosterExpressiveLyrics.kt`, `PlayerLyrics.kt`, and `NowPlayingScreen.kt`.
public enum PosterExpressiveMath {
    public static let enterLeadMs: Int64 = 420
    public static let enterDurationMs: Double = 560.0
    public static let enterStaggerMs: Double = 65.0
    public static let exitDurationMs: Double = 460.0
    public static let exitStaggerMs: Double = 40.0
    public static let gapExitDelayMs: Int64 = 450
    public static let minInterludeGapMs: Int64 = 4_000
    public static let activeFadeMs: Double = 450.0
    public static let heroFadeFraction: Double = 0.42
    public static let pausedArtScale: Double = 0.86

    // MARK: - Easing

    public static func smoothstep(_ x: Double) -> Double {
        let t = max(0.0, min(1.0, x))
        return t * t * (3.0 - 2.0 * t)
    }

    public static func smootherstep(_ x: Double) -> Double {
        let t = max(0.0, min(1.0, x))
        return t * t * t * (t * (t * 6.0 - 15.0) + 10.0)
    }

    public static func easeOutCubic(_ x: Double) -> Double {
        let u = 1.0 - max(0.0, min(1.0, x))
        return 1.0 - u * u * u
    }

    /// Generates `(location, opacity)` stops for a `smootherstep` edge feather mask
    /// matching Android's `fullBleedHeroFade` (`HERO_FADE_FRACTION = 0.42`).
    public static func smootherStepFeatherStops(
        fadeStart: Double = 1.0 - heroFadeFraction,
        steps: Int = 10
    ) -> [(location: Double, opacity: Double)] {
        let clampedStart = max(0.0, min(0.99, fadeStart))
        let count = max(2, steps)
        var stops: [(Double, Double)] = [(0.0, 1.0)]
        if clampedStart > 0.0 {
            stops.append((clampedStart, 1.0))
        }
        let span = 1.0 - clampedStart
        for i in 1...count {
            let f = Double(i) / Double(count)
            let loc = clampedStart + span * f
            let alpha = max(0.0, min(1.0, 1.0 - smootherstep(f)))
            stops.append((loc, alpha))
        }
        return stops
    }

    // MARK: - Dynamic Sizing & Emphasis

    /// Exact Android `posterMaxBaseSp(widthDp, heightDp)` sizing formula.
    public static func maxBaseFontSize(width: Double, height: Double) -> Double {
        let minBase: Double = height < 100.0 ? 14.0 : 22.0
        let widthCeiling = width * 0.34
        let heightCeiling = height * 0.68
        return max(minBase, min(116.0, min(widthCeiling, heightCeiling)))
    }

    /// Picks the first shortest word (>= 3 chars) to emphasize at `1.55x` when `words.count > 1`,
    /// while stepping down long words (`>= 11` -> `0.74x`, `>= 9` -> `0.86x`).
    public static func wordScales(for words: [String]) -> [Double] {
        guard !words.isEmpty else { return [] }
        var emphasised = -1
        var shortestLen = Int.max
        for (idx, word) in words.enumerated() where word.count >= 3 {
            if word.count < shortestLen {
                shortestLen = word.count
                emphasised = idx
            }
        }
        return words.enumerated().map { idx, word in
            let len = word.count
            if idx == emphasised && words.count > 1 { return 1.55 }
            if len >= 11 { return 0.74 }
            if len >= 9 { return 0.86 }
            return 1.0
        }
    }

    /// First-strong RTL directionality check matching Android `posterIsRtlText`.
    public static func isRtlText(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            let v = scalar.value
            // Hebrew, Arabic, Syriac, Arabic Supplement, Thaana, NKo, Samaritan, Mandaic, Presentation Forms
            if (0x0590...0x08FF).contains(v) || (0xFB1D...0xFDFF).contains(v) || (0xFE70...0xFEFF).contains(v) {
                return true
            }
            // Common LTR ranges (Latin, Greek, Cyrillic, Armenian, Georgian, Hangul, Kana, CJK, Devanagari, Thai)
            if (0x0041...0x005A).contains(v) || (0x0061...0x007A).contains(v)
                || (0x00C0...0x02AF).contains(v) || (0x0370...0x058F).contains(v)
                || (0x0900...0x1FFF).contains(v) || (0x3040...0x9FFF).contains(v)
                || (0xAC00...0xD7AF).contains(v) {
                return false
            }
        }
        return false
    }

    /// Letters' worth of singing: each CJK/Hangul syllable counts as 3 Latin letters.
    public static func sungLength(_ text: String) -> Int {
        var n = 0
        for scalar in text.unicodeScalars {
            let v = scalar.value
            let isSyllable = (0x3040...0x30FF).contains(v)
                || (0x4E00...0x9FFF).contains(v)
                || (0x3400...0x4DBF).contains(v)
                || (0xAC00...0xD7AF).contains(v)
            n += isSyllable ? 3 : 1
        }
        return max(1, n)
    }

    /// Splits a lyric line or multi-word token cleanly for poster wrapping, including unspaced CJK/Thai phrases.
    public static func splitPosterTokens(_ raw: String) -> [String] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let rawTokens = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        guard rawTokens.count <= 2 && trimmed.count > 4 else { return rawTokens }

        let hasUnspaced = trimmed.unicodeScalars.contains { scalar in
            let v = scalar.value
            return (0x3040...0x30FF).contains(v)
                || (0x4E00...0x9FFF).contains(v)
                || (0x3400...0x4DBF).contains(v)
                || (0x0E00...0x0E7F).contains(v)
                || (0x0E80...0x0EFF).contains(v)
                || (0x1000...0x109F).contains(v)
                || (0x1780...0x17FF).contains(v)
        }
        guard hasUnspaced else { return rawTokens }

        var tokens: [String] = []
        trimmed.enumerateSubstrings(in: trimmed.startIndex..<trimmed.endIndex, options: .byWords) { sub, _, _, _ in
            if let sub {
                let s = sub.trimmingCharacters(in: .whitespacesAndNewlines)
                if !s.isEmpty { tokens.append(s) }
            }
        }
        return tokens.isEmpty ? rawTokens : tokens
    }

    // MARK: - DP Balanced Multi-Line Wrapping & Binary Search Max-Fit

    /// Exact Android `balancedPosterWrap` dynamic-programming wrapper that minimizes
    /// row-width raggedness and penalizes single-word orphans.
    public static func balancedPosterWrap(
        wordWidths: [Double],
        space: Double,
        fitWidth: Double
    ) -> [Int] {
        let n = wordWidths.count
        if n == 0 { return [] }
        if n == 1 { return [0] }
        if n > 40 {
            var rows = Array(repeating: 0, count: n)
            var x = 0.0
            var row = 0
            for i in 0..<n {
                let w = wordWidths[i]
                if x > 0.0 && x + w > fitWidth {
                    x = 0.0
                    row += 1
                }
                rows[i] = row
                x += w + space
            }
            return rows
        }

        let safeFit = max(1.0, fitWidth)
        var dp = Array(repeating: Double.infinity, count: n + 1)
        var nextBreak = Array(repeating: n, count: n)
        dp[n] = 0.0

        for i in stride(from: n - 1, through: 0, by: -1) {
            var width = 0.0
            for j in i..<n {
                width += wordWidths[j] + (j > i ? space : 0.0)
                if j > i && width > fitWidth { break }
                let slack = max(0.0, fitWidth - width) / safeFit
                let isLastRow = (j == n - 1)
                let isOrphanLast = isLastRow && i == j && i > 0
                let rowCost: Double
                if isOrphanLast {
                    rowCost = slack * slack * 1.15 + 0.14
                } else if isLastRow {
                    rowCost = slack * slack * 0.50 + 0.05
                } else {
                    rowCost = slack * slack + 0.06
                }
                let total = rowCost + dp[j + 1]
                if total < dp[i] {
                    dp[i] = total
                    nextBreak[i] = j + 1
                }
            }
            if !dp[i].isFinite {
                dp[i] = 1.0 + dp[i + 1]
                nextBreak[i] = i + 1
            }
        }

        var rows = Array(repeating: 0, count: n)
        var row = 0
        var i = 0
        while i < n {
            let end = max(i + 1, min(n, nextBreak[i]))
            for k in i..<end { rows[k] = row }
            row += 1
            i = end
        }
        return rows
    }

    /// Binary searches the largest candidate font size in `[minSize, maxSize]` satisfying `fits`.
    public static func binarySearchMaxFit(
        minSize: Double,
        maxSize: Double,
        iterations: Int = 8,
        fits: (Double) -> Bool
    ) -> Double {
        guard maxSize > minSize else { return minSize }
        if fits(maxSize) { return maxSize }
        var lo = minSize
        var hi = maxSize
        var best = minSize
        for _ in 0..<max(1, iterations) {
            let mid = (lo + hi) * 0.5
            if fits(mid) {
                best = mid
                lo = mid
            } else {
                hi = mid
            }
        }
        return best
    }

    /// Computes live scale factor (`0.35...1.0`) so concurrent stacked voices (2nd voice / duet)
    /// fit strictly inside `containerHeight` with zero clipping.
    public static func stackFitScale(
        heights: [Double],
        holds: [Double],
        gap: Double,
        containerHeight: Double
    ) -> Double {
        guard containerHeight > 0.0, !heights.isEmpty else { return 1.0 }
        var total = 0.0
        var active = 0
        for i in heights.indices {
            let hold = max(0.0, min(1.0, i < holds.count ? holds[i] : 0.0))
            if hold <= 0.001 { continue }
            if active > 0 { total += gap * hold }
            total += heights[i] * hold
            active += 1
        }
        if total <= containerHeight { return 1.0 }
        return max(0.35, min(1.0, containerHeight / total))
    }

    /// Checks whether a lyric block's widest word and combined primary + sub-track heights fit inside bounds.
    public static func posterBlockFits(
        widestWord: Double,
        fitWidth: Double,
        primaryHeight: Double,
        subsHeight: Double,
        maxHeight: Double
    ) -> Bool {
        widestWord <= fitWidth && (primaryHeight + subsHeight) <= maxHeight
    }

    // MARK: - Line Timing, Overlaps & Interludes

    public static func prepareLines(
        lines: [LyricLine],
        subLines: [LyricLine]? = nil,
        subAlpha: Double = 0.56
    ) -> [PosterLineEntry] {
        let tracks: [LyricsSubTrack] = subLines.map {
            [LyricsSubTrack(lines: $0, alpha: subAlpha, isRomanization: false)]
        } ?? []
        return prepareLines(lines: lines, subTracks: tracks)
    }

    /// Flattens lead and background vocals, pairing 0, 1, or 2 deduplicated sub-lines (romanization + translation).
    public static func prepareLines(
        lines: [LyricLine],
        subTracks: [LyricsSubTrack]
    ) -> [PosterLineEntry] {
        var out: [PosterLineEntry] = []
        out.reserveCapacity(lines.count)
        for (index, line) in lines.enumerated() {
            let trimmed = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !line.isGap && !trimmed.isEmpty {
                var subTexts: [PosterSubLine] = []
                for track in subTracks {
                    guard index < track.lines.count else { continue }
                    let candidate = track.lines[index].text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !candidate.isEmpty else { continue }
                    guard LyricsLineResolver.textDiffers(candidate, line.text) else { continue }
                    guard !subTexts.contains(where: { !LyricsLineResolver.textDiffers(candidate, $0.text) }) else { continue }
                    subTexts.append(PosterSubLine(text: candidate, alpha: track.alpha))
                }
                let leadLine = LyricLine(
                    id: line.id,
                    timeMs: line.timeMs,
                    text: line.text,
                    words: line.words,
                    sungUntilMs: line.sungUntilMs,
                    background: nil,
                    alignment: line.alignment
                )
                out.append(PosterLineEntry(line: leadLine, subTexts: subTexts, isBackground: false))
            }
            if let bg = line.background {
                let bgTrimmed = bg.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !bg.isGap && !bgTrimmed.isEmpty {
                    var bgSubTexts: [PosterSubLine] = []
                    for track in subTracks {
                        guard index < track.lines.count,
                              let bgCandidateRaw = track.lines[index].background?.text else { continue }
                        let candidate = bgCandidateRaw.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !candidate.isEmpty else { continue }
                        guard LyricsLineResolver.textDiffers(candidate, bg.text) else { continue }
                        guard !bgSubTexts.contains(where: { !LyricsLineResolver.textDiffers(candidate, $0.text) }) else { continue }
                        bgSubTexts.append(PosterSubLine(text: candidate, alpha: track.alpha))
                    }
                    let bgLine = LyricLine(
                        id: bg.id,
                        timeMs: bg.timeMs,
                        text: bg.text,
                        words: bg.words,
                        sungUntilMs: bg.sungUntilMs,
                        background: nil,
                        alignment: .end
                    )
                    out.append(PosterLineEntry(line: bgLine, subTexts: bgSubTexts, isBackground: true))
                }
            }
        }
        return out.sorted { $0.line.timeMs < $1.line.timeMs }
    }

    public static func readsRightToLeft(_ entries: [PosterLineEntry]) -> Bool {
        guard !entries.isEmpty else { return false }
        let rtlCount = entries.reduce(0) { $0 + (isRtlText($1.line.text) ? 1 : 0) }
        return rtlCount * 2 > entries.count
    }

    public static func sideOf(_ entry: PosterLineEntry, duet: Bool, rtl: Bool) -> PosterLineSide {
        let answering = duet && (entry.line.alignment == .end || entry.isBackground)
        return (answering != rtl) ? .right : .left
    }

    public static func timedWords(for line: LyricLine, nextStartMs: Int64?) -> [PosterTimedWord] {
        let synced = line.words.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if !synced.isEmpty {
            var result: [PosterTimedWord] = []
            for w in synced {
                let start = w.startMs
                let end = max(ReChordSafeMath.saturatingAdd(start, 1), w.endMs)
                let parts = splitPosterTokens(w.text)
                if parts.isEmpty { continue }
                if parts.count == 1 {
                    result.append(PosterTimedWord(text: parts[0], startMs: start, endMs: end))
                } else {
                    let totalSpan = Double(ReChordSafeMath.saturatingSubtract(end, start))
                    let weights = parts.map { Double($0.count) + 1.5 }
                    let totalWeight = max(1.0, weights.reduce(0, +))
                    var cursor = Double(start)
                    let endMinusOne = max(start, ReChordSafeMath.saturatingSubtract(end, 1))
                    for (idx, part) in parts.enumerated() {
                        let partStart = idx == 0 ? start : min(endMinusOne, max(start, ReChordSafeMath.safeInt64(cursor, min: start, max: endMinusOne, default: start)))
                        let len = max(1.0, totalSpan * weights[idx] / totalWeight)
                        cursor += len
                        let minPartEnd = min(end, ReChordSafeMath.saturatingAdd(partStart, 1))
                        let partEnd = idx == parts.count - 1 ? end : min(end, max(minPartEnd, ReChordSafeMath.safeInt64(cursor, min: minPartEnd, max: end, default: end)))
                        result.append(PosterTimedWord(text: part, startMs: partStart, endMs: partEnd))
                    }
                }
            }
            return result
        }

        let words = splitPosterTokens(line.text)
        guard !words.isEmpty else { return [] }
        let lineEnd = max(ReChordSafeMath.saturatingAdd(line.timeMs, 600), line.sungUntilMs ?? nextStartMs ?? ReChordSafeMath.saturatingAdd(line.timeMs, 4_000))
        let singing = min(Double(words.count) * 900.0, Double(ReChordSafeMath.saturatingSubtract(lineEnd, line.timeMs)) * 0.86)
        let weights = words.map { Double($0.count) + 1.5 }
        let total = max(1.0, weights.reduce(0, +))
        var cursor = Double(line.timeMs)
        return words.enumerated().map { idx, word in
            let len = max(1.0, singing * weights[idx] / total)
            let start = ReChordSafeMath.safeInt64(cursor, min: 0)
            let end = max(ReChordSafeMath.saturatingAdd(start, 1), ReChordSafeMath.safeInt64(cursor + len, min: start))
            cursor += len
            return PosterTimedWord(text: word, startMs: start, endMs: end)
        }
    }

    public static func enterTimes(for entries: [PosterLineEntry]) -> [Int64] {
        entries.indices.map { i in
            let start = entries[i].line.timeMs
            if i == 0 {
                return start < minInterludeGapMs ? 0 : start - enterLeadMs
            } else {
                return max(entries[i - 1].line.timeMs, ReChordSafeMath.saturatingSubtract(start, enterLeadMs))
            }
        }
    }

    public static func interludes(
        entries: [PosterLineEntry],
        ends: [Int64],
        enterAts: [Int64],
        duet: Bool,
        rtl: Bool
    ) -> [PosterInterlude] {
        let count = min(entries.count, min(ends.count, enterAts.count))
        guard count > 0 else { return [] }
        var gaps: [PosterInterlude] = []
        if entries[0].line.timeMs >= minInterludeGapMs {
            gaps.append(PosterInterlude(startMs: 300, endMs: enterAts[0], afterIndex: -1, side: sideOf(entries[0], duet: duet, rtl: rtl)))
        }
        if count > 1 {
            for i in 0..<(count - 1) {
                let next = i + 1
                if ReChordSafeMath.saturatingSubtract(entries[next].line.timeMs, ends[i]) >= minInterludeGapMs {
                    let start = ReChordSafeMath.saturatingAdd(ends[i], gapExitDelayMs + 250)
                    if ReChordSafeMath.saturatingSubtract(enterAts[next], start) > 1_500 {
                        gaps.append(PosterInterlude(startMs: start, endMs: enterAts[next], afterIndex: i, side: sideOf(entries[next], duet: duet, rtl: rtl)))
                    }
                }
            }
        }
        return gaps
    }

    public static func overlaps(entries: [PosterLineEntry], ends: [Int64]) -> [Bool] {
        let count = entries.count
        return entries.indices.map { i in
            guard i < count - 1, i < ends.count else { return false }
            let cur = entries[i]
            let next = entries[i + 1]
            let crossVoice = next.isBackground || cur.isBackground || next.line.alignment != cur.line.alignment
            let toleranceMs: Int64 = crossVoice ? 100 : 250
            return ReChordSafeMath.saturatingSubtract(ends[i], toleranceMs) > next.line.timeMs
        }
    }

    public static func exitTimes(
        entries: [PosterLineEntry],
        ends: [Int64],
        enterAts: [Int64],
        interludes: [PosterInterlude],
        overlaps: [Bool]
    ) -> [Int64?] {
        let interludeAfterSet = Set(interludes.map(\.afterIndex))
        return entries.indices.map { index in
            let next = index + 1
            guard next < entries.count,
                  index < ends.count,
                  next < enterAts.count,
                  index < overlaps.count else { return nil }
            if interludeAfterSet.contains(index) {
                return min(enterAts[next], ReChordSafeMath.saturatingAdd(ends[index], gapExitDelayMs))
            }
            if overlaps[index] {
                return ReChordSafeMath.saturatingAdd(ends[index], 150)
            }
            let lo = enterAts[next]
            let hi = max(lo, entries[next].line.timeMs)
            return min(hi, max(lo, ReChordSafeMath.saturatingSubtract(ends[index], 100)))
        }
    }

    public static func lastAtOrBefore(_ times: [Int64], at t: Int64) -> Int {
        var lo = 0
        var hi = times.count - 1
        var found = -1
        while lo <= hi {
            let mid = (lo + hi) >> 1
            if times[mid] <= t {
                found = mid
                lo = mid + 1
            } else {
                hi = mid - 1
            }
        }
        return found
    }

    public static func wordEnterProgress(order: Int, timeMs: Int64, enterAt: Int64, reduceMotion: Bool) -> Double {
        if reduceMotion { return 1.0 }
        return easeOutCubic((Double(timeMs - enterAt) - Double(order) * enterStaggerMs) / enterDurationMs)
    }

    public static func wordExitProgress(order: Int, timeMs: Int64, exitAt: Int64?, reduceMotion: Bool) -> Double {
        guard let exitAt else { return 0.0 }
        if reduceMotion { return timeMs >= exitAt ? 1.0 : 0.0 }
        return smoothstep((Double(timeMs - exitAt) - Double(order) * exitStaggerMs) / exitDurationMs)
    }

    public static func wordGrowProgress(startMs: Int64, endMs: Int64, timeMs: Int64) -> Double {
        let span = max(520.0, Double(endMs - startMs) * 0.75)
        return smootherstep(Double(timeMs - startMs) / span)
    }
}
