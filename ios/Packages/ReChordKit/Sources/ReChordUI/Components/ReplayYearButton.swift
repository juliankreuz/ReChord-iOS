// ReChordUI — Home screen Replay'YY pill button (Android ReplayYearButton.kt parity).
// Animated split-flap character roll with artwork-derived rich pill fill & static reduce-motion fallback.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import CoreGraphics
import ReChordCore
import ReChordLibrary
import SwiftUI

/// Animated `REPLAY'26 ▶` capsule button rendered at the top of Home during December.
public struct ReplayYearButton: View {
    public let year: Int
    public let artworkURL: URL?
    public let height: CGFloat
    public let reduceAnimation: Bool
    public let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var pillColor: Color = Self.fallbackColor
    @State private var phase: AnimationPhase = .resting
    @State private var cycleToken: Int = 0

    public static let fallbackColor = Color(
        red: 0xE5 / 255.0,
        green: 0x24 / 255.0,
        blue: 0x3B / 255.0
    )

    private enum AnimationPhase {
        case preRoll
        case resting
        case rollingOut
    }

    public init(
        year: Int,
        artworkURL: URL? = nil,
        height: CGFloat = 34,
        reduceAnimation: Bool = false,
        action: @escaping () -> Void
    ) {
        self.year = year
        self.artworkURL = artworkURL
        self.height = height
        self.reduceAnimation = reduceAnimation
        self.action = action
    }

    private var label: String {
        ReplayYearRule.pillLabel(for: year)
    }

