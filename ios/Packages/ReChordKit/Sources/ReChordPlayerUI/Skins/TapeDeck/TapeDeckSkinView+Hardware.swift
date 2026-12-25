// TapeDeckSkinView — Fixed deck transport hardware (headblock, capstan, pinch roller, guides).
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

extension TapeDeckSkinView {
    // MARK: - Z-Layer 1.5: Fixed Deck Transport Hardware (Android TapeDeck.kt drawDeck parity)

    static let deckMetalLight = Color(red: 0xE9 / 255.0, green: 0xEB / 255.0, blue: 0xEF / 255.0)
    static let deckMetalMid = Color(red: 0xA9 / 255.0, green: 0xAE / 255.0, blue: 0xB6 / 255.0)
    static let deckMetalDark = Color(red: 0x5E / 255.0, green: 0x63 / 255.0, blue: 0x6B / 255.0)

    /// Executes `draw` with the tape run aligned left-to-right through `(0, 0)` at `along` in `[0, 1]`,
    /// with `+y` pointing toward the foam pressure-pad side (`runNormalSign`) and `-y` toward the head can.
    func onRun(
        ctx: GraphicsContext,
        geometry: TapeReelsGeometry,
        along: Double,
        draw: (inout GraphicsContext) -> Void
    ) {
        let at = geometry.runStart + (geometry.runEnd - geometry.runStart) * along
        let runAngle = atan2(geometry.runEnd.y - geometry.runStart.y, geometry.runEnd.x - geometry.runStart.x)
        var localCtx = ctx
        localCtx.translateBy(x: CGFloat(at.x), y: CGFloat(at.y))
        localCtx.rotate(by: .radians(runAngle))
        localCtx.scaleBy(x: 1, y: CGFloat(geometry.runNormalSign))
        draw(&localCtx)
    }

    func drawTransportHardware(
        ctx: inout GraphicsContext,
        geometry: TapeReelsGeometry,
        travelRadii: Double,
        tapePresent: Bool
    ) {
        guard geometry.radius > 1.0 else { return }

        func turnedRad(_ r: Double) -> Double {
            travelRadii * geometry.radius / max(0.5, r)
        }

        let partUnit = CGFloat(geometry.partUnit)

        // 1. Magnetic read/write head, porous felt foam pad, bronze leaf spring & magnetic shield
        onRun(ctx: ctx, geometry: geometry, along: geometry.headAlong) { localCtx in
            drawHeadAndPad(ctx: &localCtx, unit: partUnit)
        }

        // 2. Optical tape-presence sensor fork (two-jaw housing, ruby beam lenses, glowing status LED)
        onRun(ctx: ctx, geometry: geometry, along: geometry.sensorAlong) { localCtx in
            drawTapeSensor(ctx: &localCtx, unit: partUnit, tapePresent: tapePresent)
        }

        // 3. Outer steel guide rollers
        let rollerAngleRad = -turnedRad(geometry.rollerRadius)
        for roller in geometry.rollers {
            drawSteelRoller(
                ctx: &ctx,
                center: CGPoint(x: roller.x, y: roller.y),
                radius: CGFloat(geometry.rollerRadius),
                angleRad: rollerAngleRad
            )
        }

        // 4. Portrait inner guide roller (tape passes on its opposite side, so it rotates opposite)
        if !geometry.hasTransport {
            drawSteelRoller(
                ctx: &ctx,
                center: CGPoint(x: geometry.guide.x, y: geometry.guide.y),
                radius: CGFloat(geometry.guideRadius),
                angleRad: turnedRad(geometry.guideRadius)
            )
            return
        }

        // 5. Landscape rubber pinch roller (seated flush against tape run) + spinning steel hub
        if let pinch = geometry.pinch, geometry.pinchRadius > 0 {
            let pCenter = CGPoint(x: pinch.x, y: pinch.y)
            let r = CGFloat(geometry.pinchRadius)
            let shadowR = r * 1.15
            ctx.fill(
                Path(ellipseIn: CGRect(
                    x: pCenter.x - shadowR,
                    y: pCenter.y + r * 0.25 - shadowR,
                    width: shadowR * 2,
                    height: shadowR * 2
                )),
                with: .color(.black.opacity(0.40))
            )
            ctx.fill(
                Path(ellipseIn: CGRect(x: pCenter.x - r, y: pCenter.y - r, width: r * 2, height: r * 2)),
                with: .radialGradient(
                    Gradient(stops: [
                        .init(color: Color(red: 0x3A / 255.0, green: 0x3B / 255.0, blue: 0x40 / 255.0), location: 0.0),
                        .init(color: Color(red: 0x18 / 255.0, green: 0x18 / 255.0, blue: 0x1B / 255.0), location: 0.7),
                        .init(color: Color(red: 0x0B / 255.0, green: 0x0B / 255.0, blue: 0x0D / 255.0), location: 1.0),
                    ]),
                    center: CGPoint(x: pCenter.x - r * 0.30, y: pCenter.y - r * 0.30),
                    startRadius: 0,
                    endRadius: max(1, r * 1.20)
                )
            )
            drawSteelRoller(
                ctx: &ctx,
                center: pCenter,
                radius: r * 0.38,
                angleRad: turnedRad(geometry.pinchRadius)
            )
        }

        // 6. Landscape steel capstan shaft
        if let capstan = geometry.capstan, geometry.capstanRadius > 0 {
            drawSteelRoller(
                ctx: &ctx,
                center: CGPoint(x: capstan.x, y: capstan.y),
                radius: CGFloat(geometry.capstanRadius),
                angleRad: 0.0
            )
        }
    }

