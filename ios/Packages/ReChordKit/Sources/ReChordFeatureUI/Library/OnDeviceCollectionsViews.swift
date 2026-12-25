// LibraryView — On Device collection model, detail view & Show All grid.
import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordNetwork
import ReChordDesignSystem
import SwiftUI

struct OnDeviceCollection: Identifiable, Hashable {
    let id: String
    let title: String
    let subtitle: String
    let artworkSong: Song?
    let songs: [Song]
    let importedPlaylistId: String?
}

// MARK: - On Device Collection Detail & Show All Grid

struct OnDeviceCollectionDetailView: View {
    let collection: OnDeviceCollection
    let player: ReChordPlayerEngine
    let online: OnlineMusicStore

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @State private var infoSong: Song?
    @State private var showDeleteConfirm = false

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    var body: some View {
        List {
            Section {
                VStack(spacing: 14) {
                    SongArtworkView(song: collection.artworkSong, size: 184, cornerRadius: 14)
                        .shadow(color: .black.opacity(0.28), radius: 16, y: 8)
                    VStack(spacing: 4) {
                        Text(collection.title)
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(colors.onBackground)
                            .multilineTextAlignment(.center)
                        Text(collection.subtitle)
                            .font(.system(size: 13.5))
                            .foregroundStyle(colors.onSurfaceVariant)
                    }
                    HStack(spacing: 12) {
                        Button {
                            player.playCollection(collection.songs, startIndex: 0, shuffle: false)
                        } label: {
                            Label("Play", systemImage: "play.fill")
                        }
                        .buttonStyle(ReChordActionButtonStyle(prominent: true))

                        Button {
                            player.playCollection(collection.songs, startIndex: 0, shuffle: true)
                        } label: {
                            Label("Shuffle", systemImage: "shuffle")
                        }
                        .buttonStyle(ReChordActionButtonStyle(prominent: false))
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }
            .listRowBackground(Color.clear)

            Section("\(collection.songs.count) tracks") {
                ForEach(Array(collection.songs.enumerated()), id: \.offset) { index, song in
                    HStack(spacing: 12) {
                        Button {
                            player.playCollection(collection.songs, startIndex: index)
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
                                Spacer(minLength: 8)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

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
                                .frame(width: 32, height: 32)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .listRowBackground(colors.surfaceVariant)
        }
        .scrollContentBackground(.hidden)
        .background(colors.background.ignoresSafeArea())
        .navigationTitle(collection.title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            if collection.importedPlaylistId != nil {
                ToolbarItem(placement: .primaryAction) {
                    Button(role: .destructive) {
                        showDeleteConfirm = true
                    } label: {
                        Image(systemName: "trash")
                    }
                    .accessibilityLabel(ReChordL10n.string("delete", fallback: "Delete"))
                }
            }
        }
        .confirmationDialog(
            ReChordL10n.string("delete_playlist", fallback: "Delete playlist"),
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            if let importedId = collection.importedPlaylistId {
                Button(ReChordL10n.string("delete", fallback: "Delete"), role: .destructive) {
                    online.importedPlaylists.deletePlaylist(id: importedId)
                    dismiss()
                }
            }
            Button(ReChordL10n.string("cancel", fallback: "Cancel"), role: .cancel) {}
        } message: {
            Text(collection.title)
        }
        .sheet(item: $infoSong) { song in
            SongInfoSheet(song: song)
        }
    }
}

struct OnDeviceAllCollectionsView: View {
    let collections: [OnDeviceCollection]
    let player: ReChordPlayerEngine
    let online: OnlineMusicStore

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @State private var query = ""
    @State private var selectedCollection: OnDeviceCollection?

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private var liveCollections: [OnDeviceCollection] {
        let validImportedIds = Set(online.importedPlaylists.playlists.map(\.id))
        return collections.filter { col in
            guard let importedId = col.importedPlaylistId else { return true }
            return validImportedIds.contains(importedId)
        }
    }

    private var filtered: [OnDeviceCollection] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return liveCollections }
        return liveCollections.filter {
            $0.title.localizedCaseInsensitiveContains(trimmed)
                || $0.subtitle.localizedCaseInsensitiveContains(trimmed)
        }
    }

    private let columns = [
        GridItem(.adaptive(minimum: 156, maximum: 220), spacing: 14)
    ]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 18) {
                ForEach(filtered) { col in
                    Button {
                        selectedCollection = col
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            GeometryReader { geo in
                                SongArtworkView(song: col.artworkSong, size: geo.size.width, cornerRadius: 10)
                            }
                            .aspectRatio(1, contentMode: .fit)

                            Text(col.title)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(colors.onBackground)
                                .lineLimit(1)
                            Text(col.subtitle)
                                .font(.system(size: 12.5))
                                .foregroundStyle(colors.onSurfaceVariant)
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(16)
        }
        .background(colors.background.ignoresSafeArea())
        .searchable(text: $query, prompt: "Search On device")
        .navigationTitle(ReChordL10n.string("on_device", fallback: "On device"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .navigationDestination(item: $selectedCollection) { col in
            OnDeviceCollectionDetailView(collection: col, player: player, online: online)
        }
    }
}
