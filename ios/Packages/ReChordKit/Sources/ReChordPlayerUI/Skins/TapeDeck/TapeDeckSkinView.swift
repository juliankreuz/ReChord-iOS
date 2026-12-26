// TapeDeckSkinView — Interactive Reel-to-Reel Tape Deck Now Playing skin.
import CoreGraphics
import Foundation
import ReChordAudio
import ReChordCore
import ReChordSkinMath
import ReChordLibrary
import ReChordDesignSystem
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

public struct TapeDeckSkinView: View {
    public let song: Song?
    public let isPlaying: Bool
    public let isBuffering: Bool
    public let finish: TapeDeckFinish
    public let cover: TapeReelCover
    public let colorMode: TapeReelColorMode
    public let tapeColor: TapeColor
    public let customColorHex: String?
    public let reduceAnimation: Bool
    public let wholeReels: Bool
    public let reelsLevel: Bool
    public let landscape: Bool
    public let maxBottom: CGFloat?
    public let tintSample: ArtworkTintSample?
    public let clock: PlaybackClock?
    public let hapticEnabled: Bool
    public let previewOnly: Bool
    public let automixLiveStatus: AutomixLiveStatus?
    public let upcomingAutomixSummary: AutomixUpcomingSummary?
    public let automixVisualState: AutomixVisualState?
    public let automixArtTransition: Bool
    public let onSeek: ((Double) -> Void)?
    public let onScrubChanged: ((Bool) -> Void)?
    public let onSkipNext: (() -> Void)?
    public let onSkipPrevious: (() -> Void)?

    @Environment(\.scenePhase) var scenePhase
    @Environment(\.accessibilityReduceMotion) var systemReduceMotion
    @Environment(\.nowPlayingSheetGestureState) var sheetGestureState
    @GestureState var isReelDragActive = false
    @State var scrubGestureToken = UUID()
    @State var spinDriver = TapeSpinDriver()
    @State var isCoasting = false
    @State var scrubSession: TapeReelScrubSession? = nil
    @State var gestureClaimedForScrub: Bool? = nil
    @State var swipeState = TrackSwipeState()
    @State var reloadScale: CGFloat = 1.0
    @State var lastObservedSongId: String? = nil

    var effectiveReduceAnimation: Bool {
        reduceAnimation || systemReduceMotion
    }

    public init(
        song: Song?,
        isPlaying: Bool,
        isBuffering: Bool = false,
        finish: TapeDeckFinish,
        cover: TapeReelCover = .center,
        colorMode: TapeReelColorMode = .natural,
        customColorHex: String? = nil,
        tapeColor: TapeColor = .brown,
        reduceAnimation: Bool,
        wholeReels: Bool = false,
        reelsLevel: Bool = false,
        landscape: Bool = false,
        maxBottom: CGFloat? = nil,
        tintSample: ArtworkTintSample? = nil,
        clock: PlaybackClock? = nil,
        hapticEnabled: Bool = true,
        previewOnly: Bool = false,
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
        self.finish = finish
        self.cover = cover
        self.colorMode = colorMode
        self.tapeColor = tapeColor
        self.customColorHex = customColorHex
        self.reduceAnimation = reduceAnimation
        self.wholeReels = wholeReels
        self.reelsLevel = reelsLevel
        self.landscape = landscape
        self.maxBottom = maxBottom
        self.tintSample = tintSample
        self.clock = clock
        self.hapticEnabled = hapticEnabled
        self.previewOnly = previewOnly
        self.automixLiveStatus = automixLiveStatus
        self.upcomingAutomixSummary = upcomingAutomixSummary
        self.automixVisualState = automixVisualState
        self.automixArtTransition = automixArtTransition
        self.onSeek = onSeek
        self.onScrubChanged = onScrubChanged
        self.onSkipNext = onSkipNext
        self.onSkipPrevious = onSkipPrevious
    }

    var deckActivelyPlaying: Bool {
        isPlaying && !isBuffering
    }

    var isScrubbing: Bool { scrubSession != nil }

    var effectiveProgress: Double {
        if let session = scrubSession { return session.currentProgress }
        return clock?.progress ?? 0.34
    }

    var durationSeconds: Double {
        clock?.duration ?? song?.durationSeconds ?? 0
    }

    var palette: TapeDeckFinishPalette {
        TapeDeckFinishPalette.resolve(
            finish: finish,
            colorMode: colorMode,
            customColorHex: customColorHex,
            tapeColor: tapeColor,
            tintSample: tintSample
        )
    }

