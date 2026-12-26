// BrowseCollectionDetailView — Online album, playlist & artist detail page.
import ReChordAudio
import ReChordCore
import ReChordSkinMath
import ReChordLibrary
import ReChordNetwork
import ReChordDesignSystem
import SwiftUI

/// Detail screen for a YouTube Music Album, Playlist, or Artist collection (Apple Music / ReChord grammar).
public struct BrowseCollectionDetailView: View {
    public let collection: BrowseCollection
    public let player: ReChordPlayerEngine
    public let online: OnlineMusicStore

    public init(
        collection: BrowseCollection,
        player: ReChordPlayerEngine,
        online: OnlineMusicStore
    ) {
        self.collection = collection
        self.player = player
        self.online = online
    }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    @State var songs: [Song] = []
    @State var sortedSongs: [Song] = []
    @State private var collectionShelves: [BrowseShelf] = []
    @State private var artistPage: BrowsePage?
    @State private var isSubscribedState: Bool?
    @State private var isUpdatingSubscription = false
    @State private var hasUserToggledSubscription = false
    @State private var selectedArtistShelfForAll: BrowseShelf?
    @State private var resolvedHeaderThumbnailURL: URL?
    @State private var showArtistAllSongs = false
    @State private var nestedCollection: BrowseCollection?
    @State private var sortOption = LibrarySortOption(field: .title, direction: .ascending)
    @State private var availableSortFields: [LibrarySortField] = [.title]
    @State var userAppliedSort = false
    @State var isLoading = true
    @State var errorMessage: String?
    @State private var infoSong: Song?
    @State private var playlistTitleOverride: String?
    @State private var pageIsOwnedPlaylist: Bool?
    @State var continuationToken: String?
    @State var seenContinuationTokens: Set<String> = []
    @State var isLoadingMoreSongs = false
    @State var reorderGeneration: Int = 0
    @State private var showRenameAlert = false
    @State private var renameDraft = ""
    @State private var showDeleteConfirm = false
    @State private var showChangeCover = false
    @State var statusBanner: String?
    @State var isSelecting = false
    @State var selectedSongKeys: Set<String> = []
    @State var bulkPlaylistSongs: [Song]?
    @State var showBulkRemoveConfirm = false
    @State var searchText = ""
    #if os(iOS)
    @State private var editMode: EditMode = .inactive
    #endif
    @Environment(\.dismiss) private var dismiss

    var effectiveTitle: String {
        playlistTitleOverride ?? collection.title
    }

    /// True only when YouTube Music's browse response confirms this playlist is owned/editable by
    /// the signed-in account (fail-closed for third-party/saved playlists and auto-playlists).
    var isEditableOnlinePlaylist: Bool {
        guard collection.kind == .playlist, online.isSignedInToYouTube else { return false }
        let canonical = InnerTubeClient.canonicalPlaylistId(collection.browseId)
        guard !canonical.isEmpty,
              collection.browseId != "VLLM",
              collection.browseId != "VL_LM",
              collection.browseId != "VLSE",
              canonical != "LM",
              canonical != "SE" else {
            return false
        }
        return pageIsOwnedPlaylist == true
    }

    var baseSongs: [Song] {
        userAppliedSort ? sortedSongs : songs
    }

