// ReChordUI — Tape Deck Now Playing skin (open reel-to-reel parity with Android TapeDeck.kt).
// Two large staggered 3-window metallic reels (iterative 2.04r clearance), dynamically wound magnetic
// tape packs, polished steel guide rollers, optical tape sensor, magnetic head + felt pad, and direct
// rotational reel drag-to-scrub with floating time HUD.
// Tape Deck concept contributed to ReChord by @jomzxc (GPL-3.0).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordLibrary
import SwiftUI

public struct TapeDeckSkinView: View {
    public let song: Song?
    public let isPlaying: Bool
    public let finish: TapeDeckFinish
    public let reduceAnimation: Bool
    public let clock: PlaybackClock?
    public let wholeReels: Bool
    public let onSeek: ((Double) -> Void)?

    @Environment(\.scenePhase) private var scenePhase
    @State private var isScrubbing = false
    @State private var scrubFraction: CGFloat = 0
    @State private var dragStartFraction: CGFloat = 0
    @State private var scrubAngleDelta: Double = 0

    public init(
        song: Song?,
        isPlaying: Bool,
        finish: TapeDeckFinish,
        reduceAnimation: Bool,
        clock: PlaybackClock? = nil,
        wholeReels: Bool = false,
        onSeek: ((Double) -> Void)? = nil
    ) {
        self.song = song
        self.isPlaying = isPlaying
        self.finish = finish
        self.reduceAnimation = reduceAnimation
        self.clock = clock
        self.wholeReels = wholeReels
        self.onSeek = onSeek
    }

    /// Exact metallic flange palette matching Android `TapeDeck.kt` `reelColors(...)`.
    private var reelPalette: (light: Color, mid: Color, dark: Color, tapeMid: Color, tapeEdge: Color, tapeLight: Color) {
        switch finish {
        case .brushedSilver: // Aluminum
            return (
                Color(red: 0.914, green: 0.922, blue: 0.937),
                Color(red: 0.663, green: 0.682, blue: 0.714),
                Color(red: 0.369, green: 0.388, blue: 0.420),
                Color(red: 0.227, green: 0.149, blue: 0.098),
                Color(red: 0.090, green: 0.063, blue: 0.043),
                Color(red: 0.561, green: 0.400, blue: 0.275)
            )
        case .matteGraphite: // Black anodized
            return (
                Color(red: 0.416, green: 0.431, blue: 0.459),
                Color(red: 0.173, green: 0.180, blue: 0.200),
                Color(red: 0.059, green: 0.063, blue: 0.071),
                Color(red: 0.149, green: 0.149, blue: 0.165),
                Color(red: 0.035, green: 0.035, blue: 0.043),
                Color(red: 0.424, green: 0.427, blue: 0.463)
            )
        case .champagneGold: // Gold
            return (
                Color(red: 0.965, green: 0.906, blue: 0.722),
                Color(red: 0.788, green: 0.643, blue: 0.361),
                Color(red: 0.420, green: 0.318, blue: 0.149),
                Color(red: 0.227, green: 0.149, blue: 0.098),
                Color(red: 0.090, green: 0.063, blue: 0.043),
                Color(red: 0.561, green: 0.400, blue: 0.275)
            )
        case .midnightAnodized: // Smoked translucent
            return (
                Color(red: 0.788, green: 0.808, blue: 0.839).opacity(0.68),
                Color(red: 0.408, green: 0.439, blue: 0.475).opacity(0.58),
                Color(red: 0.094, green: 0.102, blue: 0.118).opacity(0.76),
                Color(red: 0.227, green: 0.149, blue: 0.098),
                Color(red: 0.090, green: 0.063, blue: 0.043),
                Color(red: 0.561, green: 0.400, blue: 0.275)
            )
        case .rawTitanium: // Chrome
            return (
                Color.white,
                Color(red: 0.769, green: 0.788, blue: 0.820),
                Color(red: 0.204, green: 0.220, blue: 0.247),
                Color(red: 0.227, green: 0.149, blue: 0.098),
                Color(red: 0.090, green: 0.063, blue: 0.043),
                Color(red: 0.561, green: 0.400, blue: 0.275)
            )
        }
    }

