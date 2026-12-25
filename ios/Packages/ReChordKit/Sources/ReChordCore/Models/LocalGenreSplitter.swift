// ReChordCore — Pure, stateless splitter for local audio GENRE / TCON tags (v1.32.0 parity).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation

/// Pure, stateless splitter for local audio `GENRE` / `TCON` tags matching upstream `LocalGenreSplitter.kt`.
///
/// Splits on unambiguous multi-value delimiters (`\0`, `;`, `|`, `,`, `//`, and spaced ` / `)
/// while keeping tight slash-based compound genre names intact (e.g. `R&B/Soul`, `Hip-Hop/Rap`,
/// `Singer/Songwriter`, or any custom `A/B` tag).
public enum LocalGenreSplitter: Sendable {
    private static let trimEdgeCharacters = CharacterSet(charactersIn: ",;|/")
    private static let delimiterRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?:\x00|\s*;\s*|\s*\|\s*|\s*,\s*|\s*//\s*|\s+/\s+)"#,
        options: []
    )

    /// Splits `raw` into distinct genre display names, preserving first-seen order and casing.
    /// Returns an empty array for `nil`, blank, or delimiter-only input.
    public static func split(_ raw: String?) -> [String] {
        guard let raw else { return [] }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        // Fast path: single genre with no potential delimiter characters.
        let hasDelimiter = trimmed.contains { ch in
            ch == "," || ch == ";" || ch == "|" || ch == "/" || ch == "\u{0000}"
        }
        if !hasDelimiter {
            return [trimmed]
        }

        let parts = splitByDelimiters(trimmed)
        var result: [String] = []
        result.reserveCapacity(parts.count)
        var seenLower = Set<String>()
        seenLower.reserveCapacity(parts.count)

        for part in parts {
            let cleaned = part
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: trimEdgeCharacters)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { continue }
            let key = cleaned.lowercased()
            if seenLower.insert(key).inserted {
                result.append(cleaned)
            }
        }
        return result
    }

    /// Splits a string on `(?:\u0000|\s*;\s*|\s*\|\s*|\s*,\s*|\s*//\s*|\s+/\s+)`.
    private static func splitByDelimiters(_ input: String) -> [String] {
        guard let regex = delimiterRegex else {
            return [input]
        }
        let ns = input as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        let matches = regex.matches(in: input, options: [], range: fullRange)
        if matches.isEmpty {
            return [input]
        }
        var segments: [String] = []
        segments.reserveCapacity(matches.count + 1)
        var cursor = 0
        for match in matches {
            let len = match.range.location - cursor
            if len >= 0 {
                segments.append(ns.substring(with: NSRange(location: cursor, length: len)))
            }
            cursor = match.range.location + match.range.length
        }
        if cursor <= ns.length {
            segments.append(ns.substring(from: cursor))
        }
        return segments
    }
}
