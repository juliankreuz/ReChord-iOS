// ReChordUI — Concert-poster expressive kinetic lyrics & expressive title renderer
// matching Android PosterExpressiveLyrics.kt + PlayerLyrics.kt PosterLyricSpotlight:
// - Dynamic max-fit concert-poster typography (`posterMaxBaseSp`, 1.55x emphasized short word,
//   DP balanced wrapping, binary-search max-fit inside the available lyrics stage)
// - Staggered per-word enter (560 ms, 65 ms stagger, rise 0.55x, scale 0.94->1.0, blur 10->0)
//   and exit (460 ms, 40 ms stagger, drift -0.9x, scale 1.0->1.08, blur 0->12)
// - Active word/character horizontal sweep (dimAlpha 0.32 -> 1.0), emphasized-word growth,
//   kinetic rise wave (0.07x), zoom wave (+3.5%) + held-note swell (+7%), and soft vocal glow
// - Concurrent 2nd-voice / duet auto-shrink stacking (`stackFitScale`)
// - Bobbing 3-dot instrumental interlude countdown (>= 4,000 ms gaps)
// - Giant mixed-scale `PosterExpressiveTitleView` fallback when synced lyrics are unavailable.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordLibrary
import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

// MARK: - Poster Expressive Lyrics View (Android PosterLyricSpotlight + PosterExpressiveLyrics Parity)

public struct PosterExpressiveLyricsView: View {
    public let songTitle: String
    public let tintSample: ArtworkTintSample?
    public let clock: PlaybackClock
    public let lyrics: LyricsResult
    public let subLines: [LyricLine]?
    public let subAlpha: Double
    public let displayedLines: [LyricLine]?
    public let offsetMs: Int64
    public let isPlaying: Bool
    public let interactive: Bool
    public let blurUnfocused: Bool
    public let reduceMotion: Bool
    public let reduceBlur: Bool
    public let hapticEnabled: Bool
    public let onSeek: ((Double) -> Void)?
    public let onOpenLyrics: () -> Void

    @Environment(\.scenePhase) private var scenePhase

    public init(
        songTitle: String = "",
        tintSample: ArtworkTintSample? = nil,
        clock: PlaybackClock,
        lyrics: LyricsResult,
        subLines: [LyricLine]? = nil,
        subAlpha: Double = 0.56,
        displayedLines: [LyricLine]? = nil,
        offsetMs: Int64 = 0,
        isPlaying: Bool = true,
        interactive: Bool = true,
        blurUnfocused: Bool = true,
        reduceMotion: Bool = false,
        reduceBlur: Bool = false,
        hapticEnabled: Bool = true,
        onSeek: ((Double) -> Void)? = nil,
        onOpenLyrics: @escaping () -> Void
    ) {
        self.songTitle = songTitle
        self.tintSample = tintSample
        self.clock = clock
        self.lyrics = lyrics
        self.subLines = subLines
        self.subAlpha = subAlpha
        self.displayedLines = displayedLines
        self.offsetMs = offsetMs
        self.isPlaying = isPlaying
        self.interactive = interactive
        self.blurUnfocused = blurUnfocused
        self.reduceMotion = reduceMotion
        self.reduceBlur = reduceBlur
        self.hapticEnabled = hapticEnabled
        self.onSeek = onSeek
        self.onOpenLyrics = onOpenLyrics
    }

    /// Exact Android `lerp(LocalPlayerAccent.current, Color.White, 0.66f)` concert-poster ink color.
    private var inkColor: Color {
        guard let tint = tintSample else { return .white }
        let mix = 0.66
        return Color(
            red: tint.primaryRed + (1.0 - tint.primaryRed) * mix,
            green: tint.primaryGreen + (1.0 - tint.primaryGreen) * mix,
            blue: tint.primaryBlue + (1.0 - tint.primaryBlue) * mix
        )
    }

    public var body: some View {
        let entries = PosterExpressiveMath.prepareLines(
            lines: lyrics.lines,
            subLines: subLines,
            subAlpha: subAlpha
        )
        let timed = entries.contains { $0.line.timeMs > 0 || $0.line.isWordSynced || $0.line.sungUntilMs != nil }

        GeometryReader { geo in
            let stageW = max(1, geo.size.width)
            let stageH = max(1, geo.size.height)
            let maxBase = PosterExpressiveMath.maxBaseFontSize(width: Double(stageW), height: Double(stageH))

            ZStack(alignment: .leading) {
                if entries.isEmpty {
                    if !songTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        PosterExpressiveTitleView(
                            text: songTitle,
                            baseSize: maxBase,
                            color: inkColor,
                            reduceMotion: reduceMotion
                        )
                    }
                } else if !interactive || !timed {
                    staticPosterFallback(
                        entries: entries,
                        stageWidth: stageW,
                        stageHeight: stageH,
                        maxBase: maxBase
                    )
                } else {
                    PosterTimedStage(
                        entries: entries,
                        clock: clock,
                        offsetMs: offsetMs,
                        isPlaying: isPlaying,
                        sceneActive: scenePhase == .active,
                        inkColor: inkColor,
                        stageSize: CGSize(width: stageW, height: stageH),
                        maxBaseSize: maxBase,
                        reduceMotion: reduceMotion,
                        reduceBlur: reduceBlur || !blurUnfocused
                    )
                }
            }
            .frame(width: stageW, height: stageH, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture {
                ReChordHaptics.tap(enabled: hapticEnabled)
                onOpenLyrics()
            }
        }
    }

