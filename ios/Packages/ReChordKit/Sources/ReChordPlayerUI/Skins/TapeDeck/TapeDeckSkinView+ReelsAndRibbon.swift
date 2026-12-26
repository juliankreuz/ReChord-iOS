// TapeDeckSkinView — Chassis details, machined 3-spoke NAB reels & magnetic tape ribbon.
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

struct TapeReelFlangeMaskShape: Shape {
    let hubRadius: CGFloat
    let reelRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        let r = min(rect.width, rect.height) * 0.5
        guard r > 4 else { return Path() }
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let outerRect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
        var path = Path()
        path.addEllipse(in: outerRect)
        let innerCutR = hubRadius * 1.18
        let outerCutR = min(r - 1.0, reelRadius * 0.86)
        guard outerCutR > innerCutR + 2 else { return path }
        let halfSpan = 0.42
        for spoke in 0..<3 {
            let midAngle = Double(spoke) * (2.0 * .pi / 3.0)
            let a0 = midAngle - halfSpan
            let a1 = midAngle + halfSpan
            var window = Path()
            window.addArc(center: center, radius: outerCutR, startAngle: .radians(a0), endAngle: .radians(a1), clockwise: false)
            window.addArc(center: center, radius: innerCutR, startAngle: .radians(a1 - 0.06), endAngle: .radians(a0 + 0.06), clockwise: true)
            window.closeSubpath()
            path.addPath(window)
        }
        return path
    }
}

extension TapeDeckSkinView {
    // MARK: - Z-Layer 1: Deck Chassis Details

    func drawChassisDetails(
        ctx: inout GraphicsContext,
        size: CGSize,
        geometry: TapeReelsGeometry
    ) {
        guard geometry.radius > 4 else { return }
        // Subtle recessed spindle well halos beneath each reel
        for center in [geometry.supply, geometry.takeUp] {
            let wellR = CGFloat(geometry.radius * 1.03)
            let rect = CGRect(
                x: CGFloat(center.x) - wellR,
                y: CGFloat(center.y) - wellR,
                width: wellR * 2,
                height: wellR * 2
            )
            ctx.stroke(Path(ellipseIn: rect), with: .color(.white.opacity(0.05)), lineWidth: 1.0)
        }
    }

    // MARK: - Z-Layer 2: Machined 3-Spoke NAB Reel + Rotating Spiral Oxide Tape Pack

    func drawReelPack(
        ctx: inout GraphicsContext,
        center: CGPoint,
        radius: CGFloat,
        hubRadius: CGFloat,
        packRadius: CGFloat,
        angleDeg: Double,
        mirrorForTakeUp: Bool,
        woundTexture: CGImage?,
        palette: TapeDeckFinishPalette
    ) {
        guard radius > 1, packRadius > 0.5 else { return }
        let outerRect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        let outerPath = Path(ellipseIn: outerRect)

        // Baked radial drop shadow under flange (zero per-frame Gaussian blur pass!)
        let shadowR = radius * 1.12
        let shadowCenter = CGPoint(x: center.x + 2, y: center.y + radius * 0.05 + 4)
        let shadowRect = CGRect(
            x: shadowCenter.x - shadowR,
            y: shadowCenter.y - shadowR,
            width: shadowR * 2,
            height: shadowR * 2
        )
        ctx.fill(
            Path(ellipseIn: shadowRect),
            with: .radialGradient(
                Gradient(stops: [
                    .init(color: .black.opacity(0.46), location: 0.72),
                    .init(color: .black.opacity(0.22), location: 0.87),
                    .init(color: .clear, location: 1.0),
                ]),
                center: shadowCenter,
                startRadius: 0,
                endRadius: shadowR
            )
        )

        // Back flange plate (visible through the 3 radial cutouts)
        ctx.fill(outerPath, with: .color(Color(white: 0.05)))

        // Soft shadow cast by the thick tape pack onto the back flange
        let rim = max(1.0, radius * 0.012)
        let packShadowR = packRadius + rim * 2.0
        ctx.fill(
            Path(ellipseIn: CGRect(
                x: center.x - packShadowR,
                y: center.y + rim - packShadowR,
                width: packShadowR * 2,
                height: packShadowR * 2
            )),
            with: .color(.black.opacity(0.55))
        )

        let packRect = CGRect(
            x: center.x - packRadius,
            y: center.y - packRadius,
            width: packRadius * 2,
            height: packRadius * 2
        )
        let packPath = Path(ellipseIn: packRect)

        // Pre-rasterized 28-turn Archimedean spiral oxide texture rotated with the reel
        if let woundTexture {
            var rotated = ctx
            rotated.clip(to: packPath)
            rotated.translateBy(x: center.x, y: center.y)
            rotated.rotate(by: .degrees(angleDeg))
            if mirrorForTakeUp {
                rotated.scaleBy(x: 1.0, y: -1.0)
            }
            let drawRect = CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2)
            rotated.draw(Image(decorative: woundTexture, scale: 1.0), in: drawRect)
        } else {
            ctx.fill(
                packPath,
                with: .radialGradient(
                    Gradient(colors: [
                        Color(red: 0.16, green: 0.10, blue: 0.08),
                        Color(red: 0.09, green: 0.06, blue: 0.05),
                        Color(red: 0.14, green: 0.09, blue: 0.07),
                    ]),
                    center: center,
                    startRadius: hubRadius,
                    endRadius: max(hubRadius + 1, packRadius)
                )
            )
        }

