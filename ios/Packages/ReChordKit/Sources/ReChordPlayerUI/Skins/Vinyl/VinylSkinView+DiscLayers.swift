// VinylSkinView — Timeline stage, disc platter layers, lighting, spindle & seek arc.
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

extension VinylSkinView {
    struct VinylTimelineFrameState {
        let swapFrame: VinylDiscSwapTimeline.Frame?
        let isSwappingNow: Bool
        let angleDeg: Double
        let dragNorm: Double
        let currentTransform: VinylDiscSwapMath.DiscTransform
        let displayedArmProgress: Double
        let activeArmLift: Double
    }

    func computeTimelineFrame(
        now: Double,
        stageWidth: CGFloat,
        geometry: VinylTonearmGeometry,
        landscape: Bool,
        isDockFlightVisible: Bool
    ) -> VinylTimelineFrameState {
        let swapFrame = swapDriver.sample(at: now)
        let isSwappingNow = swapFrame != nil
        let angleDeg: Double
        if isDockFlightVisible {
            // Freeze platter cleanly at its exact takeoff angle so cancelled drags and re-catches
            // hand back with zero angle jump, and reset timestamp so resuming has no dt spike.
            spinDriver.lastTimestamp = nil
            angleDeg = spinDriver.physics.angleDegrees
        } else {
            let canSpinNow = deckActivelyPlaying && !swipeState.isSwiping && !isSwappingNow
            angleDeg = spinDriver.advance(
                now: now,
                isPlaying: canSpinNow,
                isScrubbing: isScrubbing,
                reduceAnimation: effectiveReduceAnimation
            )
            notifySwapOrCoastSettledIfNeeded(now: now, isSwappingNow: isSwappingNow)
        }

        let dragNorm = isSwappingNow ? 0.0 : interactiveSwipeNorm(stageWidth: stageWidth)
        let activeOffset = swapFrame?.carouselOffset ?? dragNorm
        let currentElev = VinylDiscSwapMath.currentDropElevation(
            incomingDrop: swapFrame?.incomingDrop ?? 0.0,
            outgoingLift: 0.0,
            swipeNormalizedOffset: isSwappingNow ? 0.0 : dragNorm
        )
        let currentTransform = VinylDiscSwapMath.discTransform(
            slot: 0,
            normalizedOffset: activeOffset,
            stageWidth: Double(stageWidth),
            platterRadius: geometry.platterRadius,
            landscape: landscape,
            dropElevation: currentElev
        )

        let armTrip = swapFrame?.armTripProgress ?? 1.0
        let targetProgress = effectiveProgress
        if !isSwappingNow {
            swapDriver.lastObservedArmProgress = targetProgress
        }
        let armEndpoint = (swapFrame?.recordLanded == false)
            ? swapDriver.outgoingArmProgress
            : targetProgress
        let displayedArmProgress: Double = armTrip >= 0.999
            ? armEndpoint
            : (-0.10 + (armEndpoint - (-0.10)) * armTrip)
        let activeArmLift = swapFrame?.armLift ?? restingArmLiftFactor

        return VinylTimelineFrameState(
            swapFrame: swapFrame,
            isSwappingNow: isSwappingNow,
            angleDeg: angleDeg,
            dragNorm: dragNorm,
            currentTransform: currentTransform,
            displayedArmProgress: displayedArmProgress,
            activeArmLift: activeArmLift
        )
    }