    @ViewBuilder
    private func staticPosterFallback(
        entries: [PosterLineEntry],
        stageWidth: CGFloat,
        stageHeight: CGFloat,
        maxBase: Double
    ) -> some View {
        let posMs = ReChordSafeMath.saturatingAdd(
            ReChordSafeMath.safeRoundedInt64(clock.currentTime * 1000.0, min: 0, max: 86_400_000 * 7),
            offsetMs
        )
        let activeIdx = max(0, PosterExpressiveMath.lastAtOrBefore(entries.map(\.line.timeMs), at: posMs))
        let current = entries[min(activeIdx, entries.count - 1)]
        let next = (activeIdx + 1 < entries.count) ? entries[activeIdx + 1] : nil
        let fontSize = min(30, max(18, maxBase * 0.45))
        let subFontSize = min(18, max(13, fontSize * 0.56))

        VStack(alignment: .leading, spacing: 6) {
            Text(current.line.text)
                .font(.system(size: fontSize, weight: .bold))
                .tracking(-fontSize * 0.03)
                .foregroundStyle(inkColor)
                .lineLimit(3)
                .frame(maxWidth: stageWidth, alignment: .leading)

            if let subText = current.subText, !subText.isEmpty {
                Text(subText)
                    .font(.system(size: subFontSize, weight: .semibold))
                    .tracking(-subFontSize * 0.02)
                    .foregroundStyle(inkColor.opacity(current.subAlpha))
                    .lineLimit(2)
                    .frame(maxWidth: stageWidth, alignment: .leading)
            }

            if let next {
                Text(next.line.text)
                    .font(.system(size: max(14, fontSize * 0.62), weight: .semibold))
                    .foregroundStyle(inkColor.opacity(0.42))
                    .lineLimit(2)
                    .frame(maxWidth: stageWidth, alignment: .leading)
                    .padding(.top, current.subText == nil ? 0 : 2)
            }
        }
        .frame(width: stageWidth, height: stageHeight, alignment: .center)
    }
}

// MARK: - Giant Mixed-Scale Poster Title Fallback (Android PosterExpressiveTitle Parity)

public struct PosterExpressiveTitleView: View {
    public let text: String
    public let baseSize: Double
    public let color: Color
    public let reduceMotion: Bool

    @State private var appeared = false

    public init(text: String, baseSize: Double, color: Color, reduceMotion: Bool = false) {
        self.text = text
        self.baseSize = baseSize
        self.color = color
        self.reduceMotion = reduceMotion
    }

