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
        let matcher = LocalSearchMatcher(query: query)
        let matchedArtists = artistGroups.filter {
            matcher.matchesGroup(title: $0.title, subtitle: $0.subtitle, songs: $0.songs)
        }
        let matchedAlbums = albumGroups.filter {
            matcher.matchesGroup(title: $0.title, subtitle: $0.subtitle, songs: $0.songs)
        }
        let matchedGenres = genreGroups.filter {
            matcher.matches(fields: [$0.title, $0.subtitle])
        }
        let matchedPlaylists = playlistGroups.filter {
            matcher.matchesGroup(title: $0.title, subtitle: $0.subtitle, songs: $0.songs)
        }
        let matchedFolders = folderGroups.filter {
            matcher.matchesGroup(title: $0.title, subtitle: $0.subtitle, songs: $0.songs)
        }
        let matchedSongs = allSongs.filter { matcher.matches(song: $0) }
        let isEmpty = matchedArtists.isEmpty && matchedAlbums.isEmpty && matchedGenres.isEmpty
            && matchedPlaylists.isEmpty && matchedFolders.isEmpty && matchedSongs.isEmpty
        let topSearchAnchorId: String? =
            !matchedArtists.isEmpty ? "local-search-artists" :
            !matchedAlbums.isEmpty ? "local-search-albums" :
            !matchedGenres.isEmpty ? "local-search-genres" :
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
                        if !matchedGenres.isEmpty {
                            Section {
                                ForEach(matchedGenres.prefix(8)) { group in
                                    searchGroupRow(group)
                                }
                            } header: {
                                Text(ReChordL10n.string("local_tab_genres", fallback: "Genres"))
                                    .id("local-search-genres")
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
            if group.isLocalAlbumGroup {
                Button {
                    ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
                    editingAlbumGroup = group
                } label: {
                    Label(
                        ReChordL10n.string("edit_album_tags", fallback: "Edit album tags"),
                        systemImage: "tag"
                    )
                }
            }
        }
        .listRowBackground(colors.background)
    }

    // MARK: - 4. Classic Tabs Layout (Android LocalFolder.kt Parity)

    var tabsLayout: some View {
        let countText = Self.pluralize(allSongs.count, singular: "song", plural: "songs")
        let summaryLine = LocalMusicSortEngine.formatPlaytime(for: allSongs).map { "\(countText) · \($0)" } ?? countText
        return VStack(spacing: 0) {
            scanProgressBanner

            HStack(spacing: 6) {
                Text(ReChordL10n.string("audio_files_on_device", fallback: "Audio files on device"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(colors.onSurfaceVariant)
                    .lineLimit(1)
                Text("·")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(colors.onSurfaceVariant)
                Text(summaryLine)
                    .font(.system(size: 13, weight: .medium).monospacedDigit())
                    .foregroundStyle(colors.onBackground)
                    .lineLimit(1)
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 2)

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
        let activeViewMode = player.settings.localViewMode(for: selectedTab)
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
                        player.settings.setLocalViewMode(activeViewMode.toggled, for: selectedTab)
                    }
                } label: {
                    Image(systemName: activeViewMode == .grid ? "list.bullet" : "square.grid.2x2")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(colors.onBackground)
                        .frame(width: 30, height: 30)
                        .background(colors.surfaceVariant, in: Circle())
                        .overlay(Circle().stroke(colors.outline, lineWidth: 0.75))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(
                    activeViewMode == .grid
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
            let groups = groupsForCategory(selectedTab, hiResFilter: player.settings.localHiResOnly)
            let base = LocalMusicLibraryQueries.countLabel(for: selectedTab, count: groups.count)
            var seenIds = Set<String>()
            let uniqueGroupSongs = groups.flatMap(\.songs).filter { seenIds.insert($0.id).inserted }
            if let playtime = LocalMusicSortEngine.formatPlaytime(for: uniqueGroupSongs) {
                return "\(base) · \(playtime)"
            }
            return base
        }
        let songs = songsForCategory(selectedTab, hiResFilter: player.settings.localHiResOnly)
        let base = LocalMusicLibraryQueries.countLabel(for: selectedTab, count: songs.count)
        if let playtime = LocalMusicSortEngine.formatPlaytime(for: songs) {
            return "\(base) · \(playtime)"
        }
        return base
    }

    @ViewBuilder
    var tabsSortButton: some View {
        let activeSort = player.settings.localSort(for: selectedTab)
        let songsForSpecs: [Song] = selectedTab.supportsGridView
            ? allSongs
            : songsForCategory(selectedTab, hiResFilter: player.settings.localHiResOnly)
        let specs = LocalMusicSortEngine.applicableCompactSpecs(
            for: selectedTab,
            songs: songsForSpecs,
            activeSort: activeSort
        )
        if !specs.isEmpty {
            LocalSortMenuButton(
                specs: specs,
                activeSort: activeSort,
                onSelectSort: { player.settings.setLocalSort($0, for: selectedTab) },
                colors: colors,
                iconName: "arrow.up.arrow.down",
                accessibilityText: ReChordL10n.string("sort_library", fallback: "Sort")
            )
        }
    }

    @ViewBuilder
    var tabsActiveContent: some View {
        let activeSort = player.settings.localSort(for: selectedTab)
        let quickJumpField = LocalMusicLibraryQueries.quickJumpField(for: activeSort)
        if selectedTab.supportsGridView {
            let groups = groupsForCategory(selectedTab, hiResFilter: player.settings.localHiResOnly)
            let activeViewMode = player.settings.localViewMode(for: selectedTab)
            if selectedTab == .folders {
                LocalFoldersContentView(
                    groups: groups,
                    library: library,
                    viewMode: activeViewMode,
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
                    viewMode: activeViewMode,
                    gridColumnCount: gridColumnCount,
                    colors: colors,
                    ignoreArticles: selectedTab.allowsArticleStripping ? player.settings.localIgnoreArticles : .none,
                    hapticsEnabled: player.settings.hapticFeedback,
                    showAlphabetIndex: quickJumpField != nil && selectedTab != .years,
                    quickJumpField: quickJumpField,
                    isFavoriteArtist: { player.settings.isFavoriteLocalArtist($0.id) },
                    onToggleFavoriteArtist: { player.settings.toggleFavoriteLocalArtist($0.asFavoriteLocalArtist) },
                    onEditAlbumTags: { editingAlbumGroup = $0 },
                    onSelectGroup: { selectedGroup = $0 }
                )
            }
        } else {
            let sorted = songsForCategory(selectedTab, hiResFilter: player.settings.localHiResOnly)
            if sorted.isEmpty {
                ContentUnavailableView(
                    "No \(localizedName(for: selectedTab))",
                    systemImage: selectedTab.systemImage,
                    description: Text(emptyDescription(for: selectedTab))
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let indexModel: AlphabetIndexModel = {
                    guard let quickJumpField,
                          !selectedTab.sortOptions.isEmpty,
                          AlphabetIndexModel.supportsQuickJump(for: quickJumpField) else {
                        return AlphabetIndexModel(sections: [])
                    }
                    let labels = sorted.map { AlphabetIndexModel.label(for: $0, field: quickJumpField) }
                    return AlphabetIndexModel.build(
                        from: labels,
                        ignoreArticles: selectedTab.allowsArticleStripping ? player.settings.localIgnoreArticles : .none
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
                library: library,
                player: player,
                online: online,
                gridColumnCount: gridColumnCount,
                actions: trackActions,
                onManageFolders: { openFolderPicker() },
                onOpenSettings: onOpenSettings,
                onOpenAccountMenu: onOpenAccountMenu,
                onSwipeProfile: onSwipeProfile,
                onArtworkUpdated: { artworkReloadNonce &+= 1 }
            )
        } else {
            LocalSongListDetailView(
                category: category,
                library: library,
                stats: stats,
                emptyDescription: emptyDescription(for: category),
                player: player,
                online: online,
                actions: trackActions,
                onManageFolders: { openFolderPicker() },
                onOpenSettings: onOpenSettings,
                onOpenAccountMenu: onOpenAccountMenu,
                onSwipeProfile: onSwipeProfile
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
                Label(ReChordL10n.string("play", fallback: "Play"), systemImage: "play.fill")
            }
            .buttonStyle(ReChordActionButtonStyle(prominent: true))

            Button {
                player.playCollection(songs, startIndex: 0, shuffle: true)
            } label: {
                Label(ReChordL10n.string("shuffle", fallback: "Shuffle"), systemImage: "shuffle")
            }
            .buttonStyle(ReChordActionButtonStyle(prominent: false))
        }
    }

    static func pluralize(_ count: Int, singular: String, plural: String) -> String {
        count == 1 ? "1 \(singular)" : "\(count) \(plural)"
    }
}
