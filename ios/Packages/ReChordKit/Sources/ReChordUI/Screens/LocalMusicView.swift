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

private struct LocalFolderOpenRequest: Identifiable {
    let id = UUID()
    let folderURL: URL
}

private struct LocalTrackActions {
    let onEditTags: (Song) -> Void
    let onChangeArtwork: (Song) -> Void
    let onUploadToWebDAV: ((Song) -> Void)?
    let onRemoveFromLibrary: (Song) -> Void
    let onDeleteFromDevice: (Song) -> Void
    let onOpenFolder: (Song) -> Void
    let onOpenSongInfo: (Song) -> Void
}

// MARK: - LocalMusicView

public struct LocalMusicView: View {
    public let library: LocalLibraryStore
    public let player: ReChordPlayerEngine
    public let online: OnlineMusicStore?
    public let stats: ListeningStatsStore?
    public let remoteLibraries: RemoteLibraryStore?
    public let onOpenSettings: (() -> Void)?
    public let onOpenAccountMenu: (() -> Void)?
    public let onSwipeProfile: ((Bool) -> Bool)?
    public let popToRootToken: Int

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @Environment(\.rechordHideSystemTabBar) private var hideSystemTabBar
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    @State private var selectedTab: LocalMusicCategory = .songs
    @State private var activeHubCategory: LocalMusicCategory?
    @State private var selectedGroup: LocalNamedGroup?
    @State private var folderPickerRequest: LocalFolderPickerRequest?
    @State private var showCustomizeSheet = false
    @State private var showClearLibraryConfirm = false
    @State private var searchText = ""
    @State private var editingTagSong: Song?
    @State private var changeArtworkSong: Song?
    @State private var webdavUploadSong: Song?
    @State private var pendingDeleteSong: Song?
    @State private var openFolderRequest: LocalFolderOpenRequest?
    @State private var actionErrorMessage: String?
    @State private var artworkReloadNonce: UInt64 = 0
    @State private var infoSong: Song?
    @State private var containerWidth: CGFloat = 390
    @State private var scrollToTopToken = 0

    private var effectiveReduceMotion: Bool {
        systemReduceMotion
            || player.settings.reduceAnimation
            || player.settings.highPerformanceMode
    }

    private func openFolderPicker(initialMode: LocalMusicScanMode? = nil) {
        folderPickerRequest = LocalFolderPickerRequest(initialMode: initialMode)
    }

    private func localizedName(for category: LocalMusicCategory) -> String {
        ReChordL10n.string(category.localizationKey, fallback: category.displayName)
    }

    private var hasEnabledWebDAVServer: Bool {
        remoteLibraries?.servers.contains(where: { $0.kind == .webdav && $0.enabled }) == true
    }

    private var trackActions: LocalTrackActions {
        LocalTrackActions(
            onEditTags: { editingTagSong = $0 },
            onChangeArtwork: { changeArtworkSong = $0 },
            onUploadToWebDAV: hasEnabledWebDAVServer ? { webdavUploadSong = $0 } : nil,
            onRemoveFromLibrary: { song in
                library.removeSongFromLibrary(song)
                player.removeSongsFromQueue(matching: song)
            },
            onDeleteFromDevice: { pendingDeleteSong = $0 },
            onOpenFolder: { song in
                if let folderURL = song.localURL?.deletingLastPathComponent() {
                    openFolderRequest = LocalFolderOpenRequest(folderURL: folderURL)
                }
            },
            onOpenSongInfo: { infoSong = $0 }
        )
    }

    private func saveEmbeddedArtwork(_ jpegData: Data, for song: Song) async throws {
        guard AudioTagEditor.canEditTags(for: song), let url = song.localURL else {
            throw AudioTagEditorError.cueSplitTrackUnsupported
        }
        try await library.withFolderAccess(for: url) {
            try await AudioTagEditor.writeArtwork(jpegData, to: url, for: song)
        }
        await ArtworkCache.shared.invalidate(forAudioURL: url)
        artworkReloadNonce &+= 1
        library.refresh(minDurationSeconds: player.settings.localMinDurationSeconds)
    }

