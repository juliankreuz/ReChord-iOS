// ReChordUI — Local Music Hub & Tabs Browser (Android LocalMusicHub.kt, LocalFolder.kt,
// LocalFolderChrome.kt, LocalMusicDialogs.kt & LocalMusicViewPrefs.kt parity).
// Adaptive Sony Walkman-inspired tile grid (12 customizable categories), live grouped Hub search,
// Classic Tabs mode with List/Grid toggle + Hi-Res filter pill, and release-page detail views.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordNetwork
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Grouped Local Collection Model

private struct LocalNamedGroup: Identifiable, Hashable {
    let id: String
    let title: String
    let subtitle: String
    let songs: [Song]
    let isCircularArtwork: Bool
    let placeholderSymbol: String
    let isHiRes: Bool
    let isLossless: Bool
}

// MARK: - LocalMusicView

public struct LocalMusicView: View {
    public let library: LocalLibraryStore
    public let player: ReChordPlayerEngine
    public let online: OnlineMusicStore?
    public let stats: ListeningStatsStore?
    public let onOpenSettings: (() -> Void)?
    public let onOpenAccountMenu: (() -> Void)?
    public let onSwipeProfile: ((Bool) -> Bool)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    @State private var selectedTab: LocalMusicCategory = .songs
    @State private var activeHubCategory: LocalMusicCategory?
    @State private var selectedGroup: LocalNamedGroup?
    @State private var showFolderPicker = false
    @State private var showCustomizeSheet = false
    @State private var searchText = ""
    @State private var editingTagSong: Song?
    @State private var infoSong: Song?
    @State private var containerWidth: CGFloat = 390

