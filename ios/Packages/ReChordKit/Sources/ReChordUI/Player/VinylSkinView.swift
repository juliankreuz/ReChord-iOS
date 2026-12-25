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
import ReChordLibrary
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
private final class VinylSpinDriver {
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
private final class VinylSwapDriver {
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

public struct VinylSkinView: View {
    public let song: Song?
    public let previousSong: Song?
    public let nextSong: Song?
    public let skipSignalDirection: Int
    public let skipSignalNonce: UInt64
    public let isPlaying: Bool
    public let isBuffering: Bool
    public let finish: VinylFinish
    public let reduceAnimation: Bool
    public let wholeDisc: Bool
    public let customColorHex: String?
    public let landscape: Bool
    public let mountTopInset: CGFloat
    public let maxDiscBottom: CGFloat?
    public let tintSample: ArtworkTintSample
    public let clock: PlaybackClock?
    public let hapticEnabled: Bool
    public let previewOnly: Bool
    public let onSeek: ((Double) -> Void)?
    public let onScrubChanged: ((Bool) -> Void)?
    public let onSkipNext: (() -> Void)?
    public let onSkipPrevious: (() -> Void)?

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.nowPlayingSheetController) private var sheetController
    @Environment(\.nowPlayingSheetGestureState) private var sheetGestureState
    @GestureState private var isTonearmDragActive = false
    @State private var scrubGestureToken = UUID()
    @State private var spinDriver = VinylSpinDriver()
    @State private var swapDriver = VinylSwapDriver()
    @State private var isCoasting = false
    @State private var isScrubbing = false
    @State private var scrubProgress: Double = 0
    @State private var activeScrubClaimed: Bool? = nil
    @State private var seekArcPeekAlpha: Double = 0
    @State private var seekArcPeekTask: Task<Void, Never>? = nil
    @State private var swipeState = TrackSwipeState()
    @State private var stageWidthForSwipe: CGFloat = 390
    @State private var swapFinishNonce: UInt64 = 0

    private var effectiveReduceAnimation: Bool {
        reduceAnimation || systemReduceMotion
    }

    public init(
        song: Song?,
        previousSong: Song? = nil,
        nextSong: Song? = nil,
        skipSignalDirection: Int = 0,
        skipSignalNonce: UInt64 = 0,
        isPlaying: Bool,
        isBuffering: Bool = false,
        finish: VinylFinish,
        reduceAnimation: Bool,
        wholeDisc: Bool = false,
        customColorHex: String? = nil,
        landscape: Bool = false,
        mountTopInset: CGFloat = 0,
        maxDiscBottom: CGFloat? = nil,
        tintSample: ArtworkTintSample = .neutral,
        clock: PlaybackClock? = nil,
        hapticEnabled: Bool = true,
        previewOnly: Bool = false,
        onSeek: ((Double) -> Void)? = nil,
        onScrubChanged: ((Bool) -> Void)? = nil,
        onSkipNext: (() -> Void)? = nil,
        onSkipPrevious: (() -> Void)? = nil
    ) {
        self.song = song
        self.previousSong = previousSong
        self.nextSong = nextSong
        self.skipSignalDirection = skipSignalDirection
        self.skipSignalNonce = skipSignalNonce
        self.isPlaying = isPlaying
        self.isBuffering = isBuffering
        self.finish = finish
        self.reduceAnimation = reduceAnimation
        self.wholeDisc = wholeDisc
        self.customColorHex = customColorHex
        self.landscape = landscape
        self.mountTopInset = max(0, mountTopInset)
        self.maxDiscBottom = maxDiscBottom
        self.tintSample = tintSample
        self.clock = clock
        self.hapticEnabled = hapticEnabled
        self.previewOnly = previewOnly
        self.onSeek = onSeek
        self.onScrubChanged = onScrubChanged
        self.onSkipNext = onSkipNext
        self.onSkipPrevious = onSkipPrevious
    }

    private var palette: VinylFinishPalette {
        VinylFinishPalette.resolve(
            finish: finish,
            customColorHex: customColorHex,
            tintSample: tintSample
        )
    }

    private var effectiveProgress: Double {
        if isScrubbing { return scrubProgress }
        return clock?.progress ?? 0.28
    }

    private var durationSeconds: Double {
        clock?.duration ?? song?.durationSeconds ?? 0
    }

    private var deckActivelyPlaying: Bool {
        isPlaying && !isBuffering
    }

    private var restingArmLiftFactor: Double {
        if swipeState.isSwiping || isScrubbing { return 1.0 }
        if !deckActivelyPlaying { return 0.42 }
        return 0.0
    }

    private func interactiveSwipeNorm(stageWidth: CGFloat) -> Double {
        guard swipeState.isSwiping else { return 0 }
        let travel = max(180.0, Double(stageWidth) * (landscape ? 0.85 : 0.78))
        return max(-1.0, min(1.0, Double(swipeState.physicalOffsetX) / travel))
    }

    private var adjacentPrewarmKey: String {
        "\(previousSong?.id ?? "")|\(nextSong?.id ?? "")|\(previewOnly)"
    }

