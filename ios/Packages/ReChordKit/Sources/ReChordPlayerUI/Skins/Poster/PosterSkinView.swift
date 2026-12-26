// ReChordUI — Poster Now Playing skin (Android AlternateNowPlaying.kt PosterArtwork +
// PosterArtworkSideways + LayoutArtwork placeholder + curved rim timestamps + visualizer parity).
// Full-bleed curved-edge artwork with diagonal tonal gradient placeholder (zero music.note icon),
// tangential rotated rim endpoint timestamps, rim-restricted curved scrub gesture, 3s track-start
// rim expand peek, 1.4s release hold, and live 32-band curved rim visualizer.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordSkinMath
import ReChordDSP
import ReChordLibrary
import ReChordDesignSystem
import SwiftUI

public struct PosterSkinView: View {
    public let song: Song?
    public let isPlaying: Bool
    public let isBuffering: Bool
    public let isUsingRemoteTransport: Bool
    public let showVisualizer: Bool
    public let reduceAnimation: Bool
    public let sideways: Bool
    public let leftBleed: CGFloat
    public let referenceCurveHeight: Double?
    public let tintSample: ArtworkTintSample?
    public let showTotalDuration: Bool
    public let clock: PlaybackClock?
    public let spectrumAnalyzer: SpectrumAnalyzer?
    public let hapticEnabled: Bool
    public let previewOnly: Bool
    public let animatedArtworkEnabled: Bool
    public let allowCanvasOverCellular: Bool
    public let isCanvasPausedForTransition: Bool
    public let automixLiveStatus: AutomixLiveStatus?
    public let upcomingAutomixSummary: AutomixUpcomingSummary?
    public let automixVisualState: AutomixVisualState?
    public let automixArtTransition: Bool
    public let onSeek: ((Double) -> Void)?
    public let onScrubChanged: ((Bool) -> Void)?
    public let onSkipNext: (() -> Void)?
    public let onSkipPrevious: (() -> Void)?

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.nowPlayingSheetGestureState) private var sheetGestureState
    @GestureState private var isRimDragActive = false
    @State private var scrubGestureToken = UUID()
    @State private var isScrubbing = false
    @State private var scrubProgress: Double = 0
    @State private var activeRimClaimed: Bool? = nil
    @State private var rimExpand: Double = 0
    @State private var releaseHoldTask: Task<Void, Never>?
    @State private var swipeState = TrackSwipeState()

    private var effectiveReduceAnimation: Bool {
        reduceAnimation || systemReduceMotion
    }

    public init(
        song: Song?,
        isPlaying: Bool,
        isBuffering: Bool = false,
        isUsingRemoteTransport: Bool = false,
        showVisualizer: Bool,
        reduceAnimation: Bool,
        sideways: Bool = false,
        leftBleed: CGFloat = 0,
        referenceCurveHeight: Double? = nil,
        tintSample: ArtworkTintSample? = nil,
        showTotalDuration: Bool = false,
        clock: PlaybackClock? = nil,
        spectrumAnalyzer: SpectrumAnalyzer? = nil,
        hapticEnabled: Bool = true,
        previewOnly: Bool = false,
        animatedArtworkEnabled: Bool = false,
        allowCanvasOverCellular: Bool = false,
        isCanvasPausedForTransition: Bool = false,
        automixLiveStatus: AutomixLiveStatus? = nil,
        upcomingAutomixSummary: AutomixUpcomingSummary? = nil,
        automixVisualState: AutomixVisualState? = nil,
        automixArtTransition: Bool = true,
        onSeek: ((Double) -> Void)? = nil,
        onScrubChanged: ((Bool) -> Void)? = nil,
        onSkipNext: (() -> Void)? = nil,
        onSkipPrevious: (() -> Void)? = nil
    ) {
        self.song = song
        self.isPlaying = isPlaying
        self.isBuffering = isBuffering
        self.isUsingRemoteTransport = isUsingRemoteTransport
        self.showVisualizer = showVisualizer
        self.reduceAnimation = reduceAnimation
        self.sideways = sideways
        self.leftBleed = max(0, leftBleed)
        self.referenceCurveHeight = referenceCurveHeight
        self.tintSample = tintSample
        self.showTotalDuration = showTotalDuration
        self.clock = clock
        self.spectrumAnalyzer = spectrumAnalyzer
        self.hapticEnabled = hapticEnabled
        self.previewOnly = previewOnly
        self.animatedArtworkEnabled = animatedArtworkEnabled
        self.allowCanvasOverCellular = allowCanvasOverCellular
        self.isCanvasPausedForTransition = isCanvasPausedForTransition
        self.automixLiveStatus = automixLiveStatus
        self.upcomingAutomixSummary = upcomingAutomixSummary
        self.automixVisualState = automixVisualState
        self.automixArtTransition = automixArtTransition
        self.onSeek = onSeek
        self.onScrubChanged = onScrubChanged
        self.onSkipNext = onSkipNext
        self.onSkipPrevious = onSkipPrevious
    }

    private var durationSeconds: Double {
        clock?.duration ?? song?.durationSeconds ?? 0
    }

    private var showsRimTimestamps: Bool {
        !previewOnly && durationSeconds > 0
    }

    /// Monochrome / artwork-derived tonal gradient placeholder (ZERO giant `music.note` icon, zero purple bias).
    private var posterPlaceholderGradient: LinearGradient {
        let topColor: Color
        let bottomColor: Color
        if let tint = tintSample {
            topColor = tint.primary
            bottomColor = tint.deep
        } else {
            topColor = Color(white: 0.14)
            bottomColor = Color(white: 0.07)
        }
        return LinearGradient(
            colors: [topColor, bottomColor],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    public var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let rim = PosterRimGeometry(
                size: SkinSize(width: Double(size.width), height: Double(size.height)),
                sideways: sideways,
                referenceCurveHeight: sideways ? nil : referenceCurveHeight
            )
            let effectiveLeftBleed: CGFloat = sideways ? leftBleed : 0
            // Frame artwork strictly to the visible cover bounds (excluding the 42pt seek gutter)
            // so square album covers stay balanced and never crop subjects behind the curved rim.
            let coverWidth: CGFloat = sideways
                ? max(1, CGFloat(max(rim.p0.x, max(rim.p3.x, max(rim.c1.x, rim.c2.x)))) + effectiveLeftBleed)
                : size.width
            let coverHeight: CGFloat = sideways
                ? size.height
                : max(1, CGFloat(max(rim.p0.y, max(rim.p3.y, max(rim.c1.y, rim.c2.y)))))
            let clipShape = PosterArtworkClipShape(rim: rim, leftBleed: effectiveLeftBleed)
            // Portrait leaves enough horizontal room for 5–6 char rotated timestamps (e.g. "-11:16") on 375–393 pt screens.
            let portraitArcInset = min(0.24, max(0.14, 62.0 / max(1.0, Double(size.width))))
            let arcStart: Double = showsRimTimestamps ? (sideways ? 0.14 : portraitArcInset) : 0.0
            let arcEnd: Double = showsRimTimestamps ? (sideways ? 0.86 : 1.0 - portraitArcInset) : 1.0
            let anchors = showVisualizer
                ? rim.visualizerAnchors(
                    count: 32,
                    tRange: showsRimTimestamps ? (arcStart...arcEnd) : nil,
                    seekGap: PosterRimGeometry.seekRimGap
                )
                : []
            let pauseTimeline = scenePhase != .active || !isPlaying || isBuffering || effectiveReduceAnimation || !showVisualizer

            ZStack(alignment: .topLeading) {
                // 1. Curved-edge full-bleed poster artwork over tonal gradient placeholder (zero music.note icon)
                ZStack {
                    posterPlaceholderGradient
                    AutomixCoverTransitionView(
                        song: song,
                        visualState: automixVisualState,
                        enabled: !previewOnly && automixArtTransition,
                        reduceMotion: effectiveReduceAnimation,
                        size: nil,
                        cornerRadius: 0,
                        showsPlaceholderSymbol: false,
                        placeholderColor: .clear,
                        showBorder: false,
                        preservePreviousDuringLoad: true
                    )
                    if animatedArtworkEnabled && !previewOnly {
                        CanvasArtworkOverlay(
                            song: song,
                            isPlaying: isPlaying,
                            isActive: true,
                            isPausedForTransition: isCanvasPausedForTransition,
                            enabled: animatedArtworkEnabled,
                            allowCellular: allowCanvasOverCellular,
                            // Android `NowPlayingScreen.kt` uses square `url` on Poster (`alternateLayout == true`)
                            // in both portrait and landscape so the clip frames 1:1 with the curved square sleeve.
                            preferPortrait: false,
                            reduceAnimation: effectiveReduceAnimation
                        )
                    }
                }
                .frame(width: coverWidth, height: coverHeight)
                .clipShape(clipShape)
                .nowPlayingDockTarget(
                    cornerRadius: 0,
                    usesCustomShapeMask: true,
                    enabled: !sideways && !previewOnly
                )
                .overlay(
                    LinearGradient(
                        colors: [.black.opacity(0.22), .clear, .black.opacity(0.28)],
                        startPoint: sideways ? .leading : .top,
                        endPoint: sideways ? .trailing : .bottom
                    )
                    .clipShape(clipShape)
                    .allowsHitTesting(false)
                )
                .offset(x: -effectiveLeftBleed + swipeState.offsetX * 0.55)

                // 2. Curved rim visualizer (draws ZERO bars when showVisualizer == false)
                if showVisualizer {
                    TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: pauseTimeline)) { timeline in
                        let bands = resolvedSpectrumBands(now: timeline.date.timeIntervalSinceReferenceDate)
                        Canvas { ctx, _ in
                            drawCurvedRimVisualizer(
                                ctx: &ctx,
                                anchors: anchors,
                                bands: bands,
                                expand: rimExpand
                            )
                        }
                        .allowsHitTesting(false)
                    }
                }

                // 3 & 4. Isolated curved seek rim, endpoint timestamps, scrub pill, and VoiceOver slider
                // (ONLY this leaf subscribes to `clock?.progress` so 60Hz ticks never rebuild the poster artwork.)
                PosterSeekRimOverlay(
                    clock: clock,
                    fallbackDuration: song?.durationSeconds ?? 0,
                    isScrubbing: isScrubbing,
                    scrubProgress: scrubProgress,
                    rim: rim,
                    size: size,
                    sideways: sideways,
                    arcStart: arcStart,
                    arcEnd: arcEnd,
                    rimExpand: rimExpand,
                    showTotalDuration: showTotalDuration,
                    previewOnly: previewOnly,
                    onSeek: onSeek
                )

                if !previewOnly && (automixLiveStatus != nil || upcomingAutomixSummary != nil) {
                    PosterAutoMixOverlay(
                        rim: rim,
                        arcStart: arcStart,
                        arcEnd: arcEnd,
                        durationSeconds: durationSeconds,
                        upcomingSummary: upcomingAutomixSummary,
                        liveStatus: automixLiveStatus,
                        reduceAnimation: effectiveReduceAnimation
                    )
                }
            }
            .contentShape(Rectangle())
            // Rim-restricted scrub gesture: ONLY claims drags starting within POSTER_RIM_TOUCH_TOLERANCE of the curve.
            // Starts at minimumDistance: 0 to reserve rim touches synchronously before a fast simultaneous move
            // can trigger sheet pull-down, while deferring seek/expand until 4pt movement so taps do not seek.
            .simultaneousGesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .updating($isRimDragActive) { _, state, _ in
                        state = true
                    }
                    .onChanged { value in
                        guard !previewOnly, onSeek != nil else { return }
                        if sheetGestureState?.isSheetDragging == true {
                            let wasScrubbing = isScrubbing
                            if isScrubbing || activeRimClaimed != nil {
                                activeRimClaimed = nil
                                isScrubbing = false
                                sheetGestureState?.setChildGestureActive(false, token: scrubGestureToken)
                                if wasScrubbing { onScrubChanged?(false) }
                                animateRimExpand(to: 0.0, spring: false)
                            }
                            return
                        }
                        if activeRimClaimed == nil {
                            let start = SkinPoint(x: Double(value.startLocation.x), y: Double(value.startLocation.y))
                            let proj = rim.projectSeekRim(start)
                            let hitRim = proj.distance <= PosterRimGeometry.touchTolerance
                            activeRimClaimed = hitRim
                            if hitRim {
                                sheetGestureState?.setChildGestureActive(true, token: scrubGestureToken)
                            }
                        }
                        guard activeRimClaimed == true else { return }
                        let moved = hypot(Double(value.translation.width), Double(value.translation.height))
                        if !isScrubbing {
                            guard moved >= 4.0 else { return }
                            releaseHoldTask?.cancel()
                            isScrubbing = true
                            onScrubChanged?(true)
                            ReChordHaptics.tap(enabled: hapticEnabled)
                            animateRimExpand(to: 1.0, spring: true)
                        }
                        let loc = SkinPoint(x: Double(value.location.x), y: Double(value.location.y))
                        scrubProgress = remapRimProgress(rim.projectSeekRim(loc).progress, arcStart: arcStart, arcEnd: arcEnd)
                    }
                    .onEnded { _ in
                        let wasScrubbing = isScrubbing
                        activeRimClaimed = nil
                        isScrubbing = false
                        sheetGestureState?.setChildGestureActive(false, token: scrubGestureToken)
                        guard wasScrubbing else { return }
                        let target = scrubProgress * durationSeconds
                        onScrubChanged?(false)
                        if durationSeconds > 0 {
                            onSeek?(target)
                        }
                        // Exact Android POSTER_RELEASE_HOLD_MS = 1_400L before collapsing rim
                        releaseHoldTask?.cancel()
                        releaseHoldTask = Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(1400))
                            guard !Task.isCancelled, !isScrubbing else { return }
                            animateRimExpand(to: 0.0, spring: false)
                        }
                    }
            )
            .onChange(of: isRimDragActive) { _, active in
                if !active {
                    let wasScrubbing = isScrubbing
                    activeRimClaimed = nil
                    isScrubbing = false
                    sheetGestureState?.setChildGestureActive(false, token: scrubGestureToken)
                    if wasScrubbing {
                        onScrubChanged?(false)
                        animateRimExpand(to: 0.0, spring: false)
                    }
                }
            }
            .onDisappear {
                sheetGestureState?.setChildGestureActive(false, token: scrubGestureToken)
            }
            // Horizontal AlternateTrackSwipe across the poster body
            .alternateTrackSwipe(
                enabled: !previewOnly && !isScrubbing && (onSkipNext != nil || onSkipPrevious != nil),
                reduceMotion: effectiveReduceAnimation,
                hapticEnabled: hapticEnabled,
                state: $swipeState,
                onSkipNext: { onSkipNext?() },
                onSkipPrevious: { onSkipPrevious?() }
            )
        }
        // Exact Android rememberPosterRimExpand: 3s track-start peek
        .task(id: song?.id) {
            let wasScrubbing = isScrubbing
            swipeState = TrackSwipeState()
            isScrubbing = false
            activeRimClaimed = nil
            sheetGestureState?.setChildGestureActive(false, token: scrubGestureToken)
            if wasScrubbing { onScrubChanged?(false) }
            guard !previewOnly, !effectiveReduceAnimation, onSeek != nil else { return }
            releaseHoldTask?.cancel()
            animateRimExpand(to: 1.0, spring: true)
            try? await Task.sleep(for: .seconds(3.0))
            guard !Task.isCancelled, !isScrubbing else { return }
            animateRimExpand(to: 0.0, spring: false)
        }
        .onDisappear {
            releaseHoldTask?.cancel()
        }
    }

    private func remapRimProgress(_ rawT: Double, arcStart: Double, arcEnd: Double) -> Double {
        let span = max(0.01, arcEnd - arcStart)
        return max(0.0, min(1.0, (rawT - arcStart) / span))
    }

    private func animateRimExpand(to target: Double, spring: Bool) {
        if effectiveReduceAnimation {
            rimExpand = target
        } else if spring {
            withAnimation(.spring(response: 0.34, dampingFraction: 0.70)) {
                rimExpand = target
            }
        } else {
            withAnimation(.spring(response: 0.30, dampingFraction: 0.88)) {
                rimExpand = target
            }
        }
    }

    // MARK: - Live Spectrum Bands (Local AVAudioEngine FFT + Online AVPlayer Envelope)

    private func resolvedSpectrumBands(now: TimeInterval) -> [Float] {
        let count = 32
        guard isPlaying else {
            return Array(repeating: 0, count: count)
        }

        if let analyzer = spectrumAnalyzer, !isUsingRemoteTransport {
            let live = analyzer.computeBands()
            if live.count == count, live.contains(where: { $0 > 0.015 }) {
                return live
            }
        }

        let seed = Double((song?.videoId.hashValue ?? 7) & 0xFF) * 0.13
        return (0..<count).map { i in
            let norm = Double(i) / Double(count - 1)
            let bell = sin(norm * .pi)
            let w1 = sin(now * 5.2 + norm * 7.4 + seed)
            let w2 = sin(now * 8.6 - norm * 11.2 + seed * 1.7)
            let w3 = cos(now * 3.1 + norm * 4.0)
            let energy = max(0.08, min(1.0, (0.44 + 0.28 * w1 + 0.18 * w2 + 0.14 * w3) * (0.45 + 0.55 * bell)))
            return Float(energy)
        }
    }

    // MARK: - Curved Rim Visualizer Drawing

    private func drawCurvedRimVisualizer(
        ctx: inout GraphicsContext,
        anchors: [PosterRimAnchor],
        bands: [Float],
        expand: Double
    ) {
        let n = min(anchors.count, bands.count)
        guard n > 0 else { return }
        let baseOffset = 4.5 + expand * 5.0
        let maxBarLen = 19.0
        let strokeW: CGFloat = 2.6

        for i in 0..<n {
            let level = Double(max(0, min(1, bands[i])))
            guard level > 0.02 else { continue }
            let a = anchors[i]
            let barLen = 2.5 + level * maxBarLen
            let p0 = CGPoint(x: a.x + a.nx * baseOffset, y: a.y + a.ny * baseOffset)
            let p1 = CGPoint(x: a.x + a.nx * (baseOffset + barLen), y: a.y + a.ny * (baseOffset + barLen))
            var seg = Path()
            seg.move(to: p0)
            seg.addLine(to: p1)
            ctx.stroke(
                seg,
                with: .color(.white.opacity(0.28 + level * 0.54)),
                style: StrokeStyle(lineWidth: strokeW, lineCap: .round)
            )
        }
    }

}

