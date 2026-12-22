// ReChordUI — Vinyl Now Playing skin (Android VinylRecord.kt + AlternateNowPlaying.kt parity).
// Continuous turntable inertia (never snaps to 0° on pause), stationary overhead specular lighting,
// aligned-pivot S-curve tonearm with lift/drop/peek animations, hit-tested angular tonearm scrubbing,
// 16 authentic vinyl finishes (with midnight splatter & translucent clear/ice) + custom color tint,
// and horizontal AlternateTrackSwipe with disc lift/drop elevation.
// Vinyl skin concept inspired by Mochy Music (@realidkroo, GPL-3.0).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordLibrary
import SwiftUI

/// Reference-type frame-rate accumulator so 60Hz platter inertia never triggers full SwiftUI body rebuilds.
@MainActor
private final class VinylSpinDriver {
    var physics = VinylPlatterPhysics()
    var lastTimestamp: TimeInterval?

    func advance(now: TimeInterval, isPlaying: Bool, isScrubbing: Bool, reduceAnimation: Bool) -> Double {
        defer { lastTimestamp = now }
        guard !reduceAnimation else {
            physics.angularVelocityDegPerSec = 0
            return physics.angleDegrees
        }
        let dt = lastTimestamp.map { max(0, min(0.05, now - $0)) } ?? (1.0 / 60.0)
        return physics.step(dt: dt, isPlaying: isPlaying, isScrubbing: isScrubbing)
    }

    var isMoving: Bool {
        abs(physics.angularVelocityDegPerSec) > 0.05
    }
}

public struct VinylSkinView: View {
    public let song: Song?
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
    public let onSkipNext: (() -> Void)?
    public let onSkipPrevious: (() -> Void)?

    @Environment(\.scenePhase) private var scenePhase
    @State private var spinDriver = VinylSpinDriver()
    @State private var isScrubbing = false
    @State private var scrubProgress: Double = 0
    @State private var activeScrubClaimed: Bool? = nil
    @State private var seekArcPeekAlpha: Double = 0
    @State private var recordLanded: Bool = true
    @State private var swipeState = TrackSwipeState()
    @State private var armTripProgress: Double = 1.0