    /// Magnetic read/write head with opposite felt foam pressure pad, bowed bronze leaf spring,
    /// and bent steel magnetic shield plate (Android `TapeDeck.kt` `drawHeadAndPad` parity).
    func drawHeadAndPad(ctx: inout GraphicsContext, unit u: CGFloat) {
        guard u > 0.5 else { return }

        let shade: GraphicsContext.Shading = .color(.black.opacity(0.40))
        let shieldPlate: GraphicsContext.Shading = .linearGradient(
            Gradient(colors: [
                Color(red: 0x17 / 255.0, green: 0x18 / 255.0, blue: 0x1B / 255.0),
                Color(red: 0x2A / 255.0, green: 0x2C / 255.0, blue: 0x31 / 255.0),
            ]),
            startPoint: CGPoint(x: 0, y: 0),
            endPoint: CGPoint(x: 0, y: max(1, 0.12 * u))
        )
        let headSteel: GraphicsContext.Shading = .linearGradient(
            Gradient(stops: [
                .init(color: Self.deckMetalMid, location: 0.0),
                .init(color: Self.deckMetalLight, location: 0.35),
                .init(color: Self.deckMetalMid, location: 0.70),
                .init(color: Self.deckMetalDark, location: 1.0),
            ]),
            startPoint: CGPoint(x: -0.17 * u, y: 0),
            endPoint: CGPoint(x: 0.17 * u, y: 0)
        )
        let foamPad: GraphicsContext.Shading = .linearGradient(
            Gradient(colors: [
                Color(red: 0xE9 / 255.0, green: 0xDD / 255.0, blue: 0xBF / 255.0),
                Color(red: 0xB9 / 255.0, green: 0xA6 / 255.0, blue: 0x7F / 255.0),
            ]),
            startPoint: CGPoint(x: 0, y: 0),
            endPoint: CGPoint(x: 0, y: max(1, 0.07 * u))
        )
        let headCan: GraphicsContext.Shading = .linearGradient(
            Gradient(stops: [
                .init(color: Self.deckMetalMid, location: 0.0),
                .init(color: Self.deckMetalDark, location: 0.60),
                .init(color: Color(red: 0x26 / 255.0, green: 0x27 / 255.0, blue: 0x2B / 255.0), location: 1.0),
            ]),
            startPoint: CGPoint(x: 0, y: -0.17 * u),
            endPoint: CGPoint(x: 0, y: -0.02 * u)
        )
        let headFace: GraphicsContext.Shading = .linearGradient(
            Gradient(stops: [
                .init(color: Self.deckMetalMid, location: 0.0),
                .init(color: .white, location: 0.50),
                .init(color: Self.deckMetalMid, location: 1.0),
            ]),
            startPoint: CGPoint(x: -0.10 * u, y: 0),
            endPoint: CGPoint(x: 0.10 * u, y: 0)
        )

        func box(_ l: CGFloat, _ t: CGFloat, _ w: CGFloat, _ h: CGFloat, _ shading: GraphicsContext.Shading, corner: CGFloat) {
            ctx.fill(
                Path(roundedRect: CGRect(x: l * u, y: t * u, width: w * u, height: h * u), cornerRadius: corner * u),
                with: shading
            )
        }

        // Magnetic shield: shadowed backplate with bent steel bar and side arms framing the pad
        box(-0.175, 0.030, 0.350, 0.115, shade, corner: 0.020)
        box(-0.170, 0.035, 0.340, 0.090, shieldPlate, corner: 0.015)
        box(-0.170, 0.105, 0.340, 0.025, headSteel, corner: 0.010)
        box(-0.170, 0.030, 0.022, 0.100, headSteel, corner: 0.008)
        box(0.148, 0.030, 0.022, 0.100, headSteel, corner: 0.008)

        // Bowed bronze leaf spring pressing the foam pad toward the tape
        var spring = Path()
        spring.move(to: CGPoint(x: -0.145 * u, y: 0.095 * u))
        spring.addQuadCurve(
            to: CGPoint(x: 0.145 * u, y: 0.095 * u),
            control: CGPoint(x: 0, y: 0.055 * u)
        )
        ctx.stroke(
            spring,
            with: .color(Color(red: 0xC9 / 255.0, green: 0x8B / 255.0, blue: 0x4A / 255.0)),
            style: StrokeStyle(lineWidth: max(1.0, 0.016 * u), lineCap: .round)
        )

        // Cream/tan porous felt foam pad
        box(-0.075, 0.0, 0.150, 0.070, foamPad, corner: 0.014)
        let poreColor = Color(red: 0x8C / 255.0, green: 0x7A / 255.0, blue: 0x56 / 255.0, opacity: 0.75)
        let poreR = 0.0055 * u
        for i in 0..<12 {
            let px = (-0.062 + CGFloat(i % 6) * 0.025 + CGFloat(i / 6) * 0.008) * u
            let py = (0.030 + CGFloat(i / 6) * 0.020 + CGFloat(i % 2) * 0.006) * u
            ctx.fill(
                Path(ellipseIn: CGRect(x: px - poreR, y: py - poreR, width: poreR * 2, height: poreR * 2)),
                with: .color(poreColor)
            )
        }

        // Magnetic head: brushed metal can, polished read face, center read gap, and 2 mounting screws
        box(-0.135, -0.165, 0.270, 0.170, shade, corner: 0.030)
        box(-0.130, -0.170, 0.260, 0.150, headCan, corner: 0.025)
        box(-0.100, -0.055, 0.200, 0.055, headFace, corner: 0.020)

        var gapLine = Path()
        gapLine.move(to: CGPoint(x: 0, y: -0.055 * u))
        gapLine.addLine(to: .zero)
        ctx.stroke(
            gapLine,
            with: .color(Color(red: 0x1A / 255.0, green: 0x1B / 255.0, blue: 0x1F / 255.0)),
            lineWidth: max(1.0, 0.010 * u)
        )

        let screwOuterR = 0.016 * u
        let screwInnerR = 0.007 * u
        let screwSlotColor = Color(red: 0x3A / 255.0, green: 0x3C / 255.0, blue: 0x42 / 255.0)
        for sx in [-0.085 * u, 0.085 * u] {
            let sy = -0.125 * u
            ctx.fill(
                Path(ellipseIn: CGRect(x: sx - screwOuterR, y: sy - screwOuterR, width: screwOuterR * 2, height: screwOuterR * 2)),
                with: .color(Self.deckMetalLight)
            )
            ctx.fill(
                Path(ellipseIn: CGRect(x: sx - screwInnerR, y: sy - screwInnerR, width: screwInnerR * 2, height: screwInnerR * 2)),
                with: .color(screwSlotColor)
            )
        }
    }

