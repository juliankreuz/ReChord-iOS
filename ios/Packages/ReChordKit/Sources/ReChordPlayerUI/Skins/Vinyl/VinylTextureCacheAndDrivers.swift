// ReChordUI — Vinyl Now Playing skin (Android VinylRecord.kt + AlternateNowPlaying.kt parity).
// Continuous turntable inertia (never snaps to 0° on pause), stationary overhead specular lighting,
// aligned-pivot S-curve tonearm with lift/drop/peek animations, hit-tested angular tonearm scrubbing,
// 16 authentic vinyl finishes (with midnight splatter & translucent clear/ice) + custom color tint,
// and horizontal AlternateTrackSwipe with disc lift/drop elevation.
// Vinyl skin concept inspired by Mochy Music (@realidkroo, GPL-3.0).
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

// MARK: - Bounded Pre-Rasterized Vinyl Disc Texture Cache (Zero Per-Frame Groove Redraws & Zero Leaks)

@MainActor
public final class VinylTextureCache: NSObject {
    public static let shared = VinylTextureCache(maxEntries: 6)

    struct CachedDisc {
        let image: CGImage
        let scale: CGFloat
    }

    private struct DiscKey: Hashable {
        let finish: VinylFinish
        let isLargeBucket: Bool
        let baseRGBA: UInt32
        let innerRGBA: UInt32
        let edgeRGBA: UInt32
        let grooveRGBA: UInt32
        let accentRGBA: UInt32
        let pictureGroovesOnly: Bool
    }

    private let maxEntries: Int
    private var entries: [DiscKey: CachedDisc] = [:]
    private var order: [DiscKey] = []