    @ViewBuilder
    func vinylTimelineStage(
        frameState: VinylTimelineFrameState,
        stageWidth: CGFloat,
        geometry: VinylTonearmGeometry,
        landscape: Bool,
        platterCenter: CGPoint,
        platterRadius: CGFloat,
        labelDiameter: CGFloat,
        palette: VinylFinishPalette,
        cachedDisc: VinylTextureCache.CachedDisc?
    ) -> some View {
        let showStationarySpindle = !previewOnly
            && (frameState.isSwappingNow
                || swipeState.isSwiping
                || abs(frameState.currentTransform.translationX) > 0.5
                || abs(frameState.currentTransform.translationY) > 0.5)
        let dockEnabledForStage = !landscape && !previewOnly

        ZStack(alignment: .topLeading) {
            // -1. Stationary Turntable Spindle Pin anchored at platterCenter underneath lifted/swapping discs
            if showStationarySpindle {
                turntableSpindlePin(platterRadius: platterRadius)
                    .position(platterCenter)
                    .nowPlayingDockHideWhileFlying(enabled: dockEnabledForStage)
                    .allowsHitTesting(false)
            }

            // 0. Interactive Swipe Neighbor Disc (only mounted while actively dragging horizontally)
            if !previewOnly, !frameState.isSwappingNow, swipeState.isSwiping {
                if frameState.dragNorm < -0.005, let nextTrack = nextSong {
                    let nextTransform = VinylDiscSwapMath.discTransform(
                        slot: 1,
                        normalizedOffset: frameState.dragNorm,
                        stageWidth: Double(stageWidth),
                        platterRadius: geometry.platterRadius,
                        landscape: landscape,
                        dropElevation: 1.0
                    )
                    vinylDiscLayer(
                        song: nextTrack,
                        angleDeg: 0,
                        transform: nextTransform,
                        platterCenter: platterCenter,
                        platterRadius: platterRadius,
                        labelDiameter: labelDiameter,
                        palette: palette,
                        cachedDisc: cachedDisc,
                        isActiveDisc: false
                    )
                    .allowsHitTesting(false)
                } else if frameState.dragNorm > 0.005, let prevTrack = previousSong {
                    let prevTransform = VinylDiscSwapMath.discTransform(
                        slot: -1,
                        normalizedOffset: frameState.dragNorm,
                        stageWidth: Double(stageWidth),
                        platterRadius: geometry.platterRadius,
                        landscape: landscape,
                        dropElevation: 1.0
                    )
                    vinylDiscLayer(
                        song: prevTrack,
                        angleDeg: 0,
                        transform: prevTransform,
                        platterCenter: platterCenter,
                        platterRadius: platterRadius,
                        labelDiameter: labelDiameter,
                        palette: palette,
                        cachedDisc: cachedDisc,
                        isActiveDisc: false
                    )
                    .allowsHitTesting(false)
                }
            }

            // 1. Outgoing Swap Disc (stays mounted for the entire swap to avoid Beat-3 view-tree diff hitch)
            if !previewOnly, let frame = frameState.swapFrame, let outgoing = swapDriver.outgoingSong, frame.outgoingSlot != 0 {
                let outTransform = VinylDiscSwapMath.discTransform(
                    slot: frame.outgoingSlot,
                    normalizedOffset: frame.carouselOffset,
                    stageWidth: Double(stageWidth),
                    platterRadius: geometry.platterRadius,
                    landscape: landscape,
                    dropElevation: frame.outgoingLift
                )
                vinylDiscLayer(
                    song: outgoing,
                    angleDeg: swapDriver.outgoingFrozenAngle,
                    transform: outTransform,
                    platterCenter: platterCenter,
                    platterRadius: platterRadius,
                    labelDiameter: labelDiameter,
                    palette: palette,
                    cachedDisc: cachedDisc,
                    isActiveDisc: false
                )
                .opacity(frame.outgoingVisible ? 1.0 : 0.0)
                .allowsHitTesting(false)
            }

            // 2. Active Platter Disc + Rotating Label + Dynamic Shadow + Pure-GPU Specular Sheen
            vinylDiscLayer(
                song: song,
                angleDeg: frameState.angleDeg,
                transform: frameState.currentTransform,
                platterCenter: platterCenter,
                platterRadius: platterRadius,
                labelDiameter: labelDiameter,
                palette: palette,
                cachedDisc: cachedDisc,
                isActiveDisc: true
            )

            // 3. Seek arc indicator (visible while scrubbing, 3s peek on track start, or active AutoMix blend)
            let arcAlpha = isScrubbing ? 1.0 : max(seekArcPeekAlpha, automixLiveStatus != nil ? 0.65 : 0.0)
            if arcAlpha > 0.01 && !previewOnly {
                Canvas { ctx, _ in
                    drawSeekArc(ctx: &ctx, geometry: geometry, progress: effectiveProgress, alpha: arcAlpha)
                }
                .allowsHitTesting(false)
            }

            // 4. Authentic S-curve Tonearm with aligned gimbal pivot + lift shadow
            VinylTonearmCanvasView(
                geometry: geometry,
                progress: frameState.displayedArmProgress,
                lift: frameState.activeArmLift
            )
            .allowsHitTesting(false)
            .animation(
                (reduceAnimation || frameState.isSwappingNow)
                    ? nil
                    : .easeInOut(duration: Double(VinylDiscSwapMath.armSeatDurationMs) / 1000.0),
                value: frameState.activeArmLift
            )
        }
    }

