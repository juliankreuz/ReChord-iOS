// ReChordUI — Root Universal iPhone & iPad TabView Shell (Android AppChromeBars.kt parity).
// Exact Android tab order: Home · Library · Local · Search (or Local · Library · Search in Local Only mode).
// Settings is NEVER a bottom tab — opened from the top-right Account/Settings button across tabs.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordNetwork
import SwiftUI
#if os(iOS)
import UIKit
#endif

public enum ReChordTab: Hashable, Sendable {
    case home
    case library
    case local
    case search
}

public struct ReChordRootView: View {
    public let player: ReChordPlayerEngine
    public let library: LocalLibraryStore
    public let online: OnlineMusicStore
    public let statsStore: ListeningStatsStore
    public let remoteLibraries: RemoteLibraryStore
    public let jellyfin: JellyfinStore
    public let listenTogether: ListenTogetherStore

    @Environment(\.colorScheme) private var systemColorScheme
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    #endif
    @State private var selectedTab: ReChordTab = .home
    @State private var showNowPlaying = false
    @State private var showSettings = false
    @State private var showAccountSelector = false
    @State private var showAddAccountSheet = false
    @State private var viewportFullSize: CGSize = .zero
    @State private var viewportSafeArea: EdgeInsets = EdgeInsets()

    public init(
        player: ReChordPlayerEngine,
        library: LocalLibraryStore,
        online: OnlineMusicStore,
        statsStore: ListeningStatsStore,
        remoteLibraries: RemoteLibraryStore,
        jellyfin: JellyfinStore,
        listenTogether: ListenTogetherStore
    ) {
        self.player = player
        self.library = library
        self.online = online
        self.statsStore = statsStore
        self.remoteLibraries = remoteLibraries
        self.jellyfin = jellyfin
        self.listenTogether = listenTogether
    }

    private func handleTopBarAccountTap() {
        if online.isSignedInToYouTube {
            withAnimation(.snappy(duration: 0.22)) {
                showAccountSelector = true
            }
        } else {
            showSettings = true
        }
    }

