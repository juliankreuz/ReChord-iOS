// ReChordUI — Physical Hi-Fi Speaker Driver Now Playing Skin (Upstream v1.31.0 SpeakerDriver.kt Parity).
// Features metallic chassis, 8 perimeter screws, Paper/Woven/Aluminum cone textures,
// Graphite/Album/Custom color modes, close-up vs. full-speaker framing, real-time bass cone excursion,
// curved arc scrubber clear of pull handle, and landscape Dynamic Island clearance.
// Performance architecture: pre-rasterized bounded-LRU chassis & cone textures (zero per-frame Canvas
// redraws or drawLayer VRAM churn on Paper/Woven/Aluminum), single-pass reference-type physics driver
// with pure GPU scaleEffect transforms, baked dust-cap drop shadow (zero dynamic Gaussian blur),
// and isolated PlaybackClock observation inside the curved seek arc leaf view.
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

// MARK: - Bounded Pre-Rasterized Texture Cache (Zero Per-Frame Draw Calls & Zero Leaks)

@MainActor
internal final class SpeakerTextureCache: NSObject {
    static let shared = SpeakerTextureCache(maxEntriesPerKind: 8)
    /// Centered square canvas diameter multiplier for chassis bitmaps (`1.14 * 2`, comfortably containing shadow & rim).
    static let chassisCanvasFactor: CGFloat = 2.28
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
        let surroundRGB24: UInt32
        let screwRGB24: UInt32
        let landscapeStyle: Bool
    }

    struct ConeKey: Hashable {
        let isLargeBucket: Bool
        let finish: SpeakerConeFinish
        let coneRGB24: UInt32
        let coneDeepRGB24: UInt32
        let landscapeStyle: Bool
    }

    private let maxEntriesPerKind: Int
    private var chassisEntries: [ChassisKey: CachedBitmap] = [:]
    private var chassisOrder: [ChassisKey] = []
    private var coneEntries: [ConeKey: CachedBitmap] = [:]
    private var coneOrder: [ConeKey] = []

    init(maxEntriesPerKind: Int = 8) {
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
        displayScale: CGFloat,
        landscapeStyle: Bool = false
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
            surroundRGB24: palette.rgb.surround.quantizedRGB24,
            screwRGB24: palette.rgb.screw.quantizedRGB24,
            landscapeStyle: landscapeStyle
        )
        if let existing = chassisEntries[key] {
            touchLRU(key, in: &chassisOrder)
            return existing
        }

        let view = SpeakerStaticChassisCanvas(
            radius: canonicalRadius,
            screwTurn: Double(screwTurnHalfDeg) * 0.5,
            palette: palette,
            landscapeStyle: landscapeStyle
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
        displayScale: CGFloat,
        landscapeStyle: Bool = false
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
            coneDeepRGB24: palette.rgb.coneDeep.quantizedRGB24,
            landscapeStyle: landscapeStyle
        )
        if let existing = coneEntries[key] {
            touchLRU(key, in: &coneOrder)
            return existing
        }

        let view = SpeakerStaticConeCanvas(
            coneRadius: canonicalConeRadius,
            driverRadius: canonicalDriverRadius,
            finish: finish,
            palette: palette,
            landscapeStyle: landscapeStyle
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

    /// Pre-warms the opposite orientation's chassis & cone off the rotation critical path so
    /// Portrait ↔ Landscape rotation runs with 0 ms of main-thread `ImageRenderer` work.
    func prewarmOppositeOrientation(
        driverRadius: CGFloat,
        portraitScrewTurn: Double,
        finish: SpeakerConeFinish,
        palette: SpeakerVisualPalette,
        displayScale: CGFloat,
        currentlyLandscape: Bool
    ) {
        let targetLandscape = !currentlyLandscape
        let targetScrewTurn = targetLandscape ? -12.5 : portraitScrewTurn
        _ = chassisBitmap(
            driverRadius: max(120.0, driverRadius),
            screwTurn: targetScrewTurn,
            palette: palette,
            displayScale: displayScale,
            landscapeStyle: targetLandscape
        )
        _ = coneBitmap(
            driverRadius: max(120.0, driverRadius),
            finish: finish,
            palette: palette,
            displayScale: displayScale,
            landscapeStyle: targetLandscape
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
        let coneScale: CGFloat
        let capScale: CGFloat
        let isSettled: Bool
        let swapGlow: Double
        let screenOldAlpha: Double
        let screenNewAlpha: Double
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

    // Landscape-only SpeakerSwap + ripple + cabinet jolt state (Android SpeakerDriver.kt parity)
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

    func resetClock() {
        lastTickTime = 0
    }

    func onTrackChanged() {
        beatDetector.reset()
        unheardDuration = 0
    }

    func startLandscapeSwap(at now: TimeInterval) {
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

    func consumeSettleNotificationIfNeeded(isPlaying: Bool, frame: Frame) -> Bool {
        guard !isPlaying, frame.isSettled, !didNotifySettled else { return false }
        didNotifySettled = true
        return true
    }

    func advance(
        now: TimeInterval,
        isPlaying: Bool,
        moveWithMusic: Bool,
        reduceAnimation: Bool,
        previewOnly: Bool,
        landscapeEffects: Bool,
        coneRadius: Double = 0,
        capRadius: Double = 0,
        sampleBassEnergy: (() -> Float)?
    ) -> Frame {
        guard !previewOnly, !reduceAnimation, moveWithMusic else {
            lastTickTime = 0
            swapStartTime = nil
            joltStartTime = nil
            shownConePos = 0
            shownCapPos = 0
            return Frame(
                coneScale: 1.0,
                capScale: 1.0,
                isSettled: true,
                swapGlow: 1.0,
                screenOldAlpha: 0.0,
                screenNewAlpha: 1.0,
                jolt: 0.0,
                ripples: []
            )
        }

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
                landscapeEffects: landscapeEffects,
                coneRadius: coneRadius,
                capRadius: capRadius
            )
        }

        let dt = min(0.05, max(0.001, now - lastTickTime))
        lastTickTime = now

        var swapPower: Double = 1.0
        var swapAnticipation: Double = 0.0
        if landscapeEffects, let swapStart = swapStartTime {
            let t = (now - swapStart) / SpeakerSwapCurve.durationSeconds
            if t >= 1.0 {
                swapStartTime = nil
            } else {
                let curve = SpeakerSwapCurve(t: t)
                swapPower = curve.powerDown
                swapAnticipation = curve.anticipation
                if !swapDidLandKick && t >= SpeakerSwapCurve.landsT {
                    swapDidLandKick = true
                    spring.kick(strength: SpeakerSwapCurve.kickStrength)
                    joltStartTime = now
                    emitRipple(at: now, strength: 1.0)
                }
            }
        }

        if isPlaying {
            didNotifySettled = false
            let prevSec = elapsedPlaySeconds
            elapsedPlaySeconds += dt

            var rest = SpeakerBeatDetector.fallbackBreath(seconds: elapsedPlaySeconds)
            let heard = Double(sampleBassEnergy?() ?? -1)
            if heard >= 0 {
                unheardDuration = 0
                let kick = beatDetector.feed(heard: heard, dt: dt)
                rest += beatDetector.sway
                if kick > 0 {
                    let scaledKick = kick * swapPower
                    spring.kick(strength: scaledKick)
                    if landscapeEffects && scaledKick >= 0.72 {
                        emitRipple(at: now, strength: min(1.0, scaledKick))
                    }
                }
            } else {
                unheardDuration += dt
                if unheardDuration > 3.0,
                   SpeakerBeatDetector.fallbackBeat(from: prevSec, to: elapsedPlaySeconds) {
                    let fk = SpeakerBeatDetector.fallbackKick(seconds: elapsedPlaySeconds) * swapPower
                    spring.kick(strength: fk)
                    if landscapeEffects && fk >= 0.85 {
                        emitRipple(at: now, strength: 0.75)
                    }
                }
            }
            spring.step(dt: dt, rest: rest * swapPower + swapAnticipation)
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
            landscapeEffects: landscapeEffects,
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
        landscapeEffects: Bool,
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
        if landscapeEffects, let swapStart = swapStartTime {
            let t = (now - swapStart) / SpeakerSwapCurve.durationSeconds
            if t < 1.0 {
                let curve = SpeakerSwapCurve(t: t)
                swapGlow = curve.glow
                screenOldAlpha = t < SpeakerSwapCurve.offT ? curve.screenOld : 0.0
                screenNewAlpha = curve.screenNew
            }
        }

        var jolt = 0.0
        if landscapeEffects, let jStart = joltStartTime {
            let u = (now - jStart) / SpeakerSwapCurve.joltDurationSeconds
            if u >= 1.0 {
                joltStartTime = nil
            } else if u >= 0 {
                jolt = sin(u * .pi)
            }
        }

        var activeRipples: [Ripple] = []
        if landscapeEffects {
            for slot in rippleSlots where slot.startTime > 0 {
                let age = (now - slot.startTime) / Self.rippleDuration
                if age >= 0 && age < 1.0 {
                    activeRipples.append(
                        Ripple(originX: slot.originX, originY: slot.originY, age: age, strength: slot.strength)
                    )
                }
            }
        }

        let settledNow = isSettled && activeRipples.isEmpty
        return Frame(
            coneScale: coneScale,
            capScale: capScale,
            isSettled: settledNow,
            swapGlow: swapGlow,
            screenOldAlpha: screenOldAlpha,
            screenNewAlpha: screenNewAlpha,
            jolt: jolt,
            ripples: activeRipples
        )
    }
}

// MARK: - Interactive Physical Speaker Driver View

/// Interactive physical Speaker Driver Now Playing skin.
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
    @State private var hasActiveImpulse: Bool = false
    @State private var activeArcClaimed: Bool? = nil
    @State private var isScrubbingArc: Bool = false
    @State private var scrubPreviewProgress: Double?
    @State private var tapFlashOpacity: Double = 0
    @State private var lastObservedSong: Song? = nil
    @State private var swapOutgoingSong: Song? = nil
    @State private var swipeState = TrackSwipeState()
    @State private var cachedPortraitScrewTurn: Double = 0.0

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

    private var useLandscapeStyle: Bool {
        landscape && !centeredPreview
    }

    private var prewarmKey: String {
        let p = palette.rgb
        return "\(landscape)|\(finish.rawValue)|\(p.frameLight.quantizedRGB24)|\(p.cone.quantizedRGB24)|\(Int(displayScale * 4))|\(previewOnly)|\(centeredPreview)"
    }

    public var body: some View {
        let resolvedPalette = palette
        let landscapeStyle = useLandscapeStyle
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
            let capDiameter = max(24.0, CGFloat(geometry.capRadius * 2.0))
            let bezelDiameter = capDiameter * 1.08

            let cachedChassis = SpeakerTextureCache.shared.chassisBitmap(
                driverRadius: driverRadius,
                screwTurn: geometry.screwTurn,
                palette: resolvedPalette,
                displayScale: displayScale,
                landscapeStyle: landscapeStyle
            )
            let cachedCone = SpeakerTextureCache.shared.coneBitmap(
                driverRadius: driverRadius,
                finish: finish,
                palette: resolvedPalette,
                displayScale: displayScale,
                landscapeStyle: landscapeStyle
            )

            ZStack(alignment: .topLeading) {
                // Single persistent driver layer across Portrait ↔ Landscape (zero view destruction/remount;
                // Portrait applies identity joltScale=1, joltY=0, no ripples, no swap glow — 100% unchanged).
                SpeakerAnimatedDriverLayer(
                    stageSize: geo.size,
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
                    swapOutgoingSong: landscapeStyle ? swapOutgoingSong : nil,
                    glowAccent: landscapeStyle ? tintSample.lyricAccent : .white,
                    tapFlashOpacity: tapFlashOpacity,
                    isPlaying: isPlaying,
                    moveWithMusic: moveWithMusic,
                    reduceAnimation: effectiveReduceAnimation,
                    previewOnly: previewOnly,
                    landscapeStyle: landscapeStyle,
                    sceneActive: scenePhase == .active,
                    hasActiveImpulse: hasActiveImpulse,
                    motionDriver: motionDriver,
                    sampleBassEnergy: sampleBassEnergy,
                    onSettled: {
                        if hasActiveImpulse {
                            hasActiveImpulse = false
                        }
                        if swapOutgoingSong != nil {
                            swapOutgoingSong = nil
                        }
                    }
                )
                .allowsHitTesting(false)

                // Layer 3: Isolated curved seek arc (ONLY this tiny leaf subscribes to `clock?.progress`)
                if !centeredPreview {
                    SpeakerSeekArcLayer(
                        clock: clock,
                        fallbackProgress: progress,
                        scrubPreviewProgress: scrubPreviewProgress,
                        isScrubbingArc: isScrubbingArc,
                        geometry: geometry,
                        landscapeStyle: landscapeStyle,
                        accentColor: tintSample.lyricAccent,
                        durationSeconds: clock?.duration ?? song?.durationSeconds ?? 0,
                        previewOnly: previewOnly,
                        onSeekProgress: onSeekProgress
                    )
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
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
                    finish: finish,
                    palette: resolvedPalette,
                    displayScale: displayScale,
                    currentlyLandscape: landscapeStyle
                )
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 0)
                    .updating($isArcDragActive) { _, state, _ in
                        state = true
                    }
                    .onChanged { value in
                        guard !previewOnly else { return }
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
                            let startPt = SkinPoint(x: value.startLocation.x, y: value.startLocation.y)
                            let hitTol = max(24.0, geometry.radius * 0.11)
                            if geometry.isOnArc(startPt, tolerance: hitTol) {
                                activeArcClaimed = true
                                isScrubbingArc = true
                                sheetGestureState?.setChildGestureActive(true, token: scrubGestureToken)
                                onScrubChanged?(true)
                                if landscapeStyle {
                                    ReChordHaptics.tap(enabled: hapticEnabled)
                                }
                            } else {
                                activeArcClaimed = false
                                if value.translation.width == 0 && value.translation.height == 0 {
                                    // Tap on cone: tactile punch or soft glass flash
                                    let dist = startPt.distance(to: geometry.center)
                                    if dist <= geometry.coneRadius && dist >= geometry.capRadius * 0.85 {
                                        let normX = (startPt.x - geometry.center.x) / max(1.0, geometry.coneRadius)
                                        let normY = (startPt.y - geometry.center.y) / max(1.0, geometry.coneRadius)
                                        triggerConePunch(normX: normX, normY: normY)
                                    }
                                }
                            }
                        }
                        if activeArcClaimed == true && isScrubbingArc {
                            let pt = SkinPoint(x: value.location.x, y: value.location.y)
                            scrubPreviewProgress = geometry.progress(at: pt)
                        }
                    }
                    .onEnded { value in
                        activeArcClaimed = nil
                        sheetGestureState?.setChildGestureActive(false, token: scrubGestureToken)
                        guard !previewOnly else { return }
                        if isScrubbingArc {
                            let pt = SkinPoint(x: value.location.x, y: value.location.y)
                            let finalProgress = scrubPreviewProgress ?? geometry.progress(at: pt)
                            isScrubbingArc = false
                            scrubPreviewProgress = nil
                            onScrubChanged?(false)
                            onSeekProgress?(finalProgress)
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
            // Landscape-only horizontal track swipe (cabinet holds still while playing SpeakerSwap!)
            .alternateTrackSwipe(
                enabled: landscapeStyle && !previewOnly && !isScrubbingArc && (onSkipNext != nil || onSkipPrevious != nil),
                reduceMotion: effectiveReduceAnimation,
                hapticEnabled: hapticEnabled,
                state: $swipeState,
                onSkipNext: { onSkipNext?() },
                onSkipPrevious: { onSkipPrevious?() }
            )
        }
        .onAppear {
            lastObservedSong = song
        }
        .onChange(of: song?.id) { _, _ in
            activeArcClaimed = nil
            sheetGestureState?.setChildGestureActive(false, token: scrubGestureToken)
            if isScrubbingArc {
                isScrubbingArc = false
                scrubPreviewProgress = nil
                onScrubChanged?(false)
            }
            let previous = lastObservedSong
            lastObservedSong = song
            motionDriver.onTrackChanged()
            guard !effectiveReduceAnimation, moveWithMusic, !previewOnly else { return }
            if useLandscapeStyle, let prev = previous, let curr = song, prev.id != curr.id {
                swapOutgoingSong = prev
                motionDriver.startLandscapeSwap(at: Date.timeIntervalSinceReferenceDate)
                hasActiveImpulse = true
            } else {
                motionDriver.kick(strength: 0.95)
                hasActiveImpulse = true
            }
        }
        .onChange(of: isPlaying) { _, playing in
            if !playing {
                motionDriver.onPause()
                if !motionDriver.isSettled && !effectiveReduceAnimation && moveWithMusic && !previewOnly {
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
        }
    }

    private func triggerConePunch(normX: Double = 0, normY: Double = 0) {
        if effectiveReduceAnimation {
            tapFlashOpacity = 0.26
            withAnimation(.easeOut(duration: 0.26)) {
                tapFlashOpacity = 0
            }
        } else if moveWithMusic {
            motionDriver.kick(strength: useLandscapeStyle ? 1.0 : 0.85)
            if useLandscapeStyle {
                motionDriver.emitRipple(
                    at: Date.timeIntervalSinceReferenceDate,
                    strength: 0.9,
                    normX: normX,
                    normY: normY
                )
                ReChordHaptics.tap(enabled: hapticEnabled)
            }
            hasActiveImpulse = true
        }
    }
}

// MARK: - Isolated 60 Hz GPU-Scaled Cone & Dust-Cap Layer

private struct SpeakerAnimatedDriverLayer: View {
    let stageSize: CGSize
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
    let swapOutgoingSong: Song?
    let glowAccent: Color
    let tapFlashOpacity: Double
    let isPlaying: Bool
    let moveWithMusic: Bool
    let reduceAnimation: Bool
    let previewOnly: Bool
    let landscapeStyle: Bool
    let sceneActive: Bool
    let hasActiveImpulse: Bool
    let motionDriver: SpeakerMotionDriver
    let sampleBassEnergy: (() -> Float)?
    let onSettled: @MainActor @Sendable () -> Void

    @Environment(\.nowPlayingSheetController) private var sheetController

    private var pauseTimeline: Bool {
        previewOnly || !sceneActive || reduceAnimation || !moveWithMusic || (!isPlaying && !hasActiveImpulse)
    }

    var body: some View {
        let dockEnabled = !landscapeStyle && !previewOnly
        let hideCapArtworkForDock = dockEnabled && (sheetController?.isDockFlightVisible ?? false)

        TimelineView(.animation(paused: pauseTimeline)) { timeline in
            let pixelScale = max(1.0, Double(displayScale))
            let motion = motionDriver.advance(
                now: timeline.date.timeIntervalSinceReferenceDate,
                isPlaying: isPlaying,
                moveWithMusic: moveWithMusic,
                reduceAnimation: reduceAnimation,
                previewOnly: previewOnly,
                landscapeEffects: landscapeStyle,
                coneRadius: Double(coneRadius) * pixelScale,
                capRadius: Double(capDiameter * 0.5) * pixelScale,
                sampleBassEnergy: sampleBassEnergy
            )
            let _ = notifyIfSettled(motion)
            let joltScale = landscapeStyle ? CGFloat(1.0 + 0.012 * motion.jolt) : 1.0
            let joltY = landscapeStyle ? CGFloat(2.0 * motion.jolt) : 0.0
            let capRelativeScale = CGFloat(motion.capScale) / max(0.001, CGFloat(motion.coneScale))

            ZStack(alignment: .topLeading) {
                if let chassisBitmap {
                    Image(decorative: chassisBitmap.image, scale: chassisBitmap.scale)
                        .resizable()
                        .interpolation(.medium)
                        .frame(width: chassisCanvasSide, height: chassisCanvasSide)
                        .scaleEffect(joltScale)
                        .position(x: center.x, y: center.y + joltY)
                }

                // Unified centered cone container (exact Android SpeakerDriver.kt nesting parity):
                // cone texture, air ripples, and circular dust-cap artwork share one geometric center
                // so the album art stays dead-center inside the cone in both Portrait and Landscape.
                ZStack(alignment: .center) {
                    if let coneBitmap {
                        Image(decorative: coneBitmap.image, scale: coneBitmap.scale)
                            .resizable()
                            .interpolation(.medium)
                            .frame(width: coneCanvasSide, height: coneCanvasSide)
                    }

                    if landscapeStyle && !motion.ripples.isEmpty {
                        Canvas { ctx, canvasSize in
                            let c = CGPoint(x: canvasSize.width * 0.5, y: canvasSize.height * 0.5)
                            let rc = coneRadius
                            let capEdge = capDiameter * 0.54
                            ctx.clip(to: Path(ellipseIn: CGRect(x: c.x - rc, y: c.y - rc, width: rc * 2, height: rc * 2)))
                            for ripple in motion.ripples {
                                let fromCenter = abs(ripple.originX) < 0.001 && abs(ripple.originY) < 0.001
                                let pt = CGPoint(
                                    x: c.x + CGFloat(ripple.originX) * rc,
                                    y: c.y + CGFloat(ripple.originY) * rc
                                )
                                let r = fromCenter
                                    ? capEdge + (rc - capEdge) * CGFloat(ripple.age)
                                    : 4.0 + rc * 0.8 * CGFloat(ripple.age)
                                let fade = 1.0 - ripple.age
                                let strokeW = CGFloat(2.5 * (1.0 - ripple.age * 0.5))
                                let rect = CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2)
                                ctx.stroke(
                                    Path(ellipseIn: rect),
                                    with: .color(.white.opacity(0.26 * ripple.strength * fade)),
                                    lineWidth: strokeW
                                )
                                let outerRect = rect.insetBy(dx: -2.0, dy: -2.0)
                                ctx.stroke(
                                    Path(ellipseIn: outerRect),
                                    with: .color(.black.opacity(0.18 * ripple.strength * fade)),
                                    lineWidth: max(1.0, strokeW * 0.8)
                                )
                            }
                        }
                        .frame(width: coneCanvasSide, height: coneCanvasSide)
                    }

                    SpeakerCenterCapView(
                        song: song,
                        swapOutgoingSong: landscapeStyle ? swapOutgoingSong : nil,
                        capDiameter: capDiameter,
                        bezelDiameter: bezelDiameter,
                        tapFlashOpacity: tapFlashOpacity,
                        landscapeStyle: landscapeStyle,
                        glowAccent: glowAccent,
                        screenNewAlpha: landscapeStyle ? motion.screenNewAlpha : 1.0,
                        screenOldAlpha: landscapeStyle ? motion.screenOldAlpha : 0.0,
                        hideArtworkForDock: hideCapArtworkForDock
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

    private func notifyIfSettled(_ frame: SpeakerMotionDriver.Frame) {
        if motionDriver.consumeSettleNotificationIfNeeded(isPlaying: isPlaying, frame: frame) {
            let callback = onSettled
            Task { @MainActor in
                callback()
            }
        }
    }
}

// MARK: - Center Dust-Cap Artwork Screen (Zero Dynamic Blur Shadow)

private struct SpeakerCenterCapView: View, Equatable {
    let song: Song?
    let swapOutgoingSong: Song?
    let capDiameter: CGFloat
    let bezelDiameter: CGFloat
    let tapFlashOpacity: Double
    let landscapeStyle: Bool
    let glowAccent: Color
    let screenNewAlpha: Double
    let screenOldAlpha: Double
    let hideArtworkForDock: Bool

    nonisolated static func == (lhs: SpeakerCenterCapView, rhs: SpeakerCenterCapView) -> Bool {
        lhs.song?.id == rhs.song?.id &&
            lhs.song?.thumbnailURL == rhs.song?.thumbnailURL &&
            lhs.song?.localURL == rhs.song?.localURL &&
            lhs.swapOutgoingSong?.id == rhs.swapOutgoingSong?.id &&
            lhs.capDiameter == rhs.capDiameter &&
            lhs.bezelDiameter == rhs.bezelDiameter &&
            lhs.tapFlashOpacity == rhs.tapFlashOpacity &&
            lhs.landscapeStyle == rhs.landscapeStyle &&
            lhs.glowAccent == rhs.glowAccent &&
            lhs.hideArtworkForDock == rhs.hideArtworkForDock &&
            abs(lhs.screenNewAlpha - rhs.screenNewAlpha) < 0.005 &&
            abs(lhs.screenOldAlpha - rhs.screenOldAlpha) < 0.005
    }

    var body: some View {
        let shadowSpread = max(8.0, capDiameter * 0.16)
        let shadowDiameter = bezelDiameter + shadowSpread * 2.0
        let capBoxSide = max(bezelDiameter * 1.6, shadowDiameter + 8.0)
        let litIntensity = max(screenOldAlpha, screenNewAlpha)

        ZStack(alignment: .center) {
            // Landscape-only subtle screen glow thrown onto the surrounding cone (Android SpeakerDriver.kt drawScreenBezel parity)
            if landscapeStyle && litIntensity > 0.02 {
                Circle()
                    .fill(
                        RadialGradient(
                            stops: [
                                .init(color: glowAccent.opacity(0.24 * litIntensity), location: 0.56),
                                .init(color: glowAccent.opacity(0.08 * litIntensity), location: 0.78),
                                .init(color: .clear, location: 1.0),
                            ],
                            center: .center,
                            startRadius: bezelDiameter * 0.45,
                            endRadius: bezelDiameter * 0.80
                        )
                    )
                    .frame(width: bezelDiameter * 1.6, height: bezelDiameter * 1.6)
            }

            // Baked radial drop shadow (eliminates per-frame dynamic CoreAnimation Gaussian blur pass)
            Circle()
                .fill(
                    RadialGradient(
                        stops: [
                            .init(color: .black.opacity(0.60), location: 0.68),
                            .init(color: .black.opacity(0.28), location: 0.84),
                            .init(color: .clear, location: 1.0),
                        ],
                        center: .center,
                        startRadius: 0,
                        endRadius: shadowDiameter * 0.5
                    )
                )
                .frame(width: shadowDiameter, height: shadowDiameter)
                .offset(y: 4)

            // Recessed metallic screen bezel
            Circle()
                .fill(
                    LinearGradient(
                        colors: [Color(white: 0.24), Color(white: 0.06)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: bezelDiameter, height: bezelDiameter)

            // Circular artwork display
            ZStack(alignment: .center) {
                Group {
                    if let song {
                        SongArtworkView(
                            song: song,
                            size: capDiameter,
                            cornerRadius: capDiameter * 0.5,
                            showBorder: false,
                            preservePreviousDuringLoad: true,
                            preferredPixelSize: 1024
                        )
                        .environment(\.rechordSquareVideoThumbnails, true)
                    } else {
                        Circle()
                            .fill(Color(white: 0.12))
                            .overlay(
                                Image(systemName: "hifispeaker.fill")
                                    .font(.system(size: capDiameter * 0.34, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.45))
                            )
                    }
                }
                if landscapeStyle && screenNewAlpha < 0.995 {
                    Color.black.opacity(max(0, min(1, 1.0 - screenNewAlpha)))
                }
                if landscapeStyle, let outgoing = swapOutgoingSong, screenOldAlpha > 0.01 {
                    SongArtworkView(
                        song: outgoing,
                        size: capDiameter,
                        cornerRadius: capDiameter * 0.5,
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
            .overlay(
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [.white.opacity(0.18 + tapFlashOpacity), .clear, .black.opacity(0.28)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            )
            .overlay(
                Circle()
                    .strokeBorder(.white.opacity(0.22), lineWidth: 1)
            )
        }
        .frame(width: capBoxSide, height: capBoxSide)
    }
}

// MARK: - Isolated Curved Seek Arc Layer

private struct SpeakerSeekArcLayer: View {
    let clock: PlaybackClock?
    let fallbackProgress: Double
    let scrubPreviewProgress: Double?
    let isScrubbingArc: Bool
    let geometry: SpeakerDriverGeometry
    let landscapeStyle: Bool
    let accentColor: Color
    let durationSeconds: Double
    let previewOnly: Bool
    let onSeekProgress: ((Double) -> Void)?

    var body: some View {
        let effectiveProgress = scrubPreviewProgress ?? clock?.progress ?? fallbackProgress
        ZStack(alignment: .topLeading) {
            Canvas { ctx, _ in
                guard geometry.radius > 4 else { return }
                let c = CGPoint(x: geometry.center.x, y: geometry.center.y)
                let arcR = CGFloat(geometry.arcRadius)
                let trackWidth = landscapeStyle ? 3.5 : max(2.8, CGFloat(geometry.radius) * 0.015)

                // SwiftUI Path.addArc uses 0° at 3 o'clock clockwise, while SpeakerArc uses 0° at 12 o'clock clockwise.
                let startSwift = Angle(degrees: geometry.arc.start - 90.0)
                let endSwift = Angle(degrees: geometry.arc.end - 90.0)
                let curSwift = Angle(degrees: geometry.arc.angle(forProgress: effectiveProgress) - 90.0)

                var baseArc = Path()
                baseArc.addArc(center: c, radius: arcR, startAngle: startSwift, endAngle: endSwift, clockwise: false)
                ctx.stroke(
                    baseArc,
                    with: .color(landscapeStyle ? .black.opacity(0.50) : .white.opacity(0.16)),
                    style: StrokeStyle(lineWidth: trackWidth, lineCap: .round)
                )

                var activeArc = Path()
                activeArc.addArc(center: c, radius: arcR, startAngle: startSwift, endAngle: curSwift, clockwise: false)
                if landscapeStyle && effectiveProgress > 0.001 {
                    ctx.stroke(
                        activeArc,
                        with: .color(accentColor.opacity(0.28)),
                        style: StrokeStyle(lineWidth: 8.0, lineCap: .round)
                    )
                }
                ctx.stroke(
                    activeArc,
                    with: .color(landscapeStyle ? accentColor.opacity(0.95) : .white.opacity(0.92)),
                    style: StrokeStyle(lineWidth: trackWidth, lineCap: .round)
                )

                let kp = geometry.knobPoint(progress: effectiveProgress)
                let knobR: CGFloat = landscapeStyle
                    ? (isScrubbingArc ? 9.0 : 6.0)
                    : (isScrubbingArc ? trackWidth * 2.15 : trackWidth * 1.55)
                let knobRect = CGRect(x: kp.x - knobR, y: kp.y - knobR, width: knobR * 2, height: knobR * 2)
                ctx.fill(
                    Path(ellipseIn: knobRect.insetBy(dx: -1.5, dy: -1.5).offsetBy(dx: 0, dy: 1)),
                    with: .color(.black.opacity(0.40))
                )
                ctx.fill(Path(ellipseIn: knobRect), with: .color(.white))
            }
            .allowsHitTesting(false)

            // Landscape Android parity: scrub time pill centered in the bottom gap (180°) of SPEAKER_FULL_ARC
            if landscapeStyle && isScrubbingArc && durationSeconds > 0 {
                let bottomPt = geometry.point(atAngle: 180.0, distance: geometry.arcRadius)
                let elapsed = formatTime(durationSeconds * effectiveProgress)
                let total = formatTime(durationSeconds)
                Text("\(elapsed) / \(total)")
                    .font(.system(size: 13.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.96))
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.black.opacity(0.64), in: Capsule())
                    .position(x: bottomPt.x, y: bottomPt.y)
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
    }

    private func formatTime(_ seconds: Double) -> String {
        let total = ReChordSafeMath.safeRoundedInt(seconds, min: 0, max: 359_999)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - One-Shot Static Chassis & Cone Rasterization Canvases (Cached in SpeakerTextureCache)

private struct SpeakerStaticChassisCanvas: View {
    let radius: CGFloat
    let screwTurn: Double
    let palette: SpeakerVisualPalette
    let landscapeStyle: Bool

    var body: some View {
        Canvas { ctx, canvasSize in
            let c = CGPoint(x: canvasSize.width * 0.5, y: canvasSize.height * 0.5)
            let r = radius
            guard r > 4 else { return }

            // 1. Outer cast-aluminum basket shadow + beveled metallic frame
            let outerRect = CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
            ctx.fill(
                Path(ellipseIn: outerRect.insetBy(dx: -r * 0.012, dy: -r * 0.012)),
                with: .radialGradient(
                    Gradient(colors: [Color.black.opacity(0.60), Color.black.opacity(0.0)]),
                    center: CGPoint(x: c.x + r * 0.03, y: c.y + r * 0.05),
                    startRadius: r * 0.88,
                    endRadius: r * 1.08
                )
            )
            ctx.fill(
                Path(ellipseIn: outerRect),
                with: .linearGradient(
                    Gradient(colors: [palette.frameLight, palette.frameDark]),
                    startPoint: CGPoint(x: c.x - r, y: c.y - r),
                    endPoint: CGPoint(x: c.x + r, y: c.y + r)
                )
            )
            if landscapeStyle {
                // Brushed dual-lobe metallic rim sheen + stepped inner gasket lip (Android SpeakerDriver.kt drawSpeakerFrame)
                ctx.fill(
                    Path(ellipseIn: outerRect),
                    with: .conicGradient(
                        Gradient(stops: [
                            .init(color: .clear, location: 0.0),
                            .init(color: .white.opacity(0.09), location: 0.125),
                            .init(color: .clear, location: 0.25),
                            .init(color: .clear, location: 0.50),
                            .init(color: .white.opacity(0.11), location: 0.625),
                            .init(color: .clear, location: 0.75),
                            .init(color: .clear, location: 1.0),
                        ]),
                        center: c
                    )
                )
                let lipR = r * 0.985
                ctx.stroke(
                    Path(ellipseIn: CGRect(x: c.x - lipR, y: c.y - lipR, width: lipR * 2, height: lipR * 2)),
                    with: .linearGradient(
                        Gradient(colors: [.white.opacity(0.28), .clear, .black.opacity(0.50)]),
                        startPoint: CGPoint(x: c.x - r, y: c.y - r),
                        endPoint: CGPoint(x: c.x + r, y: c.y + r)
                    ),
                    lineWidth: max(1.6, r * 0.026)
                )
                let stepR = r * 0.905
                ctx.stroke(
                    Path(ellipseIn: CGRect(x: c.x - stepR, y: c.y - stepR, width: stepR * 2, height: stepR * 2)),
                    with: .linearGradient(
                        Gradient(colors: [.black.opacity(0.42), .clear, .white.opacity(0.16)]),
                        startPoint: CGPoint(x: c.x - r, y: c.y - r),
                        endPoint: CGPoint(x: c.x + r, y: c.y + r)
                    ),
                    lineWidth: max(1.2, r * 0.018)
                )
            } else {
                ctx.stroke(
                    Path(ellipseIn: outerRect.insetBy(dx: 0.75, dy: 0.75)),
                    with: .linearGradient(
                        Gradient(colors: [.white.opacity(0.24), .clear, .black.opacity(0.45)]),
                        startPoint: CGPoint(x: c.x - r, y: c.y - r),
                        endPoint: CGPoint(x: c.x + r, y: c.y + r)
                    ),
                    lineWidth: 1.4
                )
            }

            // 2. 8 perimeter recessed socket screws
            let screwDist = Double(r) * SpeakerDriverGeometry.screwFraction
            let screwR = max(2.2, r * 0.024)
            for baseDeg in SpeakerDriverGeometry.screwAngles {
                let deg = baseDeg + screwTurn
                let rad = deg * .pi / 180.0
                let pt = CGPoint(
                    x: c.x + CGFloat(sin(rad) * screwDist),
                    y: c.y - CGFloat(cos(rad) * screwDist)
                )
                let sRect = CGRect(x: pt.x - screwR, y: pt.y - screwR, width: screwR * 2, height: screwR * 2)
                ctx.fill(
                    Path(ellipseIn: sRect.insetBy(dx: -screwR * 0.28, dy: -screwR * 0.28)),
                    with: .color(.black.opacity(0.42))
                )
                ctx.fill(
                    Path(ellipseIn: sRect),
                    with: .linearGradient(
                        Gradient(colors: [palette.screw.opacity(0.95), Color(white: 0.18)]),
                        startPoint: CGPoint(x: pt.x - screwR, y: pt.y - screwR),
                        endPoint: CGPoint(x: pt.x + screwR, y: pt.y + screwR)
                    )
                )
                if landscapeStyle {
                    // Android SpeakerDriver.kt drawScrew cross-head Phillips slot rotated per screw
                    let slotRad = (deg * 1.7) * .pi / 180.0
                    let slotLen = screwR * 0.62
                    let dx1 = CGFloat(cos(slotRad)) * slotLen
                    let dy1 = CGFloat(sin(slotRad)) * slotLen
                    let dx2 = -dy1
                    let dy2 = dx1
                    var cross = Path()
                    cross.move(to: CGPoint(x: pt.x - dx1, y: pt.y - dy1))
                    cross.addLine(to: CGPoint(x: pt.x + dx1, y: pt.y + dy1))
                    cross.move(to: CGPoint(x: pt.x - dx2, y: pt.y - dy2))
                    cross.addLine(to: CGPoint(x: pt.x + dx2, y: pt.y + dy2))
                    ctx.stroke(
                        cross,
                        with: .color(.black.opacity(0.72)),
                        style: StrokeStyle(lineWidth: max(0.9, screwR * 0.28), lineCap: .round)
                    )
                } else {
                    let hexR = screwR * 0.45
                    ctx.fill(
                        Path(ellipseIn: CGRect(x: pt.x - hexR, y: pt.y - hexR, width: hexR * 2, height: hexR * 2)),
                        with: .color(.black.opacity(0.68))
                    )
                }
            }

            // 3. Gasket ring & rolled rubber surround
            let gasketR = r * CGFloat(SpeakerDriverGeometry.gasketFraction)
            let gasketRect = CGRect(x: c.x - gasketR, y: c.y - gasketR, width: gasketR * 2, height: gasketR * 2)
            ctx.fill(Path(ellipseIn: gasketRect), with: .color(Color(white: 0.07)))

            let surroundR = r * CGFloat(SpeakerDriverGeometry.surroundOuterFraction)
            let surroundRect = CGRect(x: c.x - surroundR, y: c.y - surroundR, width: surroundR * 2, height: surroundR * 2)
            ctx.fill(
                Path(ellipseIn: surroundRect),
                with: .radialGradient(
                    Gradient(stops: [
                        .init(color: palette.surround.opacity(0.92), location: 0.72),
                        .init(color: Color.white.opacity(landscapeStyle ? 0.20 : 0.14), location: 0.84),
                        .init(color: Color.black.opacity(0.88), location: 0.96),
                        .init(color: Color.black.opacity(0.95), location: 1.0),
                    ]),
                    center: CGPoint(x: c.x - r * 0.03, y: c.y - r * 0.03),
                    startRadius: surroundR * 0.65,
                    endRadius: surroundR
                )
            )
        }
    }
}

private struct SpeakerStaticConeCanvas: View {
    let coneRadius: CGFloat
    let driverRadius: CGFloat
    let finish: SpeakerConeFinish
    let palette: SpeakerVisualPalette
    let landscapeStyle: Bool

    var body: some View {
        Canvas { ctx, canvasSize in
            let c = CGPoint(x: canvasSize.width * 0.5, y: canvasSize.height * 0.5)
            let coneR = coneRadius
            guard coneR > 4 else { return }
            let coneRect = CGRect(x: c.x - coneR, y: c.y - coneR, width: coneR * 2, height: coneR * 2)

            // Base cone radial shading
            ctx.fill(
                Path(ellipseIn: coneRect),
                with: .radialGradient(
                    Gradient(stops: [
                        .init(color: palette.coneDeep, location: 0.0),
                        .init(color: palette.cone, location: 0.56),
                        .init(color: palette.coneDeep.opacity(0.95), location: 0.96),
                        .init(color: Color.black.opacity(0.55), location: 1.0),
                    ]),
                    center: CGPoint(x: c.x - coneR * 0.08, y: c.y - coneR * 0.08),
                    startRadius: coneR * 0.12,
                    endRadius: coneR
                )
            )

            // Cone finish texture details (rasterized ONCE per cache miss, never at 60 Hz!)
            switch finish {
            case .paper:
                let ringCount = landscapeStyle ? 14 : 10
                for idx in 1...ringCount {
                    let frac = 0.38 + (Double(idx) / Double(ringCount)) * 0.58
                    let rr = coneR * CGFloat(frac)
                    let ringRect = CGRect(x: c.x - rr, y: c.y - rr, width: rr * 2, height: rr * 2)
                    if landscapeStyle {
                        ctx.stroke(
                            Path(ellipseIn: ringRect),
                            with: .linearGradient(
                                Gradient(colors: [.white.opacity(0.08), .clear, .black.opacity(0.14)]),
                                startPoint: CGPoint(x: c.x - rr, y: c.y - rr),
                                endPoint: CGPoint(x: c.x + rr, y: c.y + rr)
                            ),
                            lineWidth: max(0.8, driverRadius * 0.005)
                        )
                    } else {
                        ctx.stroke(
                            Path(ellipseIn: ringRect),
                            with: .color(idx % 2 == 0 ? .white.opacity(0.045) : .black.opacity(0.08)),
                            lineWidth: max(0.6, driverRadius * 0.004)
                        )
                    }
                }
            case .woven:
                // Cross-hatched Kevlar / carbon weave clipped directly to cone (zero offscreen drawLayer)
                var clipped = ctx
                clipped.clip(to: Path(ellipseIn: coneRect))
                let step = landscapeStyle ? max(5.0, coneR * 0.068) : max(6.0, coneR * 0.085)
                var path = Path()
                var x = c.x - coneR * 1.45
                while x <= c.x + coneR {
                    path.move(to: CGPoint(x: x, y: c.y - coneR))
                    path.addLine(to: CGPoint(x: x + coneR * 0.45, y: c.y + coneR))
                    path.move(to: CGPoint(x: x + coneR * 0.45, y: c.y - coneR))
                    path.addLine(to: CGPoint(x: x, y: c.y + coneR))
                    x += step
                }
                clipped.stroke(path, with: .color(.white.opacity(landscapeStyle ? 0.08 : 0.065)), lineWidth: 0.85)
            case .aluminum:
                // Anisotropic spun metallic specular highlight + fine lathe grooves
                ctx.fill(
                    Path(ellipseIn: coneRect),
                    with: .conicGradient(
                        Gradient(colors: [
                            .white.opacity(0.18),
                            .black.opacity(0.10),
                            .white.opacity(0.24),
                            .black.opacity(0.14),
                            .white.opacity(0.18),
                        ]),
                        center: c
                    )
                )
                for idx in 1...14 {
                    let frac = 0.36 + (Double(idx) / 14.0) * 0.62
                    let rr = coneR * CGFloat(frac)
                    ctx.stroke(
                        Path(ellipseIn: CGRect(x: c.x - rr, y: c.y - rr, width: rr * 2, height: rr * 2)),
                        with: .color(.white.opacity(0.06)),
                        lineWidth: 0.65
                    )
                }
            }

            // Directional top-left highlight across cone
            ctx.fill(
                Path(ellipseIn: coneRect),
                with: .linearGradient(
                    Gradient(colors: [.white.opacity(0.15), .clear, .black.opacity(0.24)]),
                    startPoint: CGPoint(x: c.x - coneR, y: c.y - coneR),
                    endPoint: CGPoint(x: c.x + coneR, y: c.y + coneR)
                )
            )
        }
    }
}
