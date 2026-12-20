// ReChordUI — Vinyl Now Playing skin (RecordGeometry parity with Android VinylRecord.kt).
// Oversized spinning grooved disc, 16 finishes, real center artwork label, law-of-cosines groove-tracking
// tonearm, and direct tonearm/platter drag-to-scrub with floating time HUD.
// Vinyl skin concept inspired by Mochy Music (@realidkroo, GPL-3.0).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordLibrary
import SwiftUI

public struct VinylSkinView: View {
    public let song: Song?
    public let isPlaying: Bool
    public let finish: VinylFinish
    public let reduceAnimation: Bool
    public let wholeDisc: Bool
    public let tintSample: ArtworkTintSample
    public let clock: PlaybackClock?
    public let onSeek: ((Double) -> Void)?

    @Environment(\.scenePhase) private var scenePhase
    @State private var isScrubbing = false
    @State private var scrubFraction: CGFloat = 0

    public init(
        song: Song?,
        isPlaying: Bool,
        finish: VinylFinish,
        reduceAnimation: Bool,
        wholeDisc: Bool = false,
        tintSample: ArtworkTintSample = .neutral,
        clock: PlaybackClock? = nil,
        onSeek: ((Double) -> Void)? = nil
    ) {
        self.song = song
        self.isPlaying = isPlaying
        self.finish = finish
        self.reduceAnimation = reduceAnimation
        self.wholeDisc = wholeDisc
        self.tintSample = tintSample
        self.clock = clock
        self.onSeek = onSeek
    }

    private var discColors: (base: Color, groove: Color, sheen: Color, accent: Color) {
        switch finish {
        case .classicBlack:
            return (Color(white: 0.065), Color(white: 0.14), .white.opacity(0.20), Color(white: 0.22))
        case .obsidianGold:
            return (Color(white: 0.06), Color(red: 0.72, green: 0.56, blue: 0.22), Color(red: 0.96, green: 0.82, blue: 0.42).opacity(0.32), Color(red: 0.85, green: 0.68, blue: 0.28))
        case .pearlWhite:
            return (Color(white: 0.90), Color(white: 0.78), .white.opacity(0.45), Color(white: 0.84))
        case .crimsonRuby:
            return (Color(red: 0.38, green: 0.05, blue: 0.10), Color(red: 0.62, green: 0.12, blue: 0.18), .white.opacity(0.24), Color(red: 0.74, green: 0.16, blue: 0.24))
        case .cobaltBlue:
            return (Color(red: 0.06, green: 0.15, blue: 0.40), Color(red: 0.15, green: 0.32, blue: 0.68), .white.opacity(0.24), Color(red: 0.22, green: 0.44, blue: 0.84))
        case .emeraldJade:
            return (Color(red: 0.04, green: 0.24, blue: 0.16), Color(red: 0.10, green: 0.44, blue: 0.28), .white.opacity(0.22), Color(red: 0.16, green: 0.56, blue: 0.38))
        case .amberHoney:
            return (Color(red: 0.48, green: 0.28, blue: 0.05), Color(red: 0.74, green: 0.48, blue: 0.12), .white.opacity(0.28), Color(red: 0.86, green: 0.58, blue: 0.16))
        case .smokedClear:
            return (Color(white: 0.18).opacity(0.72), Color(white: 0.38).opacity(0.45), .white.opacity(0.32), Color(white: 0.50).opacity(0.40))
        case .frostedIce:
            return (Color(red: 0.72, green: 0.84, blue: 0.92).opacity(0.76), .white.opacity(0.42), .white.opacity(0.46), Color(red: 0.84, green: 0.92, blue: 0.98))
        case .roseQuartz:
            return (Color(red: 0.68, green: 0.42, blue: 0.50), Color(red: 0.84, green: 0.62, blue: 0.68), .white.opacity(0.30), Color(red: 0.90, green: 0.70, blue: 0.76))
        case .violetHaze:
            return (Color(red: 0.22, green: 0.12, blue: 0.38), Color(red: 0.42, green: 0.26, blue: 0.66), .white.opacity(0.24), Color(red: 0.52, green: 0.34, blue: 0.76))
        case .midnightSplatter:
            return (Color(red: 0.08, green: 0.10, blue: 0.16), Color(red: 0.28, green: 0.38, blue: 0.62), .white.opacity(0.24), Color(red: 0.44, green: 0.56, blue: 0.82))
        case .goldMetallic:
            return (Color(red: 0.64, green: 0.49, blue: 0.18), Color(red: 0.86, green: 0.71, blue: 0.32), Color(red: 1.0, green: 0.95, blue: 0.75).opacity(0.40), Color(red: 0.95, green: 0.82, blue: 0.44))
        case .silverChrome:
            return (Color(white: 0.62), Color(white: 0.80), .white.opacity(0.50), Color(white: 0.90))
        case .copperBronze:
            return (Color(red: 0.52, green: 0.27, blue: 0.14), Color(red: 0.74, green: 0.44, blue: 0.26), .white.opacity(0.30), Color(red: 0.86, green: 0.56, blue: 0.36))
        case .artworkMatched:
            let base = Color(
                red: max(0.08, tintSample.secondaryRed * 1.1),
                green: max(0.08, tintSample.secondaryGreen * 1.1),
                blue: max(0.09, tintSample.secondaryBlue * 1.1)
            )
            let groove = Color(
                red: min(0.85, tintSample.primaryRed * 2.2),
                green: min(0.85, tintSample.primaryGreen * 2.2),
                blue: min(0.85, tintSample.primaryBlue * 2.2)
            )
            return (base, groove, .white.opacity(0.24), groove.opacity(0.85))
        }
    }

