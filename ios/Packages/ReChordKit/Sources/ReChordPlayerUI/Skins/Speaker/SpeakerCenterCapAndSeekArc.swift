// SpeakerSkinView — Center screen bezel/artwork cap & curved seek arc scrubber.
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

// MARK: - Center Screen Bezel, Artwork & Glass (1:1 Android `drawScreenBezel` + `ScreenGlass`)

struct SpeakerCenterCapView: View, Equatable {
    let song: Song?
    let swapOutgoingSong: Song?
    let capDiameter: CGFloat
    let bezelDiameter: CGFloat
    let screenPush: Double
    let tapFlashOpacity: Double
    let glowColor: Color
    let screenNewAlpha: Double
    let screenOldAlpha: Double
    let hideArtworkForDock: Bool
    let automixVisualState: AutomixVisualState?
    let automixArtTransition: Bool
    let reduceAnimation: Bool
    let pixelGridTile: (image: CGImage, scale: CGFloat)?

    nonisolated static func == (lhs: SpeakerCenterCapView, rhs: SpeakerCenterCapView) -> Bool {
        lhs.song?.id == rhs.song?.id &&
            lhs.song?.effectiveThumbnailURL == rhs.song?.effectiveThumbnailURL &&
            lhs.song?.localURL == rhs.song?.localURL &&
            lhs.swapOutgoingSong?.id == rhs.swapOutgoingSong?.id &&
            lhs.capDiameter == rhs.capDiameter &&
            lhs.bezelDiameter == rhs.bezelDiameter &&
            abs(lhs.screenPush - rhs.screenPush) < 0.005 &&
            lhs.tapFlashOpacity == rhs.tapFlashOpacity &&
            lhs.glowColor == rhs.glowColor &&
            lhs.hideArtworkForDock == rhs.hideArtworkForDock &&
            lhs.automixVisualState == rhs.automixVisualState &&
            lhs.automixArtTransition == rhs.automixArtTransition &&
            lhs.reduceAnimation == rhs.reduceAnimation &&
            abs(lhs.screenNewAlpha - rhs.screenNewAlpha) < 0.005 &&
            abs(lhs.screenOldAlpha - rhs.screenOldAlpha) < 0.005
    }

