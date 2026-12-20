// ReChordUI — Home screen (Android HomeScreen.kt + Apple Music layout grammar).
// Monochrome palette, cached high-res album art, top-right Settings button, and universal SongActionsMenu.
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
    public let onOpenSettings: (() -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    @State private var showSignIn = false
    @State private var selectedCollection: BrowseCollection?
    @State private var infoSong: Song?
    @State private var loadingRadioId: String?

    private struct HomeRadioStation: Identifiable, Hashable {
        let id: String
        let title: String
        let subtitle: String
        let query: String
        let symbol: String
    }

    private var radioStations: [HomeRadioStation] {
        var list: [HomeRadioStation] = []
        if let seed = player.currentSong ?? player.settings.likedSongs.first {
            list.append(HomeRadioStation(
                id: "personal-mix",
                title: "My Mix Radio",
                subtitle: "Inspired by \(seed.artist)",
                query: "\(seed.artist) \(seed.title)",
                symbol: "waveform"
            ))
        }
        list.append(contentsOf: [
            HomeRadioStation(
                id: "discover",
                title: "Discover Radio",
                subtitle: "Fresh picks & essentials",
                query: "indie electronic chill mix",
                symbol: "dot.radiowaves.left.and.right"
            ),
            HomeRadioStation(
                id: "chill",
                title: "Chill & Ambient",
                subtitle: "Relaxed late-night listening",
                query: "ambient chill instrumental",
                symbol: "moon.stars"
            ),
            HomeRadioStation(
                id: "acoustic",
                title: "Acoustic Sessions",
                subtitle: "Unplugged & live studio cuts",
                query: "acoustic sessions live",
                symbol: "guitars"
            ),
            HomeRadioStation(
                id: "focus",
                title: "Deep Focus",
                subtitle: "Lo-fi & steady instrumental flow",
                query: "lofi study beats instrumental",
                symbol: "headphones"
            ),
            HomeRadioStation(
                id: "energy",
                title: "High Energy",
                subtitle: "Upbeat tracks & driving tempo",
                query: "upbeat workout electronic hits",
                symbol: "bolt.fill"
            ),
        ])
        return list
    }

    public init(
        player: ReChordPlayerEngine,
        library: LocalLibraryStore,
        online: OnlineMusicStore,
        onOpenSettings: (() -> Void)? = nil
    ) {
        self.player = player
        self.library = library
        self.online = online
        self.onOpenSettings = onOpenSettings
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 26) {
                    accountStatusBanner

                    if !library.snapshot.albums.isEmpty {
                        localAlbumsShelf
                    }

                    if online.isLoadingHome && online.homeShelves.isEmpty {
                        HStack {
                            Spacer()
                            ProgressView("Loading shelves…")
                                .tint(colors.primary)
                                .padding(.vertical, 36)
                            Spacer()
                        }
                    } else if let err = online.lastHomeError, online.homeShelves.isEmpty {
                        ContentUnavailableView {
                            Label("Offline Mode", systemImage: "wifi.slash")
                        } description: {
                            Text(err)
                        } actions: {
                            Button("Retry") {
                                Task { await online.refreshHome() }
                            }
                            .buttonStyle(ReChordActionButtonStyle(prominent: true))
                            .frame(maxWidth: 160)
                        }
                    } else {
                        ForEach(visibleShelves(online.homeShelves)) { shelf in
                            browseShelfSection(shelf)
                        }

                        if !online.exploreShelves.isEmpty {
                            VStack(alignment: .leading, spacing: 18) {
                                Text("Explore")
                                    .font(.system(size: 22, weight: .bold))
                                    .foregroundStyle(colors.onBackground)
                                    .padding(.horizontal, 16)
                                    .padding(.top, 6)

                                ForEach(visibleShelves(online.exploreShelves)) { shelf in
                                    browseShelfSection(shelf)
                                }
                            }
                        }
                    }

                    if player.settings.showHomeRadio {
                        radioSection
                    }
                }
                .padding(.vertical, 12)
            }
            .background(colors.background.ignoresSafeArea())
            .navigationTitle("Home")
            .refreshable {
                async let h: Void = online.refreshHome()
                async let e: Void = online.refreshExplore()
                _ = await (h, e)
            }
            .task {
                if online.homeShelves.isEmpty {
                    await online.refreshHome()
                }
                if online.exploreShelves.isEmpty {
                    await online.refreshExplore()
                }
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    if let onOpenSettings {
                        TopBarSettingsButton(
                            isSignedIn: online.isSignedInToYouTube,
                            colors: colors,
                            action: onOpenSettings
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
            .sheet(item: $infoSong) { song in
                SongInfoSheet(song: song)
            }
            .navigationDestination(item: $selectedCollection) { collection in
                BrowseCollectionDetailView(collection: collection, player: player, online: online)
            }
        }
        .tint(colors.primary)
    }

    @ViewBuilder
    private var accountStatusBanner: some View {
        if !online.isSignedInToYouTube {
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
            Text(shelf.title)
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(colors.onBackground)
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

    private func visibleShelves(_ shelves: [BrowseShelf]) -> [BrowseShelf] {
        guard player.settings.hideHomeVideos else { return shelves }
        return shelves.filter { !$0.title.localizedCaseInsensitiveContains("video") }
    }

    private var radioSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Radio")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(colors.onBackground)
                Spacer()
                Button {
                    player.settings.showHomeRadio = false
                } label: {
                    Text("Hide")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(colors.onSurfaceVariant)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(radioStations) { station in
                        Button {
                            startRadioStation(station)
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
                            .frame(width: 172, height: 118, alignment: .topLeading)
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
                        .buttonStyle(.plain)
                        .disabled(loadingRadioId != nil)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private func startRadioStation(_ station: HomeRadioStation) {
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

/// Detail screen for a YouTube Music Album, Playlist, or Artist collection (Apple Music / ReChord grammar).
struct BrowseCollectionDetailView: View {
    let collection: BrowseCollection
    let player: ReChordPlayerEngine
    let online: OnlineMusicStore

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    @State private var songs: [Song] = []
    @State private var sortedSongs: [Song] = []
    @State private var sortOption = LibrarySortOption(field: .title, direction: .ascending)
    @State private var availableSortFields: [LibrarySortField] = [.title]
    @State private var userAppliedSort = false
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var infoSong: Song?

    private var displayedSongs: [Song] {
        userAppliedSort ? sortedSongs : songs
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
        List {
            // Centered Apple Music collection header
            Section {
                VStack(spacing: 14) {
                    SongArtworkView(
                        remoteURL: collection.thumbnailURL,
                        size: 210,
                        cornerRadius: collection.kind == .artist ? 105 : 12,
                        placeholderSymbol: collection.kind == .artist ? "person.fill" : "music.note.list"
                    )
                    .shadow(color: .black.opacity(0.28), radius: 16, y: 8)

                    VStack(spacing: 4) {
                        Text(collection.title)
                            .font(.system(size: 22, weight: .bold))
                            .foregroundStyle(colors.onBackground)
                            .multilineTextAlignment(.center)
                        if !collection.subtitle.isEmpty {
                            Text(collection.subtitle)
                                .font(.system(size: 15))
                                .foregroundStyle(colors.onSurfaceVariant)
                                .multilineTextAlignment(.center)
                        }
                    }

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
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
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
                ForEach(Array(displayedSongs.enumerated()), id: \.element.id) { index, song in
                    HStack(spacing: 10) {
                        Button {
                            player.playCollection(displayedSongs, startIndex: index)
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
                                Text(song.formattedDuration)
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(colors.onSurfaceVariant)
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
                    .listRowBackground(colors.background)
                    .contextMenu {
                        SongActionsMenuItems(
                            song: song,
                            player: player,
                            online: online,
                            onOpenSongInfo: { infoSong = song }
                        )
                    }
                    .swipeActions(edge: .trailing) {
                        Button {
                            Task { try? await online.downloadTrack(song) }
                        } label: {
                            Label("Download", systemImage: "arrow.down.circle")
                        }
                        .tint(Color(white: 0.32))
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(colors.background.ignoresSafeArea())
        .navigationTitle(collection.title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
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
        }
        .sheet(item: $infoSong) { song in
            SongInfoSheet(song: song)
        }
        .task {
            isLoading = true
            defer { isLoading = false }
            do {
                let page = try await online.browseCollection(browseId: collection.browseId)
                songs = page.shelves.flatMap { shelf in
                    shelf.items.compactMap { item -> Song? in
                        if case .song(let s) = item { return s }
                        return nil
                    }
                }
                recomputeSort()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
