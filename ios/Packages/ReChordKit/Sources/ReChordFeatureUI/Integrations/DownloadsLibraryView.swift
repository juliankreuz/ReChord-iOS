// Offline Downloads Library view.
import ReChordAudio
import ReChordCore
import ReChordNetwork
import ReChordDesignSystem
import SwiftUI

// MARK: - Offline Downloads Library

public struct DownloadsLibraryView: View {
    public let player: ReChordPlayerEngine
    public let downloads: DownloadStore
    public let online: OnlineMusicStore?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @Environment(\.rechordReduceDynamicBlur) private var reduceDynamicBlur
    @State private var sortedSongs: [Song] = []
    @State private var availableSortFields: [LibrarySortField] = [.dateAdded]
    @State private var searchQuery = ""
    @State private var infoSong: Song?
    @State private var isSelecting = false
    @State private var selectedVideoIds: Set<String> = []
    @State private var showBulkPlaylistPicker = false
    @State private var bulkToastMessage: String?

    public init(
        player: ReChordPlayerEngine,
        downloads: DownloadStore,
        online: OnlineMusicStore? = nil
    ) {
        self.player = player
        self.downloads = downloads
        self.online = online
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private var filteredSongs: [Song] {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return sortedSongs }
        return sortedSongs.filter {
            $0.title.localizedCaseInsensitiveContains(trimmed)
                || $0.artist.localizedCaseInsensitiveContains(trimmed)
                || ($0.albumName?.localizedCaseInsensitiveContains(trimmed) ?? false)
        }
    }

    private var selectedSongs: [Song] {
        filteredSongs.filter { selectedVideoIds.contains($0.videoId) }
    }

    private struct ActiveDownloadEntry: Identifiable {
        let id: String
        let progress: Double
        let song: Song?
    }

    private struct FailedDownloadEntry: Identifiable {
        let id: String
        let reason: String
        let song: Song?
    }

    private var activeDownloadEntries: [ActiveDownloadEntry] {
        downloads.activeStates.compactMap { videoId, state in
            guard case .downloading(let progress) = state else { return nil }
            return ActiveDownloadEntry(
                id: videoId,
                progress: progress,
                song: downloads.trackedSongs[videoId]
            )
        }
        .sorted { ($0.song?.title ?? $0.id, $0.id) < ($1.song?.title ?? $1.id, $1.id) }
    }

    private var failedDownloadEntries: [FailedDownloadEntry] {
        downloads.activeStates.compactMap { videoId, state in
            guard case .failed(let reason) = state else { return nil }
            return FailedDownloadEntry(
                id: videoId,
                reason: reason,
                song: downloads.trackedSongs[videoId]
            )
        }
        .sorted { ($0.song?.title ?? $0.id, $0.id) < ($1.song?.title ?? $1.id, $1.id) }
    }

    private func recomputeSort() {
        let raw = downloads.allDownloadedSongs()
        let option = player.settings.downloadsSort
        availableSortFields = LibrarySortEngine.availableSongFields(for: raw, activeField: option.field)
        sortedSongs = LibrarySortEngine.sortSongs(
            raw,
            by: option,
            ignoreArticles: player.settings.localIgnoreArticles
        )
        let validIds = Set(sortedSongs.map(\.videoId))
        selectedVideoIds = selectedVideoIds.intersection(validIds)
    }

