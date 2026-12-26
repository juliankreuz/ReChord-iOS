// SearchView — Live YouTube typeahead, submitted results, flat results, Top Result card & result rows.
import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordNetwork
import ReChordDesignSystem
import SwiftUI

extension SearchView {
    // MARK: - Live YouTube Typeahead (Top 3 text completions + media rows)

    @ViewBuilder
    var youtubeTypeaheadBody: some View {
        let topQueries = Array(typeahead.queries.prefix(3))
        let mediaItems = typeahead.items.filter { item in
            if case .song(let song) = item, song.isVideo {
                return false
            }
            return true
        }

        if isLoadingTypeahead && topQueries.isEmpty && mediaItems.isEmpty {
            loadingSkeletonBody
        } else if topQueries.isEmpty && mediaItems.isEmpty {
            List {
                Button {
                    ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
                    submitSearch(for: trimmedQuery)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(colors.onSurfaceVariant)
                            .frame(width: 24)
                        Text(trimmedQuery)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(colors.onBackground)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                    }
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                .listRowBackground(colors.background)
                .listRowSeparator(.hidden)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .background(colors.background)
        } else {
            List {
                if !topQueries.isEmpty {
                    ForEach(topQueries, id: \.self) { suggestion in
                        HStack(spacing: 12) {
                            Button {
                                ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
                                query = suggestion
                                submitSearch(for: suggestion)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "magnifyingglass")
                                        .font(.system(size: 16, weight: .medium))
                                        .foregroundStyle(colors.onSurfaceVariant)
                                        .frame(width: 24)
                                    Text(suggestion)
                                        .font(.system(size: 15, weight: .regular))
                                        .foregroundStyle(colors.onBackground)
                                        .lineLimit(1)
                                    Spacer(minLength: 4)
                                }
                                .padding(.vertical, 10)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Button {
                                ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
                                query = suggestion
                                isSearchFocused = true
                            } label: {
                                Image(systemName: "arrow.up.left")
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(colors.onSurfaceVariant)
                                    .frame(width: 40, height: 40)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(
                                ReChordL10n.format(
                                    "recent_search_edit",
                                    fallback: "Edit “%@”",
                                    suggestion
                                )
                            )
                        }
                        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 8))
                        .listRowBackground(colors.background)
                        .listRowSeparator(.hidden)
                    }
                }

                if !topQueries.isEmpty && !mediaItems.isEmpty {
                    Rectangle()
                        .fill(colors.outline.opacity(0.75))
                        .frame(height: 0.5)
                        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                        .listRowBackground(colors.background)
                        .listRowSeparator(.hidden)
                }

                ForEach(mediaItems) { item in
                    switch item {
                    case .song(let song):
                        songResultRow(song, recordHistory: true)
                            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 8))
                            .listRowBackground(colors.background)
                            .listRowSeparatorTint(colors.outline.opacity(0.6))
                    case .collection(let col):
                        collectionResultRow(col)
                            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                            .listRowBackground(colors.background)
                            .listRowSeparatorTint(colors.outline.opacity(0.6))
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .background(colors.background)
        }
    }

    // MARK: - YouTube Submitted Results (TopResultCard + Categorized Sections)

    @ViewBuilder
    var youtubeResultsBody: some View {
        List {
            if filter == .all, let top = richResults.topResult {
                Section {
                    topResultCard(top)
                        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 12, trailing: 16))
                        .listRowBackground(colors.background)
                        .listRowSeparator(.hidden)
                } header: {
                    sectionHeader(ReChordL10n.string("top_result", fallback: "Top result"))
                }
            }

