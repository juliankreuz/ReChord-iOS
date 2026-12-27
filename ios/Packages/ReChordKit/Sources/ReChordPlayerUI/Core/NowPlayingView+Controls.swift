// NowPlayingView — Shared transport controls, ThinScrubberRow, button styles & standalone modifiers.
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
    // MARK: - Shared Controls (Android PlayerControls.kt Parity)

    var playbackQualityLabel: some View {
        AudioQualityTierBadge(
            format: player.activeFormat,
            fallbackFormatText: player.currentSong?.technicalBadgeText,
            isUpgrading: player.isShowingUpgradingQualityBadge,
            compact: false,
            reduceMotion: reduceMotion,
            hapticEnabled: hapticsEnabled,
            onTap: { showAudioPipeline = true }
        )
    }

    @ViewBuilder
    var sleepTimerPill: some View {
        if let stopTitle = player.sleepTimerStopAfterTitle, player.sleepTimerStopAfterEntryId != nil {
            Button {
                showSleepTimer = true
            } label: {
                Label(
                    String(
                        format: ReChordL10n.string("stopping_after_track", fallback: "Stopping after %@"),
                        stopTitle
                    ),
                    systemImage: "stop.circle.fill"
                )
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.88))
                .lineLimit(1)
                .padding(.horizontal, 9)
                .padding(.vertical, 3.5)
                .background(Color.white.opacity(0.14), in: Capsule())
            }
            .buttonStyle(.plain)
        } else if let timerLabel = player.sleepTimerStatusLabel {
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

    @ViewBuilder
    var automixLiveBadge: some View {
        if player.settings.automixEnabled,
           player.settings.automixLiveBadge,
           let status = player.automixLiveStatus {
            Button {
                ReChordHaptics.tap(enabled: hapticsEnabled)
                showAutoMixOverview = true
            } label: {
                AutomixStatusBadgeView(status: status, reduceMotion: reduceMotion)
            }
            .buttonStyle(.plain)
            .transition(.scale(scale: 0.92).combined(with: .opacity))
        }
    }

    /// Balanced 3-slot bottom dock matching Android `PlayerControls.kt` `PlayerActionRow`:
    /// When `showQueue` is active, center slot smoothly expands into the 3-mode Queue capsule (Shuffle · Repeat · Clear)!
    var playerActionRow: some View {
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
                    Button {
                        ReChordHaptics.tap(enabled: hapticsEnabled)
                        showAudioOutput = true
                    } label: {
                        Image(systemName: "airplayaudio")
                            .font(.system(size: 21, weight: .medium))
                            .foregroundStyle(showAudioOutput ? .black : .white.opacity(0.74))
                            .frame(width: 35, height: 35)
                            .background(
                                showAudioOutput ? Color.white.opacity(0.90) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(ReChordL10n.string("audio_output", fallback: "Audio output"))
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

    func queueModePillButton(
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

    func circularControlButton(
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

    func triggerSkipNudge(isNext: Bool) {
        guard !reduceMotion else { return }
        skipNudgeTask?.cancel()
        withAnimation(.spring(response: 0.16, dampingFraction: 0.56)) {
            if isNext { nextNudge = 6 } else { prevNudge = -6 }
        }
        skipNudgeTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            withAnimation(.spring(response: 0.28, dampingFraction: 0.72)) {
                if isNext { nextNudge = 0 } else { prevNudge = 0 }
            }
        }
    }

    func triggerHeartPop() {
        guard !reduceMotion else { return }
        heartPopTask?.cancel()
        withAnimation(.spring(response: 0.20, dampingFraction: 0.45)) {
            heartPopScale = 1.24
        }
        heartPopTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled else { return }
            withAnimation(.spring(response: 0.28, dampingFraction: 0.72)) {
                heartPopScale = 1.0
            }
        }
    }
}

// MARK: - ThinSlider Progress Scrubber (44pt Hit Target, Shimmer, Haptics, Tappable Duration & Badges)

struct ThinScrubberRow: View {
    let player: ReChordPlayerEngine
    let showQualityLabel: Bool
    let showTotalDuration: Bool
    let reduceMotion: Bool
    let hapticEnabled: Bool
    let onTapQuality: () -> Void
    let onTapSleepTimer: () -> Void
    var onTapAutomix: (() -> Void)? = nil
    let onToggleDurationMode: () -> Void

    @Environment(\.nowPlayingSheetGestureState) private var sheetGestureState
    @GestureState private var isDragging = false
    @State private var scrubGestureToken = UUID()
    @State private var dragFraction: Double = 0
    @State private var shimmerPhase: CGFloat = -0.5

    var body: some View {
        let duration = max(0, player.clock.duration.isFinite ? player.clock.duration : 0)
        let rawCurrent = player.clock.currentTime.isFinite ? player.clock.currentTime : 0
        let current = isDragging ? (duration * dragFraction) : rawCurrent
        let progress = duration > 0 ? min(1, max(0, current / duration)) : 0
        let remaining = max(0, duration - current)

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
                                shimmerPhase = -0.5
                                withAnimation(.linear(duration: 1.1).repeatForever(autoreverses: false)) {
                                    shimmerPhase = 1.2
                                }
                            }
                            .onDisappear {
                                shimmerPhase = -0.5
                            }
                    }

                    Capsule(style: .continuous)
                        .fill(.white.opacity(isDragging ? 1.0 : 0.88))
                        .frame(width: max(trackHeight, geo.size.width * progress), height: trackHeight)

                    if showQualityLabel,
                       player.isAutomixCurrentlyAllowed,
                       duration > 8.0,
                       let upcoming = player.upcomingAutomixSummary,
                       upcoming.outgoingMixOutSeconds > 0 {
                        let mixStart = min(0.98, max(0.05, upcoming.outgoingMixOutSeconds / duration))
                        let mixEnd = min(
                            1.0,
                            max(mixStart, (upcoming.outgoingMixOutSeconds + upcoming.crossfadeDurationSeconds) / duration)
                        )
                        let isLive = player.automixLiveStatus != nil
                        let tailX = geo.size.width * mixStart
                        let tailW = max(trackHeight, geo.size.width * (mixEnd - mixStart))

                        Capsule(style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [
                                        .white.opacity(isLive ? 0.92 : 0.42),
                                        .white.opacity(isLive ? 0.35 : 0.14)
                                    ],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: tailW, height: trackHeight)
                            .offset(x: tailX)
                            .allowsHitTesting(false)

                        Capsule(style: .continuous)
                            .fill(.white.opacity(isLive ? 1.0 : 0.72))
                            .frame(width: 2, height: trackHeight + 4)
                            .offset(x: max(0, tailX - 1))
                            .allowsHitTesting(false)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .updating($isDragging) { _, state, _ in
                            guard duration > 0, sheetGestureState?.isSheetDragging != true else { return }
                            if !state {
                                ReChordHaptics.tap(enabled: hapticEnabled)
                            }
                            state = true
                        }
                        .onChanged { value in
                            guard duration > 0, sheetGestureState?.isSheetDragging != true else {
                                sheetGestureState?.setChildGestureActive(false, token: scrubGestureToken)
                                return
                            }
                            if player.automixVisualState != nil {
                                player.cancelAutomixVisualForScrub()
                            }
                            sheetGestureState?.setChildGestureActive(true, token: scrubGestureToken)
                            dragFraction = min(1, max(0, Double(value.location.x / max(1, geo.size.width))))
                        }
                        .onEnded { value in
                            sheetGestureState?.setChildGestureActive(false, token: scrubGestureToken)
                            guard duration > 0, sheetGestureState?.isSheetDragging != true else { return }
                            let frac = min(1, max(0, Double(value.location.x / max(1, geo.size.width))))
                            player.seek(to: duration * frac)
                        }
                )
                .onChange(of: isDragging) { _, nowDragging in
                    if nowDragging && sheetGestureState?.isSheetDragging != true {
                        sheetGestureState?.setChildGestureActive(true, token: scrubGestureToken)
                    } else {
                        sheetGestureState?.setChildGestureActive(false, token: scrubGestureToken)
                    }
                }
                .onDisappear {
                    sheetGestureState?.setChildGestureActive(false, token: scrubGestureToken)
                }
                .animation(.easeOut(duration: 0.14), value: isDragging)
            }
            .frame(height: 44)
            .padding(.vertical, -10)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Playback position")
            .accessibilityValue("\(Self.formatTime(current)) of \(Self.formatTime(duration))")
            .accessibilityAdjustableAction { direction in
                guard duration > 0 else { return }
                let step = max(5.0, min(15.0, duration * 0.05))
                switch direction {
                case .increment:
                    player.seek(to: min(duration, rawCurrent + step))
                case .decrement:
                    player.seek(to: max(0, rawCurrent - step))
                @unknown default:
                    break
                }
            }

            HStack(alignment: .center, spacing: 6) {
                Text(Self.formatTime(current))
                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.58))

                Spacer(minLength: 4)

                if showQualityLabel {
                    HStack(spacing: 6) {
                        AudioQualityTierBadge(
                            format: player.activeFormat,
                            fallbackFormatText: player.currentSong?.technicalBadgeText,
                            isUpgrading: player.isShowingUpgradingQualityBadge,
                            compact: true,
                            reduceMotion: reduceMotion,
                            hapticEnabled: hapticEnabled,
                            onTap: onTapQuality
                        )

                        if player.sleepTimerStopAfterEntryId != nil {
                            Button(action: onTapSleepTimer) {
                                Label(
                                    ReChordL10n.string("stop_after_badge", fallback: "Stop after"),
                                    systemImage: "stop.circle.fill"
                                )
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.88))
                                .lineLimit(1)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(Color.white.opacity(0.14), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        } else if let timerLabel = player.sleepTimerStatusLabel {
                            Button(action: onTapSleepTimer) {
                                Label(player.sleepTimerEndOfTrack ? "End" : timerLabel, systemImage: "moon.zzz.fill")
                                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.84))
                                    .lineLimit(1)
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
            .frame(minHeight: AudioQualityTierBadge.compactHeight + 2)
            .padding(.top, 2)

            if showQualityLabel,
               player.isAutomixCurrentlyAllowed,
               player.settings.automixLiveBadge,
               let liveStatus = player.automixLiveStatus {
                Button {
                    ReChordHaptics.tap(enabled: hapticEnabled)
                    onTapAutomix?()
                } label: {
                    AutomixStatusBadgeView(
                        status: liveStatus,
                        reduceMotion: reduceMotion,
                        compact: true
                    )
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
                .transition(.scale(scale: 0.92).combined(with: .opacity))
            }
        }
    }

    private static func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "0:00" }
        let total = ReChordSafeMath.safeInt(seconds.rounded(.down), min: 0, max: 359_999)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - Live Lyric Preview Line (Smooth Crossfade via .id)

struct InlineLiveLyricLine: View {
    let clock: PlaybackClock
    let lyrics: LyricsResult
    let offsetMs: Int64
    let fontSize: CGFloat
    let lineLimit: Int
    let accentColor: Color
    let reduceMotion: Bool

    var body: some View {
        let posMs = ReChordSafeMath.safeRoundedInt64(clock.currentTime * 1_000.0, min: 0, max: 86_400_000 * 7)
        let activeIdx = lyrics.activeLineIndex(at: posMs, offsetMs: offsetMs)
        let activeLine = activeIdx.flatMap { $0 < lyrics.lines.count ? lyrics.lines[$0] : nil }
        let lineText = (activeLine?.isGap == false) ? (activeLine?.text ?? "") : ""

        ZStack(alignment: .leading) {
            if !lineText.isEmpty {
                Text(lineText)
                    .font(.system(size: fontSize, weight: .semibold))
                    .foregroundStyle(accentColor.opacity(0.90))
                    .lineLimit(lineLimit)
                    .id(activeIdx ?? -1)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: activeIdx)
    }
}

// MARK: - Button Styles

struct TransportPressButtonStyle: ButtonStyle {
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

struct ScalePressButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.86 : 1.0)
            .opacity(configuration.isPressed ? 0.74 : 1.0)
            .animation(.spring(response: 0.22, dampingFraction: 0.65), value: configuration.isPressed)
    }
}
/// Clips only the trailing boundary toward the landscape controls column when `enabled` is true,
/// leaving top, bottom, and leading edges unclipped (matching Android `landscapeReelBounds`).
/// Keeps a stable `Shape` type across Portrait ↔ Landscape so SwiftUI never tears down the stage.
struct LandscapeStageTrailingClip: Shape {
    var enabled: Bool = true
    var trailingAllowance: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let bleed: CGFloat = 1200
        let trailing = enabled ? trailingAllowance : bleed
        return Path(
            CGRect(
                x: -bleed,
                y: -bleed,
                width: rect.width + bleed + trailing,
                height: rect.height + bleed * 2
            )
        )
    }
}

