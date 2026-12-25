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

struct PosterMeasuredLayout {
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
