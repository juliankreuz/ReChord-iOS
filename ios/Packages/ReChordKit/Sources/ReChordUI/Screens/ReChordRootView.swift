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
    @State private var selectedTab: ReChordTab = .home
    @State private var showNowPlaying = false
    @State private var showSettings = false
    @State private var showAccountSelector = false
    @State private var showAddAccountSheet = false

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
                NowPlayingView(player: player, online: online, listenTogether: listenTogether, library: library)
                    .environment(\.rechordThemePreference, player.settings.preferredTheme)
                    .environment(\.rechordReduceDynamicBlur, reduceDynamicBlur)
                    .environment(\.rechordSquareVideoThumbnails, player.settings.squareVideoThumbnails)
            }
            #else
            .sheet(isPresented: $showNowPlaying) {
                NowPlayingView(player: player, online: online, listenTogether: listenTogether, library: library)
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
        if #available(iOS 26.0, macOS 26.0, *) {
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
                            onOpenSettings: { showSettings = true },
                            onOpenAccountMenu: handleTopBarAccountTap,
                            onSwipeProfile: handleTopBarProfileSwipe
                        )
                    }
                } else {
                    // Exact Android Local Only order: Local · Library · Search
                    Tab("Local", systemImage: "hifispeaker.2", value: .local) {
                        LocalMusicView(
                            library: library,
                            player: player,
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
            #if os(iOS)
            .tabBarMinimizeBehavior(.onScrollDown)
            .tabViewBottomAccessory {
                MiniPlayerAccessory(player: player) {
                    showNowPlaying = true
                }
            }
            #endif
        } else {
            TabView(selection: $selectedTab) {
                if !isLocalOnly {
                    Tab("Home", systemImage: "house", value: .home) {
                        withFloatingMiniPlayer(
                            HomeView(
                                player: player,
                                library: library,
                                online: online,
                                stats: statsStore,
                                onOpenSettings: { showSettings = true },
                                onOpenAccountMenu: handleTopBarAccountTap,
                                onSwipeProfile: handleTopBarProfileSwipe
                            )
                        )
                    }

                    Tab("Library", systemImage: "music.note.list", value: .library) {
                        withFloatingMiniPlayer(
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
                        )
                    }

                    Tab("Local", systemImage: "hifispeaker.2", value: .local) {
                        withFloatingMiniPlayer(
                            LocalMusicView(
                                library: library,
                                player: player,
                                online: online,
                                stats: statsStore,
                                onOpenSettings: { showSettings = true },
                                onOpenAccountMenu: handleTopBarAccountTap,
                                onSwipeProfile: handleTopBarProfileSwipe
                            )
                        )
                    }
                } else {
                    Tab("Local", systemImage: "hifispeaker.2", value: .local) {
                        withFloatingMiniPlayer(
                            LocalMusicView(
                                library: library,
                                player: player,
                                online: online,
                                stats: statsStore,
                                onOpenSettings: { showSettings = true },
                                onOpenAccountMenu: handleTopBarAccountTap,
                                onSwipeProfile: handleTopBarProfileSwipe
                            )
                        )
                    }

                    Tab("Library", systemImage: "music.note.list", value: .library) {
                        withFloatingMiniPlayer(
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
                        )
                    }
                }

                Tab("Search", systemImage: "magnifyingglass", value: .search) {
                    withFloatingMiniPlayer(
                        SearchView(
                            player: player,
                            library: library,
                            online: online,
                            onOpenSettings: { showSettings = true },
                            onOpenAccountMenu: handleTopBarAccountTap,
                            onSwipeProfile: handleTopBarProfileSwipe
                        )
                    )
                }
            }
            .tabViewStyle(.sidebarAdaptable)
        }
    }

    @ViewBuilder
    private func withFloatingMiniPlayer<Content: View>(_ content: Content) -> some View {
        #if os(iOS)
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            MiniPlayerAccessory(player: player) {
                showNowPlaying = true
            }
            .rechordGlassSurface(in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
            .padding(.horizontal, 12)
            .padding(.bottom, 6)
        }
        #else
        content
        #endif
    }
}
