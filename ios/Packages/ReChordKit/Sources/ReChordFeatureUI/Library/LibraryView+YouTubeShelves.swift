// LibraryView — Signed-out & signed-in YouTube Music library shelves.
import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordNetwork
import ReChordDesignSystem
import SwiftUI

extension LibraryView {
    // MARK: - 4a. Signed-Out YouTube Library State (Android LibraryScreen.kt Parity)

    var signedOutYouTubeLibrarySection: some View {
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

    var signedInYouTubeLibrarySection: some View {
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

    func youtubeLibrarySongsShelf(_ songs: [Song]) -> some View {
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

    func youtubeLibraryShelfRow(_ shelf: BrowseShelf) -> some View {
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

    func pinnedFirstItems(_ items: [BrowseItem]) -> [BrowseItem] {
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
    func libraryBrowseCard(item: BrowseItem, circular: Bool, isPlaylistShelf: Bool) -> some View {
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

    @ViewBuilder
    var playlistCreationTiles: some View {
        newPlaylistShelfTile {
            handleNewPlaylistTap()
        }
        importSpotifyShelfTile {
            showImportPlaylist = true
        }
    }

    func newPlaylistShelfTile(action: @escaping () -> Void) -> some View {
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

    func importSpotifyShelfTile(action: @escaping () -> Void) -> some View {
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

    func artworkPlaceholder(circular: Bool) -> some View {
        ZStack {
            colors.surfaceVariant
            Image(systemName: circular ? "person.fill" : "music.note")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(colors.onSurfaceVariant.opacity(0.6))
        }
    }

    var libraryLoadingSkeleton: some View {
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