    public var body: some View {
        let shouldSpin = isPlaying && !reduceAnimation && !isScrubbing && scenePhase == .active

        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let deck = ReelDeckGeometry.compute(width: w, height: h, wholeReels: wholeReels)

            ZStack(alignment: .topLeading) {
                TimelineView(.animation(paused: !shouldSpin)) { timeline in
                    let elapsed = shouldSpin ? timeline.date.timeIntervalSinceReferenceDate : 0
                    let progress = displayedProgress
                    // Wound magnetic tape pack radii shift smoothly with playback progress
                    let supplyPackFrac: CGFloat = 0.88 - 0.36 * progress
                    let takeUpPackFrac: CGFloat = 0.52 + 0.36 * progress
                    let supplyAngle = isScrubbing
                        ? scrubAngleDelta
                        : (elapsed * 42.0).truncatingRemainder(dividingBy: 360.0)
                    let takeUpAngle = isScrubbing
                        ? scrubAngleDelta * Double(supplyPackFrac / max(0.35, takeUpPackFrac))
                        : (elapsed * (42.0 * Double(supplyPackFrac / max(0.35, takeUpPackFrac)))).truncatingRemainder(dividingBy: 360.0)

                    ZStack {
                        // 1. Magnetic tape ribbon path + fixed deck hardware (rollers, sensor, head + felt pad)
                        TapeTransportHardwareCanvas(
                            supplyCenter: deck.supplyCenter,
                            takeUpCenter: deck.takeUpCenter,
                            radius: deck.radius,
                            supplyPackFrac: supplyPackFrac,
                            takeUpPackFrac: takeUpPackFrac,
                            rollerLeft: deck.rollerLeft,
                            guideRoller: deck.guideRoller,
                            rollerRight: deck.rollerRight,
                            palette: reelPalette,
                            rollerAngle: isScrubbing
                                ? scrubAngleDelta * 2.5
                                : (elapsed * 140.0).truncatingRemainder(dividingBy: 360.0),
                            tapeLoaded: song != nil
                        )

                        // 2. Take-Up Reel (lower-left in portrait, right in wholeReels preview)
                        OpenTapeReelView(
                            radius: deck.radius,
                            packFraction: takeUpPackFrac,
                            angleDegrees: takeUpAngle,
                            palette: reelPalette,
                            song: nil
                        )
                        .position(deck.takeUpCenter)

                        // 3. Supply Reel (upper-right in portrait, left in wholeReels preview) carrying center album art
                        OpenTapeReelView(
                            radius: deck.radius,
                            packFraction: supplyPackFrac,
                            angleDegrees: supplyAngle,
                            palette: reelPalette,
                            song: song
                        )
                        .position(deck.supplyCenter)
                    }
                    .frame(width: w, height: h)
                }

                // Floating monochrome scrub HUD when dragging reels
                if isScrubbing, let duration = clock?.duration, duration > 0 {
                    let target = duration * Double(scrubFraction)
                    Text("\(Self.formatTime(target)) / \(Self.formatTime(duration))")
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.black.opacity(0.68), in: Capsule())
                        .overlay(Capsule().stroke(.white.opacity(0.22), lineWidth: 0.75))
                        .padding(.top, 56)
                        .padding(.leading, 20)
                        .transition(.opacity)
                }
            }
            .frame(width: w, height: h)
            .clipped()
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 6)
                    .onChanged { value in
                        guard onSeek != nil, let duration = clock?.duration, duration > 0 else { return }
                        if !isScrubbing {
                            guard abs(value.translation.width) > abs(value.translation.height) else { return }
                            isScrubbing = true
                            dragStartFraction = currentClockProgress
                        }
                        // Horizontal reel wind scrub (REEL_SEEK_PER_TURN = 0.5 across deck width)
                        let deltaFrac = (value.translation.width / max(180, w * 0.75)) * 0.5
                        let next = min(1, max(0, dragStartFraction + deltaFrac))
                        scrubFraction = next
                        scrubAngleDelta = Double(value.translation.width) * 1.15
                    }
                    .onEnded { _ in
                        guard isScrubbing else { return }
                        let finalFrac = scrubFraction
                        isScrubbing = false
                        if let duration = clock?.duration, duration > 0 {
                            onSeek?(duration * Double(finalFrac))
                        }
                    }
            )
        }
    }

    private var currentClockProgress: CGFloat {
        guard let clock, clock.duration > 0 else { return 0.32 }
        return CGFloat(min(1, max(0, clock.currentTime / clock.duration)))
    }

    private var displayedProgress: CGFloat {
        isScrubbing ? scrubFraction : currentClockProgress
    }

    private static func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded(.down))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - Exact Android TapeDeck.kt ReelLayout.PORTRAIT Geometry