    public var body: some View {
        // Reconcile song changes synchronously on Frame 0 so the outgoing disc remains seated at
        // center for Beat 1 without a 1-frame flash of the incoming disc or placeholder.
        let startedSwap = swapDriver.reconcileIfNeeded(
            song: song,
            previousSongId: previousSong?.id,
            nextSongId: nextSong?.id,
            skipSignalDirection: skipSignalDirection,
            skipSignalNonce: skipSignalNonce,
            currentPlatterAngle: spinDriver.physics.angleDegrees,
            currentArmProgress: isScrubbing ? scrubProgress : swapDriver.lastObservedArmProgress,
            initialArmLift: restingArmLiftFactor,
            reduceAnimation: effectiveReduceAnimation,
            previewOnly: previewOnly,
            now: Date.timeIntervalSinceReferenceDate
        )
        if startedSwap {
            spinDriver.physics.angleDegrees = 0
            spinDriver.physics.angularVelocityDegPerSec = 0
            spinDriver.lastTimestamp = nil
        }

        let _ = swapFinishNonce
        let resolvedPalette = palette

        return GeometryReader { geo in
            let size = geo.size
            let geometry = VinylTonearmGeometry(
                stageSize: SkinSize(width: Double(size.width), height: Double(size.height)),
                landscape: landscape,
                fullDisc: wholeDisc,
                mountTopInset: Double(mountTopInset),
                maxDiscBottom: maxDiscBottom.map { Double($0) }
            )
            let platterCenter = CGPoint(x: geometry.platterCenter.x, y: geometry.platterCenter.y)
            let platterRadius = CGFloat(geometry.platterRadius)
            let labelDiameter = CGFloat(geometry.labelRadius * 2.0)
            let cachedDisc = VinylTextureCache.shared.discTexture(
                finish: finish,
                radius: platterRadius,
                scale: displayScale,
                palette: resolvedPalette,
                pictureGroovesOnly: finish == .pictureDisc
            )
            let isDockFlightVisible = sheetController?.isDockFlightVisible ?? false
            let dockEnabled = !landscape && !previewOnly
            let pauseForDock = dockEnabled && isDockFlightVisible
            let dockDiameter = finish == .pictureDisc ? platterRadius * 2 : labelDiameter
            let swapActiveAtBuild = swapDriver.isActive
            let canSpinAtBuild = deckActivelyPlaying && !swipeState.isSwiping && !swapActiveAtBuild && !pauseForDock
            let pauseTimeline = previewOnly || scenePhase != .active || effectiveReduceAnimation || pauseForDock
                || (!canSpinAtBuild && !isCoasting && !isScrubbing && !swapActiveAtBuild)

            ZStack(alignment: .topLeading) {
                // Single native-vsync TimelineView driving BOTH 4-beat swap choreography and platter inertia.
                TimelineView(.animation(paused: pauseTimeline)) { timeline in
                    let frameState = computeTimelineFrame(
                        now: timeline.date.timeIntervalSinceReferenceDate,
                        stageWidth: size.width,
                        geometry: geometry,
                        landscape: landscape,
                        isDockFlightVisible: pauseForDock
                    )
                    vinylTimelineStage(
                        frameState: frameState,
                        stageWidth: size.width,
                        geometry: geometry,
                        landscape: landscape,
                        platterCenter: platterCenter,
                        platterRadius: platterRadius,
                        labelDiameter: labelDiameter,
                        palette: resolvedPalette,
                        cachedDisc: cachedDisc
                    )
                }

                // Stationary, unscaled dock anchor outside TimelineView & disc-swap transforms so
                // geometry is measured only on layout/finish changes and flying cover takes off
                // immediately at landsAt = 1.0 matching the platter's exact live spin angle.
                Color.clear
                    .frame(width: dockDiameter, height: dockDiameter)
                    .nowPlayingDockTarget(
                        cornerRadius: dockDiameter * 0.5,
                        landsAt: 1.0,
                        usesCustomShapeMask: false,
                        enabled: dockEnabled,
                        angleProvider: { spinDriver.physics.angleDegrees }
                    )
                    .position(platterCenter)
                    .allowsHitTesting(false)

                // 5. Floating Scrub Time HUD near stylus while actively dragging tonearm
                if isScrubbing && durationSeconds > 0 {
                    let tip = geometry.stylusPoint(forProgress: effectiveProgress)
                    let scrubbedSec = effectiveProgress * durationSeconds
                    Text(formatTime(scrubbedSec))
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.black.opacity(0.76), in: Capsule())
                        .overlay(Capsule().strokeBorder(.white.opacity(0.20), lineWidth: 0.75))
                        .position(
                            x: max(46, min(size.width - 46, CGFloat(tip.x) - 24)),
                            y: max(28, CGFloat(tip.y) - 34)
                        )
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                        .allowsHitTesting(false)
                }

                if !previewOnly, let onSeek {
                    VinylAccessibilityScrubOverlay(
                        clock: clock,
                        fallbackDuration: song?.durationSeconds ?? 0,
                        onSeek: onSeek
                    )
                }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .contentShape(Rectangle())
            .onAppear {
                stageWidthForSwipe = size.width
            }
            .onChange(of: size.width) { _, newWidth in
                if newWidth > 0 {
                    stageWidthForSwipe = newWidth
                }
            }
            // Hit-tested tonearm scrub: ONLY claims gestures starting on/near tonearm or stylus!
            // Starts at minimumDistance: 0 to reserve tonearm touches synchronously before a fast
            // simultaneous move frame can trigger sheet pull-down, while deferring seek until 6pt movement.
            .simultaneousGesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .updating($isTonearmDragActive) { _, state, _ in
                        state = true
                    }
                    .onChanged { value in
                        guard !previewOnly, onSeek != nil else { return }
                        if sheetGestureState?.isSheetDragging == true {
                            let wasScrubbing = isScrubbing
                            if isScrubbing || activeScrubClaimed != nil {
                                activeScrubClaimed = nil
                                isScrubbing = false
                                sheetGestureState?.setChildGestureActive(false, token: scrubGestureToken)
                                if wasScrubbing { onScrubChanged?(false) }
                            }
                            return
                        }
                        if activeScrubClaimed == nil {
                            let startPt = SkinPoint(x: Double(value.startLocation.x), y: Double(value.startLocation.y))
                            let hitTonearm = geometry.isInTonearmScrubZone(
                                point: startPt,
                                currentProgress: effectiveProgress,
                                tolerance: 46.0
                            )
                            activeScrubClaimed = hitTonearm
                            if hitTonearm {
                                sheetGestureState?.setChildGestureActive(true, token: scrubGestureToken)
                            }
                        }
                        guard activeScrubClaimed == true else { return }
                        let moved = hypot(Double(value.translation.width), Double(value.translation.height))
                        if !isScrubbing {
                            guard moved >= 6.0 else { return }
                            isScrubbing = true
                            onScrubChanged?(true)
                            ReChordHaptics.tap(enabled: hapticEnabled)
                        }
                        let pt = SkinPoint(x: Double(value.location.x), y: Double(value.location.y))
                        let nextProgress = geometry.progress(forTouchPoint: pt)
                        scrubProgress = nextProgress
                    }
                    .onEnded { _ in
                        let wasScrubbing = isScrubbing
                        activeScrubClaimed = nil
                        isScrubbing = false
                        sheetGestureState?.setChildGestureActive(false, token: scrubGestureToken)
                        guard wasScrubbing else { return }
                        let target = scrubProgress * durationSeconds
                        onScrubChanged?(false)
                        if durationSeconds > 0 {
                            onSeek?(target)
                        }
                    }
            )
            .onChange(of: isTonearmDragActive) { _, active in
                if !active {
                    let wasScrubbing = isScrubbing
                    activeScrubClaimed = nil
                    isScrubbing = false
                    sheetGestureState?.setChildGestureActive(false, token: scrubGestureToken)
                    if wasScrubbing {
                        onScrubChanged?(false)
                    }
                }
            }
            .onDisappear {
                sheetGestureState?.setChildGestureActive(false, token: scrubGestureToken)
            }
            // Horizontal AlternateTrackSwipe works cleanly everywhere outside the tonearm scrub grab!
            .alternateTrackSwipe(
                enabled: !previewOnly && !isScrubbing && (onSkipNext != nil || onSkipPrevious != nil),
                reduceMotion: effectiveReduceAnimation,
                hapticEnabled: hapticEnabled,
                state: $swipeState,
                onSkipNext: {
                    swapDriver.recordInteractiveSwipe(
                        direction: -1,
                        normalizedOffset: interactiveSwipeNorm(stageWidth: stageWidthForSwipe)
                    )
                    onSkipNext?()
                },
                onSkipPrevious: {
                    swapDriver.recordInteractiveSwipe(
                        direction: 1,
                        normalizedOffset: interactiveSwipeNorm(stageWidth: stageWidthForSwipe)
                    )
                    onSkipPrevious?()
                }
            )
        }
        .onAppear {
            swapDriver.updateNeighbors(previousId: previousSong?.id, nextId: nextSong?.id)
            if deckActivelyPlaying && !effectiveReduceAnimation {
                spinDriver.markMotionStarted()
                isCoasting = true
            }
        }
        .onDisappear {
            seekArcPeekTask?.cancel()
            seekArcPeekTask = nil
        }
        .onChange(of: previousSong?.id) { _, newId in
            swapDriver.updateNeighbors(previousId: newId, nextId: nextSong?.id)
        }
        .onChange(of: nextSong?.id) { _, newId in
            swapDriver.updateNeighbors(previousId: previousSong?.id, nextId: newId)
        }
        .onChange(of: skipSignalNonce) { _, newNonce in
            swapDriver.recordSkipSignal(direction: skipSignalDirection, nonce: newNonce)
        }
        .onChange(of: song?.id) { _, _ in
            let wasScrubbing = isScrubbing
            swipeState = TrackSwipeState()
            isScrubbing = false
            activeScrubClaimed = nil
            sheetGestureState?.setChildGestureActive(false, token: scrubGestureToken)
            if wasScrubbing { onScrubChanged?(false) }
            seekArcPeekTask?.cancel()
            seekArcPeekTask = nil
            seekArcPeekAlpha = 0
        }
        .onChange(of: deckActivelyPlaying) { _, playing in
            if playing && !effectiveReduceAnimation {
                spinDriver.markMotionStarted()
                isCoasting = true
            } else if !playing && spinDriver.isMoving && !effectiveReduceAnimation {
                isCoasting = true
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                spinDriver.lastTimestamp = nil
            }
        }
        .task(id: adjacentPrewarmKey) {
            guard !previewOnly else { return }
            if let nextTrack = nextSong {
                await ArtworkCache.shared.prefetch(
                    forAudioURL: nextTrack.localURL,
                    remoteURL: nextTrack.thumbnailURL,
                    maxPixelSize: 1024
                )
            }
            if let prevTrack = previousSong {
                await ArtworkCache.shared.prefetch(
                    forAudioURL: prevTrack.localURL,
                    remoteURL: prevTrack.thumbnailURL,
                    maxPixelSize: 1024
                )
            }
        }
    }

