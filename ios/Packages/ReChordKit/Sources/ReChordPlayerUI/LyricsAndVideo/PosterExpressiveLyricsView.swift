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
import ReChordSkinMath
import ReChordLibrary
import ReChordDesignSystem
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
    public let subTracks: [LyricsSubTrack]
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
        subTracks: [LyricsSubTrack] = [],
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
        if !subTracks.isEmpty {
            self.subTracks = subTracks
        } else if let subLines, !subLines.isEmpty {
            self.subTracks = [LyricsSubTrack(lines: subLines, alpha: subAlpha, isRomanization: false)]
        } else {
            self.subTracks = []
        }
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
            subTracks: subTracks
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
        let multiSub = current.subTexts.count > 1
        let subFontSize = min(multiSub ? 16 : 18, max(multiSub ? 11 : 13, fontSize * (multiSub ? 0.48 : 0.56)))

        VStack(alignment: .leading, spacing: multiSub ? 4 : 6) {
            Text(current.line.text)
                .font(.system(size: fontSize, weight: .bold))
                .tracking(-fontSize * 0.03)
                .foregroundStyle(inkColor)
                .lineLimit(3)
                .frame(maxWidth: stageWidth, alignment: .leading)

            ForEach(Array(current.subTexts.enumerated()), id: \.offset) { _, sub in
                Text(sub.text)
                    .font(.system(size: subFontSize, weight: .semibold))
                    .tracking(-subFontSize * 0.02)
                    .foregroundStyle(inkColor.opacity(sub.alpha))
                    .lineLimit(multiSub ? 1 : 2)
                    .frame(maxWidth: stageWidth, alignment: .leading)
            }

            if let next {
                Text(next.line.text)
                    .font(.system(size: max(14, fontSize * 0.62), weight: .semibold))
                    .foregroundStyle(inkColor.opacity(0.42))
                    .lineLimit(2)
                    .frame(maxWidth: stageWidth, alignment: .leading)
                    .padding(.top, current.subTexts.isEmpty ? 0 : 2)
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
