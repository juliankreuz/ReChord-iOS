// ReChordUI — Now Playing screen (Android NowPlayingScreen.kt, PlayerControls.kt,
// AlternateNowPlaying.kt, SongActionsMenu.kt & NowPlayingLayoutPicker.kt parity).
// Supports Default, Vinyl, Poster, Tape Deck (portrait & landscape), inline Queue pane with
// animated 3-mode Shuffle/Repeat/Autoplay capsule, Synced Lyrics, Music Video, floating glass
// context menu, and visual Now Playing layout picker.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import AVFoundation
import CoreGraphics
#if os(iOS)
import MediaPlayer
import UIKit
#endif
import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordNetwork
import SwiftUI

private struct RelatedBrowseRequest: Identifiable {
    let id = UUID()
    let title: String
    let query: String
}

private struct SharePayload: Identifiable {
    let id = UUID()
    let text: String
}

public struct NowPlayingView: View {
    public let player: ReChordPlayerEngine
    public let online: OnlineMusicStore?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.rechordReduceDynamicBlur) private var envReduceDynamicBlur

    @State private var showAudioPipeline = false
    @State private var showEqualizer = false
    @State private var showQueue = false
    @State private var showLyrics = false
    @State private var showMusicVideo = false
    @State private var isVideoReady = false
    @State private var videoFillAspect = false
    @State private var showSleepTimer = false
    @State private var showSongInfo = false
    @State private var showLyricsOffsetSheet = false
    @State private var showLayoutPicker = false
    @State private var showContextMenu = false
    @State private var showAutoMixOverview = false
    @State private var showTagEditor = false
    @State private var relatedBrowse: RelatedBrowseRequest?
    @State private var sharePayload: SharePayload?
    @State private var infoSongOverride: Song?

    @State private var lyricsStore = LyricsStore()
    @State private var tintSample: ArtworkTintSample = .neutral
    @State private var defaultArtLoaded = false
    @State private var dragDismissOffset: CGFloat = 0
    @State private var defaultSwipeState = TrackSwipeState()
    @State private var prevNudge: CGFloat = 0
    @State private var nextNudge: CGFloat = 0
    @State private var heartPopScale: CGFloat = 1.0

    public init(player: ReChordPlayerEngine, online: OnlineMusicStore? = nil) {
        self.player = player
        self.online = online
    }

    private var skin: NowPlayingSkin {
        player.settings.nowPlayingSkin
    }

    private var reduceMotion: Bool {
        player.settings.reduceAnimation || player.settings.highPerformanceMode
    }

    private var reduceBlur: Bool {
        envReduceDynamicBlur || player.settings.reduceDynamicBlur || player.settings.highPerformanceMode
    }

    private var isLiked: Bool {
        player.settings.isLiked(player.currentSong)
    }

    private var hapticsEnabled: Bool {
        player.settings.hapticFeedback
    }

    private var shouldRunSpectrum: Bool {
        skin == .poster && player.settings.posterVisualizer && !showLyrics && !showMusicVideo && !showQueue
    }

    private var playbackOriginText: String? {
        guard !player.settings.hideSongStatus, let song = player.currentSong else { return nil }
        let addonName = (player.activeStreamSourceKind == .addon) ? player.activeStreamSourceName : nil
        if let album = song.albumName, !album.isEmpty {
            if let addonName, !addonName.isEmpty {
                return "Playing from \(album) · \(addonName)"
            }
            return "Playing from \(album)"
        }
        if let addonName, !addonName.isEmpty {
            return "Playing from \(addonName)"
        }
        switch player.activeStreamSourceKind ?? song.sourceKind {
        case .local: return "Playing from Local Hi-Res"
        case .download: return "Playing from Downloads"
        case .youtube: return "Playing from YouTube Music"
        case .jiosaavn: return "Playing from JioSaavn"
        case .addon: return "Playing from Add-on"
        case .webdav: return "Playing from WebDAV"
        case .smb: return "Playing from SMB"
        }
    }

    public var body: some View {
        ZStack(alignment: .top) {
            backdropLayer
                .ignoresSafeArea()

            if showLyrics {
                lyricsModeLayout
                    .transition(.opacity)
            } else if showQueue {
                inlineQueueModeLayout
                    .transition(.opacity)
            } else if showMusicVideo {
                musicVideoLayout
                    .transition(.opacity)
            } else if skin == .default {
                defaultSkinLayout
            } else {
                alternateSkinLayout
            }

            // ReChord top drag handle (36 × 4.5 pt continuous capsule matching Android PlayerChrome.kt)
            topDragHandle

            // Floating 256pt IosMenu glass context menu (exact Android SongActionsMenu.kt order)
            if showContextMenu {
                NowPlayingContextMenuOverlay(
                    song: player.currentSong,
                    player: player,
                    online: online,
                    isVideoModeActive: showMusicVideo,
                    lyricsOffsetMs: lyricsStore.offsetMs,
                    reduceMotion: reduceMotion,
                    reduceDynamicBlur: reduceBlur,
                    callbacks: menuCallbacks,
                    onDismiss: { showContextMenu = false }
                )
                .zIndex(100)
            }
        }
        .offset(y: max(0, dragDismissOffset))
        .gesture(
            DragGesture(minimumDistance: 24)
                .onChanged { value in
                    guard !showContextMenu else { return }
                    if value.translation.height > 0 && abs(value.translation.height) > abs(value.translation.width) * 1.45 {
                        dragDismissOffset = value.translation.height * 0.62
                    }
                }
                .onEnded { value in
                    guard !showContextMenu else { return }
                    if value.translation.height > 110 {
                        dismiss()
                    } else {
                        withAnimation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.82)) {
                            dragDismissOffset = 0
                        }
                    }
                }
        )
        .preferredColorScheme(.dark)
        #if os(iOS)
        .statusBarHidden(player.settings.hideStatusBarInPlayer)
        #endif
        .animation(reduceMotion ? nil : .snappy(duration: 0.26), value: showLyrics)
        .animation(reduceMotion ? nil : .snappy(duration: 0.26), value: showQueue)
        .animation(reduceMotion ? nil : .snappy(duration: 0.26), value: showMusicVideo)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.45), value: tintSample)
        .task(id: player.currentSong?.id) {
            if player.settings.syncedLyricsEnabled {
                lyricsStore.loadIfNeeded(for: player.currentSong)
            }
            if !player.hasActiveVideoTrack {
                showMusicVideo = false
                isVideoReady = false
            }
            player.setVideoDisplayActive(showMusicVideo && !showLyrics && !showQueue)
            player.setSpectrumActive(shouldRunSpectrum)
            await updateBackdropTint(for: player.currentSong)
        }
        .onChange(of: shouldRunSpectrum) { _, active in
            player.setSpectrumActive(active)
        }
        .onChange(of: player.settings.syncedLyricsEnabled) { _, enabled in
            if enabled {
                lyricsStore.loadIfNeeded(for: player.currentSong)
            }
        }
        .onChange(of: player.hasActiveVideoTrack) { _, hasVideo in
            if !hasVideo && showMusicVideo {
                showMusicVideo = false
                isVideoReady = false
            }
        }
        .onChange(of: showMusicVideo) { _, visible in
            if !visible { isVideoReady = false }
            player.setVideoDisplayActive(visible && !showLyrics && !showQueue)
        }
        .onChange(of: showLyrics) { _, open in
            if open { showQueue = false }
            player.setVideoDisplayActive(showMusicVideo && !open && !showQueue)
        }
        .onChange(of: showQueue) { _, open in
            if open { showLyrics = false }
            player.setVideoDisplayActive(showMusicVideo && !showLyrics && !open)
        }
        .onDisappear {
            player.setVideoDisplayActive(false)
            player.setSpectrumActive(false)
        }
        .sheet(isPresented: $showLayoutPicker) {
            NowPlayingLayoutPickerView(
                player: player,
                tintSample: tintSample,
                openedFromSettings: false
            ) { chosen in
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.26)) {
                    player.settings.nowPlayingSkin = chosen
                    showLyrics = false
                    showQueue = false
                    showMusicVideo = false
                }
            }
            .environment(\.rechordThemePreference, player.settings.preferredTheme)
            .preferredColorScheme(player.settings.preferredTheme.preferredColorScheme)
        }
        .sheet(isPresented: $showAudioPipeline) {
            AudioPipelineSheet(player: player)
        }
        .sheet(isPresented: $showEqualizer) {
            EqualizerSheet(player: player)
        }
        .sheet(isPresented: $showSleepTimer) {
            SleepTimerSheet(player: player)
        }
        .sheet(isPresented: $showSongInfo) {
            if let song = infoSongOverride ?? player.currentSong {
                SongInfoSheet(song: song, activeFormat: player.activeFormat)
            }
        }
        .sheet(isPresented: $showLyricsOffsetSheet) {
            LyricsOffsetSheet(store: lyricsStore)
        }
        .sheet(isPresented: $showAutoMixOverview) {
            AutoMixOverviewSheet(player: player)
        }
        .sheet(isPresented: $showTagEditor) {
            if let song = player.currentSong, song.localURL != nil {
                TagEditorSheet(song: song)
            }
        }
        .sheet(item: $relatedBrowse) { request in
            NowPlayingRelatedTracksSheet(
                title: request.title,
                query: request.query,
                player: player,
                online: online
            )
        }
        #if os(iOS)
        .sheet(item: $sharePayload) { payload in
            ActivityShareSheet(text: payload.text)
                .presentationDetents([.medium, .large])
        }
        #endif
    }

    private var menuCallbacks: NowPlayingMenuCallbacks {
        let song = player.currentSong
        return NowPlayingMenuCallbacks(
            onOpenLayoutPicker: { showLayoutPicker = true },
            onToggleVideoMode: {
                showLyrics = false
                showQueue = false
                showMusicVideo.toggle()
            },
            onOpenEqualizer: { showEqualizer = true },
            onEditTags: song?.localURL != nil ? { showTagEditor = true } : nil,
            onOpenAlbum: {
                guard let album = song?.albumName, !album.isEmpty else { return nil }
                return {
                    relatedBrowse = RelatedBrowseRequest(title: album, query: "\(song?.artist ?? "") \(album)")
                }
            }(),
            onOpenArtist: {
                guard let artist = song?.artist, !artist.isEmpty else { return nil }
                return {
                    relatedBrowse = RelatedBrowseRequest(title: artist, query: artist)
                }
            }(),
            onOpenSongInfo: {
                infoSongOverride = nil
                showSongInfo = true
            },
            onOpenAutoMixOverview: { showAutoMixOverview = true },
            onOpenLyricsOffset: { showLyricsOffsetSheet = true },
            onCopyLog: { copyPlaybackDiagnosticLog(player: player) },
            onShare: { text in
                #if os(iOS)
                sharePayload = SharePayload(text: text)
                #endif
            }
        )
    }

    // MARK: - Dynamic Artwork-Driven Backdrop (Zero Hardcoded Purple)

    @ViewBuilder
    private var backdropLayer: some View {
        let effectiveTint = player.settings.dynamicArtworkTint ? tintSample : .neutral
        let primary = effectiveTint.primary
        let secondary = effectiveTint.secondary
        let deepBase = Color(white: 0.045)

        if reduceBlur {
            LinearGradient(
                colors: [secondary, deepBase],
                startPoint: .top,
                endPoint: .bottom
            )
        } else {
            MeshGradient(
                width: 3,
                height: 3,
                points: [
                    [0, 0], [0.5, 0], [1, 0],
                    [0, 0.5], [0.5, 0.5], [1, 0.5],
                    [0, 1], [0.5, 1], [1, 1],
                ],
                colors: [
                    primary, secondary, primary.opacity(0.85),
                    secondary, primary.opacity(0.9), deepBase,
                    deepBase, Color(white: 0.055), deepBase,
                ]
            )
            .overlay(Color.black.opacity(0.28))
        }
    }

    private func updateBackdropTint(for song: Song?) async {
        guard player.settings.dynamicArtworkTint,
              let song,
              song.localURL != nil || song.thumbnailURL != nil else {
            tintSample = .neutral
            return
        }
        let key = song.localURL?.absoluteString ?? song.thumbnailURL?.absoluteString ?? song.videoId
        if let cgImage = await ArtworkCache.shared.thumbnail(
            forAudioURL: song.localURL,
            remoteURL: song.thumbnailURL,
            maxPixelSize: 160
        ) {
            let sample = await ArtworkCache.shared.tintSample(forKey: key, image: cgImage)
            if !Task.isCancelled {
                tintSample = sample
            }
        } else {
            tintSample = .neutral
        }
    }

    // MARK: - Top Handle (Android PlayerChrome.kt 36 × 4.5 pt Pill)

    private var topDragHandle: some View {
        Button {
            dismiss()
        } label: {
            Capsule(style: .continuous)
                .fill(.white.opacity(0.28))
                .frame(width: 36, height: 4.5)
                .padding(.top, 10)
                .padding(.bottom, 12)
                .padding(.horizontal, 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Close Now Playing")
    }

    // MARK: - 1. Default Skin (Portrait + Landscape Parity — Full-Bleed Hero & Framed Square)

    private var defaultSkinLayout: some View {
        GeometryReader { geo in
            let isLandscape = geo.size.width > geo.size.height * 1.15
            if isLandscape {
                defaultLandscapeLayout(size: geo.size)
            } else {
                defaultPortraitLayout(size: geo.size)
            }
        }
    }

    private func defaultFullBleedFeatherGradient(startPoint: UnitPoint, endPoint: UnitPoint) -> LinearGradient {
        let stops = PosterExpressiveMath.smootherStepFeatherStops().map { stop in
            Gradient.Stop(color: Color.white.opacity(stop.opacity), location: stop.location)
        }
        return LinearGradient(stops: stops, startPoint: startPoint, endPoint: endPoint)
    }

    @ViewBuilder
    private func defaultUnloadedArtTile(side: CGFloat) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.black.opacity(0.18))
            Image(systemName: "music.note")
                .font(.system(size: 40, weight: .medium))
                .foregroundStyle(.white.opacity(0.35))
        }
        .frame(width: side, height: side)
    }

    private func defaultPortraitLayout(size: CGSize) -> some View {
        let isFullBleed = player.settings.fullBleedArtwork
        let framedSide = max(180, min(size.width - 24, min(size.height * 0.44, 560)))
        let placeholderSide = max(150, min(size.width - 72, min(size.height * 0.34, 260)))

        return VStack(spacing: 0) {
            if isFullBleed {
                // Full-bleed edge-to-edge hero artwork with smootherStep bottom feather & top status scrim
                ZStack {
                    if !defaultArtLoaded {
                        defaultUnloadedArtTile(side: placeholderSide)
                            .padding(.top, 28)
                    }

                    SongArtworkView(
                        song: player.currentSong,
                        size: nil,
                        cornerRadius: 0,
                        showsPlaceholderSymbol: false,
                        placeholderColor: .clear,
                        showBorder: false,
                        preservePreviousDuringLoad: true,
                        onImageLoaded: { defaultArtLoaded = ($0 != nil) }
                    )
                    .frame(width: size.width)
                    .frame(maxHeight: .infinity)
                    .mask(defaultFullBleedFeatherGradient(startPoint: .top, endPoint: .bottom))
                    .opacity(defaultArtLoaded ? 1.0 : 0.0)
                }
                .frame(width: size.width)
                .frame(maxHeight: .infinity)
                .overlay(alignment: .top) {
                    LinearGradient(
                        colors: [Color.black.opacity(0.32), .clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 80)
                    .allowsHitTesting(false)
                }
                .ignoresSafeArea(edges: .top)
                .offset(x: defaultSwipeState.offsetX * 0.65)
                .alternateTrackSwipe(
                    enabled: !showContextMenu,
                    reduceMotion: reduceMotion,
                    hapticEnabled: hapticsEnabled,
                    state: $defaultSwipeState,
                    onSkipNext: { player.skipNext(manual: true) },
                    onSkipPrevious: { player.skipPrevious() }
                )

                if player.settings.showNerdStats {
                    nerdStatsStrip
                        .padding(.bottom, 8)
                }
            } else {
                Spacer(minLength: 28)

                // Clean framed square art (8 pt TileShape, zero hairline border, shadow ONLY when loaded, 0.86 pause scale)
                ZStack {
                    if !defaultArtLoaded {
                        defaultUnloadedArtTile(side: framedSide)
                    }
                    SongArtworkView(
                        song: player.currentSong,
                        size: framedSide,
                        cornerRadius: 8,
                        showsPlaceholderSymbol: false,
                        placeholderColor: .clear,
                        showBorder: false,
                        preservePreviousDuringLoad: true,
                        onImageLoaded: { defaultArtLoaded = ($0 != nil) }
                    )
                    .opacity(defaultArtLoaded ? 1.0 : 0.0)
                }
                .frame(width: framedSide, height: framedSide)
                .shadow(
                    color: defaultArtLoaded ? .black.opacity(player.isPlaying ? 0.44 : 0.28) : .clear,
                    radius: defaultArtLoaded ? (player.isPlaying ? 22 : 12) : 0,
                    y: defaultArtLoaded ? (player.isPlaying ? 10 : 6) : 0
                )
                .scaleEffect(player.isPlaying ? 1.0 : PosterExpressiveMath.pausedArtScale)
                .offset(x: defaultSwipeState.offsetX * 0.65)
                .animation(reduceMotion ? nil : .spring(response: 0.48, dampingFraction: 0.78), value: player.isPlaying)
                .alternateTrackSwipe(
                    enabled: !showContextMenu,
                    reduceMotion: reduceMotion,
                    hapticEnabled: hapticsEnabled,
                    state: $defaultSwipeState,
                    onSkipNext: { player.skipNext(manual: true) },
                    onSkipPrevious: { player.skipPrevious() }
                )

                if player.settings.showNerdStats {
                    nerdStatsStrip
                        .padding(.top, 10)
                }

                Spacer(minLength: 20)
            }

            VStack(spacing: 0) {
                defaultCreditsRow
                    .padding(.bottom, 6)

                // Fixed-height inline live lyric preview (never causes vertical layout jumps)
                defaultInlineLyricsSlot

                // Ultra-thin borderless progress scrubber with 44pt touch height, shimmer & quality/sleep badge
                ThinScrubberRow(
                    player: player,
                    showQualityLabel: true,
                    showTotalDuration: player.settings.showTotalDuration,
                    reduceMotion: reduceMotion,
                    hapticEnabled: hapticsEnabled,
                    onTapQuality: { showAudioPipeline = true },
                    onTapSleepTimer: { showSleepTimer = true },
                    onToggleDurationMode: {
                        ReChordHaptics.tick(enabled: hapticsEnabled)
                        player.settings.showTotalDuration.toggle()
                    }
                )

                if player.settings.hideVolumeBar {
                    Spacer(minLength: 8)
                    defaultTransportRow(compact: false)
                    Spacer(minLength: 8)
                } else {
                    defaultTransportRow(compact: false)
                        .padding(.top, 12)
                        .padding(.bottom, 12)

                    ThinVolumeRow(hapticEnabled: hapticsEnabled)
                        .padding(.bottom, 8)
                }

                playerActionRow
            }
            .padding(.horizontal, 30)
            .padding(.bottom, 12)
        }
        .padding(.top, isFullBleed ? 0 : 10)
    }

    private func defaultLandscapeLayout(size: CGSize) -> some View {
        let isFullBleed = player.settings.fullBleedArtwork
        let artSide = max(160, min(size.height - 56, size.width * 0.42))

        return HStack(spacing: isFullBleed ? 0 : 28) {
            if isFullBleed {
                ZStack {
                    if !defaultArtLoaded {
                        defaultUnloadedArtTile(side: min(artSide, 220))
                    }
                    SongArtworkView(
                        song: player.currentSong,
                        size: nil,
                        cornerRadius: 0,
                        showsPlaceholderSymbol: false,
                        placeholderColor: .clear,
                        showBorder: false,
                        preservePreviousDuringLoad: true,
                        onImageLoaded: { defaultArtLoaded = ($0 != nil) }
                    )
                    .frame(width: size.width * 0.48, height: size.height)
                    .mask(defaultFullBleedFeatherGradient(startPoint: .leading, endPoint: .trailing))
                    .opacity(defaultArtLoaded ? 1.0 : 0.0)
                }
                .frame(width: size.width * 0.48, height: size.height)
                .ignoresSafeArea(edges: [.top, .bottom, .leading])
                .offset(x: defaultSwipeState.offsetX * 0.6)
                .alternateTrackSwipe(
                    enabled: !showContextMenu,
                    reduceMotion: reduceMotion,
                    hapticEnabled: hapticsEnabled,
                    state: $defaultSwipeState,
                    onSkipNext: { player.skipNext(manual: true) },
                    onSkipPrevious: { player.skipPrevious() }
                )
            } else {
                VStack(spacing: 8) {
                    ZStack {
                        if !defaultArtLoaded {
                            defaultUnloadedArtTile(side: artSide)
                        }
                        SongArtworkView(
                            song: player.currentSong,
                            size: artSide,
                            cornerRadius: 8,
                            showsPlaceholderSymbol: false,
                            placeholderColor: .clear,
                            showBorder: false,
                            preservePreviousDuringLoad: true,
                            onImageLoaded: { defaultArtLoaded = ($0 != nil) }
                        )
                        .opacity(defaultArtLoaded ? 1.0 : 0.0)
                    }
                    .frame(width: artSide, height: artSide)
                    .shadow(
                        color: defaultArtLoaded ? .black.opacity(player.isPlaying ? 0.44 : 0.28) : .clear,
                        radius: defaultArtLoaded ? 20 : 0,
                        y: defaultArtLoaded ? 10 : 0
                    )
                    .scaleEffect(player.isPlaying ? 1.0 : PosterExpressiveMath.pausedArtScale)
                    .offset(x: defaultSwipeState.offsetX * 0.6)
                    .animation(reduceMotion ? nil : .spring(response: 0.45, dampingFraction: 0.78), value: player.isPlaying)
                    .alternateTrackSwipe(
                        enabled: !showContextMenu,
                        reduceMotion: reduceMotion,
                        hapticEnabled: hapticsEnabled,
                        state: $defaultSwipeState,
                        onSkipNext: { player.skipNext(manual: true) },
                        onSkipPrevious: { player.skipPrevious() }
                    )

                    if player.settings.showNerdStats {
                        nerdStatsStrip
                    }
                }
                .frame(maxHeight: .infinity)
            }

            VStack(spacing: 0) {
                Spacer(minLength: 8)
                defaultCreditsRow
                    .padding(.bottom, 4)
                defaultInlineLyricsSlot
                ThinScrubberRow(
                    player: player,
                    showQualityLabel: true,
                    showTotalDuration: player.settings.showTotalDuration,
                    reduceMotion: reduceMotion,
                    hapticEnabled: hapticsEnabled,
                    onTapQuality: { showAudioPipeline = true },
                    onTapSleepTimer: { showSleepTimer = true },
                    onToggleDurationMode: {
                        ReChordHaptics.tick(enabled: hapticsEnabled)
                        player.settings.showTotalDuration.toggle()
                    }
                )
                defaultTransportRow(compact: true)
                    .padding(.vertical, 6)
                if !player.settings.hideVolumeBar {
                    ThinVolumeRow(hapticEnabled: hapticsEnabled)
                        .padding(.bottom, 4)
                }
                playerActionRow
                Spacer(minLength: 4)
            }
            .padding(.horizontal, isFullBleed ? 24 : 0)
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, isFullBleed ? 0 : 28)
        .padding(.vertical, isFullBleed ? 0 : 16)
    }

    private var defaultCreditsRow: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                MarqueeText(
                    player.currentSong?.title ?? "Not Playing",
                    font: .system(size: 20, weight: .bold),
                    color: .white,
                    reduceMotion: reduceMotion
                )

                Button {
                    if let artist = player.currentSong?.artist, !artist.isEmpty {
                        relatedBrowse = RelatedBrowseRequest(title: artist, query: artist)
                    }
                } label: {
                    MarqueeText(
                        player.currentSong?.artist ?? "—",
                        font: .system(size: 16, weight: .regular),
                        color: .white.opacity(0.68),
                        reduceMotion: reduceMotion
                    )
                }
                .buttonStyle(.plain)

                if let origin = playbackOriginText {
                    Button {
                        if let album = player.currentSong?.albumName, !album.isEmpty {
                            relatedBrowse = RelatedBrowseRequest(title: album, query: "\(player.currentSong?.artist ?? "") \(album)")
                        }
                    } label: {
                        Text(origin)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white.opacity(0.46))
                            .lineLimit(1)
                            .padding(.top, 1)
                    }
                    .buttonStyle(.plain)
                }
            }

            Spacer(minLength: 6)

            // 44×44 pt touch target wrapping 36 pt circular frosted button
            circularControlButton(
                systemImage: isLiked ? "heart.fill" : "heart",
                tint: isLiked ? ReChordPalette.accentRed : .white,
                accessibilityLabel: isLiked ? "Remove from Liked" : "Like",
                extraScale: heartPopScale
            ) {
                ReChordHaptics.tap(enabled: hapticsEnabled)
                triggerHeartPop()
                if let song = player.currentSong {
                    player.settings.toggleLike(song)
                }
            }

            circularControlButton(
                systemImage: "ellipsis",
                tint: .white,
                accessibilityLabel: "More Options"
            ) {
                ReChordHaptics.tap(enabled: hapticsEnabled)
                showContextMenu = true
            }
        }
    }

    @ViewBuilder
    private var defaultInlineLyricsSlot: some View {
        if player.settings.syncedLyricsEnabled && !player.settings.hideLyricsPreview {
            ZStack(alignment: .leading) {
                if let result = lyricsStore.result, result.isSynced {
                    Button {
                        showMusicVideo = false
                        showQueue = false
                        showLyrics = true
                    } label: {
                        InlineLiveLyricLine(
                            clock: player.clock,
                            lyrics: result,
                            offsetMs: lyricsStore.offsetMs,
                            fontSize: 13.5,
                            lineLimit: 1,
                            reduceMotion: reduceMotion
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                } else if lyricsStore.isLoading {
                    AnimatedLyricsDots(
                        dotSize: 5.5,
                        spacing: 5,
                        tint: .white.opacity(0.75),
                        reduceAnimation: reduceMotion
                    )
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 24)
            .padding(.bottom, 4)
        }
    }

    private var nerdStatsStrip: some View {
        let fmt = player.activeFormat
        let rateStr = fmt.sourceSampleRateHz.map { String(format: "%.1f kHz", Double($0) / 1000.0) } ?? "—"
        let bitsStr = fmt.sourceBitDepth.map { "\($0)-bit" } ?? "—"
        let text = "\(fmt.codecName ?? "PCM") · \(bitsStr) / \(rateStr) → \(fmt.outputPortName) (\(player.fidelityAssessment.score)/100)"
        return Text(text)
            .font(.system(size: 11, weight: .medium).monospacedDigit())
            .foregroundStyle(.white.opacity(0.70))
            .lineLimit(1)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Color.white.opacity(0.10), in: Capsule())
    }

    /// Full-width transport row matching Android `PlayerControls.kt` `TransportRow`:
    /// loading spinner during buffering, large Play/Pause glyph (`64 pt` / `52 pt` compact in `90 pt` hit box),
    /// directional skip motion (`PlayerSkipMotion`), and haptics.
    private func defaultTransportRow(compact: Bool) -> some View {
        let playFontSize: CGFloat = compact ? 50 : 60
        let skipFontSize: CGFloat = compact ? 28 : 34
        let playTarget: CGFloat = compact ? 76 : 90

        return HStack(spacing: 0) {
            Spacer(minLength: 0)

            Button {
                ReChordHaptics.tap(enabled: hapticsEnabled)
                triggerSkipNudge(isNext: false)
                player.skipPrevious()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: skipFontSize, weight: .semibold))
                    .foregroundStyle(.white)
                    .offset(x: prevNudge)
                    .frame(width: 60, height: 60)
            }
            .buttonStyle(TransportPressButtonStyle())
            .accessibilityLabel("Previous")

            Spacer(minLength: 0)

            Button {
                ReChordHaptics.medium(enabled: hapticsEnabled)
                player.togglePlayPause()
            } label: {
                ZStack {
                    if player.isBuffering {
                        ProgressView()
                            .tint(.white)
                            .scaleEffect(1.35)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: playFontSize, weight: .bold))
                            .foregroundStyle(.white)
                            .contentTransition(.symbolEffect(.replace))
                    }
                }
                .frame(width: playTarget, height: playTarget)
            }
            .buttonStyle(TransportPressButtonStyle(circleSize: playTarget - 8))
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")

            Spacer(minLength: 0)

            Button {
                ReChordHaptics.tap(enabled: hapticsEnabled)
                triggerSkipNudge(isNext: true)
                player.skipNext(manual: true)
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: skipFontSize, weight: .semibold))
                    .foregroundStyle(.white)
                    .offset(x: nextNudge)
                    .frame(width: 60, height: 60)
            }
            .buttonStyle(TransportPressButtonStyle())
            .accessibilityLabel("Next")

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - 2. Alternate Skins Layout: Vinyl, Poster, Tape Deck (Portrait + Landscape Parity)

    private var alternateSkinLayout: some View {
        GeometryReader { geo in
            let isLandscape = geo.size.width > geo.size.height * 1.15
            if isLandscape {
                alternateLandscapeLayout(size: geo.size)
            } else {
                alternatePortraitLayout(size: geo.size)
            }
        }
    }

    private func alternatePortraitLayout(size: CGSize) -> some View {
        let compactRail = size.height < 465
        let railTrailingClearance: CGFloat = compactRail ? 124 : 72
        let stageHeight = skin == .poster ? size.height * 0.48 : size.height * 0.50

        return VStack(spacing: 0) {
            if skin == .poster {
                alternateSkinStage(landscape: false)
                    .frame(width: size.width, height: stageHeight)
                    .ignoresSafeArea(edges: .top)

                // Poster Portrait: full-flex expressive lyrics + bottom-left credits + floating .bottomTrailing vertical 5-pill rail
                ZStack(alignment: .bottomTrailing) {
                    VStack(alignment: .leading, spacing: 6) {
                        if player.settings.syncedLyricsEnabled && !player.settings.hideLyricsPreview {
                            posterLyricsSlot
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                                .padding(.leading, 20)
                                .padding(.trailing, railTrailingClearance)
                                .padding(.top, 2)
                        } else {
                            Spacer(minLength: 8)
                        }

                        alternateCreditsBlock(includeInlineLyric: false)
                            .padding(.leading, 20)
                            .padding(.trailing, railTrailingClearance)
                            .padding(.bottom, 6)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)

                    alternatePortraitPillRail(compact: compactRail)
                        .padding(.trailing, 14)
                        .padding(.bottom, 4)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // Vinyl & Tape Deck Portrait: stage on top + side-by-side bottom-left Credits/Lyric & right vertical 5-pill rail
                alternateSkinStage(landscape: false)
                    .frame(width: size.width, height: stageHeight)
                    .padding(.top, 26)

                Spacer(minLength: 6)

                HStack(alignment: .bottom, spacing: 10) {
                    alternateCreditsBlock(includeInlineLyric: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.bottom, 4)

                    alternatePortraitPillRail(compact: compactRail)
                }
                .padding(.leading, 20)
                .padding(.trailing, 14)
                .padding(.bottom, 6)
            }

            // Footer: Nerd Stats + Volume + Quality/Sleep Timer + 3-slot Action Row
            VStack(spacing: 6) {
                if player.settings.showNerdStats {
                    nerdStatsStrip
                }

                if !player.settings.hideVolumeBar {
                    ThinVolumeRow(hapticEnabled: hapticsEnabled)
                        .padding(.horizontal, 2)
                }

                HStack(spacing: 8) {
                    playbackQualityLabel
                    sleepTimerPill
                }

                playerActionRow
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 12)
        }
    }

    @ViewBuilder
    private func alternateCreditsBlock(includeInlineLyric: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            MarqueeText(
                player.currentSong?.title ?? "Not Playing",
                font: .system(size: 23, weight: .bold),
                color: .white,
                reduceMotion: reduceMotion
            )

            Button {
                if let artist = player.currentSong?.artist, !artist.isEmpty {
                    relatedBrowse = RelatedBrowseRequest(title: artist, query: artist)
                }
            } label: {
                MarqueeText(
                    player.currentSong?.artist ?? "—",
                    font: .system(size: 15.5, weight: .regular),
                    color: .white.opacity(0.74),
                    reduceMotion: reduceMotion
                )
            }
            .buttonStyle(.plain)

            if let origin = playbackOriginText {
                Text(origin)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.46))
                    .lineLimit(1)
                    .padding(.top, 1)
            }

            if includeInlineLyric,
               player.settings.syncedLyricsEnabled,
               !player.settings.hideLyricsPreview {
                ZStack(alignment: .leading) {
                    if let result = lyricsStore.result, result.isSynced {
                        Button {
                            showMusicVideo = false
                            showQueue = false
                            showLyrics = true
                        } label: {
                            InlineLiveLyricLine(
                                clock: player.clock,
                                lyrics: result,
                                offsetMs: lyricsStore.offsetMs,
                                fontSize: 13.5,
                                lineLimit: 2,
                                reduceMotion: reduceMotion
                            )
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                    } else if lyricsStore.isLoading {
                        AnimatedLyricsDots(
                            dotSize: 5.5,
                            spacing: 5,
                            tint: .white.opacity(0.75),
                            reduceAnimation: reduceMotion
                        )
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 32, alignment: .leading)
                .padding(.top, 4)
            }
        }
    }

    private func alternatePortraitPillRail(compact: Bool) -> some View {
        VerticalPlaybackPillRail(
            isLiked: isLiked,
            isPlaying: player.isPlaying,
            isBuffering: player.isBuffering,
            compact: compact,
            reduceMotion: reduceMotion,
            hapticEnabled: hapticsEnabled,
            onToggleLike: {
                if let song = player.currentSong {
                    player.settings.toggleLike(song)
                }
            },
            onSkipPrevious: { player.skipPrevious() },
            onTogglePlayPause: { player.togglePlayPause() },
            onSkipNext: { player.skipNext(manual: true) }
        ) {
            Button {
                ReChordHaptics.tap(enabled: hapticsEnabled)
                showContextMenu = true
            } label: {
                FrostedPlaybackPill(systemImage: "ellipsis", tint: .white)
            }
            .buttonStyle(PlaybackPillPressStyle(reduced: reduceMotion))
            .accessibilityLabel("More Options")
        }
    }

    private func alternateLandscapeLayout(size: CGSize) -> some View {
        HStack(spacing: 0) {
            // Left half: Full-height stage (Vinyl full/cropped, Poster sideways curve, Tape Deck cropped/staggered/level)
            alternateSkinStage(landscape: true)
                .frame(width: size.width * 0.54, height: size.height)
                .ignoresSafeArea(edges: [.top, .bottom, .leading])

            // Right half: Expressive lyrics / Credits / Adaptive 5-pill row / Volume / Action Row
            VStack(alignment: .leading, spacing: 8) {
                Spacer(minLength: 10)

                if skin == .poster,
                   player.settings.syncedLyricsEnabled,
                   !player.settings.hideLyricsPreview {
                    posterLyricsSlot
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                }

                VStack(alignment: .leading, spacing: 3) {
                    MarqueeText(
                        player.currentSong?.title ?? "Not Playing",
                        font: .system(size: 22, weight: .bold),
                        color: .white,
                        reduceMotion: reduceMotion
                    )
                    MarqueeText(
                        player.currentSong?.artist ?? "—",
                        font: .system(size: 15, weight: .regular),
                        color: .white.opacity(0.74),
                        reduceMotion: reduceMotion
                    )
                }

                AdaptivePlaybackPillBar(
                    isLiked: isLiked,
                    isPlaying: player.isPlaying,
                    isBuffering: player.isBuffering,
                    reduceMotion: reduceMotion,
                    hapticEnabled: hapticsEnabled,
                    onToggleLike: {
                        if let song = player.currentSong {
                            player.settings.toggleLike(song)
                        }
                    },
                    onSkipPrevious: { player.skipPrevious() },
                    onTogglePlayPause: { player.togglePlayPause() },
                    onSkipNext: { player.skipNext(manual: true) }
                ) {
                    Button {
                        ReChordHaptics.tap(enabled: hapticsEnabled)
                        showContextMenu = true
                    } label: {
                        FrostedPlaybackPill(systemImage: "ellipsis", tint: .white)
                    }
                    .buttonStyle(PlaybackPillPressStyle(reduced: reduceMotion))
                    .accessibilityLabel("More Options")
                }

                if !player.settings.hideVolumeBar {
                    ThinVolumeRow(hapticEnabled: hapticsEnabled)
                }

                HStack(spacing: 8) {
                    playbackQualityLabel
                    sleepTimerPill
                }
                .frame(maxWidth: .infinity, alignment: .center)

                playerActionRow
                Spacer(minLength: 6)
            }
            .padding(.horizontal, 22)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private func alternateSkinStage(landscape: Bool) -> some View {
        switch skin {
        case .vinyl:
            VinylSkinView(
                song: player.currentSong,
                isPlaying: player.isPlaying,
                finish: player.settings.vinylFinish,
                reduceAnimation: reduceMotion,
                wholeDisc: player.settings.vinylFullDisc,
                customColorHex: player.settings.vinylCustomColorHex,
                landscape: landscape,
                tintSample: tintSample,
                clock: player.clock,
                hapticEnabled: hapticsEnabled,
                onSeek: { player.seek(to: $0) },
                onSkipNext: { player.skipNext(manual: true) },
                onSkipPrevious: { player.skipPrevious() }
            )
        case .poster:
            PosterSkinView(
                song: player.currentSong,
                isPlaying: player.isPlaying,
                isUsingRemoteTransport: player.isUsingRemoteTransport,
                showVisualizer: player.settings.posterVisualizer,
                reduceAnimation: reduceMotion,
                sideways: landscape,
                tintSample: player.settings.dynamicArtworkTint ? tintSample : nil,
                showTotalDuration: player.settings.showTotalDuration,
                clock: player.clock,
                spectrumAnalyzer: player.spectrumAnalyzer,
                hapticEnabled: hapticsEnabled,
                onSeek: { player.seek(to: $0) },
                onSkipNext: { player.skipNext(manual: true) },
                onSkipPrevious: { player.skipPrevious() }
            )
        case .tapeDeck:
            TapeDeckSkinView(
                song: player.currentSong,
                isPlaying: player.isPlaying,
                finish: player.settings.tapeDeckFinish,
                customColorHex: player.settings.tapeDeckCustomColorHex,
                reduceAnimation: reduceMotion,
                wholeReels: player.settings.tapeDeckWholeReels,
                reelsLevel: player.settings.tapeDeckReelsLevel,
                landscape: landscape,
                clock: player.clock,
                hapticEnabled: hapticsEnabled,
                onSeek: { player.seek(to: $0) },
                onSkipNext: { player.skipNext(manual: true) },
                onSkipPrevious: { player.skipPrevious() }
            )
        case .default:
            EmptyView()
        }
    }

    @ViewBuilder
    private var posterLyricsSlot: some View {
        let activeLyrics = (lyricsStore.result?.isSynced == true ? lyricsStore.result : nil)
            ?? LyricsResult(songId: player.currentSong?.videoId ?? "", lines: [], provider: .auto)
        PosterExpressiveLyricsView(
            songTitle: player.currentSong?.title ?? "",
            tintSample: player.settings.dynamicArtworkTint ? tintSample : nil,
            clock: player.clock,
            lyrics: activeLyrics,
            offsetMs: lyricsStore.offsetMs,
            isPlaying: player.isPlaying,
            interactive: player.settings.posterInteractiveLyrics,
            blurUnfocused: player.settings.blurUnfocusedLyrics,
            reduceMotion: reduceMotion,
            reduceBlur: reduceBlur,
            hapticEnabled: hapticsEnabled,
            onSeek: { player.seek(to: $0) },
            onOpenLyrics: {
                showMusicVideo = false
                showQueue = false
                showLyrics = true
            }
        )
    }

    // MARK: - 3. Synced Lyrics Overlay Layout

    private var lyricsModeLayout: some View {
        VStack(spacing: 12) {
            compactPaneHeader
            SyncedLyricsView(player: player, store: lyricsStore)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            ThinScrubberRow(
                player: player,
                showQualityLabel: false,
                showTotalDuration: player.settings.showTotalDuration,
                reduceMotion: reduceMotion,
                hapticEnabled: hapticsEnabled,
                onTapQuality: {},
                onTapSleepTimer: { showSleepTimer = true },
                onToggleDurationMode: { player.settings.showTotalDuration.toggle() }
            )
            defaultTransportRow(compact: true)
            playerActionRow
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 12)
    }

    // MARK: - 4. Inline Queue Pane Layout (Android PlayerPane.Queue Parity)

    private var inlineQueueModeLayout: some View {
        VStack(spacing: 10) {
            compactPaneHeader
            InlineQueuePaneView(player: player, online: online) { song in
                infoSongOverride = song
                showSongInfo = true
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            playerActionRow
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
    }

    private var compactPaneHeader: some View {
        HStack(spacing: 12) {
            SongArtworkView(
                song: player.currentSong,
                size: 42,
                cornerRadius: 8,
                preservePreviousDuringLoad: true
            )
            VStack(alignment: .leading, spacing: 2) {
                Text(player.currentSong?.title ?? "Not Playing")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(player.currentSong?.artist ?? "—")
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.68))
                    .lineLimit(1)
            }
            Spacer()
            circularControlButton(
                systemImage: "ellipsis",
                tint: .white,
                accessibilityLabel: "More Options"
            ) {
                ReChordHaptics.tap(enabled: hapticsEnabled)
                showContextMenu = true
            }
        }
        .padding(.top, 28)
    }

    // MARK: - 5. Music Video Layout

    private var musicVideoLayout: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 32)

            ZStack(alignment: .bottomTrailing) {
                if let videoPlayer = player.activeVideoPlayer {
                    MusicVideoPlayerView(
                        player: videoPlayer,
                        videoGravity: videoFillAspect ? .resizeAspectFill : .resizeAspect,
                        onReadyForDisplayChange: { ready in
                            isVideoReady = ready
                        }
                    )
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .background(Color.black)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay {
                        if !isVideoReady {
                            ZStack {
                                SongArtworkView(song: player.currentSong, size: nil, cornerRadius: 16, showBorder: false)
                                    .opacity(0.35)
                                ProgressView("Loading Video…")
                                    .tint(.white)
                                    .foregroundStyle(.white)
                                    .font(.caption.weight(.semibold))
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        }
                    }
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(.white.opacity(0.16), lineWidth: 0.75)
                    )
                    .onTapGesture {
                        withAnimation(.snappy(duration: 0.2)) {
                            videoFillAspect.toggle()
                        }
                    }

                    HStack(spacing: 8) {
                        Button {
                            withAnimation(.snappy(duration: 0.2)) {
                                videoFillAspect.toggle()
                            }
                        } label: {
                            Image(systemName: videoFillAspect ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(7)
                                .background(Color.black.opacity(0.62), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(videoFillAspect ? "Fit Video" : "Fill Video")

                        Button {
                            showMusicVideo = false
                        } label: {
                            Label("Audio", systemImage: "music.note")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Color.black.opacity(0.62), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(10)
                } else {
                    ZStack {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Color.black.opacity(0.55))
                        ProgressView("Attaching Music Video…")
                            .tint(.white)
                            .foregroundStyle(.white)
                    }
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, 16)

            if player.settings.showNerdStats {
                nerdStatsStrip
                    .padding(.top, 10)
            }

            Spacer(minLength: 14)

            VStack(spacing: 0) {
                defaultCreditsRow
                    .padding(.bottom, 6)
                defaultInlineLyricsSlot
                ThinScrubberRow(
                    player: player,
                    showQualityLabel: true,
                    showTotalDuration: player.settings.showTotalDuration,
                    reduceMotion: reduceMotion,
                    hapticEnabled: hapticsEnabled,
                    onTapQuality: { showAudioPipeline = true },
                    onTapSleepTimer: { showSleepTimer = true },
                    onToggleDurationMode: { player.settings.showTotalDuration.toggle() }
                )

                if player.settings.hideVolumeBar {
                    Spacer(minLength: 10)
                    defaultTransportRow(compact: false)
                    Spacer(minLength: 10)
                } else {
                    defaultTransportRow(compact: false)
                        .padding(.vertical, 12)
                    ThinVolumeRow(hapticEnabled: hapticsEnabled)
                        .padding(.bottom, 8)
                }

                playerActionRow
            }
            .padding(.horizontal, 24)
        }
        .padding(.bottom, 12)
    }

    // MARK: - Shared Controls (Android PlayerControls.kt Parity)

    private var playbackQualityLabel: some View {
        let fmt = player.activeFormat
        let badge = fmt.technicalBadgeText
            ?? player.currentSong?.technicalBadgeText
            ?? "Audio Pipeline"
        let isHiRes = fmt.isHiRes
        let isLossless = fmt.isLossless

        return Button {
            ReChordHaptics.tap(enabled: hapticsEnabled)
            showAudioPipeline = true
        } label: {
            HStack(spacing: 4) {
                Image(systemName: isLossless ? "waveform.circle.fill" : "waveform")
                    .font(.system(size: 10, weight: .semibold))
                Text(badge)
                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
            }
            .foregroundStyle(isHiRes ? ReChordPalette.hiResGold : .white.opacity(0.76))
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(
                (isHiRes ? ReChordPalette.hiResGold.opacity(0.14) : Color.white.opacity(0.08)),
                in: Capsule()
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Audio quality: \(badge)")
    }

    @ViewBuilder
    private var sleepTimerPill: some View {
        if let timerLabel = player.sleepTimerStatusLabel {
            Button {
                showSleepTimer = true
            } label: {
                Label(player.sleepTimerEndOfTrack ? ReChordL10n.string("after_this_song", fallback: "After this song") : timerLabel, systemImage: "moon.zzz.fill")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.84))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3.5)
                    .background(Color.white.opacity(0.12), in: Capsule())
            }
            .buttonStyle(.plain)
        }
    }

    /// Balanced 3-slot bottom dock matching Android `PlayerControls.kt` `PlayerActionRow`:
    /// When `showQueue` is active, center slot smoothly expands into the 3-mode Queue capsule (Shuffle · Repeat · Clear)!
    private var playerActionRow: some View {
        GeometryReader { geo in
            let compactInset = showQueue ? 8 : max(12, (geo.size.width - 88 - 128) / 4)

            HStack(spacing: 0) {
                // Left: Lyrics toggle
                Button {
                    ReChordHaptics.tap(enabled: hapticsEnabled)
                    showMusicVideo = false
                    showQueue = false
                    showLyrics.toggle()
                } label: {
                    Image(systemName: showLyrics ? "quote.bubble.fill" : "quote.bubble")
                        .font(.system(size: 21, weight: .medium))
                        .foregroundStyle(showLyrics ? .black : .white.opacity(0.74))
                        .frame(width: 35, height: 35)
                        .background(
                            showLyrics ? Color.white.opacity(0.90) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(showLyrics ? "Close Lyrics" : "Open Lyrics")

                Spacer(minLength: 0)

                // Center: Either animated 3-mode Queue capsule (Shuffle · Repeat · Clear) OR AirPlay Route Picker
                if showQueue {
                    HStack(spacing: 4) {
                        queueModePillButton(
                            systemImage: "shuffle",
                            isActive: player.queue.isShuffled,
                            accessibilityLabel: "Shuffle"
                        ) {
                            ReChordHaptics.tap(enabled: hapticsEnabled)
                            player.toggleShuffle()
                        }

                        queueModePillButton(
                            systemImage: player.queue.repeatMode == .one ? "repeat.1" : "repeat",
                            isActive: player.queue.repeatMode != .off,
                            accessibilityLabel: "Repeat"
                        ) {
                            ReChordHaptics.tap(enabled: hapticsEnabled)
                            player.cycleRepeatMode()
                        }

                        queueModePillButton(
                            systemImage: "infinity",
                            isActive: !player.settings.dontRepeatSongs,
                            accessibilityLabel: "Autoplay"
                        ) {
                            ReChordHaptics.tap(enabled: hapticsEnabled)
                            player.settings.dontRepeatSongs.toggle()
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.12), in: Capsule(style: .continuous))
                    .overlay(Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 0.75))
                    .transition(.scale(scale: 0.88).combined(with: .opacity))
                } else {
                    AirPlayRoutePicker(tintColor: .white.opacity(0.74))
                        .frame(width: 44, height: 44)
                        .accessibilityLabel("Audio Output")
                        .transition(.opacity)
                }

                Spacer(minLength: 0)

                // Right: Inline Queue toggle
                Button {
                    ReChordHaptics.tap(enabled: hapticsEnabled)
                    showLyrics = false
                    showMusicVideo = false
                    showQueue.toggle()
                } label: {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 21, weight: .medium))
                        .foregroundStyle(showQueue ? .black : .white.opacity(0.74))
                        .frame(width: 35, height: 35)
                        .background(
                            showQueue ? Color.white.opacity(0.90) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(showQueue ? "Close Queue" : "Up Next Queue")
            }
            .padding(.horizontal, compactInset)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.80), value: showQueue)
        }
        .frame(height: 44)
    }

    private func queueModePillButton(
        systemImage: String,
        isActive: Bool,
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(isActive ? .black : .white.opacity(0.76))
                .frame(width: 34, height: 30)
                .background(isActive ? Color.white : Color.clear, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
    }

    private func circularControlButton(
        systemImage: String,
        tint: Color,
        accessibilityLabel: String,
        extraScale: CGFloat = 1.0,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Circle()
                .fill(.white.opacity(0.14))
                .overlay(Circle().strokeBorder(.white.opacity(0.12), lineWidth: 0.75))
                .frame(width: 36, height: 36)
                .overlay(
                    Image(systemName: systemImage)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(tint)
                )
                .scaleEffect(extraScale)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(ScalePressButtonStyle())
        .accessibilityLabel(accessibilityLabel)
    }

    private func triggerSkipNudge(isNext: Bool) {
        guard !reduceMotion else { return }
        withAnimation(.spring(response: 0.16, dampingFraction: 0.56)) {
            if isNext { nextNudge = 6 } else { prevNudge = -6 }
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))
            withAnimation(.spring(response: 0.28, dampingFraction: 0.72)) {
                if isNext { nextNudge = 0 } else { prevNudge = 0 }
            }
        }
    }

    private func triggerHeartPop() {
        guard !reduceMotion else { return }
        withAnimation(.spring(response: 0.20, dampingFraction: 0.45)) {
            heartPopScale = 1.24
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(140))
            withAnimation(.spring(response: 0.28, dampingFraction: 0.72)) {
                heartPopScale = 1.0
            }
        }
    }
}