    public init(
        library: LocalLibraryStore,
        player: ReChordPlayerEngine,
        online: OnlineMusicStore? = nil,
        stats: ListeningStatsStore? = nil,
        onOpenSettings: (() -> Void)? = nil,
        onOpenAccountMenu: (() -> Void)? = nil,
        onSwipeProfile: ((Bool) -> Bool)? = nil
    ) {
        self.library = library
        self.player = player
        self.online = online
        self.stats = stats
        self.onOpenSettings = onOpenSettings
        self.onOpenAccountMenu = onOpenAccountMenu
        self.onSwipeProfile = onSwipeProfile
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private var hubColumnCount: Int {
        if containerWidth >= 840 { return 4 }
        if containerWidth >= 560 { return 3 }
        return 2
    }

    private var gridColumnCount: Int {
        if containerWidth >= 840 { return 4 }
        if containerWidth >= 560 { return 3 }
        return 2
    }

    private var visibleCategories: [LocalMusicCategory] {
        player.settings.visibleLocalCategories
    }

    private var allSongs: [Song] {
        library.snapshot.songs
    }

    private var hiResSongs: [Song] {
        allSongs.filter { $0.isHiRes || $0.isLossless }
    }

    private var artistGroups: [LocalNamedGroup] {
        let grouped = Dictionary(grouping: allSongs) { song -> String in
            let name = song.artist.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? "Unknown Artist" : name
        }
        return grouped.map { key, songs in
            LocalNamedGroup(
                id: "artist::\(key)",
                title: key,
                subtitle: Self.pluralize(songs.count, singular: "song", plural: "songs"),
                songs: songs,
                isCircularArtwork: true,
                placeholderSymbol: "person.fill",
                isHiRes: songs.contains(where: \.isHiRes),
                isLossless: songs.contains(where: \.isLossless)
            )
        }
    }

    private var albumArtistGroups: [LocalNamedGroup] {
        let grouped = Dictionary(grouping: allSongs) { song -> String in
            let raw = (song.albumArtist?.isEmpty == false ? song.albumArtist : nil) ?? song.artist
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Unknown Artist" : trimmed
        }
        return grouped.map { key, songs in
            LocalNamedGroup(
                id: "albumArtist::\(key)",
                title: key,
                subtitle: Self.pluralize(songs.count, singular: "song", plural: "songs"),
                songs: songs,
                isCircularArtwork: true,
                placeholderSymbol: "person.2.fill",
                isHiRes: songs.contains(where: \.isHiRes),
                isLossless: songs.contains(where: \.isLossless)
            )
        }
    }

    private var albumGroups: [LocalNamedGroup] {
        library.snapshot.albums.map { album in
            LocalNamedGroup(
                id: "album::\(album.id)",
                title: album.title,
                subtitle: "\(album.artist) · \(Self.pluralize(album.songs.count, singular: "song", plural: "songs"))",
                songs: album.songs,
                isCircularArtwork: false,
                placeholderSymbol: "square.stack",
                isHiRes: album.isHiRes,
                isLossless: album.isLossless
            )
        }
    }

    private var genreGroups: [LocalNamedGroup] {
        let grouped = Dictionary(grouping: allSongs) { song -> String in
            let raw = song.genre?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return raw.isEmpty ? "Unknown Genre" : raw
        }
        return grouped.map { key, songs in
            LocalNamedGroup(
                id: "genre::\(key)",
                title: key,
                subtitle: Self.pluralize(songs.count, singular: "song", plural: "songs"),
                songs: songs,
                isCircularArtwork: false,
                placeholderSymbol: "guitars",
                isHiRes: songs.contains(where: \.isHiRes),
                isLossless: songs.contains(where: \.isLossless)
            )
        }
    }

    private var yearGroups: [LocalNamedGroup] {
        let grouped = Dictionary(grouping: allSongs) { song -> String in
            if let y = song.year, y > 0 { return "\(y)" }
            return "Unknown Year"
        }
        return grouped.map { key, songs in
            LocalNamedGroup(
                id: "year::\(key)",
                title: key,
                subtitle: Self.pluralize(songs.count, singular: "song", plural: "songs"),
                songs: songs,
                isCircularArtwork: false,
                placeholderSymbol: "calendar",
                isHiRes: songs.contains(where: \.isHiRes),
                isLossless: songs.contains(where: \.isLossless)
            )
        }
    }

    private var folderGroups: [LocalNamedGroup] {
        library.snapshot.directories.map { dir in
            LocalNamedGroup(
                id: "folder::\(dir.id)",
                title: dir.name,
                subtitle: Self.pluralize(dir.songs.count, singular: "song", plural: "songs"),
                songs: dir.songs,
                isCircularArtwork: false,
                placeholderSymbol: "folder.fill",
                isHiRes: dir.isHiRes,
                isLossless: dir.isLossless
            )
        }
    }

    private var playlistGroups: [LocalNamedGroup] {
        library.snapshot.playlists.map { pl in
            LocalNamedGroup(
                id: "playlist::\(pl.id)",
                title: pl.name,
                subtitle: Self.pluralize(pl.songs.count, singular: "song", plural: "songs"),
                songs: pl.songs,
                isCircularArtwork: false,
                placeholderSymbol: "music.note.list",
                isHiRes: pl.songs.contains(where: \.isHiRes),
                isLossless: pl.songs.contains(where: \.isLossless)
            )
        }
    }

    private var recentlyAddedSongs: [Song] {
        allSongs.sorted { ($0.dateAdded ?? .distantPast) > ($1.dateAdded ?? .distantPast) }
    }

    private var recentlyPlayedLocalSongs: [Song] {
        guard let stats else { return [] }
        let localById = Dictionary(uniqueKeysWithValues: allSongs.map { ($0.videoId, $0) })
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

    private var mostPlayedLocalSongs: [Song] {
        guard let stats else { return [] }
        let localById = Dictionary(uniqueKeysWithValues: allSongs.map { ($0.videoId, $0) })
        var counts: [String: Int] = [:]
        for bucket in stats.buckets {
            for (videoId, entry) in bucket.tracks {
                if localById[videoId] != nil {
                    counts[videoId, default: 0] += entry.playCount
                }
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

    private func categoryCountLabel(for category: LocalMusicCategory) -> String {
        switch category {
        case .songs:
            return Self.pluralize(allSongs.count, singular: "song", plural: "songs")
        case .hiRes:
            return Self.pluralize(hiResSongs.count, singular: "song", plural: "songs")
        case .albums:
            return Self.pluralize(albumGroups.count, singular: "album", plural: "albums")
        case .artists:
            return Self.pluralize(artistGroups.count, singular: "artist", plural: "artists")
        case .albumArtists:
            return Self.pluralize(albumArtistGroups.count, singular: "artist", plural: "artists")
        case .genres:
            return Self.pluralize(genreGroups.count, singular: "genre", plural: "genres")
        case .years:
            return Self.pluralize(yearGroups.count, singular: "year", plural: "years")
        case .folders:
            let count = max(folderGroups.count, library.bookmarkedFolders.count)
            return Self.pluralize(count, singular: "folder", plural: "folders")
        case .playlists:
            return Self.pluralize(playlistGroups.count, singular: "playlist", plural: "playlists")
        case .recentlyAdded:
            return Self.pluralize(recentlyAddedSongs.count, singular: "song", plural: "songs")
        case .recentlyPlayed:
            return Self.pluralize(recentlyPlayedLocalSongs.count, singular: "song", plural: "songs")
        case .mostPlayed:
            return Self.pluralize(mostPlayedLocalSongs.count, singular: "song", plural: "songs")
        }
    }

    private func songsForCategory(_ category: LocalMusicCategory, hiResFilter: Bool) -> [Song] {
        let base: [Song]
        switch category {
        case .songs: base = allSongs
        case .hiRes: base = hiResSongs
        case .recentlyAdded: base = recentlyAddedSongs
        case .recentlyPlayed: base = recentlyPlayedLocalSongs
        case .mostPlayed: base = mostPlayedLocalSongs
        default: base = allSongs
        }
        if hiResFilter && category != .hiRes {
            return base.filter { $0.isHiRes || $0.isLossless }
        }
        return base
    }

    private func groupsForCategory(_ category: LocalMusicCategory, hiResFilter: Bool) -> [LocalNamedGroup] {
        let base: [LocalNamedGroup]
        switch category {
        case .albums: base = albumGroups
        case .artists: base = artistGroups
        case .albumArtists: base = albumArtistGroups
        case .genres: base = genreGroups
        case .years: base = yearGroups
        case .folders: base = folderGroups
        case .playlists: base = playlistGroups
        default: base = []
        }
        let filtered = hiResFilter ? base.filter { $0.isHiRes || $0.isLossless } : base
        return sortGroups(filtered, for: category)
    }

    private func sortGroups(_ groups: [LocalNamedGroup], for category: LocalMusicCategory) -> [LocalNamedGroup] {
        let ignore = player.settings.localIgnoreArticles
        let option: LibrarySortOption
        switch category {
        case .albums: option = player.settings.localAlbumsSort
        case .artists, .albumArtists, .genres, .playlists: option = player.settings.localArtistsSort
        case .folders: option = player.settings.localFoldersSort
        case .years:
            return groups.sorted { lhs, rhs in
                let ly = Int(lhs.title) ?? -1
                let ry = Int(rhs.title) ?? -1
                if ly != ry { return ly > ry }
                return lhs.title < rhs.title
            }
        default:
            option = LibrarySortOption(field: .title, direction: .ascending)
        }

        let ascending = option.direction == .ascending
        return groups.sorted { lhs, rhs in
            let cmp: ComparisonResult
            switch option.field {
            case .trackCount:
                if lhs.songs.count != rhs.songs.count {
                    cmp = lhs.songs.count < rhs.songs.count ? .orderedAscending : .orderedDescending
                } else {
                    cmp = LibrarySortEngine.sortKey(lhs.title, ignoreArticles: ignore)
                        .localizedCaseInsensitiveCompare(LibrarySortEngine.sortKey(rhs.title, ignoreArticles: ignore))
                }
            case .artist:
                let la = lhs.songs.first?.artist ?? lhs.subtitle
                let ra = rhs.songs.first?.artist ?? rhs.subtitle
                let artistCmp = LibrarySortEngine.sortKey(la, ignoreArticles: ignore)
                    .localizedCaseInsensitiveCompare(LibrarySortEngine.sortKey(ra, ignoreArticles: ignore))
                cmp = artistCmp != .orderedSame
                    ? artistCmp
                    : LibrarySortEngine.sortKey(lhs.title, ignoreArticles: ignore)
                        .localizedCaseInsensitiveCompare(LibrarySortEngine.sortKey(rhs.title, ignoreArticles: ignore))
            default:
                cmp = LibrarySortEngine.sortKey(lhs.title, ignoreArticles: ignore)
                    .localizedCaseInsensitiveCompare(LibrarySortEngine.sortKey(rhs.title, ignoreArticles: ignore))
            }
            return ascending ? (cmp == .orderedAscending) : (cmp == .orderedDescending)
        }
    }

    // MARK: - Body

    public var body: some View {
        NavigationStack {
            Group {
                if allSongs.isEmpty && !library.isScanning {
                    setupEmptyView
                } else if allSongs.isEmpty && library.isScanning {
                    scanningEmptyView
                } else if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    groupedSearchView
                } else if player.settings.localMusicLayout == .hub {
                    hubLayout
                } else {
                    tabsLayout
                }
            }
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { newWidth in
                if abs(newWidth - containerWidth) > 2 {
                    containerWidth = newWidth
                }
            }
            .background(colors.background.ignoresSafeArea())
            .navigationTitle("Local Music")
            .searchable(text: $searchText, prompt: "Search local music")
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        showFolderPicker = true
                    } label: {
                        Image(systemName: "folder.badge.plus")
                            .foregroundStyle(colors.onBackground)
                    }
                    .accessibilityLabel("Add Music Folder")

                    Menu {
                        Button {
                            showCustomizeSheet = true
                        } label: {
                            Label("Customize Categories", systemImage: "slider.horizontal.3")
                        }

                        Button {
                            withAnimation(.snappy(duration: 0.2)) {
                                player.settings.localMusicLayout =
                                    player.settings.localMusicLayout == .hub ? .tabs : .hub
                            }
                        } label: {
                            Label(
                                player.settings.localMusicLayout == .hub ? "Switch to Tabs" : "Switch to Hub",
                                systemImage: player.settings.localMusicLayout == .hub ? "rectangle.split.3x1" : "square.grid.2x2"
                            )
                        }

                        Divider()

                        Button {
                            library.refresh()
                        } label: {
                            Label("Rescan Local Folders", systemImage: "arrow.clockwise")
                        }
                        .disabled(library.isScanning)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .foregroundStyle(colors.onBackground)
                    }
                    .accessibilityLabel("Local Music Options")

                    if let action = onOpenAccountMenu ?? onOpenSettings {
                        TopBarSettingsButton(
                            isSignedIn: online?.isSignedInToYouTube ?? false,
                            avatarURL: online?.activeAvatarURL,
                            colors: colors,
                            onSwipeProfile: onSwipeProfile,
                            action: action
                        )
                    }
                }
            }
            .navigationDestination(item: $activeHubCategory) { category in
                categoryDestinationView(for: category)
            }
            .navigationDestination(item: $selectedGroup) { group in
                LocalCollectionDetailView(
                    group: group,
                    player: player,
                    online: online,
                    onEditTags: { editingTagSong = $0 }
                )
            }
            .fileImporter(
                isPresented: $showFolderPicker,
                allowedContentTypes: [.folder],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let folder = urls.first {
                    library.addFolder(url: folder)
                }
            }
            .task {
                if !visibleCategories.contains(selectedTab), let first = visibleCategories.first {
                    selectedTab = first
                }
                if allSongs.isEmpty && player.settings.autoScanLocalOnLaunch {
                    library.refresh()
                }
            }
            .onChange(of: player.settings.localHubHiddenCategories) { _, _ in
                if !visibleCategories.contains(selectedTab), let first = visibleCategories.first {
                    selectedTab = first
                }
            }
            .sheet(isPresented: $showCustomizeSheet) {
                LocalHubCustomizeSheet(
                    settings: player.settings,
                    countProvider: { categoryCountLabel(for: $0) }
                )
                .presentationDetents([.medium, .large])
            }
            .sheet(item: $editingTagSong) { song in
                TagEditorSheet(song: song) {
                    library.refresh()
                }
            }
            .sheet(item: $infoSong) { song in
                SongInfoSheet(song: song)
            }
        }
        .tint(colors.primary)
    }

    // MARK: - 1. Setup / Empty State (Android LocalMusicSetupView Parity)

    private var setupEmptyView: some View {
        ScrollView {
            VStack(spacing: 18) {
                Spacer(minLength: 48)

                ZStack {
                    Circle()
                        .fill(colors.surfaceVariant)
                        .frame(width: 78, height: 78)
                        .rechordGlassCircle()
                        .overlay(Circle().stroke(colors.outline, lineWidth: 0.75))

                    Image(systemName: "hifispeaker.2")
                        .font(.system(size: 30, weight: .light))
                        .foregroundStyle(colors.onBackground)
                }

                VStack(spacing: 8) {
                    Text("Local Music")
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(colors.onBackground)

                    Text("Add folders from Files, iCloud Drive, or an external USB-C drive — or place FLAC, ALAC, WAV, AIFF, MP3, and .cue files in On My iPhone › ReChord.")
                        .font(.system(size: 14.5))
                        .foregroundStyle(colors.onSurfaceVariant)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 320)
                }

                VStack(spacing: 10) {
                    Button {
                        showFolderPicker = true
                    } label: {
                        Label("Add Music Folder", systemImage: "folder.badge.plus")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(colors.onPrimary)
                            .frame(maxWidth: 240)
                            .padding(.vertical, 13)
                            .background(colors.primary, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        library.refresh()
                    } label: {
                        Label("Scan App Folder", systemImage: "arrow.clockwise")
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(colors.onBackground)
                            .frame(maxWidth: 240)
                            .padding(.vertical, 12)
                            .background(colors.surfaceVariant, in: Capsule())
                            .overlay(Capsule().stroke(colors.outline, lineWidth: 0.75))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, 6)

                if !library.bookmarkedFolders.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Linked Folders")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(colors.onSurfaceVariant)
                            .padding(.horizontal, 4)

                        VStack(spacing: 0) {
                            ForEach(Array(library.bookmarkedFolders.enumerated()), id: \.element.id) { idx, folder in
                                if idx > 0 {
                                    ReChordRowDivider(colors: colors)
                                }
                                HStack(spacing: 10) {
                                    Image(systemName: "folder")
                                        .foregroundStyle(colors.onBackground)
                                    Text(folder.displayName)
                                        .font(.system(size: 14.5, weight: .medium))
                                        .foregroundStyle(colors.onBackground)
                                        .lineLimit(1)
                                    Spacer()
                                    Button {
                                        library.removeFolder(folder)
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .foregroundStyle(colors.onSurfaceVariant)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 11)
                            }
                        }
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(colors.surfaceVariant)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(colors.outline, lineWidth: 0.75)
                        )
                    }
                    .frame(maxWidth: 320)
                    .padding(.top, 12)
                }

                Spacer(minLength: 48)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 24)
        }
    }