    @ViewBuilder
    func vinylDiscLayer(
        song: Song?,
        angleDeg: Double,
        transform: VinylDiscSwapMath.DiscTransform,
        platterCenter: CGPoint,
        platterRadius: CGFloat,
        labelDiameter: CGFloat,
        palette: VinylFinishPalette,
        cachedDisc: VinylTextureCache.CachedDisc?,
        isActiveDisc: Bool
    ) -> some View {
        let shadowDiameter = platterRadius * 2.28
        let dockEnabled = isActiveDisc && !landscape && !previewOnly
        let verticalLift = min(1.0, max(0.0, -transform.translationY / VinylDiscSwapMath.liftHeightPt))
        let horizontalDetach = min(1.0, abs(transform.translationX) / max(12.0, Double(platterRadius) * 0.14))
        let liftAmount = max(verticalLift, horizontalDetach)
        let renderedTranslationX = CGFloat(
            GestureNavigationMath.swiftUIOffsetX(
                physicalX: transform.translationX,
                isRTL: layoutDirection == .rightToLeft
            )
        )
        ZStack(alignment: .topLeading) {
            // 0. Baked Radial Platter Drop Shadow (softens, widens, and shifts down-right as disc lifts!)
            Circle()
                .fill(
                    RadialGradient(
                        stops: [
                            .init(color: .black.opacity(0.56), location: 0.68),
                            .init(color: .black.opacity(0.26), location: 0.85),
                            .init(color: .clear, location: 1.0),
                        ],
                        center: .center,
                        startRadius: 0,
                        endRadius: shadowDiameter * 0.5
                    )
                )
                .frame(width: shadowDiameter, height: shadowDiameter)
                .opacity(transform.shadowAlpha)
                .scaleEffect(CGFloat(transform.shadowScale))
                .position(
                    x: platterCenter.x + 4 + CGFloat(transform.shadowShiftX),
                    y: platterCenter.y + 12 + CGFloat(transform.shadowShiftY)
                )
                .offset(x: renderedTranslationX)
                .allowsHitTesting(false)

            // 1. Solid Disc Body + Pre-Rasterized Grooves + Album Label (pure GPU rotation, lift Y, scale)
            ZStack {
                if finish == .pictureDisc && song != nil {
                    ZStack {
                        AutomixCoverTransitionView(
                            song: song,
                            visualState: isActiveDisc ? automixVisualState : nil,
                            enabled: isActiveDisc && !previewOnly && automixArtTransition,
                            reduceMotion: effectiveReduceAnimation,
                            size: platterRadius * 2,
                            cornerRadius: platterRadius,
                            showBorder: false,
                            preservePreviousDuringLoad: false,
                            preferredPixelSize: 1024
                        )
                        .clipShape(Circle())

                        if let cachedDisc {
                            Image(decorative: cachedDisc.image, scale: cachedDisc.scale)
                                .resizable()
                                .interpolation(.medium)
                                .frame(width: platterRadius * 2, height: platterRadius * 2)
                        }
                    }
                    .frame(width: platterRadius * 2, height: platterRadius * 2)
                    .rotationEffect(.degrees(angleDeg))
                    .nowPlayingDockHideWhileFlying(enabled: dockEnabled)
                } else {
                    if let cachedDisc {
                        Image(decorative: cachedDisc.image, scale: cachedDisc.scale)
                            .resizable()
                            .interpolation(.medium)
                            .frame(width: platterRadius * 2, height: platterRadius * 2)
                            .rotationEffect(.degrees(angleDeg))
                    } else {
                        Circle()
                            .fill(palette.base)
                            .frame(width: platterRadius * 2, height: platterRadius * 2)
                    }

                    ZStack {
                        AutomixCoverTransitionView(
                            song: song,
                            visualState: isActiveDisc ? automixVisualState : nil,
                            enabled: isActiveDisc && !previewOnly && automixArtTransition,
                            reduceMotion: effectiveReduceAnimation,
                            size: labelDiameter,
                            cornerRadius: labelDiameter * 0.5,
                            showBorder: false,
                            preservePreviousDuringLoad: false,
                            preferredPixelSize: 1024,
                            maxBlurRadius: 4.0
                        )
                        .clipShape(Circle())
                        .nowPlayingDockHideWhileFlying(enabled: dockEnabled)
                        .overlay(
                            Circle()
                                .strokeBorder(.black.opacity(0.32), lineWidth: 1.2)
                        )

                        Circle()
                            .strokeBorder(.white.opacity(0.18), lineWidth: 0.6)
                            .frame(width: labelDiameter * 0.94, height: labelDiameter * 0.94)
                    }
                    .rotationEffect(.degrees(angleDeg))
                }

                // Pure-GPU stationary overhead specular reflection (fades gently while lifted off platter)
                if transform.sheenAlpha > 0.01 {
                    stationaryLightingView(platterRadius: platterRadius, palette: palette)
                        .opacity(transform.sheenAlpha)
                        .allowsHitTesting(false)
                }

                // Center spindle hole: stays upright to overhead lighting (outside disc rotation),
                // lifts/translates with the record during prev/next swaps, and hides in lockstep
                // with the flying dock cover so there is never a ghost or double hole on minimize/restore.
                spindleHole(platterRadius: platterRadius, liftAmount: liftAmount)
                    .nowPlayingDockHideWhileFlying(enabled: dockEnabled)
                    .allowsHitTesting(false)
            }
            .frame(width: platterRadius * 2, height: platterRadius * 2)
            .scaleEffect(CGFloat(transform.scale))
            .position(platterCenter)
            .offset(x: renderedTranslationX, y: CGFloat(transform.translationY))
        }
    }

