// ReChordUI — 4-tier Queue management sheet (Now Playing · Playing Next · Up Next · Autoplay)
// with header Shuffle / Repeat / Clear Queue pills, drag-to-reorder, swipe-to-remove, and SongActionsMenu.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordNetwork
import SwiftUI

public struct QueueSheet: View {
    public let player: ReChordPlayerEngine
    public let online: OnlineMusicStore?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @State private var infoSong: Song?
    @State private var showClearQueueConfirm = false

    public init(player: ReChordPlayerEngine, online: OnlineMusicStore? = nil) {
        self.player = player
        self.online = online
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if !player.queue.items.isEmpty {
                    queueHeaderControls
                }

                List {
                    if player.queue.items.isEmpty {
                        ContentUnavailableView(
                            ReChordL10n.string("queue_empty", fallback: "Queue is Empty"),
                            systemImage: "list.bullet",
                            description: Text("Select a song from your library to start playing.")
                        )
                        .listRowBackground(Color.clear)
                    } else {
                        let items = player.queue.items
                        let currentIdx = player.queue.currentIndex ?? -1
                        let visibleIndices = QueueEngine.visibleQueueIndices(
                            itemCount: items.count,
                            currentIndex: player.queue.currentIndex,
                            showHistory: player.settings.showQueueHistory
                        )
                        let visibleRows = visibleIndices.enumerated().map { (pos: $0.offset, realIndex: $0.element, song: items[$0.element]) }

                        ForEach(visibleRows, id: \.song.queueEntryId) { row in
                            let index = row.realIndex
                            let song = row.song
                            let isCurrent = index == currentIdx
                            let headerTitle = tierSectionHeader(at: index, items: items, currentIdx: currentIdx)

                            VStack(alignment: .leading, spacing: 6) {
                                if let headerTitle {
                                    Text(headerTitle.uppercased())
                                        .font(.system(size: 11, weight: .semibold))
                                        .tracking(0.35)
                                        .foregroundStyle(colors.onSurfaceVariant)
                                        .padding(.top, row.pos == 0 ? 2 : 10)
                                }

                                HStack(spacing: 10) {
                                    Button {
                                        player.jumpToQueueIndex(index)
                                    } label: {
                                        HStack(spacing: 12) {
                                            SongArtworkView(song: song, size: 44, cornerRadius: 8)
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(song.title)
                                                    .font(.subheadline.weight(isCurrent ? .bold : .regular))
                                                    .foregroundStyle(colors.onBackground)
                                                    .lineLimit(1)
                                                Text(song.artist)
                                                    .font(.caption)
                                                    .foregroundStyle(colors.onSurfaceVariant)
                                                    .lineLimit(1)
                                            }
                                            Spacer(minLength: 4)
                                            if song.queueTier.isManualQueue && !isCurrent {
                                                QualityBadge(text: "Queued")
                                            }
                                            if isCurrent {
                                                Image(systemName: player.isPlaying ? "waveform" : "pause.fill")
                                                    .foregroundStyle(colors.primary)
                                                    .font(.caption.weight(.semibold))
                                            }
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)

                                    SongRowOverflowButton(
                                        song: song,
                                        player: player,
                                        online: online,
                                        fromQueue: true,
                                        colors: colors,
                                        onRemoveFromQueue: { player.removeFromQueue(at: index) },
                                        onOpenSongInfo: { infoSong = song }
                                    )
                                }
                                .padding(.vertical, 2)
                            }
                            .listRowBackground(isCurrent ? colors.surfaceContainerHigh : colors.surfaceVariant)
                        }
                        .onDelete { offsets in
                            let realIndices = offsets.compactMap { offset in
                                visibleIndices.indices.contains(offset) ? visibleIndices[offset] : nil
                            }
                            for index in realIndices.sorted(by: >) {
                                player.removeFromQueue(at: index)
                            }
                        }
                        .onMove { source, destination in
                            if let first = source.first,
                               let mapped = QueueEngine.mapVisibleMove(
                                   visibleIndices: visibleIndices,
                                   sourceOffset: first,
                                   destinationOffset: destination
                               ) {
                                player.moveQueueItem(from: mapped.from, to: mapped.to)
                            }
                        }
                    }
                }
                .scrollContentBackground(.hidden)
            }
            .background(colors.background.ignoresSafeArea())
            .navigationTitle(ReChordL10n.string("up_next", fallback: "Up Next"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                #if os(iOS)
                ToolbarItem(placement: .topBarLeading) {
                    EditButton()
                }
                #endif
                ToolbarItem(placement: .confirmationAction) {
                    Button(ReChordL10n.string("done", fallback: "Done")) { dismiss() }
                }
            }
            .sheet(item: $infoSong) { song in
                SongInfoSheet(song: song)
            }
            .confirmationDialog(
                ReChordL10n.string("clear_queue", fallback: "Clear Queue"),
                isPresented: $showClearQueueConfirm,
                titleVisibility: .visible
            ) {
                Button(ReChordL10n.string("clear_queue", fallback: "Clear Queue"), role: .destructive) {
                    player.clearQueue()
                }
                Button(ReChordL10n.string("cancel", fallback: "Cancel"), role: .cancel) {}
            } message: {
                Text("Remove all upcoming tracks from the current queue?")
            }
        }
        .tint(colors.primary)
    }

    // MARK: - Header Shuffle / Repeat / Clear Queue Controls

    private var queueHeaderControls: some View {
        HStack(spacing: 10) {
            queuePill(
                title: ReChordL10n.string("shuffle", fallback: "Shuffle"),
                systemImage: "shuffle",
                isActive: player.queue.isShuffled
            ) {
                player.toggleShuffle()
            }

            queuePill(
                title: repeatTitle(player.queue.repeatMode),
                systemImage: player.queue.repeatMode == .one ? "repeat.1" : "repeat",
                isActive: player.queue.repeatMode != .off
            ) {
                player.cycleRepeatMode()
            }

            if player.queue.items.count > 1 {
                queuePill(
                    title: ReChordL10n.string("clear", fallback: "Clear"),
                    systemImage: "trash",
                    isActive: false
                ) {
                    showClearQueueConfirm = true
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func queuePill(title: String, systemImage: String, isActive: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(isActive ? colors.onPrimary : colors.onBackground)
                .frame(maxWidth: .infinity, minHeight: 40)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(isActive ? colors.primary : colors.surfaceVariant)
                )
                .overlay {
                    if !isActive && colors.isAmoled {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .stroke(colors.outline, lineWidth: 0.75)
                    }
                }
        }
        .buttonStyle(.plain)
    }

    private func repeatTitle(_ mode: RepeatMode) -> String {
        switch mode {
        case .off: return ReChordL10n.string("repeat", fallback: "Repeat")
        case .all: return ReChordL10n.string("repeat_all", fallback: "Repeat All")
        case .one: return ReChordL10n.string("repeat_one", fallback: "Repeat One")
        }
    }

    private func tierSectionHeader(at index: Int, items: [Song], currentIdx: Int) -> String? {
        if index == currentIdx {
            return ReChordL10n.string("now_playing", fallback: "Now Playing")
        }
        if index < currentIdx {
            return index == 0 ? "Previously Played" : nil
        }
        let tier = items[index].queueTier
        let prevIsCurrentOrDifferentTier: Bool = {
            if index == currentIdx + 1 { return true }
            return items[index - 1].queueTier != tier
        }()
        guard prevIsCurrentOrDifferentTier else { return nil }
        switch tier {
        case .userQueue: return "Playing Next"
        case .context: return ReChordL10n.string("up_next", fallback: "Up Next")
        case .appendQueue: return "Queued"
        case .autoplay: return ReChordL10n.string("autoplay", fallback: "Autoplay")
        }
    }
}
