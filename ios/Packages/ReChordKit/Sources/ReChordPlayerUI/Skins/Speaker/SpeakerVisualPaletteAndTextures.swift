// ReChordUI — Physical Hi-Fi Speaker Driver Now Playing Skin (1:1 Android SpeakerDriver.kt Parity).
// Features cast metal frame with brushed dual-lobe sheen, grain, beveled lips & 8 Phillips cross-head
// screws, dynamic rolling rubber surround tracking cone excursion, Paper/Woven/Aluminum 14-ridge cone
// finishes, Graphite/Album/Custom color modes, close-up vs. whole-speaker framing, center screen
// bezel/glass/glint with SpeakerSwap track transitions, air ripples, cabinet jolt, and tinted glowing
// curved seek arc with scrub-time pill across both Portrait and Landscape.
// Performance architecture: pre-rasterized bounded-LRU frame & cone textures (zero per-frame path
// rebuilding), single-pass reference-type physics driver, and isolated PlaybackClock observation
// inside the curved seek arc leaf view.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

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

/// Resolved speaker chassis and cone color palette matching `SpeakerDriver.kt`.
/// Backed by pure-RGB `SpeakerPaletteRGB` (zero `UIColor` allocations, deterministic cache keys).
public struct SpeakerVisualPalette: Sendable, Equatable, Hashable {
    public let rgb: SpeakerPaletteRGB

    public var frameLight: Color { Self.color(rgb.frameLight) }
    public var frameDark: Color { Self.color(rgb.frameDark) }
    public var surround: Color { Self.color(rgb.surround) }
    public var cone: Color { Self.color(rgb.cone) }
    public var coneDeep: Color { Self.color(rgb.coneDeep) }
    public var screw: Color { Self.color(rgb.screw) }
    public var accent: Color { Color.white }

    public init(rgb: SpeakerPaletteRGB) {
        self.rgb = rgb
    }

    public static func resolve(
        finish: SpeakerConeFinish,
        colorMode: SpeakerColorMode,
        customColorHex: String?,
        tintSample: ArtworkTintSample
    ) -> SpeakerVisualPalette {
        let resolved = SpeakerPaletteRGB.resolve(
            finish: finish,
            colorMode: colorMode,
            customColorHex: customColorHex,
            albumPrimaryRGB: SpeakerRGB(
                r: tintSample.primaryRed,
                g: tintSample.primaryGreen,
                b: tintSample.primaryBlue
            )
        )
        return SpeakerVisualPalette(rgb: resolved)
    }

    private static func color(_ c: SpeakerRGB) -> Color {
        Color(red: c.r, green: c.g, blue: c.b)
    }
}

// MARK: - Android SpeakerDriver.kt Lighting, Color & Procedural Tile Helpers

enum SpeakerLighting {
    /// Light falls from the top-left. Sweep angles: 0° at 3 o'clock, turning clockwise (matches Compose `sweepGradient`).
    static let lightAngle: Double = 225.0
    static let awayAngle: Double = 45.0
    static let ridgeCount: Int = 14
    static let bezelRatio: CGFloat = 1.08
    static let screenBoxRatio: CGFloat = 1.6

    static func easeInOut(_ x: Double) -> Double {
        let t = min(1.0, max(0.0, x))
        return t * t * (3.0 - 2.0 * t)
    }

    static func lerpColor(_ a: SpeakerRGB, _ b: SpeakerRGB, fraction: Double) -> Color {
        let c = a.blended(with: b, fraction: fraction)
        return Color(red: c.r, green: c.g, blue: c.b)
    }

    static func lerpRGB(_ a: (Double, Double, Double), _ b: (Double, Double, Double), fraction: Double) -> (Double, Double, Double) {
        let t = min(1.0, max(0.0, fraction))
        return (
            a.0 + (b.0 - a.0) * t,
            a.1 + (b.1 - a.1) * t,
            a.2 + (b.2 - a.2) * t
        )
    }

