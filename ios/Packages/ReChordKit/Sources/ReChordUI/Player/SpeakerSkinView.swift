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
import ReChordLibrary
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

private enum SpeakerLighting {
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
private struct SpeakerDeterministicRNG {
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
private final class SpeakerProceduralTiles {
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
internal final class SpeakerTextureCache: NSObject {
    static let shared = SpeakerTextureCache(maxEntriesPerKind: 10)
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

    init(maxEntriesPerKind: Int = 10) {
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

    func purgeAll() {
        chassisEntries.removeAll(keepingCapacity: false)
        chassisOrder.removeAll(keepingCapacity: false)
        coneEntries.removeAll(keepingCapacity: false)
        coneOrder.removeAll(keepingCapacity: false)
        SpeakerProceduralTiles.shared.purgeAll()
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

// MARK: - Shared Swap Visual State (Arc Glow & Cabinet Jolt Only Update During 820 ms Swap)

@MainActor
@Observable
private final class SpeakerSwapVisualState {
    var swapGlow: Double = 1.0
    var jolt: Double = 0.0
    @ObservationIgnored private var lastSubmittedGlow: Double = 1.0
    @ObservationIgnored private var lastSubmittedJolt: Double = 0.0

    /// Checks whether visual state changed without touching `@Observable` properties inside `TimelineView`.
    func claimUpdateIfNeeded(glow: Double, jolt: Double) -> Bool {
        let glowChanged = abs(lastSubmittedGlow - glow) > 0.004 || (glow == 1.0 && lastSubmittedGlow != 1.0)
        let joltChanged = abs(lastSubmittedJolt - jolt) > 0.004 || (jolt == 0.0 && lastSubmittedJolt != 0.0)
        guard glowChanged || joltChanged else { return false }
        lastSubmittedGlow = glow
        lastSubmittedJolt = jolt
        return true
    }

    func update(glow: Double, jolt: Double) {
        lastSubmittedGlow = glow
        lastSubmittedJolt = jolt
        if abs(self.swapGlow - glow) > 0.004 || (glow == 1.0 && self.swapGlow != 1.0) {
            self.swapGlow = glow
        }
        if abs(self.jolt - jolt) > 0.004 || (jolt == 0.0 && self.jolt != 0.0) {
            self.jolt = jolt
        }
    }
}

// MARK: - Reference-Type 60 Hz Cone Physics Driver (Single Pass/Frame, Zero @State Churn)

@MainActor
private final class SpeakerMotionDriver {
    struct Ripple: Sendable {
        let originX: Double
        let originY: Double
        let age: Double
        let strength: Double
    }

    struct Frame {
        let conePush: Double
        let screenPush: Double
        let coneScale: CGFloat
        let capScale: CGFloat
        let isSettled: Bool
        let swapGlow: Double
        let screenOldAlpha: Double
        let screenNewAlpha: Double
        let outgoingSong: Song?
        let jolt: Double
        let ripples: [Ripple]
    }

    private struct RippleSlot {
        var startTime: TimeInterval = 0
        var originX: Double = 0
        var originY: Double = 0
        var strength: Double = 0
    }

    private var spring = SpeakerSpringPhysics()
    private var follower = SpeakerFollowerPhysics()
    private var beatDetector = SpeakerBeatDetector()
    private var shownConePos: Double = 0
    private var shownCapPos: Double = 0
    private var lastTickTime: TimeInterval = 0
    private var elapsedPlaySeconds: Double = 0
    private var unheardDuration: Double = 0
    private var didNotifySettled: Bool = true

    // Unified SpeakerSwap + air ripples + cabinet jolt state (1:1 Android SpeakerDriver.kt)
    private var trackedSong: Song? = nil
    private var swapOutgoingSong: Song? = nil
    private var swapStartTime: TimeInterval? = nil
    private var swapDidLandKick: Bool = false
    private var joltStartTime: TimeInterval? = nil
    private var rippleSlots: [RippleSlot] = Array(repeating: RippleSlot(), count: 4)
    private var nextRippleSlot: Int = 0
    private static let rippleDuration: Double = 0.60

    var isSettled: Bool {
        spring.isSettled && follower.isSettled && swapStartTime == nil && joltStartTime == nil
            && shownConePos == 0 && shownCapPos == 0
    }

    var hasActiveSwap: Bool {
        swapStartTime != nil
    }

    func resetClock() {
        lastTickTime = 0
    }

    /// Synchronously reconciles song transitions during `body` evaluation so Frame 0 renders the
    /// outgoing cover art immediately without flashing the incoming track first.
    @discardableResult
    func reconcileSong(_ song: Song?, now: TimeInterval, allowSwap: Bool) -> Bool {
        let previous = trackedSong
        guard previous?.id != song?.id else {
            if let song {
                trackedSong = song
            }
            return false
        }
        trackedSong = song
        beatDetector.reset()
        unheardDuration = 0
        guard allowSwap, let prev = previous, song != nil else {
            swapOutgoingSong = nil
            swapStartTime = nil
            return false
        }
        swapOutgoingSong = prev
        startTrackSwap(at: now)
        return true
    }

    func onTrackChanged() {
        beatDetector.reset()
        unheardDuration = 0
    }

    func startTrackSwap(at now: TimeInterval) {
        swapStartTime = now
        swapDidLandKick = false
        joltStartTime = nil
        didNotifySettled = false
    }

    func emitRipple(at now: TimeInterval, strength: Double, normX: Double = 0, normY: Double = 0) {
        rippleSlots[nextRippleSlot] = RippleSlot(
            startTime: now,
            originX: normX,
            originY: normY,
            strength: min(1.0, max(0.0, strength))
        )
        nextRippleSlot = (nextRippleSlot + 1) % rippleSlots.count
        didNotifySettled = false
    }

    func onPause() {
        unheardDuration = 0
        didNotifySettled = false
    }

    func kick(strength: Double) {
        spring.kick(strength: strength)
        didNotifySettled = false
    }

    func consumeSettleNotificationIfNeeded(isDrivingMusic: Bool, frame: Frame) -> Bool {
        guard !isDrivingMusic, frame.isSettled, !didNotifySettled else { return false }
        didNotifySettled = true
        return true
    }

    func advance(
        now: TimeInterval,
        isPlaying: Bool,
        moveWithMusic: Bool,
        reduceAnimation: Bool,
        previewOnly: Bool,
        coneRadius: Double = 0,
        capRadius: Double = 0,
        sampleBassEnergy: (() -> Float)?
    ) -> Frame {
        guard !reduceAnimation else {
            lastTickTime = 0
            swapStartTime = nil
            swapOutgoingSong = nil
            joltStartTime = nil
            shownConePos = 0
            shownCapPos = 0
            return Frame(
                conePush: 0,
                screenPush: 0,
                coneScale: 1.0,
                capScale: 1.0,
                isSettled: true,
                swapGlow: 1.0,
                screenOldAlpha: 0.0,
                screenNewAlpha: 1.0,
                outgoingSong: nil,
                jolt: 0.0,
                ripples: []
            )
        }

        let musicAllowed = !previewOnly && moveWithMusic

        if lastTickTime == 0 {
            if !isPlaying
                && spring.isSettled
                && follower.isSettled
                && swapStartTime == nil
                && joltStartTime == nil
                && !hasActiveRipples(at: now) {
                spring.reset()
                follower.reset()
                shownConePos = 0
                shownCapPos = 0
            } else {
                lastTickTime = now
            }
            return currentFrame(
                now: now,
                coneRadius: coneRadius,
                capRadius: capRadius
            )
        }

        let dt = min(0.05, max(0.001, now - lastTickTime))
        lastTickTime = now

        var swapPower: Double = 1.0
        var swapAnticipation: Double = 0.0
        if let swapStart = swapStartTime {
            let t = (now - swapStart) / SpeakerSwapCurve.durationSeconds
            if t >= 1.0 {
                swapStartTime = nil
                swapOutgoingSong = nil
            } else {
                let curve = SpeakerSwapCurve(t: t)
                swapPower = curve.powerDown
                swapAnticipation = curve.anticipation
                if !swapDidLandKick && t >= SpeakerSwapCurve.landsT {
                    swapDidLandKick = true
                    spring.kick(strength: SpeakerSwapCurve.kickStrength)
                    joltStartTime = now
                    emitRipple(at: now, strength: 1.0)
                    emitRipple(at: now + 0.09, strength: 0.8)
                }
            }
        }

        let playingWithMusic = isPlaying && musicAllowed
        if playingWithMusic {
            didNotifySettled = false
            let prevSec = elapsedPlaySeconds
            elapsedPlaySeconds += dt

            var rest = swapAnticipation + SpeakerBeatDetector.fallbackBreath(seconds: elapsedPlaySeconds) * swapPower
            if swapPower > 0.5 {
                let heard = Double(sampleBassEnergy?() ?? -1)
                let kick: Double
                if heard >= 0 {
                    unheardDuration = 0
                    kick = beatDetector.feed(heard: heard, dt: dt)
                    rest += beatDetector.sway * swapPower
                } else {
                    unheardDuration += dt
                    if unheardDuration > 3.0,
                       SpeakerBeatDetector.fallbackBeat(from: prevSec, to: elapsedPlaySeconds) {
                        kick = SpeakerBeatDetector.fallbackKick(seconds: elapsedPlaySeconds)
                    } else {
                        kick = 0
                    }
                }
                if kick > 0 {
                    spring.kick(strength: kick * swapPower)
                    if kick >= 0.6 {
                        emitRipple(at: now, strength: min(1.0, kick))
                    }
                }
            }
            spring.step(dt: dt, rest: rest)
            follower.step(dt: dt, target: spring.position)
        } else {
            spring.step(dt: dt, rest: swapAnticipation)
            follower.step(dt: dt, target: spring.position)
            if spring.isSettled
                && follower.isSettled
                && swapStartTime == nil
                && joltStartTime == nil
                && !hasActiveRipples(at: now) {
                spring.reset()
                follower.reset()
                shownConePos = 0
                shownCapPos = 0
                lastTickTime = 0
            }
        }

        return currentFrame(
            now: now,
            coneRadius: coneRadius,
            capRadius: capRadius
        )
    }

    private func hasActiveRipples(at now: TimeInterval) -> Bool {
        rippleSlots.contains { slot in
            slot.startTime > 0 && (now - slot.startTime) < Self.rippleDuration
        }
    }

    private func currentFrame(
        now: TimeInterval,
        coneRadius: Double,
        capRadius: Double
    ) -> Frame {
        if SpeakerDriverGeometry.coneMoved(
            shown: shownConePos,
            next: spring.position,
            travelPx: coneRadius * SpeakerDriverGeometry.coneTravel
        ) {
            shownConePos = spring.position
        }
        if SpeakerDriverGeometry.coneMoved(
            shown: shownCapPos,
            next: follower.position,
            travelPx: capRadius * (SpeakerDriverGeometry.coneTravel + SpeakerDriverGeometry.screenTravel)
        ) {
            shownCapPos = follower.position
        }
        let coneScale = CGFloat(1.0 + shownConePos * SpeakerDriverGeometry.coneTravel)
        let capScale = CGFloat(
            1.0 + shownCapPos * (SpeakerDriverGeometry.coneTravel + SpeakerDriverGeometry.screenTravel)
        )

        var swapGlow = 1.0
        var screenOldAlpha = 0.0
        var screenNewAlpha = 1.0
        if let swapStart = swapStartTime {
            let t = (now - swapStart) / SpeakerSwapCurve.durationSeconds
            if t < 1.0 {
                let curve = SpeakerSwapCurve(t: t)
                swapGlow = curve.glow
                screenOldAlpha = t < SpeakerSwapCurve.offT ? curve.screenOld : 0.0
                screenNewAlpha = curve.screenNew
            }
        }

        var jolt = 0.0
        if let jStart = joltStartTime {
            let elapsed = max(0.0, now - jStart)
            let decayed = exp(-elapsed / SpeakerSwapCurve.joltDurationSeconds)
            if decayed < 0.01 {
                joltStartTime = nil
            } else {
                jolt = decayed
            }
        }

        var activeRipples: [Ripple] = []
        for slot in rippleSlots where slot.startTime > 0 {
            let age = (now - slot.startTime) / Self.rippleDuration
            if age >= 0 && age < 1.0 {
                activeRipples.append(
                    Ripple(originX: slot.originX, originY: slot.originY, age: age, strength: slot.strength)
                )
            }
        }

        let settledNow = isSettled && activeRipples.isEmpty
        return Frame(
            conePush: shownConePos,
            screenPush: shownCapPos,
            coneScale: coneScale,
            capScale: capScale,
            isSettled: settledNow,
            swapGlow: swapGlow,
            screenOldAlpha: screenOldAlpha,
            screenNewAlpha: screenNewAlpha,
            outgoingSong: swapStartTime != nil ? swapOutgoingSong : nil,
            jolt: jolt,
            ripples: activeRipples
        )
    }
}

// MARK: - Interactive Physical Speaker Driver View

/// Interactive physical Speaker Driver Now Playing skin (1:1 Android `SpeakerDriver.kt`).
public struct SpeakerSkinView: View {
    public let song: Song?
    public let isPlaying: Bool
    public let progress: Double
    public let clock: PlaybackClock?
    public let finish: SpeakerConeFinish
    public let colorMode: SpeakerColorMode
    public let customColorHex: String?
    public let fullView: Bool
    public let moveWithMusic: Bool
    public let reduceAnimation: Bool
    public let landscape: Bool
    public let tintSample: ArtworkTintSample
    public let previewOnly: Bool
    public let centeredPreview: Bool
    public let mountTopInset: Double
    public let maxDiscBottom: Double?
    public let sampleBassEnergy: (() -> Float)?
    public let hapticEnabled: Bool
    public let onSeekProgress: ((Double) -> Void)?
    public let onScrubChanged: ((Bool) -> Void)?
    public let onSkipNext: (() -> Void)?
    public let onSkipPrevious: (() -> Void)?

    @Environment(\.displayScale) private var displayScale
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.nowPlayingSheetGestureState) private var sheetGestureState
    @GestureState private var isArcDragActive: Bool = false
    @State private var scrubGestureToken = UUID()
    @State private var motionDriver = SpeakerMotionDriver()
    @State private var swapVisual = SpeakerSwapVisualState()
    @State private var hasActiveImpulse: Bool = false
    @State private var activeArcClaimed: Bool? = nil
    @State private var isScrubbingArc: Bool = false
    @State private var scrubPreviewProgress: Double?
    @State private var tapFlashOpacity: Double = 0
    @State private var swipeState = TrackSwipeState()
    @State private var cachedPortraitScrewTurn: Double = 0.0
    @State private var punchStartTime: TimeInterval = 0

    private var effectiveReduceAnimation: Bool {
        reduceAnimation || systemReduceMotion
    }

    static func coneCanvasSide(coneRadius: CGFloat) -> CGFloat {
        coneRadius * SpeakerTextureCache.coneCanvasFactor
    }

    public init(
        song: Song?,
        isPlaying: Bool,
        progress: Double = 0.32,
        clock: PlaybackClock? = nil,
        finish: SpeakerConeFinish = .paper,
        colorMode: SpeakerColorMode = .graphite,
        customColorHex: String? = nil,
        fullView: Bool = false,
        moveWithMusic: Bool = true,
        reduceAnimation: Bool = false,
        landscape: Bool = false,
        tintSample: ArtworkTintSample = .neutral,
        previewOnly: Bool = false,
        centeredPreview: Bool = false,
        mountTopInset: Double = 0,
        maxDiscBottom: Double? = nil,
        sampleBassEnergy: (() -> Float)? = nil,
        hapticEnabled: Bool = true,
        onSeekProgress: ((Double) -> Void)? = nil,
        onScrubChanged: ((Bool) -> Void)? = nil,
        onSkipNext: (() -> Void)? = nil,
        onSkipPrevious: (() -> Void)? = nil
    ) {
        self.song = song
        self.isPlaying = isPlaying
        self.progress = progress
        self.clock = clock
        self.finish = finish
        self.colorMode = colorMode
        self.customColorHex = customColorHex
        self.fullView = fullView
        self.moveWithMusic = moveWithMusic
        self.reduceAnimation = reduceAnimation
        self.landscape = landscape
        self.tintSample = tintSample
        self.previewOnly = previewOnly
        self.centeredPreview = centeredPreview
        self.mountTopInset = mountTopInset
        self.maxDiscBottom = maxDiscBottom
        self.sampleBassEnergy = sampleBassEnergy
        self.hapticEnabled = hapticEnabled
        self.onSeekProgress = onSeekProgress
        self.onScrubChanged = onScrubChanged
        self.onSkipNext = onSkipNext
        self.onSkipPrevious = onSkipPrevious
    }

    private var palette: SpeakerVisualPalette {
        SpeakerVisualPalette.resolve(
            finish: finish,
            colorMode: colorMode,
            customColorHex: customColorHex,
            tintSample: tintSample
        )
    }

    private var prewarmKey: String {
        let p = palette.rgb
        return "\(landscape)|\(fullView)|\(finish.rawValue)|\(p.frameLight.quantizedRGB24)|\(p.cone.quantizedRGB24)|\(Int(displayScale * 4))|\(previewOnly)|\(centeredPreview)"
    }

    public var body: some View {
        let resolvedPalette = palette
        let glowColor = SpeakerLighting.screenGlowColor(from: tintSample)
        let arcTintRGB = SpeakerLighting.arcTintRGB(from: tintSample)

        GeometryReader { geo in
            let geometry = SpeakerDriverGeometry(
                stageSize: SkinSize(width: geo.size.width, height: geo.size.height),
                mountTopInset: mountTopInset,
                maxDiscBottom: maxDiscBottom,
                landscape: landscape,
                whole: fullView,
                centered: centeredPreview,
                full: fullView
            )
            let center = CGPoint(x: geometry.center.x, y: geometry.center.y)
            let driverRadius = CGFloat(geometry.radius)
            let chassisSide = driverRadius * SpeakerTextureCache.chassisCanvasFactor
            let coneRadius = CGFloat(geometry.coneRadius)
            let coneSide = Self.coneCanvasSide(coneRadius: coneRadius)
            let capDiameter = max(16.0, CGFloat(geometry.capRadius * 2.0))
            let bezelDiameter = capDiameter * SpeakerLighting.bezelRatio

            let cachedChassis = SpeakerTextureCache.shared.chassisBitmap(
                driverRadius: driverRadius,
                screwTurn: geometry.screwTurn,
                palette: resolvedPalette,
                displayScale: displayScale
            )
            let cachedCone = SpeakerTextureCache.shared.coneBitmap(
                driverRadius: driverRadius,
                finish: finish,
                palette: resolvedPalette,
                displayScale: displayScale
            )

            ZStack(alignment: .topLeading) {
                SpeakerAnimatedDriverLayer(
                    stageSize: geo.size,
                    geometry: geometry,
                    palette: resolvedPalette,
                    chassisBitmap: cachedChassis,
                    chassisCanvasSide: chassisSide,
                    coneBitmap: cachedCone,
                    coneCanvasSide: coneSide,
                    coneRadius: coneRadius,
                    displayScale: displayScale,
                    center: center,
                    capDiameter: capDiameter,
                    bezelDiameter: bezelDiameter,
                    song: song,
                    glowColor: glowColor,
                    tapFlashOpacity: tapFlashOpacity,
                    isPlaying: isPlaying,
                    moveWithMusic: moveWithMusic,
                    reduceAnimation: effectiveReduceAnimation,
                    previewOnly: previewOnly,
                    centeredPreview: centeredPreview,
                    landscape: landscape,
                    sceneActive: scenePhase == .active,
                    hasActiveImpulse: hasActiveImpulse,
                    motionDriver: motionDriver,
                    swapVisual: swapVisual,
                    sampleBassEnergy: sampleBassEnergy,
                    onSettled: {
                        if hasActiveImpulse {
                            hasActiveImpulse = false
                        }
                    }
                )
                .allowsHitTesting(false)

                // Isolated curved seek arc (ONLY this tiny leaf subscribes to `clock?.progress`)
                if !centeredPreview {
                    SpeakerSeekArcLayer(
                        clock: clock,
                        fallbackProgress: progress,
                        scrubPreviewProgress: scrubPreviewProgress,
                        isScrubbingArc: isScrubbingArc,
                        geometry: geometry,
                        stageSize: geo.size,
                        fullView: fullView,
                        arcTintRGB: arcTintRGB,
                        reduceAnimation: effectiveReduceAnimation,
                        swapVisual: swapVisual,
                        durationSeconds: clock?.duration ?? song?.durationSeconds ?? 0,
                        previewOnly: previewOnly,
                        onSeekProgress: onSeekProgress
                    )
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .task(id: prewarmKey) {
                guard !previewOnly, !centeredPreview else { return }
                if !landscape {
                    cachedPortraitScrewTurn = geometry.screwTurn
                }
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled else { return }
                SpeakerTextureCache.shared.prewarmOppositeOrientation(
                    driverRadius: driverRadius,
                    portraitScrewTurn: cachedPortraitScrewTurn,
                    fullView: fullView,
                    finish: finish,
                    palette: resolvedPalette,
                    displayScale: displayScale,
                    currentlyLandscape: landscape
                )
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 0)
                    .updating($isArcDragActive) { _, state, _ in
                        state = true
                    }
                    .onChanged { value in
                        guard !previewOnly, !centeredPreview else { return }
                        if sheetGestureState?.isSheetDragging == true {
                            activeArcClaimed = false
                            sheetGestureState?.setChildGestureActive(false, token: scrubGestureToken)
                            if isScrubbingArc {
                                isScrubbingArc = false
                                scrubPreviewProgress = nil
                                onScrubChanged?(false)
                            }
                            return
                        }
                        if activeArcClaimed == nil {
                            punchStartTime = Date.timeIntervalSinceReferenceDate
                            let startPt = SkinPoint(x: value.startLocation.x, y: value.startLocation.y)
                            let hitTol = max(26.0, geometry.radius * 0.12)
                            if geometry.isOnArc(startPt, tolerance: hitTol) {
                                activeArcClaimed = true
                                isScrubbingArc = true
                                sheetGestureState?.setChildGestureActive(true, token: scrubGestureToken)
                                onScrubChanged?(true)
                                ReChordHaptics.tap(enabled: hapticEnabled)
                            } else {
                                activeArcClaimed = false
                            }
                        }
                        if activeArcClaimed == true && isScrubbingArc {
                            let pt = SkinPoint(x: value.location.x, y: value.location.y)
                            scrubPreviewProgress = geometry.progress(at: pt)
                        }
                    }
                    .onEnded { value in
                        let wasArc = activeArcClaimed == true
                        activeArcClaimed = nil
                        sheetGestureState?.setChildGestureActive(false, token: scrubGestureToken)
                        guard !previewOnly, !centeredPreview else { return }
                        if wasArc && isScrubbingArc {
                            let pt = SkinPoint(x: value.location.x, y: value.location.y)
                            let finalProgress = scrubPreviewProgress ?? geometry.progress(at: pt)
                            isScrubbingArc = false
                            scrubPreviewProgress = nil
                            onScrubChanged?(false)
                            onSeekProgress?(finalProgress)
                        } else if !wasArc {
                            // Android SpeakerScrubber punch gesture: only claim on lift if finger stayed inside touch slop & <= 500ms.
                            let dx = value.location.x - value.startLocation.x
                            let dy = value.location.y - value.startLocation.y
                            let moved = hypot(dx, dy)
                            let elapsed = Date.timeIntervalSinceReferenceDate - punchStartTime
                            if moved < 14.0 && elapsed <= 0.50 && sheetGestureState?.isSheetDragging != true {
                                let startPt = SkinPoint(x: value.startLocation.x, y: value.startLocation.y)
                                let strength = geometry.punchStrength(at: startPt)
                                if strength > 0 {
                                    let normX = (startPt.x - geometry.center.x) / max(1.0, geometry.coneRadius)
                                    let normY = (startPt.y - geometry.center.y) / max(1.0, geometry.coneRadius)
                                    triggerConePunch(strength: strength, normX: normX, normY: normY)
                                }
                            }
                        }
                    }
            )
            .onChange(of: isArcDragActive) { _, active in
                if !active {
                    activeArcClaimed = nil
                    sheetGestureState?.setChildGestureActive(false, token: scrubGestureToken)
                    if isScrubbingArc {
                        isScrubbingArc = false
                        scrubPreviewProgress = nil
                        onScrubChanged?(false)
                    }
                }
            }
            .onChange(of: sheetGestureState?.isSheetDragging ?? false) { _, dragging in
                if dragging {
                    activeArcClaimed = isArcDragActive ? false : nil
                    sheetGestureState?.setChildGestureActive(false, token: scrubGestureToken)
                    if isScrubbingArc {
                        isScrubbingArc = false
                        scrubPreviewProgress = nil
                        onScrubChanged?(false)
                    }
                }
            }
            .onDisappear {
                activeArcClaimed = nil
                sheetGestureState?.setChildGestureActive(false, token: scrubGestureToken)
                if isScrubbingArc {
                    isScrubbingArc = false
                    scrubPreviewProgress = nil
                    onScrubChanged?(false)
                }
            }
            // Horizontal track swipe in BOTH Portrait and Landscape (cabinet holds still while playing SpeakerSwap!)
            .alternateTrackSwipe(
                enabled: !previewOnly && !centeredPreview && !isScrubbingArc && (onSkipNext != nil || onSkipPrevious != nil),
                reduceMotion: effectiveReduceAnimation,
                hapticEnabled: hapticEnabled,
                state: $swipeState,
                onSkipNext: { onSkipNext?() },
                onSkipPrevious: { onSkipPrevious?() }
            )
        }
        .onChange(of: song?.id) { _, _ in
            activeArcClaimed = nil
            sheetGestureState?.setChildGestureActive(false, token: scrubGestureToken)
            if isScrubbingArc {
                isScrubbingArc = false
                scrubPreviewProgress = nil
                onScrubChanged?(false)
            }
            guard !effectiveReduceAnimation, !previewOnly, !centeredPreview else { return }
            if motionDriver.hasActiveSwap || !motionDriver.isSettled {
                hasActiveImpulse = true
            }
        }
        .onChange(of: isPlaying) { _, playing in
            if !playing {
                motionDriver.onPause()
                if !motionDriver.isSettled && !effectiveReduceAnimation && !previewOnly {
                    hasActiveImpulse = true
                }
            } else {
                motionDriver.resetClock()
            }
        }
        .onChange(of: moveWithMusic) { _, moving in
            if !moving {
                motionDriver.onPause()
                if !motionDriver.isSettled && !effectiveReduceAnimation && !previewOnly {
                    hasActiveImpulse = true
                }
            } else {
                motionDriver.resetClock()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                motionDriver.resetClock()
            }
        }
        .onDisappear {
            motionDriver.resetClock()
            swapVisual.update(glow: 1.0, jolt: 0.0)
        }
    }

    private func triggerConePunch(strength: Double, normX: Double, normY: Double) {
        if strength > 0.85 {
            ReChordHaptics.medium(enabled: hapticEnabled)
        } else {
            ReChordHaptics.tap(enabled: hapticEnabled)
        }
        if effectiveReduceAnimation {
            tapFlashOpacity = 1.0
            withAnimation(.easeOut(duration: 0.15)) {
                tapFlashOpacity = 0
            }
        } else {
            motionDriver.kick(strength: 1.2 * strength)
            motionDriver.emitRipple(
                at: Date.timeIntervalSinceReferenceDate,
                strength: strength,
                normX: normX,
                normY: normY
            )
            hasActiveImpulse = true
        }
    }
}

// MARK: - Isolated 60 Hz GPU-Scaled Driver, Dynamic Surround, Cone & Center Screen Layer

private struct SpeakerAnimatedDriverLayer: View {
    let stageSize: CGSize
    let geometry: SpeakerDriverGeometry
    let palette: SpeakerVisualPalette
    let chassisBitmap: SpeakerTextureCache.CachedBitmap?
    let chassisCanvasSide: CGFloat
    let coneBitmap: SpeakerTextureCache.CachedBitmap?
    let coneCanvasSide: CGFloat
    let coneRadius: CGFloat
    let displayScale: CGFloat
    let center: CGPoint
    let capDiameter: CGFloat
    let bezelDiameter: CGFloat
    let song: Song?
    let glowColor: Color
    let tapFlashOpacity: Double
    let isPlaying: Bool
    let moveWithMusic: Bool
    let reduceAnimation: Bool
    let previewOnly: Bool
    let centeredPreview: Bool
    let landscape: Bool
    let sceneActive: Bool
    let hasActiveImpulse: Bool
    let motionDriver: SpeakerMotionDriver
    let swapVisual: SpeakerSwapVisualState
    let sampleBassEnergy: (() -> Float)?
    let onSettled: @MainActor @Sendable () -> Void

    @Environment(\.nowPlayingSheetController) private var sheetController

    private var isDrivingMusic: Bool {
        !previewOnly && isPlaying && moveWithMusic
    }

    private var pauseTimeline: Bool {
        if reduceAnimation || !sceneActive { return true }
        if previewOnly { return true }
        return !isDrivingMusic && !hasActiveImpulse && !motionDriver.hasActiveSwap
    }

    var body: some View {
        let _ = motionDriver.reconcileSong(
            song,
            now: Date.timeIntervalSinceReferenceDate,
            allowSwap: !reduceAnimation && !previewOnly && !centeredPreview
        )
        let dockEnabled = !landscape && !previewOnly && !centeredPreview
        let hideCapArtworkForDock = dockEnabled && (sheetController?.isDockFlightVisible ?? false)
        let driverRadius = CGFloat(geometry.radius)
        let grainImage = SpeakerProceduralTiles.shared.grainImage
        let pixelGridTile = SpeakerProceduralTiles.shared.pixelGridTile(renderScale: displayScale)

        TimelineView(.animation(paused: pauseTimeline)) { timeline in
            let pixelScale = max(1.0, Double(displayScale))
            let motion = motionDriver.advance(
                now: timeline.date.timeIntervalSinceReferenceDate,
                isPlaying: isPlaying,
                moveWithMusic: moveWithMusic,
                reduceAnimation: reduceAnimation,
                previewOnly: previewOnly,
                coneRadius: Double(coneRadius) * pixelScale,
                capRadius: Double(capDiameter * 0.5) * pixelScale,
                sampleBassEnergy: sampleBassEnergy
            )
            let _ = syncAndNotify(motion)
            let joltScale = CGFloat(1.0 + 0.012 * motion.jolt)
            let joltY = CGFloat(2.0 * motion.jolt)
            let capRelativeScale = CGFloat(motion.capScale) / max(0.001, CGFloat(motion.coneScale))

            ZStack(alignment: .topLeading) {
                // 1. Speaker drop shadow on backdrop (exact `speakerShadow()` in `SpeakerDriver.kt`, omitted when centered)
                if !centeredPreview && driverRadius > 4 {
                    let shadowR = driverRadius * 1.22
                    Circle()
                        .fill(
                            RadialGradient(
                                stops: [
                                    .init(color: .black.opacity(0.60), location: 0.70),
                                    .init(color: .black.opacity(0.25), location: 0.88),
                                    .init(color: .clear, location: 1.0),
                                ],
                                center: .center,
                                startRadius: 0,
                                endRadius: shadowR
                            )
                        )
                        .frame(width: shadowR * 2, height: shadowR * 2)
                        .scaleEffect(joltScale)
                        .position(
                            x: center.x + driverRadius * 0.06,
                            y: center.y + driverRadius * 0.24 + joltY
                        )
                }

                // 2. Cached cast-metal frame + bevels + 8 Phillips cross-head screws
                if let chassisBitmap {
                    Image(decorative: chassisBitmap.image, scale: chassisBitmap.scale)
                        .resizable()
                        .interpolation(.medium)
                        .frame(width: chassisCanvasSide, height: chassisCanvasSide)
                        .scaleEffect(joltScale)
                        .position(x: center.x, y: center.y + joltY)
                }

                // 3. Dynamic rolling rubber surround (crest & shadow react to cone push in real time)
                if driverRadius > 4 {
                    SpeakerDynamicSurroundCanvas(
                        driverRadius: driverRadius,
                        coneRadius: coneRadius,
                        palette: palette,
                        push: motion.conePush,
                        glow: motion.swapGlow,
                        grainImage: grainImage
                    )
                    .frame(width: driverRadius * 1.80, height: driverRadius * 1.80)
                    .scaleEffect(joltScale)
                    .position(x: center.x, y: center.y + joltY)
                }

                // 4. Unified centered cone container (cone texture, push sheen / pull depth, air ripples, center screen)
                ZStack(alignment: .center) {
                    if let coneBitmap {
                        Image(decorative: coneBitmap.image, scale: coneBitmap.scale)
                            .resizable()
                            .interpolation(.medium)
                            .frame(width: coneCanvasSide, height: coneCanvasSide)
                    }

                    // Dynamic cone push sheen, pull depth & air ripples (exact `SpeakerDriver.kt L1290–1324`)
                    if abs(motion.conePush) > 0.02 || !motion.ripples.isEmpty {
                        Canvas { ctx, canvasSize in
                            let c = CGPoint(x: canvasSize.width * 0.5, y: canvasSize.height * 0.5)
                            let rc = coneRadius
                            let capEdge = rc * CGFloat(SpeakerDriverGeometry.capFraction / SpeakerDriverGeometry.coneFraction) * SpeakerLighting.bezelRatio
                            let coneRect = CGRect(x: c.x - rc, y: c.y - rc, width: rc * 2, height: rc * 2)
                            let conePath = Path(ellipseIn: coneRect)

                            if motion.conePush > 0.02 {
                                let sheenAlpha = 0.16 * min(1.0, motion.conePush)
                                ctx.fill(
                                    conePath,
                                    with: .conicGradient(
                                        SpeakerLighting.lobeGradient(
                                            peaks: [SpeakerLighting.lightAngle - 5.0, SpeakerLighting.awayAngle - 5.0],
                                            alpha: sheenAlpha
                                        ),
                                        center: c
                                    )
                                )
                            } else if motion.conePush < -0.02 {
                                let depthAlpha = min(0.5, -0.7 * motion.conePush)
                                let capShare = Double(capEdge / max(1, rc))
                                ctx.fill(
                                    conePath,
                                    with: .radialGradient(
                                        Gradient(stops: [
                                            .init(color: .black.opacity(depthAlpha), location: min(0.75, capShare)),
                                            .init(color: .black.opacity(0.25 * depthAlpha), location: 0.80),
                                            .init(color: .black.opacity(0.60 * depthAlpha), location: 1.0),
                                        ]),
                                        center: c,
                                        startRadius: 0,
                                        endRadius: rc
                                    )
                                )
                            }

                            if !motion.ripples.isEmpty {
                                for ripple in motion.ripples {
                                    let fromCenter = abs(ripple.originX) < 0.001 && abs(ripple.originY) < 0.001
                                    let pt = CGPoint(
                                        x: c.x + CGFloat(ripple.originX) * rc,
                                        y: c.y + CGFloat(ripple.originY) * rc
                                    )
                                    let r = fromCenter
                                        ? capEdge + max(0, rc - capEdge - 3.0) * CGFloat(ripple.age)
                                        : 4.0 + rc * 0.8 * CGFloat(ripple.age)
                                    let fade = 1.0 - ripple.age
                                    let wWhite = CGFloat(2.5 * (1.0 - ripple.age * 0.5))
                                    let wBlack = CGFloat(2.0 * (1.0 - ripple.age * 0.5))
                                    let rect = CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2)
                                    let outerRect = rect.insetBy(dx: -2.0, dy: -2.0)

                                    if fromCenter {
                                        ctx.stroke(
                                            Path(ellipseIn: rect),
                                            with: .color(.white.opacity(0.26 * ripple.strength * fade)),
                                            lineWidth: wWhite
                                        )
                                        ctx.stroke(
                                            Path(ellipseIn: outerRect),
                                            with: .color(.black.opacity(0.18 * ripple.strength * fade)),
                                            lineWidth: wBlack
                                        )
                                    } else {
                                        var clipped = ctx
                                        clipped.clip(to: conePath)
                                        clipped.stroke(
                                            Path(ellipseIn: rect),
                                            with: .color(.white.opacity(0.26 * ripple.strength * fade)),
                                            lineWidth: wWhite
                                        )
                                        clipped.stroke(
                                            Path(ellipseIn: outerRect),
                                            with: .color(.black.opacity(0.18 * ripple.strength * fade)),
                                            lineWidth: wBlack
                                        )
                                    }
                                }
                            }
                        }
                        .frame(width: coneCanvasSide, height: coneCanvasSide)
                    }

                    SpeakerCenterCapView(
                        song: song,
                        swapOutgoingSong: previewOnly ? nil : motion.outgoingSong,
                        capDiameter: capDiameter,
                        bezelDiameter: bezelDiameter,
                        screenPush: motion.screenPush,
                        tapFlashOpacity: tapFlashOpacity,
                        glowColor: glowColor,
                        screenNewAlpha: motion.screenNewAlpha,
                        screenOldAlpha: motion.screenOldAlpha,
                        hideArtworkForDock: hideCapArtworkForDock,
                        pixelGridTile: pixelGridTile
                    )
                    .equatable()
                    .scaleEffect(capRelativeScale)
                }
                .frame(width: coneCanvasSide, height: coneCanvasSide)
                .scaleEffect(CGFloat(motion.coneScale) * joltScale)
                .position(x: center.x, y: center.y + joltY)
            }
            .frame(width: stageSize.width, height: stageSize.height)
        }
        // Stationary, unscaled dock target outside TimelineView & 60Hz bass scaleEffect so
        // geometry is measured only on layout changes and previews never hijack the live anchor.
        .overlay(alignment: .topLeading) {
            Color.clear
                .frame(width: capDiameter, height: capDiameter)
                .nowPlayingDockTarget(
                    cornerRadius: capDiameter * 0.5,
                    landsAt: NowPlayingSheetMotionMath.dockReelCoverLandsAt,
                    usesCustomShapeMask: false,
                    enabled: dockEnabled
                )
                .position(x: center.x, y: center.y)
                .allowsHitTesting(false)
        }
    }

    private func syncAndNotify(_ frame: SpeakerMotionDriver.Frame) {
        let visualChanged = swapVisual.claimUpdateIfNeeded(glow: frame.swapGlow, jolt: frame.jolt)
        let settled = motionDriver.consumeSettleNotificationIfNeeded(isDrivingMusic: isDrivingMusic, frame: frame)
        if visualChanged || settled {
            let glow = frame.swapGlow
            let jolt = frame.jolt
            let visual = swapVisual
            let callback = onSettled
            Task { @MainActor in
                if visualChanged {
                    visual.update(glow: glow, jolt: jolt)
                }
                if settled {
                    callback()
                }
            }
        }
    }
}

// MARK: - Dynamic Rubber Surround Canvas (1:1 Android `drawSpeakerSurround`)

private struct SpeakerDynamicSurroundCanvas: View {
    let driverRadius: CGFloat
    let coneRadius: CGFloat
    let palette: SpeakerVisualPalette
    let push: Double
    let glow: Double
    let grainImage: CGImage?

    var body: some View {
        Canvas { ctx, canvasSize in
            let c = CGPoint(x: canvasSize.width * 0.5, y: canvasSize.height * 0.5)
            Self.drawSurround(
                ctx: &ctx,
                center: c,
                driverRadius: driverRadius,
                coneRadius: coneRadius,
                palette: palette,
                push: push,
                glow: glow,
                grainImage: grainImage
            )
        }
    }

    static func drawSurround(
        ctx: inout GraphicsContext,
        center c: CGPoint,
        driverRadius r: CGFloat,
        coneRadius: CGFloat,
        palette: SpeakerVisualPalette,
        push: Double,
        glow: Double,
        grainImage: CGImage?
    ) {
        let outer = r * CGFloat(SpeakerDriverGeometry.surroundOuterFraction)
        let rim = coneRadius * CGFloat(1.0 + SpeakerDriverGeometry.coneTravel * push)
        let inner = rim - r * 0.01
        let width = max(1.0, outer - inner)
        let mid = (inner + outer) * 0.5
        let f0 = Double(max(0.0, min(0.95, inner / max(1.0, outer))))
        let crestAt = SpeakerDriverGeometry.surroundCrest(push: push)

        let whiteRGB = SpeakerRGB(r: 1, g: 1, b: 1)
        let blackRGB = SpeakerRGB(r: 0, g: 0, b: 0)
        let rubberHighlight = min(0.20, max(0.03, 0.10 + 0.07 * push * glow))
        let rubberColor = SpeakerLighting.lerpColor(palette.rgb.surround, whiteRGB, fraction: rubberHighlight)
        let innerDark = SpeakerLighting.lerpColor(palette.rgb.surround, blackRGB, fraction: 0.40)
        let outerDark = SpeakerLighting.lerpColor(palette.rgb.surround, blackRGB, fraction: 0.50)

        let midRect = CGRect(x: c.x - mid, y: c.y - mid, width: mid * 2, height: mid * 2)
        let midPath = Path(ellipseIn: midRect)

        ctx.stroke(
            midPath,
            with: .radialGradient(
                Gradient(stops: [
                    .init(color: palette.surround, location: 0.0),
                    .init(color: innerDark, location: f0),
                    .init(color: rubberColor, location: f0 + (1.0 - f0) * crestAt),
                    .init(color: outerDark, location: 1.0),
                ]),
                center: c,
                startRadius: 0,
                endRadius: outer
            ),
            lineWidth: width
        )

        // Subtle grain along rubber roll (alpha 0.05)
        if let grainImage {
            let ringPath = midPath.strokedPath(StrokeStyle(lineWidth: width))
            var grainCtx = ctx
            grainCtx.opacity = 0.05
            grainCtx.fill(
                ringPath,
                with: .tiledImage(Image(decorative: grainImage, scale: 2.0))
            )
        }

        // Layered crest highlight & shade lobes (3 passes: 0.5, 0.3, 0.14)
        let crest = inner + width * CGFloat(crestAt)
        let room = max(0.5, 2.0 * min(crest - inner, outer - crest))
        let lit = min(1.0, max(0.2, 0.5 + 0.5 * push * glow))
        let crestRect = CGRect(x: c.x - crest, y: c.y - crest, width: crest * 2, height: crest * 2)
        let crestPath = Path(ellipseIn: crestRect)
        let crestLobe = SpeakerLighting.lobeGradient(peaks: [SpeakerLighting.lightAngle], alpha: 0.22 * lit, width: 95.0, tint: .white)
        let shadeLobe = SpeakerLighting.surroundShadeLobe
        for share in [0.5, 0.3, 0.14] as [CGFloat] {
            ctx.stroke(crestPath, with: .conicGradient(crestLobe, center: c), lineWidth: room * share)
            ctx.stroke(crestPath, with: .conicGradient(shadeLobe, center: c), lineWidth: room * share * 1.4)
        }

        // Cone drop shadow onto rubber surround when pushed out, or overall shade when pulled in
        if push > 0 {
            let fall = CGPoint(x: c.x + 0.02 * r * CGFloat(push), y: c.y + 0.03 * r * CGFloat(push))
            ctx.stroke(
                midPath,
                with: .radialGradient(
                    Gradient(stops: [
                        .init(color: .black.opacity(min(0.60, 0.55 * push)), location: 0.90),
                        .init(color: .clear, location: 1.0),
                    ]),
                    center: fall,
                    startRadius: 0,
                    endRadius: rim * 1.09
                ),
                lineWidth: width
            )
        } else if push < 0 {
            ctx.stroke(
                midPath,
                with: .color(.black.opacity(min(0.40, -0.40 * push))),
                lineWidth: width
            )
        }
    }
}

// MARK: - Center Screen Bezel, Artwork & Glass (1:1 Android `drawScreenBezel` + `ScreenGlass`)

private struct SpeakerCenterCapView: View, Equatable {
    let song: Song?
    let swapOutgoingSong: Song?
    let capDiameter: CGFloat
    let bezelDiameter: CGFloat
    let screenPush: Double
    let tapFlashOpacity: Double
    let glowColor: Color
    let screenNewAlpha: Double
    let screenOldAlpha: Double
    let hideArtworkForDock: Bool
    let pixelGridTile: (image: CGImage, scale: CGFloat)?

    nonisolated static func == (lhs: SpeakerCenterCapView, rhs: SpeakerCenterCapView) -> Bool {
        lhs.song?.id == rhs.song?.id &&
            lhs.song?.thumbnailURL == rhs.song?.thumbnailURL &&
            lhs.song?.localURL == rhs.song?.localURL &&
            lhs.swapOutgoingSong?.id == rhs.swapOutgoingSong?.id &&
            lhs.capDiameter == rhs.capDiameter &&
            lhs.bezelDiameter == rhs.bezelDiameter &&
            abs(lhs.screenPush - rhs.screenPush) < 0.005 &&
            lhs.tapFlashOpacity == rhs.tapFlashOpacity &&
            lhs.glowColor == rhs.glowColor &&
            lhs.hideArtworkForDock == rhs.hideArtworkForDock &&
            abs(lhs.screenNewAlpha - rhs.screenNewAlpha) < 0.005 &&
            abs(lhs.screenOldAlpha - rhs.screenOldAlpha) < 0.005
    }

    var body: some View {
        let capRadius = capDiameter * 0.5
        let bezelRadius = bezelDiameter * 0.5
        let boxSide = capDiameter * SpeakerLighting.screenBoxRatio
        let litIntensity = hideArtworkForDock ? 0.0 : max(screenOldAlpha, screenNewAlpha)

        ZStack(alignment: .center) {
            // Bezel, cone glow, dynamic shadow, chrome lip & inner glass seat (exact `drawScreenBezel`)
            Canvas { ctx, canvasSize in
                let c = CGPoint(x: canvasSize.width * 0.5, y: canvasSize.height * 0.5)
                Self.drawBezel(
                    ctx: &ctx,
                    center: c,
                    capRadius: capRadius,
                    bezelRadius: bezelRadius,
                    push: screenPush,
                    lit: litIntensity,
                    glowColor: glowColor
                )
            }
            .frame(width: boxSide, height: boxSide)

            // Circular artwork display + SpeakerSwap outgoing overlay
            ZStack(alignment: .center) {
                Group {
                    if let song {
                        SongArtworkView(
                            song: song,
                            size: capDiameter,
                            cornerRadius: capRadius,
                            showBorder: false,
                            preservePreviousDuringLoad: true,
                            preferredPixelSize: 1024
                        )
                        .environment(\.rechordSquareVideoThumbnails, true)
                    } else {
                        Circle()
                            .fill(
                                LinearGradient(
                                    colors: [Color(red: 0x23 / 255.0, green: 0x24 / 255.0, blue: 0x2C / 255.0),
                                             Color(red: 0x0A / 255.0, green: 0x0A / 255.0, blue: 0x0D / 255.0)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .overlay(
                                Image(systemName: "hifispeaker.fill")
                                    .font(.system(size: capDiameter * 0.32, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.40))
                            )
                    }
                }
                if screenNewAlpha < 0.995 {
                    Color.black.opacity(max(0, min(1, 1.0 - screenNewAlpha)))
                }
                if let outgoing = swapOutgoingSong, screenOldAlpha > 0.01 {
                    SongArtworkView(
                        song: outgoing,
                        size: capDiameter,
                        cornerRadius: capRadius,
                        showBorder: false,
                        preservePreviousDuringLoad: true,
                        preferredPixelSize: 1024
                    )
                    .environment(\.rechordSquareVideoThumbnails, true)
                    .overlay(Color.black.opacity(max(0, min(1, 1.0 - screenOldAlpha))))
                }
            }
            .frame(width: capDiameter, height: capDiameter)
            .clipShape(Circle())
            .opacity(hideArtworkForDock ? 0 : 1)

            // Screen glass overlay: pixel grid, vignette, sliding diagonal reflection, rim light, specular glint
            Canvas { ctx, canvasSize in
                let c = CGPoint(x: canvasSize.width * 0.5, y: canvasSize.height * 0.5)
                let r = min(canvasSize.width, canvasSize.height) * 0.5
                let fullRect = CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
                let clipPath = Path(ellipseIn: fullRect)
                ctx.clip(to: clipPath)

                // 1. Fine 2pt pixel grid
                if let pixelGridTile {
                    ctx.fill(
                        clipPath,
                        with: .tiledImage(Image(decorative: pixelGridTile.image, scale: pixelGridTile.scale))
                    )
                }

                // 2. Circular vignette (0.62..1.0 black 0.42)
                ctx.fill(
                    clipPath,
                    with: .radialGradient(
                        Gradient(stops: [
                            .init(color: .clear, location: 0.62),
                            .init(color: .black.opacity(0.42), location: 1.0),
                        ]),
                        center: c,
                        startRadius: 0,
                        endRadius: r
                    )
                )

                // 3. Sliding diagonal reflection (`shift = 4 * screenPush`)
                let shift = CGFloat(4.0 * screenPush)
                let reflCenter = CGPoint(x: c.x - shift, y: c.y - shift)
                let reflR = r * 1.2
                ctx.fill(
                    Path(ellipseIn: CGRect(x: reflCenter.x - reflR, y: reflCenter.y - reflR, width: reflR * 2, height: reflR * 2)),
                    with: .linearGradient(
                        Gradient(stops: [
                            .init(color: .white.opacity(0.20), location: 0.0),
                            .init(color: .white.opacity(0.05), location: 0.42),
                            .init(color: .clear, location: 0.43),
                        ]),
                        startPoint: CGPoint(x: reflCenter.x - r, y: reflCenter.y - r),
                        endPoint: CGPoint(x: reflCenter.x + r, y: reflCenter.y + r)
                    )
                )

                // 4. Lower-right rim light (0.86..1.0 white 0.14)
                ctx.fill(
                    clipPath,
                    with: .radialGradient(
                        Gradient(stops: [
                            .init(color: .clear, location: 0.86),
                            .init(color: .white.opacity(0.14), location: 1.0),
                        ]),
                        center: CGPoint(x: c.x + r * 0.06, y: c.y + r * 0.06),
                        startRadius: 0,
                        endRadius: r
                    )
                )

                // 5. Specular top-left glint (`r * 0.12` at `-0.48r, -0.52r - shift`)
                let glintCenter = CGPoint(x: c.x - r * 0.48 - shift, y: c.y - r * 0.52 - shift)
                let glintR = r * 0.12
                let glintAlpha = min(1.0, 0.55 + 0.25 * min(1.0, max(0.0, screenPush)) + 0.45 * tapFlashOpacity)
                ctx.fill(
                    Path(ellipseIn: CGRect(x: glintCenter.x - glintR, y: glintCenter.y - glintR, width: glintR * 2, height: glintR * 2)),
                    with: .radialGradient(
                        Gradient(colors: [.white.opacity(glintAlpha), .clear]),
                        center: glintCenter,
                        startRadius: 0,
                        endRadius: glintR
                    )
                )

                // 6. Reduced-motion tap flash
                if tapFlashOpacity > 0.005 {
                    ctx.fill(clipPath, with: .color(.white.opacity(0.18 * tapFlashOpacity)))
                }
            }
            .frame(width: capDiameter, height: capDiameter)
            .clipShape(Circle())
            .opacity(hideArtworkForDock ? 0 : 1)
        }
        .frame(width: boxSide, height: boxSide)
    }

    static func drawBezel(
        ctx: inout GraphicsContext,
        center c: CGPoint,
        capRadius cap: CGFloat,
        bezelRadius bezel: CGFloat,
        push: Double,
        lit: Double,
        glowColor: Color
    ) {
        // 1. Screen glow cast onto surrounding cone
        if lit > 0.005 {
            let glowR = bezel * 1.6
            ctx.fill(
                Path(ellipseIn: CGRect(x: c.x - glowR, y: c.y - glowR, width: glowR * 2, height: glowR * 2)),
                with: .radialGradient(
                    Gradient(stops: [
                        .init(color: glowColor.opacity(0.20 * min(1.0, lit)), location: 1.0 / 1.6),
                        .init(color: .clear, location: 1.0),
                    ]),
                    center: c,
                    startRadius: 0,
                    endRadius: glowR
                )
            )
        }

        // 2. Dynamic offset shadow lengthening as the screen pushes out
        let lift = cap * CGFloat(0.07 + 0.08 * min(1.5, max(-0.8, push)))
        let shadowCenter = CGPoint(x: c.x + lift, y: c.y + lift * 1.2)
        let shadowR = bezel * 1.18
        ctx.fill(
            Path(ellipseIn: CGRect(x: shadowCenter.x - shadowR, y: shadowCenter.y - shadowR, width: shadowR * 2, height: shadowR * 2)),
            with: .radialGradient(
                Gradient(stops: [
                    .init(color: .black.opacity(0.50), location: 0.78),
                    .init(color: .clear, location: 1.0),
                ]),
                center: shadowCenter,
                startRadius: 0,
                endRadius: shadowR
            )
        )

        // 3. Metallic bezel body (`#3A3B44 -> #0C0C10`)
        let bezelRect = CGRect(x: c.x - bezel, y: c.y - bezel, width: bezel * 2, height: bezel * 2)
        let bezelPath = Path(ellipseIn: bezelRect)
        ctx.fill(
            bezelPath,
            with: .linearGradient(
                Gradient(colors: [
                    Color(red: 0x3A / 255.0, green: 0x3B / 255.0, blue: 0x44 / 255.0),
                    Color(red: 0x0C / 255.0, green: 0x0C / 255.0, blue: 0x10 / 255.0),
                ]),
                startPoint: CGPoint(x: c.x - bezel, y: c.y - bezel),
                endPoint: CGPoint(x: c.x + bezel, y: c.y + bezel)
            )
        )

        // 4. Outer chrome lip bevel (`light: 0.55, dark: 0.55`, width `0.03 * bezel`)
        ctx.stroke(
            bezelPath,
            with: .conicGradient(SpeakerLighting.outerBezelBevel, center: c),
            lineWidth: max(0.8, bezel * 0.03)
        )

        // 5. Inner glass seat bevel (`light: 0.22, dark: 0.60, toward: AWAY`, radius `cap * 1.005`, width `0.03 * cap`)
        let seatR = cap * 1.005
        ctx.stroke(
            Path(ellipseIn: CGRect(x: c.x - seatR, y: c.y - seatR, width: seatR * 2, height: seatR * 2)),
            with: .conicGradient(
                SpeakerLighting.innerSeatBevel,
                center: c
            ),
            lineWidth: max(0.8, cap * 0.03)
        )
    }
}

// MARK: - Isolated Curved Seek Arc Layer (1:1 Android `SpeakerScrubber`)

private struct SpeakerSeekArcLayer: View {
    let clock: PlaybackClock?
    let fallbackProgress: Double
    let scrubPreviewProgress: Double?
    let isScrubbingArc: Bool
    let geometry: SpeakerDriverGeometry
    let stageSize: CGSize
    let fullView: Bool
    let arcTintRGB: (Double, Double, Double)
    let reduceAnimation: Bool
    let swapVisual: SpeakerSwapVisualState
    let durationSeconds: Double
    let previewOnly: Bool
    let onSeekProgress: ((Double) -> Void)?

    var body: some View {
        let effectiveProgress = max(0.0, min(1.0, scrubPreviewProgress ?? clock?.progress ?? fallbackProgress))
        let arcColor = Color(red: arcTintRGB.0, green: arcTintRGB.1, blue: arcTintRGB.2)
        let knobColorRGB = SpeakerLighting.lerpRGB(arcTintRGB, (1.0, 1.0, 1.0), fraction: 0.50)
        let knobColor = Color(red: knobColorRGB.0, green: knobColorRGB.1, blue: knobColorRGB.2)
        let glow = previewOnly ? 1.0 : swapVisual.swapGlow
        let joltY = previewOnly ? 0.0 : CGFloat(2.0 * swapVisual.jolt)

        ZStack(alignment: .topLeading) {
            Canvas { ctx, _ in
                guard geometry.radius > 4 else { return }
                let c = CGPoint(x: geometry.center.x, y: geometry.center.y)
                let arcR = CGFloat(geometry.arcRadius)
                let trackWidth: CGFloat = 3.5

                // SwiftUI Path.addArc uses 0° at 3 o'clock clockwise, while SpeakerArc uses 0° at 12 o'clock clockwise.
                let startSwift = Angle(degrees: geometry.arc.start - 90.0)
                let endSwift = Angle(degrees: geometry.arc.end - 90.0)
                let curSwift = Angle(degrees: geometry.arc.angle(forProgress: effectiveProgress) - 90.0)

                var baseArc = Path()
                baseArc.addArc(center: c, radius: arcR, startAngle: startSwift, endAngle: endSwift, clockwise: false)
                ctx.stroke(
                    baseArc,
                    with: .color(.black.opacity(0.50)),
                    style: StrokeStyle(lineWidth: trackWidth, lineCap: .round)
                )

                if effectiveProgress > 0.0005 {
                    var activeArc = Path()
                    activeArc.addArc(center: c, radius: arcR, startAngle: startSwift, endAngle: curSwift, clockwise: false)
                    ctx.stroke(
                        activeArc,
                        with: .color(arcColor.opacity(0.25 * glow)),
                        style: StrokeStyle(lineWidth: 8.0, lineCap: .round)
                    )
                    ctx.stroke(
                        activeArc,
                        with: .color(arcColor.opacity(max(0.50, glow))),
                        style: StrokeStyle(lineWidth: trackWidth, lineCap: .round)
                    )
                }
            }
            .allowsHitTesting(false)

            // Animated seek knob (smooth 180ms grow 6pt -> 9pt while scrubbing, matching Android SpeakerScrubber)
            if geometry.radius > 4 {
                let kp = geometry.knobPoint(progress: effectiveProgress)
                let shadowD: CGFloat = isScrubbingArc ? 20.0 : 14.0
                let fillD: CGFloat = isScrubbingArc ? 18.0 : 12.0
                ZStack {
                    Circle()
                        .fill(Color.black.opacity(0.35))
                        .frame(width: shadowD, height: shadowD)
                        .offset(y: 1)
                    Circle()
                        .fill(knobColor)
                        .frame(width: fillD, height: fillD)
                }
                .animation(reduceAnimation ? nil : .easeInOut(duration: 0.18), value: isScrubbingArc)
                .position(x: kp.x, y: kp.y)
                .allowsHitTesting(false)
            }

            // Scrub time pill in BOTH Portrait and Landscape (exact Android `SpeakerScrubber L1551–1583`)
            if durationSeconds > 0 {
                scrubTimePill(effectiveProgress: effectiveProgress)
                    .opacity(isScrubbingArc ? 1.0 : 0.0)
                    .animation(reduceAnimation ? nil : .easeInOut(duration: 0.18), value: isScrubbingArc)
                    .allowsHitTesting(false)
            }

            if !previewOnly, let onSeekProgress {
                Color.clear
                    .allowsHitTesting(false)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(ReChordL10n.string("playback_position", fallback: "Playback position"))
                    .accessibilityValue(
                        durationSeconds > 0
                            ? "\(formatTime(durationSeconds * effectiveProgress)) of \(formatTime(durationSeconds))"
                            : "\(ReChordSafeMath.safeRoundedInt(effectiveProgress * 100, min: 0, max: 100))%"
                    )
                    .accessibilityAdjustableAction { direction in
                        let step = durationSeconds > 0 ? max(0.02, min(0.10, 10.0 / durationSeconds)) : 0.05
                        let delta = direction == .increment ? step : -step
                        onSeekProgress(max(0, min(1, effectiveProgress + delta)))
                    }
            }
        }
        .offset(y: joltY)
    }

    @ViewBuilder
    private func scrubTimePill(effectiveProgress: Double) -> some View {
        let elapsed = formatTime(durationSeconds * effectiveProgress)
        let bothText = "\(elapsed) / \(formatTime(durationSeconds))"
        let r = geometry.arcRadius
        let approxBothWidth = CGFloat(bothText.count) * 8.6 + 16.0
        let approxElapsedWidth = CGFloat(elapsed.count) * 8.6 + 16.0

        if fullView {
            // Centered in the bottom gap of `SPEAKER_FULL_ARC` (`180°`)
            let gapChord = 2.0 * r * sin((180.0 + geometry.arc.start) * .pi / 180.0) - 2.0 * (8.0 + 9.0)
            let label = approxBothWidth <= CGFloat(gapChord) ? bothText : elapsed
            let bottom = geometry.point(atAngle: 180.0, distance: r)
            scrubPillLabel(label)
                .position(x: bottom.x, y: bottom.y)
        } else {
            // Beside `arc.end` (`+14pt` right), clamped inside stage bounds
            let endPt = geometry.point(atAngle: geometry.arc.end, distance: r)
            let left = CGFloat(endPt.x) + 14.0
            let room = stageSize.width - left - 8.0
            let useBoth = approxBothWidth <= room
            let label = useBoth ? bothText : elapsed
            let estW = useBoth ? approxBothWidth : approxElapsedWidth
            let clampedLeft = min(left, max(8.0, stageSize.width - estW - 4.0))
            let clampedY = min(max(16.0, CGFloat(endPt.y)), max(16.0, stageSize.height - 16.0))
            scrubPillLabel(label)
                .position(x: clampedLeft + estW * 0.5, y: clampedY)
        }
    }

    private func scrubPillLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 14.5, weight: .medium).monospacedDigit())
            .foregroundStyle(.white.opacity(0.95))
            .shadow(color: .black.opacity(0.60), radius: 3, x: 0, y: 0)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color.black.opacity(0.60), in: Capsule())
    }

    private func formatTime(_ seconds: Double) -> String {
        let total = ReChordSafeMath.safeRoundedInt(seconds, min: 0, max: 359_999)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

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
        let cachedChassis = SpeakerTextureCache.shared.chassisBitmap(
            driverRadius: r,
            screwTurn: 0.0,
            palette: palette,
            displayScale: displayScale
        )
        let cachedCone = SpeakerTextureCache.shared.coneBitmap(
            driverRadius: r,
            finish: finish,
            palette: palette,
            displayScale: displayScale
        )
        let grain = SpeakerProceduralTiles.shared.grainImage

        ZStack {
            if let cachedChassis {
                Image(decorative: cachedChassis.image, scale: cachedChassis.scale)
                    .resizable()
                    .interpolation(.medium)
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
private struct SpeakerStaticChassisCanvas: View {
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
private struct SpeakerStaticConeCanvas: View {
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
