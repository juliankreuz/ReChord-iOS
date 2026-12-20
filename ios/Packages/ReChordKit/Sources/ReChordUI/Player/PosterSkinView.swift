// ReChordUI — Poster Now Playing skin (PosterArtwork parity with Android AlternateNowPlaying.kt).
// Full-bleed edge-to-edge cover art clipped by ReChord's signature curved parabolic bottom edge,
// with curved rim progress scrubber, inset tangent-rotated timestamps, and outward curved spectrum bars.
// Poster skin concept inspired by Mochy Music (@realidkroo, GPL-3.0).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordDSP
import SwiftUI

public struct PosterSkinView: View {
    public let song: Song?
    public let isPlaying: Bool
    public let spectrum: SpectrumAnalyzer
    public let reduceAnimation: Bool
    public let showVisualizer: Bool
    public let showTotalDuration: Bool
    public let clock: PlaybackClock?
    public let lyrics: LyricsResult?
    public let lyricsOffsetMs: Int64
    public let onSeek: ((Double) -> Void)?
    public let onSpectrumActiveChange: ((Bool) -> Void)?

    @Environment(\.scenePhase) private var scenePhase
    @State private var bands: [Float] = Array(repeating: 0.06, count: 32)
    @State private var isScrubbing = false
    @State private var scrubFraction: CGFloat = 0

    public init(
        song: Song?,
        isPlaying: Bool,
        spectrum: SpectrumAnalyzer,
        reduceAnimation: Bool,
        showVisualizer: Bool = true,
        showTotalDuration: Bool = false,
        clock: PlaybackClock? = nil,
        lyrics: LyricsResult? = nil,
        lyricsOffsetMs: Int64 = 0,
        onSeek: ((Double) -> Void)? = nil,
        onSpectrumActiveChange: ((Bool) -> Void)? = nil
    ) {
        self.song = song
        self.isPlaying = isPlaying
        self.spectrum = spectrum
        self.reduceAnimation = reduceAnimation
        self.showVisualizer = showVisualizer
        self.showTotalDuration = showTotalDuration
        self.clock = clock
        self.lyrics = lyrics
        self.lyricsOffsetMs = lyricsOffsetMs
        self.onSeek = onSeek
        self.onSpectrumActiveChange = onSpectrumActiveChange
    }

