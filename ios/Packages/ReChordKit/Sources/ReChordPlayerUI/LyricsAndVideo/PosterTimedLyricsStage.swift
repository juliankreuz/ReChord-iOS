// PosterExpressiveLyricsView — 60 Hz timed stage, per-word animated line block & interlude countdown.
import ReChordAudio
import ReChordCore
import ReChordSkinMath
import ReChordLibrary
import ReChordDesignSystem
import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

// MARK: - 60Hz Timed Expressive Lyrics Stage

struct PosterTimedStage: View {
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
            let subCount = max(1, entries[f - 1].subTexts.count)
            let goneAt = exit
                + Int64(Double(wordCount + subCount) * PosterExpressiveMath.exitStaggerMs)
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
                subTexts: entries[idx].subTexts,
                isBackground: entries[idx].isBackground,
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
                dimAlpha: !layout.subCells.isEmpty ? 0.46 : 0.32,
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

struct PosterAnimatedLineBlock: View {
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

            ForEach(Array(layout.subCells.enumerated()), id: \.offset) { subIdx, subCell in
                let subOrder = layout.cells.count + subIdx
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
                let alpha = max(0.0, min(1.0, enter * (1.0 - exit))) * subCell.alpha
                let dy = (1.0 - enter) * 14.0 - exit * exit * 18.0
                let subX = subOffsetX(for: layout)
                if alpha > 0.005 {
                    Text(subCell.text)
                        .font(.system(size: subCell.fontSize, weight: .semibold))
                        .tracking(-subCell.fontSize * 0.02)
                        .foregroundStyle(color.opacity(alpha))
                        .lineLimit(subCell.maxLines)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(textAlign(for: layout.side))
                        .frame(width: layout.fitWidth, alignment: frameAlign(for: layout.side))
                        .offset(x: subX, y: subCell.y + dy)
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

struct PosterInterludeCountdownRow: View {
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
