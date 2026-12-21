// ReChordUI — Shared Now Playing motion & chrome primitives matching Android:
// MarqueeText, AlternateTrackSwipe, AdaptivePlaybackPillRow, PlaybackPillButton,
// and PlayerSkipMotion / PlayerPlayPauseMotion.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordCore
import SwiftUI

// MARK: - Smooth Horizontal Marquee Text

/// Single-line text that stays static when it fits and gently scrolls with edge fade when overflowing.
public struct MarqueeText: View {
    public let text: String
    public let font: Font
    public let color: Color
    public let alignment: Alignment
    public let reduceMotion: Bool

    @State private var textWidth: CGFloat = 0
    @State private var containerWidth: CGFloat = 0
    @State private var offset: CGFloat = 0
    @State private var animationID = UUID()

    private let gap: CGFloat = 36

    public init(
        _ text: String,
        font: Font,
        color: Color,
        alignment: Alignment = .leading,
        reduceMotion: Bool = false
    ) {
        self.text = text
        self.font = font
        self.color = color
        self.alignment = alignment
        self.reduceMotion = reduceMotion
    }

    private var overflows: Bool {
        textWidth > containerWidth + 2 && containerWidth > 0 && !reduceMotion
    }

    public var body: some View {
        GeometryReader { geo in
            let availWidth = geo.size.width
            ZStack(alignment: alignment) {
                if overflows {
                    HStack(spacing: gap) {
                        Text(text)
                            .font(font)
                            .foregroundStyle(color)
                            .fixedSize(horizontal: true, vertical: false)
                        Text(text)
                            .font(font)
                            .foregroundStyle(color)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .offset(x: offset)
                } else {
                    Text(text)
                        .font(font)
                        .foregroundStyle(color)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .frame(width: availWidth, alignment: alignment)
            .clipped()
            .mask {
                if overflows {
                    HStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                            .frame(width: 10)
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: 14)
                    }
                } else {
                    Color.black
                }
            }
            .background {
                Text(text)
                    .font(font)
                    .fixedSize(horizontal: true, vertical: false)
                    .hidden()
                    .background(
                        GeometryReader { textGeo in
                            Color.clear.preference(key: MarqueeTextWidthKey.self, value: textGeo.size.width)
                        }
                    )
            }
            .onPreferenceChange(MarqueeTextWidthKey.self) { measured in
                if abs(measured - textWidth) > 0.5 {
                    textWidth = measured
                }
            }
            .onAppear {
                containerWidth = availWidth
            }
            .onChange(of: availWidth) { _, newWidth in
                containerWidth = newWidth
            }
        }
        .frame(height: estimatedHeight)
        .task(id: "\(text)|\(Int(textWidth))|\(Int(containerWidth))|\(reduceMotion)") {
            offset = 0
            guard overflows else { return }
            let cycleDistance = textWidth + gap
            let duration = max(3.5, Double(cycleDistance) / 34.0)
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1.8))
                guard !Task.isCancelled else { return }
                withAnimation(.linear(duration: duration)) {
                    offset = -cycleDistance
                }
                try? await Task.sleep(for: .seconds(duration + 0.15))
                guard !Task.isCancelled else { return }
                offset = 0
            }
        }
    }

    private var estimatedHeight: CGFloat {
        // Ensures GeometryReader never expands vertically beyond a single text line
        26
    }
}

private struct MarqueeTextWidthKey: PreferenceKey {
    nonisolated(unsafe) static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

// MARK: - Shared Horizontal Track Swipe (Android AlternateTrackSwipe.kt Parity)

/// State published during horizontal track-skip gestures so skins can animate disc lift,
/// cover slide, or tape reel reload cleanly without conflicting with vertical sheet dismiss.
public struct TrackSwipeState: Equatable {
    public var offsetX: CGFloat = 0
    public var isSwiping: Bool = false
    /// Normalized drag progress in `[-1, 1]` where negative = next track, positive = previous track.
    public var progress: Double = 0
}

public struct AlternateTrackSwipeModifier: ViewModifier {
    public let enabled: Bool
    public let reduceMotion: Bool
    public let hapticEnabled: Bool
    @Binding public var swipeState: TrackSwipeState
    public let onSkipNext: () -> Void
    public let onSkipPrevious: () -> Void

