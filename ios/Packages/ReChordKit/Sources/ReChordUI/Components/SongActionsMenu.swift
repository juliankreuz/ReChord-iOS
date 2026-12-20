// ReChordUI — Universal SongActionsMenu (exact Android SongActionsMenu.kt group order),
// SleepTimerSheet, SongInfoSheet, and shared TopBarAccountButton.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordNetwork
import SwiftUI
#if os(iOS)
import UIKit
#endif

// MARK: - Top Bar Account / Settings Button (Android AppChromeBars.kt TopBarAccountButton parity)

/// Top-right Account / Settings button shown across root tabs (Settings is NEVER a bottom tab).
/// Shows the signed-in Google account's circular avatar photo (matching Android `TopBarAccountButton`),
/// supports vertical swipe to step between saved accounts/channels, and falls back to monochrome icon when signed out.
public struct TopBarSettingsButton: View {
    public let isSignedIn: Bool
    public let avatarURL: URL?
    public let colors: ReChordColors
    public let onSwipeProfile: ((Bool) -> Bool)?
    public let action: () -> Void

    @State private var swipeBounceOffset: CGFloat = 0

    public init(
        isSignedIn: Bool = false,
        avatarURL: URL? = nil,
        colors: ReChordColors,
        onSwipeProfile: ((Bool) -> Bool)? = nil,
        action: @escaping () -> Void
    ) {
        self.isSignedIn = isSignedIn
        self.avatarURL = avatarURL
        self.colors = colors
        self.onSwipeProfile = onSwipeProfile
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Group {
                if isSignedIn, let avatarURL {
                    SongArtworkView(
                        remoteURL: avatarURL,
                        size: 30,
                        cornerRadius: 15,
                        placeholderSymbol: "person.crop.circle.fill",
                        showBorder: false
                    )
                    .overlay(
                        Circle()
                            .stroke(colors.outline.opacity(0.65), lineWidth: 0.75)
                    )
                } else {
                    Image(systemName: isSignedIn ? "person.crop.circle.fill" : "gearshape")
                        .font(.system(size: isSignedIn ? 22 : 18, weight: .medium))
                        .foregroundStyle(colors.onBackground)
                }
            }
            .frame(width: 32, height: 32)
            .offset(y: swipeBounceOffset)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .simultaneousGesture(
            DragGesture(minimumDistance: 14)
                .onEnded { value in
                    guard isSignedIn, let onSwipeProfile else { return }
                    let dy = value.translation.height
                    guard abs(dy) > abs(value.translation.width), abs(dy) >= 18 else { return }
                    let forward = dy > 0
                    let stepped = onSwipeProfile(forward)
                    let nudge: CGFloat = forward ? (stepped ? 4 : 6) : (stepped ? -4 : -6)
                    withAnimation(.spring(response: 0.22, dampingFraction: 0.55)) {
                        swipeBounceOffset = nudge
                    }
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(140))
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.72)) {
                            swipeBounceOffset = 0
                        }
                    }
                }
        )
        .accessibilityLabel(isSignedIn ? "Account" : "Settings")
    }
}

// MARK: - Universal SongActionsMenu Content (Exact Android SongActionsMenu.kt Group Order)

/// Reusable menu items matching Android `SongActionsMenu.kt` exact group ordering.
/// Use inside `Menu { ... }` (for `⋯` buttons) or `.contextMenu { ... }` (for long-press rows).
public struct SongActionsMenuItems: View {
    public let song: Song
    public let player: ReChordPlayerEngine
    public let online: OnlineMusicStore?
    public let fromQueue: Bool
    public let isNowPlayingContext: Bool

    // Optional Now Playing / contextual callbacks
    public var onSelectSkin: ((NowPlayingSkin) -> Void)?
    public var onToggleVideoMode: (() -> Void)?
    public var isVideoModeActive: Bool
    public var onOpenEqualizer: (() -> Void)?
    public var onOpenAudioPipeline: (() -> Void)?
    public var onRemoveFromQueue: (() -> Void)?
    public var onRemoveFromHistory: (() -> Void)?
    public var onEditTags: (() -> Void)?
    public var onOpenAlbum: (() -> Void)?
    public var onOpenArtist: (() -> Void)?
    public var onOpenSongInfo: (() -> Void)?
    public var onOpenSleepTimer: (() -> Void)?
    public var onLyricsOffset: (() -> Void)?
    public var onCopyDiagnosticLog: (() -> Void)?