    init(maxEntries: Int = 6) {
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

    func discTexture(
        finish: VinylFinish,
        radius: CGFloat,
        scale: CGFloat,
        palette: VinylFinishPalette,
        pictureGroovesOnly: Bool = false
    ) -> CachedDisc? {
        guard radius > 4 else { return nil }
        let clampedScale = max(1.0, min(3.0, scale))
        let isLargeBucket = radius >= 120.0
        let canonicalRadius: CGFloat = isLargeBucket ? 260.0 : 88.0
        let maxPixelSide = isLargeBucket ? 1200 : 384
        let env = EnvironmentValues()
        let baseR = palette.base.resolve(in: env)
        let innerR = palette.innerBase.resolve(in: env)
        let edgeR = palette.edgeBase.resolve(in: env)
        let grooveR = palette.groove.resolve(in: env)
        let accentR = palette.accent.resolve(in: env)

        let key = DiscKey(
            finish: finish,
            isLargeBucket: isLargeBucket,
            baseRGBA: Self.pack(baseR),
            innerRGBA: Self.pack(innerR),
            edgeRGBA: Self.pack(edgeR),
            grooveRGBA: Self.pack(grooveR),
            accentRGBA: Self.pack(accentR),
            pictureGroovesOnly: pictureGroovesOnly
        )
        if let cached = entries[key] {
            if let idx = order.firstIndex(of: key) {
                order.remove(at: idx)
            }
            order.append(key)
            return cached
        }
        guard let image = Self.renderDisc(
            finish: finish,
            radius: canonicalRadius,
            scale: clampedScale,
            maxPixelSide: maxPixelSide,
            base: baseR,
            inner: innerR,
            edge: edgeR,
            groove: grooveR,
            accent: accentR,
            pictureGroovesOnly: pictureGroovesOnly
        ) else {
            return nil
        }
        let actualScale = CGFloat(image.width) / (canonicalRadius * 2.0)
        let cached = CachedDisc(image: image, scale: max(1.0, actualScale))
        entries[key] = cached
        order.append(key)
        while order.count > maxEntries {
            let evicted = order.removeFirst()
            entries.removeValue(forKey: evicted)
        }
        return cached
    }

    private static func pack(_ c: Color.Resolved) -> UInt32 {
        let r = UInt32(ReChordSafeMath.safeRoundedInt(Double(c.red) * 255.0, min: 0, max: 255))
        let g = UInt32(ReChordSafeMath.safeRoundedInt(Double(c.green) * 255.0, min: 0, max: 255))
        let b = UInt32(ReChordSafeMath.safeRoundedInt(Double(c.blue) * 255.0, min: 0, max: 255))
        let a = UInt32(ReChordSafeMath.safeRoundedInt(Double(c.opacity) * 255.0, min: 0, max: 255))
        return (r << 24) | (g << 16) | (b << 8) | a
    }

    private static func cgColor(_ c: Color.Resolved, alphaMultiplier: CGFloat = 1.0) -> CGColor {
        CGColor(
            srgbRed: CGFloat(c.red),
            green: CGFloat(c.green),
            blue: CGFloat(c.blue),
            alpha: CGFloat(c.opacity) * alphaMultiplier
        )
    }

    private static func renderDisc(
        finish: VinylFinish,
        radius: CGFloat,
        scale: CGFloat,
        maxPixelSide: Int,
        base: Color.Resolved,
        inner: Color.Resolved,
        edge: Color.Resolved,
        groove: Color.Resolved,
        accent: Color.Resolved,
        pictureGroovesOnly: Bool
    ) -> CGImage? {
        let sidePt = radius * 2.0
        guard sidePt.isFinite, sidePt > 0, scale.isFinite, scale > 0 else { return nil }
        let pixelSide = ReChordSafeMath.safeInt(Double((sidePt * scale).rounded(.up)), min: 32, max: max(32, maxPixelSide), default: 32)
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

        if pictureGroovesOnly {
            let grooveCount = 34
            let innerR = radius * 0.55
            let outerR = radius * 0.955
            for i in 0..<grooveCount {
                let t = CGFloat(i) / CGFloat(grooveCount - 1)
                let r = innerR + (outerR - innerR) * t
                cg.setStrokeColor(red: 1, green: 1, blue: 1, alpha: i % 2 == 0 ? 0.10 : 0.05)
                cg.setLineWidth(0.55)
                cg.strokeEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
            }
            return cg.makeImage()
        }

        // Clip to circular disc
        cg.addEllipse(in: rect)
        cg.clip()

        // Base radial material gradient
        let colors = [
            cgColor(inner),
            cgColor(base),
            cgColor(edge),
        ] as CFArray
        let locations: [CGFloat] = [0.0, 0.5, 1.0]
        if let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: locations) {
            cg.drawRadialGradient(
                gradient,
                startCenter: center,
                startRadius: radius * 0.28,
                endCenter: center,
                endRadius: radius,
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }

        // Translucent frosted / smoked glass rings
        if finish == .smokedClear || finish == .frostedIce {
            let alpha: CGFloat = finish == .frostedIce ? 0.14 : 0.06
            cg.setStrokeColor(red: 1, green: 1, blue: 1, alpha: alpha)
            cg.setLineWidth(1.8)
            for i in 0..<14 {
                let frac = 0.55 + CGFloat(i) * 0.029
                let r = radius * frac
                cg.strokeEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
            }
        }

        // Authentic Midnight Splatter paint flecks
        if finish == .midnightSplatter {
            let splatterColors: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [
                (0.92, 0.94, 0.98, 0.62),
                (0.34, 0.72, 0.94, 0.55),
                (0.96, 0.76, 0.30, 0.48),
                (0.94, 0.34, 0.44, 0.45),
            ]
            for i in 0..<46 {
                let seed = Double(i)
                let angle = seed * 2.399963229728653
                let radialFrac = 0.55 + fmod(seed * 0.6180339887, 1.0) * 0.40
                let r = radius * CGFloat(radialFrac)
                let px = center.x + cos(angle) * r
                let py = center.y + sin(angle) * r
                let streakLen = CGFloat(4.0 + fmod(seed * 7.3, 14.0))
                let streakW = CGFloat(1.4 + fmod(seed * 3.1, 3.6))
                let col = splatterColors[i % splatterColors.count]
                cg.saveGState()
                cg.translateBy(x: px, y: py)
                cg.rotate(by: angle)
                cg.setFillColor(red: col.0, green: col.1, blue: col.2, alpha: col.3)
                cg.fillEllipse(in: CGRect(x: -streakLen * 0.5, y: -streakW * 0.5, width: streakLen, height: streakW))
                cg.restoreGState()
            }
        }

        // Concentric micro-grooves + track band breaks (55%..95.5% band)
        let grooveCount = 38
        let innerR = radius * 0.55
        let outerR = radius * 0.955
        for i in 0..<grooveCount {
            let t = CGFloat(i) / CGFloat(grooveCount - 1)
            let r = innerR + (outerR - innerR) * t
            let isBandGap = (i == 9 || i == 19 || i == 29)
            let alpha: CGFloat = isBandGap ? 0.34 : (i % 2 == 0 ? 0.20 : 0.10)
            let lineW: CGFloat = isBandGap ? 1.15 : 0.55
            cg.setStrokeColor(cgColor(groove, alphaMultiplier: alpha))
            cg.setLineWidth(lineW)
            cg.strokeEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
        }

        // Subtle phase reference mark near run-out groove so rotation reads cleanly on black vinyl
        let markR = radius * 0.538
        let markAngle = 0.45
        let mx = center.x + cos(markAngle) * markR
        let my = center.y + sin(markAngle) * markR
        cg.setFillColor(cgColor(accent, alphaMultiplier: 0.32))
        cg.fillEllipse(in: CGRect(x: mx - 1.4, y: my - 1.4, width: 2.8, height: 2.8))

        return cg.makeImage()
    }
}

/// Reference-type frame-rate accumulator so 60Hz platter inertia never triggers full SwiftUI body rebuilds.
@MainActor
final class VinylSpinDriver {
    var physics = VinylPlatterPhysics()
    var lastTimestamp: TimeInterval?
    private var settleNotified = true

