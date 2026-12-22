// ReChordUI — Physical Hi-Fi Speaker Driver Now Playing Skin (Upstream v1.31.0 SpeakerDriver.kt Parity).
// Features metallic chassis, 8 perimeter screws, Paper/Woven/Aluminum cone textures,
// Graphite/Album/Custom color modes, close-up vs. full-speaker framing, real-time bass cone excursion,
// curved arc scrubber clear of pull handle, and landscape Dynamic Island clearance.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordLibrary
import SwiftUI

/// Resolved speaker chassis and cone color palette matching `SpeakerDriver.kt`.
public struct SpeakerVisualPalette: Sendable {
    public let frameLight: Color
    public let frameDark: Color
    public let surround: Color
    public let cone: Color
    public let coneDeep: Color
    public let screw: Color
    public let accent: Color

    public static func resolve(
        finish: SpeakerConeFinish,
        colorMode: SpeakerColorMode,
        customColorHex: String?,
        tintSample: ArtworkTintSample
    ) -> SpeakerVisualPalette {
        let baseGraphite = Color(red: 0.369, green: 0.373, blue: 0.439) // #5E5F70
        let tone: Color
        switch colorMode {
        case .graphite:
            tone = baseGraphite
        case .album:
            tone = blendColor(Color(red: 0.227, green: 0.231, blue: 0.282), tintSample.primary, fraction: 0.60)
        case .custom:
            if let hex = customColorHex, let parsed = Color(hexString: hex) {
                tone = parsed
            } else {
                tone = baseGraphite
            }
        }

        let coneColor: Color
        switch finish {
        case .aluminum:
            coneColor = blendColor(Color(red: 0.663, green: 0.671, blue: 0.714), tone, fraction: 0.35)
        case .woven:
            coneColor = blendColor(Color(red: 0.235, green: 0.239, blue: 0.282), tone, fraction: 0.55)
        case .paper:
            coneColor = tone
        }

        return SpeakerVisualPalette(
            frameLight: blendColor(Color(red: 0.231, green: 0.235, blue: 0.290), tone, fraction: 0.22),
            frameDark: blendColor(Color(red: 0.110, green: 0.114, blue: 0.145), tone, fraction: 0.10),
            surround: blendColor(Color(red: 0.090, green: 0.094, blue: 0.122), tone, fraction: 0.10),
            cone: coneColor,
            coneDeep: blendColor(coneColor, Color(red: 0.082, green: 0.086, blue: 0.110), fraction: 0.45),
            screw: Color(red: 0.557, green: 0.565, blue: 0.612),
            accent: Color.white
        )
    }

    private static func blendColor(_ a: Color, _ b: Color, fraction: Double) -> Color {
        let t = min(1.0, max(0.0, fraction))
        #if os(iOS)
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 1
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 1
        UIColor(a).getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        UIColor(b).getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        return Color(
            red: Double(r1) + (Double(r2) - Double(r1)) * t,
            green: Double(g1) + (Double(g2) - Double(g1)) * t,
            blue: Double(b1) + (Double(b2) - Double(b1)) * t,
            opacity: Double(a1) + (Double(a2) - Double(a1)) * t
        )
        #else
        return t >= 0.5 ? b : a
        #endif
    }
}

/// Interactive physical Speaker Driver Now Playing skin.
public struct SpeakerSkinView: View {
    public let song: Song?
    public let isPlaying: Bool
    public let progress: Double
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

    @State private var spring = SpeakerSpringPhysics()
    @State private var follower = SpeakerFollowerPhysics()
    @State private var beatDetector = SpeakerBeatDetector()
    @State private var lastTickTime: TimeInterval = 0
    @State private var elapsedPlaySeconds: Double = 0
    @State private var silentDuration: Double = 0
    @State private var isScrubbingArc: Bool = false
    @State private var scrubPreviewProgress: Double?
    @State private var tapFlashOpacity: Double = 0