    public var body: some View {
        let words = PosterExpressiveMath.splitPosterTokens(text)
        let scales = PosterExpressiveMath.wordScales(for: words)
        let isRtl = PosterExpressiveMath.isRtlText(text)

        GeometryReader { geo in
            let layout = PosterMeasuredLayout.measureTitle(
                words: words,
                scales: scales,
                maxBase: baseSize,
                maxWidth: Double(geo.size.width),
                maxHeight: Double(geo.size.height),
                side: isRtl ? .right : .left
            )
            let topY = max(0, (Double(geo.size.height) - layout.totalHeight) * 0.5)

            ZStack(alignment: .topLeading) {
                ForEach(Array(layout.cells.enumerated()), id: \.offset) { idx, cell in
                    let show = reduceMotion || appeared
                    Text(cell.text)
                        .font(.system(size: cell.fontSize, weight: .bold))
                        .tracking(-cell.fontSize * 0.035)
                        .foregroundStyle(color)
                        .fixedSize()
                        .position(
                            x: cell.x + cell.width * 0.5,
                            y: topY + cell.y + cell.height * 0.5 + (show ? 0 : 28)
                        )
                        .opacity(show ? 1.0 : 0.0)
                        .animation(
                            reduceMotion
                                ? nil
                                : .spring(response: 0.48, dampingFraction: 0.78).delay(Double(idx) * 0.055),
                            value: appeared
                        )
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
        .task(id: text) {
            if reduceMotion {
                appeared = true
            } else {
                appeared = false
                try? await Task.sleep(for: .milliseconds(16))
                guard !Task.isCancelled else { return }
                appeared = true
            }
        }
    }
}

// MARK: - 60Hz Timed Expressive Lyrics Stage

private struct PosterTimedStage: View {
    let entries: [PosterLineEntry]
    let clock: PlaybackClock
    let offsetMs: Int64
    let isPlaying: Bool
    let sceneActive: Bool
    let inkColor: Color
    let stageSize: CGSize
    let maxBaseSize: Double
    let reduceMotion: Bool
    let reduceBlur: Bool

    @State private var cachedEntries: [PosterLineEntry] = []
    @State private var cachedModel: PosterTimelineModel? = nil

    private var activeModel: PosterTimelineModel {
        if let cachedModel, cachedEntries == entries {
            return cachedModel
        }
        return PosterTimelineModel(entries: entries)
    }

    var body: some View {
        let model = activeModel
        let paused = !sceneActive || !isPlaying

        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: paused)) { frame in
            let nowMs = ReChordSafeMath.saturatingAdd(
                ReChordSafeMath.safeRoundedInt64(clock.currentTime * 1000.0, min: 0, max: 86_400_000 * 7),
                offsetMs
            )
            let wallMs = frame.date.timeIntervalSinceReferenceDate * 1000.0
            stageContent(model: model, nowMs: nowMs, wallMs: wallMs)
        }
        .onAppear {
            if cachedEntries != entries || cachedModel == nil {
                cachedEntries = entries
                cachedModel = PosterTimelineModel(entries: entries)
            }
        }
        .onChange(of: entries) { _, updated in
            cachedEntries = updated
            cachedModel = PosterTimelineModel(entries: updated)
        }
    }

    @ViewBuilder
    private func stageContent(model: PosterTimelineModel, nowMs: Int64, wallMs: Double) -> some View {
        let shown = PosterExpressiveMath.lastAtOrBefore(model.enterAts, at: nowMs)
        let activeInterlude = model.interludes.first { nowMs >= $0.startMs && nowMs < $0.endMs }

        ZStack(alignment: .topLeading) {
            if let interlude = activeInterlude {
                PosterInterludeCountdownRow(
                    interlude: interlude,
                    nowMs: nowMs,
                    wallMs: wallMs,
                    color: inkColor,
                    baseSize: maxBaseSize,
                    reduceMotion: reduceMotion,
                    allowGlow: !reduceBlur && !reduceMotion
                )
                .frame(width: stageSize.width, height: stageSize.height, alignment: alignmentForSide(interlude.side))
            }

            if shown >= 0 {
                let firstIdx = firstVisibleIndex(model: model, shown: shown, nowMs: nowMs)
                let visibleIndices = Array(firstIdx...shown)
                let chains = buildOverlapChains(indices: visibleIndices, overlaps: model.overlaps)

                ForEach(Array(chains.enumerated()), id: \.offset) { _, chain in
                    renderChain(chain: chain, model: model, nowMs: nowMs)
                }
            }
        }
        .frame(width: stageSize.width, height: stageSize.height, alignment: .topLeading)
    }

    private func firstVisibleIndex(model: PosterTimelineModel, shown: Int, nowMs: Int64) -> Int {
        if reduceMotion { return shown }
        var f = shown
        while f > 0 {
            guard let exit = model.exitAts[f - 1] else { break }
            let wordCount = max(1, model.timedWords[f - 1].count)
            let goneAt = exit
                + Int64(Double(wordCount + 1) * PosterExpressiveMath.exitStaggerMs)
                + Int64(PosterExpressiveMath.exitDurationMs)
            if nowMs >= goneAt { break }
            f -= 1
        }
        return f
    }

    private func buildOverlapChains(indices: [Int], overlaps: [Bool]) -> [[Int]] {
        var chains: [[Int]] = []
        var cursor = 0
        while cursor < indices.count {
            var group = [indices[cursor]]
            while cursor + 1 < indices.count
                && indices[cursor] < overlaps.count
                && overlaps[indices[cursor]]
                && indices[cursor + 1] == indices[cursor] + 1 {
                cursor += 1
                group.append(indices[cursor])
            }
            chains.append(group)
            cursor += 1
        }
        return chains
    }

    @ViewBuilder
    private func renderChain(chain: [Int], model: PosterTimelineModel, nowMs: Int64) -> some View {
        let layouts: [PosterMeasuredLayout] = chain.map { idx in
            PosterMeasuredLayout.measureLine(
                words: model.timedWords[idx],
                subText: entries[idx].subText,
                subAlpha: entries[idx].subAlpha,
                maxBase: maxBaseSize,
                maxWidth: Double(stageSize.width),
                maxHeight: Double(stageSize.height),
                side: model.sides[idx]
            )
        }
        let stackGap = 10.0
        let heights = layouts.map(\.totalHeight)
        let holds: [Double] = chain.enumerated().map { pos, idx in
            let enterHold: Double
            if pos == 0 || reduceMotion {
                enterHold = nowMs >= model.enterAts[idx] ? 1.0 : 0.0
            } else {
                enterHold = PosterExpressiveMath.easeOutCubic(
                    Double(nowMs - model.enterAts[idx]) / PosterExpressiveMath.enterDurationMs
                )
            }
            let exitHold: Double
            if let exit = model.exitAts[idx] {
                if reduceMotion {
                    exitHold = nowMs < exit ? 1.0 : 0.0
                } else {
                    exitHold = 1.0 - PosterExpressiveMath.smootherstep(
                        Double(nowMs - exit) / PosterExpressiveMath.exitDurationMs
                    )
                }
            } else {
                exitHold = 1.0
            }
            return max(0.0, min(1.0, enterHold * exitHold))
        }
        let fitScale = chain.count == 1
            ? 1.0
            : PosterExpressiveMath.stackFitScale(
                heights: heights,
                holds: holds,
                gap: stackGap,
                containerHeight: Double(stageSize.height)
            )

        let totalScaled: Double = {
            if chain.count == 1 { return heights[0] }
            var total = 0.0
            var active = 0
            for k in chain.indices where holds[k] > 0.001 {
                if active > 0 { total += stackGap * holds[k] * fitScale }
                total += heights[k] * holds[k] * fitScale
                active += 1
            }
            return total
        }()
        let baseTop = max(0.0, (Double(stageSize.height) - totalScaled) * 0.5)

        ForEach(Array(chain.enumerated()), id: \.element) { pos, idx in
            let layout = layouts[pos]
            let yOffset: Double = {
                if chain.count == 1 {
                    return max(0.0, (Double(stageSize.height) - layout.totalHeight) * 0.5)
                }
                var y = baseTop
                for k in 0..<pos {
                    y += (heights[k] + stackGap) * holds[k] * fitScale
                }
                let maxTop = max(0.0, Double(stageSize.height) - heights[pos] * fitScale)
                return min(maxTop, max(0.0, y))
            }()
            let anchorX: UnitPoint = {
                switch model.sides[idx] {
                case .left: return .topLeading
                case .center: return .top
                case .right: return .topTrailing
                }
            }()

            PosterAnimatedLineBlock(
                layout: layout,
                enterAt: model.enterAts[idx],
                exitAt: model.exitAts[idx],
                nowMs: nowMs,
                isPlaying: isPlaying,
                color: inkColor,
                dimAlpha: layout.subText != nil ? 0.46 : 0.32,
                reduceMotion: reduceMotion,
                reduceBlur: reduceBlur
            )
            .frame(width: stageSize.width, height: max(1, layout.totalHeight), alignment: .topLeading)
            .scaleEffect(fitScale, anchor: anchorX)
            .offset(y: yOffset)
        }
    }

    private func alignmentForSide(_ side: PosterLineSide) -> Alignment {
        switch side {
        case .left: return .leading
        case .center: return .center
        case .right: return .trailing
        }
    }
}

// MARK: - Per-Word Animated Line Block (Staggered Enter/Exit + Sweep + Kinetic Wave + Glow)

private struct PosterAnimatedLineBlock: View {
    let layout: PosterMeasuredLayout
    let enterAt: Int64
    let exitAt: Int64?
    let nowMs: Int64
    let isPlaying: Bool
    let color: Color
    let dimAlpha: Double
    let reduceMotion: Bool
    let reduceBlur: Bool

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(layout.cells.enumerated()), id: \.offset) { order, cell in
                let rawEnter = PosterExpressiveMath.wordEnterProgress(
                    order: order,
                    timeMs: nowMs,
                    enterAt: enterAt,
                    reduceMotion: reduceMotion
                )
                let rawExit = PosterExpressiveMath.wordExitProgress(
                    order: order,
                    timeMs: nowMs,
                    exitAt: exitAt,
                    reduceMotion: reduceMotion
                )
                // When paused on an entered line, settle enter/exit cleanly so the top primary script
                // never freezes half-entered with heavy blur while the sub-line underneath looks sharp.
                let settledPaused = !isPlaying && nowMs >= enterAt && (exitAt == nil || nowMs < (exitAt ?? Int64.max))
                let enter = settledPaused ? 1.0 : rawEnter
                let exit = settledPaused ? 0.0 : rawExit
                let alpha = max(0.0, min(1.0, enter * (1.0 - exit)))

                if alpha > 0.005 {
                    let wordStart = cell.startMs
                    let wordEnd = cell.endMs
                    let span = max(1.0, Double(wordEnd - wordStart))
                    let through = max(0.0, min(1.0, Double(nowMs - wordStart) / span))

                    // Emphasized word dynamically grows from rest (1/scale) to 1.0 as sung
                    let emphasisScale: Double = cell.restScale >= 1.0
                        ? 1.0
                        : cell.restScale + (1.0 - cell.restScale) * PosterExpressiveMath.wordGrowProgress(
                            startMs: wordStart,
                            endMs: wordEnd,
                            timeMs: nowMs
                        )

                    // Active kinetic wave, held-note swell, and vocal glow (exact Android equations)
                    let active = PosterExpressiveMath.smootherstep(through / 0.15)
                        * (1.0 - PosterExpressiveMath.smootherstep(Double(nowMs - wordEnd) / PosterExpressiveMath.activeFadeMs))
                    let hold = PosterExpressiveMath.smoothstep((span / Double(max(1, cell.sungLength)) - 140.0) / 200.0)
                    let swell = reduceMotion
                        ? 0.0
                        : hold * PosterExpressiveMath.smootherstep(through / 0.20)
                            * PosterExpressiveMath.smootherstep((1.0 - through) / 0.12)
                    let riseWave = reduceMotion ? 0.0 : PosterExpressiveMath.smootherstep(through / 0.85)
                    let kineticWave = reduceMotion
                        ? 0.0
                        : sin(through * .pi) * active

                    let activeLift = (riseWave * 0.07 + kineticWave * 0.025 + swell * 0.02) * cell.fontSize
                    let activeZoom = 1.0 + kineticWave * 0.035 + swell * 0.07
                    let enterExitZoom = reduceMotion ? 1.0 : (0.94 + 0.06 * enter) * (1.0 + 0.08 * exit)
                    let totalScale = emphasisScale * activeZoom * enterExitZoom

                    let enterExitY = (1.0 - enter) * cell.fontSize * 0.55 - exit * exit * cell.fontSize * 0.90
                    let blurRadius: Double = (reduceBlur || reduceMotion)
                        ? 0.0
                        : (1.0 - enter) * 10.0 + exit * 12.0
                    let glowStrength: Double = (reduceBlur || reduceMotion)
                        ? 0.0
                        : max(0.0, min(1.0, active * 0.72 + swell * 0.60))

                    wordView(
                        cell: cell,
                        through: through,
                        glowStrength: glowStrength
                    )
                    .scaleEffect(totalScale, anchor: .bottomLeading)
                    .blur(radius: blurRadius > 0.5 ? blurRadius : 0)
                    .opacity(alpha)
                    .position(
                        x: cell.x + cell.width * 0.5,
                        y: cell.y + cell.height * 0.5 + enterExitY - activeLift
                    )
                }
            }

