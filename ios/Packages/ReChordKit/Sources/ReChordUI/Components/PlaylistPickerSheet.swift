// ReChordUI — Add-to-Playlist picker sheet with deterministic duplicate detection
// (Upstream v1.31.0 PlaylistPickerDialog + PlaylistMembershipIndex parity).
// Monochrome Liquid Glass sheet grammar across Light / Dark / AMOLED Black.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordCore
import ReChordNetwork
import SwiftUI

/// Presents the user's YouTube Music playlists for single-track or bulk add,
/// flagging playlists that already contain the track(s) and confirming before duplicating.
public struct PlaylistPickerSheet: View {
    public let songs: [Song]
    public let online: OnlineMusicStore
    public var onCompleted: ((String) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    @State private var isLoadingPlaylists = false
    @State private var isSubmitting = false
    @State private var pendingDuplicateTarget: BrowseCollection?
    @State private var pendingDuplicateCount = 0
    @State private var errorMessage: String?

    public init(
        songs: [Song],
        online: OnlineMusicStore,
        onCompleted: ((String) -> Void)? = nil
    ) {
        self.songs = songs
        self.online = online
        self.onCompleted = onCompleted
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private var playlists: [BrowseCollection] {
        online.userEditablePlaylists
    }

    private var videoIds: [String] {
        songs.map(\.videoId).filter { !$0.isEmpty }
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    if !online.isSignedInToYouTube {
                        ContentUnavailableView(
                            ReChordL10n.string("not_signed_in", fallback: "Not signed in"),
                            systemImage: "person.crop.circle.badge.exclamationmark",
                            description: Text("Sign in to your YouTube Music account in Settings to add tracks to your playlists.")
                        )
                        .padding(.top, 48)
                    } else if isLoadingPlaylists && playlists.isEmpty {
                        ProgressView()
                            .tint(colors.primary)
                            .padding(.top, 56)
                    } else if playlists.isEmpty {
                        ContentUnavailableView(
                            ReChordL10n.string("no_playlists", fallback: "No playlists yet"),
                            systemImage: "music.note.list",
                            description: Text("Create a playlist in Library to start saving tracks.")
                        )
                        .padding(.top, 48)
                    } else {
                        ReChordSettingsGroup(
                            header: songs.count == 1
                                ? songs[0].title
                                : "\(songs.count) tracks selected",
                            topSpacing: 14,
                            colors: colors
                        ) {
                            ForEach(Array(playlists.enumerated()), id: \.element.id) { index, playlist in
                                if index > 0 {
                                    ReChordRowDivider(startInset: 16, colors: colors)
                                }
                                let canonicalId = InnerTubeClient.canonicalPlaylistId(playlist.browseId)
                                let dupCount = online.playlistMembership.duplicateCount(
                                    of: videoIds,
                                    in: canonicalId
                                )
                                Button {
                                    handleTap(playlist: playlist, duplicateCount: dupCount)
                                } label: {
                                    HStack(spacing: 12) {
                                        SongArtworkView(
                                            remoteURL: playlist.thumbnailURL,
                                            size: 46,
                                            cornerRadius: 8,
                                            placeholderSymbol: "music.note.list"
                                        )
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(playlist.title)
                                                .font(.system(size: 16, weight: .medium))
                                                .foregroundStyle(colors.onBackground)
                                                .lineLimit(1)

                                            if dupCount > 0 {
                                                Text(duplicateBadgeText(dupCount: dupCount))
                                                    .font(.system(size: 12.5, weight: .medium))
                                                    .foregroundStyle(colors.onSurfaceVariant)
                                                    .lineLimit(1)
                                            } else if !playlist.subtitle.isEmpty {
                                                Text(playlist.subtitle)
                                                    .font(.system(size: 12.5))
                                                    .foregroundStyle(colors.onSurfaceVariant)
                                                    .lineLimit(1)
                                            }
                                        }
                                        Spacer(minLength: 8)
                                        if dupCount > 0 {
                                            Image(systemName: "checkmark.circle.fill")
                                                .font(.system(size: 16))
                                                .foregroundStyle(colors.onSurfaceVariant)
                                        }
                                    }
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 10)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(isSubmitting)
                            }
                        }
                    }

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.system(size: 13))
                            .foregroundStyle(ReChordPalette.accentRed)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 20)
                            .padding(.top, 12)
                    }
                }
                .padding(.bottom, 24)
            }
            .background(colors.background.ignoresSafeArea())
            .navigationTitle(ReChordL10n.string("add_to_playlist", fallback: "Add to playlist"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(ReChordL10n.string("cancel", fallback: "Cancel")) {
                        dismiss()
                    }
                }
            }
        }
        .tint(colors.primary)
        .presentationDetents([.medium, .large])
        .alert(
            ReChordL10n.string("duplicate_song_title", fallback: "Already in playlist"),
            isPresented: Binding(
                get: { pendingDuplicateTarget != nil },
                set: { if !$0 { pendingDuplicateTarget = nil } }
            )
        ) {
            if let target = pendingDuplicateTarget {
                if songs.count > 1 && pendingDuplicateCount < songs.count {
                    Button(ReChordL10n.string("skip_duplicates", fallback: "Skip duplicates")) {
                        let canonical = InnerTubeClient.canonicalPlaylistId(target.browseId)
                        let freshIds = Set(online.playlistMembership.nonDuplicateVideoIds(from: videoIds, for: canonical))
                        let filtered = songs.filter { freshIds.contains($0.videoId) }
                        pendingDuplicateTarget = nil
                        commitAdd(to: target, selectedSongs: filtered)
                    }
                }
                Button(ReChordL10n.string("add_anyway", fallback: "Add anyway")) {
                    pendingDuplicateTarget = nil
                    commitAdd(to: target, selectedSongs: songs)
                }
            }
            Button(ReChordL10n.string("cancel", fallback: "Cancel"), role: .cancel) {
                pendingDuplicateTarget = nil
            }
        } message: {
            if let target = pendingDuplicateTarget {
                if songs.count == 1 {
                    Text("\"\(songs[0].title)\" is already in \(target.title).")
                } else {
                    Text("\(pendingDuplicateCount) of \(songs.count) tracks are already in \(target.title).")
                }
            }
        }
        .task {
            guard online.isSignedInToYouTube else { return }
            if online.userEditablePlaylists.isEmpty {
                isLoadingPlaylists = true
                await online.loadLibrary(force: false)
                isLoadingPlaylists = false
            }
        }
    }

    private func duplicateBadgeText(dupCount: Int) -> String {
        if songs.count == 1 {
            return ReChordL10n.string("already_in_playlist", fallback: "Already in playlist")
        }
        return "\(dupCount) of \(songs.count) already in playlist"
    }

    private func handleTap(playlist: BrowseCollection, duplicateCount: Int) {
        if duplicateCount > 0 {
            pendingDuplicateCount = duplicateCount
            pendingDuplicateTarget = playlist
        } else {
            commitAdd(to: playlist, selectedSongs: songs)
        }
    }

    private func commitAdd(to playlist: BrowseCollection, selectedSongs: [Song]) {
        guard !selectedSongs.isEmpty else {
            dismiss()
            return
        }
        isSubmitting = true
        errorMessage = nil
        Task {
            defer { isSubmitting = false }
            do {
                try await online.addSongsToOnlinePlaylist(
                    playlistId: playlist.browseId,
                    songs: selectedSongs
                )
                let msg = selectedSongs.count == 1
                    ? "Added to \(playlist.title)"
                    : "Added \(selectedSongs.count) tracks to \(playlist.title)"
                onCompleted?(msg)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
