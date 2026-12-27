// ReChordCore — Full Android 1:1 per-category Local Music sorting (26 sort orders),
// dynamic metadata filtering, playtime formatting, and diacritic-folded multi-token search.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation

/// All 26 Local Music sort orders matching Android `LocalMusicSort` and `LocalFolderTab.sortOptions`.
public enum LocalMusicSort: String, Codable, Sendable, CaseIterable, Identifiable, Hashable {
    case titleAsc = "TITLE_ASC"
    case titleDesc = "TITLE_DESC"
    case artistAsc = "ARTIST_ASC"
    case artistDesc = "ARTIST_DESC"
    case albumAsc = "ALBUM_ASC"
    case albumDesc = "ALBUM_DESC"
    case genreAsc = "GENRE_ASC"
    case genreDesc = "GENRE_DESC"
    case yearDesc = "YEAR_DESC"
    case yearAsc = "YEAR_ASC"
    case dateAdded = "DATE_ADDED"
    case dateAddedOldest = "DATE_ADDED_OLDEST"
    case dateModified = "DATE_MODIFIED"
    case dateModifiedOldest = "DATE_MODIFIED_OLDEST"
    case durationDesc = "DURATION_DESC"
    case durationAsc = "DURATION_ASC"
    case filenameAsc = "FILENAME_ASC"
    case filenameDesc = "FILENAME_DESC"
    case folderPathAsc = "FOLDER_PATH_ASC"
    case folderPathDesc = "FOLDER_PATH_DESC"
    case fileSizeDesc = "FILE_SIZE_DESC"
    case fileSizeAsc = "FILE_SIZE_ASC"
    case sampleRateDesc = "SAMPLE_RATE_DESC"
    case sampleRateAsc = "SAMPLE_RATE_ASC"
    case trackNumberAsc = "TRACK_NUMBER_ASC"
    case trackNumberDesc = "TRACK_NUMBER_DESC"
    case trackCountDesc = "TRACK_COUNT_DESC"
    case trackCountAsc = "TRACK_COUNT_ASC"

    public var id: String { rawValue }

    /// Converts legacy `LibrarySortOption` values into the equivalent `LocalMusicSort`.
    public static func fromLegacy(_ option: LibrarySortOption) -> LocalMusicSort {
        let asc = option.direction == .ascending
        switch option.field {
        case .title: return asc ? .titleAsc : .titleDesc
        case .artist: return asc ? .artistAsc : .artistDesc
        case .album: return asc ? .albumAsc : .albumDesc
        case .duration: return asc ? .durationAsc : .durationDesc
        case .dateAdded: return asc ? .dateAddedOldest : .dateAdded
        case .year: return asc ? .yearAsc : .yearDesc
        case .trackCount: return asc ? .trackCountAsc : .trackCountDesc
        }
    }

    public var isAscending: Bool {
        switch self {
        case .titleAsc, .artistAsc, .albumAsc, .genreAsc, .yearAsc,
             .dateAddedOldest, .dateModifiedOldest, .durationAsc,
             .filenameAsc, .folderPathAsc, .fileSizeAsc, .sampleRateAsc,
             .trackNumberAsc, .trackCountAsc:
            return true
        case .titleDesc, .artistDesc, .albumDesc, .genreDesc, .yearDesc,
             .dateAdded, .dateModified, .durationDesc,
             .filenameDesc, .folderPathDesc, .fileSizeDesc, .sampleRateDesc,
             .trackNumberDesc, .trackCountDesc:
            return false
        }
    }
}

/// Compact field-first sort specification matching Android `CompactLocalSortSpec`.
/// Tapping an inactive row selects `defaultOption`; tapping the active row flips Asc ↔ Desc.
public struct CompactLocalSortSpec: Sendable, Hashable, Identifiable {
    public let id: String
    public let localizationKey: String
    public let fallbackLabel: String
    public let ascending: LocalMusicSort
    public let descending: LocalMusicSort
    public let defaultOption: LocalMusicSort

    public init(
        id: String,
        localizationKey: String,
        fallbackLabel: String,
        ascending: LocalMusicSort,
        descending: LocalMusicSort,
        defaultOption: LocalMusicSort
    ) {
        self.id = id
        self.localizationKey = localizationKey
        self.fallbackLabel = fallbackLabel
        self.ascending = ascending
        self.descending = descending
        self.defaultOption = defaultOption
    }

