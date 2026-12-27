// SpeakerSkinView — Isolated 60 Hz GPU-scaled driver & dynamic rubber surround layers.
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

// MARK: - Isolated 60 Hz GPU-Scaled Driver, Dynamic Surround, Cone & Center Screen Layer

struct SpeakerAnimatedDriverLayer: View {
    let stageSize: CGSize
    let geometry: SpeakerDriverGeometry
    let finish: SpeakerConeFinish
    let palette: SpeakerVisualPalette
    let chassisBitmap: SpeakerTextureCache.CachedBitmap?
    let chassisCanvasSide: CGFloat
    let coneBitmap: SpeakerTextureCache.CachedBitmap?
    let coneCanvasSide: CGFloat
    let coneRadius: CGFloat
    let displayScale: CGFloat
    let center: CGPoint
    let capDiameter: CGFloat
    let bezelDiameter: CGFloat
    let song: Song?
    let glowColor: Color
    let tapFlashOpacity: Double
    let isPlaying: Bool
    let moveWithMusic: Bool
    let reduceAnimation: Bool
    let previewOnly: Bool
    let centeredPreview: Bool
    let landscape: Bool
    let sceneActive: Bool
    let hasActiveImpulse: Bool
    let motionDriver: SpeakerMotionDriver
    let swapVisual: SpeakerSwapVisualState
    let automixVisualState: AutomixVisualState?
    let automixArtTransition: Bool
    let sampleBassEnergy: (() -> Float)?
    let onSettled: @MainActor @Sendable () -> Void

    @Environment(\.nowPlayingSheetController) private var sheetController

    private var isDrivingMusic: Bool {
        !previewOnly && isPlaying && moveWithMusic
    }

    private var pauseTimeline: Bool {
        if reduceAnimation || !sceneActive { return true }
        if previewOnly { return true }
        return !isDrivingMusic && !hasActiveImpulse && !motionDriver.hasActiveSwap
    }

