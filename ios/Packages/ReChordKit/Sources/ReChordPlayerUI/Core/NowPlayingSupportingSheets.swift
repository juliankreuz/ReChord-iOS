// ReChordUI — Inline Now Playing Queue pane, AutoMix Overview sheet,
// Artist/Album quick-browse sheet, and native iOS share presenter.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordNetwork
import ReChordDesignSystem
import SwiftUI
#if os(iOS)
import UIKit
#endif

// MARK: - Inline Queue Pane (Android NowPlayingScreen.kt PlayerPane.Queue Parity)

public struct InlineQueuePaneView: View {
    public let player: ReChordPlayerEngine
    public let online: OnlineMusicStore?
    public let onOpenSongInfo: (Song) -> Void

    @Environment(\.rechordSystemColorScheme) private var systemColorScheme
    @State private var isReordering = false
    @State private var isSelecting = false
    @State private var selectedEntryIds: Set<String> = []
    @State private var bulkPlaylistSongs: [Song]?

    public init(
        player: ReChordPlayerEngine,
        online: OnlineMusicStore? = nil,
        onOpenSongInfo: @escaping (Song) -> Void
    ) {
        self.player = player
        self.online = online
        self.onOpenSongInfo = onOpenSongInfo
    }

    private func selectionKey(for song: Song) -> String {
        song.queueEntryId ?? song.id
    }

    private func isOnlinePlaylistEligible(_ song: Song) -> Bool {
        guard !song.videoId.isEmpty else { return false }
        return song.isYouTubeTrack || song.sourceKind == .jiosaavn || song.sourceKind == .addon || song.sourceKind == .qobuz
    }

    private func enterSelection(with song: Song? = nil) {
        isReordering = false
        isSelecting = true
        if let song {
            selectedEntryIds = [selectionKey(for: song)]
        } else {
            selectedEntryIds.removeAll()
        }
    }

    private func exitSelection() {
        isSelecting = false
        selectedEntryIds.removeAll()
    }

