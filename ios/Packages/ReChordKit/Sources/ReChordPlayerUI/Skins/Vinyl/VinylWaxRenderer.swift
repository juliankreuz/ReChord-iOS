// VinylWaxRenderer — CoreGraphics procedural renderer for all 16 Android VinylFinish pressings
// and high-contrast groove/run-out/rim-bevel overlays (1:1 Android VinylRecord.kt parity).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import CoreGraphics
import Foundation
import ReChordCore
import SwiftUI

enum VinylWaxRenderer {
    struct RGBA: Equatable, Hashable, Sendable {
        let r: CGFloat
        let g: CGFloat
        let b: CGFloat
        let a: CGFloat

        init(r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat = 1.0) {
            self.r = min(1, max(0, r))
            self.g = min(1, max(0, g))
            self.b = min(1, max(0, b))
            self.a = min(1, max(0, a))
        }

        init(_ resolved: Color.Resolved) {
            self.init(r: CGFloat(resolved.red), g: CGFloat(resolved.green), b: CGFloat(resolved.blue), a: CGFloat(resolved.opacity))
        }

        func withAlpha(_ alpha: CGFloat) -> RGBA {
            RGBA(r: r, g: g, b: b, a: alpha)
        }

        func cgColor(alphaMultiplier: CGFloat = 1.0) -> CGColor {
            CGColor(srgbRed: r, green: g, blue: b, alpha: min(1, max(0, a * alphaMultiplier)))
        }

        static func lerp(_ a: RGBA, _ b: RGBA, _ t: CGFloat) -> RGBA {
            let k = min(1, max(0, t))
            return RGBA(
                r: a.r + (b.r - a.r) * k,
                g: a.g + (b.g - a.g) * k,
                b: a.b + (b.b - a.b) * k,
                a: a.a + (b.a - a.a) * k
            )
        }

        static let white = RGBA(r: 1, g: 1, b: 1, a: 1)
        static let black = RGBA(r: 0, g: 0, b: 0, a: 1)
        static let clear = RGBA(r: 0, g: 0, b: 0, a: 0)
    }

    /// Deterministic PRNG so marbled veins, splatter flecks, and starfields remain identical across renders.
    private struct SeededRandom {
        var state: UInt64
        init(seed: Int) {
            self.state = UInt64(bitPattern: Int64(seed)) ^ 0x9E37_79B9_7F4A_7C15
            if self.state == 0 { self.state = 0x517C_C1B7_2722_0A95 }
        }
        mutating func nextFloat() -> CGFloat {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            z ^= (z >> 31)
            return CGFloat(z & 0x00FF_FFFF) / CGFloat(0x0100_0000)
        }
    }

