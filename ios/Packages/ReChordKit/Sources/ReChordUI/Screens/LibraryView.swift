// ReChordUI — Library Tab & Listening History (Android LibraryPhoneParts.kt & HistoryScreen.kt parity).
// Strict ReChord monochrome palette with Replay card, Liked Songs, Downloads, Local Music, and Remote folders.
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
    public let onOpenSettings: () -> Void
    public let onOpenAccountMenu: (() -> Void)?
    public let onSwipeProfile: ((Bool) -> Bool)?
    public let onSwitchToLocalTab: (() -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    @State private var infoSong: Song?

    public init(
        player: ReChordPlayerEngine,
        library: LocalLibraryStore,
        online: OnlineMusicStore,
        stats: ListeningStatsStore,
        remoteLibraries: RemoteLibraryStore,
        onOpenSettings: @escaping () -> Void,
        onOpenAccountMenu: (() -> Void)? = nil,
        onSwipeProfile: ((Bool) -> Bool)? = nil,
        onSwitchToLocalTab: (() -> Void)? = nil
    ) {
        self.player = player
        self.library = library
        self.online = online
        self.stats = stats
        self.remoteLibraries = remoteLibraries
        self.onOpenSettings = onOpenSettings
        self.onOpenAccountMenu = onOpenAccountMenu
        self.onSwipeProfile = onSwipeProfile
        self.onSwitchToLocalTab = onSwitchToLocalTab
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    // 1. Replay Hero Card (matching Android LibraryPhoneParts ReplayCard)
                    NavigationLink {
                        ReplayStatsView(stats: stats)
                    } label: {
                        replayCard
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 16)
                    .padding(.top, 10)

                    // 2. Collections & Device Folders (exact Android Library order)
                    ReChordSettingsGroup(header: "Library", colors: colors) {
                        NavigationLink {
                            LikedSongsDetailView(player: player, online: online)
                        } label: {
                            ReChordSettingsRow(
                                icon: "heart.fill",
                                title: "Liked Songs",
                                value: "\(player.settings.likedSongs.count)",
                                showChevron: true,
                                colors: colors
                            )
                        }
                        .buttonStyle(.plain)

                        if player.settings.appMode == .onlineAndLocal {
                            ReChordRowDivider(colors: colors)
                            NavigationLink {
                                DownloadsLibraryView(player: player, downloads: online.downloads)
                            } label: {
                                ReChordSettingsRow(
                                    icon: "arrow.down.circle",
                                    title: "Downloads",
                                    value: "\(online.downloads.records.count)",
                                    showChevron: true,
                                    colors: colors
                                )
                            }
                            .buttonStyle(.plain)
                        }

                        ReChordRowDivider(colors: colors)
                        if let onSwitchToLocalTab {
                            Button(action: onSwitchToLocalTab) {
                                ReChordSettingsRow(
                                    icon: "hifispeaker.2",
                                    title: "Local Music",
                                    value: "\(library.snapshot.songs.count)",
                                    showChevron: true,
                                    colors: colors
                                )
                            }
                            .buttonStyle(.plain)
                        } else {
                            NavigationLink {
                                LocalMusicView(library: library, player: player, online: online)
                            } label: {
                                ReChordSettingsRow(
                                    icon: "hifispeaker.2",
                                    title: "Local Music",
                                    value: "\(library.snapshot.songs.count)",
                                    showChevron: true,
                                    colors: colors
                                )
                            }
                            .buttonStyle(.plain)
                        }

                        ReChordRowDivider(colors: colors)
                        NavigationLink {
                            RemoteLibrariesView(store: remoteLibraries, player: player)
                        } label: {
                            ReChordSettingsRow(
                                icon: "server.rack",
                                title: "WebDAV & SMB",
                                value: "\(remoteLibraries.servers.count)",
                                showChevron: true,
                                colors: colors
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    // 3. Recently Played shelf
                    if !stats.recentPlays.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text("Recently Played")
                                    .font(.system(size: 20, weight: .bold))
                                    .foregroundStyle(colors.onBackground)
                                Spacer()
                                NavigationLink {
                                    ListeningHistoryView(player: player, online: online, stats: stats)
                                } label: {
                                    Text("See All")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(colors.onSurfaceVariant)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 16)
                            .padding(.top, 24)

                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(spacing: 14) {
                                    ForEach(stats.recentPlays.prefix(12)) { entry in
                                        Button {
                                            player.playCollection(
                                                stats.recentPlays.map(\.song),
                                                startIndex: stats.recentPlays.firstIndex(where: { $0.id == entry.id }) ?? 0
                                            )
                                        } label: {
                                            VStack(alignment: .leading, spacing: 6) {
                                                SongArtworkView(song: entry.song, size: 136, cornerRadius: 10)
                                                Text(entry.song.title)
                                                    .font(.system(size: 14, weight: .semibold))
                                                    .foregroundStyle(colors.onBackground)
                                                    .lineLimit(1)
                                                Text(entry.song.artist)
                                                    .font(.system(size: 12.5))
                                                    .foregroundStyle(colors.onSurfaceVariant)
                                                    .lineLimit(1)
                                            }
                                            .frame(width: 136, alignment: .leading)
                                        }
                                        .buttonStyle(.plain)
                                        .contextMenu {
                                            SongActionsMenuItems(
                                                song: entry.song,
                                                player: player,
                                                online: online,
                                                onRemoveFromHistory: { stats.removeRecentPlay(id: entry.id) },
                                                onOpenSongInfo: { infoSong = entry.song }
                                            )
                                        }
                                    }
                                }
                                .padding(.horizontal, 16)
                            }
                        }
                    }

                    // 4. Liked Songs preview rows (quick access)
                    if !player.settings.likedSongs.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Recently Liked")
                                .font(.system(size: 20, weight: .bold))
                                .foregroundStyle(colors.onBackground)
                                .padding(.horizontal, 16)
                                .padding(.top, 24)

                            ReChordSettingsGroup(topSpacing: 4, colors: colors) {
                                let preview = Array(player.settings.likedSongs.prefix(5))
                                ForEach(Array(preview.enumerated()), id: \.element.id) { idx, song in
                                    if idx > 0 {
                                        ReChordRowDivider(startInset: 72, colors: colors)
                                    }
                                    HStack(spacing: 12) {
                                        Button {
                                            player.playCollection(player.settings.likedSongs, startIndex: idx)
                                        } label: {
                                            HStack(spacing: 12) {
                                                SongArtworkView(song: song, size: 44, cornerRadius: 8)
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
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 8)
                                }
                            }
                        }
                    }
                }
                .padding(.bottom, 28)
            }
            .background(colors.background.ignoresSafeArea())
            .navigationTitle("Library")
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
            .sheet(item: $infoSong) { song in
                SongInfoSheet(song: song)
            }
        }
        .tint(colors.primary)
    }

    private var replayCard: some View {
        let summary = stats.summary
        return HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(ReChordPalette.accentRed.opacity(0.16))
                    .frame(width: 48, height: 48)
                Image(systemName: "chart.bar.xaxis")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(ReChordPalette.accentRed)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("Replay")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(colors.onBackground)
                    Text("ON-DEVICE")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(ReChordPalette.accentRed)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(ReChordPalette.accentRed.opacity(0.14), in: Capsule())
                }
                Text(
                    summary.totalPlays == 0
                        ? "Private listening insights & top tracks"
                        : "\(summary.totalPlays) plays · \(summary.totalMinutes) minutes listened"
                )
                .font(.system(size: 13))
                .foregroundStyle(colors.onSurfaceVariant)
                .lineLimit(1)
            }

            Spacer(minLength: 4)

            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(colors.onSurfaceVariant.opacity(0.7))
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

    private func recomputeSort() {
        let raw = player.settings.likedSongs
        let option = player.settings.likedSongsSort
        availableSortFields = LibrarySortEngine.availableSongFields(for: raw, activeField: option.field)
        sortedSongs = LibrarySortEngine.sortSongs(
            raw,
            by: option,
            ignoreArticles: player.settings.localIgnoreArticles
        )
    }

    public var body: some View {
        let songs = sortedSongs.isEmpty ? player.settings.likedSongs : sortedSongs
        List {
            if player.settings.likedSongs.isEmpty {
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

                    ForEach(Array(songs.enumerated()), id: \.element.id) { index, song in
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
                        .listRowBackground(colors.background)
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(colors.background.ignoresSafeArea())
        .navigationTitle("Liked Songs")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            if !player.settings.likedSongs.isEmpty {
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

    public var body: some View {
        List {
            if stats.recentPlays.isEmpty {
                ContentUnavailableView(
                    "No Listening History",
                    systemImage: "clock.arrow.circlepath",
                    description: Text("Tracks you play across Online and Local sources appear here automatically.")
                )
                .listRowBackground(Color.clear)
            } else {
                ForEach(Array(stats.recentPlays.enumerated()), id: \.element.id) { index, entry in
                    HStack(spacing: 12) {
                        Button {
                            player.playCollection(stats.recentPlays.map(\.song), startIndex: index)
                        } label: {
                            HStack(spacing: 12) {
                                SongArtworkView(song: entry.song, size: 46, cornerRadius: 8)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.song.title)
                                        .font(.system(size: 15, weight: .medium))
                                        .foregroundStyle(colors.onBackground)
                                        .lineLimit(1)
                                    HStack(spacing: 6) {
                                        Text(entry.song.artist)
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
                            song: entry.song,
                            player: player,
                            online: online,
                            colors: colors,
                            onRemoveFromHistory: { stats.removeRecentPlay(id: entry.id) },
                            onOpenSongInfo: { infoSong = entry.song }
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
