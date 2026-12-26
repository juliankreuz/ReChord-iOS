// ReChordUI — Custom iOS floating glass context menu matching Android `IosMenu.kt` & `SongActionsMenu.kt`.
// Exact Now Playing order from "Now Playing layout" down to "Copy log", horizontal Quick Actions tile row,
// right-aligned status values, subtitles for album/artist/folder, and in-place Sleep Timer sub-panel swap.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordSkinMath
import ReChordLibrary
import ReChordNetwork
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Actions callback bundle for the floating Now Playing context menu.
public struct NowPlayingMenuCallbacks {
    public var onOpenLayoutPicker: () -> Void
    public var onToggleVideoMode: () -> Void
    public var onOpenEqualizer: () -> Void
    public var onOpenSpeedPitch: (() -> Void)?
    public var onOpenAudioPipeline: (() -> Void)?
    public var onAddToPlaylist: (() -> Void)?
    public var onRemoveFromPlaylist: (() -> Void)?
    public var onUploadToWebDAV: (() -> Void)?
    public var onEditTags: (() -> Void)?
    public var onChangeArtwork: (() -> Void)?
    public var onSaveLyrics: (() -> Void)?
    public var onRemoveFromLibrary: (() -> Void)?
    public var onDeleteFromDevice: (() -> Void)?
    public var onOpenAlbum: (() -> Void)?
    public var onOpenArtist: (() -> Void)?
    public var onOpenFolder: (() -> Void)?
    public var onOpenSongInfo: () -> Void
    public var onOpenAutoMixOverview: () -> Void
    public var onOpenLyricsOffset: () -> Void
    public var onCopyLog: () -> Void
    public var onShare: (String) -> Void
    public var onMediaModeConverted: ((Bool) -> Void)?

    public init(
        onOpenLayoutPicker: @escaping () -> Void,
        onToggleVideoMode: @escaping () -> Void,
        onOpenEqualizer: @escaping () -> Void,
        onOpenSpeedPitch: (() -> Void)? = nil,
        onOpenAudioPipeline: (() -> Void)? = nil,
        onAddToPlaylist: (() -> Void)? = nil,
        onRemoveFromPlaylist: (() -> Void)? = nil,
        onUploadToWebDAV: (() -> Void)? = nil,
        onEditTags: (() -> Void)? = nil,
        onChangeArtwork: (() -> Void)? = nil,
        onSaveLyrics: (() -> Void)? = nil,
        onRemoveFromLibrary: (() -> Void)? = nil,
        onDeleteFromDevice: (() -> Void)? = nil,
        onOpenAlbum: (() -> Void)? = nil,
        onOpenArtist: (() -> Void)? = nil,
        onOpenFolder: (() -> Void)? = nil,
        onOpenSongInfo: @escaping () -> Void,
        onOpenAutoMixOverview: @escaping () -> Void,
        onOpenLyricsOffset: @escaping () -> Void,
        onCopyLog: @escaping () -> Void,
        onShare: @escaping (String) -> Void,
        onMediaModeConverted: ((Bool) -> Void)? = nil
    ) {
        self.onOpenLayoutPicker = onOpenLayoutPicker
        self.onToggleVideoMode = onToggleVideoMode
        self.onOpenEqualizer = onOpenEqualizer
        self.onOpenSpeedPitch = onOpenSpeedPitch
        self.onOpenAudioPipeline = onOpenAudioPipeline
        self.onAddToPlaylist = onAddToPlaylist
        self.onRemoveFromPlaylist = onRemoveFromPlaylist
        self.onUploadToWebDAV = onUploadToWebDAV
        self.onEditTags = onEditTags
        self.onChangeArtwork = onChangeArtwork
        self.onSaveLyrics = onSaveLyrics
        self.onRemoveFromLibrary = onRemoveFromLibrary
        self.onDeleteFromDevice = onDeleteFromDevice
        self.onOpenAlbum = onOpenAlbum
        self.onOpenArtist = onOpenArtist
        self.onOpenFolder = onOpenFolder
        self.onOpenSongInfo = onOpenSongInfo
        self.onOpenAutoMixOverview = onOpenAutoMixOverview
        self.onOpenLyricsOffset = onOpenLyricsOffset
        self.onCopyLog = onCopyLog
        self.onShare = onShare
        self.onMediaModeConverted = onMediaModeConverted
    }
}