    public init(
        song: Song,
        player: ReChordPlayerEngine,
        online: OnlineMusicStore? = nil,
        fromQueue: Bool = false,
        isNowPlayingContext: Bool = false,
        onSelectSkin: ((NowPlayingSkin) -> Void)? = nil,
        onToggleVideoMode: (() -> Void)? = nil,
        isVideoModeActive: Bool = false,
        onOpenEqualizer: (() -> Void)? = nil,
        onOpenAudioPipeline: (() -> Void)? = nil,
        onRemoveFromQueue: (() -> Void)? = nil,
        onRemoveFromHistory: (() -> Void)? = nil,
        onEditTags: (() -> Void)? = nil,
        onOpenAlbum: (() -> Void)? = nil,
        onOpenArtist: (() -> Void)? = nil,
        onOpenSongInfo: (() -> Void)? = nil,
        onOpenSleepTimer: (() -> Void)? = nil,
        onLyricsOffset: (() -> Void)? = nil,
        onCopyDiagnosticLog: (() -> Void)? = nil
    ) {
        self.song = song
        self.player = player
        self.online = online
        self.fromQueue = fromQueue
        self.isNowPlayingContext = isNowPlayingContext
        self.onSelectSkin = onSelectSkin
        self.onToggleVideoMode = onToggleVideoMode
        self.isVideoModeActive = isVideoModeActive
        self.onOpenEqualizer = onOpenEqualizer
        self.onOpenAudioPipeline = onOpenAudioPipeline
        self.onRemoveFromQueue = onRemoveFromQueue
        self.onRemoveFromHistory = onRemoveFromHistory
        self.onEditTags = onEditTags
        self.onOpenAlbum = onOpenAlbum
        self.onOpenArtist = onOpenArtist
        self.onOpenSongInfo = onOpenSongInfo
        self.onOpenSleepTimer = onOpenSleepTimer
        self.onLyricsOffset = onLyricsOffset
        self.onCopyDiagnosticLog = onCopyDiagnosticLog
    }

    private var shareText: String {
        if song.sourceKind == .youtube && !song.videoId.isEmpty && !song.videoId.hasPrefix("file:") {
            return "https://music.youtube.com/watch?v=\(song.videoId)"
        }
        return "\(song.title) — \(song.artist)"
    }

