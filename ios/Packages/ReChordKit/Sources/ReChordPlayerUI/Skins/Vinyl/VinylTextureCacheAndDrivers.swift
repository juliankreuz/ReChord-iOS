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
    public static let shared = VinylTextureCache(maxEntries: 24)

    struct CachedDisc {
        let image: CGImage
        let scale: CGFloat
    }

    private struct DiscKey: Hashable {
        let finish: VinylFinish
        let isLargeBucket: Bool
        let baseRGBA: UInt32
        let tintRGBA: UInt32
        let darkTintRGBA: UInt32
        let accentRGBA: UInt32
        let pictureGroovesOnly: Bool
    }

    private let maxEntries: Int
    private var entries: [DiscKey: CachedDisc] = [:]
    private var order: [DiscKey] = []

    init(maxEntries: Int = 24) {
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
        guard radius.isFinite, radius > 4 else { return nil }
        let clampedScale = max(1.0, min(3.0, scale))
        let isLargeBucket = radius >= 120.0
        let canonicalRadius: CGFloat = isLargeBucket ? 260.0 : 56.0
        let maxPixelSide = isLargeBucket ? 1200 : 256
        let env = EnvironmentValues()
        let baseR = palette.base.resolve(in: env)
        let tintR = palette.tint.resolve(in: env)
        let darkTintR = palette.darkTint.resolve(in: env)
        let accentR = palette.accent.resolve(in: env)

        let key = DiscKey(
            finish: finish,
            isLargeBucket: isLargeBucket,
            baseRGBA: Self.pack(baseR),
            tintRGBA: Self.pack(tintR),
            darkTintRGBA: Self.pack(darkTintR),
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
        guard let image = VinylWaxRenderer.renderDisc(
            finish: finish,
            radius: canonicalRadius,
            scale: clampedScale,
            maxPixelSide: maxPixelSide,
            base: VinylWaxRenderer.RGBA(baseR),
            tint: VinylWaxRenderer.RGBA(tintR),
            darkTint: VinylWaxRenderer.RGBA(darkTintR),
            accent: VinylWaxRenderer.RGBA(accentR),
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
