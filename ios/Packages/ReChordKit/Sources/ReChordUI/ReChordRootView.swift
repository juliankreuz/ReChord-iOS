// ReChordUI — Root Universal iPhone & iPad TabView Shell (Android AppChromeBars.kt parity).
// Exact Android tab order: Home · Library · Local · Search (or Local · Library · Search in Local Only mode).
// Settings is NEVER a bottom tab — opened from the top-right Account/Settings button across tabs.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordSkinMath
import ReChordLibrary
import ReChordNetwork
import ReChordDesignSystem
import ReChordPlayerUI
import ReChordFeatureUI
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
    public let incomingDeepLink: ReChordDeepLinkRequest?
    public let onConsumeDeepLink: (() -> Void)?

    private enum DeepLinkSheet: Identifiable {
        case party(id: UUID, code: String, serverURL: String?)
        case importPlaylist(id: UUID, urlString: String)
        case collection(id: UUID, BrowseCollection)

        var id: UUID {
            switch self {
            case .party(let id, _, _), .importPlaylist(let id, _), .collection(let id, _):
                return id
            }
        }
    }

    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var nowPlayingSheet = NowPlayingSheetController()
    #endif
    @State private var selectedTab: ReChordTab = .home
    @State private var tabPopToRootTokens: [ReChordTab: Int] = [:]
    @State private var showNowPlaying = false
    @State private var showSettings = false
    @State private var showAccountSelector = false
    @State private var showAddAccountSheet = false
    @State private var activeDeepLinkSheet: DeepLinkSheet?
    @State private var deepLinkAlertTitle: String?
    @State private var deepLinkAlertMessage: String?
    @State private var deepLinkTrackTask: Task<Void, Never>?
    @State private var deepLinkPresentationTask: Task<Void, Never>?
    @State private var viewportFullSize: CGSize = .zero
    @State private var viewportSafeArea: EdgeInsets = EdgeInsets()

    public init(
        player: ReChordPlayerEngine,
        library: LocalLibraryStore,
        online: OnlineMusicStore,
        statsStore: ListeningStatsStore,
        remoteLibraries: RemoteLibraryStore,
        jellyfin: JellyfinStore,
        listenTogether: ListenTogetherStore,
        incomingDeepLink: ReChordDeepLinkRequest? = nil,
        onConsumeDeepLink: (() -> Void)? = nil
    ) {
        self.player = player
        self.library = library
        self.online = online
        self.statsStore = statsStore
        self.remoteLibraries = remoteLibraries
        self.jellyfin = jellyfin
        self.listenTogether = listenTogether
        self.incomingDeepLink = incomingDeepLink
        self.onConsumeDeepLink = onConsumeDeepLink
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

    private var reducePlayerMotion: Bool {
        systemReduceMotion || player.settings.reduceAnimation || player.settings.highPerformanceMode
    }

    private var isNowPlayingOpen: Bool {
        #if os(iOS)
        nowPlayingSheet.isExpanded
        #else
        showNowPlaying
        #endif
    }

    private func openNowPlaying() {
        #if os(iOS)
        nowPlayingSheet.open(reduceMotion: reducePlayerMotion)
        #else
        showNowPlaying = true
        #endif
    }

    private func dismissNowPlaying(animated: Bool = true) {
        #if os(iOS)
        nowPlayingSheet.close(animated: animated, reduceMotion: reducePlayerMotion)
        #else
        showNowPlaying = false
        #endif
    }

    public var body: some View {
        ZStack {
            rootTabShell
                #if os(iOS)
                .environment(\.nowPlayingSheetController, nowPlayingSheet)
                .environment(\.rechordTabReselectBlocked, nowPlayingSheet.isMounted || showAccountSelector)
                #endif
                .accessibilityHidden(isNowPlayingOpen)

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

            #if os(iOS)
            NowPlayingSheetHost(
                controller: nowPlayingSheet,
                song: player.currentSong,
                reduceMotion: reducePlayerMotion
            ) {
                NowPlayingView(
                    player: player,
                    online: online,
                    listenTogether: listenTogether,
                    library: library,
                    remoteLibraries: remoteLibraries,
                    sheetController: nowPlayingSheet,
                    onDismiss: { dismissNowPlaying(animated: true) },
                    makeListenTogetherSheet: { onDismissSheet in
                        makeNowPlayingListenTogetherSheet(onDismiss: onDismissSheet)
                    },
                    makeTagEditorSheet: { song, onSaved in
                        makeNowPlayingTagEditorSheet(song: song, onSaved: onSaved)
                    }
                )
                .environment(\.rechordThemePreference, player.settings.preferredTheme)
                .environment(\.rechordSystemColorScheme, systemColorScheme)
                .environment(\.rechordReduceDynamicBlur, reduceDynamicBlur)
                .environment(\.rechordSquareVideoThumbnails, player.settings.squareVideoThumbnails)
            }
            .zIndex(90)
            #endif
        }
            #if os(iOS)
            .statusBarHidden(
                nowPlayingSheet.isExpanded
                    && !nowPlayingSheet.isClosing
                    && player.settings.hideStatusBarInPlayer
            )
            .rechordDismissKeyboardOnTapOutside()
            #endif
            .preferredColorScheme(player.settings.preferredTheme.preferredColorScheme)
            .tint(colors.primary)
            .environment(\.rechordThemePreference, player.settings.preferredTheme)
            .environment(\.rechordReduceDynamicBlur, reduceDynamicBlur)
            .environment(\.rechordSquareVideoThumbnails, player.settings.squareVideoThumbnails)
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
                    deepLinkTrackTask?.cancel()
                    deepLinkTrackTask = nil
                    deepLinkPresentationTask?.cancel()
                    deepLinkPresentationTask = nil
                    activeDeepLinkSheet = nil
                    if selectedTab == .home {
                        selectedTab = .local
                    }
                    player.purgeOnlineTracksForLocalOnlyMode()
                    if listenTogether.isConnected {
                        listenTogether.leaveParty()
                    }
                }
            }
            .onChange(of: incomingDeepLink?.id, initial: true) { _, _ in
                handleDeepLinkIfNeeded()
            }
            .onDisappear {
                deepLinkTrackTask?.cancel()
                deepLinkTrackTask = nil
                deepLinkPresentationTask?.cancel()
                deepLinkPresentationTask = nil
            }
            .onChange(of: player.settings.keepScreenOnMode) { _, _ in
                updateIdleTimerPolicy()
            }
            .onChange(of: isNowPlayingOpen) { _, _ in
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
            .rechordOnboardingPresentation(settings: player.settings, online: online, listenTogether: listenTogether, reduceDynamicBlur: reduceDynamicBlur)
            .sheet(item: $activeDeepLinkSheet) { sheet in
                deepLinkSheetContent(sheet)
                    .environment(\.rechordThemePreference, player.settings.preferredTheme)
                    .environment(\.rechordReduceDynamicBlur, reduceDynamicBlur)
                    .environment(\.rechordSquareVideoThumbnails, player.settings.squareVideoThumbnails)
                    .preferredColorScheme(player.settings.preferredTheme.preferredColorScheme)
            }
            .alert(
                deepLinkAlertTitle ?? ReChordL10n.string("deep_link_local_only_title", fallback: "Online Mode Required"),
                isPresented: Binding(
                    get: { deepLinkAlertMessage != nil },
                    set: { if !$0 { deepLinkAlertMessage = nil; deepLinkAlertTitle = nil } }
                )
            ) {
                Button(ReChordL10n.string("ok", fallback: "OK"), role: .cancel) {
                    deepLinkAlertMessage = nil
                    deepLinkAlertTitle = nil
                }
            } message: {
                if let msg = deepLinkAlertMessage {
                    Text(msg)
                }
            }
            #if !os(iOS)
            .sheet(isPresented: $showNowPlaying) {
                NowPlayingView(
                    player: player,
                    online: online,
                    listenTogether: listenTogether,
                    library: library,
                    remoteLibraries: remoteLibraries,
                    makeListenTogetherSheet: { onDismissSheet in
                        makeNowPlayingListenTogetherSheet(onDismiss: onDismissSheet)
                    },
                    makeTagEditorSheet: { song, onSaved in
                        makeNowPlayingTagEditorSheet(song: song, onSaved: onSaved)
                    }
                )
                    .environment(\.rechordThemePreference, player.settings.preferredTheme)
                    .environment(\.rechordSystemColorScheme, systemColorScheme)
                    .environment(\.rechordReduceDynamicBlur, reduceDynamicBlur)
                    .environment(\.rechordSquareVideoThumbnails, player.settings.squareVideoThumbnails)
            }
            #endif
    }

    private func makeNowPlayingListenTogetherSheet(onDismiss: @escaping () -> Void) -> AnyView {
        AnyView(
            NavigationStack {
                ListenTogetherView(
                    store: listenTogether,
                    player: player,
                    avatarURL: online.activeAvatarURL,
                    defaultDisplayName: online.activeAccountDisplayName,
                    isSignedIn: online.isSignedInToYouTube
                )
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(ReChordL10n.string("done", fallback: "Done")) {
                            onDismiss()
                        }
                    }
                }
                .rechordInteractiveBackNavigation()
            }
        )
    }

    private func makeNowPlayingTagEditorSheet(
        song: Song,
        onSaved: @escaping () -> Void
    ) -> AnyView {
        AnyView(TagEditorSheet(song: song, library: library, player: player, onSaved: onSaved))
    }

    @ViewBuilder
    private func deepLinkSheetContent(_ sheet: DeepLinkSheet) -> some View {
        switch sheet {
        case .party(_, let code, let serverURL):
            NavigationStack {
                ListenTogetherView(
                    store: listenTogether,
                    player: player,
                    avatarURL: online.activeAvatarURL,
                    defaultDisplayName: online.activeAccountDisplayName,
                    initialInviteCode: code,
                    initialInviteServerURL: serverURL,
                    showDoneButton: true,
                    isSignedIn: online.isSignedInToYouTube
                )
                .rechordInteractiveBackNavigation()
            }
        case .importPlaylist(_, let urlString):
            PlaylistLinkImportSheet(
                online: online,
                initialLinkText: urlString
            ) { _ in }
        case .collection(_, let collection):
            NavigationStack {
                BrowseCollectionDetailView(
                    collection: collection,
                    player: player,
                    online: online
                )
                .rechordInteractiveBackNavigation()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(ReChordL10n.string("done", fallback: "Done")) {
                            activeDeepLinkSheet = nil
                        }
                    }
                }
            }
        }
    }

    private func handleDeepLinkIfNeeded() {
        guard let request = incomingDeepLink else { return }
        let link = request.link
        onConsumeDeepLink?()

        online.isLocalOnlyMode = isLocalOnly
        deepLinkTrackTask?.cancel()
        deepLinkTrackTask = nil
        deepLinkPresentationTask?.cancel()
        deepLinkPresentationTask = nil

        if link.requiresOnlineMode && isLocalOnly {
            presentDeepLinkAlert(
                title: ReChordL10n.string(
                    "deep_link_local_only_title",
                    fallback: "Online Mode Required"
                ),
                message: ReChordL10n.string(
                    "deep_link_local_only_message",
                    fallback: "Switch to Online & Local mode in Settings to open this ReChord link."
                )
            )
            return
        }

        switch link {
        case .tab(let targetTab):
            showAccountSelector = false
            showSettings = false
            showAddAccountSheet = false
            activeDeepLinkSheet = nil
            dismissNowPlaying(animated: false)
            deepLinkAlertTitle = nil
            deepLinkAlertMessage = nil
            switch targetTab {
            case .home:
                selectedTab = isLocalOnly ? .local : .home
            case .library:
                selectedTab = .library
            case .local:
                selectedTab = .local
            case .search:
                selectedTab = .search
            }

        case .party(let code, let rawServerURL):
            let validatedServerURL: String?
            if let rawServerURL, !rawServerURL.isEmpty {
                switch ListenTogetherStore.validateServerURL(rawServerURL) {
                case .valid(let url):
                    validatedServerURL = url.absoluteString
                case .invalid(let message):
                    presentDeepLinkAlert(
                        title: ReChordL10n.string("listen_together", fallback: "Listen Together"),
                        message: message
                    )
                    return
                }
            } else {
                validatedServerURL = nil
            }
            presentDeepLinkSheet(.party(id: request.id, code: code, serverURL: validatedServerURL))

        case .importPlaylist(let url):
            presentDeepLinkSheet(.importPlaylist(id: request.id, urlString: url.absoluteString))

        case .collection(let kind, let browseId):
            let mappedKind: BrowseCollectionKind
            let fallbackTitle: String
            let effectiveBrowseId: String
            switch kind {
            case .album:
                mappedKind = .album
                fallbackTitle = "Album"
                effectiveBrowseId = browseId
            case .playlist:
                mappedKind = .playlist
                fallbackTitle = "Playlist"
                effectiveBrowseId = browseId.hasPrefix("VL") ? browseId : "VL\(browseId)"
            case .artist:
                mappedKind = .artist
                fallbackTitle = "Artist"
                effectiveBrowseId = browseId
            }
            let collection = BrowseCollection(
                browseId: effectiveBrowseId,
                title: fallbackTitle,
                subtitle: "",
                thumbnailURL: nil,
                kind: mappedKind
            )
            presentDeepLinkSheet(.collection(id: request.id, collection))

        case .track(let videoId):
            deepLinkTrackTask = Task { @MainActor in
                guard let song = await online.resolveSongForDeepLink(videoId: videoId),
                      !Task.isCancelled,
                      !isLocalOnly else {
                    return
                }
                let hadBlockingSheet = showSettings
                    || showAddAccountSheet
                    || activeDeepLinkSheet != nil
                    || deepLinkAlertMessage != nil
                showAccountSelector = false
                showSettings = false
                showAddAccountSheet = false
                activeDeepLinkSheet = nil
                deepLinkAlertTitle = nil
                deepLinkAlertMessage = nil
                player.playCollection([song], startIndex: 0)
                if hadBlockingSheet && !isNowPlayingOpen {
                    try? await Task.sleep(for: .milliseconds(350))
                    guard !Task.isCancelled, !isLocalOnly else { return }
                }
                openNowPlaying()
            }
        }
    }

    private func presentDeepLinkSheet(_ sheet: DeepLinkSheet) {
        let hadModal = showSettings
            || showAddAccountSheet
            || isNowPlayingOpen
            || activeDeepLinkSheet != nil
            || deepLinkAlertMessage != nil
        showAccountSelector = false
        showSettings = false
        showAddAccountSheet = false
        dismissNowPlaying(animated: false)
        activeDeepLinkSheet = nil
        deepLinkAlertTitle = nil
        deepLinkAlertMessage = nil

        if hadModal {
            deepLinkPresentationTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled, !isLocalOnly else { return }
                activeDeepLinkSheet = sheet
            }
        } else {
            activeDeepLinkSheet = sheet
        }
    }

    private func presentDeepLinkAlert(title: String, message: String) {
        let hadPresentation = showSettings
            || showAddAccountSheet
            || isNowPlayingOpen
            || activeDeepLinkSheet != nil
            || deepLinkAlertMessage != nil
        showAccountSelector = false
        showSettings = false
        showAddAccountSheet = false
        dismissNowPlaying(animated: false)
        activeDeepLinkSheet = nil
        deepLinkAlertTitle = nil
        deepLinkAlertMessage = nil

        if hadPresentation {
            deepLinkPresentationTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
                deepLinkAlertTitle = title
                deepLinkAlertMessage = message
            }
        } else {
            deepLinkAlertTitle = title
            deepLinkAlertMessage = message
        }
    }

    private func updateIdleTimerPolicy() {
        #if os(iOS)
        let shouldKeepAwake: Bool
        switch player.settings.keepScreenOnMode {
        case .off: shouldKeepAwake = false
        case .nowPlaying: shouldKeepAwake = isNowPlayingOpen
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

    private var tabSelectionBinding: Binding<ReChordTab> {
        Binding(
            get: { selectedTab },
            set: { newTab in
                if newTab == selectedTab {
                    tabPopToRootTokens[newTab, default: 0] &+= 1
                } else {
                    selectedTab = newTab
                }
            }
        )
    }

    #if os(iOS)
    @ViewBuilder
    private func iosTabShell(useLandscapeBar: Bool, combinedWidth: CGFloat) -> some View {
        if #available(iOS 26.1, *) {
            TabView(selection: tabSelectionBinding) {
                tabItems(includeLegacyMiniPlayer: false)
            }
            .tabViewStyle(.sidebarAdaptable)
            .tabBarMinimizeBehavior(.onScrollDown)
            .tabViewBottomAccessory(isEnabled: !useLandscapeBar) {
                MiniPlayerAccessory(player: player) {
                    openNowPlaying()
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if useLandscapeBar {
                    landscapeSideBySideBottomChrome(combinedWidth: combinedWidth)
                }
            }
        } else if #available(iOS 26.0, *) {
            TabView(selection: tabSelectionBinding) {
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
            TabView(selection: tabSelectionBinding) {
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
                        onSwipeProfile: handleTopBarProfileSwipe,
                        popToRootToken: tabPopToRootTokens[.home, default: 0]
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
                        onSwitchToLocalTab: { selectedTab = .local },
                        popToRootToken: tabPopToRootTokens[.library, default: 0]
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
                        onSwipeProfile: handleTopBarProfileSwipe,
                        popToRootToken: tabPopToRootTokens[.local, default: 0]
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
                        onSwipeProfile: handleTopBarProfileSwipe,
                        popToRootToken: tabPopToRootTokens[.local, default: 0]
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
                        onSwitchToLocalTab: { selectedTab = .local },
                        popToRootToken: tabPopToRootTokens[.library, default: 0]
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
                    onSwipeProfile: handleTopBarProfileSwipe,
                    popToRootToken: tabPopToRootTokens[.search, default: 0]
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
                MiniPlayerAccessory(player: player, chromeStyle: .legacyRounded) {
                    openNowPlaying()
                }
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
                        if selectedTab == item.tab {
                            tabPopToRootTokens[item.tab, default: 0] &+= 1
                        } else {
                            withAnimation(.snappy(duration: 0.2)) {
                                selectedTab = item.tab
                            }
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
            MiniPlayerAccessory(
                player: player,
                compactSideBySide: true,
                chromeStyle: .landscapeCapsule(
                    width: CGFloat(widths.miniPlayerWidth),
                    outlineColor: colors.outline.opacity(colors.isAmoled ? 0.65 : 0.3)
                )
            ) {
                openNowPlaying()
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 6)
        .padding(.top, 4)
    }
    #else
    private var macTabShell: some View {
        TabView(selection: tabSelectionBinding) {
            if !isLocalOnly {
                Tab("Home", systemImage: "house", value: .home) {
                    HomeView(
                        player: player,
                        library: library,
                        online: online,
                        stats: statsStore,
                        onOpenSettings: { showSettings = true },
                        onOpenAccountMenu: handleTopBarAccountTap,
                        onSwipeProfile: handleTopBarProfileSwipe,
                        popToRootToken: tabPopToRootTokens[.home, default: 0]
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
                        onSwitchToLocalTab: { selectedTab = .local },
                        popToRootToken: tabPopToRootTokens[.library, default: 0]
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
                        onSwipeProfile: handleTopBarProfileSwipe,
                        popToRootToken: tabPopToRootTokens[.local, default: 0]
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
                        onSwipeProfile: handleTopBarProfileSwipe,
                        popToRootToken: tabPopToRootTokens[.local, default: 0]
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
                        onSwitchToLocalTab: { selectedTab = .local },
                        popToRootToken: tabPopToRootTokens[.library, default: 0]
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
                    onSwipeProfile: handleTopBarProfileSwipe,
                    popToRootToken: tabPopToRootTokens[.search, default: 0]
                )
            }
        }
        .tabViewStyle(.sidebarAdaptable)
    }
    #endif
}
