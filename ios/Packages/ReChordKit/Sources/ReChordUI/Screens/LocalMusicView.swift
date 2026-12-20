// ReChordUI — Local Music Hub (Android LocalMusicHub.kt + Apple Music monochrome grammar).
// Supports both Hub layout (Songs · Hi-Res · Albums · Artists · Folders + Recently Added)
// and Tabs layout, with universal SongActionsMenu and top-right Settings button.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordNetwork
import SwiftUI
import UniformTypeIdentifiers

public struct LocalMusicView: View {
    public let library: LocalLibraryStore
    public let player: ReChordPlayerEngine
    public let online: OnlineMusicStore?
    public let onOpenSettings: (() -> Void)?
    public let onOpenAccountMenu: (() -> Void)?
    public let onSwipeProfile: ((Bool) -> Bool)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    @State private var selectedSegment = 0
    @State private var showFolderPicker = false
    @State private var searchText = ""
    @State private var editingTagSong: Song?
    @State private var infoSong: Song?
    @State private var sortedTabSongs: [Song] = []
    @State private var sortedTabAlbums: [LocalAlbumGroup] = []
    @State private var sortedTabFolders: [BookmarkedFolder] = []
    @State private var tabSongSortFields: [LibrarySortField] = [.title]
    @State private var tabAlbumSortFields: [LibrarySortField] = [.title]
    @State private var tabFolderSortFields: [LibrarySortField] = [.title]

    public init(
        library: LocalLibraryStore,
        player: ReChordPlayerEngine,
        online: OnlineMusicStore? = nil,
        onOpenSettings: (() -> Void)? = nil,
        onOpenAccountMenu: (() -> Void)? = nil,
        onSwipeProfile: ((Bool) -> Bool)? = nil
    ) {
        self.library = library
        self.player = player
        self.online = online
        self.onOpenSettings = onOpenSettings
        self.onOpenAccountMenu = onOpenAccountMenu
        self.onSwipeProfile = onSwipeProfile
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private var filteredSongs: [Song] {
        let all = library.snapshot.songs
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return all }
        return all.filter {
            $0.title.localizedCaseInsensitiveContains(q)
                || $0.artist.localizedCaseInsensitiveContains(q)
                || ($0.albumName?.localizedCaseInsensitiveContains(q) ?? false)
        }
    }

    private var hiResSongs: [Song] {
        library.snapshot.songs.filter { $0.isHiRes || $0.isLossless }
    }

    private var artistGroups: [(artist: String, songs: [Song])] {
        let grouped = Dictionary(grouping: library.snapshot.songs) { $0.artist.isEmpty ? "Unknown Artist" : $0.artist }
        return grouped
            .map { (artist: $0.key, songs: $0.value) }
            .sorted { $0.artist.localizedCaseInsensitiveCompare($1.artist) == .orderedAscending }
    }

    private var recentlyAddedSongs: [Song] {
        library.snapshot.songs
            .sorted { ($0.dateAdded ?? .distantPast) > ($1.dateAdded ?? .distantPast) }
    }

    private func recomputeTabSorts() {
        let ignore = player.settings.localIgnoreArticles
        let songsSource = filteredSongs
        let songOpt = player.settings.localSongsSort
        tabSongSortFields = LibrarySortEngine.availableSongFields(for: songsSource, activeField: songOpt.field)
        sortedTabSongs = LibrarySortEngine.sortSongs(songsSource, by: songOpt, ignoreArticles: ignore)

        let albumsSource = library.snapshot.albums
        let albumOpt = player.settings.localAlbumsSort
        tabAlbumSortFields = LibrarySortEngine.availableCollectionFields(
            names: albumsSource.map(\.title),
            artists: albumsSource.map(\.artist),
            trackCounts: albumsSource.map { $0.songs.count },
            activeField: albumOpt.field
        )
        sortedTabAlbums = Self.sortAlbums(albumsSource, by: albumOpt, ignoreArticles: ignore)

        let foldersSource = library.bookmarkedFolders
        let folderOpt = player.settings.localFoldersSort
        tabFolderSortFields = LibrarySortEngine.availableCollectionFields(
            names: foldersSource.map(\.displayName),
            activeField: folderOpt.field
        )
        sortedTabFolders = Self.sortFolders(foldersSource, by: folderOpt, ignoreArticles: ignore)
    }

