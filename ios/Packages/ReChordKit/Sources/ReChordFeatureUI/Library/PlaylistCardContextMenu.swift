// PlaylistCardContextMenu.swift — Reusable context menu & edit sheets for YouTube Music playlist cards
// across LibraryView and LibraryShelfGridView (Android LibraryScreen parity).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordDesignSystem
import ReChordNetwork
import SwiftUI

/// Actions triggered from a playlist card context menu that require modal UI on the host screen.
struct PlaylistCardEditTarget: Identifiable, Hashable {
    let collection: BrowseCollection
    var id: String { collection.browseId }
}

/// Shared context menu items for a YouTube Music playlist card:
/// Play, Shuffle, Play next, Add to queue, Pin/Unpin, and (for owned playlists) Rename, Change cover, Delete.
struct PlaylistCardContextMenuItems: View {
    let collection: BrowseCollection
    let player: ReChordPlayerEngine
    let online: OnlineMusicStore
    let onRename: ((BrowseCollection) -> Void)?
    let onChangeCover: ((BrowseCollection) -> Void)?
    let onDelete: ((BrowseCollection) -> Void)?
    let onNotice: ((String) -> Void)?

    /// False immediately for auto-playlists (`VLLM`, `VL_LM`, `VLSE`), editorial/radio IDs (`RDCLAK`, `OLAK`),
    /// and any playlist previously confirmed as read-only in `online.playlistOwnershipCache`.
    private var canOfferEditActions: Bool {
        guard online.isSignedInToYouTube else { return false }
        if let cached = online.cachedPlaylistOwnership(playlistId: collection.browseId) {
            return cached
        }
        return true
    }

    var body: some View {
        Button {
            enqueue(mode: .play)
        } label: {
            Label(ReChordL10n.string("play", fallback: "Play"), systemImage: "play.fill")
        }

        Button {
            enqueue(mode: .shuffle)
        } label: {
            Label(ReChordL10n.string("shuffle", fallback: "Shuffle"), systemImage: "shuffle")
        }

        Button {
            enqueue(mode: .playNext)
        } label: {
            Label(ReChordL10n.string("play_next", fallback: "Play next"), systemImage: "text.insert")
        }

        Button {
            enqueue(mode: .addToQueue)
        } label: {
            Label(ReChordL10n.string("add_to_queue", fallback: "Add to queue"), systemImage: "text.append")
        }

        Divider()

        Button {
            player.settings.togglePinnedPlaylist(collection.browseId)
        } label: {
            let pinned = player.settings.isPlaylistPinned(collection.browseId)
            Label(
                pinned
                    ? ReChordL10n.string("unpin_playlist", fallback: "Unpin playlist")
                    : ReChordL10n.string("pin_playlist", fallback: "Pin playlist"),
                systemImage: pinned ? "pin.slash" : "pin"
            )
        }

        if canOfferEditActions {
            if let onRename {
                Divider()
                Button {
                    verifyOwnershipThen { onRename(collection) }
                } label: {
                    Label(
                        ReChordL10n.string("rename_playlist", fallback: "Rename playlist"),
                        systemImage: "pencil"
                    )
                }
            }
            if let onChangeCover {
                Button {
                    verifyOwnershipThen { onChangeCover(collection) }
                } label: {
                    Label(
                        ReChordL10n.string("change_cover", fallback: "Change cover"),
                        systemImage: "photo.badge.plus"
                    )
                }
            }
            if let onDelete {
                Button(role: .destructive) {
                    verifyOwnershipThen { onDelete(collection) }
                } label: {
                    Label(
                        ReChordL10n.string("delete_playlist", fallback: "Delete playlist"),
                        systemImage: "trash"
                    )
                }
            }
        }
    }

    /// Confirms ownership before opening Rename/Change Cover/Delete dialogs so saved third-party
    /// playlists never present destructive dialogs or fail with HTTP 403.
    private func verifyOwnershipThen(_ action: @escaping () -> Void) {
        let browseId = collection.browseId
        if online.cachedPlaylistOwnership(playlistId: browseId) == true {
            action()
            return
        }
        let store = online
        let notice = onNotice
        Task { @MainActor in
            let owned = await store.verifyPlaylistOwned(playlistId: browseId)
            if owned {
                action()
            } else {
                notice?(
                    ReChordL10n.string(
                        "playlist_cover_refused",
                        fallback: "YouTube Music refused to change this cover. You can only change covers on playlists you own, and Brand channels may need a fresh sign-in."
                    )
                )
            }
        }
    }

    private enum EnqueueMode {
        case play
        case shuffle
        case playNext
        case addToQueue
    }

