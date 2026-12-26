// ReChordUI — Library Tab & Listening History (Android LibraryScreen.kt, LibraryPhoneParts.kt,
// ReplayCardRow & HistoryScreen.kt parity).
// Strict ReChord monochrome palette: Replay credit cards, hairline Library links, On Device shelf,
// signed-in YouTube Music shelves (Playlists/Albums/Artists/Subscriptions/Podcasts) with Show all 2-col grids.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordNetwork
import ReChordDesignSystem
import SwiftUI

public struct LibraryView: View {
    public let player: ReChordPlayerEngine
    public let library: LocalLibraryStore
    public let online: OnlineMusicStore
    public let stats: ListeningStatsStore
    public let remoteLibraries: RemoteLibraryStore
    public let jellyfin: JellyfinStore
    public let onOpenSettings: () -> Void
    public let onOpenAccountMenu: (() -> Void)?
    public let onSwipeProfile: ((Bool) -> Bool)?
    public let onSwitchToLocalTab: (() -> Void)?
    public let popToRootToken: Int

    @Environment(\.colorScheme) var colorScheme
    @Environment(\.rechordThemePreference) var themePreference
    @Environment(\.rechordHideSystemTabBar) var hideSystemTabBar
    @Environment(\.accessibilityReduceMotion) var systemReduceMotion

    @State var infoSong: Song?
    @State var selectedCollection: BrowseCollection?
    @State var selectedShelfForGrid: BrowseShelf?
    @State var selectedOnDeviceCollection: OnDeviceCollection?
    @State var selectedFavoriteLocalArtist: FavoriteLocalArtist?
    @State var showAllOnDevice = false
    @State var showSignIn = false
    @State var showCreatePlaylist = false
    @State var showImportPlaylist = false
    @State var isSpotifyConnected = false
    @State var transientNotice: String?
    @State var noticeDismissTask: Task<Void, Never>?
    @State var pendingDeleteImportedPlaylist: (id: String, title: String)?
    @State var playlistRenameTarget: PlaylistCardEditTarget?
    @State var playlistRenameDraft = ""
    @State var playlistCoverTarget: PlaylistCardEditTarget?
    @State var playlistDeleteTarget: PlaylistCardEditTarget?
    @State var scrollToTopToken = 0

    public init(
        player: ReChordPlayerEngine,
        library: LocalLibraryStore,
        online: OnlineMusicStore,
        stats: ListeningStatsStore,
        remoteLibraries: RemoteLibraryStore,
        jellyfin: JellyfinStore,
        onOpenSettings: @escaping () -> Void,
        onOpenAccountMenu: (() -> Void)? = nil,
        onSwipeProfile: ((Bool) -> Bool)? = nil,
        onSwitchToLocalTab: (() -> Void)? = nil,
        popToRootToken: Int = 0
    ) {
        self.player = player
        self.library = library
        self.online = online
        self.stats = stats
        self.remoteLibraries = remoteLibraries
        self.jellyfin = jellyfin
        self.onOpenSettings = onOpenSettings
        self.onOpenAccountMenu = onOpenAccountMenu
        self.onSwipeProfile = onSwipeProfile
        self.onSwitchToLocalTab = onSwitchToLocalTab
        self.popToRootToken = popToRootToken
    }

    var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    var isLocalOnly: Bool {
        player.settings.appMode == .localOnly
    }

    var hasWebDAV: Bool {
        remoteLibraries.servers.contains { $0.kind == .webdav && $0.enabled }
    }

    var hasSMB: Bool {
        remoteLibraries.servers.contains { $0.kind == .smb && $0.enabled }
    }

    var hasJellyfin: Bool {
        jellyfin.isConfigured
    }

    /// Downloaded tracks grouped into album/collection cards plus locally saved imported playlists
    /// for the "On device" shelf (matching Android `libraryDeviceItems + localPlaylistItems`).
    var onDeviceCollections: [OnDeviceCollection] {
        var result: [OnDeviceCollection] = []

        let records = online.downloads.records
        if !records.isEmpty {
            var grouped: [String: [Song]] = [:]
            var order: [String] = []
            for record in records {
                let song = online.downloads.localSong(for: record.song.videoId) ?? record.song
                let key = song.albumName.flatMap { $0.isEmpty ? nil : $0 } ?? song.artist
                if grouped[key] == nil {
                    order.append(key)
                }
                grouped[key, default: []].append(song)
            }
            for key in order {
                guard let songs = grouped[key], let first = songs.first else { continue }
                result.append(
                    OnDeviceCollection(
                        id: "dl:\(key)",
                        title: key,
                        subtitle: songs.count == 1 ? first.artist : "\(first.artist) · \(songs.count) songs",
                        artworkSong: first,
                        songs: songs,
                        importedPlaylistId: nil
                    )
                )
            }
        }

        for imported in online.importedPlaylists.playlists {
            let subtitle = imported.songs.count == 1
                ? "1 song"
                : "\(imported.songs.count) songs"
            result.append(
                OnDeviceCollection(
                    id: imported.browseId,
                    title: imported.title,
                    subtitle: subtitle,
                    artworkSong: imported.artworkSong,
                    songs: imported.songs,
                    importedPlaylistId: imported.id
                )
            )
        }

        return result
    }

