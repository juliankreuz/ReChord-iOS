// ReChordUI — Native vector ReChord brand emblem (exact geometry from Android app/src/main/res/drawable/ic_logo.xml).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import SwiftUI

/// Crisp resolution-independent ReChord vinyl-R + 3-bar equalizer emblem (`256×256` viewport).
public struct ReChordLogoMark: View {
    public let color: Color
    public let size: CGFloat

    public init(color: Color = .primary, size: CGFloat = 32) {
        self.color = color
        self.size = size
    }

    public var body: some View {
        Canvas { context, canvasSize in
            let scale = min(canvasSize.width, canvasSize.height) / 256.0
            let dx = (canvasSize.width - 256.0 * scale) * 0.5
            let dy = (canvasSize.height - 256.0 * scale) * 0.5
            context.translateBy(x: dx, y: dy)
            context.scaleBy(x: scale, y: scale)

            let center = CGPoint(x: 128, y: 114)

            // 1. Subtle vinyl groove arcs (matching #38 and #4A stroke alphas in ic_logo.xml)
            var groove1 = Path()
            groove1.addArc(
                center: center,
                radius: 57,
                startAngle: .degrees(182.0),
                endAngle: .degrees(42.0),
                clockwise: false
            )
            context.stroke(
                groove1,
                with: .color(color.opacity(0.22)),
                style: StrokeStyle(lineWidth: 2.2, lineCap: .round)
            )

            var groove2 = Path()
            groove2.addArc(
                center: center,
                radius: 53,
                startAngle: .degrees(182.0),
                endAngle: .degrees(43.0),
                clockwise: false
            )
            context.stroke(
                groove2,
                with: .color(color.opacity(0.29)),
                style: StrokeStyle(lineWidth: 2.2, lineCap: .round)
            )

            // 2. Outer geometric R arc band (radius 72 outer / 61 inner)
            var outerBand = Path()
            outerBand.addArc(
                center: center,
                radius: 72,
                startAngle: .degrees(180.0),
                endAngle: .degrees(55.7),
                clockwise: false
            )
            outerBand.addArc(
                center: center,
                radius: 61,
                startAngle: .degrees(57.8),
                endAngle: .degrees(180.0),
                clockwise: true
            )
            outerBand.closeSubpath()
            context.fill(outerBand, with: .color(color))

            // 3. Left vertical double-walled R stem
            var stem = Path()
            stem.move(to: CGPoint(x: 56, y: 112))
            stem.addLine(to: CGPoint(x: 67, y: 112))
            stem.addLine(to: CGPoint(x: 67, y: 187))
            stem.addLine(to: CGPoint(x: 82, y: 187))
            stem.addLine(to: CGPoint(x: 82, y: 114))
            stem.addLine(to: CGPoint(x: 92, y: 114))
            stem.addLine(to: CGPoint(x: 92, y: 198))
            stem.addLine(to: CGPoint(x: 56, y: 198))
            stem.closeSubpath()
            context.fill(stem, with: .color(color))

            // 4. Diagonal R leg
            var leg = Path()
            leg.move(to: CGPoint(x: 124.03, y: 159.83))
            leg.addLine(to: CGPoint(x: 147.76, y: 155.54))
            leg.addLine(to: CGPoint(x: 190, y: 198))
            leg.addLine(to: CGPoint(x: 162, y: 198))
            leg.closeSubpath()
            context.fill(leg, with: .color(color))

            // 5. Inner vinyl ring (even-odd outer r=46, inner r=36)
            var innerRing = Path()
            innerRing.addEllipse(in: CGRect(x: 128 - 46, y: 114 - 46, width: 92, height: 92))
            innerRing.addEllipse(in: CGRect(x: 128 - 36, y: 114 - 36, width: 72, height: 72))
            context.fill(innerRing, with: .color(color), style: FillStyle(eoFill: true))

            // 6. Three centered equalizer bars
            let leftBar = Path(roundedRect: CGRect(x: 107.5, y: 99, width: 9, height: 30), cornerRadius: 4.5)
            let midBar = Path(roundedRect: CGRect(x: 123.5, y: 88, width: 9, height: 52), cornerRadius: 4.5)
            let rightBar = Path(roundedRect: CGRect(x: 139.5, y: 99, width: 9, height: 30), cornerRadius: 4.5)
            context.fill(leftBar, with: .color(color))
            context.fill(midBar, with: .color(color))
            context.fill(rightBar, with: .color(color))
        }
        .frame(width: size, height: size)
        .accessibilityLabel("ReChord")
    }
}