            if let subText = layout.subText, !subText.isEmpty {
                let subOrder = layout.cells.count
                let rawEnter = PosterExpressiveMath.wordEnterProgress(
                    order: subOrder,
                    timeMs: nowMs,
                    enterAt: enterAt,
                    reduceMotion: reduceMotion
                )
                let rawExit = PosterExpressiveMath.wordExitProgress(
                    order: subOrder,
                    timeMs: nowMs,
                    exitAt: exitAt,
                    reduceMotion: reduceMotion
                )
                let settledPaused = !isPlaying && nowMs >= enterAt && (exitAt == nil || nowMs < (exitAt ?? Int64.max))
                let enter = settledPaused ? 1.0 : rawEnter
                let exit = settledPaused ? 0.0 : rawExit
                let alpha = max(0.0, min(1.0, enter * (1.0 - exit))) * layout.subAlpha
                let dy = (1.0 - enter) * 14.0 - exit * exit * 18.0
                let subX = subOffsetX(for: layout)
                if alpha > 0.005 {
                    Text(subText)
                        .font(.system(size: layout.subFontSize, weight: .semibold))
                        .tracking(-layout.subFontSize * 0.02)
                        .foregroundStyle(color.opacity(alpha))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(textAlign(for: layout.side))
                        .frame(width: layout.fitWidth, alignment: frameAlign(for: layout.side))
                        .offset(x: subX, y: layout.subY + dy)
                }
            }
        }
    }

    @ViewBuilder
    private func wordView(cell: PosterWordFrame, through: Double, glowStrength: Double) -> some View {
        let baseText = Text(cell.text)
            .font(.system(size: cell.fontSize, weight: .bold))
            .tracking(-cell.fontSize * 0.035)
            .fixedSize()

        ZStack {
            // Unsung dim layer
            baseText
                .foregroundStyle(color.opacity(dimAlpha))

            // Lit horizontal sweep layer + soft vocal glow
            if through >= 0.999 {
                baseText
                    .foregroundStyle(color)
                    .shadow(
                        color: glowStrength > 0.04 ? color.opacity(0.60 * glowStrength) : .clear,
                        radius: glowStrength > 0.04 ? cell.fontSize * 0.13 : 0,
                        x: 0,
                        y: 0
                    )
            } else if through > 0.001 {
                let feather = 0.14
                let stopA = max(0.0, min(0.999, through * (1.0 + feather) - feather))
                let stopB = min(1.0, max(stopA + 0.001, through * (1.0 + feather)))
                baseText
                    .foregroundStyle(color)
                    .shadow(
                        color: glowStrength > 0.04 ? color.opacity(0.60 * glowStrength) : .clear,
                        radius: glowStrength > 0.04 ? cell.fontSize * 0.13 : 0,
                        x: 0,
                        y: 0
                    )
                    .mask(
                        LinearGradient(
                            stops: [
                                .init(color: .white, location: 0.0),
                                .init(color: .white, location: stopA),
                                .init(color: .clear, location: stopB),
                                .init(color: .clear, location: 1.0),
                            ],
                            startPoint: cell.isRtl ? .trailing : .leading,
                            endPoint: cell.isRtl ? .leading : .trailing
                        )
                    )
            }
        }
    }

    private func subOffsetX(for layout: PosterMeasuredLayout) -> Double {
        switch layout.side {
        case .left: return 0.0
        case .center: return max(0.0, (layout.maxWidth - layout.fitWidth) * 0.5)
        case .right: return max(0.0, layout.maxWidth - layout.fitWidth)
        }
    }

    private func textAlign(for side: PosterLineSide) -> TextAlignment {
        switch side {
        case .left: return .leading
        case .center: return .center
        case .right: return .trailing
        }
    }

    private func frameAlign(for side: PosterLineSide) -> Alignment {
        switch side {
        case .left: return .leading
        case .center: return .center
        case .right: return .trailing
        }
    }
}