    public func matches(_ sort: LocalMusicSort) -> Bool {
        sort == ascending || sort == descending
    }

    public func nextSort(from current: LocalMusicSort) -> LocalMusicSort {
        if current == ascending { return descending }
        if current == descending { return ascending }
        return defaultOption
    }
}

extension LocalMusicCategory {
    /// Whether the Title/Name sort field displays "Name" instead of "Title" (Android `NAME_LABELED_LOCAL_TABS`).
    public var usesNameSortLabel: Bool {
        switch self {
        case .artists, .albumArtists, .genres, .folders, .playlists:
            return true
        case .songs, .hiRes, .albums, .years, .recentlyAdded, .recentlyPlayed, .mostPlayed:
            return false
        }
    }

    /// Whether article stripping ("The", "A", "An") applies to alphabetical sorting on this category.
    public var allowsArticleStripping: Bool {
        switch self {
        case .songs, .hiRes, .recentlyAdded, .albums, .artists, .albumArtists:
            return true
        case .genres, .years, .folders, .playlists, .recentlyPlayed, .mostPlayed:
            return false
        }
    }

    /// Default sort order for each Local Music category (Android `LocalFolderState.sortFor`).
    public var defaultSort: LocalMusicSort {
        switch self {
        case .recentlyAdded:
            return .dateAdded
        case .years:
            return .yearDesc
        default:
            return .titleAsc
        }
    }

    /// Exact 1:1 Android `LocalFolderTab.sortOptions` per Local Music category.
    public var sortOptions: [LocalMusicSort] {
        switch self {
        case .songs, .hiRes:
            return [
                .titleAsc, .titleDesc,
                .artistAsc, .artistDesc,
                .albumAsc, .albumDesc,
                .genreAsc, .genreDesc,
                .yearDesc, .yearAsc,
                .dateAdded, .dateAddedOldest,
                .dateModified, .dateModifiedOldest,
                .durationDesc, .durationAsc,
                .filenameAsc, .filenameDesc,
                .folderPathAsc, .folderPathDesc,
                .fileSizeDesc, .fileSizeAsc,
                .sampleRateDesc, .sampleRateAsc,
                .trackNumberAsc, .trackNumberDesc,
            ]
        case .recentlyAdded:
            return [
                .dateAdded, .dateAddedOldest,
                .titleAsc, .titleDesc,
                .artistAsc, .artistDesc,
                .albumAsc, .albumDesc,
                .genreAsc, .genreDesc,
                .yearDesc, .yearAsc,
                .dateModified, .dateModifiedOldest,
                .durationDesc, .durationAsc,
                .filenameAsc, .filenameDesc,
                .folderPathAsc, .folderPathDesc,
                .fileSizeDesc, .fileSizeAsc,
                .sampleRateDesc, .sampleRateAsc,
                .trackNumberAsc, .trackNumberDesc,
            ]
        case .albums:
            return [
                .titleAsc, .titleDesc,
                .artistAsc, .artistDesc,
                .genreAsc, .genreDesc,
                .yearDesc, .yearAsc,
                .dateAdded, .dateAddedOldest,
                .dateModified, .dateModifiedOldest,
                .durationDesc, .durationAsc,
                .fileSizeDesc, .fileSizeAsc,
                .sampleRateDesc, .sampleRateAsc,
                .trackCountDesc, .trackCountAsc,
            ]
        case .artists, .albumArtists:
            return [
                .titleAsc, .titleDesc,
                .genreAsc, .genreDesc,
                .yearDesc, .yearAsc,
                .dateAdded, .dateAddedOldest,
                .dateModified, .dateModifiedOldest,
                .durationDesc, .durationAsc,
                .fileSizeDesc, .fileSizeAsc,
                .sampleRateDesc, .sampleRateAsc,
                .trackCountDesc, .trackCountAsc,
            ]
        case .genres:
            return [
                .titleAsc, .titleDesc,
                .yearDesc, .yearAsc,
                .dateAdded, .dateAddedOldest,
                .dateModified, .dateModifiedOldest,
                .durationDesc, .durationAsc,
                .fileSizeDesc, .fileSizeAsc,
                .sampleRateDesc, .sampleRateAsc,
                .trackCountDesc, .trackCountAsc,
            ]
        case .folders:
            return [
                .titleAsc, .titleDesc,
                .yearDesc, .yearAsc,
                .dateAdded, .dateAddedOldest,
                .dateModified, .dateModifiedOldest,
                .durationDesc, .durationAsc,
                .fileSizeDesc, .fileSizeAsc,
                .sampleRateDesc, .sampleRateAsc,
                .trackCountDesc, .trackCountAsc,
            ]
        case .years:
            return [
                .yearDesc, .yearAsc,
                .dateAdded, .dateAddedOldest,
                .dateModified, .dateModifiedOldest,
                .durationDesc, .durationAsc,
                .fileSizeDesc, .fileSizeAsc,
                .sampleRateDesc, .sampleRateAsc,
                .trackCountDesc, .trackCountAsc,
            ]
        case .playlists:
            return [
                .titleAsc, .titleDesc,
                .yearDesc, .yearAsc,
                .dateAdded, .dateAddedOldest,
                .dateModified, .dateModifiedOldest,
                .durationDesc, .durationAsc,
                .fileSizeDesc, .fileSizeAsc,
                .trackCountDesc, .trackCountAsc,
            ]
        case .recentlyPlayed, .mostPlayed:
            return []
        }
    }
}