private struct ReelDeckGeometry {
    let radius: CGFloat
    let supplyCenter: CGPoint
    let takeUpCenter: CGPoint
    let rollerLeft: CGPoint
    let guideRoller: CGPoint
    let rollerRight: CGPoint

    static func compute(width w: CGFloat, height h: CGFloat, wholeReels: Bool) -> ReelDeckGeometry {
        if wholeReels {
            let r = min(h * 0.31, w * 0.215)
            let supply = CGPoint(x: w * 0.5 - r * 1.14, y: h * 0.44)
            let takeUp = CGPoint(x: w * 0.5 + r * 1.14, y: h * 0.44)
            let rollerLeft = CGPoint(x: supply.x - r * 0.12, y: supply.y + r * 1.24)
            let guide = CGPoint(x: w * 0.5, y: supply.y + r * 1.32)
            let rollerRight = CGPoint(x: takeUp.x + r * 0.12, y: takeUp.y + r * 1.24)
            return ReelDeckGeometry(
                radius: r,
                supplyCenter: supply,
                takeUpCenter: takeUp,
                rollerLeft: rollerLeft,
                guideRoller: guide,
                rollerRight: rollerRight
            )
        }

        // Iterative Android ReelLayout.PORTRAIT sizing: starts at min(w * 0.40, bottom * 0.50)
        // and shrinks by 0.97 until reel center distance >= r * 2.04 (zero overlap on any aspect ratio).
        let topAnchor = max(54, h * 0.14)
        let bottomBound = h - 18
        var r = min(w * 0.40, (bottomBound - topAnchor) * 0.50)
        var supply = CGPoint(x: w * 0.80, y: topAnchor + r * 0.68)
        var takeUp = CGPoint(x: w * 0.18, y: bottomBound - r)

        for _ in 0..<24 {
            supply = CGPoint(x: w * 0.80, y: topAnchor + r * 0.68)
            takeUp = CGPoint(x: w * 0.18, y: bottomBound - r)
            let dist = hypot(takeUp.x - supply.x, takeUp.y - supply.y)
            if dist >= r * 2.04 { break }
            r *= 0.97
        }

        // Polished steel rollers, optical sensor & magnetic head along the lower open transport path
        let rollerLeft = CGPoint(x: w * 0.28, y: min(h - 18, takeUp.y + r * 0.88))
        let guide = CGPoint(x: w * 0.58, y: min(h - 22, (supply.y + takeUp.y) * 0.5 + r * 0.82))
        let rollerRight = CGPoint(x: w * 0.84, y: min(h - 28, supply.y + r * 1.08))

        return ReelDeckGeometry(
            radius: r,
            supplyCenter: supply,
            takeUpCenter: takeUp,
            rollerLeft: rollerLeft,
            guideRoller: guide,
            rollerRight: rollerRight
        )
    }
}

/// Draws the taut magnetic tape ribbon, polished steel rollers, optical tape sensor, and magnetic head/pad.
private struct TapeTransportHardwareCanvas: View {
    let supplyCenter: CGPoint
    let takeUpCenter: CGPoint
    let radius: CGFloat
    let supplyPackFrac: CGFloat
    let takeUpPackFrac: CGFloat
    let rollerLeft: CGPoint
    let guideRoller: CGPoint
    let rollerRight: CGPoint
    let palette: (light: Color, mid: Color, dark: Color, tapeMid: Color, tapeEdge: Color, tapeLight: Color)
    let rollerAngle: Double
    let tapeLoaded: Bool

