// ReChordUI — Local Music Hub & Tabs Browser (Android LocalMusicHub.kt, LocalFolder.kt,
// LocalFolderChrome.kt, LocalMusicDialogs.kt & LocalMusicViewPrefs.kt parity).
// Adaptive Sony Walkman-inspired tile grid (12 customizable categories), live grouped Hub search,
// Classic Tabs mode with List/Grid toggle + Hi-Res filter pill, and release-page detail views.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordNetwork
import ReChordDesignSystem
import ReChordPlayerUI
import SwiftUI

// MARK: - Grouped Local Collection Model

struct LocalNamedGroup: Identifiable, Hashable {
    let id: String
    let title: String
    let subtitle: String
    let songs: [Song]
    let isCircularArtwork: Bool
    let placeholderSymbol: String
    let isHiRes: Bool
    let isLossless: Bool

    var isLocalArtistGroup: Bool {
        FavoriteLocalArtist.isValidArtistBrowseId(id)
    }

    var asFavoriteLocalArtist: FavoriteLocalArtist {
        FavoriteLocalArtist(browseId: id, title: title, thumbnailUrl: nil)
    }
}

struct LocalFolderOpenRequest: Identifiable {
    let id = UUID()
    let folderURL: URL
}

struct LocalTrackActions {
    let onEditTags: (Song) -> Void
    let onChangeArtwork: (Song) -> Void
    let onSaveLyrics: (Song) -> Void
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

    @Environment(\.colorScheme) var colorScheme
    @Environment(\.rechordThemePreference) var themePreference
    @Environment(\.rechordHideSystemTabBar) var hideSystemTabBar
    @Environment(\.accessibilityReduceMotion) var systemReduceMotion

    @State var selectedTab: LocalMusicCategory = .songs
    @State var activeHubCategory: LocalMusicCategory?
    @State var selectedGroup: LocalNamedGroup?
    @State var folderPickerRequest: LocalFolderPickerRequest?
    @State var showCustomizeSheet = false
    @State var showClearLibraryConfirm = false
    @State var searchText = ""
    @State var editingTagSong: Song?
    @State var changeArtworkSong: Song?
    @State var saveLyricsSong: Song?
    @State var webdavUploadSong: Song?
    @State var pendingDeleteSong: Song?
    @State var openFolderRequest: LocalFolderOpenRequest?
    @State var actionErrorMessage: String?
    @State var artworkReloadNonce: UInt64 = 0
    @State var infoSong: Song?
    @State var containerWidth: CGFloat = 390
    @State var scrollToTopToken = 0

    var effectiveReduceMotion: Bool {
        systemReduceMotion
            || player.settings.reduceAnimation
            || player.settings.highPerformanceMode
    }

    func openFolderPicker(initialMode: LocalMusicScanMode? = nil) {
        folderPickerRequest = LocalFolderPickerRequest(initialMode: initialMode)
    }

    func localizedName(for category: LocalMusicCategory) -> String {
        ReChordL10n.string(category.localizationKey, fallback: category.displayName)
    }

    var hasEnabledWebDAVServer: Bool {
        remoteLibraries?.servers.contains(where: { $0.kind == .webdav && $0.enabled }) == true
    }

    var trackActions: LocalTrackActions {
        LocalTrackActions(
            onEditTags: { editingTagSong = $0 },
            onChangeArtwork: { changeArtworkSong = $0 },
            onSaveLyrics: { saveLyricsSong = $0 },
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

    func saveEmbeddedArtwork(_ jpegData: Data, for song: Song) async throws {
        guard AudioTagEditor.canEditTags(for: song), let url = song.localURL else {
            throw AudioTagEditorError.cueSplitTrackUnsupported
        }
        try await library.withFolderAccess(for: url) {
            try await AudioTagEditor.writeArtwork(jpegData, to: url, for: song)
        }
        await ArtworkCache.shared.invalidate(forAudioURL: url)
        artworkReloadNonce &+= 1
        library.refresh(minDurationSeconds: player.settings.effectiveLocalMinDurationSeconds)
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

    var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    var hubColumnCount: Int {
        if containerWidth >= 840 { return 4 }
        if containerWidth >= 560 { return 3 }
        return 2
    }

    var gridColumnCount: Int {
        if containerWidth >= 840 { return 4 }
        if containerWidth >= 560 { return 3 }
        return 2
    }

    var visibleCategories: [LocalMusicCategory] {
        player.settings.visibleLocalCategories
    }

    var allSongs: [Song] {
        library.snapshot.songs
    }

    var hiResSongs: [Song] {
        allSongs.filter { $0.isHiRes || $0.isLossless }
    }

    var artistGroups: [LocalNamedGroup] {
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

    var albumArtistGroups: [LocalNamedGroup] {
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

    var albumGroups: [LocalNamedGroup] {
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

    var genreGroups: [LocalNamedGroup] {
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

    var yearGroups: [LocalNamedGroup] {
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

    var folderGroups: [LocalNamedGroup] {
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

    var playlistGroups: [LocalNamedGroup] {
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

    var recentlyAddedSongs: [Song] {
        allSongs.sorted { ($0.dateAdded ?? .distantPast) > ($1.dateAdded ?? .distantPast) }
    }

    var recentlyPlayedLocalSongs: [Song] {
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

    var mostPlayedLocalSongs: [Song] {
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

    func categoryCountLabel(for category: LocalMusicCategory) -> String {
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

    func songsForCategory(_ category: LocalMusicCategory, hiResFilter: Bool) -> [Song] {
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

    func groupsForCategory(_ category: LocalMusicCategory, hiResFilter: Bool) -> [LocalNamedGroup] {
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

    func sortGroups(_ groups: [LocalNamedGroup], for category: LocalMusicCategory) -> [LocalNamedGroup] {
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
                    library.refresh(minDurationSeconds: player.settings.effectiveLocalMinDurationSeconds)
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
                    minDurationSeconds: player.settings.effectiveLocalMinDurationSeconds,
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
                        library.refresh(minDurationSeconds: player.settings.effectiveLocalMinDurationSeconds)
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
            .sheet(item: $saveLyricsSong) { song in
                SaveLocalLyricsSheet(
                    song: song,
                    library: library,
                    isLocalOnlyMode: player.settings.appMode == .localOnly
                )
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

}
