// LocalMusicView — Live grouped hub search, Classic Tabs layout & hub category navigation.
import ReChordAudio
import ReChordCore
import ReChordSkinMath
import ReChordLibrary
import ReChordNetwork
import ReChordDesignSystem
import SwiftUI

extension LocalMusicView {
    // MARK: - 3. Live Grouped Hub Search (Android computeLocalHubSearch Parity)

    var groupedSearchView: some View {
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
                                        actions: trackActions,
                                        onPlay: {
                                            let resolved = DetailTrackPlaybackResolver.resolve(
                                                fullSongs: allSongs,
                                                displayedSongs: matchedSongs,
                                                tappedIndex: index,
                                                preserveFullContext: true
                                            )
                                            player.playCollection(resolved.songs, startIndex: resolved.startIndex, shuffle: false)
                                        }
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

    func searchGroupRow(_ group: LocalNamedGroup) -> some View {
        let isFav = group.isLocalArtistGroup && player.settings.isFavoriteLocalArtist(group.id)
        return Button {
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
                if isFav {
                    Image(systemName: "star.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(colors.primary)
                }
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
        .contextMenu {
            if group.isLocalArtistGroup {
                Button {
                    ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
                    player.settings.toggleFavoriteLocalArtist(group.asFavoriteLocalArtist)
                } label: {
                    Label(
                        isFav
                            ? ReChordL10n.string("unfavorite_local_artist", fallback: "Remove from favorites")
                            : ReChordL10n.string("favorite_local_artist", fallback: "Favorite artist"),
                        systemImage: isFav ? "star.slash" : "star"
                    )
                }
            }
        }
        .listRowBackground(colors.background)
    }

    // MARK: - 4. Classic Tabs Layout (Android LocalFolder.kt Parity)

    var tabsLayout: some View {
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

    var tabsControlStrip: some View {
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

    var activeTabCountText: String {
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
    var tabsSortButton: some View {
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
    var tabsActiveContent: some View {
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
                    isFavoriteArtist: { player.settings.isFavoriteLocalArtist($0.id) },
                    onToggleFavoriteArtist: { player.settings.toggleFavoriteLocalArtist($0.asFavoriteLocalArtist) },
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
    func categoryDestinationView(for category: LocalMusicCategory) -> some View {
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

    func emptyDescription(for category: LocalMusicCategory) -> String {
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

    func playShuffleBar(songs: [Song]) -> some View {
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

    static func pluralize(_ count: Int, singular: String, plural: String) -> String {
        count == 1 ? "1 \(singular)" : "\(count) \(plural)"
    }
}
