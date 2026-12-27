// ReChordCore — Canonical ISO release-date parser and chronological sort key helpers.
// Supports YYYY-MM-DD, YYYY-MM, YYYY, compact YYYYMMDD, ID3v2.3 TYER+TDAT, and timestamps.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation

public enum ReleaseDateParser: Sendable {
    private static let minYear = 1000
    private static let maxYear = 2999

    /// Parses a raw metadata date string into a canonical ISO string:
    /// `"YYYY-MM-DD"`, `"YYYY-MM"`, or `"YYYY"`. Returns `nil` when invalid or absent.
    public static func parseReleaseDate(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 4 else { return nil }

        // 1. Separated YYYY[-/.]MM([-/.]DD)? (including ISO timestamps like 2024-05-17T00:00:00Z).
        if let separated = parseSeparated(trimmed) {
            return separated
        }

        // 2. Compact 8-digit YYYYMMDD (optionally followed by non-digit separator/timestamp).
        if let compact = parseCompactYYYYMMDD(trimmed) {
            return compact
        }

        // 3. Fallback: leading or embedded valid 4-digit year.
        if let year = parseYear(trimmed) {
            return String(format: "%04d", year)
        }
        return nil
    }

    /// Extracts a valid 4-digit release year (`1000...2999`) from a raw metadata string.
    public static func parseYear(_ raw: String?) -> Int? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 4 else { return nil }

        // Fast path: starts with 4 ASCII digits.
        let bytes = Array(trimmed.utf8)
        if bytes.count >= 4,
           isDigit(bytes[0]), isDigit(bytes[1]), isDigit(bytes[2]), isDigit(bytes[3]) {
            let y = digit(bytes[0]) * 1000 + digit(bytes[1]) * 100 + digit(bytes[2]) * 10 + digit(bytes[3])
            if (minYear...maxYear).contains(y) {
                return y
            }
        }