    func advance(now: TimeInterval, isPlaying: Bool, isScrubbing: Bool, reduceAnimation: Bool) -> Double {
        defer { lastTimestamp = now }
        guard !reduceAnimation else {
            physics.angularVelocityDegPerSec = 0
            return physics.angleDegrees
        }
        let dt = lastTimestamp.map { max(0, min(0.05, now - $0)) } ?? (1.0 / 60.0)
        let angle = physics.step(dt: dt, isPlaying: isPlaying, isScrubbing: isScrubbing)
        if isPlaying || isScrubbing || isMoving {
            settleNotified = false
        }
        return angle
    }

    func markMotionStarted() {
        settleNotified = false
        lastTimestamp = nil
    }

    /// Fires once when coast-down finishes so `VinylSkinView` drops `TimelineView` to 0 Hz.
    func consumeSettleNotificationIfNeeded(isPlaying: Bool, isScrubbing: Bool) -> Bool {
        guard !isPlaying, !isScrubbing, !isMoving, !settleNotified else {
            return false
        }
        settleNotified = true
        lastTimestamp = nil
        return true
    }

    var isMoving: Bool {
        abs(physics.angularVelocityDegPerSec) > 0.05
    }
}

/// Reference-type vsync-locked swap controller for 4-beat physical Vinyl disc choreography.
/// Reconciles `song?.id` synchronously during `body` evaluation (eliminating Frame-0 center flashes)
/// and samples `VinylDiscSwapTimeline` inside the single native-vsync `TimelineView`.
@MainActor
final class VinylSwapDriver {
    var lastObservedSong: Song?
    var cachedPreviousSongId: String?
    var cachedNextSongId: String?
    var pendingSkipDirection: Int = 0
    var pendingDragReleaseNorm: Double?
    var lastConsumedSkipNonce: UInt64 = 0

    var activeTimeline: VinylDiscSwapTimeline?
    var activeStartTime: TimeInterval = 0
    var outgoingSong: Song?
    var outgoingFrozenAngle: Double = 0
    var outgoingArmProgress: Double = 0
    var lastObservedArmProgress: Double = 0
    private var finishNotified: Bool = true

    var isActive: Bool {
        activeTimeline != nil
    }