    private struct VinylAccessibilityScrubOverlay: View {
        let clock: PlaybackClock?
        let fallbackDuration: Double
        let onSeek: (Double) -> Void

        private var duration: Double {
            clock?.duration ?? fallbackDuration
        }

        private var elapsed: Double {
            guard duration > 0 else { return 0 }
            let progress = max(0, min(1, clock?.progress ?? 0))
            return progress * duration
        }

        private func formatAccessibleTime(_ seconds: Double) -> String {
            let total = ReChordSafeMath.safeRoundedInt(seconds, min: 0, max: 359_999)
            return String(format: "%d:%02d", total / 60, total % 60)
        }

        var body: some View {
            Color.clear
                .allowsHitTesting(false)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(ReChordL10n.string("playback_position", fallback: "Playback position"))
                .accessibilityValue(
                    duration > 0
                        ? "\(formatAccessibleTime(elapsed)) of \(formatAccessibleTime(duration))"
                        : formatAccessibleTime(elapsed)
                )
                .accessibilityAdjustableAction { direction in
                    guard duration > 0 else { return }
                    let step = max(5.0, min(15.0, duration * 0.05))
                    let delta = direction == .increment ? step : -step
                    onSeek(max(0, min(duration, elapsed + delta)))
                }
        }
    }

    private struct VinylTimelineFrameState {
        let swapFrame: VinylDiscSwapTimeline.Frame?
        let isSwappingNow: Bool
        let angleDeg: Double
        let dragNorm: Double
        let currentTransform: VinylDiscSwapMath.DiscTransform
        let displayedArmProgress: Double
        let activeArmLift: Double
    }

    private func computeTimelineFrame(
        now: Double,
        stageWidth: CGFloat,
        geometry: VinylTonearmGeometry,
        landscape: Bool,
        isDockFlightVisible: Bool
    ) -> VinylTimelineFrameState {
        let swapFrame = swapDriver.sample(at: now)
        let isSwappingNow = swapFrame != nil
        let angleDeg: Double
        if isDockFlightVisible {
            // Freeze platter cleanly at its exact takeoff angle so cancelled drags and re-catches
            // hand back with zero angle jump, and reset timestamp so resuming has no dt spike.
            spinDriver.lastTimestamp = nil
            angleDeg = spinDriver.physics.angleDegrees
        } else {
            let canSpinNow = deckActivelyPlaying && !swipeState.isSwiping && !isSwappingNow
            angleDeg = spinDriver.advance(
                now: now,
                isPlaying: canSpinNow,
                isScrubbing: isScrubbing,
                reduceAnimation: effectiveReduceAnimation
            )
            notifySwapOrCoastSettledIfNeeded(now: now, isSwappingNow: isSwappingNow)
        }

        let dragNorm = isSwappingNow ? 0.0 : interactiveSwipeNorm(stageWidth: stageWidth)
        let activeOffset = swapFrame?.carouselOffset ?? dragNorm
        let currentElev = VinylDiscSwapMath.currentDropElevation(
            incomingDrop: swapFrame?.incomingDrop ?? 0.0,
            outgoingLift: 0.0,
            swipeNormalizedOffset: isSwappingNow ? 0.0 : dragNorm
        )
        let currentTransform = VinylDiscSwapMath.discTransform(
            slot: 0,
            normalizedOffset: activeOffset,
            stageWidth: Double(stageWidth),
            platterRadius: geometry.platterRadius,
            landscape: landscape,
            dropElevation: currentElev
        )

        let armTrip = swapFrame?.armTripProgress ?? 1.0
        let targetProgress = effectiveProgress
        if !isSwappingNow {
            swapDriver.lastObservedArmProgress = targetProgress
        }
        let armEndpoint = (swapFrame?.recordLanded == false)
            ? swapDriver.outgoingArmProgress
            : targetProgress
        let displayedArmProgress: Double = armTrip >= 0.999
            ? armEndpoint
            : (-0.10 + (armEndpoint - (-0.10)) * armTrip)
        let activeArmLift = swapFrame?.armLift ?? restingArmLiftFactor

        return VinylTimelineFrameState(
            swapFrame: swapFrame,
            isSwappingNow: isSwappingNow,
            angleDeg: angleDeg,
            dragNorm: dragNorm,
            currentTransform: currentTransform,
            displayedArmProgress: displayedArmProgress,
            activeArmLift: activeArmLift
        )
    }

