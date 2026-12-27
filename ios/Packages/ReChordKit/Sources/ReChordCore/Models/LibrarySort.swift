// ReChordCore — Dynamic data-driven sorting engine for Library, Local Music, Downloads & Collections.
// Shows only fields that exist and vary in the current dataset while preserving any saved active sort,
// and labels name-based collections (Artists, Album Artists, Subscriptions, Genres, Folders) as "Name".
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation

/// Identifies the collection category being sorted so label wording matches Android parity.
public enum LibrarySortScope: String, Codable, Sendable, Hashable {
    case songs
    case albums
    case artists
    case albumArtists
    case subscriptions
    case genres
    case folders
    case downloads
    case likedSongs
    case collection

    /// Name-based collections MUST display "Name" instead of "Title".
    public var usesNameLabel: Bool {
        switch self {
        case .artists, .albumArtists, .subscriptions, .genres, .folders:
            return true
        case .songs, .albums, .downloads, .likedSongs, .collection:
            return false
        }
    }
}

/// Supported sort fields across songs, albums, artists, and folders.
public enum LibrarySortField: String, Codable, Sendable, CaseIterable, Identifiable, Hashable {
    case title
    case artist
    case album
    case duration
    case dateAdded
    case year
    case trackCount

    public var id: String { rawValue }

    /// Scope-aware display name ("Name" on Artists / Album Artists / Subscriptions / Genres / Folders).
    public func displayName(for scope: LibrarySortScope) -> String {
        switch self {
        case .title:
            return scope.usesNameLabel ? "Name" : "Title"
        case .artist:
            return "Artist"
        case .album:
            return "Album"
        case .duration:
            return "Duration"
        case .dateAdded:
            return "Date Added"
        case .year:
            return "Release Date"
        case .trackCount:
            return "Tracks"
        }
    }

    /// Sensible default direction when switching to this field.
    public var defaultDirection: LibrarySortDirection {
        switch self {
        case .dateAdded, .year, .trackCount:
            return .descending
        case .title, .artist, .album, .duration:
            return .ascending
        }
    }
}

public enum LibrarySortDirection: String, Codable, Sendable, Hashable {
    case ascending
    case descending

    public var toggled: LibrarySortDirection {
        self == .ascending ? .descending : .ascending
    }

    public var displayName: String {
        self == .ascending ? "Ascending" : "Descending"
    }
}

public struct LibrarySortOption: Codable, Sendable, Equatable, Hashable {
    public var field: LibrarySortField
    public var direction: LibrarySortDirection

    public init(field: LibrarySortField = .title, direction: LibrarySortDirection = .ascending) {
        self.field = field
        self.direction = direction
    }
}

