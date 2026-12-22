// ReChordUI — Tape Deck Now Playing skin (Android TapeDeck.kt + AlternateNowPlaying.kt parity).
// Supports all 4 ReelsGeometry layouts (PORTRAIT, CROPPED, STAGGERED, LEVEL), true circle-tangent
// non-crossing tape routing, physically linked frame-by-frame angular integration (zero 0° pause
// snap and zero runaway spin), proper hardware Z-order, magnetic head engage/retract motion,
// optical sensor LED, rotational multi-revolution ReelScrubState with SWIPE_SLOPE arbitration,
// and 5 metallic studio finishes + custom anodized tint.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordLibrary
import SwiftUI

/// Reference-type frame-rate accumulator so 60Hz reel inertia never rebuilds SwiftUI view trees.
@MainActor
private final class TapeSpinDriver {
    var physics = TapeDeckPhysics()
    var lastTimestamp: TimeInterval?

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
        return physics
    }

    var isMoving: Bool {
        abs(physics.linearSpeed) > 0.05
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
    public let onSkipNext: (() -> Void)?
    public let onSkipPrevious: (() -> Void)?

    @Environment(\.scenePhase) private var scenePhase
    @State private var spinDriver = TapeSpinDriver()
    @State private var scrubSession: TapeReelScrubSession? = nil
    @State private var gestureClaimedForScrub: Bool? = nil
    @State private var swipeState = TrackSwipeState()
    @State private var headEngaged: Double = 0.0
    @State private var reloadScale: CGFloat = 1.0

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
            let pauseTimeline = scenePhase != .active || reduceAnimation || (!deckActivelyPlaying && !spinDriver.isMoving && !isScrubbing)

            ZStack(alignment: .topLeading) {
                TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: pauseTimeline)) { timeline in
                    let state = spinDriver.advance(
                        now: timeline.date.timeIntervalSinceReferenceDate,
                        isPlaying: deckActivelyPlaying && !swipeState.isSwiping,
                        isScrubbing: isScrubbing,
                        progress: effectiveProgress,
                        geometry: geometry,
                        reduceAnimation: reduceAnimation
                    )

                    let supplyCenter = CGPoint(x: geometry.supply.x, y: geometry.supply.y)
                    let hubDiameter = max(24, CGFloat(geometry.hubRadius * 2.0))

                    ZStack(alignment: .topLeading) {
                        // Lower Deck Layers (1–4): Chassis, tape packs, tape ribbon, and machined metallic flanges
                        Canvas { ctx, canvasSize in
                            // Z-Layer 1: Subtle deck chassis plate markings & spindle wells
                            drawChassisDetails(ctx: &ctx, size: canvasSize, geometry: geometry)

                            // Z-Layer 2: Reel drop shadows, dark backplates, and magnetic oxide tape packs
                            drawReelPack(
                                ctx: &ctx,
                                center: supplyCenter,
                                radius: CGFloat(geometry.radius),
                                hubRadius: CGFloat(geometry.hubRadius),
                                packRadius: CGFloat(geometry.packRadius(fraction: 1.0 - effectiveProgress))
                            )
                            drawReelPack(
                                ctx: &ctx,
                                center: CGPoint(x: geometry.takeUp.x, y: geometry.takeUp.y),
                                radius: CGFloat(geometry.radius),
                                hubRadius: CGFloat(geometry.hubRadius),
                                packRadius: CGFloat(geometry.packRadius(fraction: effectiveProgress))
                            )

                            // Z-Layer 3: True circle-tangent magnetic tape ribbon emerging from between the reel flanges
                            drawTapeRibbon(ctx: &ctx, geometry: geometry, progress: effectiveProgress)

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
                                preservePreviousDuringLoad: true
                            )
                            .frame(width: hubDiameter, height: hubDiameter)
                            .clipShape(Circle())
                            .rotationEffect(.degrees(state.supplyAngleDeg))
                            .position(supplyCenter)
                            .allowsHitTesting(false)
                        }

                        // Z-Layer 5: Supply hub glossy bezel + rotating 3-prong spindle lock + Transport hardware ON TOP
                        Canvas { ctx, _ in
                            if song != nil {
                                drawSupplyArtworkHubOverlay(
                                    ctx: &ctx,
                                    center: supplyCenter,
                                    hubRadius: CGFloat(geometry.hubRadius),
                                    angleDeg: state.supplyAngleDeg
                                )
                            }
                            drawTransportHardware(
                                ctx: &ctx,
                                geometry: geometry,
                                rollerAngleDeg: state.rollerAngleDeg,
                                headEngage: headEngaged,
                                isPlaying: isPlaying
                            )
                        }
                        .allowsHitTesting(false)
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
            }
            .contentShape(Rectangle())
            // Rotational multi-revolution ReelScrubState with SWIPE_SLOPE = 1.3 arbitration!
            .gesture(
                DragGesture(minimumDistance: 6, coordinateSpace: .local)
                    .onChanged { value in
                        guard !previewOnly, onSeek != nil else { return }
                        let startPt = SkinPoint(x: Double(value.startLocation.x), y: Double(value.startLocation.y))
                        let locPt = SkinPoint(x: Double(value.location.x), y: Double(value.location.y))

                        if gestureClaimedForScrub == nil {
                            if let (reel, center) = TapeReelScrubSession.reelAt(point: startPt, geometry: geometry) {
                                let delta = SkinPoint(
                                    x: Double(value.translation.width),
                                    y: Double(value.translation.height)
                                )
                                // Wait for a small vector before deciding rotational scrub vs horizontal track swipe
                                guard delta.length >= 8.0 else { return }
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
                        defer {
                            gestureClaimedForScrub = nil
                            scrubSession = nil
                        }
                        guard gestureClaimedForScrub == true, let session = scrubSession else { return }
                        if durationSeconds > 0 {
                            onSeek?(session.currentProgress * durationSeconds)
                        }
                    }
            )
            // Horizontal AlternateTrackSwipe works smoothly across the deck when not turning a reel!
            .alternateTrackSwipe(
                enabled: !previewOnly && !isScrubbing && (onSkipNext != nil || onSkipPrevious != nil),
                reduceMotion: reduceAnimation,
                hapticEnabled: hapticEnabled,
                state: $swipeState,
                onSkipNext: { onSkipNext?() },
                onSkipPrevious: { onSkipPrevious?() }
            )
        }
        .onAppear {
            headEngaged = deckActivelyPlaying ? 1.0 : 0.0
        }
        .onChange(of: deckActivelyPlaying) { _, playing in
            if reduceAnimation {
                headEngaged = playing ? 1.0 : 0.0
            } else {
                withAnimation(.spring(response: 0.36, dampingFraction: 0.76)) {
                    headEngaged = playing ? 1.0 : 0.0
                }
            }
        }
        .task(id: song?.id) {
            swipeState = TrackSwipeState()
            scrubSession = nil
            gestureClaimedForScrub = nil
            guard !previewOnly, !reduceAnimation else {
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

    // MARK: - Z-Layer 2: Machined 3-Spoke NAB Reel + Dark Oxide Tape Pack

    private func drawReelPack(
        ctx: inout GraphicsContext,
        center: CGPoint,
        radius: CGFloat,
        hubRadius: CGFloat,
        packRadius: CGFloat
    ) {
        let outerRect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        let outerPath = Path(ellipseIn: outerRect)

        // Drop shadow under flange
        ctx.drawLayer { shadowCtx in
            shadowCtx.addFilter(.blur(radius: 10))
            let shadowRect = outerRect.offsetBy(dx: 2, dy: 8)
            shadowCtx.fill(Path(ellipseIn: shadowRect), with: .color(.black.opacity(0.45)))
        }

        // Back flange plate (visible through the 3 radial cutouts)
        ctx.fill(outerPath, with: .color(Color(white: 0.07)))

        // Magnetic oxide tape pack wound around the hub
        let packRect = CGRect(
            x: center.x - packRadius,
            y: center.y - packRadius,
            width: packRadius * 2,
            height: packRadius * 2
        )
        ctx.fill(
            Path(ellipseIn: packRect),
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
        // Subtle tape layer rings on the oxide pack
        let ringStep = max(4.0, (packRadius - hubRadius) / 6.0)
        var r = hubRadius + ringStep
        while r < packRadius - 1.5 {
            let rr = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
            ctx.stroke(Path(ellipseIn: rr), with: .color(.white.opacity(0.05)), lineWidth: 0.6)
            r += ringStep
        }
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

    // MARK: - Z-Layer 3: Magnetic Tape Ribbon

    private func drawTapeRibbon(
        ctx: inout GraphicsContext,
        geometry: TapeReelsGeometry,
        progress: Double
    ) {
        let pts = geometry.tapeRibbonPoints(progress: progress)
        guard pts.count >= 2 else { return }

        var tapePath = Path()
        tapePath.move(to: CGPoint(x: pts[0].x, y: pts[0].y))
        for pt in pts.dropFirst() {
            tapePath.addLine(to: CGPoint(x: pt.x, y: pt.y))
        }

        // Subtle shadow behind ribbon
        ctx.stroke(
            tapePath.offsetBy(dx: 0, dy: 2.0),
            with: .color(.black.opacity(0.45)),
            style: StrokeStyle(lineWidth: 3.4, lineCap: .round, lineJoin: .round)
        )
        // Dark brown-black magnetic oxide ribbon
        ctx.stroke(
            tapePath,
            with: .color(Color(red: 0.22, green: 0.14, blue: 0.10)),
            style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round)
        )
        // Specular sheen highlight along ribbon edge
        ctx.stroke(
            tapePath,
            with: .color(.white.opacity(0.24)),
            style: StrokeStyle(lineWidth: 0.75, lineCap: .round, lineJoin: .round)
        )
    }

    // MARK: - Z-Layer 4: Rollers, Guide, Capstan + Pinch Roller, Magnetic Head, Optical Sensor LED

    private func drawTransportHardware(
        ctx: inout GraphicsContext,
        geometry: TapeReelsGeometry,
        rollerAngleDeg: Double,
        headEngage: Double,
        isPlaying: Bool
    ) {
        let rollerRad = rollerAngleDeg * .pi / 180.0

        // 1. Outer guide rollers
        for roller in geometry.rollers {
            drawMachinedRoller(
                ctx: &ctx,
                center: CGPoint(x: roller.x, y: roller.y),
                radius: CGFloat(geometry.rollerRadius),
                angleRad: rollerRad
            )
        }

        // 2. Portrait inner guide roller
        if geometry.layout == .portrait {
            drawMachinedRoller(
                ctx: &ctx,
                center: CGPoint(x: geometry.guide.x, y: geometry.guide.y),
                radius: CGFloat(geometry.guideRadius),
                angleRad: -rollerRad
            )
        }

        // 3. Landscape capstan shaft & rubber pinch roller
        if let capstan = geometry.capstan, let pinch = geometry.pinch {
            let cR = CGFloat(geometry.capstanRadius)
            let capRect = CGRect(x: CGFloat(capstan.x) - cR, y: CGFloat(capstan.y) - cR, width: cR * 2, height: cR * 2)
            ctx.fill(Path(ellipseIn: capRect), with: .color(Color(white: 0.84)))
            ctx.stroke(Path(ellipseIn: capRect), with: .color(.black.opacity(0.45)), lineWidth: 0.8)

            // Rubber pinch roller moves slightly tighter against capstan when playing
            let engageShift = CGFloat(1.0 - headEngage) * 4.5
            let pR = CGFloat(geometry.pinchRadius)
            let pCenter = CGPoint(x: CGFloat(pinch.x), y: CGFloat(pinch.y) + engageShift)
            let pRect = CGRect(x: pCenter.x - pR, y: pCenter.y - pR, width: pR * 2, height: pR * 2)
            ctx.fill(Path(ellipseIn: pRect), with: .color(Color(white: 0.12)))
            ctx.stroke(Path(ellipseIn: pRect), with: .color(.white.opacity(0.18)), lineWidth: 1.0)
            let hubR = pR * 0.44
            let hRect = CGRect(x: pCenter.x - hubR, y: pCenter.y - hubR, width: hubR * 2, height: hubR * 2)
            ctx.fill(Path(ellipseIn: hRect), with: .color(Color(white: 0.65)))
        }

        // 4. Magnetic Read/Write Head (smoothly engages toward tape run while playing)
        let headBase = geometry.headCenter
        let runVec = geometry.runEnd - geometry.runStart
        let runAngle = atan2(runVec.y, runVec.x)
        let normalVec = SkinPoint(x: -sin(runAngle), y: cos(runAngle)) * geometry.runNormalSign
        let retractDistance = (1.0 - headEngage) * 5.0
        let headOffset = geometry.partUnit * 0.14 + retractDistance
        let headPos = headBase + normalVec * headOffset
        let headW = CGFloat(max(20.0, geometry.partUnit * 0.26))
        let headH = CGFloat(max(13.0, geometry.partUnit * 0.17))

        var headPath = Path(roundedRect: CGRect(x: -headW * 0.5, y: -headH * 0.5, width: headW, height: headH), cornerRadius: 4)
        let headT = CGAffineTransform(translationX: CGFloat(headPos.x), y: CGFloat(headPos.y)).rotated(by: runAngle)
        headPath = headPath.applying(headT)
        ctx.fill(headPath, with: .color(Color(white: 0.24)))
        ctx.stroke(headPath, with: .color(.white.opacity(0.32)), lineWidth: 1.0)

        // Shield gap line on magnetic head
        var gapLine = Path()
        gapLine.move(to: CGPoint(x: 0, y: -headH * 0.42))
        gapLine.addLine(to: CGPoint(x: 0, y: headH * 0.42))
        ctx.stroke(gapLine.applying(headT), with: .color(.white.opacity(0.45)), lineWidth: 1.0)

        // 5. Optical Tape Sensor + Status LED (verifiedGreen when playing, soft dim when paused)
        let sensorBase = geometry.sensorCenter
        let sensorPos = sensorBase + normalVec * (geometry.partUnit * 0.11)
        let ledR: CGFloat = max(3.0, CGFloat(geometry.partUnit * 0.032))
        let ledRect = CGRect(
            x: CGFloat(sensorPos.x) - ledR,
            y: CGFloat(sensorPos.y) - ledR,
            width: ledR * 2,
            height: ledR * 2
        )
        let ledColor = isPlaying ? ReChordPalette.verifiedGreen : Color(white: 0.45)
        if isPlaying {
            let glowR = ledR * 2.4
            let glowRect = CGRect(
                x: CGFloat(sensorPos.x) - glowR,
                y: CGFloat(sensorPos.y) - glowR,
                width: glowR * 2,
                height: glowR * 2
            )
            ctx.fill(Path(ellipseIn: glowRect), with: .color(ledColor.opacity(0.32)))
        }
        ctx.fill(Path(ellipseIn: ledRect), with: .color(ledColor))
        ctx.stroke(Path(ellipseIn: ledRect), with: .color(.white.opacity(0.35)), lineWidth: 0.6)
    }

    private func drawMachinedRoller(
        ctx: inout GraphicsContext,
        center: CGPoint,
        radius: CGFloat,
        angleRad: Double
    ) {
        let r = max(5.0, radius)
        let rect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
        ctx.fill(
            Path(ellipseIn: rect),
            with: .radialGradient(
                Gradient(colors: [Color(white: 0.86), Color(white: 0.46), Color(white: 0.24)]),
                center: CGPoint(x: center.x - r * 0.25, y: center.y - r * 0.25),
                startRadius: 1,
                endRadius: r
            )
        )
        ctx.stroke(Path(ellipseIn: rect), with: .color(.white.opacity(0.32)), lineWidth: 0.9)

        // Tiny rotating index notch so roller spin is visibly alive
        let nx = center.x + cos(angleRad) * (r * 0.55)
        let ny = center.y + sin(angleRad) * (r * 0.55)
        ctx.fill(
            Path(ellipseIn: CGRect(x: nx - 1.2, y: ny - 1.2, width: 2.4, height: 2.4)),
            with: .color(Color(white: 0.14))
        )
    }

    private func formatTime(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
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
