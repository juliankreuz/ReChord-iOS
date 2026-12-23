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
    static let shared = SpeakerTextureCache(maxEntriesPerKind: 4)

    struct CachedBitmap {
        let image: CGImage
        let scale: CGFloat
    }

    struct ChassisKey: Hashable {
        let widthHalfPt: Int
        let heightHalfPt: Int
        let centerXHalfPt: Int
        let centerYHalfPt: Int
        let radiusHalfPt: Int
        let screwTurnTenths: Int
        let scaleQuarter: Int
        let frameLightRGB24: UInt32
        let frameDarkRGB24: UInt32
        let surroundRGB24: UInt32
        let screwRGB24: UInt32
    }

    struct ConeKey: Hashable {
        let coneRadiusHalfPt: Int
        let finish: SpeakerConeFinish
        let scaleQuarter: Int
        let coneRGB24: UInt32
        let coneDeepRGB24: UInt32
    }

    private let maxEntriesPerKind: Int
    private var chassisEntries: [ChassisKey: CachedBitmap] = [:]
    private var chassisOrder: [ChassisKey] = []
    private var coneEntries: [ConeKey: CachedBitmap] = [:]
    private var coneOrder: [ConeKey] = []

    init(maxEntriesPerKind: Int = 4) {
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
        stageSize: CGSize,
        geometry: SpeakerDriverGeometry,
        palette: SpeakerVisualPalette,
        displayScale: CGFloat
    ) -> CachedBitmap? {
        guard stageSize.width >= 4, stageSize.height >= 4, geometry.radius > 4 else { return nil }
        let renderScale = Self.effectiveRenderScale(points: stageSize, displayScale: displayScale)
        let key = ChassisKey(
            widthHalfPt: Int((stageSize.width * 2.0).rounded()),
            heightHalfPt: Int((stageSize.height * 2.0).rounded()),
            centerXHalfPt: Int((geometry.center.x * 2.0).rounded()),
            centerYHalfPt: Int((geometry.center.y * 2.0).rounded()),
            radiusHalfPt: Int((geometry.radius * 2.0).rounded()),
            screwTurnTenths: Int((geometry.screwTurn * 10.0).rounded()),
            scaleQuarter: Int((renderScale * 4.0).rounded()),
            frameLightRGB24: palette.rgb.frameLight.quantizedRGB24,
            frameDarkRGB24: palette.rgb.frameDark.quantizedRGB24,
            surroundRGB24: palette.rgb.surround.quantizedRGB24,
            screwRGB24: palette.rgb.screw.quantizedRGB24
        )
        if let existing = chassisEntries[key] {
            touchLRU(key, in: &chassisOrder)
            return existing
        }

        let view = SpeakerStaticChassisCanvas(geometry: geometry, palette: palette)
            .frame(width: stageSize.width, height: stageSize.height)
        let renderer = ImageRenderer(content: view)
        renderer.proposedSize = ProposedViewSize(stageSize)
        renderer.scale = renderScale
        renderer.isOpaque = false
        guard let cgImage = renderer.cgImage else { return nil }

        let bitmap = CachedBitmap(image: cgImage, scale: renderScale)
        insertLRU(key, value: bitmap, dict: &chassisEntries, order: &chassisOrder)
        return bitmap
    }

    func coneBitmap(
        coneRadius: CGFloat,
        driverRadius: CGFloat,
        finish: SpeakerConeFinish,
        palette: SpeakerVisualPalette,
        displayScale: CGFloat
    ) -> CachedBitmap? {
        guard coneRadius > 4 else { return nil }
        let canvasSide = SpeakerSkinView.coneCanvasSide(coneRadius: coneRadius)
        let renderScale = Self.effectiveRenderScale(
            points: CGSize(width: canvasSide, height: canvasSide),
            displayScale: displayScale
        )
        let key = ConeKey(
            coneRadiusHalfPt: Int((coneRadius * 2.0).rounded()),
            finish: finish,
            scaleQuarter: Int((renderScale * 4.0).rounded()),
            coneRGB24: palette.rgb.cone.quantizedRGB24,
            coneDeepRGB24: palette.rgb.coneDeep.quantizedRGB24
        )
        if let existing = coneEntries[key] {
            touchLRU(key, in: &coneOrder)
            return existing
        }

        let view = SpeakerStaticConeCanvas(
            coneRadius: coneRadius,
            driverRadius: driverRadius,
            finish: finish,
            palette: palette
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
    struct Frame {
        let coneScale: CGFloat
        let capScale: CGFloat
        let isSettled: Bool
    }

    private var spring = SpeakerSpringPhysics()
    private var follower = SpeakerFollowerPhysics()
    private var beatDetector = SpeakerBeatDetector()
    private var lastTickTime: TimeInterval = 0
    private var elapsedPlaySeconds: Double = 0
    private var unheardDuration: Double = 0
    private var didNotifySettled: Bool = true

    var isSettled: Bool {
        spring.isSettled && follower.isSettled
    }

    func resetClock() {
        lastTickTime = 0
    }

    func onTrackChanged() {
        beatDetector.reset()
        unheardDuration = 0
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
        sampleBassEnergy: (() -> Float)?
    ) -> Frame {
        guard !previewOnly, !reduceAnimation, moveWithMusic else {
            lastTickTime = 0
            return Frame(coneScale: 1.0, capScale: 1.0, isSettled: true)
        }

        if lastTickTime == 0 {
            lastTickTime = now
            return currentFrame()
        }

        let dt = min(0.05, max(0.001, now - lastTickTime))
        lastTickTime = now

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
                    spring.kick(strength: kick)
                }
            } else {
                unheardDuration += dt
                if unheardDuration > 3.0,
                   SpeakerBeatDetector.fallbackBeat(from: prevSec, to: elapsedPlaySeconds) {
                    spring.kick(strength: SpeakerBeatDetector.fallbackKick(seconds: elapsedPlaySeconds))
                }
            }
            spring.step(dt: dt, rest: rest)
            follower.step(dt: dt, target: spring.position)
        } else {
            spring.step(dt: dt, rest: 0)
            follower.step(dt: dt, target: spring.position)
            if spring.isSettled && follower.isSettled {
                spring.reset()
                follower.reset()
                lastTickTime = 0
            }
        }

        return currentFrame()
    }

    private func currentFrame() -> Frame {
        let coneScale = CGFloat(1.0 + spring.position * SpeakerDriverGeometry.coneTravel)
        let capScale = CGFloat(
            1.0 + follower.position * (SpeakerDriverGeometry.coneTravel + SpeakerDriverGeometry.screenTravel)
        )
        return Frame(coneScale: coneScale, capScale: capScale, isSettled: isSettled)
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
    public let onSeekProgress: ((Double) -> Void)?
    public let onScrubChanged: ((Bool) -> Void)?

    @Environment(\.displayScale) private var displayScale
    @Environment(\.scenePhase) private var scenePhase
    @State private var motionDriver = SpeakerMotionDriver()
    @State private var hasActiveImpulse: Bool = false
    @State private var isScrubbingArc: Bool = false
    @State private var scrubPreviewProgress: Double?
    @State private var tapFlashOpacity: Double = 0

    static let coneEdgePadding: CGFloat = 2.0

    static func coneCanvasSide(coneRadius: CGFloat) -> CGFloat {
        ceil((coneRadius + coneEdgePadding) * 2.0)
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
        onSeekProgress: ((Double) -> Void)? = nil,
        onScrubChanged: ((Bool) -> Void)? = nil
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
        self.onSeekProgress = onSeekProgress
        self.onScrubChanged = onScrubChanged
    }

    private var palette: SpeakerVisualPalette {
        SpeakerVisualPalette.resolve(
            finish: finish,
            colorMode: colorMode,
            customColorHex: customColorHex,
            tintSample: tintSample
        )
    }

    public var body: some View {
        let resolvedPalette = palette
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
            let coneRadius = CGFloat(geometry.coneRadius)
            let coneSide = Self.coneCanvasSide(coneRadius: coneRadius)
            let capDiameter = max(24.0, CGFloat(geometry.capRadius * 2.0))
            let bezelDiameter = capDiameter * 1.08

            let cachedChassis = SpeakerTextureCache.shared.chassisBitmap(
                stageSize: geo.size,
                geometry: geometry,
                palette: resolvedPalette,
                displayScale: displayScale
            )
            let cachedCone = SpeakerTextureCache.shared.coneBitmap(
                coneRadius: coneRadius,
                driverRadius: CGFloat(geometry.radius),
                finish: finish,
                palette: resolvedPalette,
                displayScale: displayScale
            )

            ZStack(alignment: .topLeading) {
                // Layer 1: Pre-rasterized static chassis (outer shadow, metallic frame, 8 screws, gasket, surround)
                if let cachedChassis {
                    Image(decorative: cachedChassis.image, scale: cachedChassis.scale)
                        .resizable()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .allowsHitTesting(false)
                }

                // Layer 2: Isolated 60 Hz GPU-scaled cone + center dust-cap artwork
                SpeakerAnimatedDriverLayer(
                    coneBitmap: cachedCone,
                    coneCanvasSide: coneSide,
                    center: center,
                    capDiameter: capDiameter,
                    bezelDiameter: bezelDiameter,
                    song: song,
                    tapFlashOpacity: tapFlashOpacity,
                    isPlaying: isPlaying,
                    moveWithMusic: moveWithMusic,
                    reduceAnimation: reduceAnimation,
                    previewOnly: previewOnly,
                    sceneActive: scenePhase == .active,
                    hasActiveImpulse: hasActiveImpulse,
                    motionDriver: motionDriver,
                    sampleBassEnergy: sampleBassEnergy,
                    onSettled: {
                        if hasActiveImpulse {
                            hasActiveImpulse = false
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
                        geometry: geometry
                    )
                    .allowsHitTesting(false)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard !previewOnly else { return }
                        let pt = SkinPoint(x: value.location.x, y: value.location.y)
                        if !isScrubbingArc {
                            let hitTol = max(24.0, geometry.radius * 0.11)
                            if geometry.isOnArc(pt, tolerance: hitTol) {
                                isScrubbingArc = true
                                onScrubChanged?(true)
                            } else if value.translation.width == 0 && value.translation.height == 0 {
                                // Tap on cone: tactile punch or soft glass flash
                                let dist = pt.distance(to: geometry.center)
                                if dist <= geometry.coneRadius && dist >= geometry.capRadius * 0.85 {
                                    triggerConePunch()
                                }
                            }
                        }
                        if isScrubbingArc {
                            scrubPreviewProgress = geometry.progress(at: pt)
                        }
                    }
                    .onEnded { value in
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
        }
        .onChange(of: song?.id) { _, _ in
            motionDriver.onTrackChanged()
            if !reduceAnimation && moveWithMusic && !previewOnly {
                motionDriver.kick(strength: 0.95)
                hasActiveImpulse = true
            }
        }
        .onChange(of: isPlaying) { _, playing in
            if !playing {
                motionDriver.onPause()
                if !motionDriver.isSettled && !reduceAnimation && moveWithMusic && !previewOnly {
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

    private func triggerConePunch() {
        if reduceAnimation {
            tapFlashOpacity = 0.26
            withAnimation(.easeOut(duration: 0.26)) {
                tapFlashOpacity = 0
            }
        } else if moveWithMusic {
            motionDriver.kick(strength: 0.85)
            hasActiveImpulse = true
        }
    }
}

// MARK: - Isolated 60 Hz GPU-Scaled Cone & Dust-Cap Layer

private struct SpeakerAnimatedDriverLayer: View {
    let coneBitmap: SpeakerTextureCache.CachedBitmap?
    let coneCanvasSide: CGFloat
    let center: CGPoint
    let capDiameter: CGFloat
    let bezelDiameter: CGFloat
    let song: Song?
    let tapFlashOpacity: Double
    let isPlaying: Bool
    let moveWithMusic: Bool
    let reduceAnimation: Bool
    let previewOnly: Bool
    let sceneActive: Bool
    let hasActiveImpulse: Bool
    let motionDriver: SpeakerMotionDriver
    let sampleBassEnergy: (() -> Float)?
    let onSettled: @MainActor @Sendable () -> Void

    private var pauseTimeline: Bool {
        previewOnly || !sceneActive || reduceAnimation || !moveWithMusic || (!isPlaying && !hasActiveImpulse)
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: pauseTimeline)) { timeline in
            let motion = motionDriver.advance(
                now: timeline.date.timeIntervalSinceReferenceDate,
                isPlaying: isPlaying,
                moveWithMusic: moveWithMusic,
                reduceAnimation: reduceAnimation,
                previewOnly: previewOnly,
                sampleBassEnergy: sampleBassEnergy
            )
            let _ = notifyIfSettled(motion)

            ZStack(alignment: .topLeading) {
                if let coneBitmap {
                    Image(decorative: coneBitmap.image, scale: coneBitmap.scale)
                        .resizable()
                        .interpolation(.medium)
                        .frame(width: coneCanvasSide, height: coneCanvasSide)
                        .scaleEffect(motion.coneScale)
                        .position(center)
                }

                SpeakerCenterCapView(
                    song: song,
                    capDiameter: capDiameter,
                    bezelDiameter: bezelDiameter,
                    tapFlashOpacity: tapFlashOpacity
                )
                .equatable()
                .scaleEffect(motion.capScale)
                .position(center)
            }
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
    let capDiameter: CGFloat
    let bezelDiameter: CGFloat
    let tapFlashOpacity: Double

    nonisolated static func == (lhs: SpeakerCenterCapView, rhs: SpeakerCenterCapView) -> Bool {
        lhs.song?.id == rhs.song?.id &&
            lhs.song?.thumbnailURL == rhs.song?.thumbnailURL &&
            lhs.song?.localURL == rhs.song?.localURL &&
            lhs.capDiameter == rhs.capDiameter &&
            lhs.bezelDiameter == rhs.bezelDiameter &&
            lhs.tapFlashOpacity == rhs.tapFlashOpacity
    }

    var body: some View {
        let shadowSpread = max(8.0, capDiameter * 0.16)
        let shadowDiameter = bezelDiameter + shadowSpread * 2.0

        ZStack {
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
            Group {
                if let song {
                    SongArtworkView(
                        song: song,
                        size: capDiameter,
                        cornerRadius: capDiameter * 0.5,
                        showBorder: false,
                        preservePreviousDuringLoad: true
                    )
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
            .frame(width: capDiameter, height: capDiameter)
            .clipShape(Circle())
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
    }
}

// MARK: - Isolated Curved Seek Arc Layer

private struct SpeakerSeekArcLayer: View {
    let clock: PlaybackClock?
    let fallbackProgress: Double
    let scrubPreviewProgress: Double?
    let isScrubbingArc: Bool
    let geometry: SpeakerDriverGeometry

    var body: some View {
        let effectiveProgress = scrubPreviewProgress ?? clock?.progress ?? fallbackProgress
        Canvas { ctx, _ in
            guard geometry.radius > 4 else { return }
            let c = CGPoint(x: geometry.center.x, y: geometry.center.y)
            let arcR = CGFloat(geometry.arcRadius)
            let trackWidth = max(2.8, CGFloat(geometry.radius) * 0.015)

            // SwiftUI Path.addArc uses 0° at 3 o'clock clockwise, while SpeakerArc uses 0° at 12 o'clock clockwise.
            let startSwift = Angle(degrees: geometry.arc.start - 90.0)
            let endSwift = Angle(degrees: geometry.arc.end - 90.0)
            let curSwift = Angle(degrees: geometry.arc.angle(forProgress: effectiveProgress) - 90.0)

            var baseArc = Path()
            baseArc.addArc(center: c, radius: arcR, startAngle: startSwift, endAngle: endSwift, clockwise: false)
            ctx.stroke(
                baseArc,
                with: .color(.white.opacity(0.16)),
                style: StrokeStyle(lineWidth: trackWidth, lineCap: .round)
            )

            var activeArc = Path()
            activeArc.addArc(center: c, radius: arcR, startAngle: startSwift, endAngle: curSwift, clockwise: false)
            ctx.stroke(
                activeArc,
                with: .color(.white.opacity(0.92)),
                style: StrokeStyle(lineWidth: trackWidth, lineCap: .round)
            )

            let kp = geometry.knobPoint(progress: effectiveProgress)
            let knobR = isScrubbingArc ? trackWidth * 2.15 : trackWidth * 1.55
            let knobRect = CGRect(x: kp.x - knobR, y: kp.y - knobR, width: knobR * 2, height: knobR * 2)
            ctx.fill(
                Path(ellipseIn: knobRect.insetBy(dx: -2, dy: -2)),
                with: .color(.black.opacity(0.45))
            )
            ctx.fill(Path(ellipseIn: knobRect), with: .color(.white))
        }
    }
}

// MARK: - One-Shot Static Chassis & Cone Rasterization Canvases (Cached in SpeakerTextureCache)

private struct SpeakerStaticChassisCanvas: View {
    let geometry: SpeakerDriverGeometry
    let palette: SpeakerVisualPalette

    var body: some View {
        Canvas { ctx, _ in
            let c = CGPoint(x: geometry.center.x, y: geometry.center.y)
            let r = CGFloat(geometry.radius)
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
            ctx.stroke(
                Path(ellipseIn: outerRect.insetBy(dx: 0.75, dy: 0.75)),
                with: .linearGradient(
                    Gradient(colors: [.white.opacity(0.24), .clear, .black.opacity(0.45)]),
                    startPoint: CGPoint(x: c.x - r, y: c.y - r),
                    endPoint: CGPoint(x: c.x + r, y: c.y + r)
                ),
                lineWidth: 1.4
            )

            // 2. 8 perimeter recessed socket screws
            let screwDist = geometry.screwRadius
            let screwR = max(2.2, r * 0.024)
            for baseDeg in SpeakerDriverGeometry.screwAngles {
                let deg = baseDeg + geometry.screwTurn
                let sp = geometry.point(atAngle: deg, distance: screwDist)
                let pt = CGPoint(x: sp.x, y: sp.y)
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
                let hexR = screwR * 0.45
                ctx.fill(
                    Path(ellipseIn: CGRect(x: pt.x - hexR, y: pt.y - hexR, width: hexR * 2, height: hexR * 2)),
                    with: .color(.black.opacity(0.68))
                )
            }

            // 3. Gasket ring & rolled rubber surround
            let gasketR = CGFloat(geometry.gasketRadius)
            let gasketRect = CGRect(x: c.x - gasketR, y: c.y - gasketR, width: gasketR * 2, height: gasketR * 2)
            ctx.fill(Path(ellipseIn: gasketRect), with: .color(Color(white: 0.07)))

            let surroundR = CGFloat(geometry.surroundOuterRadius)
            let surroundRect = CGRect(x: c.x - surroundR, y: c.y - surroundR, width: surroundR * 2, height: surroundR * 2)
            ctx.fill(
                Path(ellipseIn: surroundRect),
                with: .radialGradient(
                    Gradient(stops: [
                        .init(color: palette.surround.opacity(0.92), location: 0.72),
                        .init(color: Color.white.opacity(0.14), location: 0.84),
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
                // Subtle concentric pulp ribbing
                for idx in 1...10 {
                    let frac = 0.38 + (Double(idx) / 10.0) * 0.58
                    let rr = coneR * CGFloat(frac)
                    let ringRect = CGRect(x: c.x - rr, y: c.y - rr, width: rr * 2, height: rr * 2)
                    ctx.stroke(
                        Path(ellipseIn: ringRect),
                        with: .color(idx % 2 == 0 ? .white.opacity(0.045) : .black.opacity(0.08)),
                        lineWidth: max(0.6, driverRadius * 0.004)
                    )
                }
            case .woven:
                // Cross-hatched Kevlar / carbon weave clipped directly to cone (zero offscreen drawLayer)
                var clipped = ctx
                clipped.clip(to: Path(ellipseIn: coneRect))
                let step = max(6.0, coneR * 0.085)
                var path = Path()
                var x = c.x - coneR * 1.45
                while x <= c.x + coneR {
                    path.move(to: CGPoint(x: x, y: c.y - coneR))
                    path.addLine(to: CGPoint(x: x + coneR * 0.45, y: c.y + coneR))
                    path.move(to: CGPoint(x: x + coneR * 0.45, y: c.y - coneR))
                    path.addLine(to: CGPoint(x: x, y: c.y + coneR))
                    x += step
                }
                clipped.stroke(path, with: .color(.white.opacity(0.065)), lineWidth: 0.85)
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