    /// Sweep gradient around center lit toward `toward` and dark opposite (exact `bevel()` in `SpeakerDriver.kt`).
    static func bevelGradient(light: Double, dark: Double, toward: Double = lightAngle) -> Gradient {
        var stops: [Gradient.Stop] = []
        stops.reserveCapacity(37)
        for i in 0...36 {
            let angle = Double(i) * 10.0
            let v = cos((angle - toward) * .pi / 180.0)
            let color: Color = v >= 0
                ? Color.white.opacity(light * v)
                : Color.black.opacity(dark * -v)
            stops.append(.init(color: color, location: Double(i) / 36.0))
        }
        return Gradient(stops: stops)
    }

    /// Soft directional highlight or shadow lobes around center (exact `lobes()` in `SpeakerDriver.kt`).
    static func lobeGradient(
        peaks: [Double],
        alpha: Double,
        width: Double = 38.0,
        tint: Color = .white
    ) -> Gradient {
        var stops: [Gradient.Stop] = []
        stops.reserveCapacity(73)
        for i in 0...72 {
            let angle = Double(i) * 5.0
            var v = 0.0
            for p in peaks {
                var d = abs(angle - p).truncatingRemainder(dividingBy: 360.0)
                if d > 180.0 { d = 360.0 - d }
                v = max(v, 1.0 - d / width)
            }
            stops.append(.init(color: tint.opacity(alpha * easeInOut(v)), location: Double(i) / 72.0))
        }
        return Gradient(stops: stops)
    }

    /// Precomputed constant lighting gradients shared across every 60 Hz frame.
    static let surroundShadeLobe: Gradient = lobeGradient(
        peaks: [awayAngle],
        alpha: 0.17,
        width: 95.0,
        tint: .black
    )
    static let outerBezelBevel: Gradient = bevelGradient(light: 0.55, dark: 0.55)
    static let innerSeatBevel: Gradient = bevelGradient(light: 0.22, dark: 0.60, toward: awayAngle)

    /// Exact Android `SpeakerScrubber` arc color: `lerp(lerp(#C9C6F2, accent, 0.35), .white, 0.20)`.
    static func arcTintRGB(from tintSample: ArtworkTintSample) -> (Double, Double, Double) {
        let base: (Double, Double, Double) = (201.0 / 255.0, 198.0 / 255.0, 242.0 / 255.0)
        let accent: (Double, Double, Double) = (tintSample.lyricAccentRed, tintSample.lyricAccentGreen, tintSample.lyricAccentBlue)
        let mixed = lerpRGB(base, accent, fraction: 0.35)
        return lerpRGB(mixed, (1.0, 1.0, 1.0), fraction: 0.20)
    }

    /// Exact Android `glowColor`: `lerp(tone, .white, 0.25)` falling back to white when neutral.
    static func screenGlowColor(from tintSample: ArtworkTintSample) -> Color {
        let isNeutral = tintSample == .neutral
        let tone: (Double, Double, Double) = isNeutral
            ? (1.0, 1.0, 1.0)
            : (tintSample.primaryRed, tintSample.primaryGreen, tintSample.primaryBlue)
        let mixed = lerpRGB(tone, (1.0, 1.0, 1.0), fraction: 0.25)
        return Color(red: mixed.0, green: mixed.1, blue: mixed.2)
    }
}

/// Deterministic PRNG for procedural grain and Paper cone fibres (exact repeatability across launches).
struct SpeakerDeterministicRNG {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed &+ 0x9E3779B97F4A7C15
    }

    mutating func nextUInt64() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }

    mutating func nextDouble() -> Double {
        Double(nextUInt64() >> 11) * (1.0 / 9007199254740992.0)
    }

    mutating func nextInt(upperBound: Int) -> Int {
        guard upperBound > 0 else { return 0 }
        return Int(nextUInt64() % UInt64(upperBound))
    }
}

/// Shared repeating procedural tiles (fine grain, 45° woven cross-hatch, and screen pixel grid).
@MainActor
final class SpeakerProceduralTiles {
    static let shared = SpeakerProceduralTiles()

