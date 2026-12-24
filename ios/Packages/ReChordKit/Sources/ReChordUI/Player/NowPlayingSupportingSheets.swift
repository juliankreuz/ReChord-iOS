// ReChordUI — Inline Now Playing Queue pane, AutoMix Overview sheet,
// Artist/Album quick-browse sheet, and native iOS share presenter.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordNetwork
import SwiftUI
#if os(iOS)
import UIKit
#endif

// MARK: - Inline Queue Pane (Android NowPlayingScreen.kt PlayerPane.Queue Parity)

public struct InlineQueuePaneView: View {
    public let player: ReChordPlayerEngine
    public let online: OnlineMusicStore?
    public let onOpenSongInfo: (Song) -> Void

    @State private var isReordering = false

    public init(
        player: ReChordPlayerEngine,
        online: OnlineMusicStore? = nil,
        onOpenSongInfo: @escaping (Song) -> Void
    ) {
        self.player = player
        self.online = online
        self.onOpenSongInfo = onOpenSongInfo
    }

    public var body: some View {
        let items = player.queue.items
        let currentIdx = player.queue.currentIndex ?? -1
        let visibleIndices = QueueEngine.visibleQueueIndices(
            itemCount: items.count,
            currentIndex: player.queue.currentIndex,
            showHistory: player.settings.showQueueHistory
        )
        let visibleRows = visibleIndices.enumerated().map { (pos: $0.offset, realIndex: $0.element, song: items[$0.element]) }

        Group {
            if items.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 32, weight: .light))
                        .foregroundStyle(.white.opacity(0.45))
                    Text(ReChordL10n.string("queue_empty", fallback: "Queue is Empty"))
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.82))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 6) {
                    if visibleRows.count > 1 {
                        HStack {
                            Spacer()
                            Button {
                                ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
                                withAnimation(.snappy(duration: 0.2)) {
                                    isReordering.toggle()
                                }
                            } label: {
                                Label(
                                    isReordering
                                        ? ReChordL10n.string("done", fallback: "Done")
                                        : ReChordL10n.string("reorder", fallback: "Reorder"),
                                    systemImage: isReordering ? "checkmark" : "line.3.horizontal"
                                )
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.88))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(
                                    Capsule().fill(Color.white.opacity(isReordering ? 0.22 : 0.10))
                                )
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 4)
                    }

                    List {
                        ForEach(visibleRows, id: \.song.queueEntryId) { row in
                            let index = row.realIndex
                            let song = row.song
                            let isCurrent = index == currentIdx
                            VStack(alignment: .leading, spacing: 4) {
                                if let header = tierHeader(at: index, items: items, currentIdx: currentIdx) {
                                    Text(header.uppercased())
                                        .font(.system(size: 11, weight: .semibold))
                                        .tracking(0.4)
                                        .foregroundStyle(.white.opacity(0.52))
                                        .padding(.top, row.pos == 0 ? 4 : 10)
                                        .padding(.bottom, 2)
                                        .padding(.horizontal, 4)
                                }

                                HStack(spacing: 12) {
                                    Button {
                                        ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
                                        player.jumpToQueueIndex(index)
                                    } label: {
                                        HStack(spacing: 12) {
                                            SongArtworkView(song: song, size: 46, cornerRadius: 8)
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(song.title)
                                                    .font(.system(size: 15, weight: isCurrent ? .bold : .medium))
                                                    .foregroundStyle(.white)
                                                    .lineLimit(1)
                                                Text(song.artist)
                                                    .font(.system(size: 13))
                                                    .foregroundStyle(.white.opacity(0.64))
                                                    .lineLimit(1)
                                            }
                                            Spacer(minLength: 4)
                                            if isCurrent {
                                                Image(systemName: player.isPlaying ? "waveform" : "pause.fill")
                                                    .font(.system(size: 12, weight: .semibold))
                                                    .foregroundStyle(.white)
                                            }
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)

                                    if !isReordering {
                                        Button {
                                            ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
                                            player.removeFromQueue(at: index)
                                        } label: {
                                            Image(systemName: "xmark")
                                                .font(.system(size: 12, weight: .semibold))
                                                .foregroundStyle(.white.opacity(0.48))
                                                .frame(width: 44, height: 44)
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel("Remove \(song.title) from Queue")
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(
                                    isCurrent ? Color.white.opacity(0.14) : Color.white.opacity(0.05),
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                )
                            }
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(top: 3, leading: 0, bottom: 3, trailing: 0))
                        }
                        .onMove { sourceOffsets, destination in
                            guard let fromOffset = sourceOffsets.first,
                                  let mapped = QueueEngine.mapVisibleMove(
                                      visibleIndices: visibleIndices,
                                      sourceOffset: fromOffset,
                                      destinationOffset: destination
                                  ) else { return }
                            player.moveQueueItem(from: mapped.from, to: mapped.to)
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .scrollIndicators(.hidden)
                    #if os(iOS)
                    .environment(\.editMode, .constant(isReordering ? .active : .inactive))
                    #endif
                }
            }
        }
    }

    private func tierHeader(at index: Int, items: [Song], currentIdx: Int) -> String? {
        if index == currentIdx { return "Now Playing" }
        if index == currentIdx + 1 { return "Playing Next" }
        return nil
    }
}