    private func handleTopBarProfileSwipe(_ forward: Bool) -> Bool {
        online.stepProfile(forward: forward)
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: systemColorScheme, preference: player.settings.preferredTheme)
    }

    private var isLocalOnly: Bool {
        player.settings.appMode == .localOnly
    }

    private var reduceDynamicBlur: Bool {
        player.settings.reduceDynamicBlur || player.settings.highPerformanceMode
    }

    public var body: some View {
        ZStack {
            rootTabShell

            if showAccountSelector {
                AccountProfileSelectorView(
                    online: online,
                    onDismiss: {
                        withAnimation(.snappy(duration: 0.18)) {
                            showAccountSelector = false
                        }
                    },
                    onAddAccount: {
                        showAddAccountSheet = true
                    },
                    onOpenSettings: {
                        showSettings = true
                    }
                )
                .zIndex(50)
            }
        }
            .tint(colors.primary)
            .environment(\.rechordThemePreference, player.settings.preferredTheme)
            .environment(\.rechordReduceDynamicBlur, reduceDynamicBlur)
            .environment(\.rechordSquareVideoThumbnails, player.settings.squareVideoThumbnails)
            .preferredColorScheme(player.settings.preferredTheme.preferredColorScheme)
            .onAppear {
                let localOnly = player.settings.appMode == .localOnly
                online.isLocalOnlyMode = localOnly
                online.hideExplicitContent = player.settings.hideExplicitContent
                if localOnly && selectedTab == .home {
                    selectedTab = .local
                }
                player.isInListenTogetherParty = listenTogether.isConnected
                player.onTrackStarted = { [statsStore] song in
                    statsStore.recordPlay(song: song, listenedSeconds: song.durationSeconds ?? 0)
                }
                updateIdleTimerPolicy()
            }
            .onChange(of: player.settings.hideExplicitContent) { _, hide in
                online.hideExplicitContent = hide
            }
            .onChange(of: listenTogether.isConnected) { _, inParty in
                player.isInListenTogetherParty = inParty
            }
            .onChange(of: player.settings.appMode) { _, mode in
                let localOnly = (mode == .localOnly)
                online.isLocalOnlyMode = localOnly
                if localOnly {
                    if selectedTab == .home {
                        selectedTab = .local
                    }
                    player.purgeOnlineTracksForLocalOnlyMode()
                    if listenTogether.isConnected {
                        listenTogether.leaveParty()
                    }
                }
            }
            .onChange(of: player.settings.keepScreenOnMode) { _, _ in
                updateIdleTimerPolicy()
            }
            .onChange(of: showNowPlaying) { _, _ in
                updateIdleTimerPolicy()
            }
            .sheet(isPresented: $showSettings) {
                SettingsView(
                    player: player,
                    online: online,
                    library: library,
                    stats: statsStore,
                    remoteLibraries: remoteLibraries,
                    jellyfin: jellyfin,
                    listenTogether: listenTogether,
                    showDoneButton: true
                )
                .environment(\.rechordThemePreference, player.settings.preferredTheme)
                .environment(\.rechordReduceDynamicBlur, reduceDynamicBlur)
                .environment(\.rechordSquareVideoThumbnails, player.settings.squareVideoThumbnails)
                .preferredColorScheme(player.settings.preferredTheme.preferredColorScheme)
            }
            .sheet(isPresented: $showAddAccountSheet) {
                YouTubeSignInSheet(online: online, mode: .addAccount)
                    .environment(\.rechordThemePreference, player.settings.preferredTheme)
                    .environment(\.rechordReduceDynamicBlur, reduceDynamicBlur)
                    .preferredColorScheme(player.settings.preferredTheme.preferredColorScheme)
            }
            #if os(iOS)
            .fullScreenCover(isPresented: $showNowPlaying) {
                NowPlayingView(
                    player: player,
                    online: online,
                    listenTogether: listenTogether,
                    library: library,
                    remoteLibraries: remoteLibraries
                )
                    .environment(\.rechordThemePreference, player.settings.preferredTheme)
                    .environment(\.rechordReduceDynamicBlur, reduceDynamicBlur)
                    .environment(\.rechordSquareVideoThumbnails, player.settings.squareVideoThumbnails)
            }
            #else
            .sheet(isPresented: $showNowPlaying) {
                NowPlayingView(
                    player: player,
                    online: online,
                    listenTogether: listenTogether,
                    library: library,
                    remoteLibraries: remoteLibraries
                )
                    .environment(\.rechordThemePreference, player.settings.preferredTheme)
                    .environment(\.rechordReduceDynamicBlur, reduceDynamicBlur)
                    .environment(\.rechordSquareVideoThumbnails, player.settings.squareVideoThumbnails)
            }
            #endif
    }

    private func updateIdleTimerPolicy() {
        #if os(iOS)
        let shouldKeepAwake: Bool
        switch player.settings.keepScreenOnMode {
        case .off: shouldKeepAwake = false
        case .nowPlaying: shouldKeepAwake = showNowPlaying
        case .always: shouldKeepAwake = true
        }
        UIApplication.shared.isIdleTimerDisabled = shouldKeepAwake
        #endif
    }

    @ViewBuilder
    private var rootTabShell: some View {
        #if os(iOS)
        let useLandscapeBar = LandscapeChromeLayoutMath.shouldUseSideBySideBar(
            viewportWidth: Double(viewportFullSize.width),
            viewportHeight: Double(viewportFullSize.height),
            isCompactVertical: verticalSizeClass == .compact
        )
        let combinedWidth = CGFloat(LandscapeChromeLayoutMath.combinedContainerWidth(
            viewportWidth: Double(viewportFullSize.width),
            leadingSafeArea: Double(viewportSafeArea.leading),
            trailingSafeArea: Double(viewportSafeArea.trailing)
        ))
        iosTabShell(useLandscapeBar: useLandscapeBar, combinedWidth: combinedWidth)
            .environment(\.rechordHideSystemTabBar, useLandscapeBar)
            .background {
                GeometryReader { geo in
                    let fullSize = CGSize(
                        width: geo.size.width + geo.safeAreaInsets.leading + geo.safeAreaInsets.trailing,
                        height: geo.size.height + geo.safeAreaInsets.top + geo.safeAreaInsets.bottom
                    )
                    Color.clear
                        .onAppear {
                            viewportFullSize = fullSize
                            viewportSafeArea = geo.safeAreaInsets
                        }
                        .onChange(of: fullSize) { _, newSize in
                            viewportFullSize = newSize
                            viewportSafeArea = geo.safeAreaInsets
                        }
                        .onChange(of: geo.safeAreaInsets) { _, newInsets in
                            viewportSafeArea = newInsets
                            viewportFullSize = CGSize(
                                width: geo.size.width + newInsets.leading + newInsets.trailing,
                                height: geo.size.height + newInsets.top + newInsets.bottom
                            )
                        }
                }
            }
        #else
        macTabShell
        #endif
    }

    #if os(iOS)
    @ViewBuilder
    private func iosTabShell(useLandscapeBar: Bool, combinedWidth: CGFloat) -> some View {
        if #available(iOS 26.1, *) {
            TabView(selection: $selectedTab) {
                tabItems(includeLegacyMiniPlayer: false)
            }
            .tabViewStyle(.sidebarAdaptable)
            .tabBarMinimizeBehavior(.onScrollDown)
            .tabViewBottomAccessory(isEnabled: !useLandscapeBar) {
                MiniPlayerAccessory(player: player) {
                    showNowPlaying = true
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if useLandscapeBar {
                    landscapeSideBySideBottomChrome(combinedWidth: combinedWidth)
                }
            }
        } else if #available(iOS 26.0, *) {
            TabView(selection: $selectedTab) {
                tabItems(includeLegacyMiniPlayer: !useLandscapeBar)
            }
            .tabViewStyle(.sidebarAdaptable)
            .tabBarMinimizeBehavior(.onScrollDown)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if useLandscapeBar {
                    landscapeSideBySideBottomChrome(combinedWidth: combinedWidth)
                }
            }
        } else {
            TabView(selection: $selectedTab) {
                tabItems(includeLegacyMiniPlayer: !useLandscapeBar)
            }
            .tabViewStyle(.sidebarAdaptable)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if useLandscapeBar {
                    landscapeSideBySideBottomChrome(combinedWidth: combinedWidth)
                }
            }
        }
    }

    @TabContentBuilder<ReChordTab>
    private func tabItems(includeLegacyMiniPlayer: Bool) -> some TabContent<ReChordTab> {
        if !isLocalOnly {
            Tab("Home", systemImage: "house", value: .home) {
                tabContentWrapper(
                    HomeView(
                        player: player,
                        library: library,
                        online: online,
                        stats: statsStore,
                        onOpenSettings: { showSettings = true },
                        onOpenAccountMenu: handleTopBarAccountTap,
                        onSwipeProfile: handleTopBarProfileSwipe
                    ),
                    includeLegacyMiniPlayer: includeLegacyMiniPlayer
                )
            }

            Tab("Library", systemImage: "music.note.list", value: .library) {
                tabContentWrapper(
                    LibraryView(
                        player: player,
                        library: library,
                        online: online,
                        stats: statsStore,
                        remoteLibraries: remoteLibraries,
                        jellyfin: jellyfin,
                        onOpenSettings: { showSettings = true },
                        onOpenAccountMenu: handleTopBarAccountTap,
                        onSwipeProfile: handleTopBarProfileSwipe,
                        onSwitchToLocalTab: { selectedTab = .local }
                    ),
                    includeLegacyMiniPlayer: includeLegacyMiniPlayer
                )
            }

            Tab("Local", systemImage: "hifispeaker.2", value: .local) {
                tabContentWrapper(
                    LocalMusicView(
                        library: library,
                        player: player,
                        online: online,
                        stats: statsStore,
                        remoteLibraries: remoteLibraries,
                        onOpenSettings: { showSettings = true },
                        onOpenAccountMenu: handleTopBarAccountTap,
                        onSwipeProfile: handleTopBarProfileSwipe
                    ),
                    includeLegacyMiniPlayer: includeLegacyMiniPlayer
                )
            }
        } else {
            // Exact Android Local Only order: Local · Library · Search
            Tab("Local", systemImage: "hifispeaker.2", value: .local) {
                tabContentWrapper(
                    LocalMusicView(
                        library: library,
                        player: player,
                        online: online,
                        stats: statsStore,
                        remoteLibraries: remoteLibraries,
                        onOpenSettings: { showSettings = true },
                        onOpenAccountMenu: handleTopBarAccountTap,
                        onSwipeProfile: handleTopBarProfileSwipe
                    ),
                    includeLegacyMiniPlayer: includeLegacyMiniPlayer
                )
            }

            Tab("Library", systemImage: "music.note.list", value: .library) {
                tabContentWrapper(
                    LibraryView(
                        player: player,
                        library: library,
                        online: online,
                        stats: statsStore,
                        remoteLibraries: remoteLibraries,
                        jellyfin: jellyfin,
                        onOpenSettings: { showSettings = true },
                        onOpenAccountMenu: handleTopBarAccountTap,
                        onSwipeProfile: handleTopBarProfileSwipe,
                        onSwitchToLocalTab: { selectedTab = .local }
                    ),
                    includeLegacyMiniPlayer: includeLegacyMiniPlayer
                )
            }
        }

        Tab("Search", systemImage: "magnifyingglass", value: .search) {
            tabContentWrapper(
                SearchView(
                    player: player,
                    library: library,
                    online: online,
                    onOpenSettings: { showSettings = true },
                    onOpenAccountMenu: handleTopBarAccountTap,
                    onSwipeProfile: handleTopBarProfileSwipe
                ),
                includeLegacyMiniPlayer: includeLegacyMiniPlayer
            )
        }
    }

    @ViewBuilder
    private func tabContentWrapper<Content: View>(
        _ content: Content,
        includeLegacyMiniPlayer: Bool
    ) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            if includeLegacyMiniPlayer {
                MiniPlayerAccessory(player: player) {
                    showNowPlaying = true
                }
                .rechordGlassSurface(in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
                .padding(.horizontal, 12)
                .padding(.bottom, 6)
            }
        }
    }

    private var orderedLandscapeTabs: [(tab: ReChordTab, title: String, icon: String)] {
        if isLocalOnly {
            return [
                (.local, "Local", "hifispeaker.2"),
                (.library, "Library", "music.note.list"),
                (.search, "Search", "magnifyingglass"),
            ]
        }
        return [
            (.home, "Home", "house"),
            (.library, "Library", "music.note.list"),
            (.local, "Local", "hifispeaker.2"),
            (.search, "Search", "magnifyingglass"),
        ]
    }

    /// Side-by-side landscape FloatingBottomBar + MiniPlayer capped at `<= 880 pt` (Android `AppChromeBars.kt` parity).
    private func landscapeSideBySideBottomChrome(combinedWidth: CGFloat) -> some View {
        let tabs = orderedLandscapeTabs
        let widths = LandscapeChromeLayoutMath.pillWidths(
            containerWidth: Double(combinedWidth),
            tabCount: tabs.count,
            hasMiniPlayer: true
        )
        return HStack(spacing: CGFloat(LandscapeChromeLayoutMath.interPillSpacing)) {
            // Left pill: Floating monochrome tab bar
            HStack(spacing: 2) {
                ForEach(tabs, id: \.tab) { item in
                    let isSelected = selectedTab == item.tab
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            selectedTab = item.tab
                        }
                    } label: {
                        VStack(spacing: 2) {
                            Image(systemName: item.icon)
                                .font(.system(size: 15, weight: isSelected ? .semibold : .regular))
                            Text(item.title)
                                .font(.system(size: 10, weight: isSelected ? .semibold : .medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(isSelected ? colors.onBackground : colors.onBackground.opacity(0.78))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(colors.onBackground.opacity(0.14))
                                    .padding(4)
                            }
                        }
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .frame(width: CGFloat(widths.tabBarWidth), height: 52)
            .rechordGlassSurface(in: Capsule())
            .overlay(
                Capsule()
                    .stroke(colors.outline.opacity(colors.isAmoled ? 0.65 : 0.3), lineWidth: 0.75)
            )
            .shadow(color: .black.opacity(0.18), radius: 10, y: 4)

            // Right pill: Compact side-by-side MiniPlayer
            MiniPlayerAccessory(player: player, compactSideBySide: true) {
                showNowPlaying = true
            }
            .frame(width: CGFloat(widths.miniPlayerWidth), height: 52)
            .rechordGlassSurface(in: Capsule())
            .overlay(
                Capsule()
                    .stroke(colors.outline.opacity(colors.isAmoled ? 0.65 : 0.3), lineWidth: 0.75)
            )
            .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 6)
        .padding(.top, 4)
    }
    #else
    private var macTabShell: some View {
        TabView(selection: $selectedTab) {
            if !isLocalOnly {
                Tab("Home", systemImage: "house", value: .home) {
                    HomeView(
                        player: player,
                        library: library,
                        online: online,
                        stats: statsStore,
                        onOpenSettings: { showSettings = true },
                        onOpenAccountMenu: handleTopBarAccountTap,
                        onSwipeProfile: handleTopBarProfileSwipe
                    )
                }

                Tab("Library", systemImage: "music.note.list", value: .library) {
                    LibraryView(
                        player: player,
                        library: library,
                        online: online,
                        stats: statsStore,
                        remoteLibraries: remoteLibraries,
                        jellyfin: jellyfin,
                        onOpenSettings: { showSettings = true },
                        onOpenAccountMenu: handleTopBarAccountTap,
                        onSwipeProfile: handleTopBarProfileSwipe,
                        onSwitchToLocalTab: { selectedTab = .local }
                    )
                }

                Tab("Local", systemImage: "hifispeaker.2", value: .local) {
                    LocalMusicView(
                        library: library,
                        player: player,
                        online: online,
                        stats: statsStore,
                        remoteLibraries: remoteLibraries,
                        onOpenSettings: { showSettings = true },
                        onOpenAccountMenu: handleTopBarAccountTap,
                        onSwipeProfile: handleTopBarProfileSwipe
                    )
                }
            } else {
                Tab("Local", systemImage: "hifispeaker.2", value: .local) {
                    LocalMusicView(
                        library: library,
                        player: player,
                        online: online,
                        stats: statsStore,
                        remoteLibraries: remoteLibraries,
                        onOpenSettings: { showSettings = true },
                        onOpenAccountMenu: handleTopBarAccountTap,
                        onSwipeProfile: handleTopBarProfileSwipe
                    )
                }

                Tab("Library", systemImage: "music.note.list", value: .library) {
                    LibraryView(
                        player: player,
                        library: library,
                        online: online,
                        stats: statsStore,
                        remoteLibraries: remoteLibraries,
                        jellyfin: jellyfin,
                        onOpenSettings: { showSettings = true },
                        onOpenAccountMenu: handleTopBarAccountTap,
                        onSwipeProfile: handleTopBarProfileSwipe,
                        onSwitchToLocalTab: { selectedTab = .local }
                    )
                }
            }

            Tab("Search", systemImage: "magnifyingglass", value: .search) {
                SearchView(
                    player: player,
                    library: library,
                    online: online,
                    onOpenSettings: { showSettings = true },
                    onOpenAccountMenu: handleTopBarAccountTap,
                    onSwipeProfile: handleTopBarProfileSwipe
                )
            }
        }
        .tabViewStyle(.sidebarAdaptable)
    }
    #endif
}