    /// Optical tape-presence sensor: dark two-jaw fork framing the tape, ruby optical lenses on
    /// either side of the tape path, and a glowing green indicator LED (Android `drawTapeSensor` parity).
    func drawTapeSensor(ctx: inout GraphicsContext, unit u: CGFloat, tapePresent: Bool) {
        guard u > 0.5 else { return }

        let w = 0.13 * u
        let corner = 0.018 * u
        let bodyShading: GraphicsContext.Shading = .linearGradient(
            Gradient(colors: [
                Color(red: 0x45 / 255.0, green: 0x47 / 255.0, blue: 0x4E / 255.0),
                Color(red: 0x17 / 255.0, green: 0x18 / 255.0, blue: 0x1B / 255.0),
            ]),
            startPoint: CGPoint(x: 0, y: -0.14 * u),
            endPoint: CGPoint(x: 0, y: 0.09 * u)
        )

        // Fork drop shadow and opposing jaws (tape passes through the -0.03u...+0.03u slot)
        ctx.fill(
            Path(roundedRect: CGRect(x: -w * 0.54, y: -0.135 * u, width: w * 1.08, height: 0.235 * u), cornerRadius: corner),
            with: .color(.black.opacity(0.40))
        )
        ctx.fill(
            Path(roundedRect: CGRect(x: -w * 0.5, y: -0.14 * u, width: w, height: 0.11 * u), cornerRadius: corner),
            with: bodyShading
        )
        ctx.fill(
            Path(roundedRect: CGRect(x: -w * 0.5, y: 0.03 * u, width: w, height: 0.06 * u), cornerRadius: corner),
            with: bodyShading
        )

        // Opposing ruby optical beam lenses facing the tape
        let lensColor = Color(red: 0x7A / 255.0, green: 0x2B / 255.0, blue: 0x2B / 255.0)
        let lensR = 0.014 * u
        for ly in [-0.036 * u, 0.036 * u] {
            ctx.fill(
                Path(ellipseIn: CGRect(x: -lensR, y: ly - lensR, width: lensR * 2, height: lensR * 2)),
                with: .color(lensColor)
            )
        }

        // Optical status lamp + soft green radial halo when tape is threaded in the sensor
        let lamp = CGPoint(x: 0, y: -0.095 * u)
        if tapePresent {
            let glowR = 0.07 * u
            ctx.fill(
                Path(ellipseIn: CGRect(x: lamp.x - glowR, y: lamp.y - glowR, width: glowR * 2, height: glowR * 2)),
                with: .radialGradient(
                    Gradient(colors: [
                        Color(red: 0x59 / 255.0, green: 0xF0 / 255.0, blue: 0x8A / 255.0, opacity: 0.60),
                        .clear,
                    ]),
                    center: lamp,
                    startRadius: 0,
                    endRadius: max(1, glowR)
                )
            )
        }
        let lampR = 0.02 * u
        let lampColor = tapePresent
            ? Color(red: 0x7C / 255.0, green: 0xF7 / 255.0, blue: 0xA3 / 255.0)
            : Color(red: 0x2B / 255.0, green: 0x4A / 255.0, blue: 0x35 / 255.0)
        ctx.fill(
            Path(ellipseIn: CGRect(x: lamp.x - lampR, y: lamp.y - lampR, width: lampR * 2, height: lampR * 2)),
            with: .color(lampColor)
        )
    }

