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

        let lines = content.components(separatedBy: .newlines)
        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }

            let upper = line.uppercased()
            if upper.hasPrefix("REM DATE ") {
                let rawYear = line.dropFirst("REM DATE ".count).trimmingCharacters(in: .whitespaces)
                if let parsed = Int(rawYear.prefix(4)) {
                    year = parsed
                }
            } else if upper.hasPrefix("FILE ") {
                if let name = extractQuotedOrFirstToken(from: String(line.dropFirst(5))) {
                    currentFile = name
                }
            } else if upper.hasPrefix("TRACK ") {
                let parts = line.split(separator: " ", omittingEmptySubsequences: true)
                if parts.count >= 3, parts[2].uppercased() == "AUDIO", let num = Int(parts[1]), let file = currentFile {
                    tracks.append(RawTrack(number: num, title: nil, performer: nil, file: file, index01: nil))
                    activeTrackIndex = tracks.count - 1
                } else {
                    activeTrackIndex = nil
                }
            } else if upper.hasPrefix("TITLE ") {
                let value = extractQuotedOrRemainder(from: String(line.dropFirst(6)))
                if let idx = activeTrackIndex {
                    tracks[idx].title = value
                } else {
                    albumTitle = value
                }
            } else if upper.hasPrefix("PERFORMER ") {
                let value = extractQuotedOrRemainder(from: String(line.dropFirst(10)))
                if let idx = activeTrackIndex {
                    tracks[idx].performer = value
                } else {
                    albumPerformer = value
                }
            } else if upper.hasPrefix("INDEX 01 "), let idx = activeTrackIndex {
                let ts = String(line.dropFirst("INDEX 01 ".count)).trimmingCharacters(in: .whitespaces)
                if let seconds = parseCueTimestamp(ts) {
                    tracks[idx].index01 = seconds
                }
            }
        }

        var entries: [CueTrackEntry] = []
        entries.reserveCapacity(tracks.count)
        for i in tracks.indices {
            guard let start = tracks[i].index01 else { continue }
            var end: Double? = nil
            if i + 1 < tracks.count && tracks[i + 1].file == tracks[i].file {
                end = tracks[i + 1].index01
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
        let parts = timestamp.split(separator: ":")
        guard parts.count == 3,
              let minutes = Double(parts[0]),
              let seconds = Double(parts[1]),
              let frames = Double(parts[2]),
              minutes >= 0, seconds >= 0, frames >= 0, frames < 75 else {
            return nil
        }
        return minutes * 60.0 + seconds + (frames / 75.0)
    }

    private static func extractQuotedOrFirstToken(from input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("\"") {
            let dropped = trimmed.dropFirst()
            if let endQuote = dropped.firstIndex(of: "\"") {
                return String(dropped[..<endQuote])
            }
        }
        return trimmed.split(separator: " ").first.map(String.init)
    }

    private static func extractQuotedOrRemainder(from input: String) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("\""), trimmed.hasSuffix("\""), trimmed.count >= 2 {
            return String(trimmed.dropFirst().dropLast())
        }
        return trimmed
    }
}
