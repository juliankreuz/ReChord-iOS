// ReChordUI — Expressive kinetic lyrics view for the Poster Now Playing skin
// (Android PosterExpressiveLyrics.kt parity).
// Supports word/syllable progressive highlight, duet alignment, 3-dot instrumental interludes,
// kinetic scale/opacity/blur transitions, tap-to-seek, and clean non-interactive fallback.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import SwiftUI

public struct PosterExpressiveLyricsView: View {
    public let clock: PlaybackClock
    public let lyrics: LyricsResult
    public let offsetMs: Int64
    public let interactive: Bool
    public let blurUnfocused: Bool
    public let reduceMotion: Bool
    public let hapticEnabled: Bool
    public let onSeek: ((Double) -> Void)?
    public let onOpenLyrics: () -> Void

    public init(
        clock: PlaybackClock,
        lyrics: LyricsResult,
        offsetMs: Int64 = 0,
        interactive: Bool = true,
        blurUnfocused: Bool = true,
        reduceMotion: Bool = false,
        hapticEnabled: Bool = true,
        onSeek: ((Double) -> Void)? = nil,
        onOpenLyrics: @escaping () -> Void
    ) {
        self.clock = clock
        self.lyrics = lyrics
        self.offsetMs = offsetMs
        self.interactive = interactive
        self.blurUnfocused = blurUnfocused
        self.reduceMotion = reduceMotion
        self.hapticEnabled = hapticEnabled
        self.onSeek = onSeek
        self.onOpenLyrics = onOpenLyrics
    }

