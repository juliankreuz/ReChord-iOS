// ReChordUI — Adaptive MiniPlayer bar.
// Uses native iOS 26 TabView bottom accessory placement on iOS 26+ and frosted floating bar on iOS 18.
// Supports tap-to-expand, interactive 1:1 pull-up-to-open with rubber-band bar lift,
// horizontal swipe-to-skip track, and MiniPlayer artwork dock reporting (Android MiniPlayer.kt parity).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordSkinMath
import SwiftUI

/// Visual container style for `MiniPlayerAccessory` so rubber-band lift and horizontal track-swipe
/// nudges move the entire glass pill cleanly (and stay gently bounded inside system iOS 26 capsules).
public enum MiniPlayerChromeStyle: Equatable {
    case systemAccessory
    case legacyRounded
    case landscapeCapsule(width: CGFloat, outlineColor: Color)
}

public struct MiniPlayerAccessory: View {
    public let player: ReChordPlayerEngine
    public let compactSideBySide: Bool
    public let chromeStyle: MiniPlayerChromeStyle
    public let onExpand: () -> Void

    public init(
        player: ReChordPlayerEngine,
        compactSideBySide: Bool = false,
        chromeStyle: MiniPlayerChromeStyle = .systemAccessory,
        onExpand: @escaping () -> Void
    ) {
        self.player = player
        self.compactSideBySide = compactSideBySide
        self.chromeStyle = chromeStyle
        self.onExpand = onExpand
    }

    public var body: some View {
        if compactSideBySide {
            MiniPlayerAccessoryContent(
                player: player,
                isInline: false,
                isLandscapeCompact: true,
                chromeStyle: chromeStyle,
                onExpand: onExpand
            )
        } else {
            #if os(iOS)
            if #available(iOS 26.0, *), chromeStyle == .systemAccessory {
                LiquidGlassMiniPlayerAccessory(player: player, onExpand: onExpand)
            } else {
                MiniPlayerAccessoryContent(
                    player: player,
                    isInline: false,
                    isLandscapeCompact: false,
                    chromeStyle: chromeStyle,
                    onExpand: onExpand
                )
            }
            #else
            MiniPlayerAccessoryContent(
                player: player,
                isInline: false,
                isLandscapeCompact: false,
                chromeStyle: chromeStyle,
                onExpand: onExpand
            )
            #endif
        }
    }
}

#if os(iOS)
@available(iOS 26.0, *)
private struct LiquidGlassMiniPlayerAccessory: View {
    let player: ReChordPlayerEngine
    let onExpand: () -> Void

    @Environment(\.tabViewBottomAccessoryPlacement) private var placement

    var body: some View {
        MiniPlayerAccessoryContent(
            player: player,
            isInline: placement == .inline,
            isLandscapeCompact: false,
            chromeStyle: .systemAccessory,
            onExpand: onExpand
        )
    }
}
#endif

private struct MiniPlayerChromeModifier: ViewModifier {
    let style: MiniPlayerChromeStyle

    func body(content: Content) -> some View {
        switch style {
        case .systemAccessory:
            content
        case .legacyRounded:
            content
                .rechordGlassSurface(in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
        case .landscapeCapsule(let width, let outlineColor):
            content
                .frame(width: width, height: 52)
                .rechordGlassSurface(in: Capsule())
                .overlay(
                    Capsule()
                        .stroke(outlineColor, lineWidth: 0.75)
                )
                .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
        }
    }
}

private struct MiniPlayerAccessoryContent: View {
    let player: ReChordPlayerEngine
    let isInline: Bool
    let isLandscapeCompact: Bool
    let chromeStyle: MiniPlayerChromeStyle
    let onExpand: () -> Void

    @Environment(\.nowPlayingSheetController) private var sheetController
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.scenePhase) private var scenePhase

    @GestureState private var isMiniDragAlive = false
    @State private var miniArtToken = UUID()
    @State private var latestArtRestFrame: CGRect = .zero
    @State private var latestArtCorner: CGFloat = 8
    @State private var dragAxis: MiniPlayerDragAxis = .undecided
    @State private var pullStartTimestamp: TimeInterval = 0
    @State private var pullLiftOriginY: CGFloat = 0
    @State private var pullLiftOffset: CGFloat = 0
    @State private var swipeOffsetX: CGFloat = 0

    private var effectiveReduceMotion: Bool {
        systemReduceMotion || player.settings.reduceAnimation || player.settings.highPerformanceMode
    }

    private func reportSavedMiniArtworkIfReady() {
        guard let sheetController else { return }
        if player.currentSong != nil, latestArtRestFrame.width > 1, latestArtRestFrame.height > 1 {
            sheetController.reportMiniArtwork(
                frame: latestArtRestFrame,
                cornerRadius: latestArtCorner,
                token: miniArtToken
            )
        } else {
            sheetController.clearMiniArtwork(token: miniArtToken)
        }
    }

