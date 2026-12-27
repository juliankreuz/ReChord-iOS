// SpeakerSkinView — Speaker finish swatch & one-shot static chassis/cone rasterization canvases.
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

// MARK: - Speaker Finish Swatch (1:1 Android `SpeakerFinishSwatch` for Appearance Editor Tiles)

/// Miniature centered speaker rendered with exact cast frame, 8 screws, rubber surround, 14-ridge cone finish,
/// metallic bezel, and dark center cap (matches Android `SpeakerFinishSwatch` in `SpeakerDriver.kt`).
public struct SpeakerFinishSwatch: View {
    public let finish: SpeakerConeFinish
    public let colorMode: SpeakerColorMode
    public let customColorHex: String?
    public let tintSample: ArtworkTintSample
    public let size: CGFloat

    @Environment(\.displayScale) private var displayScale

    public init(
        finish: SpeakerConeFinish,
        colorMode: SpeakerColorMode,
        customColorHex: String? = nil,
        tintSample: ArtworkTintSample = .neutral,
        size: CGFloat = 52
    ) {
        self.finish = finish
        self.colorMode = colorMode
        self.customColorHex = customColorHex
        self.tintSample = tintSample
        self.size = size
    }

    public var body: some View {
        let palette = SpeakerVisualPalette.resolve(
            finish: finish,
            colorMode: colorMode,
            customColorHex: customColorHex,
            tintSample: tintSample
        )
        let r = size * 0.46
        let coneR = r * CGFloat(SpeakerDriverGeometry.coneFraction)
        let capR = r * CGFloat(SpeakerDriverGeometry.capFraction)
        let bezelR = capR * SpeakerLighting.bezelRatio
        let cachedChassis = SpeakerTextureCache.shared.cachedChassisBitmap(
            driverRadius: r,
            screwTurn: 0.0,
            palette: palette
        )
        let cachedCone = SpeakerTextureCache.shared.cachedConeBitmap(
            driverRadius: r,
            finish: finish,
            palette: palette
        )
        let grain = SpeakerProceduralTiles.shared.grainImage
        let weave = (cachedCone == nil && finish == .woven)
            ? SpeakerProceduralTiles.shared.weaveTile(stepPoints: 2.0, renderScale: displayScale)
            : nil

        ZStack {
            if let cachedChassis {
                Image(decorative: cachedChassis.image, scale: cachedChassis.scale)
                    .resizable()
                    .interpolation(.medium)
                    .frame(width: r * SpeakerTextureCache.chassisCanvasFactor, height: r * SpeakerTextureCache.chassisCanvasFactor)
            } else {
                SpeakerStaticChassisCanvas(
                    radius: r,
                    screwTurn: 0.0,
                    palette: palette,
                    grainImage: grain
                )
                .frame(width: r * SpeakerTextureCache.chassisCanvasFactor, height: r * SpeakerTextureCache.chassisCanvasFactor)
            }
            Canvas { ctx, canvasSize in
                let c = CGPoint(x: canvasSize.width * 0.5, y: canvasSize.height * 0.5)
                SpeakerDynamicSurroundCanvas.drawSurround(
                    ctx: &ctx,
                    center: c,
                    driverRadius: r,
                    coneRadius: coneR,
                    palette: palette,
                    push: 0.0,
                    glow: 1.0,
                    grainImage: grain
                )
            }
            if let cachedCone {
                Image(decorative: cachedCone.image, scale: cachedCone.scale)
                    .resizable()
                    .interpolation(.medium)
                    .frame(width: coneR * SpeakerTextureCache.coneCanvasFactor, height: coneR * SpeakerTextureCache.coneCanvasFactor)
            } else {
                SpeakerStaticConeCanvas(
                    coneRadius: coneR,
                    finish: finish,
                    palette: palette,
                    detailScale: 0.5,
                    grainImage: grain,
                    weaveTile: weave
                )
                .frame(width: coneR * SpeakerTextureCache.coneCanvasFactor, height: coneR * SpeakerTextureCache.coneCanvasFactor)
            }
            Canvas { ctx, canvasSize in
                let c = CGPoint(x: canvasSize.width * 0.5, y: canvasSize.height * 0.5)
                SpeakerCenterCapView.drawBezel(
                    ctx: &ctx,
                    center: c,
                    capRadius: capR,
                    bezelRadius: bezelR,
                    push: 0.0,
                    lit: 0.0,
                    glowColor: .white
                )
                let capRect = CGRect(x: c.x - capR, y: c.y - capR, width: capR * 2, height: capR * 2)
                ctx.fill(
                    Path(ellipseIn: capRect),
                    with: .linearGradient(
                        Gradient(colors: [
                            Color(red: 0x23 / 255.0, green: 0x24 / 255.0, blue: 0x2C / 255.0),
                            Color(red: 0x0A / 255.0, green: 0x0A / 255.0, blue: 0x0D / 255.0),
                        ]),
                        startPoint: CGPoint(x: c.x - capR, y: c.y - capR),
                        endPoint: CGPoint(x: c.x + capR, y: c.y + capR)
                    )
                )
            }
        }
        .frame(width: size, height: size)
        .allowsHitTesting(false)
    }
}

