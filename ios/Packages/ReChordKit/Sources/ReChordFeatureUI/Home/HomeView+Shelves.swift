// HomeView — Top Picks carousel, account banner, compact shortcuts, mood shelf & shelf renderers.
import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordNetwork
import ReChordDesignSystem
import SwiftUI

extension HomeView {
    // MARK: - Featured / Top Picks Carousel (Android TopPicksShelf Parity)

    var topPicksCarousel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Top Picks for You")
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(colors.onBackground)
                .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 14) {
                    ForEach(featuredPicks) { pick in
                        Button {
                            handleTopPickTap(pick)
                        } label: {
                            TopPickCardView(pick: pick, colors: colors)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    func handleTopPickTap(_ pick: TopPick) {
        if !pick.songs.isEmpty {
            player.playCollection(pick.songs, startIndex: 0)
        } else if let browseId = pick.browseId {
            selectedCollection = BrowseCollection(
                browseId: browseId,
                title: pick.title,
                subtitle: pick.subtitle,
                thumbnailURL: pick.thumbnailURL,
                kind: pick.isArtistCollection ? .artist : (pick.kind == .latestRelease ? .album : .playlist)
            )
        }
    }

    // MARK: - Account / Session Banner

    @ViewBuilder
    var accountStatusBanner: some View {
        if let expired = online.sessionExpiredNotice {
            HStack(spacing: 14) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(colors.onBackground)

                VStack(alignment: .leading, spacing: 2) {
                    Text("YouTube Music Session Expired")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(colors.onBackground)
                    Text(expired)
                        .font(.system(size: 12.5))
                        .foregroundStyle(colors.onSurfaceVariant)
                        .lineLimit(2)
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
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(colors.outline, lineWidth: 0.75)
            )
            .padding(.horizontal, 16)
        } else if !online.isSignedInToYouTube {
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

    func homeErrorState(message: String) -> some View {
        ContentUnavailableView {
            Label(
                online.sessionExpiredNotice != nil ? "Session Expired" : "Unable to Load Home",
                systemImage: online.sessionExpiredNotice != nil ? "person.crop.circle.badge.exclamationmark" : "wifi.slash"
            )
        } description: {
            Text(message)
        } actions: {
            HStack(spacing: 12) {
                if online.sessionExpiredNotice != nil {
                    Button("Sign In") {
                        showSignIn = true
                    }
                    .buttonStyle(ReChordActionButtonStyle(prominent: true))
                    .frame(maxWidth: 140)
                }
                Button("Retry") {
                    Task { await online.refreshHome(force: true) }
                }
                .buttonStyle(ReChordActionButtonStyle(prominent: online.sessionExpiredNotice == nil))
                .frame(maxWidth: 140)
            }
        }
    }

    // MARK: - Compact Home Shortcuts (Android HomeShortcutsBlock Parity)

    var homeShortcutsBlock: some View {
        VStack(spacing: 0) {
            Divider()
                .overlay(colors.outline)
                .padding(.horizontal, 16)

            if showExploreShortcut {
                Button {
                    showExplorePage = true
                } label: {
                    homeShortcutRow(icon: "square.grid.2x2", title: "Explore")
                }
                .buttonStyle(.plain)
            }

            if showExploreShortcut && showRadioShortcut {
                Divider()
                    .overlay(colors.outline)
                    .padding(.leading, 56)
                    .padding(.trailing, 16)
            }

            if showRadioShortcut {
                Button {
                    showRadioPage = true
                } label: {
                    homeShortcutRow(icon: "dot.radiowaves.left.and.right", title: "Radio")
                }
                .buttonStyle(.plain)
            }

            Divider()
                .overlay(colors.outline)
                .padding(.horizontal, 16)
        }
    }

    func homeShortcutRow(icon: String, title: String) -> some View {
        HStack(spacing: 16) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(colors.primary)
                .frame(width: 24)
            Text(title)
                .font(.system(size: 16, weight: .regular))
                .foregroundStyle(colors.onBackground)
                .lineLimit(1)
            Spacer()
            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(colors.onSurfaceVariant.opacity(0.6))
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 52)
        .contentShape(Rectangle())
    }

    // MARK: - Find Your Mood Shelf (Android FindYourMoodShelf Parity)

    var findYourMoodShelf: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Find Your Mood")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(colors.onBackground)
                Spacer()
                Button("Show all") {
                    showAllMoodsPage = true
                }
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(colors.onSurfaceVariant)
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 14) {
                    ForEach(TopPickMood.coreMoods) { mood in
                        Button {
                            selectedMood = HomeMoodDestination(
                                title: mood.displayTitle,
                                browseId: TopPickMood.categoryBrowseId,
                                params: mood.params
                            )
                        } label: {
                            MoodSquareTile(mood: mood, width: 152, colors: colors)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    // MARK: - Shelf Rendering (List Pager vs. Card Carousel)

    @ViewBuilder
    func shelfView(_ shelf: BrowseShelf) -> some View {
        if shelf.layout == .list {
            compactTrackPagerShelf(shelf)
        } else {
            browseShelfSection(shelf)
        }
    }

    /// 4-rows-per-column horizontally paged track shelf (mirrors Android `RecentShelf` / `Quick picks` / `Listen again`).
    func compactTrackPagerShelf(_ shelf: BrowseShelf) -> some View {
        let chunks = stride(from: 0, to: shelf.items.count, by: 4).map { start in
            Array(shelf.items[start..<min(start + 4, shelf.items.count)])
        }

        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(shelf.title)
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(colors.onBackground)
                if !shelf.subtitle.isEmpty {
                    Text(shelf.subtitle)
                        .font(.system(size: 13))
                        .foregroundStyle(colors.onSurfaceVariant)
                }
            }
            .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(Array(chunks.enumerated()), id: \.offset) { _, column in
                        VStack(spacing: 6) {
                            ForEach(column) { item in
                                compactShelfRow(item, in: shelf)
                            }
                        }
                        .frame(width: 312)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    func compactShelfRow(_ item: BrowseItem, in shelf: BrowseShelf) -> some View {
        let isCurrentSong: Bool = {
            if case .song(let song) = item {
                return player.currentSong?.videoId == song.videoId
            }
            return false
        }()

        return HStack(spacing: 10) {
            Button {
                handleTap(item, in: shelf)
            } label: {
                HStack(spacing: 12) {
                    ZStack {
                        switch item {
                        case .song(let song):
                            SongArtworkView(song: song, size: 48, cornerRadius: 7)
                        case .collection(let col):
                            SongArtworkView(
                                remoteURL: col.thumbnailURL,
                                size: 48,
                                cornerRadius: col.kind == .artist ? 24 : 7,
                                placeholderSymbol: col.kind == .artist ? "person.fill" : "music.note.list"
                            )
                        }
                        if isCurrentSong && player.isPlaying {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color.black.opacity(0.45))
                                .frame(width: 48, height: 48)
                            Image(systemName: "waveform")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(Color.white)
                        }
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(colors.onBackground)
                            .lineLimit(1)
                        Text(item.subtitle)
                            .font(.system(size: 13))
                            .foregroundStyle(colors.onSurfaceVariant)
                            .lineLimit(1)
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
                    onOpenSongInfo: { infoSong = song }
                )
            }
        }
        .padding(.vertical, 2)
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

    var localAlbumsShelf: some View {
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

    func browseShelfSection(_ shelf: BrowseShelf) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(shelf.title)
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(colors.onBackground)
                if !shelf.subtitle.isEmpty {
                    Text(shelf.subtitle)
                        .font(.system(size: 13))
                        .foregroundStyle(colors.onSurfaceVariant)
                }
            }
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
    func shelfThumbnail(_ item: BrowseItem) -> some View {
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

    func handleTap(_ item: BrowseItem, in shelf: BrowseShelf) {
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