    private let triggerThreshold: CGFloat = 78

    public init(
        enabled: Bool = true,
        reduceMotion: Bool = false,
        hapticEnabled: Bool = true,
        swipeState: Binding<TrackSwipeState>,
        onSkipNext: @escaping () -> Void,
        onSkipPrevious: @escaping () -> Void
    ) {
        self.enabled = enabled
        self.reduceMotion = reduceMotion
        self.hapticEnabled = hapticEnabled
        self._swipeState = swipeState
        self.onSkipNext = onSkipNext
        self.onSkipPrevious = onSkipPrevious
    }

    public func body(content: Content) -> some View {
        content
            .simultaneousGesture(
                DragGesture(minimumDistance: 18)
                    .onChanged { value in
                        guard enabled else { return }
                        let dx = value.translation.width
                        let dy = value.translation.height
                        // Require clear horizontal dominance (> 1.35x vertical) so sheet swipe-to-dismiss never conflicts
                        guard abs(dx) > abs(dy) * 1.35 || swipeState.isSwiping else { return }
                        if !swipeState.isSwiping {
                            swipeState.isSwiping = true
                        }
                        let damped = dx * 0.82
                        swipeState.offsetX = max(-220, min(220, damped))
                        swipeState.progress = max(-1.0, min(1.0, Double(damped / triggerThreshold)))
                    }
                    .onEnded { value in
                        guard swipeState.isSwiping else { return }
                        let predicted = value.predictedEndTranslation.width
                        let actual = value.translation.width
                        let shouldNext = actual < -triggerThreshold || predicted < -triggerThreshold * 1.6
                        let shouldPrev = actual > triggerThreshold || predicted > triggerThreshold * 1.6

                        if shouldNext {
                            ReChordHaptics.tap(enabled: hapticEnabled)
                            onSkipNext()
                        } else if shouldPrev {
                            ReChordHaptics.tap(enabled: hapticEnabled)
                            onSkipPrevious()
                        }

                        if reduceMotion {
                            swipeState = TrackSwipeState()
                        } else {
                            withAnimation(.spring(response: 0.34, dampingFraction: 0.78)) {
                                swipeState = TrackSwipeState()
                            }
                        }
                    }
            )
    }
}

public extension View {
    func alternateTrackSwipe(
        enabled: Bool = true,
        reduceMotion: Bool = false,
        hapticEnabled: Bool = true,
        state: Binding<TrackSwipeState>,
        onSkipNext: @escaping () -> Void,
        onSkipPrevious: @escaping () -> Void
    ) -> some View {
        modifier(
            AlternateTrackSwipeModifier(
                enabled: enabled,
                reduceMotion: reduceMotion,
                hapticEnabled: hapticEnabled,
                swipeState: state,
                onSkipNext: onSkipNext,
                onSkipPrevious: onSkipPrevious
            )
        )
    }
}

// MARK: - Adaptive Frosted Playback Pill Row (Android AlternateNowPlaying.kt AdaptivePlaybackPillRow)

public struct PlaybackPillPressStyle: ButtonStyle {
    public let reduced: Bool

    public init(reduced: Bool = false) {
        self.reduced = reduced
    }

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.84 : 1.0)
            .opacity(configuration.isPressed ? 0.86 : 1.0)
            .animation(
                reduced ? nil : .spring(response: 0.22, dampingFraction: 0.56),
                value: configuration.isPressed
            )
    }
}

/// Frosted capsule matching Android `PlaybackPillFrame` (`46 × 39 pt` borderless `.white.opacity(0.13)` capsule inside `52 × 48 pt` frame).
public struct FrostedPlaybackPill: View {
    public let systemImage: String
    public let tint: Color
    public let isLoading: Bool
    public let pillWidth: CGFloat
    public let pillHeight: CGFloat
    public let iconSize: CGFloat

