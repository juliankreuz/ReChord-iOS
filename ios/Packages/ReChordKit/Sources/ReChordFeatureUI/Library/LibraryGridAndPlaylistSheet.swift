// LibraryView — Responsive library shelf Show All grid & Create YouTube Playlist sheet.
import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordNetwork
import ReChordDesignSystem
import SwiftUI

// MARK: - Responsive Library Shelf Grid ("Show all" — Android LibraryGridPage Parity)

struct LibraryShelfGridView: View {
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
    @State private var playlistRenameTarget: PlaylistCardEditTarget?
    @State private var playlistRenameDraft = ""
    @State private var playlistCoverTarget: PlaylistCardEditTarget?
    @State private var playlistDeleteTarget: PlaylistCardEditTarget?
    @State private var transientNotice: String?
    @State private var noticeDismissTask: Task<Void, Never>?

    private func showNotice(_ message: String) {
        noticeDismissTask?.cancel()
        transientNotice = message
        noticeDismissTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3.0))
            guard !Task.isCancelled else { return }
            if transientNotice == message {
                transientNotice = nil
            }
        }
    }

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
        if isPlaylistShelf {
            let distinctCounts = Set(activeShelf.items.compactMap { PlaylistTrackCountParser.parseCount(from: $0.subtitle) })
            if distinctCounts.count >= 2 || sortOption.field == .trackCount {
                fields.append(.trackCount)
            }
        }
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
        case .trackCount:
            list.sort { lhs, rhs in
                let lc = PlaylistTrackCountParser.parseCount(from: lhs.subtitle) ?? -1
                let rc = PlaylistTrackCountParser.parseCount(from: rhs.subtitle) ?? -1
                if lc != rc {
                    return sortOption.direction == .ascending ? lc < rc : lc > rc
                }
                let lKey = LibrarySortEngine.sortKey(lhs.title, ignoreArticles: ignoreArticles)
                let rKey = LibrarySortEngine.sortKey(rhs.title, ignoreArticles: ignoreArticles)
                return lKey.localizedCaseInsensitiveCompare(rKey) == .orderedAscending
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
                                let side = max(1, geo.size.width)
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

                            if !item.subtitle.isEmpty {
                                Text(item.subtitle)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(colors.onSurfaceVariant)
                                    .lineLimit(1)
                                    .multilineTextAlignment(isCircular ? .center : .leading)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        if isPlaylistShelf, case .collection(let col) = item {
                            PlaylistCardContextMenuItems(
                                collection: col,
                                player: player,
                                online: online,
                                onRename: { target in
                                    playlistRenameDraft = target.title
                                    playlistRenameTarget = PlaylistCardEditTarget(collection: target)
                                },
                                onChangeCover: { target in
                                    playlistCoverTarget = PlaylistCardEditTarget(collection: target)
                                },
                                onDelete: { target in
                                    playlistDeleteTarget = PlaylistCardEditTarget(collection: target)
                                },
                                onNotice: { showNotice($0) }
                            )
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
        .onDisappear {
            noticeDismissTask?.cancel()
        }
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
            }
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

struct CreateYouTubePlaylistSheet: View {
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
                    .rechordKeepKeyboardOnTap()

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