    var body: some View {
        let capRadius = capDiameter * 0.5
        let bezelRadius = bezelDiameter * 0.5
        let boxSide = capDiameter * SpeakerLighting.screenBoxRatio
        let litIntensity = hideArtworkForDock ? 0.0 : max(screenOldAlpha, screenNewAlpha)

        ZStack(alignment: .center) {
            // Bezel, cone glow, dynamic shadow, chrome lip & inner glass seat (exact `drawScreenBezel`)
            Canvas { ctx, canvasSize in
                let c = CGPoint(x: canvasSize.width * 0.5, y: canvasSize.height * 0.5)
                Self.drawBezel(
                    ctx: &ctx,
                    center: c,
                    capRadius: capRadius,
                    bezelRadius: bezelRadius,
                    push: screenPush,
                    lit: litIntensity,
                    glowColor: glowColor
                )
            }
            .frame(width: boxSide, height: boxSide)

            // Circular artwork display + SpeakerSwap outgoing overlay
            ZStack(alignment: .center) {
                Group {
                    if let song {
                        AutomixCoverTransitionView(
                            song: song,
                            visualState: automixVisualState,
                            enabled: automixArtTransition,
                            reduceMotion: reduceAnimation,
                            size: capDiameter,
                            cornerRadius: capRadius,
                            showBorder: false,
                            preservePreviousDuringLoad: true,
                            preferredPixelSize: 1024,
                            maxBlurRadius: 4.0
                        )
                        .environment(\.rechordSquareVideoThumbnails, true)
                    } else {
                        Circle()
                            .fill(
                                LinearGradient(
                                    colors: [Color(red: 0x23 / 255.0, green: 0x24 / 255.0, blue: 0x2C / 255.0),
                                             Color(red: 0x0A / 255.0, green: 0x0A / 255.0, blue: 0x0D / 255.0)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .overlay(
                                Image(systemName: "hifispeaker.fill")
                                    .font(.system(size: capDiameter * 0.32, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.40))
                            )
                    }
                }
                if screenNewAlpha < 0.995 {
                    Color.black.opacity(max(0, min(1, 1.0 - screenNewAlpha)))
                }
                if let outgoing = swapOutgoingSong, screenOldAlpha > 0.01 {
                    SongArtworkView(
                        song: outgoing,
                        size: capDiameter,
                        cornerRadius: capRadius,
                        showBorder: false,
                        preservePreviousDuringLoad: true,
                        preferredPixelSize: 1024
                    )
                    .environment(\.rechordSquareVideoThumbnails, true)
                    .overlay(Color.black.opacity(max(0, min(1, 1.0 - screenOldAlpha))))
                }
            }
            .frame(width: capDiameter, height: capDiameter)
            .clipShape(Circle())
            .opacity(hideArtworkForDock ? 0 : 1)

            // Screen glass overlay: pixel grid, vignette, sliding diagonal reflection, rim light, specular glint
            Canvas { ctx, canvasSize in
                let c = CGPoint(x: canvasSize.width * 0.5, y: canvasSize.height * 0.5)
                let r = min(canvasSize.width, canvasSize.height) * 0.5
                let fullRect = CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
                let clipPath = Path(ellipseIn: fullRect)
                ctx.clip(to: clipPath)

                // 1. Fine 2pt pixel grid
                if let pixelGridTile {
                    ctx.fill(
                        clipPath,
                        with: .tiledImage(Image(decorative: pixelGridTile.image, scale: pixelGridTile.scale))
                    )
                }

                // 2. Circular vignette (0.62..1.0 black 0.42)
                ctx.fill(
                    clipPath,
                    with: .radialGradient(
                        Gradient(stops: [
                            .init(color: .clear, location: 0.62),
                            .init(color: .black.opacity(0.42), location: 1.0),
                        ]),
                        center: c,
                        startRadius: 0,
                        endRadius: r
                    )
                )

                // 3. Sliding diagonal reflection (`shift = 4 * screenPush`)
                let shift = CGFloat(4.0 * screenPush)
                let reflCenter = CGPoint(x: c.x - shift, y: c.y - shift)
                let reflR = r * 1.2
                ctx.fill(
                    Path(ellipseIn: CGRect(x: reflCenter.x - reflR, y: reflCenter.y - reflR, width: reflR * 2, height: reflR * 2)),
                    with: .linearGradient(
                        Gradient(stops: [
                            .init(color: .white.opacity(0.20), location: 0.0),
                            .init(color: .white.opacity(0.05), location: 0.42),
                            .init(color: .clear, location: 0.43),
                        ]),
                        startPoint: CGPoint(x: reflCenter.x - r, y: reflCenter.y - r),
                        endPoint: CGPoint(x: reflCenter.x + r, y: reflCenter.y + r)
                    )
                )

                // 4. Lower-right rim light (0.86..1.0 white 0.14)
                ctx.fill(
                    clipPath,
                    with: .radialGradient(
                        Gradient(stops: [
                            .init(color: .clear, location: 0.86),
                            .init(color: .white.opacity(0.14), location: 1.0),
                        ]),
                        center: CGPoint(x: c.x + r * 0.06, y: c.y + r * 0.06),
                        startRadius: 0,
                        endRadius: r
                    )
                )

                // 5. Specular top-left glint (`r * 0.12` at `-0.48r, -0.52r - shift`)
                let glintCenter = CGPoint(x: c.x - r * 0.48 - shift, y: c.y - r * 0.52 - shift)
                let glintR = r * 0.12
                let glintAlpha = min(1.0, 0.55 + 0.25 * min(1.0, max(0.0, screenPush)) + 0.45 * tapFlashOpacity)
                ctx.fill(
                    Path(ellipseIn: CGRect(x: glintCenter.x - glintR, y: glintCenter.y - glintR, width: glintR * 2, height: glintR * 2)),
                    with: .radialGradient(
                        Gradient(colors: [.white.opacity(glintAlpha), .clear]),
                        center: glintCenter,
                        startRadius: 0,
                        endRadius: glintR
                    )
                )

                // 6. Reduced-motion tap flash
                if tapFlashOpacity > 0.005 {
                    ctx.fill(clipPath, with: .color(.white.opacity(0.18 * tapFlashOpacity)))
                }
            }
            .frame(width: capDiameter, height: capDiameter)
            .clipShape(Circle())
            .opacity(hideArtworkForDock ? 0 : 1)
        }
        .frame(width: boxSide, height: boxSide)
    }

    static func drawBezel(
        ctx: inout GraphicsContext,
        center c: CGPoint,
        capRadius cap: CGFloat,
        bezelRadius bezel: CGFloat,
        push: Double,
        lit: Double,
        glowColor: Color
    ) {
        // 1. Screen glow cast onto surrounding cone
        if lit > 0.005 {
            let glowR = bezel * 1.6
            ctx.fill(
                Path(ellipseIn: CGRect(x: c.x - glowR, y: c.y - glowR, width: glowR * 2, height: glowR * 2)),
                with: .radialGradient(
                    Gradient(stops: [
                        .init(color: glowColor.opacity(0.20 * min(1.0, lit)), location: 1.0 / 1.6),
                        .init(color: .clear, location: 1.0),
                    ]),
                    center: c,
                    startRadius: 0,
                    endRadius: glowR
                )
            )
        }

        // 2. Dynamic offset shadow lengthening as the screen pushes out
        let lift = cap * CGFloat(0.07 + 0.08 * min(1.5, max(-0.8, push)))
        let shadowCenter = CGPoint(x: c.x + lift, y: c.y + lift * 1.2)
        let shadowR = bezel * 1.18
        ctx.fill(
            Path(ellipseIn: CGRect(x: shadowCenter.x - shadowR, y: shadowCenter.y - shadowR, width: shadowR * 2, height: shadowR * 2)),
            with: .radialGradient(
                Gradient(stops: [
                    .init(color: .black.opacity(0.50), location: 0.78),
                    .init(color: .clear, location: 1.0),
                ]),
                center: shadowCenter,
                startRadius: 0,
                endRadius: shadowR
            )
        )

        // 3. Metallic bezel body (`#3A3B44 -> #0C0C10`)
        let bezelRect = CGRect(x: c.x - bezel, y: c.y - bezel, width: bezel * 2, height: bezel * 2)
        let bezelPath = Path(ellipseIn: bezelRect)
        ctx.fill(
            bezelPath,
            with: .linearGradient(
                Gradient(colors: [
                    Color(red: 0x3A / 255.0, green: 0x3B / 255.0, blue: 0x44 / 255.0),
                    Color(red: 0x0C / 255.0, green: 0x0C / 255.0, blue: 0x10 / 255.0),
                ]),
                startPoint: CGPoint(x: c.x - bezel, y: c.y - bezel),
                endPoint: CGPoint(x: c.x + bezel, y: c.y + bezel)
            )
        )

        // 4. Outer chrome lip bevel (`light: 0.55, dark: 0.55`, width `0.03 * bezel`)
        ctx.stroke(
            bezelPath,
            with: .conicGradient(SpeakerLighting.outerBezelBevel, center: c),
            lineWidth: max(0.8, bezel * 0.03)
        )

        // 5. Inner glass seat bevel (`light: 0.22, dark: 0.60, toward: AWAY`, radius `cap * 1.005`, width `0.03 * cap`)
        let seatR = cap * 1.005
        ctx.stroke(
            Path(ellipseIn: CGRect(x: c.x - seatR, y: c.y - seatR, width: seatR * 2, height: seatR * 2)),
            with: .conicGradient(
                SpeakerLighting.innerSeatBevel,
                center: c
            ),
            lineWidth: max(0.8, cap * 0.03)
        )
    }
}

// MARK: - Isolated Curved Seek Arc Layer (1:1 Android `SpeakerScrubber`)

struct SpeakerSeekArcLayer: View {
    let clock: PlaybackClock?
    let fallbackProgress: Double
    let scrubPreviewProgress: Double?
    let isScrubbingArc: Bool
    let geometry: SpeakerDriverGeometry
    let stageSize: CGSize
    let fullView: Bool
    let arcTintRGB: (Double, Double, Double)
    let reduceAnimation: Bool
    let swapVisual: SpeakerSwapVisualState
    let durationSeconds: Double
    let previewOnly: Bool
    let automixLiveStatus: AutomixLiveStatus?
    let upcomingAutomixSummary: AutomixUpcomingSummary?
    let onSeekProgress: ((Double) -> Void)?

    var body: some View {
        let effectiveProgress = max(0.0, min(1.0, scrubPreviewProgress ?? clock?.progress ?? fallbackProgress))
        let arcColor = Color(red: arcTintRGB.0, green: arcTintRGB.1, blue: arcTintRGB.2)
        let knobColorRGB = SpeakerLighting.lerpRGB(arcTintRGB, (1.0, 1.0, 1.0), fraction: 0.50)
        let knobColor = Color(red: knobColorRGB.0, green: knobColorRGB.1, blue: knobColorRGB.2)
        let glow = previewOnly ? 1.0 : swapVisual.swapGlow
        let joltY = previewOnly ? 0.0 : CGFloat(2.0 * swapVisual.jolt)

        ZStack(alignment: .topLeading) {
            Canvas { ctx, _ in
                guard geometry.radius > 4 else { return }
                let c = CGPoint(x: geometry.center.x, y: geometry.center.y)
                let arcR = CGFloat(geometry.arcRadius)
                let trackWidth: CGFloat = 3.5

                // SwiftUI Path.addArc uses 0° at 3 o'clock clockwise, while SpeakerArc uses 0° at 12 o'clock clockwise.
                let startSwift = Angle(degrees: geometry.arc.start - 90.0)
                let endSwift = Angle(degrees: geometry.arc.end - 90.0)
                let curSwift = Angle(degrees: geometry.arc.angle(forProgress: effectiveProgress) - 90.0)

                var baseArc = Path()
                baseArc.addArc(center: c, radius: arcR, startAngle: startSwift, endAngle: endSwift, clockwise: false)
                ctx.stroke(
                    baseArc,
                    with: .color(.black.opacity(0.50)),
                    style: StrokeStyle(lineWidth: trackWidth, lineCap: .round)
                )

                if effectiveProgress > 0.0005 {
                    var activeArc = Path()
                    activeArc.addArc(center: c, radius: arcR, startAngle: startSwift, endAngle: curSwift, clockwise: false)
                    ctx.stroke(
                        activeArc,
                        with: .color(arcColor.opacity(0.25 * glow)),
                        style: StrokeStyle(lineWidth: 8.0, lineCap: .round)
                    )
                    ctx.stroke(
                        activeArc,
                        with: .color(arcColor.opacity(max(0.50, glow))),
                        style: StrokeStyle(lineWidth: trackWidth, lineCap: .round)
                    )
                }

                if !previewOnly,
                   durationSeconds > 8.0,
                   let upcoming = upcomingAutomixSummary,
                   upcoming.outgoingMixOutSeconds > 0 {
                    let mixStart = min(0.98, max(0.05, upcoming.outgoingMixOutSeconds / durationSeconds))
                    let mixEnd = min(
                        1.0,
                        max(mixStart, (upcoming.outgoingMixOutSeconds + upcoming.crossfadeDurationSeconds) / durationSeconds)
                    )
                    let isLive = automixLiveStatus != nil
                    let mixStartSwift = Angle(degrees: geometry.arc.angle(forProgress: mixStart) - 90.0)
                    let mixEndSwift = Angle(degrees: geometry.arc.angle(forProgress: mixEnd) - 90.0)

                    var blendArc = Path()
                    blendArc.addArc(center: c, radius: arcR, startAngle: mixStartSwift, endAngle: mixEndSwift, clockwise: false)
                    if isLive {
                        ctx.stroke(
                            blendArc,
                            with: .color(.white.opacity(0.32)),
                            style: StrokeStyle(lineWidth: 9.0, lineCap: .round)
                        )
                    }
                    ctx.stroke(
                        blendArc,
                        with: .color(.white.opacity(isLive ? 0.96 : 0.45)),
                        style: StrokeStyle(lineWidth: isLive ? 4.2 : 3.0, lineCap: .round)
                    )

                    let tickAngleRad = (geometry.arc.angle(forProgress: mixStart) - 90.0) * .pi / 180.0
                    let pIn = CGPoint(x: c.x + cos(tickAngleRad) * (arcR - 5), y: c.y + sin(tickAngleRad) * (arcR - 5))
                    let pOut = CGPoint(x: c.x + cos(tickAngleRad) * (arcR + 5), y: c.y + sin(tickAngleRad) * (arcR + 5))
                    var tick = Path()
                    tick.move(to: pIn)
                    tick.addLine(to: pOut)
                    ctx.stroke(
                        tick,
                        with: .color(.white.opacity(isLive ? 1.0 : 0.78)),
                        style: StrokeStyle(lineWidth: 1.8, lineCap: .round)
                    )
                }
            }
            .allowsHitTesting(false)

            // Animated seek knob (smooth 180ms grow 6pt -> 9pt while scrubbing, matching Android SpeakerScrubber)
            if geometry.radius > 4 {
                let kp = geometry.knobPoint(progress: effectiveProgress)
                let shadowD: CGFloat = isScrubbingArc ? 20.0 : 14.0
                let fillD: CGFloat = isScrubbingArc ? 18.0 : 12.0
                ZStack {
                    Circle()
                        .fill(Color.black.opacity(0.35))
                        .frame(width: shadowD, height: shadowD)
                        .offset(y: 1)
                    Circle()
                        .fill(knobColor)
                        .frame(width: fillD, height: fillD)
                }
                .animation(reduceAnimation ? nil : .easeInOut(duration: 0.18), value: isScrubbingArc)
                .position(x: kp.x, y: kp.y)
                .allowsHitTesting(false)
            }

            // Scrub time pill in BOTH Portrait and Landscape (exact Android `SpeakerScrubber L1551–1583`)
            if durationSeconds > 0 {
                scrubTimePill(effectiveProgress: effectiveProgress)
                    .opacity(isScrubbingArc ? 1.0 : 0.0)
                    .animation(reduceAnimation ? nil : .easeInOut(duration: 0.18), value: isScrubbingArc)
                    .allowsHitTesting(false)
            }

            if !previewOnly, let onSeekProgress {
                Color.clear
                    .allowsHitTesting(false)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(ReChordL10n.string("playback_position", fallback: "Playback position"))
                    .accessibilityValue(
                        durationSeconds > 0
                            ? "\(formatTime(durationSeconds * effectiveProgress)) of \(formatTime(durationSeconds))"
                            : "\(ReChordSafeMath.safeRoundedInt(effectiveProgress * 100, min: 0, max: 100))%"
                    )
                    .accessibilityAdjustableAction { direction in
                        let step = durationSeconds > 0 ? max(0.02, min(0.10, 10.0 / durationSeconds)) : 0.05
                        let delta = direction == .increment ? step : -step
                        onSeekProgress(max(0, min(1, effectiveProgress + delta)))
                    }
            }
        }
        .offset(y: joltY)
    }

    @ViewBuilder
    private func scrubTimePill(effectiveProgress: Double) -> some View {
        let elapsed = formatTime(durationSeconds * effectiveProgress)
        let bothText = "\(elapsed) / \(formatTime(durationSeconds))"
        let r = geometry.arcRadius
        let approxBothWidth = CGFloat(bothText.count) * 8.6 + 16.0
        let approxElapsedWidth = CGFloat(elapsed.count) * 8.6 + 16.0

        if fullView {
            // Centered in the bottom gap of `SPEAKER_FULL_ARC` (`180°`)
            let gapChord = 2.0 * r * sin((180.0 + geometry.arc.start) * .pi / 180.0) - 2.0 * (8.0 + 9.0)
            let label = approxBothWidth <= CGFloat(gapChord) ? bothText : elapsed
            let bottom = geometry.point(atAngle: 180.0, distance: r)
            scrubPillLabel(label)
                .position(x: bottom.x, y: bottom.y)
        } else {
            // Beside `arc.end` (`+14pt` right), clamped inside stage bounds
            let endPt = geometry.point(atAngle: geometry.arc.end, distance: r)
            let left = CGFloat(endPt.x) + 14.0
            let room = stageSize.width - left - 8.0
            let useBoth = approxBothWidth <= room
            let label = useBoth ? bothText : elapsed
            let estW = useBoth ? approxBothWidth : approxElapsedWidth
            let clampedLeft = min(left, max(8.0, stageSize.width - estW - 4.0))
            let clampedY = min(max(16.0, CGFloat(endPt.y)), max(16.0, stageSize.height - 16.0))
            scrubPillLabel(label)
                .position(x: clampedLeft + estW * 0.5, y: clampedY)
        }
    }

    private func scrubPillLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 14.5, weight: .medium).monospacedDigit())
            .foregroundStyle(.white.opacity(0.95))
            .shadow(color: .black.opacity(0.60), radius: 3, x: 0, y: 0)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color.black.opacity(0.60), in: Capsule())
    }

    private func formatTime(_ seconds: Double) -> String {
        let total = ReChordSafeMath.safeRoundedInt(seconds, min: 0, max: 359_999)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