    public init(
        song: Song?,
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
        onSkipNext: (() -> Void)? = nil,
        onSkipPrevious: (() -> Void)? = nil
    ) {
        self.song = song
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

    /// Arm lift factor: 1.0 when scrubbing or lifted for track change, 0.42 when paused/buffering, 0.0 when seated & playing.
    private var armLiftFactor: Double {
        if !recordLanded || swipeState.isSwiping { return 1.0 }
        if isScrubbing { return 1.0 }
        if !deckActivelyPlaying { return 0.42 }
        return 0.0
    }

    /// Displayed arm progress combining actual playback progress with record-landed rest-edge clearance.
    private var displayedArmProgress: Double {
        let target = effectiveProgress
        if armTripProgress >= 0.999 { return target }
        let restEdge = -0.10
        return restEdge + (target - restEdge) * armTripProgress
    }

    public var body: some View {
        GeometryReader { geo in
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
            let pauseTimeline = scenePhase != .active || reduceAnimation || (!deckActivelyPlaying && !spinDriver.isMoving)

            // Disc lift/slide during horizontal track swipe
            let swipeLift = abs(swipeState.progress)
            let discOffsetX = swipeState.offsetX * 0.95
            let discLiftScale = 1.0 + CGFloat(swipeLift) * 0.03

            ZStack(alignment: .topLeading) {
                // 1. Rotating Platter + Grooves + Label + Stationary Specular Sheen
                TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: pauseTimeline)) { timeline in
                    let angleDeg = spinDriver.advance(
                        now: timeline.date.timeIntervalSinceReferenceDate,
                        isPlaying: deckActivelyPlaying && recordLanded && !swipeState.isSwiping,
                        isScrubbing: isScrubbing,
                        reduceAnimation: reduceAnimation
                    )

                    ZStack {
                        // Platter drop shadow (never clipped at stage seam)
                        Circle()
                            .fill(.black.opacity(0.54))
                            .frame(width: platterRadius * 2.02, height: platterRadius * 2.02)
                            .blur(radius: 18 + CGFloat(swipeLift) * 12)
                            .offset(x: 4, y: 12 + CGFloat(swipeLift) * 8)

                        // Rotating vinyl body + micro-grooves + finish textures
                        if finish == .pictureDisc {
                            // Picture Disc: full-bleed rotating album artwork across the entire platter (Android VinylRecord.kt parity)
                            ZStack {
                                SongArtworkView(
                                    song: song,
                                    size: platterRadius * 2,
                                    cornerRadius: platterRadius,
                                    placeholderSymbol: "music.note",
                                    showBorder: false,
                                    preservePreviousDuringLoad: true
                                )
                                .clipShape(Circle())

                                Canvas { ctx, canvasSize in
                                    let c = CGPoint(x: canvasSize.width * 0.5, y: canvasSize.height * 0.5)
                                    drawPictureDiscGrooves(ctx: &ctx, center: c, radius: platterRadius)
                                }
                                .frame(width: platterRadius * 2, height: platterRadius * 2)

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
                            .frame(width: platterRadius * 2, height: platterRadius * 2)
                            .rotationEffect(.degrees(angleDeg))
                        } else {
                            Canvas { ctx, canvasSize in
                                let c = CGPoint(x: canvasSize.width * 0.5, y: canvasSize.height * 0.5)
                                drawRotatingDisc(ctx: &ctx, center: c, radius: platterRadius, palette: palette, finish: finish)
                            }
                            .frame(width: platterRadius * 2, height: platterRadius * 2)
                            .rotationEffect(.degrees(angleDeg))

                            // Rotating center artwork label (51.6% platter radius matching Android VinylRecord.kt)
                            ZStack {
                                SongArtworkView(
                                    song: song,
                                    size: labelDiameter,
                                    cornerRadius: labelDiameter * 0.5,
                                    placeholderSymbol: "music.note",
                                    showBorder: false,
                                    preservePreviousDuringLoad: true
                                )
                                .clipShape(Circle())
                                .overlay(
                                    Circle()
                                        .strokeBorder(.black.opacity(0.32), lineWidth: 1.2)
                                )

                                // Label ring highlight + metal center spindle hole
                                Circle()
                                    .strokeBorder(.white.opacity(0.18), lineWidth: 0.6)
                                    .frame(width: labelDiameter * 0.94, height: labelDiameter * 0.94)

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
                            .rotationEffect(.degrees(angleDeg))
                        }

                        // STATIONARY overhead specular reflection (physically fixed in screen space!)
                        Canvas { ctx, canvasSize in
                            let c = CGPoint(x: canvasSize.width * 0.5, y: canvasSize.height * 0.5)
                            drawStationaryLighting(ctx: &ctx, center: c, radius: platterRadius, palette: palette)
                        }
                        .frame(width: platterRadius * 2, height: platterRadius * 2)
                        .allowsHitTesting(false)
                    }
                    .position(platterCenter)
                    .scaleEffect(discLiftScale)
                    .offset(x: discOffsetX)
                }

                // 2. Seek arc indicator (visible while scrubbing or 3s peek on track start)
                let arcAlpha = isScrubbing ? 1.0 : seekArcPeekAlpha
                if arcAlpha > 0.01 && !previewOnly {
                    Canvas { ctx, _ in
                        drawSeekArc(ctx: &ctx, geometry: geometry, progress: effectiveProgress, alpha: arcAlpha)
                    }
                    .allowsHitTesting(false)
                }

                // 3. Authentic S-curve Tonearm with aligned gimbal pivot + lift shadow
                VinylTonearmCanvasView(
                    geometry: geometry,
                    progress: displayedArmProgress,
                    lift: armLiftFactor
                )
                .allowsHitTesting(false)
                .animation(reduceAnimation ? nil : .spring(response: 0.34, dampingFraction: 0.78), value: armLiftFactor)
                .animation(reduceAnimation ? nil : .easeOut(duration: 0.16), value: armTripProgress)

                // 4. Floating Scrub Time HUD near stylus while actively dragging tonearm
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
            }
            .contentShape(Rectangle())
            // Hit-tested tonearm scrub: ONLY claims gestures starting on/near tonearm or stylus!
            .gesture(
                DragGesture(minimumDistance: 6, coordinateSpace: .local)
                    .onChanged { value in
                        guard !previewOnly, onSeek != nil else { return }
                        if activeScrubClaimed == nil {
                            let startPt = SkinPoint(x: Double(value.startLocation.x), y: Double(value.startLocation.y))
                            let hitTonearm = geometry.isInTonearmScrubZone(
                                point: startPt,
                                currentProgress: effectiveProgress,
                                tolerance: 46.0
                            )
                            activeScrubClaimed = hitTonearm
                            if hitTonearm {
                                isScrubbing = true
                                ReChordHaptics.tap(enabled: hapticEnabled)
                            }
                        }
                        guard activeScrubClaimed == true else { return }
                        let pt = SkinPoint(x: Double(value.location.x), y: Double(value.location.y))
                        let nextProgress = geometry.progress(forTouchPoint: pt)
                        scrubProgress = nextProgress
                    }
                    .onEnded { _ in
                        defer {
                            activeScrubClaimed = nil
                        }
                        guard activeScrubClaimed == true else { return }
                        let target = scrubProgress * durationSeconds
                        isScrubbing = false
                        if durationSeconds > 0 {
                            onSeek?(target)
                        }
                    }
            )
            // Horizontal AlternateTrackSwipe works cleanly everywhere outside the tonearm scrub grab!
            .alternateTrackSwipe(
                enabled: !previewOnly && !isScrubbing && (onSkipNext != nil || onSkipPrevious != nil),
                reduceMotion: reduceAnimation,
                hapticEnabled: hapticEnabled,
                state: $swipeState,
                onSkipNext: { onSkipNext?() },
                onSkipPrevious: { onSkipPrevious?() }
            )
        }
        .task(id: song?.id) {
            swipeState = TrackSwipeState()
            isScrubbing = false
            activeScrubClaimed = nil
            guard !previewOnly else { return }
            // Brief tonearm clear & re-seat + 3s seek-arc peek on track change
            if !reduceAnimation {
                recordLanded = false
                armTripProgress = 0.0
                try? await Task.sleep(for: .milliseconds(90))
                if Task.isCancelled {
                    recordLanded = true
                    armTripProgress = 1.0
                    return
                }
                recordLanded = true
                withAnimation(.easeInOut(duration: 0.26)) {
                    armTripProgress = 1.0
                }
            } else {
                recordLanded = true
                armTripProgress = 1.0
            }

            guard !reduceAnimation, durationSeconds > 0, onSeek != nil else { return }
            withAnimation(.easeOut(duration: 0.24)) { seekArcPeekAlpha = 0.85 }
            try? await Task.sleep(for: .seconds(3.0))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.5)) { seekArcPeekAlpha = 0.0 }
        }
    }

    // MARK: - Disc Drawing (Rotating Layer)

    private func drawRotatingDisc(
        ctx: inout GraphicsContext,
        center: CGPoint,
        radius: CGFloat,
        palette: VinylFinishPalette,
        finish: VinylFinish
    ) {
        let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        let discPath = Path(ellipseIn: rect)

        // Base disc material
        ctx.fill(
            discPath,
            with: .radialGradient(
                Gradient(colors: [palette.innerBase, palette.base, palette.edgeBase]),
                center: center,
                startRadius: radius * 0.28,
                endRadius: radius
            )
        )

        // Translucent frosted / smoked glass grain texture
        if finish == .smokedClear || finish == .frostedIce {
            ctx.drawLayer { layer in
                layer.clip(to: discPath)
                let frostTint = finish == .frostedIce ? Color.white.opacity(0.14) : Color.white.opacity(0.06)
                for i in 0..<14 {
                    let frac = 0.55 + CGFloat(i) * 0.029
                    let r = radius * frac
                    let ring = Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
                    layer.stroke(ring, with: .color(frostTint), lineWidth: 1.8)
                }
            }
        }

        // Authentic Midnight Splatter paint flecks (deterministic polar seeds so they rotate cleanly with the record)
        if finish == .midnightSplatter {
            ctx.drawLayer { layer in
                layer.clip(to: discPath)
                let splatterColors: [Color] = [
                    Color(red: 0.92, green: 0.94, blue: 0.98).opacity(0.62),
                    Color(red: 0.34, green: 0.72, blue: 0.94).opacity(0.55),
                    Color(red: 0.96, green: 0.76, blue: 0.30).opacity(0.48),
                    Color(red: 0.94, green: 0.34, blue: 0.44).opacity(0.45),
                ]
                for i in 0..<46 {
                    let seed = Double(i)
                    let angle = (seed * 2.399963229728653) // golden angle distribution
                    let radialFrac = 0.55 + (fmod(seed * 0.6180339887, 1.0)) * 0.40
                    let r = radius * CGFloat(radialFrac)
                    let px = center.x + cos(angle) * r
                    let py = center.y + sin(angle) * r
                    let streakLen = CGFloat(4.0 + fmod(seed * 7.3, 14.0))
                    let streakW = CGFloat(1.4 + fmod(seed * 3.1, 3.6))
                    var blob = Path(ellipseIn: CGRect(x: -streakLen * 0.5, y: -streakW * 0.5, width: streakLen, height: streakW))
                    let t = CGAffineTransform(translationX: px, y: py).rotated(by: angle)
                    blob = blob.applying(t)
                    layer.fill(blob, with: .color(splatterColors[i % splatterColors.count]))
                }
            }
        }

        // Concentric micro-grooves + track band breaks (matching Android VinylRecord.kt 55%..95.5% groove band)
        let grooveCount = 38
        let innerR = radius * 0.55
        let outerR = radius * 0.955
        for i in 0..<grooveCount {
            let t = CGFloat(i) / CGFloat(grooveCount - 1)
            let r = innerR + (outerR - innerR) * t
            let isBandGap = (i == 9 || i == 19 || i == 29)
            let alpha: Double = isBandGap ? 0.34 : (i % 2 == 0 ? 0.20 : 0.10)
            let lineW: CGFloat = isBandGap ? 1.15 : 0.55
            let ring = Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
            ctx.stroke(ring, with: .color(palette.groove.opacity(alpha)), lineWidth: lineW)
        }

        // Subtle phase reference mark near run-out groove so rotation is unmistakably perceptible even on black vinyl
        let markR = radius * 0.538
        let markAngle = 0.45
        let mx = center.x + cos(markAngle) * markR
        let my = center.y + sin(markAngle) * markR
        ctx.fill(
            Path(ellipseIn: CGRect(x: mx - 1.4, y: my - 1.4, width: 2.8, height: 2.8)),
            with: .color(palette.accent.opacity(0.32))
        )
    }

    private func drawPictureDiscGrooves(
        ctx: inout GraphicsContext,
        center: CGPoint,
        radius: CGFloat
    ) {
        let grooveCount = 34
        let innerR = radius * 0.55
        let outerR = radius * 0.955
        for i in 0..<grooveCount {
            let t = CGFloat(i) / CGFloat(grooveCount - 1)
            let r = innerR + (outerR - innerR) * t
            let ring = Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
            ctx.stroke(ring, with: .color(.white.opacity(i % 2 == 0 ? 0.10 : 0.05)), lineWidth: 0.55)
        }
    }

    // MARK: - Stationary Specular Lighting (Screen-Space Fixed)

    private func drawStationaryLighting(
        ctx: inout GraphicsContext,
        center: CGPoint,
        radius: CGFloat,
        palette: VinylFinishPalette
    ) {
        let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        let discPath = Path(ellipseIn: rect)

        // Classic bowtie anisotropic groove sheen fixed relative to overhead light source
        ctx.fill(
            discPath,
            with: .conicGradient(
                Gradient(stops: [
                    .init(color: .clear, location: 0.00),
                    .init(color: palette.sheen.opacity(0.95), location: 0.11),
                    .init(color: .clear, location: 0.24),
                    .init(color: .clear, location: 0.50),
                    .init(color: palette.sheen.opacity(0.72), location: 0.61),
                    .init(color: .clear, location: 0.74),
                    .init(color: .clear, location: 1.00),
                ]),
                center: center,
                angle: .degrees(-36)
            )
        )

        // Outer beveled lip highlight + rim dark edge
        let bevelRect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2).insetBy(dx: 0.8, dy: 0.8)
        ctx.stroke(
            Path(ellipseIn: bevelRect),
            with: .linearGradient(
                Gradient(colors: [.white.opacity(0.28), .clear, .black.opacity(0.45)]),
                startPoint: CGPoint(x: center.x - radius, y: center.y - radius),
                endPoint: CGPoint(x: center.x + radius, y: center.y + radius)
            ),
            lineWidth: 1.6
        )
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
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - Aligned-Pivot S-Curve Tonearm Canvas