/// Pure, allocation-light sorting and dynamic field discovery helpers.
public enum LibrarySortEngine {
    /// Normalizes a title/name for alphabetical sorting, honoring `LocalIgnoreArticlesMode`.
    public static func sortKey(_ raw: String, ignoreArticles: LocalIgnoreArticlesMode) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let lower = trimmed.lowercased()
        switch ignoreArticles {
        case .none:
            return trimmed
        case .the:
            if lower.hasPrefix("the ") && trimmed.count > 4 {
                return String(trimmed.dropFirst(4))
            }
            return trimmed
        case .common:
            if lower.hasPrefix("the ") && trimmed.count > 4 {
                return String(trimmed.dropFirst(4))
            }
            if lower.hasPrefix("an ") && trimmed.count > 3 {
                return String(trimmed.dropFirst(3))
            }
            if lower.hasPrefix("a ") && trimmed.count > 2 {
                return String(trimmed.dropFirst(2))
            }
            return trimmed
        }
    }

    /// Returns only the song sort fields that exist and vary across `songs`, always preserving `activeField`.
    public static func availableSongFields(
        for songs: [Song],
        activeField: LibrarySortField
    ) -> [LibrarySortField] {
        var titles = Set<String>()
        var artists = Set<String>()
        var albums = Set<String>()
        var durations = Set<Int>()
        var dates = Set<Int64>()
        var releaseDates = Set<Int>()

        for song in songs {
            let t = song.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !t.isEmpty { titles.insert(t) }

            let a = song.artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !a.isEmpty { artists.insert(a) }

            if let alb = song.albumName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !alb.isEmpty {
                albums.insert(alb)
            }
            if let dur = song.durationSeconds, dur.isFinite, dur > 0 {
                durations.insert(ReChordSafeMath.safeRoundedInt(dur, min: 0, max: 86_400 * 7))
            }
            if let added = song.dateAdded {
                dates.insert(ReChordSafeMath.safeRoundedInt64(added.timeIntervalSince1970))
            }
            if let releaseKey = song.normalizedReleaseDateKey {
                releaseDates.insert(releaseKey)
            }
        }

        var fields: [LibrarySortField] = []
        if titles.count >= 2 { fields.append(.title) }
        if artists.count >= 2 { fields.append(.artist) }
        if albums.count >= 2 { fields.append(.album) }
        if durations.count >= 2 { fields.append(.duration) }
        if dates.count >= 2 { fields.append(.dateAdded) }
        if releaseDates.count >= 2 { fields.append(.year) }

        if !fields.contains(activeField) {
            fields.insert(activeField, at: 0)
        }
        return fields
    }

    /// Returns only the collection sort fields (Albums, Artists, Folders) that exist and vary,
    /// always preserving `activeField`.
    public static func availableCollectionFields(
        names: [String],
        artists: [String] = [],
        years: [Int] = [],
        trackCounts: [Int] = [],
        activeField: LibrarySortField
    ) -> [LibrarySortField] {
        let distinctNames = Set(names.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty })
        let distinctArtists = Set(artists.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty })
        let distinctYears = Set(years.filter { $0 > 0 })
        let distinctCounts = Set(trackCounts.filter { $0 > 0 })

        var fields: [LibrarySortField] = []
        if distinctNames.count >= 2 { fields.append(.title) }
        if distinctArtists.count >= 2 { fields.append(.artist) }
        if distinctYears.count >= 2 { fields.append(.year) }
        if distinctCounts.count >= 2 { fields.append(.trackCount) }

        if !fields.contains(activeField) {
            fields.insert(activeField, at: 0)
        }
        return fields
    }

    /// Sorts songs cleanly using precomputed normalized keys (avoiding repeated work inside the comparator).
    public static func sortSongs(
        _ songs: [Song],
        by option: LibrarySortOption,
        ignoreArticles: LocalIgnoreArticlesMode = .none
    ) -> [Song] {
        guard songs.count > 1 else { return songs }
        let keyed = songs.enumerated().map { index, song in
            (
                index: index,
                song: song,
                titleKey: sortKey(song.title, ignoreArticles: ignoreArticles),
                artistKey: sortKey(song.artist, ignoreArticles: ignoreArticles),
                albumKey: sortKey(song.albumName ?? "", ignoreArticles: ignoreArticles),
                releaseDateKey: song.normalizedReleaseDateKey
            )
        }
        let ascending = option.direction == .ascending
        return keyed.sorted { lhs, rhs in
            let cmp: ComparisonResult
            switch option.field {
            case .title, .trackCount:
                cmp = lhs.titleKey.localizedCaseInsensitiveCompare(rhs.titleKey)
            case .artist:
                let a = lhs.artistKey.localizedCaseInsensitiveCompare(rhs.artistKey)
                cmp = a != .orderedSame ? a : lhs.titleKey.localizedCaseInsensitiveCompare(rhs.titleKey)
            case .album:
                let a = lhs.albumKey.localizedCaseInsensitiveCompare(rhs.albumKey)
                cmp = a != .orderedSame ? a : lhs.titleKey.localizedCaseInsensitiveCompare(rhs.titleKey)
            case .duration:
                let ld: Double = if let d = lhs.song.durationSeconds, d.isFinite { d } else { 0 }
                let rd: Double = if let d = rhs.song.durationSeconds, d.isFinite { d } else { 0 }
                cmp = ld == rd ? .orderedSame : (ld < rd ? .orderedAscending : .orderedDescending)
            case .dateAdded:
                let ld = lhs.song.dateAdded ?? .distantPast
                let rd = rhs.song.dateAdded ?? .distantPast
                cmp = ld == rd ? .orderedSame : (ld < rd ? .orderedAscending : .orderedDescending)
            case .year:
                // Missing release dates always sort last regardless of direction.
                let ly = lhs.releaseDateKey ?? (ascending ? Int.max : Int.min)
                let ry = rhs.releaseDateKey ?? (ascending ? Int.max : Int.min)
                cmp = ly == ry ? .orderedSame : (ly < ry ? .orderedAscending : .orderedDescending)
            }
            if cmp == .orderedSame {
                return lhs.index < rhs.index
            }
            return ascending ? (cmp == .orderedAscending) : (cmp == .orderedDescending)
        }.map(\.song)
    }

    /// Compares two strings using article-stripped keys and direction.
    public static func compareStrings(
        _ lhs: String,
        _ rhs: String,
        ignoreArticles: LocalIgnoreArticlesMode,
        direction: LibrarySortDirection
    ) -> Bool {
        let lk = sortKey(lhs, ignoreArticles: ignoreArticles)
        let rk = sortKey(rhs, ignoreArticles: ignoreArticles)
        let cmp = lk.localizedCaseInsensitiveCompare(rk)
        return direction == .ascending ? (cmp == .orderedAscending) : (cmp == .orderedDescending)
    }
}

