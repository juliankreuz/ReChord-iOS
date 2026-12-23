// ReChordLibrary — .cue sheet parser for splitting lossless album images (FLAC/WAV/AIFF) into tracks.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import ReChordCore

public struct CueTrackEntry: Sendable, Equatable {
    public let trackNumber: Int
    public let title: String
    public let performer: String?
    public let fileName: String
    public let startSeconds: Double
    public let endSeconds: Double?

    public init(
        trackNumber: Int,
        title: String,
        performer: String?,
        fileName: String,
        startSeconds: Double,
        endSeconds: Double?
    ) {
        self.trackNumber = trackNumber
        self.title = title
        self.performer = performer
        self.fileName = fileName
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
    }
}

public struct CueSheet: Sendable, Equatable {
    public let albumTitle: String?
    public let albumPerformer: String?
    public let year: Int?
    public let tracks: [CueTrackEntry]
}

/// Pure parser for standard CUE sheets (`INDEX 01 MM:SS:FF` at 75 CD frames/sec).
public enum CueSheetParser {
    public static func parse(_ content: String) -> CueSheet {
        var albumTitle: String?
        var albumPerformer: String?
        var year: Int?
        var currentFile: String?

        struct RawTrack {
            let number: Int
            var title: String?
            var performer: String?
            let file: String
            var index01: Double?
        }

        var tracks: [RawTrack] = []
        var activeTrackIndex: Int?

        // Strip leading UTF-8 BOM (`\u{FEFF}`) so line 1 commands (`REM`, `FILE`, `PERFORMER`) parse cleanly.
        let cleaned = content.hasPrefix("\u{FEFF}") ? String(content.dropFirst()) : content
        let lines = cleaned.components(separatedBy: .newlines)
        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }

            let tokens = splitCommandTokens(line)
            guard let cmd = tokens.first?.uppercased() else { continue }

            if cmd == "REM", tokens.count >= 3, tokens[1].uppercased() == "DATE" {
                let rawYear = extractQuotedOrRemainder(from: remainderAfterTwoKeywords(line))
                let digits = rawYear.prefix(4)
                if digits.count == 4, let parsed = Int(digits), (1000...2999).contains(parsed) {
                    year = parsed
                }
            } else if cmd == "FILE" {
                let rest = remainderAfterFirstKeyword(line)
                if let name = extractQuotedOrFirstToken(from: rest), !name.isEmpty {
                    currentFile = name
                }
            } else if cmd == "TRACK" {
                if tokens.count >= 3, tokens[2].uppercased() == "AUDIO", let num = Int(tokens[1]), let file = currentFile {
                    tracks.append(RawTrack(number: num, title: nil, performer: nil, file: file, index01: nil))
                    activeTrackIndex = tracks.count - 1
                } else {
                    activeTrackIndex = nil
                }
            } else if cmd == "TITLE" {
                let value = extractQuotedOrRemainder(from: remainderAfterFirstKeyword(line))
                if let idx = activeTrackIndex {
                    tracks[idx].title = value
                } else {
                    albumTitle = value
                }
            } else if cmd == "PERFORMER" {
                let value = extractQuotedOrRemainder(from: remainderAfterFirstKeyword(line))
                if let idx = activeTrackIndex {
                    tracks[idx].performer = value
                } else {
                    albumPerformer = value
                }
            } else if cmd == "INDEX", tokens.count >= 3, tokens[1] == "01", let idx = activeTrackIndex {
                if let seconds = parseCueTimestamp(tokens[2]) {
                    tracks[idx].index01 = seconds
                }
            }
        }

        var entries: [CueTrackEntry] = []
        entries.reserveCapacity(tracks.count)
        for i in tracks.indices {
            guard let start = tracks[i].index01 else { continue }
            var end: Double? = nil
            if i + 1 < tracks.count && tracks[i + 1].file == tracks[i].file,
               let nextStart = tracks[i + 1].index01,
               nextStart >= start {
                end = nextStart
            }
            entries.append(CueTrackEntry(
                trackNumber: tracks[i].number,
                title: tracks[i].title ?? "Track \(tracks[i].number)",
                performer: tracks[i].performer ?? albumPerformer,
                fileName: tracks[i].file,
                startSeconds: start,
                endSeconds: end
            ))
        }

        return CueSheet(
            albumTitle: albumTitle,
            albumPerformer: albumPerformer,
            year: year,
            tracks: entries
        )
    }

    /// Parses `MM:SS:FF` where `FF` is CD frames (1/75th of a second).
    public static func parseCueTimestamp(_ timestamp: String) -> Double? {
        let parts = timestamp.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":")
        guard parts.count == 3,
              let minutes = Double(parts[0]),
              let seconds = Double(parts[1]),
              let frames = Double(parts[2]),
              minutes.isFinite, seconds.isFinite, frames.isFinite,
              minutes >= 0, seconds >= 0, seconds < 60, frames >= 0, frames < 75 else {
            return nil
        }
        let total = minutes * 60.0 + seconds + (frames / 75.0)
        return (total.isFinite && total <= 86_400.0 * 7) ? total : nil
    }

    private static func splitCommandTokens(_ line: String) -> [String] {
        line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
    }

    private static func remainderAfterFirstKeyword(_ line: String) -> String {
        guard let ws = line.firstIndex(where: { $0 == " " || $0 == "\t" }) else { return "" }
        return String(line[ws...]).trimmingCharacters(in: .whitespaces)
    }

    private static func remainderAfterTwoKeywords(_ line: String) -> String {
        let afterFirst = remainderAfterFirstKeyword(line)
        return remainderAfterFirstKeyword(afterFirst)
    }

    private static func extractQuotedOrFirstToken(from input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("\"") {
            let dropped = trimmed.dropFirst()
            if let endQuote = dropped.firstIndex(of: "\"") {
                return String(dropped[..<endQuote])
            }
        }
        return trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" }).first.map(String.init)
    }

    private static func extractQuotedOrRemainder(from input: String) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("\""), trimmed.hasSuffix("\""), trimmed.count >= 2 {
            return String(trimmed.dropFirst().dropLast())
        }
        return trimmed
    }
}
