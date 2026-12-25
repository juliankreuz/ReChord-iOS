// ReChordUI — Home screen (Android HomeScreen.kt + Apple Music layout grammar).
// Top-left ReChord logo, Top Picks carousel, Recents/Quick Picks 4-row horizontal pager,
// Explore & Radio shortcuts, Find Your Mood tiles, personalized editorial shelves with continuation paging.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordNetwork
import ReChordDesignSystem
import SwiftUI

public struct HomeView: View {
    public let player: ReChordPlayerEngine
    public let library: LocalLibraryStore
    public let online: OnlineMusicStore
    public let stats: ListeningStatsStore?
    public let onOpenSettings: (() -> Void)?
    public let onOpenAccountMenu: (() -> Void)?
    public let onSwipeProfile: ((Bool) -> Bool)?
    public let popToRootToken: Int

    @Environment(\.colorScheme) var colorScheme
    @Environment(\.rechordThemePreference) var themePreference
    @Environment(\.rechordHideSystemTabBar) var hideSystemTabBar
    @Environment(\.accessibilityReduceMotion) var systemReduceMotion

    @State var showSignIn = false
    @State var showReplayYearStory = false
    @State var selectedCollection: BrowseCollection?
    @State var selectedMood: HomeMoodDestination?
    @State var showExplorePage = false
    @State var showRadioPage = false
    @State var showAllMoodsPage = false
    @State var infoSong: Song?
    @State var scrollToTopToken = 0

    public init(
        player: ReChordPlayerEngine,
        library: LocalLibraryStore,
        online: OnlineMusicStore,
        stats: ListeningStatsStore? = nil,
        onOpenSettings: (() -> Void)? = nil,
        onOpenAccountMenu: (() -> Void)? = nil,
        onSwipeProfile: ((Bool) -> Bool)? = nil,
        popToRootToken: Int = 0
    ) {
        self.player = player
        self.library = library
        self.online = online
        self.stats = stats
        self.onOpenSettings = onOpenSettings
        self.onOpenAccountMenu = onOpenAccountMenu
        self.onSwipeProfile = onSwipeProfile
        self.popToRootToken = popToRootToken
    }

    var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    var overrides: [String: Bool] {
        player.settings.homeSectionOverrides
    }

    var arrangedShelves: [BrowseShelf] {
        online.arrangedHomeShelves(
            overrides: overrides,
            hideVideos: player.settings.hideHomeVideos
        )
    }

    var featuredPicks: [TopPick] {
        guard HomeSections.visible(HomeSections.carousel, overrides: overrides) else { return [] }
        var cards: [TopPick] = []
        if HomeSections.visible(HomeSections.continueListening, overrides: overrides),
           let current = player.currentSong {
            cards.append(TopPick(
                id: "continue:\(current.videoId)",
                kind: .continueListening,
                eyebrow: player.isPlaying ? "Now Playing" : "Continue Listening",
                title: current.title,
                subtitle: current.artist,
                thumbnailURL: current.thumbnailURL,
                songs: [current]
            ))
        }
        for pick in online.topPicks {
            switch pick.kind {
            case .latestRelease:
                if HomeSections.visible(HomeSections.release, overrides: overrides) {
                    cards.append(pick)
                }
            case .relatedSong, .rediscoverLiked:
                if HomeSections.visible(HomeSections.song, overrides: overrides) {
                    cards.append(pick)
                }
            case .artistAndSimilar:
                if HomeSections.visible(HomeSections.artist, overrides: overrides) {
                    cards.append(pick)
                }
            case .continueListening:
                break
            }
        }
        return cards
    }

    var showExploreShortcut: Bool {
        HomeSections.visible(HomeSections.explore, overrides: overrides)
    }

    var showRadioShortcut: Bool {
        HomeSections.visible(HomeSections.radio, overrides: overrides)
    }