    public init(
        song: Song?,
        isPlaying: Bool,
        progress: Double = 0.32,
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

    private var shouldAnimateMotion: Bool {
        !reduceAnimation && moveWithMusic && (isPlaying || !spring.isSettled)
    }

    public var body: some View {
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
            let effectiveProgress = scrubPreviewProgress ?? progress

            TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !shouldAnimateMotion || previewOnly)) { timeline in
                let _ = timeline.date
                ZStack {
                    driverCanvas(geometry: geometry, progress: effectiveProgress)
                    centerArtworkCap(geometry: geometry)
                }
                .onChange(of: timeline.date) { _, newDate in
                    stepMotion(now: newDate.timeIntervalSinceReferenceDate)
                }
            }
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
            if !reduceAnimation && moveWithMusic {
                spring.kick(strength: 0.95)
            }
        }
        .onChange(of: isPlaying) { _, playing in
            if !playing {
                silentDuration = 0
            }
        }
    }

    // MARK: - Cone Physics Clock

    private func stepMotion(now: TimeInterval) {
        if lastTickTime == 0 {
            lastTickTime = now
            return
        }
        let dt = min(0.05, max(0.001, now - lastTickTime))
        lastTickTime = now

        guard isPlaying, moveWithMusic, !reduceAnimation else {
            spring.step(dt: dt, rest: 0)
            follower.step(dt: dt, target: spring.position)
            return
        }

        let prevSec = elapsedPlaySeconds
        elapsedPlaySeconds += dt

        let heard = Double(sampleBassEnergy?() ?? 0)
        if heard > 0.025 {
            silentDuration = 0
            let kick = beatDetector.feed(heard: heard, dt: dt)
            if kick > 0 {
                spring.kick(strength: kick)
            }
            spring.step(dt: dt, rest: beatDetector.sway)
        } else {
            silentDuration += dt
            if silentDuration > 1.8 {
                if SpeakerBeatDetector.fallbackBeat(from: prevSec, to: elapsedPlaySeconds) {
                    spring.kick(strength: SpeakerBeatDetector.fallbackKick(seconds: elapsedPlaySeconds))
                }
                let breath = SpeakerBeatDetector.fallbackBreath(seconds: elapsedPlaySeconds)
                spring.step(dt: dt, rest: breath)
            } else {
                spring.step(dt: dt, rest: 0)
            }
        }
        follower.step(dt: dt, target: spring.position)
    }

    private func triggerConePunch() {
        if reduceAnimation {
            tapFlashOpacity = 0.26
            withAnimation(.easeOut(duration: 0.26)) {
                tapFlashOpacity = 0
            }
        } else {
            spring.kick(strength: 0.85)
        }
    }

    // MARK: - Metallic Driver Canvas

    private func driverCanvas(geometry: SpeakerDriverGeometry, progress: Double) -> some View {
        let excursion = (reduceAnimation || !moveWithMusic || previewOnly) ? 0.0 : spring.position
        let coneScale = 1.0 + excursion * SpeakerDriverGeometry.coneTravel

        return Canvas { ctx, _ in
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
                // Hex socket slot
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

            // 4. Moving speaker cone (scales gently with bass excursion)
            let coneR = CGFloat(geometry.coneRadius * coneScale)
            let coneRect = CGRect(x: c.x - coneR, y: c.y - coneR, width: coneR * 2, height: coneR * 2)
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

            // Cone finish texture details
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
                        lineWidth: max(0.6, r * 0.004)
                    )
                }
            case .woven:
                // Cross-hatched Kevlar / carbon weave clipped to cone
                ctx.drawLayer { layer in
                    layer.clip(to: Path(ellipseIn: coneRect))
                    let step = max(6.0, coneR * 0.085)
                    var path = Path()
                    var x = c.x - coneR
                    while x <= c.x + coneR {
                        path.move(to: CGPoint(x: x, y: c.y - coneR))
                        path.addLine(to: CGPoint(x: x + coneR * 0.45, y: c.y + coneR))
                        path.move(to: CGPoint(x: x + coneR * 0.45, y: c.y - coneR))
                        path.addLine(to: CGPoint(x: x, y: c.y + coneR))
                        x += step
                    }
                    layer.stroke(path, with: .color(.white.opacity(0.065)), lineWidth: 0.85)
                }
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

            // 5. Curved seek arc along the frame track (skipped in tiny centered preview)
            if !centeredPreview {
                drawSeekArc(in: &ctx, geometry: geometry, progress: progress)
            }
        }
    }

    private func drawSeekArc(in ctx: inout GraphicsContext, geometry: SpeakerDriverGeometry, progress: Double) {
        let c = CGPoint(x: geometry.center.x, y: geometry.center.y)
        let arcR = CGFloat(geometry.arcRadius)
        let trackWidth = max(2.8, CGFloat(geometry.radius) * 0.015)

        // SwiftUI Path.addArc uses 0° at 3 o'clock clockwise, while SpeakerArc uses 0° at 12 o'clock clockwise.
        let startSwift = Angle(degrees: geometry.arc.start - 90.0)
        let endSwift = Angle(degrees: geometry.arc.end - 90.0)
        let curSwift = Angle(degrees: geometry.arc.angle(forProgress: progress) - 90.0)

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

        let kp = geometry.knobPoint(progress: progress)
        let knobR = isScrubbingArc ? trackWidth * 2.15 : trackWidth * 1.55
        let knobRect = CGRect(x: kp.x - knobR, y: kp.y - knobR, width: knobR * 2, height: knobR * 2)
        ctx.fill(
            Path(ellipseIn: knobRect.insetBy(dx: -2, dy: -2)),
            with: .color(.black.opacity(0.45))
        )
        ctx.fill(Path(ellipseIn: knobRect), with: .color(.white))
    }

    // MARK: - Center Circular Dust-Cap Artwork Screen

    private func centerArtworkCap(geometry: SpeakerDriverGeometry) -> some View {
        let screenExcursion = (reduceAnimation || !moveWithMusic || previewOnly) ? 0.0 : follower.position
        let capScale = 1.0 + screenExcursion * (SpeakerDriverGeometry.coneTravel + SpeakerDriverGeometry.screenTravel)
        let capDiameter = max(24.0, CGFloat(geometry.capRadius * 2.0))
        let bezelDiameter = capDiameter * 1.08

        return ZStack {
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
                .shadow(color: .black.opacity(0.58), radius: max(4, capDiameter * 0.08), x: 0, y: 4)

            // Circular artwork display
            Group {
                if let song {
                    SongArtworkView(song: song, size: capDiameter, cornerRadius: capDiameter * 0.5)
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
        .scaleEffect(capScale)
        .position(x: geometry.center.x, y: geometry.center.y)
        .allowsHitTesting(false)
    }
}