// MARK: - Bobbing 3-Dot Interlude Countdown (Android PosterInterludeRow Parity)

private struct PosterInterludeCountdownRow: View {
    let interlude: PosterInterlude
    let nowMs: Int64
    let wallMs: Double
    let color: Color
    let baseSize: Double
    let reduceMotion: Bool
    let allowGlow: Bool

    private let dotCount = 3
    private let dotSize: CGFloat = 12
    private let dotGap: CGFloat = 7
    private let restAlpha: Double = 0.30
    private let fadeFraction: Double = 0.55
    private let finaleFraction: Double = 0.88
    private let bobPeriodMs: Double = 2_600.0
    private let bobHeight: Double = 1.8

    var body: some View {
        let span = max(1.0, Double(interlude.endMs - interlude.startMs))
        let progress = max(0.0, min(1.0, Double(nowMs - interlude.startMs) / span))
        let finale = PosterExpressiveMath.smoothstep((progress - finaleFraction) / (1.0 - finaleFraction))
        let scale = max(1.0, min(1.75, min(baseSize, 52.0) / 30.0))

        HStack(spacing: dotGap) {
            ForEach(0..<dotCount, id: \.self) { index in
                let sliceStart = Double(index) / Double(dotCount)
                let fill = PosterExpressiveMath.smoothstep((progress - sliceStart) * Double(dotCount) / fadeFraction)
                let litAt = sliceStart + fadeFraction / Double(dotCount)
                let decayGlow = progress < litAt
                    ? fill
                    : exp(-((progress - litAt) * span) / 900.0)
                let pulse = sin(.pi * finale) * 0.70
                let glowStrength = max(0.0, min(1.0, max(decayGlow, pulse)))
                let bobY: Double = reduceMotion
                    ? 0.0
                    : sin((wallMs / bobPeriodMs) * 2.0 * .pi - Double(index) * 0.9) * bobHeight

                Circle()
                    .fill(color.opacity(restAlpha + (1.0 - restAlpha) * fill))
                    .frame(width: dotSize, height: dotSize)
                    .shadow(
                        color: (allowGlow && glowStrength > 0.04) ? color.opacity(0.55 * glowStrength) : .clear,
                        radius: (allowGlow && glowStrength > 0.04) ? 6.0 : 0
                    )
                    .offset(y: bobY)
            }
        }
        .scaleEffect(scale, anchor: interlude.side == .right ? .trailing : .leading)
        .padding(.vertical, 8)
    }
}