    public init(
        systemImage: String,
        tint: Color = .white,
        isLoading: Bool = false,
        pillWidth: CGFloat = 52,
        pillHeight: CGFloat = 48,
        iconSize: CGFloat = 21
    ) {
        self.systemImage = systemImage
        self.tint = tint
        self.isLoading = isLoading
        self.pillWidth = pillWidth
        self.pillHeight = pillHeight
        self.iconSize = iconSize
    }

    public var body: some View {
        let capsuleW = max(32, pillWidth - 6)
        let capsuleH = max(30, pillHeight - 9)

        ZStack {
            Capsule(style: .continuous)
                .fill(.white.opacity(0.13))
                .frame(width: capsuleW, height: capsuleH)

            if isLoading {
                ProgressView()
                    .tint(tint)
                    .controlSize(.small)
            } else {
                Image(systemName: systemImage)
                    .font(.system(size: iconSize, weight: .semibold))
                    .foregroundStyle(tint)
                    .contentTransition(.symbolEffect(.replace))
            }
        }
        .frame(width: pillWidth, height: pillHeight)
        .contentShape(Rectangle())
    }
}

/// Adaptive horizontal row of frosted playback pills matching Android `AdaptivePlaybackPillRow`
/// in exact Android order: `⏮  ▶/⏸  ⏭  ♥  ⋯` (used in Landscape and inline Lyrics/Queue panes).
public struct AdaptivePlaybackPillBar<TrailingMenu: View>: View {
    public let isLiked: Bool
    public let isPlaying: Bool
    public let isBuffering: Bool
    public let reduceMotion: Bool
    public let hapticEnabled: Bool
    public let onToggleLike: () -> Void
    public let onSkipPrevious: () -> Void
    public let onTogglePlayPause: () -> Void
    public let onSkipNext: () -> Void
    public let trailingMenu: () -> TrailingMenu

    @State private var prevNudge: CGFloat = 0
    @State private var nextNudge: CGFloat = 0
    @State private var heartScale: CGFloat = 1.0

    public init(
        isLiked: Bool,
        isPlaying: Bool,
        isBuffering: Bool = false,
        reduceMotion: Bool = false,
        hapticEnabled: Bool = true,
        onToggleLike: @escaping () -> Void,
        onSkipPrevious: @escaping () -> Void,
        onTogglePlayPause: @escaping () -> Void,
        onSkipNext: @escaping () -> Void,
        @ViewBuilder trailingMenu: @escaping () -> TrailingMenu
    ) {
        self.isLiked = isLiked
        self.isPlaying = isPlaying
        self.isBuffering = isBuffering
        self.reduceMotion = reduceMotion
        self.hapticEnabled = hapticEnabled
        self.onToggleLike = onToggleLike
        self.onSkipPrevious = onSkipPrevious
        self.onTogglePlayPause = onTogglePlayPause
        self.onSkipNext = onSkipNext
        self.trailingMenu = trailingMenu
    }

