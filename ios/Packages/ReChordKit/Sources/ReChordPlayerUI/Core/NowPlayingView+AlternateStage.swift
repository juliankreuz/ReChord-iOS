// NowPlayingView — Alternate Skins landscape controls, skin stage switcher & poster lyrics slot.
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
import ReChordDesignSystem
import SwiftUI

extension NowPlayingView {
    @ViewBuilder
    func alternateLandscapeControlsColumn(size: CGSize) -> some View {
        // Right half: Expressive lyrics / Credits / Adaptive pill row / Volume / Action Row
        if skin == .speaker {
                let shortLandscape = size.height < 420
                let controlsSpacing: CGFloat = shortLandscape ? 6 : 8
                VStack(spacing: 0) {
                    Spacer(minLength: 8)

                    VStack(alignment: .leading, spacing: controlsSpacing) {
                        VStack(alignment: .leading, spacing: 2) {
                            MarqueeText(
                                player.currentSong?.title ?? "Not Playing",
                                font: .system(size: 22, weight: .bold),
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
                                    font: .system(size: 15, weight: .regular),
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
                        }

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
                            .frame(height: 24, alignment: .leading)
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
                            onSkipNext: { player.skipNext(manual: true) },
                            onRotate: rotatePlayerAction(currentlyLandscape: true)
                        ) { pillW, pillH, iconSz in
                            Button {
                                ReChordHaptics.tap(enabled: hapticsEnabled)
                                showContextMenu = true
                            } label: {
                                FrostedPlaybackPill(
                                    systemImage: "ellipsis",
                                    tint: .white,
                                    pillWidth: pillW,
                                    pillHeight: pillH,
                                    iconSize: iconSz
                                )
                            }
                            .buttonStyle(PlaybackPillPressStyle(reduced: reduceMotion))
                            .accessibilityLabel("More Options")
                        }

                        if player.settings.showNerdStats {
                            nerdStatsStrip
                                .frame(maxWidth: .infinity, alignment: .center)
                        }

                        if !player.settings.hideVolumeBar(for: skin) {
                            ThinVolumeRow(hapticEnabled: hapticsEnabled)
                        }

                        if player.isAutomixCurrentlyAllowed, player.settings.automixLiveBadge, player.automixLiveStatus != nil {
                            automixLiveBadge
                                .frame(maxWidth: .infinity, alignment: .center)
                        }

                        HStack(spacing: 8) {
                            playbackQualityLabel
                            sleepTimerPill
                        }
                        .frame(maxWidth: .infinity, alignment: .center)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Spacer(minLength: 8)

                    playerActionRow
                        .padding(.bottom, 6)
                }
                .padding(.leading, 14)
                .padding(.trailing, 20)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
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
                        onRotate: rotatePlayerAction(currentlyLandscape: true)
                    ) { pillW, pillH, iconSz in
                        Button {
                            ReChordHaptics.tap(enabled: hapticsEnabled)
                            showContextMenu = true
                        } label: {
                            FrostedPlaybackPill(
                                systemImage: "ellipsis",
                                tint: .white,
                                pillWidth: pillW,
                                pillHeight: pillH,
                                iconSize: iconSz
                            )
                        }
                        .buttonStyle(PlaybackPillPressStyle(reduced: reduceMotion))
                        .accessibilityLabel("More Options")
                    }

                    if player.settings.showNerdStats {
                        nerdStatsStrip
                            .frame(maxWidth: .infinity, alignment: .center)
                    }

                    if !player.settings.hideVolumeBar(for: skin) {
                        ThinVolumeRow(hapticEnabled: hapticsEnabled)
                    }

                    if player.isAutomixCurrentlyAllowed, player.settings.automixLiveBadge, player.automixLiveStatus != nil {
                        automixLiveBadge
                            .frame(maxWidth: .infinity, alignment: .center)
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
    func alternateSkinStage(
        landscape: Bool,
        leftBleed: CGFloat = 0,
        mountTopInset: CGFloat = 0,
        maxStageBottom: CGFloat? = nil,
        posterCurveHeight: Double? = nil
    ) -> some View {
        let activeTint: ArtworkTintSample? = player.settings.dynamicArtworkTint ? tintSample : nil
        let allowAutomixArt = player.isAutomixCurrentlyAllowed && player.settings.automixArtTransition
        let activeAutomixLive = player.isAutomixCurrentlyAllowed ? player.automixLiveStatus : nil
        let activeAutomixUpcoming = player.isAutomixCurrentlyAllowed ? player.upcomingAutomixSummary : nil
        let activeAutomixVisual = player.isAutomixCurrentlyAllowed ? player.automixVisualState : nil
        let cancelAutomixOnScrub: (Bool) -> Void = { isScrubbing in
            if isScrubbing {
                player.cancelAutomixVisualForScrub()
            }
        }
        switch skin {
        case .vinyl:
            VinylSkinView(
                song: player.currentSong,
                previousSong: player.queue.previousSong,
                nextSong: player.queue.nextSong,
                skipSignalDirection: vinylSkipDirection,
                skipSignalNonce: vinylSkipNonce,
                isPlaying: player.isPlaying,
                isBuffering: player.isBuffering,
                finish: player.settings.vinylFinish,
                colorMode: player.settings.vinylColorMode,
                reduceAnimation: reduceMotion,
                wholeDisc: landscape ? player.settings.vinylFullDisc : false,
                customColorHex: player.settings.vinylCustomColorHex,
                secondaryColorHex: player.settings.vinylSecondaryColorHex,
                landscape: landscape,
                mountTopInset: mountTopInset,
                maxDiscBottom: maxStageBottom,
                tintSample: activeTint ?? .neutral,
                clock: player.clock,
                hapticEnabled: hapticsEnabled,
                automixLiveStatus: activeAutomixLive,
                upcomingAutomixSummary: activeAutomixUpcoming,
                automixVisualState: activeAutomixVisual,
                automixArtTransition: allowAutomixArt,
                onSeek: { player.seek(to: $0) },
                onScrubChanged: cancelAutomixOnScrub,
                onSkipNext: { player.skipNext(manual: true) },
                onSkipPrevious: { player.skipPrevious() }
            )
        case .poster:
            PosterSkinView(
                song: player.currentSong,
                isPlaying: player.isPlaying,
                isBuffering: player.isBuffering,
                isUsingRemoteTransport: player.isUsingRemoteTransport,
                showVisualizer: player.settings.posterVisualizer,
                reduceAnimation: reduceMotion,
                sideways: landscape,
                leftBleed: leftBleed,
                referenceCurveHeight: posterCurveHeight,
                tintSample: activeTint,
                showTotalDuration: player.settings.showTotalDuration,
                clock: player.clock,
                spectrumAnalyzer: player.spectrumAnalyzer,
                hapticEnabled: hapticsEnabled,
                animatedArtworkEnabled: canShowAnimatedCoverArt && player.settings.posterAnimatedArtwork,
                allowCanvasOverCellular: player.settings.canvasOverCellular,
                isCanvasPausedForTransition: isCanvasPausedForTransition,
                automixLiveStatus: activeAutomixLive,
                upcomingAutomixSummary: activeAutomixUpcoming,
                automixVisualState: activeAutomixVisual,
                automixArtTransition: allowAutomixArt,
                onSeek: { player.seek(to: $0) },
                onScrubChanged: cancelAutomixOnScrub,
                onSkipNext: { player.skipNext(manual: true) },
                onSkipPrevious: { player.skipPrevious() }
            )
        case .tapeDeck:
            TapeDeckSkinView(
                song: player.currentSong,
                isPlaying: player.isPlaying,
                isBuffering: player.isBuffering,
                finish: player.settings.tapeDeckFinish,
                cover: player.settings.tapeDeckCover,
                colorMode: player.settings.tapeDeckColorMode,
                customColorHex: player.settings.tapeDeckCustomColorHex,
                tapeColor: player.settings.tapeColor,
                reduceAnimation: reduceMotion,
                wholeReels: player.settings.tapeDeckWholeReels,
                reelsLevel: player.settings.tapeDeckReelsLevel,
                landscape: landscape,
                maxBottom: maxStageBottom,
                tintSample: activeTint,
                clock: player.clock,
                hapticEnabled: hapticsEnabled,
                automixLiveStatus: activeAutomixLive,
                upcomingAutomixSummary: activeAutomixUpcoming,
                automixVisualState: activeAutomixVisual,
                automixArtTransition: allowAutomixArt,
                onSeek: { player.seek(to: $0) },
                onScrubChanged: cancelAutomixOnScrub,
                onSkipNext: { player.skipNext(manual: true) },
                onSkipPrevious: { player.skipPrevious() }
            )
        case .speaker:
            SpeakerSkinView(
                song: player.currentSong,
                isPlaying: player.isPlaying,
                clock: player.clock,
                finish: player.settings.speakerConeFinish,
                colorMode: player.settings.speakerColorMode,
                customColorHex: player.settings.speakerCustomColorHex,
                fullView: player.settings.speakerFullView,
                moveWithMusic: player.settings.speakerMoveWithMusic,
                reduceAnimation: reduceMotion,
                landscape: landscape,
                tintSample: activeTint ?? .neutral,
                previewOnly: false,
                centeredPreview: false,
                mountTopInset: Double(mountTopInset),
                maxDiscBottom: maxStageBottom.map(Double.init),
                sampleBassEnergy: { [weak player] in
                    player?.sampleBassEnergy() ?? -1
                },
                hapticEnabled: hapticsEnabled,
                automixLiveStatus: activeAutomixLive,
                upcomingAutomixSummary: activeAutomixUpcoming,
                automixVisualState: activeAutomixVisual,
                automixArtTransition: allowAutomixArt,
                onSeekProgress: { [weak player] frac in
                    guard let player else { return }
                    let dur = player.clock.duration
                    if dur > 0 {
                        player.seek(to: dur * frac)
                    }
                },
                onScrubChanged: cancelAutomixOnScrub,
                onSkipNext: { player.skipNext(manual: true) },
                onSkipPrevious: { player.skipPrevious() }
            )
        case .default:
            EmptyView()
        }
    }

    var effectiveLyricsLanguageTag: String {
        let configured = player.settings.appLanguageCode.trimmingCharacters(in: .whitespacesAndNewlines)
        if !configured.isEmpty, configured != "system" {
            return configured
        }
        return Locale.current.language.languageCode?.identifier ?? "en"
    }

    @ViewBuilder
    var posterLyricsSlot: some View {
        let songId = player.currentSong?.videoId ?? ""
        let resolved = lyricsStore.resolvedMultiLines(swapped: player.settings.swapTranslatedLyrics)
        let hasSynced = lyricsStore.result?.isSynced == true
        let primaryLyrics = LyricsResult(
            songId: songId,
            lines: hasSynced ? resolved.primary : [],
            provider: lyricsStore.result?.provider ?? .auto
        )
        PosterExpressiveLyricsView(
            songTitle: player.currentSong?.title ?? "",
            tintSample: player.settings.dynamicArtworkTint ? tintSample : nil,
            clock: player.clock,
            lyrics: primaryLyrics,
            subTracks: hasSynced ? resolved.subTracks : [],
            displayedLines: hasSynced ? lyricsStore.displayedLines : nil,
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

}