    public var body: some View {
        List {
            Section {
                LabeledContent("Offline Tracks", value: "\(downloads.records.count)")
                LabeledContent("Storage Used", value: ByteCountFormatter.string(fromByteCount: downloads.totalStorageBytes, countStyle: .file))
            }
            .listRowBackground(colors.surfaceVariant)

            if let bulkToastMessage {
                Section {
                    Text(bulkToastMessage)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(colors.onBackground)
                }
                .listRowBackground(colors.surfaceVariant)
            }

            if !activeDownloadEntries.isEmpty {
                Section(ReChordL10n.string("downloading", fallback: "Downloading")) {
                    ForEach(activeDownloadEntries) { entry in
                        let pct = ReChordSafeMath.safeRoundedInt(entry.progress * 100.0, min: 0, max: 100)
                        HStack(spacing: 12) {
                            if let song = entry.song {
                                SongArtworkView(song: song, size: 40, cornerRadius: 8)
                            } else {
                                Image(systemName: "arrow.down.circle")
                                    .font(.system(size: 22))
                                    .foregroundStyle(colors.primary)
                                    .frame(width: 40, height: 40)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                Text(entry.song?.title ?? entry.id)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(colors.onBackground)
                                    .lineLimit(1)
                                ProgressView(value: min(1.0, max(0.0, entry.progress)))
                                    .tint(colors.primary)
                                Text("\(pct)%")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(colors.onSurfaceVariant)
                            }
                            Spacer(minLength: 8)
                            Button {
                                downloads.cancelDownload(videoId: entry.id)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 18))
                                    .foregroundStyle(colors.onSurfaceVariant)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(ReChordL10n.string("cancel", fallback: "Cancel"))
                        }
                    }
                }
                .listRowBackground(colors.surfaceVariant)
            }

            if !failedDownloadEntries.isEmpty {
                Section(ReChordL10n.string("failed", fallback: "Failed")) {
                    ForEach(failedDownloadEntries) { entry in
                        HStack(spacing: 12) {
                            if let song = entry.song {
                                SongArtworkView(song: song, size: 40, cornerRadius: 8)
                            } else {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 20))
                                    .foregroundStyle(ReChordPalette.accentRed)
                                    .frame(width: 40, height: 40)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.song?.title ?? entry.id)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(colors.onBackground)
                                    .lineLimit(1)
                                Text(entry.reason)
                                    .font(.caption)
                                    .foregroundStyle(ReChordPalette.accentRed)
                                    .lineLimit(3)
                            }
                            Spacer(minLength: 8)
                            if let online, let song = entry.song {
                                Button {
                                    Task { try? await online.downloadTrack(song, settings: player.settings) }
                                } label: {
                                    Image(systemName: "arrow.clockwise.circle.fill")
                                        .font(.system(size: 20))
                                        .foregroundStyle(colors.primary)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(ReChordL10n.string("retry", fallback: "Retry"))
                            }
                            Button {
                                downloads.dismissState(videoId: entry.id)
                            } label: {
                                Image(systemName: "xmark.circle")
                                    .font(.system(size: 18))
                                    .foregroundStyle(colors.onSurfaceVariant)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(ReChordL10n.string("cancel", fallback: "Cancel"))
                        }
                    }
                }
                .listRowBackground(colors.surfaceVariant)
            }