    public var body: some View {
        GeometryReader { geo in
            let gap: CGFloat = geo.size.width < 290 ? 2 : 4
            let pillW = min(52, max(36, (geo.size.width - gap * 4) / 5))
            let pillH = min(48, max(38, pillW * 0.92))
            let iconSz: CGFloat = pillW < 44 ? 18 : 21

            HStack(spacing: gap) {
                Button {
                    ReChordHaptics.tap(enabled: hapticEnabled)
                    triggerNudge(isNext: false)
                    onSkipPrevious()
                } label: {
                    FrostedPlaybackPill(
                        systemImage: "backward.fill",
                        tint: .white,
                        pillWidth: pillW,
                        pillHeight: pillH,
                        iconSize: iconSz
                    )
                    .offset(x: prevNudge)
                }
                .buttonStyle(PlaybackPillPressStyle(reduced: reduceMotion))
                .accessibilityLabel("Previous Track")

                Button {
                    ReChordHaptics.medium(enabled: hapticEnabled)
                    onTogglePlayPause()
                } label: {
                    FrostedPlaybackPill(
                        systemImage: isPlaying ? "pause.fill" : "play.fill",
                        tint: .white,
                        isLoading: isBuffering,
                        pillWidth: pillW,
                        pillHeight: pillH,
                        iconSize: iconSz + 2
                    )
                }
                .buttonStyle(PlaybackPillPressStyle(reduced: reduceMotion))
                .accessibilityLabel(isPlaying ? "Pause" : "Play")

                Button {
                    ReChordHaptics.tap(enabled: hapticEnabled)
                    triggerNudge(isNext: true)
                    onSkipNext()
                } label: {
                    FrostedPlaybackPill(
                        systemImage: "forward.fill",
                        tint: .white,
                        pillWidth: pillW,
                        pillHeight: pillH,
                        iconSize: iconSz
                    )
                    .offset(x: nextNudge)
                }
                .buttonStyle(PlaybackPillPressStyle(reduced: reduceMotion))
                .accessibilityLabel("Next Track")

                Button {
                    ReChordHaptics.tap(enabled: hapticEnabled)
                    if !reduceMotion {
                        withAnimation(.spring(response: 0.22, dampingFraction: 0.48)) {
                            heartScale = 1.24
                        }
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(140))
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.72)) {
                                heartScale = 1.0
                            }
                        }
                    }
                    onToggleLike()
                } label: {
                    FrostedPlaybackPill(
                        systemImage: isLiked ? "heart.fill" : "heart",
                        tint: isLiked ? ReChordPalette.accentRed : .white,
                        pillWidth: pillW,
                        pillHeight: pillH,
                        iconSize: iconSz
                    )
                    .scaleEffect(heartScale)
                }
                .buttonStyle(PlaybackPillPressStyle(reduced: reduceMotion))
                .accessibilityLabel(
                    isLiked
                        ? ReChordL10n.string("remove_from_liked", fallback: "Remove from Liked Music")
                        : ReChordL10n.string("like", fallback: "Like")
                )

                trailingMenu()
                    .frame(width: pillW, height: pillH)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(height: 48)
    }

    private func triggerNudge(isNext: Bool) {
        guard !reduceMotion else { return }
        withAnimation(.spring(response: 0.16, dampingFraction: 0.55)) {
            if isNext { nextNudge = 5 } else { prevNudge = -5 }
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))
            withAnimation(.spring(response: 0.28, dampingFraction: 0.72)) {
                if isNext { nextNudge = 0 } else { prevNudge = 0 }
            }
        }
    }
}

/// Vertical right-side 5-pill control rail matching Android `AlternateNowPlaying.kt` (`PlaybackPillStack`)
/// for Vinyl, Poster, and Tape Deck Portrait screens.
/// Standard order (top → bottom): `⋯` → `♥` → `⏮` → `▶/⏸` → `⏭` (`52 × 240 pt`).
/// Compact mode (`compact == true`, heights `< 465 pt`): 2 columns `[⋯, ♥, ⏮]` + `[▶/⏸, ⏭]` (`108 × 144 pt`).
public struct VerticalPlaybackPillRail<OverflowMenu: View>: View {
    public let isLiked: Bool
    public let isPlaying: Bool
    public let isBuffering: Bool
    public let compact: Bool
    public let reduceMotion: Bool
    public let hapticEnabled: Bool
    public let onToggleLike: () -> Void
    public let onSkipPrevious: () -> Void
    public let onTogglePlayPause: () -> Void
    public let onSkipNext: () -> Void
    public let overflowMenu: () -> OverflowMenu

    @State private var prevNudge: CGFloat = 0
    @State private var nextNudge: CGFloat = 0
    @State private var heartScale: CGFloat = 1.0

    public init(
        isLiked: Bool,
        isPlaying: Bool,
        isBuffering: Bool = false,
        compact: Bool = false,
        reduceMotion: Bool = false,
        hapticEnabled: Bool = true,
        onToggleLike: @escaping () -> Void,
        onSkipPrevious: @escaping () -> Void,
        onTogglePlayPause: @escaping () -> Void,
        onSkipNext: @escaping () -> Void,
        @ViewBuilder overflowMenu: @escaping () -> OverflowMenu
    ) {
        self.isLiked = isLiked
        self.isPlaying = isPlaying
        self.isBuffering = isBuffering
        self.compact = compact
        self.reduceMotion = reduceMotion
        self.hapticEnabled = hapticEnabled
        self.onToggleLike = onToggleLike
        self.onSkipPrevious = onSkipPrevious
        self.onTogglePlayPause = onTogglePlayPause
        self.onSkipNext = onSkipNext
        self.overflowMenu = overflowMenu
    }

