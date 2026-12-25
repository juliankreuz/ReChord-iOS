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
import ReChordLibrary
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
    func woundTapeImage(pixelSide: Int = 512) -> CGImage? {
        let side = max(128, min(1024, pixelSide))
        let key = CacheKey(pixelSide: side)
        if let cached = entries[key] {
            if let idx = order.firstIndex(of: key) {
                order.remove(at: idx)
            }
            order.append(key)
            return cached
        }
        guard let rendered = Self.renderWoundTape(pixelSide: side) else { return nil }
        entries[key] = rendered
        order.append(key)
        while order.count > maxEntries {
            let evicted = order.removeFirst()
            entries.removeValue(forKey: evicted)
        }
        return rendered
    }

    private static func renderWoundTape(pixelSide: Int) -> CGImage? {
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

        // Warm dark brown-black oxide palette matching Android ReelColors (tapeEdge, tapeMid, tapeLight)
        let edgeR: CGFloat = 0.08, edgeG: CGFloat = 0.05, edgeB: CGFloat = 0.04
        let midR: CGFloat = 0.14, midG: CGFloat = 0.09, midB: CGFloat = 0.07
        let lightR: CGFloat = 0.25, lightG: CGFloat = 0.17, lightB: CGFloat = 0.12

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
private final class TapeSpinDriver {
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

public struct TapeDeckSkinView: View {
    public let song: Song?
    public let isPlaying: Bool
    public let isBuffering: Bool
    public let finish: TapeDeckFinish
    public let customColorHex: String?
    public let reduceAnimation: Bool
    public let wholeReels: Bool
    public let reelsLevel: Bool
    public let landscape: Bool
    public let maxBottom: CGFloat?
    public let tintSample: ArtworkTintSample?
    public let clock: PlaybackClock?
    public let hapticEnabled: Bool
    public let previewOnly: Bool
    public let onSeek: ((Double) -> Void)?
    public let onScrubChanged: ((Bool) -> Void)?
    public let onSkipNext: (() -> Void)?
    public let onSkipPrevious: (() -> Void)?

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.nowPlayingSheetGestureState) private var sheetGestureState
    @GestureState private var isReelDragActive = false
    @State private var scrubGestureToken = UUID()
    @State private var spinDriver = TapeSpinDriver()
    @State private var isCoasting = false
    @State private var scrubSession: TapeReelScrubSession? = nil
    @State private var gestureClaimedForScrub: Bool? = nil
    @State private var swipeState = TrackSwipeState()
    @State private var reloadScale: CGFloat = 1.0
    @State private var lastObservedSongId: String? = nil

    private var effectiveReduceAnimation: Bool {
        reduceAnimation || systemReduceMotion
    }

    public init(
        song: Song?,
        isPlaying: Bool,
        isBuffering: Bool = false,
        finish: TapeDeckFinish,
        customColorHex: String? = nil,
        reduceAnimation: Bool,
        wholeReels: Bool = false,
        reelsLevel: Bool = false,
        landscape: Bool = false,
        maxBottom: CGFloat? = nil,
        tintSample: ArtworkTintSample? = nil,
        clock: PlaybackClock? = nil,
        hapticEnabled: Bool = true,
        previewOnly: Bool = false,
        onSeek: ((Double) -> Void)? = nil,
        onScrubChanged: ((Bool) -> Void)? = nil,
        onSkipNext: (() -> Void)? = nil,
        onSkipPrevious: (() -> Void)? = nil
    ) {
        self.song = song
        self.isPlaying = isPlaying
        self.isBuffering = isBuffering
        self.finish = finish
        self.customColorHex = customColorHex
        self.reduceAnimation = reduceAnimation
        self.wholeReels = wholeReels
        self.reelsLevel = reelsLevel
        self.landscape = landscape
        self.maxBottom = maxBottom
        self.tintSample = tintSample
        self.clock = clock
        self.hapticEnabled = hapticEnabled
        self.previewOnly = previewOnly
        self.onSeek = onSeek
        self.onScrubChanged = onScrubChanged
        self.onSkipNext = onSkipNext
        self.onSkipPrevious = onSkipPrevious
    }

    private var deckActivelyPlaying: Bool {
        isPlaying && !isBuffering
    }

    private var isScrubbing: Bool { scrubSession != nil }

    private var effectiveProgress: Double {
        if let session = scrubSession { return session.currentProgress }
        return clock?.progress ?? 0.34
    }

    private var durationSeconds: Double {
        clock?.duration ?? song?.durationSeconds ?? 0
    }

    private var palette: TapeDeckFinishPalette {
        TapeDeckFinishPalette.resolve(finish: finish, customColorHex: customColorHex)
    }

    public var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let layoutMode = TapeReelLayoutMode.resolve(
                landscape: landscape,
                wholeReels: wholeReels,
                reelsLevel: reelsLevel
            )
            let geometry = TapeReelsGeometry(
                stageSize: SkinSize(width: Double(size.width), height: Double(size.height)),
                layout: layoutMode,
                maxBottom: maxBottom.map { Double($0) }
            )
            let woundTexture = TapeDeckTextureCache.shared.woundTapeImage(pixelSide: 512)
            let pauseTimeline = previewOnly || scenePhase != .active || effectiveReduceAnimation || (!deckActivelyPlaying && !isCoasting && !isScrubbing)

            ZStack(alignment: .topLeading) {
                TimelineView(.animation(paused: pauseTimeline)) { timeline in
                    let state = spinDriver.advance(
                        now: timeline.date.timeIntervalSinceReferenceDate,
                        isPlaying: deckActivelyPlaying && !swipeState.isSwiping,
                        isScrubbing: isScrubbing,
                        progress: effectiveProgress,
                        geometry: geometry,
                        reduceAnimation: effectiveReduceAnimation
                    )
                    let _ = notifyCoastSettledIfNeeded()

                    let supplyCenter = CGPoint(x: geometry.supply.x, y: geometry.supply.y)
                    let hubDiameter = max(24, CGFloat(geometry.hubRadius * 2.0))

                    ZStack(alignment: .topLeading) {
                        // Lower Deck Layers (1–4): Chassis, fixed transport hardware (beneath reels & tape),
                        // rotating spiral oxide packs, continuous rolling tape ribbon, and metallic flanges.
                        // Matches Android TapeDeck.kt Z-order: drawDeck -> drawReelBase -> drawTape -> drawReelFront.
                        Canvas { ctx, canvasSize in
                            // Z-Layer 1: Subtle deck chassis plate markings & spindle wells
                            drawChassisDetails(ctx: &ctx, size: canvasSize, geometry: geometry)

                            // Z-Layer 1.5: Fixed transport hardware (head + foam pad + shield, optical sensor fork,
                            // steel rollers, portrait guide, and landscape capstan + rubber pinch roller)
                            drawTransportHardware(
                                ctx: &ctx,
                                geometry: geometry,
                                travelRadii: state.tapeTravelRadii,
                                tapePresent: song != nil
                            )

                            // Z-Layer 2: Baked soft drop shadows, dark backplates, and rotating 28-turn Archimedean oxide tape packs
                            drawReelPack(
                                ctx: &ctx,
                                center: supplyCenter,
                                radius: CGFloat(geometry.radius),
                                hubRadius: CGFloat(geometry.hubRadius),
                                packRadius: CGFloat(geometry.packRadius(fraction: 1.0 - effectiveProgress)),
                                angleDeg: state.supplyAngleDeg,
                                mirrorForTakeUp: false,
                                woundTexture: woundTexture
                            )
                            drawReelPack(
                                ctx: &ctx,
                                center: CGPoint(x: geometry.takeUp.x, y: geometry.takeUp.y),
                                radius: CGFloat(geometry.radius),
                                hubRadius: CGFloat(geometry.hubRadius),
                                packRadius: CGFloat(geometry.packRadius(fraction: effectiveProgress)),
                                angleDeg: state.takeUpAngleDeg,
                                mirrorForTakeUp: true,
                                woundTexture: woundTexture
                            )

                            // Z-Layer 3: Continuous wrapped magnetic tape ribbon with rolling specular glints
                            drawTapeRibbon(
                                ctx: &ctx,
                                geometry: geometry,
                                progress: effectiveProgress,
                                travelRadii: state.tapeTravelRadii
                            )

                            // Z-Layer 4: Front machined 3-spoke NAB metallic flanges + hub clamps ON TOP of tape ribbon
                            drawReelFlange(
                                ctx: &ctx,
                                center: supplyCenter,
                                radius: CGFloat(geometry.radius),
                                hubRadius: CGFloat(geometry.hubRadius),
                                angleDeg: state.supplyAngleDeg,
                                palette: palette
                            )
                            drawReelFlange(
                                ctx: &ctx,
                                center: CGPoint(x: geometry.takeUp.x, y: geometry.takeUp.y),
                                radius: CGFloat(geometry.radius),
                                hubRadius: CGFloat(geometry.hubRadius),
                                angleDeg: state.takeUpAngleDeg,
                                palette: palette
                            )
                        }

                        // Z-Layer 4.5: Spinning circular album art hub on the Supply Reel (Android TapeDeck.kt parity!)
                        if song != nil {
                            SongArtworkView(
                                song: song,
                                size: hubDiameter,
                                cornerRadius: hubDiameter * 0.5,
                                placeholderSymbol: "music.note",
                                showsPlaceholderSymbol: false,
                                placeholderColor: tintSample?.primary ?? Color(white: 0.14),
                                showBorder: false,
                                preservePreviousDuringLoad: true,
                                preferredPixelSize: 512
                            )
                            .frame(width: hubDiameter, height: hubDiameter)
                            .clipShape(Circle())
                            .rotationEffect(.degrees(state.supplyAngleDeg))
                            .position(supplyCenter)
                            .allowsHitTesting(false)

                            // Z-Layer 5: Supply hub glossy bezel + rotating 3-prong spindle lock
                            Canvas { ctx, _ in
                                drawSupplyArtworkHubOverlay(
                                    ctx: &ctx,
                                    center: supplyCenter,
                                    hubRadius: CGFloat(geometry.hubRadius),
                                    angleDeg: state.supplyAngleDeg
                                )
                            }
                            .allowsHitTesting(false)
                        }
                    }
                    .scaleEffect(reloadScale)
                    .offset(x: swipeState.offsetX * 0.45)
                }

                // Floating scrub time pill while rotating a reel
                if let session = scrubSession, durationSeconds > 0 {
                    let scrubbedSec = session.currentProgress * durationSeconds
                    Text(formatTime(scrubbedSec))
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.black.opacity(0.76), in: Capsule())
                        .overlay(Capsule().strokeBorder(.white.opacity(0.20), lineWidth: 0.75))
                        .position(
                            x: max(50, min(size.width - 50, CGFloat(session.reelCenter.x))),
                            y: max(28, CGFloat(session.reelCenter.y) - CGFloat(geometry.radius) * 0.55)
                        )
                        .transition(.opacity.combined(with: .scale(scale: 0.92)))
                        .allowsHitTesting(false)
                }

                if !previewOnly, let onSeek {
                    TapeAccessibilityScrubOverlay(
                        clock: clock,
                        fallbackDuration: song?.durationSeconds ?? 0,
                        onSeek: onSeek
                    )
                }
            }
            .contentShape(Rectangle())
            // Rotational multi-revolution ReelScrubState with SWIPE_SLOPE = 1.3 arbitration!
            // Uses simultaneousGesture so downward pulls reach the Now Playing sheet cleanly.
            .simultaneousGesture(
                DragGesture(minimumDistance: 6, coordinateSpace: .local)
                    .updating($isReelDragActive) { _, state, _ in
                        state = true
                    }
                    .onChanged { value in
                        guard !previewOnly, onSeek != nil else { return }
                        if sheetGestureState?.isSheetDragging == true {
                            if scrubSession != nil || gestureClaimedForScrub != nil {
                                gestureClaimedForScrub = nil
                                scrubSession = nil
                                sheetGestureState?.setChildGestureActive(false, token: scrubGestureToken)
                                onScrubChanged?(false)
                            }
                            return
                        }
                        let startPt = SkinPoint(x: Double(value.startLocation.x), y: Double(value.startLocation.y))
                        let locPt = SkinPoint(x: Double(value.location.x), y: Double(value.location.y))

                        if gestureClaimedForScrub == nil {
                            if let (reel, center) = TapeReelScrubSession.reelAt(point: startPt, geometry: geometry) {
                                let delta = SkinPoint(
                                    x: Double(value.translation.width),
                                    y: Double(value.translation.height)
                                )
                                // Decide at 6pt (strictly before parent sheet's 10pt body slop)
                                guard delta.length >= 6.0 else { return }
                                let claims = TapeReelScrubSession.turnsReel(
                                    delta: delta,
                                    touchPoint: startPt,
                                    reelCenter: center
                                )
                                gestureClaimedForScrub = claims
                                if claims {
                                    scrubSession = TapeReelScrubSession(
                                        reel: reel,
                                        reelCenter: center,
                                        touchPoint: locPt,
                                        startProgress: effectiveProgress
                                    )
                                    sheetGestureState?.setChildGestureActive(true, token: scrubGestureToken)
                                    onScrubChanged?(true)
                                    spinDriver.markMotionStarted()
                                    ReChordHaptics.tap(enabled: hapticEnabled)
                                }
                            } else {
                                gestureClaimedForScrub = false
                            }
                        }

                        guard gestureClaimedForScrub == true, var session = scrubSession else { return }
                        let result = session.update(touchPoint: locPt)
                        scrubSession = session
                        spinDriver.physics.applyScrubDelta(
                            radians: result.deltaRadians,
                            progress: result.progress,
                            geometry: geometry
                        )
                    }
                    .onEnded { _ in
                        let wasClaimed = (gestureClaimedForScrub == true)
                        let finishedSession = scrubSession
                        gestureClaimedForScrub = nil
                        scrubSession = nil
                        sheetGestureState?.setChildGestureActive(false, token: scrubGestureToken)
                        guard wasClaimed, let session = finishedSession else { return }
                        onScrubChanged?(false)
                        if durationSeconds > 0 {
                            onSeek?(session.currentProgress * durationSeconds)
                        }
                    }
            )
            .onChange(of: isReelDragActive) { _, active in
                if !active {
                    let wasScrubbing = (scrubSession != nil)
                    gestureClaimedForScrub = nil
                    scrubSession = nil
                    sheetGestureState?.setChildGestureActive(false, token: scrubGestureToken)
                    if wasScrubbing {
                        onScrubChanged?(false)
                    }
                }
            }
            .onDisappear {
                sheetGestureState?.setChildGestureActive(false, token: scrubGestureToken)
            }
            // Horizontal AlternateTrackSwipe works smoothly across the deck when not turning a reel!
            .alternateTrackSwipe(
                enabled: !previewOnly && !isScrubbing && (onSkipNext != nil || onSkipPrevious != nil),
                reduceMotion: effectiveReduceAnimation,
                hapticEnabled: hapticEnabled,
                state: $swipeState,
                onSkipNext: { onSkipNext?() },
                onSkipPrevious: { onSkipPrevious?() }
            )
        }
        .onAppear {
            if lastObservedSongId == nil {
                lastObservedSongId = song?.id
            }
            if deckActivelyPlaying && !effectiveReduceAnimation {
                spinDriver.markMotionStarted()
                isCoasting = true
            }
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
        .task(id: song?.id) {
            let previousId = lastObservedSongId
            let currentId = song?.id
            lastObservedSongId = currentId

            let wasScrubbing = (scrubSession != nil)
            swipeState = TrackSwipeState()
            scrubSession = nil
            gestureClaimedForScrub = nil
            sheetGestureState?.setChildGestureActive(false, token: scrubGestureToken)
            if wasScrubbing { onScrubChanged?(false) }
            guard !previewOnly,
                  !effectiveReduceAnimation,
                  let previousId,
                  let currentId,
                  previousId != currentId else {
                reloadScale = 1.0
                return
            }
            withAnimation(.easeOut(duration: 0.14)) { reloadScale = 0.965 }
            try? await Task.sleep(for: .milliseconds(130))
            if Task.isCancelled {
                reloadScale = 1.0
                return
            }
            withAnimation(.spring(response: 0.34, dampingFraction: 0.72)) { reloadScale = 1.0 }
        }
    }

    private struct TapeAccessibilityScrubOverlay: View {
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

    private func notifyCoastSettledIfNeeded() {
        if spinDriver.consumeSettleNotificationIfNeeded(
            isPlaying: deckActivelyPlaying && !swipeState.isSwiping,
            isScrubbing: isScrubbing
        ) {
            Task { @MainActor in
                isCoasting = false
            }
        }
    }

    // MARK: - Z-Layer 1: Deck Chassis Details

    private func drawChassisDetails(
        ctx: inout GraphicsContext,
        size: CGSize,
        geometry: TapeReelsGeometry
    ) {
        // Subtle recessed spindle well halos beneath each reel
        for center in [geometry.supply, geometry.takeUp] {
            let wellR = CGFloat(geometry.radius * 1.03)
            let rect = CGRect(
                x: CGFloat(center.x) - wellR,
                y: CGFloat(center.y) - wellR,
                width: wellR * 2,
                height: wellR * 2
            )
            ctx.stroke(Path(ellipseIn: rect), with: .color(.white.opacity(0.05)), lineWidth: 1.0)
        }
    }

    // MARK: - Z-Layer 2: Machined 3-Spoke NAB Reel + Rotating Spiral Oxide Tape Pack

    private func drawReelPack(
        ctx: inout GraphicsContext,
        center: CGPoint,
        radius: CGFloat,
        hubRadius: CGFloat,
        packRadius: CGFloat,
        angleDeg: Double,
        mirrorForTakeUp: Bool,
        woundTexture: CGImage?
    ) {
        guard radius > 1, packRadius > 0.5 else { return }
        let outerRect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        let outerPath = Path(ellipseIn: outerRect)

        // Baked radial drop shadow under flange (zero per-frame Gaussian blur pass!)
        let shadowR = radius * 1.12
        let shadowCenter = CGPoint(x: center.x + 2, y: center.y + radius * 0.05 + 4)
        let shadowRect = CGRect(
            x: shadowCenter.x - shadowR,
            y: shadowCenter.y - shadowR,
            width: shadowR * 2,
            height: shadowR * 2
        )
        ctx.fill(
            Path(ellipseIn: shadowRect),
            with: .radialGradient(
                Gradient(stops: [
                    .init(color: .black.opacity(0.46), location: 0.72),
                    .init(color: .black.opacity(0.22), location: 0.87),
                    .init(color: .clear, location: 1.0),
                ]),
                center: shadowCenter,
                startRadius: 0,
                endRadius: shadowR
            )
        )

        // Back flange plate (visible through the 3 radial cutouts)
        ctx.fill(outerPath, with: .color(Color(white: 0.05)))

        // Soft shadow cast by the thick tape pack onto the back flange
        let rim = max(1.0, radius * 0.012)
        let packShadowR = packRadius + rim * 2.0
        ctx.fill(
            Path(ellipseIn: CGRect(
                x: center.x - packShadowR,
                y: center.y + rim - packShadowR,
                width: packShadowR * 2,
                height: packShadowR * 2
            )),
            with: .color(.black.opacity(0.55))
        )

        let packRect = CGRect(
            x: center.x - packRadius,
            y: center.y - packRadius,
            width: packRadius * 2,
            height: packRadius * 2
        )
        let packPath = Path(ellipseIn: packRect)

        // Pre-rasterized 28-turn Archimedean spiral oxide texture rotated with the reel
        if let woundTexture {
            var rotated = ctx
            rotated.clip(to: packPath)
            rotated.translateBy(x: center.x, y: center.y)
            rotated.rotate(by: .degrees(angleDeg))
            if mirrorForTakeUp {
                rotated.scaleBy(x: 1.0, y: -1.0)
            }
            let drawRect = CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2)
            rotated.draw(Image(decorative: woundTexture, scale: 1.0), in: drawRect)
        } else {
            ctx.fill(
                packPath,
                with: .radialGradient(
                    Gradient(colors: [
                        Color(red: 0.16, green: 0.10, blue: 0.08),
                        Color(red: 0.09, green: 0.06, blue: 0.05),
                        Color(red: 0.14, green: 0.09, blue: 0.07),
                    ]),
                    center: center,
                    startRadius: hubRadius,
                    endRadius: max(hubRadius + 1, packRadius)
                )
            )
        }

        // Stationary overhead sheen across the rotating oxide pack (light stays fixed in space)
        ctx.fill(
            packPath,
            with: .conicGradient(
                Gradient(stops: [
                    .init(color: .clear, location: 0.00),
                    .init(color: Color(red: 1.0, green: 0.90, blue: 0.78, opacity: 0.16), location: 0.12),
                    .init(color: .clear, location: 0.25),
                    .init(color: .clear, location: 0.50),
                    .init(color: Color(red: 1.0, green: 0.90, blue: 0.78, opacity: 0.11), location: 0.62),
                    .init(color: .clear, location: 0.75),
                    .init(color: .clear, location: 1.00),
                ]),
                center: center,
                angle: .degrees(-35)
            )
        )

        // Outermost wound turn rim matching the loose magnetic tape ribbon's color & thickness
        let tapeWidth = max(1.8, radius * CGFloat(TapeReelsGeometry.tapeThicknessFraction))
        let rimR = max(0.5, packRadius - tapeWidth * 0.5)
        let rimRect = CGRect(x: center.x - rimR, y: center.y - rimR, width: rimR * 2, height: rimR * 2)
        ctx.stroke(Path(ellipseIn: rimRect), with: .color(.black.opacity(0.45)), lineWidth: tapeWidth * 1.45)
        ctx.stroke(Path(ellipseIn: rimRect), with: .color(Color(red: 0.25, green: 0.17, blue: 0.12)), lineWidth: tapeWidth)
    }

    private func drawReelFlange(
        ctx: inout GraphicsContext,
        center: CGPoint,
        radius: CGFloat,
        hubRadius: CGFloat,
        angleDeg: Double,
        palette: TapeDeckFinishPalette
    ) {
        let outerRect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        let outerPath = Path(ellipseIn: outerRect)

        // Front machined aluminum flange with 3 classic NAB trapezoid window cutouts (even-odd fill!)
        let angleRad = angleDeg * .pi / 180.0
        var flangePath = Path()
        flangePath.addEllipse(in: outerRect)

        let innerCutR = hubRadius * 1.18
        let outerCutR = radius * 0.86
        let halfSpan = 0.42 // radians per window (~48° wide cutout)
        for spoke in 0..<3 {
            let midAngle = angleRad + Double(spoke) * (2.0 * .pi / 3.0)
            let a0 = midAngle - halfSpan
            let a1 = midAngle + halfSpan
            var window = Path()
            window.addArc(
                center: center,
                radius: outerCutR,
                startAngle: .radians(a0),
                endAngle: .radians(a1),
                clockwise: false
            )
            window.addArc(
                center: center,
                radius: innerCutR,
                startAngle: .radians(a1 - 0.06),
                endAngle: .radians(a0 + 0.06),
                clockwise: true
            )
            window.closeSubpath()
            flangePath.addPath(window)
        }

        // Brushed metallic fill with anisotropic sheen
        ctx.fill(
            flangePath,
            with: .conicGradient(
                Gradient(stops: [
                    .init(color: palette.base, location: 0.0),
                    .init(color: palette.highlight, location: 0.14),
                    .init(color: palette.shadow, location: 0.34),
                    .init(color: palette.base, location: 0.50),
                    .init(color: palette.highlight, location: 0.64),
                    .init(color: palette.shadow, location: 0.84),
                    .init(color: palette.base, location: 1.0),
                ]),
                center: center,
                angle: .degrees(-30)
            ),
            style: FillStyle(eoFill: true)
        )

        // Machined outer bezel & cutout edge highlights
        ctx.stroke(outerPath, with: .color(.white.opacity(0.26)), lineWidth: 1.2)
        let innerBezelRect = CGRect(
            x: center.x - radius,
            y: center.y - radius,
            width: radius * 2,
            height: radius * 2
        ).insetBy(dx: 2.0, dy: 2.0)
        ctx.stroke(Path(ellipseIn: innerBezelRect), with: .color(.black.opacity(0.28)), lineWidth: 0.8)

        // NAB precision hub clamp & 3 locking bolts rotating with the reel
        let hubRect = CGRect(x: center.x - hubRadius, y: center.y - hubRadius, width: hubRadius * 2, height: hubRadius * 2)
        ctx.fill(
            Path(ellipseIn: hubRect),
            with: .radialGradient(
                Gradient(colors: [palette.hubHighlight, palette.hubBase, Color(white: 0.10)]),
                center: CGPoint(x: center.x - hubRadius * 0.2, y: center.y - hubRadius * 0.2),
                startRadius: 2,
                endRadius: hubRadius
            )
        )
        ctx.stroke(Path(ellipseIn: hubRect), with: .color(.white.opacity(0.24)), lineWidth: 1.0)

        let boltOrbit = hubRadius * 0.62
        let boltR = max(2.2, hubRadius * 0.11)
        for b in 0..<3 {
            let ba = angleRad + Double(b) * (2.0 * .pi / 3.0) + (.pi / 3.0)
            let bx = center.x + cos(ba) * boltOrbit
            let by = center.y + sin(ba) * boltOrbit
            let bRect = CGRect(x: bx - boltR, y: by - boltR, width: boltR * 2, height: boltR * 2)
            ctx.fill(Path(ellipseIn: bRect), with: .color(Color(white: 0.16)))
            ctx.stroke(Path(ellipseIn: bRect), with: .color(.white.opacity(0.38)), lineWidth: 0.7)
        }

        // Center trident spindle hole
        let spindleR = max(4.0, hubRadius * 0.24)
        let spRect = CGRect(x: center.x - spindleR, y: center.y - spindleR, width: spindleR * 2, height: spindleR * 2)
        ctx.fill(Path(ellipseIn: spRect), with: .color(Color(white: 0.05)))
        ctx.stroke(Path(ellipseIn: spRect), with: .color(.white.opacity(0.32)), lineWidth: 1.0)
    }

    /// Draws the glossy metallic bezel and rotating 3-prong NAB spindle lock over the supply reel album art
    /// so the cover sits physically recessed inside the reel hub (Android `TapeDeck.kt` parity).
    private func drawSupplyArtworkHubOverlay(
        ctx: inout GraphicsContext,
        center: CGPoint,
        hubRadius: CGFloat,
        angleDeg: Double
    ) {
        let angleRad = angleDeg * .pi / 180.0
        let hubRect = CGRect(x: center.x - hubRadius, y: center.y - hubRadius, width: hubRadius * 2, height: hubRadius * 2)

        // Subtle overhead specular wash over hub artwork
        ctx.fill(
            Path(ellipseIn: hubRect),
            with: .radialGradient(
                Gradient(stops: [
                    .init(color: .white.opacity(0.14), location: 0.0),
                    .init(color: .clear, location: 0.52),
                    .init(color: .black.opacity(0.28), location: 1.0),
                ]),
                center: CGPoint(x: center.x - hubRadius * 0.24, y: center.y - hubRadius * 0.24),
                startRadius: 1,
                endRadius: hubRadius
            )
        )

        // Crisp machined outer bezel ring around artwork label
        ctx.stroke(Path(ellipseIn: hubRect), with: .color(.black.opacity(0.42)), lineWidth: 2.0)
        ctx.stroke(Path(ellipseIn: hubRect.insetBy(dx: 0.9, dy: 0.9)), with: .color(.white.opacity(0.34)), lineWidth: 0.9)

        // Rotating 3-prong NAB metal spindle in the center (matches Android TapeDeck.kt)
        let spindleR = max(5.0, hubRadius * 0.23)
        let prongLength = spindleR * 1.42
        let prongWidth = max(2.2, spindleR * 0.34)
        for p in 0..<3 {
            let a = angleRad + Double(p) * (2.0 * .pi / 3.0)
            var prong = Path(roundedRect: CGRect(x: 0, y: -prongWidth * 0.5, width: prongLength, height: prongWidth), cornerRadius: prongWidth * 0.4)
            let t = CGAffineTransform(translationX: center.x, y: center.y).rotated(by: a)
            prong = prong.applying(t)
            ctx.fill(prong, with: .color(Color(white: 0.78)))
            ctx.stroke(prong, with: .color(.black.opacity(0.45)), lineWidth: 0.6)
        }

        let spRect = CGRect(x: center.x - spindleR, y: center.y - spindleR, width: spindleR * 2, height: spindleR * 2)
        ctx.fill(
            Path(ellipseIn: spRect),
            with: .radialGradient(
                Gradient(colors: [Color(white: 0.86), Color(white: 0.38), Color(white: 0.14)]),
                center: CGPoint(x: center.x - spindleR * 0.25, y: center.y - spindleR * 0.25),
                startRadius: 0.5,
                endRadius: spindleR
            )
        )
        ctx.stroke(Path(ellipseIn: spRect), with: .color(.black.opacity(0.55)), lineWidth: 0.9)

        let innerHoleR = max(2.2, spindleR * 0.42)
        let innerRect = CGRect(x: center.x - innerHoleR, y: center.y - innerHoleR, width: innerHoleR * 2, height: innerHoleR * 2)
        ctx.fill(Path(ellipseIn: innerRect), with: .color(Color(white: 0.06)))
    }

    // MARK: - Z-Layer 3: Continuous Wrapped Magnetic Tape Ribbon with Rolling Specular Glints

    private func drawTapeRibbon(
        ctx: inout GraphicsContext,
        geometry: TapeReelsGeometry,
        progress: Double,
        travelRadii: Double
    ) {
        guard let spec = geometry.continuousTapePath(progress: progress) else { return }

        var tapePath = Path()
        // 1. Supply reel wrap: 359° CCW ending right at the supply exit tangent point.
        // In SwiftUI Y-down screen coordinates, `clockwise: true` decreases angle (visual CCW).
        tapePath.addArc(
            center: CGPoint(x: spec.supplyCenter.x, y: spec.supplyCenter.y),
            radius: CGFloat(spec.supplyTurnRadius),
            startAngle: .degrees(spec.supplyWrapStartDeg),
            endAngle: .degrees(spec.supplyWrapStartDeg + spec.supplyWrapSweepDeg),
            clockwise: spec.supplyWrapSweepDeg < 0
        )

        // 2. Guide rollers & capstan pass-through steps along the transport path
        for step in spec.steps {
            switch step {
            case .passThrough(let pt):
                tapePath.addLine(to: CGPoint(x: pt.x, y: pt.y))
            case .rollerArc(let center, let radius, _, _, let startAngleDeg, let sweepAngleDeg):
                tapePath.addArc(
                    center: CGPoint(x: center.x, y: center.y),
                    radius: CGFloat(radius),
                    startAngle: .degrees(startAngleDeg),
                    endAngle: .degrees(startAngleDeg + sweepAngleDeg),
                    clockwise: sweepAngleDeg < 0
                )
            }
        }

        // 3. Take-up reel wrap: 359° CCW starting right at the take-up entry tangent point
        tapePath.addArc(
            center: CGPoint(x: spec.takeUpCenter.x, y: spec.takeUpCenter.y),
            radius: CGFloat(spec.takeUpTurnRadius),
            startAngle: .degrees(spec.takeUpWrapStartDeg),
            endAngle: .degrees(spec.takeUpWrapStartDeg + spec.takeUpWrapSweepDeg),
            clockwise: spec.takeUpWrapSweepDeg < 0
        )

        let tapeWidth = max(2.2, CGFloat(geometry.radius * TapeReelsGeometry.tapeThicknessFraction))
        let baseStyle = StrokeStyle(lineWidth: tapeWidth, lineCap: .round, lineJoin: .round)
        let shadowStyle = StrokeStyle(lineWidth: tapeWidth * 1.45, lineCap: .round, lineJoin: .round)

        // Subtle shadow behind continuous ribbon
        ctx.stroke(
            tapePath.offsetBy(dx: 0, dy: 1.5),
            with: .color(.black.opacity(0.45)),
            style: shadowStyle
        )
        // Warm dark brown-black magnetic oxide ribbon (matches outermost wound turn)
        ctx.stroke(
            tapePath,
            with: .color(Color(red: 0.25, green: 0.17, blue: 0.12)),
            style: baseStyle
        )

        // Moving warm specular glints along the rolling tape (Android TapeDeck.kt parity:
        // #66FFE2C4, glint = 0.22r, gap = 0.33r, 64 quantized dash phase slots driven by travelRadii)
        let glint = CGFloat(geometry.radius * 0.22)
        let gap = CGFloat(geometry.radius * 0.33)
        let period = glint + gap
        if period.isFinite && period > 0.5 && glint >= 1.0 && gap >= 1.0 && travelRadii.isFinite {
            let rawPhase = (-CGFloat(travelRadii) * CGFloat(geometry.radius))
                .truncatingRemainder(dividingBy: period)
            let wrappedPhase = rawPhase < 0 ? rawPhase + period : rawPhase
            let quantizedSlot = ReChordSafeMath.safeInt(Double((wrappedPhase / period) * 64.0), min: 0, max: 63, default: 0) & 63
            let quantizedPhase = (CGFloat(quantizedSlot) / 64.0) * period
            let glintStyle = StrokeStyle(
                lineWidth: max(1.0, tapeWidth * 0.42),
                lineCap: .round,
                lineJoin: .round,
                dash: [glint, gap],
                dashPhase: quantizedPhase
            )
            ctx.stroke(
                tapePath,
                with: .color(Color(red: 1.0, green: 226.0 / 255.0, blue: 196.0 / 255.0, opacity: 0.40)),
                style: glintStyle
            )
        }
    }

    // MARK: - Z-Layer 1.5: Fixed Deck Transport Hardware (Android TapeDeck.kt drawDeck parity)

    private static let deckMetalLight = Color(red: 0xE9 / 255.0, green: 0xEB / 255.0, blue: 0xEF / 255.0)
    private static let deckMetalMid = Color(red: 0xA9 / 255.0, green: 0xAE / 255.0, blue: 0xB6 / 255.0)
    private static let deckMetalDark = Color(red: 0x5E / 255.0, green: 0x63 / 255.0, blue: 0x6B / 255.0)

    /// Executes `draw` with the tape run aligned left-to-right through `(0, 0)` at `along` in `[0, 1]`,
    /// with `+y` pointing toward the foam pressure-pad side (`runNormalSign`) and `-y` toward the head can.
    private func onRun(
        ctx: GraphicsContext,
        geometry: TapeReelsGeometry,
        along: Double,
        draw: (inout GraphicsContext) -> Void
    ) {
        let at = geometry.runStart + (geometry.runEnd - geometry.runStart) * along
        let runAngle = atan2(geometry.runEnd.y - geometry.runStart.y, geometry.runEnd.x - geometry.runStart.x)
        var localCtx = ctx
        localCtx.translateBy(x: CGFloat(at.x), y: CGFloat(at.y))
        localCtx.rotate(by: .radians(runAngle))
        localCtx.scaleBy(x: 1, y: CGFloat(geometry.runNormalSign))
        draw(&localCtx)
    }

    private func drawTransportHardware(
        ctx: inout GraphicsContext,
        geometry: TapeReelsGeometry,
        travelRadii: Double,
        tapePresent: Bool
    ) {
        guard geometry.radius > 1.0 else { return }

        func turnedRad(_ r: Double) -> Double {
            travelRadii * geometry.radius / max(0.5, r)
        }

        let partUnit = CGFloat(geometry.partUnit)

        // 1. Magnetic read/write head, porous felt foam pad, bronze leaf spring & magnetic shield
        onRun(ctx: ctx, geometry: geometry, along: geometry.headAlong) { localCtx in
            drawHeadAndPad(ctx: &localCtx, unit: partUnit)
        }

        // 2. Optical tape-presence sensor fork (two-jaw housing, ruby beam lenses, glowing status LED)
        onRun(ctx: ctx, geometry: geometry, along: geometry.sensorAlong) { localCtx in
            drawTapeSensor(ctx: &localCtx, unit: partUnit, tapePresent: tapePresent)
        }

        // 3. Outer steel guide rollers
        let rollerAngleRad = -turnedRad(geometry.rollerRadius)
        for roller in geometry.rollers {
            drawSteelRoller(
                ctx: &ctx,
                center: CGPoint(x: roller.x, y: roller.y),
                radius: CGFloat(geometry.rollerRadius),
                angleRad: rollerAngleRad
            )
        }

        // 4. Portrait inner guide roller (tape passes on its opposite side, so it rotates opposite)
        if !geometry.hasTransport {
            drawSteelRoller(
                ctx: &ctx,
                center: CGPoint(x: geometry.guide.x, y: geometry.guide.y),
                radius: CGFloat(geometry.guideRadius),
                angleRad: turnedRad(geometry.guideRadius)
            )
            return
        }

        // 5. Landscape rubber pinch roller (seated flush against tape run) + spinning steel hub
        if let pinch = geometry.pinch, geometry.pinchRadius > 0 {
            let pCenter = CGPoint(x: pinch.x, y: pinch.y)
            let r = CGFloat(geometry.pinchRadius)
            let shadowR = r * 1.15
            ctx.fill(
                Path(ellipseIn: CGRect(
                    x: pCenter.x - shadowR,
                    y: pCenter.y + r * 0.25 - shadowR,
                    width: shadowR * 2,
                    height: shadowR * 2
                )),
                with: .color(.black.opacity(0.40))
            )
            ctx.fill(
                Path(ellipseIn: CGRect(x: pCenter.x - r, y: pCenter.y - r, width: r * 2, height: r * 2)),
                with: .radialGradient(
                    Gradient(stops: [
                        .init(color: Color(red: 0x3A / 255.0, green: 0x3B / 255.0, blue: 0x40 / 255.0), location: 0.0),
                        .init(color: Color(red: 0x18 / 255.0, green: 0x18 / 255.0, blue: 0x1B / 255.0), location: 0.7),
                        .init(color: Color(red: 0x0B / 255.0, green: 0x0B / 255.0, blue: 0x0D / 255.0), location: 1.0),
                    ]),
                    center: CGPoint(x: pCenter.x - r * 0.30, y: pCenter.y - r * 0.30),
                    startRadius: 0,
                    endRadius: max(1, r * 1.20)
                )
            )
            drawSteelRoller(
                ctx: &ctx,
                center: pCenter,
                radius: r * 0.38,
                angleRad: turnedRad(geometry.pinchRadius)
            )
        }

        // 6. Landscape steel capstan shaft
        if let capstan = geometry.capstan, geometry.capstanRadius > 0 {
            drawSteelRoller(
                ctx: &ctx,
                center: CGPoint(x: capstan.x, y: capstan.y),
                radius: CGFloat(geometry.capstanRadius),
                angleRad: 0.0
            )
        }
    }

    /// Magnetic read/write head with opposite felt foam pressure pad, bowed bronze leaf spring,
    /// and bent steel magnetic shield plate (Android `TapeDeck.kt` `drawHeadAndPad` parity).
    private func drawHeadAndPad(ctx: inout GraphicsContext, unit u: CGFloat) {
        guard u > 0.5 else { return }

        let shade: GraphicsContext.Shading = .color(.black.opacity(0.40))
        let shieldPlate: GraphicsContext.Shading = .linearGradient(
            Gradient(colors: [
                Color(red: 0x17 / 255.0, green: 0x18 / 255.0, blue: 0x1B / 255.0),
                Color(red: 0x2A / 255.0, green: 0x2C / 255.0, blue: 0x31 / 255.0),
            ]),
            startPoint: CGPoint(x: 0, y: 0),
            endPoint: CGPoint(x: 0, y: max(1, 0.12 * u))
        )
        let headSteel: GraphicsContext.Shading = .linearGradient(
            Gradient(stops: [
                .init(color: Self.deckMetalMid, location: 0.0),
                .init(color: Self.deckMetalLight, location: 0.35),
                .init(color: Self.deckMetalMid, location: 0.70),
                .init(color: Self.deckMetalDark, location: 1.0),
            ]),
            startPoint: CGPoint(x: -0.17 * u, y: 0),
            endPoint: CGPoint(x: 0.17 * u, y: 0)
        )
        let foamPad: GraphicsContext.Shading = .linearGradient(
            Gradient(colors: [
                Color(red: 0xE9 / 255.0, green: 0xDD / 255.0, blue: 0xBF / 255.0),
                Color(red: 0xB9 / 255.0, green: 0xA6 / 255.0, blue: 0x7F / 255.0),
            ]),
            startPoint: CGPoint(x: 0, y: 0),
            endPoint: CGPoint(x: 0, y: max(1, 0.07 * u))
        )
        let headCan: GraphicsContext.Shading = .linearGradient(
            Gradient(stops: [
                .init(color: Self.deckMetalMid, location: 0.0),
                .init(color: Self.deckMetalDark, location: 0.60),
                .init(color: Color(red: 0x26 / 255.0, green: 0x27 / 255.0, blue: 0x2B / 255.0), location: 1.0),
            ]),
            startPoint: CGPoint(x: 0, y: -0.17 * u),
            endPoint: CGPoint(x: 0, y: -0.02 * u)
        )
        let headFace: GraphicsContext.Shading = .linearGradient(
            Gradient(stops: [
                .init(color: Self.deckMetalMid, location: 0.0),
                .init(color: .white, location: 0.50),
                .init(color: Self.deckMetalMid, location: 1.0),
            ]),
            startPoint: CGPoint(x: -0.10 * u, y: 0),
            endPoint: CGPoint(x: 0.10 * u, y: 0)
        )

        func box(_ l: CGFloat, _ t: CGFloat, _ w: CGFloat, _ h: CGFloat, _ shading: GraphicsContext.Shading, corner: CGFloat) {
            ctx.fill(
                Path(roundedRect: CGRect(x: l * u, y: t * u, width: w * u, height: h * u), cornerRadius: corner * u),
                with: shading
            )
        }

        // Magnetic shield: shadowed backplate with bent steel bar and side arms framing the pad
        box(-0.175, 0.030, 0.350, 0.115, shade, corner: 0.020)
        box(-0.170, 0.035, 0.340, 0.090, shieldPlate, corner: 0.015)
        box(-0.170, 0.105, 0.340, 0.025, headSteel, corner: 0.010)
        box(-0.170, 0.030, 0.022, 0.100, headSteel, corner: 0.008)
        box(0.148, 0.030, 0.022, 0.100, headSteel, corner: 0.008)

        // Bowed bronze leaf spring pressing the foam pad toward the tape
        var spring = Path()
        spring.move(to: CGPoint(x: -0.145 * u, y: 0.095 * u))
        spring.addQuadCurve(
            to: CGPoint(x: 0.145 * u, y: 0.095 * u),
            control: CGPoint(x: 0, y: 0.055 * u)
        )
        ctx.stroke(
            spring,
            with: .color(Color(red: 0xC9 / 255.0, green: 0x8B / 255.0, blue: 0x4A / 255.0)),
            style: StrokeStyle(lineWidth: max(1.0, 0.016 * u), lineCap: .round)
        )

        // Cream/tan porous felt foam pad
        box(-0.075, 0.0, 0.150, 0.070, foamPad, corner: 0.014)
        let poreColor = Color(red: 0x8C / 255.0, green: 0x7A / 255.0, blue: 0x56 / 255.0, opacity: 0.75)
        let poreR = 0.0055 * u
        for i in 0..<12 {
            let px = (-0.062 + CGFloat(i % 6) * 0.025 + CGFloat(i / 6) * 0.008) * u
            let py = (0.030 + CGFloat(i / 6) * 0.020 + CGFloat(i % 2) * 0.006) * u
            ctx.fill(
                Path(ellipseIn: CGRect(x: px - poreR, y: py - poreR, width: poreR * 2, height: poreR * 2)),
                with: .color(poreColor)
            )
        }

        // Magnetic head: brushed metal can, polished read face, center read gap, and 2 mounting screws
        box(-0.135, -0.165, 0.270, 0.170, shade, corner: 0.030)
        box(-0.130, -0.170, 0.260, 0.150, headCan, corner: 0.025)
        box(-0.100, -0.055, 0.200, 0.055, headFace, corner: 0.020)

        var gapLine = Path()
        gapLine.move(to: CGPoint(x: 0, y: -0.055 * u))
        gapLine.addLine(to: .zero)
        ctx.stroke(
            gapLine,
            with: .color(Color(red: 0x1A / 255.0, green: 0x1B / 255.0, blue: 0x1F / 255.0)),
            lineWidth: max(1.0, 0.010 * u)
        )

        let screwOuterR = 0.016 * u
        let screwInnerR = 0.007 * u
        let screwSlotColor = Color(red: 0x3A / 255.0, green: 0x3C / 255.0, blue: 0x42 / 255.0)
        for sx in [-0.085 * u, 0.085 * u] {
            let sy = -0.125 * u
            ctx.fill(
                Path(ellipseIn: CGRect(x: sx - screwOuterR, y: sy - screwOuterR, width: screwOuterR * 2, height: screwOuterR * 2)),
                with: .color(Self.deckMetalLight)
            )
            ctx.fill(
                Path(ellipseIn: CGRect(x: sx - screwInnerR, y: sy - screwInnerR, width: screwInnerR * 2, height: screwInnerR * 2)),
                with: .color(screwSlotColor)
            )
        }
    }

    /// Optical tape-presence sensor: dark two-jaw fork framing the tape, ruby optical lenses on
    /// either side of the tape path, and a glowing green indicator LED (Android `drawTapeSensor` parity).
    private func drawTapeSensor(ctx: inout GraphicsContext, unit u: CGFloat, tapePresent: Bool) {
        guard u > 0.5 else { return }

        let w = 0.13 * u
        let corner = 0.018 * u
        let bodyShading: GraphicsContext.Shading = .linearGradient(
            Gradient(colors: [
                Color(red: 0x45 / 255.0, green: 0x47 / 255.0, blue: 0x4E / 255.0),
                Color(red: 0x17 / 255.0, green: 0x18 / 255.0, blue: 0x1B / 255.0),
            ]),
            startPoint: CGPoint(x: 0, y: -0.14 * u),
            endPoint: CGPoint(x: 0, y: 0.09 * u)
        )

        // Fork drop shadow and opposing jaws (tape passes through the -0.03u...+0.03u slot)
        ctx.fill(
            Path(roundedRect: CGRect(x: -w * 0.54, y: -0.135 * u, width: w * 1.08, height: 0.235 * u), cornerRadius: corner),
            with: .color(.black.opacity(0.40))
        )
        ctx.fill(
            Path(roundedRect: CGRect(x: -w * 0.5, y: -0.14 * u, width: w, height: 0.11 * u), cornerRadius: corner),
            with: bodyShading
        )
        ctx.fill(
            Path(roundedRect: CGRect(x: -w * 0.5, y: 0.03 * u, width: w, height: 0.06 * u), cornerRadius: corner),
            with: bodyShading
        )

        // Opposing ruby optical beam lenses facing the tape
        let lensColor = Color(red: 0x7A / 255.0, green: 0x2B / 255.0, blue: 0x2B / 255.0)
        let lensR = 0.014 * u
        for ly in [-0.036 * u, 0.036 * u] {
            ctx.fill(
                Path(ellipseIn: CGRect(x: -lensR, y: ly - lensR, width: lensR * 2, height: lensR * 2)),
                with: .color(lensColor)
            )
        }

        // Optical status lamp + soft green radial halo when tape is threaded in the sensor
        let lamp = CGPoint(x: 0, y: -0.095 * u)
        if tapePresent {
            let glowR = 0.07 * u
            ctx.fill(
                Path(ellipseIn: CGRect(x: lamp.x - glowR, y: lamp.y - glowR, width: glowR * 2, height: glowR * 2)),
                with: .radialGradient(
                    Gradient(colors: [
                        Color(red: 0x59 / 255.0, green: 0xF0 / 255.0, blue: 0x8A / 255.0, opacity: 0.60),
                        .clear,
                    ]),
                    center: lamp,
                    startRadius: 0,
                    endRadius: max(1, glowR)
                )
            )
        }
        let lampR = 0.02 * u
        let lampColor = tapePresent
            ? Color(red: 0x7C / 255.0, green: 0xF7 / 255.0, blue: 0xA3 / 255.0)
            : Color(red: 0x2B / 255.0, green: 0x4A / 255.0, blue: 0x35 / 255.0)
        ctx.fill(
            Path(ellipseIn: CGRect(x: lamp.x - lampR, y: lamp.y - lampR, width: lampR * 2, height: lampR * 2)),
            with: .color(lampColor)
        )
    }

    /// Polished steel roller with soft drop shadow, radial metallic shading, 3 rotating index marks,
    /// and a dark center axle (Android `TapeDeck.kt` `drawSteelRoller` parity).
    private func drawSteelRoller(
        ctx: inout GraphicsContext,
        center: CGPoint,
        radius: CGFloat,
        angleRad: Double
    ) {
        guard radius > 0.5 else { return }
        let r = radius
        let shadowR = r * 1.25
        ctx.fill(
            Path(ellipseIn: CGRect(
                x: center.x - shadowR,
                y: center.y + r * 0.30 - shadowR,
                width: shadowR * 2,
                height: shadowR * 2
            )),
            with: .color(.black.opacity(0.40))
        )

        let rect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
        ctx.fill(
            Path(ellipseIn: rect),
            with: .radialGradient(
                Gradient(stops: [
                    .init(color: Self.deckMetalLight, location: 0.0),
                    .init(color: Self.deckMetalMid, location: 0.60),
                    .init(color: Self.deckMetalDark, location: 1.0),
                ]),
                center: CGPoint(x: center.x - r * 0.30, y: center.y - r * 0.30),
                startRadius: 0,
                endRadius: max(1, r * 1.20)
            )
        )

        let notchR = r * 0.13
        for i in 0..<3 {
            let a = angleRad + Double(i) * (2.0 * .pi / 3.0)
            let nx = center.x + CGFloat(cos(a)) * (r * 0.64)
            let ny = center.y + CGFloat(sin(a)) * (r * 0.64)
            ctx.fill(
                Path(ellipseIn: CGRect(x: nx - notchR, y: ny - notchR, width: notchR * 2, height: notchR * 2)),
                with: .color(Self.deckMetalDark)
            )
        }

        let axleR = r * 0.30
        ctx.fill(
            Path(ellipseIn: CGRect(x: center.x - axleR, y: center.y - axleR, width: axleR * 2, height: axleR * 2)),
            with: .color(Color(red: 0x1A / 255.0, green: 0x1B / 255.0, blue: 0x1F / 255.0))
        )
    }

    private func formatTime(_ seconds: Double) -> String {
        let total = ReChordSafeMath.safeRoundedInt(seconds, min: 0, max: 359_999)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - 5 Tape Deck Finishes Palette & 52pt Swatch View

public struct TapeDeckFinishPalette: Sendable {
    public let base: Color
    public let highlight: Color
    public let shadow: Color
    public let hubBase: Color
    public let hubHighlight: Color

    public static func resolve(
        finish: TapeDeckFinish,
        customColorHex: String? = nil
    ) -> TapeDeckFinishPalette {
        if let custom = Color(hexString: customColorHex) {
            return TapeDeckFinishPalette(
                base: custom,
                highlight: custom.opacity(0.88),
                shadow: Color.black.opacity(0.45),
                hubBase: Color(white: 0.22),
                hubHighlight: Color(white: 0.52)
            )
        }
        switch finish {
        case .brushedSilver:
            return TapeDeckFinishPalette(
                base: Color(white: 0.76),
                highlight: Color(white: 0.92),
                shadow: Color(white: 0.50),
                hubBase: Color(white: 0.28),
                hubHighlight: Color(white: 0.58)
            )
        case .matteGraphite:
            return TapeDeckFinishPalette(
                base: Color(white: 0.24),
                highlight: Color(white: 0.36),
                shadow: Color(white: 0.14),
                hubBase: Color(white: 0.16),
                hubHighlight: Color(white: 0.34)
            )
        case .champagneGold:
            return TapeDeckFinishPalette(
                base: Color(red: 0.80, green: 0.69, blue: 0.44),
                highlight: Color(red: 0.94, green: 0.85, blue: 0.60),
                shadow: Color(red: 0.56, green: 0.46, blue: 0.26),
                hubBase: Color(red: 0.36, green: 0.28, blue: 0.16),
                hubHighlight: Color(red: 0.64, green: 0.52, blue: 0.32)
            )
        case .midnightAnodized:
            return TapeDeckFinishPalette(
                base: Color(red: 0.14, green: 0.20, blue: 0.32),
                highlight: Color(red: 0.26, green: 0.36, blue: 0.52),
                shadow: Color(red: 0.08, green: 0.11, blue: 0.19),
                hubBase: Color(red: 0.10, green: 0.14, blue: 0.24),
                hubHighlight: Color(red: 0.24, green: 0.32, blue: 0.48)
            )
        case .rawTitanium:
            return TapeDeckFinishPalette(
                base: Color(red: 0.56, green: 0.55, blue: 0.52),
                highlight: Color(red: 0.74, green: 0.72, blue: 0.68),
                shadow: Color(red: 0.36, green: 0.35, blue: 0.33),
                hubBase: Color(white: 0.24),
                hubHighlight: Color(white: 0.50)
            )
        }
    }
}

/// Miniature `52 pt` visual NAB reel finish swatch used in `TapeDeckAppearanceEditorView`.
public struct TapeReelFinishSwatch: View {
    public let finish: TapeDeckFinish
    public let size: CGFloat

    public init(finish: TapeDeckFinish, size: CGFloat = 52) {
        self.finish = finish
        self.size = size
    }

    public var body: some View {
        let pal = TapeDeckFinishPalette.resolve(finish: finish)
        Canvas { ctx, canvasSize in
            let c = CGPoint(x: canvasSize.width * 0.5, y: canvasSize.height * 0.5)
            let r = min(canvasSize.width, canvasSize.height) * 0.48
            let hubR = r * 0.36
            let outerRect = CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
            ctx.fill(Path(ellipseIn: outerRect), with: .color(Color(red: 0.12, green: 0.08, blue: 0.06)))

            var flange = Path()
            flange.addEllipse(in: outerRect)
            for s in 0..<3 {
                let a = Double(s) * (2.0 * .pi / 3.0) - .pi / 2.0
                var win = Path()
                win.addArc(center: c, radius: r * 0.85, startAngle: .radians(a - 0.38), endAngle: .radians(a + 0.38), clockwise: false)
                win.addArc(center: c, radius: hubR * 1.18, startAngle: .radians(a + 0.32), endAngle: .radians(a - 0.32), clockwise: true)
                win.closeSubpath()
                flange.addPath(win)
            }
            ctx.fill(
                flange,
                with: .conicGradient(
                    Gradient(colors: [pal.base, pal.highlight, pal.shadow, pal.base, pal.highlight, pal.shadow, pal.base]),
                    center: c
                ),
                style: FillStyle(eoFill: true)
            )
            let hubRect = CGRect(x: c.x - hubR, y: c.y - hubR, width: hubR * 2, height: hubR * 2)
            ctx.fill(Path(ellipseIn: hubRect), with: .color(pal.hubBase))
            let holeR = hubR * 0.36
            ctx.fill(Path(ellipseIn: CGRect(x: c.x - holeR, y: c.y - holeR, width: holeR * 2, height: holeR * 2)), with: .color(.black))
        }
        .frame(width: size, height: size)
    }
}
