// BrowseCollectionDetailView+PlaylistActions.swift — Playlist pagination, dynamic summary, reordering,
// selection action bar, and owned-playlist management sheets/alerts.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordDesignSystem
import ReChordNetwork
import SwiftUI

/// Stable per-row identity for `ForEach` so `.onMove` reordering and duplicate tracks never collide.
struct PlaylistTrackRowEntry: Identifiable {
    let id: String
    let index: Int
    let song: Song
}

extension BrowseCollectionDetailView {
    /// Builds stable per-row entries for `displayedSongs` (uses `setVideoId` when present, otherwise
    /// disambiguates duplicate `song.id` values with an occurrence counter).
    var displayedSongEntries: [PlaylistTrackRowEntry] {
        var counts: [String: Int] = [:]
        return displayedSongs.enumerated().map { idx, song in
            let base = song.setVideoId ?? song.id
            let occurrence = counts[base, default: 0]
            counts[base] = occurrence + 1
            let rowId = occurrence == 0 ? base : "\(base)#\(occurrence)"
            return PlaylistTrackRowEntry(id: rowId, index: idx, song: song)
        }
    }

    /// Dynamic subtitle for playlists (`Playlist · N tracks · Xh Ym`), falling back to the initial
    /// collection subtitle for albums, artists, or while the initial playlist fetch is in flight.
    var effectiveHeaderSubtitle: String {
        if collection.kind == .playlist && (!isLoading || !songs.isEmpty) {
            let totalDuration = songs.compactMap(\.durationSeconds)
                .filter { $0.isFinite && $0 > 0 }
                .reduce(0, +)
            return PlaylistTrackCountParser.formatPlaylistSubtitle(
                trackCount: songs.count,
                hasMore: continuationToken != nil,
                totalDurationSeconds: totalDuration,
                prefix: ReChordL10n.string("playlist_label", fallback: "Playlist")
            )
        }
        return collection.subtitle
    }

    /// True when tracks in this playlist can be reordered directly via YouTube Music `ACTION_MOVE_VIDEO_BEFORE`.
    var canReorderPlaylist: Bool {
        isEditableOnlinePlaylist
            && !userAppliedSort
            && trimmedSearchQuery.isEmpty
            && !isSelecting
            && songs.count > 1
            && songs.allSatisfy { ($0.setVideoId ?? "").isEmpty == false }
    }

    func syncLibraryTrackCountIfPlaylist() {
        guard collection.kind == .playlist else { return }
        online.syncPlaylistTrackCount(
            playlistId: collection.browseId,
            count: songs.count,
            hasMore: continuationToken != nil
        )
    }

    /// Loads the next continuation page for playlists with >100 tracks (bounded by `seenContinuationTokens`).
    func loadMorePlaylistSongs() {
        guard collection.kind == .playlist,
              !isLoadingMoreSongs,
              let token = continuationToken,
              !token.isEmpty,
              seenContinuationTokens.insert(token).inserted else {
            return
        }
        isLoadingMoreSongs = true
        Task { @MainActor in
            defer { isLoadingMoreSongs = false }
            do {
                let nextPage = try await online.loadPlaylistContinuation(token: token)
                var seenKeys = Set(songs.map { selectionKey(for: $0) })
                var appended: [Song] = []
                for song in nextPage.songs {
                    let key = selectionKey(for: song)
                    if seenKeys.insert(key).inserted {
                        appended.append(song)
                    }
                }
                if !appended.isEmpty {
                    songs.append(contentsOf: appended)
                    online.recordPlaylistMembership(playlistId: collection.browseId, songs: songs)
                    recomputeSort()
                }
                if let nextToken = nextPage.continuationToken,
                   !nextToken.isEmpty,
                   !seenContinuationTokens.contains(nextToken),
                   !appended.isEmpty {
                    continuationToken = nextToken
                } else {
                    continuationToken = nil
                }
                syncLibraryTrackCountIfPlaylist()
            } catch {
                continuationToken = nil
            }
        }
    }

    func removeSongFromPlaylist(_ song: Song) {
        guard isEditableOnlinePlaylist else { return }
        let targetKey = selectionKey(for: song)
        let previousSongs = songs
        songs.removeAll { selectionKey(for: $0) == targetKey }
        recomputeSort()
        syncLibraryTrackCountIfPlaylist()
        Task { @MainActor in
            do {
                try await online.removeSongFromOnlinePlaylist(playlistId: collection.browseId, song: song)
                statusBanner = ReChordL10n.string("removed_from_playlist", fallback: "Removed from playlist")
            } catch {
                songs = previousSongs
                recomputeSort()
                syncLibraryTrackCountIfPlaylist()
                statusBanner = error.localizedDescription
            }
        }
    }