    @ViewBuilder
    private func vinylTimelineStage(
        frameState: VinylTimelineFrameState,
        stageWidth: CGFloat,
        geometry: VinylTonearmGeometry,
        landscape: Bool,
        platterCenter: CGPoint,
        platterRadius: CGFloat,
        labelDiameter: CGFloat,
        palette: VinylFinishPalette,
        cachedDisc: VinylTextureCache.CachedDisc?
    ) -> some View {
        ZStack(alignment: .topLeading) {
            // 0. Interactive Swipe Neighbor Disc (only mounted while actively dragging horizontally)
            if !previewOnly, !frameState.isSwappingNow, swipeState.isSwiping {
                if frameState.dragNorm < -0.005, let nextTrack = nextSong {
                    let nextTransform = VinylDiscSwapMath.discTransform(
                        slot: 1,
                        normalizedOffset: frameState.dragNorm,
                        stageWidth: Double(stageWidth),
                        platterRadius: geometry.platterRadius,
                        landscape: landscape,
                        dropElevation: 1.0
                    )
                    vinylDiscLayer(
                        song: nextTrack,
                        angleDeg: 0,
                        transform: nextTransform,
                        platterCenter: platterCenter,
                        platterRadius: platterRadius,
                        labelDiameter: labelDiameter,
                        palette: palette,
                        cachedDisc: cachedDisc,
                        isActiveDisc: false
                    )
                    .allowsHitTesting(false)
                } else if frameState.dragNorm > 0.005, let prevTrack = previousSong {
                    let prevTransform = VinylDiscSwapMath.discTransform(
                        slot: -1,
                        normalizedOffset: frameState.dragNorm,
                        stageWidth: Double(stageWidth),
                        platterRadius: geometry.platterRadius,
                        landscape: landscape,
                        dropElevation: 1.0
                    )
                    vinylDiscLayer(
                        song: prevTrack,
                        angleDeg: 0,
                        transform: prevTransform,
                        platterCenter: platterCenter,
                        platterRadius: platterRadius,
                        labelDiameter: labelDiameter,
                        palette: palette,
                        cachedDisc: cachedDisc,
                        isActiveDisc: false
                    )
                    .allowsHitTesting(false)
                }
            }

            // 1. Outgoing Swap Disc (stays mounted for the entire swap to avoid Beat-3 view-tree diff hitch)
            if !previewOnly, let frame = frameState.swapFrame, let outgoing = swapDriver.outgoingSong, frame.outgoingSlot != 0 {
                let outTransform = VinylDiscSwapMath.discTransform(
                    slot: frame.outgoingSlot,
                    normalizedOffset: frame.carouselOffset,
                    stageWidth: Double(stageWidth),
                    platterRadius: geometry.platterRadius,
                    landscape: landscape,
                    dropElevation: frame.outgoingLift
                )
                vinylDiscLayer(
                    song: outgoing,
                    angleDeg: swapDriver.outgoingFrozenAngle,
                    transform: outTransform,
                    platterCenter: platterCenter,
                    platterRadius: platterRadius,
                    labelDiameter: labelDiameter,
                    palette: palette,
                    cachedDisc: cachedDisc,
                    isActiveDisc: false
                )
                .opacity(frame.outgoingVisible ? 1.0 : 0.0)
                .allowsHitTesting(false)
            }

            // 2. Active Platter Disc + Rotating Label + Dynamic Shadow + Pure-GPU Specular Sheen
            vinylDiscLayer(
                song: song,
                angleDeg: frameState.angleDeg,
                transform: frameState.currentTransform,
                platterCenter: platterCenter,
                platterRadius: platterRadius,
                labelDiameter: labelDiameter,
                palette: palette,
                cachedDisc: cachedDisc,
                isActiveDisc: true
            )

            // 3. Seek arc indicator (visible while scrubbing or 3s peek on track start)
            let arcAlpha = isScrubbing ? 1.0 : seekArcPeekAlpha
            if arcAlpha > 0.01 && !previewOnly {
                Canvas { ctx, _ in
                    drawSeekArc(ctx: &ctx, geometry: geometry, progress: effectiveProgress, alpha: arcAlpha)
                }
                .allowsHitTesting(false)
            }

            // 4. Authentic S-curve Tonearm with aligned gimbal pivot + lift shadow
            VinylTonearmCanvasView(
                geometry: geometry,
                progress: frameState.displayedArmProgress,
                lift: frameState.activeArmLift
            )
            .allowsHitTesting(false)
            .animation(
                (reduceAnimation || frameState.isSwappingNow)
                    ? nil
                    : .easeInOut(duration: Double(VinylDiscSwapMath.armSeatDurationMs) / 1000.0),
                value: frameState.activeArmLift
            )
        }
    }

