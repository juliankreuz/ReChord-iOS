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

/// One secondary lyric track (romanization or translation) rendered beneath the primary line.
public struct LyricsSubTrack: Sendable, Equatable {
    public let lines: [LyricLine]
    public let alpha: Double
    public let isRomanization: Bool

    public init(lines: [LyricLine], alpha: Double, isRomanization: Bool) {
        self.lines = lines
        self.alpha = alpha
        self.isRomanization = isRomanization
    }
}

/// Resolved primary lyric track plus 0, 1, or 2 secondary sub-tracks (romanization + translation).
public struct ResolvedLyricsLines: Sendable, Equatable {
    public let primary: [LyricLine]
    public let subTracks: [LyricsSubTrack]

    public init(primary: [LyricLine], subTracks: [LyricsSubTrack]) {
        self.primary = primary
        self.subTracks = subTracks
    }
}

/// Resolves primary and secondary lyric tracks for Full Lyrics, Poster, and Share Cards.
/// Matches Android `resolveLyricsLines(original, romanized, translated, swap)`.
public enum LyricsLineResolver {
    public static func textDiffers(_ lhs: String, _ rhs: String) -> Bool {
        let a = lhs.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = rhs.trimmingCharacters(in: .whitespacesAndNewlines)
        return a.caseInsensitiveCompare(b) != .orderedSame
    }

    public static func resolve(
        original: [LyricLine],
        activeSecondary: [LyricLine]?,
        swap: Bool
    ) -> (primary: [LyricLine], subLines: [LyricLine]?) {
        guard let activeSecondary, !activeSecondary.isEmpty else { return (original, nil) }
        return swap ? (activeSecondary, original) : (original, activeSecondary)
    }

    /// Resolves up to 3 stacked tracks (primary + up to 2 sub-tracks) matching Android `v1.32.5`.
    public static func resolveMulti(
        original: [LyricLine],
        romanized: [LyricLine]?,
        translated: [LyricLine]?,
        swap: Bool
    ) -> ResolvedLyricsLines {
        let rom = romanized?.isEmpty == false ? romanized : nil
        let trans = translated?.isEmpty == false ? translated : nil
        if let rom, let trans {
            if swap {
                return ResolvedLyricsLines(
                    primary: trans,
                    subTracks: [
                        LyricsSubTrack(lines: original, alpha: 0.74, isRomanization: false),
                        LyricsSubTrack(lines: rom, alpha: 0.62, isRomanization: true),
                    ]
                )
            }
            return ResolvedLyricsLines(
                primary: original,
                subTracks: [
                    LyricsSubTrack(lines: rom, alpha: 0.74, isRomanization: true),
                    LyricsSubTrack(lines: trans, alpha: 0.56, isRomanization: false),
                ]
            )
        }
        if let trans {
            if swap {
                return ResolvedLyricsLines(
                    primary: trans,
                    subTracks: [LyricsSubTrack(lines: original, alpha: 0.56, isRomanization: false)]
                )
            }
            return ResolvedLyricsLines(
                primary: original,
                subTracks: [LyricsSubTrack(lines: trans, alpha: 0.56, isRomanization: false)]
            )
        }
        if let rom {
            if swap {
                return ResolvedLyricsLines(
                    primary: rom,
                    subTracks: [LyricsSubTrack(lines: original, alpha: 0.74, isRomanization: false)]
                )
            }
            return ResolvedLyricsLines(
                primary: original,
                subTracks: [LyricsSubTrack(lines: rom, alpha: 0.74, isRomanization: true)]
            )
        }
        return ResolvedLyricsLines(primary: original, subTracks: [])
    }
}

public enum LyricsProviderKind: String, CaseIterable, Identifiable, Sendable, Codable {
    case auto
    case localLrc
    case embedded
    case betterLyrics
    case lyricsPlus
    case simpMusic
    case lrcLib

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: return "Auto (Best)"
        case .localLrc: return "Local .lrc"
        case .embedded: return "Embedded"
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
