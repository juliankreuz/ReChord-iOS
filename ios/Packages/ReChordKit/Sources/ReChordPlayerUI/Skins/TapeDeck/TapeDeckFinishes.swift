// TapeDeckSkinView — 5 Tape Deck finishes palette & 52pt reel swatch view (Android TapeDeck.kt 1:1).
import CoreGraphics
import Foundation
import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordDesignSystem
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - 5 Tape Deck Finishes Palette & 52pt Swatch View

public struct TapeDeckFinishPalette: Sendable {
    public let base: Color
    public let highlight: Color
    public let shadow: Color
    public let hubBase: Color
    public let hubHighlight: Color
    public let tapeMid: Color
    public let tapeEdge: Color
    public let tapeLight: Color
    public let grain: CGFloat
    public let coverInk: Double

    public static let defaultCustomHex = "C53C54"

    private static func brightness(_ c: Color.Resolved) -> Float {
        0.299 * c.red + 0.587 * c.green + 0.114 * c.blue
    }

    private static func lerp(_ a: Color.Resolved, _ b: Color.Resolved, _ t: Float) -> Color.Resolved {
        let k = min(1, max(0, t))
        return Color.Resolved(
            red: a.red + (b.red - a.red) * k,
            green: a.green + (b.green - a.green) * k,
            blue: a.blue + (b.blue - a.blue) * k,
            opacity: a.opacity + (b.opacity - a.opacity) * k
        )
    }

    /// Android `dyed(finish, tint)`: preserves metal/plastic luminance highlights & shadows while dyeing hue.
    private static func dyed(_ finish: Color.Resolved, _ tint: Color.Resolved) -> Color.Resolved {
        let k = brightness(finish) / max(0.05, brightness(tint))
        return Color.Resolved(
            red: min(1, max(0, tint.red * k)),
            green: min(1, max(0, tint.green * k)),
            blue: min(1, max(0, tint.blue * k)),
            opacity: finish.opacity
        )
    }

    public static func resolve(
        finish: TapeDeckFinish,
        colorMode: TapeReelColorMode = .natural,
        customColorHex: String? = nil,
        tapeColor: TapeColor = .brown,
        tintSample: ArtworkTintSample? = nil
    ) -> TapeDeckFinishPalette {
        let env = EnvironmentValues()
        let rawTriplet: (Color, Color, Color)
        switch finish {
        case .aluminum:
            rawTriplet = (
                Color(red: 0xE9 / 255.0, green: 0xEB / 255.0, blue: 0xEF / 255.0),
                Color(red: 0xA9 / 255.0, green: 0xAE / 255.0, blue: 0xB6 / 255.0),
                Color(red: 0x5E / 255.0, green: 0x63 / 255.0, blue: 0x6B / 255.0)
            )
        case .black:
            rawTriplet = (
                Color(red: 0x6A / 255.0, green: 0x6E / 255.0, blue: 0x75 / 255.0),
                Color(red: 0x2C / 255.0, green: 0x2E / 255.0, blue: 0x33 / 255.0),
                Color(red: 0x0F / 255.0, green: 0x10 / 255.0, blue: 0x12 / 255.0)
            )
        case .gold:
            rawTriplet = (
                Color(red: 0xF6 / 255.0, green: 0xE7 / 255.0, blue: 0xB8 / 255.0),
                Color(red: 0xC9 / 255.0, green: 0xA4 / 255.0, blue: 0x5C / 255.0),
                Color(red: 0x6B / 255.0, green: 0x51 / 255.0, blue: 0x26 / 255.0)
            )
        case .chrome:
            rawTriplet = (
                Color.white,
                Color(red: 0xC4 / 255.0, green: 0xC9 / 255.0, blue: 0xD1 / 255.0),
                Color(red: 0x34 / 255.0, green: 0x38 / 255.0, blue: 0x3F / 255.0)
            )
        case .smoked:
            rawTriplet = (
                Color(red: 0xC9 / 255.0, green: 0xCE / 255.0, blue: 0xD6 / 255.0, opacity: 0.60),
                Color(red: 0x68 / 255.0, green: 0x70 / 255.0, blue: 0x79 / 255.0, opacity: 0.50),
                Color(red: 0x18 / 255.0, green: 0x1A / 255.0, blue: 0x1E / 255.0, opacity: 0.70)
            )
        }

        let lightR = rawTriplet.0.resolve(in: env)
        let midR = rawTriplet.1.resolve(in: env)
        let darkR = rawTriplet.2.resolve(in: env)

        let tintR: Color.Resolved?
        switch colorMode {
        case .natural:
            tintR = nil
        case .album:
            tintR = (tintSample ?? .neutral).primary.resolve(in: env)
        case .custom:
            let custom = Color(hexString: customColorHex) ?? Color(hexString: defaultCustomHex) ?? Color(red: 0xC5 / 255.0, green: 0x3C / 255.0, blue: 0x54 / 255.0)
            tintR = custom.resolve(in: env)
        }

        func tinted(_ c: Color.Resolved, amount: Float) -> Color {
            guard let tint = tintR else { return Color(c) }
            if colorMode == .album {
                return Color(lerp(c, dyed(c, tint), amount + 0.20))
            }
            let sameAlpha = Color.Resolved(red: tint.red, green: tint.green, blue: tint.blue, opacity: c.opacity)
            return Color(lerp(c, sameAlpha, amount))
        }

        let highlight = tinted(lightR, amount: 0.30)
        let base = tinted(midR, amount: 0.50)
        let shadow = tinted(darkR, amount: 0.45)

        let tapeMid: Color
        let tapeEdge: Color
        let tapeLight: Color
        switch tapeColor {
        case .brown:
            tapeMid = Color(red: 0x3A / 255.0, green: 0x26 / 255.0, blue: 0x19 / 255.0)
            tapeEdge = Color(red: 0x14 / 255.0, green: 0x0D / 255.0, blue: 0x08 / 255.0)
            tapeLight = Color(red: 0x8F / 255.0, green: 0x66 / 255.0, blue: 0x46 / 255.0)
        case .black:
            tapeMid = Color(red: 0x26 / 255.0, green: 0x26 / 255.0, blue: 0x2A / 255.0)
            tapeEdge = Color(red: 0x09 / 255.0, green: 0x09 / 255.0, blue: 0x0B / 255.0)
            tapeLight = Color(red: 0x6C / 255.0, green: 0x6D / 255.0, blue: 0x76 / 255.0)
        }

        let grain: CGFloat = finish == .chrome ? 1.25 : (finish == .smoked ? 0.60 : 1.0)
        let coverInk: Double
        switch finish {
        case .aluminum: coverInk = 0.80
        case .black: coverInk = 0.56
        case .gold: coverInk = 0.74
        case .chrome: coverInk = 0.76
        case .smoked: coverInk = 0.58
        }

        return TapeDeckFinishPalette(
            base: base,
            highlight: highlight,
            shadow: shadow,
            hubBase: shadow,
            hubHighlight: highlight,
            tapeMid: tapeMid,
            tapeEdge: tapeEdge,
            tapeLight: tapeLight,
            grain: grain,
            coverInk: coverInk
        )
    }
}