/// Pure sorting, applicability filtering, and playtime formatting helpers for Local Music.
public enum LocalMusicSortEngine {
    public static func allCompactSpecs(
        useNameLabel: Bool,
        useYearLabel: Bool = false
    ) -> [CompactLocalSortSpec] {
        [
            CompactLocalSortSpec(
                id: "title",
                localizationKey: useNameLabel ? "sort_name" : "sort_title",
                fallbackLabel: useNameLabel ? "Name" : "Title",
                ascending: .titleAsc,
                descending: .titleDesc,
                defaultOption: .titleAsc
            ),
            CompactLocalSortSpec(
                id: "artist",
                localizationKey: "sort_artist",
                fallbackLabel: "Artist",
                ascending: .artistAsc,
                descending: .artistDesc,
                defaultOption: .artistAsc
            ),
            CompactLocalSortSpec(
                id: "album",
                localizationKey: "sort_album",
                fallbackLabel: "Album",
                ascending: .albumAsc,
                descending: .albumDesc,
                defaultOption: .albumAsc
            ),
            CompactLocalSortSpec(
                id: "genre",
                localizationKey: "sort_genre",
                fallbackLabel: "Genre",
                ascending: .genreAsc,
                descending: .genreDesc,
                defaultOption: .genreAsc
            ),
            CompactLocalSortSpec(
                id: "year",
                localizationKey: useYearLabel ? "sort_year" : "sort_release_date",
                fallbackLabel: useYearLabel ? "Year" : "Release date",
                ascending: .yearAsc,
                descending: .yearDesc,
                defaultOption: .yearDesc
            ),
            CompactLocalSortSpec(
                id: "dateAdded",
                localizationKey: "sort_date_added_toggle",
                fallbackLabel: "Date added",
                ascending: .dateAddedOldest,
                descending: .dateAdded,
                defaultOption: .dateAdded
            ),
            CompactLocalSortSpec(
                id: "dateModified",
                localizationKey: "sort_date_modified_toggle",
                fallbackLabel: "Date modified",
                ascending: .dateModifiedOldest,
                descending: .dateModified,
                defaultOption: .dateModified
            ),
            CompactLocalSortSpec(
                id: "duration",
                localizationKey: "sort_duration",
                fallbackLabel: "Duration",
                ascending: .durationAsc,
                descending: .durationDesc,
                defaultOption: .durationDesc
            ),
            CompactLocalSortSpec(
                id: "filename",
                localizationKey: "sort_filename",
                fallbackLabel: "Filename",
                ascending: .filenameAsc,
                descending: .filenameDesc,
                defaultOption: .filenameAsc
            ),
            CompactLocalSortSpec(
                id: "folderPath",
                localizationKey: "sort_folder_path",
                fallbackLabel: "Folder path",
                ascending: .folderPathAsc,
                descending: .folderPathDesc,
                defaultOption: .folderPathAsc
            ),
            CompactLocalSortSpec(
                id: "fileSize",
                localizationKey: "sort_file_size",
                fallbackLabel: "File size",
                ascending: .fileSizeAsc,
                descending: .fileSizeDesc,
                defaultOption: .fileSizeDesc
            ),
            CompactLocalSortSpec(
                id: "sampleRate",
                localizationKey: "sort_sample_rate",
                fallbackLabel: "Sample rate",
                ascending: .sampleRateAsc,
                descending: .sampleRateDesc,
                defaultOption: .sampleRateDesc
            ),
            CompactLocalSortSpec(
                id: "trackNumber",
                localizationKey: "sort_track_number",
                fallbackLabel: "Track number",
                ascending: .trackNumberAsc,
                descending: .trackNumberDesc,
                defaultOption: .trackNumberAsc
            ),
            CompactLocalSortSpec(
                id: "trackCount",
                localizationKey: "sort_track_count",
                fallbackLabel: "Track count",
                ascending: .trackCountAsc,
                descending: .trackCountDesc,
                defaultOption: .trackCountDesc
            ),
        ]
    }

