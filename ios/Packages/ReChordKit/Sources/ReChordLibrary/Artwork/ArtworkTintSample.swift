// ReChordLibrary — Bounded ImageIO artwork cache for local tags & remote URLs.
// Prevents OOM crashes, duplicate network fetches, and 120Hz scroll hitches.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
#if canImport(UIKit)
import UIKit
#endif

/// Extracted RGB color palette derived from album artwork for dynamic Now Playing backdrops
/// and song-reactive lyrics typography (Android `ArtworkPalette.kt` + `MeshGradient.kt` parity).
public struct ArtworkTintSample: Sendable, Equatable {
    public let primaryRed: Double
    public let primaryGreen: Double
    public let primaryBlue: Double
    public let secondaryRed: Double
    public let secondaryGreen: Double
    public let secondaryBlue: Double
    public let accentRed: Double
    public let accentGreen: Double
    public let accentBlue: Double
    public let deepRed: Double
    public let deepGreen: Double
    public let deepBlue: Double

    /// Four distinct vivid backdrop mesh blobs (Android `MeshGradient.kt` `tuned()` parity).
    public let blob1Red: Double
    public let blob1Green: Double
    public let blob1Blue: Double
    public let blob2Red: Double
    public let blob2Green: Double
    public let blob2Blue: Double
    public let blob3Red: Double
    public let blob3Green: Double
    public let blob3Blue: Double
    public let blob4Red: Double
    public let blob4Green: Double
    public let blob4Blue: Double

    /// Dimmed mesh base (`L = 0.12`, Android `MeshGradient.kt` `dimmed()` parity).
    public let meshBaseRed: Double
    public let meshBaseGreen: Double
    public let meshBaseBlue: Double

    /// Contrast-lifted dynamic lyrics accent (`DARK_ACCENT_MIN_LUMINANCE = 0.56`, Android `ArtworkPalette.kt` parity).
    /// Remains pure white `(1, 1, 1)` for neutral/monochrome covers.
    public let lyricAccentRed: Double
    public let lyricAccentGreen: Double
    public let lyricAccentBlue: Double

    /// Minimum WCAG relative luminance for dark-theme lyrics accent over matching gradients.
    public static let darkAccentMinLuminance: Double = 0.56
    /// Saturation threshold below which artwork is treated as neutral/monochrome.
    public static let chromaticSaturationThreshold: Double = 0.12

    public static let neutral = ArtworkTintSample(
        primaryRed: 0.16, primaryGreen: 0.16, primaryBlue: 0.16,
        secondaryRed: 0.10, secondaryGreen: 0.10, secondaryBlue: 0.10,
        accentRed: 0.22, accentGreen: 0.22, accentBlue: 0.22,
        deepRed: 0.06, deepGreen: 0.06, deepBlue: 0.06,
        blob1Red: 0.20, blob1Green: 0.20, blob1Blue: 0.20,
        blob2Red: 0.16, blob2Green: 0.16, blob2Blue: 0.16,
        blob3Red: 0.13, blob3Green: 0.13, blob3Blue: 0.13,
        blob4Red: 0.18, blob4Green: 0.18, blob4Blue: 0.18,
        meshBaseRed: 0.07, meshBaseGreen: 0.07, meshBaseBlue: 0.07,
        lyricAccentRed: 1.0, lyricAccentGreen: 1.0, lyricAccentBlue: 1.0
    )

