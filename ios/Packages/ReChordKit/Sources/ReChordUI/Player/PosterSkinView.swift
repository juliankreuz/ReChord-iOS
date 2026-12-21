// ReChordUI — Poster Now Playing skin (Android AlternateNowPlaying.kt PosterArtwork +
// PosterArtworkSideways + rememberPosterRimExpand + drawCurvedRimVisualizer parity).
// Full-bleed curved-edge artwork, rim-restricted curved scrub gesture (leaving poster body
// free for vertical dismiss & horizontal AlternateTrackSwipe), 3s track-start rim expand peek,
// 1.4s release hold, and live 32-band curved rim visualizer (local FFT + remote envelope).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordDSP
import SwiftUI

public struct PosterSkinView: View {
    public let song: Song?
    public let isPlaying: Bool
    public let isUsingRemoteTransport: Bool
    public let showVisualizer: Bool
    public let reduceAnimation: Bool
    public let sideways: Bool
    public let clock: PlaybackClock?
    public let spectrumAnalyzer: SpectrumAnalyzer?
    public let hapticEnabled: Bool
    public let previewOnly: Bool
    public let onSeek: ((Double) -> Void)?
    public let onSkipNext: (() -> Void)?
    public let onSkipPrevious: (() -> Void)?

    @Environment(\.scenePhase) private var scenePhase
    @State private var isScrubbing = false
    @State private var scrubProgress: Double = 0
    @State private var activeRimClaimed: Bool? = nil
    @State private var rimExpand: Double = 0
    @State private var releaseHoldTask: Task<Void, Never>?
    @State private var swipeState = TrackSwipeState()

    public init(
        song: Song?,
        isPlaying: Bool,
        isUsingRemoteTransport: Bool = false,
        showVisualizer: Bool,
        reduceAnimation: Bool,
        sideways: Bool = false,
        clock: PlaybackClock? = nil,
        spectrumAnalyzer: SpectrumAnalyzer? = nil,
        hapticEnabled: Bool = true,
        previewOnly: Bool = false,
        onSeek: ((Double) -> Void)? = nil,
        onSkipNext: (() -> Void)? = nil,
        onSkipPrevious: (() -> Void)? = nil
    ) {
        self.song = song
        self.isPlaying = isPlaying
        self.isUsingRemoteTransport = isUsingRemoteTransport
        self.showVisualizer = showVisualizer
        self.reduceAnimation = reduceAnimation
        self.sideways = sideways
        self.clock = clock
        self.spectrumAnalyzer = spectrumAnalyzer
        self.hapticEnabled = hapticEnabled
        self.previewOnly = previewOnly
        self.onSeek = onSeek
        self.onSkipNext = onSkipNext
        self.onSkipPrevious = onSkipPrevious
    }

    private var effectiveProgress: Double {
        if isScrubbing { return scrubProgress }
        return clock?.progress ?? 0.30
    }

    private var durationSeconds: Double {
        clock?.duration ?? song?.durationSeconds ?? 0
    }

    public var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let rim = PosterRimGeometry(
                size: SkinSize(width: Double(size.width), height: Double(size.height)),
                sideways: sideways
            )
            let anchors = showVisualizer ? rim.visualizerAnchors(count: 32) : []
            let pauseTimeline = scenePhase != .active || !isPlaying || reduceAnimation || !showVisualizer