    private var scanningEmptyView: some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.large)
                .tint(colors.primary)
            Text("Scanning local audio…")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(colors.onBackground)
            if library.scanTotalCount > 0 {
                Text("\(library.scanProcessedCount) / \(library.scanTotalCount) files")
                    .font(.system(size: 13).monospacedDigit())
                    .foregroundStyle(colors.onSurfaceVariant)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Live Scan Progress Strip

    @ViewBuilder
    private var scanProgressBanner: some View {
        if library.isScanning {
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                    .tint(colors.primary)
                Text("Scanning local audio…")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(colors.onBackground)
                Spacer()
                if library.scanTotalCount > 0 {
                    Text("\(library.scanProcessedCount)/\(library.scanTotalCount)")
                        .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(colors.onSurfaceVariant)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(colors.surfaceVariant)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(colors.outline, lineWidth: 0.75)
            )
            .padding(.horizontal, 16)
            .padding(.top, 8)
        }
    }

    // MARK: - 2. Walkman Adaptive Hub Layout (Android LocalMusicHub.kt Parity)

    private var hubLayout: some View {
        let columns = Array(
            repeating: GridItem(.flexible(), spacing: 12),
            count: hubColumnCount
        )
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                scanProgressBanner

                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(visibleCategories) { category in
                        walkmanHubTile(category)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)

                if !recentlyAddedSongs.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("Recently Added")
                                .font(.system(size: 20, weight: .bold))
                                .foregroundStyle(colors.onBackground)
                            Spacer()
                            Button {
                                activeHubCategory = .recentlyAdded
                            } label: {
                                Text("Show all")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(colors.onSurfaceVariant)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 24)

                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(alignment: .top, spacing: 14) {
                                ForEach(Array(recentlyAddedSongs.prefix(14).enumerated()), id: \.element.id) { idx, song in
                                    Button {
                                        player.playCollection(recentlyAddedSongs, startIndex: idx)
                                    } label: {
                                        VStack(alignment: .leading, spacing: 6) {
                                            SongArtworkView(song: song, size: 140, cornerRadius: 10)
                                            Text(song.title)
                                                .font(.system(size: 14, weight: .medium))
                                                .foregroundStyle(colors.onBackground)
                                                .lineLimit(1)
                                            Text(song.artist)
                                                .font(.system(size: 12.5))
                                                .foregroundStyle(colors.onSurfaceVariant)
                                                .lineLimit(1)
                                        }
                                        .frame(width: 140, alignment: .leading)
                                    }
                                    .buttonStyle(.plain)
                                    .contextMenu {
                                        SongActionsMenuItems(
                                            song: song,
                                            player: player,
                                            online: online,
                                            onEditTags: song.localURL != nil ? { editingTagSong = song } : nil,
                                            onOpenSongInfo: { infoSong = song }
                                        )
                                    }
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                    }
                }
            }
            .padding(.bottom, 32)
        }
        .refreshable {
            library.refresh()
        }
    }

    private func walkmanHubTile(_ category: LocalMusicCategory) -> some View {
        let isHiResTile = category == .hiRes
        return Button {
            activeHubCategory = category
        } label: {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill((isHiResTile ? ReChordPalette.hiResGold : colors.primary).opacity(0.12))
                            .frame(width: 34, height: 34)
                        Image(systemName: category.systemImage)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(isHiResTile ? ReChordPalette.hiResGold : colors.onBackground)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(colors.onSurfaceVariant.opacity(0.55))
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(category.displayName)
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundStyle(colors.onBackground)
                        .lineLimit(1)
                    Text(categoryCountLabel(for: category))
                        .font(.system(size: 12.5).monospacedDigit())
                        .foregroundStyle(colors.onSurfaceVariant)
                        .lineLimit(1)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(colors.surfaceVariant)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(colors.outline, lineWidth: 0.75)
            )
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: - 3. Live Grouped Hub Search (Android computeLocalHubSearch Parity)

    private var groupedSearchView: some View {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let matchedArtists = artistGroups.filter { $0.title.localizedCaseInsensitiveContains(query) }
        let matchedAlbums = albumGroups.filter {
            $0.title.localizedCaseInsensitiveContains(query) || $0.subtitle.localizedCaseInsensitiveContains(query)
        }
        let matchedPlaylists = playlistGroups.filter { $0.title.localizedCaseInsensitiveContains(query) }
        let matchedFolders = folderGroups.filter { $0.title.localizedCaseInsensitiveContains(query) }
        let matchedSongs = allSongs.filter {
            $0.title.localizedCaseInsensitiveContains(query)
                || $0.artist.localizedCaseInsensitiveContains(query)
                || ($0.albumName?.localizedCaseInsensitiveContains(query) ?? false)
                || ($0.albumArtist?.localizedCaseInsensitiveContains(query) ?? false)
                || ($0.genre?.localizedCaseInsensitiveContains(query) ?? false)
        }
        let isEmpty = matchedArtists.isEmpty && matchedAlbums.isEmpty && matchedPlaylists.isEmpty
            && matchedFolders.isEmpty && matchedSongs.isEmpty

        return Group {
            if isEmpty {
                ContentUnavailableView.search(text: query)
            } else {
                List {
                    if !matchedArtists.isEmpty {
                        Section("Artists") {
                            ForEach(matchedArtists.prefix(8)) { group in
                                searchGroupRow(group)
                            }
                        }
                    }
                    if !matchedAlbums.isEmpty {
                        Section("Albums") {
                            ForEach(matchedAlbums.prefix(8)) { group in
                                searchGroupRow(group)
                            }
                        }
                    }
                    if !matchedPlaylists.isEmpty {
                        Section("Playlists") {
                            ForEach(matchedPlaylists.prefix(8)) { group in
                                searchGroupRow(group)
                            }
                        }
                    }
                    if !matchedFolders.isEmpty {
                        Section("Folders") {
                            ForEach(matchedFolders.prefix(8)) { group in
                                searchGroupRow(group)
                            }
                        }
                    }
                    if !matchedSongs.isEmpty {
                        Section("Songs") {
                            ForEach(Array(matchedSongs.enumerated()), id: \.element.id) { index, song in
                                LocalTrackRow(
                                    song: song,
                                    list: matchedSongs,
                                    index: index,
                                    player: player,
                                    online: online,
                                    colors: colors,
                                    onEditTags: { editingTagSong = $0 },
                                    onOpenSongInfo: { infoSong = $0 }
                                )
                            }
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .background(colors.background)
            }
        }
    }

    private func searchGroupRow(_ group: LocalNamedGroup) -> some View {
        Button {
            selectedGroup = group
        } label: {
            HStack(spacing: 12) {
                SongArtworkView(
                    song: group.songs.first,
                    size: 46,
                    cornerRadius: group.isCircularArtwork ? 23 : 8,
                    placeholderSymbol: group.placeholderSymbol
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text(group.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(colors.onBackground)
                        .lineLimit(1)
                    Text(group.subtitle)
                        .font(.system(size: 13))
                        .foregroundStyle(colors.onSurfaceVariant)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if group.isHiRes {
                    QualityBadge(text: "HI-RES", isHiRes: true)
                } else if group.isLossless {
                    QualityBadge(text: "LOSSLESS")
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(colors.onSurfaceVariant.opacity(0.6))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(colors.background)
    }

    // MARK: - 4. Classic Tabs Layout (Android LocalFolder.kt Parity)

    private var tabsLayout: some View {
        VStack(spacing: 0) {
            scanProgressBanner

            // Scrollable horizontal category pill strip across all visible categories
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(visibleCategories) { category in
                        let isSelected = selectedTab == category
                        Button {
                            withAnimation(.snappy(duration: 0.2)) {
                                selectedTab = category
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: category.systemImage)
                                    .font(.system(size: 12, weight: .semibold))
                                Text(category.displayName)
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(isSelected ? colors.onPrimary : colors.onBackground)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 8)
                            .background(
                                Capsule().fill(isSelected ? colors.primary : colors.surfaceVariant)
                            )
                            .overlay {
                                if !isSelected {
                                    Capsule().stroke(colors.outline, lineWidth: 0.75)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }

            // Inline controls strip (count · Hi-Res filter pill · List/Grid toggle · Sort)
            tabsControlStrip

            Divider().overlay(colors.outline.opacity(0.6))

            // Active tab content
            tabsActiveContent
        }
    }

    private var tabsControlStrip: some View {
        let hiResActive = player.settings.localHiResOnly
        return HStack(spacing: 10) {
            Text(activeTabCountText)
                .font(.system(size: 13, weight: .medium).monospacedDigit())
                .foregroundStyle(colors.onSurfaceVariant)

            Spacer()

            if selectedTab != .hiRes {
                Button {
                    withAnimation(.snappy(duration: 0.18)) {
                        player.settings.localHiResOnly.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "hifispeaker")
                            .font(.system(size: 11, weight: .semibold))
                        Text("Hi-Res")
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    .foregroundStyle(hiResActive ? Color.black : colors.onBackground)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        Capsule().fill(hiResActive ? ReChordPalette.hiResGold : colors.surfaceVariant)
                    )
                    .overlay {
                        if !hiResActive {
                            Capsule().stroke(colors.outline, lineWidth: 0.75)
                        }
                    }
                }
                .buttonStyle(.plain)
            }

            if selectedTab.supportsGridView {
                Button {
                    withAnimation(.snappy(duration: 0.18)) {
                        player.settings.localViewMode = player.settings.localViewMode.toggled
                    }
                } label: {
                    Image(systemName: player.settings.localViewMode == .grid ? "list.bullet" : "square.grid.2x2")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(colors.onBackground)
                        .frame(width: 30, height: 30)
                        .background(colors.surfaceVariant, in: Circle())
                        .overlay(Circle().stroke(colors.outline, lineWidth: 0.75))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(player.settings.localViewMode == .grid ? "Switch to List View" : "Switch to Grid View")
            }

            tabsSortButton
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
    }

    private var activeTabCountText: String {
        if selectedTab.supportsGridView {
            let count = groupsForCategory(selectedTab, hiResFilter: player.settings.localHiResOnly).count
            switch selectedTab {
            case .albums: return Self.pluralize(count, singular: "album", plural: "albums")
            case .artists, .albumArtists: return Self.pluralize(count, singular: "artist", plural: "artists")
            case .genres: return Self.pluralize(count, singular: "genre", plural: "genres")
            case .years: return Self.pluralize(count, singular: "year", plural: "years")
            case .folders: return Self.pluralize(count, singular: "folder", plural: "folders")
            case .playlists: return Self.pluralize(count, singular: "playlist", plural: "playlists")
            default: return "\(count)"
            }
        }
        let count = songsForCategory(selectedTab, hiResFilter: player.settings.localHiResOnly).count
        return Self.pluralize(count, singular: "song", plural: "songs")
    }

    @ViewBuilder
    private var tabsSortButton: some View {
        switch selectedTab {
        case .songs, .hiRes:
            let songs = songsForCategory(selectedTab, hiResFilter: player.settings.localHiResOnly)
            let fields = LibrarySortEngine.availableSongFields(
                for: songs,
                activeField: player.settings.localSongsSort.field
            )
            LibrarySortMenuButton(
                scope: .songs,
                availableFields: fields,
                selection: Binding(
                    get: { player.settings.localSongsSort },
                    set: { player.settings.localSongsSort = $0 }
                ),
                colors: colors
            )
        case .albums:
            let fields = LibrarySortEngine.availableCollectionFields(
                names: library.snapshot.albums.map(\.title),
                artists: library.snapshot.albums.map(\.artist),
                trackCounts: library.snapshot.albums.map { $0.songs.count },
                activeField: player.settings.localAlbumsSort.field
            )
            LibrarySortMenuButton(
                scope: .albums,
                availableFields: fields,
                selection: Binding(
                    get: { player.settings.localAlbumsSort },
                    set: { player.settings.localAlbumsSort = $0 }
                ),
                colors: colors
            )
        case .artists, .albumArtists, .genres, .playlists:
            let groups = groupsForCategory(selectedTab, hiResFilter: player.settings.localHiResOnly)
            let fields = LibrarySortEngine.availableCollectionFields(
                names: groups.map(\.title),
                trackCounts: groups.map { $0.songs.count },
                activeField: player.settings.localArtistsSort.field
            )
            let scope: LibrarySortScope = {
                switch selectedTab {
                case .albumArtists: return .albumArtists
                case .genres: return .genres
                default: return .artists
                }
            }()
            LibrarySortMenuButton(
                scope: scope,
                availableFields: fields,
                selection: Binding(
                    get: { player.settings.localArtistsSort },
                    set: { player.settings.localArtistsSort = $0 }
                ),
                colors: colors
            )
        case .folders:
            let groups = groupsForCategory(.folders, hiResFilter: player.settings.localHiResOnly)
            let fields = LibrarySortEngine.availableCollectionFields(
                names: groups.map(\.title),
                trackCounts: groups.map { $0.songs.count },
                activeField: player.settings.localFoldersSort.field
            )
            LibrarySortMenuButton(
                scope: .folders,
                availableFields: fields,
                selection: Binding(
                    get: { player.settings.localFoldersSort },
                    set: { player.settings.localFoldersSort = $0 }
                ),
                colors: colors
            )
        case .years, .recentlyAdded, .recentlyPlayed, .mostPlayed:
            EmptyView()
        }
    }

    @ViewBuilder
    private var tabsActiveContent: some View {
        if selectedTab.supportsGridView {
            let groups = groupsForCategory(selectedTab, hiResFilter: player.settings.localHiResOnly)
            if selectedTab == .folders {
                LocalFoldersContentView(
                    groups: groups,
                    library: library,
                    viewMode: player.settings.localViewMode,
                    gridColumnCount: gridColumnCount,
                    colors: colors,
                    onSelectGroup: { selectedGroup = $0 },
                    onAddFolder: { showFolderPicker = true }
                )
            } else {
                LocalCollectionBrowseContent(
                    groups: groups,
                    emptyTitle: "No \(selectedTab.displayName) Found",
                    emptySymbol: selectedTab.systemImage,
                    viewMode: player.settings.localViewMode,
                    gridColumnCount: gridColumnCount,
                    colors: colors,
                    onSelectGroup: { selectedGroup = $0 }
                )
            }
        } else {
            let raw = songsForCategory(selectedTab, hiResFilter: player.settings.localHiResOnly)
            let sorted: [Song] = {
                if selectedTab == .songs || selectedTab == .hiRes {
                    return LibrarySortEngine.sortSongs(
                        raw,
                        by: player.settings.localSongsSort,
                        ignoreArticles: player.settings.localIgnoreArticles
                    )
                }
                return raw
            }()
            if sorted.isEmpty {
                ContentUnavailableView(
                    "No \(selectedTab.displayName)",
                    systemImage: selectedTab.systemImage,
                    description: Text(emptyDescription(for: selectedTab))
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    Section {
                        playShuffleBar(songs: sorted)
                            .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)

                        ForEach(Array(sorted.enumerated()), id: \.element.id) { index, song in
                            LocalTrackRow(
                                song: song,
                                list: sorted,
                                index: index,
                                player: player,
                                online: online,
                                colors: colors,
                                onEditTags: { editingTagSong = $0 },
                                onOpenSongInfo: { infoSong = $0 }
                            )
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .background(colors.background)
            }
        }
    }

    // MARK: - Hub Category Navigation Destination

    @ViewBuilder
    private func categoryDestinationView(for category: LocalMusicCategory) -> some View {
        if category.supportsGridView {
            LocalCategoryGroupsScreen(
                category: category,
                groups: groupsForCategory(category, hiResFilter: false),
                library: library,
                player: player,
                online: online,
                gridColumnCount: gridColumnCount,
                onEditTags: { editingTagSong = $0 },
                onAddFolder: { showFolderPicker = true }
            )
        } else {
            LocalSongListDetailView(
                title: category.displayName,
                songs: songsForCategory(category, hiResFilter: false),
                allowSorting: category == .songs || category == .hiRes,
                emptyDescription: emptyDescription(for: category),
                emptySymbol: category.systemImage,
                player: player,
                online: online,
                onEditTags: { editingTagSong = $0 }
            )
        }
    }

    private func emptyDescription(for category: LocalMusicCategory) -> String {
        switch category {
        case .hiRes:
            return "Lossless and Hi-Res audio files (FLAC, ALAC, WAV, AIFF, DSD) appear here."
        case .playlists:
            return "Local .m3u, .m3u8, and .pls playlists inside your music folders appear here."
        case .recentlyPlayed:
            return "Local tracks you play appear here in chronological order."
        case .mostPlayed:
            return "Your most frequently played local tracks appear here."
        default:
            return "Add music folders to browse \(category.displayName.lowercased())."
        }
    }

    private func playShuffleBar(songs: [Song]) -> some View {
        HStack(spacing: 12) {
            Button {
                player.playCollection(songs, startIndex: 0, shuffle: false)
            } label: {
                Label("Play", systemImage: "play.fill")
            }
            .buttonStyle(ReChordActionButtonStyle(prominent: true))

            Button {
                player.playCollection(songs, startIndex: 0, shuffle: true)
            } label: {
                Label("Shuffle", systemImage: "shuffle")
            }
            .buttonStyle(ReChordActionButtonStyle(prominent: false))
        }
    }

    fileprivate static func pluralize(_ count: Int, singular: String, plural: String) -> String {
        count == 1 ? "1 \(singular)" : "\(count) \(plural)"
    }
}

// MARK: - Shared Local Track Row

private struct LocalTrackRow: View {
    let song: Song
    let list: [Song]
    let index: Int
    let player: ReChordPlayerEngine
    let online: OnlineMusicStore?
    let colors: ReChordColors
    let onEditTags: (Song) -> Void
    let onOpenSongInfo: (Song) -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button {
                player.playCollection(list, startIndex: index, shuffle: false)
            } label: {
                HStack(spacing: 12) {
                    SongArtworkView(song: song, size: 46, cornerRadius: 8)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(song.title)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(colors.onBackground)
                            .lineLimit(1)
                        HStack(spacing: 6) {
                            Text(song.artist)
                                .font(.system(size: 13))
                                .foregroundStyle(colors.onSurfaceVariant)
                                .lineLimit(1)
                            if let badge = song.technicalBadgeText {
                                QualityBadge(text: badge, isHiRes: song.isHiRes)
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                        }
                    }
                    Spacer(minLength: 4)
                    Text(song.formattedDuration)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(colors.onSurfaceVariant)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            SongRowOverflowButton(
                song: song,
                player: player,
                online: online,
                colors: colors,
                onEditTags: song.localURL != nil ? { onEditTags(song) } : nil,
                onOpenSongInfo: { onOpenSongInfo(song) }
            )
        }
        .listRowBackground(colors.background)
        .contextMenu {
            SongActionsMenuItems(
                song: song,
                player: player,
                online: online,
                onEditTags: song.localURL != nil ? { onEditTags(song) } : nil,
                onOpenSongInfo: { onOpenSongInfo(song) }
            )
        }
    }
}

// MARK: - Local Collection List / Grid Browser

private struct LocalCollectionBrowseContent: View {
    let groups: [LocalNamedGroup]
    let emptyTitle: String
    let emptySymbol: String
    let viewMode: LocalViewMode
    let gridColumnCount: Int
    let colors: ReChordColors
    let onSelectGroup: (LocalNamedGroup) -> Void

    var body: some View {
        if groups.isEmpty {
            ContentUnavailableView(emptyTitle, systemImage: emptySymbol)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if viewMode == .grid {
            let columns = Array(repeating: GridItem(.flexible(), spacing: 14), count: gridColumnCount)
            ScrollView {
                LazyVGrid(columns: columns, spacing: 18) {
                    ForEach(groups) { group in
                        Button {
                            onSelectGroup(group)
                        } label: {
                            VStack(alignment: group.isCircularArtwork ? .center : .leading, spacing: 6) {
                                GeometryReader { geo in
                                    let side = geo.size.width
                                    SongArtworkView(
                                        song: group.songs.first,
                                        size: side,
                                        cornerRadius: group.isCircularArtwork ? side / 2 : 12,
                                        placeholderSymbol: group.placeholderSymbol
                                    )
                                }
                                .aspectRatio(1, contentMode: .fit)

                                Text(group.title)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(colors.onBackground)
                                    .lineLimit(1)
                                    .multilineTextAlignment(group.isCircularArtwork ? .center : .leading)

                                Text(group.subtitle)
                                    .font(.system(size: 12))
                                    .foregroundStyle(colors.onSurfaceVariant)
                                    .lineLimit(1)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(16)
            }
            .background(colors.background)
        } else {
            List {
                ForEach(groups) { group in
                    Button {
                        onSelectGroup(group)
                    } label: {
                        HStack(spacing: 12) {
                            SongArtworkView(
                                song: group.songs.first,
                                size: 50,
                                cornerRadius: group.isCircularArtwork ? 25 : 10,
                                placeholderSymbol: group.placeholderSymbol
                            )
                            VStack(alignment: .leading, spacing: 2) {
                                Text(group.title)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(colors.onBackground)
                                    .lineLimit(1)
                                Text(group.subtitle)
                                    .font(.system(size: 13))
                                    .foregroundStyle(colors.onSurfaceVariant)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 8)
                            if group.isHiRes {
                                QualityBadge(text: "HI-RES", isHiRes: true)
                            } else if group.isLossless {
                                QualityBadge(text: "LOSSLESS")
                            }
                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(colors.onSurfaceVariant.opacity(0.6))
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(colors.background)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(colors.background)
        }
    }
}

// MARK: - Folders Content View (Browsable Directories + Linked Folder Bookmarks)

private struct LocalFoldersContentView: View {
    let groups: [LocalNamedGroup]
    let library: LocalLibraryStore
    let viewMode: LocalViewMode
    let gridColumnCount: Int
    let colors: ReChordColors
    let onSelectGroup: (LocalNamedGroup) -> Void
    let onAddFolder: () -> Void

    var body: some View {
        List {
            if !groups.isEmpty {
                Section("Audio Folders") {
                    ForEach(groups) { group in
                        Button {
                            onSelectGroup(group)
                        } label: {
                            HStack(spacing: 12) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(colors.surfaceVariant)
                                        .frame(width: 44, height: 44)
                                    Image(systemName: "folder.fill")
                                        .font(.system(size: 18, weight: .medium))
                                        .foregroundStyle(colors.onBackground)
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(group.title)
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(colors.onBackground)
                                        .lineLimit(1)
                                    Text(group.subtitle)
                                        .font(.system(size: 13))
                                        .foregroundStyle(colors.onSurfaceVariant)
                                }
                                Spacer(minLength: 8)
                                if group.isHiRes {
                                    QualityBadge(text: "HI-RES", isHiRes: true)
                                } else if group.isLossless {
                                    QualityBadge(text: "LOSSLESS")
                                }
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(colors.onSurfaceVariant.opacity(0.6))
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(colors.background)
                    }
                }
            }

            Section("Linked Music Folders") {
                Label("On My Device › ReChord (Built-in)", systemImage: "iphone")
                    .foregroundStyle(colors.onSurfaceVariant)
                    .listRowBackground(colors.background)

                ForEach(library.bookmarkedFolders) { folder in
                    Label(folder.displayName, systemImage: "folder")
                        .foregroundStyle(colors.onBackground)
                        .listRowBackground(colors.background)
                }
                .onDelete { offsets in
                    for idx in offsets {
                        library.removeFolder(library.bookmarkedFolders[idx])
                    }
                }

                Button(action: onAddFolder) {
                    Label("Add Music Folder", systemImage: "plus.circle")
                        .foregroundStyle(colors.onBackground)
                }
                .listRowBackground(colors.background)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(colors.background)
    }
}

// MARK: - Hub Drilled-In Category Groups Screen

private struct LocalCategoryGroupsScreen: View {
    let category: LocalMusicCategory
    let groups: [LocalNamedGroup]
    let library: LocalLibraryStore
    let player: ReChordPlayerEngine
    let online: OnlineMusicStore?
    let gridColumnCount: Int
    let onEditTags: (Song) -> Void
    let onAddFolder: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @State private var selectedGroup: LocalNamedGroup?
    @State private var hiResOnly = false

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private var displayedGroups: [LocalNamedGroup] {
        hiResOnly ? groups.filter { $0.isHiRes || $0.isLossless } : groups
    }

    var body: some View {
        Group {
            if category == .folders {
                LocalFoldersContentView(
                    groups: displayedGroups,
                    library: library,
                    viewMode: player.settings.localViewMode,
                    gridColumnCount: gridColumnCount,
                    colors: colors,
                    onSelectGroup: { selectedGroup = $0 },
                    onAddFolder: onAddFolder
                )
            } else {
                LocalCollectionBrowseContent(
                    groups: displayedGroups,
                    emptyTitle: "No \(category.displayName) Found",
                    emptySymbol: category.systemImage,
                    viewMode: player.settings.localViewMode,
                    gridColumnCount: gridColumnCount,
                    colors: colors,
                    onSelectGroup: { selectedGroup = $0 }
                )
            }
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle(category.displayName)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    withAnimation(.snappy(duration: 0.18)) {
                        hiResOnly.toggle()
                    }
                } label: {
                    Image(systemName: hiResOnly ? "hifispeaker.fill" : "hifispeaker")
                        .foregroundStyle(hiResOnly ? ReChordPalette.hiResGold : colors.onBackground)
                }
                .accessibilityLabel("Filter Hi-Res")

                Button {
                    withAnimation(.snappy(duration: 0.18)) {
                        player.settings.localViewMode = player.settings.localViewMode.toggled
                    }
                } label: {
                    Image(systemName: player.settings.localViewMode == .grid ? "list.bullet" : "square.grid.2x2")
                        .foregroundStyle(colors.onBackground)
                }
                .accessibilityLabel("Toggle List or Grid View")
            }
        }
        .navigationDestination(item: $selectedGroup) { group in
            LocalCollectionDetailView(
                group: group,
                player: player,
                online: online,
                onEditTags: onEditTags
            )
        }
    }
}

// MARK: - Release-Page Collection Detail View (Album / Artist / Genre / Year / Folder / Playlist)

private struct LocalCollectionDetailView: View {
    let group: LocalNamedGroup
    let player: ReChordPlayerEngine
    let online: OnlineMusicStore?
    let onEditTags: (Song) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @State private var infoSong: Song?
    @State private var sortedSongs: [Song] = []
    @State private var availableSortFields: [LibrarySortField] = [.title]

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private func recomputeSort() {
        let option = player.settings.localSongsSort
        availableSortFields = LibrarySortEngine.availableSongFields(for: group.songs, activeField: option.field)
        sortedSongs = LibrarySortEngine.sortSongs(
            group.songs,
            by: option,
            ignoreArticles: player.settings.localIgnoreArticles
        )
    }

    var body: some View {
        let activeSongs = sortedSongs.isEmpty ? group.songs : sortedSongs
        List {
            Section {
                VStack(spacing: 14) {
                    SongArtworkView(
                        song: group.songs.first,
                        size: 168,
                        cornerRadius: group.isCircularArtwork ? 84 : 14,
                        placeholderSymbol: group.placeholderSymbol
                    )
                    .shadow(color: .black.opacity(0.22), radius: 14, y: 6)

                    VStack(spacing: 4) {
                        Text(group.title)
                            .font(.system(size: 21, weight: .bold))
                            .foregroundStyle(colors.onBackground)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)

                        HStack(spacing: 6) {
                            Text(group.subtitle)
                                .font(.system(size: 13.5))
                                .foregroundStyle(colors.onSurfaceVariant)
                            if group.isHiRes {
                                QualityBadge(text: "HI-RES", isHiRes: true)
                            } else if group.isLossless {
                                QualityBadge(text: "LOSSLESS")
                            }
                        }
                    }

                    HStack(spacing: 12) {
                        Button {
                            player.playCollection(activeSongs, startIndex: 0, shuffle: false)
                        } label: {
                            Label("Play", systemImage: "play.fill")
                        }
                        .buttonStyle(ReChordActionButtonStyle(prominent: true))

                        Button {
                            player.playCollection(activeSongs, startIndex: 0, shuffle: true)
                        } label: {
                            Label("Shuffle", systemImage: "shuffle")
                        }
                        .buttonStyle(ReChordActionButtonStyle(prominent: false))
                    }
                    .padding(.top, 4)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 12, trailing: 16))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)

                ForEach(Array(activeSongs.enumerated()), id: \.element.id) { index, song in
                    LocalTrackRow(
                        song: song,
                        list: activeSongs,
                        index: index,
                        player: player,
                        online: online,
                        colors: colors,
                        onEditTags: onEditTags,
                        onOpenSongInfo: { infoSong = $0 }
                    )
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(colors.background.ignoresSafeArea())
        .navigationTitle(group.title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            if group.songs.count > 1 {
                ToolbarItem(placement: .primaryAction) {
                    LibrarySortMenuButton(
                        scope: .songs,
                        availableFields: availableSortFields,
                        selection: Binding(
                            get: { player.settings.localSongsSort },
                            set: { player.settings.localSongsSort = $0 }
                        ),
                        colors: colors
                    )
                }
            }
        }
        .onAppear { recomputeSort() }
        .onChange(of: player.settings.localSongsSort) { _, _ in recomputeSort() }
        .onChange(of: player.settings.localIgnoreArticles) { _, _ in recomputeSort() }
        .sheet(item: $infoSong) { song in
            SongInfoSheet(song: song)
        }
    }
}

// MARK: - Song List Detail View (Songs / Hi-Res / Recently Added / Recently Played / Most Played)

private struct LocalSongListDetailView: View {
    let title: String
    let songs: [Song]
    let allowSorting: Bool
    let emptyDescription: String
    let emptySymbol: String
    let player: ReChordPlayerEngine
    let online: OnlineMusicStore?
    let onEditTags: (Song) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @State private var infoSong: Song?
    @State private var sortedSongs: [Song] = []
    @State private var availableSortFields: [LibrarySortField] = [.title]

    private func recomputeSort() {
        guard allowSorting else {
            sortedSongs = songs
            return
        }
        let option = player.settings.localSongsSort
        availableSortFields = LibrarySortEngine.availableSongFields(for: songs, activeField: option.field)
        sortedSongs = LibrarySortEngine.sortSongs(
            songs,
            by: option,
            ignoreArticles: player.settings.localIgnoreArticles
        )
    }

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        let activeSongs = sortedSongs.isEmpty ? songs : sortedSongs
        Group {
            if activeSongs.isEmpty {
                ContentUnavailableView(
                    "No \(title)",
                    systemImage: emptySymbol,
                    description: Text(emptyDescription)
                )
            } else {
                List {
                    HStack(spacing: 12) {
                        Button {
                            player.playCollection(activeSongs, startIndex: 0, shuffle: false)
                        } label: {
                            Label("Play", systemImage: "play.fill")
                        }
                        .buttonStyle(ReChordActionButtonStyle(prominent: true))

                        Button {
                            player.playCollection(activeSongs, startIndex: 0, shuffle: true)
                        } label: {
                            Label("Shuffle", systemImage: "shuffle")
                        }
                        .buttonStyle(ReChordActionButtonStyle(prominent: false))
                    }
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 10, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)

                    ForEach(Array(activeSongs.enumerated()), id: \.element.id) { index, song in
                        LocalTrackRow(
                            song: song,
                            list: activeSongs,
                            index: index,
                            player: player,
                            online: online,
                            colors: colors,
                            onEditTags: onEditTags,
                            onOpenSongInfo: { infoSong = $0 }
                        )
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle(title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            if allowSorting && !songs.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    LibrarySortMenuButton(
                        scope: .songs,
                        availableFields: availableSortFields,
                        selection: Binding(
                            get: { player.settings.localSongsSort },
                            set: { player.settings.localSongsSort = $0 }
                        ),
                        colors: colors
                    )
                }
            }
        }
        .onAppear { recomputeSort() }
        .onChange(of: songs) { _, _ in recomputeSort() }
        .onChange(of: player.settings.localSongsSort) { _, _ in recomputeSort() }
        .onChange(of: player.settings.localIgnoreArticles) { _, _ in recomputeSort() }
        .sheet(item: $infoSong) { song in
            SongInfoSheet(song: song)
        }
    }
}

// MARK: - Customize Local Hub Categories Sheet (Android LocalHubCustomizeDialog Parity)

private struct LocalHubCustomizeSheet: View {
    let settings: AppSettings
    let countProvider: (LocalMusicCategory) -> String

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    var body: some View {
        let visibleCount = settings.visibleLocalCategories.count
        NavigationStack {
            List {
                Section {
                    ForEach(LocalMusicCategory.allCases) { category in
                        let isVisible = settings.isLocalCategoryVisible(category)
                        let isLastVisible = isVisible && visibleCount <= 1
                        HStack(spacing: 12) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill((category == .hiRes ? ReChordPalette.hiResGold : colors.primary).opacity(0.12))
                                    .frame(width: 32, height: 32)
                                Image(systemName: category.systemImage)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(category == .hiRes ? ReChordPalette.hiResGold : colors.onBackground)
                            }
                            VStack(alignment: .leading, spacing: 1) {
                                Text(category.displayName)
                                    .font(.system(size: 15.5, weight: .medium))
                                    .foregroundStyle(colors.onBackground)
                                Text(countProvider(category))
                                    .font(.system(size: 12).monospacedDigit())
                                    .foregroundStyle(colors.onSurfaceVariant)
                            }
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { settings.isLocalCategoryVisible(category) },
                                set: { settings.setLocalCategoryVisible(category, $0) }
                            ))
                            .labelsHidden()
                            .tint(colors.isDark ? Color(white: 0.45) : .black)
                            .disabled(isLastVisible)
                        }
                        .listRowBackground(colors.background)
                    }
                } header: {
                    Text("Choose which categories appear in your Local Music Hub and Tabs bar.")
                        .textCase(nil)
                        .font(.system(size: 13))
                        .foregroundStyle(colors.onSurfaceVariant)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(colors.background.ignoresSafeArea())
            .navigationTitle("Customize Categories")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Reset") {
                        settings.resetLocalHubCategories()
                    }
                    .disabled(settings.localHubHiddenCategories.isEmpty)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
        .tint(colors.primary)
    }
}