            if !richResults.songs.isEmpty {
                Section {
                    ForEach(indexedSongs(richResults.songs)) { entry in
                        songResultRow(entry.song, recordHistory: true)
                            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 8))
                            .listRowBackground(colors.background)
                            .listRowSeparatorTint(colors.outline.opacity(0.6))
                    }
                } header: {
                    if filter == .all {
                        sectionHeader(ReChordL10n.string("songs", fallback: "Songs"))
                    }
                }
            }

            if !richResults.artists.isEmpty {
                Section {
                    ForEach(richResults.artists) { artist in
                        collectionResultRow(artist)
                            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                            .listRowBackground(colors.background)
                            .listRowSeparatorTint(colors.outline.opacity(0.6))
                    }
                } header: {
                    if filter == .all {
                        sectionHeader(ReChordL10n.string("artists", fallback: "Artists"))
                    }
                }
            }

            if !richResults.albums.isEmpty {
                Section {
                    ForEach(richResults.albums) { album in
                        collectionResultRow(album)
                            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                            .listRowBackground(colors.background)
                            .listRowSeparatorTint(colors.outline.opacity(0.6))
                    }
                } header: {
                    if filter == .all {
                        sectionHeader(ReChordL10n.string("albums", fallback: "Albums"))
                    }
                }
            }

            if !richResults.playlists.isEmpty {
                Section {
                    ForEach(richResults.playlists) { playlist in
                        collectionResultRow(playlist)
                            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                            .listRowBackground(colors.background)
                            .listRowSeparatorTint(colors.outline.opacity(0.6))
                    }
                } header: {
                    if filter == .all {
                        sectionHeader(ReChordL10n.string("playlists", fallback: "Playlists"))
                    }
                }
            }

            if !richResults.more.isEmpty {
                Section {
                    ForEach(richResults.more) { extra in
                        collectionResultRow(extra)
                            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                            .listRowBackground(colors.background)
                            .listRowSeparatorTint(colors.outline.opacity(0.6))
                    }
                } header: {
                    if filter == .all {
                        sectionHeader(ReChordL10n.string("more", fallback: "More"))
                    }
                }
            }

            if richResults.continuationToken != nil {
                Section {
                    HStack {
                        Spacer()
                        ProgressView()
                            .tint(colors.onSurfaceVariant)
                            .padding(.vertical, 12)
                        Spacer()
                    }
                    .listRowBackground(colors.background)
                    .listRowSeparator(.hidden)
                    .onAppear {
                        loadMoreResultsIfNeeded()
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background(colors.background)
    }

    // MARK: - Flat Results (JioSaavn, Add-ons, Local)

    @ViewBuilder
    var flatSongsResultsBody: some View {
        List {
            ForEach(indexedSongs(flatSongs)) { entry in
                songResultRow(entry.song, recordHistory: scope != .local)
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 8))
                    .listRowBackground(colors.background)
                    .listRowSeparatorTint(colors.outline.opacity(0.6))
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background(colors.background)
    }

    // MARK: - Top Result Card (Android TopResultCard Parity — 72 pt Art, Play + Playlist/Open)

    @ViewBuilder
    func topResultCard(_ item: BrowseItem) -> some View {
        let isArtist: Bool = {
            if case .collection(let c) = item { return c.kind == .artist }
            return false
        }()
        let isPlayingCurrent: Bool = {
            if case .song(let s) = item { return player.currentSong?.videoId == s.videoId }
            return false
        }()
        let isSong: Bool = {
            if case .song = item { return true }
            return false
        }()
        let canAddToPlaylist = isSong && player.settings.appMode != .localOnly

        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Button {
                    openTopResult(item)
                } label: {
                    HStack(spacing: 14) {
                        ZStack {
                            if case .song(let topSong) = item {
                                SongArtworkView(
                                    song: topSong,
                                    size: 72,
                                    cornerRadius: 10,
                                    placeholderSymbol: "music.note",
                                    showBorder: true
                                )
                            } else {
                                SongArtworkView(
                                    remoteURL: item.thumbnailURL.map(CleartextGuard.upgradingPublicHTTPToHTTPS),
                                    size: 72,
                                    cornerRadius: isArtist ? 36 : 10,
                                    placeholderSymbol: isArtist ? "person.fill" : "music.note",
                                    showBorder: true
                                )
                            }
                            if isPlayingCurrent {
                                SearchPlayingBarsOverlay(
                                    isPlaying: player.isPlaying,
                                    cornerRadius: isArtist ? 36 : 10,
                                    size: 72,
                                    reduceMotion: reduceMotion
                                )
                            }
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.title)
                                .font(.system(size: 18, weight: .bold))
                                .foregroundStyle(colors.onBackground)
                                .lineLimit(2)
                            if !item.subtitle.isEmpty {
                                Text(item.subtitle)
                                    .font(.system(size: 13.5))
                                    .foregroundStyle(colors.onSurfaceVariant)
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if case .song(let song) = item {
                    SongRowOverflowButton(
                        song: song,
                        player: player,
                        online: online,
                        colors: colors,
                        onOpenAlbum: albumNavigator(for: song),
                        onOpenArtist: artistNavigator(for: song),
                        onOpenSongInfo: { infoSong = song }
                    )
                } else if case .collection(let col) = item {
                    Menu {
                        collectionContextMenuItems(col)
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(colors.onSurfaceVariant)
                            .frame(width: 32, height: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("More options")
                }
            }

            HStack(spacing: 10) {
                Button {
                    ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
                    playTopResult(item)
                } label: {
                    Label(ReChordL10n.string("play", fallback: "Play"), systemImage: "play.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(colors.onPrimary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 38)
                        .background(Capsule().fill(colors.primary))
                }
                .buttonStyle(.plain)

                Button {
                    ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
                    secondaryTopResultAction(item)
                } label: {
                    Label(
                        isSong
                            ? (canAddToPlaylist
                                ? ReChordL10n.string("playlist", fallback: "Playlist")
                                : ReChordL10n.string("add_to_queue", fallback: "Queue"))
                            : ReChordL10n.string("playlist_action", fallback: "Open"),
                        systemImage: isSong
                            ? (canAddToPlaylist ? "text.badge.plus" : "text.append")
                            : "music.note.list"
                    )
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(colors.onBackground)
                    .frame(maxWidth: .infinity)
                    .frame(height: 38)
                    .background(
                        Capsule()
                            .stroke(colors.outline, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(colors.surfaceVariant)
        )
        .overlay {
            if colors.isAmoled {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(colors.outline, lineWidth: 0.75)
            }
        }
        .contextMenu {
            switch item {
            case .song(let song):
                SongActionsMenuItems(
                    song: song,
                    player: player,
                    online: online,
                    onAddToPlaylist: player.settings.appMode != .localOnly ? { playlistPickerSong = song } : nil,
                    onOpenAlbum: albumNavigator(for: song),
                    onOpenArtist: artistNavigator(for: song),
                    onOpenSongInfo: { infoSong = song }
                )
            case .collection(let col):
                collectionContextMenuItems(col)
            }
        }
        .swipeActions(edge: .trailing) {
            if case .song(let song) = item {
                queueSwipeButton(for: song)
            }
        }
    }

    // MARK: - Result Rows

    @ViewBuilder
    func songResultRow(
        _ song: Song,
        recordHistory: Bool
    ) -> some View {
        let isCurrent = player.currentSong?.videoId == song.videoId
        let subtitle: String = {
            var parts: [String] = []
            if !song.artist.isEmpty { parts.append(song.artist) }
            if let album = song.albumName, !album.isEmpty, album.caseInsensitiveCompare(song.title) != .orderedSame {
                parts.append(album)
            }
            return parts.joined(separator: " · ")
        }()

        HStack(spacing: 10) {
            Button {
                ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
                isSearchFocused = false
                if recordHistory {
                    history.recordSong(song)
                }
                player.playOneOff(song)
            } label: {
                HStack(spacing: 12) {
                    ZStack {
                        SongArtworkView(song: song, size: 52, cornerRadius: 8, showBorder: true)
                        if isCurrent {
                            SearchPlayingBarsOverlay(
                                isPlaying: player.isPlaying,
                                cornerRadius: 8,
                                reduceMotion: reduceMotion
                            )
                        }
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(song.title)
                                .font(.system(size: 15, weight: isCurrent ? .semibold : .medium))
                                .foregroundStyle(colors.onBackground)
                                .lineLimit(1)
                            if song.isVideo {
                                Image(systemName: "play.rectangle.fill")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(colors.onSurfaceVariant)
                            }
                        }
                        Text(subtitle.isEmpty ? song.artist : subtitle)
                            .font(.system(size: 13))
                            .foregroundStyle(colors.onSurfaceVariant)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    if song.sourceKind == .local || song.isLossless, let badge = song.technicalBadgeText {
                        Text(badge)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(colors.onSurfaceVariant)
                    } else if let dur = song.durationSeconds, dur.isFinite, dur > 0 {
                        Text(song.formattedDuration)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(colors.onSurfaceVariant)
                    }
                }
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            SongRowOverflowButton(
                song: song,
                player: player,
                online: online,
                colors: colors,
                onOpenAlbum: albumNavigator(for: song),
                onOpenArtist: artistNavigator(for: song),
                onOpenSongInfo: { infoSong = song }
            )
        }
        .contextMenu {
            SongActionsMenuItems(
                song: song,
                player: player,
                online: online,
                onAddToPlaylist: (player.settings.appMode != .localOnly && song.sourceKind != .local)
                    ? { playlistPickerSong = song }
                    : nil,
                onOpenAlbum: albumNavigator(for: song),
                onOpenArtist: artistNavigator(for: song),
                onOpenSongInfo: { infoSong = song }
            )
        }
        .swipeActions(edge: .trailing) {
            queueSwipeButton(for: song)
            if song.sourceKind != .local && player.settings.appMode != .localOnly {
                Button {
                    Task { try? await online.downloadTrack(song, settings: player.settings) }
                } label: {
                    Label(ReChordL10n.string("download", fallback: "Download"), systemImage: "arrow.down.circle")
                }
                .tint(Color(white: 0.42))
            }
        }
    }

    @ViewBuilder
    func collectionResultRow(_ collection: BrowseCollection) -> some View {
        let isArtist = collection.kind == .artist
        Button {
            ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
            isSearchFocused = false
            history.recordBrowse(
                type: historyType(for: collection.kind),
                browseId: collection.browseId,
                title: collection.title,
                subtitle: collection.subtitle,
                thumbnailURL: collection.thumbnailURL?.absoluteString
            )
            navPath.append(collection)
        } label: {
            HStack(spacing: 12) {
                SongArtworkView(
                    remoteURL: collection.thumbnailURL.map(CleartextGuard.upgradingPublicHTTPToHTTPS),
                    size: 52,
                    cornerRadius: isArtist ? 26 : 8,
                    placeholderSymbol: isArtist ? "person.fill" : "square.stack.fill",
                    showBorder: true
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text(collection.title)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(colors.onBackground)
                        .lineLimit(1)
                    Text(collection.subtitle.isEmpty ? collectionKindLabel(collection.kind) : collection.subtitle)
                        .font(.system(size: 13))
                        .foregroundStyle(colors.onSurfaceVariant)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(colors.onSurfaceVariant.opacity(0.65))
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            collectionContextMenuItems(collection)
        }
    }

    @ViewBuilder
    func collectionContextMenuItems(_ collection: BrowseCollection) -> some View {
        Button {
            playCollectionResult(collection, shuffle: false)
        } label: {
            Label(ReChordL10n.string("play", fallback: "Play"), systemImage: "play.fill")
        }
        Button {
            playCollectionResult(collection, shuffle: true)
        } label: {
            Label(ReChordL10n.string("shuffle", fallback: "Shuffle"), systemImage: "shuffle")
        }
        Button {
            enqueueCollectionResult(collection)
        } label: {
            Label(ReChordL10n.string("add_to_queue", fallback: "Add to Queue"), systemImage: "text.append")
        }
        Divider()
        Button {
            openTopResult(.collection(collection))
        } label: {
            Label("Open \(collectionKindLabel(collection.kind))", systemImage: collection.kind == .artist ? "person.wave.2" : "square.stack")
        }
    }

    func albumNavigator(for song: Song) -> (() -> Void)? {
        guard let albumId = song.albumId, !albumId.isEmpty else { return nil }
        let title = song.albumName?.isEmpty == false ? (song.albumName ?? "") : song.title
        return {
            let col = BrowseCollection(
                browseId: albumId,
                title: title,
                subtitle: song.artist,
                thumbnailURL: song.effectiveThumbnailURL,
                kind: .album
            )
            navPath.append(col)
        }
    }

    func artistNavigator(for song: Song) -> (() -> Void)? {
        guard let artistId = song.artistId, !artistId.isEmpty else { return nil }
        let name = song.artists.first?.name ?? song.artist
        return {
            let col = BrowseCollection(
                browseId: artistId,
                title: name,
                subtitle: ReChordL10n.string("artist", fallback: "Artist"),
                thumbnailURL: song.effectiveThumbnailURL,
                kind: .artist
            )
            navPath.append(col)
        }
    }

    @ViewBuilder
    func queueSwipeButton(for song: Song) -> some View {
        Button {
            if player.settings.playNextOnSwipe {
                player.playNext(song)
            } else {
                player.addToQueue(song)
            }
        } label: {
            Label(
                player.settings.playNextOnSwipe
                    ? ReChordL10n.string("play_next", fallback: "Play Next")
                    : ReChordL10n.string("add_to_queue", fallback: "Add to Queue"),
                systemImage: player.settings.playNextOnSwipe ? "text.insert" : "text.append"
            )
        }
        .tint(Color(white: 0.28))
    }

    @ViewBuilder
    func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 18, weight: .bold))
            .foregroundStyle(colors.onBackground)
            .textCase(nil)
            .padding(.vertical, 4)
    }

    func indexedSongs(_ songs: [Song]) -> [IndexedSearchSong] {
        songs.enumerated().map { IndexedSearchSong(offset: $0.offset, song: $0.element) }
    }
}

struct IndexedSearchSong: Identifiable {
    let offset: Int
    let song: Song
    var id: String { "\(song.videoId)#\(offset)" }
}