    static func renderDisc(
        finish: VinylFinish,
        radius: CGFloat,
        scale: CGFloat,
        maxPixelSide: Int,
        base: RGBA,
        tint: RGBA,
        darkTint: RGBA,
        accent: RGBA,
        pictureGroovesOnly: Bool
    ) -> CGImage? {
        let sidePt = radius * 2.0
        guard sidePt.isFinite, sidePt > 4, scale.isFinite, scale > 0 else { return nil }
        let pixelSide = ReChordSafeMath.safeInt(
            Double((sidePt * scale).rounded(.up)),
            min: 32,
            max: max(32, maxPixelSide),
            default: 32
        )
        let actualScale = CGFloat(pixelSide) / sidePt
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let cg = CGContext(
            data: nil,
            width: pixelSide,
            height: pixelSide,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        cg.scaleBy(x: actualScale, y: actualScale)
        let center = CGPoint(x: radius, y: radius)
        let rect = CGRect(x: 0, y: 0, width: sidePt, height: sidePt)

        cg.addEllipse(in: rect)
        cg.clip()

        drawVinylWax(
            cg: cg,
            colorSpace: colorSpace,
            finish: finish,
            r: radius,
            center: center,
            base: base,
            tint: tint,
            darkTint: darkTint,
            accent: accent,
            hasPictureArtwork: pictureGroovesOnly
        )

        drawGrooveOverlay(
            cg: cg,
            colorSpace: colorSpace,
            center: center,
            r: radius,
            pictureCover: pictureGroovesOnly
        )

        return cg.makeImage()
    }

    // MARK: - Procedural Wax Rendering (Android VinylRecord.kt drawVinylWax 1:1)

    private static func drawVinylWax(
        cg: CGContext,
        colorSpace: CGColorSpace,
        finish: VinylFinish,
        r: CGFloat,
        center: CGPoint,
        base: RGBA,
        tint: RGBA,
        darkTint: RGBA,
        accent: RGBA,
        hasPictureArtwork: Bool
    ) {
        let discRect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
        let baseFill: RGBA
        switch finish {
        case .translucent: baseFill = base.withAlpha(0.42)
        case .smoked: baseFill = base.withAlpha(0.62)
        case .glitter: baseFill = base.withAlpha(0.78)
        case .pictureDisc: baseFill = hasPictureArtwork ? .clear : base
        default: baseFill = base
        }
        if baseFill.a > 0.001 {
            cg.setFillColor(baseFill.cgColor())
            cg.fillEllipse(in: discRect)
        }

        let finishOrdinal = VinylFinish.allCases.firstIndex(of: finish) ?? 0
        var rng = SeededRandom(seed: 0x5245_4348 ^ (finishOrdinal * 73))

        switch finish {
        case .plain:
            break

        case .translucent, .smoked:
            drawRadialGradient(
                cg: cg,
                colorSpace: colorSpace,
                center: center,
                radius: r,
                stops: [
                    (0.44, base.withAlpha(0.82)),
                    (0.56, tint.withAlpha(0.44)),
                    (0.82, .clear),
                    (0.96, tint.withAlpha(0.46)),
                    (1.00, base.withAlpha(0.78)),
                ]
            )
            if finish == .smoked {
                drawHazeClouds(cg: cg, colorSpace: colorSpace, center: center, r: r, isSmoked: true, tint: tint, darkTint: darkTint, accent: accent, rng: &rng)
            }

        case .marbled, .swirl:
            let isMarble = finish == .marbled
            let pathCount = isMarble ? 22 : 14
            for i in 0..<pathCount {
                let phase = rng.nextFloat() * 6.2831853
                let offset = CGFloat(i - 10) * r * (0.082 + rng.nextFloat() * 0.036)
                let amplitude = r * (0.06 + rng.nextFloat() * 0.16)
                let start = phase * 0.36 + offset / max(1, r)
                var points: [CGPoint] = []
                points.reserveCapacity(65)
                for step in 0...64 {
                    let t = CGFloat(step) / 64.0
                    if isMarble {
                        let x = (t * 2.55 - 1.275) * r
                        let y = offset + sin(t * 7.5 + phase) * amplitude + sin(t * 18.0 + phase * 1.6) * amplitude * 0.28
                        let angle = 0.52 + CGFloat(i % 3) * 0.08
                        points.append(CGPoint(
                            x: center.x + x * cos(angle) - y * sin(angle),
                            y: center.y + x * sin(angle) + y * cos(angle)
                        ))
                    } else {
                        let dist = r * (0.24 + t * 0.90) + sin(t * 8.5 + phase) * amplitude * 0.24
                        let theta = start + t * (3.5 + sin(phase))
                        points.append(polar(center, dist, theta))
                    }
                }
                let path = smoothQuadPath(points)
                let ink: RGBA
                switch i % 3 {
                case 0: ink = darkTint
                case 1: ink = tint
                default: ink = RGBA.lerp(tint, accent, 0.5)
                }
                let baseWidth: CGFloat = isMarble ? 0.008 : 0.034
                let band = r * baseWidth * CGFloat(1 + i % 4)
                cg.setLineCap(.round)
                cg.setLineJoin(.round)
                cg.addPath(path)
                cg.setStrokeColor(ink.withAlpha(0.14).cgColor())
                cg.setLineWidth(band * 2.5)
                cg.strokePath()

                cg.addPath(path)
                cg.setStrokeColor(ink.withAlpha(0.34 + CGFloat(i % 3) * 0.11).cgColor())
                cg.setLineWidth(band)
                cg.strokePath()
            }

        case .galaxy:
            cg.setFillColor(darkTint.cgColor())
            cg.fillEllipse(in: discRect)
            drawHazeClouds(cg: cg, colorSpace: colorSpace, center: center, r: r, isSmoked: false, tint: tint, darkTint: darkTint, accent: accent, rng: &rng)
            for _ in 0..<150 {
                let radial = r * (0.48 + 0.54 * rng.nextFloat())
                let pt = polar(center, radial, rng.nextFloat() * 6.2831853)
                let amount = 0.14 + rng.nextFloat()
                let starColor = amount > 0.85 ? RGBA.lerp(tint, .white, 0.75) : .white
                let dotR = r * 0.0036 * amount
                cg.setFillColor(starColor.withAlpha(min(0.9, 0.58 * amount)).cgColor())
                cg.fillEllipse(in: CGRect(x: pt.x - dotR, y: pt.y - dotR, width: dotR * 2, height: dotR * 2))
            }

        case .splatter, .glitter:
            let isGlitter = finish == .glitter
            let spotCount = isGlitter ? 150 : 110
            cg.setLineCap(.round)
            for _ in 0..<spotCount {
                let radial = r * (0.48 + 0.54 * rng.nextFloat())
                let pt = polar(center, radial, rng.nextFloat() * 6.2831853)
                let amount = 0.14 + rng.nextFloat()
                if isGlitter {
                    let sparkle = RGBA.lerp(tint, .white, 0.72).withAlpha(min(0.95, amount * 0.85))
                    let fleck = r * 0.0065 * amount
                    cg.setFillColor(sparkle.cgColor())
                    cg.fillEllipse(in: CGRect(x: pt.x - fleck, y: pt.y - fleck, width: fleck * 2, height: fleck * 2))
                    if amount > 0.82 {
                        let core = fleck * 0.45
                        cg.setFillColor(RGBA.white.withAlpha(0.75).cgColor())
                        cg.fillEllipse(in: CGRect(x: pt.x - core, y: pt.y - core, width: core * 2, height: core * 2))
                    }
                } else {
                    let ink: RGBA = amount > 0.75 ? tint : (amount > 0.45 ? accent : darkTint)
                    let angle = atan2(pt.y - center.y, pt.x - center.x)
                    let end = polar(pt, r * 0.105 * amount * amount, angle + (amount - 0.6) * 0.55)
                    cg.setStrokeColor(ink.withAlpha(0.18).cgColor())
                    cg.setLineWidth(r * 0.034 * amount)
                    cg.move(to: pt)
                    cg.addLine(to: end)
                    cg.strokePath()

                    cg.setStrokeColor(ink.withAlpha(0.82).cgColor())
                    cg.setLineWidth(r * 0.014 * amount)
                    cg.move(to: pt)
                    cg.addLine(to: end)
                    cg.strokePath()

                    let dotR = r * 0.015 * amount
                    cg.setFillColor(ink.withAlpha(0.72).cgColor())
                    cg.fillEllipse(in: CGRect(x: pt.x - dotR, y: pt.y - dotR, width: dotR * 2, height: dotR * 2))
                }
            }

        case .split:
            let seamRad = 21.0 * CGFloat.pi / 180.0
            let halfColor = RGBA.lerp(base, tint, 0.90)
            cg.setFillColor(halfColor.cgColor())
            cg.move(to: center)
            cg.addArc(center: center, radius: r, startAngle: seamRad, endAngle: seamRad + .pi, clockwise: false)
            cg.closePath()
            cg.fillPath()

            let seamA = polar(center, r, seamRad)
            let seamB = polar(center, r, seamRad + .pi)
            cg.setStrokeColor(RGBA.lerp(base, tint, 0.5).withAlpha(0.45).cgColor())
            cg.setLineWidth(r * 0.025)
            cg.move(to: seamA)
            cg.addLine(to: seamB)
            cg.strokePath()

        case .colorInColor:
            drawRadialGradient(
                cg: cg,
                colorSpace: colorSpace,
                center: center,
                radius: r,
                stops: [
                    (0.56, tint.withAlpha(0.92)),
                    (0.67, tint.withAlpha(0.78)),
                    (0.74, RGBA.lerp(tint, base, 0.5).withAlpha(0.35)),
                    (0.80, .clear),
                ]
            )

        case .shimmer:
            let stops: [(CGFloat, RGBA)] = [
                (0.00, darkTint),
                (0.25, tint.withAlpha(0.22)),
                (0.50, RGBA.lerp(tint, .white, 0.28).withAlpha(0.76)),
                (0.75, base.withAlpha(0.52)),
                (1.00, accent.withAlpha(0.46)),
            ]
            let colors = stops.map { $0.1.cgColor() } as CFArray
            let locs = stops.map { $0.0 }
            if let grad = CGGradient(colorsSpace: colorSpace, colors: colors, locations: locs) {
                cg.drawLinearGradient(
                    grad,
                    start: CGPoint(x: center.x - r, y: center.y + r),
                    end: CGPoint(x: center.x + r, y: center.y - r),
                    options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
                )
            }
            for _ in 0..<85 {
                let radial = r * (0.48 + 0.54 * rng.nextFloat())
                let pt = polar(center, radial, rng.nextFloat() * 6.2831853)
                let amount = 0.14 + rng.nextFloat()
                let dotR = r * 0.005 * amount
                cg.setFillColor(RGBA.white.withAlpha(0.24 * amount).cgColor())
                cg.fillEllipse(in: CGRect(x: pt.x - dotR, y: pt.y - dotR, width: dotR * 2, height: dotR * 2))
            }

        case .metallic:
            drawSweepDisc(
                cg: cg,
                center: center,
                r: r,
                stops: [
                    (0.00, darkTint),
                    (0.12, tint),
                    (0.22, RGBA.lerp(tint, .white, 0.35)),
                    (0.30, base),
                    (0.42, darkTint),
                    (0.60, tint),
                    (0.72, RGBA.lerp(tint, .white, 0.30)),
                    (0.82, base),
                    (1.00, darkTint),
                ]
            )

        case .pinwheel:
            let wedges = 12
            let sweep = (2.0 * CGFloat.pi) / CGFloat(wedges)
            let overlap: CGFloat = 0.6 * .pi / 180.0
            for i in 0..<wedges {
                let col = i % 2 == 0 ? base : RGBA.lerp(base, tint, 0.88)
                let start = CGFloat(i) * sweep
                cg.setFillColor(col.cgColor())
                cg.move(to: center)
                cg.addArc(center: center, radius: r, startAngle: start, endAngle: start + sweep + overlap, clockwise: false)
                cg.closePath()
                cg.fillPath()
            }

        case .triColor:
            let c1 = base
            let c2 = RGBA.lerp(base, tint, 0.86)
            let c3 = RGBA.lerp(darkTint, accent, 0.58)
            let deg = CGFloat.pi / 180.0
            let sectors: [(RGBA, CGFloat)] = [(c1, -30 * deg), (c2, 90 * deg), (c3, 210 * deg)]
            for (col, start) in sectors {
                cg.setFillColor(col.cgColor())
                cg.move(to: center)
                cg.addArc(center: center, radius: r, startAngle: start, endAngle: start + 120.8 * deg, clockwise: false)
                cg.closePath()
                cg.fillPath()
            }

        case .goldRecord:
            let paleGold1 = RGBA(r: 1.0, g: 0xF4 / 255.0, b: 0xC8 / 255.0)
            let paleGold2 = RGBA(r: 1.0, g: 0xF0 / 255.0, b: 0xB8 / 255.0)
            drawSweepDisc(
                cg: cg,
                center: center,
                r: r,
                stops: [
                    (0.00, darkTint),
                    (0.11, base),
                    (0.22, tint),
                    (0.31, paleGold1),
                    (0.41, base),
                    (0.52, darkTint),
                    (0.64, base),
                    (0.75, tint),
                    (0.83, paleGold2),
                    (0.92, base),
                    (1.00, darkTint),
                ]
            )

        case .pictureDisc:
            let ringR = r * 0.985
            cg.setStrokeColor(RGBA.white.withAlpha(0.12).cgColor())
            cg.setLineWidth(r * 0.03)
            cg.strokeEllipse(in: CGRect(x: center.x - ringR, y: center.y - ringR, width: ringR * 2, height: ringR * 2))
        }
    }

    // MARK: - Groove, Band-Gap, Run-Out & Rim Bevel Overlay (Android drawGrooveOverlay 1:1)

    private static func drawGrooveOverlay(
        cg: CGContext,
        colorSpace: CGColorSpace,
        center: CGPoint,
        r: CGFloat,
        pictureCover: Bool
    ) {
        let grooveAlpha: CGFloat = pictureCover ? 0.58 : 1.0
        let bandInner = r * (0.755 - 0.415 * 0.5)
        let bandOuter = r * (0.755 + 0.415 * 0.5)

        // 1. Multi-band radial dark rings across the playable groove band (0.56r .. 0.968r)
        cg.saveGState()
        cg.addEllipse(in: CGRect(x: center.x - bandOuter, y: center.y - bandOuter, width: bandOuter * 2, height: bandOuter * 2))
        cg.addEllipse(in: CGRect(x: center.x - bandInner, y: center.y - bandInner, width: bandInner * 2, height: bandInner * 2))
        cg.clip(using: .evenOdd)

        let fromFrac: CGFloat = 0.56
        let toFrac: CGFloat = 0.968
        let bandCount = min(96, max(12, Int(((toFrac - fromFrac) * r / 3.5).rounded())))
        var bandStops: [(CGFloat, RGBA)] = [(0.0, .clear)]
        bandStops.reserveCapacity(bandCount + 3)
        for i in 0...bandCount {
            let fi = CGFloat(i)
            let slow = 0.5 + 0.5 * sin(fi * 0.29 + 1.5 * sin(fi * 0.07))
            let dark = min(0.28, 0.04 + 0.16 * slow) * grooveAlpha
            bandStops.append((fromFrac + (toFrac - fromFrac) * fi / CGFloat(bandCount), RGBA.black.withAlpha(dark)))
        }
        bandStops.append((1.0, .clear))
        drawRadialGradient(cg: cg, colorSpace: colorSpace, center: center, radius: r, stops: bandStops)

        // 2. Repeating fine concentric micro-grooves inside playable band
        let finePeriod = max(1.8, r * 0.0115)
        var rr = bandInner
        cg.setStrokeColor(RGBA.black.withAlpha(0.16 * grooveAlpha).cgColor())
        cg.setLineWidth(max(0.5, finePeriod * 0.42))
        while rr <= bandOuter {
            cg.strokeEllipse(in: CGRect(x: center.x - rr, y: center.y - rr, width: rr * 2, height: rr * 2))
            rr += finePeriod
        }

        // 3. Subtle radial groove sweep sheen
        drawSweepRing(
            cg: cg,
            center: center,
            innerR: bandInner,
            outerR: bandOuter,
            stops: [
                (0.00, .clear),
                (0.10, RGBA.black.withAlpha(0.24 * grooveAlpha)),
                (0.22, .clear),
                (0.34, RGBA.white.withAlpha(0.20 * grooveAlpha)),
                (0.44, .clear),
                (0.64, RGBA.black.withAlpha(0.18 * grooveAlpha)),
                (0.82, RGBA.white.withAlpha(0.16 * grooveAlpha)),
                (0.92, .clear),
                (1.00, .clear),
            ]
        )
        cg.restoreGState()

        // 4. Six bolder track-gap dark rings + bright sheen partners (Android gap = 0.585 + i * 0.064)
        let gapStroke = max(0.85, r * 0.0052)
        let sheenStroke = max(1.1, r * 0.0068)
        for i in 0...5 {
            let gap = 0.585 + CGFloat(i) * 0.064
            let gapR = r * gap
            cg.setStrokeColor(RGBA.black.withAlpha(0.30 * grooveAlpha).cgColor())
            cg.setLineWidth(gapStroke)
            cg.strokeEllipse(in: CGRect(x: center.x - gapR, y: center.y - gapR, width: gapR * 2, height: gapR * 2))

            let sheenR = r * (gap + 0.004)
            cg.setStrokeColor(RGBA.white.withAlpha(0.11 * grooveAlpha).cgColor())
            cg.setLineWidth(sheenStroke)
            cg.strokeEllipse(in: CGRect(x: center.x - sheenR, y: center.y - sheenR, width: sheenR * 2, height: sheenR * 2))
        }

        // 5. Bold inner run-out groove ring (0.534r, 0.042r stroke)
        let runOutR = r * 0.534
        cg.setStrokeColor(RGBA.black.withAlpha(0.42 * grooveAlpha).cgColor())
        cg.setLineWidth(r * 0.042)
        cg.strokeEllipse(in: CGRect(x: center.x - runOutR, y: center.y - runOutR, width: runOutR * 2, height: runOutR * 2))

        // 6. Outer rim dark bevel (0.992r, 0.015r stroke) + anisotropic rim sheen (0.985r, 0.014r stroke)
        let rimDarkR = r * 0.992
        cg.setStrokeColor(RGBA.black.withAlpha(0.72).cgColor())
        cg.setLineWidth(r * 0.015)
        cg.strokeEllipse(in: CGRect(x: center.x - rimDarkR, y: center.y - rimDarkR, width: rimDarkR * 2, height: rimDarkR * 2))

        let rimSheenInner = r * (0.985 - 0.007)
        let rimSheenOuter = r * (0.985 + 0.007)
        drawSweepRing(
            cg: cg,
            center: center,
            innerR: rimSheenInner,
            outerR: rimSheenOuter,
            stops: [
                (0.00, RGBA.white.withAlpha(0.04)),
                (0.32, RGBA.white.withAlpha(0.28)),
                (0.50, RGBA.white.withAlpha(0.04)),
                (0.82, RGBA.white.withAlpha(0.22)),
                (1.00, RGBA.white.withAlpha(0.04)),
            ]
        )
    }

    // MARK: - CoreGraphics Helpers

    private static func polar(_ center: CGPoint, _ distance: CGFloat, _ angleRad: CGFloat) -> CGPoint {
        CGPoint(x: center.x + cos(angleRad) * distance, y: center.y + sin(angleRad) * distance)
    }

    private static func smoothQuadPath(_ points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let first = points.first else { return path }
        path.move(to: first)
        if points.count > 2 {
            for idx in 1..<(points.count - 1) {
                let pt = points[idx]
                let next = points[idx + 1]
                let mid = CGPoint(x: (pt.x + next.x) * 0.5, y: (pt.y + next.y) * 0.5)
                path.addQuadCurve(to: mid, control: pt)
            }
        }
        if let last = points.last {
            path.addLine(to: last)
        }
        return path
    }

    private static func drawRadialGradient(
        cg: CGContext,
        colorSpace: CGColorSpace,
        center: CGPoint,
        radius: CGFloat,
        stops: [(CGFloat, RGBA)]
    ) {
        let colors = stops.map { $0.1.cgColor() } as CFArray
        let locs = stops.map { $0.0 }
        guard let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: locs) else { return }
        cg.drawRadialGradient(
            gradient,
            startCenter: center,
            startRadius: 0,
            endCenter: center,
            endRadius: max(1, radius),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )
    }