    private var isStatic: Bool {
        reduceAnimation || systemReduceMotion
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: height * 0.14) {
                if isStatic {
                    Text(label)
                        .font(.system(size: height * 0.50, weight: .black, design: .default))
                        .tracking(-0.3)
                        .foregroundStyle(.white)
                } else {
                    animatedWordmark
                }

                Image(systemName: "play.fill")
                    .font(.system(size: height * 0.36, weight: .bold))
                    .foregroundStyle(.white)
                    .scaleEffect(playScale)
                    .opacity(playOpacity)
                    .animation(
                        .spring(response: 0.36, dampingFraction: 0.68).delay(playDelay),
                        value: phase
                    )
            }
            .padding(.leading, height * 0.42)
            .padding(.trailing, height * 0.30)
            .frame(height: height)
            .background(
                Capsule()
                    .fill(pillColor)
                    .shadow(color: pillColor.opacity(0.32), radius: 8, y: 3)
            )
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Replay \(String(year))")
        .accessibilityHint("Opens your \(String(year)) listening recap")
        .task(id: artworkURL?.absoluteString ?? "") {
            await resolvePillColor()
        }
        .task(id: isStatic) {
            guard !isStatic else {
                phase = .resting
                return
            }
            await runRollLoop()
        }
    }

    private var animatedWordmark: some View {
        let chars = Array(label)
        let travel = height * 0.85
        return HStack(spacing: 0) {
            ForEach(Array(chars.enumerated()), id: \.offset) { index, ch in
                let isOdd = index % 2 == 1
                let yOffset: CGFloat = {
                    switch phase {
                    case .preRoll:
                        return isOdd ? -travel : travel
                    case .resting:
                        return 0
                    case .rollingOut:
                        return isOdd ? travel : -travel
                    }
                }()
                let opacity: Double = phase == .resting ? 1 : 0
                let delay = Double(index) * 0.045

                Text(String(ch))
                    .font(.system(size: height * 0.50, weight: .black, design: .default))
                    .tracking(-0.3)
                    .foregroundStyle(.white)
                    .offset(y: yOffset)
                    .opacity(opacity)
                    .animation(
                        phase == .preRoll
                            ? nil
                            : .spring(response: 0.38, dampingFraction: 0.72).delay(delay),
                        value: phase
                    )
            }
        }
    }

    private var playScale: CGFloat {
        switch phase {
        case .preRoll, .rollingOut: return 0.2
        case .resting: return 1.0
        }
    }

    private var playOpacity: Double {
        phase == .resting ? 1.0 : 0.0
    }

    private var playDelay: Double {
        phase == .resting ? Double(label.count) * 0.045 + 0.04 : 0
    }

    @MainActor
    private func runRollLoop() async {
        // Initial roll-in
        phase = .preRoll
        try? await Task.sleep(for: .milliseconds(60))
        guard !Task.isCancelled else { return }
        phase = .resting

        while !Task.isCancelled {
            // Hold 5 seconds between animated sweeps (matching Android ReplayYearButton.kt)
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { break }

            phase = .rollingOut
            try? await Task.sleep(for: .milliseconds(550))
            guard !Task.isCancelled else { break }

            phase = .preRoll
            try? await Task.sleep(for: .milliseconds(40))
            guard !Task.isCancelled else { break }

            phase = .resting
            cycleToken &+= 1
        }
    }

    @MainActor
    private func resolvePillColor() async {
        guard let artworkURL else {
            pillColor = Self.fallbackColor
            return
        }
        guard let cgImage = await ArtworkCache.shared.thumbnail(
            forAudioURL: nil,
            remoteURL: artworkURL,
            maxPixelSize: 64
        ) else {
            pillColor = Self.fallbackColor
            return
        }
        let extracted = Self.extractRichPillColor(from: cgImage)
        withAnimation(.easeInOut(duration: 0.35)) {
            pillColor = extracted ?? Self.fallbackColor
        }
    }

    /// Samples a downscaled 24×24 bitmap to find the most saturated hue, then clamps to
    /// rich HSL (`s: 0.55...0.85, l: 0.40`) matching Android `ReplayYearButton.kt` so white text always pops.
    public static func extractRichPillColor(from cgImage: CGImage) -> Color? {
        let size = 24
        let bytesPerPixel = 4
        let bytesPerRow = size * bytesPerPixel
        var pixels = [UInt8](repeating: 0, count: size * size * bytesPerPixel)

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: &pixels,
                width: size,
                height: size,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
              ) else {
            return nil
        }

        context.interpolationQuality = .low
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: size, height: size))

        var bestScore: Double = 0
        var bestHue: Double = 0
        var bestSat: Double = 0

        for i in stride(from: 0, to: pixels.count, by: 4) {
            let r = Double(pixels[i]) / 255.0
            let g = Double(pixels[i + 1]) / 255.0
            let b = Double(pixels[i + 2]) / 255.0
            let a = Double(pixels[i + 3]) / 255.0
            guard a > 0.5 else { continue }

            let maxC = max(r, max(g, b))
            let minC = min(r, min(g, b))
            let delta = maxC - minC
            let lightness = (maxC + minC) * 0.5
            guard delta > 0.08, lightness > 0.12, lightness < 0.88 else { continue }

            let sat = delta / (1.0 - abs(2.0 * lightness - 1.0))
            let score = sat * (1.0 - abs(lightness - 0.5))
            if score > bestScore {
                bestScore = score
                bestSat = sat
                var hue: Double
                if maxC == r {
                    hue = ((g - b) / delta).truncatingRemainder(dividingBy: 6.0)
                } else if maxC == g {
                    hue = ((b - r) / delta) + 2.0
                } else {
                    hue = ((r - g) / delta) + 4.0
                }
                hue /= 6.0
                if hue < 0 { hue += 1.0 }
                bestHue = hue
            }
        }

        guard bestScore > 0.18 else { return nil }
        let clampedSat = min(0.85, max(0.55, bestSat))
        let targetLightness = 0.40
        let (outR, outG, outB) = hslToRGB(h: bestHue, s: clampedSat, l: targetLightness)
        return Color(red: outR, green: outG, blue: outB)
    }

    private static func hslToRGB(h: Double, s: Double, l: Double) -> (Double, Double, Double) {
        let c = (1.0 - abs(2.0 * l - 1.0)) * s
        let x = c * (1.0 - abs((h * 6.0).truncatingRemainder(dividingBy: 2.0) - 1.0))
        let m = l - c / 2.0
        let (r1, g1, b1): (Double, Double, Double)
        switch h * 6.0 {
        case 0..<1: (r1, g1, b1) = (c, x, 0)
        case 1..<2: (r1, g1, b1) = (x, c, 0)
        case 2..<3: (r1, g1, b1) = (0, c, x)
        case 3..<4: (r1, g1, b1) = (0, x, c)
        case 4..<5: (r1, g1, b1) = (x, 0, c)
        default: (r1, g1, b1) = (c, 0, x)
        }
        return (r1 + m, g1 + m, b1 + m)
    }
}