    public var body: some View {
        if compact {
            HStack(alignment: .bottom, spacing: 4) {
                VStack(spacing: 0) {
                    menuPill
                    likePill
                    previousPill
                }
                VStack(spacing: 0) {
                    playPausePill
                    nextPill
                }
            }
            .frame(width: 108, height: 144, alignment: .bottom)
        } else {
            VStack(spacing: 0) {
                menuPill
                likePill
                previousPill
                playPausePill
                nextPill
            }
            .frame(width: 52, height: 240)
        }
    }

    private var menuPill: some View {
        overflowMenu()
            .frame(width: 52, height: 48)
    }

    private var likePill: some View {
        Button {
            ReChordHaptics.tap(enabled: hapticEnabled)
            if !reduceMotion {
                withAnimation(.spring(response: 0.22, dampingFraction: 0.48)) {
                    heartScale = 1.24
                }
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(140))
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.72)) {
                        heartScale = 1.0
                    }
                }
            }
            onToggleLike()
        } label: {
            FrostedPlaybackPill(
                systemImage: isLiked ? "heart.fill" : "heart",
                tint: isLiked ? ReChordPalette.accentRed : .white,
                pillWidth: 52,
                pillHeight: 48,
                iconSize: 21
            )
            .scaleEffect(heartScale)
        }
        .buttonStyle(PlaybackPillPressStyle(reduced: reduceMotion))
        .accessibilityLabel(
            isLiked
                ? ReChordL10n.string("remove_from_liked", fallback: "Remove from Liked Music")
                : ReChordL10n.string("like", fallback: "Like")
        )
    }

    private var previousPill: some View {
        Button {
            ReChordHaptics.tap(enabled: hapticEnabled)
            triggerNudge(isNext: false)
            onSkipPrevious()
        } label: {
            FrostedPlaybackPill(
                systemImage: "backward.fill",
                tint: .white,
                pillWidth: 52,
                pillHeight: 48,
                iconSize: 21
            )
            .offset(x: prevNudge)
        }
        .buttonStyle(PlaybackPillPressStyle(reduced: reduceMotion))
        .accessibilityLabel("Previous Track")
    }

    private var playPausePill: some View {
        Button {
            ReChordHaptics.medium(enabled: hapticEnabled)
            onTogglePlayPause()
        } label: {
            FrostedPlaybackPill(
                systemImage: isPlaying ? "pause.fill" : "play.fill",
                tint: .white,
                isLoading: isBuffering,
                pillWidth: 52,
                pillHeight: 48,
                iconSize: 23
            )
        }
        .buttonStyle(PlaybackPillPressStyle(reduced: reduceMotion))
        .accessibilityLabel(isPlaying ? "Pause" : "Play")
    }

    private var nextPill: some View {
        Button {
            ReChordHaptics.tap(enabled: hapticEnabled)
            triggerNudge(isNext: true)
            onSkipNext()
        } label: {
            FrostedPlaybackPill(
                systemImage: "forward.fill",
                tint: .white,
                pillWidth: 52,
                pillHeight: 48,
                iconSize: 21
            )
            .offset(x: nextNudge)
        }
        .buttonStyle(PlaybackPillPressStyle(reduced: reduceMotion))
        .accessibilityLabel("Next Track")
    }

    private func triggerNudge(isNext: Bool) {
        guard !reduceMotion else { return }
        withAnimation(.spring(response: 0.16, dampingFraction: 0.55)) {
            if isNext { nextNudge = 5 } else { prevNudge = -5 }
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))
            withAnimation(.spring(response: 0.28, dampingFraction: 0.72)) {
                if isNext { nextNudge = 0 } else { prevNudge = 0 }
            }
        }
    }
}