    public var body: some View {
        let shouldSpin = isPlaying && !reduceAnimation && !isScrubbing && scenePhase == .active
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let layout = RecordGeometry.compute(width: w, height: h, wholeDisc: wholeDisc)

            ZStack {
                // Soft elliptical drop shadow under platter (matching Android VinylRecord.kt restShadow)
                Circle()
                    .fill(
                        RadialGradient(
                            stops: [
                                .init(color: .black.opacity(0.68), location: 0.78),
                                .init(color: .black.opacity(0.22), location: 0.90),
                                .init(color: .clear, location: 1.0),
                            ],
                            center: .center,
                            startRadius: 0,
                            endRadius: layout.radius * 1.16
                        )
                    )
                    .frame(width: layout.radius * 2.32, height: layout.radius * 2.32)
                    .position(x: layout.center.x + layout.radius * 0.025, y: layout.center.y + layout.radius * 0.055)

                // Spinning vinyl platter with center artwork label
                TimelineView(.animation(paused: !shouldSpin)) { timeline in
                    let spinDeg: Double = shouldSpin
                        ? (timeline.date.timeIntervalSinceReferenceDate * 36.0).truncatingRemainder(dividingBy: 360.0)
                        : (isScrubbing ? Double(scrubFraction) * 180.0 : 0)
                    vinylPlatter(radius: layout.radius)
                        .rotationEffect(.degrees(spinDeg))
                        .position(layout.center)
                }

                // Isolated clock reader for law-of-cosines groove-tracking tonearm + scrub HUD
                VinylTonearmOverlay(
                    layout: layout,
                    isPlaying: isPlaying,
                    reduceAnimation: reduceAnimation,
                    clock: clock,
                    isScrubbing: $isScrubbing,
                    scrubFraction: $scrubFraction,
                    onSeek: onSeek
                )
            }
            .frame(width: w, height: h)
            .clipped()
        }
    }

    private func vinylPlatter(radius: CGFloat) -> some View {
        let colors = discColors
        let diameter = radius * 2
        // Android VinylRecord.kt center label proportion: `label = radius * 0.516f` -> diameter = radius * 1.032
        let labelDiameter = radius * 1.032
        let spindleSize = max(10, radius * 0.072)

        return ZStack {
            // Wax base
            Circle()
                .fill(
                    RadialGradient(
                        stops: [
                            .init(color: colors.base, location: 0.0),
                            .init(color: colors.groove.opacity(0.55), location: 0.58),
                            .init(color: colors.base, location: 0.86),
                            .init(color: colors.groove.opacity(0.70), location: 1.0),
                        ],
                        center: .center,
                        startRadius: radius * 0.45,
                        endRadius: radius
                    )
                )

            // Subtle finish-specific sheen/texture
            if finish == .goldMetallic || finish == .silverChrome || finish == .copperBronze {
                Circle()
                    .fill(
                        AngularGradient(
                            colors: [
                                colors.base, colors.groove, colors.accent, colors.base,
                                colors.groove, colors.accent, colors.base,
                            ],
                            center: .center
                        )
                    )
                    .opacity(0.65)
            }

            // Concentric micro-grooves + track-break bands (Canvas for crisp 120Hz GPU baking)
            Canvas { context, size in
                let c = CGPoint(x: size.width / 2, y: size.height / 2)
                let r = min(size.width, size.height) / 2
                let grooveStart = r * 0.555
                let grooveEnd = r * 0.968
                let ringCount = 34
                for i in 0..<ringCount {
                    let frac = CGFloat(i) / CGFloat(ringCount - 1)
                    let rr = grooveStart + (grooveEnd - grooveStart) * frac
                    let isBandGap = (i == 9 || i == 19 || i == 27)
                    let rect = CGRect(x: c.x - rr, y: c.y - rr, width: rr * 2, height: rr * 2)
                    let strokeColor: Color = isBandGap
                        ? .black.opacity(0.45)
                        : colors.groove.opacity(i.isMultiple(of: 2) ? 0.30 : 0.14)
                    context.stroke(Path(ellipseIn: rect), with: .color(strokeColor), lineWidth: isBandGap ? 1.5 : 0.7)
                }
            }

            // Static sweeping specular light reflection across the grooves (matching VinylRecord.kt GrooveOverlayCache)
            Circle()
                .fill(
                    AngularGradient(
                        stops: [
                            .init(color: .clear, location: 0.00),
                            .init(color: .black.opacity(0.24), location: 0.10),
                            .init(color: .clear, location: 0.22),
                            .init(color: colors.sheen, location: 0.34),
                            .init(color: .clear, location: 0.44),
                            .init(color: .black.opacity(0.18), location: 0.64),
                            .init(color: colors.sheen.opacity(0.80), location: 0.82),
                            .init(color: .clear, location: 0.92),
                            .init(color: .clear, location: 1.00),
                        ],
                        center: .center
                    )
                )

            // Outer rim highlight
            Circle()
                .stroke(.white.opacity(0.18), lineWidth: 1.2)

            // Center album artwork label (real local OR remote artwork)
            SongArtworkView(
                song: song,
                size: labelDiameter,
                cornerRadius: labelDiameter / 2,
                showBorder: false
            )
            .overlay(
                Circle()
                    .stroke(.black.opacity(0.45), lineWidth: 2)
            )
            .overlay(
                Circle()
                    .stroke(.white.opacity(0.18), lineWidth: 0.75)
                    .padding(1)
            )

            // Inner label ring & spindle hole
            Circle()
                .stroke(.black.opacity(0.35), lineWidth: 1)
                .frame(width: labelDiameter * 0.32, height: labelDiameter * 0.32)

            Circle()
                .fill(Color(white: 0.06))
                .frame(width: spindleSize, height: spindleSize)
                .overlay(
                    Circle()
                        .stroke(
                            LinearGradient(
                                colors: [Color(white: 0.82), Color(white: 0.35)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 1.5
                        )
                )
        }
        .frame(width: diameter, height: diameter)
        .drawingGroup(opaque: false)
    }
}

// MARK: - Exact Android VinylRecord.kt RecordGeometry & Law-of-Cosines Tonearm Math

private struct RecordGeometry {
    let radius: CGFloat
    let center: CGPoint
    let pivot: CGPoint
    let reach: CGFloat
    let outerGrooveRadius: CGFloat
    let innerGrooveRadius: CGFloat

    static func compute(width w: CGFloat, height h: CGFloat, wholeDisc: Bool) -> RecordGeometry {
        let radius: CGFloat = wholeDisc
            ? min(w * 0.405, h * 0.44)
            : min(w * 0.703, h * 0.455)
        let center: CGPoint = wholeDisc
            ? CGPoint(x: max(radius + w * 0.04, w * 0.42), y: h * 0.50)
            : CGPoint(x: w * 0.16, y: h * 0.495)
        let pivot: CGPoint = wholeDisc
            ? CGPoint(x: min(w - 26, center.x + radius * 1.06), y: max(28, center.y - radius * 0.64))
            : CGPoint(x: w * 0.895, y: max(74, h * 0.175))
        let reach: CGFloat = radius * (wholeDisc ? 1.16 : 1.24)
        return RecordGeometry(
            radius: radius,
            center: center,
            pivot: pivot,
            reach: reach,
            outerGrooveRadius: radius * 0.94,
            innerGrooveRadius: radius * 0.57
        )
    }

    /// Computes tonearm rotation degrees (clockwise from straight down) via law of cosines
    /// so the stylus lands on the exact groove corresponding to `progress` (0 = outer rim, 1 = inner run-out).
    func angleDegrees(progress: CGFloat, parked: Bool) -> Double {
        let targetR: CGFloat = parked
            ? radius * 1.08
            : outerGrooveRadius - (outerGrooveRadius - innerGrooveRadius) * min(1, max(0, progress))
        let dx = center.x - pivot.x
        let dy = center.y - pivot.y
        let d = max(1, hypot(dx, dy))
        let r = reach

        // Law of cosines: angle between (pivot->center) and (pivot->stylus)
        let cosBeta = min(1.0, max(-1.0, (d * d + r * r - targetR * targetR) / (2 * d * r)))
        let beta = acos(cosBeta)

        // Vector from pivot to center in screen coords (x right, y down)
        // Downward (+y) is pi/2; clockwise rotation increases angle from +y toward -x.
        let centerAngleFromDown = atan2(-dx, dy) // positive when center is left of pivot
        // Stylus sits on the lower/right side of the disc (smaller angle from straight down than center)
        let armAngleRad = centerAngleFromDown - beta
        let deg = Double(armAngleRad * 180.0 / .pi)
        return min(46.0, max(2.0, deg))
    }

    /// Converts a drag location into normalized groove progress (0 = outer groove, 1 = inner groove).
    func progress(forTouch point: CGPoint) -> CGFloat {
        let dist = hypot(point.x - center.x, point.y - center.y)
        let span = max(1, outerGrooveRadius - innerGrooveRadius)
        let raw = (outerGrooveRadius - dist) / span
        return min(1, max(0, raw))
    }
}

/// Isolated clock consumer driving the tonearm groove tracking & direct drag-to-scrub HUD
/// so 60Hz time ticks never invalidate the vinyl platter artwork.
private struct VinylTonearmOverlay: View {
    let layout: RecordGeometry
    let isPlaying: Bool
    let reduceAnimation: Bool
    let clock: PlaybackClock?
    @Binding var isScrubbing: Bool
    @Binding var scrubFraction: CGFloat
    let onSeek: ((Double) -> Void)?

    private var duration: Double {
        max(0, clock?.duration ?? 0)
    }

    private var progress: CGFloat {
        if isScrubbing { return scrubFraction }
        guard duration > 0, let clock else { return 0.22 }
        return CGFloat(min(1, max(0, clock.currentTime / duration)))
    }

    var body: some View {
        let angle = layout.angleDegrees(progress: progress, parked: !isPlaying && !isScrubbing)

        ZStack(alignment: .topLeading) {
            // Transparent interactive touch surface for direct tonearm/groove scrubbing
            if onSeek != nil {
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 6)
                            .onChanged { value in
                                guard duration > 0 else { return }
                                isScrubbing = true
                                scrubFraction = layout.progress(forTouch: value.location)
                            }
                            .onEnded { value in
                                guard duration > 0, let onSeek else {
                                    isScrubbing = false
                                    return
                                }
                                let frac = layout.progress(forTouch: value.location)
                                isScrubbing = false
                                onSeek(duration * Double(frac))
                            }
                    )
            }

            // Upper-right turntable tonearm pivoting onto the active groove
            TurntableTonearmView(armLength: layout.reach)
                .rotationEffect(.degrees(angle), anchor: UnitPoint(x: 0.5, y: 24.0 / (layout.reach + 24.0)))
                .animation(
                    isScrubbing || reduceAnimation
                        ? .linear(duration: 0.04)
                        : .spring(response: 0.58, dampingFraction: 0.82),
                    value: angle
                )
                .position(x: layout.pivot.x, y: layout.pivot.y + (layout.reach + 24.0) * 0.5 - 24.0)
                .allowsHitTesting(false)

            // Floating translucent monochrome scrub HUD while dragging tonearm/grooves
            if isScrubbing && duration > 0 {
                let targetTime = duration * Double(scrubFraction)
                Text("\(Self.formatTime(targetTime)) / \(Self.formatTime(duration))")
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
    }

    private static func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded(.down))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// Realistic metallic turntable tonearm with gimbal housing, counterweight, tubular arm, and angled headshell.
private struct TurntableTonearmView: View {
    let armLength: CGFloat

    var body: some View {
        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color(white: 0.32), Color(white: 0.14)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: 14, height: 18)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(.white.opacity(0.22), lineWidth: 0.5))

                // Pivot housing centered around y = 24 pt
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [Color(white: 0.82), Color(white: 0.38), Color(white: 0.18)],
                            center: .init(x: 0.35, y: 0.30),
                            startRadius: 2,
                            endRadius: 22
                        )
                    )
                    .frame(width: 34, height: 34)
                    .overlay(Circle().stroke(.white.opacity(0.25), lineWidth: 1))
                    .shadow(color: .black.opacity(0.55), radius: 8, y: 4)
                    .offset(y: -4)

                // Metallic arm tube
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [Color(white: 0.92), Color(white: 0.58), Color(white: 0.80)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: 5.5, height: max(80, armLength - 64))
                    .shadow(color: .black.opacity(0.5), radius: 6, x: 3, y: 4)
                    .offset(y: -10)

                // Angled headshell & cartridge
                ZStack {
                    RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color(white: 0.24), Color(white: 0.10)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(width: 15, height: 28)
                        .overlay(
                            RoundedRectangle(cornerRadius: 3.5)
                                .stroke(.white.opacity(0.28), lineWidth: 0.75)
                        )
                    Capsule()
                        .fill(Color(white: 0.85))
                        .frame(width: 10, height: 2)
                        .offset(x: 9, y: -4)
                }
                .rotationEffect(.degrees(16))
                .offset(x: -4, y: -14)
                .shadow(color: .black.opacity(0.55), radius: 5, y: 3)
            }
        }
        .frame(width: 44, height: armLength + 24, alignment: .top)
    }
}