    var trimmedSearchQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var displayedSongs: [Song] {
        let query = trimmedSearchQuery
        guard !query.isEmpty else { return baseSongs }
        return baseSongs.filter { song in
            song.title.localizedCaseInsensitiveContains(query)
                || song.artist.localizedCaseInsensitiveContains(query)
                || (song.albumName?.localizedCaseInsensitiveContains(query) ?? false)
        }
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

    func selectionKey(for song: Song) -> String {
        song.setVideoId ?? song.id
    }

    var selectedSongs: [Song] {
        displayedSongs.filter { selectedSongKeys.contains(selectionKey(for: $0)) }
    }

    func enterSelection(with song: Song) {
        #if os(iOS)
        editMode = .inactive
        #endif
        isSelecting = true
        selectedSongKeys = [selectionKey(for: song)]
    }

    func exitSelection() {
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

    func recomputeSort() {
        availableSortFields = LibrarySortEngine.availableSongFields(for: songs, activeField: sortOption.field)
        sortedSongs = LibrarySortEngine.sortSongs(
            songs,
            by: sortOption,
            ignoreArticles: player.settings.localIgnoreArticles
        )
    }

    public var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        let indexModel = alphabetIndexModel
        collectionContentView(colors: colors, indexModel: indexModel)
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
            .searchable(
                text: $searchText,
                prompt: Text(ReChordL10n.string("search_songs_placeholder", fallback: "Filter songs"))
            )
            .toolbar {
                collectionToolbarContent(colors: colors)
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
            .navigationDestination(item: $selectedArtistShelfForAll) { shelf in
                ArtistShelfAllItemsView(
                    shelf: shelf,
                    artistTitle: effectiveTitle,
                    player: player,
                    online: online
                )
            }
            .navigationDestination(isPresented: $showArtistAllSongs) {
                ArtistAllSongsView(
                    artistBrowseId: collection.browseId,
                    artistTitle: effectiveTitle,
                    initialSongs: songs,
                    shelves: collectionShelves,
                    moreSongsBrowseId: artistPage?.moreSongsBrowseId,
                    player: player,
                    online: online
                )
            }
            .sheet(isPresented: $showChangeCover) {
                SquareCropSheet(playlistTitle: effectiveTitle) { jpegData in
                    do {
                        let freshURL = try await online.uploadOnlinePlaylistCover(
                            playlistId: collection.browseId,
                            jpegData: jpegData
                        )
                        if let freshURL {
                            resolvedHeaderThumbnailURL = freshURL
                        }
                        statusBanner = ReChordL10n.string("cover_updated", fallback: "Cover updated")
                    } catch {
                        throw InnerTubeError.unplayable(Self.friendlyPlaylistErrorMessage(for: error))
                    }
                }
            }
            .alert(ReChordL10n.string("rename_playlist", fallback: "Rename playlist"), isPresented: $showRenameAlert) {
                TextField(
                    ReChordL10n.string("playlist_title_placeholder", fallback: "Playlist title"),
                    text: $renameDraft
                )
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
                            statusBanner = ReChordL10n.string("playlist_renamed", fallback: "Renamed playlist")
                        } catch {
                            errorMessage = Self.friendlyPlaylistErrorMessage(for: error)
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
                            errorMessage = Self.friendlyPlaylistErrorMessage(for: error)
                        }
                    }
                }
                Button(ReChordL10n.string("cancel", fallback: "Cancel"), role: .cancel) {}
            } message: {
                Text(
                    ReChordL10n.format(
                        "delete_playlist_confirm_message",
                        fallback: "Delete \"%@\" from YouTube Music? This cannot be undone.",
                        effectiveTitle
                    )
                )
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
                await loadCollectionPage()
            }
    }

    @ViewBuilder
    private func collectionContentView(colors: ReChordColors, indexModel: AlphabetIndexModel) -> some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                List {
                    heroHeaderSection(colors: colors)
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
                        if collection.kind == .artist,
                           trimmedSearchQuery.isEmpty,
                           let featured = artistPage?.topRelease {
                            Section {
                                ArtistFeaturedAlbumCard(release: featured, colors: colors) {
                                    nestedCollection = featured
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 6)
                                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 8, trailing: 0))
                                .listRowBackground(colors.background)
                                .listRowSeparator(.hidden)
                            }
                        }
                        songsListSection(colors: colors, indexModelEmpty: indexModel.isEmpty)
                        nestedCollectionShelves(colors: colors)
                        if collection.kind == .artist, trimmedSearchQuery.isEmpty {
                            ArtistAboutSectionView(
                                description: artistPage?.description,
                                subscriberCountText: artistPage?.subscriberCountText,
                                monthlyListenerCount: artistPage?.monthlyListenerCount,
                                colors: colors
                            )
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                #if os(iOS)
                .environment(\.editMode, $editMode)
                #endif
                .overlay(alignment: .trailing) {
                    AlphabetQuickJumpRail(
                        model: indexModel,
                        colors: colors,
                        hapticsEnabled: player.settings.hapticFeedback
                    ) { section in
                        let entries = displayedSongEntries
                        if entries.indices.contains(section.firstItemIndex) {
                            proxy.scrollTo(entries[section.firstItemIndex].id, anchor: .top)
                        }
                    }
                }
            }

            if isSelecting && !displayedSongs.isEmpty {
                collectionSelectionBar(colors: colors)
            }
        }
    }

    @ViewBuilder
    private func heroHeaderSection(colors: ReChordColors) -> some View {
        let fallbackArtistSubtitle = collection.kind == .artist
            ? (artistPage?.monthlyListenerCount ?? artistPage?.subscriberCountText ?? "")
            : ""
        let headerSubtitle = effectiveHeaderSubtitle.isEmpty ? fallbackArtistSubtitle : effectiveHeaderSubtitle
        let artistChannelId: String? = {
            guard collection.kind == .artist else { return nil }
            let raw = artistPage?.subscriptionChannelId ?? collection.browseId
            return raw.hasPrefix("UC") ? raw : nil
        }()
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
                if !headerSubtitle.isEmpty {
                    Text(headerSubtitle)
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
                VStack(spacing: 10) {
                    HStack(spacing: 12) {
                        Button {
                            player.playCollection(displayedSongs, startIndex: 0)
                        } label: {
                            Label(ReChordL10n.string("play", fallback: "Play"), systemImage: "play.fill")
                        }
                        .buttonStyle(ReChordActionButtonStyle(prominent: true))
                        .disabled(displayedSongs.isEmpty)

                        Button {
                            player.playCollection(displayedSongs, startIndex: 0, shuffle: true)
                        } label: {
                            Label(ReChordL10n.string("shuffle", fallback: "Shuffle"), systemImage: "shuffle")
                        }
                        .buttonStyle(ReChordActionButtonStyle(prominent: false))
                        .disabled(displayedSongs.isEmpty)
                    }

                    if let channelId = artistChannelId,
                       online.isSignedInToYouTube,
                       artistPage != nil {
                        let subscribed = isSubscribedState ?? false
                        Button {
                            toggleArtistSubscription(channelId: channelId)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: subscribed ? "checkmark" : "plus")
                                    .font(.system(size: 13, weight: .semibold))
                                Text(
                                    subscribed
                                        ? ReChordL10n.string("subscribed", fallback: "Subscribed")
                                        : ReChordL10n.string("subscribe", fallback: "Subscribe")
                                )
                                .font(.system(size: 14, weight: .semibold))
                            }
                            .foregroundStyle(subscribed ? colors.onBackground : colors.onPrimary)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 8)
                            .background(
                                Capsule().fill(subscribed ? colors.surfaceVariant : colors.primary)
                            )
                            .overlay {
                                if subscribed {
                                    Capsule().stroke(colors.outline, lineWidth: 0.75)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(isUpdatingSubscription)
                        .opacity(isUpdatingSubscription ? 0.65 : 1.0)
                    }
                }
            }
            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 8, trailing: 0))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
    }

    private func toggleArtistSubscription(channelId: String) {
        guard !isUpdatingSubscription else { return }
        let previous = isSubscribedState ?? false
        let target = !previous
        hasUserToggledSubscription = true
        isSubscribedState = target
        isUpdatingSubscription = true
        Task { @MainActor in
            defer { isUpdatingSubscription = false }
            do {
                try await online.setSubscribed(channelId: channelId, subscribed: target)
            } catch {
                isSubscribedState = previous
                statusBanner = error.localizedDescription
            }
        }
    }

    @ToolbarContentBuilder
    private func collectionToolbarContent(colors: ReChordColors) -> some ToolbarContent {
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
            #if os(iOS)
            if editMode.isEditing {
                ToolbarItem(placement: .confirmationAction) {
                    Button(ReChordL10n.string("done", fallback: "Done")) {
                        withAnimation { editMode = .inactive }
                    }
                }
            }
            #endif
            if songs.count > 1 {
                ToolbarItem(placement: .primaryAction) {
                    LibrarySortMenuButton(
                        scope: .collection,
                        availableFields: availableSortFields,
                        selection: Binding(
                            get: { sortOption },
                            set: { newValue in
                                #if os(iOS)
                                editMode = .inactive
                                #endif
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
                        if canReorderPlaylist {
                            #if os(iOS)
                            Button {
                                withAnimation {
                                    editMode = editMode.isEditing ? .inactive : .active
                                }
                            } label: {
                                Label(
                                    editMode.isEditing
                                        ? ReChordL10n.string("done_reordering", fallback: "Done reordering")
                                        : ReChordL10n.string("reorder_songs", fallback: "Reorder songs"),
                                    systemImage: "arrow.up.arrow.down"
                                )
                            }
                            #endif
                        }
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

    private func loadCollectionPage() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let page: BrowsePage
            if collection.kind == .artist {
                page = try await online.browseArtistPage(browseId: collection.browseId)
                artistPage = page
                if !isUpdatingSubscription && !hasUserToggledSubscription {
                    isSubscribedState = page.isSubscribed
                }
            } else {
                page = try await online.browseCollection(browseId: collection.browseId)
                artistPage = nil
            }
            pageIsOwnedPlaylist = page.isOwnedPlaylist
            if collection.kind == .playlist {
                online.recordPlaylistOwnership(playlistId: collection.browseId, isOwned: page.isOwnedPlaylist)
            }
            continuationToken = page.continuationToken
            seenContinuationTokens.removeAll()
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
            if collection.kind == .artist {
                // Artist Top Songs are strictly non-video; ordered carousels (including Videos & Live performances)
                // live in `collectionShelves` so videos stay isolated in their dedicated video shelves.
                songs = page.topSongs.filter { !$0.isVideo }
                collectionShelves = page.shelves
            } else {
                let rawSongs = page.shelves.flatMap { shelf in
                    shelf.items.compactMap { item -> Song? in
                        if case .song(let s) = item { return s }
                        return nil
                    }
                }
                songs = collection.kind == .album ? rawSongs.filter { !$0.isVideo } : rawSongs
                collectionShelves = page.shelves.compactMap { shelf -> BrowseShelf? in
                    guard let isolated = shelf.isolatingVideos(), !isolated.isVideoShelf else { return nil }
                    let cols = isolated.items.filter {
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
            }
            if collection.kind == .playlist {
                online.recordPlaylistMembership(playlistId: collection.browseId, songs: songs)
                syncLibraryTrackCountIfPlaylist()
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

    @ViewBuilder
    private func songsListSection(colors: ReChordColors, indexModelEmpty: Bool) -> some View {
        if !displayedSongs.isEmpty {
            let entries = displayedSongEntries
            Section {
                ForEach(entries) { entry in
                    collectionSongRow(
                        entry: entry,
                        colors: colors,
                        indexModelEmpty: indexModelEmpty
                    )
                }
                .onMove(perform: canReorderPlaylist ? { source, destination in
                    movePlaylistSongs(from: source, to: destination)
                } : nil)

                if collection.kind == .playlist && (continuationToken != nil || isLoadingMoreSongs) {
                    HStack {
                        Spacer()
                        if isLoadingMoreSongs {
                            ProgressView()
                                .tint(colors.primary)
                        } else {
                            Button {
                                loadMorePlaylistSongs()
                            } label: {
                                Text(ReChordL10n.string("load_more_songs", fallback: "Load more songs"))
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(colors.onBackground)
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 8)
                                    .background(colors.surfaceVariant, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        Spacer()
                    }
                    .padding(.vertical, 8)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            } header: {
                if !collectionShelves.isEmpty || collection.kind == .artist {
                    HStack(spacing: 8) {
                        Text(
                            collection.kind == .artist
                                ? ReChordL10n.string("top_songs", fallback: "Top songs")
                                : ReChordL10n.string("songs", fallback: "Songs")
                        )
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(colors.onBackground)
                        Spacer()
                        if collection.kind == .artist {
                            Button {
                                showArtistAllSongs = true
                            } label: {
                                HStack(spacing: 4) {
                                    Text(ReChordL10n.string("show_all", fallback: "Show all"))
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
    }

    @ViewBuilder
    private func nestedCollectionShelves(colors: ReChordColors) -> some View {
        if collection.kind == .artist {
            ForEach(collectionShelves) { shelf in
                ArtistCarouselShelfSection(
                    shelf: shelf,
                    colors: colors,
                    onTapCollection: { nested in
                        nestedCollection = nested
                    },
                    onTapVideo: { video, shelfVideos in
                        let startIdx = shelfVideos.firstIndex(where: { $0.videoId == video.videoId }) ?? 0
                        player.playCollection(shelfVideos, startIndex: startIdx)
                    },
                    onShowAll: { targetShelf in
                        selectedArtistShelfForAll = targetShelf
                    }
                )
            }
        } else {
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

    @ViewBuilder
    private func collectionSongRow(
        entry: PlaylistTrackRowEntry,
        colors: ReChordColors,
        indexModelEmpty: Bool
    ) -> some View {
        let index = entry.index
        let song = entry.song
        let isRowSelected = selectedSongKeys.contains(selectionKey(for: song))
        HStack(spacing: 10) {
            Button {
                if isSelecting {
                    toggleSelection(for: song)
                } else {
                    let resolved = DetailTrackPlaybackResolver.resolve(
                        fullSongs: baseSongs,
                        displayedSongs: displayedSongs,
                        tappedIndex: index,
                        preserveFullContext: !trimmedSearchQuery.isEmpty
                    )
                    player.playCollection(resolved.songs, startIndex: resolved.startIndex)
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
        .id(entry.id)
        .padding(.trailing, indexModelEmpty ? 0 : 22)
        .listRowBackground(isSelecting && isRowSelected ? colors.surfaceContainerHigh : colors.background)
        .onAppear {
            if collection.kind == .playlist,
               continuationToken != nil,
               index >= max(0, displayedSongs.count - 10) {
                loadMorePlaylistSongs()
            }
        }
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
}
