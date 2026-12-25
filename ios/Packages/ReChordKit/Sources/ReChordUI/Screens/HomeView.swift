// ReChordUI — Home screen (Android HomeScreen.kt + Apple Music layout grammar).
// Top-left ReChord logo, Top Picks carousel, Recents/Quick Picks 4-row horizontal pager,
// Explore & Radio shortcuts, Find Your Mood tiles, personalized editorial shelves with continuation paging.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordNetwork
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

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @Environment(\.rechordHideSystemTabBar) private var hideSystemTabBar
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    @State private var showSignIn = false
    @State private var showReplayYearStory = false
    @State private var selectedCollection: BrowseCollection?
    @State private var selectedMood: HomeMoodDestination?
    @State private var showExplorePage = false
    @State private var showRadioPage = false
    @State private var showAllMoodsPage = false
    @State private var infoSong: Song?
    @State private var scrollToTopToken = 0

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

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private var overrides: [String: Bool] {
        player.settings.homeSectionOverrides
    }

    private var arrangedShelves: [BrowseShelf] {
        online.arrangedHomeShelves(
            overrides: overrides,
            hideVideos: player.settings.hideHomeVideos
        )
    }

    private var featuredPicks: [TopPick] {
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

    private var showExploreShortcut: Bool {
        HomeSections.visible(HomeSections.explore, overrides: overrides)
    }

    private var showRadioShortcut: Bool {
        HomeSections.visible(HomeSections.radio, overrides: overrides)
    }

    private var showMoodsShelf: Bool {
        HomeSections.visible(HomeSections.moods, overrides: overrides)
    }

    private var replayYear: Int? {
        ReplayYearRule.yearShown()
    }

    private var replayFallbackSongs: [Song] {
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

    private var replayYearSummary: ReplayYearSummary? {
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

    private var replayLeadArtworkURL: URL? {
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

    // MARK: - Featured / Top Picks Carousel (Android TopPicksShelf Parity)

    private var topPicksCarousel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Top Picks for You")
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(colors.onBackground)
                .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 14) {
                    ForEach(featuredPicks) { pick in
                        Button {
                            handleTopPickTap(pick)
                        } label: {
                            TopPickCardView(pick: pick, colors: colors)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private func handleTopPickTap(_ pick: TopPick) {
        if !pick.songs.isEmpty {
            player.playCollection(pick.songs, startIndex: 0)
        } else if let browseId = pick.browseId {
            selectedCollection = BrowseCollection(
                browseId: browseId,
                title: pick.title,
                subtitle: pick.subtitle,
                thumbnailURL: pick.thumbnailURL,
                kind: pick.isArtistCollection ? .artist : (pick.kind == .latestRelease ? .album : .playlist)
            )
        }
    }

    // MARK: - Account / Session Banner

    @ViewBuilder
    private var accountStatusBanner: some View {
        if let expired = online.sessionExpiredNotice {
            HStack(spacing: 14) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(colors.onBackground)

                VStack(alignment: .leading, spacing: 2) {
                    Text("YouTube Music Session Expired")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(colors.onBackground)
                    Text(expired)
                        .font(.system(size: 12.5))
                        .foregroundStyle(colors.onSurfaceVariant)
                        .lineLimit(2)
                }

                Spacer(minLength: 8)

                Button("Sign In") {
                    showSignIn = true
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(colors.onPrimary)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(colors.primary, in: Capsule())
                .buttonStyle(.plain)
            }
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(colors.surfaceVariant)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(colors.outline, lineWidth: 0.75)
            )
            .padding(.horizontal, 16)
        } else if !online.isSignedInToYouTube {
            HStack(spacing: 14) {
                Image(systemName: "person.crop.circle")
                    .font(.system(size: 26, weight: .regular))
                    .foregroundStyle(colors.onBackground)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Connect YouTube Music")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(colors.onBackground)
                    Text("Sign in for personalized Home mixes, Liked Songs, and playlists.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(colors.onSurfaceVariant)
                }

                Spacer(minLength: 8)

                Button("Sign In") {
                    showSignIn = true
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(colors.onPrimary)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(colors.primary, in: Capsule())
                .buttonStyle(.plain)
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
            .padding(.horizontal, 16)
        }
    }

    private func homeErrorState(message: String) -> some View {
        ContentUnavailableView {
            Label(
                online.sessionExpiredNotice != nil ? "Session Expired" : "Unable to Load Home",
                systemImage: online.sessionExpiredNotice != nil ? "person.crop.circle.badge.exclamationmark" : "wifi.slash"
            )
        } description: {
            Text(message)
        } actions: {
            HStack(spacing: 12) {
                if online.sessionExpiredNotice != nil {
                    Button("Sign In") {
                        showSignIn = true
                    }
                    .buttonStyle(ReChordActionButtonStyle(prominent: true))
                    .frame(maxWidth: 140)
                }
                Button("Retry") {
                    Task { await online.refreshHome(force: true) }
                }
                .buttonStyle(ReChordActionButtonStyle(prominent: online.sessionExpiredNotice == nil))
                .frame(maxWidth: 140)
            }
        }
    }

    // MARK: - Compact Home Shortcuts (Android HomeShortcutsBlock Parity)

    private var homeShortcutsBlock: some View {
        VStack(spacing: 0) {
            Divider()
                .overlay(colors.outline)
                .padding(.horizontal, 16)

            if showExploreShortcut {
                Button {
                    showExplorePage = true
                } label: {
                    homeShortcutRow(icon: "square.grid.2x2", title: "Explore")
                }
                .buttonStyle(.plain)
            }

            if showExploreShortcut && showRadioShortcut {
                Divider()
                    .overlay(colors.outline)
                    .padding(.leading, 56)
                    .padding(.trailing, 16)
            }

            if showRadioShortcut {
                Button {
                    showRadioPage = true
                } label: {
                    homeShortcutRow(icon: "dot.radiowaves.left.and.right", title: "Radio")
                }
                .buttonStyle(.plain)
            }

            Divider()
                .overlay(colors.outline)
                .padding(.horizontal, 16)
        }
    }

    private func homeShortcutRow(icon: String, title: String) -> some View {
        HStack(spacing: 16) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(colors.primary)
                .frame(width: 24)
            Text(title)
                .font(.system(size: 16, weight: .regular))
                .foregroundStyle(colors.onBackground)
                .lineLimit(1)
            Spacer()
            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(colors.onSurfaceVariant.opacity(0.6))
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 52)
        .contentShape(Rectangle())
    }

    // MARK: - Find Your Mood Shelf (Android FindYourMoodShelf Parity)

    private var findYourMoodShelf: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Find Your Mood")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(colors.onBackground)
                Spacer()
                Button("Show all") {
                    showAllMoodsPage = true
                }
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(colors.onSurfaceVariant)
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 14) {
                    ForEach(TopPickMood.coreMoods) { mood in
                        Button {
                            selectedMood = HomeMoodDestination(
                                title: mood.displayTitle,
                                browseId: TopPickMood.categoryBrowseId,
                                params: mood.params
                            )
                        } label: {
                            MoodSquareTile(mood: mood, width: 152, colors: colors)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    // MARK: - Shelf Rendering (List Pager vs. Card Carousel)

    @ViewBuilder
    private func shelfView(_ shelf: BrowseShelf) -> some View {
        if shelf.layout == .list {
            compactTrackPagerShelf(shelf)
        } else {
            browseShelfSection(shelf)
        }
    }

    /// 4-rows-per-column horizontally paged track shelf (mirrors Android `RecentShelf` / `Quick picks` / `Listen again`).
    private func compactTrackPagerShelf(_ shelf: BrowseShelf) -> some View {
        let chunks = stride(from: 0, to: shelf.items.count, by: 4).map { start in
            Array(shelf.items[start..<min(start + 4, shelf.items.count)])
        }

        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(shelf.title)
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(colors.onBackground)
                if !shelf.subtitle.isEmpty {
                    Text(shelf.subtitle)
                        .font(.system(size: 13))
                        .foregroundStyle(colors.onSurfaceVariant)
                }
            }
            .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(Array(chunks.enumerated()), id: \.offset) { _, column in
                        VStack(spacing: 6) {
                            ForEach(column) { item in
                                compactShelfRow(item, in: shelf)
                            }
                        }
                        .frame(width: 312)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private func compactShelfRow(_ item: BrowseItem, in shelf: BrowseShelf) -> some View {
        let isCurrentSong: Bool = {
            if case .song(let song) = item {
                return player.currentSong?.videoId == song.videoId
            }
            return false
        }()

        return HStack(spacing: 10) {
            Button {
                handleTap(item, in: shelf)
            } label: {
                HStack(spacing: 12) {
                    ZStack {
                        switch item {
                        case .song(let song):
                            SongArtworkView(song: song, size: 48, cornerRadius: 7)
                        case .collection(let col):
                            SongArtworkView(
                                remoteURL: col.thumbnailURL,
                                size: 48,
                                cornerRadius: col.kind == .artist ? 24 : 7,
                                placeholderSymbol: col.kind == .artist ? "person.fill" : "music.note.list"
                            )
                        }
                        if isCurrentSong && player.isPlaying {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color.black.opacity(0.45))
                                .frame(width: 48, height: 48)
                            Image(systemName: "waveform")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(Color.white)
                        }
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(colors.onBackground)
                            .lineLimit(1)
                        Text(item.subtitle)
                            .font(.system(size: 13))
                            .foregroundStyle(colors.onSurfaceVariant)
                            .lineLimit(1)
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
        .padding(.vertical, 2)
        .contextMenu {
            if case .song(let song) = item {
                SongActionsMenuItems(
                    song: song,
                    player: player,
                    online: online,
                    onOpenSongInfo: { infoSong = song }
                )
            }
        }
    }

    private var localAlbumsShelf: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Local Music")
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(colors.onBackground)
                .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 14) {
                    ForEach(library.snapshot.albums.prefix(12)) { album in
                        Button {
                            player.playCollection(album.songs, startIndex: 0)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                SongArtworkView(song: album.songs.first, size: 152, cornerRadius: 10)
                                Text(album.title)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(colors.onBackground)
                                    .lineLimit(1)
                                Text(album.artist)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(colors.onSurfaceVariant)
                                    .lineLimit(1)
                            }
                            .frame(width: 152, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private func browseShelfSection(_ shelf: BrowseShelf) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(shelf.title)
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(colors.onBackground)
                if !shelf.subtitle.isEmpty {
                    Text(shelf.subtitle)
                        .font(.system(size: 13))
                        .foregroundStyle(colors.onSurfaceVariant)
                }
            }
            .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 14) {
                    ForEach(shelf.items) { item in
                        Button {
                            handleTap(item, in: shelf)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                shelfThumbnail(item)
                                Text(item.title)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(colors.onBackground)
                                    .lineLimit(1)
                                Text(item.subtitle)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(colors.onSurfaceVariant)
                                    .lineLimit(1)
                            }
                            .frame(width: 152, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            if case .song(let song) = item {
                                SongActionsMenuItems(
                                    song: song,
                                    player: player,
                                    online: online,
                                    onOpenSongInfo: { infoSong = song }
                                )
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    @ViewBuilder
    private func shelfThumbnail(_ item: BrowseItem) -> some View {
        switch item {
        case .song(let song):
            SongArtworkView(song: song, size: 152, cornerRadius: 10)
        case .collection(let col):
            SongArtworkView(
                remoteURL: col.thumbnailURL,
                size: 152,
                cornerRadius: col.kind == .artist ? 76 : 10,
                placeholderSymbol: col.kind == .artist ? "person.fill" : "music.note.list"
            )
        }
    }

    private func handleTap(_ item: BrowseItem, in shelf: BrowseShelf) {
        switch item {
        case .song(let song):
            let songs = shelf.items.compactMap { entry -> Song? in
                if case .song(let s) = entry { return s }
                return nil
            }
            let idx = songs.firstIndex(where: { $0.videoId == song.videoId }) ?? 0
            player.playCollection(songs.isEmpty ? [song] : songs, startIndex: idx)
        case .collection(let col):
            selectedCollection = col
        }
    }
}

// MARK: - Top Pick Hero Card

private struct TopPickCardView: View {
    let pick: TopPick
    let colors: ReChordColors

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            SongArtworkView(
                remoteURL: pick.thumbnailURL,
                size: 288,
                cornerRadius: 0,
                placeholderSymbol: pick.isArtistCollection ? "person.fill" : "music.note"
            )
            .frame(width: 244, height: 288)
            .clipped()

            LinearGradient(
                colors: [
                    Color.black.opacity(0.0),
                    Color.black.opacity(0.32),
                    Color.black.opacity(0.84),
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            VStack(alignment: .leading, spacing: 3) {
                Text(pick.eyebrow.uppercased())
                    .font(.system(size: 11, weight: .bold))
                    .tracking(0.6)
                    .foregroundStyle(Color.white.opacity(0.78))
                    .lineLimit(1)
                Text(pick.title)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(Color.white)
                    .lineLimit(2)
                if !pick.subtitle.isEmpty {
                    Text(pick.subtitle)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.82))
                        .lineLimit(1)
                }
            }
            .padding(14)
        }
        .frame(width: 244, height: 288)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(colors.outline.opacity(0.65), lineWidth: 0.75)
        )
    }
}

// MARK: - Mood Tile & Moods Grid (Android FindYourMoodShelf / MoodGridPage Parity)

struct HomeMoodDestination: Hashable, Identifiable {
    var id: String { "\(browseId):\(params ?? title)" }
    let title: String
    let browseId: String
    let params: String?
}

private struct MoodSquareTile: View {
    let mood: TopPickMood
    let width: CGFloat?
    let colors: ReChordColors

    private var gradientPair: (Color, Color) {
        switch mood {
        case .energy, .motivation, .sports:
            return (Color(red: 0.62, green: 0.24, blue: 0.12), Color(red: 0.90, green: 0.44, blue: 0.16))
        case .relax, .chill, .aloneTime, .wellbeing:
            return (Color(red: 0.11, green: 0.34, blue: 0.42), Color(red: 0.20, green: 0.56, blue: 0.62))
        case .feelingBlue, .heartbreak, .sleep:
            return (Color(red: 0.13, green: 0.20, blue: 0.34), Color(red: 0.22, green: 0.36, blue: 0.56))
        case .feelGood, .morning, .summertime, .holiday:
            return (Color(red: 0.72, green: 0.45, blue: 0.10), Color(red: 0.92, green: 0.68, blue: 0.22))
        case .focus, .work, .commuting:
            return (Color(red: 0.15, green: 0.26, blue: 0.24), Color(red: 0.26, green: 0.46, blue: 0.40))
        case .love, .evening, .eatingCooking:
            return (Color(red: 0.54, green: 0.14, blue: 0.22), Color(red: 0.80, green: 0.28, blue: 0.34))
        case .party, .social, .weekend, .gaming:
            return (Color(red: 0.18, green: 0.36, blue: 0.20), Color(red: 0.32, green: 0.62, blue: 0.30))
        case .afterHours, .home, .fitness, .outdoors:
            return (Color(red: 0.22, green: 0.22, blue: 0.25), Color(red: 0.38, green: 0.38, blue: 0.42))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                LinearGradient(
                    colors: [gradientPair.0, gradientPair.1],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                Circle()
                    .fill(Color.white.opacity(0.12))
                    .frame(width: 92, height: 92)
                    .offset(x: -24, y: -22)

                Image(systemName: mood.sfSymbol)
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.92))

                VStack {
                    HStack {
                        Spacer()
                        ReChordLogoMark(color: .white, size: 15)
                            .padding(9)
                    }
                    Spacer()
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(colors.outline.opacity(0.6), lineWidth: 0.75)
            )

            Text(mood.displayTitle)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(colors.onBackground)
                .lineLimit(1)
        }
        .frame(width: width, alignment: .leading)
    }
}

private struct AllMoodsGridView: View {
    let player: ReChordPlayerEngine
    let online: OnlineMusicStore
    let colors: ReChordColors

    @State private var selectedMood: HomeMoodDestination?

    private let columns = [
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14),
    ]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 18) {
                ForEach(TopPickMood.allCases) { mood in
                    Button {
                        selectedMood = HomeMoodDestination(
                            title: mood.displayTitle,
                            browseId: TopPickMood.categoryBrowseId,
                            params: mood.params
                        )
                    } label: {
                        MoodSquareTile(mood: mood, width: nil, colors: colors)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(16)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle("Moods & Activities")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .navigationDestination(item: $selectedMood) { destination in
            MoodCategoryDetailView(destination: destination, player: player, online: online)
        }
    }
}

// MARK: - Mood / Genre Category Detail Page

private struct MoodCategoryDetailView: View {
    let destination: HomeMoodDestination
    let player: ReChordPlayerEngine
    let online: OnlineMusicStore

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    @State private var shelves: [BrowseShelf] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var selectedCollection: BrowseCollection?
    @State private var infoSong: Song?

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                if isLoading {
                    HStack {
                        Spacer()
                        ProgressView()
                            .tint(colors.primary)
                            .padding(.vertical, 48)
                        Spacer()
                    }
                } else if let errorMessage {
                    ContentUnavailableView {
                        Label("Unable to Load Category", systemImage: "wifi.slash")
                    } description: {
                        Text(errorMessage)
                    }
                } else if shelves.isEmpty {
                    ContentUnavailableView(
                        "No Playlists Found",
                        systemImage: "music.note.list",
                        description: Text("Try another mood or genre category.")
                    )
                } else {
                    ForEach(shelves) { shelf in
                        VStack(alignment: .leading, spacing: 10) {
                            Text(shelf.title)
                                .font(.system(size: 19, weight: .bold))
                                .foregroundStyle(colors.onBackground)
                                .padding(.horizontal, 16)

                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(spacing: 14) {
                                    ForEach(shelf.items) { item in
                                        Button {
                                            switch item {
                                            case .song(let song):
                                                let songs = shelf.items.compactMap { entry -> Song? in
                                                    if case .song(let s) = entry { return s }
                                                    return nil
                                                }
                                                let idx = songs.firstIndex(where: { $0.videoId == song.videoId }) ?? 0
                                                player.playCollection(songs.isEmpty ? [song] : songs, startIndex: idx)
                                            case .collection(let col):
                                                selectedCollection = col
                                            }
                                        } label: {
                                            VStack(alignment: .leading, spacing: 6) {
                                                switch item {
                                                case .song(let song):
                                                    SongArtworkView(song: song, size: 152, cornerRadius: 10)
                                                case .collection(let col):
                                                    SongArtworkView(
                                                        remoteURL: col.thumbnailURL,
                                                        size: 152,
                                                        cornerRadius: col.kind == .artist ? 76 : 10,
                                                        placeholderSymbol: col.kind == .artist ? "person.fill" : "music.note.list"
                                                    )
                                                }
                                                Text(item.title)
                                                    .font(.system(size: 14, weight: .semibold))
                                                    .foregroundStyle(colors.onBackground)
                                                    .lineLimit(1)
                                                Text(item.subtitle)
                                                    .font(.system(size: 12.5))
                                                    .foregroundStyle(colors.onSurfaceVariant)
                                                    .lineLimit(1)
                                            }
                                            .frame(width: 152, alignment: .leading)
                                        }
                                        .buttonStyle(.plain)
                                        .contextMenu {
                                            if case .song(let song) = item {
                                                SongActionsMenuItems(
                                                    song: song,
                                                    player: player,
                                                    online: online,
                                                    onOpenSongInfo: { infoSong = song }
                                                )
                                            }
                                        }
                                    }
                                }
                                .padding(.horizontal, 16)
                            }
                        }
                    }
                }
            }
            .padding(.vertical, 14)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle(destination.title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .navigationDestination(item: $selectedCollection) { col in
            BrowseCollectionDetailView(collection: col, player: player, online: online)
        }
        .sheet(item: $infoSong) { song in
            SongInfoSheet(song: song)
        }
        .task {
            isLoading = true
            defer { isLoading = false }
            do {
                shelves = try await online.browseMoodCategory(
                    browseId: destination.browseId,
                    params: destination.params
                )
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - Explore Destination Page (Android Explore Parity)

private struct HomeExploreDetailView: View {
    let player: ReChordPlayerEngine
    let online: OnlineMusicStore

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    @State private var selectedCollection: BrowseCollection?
    @State private var selectedMood: HomeMoodDestination?
    @State private var infoSong: Song?

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 26) {
                if online.isLoadingExplore && online.exploreShelves.isEmpty && online.moodGenreSections.isEmpty {
                    HStack {
                        Spacer()
                        ProgressView("Loading Explore…")
                            .tint(colors.primary)
                            .padding(.vertical, 48)
                        Spacer()
                    }
                } else {
                    ForEach(online.exploreShelves) { shelf in
                        VStack(alignment: .leading, spacing: 10) {
                            Text(shelf.title)
                                .font(.system(size: 20, weight: .bold))
                                .foregroundStyle(colors.onBackground)
                                .padding(.horizontal, 16)

                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(spacing: 14) {
                                    ForEach(shelf.items) { item in
                                        Button {
                                            switch item {
                                            case .song(let song):
                                                let songs = shelf.items.compactMap { entry -> Song? in
                                                    if case .song(let s) = entry { return s }
                                                    return nil
                                                }
                                                let idx = songs.firstIndex(where: { $0.videoId == song.videoId }) ?? 0
                                                player.playCollection(songs.isEmpty ? [song] : songs, startIndex: idx)
                                            case .collection(let col):
                                                selectedCollection = col
                                            }
                                        } label: {
                                            VStack(alignment: .leading, spacing: 6) {
                                                switch item {
                                                case .song(let song):
                                                    SongArtworkView(song: song, size: 152, cornerRadius: 10)
                                                case .collection(let col):
                                                    SongArtworkView(
                                                        remoteURL: col.thumbnailURL,
                                                        size: 152,
                                                        cornerRadius: col.kind == .artist ? 76 : 10,
                                                        placeholderSymbol: col.kind == .artist ? "person.fill" : "music.note.list"
                                                    )
                                                }
                                                Text(item.title)
                                                    .font(.system(size: 14, weight: .semibold))
                                                    .foregroundStyle(colors.onBackground)
                                                    .lineLimit(1)
                                                Text(item.subtitle)
                                                    .font(.system(size: 12.5))
                                                    .foregroundStyle(colors.onSurfaceVariant)
                                                    .lineLimit(1)
                                            }
                                            .frame(width: 152, alignment: .leading)
                                        }
                                        .buttonStyle(.plain)
                                        .contextMenu {
                                            if case .song(let song) = item {
                                                SongActionsMenuItems(
                                                    song: song,
                                                    player: player,
                                                    online: online,
                                                    onOpenSongInfo: { infoSong = song }
                                                )
                                            }
                                        }
                                    }
                                }
                                .padding(.horizontal, 16)
                            }
                        }
                    }

                    ForEach(online.moodGenreSections) { section in
                        VStack(alignment: .leading, spacing: 10) {
                            Text(section.title)
                                .font(.system(size: 20, weight: .bold))
                                .foregroundStyle(colors.onBackground)
                                .padding(.horizontal, 16)

                            LazyVGrid(
                                columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                                spacing: 10
                            ) {
                                ForEach(section.items) { item in
                                    Button {
                                        selectedMood = HomeMoodDestination(
                                            title: item.title,
                                            browseId: item.browseId,
                                            params: item.params
                                        )
                                    } label: {
                                        HStack(spacing: 10) {
                                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                                .fill(stripeColor(for: item.stripeColorARGB))
                                                .frame(width: 4, height: 24)
                                            Text(item.title)
                                                .font(.system(size: 14, weight: .semibold))
                                                .foregroundStyle(colors.onBackground)
                                                .lineLimit(1)
                                            Spacer()
                                        }
                                        .padding(.horizontal, 12)
                                        .frame(height: 46)
                                        .background(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .fill(colors.surfaceVariant)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .stroke(colors.outline, lineWidth: 0.5)
                                        )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                    }
                }
            }
            .padding(.vertical, 14)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle("Explore")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .refreshable {
            await online.refreshExplore(force: true)
        }
        .task {
            if online.exploreShelves.isEmpty || online.moodGenreSections.isEmpty {
                await online.refreshExplore()
            }
        }
        .navigationDestination(item: $selectedCollection) { col in
            BrowseCollectionDetailView(collection: col, player: player, online: online)
        }
        .navigationDestination(item: $selectedMood) { dest in
            MoodCategoryDetailView(destination: dest, player: player, online: online)
        }
        .sheet(item: $infoSong) { song in
            SongInfoSheet(song: song)
        }
    }

    private func stripeColor(for argb: UInt32?) -> Color {
        guard let argb else { return colors.primary }
        let r = Double((argb >> 16) & 0xFF) / 255.0
        let g = Double((argb >> 8) & 0xFF) / 255.0
        let b = Double(argb & 0xFF) / 255.0
        return Color(red: r, green: g, blue: b)
    }
}

// MARK: - Radio Destination Page

private struct HomeRadioDetailView: View {
    let player: ReChordPlayerEngine
    let library: LocalLibraryStore
    let online: OnlineMusicStore

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    @State private var loadingRadioId: String?

    private struct Station: Identifiable, Hashable {
        let id: String
        let title: String
        let subtitle: String
        let query: String
        let symbol: String
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private var stations: [Station] {
        var list: [Station] = []
        if let seed = player.currentSong ?? player.settings.likedSongs.first {
            list.append(Station(
                id: "personal-mix",
                title: "My Mix Radio",
                subtitle: "Inspired by \(seed.artist)",
                query: "\(seed.artist) \(seed.title)",
                symbol: "waveform"
            ))
        }
        list.append(contentsOf: [
            Station(
                id: "discover",
                title: "Discover Radio",
                subtitle: "Fresh picks & essentials",
                query: "indie electronic chill mix",
                symbol: "dot.radiowaves.left.and.right"
            ),
            Station(
                id: "chill",
                title: "Chill & Ambient",
                subtitle: "Relaxed late-night listening",
                query: "ambient chill instrumental",
                symbol: "moon.stars"
            ),
            Station(
                id: "acoustic",
                title: "Acoustic Sessions",
                subtitle: "Unplugged & live studio cuts",
                query: "acoustic sessions live",
                symbol: "guitars"
            ),
            Station(
                id: "focus",
                title: "Deep Focus",
                subtitle: "Lo-fi & steady instrumental flow",
                query: "lofi study beats instrumental",
                symbol: "headphones"
            ),
            Station(
                id: "energy",
                title: "High Energy",
                subtitle: "Upbeat tracks & driving tempo",
                query: "upbeat workout electronic hits",
                symbol: "bolt.fill"
            ),
        ])
        return list
    }

    var body: some View {
        ScrollView {
            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)],
                spacing: 12
            ) {
                ForEach(stations) { station in
                    Button {
                        startStation(station)
                    } label: {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                ZStack {
                                    Circle()
                                        .fill(colors.primary.opacity(0.12))
                                        .frame(width: 36, height: 36)
                                    if loadingRadioId == station.id {
                                        ProgressView()
                                            .controlSize(.small)
                                            .tint(colors.primary)
                                    } else {
                                        Image(systemName: station.symbol)
                                            .font(.system(size: 16, weight: .semibold))
                                            .foregroundStyle(colors.onBackground)
                                    }
                                }
                                Spacer()
                                Image(systemName: "play.fill")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(colors.onSurfaceVariant)
                            }

                            VStack(alignment: .leading, spacing: 2) {
                                Text(station.title)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(colors.onBackground)
                                    .lineLimit(1)
                                Text(station.subtitle)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(colors.onSurfaceVariant)
                                    .lineLimit(2)
                            }
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, minHeight: 118, alignment: .topLeading)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(colors.surfaceVariant)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(colors.outline, lineWidth: 0.75)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(loadingRadioId != nil)
                }
            }
            .padding(16)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle("Radio")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func startStation(_ station: Station) {
        loadingRadioId = station.id
        Task {
            defer { loadingRadioId = nil }
            let onlineSongs = await online.search(query: station.query, scope: .youtube)
            if !onlineSongs.isEmpty {
                player.playCollection(onlineSongs, startIndex: 0, shuffle: true)
            } else if !library.snapshot.songs.isEmpty {
                player.playCollection(library.snapshot.songs, startIndex: 0, shuffle: true)
            }
        }
    }
}

/// Detail screen for a YouTube Music Album, Playlist, or Artist collection (Apple Music / ReChord grammar).
struct BrowseCollectionDetailView: View {
    let collection: BrowseCollection
    let player: ReChordPlayerEngine
    let online: OnlineMusicStore

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    @State private var songs: [Song] = []
    @State private var sortedSongs: [Song] = []
    @State private var collectionShelves: [BrowseShelf] = []
    @State private var resolvedHeaderThumbnailURL: URL?
    @State private var showArtistAllSongs = false
    @State private var nestedCollection: BrowseCollection?
    @State private var sortOption = LibrarySortOption(field: .title, direction: .ascending)
    @State private var availableSortFields: [LibrarySortField] = [.title]
    @State private var userAppliedSort = false
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var infoSong: Song?
    @State private var playlistTitleOverride: String?
    @State private var showRenameAlert = false
    @State private var renameDraft = ""
    @State private var showDeleteConfirm = false
    @State private var showChangeCover = false
    @State private var statusBanner: String?
    @State private var isSelecting = false
    @State private var selectedSongKeys: Set<String> = []
    @State private var bulkPlaylistSongs: [Song]?
    @State private var showBulkRemoveConfirm = false
    @Environment(\.dismiss) private var dismiss

    private var effectiveTitle: String {
        playlistTitleOverride ?? collection.title
    }

    private var isEditableOnlinePlaylist: Bool {
        collection.kind == .playlist
            && online.isSignedInToYouTube
            && online.userEditablePlaylists.contains(where: {
                InnerTubeClient.canonicalPlaylistId($0.browseId)
                    == InnerTubeClient.canonicalPlaylistId(collection.browseId)
            })
    }

    private var displayedSongs: [Song] {
        userAppliedSort ? sortedSongs : songs
    }

    private var alphabetIndexModel: AlphabetIndexModel {
        guard userAppliedSort,
              AlphabetIndexModel.supportsQuickJump(for: sortOption.field) else {
            return AlphabetIndexModel(sections: [])
        }
        let labels = displayedSongs.map { AlphabetIndexModel.label(for: $0, field: sortOption.field) }
        return AlphabetIndexModel.build(
            from: labels,
            ignoreArticles: player.settings.localIgnoreArticles
        )
    }

    private func selectionKey(for song: Song) -> String {
        song.setVideoId ?? song.id
    }

    private var selectedSongs: [Song] {
        displayedSongs.filter { selectedSongKeys.contains(selectionKey(for: $0)) }
    }

    private func enterSelection(with song: Song) {
        isSelecting = true
        selectedSongKeys = [selectionKey(for: song)]
    }

    private func exitSelection() {
        isSelecting = false
        selectedSongKeys.removeAll()
    }

    private func toggleSelection(for song: Song) {
        let key = selectionKey(for: song)
        if selectedSongKeys.contains(key) {
            selectedSongKeys.remove(key)
        } else {
            selectedSongKeys.insert(key)
        }
    }

    private func removeSongFromPlaylist(_ song: Song) {
        guard isEditableOnlinePlaylist else { return }
        let targetKey = selectionKey(for: song)
        let previousSongs = songs
        songs.removeAll { selectionKey(for: $0) == targetKey }
        recomputeSort()
        Task { @MainActor in
            do {
                try await online.removeSongFromOnlinePlaylist(playlistId: collection.browseId, song: song)
                statusBanner = ReChordL10n.string("removed_from_playlist", fallback: "Removed from playlist")
            } catch {
                songs = previousSongs
                recomputeSort()
                statusBanner = error.localizedDescription
            }
        }
    }

    private func removeSelectedSongsFromPlaylist() {
        guard isEditableOnlinePlaylist else { return }
        let chosen = selectedSongs
        guard !chosen.isEmpty else { return }
        let keysToRemove = Set(chosen.map { selectionKey(for: $0) })
        let previousSongs = songs
        songs.removeAll { keysToRemove.contains(selectionKey(for: $0)) }
        recomputeSort()
        exitSelection()
        Task { @MainActor in
            var failedKeys: Set<String> = []
            var firstError: Error?
            for song in chosen {
                do {
                    try await online.removeSongFromOnlinePlaylist(playlistId: collection.browseId, song: song)
                } catch {
                    failedKeys.insert(selectionKey(for: song))
                    if firstError == nil { firstError = error }
                }
            }
            if !failedKeys.isEmpty {
                let restored = previousSongs.filter { failedKeys.contains(selectionKey(for: $0)) }
                songs.append(contentsOf: restored)
                recomputeSort()
                statusBanner = firstError?.localizedDescription
            } else {
                statusBanner = ReChordL10n.string("removed_from_playlist", fallback: "Removed from playlist")
            }
        }
    }

    private func recomputeSort() {
        availableSortFields = LibrarySortEngine.availableSongFields(for: songs, activeField: sortOption.field)
        sortedSongs = LibrarySortEngine.sortSongs(
            songs,
            by: sortOption,
            ignoreArticles: player.settings.localIgnoreArticles
        )
    }

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        let indexModel = alphabetIndexModel
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                List {
                    // Collection hero header (honors Full-screen detail cover & Artwork mesh background)
                    Section {
                        DetailHeroHeader(
                            song: nil,
                            remoteURL: resolvedHeaderThumbnailURL ?? collection.thumbnailURL,
                            title: effectiveTitle,
                            isCircular: collection.kind == .artist,
                            placeholderSymbol: collection.kind == .artist ? "person.fill" : "music.note.list",
                            framedSize: 210,
                            fullBleed: player.settings.fullBleedDetailArtwork,
                            meshBackground: player.settings.detailMeshBackground,
                            reduceDynamicBlur: player.settings.reduceDynamicBlur,
                            colors: colors
                        ) {
                            if !collection.subtitle.isEmpty {
                                Text(collection.subtitle)
                                    .font(.system(size: 15))
                                    .foregroundStyle(colors.onSurfaceVariant)
                                    .multilineTextAlignment(.center)
                            }
                            if let statusBanner {
                                Text(statusBanner)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(colors.onSurfaceVariant)
                                    .padding(.top, 2)
                            }
                        } actionsContent: {
                            // Equal-width monochrome Play / Shuffle buttons (ReChord Apple Music grammar)
                            HStack(spacing: 12) {
                                Button {
                                    player.playCollection(displayedSongs, startIndex: 0)
                                } label: {
                                    Label("Play", systemImage: "play.fill")
                                }
                                .buttonStyle(ReChordActionButtonStyle(prominent: true))
                                .disabled(displayedSongs.isEmpty)

                                Button {
                                    player.playCollection(displayedSongs, startIndex: 0, shuffle: true)
                                } label: {
                                    Label("Shuffle", systemImage: "shuffle")
                                }
                                .buttonStyle(ReChordActionButtonStyle(prominent: false))
                                .disabled(displayedSongs.isEmpty)
                            }
                        }
                        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 8, trailing: 0))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }

                    if isLoading {
                        HStack {
                            Spacer()
                            ProgressView()
                                .tint(colors.primary)
                            Spacer()
                        }
                        .listRowBackground(Color.clear)
                    } else if let errorMessage {
                        Text(errorMessage)
                            .foregroundStyle(colors.onSurfaceVariant)
                            .listRowBackground(Color.clear)
                    } else {
                        if !displayedSongs.isEmpty {
                            Section {
                                ForEach(Array(displayedSongs.enumerated()), id: \.offset) { index, song in
                                    let isRowSelected = selectedSongKeys.contains(selectionKey(for: song))
                                    HStack(spacing: 10) {
                                        Button {
                                            if isSelecting {
                                                toggleSelection(for: song)
                                            } else {
                                                player.playCollection(displayedSongs, startIndex: index)
                                            }
                                        } label: {
                                            HStack(spacing: 12) {
                                                if isSelecting {
                                                    Image(systemName: isRowSelected ? "checkmark.circle.fill" : "circle")
                                                        .font(.system(size: 20, weight: .medium))
                                                        .foregroundStyle(isRowSelected ? colors.primary : colors.onSurfaceVariant)
                                                }
                                                SongArtworkView(song: song, size: 46, cornerRadius: 8)
                                                VStack(alignment: .leading, spacing: 2) {
                                                    Text(song.title)
                                                        .font(.system(size: 15, weight: .medium))
                                                        .foregroundStyle(colors.onBackground)
                                                        .lineLimit(1)
                                                    Text(song.artist)
                                                        .font(.system(size: 13))
                                                        .foregroundStyle(colors.onSurfaceVariant)
                                                        .lineLimit(1)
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
                                                onSelectSongs: { enterSelection(with: song) },
                                                onRemoveFromPlaylist: isEditableOnlinePlaylist ? { removeSongFromPlaylist(song) } : nil,
                                                onOpenSongInfo: { infoSong = song }
                                            )
                                        }
                                    }
                                    .id(index)
                                    .padding(.trailing, indexModel.isEmpty ? 0 : 22)
                                    .listRowBackground(isSelecting && isRowSelected ? colors.surfaceContainerHigh : colors.background)
                                    .contextMenu {
                                        if !isSelecting {
                                            SongActionsMenuItems(
                                                song: song,
                                                player: player,
                                                online: online,
                                                onSelectSongs: { enterSelection(with: song) },
                                                onAddToPlaylist: song.sourceKind != .local ? { bulkPlaylistSongs = [song] } : nil,
                                                onRemoveFromPlaylist: isEditableOnlinePlaylist ? { removeSongFromPlaylist(song) } : nil,
                                                onOpenSongInfo: { infoSong = song }
                                            )
                                        }
                                    }
                                    .swipeActions(edge: .trailing) {
                                        if !isSelecting && player.settings.appMode != .localOnly {
                                            Button {
                                                Task {
                                                    try? await online.downloadTrack(
                                                        song,
                                                        settings: player.settings,
                                                        playlistId: collection.kind == .playlist ? collection.browseId : nil,
                                                        playlistTitle: collection.kind == .playlist ? effectiveTitle : nil,
                                                        trackNumber: index + 1
                                                    )
                                                }
                                            } label: {
                                                Label("Download", systemImage: "arrow.down.circle")
                                            }
                                            .tint(Color(white: 0.32))
                                        }
                                    }
                                }
                            } header: {
                                if !collectionShelves.isEmpty || collection.kind == .artist {
                                    HStack(spacing: 8) {
                                        Text(ReChordL10n.string("songs", fallback: "Songs"))
                                            .font(.system(size: 18, weight: .bold))
                                            .foregroundStyle(colors.onBackground)
                                        Spacer()
                                        if collection.kind == .artist {
                                            Button {
                                                showArtistAllSongs = true
                                            } label: {
                                                HStack(spacing: 4) {
                                                    Text(ReChordL10n.string("all_songs", fallback: "All songs"))
                                                        .font(.system(size: 13, weight: .semibold))
                                                    Image(systemName: "chevron.right")
                                                        .font(.system(size: 11, weight: .semibold))
                                                }
                                                .foregroundStyle(colors.onBackground)
                                                .padding(.horizontal, 12)
                                                .padding(.vertical, 6)
                                                .background(colors.surfaceVariant, in: Capsule())
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                    .textCase(nil)
                                    .padding(.vertical, 4)
                                }
                            }
                        }

                        ForEach(collectionShelves) { shelf in
                            let cols: [BrowseCollection] = shelf.items.compactMap { item in
                                if case .collection(let c) = item { return c }
                                return nil
                            }
                            if !cols.isEmpty {
                                Section {
                                    ScrollView(.horizontal, showsIndicators: false) {
                                        LazyHStack(alignment: .top, spacing: 14) {
                                            ForEach(cols) { nested in
                                                let isArtist = nested.kind == .artist
                                                Button {
                                                    nestedCollection = nested
                                                } label: {
                                                    VStack(alignment: isArtist ? .center : .leading, spacing: 6) {
                                                        SongArtworkView(
                                                            remoteURL: nested.thumbnailURL,
                                                            size: 140,
                                                            cornerRadius: isArtist ? 70 : 10,
                                                            placeholderSymbol: isArtist ? "person.fill" : "square.stack.fill",
                                                            showBorder: true
                                                        )
                                                        Text(nested.title)
                                                            .font(.system(size: 14, weight: .medium))
                                                            .foregroundStyle(colors.onBackground)
                                                            .lineLimit(1)
                                                            .multilineTextAlignment(isArtist ? .center : .leading)
                                                        if !nested.subtitle.isEmpty {
                                                            Text(nested.subtitle)
                                                                .font(.system(size: 12.5))
                                                                .foregroundStyle(colors.onSurfaceVariant)
                                                                .lineLimit(1)
                                                                .multilineTextAlignment(isArtist ? .center : .leading)
                                                        }
                                                    }
                                                    .frame(width: 140, alignment: isArtist ? .center : .leading)
                                                }
                                                .buttonStyle(.plain)
                                            }
                                        }
                                        .padding(.horizontal, 16)
                                        .padding(.vertical, 4)
                                    }
                                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 12, trailing: 0))
                                    .listRowBackground(colors.background)
                                    .listRowSeparator(.hidden)
                                } header: {
                                    if !shelf.title.isEmpty {
                                        Text(shelf.title)
                                            .font(.system(size: 18, weight: .bold))
                                            .foregroundStyle(colors.onBackground)
                                            .textCase(nil)
                                            .padding(.vertical, 4)
                                    }
                                }
                            }
                        }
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

            if isSelecting && !displayedSongs.isEmpty {
                collectionSelectionBar(colors: colors)
            }
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle(isSelecting ? "\(selectedSongs.count) selected" : effectiveTitle)
        .onChange(of: songs) { _, updatedSongs in
            let validKeys = Set(updatedSongs.map { selectionKey(for: $0) })
            selectedSongKeys.formIntersection(validKeys)
            if updatedSongs.isEmpty {
                exitSelection()
            }
        }
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            if isSelecting {
                ToolbarItem(placement: .primaryAction) {
                    let allSelected = !displayedSongs.isEmpty && displayedSongs.allSatisfy {
                        selectedSongKeys.contains(selectionKey(for: $0))
                    }
                    Button(
                        allSelected
                            ? ReChordL10n.string("deselect_all", fallback: "Deselect All")
                            : ReChordL10n.string("select_all", fallback: "Select All")
                    ) {
                        if allSelected {
                            selectedSongKeys.removeAll()
                        } else {
                            selectedSongKeys = Set(displayedSongs.map { selectionKey(for: $0) })
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(ReChordL10n.string("done", fallback: "Done")) {
                        exitSelection()
                    }
                }
            } else {
                if songs.count > 1 {
                    ToolbarItem(placement: .primaryAction) {
                        LibrarySortMenuButton(
                            scope: .collection,
                            availableFields: availableSortFields,
                            selection: Binding(
                                get: { sortOption },
                                set: { newValue in
                                    sortOption = newValue
                                    userAppliedSort = true
                                    recomputeSort()
                                }
                            ),
                            colors: colors
                        )
                    }
                }
                if isEditableOnlinePlaylist {
                    ToolbarItem(placement: .primaryAction) {
                        Menu {
                            Button {
                                showChangeCover = true
                            } label: {
                                Label(
                                    ReChordL10n.string("change_cover", fallback: "Change cover"),
                                    systemImage: "photo.badge.plus"
                                )
                            }
                            Button {
                                renameDraft = effectiveTitle
                                showRenameAlert = true
                            } label: {
                                Label(
                                    ReChordL10n.string("rename_playlist", fallback: "Rename playlist"),
                                    systemImage: "pencil"
                                )
                            }
                            Divider()
                            Button(role: .destructive) {
                                showDeleteConfirm = true
                            } label: {
                                Label(
                                    ReChordL10n.string("delete_playlist", fallback: "Delete playlist"),
                                    systemImage: "trash"
                                )
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(colors.onBackground)
                        }
                        .accessibilityLabel("Playlist options")
                    }
                }
            }
        }
        .sheet(item: $infoSong) { song in
            SongInfoSheet(song: song)
        }
        .sheet(isPresented: Binding(
            get: { bulkPlaylistSongs != nil },
            set: { if !$0 { bulkPlaylistSongs = nil } }
        )) {
            if let songsToAdd = bulkPlaylistSongs {
                PlaylistPickerSheet(songs: songsToAdd, online: online) { message in
                    bulkPlaylistSongs = nil
                    statusBanner = message
                    exitSelection()
                }
            }
        }
        .navigationDestination(item: $nestedCollection) { nested in
            BrowseCollectionDetailView(collection: nested, player: player, online: online)
        }
        .navigationDestination(isPresented: $showArtistAllSongs) {
            ArtistAllSongsView(
                artistBrowseId: collection.browseId,
                artistTitle: effectiveTitle,
                initialSongs: songs,
                shelves: collectionShelves,
                player: player,
                online: online
            )
        }
        .sheet(isPresented: $showChangeCover) {
            SquareCropSheet(playlistTitle: effectiveTitle) { jpegData in
                try await online.uploadOnlinePlaylistCover(
                    playlistId: collection.browseId,
                    jpegData: jpegData
                )
                statusBanner = ReChordL10n.string("cover_updated", fallback: "Cover updated")
            }
        }
        .alert(ReChordL10n.string("rename_playlist", fallback: "Rename playlist"), isPresented: $showRenameAlert) {
            TextField("Playlist title", text: $renameDraft)
            Button(ReChordL10n.string("save", fallback: "Save")) {
                let nextTitle = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !nextTitle.isEmpty else { return }
                Task {
                    do {
                        try await online.renameOnlinePlaylist(
                            playlistId: collection.browseId,
                            title: nextTitle
                        )
                        playlistTitleOverride = nextTitle
                        statusBanner = "Renamed playlist"
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
            }
            Button(ReChordL10n.string("cancel", fallback: "Cancel"), role: .cancel) {}
        }
        .alert(ReChordL10n.string("delete_playlist", fallback: "Delete playlist"), isPresented: $showDeleteConfirm) {
            Button(ReChordL10n.string("delete", fallback: "Delete"), role: .destructive) {
                Task {
                    do {
                        try await online.deleteOnlinePlaylist(playlistId: collection.browseId)
                        dismiss()
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
            }
            Button(ReChordL10n.string("cancel", fallback: "Cancel"), role: .cancel) {}
        } message: {
            Text("Delete \"\(effectiveTitle)\" from YouTube Music? This cannot be undone.")
        }
        .confirmationDialog(
            ReChordL10n.string("remove_from_playlist", fallback: "Remove from playlist"),
            isPresented: $showBulkRemoveConfirm,
            titleVisibility: .visible
        ) {
            Button(
                ReChordL10n.string("remove_from_playlist", fallback: "Remove from playlist"),
                role: .destructive
            ) {
                removeSelectedSongsFromPlaylist()
            }
            Button(ReChordL10n.string("cancel", fallback: "Cancel"), role: .cancel) {}
        } message: {
            let count = selectedSongs.count
            Text("Remove \(count) \(count == 1 ? "song" : "songs") from \"\(effectiveTitle)\"?")
        }
        .task {
            isLoading = true
            defer { isLoading = false }
            do {
                let page = try await online.browseCollection(browseId: collection.browseId)
                if collection.thumbnailURL == nil, let headerThumb = page.headerThumbnailURL {
                    resolvedHeaderThumbnailURL = headerThumb
                }
                if playlistTitleOverride == nil,
                   let loadedTitle = page.title?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !loadedTitle.isEmpty {
                    let currentTitle = collection.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    if currentTitle.isEmpty || currentTitle == "Album" || currentTitle == "Playlist" || currentTitle == "Artist" {
                        playlistTitleOverride = loadedTitle
                    }
                }
                songs = page.shelves.flatMap { shelf in
                    shelf.items.compactMap { item -> Song? in
                        if case .song(let s) = item { return s }
                        return nil
                    }
                }
                collectionShelves = page.shelves.compactMap { shelf -> BrowseShelf? in
                    let cols = shelf.items.filter {
                        if case .collection = $0 { return true }
                        return false
                    }
                    guard !cols.isEmpty else { return nil }
                    return BrowseShelf(
                        id: shelf.id,
                        title: shelf.title,
                        items: cols,
                        layout: shelf.layout,
                        moreBrowseId: shelf.moreBrowseId,
                        moreParams: shelf.moreParams
                    )
                }
                if collection.kind == .playlist {
                    online.recordPlaylistMembership(playlistId: collection.browseId, songs: songs)
                }
                recomputeSort()
                if collection.kind == .playlist {
                    let playlistId = collection.browseId
                    let playlistTitle = effectiveTitle
                    let loadedSongs = songs
                    let store = online
                    let settings = player.settings
                    Task {
                        await store.syncDownloadedPlaylistIfEnabled(
                            playlistId: playlistId,
                            playlistTitle: playlistTitle,
                            songs: loadedSongs,
                            settings: settings
                        )
                    }
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    @ViewBuilder
    private func collectionSelectionBar(colors: ReChordColors) -> some View {
        let chosen = selectedSongs
        let disabled = chosen.isEmpty
        HStack(spacing: 10) {
            selectionBarPill(
                title: ReChordL10n.string("play_next", fallback: "Play next"),
                systemImage: "text.insert",
                colors: colors,
                isDestructive: false
            ) {
                for song in chosen.reversed() {
                    player.playNext(song)
                }
                exitSelection()
            }
            .disabled(disabled)
            .opacity(disabled ? 0.45 : 1.0)

            selectionBarPill(
                title: ReChordL10n.string("add_to_playlist", fallback: "Add to playlist"),
                systemImage: "text.badge.plus",
                colors: colors,
                isDestructive: false
            ) {
                bulkPlaylistSongs = chosen
            }
            .disabled(disabled)
            .opacity(disabled ? 0.45 : 1.0)

            if isEditableOnlinePlaylist {
                selectionBarPill(
                    title: ReChordL10n.string("remove", fallback: "Remove"),
                    systemImage: "trash",
                    colors: colors,
                    isDestructive: true
                ) {
                    showBulkRemoveConfirm = true
                }
                .disabled(disabled)
                .opacity(disabled ? 0.45 : 1.0)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(colors.background.overlay(alignment: .top) {
            Rectangle().fill(colors.outline.opacity(0.45)).frame(height: 0.5)
        })
    }

    private func selectionBarPill(
        title: String,
        systemImage: String,
        colors: ReChordColors,
        isDestructive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(isDestructive ? colors.onPrimary : colors.onBackground)
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 40)
                .padding(.horizontal, 8)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(isDestructive ? colors.primary : colors.surfaceVariant)
                )
        }
        .buttonStyle(.plain)
    }
}
