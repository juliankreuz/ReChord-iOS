// LibraryView — Replay credit cards, hairline library links & On Device shelf.
import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordNetwork
import ReChordDesignSystem
import SwiftUI

extension LibraryView {
    // MARK: - 1. Horizontal Replay Credit Cards (Android ReplayCardRow Parity)

    func replayCardRow(summary: ReplaySummary) -> some View {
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

    enum LibraryLinkDestination: Identifiable {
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

    var activeLibraryLinks: [LibraryLinkDestination] {
        var list: [LibraryLinkDestination] = [.downloads]
        if hasJellyfin { list.append(.jellyfin) }
        if hasWebDAV { list.append(.webdav) }
        if hasSMB { list.append(.smb) }
        if !isLocalOnly && isSpotifyConnected { list.append(.spotify) }
        return list
    }

    var libraryLinkList: some View {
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

    func libraryLinkRow(icon: String, title: String, useSpotifyLogo: Bool) -> some View {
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

    var libraryHairlineDivider: some View {
        Rectangle()
            .fill(colors.outline)
            .frame(height: 0.5)
            .padding(.leading, 56)
    }

    // MARK: - 3. On Device Shelf

    var onDeviceShelf: some View {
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

    // MARK: - 3b. Favorite Local Music Artists Shelf (Offline-safe, Android #136 Parity)

    func resolvedLocalArtistGroup(for fav: FavoriteLocalArtist) -> LocalNamedGroup {
        let allSongs = library.snapshot.songs
        let isAlbumArtist = fav.browseId.hasPrefix("albumArtist::")
            || fav.browseId.hasPrefix("local_album_artist:")
            || fav.browseId.hasPrefix("local:albumArtist:")
        let matchingSongs = allSongs.filter { song in
            let raw = isAlbumArtist
                ? ((song.albumArtist?.isEmpty == false ? song.albumArtist : nil) ?? song.artist)
                : song.artist
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedName = trimmed.isEmpty ? "Unknown Artist" : trimmed
            return resolvedName.localizedCaseInsensitiveCompare(fav.title) == .orderedSame
        }
        let subtitle = matchingSongs.count == 1 ? "1 song" : "\(matchingSongs.count) songs"
        return LocalNamedGroup(
            id: fav.browseId,
            title: fav.title,
            subtitle: subtitle,
            songs: matchingSongs,
            isCircularArtwork: true,
            placeholderSymbol: isAlbumArtist ? "person.2.fill" : "person.fill",
            isHiRes: matchingSongs.contains(where: \.isHiRes),
            isLossless: matchingSongs.contains(where: \.isLossless)
        )
    }

    var favoriteLocalArtistGroups: [LocalNamedGroup] {
        let favorites = player.settings.favoriteLocalArtists
        guard !favorites.isEmpty else { return [] }
        return favorites.map(resolvedLocalArtistGroup(for:))
    }

    var favoriteLocalArtistsShelf: some View {
        let groups = favoriteLocalArtistGroups
        return VStack(alignment: .leading, spacing: 12) {
            Text(ReChordL10n.string("local_artists_section", fallback: "Local Artists"))
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(colors.onBackground)
                .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(groups) { group in
                        Button {
                            selectedFavoriteLocalArtist = group.asFavoriteLocalArtist
                        } label: {
                            VStack(alignment: .center, spacing: 6) {
                                SongArtworkView(
                                    song: group.songs.first,
                                    size: 124,
                                    cornerRadius: 62,
                                    placeholderSymbol: group.placeholderSymbol
                                )
                                Text(group.title)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(colors.onBackground)
                                    .lineLimit(1)
                                    .multilineTextAlignment(.center)
                                Text(group.subtitle)
                                    .font(.system(size: 12))
                                    .foregroundStyle(colors.onSurfaceVariant)
                                    .lineLimit(1)
                            }
                            .frame(width: 124)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            if !group.songs.isEmpty {
                                Button {
                                    player.playCollection(group.songs, startIndex: 0, shuffle: false)
                                } label: {
                                    Label("Play", systemImage: "play.fill")
                                }
                                Button {
                                    player.playCollection(group.songs, startIndex: 0, shuffle: true)
                                } label: {
                                    Label("Shuffle", systemImage: "shuffle")
                                }
                                Divider()
                            }
                            Button(role: .destructive) {
                                ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
                                player.settings.toggleFavoriteLocalArtist(group.asFavoriteLocalArtist)
                            } label: {
                                Label(
                                    ReChordL10n.string("unfavorite_local_artist", fallback: "Remove from favorites"),
                                    systemImage: "star.slash"
                                )
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

}