    private static let tileCells = 8
    private var cachedGrain: CGImage?
    private var cachedWeave: [Int: (image: CGImage, scale: CGFloat)] = [:]
    private var cachedPixels: [Int: (image: CGImage, scale: CGFloat)] = [:]

    func purgeAll() {
        cachedWeave.removeAll(keepingCapacity: false)
        cachedPixels.removeAll(keepingCapacity: false)
    }

    /// 128x128 fine grain bitmap (exact Android `SpeakerGrain`: 4 alternating light/dark point passes, seed 7).
    var grainImage: CGImage? {
        if let cachedGrain { return cachedGrain }
        let size = 128
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        ctx.clear(CGRect(x: 0, y: 0, width: size, height: size))
        var rng = SpeakerDeterministicRNG(seed: 7)
        let count = (size * size) / 9
        for level in 0..<4 {
            let light = level % 2 == 0
            let alpha = CGFloat(0.25 + Double(level) * 0.18)
            ctx.setFillColor(red: light ? 1 : 0, green: light ? 1 : 0, blue: light ? 1 : 0, alpha: alpha)
            for _ in 0..<count {
                let x = CGFloat(rng.nextInt(upperBound: size))
                let y = CGFloat(rng.nextInt(upperBound: size))
                ctx.fill(CGRect(x: x, y: y, width: 1, height: 1))
            }
        }
        let image = ctx.makeImage()
        cachedGrain = image
        return image
    }

    /// Seamless 45° diagonal woven cross-hatch tile (exact Android `SpeakerTiles.weave`).
    func weaveTile(stepPoints: CGFloat, renderScale: CGFloat) -> (image: CGImage, scale: CGFloat)? {
        let clampedScale = max(1.0, min(3.0, (renderScale * 2.0).rounded() / 2.0))
        let stepPx = max(2.0, stepPoints * clampedScale)
        let sidePx = max(Self.tileCells, Int((stepPx * CGFloat(Self.tileCells)).rounded()))
        let key = sidePx * 16 + Int(clampedScale * 4)
        if let existing = cachedWeave[key] { return existing }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: sidePx,
            height: sidePx,
            bitsPerComponent: 8,
            bytesPerRow: sidePx * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        ctx.clear(CGRect(x: 0, y: 0, width: sidePx, height: sidePx))
        ctx.setShouldAntialias(true)
        let side = CGFloat(sidePx)
        let step = side / CGFloat(Self.tileCells)

        func strokeThreads(shift: CGFloat, white: CGFloat, alpha: CGFloat, lineWidth: CGFloat) {
            ctx.setStrokeColor(red: white, green: white, blue: white, alpha: alpha)
            ctx.setLineWidth(lineWidth)
            ctx.beginPath()
            for k in (-Self.tileCells - 1)...(2 * Self.tileCells + 1) {
                let d = CGFloat(k) * step + shift
                ctx.move(to: CGPoint(x: d - step, y: -step))
                ctx.addLine(to: CGPoint(x: d + side + step, y: side + step))
                ctx.move(to: CGPoint(x: d + step, y: -step))
                ctx.addLine(to: CGPoint(x: d - side - step, y: side + step))
            }
            ctx.strokePath()
        }

        let threadScale = step / 4.0
        strokeThreads(shift: step * 0.5, white: 0, alpha: 0.16, lineWidth: max(1.0, 1.4 * threadScale))
        strokeThreads(shift: 0, white: 1, alpha: 0.08, lineWidth: max(0.7, 0.9 * threadScale))

        guard let img = ctx.makeImage() else { return nil }
        let entry = (image: img, scale: clampedScale)
        if cachedWeave.count >= 8 { cachedWeave.removeAll(keepingCapacity: true) }
        cachedWeave[key] = entry
        return entry
    }