    var body: some View {
        let _ = motionDriver.reconcileSong(
            song,
            now: Date.timeIntervalSinceReferenceDate,
            allowSwap: !reduceAnimation && !previewOnly && !centeredPreview
        )
        let dockEnabled = !landscape && !previewOnly && !centeredPreview
        let hideCapArtworkForDock = dockEnabled && (sheetController?.isDockFlightVisible ?? false)
        let driverRadius = CGFloat(geometry.radius)
        let grainImage = SpeakerProceduralTiles.shared.grainImage
        let pixelGridTile = SpeakerProceduralTiles.shared.pixelGridTile(renderScale: displayScale)

        TimelineView(.animation(paused: pauseTimeline)) { timeline in
            let pixelScale = max(1.0, Double(displayScale))
            let motion = motionDriver.advance(
                now: timeline.date.timeIntervalSinceReferenceDate,
                isPlaying: isPlaying,
                moveWithMusic: moveWithMusic,
                reduceAnimation: reduceAnimation,
                previewOnly: previewOnly,
                coneRadius: Double(coneRadius) * pixelScale,
                capRadius: Double(capDiameter * 0.5) * pixelScale,
                sampleBassEnergy: sampleBassEnergy
            )
            let _ = syncAndNotify(motion)
            let joltScale = CGFloat(1.0 + 0.012 * motion.jolt)
            let joltY = CGFloat(2.0 * motion.jolt)
            let capRelativeScale = CGFloat(motion.capScale) / max(0.001, CGFloat(motion.coneScale))

            ZStack(alignment: .topLeading) {
                // 1. Speaker drop shadow on backdrop (exact `speakerShadow()` in `SpeakerDriver.kt`, omitted when centered)
                if !centeredPreview && driverRadius > 4 {
                    let shadowR = driverRadius * 1.22
                    Circle()
                        .fill(
                            RadialGradient(
                                stops: [
                                    .init(color: .black.opacity(0.60), location: 0.70),
                                    .init(color: .black.opacity(0.25), location: 0.88),
                                    .init(color: .clear, location: 1.0),
                                ],
                                center: .center,
                                startRadius: 0,
                                endRadius: shadowR
                            )
                        )
                        .frame(width: shadowR * 2, height: shadowR * 2)
                        .scaleEffect(joltScale)
                        .position(
                            x: center.x + driverRadius * 0.06,
                            y: center.y + driverRadius * 0.24 + joltY
                        )
                }

                // 2. Cached cast-metal frame + bevels + 8 Phillips cross-head screws
                if let chassisBitmap {
                    Image(decorative: chassisBitmap.image, scale: chassisBitmap.scale)
                        .resizable()
                        .interpolation(.medium)
                        .frame(width: chassisCanvasSide, height: chassisCanvasSide)
                        .scaleEffect(joltScale)
                        .position(x: center.x, y: center.y + joltY)
                } else if driverRadius > 4 {
                    SpeakerStaticChassisCanvas(
                        radius: driverRadius,
                        screwTurn: geometry.screwTurn,
                        palette: palette,
                        grainImage: grainImage
                    )
                    .frame(width: chassisCanvasSide, height: chassisCanvasSide)
                    .scaleEffect(joltScale)
                    .position(x: center.x, y: center.y + joltY)
                }

                // 3. Dynamic rolling rubber surround (crest & shadow react to cone push in real time)
                if driverRadius > 4 {
                    SpeakerDynamicSurroundCanvas(
                        driverRadius: driverRadius,
                        coneRadius: coneRadius,
                        palette: palette,
                        push: motion.conePush,
                        glow: motion.swapGlow,
                        grainImage: grainImage
                    )
                    .frame(width: driverRadius * 1.80, height: driverRadius * 1.80)
                    .scaleEffect(joltScale)
                    .position(x: center.x, y: center.y + joltY)
                }

                // 4. Unified centered cone container (cone texture, push sheen / pull depth, air ripples, center screen)
                ZStack(alignment: .center) {
                    if let coneBitmap {
                        Image(decorative: coneBitmap.image, scale: coneBitmap.scale)
                            .resizable()
                            .interpolation(.medium)
                            .frame(width: coneCanvasSide, height: coneCanvasSide)
                    } else if coneRadius > 4 {
                        let detailScale: CGFloat = driverRadius >= 110.0 ? 1.0 : 0.5
                        let weave = finish == .woven
                            ? SpeakerProceduralTiles.shared.weaveTile(stepPoints: 4.0 * detailScale, renderScale: displayScale)
                            : nil
                        SpeakerStaticConeCanvas(
                            coneRadius: coneRadius,
                            finish: finish,
                            palette: palette,
                            detailScale: detailScale,
                            grainImage: grainImage,
                            weaveTile: weave
                        )
                        .frame(width: coneCanvasSide, height: coneCanvasSide)
                    }

                    // Dynamic cone push sheen, pull depth & air ripples (exact `SpeakerDriver.kt L1290–1324`)
                    if abs(motion.conePush) > 0.02 || !motion.ripples.isEmpty {
                        Canvas { ctx, canvasSize in
                            let c = CGPoint(x: canvasSize.width * 0.5, y: canvasSize.height * 0.5)
                            let rc = coneRadius
                            let capEdge = rc * CGFloat(SpeakerDriverGeometry.capFraction / SpeakerDriverGeometry.coneFraction) * SpeakerLighting.bezelRatio
                            let coneRect = CGRect(x: c.x - rc, y: c.y - rc, width: rc * 2, height: rc * 2)
                            let conePath = Path(ellipseIn: coneRect)

                            if motion.conePush > 0.02 {
                                let sheenAlpha = 0.16 * min(1.0, motion.conePush)
                                ctx.fill(
                                    conePath,
                                    with: .conicGradient(
                                        SpeakerLighting.lobeGradient(
                                            peaks: [SpeakerLighting.lightAngle - 5.0, SpeakerLighting.awayAngle - 5.0],
                                            alpha: sheenAlpha
                                        ),
                                        center: c
                                    )
                                )
                            } else if motion.conePush < -0.02 {
                                let depthAlpha = min(0.5, -0.7 * motion.conePush)
                                let capShare = Double(capEdge / max(1, rc))
                                ctx.fill(
                                    conePath,
                                    with: .radialGradient(
                                        Gradient(stops: [
                                            .init(color: .black.opacity(depthAlpha), location: min(0.75, capShare)),
                                            .init(color: .black.opacity(0.25 * depthAlpha), location: 0.80),
                                            .init(color: .black.opacity(0.60 * depthAlpha), location: 1.0),
                                        ]),
                                        center: c,
                                        startRadius: 0,
                                        endRadius: rc
                                    )
                                )
                            }

                            if !motion.ripples.isEmpty {
                                for ripple in motion.ripples {
                                    let fromCenter = abs(ripple.originX) < 0.001 && abs(ripple.originY) < 0.001
                                    let pt = CGPoint(
                                        x: c.x + CGFloat(ripple.originX) * rc,
                                        y: c.y + CGFloat(ripple.originY) * rc
                                    )
                                    let r = fromCenter
                                        ? capEdge + max(0, rc - capEdge - 3.0) * CGFloat(ripple.age)
                                        : 4.0 + rc * 0.8 * CGFloat(ripple.age)
                                    let fade = 1.0 - ripple.age
                                    let wWhite = CGFloat(2.5 * (1.0 - ripple.age * 0.5))
                                    let wBlack = CGFloat(2.0 * (1.0 - ripple.age * 0.5))
                                    let rect = CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2)
                                    let outerRect = rect.insetBy(dx: -2.0, dy: -2.0)

                                    if fromCenter {
                                        ctx.stroke(
                                            Path(ellipseIn: rect),
                                            with: .color(.white.opacity(0.26 * ripple.strength * fade)),
                                            lineWidth: wWhite
                                        )
                                        ctx.stroke(
                                            Path(ellipseIn: outerRect),
                                            with: .color(.black.opacity(0.18 * ripple.strength * fade)),
                                            lineWidth: wBlack
                                        )
                                    } else {
                                        var clipped = ctx
                                        clipped.clip(to: conePath)
                                        clipped.stroke(
                                            Path(ellipseIn: rect),
                                            with: .color(.white.opacity(0.26 * ripple.strength * fade)),
                                            lineWidth: wWhite
                                        )
                                        clipped.stroke(
                                            Path(ellipseIn: outerRect),
                                            with: .color(.black.opacity(0.18 * ripple.strength * fade)),
                                            lineWidth: wBlack
                                        )
                                    }
                                }
                            }
                        }
                        .frame(width: coneCanvasSide, height: coneCanvasSide)
                    }

                    SpeakerCenterCapView(
                        song: song,
                        swapOutgoingSong: previewOnly ? nil : motion.outgoingSong,
                        capDiameter: capDiameter,
                        bezelDiameter: bezelDiameter,
                        screenPush: motion.screenPush,
                        tapFlashOpacity: tapFlashOpacity,
                        glowColor: glowColor,
                        screenNewAlpha: motion.screenNewAlpha,
                        screenOldAlpha: motion.screenOldAlpha,
                        hideArtworkForDock: hideCapArtworkForDock,
                        automixVisualState: previewOnly ? nil : automixVisualState,
                        automixArtTransition: !previewOnly && automixArtTransition,
                        reduceAnimation: reduceAnimation,
                        pixelGridTile: pixelGridTile
                    )
                    .equatable()
                    .scaleEffect(capRelativeScale)
                }
                .frame(width: coneCanvasSide, height: coneCanvasSide)
                .scaleEffect(CGFloat(motion.coneScale) * joltScale)
                .position(x: center.x, y: center.y + joltY)
            }
            .frame(width: stageSize.width, height: stageSize.height)
        }
        // Stationary, unscaled dock target outside TimelineView & 60Hz bass scaleEffect so
        // geometry is measured only on layout changes and previews never hijack the live anchor.
        .overlay(alignment: .topLeading) {
            Color.clear
                .frame(width: capDiameter, height: capDiameter)
                .nowPlayingDockTarget(
                    cornerRadius: capDiameter * 0.5,
                    landsAt: NowPlayingSheetMotionMath.dockReelCoverLandsAt,
                    usesCustomShapeMask: false,
                    enabled: dockEnabled
                )
                .position(x: center.x, y: center.y)
                .allowsHitTesting(false)
        }
    }

    private func syncAndNotify(_ frame: SpeakerMotionDriver.Frame) {
        let visualChanged = swapVisual.claimUpdateIfNeeded(glow: frame.swapGlow, jolt: frame.jolt)
        let settled = motionDriver.consumeSettleNotificationIfNeeded(isDrivingMusic: isDrivingMusic, frame: frame)
        if visualChanged || settled {
            let glow = frame.swapGlow
            let jolt = frame.jolt
            let visual = swapVisual
            let callback = onSettled
            Task { @MainActor in
                if visualChanged {
                    visual.update(glow: glow, jolt: jolt)
                }
                if settled {
                    callback()
                }
            }
        }
    }
}