    public var body: some View {
        // Group 0: Queue-specific removal (matches SongActionsMenu.kt L250)
        if let onRemoveFromQueue {
            Button(role: .destructive, action: onRemoveFromQueue) {
                Label("Remove from Queue", systemImage: "trash")
            }
            Divider()
        }

        // Group 1: Now Playing Controls (Layout, Video Mode, Equalizer, Audio Pipeline — L260-277)
        if isNowPlayingContext {
            if let onSelectSkin {
                Menu {
                    ForEach(NowPlayingSkin.allCases) { candidate in
                        Button {
                            onSelectSkin(candidate)
                        } label: {
                            Label(
                                candidate.displayName,
                                systemImage: player.settings.nowPlayingSkin == candidate ? "checkmark" : skinIcon(candidate)
                            )
                        }
                    }
                } label: {
                    Label("Now Playing Layout", systemImage: "square.grid.2x2")
                }

                if player.settings.nowPlayingSkin == .vinyl {
                    Menu {
                        ForEach(VinylFinish.allCases) { finish in
                            Button {
                                player.settings.vinylFinish = finish
                            } label: {
                                Label(
                                    finish.displayName,
                                    systemImage: player.settings.vinylFinish == finish ? "checkmark" : "opticaldisc"
                                )
                            }
                        }
                        Divider()
                        Button {
                            player.settings.vinylFullDisc.toggle()
                        } label: {
                            Label(
                                "Show Whole Disc",
                                systemImage: player.settings.vinylFullDisc ? "checkmark" : "circle.dashed"
                            )
                        }
                    } label: {
                        Label("Vinyl Appearance", systemImage: "opticaldisc")
                    }
                } else if player.settings.nowPlayingSkin == .tapeDeck {
                    Menu {
                        ForEach(TapeDeckFinish.allCases) { finish in
                            Button {
                                player.settings.tapeDeckFinish = finish
                            } label: {
                                Label(
                                    finish.displayName,
                                    systemImage: player.settings.tapeDeckFinish == finish ? "checkmark" : "recordingtape"
                                )
                            }
                        }
                        Divider()
                        Button {
                            player.settings.tapeDeckWholeReels.toggle()
                        } label: {
                            Label(
                                "Show Whole Reels",
                                systemImage: player.settings.tapeDeckWholeReels ? "checkmark" : "arrow.up.left.and.arrow.down.right"
                            )
                        }
                    } label: {
                        Label("Tape Deck Appearance", systemImage: "recordingtape")
                    }
                }
            }

            if let onToggleVideoMode, player.hasActiveVideoTrack {
                Button(action: onToggleVideoMode) {
                    Label(
                        isVideoModeActive ? "Switch to Audio" : "Switch to Music Video",
                        systemImage: isVideoModeActive ? "music.note" : "play.rectangle"
                    )
                }
            }

            if let onOpenEqualizer {
                Button(action: onOpenEqualizer) {
                    Label("Equalizer · \(player.settings.activeEqualizerLabel)", systemImage: "slider.vertical.3")
                }
            }

            if let onOpenAudioPipeline {
                Button(action: onOpenAudioPipeline) {
                    Label("Audio Pipeline (\(player.fidelityAssessment.score)/100)", systemImage: "waveform.path.ecg")
                }
            }

            Divider()
        }

        // Group 2: Quick Actions (Like, Dislike for online, Share — L281-306)
        let liked = player.settings.isLiked(song)
        Button {
            player.settings.toggleLike(song)
        } label: {
            Label(liked ? "Remove Like" : "Like", systemImage: liked ? "heart.fill" : "heart")
        }

        if song.sourceKind != .local {
            let disliked = player.settings.isDisliked(song)
            Button {
                player.settings.toggleDislike(song)
            } label: {
                Label(disliked ? "Remove Dislike" : "Dislike", systemImage: disliked ? "heart.slash.fill" : "heart.slash")
            }
        }

        ShareLink(item: shareText) {
            Label("Share", systemImage: "square.and.arrow.up")
        }

        Divider()

        // Group 3: Queue & Library Actions (Start Radio, Play Next, Add to Queue, Download, History, Tags — L385-454)
        Button {
            startRadio(for: song)
        } label: {
            Label("Start Radio", systemImage: "dot.radiowaves.left.and.right")
        }

        if !fromQueue {
            Button {
                player.playNext(song)
            } label: {
                Label("Play Next", systemImage: "text.insert")
            }

            Button {
                player.addToQueue(song)
            } label: {
                Label("Add to Queue", systemImage: "text.append")
            }
        }

        if let online, song.sourceKind != .local {
            let downloaded = online.downloads.localSong(for: song.videoId) != nil
            if downloaded {
                Button(role: .destructive) {
                    online.downloads.deleteDownload(videoId: song.videoId)
                } label: {
                    Label("Remove Download", systemImage: "trash")
                }
            } else {
                Button {
                    Task { try? await online.downloadTrack(song) }
                } label: {
                    Label("Download", systemImage: "arrow.down.circle")
                }
            }
        }

        if let onRemoveFromHistory {
            Button(role: .destructive, action: onRemoveFromHistory) {
                Label("Remove from History", systemImage: "clock.arrow.circlepath")
            }
        }

        if let onEditTags, song.localURL != nil {
            Button(action: onEditTags) {
                Label("Edit Audio Tags", systemImage: "pencil")
            }
        }

        // Group 4: Navigation & Info (Open Album, Open Artist, Song Info — L456-509)
        if onOpenAlbum != nil || onOpenArtist != nil || onOpenSongInfo != nil {
            Divider()
            if let onOpenAlbum, let album = song.albumName, !album.isEmpty {
                Button(action: onOpenAlbum) {
                    Label("Open Album", systemImage: "square.stack")
                }
            }
            if let onOpenArtist, !song.artist.isEmpty {
                Button(action: onOpenArtist) {
                    Label("Open Artist", systemImage: "person.wave.2")
                }
            }
            if let onOpenSongInfo {
                Button(action: onOpenSongInfo) {
                    Label("Song Info", systemImage: "info.circle")
                }
            }
        }

        // Group 5: Player Tools (Sleep Timer, Lyrics Offset, Copy Log — L513-548)
        if onOpenSleepTimer != nil || onLyricsOffset != nil || onCopyDiagnosticLog != nil {
            Divider()

            if let onOpenSleepTimer {
                let status = player.sleepTimerStatusLabel.map { " (\($0))" } ?? ""
                Button(action: onOpenSleepTimer) {
                    Label("Sleep Timer\(status)", systemImage: "moon.zzz")
                }
            }

            if let onLyricsOffset {
                Button(action: onLyricsOffset) {
                    Label("Lyrics Offset", systemImage: "slider.horizontal.3")
                }
            }

            if let onCopyDiagnosticLog {
                Button(action: onCopyDiagnosticLog) {
                    Label("Copy Diagnostic Log", systemImage: "doc.on.clipboard")
                }
            }
        }
    }