    /// Filters a category's sort options to those whose metadata exists in `songs`,
    /// always retaining `activeSort` so the user's current choice stays visible.
    public static func applicableCompactSpecs(
        for category: LocalMusicCategory,
        songs: [Song],
        activeSort: LocalMusicSort
    ) -> [CompactLocalSortSpec] {
        let allowed = Set(category.sortOptions)
        guard !allowed.isEmpty else { return [] }

        let hasGenre = songs.contains { !($0.genre?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) }
        let hasReleaseDate = songs.contains { $0.normalizedReleaseDateKey != nil }
        let hasDateAdded = songs.contains { $0.dateAdded != nil }
        let hasDateModified = songs.contains { $0.dateModified != nil }
        let hasDuration = songs.contains { ($0.durationSeconds ?? 0) > 0 }
        let hasFilename = songs.contains { $0.localURL != nil }
        let hasFolderPath = songs.contains { $0.localURL != nil }
        let hasFileSize = songs.contains { ($0.fileSizeBytes ?? 0) > 0 }
        let hasSampleRate = songs.contains { ($0.sampleRateHz ?? 0) > 0 }
        let hasTrackNumber = songs.contains { ($0.trackNumber ?? 0) > 0 }

        func isApplicable(_ sort: LocalMusicSort) -> Bool {
            switch sort {
            case .titleAsc, .titleDesc, .artistAsc, .artistDesc, .albumAsc, .albumDesc,
                 .trackCountAsc, .trackCountDesc:
                return true
            case .genreAsc, .genreDesc:
                return hasGenre
            case .yearAsc, .yearDesc:
                return category == .years || hasReleaseDate
            case .dateAdded, .dateAddedOldest:
                return category == .recentlyAdded || hasDateAdded
            case .dateModified, .dateModifiedOldest:
                return hasDateModified
            case .durationAsc, .durationDesc:
                return hasDuration
            case .filenameAsc, .filenameDesc:
                return hasFilename
            case .folderPathAsc, .folderPathDesc:
                return hasFolderPath
            case .fileSizeAsc, .fileSizeDesc:
                return hasFileSize
            case .sampleRateAsc, .sampleRateDesc:
                return hasSampleRate
            case .trackNumberAsc, .trackNumberDesc:
                return hasTrackNumber
            }
        }

        let specs = allCompactSpecs(
            useNameLabel: category.usesNameSortLabel,
            useYearLabel: category == .years
        ).filter { spec in
            let inCategory = allowed.contains(spec.ascending) || allowed.contains(spec.descending)
            guard inCategory else { return false }
            return isApplicable(spec.defaultOption) || spec.matches(activeSort)
        }
        return specs
    }