// MARK: - Dynamic Rubber Surround Canvas (1:1 Android `drawSpeakerSurround`)

struct SpeakerDynamicSurroundCanvas: View {
    let driverRadius: CGFloat
    let coneRadius: CGFloat
    let palette: SpeakerVisualPalette
    let push: Double
    let glow: Double
    let grainImage: CGImage?

    var body: some View {
        Canvas { ctx, canvasSize in
            let c = CGPoint(x: canvasSize.width * 0.5, y: canvasSize.height * 0.5)
            Self.drawSurround(
                ctx: &ctx,
                center: c,
                driverRadius: driverRadius,
                coneRadius: coneRadius,
                palette: palette,
                push: push,
                glow: glow,
                grainImage: grainImage
            )
        }
    }

    static func drawSurround(
        ctx: inout GraphicsContext,
        center c: CGPoint,
        driverRadius r: CGFloat,
        coneRadius: CGFloat,
        palette: SpeakerVisualPalette,
        push: Double,
        glow: Double,
        grainImage: CGImage?
    ) {
        let outer = r * CGFloat(SpeakerDriverGeometry.surroundOuterFraction)
        let rim = coneRadius * CGFloat(1.0 + SpeakerDriverGeometry.coneTravel * push)
        let inner = rim - r * 0.01
        let width = max(1.0, outer - inner)
        let mid = (inner + outer) * 0.5
        let f0 = Double(max(0.0, min(0.95, inner / max(1.0, outer))))
        let crestAt = SpeakerDriverGeometry.surroundCrest(push: push)

        let whiteRGB = SpeakerRGB(r: 1, g: 1, b: 1)
        let blackRGB = SpeakerRGB(r: 0, g: 0, b: 0)
        let rubberHighlight = min(0.20, max(0.03, 0.10 + 0.07 * push * glow))
        let rubberColor = SpeakerLighting.lerpColor(palette.rgb.surround, whiteRGB, fraction: rubberHighlight)
        let innerDark = SpeakerLighting.lerpColor(palette.rgb.surround, blackRGB, fraction: 0.40)
        let outerDark = SpeakerLighting.lerpColor(palette.rgb.surround, blackRGB, fraction: 0.50)

        let midRect = CGRect(x: c.x - mid, y: c.y - mid, width: mid * 2, height: mid * 2)
        let midPath = Path(ellipseIn: midRect)

        ctx.stroke(
            midPath,
            with: .radialGradient(
                Gradient(stops: [
                    .init(color: palette.surround, location: 0.0),
                    .init(color: innerDark, location: f0),
                    .init(color: rubberColor, location: f0 + (1.0 - f0) * crestAt),
                    .init(color: outerDark, location: 1.0),
                ]),
                center: c,
                startRadius: 0,
                endRadius: outer
            ),
            lineWidth: width
        )

        // Subtle grain along rubber roll (alpha 0.05)
        if let grainImage {
            let ringPath = midPath.strokedPath(StrokeStyle(lineWidth: width))
            var grainCtx = ctx
            grainCtx.opacity = 0.05
            grainCtx.fill(
                ringPath,
                with: .tiledImage(Image(decorative: grainImage, scale: 2.0))
            )
        }

        // Layered crest highlight & shade lobes (3 passes: 0.5, 0.3, 0.14)
        let crest = inner + width * CGFloat(crestAt)
        let room = max(0.5, 2.0 * min(crest - inner, outer - crest))
        let lit = min(1.0, max(0.2, 0.5 + 0.5 * push * glow))
        let crestRect = CGRect(x: c.x - crest, y: c.y - crest, width: crest * 2, height: crest * 2)
        let crestPath = Path(ellipseIn: crestRect)
        let crestLobe = SpeakerLighting.lobeGradient(peaks: [SpeakerLighting.lightAngle], alpha: 0.22 * lit, width: 95.0, tint: .white)
        let shadeLobe = SpeakerLighting.surroundShadeLobe
        for share in [0.5, 0.3, 0.14] as [CGFloat] {
            ctx.stroke(crestPath, with: .conicGradient(crestLobe, center: c), lineWidth: room * share)
            ctx.stroke(crestPath, with: .conicGradient(shadeLobe, center: c), lineWidth: room * share * 1.4)
        }

        // Cone drop shadow onto rubber surround when pushed out, or overall shade when pulled in
        if push > 0 {
            let fall = CGPoint(x: c.x + 0.02 * r * CGFloat(push), y: c.y + 0.03 * r * CGFloat(push))
            ctx.stroke(
                midPath,
                with: .radialGradient(
                    Gradient(stops: [
                        .init(color: .black.opacity(min(0.60, 0.55 * push)), location: 0.90),
                        .init(color: .clear, location: 1.0),
                    ]),
                    center: fall,
                    startRadius: 0,
                    endRadius: rim * 1.09
                ),
                lineWidth: width
            )
        } else if push < 0 {
            ctx.stroke(
                midPath,
                with: .color(.black.opacity(min(0.40, -0.40 * push))),
                lineWidth: width
            )
        }
    }
}
