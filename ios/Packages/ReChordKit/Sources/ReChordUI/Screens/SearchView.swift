// ReChordUI — Unified multi-source Search screen matching Android SearchScreen.kt + SearchField.kt.
// Features fixed 46 pt pill SearchField, animated source switcher (hidden while typing),
// 7 YouTube category filters, persistent Recent Searches, live typeahead completions + media entities,
// Top Result card, sectioned Songs / Artists / Albums / Playlists, skeleton loaders, playing bars,
// swipe-to-queue, and universal SongActionsMenu.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordNetwork
import SwiftUI

public struct SearchView: View {
    public let player: ReChordPlayerEngine
    public let library: LocalLibraryStore
    public let online: OnlineMusicStore
    public let onOpenSettings: (() -> Void)?
    public let onOpenAccountMenu: (() -> Void)?
    public let onSwipeProfile: ((Bool) -> Bool)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    @State private var query = ""
    @State private var scope: OnlineMusicStore.SearchScope = .youtube
    @State private var filter: InnerTubeSearchFilter = .all
    @State private var history = SearchHistoryStore()
    @State private var typeahead = SearchTypeaheadResult()
    @State private var richResults = OnlineSearchResults()
    @State private var flatSongs: [Song] = []
    @State private var isSearching = false
    @State private var isLoadingTypeahead = false
    @State private var hasSubmittedCurrentQuery = false
    @State private var searchFailed = false
    @State private var lastSubmittedQuery = ""
    @State private var searchGeneration = 0
    @State private var typeaheadGeneration = 0
    @State private var typeaheadTask: Task<Void, Never>?
    @State private var searchTask: Task<Void, Never>?
    @State private var infoSong: Song?
    @State private var navPath = NavigationPath()
    @FocusState private var isSearchFocused: Bool

    public init(
        player: ReChordPlayerEngine,
        library: LocalLibraryStore,
        online: OnlineMusicStore,
        onOpenSettings: (() -> Void)? = nil,
        onOpenAccountMenu: (() -> Void)? = nil,
        onSwipeProfile: ((Bool) -> Bool)? = nil
    ) {
        self.player = player
        self.library = library
        self.online = online
        self.onOpenSettings = onOpenSettings
        self.onOpenAccountMenu = onOpenAccountMenu
        self.onSwipeProfile = onSwipeProfile
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var availableScopes: [OnlineMusicStore.SearchScope] {
        if player.settings.appMode == .localOnly {
            return [.local]
        }
        return OnlineMusicStore.SearchScope.allCases.filter { candidate in
            candidate != .jiosaavn || player.settings.jioSaavnEnabled
        }
    }

    private var availableFilters: [InnerTubeSearchFilter] {
        InnerTubeSearchFilter.available(signedIn: online.isSignedInToYouTube)
    }

    private var searchPlaceholder: String {
        switch scope {
        case .youtube, .jiosaavn:
            return ReChordL10n.string("search_hint", fallback: "Artists, Songs, Lyrics and More")
        case .local:
            return ReChordL10n.string("search_library_hint", fallback: "Songs, Artists and Albums")
        case .addons:
            return ReChordL10n.string("search_addons_hint", fallback: "Search your addons")
        }
    }

    private var hasAnyResults: Bool {
        if scope == .youtube {
            return !richResults.isEmpty
        }
        return !flatSongs.isEmpty
    }

    private var showSourceSwitcher: Bool {
        trimmedQuery.isEmpty && availableScopes.count > 1
    }

    private var showCategoryFilters: Bool {
        scope == .youtube && !trimmedQuery.isEmpty && hasSubmittedCurrentQuery
    }

    public var body: some View {
        NavigationStack(path: $navPath) {
            VStack(spacing: 0) {
                // Fixed Android-style 46 pt SearchField
                SearchFieldPill(
                    text: $query,
                    placeholder: searchPlaceholder,
                    isFocused: $isSearchFocused,
                    colors: colors,
                    onSubmit: { submitSearch(for: query) },
                    onClear: {
                        clearQuery()
                        isSearchFocused = true
                    }
                )
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 10)

                // Source switcher — animated out while typing (Android SearchScreen.kt parity)
                if showSourceSwitcher {
                    SearchPillStrip(
                        items: availableScopes,
                        selection: $scope,
                        label: scopeLabel,
                        colors: colors
                    )
                    .padding(.bottom, 10)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }

                // YouTube category filters — shown once a YouTube search is submitted
                if showCategoryFilters {
                    SearchPillStrip(
                        items: availableFilters,
                        selection: $filter,
                        label: { $0.rawValue },
                        colors: colors
                    )
                    .padding(.bottom, 8)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }

                // Main content body
                contentBody
            }
            .animation(.easeInOut(duration: 0.2), value: showSourceSwitcher)
            .animation(.easeInOut(duration: 0.2), value: showCategoryFilters)
            .background(colors.background.ignoresSafeArea())
            .navigationTitle(ReChordL10n.string("search", fallback: "Search"))
            .navigationDestination(for: BrowseCollection.self) { collection in
                BrowseCollectionDetailView(
                    collection: collection,
                    player: player,
                    online: online
                )
            }
            .toolbar {
                if let action = onOpenAccountMenu ?? onOpenSettings {
                    ToolbarItem(placement: .primaryAction) {
                        TopBarSettingsButton(
                            isSignedIn: online.isSignedInToYouTube,
                            avatarURL: online.activeAvatarURL,
                            colors: colors,
                            onSwipeProfile: onSwipeProfile,
                            action: action
                        )
                    }
                }
            }
            .onAppear {
                reconcileActiveScope()
            }
            .onChange(of: player.settings.appMode) { _, _ in
                reconcileActiveScope()
            }
            .onChange(of: player.settings.jioSaavnEnabled) { _, _ in
                reconcileActiveScope()
            }
            .onChange(of: online.isSignedInToYouTube) { _, signedIn in
                if !signedIn && filter == .library {
                    filter = .all
                }
            }
            .onChange(of: query) { _, newValue in
                if !lastSubmittedQuery.isEmpty && newValue == lastSubmittedQuery {
                    return
                }
                lastSubmittedQuery = ""
                handleQueryTyping(newValue)
            }
            .onChange(of: scope) { _, _ in
                if !trimmedQuery.isEmpty {
                    submitSearch(for: trimmedQuery, recordInHistory: false)
                }
            }
            .onChange(of: filter) { _, _ in
                if scope == .youtube && !trimmedQuery.isEmpty && hasSubmittedCurrentQuery {
                    submitSearch(for: trimmedQuery, recordInHistory: false)
                }
            }
            .sheet(item: $infoSong) { song in
                SongInfoSheet(song: song)
            }
        }
        .tint(colors.primary)
    }

