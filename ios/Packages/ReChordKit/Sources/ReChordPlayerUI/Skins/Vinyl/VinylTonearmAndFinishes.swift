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

// MARK: - 16 Vinyl Finishes Palette & Swatch View (Android VinylRecord.kt resolveVinylColors 1:1)

public struct VinylFinishPalette: Sendable {
    public let base: Color
    public let tint: Color
    public let darkTint: Color
    public let accent: Color
    public let sheen: Color

    public static let defaultCustomHex = "C53C54"

    private static func lerp(_ a: Color.Resolved, _ b: Color.Resolved, _ t: Float) -> Color.Resolved {
        let k = min(1, max(0, t))
        return Color.Resolved(
            red: a.red + (b.red - a.red) * k,
            green: a.green + (b.green - a.green) * k,
            blue: a.blue + (b.blue - a.blue) * k,
            opacity: a.opacity + (b.opacity - a.opacity) * k
        )
    }

    private static func luminance(_ c: Color.Resolved) -> Float {
        0.2126 * c.red + 0.7152 * c.green + 0.0722 * c.blue
    }

    public static func resolve(
        finish: VinylFinish,
        colorMode: VinylColorMode = .black,
        customColorHex: String? = nil,
        secondaryColorHex: String? = nil,
        tintSample: ArtworkTintSample = .neutral
    ) -> VinylFinishPalette {
        if finish == .goldRecord {
            return VinylFinishPalette(
                base: Color(red: 0xC8 / 255.0, green: 0xA0 / 255.0, blue: 0x42 / 255.0),
                tint: Color(red: 0xF7 / 255.0, green: 0xE2 / 255.0, blue: 0x9C / 255.0),
                darkTint: Color(red: 0x6B / 255.0, green: 0x4E / 255.0, blue: 0x12 / 255.0),
                accent: Color(red: 0xE6 / 255.0, green: 0xC3 / 255.0, blue: 0x67 / 255.0),
                sheen: Color(red: 1.0, green: 0.94, blue: 0.72).opacity(0.36)
            )
        }

        let env = EnvironmentValues()
        let blackBase = Color(red: 0x17 / 255.0, green: 0x18 / 255.0, blue: 0x1A / 255.0).resolve(in: env)
        let darkNeutral = Color(red: 0x14 / 255.0, green: 0x14 / 255.0, blue: 0x16 / 255.0).resolve(in: env)
        let white = Color.white.resolve(in: env)
        let black = Color.black.resolve(in: env)
        let warmGold = Color(red: 0xE7 / 255.0, green: 0xD3 / 255.0, blue: 0xA3 / 255.0).resolve(in: env)

        let effectiveMode: VinylColorMode = finish == .pictureDisc ? .black : colorMode
        let rawColor: Color
        switch effectiveMode {
        case .black:
            rawColor = Color(blackBase)
        case .album:
            rawColor = tintSample.primary
        case .custom:
            rawColor = Color(hexString: customColorHex) ?? Color(hexString: defaultCustomHex) ?? Color(red: 0xC5 / 255.0, green: 0x3C / 255.0, blue: 0x54 / 255.0)
        }
        let rawR = rawColor.resolve(in: env)
        let isPureWhite = rawR.red > 0.98 && rawR.green > 0.98 && rawR.blue > 0.98
        let isNeutral = effectiveMode == .black || isPureWhite

        let baseR: Color.Resolved
        if isNeutral {
            baseR = blackBase
        } else {
            let opaqueRaw = Color.Resolved(red: rawR.red, green: rawR.green, blue: rawR.blue, opacity: 1.0)
            let darkenAmount: Float = luminance(opaqueRaw) > 0.55 ? 0.34 : 0.16
            baseR = lerp(opaqueRaw, darkNeutral, darkenAmount)
        }

        let customAccentR: Color.Resolved? = (effectiveMode == .custom)
            ? Color(hexString: secondaryColorHex)?.resolve(in: env)
            : nil

        let tintR = customAccentR ?? lerp(baseR, white, isNeutral ? 0.44 : 0.60)
        let darkTintR = lerp(baseR, black, 0.72)
        let accentR = customAccentR ?? lerp(tintR, warmGold, isNeutral ? 0.25 : 0.15)
        let sheenOpacity: Double = (finish == .metallic || finish == .shimmer) ? 0.36 : 0.24

        return VinylFinishPalette(
            base: Color(baseR),
            tint: Color(tintR),
            darkTint: Color(darkTintR),
            accent: Color(accentR),
            sheen: .white.opacity(sheenOpacity)
        )
    }
}

/// Miniature `56 pt` visual vinyl disc swatch used in `VinylAppearanceEditorView`.
public struct VinylFinishSwatch: View {
    public let finish: VinylFinish
    public let colorMode: VinylColorMode
    public let customColorHex: String?
    public let secondaryColorHex: String?
    public let tintSample: ArtworkTintSample
    public let song: Song?
    public let size: CGFloat

    @Environment(\.displayScale) private var displayScale

    public init(
        finish: VinylFinish,
        colorMode: VinylColorMode = .black,
        customColorHex: String? = nil,
        secondaryColorHex: String? = nil,
        tintSample: ArtworkTintSample = .neutral,
        song: Song? = nil,
        size: CGFloat = 56
    ) {
        self.finish = finish
        self.colorMode = colorMode
        self.customColorHex = customColorHex
        self.secondaryColorHex = secondaryColorHex
        self.tintSample = tintSample
        self.song = song
        self.size = size
    }

    public var body: some View {
        let pal = VinylFinishPalette.resolve(
            finish: finish,
            colorMode: colorMode,
            customColorHex: customColorHex,
            secondaryColorHex: secondaryColorHex,
            tintSample: tintSample
        )
        let isPictureWithArt = finish == .pictureDisc && song != nil
        let cached = VinylTextureCache.shared.discTexture(
            finish: finish,
            radius: size * 0.5,
            scale: displayScale,
            palette: pal,
            pictureGroovesOnly: isPictureWithArt
        )
        ZStack {
            if isPictureWithArt, let song {
                SongArtworkView(
                    song: song,
                    size: size,
                    cornerRadius: size * 0.5,
                    showBorder: false
                )
                .clipShape(Circle())
            }
            if let cached {
                Image(decorative: cached.image, scale: cached.scale)
                    .resizable()
                    .interpolation(.medium)
                    .frame(width: size, height: size)
            } else {
                Circle()
                    .fill(pal.base)
                    .frame(width: size, height: size)
            }
            if !isPictureWithArt {
                Circle()
                    .fill(tintSample.primary.opacity(0.65))
                    .background(Color(red: 0x2B / 255.0, green: 0x2D / 255.0, blue: 0x33 / 255.0), in: Circle())
                    .frame(width: size * 0.42, height: size * 0.42)
                    .overlay(Circle().strokeBorder(.black.opacity(0.35), lineWidth: 0.8))
            }
            Circle()
                .fill(.black)
                .frame(width: size * 0.09, height: size * 0.09)
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }
}