    public init(
        primaryRed: Double,
        primaryGreen: Double,
        primaryBlue: Double,
        secondaryRed: Double,
        secondaryGreen: Double,
        secondaryBlue: Double,
        accentRed: Double? = nil,
        accentGreen: Double? = nil,
        accentBlue: Double? = nil,
        deepRed: Double? = nil,
        deepGreen: Double? = nil,
        deepBlue: Double? = nil,
        blob1Red: Double? = nil,
        blob1Green: Double? = nil,
        blob1Blue: Double? = nil,
        blob2Red: Double? = nil,
        blob2Green: Double? = nil,
        blob2Blue: Double? = nil,
        blob3Red: Double? = nil,
        blob3Green: Double? = nil,
        blob3Blue: Double? = nil,
        blob4Red: Double? = nil,
        blob4Green: Double? = nil,
        blob4Blue: Double? = nil,
        meshBaseRed: Double? = nil,
        meshBaseGreen: Double? = nil,
        meshBaseBlue: Double? = nil,
        lyricAccentRed: Double? = nil,
        lyricAccentGreen: Double? = nil,
        lyricAccentBlue: Double? = nil
    ) {
        self.primaryRed = primaryRed
        self.primaryGreen = primaryGreen
        self.primaryBlue = primaryBlue
        self.secondaryRed = secondaryRed
        self.secondaryGreen = secondaryGreen
        self.secondaryBlue = secondaryBlue
        let aR = accentRed ?? min(0.85, primaryRed * 1.15)
        let aG = accentGreen ?? min(0.85, primaryGreen * 1.15)
        let aB = accentBlue ?? min(0.85, primaryBlue * 1.15)
        let dR = deepRed ?? max(0.03, secondaryRed * 0.55)
        let dG = deepGreen ?? max(0.03, secondaryGreen * 0.55)
        let dB = deepBlue ?? max(0.03, secondaryBlue * 0.55)
        self.accentRed = aR
        self.accentGreen = aG
        self.accentBlue = aB
        self.deepRed = dR
        self.deepGreen = dG
        self.deepBlue = dB
        self.blob1Red = blob1Red ?? primaryRed
        self.blob1Green = blob1Green ?? primaryGreen
        self.blob1Blue = blob1Blue ?? primaryBlue
        self.blob2Red = blob2Red ?? aR
        self.blob2Green = blob2Green ?? aG
        self.blob2Blue = blob2Blue ?? aB
        self.blob3Red = blob3Red ?? secondaryRed
        self.blob3Green = blob3Green ?? secondaryGreen
        self.blob3Blue = blob3Blue ?? secondaryBlue
        self.blob4Red = blob4Red ?? dR
        self.blob4Green = blob4Green ?? dG
        self.blob4Blue = blob4Blue ?? dB
        self.meshBaseRed = meshBaseRed ?? dR
        self.meshBaseGreen = meshBaseGreen ?? dG
        self.meshBaseBlue = meshBaseBlue ?? dB
        self.lyricAccentRed = lyricAccentRed ?? 1.0
        self.lyricAccentGreen = lyricAccentGreen ?? 1.0
        self.lyricAccentBlue = lyricAccentBlue ?? 1.0
    }

    // MARK: - Pure Color Science Helpers (Unit-Testable)