    /// Sorts tracks using any of the 26 Android `LocalMusicSort` modes.
    public static func sortSongs(
        _ songs: [Song],
        by sort: LocalMusicSort,
        ignoreArticles: LocalIgnoreArticlesMode = .none
    ) -> [Song] {
        guard songs.count > 1 else { return songs }
        let keyed = songs.enumerated().map { idx, song in
            (
                index: idx,
                song: song,
                titleKey: LibrarySortEngine.sortKey(song.title, ignoreArticles: ignoreArticles),
                artistKey: LibrarySortEngine.sortKey(song.artist, ignoreArticles: ignoreArticles),
                albumKey: LibrarySortEngine.sortKey(song.albumName ?? "", ignoreArticles: ignoreArticles),
                genreKey: song.genre?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                releaseDateKey: song.normalizedReleaseDateKey,
                filenameKey: song.localURL?.lastPathComponent ?? song.title,
                folderPathKey: song.localURL?.deletingLastPathComponent().path ?? ""
            )
        }
        let asc = sort.isAscending
        return keyed.sorted { lhs, rhs in
            let cmp: ComparisonResult
            switch sort {
            case .titleAsc, .titleDesc, .trackCountAsc, .trackCountDesc:
                cmp = lhs.titleKey.localizedCaseInsensitiveCompare(rhs.titleKey)
            case .artistAsc, .artistDesc:
                let a = lhs.artistKey.localizedCaseInsensitiveCompare(rhs.artistKey)
                cmp = a != .orderedSame ? a : lhs.titleKey.localizedCaseInsensitiveCompare(rhs.titleKey)
            case .albumAsc, .albumDesc:
                let a = lhs.albumKey.localizedCaseInsensitiveCompare(rhs.albumKey)
                if a != .orderedSame {
                    cmp = a
                } else {
                    let ld = lhs.song.discNumber ?? 1
                    let rd = rhs.song.discNumber ?? 1
                    if ld != rd {
                        cmp = ld < rd ? .orderedAscending : .orderedDescending
                    } else {
                        let lt = lhs.song.trackNumber ?? Int.max
                        let rt = rhs.song.trackNumber ?? Int.max
                        cmp = lt != rt ? (lt < rt ? .orderedAscending : .orderedDescending)
                            : lhs.titleKey.localizedCaseInsensitiveCompare(rhs.titleKey)
                    }
                }
            case .genreAsc, .genreDesc:
                let g = lhs.genreKey.localizedCaseInsensitiveCompare(rhs.genreKey)
                cmp = g != .orderedSame ? g : lhs.titleKey.localizedCaseInsensitiveCompare(rhs.titleKey)
            case .yearDesc:
                // Missing release dates always sort last regardless of direction.
                let l = lhs.releaseDateKey ?? Int.min
                let r = rhs.releaseDateKey ?? Int.min
                cmp = compareComparable(l, r)
            case .yearAsc:
                let l = lhs.releaseDateKey ?? Int.max
                let r = rhs.releaseDateKey ?? Int.max
                cmp = compareComparable(l, r)
            case .dateAdded, .dateAddedOldest:
                cmp = compareComparable(lhs.song.dateAdded ?? .distantPast, rhs.song.dateAdded ?? .distantPast)
            case .dateModified, .dateModifiedOldest:
                cmp = compareComparable(
                    lhs.song.dateModified ?? lhs.song.dateAdded ?? .distantPast,
                    rhs.song.dateModified ?? rhs.song.dateAdded ?? .distantPast
                )
            case .durationAsc, .durationDesc:
                let ld = (lhs.song.durationSeconds?.isFinite == true) ? (lhs.song.durationSeconds ?? 0) : 0
                let rd = (rhs.song.durationSeconds?.isFinite == true) ? (rhs.song.durationSeconds ?? 0) : 0
                cmp = compareComparable(ld, rd)
            case .filenameAsc, .filenameDesc:
                cmp = lhs.filenameKey.localizedCaseInsensitiveCompare(rhs.filenameKey)
            case .folderPathAsc, .folderPathDesc:
                let f = lhs.folderPathKey.localizedCaseInsensitiveCompare(rhs.folderPathKey)
                cmp = f != .orderedSame ? f : lhs.filenameKey.localizedCaseInsensitiveCompare(rhs.filenameKey)
            case .fileSizeAsc, .fileSizeDesc:
                cmp = compareComparable(lhs.song.fileSizeBytes ?? 0, rhs.song.fileSizeBytes ?? 0)
            case .sampleRateAsc, .sampleRateDesc:
                let lr = (lhs.song.isMqa ? lhs.song.mqaOriginalSampleRateHz : nil) ?? lhs.song.sampleRateHz ?? 0
                let rr = (rhs.song.isMqa ? rhs.song.mqaOriginalSampleRateHz : nil) ?? rhs.song.sampleRateHz ?? 0
                cmp = compareComparable(lr, rr)
            case .trackNumberAsc, .trackNumberDesc:
                let ld = lhs.song.discNumber ?? 1
                let rd = rhs.song.discNumber ?? 1
                if ld != rd {
                    cmp = ld < rd ? .orderedAscending : .orderedDescending
                } else {
                    cmp = compareComparable(lhs.song.trackNumber ?? Int.max, rhs.song.trackNumber ?? Int.max)
                }
            }
            if cmp == .orderedSame {
                let tie = lhs.titleKey.localizedCaseInsensitiveCompare(rhs.titleKey)
                if tie != .orderedSame { return tie == .orderedAscending }
                return lhs.index < rhs.index
            }
            return asc ? (cmp == .orderedAscending) : (cmp == .orderedDescending)
        }.map(\.song)
    }