    fileprivate static func sortAlbums(
        _ albums: [LocalAlbumGroup],
        by option: LibrarySortOption,
        ignoreArticles: LocalIgnoreArticlesMode
    ) -> [LocalAlbumGroup] {
        guard albums.count > 1 else { return albums }
        let ascending = option.direction == .ascending
        return albums.sorted { lhs, rhs in
            let cmp: ComparisonResult
            switch option.field {
            case .artist:
                let a = LibrarySortEngine.sortKey(lhs.artist, ignoreArticles: ignoreArticles)
                    .localizedCaseInsensitiveCompare(LibrarySortEngine.sortKey(rhs.artist, ignoreArticles: ignoreArticles))
                cmp = a != .orderedSame ? a : LibrarySortEngine.sortKey(lhs.title, ignoreArticles: ignoreArticles)
                    .localizedCaseInsensitiveCompare(LibrarySortEngine.sortKey(rhs.title, ignoreArticles: ignoreArticles))
            case .trackCount:
                cmp = lhs.songs.count == rhs.songs.count ? .orderedSame : (lhs.songs.count < rhs.songs.count ? .orderedAscending : .orderedDescending)
            default:
                cmp = LibrarySortEngine.sortKey(lhs.title, ignoreArticles: ignoreArticles)
                    .localizedCaseInsensitiveCompare(LibrarySortEngine.sortKey(rhs.title, ignoreArticles: ignoreArticles))
            }
            return ascending ? (cmp == .orderedAscending) : (cmp == .orderedDescending)
        }
    }

    fileprivate static func sortArtists(
        _ artists: [(artist: String, songs: [Song])],
        by option: LibrarySortOption,
        ignoreArticles: LocalIgnoreArticlesMode
    ) -> [(artist: String, songs: [Song])] {
        guard artists.count > 1 else { return artists }
        let ascending = option.direction == .ascending
        return artists.sorted { lhs, rhs in
            let cmp: ComparisonResult
            switch option.field {
            case .trackCount:
                if lhs.songs.count != rhs.songs.count {
                    cmp = lhs.songs.count < rhs.songs.count ? .orderedAscending : .orderedDescending
                } else {
                    cmp = LibrarySortEngine.sortKey(lhs.artist, ignoreArticles: ignoreArticles)
                        .localizedCaseInsensitiveCompare(LibrarySortEngine.sortKey(rhs.artist, ignoreArticles: ignoreArticles))
                }
            default:
                cmp = LibrarySortEngine.sortKey(lhs.artist, ignoreArticles: ignoreArticles)
                    .localizedCaseInsensitiveCompare(LibrarySortEngine.sortKey(rhs.artist, ignoreArticles: ignoreArticles))
            }
            return ascending ? (cmp == .orderedAscending) : (cmp == .orderedDescending)
        }
    }

    fileprivate static func sortFolders(
        _ folders: [BookmarkedFolder],
        by option: LibrarySortOption,
        ignoreArticles: LocalIgnoreArticlesMode
    ) -> [BookmarkedFolder] {
        guard folders.count > 1 else { return folders }
        return folders.sorted { lhs, rhs in
            LibrarySortEngine.compareStrings(
                lhs.displayName,
                rhs.displayName,
                ignoreArticles: ignoreArticles,
                direction: option.direction
            )
        }
    }