/// Miniature `52 pt` visual NAB reel finish swatch used in `TapeDeckAppearanceEditorView`.
public struct TapeReelFinishSwatch: View {
    public let finish: TapeDeckFinish
    public let colorMode: TapeReelColorMode
    public let customColorHex: String?
    public let tapeColor: TapeColor
    public let tintSample: ArtworkTintSample?
    public let size: CGFloat

    public init(
        finish: TapeDeckFinish,
        colorMode: TapeReelColorMode = .natural,
        customColorHex: String? = nil,
        tapeColor: TapeColor = .brown,
        tintSample: ArtworkTintSample? = nil,
        size: CGFloat = 52
    ) {
        self.finish = finish
        self.colorMode = colorMode
        self.customColorHex = customColorHex
        self.tapeColor = tapeColor
        self.tintSample = tintSample
        self.size = size
    }

    public var body: some View {
        let pal = TapeDeckFinishPalette.resolve(
            finish: finish,
            colorMode: colorMode,
            customColorHex: customColorHex,
            tapeColor: tapeColor,
            tintSample: tintSample
        )
        Canvas { ctx, canvasSize in
            let r = min(canvasSize.width, canvasSize.height) * 0.48
            guard r > 4 else { return }
            let c = CGPoint(x: canvasSize.width * 0.5, y: canvasSize.height * 0.5)
            let hubR = r * 0.36
            let outerRect = CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
            ctx.fill(Path(ellipseIn: outerRect), with: .color(pal.tapeEdge))
            let packR = r * 0.74
            ctx.fill(
                Path(ellipseIn: CGRect(x: c.x - packR, y: c.y - packR, width: packR * 2, height: packR * 2)),
                with: .color(pal.tapeMid)
            )

            var flange = Path()
            flange.addEllipse(in: outerRect)
            for s in 0..<3 {
                let a = Double(s) * (2.0 * .pi / 3.0) - .pi / 2.0
                var win = Path()
                win.addArc(center: c, radius: r * 0.85, startAngle: .radians(a - 0.38), endAngle: .radians(a + 0.38), clockwise: false)
                win.addArc(center: c, radius: hubR * 1.18, startAngle: .radians(a + 0.32), endAngle: .radians(a - 0.32), clockwise: true)
                win.closeSubpath()
                flange.addPath(win)
            }
            ctx.fill(
                flange,
                with: .conicGradient(
                    Gradient(colors: [pal.base, pal.highlight, pal.shadow, pal.base, pal.highlight, pal.shadow, pal.base]),
                    center: c
                ),
                style: FillStyle(eoFill: true)
            )
            ctx.stroke(Path(ellipseIn: outerRect), with: .color(.white.opacity(0.22)), lineWidth: 0.7)
            let hubRect = CGRect(x: c.x - hubR, y: c.y - hubR, width: hubR * 2, height: hubR * 2)
            ctx.fill(Path(ellipseIn: hubRect), with: .color(pal.hubBase))
            let holeR = hubR * 0.36
            ctx.fill(Path(ellipseIn: CGRect(x: c.x - holeR, y: c.y - holeR, width: holeR * 2, height: holeR * 2)), with: .color(.black))
        }
        .frame(width: size, height: size)
    }
}