    private func startRadio(for seed: Song) {
        if let online, seed.sourceKind != .local {
            Task {
                let query = "\(seed.artist) \(seed.title)"
                let related = await online.search(query: query, scope: .youtube)
                let filtered = related.filter { $0.videoId != seed.videoId }
                let radioQueue = [seed] + filtered
                player.playCollection(radioQueue, startIndex: 0, shuffle: false)
            }
        } else {
            player.playCollection([seed], startIndex: 0, shuffle: false)
        }
    }

    private func skinIcon(_ candidate: NowPlayingSkin) -> String {
        switch candidate {
        case .default: return "square.inset.filled"
        case .vinyl: return "opticaldisc"
        case .poster: return "photo"
        case .tapeDeck: return "recordingtape"
        }
    }
}

/// Compact trailing `⋯` button placed on track rows across Home, Library, Local, Search, and Queue.
public struct SongRowOverflowButton: View {
    public let song: Song
    public let player: ReChordPlayerEngine
    public let online: OnlineMusicStore?
    public let fromQueue: Bool
    public let colors: ReChordColors
    public var onRemoveFromQueue: (() -> Void)?
    public var onRemoveFromHistory: (() -> Void)?
    public var onEditTags: (() -> Void)?
    public var onOpenAlbum: (() -> Void)?
    public var onOpenArtist: (() -> Void)?
    public var onOpenSongInfo: (() -> Void)?

    public init(
        song: Song,
        player: ReChordPlayerEngine,
        online: OnlineMusicStore? = nil,
        fromQueue: Bool = false,
        colors: ReChordColors,
        onRemoveFromQueue: (() -> Void)? = nil,
        onRemoveFromHistory: (() -> Void)? = nil,
        onEditTags: (() -> Void)? = nil,
        onOpenAlbum: (() -> Void)? = nil,
        onOpenArtist: (() -> Void)? = nil,
        onOpenSongInfo: (() -> Void)? = nil
    ) {
        self.song = song
        self.player = player
        self.online = online
        self.fromQueue = fromQueue
        self.colors = colors
        self.onRemoveFromQueue = onRemoveFromQueue
        self.onRemoveFromHistory = onRemoveFromHistory
        self.onEditTags = onEditTags
        self.onOpenAlbum = onOpenAlbum
        self.onOpenArtist = onOpenArtist
        self.onOpenSongInfo = onOpenSongInfo
    }

