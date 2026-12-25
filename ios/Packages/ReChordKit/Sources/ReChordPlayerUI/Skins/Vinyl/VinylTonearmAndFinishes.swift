// VinylSkinView — S-curve tonearm canvas & 16 vinyl finishes palette/swatch.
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

// MARK: - Aligned-Pivot S-Curve Tonearm Canvas

struct VinylTonearmCanvasView: View, Animatable {
    let geometry: VinylTonearmGeometry
    var progress: Double
    var lift: Double

    nonisolated var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(progress, lift) }
        set {
            progress = newValue.first
            lift = newValue.second
        }
    }

    var body: some View {
        Canvas { ctx, _ in
            let pivot = CGPoint(x: geometry.pivot.x, y: geometry.pivot.y)
            let angle = geometry.armAngleRad(forProgress: progress)
            let armLen = CGFloat(geometry.armLength)
            guard armLen > 8 else { return }
            let unit = CGFloat(geometry.platterRadius / VinylTonearmGeometry.recordWidthFraction)
            let scale = max(0.55, min(1.35, unit / 360.0))
            let liftOffset = CGFloat(lift) * 6.0 * scale

            // 1. Stationary pill-shaped turntable mount plate + brushed gimbal base + cue lever
            //    (matching Android VinylRecord.kt proportions & clean hardware styling)
            let plateW = 52.0 * scale
            let plateH = 92.0 * scale
            let plateRect = CGRect(
                x: pivot.x - plateW * 0.5,
                y: pivot.y - plateH * 0.34,
                width: plateW,
                height: plateH
            )
            let platePath = Path(roundedRect: plateRect, cornerRadius: plateW * 0.5)
            ctx.fill(
                platePath.offsetBy(dx: 2.0 * scale, dy: 4.0 * scale),
                with: .color(.black.opacity(0.32))
            )
            ctx.fill(
                platePath,
                with: .linearGradient(
                    Gradient(colors: [Color(white: 0.14), Color(white: 0.08), Color(white: 0.05)]),
                    startPoint: CGPoint(x: plateRect.minX, y: plateRect.minY),
                    endPoint: CGPoint(x: plateRect.maxX, y: plateRect.maxY)
                )
            )
            ctx.stroke(platePath, with: .color(.white.opacity(0.14)), lineWidth: 0.9)

            // Cueing lever stub on lower-right of mount plate
            var cueLever = Path()
            let cueStart = CGPoint(x: pivot.x + 12.0 * scale, y: pivot.y + 34.0 * scale)
            let cueEnd = CGPoint(x: pivot.x + 25.0 * scale, y: pivot.y + 42.0 * scale)
            cueLever.move(to: cueStart)
            cueLever.addLine(to: cueEnd)
            ctx.stroke(
                cueLever,
                with: .color(Color(white: 0.78)),
                style: StrokeStyle(lineWidth: max(1.4, 2.0 * scale), lineCap: .round)
            )
            let cueTipR = 2.6 * scale
            ctx.fill(
                Path(ellipseIn: CGRect(x: cueEnd.x - cueTipR, y: cueEnd.y - cueTipR, width: cueTipR * 2, height: cueTipR * 2)),
                with: .color(.white.opacity(0.90))
            )

            // Outer gimbal ring
            let ringR = 19.0 * scale
            let ringRect = CGRect(x: pivot.x - ringR, y: pivot.y - ringR, width: ringR * 2, height: ringR * 2)
            ctx.fill(
                Path(ellipseIn: ringRect),
                with: .radialGradient(
                    Gradient(colors: [Color(white: 0.28), Color(white: 0.12)]),
                    center: CGPoint(x: pivot.x - 3 * scale, y: pivot.y - 3 * scale),
                    startRadius: 1,
                    endRadius: ringR
                )
            )
            ctx.stroke(Path(ellipseIn: ringRect), with: .color(Color(white: 0.78).opacity(0.55)), lineWidth: max(1.2, 1.8 * scale))

            // 2. Rotating S-curve tonearm assembly centered EXACTLY on `pivot` (zero pivot wobble!)
            let drawArmAssembly: (inout GraphicsContext, Double?, CGPoint) -> Void = { layerCtx, shadowAlpha, shadowExtra in
                let isShadow = shadowAlpha != nil
                let shadowOpacity = shadowAlpha ?? 0
                var t = CGAffineTransform.identity
                if isShadow {
                    t = t.translatedBy(
                        x: pivot.x + 5.0 * scale + liftOffset + shadowExtra.x,
                        y: pivot.y + 8.0 * scale + liftOffset * 1.3 + shadowExtra.y
                    )
                } else {
                    t = t.translatedBy(x: pivot.x, y: pivot.y)
                }
                t = t.rotated(by: angle)

                // Rear counterweight cylinder (extends backward along -X)
                let cwRect = CGRect(x: -40.0 * scale, y: -8.5 * scale, width: 22.0 * scale, height: 17.0 * scale)
                let cwPath = Path(roundedRect: cwRect, cornerRadius: 4.0 * scale).applying(t)
                if isShadow {
                    layerCtx.fill(cwPath, with: .color(.black.opacity(shadowOpacity)))
                } else {
                    layerCtx.fill(
                        cwPath,
                        with: .linearGradient(
                            Gradient(colors: [Color(white: 0.86), Color(white: 0.56), Color(white: 0.28)]),
                            startPoint: CGPoint(x: cwRect.midX, y: cwRect.minY).applying(t),
                            endPoint: CGPoint(x: cwRect.midX, y: cwRect.maxY).applying(t)
                        )
                    )
                    layerCtx.stroke(cwPath, with: .color(.white.opacity(0.28)), lineWidth: 0.8)
                }

                // Authentic S/J-curve tonearm tube from -18 to armLen - 22*scale
                let tubeEnd = max(0, armLen - 22.0 * scale)
                var tube = Path()
                tube.move(to: CGPoint(x: -18.0 * scale, y: 0))
                tube.addLine(to: CGPoint(x: tubeEnd * 0.44, y: 0))
                tube.addCurve(
                    to: CGPoint(x: tubeEnd, y: 0),
                    control1: CGPoint(x: tubeEnd * 0.66, y: -11.5 * scale),
                    control2: CGPoint(x: tubeEnd * 0.85, y: 8.5 * scale)
                )
                let transformedTube = tube.applying(t)
                if isShadow {
                    layerCtx.stroke(
                        transformedTube,
                        with: .color(.black.opacity(shadowOpacity)),
                        style: StrokeStyle(lineWidth: max(3.5, 5.6 * scale), lineCap: .round)
                    )
                } else {
                    layerCtx.stroke(
                        transformedTube,
                        with: .color(Color(white: 0.78)),
                        style: StrokeStyle(lineWidth: max(3.2, 4.8 * scale), lineCap: .round)
                    )
                    layerCtx.stroke(
                        transformedTube,
                        with: .color(.white.opacity(0.62)),
                        style: StrokeStyle(lineWidth: max(1.0, 1.5 * scale), lineCap: .round)
                    )
                }

                // Brushed gimbal saddle block centered on pivot
                let saddleRect = CGRect(x: -13.0 * scale, y: -11.0 * scale, width: 26.0 * scale, height: 22.0 * scale)
                let saddlePath = Path(roundedRect: saddleRect, cornerRadius: 5.0 * scale).applying(t)
                if isShadow {
                    layerCtx.fill(saddlePath, with: .color(.black.opacity(shadowOpacity)))
                } else {
                    layerCtx.fill(
                        saddlePath,
                        with: .linearGradient(
                            Gradient(colors: [Color(white: 0.88), Color(white: 0.64), Color(white: 0.44)]),
                            startPoint: CGPoint(x: saddleRect.minX, y: saddleRect.minY).applying(t),
                            endPoint: CGPoint(x: saddleRect.maxX, y: saddleRect.maxY).applying(t)
                        )
                    )
                    layerCtx.stroke(saddlePath, with: .color(.white.opacity(0.34)), lineWidth: 0.8)
                }

                // Angled matte-black headshell & cartridge at stylus end
                let hsTransform = t
                    .translatedBy(x: tubeEnd, y: 0)
                    .rotated(by: 0.24)
                let hsPath = Path(
                    roundedRect: CGRect(x: -2.0 * scale, y: -7.2 * scale, width: 26.0 * scale, height: 14.4 * scale),
                    cornerRadius: 3.8 * scale
                ).applying(hsTransform)
                if isShadow {
                    layerCtx.fill(hsPath, with: .color(.black.opacity(shadowOpacity * 1.15)))
                } else {
                    // Silver collar joining tube to headshell
                    let collarPath = Path(
                        roundedRect: CGRect(x: -6.5 * scale, y: -4.2 * scale, width: 6.0 * scale, height: 8.4 * scale),
                        cornerRadius: 1.5 * scale
                    ).applying(hsTransform)
                    layerCtx.fill(collarPath, with: .color(Color(white: 0.72)))

                    layerCtx.fill(hsPath, with: .color(Color(white: 0.14)))
                    layerCtx.stroke(hsPath, with: .color(.white.opacity(0.26)), lineWidth: 0.9)

                    // Two silver cartridge mounting screws (matching Android VinylRecord.kt headshell)
                    let screwR = 1.6 * scale
                    for sy in [-2.6 * scale, 2.6 * scale] {
                        let screwPath = Path(
                            ellipseIn: CGRect(x: 10.5 * scale - screwR, y: sy - screwR, width: screwR * 2, height: screwR * 2)
                        ).applying(hsTransform)
                        layerCtx.fill(screwPath, with: .color(Color(white: 0.82)))
                    }

                    // Curved finger lift tab
                    var finger = Path()
                    finger.move(to: CGPoint(x: 11.0 * scale, y: -7.0 * scale))
                    finger.addQuadCurve(
                        to: CGPoint(x: 20.0 * scale, y: -14.5 * scale),
                        control: CGPoint(x: 14.5 * scale, y: -13.0 * scale)
                    )
                    layerCtx.stroke(
                        finger.applying(hsTransform),
                        with: .color(Color(white: 0.84)),
                        style: StrokeStyle(lineWidth: max(1.4, 1.9 * scale), lineCap: .round)
                    )

                    // Diamond stylus tip indicator
                    let tipR = 2.2 * scale
                    let tipPath = Path(
                        ellipseIn: CGRect(x: 22.0 * scale - tipR, y: -tipR, width: tipR * 2, height: tipR * 2)
                    ).applying(hsTransform)
                    layerCtx.fill(tipPath, with: .color(.white.opacity(0.92)))
                }
            }

            // Soft layered tonearm shadow (zero offscreen GPU blur or drawLayer allocation)
            drawArmAssembly(&ctx, 0.22, .zero)
            drawArmAssembly(
                &ctx,
                0.10,
                CGPoint(x: (1.2 + CGFloat(lift) * 1.4) * scale, y: (1.8 + CGFloat(lift) * 1.8) * scale)
            )

            // Crisp metallic tonearm layer
            drawArmAssembly(&ctx, nil, .zero)

            // Gimbal pivot bearing screw
            let capR = 3.8 * scale
            let capRect = CGRect(x: pivot.x - capR, y: pivot.y - capR, width: capR * 2, height: capR * 2)
            ctx.fill(
                Path(ellipseIn: capRect),
                with: .radialGradient(
                    Gradient(colors: [Color(white: 0.42), Color(white: 0.18)]),
                    center: CGPoint(x: pivot.x - 1, y: pivot.y - 1),
                    startRadius: 0.5,
                    endRadius: capR
                )
            )
        }
    }
}

