// ReChordUI — Tape Deck Now Playing skin (Android TapeDeck.kt + AlternateNowPlaying.kt parity).
// Supports all 4 ReelsGeometry layouts (PORTRAIT, CROPPED, STAGGERED, LEVEL), true circle-tangent
// non-crossing tape routing, physically linked frame-by-frame angular integration (zero 0° pause
// snap and zero runaway spin), Android deck Z-order (transport hardware beneath reels and tape),
// magnetic head + foam pad + leaf spring + shield, forked optical tape sensor, steel rollers,
// capstan/pinch transport, rotational multi-revolution ReelScrubState with SWIPE_SLOPE arbitration,
// and 5 metallic studio finishes + custom anodized tint.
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

// MARK: - Bounded Pre-Rasterized Wound Tape Texture Cache (Zero Per-Frame Spiral Draw & Zero Leaks)

@MainActor
public final class TapeDeckTextureCache: NSObject {
    public static let shared = TapeDeckTextureCache(maxEntries: 4)

    private struct CacheKey: Hashable {
        let pixelSide: Int
        let tapeColor: TapeColor
    }

    private let maxEntries: Int
    private var entries: [CacheKey: CGImage] = [:]
    private var order: [CacheKey] = []

    init(maxEntries: Int = 4) {
        self.maxEntries = max(1, maxEntries)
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

    public func purgeAll() {
        entries.removeAll(keepingCapacity: false)
        order.removeAll(keepingCapacity: false)
    }

    /// Returns a pre-rasterized full pack of 28-turn Archimedean spiral magnetic oxide tape
    /// matching Android `TapeDeck.kt` `woundTape()`, painted once and rotated per frame at zero cost.
    func woundTapeImage(pixelSide: Int = 512, tapeColor: TapeColor = .brown) -> CGImage? {
        let side = max(128, min(1024, pixelSide))
        let key = CacheKey(pixelSide: side, tapeColor: tapeColor)
        if let cached = entries[key] {
            if let idx = order.firstIndex(of: key) {
                order.remove(at: idx)
            }
            order.append(key)
            return cached
        }
        guard let rendered = Self.renderWoundTape(pixelSide: side, tapeColor: tapeColor) else { return nil }
        entries[key] = rendered
        order.append(key)
        while order.count > maxEntries {
            let evicted = order.removeFirst()
            entries.removeValue(forKey: evicted)
        }
        return rendered
    }

    private static func renderWoundTape(pixelSide: Int, tapeColor: TapeColor) -> CGImage? {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let cg = CGContext(
            data: nil,
            width: pixelSide,
            height: pixelSide,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        let side = CGFloat(pixelSide)
        let half = side * 0.5
        let core = half * CGFloat(TapeReelsGeometry.reelHubFraction)
        let layer = half * CGFloat(TapeReelsGeometry.tapeThicknessFraction)

        // Flip to screen-space Y-down coordinates matching SwiftUI / Android Canvas
        cg.translateBy(x: 0, y: side)
        cg.scaleBy(x: 1, y: -1)

        // Oxide palette matching Android ReelColors (Classic brown vs Jet black)
        let edgeR: CGFloat, edgeG: CGFloat, edgeB: CGFloat
        let midR: CGFloat, midG: CGFloat, midB: CGFloat
        let lightR: CGFloat, lightG: CGFloat, lightB: CGFloat
        switch tapeColor {
        case .brown:
            edgeR = 0x14 / 255.0; edgeG = 0x0D / 255.0; edgeB = 0x08 / 255.0
            midR = 0x3A / 255.0; midG = 0x26 / 255.0; midB = 0x19 / 255.0
            lightR = 0x8F / 255.0; lightG = 0x66 / 255.0; lightB = 0x46 / 255.0
        case .black:
            edgeR = 0x09 / 255.0; edgeG = 0x09 / 255.0; edgeB = 0x0B / 255.0
            midR = 0x26 / 255.0; midG = 0x26 / 255.0; midB = 0x2A / 255.0
            lightR = 0x6C / 255.0; lightG = 0x6D / 255.0; lightB = 0x76 / 255.0
        }

        func lerpRGB(_ r0: CGFloat, _ g0: CGFloat, _ b0: CGFloat, _ r1: CGFloat, _ g1: CGFloat, _ b1: CGFloat, t: CGFloat, a: CGFloat = 1.0) -> CGColor {
            CGColor(
                srgbRed: r0 + (r1 - r0) * t,
                green: g0 + (g1 - g0) * t,
                blue: b0 + (b1 - b0) * t,
                alpha: a
            )
        }

        // Deterministic PRNG seeded with 11 (Android TapeDeck.kt parity)
        var rngState: UInt64 = 0x0000_0000_0000_000B ^ 0x9E37_79B9_7F4A_7C15
        func nextUnit() -> CGFloat {
            rngState = rngState &* 6364136223846793005 &+ 1442695040888963407
            let bits = (rngState >> 33) & 0x7FFF_FFFF
            return CGFloat(bits) / CGFloat(0x7FFF_FFFF)
        }

        // Clip to circular disc & fill mid oxide base
        let fullRect = CGRect(x: 0, y: 0, width: side, height: side)
        cg.addEllipse(in: fullRect)
        cg.clip()
        cg.setFillColor(red: midR, green: midG, blue: midB, alpha: 1.0)
        cg.fill(fullRect)

        // Paint WOUND_LAYERS + 4 concentric oxide bands with uneven specular arcs & splice marks
        let totalBands = TapeReelsGeometry.woundLayers + 4
        cg.setLineCap(.butt)
        for i in 0..<totalBands {
            let at = core + (CGFloat(i) + 0.5) * layer
            let tone = nextUnit()
            cg.setStrokeColor(lerpRGB(edgeR, edgeG, edgeB, lightR, lightG, lightB, t: 0.28 + 0.45 * tone))
            cg.setLineWidth(layer)
            cg.strokeEllipse(in: CGRect(x: half - at, y: half - at, width: at * 2, height: at * 2))

            for _ in 0..<3 {
                let isLight = nextUnit() < 0.55
                let startRad = nextUnit() * 2.0 * .pi
                let sweepRad = (35.0 + nextUnit() * 75.0) * .pi / 180.0
                if isLight {
                    cg.setStrokeColor(red: lightR, green: lightG, blue: lightB, alpha: 0.30)
                } else {
                    cg.setStrokeColor(red: edgeR, green: edgeG, blue: edgeB, alpha: 0.38)
                }
                cg.setLineWidth(layer)
                cg.addArc(
                    center: CGPoint(x: half, y: half),
                    radius: at,
                    startAngle: startRad,
                    endAngle: startRad + sweepRad,
                    clockwise: false
                )
                cg.strokePath()
            }

            if i % 9 == 4 {
                let startRad = nextUnit() * 2.0 * .pi
                let sweepRad = 16.0 * .pi / 180.0
                cg.setStrokeColor(lerpRGB(lightR, lightG, lightB, 1.0, 1.0, 1.0, t: 0.35, a: 0.70))
                cg.setLineWidth(layer * 0.70)
                cg.addArc(
                    center: CGPoint(x: half, y: half),
                    radius: at,
                    startAngle: startRad,
                    endAngle: startRad + sweepRad,
                    clockwise: false
                )
                cg.strokePath()
            }
        }

        // 5 faint radial sheen wedges across the tape pack so rotation reads vividly through NAB windows
        cg.setFillColor(red: lightR, green: lightG, blue: lightB, alpha: 0.12)
        for i in 0..<5 {
            let startDeg = CGFloat(i) * 72.0 + nextUnit() * 40.0
            let sweepDeg = 9.0 + nextUnit() * 8.0
            let startRad = startDeg * .pi / 180.0
            let endRad = (startDeg + sweepDeg) * .pi / 180.0
            cg.move(to: CGPoint(x: half, y: half))
            cg.addArc(
                center: CGPoint(x: half, y: half),
                radius: half,
                startAngle: startRad,
                endAngle: endRad,
                clockwise: false
            )
            cg.closePath()
            cg.fillPath()
        }

        // Continuous Archimedean spiral gap between wound turns (28+4 turns, 72 steps/turn)
        let steps = totalBands * 72
        let spiral = CGMutablePath()
        for i in 0...steps {
            let a = -CGFloat(i) * (5.0 * .pi / 180.0)
            let r = core + (CGFloat(i) / 72.0) * layer
            let x = half + cos(a) * r
            let y = half + sin(a) * r
            if i == 0 {
                spiral.move(to: CGPoint(x: x, y: y))
            } else {
                spiral.addLine(to: CGPoint(x: x, y: y))
            }
        }
        cg.addPath(spiral)
        cg.setStrokeColor(red: 0, green: 0, blue: 0, alpha: 0.55)
        cg.setLineWidth(max(0.8, layer * 0.28))
        cg.strokePath()

        return cg.makeImage()
    }
}

/// Reference-type frame-rate accumulator so 60Hz reel inertia never rebuilds SwiftUI view trees.
@MainActor
final class TapeSpinDriver {
    var physics = TapeDeckPhysics()
    var lastTimestamp: TimeInterval?
    private var settleNotified = true

    func advance(
        now: TimeInterval,
        isPlaying: Bool,
        isScrubbing: Bool,
        progress: Double,
        geometry: TapeReelsGeometry,
        reduceAnimation: Bool
    ) -> TapeDeckPhysics {
        defer { lastTimestamp = now }
        guard !reduceAnimation else {
            physics.linearSpeed = 0
            return physics
        }
        let dt = lastTimestamp.map { max(0, min(0.05, now - $0)) } ?? (1.0 / 60.0)
        physics.step(
            dt: dt,
            isPlaying: isPlaying,
            isScrubbing: isScrubbing,
            progress: progress,
            geometry: geometry
        )
        if isPlaying || isScrubbing || physics.isMoving {
            settleNotified = false
        }
        return physics
    }

    func markMotionStarted() {
        settleNotified = false
        lastTimestamp = nil
    }

    /// Fires once after coast-down reaches rest so `TapeDeckSkinView` can pause `TimelineView` to 0 Hz.
    func consumeSettleNotificationIfNeeded(isPlaying: Bool, isScrubbing: Bool) -> Bool {
        guard !isPlaying, !isScrubbing, !physics.isMoving, !settleNotified else {
            return false
        }
        settleNotified = true
        lastTimestamp = nil
        return true
    }

    var isMoving: Bool {
        physics.isMoving
    }
}