    public var body: some View {
        Menu {
            SongActionsMenuItems(
                song: song,
                player: player,
                online: online,
                fromQueue: fromQueue,
                isNowPlayingContext: false,
                onRemoveFromQueue: onRemoveFromQueue,
                onRemoveFromHistory: onRemoveFromHistory,
                onEditTags: onEditTags,
                onOpenAlbum: onOpenAlbum,
                onOpenArtist: onOpenArtist,
                onOpenSongInfo: onOpenSongInfo
            )
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(colors.onSurfaceVariant)
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("More actions for \(song.title)")
    }
}

// MARK: - Sleep Timer Sheet (Android SongActionsMenu.kt SleepTimerPicker Parity)

public struct SleepTimerSheet: View {
    public let player: ReChordPlayerEngine
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @State private var customMinutes: Int = 20

    public init(player: ReChordPlayerEngine) {
        self.player = player
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    if let activeStatus = player.sleepTimerStatusLabel {
                        ReChordSettingsGroup(header: "Active Timer", colors: colors) {
                            ReChordSettingsRow(
                                icon: "moon.zzz.fill",
                                title: "Playback pauses in",
                                value: activeStatus,
                                colors: colors
                            )
                            ReChordRowDivider(colors: colors)
                            Button {
                                player.cancelSleepTimer()
                                dismiss()
                            } label: {
                                Text("Turn Off Sleep Timer")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(ReChordPalette.accentRed)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 13)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    ReChordSettingsGroup(header: "Timer Options", colors: colors) {
                        ReChordSettingsToggleRow(
                            icon: "speaker.wave.2",
                            title: "Fade Out",
                            subtitle: "Gradually lower volume before pausing playback",
                            isOn: Binding(
                                get: { player.settings.sleepTimerFadeOut },
                                set: { player.settings.sleepTimerFadeOut = $0 }
                            ),
                            colors: colors
                        )
                    }

                    ReChordSettingsGroup(header: "Stop Playback", colors: colors) {
                        Button {
                            player.setSleepTimer(.endOfTrack)
                            dismiss()
                        } label: {
                            ReChordSettingsRow(
                                icon: "stop.circle",
                                title: "End of Current Track",
                                value: player.sleepTimerEndOfTrack ? "Active" : nil,
                                colors: colors
                            )
                        }
                        .buttonStyle(.plain)

                        ForEach(SleepTimerPreset.minuteOptions, id: \.self) { mins in
                            ReChordRowDivider(colors: colors)
                            Button {
                                player.setSleepTimer(.minutes(mins))
                                dismiss()
                            } label: {
                                ReChordSettingsRow(
                                    icon: "timer",
                                    title: "\(mins) Minutes",
                                    colors: colors
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    ReChordSettingsGroup(header: "Custom", colors: colors) {
                        HStack(spacing: 12) {
                            Image(systemName: "clock.badge.checkmark")
                                .font(.system(size: 17, weight: .regular))
                                .foregroundStyle(colors.onBackground)
                                .frame(width: 26, alignment: .center)

                            Stepper(value: $customMinutes, in: 1...240, step: 5) {
                                Text("\(customMinutes) min")
                                    .font(.system(size: 16, weight: .regular).monospacedDigit())
                                    .foregroundStyle(colors.onBackground)
                            }
                            .tint(colors.primary)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)

                        ReChordRowDivider(colors: colors)

                        Button {
                            player.setSleepTimer(.minutes(customMinutes))
                            dismiss()
                        } label: {
                            Text("Start Custom Timer")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(colors.onBackground)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 13)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.bottom, 24)
            }
            .background(colors.background.ignoresSafeArea())
            .navigationTitle("Sleep Timer")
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

// MARK: - Song Info Sheet (Android SongInfoDialog.kt Parity)

public struct SongInfoSheet: View {
    public let song: Song
    public let activeFormat: PlaybackAudioFormat?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    public init(song: Song, activeFormat: PlaybackAudioFormat? = nil) {
        self.song = song
        self.activeFormat = activeFormat
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    HStack(spacing: 14) {
                        SongArtworkView(song: song, size: 68, cornerRadius: 10)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(song.title)
                                .font(.system(size: 17, weight: .bold))
                                .foregroundStyle(colors.onBackground)
                                .lineLimit(2)
                            Text(song.artist)
                                .font(.system(size: 14))
                                .foregroundStyle(colors.onSurfaceVariant)
                                .lineLimit(1)
                            if let album = song.albumName, !album.isEmpty {
                                Text(album)
                                    .font(.system(size: 13))
                                    .foregroundStyle(colors.onSurfaceVariant.opacity(0.85))
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 16)

                    ReChordSettingsGroup(header: "Track Details", colors: colors) {
                        infoRow("Source", value: song.sourceKind.rawValue.uppercased())
                        ReChordRowDivider(startInset: 16, colors: colors)
                        infoRow("Duration", value: song.formattedDuration)
                        if let year = song.year {
                            ReChordRowDivider(startInset: 16, colors: colors)
                            infoRow("Year", value: "\(year)")
                        }
                        if let track = song.trackNumber {
                            ReChordRowDivider(startInset: 16, colors: colors)
                            infoRow("Track #", value: "\(track)")
                        }
                    }

                    ReChordSettingsGroup(header: "Audio Stream", colors: colors) {
                        let codec = song.codecName ?? activeFormat?.codecName ?? "AAC"
                        infoRow("Codec", value: codec.uppercased())
                        if let rate = song.sampleRateHz ?? activeFormat?.sourceSampleRateHz {
                            ReChordRowDivider(startInset: 16, colors: colors)
                            infoRow("Sample Rate", value: String(format: "%.1f kHz", Double(rate) / 1000.0))
                        }
                        if let bits = song.bitDepth ?? activeFormat?.sourceBitDepth {
                            ReChordRowDivider(startInset: 16, colors: colors)
                            infoRow("Bit Depth", value: "\(bits)-bit")
                        }
                        if let kbps = song.bitrateKbps {
                            ReChordRowDivider(startInset: 16, colors: colors)
                            infoRow("Bitrate", value: "\(kbps) kbps")
                        }
                        if let rg = song.replayGainTrackDb {
                            ReChordRowDivider(startInset: 16, colors: colors)
                            infoRow("ReplayGain", value: String(format: "%+.1f dB", rg))
                        }
                    }

                    ReChordSettingsGroup(header: "Identifier", colors: colors) {
                        infoRow(
                            song.localURL != nil ? "File" : "Track ID",
                            value: song.localURL?.lastPathComponent ?? song.videoId
                        )
                    }
                }
                .padding(.bottom, 24)
            }
            .background(colors.background.ignoresSafeArea())
            .navigationTitle("Song Info")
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

    private func infoRow(_ title: String, value: String) -> some View {
        ReChordSettingsRow(title: title, value: value, colors: colors)
    }
}

/// Copies a clean diagnostic snapshot of current playback to the system clipboard.
@MainActor
public func copyPlaybackDiagnosticLog(player: ReChordPlayerEngine) {
    let songTitle = player.currentSong?.title ?? "None"
    let artist = player.currentSong?.artist ?? "—"
    let source = player.currentSong?.sourceKind.rawValue ?? "none"
    let fmt = player.activeFormat
    let assessment = player.fidelityAssessment
    let lines = [
        "ReChord iOS Diagnostic Snapshot (1.30.1)",
        "Track: \(songTitle) — \(artist) [\(source)]",
        "Codec: \(fmt.codecName ?? "Unknown") · Source: \(fmt.sourceSampleRateHz ?? 0) Hz / \(fmt.sourceBitDepth ?? 0)-bit",
        "Output: \(fmt.outputPortName) (\(fmt.routeKind.displayName)) @ \(fmt.outputSampleRateHz ?? 0) Hz",
        "Fidelity Score: \(assessment.score)/100 (\(assessment.outputLabel))",
        "Pure Path: \(player.settings.purePathBitPerfect) · EQ: \(player.settings.activeEqualizerLabel)",
        "Video Available: \(player.hasActiveVideoTrack) · Skin: \(player.settings.nowPlayingSkin.displayName)",
    ].joined(separator: "\n")
    #if os(iOS)
    UIPasteboard.general.string = lines
    #endif
}