    public var body: some View {
        let activeViz = showVisualizer && isPlaying && !reduceAnimation && scenePhase == .active
        let footerHeight: CGFloat = 34

        GeometryReader { geo in
            let size = geo.size
            ZStack(alignment: .top) {
                // Full-bleed edge-to-edge album artwork clipped with Android's exact parabolic Poster mask
                SongArtworkView(
                    song: song,
                    size: nil,
                    cornerRadius: 0,
                    showBorder: false
                )
                .frame(width: size.width, height: size.height)
                .clipShape(PosterMaskShape(footerHeight: footerHeight))
                .overlay(
                    // Subtle top status-bar gradient scrim for readability over bright album covers
                    LinearGradient(
                        colors: [.black.opacity(0.42), .clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 88),
                    alignment: .top
                )

                // Outward curved rim visualizer + curved progress scrubber (isolated clock read)
                PosterCurvedRimOverlay(
                    size: size,
                    footerHeight: footerHeight,
                    clock: clock,
                    bands: bands,
                    activeViz: activeViz,
                    showTotalDuration: showTotalDuration,
                    isScrubbing: $isScrubbing,
                    scrubFraction: $scrubFraction,
                    onSeek: onSeek
                )
            }
        }
        .onChange(of: activeViz, initial: true) { _, running in
            onSpectrumActiveChange?(running)
            if !running {
                bands = Array(repeating: 0.06, count: spectrum.bandCount)
            }
        }
        .onDisappear {
            onSpectrumActiveChange?(false)
        }
        .task(id: activeViz) {
            guard activeViz else { return }
            while !Task.isCancelled {
                bands = spectrum.computeBands()
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
    }
}

/// Exact SwiftUI port of Android `addPosterMask` / `posterRimPoint` from `AlternateNowPlaying.kt`:
/// `y(t) = coverH * 0.95 - coverH * 0.33 * t^2` (sweeps smoothly up from bottom-left to mid-right).
public struct PosterMaskShape: Shape {
    public let footerHeight: CGFloat

    public init(footerHeight: CGFloat = 34) {
        self.footerHeight = footerHeight
    }

    public static func rimPoint(in coverSize: CGSize, fraction t: CGFloat) -> CGPoint {
        let clamped = min(1, max(0, t))
        let x = coverSize.width * clamped
        let y = coverSize.height * 0.95 - coverSize.height * 0.33 * clamped * clamped
        return CGPoint(x: x, y: y)
    }

    public static func rimTangentAngle(in coverSize: CGSize, fraction t: CGFloat) -> Angle {
        let clamped = min(1, max(0, t))
        let dx = max(1, coverSize.width)
        // Derivative of y(t) = coverH * (0.95 - 0.33 * t^2) is dy/dt = -0.66 * coverH * t
        let dy = -0.66 * coverSize.height * clamped
        return .radians(Double(atan2(dy, dx)))
    }

    public func path(in rect: CGRect) -> Path {
        let coverH = max(1, rect.height - footerHeight)
        let coverSize = CGSize(width: rect.width, height: coverH)
        let leftY = Self.rimPoint(in: coverSize, fraction: 0).y
        let rightY = Self.rimPoint(in: coverSize, fraction: 1).y
        let midCtrlY = coverH * 0.95 - coverH * 0.11

        var path = Path()
        path.move(to: CGPoint(x: 0, y: leftY))
        path.addCurve(
            to: CGPoint(x: rect.width, y: rightY),
            control1: CGPoint(x: rect.width / 3.0, y: leftY),
            control2: CGPoint(x: rect.width * 2.0 / 3.0, y: midCtrlY)
        )
        path.addLine(to: CGPoint(x: rect.width, y: 0))
        path.addLine(to: CGPoint(x: 0, y: 0))
        path.closeSubpath()
        return path
    }
}

/// Isolated leaf view reading `clock` so 60Hz progress updates never invalidate the full-bleed cover image.
private struct PosterCurvedRimOverlay: View {
    let size: CGSize
    let footerHeight: CGFloat
    let clock: PlaybackClock?
    let bands: [Float]
    let activeViz: Bool
    let showTotalDuration: Bool
    @Binding var isScrubbing: Bool
    @Binding var scrubFraction: CGFloat
    let onSeek: ((Double) -> Void)?

    private var duration: Double {
        max(0, clock?.duration ?? 0)
    }

    private var currentProgress: CGFloat {
        if isScrubbing { return scrubFraction }
        guard duration > 0, let clock else { return 0 }
        return CGFloat(min(1, max(0, clock.currentTime / duration)))
    }

    var body: some View {
        let coverSize = CGSize(width: size.width, height: max(1, size.height - footerHeight))
        let gap: CGFloat = 10
        // Generous inset so curved timestamps sit comfortably inside screen bounds with zero edge clipping
        let horizontalInset: CGFloat = max(56, size.width * 0.16)
        let progress = currentProgress
        let elapsedSeconds = duration * Double(progress)
        let remainingSeconds = max(0, duration - elapsedSeconds)

        ZStack {
            Canvas { context, canvasSize in
                let cover = CGSize(width: canvasSize.width, height: max(1, canvasSize.height - footerHeight))
                let samples = 56
                let xStart = horizontalInset
                let xEnd = max(xStart + 1, canvasSize.width - horizontalInset)

                func arcPoint(at u: CGFloat) -> CGPoint {
                    let x = xStart + (xEnd - xStart) * u
                    let frac = x / max(1, cover.width)
                    let p = PosterMaskShape.rimPoint(in: cover, fraction: frac)
                    return CGPoint(x: p.x, y: p.y + gap)
                }

                // 1. Outward-radiating curved rim visualizer bars (matching Android drawCurvedRimVisualizer)
                let barCount = bands.count
                if barCount > 0 {
                    let maxBarLen: CGFloat = 15
                    let baseOffset: CGFloat = 7
                    for i in 0..<barCount {
                        let u = CGFloat(i) / CGFloat(max(1, barCount - 1))
                        let p = arcPoint(at: u)
                        let pPrev = arcPoint(at: max(0, u - 0.015))
                        let pNext = arcPoint(at: min(1, u + 0.015))
                        let tx = pNext.x - pPrev.x
                        let ty = pNext.y - pPrev.y
                        let len = max(0.001, hypot(tx, ty))
                        // Outward normal pointing downward-right away from artwork
                        let nx = -ty / len
                        let ny = tx / len
                        let level = CGFloat(activeViz ? bands[i] : 0.05)
                        let barLen = 2.2 + level * maxBarLen
                        let start = CGPoint(x: p.x + nx * baseOffset, y: p.y + ny * baseOffset)
                        let end = CGPoint(x: start.x + nx * barLen, y: start.y + ny * barLen)
                        var barPath = Path()
                        barPath.move(to: start)
                        barPath.addLine(to: end)
                        context.stroke(
                            barPath,
                            with: .color(.white.opacity(Double(min(0.75, 0.22 + level * 0.48)))),
                            style: StrokeStyle(lineWidth: 2.4, lineCap: .round)
                        )
                    }
                }

                // 2. Full curved rim track
                var fullPath = Path()
                for i in 0...samples {
                    let pt = arcPoint(at: CGFloat(i) / CGFloat(samples))
                    if i == 0 { fullPath.move(to: pt) } else { fullPath.addLine(to: pt) }
                }
                let lineWidth: CGFloat = isScrubbing ? 6.5 : 3.5
                context.stroke(
                    fullPath,
                    with: .color(.white.opacity(0.32)),
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )

                // 3. Played portion of curved rim track
                if progress > 0.001 {
                    var playedPath = Path()
                    let playedSteps = max(2, Int((CGFloat(samples) * progress).rounded(.up)))
                    for i in 0...playedSteps {
                        let u = min(progress, CGFloat(i) / CGFloat(samples))
                        let pt = arcPoint(at: u)
                        if i == 0 { playedPath.move(to: pt) } else { playedPath.addLine(to: pt) }
                    }
                    context.stroke(
                        playedPath,
                        with: .color(.white.opacity(0.95)),
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                    )
                }
            }

            // Tangent-rotated, safely inset elapsed & remaining/total timestamps beside curved rim ends
            if duration > 0 {
                let leftFrac = (horizontalInset * 0.54) / max(1, size.width)
                let rightFrac = (size.width - horizontalInset * 0.54) / max(1, size.width)
                let leftPt = PosterMaskShape.rimPoint(in: coverSize, fraction: leftFrac)
                let rightPt = PosterMaskShape.rimPoint(in: coverSize, fraction: rightFrac)
                let leftAngle = PosterMaskShape.rimTangentAngle(in: coverSize, fraction: leftFrac)
                let rightAngle = PosterMaskShape.rimTangentAngle(in: coverSize, fraction: rightFrac)

                Text(Self.formatTime(elapsedSeconds))
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.70))
                    .rotationEffect(leftAngle)
                    .position(x: max(26, horizontalInset * 0.52), y: leftPt.y + gap)

                Text(showTotalDuration ? Self.formatTime(duration) : "-\(Self.formatTime(remainingSeconds))")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.70))
                    .rotationEffect(rightAngle)
                    .position(x: min(size.width - 28, size.width - horizontalInset * 0.52), y: rightPt.y + gap)
            }
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 4)
                .onChanged { value in
                    guard duration > 0, onSeek != nil else { return }
                    let xStart = horizontalInset
                    let span = max(1, size.width - horizontalInset * 2)
                    let frac = min(1, max(0, (value.location.x - xStart) / span))
                    isScrubbing = true
                    scrubFraction = frac
                }
                .onEnded { value in
                    guard duration > 0, let onSeek else {
                        isScrubbing = false
                        return
                    }
                    let xStart = horizontalInset
                    let span = max(1, size.width - horizontalInset * 2)
                    let frac = min(1, max(0, (value.location.x - xStart) / span))
                    isScrubbing = false
                    onSeek(duration * Double(frac))
                }
        )
    }

    private static func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded(.down))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