        // Stationary overhead sheen across the rotating oxide pack (light stays fixed in space)
        ctx.fill(
            packPath,
            with: .conicGradient(
                Gradient(stops: [
                    .init(color: .clear, location: 0.00),
                    .init(color: Color(red: 1.0, green: 0.90, blue: 0.78, opacity: 0.16), location: 0.12),
                    .init(color: .clear, location: 0.25),
                    .init(color: .clear, location: 0.50),
                    .init(color: Color(red: 1.0, green: 0.90, blue: 0.78, opacity: 0.11), location: 0.62),
                    .init(color: .clear, location: 0.75),
                    .init(color: .clear, location: 1.00),
                ]),
                center: center,
                angle: .degrees(-35)
            )
        )

        // Outermost wound turn rim matching the loose magnetic tape ribbon's color & thickness
        let tapeWidth = max(1.8, radius * CGFloat(TapeReelsGeometry.tapeThicknessFraction))
        let rimR = max(0.5, packRadius - tapeWidth * 0.5)
        let rimRect = CGRect(x: center.x - rimR, y: center.y - rimR, width: rimR * 2, height: rimR * 2)
        ctx.stroke(Path(ellipseIn: rimRect), with: .color(.black.opacity(0.45)), lineWidth: tapeWidth * 1.45)
        ctx.stroke(Path(ellipseIn: rimRect), with: .color(palette.tapeMid), lineWidth: tapeWidth)
    }

    func drawReelFlange(
        ctx: inout GraphicsContext,
        center: CGPoint,
        radius: CGFloat,
        hubRadius: CGFloat,
        angleDeg: Double,
        palette: TapeDeckFinishPalette,
        cover: TapeReelCover = .center
    ) {
        guard radius.isFinite, radius > 4, hubRadius.isFinite, hubRadius > 2 else { return }
        let outerRect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        let outerPath = Path(ellipseIn: outerRect)

        // Front machined aluminum flange with 3 classic NAB trapezoid window cutouts (omitted in .full cover mode)
        let angleRad = angleDeg * .pi / 180.0
        var flangePath = Path()
        flangePath.addEllipse(in: outerRect)

        if cover != .full {
            let innerCutR = hubRadius * 1.18
            let outerCutR = radius * 0.86
            let halfSpan = 0.42 // radians per window (~48° wide cutout)
            if outerCutR > innerCutR + 2 {
                for spoke in 0..<3 {
                    let midAngle = angleRad + Double(spoke) * (2.0 * .pi / 3.0)
                    let a0 = midAngle - halfSpan
                    let a1 = midAngle + halfSpan
                    var window = Path()
                    window.addArc(
                        center: center,
                        radius: outerCutR,
                        startAngle: .radians(a0),
                        endAngle: .radians(a1),
                        clockwise: false
                    )
                    window.addArc(
                        center: center,
                        radius: innerCutR,
                        startAngle: .radians(a1 - 0.06),
                        endAngle: .radians(a0 + 0.06),
                        clockwise: true
                    )
                    window.closeSubpath()
                    flangePath.addPath(window)
                }
            }
        }

        // Brushed metallic fill with anisotropic sheen
        ctx.fill(
            flangePath,
            with: .conicGradient(
                Gradient(stops: [
                    .init(color: palette.base, location: 0.0),
                    .init(color: palette.highlight, location: 0.14),
                    .init(color: palette.shadow, location: 0.34),
                    .init(color: palette.base, location: 0.50),
                    .init(color: palette.highlight, location: 0.64),
                    .init(color: palette.shadow, location: 0.84),
                    .init(color: palette.base, location: 1.0),
                ]),
                center: center,
                angle: .degrees(-30)
            ),
            style: FillStyle(eoFill: true)
        )

        // Machined outer bezel & cutout edge highlights
        ctx.stroke(outerPath, with: .color(.white.opacity(0.26)), lineWidth: 1.2)
        let innerBezelRect = outerRect.insetBy(dx: 2.0, dy: 2.0)
        if !innerBezelRect.isNull, innerBezelRect.width > 0, innerBezelRect.height > 0 {
            ctx.stroke(Path(ellipseIn: innerBezelRect), with: .color(.black.opacity(0.28)), lineWidth: 0.8)
        }

        // NAB precision hub clamp & 3 locking bolts rotating with the reel
        let hubRect = CGRect(x: center.x - hubRadius, y: center.y - hubRadius, width: hubRadius * 2, height: hubRadius * 2)
        ctx.fill(
            Path(ellipseIn: hubRect),
            with: .radialGradient(
                Gradient(colors: [palette.hubHighlight, palette.hubBase, Color(white: 0.10)]),
                center: CGPoint(x: center.x - hubRadius * 0.2, y: center.y - hubRadius * 0.2),
                startRadius: 2,
                endRadius: max(3, hubRadius)
            )
        )
        ctx.stroke(Path(ellipseIn: hubRect), with: .color(.white.opacity(0.24)), lineWidth: 1.0)

        let boltOrbit = hubRadius * 0.62
        let boltR = max(2.2, hubRadius * 0.11)
        for b in 0..<3 {
            let ba = angleRad + Double(b) * (2.0 * .pi / 3.0) + (.pi / 3.0)
            let bx = center.x + cos(ba) * boltOrbit
            let by = center.y + sin(ba) * boltOrbit
            let bRect = CGRect(x: bx - boltR, y: by - boltR, width: boltR * 2, height: boltR * 2)
            ctx.fill(Path(ellipseIn: bRect), with: .color(Color(white: 0.16)))
            ctx.stroke(Path(ellipseIn: bRect), with: .color(.white.opacity(0.38)), lineWidth: 0.7)
        }

        // Center trident spindle hole
        let spindleR = max(4.0, hubRadius * 0.24)
        let spRect = CGRect(x: center.x - spindleR, y: center.y - spindleR, width: spindleR * 2, height: spindleR * 2)
        ctx.fill(Path(ellipseIn: spRect), with: .color(Color(white: 0.05)))
        ctx.stroke(Path(ellipseIn: spRect), with: .color(.white.opacity(0.32)), lineWidth: 1.0)
    }

    /// Draws the glossy metallic bezel and rotating 3-prong NAB spindle lock over reel album art
    /// so the cover sits physically recessed inside the reel (Android `TapeDeck.kt` parity).
    func drawSupplyArtworkHubOverlay(
        ctx: inout GraphicsContext,
        center: CGPoint,
        hubRadius: CGFloat,
        angleDeg: Double,
        coverRadius: CGFloat? = nil,
        reelRadius: CGFloat? = nil,
        clipToCutouts: Bool = false
    ) {
        guard hubRadius.isFinite, hubRadius > 2 else { return }
        let angleRad = angleDeg * .pi / 180.0
        let bezelR = coverRadius ?? hubRadius
        guard bezelR.isFinite, bezelR > 2 else { return }
        let hubRect = CGRect(x: center.x - bezelR, y: center.y - bezelR, width: bezelR * 2, height: bezelR * 2)

        // Subtle overhead specular wash over hub/flange artwork (masked around open NAB cutouts in Whole reel mode)
        let washPath: Path
        if clipToCutouts, let reelR = reelRadius, reelR > hubRadius + 4 {
            var p = Path()
            p.addEllipse(in: hubRect)
            let innerCutR = hubRadius * 1.18
            let outerCutR = min(bezelR - 1.0, reelR * 0.86)
            if outerCutR > innerCutR + 2 {
                let halfSpan = 0.42
                for spoke in 0..<3 {
                    let midAngle = angleRad + Double(spoke) * (2.0 * .pi / 3.0)
                    let a0 = midAngle - halfSpan
                    let a1 = midAngle + halfSpan
                    var window = Path()
                    window.addArc(center: center, radius: outerCutR, startAngle: .radians(a0), endAngle: .radians(a1), clockwise: false)
                    window.addArc(center: center, radius: innerCutR, startAngle: .radians(a1 - 0.06), endAngle: .radians(a0 + 0.06), clockwise: true)
                    window.closeSubpath()
                    p.addPath(window)
                }
            }
            washPath = p
        } else {
            washPath = Path(ellipseIn: hubRect)
        }
        ctx.fill(
            washPath,
            with: .radialGradient(
                Gradient(stops: [
                    .init(color: .white.opacity(0.14), location: 0.0),
                    .init(color: .clear, location: 0.52),
                    .init(color: .black.opacity(0.28), location: 1.0),
                ]),
                center: CGPoint(x: center.x - bezelR * 0.24, y: center.y - bezelR * 0.24),
                startRadius: 1,
                endRadius: max(2, bezelR)
            ),
            style: FillStyle(eoFill: clipToCutouts)
        )

        // Crisp machined outer bezel ring around artwork label
        ctx.stroke(Path(ellipseIn: hubRect), with: .color(.black.opacity(0.42)), lineWidth: 2.0)
        let insetHubRect = hubRect.insetBy(dx: 0.9, dy: 0.9)
        if !insetHubRect.isNull, insetHubRect.width > 0, insetHubRect.height > 0 {
            ctx.stroke(Path(ellipseIn: insetHubRect), with: .color(.white.opacity(0.34)), lineWidth: 0.9)
        }

        // Rotating 3-prong NAB metal spindle in the center (matches Android TapeDeck.kt)
        let spindleR = max(5.0, hubRadius * 0.23)
        let prongLength = spindleR * 1.42
        let prongWidth = max(2.2, spindleR * 0.34)
        for p in 0..<3 {
            let a = angleRad + Double(p) * (2.0 * .pi / 3.0)
            var prong = Path(roundedRect: CGRect(x: 0, y: -prongWidth * 0.5, width: prongLength, height: prongWidth), cornerRadius: prongWidth * 0.4)
            let t = CGAffineTransform(translationX: center.x, y: center.y).rotated(by: a)
            prong = prong.applying(t)
            ctx.fill(prong, with: .color(Color(white: 0.78)))
            ctx.stroke(prong, with: .color(.black.opacity(0.45)), lineWidth: 0.6)
        }

        let spRect = CGRect(x: center.x - spindleR, y: center.y - spindleR, width: spindleR * 2, height: spindleR * 2)
        ctx.fill(
            Path(ellipseIn: spRect),
            with: .radialGradient(
                Gradient(colors: [Color(white: 0.86), Color(white: 0.38), Color(white: 0.14)]),
                center: CGPoint(x: center.x - spindleR * 0.25, y: center.y - spindleR * 0.25),
                startRadius: 0.5,
                endRadius: spindleR
            )
        )
        ctx.stroke(Path(ellipseIn: spRect), with: .color(.black.opacity(0.55)), lineWidth: 0.9)

        let innerHoleR = max(2.2, spindleR * 0.42)
        let innerRect = CGRect(x: center.x - innerHoleR, y: center.y - innerHoleR, width: innerHoleR * 2, height: innerHoleR * 2)
        ctx.fill(Path(ellipseIn: innerRect), with: .color(Color(white: 0.06)))
    }

    // MARK: - Z-Layer 3: Continuous Wrapped Magnetic Tape Ribbon with Rolling Specular Glints

    func drawTapeRibbon(
        ctx: inout GraphicsContext,
        geometry: TapeReelsGeometry,
        progress: Double,
        travelRadii: Double,
        palette: TapeDeckFinishPalette
    ) {
        guard let spec = geometry.continuousTapePath(progress: progress) else { return }

        var tapePath = Path()
        // 1. Supply reel wrap: 359° CCW ending right at the supply exit tangent point.
        // In SwiftUI Y-down screen coordinates, `clockwise: true` decreases angle (visual CCW).
        tapePath.addArc(
            center: CGPoint(x: spec.supplyCenter.x, y: spec.supplyCenter.y),
            radius: CGFloat(spec.supplyTurnRadius),
            startAngle: .degrees(spec.supplyWrapStartDeg),
            endAngle: .degrees(spec.supplyWrapStartDeg + spec.supplyWrapSweepDeg),
            clockwise: spec.supplyWrapSweepDeg < 0
        )

        // 2. Guide rollers & capstan pass-through steps along the transport path
        for step in spec.steps {
            switch step {
            case .passThrough(let pt):
                tapePath.addLine(to: CGPoint(x: pt.x, y: pt.y))
            case .rollerArc(let center, let radius, _, _, let startAngleDeg, let sweepAngleDeg):
                tapePath.addArc(
                    center: CGPoint(x: center.x, y: center.y),
                    radius: CGFloat(radius),
                    startAngle: .degrees(startAngleDeg),
                    endAngle: .degrees(startAngleDeg + sweepAngleDeg),
                    clockwise: sweepAngleDeg < 0
                )
            }
        }

        // 3. Take-up reel wrap: 359° CCW starting right at the take-up entry tangent point
        tapePath.addArc(
            center: CGPoint(x: spec.takeUpCenter.x, y: spec.takeUpCenter.y),
            radius: CGFloat(spec.takeUpTurnRadius),
            startAngle: .degrees(spec.takeUpWrapStartDeg),
            endAngle: .degrees(spec.takeUpWrapStartDeg + spec.takeUpWrapSweepDeg),
            clockwise: spec.takeUpWrapSweepDeg < 0
        )

        let tapeWidth = max(2.2, CGFloat(geometry.radius * TapeReelsGeometry.tapeThicknessFraction))
        let baseStyle = StrokeStyle(lineWidth: tapeWidth, lineCap: .round, lineJoin: .round)
        let shadowStyle = StrokeStyle(lineWidth: tapeWidth * 1.45, lineCap: .round, lineJoin: .round)

        // Subtle shadow behind continuous ribbon
        ctx.stroke(
            tapePath.offsetBy(dx: 0, dy: 1.5),
            with: .color(.black.opacity(0.45)),
            style: shadowStyle
        )
        // Magnetic oxide ribbon (matches Classic brown vs Jet black tape setting)
        ctx.stroke(
            tapePath,
            with: .color(palette.tapeMid),
            style: baseStyle
        )

        // Moving specular glints along the rolling tape (Android TapeDeck.kt parity)
        let glint = CGFloat(geometry.radius * 0.22)
        let gap = CGFloat(geometry.radius * 0.33)
        let period = glint + gap
        if period.isFinite && period > 0.5 && glint >= 1.0 && gap >= 1.0 && travelRadii.isFinite {
            let rawPhase = (-CGFloat(travelRadii) * CGFloat(geometry.radius))
                .truncatingRemainder(dividingBy: period)
            let wrappedPhase = rawPhase < 0 ? rawPhase + period : rawPhase
            let quantizedSlot = ReChordSafeMath.safeInt(Double((wrappedPhase / period) * 64.0), min: 0, max: 63, default: 0) & 63
            let quantizedPhase = (CGFloat(quantizedSlot) / 64.0) * period
            let glintStyle = StrokeStyle(
                lineWidth: max(1.0, tapeWidth * 0.42),
                lineCap: .round,
                lineJoin: .round,
                dash: [glint, gap],
                dashPhase: quantizedPhase
            )
            ctx.stroke(
                tapePath,
                with: .color(palette.tapeLight.opacity(0.42)),
                style: glintStyle
            )
        }
    }

}
