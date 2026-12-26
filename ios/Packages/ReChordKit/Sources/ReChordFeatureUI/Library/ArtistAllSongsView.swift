// ReChordUI — Dedicated Artist "All songs" sub-page with full discography hydration,
// top-bar search, and song sorting (v1.32.1 parity with Android DetailScreen ArtistShelf).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordNetwork
import ReChordDesignSystem
import SwiftUI

struct ArtistAllSongsView: View {
    let artistBrowseId: String
    let artistTitle: String
    let initialSongs: [Song]
    let shelves: [BrowseShelf]
    let moreSongsBrowseId: String?
    let player: ReChordPlayerEngine
    let online: OnlineMusicStore

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    @State private var songs: [Song]
    @State private var searchText = ""
    @State private var sortOption = LibrarySortOption(field: .title, direction: .ascending)
    @State private var userAppliedSort = false
    @State private var isHydrating = false
    @State private var infoSong: Song?
    @State private var bulkPlaylistSongs: [Song]?
    @State private var statusBanner: String?

    init(
        artistBrowseId: String,
        artistTitle: String,
        initialSongs: [Song],
        shelves: [BrowseShelf],
        moreSongsBrowseId: String? = nil,
        player: ReChordPlayerEngine,
        online: OnlineMusicStore
    ) {
        self.artistBrowseId = artistBrowseId
        self.artistTitle = artistTitle
        self.initialSongs = initialSongs
        self.shelves = shelves
        self.moreSongsBrowseId = moreSongsBrowseId
        self.player = player
        self.online = online
        self._songs = State(initialValue: initialSongs)
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private var availableSortFields: [LibrarySortField] {
        LibrarySortEngine.availableSongFields(for: songs, activeField: sortOption.field)
    }

    private var baseSongs: [Song] {
        userAppliedSort
            ? LibrarySortEngine.sortSongs(
                songs,
                by: sortOption,
                ignoreArticles: player.settings.localIgnoreArticles
            )
            : songs
    }

    private var displayedSongs: [Song] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return baseSongs }
        return baseSongs.filter { song in
            song.title.localizedCaseInsensitiveContains(query)
                || song.artist.localizedCaseInsensitiveContains(query)
                || (song.albumName?.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    var body: some View {
        let fullSongs = baseSongs
        let activeSongs = displayedSongs
        let isFiltering = !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        List {
            Section {
                VStack(spacing: 10) {
                    HStack(spacing: 12) {
                        Button {
                            player.playCollection(activeSongs, startIndex: 0)
                        } label: {
                            Label(ReChordL10n.string("play", fallback: "Play"), systemImage: "play.fill")
                        }
                        .buttonStyle(ReChordActionButtonStyle(prominent: true))
                        .disabled(activeSongs.isEmpty)

                        Button {
                            player.playCollection(activeSongs, startIndex: 0, shuffle: true)
                        } label: {
                            Label(ReChordL10n.string("shuffle", fallback: "Shuffle"), systemImage: "shuffle")
                        }
                        .buttonStyle(ReChordActionButtonStyle(prominent: false))
                        .disabled(activeSongs.isEmpty)
                    }

                    HStack(spacing: 8) {
                        Text("\(activeSongs.count) \(activeSongs.count == 1 ? "song" : "songs")")
                            .font(.system(size: 13))
                            .foregroundStyle(colors.onSurfaceVariant)
                        if isHydrating {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(colors.onSurfaceVariant)
                        }
                        Spacer()
                        if let statusBanner {
                            Text(statusBanner)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(colors.onSurfaceVariant)
                                .lineLimit(1)
                        }
                    }
                }
                .padding(.vertical, 6)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }

            if activeSongs.isEmpty && !isHydrating {
                Text(ReChordL10n.string("no_results", fallback: "No songs found"))
                    .font(.system(size: 14))
                    .foregroundStyle(colors.onSurfaceVariant)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 24)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            } else {
                Section {
                    ForEach(Array(activeSongs.enumerated()), id: \.offset) { index, song in
                        HStack(spacing: 10) {
                            Button {
                                let resolved = DetailTrackPlaybackResolver.resolve(
                                    fullSongs: fullSongs,
                                    displayedSongs: activeSongs,
                                    tappedIndex: index,
                                    preserveFullContext: isFiltering
                                )
                                player.playCollection(resolved.songs, startIndex: resolved.startIndex)
                            } label: {
                                HStack(spacing: 12) {
                                    SongArtworkView(song: song, size: 46, cornerRadius: 8)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(song.title)
                                            .font(.system(size: 15, weight: .medium))
                                            .foregroundStyle(colors.onBackground)
                                            .lineLimit(1)
                                        Text(song.albumName.map { "\(song.artist) · \($0)" } ?? song.artist)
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

                            SongRowOverflowButton(
                                song: song,
                                player: player,
                                online: online,
                                colors: colors,
                                onOpenSongInfo: { infoSong = song }
                            )
                        }
                        .listRowBackground(colors.background)
                        .contextMenu {
                            SongActionsMenuItems(
                                song: song,
                                player: player,
                                online: online,
                                onAddToPlaylist: { bulkPlaylistSongs = [song] },
                                onOpenSongInfo: { infoSong = song }
                            )
                        }
                        .swipeActions(edge: .trailing) {
                            if player.settings.appMode != .localOnly {
                                Button {
                                    Task {
                                        try? await online.downloadTrack(song, settings: player.settings)
                                    }
                                } label: {
                                    Label("Download", systemImage: "arrow.down.circle")
                                }
                                .tint(Color(white: 0.32))
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(colors.background.ignoresSafeArea())
        .navigationTitle("\(artistTitle) · \(ReChordL10n.string("all_songs", fallback: "All songs"))")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .searchable(
            text: $searchText,
            prompt: Text(ReChordL10n.string("search_songs_placeholder", fallback: "Filter songs"))
        )
        .toolbar {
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
                            }
                        ),
                        colors: colors
                    )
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
                }
            }
        }
        .task(id: statusBanner) {
            guard statusBanner != nil else { return }
            try? await Task.sleep(for: .seconds(3.5))
            if !Task.isCancelled {
                statusBanner = nil
            }
        }
        .task(id: artistBrowseId) {
            isHydrating = true
            defer { isHydrating = false }
            let hydrated = await online.hydrateArtistAllSongs(
                browseId: artistBrowseId,
                baseSongs: initialSongs,
                shelves: shelves,
                moreSongsBrowseId: moreSongsBrowseId
            ) { batch in
                guard !Task.isCancelled else { return }
                songs = batch
            }
            if !Task.isCancelled && hydrated.count >= songs.count {
                songs = hydrated
            }
        }
    }
}