// MARK: - Precomputed Timeline & Exact Platform Font Measurement

private struct PosterTimelineModel {
    let timedWords: [[PosterTimedWord]]
    let enterAts: [Int64]
    let ends: [Int64]
    let interludes: [PosterInterlude]
    let overlaps: [Bool]
    let exitAts: [Int64?]
    let sides: [PosterLineSide]

    @MainActor
    private static var lastEntries: [PosterLineEntry] = []
    @MainActor
    private static var lastModel: PosterTimelineModel?

    @MainActor
    static func cached(for entries: [PosterLineEntry]) -> PosterTimelineModel {
        if let existing = lastModel, lastEntries == entries {
            return existing
        }
        let built = PosterTimelineModel(entries: entries)
        lastEntries = entries
        lastModel = built
        return built
    }

    init(entries: [PosterLineEntry]) {
        let duet = entries.contains { $0.line.alignment == .end || $0.isBackground }
        let rtl = PosterExpressiveMath.readsRightToLeft(entries)
        let words: [[PosterTimedWord]] = entries.indices.map { idx in
            let nextStart = (idx + 1 < entries.count) ? entries[idx + 1].line.timeMs : nil
            return PosterExpressiveMath.timedWords(for: entries[idx].line, nextStartMs: nextStart)
        }
        let endTimes: [Int64] = entries.indices.map { idx in
            words[idx].last?.endMs ?? entries[idx].line.timeMs
        }
        let enters = PosterExpressiveMath.enterTimes(for: entries)
        let gaps = PosterExpressiveMath.interludes(entries: entries, ends: endTimes, enterAts: enters, duet: duet, rtl: rtl)
        let ovs = PosterExpressiveMath.overlaps(entries: entries, ends: endTimes)
        let exits = PosterExpressiveMath.exitTimes(entries: entries, ends: endTimes, enterAts: enters, interludes: gaps, overlaps: ovs)
        let lineSides = entries.map { PosterExpressiveMath.sideOf($0, duet: duet, rtl: rtl) }

        self.timedWords = words
        self.enterAts = enters
        self.ends = endTimes
        self.interludes = gaps
        self.overlaps = ovs
        self.exitAts = exits
        self.sides = lineSides
    }
}

private struct PosterWordFrame {
    let text: String
    let startMs: Int64
    let endMs: Int64
    let sungLength: Int
    let fontSize: Double
    let restScale: Double
    let x: Double
    let y: Double
    let width: Double
    let height: Double
    let isRtl: Bool
}

private struct PosterMeasuredLayout {
    let cells: [PosterWordFrame]
    let totalHeight: Double
    let subText: String?
    let subAlpha: Double
    let subFontSize: Double
    let subY: Double
    let fitWidth: Double
    let maxWidth: Double
    let side: PosterLineSide

    private struct LayoutCacheKey: Hashable {
        let isTitle: Bool
        let widthPx: Int
        let heightPx: Int
        let maxBasePx: Int
        let side: PosterLineSide
        let alphaKey: Int
        let titleWords: [String]
        let timedWords: [PosterTimedWord]
        let subText: String?

        static func == (lhs: LayoutCacheKey, rhs: LayoutCacheKey) -> Bool {
            lhs.isTitle == rhs.isTitle
                && lhs.widthPx == rhs.widthPx
                && lhs.heightPx == rhs.heightPx
                && lhs.maxBasePx == rhs.maxBasePx
                && lhs.side == rhs.side
                && lhs.alphaKey == rhs.alphaKey
                && lhs.subText == rhs.subText
                && lhs.titleWords == rhs.titleWords
                && lhs.timedWords == rhs.timedWords
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(isTitle)
            hasher.combine(widthPx)
            hasher.combine(heightPx)
            hasher.combine(maxBasePx)
            hasher.combine(side)
            hasher.combine(alphaKey)
            hasher.combine(subText)
            hasher.combine(titleWords)
            hasher.combine(timedWords.count)
            for w in timedWords {
                hasher.combine(w.text)
                hasher.combine(w.startMs)
                hasher.combine(w.endMs)
            }
        }
    }

    @MainActor
    private static var layoutCache: [LayoutCacheKey: PosterMeasuredLayout] = [:]