    /// Polished steel roller with soft drop shadow, radial metallic shading, 3 rotating index marks,
    /// and a dark center axle (Android `TapeDeck.kt` `drawSteelRoller` parity).
    func drawSteelRoller(
        ctx: inout GraphicsContext,
        center: CGPoint,
        radius: CGFloat,
        angleRad: Double
    ) {
        guard radius > 0.5 else { return }
        let r = radius
        let shadowR = r * 1.25
        ctx.fill(
            Path(ellipseIn: CGRect(
                x: center.x - shadowR,
                y: center.y + r * 0.30 - shadowR,
                width: shadowR * 2,
                height: shadowR * 2
            )),
            with: .color(.black.opacity(0.40))
        )

        let rect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
        ctx.fill(
            Path(ellipseIn: rect),
            with: .radialGradient(
                Gradient(stops: [
                    .init(color: Self.deckMetalLight, location: 0.0),
                    .init(color: Self.deckMetalMid, location: 0.60),
                    .init(color: Self.deckMetalDark, location: 1.0),
                ]),
                center: CGPoint(x: center.x - r * 0.30, y: center.y - r * 0.30),
                startRadius: 0,
                endRadius: max(1, r * 1.20)
            )
        )

        let notchR = r * 0.13
        for i in 0..<3 {
            let a = angleRad + Double(i) * (2.0 * .pi / 3.0)
            let nx = center.x + CGFloat(cos(a)) * (r * 0.64)
            let ny = center.y + CGFloat(sin(a)) * (r * 0.64)
            ctx.fill(
                Path(ellipseIn: CGRect(x: nx - notchR, y: ny - notchR, width: notchR * 2, height: notchR * 2)),
                with: .color(Self.deckMetalDark)
            )
        }

        let axleR = r * 0.30
        ctx.fill(
            Path(ellipseIn: CGRect(x: center.x - axleR, y: center.y - axleR, width: axleR * 2, height: axleR * 2)),
            with: .color(Color(red: 0x1A / 255.0, green: 0x1B / 255.0, blue: 0x1F / 255.0))
        )
    }

    func formatTime(_ seconds: Double) -> String {
        let total = ReChordSafeMath.safeRoundedInt(seconds, min: 0, max: 359_999)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