    private func toggleSelection(for song: Song) {
        let key = selectionKey(for: song)
        if selectedEntryIds.contains(key) {
            selectedEntryIds.remove(key)
        } else {
            selectedEntryIds.insert(key)
        }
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
        let visibleEntryIds = visibleRows.map { selectionKey(for: $0.song) }
        let selectedVisibleSongs = visibleRows.map(\.song).filter { selectedEntryIds.contains(selectionKey(for: $0)) }
        let allSelected = !visibleRows.isEmpty && visibleRows.allSatisfy { selectedEntryIds.contains(selectionKey(for: $0.song)) }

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
                    if isSelecting {
                        HStack(spacing: 8) {
                            Text(
                                String(
                                    format: ReChordL10n.string("queue_selected_count", fallback: "%lld selected"),
                                    Int64(selectedVisibleSongs.count)
                                )
                            )
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.92))

                            Spacer()

                            Button {
                                ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
                                if allSelected {
                                    selectedEntryIds.removeAll()
                                } else {
                                    selectedEntryIds = Set(visibleEntryIds)
                                }
                            } label: {
                                Text(
                                    allSelected
                                        ? ReChordL10n.string("deselect_all", fallback: "Deselect all")
                                        : ReChordL10n.string("select_all", fallback: "Select all")
                                )
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.88))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Capsule().fill(Color.white.opacity(0.12)))
                            }
                            .buttonStyle(.plain)

                            Button {
                                ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
                                withAnimation(.snappy(duration: 0.2)) {
                                    exitSelection()
                                }
                            } label: {
                                Text(ReChordL10n.string("done", fallback: "Done"))
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(Capsule().fill(Color.white.opacity(0.22)))
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 4)
                    } else if !visibleRows.isEmpty {
                        HStack(spacing: 8) {
                            Spacer()

                            Button {
                                ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
                                withAnimation(.snappy(duration: 0.2)) {
                                    enterSelection()
                                }
                            } label: {
                                Label(
                                    ReChordL10n.string("select_songs", fallback: "Select songs"),
                                    systemImage: "checkmark.circle"
                                )
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.88))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(Capsule().fill(Color.white.opacity(0.10)))
                            }
                            .buttonStyle(.plain)

                            if visibleRows.count > 1 {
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
                        }
                        .padding(.horizontal, 4)
                    }

                    List {
                        ForEach(visibleRows, id: \.song.queueEntryId) { row in
                            let index = row.realIndex
                            let song = row.song
                            let isCurrent = index == currentIdx
                            let isStopAfter = player.isStopAfterTrack(entryId: song.id)
                            let canStopAfter = currentIdx >= 0 && index >= currentIdx
                            let isRowSelected = selectedEntryIds.contains(selectionKey(for: song))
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
                                        if isSelecting {
                                            toggleSelection(for: song)
                                        } else {
                                            player.jumpToQueueIndex(index)
                                        }
                                    } label: {
                                        HStack(spacing: 12) {
                                            if isSelecting {
                                                Image(systemName: isRowSelected ? "checkmark.circle.fill" : "circle")
                                                    .font(.system(size: 20, weight: .medium))
                                                    .foregroundStyle(isRowSelected ? .white : .white.opacity(0.48))
                                            }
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
                                            if isStopAfter {
                                                Label(
                                                    ReChordL10n.string("stop_after_badge", fallback: "Stop after"),
                                                    systemImage: "stop.circle.fill"
                                                )
                                                .font(.system(size: 10.5, weight: .semibold))
                                                .foregroundStyle(.black)
                                                .lineLimit(1)
                                                .fixedSize(horizontal: true, vertical: false)
                                                .padding(.horizontal, 7)
                                                .padding(.vertical, 3)
                                                .background(Color.white.opacity(0.92), in: Capsule())
                                            }
                                            if isCurrent {
                                                Image(systemName: player.isPlaying ? "waveform" : "pause.fill")
                                                    .font(.system(size: 12, weight: .semibold))
                                                    .foregroundStyle(.white)
                                            }
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)

                                    if !isReordering && !isSelecting {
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
                                    (isSelecting && isRowSelected)
                                        ? Color.white.opacity(0.18)
                                        : (isCurrent ? Color.white.opacity(0.14) : Color.white.opacity(0.05)),
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                )
                            }
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(top: 3, leading: 0, bottom: 3, trailing: 0))
                            .contextMenu {
                                if !isSelecting {
                                    SongActionsMenuItems(
                                        song: song,
                                        player: player,
                                        online: online,
                                        fromQueue: true,
                                        onSelectSongs: {
                                            withAnimation(.snappy(duration: 0.2)) {
                                                enterSelection(with: song)
                                            }
                                        },
                                        isStopAfterTrack: isStopAfter,
                                        onStopAfterTrack: canStopAfter ? {
                                            player.toggleStopAfterTrack(entryId: song.id, title: song.title)
                                        } : nil,
                                        onRemoveFromQueue: { player.removeFromQueue(at: index) },
                                        onOpenSongInfo: { onOpenSongInfo(song) }
                                    )
                                }
                            }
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

                    if isSelecting {
                        let onlineEligible = selectedVisibleSongs.filter(isOnlinePlaylistEligible)
                        HStack(spacing: 10) {
                            if online != nil && !onlineEligible.isEmpty {
                                Button {
                                    ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
                                    bulkPlaylistSongs = onlineEligible
                                } label: {
                                    Label(
                                        ReChordL10n.string("add_to_playlist", fallback: "Add to playlist"),
                                        systemImage: "text.badge.plus"
                                    )
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .background(Capsule().fill(Color.white.opacity(0.16)))
                                }
                                .buttonStyle(.plain)
                            }

                            Button {
                                ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
                                let targetIds = Set(selectedVisibleSongs.map { selectionKey(for: $0) })
                                guard !targetIds.isEmpty else { return }
                                player.removeSongsFromQueue { targetIds.contains(selectionKey(for: $0)) }
                                exitSelection()
                            } label: {
                                Label(
                                    ReChordL10n.string("remove", fallback: "Remove"),
                                    systemImage: "trash"
                                )
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(selectedVisibleSongs.isEmpty ? .white.opacity(0.4) : .white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(
                                    Capsule().fill(
                                        Color.white.opacity(selectedVisibleSongs.isEmpty ? 0.08 : 0.22)
                                    )
                                )
                            }
                            .buttonStyle(.plain)
                            .disabled(selectedVisibleSongs.isEmpty)
                        }
                        .padding(.horizontal, 4)
                        .padding(.top, 4)
                    }
                }
            }
        }
        .onChange(of: visibleEntryIds) { _, currentIds in
            let valid = Set(currentIds)
            selectedEntryIds.formIntersection(valid)
            if valid.isEmpty && isSelecting {
                exitSelection()
            }
        }
        .sheet(isPresented: Binding(
            get: { bulkPlaylistSongs != nil },
            set: { if !$0 { bulkPlaylistSongs = nil } }
        )) {
            if let songsToAdd = bulkPlaylistSongs, let online {
                PlaylistPickerSheet(songs: songsToAdd, online: online) { _ in
                    bulkPlaylistSongs = nil
                    exitSelection()
                }
                .environment(\.rechordThemePreference, player.settings.preferredTheme)
                .preferredColorScheme(
                    player.settings.preferredTheme.resolvedColorScheme(systemFallback: systemColorScheme)
                )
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
        let purePathBypassed = player.isEffectivePurePathActive
        NavigationStack {
            List {
                Section {
                    MixViewPopupCard(player: player, colors: colors)
                        .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                        .listRowBackground(Color.clear)
                }

                Section {
                    LabeledContent(ReChordL10n.string("automix", fallback: "Automix [BETA]")) {
                        Text(
                            purePathBypassed
                                ? ReChordL10n.string("bypassed", fallback: "Bypassed")
                                : (player.settings.automixEnabled
                                    ? ReChordL10n.string("on", fallback: "On")
                                    : ReChordL10n.string("off", fallback: "Off"))
                        )
                        .foregroundStyle(colors.onSurfaceVariant)
                    }
                    if player.settings.automixEnabled && !purePathBypassed {
                        LabeledContent(ReChordL10n.string("automix_style_title", fallback: "Transition style")) {
                            Text(
                                ReChordL10n.string(
                                    player.settings.automixStylePreset.titleLocalizationKey,
                                    fallback: player.settings.automixStylePreset.fallbackTitle
                                )
                            )
                            .foregroundStyle(colors.onSurfaceVariant)
                        }
                    }
                    LabeledContent(ReChordL10n.string("crossfade", fallback: "Crossfade")) {
                        Text(
                            purePathBypassed
                                ? ReChordL10n.string("bypassed", fallback: "Bypassed")
                                : (player.settings.crossfadeSeconds > 0.1
                                    ? String(format: "%.1f s", player.settings.crossfadeSeconds)
                                    : ReChordL10n.string("off", fallback: "Off"))
                        )
                            .monospacedDigit()
                            .foregroundStyle(colors.onSurfaceVariant)
                    }
                    LabeledContent(ReChordL10n.string("gapless_playback", fallback: "Gapless Playback")) {
                        Text(player.settings.gaplessPlayback ? ReChordL10n.string("on", fallback: "On") : ReChordL10n.string("off", fallback: "Off"))
                            .foregroundStyle(colors.onSurfaceVariant)
                    }
                    LabeledContent(ReChordL10n.string("skip_silence", fallback: "Skip Silence")) {
                        Text(
                            purePathBypassed
                                ? ReChordL10n.string("bypassed", fallback: "Bypassed")
                                : (player.settings.skipSilence
                                    ? ReChordL10n.string("on", fallback: "On")
                                    : ReChordL10n.string("off", fallback: "Off"))
                        )
                        .foregroundStyle(colors.onSurfaceVariant)
                    }
                } header: {
                    Text(ReChordL10n.string("automix_engine_section", fallback: "Transition Engine"))
                } footer: {
                    if purePathBypassed {
                        Text(
                            ReChordL10n.string(
                                "automix_pure_path_footer",
                                fallback: "AutoMix is bypassed while Pure Path is active to preserve bit-exact output."
                            )
                        )
                        .foregroundStyle(colors.onSurfaceVariant)
                    }
                }
                .listRowBackground(colors.surfaceVariant)

                if !purePathBypassed, let live = player.automixLiveStatus {
                    Section(ReChordL10n.string("automix_live_section", fallback: "Active Transition")) {
                        HStack {
                            Spacer()
                            AutomixStatusBadgeView(status: live, reduceMotion: player.settings.reduceAnimation)
                            Spacer()
                        }
                        .padding(.vertical, 4)
                    }
                    .listRowBackground(colors.surfaceVariant)
                } else if !purePathBypassed, let upcoming = player.upcomingAutomixSummary {
                    Section(ReChordL10n.string("automix_next_transition", fallback: "Next Planned Transition")) {
                        LabeledContent(ReChordL10n.string("up_next", fallback: "Up Next")) {
                            Text(upcoming.incomingTitle)
                                .lineLimit(1)
                                .foregroundStyle(colors.onBackground)
                        }
                        LabeledContent(ReChordL10n.string("automix_style_title", fallback: "Transition style")) {
                            Text(ReChordL10n.string(upcoming.style.localizationKey, fallback: upcoming.style.fallbackTitle))
                                .foregroundStyle(colors.onSurfaceVariant)
                        }
                        LabeledContent(ReChordL10n.string("automix_duration", fallback: "Blend duration")) {
                            Text(String(format: "%.1f s", upcoming.crossfadeDurationSeconds))
                                .monospacedDigit()
                                .foregroundStyle(colors.onSurfaceVariant)
                        }
                        if upcoming.outgoingBpm > 0, upcoming.incomingBpm > 0 {
                            LabeledContent("BPM") {
                                Text("\(Int(upcoming.outgoingBpm.rounded())) → \(Int(upcoming.incomingBpm.rounded()))")
                                    .monospacedDigit()
                                    .foregroundStyle(colors.onSurfaceVariant)
                            }
                        }
                        if upcoming.harmonicCompatible {
                            LabeledContent(ReChordL10n.string("automix_harmonic_title", fallback: "Harmonic key-aware mixing")) {
                                Text(ReChordL10n.string("automix_chip_key_match", fallback: "Key Match"))
                                    .foregroundStyle(colors.onSurfaceVariant)
                            }
                        }
                        if player.isAnalyzingAutomix {
                            HStack(spacing: 8) {
                                ProgressView()
                                    .controlSize(.small)
                                Text(ReChordL10n.string("automix_analyzing", fallback: "Analyzing beat grid & key…"))
                                    .font(.caption)
                                    .foregroundStyle(colors.onSurfaceVariant)
                            }
                        }
                    }
                    .listRowBackground(colors.surfaceVariant)
                }

                Section(ReChordL10n.string("automix_upcoming_queue", fallback: "Upcoming Queue Transitions")) {
                    let currentIdx = player.queue.currentIndex ?? -1
                    let upcoming = currentIdx >= 0 && currentIdx + 1 < player.queue.items.count
                        ? Array(player.queue.items[(currentIdx + 1)..<min(player.queue.items.count, currentIdx + 6)])
                        : []

                    if upcoming.isEmpty {
                        Text(ReChordL10n.string("automix_no_upcoming", fallback: "No upcoming tracks in queue."))
                            .foregroundStyle(colors.onSurfaceVariant)
                    } else {
                        ForEach(Array(upcoming.enumerated()), id: \.element.id) { offset, nextSong in
                            let badgeLabel: String = {
                                if purePathBypassed {
                                    return ReChordL10n.string("bypassed", fallback: "Bypassed")
                                }
                                if offset == 0, let summary = player.upcomingAutomixSummary, summary.incomingSongId == nextSong.videoId {
                                    return ReChordL10n.string(summary.style.localizationKey, fallback: summary.style.fallbackTitle)
                                }
                                if player.settings.automixEnabled {
                                    return ReChordL10n.string(
                                        player.settings.automixStylePreset.titleLocalizationKey,
                                        fallback: player.settings.automixStylePreset.fallbackTitle
                                    )
                                }
                                return player.settings.crossfadeSeconds > 0.1 ? "Blend" : "Gapless"
                            }()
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
                                Text(badgeLabel)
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
        .presentationDragIndicator(.visible)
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
        .presentationDragIndicator(.visible)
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
