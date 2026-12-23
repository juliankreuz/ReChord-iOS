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
            return "Year"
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
        var years = Set<Int>()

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
            if let year = song.year, year > 0 {
                years.insert(year)
            }
        }

        var fields: [LibrarySortField] = []
        if titles.count >= 2 { fields.append(.title) }
        if artists.count >= 2 { fields.append(.artist) }
        if albums.count >= 2 { fields.append(.album) }
        if durations.count >= 2 { fields.append(.duration) }
        if dates.count >= 2 { fields.append(.dateAdded) }
        if years.count >= 2 { fields.append(.year) }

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
                albumKey: sortKey(song.albumName ?? "", ignoreArticles: ignoreArticles)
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
                let ly = lhs.song.year ?? 0
                let ry = rhs.song.year ?? 0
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