// MARK: - Isolated Top Drag Handle & Standalone Presentation Modifiers

/// Isolated subview so 120Hz `sheetController.offsetY` updates animate only the top pill
/// without forcing a full rebuild of `NowPlayingView.body`.
struct NowPlayingTopDragHandle<DragG: Gesture>: View {
    let sheetController: NowPlayingSheetController?
    let sheetGestureState: NowPlayingSheetGestureState
    let fallbackDismissOffset: CGFloat
    let reduceMotion: Bool
    let isBlocked: Bool
    let onDismissTap: () -> Void
    let dragGesture: DragG

    var body: some View {
        let dragging = (sheetController?.isDragging ?? false) || sheetGestureState.isSheetDragging
        let offset = Double(sheetController?.offsetY ?? fallbackDismissOffset)
        let pillWidth = CGFloat(
            NowPlayingSheetMotionMath.pillWidth(
                offset: offset,
                isDragging: dragging,
                reduceMotion: reduceMotion
            )
        )
        let pillOpacity = NowPlayingSheetMotionMath.pillOpacity(
            offset: offset,
            isDragging: dragging,
            reduceMotion: reduceMotion
        )

        ZStack(alignment: .top) {
            Capsule(style: .continuous)
                .fill(.white.opacity(pillOpacity))
                .frame(width: pillWidth, height: CGFloat(NowPlayingSheetMotionMath.pillHeight))
                .shadow(color: .black.opacity(0.28), radius: 2, y: 1)
                .padding(.top, 10)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: dragging)
        }
        .frame(width: 156, height: 44, alignment: .top)
        .contentShape(Rectangle())
        .onTapGesture {
            guard !isBlocked else { return }
            onDismissTap()
        }
        .highPriorityGesture(dragGesture, isEnabled: !isBlocked)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Close Now Playing")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            guard !isBlocked else { return }
            onDismissTap()
        }
    }
}

/// Applies `.preferredColorScheme(.dark)` only when `NowPlayingView` is presented standalone
/// (e.g., macOS sheet) so an in-tree `NowPlayingSheetHost` sibling never overrides `ReChordRootView`'s
/// Light Mode preference.
struct StandaloneDarkSchemeModifier: ViewModifier {
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.preferredColorScheme(.dark)
        } else {
            content
        }
    }
}

#if os(iOS)
/// Applies `.statusBarHidden` only when `NowPlayingView` is presented standalone so
/// `ReChordRootView` remains the sole `.statusBarHidden` preference owner on iOS.
struct StandaloneStatusBarHiddenModifier: ViewModifier {
    let enabled: Bool
    let hidden: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.statusBarHidden(hidden)
        } else {
            content
        }
    }
}
#endif