// MARK: - AutoMix Overview Sheet (Android SongActionsMenu "AutoMix overview" Parity)

public struct AutoMixOverviewSheet: View {
    public let player: ReChordPlayerEngine
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    public init(player: ReChordPlayerEngine) {
        self.player = player
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    public var body: some View {
        NavigationStack {
            List {
                Section("Transition Engine") {
                    LabeledContent("Crossfade") {
                        Text(player.settings.crossfadeSeconds > 0.1
                             ? String(format: "%.1f s", player.settings.crossfadeSeconds)
                             : "Off")
                            .monospacedDigit()
                            .foregroundStyle(colors.onSurfaceVariant)
                    }
                    LabeledContent("Gapless Playback") {
                        Text(player.settings.gaplessPlayback ? "On" : "Off")
                            .foregroundStyle(colors.onSurfaceVariant)
                    }
                    LabeledContent("Skip Silence") {
                        Text(player.settings.skipSilence ? "On" : "Off")
                            .foregroundStyle(colors.onSurfaceVariant)
                    }
                }
                .listRowBackground(colors.surfaceVariant)

                Section("Upcoming Queue Transitions") {
                    let currentIdx = player.queue.currentIndex ?? -1
                    let upcoming = currentIdx >= 0 && currentIdx + 1 < player.queue.items.count
                        ? Array(player.queue.items[(currentIdx + 1)..<min(player.queue.items.count, currentIdx + 6)])
                        : []

                    if upcoming.isEmpty {
                        Text("No upcoming tracks in queue.")
                            .foregroundStyle(colors.onSurfaceVariant)
                    } else {
                        ForEach(upcoming) { nextSong in
                            HStack(spacing: 12) {
                                SongArtworkView(song: nextSong, size: 40, cornerRadius: 7)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(nextSong.title)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(colors.onBackground)
                                        .lineLimit(1)
                                    Text(nextSong.artist)
                                        .font(.caption)
                                        .foregroundStyle(colors.onSurfaceVariant)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Text(player.settings.crossfadeSeconds > 0.1 ? "Blend" : "Gapless")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(colors.onSurfaceVariant)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(colors.surfaceContainerHigh, in: Capsule())
                            }
                        }
                    }
                }
                .listRowBackground(colors.surfaceVariant)
            }
            .scrollContentBackground(.hidden)
            .background(colors.background.ignoresSafeArea())
            .navigationTitle(ReChordL10n.string("automix_overview", fallback: "AutoMix overview"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .tint(colors.primary)
        .presentationDetents([.medium, .large])
    }
}

// MARK: - Quick Artist / Album Browse Sheet from Now Playing

public struct NowPlayingRelatedTracksSheet: View {
    public let title: String
    public let query: String
    public let player: ReChordPlayerEngine
    public let online: OnlineMusicStore?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @State private var tracks: [Song] = []
    @State private var isLoading = true

    public init(title: String, query: String, player: ReChordPlayerEngine, online: OnlineMusicStore?) {
        self.title = title
        self.query = query
        self.player = player
        self.online = online
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    public var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    ProgressView()
                        .tint(colors.primary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if tracks.isEmpty {
                    ContentUnavailableView(
                        title,
                        systemImage: "music.note",
                        description: Text("No matching tracks found.")
                    )
                } else {
                    List(Array(tracks.enumerated()), id: \.element.id) { idx, song in
                        Button {
                            player.playCollection(tracks, startIndex: idx)
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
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
                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(colors.surfaceVariant)
                    }
                    .scrollContentBackground(.hidden)
                }
            }
            .background(colors.background.ignoresSafeArea())
            .navigationTitle(title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .tint(colors.primary)
        .task {
            isLoading = true
            let localMatches = player.queue.items.filter {
                $0.artist.localizedCaseInsensitiveContains(query)
                || ($0.albumName?.localizedCaseInsensitiveContains(query) == true)
            }
            if let online {
                let remote = await online.search(query: query, scope: .youtube)
                let seen = Set(localMatches.map(\.videoId))
                tracks = localMatches + remote.filter { !seen.contains($0.videoId) }
            } else {
                tracks = localMatches
            }
            isLoading = false
        }
    }
}

// MARK: - Native iOS Share Sheet Presenter

#if os(iOS)
public struct ActivityShareSheet: UIViewControllerRepresentable {
    public let text: String

    public init(text: String) {
        self.text = text
    }

    public func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [text], applicationActivities: nil)
    }

    public func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
#endif