    // MARK: - Content State Machine

    @ViewBuilder
    private var contentBody: some View {
        if trimmedQuery.isEmpty {
            emptyOrHistoryBody
        } else if scope == .youtube && !hasSubmittedCurrentQuery {
            youtubeTypeaheadBody
        } else if isSearching && !hasAnyResults {
            loadingSkeletonBody
        } else if searchFailed && !hasAnyResults && scope == .youtube {
            searchFailedBody
        } else if !hasAnyResults && hasSubmittedCurrentQuery {
            noResultsBody
        } else if scope == .youtube {
            youtubeResultsBody
        } else {
            flatSongsResultsBody
        }
    }

    // MARK: - Empty / Recent Searches State

    @ViewBuilder
    private var emptyOrHistoryBody: some View {
        let displayedEntries: [SearchHistoryEntry] = {
            switch scope {
            case .addons:
                return history.recentQueries
            case .local:
                return []
            case .youtube, .jiosaavn:
                return history.entries
            }
        }()

        if scope == .addons && online.addons.filter(\.enabled).isEmpty {
            emptyStatePrompt(
                symbol: "puzzlepiece.extension",
                message: ReChordL10n.string(
                    "search_addons_none",
                    fallback: "No addons are enabled. Add one in Settings → Sources."
                )
            )
        } else if !displayedEntries.isEmpty {
            List {
                Section {
                    ForEach(displayedEntries) { entry in
                        recentHistoryRow(entry)
                            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 8))
                            .listRowBackground(colors.background)
                            .listRowSeparatorTint(colors.outline.opacity(0.6))
                    }
                } header: {
                    HStack {
                        Text(ReChordL10n.string("recent_searches", fallback: "Recent searches"))
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(colors.onBackground)
                            .textCase(nil)
                        Spacer()
                        Button(ReChordL10n.string("clear", fallback: "Clear")) {
                            ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
                            withAnimation(.easeInOut(duration: 0.2)) {
                                history.clearAll()
                            }
                        }
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(colors.onSurfaceVariant)
                        .textCase(nil)
                    }
                    .padding(.vertical, 4)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .background(colors.background)
        } else {
            let emptyMsg: String = {
                switch scope {
                case .youtube, .jiosaavn:
                    return ReChordL10n.string("search_empty", fallback: "Search millions of songs on YouTube Music.")
                case .local:
                    return ReChordL10n.string("search_library_empty", fallback: "Search the songs in your Local Music folder.")
                case .addons:
                    return ReChordL10n.string(
                        "search_addons_empty",
                        fallback: "Search every enabled addon at once. Tracks play straight from the addon."
                    )
                }
            }()
            emptyStatePrompt(symbol: "magnifyingglass", message: emptyMsg)
        }
    }