// MARK: - 16 Vinyl Finishes Palette & Swatch View (Shared by VinylSkinView & VinylAppearanceEditorView)

public struct VinylFinishPalette: Sendable {
    public let base: Color
    public let innerBase: Color
    public let edgeBase: Color
    public let groove: Color
    public let sheen: Color
    public let accent: Color

    public static func resolve(
        finish: VinylFinish,
        customColorHex: String? = nil,
        tintSample: ArtworkTintSample = .neutral
    ) -> VinylFinishPalette {
        if let custom = Color(hexString: customColorHex) {
            return VinylFinishPalette(
                base: custom,
                innerBase: custom.opacity(0.92),
                edgeBase: custom.opacity(0.84),
                groove: .white.opacity(0.45),
                sheen: .white.opacity(0.30),
                accent: custom
            )
        }
        switch finish {
        case .classicBlack:
            return VinylFinishPalette(
                base: Color(white: 0.065),
                innerBase: Color(white: 0.09),
                edgeBase: Color(white: 0.045),
                groove: Color(white: 0.24),
                sheen: .white.opacity(0.22),
                accent: Color(white: 0.35)
            )
        case .obsidianGold:
            return VinylFinishPalette(
                base: Color(white: 0.06),
                innerBase: Color(red: 0.12, green: 0.10, blue: 0.05),
                edgeBase: Color(white: 0.04),
                groove: Color(red: 0.80, green: 0.64, blue: 0.26),
                sheen: Color(red: 0.96, green: 0.82, blue: 0.42).opacity(0.34),
                accent: Color(red: 0.88, green: 0.70, blue: 0.28)
            )
        case .pearlWhite:
            return VinylFinishPalette(
                base: Color(white: 0.90),
                innerBase: Color(white: 0.95),
                edgeBase: Color(white: 0.82),
                groove: Color(white: 0.64),
                sheen: .white.opacity(0.48),
                accent: Color(white: 0.85)
            )
        case .crimsonRuby:
            return VinylFinishPalette(
                base: Color(red: 0.42, green: 0.05, blue: 0.11),
                innerBase: Color(red: 0.54, green: 0.09, blue: 0.16),
                edgeBase: Color(red: 0.28, green: 0.03, blue: 0.07),
                groove: Color(red: 0.78, green: 0.22, blue: 0.28),
                sheen: .white.opacity(0.26),
                accent: Color(red: 0.80, green: 0.18, blue: 0.26)
            )
        case .cobaltBlue:
            return VinylFinishPalette(
                base: Color(red: 0.07, green: 0.18, blue: 0.46),
                innerBase: Color(red: 0.11, green: 0.26, blue: 0.58),
                edgeBase: Color(red: 0.04, green: 0.11, blue: 0.30),
                groove: Color(red: 0.26, green: 0.46, blue: 0.84),
                sheen: .white.opacity(0.26),
                accent: Color(red: 0.24, green: 0.46, blue: 0.86)
            )
        case .emeraldJade:
            return VinylFinishPalette(
                base: Color(red: 0.04, green: 0.26, blue: 0.17),
                innerBase: Color(red: 0.08, green: 0.36, blue: 0.24),
                edgeBase: Color(red: 0.02, green: 0.16, blue: 0.10),
                groove: Color(red: 0.18, green: 0.56, blue: 0.38),
                sheen: .white.opacity(0.24),
                accent: Color(red: 0.18, green: 0.58, blue: 0.38)
            )
        case .amberHoney:
            return VinylFinishPalette(
                base: Color(red: 0.54, green: 0.31, blue: 0.05),
                innerBase: Color(red: 0.68, green: 0.42, blue: 0.09),
                edgeBase: Color(red: 0.36, green: 0.19, blue: 0.03),
                groove: Color(red: 0.88, green: 0.60, blue: 0.18),
                sheen: .white.opacity(0.30),
                accent: Color(red: 0.90, green: 0.62, blue: 0.18)
            )
        case .smokedClear:
            return VinylFinishPalette(
                base: Color(white: 0.20).opacity(0.68),
                innerBase: Color(white: 0.28).opacity(0.62),
                edgeBase: Color(white: 0.12).opacity(0.76),
                groove: Color(white: 0.52),
                sheen: .white.opacity(0.36),
                accent: Color(white: 0.58)
            )
        case .frostedIce:
            return VinylFinishPalette(
                base: Color(red: 0.72, green: 0.84, blue: 0.92).opacity(0.72),
                innerBase: Color(red: 0.82, green: 0.91, blue: 0.97).opacity(0.66),
                edgeBase: Color(red: 0.58, green: 0.74, blue: 0.86).opacity(0.78),
                groove: .white,
                sheen: .white.opacity(0.46),
                accent: Color(red: 0.84, green: 0.92, blue: 0.98)
            )
        case .roseQuartz:
            return VinylFinishPalette(
                base: Color(red: 0.68, green: 0.40, blue: 0.48),
                innerBase: Color(red: 0.78, green: 0.50, blue: 0.58),
                edgeBase: Color(red: 0.52, green: 0.28, blue: 0.36),
                groove: Color(red: 0.92, green: 0.70, blue: 0.76),
                sheen: .white.opacity(0.32),
                accent: Color(red: 0.88, green: 0.64, blue: 0.70)
            )
        case .violetHaze:
            return VinylFinishPalette(
                base: Color(red: 0.24, green: 0.12, blue: 0.38),
                innerBase: Color(red: 0.34, green: 0.18, blue: 0.50),
                edgeBase: Color(red: 0.14, green: 0.07, blue: 0.24),
                groove: Color(red: 0.56, green: 0.38, blue: 0.74),
                sheen: .white.opacity(0.28),
                accent: Color(red: 0.54, green: 0.36, blue: 0.72)
            )
        case .midnightSplatter:
            return VinylFinishPalette(
                base: Color(red: 0.05, green: 0.07, blue: 0.14),
                innerBase: Color(red: 0.08, green: 0.11, blue: 0.20),
                edgeBase: Color(red: 0.03, green: 0.04, blue: 0.09),
                groove: Color(red: 0.34, green: 0.46, blue: 0.68),
                sheen: .white.opacity(0.28),
                accent: Color(red: 0.44, green: 0.68, blue: 0.92)
            )
        case .goldMetallic:
            return VinylFinishPalette(
                base: Color(red: 0.74, green: 0.56, blue: 0.18),
                innerBase: Color(red: 0.86, green: 0.70, blue: 0.28),
                edgeBase: Color(red: 0.56, green: 0.40, blue: 0.10),
                groove: Color(red: 0.96, green: 0.84, blue: 0.46),
                sheen: .white.opacity(0.42),
                accent: Color(red: 0.94, green: 0.78, blue: 0.36)
            )
        case .silverChrome:
            return VinylFinishPalette(
                base: Color(white: 0.68),
                innerBase: Color(white: 0.80),
                edgeBase: Color(white: 0.52),
                groove: Color(white: 0.90),
                sheen: .white.opacity(0.50),
                accent: Color(white: 0.82)
            )
        case .copperBronze:
            return VinylFinishPalette(
                base: Color(red: 0.62, green: 0.35, blue: 0.20),
                innerBase: Color(red: 0.74, green: 0.46, blue: 0.28),
                edgeBase: Color(red: 0.44, green: 0.23, blue: 0.12),
                groove: Color(red: 0.86, green: 0.58, blue: 0.40),
                sheen: .white.opacity(0.36),
                accent: Color(red: 0.82, green: 0.54, blue: 0.36)
            )
        case .artworkMatched, .pictureDisc:
            let base = tintSample.primary
            return VinylFinishPalette(
                base: base,
                innerBase: tintSample.secondary,
                edgeBase: base.opacity(0.86),
                groove: .white.opacity(0.42),
                sheen: .white.opacity(0.32),
                accent: tintSample.secondary
            )
        }
    }
}