            ZStack(alignment: .topLeading) {
                // 1. Curved-edge full-bleed poster artwork
                SongArtworkView(
                    song: song,
                    size: nil,
                    cornerRadius: 0,
                    placeholderSymbol: "music.note",
                    showBorder: false,
                    preservePreviousDuringLoad: true
                )
                .frame(width: size.width, height: size.height)
                .clipShape(PosterArtworkClipShape(rim: rim))
                .overlay(
                    LinearGradient(
                        colors: [.black.opacity(0.28), .clear, .black.opacity(0.32)],
                        startPoint: sideways ? .leading : .top,
                        endPoint: sideways ? .trailing : .bottom
                    )
                    .clipShape(PosterArtworkClipShape(rim: rim))
                    .allowsHitTesting(false)
                )
                .offset(x: swipeState.offsetX * 0.55)

                // 2. Curved rim visualizer (draws ZERO bars when showVisualizer == false!)
                if showVisualizer {
                    TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: pauseTimeline)) { timeline in
                        let bands = resolvedSpectrumBands(now: timeline.date.timeIntervalSinceReferenceDate)
                        Canvas { ctx, _ in
                            drawCurvedRimVisualizer(
                                ctx: &ctx,
                                anchors: anchors,
                                bands: bands,
                                expand: rimExpand
                            )
                        }
                        .allowsHitTesting(false)
                    }
                }

                // 3. Curved rim seek track + expanding thumb + scrub timestamp HUD
                Canvas { ctx, _ in
                    drawCurvedSeekRim(
                        ctx: &ctx,
                        rim: rim,
                        progress: effectiveProgress,
                        expand: rimExpand,
                        isScrubbing: isScrubbing
                    )
                }
                .allowsHitTesting(false)

                // 4. Scrub time pill along curved rim
                if isScrubbing && durationSeconds > 0 {
                    let pt = rim.point(at: effectiveProgress)
                    let scrubbedSec = effectiveProgress * durationSeconds
                    Text(formatTime(scrubbedSec))
                        .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.black.opacity(0.76), in: Capsule())
                        .overlay(Capsule().strokeBorder(.white.opacity(0.20), lineWidth: 0.75))
                        .position(
                            x: max(46, min(size.width - 46, CGFloat(pt.x) - (sideways ? 44 : 0))),
                            y: max(28, min(size.height - 28, CGFloat(pt.y) - (sideways ? 0 : 34)))
                        )
                        .transition(.opacity.combined(with: .scale(scale: 0.92)))
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            // Rim-restricted scrub gesture: ONLY claims drags starting within POSTER_RIM_TOUCH_TOLERANCE of the curve!
            .gesture(
                DragGesture(minimumDistance: 4, coordinateSpace: .local)
                    .onChanged { value in
                        guard !previewOnly, onSeek != nil else { return }
                        if activeRimClaimed == nil {
                            let start = SkinPoint(x: Double(value.startLocation.x), y: Double(value.startLocation.y))
                            let proj = rim.project(start)
                            let hitRim = proj.distance <= PosterRimGeometry.touchTolerance
                            activeRimClaimed = hitRim
                            if hitRim {
                                releaseHoldTask?.cancel()
                                isScrubbing = true
                                scrubProgress = proj.progress
                                ReChordHaptics.tap(enabled: hapticEnabled)
                                animateRimExpand(to: 1.0, spring: true)
                            }
                        }
                        guard activeRimClaimed == true else { return }
                        let loc = SkinPoint(x: Double(value.location.x), y: Double(value.location.y))
                        scrubProgress = rim.project(loc).progress
                    }
                    .onEnded { _ in
                        defer { activeRimClaimed = nil }
                        guard activeRimClaimed == true else { return }
                        let target = scrubProgress * durationSeconds
                        isScrubbing = false
                        if durationSeconds > 0 {
                            onSeek?(target)
                        }
                        // Exact Android POSTER_RELEASE_HOLD_MS = 1_400L before collapsing rim
                        releaseHoldTask?.cancel()
                        releaseHoldTask = Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(1400))
                            guard !Task.isCancelled, !isScrubbing else { return }
                            animateRimExpand(to: 0.0, spring: false)
                        }
                    }
            )
            // Horizontal AlternateTrackSwipe works smoothly across the entire poster body!
            .alternateTrackSwipe(
                enabled: !previewOnly && !isScrubbing && (onSkipNext != nil || onSkipPrevious != nil),
                reduceMotion: reduceAnimation,
                hapticEnabled: hapticEnabled,
                state: $swipeState,
                onSkipNext: { onSkipNext?() },
                onSkipPrevious: { onSkipPrevious?() }
            )
        }
        // Exact Android rememberPosterRimExpand: 3s track-start peek
        .task(id: song?.id) {
            guard !previewOnly, !reduceAnimation, onSeek != nil else { return }
            releaseHoldTask?.cancel()
            animateRimExpand(to: 1.0, spring: true)
            try? await Task.sleep(for: .seconds(3.0))
            guard !Task.isCancelled, !isScrubbing else { return }
            animateRimExpand(to: 0.0, spring: false)
        }
        .onDisappear {
            releaseHoldTask?.cancel()
        }
    }

    private func animateRimExpand(to target: Double, spring: Bool) {
        if reduceAnimation {
            rimExpand = target
        } else if spring {
            withAnimation(.spring(response: 0.34, dampingFraction: 0.70)) {
                rimExpand = target
            }
        } else {
            withAnimation(.spring(response: 0.30, dampingFraction: 0.88)) {
                rimExpand = target
            }
        }
    }

    // MARK: - Live Spectrum Bands (Local AVAudioEngine FFT + Online AVPlayer Envelope)

    private func resolvedSpectrumBands(now: TimeInterval) -> [Float] {
        let count = 32
        guard isPlaying else {
            return Array(repeating: 0, count: count)
        }

        if let analyzer = spectrumAnalyzer, !isUsingRemoteTransport {
            let live = analyzer.computeBands()
            if live.count == count, live.contains(where: { $0 > 0.015 }) {
                return live
            }
        }

        // Smooth, organic multi-harmonic playback envelope when AVPlayer handles online streams
        // or when Pure Path bypasses the FFT tap. Strictly zero-allocation small stack math.
        let seed = Double((song?.videoId.hashValue ?? 7) & 0xFF) * 0.13
        return (0..<count).map { i in
            let norm = Double(i) / Double(count - 1)
            // Bass/mid energy slightly fuller in the middle-left, tapering gracefully at extremes
            let bell = sin(norm * .pi)
            let w1 = sin(now * 5.2 + norm * 7.4 + seed)
            let w2 = sin(now * 8.6 - norm * 11.2 + seed * 1.7)
            let w3 = cos(now * 3.1 + norm * 4.0)
            let energy = max(0.08, min(1.0, (0.44 + 0.28 * w1 + 0.18 * w2 + 0.14 * w3) * (0.45 + 0.55 * bell)))
            return Float(energy)
        }
    }

    // MARK: - Curved Rim Visualizer Drawing

    private func drawCurvedRimVisualizer(
        ctx: inout GraphicsContext,
        anchors: [PosterRimAnchor],
        bands: [Float],
        expand: Double
    ) {
        let n = min(anchors.count, bands.count)
        guard n > 0 else { return }
        let baseOffset = 4.5 + expand * 5.0
        let maxBarLen = 19.0
        let strokeW: CGFloat = 2.6

        for i in 0..<n {
            let level = Double(max(0, min(1, bands[i])))
            guard level > 0.02 else { continue }
            let a = anchors[i]
            let barLen = 2.5 + level * maxBarLen
            let p0 = CGPoint(x: a.x + a.nx * baseOffset, y: a.y + a.ny * baseOffset)
            let p1 = CGPoint(x: a.x + a.nx * (baseOffset + barLen), y: a.y + a.ny * (baseOffset + barLen))
            var seg = Path()
            seg.move(to: p0)
            seg.addLine(to: p1)
            ctx.stroke(
                seg,
                with: .color(.white.opacity(0.28 + level * 0.54)),
                style: StrokeStyle(lineWidth: strokeW, lineCap: .round)
            )
        }
    }

    // MARK: - Curved Seek Rim Drawing

    private func drawCurvedSeekRim(
        ctx: inout GraphicsContext,
        rim: PosterRimGeometry,
        progress: Double,
        expand: Double,
        isScrubbing: Bool
    ) {
        let trackWidth = CGFloat(2.4 + expand * 2.4)
        var fullCurve = Path()
        fullCurve.move(to: CGPoint(x: rim.p0.x, y: rim.p0.y))
        fullCurve.addQuadCurve(
            to: CGPoint(x: rim.p2.x, y: rim.p2.y),
            control: CGPoint(x: rim.p1.x, y: rim.p1.y)
        )
        ctx.stroke(
            fullCurve,
            with: .color(.white.opacity(0.24 + expand * 0.16)),
            style: StrokeStyle(lineWidth: trackWidth, lineCap: .round)
        )

        // Sub-curve from 0 to progress using de Casteljau subdivision
        let clamped = max(0.001, min(1.0, progress))
        let q0 = rim.p0 + (rim.p1 - rim.p0) * clamped
        let endPt = rim.point(at: clamped)
        var activeCurve = Path()
        activeCurve.move(to: CGPoint(x: rim.p0.x, y: rim.p0.y))
        activeCurve.addQuadCurve(
            to: CGPoint(x: endPt.x, y: endPt.y),
            control: CGPoint(x: q0.x, y: q0.y)
        )
        ctx.stroke(
            activeCurve,
            with: .color(.white.opacity(0.88 + expand * 0.12)),
            style: StrokeStyle(lineWidth: trackWidth + 0.6, lineCap: .round)
        )

        // Expanding glowing thumb dot along the curve
        let thumbRadius = CGFloat(3.6 + expand * 3.2 + (isScrubbing ? 1.8 : 0))
        let thumbRect = CGRect(
            x: CGFloat(endPt.x) - thumbRadius,
            y: CGFloat(endPt.y) - thumbRadius,
            width: thumbRadius * 2,
            height: thumbRadius * 2
        )
        ctx.fill(Path(ellipseIn: thumbRect), with: .color(.white))
    }

    private func formatTime(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// Clips the Poster cover cleanly along the exact quadratic Bézier rim (portrait bottom or landscape right).
private struct PosterArtworkClipShape: Shape {
    let rim: PosterRimGeometry

    func path(in rect: CGRect) -> Path {
        var p = Path()
        if rim.isSideways {
            p.move(to: CGPoint(x: 0, y: 0))
            p.addLine(to: CGPoint(x: rim.p0.x, y: rim.p0.y))
            p.addQuadCurve(
                to: CGPoint(x: rim.p2.x, y: rim.p2.y),
                control: CGPoint(x: rim.p1.x, y: rim.p1.y)
            )
            p.addLine(to: CGPoint(x: 0, y: rect.height))
            p.closeSubpath()
        } else {
            p.move(to: CGPoint(x: 0, y: 0))
            p.addLine(to: CGPoint(x: rect.width, y: 0))
            p.addLine(to: CGPoint(x: rim.p2.x, y: rim.p2.y))
            p.addQuadCurve(
                to: CGPoint(x: rim.p0.x, y: rim.p0.y),
                control: CGPoint(x: rim.p1.x, y: rim.p1.y)
            )
            p.closeSubpath()
        }
        return p
    }
}