    var showMoodsShelf: Bool {
        HomeSections.visible(HomeSections.moods, overrides: overrides)
    }

    var replayYear: Int? {
        ReplayYearRule.yearShown()
    }

    var replayFallbackSongs: [Song] {
        var songs: [Song] = []
        if let recents = online.recentsShelf {
            for item in recents.items {
                if case .song(let song) = item {
                    songs.append(song)
                }
            }
        }
        if songs.isEmpty {
            for pick in featuredPicks {
                songs.append(contentsOf: pick.songs)
            }
        }
        return songs
    }

    var replayYearSummary: ReplayYearSummary? {
        guard let year = replayYear else { return nil }
        if let stats {
            return stats.yearSummary(for: year, fallbackSongs: replayFallbackSongs)
        }
        return ReplayYearSummary(
            year: year,
            summary: ReplaySummary(totalPlays: 0, totalMinutes: 0, monthCount: 0, topTracks: [], topArtists: []),
            uniqueTrackCount: 0,
            uniqueArtistCount: 0,
            monthTops: [],
            leadArtworkURL: featuredPicks.first?.thumbnailURL ?? online.recentsShelf?.items.first?.thumbnailURL
        )
    }

    var replayLeadArtworkURL: URL? {
        replayYearSummary?.leadArtworkURL
            ?? featuredPicks.first?.thumbnailURL
            ?? online.recentsShelf?.items.first?.thumbnailURL
            ?? arrangedShelves.first?.items.first?.thumbnailURL
    }

