// NowPlayingView — Default Skin portrait & landscape layouts.
import AVFoundation
import CoreGraphics
#if os(iOS)
import MediaPlayer
import UIKit
#endif
import ReChordAudio
import ReChordCore
import ReChordSkinMath
import ReChordLibrary
import ReChordNetwork
import ReChordDesignSystem
import SwiftUI

extension NowPlayingView {
    // MARK: - 1. Default Skin (Portrait + Landscape Parity — Full-Bleed Hero & Framed Square)

    var defaultSkinLayout: some View {
        let shouldAutoHide = player.settings.fullBleedArtwork
            && player.settings.spotifyCanvasAutoHide
            && canShowAnimatedCoverArt
            && defaultCanvasReady
            && player.isPlaying
            && !hasBlockingOverlay
        return GeometryReader { geo in
            let safeAreaInsets = sheetSafeAreaInsets ?? geo.safeAreaInsets
            let isLandscape = geo.size.width > geo.size.height * 1.15
            if isLandscape {
                defaultLandscapeLayout(size: geo.size, safeAreaInsets: safeAreaInsets)
            } else {
                defaultPortraitLayout(size: geo.size, topSafeArea: safeAreaInsets.top)
            }
        }
        .contentShape(Rectangle())
        .simultaneousGesture(
            TapGesture().onEnded {
                if canvasControlsHidden {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
                        canvasControlsHidden = false
                    }
                }
                canvasAutoHideNonce &+= 1
            }
        )
        .task(id: "\(shouldAutoHide)|\(canvasAutoHideNonce)|\(player.currentSong?.videoId ?? "")") {
            guard shouldAutoHide else {
                if canvasControlsHidden {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
                        canvasControlsHidden = false
                    }
                }
                return
            }
            try? await Task.sleep(nanoseconds: 4_500_000_000)
            if !Task.isCancelled {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.45)) {
                    canvasControlsHidden = true
                }
            }
        }
    }

    func defaultFullBleedFeatherGradient(startPoint: UnitPoint, endPoint: UnitPoint) -> LinearGradient {
        let stops = PosterExpressiveMath.smootherStepFeatherStops().map { stop in
            Gradient.Stop(color: Color.white.opacity(stop.opacity), location: stop.location)
        }
        return LinearGradient(stops: stops, startPoint: startPoint, endPoint: endPoint)
    }

    /// Exact Android `LandscapePlayer.kt` right-edge dissolve (`LANDSCAPE_FULL_BLEED_RIGHT_FADE = 0.28f`).
    func defaultLandscapeFullBleedMask() -> LinearGradient {
        var stops: [Gradient.Stop] = [
            .init(color: .white, location: 0.0),
            .init(color: .white, location: 0.72),
        ]
        let steps = 10
        for i in 1...steps {
            let t = Double(i) / Double(steps)
            let alpha = 1.0 - PosterExpressiveMath.smootherstep(t)
            stops.append(.init(color: .white.opacity(alpha), location: 0.72 + 0.28 * t))
        }
        return LinearGradient(stops: stops, startPoint: .leading, endPoint: .trailing)
    }

    @ViewBuilder
    func defaultUnloadedArtTile(side: CGFloat) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.black.opacity(0.18))
            Image(systemName: "music.note")
                .font(.system(size: 40, weight: .medium))
                .foregroundStyle(.white.opacity(0.35))
        }
        .frame(width: side, height: side)
    }

    func defaultPortraitLayout(size: CGSize, topSafeArea: CGFloat = 0) -> some View {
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

                    ZStack {
                        AutomixCoverTransitionView(
                            song: player.currentSong,
                            visualState: player.automixVisualState,
                            enabled: player.settings.automixEnabled && player.settings.automixArtTransition,
                            reduceMotion: reduceMotion,
                            size: nil,
                            cornerRadius: 0,
                            showsPlaceholderSymbol: false,
                            placeholderColor: .clear,
                            showBorder: false,
                            preservePreviousDuringLoad: true,
                            onImageLoaded: { defaultArtLoaded = ($0 != nil) }
                        )
                        CanvasArtworkOverlay(
                            song: player.currentSong,
                            isPlaying: player.isPlaying,
                            isActive: canShowAnimatedCoverArt,
                            isPausedForTransition: isCanvasPausedForTransition,
                            enabled: player.settings.animatedCoverArt && player.settings.appMode != .localOnly,
                            allowCellular: player.settings.canvasOverCellular,
                            preferPortrait: true,
                            reduceAnimation: reduceMotion,
                            onReadyChanged: { ready in
                                defaultCanvasReady = ready
                                if !ready { canvasControlsHidden = false }
                            }
                        )
                    }
                    .frame(width: size.width)
                    .frame(maxHeight: .infinity)
                    .mask(defaultFullBleedFeatherGradient(startPoint: .top, endPoint: .bottom))
                }
                .frame(width: size.width)
                .frame(maxHeight: .infinity)
                .nowPlayingDockTarget(
                    cornerRadius: 0,
                    usesCustomShapeMask: true,
                    enabled: !showLyrics && !showQueue && !showMusicVideo
                )
                .overlay(alignment: .top) {
                    LinearGradient(
                        colors: [Color.black.opacity(0.32), .clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 80)
                    .allowsHitTesting(false)
                }
                .padding(.top, sheetController != nil ? -topSafeArea : 0)
                .ignoresSafeArea(edges: sheetController == nil ? .top : [])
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
                let useNativeAspect = player.settings.nativeAspectArtwork
                let artBox: CGSize = {
                    if useNativeAspect {
                        let fitted = NativeCoverAspectMath.fitNativeAspectBox(
                            maxWidth: Double(framedSide),
                            maxHeight: Double(framedSide),
                            aspect: defaultArtAspect
                        )
                        return CGSize(width: max(80, fitted.width), height: max(80, fitted.height))
                    }
                    return CGSize(width: framedSide, height: framedSide)
                }()

                Spacer(minLength: 28)

                // Clean framed cover art (8 pt TileShape, native aspect ratio when enabled, zero hairline border, shadow ONLY when loaded, 0.86 pause scale)
                ZStack {
                    if !defaultArtLoaded {
                        defaultUnloadedArtTile(side: min(artBox.width, artBox.height))
                    }
                    AutomixCoverTransitionView(
                        song: player.currentSong,
                        visualState: player.automixVisualState,
                        enabled: player.settings.automixEnabled && player.settings.automixArtTransition,
                        reduceMotion: reduceMotion,
                        size: useNativeAspect ? nil : framedSide,
                        cornerRadius: 8,
                        showsPlaceholderSymbol: false,
                        placeholderColor: .clear,
                        showBorder: false,
                        preservePreviousDuringLoad: true,
                        onImageLoaded: { img in
                            defaultArtLoaded = (img != nil)
                            if let img, img.width > 0, img.height > 0 {
                                defaultArtAspect = Double(img.width) / Double(img.height)
                            } else if img == nil {
                                defaultArtAspect = 1.0
                            }
                        }
                    )
                    CanvasArtworkOverlay(
                        song: player.currentSong,
                        isPlaying: player.isPlaying,
                        isActive: canShowAnimatedCoverArt,
                        isPausedForTransition: isCanvasPausedForTransition,
                        enabled: player.settings.animatedCoverArt && player.settings.appMode != .localOnly,
                        allowCellular: player.settings.canvasOverCellular,
                        preferPortrait: false,
                        reduceAnimation: reduceMotion
                    )
                    .frame(width: artBox.width, height: artBox.height)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .frame(width: artBox.width, height: artBox.height)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: artBox)
                .shadow(
                    color: defaultArtLoaded ? .black.opacity(player.isPlaying ? 0.44 : 0.28) : .clear,
                    radius: defaultArtLoaded ? (player.isPlaying ? 22 : 12) : 0,
                    y: defaultArtLoaded ? (player.isPlaying ? 10 : 6) : 0
                )
                .scaleEffect(player.isPlaying ? 1.0 : PosterExpressiveMath.pausedArtScale)
                .nowPlayingDockTarget(
                    cornerRadius: 8,
                    usesCustomShapeMask: false,
                    targetScale: player.isPlaying ? 1.0 : CGFloat(PosterExpressiveMath.pausedArtScale),
                    enabled: !showLyrics && !showQueue && !showMusicVideo
                )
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
                    onTapAutomix: { showAutoMixOverview = true },
                    onToggleDurationMode: {
                        ReChordHaptics.tick(enabled: hapticsEnabled)
                        player.settings.showTotalDuration.toggle()
                    }
                )

                if player.settings.hideVolumeBar(for: .default) {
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
            .opacity(isFullBleed && canvasControlsHidden ? 0.14 : 1.0)
            .padding(.horizontal, 30)
            .padding(.bottom, 12)
        }
        .padding(.top, isFullBleed ? 0 : 10)
    }

    func defaultLandscapeLayout(size: CGSize, safeAreaInsets: EdgeInsets) -> some View {
        let isFullBleed = player.settings.fullBleedArtwork
        let artSide = max(160, min(size.height - 48, size.width * 0.44))
        let leftPaneWidth = size.width * 0.50
        let bleedWidth = leftPaneWidth + safeAreaInsets.leading
        let bleedHeight = size.height + safeAreaInsets.top + safeAreaInsets.bottom

        return HStack(spacing: isFullBleed ? 0 : 28) {
            if isFullBleed {
                // Edge-to-edge left half bleeding seamlessly behind leading/top/bottom safe areas
                // with Android's 28% smootherStep right-edge dissolve (zero cropping or black gutters).
                Color.clear
                    .frame(width: leftPaneWidth, height: size.height)
                    .overlay(alignment: .topLeading) {
                        ZStack {
                            if !defaultArtLoaded {
                                defaultUnloadedArtTile(side: min(artSide, 220))
                            }
                            ZStack {
                                AutomixCoverTransitionView(
                                    song: player.currentSong,
                                    visualState: player.automixVisualState,
                                    enabled: player.settings.automixEnabled && player.settings.automixArtTransition,
                                    reduceMotion: reduceMotion,
                                    size: nil,
                                    cornerRadius: 0,
                                    showsPlaceholderSymbol: false,
                                    placeholderColor: .clear,
                                    showBorder: false,
                                    preservePreviousDuringLoad: true,
                                    onImageLoaded: { defaultArtLoaded = ($0 != nil) }
                                )
                                CanvasArtworkOverlay(
                                    song: player.currentSong,
                                    isPlaying: player.isPlaying,
                                    isActive: canShowAnimatedCoverArt,
                                    isPausedForTransition: isCanvasPausedForTransition,
                                    enabled: player.settings.animatedCoverArt && player.settings.appMode != .localOnly,
                                    allowCellular: player.settings.canvasOverCellular,
                                    preferPortrait: false,
                                    reduceAnimation: reduceMotion
                                )
                            }
                            .frame(width: bleedWidth, height: bleedHeight)
                            .mask(defaultLandscapeFullBleedMask())
                        }
                        .frame(width: bleedWidth, height: bleedHeight)
                        .offset(x: -safeAreaInsets.leading + defaultSwipeState.offsetX * 0.6, y: -safeAreaInsets.top)
                    }
                    .contentShape(Rectangle())
                    .alternateTrackSwipe(
                        enabled: !showContextMenu,
                        reduceMotion: reduceMotion,
                        hapticEnabled: hapticsEnabled,
                        state: $defaultSwipeState,
                        onSkipNext: { player.skipNext(manual: true) },
                        onSkipPrevious: { player.skipPrevious() }
                    )
            } else {
                let useNativeAspect = player.settings.nativeAspectArtwork
                let artBox: CGSize = {
                    if useNativeAspect {
                        let fitted = NativeCoverAspectMath.fitNativeAspectBox(
                            maxWidth: Double(artSide),
                            maxHeight: Double(artSide),
                            aspect: defaultArtAspect
                        )
                        return CGSize(width: max(80, fitted.width), height: max(80, fitted.height))
                    }
                    return CGSize(width: artSide, height: artSide)
                }()

                VStack(spacing: 8) {
                    ZStack {
                        if !defaultArtLoaded {
                            defaultUnloadedArtTile(side: min(artBox.width, artBox.height))
                        }
                        AutomixCoverTransitionView(
                            song: player.currentSong,
                            visualState: player.automixVisualState,
                            enabled: player.settings.automixEnabled && player.settings.automixArtTransition,
                            reduceMotion: reduceMotion,
                            size: useNativeAspect ? nil : artSide,
                            cornerRadius: 10,
                            showsPlaceholderSymbol: false,
                            placeholderColor: .clear,
                            showBorder: false,
                            preservePreviousDuringLoad: true,
                            onImageLoaded: { img in
                                defaultArtLoaded = (img != nil)
                                if let img, img.width > 0, img.height > 0 {
                                    defaultArtAspect = Double(img.width) / Double(img.height)
                                } else if img == nil {
                                    defaultArtAspect = 1.0
                                }
                            }
                        )
                        CanvasArtworkOverlay(
                            song: player.currentSong,
                            isPlaying: player.isPlaying,
                            isActive: canShowAnimatedCoverArt,
                            isPausedForTransition: isCanvasPausedForTransition,
                            enabled: player.settings.animatedCoverArt && player.settings.appMode != .localOnly,
                            allowCellular: player.settings.canvasOverCellular,
                            preferPortrait: false,
                            reduceAnimation: reduceMotion
                        )
                        .frame(width: artBox.width, height: artBox.height)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .frame(width: artBox.width, height: artBox.height)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: artBox)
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
                if isFullBleed && player.settings.showNerdStats {
                    nerdStatsStrip
                        .padding(.bottom, 6)
                }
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
                    onTapAutomix: { showAutoMixOverview = true },
                    onToggleDurationMode: {
                        ReChordHaptics.tick(enabled: hapticsEnabled)
                        player.settings.showTotalDuration.toggle()
                    }
                )
                defaultTransportRow(compact: true)
                    .padding(.vertical, 6)
                if !player.settings.hideVolumeBar(for: .default) {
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

    var defaultCreditsRow: some View {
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
    var defaultInlineLyricsSlot: some View {
        if player.settings.syncedLyricsEnabled && !player.settings.hideLyricsPreview {
            ZStack(alignment: .leading) {
                if let result = lyricsStore.displayedResult, result.isSynced {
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
                            accentColor: dynamicLyricAccent,
                            reduceMotion: reduceMotion
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                } else if lyricsStore.isLoading {
                    AnimatedLyricsDots(
                        dotSize: 5.5,
                        spacing: 5,
                        tint: dynamicLyricAccent.opacity(0.82),
                        reduceAnimation: reduceMotion
                    )
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 24)
            .padding(.bottom, 4)
        }
    }

    @ViewBuilder
    var nerdStatsStrip: some View {
        let fmt = player.activeFormat
        if let text = fmt.nerdStatsSummary(fidelityScore: player.fidelityAssessment.score)
            ?? player.currentSong?.technicalBadgeText {
            Text(text)
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(.white.opacity(0.72))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Color.white.opacity(0.10), in: Capsule())
        }
    }

    /// Full-width transport row matching Android `PlayerControls.kt` `TransportRow`:
    /// loading spinner during buffering, large Play/Pause glyph (`64 pt` / `52 pt` compact in `90 pt` hit box),
    /// directional skip motion (`PlayerSkipMotion`), and haptics.
    func defaultTransportRow(compact: Bool) -> some View {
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

}
