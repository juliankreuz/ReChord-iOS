// NowPlayingView — Synced lyrics overlay, inline queue pane & music video layouts.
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
    // MARK: - 3. Synced Lyrics Overlay Layout

    var lyricsModeLayout: some View {
        VStack(spacing: 12) {
            compactPaneHeader(onReturnToCover: {
                ReChordHaptics.tick(enabled: hapticsEnabled)
                showLyrics = false
            })
            .padding(.horizontal, 24)
            SyncedLyricsView(player: player, store: lyricsStore, accentColor: dynamicLyricAccent)
                .padding(.horizontal, 24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .rechordLeadingEdgeBackSwipe(
                    isEnabled: !hasBlockingOverlay,
                    reduceMotion: reduceMotion,
                    hapticEnabled: hapticsEnabled
                ) {
                    showLyrics = false
                }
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
            .padding(.horizontal, 24)
            defaultTransportRow(compact: true)
                .padding(.horizontal, 24)
            playerActionRow
                .padding(.horizontal, 24)
        }
        .padding(.bottom, 12)
    }

    // MARK: - 4. Inline Queue Pane Layout (Android PlayerPane.Queue Parity)

    var inlineQueueModeLayout: some View {
        VStack(spacing: 10) {
            compactPaneHeader(onReturnToCover: {
                ReChordHaptics.tick(enabled: hapticsEnabled)
                showQueue = false
            })
            .padding(.horizontal, 20)
            InlineQueuePaneView(player: player, online: online) { song in
                infoSongOverride = song
                showSongInfo = true
            }
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .rechordLeadingEdgeBackSwipe(
                isEnabled: !hasBlockingOverlay,
                reduceMotion: reduceMotion,
                hapticEnabled: hapticsEnabled
            ) {
                showQueue = false
            }
            playerActionRow
                .padding(.horizontal, 20)
        }
        .padding(.bottom, 12)
    }

    func compactPaneHeader(onReturnToCover: @escaping () -> Void) -> some View {
        let trackTitle = player.currentSong?.title ?? "Not Playing"
        let trackArtist = player.currentSong?.artist ?? "—"
        return HStack(spacing: 12) {
            Button(action: onReturnToCover) {
                HStack(spacing: 12) {
                    SongArtworkView(
                        song: player.currentSong,
                        size: 42,
                        cornerRadius: 8,
                        preservePreviousDuringLoad: true
                    )
                    VStack(alignment: .leading, spacing: 2) {
                        Text(trackTitle)
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(trackArtist)
                            .font(.system(size: 13))
                            .foregroundStyle(.white.opacity(0.68))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(trackTitle), \(trackArtist)")
            .accessibilityHint(ReChordL10n.string("back", fallback: "Back"))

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
        .contentShape(Rectangle())
        .simultaneousGesture(handleSheetDragGesture, isEnabled: !hasBlockingOverlay)
    }

    // MARK: - 5. Music Video Layout

    var activeVideoAspectRatio: Double {
        if let size = player.activeVideoPlayer?.currentItem?.presentationSize,
           size.width > 0, size.height > 0 {
            return Double(size.width / size.height)
        }
        return 16.0 / 9.0
    }

    var musicVideoLayout: some View {
        GeometryReader { geo in
            let isLandscape = geo.size.width > geo.size.height
            let square = player.settings.videoAspectSquare
            if isLandscape {
                HStack(spacing: 16) {
                    musicVideoStage(
                        maxWidth: max(180, geo.size.width * 0.54 - 24),
                        maxHeight: max(160, geo.size.height - 28),
                        square: square
                    )
                    .frame(width: geo.size.width * 0.54, height: geo.size.height)

                    VStack(spacing: 0) {
                        Spacer(minLength: 8)
                        defaultCreditsRow
                            .padding(.bottom, 6)
                        ThinScrubberRow(
                            player: player,
                            showQualityLabel: true,
                            showTotalDuration: player.settings.showTotalDuration,
                            reduceMotion: reduceMotion,
                            hapticEnabled: hapticsEnabled,
                            onTapQuality: { showAudioPipeline = true },
                            onTapSleepTimer: { showSleepTimer = true },
                            onTapAutomix: { showAutoMixOverview = true },
                            onToggleDurationMode: { player.settings.showTotalDuration.toggle() }
                        )
                        defaultTransportRow(compact: true)
                            .padding(.vertical, 8)
                        playerActionRow
                        Spacer(minLength: 8)
                    }
                    .padding(.trailing, 20)
                }
            } else {
                VStack(spacing: 0) {
                    Spacer(minLength: 32)

                    musicVideoStage(
                        maxWidth: max(180, geo.size.width - 32),
                        maxHeight: max(180, geo.size.height * 0.48),
                        square: square
                    )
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
                            onTapAutomix: { showAutoMixOverview = true },
                            onToggleDurationMode: { player.settings.showTotalDuration.toggle() }
                        )

                        if player.settings.hideVolumeBar(for: skin) {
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
        }
    }

    @ViewBuilder
    func musicVideoStage(maxWidth: CGFloat, maxHeight: CGFloat, square: Bool) -> some View {
        let fitted = VideoBoxLayoutMath.computeVideoBoxSize(
            maxWidth: Double(maxWidth),
            maxHeight: Double(maxHeight),
            videoAspect: activeVideoAspectRatio,
            square: square
        )
        ZStack(alignment: .bottomTrailing) {
            if let videoPlayer = player.activeVideoPlayer {
                MusicVideoPlayerView(
                    player: videoPlayer,
                    videoGravity: square ? .resizeAspectFill : .resizeAspect,
                    onReadyForDisplayChange: { ready in
                        isVideoReady = ready
                    }
                )
                .frame(width: fitted.width, height: fitted.height)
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
                    ReChordHaptics.tap(enabled: hapticsEnabled)
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                        player.settings.videoAspectSquare.toggle()
                    }
                }
                .offset(x: defaultSwipeState.offsetX * 0.55)
                .alternateTrackSwipe(
                    enabled: !hasBlockingOverlay,
                    reduceMotion: reduceMotion,
                    hapticEnabled: hapticsEnabled,
                    state: $defaultSwipeState,
                    onSkipNext: { player.skipNext(manual: true) },
                    onSkipPrevious: { player.skipPrevious() }
                )

                HStack(spacing: 8) {
                    Button {
                        ReChordHaptics.tap(enabled: hapticsEnabled)
                        withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                            player.settings.videoAspectSquare.toggle()
                        }
                    } label: {
                        Label(
                            square
                                ? ReChordL10n.string("video_aspect_original", fallback: "Original")
                                : ReChordL10n.string("video_aspect_square", fallback: "Square"),
                            systemImage: square ? "rectangle.arrowtriangle.2.outward" : "square"
                        )
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.black.opacity(0.62), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(square ? "Original video aspect" : "Square video aspect")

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
                let canResolveVideo = player.currentSong?.isYouTubeTrack == true
                    && player.settings.appMode != .localOnly
                ZStack {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color.black.opacity(0.55))
                    if canResolveVideo {
                        ProgressView("Attaching Music Video…")
                            .tint(.white)
                            .foregroundStyle(.white)
                    } else {
                        VStack(spacing: 8) {
                            Image(systemName: "video.slash")
                                .font(.system(size: 24, weight: .medium))
                                .foregroundStyle(.white.opacity(0.70))
                            Text(
                                ReChordL10n.string(
                                    "video_missing",
                                    fallback: "No music video available"
                                )
                            )
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white.opacity(0.75))
                        }
                    }
                }
                .frame(width: fitted.width, height: fitted.height)
                .overlay(alignment: .bottomTrailing) {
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
                    .padding(10)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }

}