// MARK: - Isolated Curved Seek Rim Overlay (60Hz Clock Observer)

private struct PosterSeekRimOverlay: View {
    let clock: PlaybackClock?
    let fallbackDuration: Double
    let isScrubbing: Bool
    let scrubProgress: Double
    let rim: PosterRimGeometry
    let size: CGSize
    let sideways: Bool
    let arcStart: Double
    let arcEnd: Double
    let rimExpand: Double
    let showTotalDuration: Bool
    let previewOnly: Bool
    let onSeek: ((Double) -> Void)?

    var body: some View {
        let duration = max(clock?.duration ?? fallbackDuration, 0)
        let displayProgress = isScrubbing ? scrubProgress : (clock?.progress ?? (previewOnly ? 0.30 : 0))
        let elapsed = max(0, min(duration, displayProgress * duration))

        ZStack {
            Canvas { ctx, _ in
                drawCurvedSeekRim(
                    ctx: &ctx,
                    rim: rim,
                    progress: displayProgress,
                    arcStart: arcStart,
                    arcEnd: arcEnd,
                    expand: rimExpand,
                    isScrubbing: isScrubbing
                )
                if !previewOnly && duration > 0 {
                    drawRimEndpointTimestamps(
                        ctx: &ctx,
                        rim: rim,
                        arcStart: arcStart,
                        arcEnd: arcEnd,
                        progress: displayProgress,
                        duration: duration,
                        showTotal: showTotalDuration,
                        expand: rimExpand
                    )
                }
            }
            .allowsHitTesting(false)

            if isScrubbing {
                let clamped = max(0.0, min(1.0, scrubProgress))
                let activeEnd = arcStart + (arcEnd - arcStart) * clamped
                let pt = rim.seekPoint(at: activeEnd)
                Text(formatTime(elapsed))
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.black.opacity(0.72), in: Capsule())
                    .overlay(Capsule().stroke(Color.white.opacity(0.24), lineWidth: 0.75))
                    .position(
                        x: max(42, min(size.width - 42, CGFloat(pt.x) + (sideways ? -44 : 0))),
                        y: max(28, min(size.height - 28, CGFloat(pt.y) + (sideways ? 0 : -32)))
                    )
                    .allowsHitTesting(false)
            }

            if !previewOnly, let onSeek, duration > 0 {
                Color.clear
                    .allowsHitTesting(false)
                    .accessibilityElement()
                    .accessibilityLabel(ReChordL10n.string("playback_position", fallback: "Playback position"))
                    .accessibilityValue("\(formatTime(elapsed)) of \(formatTime(duration))")
                    .accessibilityAdjustableAction { direction in
                        switch direction {
                        case .increment:
                            onSeek(min(duration, elapsed + 10))
                        case .decrement:
                            onSeek(max(0, elapsed - 10))
                        @unknown default:
                            break
                        }
                    }
            }
        }
    }

    // MARK: - Curved Seek Rim & Tangential Rotated Endpoint Timestamps

    private func subBezierPath(rim: PosterRimGeometry, t0: Double, t1: Double) -> Path {
        let a = max(0.0, min(1.0, t0))
        let b = max(a, min(1.0, t1))
        let steps = 28
        var path = Path()
        for i in 0...steps {
            let f = Double(i) / Double(steps)
            let pt = rim.seekPoint(at: a + (b - a) * f)
            let cg = CGPoint(x: pt.x, y: pt.y)
            if i == 0 {
                path.move(to: cg)
            } else {
                path.addLine(to: cg)
            }
        }
        return path
    }

    private func drawCurvedSeekRim(
        ctx: inout GraphicsContext,
        rim: PosterRimGeometry,
        progress: Double,
        arcStart: Double,
        arcEnd: Double,
        expand: Double,
        isScrubbing: Bool
    ) {
        let trackWidth = CGFloat(2.4 + expand * 2.4)
        let fullArc = subBezierPath(rim: rim, t0: arcStart, t1: arcEnd)
        ctx.stroke(
            fullArc,
            with: .color(.white.opacity(0.24 + expand * 0.16)),
            style: StrokeStyle(lineWidth: trackWidth, lineCap: .round)
        )

        let clamped = max(0.0, min(1.0, progress))
        let activeEnd = arcStart + (arcEnd - arcStart) * max(0.002, clamped)
        let activeArc = subBezierPath(rim: rim, t0: arcStart, t1: activeEnd)
        ctx.stroke(
            activeArc,
            with: .color(.white.opacity(0.88 + expand * 0.12)),
            style: StrokeStyle(lineWidth: trackWidth + 0.6, lineCap: .round)
        )

        let endPt = rim.seekPoint(at: activeEnd)
        let thumbRadius = CGFloat(3.6 + expand * 3.2 + (isScrubbing ? 1.8 : 0))
        let thumbRect = CGRect(
            x: CGFloat(endPt.x) - thumbRadius,
            y: CGFloat(endPt.y) - thumbRadius,
            width: thumbRadius * 2,
            height: thumbRadius * 2
        )
        ctx.fill(Path(ellipseIn: thumbRect), with: .color(.white))
    }

    /// Draws elapsed and remaining/total timestamps tangentially rotated along the curved seek rim endpoints
    /// (Android `AlternateNowPlaying.kt` `PosterArtwork` / `PosterArtworkSideways` rim labels parity).
    private func drawRimEndpointTimestamps(
        ctx: inout GraphicsContext,
        rim: PosterRimGeometry,
        arcStart: Double,
        arcEnd: Double,
        progress: Double,
        duration: Double,
        showTotal: Bool,
        expand: Double
    ) {
        let elapsed = max(0, min(duration, progress * duration))
        let startLabel = formatTime(elapsed)
        let endLabel = showTotal
            ? formatTime(duration)
            : "-\(formatTime(max(0, duration - elapsed)))"
        let opacity = 0.65 + expand * 0.25

        if rim.isSideways {
            drawTangentialLabel(ctx: &ctx, text: startLabel, rim: rim, t: 0.06, opacity: opacity, tangentOffset: 0)
            drawTangentialLabel(ctx: &ctx, text: endLabel, rim: rim, t: 0.94, opacity: opacity, tangentOffset: 0)
        } else {
            let gap: CGFloat = 8
            drawTangentialLabel(ctx: &ctx, text: startLabel, rim: rim, t: arcStart, opacity: opacity, tangentOffset: -gap, alignTrailing: true)
            drawTangentialLabel(ctx: &ctx, text: endLabel, rim: rim, t: arcEnd, opacity: opacity, tangentOffset: gap, alignTrailing: false)
        }
    }

    private func drawTangentialLabel(
        ctx: inout GraphicsContext,
        text: String,
        rim: PosterRimGeometry,
        t: Double,
        opacity: Double,
        tangentOffset: CGFloat,
        alignTrailing: Bool? = nil
    ) {
        let pt = rim.seekPoint(at: t)
        let tan = rim.unitTangent(at: t)
        var angle = atan2(tan.y, tan.x)
        // Keep text upright (avoid upside-down rotation in portrait or sideways curves)
        if angle > .pi * 0.5 {
            angle -= .pi
        } else if angle < -.pi * 0.5 {
            angle += .pi
        }
        let resolved = ctx.resolve(
            Text(text)
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundStyle(.white.opacity(opacity))
        )
        let drawPoint: CGPoint
        let anchor: UnitPoint
        if let alignTrailing {
            drawPoint = CGPoint(x: tangentOffset, y: 0)
            anchor = alignTrailing ? .trailing : .leading
        } else {
            drawPoint = .zero
            anchor = .center
        }
        ctx.drawLayer { layer in
            layer.translateBy(x: pt.x, y: pt.y)
            layer.rotate(by: .radians(angle))
            layer.draw(resolved, at: drawPoint, anchor: anchor)
        }
    }

    private func formatTime(_ seconds: Double) -> String {
        let total = ReChordSafeMath.safeRoundedInt(seconds, min: 0, max: 359_999)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// Clips the Poster cover along the exact cubic Bézier rim (Android `addPosterMask` / `addPosterSidewaysMask`):
/// portrait = sloped bottom edge (lowest at the left, rising to the right); landscape = right edge.
private struct PosterArtworkClipShape: Shape {
    let rim: PosterRimGeometry
    let leftBleed: CGFloat

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let xShift = rim.isSideways ? leftBleed : 0
        let start = CGPoint(x: CGFloat(rim.p0.x) + xShift, y: CGFloat(rim.p0.y))
        let end = CGPoint(x: CGFloat(rim.p3.x) + xShift, y: CGFloat(rim.p3.y))
        let ctrl1 = CGPoint(x: CGFloat(rim.c1.x) + xShift, y: CGFloat(rim.c1.y))
        let ctrl2 = CGPoint(x: CGFloat(rim.c2.x) + xShift, y: CGFloat(rim.c2.y))
        if rim.isSideways {
            // Rim runs bottom → top: trace the cover from the top-left, down the rim to the bottom, and back along the left.
            p.move(to: CGPoint(x: 0, y: 0))
            p.addLine(to: end)
            p.addCurve(to: start, control1: ctrl2, control2: ctrl1)
            p.addLine(to: CGPoint(x: 0, y: rect.height))
            p.closeSubpath()
        } else {
            // Rim runs left → right: trace the cover from the top-left, across the top, down the right, and back along the rim.
            p.move(to: CGPoint(x: 0, y: 0))
            p.addLine(to: CGPoint(x: rect.width, y: 0))
            p.addLine(to: end)
            p.addCurve(to: start, control1: ctrl2, control2: ctrl1)
            p.closeSubpath()
        }
        return p
    }
}