/// Pure helper for parsing and formatting playlist track counts & dynamic playlist header summaries.
public enum PlaylistTrackCountParser {
    private static let latinUnitPattern =
        #"(?:songs?|tracks?|videos?|items?|episodes?|titles?|canciones|canci[oó]n|t[ií]tulos?|pistas?|titres?|morceaux?|chansons?|m[uú]sicas?|faixas?|bran[oi]|canzon[ei]|lieder|lied|titel|lagu|b[aà]i|şark[ıi]|utw[oó]r(?:y|[oó]w)?|трек(?:а|ов)?|пес(?:ня|ни|ен))"#
    private static let scriptUnitPattern = #"(?:曲|首|곡|เพลง|שירים|שיר|गाने|गाना)"#

    /// Matches a number (optionally grouped with commas, optional decimal + K/M suffix, optional `+`)
    /// immediately followed by a localized song/track unit word with word boundaries so words like
    /// `"Soundtrack"` or `"Untitled"` and standalone release years like `"2024"` never falsely match.
    private static let countRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?:^|[^\p{L}\p{N}])(\d{1,3}(?:,\d{3})+|\d+(?:\.\d+)?)\s*([kKmM])?\+?\s*(?:(?:"# + latinUnitPattern + #"(?![\p{L}]))|"# + scriptUnitPattern + #")"#,
        options: [.caseInsensitive]
    )

    /// Extracts a numeric track count from a YouTube Music playlist subtitle such as
    /// `"42 songs"`, `"100+ tracks"`, `"1,234 songs"`, `"3.5K songs"`, or `"Playlist · 18 songs"`,
    /// ignoring standalone release years (e.g. `"2024"`, `"2024 Soundtrack"`, `"Untitled 2024"`).
    public static func parseCount(from subtitle: String) -> Int? {
        let trimmed = subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let segments = trimmed.components(separatedBy: CharacterSet(charactersIn: "•·|"))
        for segment in segments {
            let clean = segment.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { continue }
            if let value = parseCountSegment(clean) {
                return value
            }
        }
        return nil
    }

    private static func parseCountSegment(_ segment: String) -> Int? {
        guard let regex = countRegex else { return nil }
        let nsRange = NSRange(segment.startIndex..<segment.endIndex, in: segment)
        guard let match = regex.firstMatch(in: segment, options: [], range: nsRange),
              let numRange = Range(match.range(at: 1), in: segment) else {
            return nil
        }
        let rawNum = String(segment[numRange]).replacingOccurrences(of: ",", with: "")
        let suffix: String? = if match.range(at: 2).location != NSNotFound,
                                 let suffixRange = Range(match.range(at: 2), in: segment) {
            String(segment[suffixRange]).uppercased()
        } else {
            nil
        }
        if let suffix {
            guard let base = Double(rawNum), base.isFinite, base >= 0 else { return nil }
            let multiplier: Double = suffix == "M" ? 1_000_000 : 1_000
            let scaled = (base * multiplier).rounded()
            guard scaled.isFinite, scaled >= 0, scaled <= Double(Int.max) else { return nil }
            return Int(scaled)
        }
        guard !rawNum.contains("."), let parsed = Int(rawNum), parsed >= 0 else { return nil }
        return parsed
    }

    /// Formats a playlist shelf subtitle track count (e.g. `"1 song"`, `"42 songs"`, `"100+ songs"`).
    public static func formatShelfTrackCount(count: Int, hasMore: Bool = false) -> String {
        let safeCount = max(0, count)
        if hasMore {
            return "\(safeCount)+ songs"
        }
        return safeCount == 1 ? "1 song" : "\(safeCount) songs"
    }

    /// Formats a dynamic playlist detail header subtitle (e.g. `"Playlist · 42 tracks · 2h 18m"`).
    public static func formatPlaylistSubtitle(
        trackCount: Int,
        hasMore: Bool = false,
        totalDurationSeconds: Double = 0,
        prefix: String? = "Playlist"
    ) -> String {
        let safeCount = max(0, trackCount)
        let countText: String
        if hasMore {
            countText = "\(safeCount)+ tracks"
        } else {
            countText = safeCount == 1 ? "1 track" : "\(safeCount) tracks"
        }

        var parts: [String] = []
        if let prefix, !prefix.isEmpty {
            parts.append(prefix)
        }
        parts.append(countText)

        if totalDurationSeconds.isFinite && totalDurationSeconds >= 60 {
            let totalMinutes = Int((totalDurationSeconds / 60.0).rounded())
            let hours = totalMinutes / 60
            let minutes = totalMinutes % 60
            if hours > 0 {
                parts.append(minutes > 0 ? "\(hours)h \(minutes)m" : "\(hours)h")
            } else if minutes > 0 {
                parts.append("\(minutes)m")
            }
        }

        return parts.joined(separator: " · ")
    }
}
