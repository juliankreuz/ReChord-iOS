// NowPlayingView — Alternate Skins (Vinyl, Poster, Tape Deck, Speaker) portrait chrome & layout.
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
    // MARK: - 2. Alternate Skins Layout: Vinyl, Poster, Tape Deck (Portrait + Landscape Parity)

    var alternateSkinLayout: some View {
        GeometryReader { geo in
            let size = geo.size
            let safeAreaInsets = sheetSafeAreaInsets ?? geo.safeAreaInsets
            let isLandscape = size.width > size.height * 1.15
            let fullHeight = size.height + safeAreaInsets.top + safeAreaInsets.bottom

            let compactRail = size.height < 650
            let estimatedFooter: CGFloat = (player.settings.showNerdStats ? 156 : 128)
                - (player.settings.hideVolumeBar(for: skin) ? 44 : 0)

            let posterMetrics = PosterRimGeometry.portraitStageMetrics(
                fullHeight: Double(fullHeight),
                stageWidth: Double(size.width),
                bottomSafeInset: Double(safeAreaInsets.bottom),
                estimatedFooterHeight: Double(estimatedFooter),
                compact: compactRail
            )
            let fullPosterStageHeight = CGFloat(posterMetrics.stageHeight)
            let visiblePosterLayoutHeight = max(120, fullPosterStageHeight - safeAreaInsets.top)

            let fallbackCreditsHeight: CGFloat = 112
            let fallbackPortraitStageBottom = max(
                size.width * 0.72,
                fullHeight - safeAreaInsets.bottom - estimatedFooter - fallbackCreditsHeight - 24
            )
            let resolvedPortraitStageBottom: CGFloat = {
                if let measuredTopY = alternatePortraitCreditsTopY,
                   measuredTopY > 180,
                   measuredTopY < fullHeight - 80 {
                    return max(160, measuredTopY - 8)
                }
                return fallbackPortraitStageBottom
            }()

            let narrowLandscape = size.width < 680
            let landscapeStageWidth: CGFloat = {
                switch skin {
                case .speaker:
                    return size.width * (narrowLandscape ? 0.45 : 0.50)
                case .tapeDeck:
                    return size.width * (narrowLandscape ? 0.50 : 0.54)
                default:
                    return size.width * 0.54
                }
            }()

            let stageWidth = isLandscape ? landscapeStageWidth : size.width
            let stageHeight: CGFloat = {
                if isLandscape {
                    return fullHeight
                }
                return skin == .poster ? fullPosterStageHeight : fullHeight
            }()
            let stageOffsetY: CGFloat = -safeAreaInsets.top
            let stageLeftBleed: CGFloat = (isLandscape && skin == .poster) ? safeAreaInsets.leading : 0
            let stageMountTopInset: CGFloat = {
                if isLandscape {
                    return skin == .vinyl ? max(12, safeAreaInsets.top) : 0
                }
                return skin == .poster ? 0 : safeAreaInsets.top
            }()
            let stageMaxBottom: CGFloat? = (!isLandscape && skin != .poster) ? resolvedPortraitStageBottom : nil
            let clipTrailing = isLandscape && (skin == .vinyl || skin == .tapeDeck)
            let trailingAllowance: CGFloat = skin == .vinyl ? 18 : 0

            ZStack(alignment: .topLeading) {
                // Single persistent skin stage across Portrait ↔ Landscape so Vinyl, Tape Deck,
                // Speaker, and Poster keep 100% of their physics, angles, and mounted artwork
                // through every rotation with zero destruction/remount flicker.
                Color.clear
                    .frame(width: stageWidth, height: size.height)
                    .overlay(alignment: .topLeading) {
                        alternateSkinStage(
                            landscape: isLandscape,
                            leftBleed: stageLeftBleed,
                            mountTopInset: stageMountTopInset,
                            maxStageBottom: stageMaxBottom,
                            posterCurveHeight: isLandscape ? nil : posterMetrics.curveHeight
                        )
                        .frame(width: stageWidth, height: stageHeight)
                        .clipShape(
                            LandscapeStageTrailingClip(
                                enabled: clipTrailing,
                                trailingAllowance: trailingAllowance
                            )
                        )
                        .offset(y: stageOffsetY)
                    }

                if isLandscape {
                    HStack(spacing: 0) {
                        Color.clear
                            .frame(width: stageWidth, height: size.height)
                            .allowsHitTesting(false)
                        alternateLandscapeControlsColumn(size: size)
                    }
                } else {
                    alternatePortraitChromeOverlay(
                        size: size,
                        safeAreaInsets: safeAreaInsets,
                        fullHeight: fullHeight,
                        compactRail: compactRail,
                        visiblePosterLayoutHeight: visiblePosterLayoutHeight
                    )
                }
            }
            .coordinateSpace(name: "AlternatePortraitStage")
            .onChange(of: skin) { oldSkin, newSkin in
                if oldSkin == .poster || newSkin == .poster {
                    alternatePortraitCreditsTopY = nil
                }
            }
            .onChange(of: isLandscape) { _, _ in
                alternatePortraitCreditsTopY = nil
            }
        }
    }

    @ViewBuilder
    func alternatePortraitChromeOverlay(
        size: CGSize,
        safeAreaInsets: EdgeInsets,
        fullHeight: CGFloat,
        compactRail: Bool,
        visiblePosterLayoutHeight: CGFloat
    ) -> some View {
        let railTrailingClearance: CGFloat = compactRail ? 124 : 72

        if skin == .poster {
            VStack(spacing: 0) {
                ZStack(alignment: .bottomTrailing) {
                    VStack(spacing: 0) {
                        Color.clear
                            .frame(width: size.width, height: visiblePosterLayoutHeight)
                            .allowsHitTesting(false)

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
                                .padding(.bottom, 12)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    }

                    alternatePortraitPillRail(compact: compactRail)
                        .padding(.trailing, 14)
                        .padding(.bottom, 12)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                alternatePortraitFooter
            }
        } else {
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                    .allowsHitTesting(false)

                HStack(alignment: .bottom, spacing: 10) {
                    alternateCreditsBlock(includeInlineLyric: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.bottom, 4)
                        .onGeometryChange(for: CGFloat.self) { proxy in
                            proxy.frame(in: .named("AlternatePortraitStage")).minY
                        } action: { newTopY in
                            guard size.height > size.width else { return }
                            let fullScreenTopY = newTopY + safeAreaInsets.top
                            guard fullScreenTopY > 180, fullScreenTopY < fullHeight - 80 else { return }
                            if let prev = alternatePortraitCreditsTopY, abs(prev - fullScreenTopY) <= 1.5 {
                                return
                            }
                            alternatePortraitCreditsTopY = fullScreenTopY
                        }

                    alternatePortraitPillRail(compact: compactRail)
                }
                .padding(.leading, 20)
                .padding(.trailing, 14)
                .padding(.bottom, 10)

                alternatePortraitFooter
            }
        }
    }

    var alternatePortraitFooter: some View {
        // Footer: Nerd Stats + Volume + Quality/Sleep Timer + 3-slot Action Row
        VStack(spacing: 6) {
            if player.settings.showNerdStats {
                nerdStatsStrip
            }

            if !player.settings.hideVolumeBar(for: skin) {
                ThinVolumeRow(hapticEnabled: hapticsEnabled)
                    .padding(.horizontal, 2)
            }

            if player.settings.automixLiveBadge, player.automixLiveStatus != nil {
                automixLiveBadge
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

    @ViewBuilder
    func alternateCreditsBlock(includeInlineLyric: Bool) -> some View {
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
                                lineLimit: 2,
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
                .frame(height: 32, alignment: .leading)
                .padding(.top, 4)
            }
        }
    }

    /// Android `rotatePill` action (nil when the device cannot rotate on demand, e.g. iPad).
    func rotatePlayerAction(currentlyLandscape: Bool) -> (() -> Void)? {
        guard PlayerOrientationController.isRotationAvailable else { return nil }
        return { PlayerOrientationController.shared.toggle(currentlyLandscape: currentlyLandscape) }
    }

    func alternatePortraitPillRail(compact: Bool) -> some View {
        let rotate = rotatePlayerAction(currentlyLandscape: false)
        // Poster (and every compact rail) carries the rotate pill inside the rail;
        // Vinyl & Tape Deck float a single pill just above it (Android parity).
        let railHoldsRotate = skin == .poster || compact
        return VerticalPlaybackPillRail(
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
            onSkipPrevious: {
                if skin == .vinyl {
                    vinylSkipDirection = 1
                    vinylSkipNonce &+= 1
                }
                player.skipPrevious()
            },
            onTogglePlayPause: { player.togglePlayPause() },
            onSkipNext: {
                if skin == .vinyl {
                    vinylSkipDirection = -1
                    vinylSkipNonce &+= 1
                }
                player.skipNext(manual: true)
            },
            onRotate: railHoldsRotate ? rotate : nil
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
        .overlay(alignment: .topTrailing) {
            if !railHoldsRotate, let rotate {
                RotatePlayerPillButton(
                    reduceMotion: reduceMotion,
                    hapticEnabled: hapticsEnabled,
                    action: rotate
                )
                .offset(y: -48)
            }
        }
    }

}