    @MainActor
    static func measureTitle(
        words: [String],
        scales: [Double],
        maxBase: Double,
        maxWidth: Double,
        maxHeight: Double,
        side: PosterLineSide
    ) -> PosterMeasuredLayout {
        let key = LayoutCacheKey(
            isTitle: true,
            widthPx: ReChordSafeMath.safeRoundedInt(maxWidth, min: 0, max: 16_384),
            heightPx: ReChordSafeMath.safeRoundedInt(maxHeight, min: 0, max: 16_384),
            maxBasePx: ReChordSafeMath.safeRoundedInt(maxBase, min: 0, max: 4_096),
            side: side,
            alphaKey: 56,
            titleWords: words,
            timedWords: [],
            subText: nil
        )
        if let hit = layoutCache[key] { return hit }
        let timed = words.map { PosterTimedWord(text: $0, startMs: 0, endMs: 1_000) }
        let measured = measureCore(
            words: timed,
            scales: scales,
            subText: nil,
            subAlpha: 0.56,
            maxBase: maxBase,
            maxWidth: maxWidth,
            maxHeight: maxHeight,
            side: side,
            spaceFactor: 0.24
        )
        storeInCache(key: key, value: measured)
        return measured
    }

    @MainActor
    static func measureLine(
        words: [PosterTimedWord],
        subText: String?,
        subAlpha: Double = 0.56,
        maxBase: Double,
        maxWidth: Double,
        maxHeight: Double,
        side: PosterLineSide
    ) -> PosterMeasuredLayout {
        let alphaKey = ReChordSafeMath.safeRoundedInt(subAlpha * 100.0, min: 0, max: 100)
        let key = LayoutCacheKey(
            isTitle: false,
            widthPx: ReChordSafeMath.safeRoundedInt(maxWidth, min: 0, max: 16_384),
            heightPx: ReChordSafeMath.safeRoundedInt(maxHeight, min: 0, max: 16_384),
            maxBasePx: ReChordSafeMath.safeRoundedInt(maxBase, min: 0, max: 4_096),
            side: side,
            alphaKey: alphaKey,
            titleWords: [],
            timedWords: words,
            subText: subText
        )
        if let hit = layoutCache[key] { return hit }
        let scales = PosterExpressiveMath.wordScales(for: words.map(\.text))
        let measured = measureCore(
            words: words,
            scales: scales,
            subText: subText,
            subAlpha: subAlpha,
            maxBase: maxBase,
            maxWidth: maxWidth,
            maxHeight: maxHeight,
            side: side,
            spaceFactor: 0.26
        )
        storeInCache(key: key, value: measured)
        return measured
    }

    @MainActor
    private static func storeInCache(key: LayoutCacheKey, value: PosterMeasuredLayout) {
        if layoutCache.count >= 64 {
            layoutCache.removeAll(keepingCapacity: true)
        }
        layoutCache[key] = value
    }

    private static func measureCore(
        words: [PosterTimedWord],
        scales: [Double],
        subText: String?,
        subAlpha: Double,
        maxBase: Double,
        maxWidth: Double,
        maxHeight: Double,
        side: PosterLineSide,
        spaceFactor: Double
    ) -> PosterMeasuredLayout {
        guard !words.isEmpty else {
            return PosterMeasuredLayout(
                cells: [],
                totalHeight: 0,
                subText: nil,
                subAlpha: subAlpha,
                subFontSize: 13,
                subY: 0,
                fitWidth: maxWidth,
                maxWidth: maxWidth,
                side: side
            )
        }

        let fitWidth = max(1.0, maxWidth * 0.94)
        let subGap = 8.0
        let minBase = min(maxBase, 12.0)

        struct FitCandidate {
            let base: Double
            let sizes: [(w: Double, h: Double)]
            let rows: [Int]
            let space: Double
            let subSize: Double
            let subTextHeight: Double
            let fits: Bool
        }

        func evaluate(_ candidateBase: Double) -> FitCandidate {
            let space = candidateBase * spaceFactor
            let subSize = max(min(13.0, candidateBase * 0.65), min(22.0, candidateBase * 0.32))
            let subTextHeight: Double
            if let subText, !subText.isEmpty {
                subTextHeight = measureSubText(subText, fontSize: subSize, maxWidth: fitWidth)
            } else {
                subTextHeight = 0.0
            }
            let subReserve = subTextHeight > 0 ? (subTextHeight + subGap) : 0.0
            let heightBudget = max(maxHeight * 0.60, maxHeight - subReserve)

            let sizes: [(w: Double, h: Double)] = words.enumerated().map { idx, word in
                let fontSize = candidateBase * scales[idx]
                return measureBoldWord(word.text, fontSize: fontSize)
            }
            let widths = sizes.map(\.w)
            let rows = PosterExpressiveMath.balancedPosterWrap(
                wordWidths: widths,
                space: space,
                fitWidth: fitWidth
            )
            var currentRow = -1
            var rowH = 0.0
            var totalH = 0.0
            var widest = 0.0
            for idx in words.indices {
                let r = rows[idx]
                if currentRow != -1 && r != currentRow {
                    totalH += rowH * 0.96
                    rowH = 0.0
                }
                currentRow = r
                rowH = max(rowH, sizes[idx].h)
                widest = max(widest, sizes[idx].w)
            }
            totalH += rowH

            return FitCandidate(
                base: candidateBase,
                sizes: sizes,
                rows: rows,
                space: space,
                subSize: subSize,
                subTextHeight: subTextHeight,
                fits: widest <= fitWidth && totalH <= heightBudget
            )
        }

        var best: FitCandidate?
        _ = PosterExpressiveMath.binarySearchMaxFit(minSize: minBase, maxSize: maxBase, iterations: 8) { candidate in
            let res = evaluate(candidate)
            if res.fits { best = res }
            return res.fits
        }
        let chosen = best ?? evaluate(minBase)

        // Position words row-by-row with bottom baseline alignment & PosterLineSide alignment
        var frames: [PosterWordFrame] = []
        frames.reserveCapacity(words.count)
        var i = 0
        var rowTop = 0.0
        var bottomY = 0.0
        while i < words.count {
            let row = chosen.rows[i]
            var j = i
            var rowHeight = 0.0
            var rowWidth = 0.0
            while j < words.count && chosen.rows[j] == row {
                rowHeight = max(rowHeight, chosen.sizes[j].h)
                rowWidth += chosen.sizes[j].w + (j > i ? chosen.space : 0.0)
                j += 1
            }

            let rowIsRtl = (i..<j).contains { PosterExpressiveMath.isRtlText(words[$0].text) }
            let rowStartX: Double
            switch side {
            case .left: rowStartX = 0.0
            case .center: rowStartX = max(0.0, (maxWidth - rowWidth) * 0.5)
            case .right: rowStartX = max(0.0, maxWidth - rowWidth)
            }

            if rowIsRtl {
                var rightCursor = rowStartX + rowWidth
                for k in i..<j {
                    let sz = chosen.sizes[k]
                    let sc = scales[k]
                    let fontSize = chosen.base * sc
                    let y = rowTop + (rowHeight - sz.h)
                    let x = max(0.0, rightCursor - sz.w)
                    frames.append(PosterWordFrame(
                        text: words[k].text,
                        startMs: words[k].startMs,
                        endMs: words[k].endMs,
                        sungLength: words[k].sungLength,
                        fontSize: fontSize,
                        restScale: sc > 1.0 ? (1.0 / sc) : 1.0,
                        x: x,
                        y: y,
                        width: sz.w,
                        height: sz.h,
                        isRtl: PosterExpressiveMath.isRtlText(words[k].text)
                    ))
                    rightCursor -= (sz.w + chosen.space)
                }
            } else {
                var cx = rowStartX
                for k in i..<j {
                    let sz = chosen.sizes[k]
                    let sc = scales[k]
                    let fontSize = chosen.base * sc
                    let y = rowTop + (rowHeight - sz.h)
                    frames.append(PosterWordFrame(
                        text: words[k].text,
                        startMs: words[k].startMs,
                        endMs: words[k].endMs,
                        sungLength: words[k].sungLength,
                        fontSize: fontSize,
                        restScale: sc > 1.0 ? (1.0 / sc) : 1.0,
                        x: cx,
                        y: y,
                        width: sz.w,
                        height: sz.h,
                        isRtl: PosterExpressiveMath.isRtlText(words[k].text)
                    ))
                    cx += sz.w + chosen.space
                }
            }
            bottomY = rowTop + rowHeight
            rowTop += rowHeight * 0.96
            i = j
        }

        let subY = bottomY + subGap
        let finalHeight = chosen.subTextHeight > 0 ? (subY + chosen.subTextHeight) : bottomY
        return PosterMeasuredLayout(
            cells: frames,
            totalHeight: finalHeight,
            subText: subText,
            subAlpha: subAlpha,
            subFontSize: chosen.subSize,
            subY: subY,
            fitWidth: fitWidth,
            maxWidth: maxWidth,
            side: side
        )
    }