    var body: some View {
        Canvas { context, _ in
            let rollerR = max(7, radius * 0.085)
            let guideR = max(6.5, radius * 0.075)
            let u = radius * 0.85

            // Taut magnetic tape path from supply pack -> right roller -> guide -> left roller -> take-up pack
            let supplyExit = CGPoint(
                x: supplyCenter.x + radius * supplyPackFrac * 0.42,
                y: supplyCenter.y + radius * supplyPackFrac * 0.84
            )
            let takeUpEntry = CGPoint(
                x: takeUpCenter.x + radius * takeUpPackFrac * 0.22,
                y: takeUpCenter.y + radius * takeUpPackFrac * 0.86
            )

            var tapePath = Path()
            tapePath.move(to: supplyExit)
            tapePath.addLine(to: rollerRight)
            tapePath.addLine(to: guideRoller)
            tapePath.addLine(to: rollerLeft)
            tapePath.addLine(to: takeUpEntry)

            // Shadow under ribbon
            context.stroke(tapePath, with: .color(.black.opacity(0.45)), style: StrokeStyle(lineWidth: 4.5, lineCap: .round, lineJoin: .round))
            // Magnetic oxide tape strand
            context.stroke(tapePath, with: .color(palette.tapeMid), style: StrokeStyle(lineWidth: 2.8, lineCap: .round, lineJoin: .round))
            // Specular edge glint along ribbon
            context.stroke(tapePath, with: .color(palette.tapeLight.opacity(0.55)), style: StrokeStyle(lineWidth: 0.9, lineCap: .round, lineJoin: .round))

            // Draw magnetic head + felt pressure pad along the run between rollerLeft and guideRoller
            let headPos = CGPoint(
                x: rollerLeft.x + (guideRoller.x - rollerLeft.x) * 0.62,
                y: rollerLeft.y + (guideRoller.y - rollerLeft.y) * 0.62
            )
            let runAngle = atan2(guideRoller.y - rollerLeft.y, guideRoller.x - rollerLeft.x)

            context.drawLayer { headCtx in
                headCtx.translateBy(x: headPos.x, y: headPos.y)
                headCtx.rotate(by: .radians(runAngle))

                // Magnetic shield plate below tape
                let shieldRect = CGRect(x: -0.17 * u, y: 0.03 * u, width: 0.34 * u, height: 0.095 * u)
                headCtx.fill(Path(roundedRect: shieldRect, cornerRadius: 0.015 * u), with: .color(Color(white: 0.36)))

                // Bronze leaf spring
                var spring = Path()
                spring.move(to: CGPoint(x: -0.13 * u, y: 0.09 * u))
                spring.addQuadCurve(to: CGPoint(x: 0.13 * u, y: 0.09 * u), control: CGPoint(x: 0, y: 0.05 * u))
                headCtx.stroke(spring, with: .color(Color(red: 0.788, green: 0.545, blue: 0.290)), lineWidth: max(1.2, 0.014 * u))

                // Pale felt pressure pad
                let padRect = CGRect(x: -0.075 * u, y: 0.005 * u, width: 0.15 * u, height: 0.062 * u)
                headCtx.fill(Path(roundedRect: padRect, cornerRadius: 0.014 * u), with: .color(Color(red: 0.86, green: 0.80, blue: 0.66)))

                // Polished magnetic head can above tape
                let canRect = CGRect(x: -0.13 * u, y: -0.16 * u, width: 0.26 * u, height: 0.145 * u)
                headCtx.fill(Path(roundedRect: canRect, cornerRadius: 0.024 * u), with: .color(Color(white: 0.66)))
                let faceRect = CGRect(x: -0.095 * u, y: -0.055 * u, width: 0.19 * u, height: 0.052 * u)
                headCtx.fill(Path(roundedRect: faceRect, cornerRadius: 0.015 * u), with: .color(Color(white: 0.88)))
                // Head read gap line
                var gapLine = Path()
                gapLine.move(to: CGPoint(x: 0, y: -0.055 * u))
                gapLine.addLine(to: .zero)
                headCtx.stroke(gapLine, with: .color(Color(white: 0.10)), lineWidth: 1.2)
            }

            // Optical tape sensor along run at 0.22 (with green status LED when tape loaded)
            let sensorPos = CGPoint(
                x: rollerLeft.x + (guideRoller.x - rollerLeft.x) * 0.22,
                y: rollerLeft.y + (guideRoller.y - rollerLeft.y) * 0.22
            )
            context.drawLayer { sensorCtx in
                sensorCtx.translateBy(x: sensorPos.x, y: sensorPos.y)
                sensorCtx.rotate(by: .radians(runAngle))
                let sw = 0.12 * u
                sensorCtx.fill(
                    Path(roundedRect: CGRect(x: -sw / 2, y: -0.12 * u, width: sw, height: 0.095 * u), cornerRadius: 0.016 * u),
                    with: .color(Color(white: 0.14))
                )
                sensorCtx.fill(
                    Path(roundedRect: CGRect(x: -sw / 2, y: 0.025 * u, width: sw, height: 0.055 * u), cornerRadius: 0.016 * u),
                    with: .color(Color(white: 0.14))
                )
                let ledCenter = CGPoint(x: 0, y: -0.075 * u)
                if tapeLoaded {
                    let glowR = 0.048 * u
                    sensorCtx.fill(
                        Path(ellipseIn: CGRect(x: ledCenter.x - glowR, y: ledCenter.y - glowR, width: glowR * 2, height: glowR * 2)),
                        with: .color(Color(red: 0.486, green: 0.969, blue: 0.639).opacity(0.32))
                    )
                }
                let ledR = 0.018 * u
                sensorCtx.fill(
                    Path(ellipseIn: CGRect(x: ledCenter.x - ledR, y: ledCenter.y - ledR, width: ledR * 2, height: ledR * 2)),
                    with: .color(tapeLoaded ? Color(red: 0.486, green: 0.969, blue: 0.639) : Color(red: 0.169, green: 0.290, blue: 0.208))
                )
            }

            // Polished steel guide rollers
            drawSteelRoller(in: &context, center: rollerLeft, radius: rollerR, angleDeg: -rollerAngle)
            drawSteelRoller(in: &context, center: guideRoller, radius: guideR, angleDeg: rollerAngle)
            drawSteelRoller(in: &context, center: rollerRight, radius: rollerR, angleDeg: -rollerAngle)
        }
    }

