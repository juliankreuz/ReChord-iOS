// LocalMusicView — Shared track row, collection list/grid browser, folders & category groups.
import ReChordAudio
import ReChordCore
import ReChordSkinMath
import ReChordLibrary
import ReChordNetwork
import ReChordDesignSystem
import SwiftUI

// MARK: - Shared Local Track Row

struct LocalTrackRow: View {
    let song: Song
    let list: [Song]
    let index: Int
    let player: ReChordPlayerEngine
    let online: OnlineMusicStore?
    let colors: ReChordColors
    let actions: LocalTrackActions?
    var onOpenSongInfoFallback: ((Song) -> Void)? = nil
    var isSelecting: Bool = false
    var isSelected: Bool = false
    var onToggleSelect: (() -> Void)? = nil
    var onEnterSelect: (() -> Void)? = nil
    var onPlay: (() -> Void)? = nil

    var body: some View {
        let canEdit = actions != nil && AudioTagEditor.canEditTags(for: song)
        let isLocal = song.localURL != nil
        let canDelete = actions != nil && isLocal && !song.isCueSplitTrack
        let uploadHandler: (() -> Void)? = (isLocal && !song.isCueSplitTrack)
            ? actions?.onUploadToWebDAV.map { handler in { handler(song) } }
            : nil
        let infoHandler: (() -> Void)? = actions.map { a in { a.onOpenSongInfo(song) } }
            ?? onOpenSongInfoFallback.map { fn in { fn(song) } }

        HStack(spacing: 10) {
            Button {
                if isSelecting, let onToggleSelect {
                    onToggleSelect()
                } else if let onPlay {
                    onPlay()
                } else {
                    player.playCollection(list, startIndex: index, shuffle: false)
                }
            } label: {
                HStack(spacing: 12) {
                    if isSelecting {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 20, weight: .medium))
                            .foregroundStyle(isSelected ? colors.primary : colors.onSurfaceVariant)
                    }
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
                            if let badge = song.technicalBadgeText {
                                QualityBadge(text: badge, isHiRes: song.isHiRes)
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                        }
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
                    onSelectSongs: onEnterSelect,
                    onUploadToWebDAV: uploadHandler,
                    onEditTags: canEdit ? { actions?.onEditTags(song) } : nil,
                    onChangeArtwork: canEdit ? { actions?.onChangeArtwork(song) } : nil,
                    onSaveLyrics: (actions != nil && isLocal) ? { actions?.onSaveLyrics(song) } : nil,
                    onRemoveFromLibrary: (actions != nil && isLocal) ? { actions?.onRemoveFromLibrary(song) } : nil,
                    onDeleteFromDevice: canDelete ? { actions?.onDeleteFromDevice(song) } : nil,
                    onOpenFolder: (actions != nil && isLocal) ? { actions?.onOpenFolder(song) } : nil,
                    onOpenSongInfo: infoHandler
                )
            }
        }
        .listRowBackground(isSelecting && isSelected ? colors.surfaceContainerHigh : colors.background)
        .contextMenu {
            if !isSelecting {
                SongActionsMenuItems(
                    song: song,
                    player: player,
                    online: online,
                    onSelectSongs: onEnterSelect,
                    onUploadToWebDAV: uploadHandler,
                    onEditTags: canEdit ? { actions?.onEditTags(song) } : nil,
                    onChangeArtwork: canEdit ? { actions?.onChangeArtwork(song) } : nil,
                    onSaveLyrics: (actions != nil && isLocal) ? { actions?.onSaveLyrics(song) } : nil,
                    onRemoveFromLibrary: (actions != nil && isLocal) ? { actions?.onRemoveFromLibrary(song) } : nil,
                    onDeleteFromDevice: canDelete ? { actions?.onDeleteFromDevice(song) } : nil,
                    onOpenFolder: (actions != nil && isLocal) ? { actions?.onOpenFolder(song) } : nil,
                    onOpenSongInfo: infoHandler
                )
            }
        }
    }
}

// MARK: - Local Collection List / Grid Browser

struct LocalCollectionBrowseContent: View {
    let groups: [LocalNamedGroup]
    let emptyTitle: String
    let emptySymbol: String
    let viewMode: LocalViewMode
    let gridColumnCount: Int
    let colors: ReChordColors
    var ignoreArticles: LocalIgnoreArticlesMode = .none
    var hapticsEnabled: Bool = true
    var showAlphabetIndex: Bool = true
    var quickJumpField: LibrarySortField? = nil
    var isFavoriteArtist: ((LocalNamedGroup) -> Bool)? = nil
    var onToggleFavoriteArtist: ((LocalNamedGroup) -> Void)? = nil
    var onEditAlbumTags: ((LocalNamedGroup) -> Void)? = nil
    let onSelectGroup: (LocalNamedGroup) -> Void