    /// Pure-GPU bowtie anisotropic groove sheen & outer rim bevel (zero per-frame CPU Canvas redraws).
    @ViewBuilder
    func stationaryLightingView(platterRadius: CGFloat, palette: VinylFinishPalette) -> some View {
        let diameter = platterRadius * 2
        ZStack {
            Circle()
                .fill(
                    AngularGradient(
                        gradient: Gradient(stops: [
                            .init(color: .clear, location: 0.00),
                            .init(color: palette.sheen.opacity(0.95), location: 0.11),
                            .init(color: .clear, location: 0.24),
                            .init(color: .clear, location: 0.50),
                            .init(color: palette.sheen.opacity(0.72), location: 0.61),
                            .init(color: .clear, location: 0.74),
                            .init(color: .clear, location: 1.00),
                        ]),
                        center: .center,
                        angle: .degrees(-36)
                    )
                )

            Circle()
                .inset(by: 0.8)
                .stroke(
                    LinearGradient(
                        colors: [.white.opacity(0.28), .clear, .black.opacity(0.45)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.6
                )
        }
        .frame(width: diameter, height: diameter)
    }

    func turntableSpindlePin(platterRadius: CGFloat) -> some View {
        let holeSize = max(8, platterRadius * 0.068)
        let pinSize = max(5, holeSize * 0.66)
        return ZStack {
            Circle()
                .fill(Color.black.opacity(0.45))
                .frame(width: holeSize * 1.35, height: holeSize * 1.35)
                .blur(radius: 1.5)
            Circle()
                .fill(
                    RadialGradient(
                        colors: [Color(white: 0.90), Color(white: 0.52), Color(white: 0.18)],
                        center: .topLeading,
                        startRadius: 0,
                        endRadius: pinSize * 0.6
                    )
                )
                .frame(width: pinSize, height: pinSize)
                .overlay(
                    Circle()
                        .strokeBorder(.white.opacity(0.45), lineWidth: 0.7)
                )
        }
    }

    func spindleHole(platterRadius: CGFloat, liftAmount: Double = 0) -> some View {
        let diameter = max(8, platterRadius * 0.068)
        let seatedPinAlpha = max(0.0, 1.0 - liftAmount * 1.6)
        let holeOpacity = 1.0 - 0.18 * liftAmount
        return Circle()
            .fill(Color(white: 0.08).opacity(holeOpacity))
            .frame(width: diameter, height: diameter)
            .overlay(
                // Subtle brushed metal spindle pin visible when the record is seated on the platter;
                // smoothly retracts as the record lifts off the stationary turntable pin underneath.
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [Color(white: 0.84), Color(white: 0.44), Color(white: 0.14)],
                            center: .topLeading,
                            startRadius: 0,
                            endRadius: diameter * 0.45
                        )
                    )
                    .frame(width: diameter * 0.42, height: diameter * 0.42)
                    .scaleEffect(CGFloat(max(0.2, seatedPinAlpha)))
                    .opacity(seatedPinAlpha)
            )
            .overlay(
                Circle()
                    .strokeBorder(
                        LinearGradient(
                            colors: [.white.opacity(0.55), .black.opacity(0.6)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1.2
                    )
            )
    }

    func notifySwapOrCoastSettledIfNeeded(now: TimeInterval, isSwappingNow: Bool) {
        if swapDriver.consumeFinishIfNeeded(at: now) {
            let shouldSpin = deckActivelyPlaying
            let shouldPeek = durationSeconds > 0 && onSeek != nil && !previewOnly
            Task { @MainActor in
                swapFinishNonce &+= 1
                if shouldSpin {
                    spinDriver.markMotionStarted()
                    isCoasting = true
                }
                if shouldPeek {
                    triggerSeekArcPeek()
                }
            }
        }
        if !isSwappingNow,
           spinDriver.consumeSettleNotificationIfNeeded(
               isPlaying: deckActivelyPlaying && !swipeState.isSwiping,
               isScrubbing: isScrubbing
           ) {
            Task { @MainActor in
                isCoasting = false
            }
        }
    }

    func triggerSeekArcPeek() {
        seekArcPeekTask?.cancel()
        seekArcPeekTask = Task { @MainActor in
            withAnimation(.easeOut(duration: 0.24)) { seekArcPeekAlpha = 0.85 }
            try? await Task.sleep(for: .seconds(3.0))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.5)) { seekArcPeekAlpha = 0.0 }
        }
    }