    public init(
        library: LocalLibraryStore,
        player: ReChordPlayerEngine,
        online: OnlineMusicStore? = nil,
        stats: ListeningStatsStore? = nil,
        remoteLibraries: RemoteLibraryStore? = nil,
        onOpenSettings: (() -> Void)? = nil,
        onOpenAccountMenu: (() -> Void)? = nil,
        onSwipeProfile: ((Bool) -> Bool)? = nil,
        popToRootToken: Int = 0
    ) {
        self.library = library
        self.player = player
        self.online = online
        self.stats = stats
        self.remoteLibraries = remoteLibraries
        self.onOpenSettings = onOpenSettings
        self.onOpenAccountMenu = onOpenAccountMenu
        self.onSwipeProfile = onSwipeProfile
        self.popToRootToken = popToRootToken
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
        var displayByLower: [String: String] = [:]
        var songsByLower: [String: [Song]] = [:]

        for song in allSongs {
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
        let localById = Dictionary(allSongs.map { ($0.videoId, $0) }, uniquingKeysWith: { first, _ in first })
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
        let localById = Dictionary(allSongs.map { ($0.videoId, $0) }, uniquingKeysWith: { first, _ in first })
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
                if !library.isConfigured && !library.isScanning && allSongs.isEmpty {
                    setupEmptyView
                } else if allSongs.isEmpty && library.isScanning {
                    scanningEmptyView
                } else if allSongs.isEmpty {
                    configuredEmptyView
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
            .scrollDismissesKeyboard(.interactively)
            .rechordInteractiveBackNavigation(popToRootToken: popToRootToken) {
                scrollToTopToken &+= 1
            }
            .navigationTitle(ReChordL10n.string("local_music", fallback: "Local Music"))
            #if os(iOS)
            .toolbar(hideSystemTabBar ? .hidden : .visible, for: .tabBar)
            #endif
            .searchable(
                text: $searchText,
                prompt: ReChordL10n.string("search_this_folder", fallback: "Search this folder")
            )
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    localMusicContextMenu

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
                    actions: trackActions
                )
            }
            .task {
                if !visibleCategories.contains(selectedTab), let first = visibleCategories.first {
                    selectedTab = first
                }
                if library.isConfigured && !library.isScanning && allSongs.isEmpty && player.settings.autoScanLocalOnLaunch {
                    library.refresh(minDurationSeconds: player.settings.localMinDurationSeconds)
                }
            }
            .onChange(of: player.settings.localHubHiddenCategories) { _, _ in
                if !visibleCategories.contains(selectedTab), let first = visibleCategories.first {
                    selectedTab = first
                }
            }
            .sheet(item: $folderPickerRequest) { request in
                LocalFolderPickerSheet(
                    library: library,
                    minDurationSeconds: player.settings.localMinDurationSeconds,
                    initialModeOverride: request.initialMode
                )
                .presentationDetents([.medium, .large])
            }
            .sheet(isPresented: $showCustomizeSheet) {
                LocalHubCustomizeSheet(
                    settings: player.settings,
                    countProvider: { categoryCountLabel(for: $0) }
                )
                .presentationDetents([.medium, .large])
            }
            .sheet(item: $editingTagSong) { song in
                if AudioTagEditor.canEditTags(for: song) {
                    TagEditorSheet(song: song, library: library) {
                        artworkReloadNonce &+= 1
                        library.refresh(minDurationSeconds: player.settings.localMinDurationSeconds)
                    }
                }
            }
            .sheet(item: $changeArtworkSong) { song in
                if AudioTagEditor.canEditTags(for: song) {
                    SquareCropSheet(
                        playlistTitle: song.title,
                        navigationTitle: ReChordL10n.string("change_artwork", fallback: "Change artwork")
                    ) { jpegData in
                        try await saveEmbeddedArtwork(jpegData, for: song)
                    }
                }
            }
            .sheet(item: $webdavUploadSong) { song in
                if let remoteLibraries {
                    WebDAVUploadSheet(song: song, library: library, remoteLibraries: remoteLibraries)
                }
            }
            .sheet(item: $openFolderRequest) { request in
                LocalFolderTracksSheet(folderURL: request.folderURL, library: library, player: player)
            }
            .sheet(item: $infoSong) { song in
                SongInfoSheet(song: song)
            }
            .confirmationDialog(
                ReChordL10n.string("local_delete_from_device", fallback: "Delete from device"),
                isPresented: Binding(
                    get: { pendingDeleteSong != nil },
                    set: { if !$0 { pendingDeleteSong = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let song = pendingDeleteSong, !song.isCueSplitTrack {
                    Button(
                        ReChordL10n.string("local_delete_from_device", fallback: "Delete from device"),
                        role: .destructive
                    ) {
                        let target = song
                        pendingDeleteSong = nil
                        Task { @MainActor in
                            do {
                                try await library.deleteSongFromDevice(target)
                                player.removeSongsFromQueue(matching: target)
                            } catch {
                                actionErrorMessage = error.localizedDescription
                            }
                        }
                    }
                }
                Button(ReChordL10n.string("cancel", fallback: "Cancel"), role: .cancel) {
                    pendingDeleteSong = nil
                }
            } message: {
                Text(ReChordL10n.string(
                    "delete_from_device_confirm_message",
                    fallback: "Permanently move this audio file to Trash and remove it from your library?"
                ))
            }
            .alert(
                ReChordL10n.string("error", fallback: "Error"),
                isPresented: Binding(
                    get: { actionErrorMessage != nil },
                    set: { if !$0 { actionErrorMessage = nil } }
                )
            ) {
                Button(ReChordL10n.string("ok", fallback: "OK"), role: .cancel) {}
            } message: {
                Text(actionErrorMessage ?? "")
            }
            .alert(
                ReChordL10n.string("local_clear_library_confirm_title", fallback: "Clear local music library?"),
                isPresented: $showClearLibraryConfirm
            ) {
                Button(
                    ReChordL10n.string("local_clear_library", fallback: "Clear library"),
                    role: .destructive
                ) {
                    library.clearIndex()
                }
                Button(ReChordL10n.string("cancel", fallback: "Cancel"), role: .cancel) {}
            } message: {
                Text(ReChordL10n.string(
                    "local_clear_library_confirm_message",
                    fallback: "This only clears ReChord's local index and cached thumbnails. Your audio files will not be deleted."
                ))
            }
        }
        .tint(colors.primary)
        .environment(\.rechordArtworkReloadNonce, artworkReloadNonce)
    }

    // MARK: - Top-Bar Context Menu (Android FrostedFolderMenu Parity)

    private var localMusicContextMenu: some View {
        let isHub = player.settings.localMusicLayout == .hub
        let isGrid = player.settings.localViewMode == .grid
        let canToggleHiRes = !isHub && selectedTab != .hiRes && selectedTab != .playlists

        return Menu {
            // View section (Android FrostedFolderMenu order)
            Button {
                withAnimation(.snappy(duration: 0.2)) {
                    player.settings.localMusicLayout = isHub ? .tabs : .hub
                }
            } label: {
                Label(
                    isHub
                        ? ReChordL10n.string("local_switch_to_tabs", fallback: "Switch to Tabs")
                        : ReChordL10n.string("local_switch_to_hub", fallback: "Switch to Menu"),
                    systemImage: isHub ? "list.bullet" : "square.grid.2x2"
                )
            }

            if !isHub && selectedTab.supportsGridView {
                Button {
                    withAnimation(.snappy(duration: 0.18)) {
                        player.settings.localViewMode = player.settings.localViewMode.toggled
                    }
                } label: {
                    Label(
                        isGrid
                            ? ReChordL10n.string("switch_to_list_view", fallback: "Switch to list view")
                            : ReChordL10n.string("switch_to_grid_view", fallback: "Switch to grid view"),
                        systemImage: isGrid ? "list.bullet" : "square.grid.2x2"
                    )
                }
            }

            if canToggleHiRes {
                Button {
                    withAnimation(.snappy(duration: 0.18)) {
                        player.settings.localHiResOnly.toggle()
                    }
                } label: {
                    if player.settings.localHiResOnly {
                        Label(
                            ReChordL10n.string("local_filter_hi_res_only", fallback: "Hi-Res only"),
                            systemImage: "checkmark"
                        )
                    } else {
                        Text(ReChordL10n.string("local_filter_hi_res_only", fallback: "Hi-Res only"))
                    }
                }
            }

            Divider()

            // Actions section (Android FrostedFolderMenu exact order)
            Button {
                showCustomizeSheet = true
            } label: {
                Label(
                    ReChordL10n.string("local_customize_categories", fallback: "Customize categories"),
                    systemImage: "slider.horizontal.3"
                )
            }

            if library.isConfigured {
                Button {
                    library.refresh(minDurationSeconds: player.settings.localMinDurationSeconds)
                } label: {
                    Label(
                        ReChordL10n.string("local_refresh_index", fallback: "Refresh music library"),
                        systemImage: "arrow.clockwise"
                    )
                }
                .disabled(library.isScanning)

                Button {
                    library.forceFullRescan(minDurationSeconds: player.settings.localMinDurationSeconds)
                } label: {
                    Label(
                        ReChordL10n.string("local_full_rescan", fallback: "Full rescan"),
                        systemImage: "arrow.triangle.2.circlepath"
                    )
                }
                .disabled(library.isScanning)
            }

            Button {
                openFolderPicker()
            } label: {
                Label(
                    ReChordL10n.string("local_manage_folders", fallback: "Manage folders"),
                    systemImage: "folder"
                )
            }

            if library.isConfigured {
                Button(role: .destructive) {
                    showClearLibraryConfirm = true
                } label: {
                    Label(
                        ReChordL10n.string("local_clear_library", fallback: "Clear library"),
                        systemImage: "trash"
                    )
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .foregroundStyle(colors.onBackground)
        }
        .accessibilityLabel(ReChordL10n.string("local_more_actions", fallback: "More actions"))
    }

    // MARK: - 1. Setup / Empty State (Android LocalMusicSetupView Parity)

    private var setupEmptyView: some View {
        let compactLandscape = containerWidth >= 520
        return ScrollView {
            VStack(spacing: 0) {
                Spacer(minLength: compactLandscape ? 24 : 56)

                VStack(spacing: 0) {
                    ZStack {
                        Circle()
                            .fill(colors.onBackground.opacity(0.09))
                            .frame(width: compactLandscape ? 64 : 80, height: compactLandscape ? 64 : 80)
                            .rechordGlassCircle()
                            .overlay(Circle().stroke(colors.onBackground.opacity(0.14), lineWidth: 1))

                        Image(systemName: "magnifyingglass")
                            .font(.system(size: compactLandscape ? 28 : 34, weight: .regular))
                            .foregroundStyle(colors.onBackground)
                    }

                    Text(ReChordL10n.string("local_setup_title", fallback: "Scan your local music"))
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(colors.onBackground)
                        .multilineTextAlignment(.center)
                        .padding(.top, compactLandscape ? 12 : 18)

                    Text(ReChordL10n.string(
                        "local_setup_subtitle",
                        fallback: "Choose whether to scan all audio folders on this device or pick specific folders."
                    ))
                    .font(.system(size: 14.5))
                    .foregroundStyle(colors.onSurfaceVariant)
                    .multilineTextAlignment(.center)
                    .padding(.top, 6)

                    VStack(spacing: 10) {
                        Button {
                            library.startScanAll(minDurationSeconds: player.settings.localMinDurationSeconds)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "magnifyingglass")
                                    .font(.system(size: 16, weight: .semibold))
                                Text(ReChordL10n.string("local_search_all_folders", fallback: "Search all folders"))
                                    .font(.system(size: 15, weight: .semibold))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(colors.onPrimary)
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: 50)
                            .background(colors.primary, in: Capsule())
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)

                        Button {
                            openFolderPicker(initialMode: .specificFolders)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "folder")
                                    .font(.system(size: 16, weight: .medium))
                                Text(ReChordL10n.string(
                                    "local_search_specific_folders",
                                    fallback: "Search specific folders"
                                ))
                                .font(.system(size: 15, weight: .medium))
                                .lineLimit(1)
                            }
                            .foregroundStyle(colors.onBackground)
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: 50)
                            .background(colors.onBackground.opacity(0.10), in: Capsule())
                            .overlay(Capsule().stroke(colors.onBackground.opacity(0.16), lineWidth: 1))
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.top, compactLandscape ? 16 : 24)
                }
                .frame(maxWidth: compactLandscape ? 520 : 360)

                Spacer(minLength: 48)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 20)
        }
    }