    func recordSkipSignal(direction: Int, nonce: UInt64) {
        if direction != 0 && nonce != lastConsumedSkipNonce {
            pendingSkipDirection = direction
            pendingDragReleaseNorm = nil
        }
    }

    func recordInteractiveSwipe(direction: Int, normalizedOffset: Double) {
        pendingSkipDirection = direction
        pendingDragReleaseNorm = normalizedOffset
    }

    func updateNeighbors(previousId: String?, nextId: String?) {
        if !isActive {
            cachedPreviousSongId = previousId
            cachedNextSongId = nextId
        }
    }

    /// Synchronously reconciles a song change on Frame 0 before any pixels are rendered.
    /// Returns `true` when a new animated swap started on this evaluation.
    @discardableResult
    func reconcileIfNeeded(
        song: Song?,
        previousSongId: String?,
        nextSongId: String?,
        skipSignalDirection: Int,
        skipSignalNonce: UInt64,
        currentPlatterAngle: Double,
        currentArmProgress: Double,
        initialArmLift: Double,
        reduceAnimation: Bool,
        previewOnly: Bool,
        now: TimeInterval
    ) -> Bool {
        if lastObservedSong == nil {
            lastObservedSong = song
            cachedPreviousSongId = previousSongId
            cachedNextSongId = nextSongId
            lastObservedArmProgress = currentArmProgress
            return false
        }

        if lastObservedSong?.id == song?.id {
            if !isActive {
                cachedPreviousSongId = previousSongId
                cachedNextSongId = nextSongId
                lastObservedArmProgress = currentArmProgress
            }
            return false
        }

        let previousTrack = lastObservedSong
        let newTrack = song
        var expectedDir = pendingSkipDirection
        if expectedDir == 0, skipSignalNonce != lastConsumedSkipNonce, skipSignalDirection != 0 {
            expectedDir = skipSignalDirection
            lastConsumedSkipNonce = skipSignalNonce
        } else if skipSignalNonce != lastConsumedSkipNonce {
            lastConsumedSkipNonce = skipSignalNonce
        }
        let releasedDragNorm = pendingDragReleaseNorm
        pendingSkipDirection = 0
        pendingDragReleaseNorm = nil

        let resolvedDirection: Int = {
            if expectedDir != 0 { return expectedDir }
            if let newId = newTrack?.id {
                if let nextId = cachedNextSongId, newId == nextId { return -1 }
                if let prevId = cachedPreviousSongId, newId == prevId { return 1 }
            }
            return 0
        }()

        let capturedArmProgress = lastObservedArmProgress
        lastObservedSong = newTrack
        cachedPreviousSongId = previousSongId
        cachedNextSongId = nextSongId
        lastObservedArmProgress = currentArmProgress

        guard !previewOnly, !reduceAnimation, let outgoing = previousTrack, newTrack != nil else {
            activeTimeline = nil
            outgoingSong = nil
            finishNotified = true
            return false
        }

        outgoingSong = resolvedDirection != 0 ? outgoing : nil
        outgoingFrozenAngle = currentPlatterAngle
        outgoingArmProgress = capturedArmProgress
        activeTimeline = VinylDiscSwapTimeline(
            direction: resolvedDirection,
            initialDragNorm: releasedDragNorm,
            initialArmLift: initialArmLift
        )
        activeStartTime = now
        finishNotified = false
        return true
    }

    func sample(at now: TimeInterval) -> VinylDiscSwapTimeline.Frame? {
        guard let timeline = activeTimeline else { return nil }
        return timeline.sample(elapsed: max(0.0, now - activeStartTime))
    }

    /// Fires once when the 4-beat swap finishes so `VinylSkinView` can spin up the motor and peek the seek arc.
    func consumeFinishIfNeeded(at now: TimeInterval) -> Bool {
        guard let timeline = activeTimeline,
              (now - activeStartTime) >= timeline.totalDuration,
              !finishNotified else {
            return false
        }
        finishNotified = true
        activeTimeline = nil
        outgoingSong = nil
        return true
    }
}