    /// Seamless 2pt screen pixel grid tile (exact Android `SpeakerTiles.pixels`).
    func pixelGridTile(renderScale: CGFloat) -> (image: CGImage, scale: CGFloat)? {
        let clampedScale = max(1.0, min(3.0, (renderScale * 2.0).rounded() / 2.0))
        let stepPx = max(2.0, 2.0 * clampedScale)
        let sidePx = max(Self.tileCells, Int((stepPx * CGFloat(Self.tileCells)).rounded()))
        let key = sidePx * 16 + Int(clampedScale * 4)
        if let existing = cachedPixels[key] { return existing }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: sidePx,
            height: sidePx,
            bitsPerComponent: 8,
            bytesPerRow: sidePx * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        ctx.clear(CGRect(x: 0, y: 0, width: sidePx, height: sidePx))
        let side = CGFloat(sidePx)
        let step = side / CGFloat(Self.tileCells)
        ctx.setStrokeColor(red: 0, green: 0, blue: 0, alpha: 0.07)
        ctx.setLineWidth(0.6)
        ctx.beginPath()
        for k in 0...Self.tileCells {
            let p = CGFloat(k) * step
            ctx.move(to: CGPoint(x: p, y: -1))
            ctx.addLine(to: CGPoint(x: p, y: side + 1))
            ctx.move(to: CGPoint(x: -1, y: p))
            ctx.addLine(to: CGPoint(x: side + 1, y: p))
        }
        ctx.strokePath()

        guard let img = ctx.makeImage() else { return nil }
        let entry = (image: img, scale: clampedScale)
        if cachedPixels.count >= 6 { cachedPixels.removeAll(keepingCapacity: true) }
        cachedPixels[key] = entry
        return entry
    }
}

// MARK: - Bounded Pre-Rasterized Texture Cache (Zero Per-Frame Draw Calls & Zero Leaks)

@MainActor
public final class SpeakerTextureCache: NSObject {
    public static let shared = SpeakerTextureCache(maxEntriesPerKind: 6)
    /// Centered square canvas diameter multiplier for cast frame bitmaps (`1.02 * 2`, tight around frame + screws).
    static let chassisCanvasFactor: CGFloat = 2.04
    /// Centered square canvas diameter multiplier for cone bitmaps (`1.015 * 2`, scaling proportionally across sizes).
    static let coneCanvasFactor: CGFloat = 2.03

    struct CachedBitmap {
        let image: CGImage
        let scale: CGFloat
    }

    struct ChassisKey: Hashable {
        let isLargeBucket: Bool
        let screwTurnHalfDeg: Int
        let frameLightRGB24: UInt32
        let frameDarkRGB24: UInt32
        let screwRGB24: UInt32
    }

    struct ConeKey: Hashable {
        let isLargeBucket: Bool
        let finish: SpeakerConeFinish
        let coneRGB24: UInt32
        let coneDeepRGB24: UInt32
    }

    private let maxEntriesPerKind: Int
    private var chassisEntries: [ChassisKey: CachedBitmap] = [:]
    private var chassisOrder: [ChassisKey] = []
    private var coneEntries: [ConeKey: CachedBitmap] = [:]
    private var coneOrder: [ConeKey] = []

