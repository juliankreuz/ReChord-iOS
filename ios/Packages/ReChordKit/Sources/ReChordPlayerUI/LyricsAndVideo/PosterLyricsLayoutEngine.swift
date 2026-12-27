// PosterExpressiveLyricsView — Precomputed timeline & exact platform font measurement engine.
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

// MARK: - Precomputed Timeline & Exact Platform Font Measurement

struct PosterTimelineModel {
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

struct PosterWordFrame {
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

struct PosterMeasuredSubCell {
    let text: String
    let alpha: Double
    let fontSize: Double
    let y: Double
    let maxLines: Int
}

struct PosterMeasuredLayout {
    let cells: [PosterWordFrame]
    let totalHeight: Double
    let subCells: [PosterMeasuredSubCell]
    let fitWidth: Double
    let maxWidth: Double
    let side: PosterLineSide

    private struct LayoutCacheKey: Hashable {
        let isTitle: Bool
        let isBackground: Bool
        let widthPx: Int
        let heightPx: Int
        let maxBasePx: Int
        let side: PosterLineSide
        let titleWords: [String]
        let timedWords: [PosterTimedWord]
        let subTexts: [PosterSubLine]

        static func == (lhs: LayoutCacheKey, rhs: LayoutCacheKey) -> Bool {
            lhs.isTitle == rhs.isTitle
                && lhs.isBackground == rhs.isBackground
                && lhs.widthPx == rhs.widthPx
                && lhs.heightPx == rhs.heightPx
                && lhs.maxBasePx == rhs.maxBasePx
                && lhs.side == rhs.side
                && lhs.subTexts == rhs.subTexts
                && lhs.titleWords == rhs.titleWords
                && lhs.timedWords == rhs.timedWords
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(isTitle)
            hasher.combine(isBackground)
            hasher.combine(widthPx)
            hasher.combine(heightPx)
            hasher.combine(maxBasePx)
            hasher.combine(side)
            hasher.combine(subTexts)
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
            isBackground: false,
            widthPx: ReChordSafeMath.safeRoundedInt(maxWidth, min: 0, max: 16_384),
            heightPx: ReChordSafeMath.safeRoundedInt(maxHeight, min: 0, max: 16_384),
            maxBasePx: ReChordSafeMath.safeRoundedInt(maxBase, min: 0, max: 4_096),
            side: side,
            titleWords: words,
            timedWords: [],
            subTexts: []
        )
        if let hit = layoutCache[key] { return hit }
        let timed = words.map { PosterTimedWord(text: $0, startMs: 0, endMs: 1_000) }
        let measured = measureCore(
            words: timed,
            scales: scales,
            subTexts: [],
            isBackground: false,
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
        subTexts: [PosterSubLine],
        isBackground: Bool = false,
        maxBase: Double,
        maxWidth: Double,
        maxHeight: Double,
        side: PosterLineSide
    ) -> PosterMeasuredLayout {
        let key = LayoutCacheKey(
            isTitle: false,
            isBackground: isBackground,
            widthPx: ReChordSafeMath.safeRoundedInt(maxWidth, min: 0, max: 16_384),
            heightPx: ReChordSafeMath.safeRoundedInt(maxHeight, min: 0, max: 16_384),
            maxBasePx: ReChordSafeMath.safeRoundedInt(maxBase, min: 0, max: 4_096),
            side: side,
            titleWords: [],
            timedWords: words,
            subTexts: subTexts
        )
        if let hit = layoutCache[key] { return hit }
        let scales = PosterExpressiveMath.wordScales(for: words.map(\.text))
        let measured = measureCore(
            words: words,
            scales: scales,
            subTexts: subTexts,
            isBackground: isBackground,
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
        subTexts: [PosterSubLine],
        isBackground: Bool,
        maxBase: Double,
        maxWidth: Double,
        maxHeight: Double,
        side: PosterLineSide,
        spaceFactor: Double
    ) -> PosterMeasuredLayout {
        let safeMaxWidth = (maxWidth.isFinite && maxWidth > 0) ? min(16_384.0, max(1.0, maxWidth)) : 1.0
        let safeMaxHeight = (maxHeight.isFinite && maxHeight > 0) ? min(16_384.0, max(1.0, maxHeight)) : 1.0
        guard !words.isEmpty else {
            return PosterMeasuredLayout(
                cells: [],
                totalHeight: 0,
                subCells: [],
                fitWidth: max(1.0, safeMaxWidth * 0.94),
                maxWidth: safeMaxWidth,
                side: side
            )
        }

        let fitWidth = max(1.0, safeMaxWidth * 0.94)
        let safeMaxBase = sanitizedFontSize(maxBase, fallback: 28.0)
        let multiSub = subTexts.count > 1
        let subGap = multiSub ? 4.0 : 6.0
        let subMaxLines = (multiSub && (safeMaxHeight < 160.0 || isBackground)) ? 1 : 2
        let subMinFloor = multiSub ? 11.0 : 13.0
        let subMax = multiSub ? 18.0 : 22.0
        let subScaleRatio = multiSub ? 0.27 : 0.32
        let subFloorRatio = multiSub ? 0.58 : 0.65
        let subLineHeightRatio = multiSub ? 1.18 : 1.22
        let minBase = min(safeMaxBase, 12.0)

        struct FitCandidate {
            let base: Double
            let sizes: [(w: Double, h: Double)]
            let rows: [Int]
            let space: Double
            let subSize: Double
            let subHeights: [Double]
            let fits: Bool
        }

        func evaluate(_ candidateBase: Double) -> FitCandidate {
            let safeBase = sanitizedFontSize(candidateBase, fallback: minBase)
            let space = safeBase * spaceFactor
            let subFloor = min(subMinFloor, safeBase * subFloorRatio)
            let subSize = sanitizedFontSize(max(subFloor, min(subMax, safeBase * subScaleRatio)), fallback: subMinFloor)
            let subHeights: [Double] = subTexts.map { sub in
                measureSubText(
                    sub.text,
                    fontSize: subSize,
                    lineHeightRatio: subLineHeightRatio,
                    maxLines: subMaxLines,
                    maxWidth: fitWidth
                )
            }
            let subsHeight = subHeights.reduce(0.0, +) + Double(subHeights.count) * subGap

            let sizes: [(w: Double, h: Double)] = words.enumerated().map { idx, word in
                let fontSize = sanitizedFontSize(safeBase * scales[idx], fallback: safeBase)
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
                base: safeBase,
                sizes: sizes,
                rows: rows,
                space: space,
                subSize: subSize,
                subHeights: subHeights,
                fits: PosterExpressiveMath.posterBlockFits(
                    widestWord: widest,
                    fitWidth: fitWidth,
                    primaryHeight: totalH,
                    subsHeight: subsHeight,
                    maxHeight: safeMaxHeight
                )
            )
        }

        var best: FitCandidate?
        _ = PosterExpressiveMath.binarySearchMaxFit(minSize: minBase, maxSize: safeMaxBase, iterations: 8) { candidate in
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
            case .center: rowStartX = max(0.0, (safeMaxWidth - rowWidth) * 0.5)
            case .right: rowStartX = max(0.0, safeMaxWidth - rowWidth)
            }

            if rowIsRtl {
                var rightCursor = rowStartX + rowWidth
                for k in i..<j {
                    let sz = chosen.sizes[k]
                    let sc = scales[k]
                    let fontSize = sanitizedFontSize(chosen.base * sc, fallback: chosen.base)
                    let y = rowTop + (rowHeight - sz.h)
                    let x = max(0.0, rightCursor - sz.w)
                    frames.append(PosterWordFrame(
                        text: words[k].text,
                        startMs: words[k].startMs,
                        endMs: words[k].endMs,
                        sungLength: words[k].sungLength,
                        fontSize: fontSize,
                        restScale: (sc.isFinite && sc > 1.0) ? (1.0 / sc) : 1.0,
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
                    let fontSize = sanitizedFontSize(chosen.base * sc, fallback: chosen.base)
                    let y = rowTop + (rowHeight - sz.h)
                    frames.append(PosterWordFrame(
                        text: words[k].text,
                        startMs: words[k].startMs,
                        endMs: words[k].endMs,
                        sungLength: words[k].sungLength,
                        fontSize: fontSize,
                        restScale: (sc.isFinite && sc > 1.0) ? (1.0 / sc) : 1.0,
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

        var subCells: [PosterMeasuredSubCell] = []
        subCells.reserveCapacity(subTexts.count)
        var cursorY = bottomY
        for (idx, sub) in subTexts.enumerated() {
            cursorY += subGap
            subCells.append(PosterMeasuredSubCell(
                text: sub.text,
                alpha: sub.alpha,
                fontSize: chosen.subSize,
                y: cursorY,
                maxLines: subMaxLines
            ))
            cursorY += chosen.subHeights[idx]
        }

        return PosterMeasuredLayout(
            cells: frames,
            totalHeight: cursorY,
            subCells: subCells,
            fitWidth: fitWidth,
            maxWidth: safeMaxWidth,
            side: side
        )
    }

    /// Guards against NaN, Infinity, or non-positive font sizes during transient layout transitions (b1f77921 parity).
    static func sanitizedFontSize(_ value: Double, fallback: Double = 12.0) -> Double {
        let safeFallback = (fallback.isFinite && fallback > 0) ? min(512.0, max(1.0, fallback)) : 12.0
        guard value.isFinite, value > 0 else { return safeFallback }
        return min(512.0, max(1.0, value))
    }

    private static func measureSubText(
        _ text: String,
        fontSize: Double,
        lineHeightRatio: Double,
        maxLines: Int,
        maxWidth: Double
    ) -> Double {
        let safeSize = sanitizedFontSize(fontSize, fallback: 13.0)
        let safeWidth = (maxWidth.isFinite && maxWidth > 1.0) ? maxWidth : 1.0
        let tracking = -safeSize * 0.02
        let lineHeight = safeSize * lineHeightRatio
        let maxHeight = lineHeight * Double(max(1, maxLines))
        #if os(iOS)
        let font = UIFont.systemFont(ofSize: CGFloat(safeSize), weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .kern: CGFloat(tracking),
        ]
        let rect = (text as NSString).boundingRect(
            with: CGSize(width: CGFloat(safeWidth), height: CGFloat(maxHeight + 4.0)),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: attrs,
            context: nil
        )
        return min(maxHeight, max(lineHeight, ceil(Double(rect.height))))
        #elseif os(macOS)
        let font = NSFont.systemFont(ofSize: CGFloat(safeSize), weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .kern: CGFloat(tracking),
        ]
        let rect = (text as NSString).boundingRect(
            with: CGSize(width: CGFloat(safeWidth), height: CGFloat(maxHeight + 4.0)),
            options: [.usesLineFragmentOrigin],
            attributes: attrs
        )
        return min(maxHeight, max(lineHeight, ceil(Double(rect.height))))
        #else
        let estLines = max(1.0, min(Double(maxLines), ceil((Double(text.count) * safeSize * 0.52) / safeWidth)))
        return estLines * lineHeight
        #endif
    }

    private static func measureBoldWord(_ word: String, fontSize: Double) -> (w: Double, h: Double) {
        let safeSize = sanitizedFontSize(fontSize, fallback: 16.0)
        let tracking = -safeSize * 0.035
        #if os(iOS)
        let font = UIFont.systemFont(ofSize: CGFloat(safeSize), weight: .bold)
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
        return (max(1.0, ceil(Double(rect.width))), max(safeSize * 0.92, Double(font.lineHeight) * 0.96))
        #elseif os(macOS)
        let font = NSFont.systemFont(ofSize: CGFloat(safeSize), weight: .bold)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .kern: CGFloat(tracking),
        ]
        let size = (word as NSString).size(withAttributes: attrs)
        return (max(1.0, ceil(Double(size.width))), max(safeSize * 0.92, Double(size.height) * 0.96))
        #else
        return (max(1.0, Double(word.count) * safeSize * 0.56), safeSize * 0.96)
        #endif
    }
}