        // Secondary path: scan for standalone 4-digit year token (e.g. "May 17, 2024" or "Album • 2024").
        var idx = 0
        while idx + 4 <= bytes.count {
            if isDigit(bytes[idx]), isDigit(bytes[idx + 1]), isDigit(bytes[idx + 2]), isDigit(bytes[idx + 3]) {
                let prevIsDigit = idx > 0 && isDigit(bytes[idx - 1])
                let nextIsDigit = (idx + 4 < bytes.count) && isDigit(bytes[idx + 4])
                if !prevIsDigit && !nextIsDigit {
                    let y = digit(bytes[idx]) * 1000
                        + digit(bytes[idx + 1]) * 100
                        + digit(bytes[idx + 2]) * 10
                        + digit(bytes[idx + 3])
                    if (1800...2100).contains(y) {
                        return y
                    }
                }
                idx += 4
                continue
            }
            idx += 1
        }
        return nil
    }

    /// Combines ID3v2.3/v2.4 frames (`TDRC`/`TDRL`, `TYER`, `TDAT` (`DDMM`)) into the most specific
    /// canonical ISO release date available.
    public static func resolveID3ReleaseDate(
        year: Int? = nil,
        primary: String? = nil,
        fallback: String? = nil,
        tdat: String? = nil
    ) -> String? {
        var best = preferMoreSpecific(parseReleaseDate(primary), parseReleaseDate(fallback))

        // ID3v2.3 TDAT stores "DDMM" (day then month) paired with TYER (year).
        let effectiveYear = year
            ?? best.flatMap { parseYear($0) }
            ?? parseYear(primary)
            ?? parseYear(fallback)

        if let effectiveYear,
           (minYear...maxYear).contains(effectiveYear),
           let tdatRaw = tdat?.trimmingCharacters(in: .whitespacesAndNewlines) {
            let digits = tdatRaw.utf8.filter(isDigit)
            if digits.count == 4 {
                let d = digit(digits[0]) * 10 + digit(digits[1])
                let m = digit(digits[2]) * 10 + digit(digits[3])
                if isValidDate(year: effectiveYear, month: m, day: d) {
                    let combined = String(format: "%04d-%02d-%02d", effectiveYear, m, d)
                    best = preferMoreSpecific(best, combined)
                }
            }
        }

        if best == nil, let effectiveYear, (minYear...maxYear).contains(effectiveYear) {
            best = String(format: "%04d", effectiveYear)
        }
        return best
    }

    /// Returns whichever valid canonical release date is more specific (`YYYY-MM-DD` > `YYYY-MM` > `YYYY`).
    public static func preferMoreSpecific(_ current: String?, _ candidate: String?) -> String? {
        let a = parseReleaseDate(current)
        let b = parseReleaseDate(candidate)
        switch (a, b) {
        case (nil, nil): return nil
        case (let x?, nil): return x
        case (nil, let y?): return y
        case (let x?, let y?):
            return y.count > x.count ? y : x
        }
    }

    /// Returns a comparable integer sort key (`YYYYMMDD`) for chronological release-date sorting:
    /// - `"YYYY-MM-DD"` → `YYYYMMDD` (e.g. `20240517`)
    /// - `"YYYY-MM"` → `YYYYMM00` (e.g. `20240500`)
    /// - `"YYYY"` or `year` fallback → `YYYY0000` (e.g. `20240000`)
    /// - Missing/invalid → `nil` (sorts last in both directions).
    public static func normalizedKey(releaseDate: String?, year: Int?) -> Int? {
        if let parsed = parseReleaseDate(releaseDate) {
            let parts = parsed.split(separator: "-")
            if let y = parts.first.flatMap({ Int($0) }), (minYear...maxYear).contains(y) {
                let m = parts.count > 1 ? (Int(parts[1]).flatMap { (1...12).contains($0) ? $0 : nil } ?? 0) : 0
                let d = parts.count > 2 ? (Int(parts[2]).flatMap { (1...31).contains($0) ? $0 : nil } ?? 0) : 0
                return y * 10_000 + m * 100 + d
            }
        }
        if let year, (minYear...maxYear).contains(year) {
            return year * 10_000
        }
        return nil
    }

    // MARK: - Private Parsing Helpers

    private static func parseSeparated(_ s: String) -> String? {
        let bytes = Array(s.utf8)
        guard bytes.count >= 6 else { return nil }
        guard isDigit(bytes[0]), isDigit(bytes[1]), isDigit(bytes[2]), isDigit(bytes[3]) else { return nil }
        let sep1 = bytes[4]
        guard isDateSeparator(sep1) else { return nil }

        let year = digit(bytes[0]) * 1000 + digit(bytes[1]) * 100 + digit(bytes[2]) * 10 + digit(bytes[3])
        guard (minYear...maxYear).contains(year) else { return nil }

        // Parse 1- or 2-digit month
        var pos = 5
        guard pos < bytes.count, isDigit(bytes[pos]) else { return nil }
        var month = digit(bytes[pos])
        pos += 1
        if pos < bytes.count, isDigit(bytes[pos]) {
            month = month * 10 + digit(bytes[pos])
            pos += 1
        }
        guard (1...12).contains(month) else { return nil }

        // Optional day component
        if pos < bytes.count, isDateSeparator(bytes[pos]) {
            pos += 1
            if pos < bytes.count, isDigit(bytes[pos]) {
                var day = digit(bytes[pos])
                pos += 1
                if pos < bytes.count, isDigit(bytes[pos]) {
                    day = day * 10 + digit(bytes[pos])
                    pos += 1
                }
                if isValidDate(year: year, month: month, day: day) {
                    // Reject trailing digits directly glued onto the day (e.g. 2024-05-179)
                    if pos >= bytes.count || !isDigit(bytes[pos]) {
                        return String(format: "%04d-%02d-%02d", year, month, day)
                    }
                }
            }
        }

        // If month ended cleanly (end of string or non-digit), return YYYY-MM
        if pos >= bytes.count || !isDigit(bytes[pos]) {
            return String(format: "%04d-%02d", year, month)
        }
        return nil
    }

    private static func parseCompactYYYYMMDD(_ s: String) -> String? {
        let bytes = Array(s.utf8)
        guard bytes.count >= 8 else { return nil }
        for i in 0..<8 where !isDigit(bytes[i]) { return nil }
        if bytes.count > 8 && isDigit(bytes[8]) { return nil }
        let year = digit(bytes[0]) * 1000 + digit(bytes[1]) * 100 + digit(bytes[2]) * 10 + digit(bytes[3])
        let month = digit(bytes[4]) * 10 + digit(bytes[5])
        let day = digit(bytes[6]) * 10 + digit(bytes[7])
        guard (minYear...maxYear).contains(year), isValidDate(year: year, month: month, day: day) else {
            return nil
        }
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    private static func isValidDate(year: Int, month: Int, day: Int) -> Bool {
        guard (1...12).contains(month), day >= 1 else { return false }
        let maxDay: Int
        switch month {
        case 1, 3, 5, 7, 8, 10, 12: maxDay = 31
        case 4, 6, 9, 11: maxDay = 30
        case 2:
            let isLeap = (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
            maxDay = isLeap ? 29 : 28
        default:
            return false
        }
        return day <= maxDay
    }

    private static func isDateSeparator(_ b: UInt8) -> Bool {
        b == 0x2D || b == 0x2F || b == 0x2E // '-', '/', '.'
    }

    private static func isDigit(_ b: UInt8) -> Bool {
        b >= 0x30 && b <= 0x39
    }

    private static func digit(_ b: UInt8) -> Int {
        Int(b - 0x30)
    }
}