    /// Sorts grouped Local Music collections (Albums, Artists, Album Artists, Genres, Years, Folders, Playlists)
    /// using aggregate track statistics matching Android `sortedLocalGroups`.
    public static func sortGroups<Group>(
        _ groups: [Group],
        by sort: LocalMusicSort,
        ignoreArticles: LocalIgnoreArticlesMode = .none,
        allowArticleStripping: Bool = true,
        title: (Group) -> String,
        artist: (Group) -> String = { _ in "" },
        songs: (Group) -> [Song]
    ) -> [Group] {
        guard groups.count > 1 else { return groups }
        let effectiveArticles: LocalIgnoreArticlesMode = allowArticleStripping ? ignoreArticles : .none
        let keyed = groups.enumerated().map { idx, group -> (
            index: Int,
            group: Group,
            titleKey: String,
            artistKey: String,
            genreKey: String,
            maxReleaseDateKey: Int?,
            minReleaseDateKey: Int?,
            dateAdded: Date,
            dateModified: Date,
            totalDuration: Double,
            totalFileSize: Int64,
            maxSampleRate: Int,
            trackCount: Int
        ) in
            let list = songs(group)
            let rawTitle = title(group)
            let rawArtist = artist(group)
            let firstGenre = list.compactMap { $0.genre?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first(where: { !$0.isEmpty }) ?? ""
            let parsedTitleKey = ReleaseDateParser.normalizedKey(releaseDate: nil, year: Int(rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)))
            let songReleaseKeys = list.compactMap(\.normalizedReleaseDateKey)
            let maxDateKey = songReleaseKeys.max() ?? parsedTitleKey
            let minDateKey = songReleaseKeys.min() ?? parsedTitleKey
            let latestAdded = list.compactMap(\.dateAdded).max() ?? .distantPast
            let latestModified = list.compactMap { $0.dateModified ?? $0.dateAdded }.max() ?? .distantPast
            let totalDuration = list.compactMap(\.durationSeconds).filter { $0.isFinite && $0 > 0 }.reduce(0, +)
            let totalBytes = list.compactMap(\.fileSizeBytes).reduce(0, +)
            let maxRate = list.map { ($0.isMqa ? $0.mqaOriginalSampleRateHz : nil) ?? $0.sampleRateHz ?? 0 }.max() ?? 0
            return (
                index: idx,
                group: group,
                titleKey: LibrarySortEngine.sortKey(rawTitle, ignoreArticles: effectiveArticles),
                artistKey: LibrarySortEngine.sortKey(rawArtist, ignoreArticles: effectiveArticles),
                genreKey: firstGenre,
                maxReleaseDateKey: maxDateKey,
                minReleaseDateKey: minDateKey,
                dateAdded: latestAdded,
                dateModified: latestModified,
                totalDuration: totalDuration,
                totalFileSize: totalBytes,
                maxSampleRate: maxRate,
                trackCount: list.count
            )
        }

        let asc = sort.isAscending
        return keyed.sorted { lhs, rhs in
            let cmp: ComparisonResult
            switch sort {
            case .titleAsc, .titleDesc, .albumAsc, .albumDesc, .filenameAsc, .filenameDesc,
                 .folderPathAsc, .folderPathDesc, .trackNumberAsc, .trackNumberDesc:
                cmp = lhs.titleKey.localizedCaseInsensitiveCompare(rhs.titleKey)
            case .artistAsc, .artistDesc:
                let a = lhs.artistKey.localizedCaseInsensitiveCompare(rhs.artistKey)
                cmp = a != .orderedSame ? a : lhs.titleKey.localizedCaseInsensitiveCompare(rhs.titleKey)
            case .genreAsc, .genreDesc:
                let g = lhs.genreKey.localizedCaseInsensitiveCompare(rhs.genreKey)
                cmp = g != .orderedSame ? g : lhs.titleKey.localizedCaseInsensitiveCompare(rhs.titleKey)
            case .yearDesc:
                cmp = compareComparable(lhs.maxReleaseDateKey ?? Int.min, rhs.maxReleaseDateKey ?? Int.min)
            case .yearAsc:
                cmp = compareComparable(lhs.minReleaseDateKey ?? Int.max, rhs.minReleaseDateKey ?? Int.max)
            case .dateAdded, .dateAddedOldest:
                cmp = compareComparable(lhs.dateAdded, rhs.dateAdded)
            case .dateModified, .dateModifiedOldest:
                cmp = compareComparable(lhs.dateModified, rhs.dateModified)
            case .durationAsc, .durationDesc:
                cmp = compareComparable(lhs.totalDuration, rhs.totalDuration)
            case .fileSizeAsc, .fileSizeDesc:
                cmp = compareComparable(lhs.totalFileSize, rhs.totalFileSize)
            case .sampleRateAsc, .sampleRateDesc:
                cmp = compareComparable(lhs.maxSampleRate, rhs.maxSampleRate)
            case .trackCountAsc, .trackCountDesc:
                cmp = compareComparable(lhs.trackCount, rhs.trackCount)
            }
            if cmp == .orderedSame {
                let tie = lhs.titleKey.localizedCaseInsensitiveCompare(rhs.titleKey)
                if tie != .orderedSame { return tie == .orderedAscending }
                return lhs.index < rhs.index
            }
            return asc ? (cmp == .orderedAscending) : (cmp == .orderedDescending)
        }.map(\.group)
    }

