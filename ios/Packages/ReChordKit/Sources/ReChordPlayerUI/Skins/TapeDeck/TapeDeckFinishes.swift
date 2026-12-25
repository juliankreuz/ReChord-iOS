// TapeDeckSkinView — 5 Tape Deck finishes palette & 52pt reel swatch view.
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

    public static func resolve(
        finish: TapeDeckFinish,
        customColorHex: String? = nil
    ) -> TapeDeckFinishPalette {
        if let custom = Color(hexString: customColorHex) {
            return TapeDeckFinishPalette(
                base: custom,
                highlight: custom.opacity(0.88),
                shadow: Color.black.opacity(0.45),
                hubBase: Color(white: 0.22),
                hubHighlight: Color(white: 0.52)
            )
        }
        switch finish {
        case .brushedSilver:
            return TapeDeckFinishPalette(
                base: Color(white: 0.76),
                highlight: Color(white: 0.92),
                shadow: Color(white: 0.50),
                hubBase: Color(white: 0.28),
                hubHighlight: Color(white: 0.58)
            )
        case .matteGraphite:
            return TapeDeckFinishPalette(
                base: Color(white: 0.24),
                highlight: Color(white: 0.36),
                shadow: Color(white: 0.14),
                hubBase: Color(white: 0.16),
                hubHighlight: Color(white: 0.34)
            )
        case .champagneGold:
            return TapeDeckFinishPalette(
                base: Color(red: 0.80, green: 0.69, blue: 0.44),
                highlight: Color(red: 0.94, green: 0.85, blue: 0.60),
                shadow: Color(red: 0.56, green: 0.46, blue: 0.26),
                hubBase: Color(red: 0.36, green: 0.28, blue: 0.16),
                hubHighlight: Color(red: 0.64, green: 0.52, blue: 0.32)
            )
        case .midnightAnodized:
            return TapeDeckFinishPalette(
                base: Color(red: 0.14, green: 0.20, blue: 0.32),
                highlight: Color(red: 0.26, green: 0.36, blue: 0.52),
                shadow: Color(red: 0.08, green: 0.11, blue: 0.19),
                hubBase: Color(red: 0.10, green: 0.14, blue: 0.24),
                hubHighlight: Color(red: 0.24, green: 0.32, blue: 0.48)
            )
        case .rawTitanium:
            return TapeDeckFinishPalette(
                base: Color(red: 0.56, green: 0.55, blue: 0.52),
                highlight: Color(red: 0.74, green: 0.72, blue: 0.68),
                shadow: Color(red: 0.36, green: 0.35, blue: 0.33),
                hubBase: Color(white: 0.24),
                hubHighlight: Color(white: 0.50)
            )
        }
    }
}

/// Miniature `52 pt` visual NAB reel finish swatch used in `TapeDeckAppearanceEditorView`.
public struct TapeReelFinishSwatch: View {
    public let finish: TapeDeckFinish
    public let size: CGFloat

    public init(finish: TapeDeckFinish, size: CGFloat = 52) {
        self.finish = finish
        self.size = size
    }

    public var body: some View {
        let pal = TapeDeckFinishPalette.resolve(finish: finish)
        Canvas { ctx, canvasSize in
            let c = CGPoint(x: canvasSize.width * 0.5, y: canvasSize.height * 0.5)
            let r = min(canvasSize.width, canvasSize.height) * 0.48
            let hubR = r * 0.36
            let outerRect = CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
            ctx.fill(Path(ellipseIn: outerRect), with: .color(Color(red: 0.12, green: 0.08, blue: 0.06)))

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
            let hubRect = CGRect(x: c.x - hubR, y: c.y - hubR, width: hubR * 2, height: hubR * 2)
            ctx.fill(Path(ellipseIn: hubRect), with: .color(pal.hubBase))
            let holeR = hubR * 0.36
            ctx.fill(Path(ellipseIn: CGRect(x: c.x - holeR, y: c.y - holeR, width: holeR * 2, height: holeR * 2)), with: .color(.black))
        }
        .frame(width: size, height: size)
    }
}