    @ViewBuilder
    private func recentHistoryRow(_ entry: SearchHistoryEntry) -> some View {
        HStack(spacing: 12) {
            Button {
                handleHistoryTap(entry)
            } label: {
                HStack(spacing: 12) {
                    if entry.type == .query {
                        ZStack {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(colors.surfaceVariant)
                                .frame(width: 44, height: 44)
                            Image(systemName: "clock.arrow.circlepath")
                                .font(.system(size: 18, weight: .medium))
                                .foregroundStyle(colors.onSurfaceVariant)
                        }
                    } else {
                        let isArtist = entry.type == .artist
                        let isPlayingCurrent = entry.song != nil && player.currentSong?.videoId == entry.song?.videoId
                        ZStack {
                            SongArtworkView(
                                remoteURL: entry.thumbnailURL.flatMap(URL.init(string:)),
                                size: 52,
                                cornerRadius: isArtist ? 26 : 8,
                                placeholderSymbol: isArtist ? "person.fill" : "music.note",
                                showBorder: true
                            )
                            if isPlayingCurrent {
                                SearchPlayingBarsOverlay(
                                    isPlaying: player.isPlaying,
                                    cornerRadius: isArtist ? 26 : 8,
                                    reduceMotion: player.settings.reduceAnimation || player.settings.highPerformanceMode
                                )
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.title)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(colors.onBackground)
                            .lineLimit(1)
                        if !entry.subtitle.isEmpty {
                            Text(entry.subtitle)
                                .font(.system(size: 13))
                                .foregroundStyle(colors.onSurfaceVariant)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 4)
                }
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
                withAnimation(.easeInOut(duration: 0.18)) {
                    history.remove(id: entry.id)
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(colors.onSurfaceVariant)
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
                ReChordL10n.format(
                    "recent_search_remove",
                    fallback: "Remove “%@” from recent searches",
                    entry.title
                )
            )
        }
        .swipeActions(edge: .trailing) {
            if let song = entry.song {
                queueSwipeButton(for: song)
            }
        }
    }

    // MARK: - Live YouTube Typeahead (Top 3 text completions + media rows)

    @ViewBuilder
    private var youtubeTypeaheadBody: some View {
        let topQueries = Array(typeahead.queries.prefix(3))
        let mediaItems = typeahead.items

        if isLoadingTypeahead && topQueries.isEmpty && mediaItems.isEmpty {
            loadingSkeletonBody
        } else if topQueries.isEmpty && mediaItems.isEmpty {
            List {
                Button {
                    ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
                    submitSearch(for: trimmedQuery)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(colors.onSurfaceVariant)
                            .frame(width: 24)
                        Text(trimmedQuery)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(colors.onBackground)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                    }
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                .listRowBackground(colors.background)
                .listRowSeparator(.hidden)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .background(colors.background)
        } else {
            List {
                if !topQueries.isEmpty {
                    ForEach(topQueries, id: \.self) { suggestion in
                        HStack(spacing: 12) {
                            Button {
                                ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
                                query = suggestion
                                submitSearch(for: suggestion)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "magnifyingglass")
                                        .font(.system(size: 16, weight: .medium))
                                        .foregroundStyle(colors.onSurfaceVariant)
                                        .frame(width: 24)
                                    Text(suggestion)
                                        .font(.system(size: 15, weight: .regular))
                                        .foregroundStyle(colors.onBackground)
                                        .lineLimit(1)
                                    Spacer(minLength: 4)
                                }
                                .padding(.vertical, 10)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Button {
                                ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
                                query = suggestion
                                isSearchFocused = true
                            } label: {
                                Image(systemName: "arrow.up.left")
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(colors.onSurfaceVariant)
                                    .frame(width: 40, height: 40)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(
                                ReChordL10n.format(
                                    "recent_search_edit",
                                    fallback: "Edit “%@”",
                                    suggestion
                                )
                            )
                        }
                        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 8))
                        .listRowBackground(colors.background)
                        .listRowSeparator(.hidden)
                    }
                }

                if !topQueries.isEmpty && !mediaItems.isEmpty {
                    Rectangle()
                        .fill(colors.outline.opacity(0.75))
                        .frame(height: 0.5)
                        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                        .listRowBackground(colors.background)
                        .listRowSeparator(.hidden)
                }

                ForEach(mediaItems) { item in
                    switch item {
                    case .song(let song):
                        songResultRow(song, collection: [song], index: 0, recordHistory: true)
                            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 8))
                            .listRowBackground(colors.background)
                            .listRowSeparatorTint(colors.outline.opacity(0.6))
                    case .collection(let col):
                        collectionResultRow(col)
                            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                            .listRowBackground(colors.background)
                            .listRowSeparatorTint(colors.outline.opacity(0.6))
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .background(colors.background)
        }
    }

    // MARK: - YouTube Submitted Results (TopResultCard + Categorized Sections)

    @ViewBuilder
    private var youtubeResultsBody: some View {
        List {
            if filter == .all, let top = richResults.topResult {
                Section {
                    topResultCard(top)
                        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 12, trailing: 16))
                        .listRowBackground(colors.background)
                        .listRowSeparator(.hidden)
                } header: {
                    sectionHeader(ReChordL10n.string("top_result", fallback: "Top result"))
                }
            }

            if !richResults.songs.isEmpty {
                Section {
                    ForEach(Array(richResults.songs.enumerated()), id: \.element.id) { index, song in
                        songResultRow(song, collection: richResults.songs, index: index, recordHistory: true)
                            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 8))
                            .listRowBackground(colors.background)
                            .listRowSeparatorTint(colors.outline.opacity(0.6))
                    }
                } header: {
                    if filter == .all {
                        sectionHeader(ReChordL10n.string("songs", fallback: "Songs"))
                    }
                }
            }

            if !richResults.artists.isEmpty {
                Section {
                    ForEach(richResults.artists) { artist in
                        collectionResultRow(artist)
                            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                            .listRowBackground(colors.background)
                            .listRowSeparatorTint(colors.outline.opacity(0.6))
                    }
                } header: {
                    if filter == .all {
                        sectionHeader(ReChordL10n.string("artists", fallback: "Artists"))
                    }
                }
            }

            if !richResults.albums.isEmpty {
                Section {
                    ForEach(richResults.albums) { album in
                        collectionResultRow(album)
                            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                            .listRowBackground(colors.background)
                            .listRowSeparatorTint(colors.outline.opacity(0.6))
                    }
                } header: {
                    if filter == .all {
                        sectionHeader(ReChordL10n.string("albums", fallback: "Albums"))
                    }
                }
            }

            if !richResults.playlists.isEmpty {
                Section {
                    ForEach(richResults.playlists) { playlist in
                        collectionResultRow(playlist)
                            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                            .listRowBackground(colors.background)
                            .listRowSeparatorTint(colors.outline.opacity(0.6))
                    }
                } header: {
                    if filter == .all {
                        sectionHeader(ReChordL10n.string("playlists", fallback: "Playlists"))
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background(colors.background)
    }

    // MARK: - Flat Results (JioSaavn, Add-ons, Local)

    @ViewBuilder
    private var flatSongsResultsBody: some View {
        List {
            ForEach(Array(flatSongs.enumerated()), id: \.element.id) { index, song in
                songResultRow(song, collection: flatSongs, index: index, recordHistory: scope != .local)
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 8))
                    .listRowBackground(colors.background)
                    .listRowSeparatorTint(colors.outline.opacity(0.6))
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background(colors.background)
    }

    // MARK: - Top Result Card (Android TopResultCard Parity)

    @ViewBuilder
    private func topResultCard(_ item: BrowseItem) -> some View {
        let isArtist: Bool = {
            if case .collection(let c) = item { return c.kind == .artist }
            return false
        }()
        let isPlayingCurrent: Bool = {
            if case .song(let s) = item { return player.currentSong?.videoId == s.videoId }
            return false
        }()

        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Button {
                    openTopResult(item)
                } label: {
                    HStack(spacing: 14) {
                        ZStack {
                            SongArtworkView(
                                remoteURL: item.thumbnailURL,
                                size: 56,
                                cornerRadius: isArtist ? 28 : 8,
                                placeholderSymbol: isArtist ? "person.fill" : "music.note",
                                showBorder: true
                            )
                            if isPlayingCurrent {
                                SearchPlayingBarsOverlay(
                                    isPlaying: player.isPlaying,
                                    cornerRadius: isArtist ? 28 : 8,
                                    size: 56,
                                    reduceMotion: player.settings.reduceAnimation || player.settings.highPerformanceMode
                                )
                            }
                        }

                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.title)
                                .font(.system(size: 17, weight: .bold))
                                .foregroundStyle(colors.onBackground)
                                .lineLimit(2)
                            if !item.subtitle.isEmpty {
                                Text(item.subtitle)
                                    .font(.system(size: 13))
                                    .foregroundStyle(colors.onSurfaceVariant)
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if case .song(let song) = item {
                    SongRowOverflowButton(
                        song: song,
                        player: player,
                        online: online,
                        colors: colors,
                        onOpenSongInfo: { infoSong = song }
                    )
                }
            }

            HStack(spacing: 10) {
                Button {
                    ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
                    playTopResult(item)
                } label: {
                    Label(ReChordL10n.string("play", fallback: "Play"), systemImage: "play.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(colors.onPrimary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 38)
                        .background(Capsule().fill(colors.primary))
                }
                .buttonStyle(.plain)

                Button {
                    ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
                    secondaryTopResultAction(item)
                } label: {
                    let isSong: Bool = {
                        if case .song = item { return true }
                        return false
                    }()
                    Label(
                        isSong
                            ? ReChordL10n.string("add_to_queue", fallback: "Queue")
                            : ReChordL10n.string("playlist_action", fallback: "Open"),
                        systemImage: isSong ? "text.append" : "music.note.list"
                    )
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(colors.onBackground)
                    .frame(maxWidth: .infinity)
                    .frame(height: 38)
                    .background(
                        Capsule()
                            .stroke(colors.outline, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(colors.surfaceVariant)
        )
        .overlay {
            if colors.isAmoled {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(colors.outline, lineWidth: 0.75)
            }
        }
    }

    // MARK: - Result Rows

    @ViewBuilder
    private func songResultRow(
        _ song: Song,
        collection: [Song],
        index: Int,
        recordHistory: Bool
    ) -> some View {
        let isCurrent = player.currentSong?.videoId == song.videoId

        HStack(spacing: 10) {
            Button {
                ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
                isSearchFocused = false
                if recordHistory {
                    history.recordSong(song)
                }
                player.playCollection(collection, startIndex: index)
            } label: {
                HStack(spacing: 12) {
                    ZStack {
                        SongArtworkView(song: song, size: 52, cornerRadius: 8, showBorder: true)
                        if isCurrent {
                            SearchPlayingBarsOverlay(
                                isPlaying: player.isPlaying,
                                cornerRadius: 8,
                                reduceMotion: player.settings.reduceAnimation || player.settings.highPerformanceMode
                            )
                        }
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(song.title)
                            .font(.system(size: 15, weight: isCurrent ? .semibold : .medium))
                            .foregroundStyle(colors.onBackground)
                            .lineLimit(1)
                        Text(song.artist)
                            .font(.system(size: 13))
                            .foregroundStyle(colors.onSurfaceVariant)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    if song.sourceKind == .local || song.isLossless, let badge = song.technicalBadgeText {
                        Text(badge)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(colors.onSurfaceVariant)
                    }
                }
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            SongRowOverflowButton(
                song: song,
                player: player,
                online: online,
                colors: colors,
                onOpenSongInfo: { infoSong = song }
            )
        }
        .contextMenu {
            SongActionsMenuItems(
                song: song,
                player: player,
                online: online,
                onOpenSongInfo: { infoSong = song }
            )
        }
        .swipeActions(edge: .trailing) {
            queueSwipeButton(for: song)
            if song.sourceKind != .local && player.settings.appMode != .localOnly {
                Button {
                    Task { try? await online.downloadTrack(song, settings: player.settings) }
                } label: {
                    Label(ReChordL10n.string("download", fallback: "Download"), systemImage: "arrow.down.circle")
                }
                .tint(Color(white: 0.42))
            }
        }
    }

    @ViewBuilder
    private func collectionResultRow(_ collection: BrowseCollection) -> some View {
        let isArtist = collection.kind == .artist
        Button {
            ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
            isSearchFocused = false
            history.recordBrowse(
                type: historyType(for: collection.kind),
                browseId: collection.browseId,
                title: collection.title,
                subtitle: collection.subtitle,
                thumbnailURL: collection.thumbnailURL?.absoluteString
            )
            navPath.append(collection)
        } label: {
            HStack(spacing: 12) {
                SongArtworkView(
                    remoteURL: collection.thumbnailURL,
                    size: 52,
                    cornerRadius: isArtist ? 26 : 8,
                    placeholderSymbol: isArtist ? "person.fill" : "square.stack.fill",
                    showBorder: true
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text(collection.title)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(colors.onBackground)
                        .lineLimit(1)
                    Text(collection.subtitle.isEmpty ? collectionKindLabel(collection.kind) : collection.subtitle)
                        .font(.system(size: 13))
                        .foregroundStyle(colors.onSurfaceVariant)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(colors.onSurfaceVariant.opacity(0.65))
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func queueSwipeButton(for song: Song) -> some View {
        Button {
            if player.settings.playNextOnSwipe {
                player.playNext(song)
            } else {
                player.addToQueue(song)
            }
        } label: {
            Label(
                player.settings.playNextOnSwipe
                    ? ReChordL10n.string("play_next", fallback: "Play Next")
                    : ReChordL10n.string("add_to_queue", fallback: "Add to Queue"),
                systemImage: player.settings.playNextOnSwipe ? "text.insert" : "text.append"
            )
        }
        .tint(Color(white: 0.28))
    }

    @ViewBuilder
    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 18, weight: .bold))
            .foregroundStyle(colors.onBackground)
            .textCase(nil)
            .padding(.vertical, 4)
    }

    // MARK: - Loading Skeleton & Empty States

    @ViewBuilder
    private var loadingSkeletonBody: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                ForEach(0..<6, id: \.self) { idx in
                    HStack(spacing: 12) {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(colors.surfaceVariant)
                            .frame(width: 52, height: 52)
                        VStack(alignment: .leading, spacing: 8) {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(colors.surfaceVariant)
                                .frame(width: idx.isMultiple(of: 2) ? 180 : 140, height: 14)
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(colors.surfaceVariant.opacity(0.75))
                                .frame(width: idx.isMultiple(of: 2) ? 110 : 150, height: 11)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .redacted(reason: .placeholder)
                }
            }
            .padding(.top, 12)
        }
        .background(colors.background)
    }

    @ViewBuilder
    private var noResultsBody: some View {
        let message: String = {
            switch scope {
            case .local:
                return ReChordL10n.format(
                    "search_library_no_results",
                    fallback: "Nothing in Local Music matches “%@”.",
                    trimmedQuery
                )
            case .addons:
                return ReChordL10n.format(
                    "search_addons_no_results",
                    fallback: "No addon has “%@”.",
                    trimmedQuery
                )
            case .youtube, .jiosaavn:
                return ReChordL10n.string("no_results", fallback: "No results")
            }
        }()
        emptyStatePrompt(symbol: "magnifyingglass", message: message)
    }

    @ViewBuilder
    private var searchFailedBody: some View {
        VStack(spacing: 16) {
            Spacer(minLength: 48)
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(colors.onSurfaceVariant.opacity(0.6))
            Text(ReChordL10n.string("search_failed", fallback: "Couldn’t load results"))
                .font(.system(size: 15))
                .foregroundStyle(colors.onSurfaceVariant)
                .multilineTextAlignment(.center)
            Button {
                ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
                submitSearch(for: trimmedQuery, recordInHistory: false)
            } label: {
                Text(ReChordL10n.string("retry", fallback: "Retry"))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(colors.onBackground)
                    .padding(.horizontal, 22)
                    .frame(height: 38)
                    .background(Capsule().stroke(colors.outline, lineWidth: 1))
            }
            .buttonStyle(.plain)
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .background(colors.background)
    }

    @ViewBuilder
    private func emptyStatePrompt(symbol: String, message: String) -> some View {
        VStack(spacing: 12) {
            Spacer(minLength: 48)
            Image(systemName: symbol)
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(colors.onSurfaceVariant.opacity(0.6))
            Text(message)
                .font(.system(size: 15))
                .foregroundStyle(colors.onSurfaceVariant)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 36)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Actions & Search Pipeline

    private func scopeLabel(_ scope: OnlineMusicStore.SearchScope) -> String {
        switch scope {
        case .youtube: return ReChordL10n.string("search_source_youtube", fallback: "YouTube")
        case .jiosaavn: return "JioSaavn"
        case .addons: return ReChordL10n.string("search_source_addons", fallback: "Addons")
        case .local: return ReChordL10n.string("local_music", fallback: "Local")
        }
    }

    private func collectionKindLabel(_ kind: BrowseCollectionKind) -> String {
        switch kind {
        case .artist: return ReChordL10n.string("artist", fallback: "Artist")
        case .album: return ReChordL10n.string("album", fallback: "Album")
        case .playlist: return ReChordL10n.string("playlist", fallback: "Playlist")
        }
    }

    private func historyType(for kind: BrowseCollectionKind) -> SearchHistoryEntityType {
        switch kind {
        case .artist: return .artist
        case .album: return .album
        case .playlist: return .playlist
        }
    }

    private func reconcileActiveScope() {
        if !availableScopes.contains(scope) {
            scope = availableScopes.first ?? .local
        }
    }

    private func clearQuery() {
        typeaheadGeneration &+= 1
        searchGeneration &+= 1
        typeaheadTask?.cancel()
        searchTask?.cancel()
        query = ""
        lastSubmittedQuery = ""
        typeahead = SearchTypeaheadResult()
        richResults = OnlineSearchResults()
        flatSongs = []
        isSearching = false
        isLoadingTypeahead = false
        hasSubmittedCurrentQuery = false
        searchFailed = false
    }

    private func handleHistoryTap(_ entry: SearchHistoryEntry) {
        ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
        isSearchFocused = false
        switch entry.type {
        case .query:
            query = entry.query
            submitSearch(for: entry.query)
        case .song:
            if let song = entry.song {
                history.recordSong(song)
                player.playCollection([song], startIndex: 0)
            } else {
                query = entry.title
                submitSearch(for: entry.title)
            }
        case .artist, .album, .playlist:
            if let browseId = entry.browseId, !browseId.isEmpty {
                let kind: BrowseCollectionKind = entry.type == .artist ? .artist : (entry.type == .album ? .album : .playlist)
                let col = BrowseCollection(
                    browseId: browseId,
                    title: entry.title,
                    subtitle: entry.subtitle,
                    thumbnailURL: entry.thumbnailURL.flatMap(URL.init(string:)),
                    kind: kind
                )
                history.recordBrowse(
                    type: entry.type,
                    browseId: browseId,
                    title: entry.title,
                    subtitle: entry.subtitle,
                    thumbnailURL: entry.thumbnailURL
                )
                navPath.append(col)
            } else {
                query = entry.title
                submitSearch(for: entry.title)
            }
        }
    }

    private func openTopResult(_ item: BrowseItem) {
        isSearchFocused = false
        switch item {
        case .song(let song):
            history.recordSong(song)
            player.playCollection([song] + richResults.songs, startIndex: 0)
        case .collection(let col):
            history.recordBrowse(
                type: historyType(for: col.kind),
                browseId: col.browseId,
                title: col.title,
                subtitle: col.subtitle,
                thumbnailURL: col.thumbnailURL?.absoluteString
            )
            navPath.append(col)
        }
    }

    private func playTopResult(_ item: BrowseItem) {
        isSearchFocused = false
        switch item {
        case .song(let song):
            history.recordSong(song)
            player.playCollection([song] + richResults.songs, startIndex: 0)
        case .collection(let col):
            history.recordBrowse(
                type: historyType(for: col.kind),
                browseId: col.browseId,
                title: col.title,
                subtitle: col.subtitle,
                thumbnailURL: col.thumbnailURL?.absoluteString
            )
            Task {
                if let page = try? await online.innerTube.browse(browseId: col.browseId) {
                    let tracks: [Song] = page.shelves.flatMap(\.items).compactMap { item in
                        if case .song(let s) = item { return s }
                        return nil
                    }
                    if !tracks.isEmpty {
                        player.playCollection(tracks, startIndex: 0)
                        return
                    }
                }
                navPath.append(col)
            }
        }
    }

    private func secondaryTopResultAction(_ item: BrowseItem) {
        switch item {
        case .song(let song):
            player.addToQueue(song)
        case .collection(let col):
            openTopResult(.collection(col))
        }
    }

    private func handleQueryTyping(_ text: String) {
        typeaheadGeneration &+= 1
        searchGeneration &+= 1
        typeaheadTask?.cancel()
        searchTask?.cancel()
        isSearching = false
        isLoadingTypeahead = false
        hasSubmittedCurrentQuery = false
        searchFailed = false

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            typeahead = SearchTypeaheadResult()
            richResults = OnlineSearchResults()
            flatSongs = []
            return
        }

        if scope == .local {
            flatSongs = filterLocalSongs(matching: trimmed)
            hasSubmittedCurrentQuery = true
            return
        }

        if scope == .youtube {
            let generation = typeaheadGeneration
            isLoadingTypeahead = true
            typeaheadTask = Task {
                defer {
                    if typeaheadGeneration == generation {
                        isLoadingTypeahead = false
                    }
                }
                try? await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled, typeaheadGeneration == generation else { return }
                let fetched = await online.searchTypeahead(for: trimmed)
                if !Task.isCancelled && typeaheadGeneration == generation {
                    typeahead = fetched
                }
            }
            return
        }

        // JioSaavn / Add-ons debounced live search
        let activeScope = scope
        let generation = searchGeneration
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(420))
            guard !Task.isCancelled, searchGeneration == generation else { return }
            isSearching = true
            defer {
                if searchGeneration == generation {
                    isSearching = false
                }
            }
            let found = await online.search(query: trimmed, scope: activeScope)
            if !Task.isCancelled && searchGeneration == generation {
                flatSongs = found
                hasSubmittedCurrentQuery = true
            }
        }
    }

    private func submitSearch(for text: String, recordInHistory: Bool = true) {
        typeaheadGeneration &+= 1
        searchGeneration &+= 1
        typeaheadTask?.cancel()
        searchTask?.cancel()
        isLoadingTypeahead = false
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            clearQuery()
            return
        }
        lastSubmittedQuery = trimmed
        if query != trimmed {
            query = trimmed
        }
        searchFailed = false
        isSearchFocused = false

        if recordInHistory && scope != .local {
            history.recordQuery(trimmed)
        }

        if scope == .local {
            flatSongs = filterLocalSongs(matching: trimmed)
            isSearching = false
            hasSubmittedCurrentQuery = true
            return
        }

        let activeScope = scope
        let activeFilter = filter
        let generation = searchGeneration
        richResults = OnlineSearchResults()
        flatSongs = []
        isSearching = true
        hasSubmittedCurrentQuery = true
        searchTask = Task {
            defer {
                if searchGeneration == generation {
                    isSearching = false
                }
            }
            if activeScope == .youtube {
                do {
                    let found = try await online.searchRichChecked(query: trimmed, filter: activeFilter)
                    if !Task.isCancelled && searchGeneration == generation {
                        richResults = found
                        searchFailed = false
                    }
                } catch {
                    if !Task.isCancelled && !(error is CancellationError) && searchGeneration == generation {
                        richResults = OnlineSearchResults()
                        searchFailed = true
                    }
                }
            } else {
                let found = await online.search(query: trimmed, scope: activeScope)
                if !Task.isCancelled && searchGeneration == generation {
                    flatSongs = found
                }
            }
        }
    }

    private func filterLocalSongs(matching query: String) -> [Song] {
        let tokens = query
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return [] }
        return library.snapshot.songs.filter { song in
            tokens.allSatisfy { token in
                song.title.localizedCaseInsensitiveContains(token)
                    || song.artist.localizedCaseInsensitiveContains(token)
                    || (song.albumName?.localizedCaseInsensitiveContains(token) ?? false)
            }
        }
    }
}

// MARK: - SearchFieldPill (Android SearchField.kt Parity: 46 pt height, 11 pt radius)

private struct SearchFieldPill: View {
    @Binding var text: String
    let placeholder: String
    var isFocused: FocusState<Bool>.Binding
    let colors: ReChordColors
    let onSubmit: () -> Void
    let onClear: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onSubmit) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(colors.onSurfaceVariant)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(ReChordL10n.string("search", fallback: "Search"))

            TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(colors.onSurfaceVariant))
                .focused(isFocused)
                .font(.system(size: 15))
                .foregroundStyle(colors.onBackground)
                .submitLabel(.search)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .onSubmit(onSubmit)

            if !text.isEmpty {
                Button(action: onClear) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 17))
                        .foregroundStyle(colors.onSurfaceVariant.opacity(0.85))
                        .frame(width: 28, height: 28)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(ReChordL10n.string("clear_search", fallback: "Clear search"))
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 46)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(colors.surfaceVariant)
        )
        .overlay {
            if colors.isAmoled {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(colors.outline, lineWidth: 0.75)
            }
        }
    }
}

// MARK: - PillSegmentedControl Strip (Monochrome Android Filter / Source Pills)

private struct SearchPillStrip<Item: Hashable & Identifiable>: View {
    let items: [Item]
    @Binding var selection: Item
    let label: (Item) -> String
    let colors: ReChordColors

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(items) { item in
                    let isSelected = selection == item
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            selection = item
                        }
                    } label: {
                        Text(label(item))
                            .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? colors.onPrimary : colors.onSurfaceVariant)
                            .padding(.horizontal, 14)
                            .frame(height: 32)
                            .background(
                                Capsule()
                                    .fill(isSelected ? colors.primary : colors.surfaceVariant)
                            )
                            .overlay {
                                if !isSelected && colors.isAmoled {
                                    Capsule().stroke(colors.outline, lineWidth: 0.75)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
        }
    }
}