    public var body: some View {
        NavigationStack {
            Group {
                if library.snapshot.songs.isEmpty && !library.isScanning {
                    emptyStateView
                } else if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    filteredSearchList
                } else if player.settings.localMusicLayout == .hub {
                    hubLayout
                } else {
                    tabsLayout
                }
            }
            .background(colors.background.ignoresSafeArea())
            .navigationTitle("Local Music")
            .searchable(text: $searchText, prompt: "Filter tracks or artists")
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    if player.settings.localMusicLayout == .tabs && !library.snapshot.songs.isEmpty {
                        if selectedSegment == 0 {
                            LibrarySortMenuButton(
                                scope: .songs,
                                availableFields: tabSongSortFields,
                                selection: Binding(
                                    get: { player.settings.localSongsSort },
                                    set: { player.settings.localSongsSort = $0 }
                                ),
                                colors: colors
                            )
                        } else if selectedSegment == 1 {
                            LibrarySortMenuButton(
                                scope: .albums,
                                availableFields: tabAlbumSortFields,
                                selection: Binding(
                                    get: { player.settings.localAlbumsSort },
                                    set: { player.settings.localAlbumsSort = $0 }
                                ),
                                colors: colors
                            )
                        } else if !library.bookmarkedFolders.isEmpty {
                            LibrarySortMenuButton(
                                scope: .folders,
                                availableFields: tabFolderSortFields,
                                selection: Binding(
                                    get: { player.settings.localFoldersSort },
                                    set: { player.settings.localFoldersSort = $0 }
                                ),
                                colors: colors
                            )
                        }
                    }

                    Button {
                        library.refresh()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .foregroundStyle(colors.onBackground)
                    }
                    .disabled(library.isScanning)
                    .accessibilityLabel("Rescan Local Folders")

                    Button {
                        showFolderPicker = true
                    } label: {
                        Image(systemName: "folder.badge.plus")
                            .foregroundStyle(colors.onBackground)
                    }
                    .accessibilityLabel("Link Music Folder")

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
            .onAppear { recomputeTabSorts() }
            .onChange(of: library.snapshot.songs) { _, _ in recomputeTabSorts() }
            .onChange(of: library.bookmarkedFolders) { _, _ in recomputeTabSorts() }
            .onChange(of: searchText) { _, _ in recomputeTabSorts() }
            .onChange(of: player.settings.localSongsSort) { _, _ in recomputeTabSorts() }
            .onChange(of: player.settings.localAlbumsSort) { _, _ in recomputeTabSorts() }
            .onChange(of: player.settings.localFoldersSort) { _, _ in recomputeTabSorts() }
            .onChange(of: player.settings.localIgnoreArticles) { _, _ in recomputeTabSorts() }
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
                if library.snapshot.songs.isEmpty && player.settings.autoScanLocalOnLaunch {
                    library.refresh()
                }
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

    private var emptyStateView: some View {
        ContentUnavailableView {
            Label("No Local Audio Yet", systemImage: "hifispeaker.2")
        } description: {
            Text("Add FLAC, ALAC, AIFF, WAV, or .cue folders from Files, iCloud Drive, or an external USB-C drive — or drop files into On My iPhone/iPad › ReChord.")
        } actions: {
            Button("Add Music Folder") {
                showFolderPicker = true
            }
            .buttonStyle(ReChordActionButtonStyle(prominent: true))
            .frame(maxWidth: 220)
        }
    }

    // MARK: - Android LocalMusicHub Layout (Songs · Hi-Res · Albums · Artists · Folders + Recently Added)

    private var hubLayout: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    statChip(value: "\(library.snapshot.songs.count)", label: "Tracks")
                    statChip(value: "\(library.snapshot.losslessCount)", label: "Lossless")
                    statChip(value: "\(library.snapshot.hiResCount)", label: "Hi-Res", accent: ReChordPalette.hiResGold)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)

