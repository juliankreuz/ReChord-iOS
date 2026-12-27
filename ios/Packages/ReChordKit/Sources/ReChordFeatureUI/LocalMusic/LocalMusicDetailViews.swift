// LocalMusicView — Release-page collection detail, song list detail & hub customize sheet.
import ReChordAudio
import ReChordCore
import ReChordSkinMath
import ReChordLibrary
import ReChordNetwork
import ReChordDesignSystem
import SwiftUI

// MARK: - Release-Page Collection Detail View (Album / Artist / Genre / Year / Folder / Playlist)

struct LocalCollectionDetailView: View {
    let group: LocalNamedGroup
    var library: LocalLibraryStore? = nil
    let player: ReChordPlayerEngine
    let online: OnlineMusicStore?
    let actions: LocalTrackActions?
    var onOpenSongInfo: ((Song) -> Void)? = nil
    var onArtworkUpdated: (() -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @Environment(\.rechordArtworkReloadNonce) private var parentArtworkReloadNonce
    @State private var sortedSongs: [Song] = []
    @State private var availableSortFields: [LibrarySortField] = [.title]
    @State private var searchText = ""
    @State private var showBatchTagEditor = false
    @State private var artworkReloadNonce: UInt64 = 0
    @State private var overriddenGroup: LocalNamedGroup?

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private var resolvedGroup: LocalNamedGroup {
        let base = overriddenGroup ?? group
        guard let library else { return base }
        return LocalMusicLibraryQueries.liveGroup(matching: base, in: library)
    }

    private var isFavoriteArtist: Bool {
        resolvedGroup.isLocalArtistGroup && player.settings.isFavoriteLocalArtist(resolvedGroup.id)
    }

    private func recomputeSort() {
        let currentSongs = resolvedGroup.songs
        let option = player.settings.localSongsSort
        availableSortFields = LibrarySortEngine.availableSongFields(for: currentSongs, activeField: option.field)
        sortedSongs = LibrarySortEngine.sortSongs(
            currentSongs,
            by: option,
            ignoreArticles: player.settings.localIgnoreArticles
        )
    }

    var body: some View {
        let currentGroup = resolvedGroup
        let fullSongs = sortedSongs.isEmpty ? currentGroup.songs : sortedSongs
        let trimmedQuery = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let matcher = LocalSearchMatcher(query: trimmedQuery)
        let activeSongs: [Song] = matcher.isEmpty
            ? fullSongs
            : fullSongs.filter { matcher.matches(song: $0) }
        let useFullBleed = player.settings.fullBleedDetailArtwork
        List {
            Section {
                DetailHeroHeader(
                    song: currentGroup.songs.first,
                    remoteURL: nil,
                    title: currentGroup.title,
                    isCircular: currentGroup.isCircularArtwork,
                    placeholderSymbol: currentGroup.placeholderSymbol,
                    framedSize: 168,
                    fullBleed: useFullBleed,
                    meshBackground: player.settings.detailMeshBackground,
                    reduceDynamicBlur: player.settings.reduceDynamicBlur,
                    colors: colors
                ) {
                    HStack(spacing: 6) {
                        Text(currentGroup.subtitle)
                            .font(.system(size: 13.5))
                            .foregroundStyle(colors.onSurfaceVariant)
                        if currentGroup.isHiRes {
                            QualityBadge(text: "HI-RES", isHiRes: true)
                        } else if currentGroup.isLossless {
                            QualityBadge(text: "LOSSLESS")
                        }
                    }
                } actionsContent: {
                    HStack(spacing: 12) {
                        Button {
                            player.playCollection(activeSongs, startIndex: 0, shuffle: false)
                        } label: {
                            Label(ReChordL10n.string("play", fallback: "Play"), systemImage: "play.fill")
                        }
                        .buttonStyle(ReChordActionButtonStyle(prominent: true))
                        .disabled(activeSongs.isEmpty)

                        Button {
                            player.playCollection(activeSongs, startIndex: 0, shuffle: true)
                        } label: {
                            Label(ReChordL10n.string("shuffle", fallback: "Shuffle"), systemImage: "shuffle")
                        }
                        .buttonStyle(ReChordActionButtonStyle(prominent: false))
                        .disabled(activeSongs.isEmpty)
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
                        actions: actions,
                        onOpenSongInfoFallback: onOpenSongInfo,
                        onPlay: {
                            let resolved = DetailTrackPlaybackResolver.resolve(
                                fullSongs: fullSongs,
                                displayedSongs: activeSongs,
                                tappedIndex: index,
                                preserveFullContext: !trimmedQuery.isEmpty
                            )
                            player.playCollection(resolved.songs, startIndex: resolved.startIndex, shuffle: false)
                        }
                    )
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(colors.background.ignoresSafeArea())
        .navigationTitle(currentGroup.title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .searchable(
            text: $searchText,
            prompt: Text(ReChordL10n.string("search_songs_placeholder", fallback: "Filter songs"))
        )
        .toolbar {
            if currentGroup.isLocalArtistGroup || (currentGroup.isLocalAlbumGroup && library != nil) || currentGroup.songs.count > 1 {
                ToolbarItemGroup(placement: .primaryAction) {
                    if currentGroup.isLocalArtistGroup {
                        Button {
                            ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
                            player.settings.toggleFavoriteLocalArtist(currentGroup.asFavoriteLocalArtist)
                        } label: {
                            Image(systemName: isFavoriteArtist ? "star.fill" : "star")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(isFavoriteArtist ? colors.primary : colors.onBackground)
                        }
                        .accessibilityLabel(
                            isFavoriteArtist
                                ? ReChordL10n.string("unfavorite_local_artist", fallback: "Remove from favorites")
                                : ReChordL10n.string("favorite_local_artist", fallback: "Favorite artist")
                        )
                    }

                    if currentGroup.isLocalAlbumGroup, library != nil, !currentGroup.songs.isEmpty {
                        Button {
                            ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
                            showBatchTagEditor = true
                        } label: {
                            Image(systemName: "tag")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(colors.onBackground)
                        }
                        .accessibilityLabel(ReChordL10n.string("edit_album_tags", fallback: "Edit album tags"))
                    }

                    if currentGroup.songs.count > 1 {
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
        }
        .sheet(isPresented: $showBatchTagEditor) {
            if let library {
                LocalBatchTagEditorSheet(
                    albumTitle: currentGroup.title,
                    songs: currentGroup.songs,
                    library: library,
                    player: player
                ) { result in
                    artworkReloadNonce &+= 1
                    onArtworkUpdated?()
                    if let firstId = result.updatedSongs.first?.id,
                       let refreshed = LocalMusicLibraryQueries.albumGroups(from: library)
                           .first(where: { $0.songs.contains(where: { $0.id == firstId }) }) {
                        overriddenGroup = refreshed
                    }
                }
            }
        }
        .environment(\.rechordArtworkReloadNonce, parentArtworkReloadNonce &+ artworkReloadNonce)
        .onAppear { recomputeSort() }
        .onChange(of: currentGroup.songs) { _, _ in recomputeSort() }
        .onChange(of: player.settings.localSongsSort) { _, _ in recomputeSort() }
        .onChange(of: player.settings.localIgnoreArticles) { _, _ in recomputeSort() }
    }
}

// MARK: - Song List Detail View (Reactive · Songs / Hi-Res / Recently Added / Recently Played / Most Played)

struct LocalSongListDetailView: View {
    let category: LocalMusicCategory
    let library: LocalLibraryStore
    let stats: ListeningStatsStore?
    let emptyDescription: String
    let player: ReChordPlayerEngine
    let online: OnlineMusicStore?
    let actions: LocalTrackActions
    let onManageFolders: () -> Void
    let onOpenSettings: (() -> Void)?
    let onOpenAccountMenu: (() -> Void)?
    let onSwipeProfile: ((Bool) -> Bool)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @State private var hiResOnly = false
    @State private var isSelecting = false
    @State private var selectedSongIds: Set<String> = []
    @State private var searchText = ""
    @State private var isSearchPresented = false

    private var title: String {
        ReChordL10n.string(category.localizationKey, fallback: category.displayName)
    }

    private var activeSort: LocalMusicSort {
        player.settings.localSort(for: category)
    }

    private var activeSongs: [Song] {
        LocalMusicLibraryQueries.songs(
            for: category,
            library: library,
            stats: stats,
            settings: player.settings,
            hiResFilter: hiResOnly
        )
    }

    private var trimmedSearchQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var displayedSongs: [Song] {
        let matcher = LocalSearchMatcher(query: trimmedSearchQuery)
        guard !matcher.isEmpty else { return activeSongs }
        return activeSongs.filter { matcher.matches(song: $0) }
    }

    private var applicableSpecs: [CompactLocalSortSpec] {
        LocalMusicSortEngine.applicableCompactSpecs(
            for: category,
            songs: activeSongs,
            activeSort: activeSort
        )
    }

    private var alphabetIndexModel: AlphabetIndexModel {
        guard !category.sortOptions.isEmpty,
              trimmedSearchQuery.isEmpty,
              let field = LocalMusicLibraryQueries.quickJumpField(for: activeSort),
              AlphabetIndexModel.supportsQuickJump(for: field) else {
            return AlphabetIndexModel(sections: [])
        }
        let labels = displayedSongs.map { AlphabetIndexModel.label(for: $0, field: field) }
        return AlphabetIndexModel.build(
            from: labels,
            ignoreArticles: category.allowsArticleStripping ? player.settings.localIgnoreArticles : .none
        )
    }

    private var selectedSongs: [Song] {
        displayedSongs.filter { selectedSongIds.contains($0.id) }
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

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        let fullSongs = activeSongs
        let currentSongs = displayedSongs
        let isFiltering = !trimmedSearchQuery.isEmpty
        let indexModel = alphabetIndexModel
        VStack(spacing: 0) {
            Group {
                if currentSongs.isEmpty {
                    ContentUnavailableView(
                        isFiltering ? ReChordL10n.string("no_results", fallback: "No songs found") : "No \(title)",
                        systemImage: isFiltering ? "magnifyingglass" : category.systemImage,
                        description: isFiltering ? nil : Text(emptyDescription)
                    )
                } else {
                    ScrollViewReader { proxy in
                        List {
                            LocalMusicCategoryHeader(
                                category: category,
                                itemCount: currentSongs.count,
                                songs: currentSongs,
                                isHiResFiltered: hiResOnly,
                                colors: colors,
                                onPlay: {
                                    player.playCollection(currentSongs, startIndex: 0, shuffle: false)
                                },
                                onShuffle: {
                                    player.playCollection(currentSongs, startIndex: 0, shuffle: true)
                                },
                                onManageFolders: nil
                            )
                            .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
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
                                    onEnterSelect: { enterSelection(with: song) },
                                    onPlay: {
                                        let resolved = DetailTrackPlaybackResolver.resolve(
                                            fullSongs: fullSongs,
                                            displayedSongs: currentSongs,
                                            tappedIndex: index,
                                            preserveFullContext: isFiltering
                                        )
                                        player.playCollection(resolved.songs, startIndex: resolved.startIndex, shuffle: false)
                                    }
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
        .searchable(
            text: $searchText,
            isPresented: $isSearchPresented,
            placement: .navigationBarDrawer(displayMode: .automatic),
            prompt: Text(ReChordL10n.string("search_songs_placeholder", fallback: "Filter songs"))
        )
        #else
        .searchable(
            text: $searchText,
            isPresented: $isSearchPresented,
            prompt: Text(ReChordL10n.string("search_songs_placeholder", fallback: "Filter songs"))
        )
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
            } else {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        isSearchPresented.toggle()
                    } label: {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(colors.onBackground)
                    }
                    .accessibilityLabel(ReChordL10n.string("search", fallback: "Search"))

                    LocalSortMenuButton(
                        specs: applicableSpecs,
                        activeSort: activeSort,
                        onSelectSort: { player.settings.setLocalSort($0, for: category) },
                        showsHiResToggle: category != .hiRes,
                        isHiResOnly: hiResOnly,
                        onToggleHiRes: {
                            withAnimation(.snappy(duration: 0.18)) {
                                hiResOnly.toggle()
                            }
                        },
                        colors: colors
                    ) {
                        if applicableSpecs.isEmpty || category == .hiRes {
                            if library.isConfigured {
                                Button {
                                    library.refresh(minDurationSeconds: player.settings.effectiveLocalMinDurationSeconds)
                                } label: {
                                    Label(
                                        ReChordL10n.string("local_refresh_index", fallback: "Refresh music library"),
                                        systemImage: "arrow.clockwise"
                                    )
                                }
                                .disabled(library.isScanning)
                            }
                            Button(action: onManageFolders) {
                                Label(
                                    ReChordL10n.string("local_manage_folders", fallback: "Manage folders"),
                                    systemImage: "folder"
                                )
                            }
                        }
                    }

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
        }
        .onChange(of: fullSongs.map(\.id)) { _, updatedIds in
            let validIds = Set(updatedIds)
            selectedSongIds.formIntersection(validIds)
            if updatedIds.isEmpty {
                exitSelection()
            }
        }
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

struct LocalHubCustomizeSheet: View {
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