// MARK: - Animated Playing Bars Overlay (52 pt Thumbnail Active Track Indicator)

private struct SearchPlayingBarsOverlay: View {
    let isPlaying: Bool
    let cornerRadius: CGFloat
    var size: CGFloat = 52
    var reduceMotion: Bool = false

    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Color.black.opacity(0.48))
            if isPlaying && !reduceMotion {
                TimelineView(.animation(minimumInterval: 1.0 / 15.0, paused: scenePhase != .active)) { context in
                    let t = context.date.timeIntervalSinceReferenceDate
                    HStack(alignment: .bottom, spacing: 2.5) {
                        ForEach(0..<3, id: \.self) { idx in
                            let phase = t * 6.5 + Double(idx) * 1.4
                            let h = 6.0 + 10.0 * (0.5 + 0.5 * sin(phase))
                            Capsule()
                                .fill(Color.white)
                                .frame(width: 3, height: h)
                        }
                    }
                    .frame(height: 18, alignment: .bottom)
                }
            } else {
                HStack(alignment: .bottom, spacing: 2.5) {
                    ForEach([8.0, 12.0, 6.0], id: \.self) { h in
                        Capsule()
                            .fill(Color.white.opacity(0.85))
                            .frame(width: 3, height: h)
                    }
                }
                .frame(height: 18, alignment: .bottom)
            }
        }
        .frame(width: size, height: size)
    }
}