    // MARK: - Seek Arc Indicator

    func drawSeekArc(
        ctx: inout GraphicsContext,
        geometry: VinylTonearmGeometry,
        progress: Double,
        alpha: Double
    ) {
        let pivot = CGPoint(x: geometry.pivot.x, y: geometry.pivot.y)
        let r = CGFloat(geometry.armLength)
        let startAngle = Angle(radians: geometry.outerGrooveAngleRad)
        let endAngle = Angle(radians: geometry.innerGrooveAngleRad)
        let currentAngle = Angle(radians: geometry.armAngleRad(forProgress: progress))

        var trackArc = Path()
        trackArc.addArc(center: pivot, radius: r, startAngle: startAngle, endAngle: endAngle, clockwise: false)
        ctx.stroke(
            trackArc,
            with: .color(.white.opacity(0.22 * alpha)),
            style: StrokeStyle(lineWidth: 3.0, lineCap: .round)
        )

        var activeArc = Path()
        activeArc.addArc(center: pivot, radius: r, startAngle: startAngle, endAngle: currentAngle, clockwise: false)
        ctx.stroke(
            activeArc,
            with: .color(.white.opacity(0.88 * alpha)),
            style: StrokeStyle(lineWidth: 3.5, lineCap: .round)
        )

        if durationSeconds > 8.0, let upcoming = upcomingAutomixSummary, upcoming.outgoingMixOutSeconds > 0 {
            let mixStart = min(0.98, max(0.05, upcoming.outgoingMixOutSeconds / durationSeconds))
            let mixEnd = min(1.0, max(mixStart, (upcoming.outgoingMixOutSeconds + upcoming.crossfadeDurationSeconds) / durationSeconds))
            let mixStartAngle = Angle(radians: geometry.armAngleRad(forProgress: mixStart))
            let mixEndAngle = Angle(radians: geometry.armAngleRad(forProgress: mixEnd))
            let isLive = automixLiveStatus != nil

            var blendArc = Path()
            blendArc.addArc(center: pivot, radius: r, startAngle: mixStartAngle, endAngle: mixEndAngle, clockwise: false)
            ctx.stroke(
                blendArc,
                with: .color(.white.opacity((isLive ? 0.96 : 0.48) * alpha)),
                style: StrokeStyle(lineWidth: isLive ? 5.0 : 3.5, lineCap: .round)
            )

            // Monochrome radial tick at mix-out groove point
            let theta = geometry.armAngleRad(forProgress: mixStart)
            let pIn = CGPoint(x: pivot.x + cos(theta) * (r - 5), y: pivot.y + sin(theta) * (r - 5))
            let pOut = CGPoint(x: pivot.x + cos(theta) * (r + 5), y: pivot.y + sin(theta) * (r + 5))
            var tick = Path()
            tick.move(to: pIn)
            tick.addLine(to: pOut)
            ctx.stroke(
                tick,
                with: .color(.white.opacity((isLive ? 1.0 : 0.78) * alpha)),
                style: StrokeStyle(lineWidth: 1.8, lineCap: .round)
            )
        }
    }

    func formatTime(_ seconds: Double) -> String {
        let total = ReChordSafeMath.safeRoundedInt(seconds, min: 0, max: 359_999)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
