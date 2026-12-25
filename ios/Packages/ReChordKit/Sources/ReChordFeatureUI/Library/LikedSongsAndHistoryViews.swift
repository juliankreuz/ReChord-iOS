// LibraryView — Liked Songs detail view & Listening History screen.
import ReChordAudio
import ReChordCore
import ReChordSkinMath
import ReChordLibrary
import ReChordNetwork
import ReChordDesignSystem
import SwiftUI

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

    private var combinedLikedSongs: [Song] {
        var seen = Set<String>()
        var result: [Song] = []
        let localOnly = player.settings.appMode == .localOnly
        for song in player.settings.likedSongs {
            if localOnly && song.localURL == nil && online.downloads.localSong(for: song.videoId) == nil {
                continue
            }
            if seen.insert(song.videoId).inserted {
                result.append(song)
            }
        }
        if !localOnly {
            for song in online.youtubeLikedSongs where seen.insert(song.videoId).inserted {
                result.append(song)
            }
        }
        return result
    }

    private func recomputeSort() {
        let raw = combinedLikedSongs
        let option = player.settings.likedSongsSort
        availableSortFields = LibrarySortEngine.availableSongFields(for: raw, activeField: option.field)
        sortedSongs = LibrarySortEngine.sortSongs(
            raw,
            by: option,
            ignoreArticles: player.settings.localIgnoreArticles
        )
    }

    public var body: some View {
        let songs = sortedSongs.isEmpty ? combinedLikedSongs : sortedSongs
        let activeSortField = player.settings.likedSongsSort.field
        let indexModel: AlphabetIndexModel = AlphabetIndexModel.supportsQuickJump(for: activeSortField)
            ? AlphabetIndexModel.build(
                from: songs.map { AlphabetIndexModel.label(for: $0, field: activeSortField) },
                ignoreArticles: player.settings.localIgnoreArticles
            )
            : AlphabetIndexModel(sections: [])

        ScrollViewReader { proxy in
            List {
                if combinedLikedSongs.isEmpty {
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

                        ForEach(Array(songs.enumerated()), id: \.offset) { index, song in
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
                            .id(index)
                            .padding(.trailing, indexModel.isEmpty ? 0 : 24)
                            .listRowBackground(colors.background)
                        }

                        if online.likedContinuationToken != nil {
                            HStack {
                                Spacer()
                                if online.isLoadingMoreLikedSongs {
                                    ProgressView()
                                        .tint(colors.primary)
                                } else {
                                    Button {
                                        Task { await online.loadMoreLikedSongs() }
                                    } label: {
                                        Text("Load More")
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(colors.onBackground)
                                            .padding(.horizontal, 20)
                                            .padding(.vertical, 9)
                                            .background(colors.surfaceVariant, in: Capsule())
                                            .overlay(Capsule().stroke(colors.outline, lineWidth: 0.75))
                                    }
                                    .buttonStyle(.plain)
                                }
                                Spacer()
                            }
                            .padding(.vertical, 12)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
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
        .background(colors.background.ignoresSafeArea())
        .refreshable {
            if online.isSignedInToYouTube {
                await online.loadLibrary(force: true)
            }
        }
        .navigationTitle("Liked Songs")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            if !combinedLikedSongs.isEmpty {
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
        .onChange(of: online.youtubeLikedSongs) { _, _ in recomputeSort() }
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

    private var isLocalOnly: Bool {
        player.settings.appMode == .localOnly
    }

    private var visibleEntries: [(entry: RecentPlayItem, playableSong: Song)] {
        if !isLocalOnly {
            return stats.recentPlays.map { ($0, $0.song) }
        }
        return stats.recentPlays.compactMap { entry in
            if entry.song.localURL?.isFileURL == true {
                return (entry, entry.song)
            }
            if let downloaded = online.downloads.localSong(for: entry.song.videoId) {
                return (entry, downloaded)
            }
            return nil
        }
    }

    public var body: some View {
        let items = visibleEntries
        List {
            if items.isEmpty {
                ContentUnavailableView(
                    "No Listening History",
                    systemImage: "clock.arrow.circlepath",
                    description: Text(
                        isLocalOnly
                            ? "Local and downloaded tracks you play appear here automatically."
                            : "Tracks you play across Online and Local sources appear here automatically."
                    )
                )
                .listRowBackground(Color.clear)
            } else {
                ForEach(Array(items.enumerated()), id: \.element.entry.id) { index, item in
                    let entry = item.entry
                    let song = item.playableSong
                    HStack(spacing: 12) {
                        Button {
                            player.playCollection(items.map(\.playableSong), startIndex: index)
                        } label: {
                            HStack(spacing: 12) {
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
                            song: song,
                            player: player,
                            online: online,
                            colors: colors,
                            onRemoveFromHistory: { stats.removeRecentPlay(id: entry.id) },
                            onOpenSongInfo: { infoSong = song }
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