    private func drawSteelRoller(in context: inout GraphicsContext, center: CGPoint, radius r: CGFloat, angleDeg: Double) {
        let shadowRect = CGRect(x: center.x - r * 1.15, y: center.y - r * 0.9, width: r * 2.3, height: r * 2.3)
        context.fill(Path(ellipseIn: shadowRect), with: .color(.black.opacity(0.42)))

        let bodyRect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
        context.fill(
            Path(ellipseIn: bodyRect),
            with: .radialGradient(
                Gradient(colors: [Color(white: 0.94), Color(white: 0.68), Color(white: 0.42)]),
                center: CGPoint(x: center.x - r * 0.25, y: center.y - r * 0.25),
                startRadius: 0,
                endRadius: r * 1.2
            )
        )
        for i in 0..<3 {
            let rad = (angleDeg + Double(i) * 120.0) * .pi / 180.0
            let dot = CGPoint(x: center.x + CGFloat(cos(rad)) * r * 0.62, y: center.y + CGFloat(sin(rad)) * r * 0.62)
            let dr = r * 0.13
            context.fill(Path(ellipseIn: CGRect(x: dot.x - dr, y: dot.y - dr, width: dr * 2, height: dr * 2)), with: .color(Color(white: 0.34)))
        }
        let axleR = r * 0.30
        context.fill(
            Path(ellipseIn: CGRect(x: center.x - axleR, y: center.y - axleR, width: axleR * 2, height: axleR * 2)),
            with: .color(Color(white: 0.10))
        )
    }
}

/// One open-reel metallic flange with 3 cut-out windows revealing wound magnetic tape + optional center artwork hub.
private struct OpenTapeReelView: View {
    let radius: CGFloat
    let packFraction: CGFloat
    let angleDegrees: Double
    let palette: (light: Color, mid: Color, dark: Color, tapeMid: Color, tapeEdge: Color, tapeLight: Color)
    let song: Song?

