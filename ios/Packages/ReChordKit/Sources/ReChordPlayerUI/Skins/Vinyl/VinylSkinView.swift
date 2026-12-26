// VinylSkinView — Interactive tactile Vinyl turntable Now Playing skin.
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

public struct VinylSkinView: View {
    public let song: Song?
    public let previousSong: Song?
    public let nextSong: Song?
    public let skipSignalDirection: Int
    public let skipSignalNonce: UInt64
    public let isPlaying: Bool
    public let isBuffering: Bool
    public let finish: VinylFinish
    public let colorMode: VinylColorMode
    public let reduceAnimation: Bool
    public let wholeDisc: Bool
    public let customColorHex: String?
    public let secondaryColorHex: String?
    public let landscape: Bool
    public let mountTopInset: CGFloat
    public let maxDiscBottom: CGFloat?
    public let tintSample: ArtworkTintSample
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
    @Environment(\.displayScale) var displayScale
    @Environment(\.accessibilityReduceMotion) var systemReduceMotion
    @Environment(\.layoutDirection) var layoutDirection
    @Environment(\.nowPlayingSheetController) var sheetController
    @Environment(\.nowPlayingSheetGestureState) var sheetGestureState
    @GestureState var isTonearmDragActive = false
    @State var scrubGestureToken = UUID()
    @State var spinDriver = VinylSpinDriver()
    @State var swapDriver = VinylSwapDriver()
    @State var isCoasting = false
    @State var isScrubbing = false
    @State var scrubProgress: Double = 0
    @State var scrubStartProgress: Double = 0
    @State var scrubAnchorPoint: SkinPoint? = nil
    @State var activeScrubClaimed: Bool? = nil
    @State var seekArcPeekAlpha: Double = 0
    @State var seekArcPeekTask: Task<Void, Never>? = nil
    @State var swipeState = TrackSwipeState()
    @State var stageWidthForSwipe: CGFloat = 390
    @State var swapFinishNonce: UInt64 = 0

    var effectiveReduceAnimation: Bool {
        reduceAnimation || systemReduceMotion
    }