    private var scanningEmptyView: some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.large)
                .tint(colors.primary)
            Text(scanStatusText)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(colors.onBackground)
                .multilineTextAlignment(.center)
            Button {
                library.cancelScan()
            } label: {
                Text(ReChordL10n.string("local_scan_cancel", fallback: "Cancel"))
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(colors.onSurfaceVariant)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var configuredEmptyView: some View {
        let compactLandscape = containerWidth >= 520
        return ScrollView {
            VStack(spacing: 0) {
                scanProgressBanner

                Spacer(minLength: compactLandscape ? 24 : 56)

                VStack(spacing: 0) {
                    ZStack {
                        Circle()
                            .fill(colors.onBackground.opacity(0.09))
                            .frame(width: compactLandscape ? 64 : 80, height: compactLandscape ? 64 : 80)
                            .rechordGlassCircle()
                            .overlay(Circle().stroke(colors.onBackground.opacity(0.14), lineWidth: 1))

                        Image(systemName: "folder")
                            .font(.system(size: compactLandscape ? 26 : 32, weight: .semibold))
                            .foregroundStyle(colors.onBackground)
                    }

                    Spacer().frame(height: compactLandscape ? 16 : 24)

                    Text(ReChordL10n.string("no_local_audio_found", fallback: "No audio files found on this device"))
                        .font(.system(size: compactLandscape ? 19 : 21, weight: .semibold))
                        .foregroundStyle(colors.onBackground)
                        .multilineTextAlignment(.center)

                    Spacer().frame(height: 8)

                    Text(LocalFolderSummary.describe(library: library))
                        .font(.system(size: 14.5))
                        .foregroundStyle(colors.onSurfaceVariant)
                        .multilineTextAlignment(.center)
                        .lineSpacing(2)

                    Spacer().frame(height: compactLandscape ? 20 : 28)

                    Button {
                        openFolderPicker()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "folder")
                                .font(.system(size: 15, weight: .semibold))
                            Text(ReChordL10n.string("local_manage_folders", fallback: "Manage folders"))
                                .font(.system(size: 15, weight: .semibold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(colors.onPrimary)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 48)
                        .background(Capsule().fill(colors.primary))
                    }
                    .buttonStyle(.plain)

                    Spacer().frame(height: 10)

                    Button {
                        library.refresh(minDurationSeconds: player.settings.localMinDurationSeconds)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 15, weight: .medium))
                            Text(ReChordL10n.string("local_refresh_index", fallback: "Refresh music library"))
                                .font(.system(size: 15, weight: .medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(colors.onBackground)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 48)
                        .background(Capsule().fill(colors.onBackground.opacity(0.06)))
                        .overlay(Capsule().stroke(colors.outline, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
                .frame(maxWidth: 360)
                .padding(.horizontal, 28)

                Spacer(minLength: compactLandscape ? 24 : 56)
            }
            .frame(maxWidth: .infinity)
        }
        .refreshable {
            library.refresh(minDurationSeconds: player.settings.localMinDurationSeconds)
        }
    }

    private var scanStatusText: String {
        if library.scanTotalCount > 0 {
            let processed = max(1, min(library.scanProcessedCount, library.scanTotalCount))
            return ReChordL10n.format(
                "local_scan_adding_progress",
                fallback: "Adding music %1$lld out of %2$lld",
                Int64(processed),
                Int64(library.scanTotalCount)
            )
        }
        return ReChordL10n.string("local_scan_running", fallback: "Updating music library…")
    }

    // MARK: - Live Scan Progress Strip (Android LocalScanProgressBanner Parity)

    @ViewBuilder
    private var scanProgressBanner: some View {
        if library.isScanning {
            VStack(spacing: 8) {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(colors.primary)
                    Text(scanStatusText)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(colors.onBackground)
                        .lineLimit(1)
                    Spacer()
                    Button {
                        library.cancelScan()
                    } label: {
                        Text(ReChordL10n.string("local_scan_cancel", fallback: "Cancel"))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(colors.onSurfaceVariant)
                    }
                    .buttonStyle(.plain)
                }

                if library.scanTotalCount > 0 {
                    ProgressView(
                        value: Double(min(library.scanProcessedCount, library.scanTotalCount)),
                        total: Double(max(1, library.scanTotalCount))
                    )
                    .tint(colors.primary)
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
        } else if !library.expiredFolderIds.isEmpty {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.circle")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(ReChordPalette.accentRed)
                Text(ReChordL10n.string(
                    "local_folder_permission_expired",
                    fallback: "Folder access expired — re-select folder"
                ))
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(colors.onBackground)
                .lineLimit(2)
                Spacer()
                Button {
                    openFolderPicker()
                } label: {
                    Text(ReChordL10n.string("local_manage_folders", fallback: "Manage folders"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(colors.onBackground)
                }
                .buttonStyle(.plain)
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
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Color.clear
                        .frame(height: 0)
                        .id("local-hub-top")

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
                            Text(ReChordL10n.string("local_recently_added", fallback: "Recently Added"))
                                .font(.system(size: 20, weight: .bold))
                                .foregroundStyle(colors.onBackground)
                            Spacer()
                            Button {
                                activeHubCategory = .recentlyAdded
                            } label: {
                                Text(ReChordL10n.string("show_all", fallback: "Show all"))
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(colors.onSurfaceVariant)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 24)

                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(alignment: .top, spacing: 14) {
                                ForEach(Array(recentlyAddedSongs.prefix(14).enumerated()), id: \.offset) { idx, song in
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
                                            onUploadToWebDAV: trackActions.onUploadToWebDAV.map { handler in { handler(song) } },
                                            onEditTags: AudioTagEditor.canEditTags(for: song) ? { trackActions.onEditTags(song) } : nil,
                                            onChangeArtwork: AudioTagEditor.canEditTags(for: song) ? { trackActions.onChangeArtwork(song) } : nil,
                                            onRemoveFromLibrary: song.localURL != nil ? { trackActions.onRemoveFromLibrary(song) } : nil,
                                            onDeleteFromDevice: (song.localURL != nil && !song.isCueSplitTrack) ? { trackActions.onDeleteFromDevice(song) } : nil,
                                            onOpenFolder: song.localURL != nil ? { trackActions.onOpenFolder(song) } : nil,
                                            onOpenSongInfo: { trackActions.onOpenSongInfo(song) }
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
            library.refresh(minDurationSeconds: player.settings.localMinDurationSeconds)
        }
        .onChange(of: scrollToTopToken) { _, _ in
            if effectiveReduceMotion {
                proxy.scrollTo("local-hub-top", anchor: .top)
            } else {
                withAnimation(.easeOut(duration: 0.22)) {
                    proxy.scrollTo("local-hub-top", anchor: .top)
                }
            }
        }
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
                    Text(localizedName(for: category))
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
                || LocalGenreSplitter.split($0.genre).contains { $0.localizedCaseInsensitiveContains(query) }
        }
        let isEmpty = matchedArtists.isEmpty && matchedAlbums.isEmpty && matchedPlaylists.isEmpty
            && matchedFolders.isEmpty && matchedSongs.isEmpty
        let topSearchAnchorId: String? =
            !matchedArtists.isEmpty ? "local-search-artists" :
            !matchedAlbums.isEmpty ? "local-search-albums" :
            !matchedPlaylists.isEmpty ? "local-search-playlists" :
            !matchedFolders.isEmpty ? "local-search-folders" :
            !matchedSongs.isEmpty ? "local-search-songs" : nil

        return Group {
            if isEmpty {
                ContentUnavailableView.search(text: query)
            } else {
                ScrollViewReader { proxy in
                    List {
                        if !matchedArtists.isEmpty {
                            Section {
                                ForEach(matchedArtists.prefix(8)) { group in
                                    searchGroupRow(group)
                                }
                            } header: {
                                Text(ReChordL10n.string("artists", fallback: "Artists"))
                                    .id("local-search-artists")
                            }
                        }
                        if !matchedAlbums.isEmpty {
                            Section {
                                ForEach(matchedAlbums.prefix(8)) { group in
                                    searchGroupRow(group)
                                }
                            } header: {
                                Text(ReChordL10n.string("albums", fallback: "Albums"))
                                    .id("local-search-albums")
                            }
                        }
                        if !matchedPlaylists.isEmpty {
                            Section {
                                ForEach(matchedPlaylists.prefix(8)) { group in
                                    searchGroupRow(group)
                                }
                            } header: {
                                Text(ReChordL10n.string("playlists", fallback: "Playlists"))
                                    .id("local-search-playlists")
                            }
                        }
                        if !matchedFolders.isEmpty {
                            Section {
                                ForEach(matchedFolders.prefix(8)) { group in
                                    searchGroupRow(group)
                                }
                            } header: {
                                Text(ReChordL10n.string("folders", fallback: "Folders"))
                                    .id("local-search-folders")
                            }
                        }
                        if !matchedSongs.isEmpty {
                            Section {
                                ForEach(Array(matchedSongs.enumerated()), id: \.offset) { index, song in
                                    LocalTrackRow(
                                        song: song,
                                        list: matchedSongs,
                                        index: index,
                                        player: player,
                                        online: online,
                                        colors: colors,
                                        actions: trackActions
                                    )
                                }
                            } header: {
                                Text(ReChordL10n.string("songs", fallback: "Songs"))
                                    .id("local-search-songs")
                            }
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .background(colors.background)
                    .onChange(of: scrollToTopToken) { _, _ in
                        guard let topSearchAnchorId else { return }
                        if effectiveReduceMotion {
                            proxy.scrollTo(topSearchAnchorId, anchor: .top)
                        } else {
                            withAnimation(.easeOut(duration: 0.22)) {
                                proxy.scrollTo(topSearchAnchorId, anchor: .top)
                            }
                        }
                    }
                }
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
                                Text(localizedName(for: category))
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

            if selectedTab != .hiRes && selectedTab != .playlists {
                Button {
                    withAnimation(.snappy(duration: 0.18)) {
                        player.settings.localHiResOnly.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "hifispeaker")
                            .font(.system(size: 11, weight: .semibold))
                        Text(ReChordL10n.string("local_tab_hi_res", fallback: "Hi-Res"))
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
                .accessibilityLabel(
                    player.settings.localViewMode == .grid
                        ? ReChordL10n.string("switch_to_list_view", fallback: "Switch to list view")
                        : ReChordL10n.string("switch_to_grid_view", fallback: "Switch to grid view")
                )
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
                    onManageFolders: { openFolderPicker() }
                )
            } else {
                LocalCollectionBrowseContent(
                    groups: groups,
                    emptyTitle: "No \(localizedName(for: selectedTab)) Found",
                    emptySymbol: selectedTab.systemImage,
                    viewMode: player.settings.localViewMode,
                    gridColumnCount: gridColumnCount,
                    colors: colors,
                    ignoreArticles: player.settings.localIgnoreArticles,
                    hapticsEnabled: player.settings.hapticFeedback,
                    showAlphabetIndex: selectedTab != .years,
                    onSelectGroup: { selectedGroup = $0 }
                )
            }
        } else {
            let raw = songsForCategory(selectedTab, hiResFilter: player.settings.localHiResOnly)
            let isSortableTab = selectedTab == .songs || selectedTab == .hiRes
            let sorted: [Song] = {
                if isSortableTab {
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
                    "No \(localizedName(for: selectedTab))",
                    systemImage: selectedTab.systemImage,
                    description: Text(emptyDescription(for: selectedTab))
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let indexModel: AlphabetIndexModel = {
                    guard isSortableTab,
                          AlphabetIndexModel.supportsQuickJump(for: player.settings.localSongsSort.field) else {
                        return AlphabetIndexModel(sections: [])
                    }
                    let labels = sorted.map { AlphabetIndexModel.label(for: $0, field: player.settings.localSongsSort.field) }
                    return AlphabetIndexModel.build(
                        from: labels,
                        ignoreArticles: player.settings.localIgnoreArticles
                    )
                }()
                ScrollViewReader { proxy in
                    List {
                        Section {
                            playShuffleBar(songs: sorted)
                                .id("local-tabs-songs-top")
                                .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
                                .listRowBackground(Color.clear)
                                .listRowSeparator(.hidden)

                            ForEach(Array(sorted.enumerated()), id: \.offset) { index, song in
                                LocalTrackRow(
                                    song: song,
                                    list: sorted,
                                    index: index,
                                    player: player,
                                    online: online,
                                    colors: colors,
                                    actions: trackActions
                                )
                                .id(index)
                                .padding(.trailing, indexModel.isEmpty ? 0 : 22)
                            }
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .background(colors.background)
                    .overlay(alignment: .trailing) {
                        AlphabetQuickJumpRail(
                            model: indexModel,
                            colors: colors,
                            hapticsEnabled: player.settings.hapticFeedback
                        ) { section in
                            proxy.scrollTo(section.firstItemIndex, anchor: .top)
                        }
                    }
                    .onChange(of: scrollToTopToken) { _, _ in
                        if effectiveReduceMotion {
                            proxy.scrollTo("local-tabs-songs-top", anchor: .top)
                        } else {
                            withAnimation(.easeOut(duration: 0.22)) {
                                proxy.scrollTo("local-tabs-songs-top", anchor: .top)
                            }
                        }
                    }
                }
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
                actions: trackActions,
                onManageFolders: { openFolderPicker() }
            )
        } else {
            LocalSongListDetailView(
                title: localizedName(for: category),
                songs: songsForCategory(category, hiResFilter: false),
                allowSorting: category == .songs || category == .hiRes,
                emptyDescription: emptyDescription(for: category),
                emptySymbol: category.systemImage,
                player: player,
                online: online,
                actions: trackActions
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
            return ReChordL10n.string("local_recently_played_empty", fallback: "No recently played songs yet")
        case .mostPlayed:
            return ReChordL10n.string("local_most_played_empty", fallback: "No play history yet")
        default:
            return ReChordL10n.string("no_local_audio_found", fallback: "No audio files found on this device")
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
    let actions: LocalTrackActions
    var isSelecting: Bool = false
    var isSelected: Bool = false
    var onToggleSelect: (() -> Void)? = nil
    var onEnterSelect: (() -> Void)? = nil

    var body: some View {
        let canEdit = AudioTagEditor.canEditTags(for: song)
        let isLocal = song.localURL != nil
        let canDelete = isLocal && !song.isCueSplitTrack
        let uploadHandler: (() -> Void)? = (isLocal && !song.isCueSplitTrack)
            ? actions.onUploadToWebDAV.map { handler in { handler(song) } }
            : nil

        HStack(spacing: 10) {
            Button {
                if isSelecting, let onToggleSelect {
                    onToggleSelect()
                } else {
                    player.playCollection(list, startIndex: index, shuffle: false)
                }
            } label: {
                HStack(spacing: 12) {
                    if isSelecting {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 20, weight: .medium))
                            .foregroundStyle(isSelected ? colors.primary : colors.onSurfaceVariant)
                    }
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

            if !isSelecting {
                SongRowOverflowButton(
                    song: song,
                    player: player,
                    online: online,
                    colors: colors,
                    onSelectSongs: onEnterSelect,
                    onUploadToWebDAV: uploadHandler,
                    onEditTags: canEdit ? { actions.onEditTags(song) } : nil,
                    onChangeArtwork: canEdit ? { actions.onChangeArtwork(song) } : nil,
                    onRemoveFromLibrary: isLocal ? { actions.onRemoveFromLibrary(song) } : nil,
                    onDeleteFromDevice: canDelete ? { actions.onDeleteFromDevice(song) } : nil,
                    onOpenFolder: isLocal ? { actions.onOpenFolder(song) } : nil,
                    onOpenSongInfo: { actions.onOpenSongInfo(song) }
                )
            }
        }
        .listRowBackground(isSelecting && isSelected ? colors.surfaceContainerHigh : colors.background)
        .contextMenu {
            if !isSelecting {
                SongActionsMenuItems(
                    song: song,
                    player: player,
                    online: online,
                    onSelectSongs: onEnterSelect,
                    onUploadToWebDAV: uploadHandler,
                    onEditTags: canEdit ? { actions.onEditTags(song) } : nil,
                    onChangeArtwork: canEdit ? { actions.onChangeArtwork(song) } : nil,
                    onRemoveFromLibrary: isLocal ? { actions.onRemoveFromLibrary(song) } : nil,
                    onDeleteFromDevice: canDelete ? { actions.onDeleteFromDevice(song) } : nil,
                    onOpenFolder: isLocal ? { actions.onOpenFolder(song) } : nil,
                    onOpenSongInfo: { actions.onOpenSongInfo(song) }
                )
            }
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
    var ignoreArticles: LocalIgnoreArticlesMode = .none
    var hapticsEnabled: Bool = true
    var showAlphabetIndex: Bool = true
    let onSelectGroup: (LocalNamedGroup) -> Void

    private var alphabetIndexModel: AlphabetIndexModel {
        guard showAlphabetIndex else { return AlphabetIndexModel(sections: []) }
        return AlphabetIndexModel.build(
            from: groups.map(\.title),
            ignoreArticles: ignoreArticles
        )
    }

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
            let indexModel = alphabetIndexModel
            ScrollViewReader { proxy in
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
                        .padding(.trailing, indexModel.isEmpty ? 0 : 22)
                        .listRowBackground(colors.background)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .background(colors.background)
                .overlay(alignment: .trailing) {
                    AlphabetQuickJumpRail(
                        model: indexModel,
                        colors: colors,
                        hapticsEnabled: hapticsEnabled
                    ) { section in
                        if groups.indices.contains(section.firstItemIndex) {
                            proxy.scrollTo(groups[section.firstItemIndex].id, anchor: .top)
                        }
                    }
                }
            }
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
    let onManageFolders: () -> Void

    var body: some View {
        List {
            if !groups.isEmpty {
                Section(ReChordL10n.string("folders", fallback: "Folders")) {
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
            } else {
                Section {
                    Text(ReChordL10n.string("no_local_folders", fallback: "No folders with music in them"))
                        .font(.system(size: 14))
                        .foregroundStyle(colors.onSurfaceVariant)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 20)
                        .listRowBackground(colors.background)
                }
            }

            Section(ReChordL10n.string("local_music_folder", fallback: "Local music folder")) {
                let displayedBookmarks: [BookmarkedFolder] = library.scanMode == .specificFolders
                    ? library.bookmarkedFolders
                    : library.bookmarkedFolders.filter {
                        !$0.isBuiltInDocuments && $0.id != BookmarkedFolder.builtInDocumentsID
                    }

                if library.scanMode != .specificFolders {
                    Label(LocalFolderSummary.builtInFolderDisplayName, systemImage: "iphone")
                        .foregroundStyle(colors.onSurfaceVariant)
                        .listRowBackground(colors.background)
                }

                ForEach(displayedBookmarks) { folder in
                    Label(folder.displayName, systemImage: "folder")
                        .foregroundStyle(colors.onBackground)
                        .listRowBackground(colors.background)
                }
                .onDelete { offsets in
                    let ids = Set(offsets.compactMap { idx in
                        displayedBookmarks.indices.contains(idx) ? displayedBookmarks[idx].id : nil
                    })
                    library.removeFolders(ids: ids)
                }

                Button(action: onManageFolders) {
                    Label(
                        ReChordL10n.string("local_manage_folders", fallback: "Manage folders"),
                        systemImage: "folder.badge.gearshape"
                    )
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
    let actions: LocalTrackActions
    let onManageFolders: () -> Void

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

    private var localizedCategoryTitle: String {
        ReChordL10n.string(category.localizationKey, fallback: category.displayName)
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
                    onManageFolders: onManageFolders
                )
            } else {
                LocalCollectionBrowseContent(
                    groups: displayedGroups,
                    emptyTitle: "No \(localizedCategoryTitle) Found",
                    emptySymbol: category.systemImage,
                    viewMode: player.settings.localViewMode,
                    gridColumnCount: gridColumnCount,
                    colors: colors,
                    ignoreArticles: player.settings.localIgnoreArticles,
                    hapticsEnabled: player.settings.hapticFeedback,
                    showAlphabetIndex: category != .years,
                    onSelectGroup: { selectedGroup = $0 }
                )
            }
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle(localizedCategoryTitle)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Menu {
                    Button {
                        withAnimation(.snappy(duration: 0.18)) {
                            player.settings.localViewMode = player.settings.localViewMode.toggled
                        }
                    } label: {
                        let isGrid = player.settings.localViewMode == .grid
                        Label(
                            isGrid
                                ? ReChordL10n.string("switch_to_list_view", fallback: "Switch to list view")
                                : ReChordL10n.string("switch_to_grid_view", fallback: "Switch to grid view"),
                            systemImage: isGrid ? "list.bullet" : "square.grid.2x2"
                        )
                    }

                    if category != .playlists {
                        Button {
                            withAnimation(.snappy(duration: 0.18)) {
                                hiResOnly.toggle()
                            }
                        } label: {
                            if hiResOnly {
                                Label(
                                    ReChordL10n.string("local_filter_hi_res_only", fallback: "Hi-Res only"),
                                    systemImage: "checkmark"
                                )
                            } else {
                                Text(ReChordL10n.string("local_filter_hi_res_only", fallback: "Hi-Res only"))
                            }
                        }
                    }

                    if category == .folders {
                        Divider()
                        Button(action: onManageFolders) {
                            Label(
                                ReChordL10n.string("local_manage_folders", fallback: "Manage folders"),
                                systemImage: "folder"
                            )
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .foregroundStyle(colors.onBackground)
                }
                .accessibilityLabel(ReChordL10n.string("local_more_actions", fallback: "More actions"))
            }
        }
        .navigationDestination(item: $selectedGroup) { group in
            LocalCollectionDetailView(
                group: group,
                player: player,
                online: online,
                actions: actions
            )
        }
    }
}

// MARK: - Release-Page Collection Detail View (Album / Artist / Genre / Year / Folder / Playlist)

private struct LocalCollectionDetailView: View {
    let group: LocalNamedGroup
    let player: ReChordPlayerEngine
    let online: OnlineMusicStore?
    let actions: LocalTrackActions

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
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
        let useFullBleed = player.settings.fullBleedDetailArtwork
        List {
            Section {
                DetailHeroHeader(
                    song: group.songs.first,
                    remoteURL: nil,
                    title: group.title,
                    isCircular: group.isCircularArtwork,
                    placeholderSymbol: group.placeholderSymbol,
                    framedSize: 168,
                    fullBleed: useFullBleed,
                    meshBackground: player.settings.detailMeshBackground,
                    reduceDynamicBlur: player.settings.reduceDynamicBlur,
                    colors: colors
                ) {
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
                } actionsContent: {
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
                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 12, trailing: 0))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)

                ForEach(Array(activeSongs.enumerated()), id: \.offset) { index, song in
                    LocalTrackRow(
                        song: song,
                        list: activeSongs,
                        index: index,
                        player: player,
                        online: online,
                        colors: colors,
                        actions: actions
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
    let actions: LocalTrackActions

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @State private var sortedSongs: [Song] = []
    @State private var availableSortFields: [LibrarySortField] = [.title]
    @State private var isSelecting = false
    @State private var selectedSongIds: Set<String> = []

    private var activeSongs: [Song] {
        sortedSongs.isEmpty ? songs : sortedSongs
    }

    private var alphabetIndexModel: AlphabetIndexModel {
        guard allowSorting,
              AlphabetIndexModel.supportsQuickJump(for: player.settings.localSongsSort.field) else {
            return AlphabetIndexModel(sections: [])
        }
        let labels = activeSongs.map { AlphabetIndexModel.label(for: $0, field: player.settings.localSongsSort.field) }
        return AlphabetIndexModel.build(
            from: labels,
            ignoreArticles: player.settings.localIgnoreArticles
        )
    }

    private var selectedSongs: [Song] {
        activeSongs.filter { selectedSongIds.contains($0.id) }
    }

    private func enterSelection(with song: Song) {
        isSelecting = true
        selectedSongIds = [song.id]
    }

    private func exitSelection() {
        isSelecting = false
        selectedSongIds.removeAll()
    }

    private func toggleSelection(for song: Song) {
        if selectedSongIds.contains(song.id) {
            selectedSongIds.remove(song.id)
        } else {
            selectedSongIds.insert(song.id)
        }
    }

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
        let currentSongs = activeSongs
        let indexModel = alphabetIndexModel
        VStack(spacing: 0) {
            Group {
                if currentSongs.isEmpty {
                    ContentUnavailableView(
                        "No \(title)",
                        systemImage: emptySymbol,
                        description: Text(emptyDescription)
                    )
                } else {
                    ScrollViewReader { proxy in
                        List {
                            HStack(spacing: 12) {
                                Button {
                                    player.playCollection(currentSongs, startIndex: 0, shuffle: false)
                                } label: {
                                    Label("Play", systemImage: "play.fill")
                                }
                                .buttonStyle(ReChordActionButtonStyle(prominent: true))

                                Button {
                                    player.playCollection(currentSongs, startIndex: 0, shuffle: true)
                                } label: {
                                    Label("Shuffle", systemImage: "shuffle")
                                }
                                .buttonStyle(ReChordActionButtonStyle(prominent: false))
                            }
                            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 10, trailing: 16))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)

                            ForEach(Array(currentSongs.enumerated()), id: \.offset) { index, song in
                                LocalTrackRow(
                                    song: song,
                                    list: currentSongs,
                                    index: index,
                                    player: player,
                                    online: online,
                                    colors: colors,
                                    actions: actions,
                                    isSelecting: isSelecting,
                                    isSelected: selectedSongIds.contains(song.id),
                                    onToggleSelect: { toggleSelection(for: song) },
                                    onEnterSelect: { enterSelection(with: song) }
                                )
                                .id(index)
                                .padding(.trailing, indexModel.isEmpty ? 0 : 22)
                            }
                        }
                        .listStyle(.plain)
                        .scrollContentBackground(.hidden)
                        .overlay(alignment: .trailing) {
                            AlphabetQuickJumpRail(
                                model: indexModel,
                                colors: colors,
                                hapticsEnabled: player.settings.hapticFeedback
                            ) { section in
                                proxy.scrollTo(section.firstItemIndex, anchor: .top)
                            }
                        }
                    }
                }
            }

            if isSelecting && !currentSongs.isEmpty {
                localSelectionBar(colors: colors)
            }
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle(isSelecting ? "\(selectedSongs.count) selected" : title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            if isSelecting {
                ToolbarItem(placement: .primaryAction) {
                    let allSelected = !currentSongs.isEmpty && currentSongs.allSatisfy { selectedSongIds.contains($0.id) }
                    Button(
                        allSelected
                            ? ReChordL10n.string("deselect_all", fallback: "Deselect All")
                            : ReChordL10n.string("select_all", fallback: "Select All")
                    ) {
                        if allSelected {
                            selectedSongIds.removeAll()
                        } else {
                            selectedSongIds = Set(currentSongs.map(\.id))
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(ReChordL10n.string("done", fallback: "Done")) {
                        exitSelection()
                    }
                }
            } else if allowSorting && !songs.isEmpty {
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
        .onChange(of: songs) { _, updatedSongs in
            recomputeSort()
            let validIds = Set(updatedSongs.map(\.id))
            selectedSongIds.formIntersection(validIds)
            if updatedSongs.isEmpty {
                exitSelection()
            }
        }
        .onChange(of: player.settings.localSongsSort) { _, _ in recomputeSort() }
        .onChange(of: player.settings.localIgnoreArticles) { _, _ in recomputeSort() }
    }

    @ViewBuilder
    private func localSelectionBar(colors: ReChordColors) -> some View {
        let chosen = selectedSongs
        let disabled = chosen.isEmpty
        HStack(spacing: 10) {
            Button {
                for song in chosen.reversed() {
                    player.playNext(song)
                }
                exitSelection()
            } label: {
                Label(ReChordL10n.string("play_next", fallback: "Play next"), systemImage: "text.insert")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(colors.onBackground)
                    .frame(maxWidth: .infinity, minHeight: 40)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(colors.surfaceVariant)
                    )
            }
            .buttonStyle(.plain)
            .disabled(disabled)

            Button {
                for song in chosen {
                    player.addToQueue(song)
                }
                exitSelection()
            } label: {
                Label(ReChordL10n.string("add_to_queue", fallback: "Add to queue"), systemImage: "text.append")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(colors.onPrimary)
                    .frame(maxWidth: .infinity, minHeight: 40)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(colors.primary)
                    )
            }
            .buttonStyle(.plain)
            .disabled(disabled)
        }
        .opacity(disabled ? 0.45 : 1.0)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(
            colors.background.overlay(alignment: .top) {
                Rectangle().fill(colors.outline.opacity(0.45)).frame(height: 0.5)
            }
        )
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
                                Text(ReChordL10n.string(category.localizationKey, fallback: category.displayName))
                                    .font(.system(size: 15.5, weight: .medium))
                                    .foregroundStyle(colors.onBackground)
                                Text(countProvider(category))
                                    .font(.system(size: 12).monospacedDigit())
                                    .foregroundStyle(colors.onSurfaceVariant)
                            }
                            Spacer()
                            Toggle(ReChordL10n.string(category.localizationKey, fallback: category.displayName), isOn: Binding(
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
                    Text(ReChordL10n.string(
                        "local_customize_categories_subtitle",
                        fallback: "Choose which categories appear in Local Music"
                    ))
                        .textCase(nil)
                        .font(.system(size: 13))
                        .foregroundStyle(colors.onSurfaceVariant)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(colors.background.ignoresSafeArea())
            .navigationTitle(ReChordL10n.string("local_customize_categories", fallback: "Customize categories"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(ReChordL10n.string("reset_order", fallback: "Reset")) {
                        settings.resetLocalHubCategories()
                    }
                    .disabled(settings.localHubHiddenCategories.isEmpty)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(ReChordL10n.string("done", fallback: "Done")) { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
        .tint(colors.primary)
    }
}