    /// Formats total duration matching Android `List<Song>.playtime()` (`"41 min"`, `"1h 25m"`, or `nil` when < 1 min).
    public static func formatPlaytime(for songs: [Song]) -> String? {
        let totalSeconds = songs.compactMap(\.durationSeconds)
            .filter { $0.isFinite && $0 > 0 }
            .reduce(0, +)
        return formatPlaytime(seconds: totalSeconds)
    }

    public static func formatPlaytime(seconds: Double) -> String? {
        guard seconds.isFinite, seconds >= 60 else { return nil }
        let totalMinutes = Int((seconds / 60.0).rounded(.down))
        guard totalMinutes > 0 else { return nil }
        if totalMinutes < 60 {
            return "\(totalMinutes) min"
        }
        let hours = totalMinutes / 60
        let mins = totalMinutes % 60
        return mins > 0 ? "\(hours)h \(mins)m" : "\(hours)h"
    }

    private static func compareComparable<T: Comparable>(_ lhs: T, _ rhs: T) -> ComparisonResult {
        if lhs == rhs { return .orderedSame }
        return lhs < rhs ? .orderedAscending : .orderedDescending
    }
}

/// Diacritic-folded, case-insensitive multi-token search matcher mirroring Android `SearchTerm` / `matchesSearch`.
public struct LocalSearchMatcher: Sendable, Hashable {
    public let tokens: [String]

    public init(query: String) {
        let folded = Self.fold(query)
        self.tokens = folded
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
            .filter { !$0.isEmpty }
    }

    public var isEmpty: Bool { tokens.isEmpty }

    public static func fold(_ raw: String) -> String {
        raw.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Returns true if every query token matches at least one of the supplied text fields.
    public func matches(fields: [String?]) -> Bool {
        guard !tokens.isEmpty else { return true }
        let foldedFields = fields.compactMap { raw -> String? in
            guard let raw, !raw.isEmpty else { return nil }
            let f = Self.fold(raw)
            return f.isEmpty ? nil : f
        }
        guard !foldedFields.isEmpty else { return false }
        return tokens.allSatisfy { token in
            foldedFields.contains { $0.contains(token) }
        }
    }

    /// Matches a track across title, artist, album, albumArtist, genre, release date/year, filename, and parent folder name.
    public func matches(song: Song) -> Bool {
        matches(fields: [
            song.title,
            song.artist,
            song.albumName,
            song.albumArtist,
            song.genre,
            song.releaseDate,
            song.year.map(String.init),
            song.localURL?.lastPathComponent,
            song.localURL?.deletingLastPathComponent().lastPathComponent,
        ])
    }

    /// Matches a grouped category entry (Album, Artist, Genre, Year, Folder, Playlist)
    /// either on its own name/subtitle or on any member track.
    public func matchesGroup(title: String, subtitle: String?, songs: [Song]) -> Bool {
        if matches(fields: [title, subtitle]) {
            return true
        }
        return songs.contains { matches(song: $0) }
    }
}