    public var body: some View {
        let resolvedPalette = palette
        GeometryReader { geo in
            let size = geo.size
            if size.width > 16, size.height > 16 {
                let layoutMode = TapeReelLayoutMode.resolve(
                    landscape: landscape,
                    wholeReels: wholeReels,
                    reelsLevel: reelsLevel
                )
                let geometry = TapeReelsGeometry(
                    stageSize: SkinSize(width: Double(size.width), height: Double(size.height)),
                    layout: layoutMode,
                    maxBottom: maxBottom.map { Double($0) }
                )
                let woundTexture = TapeDeckTextureCache.shared.woundTapeImage(pixelSide: 512, tapeColor: tapeColor)
                let pauseTimeline = previewOnly || scenePhase != .active || effectiveReduceAnimation || (!deckActivelyPlaying && !isCoasting && !isScrubbing)

                ZStack(alignment: .topLeading) {
                    TimelineView(.animation(paused: pauseTimeline)) { timeline in
                        let state = spinDriver.advance(
                            now: timeline.date.timeIntervalSinceReferenceDate,
                            isPlaying: deckActivelyPlaying && !swipeState.isSwiping,
                            isScrubbing: isScrubbing,
                            progress: effectiveProgress,
                            geometry: geometry,
                            reduceAnimation: effectiveReduceAnimation
                        )
                        let _ = previewOnly ? () : notifyCoastSettledIfNeeded()

                        let supplyCenter = CGPoint(x: geometry.supply.x, y: geometry.supply.y)
                        let takeUpCenter = CGPoint(x: geometry.takeUp.x, y: geometry.takeUp.y)
                        let reelRadius = CGFloat(geometry.radius)
                        let hubRadius = CGFloat(geometry.hubRadius)
                        let hubDiameter = max(24, hubRadius * 2.0)
                        let flangeCoverRadius = max(hubRadius, reelRadius * 0.98)
                        let flangeCoverDiameter = flangeCoverRadius * 2.0

                        ZStack(alignment: .topLeading) {
                            // Lower Deck Layers (1–4): Chassis, fixed transport hardware (beneath reels & tape),
                            // rotating spiral oxide packs, continuous rolling tape ribbon, and metallic flanges.
                            // Matches Android TapeDeck.kt Z-order: drawDeck -> drawReelBase -> drawTape -> drawReelFront.
                            Canvas { ctx, canvasSize in
                                // Z-Layer 1: Subtle deck chassis plate markings & spindle wells
                                drawChassisDetails(ctx: &ctx, size: canvasSize, geometry: geometry)

                                // Z-Layer 1.5: Fixed transport hardware (head + foam pad + shield, optical sensor fork,
                                // steel rollers, portrait guide, and landscape capstan + rubber pinch roller)
                                drawTransportHardware(
                                    ctx: &ctx,
                                    geometry: geometry,
                                    travelRadii: state.tapeTravelRadii,
                                    tapePresent: song != nil
                                )

                                // Z-Layer 2: Baked soft drop shadows, dark backplates, and rotating 28-turn Archimedean oxide tape packs
                                drawReelPack(
                                    ctx: &ctx,
                                    center: supplyCenter,
                                    radius: reelRadius,
                                    hubRadius: hubRadius,
                                    packRadius: CGFloat(geometry.packRadius(fraction: 1.0 - effectiveProgress)),
                                    angleDeg: state.supplyAngleDeg,
                                    mirrorForTakeUp: false,
                                    woundTexture: woundTexture,
                                    palette: resolvedPalette
                                )
                                drawReelPack(
                                    ctx: &ctx,
                                    center: takeUpCenter,
                                    radius: reelRadius,
                                    hubRadius: hubRadius,
                                    packRadius: CGFloat(geometry.packRadius(fraction: effectiveProgress)),
                                    angleDeg: state.takeUpAngleDeg,
                                    mirrorForTakeUp: true,
                                    woundTexture: woundTexture,
                                    palette: resolvedPalette
                                )

                                // Z-Layer 3: Continuous wrapped magnetic tape ribbon with rolling specular glints
                                drawTapeRibbon(
                                    ctx: &ctx,
                                    geometry: geometry,
                                    progress: effectiveProgress,
                                    travelRadii: state.tapeTravelRadii,
                                    palette: resolvedPalette
                                )

                                // Z-Layer 4: Front machined 3-spoke NAB metallic flanges + hub clamps ON TOP of tape ribbon
                                drawReelFlange(
                                    ctx: &ctx,
                                    center: supplyCenter,
                                    radius: reelRadius,
                                    hubRadius: hubRadius,
                                    angleDeg: state.supplyAngleDeg,
                                    palette: resolvedPalette,
                                    cover: cover
                                )
                                drawReelFlange(
                                    ctx: &ctx,
                                    center: takeUpCenter,
                                    radius: reelRadius,
                                    hubRadius: hubRadius,
                                    angleDeg: state.takeUpAngleDeg,
                                    palette: resolvedPalette,
                                    cover: cover
                                )
                            }

                            // Z-Layer 4.5: Spinning album artwork on supply (or both reels for Whole reel / Full cover)
                            if song != nil {
                                if cover == .center {
                                    AutomixCoverTransitionView(
                                        song: song,
                                        visualState: automixVisualState,
                                        enabled: !previewOnly && automixArtTransition,
                                        reduceMotion: effectiveReduceAnimation,
                                        size: hubDiameter,
                                        cornerRadius: hubDiameter * 0.5,
                                        showsPlaceholderSymbol: false,
                                        placeholderColor: tintSample?.primary ?? Color(white: 0.14),
                                        showBorder: false,
                                        preservePreviousDuringLoad: true,
                                        preferredPixelSize: 512,
                                        maxBlurRadius: 3.5
                                    )
                                    .frame(width: hubDiameter, height: hubDiameter)
                                    .clipShape(Circle())
                                    .overlay {
                                        if let live = automixLiveStatus, !previewOnly {
                                            Circle()
                                                .strokeBorder(
                                                    Color.white.opacity(0.35 + 0.55 * sin(live.progress * .pi)),
                                                    lineWidth: 2.2
                                                )
                                        }
                                    }
                                    .rotationEffect(.degrees(state.supplyAngleDeg))
                                    .position(supplyCenter)
                                    .allowsHitTesting(false)

                                    Canvas { ctx, _ in
                                        drawSupplyArtworkHubOverlay(
                                            ctx: &ctx,
                                            center: supplyCenter,
                                            hubRadius: hubRadius,
                                            angleDeg: state.supplyAngleDeg
                                        )
                                    }
                                    .allowsHitTesting(false)
                                } else {
                                    reelFlangeArtworkView(
                                        diameter: flangeCoverDiameter,
                                        hubRadius: hubRadius,
                                        reelRadius: reelRadius,
                                        coverInk: resolvedPalette.coverInk,
                                        angleDeg: state.supplyAngleDeg,
                                        center: supplyCenter
                                    )
                                    reelFlangeArtworkView(
                                        diameter: flangeCoverDiameter,
                                        hubRadius: hubRadius,
                                        reelRadius: reelRadius,
                                        coverInk: resolvedPalette.coverInk,
                                        angleDeg: state.takeUpAngleDeg,
                                        center: takeUpCenter
                                    )

                                    Canvas { ctx, _ in
                                        drawSupplyArtworkHubOverlay(
                                            ctx: &ctx,
                                            center: supplyCenter,
                                            hubRadius: hubRadius,
                                            angleDeg: state.supplyAngleDeg,
                                            coverRadius: flangeCoverRadius,
                                            reelRadius: reelRadius,
                                            clipToCutouts: cover == .wholeReel
                                        )
                                        drawSupplyArtworkHubOverlay(
                                            ctx: &ctx,
                                            center: takeUpCenter,
                                            hubRadius: hubRadius,
                                            angleDeg: state.takeUpAngleDeg,
                                            coverRadius: flangeCoverRadius,
                                            reelRadius: reelRadius,
                                            clipToCutouts: cover == .wholeReel
                                        )
                                    }
                                    .allowsHitTesting(false)
                                }
                            }
                        }
                        .scaleEffect(reloadScale)
                        .offset(x: swipeState.offsetX * 0.45)
                    }

                // Floating scrub time pill while rotating a reel
                if let session = scrubSession, durationSeconds > 0 {
                    let scrubbedSec = session.currentProgress * durationSeconds
                    Text(formatTime(scrubbedSec))
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.black.opacity(0.76), in: Capsule())
                        .overlay(Capsule().strokeBorder(.white.opacity(0.20), lineWidth: 0.75))
                        .position(
                            x: max(50, min(size.width - 50, CGFloat(session.reelCenter.x))),
                            y: max(28, CGFloat(session.reelCenter.y) - CGFloat(geometry.radius) * 0.55)
                        )
                        .transition(.opacity.combined(with: .scale(scale: 0.92)))
                        .allowsHitTesting(false)
                }

                if !previewOnly, let onSeek {
                    TapeAccessibilityScrubOverlay(
                        clock: clock,
                        fallbackDuration: song?.durationSeconds ?? 0,
                        onSeek: onSeek
                    )
                }
            }
            .contentShape(Rectangle())
            // Rotational multi-revolution ReelScrubState with SWIPE_SLOPE = 1.3 arbitration!
            // Uses simultaneousGesture so downward pulls reach the Now Playing sheet cleanly.
            .simultaneousGesture(
                DragGesture(minimumDistance: 6, coordinateSpace: .local)
                    .updating($isReelDragActive) { _, state, _ in
                        state = true
                    }
                    .onChanged { value in
                        guard !previewOnly, onSeek != nil else { return }
                        if sheetGestureState?.isSheetDragging == true {
                            if scrubSession != nil || gestureClaimedForScrub != nil {
                                gestureClaimedForScrub = nil
                                scrubSession = nil
                                sheetGestureState?.setChildGestureActive(false, token: scrubGestureToken)
                                onScrubChanged?(false)
                            }
                            return
                        }
                        let startPt = SkinPoint(x: Double(value.startLocation.x), y: Double(value.startLocation.y))
                        let locPt = SkinPoint(x: Double(value.location.x), y: Double(value.location.y))

                        if gestureClaimedForScrub == nil {
                            if let (reel, center) = TapeReelScrubSession.reelAt(point: startPt, geometry: geometry) {
                                let delta = SkinPoint(
                                    x: Double(value.translation.width),
                                    y: Double(value.translation.height)
                                )
                                // Decide at 6pt (strictly before parent sheet's 10pt body slop)
                                guard delta.length >= 6.0 else { return }
                                let claims = TapeReelScrubSession.turnsReel(
                                    delta: delta,
                                    touchPoint: startPt,
                                    reelCenter: center
                                )
                                gestureClaimedForScrub = claims
                                if claims {
                                    scrubSession = TapeReelScrubSession(
                                        reel: reel,
                                        reelCenter: center,
                                        touchPoint: locPt,
                                        startProgress: effectiveProgress
                                    )
                                    sheetGestureState?.setChildGestureActive(true, token: scrubGestureToken)
                                    onScrubChanged?(true)
                                    spinDriver.markMotionStarted()
                                    ReChordHaptics.tap(enabled: hapticEnabled)
                                }
                            } else {
                                gestureClaimedForScrub = false
                            }
                        }

                        guard gestureClaimedForScrub == true, var session = scrubSession else { return }
                        let result = session.update(touchPoint: locPt)
                        scrubSession = session
                        spinDriver.physics.applyScrubDelta(
                            radians: result.deltaRadians,
                            progress: result.progress,
                            geometry: geometry
                        )
                    }
                    .onEnded { _ in
                        let wasClaimed = (gestureClaimedForScrub == true)
                        let finishedSession = scrubSession
                        gestureClaimedForScrub = nil
                        scrubSession = nil
                        sheetGestureState?.setChildGestureActive(false, token: scrubGestureToken)
                        guard wasClaimed, let session = finishedSession else { return }
                        onScrubChanged?(false)
                        if durationSeconds > 0 {
                            onSeek?(session.currentProgress * durationSeconds)
                        }
                    }
            )
            .onChange(of: isReelDragActive) { _, active in
                if !active {
                    let wasScrubbing = (scrubSession != nil)
                    gestureClaimedForScrub = nil
                    scrubSession = nil
                    sheetGestureState?.setChildGestureActive(false, token: scrubGestureToken)
                    if wasScrubbing {
                        onScrubChanged?(false)
                    }
                }
            }
            .onDisappear {
                sheetGestureState?.setChildGestureActive(false, token: scrubGestureToken)
            }
            // Horizontal AlternateTrackSwipe works smoothly across the deck when not turning a reel!
            .alternateTrackSwipe(
                enabled: !previewOnly && !isScrubbing && (onSkipNext != nil || onSkipPrevious != nil),
                reduceMotion: effectiveReduceAnimation,
                hapticEnabled: hapticEnabled,
                state: $swipeState,
                onSkipNext: { onSkipNext?() },
                onSkipPrevious: { onSkipPrevious?() }
            )
            }
        }
        .onAppear {
            if lastObservedSongId == nil {
                lastObservedSongId = song?.id
            }
            if deckActivelyPlaying && !effectiveReduceAnimation {
                spinDriver.markMotionStarted()
                isCoasting = true
            }
        }
        .onChange(of: deckActivelyPlaying) { _, playing in
            if playing && !effectiveReduceAnimation {
                spinDriver.markMotionStarted()
                isCoasting = true
            } else if !playing && spinDriver.isMoving && !effectiveReduceAnimation {
                isCoasting = true
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                spinDriver.lastTimestamp = nil
            }
        }
        .task(id: song?.id) {
            let previousId = lastObservedSongId
            let currentId = song?.id
            lastObservedSongId = currentId

            let wasScrubbing = (scrubSession != nil)
            swipeState = TrackSwipeState()
            scrubSession = nil
            gestureClaimedForScrub = nil
            sheetGestureState?.setChildGestureActive(false, token: scrubGestureToken)
            if wasScrubbing { onScrubChanged?(false) }
            guard !previewOnly,
                  !effectiveReduceAnimation,
                  let previousId,
                  let currentId,
                  previousId != currentId else {
                reloadScale = 1.0
                return
            }
            withAnimation(.easeOut(duration: 0.14)) { reloadScale = 0.965 }
            try? await Task.sleep(for: .milliseconds(130))
            if Task.isCancelled {
                reloadScale = 1.0
                return
            }
            withAnimation(.spring(response: 0.34, dampingFraction: 0.72)) { reloadScale = 1.0 }
        }
    }

    struct TapeAccessibilityScrubOverlay: View {
        let clock: PlaybackClock?
        let fallbackDuration: Double
        let onSeek: (Double) -> Void

        private var duration: Double {
            clock?.duration ?? fallbackDuration
        }

        private var elapsed: Double {
            guard duration > 0 else { return 0 }
            let progress = max(0, min(1, clock?.progress ?? 0))
            return progress * duration
        }

        private func formatAccessibleTime(_ seconds: Double) -> String {
            let total = ReChordSafeMath.safeRoundedInt(seconds, min: 0, max: 359_999)
            return String(format: "%d:%02d", total / 60, total % 60)
        }

        var body: some View {
            Color.clear
                .allowsHitTesting(false)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(ReChordL10n.string("playback_position", fallback: "Playback position"))
                .accessibilityValue(
                    duration > 0
                        ? "\(formatAccessibleTime(elapsed)) of \(formatAccessibleTime(duration))"
                        : formatAccessibleTime(elapsed)
                )
                .accessibilityAdjustableAction { direction in
                    guard duration > 0 else { return }
                    let step = max(5.0, min(15.0, duration * 0.05))
                    let delta = direction == .increment ? step : -step
                    onSeek(max(0, min(duration, elapsed + delta)))
                }
        }
    }

    @ViewBuilder
    private func reelFlangeArtworkView(
        diameter: CGFloat,
        hubRadius: CGFloat,
        reelRadius: CGFloat,
        coverInk: Double,
        angleDeg: Double,
        center: CGPoint
    ) -> some View {
        let baseArt = AutomixCoverTransitionView(
            song: song,
            visualState: automixVisualState,
            enabled: !previewOnly && automixArtTransition,
            reduceMotion: effectiveReduceAnimation,
            size: diameter,
            cornerRadius: diameter * 0.5,
            showsPlaceholderSymbol: false,
            placeholderColor: cover == .center ? (tintSample?.primary ?? Color(white: 0.14)) : .clear,
            showBorder: false,
            preservePreviousDuringLoad: true,
            preferredPixelSize: 512,
            maxBlurRadius: 3.5
        )
        .frame(width: diameter, height: diameter)
        .opacity(coverInk)

        Group {
            if cover == .wholeReel {
                baseArt.clipShape(
                    TapeReelFlangeMaskShape(hubRadius: hubRadius, reelRadius: reelRadius),
                    style: FillStyle(eoFill: true)
                )
            } else {
                baseArt.clipShape(Circle())
            }
        }
        .rotationEffect(.degrees(angleDeg))
        .position(center)
        .allowsHitTesting(false)
    }

    func notifyCoastSettledIfNeeded() {
        if spinDriver.consumeSettleNotificationIfNeeded(
            isPlaying: deckActivelyPlaying && !swipeState.isSwiping,
            isScrubbing: isScrubbing
        ) {
            Task { @MainActor in
                isCoasting = false
            }
        }
    }

}