                // Exact Android LocalMusicHub browse rows
                ReChordSettingsGroup(header: "On This Device", colors: colors) {
                    NavigationLink {
                        LocalSongListDetailView(
                            title: "Songs",
                            songs: library.snapshot.songs,
                            player: player,
                            online: online,
                            onEditTags: { editingTagSong = $0 }
                        )
                    } label: {
                        ReChordSettingsRow(
                            icon: "music.note",
                            title: "Songs",
                            value: "\(library.snapshot.songs.count)",
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)

                    ReChordRowDivider(colors: colors)

                    NavigationLink {
                        LocalSongListDetailView(
                            title: "Hi-Res & Lossless",
                            songs: hiResSongs,
                            player: player,
                            online: online,
                            onEditTags: { editingTagSong = $0 }
                        )
                    } label: {
                        ReChordSettingsRow(
                            icon: "hifispeaker",
                            title: "Hi-Res & Lossless",
                            value: "\(hiResSongs.count)",
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)

                    ReChordRowDivider(colors: colors)

                    NavigationLink {
                        LocalAlbumsListDetailView(albums: library.snapshot.albums, player: player)
                    } label: {
                        ReChordSettingsRow(
                            icon: "square.stack",
                            title: "Albums",
                            value: "\(library.snapshot.albums.count)",
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)

                    ReChordRowDivider(colors: colors)

                    NavigationLink {
                        LocalArtistsListDetailView(
                            artists: artistGroups,
                            player: player,
                            online: online,
                            onEditTags: { editingTagSong = $0 }
                        )
                    } label: {
                        ReChordSettingsRow(
                            icon: "music.mic",
                            title: "Artists",
                            value: "\(artistGroups.count)",
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)

                    ReChordRowDivider(colors: colors)

                    NavigationLink {
                        LocalFoldersDetailView(library: library, player: player, showFolderPicker: $showFolderPicker)
                    } label: {
                        ReChordSettingsRow(
                            icon: "folder",
                            title: "Folders",
                            value: "\(library.bookmarkedFolders.count + 1)",
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)
                }

                // Recently Added Shelf
                if !recentlyAddedSongs.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Recently Added")
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(colors.onBackground)
                            .padding(.horizontal, 16)
                            .padding(.top, 24)

                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 14) {
                                ForEach(Array(recentlyAddedSongs.prefix(14).enumerated()), id: \.element.id) { idx, song in
                                    Button {
                                        player.playCollection(recentlyAddedSongs, startIndex: idx)
                                    } label: {
                                        VStack(alignment: .leading, spacing: 6) {
                                            SongArtworkView(song: song, size: 140, cornerRadius: 10)
                                            Text(song.title)
                                                .font(.system(size: 14, weight: .semibold))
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
                                            onEditTags: { editingTagSong = song },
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
            .padding(.bottom, 28)
        }
    }

    // MARK: - Search Filter Results

    private var filteredSearchList: some View {
        List {
            ForEach(Array(filteredSongs.enumerated()), id: \.element.id) { index, song in
                localTrackRow(song: song, list: filteredSongs, index: index)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(colors.background)
    }

    // MARK: - Classic Tabs Layout (when user picks Tabs in Local Music settings)

    private var tabsLayout: some View {
        List {
            Section {
                HStack(spacing: 12) {
                    statChip(value: "\(library.snapshot.songs.count)", label: "Tracks")
                    statChip(value: "\(library.snapshot.losslessCount)", label: "Lossless")
                    statChip(value: "\(library.snapshot.hiResCount)", label: "Hi-Res", accent: ReChordPalette.hiResGold)
                }
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)

                Picker("View", selection: $selectedSegment) {
                    Text("Songs").tag(0)
                    Text("Albums").tag(1)
                    Text("Folders").tag(2)
                }
                .pickerStyle(.segmented)
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 8, trailing: 16))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }

            if selectedSegment == 0 {
                let songsList = sortedTabSongs.isEmpty ? filteredSongs : sortedTabSongs
                Section {
                    if !songsList.isEmpty {
                        HStack(spacing: 12) {
                            Button {
                                player.playCollection(songsList, startIndex: 0, shuffle: false)
                            } label: {
                                Label("Play", systemImage: "play.fill")
                            }
                            .buttonStyle(ReChordActionButtonStyle(prominent: true))

                            Button {
                                player.playCollection(songsList, startIndex: 0, shuffle: true)
                            } label: {
                                Label("Shuffle", systemImage: "shuffle")
                            }
                            .buttonStyle(ReChordActionButtonStyle(prominent: false))
                        }
                        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 10, trailing: 16))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }

                    ForEach(Array(songsList.enumerated()), id: \.element.id) { index, song in
                        localTrackRow(song: song, list: songsList, index: index)
                    }
                }
            } else if selectedSegment == 1 {
                let albumsList = sortedTabAlbums.isEmpty ? library.snapshot.albums : sortedTabAlbums
                Section("Albums") {
                    ForEach(albumsList) { album in
                        Button {
                            player.playCollection(album.songs, startIndex: 0, shuffle: false)
                        } label: {
                            HStack(spacing: 12) {
                                SongArtworkView(song: album.songs.first, size: 54, cornerRadius: 10)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(album.title)
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(colors.onBackground)
                                        .lineLimit(1)
                                    Text("\(album.artist) · \(album.songs.count) tracks")
                                        .font(.system(size: 13))
                                        .foregroundStyle(colors.onSurfaceVariant)
                                        .lineLimit(1)
                                }
                                Spacer()
                                if album.isHiRes {
                                    QualityBadge(text: "HI-RES", isHiRes: true)
                                } else if album.isLossless {
                                    QualityBadge(text: "LOSSLESS")
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(colors.background)
                    }
                }
            } else {
                let foldersList = sortedTabFolders.isEmpty ? library.bookmarkedFolders : sortedTabFolders
                Section("Linked Music Folders") {
                    Label("On My Device › ReChord (Built-in)", systemImage: "iphone")
                        .foregroundStyle(colors.onSurfaceVariant)
                        .listRowBackground(colors.background)
                    ForEach(foldersList) { folder in
                        Label(folder.displayName, systemImage: "folder")
                            .foregroundStyle(colors.onBackground)
                            .listRowBackground(colors.background)
                    }
                    .onDelete { offsets in
                        for idx in offsets {
                            library.removeFolder(foldersList[idx])
                        }
                    }
                    Button {
                        showFolderPicker = true
                    } label: {
                        Label("Link External / Files Folder", systemImage: "plus.circle")
                            .foregroundStyle(colors.onBackground)
                    }
                    .listRowBackground(colors.background)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(colors.background)
    }

    private func localTrackRow(song: Song, list: [Song], index: Int) -> some View {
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
                onEditTags: song.localURL != nil ? { editingTagSong = song } : nil,
                onOpenSongInfo: { infoSong = song }
            )
        }
        .listRowBackground(colors.background)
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

    private func statChip(value: String, label: String, accent: Color? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.system(size: 18, weight: .bold).monospacedDigit())
                .foregroundStyle(accent ?? colors.onBackground)
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(colors.onSurfaceVariant)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(colors.surfaceVariant)
        )
        .overlay {
            if colors.isAmoled {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(colors.outline, lineWidth: 0.75)
            }
        }
    }
}

// MARK: - Local Hub Sub-Screens

private struct LocalSongListDetailView: View {
    let title: String
    let songs: [Song]
    let player: ReChordPlayerEngine
    let online: OnlineMusicStore?
    let onEditTags: (Song) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @State private var infoSong: Song?
    @State private var sortedSongs: [Song] = []
    @State private var availableSortFields: [LibrarySortField] = [.title]

    private func recomputeSort() {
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
        List {
            if !activeSongs.isEmpty {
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
            }

            ForEach(Array(activeSongs.enumerated()), id: \.element.id) { index, song in
                HStack(spacing: 10) {
                    Button {
                        player.playCollection(activeSongs, startIndex: index)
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
                        onOpenSongInfo: { infoSong = song }
                    )
                }
                .listRowBackground(colors.background)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(colors.background.ignoresSafeArea())
        .navigationTitle(title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            if !songs.isEmpty {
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

private struct LocalAlbumsListDetailView: View {
    let albums: [LocalAlbumGroup]
    let player: ReChordPlayerEngine
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @State private var sortedAlbums: [LocalAlbumGroup] = []
    @State private var availableSortFields: [LibrarySortField] = [.title]

    private func recomputeSort() {
        let option = player.settings.localAlbumsSort
        availableSortFields = LibrarySortEngine.availableCollectionFields(
            names: albums.map(\.title),
            artists: albums.map(\.artist),
            trackCounts: albums.map { $0.songs.count },
            activeField: option.field
        )
        sortedAlbums = LocalMusicView.sortAlbums(
            albums,
            by: option,
            ignoreArticles: player.settings.localIgnoreArticles
        )
    }

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        let activeAlbums = sortedAlbums.isEmpty ? albums : sortedAlbums
        List {
            ForEach(activeAlbums) { album in
                Button {
                    player.playCollection(album.songs, startIndex: 0)
                } label: {
                    HStack(spacing: 12) {
                        SongArtworkView(song: album.songs.first, size: 54, cornerRadius: 10)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(album.title)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(colors.onBackground)
                                .lineLimit(1)
                            Text("\(album.artist) · \(album.songs.count) tracks")
                                .font(.system(size: 13))
                                .foregroundStyle(colors.onSurfaceVariant)
                                .lineLimit(1)
                        }
                        Spacer()
                        if album.isHiRes {
                            QualityBadge(text: "HI-RES", isHiRes: true)
                        } else if album.isLossless {
                            QualityBadge(text: "LOSSLESS")
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowBackground(colors.background)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(colors.background.ignoresSafeArea())
        .navigationTitle("Albums")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            if !albums.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    LibrarySortMenuButton(
                        scope: .albums,
                        availableFields: availableSortFields,
                        selection: Binding(
                            get: { player.settings.localAlbumsSort },
                            set: { player.settings.localAlbumsSort = $0 }
                        ),
                        colors: colors
                    )
                }
            }
        }
        .onAppear { recomputeSort() }
        .onChange(of: albums.count) { _, _ in recomputeSort() }
        .onChange(of: player.settings.localAlbumsSort) { _, _ in recomputeSort() }
        .onChange(of: player.settings.localIgnoreArticles) { _, _ in recomputeSort() }
    }
}

private struct LocalArtistsListDetailView: View {
    let artists: [(artist: String, songs: [Song])]
    let player: ReChordPlayerEngine
    let online: OnlineMusicStore?
    let onEditTags: (Song) -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @State private var sortedArtists: [(artist: String, songs: [Song])] = []
    @State private var availableSortFields: [LibrarySortField] = [.title]

    private func recomputeSort() {
        let option = player.settings.localArtistsSort
        availableSortFields = LibrarySortEngine.availableCollectionFields(
            names: artists.map(\.artist),
            trackCounts: artists.map { $0.songs.count },
            activeField: option.field
        )
        sortedArtists = LocalMusicView.sortArtists(
            artists,
            by: option,
            ignoreArticles: player.settings.localIgnoreArticles
        )
    }

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        let activeArtists = sortedArtists.isEmpty ? artists : sortedArtists
        List {
            ForEach(activeArtists, id: \.artist) { group in
                NavigationLink {
                    LocalSongListDetailView(
                        title: group.artist,
                        songs: group.songs,
                        player: player,
                        online: online,
                        onEditTags: onEditTags
                    )
                } label: {
                    HStack(spacing: 12) {
                        SongArtworkView(song: group.songs.first, size: 46, cornerRadius: 23, placeholderSymbol: "person.fill")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(group.artist)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(colors.onBackground)
                                .lineLimit(1)
                            Text("\(group.songs.count) tracks")
                                .font(.system(size: 13))
                                .foregroundStyle(colors.onSurfaceVariant)
                        }
                    }
                }
                .listRowBackground(colors.background)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(colors.background.ignoresSafeArea())
        .navigationTitle("Artists")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            if !artists.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    LibrarySortMenuButton(
                        scope: .artists,
                        availableFields: availableSortFields,
                        selection: Binding(
                            get: { player.settings.localArtistsSort },
                            set: { player.settings.localArtistsSort = $0 }
                        ),
                        colors: colors
                    )
                }
            }
        }
        .onAppear { recomputeSort() }
        .onChange(of: artists.count) { _, _ in recomputeSort() }
        .onChange(of: player.settings.localArtistsSort) { _, _ in recomputeSort() }
        .onChange(of: player.settings.localIgnoreArticles) { _, _ in recomputeSort() }
    }
}

private struct LocalFoldersDetailView: View {
    let library: LocalLibraryStore
    let player: ReChordPlayerEngine
    @Binding var showFolderPicker: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @State private var sortedFolders: [BookmarkedFolder] = []
    @State private var availableSortFields: [LibrarySortField] = [.title]

    private func recomputeSort() {
        let option = player.settings.localFoldersSort
        let raw = library.bookmarkedFolders
        availableSortFields = LibrarySortEngine.availableCollectionFields(
            names: raw.map(\.displayName),
            activeField: option.field
        )
        sortedFolders = LocalMusicView.sortFolders(
            raw,
            by: option,
            ignoreArticles: player.settings.localIgnoreArticles
        )
    }

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        let activeFolders = sortedFolders.isEmpty ? library.bookmarkedFolders : sortedFolders
        List {
            Section("Linked Music Folders") {
                Label("On My Device › ReChord (Built-in)", systemImage: "iphone")
                    .foregroundStyle(colors.onSurfaceVariant)
                    .listRowBackground(colors.background)
                ForEach(activeFolders) { folder in
                    Label(folder.displayName, systemImage: "folder")
                        .foregroundStyle(colors.onBackground)
                        .listRowBackground(colors.background)
                }
                .onDelete { offsets in
                    for idx in offsets {
                        library.removeFolder(activeFolders[idx])
                    }
                }
                Button {
                    showFolderPicker = true
                } label: {
                    Label("Link External / Files Folder", systemImage: "plus.circle")
                        .foregroundStyle(colors.onBackground)
                }
                .listRowBackground(colors.background)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(colors.background.ignoresSafeArea())
        .navigationTitle("Folders")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            if !library.bookmarkedFolders.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    LibrarySortMenuButton(
                        scope: .folders,
                        availableFields: availableSortFields,
                        selection: Binding(
                            get: { player.settings.localFoldersSort },
                            set: { player.settings.localFoldersSort = $0 }
                        ),
                        colors: colors
                    )
                }
            }
        }
        .onAppear { recomputeSort() }
        .onChange(of: library.bookmarkedFolders) { _, _ in recomputeSort() }
        .onChange(of: player.settings.localFoldersSort) { _, _ in recomputeSort() }
        .onChange(of: player.settings.localIgnoreArticles) { _, _ in recomputeSort() }
    }
}