    public var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 26) {
                        Color.clear
                            .frame(height: 0)
                            .id("home-top")

                        if let year = replayYear {
                            HStack {
                                ReplayYearButton(
                                    year: year,
                                    artworkURL: replayLeadArtworkURL,
                                    reduceAnimation: player.settings.highPerformanceMode
                                ) {
                                    showReplayYearStory = true
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 16)
                            .padding(.bottom, -10)
                        }

                        if !featuredPicks.isEmpty {
                            topPicksCarousel
                        }

                        accountStatusBanner

                        if !library.snapshot.albums.isEmpty {
                            localAlbumsShelf
                        }

                        if online.isLoadingHome && arrangedShelves.isEmpty {
                            HStack {
                                Spacer()
                                ProgressView("Loading shelves…")
                                    .tint(colors.primary)
                                    .padding(.vertical, 36)
                                Spacer()
                            }
                        } else if let err = online.lastHomeError, arrangedShelves.isEmpty {
                            homeErrorState(message: err)
                        } else {
                            let shelves = arrangedShelves
                            let shortcutsIndex = shelves.firstIndex(where: { $0.sectionKey != HomeSections.recents }) ?? shelves.count
                            let moodIndex = shelves.firstIndex(where: {
                                $0.sectionKey != HomeSections.recents && $0.sectionKey != HomeSections.quickPicks
                            }) ?? shelves.count

                            ForEach(Array(shelves.enumerated()), id: \.element.id) { index, shelf in
                                if index == shortcutsIndex && (showExploreShortcut || showRadioShortcut) {
                                    homeShortcutsBlock
                                }
                                if index == moodIndex && showMoodsShelf {
                                    findYourMoodShelf
                                }
                                shelfView(shelf)
                                    .onAppear {
                                        if index >= max(0, shelves.count - 2) && online.homeContinuationToken != nil {
                                            Task { await online.loadMoreHome() }
                                        }
                                    }
                            }

                            if shortcutsIndex == shelves.count && (showExploreShortcut || showRadioShortcut) {
                                homeShortcutsBlock
                            }
                            if moodIndex == shelves.count && showMoodsShelf {
                                findYourMoodShelf
                            }

                            if online.isLoadingMoreHome {
                                HStack {
                                    Spacer()
                                    ProgressView()
                                        .tint(colors.primary)
                                        .padding(.vertical, 12)
                                    Spacer()
                                }
                            }
                        }
                    }
                    .padding(.top, 8)
                    .padding(.bottom, 20)
                }
                .onChange(of: online.authRevision) { _, _ in
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo("home-top", anchor: .top)
                    }
                }
                .onChange(of: scrollToTopToken) { _, _ in
                    let reduceMotion = systemReduceMotion
                        || player.settings.reduceAnimation
                        || player.settings.highPerformanceMode
                    if reduceMotion {
                        proxy.scrollTo("home-top", anchor: .top)
                    } else {
                        withAnimation(.easeOut(duration: 0.22)) {
                            proxy.scrollTo("home-top", anchor: .top)
                        }
                    }
                }
                .rechordInteractiveBackNavigation(popToRootToken: popToRootToken) {
                    scrollToTopToken &+= 1
                }
            }
            .background(colors.background.ignoresSafeArea())
            .navigationTitle("")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(hideSystemTabBar ? .hidden : .visible, for: .tabBar)
            #endif
            .refreshable {
                async let h: Void = online.refreshHome(force: true)
                async let e: Void = online.refreshExplore(force: true)
                _ = await (h, e)
            }
            .task {
                if online.homeShelves.isEmpty {
                    await online.refreshHome()
                }
                if online.exploreShelves.isEmpty && online.moodGenreSections.isEmpty {
                    await online.refreshExplore()
                }
            }
            .toolbar {
                #if os(iOS)
                ToolbarItem(placement: .topBarLeading) {
                    ReChordLogoMark(color: colors.onBackground, size: 32)
                        .fixedSize()
                        .padding(.leading, 2)
                }
                #else
                ToolbarItem(placement: .navigation) {
                    ReChordLogoMark(color: colors.onBackground, size: 28)
                        .fixedSize()
                }
                #endif

                ToolbarItem(placement: .primaryAction) {
                    if let action = onOpenAccountMenu ?? onOpenSettings {
                        TopBarSettingsButton(
                            isSignedIn: online.isSignedInToYouTube,
                            avatarURL: online.activeAvatarURL,
                            colors: colors,
                            onSwipeProfile: onSwipeProfile,
                            action: action
                        )
                    } else {
                        Button {
                            showSignIn = true
                        } label: {
                            Image(systemName: online.isSignedInToYouTube ? "person.crop.circle.fill" : "person.crop.circle")
                                .foregroundStyle(colors.onBackground)
                        }
                        .accessibilityLabel("YouTube Music Account")
                    }
                }
            }
            .sheet(isPresented: $showSignIn) {
                YouTubeSignInSheet(online: online)
            }
            #if os(iOS)
            .fullScreenCover(isPresented: $showReplayYearStory) {
                if let summary = replayYearSummary {
                    ReplayYearStoryView(yearSummary: summary) {
                        showReplayYearStory = false
                    }
                    .presentationBackground(.clear)
                }
            }
            #else
            .sheet(isPresented: $showReplayYearStory) {
                if let summary = replayYearSummary {
                    ReplayYearStoryView(yearSummary: summary) {
                        showReplayYearStory = false
                    }
                }
            }
            #endif
            .sheet(item: $infoSong) { song in
                SongInfoSheet(song: song)
            }
            .navigationDestination(item: $selectedCollection) { collection in
                BrowseCollectionDetailView(collection: collection, player: player, online: online)
            }
            .navigationDestination(item: $selectedMood) { destination in
                MoodCategoryDetailView(destination: destination, player: player, online: online)
            }
            .navigationDestination(isPresented: $showExplorePage) {
                HomeExploreDetailView(player: player, online: online)
            }
            .navigationDestination(isPresented: $showRadioPage) {
                HomeRadioDetailView(player: player, library: library, online: online)
            }
            .navigationDestination(isPresented: $showAllMoodsPage) {
                AllMoodsGridView(player: player, online: online, colors: colors)
            }
        }
        .tint(colors.primary)
    }

}