// MARK: - Lyrics Offset Adjustment Sheet

private struct LyricsOffsetSheet: View {
    let store: LyricsStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        NavigationStack {
            VStack(spacing: 20) {
                Text(String(format: "%+.2f s", Double(store.offsetMs) / 1000.0))
                    .font(.system(size: 32, weight: .bold).monospacedDigit())
                    .foregroundStyle(colors.onBackground)

                HStack(spacing: 12) {
                    offsetButton("-0.5s", delta: -500, colors: colors)
                    offsetButton("-0.1s", delta: -100, colors: colors)
                    offsetButton("Reset", delta: nil, colors: colors)
                    offsetButton("+0.1s", delta: 100, colors: colors)
                    offsetButton("+0.5s", delta: 500, colors: colors)
                }

                Text("Adjust timing if synced lyrics appear ahead or behind the audio.")
                    .font(.footnote)
                    .foregroundStyle(colors.onSurfaceVariant)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(colors.background.ignoresSafeArea())
            .navigationTitle(ReChordL10n.string("lyrics_offset", fallback: "Lyrics offset"))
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
        .presentationDetents([.height(260)])
    }

    private func offsetButton(_ label: String, delta: Int64?, colors: ReChordColors) -> some View {
        Button(label) {
            if let delta {
                store.nudgeOffset(by: delta)
            } else {
                store.resetOffset()
            }
        }
        .font(.system(size: 13, weight: .semibold).monospacedDigit())
        .foregroundStyle(colors.onBackground)
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(colors.surfaceVariant, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .buttonStyle(.plain)
    }
}

// MARK: - ThinSlider Progress Scrubber (44pt Hit Target, Shimmer, Haptics, Tappable Duration & Badges)

private struct ThinScrubberRow: View {
    let player: ReChordPlayerEngine
    let showQualityLabel: Bool
    let showTotalDuration: Bool
    let reduceMotion: Bool
    let hapticEnabled: Bool
    let onTapQuality: () -> Void
    let onTapSleepTimer: () -> Void
    let onToggleDurationMode: () -> Void

    @State private var isDragging = false
    @State private var dragFraction: Double = 0
    @State private var shimmerPhase: CGFloat = -0.5

    var body: some View {
        let duration = max(0, player.clock.duration)
        let current = isDragging ? (duration * dragFraction) : player.clock.currentTime
        let progress = duration > 0 ? min(1, max(0, current / duration)) : 0
        let remaining = max(0, duration - current)
        let fmt = player.activeFormat
        let badge = fmt.technicalBadgeText ?? player.currentSong?.technicalBadgeText ?? "Audio Pipeline"

        VStack(spacing: 0) {
            GeometryReader { geo in
                let trackHeight: CGFloat = isDragging ? 10 : 6
                ZStack(alignment: .leading) {
                    Capsule(style: .continuous)
                        .fill(.white.opacity(0.22))
                        .frame(height: trackHeight)

                    if player.isBuffering && !reduceMotion {
                        Capsule(style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [.clear, .white.opacity(0.45), .clear],
                                    startPoint: UnitPoint(x: shimmerPhase, y: 0.5),
                                    endPoint: UnitPoint(x: shimmerPhase + 0.5, y: 0.5)
                                )
                            )
                            .frame(height: trackHeight)
                            .onAppear {
                                withAnimation(.linear(duration: 1.1).repeatForever(autoreverses: false)) {
                                    shimmerPhase = 1.2
                                }
                            }
                    }

                    Capsule(style: .continuous)
                        .fill(.white.opacity(isDragging ? 1.0 : 0.88))
                        .frame(width: max(trackHeight, geo.size.width * progress), height: trackHeight)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard duration > 0 else { return }
                            if !isDragging {
                                ReChordHaptics.tap(enabled: hapticEnabled)
                            }
                            isDragging = true
                            dragFraction = min(1, max(0, Double(value.location.x / max(1, geo.size.width))))
                        }
                        .onEnded { value in
                            guard duration > 0 else {
                                isDragging = false
                                return
                            }
                            let frac = min(1, max(0, Double(value.location.x / max(1, geo.size.width))))
                            isDragging = false
                            player.seek(to: duration * frac)
                        }
                )
                .animation(.easeOut(duration: 0.14), value: isDragging)
            }
            .frame(height: 44)
            .padding(.vertical, -10)

            HStack(alignment: .center, spacing: 6) {
                Text(Self.formatTime(current))
                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.58))

                Spacer(minLength: 4)

                if showQualityLabel {
                    HStack(spacing: 6) {
                        Button(action: onTapQuality) {
                            HStack(spacing: 4) {
                                Image(systemName: fmt.isLossless ? "waveform.circle.fill" : "waveform")
                                    .font(.system(size: 9.5, weight: .semibold))
                                Text(badge)
                                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                    .lineLimit(1)
                            }
                            .foregroundStyle(fmt.isHiRes ? ReChordPalette.hiResGold : .white.opacity(0.76))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(
                                fmt.isHiRes ? ReChordPalette.hiResGold.opacity(0.14) : Color.white.opacity(0.08),
                                in: Capsule()
                            )
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)

                        if let timerLabel = player.sleepTimerStatusLabel {
                            Button(action: onTapSleepTimer) {
                                Label(player.sleepTimerEndOfTrack ? "End" : timerLabel, systemImage: "moon.zzz.fill")
                                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.84))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2.5)
                                    .background(Color.white.opacity(0.12), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    Spacer(minLength: 4)
                }

                // Tappable right timestamp toggles remaining ↔ total duration
                Button(action: onToggleDurationMode) {
                    Text(showTotalDuration ? Self.formatTime(duration) : "-\(Self.formatTime(remaining))")
                        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.58))
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Toggle remaining or total duration")
            }
            .padding(.top, 2)
        }
    }

    private static func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded(.down))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - Interactive Draggable Volume Row (44pt Hit Target + Interactive Speaker Icons)