    /// WCAG 2.1 linear-light relative luminance in `[0, 1]`.
    public static func relativeLuminance(r: Double, g: Double, b: Double) -> Double {
        func linear(_ c: Double) -> Double {
            let clamped = max(0, min(1, c))
            return clamped <= 0.04045 ? (clamped / 12.92) : pow((clamped + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }

    public static func rgbToHSL(_ r: Double, _ g: Double, _ b: Double) -> (h: Double, s: Double, l: Double) {
        let rc = max(0, min(1, r))
        let gc = max(0, min(1, g))
        let bc = max(0, min(1, b))
        let maxC = max(rc, max(gc, bc))
        let minC = min(rc, min(gc, bc))
        let l = (maxC + minC) * 0.5
        let delta = maxC - minC
        guard delta > 1e-6 else { return (0, 0, l) }
        let s = delta / (1.0 - abs(2.0 * l - 1.0))
        var h: Double
        if maxC == rc {
            h = 60.0 * (((gc - bc) / delta).truncatingRemainder(dividingBy: 6.0))
        } else if maxC == gc {
            h = 60.0 * (((bc - rc) / delta) + 2.0)
        } else {
            h = 60.0 * (((rc - gc) / delta) + 4.0)
        }
        if h < 0 { h += 360.0 }
        return (h, max(0, min(1, s)), max(0, min(1, l)))
    }

    public static func hslToRGB(_ h: Double, _ s: Double, _ l: Double) -> (r: Double, g: Double, b: Double) {
        let hue = ((h.truncatingRemainder(dividingBy: 360.0)) + 360.0).truncatingRemainder(dividingBy: 360.0)
        let sat = max(0, min(1, s))
        let lig = max(0, min(1, l))
        let c = (1.0 - abs(2.0 * lig - 1.0)) * sat
        let x = c * (1.0 - abs(((hue / 60.0).truncatingRemainder(dividingBy: 2.0)) - 1.0))
        let m = lig - c * 0.5
        let (r1, g1, b1): (Double, Double, Double)
        switch hue {
        case 0..<60: (r1, g1, b1) = (c, x, 0)
        case 60..<120: (r1, g1, b1) = (x, c, 0)
        case 120..<180: (r1, g1, b1) = (0, c, x)
        case 180..<240: (r1, g1, b1) = (0, x, c)
        case 240..<300: (r1, g1, b1) = (x, 0, c)
        default: (r1, g1, b1) = (c, 0, x)
        }
        return (max(0, min(1, r1 + m)), max(0, min(1, g1 + m)), max(0, min(1, b1 + m)))
    }

    /// Keeps neutral/monochrome artwork neutral instead of inventing a maroon/red hue.
    public static func adaptedArtworkSaturation(_ source: Double, minimum: Double, maximum: Double) -> Double {
        let sat = max(0, min(1, source))
        if sat < chromaticSaturationThreshold {
            return sat
        }
        return max(minimum, min(maximum, sat))
    }

    /// Raises HSL lightness (preserving hue & saturation) until WCAG relative luminance >= `minLuminance`.
    public static func liftLuminance(
        r: Double,
        g: Double,
        b: Double,
        minLuminance: Double = darkAccentMinLuminance
    ) -> (r: Double, g: Double, b: Double) {
        if relativeLuminance(r: r, g: g, b: b) >= minLuminance {
            return (r, g, b)
        }
        let hsl = rgbToHSL(r, g, b)
        var lo = hsl.l
        var hi = 0.96
        for _ in 0..<12 {
            let mid = (lo + hi) * 0.5
            let cand = hslToRGB(hsl.h, hsl.s, mid)
            if relativeLuminance(r: cand.r, g: cand.g, b: cand.b) < minLuminance {
                lo = mid
            } else {
                hi = mid
            }
        }
        return hslToRGB(hsl.h, hsl.s, hi)
    }

    /// Android `ArtworkPalette.kt` dark-theme lyrics accent: vibrant swatch boosted to sat `0.55..1.0`,
    /// lightness `0.62..0.78`, and lifted to `>= 0.56` WCAG luminance. Monochrome art returns pure white.
    public static func computeLyricAccent(fromVibrantRGB rgb: (Double, Double, Double)) -> (r: Double, g: Double, b: Double) {
        let hsl = rgbToHSL(rgb.0, rgb.1, rgb.2)
        if hsl.s < chromaticSaturationThreshold {
            return (1.0, 1.0, 1.0)
        }
        let sat = adaptedArtworkSaturation(hsl.s, minimum: 0.55, maximum: 1.0)
        let lig = max(0.62, min(0.78, hsl.l))
        let base = hslToRGB(hsl.h, sat, lig)
        return liftLuminance(r: base.r, g: base.g, b: base.b, minLuminance: darkAccentMinLuminance)
    }

    /// Android `MeshGradient.kt` 4-swatch selection, dedupe (`hueGap >= 15°` or `lightnessGap >= 0.12`),
    /// expansion (`+24°` hue / `+0.12` lightness), and tuning (`sat * 1.35`, `lightness 0.28..0.58`).
    public static func computeMeshSwatches(
        fromRankedRGB candidates: [(Double, Double, Double)]
    ) -> (blobs: [(Double, Double, Double)], base: (Double, Double, Double)) {
        func isClose(_ a: (Double, Double, Double), _ b: (Double, Double, Double)) -> Bool {
            let ha = rgbToHSL(a.0, a.1, a.2)
            let hb = rgbToHSL(b.0, b.1, b.2)
            let rawGap = abs(ha.h - hb.h)
            let hueGap = min(rawGap, 360.0 - rawGap)
            return hueGap < 15.0 && abs(ha.l - hb.l) < 0.12
        }

        var distinct: [(Double, Double, Double)] = []
        for c in candidates {
            if !distinct.contains(where: { isClose($0, c) }) {
                distinct.append(c)
                if distinct.count == 4 { break }
            }
        }

        if distinct.isEmpty {
            let fallback: [(Double, Double, Double)] = [
                (0.20, 0.20, 0.20),
                (0.16, 0.16, 0.16),
                (0.13, 0.13, 0.13),
                (0.18, 0.18, 0.18),
            ]
            return (fallback, (0.07, 0.07, 0.07))
        }

        let seedCount = distinct.count
        let hueOffsets: [Double] = [-12.0, 10.0, -20.0]
        let lightOffsets: [Double] = [0.10, -0.09, 0.16]
        var step = 0
        while distinct.count < 4 {
            let src = distinct[(distinct.count - seedCount) % seedCount]
            let hsl = rgbToHSL(src.0, src.1, src.2)
            let hDelta = hueOffsets[step % hueOffsets.count]
            let lDelta = lightOffsets[step % lightOffsets.count]
            var nextH = (hsl.h + hDelta).truncatingRemainder(dividingBy: 360.0)
            if nextH < 0 { nextH += 360.0 }
            let nextL = max(0.20, min(0.70, hsl.l + lDelta))
            // Keep monochrome covers neutral when expanding
            let nextS = hsl.s < chromaticSaturationThreshold ? 0.0 : hsl.s
            distinct.append(hslToRGB(nextH, nextS, nextL))
            step += 1
        }

        let tuned = distinct.prefix(4).map { rgb -> (Double, Double, Double) in
            let hsl = rgbToHSL(rgb.0, rgb.1, rgb.2)
            if hsl.s < chromaticSaturationThreshold {
                let l = max(0.14, min(0.28, hsl.l))
                return (l, l, l)
            }
            let s = min(1.0, hsl.s * 1.35)
            let l = max(0.28, min(0.58, hsl.l))
            return hslToRGB(hsl.h, s, l)
        }

        let firstHSL = rgbToHSL(tuned[0].0, tuned[0].1, tuned[0].2)
        let base = firstHSL.s < chromaticSaturationThreshold
            ? (0.07, 0.07, 0.07)
            : hslToRGB(firstHSL.h, firstHSL.s, 0.12)
        return (Array(tuned), base)
    }
}