// MARK: - One-Shot Static Frame & Cone Rasterization Canvases (Cached in SpeakerTextureCache)

/// Cast-metal frame, brushed dual-lobe sheen, fine grain, outer/inner beveled lips, groove shadow & 8 Phillips screws
/// (exact 1:1 Android `drawSpeakerFrame` + `drawScrew`).
struct SpeakerStaticChassisCanvas: View {
    let radius: CGFloat
    let screwTurn: Double
    let palette: SpeakerVisualPalette
    let grainImage: CGImage?

    var body: some View {
        Canvas { ctx, canvasSize in
            let c = CGPoint(x: canvasSize.width * 0.5, y: canvasSize.height * 0.5)
            let r = radius
            guard r > 4 else { return }

            let outerRect = CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
            let outerPath = Path(ellipseIn: outerRect)

            // 1. Cast metal base gradient
            ctx.fill(
                outerPath,
                with: .linearGradient(
                    Gradient(colors: [palette.frameLight, palette.frameDark]),
                    startPoint: CGPoint(x: c.x - r, y: c.y - r),
                    endPoint: CGPoint(x: c.x + r, y: c.y + r)
                )
            )

            // 2. Brushed dual-lobe rim sheen (`LIGHT, AWAY`, alpha 0.08, width 50°)
            ctx.fill(
                outerPath,
                with: .conicGradient(
                    SpeakerLighting.lobeGradient(
                        peaks: [SpeakerLighting.lightAngle, SpeakerLighting.awayAngle],
                        alpha: 0.08,
                        width: 50.0
                    ),
                    center: c
                )
            )

            // 3. Fine grain overlay (alpha 0.07)
            if let grainImage {
                var grainCtx = ctx
                grainCtx.opacity = 0.07
                grainCtx.fill(outerPath, with: .tiledImage(Image(decorative: grainImage, scale: 2.0)))
            }

            // 4. Raised outer lip bevel (`r * 0.985`, stroke `r * 0.028`, light 0.26 / dark 0.50)
            let outerLipR = r * 0.985
            ctx.stroke(
                Path(ellipseIn: CGRect(x: c.x - outerLipR, y: c.y - outerLipR, width: outerLipR * 2, height: outerLipR * 2)),
                with: .conicGradient(SpeakerLighting.bevelGradient(light: 0.26, dark: 0.50), center: c),
                lineWidth: r * 0.028
            )

            // 5. Stepped inner gasket lip bevel (`r * 0.905`, stroke `r * 0.02`, light 0.16 / dark 0.40 toward AWAY)
            let innerLipR = r * 0.905
            let innerLipPath = Path(ellipseIn: CGRect(x: c.x - innerLipR, y: c.y - innerLipR, width: innerLipR * 2, height: innerLipR * 2))
            ctx.stroke(
                innerLipPath,
                with: .conicGradient(
                    SpeakerLighting.bevelGradient(light: 0.16, dark: 0.40, toward: SpeakerLighting.awayAngle),
                    center: c
                ),
                lineWidth: r * 0.02
            )

            // 6. Inner step groove shadow (`0.94 -> clear, 0.975 -> black 0.65, 1.0 -> clear`)
            ctx.fill(
                innerLipPath,
                with: .radialGradient(
                    Gradient(stops: [
                        .init(color: .clear, location: 0.94),
                        .init(color: .black.opacity(0.65), location: 0.975),
                        .init(color: .clear, location: 1.0),
                    ]),
                    center: c,
                    startRadius: 0,
                    endRadius: innerLipR
                )
            )

            // 7. 8 Phillips cross-head screws (`SPEAKER_SCREWS + screwTurn`, `dist = 0.962r`, `sr = 0.024r`)
            let screwDist = Double(r) * SpeakerDriverGeometry.screwFraction
            let sr = r * 0.024
            let screwEdgeColor = Color(red: 0x34 / 255.0, green: 0x35 / 255.0, blue: 0x3D / 255.0)
            let slotColor = Color(red: 0x1B / 255.0, green: 0x1C / 255.0, blue: 0x22 / 255.0)

            for baseDeg in SpeakerDriverGeometry.screwAngles {
                let angle = baseDeg + screwTurn
                let rad = angle * .pi / 180.0
                let at = CGPoint(
                    x: c.x + CGFloat(sin(rad) * screwDist),
                    y: c.y - CGFloat(cos(rad) * screwDist)
                )

                // Screw drop shadow (`1.18 * sr` at `+0.25, +0.35`)
                let shR = sr * 1.18
                let shCenter = CGPoint(x: at.x + sr * 0.25, y: at.y + sr * 0.35)
                ctx.fill(
                    Path(ellipseIn: CGRect(x: shCenter.x - shR, y: shCenter.y - shR, width: shR * 2, height: shR * 2)),
                    with: .color(.black.opacity(0.45))
                )

                // Metallic screw head (`white 0.95 -> screw -> #34353D` offset `-0.45, -0.45`, radius `1.6 * sr`)
                ctx.fill(
                    Path(ellipseIn: CGRect(x: at.x - sr, y: at.y - sr, width: sr * 2, height: sr * 2)),
                    with: .radialGradient(
                        Gradient(colors: [.white.opacity(0.95), palette.screw, screwEdgeColor]),
                        center: CGPoint(x: at.x - sr * 0.45, y: at.y - sr * 0.45),
                        startRadius: 0,
                        endRadius: sr * 1.6
                    )
                )

                // Cross slot turned uniquely per screw (`(angle * 1.7 + 20)°`) with lower-edge catchlight
                let turn = (angle * 1.7 + 20.0) * .pi / 180.0
                for k in 0..<2 {
                    let a = turn + Double(k) * (.pi * 0.5)
                    let dx = CGFloat(cos(a)) * sr * 0.62
                    let dy = CGFloat(sin(a)) * sr * 0.62
                    var slotPath = Path()
                    slotPath.move(to: CGPoint(x: at.x - dx, y: at.y - dy))
                    slotPath.addLine(to: CGPoint(x: at.x + dx, y: at.y + dy))
                    ctx.stroke(
                        slotPath,
                        with: .color(slotColor),
                        style: StrokeStyle(lineWidth: max(0.5, sr * 0.24), lineCap: .round)
                    )

                    var catchPath = Path()
                    let yOff = sr * 0.14
                    catchPath.move(to: CGPoint(x: at.x - dx, y: at.y - dy + yOff))
                    catchPath.addLine(to: CGPoint(x: at.x + dx, y: at.y + dy + yOff))
                    ctx.stroke(
                        catchPath,
                        with: .color(.white.opacity(0.25)),
                        lineWidth: max(0.3, sr * 0.06)
                    )
                }
            }
        }
    }
}

