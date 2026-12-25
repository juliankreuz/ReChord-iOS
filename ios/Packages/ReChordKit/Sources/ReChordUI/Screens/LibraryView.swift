// ReChordUI — Library Tab & Listening History (Android LibraryScreen.kt, LibraryPhoneParts.kt,
// ReplayCardRow & HistoryScreen.kt parity).
// Strict ReChord monochrome palette: Replay credit cards, hairline Library links, On Device shelf,
// signed-in YouTube Music shelves (Playlists/Albums/Artists/Subscriptions/Podcasts) with Show all 2-col grids.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordNetwork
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

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @Environment(\.rechordHideSystemTabBar) private var hideSystemTabBar
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    @State private var infoSong: Song?
    @State private var selectedCollection: BrowseCollection?
    @State private var selectedShelfForGrid: BrowseShelf?
    @State private var selectedOnDeviceCollection: OnDeviceCollection?
    @State private var showAllOnDevice = false
    @State private var showSignIn = false
    @State private var showCreatePlaylist = false
    @State private var showImportPlaylist = false
    @State private var isSpotifyConnected = false
    @State private var transientNotice: String?
    @State private var noticeDismissTask: Task<Void, Never>?
    @State private var pendingDeleteImportedPlaylist: (id: String, title: String)?
    @State private var scrollToTopToken = 0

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

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private var isLocalOnly: Bool {
        player.settings.appMode == .localOnly
    }

    private var hasWebDAV: Bool {
        remoteLibraries.servers.contains { $0.kind == .webdav && $0.enabled }
    }

    private var hasSMB: Bool {
        remoteLibraries.servers.contains { $0.kind == .smb && $0.enabled }
    }

    private var hasJellyfin: Bool {
        jellyfin.isConfigured
    }

    /// Downloaded tracks grouped into album/collection cards plus locally saved imported playlists
    /// for the "On device" shelf (matching Android `libraryDeviceItems + localPlaylistItems`).
    private var onDeviceCollections: [OnDeviceCollection] {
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

    private var replayHolderName: String {
        guard online.isSignedInToYouTube else { return "" }
        return online.activeAccountDisplayName ?? ""
    }

    private func handleNewPlaylistTap() {
        if online.isSignedInToYouTube {
            showCreatePlaylist = true
        } else {
            showNotice(
                ReChordL10n.string("sign_in_youtube_music", fallback: "Sign in to YouTube Music")
            )
            showSignIn = true
        }
    }

    private func showNotice(_ message: String) {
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

    // MARK: - 1. Horizontal Replay Credit Cards (Android ReplayCardRow Parity)

    private func replayCardRow(summary: ReplaySummary) -> some View {
        let heroCards = summary.heroCards(
            minutesLabel: ReChordL10n.string("minutes_listened", fallback: "Minutes listened"),
            topSongLabel: ReChordL10n.string("top_song", fallback: "Top song"),
            topArtistLabel: ReChordL10n.string("top_artist", fallback: "Top artist"),
            topAlbumLabel: ReChordL10n.string("top_album", fallback: "Top album"),
            periodLabel: ReChordL10n.string("replay_period_lifetime", fallback: "Lifetime")
        )
        return ReplayCardRowView(
            cards: heroCards,
            holder: replayHolderName,
            memberSince: summary.memberSince,
            horizontalPadding: 16
        ) { _ in
            ReplayStatsView(stats: stats, holderName: replayHolderName)
        }
    }

    // MARK: - 2. Plain Hairline Library Link List (Android LibraryPhoneParts.libraryLinks Parity)

    private enum LibraryLinkDestination: Identifiable {
        case downloads
        case jellyfin
        case webdav
        case smb
        case spotify

        var id: String {
            switch self {
            case .downloads: return "downloads"
            case .jellyfin: return "jellyfin"
            case .webdav: return "webdav"
            case .smb: return "smb"
            case .spotify: return "spotify"
            }
        }
    }

    private var activeLibraryLinks: [LibraryLinkDestination] {
        var list: [LibraryLinkDestination] = [.downloads]
        if hasJellyfin { list.append(.jellyfin) }
        if hasWebDAV { list.append(.webdav) }
        if hasSMB { list.append(.smb) }
        if !isLocalOnly && isSpotifyConnected { list.append(.spotify) }
        return list
    }

    private var libraryLinkList: some View {
        let links = activeLibraryLinks
        return VStack(spacing: 0) {
            ForEach(Array(links.enumerated()), id: \.element.id) { index, destination in
                if index > 0 {
                    libraryHairlineDivider
                }
                switch destination {
                case .downloads:
                    NavigationLink {
                        DownloadsLibraryView(player: player, downloads: online.downloads, online: online)
                    } label: {
                        libraryLinkRow(
                            icon: "arrow.down.circle",
                            title: ReChordL10n.string("downloads", fallback: "Downloads"),
                            useSpotifyLogo: false
                        )
                    }
                    .buttonStyle(.plain)

                case .jellyfin:
                    NavigationLink {
                        JellyfinLibraryView(store: jellyfin, player: player, online: online)
                    } label: {
                        libraryLinkRow(
                            icon: "server.rack",
                            title: ReChordL10n.string("jellyfin", fallback: "Jellyfin"),
                            useSpotifyLogo: false
                        )
                    }
                    .buttonStyle(.plain)

                case .webdav:
                    NavigationLink {
                        RemoteLibrariesView(store: remoteLibraries, player: player)
                    } label: {
                        libraryLinkRow(
                            icon: "server.rack",
                            title: ReChordL10n.string("webdav", fallback: "WebDAV"),
                            useSpotifyLogo: false
                        )
                    }
                    .buttonStyle(.plain)

                case .smb:
                    NavigationLink {
                        RemoteLibrariesView(store: remoteLibraries, player: player)
                    } label: {
                        libraryLinkRow(
                            icon: "externaldrive.connected.to.line.below",
                            title: ReChordL10n.string("smb", fallback: "SMB"),
                            useSpotifyLogo: false
                        )
                    }
                    .buttonStyle(.plain)

                case .spotify:
                    NavigationLink {
                        SpotifyConnectView(onStatusChanged: { connected in
                            isSpotifyConnected = connected
                        })
                    } label: {
                        libraryLinkRow(
                            icon: "music.note.list",
                            title: ReChordL10n.string("spotify", fallback: "Spotify"),
                            useSpotifyLogo: true
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func libraryLinkRow(icon: String, title: String, useSpotifyLogo: Bool) -> some View {
        HStack(spacing: 16) {
            if useSpotifyLogo {
                SpotifyLogoMark(color: colors.onBackground, size: 24)
            } else {
                Image(systemName: icon)
                    .font(.system(size: 20, weight: .regular))
                    .foregroundStyle(colors.primary)
                    .frame(width: 24, height: 24, alignment: .center)
            }

            Text(title)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(colors.onBackground)
                .lineLimit(1)

            Spacer(minLength: 8)

            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(colors.onSurfaceVariant.opacity(0.6))
        }
        .frame(minHeight: 54)
        .padding(.horizontal, 16)
        .contentShape(Rectangle())
    }

    private var libraryHairlineDivider: some View {
        Rectangle()
            .fill(colors.outline)
            .frame(height: 0.5)
            .padding(.leading, 56)
    }

    // MARK: - 3. On Device Shelf

    private var onDeviceShelf: some View {
        let previewCollections = Array(onDeviceCollections.prefix(5))
        let hasMore = onDeviceCollections.count > 5

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(ReChordL10n.string("on_device", fallback: "On device"))
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(colors.onBackground)
                Spacer()
                if hasMore {
                    Button {
                        showAllOnDevice = true
                    } label: {
                        Text(ReChordL10n.string("show_all", fallback: "Show all"))
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(colors.onSurfaceVariant)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(previewCollections) { col in
                        Button {
                            selectedOnDeviceCollection = col
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                SongArtworkView(song: col.artworkSong, size: 140, cornerRadius: 12)
                                Text(col.title)
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(colors.onBackground)
                                    .lineLimit(1)
                                Text(col.subtitle)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(colors.onSurfaceVariant)
                                    .lineLimit(1)
                            }
                            .frame(width: 140, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button {
                                player.playCollection(col.songs, startIndex: 0, shuffle: false)
                            } label: {
                                Label("Play", systemImage: "play.fill")
                            }
                            Button {
                                player.playCollection(col.songs, startIndex: 0, shuffle: true)
                            } label: {
                                Label("Shuffle", systemImage: "shuffle")
                            }
                            Button {
                                for s in col.songs {
                                    player.addToQueue(s)
                                }
                            } label: {
                                Label("Add to Queue", systemImage: "text.append")
                            }
                            if let importedId = col.importedPlaylistId {
                                Divider()
                                Button(role: .destructive) {
                                    pendingDeleteImportedPlaylist = (id: importedId, title: col.title)
                                } label: {
                                    Label(
                                        ReChordL10n.string("delete_playlist", fallback: "Delete playlist"),
                                        systemImage: "trash"
                                    )
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    // MARK: - 4a. Signed-Out YouTube Library State (Android LibraryScreen.kt Parity)

    private var signedOutYouTubeLibrarySection: some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 12) {
                Text(ReChordL10n.string("playlists", fallback: "Playlists"))
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(colors.onBackground)
                    .padding(.horizontal, 16)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 14) {
                        playlistCreationTiles
                    }
                    .padding(.horizontal, 16)
                }
            }

            VStack(spacing: 14) {
                Image(systemName: "music.note.list")
                    .font(.system(size: 32, weight: .regular))
                    .foregroundStyle(colors.onSurfaceVariant)

                Text(
                    ReChordL10n.string(
                        "library_sign_in_description",
                        fallback: "Sign in to your Google account to see your liked songs, playlists, and YouTube Music history."
                    )
                )
                .font(.system(size: 14.5))
                .foregroundStyle(colors.onSurfaceVariant)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)

                Button {
                    showSignIn = true
                } label: {
                    Text(ReChordL10n.string("sign_in", fallback: "Sign in"))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(colors.onPrimary)
                        .padding(.horizontal, 28)
                        .padding(.vertical, 11)
                        .background(colors.primary, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
        }
    }

    // MARK: - 4b. Signed-In YouTube Music Shelves (Android LibraryScreen.kt Parity)

    private var signedInYouTubeLibrarySection: some View {
        let hasAnyContent = !online.libraryShelves.isEmpty || !online.librarySongs.isEmpty
        let isExpired = online.sessionExpiredNotice != nil
            || (online.libraryError?.localizedCaseInsensitiveContains("expired") == true)

        return VStack(alignment: .leading, spacing: 26) {
            if online.isLoadingLibrary && !hasAnyContent {
                libraryLoadingSkeleton
            } else if let error = online.libraryError, !hasAnyContent {
                VStack(spacing: 12) {
                    Text(isExpired ? "Your YouTube Music session expired" : "Couldn't load your YouTube Music library")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(colors.onBackground)
                    Text(error)
                        .font(.system(size: 13))
                        .foregroundStyle(colors.onSurfaceVariant)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                    HStack(spacing: 12) {
                        if isExpired {
                            Button {
                                showSignIn = true
                            } label: {
                                Text("Sign in")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(colors.onPrimary)
                                    .padding(.horizontal, 22)
                                    .padding(.vertical, 9)
                                    .background(colors.primary, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        Button {
                            Task { await online.loadLibrary(force: true) }
                        } label: {
                            Text("Retry")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(isExpired ? colors.onBackground : colors.onPrimary)
                                .padding(.horizontal, 22)
                                .padding(.vertical, 9)
                                .background(isExpired ? colors.surfaceVariant : colors.primary, in: Capsule())
                                .overlay {
                                    if isExpired {
                                        Capsule().stroke(colors.outline, lineWidth: 0.75)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
            } else {
                let shelves = online.libraryShelves
                let hasPlaylistsShelf = shelves.contains { $0.id == "FEmusic_liked_playlists" }
                if !hasPlaylistsShelf {
                    // Fresh account with no Playlists shelf yet — still show Playlists row with creation tiles.
                    VStack(alignment: .leading, spacing: 12) {
                        Text(ReChordL10n.string("playlists", fallback: "Playlists"))
                            .font(.system(size: 22, weight: .bold))
                            .foregroundStyle(colors.onBackground)
                            .padding(.horizontal, 16)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(alignment: .top, spacing: 14) {
                                playlistCreationTiles
                            }
                            .padding(.horizontal, 16)
                        }
                    }
                }
                ForEach(shelves) { shelf in
                    youtubeLibraryShelfRow(shelf)
                }

                if !online.librarySongs.isEmpty {
                    youtubeLibrarySongsShelf(online.librarySongs)
                }
            }
        }
    }

    private func youtubeLibrarySongsShelf(_ songs: [Song]) -> some View {
        let songsShelf = BrowseShelf(
            id: "FEmusic_liked_videos",
            title: "Songs",
            items: songs.map { .song($0) },
            layout: .carousel,
            moreBrowseId: "FEmusic_liked_videos"
        )
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Songs")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(colors.onBackground)
                Spacer()
                if songs.count > 6 {
                    Button {
                        selectedShelfForGrid = songsShelf
                    } label: {
                        Text("Show all")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(colors.onSurfaceVariant)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(Array(songs.prefix(12).enumerated()), id: \.offset) { index, song in
                        Button {
                            player.playCollection(songs, startIndex: index)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                SongArtworkView(song: song, size: 140, cornerRadius: 10)
                                Text(song.title)
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(colors.onBackground)
                                    .lineLimit(1)
                                Text(song.artist)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(colors.onSurfaceVariant)
                                    .lineLimit(1)
                            }
                            .frame(width: 140, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            SongActionsMenuItems(
                                song: song,
                                player: player,
                                online: online,
                                onOpenSongInfo: { infoSong = song }
                            )
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private func youtubeLibraryShelfRow(_ shelf: BrowseShelf) -> some View {
        let isPlaylists = shelf.id == "FEmusic_liked_playlists"
        let isCircularArtists = shelf.id == "FEmusic_library_corpus_track_artists"
            || shelf.id == "FEmusic_library_corpus_artists"
        let orderedItems = isPlaylists ? pinnedFirstItems(shelf.items) : shelf.items
        // Match Android `LIBRARY_ROW_MAX_ITEMS = 5` where PlaylistShelf reserves 1 slot for creation tiles.
        let previewLimit = isPlaylists ? 4 : 5
        let previewItems = Array(orderedItems.prefix(previewLimit))
        let hasMore = orderedItems.count > previewLimit

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(shelf.title)
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(colors.onBackground)
                Spacer()
                if hasMore {
                    Button {
                        selectedShelfForGrid = BrowseShelf(
                            id: shelf.id,
                            title: shelf.title,
                            items: orderedItems,
                            layout: shelf.layout,
                            moreBrowseId: shelf.moreBrowseId,
                            moreParams: shelf.moreParams
                        )
                    } label: {
                        Text(ReChordL10n.string("show_all", fallback: "Show all"))
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(colors.onSurfaceVariant)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    if isPlaylists && orderedItems.isEmpty {
                        playlistCreationTiles
                    }

                    ForEach(previewItems) { item in
                        libraryBrowseCard(
                            item: item,
                            circular: isCircularArtists,
                            isPlaylistShelf: isPlaylists
                        )
                    }

                    if isPlaylists && !orderedItems.isEmpty {
                        playlistCreationTiles
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private func pinnedFirstItems(_ items: [BrowseItem]) -> [BrowseItem] {
        let pinned = player.settings.pinnedPlaylistIds
        guard !pinned.isEmpty else { return items }
        return items.sorted { lhs, rhs in
            let lId: String = {
                if case .collection(let c) = lhs { return c.browseId }
                return lhs.id
            }()
            let rId: String = {
                if case .collection(let c) = rhs { return c.browseId }
                return rhs.id
            }()
            let lIdx = pinned.firstIndex(of: lId)
            let rIdx = pinned.firstIndex(of: rId)
            switch (lIdx, rIdx) {
            case let (a?, b?): return a < b
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return false
            }
        }
    }

    @ViewBuilder
    private func libraryBrowseCard(item: BrowseItem, circular: Bool, isPlaylistShelf: Bool) -> some View {
        let isPinned: Bool = {
            if isPlaylistShelf, case .collection(let c) = item {
                return player.settings.isPlaylistPinned(c.browseId)
            }
            return false
        }()

        Button {
            switch item {
            case .collection(let col):
                selectedCollection = col
            case .song(let song):
                player.playCollection([song], startIndex: 0)
            }
        } label: {
            VStack(alignment: circular ? .center : .leading, spacing: 6) {
                ZStack(alignment: .topTrailing) {
                    SongArtworkView(
                        remoteURL: item.thumbnailURL,
                        size: 140,
                        cornerRadius: circular ? 70 : 10,
                        placeholderSymbol: circular ? "person.fill" : "music.note",
                        showBorder: false
                    )
                    .clipShape(
                        circular
                            ? AnyShape(Circle())
                            : AnyShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    )
                    .overlay {
                        if circular {
                            Circle().stroke(colors.outline, lineWidth: 0.5)
                        } else if colors.isAmoled {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(colors.outline, lineWidth: 0.5)
                        }
                    }

                    if isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(6)
                            .background(.black.opacity(0.65), in: Circle())
                            .padding(6)
                    }
                }

                Text(item.title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(colors.onBackground)
                    .lineLimit(1)
                    .multilineTextAlignment(circular ? .center : .leading)

                if !circular, !item.subtitle.isEmpty {
                    Text(item.subtitle)
                        .font(.system(size: 12.5))
                        .foregroundStyle(colors.onSurfaceVariant)
                        .lineLimit(1)
                }
            }
            .frame(width: 140, alignment: circular ? .center : .leading)
        }
        .buttonStyle(.plain)
        .contextMenu {
            if isPlaylistShelf, case .collection(let col) = item {
                Button {
                    player.settings.togglePinnedPlaylist(col.browseId)
                } label: {
                    Label(
                        player.settings.isPlaylistPinned(col.browseId) ? "Unpin Playlist" : "Pin Playlist",
                        systemImage: player.settings.isPlaylistPinned(col.browseId) ? "pin.slash" : "pin"
                    )
                }
            }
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

    @ViewBuilder
    private var playlistCreationTiles: some View {
        newPlaylistShelfTile {
            handleNewPlaylistTap()
        }
        importSpotifyShelfTile {
            showImportPlaylist = true
        }
    }

    private func newPlaylistShelfTile(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(colors.surfaceVariant)
                        .frame(width: 140, height: 140)
                        .overlay {
                            if colors.isAmoled {
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(colors.outline, lineWidth: 0.75)
                            }
                        }
                    Image(systemName: "plus")
                        .font(.system(size: 34, weight: .regular))
                        .foregroundStyle(colors.primary)
                }
                Text(ReChordL10n.string("new_playlist", fallback: "New playlist"))
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(colors.onBackground)
                    .lineLimit(1)
                Text(ReChordL10n.string("saved_to_youtube_music", fallback: "Saved to YouTube Music"))
                    .font(.system(size: 12))
                    .foregroundStyle(colors.onSurfaceVariant)
                    .lineLimit(1)
                    .minimumScaleFactor(0.9)
            }
            .frame(width: 140, alignment: .leading)
        }
        .buttonStyle(.plain)
    }

    private func importSpotifyShelfTile(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(colors.surfaceVariant)
                        .frame(width: 140, height: 140)
                        .overlay {
                            if colors.isAmoled {
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(colors.outline, lineWidth: 0.75)
                            }
                        }
                    SpotifyLogoMark(color: colors.onBackground, size: 44)
                }
                Text(ReChordL10n.string("import_spotify", fallback: "Import Spotify"))
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(colors.onBackground)
                    .lineLimit(1)
                Text(ReChordL10n.string("import_spotify_subtitle", fallback: "From a playlist link"))
                    .font(.system(size: 12))
                    .foregroundStyle(colors.onSurfaceVariant)
                    .lineLimit(1)
                    .minimumScaleFactor(0.9)
            }
            .frame(width: 140, alignment: .leading)
        }
        .buttonStyle(.plain)
    }

    private func artworkPlaceholder(circular: Bool) -> some View {
        ZStack {
            colors.surfaceVariant
            Image(systemName: circular ? "person.fill" : "music.note")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(colors.onSurfaceVariant.opacity(0.6))
        }
    }

    private var libraryLoadingSkeleton: some View {
        VStack(alignment: .leading, spacing: 24) {
            ForEach(0..<2, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 12) {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(colors.surfaceVariant)
                        .frame(width: 110, height: 20)
                        .padding(.horizontal, 16)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 14) {
                            ForEach(0..<3, id: \.self) { _ in
                                VStack(alignment: .leading, spacing: 8) {
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(colors.surfaceVariant)
                                        .frame(width: 140, height: 140)
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .fill(colors.surfaceVariant)
                                        .frame(width: 104, height: 12)
                                }
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }
            }
        }
        .redacted(reason: .placeholder)
    }
}

private struct OnDeviceCollection: Identifiable, Hashable {
    let id: String
    let title: String
    let subtitle: String
    let artworkSong: Song?
    let songs: [Song]
    let importedPlaylistId: String?
}

// MARK: - On Device Collection Detail & Show All Grid

private struct OnDeviceCollectionDetailView: View {
    let collection: OnDeviceCollection
    let player: ReChordPlayerEngine
    let online: OnlineMusicStore

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @State private var infoSong: Song?
    @State private var showDeleteConfirm = false

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    var body: some View {
        List {
            Section {
                VStack(spacing: 14) {
                    SongArtworkView(song: collection.artworkSong, size: 184, cornerRadius: 14)
                        .shadow(color: .black.opacity(0.28), radius: 16, y: 8)
                    VStack(spacing: 4) {
                        Text(collection.title)
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(colors.onBackground)
                            .multilineTextAlignment(.center)
                        Text(collection.subtitle)
                            .font(.system(size: 13.5))
                            .foregroundStyle(colors.onSurfaceVariant)
                    }
                    HStack(spacing: 12) {
                        Button {
                            player.playCollection(collection.songs, startIndex: 0, shuffle: false)
                        } label: {
                            Label("Play", systemImage: "play.fill")
                        }
                        .buttonStyle(ReChordActionButtonStyle(prominent: true))

                        Button {
                            player.playCollection(collection.songs, startIndex: 0, shuffle: true)
                        } label: {
                            Label("Shuffle", systemImage: "shuffle")
                        }
                        .buttonStyle(ReChordActionButtonStyle(prominent: false))
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }
            .listRowBackground(Color.clear)

            Section("\(collection.songs.count) tracks") {
                ForEach(Array(collection.songs.enumerated()), id: \.offset) { index, song in
                    HStack(spacing: 12) {
                        Button {
                            player.playCollection(collection.songs, startIndex: index)
                        } label: {
                            HStack(spacing: 12) {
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
                                Spacer(minLength: 8)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Menu {
                            SongActionsMenuItems(
                                song: song,
                                player: player,
                                online: online,
                                onOpenSongInfo: { infoSong = song }
                            )
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(colors.onSurfaceVariant)
                                .frame(width: 32, height: 32)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .listRowBackground(colors.surfaceVariant)
        }
        .scrollContentBackground(.hidden)
        .background(colors.background.ignoresSafeArea())
        .navigationTitle(collection.title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            if collection.importedPlaylistId != nil {
                ToolbarItem(placement: .primaryAction) {
                    Button(role: .destructive) {
                        showDeleteConfirm = true
                    } label: {
                        Image(systemName: "trash")
                    }
                    .accessibilityLabel(ReChordL10n.string("delete", fallback: "Delete"))
                }
            }
        }
        .confirmationDialog(
            ReChordL10n.string("delete_playlist", fallback: "Delete playlist"),
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            if let importedId = collection.importedPlaylistId {
                Button(ReChordL10n.string("delete", fallback: "Delete"), role: .destructive) {
                    online.importedPlaylists.deletePlaylist(id: importedId)
                    dismiss()
                }
            }
            Button(ReChordL10n.string("cancel", fallback: "Cancel"), role: .cancel) {}
        } message: {
            Text(collection.title)
        }
        .sheet(item: $infoSong) { song in
            SongInfoSheet(song: song)
        }
    }
}

private struct OnDeviceAllCollectionsView: View {
    let collections: [OnDeviceCollection]
    let player: ReChordPlayerEngine
    let online: OnlineMusicStore

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @State private var query = ""
    @State private var selectedCollection: OnDeviceCollection?

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private var liveCollections: [OnDeviceCollection] {
        let validImportedIds = Set(online.importedPlaylists.playlists.map(\.id))
        return collections.filter { col in
            guard let importedId = col.importedPlaylistId else { return true }
            return validImportedIds.contains(importedId)
        }
    }

    private var filtered: [OnDeviceCollection] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return liveCollections }
        return liveCollections.filter {
            $0.title.localizedCaseInsensitiveContains(trimmed)
                || $0.subtitle.localizedCaseInsensitiveContains(trimmed)
        }
    }

    private let columns = [
        GridItem(.adaptive(minimum: 156, maximum: 220), spacing: 14)
    ]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 18) {
                ForEach(filtered) { col in
                    Button {
                        selectedCollection = col
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            GeometryReader { geo in
                                SongArtworkView(song: col.artworkSong, size: geo.size.width, cornerRadius: 10)
                            }
                            .aspectRatio(1, contentMode: .fit)

                            Text(col.title)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(colors.onBackground)
                                .lineLimit(1)
                            Text(col.subtitle)
                                .font(.system(size: 12.5))
                                .foregroundStyle(colors.onSurfaceVariant)
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(16)
        }
        .background(colors.background.ignoresSafeArea())
        .searchable(text: $query, prompt: "Search On device")
        .navigationTitle(ReChordL10n.string("on_device", fallback: "On device"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .navigationDestination(item: $selectedCollection) { col in
            OnDeviceCollectionDetailView(collection: col, player: player, online: online)
        }
    }
}

// MARK: - Responsive Library Shelf Grid ("Show all" — Android LibraryGridPage Parity)

private struct LibraryShelfGridView: View {
    let shelf: BrowseShelf
    let player: ReChordPlayerEngine
    let online: OnlineMusicStore
    let onOpenSettings: () -> Void
    let onOpenAccountMenu: (() -> Void)?
    let onSwipeProfile: ((Bool) -> Bool)?
    let onNewPlaylist: (() -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @State private var query = ""
    @State private var sortOption = LibrarySortOption(field: .dateAdded, direction: .descending)
    @State private var selectedCollection: BrowseCollection?
    @State private var infoSong: Song?

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private var isCircular: Bool {
        shelf.id == "FEmusic_library_corpus_track_artists" || shelf.id == "FEmusic_library_corpus_artists"
    }

    private var isPlaylistShelf: Bool {
        shelf.id == "FEmusic_liked_playlists"
    }

    private var sortScope: LibrarySortScope {
        switch shelf.id {
        case "FEmusic_library_corpus_track_artists": return .artists
        case "FEmusic_library_corpus_artists": return .subscriptions
        case "FEmusic_liked_albums": return .albums
        case "FEmusic_liked_videos": return .songs
        default: return .collection
        }
    }

    private var activeShelf: BrowseShelf {
        online.libraryShelves.first(where: { $0.id == shelf.id }) ?? shelf
    }

    private var availableSortFields: [LibrarySortField] {
        var fields: [LibrarySortField] = [.dateAdded, .title]
        let subtitles = Set(activeShelf.items.map { $0.subtitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty })
        if !isCircular && subtitles.count >= 2 {
            fields.append(.artist)
        }
        return fields
    }

    private var filteredItems: [BrowseItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var list = activeShelf.items
        if !trimmed.isEmpty {
            list = list.filter {
                $0.title.localizedCaseInsensitiveContains(trimmed)
                    || $0.subtitle.localizedCaseInsensitiveContains(trimmed)
            }
        }
        let ignoreArticles = player.settings.localIgnoreArticles
        switch sortOption.field {
        case .dateAdded:
            if sortOption.direction == .ascending {
                list = Array(list.reversed())
            }
        case .artist:
            list.sort { lhs, rhs in
                let lKey = LibrarySortEngine.sortKey(lhs.subtitle.isEmpty ? lhs.title : lhs.subtitle, ignoreArticles: ignoreArticles)
                let rKey = LibrarySortEngine.sortKey(rhs.subtitle.isEmpty ? rhs.title : rhs.subtitle, ignoreArticles: ignoreArticles)
                let cmp = lKey.localizedCaseInsensitiveCompare(rKey)
                return sortOption.direction == .ascending ? cmp == .orderedAscending : cmp == .orderedDescending
            }
        default:
            list.sort { lhs, rhs in
                let lKey = LibrarySortEngine.sortKey(lhs.title, ignoreArticles: ignoreArticles)
                let rKey = LibrarySortEngine.sortKey(rhs.title, ignoreArticles: ignoreArticles)
                let cmp = lKey.localizedCaseInsensitiveCompare(rKey)
                return sortOption.direction == .ascending ? cmp == .orderedAscending : cmp == .orderedDescending
            }
        }

        if isPlaylistShelf {
            let pinned = player.settings.pinnedPlaylistIds
            if !pinned.isEmpty {
                list.sort { lhs, rhs in
                    let lId: String = {
                        if case .collection(let c) = lhs { return c.browseId }
                        return lhs.id
                    }()
                    let rId: String = {
                        if case .collection(let c) = rhs { return c.browseId }
                        return rhs.id
                    }()
                    let lIdx = pinned.firstIndex(of: lId)
                    let rIdx = pinned.firstIndex(of: rId)
                    switch (lIdx, rIdx) {
                    case let (a?, b?): return a < b
                    case (_?, nil): return true
                    case (nil, _?): return false
                    case (nil, nil): return false
                    }
                }
            }
        }
        return list
    }

    private var filteredSongs: [Song] {
        filteredItems.compactMap { item in
            if case .song(let song) = item { return song }
            return nil
        }
    }

    private let columns = [
        GridItem(.adaptive(minimum: 156, maximum: 220), spacing: 14)
    ]

    var body: some View {
        let items = filteredItems
        let allSongs = filteredSongs

        ScrollView {
            LazyVGrid(columns: columns, spacing: 18) {
                if let onNewPlaylist,
                   query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button(action: onNewPlaylist) {
                        VStack(alignment: .leading, spacing: 6) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(colors.surfaceVariant)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .stroke(colors.outline, lineWidth: colors.isAmoled ? 0.75 : 0.5)
                                    )
                                Image(systemName: "plus")
                                    .font(.system(size: 36, weight: .regular))
                                    .foregroundStyle(colors.primary)
                            }
                            .aspectRatio(1, contentMode: .fit)

                            Text(ReChordL10n.string("new_playlist", fallback: "New playlist"))
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(colors.onBackground)
                                .lineLimit(1)

                            Text(ReChordL10n.string("saved_to_youtube_music", fallback: "Saved to YouTube Music"))
                                .font(.system(size: 12.5))
                                .foregroundStyle(colors.onSurfaceVariant)
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                }

                ForEach(items) { item in
                    let isPinned: Bool = {
                        if isPlaylistShelf, case .collection(let c) = item {
                            return player.settings.isPlaylistPinned(c.browseId)
                        }
                        return false
                    }()

                    Button {
                        switch item {
                        case .collection(let col):
                            selectedCollection = col
                        case .song(let song):
                            if let idx = allSongs.firstIndex(where: { $0.id == song.id }) {
                                player.playCollection(allSongs, startIndex: idx)
                            } else {
                                player.playCollection([song], startIndex: 0)
                            }
                        }
                    } label: {
                        VStack(alignment: isCircular ? .center : .leading, spacing: 6) {
                            GeometryReader { geo in
                                let side = geo.size.width
                                ZStack(alignment: .topTrailing) {
                                    SongArtworkView(
                                        remoteURL: item.thumbnailURL,
                                        size: side,
                                        cornerRadius: isCircular ? side * 0.5 : 10,
                                        placeholderSymbol: isCircular ? "person.fill" : "music.note",
                                        showBorder: false
                                    )
                                    .clipShape(
                                        isCircular
                                            ? AnyShape(Circle())
                                            : AnyShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    )
                                    .overlay {
                                        if isCircular {
                                            Circle().stroke(colors.outline, lineWidth: 0.5)
                                        } else if colors.isAmoled {
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .stroke(colors.outline, lineWidth: 0.5)
                                        }
                                    }

                                    if isPinned {
                                        Image(systemName: "pin.fill")
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(.white)
                                            .padding(6)
                                            .background(.black.opacity(0.65), in: Circle())
                                            .padding(6)
                                    }
                                }
                            }
                            .aspectRatio(1, contentMode: .fit)

                            Text(item.title)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(colors.onBackground)
                                .lineLimit(1)
                                .multilineTextAlignment(isCircular ? .center : .leading)

                            if !isCircular, !item.subtitle.isEmpty {
                                Text(item.subtitle)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(colors.onSurfaceVariant)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        if isPlaylistShelf, case .collection(let col) = item {
                            Button {
                                player.settings.togglePinnedPlaylist(col.browseId)
                            } label: {
                                Label(
                                    player.settings.isPlaylistPinned(col.browseId) ? "Unpin Playlist" : "Pin Playlist",
                                    systemImage: player.settings.isPlaylistPinned(col.browseId) ? "pin.slash" : "pin"
                                )
                            }
                        }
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
            .padding(16)
        }
        .background(colors.background.ignoresSafeArea())
        .searchable(text: $query, prompt: "Search \(shelf.title)")
        .navigationTitle(shelf.title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                LibrarySortMenuButton(
                    scope: sortScope,
                    availableFields: availableSortFields,
                    selection: $sortOption,
                    colors: colors
                )

                TopBarSettingsButton(
                    isSignedIn: online.isSignedInToYouTube,
                    avatarURL: online.activeAvatarURL,
                    colors: colors,
                    onSwipeProfile: onSwipeProfile,
                    action: onOpenAccountMenu ?? onOpenSettings
                )
            }
        }
        .navigationDestination(item: $selectedCollection) { col in
            if col.browseId == "VLLM" || col.browseId == "VL_LM" {
                LikedSongsDetailView(player: player, online: online)
            } else {
                BrowseCollectionDetailView(collection: col, player: player, online: online)
            }
        }
        .sheet(item: $infoSong) { song in
            SongInfoSheet(song: song)
        }
    }

    private var gridPlaceholder: some View {
        ZStack {
            colors.surfaceVariant
            Image(systemName: isCircular ? "person.fill" : "music.note")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(colors.onSurfaceVariant.opacity(0.6))
        }
    }
}

// MARK: - Create YouTube Playlist Sheet (Android NewPlaylistForm Parity)

private struct CreateYouTubePlaylistSheet: View {
    let online: OnlineMusicStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    @State private var title = ""
    @State private var privacy: PlaylistPrivacy = .private
    @State private var isCreating = false
    @State private var errorMessage: String?
    @FocusState private var isNameFocused: Bool

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private var canCreate: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isCreating
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text(ReChordL10n.string("saved_to_youtube_music_account", fallback: "Saved to your YouTube Music account"))
                        .font(.system(size: 13.5))
                        .foregroundStyle(colors.onSurfaceVariant)
                        .padding(.top, 4)

                    HStack(spacing: 8) {
                        TextField(
                            ReChordL10n.string("playlist_name", fallback: "Playlist name"),
                            text: $title
                        )
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(colors.onBackground)
                        .focused($isNameFocused)
                        .submitLabel(.done)
                        .onSubmit {
                            if canCreate {
                                createPlaylist()
                            }
                        }

                        if !title.isEmpty && !isCreating {
                            Button {
                                title = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 16))
                                    .foregroundStyle(colors.onSurfaceVariant.opacity(0.7))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(ReChordL10n.string("clear", fallback: "Clear"))
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(colors.surfaceVariant)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(isNameFocused ? colors.primary : colors.outline, lineWidth: isNameFocused ? 1.2 : 0.5)
                    )

                    VStack(alignment: .leading, spacing: 10) {
                        Text(ReChordL10n.string("who_can_see_it", fallback: "Who can see it").uppercased())
                            .font(.system(size: 11.5, weight: .semibold))
                            .tracking(0.8)
                            .foregroundStyle(colors.onSurfaceVariant)

                        HStack(spacing: 8) {
                            ForEach(PlaylistPrivacy.allCases) { option in
                                let selected = privacy == option
                                Button {
                                    privacy = option
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: option.systemImage)
                                            .font(.system(size: 12.5, weight: .semibold))
                                        Text(ReChordL10n.string(option.localizationKey, fallback: option.fallbackLabel))
                                            .font(.system(size: 13.5, weight: .semibold))
                                            .lineLimit(1)
                                    }
                                    .foregroundStyle(selected ? colors.onPrimary : colors.onBackground)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .padding(.horizontal, 8)
                                    .background(
                                        Capsule()
                                            .fill(selected ? colors.primary : colors.surfaceVariant)
                                    )
                                    .overlay(
                                        Capsule()
                                            .stroke(selected ? Color.clear : colors.outline, lineWidth: 0.5)
                                    )
                                }
                                .buttonStyle(.plain)
                                .disabled(isCreating)
                            }
                        }
                    }

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.system(size: 13))
                            .foregroundStyle(ReChordPalette.accentRed)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
            .background(colors.background.ignoresSafeArea())
            .navigationTitle(ReChordL10n.string("new_playlist", fallback: "New playlist"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .semibold))
                    }
                    .disabled(isCreating)
                    .accessibilityLabel(ReChordL10n.string("close", fallback: "Close"))
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isCreating {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Button {
                            createPlaylist()
                        } label: {
                            Image(systemName: "checkmark")
                                .font(.system(size: 15, weight: .semibold))
                        }
                        .disabled(!canCreate)
                        .accessibilityLabel(ReChordL10n.string("create_playlist", fallback: "Create playlist"))
                    }
                }
            }
            .onAppear {
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(150))
                    isNameFocused = true
                }
            }
        }
        .tint(colors.primary)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func createPlaylist() {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isCreating else { return }
        isCreating = true
        errorMessage = nil
        Task {
            do {
                _ = try await online.createYouTubePlaylist(title: trimmed, privacy: privacy)
                dismiss()
            } catch {
                errorMessage = ReChordL10n.string("playlist_edit_failed", fallback: "Couldn't update playlist")
                isCreating = false
            }
        }
    }
}

// MARK: - Liked Songs Detail View

public struct LikedSongsDetailView: View {
    public let player: ReChordPlayerEngine
    public let online: OnlineMusicStore

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @State private var infoSong: Song?
    @State private var sortedSongs: [Song] = []
    @State private var availableSortFields: [LibrarySortField] = [.dateAdded]

    public init(player: ReChordPlayerEngine, online: OnlineMusicStore) {
        self.player = player
        self.online = online
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private var combinedLikedSongs: [Song] {
        var seen = Set<String>()
        var result: [Song] = []
        let localOnly = player.settings.appMode == .localOnly
        for song in player.settings.likedSongs {
            if localOnly && song.localURL == nil && online.downloads.localSong(for: song.videoId) == nil {
                continue
            }
            if seen.insert(song.videoId).inserted {
                result.append(song)
            }
        }
        if !localOnly {
            for song in online.youtubeLikedSongs where seen.insert(song.videoId).inserted {
                result.append(song)
            }
        }
        return result
    }

    private func recomputeSort() {
        let raw = combinedLikedSongs
        let option = player.settings.likedSongsSort
        availableSortFields = LibrarySortEngine.availableSongFields(for: raw, activeField: option.field)
        sortedSongs = LibrarySortEngine.sortSongs(
            raw,
            by: option,
            ignoreArticles: player.settings.localIgnoreArticles
        )
    }

    public var body: some View {
        let songs = sortedSongs.isEmpty ? combinedLikedSongs : sortedSongs
        let activeSortField = player.settings.likedSongsSort.field
        let indexModel: AlphabetIndexModel = AlphabetIndexModel.supportsQuickJump(for: activeSortField)
            ? AlphabetIndexModel.build(
                from: songs.map { AlphabetIndexModel.label(for: $0, field: activeSortField) },
                ignoreArticles: player.settings.localIgnoreArticles
            )
            : AlphabetIndexModel(sections: [])

        ScrollViewReader { proxy in
            List {
                if combinedLikedSongs.isEmpty {
                    ContentUnavailableView(
                        "No Liked Songs Yet",
                        systemImage: "heart",
                        description: Text("Tap the heart on Now Playing or any track menu to save songs here.")
                    )
                    .listRowBackground(Color.clear)
                } else {
                    Section {
                        HStack(spacing: 12) {
                            Button {
                                player.playCollection(songs, startIndex: 0, shuffle: false)
                            } label: {
                                Label("Play", systemImage: "play.fill")
                            }
                            .buttonStyle(ReChordActionButtonStyle(prominent: true))

                            Button {
                                player.playCollection(songs, startIndex: 0, shuffle: true)
                            } label: {
                                Label("Shuffle", systemImage: "shuffle")
                            }
                            .buttonStyle(ReChordActionButtonStyle(prominent: false))
                        }
                        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 10, trailing: 16))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)

                        ForEach(Array(songs.enumerated()), id: \.offset) { index, song in
                            HStack(spacing: 12) {
                                Button {
                                    player.playCollection(songs, startIndex: index)
                                } label: {
                                    HStack(spacing: 12) {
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
                                    }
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
                            .id(index)
                            .padding(.trailing, indexModel.isEmpty ? 0 : 24)
                            .listRowBackground(colors.background)
                        }

                        if online.likedContinuationToken != nil {
                            HStack {
                                Spacer()
                                if online.isLoadingMoreLikedSongs {
                                    ProgressView()
                                        .tint(colors.primary)
                                } else {
                                    Button {
                                        Task { await online.loadMoreLikedSongs() }
                                    } label: {
                                        Text("Load More")
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(colors.onBackground)
                                            .padding(.horizontal, 20)
                                            .padding(.vertical, 9)
                                            .background(colors.surfaceVariant, in: Capsule())
                                            .overlay(Capsule().stroke(colors.outline, lineWidth: 0.75))
                                    }
                                    .buttonStyle(.plain)
                                }
                                Spacer()
                            }
                            .padding(.vertical, 12)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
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
        .background(colors.background.ignoresSafeArea())
        .refreshable {
            if online.isSignedInToYouTube {
                await online.loadLibrary(force: true)
            }
        }
        .navigationTitle("Liked Songs")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            if !combinedLikedSongs.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    LibrarySortMenuButton(
                        scope: .likedSongs,
                        availableFields: availableSortFields,
                        selection: Binding(
                            get: { player.settings.likedSongsSort },
                            set: { player.settings.likedSongsSort = $0 }
                        ),
                        colors: colors
                    )
                }
            }
        }
        .onAppear { recomputeSort() }
        .onChange(of: player.settings.likedSongs) { _, _ in recomputeSort() }
        .onChange(of: online.youtubeLikedSongs) { _, _ in recomputeSort() }
        .onChange(of: player.settings.likedSongsSort) { _, _ in recomputeSort() }
        .onChange(of: player.settings.localIgnoreArticles) { _, _ in recomputeSort() }
        .sheet(item: $infoSong) { song in
            SongInfoSheet(song: song)
        }
    }
}

// MARK: - Listening History Screen (Android HistoryScreen.kt Parity)

public struct ListeningHistoryView: View {
    public let player: ReChordPlayerEngine
    public let online: OnlineMusicStore
    public let stats: ListeningStatsStore

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @State private var showClearConfirm = false
    @State private var infoSong: Song?

    public init(player: ReChordPlayerEngine, online: OnlineMusicStore, stats: ListeningStatsStore) {
        self.player = player
        self.online = online
        self.stats = stats
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private var isLocalOnly: Bool {
        player.settings.appMode == .localOnly
    }

    private var visibleEntries: [(entry: RecentPlayItem, playableSong: Song)] {
        if !isLocalOnly {
            return stats.recentPlays.map { ($0, $0.song) }
        }
        return stats.recentPlays.compactMap { entry in
            if entry.song.localURL?.isFileURL == true {
                return (entry, entry.song)
            }
            if let downloaded = online.downloads.localSong(for: entry.song.videoId) {
                return (entry, downloaded)
            }
            return nil
        }
    }

    public var body: some View {
        let items = visibleEntries
        List {
            if items.isEmpty {
                ContentUnavailableView(
                    "No Listening History",
                    systemImage: "clock.arrow.circlepath",
                    description: Text(
                        isLocalOnly
                            ? "Local and downloaded tracks you play appear here automatically."
                            : "Tracks you play across Online and Local sources appear here automatically."
                    )
                )
                .listRowBackground(Color.clear)
            } else {
                ForEach(Array(items.enumerated()), id: \.element.entry.id) { index, item in
                    let entry = item.entry
                    let song = item.playableSong
                    HStack(spacing: 12) {
                        Button {
                            player.playCollection(items.map(\.playableSong), startIndex: index)
                        } label: {
                            HStack(spacing: 12) {
                                SongArtworkView(song: song, size: 46, cornerRadius: 8)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(song.title)
                                        .font(.system(size: 15, weight: .medium))
                                        .foregroundStyle(colors.onBackground)
                                        .lineLimit(1)
                                    HStack(spacing: 6) {
                                        Text(song.artist)
                                            .font(.system(size: 13))
                                            .foregroundStyle(colors.onSurfaceVariant)
                                            .lineLimit(1)
                                        Text("·")
                                            .foregroundStyle(colors.onSurfaceVariant.opacity(0.6))
                                        Text(entry.playedAt, style: .relative)
                                            .font(.system(size: 12))
                                            .foregroundStyle(colors.onSurfaceVariant.opacity(0.8))
                                            .lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 4)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        SongRowOverflowButton(
                            song: song,
                            player: player,
                            online: online,
                            colors: colors,
                            onRemoveFromHistory: { stats.removeRecentPlay(id: entry.id) },
                            onOpenSongInfo: { infoSong = song }
                        )
                    }
                    .listRowBackground(colors.background)
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            stats.removeRecentPlay(id: entry.id)
                        } label: {
                            Label("Remove", systemImage: "trash")
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(colors.background.ignoresSafeArea())
        .navigationTitle("History")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            if !stats.recentPlays.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    Button("Clear") {
                        showClearConfirm = true
                    }
                    .foregroundStyle(ReChordPalette.accentRed)
                }
            }
        }
        .confirmationDialog("Clear Listening History?", isPresented: $showClearConfirm, titleVisibility: .visible) {
            Button("Clear History", role: .destructive) {
                stats.clearHistory()
            }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(item: $infoSong) { song in
            SongInfoSheet(song: song)
        }
    }
}