    private static func measureSubText(_ text: String, fontSize: Double, maxWidth: Double) -> Double {
        let tracking = -fontSize * 0.02
        let lineHeight = fontSize * 1.22
        #if os(iOS)
        let font = UIFont.systemFont(ofSize: CGFloat(fontSize), weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .kern: CGFloat(tracking),
        ]
        let rect = (text as NSString).boundingRect(
            with: CGSize(width: CGFloat(max(1.0, maxWidth)), height: CGFloat(lineHeight * 2.0 + 4.0)),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: attrs,
            context: nil
        )
        return min(lineHeight * 2.0, max(lineHeight, ceil(Double(rect.height))))
        #elseif os(macOS)
        let font = NSFont.systemFont(ofSize: CGFloat(fontSize), weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .kern: CGFloat(tracking),
        ]
        let rect = (text as NSString).boundingRect(
            with: CGSize(width: CGFloat(max(1.0, maxWidth)), height: CGFloat(lineHeight * 2.0 + 4.0)),
            options: [.usesLineFragmentOrigin],
            attributes: attrs
        )
        return min(lineHeight * 2.0, max(lineHeight, ceil(Double(rect.height))))
        #else
        let estLines = max(1.0, min(2.0, ceil((Double(text.count) * fontSize * 0.52) / max(1.0, maxWidth))))
        return estLines * lineHeight
        #endif
    }

    private static func measureBoldWord(_ word: String, fontSize: Double) -> (w: Double, h: Double) {
        let tracking = -fontSize * 0.035
        #if os(iOS)
        let font = UIFont.systemFont(ofSize: CGFloat(fontSize), weight: .bold)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .kern: CGFloat(tracking),
        ]
        let rect = (word as NSString).boundingRect(
            with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin],
            attributes: attrs,
            context: nil
        )
        return (max(1.0, ceil(Double(rect.width))), max(fontSize * 0.92, Double(font.lineHeight) * 0.96))
        #elseif os(macOS)
        let font = NSFont.systemFont(ofSize: CGFloat(fontSize), weight: .bold)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .kern: CGFloat(tracking),
        ]
        let size = (word as NSString).size(withAttributes: attrs)
        return (max(1.0, ceil(Double(size.width))), max(fontSize * 0.92, Double(size.height) * 0.96))
        #else
        return (max(1.0, Double(word.count) * fontSize * 0.56), fontSize * 0.96)
        #endif
    }
}