    private func enqueue(mode: EnqueueMode) {
        let browseId = collection.browseId
        let store = online
        let engine = player
        let notice = onNotice
        Task { @MainActor in
            do {
                let songs: [Song]
                if browseId == "VLLM" || browseId == "VL_LM", !store.youtubeLikedSongs.isEmpty {
                    songs = store.youtubeLikedSongs
                } else {
                    songs = try await store.fetchCollectionSongs(browseId: browseId, maxPages: 2)
                }
                guard !songs.isEmpty else {
                    notice?(ReChordL10n.string("no_songs_found", fallback: "No songs found"))
                    return
                }
                switch mode {
                case .play:
                    engine.playCollection(songs, startIndex: 0)
                case .shuffle:
                    engine.playCollection(songs, startIndex: 0, shuffle: true)
                case .playNext:
                    for song in songs.reversed() {
                        engine.playNext(song)
                    }
                    notice?(ReChordL10n.string("added_to_play_next", fallback: "Playing next"))
                case .addToQueue:
                    for song in songs {
                        engine.addToQueue(song)
                    }
                    notice?(ReChordL10n.string("added_to_queue", fallback: "Added to queue"))
                }
            } catch {
                notice?(error.localizedDescription)
            }
        }
    }
}

/// ViewModifier attaching Rename alert, Change Cover crop sheet, and Delete confirmation alert
/// for playlist card context menu actions.
struct PlaylistCardEditSheetsModifier: ViewModifier {
    let online: OnlineMusicStore
    @Binding var renameTarget: PlaylistCardEditTarget?
    @Binding var renameDraft: String
    @Binding var coverTarget: PlaylistCardEditTarget?
    @Binding var deleteTarget: PlaylistCardEditTarget?
    let onNotice: ((String) -> Void)?

    func body(content: Content) -> some View {
        content
            .alert(
                ReChordL10n.string("rename_playlist", fallback: "Rename playlist"),
                isPresented: Binding(
                    get: { renameTarget != nil },
                    set: { if !$0 { renameTarget = nil } }
                ),
                presenting: renameTarget
            ) { target in
                TextField(
                    ReChordL10n.string("playlist_title_placeholder", fallback: "Playlist title"),
                    text: $renameDraft
                )
                Button(ReChordL10n.string("save", fallback: "Save")) {
                    let nextTitle = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    renameTarget = nil
                    guard !nextTitle.isEmpty else { return }
                    Task { @MainActor in
                        do {
                            try await online.renameOnlinePlaylist(
                                playlistId: target.collection.browseId,
                                title: nextTitle
                            )
                            onNotice?(ReChordL10n.string("playlist_renamed", fallback: "Renamed playlist"))
                        } catch {
                            onNotice?(BrowseCollectionDetailView.friendlyPlaylistErrorMessage(for: error))
                        }
                    }
                }
                Button(ReChordL10n.string("cancel", fallback: "Cancel"), role: .cancel) {
                    renameTarget = nil
                }
            }
            .sheet(item: $coverTarget) { target in
                SquareCropSheet(playlistTitle: target.collection.title) { jpegData in
                    do {
                        _ = try await online.uploadOnlinePlaylistCover(
                            playlistId: target.collection.browseId,
                            jpegData: jpegData
                        )
                        onNotice?(ReChordL10n.string("cover_updated", fallback: "Cover updated"))
                    } catch {
                        throw InnerTubeError.unplayable(
                            BrowseCollectionDetailView.friendlyPlaylistErrorMessage(for: error)
                        )
                    }
                }
            }
            .alert(
                ReChordL10n.string("delete_playlist", fallback: "Delete playlist"),
                isPresented: Binding(
                    get: { deleteTarget != nil },
                    set: { if !$0 { deleteTarget = nil } }
                ),
                presenting: deleteTarget
            ) { target in
                Button(ReChordL10n.string("delete", fallback: "Delete"), role: .destructive) {
                    deleteTarget = nil
                    Task { @MainActor in
                        do {
                            try await online.deleteOnlinePlaylist(playlistId: target.collection.browseId)
                            onNotice?(ReChordL10n.string("playlist_deleted", fallback: "Playlist deleted"))
                        } catch {
                            onNotice?(BrowseCollectionDetailView.friendlyPlaylistErrorMessage(for: error))
                        }
                    }
                }
                Button(ReChordL10n.string("cancel", fallback: "Cancel"), role: .cancel) {
                    deleteTarget = nil
                }
            } message: { target in
                Text(
                    ReChordL10n.format(
                        "delete_playlist_confirm_message",
                        fallback: "Delete \"%@\" from YouTube Music? This cannot be undone.",
                        target.collection.title
                    )
                )
            }
    }
}