    public init(
        song: Song?,
        previousSong: Song? = nil,
        nextSong: Song? = nil,
        skipSignalDirection: Int = 0,
        skipSignalNonce: UInt64 = 0,
        isPlaying: Bool,
        isBuffering: Bool = false,
        finish: VinylFinish,
        colorMode: VinylColorMode = .black,
        reduceAnimation: Bool,
        wholeDisc: Bool = false,
        customColorHex: String? = nil,
        secondaryColorHex: String? = nil,
        landscape: Bool = false,
        mountTopInset: CGFloat = 0,
        maxDiscBottom: CGFloat? = nil,
        tintSample: ArtworkTintSample = .neutral,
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
        self.previousSong = previousSong
        self.nextSong = nextSong
        self.skipSignalDirection = skipSignalDirection
        self.skipSignalNonce = skipSignalNonce
        self.isPlaying = isPlaying
        self.isBuffering = isBuffering
        self.finish = finish
        self.colorMode = colorMode
        self.reduceAnimation = reduceAnimation
        self.wholeDisc = wholeDisc
        self.customColorHex = customColorHex
        self.secondaryColorHex = secondaryColorHex
        self.landscape = landscape
        self.mountTopInset = max(0, mountTopInset)
        self.maxDiscBottom = maxDiscBottom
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

    var palette: VinylFinishPalette {
        VinylFinishPalette.resolve(
            finish: finish,
            colorMode: colorMode,
            customColorHex: customColorHex,
            secondaryColorHex: secondaryColorHex,
            tintSample: tintSample
        )
    }

    var effectiveProgress: Double {
        if isScrubbing { return scrubProgress }
        return clock?.progress ?? 0.28
    }

    var durationSeconds: Double {
        clock?.duration ?? song?.durationSeconds ?? 0
    }

    var deckActivelyPlaying: Bool {
        isPlaying && !isBuffering
    }

    var restingArmLiftFactor: Double {
        if swipeState.isSwiping || isScrubbing { return 1.0 }
        if !deckActivelyPlaying { return 0.42 }
        return 0.0
    }

    func interactiveSwipeNorm(stageWidth: CGFloat) -> Double {
        guard swipeState.isSwiping, activeScrubClaimed != true, !isScrubbing else { return 0 }
        let travel = max(180.0, Double(stageWidth) * (landscape ? 0.85 : 0.78))
        return max(-1.0, min(1.0, Double(swipeState.physicalOffsetX) / travel))
    }

    var adjacentPrewarmKey: String {
        "\(previousSong?.id ?? "")|\(nextSong?.id ?? "")|\(previewOnly)"
    }

    public var body: some View {
        // Reconcile song changes synchronously on Frame 0 so the outgoing disc remains seated at
        // center for Beat 1 without a 1-frame flash of the incoming disc or placeholder.
        let startedSwap = swapDriver.reconcileIfNeeded(
            song: song,
            previousSongId: previousSong?.id,
            nextSongId: nextSong?.id,
            skipSignalDirection: skipSignalDirection,
            skipSignalNonce: skipSignalNonce,
            currentPlatterAngle: spinDriver.physics.angleDegrees,
            currentArmProgress: isScrubbing ? scrubProgress : swapDriver.lastObservedArmProgress,
            initialArmLift: restingArmLiftFactor,
            reduceAnimation: effectiveReduceAnimation,
            previewOnly: previewOnly,
            now: Date.timeIntervalSinceReferenceDate
        )
        if startedSwap {
            spinDriver.physics.angleDegrees = 0
            spinDriver.physics.angularVelocityDegPerSec = 0
            spinDriver.lastTimestamp = nil
        }

        let _ = swapFinishNonce
        let resolvedPalette = palette

        return GeometryReader { geo in
            let size = geo.size
            if size.width > 16, size.height > 16 {
                let geometry = VinylTonearmGeometry(
                    stageSize: SkinSize(width: Double(size.width), height: Double(size.height)),
                    landscape: landscape,
                    fullDisc: wholeDisc,
                    mountTopInset: Double(mountTopInset),
                    maxDiscBottom: maxDiscBottom.map { Double($0) }
                )
                let platterCenter = CGPoint(x: geometry.platterCenter.x, y: geometry.platterCenter.y)
                let platterRadius = CGFloat(geometry.platterRadius)
                let labelDiameter = CGFloat(geometry.labelRadius * 2.0)
                let cachedDisc = VinylTextureCache.shared.discTexture(
                    finish: finish,
                    radius: platterRadius,
                    scale: displayScale,
                    palette: resolvedPalette,
                    pictureGroovesOnly: finish == .pictureDisc && song != nil
                )
            let isDockFlightVisible = sheetController?.isDockFlightVisible ?? false
            let dockEnabled = !landscape && !previewOnly
            let pauseForDock = dockEnabled && isDockFlightVisible
            let dockDiameter = finish == .pictureDisc ? platterRadius * 2 : labelDiameter
            let swapActiveAtBuild = swapDriver.isActive
            let canSpinAtBuild = deckActivelyPlaying && !swipeState.isSwiping && !swapActiveAtBuild && !pauseForDock
            let pauseTimeline = previewOnly || scenePhase != .active || effectiveReduceAnimation || pauseForDock
                || (!canSpinAtBuild && !isCoasting && !isScrubbing && !swapActiveAtBuild)

            ZStack(alignment: .topLeading) {
                // Single native-vsync TimelineView driving BOTH 4-beat swap choreography and platter inertia.
                TimelineView(.animation(paused: pauseTimeline)) { timeline in
                    let frameState = computeTimelineFrame(
                        now: timeline.date.timeIntervalSinceReferenceDate,
                        stageWidth: size.width,
                        geometry: geometry,
                        landscape: landscape,
                        isDockFlightVisible: pauseForDock
                    )
                    vinylTimelineStage(
                        frameState: frameState,
                        stageWidth: size.width,
                        geometry: geometry,
                        landscape: landscape,
                        platterCenter: platterCenter,
                        platterRadius: platterRadius,
                        labelDiameter: labelDiameter,
                        palette: resolvedPalette,
                        cachedDisc: cachedDisc
                    )
                }

                // Stationary, unscaled dock anchor outside TimelineView & disc-swap transforms so
                // geometry is measured only on layout/finish changes and flying cover takes off
                // immediately at landsAt = 1.0 matching the platter's exact live spin angle.
                let spindleDiameter = max(8, platterRadius * 0.068)
                Color.clear
                    .frame(width: dockDiameter, height: dockDiameter)
                    .nowPlayingDockTarget(
                        cornerRadius: dockDiameter * 0.5,
                        landsAt: 1.0,
                        usesCustomShapeMask: false,
                        spindleDiameter: spindleDiameter,
                        enabled: dockEnabled,
                        angleProvider: { spinDriver.physics.angleDegrees }
                    )
                    .position(platterCenter)
                    .allowsHitTesting(false)

                // 5. Floating Scrub Time HUD near stylus while actively dragging tonearm
                if isScrubbing && durationSeconds > 0 {
                    let tip = geometry.stylusPoint(forProgress: effectiveProgress)
                    let scrubbedSec = effectiveProgress * durationSeconds
                    Text(formatTime(scrubbedSec))
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.black.opacity(0.76), in: Capsule())
                        .overlay(Capsule().strokeBorder(.white.opacity(0.20), lineWidth: 0.75))
                        .position(
                            x: max(46, min(size.width - 46, CGFloat(tip.x) - 24)),
                            y: max(28, CGFloat(tip.y) - 34)
                        )
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                        .allowsHitTesting(false)
                }

                if !previewOnly, let onSeek {
                    VinylAccessibilityScrubOverlay(
                        clock: clock,
                        fallbackDuration: song?.durationSeconds ?? 0,
                        onSeek: onSeek
                    )
                }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .contentShape(Rectangle())
            .onAppear {
                stageWidthForSwipe = size.width
            }
            .onChange(of: size.width) { _, newWidth in
                if newWidth > 0 {
                    stageWidthForSwipe = newWidth
                }
            }
            // Hit-tested tonearm scrub: ONLY claims gestures starting on/near tonearm or stylus!
            // Starts at minimumDistance: 0 to reserve tonearm touches synchronously before a fast
            // simultaneous move frame can trigger sheet pull-down, while deferring seek until 6pt movement.
            .simultaneousGesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .updating($isTonearmDragActive) { _, state, _ in
                        state = true
                    }
                    .onChanged { value in
                        guard !previewOnly, onSeek != nil else { return }
                        if sheetGestureState?.isSheetDragging == true || swipeState.isSwiping {
                            let wasScrubbing = isScrubbing
                            if isScrubbing || activeScrubClaimed != nil {
                                activeScrubClaimed = nil
                                scrubAnchorPoint = nil
                                isScrubbing = false
                                sheetGestureState?.setChildGestureActive(false, token: scrubGestureToken)
                                if wasScrubbing { onScrubChanged?(false) }
                            }
                            return
                        }
                        if activeScrubClaimed == nil {
                            let startPt = SkinPoint(x: Double(value.startLocation.x), y: Double(value.startLocation.y))
                            let hitTonearm = geometry.isInTonearmScrubZone(
                                point: startPt,
                                currentProgress: effectiveProgress,
                                tolerance: 40.0
                            )
                            activeScrubClaimed = hitTonearm
                            if hitTonearm {
                                scrubAnchorPoint = startPt
                                scrubStartProgress = effectiveProgress
                                scrubProgress = effectiveProgress
                                sheetGestureState?.setChildGestureActive(true, token: scrubGestureToken)
                            }
                        }
                        guard activeScrubClaimed == true else { return }
                        let moved = hypot(Double(value.translation.width), Double(value.translation.height))
                        if !isScrubbing {
                            guard moved >= 6.0 else { return }
                            isScrubbing = true
                            onScrubChanged?(true)
                            ReChordHaptics.tap(enabled: hapticEnabled)
                        }
                        let pt = SkinPoint(x: Double(value.location.x), y: Double(value.location.y))
                        if let anchor = scrubAnchorPoint {
                            scrubProgress = geometry.relativeProgress(
                                startingProgress: scrubStartProgress,
                                anchorPoint: anchor,
                                currentPoint: pt
                            )
                        } else {
                            scrubProgress = geometry.progress(forTouchPoint: pt)
                        }
                    }
                    .onEnded { _ in
                        let wasScrubbing = isScrubbing
                        activeScrubClaimed = nil
                        scrubAnchorPoint = nil
                        isScrubbing = false
                        sheetGestureState?.setChildGestureActive(false, token: scrubGestureToken)
                        guard wasScrubbing else { return }
                        let target = scrubProgress * durationSeconds
                        onScrubChanged?(false)
                        if durationSeconds > 0 {
                            onSeek?(target)
                        }
                    }
            )
            .onChange(of: isTonearmDragActive) { _, active in
                if !active {
                    let wasScrubbing = isScrubbing
                    activeScrubClaimed = nil
                    scrubAnchorPoint = nil
                    isScrubbing = false
                    sheetGestureState?.setChildGestureActive(false, token: scrubGestureToken)
                    if wasScrubbing {
                        onScrubChanged?(false)
                    }
                }
            }
            .onDisappear {
                sheetGestureState?.setChildGestureActive(false, token: scrubGestureToken)
            }
            // Horizontal AlternateTrackSwipe works cleanly everywhere outside the tonearm scrub grab!
            .alternateTrackSwipe(
                enabled: !previewOnly && activeScrubClaimed != true && !isScrubbing && (onSkipNext != nil || onSkipPrevious != nil),
                reduceMotion: effectiveReduceAnimation,
                hapticEnabled: hapticEnabled,
                state: $swipeState,
                onSkipNext: {
                    swapDriver.recordInteractiveSwipe(
                        direction: -1,
                        normalizedOffset: interactiveSwipeNorm(stageWidth: stageWidthForSwipe)
                    )
                    onSkipNext?()
                },
                onSkipPrevious: {
                    swapDriver.recordInteractiveSwipe(
                        direction: 1,
                        normalizedOffset: interactiveSwipeNorm(stageWidth: stageWidthForSwipe)
                    )
                    onSkipPrevious?()
                }
            )
            }
        }
        .onAppear {
            swapDriver.updateNeighbors(previousId: previousSong?.id, nextId: nextSong?.id)
            if deckActivelyPlaying && !effectiveReduceAnimation {
                spinDriver.markMotionStarted()
                isCoasting = true
            }
        }
        .onDisappear {
            seekArcPeekTask?.cancel()
            seekArcPeekTask = nil
        }
        .onChange(of: previousSong?.id) { _, newId in
            swapDriver.updateNeighbors(previousId: newId, nextId: nextSong?.id)
        }
        .onChange(of: nextSong?.id) { _, newId in
            swapDriver.updateNeighbors(previousId: previousSong?.id, nextId: newId)
        }
        .onChange(of: skipSignalNonce) { _, newNonce in
            swapDriver.recordSkipSignal(direction: skipSignalDirection, nonce: newNonce)
        }
        .onChange(of: song?.id) { _, _ in
            let wasScrubbing = isScrubbing
            swipeState = TrackSwipeState()
            isScrubbing = false
            activeScrubClaimed = nil
            sheetGestureState?.setChildGestureActive(false, token: scrubGestureToken)
            if wasScrubbing { onScrubChanged?(false) }
            seekArcPeekTask?.cancel()
            seekArcPeekTask = nil
            seekArcPeekAlpha = 0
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
        .task(id: adjacentPrewarmKey) {
            guard !previewOnly else { return }
            if let nextTrack = nextSong {
                await ArtworkCache.shared.prefetch(
                    forAudioURL: nextTrack.localURL,
                    remoteURL: nextTrack.effectiveThumbnailURL,
                    maxPixelSize: 1024
                )
            }
            if let prevTrack = previousSong {
                await ArtworkCache.shared.prefetch(
                    forAudioURL: prevTrack.localURL,
                    remoteURL: prevTrack.effectiveThumbnailURL,
                    maxPixelSize: 1024
                )
            }
        }
    }

    struct VinylAccessibilityScrubOverlay: View {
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

}
