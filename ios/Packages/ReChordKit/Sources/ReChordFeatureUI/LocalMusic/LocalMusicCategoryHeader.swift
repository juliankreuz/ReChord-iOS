// ReChordFeatureUI — Shared reactive Local Music queries, root "Audio files on device" header,
// and per-category headers (Android LocalFolderChrome.kt & local:all parity).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordDesignSystem
import ReChordLibrary
import SwiftUI

// MARK: - Reactive Local Music Queries (Shared by Hub, Tabs & All 12 Category Screens)

enum LocalMusicLibraryQueries {
    @MainActor
    static func allSongs(from library: LocalLibraryStore) -> [Song] {
        library.snapshot.songs
    }

    @MainActor
    static func hiResSongs(from library: LocalLibraryStore) -> [Song] {
        allSongs(from: library).filter { $0.isHiRes || $0.isLossless }
    }

    @MainActor
    static func recentlyAddedSongs(from library: LocalLibraryStore) -> [Song] {
        allSongs(from: library).sorted { ($0.dateAdded ?? .distantPast) > ($1.dateAdded ?? .distantPast) }
    }

    @MainActor
    static func recentlyPlayedSongs(from library: LocalLibraryStore, stats: ListeningStatsStore?) -> [Song] {
        guard let stats else { return [] }
        let all = allSongs(from: library)
        let localById = Dictionary(all.map { ($0.videoId, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        var result: [Song] = []
        for entry in stats.recentPlays {
            if let local = localById[entry.song.videoId], seen.insert(local.videoId).inserted {
                result.append(local)
            } else if entry.song.sourceKind == .local, seen.insert(entry.song.videoId).inserted {
                result.append(entry.song)
            }
        }
        return result
    }

    @MainActor
    static func mostPlayedSongs(from library: LocalLibraryStore, stats: ListeningStatsStore?) -> [Song] {
        guard let stats else { return [] }
        let all = allSongs(from: library)
        let localById = Dictionary(all.map { ($0.videoId, $0) }, uniquingKeysWith: { first, _ in first })
        var counts: [String: Int] = [:]
        for bucket in stats.buckets {
            for (videoId, entry) in bucket.tracks where localById[videoId] != nil {
                counts[videoId, default: 0] += entry.playCount
            }
        }
        return counts
            .sorted { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value > rhs.value }
                let lt = localById[lhs.key]?.title ?? ""
                let rt = localById[rhs.key]?.title ?? ""
                return lt.localizedCaseInsensitiveCompare(rt) == .orderedAscending
            }
            .compactMap { localById[$0.key] }
    }

    @MainActor
    static func artistGroups(from library: LocalLibraryStore) -> [LocalNamedGroup] {
        let grouped = Dictionary(grouping: allSongs(from: library)) { song -> String in
            let name = song.artist.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? "Unknown Artist" : name
        }
        return grouped.map { key, songs in
            LocalNamedGroup(
                id: "artist::\(key)",
                title: key,
                subtitle: pluralize(songs.count, singular: "song", plural: "songs"),
                songs: songs,
                isCircularArtwork: true,
                placeholderSymbol: "person.fill",
                isHiRes: songs.contains(where: \.isHiRes),
                isLossless: songs.contains(where: \.isLossless)
            )
        }
    }

    @MainActor
    static func albumArtistGroups(from library: LocalLibraryStore) -> [LocalNamedGroup] {
        let grouped = Dictionary(grouping: allSongs(from: library)) { song -> String in
            let raw = (song.albumArtist?.isEmpty == false ? song.albumArtist : nil) ?? song.artist
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Unknown Artist" : trimmed
        }
        return grouped.map { key, songs in
            LocalNamedGroup(
                id: "albumArtist::\(key)",
                title: key,
                subtitle: pluralize(songs.count, singular: "song", plural: "songs"),
                songs: songs,
                isCircularArtwork: true,
                placeholderSymbol: "person.2.fill",
                isHiRes: songs.contains(where: \.isHiRes),
                isLossless: songs.contains(where: \.isLossless)
            )
        }
    }

    @MainActor
    static func albumGroups(from library: LocalLibraryStore) -> [LocalNamedGroup] {
        library.snapshot.albums.map { album in
            LocalNamedGroup(
                id: "album::\(album.id)",
                title: album.title,
                subtitle: "\(album.artist) · \(pluralize(album.songs.count, singular: "song", plural: "songs"))",
                songs: album.songs,
                isCircularArtwork: false,
                placeholderSymbol: "square.stack",
                isHiRes: album.isHiRes,
                isLossless: album.isLossless
            )
        }
    }

    @MainActor
    static func genreGroups(from library: LocalLibraryStore) -> [LocalNamedGroup] {
        var displayByLower: [String: String] = [:]
        var songsByLower: [String: [Song]] = [:]

        for song in allSongs(from: library) {
            let genres = LocalGenreSplitter.split(song.genre)
            if genres.isEmpty {
                let key = "__unknown__"
                if displayByLower[key] == nil {
                    displayByLower[key] = "Unknown Genre"
                }
                songsByLower[key, default: []].append(song)
            } else {
                for genre in genres {
                    let key = genre.lowercased()
                    if displayByLower[key] == nil {
                        displayByLower[key] = genre
                    }
                    songsByLower[key, default: []].append(song)
                }
            }
        }

        return songsByLower.compactMap { key, songs in
            guard let title = displayByLower[key] else { return nil }
            return LocalNamedGroup(
                id: "genre::\(key)",
                title: title,
                subtitle: pluralize(songs.count, singular: "song", plural: "songs"),
                songs: songs,
                isCircularArtwork: false,
                placeholderSymbol: "guitars",
                isHiRes: songs.contains(where: \.isHiRes),
                isLossless: songs.contains(where: \.isLossless)
            )
        }
    }

    @MainActor
    static func yearGroups(from library: LocalLibraryStore) -> [LocalNamedGroup] {
        let grouped = Dictionary(grouping: allSongs(from: library)) { song -> String in
            if let y = song.year, y > 0 { return "\(y)" }
            return "Unknown Year"
        }
        return grouped.map { key, songs in
            LocalNamedGroup(
                id: "year::\(key)",
                title: key,
                subtitle: pluralize(songs.count, singular: "song", plural: "songs"),
                songs: songs,
                isCircularArtwork: false,
                placeholderSymbol: "calendar",
                isHiRes: songs.contains(where: \.isHiRes),
                isLossless: songs.contains(where: \.isLossless)
            )
        }
    }

    @MainActor
    static func folderGroups(from library: LocalLibraryStore) -> [LocalNamedGroup] {
        library.snapshot.directories.map { dir in
            LocalNamedGroup(
                id: "folder::\(dir.id)",
                title: dir.name,
                subtitle: pluralize(dir.songs.count, singular: "song", plural: "songs"),
                songs: dir.songs,
                isCircularArtwork: false,
                placeholderSymbol: "folder.fill",
                isHiRes: dir.isHiRes,
                isLossless: dir.isLossless
            )
        }
    }

    @MainActor
    static func playlistGroups(from library: LocalLibraryStore) -> [LocalNamedGroup] {
        library.snapshot.playlists.map { pl in
            LocalNamedGroup(
                id: "playlist::\(pl.id)",
                title: pl.name,
                subtitle: pluralize(pl.songs.count, singular: "song", plural: "songs"),
                songs: pl.songs,
                isCircularArtwork: false,
                placeholderSymbol: "music.note.list",
                isHiRes: pl.songs.contains(where: \.isHiRes),
                isLossless: pl.songs.contains(where: \.isLossless)
            )
        }
    }

    @MainActor
    static func songs(
        for category: LocalMusicCategory,
        library: LocalLibraryStore,
        stats: ListeningStatsStore?,
        settings: AppSettings,
        hiResFilter: Bool
    ) -> [Song] {
        let base: [Song]
        switch category {
        case .songs: base = allSongs(from: library)
        case .hiRes: base = hiResSongs(from: library)
        case .recentlyAdded: base = recentlyAddedSongs(from: library)
        case .recentlyPlayed: base = recentlyPlayedSongs(from: library, stats: stats)
        case .mostPlayed: base = mostPlayedSongs(from: library, stats: stats)
        default: base = allSongs(from: library)
        }
        let filtered = (hiResFilter && category != .hiRes)
            ? base.filter { $0.isHiRes || $0.isLossless }
            : base
        guard !category.sortOptions.isEmpty else { return filtered }
        let sort = settings.localSort(for: category)
        let ignoreArticles = category.allowsArticleStripping ? settings.localIgnoreArticles : .none
        return LocalMusicSortEngine.sortSongs(filtered, by: sort, ignoreArticles: ignoreArticles)
    }

    @MainActor
    static func groups(
        for category: LocalMusicCategory,
        library: LocalLibraryStore,
        settings: AppSettings,
        hiResFilter: Bool
    ) -> [LocalNamedGroup] {
        let base: [LocalNamedGroup]
        switch category {
        case .albums: base = albumGroups(from: library)
        case .artists: base = artistGroups(from: library)
        case .albumArtists: base = albumArtistGroups(from: library)
        case .genres: base = genreGroups(from: library)
        case .years: base = yearGroups(from: library)
        case .folders: base = folderGroups(from: library)
        case .playlists: base = playlistGroups(from: library)
        default: base = []
        }
        let filtered = (hiResFilter && category != .playlists)
            ? base.filter { $0.isHiRes || $0.isLossless }
            : base
        let sort = settings.localSort(for: category)
        return LocalMusicSortEngine.sortGroups(
            filtered,
            by: sort,
            ignoreArticles: settings.localIgnoreArticles,
            allowArticleStripping: category.allowsArticleStripping,
            title: \.title,
            artist: { Self.groupArtistSortKey(for: $0) },
            songs: \.songs
        )
    }

    static func groupArtistSortKey(for group: LocalNamedGroup) -> String {
        guard let first = group.songs.first else { return "" }
        if let albumArtist = first.albumArtist?.trimmingCharacters(in: .whitespacesAndNewlines),
           !albumArtist.isEmpty {
            return albumArtist
        }
        return first.artist.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @MainActor
    static func liveGroup(matching group: LocalNamedGroup, in library: LocalLibraryStore) -> LocalNamedGroup {
        let canonicalId = FavoriteLocalArtist.canonicalBrowseId(group.id)
        if canonicalId.hasPrefix("artist::") || canonicalId.hasPrefix("albumArtist::") {
            let isAlbumArtist = canonicalId.hasPrefix("albumArtist::")
            let candidates = isAlbumArtist ? albumArtistGroups(from: library) : artistGroups(from: library)
            if let exact = candidates.first(where: { $0.id == group.id || $0.id == canonicalId }) {
                return LocalNamedGroup(
                    id: group.id,
                    title: exact.title,
                    subtitle: exact.subtitle,
                    songs: exact.songs,
                    isCircularArtwork: exact.isCircularArtwork,
                    placeholderSymbol: exact.placeholderSymbol,
                    isHiRes: exact.isHiRes,
                    isLossless: exact.isLossless
                )
            }
            // Fall back to case-insensitive title matching (handles Android backup IDs like
            // `local_artist:42` and re-cased tags, matching `LibraryView.resolvedLocalArtistGroup`).
            let matchingSongs = allSongs(from: library).filter { song in
                let raw = isAlbumArtist
                    ? ((song.albumArtist?.isEmpty == false ? song.albumArtist : nil) ?? song.artist)
                    : song.artist
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                let resolvedName = trimmed.isEmpty ? "Unknown Artist" : trimmed
                return resolvedName.localizedCaseInsensitiveCompare(group.title) == .orderedSame
            }
            if !matchingSongs.isEmpty {
                return LocalNamedGroup(
                    id: group.id,
                    title: group.title,
                    subtitle: pluralize(matchingSongs.count, singular: "song", plural: "songs"),
                    songs: matchingSongs,
                    isCircularArtwork: group.isCircularArtwork,
                    placeholderSymbol: group.placeholderSymbol,
                    isHiRes: matchingSongs.contains(where: \.isHiRes),
                    isLossless: matchingSongs.contains(where: \.isLossless)
                )
            }
            guard !library.isScanning else { return group }
            return LocalNamedGroup(
                id: group.id,
                title: group.title,
                subtitle: pluralize(0, singular: "song", plural: "songs"),
                songs: [],
                isCircularArtwork: group.isCircularArtwork,
                placeholderSymbol: group.placeholderSymbol,
                isHiRes: false,
                isLossless: false
            )
        }

        let candidates: [LocalNamedGroup]?
        if group.id.hasPrefix("album::") {
            candidates = albumGroups(from: library)
        } else if group.id.hasPrefix("genre::") {
            candidates = genreGroups(from: library)
        } else if group.id.hasPrefix("year::") {
            candidates = yearGroups(from: library)
        } else if group.id.hasPrefix("folder::") {
            candidates = folderGroups(from: library)
        } else if group.id.hasPrefix("playlist::") {
            candidates = playlistGroups(from: library)
        } else {
            candidates = nil
        }
        guard let candidates else { return group }
        if let match = candidates.first(where: { $0.id == group.id }) {
            return match
        }
        guard !library.isScanning else { return group }
        return LocalNamedGroup(
            id: group.id,
            title: group.title,
            subtitle: pluralize(0, singular: "song", plural: "songs"),
            songs: [],
            isCircularArtwork: group.isCircularArtwork,
            placeholderSymbol: group.placeholderSymbol,
            isHiRes: false,
            isLossless: false
        )
    }

    static func quickJumpField(for sort: LocalMusicSort) -> LibrarySortField? {
        switch sort {
        case .titleAsc, .titleDesc: return .title
        case .artistAsc, .artistDesc: return .artist
        case .albumAsc, .albumDesc: return .album
        default: return nil
        }
    }

    static func countLabel(for category: LocalMusicCategory, count: Int) -> String {
        switch category {
        case .albums: return pluralize(count, singular: "album", plural: "albums")
        case .artists, .albumArtists: return pluralize(count, singular: "artist", plural: "artists")
        case .genres: return pluralize(count, singular: "genre", plural: "genres")
        case .years: return pluralize(count, singular: "year", plural: "years")
        case .folders: return pluralize(count, singular: "folder", plural: "folders")
        case .playlists: return pluralize(count, singular: "playlist", plural: "playlists")
        case .songs, .hiRes, .recentlyAdded, .recentlyPlayed, .mostPlayed:
            return pluralize(count, singular: "song", plural: "songs")
        }
    }

    static func pluralize(_ count: Int, singular: String, plural: String) -> String {
        count == 1 ? "1 \(singular)" : "\(count) \(plural)"
    }
}

// MARK: - Local Music Root Header (Item 6 — Android `local:all` "Audio files on device" Parity)

struct LocalMusicRootHeader: View {
    let songs: [Song]
    let colors: ReChordColors
    let onPlay: () -> Void
    let onShuffle: () -> Void

    private var summaryLine: String {
        let countText = LocalMusicLibraryQueries.pluralize(songs.count, singular: "song", plural: "songs")
        if let playtime = LocalMusicSortEngine.formatPlaytime(for: songs) {
            return "\(countText) · \(playtime)"
        }
        return countText
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(ReChordL10n.string("audio_files_on_device", fallback: "Audio files on device"))
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(colors.onSurfaceVariant)
                    .lineLimit(1)

                Text(summaryLine)
                    .font(.system(size: 15, weight: .semibold).monospacedDigit())
                    .foregroundStyle(colors.onBackground)
                    .lineLimit(1)
            }

            HStack(spacing: 12) {
                Button(action: onPlay) {
                    Label(ReChordL10n.string("play", fallback: "Play"), systemImage: "play.fill")
                }
                .buttonStyle(ReChordActionButtonStyle(prominent: true))
                .disabled(songs.isEmpty)

                Button(action: onShuffle) {
                    Label(ReChordL10n.string("shuffle", fallback: "Shuffle"), systemImage: "shuffle")
                }
                .buttonStyle(ReChordActionButtonStyle(prominent: false))
                .disabled(songs.isEmpty)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 6)
    }
}

// MARK: - Per-Category Header (Item 7 — All 12 Categories)

struct LocalMusicCategoryHeader: View {
    let category: LocalMusicCategory
    let itemCount: Int
    let songs: [Song]
    let isHiResFiltered: Bool
    let colors: ReChordColors
    let onPlay: (() -> Void)?
    let onShuffle: (() -> Void)?
    let onManageFolders: (() -> Void)?

    private var metadataLine: String {
        let countText = LocalMusicLibraryQueries.countLabel(for: category, count: itemCount)
        if let playtime = LocalMusicSortEngine.formatPlaytime(for: songs) {
            return "\(countText) · \(playtime)"
        }
        return countText
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(metadataLine)
                    .font(.system(size: 13.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(colors.onSurfaceVariant)
                    .lineLimit(1)

                if category == .hiRes || isHiResFiltered {
                    QualityBadge(text: "HI-RES", isHiRes: true)
                }

                Spacer(minLength: 4)

                if (category == .folders || category == .playlists), let onManageFolders {
                    Button(action: onManageFolders) {
                        Label(
                            ReChordL10n.string("local_manage_folders", fallback: "Manage folders"),
                            systemImage: "folder"
                        )
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(colors.onBackground)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(colors.surfaceVariant, in: Capsule())
                        .overlay(Capsule().stroke(colors.outline, lineWidth: 0.75))
                    }
                    .buttonStyle(.plain)
                }
            }

            if let onPlay, let onShuffle, !songs.isEmpty {
                HStack(spacing: 12) {
                    Button(action: onPlay) {
                        Label(ReChordL10n.string("play", fallback: "Play"), systemImage: "play.fill")
                    }
                    .buttonStyle(ReChordActionButtonStyle(prominent: true))

                    Button(action: onShuffle) {
                        Label(ReChordL10n.string("shuffle", fallback: "Shuffle"), systemImage: "shuffle")
                    }
                    .buttonStyle(ReChordActionButtonStyle(prominent: false))
                }
            }
        }
    }
}
