// ReChordLibrary — .m3u / .m3u8 and .pls playlist file parsers.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation

public struct PlaylistEntry: Sendable, Equatable {
    public let location: String
    public let title: String?
    public let durationSeconds: Double?

    public init(location: String, title: String? = nil, durationSeconds: Double? = nil) {
        self.location = location
        self.title = title
        self.durationSeconds = durationSeconds
    }
}

public enum PlaylistParser {

    public static func parseM3U(_ content: String) -> [PlaylistEntry] {
        var entries: [PlaylistEntry] = []
        var pendingTitle: String?
        var pendingDuration: Double?

        for rawLine in content.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }

            if line.hasPrefix("#EXTINF:") {
                let body = String(line.dropFirst("#EXTINF:".count))
                if let comma = body.firstIndex(of: ",") {
                    let durStr = String(body[..<comma]).trimmingCharacters(in: .whitespaces)
                    if let secs = Double(durStr), secs >= 0 {
                        pendingDuration = secs
                    }
                    let title = String(body[body.index(after: comma)...]).trimmingCharacters(in: .whitespaces)
                    pendingTitle = title.isEmpty ? nil : title
                }
                continue
            }
            if line.hasPrefix("#") { continue }

            entries.append(PlaylistEntry(
                location: line,
                title: pendingTitle,
                durationSeconds: pendingDuration
            ))
            pendingTitle = nil
            pendingDuration = nil
        }
        return entries
    }

    public static func parsePLS(_ content: String) -> [PlaylistEntry] {
        var files: [Int: String] = [:]
        var titles: [Int: String] = [:]
        var lengths: [Int: Double] = [:]

        for rawLine in content.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<eq]).trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            let lower = key.lowercased()

            if lower.hasPrefix("file"), let idx = Int(lower.dropFirst(4)) {
                files[idx] = value
            } else if lower.hasPrefix("title"), let idx = Int(lower.dropFirst(5)) {
                titles[idx] = value
            } else if lower.hasPrefix("length"), let idx = Int(lower.dropFirst(6)), let secs = Double(value), secs >= 0 {
                lengths[idx] = secs
            }
        }

        return files.keys.sorted().compactMap { idx in
            guard let loc = files[idx], !loc.isEmpty else { return nil }
            return PlaylistEntry(location: loc, title: titles[idx], durationSeconds: lengths[idx])
        }
    }
}