/// Floating `256 pt` continuous-corner (`30 pt`) glass menu panel matching Android `IosMenu.kt`.
public struct NowPlayingContextMenuOverlay: View {
    public let song: Song?
    public let player: ReChordPlayerEngine
    public let online: OnlineMusicStore?
    public let isVideoModeActive: Bool
    public let lyricsOffsetMs: Int64
    public let reduceMotion: Bool
    public let reduceDynamicBlur: Bool
    public let callbacks: NowPlayingMenuCallbacks
    public let onDismiss: () -> Void

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.layoutDirection) private var layoutDirection

    @State private var showingSleepTimerPanel = false
    @State private var showingCustomSleepInput = false
    @State private var customMinutesText = "25"
    @State private var appeared = false
    @State private var isDismissing = false
    @GestureState private var isMenuDragAlive = false
    @State private var menuDragAxis: FloatingCardDismissAxis = .undecided
    @State private var menuDragOffsetX: CGFloat = 0

    private let panelWidth: CGFloat = 256
    private let panelCornerRadius: CGFloat = 30

    private var effectiveReduceMotion: Bool {
        reduceMotion || systemReduceMotion
    }

    private func resetMenuDragOffset() {
        guard menuDragOffsetX != 0 else { return }
        if effectiveReduceMotion {
            menuDragOffsetX = 0
        } else {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                menuDragOffsetX = 0
            }
        }
    }

    public init(
        song: Song?,
        player: ReChordPlayerEngine,
        online: OnlineMusicStore?,
        isVideoModeActive: Bool,
        lyricsOffsetMs: Int64,
        reduceMotion: Bool,
        reduceDynamicBlur: Bool,
        callbacks: NowPlayingMenuCallbacks,
        onDismiss: @escaping () -> Void
    ) {
        self.song = song
        self.player = player
        self.online = online
        self.isVideoModeActive = isVideoModeActive
        self.lyricsOffsetMs = lyricsOffsetMs
        self.reduceMotion = reduceMotion
        self.reduceDynamicBlur = reduceDynamicBlur
        self.callbacks = callbacks
        self.onDismiss = onDismiss
    }

    private func isOnlineCatalogTrack(_ song: Song) -> Bool {
        song.isYouTubeTrack || song.sourceKind == .jiosaavn || song.sourceKind == .addon || song.sourceKind == .qobuz
    }

    private var shareText: String {
        guard let song else { return "ReChord" }
        if song.isYouTubeTrack {
            return "https://music.youtube.com/watch?v=\(song.videoId)"
        }
        return "\(song.title) — \(song.artist)"
    }

    private var sleepTimerRightValue: String? {
        if player.sleepTimerEndOfTrack {
            return ReChordL10n.string("after_this_song", fallback: "After this song")
        }
        return player.sleepTimerStatusLabel
    }

    private var lyricsOffsetValue: String? {
        guard lyricsOffsetMs != 0 else { return nil }
        return String(format: "%+.1fs", Double(lyricsOffsetMs) / 1000.0)
    }

    public var body: some View {
        GeometryReader { geo in
            let isRTL = layoutDirection == .rightToLeft
            let dismissVisualProgress = showingSleepTimerPanel
                ? 0.0
                : GestureNavigationMath.dismissProgress(
                    offset: abs(Double(menuDragOffsetX)),
                    travel: 160.0
                )
            let swiftUIMenuOffsetX = CGFloat(
                GestureNavigationMath.swiftUIOffsetX(
                    physicalX: Double(menuDragOffsetX),
                    isRTL: isRTL
                )
            )

            ZStack(alignment: .topTrailing) {
                // Scrim dismiss backdrop
                Color.black.opacity(appeared ? max(0, 0.36 * (1.0 - dismissVisualProgress)) : 0.0)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture {
                        dismissAnimated()
                    }

                // Floating 256pt IosMenu panel
                panelContainer(maxHeight: max(260, min(geo.size.height - 96, 580)))
                    .padding(.top, max(54, geo.safeAreaInsets.top + 14))
                    .padding(.trailing, 18)
                    .scaleEffect(appeared ? 1.0 : 0.86, anchor: .topTrailing)
                    .opacity(appeared ? max(0.35, 1.0 - dismissVisualProgress * 0.65) : 0.0)
                    .offset(x: effectiveReduceMotion ? 0 : swiftUIMenuOffsetX)
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 12, coordinateSpace: .global)
                            .updating($isMenuDragAlive) { _, alive, _ in
                                alive = true
                            }
                            .onChanged { value in
                                guard !isDismissing else { return }
                                if menuDragAxis == .undecided {
                                    let resolved = GestureNavigationMath.resolveFloatingCardDismissAxis(
                                        dx: Double(value.translation.width),
                                        dy: Double(value.translation.height),
                                        isRTL: isRTL,
                                        allowUpward: false
                                    )
                                    guard resolved != .undecided else { return }
                                    menuDragAxis = resolved
                                }
                                guard menuDragAxis == .dismissTrailing else { return }
                                let trailingDelta = isRTL
                                    ? min(0, value.translation.width)
                                    : max(0, value.translation.width)
                                let damp: CGFloat = showingSleepTimerPanel ? 0.35 : 0.72
                                menuDragOffsetX = trailingDelta * damp
                            }
                            .onEnded { value in
                                let latched = menuDragAxis
                                menuDragAxis = .undecided
                                guard !isDismissing else { return }
                                guard latched == .dismissTrailing else {
                                    resetMenuDragOffset()
                                    return
                                }
                                if GestureNavigationMath.shouldCommitFloatingCardDismiss(
                                    axis: latched,
                                    dx: Double(value.translation.width),
                                    dy: Double(value.translation.height),
                                    velocityX: Double(value.velocity.width),
                                    velocityY: Double(value.velocity.height),
                                    isRTL: isRTL
                                ) {
                                    if showingSleepTimerPanel {
                                        ReChordHaptics.tick(enabled: player.settings.hapticFeedback)
                                        resetMenuDragOffset()
                                        withAnimation(effectiveReduceMotion ? nil : .snappy(duration: 0.22)) {
                                            showingCustomSleepInput = false
                                            showingSleepTimerPanel = false
                                        }
                                    } else {
                                        dismissAnimated()
                                    }
                                } else {
                                    resetMenuDragOffset()
                                }
                            }
                    )
            }
        }
        .onChange(of: isMenuDragAlive) { _, alive in
            if !alive && !isDismissing && (menuDragAxis != .undecided || menuDragOffsetX != 0) {
                menuDragAxis = .undecided
                resetMenuDragOffset()
            }
        }
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) {
            dismissAnimated()
        }
        .onAppear {
            if effectiveReduceMotion {
                appeared = true
            } else {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                    appeared = true
                }
            }
        }
    }

    private func dismissAnimated(_ after: (() -> Void)? = nil) {
        guard !isDismissing else { return }
        isDismissing = true
        if effectiveReduceMotion {
            onDismiss()
            after?()
            return
        }
        withAnimation(.easeOut(duration: 0.16)) {
            appeared = false
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            onDismiss()
            after?()
        }
    }

    @ViewBuilder
    private func panelContainer(maxHeight: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: panelCornerRadius, style: .continuous)
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 0) {
                if showingSleepTimerPanel {
                    sleepTimerSubPanel
                        .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .move(edge: .trailing).combined(with: .opacity)))
                } else {
                    mainMenuContent
                        .transition(.asymmetric(insertion: .move(edge: .leading).combined(with: .opacity), removal: .move(edge: .leading).combined(with: .opacity)))
                }
            }
            .padding(.vertical, 8)
        }
        .frame(width: panelWidth)
        .frame(maxHeight: maxHeight)
        .fixedSize(horizontal: false, vertical: true)
        .background {
            if reduceDynamicBlur {
                shape.fill(Color(red: 0x1C / 255.0, green: 0x1C / 255.0, blue: 0x1E / 255.0))
            } else if #available(iOS 26.0, macOS 26.0, *) {
                shape
                    .fill(Color(red: 0x18 / 255.0, green: 0x18 / 255.0, blue: 0x1B / 255.0).opacity(0.84))
                    .background(.ultraThinMaterial, in: shape)
            } else {
                shape
                    .fill(Color(red: 0x1C / 255.0, green: 0x1C / 255.0, blue: 0x1E / 255.0).opacity(0.88))
                    .background(.ultraThinMaterial, in: shape)
            }
        }
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(.white.opacity(0.11), lineWidth: 0.75)
        )
        .shadow(color: .black.opacity(0.45), radius: 28, y: 12)
        .animation(effectiveReduceMotion ? nil : .snappy(duration: 0.24), value: showingSleepTimerPanel)
    }

    // MARK: - Main Now Playing Menu (Exact Android SongActionsMenu.kt Order)

    @ViewBuilder
    private var mainMenuContent: some View {
        // 1. Player group: Now Playing layout · Video mode · Equalizer
        menuRow(
            title: ReChordL10n.string("now_playing_layout", fallback: "Now Playing layout"),
            systemImage: "square.grid.2x2"
        ) {
            dismissAnimated { callbacks.onOpenLayoutPicker() }
        }

        if player.hasActiveVideoTrack {
            menuRow(
                title: ReChordL10n.string("video_mode", fallback: "Video mode"),
                systemImage: isVideoModeActive ? "music.note" : "play.rectangle",
                trailingValue: isVideoModeActive ? "On" : nil
            ) {
                dismissAnimated { callbacks.onToggleVideoMode() }
            }
        }

        let eqStatus = player.settings.activeEqualizerMenuStatus(for: player.activeFormat.routeKind)
        menuRow(
            title: ReChordL10n.string("equalizer", fallback: "Equalizer"),
            subtitle: eqStatus.description,
            systemImage: "slider.vertical.3",
            trailingValue: eqStatus.value
        ) {
            dismissAnimated { callbacks.onOpenEqualizer() }
        }

        if let onOpenSpeedPitch = callbacks.onOpenSpeedPitch {
            menuRow(
                title: ReChordL10n.string("speed_pitch_title", fallback: "Speed & Pitch"),
                systemImage: "gauge.with.needle",
                trailingValue: player.activeSpeedPitchStatusLabel
            ) {
                dismissAnimated(onOpenSpeedPitch)
            }
        }

        if let onOpenAudioPipeline = callbacks.onOpenAudioPipeline {
            menuRow(
                title: ReChordL10n.string("audio_pipeline", fallback: "Audio Pipeline"),
                systemImage: "waveform.path.ecg"
            ) {
                dismissAnimated(onOpenAudioPipeline)
            }
        }

        // 2. Quick Actions horizontal tile row (Like · Dislike · Share)
        if let song {
            menuSeparator
            quickActionsRow(for: song)
            menuSeparator

            let isLocalOnly = player.settings.appMode == .localOnly
            let isCatalogTrack = isOnlineCatalogTrack(song)

            // 2b. Source & Version group (Upgrade Quality / Revert, Convert to Video / Audio)
            let isUpgraded = player.isTrackUpgraded(song)
            let hasEnabledAddon = online?.addons.contains(where: \.enabled) == true
            let canToggleQuality = !isLocalOnly && song.localURL == nil && song.isYouTubeTrack
                && (isUpgraded || (hasEnabledAddon && player.seamlessUpgradeResolver != nil))
            let canConvertMedia = !isLocalOnly && song.localURL == nil && song.isYouTubeTrack
                && player.trackVersionConverter != nil

            if canToggleQuality || canConvertMedia {
                if canToggleQuality {
                    if isUpgraded {
                        menuRow(
                            title: ReChordL10n.string("revert_to_original", fallback: "Revert to original"),
                            systemImage: "arrow.uturn.backward"
                        ) {
                            let target = song
                            dismissAnimated { player.revertToOriginal(for: target) }
                        }
                    } else {
                        menuRow(
                            title: ReChordL10n.string("upgrade_quality", fallback: "Upgrade quality"),
                            systemImage: "sparkles"
                        ) {
                            let target = song
                            dismissAnimated { player.upgradeQuality(for: target) }
                        }
                    }
                }
                if canConvertMedia {
                    let targetVideo = !song.isVideo
                    menuRow(
                        title: targetVideo
                            ? ReChordL10n.string("convert_to_video", fallback: "Convert to video")
                            : ReChordL10n.string("convert_to_audio", fallback: "Convert to audio"),
                        systemImage: targetVideo ? "play.rectangle" : "music.note"
                    ) {
                        let target = song
                        let onConverted = callbacks.onMediaModeConverted
                        dismissAnimated {
                            Task {
                                let nowVideo = await player.convertTrackMediaMode(for: target, toVideo: targetVideo)
                                onConverted?(nowVideo)
                            }
                        }
                    }
                }
                menuSeparator
            }

            // 3. Playlist group (when wired)
            let showAddToPlaylist = !isLocalOnly && isCatalogTrack && callbacks.onAddToPlaylist != nil
            let showRemoveFromPlaylist = !isLocalOnly && callbacks.onRemoveFromPlaylist != nil
            if showAddToPlaylist || showRemoveFromPlaylist {
                if showAddToPlaylist, let onAdd = callbacks.onAddToPlaylist {
                    menuRow(
                        title: ReChordL10n.string("add_to_playlist", fallback: "Add to playlist"),
                        systemImage: "text.badge.plus"
                    ) {
                        dismissAnimated(onAdd)
                    }
                }
                if showRemoveFromPlaylist, let onRemove = callbacks.onRemoveFromPlaylist {
                    menuRow(
                        title: ReChordL10n.string("remove_from_playlist", fallback: "Remove from playlist"),
                        systemImage: "text.badge.minus"
                    ) {
                        dismissAnimated(onRemove)
                    }
                }
                menuSeparator
            }

            // 4. Queue & File group
            if !isLocalOnly && isCatalogTrack {
                menuRow(
                    title: ReChordL10n.string("start_radio", fallback: "Start radio"),
                    systemImage: "dot.radiowaves.left.and.right"
                ) {
                    let seed = song
                    dismissAnimated { startRadio(for: seed) }
                }
            }

            menuRow(
                title: ReChordL10n.string("play_next", fallback: "Play next"),
                systemImage: "text.insert"
            ) {
                player.playNext(song)
                dismissAnimated()
            }

            menuRow(
                title: ReChordL10n.string("add_to_queue", fallback: "Add to queue"),
                systemImage: "text.append"
            ) {
                player.addToQueue(song)
                dismissAnimated()
            }

            if let online, isCatalogTrack || song.sourceKind == .download {
                let isDownloaded = online.downloads.localSong(for: song.videoId) != nil
                if !isLocalOnly || isDownloaded {
                    downloadRow(for: song, online: online)
                }
            }

            if StreamAudioCacheStatus.shared.isCached(videoId: song.videoId) {
                menuRow(
                    title: ReChordL10n.string("remove_from_cache", fallback: "Remove from cache"),
                    systemImage: "xmark.bin",
                    destructive: true
                ) {
                    let vid = song.videoId
                    dismissAnimated {
                        Task { await StreamAudioCache.shared.remove(videoId: vid) }
                    }
                }
            }

            if song.localURL != nil {
                if !song.isCueSplitTrack, let onUpload = callbacks.onUploadToWebDAV {
                    menuRow(
                        title: ReChordL10n.string("upload_to_webdav", fallback: "Upload to WebDAV"),
                        systemImage: "icloud.and.arrow.up"
                    ) {
                        dismissAnimated(onUpload)
                    }
                }
                if !song.isCueSplitTrack, AudioTagEditor.canEditTags(for: song), let onEditTags = callbacks.onEditTags {
                    menuRow(
                        title: ReChordL10n.string("local_edit_tags", fallback: "Edit tags"),
                        systemImage: "pencil"
                    ) {
                        dismissAnimated(onEditTags)
                    }
                }
                if !song.isCueSplitTrack, AudioTagEditor.canEditTags(for: song), let onChangeArtwork = callbacks.onChangeArtwork {
                    menuRow(
                        title: ReChordL10n.string("change_artwork", fallback: "Change artwork"),
                        systemImage: "photo"
                    ) {
                        dismissAnimated(onChangeArtwork)
                    }
                }
                if let onSaveLyrics = callbacks.onSaveLyrics {
                    menuRow(
                        title: ReChordL10n.string("local_save_lyrics", fallback: "Save lyrics"),
                        systemImage: "text.alignleft"
                    ) {
                        dismissAnimated(onSaveLyrics)
                    }
                }
                if let onRemoveFromLibrary = callbacks.onRemoveFromLibrary {
                    menuRow(
                        title: ReChordL10n.string("remove_from_library", fallback: "Remove from library"),
                        systemImage: "minus.circle"
                    ) {
                        dismissAnimated(onRemoveFromLibrary)
                    }
                }
                if !song.isCueSplitTrack, let onDeleteFromDevice = callbacks.onDeleteFromDevice {
                    menuRow(
                        title: ReChordL10n.string("local_delete_from_device", fallback: "Delete from device"),
                        systemImage: "trash",
                        destructive: true
                    ) {
                        dismissAnimated(onDeleteFromDevice)
                    }
                }
            }

            // 5. Navigation & Info group
            menuSeparator

            if let onOpenAlbum = callbacks.onOpenAlbum, let album = song.albumName, !album.isEmpty {
                menuRow(
                    title: ReChordL10n.string("open_album", fallback: "Open album"),
                    subtitle: album,
                    systemImage: "square.stack"
                ) {
                    dismissAnimated(onOpenAlbum)
                }
            }

            if let onOpenArtist = callbacks.onOpenArtist, !song.artist.isEmpty {
                menuRow(
                    title: ReChordL10n.string("open_artist", fallback: "Open artist"),
                    subtitle: song.artist,
                    systemImage: "person.wave.2"
                ) {
                    dismissAnimated(onOpenArtist)
                }
            }

            if let onOpenFolder = callbacks.onOpenFolder, let localURL = song.localURL {
                menuRow(
                    title: ReChordL10n.string("local_open_folder", fallback: "Open folder"),
                    subtitle: localURL.deletingLastPathComponent().lastPathComponent,
                    systemImage: "folder"
                ) {
                    dismissAnimated(onOpenFolder)
                }
            }

            menuRow(
                title: ReChordL10n.string("song_info", fallback: "Song info"),
                systemImage: "info.circle"
            ) {
                dismissAnimated { callbacks.onOpenSongInfo() }
            }
        }

        // 6. Player Tools group: Sleep timer · AutoMix overview · Lyrics offset · Copy log
        menuSeparator

        menuRow(
            title: ReChordL10n.string("sleep_timer", fallback: "Sleep timer"),
            systemImage: "moon.zzz",
            trailingValue: sleepTimerRightValue,
            showsChevron: true
        ) {
            ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
            showingSleepTimerPanel = true
        }

        menuRow(
            title: ReChordL10n.string("automix_overview", fallback: "AutoMix overview"),
            systemImage: "waveform.path"
        ) {
            dismissAnimated { callbacks.onOpenAutoMixOverview() }
        }

        menuRow(
            title: ReChordL10n.string("lyrics_offset", fallback: "Lyrics offset"),
            systemImage: "slider.horizontal.3",
            trailingValue: lyricsOffsetValue
        ) {
            dismissAnimated { callbacks.onOpenLyricsOffset() }
        }

        menuRow(
            title: ReChordL10n.string("copy_log", fallback: "Copy log"),
            systemImage: "doc.on.clipboard"
        ) {
            dismissAnimated { callbacks.onCopyLog() }
        }
    }

    // MARK: - Horizontal Quick Actions Tile Row (Like · Dislike · Share)

    private func quickActionsRow(for song: Song) -> some View {
        let liked = player.settings.isLiked(song)
        let disliked = player.settings.isDisliked(song)
        let showDislike = isOnlineCatalogTrack(song)

        return HStack(spacing: 6) {
            // Like stays open on tap (matches Android SongActionsMenu.kt)
            quickActionTile(
                title: ReChordL10n.string("like", fallback: "Like"),
                systemImage: liked ? "star.fill" : "star",
                tint: liked ? ReChordPalette.accentRed : .white.opacity(0.90)
            ) {
                ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
                player.settings.toggleLike(song)
            }

            if showDislike {
                quickActionTile(
                    title: ReChordL10n.string("dislike", fallback: "Dislike"),
                    systemImage: disliked ? "hand.thumbsdown.fill" : "hand.thumbsdown",
                    tint: disliked ? ReChordPalette.warningAmber : .white.opacity(0.90)
                ) {
                    ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
                    player.settings.toggleDislike(song)
                }
            }

            if song.sourceKind != .local {
                quickActionTile(
                    title: ReChordL10n.string("share", fallback: "Share"),
                    systemImage: "square.and.arrow.up",
                    tint: .white.opacity(0.90)
                ) {
                    let payload = shareText
                    dismissAnimated { callbacks.onShare(payload) }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    private func quickActionTile(
        title: String,
        systemImage: String,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(tint)
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.82))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 9)
            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(MenuRowPressStyle())
    }

    // MARK: - Live Download Row

    @ViewBuilder
    private func downloadRow(for song: Song, online: OnlineMusicStore) -> some View {
        let downloaded = online.downloads.localSong(for: song.videoId) != nil
        let state = online.downloads.activeStates[song.videoId] ?? .idle
        if downloaded {
            menuRow(
                title: ReChordL10n.string("saved_to_downloads", fallback: "Saved to Downloads"),
                subtitle: ReChordL10n.string("delete", fallback: "Delete"),
                systemImage: "arrow.down.circle.fill",
                destructive: false
            ) {
                online.downloads.deleteDownload(videoId: song.videoId)
                dismissAnimated()
            }
        } else if case .downloading(let progress) = state {
            let pct = ReChordSafeMath.safeRoundedInt(progress * 100.0, min: 0, max: 100)
            menuRow(
                title: "\(ReChordL10n.string("downloading", fallback: "Downloading")) \(pct)%",
                subtitle: ReChordL10n.string("cancel", fallback: "Cancel"),
                systemImage: "xmark.circle"
            ) {
                online.downloads.cancelDownload(videoId: song.videoId)
                dismissAnimated()
            }
        } else if case .failed(let reason) = state {
            menuRow(
                title: ReChordL10n.string("retry", fallback: "Retry"),
                subtitle: reason,
                systemImage: "arrow.clockwise.circle"
            ) {
                let target = song
                dismissAnimated {
                    Task { try? await online.downloadTrack(target, settings: player.settings) }
                }
            }
        } else {
            menuRow(
                title: ReChordL10n.string("download", fallback: "Download"),
                systemImage: "arrow.down.circle"
            ) {
                let target = song
                dismissAnimated {
                    Task { try? await online.downloadTrack(target, settings: player.settings) }
                }
            }
        }
    }

    // MARK: - In-Place Sleep Timer Sub-Panel (Android SongActionsMenu.kt SleepTimerPicker)

    @ViewBuilder
    private var sleepTimerSubPanel: some View {
        Button {
            ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
            showingCustomSleepInput = false
            showingSleepTimerPanel = false
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 13, weight: .semibold))
                Text(ReChordL10n.string("sleep_timer", fallback: "Sleep timer"))
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(MenuRowPressStyle())

        menuSeparator

        menuRow(
            title: ReChordL10n.string("after_this_song", fallback: "After this song"),
            systemImage: player.sleepTimerEndOfTrack ? "checkmark.circle.fill" : "music.note"
        ) {
            player.setSleepTimer(.endOfTrack)
            dismissAnimated()
        }

        ForEach([5, 10, 15, 30, 45, 60], id: \.self) { mins in
            menuRow(
                title: "\(mins) min",
                systemImage: "clock"
            ) {
                player.setSleepTimer(.minutes(mins))
                dismissAnimated()
            }
        }

        if showingCustomSleepInput {
            HStack(spacing: 8) {
                TextField("25", text: $customMinutesText)
                    #if os(iOS)
                    .keyboardType(.numberPad)
                    #endif
                    .font(.system(size: 14, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                Button(ReChordL10n.string("start_sleep_timer", fallback: "Start")) {
                    let mins = max(1, min(720, Int(customMinutesText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 25))
                    player.setSleepTimer(.minutes(mins))
                    dismissAnimated()
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.black)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(.white, in: Capsule())
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
        } else {
            menuRow(
                title: ReChordL10n.string("sleep_timer_custom", fallback: "Custom"),
                systemImage: "slider.horizontal.3"
            ) {
                showingCustomSleepInput = true
            }
        }

        menuSeparator

        menuRow(
            title: ReChordL10n.string("sleep_timer_fade_out", fallback: "Fade out before pausing"),
            systemImage: player.settings.sleepTimerFadeOut ? "checkmark.circle.fill" : "speaker.wave.1",
            trailingValue: player.settings.sleepTimerFadeOut ? "On" : "Off"
        ) {
            ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
            player.settings.sleepTimerFadeOut.toggle()
        }

        if player.isSleepTimerActive {
            menuSeparator
            menuRow(
                title: ReChordL10n.string("turn_off_timer", fallback: "Turn off timer"),
                systemImage: "xmark.circle",
                destructive: true
            ) {
                player.cancelSleepTimer()
                dismissAnimated()
            }
        }
    }

    // MARK: - Row Primitives

    private func menuRow(
        title: String,
        subtitle: String? = nil,
        systemImage: String,
        trailingValue: String? = nil,
        showsChevron: Bool = false,
        destructive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        let fg: Color = destructive ? ReChordPalette.accentRed : .white.opacity(0.92)
        return Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: systemImage)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(destructive ? ReChordPalette.accentRed : .white.opacity(0.76))
                    .frame(width: 20, alignment: .center)

                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 14.5, weight: .regular))
                        .foregroundStyle(fg)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 11.5, weight: .regular))
                            .foregroundStyle(.white.opacity(0.55))
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }

                Spacer(minLength: 6)

                if let trailingValue, !trailingValue.isEmpty {
                    Text(trailingValue)
                        .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                }

                if showsChevron {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.40))
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(minHeight: 42)
            .contentShape(Rectangle())
        }
        .buttonStyle(MenuRowPressStyle())
    }

    private var menuSeparator: some View {
        Rectangle()
            .fill(.white.opacity(0.10))
            .frame(height: 0.5)
            .padding(.vertical, 4)
            .padding(.horizontal, 14)
    }

    private func startRadio(for seed: Song) {
        guard let online, isOnlineCatalogTrack(seed) else { return }
        Task {
            let related = await online.fetchRadioQueue(
                for: seed,
                limit: 25,
                preferAudioOnly: player.settings.preferAudioOnly,
                inParty: player.isInListenTogetherParty
            )
            player.playCollection([seed] + related, startIndex: 0, shuffle: false)
        }
    }
}

private struct MenuRowPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(configuration.isPressed ? Color.white.opacity(0.10) : Color.clear)
                    .padding(.horizontal, 6)
            )
    }
}
