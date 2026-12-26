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
    @State private var searchText = ""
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

    private var baseSongs: [Song] {
        userAppliedSort ? sortedSongs : songs
    }

    private var trimmedSearchQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var displayedSongs: [Song] {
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

    public var body: some View {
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
        .searchable(
            text: $searchText,
            prompt: Text(ReChordL10n.string("search_songs_placeholder", fallback: "Filter songs"))
        )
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