    private static func drawHazeClouds(
        cg: CGContext,
        colorSpace: CGColorSpace,
        center: CGPoint,
        r: CGFloat,
        isSmoked: Bool,
        tint: RGBA,
        darkTint: RGBA,
        accent: RGBA,
        rng: inout SeededRandom
    ) {
        let purpleNebula = RGBA(r: 0x8D / 255.0, g: 0x57 / 255.0, b: 0xBD / 255.0)
        let cyanNebula = RGBA(r: 0x47 / 255.0, g: 0x92 / 255.0, b: 0xB8 / 255.0)
        for i in 0..<11 {
            let pt = polar(center, r * (0.58 + rng.nextFloat() * 0.34), rng.nextFloat() * 6.2831853)
            let ink: RGBA
            if isSmoked {
                ink = i % 3 == 0 ? RGBA.lerp(darkTint, .black, 0.35) : darkTint
            } else if i % 3 == 0 {
                ink = tint
            } else if i % 3 == 1 {
                ink = RGBA.lerp(tint, purpleNebula, 0.58)
            } else {
                ink = RGBA.lerp(accent, cyanNebula, 0.48)
            }
            let cloudR = max(1, r * (0.36 + CGFloat(i % 3) * 0.08))
            drawRadialGradient(
                cg: cg,
                colorSpace: colorSpace,
                center: pt,
                radius: cloudR,
                stops: [
                    (0.0, ink.withAlpha(isSmoked ? 0.72 : 0.78)),
                    (1.0, ink.withAlpha(0.0)),
                ]
            )
        }
    }