private struct VinylTonearmCanvasView: View {
    let geometry: VinylTonearmGeometry
    let progress: Double
    let lift: Double

    var body: some View {
        Canvas { ctx, _ in
            let pivot = CGPoint(x: geometry.pivot.x, y: geometry.pivot.y)
            let angle = geometry.armAngleRad(forProgress: progress)
            let armLen = CGFloat(geometry.armLength)
            let liftOffset = CGFloat(lift) * 6.0

            // 1. Stationary brushed-aluminum gimbal base plate & armrest post
            let baseR: CGFloat = 24
            let baseRect = CGRect(x: pivot.x - baseR, y: pivot.y - baseR, width: baseR * 2, height: baseR * 2)
            ctx.fill(
                Path(ellipseIn: baseRect),
                with: .radialGradient(
                    Gradient(colors: [Color(white: 0.30), Color(white: 0.14), Color(white: 0.08)]),
                    center: CGPoint(x: pivot.x - 4, y: pivot.y - 4),
                    startRadius: 2,
                    endRadius: baseR
                )
            )
            ctx.stroke(Path(ellipseIn: baseRect), with: .color(.white.opacity(0.22)), lineWidth: 1.0)

            // Outer gimbal ring
            let ringR: CGFloat = 17
            let ringRect = CGRect(x: pivot.x - ringR, y: pivot.y - ringR, width: ringR * 2, height: ringR * 2)
            ctx.stroke(Path(ellipseIn: ringRect), with: .color(Color(white: 0.72).opacity(0.55)), lineWidth: 1.6)

            // 2. Rotating S-curve tonearm assembly centered EXACTLY on `pivot` (zero pivot wobble!)
            let drawArmAssembly: (inout GraphicsContext, Bool) -> Void = { layerCtx, isShadow in
                var t = CGAffineTransform.identity
                if isShadow {
                    t = t.translatedBy(x: pivot.x + 5 + liftOffset, y: pivot.y + 8 + liftOffset * 1.4)
                } else {
                    t = t.translatedBy(x: pivot.x, y: pivot.y)
                }
                t = t.rotated(by: angle)

                // Rear counterweight cylinder (extends backward along -X)
                let cwRect = CGRect(x: -36, y: -7.5, width: 20, height: 15)
                let cwPath = Path(roundedRect: cwRect, cornerRadius: 3.5).applying(t)
                if isShadow {
                    layerCtx.fill(cwPath, with: .color(.black.opacity(0.36)))
                } else {
                    layerCtx.fill(cwPath, with: .color(Color(white: 0.26)))
                    layerCtx.stroke(cwPath, with: .color(.white.opacity(0.25)), lineWidth: 0.8)
                }

                // Authentic S/J-curve tonearm tube from -16 to armLen - 18
                let tubeEnd = max(32, armLen - 20)
                var tube = Path()
                tube.move(to: CGPoint(x: -16, y: 0))
                tube.addLine(to: CGPoint(x: tubeEnd * 0.42, y: 0))
                tube.addCurve(
                    to: CGPoint(x: tubeEnd, y: 0),
                    control1: CGPoint(x: tubeEnd * 0.64, y: -11),
                    control2: CGPoint(x: tubeEnd * 0.84, y: 8)
                )
                let transformedTube = tube.applying(t)
                if isShadow {
                    layerCtx.stroke(
                        transformedTube,
                        with: .color(.black.opacity(0.34)),
                        style: StrokeStyle(lineWidth: 5.2, lineCap: .round)
                    )
                } else {
                    layerCtx.stroke(
                        transformedTube,
                        with: .color(Color(white: 0.78)),
                        style: StrokeStyle(lineWidth: 4.4, lineCap: .round)
                    )
                    layerCtx.stroke(
                        transformedTube,
                        with: .color(.white.opacity(0.55)),
                        style: StrokeStyle(lineWidth: 1.3, lineCap: .round)
                    )
                }

                // Angled headshell & cartridge at stylus end
                let hsTransform = t
                    .translatedBy(x: tubeEnd, y: 0)
                    .rotated(by: 0.24)
                let hsPath = Path(roundedRect: CGRect(x: -2, y: -6.5, width: 24, height: 13), cornerRadius: 3.5)
                    .applying(hsTransform)
                if isShadow {
                    layerCtx.fill(hsPath, with: .color(.black.opacity(0.42)))
                } else {
                    layerCtx.fill(hsPath, with: .color(Color(white: 0.16)))
                    layerCtx.stroke(hsPath, with: .color(.white.opacity(0.34)), lineWidth: 0.9)

                    // Finger lift tab
                    var finger = Path()
                    finger.move(to: CGPoint(x: 10, y: -6.5))
                    finger.addLine(to: CGPoint(x: 17, y: -14))
                    layerCtx.stroke(
                        finger.applying(hsTransform),
                        with: .color(Color(white: 0.82)),
                        style: StrokeStyle(lineWidth: 1.8, lineCap: .round)
                    )

                    // Diamond stylus tip indicator
                    let tipPath = Path(ellipseIn: CGRect(x: 19, y: -2.2, width: 4.4, height: 4.4))
                        .applying(hsTransform)
                    layerCtx.fill(tipPath, with: .color(.white.opacity(0.92)))
                }
            }

            // Shadow layer (softens and shifts as tonearm lifts off the grooves)
            ctx.drawLayer { shadowCtx in
                shadowCtx.addFilter(.blur(radius: 3.5 + CGFloat(lift) * 4.5))
                drawArmAssembly(&shadowCtx, true)
            }

            // Crisp metallic tonearm layer
            drawArmAssembly(&ctx, false)

            // Gimbal pivot center cap
            let capR: CGFloat = 7.5
            let capRect = CGRect(x: pivot.x - capR, y: pivot.y - capR, width: capR * 2, height: capR * 2)
            ctx.fill(
                Path(ellipseIn: capRect),
                with: .radialGradient(
                    Gradient(colors: [Color(white: 0.90), Color(white: 0.48)]),
                    center: CGPoint(x: pivot.x - 2, y: pivot.y - 2),
                    startRadius: 1,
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