    func removeSelectedSongsFromPlaylist() {
        guard isEditableOnlinePlaylist else { return }
        let chosen = selectedSongs
        guard !chosen.isEmpty else { return }
        let keysToRemove = Set(chosen.map { selectionKey(for: $0) })
        let previousSongs = songs
        songs.removeAll { keysToRemove.contains(selectionKey(for: $0)) }
        recomputeSort()
        syncLibraryTrackCountIfPlaylist()
        exitSelection()
        Task { @MainActor in
            var failedKeys: Set<String> = []
            var firstError: Error?
            for song in chosen {
                do {
                    try await online.removeSongFromOnlinePlaylist(playlistId: collection.browseId, song: song)
                } catch {
                    failedKeys.insert(selectionKey(for: song))
                    if firstError == nil { firstError = error }
                }
            }
            if !failedKeys.isEmpty {
                let restored = previousSongs.filter { failedKeys.contains(selectionKey(for: $0)) }
                songs.append(contentsOf: restored)
                recomputeSort()
                syncLibraryTrackCountIfPlaylist()
                statusBanner = firstError?.localizedDescription
            } else {
                statusBanner = ReChordL10n.string("removed_from_playlist", fallback: "Removed from playlist")
            }
        }
    }

    /// Reorders a single moved track via `ACTION_MOVE_VIDEO_BEFORE` with optimistic UI update
    /// and generation-guarded rollback on error.
    func movePlaylistSongs(from source: IndexSet, to destination: Int) {
        guard canReorderPlaylist, source.count == 1, let fromIndex = source.first else { return }
        guard songs.indices.contains(fromIndex) else { return }
        let previousSongs = songs
        let movedSong = songs[fromIndex]
        guard let setVideoId = movedSong.setVideoId, !setVideoId.isEmpty else { return }

        var updated = songs
        updated.move(fromOffsets: source, toOffset: destination)
        guard updated != previousSongs else { return }

        let targetIndex = updated.firstIndex(where: { selectionKey(for: $0) == selectionKey(for: movedSong) })
        let nextIndex = targetIndex.map { $0 + 1 }
        let movedBeforeSetVideoId: String?
        if let nextIndex, updated.indices.contains(nextIndex) {
            movedBeforeSetVideoId = updated[nextIndex].setVideoId
        } else {
            // Never pass `nil` while unloaded continuation pages remain — YouTube would move the track
            // past all unloaded pages to the very end of the remote playlist.
            if continuationToken != nil {
                statusBanner = ReChordL10n.string("load_more_songs", fallback: "Load more songs")
                return
            }
            movedBeforeSetVideoId = nil
        }

        reorderGeneration &+= 1
        let activeGeneration = reorderGeneration
        songs = updated
        recomputeSort()

        Task { @MainActor in
            do {
                try await online.reorderOnlinePlaylistSong(
                    playlistId: collection.browseId,
                    setVideoId: setVideoId,
                    movedBeforeSetVideoId: movedBeforeSetVideoId
                )
            } catch {
                if reorderGeneration == activeGeneration {
                    songs = previousSongs
                    recomputeSort()
                }
                statusBanner = error.localizedDescription
            }
        }
    }

    /// Maps InnerTube errors into localized user-friendly messages (including HTTP 403 cover refusals).
    static func friendlyPlaylistErrorMessage(for error: Error) -> String {
        if let ytError = error as? InnerTubeError, ytError == .playlistCoverRefused {
            return ReChordL10n.string(
                "playlist_cover_refused",
                fallback: "YouTube Music refused to change this cover. You can only change covers on playlists you own, and Brand channels may need a fresh sign-in."
            )
        }
        return error.localizedDescription
    }

    @ViewBuilder
    func collectionSelectionBar(colors: ReChordColors) -> some View {
        let chosen = selectedSongs
        let disabled = chosen.isEmpty
        HStack(spacing: 10) {
            selectionBarPill(
                title: ReChordL10n.string("play_next", fallback: "Play next"),
                systemImage: "text.insert",
                colors: colors,
                isDestructive: false
            ) {
                for song in chosen.reversed() {
                    player.playNext(song)
                }
                exitSelection()
            }
            .disabled(disabled)
            .opacity(disabled ? 0.45 : 1.0)

            selectionBarPill(
                title: ReChordL10n.string("add_to_playlist", fallback: "Add to playlist"),
                systemImage: "text.badge.plus",
                colors: colors,
                isDestructive: false
            ) {
                bulkPlaylistSongs = chosen
            }
            .disabled(disabled)
            .opacity(disabled ? 0.45 : 1.0)

            if isEditableOnlinePlaylist {
                selectionBarPill(
                    title: ReChordL10n.string("remove", fallback: "Remove"),
                    systemImage: "trash",
                    colors: colors,
                    isDestructive: true
                ) {
                    showBulkRemoveConfirm = true
                }
                .disabled(disabled)
                .opacity(disabled ? 0.45 : 1.0)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(colors.background.overlay(alignment: .top) {
            Rectangle().fill(colors.outline.opacity(0.45)).frame(height: 0.5)
        })
    }

    private func selectionBarPill(
        title: String,
        systemImage: String,
        colors: ReChordColors,
        isDestructive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(isDestructive ? colors.onPrimary : colors.onBackground)
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 40)
                .padding(.horizontal, 8)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(isDestructive ? colors.primary : colors.surfaceVariant)
                )
        }
        .buttonStyle(.plain)
    }
}