    var replayHolderName: String {
        guard online.isSignedInToYouTube else { return "" }
        return online.activeAccountDisplayName ?? ""
    }

    func handleNewPlaylistTap() {
        if online.isSignedInToYouTube {
            showCreatePlaylist = true
        } else {
            showNotice(
                ReChordL10n.string("sign_in_youtube_music", fallback: "Sign in to YouTube Music")
            )
            showSignIn = true
        }
    }

    func showNotice(_ message: String) {
        noticeDismissTask?.cancel()
        withAnimation(.easeOut(duration: 0.2)) {
            transientNotice = message
        }
        noticeDismissTask = Task {
            try? await Task.sleep(for: .seconds(3.0))
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.2)) {
                transientNotice = nil
            }
        }
    }

    public var body: some View {
        let replaySummary = stats.summary
        NavigationStack {
            ScrollViewReader { scrollProxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        Color.clear
                            .frame(height: 0)
                            .id("library-top")

                        // 1. Horizontal snap-scrolling Replay credit cards (Android ReplayCardRow parity; omitted when empty)
                        if !replaySummary.isEmpty {
                            replayCardRow(summary: replaySummary)
                                .padding(.top, 4)
                                .padding(.bottom, 12)
                        }

                        // 2. Clean hairline Library links (Android LibraryLinkList — no Local Music / Liked Songs)
                        libraryLinkList
                            .padding(.top, !replaySummary.isEmpty ? 4 : 8)

                        // 3. On Device shelf (downloaded collections + locally saved imported playlists, omitted when empty)
                        if !onDeviceCollections.isEmpty {
                            onDeviceShelf
                                .padding(.top, 26)
                        }

                        // 3b. Favorite Local Music Artists shelf (offline-safe, Android #136 parity)
                        if !player.settings.favoriteLocalArtists.isEmpty {
                            favoriteLocalArtistsShelf
                                .padding(.top, 26)
                        }

                        // 4. Online YouTube Music Library section (skipped in Local Only mode)
                        if !isLocalOnly {
                            if online.isSignedInToYouTube {
                                signedInYouTubeLibrarySection
                                    .padding(.top, 24)
                            } else {
                                signedOutYouTubeLibrarySection
                                    .padding(.top, 24)
                            }
                        }
                    }
                    .padding(.bottom, 120)
                }
                .onChange(of: scrollToTopToken) { _, _ in
                    let reduceMotion = systemReduceMotion
                        || player.settings.reduceAnimation
                        || player.settings.highPerformanceMode
                    if reduceMotion {
                        scrollProxy.scrollTo("library-top", anchor: .top)
                    } else {
                        withAnimation(.easeOut(duration: 0.22)) {
                            scrollProxy.scrollTo("library-top", anchor: .top)
                        }
                    }
                }
                .rechordInteractiveBackNavigation(popToRootToken: popToRootToken) {
                    scrollToTopToken &+= 1
                }
            }
            .background(colors.background.ignoresSafeArea())
            .overlay(alignment: .bottom) {
                if let notice = transientNotice {
                    Text(notice)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(colors.onPrimary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(colors.primary, in: Capsule())
                        .shadow(color: .black.opacity(0.28), radius: 10, y: 4)
                        .padding(.horizontal, 20)
                        .padding(.bottom, 18)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .navigationTitle(ReChordL10n.string("library", fallback: "Library"))
            #if os(iOS)
            .toolbar(hideSystemTabBar ? .hidden : .visible, for: .tabBar)
            #endif
            .refreshable {
                if !isLocalOnly && online.isSignedInToYouTube {
                    await online.loadLibrary(force: true)
                }
                isSpotifyConnected = await SpotifyAccountStore.shared.isConnected()
            }
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    NavigationLink {
                        ListeningHistoryView(player: player, online: online, stats: stats)
                    } label: {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(colors.onBackground)
                    }
                    .accessibilityLabel("Listening History")

                    TopBarSettingsButton(
                        isSignedIn: online.isSignedInToYouTube,
                        avatarURL: online.activeAvatarURL,
                        colors: colors,
                        onSwipeProfile: onSwipeProfile,
                        action: onOpenAccountMenu ?? onOpenSettings
                    )
                }
            }
            .navigationDestination(item: $selectedCollection) { collection in
                if collection.browseId == "VLLM" || collection.browseId == "VL_LM" {
                    LikedSongsDetailView(player: player, online: online)
                } else {
                    BrowseCollectionDetailView(collection: collection, player: player, online: online)
                }
            }
            .navigationDestination(item: $selectedShelfForGrid) { shelf in
                LibraryShelfGridView(
                    shelf: shelf,
                    player: player,
                    online: online,
                    onOpenSettings: onOpenSettings,
                    onOpenAccountMenu: onOpenAccountMenu,
                    onSwipeProfile: onSwipeProfile,
                    onNewPlaylist: shelf.id == "FEmusic_liked_playlists" ? { handleNewPlaylistTap() } : nil
                )
            }
            .navigationDestination(item: $selectedOnDeviceCollection) { collection in
                OnDeviceCollectionDetailView(
                    collection: collection,
                    player: player,
                    online: online
                )
            }
            .navigationDestination(isPresented: $showAllOnDevice) {
                OnDeviceAllCollectionsView(
                    collections: onDeviceCollections,
                    player: player,
                    online: online
                )
            }
            .navigationDestination(item: $selectedFavoriteLocalArtist) { favorite in
                LocalCollectionDetailView(
                    group: resolvedLocalArtistGroup(for: favorite),
                    library: library,
                    player: player,
                    online: online,
                    actions: nil,
                    onOpenSongInfo: { infoSong = $0 }
                )
                .task(id: favorite.browseId) {
                    if library.isConfigured
                        && !library.isScanning
                        && library.snapshot.songs.isEmpty {
                        library.refresh(minDurationSeconds: player.settings.effectiveLocalMinDurationSeconds)
                    }
                }
            }
            .confirmationDialog(
                ReChordL10n.string("delete_playlist", fallback: "Delete playlist"),
                isPresented: Binding(
                    get: { pendingDeleteImportedPlaylist != nil },
                    set: { if !$0 { pendingDeleteImportedPlaylist = nil } }
                ),
                titleVisibility: .visible,
                presenting: pendingDeleteImportedPlaylist
            ) { target in
                Button(ReChordL10n.string("delete_playlist", fallback: "Delete playlist"), role: .destructive) {
                    online.importedPlaylists.deletePlaylist(id: target.id)
                    pendingDeleteImportedPlaylist = nil
                }
                Button(ReChordL10n.string("cancel", fallback: "Cancel"), role: .cancel) {
                    pendingDeleteImportedPlaylist = nil
                }
            } message: { target in
                Text(target.title)
            }
            .sheet(item: $infoSong) { song in
                SongInfoSheet(song: song)
            }
            .modifier(
                PlaylistCardEditSheetsModifier(
                    online: online,
                    renameTarget: $playlistRenameTarget,
                    renameDraft: $playlistRenameDraft,
                    coverTarget: $playlistCoverTarget,
                    deleteTarget: $playlistDeleteTarget,
                    onNotice: { showNotice($0) }
                )
            )
            .sheet(isPresented: $showSignIn) {
                YouTubeSignInSheet(online: online)
            }
            .sheet(isPresented: $showCreatePlaylist) {
                CreateYouTubePlaylistSheet(online: online)
            }
            .sheet(isPresented: $showImportPlaylist) {
                PlaylistLinkImportSheet(online: online) { result in
                    if result.savedLocally && online.isSignedInToYouTube {
                        showNotice(
                            ReChordL10n.format(
                                "spotify_import_local_fallback",
                                fallback: "Couldn't create it on YouTube Music, so '%@' was saved on this device instead.",
                                result.title
                            )
                        )
                    } else {
                        showNotice(
                            ReChordL10n.format(
                                "spotify_import_done",
                                fallback: "Imported '%@'",
                                result.title
                            )
                        )
                    }
                    if let collection = result.collection {
                        selectedCollection = collection
                    } else if let local = result.localPlaylist {
                        selectedOnDeviceCollection = OnDeviceCollection(
                            id: local.browseId,
                            title: local.title,
                            subtitle: local.songs.count == 1 ? "1 song" : "\(local.songs.count) songs",
                            artworkSong: local.artworkSong,
                            songs: local.songs,
                            importedPlaylistId: local.id
                        )
                    }
                }
            }
            .task {
                isSpotifyConnected = await SpotifyAccountStore.shared.isConnected()
                if !isLocalOnly && online.isSignedInToYouTube {
                    await online.loadLibrary(force: false)
                }
                if !player.settings.favoriteLocalArtists.isEmpty
                    && library.isConfigured
                    && !library.isScanning
                    && library.snapshot.songs.isEmpty
                    && player.settings.autoScanLocalOnLaunch {
                    library.refresh(minDurationSeconds: player.settings.effectiveLocalMinDurationSeconds)
                }
            }
            .onChange(of: online.authRevision) { _, _ in
                Task {
                    if !isLocalOnly && online.isSignedInToYouTube {
                        await online.loadLibrary(force: true)
                    }
                }
            }
            .onDisappear {
                noticeDismissTask?.cancel()
            }
        }
        .tint(colors.primary)
    }

}