    private static func sampleStops(_ stops: [(CGFloat, RGBA)], at t: CGFloat) -> RGBA {
        guard let first = stops.first else { return .clear }
        if t <= first.0 { return first.1 }
        for i in 0..<(stops.count - 1) {
            let (t0, c0) = stops[i]
            let (t1, c1) = stops[i + 1]
            if t <= t1 {
                let span = max(0.0001, t1 - t0)
                return RGBA.lerp(c0, c1, (t - t0) / span)
            }
        }
        return stops.last?.1 ?? .clear
    }

    private static func drawSweepDisc(
        cg: CGContext,
        center: CGPoint,
        r: CGFloat,
        stops: [(CGFloat, RGBA)],
        segments: Int = 96
    ) {
        let step = (2.0 * CGFloat.pi) / CGFloat(segments)
        let overlap: CGFloat = 0.008
        for i in 0..<segments {
            let frac = (CGFloat(i) + 0.5) / CGFloat(segments)
            let col = sampleStops(stops, at: frac)
            guard col.a > 0.002 else { continue }
            let start = CGFloat(i) * step
            cg.setFillColor(col.cgColor())
            cg.move(to: center)
            cg.addArc(center: center, radius: r, startAngle: start, endAngle: start + step + overlap, clockwise: false)
            cg.closePath()
            cg.fillPath()
        }
    }

    private static func drawSweepRing(
        cg: CGContext,
        center: CGPoint,
        innerR: CGFloat,
        outerR: CGFloat,
        stops: [(CGFloat, RGBA)],
        segments: Int = 96
    ) {
        let midR = (innerR + outerR) * 0.5
        let width = max(0.5, outerR - innerR)
        let step = (2.0 * CGFloat.pi) / CGFloat(segments)
        let overlap: CGFloat = 0.01
        cg.setLineWidth(width)
        cg.setLineCap(.butt)
        for i in 0..<segments {
            let frac = (CGFloat(i) + 0.5) / CGFloat(segments)
            let col = sampleStops(stops, at: frac)
            guard col.a > 0.002 else { continue }
            let start = CGFloat(i) * step
            cg.setStrokeColor(col.cgColor())
            cg.addArc(center: center, radius: midR, startAngle: start, endAngle: start + step + overlap, clockwise: false)
            cg.strokePath()
        }
    }
}