/// Cone surface with Paper radial fibres, 45° Woven cross-hatch, or Aluminum lathe rings + 14 raised concentric
/// ridges, directional cone sheen, and surround rim shadows (exact 1:1 Android `drawSpeakerCone`).
struct SpeakerStaticConeCanvas: View {
    let coneRadius: CGFloat
    let finish: SpeakerConeFinish
    let palette: SpeakerVisualPalette
    let detailScale: CGFloat
    let grainImage: CGImage?
    let weaveTile: (image: CGImage, scale: CGFloat)?

    var body: some View {
        Canvas { ctx, canvasSize in
            let c = CGPoint(x: canvasSize.width * 0.5, y: canvasSize.height * 0.5)
            let rc = coneRadius
            guard rc > 4 else { return }

            let capShare = SpeakerDriverGeometry.capFraction / SpeakerDriverGeometry.coneFraction
            let capR = rc * CGFloat(capShare)
            let coneRect = CGRect(x: c.x - rc, y: c.y - rc, width: rc * 2, height: rc * 2)
            let conePath = Path(ellipseIn: coneRect)

            // 1. Base cone radial gradient (`0..capShare -> coneDeep`, `1 -> cone`)
            ctx.fill(
                conePath,
                with: .radialGradient(
                    Gradient(stops: [
                        .init(color: palette.coneDeep, location: 0.0),
                        .init(color: palette.coneDeep, location: capShare),
                        .init(color: palette.cone, location: 1.0),
                    ]),
                    center: c,
                    startRadius: 0,
                    endRadius: rc
                )
            )

            // 2. Center dip darkening (`capShare -> black 0.38`, `capShare + 0.3 -> clear`)
            ctx.fill(
                conePath,
                with: .radialGradient(
                    Gradient(stops: [
                        .init(color: .black.opacity(0.38), location: capShare),
                        .init(color: .clear, location: min(1.0, capShare + 0.30)),
                    ]),
                    center: c,
                    startRadius: 0,
                    endRadius: rc
                )
            )

            // 3. Clipped cone finish texture (Paper / Woven / Aluminum)
            var clipped = ctx
            clipped.clip(to: conePath)
            switch finish {
            case .paper:
                if let grainImage {
                    var grainCtx = clipped
                    grainCtx.opacity = 0.10
                    grainCtx.fill(conePath, with: .tiledImage(Image(decorative: grainImage, scale: 2.0)))
                }
                let bezelStart = capR * SpeakerLighting.bezelRatio
                var rng = SpeakerDeterministicRNG(seed: 11)
                var lightFibres = Path()
                var darkFibres = Path()
                for i in 0..<220 {
                    let a = rng.nextDouble() * 2.0 * .pi
                    let from = bezelStart + CGFloat(rng.nextDouble()) * (rc - bezelStart) * 0.92
                    let length = CGFloat(6.0 + rng.nextDouble() * 12.0) * detailScale
                    let dx = CGFloat(cos(a))
                    let dy = CGFloat(sin(a))
                    let endR = min(from + length, rc * 0.98)
                    let startPt = CGPoint(x: c.x + dx * from, y: c.y + dy * from)
                    let endPt = CGPoint(x: c.x + dx * endR, y: c.y + dy * endR)
                    if i % 2 == 0 {
                        lightFibres.move(to: startPt)
                        lightFibres.addLine(to: endPt)
                    } else {
                        darkFibres.move(to: startPt)
                        darkFibres.addLine(to: endPt)
                    }
                }
                let fibreWidth = max(0.35, 0.6 * detailScale)
                clipped.stroke(lightFibres, with: .color(.white.opacity(0.06)), lineWidth: fibreWidth)
                clipped.stroke(darkFibres, with: .color(.black.opacity(0.10)), lineWidth: fibreWidth)

            case .woven:
                if let weaveTile {
                    clipped.fill(
                        conePath,
                        with: .tiledImage(Image(decorative: weaveTile.image, scale: weaveTile.scale))
                    )
                }
                if let grainImage {
                    var grainCtx = clipped
                    grainCtx.opacity = 0.05
                    grainCtx.fill(conePath, with: .tiledImage(Image(decorative: grainImage, scale: 2.0)))
                }

            case .aluminum:
                var ring = capR
                var isLight = true
                let step = max(1.0, 2.0 * detailScale)
                while ring < rc {
                    let ringRect = CGRect(x: c.x - ring, y: c.y - ring, width: ring * 2, height: ring * 2)
                    clipped.stroke(
                        Path(ellipseIn: ringRect),
                        with: .color((isLight ? Color.white : Color.black).opacity(0.05)),
                        lineWidth: 0.75
                    )
                    ring += step
                    isLight.toggle()
                }
            }

            // 4. 14 raised concentric ridges (ALL 3 finishes — dark shadow offset +0.8, light highlight offset -0.8)
            let ridgeStep = (rc - capR) / CGFloat(SpeakerLighting.ridgeCount + 1)
            let ridgeOffset = 0.8 * detailScale
            let ridgeLineWidth = max(0.45, ridgeStep * 0.20)
            for i in 1...SpeakerLighting.ridgeCount {
                let ring = capR + ridgeStep * CGFloat(i)
                let darkRect = CGRect(
                    x: c.x + ridgeOffset - ring,
                    y: c.y + ridgeOffset - ring,
                    width: ring * 2,
                    height: ring * 2
                )
                let lightRect = CGRect(
                    x: c.x - ridgeOffset - ring,
                    y: c.y - ridgeOffset - ring,
                    width: ring * 2,
                    height: ring * 2
                )
                ctx.stroke(Path(ellipseIn: darkRect), with: .color(.black.opacity(0.22)), lineWidth: ridgeLineWidth)
                ctx.stroke(Path(ellipseIn: lightRect), with: .color(.white.opacity(0.10)), lineWidth: ridgeLineWidth)
            }

            // 5. Cone directional sheen (4-lobe 0.30 for Aluminum, 2-lobe 0.16 for Paper & Woven)
            let sheenGradient: Gradient = finish == .aluminum
                ? SpeakerLighting.lobeGradient(
                    peaks: [
                        SpeakerLighting.lightAngle,
                        SpeakerLighting.awayAngle,
                        SpeakerLighting.lightAngle - 90.0,
                        SpeakerLighting.awayAngle - 90.0,
                    ],
                    alpha: 0.30
                )
                : SpeakerLighting.lobeGradient(
                    peaks: [SpeakerLighting.lightAngle - 5.0, SpeakerLighting.awayAngle - 5.0],
                    alpha: 0.16
                )
            ctx.fill(conePath, with: .conicGradient(sheenGradient, center: c))

            // 6. Surround shadow thrown onto the cone's outer rim
            ctx.fill(
                conePath,
                with: .radialGradient(
                    Gradient(stops: [
                        .init(color: .clear, location: 0.86),
                        .init(color: .black.opacity(0.50), location: 1.0),
                    ]),
                    center: CGPoint(x: c.x + rc * 0.04, y: c.y + rc * 0.06),
                    startRadius: 0,
                    endRadius: rc
                )
            )
            ctx.fill(
                conePath,
                with: .radialGradient(
                    Gradient(stops: [
                        .init(color: .clear, location: 0.92),
                        .init(color: .black.opacity(0.35), location: 1.0),
                    ]),
                    center: c,
                    startRadius: 0,
                    endRadius: rc
                )
            )
        }
    }
}
