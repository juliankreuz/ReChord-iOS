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
import ReChordDesignSystem
import SwiftUI

public struct SearchView: View {
    public let player: ReChordPlayerEngine
    public let library: LocalLibraryStore
    public let online: OnlineMusicStore
    public let onOpenSettings: (() -> Void)?
    public let onOpenAccountMenu: (() -> Void)?
    public let onSwipeProfile: ((Bool) -> Bool)?
    public let popToRootToken: Int

    @Environment(\.colorScheme) var colorScheme
    @Environment(\.rechordThemePreference) var themePreference
    @Environment(\.rechordHideSystemTabBar) var hideSystemTabBar
    @Environment(\.accessibilityReduceMotion) var systemReduceMotion

    @State var query = ""
    @State var scope: OnlineMusicStore.SearchScope = .youtube
    @State var filter: InnerTubeSearchFilter = .all
    @State var history = SearchHistoryStore.shared
    @State var typeahead = SearchTypeaheadResult()
    @State var richResults = OnlineSearchResults()
    @State var flatSongs: [Song] = []
    @State var isSearching = false
    @State var isLoadingMore = false
    @State var isLoadingTypeahead = false
    @State var hasSubmittedCurrentQuery = false
    @State var searchFailed = false
    @State var lastSubmittedQuery = ""
    @State var searchGeneration = 0
    @State var typeaheadGeneration = 0
    @State var typeaheadTask: Task<Void, Never>?
    @State var searchTask: Task<Void, Never>?
    @State var paginationTask: Task<Void, Never>?
    @State var infoSong: Song?
    @State var playlistPickerSong: Song?
    @State var navPath = NavigationPath()
    @FocusState var isSearchFocused: Bool

    public init(
        player: ReChordPlayerEngine,
        library: LocalLibraryStore,
        online: OnlineMusicStore,
        onOpenSettings: (() -> Void)? = nil,
        onOpenAccountMenu: (() -> Void)? = nil,
        onSwipeProfile: ((Bool) -> Bool)? = nil,
        popToRootToken: Int = 0
    ) {
        self.player = player
        self.library = library
        self.online = online
        self.onOpenSettings = onOpenSettings
        self.onOpenAccountMenu = onOpenAccountMenu
        self.onSwipeProfile = onSwipeProfile
        self.popToRootToken = popToRootToken
    }

    var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var hasEnabledAddonSources: Bool {
        (online.qobuzEnabled && online.qobuz.isSignedIn && online.qobuz.canStream)
            || online.addons.contains(where: \.enabled)
    }

    var availableScopes: [OnlineMusicStore.SearchScope] {
        if player.settings.appMode == .localOnly {
            return [.local]
        }
        // Exact Android SearchScreen.kt source order: YouTube · Library · Addons (+ JioSaavn when enabled)
        var scopes: [OnlineMusicStore.SearchScope] = [.youtube, .local, .addons]
        if player.settings.jioSaavnEnabled {
            scopes.append(.jiosaavn)
        }
        return scopes
    }

    var reduceMotion: Bool {
        systemReduceMotion || player.settings.reduceAnimation || player.settings.highPerformanceMode
    }

    var availableFilters: [InnerTubeSearchFilter] {
        InnerTubeSearchFilter.available(signedIn: online.isSignedInToYouTube)
    }

    var searchPlaceholder: String {
        switch scope {
        case .youtube, .jiosaavn:
            return ReChordL10n.string("search_hint", fallback: "Artists, Songs, Lyrics and More")
        case .local:
            return ReChordL10n.string("search_library_hint", fallback: "Songs, Artists and Albums")
        case .addons:
            return ReChordL10n.string("search_addons_hint", fallback: "Search your addons")
        }
    }

    var hasAnyResults: Bool {
        if scope == .youtube {
            return !richResults.isEmpty
        }
        return !flatSongs.isEmpty
    }

    var showSourceSwitcher: Bool {
        trimmedQuery.isEmpty && availableScopes.count > 1
    }

    var showCategoryFilters: Bool {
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

                // Source switcher — PillSegmentedControl animated out while typing (Android SearchScreen.kt parity)
                if showSourceSwitcher {
                    SearchPillSegmentedControl(
                        items: availableScopes,
                        selection: $scope,
                        label: scopeLabel,
                        scrollable: availableScopes.count > 3,
                        reduceMotion: reduceMotion,
                        hapticEnabled: player.settings.hapticFeedback,
                        colors: colors
                    )
                    .padding(.bottom, 10)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }

                // YouTube category filters — scrollable PillSegmentedControl once search is submitted
                if showCategoryFilters {
                    SearchPillSegmentedControl(
                        items: availableFilters,
                        selection: $filter,
                        label: filterLabel,
                        scrollable: true,
                        reduceMotion: reduceMotion,
                        hapticEnabled: player.settings.hapticFeedback,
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
            .rechordInteractiveBackNavigation(popToRootToken: popToRootToken) {
                isSearchFocused = true
            }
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
            .onDisappear {
                typeaheadTask?.cancel()
                typeaheadTask = nil
                searchTask?.cancel()
                searchTask = nil
                paginationTask?.cancel()
                paginationTask = nil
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
            .sheet(item: $playlistPickerSong) { song in
                PlaylistPickerSheet(songs: [song], online: online)
            }
            #if os(iOS)
            .toolbar(hideSystemTabBar ? .hidden : .visible, for: .tabBar)
            #endif
        }
        .tint(colors.primary)
    }

    // MARK: - Content State Machine

    @ViewBuilder
    var contentBody: some View {
        if trimmedQuery.isEmpty {
            emptyOrHistoryBody
        } else if scope == .youtube && !hasSubmittedCurrentQuery {
            youtubeTypeaheadBody
        } else if isSearching && !hasAnyResults {
            loadingSkeletonBody
        } else if searchFailed && !hasAnyResults && scope != .local {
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
    var emptyOrHistoryBody: some View {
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

        if scope == .addons && !hasEnabledAddonSources {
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
    func recentHistoryRow(_ entry: SearchHistoryEntry) -> some View {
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
                            if let historySong = entry.song {
                                SongArtworkView(
                                    song: historySong,
                                    size: 52,
                                    cornerRadius: isArtist ? 26 : 8,
                                    placeholderSymbol: isArtist ? "person.fill" : "music.note",
                                    showBorder: true
                                )
                            } else {
                                SongArtworkView(
                                    remoteURL: entry.thumbnailURL
                                        .flatMap(URL.init(string:))
                                        .map(CleartextGuard.upgradingPublicHTTPToHTTPS),
                                    size: 52,
                                    cornerRadius: isArtist ? 26 : 8,
                                    placeholderSymbol: isArtist ? "person.fill" : "music.note",
                                    showBorder: true
                                )
                            }
                            if isPlayingCurrent {
                                SearchPlayingBarsOverlay(
                                    isPlaying: player.isPlaying,
                                    cornerRadius: isArtist ? 26 : 8,
                                    reduceMotion: reduceMotion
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

}