    private func boundedPullLift(for pulled: Double) -> CGFloat {
        let rawLift = NowPlayingSheetMotionMath.miniPlayerPullLift(pulled: pulled)
        switch chromeStyle {
        case .systemAccessory:
            // Keep content comfortably inside the system-owned iOS 26 Liquid Glass capsule (zero clipping).
            return CGFloat(min(6.0, rawLift * 0.22))
        case .legacyRounded:
            return CGFloat(min(22.0, rawLift))
        case .landscapeCapsule:
            return CGFloat(min(18.0, rawLift))
        }
    }

    private func boundedHorizontalSwipe(for dx: CGFloat) -> CGFloat {
        let limit: CGFloat = chromeStyle == .systemAccessory ? 14 : 24
        return max(-limit, min(limit, dx * 0.25))
    }

    var body: some View {
        let artSize: CGFloat = isInline ? 30 : (isLandscapeCompact ? 34 : 40)
        let artCorner: CGFloat = isInline ? 6 : (isLandscapeCompact ? 7 : 8)
        let hideMiniArt = sheetController?.hidesMiniArtwork == true

        let visualSwipeOffsetX = CGFloat(
            GestureNavigationMath.swiftUIOffsetX(
                physicalX: Double(swipeOffsetX),
                isRTL: layoutDirection == .rightToLeft
            )
        )

        HStack(spacing: isInline ? 6 : (isLandscapeCompact ? 8 : 10)) {
            HStack(spacing: isInline ? 8 : (isLandscapeCompact ? 10 : 12)) {
                AutomixCoverTransitionView(
                    song: player.currentSong,
                    visualState: player.automixVisualState,
                    enabled: player.isAutomixCurrentlyAllowed
                        && player.settings.automixMiniArtTransition
                        && player.settings.nowPlayingSkin == .default,
                    reduceMotion: effectiveReduceMotion,
                    size: artSize,
                    cornerRadius: artCorner,
                    maxBlurRadius: 3.0
                )
                .opacity(hideMiniArt ? 0 : 1)
                .onGeometryChange(for: CGRect.self) { proxy in
                    proxy.frame(in: .global)
                } action: { frame in
                    guard frame.width > 1, frame.height > 1,
                          frame.origin.x.isFinite, frame.origin.y.isFinite else { return }
                    // Undo transient physical drag offsets so the recorded dock anchor is always the resting bar frame.
                    latestArtRestFrame = frame.offsetBy(dx: -swipeOffsetX, dy: pullLiftOffset)
                    latestArtCorner = artCorner
                    reportSavedMiniArtworkIfReady()
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text(player.currentSong?.title ?? "Not Playing")
                        .font(
                            isInline
                                ? .caption.weight(.semibold)
                                : (isLandscapeCompact ? .system(size: 13, weight: .semibold) : .subheadline.weight(.semibold))
                        )
                        .lineLimit(1)
                    if !isInline {
                        HStack(spacing: 5) {
                            if let status = player.automixLiveStatus,
                               player.settings.automixEnabled,
                               player.settings.automixLiveBadge {
                                Circle()
                                    .fill(Color.primary.opacity(0.85))
                                    .frame(width: 5, height: 5)
                                Text(ReChordL10n.string(status.phase.localizationKey, fallback: status.phase.fallbackLabel))
                                    .font(isLandscapeCompact ? .system(size: 11, weight: .medium) : .caption.weight(.medium))
                                    .foregroundStyle(Color.primary.opacity(0.85))
                                    .lineLimit(1)
                            } else {
                                Text(player.currentSong?.artist ?? "Choose a track to listen")
                                    .font(isLandscapeCompact ? .system(size: 11) : .caption)
                                    .foregroundStyle(isLandscapeCompact ? Color.primary.opacity(0.72) : Color.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if player.currentSong != nil {
                    onExpand()
                }
            }

            HStack(spacing: isInline ? 2 : (isLandscapeCompact ? 2 : 4)) {
                Button {
                    player.togglePlayPause()
                } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(isInline ? .subheadline : (isLandscapeCompact ? .body.weight(.semibold) : .title3))
                        .contentTransition(.symbolEffect(.replace))
                        .frame(minWidth: isInline ? 36 : 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(player.currentSong == nil)
                .accessibilityLabel(player.isPlaying ? "Pause" : "Play")

                if !isInline {
                    Button {
                        player.skipNext(manual: true)
                    } label: {
                        Image(systemName: "forward.fill")
                            .font(isLandscapeCompact ? .subheadline : .body)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(player.queue.nextSong == nil)
                    .accessibilityLabel("Next Track")
                }
            }
        }
        .padding(.leading, isInline ? 10 : (isLandscapeCompact ? 12 : 14))
        .padding(.trailing, isInline ? 4 : (isLandscapeCompact ? 4 : 6))
        .padding(.vertical, isInline ? 2 : 4)
        .modifier(MiniPlayerChromeModifier(style: chromeStyle))
        .offset(x: visualSwipeOffsetX, y: -pullLiftOffset)
        .contentShape(Rectangle())
        .simultaneousGesture(miniPlayerDragGesture)
        .onAppear {
            reportSavedMiniArtworkIfReady()
        }
        .onChange(of: isMiniDragAlive) { _, alive in
            if !alive && dragAxis != .undecided {
                settleInterruptedMiniDrag()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active && (dragAxis != .undecided || pullLiftOffset != 0 || swipeOffsetX != 0) {
                settleInterruptedMiniDrag()
            }
        }
        .onChange(of: player.currentSong?.id) { _, _ in
            reportSavedMiniArtworkIfReady()
        }
        .onDisappear {
            if dragAxis != .undecided {
                settleInterruptedMiniDrag()
            }
            sheetController?.clearMiniArtwork(token: miniArtToken)
        }
    }

    private var miniPlayerDragGesture: some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .global)
            .updating($isMiniDragAlive) { _, state, _ in
                state = true
            }
            .onChanged { value in
                guard player.currentSong != nil else { return }

                if dragAxis == .undecided {
                    let canPullUp = sheetController != nil
                    let resolved = NowPlayingSheetMotionMath.resolveMiniPlayerDragAxis(
                        dx: Double(value.translation.width),
                        dy: Double(value.translation.height),
                        canPullUp: canPullUp
                    )
                    guard resolved != .undecided else { return }

                    if resolved == .pullUp {
                        if let sheetController,
                           sheetController.beginInteractiveOpen(reduceMotion: effectiveReduceMotion) {
                            dragAxis = .pullUp
                            pullStartTimestamp = Date.timeIntervalSinceReferenceDate
                            pullLiftOriginY = value.translation.height
                        } else {
                            dragAxis = .rejected
                        }
                    } else {
                        dragAxis = resolved
                    }
                }

                switch dragAxis {
                case .pullUp:
                    guard let sheetController else { return }
                    let postLatchDeltaY = value.translation.height - pullLiftOriginY
                    sheetController.updateInteractiveOpen(translationY: postLatchDeltaY)
                    if !effectiveReduceMotion {
                        let pulledForLift = max(0, Double(-postLatchDeltaY))
                        pullLiftOffset = boundedPullLift(for: pulledForLift)
                    }
                case .trackSwipe:
                    if !effectiveReduceMotion {
                        swipeOffsetX = boundedHorizontalSwipe(for: value.translation.width)
                    }
                case .undecided, .rejected:
                    break
                }
            }
            .onEnded { value in
                let axis = dragAxis
                dragAxis = .undecided

                switch axis {
                case .pullUp:
                    // Measure average velocity strictly across the post-latch interval with a minimum
                    // distance + duration floor so slow micro-drags never divide pre-slop distance by
                    // a tiny post-latch interval and falsely fling open.
                    let postLatchDeltaY = value.translation.height - pullLiftOriginY
                    let postLatchElapsed = Date.timeIntervalSinceReferenceDate - pullStartTimestamp
                    let averageVelocityY: CGFloat = (postLatchElapsed >= 0.025 && abs(postLatchDeltaY) >= 12)
                        ? (postLatchDeltaY / CGFloat(postLatchElapsed))
                        : 0
                    let instantVelocityY = value.velocity.height
                    sheetController?.finishInteractiveOpen(
                        velocityY: instantVelocityY,
                        averageVelocityY: averageVelocityY,
                        reduceMotion: effectiveReduceMotion
                    )
                    resetVisualOffsets()
                case .trackSwipe:
                    let threshold = CGFloat(NowPlayingSheetMotionMath.miniPlayerTrackSwipeThreshold)
                    if value.translation.width <= -threshold {
                        if player.queue.nextSong != nil {
                            ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
                            player.skipNext(manual: true)
                        }
                    } else if value.translation.width >= threshold {
                        ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
                        player.skipPrevious()
                    }
                    resetVisualOffsets()
                case .undecided, .rejected:
                    resetVisualOffsets()
                }
            }
    }

    private func settleInterruptedMiniDrag() {
        let axis = dragAxis
        dragAxis = .undecided
        if axis == .pullUp {
            sheetController?.finishInteractiveOpen(
                velocityY: 0,
                averageVelocityY: 0,
                reduceMotion: effectiveReduceMotion
            )
        }
        resetVisualOffsets()
    }

    private func resetVisualOffsets() {
        if effectiveReduceMotion {
            pullLiftOffset = 0
            swipeOffsetX = 0
        } else {
            withAnimation(.spring(response: 0.34, dampingFraction: 0.85)) {
                pullLiftOffset = 0
                swipeOffsetX = 0
            }
        }
    }
}