    var body: some View {
        let diameter = radius * 2
        let hubDiameter = radius * 0.84

        ZStack {
            // Soft reel shadow
            Circle()
                .fill(.black.opacity(0.45))
                .frame(width: diameter * 1.04, height: diameter * 1.04)
                .blur(radius: 10)
                .offset(x: 4, y: 8)

            // Back flange darkened silhouette
            Circle()
                .fill(palette.dark.opacity(0.92))
                .frame(width: diameter * 0.98, height: diameter * 0.98)

            // Dynamically wound magnetic tape pack (visible through the 3 cut-out windows)
            ZStack {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [palette.tapeEdge, palette.tapeMid, palette.tapeEdge],
                            center: .center,
                            startRadius: radius * 0.36,
                            endRadius: radius * packFraction
                        )
                    )
                // Fine concentric tape-layer rings
                Canvas { context, size in
                    let c = CGPoint(x: size.width / 2, y: size.height / 2)
                    let outer = min(size.width, size.height) / 2
                    let inner = radius * 0.42
                    let steps = 16
                    for i in 0..<steps {
                        let rr = inner + (outer - inner) * (CGFloat(i) / CGFloat(steps))
                        let rect = CGRect(x: c.x - rr, y: c.y - rr, width: rr * 2, height: rr * 2)
                        context.stroke(
                            Path(ellipseIn: rect),
                            with: .color(palette.tapeLight.opacity(i.isMultiple(of: 2) ? 0.18 : 0.08)),
                            lineWidth: 0.7
                        )
                    }
                }
            }
            .frame(width: diameter * packFraction, height: diameter * packFraction)

            // Front brushed metallic 3-window flange
            ReelFlangeShape()
                .fill(
                    AngularGradient(
                        colors: [
                            palette.mid, palette.light, palette.dark,
                            palette.mid, palette.light, palette.dark, palette.mid,
                        ],
                        center: .center
                    ),
                    style: FillStyle(eoFill: true)
                )
                .overlay(
                    ReelFlangeShape()
                        .stroke(.white.opacity(0.24), lineWidth: 1)
                )
                .frame(width: diameter, height: diameter)
                .rotationEffect(.degrees(angleDegrees))

            // Hub ring & optional center album artwork printed on the supply reel
            if let song {
                SongArtworkView(
                    song: song,
                    size: hubDiameter,
                    cornerRadius: hubDiameter / 2,
                    showBorder: false
                )
                .rotationEffect(.degrees(angleDegrees))
                .overlay(
                    Circle()
                        .stroke(palette.dark.opacity(0.65), lineWidth: 2.5)
                )
                .overlay(
                    Circle()
                        .stroke(.white.opacity(0.22), lineWidth: 0.8)
                )
            } else {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [palette.light.opacity(0.75), palette.mid, palette.dark],
                            center: .center,
                            startRadius: 2,
                            endRadius: hubDiameter * 0.55
                        )
                    )
                    .frame(width: hubDiameter * 0.78, height: hubDiameter * 0.78)
                    .overlay(Circle().stroke(.white.opacity(0.22), lineWidth: 1))
            }

            // 3-prong NAB metal spindle lock
            ZStack {
                Circle()
                    .fill(Color(white: 0.12))
                    .frame(width: radius * 0.24, height: radius * 0.24)
                    .overlay(Circle().stroke(palette.light.opacity(0.7), lineWidth: 1.5))
                ForEach(0..<3, id: \.self) { i in
                    Capsule()
                        .fill(palette.light.opacity(0.85))
                        .frame(width: max(2.5, radius * 0.032), height: radius * 0.14)
                        .offset(y: -radius * 0.08)
                        .rotationEffect(.degrees(Double(i) * 120 + angleDegrees))
                }
                Circle()
                    .fill(Color(white: 0.35))
                    .frame(width: radius * 0.08, height: radius * 0.08)
            }
        }
        .frame(width: diameter, height: diameter)
        .drawingGroup(opaque: false)
    }
}

/// Classic 3-window NAB open-reel flange shape (even-odd filled circle minus 3 sector windows).
private struct ReelFlangeShape: Shape {
    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let r = min(rect.width, rect.height) / 2
        let innerR = r * 0.44
        let outerR = r * 0.88
        let sweep: Double = 80.0

        var path = Path()
        path.addEllipse(in: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))

        for i in 0..<3 {
            let startDeg = Double(i) * 120.0 - sweep / 2.0
            let endDeg = startDeg + sweep
            var win = Path()
            win.addArc(center: center, radius: outerR, startAngle: .degrees(startDeg), endAngle: .degrees(endDeg), clockwise: false)
            win.addArc(center: center, radius: innerR, startAngle: .degrees(endDeg), endAngle: .degrees(startDeg), clockwise: true)
            win.closeSubpath()
            path.addPath(win)
        }
        return path
    }
}
