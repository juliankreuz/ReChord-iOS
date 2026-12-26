// ReChordCore — Standard LRC, Enhanced (A2 word/syllable) LRC, and plain-text serializers.
// Exact 1:1 parity with shared/src/jvmSharedMain/kotlin/com/music/bitchord/data/lyrics/LrcWriter.kt
// and LocalLyricsSaver.kt pure formatting helpers.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation

/// Pure serializers and filename helpers for saving and embedding local lyrics.
public enum LyricsSerializer {
    public static let maxLyricsChars = 64_000
    public static let wordLyricsTagField = "RECHORD_LYRICS"
    private static let alignmentMarker = "<R>"

    /// Formats lines into standard `[mm:ss.xx]` LRC (or plain newline-separated text if unsynced).
    /// Always uses ASCII digits regardless of device locale.
    public static func toLrc(_ lines: [LyricLine]) -> String {
        guard !lines.isEmpty else { return "" }
        if !lines.contains(where: { $0.timeMs > 0 }) {
            return lines.map { flattened($0) }.joined(separator: "\n")
        }
        return lines
            .sorted { $0.timeMs < $1.timeMs }
            .map { stamp($0.timeMs) + flattened($0) }
            .joined(separator: "\n")
    }

    /// Formats word/syllable-synced lines using the A2 `<mm:ss.xx>` enhanced LRC extension.
    /// Returns an empty string when no line carries word timings.
    public static func toEnhancedLrc(_ lines: [LyricLine]) -> String {
        guard !lines.isEmpty else { return "" }
        let hasWordSync = lines.contains { $0.isWordSynced || ($0.background?.isWordSynced == true) }
        guard hasWordSync else { return "" }
        return lines
            .sorted { $0.timeMs < $1.timeMs }
            .map { stamp($0.timeMs) + enhancedBody($0) }
            .joined(separator: "\n")
    }

    /// Formats plain lyrics with timestamps stripped, capped to `maxChars`.
    public static func formatPlainText(_ lines: [LyricLine], maxChars: Int = maxLyricsChars) -> String {
        let limit = max(0, maxChars)
        let joined = lines
            .map { flattened($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        if joined.count <= limit { return joined }
        return String(joined.prefix(limit))
    }

    /// Formats synced `[mm:ss.xx]` LRC when lines contain non-blank text and timestamps; returns `nil` if unsynced or too large.
    public static func formatSyncedLrc(_ lines: [LyricLine], maxChars: Int = maxLyricsChars) -> String? {
        let limit = max(0, maxChars)
        let hasText = lines.contains { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let hasTimestamps = lines.contains { $0.timeMs > 0 }
        guard hasText, hasTimestamps else { return nil }
        let lrc = toLrc(lines)
        guard !lrc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, lrc.count <= limit else {
            return nil
        }
        return lrc
    }

    /// True when the song is a virtual `.cue` sheet slice sharing a single container audio file.
    public static func isCueVirtualSlice(_ song: Song) -> Bool {
        if song.isCueSplitTrack || song.cueStartSeconds != nil || song.cueEndSeconds != nil {
            return true
        }
        if let path = song.localURL?.absoluteString,
           path.range(of: "#cue:", options: .caseInsensitive) != nil {
            return true
        }
        return song.videoId.range(of: "#cue:", options: .caseInsensitive) != nil
    }

    /// Suggested sidecar filename (`<audio-basename>.<ext>`, or sanitized track title for CUE slices).
    public static func sidecarFilename(for song: Song, extension ext: String) -> String {
        let cleanExt = sanitizeFilenameComponent(ext).lowercased()
        let sanitizedTitle = sanitizeFilenameComponent(song.title)
        let base: String
        if isCueVirtualSlice(song) {
            base = sanitizedTitle.isEmpty ? "track" : sanitizedTitle
        } else if let localURL = song.localURL {
            let stem = sanitizeFilenameComponent(localURL.deletingPathExtension().lastPathComponent)
            if !stem.isEmpty {
                base = stem
            } else {
                base = sanitizedTitle.isEmpty ? "lyrics" : sanitizedTitle
            }
        } else {
            base = sanitizedTitle.isEmpty ? "lyrics" : sanitizedTitle
        }
        return cleanExt.isEmpty ? base : "\(base).\(cleanExt)"
    }

    private static func sanitizeFilenameComponent(_ raw: String) -> String {
        let forbidden = CharacterSet(charactersIn: "\\/:*?\"<>|").union(.controlCharacters)
        let replaced = raw.unicodeScalars.map { forbidden.contains($0) ? "_" : String($0) }.joined()
        let trimSet = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "."))
        return replaced.trimmingCharacters(in: trimSet)
    }

    private static func flattened(_ line: LyricLine) -> String {
        if let bg = line.background {
            return "\(line.text) \(bg.text)".trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return line.text
    }

    private static func enhancedBody(_ line: LyricLine) -> String {
        let runs = timedRuns(line)
        guard !runs.isEmpty else { return flattened(line) }
        var out = ""
        if line.alignment == .end {
            out += alignmentMarker
        }
        var previous = line.timeMs
        var hasSyllables = false
        for (index, word) in runs.enumerated() {
            if word.syllables.isEmpty {
                let start = max(word.startMs, previous)
                out += wordStamp(start) + word.text
                previous = start
            } else {
                hasSyllables = true
                let chars = Array(word.text)
                for syllable in word.syllables {
                    let lo = max(0, min(chars.count, syllable.startChar))
                    let hi = max(lo, min(chars.count, syllable.endChar))
                    let slice = String(chars[lo..<hi])
                    let start = max(syllable.startMs, previous)
                    out += wordStamp(start) + slice
                    previous = start
                }
            }
            if index != runs.count - 1 {
                out += " "
            }
        }
        if hasSyllables {
            out += " "
        }
        let closingMs = max(runs.map(\.endMs).max() ?? previous, previous)
        out += wordStamp(closingMs)
        return out
    }

    private static func timedRuns(_ line: LyricLine) -> [LyricWord] {
        guard line.isWordSynced || (line.background?.isWordSynced == true) else { return [] }
        var runs = line.words
        if runs.isEmpty {
            let trimmedLead = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedLead.isEmpty {
                runs.append(LyricWord(startMs: line.timeMs, endMs: line.endMs, text: line.text))
            }
        }
        if let bg = line.background {
            if !bg.words.isEmpty {
                runs.append(contentsOf: bg.words)
            } else if !bg.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                runs.append(LyricWord(startMs: bg.timeMs, endMs: bg.endMs, text: bg.text))
            }
        }
        return runs
    }

    private static func stamp(_ timeMs: Int64) -> String {
        "[\(clock(timeMs))]"
    }

    private static func wordStamp(_ timeMs: Int64) -> String {
        "<\(clock(timeMs))>"
    }

    private static func clock(_ timeMs: Int64) -> String {
        let total = max(0, timeMs)
        let minutes = total / 60_000
        let seconds = (total % 60_000) / 1_000
        let centiseconds = (total % 1_000) / 10
        let minStr = minutes < 10 ? "0\(minutes)" : "\(minutes)"
        let secStr = seconds < 10 ? "0\(seconds)" : "\(seconds)"
        let csStr = centiseconds < 10 ? "0\(centiseconds)" : "\(centiseconds)"
        return "\(minStr):\(secStr).\(csStr)"
    }
}