    private var alphabetIndexModel: AlphabetIndexModel {
        guard showAlphabetIndex else { return AlphabetIndexModel(sections: []) }
        let labels: [String] = if quickJumpField == .artist {
            groups.map { LocalMusicLibraryQueries.groupArtistSortKey(for: $0) }
        } else {
            groups.map(\.title)
        }
        return AlphabetIndexModel.build(
            from: labels,
            ignoreArticles: ignoreArticles
        )
    }

    var body: some View {
        if groups.isEmpty {
            ContentUnavailableView(emptyTitle, systemImage: emptySymbol)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if viewMode == .grid {
            let columns = Array(repeating: GridItem(.flexible(), spacing: 14), count: gridColumnCount)
            ScrollView {
                LazyVGrid(columns: columns, spacing: 18) {
                    ForEach(groups) { group in
                        let isFav = group.isLocalArtistGroup && (isFavoriteArtist?(group) ?? false)
                        Button {
                            onSelectGroup(group)
                        } label: {
                            VStack(alignment: group.isCircularArtwork ? .center : .leading, spacing: 6) {
                                GeometryReader { geo in
                                    let side = geo.size.width
                                    ZStack(alignment: .bottomTrailing) {
                                        SongArtworkView(
                                            song: group.songs.first,
                                            size: side,
                                            cornerRadius: group.isCircularArtwork ? side / 2 : 12,
                                            placeholderSymbol: group.placeholderSymbol
                                        )
                                        if isFav {
                                            Image(systemName: "star.fill")
                                                .font(.system(size: 10, weight: .bold))
                                                .foregroundStyle(colors.onPrimary)
                                                .frame(width: 22, height: 22)
                                                .background(colors.primary, in: Circle())
                                                .overlay(Circle().stroke(colors.background, lineWidth: 2))
                                                .padding(4)
                                        }
                                    }
                                }
                                .aspectRatio(1, contentMode: .fit)

                                Text(group.title)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(colors.onBackground)
                                    .lineLimit(1)
                                    .multilineTextAlignment(group.isCircularArtwork ? .center : .leading)

                                Text(group.subtitle)
                                    .font(.system(size: 12))
                                    .foregroundStyle(colors.onSurfaceVariant)
                                    .lineLimit(1)
                            }
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            if group.isLocalArtistGroup, let onToggleFavoriteArtist {
                                Button {
                                    ReChordHaptics.tap(enabled: hapticsEnabled)
                                    onToggleFavoriteArtist(group)
                                } label: {
                                    Label(
                                        isFav
                                            ? ReChordL10n.string("unfavorite_local_artist", fallback: "Remove from favorites")
                                            : ReChordL10n.string("favorite_local_artist", fallback: "Favorite artist"),
                                        systemImage: isFav ? "star.slash" : "star"
                                    )
                                }
                            }
                            if group.isLocalAlbumGroup, let onEditAlbumTags {
                                Button {
                                    ReChordHaptics.tap(enabled: hapticsEnabled)
                                    onEditAlbumTags(group)
                                } label: {
                                    Label(
                                        ReChordL10n.string("edit_album_tags", fallback: "Edit album tags"),
                                        systemImage: "tag"
                                    )
                                }
                            }
                        }
                    }
                }
                .padding(16)
            }
            .background(colors.background)
        } else {
            let indexModel = alphabetIndexModel
            ScrollViewReader { proxy in
                List {
                    ForEach(groups) { group in
                        let isFav = group.isLocalArtistGroup && (isFavoriteArtist?(group) ?? false)
                        Button {
                            onSelectGroup(group)
                        } label: {
                            HStack(spacing: 12) {
                                SongArtworkView(
                                    song: group.songs.first,
                                    size: 50,
                                    cornerRadius: group.isCircularArtwork ? 25 : 10,
                                    placeholderSymbol: group.placeholderSymbol
                                )
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(group.title)
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(colors.onBackground)
                                        .lineLimit(1)
                                    Text(group.subtitle)
                                        .font(.system(size: 13))
                                        .foregroundStyle(colors.onSurfaceVariant)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 8)
                                if isFav {
                                    Image(systemName: "star.fill")
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundStyle(colors.primary)
                                }
                                if group.isHiRes {
                                    QualityBadge(text: "HI-RES", isHiRes: true)
                                } else if group.isLossless {
                                    QualityBadge(text: "LOSSLESS")
                                }
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(colors.onSurfaceVariant.opacity(0.6))
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            if group.isLocalArtistGroup, let onToggleFavoriteArtist {
                                Button {
                                    ReChordHaptics.tap(enabled: hapticsEnabled)
                                    onToggleFavoriteArtist(group)
                                } label: {
                                    Label(
                                        isFav
                                            ? ReChordL10n.string("unfavorite_local_artist", fallback: "Remove from favorites")
                                            : ReChordL10n.string("favorite_local_artist", fallback: "Favorite artist"),
                                        systemImage: isFav ? "star.slash" : "star"
                                    )
                                }
                            }
                            if group.isLocalAlbumGroup, let onEditAlbumTags {
                                Button {
                                    ReChordHaptics.tap(enabled: hapticsEnabled)
                                    onEditAlbumTags(group)
                                } label: {
                                    Label(
                                        ReChordL10n.string("edit_album_tags", fallback: "Edit album tags"),
                                        systemImage: "tag"
                                    )
                                }
                            }
                        }
                        .padding(.trailing, indexModel.isEmpty ? 0 : 22)
                        .listRowBackground(colors.background)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .background(colors.background)
                .overlay(alignment: .trailing) {
                    AlphabetQuickJumpRail(
                        model: indexModel,
                        colors: colors,
                        hapticsEnabled: hapticsEnabled
                    ) { section in
                        if groups.indices.contains(section.firstItemIndex) {
                            proxy.scrollTo(groups[section.firstItemIndex].id, anchor: .top)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Folders Content View (Browsable Directories + Linked Folder Bookmarks)

struct LocalFoldersContentView: View {
    let groups: [LocalNamedGroup]
    let library: LocalLibraryStore
    let viewMode: LocalViewMode
    let gridColumnCount: Int
    let colors: ReChordColors
    let onSelectGroup: (LocalNamedGroup) -> Void
    let onManageFolders: () -> Void

    var body: some View {
        if viewMode == .grid {
            let columns = Array(repeating: GridItem(.flexible(), spacing: 14), count: gridColumnCount)
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if !groups.isEmpty {
                        LazyVGrid(columns: columns, spacing: 16) {
                            ForEach(groups) { group in
                                Button {
                                    onSelectGroup(group)
                                } label: {
                                    VStack(alignment: .leading, spacing: 6) {
                                        GeometryReader { geo in
                                            let side = geo.size.width
                                            ZStack {
                                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                    .fill(colors.surfaceVariant)
                                                    .frame(width: side, height: side)
                                                SongArtworkView(
                                                    song: group.songs.first,
                                                    size: side,
                                                    cornerRadius: 12,
                                                    placeholderSymbol: "folder.fill"
                                                )
                                            }
                                        }
                                        .aspectRatio(1, contentMode: .fit)

                                        Text(group.title)
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(colors.onBackground)
                                            .lineLimit(1)

                                        Text(group.subtitle)
                                            .font(.system(size: 12))
                                            .foregroundStyle(colors.onSurfaceVariant)
                                            .lineLimit(1)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    } else {
                        Text(ReChordL10n.string("no_local_folders", fallback: "No folders with music in them"))
                            .font(.system(size: 14))
                            .foregroundStyle(colors.onSurfaceVariant)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 24)
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Text(ReChordL10n.string("local_music_folder", fallback: "Local music folder"))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(colors.onSurfaceVariant)

                        Button(action: onManageFolders) {
                            Label(
                                ReChordL10n.string("local_manage_folders", fallback: "Manage folders"),
                                systemImage: "folder.badge.gearshape"
                            )
                            .font(.system(size: 14.5, weight: .medium))
                            .foregroundStyle(colors.onBackground)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(colors.surfaceVariant, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(colors.outline, lineWidth: 0.75))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(16)
            }
            .background(colors.background)
        } else {
        List {
            if !groups.isEmpty {
                Section(ReChordL10n.string("folders", fallback: "Folders")) {
                    ForEach(groups) { group in
                        Button {
                            onSelectGroup(group)
                        } label: {
                            HStack(spacing: 12) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(colors.surfaceVariant)
                                        .frame(width: 44, height: 44)
                                    Image(systemName: "folder.fill")
                                        .font(.system(size: 18, weight: .medium))
                                        .foregroundStyle(colors.onBackground)
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(group.title)
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(colors.onBackground)
                                        .lineLimit(1)
                                    Text(group.subtitle)
                                        .font(.system(size: 13))
                                        .foregroundStyle(colors.onSurfaceVariant)
                                }
                                Spacer(minLength: 8)
                                if group.isHiRes {
                                    QualityBadge(text: "HI-RES", isHiRes: true)
                                } else if group.isLossless {
                                    QualityBadge(text: "LOSSLESS")
                                }
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(colors.onSurfaceVariant.opacity(0.6))
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(colors.background)
                    }
                }
            } else {
                Section {
                    Text(ReChordL10n.string("no_local_folders", fallback: "No folders with music in them"))
                        .font(.system(size: 14))
                        .foregroundStyle(colors.onSurfaceVariant)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 20)
                        .listRowBackground(colors.background)
                }
            }

            Section(ReChordL10n.string("local_music_folder", fallback: "Local music folder")) {
                let displayedBookmarks: [BookmarkedFolder] = library.scanMode == .specificFolders
                    ? library.bookmarkedFolders
                    : library.bookmarkedFolders.filter {
                        !$0.isBuiltInDocuments && $0.id != BookmarkedFolder.builtInDocumentsID
                    }

                if library.scanMode != .specificFolders {
                    Label(LocalFolderSummary.builtInFolderDisplayName, systemImage: "iphone")
                        .foregroundStyle(colors.onSurfaceVariant)
                        .listRowBackground(colors.background)
                }

                ForEach(displayedBookmarks) { folder in
                    Label(folder.displayName, systemImage: "folder")
                        .foregroundStyle(colors.onBackground)
                        .listRowBackground(colors.background)
                }
                .onDelete { offsets in
                    let ids = Set(offsets.compactMap { idx in
                        displayedBookmarks.indices.contains(idx) ? displayedBookmarks[idx].id : nil
                    })
                    library.removeFolders(ids: ids)
                }

                Button(action: onManageFolders) {
                    Label(
                        ReChordL10n.string("local_manage_folders", fallback: "Manage folders"),
                        systemImage: "folder.badge.gearshape"
                    )
                    .foregroundStyle(colors.onBackground)
                }
                .listRowBackground(colors.background)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(colors.background)
        }
    }
}

// MARK: - Hub Drilled-In Category Groups Screen (Reactive · All 7 Grouped Categories)

struct LocalCategoryGroupsScreen: View {
    let category: LocalMusicCategory
    let library: LocalLibraryStore
    let player: ReChordPlayerEngine
    let online: OnlineMusicStore?
    let gridColumnCount: Int
    let actions: LocalTrackActions
    let onManageFolders: () -> Void
    let onOpenSettings: (() -> Void)?
    let onOpenAccountMenu: (() -> Void)?
    let onSwipeProfile: ((Bool) -> Bool)?
    var onArtworkUpdated: (() -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @State private var selectedGroup: LocalNamedGroup?
    @State private var editingAlbumGroup: LocalNamedGroup?
    @State private var hiResOnly = false
    @State private var searchText = ""
    @State private var isSearchPresented = false

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private var activeSort: LocalMusicSort {
        player.settings.localSort(for: category)
    }

    private var activeViewMode: LocalViewMode {
        player.settings.localViewMode(for: category)
    }

    private var reactiveGroups: [LocalNamedGroup] {
        LocalMusicLibraryQueries.groups(
            for: category,
            library: library,
            settings: player.settings,
            hiResFilter: hiResOnly
        )
    }

    private var displayedGroups: [LocalNamedGroup] {
        let matcher = LocalSearchMatcher(query: searchText)
        guard !matcher.isEmpty else { return reactiveGroups }
        return reactiveGroups.filter { group in
            matcher.matchesGroup(title: group.title, subtitle: group.subtitle, songs: group.songs)
        }
    }

    private var applicableSpecs: [CompactLocalSortSpec] {
        LocalMusicSortEngine.applicableCompactSpecs(
            for: category,
            songs: LocalMusicLibraryQueries.allSongs(from: library),
            activeSort: activeSort
        )
    }

    private var localizedCategoryTitle: String {
        ReChordL10n.string(category.localizationKey, fallback: category.displayName)
    }

    var body: some View {
        let currentGroups = displayedGroups
        let aggregatedSongs: [Song] = {
            var seen = Set<String>()
            var result: [Song] = []
            for group in currentGroups {
                for song in group.songs where seen.insert(song.id).inserted {
                    result.append(song)
                }
            }
            return result
        }()
        let quickJumpField = LocalMusicLibraryQueries.quickJumpField(for: activeSort)
        let quickJumpEnabled = quickJumpField != nil
            && category != .years
            && searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        VStack(spacing: 0) {
            LocalMusicCategoryHeader(
                category: category,
                itemCount: currentGroups.count,
                songs: aggregatedSongs,
                isHiResFiltered: hiResOnly,
                colors: colors,
                onPlay: nil,
                onShuffle: nil,
                onManageFolders: (category == .folders || category == .playlists) ? onManageFolders : nil
            )
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider().overlay(colors.outline.opacity(0.45))

            Group {
                if category == .folders {
                    LocalFoldersContentView(
                        groups: currentGroups,
                        library: library,
                        viewMode: activeViewMode,
                        gridColumnCount: gridColumnCount,
                        colors: colors,
                        onSelectGroup: { selectedGroup = $0 },
                        onManageFolders: onManageFolders
                    )
                } else {
                    LocalCollectionBrowseContent(
                        groups: currentGroups,
                        emptyTitle: searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? "No \(localizedCategoryTitle) Found"
                            : ReChordL10n.string("no_results", fallback: "No results"),
                        emptySymbol: searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? category.systemImage
                            : "magnifyingglass",
                        viewMode: activeViewMode,
                        gridColumnCount: gridColumnCount,
                        colors: colors,
                        ignoreArticles: category.allowsArticleStripping ? player.settings.localIgnoreArticles : .none,
                        hapticsEnabled: player.settings.hapticFeedback,
                        showAlphabetIndex: quickJumpEnabled,
                        quickJumpField: quickJumpField,
                        isFavoriteArtist: { player.settings.isFavoriteLocalArtist($0.id) },
                        onToggleFavoriteArtist: { player.settings.toggleFavoriteLocalArtist($0.asFavoriteLocalArtist) },
                        onEditAlbumTags: { editingAlbumGroup = $0 },
                        onSelectGroup: { selectedGroup = $0 }
                    )
                }
            }
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle(localizedCategoryTitle)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(
            text: $searchText,
            isPresented: $isSearchPresented,
            placement: .navigationBarDrawer(displayMode: .automatic),
            prompt: Text(ReChordL10n.string("search_this_folder", fallback: "Search this folder"))
        )
        #else
        .searchable(
            text: $searchText,
            isPresented: $isSearchPresented,
            prompt: Text(ReChordL10n.string("search_this_folder", fallback: "Search this folder"))
        )
        #endif
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    isSearchPresented.toggle()
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(colors.onBackground)
                }
                .accessibilityLabel(ReChordL10n.string("search", fallback: "Search"))

                LocalSortMenuButton(
                    specs: applicableSpecs,
                    activeSort: activeSort,
                    onSelectSort: { player.settings.setLocalSort($0, for: category) },
                    supportsGridView: category.supportsGridView,
                    viewMode: activeViewMode,
                    onToggleViewMode: {
                        withAnimation(.snappy(duration: 0.18)) {
                            player.settings.setLocalViewMode(activeViewMode.toggled, for: category)
                        }
                    },
                    showsHiResToggle: category != .playlists,
                    isHiResOnly: hiResOnly,
                    onToggleHiRes: {
                        withAnimation(.snappy(duration: 0.18)) {
                            hiResOnly.toggle()
                        }
                    },
                    colors: colors
                ) {
                    if category == .folders || category == .playlists {
                        Divider()
                        Button(action: onManageFolders) {
                            Label(
                                ReChordL10n.string("local_manage_folders", fallback: "Manage folders"),
                                systemImage: "folder"
                            )
                        }
                    }
                }

                if let action = onOpenAccountMenu ?? onOpenSettings {
                    TopBarSettingsButton(
                        isSignedIn: online?.isSignedInToYouTube ?? false,
                        avatarURL: online?.activeAvatarURL,
                        colors: colors,
                        onSwipeProfile: onSwipeProfile,
                        action: action
                    )
                }
            }
        }
        .navigationDestination(item: $selectedGroup) { group in
            LocalCollectionDetailView(
                group: group,
                library: library,
                player: player,
                online: online,
                actions: actions,
                onArtworkUpdated: onArtworkUpdated
            )
        }
        .sheet(item: $editingAlbumGroup) { group in
            LocalBatchTagEditorSheet(
                albumTitle: group.title,
                songs: group.songs,
                library: library,
                player: player
            ) { _ in
                onArtworkUpdated?()
            }
        }
    }
}