private struct ThinVolumeRow: View {
    let hapticEnabled: Bool
    @State private var volume: Double = Self.readSystemVolume()
    @State private var isDragging = false

    private static func readSystemVolume() -> Double {
        #if os(iOS)
        Double(AVAudioSession.sharedInstance().outputVolume)
        #else
        0.75
        #endif
    }

    var body: some View {
        HStack(spacing: 8) {
            Button {
                ReChordHaptics.tap(enabled: hapticEnabled)
                let next = max(0, volume - 0.10)
                volume = next
                SystemVolumeBridge.shared.setVolume(Float(next))
            } label: {
                Image(systemName: volume <= 0.01 ? "speaker.slash.fill" : "speaker.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.58))
                    .frame(width: 28, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Decrease Volume")

            GeometryReader { geo in
                let trackHeight: CGFloat = isDragging ? 10 : 6
                ZStack(alignment: .leading) {
                    Capsule(style: .continuous)
                        .fill(.white.opacity(0.20))
                        .frame(height: trackHeight)
                    Capsule(style: .continuous)
                        .fill(.white.opacity(isDragging ? 0.96 : 0.78))
                        .frame(width: max(trackHeight, geo.size.width * min(1, max(0, volume))), height: trackHeight)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            if !isDragging {
                                ReChordHaptics.tap(enabled: hapticEnabled)
                            }
                            isDragging = true
                            let next = min(1, max(0, Double(value.location.x / max(1, geo.size.width))))
                            volume = next
                            SystemVolumeBridge.shared.setVolume(Float(next))
                        }
                        .onEnded { value in
                            let next = min(1, max(0, Double(value.location.x / max(1, geo.size.width))))
                            volume = next
                            SystemVolumeBridge.shared.setVolume(Float(next))
                            isDragging = false
                        }
                )
                .animation(.easeOut(duration: 0.14), value: isDragging)
            }
            .frame(height: 44)

            Button {
                ReChordHaptics.tap(enabled: hapticEnabled)
                let next = min(1, volume + 0.10)
                volume = next
                SystemVolumeBridge.shared.setVolume(Float(next))
            } label: {
                Image(systemName: "speaker.wave.3.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.58))
                    .frame(width: 28, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Increase Volume")
        }
        .padding(.vertical, -8)
        .background {
            #if os(iOS)
            HiddenSystemVolumeHost()
                .frame(width: 1, height: 1)
                .opacity(0.001)
                .allowsHitTesting(false)
            #endif
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("AVSystemController_SystemVolumeDidChangeNotification"))) { _ in
            if !isDragging {
                volume = Self.readSystemVolume()
            }
        }
    }
}

#if os(iOS)
private struct HiddenSystemVolumeHost: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        SystemVolumeBridge.shared.volumeView
    }

    func updateUIView(_ uiView: MPVolumeView, context: Context) {}
}
#endif

@MainActor
private final class SystemVolumeBridge {
    static let shared = SystemVolumeBridge()

    #if os(iOS)
    fileprivate lazy var volumeView: MPVolumeView = {
        let view = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        view.alpha = 0.001
        return view
    }()
    #endif

    func setVolume(_ value: Float) {
        #if os(iOS)
        let clamped = min(1, max(0, value))
        if let slider = volumeView.subviews.first(where: { $0 is UISlider }) as? UISlider {
            slider.value = clamped
            slider.sendActions(for: .valueChanged)
        }
        #endif
    }
}

// MARK: - Live Lyric Preview Line (Smooth Crossfade via .id)

private struct InlineLiveLyricLine: View {
    let clock: PlaybackClock
    let lyrics: LyricsResult
    let offsetMs: Int64
    let fontSize: CGFloat
    let lineLimit: Int
    let reduceMotion: Bool

    var body: some View {
        let posMs = Int64((clock.currentTime * 1_000.0).rounded())
        let activeIdx = lyrics.activeLineIndex(at: posMs, offsetMs: offsetMs)
        let activeLine = activeIdx.flatMap { $0 < lyrics.lines.count ? lyrics.lines[$0] : nil }
        let lineText = (activeLine?.isGap == false) ? (activeLine?.text ?? "") : ""

        ZStack(alignment: .leading) {
            if !lineText.isEmpty {
                Text(lineText)
                    .font(.system(size: fontSize, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.86))
                    .lineLimit(lineLimit)
                    .id(activeIdx ?? -1)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: activeIdx)
    }
}

// MARK: - Button Styles

private struct TransportPressButtonStyle: ButtonStyle {
    var circleSize: CGFloat = 60

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                Circle()
                    .fill(.white.opacity(configuration.isPressed ? 0.18 : 0.0))
                    .frame(width: circleSize, height: circleSize)
            )
            .scaleEffect(configuration.isPressed ? 0.90 : 1.0)
            .animation(.spring(response: 0.22, dampingFraction: 0.68), value: configuration.isPressed)
    }
}

private struct ScalePressButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.86 : 1.0)
            .opacity(configuration.isPressed ? 0.74 : 1.0)
            .animation(.spring(response: 0.22, dampingFraction: 0.65), value: configuration.isPressed)
    }
}