/// Miniature `56 pt` visual vinyl disc swatch used in `VinylAppearanceEditorView`.
public struct VinylFinishSwatch: View {
    public let finish: VinylFinish
    public let tintSample: ArtworkTintSample
    public let size: CGFloat

    public init(finish: VinylFinish, tintSample: ArtworkTintSample = .neutral, size: CGFloat = 56) {
        self.finish = finish
        self.tintSample = tintSample
        self.size = size
    }

    public var body: some View {
        let pal = VinylFinishPalette.resolve(finish: finish, tintSample: tintSample)
        ZStack {
            Circle()
                .fill(
                    RadialGradient(
                        colors: [pal.innerBase, pal.base, pal.edgeBase],
                        center: .center,
                        startRadius: size * 0.14,
                        endRadius: size * 0.5
                    )
                )
            // Micro grooves
            ForEach([0.30, 0.37, 0.44], id: \.self) { frac in
                Circle()
                    .strokeBorder(pal.groove.opacity(0.28), lineWidth: 0.6)
                    .frame(width: size * frac * 2, height: size * frac * 2)
            }
            if finish == .midnightSplatter {
                ForEach(0..<10, id: \.self) { i in
                    let angle = Double(i) * 2.39996
                    let r = size * CGFloat(0.24 + Double(i % 4) * 0.055)
                    Circle()
                        .fill(i % 2 == 0 ? Color.white.opacity(0.75) : Color(red: 0.38, green: 0.74, blue: 0.96).opacity(0.75))
                        .frame(width: 3, height: 3)
                        .offset(x: cos(angle) * r, y: sin(angle) * r)
                }
            }
            // Bowtie sheen
            Circle()
                .fill(
                    AngularGradient(
                        stops: [
                            .init(color: .clear, location: 0.0),
                            .init(color: pal.sheen, location: 0.12),
                            .init(color: .clear, location: 0.25),
                            .init(color: .clear, location: 0.50),
                            .init(color: pal.sheen.opacity(0.75), location: 0.62),
                            .init(color: .clear, location: 0.75),
                            .init(color: .clear, location: 1.0),
                        ],
                        center: .center
                    )
                )
            // Center label dot + spindle
            Circle()
                .fill(pal.accent.opacity(0.85))
                .frame(width: size * 0.32, height: size * 0.32)
            Circle()
                .fill(.black)
                .frame(width: size * 0.09, height: size * 0.09)
        }
        .frame(width: size, height: size)
        .overlay(
            Circle().strokeBorder(.white.opacity(0.18), lineWidth: 0.75)
        )
    }
}