    public var body: some View {
        let posMs = Int64((clock.currentTime * 1000.0).rounded()) + Int64(offsetMs)
        let lines = lyrics.lines
        let activeIdx = resolveActiveIndex(lines: lines, positionMs: posMs)

        Group {
            if lines.isEmpty {
                EmptyView()
            } else if !interactive {
                staticTwoLineFallback(lines: lines, activeIdx: activeIdx)
            } else if isInstrumentalInterlude(lines: lines, activeIdx: activeIdx, positionMs: posMs) {
                interludeView(lines: lines, activeIdx: activeIdx)
            } else {
                expressiveStack(lines: lines, activeIdx: activeIdx, positionMs: posMs)
            }
        }
        .animation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.84), value: activeIdx)
    }

    // MARK: - Expressive Kinetic Stack (Active + Context Lines)

    @ViewBuilder
    private func expressiveStack(lines: [LyricLine], activeIdx: Int, positionMs: Int64) -> some View {
        let current = lines[activeIdx]
        let nextLine: LyricLine? = (activeIdx + 1 < lines.count) ? lines[activeIdx + 1] : nil
        let thirdLine: LyricLine? = (activeIdx + 2 < lines.count) ? lines[activeIdx + 2] : nil
        let align: HorizontalAlignment = current.alignment == .end ? .trailing : .leading
        let textAlign: TextAlignment = current.alignment == .end ? .trailing : .leading

        VStack(alignment: align, spacing: 8) {
            // Active line with word/syllable-timed progressive highlight
            Button {
                onOpenLyrics()
            } label: {
                activeLineText(line: current, positionMs: positionMs)
                    .font(.system(size: 22, weight: .bold))
                    .multilineTextAlignment(textAlign)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: align == .trailing ? .trailing : .leading)
                    .id(current.id)
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .offset(y: 8)),
                        removal: .opacity.combined(with: .offset(y: -8))
                    ))
            }
            .buttonStyle(.plain)

            // Secondary background vocal line (Apple TTML duet/harmony)
            if let bg = current.background, !bg.text.isEmpty {
                Text(bg.text)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.62))
                    .multilineTextAlignment(textAlign)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: align == .trailing ? .trailing : .leading)
            }

            // Upcoming line (tappable to seek directly to that lyric!)
            if let nextLine, !nextLine.isGap {
                let nextAlign: Alignment = nextLine.alignment == .end ? .trailing : .leading
                Button {
                    if let onSeek {
                        ReChordHaptics.tap(enabled: hapticEnabled)
                        onSeek(max(0, Double(nextLine.timeMs - Int64(offsetMs)) / 1000.0))
                    } else {
                        onOpenLyrics()
                    }
                } label: {
                    Text(nextLine.text)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.46))
                        .multilineTextAlignment(nextLine.alignment == .end ? .trailing : .leading)
                        .lineLimit(2)
                        .blur(radius: (blurUnfocused && !reduceMotion) ? 0.8 : 0)
                        .frame(maxWidth: .infinity, alignment: nextAlign)
                }
                .buttonStyle(.plain)
            }

            // Subtle third peek line
            if let thirdLine, !thirdLine.isGap {
                let thirdAlign: Alignment = thirdLine.alignment == .end ? .trailing : .leading
                Text(thirdLine.text)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white.opacity(0.24))
                    .lineLimit(1)
                    .blur(radius: (blurUnfocused && !reduceMotion) ? 1.6 : 0)
                    .frame(maxWidth: .infinity, alignment: thirdAlign)
            }
        }
    }

    // MARK: - Word / Syllable Progressive AttributedString

    private func activeLineText(line: LyricLine, positionMs: Int64) -> Text {
        guard line.isWordSynced else {
            return Text(line.text).foregroundColor(.white)
        }
        var attributed = AttributedString()
        for (idx, word) in line.words.enumerated() {
            let chunk = idx == 0 ? word.text : " " + word.text
            let progress = word.progress(at: positionMs)
            if progress >= 0.99 {
                var part = AttributedString(chunk)
                part.foregroundColor = .white
                attributed.append(part)
            } else if progress <= 0.01 {
                var part = AttributedString(chunk)
                part.foregroundColor = .white.opacity(0.40)
                attributed.append(part)
            } else {
                // Split partially-sung word at current syllable/character boundary for smooth sweep
                let chars = Array(word.text)
                let split = max(0, min(chars.count, Int(word.charsSung(at: positionMs).rounded())))
                if idx > 0 {
                    var sp = AttributedString(" ")
                    sp.foregroundColor = .white
                    attributed.append(sp)
                }
                if split > 0 {
                    var sung = AttributedString(String(chars[0..<split]))
                    sung.foregroundColor = .white
                    attributed.append(sung)
                }
                if split < chars.count {
                    var unsung = AttributedString(String(chars[split..<chars.count]))
                    unsung.foregroundColor = .white.opacity(0.45)
                    attributed.append(unsung)
                }
            }
        }
        return Text(attributed)
    }

    // MARK: - Instrumental Interlude 3-Dot Pulse

    @ViewBuilder
    private func interludeView(lines: [LyricLine], activeIdx: Int) -> some View {
        let upcoming = lines.dropFirst(max(0, activeIdx)).first(where: { !$0.isGap })
        VStack(alignment: .leading, spacing: 10) {
            Button(action: onOpenLyrics) {
                PosterInterludeDots(reduceMotion: reduceMotion)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: 28)
            }
            .buttonStyle(.plain)

            if let upcoming {
                Button {
                    if let onSeek {
                        ReChordHaptics.tap(enabled: hapticEnabled)
                        onSeek(max(0, Double(upcoming.timeMs - Int64(offsetMs)) / 1000.0))
                    } else {
                        onOpenLyrics()
                    }
                } label: {
                    Text(upcoming.text)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.42))
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Static Fallback (`posterInteractiveLyrics == false`)

    @ViewBuilder
    private func staticTwoLineFallback(lines: [LyricLine], activeIdx: Int) -> some View {
        let current = lines[activeIdx]
        let nextLine = (activeIdx + 1 < lines.count) ? lines[activeIdx + 1] : nil
        Button(action: onOpenLyrics) {
            VStack(alignment: .leading, spacing: 5) {
                Text(current.isGap ? "···" : current.text)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let nextLine, !nextLine.isGap {
                    Text(nextLine.text)
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(.white.opacity(0.48))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: - Timing Helpers

    private func resolveActiveIndex(lines: [LyricLine], positionMs: Int64) -> Int {
        guard !lines.isEmpty else { return 0 }
        var best = 0
        for (idx, line) in lines.enumerated() {
            if line.timeMs <= positionMs {
                best = idx
            } else {
                break
            }
        }
        return best
    }

    private func isInstrumentalInterlude(lines: [LyricLine], activeIdx: Int, positionMs: Int64) -> Bool {
        guard !lines.isEmpty else { return false }
        if positionMs < lines[0].timeMs - 1_800 {
            return true
        }
        let current = lines[activeIdx]
        if current.isGap {
            return true
        }
        if activeIdx + 1 < lines.count {
            let nextStart = lines[activeIdx + 1].timeMs
            if positionMs > current.endMs + 2_200 && nextStart - positionMs > 1_200 {
                return true
            }
        }
        return false
    }
}

/// Pulsing 3-dot instrumental interlude cue matching Android PosterExpressiveLyrics.
private struct PosterInterludeDots: View {
    let reduceMotion: Bool

    var body: some View {
        if reduceMotion {
            HStack(spacing: 8) {
                ForEach(0..<3, id: \.self) { _ in
                    Circle()
                        .fill(.white.opacity(0.72))
                        .frame(width: 9, height: 9)
                }
            }
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                let t = timeline.date.timeIntervalSinceReferenceDate
                HStack(spacing: 8) {
                    ForEach(0..<3, id: \.self) { idx in
                        let phase = sin(t * 3.2 - Double(idx) * 0.72)
                        let norm = (phase + 1.0) * 0.5
                        Circle()
                            .fill(.white.opacity(0.32 + norm * 0.62))
                            .frame(width: 9, height: 9)
                            .scaleEffect(0.82 + norm * 0.34)
                    }
                }
            }
        }
    }
}