            if sortedSongs.isEmpty && activeDownloadEntries.isEmpty && failedDownloadEntries.isEmpty {
                ContentUnavailableView(
                    "No Offline Downloads",
                    systemImage: "arrow.down.circle",
                    description: Text("Swipe any track in Home or Search to save it for offline lossless playback.")
                )
                .listRowBackground(Color.clear)
            } else if !sortedSongs.isEmpty && filteredSongs.isEmpty {
                ContentUnavailableView(
                    "No Matching Downloads",
                    systemImage: "magnifyingglass",
                    description: Text("Try a different track, artist, or album name.")
                )
                .listRowBackground(Color.clear)
            } else if !filteredSongs.isEmpty {
                if !isSelecting {
                    Section {
                        HStack(spacing: 12) {
                            Button {
                                player.playCollection(filteredSongs, startIndex: 0, shuffle: false)
                            } label: {
                                Label("Play", systemImage: "play.fill")
                            }
                            .buttonStyle(ReChordActionButtonStyle(prominent: true))

                            Button {
                                player.playCollection(filteredSongs, startIndex: 0, shuffle: true)
                            } label: {
                                Label("Shuffle", systemImage: "shuffle")
                            }
                            .buttonStyle(ReChordActionButtonStyle(prominent: false))
                        }
                        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                    }
                    .listRowBackground(Color.clear)
                }

                Section("Downloaded Tracks") {
                    ForEach(Array(filteredSongs.enumerated()), id: \.offset) { index, song in
                        let isSelected = selectedVideoIds.contains(song.videoId)
                        HStack(spacing: 12) {
                            Button {
                                if isSelecting {
                                    if isSelected {
                                        selectedVideoIds.remove(song.videoId)
                                    } else {
                                        selectedVideoIds.insert(song.videoId)
                                    }
                                } else {
                                    player.playCollection(filteredSongs, startIndex: index)
                                }
                            } label: {
                                HStack(spacing: 12) {
                                    if isSelecting {
                                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                            .font(.system(size: 20))
                                            .foregroundStyle(isSelected ? colors.primary : colors.onSurfaceVariant)
                                    }
                                    SongArtworkView(song: song, size: 44, cornerRadius: 8)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(song.title)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(colors.onBackground)
                                            .lineLimit(1)
                                        Text(song.artist)
                                            .font(.caption)
                                            .foregroundStyle(colors.onSurfaceVariant)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 8)
                                    if !isSelecting {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(ReChordPalette.verifiedGreen)
                                            .font(.caption)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if !isSelecting {
                                Menu {
                                    SongActionsMenuItems(
                                        song: song,
                                        player: player,
                                        online: online,
                                        onOpenSongInfo: { infoSong = song }
                                    )
                                } label: {
                                    Image(systemName: "ellipsis")
                                        .font(.system(size: 14, weight: .medium))
                                        .foregroundStyle(colors.onSurfaceVariant)
                                        .frame(width: 30, height: 32)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .onDelete(perform: isSelecting ? nil : { offsets in
                        let visible = filteredSongs
                        for idx in offsets {
                            guard visible.indices.contains(idx) else { continue }
                            downloads.deleteDownload(videoId: visible[idx].videoId)
                        }
                    })
                }
                .listRowBackground(colors.surfaceVariant)
            }
        }
        .scrollContentBackground(.hidden)
        .background(colors.background.ignoresSafeArea())
        .tint(colors.primary)
        .searchable(text: $searchQuery, prompt: "Search Downloads")
        .navigationTitle("Downloads")
        .task(id: bulkToastMessage) {
            guard bulkToastMessage != nil else { return }
            try? await Task.sleep(for: .seconds(3.5))
            if !Task.isCancelled {
                bulkToastMessage = nil
            }
        }
        .toolbar {
            if !sortedSongs.isEmpty {
                if online != nil {
                    ToolbarItem(placement: .primaryAction) {
                        Button(isSelecting ? "Done" : "Select") {
                            isSelecting.toggle()
                            if !isSelecting {
                                selectedVideoIds.removeAll()
                            }
                        }
                    }
                }
                if !isSelecting {
                    ToolbarItem(placement: .primaryAction) {
                        LibrarySortMenuButton(
                            scope: .downloads,
                            availableFields: availableSortFields,
                            selection: Binding(
                                get: { player.settings.downloadsSort },
                                set: { player.settings.downloadsSort = $0 }
                            ),
                            colors: colors
                        )
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if isSelecting, !selectedSongs.isEmpty, online != nil {
                HStack(spacing: 12) {
                    Text("\(selectedSongs.count) selected")
                        .font(.system(size: 14, weight: .semibold).monospacedDigit())
                        .foregroundStyle(colors.onBackground)
                    Spacer()
                    Button {
                        showBulkPlaylistPicker = true
                    } label: {
                        Label(
                            ReChordL10n.string("add_to_playlist", fallback: "Add to playlist"),
                            systemImage: "text.badge.plus"
                        )
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(colors.onPrimary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(colors.primary, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(.ultraThinMaterial)
                .overlay(alignment: .top) {
                    Rectangle().fill(colors.outline).frame(height: 0.5)
                }
            }
        }
        .sheet(isPresented: $showBulkPlaylistPicker) {
            if let online {
                PlaylistPickerSheet(
                    songs: selectedSongs,
                    online: online
                ) { message in
                    bulkToastMessage = message
                    isSelecting = false
                    selectedVideoIds.removeAll()
                }
            }
        }
        .sheet(item: $infoSong) { song in
            SongInfoSheet(song: song)
        }
        .onAppear { recomputeSort() }
        .onChange(of: downloads.records.count) { _, _ in recomputeSort() }
        .onChange(of: downloads.totalStorageBytes) { _, _ in recomputeSort() }
        .onChange(of: player.settings.downloadsSort) { _, _ in recomputeSort() }
        .onChange(of: player.settings.localIgnoreArticles) { _, _ in recomputeSort() }
    }
}