    init(maxEntriesPerKind: Int = 6) {
        self.maxEntriesPerKind = max(1, maxEntriesPerKind)
        super.init()
        #if canImport(UIKit)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleMemoryWarning),
            name: UIApplication.didReceiveMemoryWarningNotification,
            object: nil
        )
        #endif
    }

    deinit {
        #if canImport(UIKit)
        NotificationCenter.default.removeObserver(self)
        #endif
    }

    #if canImport(UIKit)
    @objc private func handleMemoryWarning() {
        purgeAll()
    }
    #endif

    var chassisCount: Int { chassisEntries.count }
    var coneCount: Int { coneEntries.count }
    private(set) var purgeEpoch: UInt64 = 0

    public func purgeAll() {
        chassisEntries.removeAll(keepingCapacity: false)
        chassisOrder.removeAll(keepingCapacity: false)
        coneEntries.removeAll(keepingCapacity: false)
        coneOrder.removeAll(keepingCapacity: false)
        SpeakerProceduralTiles.shared.purgeAll()
        purgeEpoch &+= 1
    }

    /// Pure cache-only lookup safe to invoke inside SwiftUI `View.body` without re-entering `ImageRenderer`.
    func cachedChassisBitmap(
        driverRadius: CGFloat,
        screwTurn: Double,
        palette: SpeakerVisualPalette
    ) -> CachedBitmap? {
        guard driverRadius > 4 else { return nil }
        let isLargeBucket = driverRadius >= 110.0
        let screwTurnHalfDeg = ReChordSafeMath.safeRoundedInt(screwTurn * 2.0, min: -720, max: 720)
        let key = ChassisKey(
            isLargeBucket: isLargeBucket,
            screwTurnHalfDeg: screwTurnHalfDeg,
            frameLightRGB24: palette.rgb.frameLight.quantizedRGB24,
            frameDarkRGB24: palette.rgb.frameDark.quantizedRGB24,
            screwRGB24: palette.rgb.screw.quantizedRGB24
        )
        return chassisEntries[key]
    }

    /// Pure cache-only lookup safe to invoke inside SwiftUI `View.body` without re-entering `ImageRenderer`.
    func cachedConeBitmap(
        driverRadius: CGFloat,
        finish: SpeakerConeFinish,
        palette: SpeakerVisualPalette
    ) -> CachedBitmap? {
        guard driverRadius > 4 else { return nil }
        let isLargeBucket = driverRadius >= 110.0
        let key = ConeKey(
            isLargeBucket: isLargeBucket,
            finish: finish,
            coneRGB24: palette.rgb.cone.quantizedRGB24,
            coneDeepRGB24: palette.rgb.coneDeep.quantizedRGB24
        )
        return coneEntries[key]
    }

    /// Computes a memory-safe quantized backing scale so no texture exceeds `maxPixelDimension` per side
    /// on older/low-RAM devices while staying crisp on 2x and 3x Retina displays.
    static func effectiveRenderScale(
        points: CGSize,
        displayScale: CGFloat,
        maxPixelDimension: CGFloat = 1024
    ) -> CGFloat {
        let maxSide = max(1, max(points.width, points.height))
        let capped = min(max(1.0, displayScale), maxPixelDimension / maxSide)
        return max(1.0, floor(capped * 4.0) / 4.0)
    }

    func chassisBitmap(
        driverRadius: CGFloat,
        screwTurn: Double,
        palette: SpeakerVisualPalette,
        displayScale: CGFloat
    ) -> CachedBitmap? {
        guard driverRadius > 4 else { return nil }
        let isLargeBucket = driverRadius >= 110.0
        let canonicalRadius: CGFloat = isLargeBucket ? 240.0 : 80.0
        let canvasSide = canonicalRadius * Self.chassisCanvasFactor
        let renderScale = Self.effectiveRenderScale(
            points: CGSize(width: canvasSide, height: canvasSide),
            displayScale: displayScale
        )
        let screwTurnHalfDeg = ReChordSafeMath.safeRoundedInt(screwTurn * 2.0, min: -720, max: 720)
        let key = ChassisKey(
            isLargeBucket: isLargeBucket,
            screwTurnHalfDeg: screwTurnHalfDeg,
            frameLightRGB24: palette.rgb.frameLight.quantizedRGB24,
            frameDarkRGB24: palette.rgb.frameDark.quantizedRGB24,
            screwRGB24: palette.rgb.screw.quantizedRGB24
        )
        if let existing = chassisEntries[key] {
            touchLRU(key, in: &chassisOrder)
            return existing
        }

        let grain = SpeakerProceduralTiles.shared.grainImage
        let view = SpeakerStaticChassisCanvas(
            radius: canonicalRadius,
            screwTurn: Double(screwTurnHalfDeg) * 0.5,
            palette: palette,
            grainImage: grain
        )
        .frame(width: canvasSide, height: canvasSide)
        let renderer = ImageRenderer(content: view)
        renderer.proposedSize = ProposedViewSize(width: canvasSide, height: canvasSide)
        renderer.scale = renderScale
        renderer.isOpaque = false
        guard let cgImage = renderer.cgImage else { return nil }

        let bitmap = CachedBitmap(image: cgImage, scale: renderScale)
        insertLRU(key, value: bitmap, dict: &chassisEntries, order: &chassisOrder)
        return bitmap
    }

    func coneBitmap(
        driverRadius: CGFloat,
        finish: SpeakerConeFinish,
        palette: SpeakerVisualPalette,
        displayScale: CGFloat
    ) -> CachedBitmap? {
        guard driverRadius > 4 else { return nil }
        let isLargeBucket = driverRadius >= 110.0
        let canonicalDriverRadius: CGFloat = isLargeBucket ? 240.0 : 80.0
        let canonicalConeRadius = canonicalDriverRadius * CGFloat(SpeakerDriverGeometry.coneFraction)
        let canvasSide = canonicalConeRadius * Self.coneCanvasFactor
        let renderScale = Self.effectiveRenderScale(
            points: CGSize(width: canvasSide, height: canvasSide),
            displayScale: displayScale
        )
        let key = ConeKey(
            isLargeBucket: isLargeBucket,
            finish: finish,
            coneRGB24: palette.rgb.cone.quantizedRGB24,
            coneDeepRGB24: palette.rgb.coneDeep.quantizedRGB24
        )
        if let existing = coneEntries[key] {
            touchLRU(key, in: &coneOrder)
            return existing
        }

        let detailScale: CGFloat = isLargeBucket ? 1.0 : 0.5
        let grain = SpeakerProceduralTiles.shared.grainImage
        let weave = finish == .woven
            ? SpeakerProceduralTiles.shared.weaveTile(stepPoints: 4.0 * detailScale, renderScale: renderScale)
            : nil
        let view = SpeakerStaticConeCanvas(
            coneRadius: canonicalConeRadius,
            finish: finish,
            palette: palette,
            detailScale: detailScale,
            grainImage: grain,
            weaveTile: weave
        )
        .frame(width: canvasSide, height: canvasSide)
        let renderer = ImageRenderer(content: view)
        renderer.proposedSize = ProposedViewSize(width: canvasSide, height: canvasSide)
        renderer.scale = renderScale
        renderer.isOpaque = false
        guard let cgImage = renderer.cgImage else { return nil }

        let bitmap = CachedBitmap(image: cgImage, scale: renderScale)
        insertLRU(key, value: bitmap, dict: &coneEntries, order: &coneOrder)
        return bitmap
    }

    /// Pre-warms the opposite orientation's screw angle so Portrait ↔ Landscape rotation has 0 ms main-thread work.
    func prewarmOppositeOrientation(
        driverRadius: CGFloat,
        portraitScrewTurn: Double,
        fullView: Bool,
        finish: SpeakerConeFinish,
        palette: SpeakerVisualPalette,
        displayScale: CGFloat,
        currentlyLandscape: Bool
    ) {
        let targetLandscape = !currentlyLandscape
        let targetScrewTurn = fullView ? -12.5 : (targetLandscape ? 0.0 : portraitScrewTurn)
        _ = chassisBitmap(
            driverRadius: max(120.0, driverRadius),
            screwTurn: targetScrewTurn,
            palette: palette,
            displayScale: displayScale
        )
        _ = coneBitmap(
            driverRadius: max(120.0, driverRadius),
            finish: finish,
            palette: palette,
            displayScale: displayScale
        )
    }

    private func touchLRU<K: Hashable>(_ key: K, in order: inout [K]) {
        if let idx = order.firstIndex(of: key) {
            order.remove(at: idx)
        }
        order.append(key)
    }

    private func insertLRU<K: Hashable, V>(
        _ key: K,
        value: V,
        dict: inout [K: V],
        order: inout [K]
    ) {
        dict[key] = value
        touchLRU(key, in: &order)
        while order.count > maxEntriesPerKind {
            let evicted = order.removeFirst()
            dict.removeValue(forKey: evicted)
        }
    }
}