    @ViewBuilder
    private func vinylDiscLayer(
        song: Song?,
        angleDeg: Double,
        transform: VinylDiscSwapMath.DiscTransform,
        platterCenter: CGPoint,
        platterRadius: CGFloat,
        labelDiameter: CGFloat,
        palette: VinylFinishPalette,
        cachedDisc: VinylTextureCache.CachedDisc?,
        isActiveDisc: Bool
    ) -> some View {
        let shadowDiameter = platterRadius * 2.28
        let dockEnabled = isActiveDisc && !landscape && !previewOnly
        let renderedTranslationX = CGFloat(
            GestureNavigationMath.swiftUIOffsetX(
                physicalX: transform.translationX,
                isRTL: layoutDirection == .rightToLeft
            )
        )
        ZStack(alignment: .topLeading) {
            // 0. Baked Radial Platter Drop Shadow (softens, widens, and shifts down-right as disc lifts!)
            Circle()
                .fill(
                    RadialGradient(
                        stops: [
                            .init(color: .black.opacity(0.56), location: 0.68),
                            .init(color: .black.opacity(0.26), location: 0.85),
                            .init(color: .clear, location: 1.0),
                        ],
                        center: .center,
                        startRadius: 0,
                        endRadius: shadowDiameter * 0.5
                    )
                )
                .frame(width: shadowDiameter, height: shadowDiameter)
                .opacity(transform.shadowAlpha)
                .scaleEffect(CGFloat(transform.shadowScale))
                .position(
                    x: platterCenter.x + 4 + CGFloat(transform.shadowShiftX),
                    y: platterCenter.y + 12 + CGFloat(transform.shadowShiftY)
                )
                .offset(x: renderedTranslationX)
                .allowsHitTesting(false)

            // 1. Solid Disc Body + Pre-Rasterized Grooves + Album Label (pure GPU rotation, lift Y, scale)
            ZStack {
                if finish == .pictureDisc {
                    ZStack {
                        SongArtworkView(
                            song: song,
                            size: platterRadius * 2,
                            cornerRadius: platterRadius,
                            placeholderSymbol: "music.note",
                            showBorder: false,
                            preservePreviousDuringLoad: false,
                            preferredPixelSize: 1024
                        )
                        .clipShape(Circle())
                        .nowPlayingDockHideWhileFlying(enabled: dockEnabled)

                        if let cachedDisc {
                            Image(decorative: cachedDisc.image, scale: cachedDisc.scale)
                                .resizable()
                                .interpolation(.medium)
                                .frame(width: platterRadius * 2, height: platterRadius * 2)
                        }

                        spindleHole(platterRadius: platterRadius)
                    }
                    .frame(width: platterRadius * 2, height: platterRadius * 2)
                    .rotationEffect(.degrees(angleDeg))
                } else {
                    if let cachedDisc {
                        Image(decorative: cachedDisc.image, scale: cachedDisc.scale)
                            .resizable()
                            .interpolation(.medium)
                            .frame(width: platterRadius * 2, height: platterRadius * 2)
                            .rotationEffect(.degrees(angleDeg))
                    } else {
                        Circle()
                            .fill(palette.base)
                            .frame(width: platterRadius * 2, height: platterRadius * 2)
                    }

                    ZStack {
                        SongArtworkView(
                            song: song,
                            size: labelDiameter,
                            cornerRadius: labelDiameter * 0.5,
                            placeholderSymbol: "music.note",
                            showBorder: false,
                            preservePreviousDuringLoad: false,
                            preferredPixelSize: 1024
                        )
                        .clipShape(Circle())
                        .nowPlayingDockHideWhileFlying(enabled: dockEnabled)
                        .overlay(
                            Circle()
                                .strokeBorder(.black.opacity(0.32), lineWidth: 1.2)
                        )

                        Circle()
                            .strokeBorder(.white.opacity(0.18), lineWidth: 0.6)
                            .frame(width: labelDiameter * 0.94, height: labelDiameter * 0.94)

                        spindleHole(platterRadius: platterRadius)
                    }
                    .rotationEffect(.degrees(angleDeg))
                }

                // Pure-GPU stationary overhead specular reflection (fades gently while lifted off platter)
                if transform.sheenAlpha > 0.01 {
                    stationaryLightingView(platterRadius: platterRadius, palette: palette)
                        .opacity(transform.sheenAlpha)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: platterRadius * 2, height: platterRadius * 2)
            .scaleEffect(CGFloat(transform.scale))
            .position(platterCenter)
            .offset(x: renderedTranslationX, y: CGFloat(transform.translationY))
        }
    }

    /// Pure-GPU bowtie anisotropic groove sheen & outer rim bevel (zero per-frame CPU Canvas redraws).
    @ViewBuilder
    private func stationaryLightingView(platterRadius: CGFloat, palette: VinylFinishPalette) -> some View {
        let diameter = platterRadius * 2
        ZStack {
            Circle()
                .fill(
                    AngularGradient(
                        gradient: Gradient(stops: [
                            .init(color: .clear, location: 0.00),
                            .init(color: palette.sheen.opacity(0.95), location: 0.11),
                            .init(color: .clear, location: 0.24),
                            .init(color: .clear, location: 0.50),
                            .init(color: palette.sheen.opacity(0.72), location: 0.61),
                            .init(color: .clear, location: 0.74),
                            .init(color: .clear, location: 1.00),
                        ]),
                        center: .center,
                        angle: .degrees(-36)
                    )
                )

            Circle()
                .inset(by: 0.8)
                .stroke(
                    LinearGradient(
                        colors: [.white.opacity(0.28), .clear, .black.opacity(0.45)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.6
                )
        }
        .frame(width: diameter, height: diameter)
    }

    private func spindleHole(platterRadius: CGFloat) -> some View {
        Circle()
            .fill(Color(white: 0.08))
            .frame(width: max(8, platterRadius * 0.068), height: max(8, platterRadius * 0.068))
            .overlay(
                Circle()
                    .strokeBorder(
                        LinearGradient(
                            colors: [.white.opacity(0.55), .black.opacity(0.6)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1.2
                    )
            )
    }

    private func notifySwapOrCoastSettledIfNeeded(now: TimeInterval, isSwappingNow: Bool) {
        if swapDriver.consumeFinishIfNeeded(at: now) {
            let shouldSpin = deckActivelyPlaying
            let shouldPeek = durationSeconds > 0 && onSeek != nil && !previewOnly
            Task { @MainActor in
                swapFinishNonce &+= 1
                if shouldSpin {
                    spinDriver.markMotionStarted()
                    isCoasting = true
                }
                if shouldPeek {
                    triggerSeekArcPeek()
                }
            }
        }
        if !isSwappingNow,
           spinDriver.consumeSettleNotificationIfNeeded(
               isPlaying: deckActivelyPlaying && !swipeState.isSwiping,
               isScrubbing: isScrubbing
           ) {
            Task { @MainActor in
                isCoasting = false
            }
        }
    }

    private func triggerSeekArcPeek() {
        seekArcPeekTask?.cancel()
        seekArcPeekTask = Task { @MainActor in
            withAnimation(.easeOut(duration: 0.24)) { seekArcPeekAlpha = 0.85 }
            try? await Task.sleep(for: .seconds(3.0))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.5)) { seekArcPeekAlpha = 0.0 }
        }
    }

    // MARK: - Seek Arc Indicator

    private func drawSeekArc(
        ctx: inout GraphicsContext,
        geometry: VinylTonearmGeometry,
        progress: Double,
        alpha: Double
    ) {
        let pivot = CGPoint(x: geometry.pivot.x, y: geometry.pivot.y)
        let r = CGFloat(geometry.armLength)
        let startAngle = Angle(radians: geometry.outerGrooveAngleRad)
        let endAngle = Angle(radians: geometry.innerGrooveAngleRad)
        let currentAngle = Angle(radians: geometry.armAngleRad(forProgress: progress))

        var trackArc = Path()
        trackArc.addArc(center: pivot, radius: r, startAngle: startAngle, endAngle: endAngle, clockwise: false)
        ctx.stroke(
            trackArc,
            with: .color(.white.opacity(0.22 * alpha)),
            style: StrokeStyle(lineWidth: 3.0, lineCap: .round)
        )

        var activeArc = Path()
        activeArc.addArc(center: pivot, radius: r, startAngle: startAngle, endAngle: currentAngle, clockwise: false)
        ctx.stroke(
            activeArc,
            with: .color(.white.opacity(0.88 * alpha)),
            style: StrokeStyle(lineWidth: 3.5, lineCap: .round)
        )
    }

    private func formatTime(_ seconds: Double) -> String {
        let total = ReChordSafeMath.safeRoundedInt(seconds, min: 0, max: 359_999)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - Aligned-Pivot S-Curve Tonearm Canvas

private struct VinylTonearmCanvasView: View, Animatable {
    let geometry: VinylTonearmGeometry
    var progress: Double
    var lift: Double

    nonisolated var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(progress, lift) }
        set {
            progress = newValue.first
            lift = newValue.second
        }
    }

    var body: some View {
        Canvas { ctx, _ in
            let pivot = CGPoint(x: geometry.pivot.x, y: geometry.pivot.y)
            let angle = geometry.armAngleRad(forProgress: progress)
            let armLen = CGFloat(geometry.armLength)
            guard armLen > 8 else { return }
            let unit = CGFloat(geometry.platterRadius / VinylTonearmGeometry.recordWidthFraction)
            let scale = max(0.55, min(1.35, unit / 360.0))
            let liftOffset = CGFloat(lift) * 6.0 * scale

            // 1. Stationary pill-shaped turntable mount plate + brushed gimbal base + cue lever
            //    (matching Android VinylRecord.kt proportions & clean hardware styling)
            let plateW = 52.0 * scale
            let plateH = 92.0 * scale
            let plateRect = CGRect(
                x: pivot.x - plateW * 0.5,
                y: pivot.y - plateH * 0.34,
                width: plateW,
                height: plateH
            )
            let platePath = Path(roundedRect: plateRect, cornerRadius: plateW * 0.5)
            ctx.fill(
                platePath.offsetBy(dx: 2.0 * scale, dy: 4.0 * scale),
                with: .color(.black.opacity(0.32))
            )
            ctx.fill(
                platePath,
                with: .linearGradient(
                    Gradient(colors: [Color(white: 0.14), Color(white: 0.08), Color(white: 0.05)]),
                    startPoint: CGPoint(x: plateRect.minX, y: plateRect.minY),
                    endPoint: CGPoint(x: plateRect.maxX, y: plateRect.maxY)
                )
            )
            ctx.stroke(platePath, with: .color(.white.opacity(0.14)), lineWidth: 0.9)

            // Cueing lever stub on lower-right of mount plate
            var cueLever = Path()
            let cueStart = CGPoint(x: pivot.x + 12.0 * scale, y: pivot.y + 34.0 * scale)
            let cueEnd = CGPoint(x: pivot.x + 25.0 * scale, y: pivot.y + 42.0 * scale)
            cueLever.move(to: cueStart)
            cueLever.addLine(to: cueEnd)
            ctx.stroke(
                cueLever,
                with: .color(Color(white: 0.78)),
                style: StrokeStyle(lineWidth: max(1.4, 2.0 * scale), lineCap: .round)
            )
            let cueTipR = 2.6 * scale
            ctx.fill(
                Path(ellipseIn: CGRect(x: cueEnd.x - cueTipR, y: cueEnd.y - cueTipR, width: cueTipR * 2, height: cueTipR * 2)),
                with: .color(.white.opacity(0.90))
            )

            // Outer gimbal ring
            let ringR = 19.0 * scale
            let ringRect = CGRect(x: pivot.x - ringR, y: pivot.y - ringR, width: ringR * 2, height: ringR * 2)
            ctx.fill(
                Path(ellipseIn: ringRect),
                with: .radialGradient(
                    Gradient(colors: [Color(white: 0.28), Color(white: 0.12)]),
                    center: CGPoint(x: pivot.x - 3 * scale, y: pivot.y - 3 * scale),
                    startRadius: 1,
                    endRadius: ringR
                )
            )
            ctx.stroke(Path(ellipseIn: ringRect), with: .color(Color(white: 0.78).opacity(0.55)), lineWidth: max(1.2, 1.8 * scale))

            // 2. Rotating S-curve tonearm assembly centered EXACTLY on `pivot` (zero pivot wobble!)
            let drawArmAssembly: (inout GraphicsContext, Double?, CGPoint) -> Void = { layerCtx, shadowAlpha, shadowExtra in
                let isShadow = shadowAlpha != nil
                let shadowOpacity = shadowAlpha ?? 0
                var t = CGAffineTransform.identity
                if isShadow {
                    t = t.translatedBy(
                        x: pivot.x + 5.0 * scale + liftOffset + shadowExtra.x,
                        y: pivot.y + 8.0 * scale + liftOffset * 1.3 + shadowExtra.y
                    )
                } else {
                    t = t.translatedBy(x: pivot.x, y: pivot.y)
                }
                t = t.rotated(by: angle)

                // Rear counterweight cylinder (extends backward along -X)
                let cwRect = CGRect(x: -40.0 * scale, y: -8.5 * scale, width: 22.0 * scale, height: 17.0 * scale)
                let cwPath = Path(roundedRect: cwRect, cornerRadius: 4.0 * scale).applying(t)
                if isShadow {
                    layerCtx.fill(cwPath, with: .color(.black.opacity(shadowOpacity)))
                } else {
                    layerCtx.fill(
                        cwPath,
                        with: .linearGradient(
                            Gradient(colors: [Color(white: 0.86), Color(white: 0.56), Color(white: 0.28)]),
                            startPoint: CGPoint(x: cwRect.midX, y: cwRect.minY).applying(t),
                            endPoint: CGPoint(x: cwRect.midX, y: cwRect.maxY).applying(t)
                        )
                    )
                    layerCtx.stroke(cwPath, with: .color(.white.opacity(0.28)), lineWidth: 0.8)
                }

                // Authentic S/J-curve tonearm tube from -18 to armLen - 22*scale
                let tubeEnd = max(0, armLen - 22.0 * scale)
                var tube = Path()
                tube.move(to: CGPoint(x: -18.0 * scale, y: 0))
                tube.addLine(to: CGPoint(x: tubeEnd * 0.44, y: 0))
                tube.addCurve(
                    to: CGPoint(x: tubeEnd, y: 0),
                    control1: CGPoint(x: tubeEnd * 0.66, y: -11.5 * scale),
                    control2: CGPoint(x: tubeEnd * 0.85, y: 8.5 * scale)
                )
                let transformedTube = tube.applying(t)
                if isShadow {
                    layerCtx.stroke(
                        transformedTube,
                        with: .color(.black.opacity(shadowOpacity)),
                        style: StrokeStyle(lineWidth: max(3.5, 5.6 * scale), lineCap: .round)
                    )
                } else {
                    layerCtx.stroke(
                        transformedTube,
                        with: .color(Color(white: 0.78)),
                        style: StrokeStyle(lineWidth: max(3.2, 4.8 * scale), lineCap: .round)
                    )
                    layerCtx.stroke(
                        transformedTube,
                        with: .color(.white.opacity(0.62)),
                        style: StrokeStyle(lineWidth: max(1.0, 1.5 * scale), lineCap: .round)
                    )
                }

                // Brushed gimbal saddle block centered on pivot
                let saddleRect = CGRect(x: -13.0 * scale, y: -11.0 * scale, width: 26.0 * scale, height: 22.0 * scale)
                let saddlePath = Path(roundedRect: saddleRect, cornerRadius: 5.0 * scale).applying(t)
                if isShadow {
                    layerCtx.fill(saddlePath, with: .color(.black.opacity(shadowOpacity)))
                } else {
                    layerCtx.fill(
                        saddlePath,
                        with: .linearGradient(
                            Gradient(colors: [Color(white: 0.88), Color(white: 0.64), Color(white: 0.44)]),
                            startPoint: CGPoint(x: saddleRect.minX, y: saddleRect.minY).applying(t),
                            endPoint: CGPoint(x: saddleRect.maxX, y: saddleRect.maxY).applying(t)
                        )
                    )
                    layerCtx.stroke(saddlePath, with: .color(.white.opacity(0.34)), lineWidth: 0.8)
                }

                // Angled matte-black headshell & cartridge at stylus end
                let hsTransform = t
                    .translatedBy(x: tubeEnd, y: 0)
                    .rotated(by: 0.24)
                let hsPath = Path(
                    roundedRect: CGRect(x: -2.0 * scale, y: -7.2 * scale, width: 26.0 * scale, height: 14.4 * scale),
                    cornerRadius: 3.8 * scale
                ).applying(hsTransform)
                if isShadow {
                    layerCtx.fill(hsPath, with: .color(.black.opacity(shadowOpacity * 1.15)))
                } else {
                    // Silver collar joining tube to headshell
                    let collarPath = Path(
                        roundedRect: CGRect(x: -6.5 * scale, y: -4.2 * scale, width: 6.0 * scale, height: 8.4 * scale),
                        cornerRadius: 1.5 * scale
                    ).applying(hsTransform)
                    layerCtx.fill(collarPath, with: .color(Color(white: 0.72)))

                    layerCtx.fill(hsPath, with: .color(Color(white: 0.14)))
                    layerCtx.stroke(hsPath, with: .color(.white.opacity(0.26)), lineWidth: 0.9)

                    // Two silver cartridge mounting screws (matching Android VinylRecord.kt headshell)
                    let screwR = 1.6 * scale
                    for sy in [-2.6 * scale, 2.6 * scale] {
                        let screwPath = Path(
                            ellipseIn: CGRect(x: 10.5 * scale - screwR, y: sy - screwR, width: screwR * 2, height: screwR * 2)
                        ).applying(hsTransform)
                        layerCtx.fill(screwPath, with: .color(Color(white: 0.82)))
                    }

                    // Curved finger lift tab
                    var finger = Path()
                    finger.move(to: CGPoint(x: 11.0 * scale, y: -7.0 * scale))
                    finger.addQuadCurve(
                        to: CGPoint(x: 20.0 * scale, y: -14.5 * scale),
                        control: CGPoint(x: 14.5 * scale, y: -13.0 * scale)
                    )
                    layerCtx.stroke(
                        finger.applying(hsTransform),
                        with: .color(Color(white: 0.84)),
                        style: StrokeStyle(lineWidth: max(1.4, 1.9 * scale), lineCap: .round)
                    )

                    // Diamond stylus tip indicator
                    let tipR = 2.2 * scale
                    let tipPath = Path(
                        ellipseIn: CGRect(x: 22.0 * scale - tipR, y: -tipR, width: tipR * 2, height: tipR * 2)
                    ).applying(hsTransform)
                    layerCtx.fill(tipPath, with: .color(.white.opacity(0.92)))
                }
            }

            // Soft layered tonearm shadow (zero offscreen GPU blur or drawLayer allocation)
            drawArmAssembly(&ctx, 0.22, .zero)
            drawArmAssembly(
                &ctx,
                0.10,
                CGPoint(x: (1.2 + CGFloat(lift) * 1.4) * scale, y: (1.8 + CGFloat(lift) * 1.8) * scale)
            )

            // Crisp metallic tonearm layer
            drawArmAssembly(&ctx, nil, .zero)

            // Gimbal pivot bearing screw
            let capR = 3.8 * scale
            let capRect = CGRect(x: pivot.x - capR, y: pivot.y - capR, width: capR * 2, height: capR * 2)
            ctx.fill(
                Path(ellipseIn: capRect),
                with: .radialGradient(
                    Gradient(colors: [Color(white: 0.42), Color(white: 0.18)]),
                    center: CGPoint(x: pivot.x - 1, y: pivot.y - 1),
                    startRadius: 0.5,
                    endRadius: capR
                )
            )
        }
    }
}

// MARK: - 16 Vinyl Finishes Palette & Swatch View (Shared by VinylSkinView & VinylAppearanceEditorView)

public struct VinylFinishPalette: Sendable {
    public let base: Color
    public let innerBase: Color
    public let edgeBase: Color
    public let groove: Color
    public let sheen: Color
    public let accent: Color

    public static func resolve(
        finish: VinylFinish,
        customColorHex: String? = nil,
        tintSample: ArtworkTintSample = .neutral
    ) -> VinylFinishPalette {
        if let custom = Color(hexString: customColorHex) {
            return VinylFinishPalette(
                base: custom,
                innerBase: custom.opacity(0.92),
                edgeBase: custom.opacity(0.84),
                groove: .white.opacity(0.45),
                sheen: .white.opacity(0.30),
                accent: custom
            )
        }
        switch finish {
        case .classicBlack:
            return VinylFinishPalette(
                base: Color(white: 0.065),
                innerBase: Color(white: 0.09),
                edgeBase: Color(white: 0.045),
                groove: Color(white: 0.24),
                sheen: .white.opacity(0.22),
                accent: Color(white: 0.35)
            )
        case .obsidianGold:
            return VinylFinishPalette(
                base: Color(white: 0.06),
                innerBase: Color(red: 0.12, green: 0.10, blue: 0.05),
                edgeBase: Color(white: 0.04),
                groove: Color(red: 0.80, green: 0.64, blue: 0.26),
                sheen: Color(red: 0.96, green: 0.82, blue: 0.42).opacity(0.34),
                accent: Color(red: 0.88, green: 0.70, blue: 0.28)
            )
        case .pearlWhite:
            return VinylFinishPalette(
                base: Color(white: 0.90),
                innerBase: Color(white: 0.95),
                edgeBase: Color(white: 0.82),
                groove: Color(white: 0.64),
                sheen: .white.opacity(0.48),
                accent: Color(white: 0.85)
            )
        case .crimsonRuby:
            return VinylFinishPalette(
                base: Color(red: 0.42, green: 0.05, blue: 0.11),
                innerBase: Color(red: 0.54, green: 0.09, blue: 0.16),
                edgeBase: Color(red: 0.28, green: 0.03, blue: 0.07),
                groove: Color(red: 0.78, green: 0.22, blue: 0.28),
                sheen: .white.opacity(0.26),
                accent: Color(red: 0.80, green: 0.18, blue: 0.26)
            )
        case .cobaltBlue:
            return VinylFinishPalette(
                base: Color(red: 0.07, green: 0.18, blue: 0.46),
                innerBase: Color(red: 0.11, green: 0.26, blue: 0.58),
                edgeBase: Color(red: 0.04, green: 0.11, blue: 0.30),
                groove: Color(red: 0.26, green: 0.46, blue: 0.84),
                sheen: .white.opacity(0.26),
                accent: Color(red: 0.24, green: 0.46, blue: 0.86)
            )
        case .emeraldJade:
            return VinylFinishPalette(
                base: Color(red: 0.04, green: 0.26, blue: 0.17),
                innerBase: Color(red: 0.08, green: 0.36, blue: 0.24),
                edgeBase: Color(red: 0.02, green: 0.16, blue: 0.10),
                groove: Color(red: 0.18, green: 0.56, blue: 0.38),
                sheen: .white.opacity(0.24),
                accent: Color(red: 0.18, green: 0.58, blue: 0.38)
            )
        case .amberHoney:
            return VinylFinishPalette(
                base: Color(red: 0.54, green: 0.31, blue: 0.05),
                innerBase: Color(red: 0.68, green: 0.42, blue: 0.09),
                edgeBase: Color(red: 0.36, green: 0.19, blue: 0.03),
                groove: Color(red: 0.88, green: 0.60, blue: 0.18),
                sheen: .white.opacity(0.30),
                accent: Color(red: 0.90, green: 0.62, blue: 0.18)
            )
        case .smokedClear:
            return VinylFinishPalette(
                base: Color(white: 0.20).opacity(0.68),
                innerBase: Color(white: 0.28).opacity(0.62),
                edgeBase: Color(white: 0.12).opacity(0.76),
                groove: Color(white: 0.52),
                sheen: .white.opacity(0.36),
                accent: Color(white: 0.58)
            )
        case .frostedIce:
            return VinylFinishPalette(
                base: Color(red: 0.72, green: 0.84, blue: 0.92).opacity(0.72),
                innerBase: Color(red: 0.82, green: 0.91, blue: 0.97).opacity(0.66),
                edgeBase: Color(red: 0.58, green: 0.74, blue: 0.86).opacity(0.78),
                groove: .white,
                sheen: .white.opacity(0.46),
                accent: Color(red: 0.84, green: 0.92, blue: 0.98)
            )
        case .roseQuartz:
            return VinylFinishPalette(
                base: Color(red: 0.68, green: 0.40, blue: 0.48),
                innerBase: Color(red: 0.78, green: 0.50, blue: 0.58),
                edgeBase: Color(red: 0.52, green: 0.28, blue: 0.36),
                groove: Color(red: 0.92, green: 0.70, blue: 0.76),
                sheen: .white.opacity(0.32),
                accent: Color(red: 0.88, green: 0.64, blue: 0.70)
            )
        case .violetHaze:
            return VinylFinishPalette(
                base: Color(red: 0.24, green: 0.12, blue: 0.38),
                innerBase: Color(red: 0.34, green: 0.18, blue: 0.50),
                edgeBase: Color(red: 0.14, green: 0.07, blue: 0.24),
                groove: Color(red: 0.56, green: 0.38, blue: 0.74),
                sheen: .white.opacity(0.28),
                accent: Color(red: 0.54, green: 0.36, blue: 0.72)
            )
        case .midnightSplatter:
            return VinylFinishPalette(
                base: Color(red: 0.05, green: 0.07, blue: 0.14),
                innerBase: Color(red: 0.08, green: 0.11, blue: 0.20),
                edgeBase: Color(red: 0.03, green: 0.04, blue: 0.09),
                groove: Color(red: 0.34, green: 0.46, blue: 0.68),
                sheen: .white.opacity(0.28),
                accent: Color(red: 0.44, green: 0.68, blue: 0.92)
            )
        case .goldMetallic:
            return VinylFinishPalette(
                base: Color(red: 0.74, green: 0.56, blue: 0.18),
                innerBase: Color(red: 0.86, green: 0.70, blue: 0.28),
                edgeBase: Color(red: 0.56, green: 0.40, blue: 0.10),
                groove: Color(red: 0.96, green: 0.84, blue: 0.46),
                sheen: .white.opacity(0.42),
                accent: Color(red: 0.94, green: 0.78, blue: 0.36)
            )
        case .silverChrome:
            return VinylFinishPalette(
                base: Color(white: 0.68),
                innerBase: Color(white: 0.80),
                edgeBase: Color(white: 0.52),
                groove: Color(white: 0.90),
                sheen: .white.opacity(0.50),
                accent: Color(white: 0.82)
            )
        case .copperBronze:
            return VinylFinishPalette(
                base: Color(red: 0.62, green: 0.35, blue: 0.20),
                innerBase: Color(red: 0.74, green: 0.46, blue: 0.28),
                edgeBase: Color(red: 0.44, green: 0.23, blue: 0.12),
                groove: Color(red: 0.86, green: 0.58, blue: 0.40),
                sheen: .white.opacity(0.36),
                accent: Color(red: 0.82, green: 0.54, blue: 0.36)
            )
        case .artworkMatched, .pictureDisc:
            let base = tintSample.primary
            return VinylFinishPalette(
                base: base,
                innerBase: tintSample.secondary,
                edgeBase: base.opacity(0.86),
                groove: .white.opacity(0.42),
                sheen: .white.opacity(0.32),
                accent: tintSample.secondary
            )
        }
    }
}

/// Miniature `56 pt` visual vinyl disc swatch used in `VinylAppearanceEditorView`.
public struct VinylFinishSwatch: View {
    public let finish: VinylFinish
    public let tintSample: ArtworkTintSample
    public let size: CGFloat

    public init(finish: VinylFinish, tintSample: ArtworkTintSample = .neutral, size: CGFloat = 56) {
        self.finish = finish
        self.tintSample = tintSample
        self.size = size
    }

    public var body: some View {
        let pal = VinylFinishPalette.resolve(finish: finish, tintSample: tintSample)
        ZStack {
            Circle()
                .fill(
                    RadialGradient(
                        colors: [pal.innerBase, pal.base, pal.edgeBase],
                        center: .center,
                        startRadius: size * 0.14,
                        endRadius: size * 0.5
                    )
                )
            // Micro grooves
            ForEach([0.30, 0.37, 0.44], id: \.self) { frac in
                Circle()
                    .strokeBorder(pal.groove.opacity(0.28), lineWidth: 0.6)
                    .frame(width: size * frac * 2, height: size * frac * 2)
            }
            if finish == .midnightSplatter {
                ForEach(0..<10, id: \.self) { i in
                    let angle = Double(i) * 2.39996
                    let r = size * CGFloat(0.24 + Double(i % 4) * 0.055)
                    Circle()
                        .fill(i % 2 == 0 ? Color.white.opacity(0.75) : Color(red: 0.38, green: 0.74, blue: 0.96).opacity(0.75))
                        .frame(width: 3, height: 3)
                        .offset(x: cos(angle) * r, y: sin(angle) * r)
                }
            }
            // Bowtie sheen
            Circle()
                .fill(
                    AngularGradient(
                        stops: [
                            .init(color: .clear, location: 0.0),
                            .init(color: pal.sheen, location: 0.12),
                            .init(color: .clear, location: 0.25),
                            .init(color: .clear, location: 0.50),
                            .init(color: pal.sheen.opacity(0.75), location: 0.62),
                            .init(color: .clear, location: 0.75),
                            .init(color: .clear, location: 1.0),
                        ],
                        center: .center
                    )
                )
            // Center label dot + spindle
            Circle()
                .fill(pal.accent.opacity(0.85))
                .frame(width: size * 0.32, height: size * 0.32)
            Circle()
                .fill(.black)
                .frame(width: size * 0.09, height: size * 0.09)
        }
        .frame(width: size, height: size)
        .overlay(
            Circle().strokeBorder(.white.opacity(0.18), lineWidth: 0.75)
        )
    }
}
