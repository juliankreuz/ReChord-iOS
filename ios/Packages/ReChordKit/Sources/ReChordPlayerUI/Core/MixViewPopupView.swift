// ReChordPlayerUI — Dual-deck 3-band waveform MixViewPopup (Android MixViewPopup.kt + AutomixStatusUi.kt parity).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordDesignSystem
import SwiftUI

public struct MixViewPopupCard: View {
    public let player: ReChordPlayerEngine
    public let colors: ReChordColors

    @Environment(\.rechordReduceDynamicBlur) private var reduceDynamicBlur
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    public init(player: ReChordPlayerEngine, colors: ReChordColors) {
        self.player = player
        self.colors = colors
    }

    private var blockedReasonText: String? {
        if player.isEffectivePurePathActive {
            return ReChordL10n.string(
                "automix_pure_path_footer",
                fallback: "AutoMix is temporarily bypassed while Pure Path bit-perfect mode is active."
            )
        }
        if player.isAutomixBlockedByVideo {
            return ReChordL10n.string(
                "automix_not_supported_video",
                fallback: "Automix not supported on video songs"
            )
        }
        if player.isAutomixBlockedByParty {
            return ReChordL10n.string(
                "automix_stopped_in_party",
                fallback: "Automix: stopped in listen together"
            )
        }
        return nil
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let blocked = blockedReasonText {
                HStack(spacing: 10) {
                    Image(systemName: "waveform.slash")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.76))
                    Text(blocked)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.86))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.white.opacity(0.06))
                )
            } else if let model = player.automixMixViewModel {
                MixViewStatusBanner(
                    liveStatus: player.automixLiveStatus,
                    upcomingSummary: player.upcomingAutomixSummary,
                    isAnalyzing: player.isAnalyzingAutomix,
                    reduceMotion: systemReduceMotion || player.settings.reduceAnimation || player.settings.highPerformanceMode
                )

                MixViewDeckHeaderRow(
                    deck: model.outgoing,
                    song: matchedOutgoingSong(for: model),
                    isOutgoing: true
                )

                MixViewDualDeckCanvas(
                    model: model,
                    currentTimeSeconds: player.clock.currentTime,
                    isMixActive: player.automixLiveStatus != nil,
                    mixProgress: player.automixLiveStatus?.progress ?? 0
                )

                MixViewDeckHeaderRow(
                    deck: model.incoming,
                    song: matchedIncomingSong(for: model),
                    isOutgoing: false
                )

                HStack {
                    Text(
                        ReChordL10n.string(
                            model.stylePreset.titleLocalizationKey,
                            fallback: model.stylePreset.fallbackTitle
                        )
                    )
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.72))

                    Spacer()

                    Text(durationChipLabel(for: model))
                        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Color(red: 0.227, green: 0.608, blue: 0.863).opacity(0.24))
                        )
                        .overlay(
                            Capsule(style: .continuous)
                                .stroke(Color(red: 0.227, green: 0.608, blue: 0.863).opacity(0.65), lineWidth: 0.75)
                        )
                }
            } else {
                HStack(spacing: 10) {
                    if player.isAnalyzingAutomix {
                        ProgressView()
                            .tint(.white)
                            .controlSize(.small)
                        Text(ReChordL10n.string("automix_status_analyzing", fallback: "Analyzing tracks…"))
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.84))
                    } else {
                        Image(systemName: "sparkles")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(.white.opacity(0.65))
                        Text(ReChordL10n.string("automix_overview_unavailable", fallback: "No Automix transition coming up"))
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.75))
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.white.opacity(0.06))
                )
            }
        }
        .padding(16)
        .background {
            if reduceDynamicBlur {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(Color(white: 0.06))
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(.ultraThinMaterial)
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(Color(white: 0.05).opacity(0.84))
                }
                .environment(\.colorScheme, .dark)
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color.white.opacity(0.14), lineWidth: 0.75)
        )
    }

    private func matchedOutgoingSong(for model: MixTransitionViewModel) -> Song? {
        if let visual = player.automixVisualState,
           visual.outgoingSong.title == model.outgoing.title {
            return visual.outgoingSong
        }
        if let cur = player.currentSong,
           cur.title == model.outgoing.title && cur.artist == model.outgoing.artist {
            return cur
        }
        return nil
    }

    private func matchedIncomingSong(for model: MixTransitionViewModel) -> Song? {
        if let visual = player.automixVisualState,
           visual.incomingSong.title == model.incoming.title {
            return visual.incomingSong
        }
        if let nextIdx = player.queue.nextIndex(manual: false),
           player.queue.items.indices.contains(nextIdx) {
            let candidate = player.queue.items[nextIdx]
            if candidate.title == model.incoming.title && candidate.artist == model.incoming.artist {
                return candidate
            }
        }
        return nil
    }

    private func durationChipLabel(for model: MixTransitionViewModel) -> String {
        let bars = model.beats / 4
        if bars == 1 {
            return ReChordL10n.string("mix_view_one_bar", fallback: "1 Bar")
        } else if bars > 1 {
            return String(
                format: ReChordL10n.string("mix_view_bars", fallback: "%1$d Bars"),
                bars
            )
        }
        let secs = max(1, Int((model.outEndSeconds - model.outStartSeconds).rounded()))
        return String(
            format: ReChordL10n.string("mix_view_seconds", fallback: "%1$d sec"),
            secs
        )
    }
}

// MARK: - Automix Status Banner (Android AutomixStatusBanner Parity)

private struct MixViewStatusBanner: View {
    let liveStatus: AutomixLiveStatus?
    let upcomingSummary: AutomixUpcomingSummary?
    let isAnalyzing: Bool
    let reduceMotion: Bool

    @State private var pulse = false

    private var headlineText: String {
        if let live = liveStatus {
            if live.phase == .rampingTempo, live.hasTempoRamp {
                return String(
                    format: ReChordL10n.string("automix_phase_ramping_tempo_bpm", fallback: "Ramping %1$d → %2$d BPM"),
                    live.outgoingBpm,
                    live.incomingBpm
                )
            }
            return ReChordL10n.string(live.phase.localizationKey, fallback: live.phase.fallbackLabel)
        }
        if isAnalyzing {
            return ReChordL10n.string("automix_status_analyzing", fallback: "Analyzing tracks…")
        }
        if let upcoming = upcomingSummary {
            let outBpm = Int(upcoming.outgoingBpm.rounded())
            let inBpm = Int(upcoming.incomingBpm.rounded())
            if outBpm > 0 && inBpm > 0 {
                return String(
                    format: ReChordL10n.string("automix_status_next_bpm", fallback: "Upcoming mix · %1$d → %2$d BPM"),
                    outBpm,
                    inBpm
                )
            }
            return ReChordL10n.string("automix_status_next", fallback: "Upcoming mix")
        }
        return ReChordL10n.string("automix_status_next", fallback: "Upcoming mix")
    }

    private var chips: [String] {
        var result: [String] = []
        if let live = liveStatus {
            if live.beatmatched {
                result.append(ReChordL10n.string("automix_chip_beatmatch", fallback: "Beatmatch"))
            }
            if live.bassSwapActive {
                result.append(ReChordL10n.string("automix_chip_bass_swap", fallback: "Bass Swap"))
            }
            if live.filterActive {
                result.append(ReChordL10n.string("automix_chip_filter", fallback: "Filter"))
            }
            if live.loudnessActive {
                result.append(ReChordL10n.string("automix_chip_loudness", fallback: "Loudness"))
            }
            if live.harmonicMatch {
                result.append(ReChordL10n.string("automix_chip_key_match", fallback: "Key Match"))
            }
        } else if let upcoming = upcomingSummary {
            if upcoming.style == .djBlend || upcoming.style == .djFilter {
                result.append(ReChordL10n.string("automix_chip_beatmatch", fallback: "Beatmatch"))
            }
            if upcoming.style == .djFilter {
                result.append(ReChordL10n.string("automix_chip_filter", fallback: "Filter"))
            }
            if upcoming.harmonicCompatible {
                result.append(ReChordL10n.string("automix_chip_key_match", fallback: "Key Match"))
            }
        }
        return result
    }

    private var shouldPulse: Bool {
        liveStatus != nil && !reduceMotion
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Circle()
                    .fill(liveStatus != nil ? Color.white : Color.white.opacity(0.55))
                    .frame(width: 7, height: 7)
                    .scaleEffect(shouldPulse && pulse ? 1.28 : 0.9)
                    .opacity(liveStatus != nil ? (shouldPulse && pulse ? 1.0 : 0.65) : 0.65)

                Text(headlineText)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)

                Spacer()
            }

            if !chips.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(chips, id: \.self) { chip in
                            Text(chip)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.88))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3.5)
                                .background(Color.white.opacity(0.12), in: Capsule())
                        }
                    }
                }
            }
        }
        .onAppear {
            syncPulseAnimation(active: shouldPulse)
        }
        .onChange(of: shouldPulse) { _, active in
            syncPulseAnimation(active: active)
        }
    }

    private func syncPulseAnimation(active: Bool) {
        if active {
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                pulse = true
            }
        } else {
            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) {
                pulse = false
            }
        }
    }
}

// MARK: - Deck Metadata Row (Artwork + Title + BPM + Camelot Key Pill)

private struct MixViewDeckHeaderRow: View {
    let deck: MixTransitionDeckModel
    let song: Song?
    let isOutgoing: Bool

    var body: some View {
        HStack(spacing: 10) {
            if let song {
                SongArtworkView(song: song, size: 38, cornerRadius: 7, showBorder: false)
            } else {
                SongArtworkView(remoteURL: deck.artworkURL, size: 38, cornerRadius: 7, showBorder: false)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(deck.title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(deck.artist)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.62))
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            if deck.analysing {
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color.white.opacity(0.14))
                    .frame(width: 48, height: 18)
            } else {
                HStack(spacing: 5) {
                    if deck.bpm > 0 {
                        Text(
                            String(
                                format: ReChordL10n.string("mix_view_bpm", fallback: "%1$d bpm"),
                                Int(deck.bpm.rounded())
                            )
                        )
                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.84))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.white.opacity(0.11), in: Capsule())
                    }

                    if let camelot = AutomixCamelotKey.resolve(deck.key) {
                        Text(camelot.code)
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(.black.opacity(0.88))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(
                                Capsule().fill(Color(red: camelot.red, green: camelot.green, blue: camelot.blue))
                            )
                    }
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(isOutgoing ? "Outgoing" : "Incoming"): \(deck.title) by \(deck.artist)")
    }
}

// MARK: - Dual-Deck 3-Band Waveform Canvas (Exact Android MixViewPopup.kt Palette)

private struct MixViewDualDeckCanvas: View {
    let model: MixTransitionViewModel
    let currentTimeSeconds: Double
    let isMixActive: Bool
    let mixProgress: Double

    // Android MixViewPopup.kt canonical DJ waveform palette
    private static let waveLowColor = Color(red: 0.180, green: 0.271, blue: 0.902)    // #2E45E6
    private static let waveMidColor = Color(red: 0.878, green: 0.545, blue: 0.208)    // #E08B35
    private static let waveHighColor = Color(red: 0.945, green: 0.867, blue: 0.769)   // #F1DDC4
    private static let frameBlueColor = Color(red: 0.227, green: 0.608, blue: 0.863)  // #3A9BDC
    private static let faderYellowColor = Color(red: 0.949, green: 0.761, blue: 0.188) // #F2C230

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            let deckGap: CGFloat = 12
            let deckH = max(44, (h - deckGap) * 0.5)
            let topRect = CGRect(x: 0, y: 0, width: w, height: deckH)
            let botRect = CGRect(x: 0, y: deckH + deckGap, width: w, height: deckH)

            // Overlap zone spans 24%...76% of the dual-deck viewport (mirrors Android MixViewPopup geometry)
            let boxStartX = w * 0.22
            let boxEndX = w * 0.78
            let boxW = boxEndX - boxStartX

            // Subtle deck backgrounds
            ctx.fill(Path(roundedRect: topRect, cornerRadius: 10), with: .color(Color.white.opacity(0.05)))
            ctx.fill(Path(roundedRect: botRect, cornerRadius: 10), with: .color(Color.white.opacity(0.05)))

            // Draw 3-band waveforms for both decks
            drawThreeBandWaveform(
                ctx: &ctx,
                rect: topRect,
                low: model.outgoing.waveLow,
                mid: model.outgoing.waveMid,
                high: model.outgoing.waveHigh,
                activeMinX: 0,
                activeMaxX: boxEndX
            )
            drawThreeBandWaveform(
                ctx: &ctx,
                rect: botRect,
                low: model.incoming.waveLow,
                mid: model.incoming.waveMid,
                high: model.incoming.waveHigh,
                activeMinX: boxStartX,
                activeMaxX: w
            )

            // Beat grid lines across overlap box
            for mark in model.beatMarks {
                let x = boxStartX + CGFloat(mark) * boxW
                var grid = Path()
                grid.move(to: CGPoint(x: x, y: topRect.minY + 4))
                grid.addLine(to: CGPoint(x: x, y: botRect.maxY - 4))
                ctx.stroke(grid, with: .color(Color.white.opacity(0.16)), style: StrokeStyle(lineWidth: 0.75))
            }

            // Open-ended #3A9BDC blend frames (outgoing closes right; incoming opens right)
            var topFrame = Path()
            topFrame.move(to: CGPoint(x: 2, y: topRect.minY + 1.5))
            topFrame.addLine(to: CGPoint(x: boxEndX, y: topRect.minY + 1.5))
            topFrame.addLine(to: CGPoint(x: boxEndX, y: topRect.maxY - 1.5))
            topFrame.addLine(to: CGPoint(x: 2, y: topRect.maxY - 1.5))
            ctx.stroke(
                topFrame,
                with: .color(Self.frameBlueColor.opacity(0.90)),
                style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round)
            )

            var botFrame = Path()
            botFrame.move(to: CGPoint(x: w - 2, y: botRect.minY + 1.5))
            botFrame.addLine(to: CGPoint(x: boxStartX, y: botRect.minY + 1.5))
            botFrame.addLine(to: CGPoint(x: boxStartX, y: botRect.maxY - 1.5))
            botFrame.addLine(to: CGPoint(x: w - 2, y: botRect.maxY - 1.5))
            ctx.stroke(
                botFrame,
                with: .color(Self.frameBlueColor.opacity(0.90)),
                style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round)
            )

            // Optional bass swap marker
            if model.bassSwapFraction > 0.05 && model.bassSwapFraction < 0.95 {
                let swapX = boxStartX + CGFloat(model.bassSwapFraction) * boxW
                var swapLine = Path()
                swapLine.move(to: CGPoint(x: swapX, y: topRect.minY + 3))
                swapLine.addLine(to: CGPoint(x: swapX, y: botRect.maxY - 3))
                ctx.stroke(
                    swapLine,
                    with: .color(Self.faderYellowColor.opacity(0.55)),
                    style: StrokeStyle(lineWidth: 1.1, dash: [3, 3])
                )
            }

            // Yellow #F2C230 fader curves across overlap window
            drawFaderCurve(ctx: &ctx, rect: topRect, samples: model.fadeOut, startX: boxStartX, endX: boxEndX)
            drawFaderCurve(ctx: &ctx, rect: botRect, samples: model.fadeIn, startX: boxStartX, endX: boxEndX)

            // Live playhead spanning both decks
            let playheadX: CGFloat = {
                if isMixActive {
                    return boxStartX + CGFloat(min(1, max(0, mixProgress))) * boxW
                }
                let blendDur = max(1.0, model.outEndSeconds - model.outStartSeconds)
                let preWindow = blendDur * 0.45
                if currentTimeSeconds < model.outStartSeconds - preWindow {
                    return 4
                }
                if currentTimeSeconds > model.outEndSeconds {
                    return boxEndX
                }
                if currentTimeSeconds < model.outStartSeconds {
                    let frac = (currentTimeSeconds - (model.outStartSeconds - preWindow)) / preWindow
                    return max(4, min(boxStartX, 4 + CGFloat(frac) * (boxStartX - 4)))
                }
                let mixFrac = (currentTimeSeconds - model.outStartSeconds) / blendDur
                return boxStartX + CGFloat(min(1, max(0, mixFrac))) * boxW
            }()

            var playhead = Path()
            playhead.move(to: CGPoint(x: playheadX, y: 0))
            playhead.addLine(to: CGPoint(x: playheadX, y: h))
            ctx.stroke(
                playhead,
                with: .color(Color.white.opacity(isMixActive ? 0.96 : 0.55)),
                style: StrokeStyle(lineWidth: isMixActive ? 2.0 : 1.25, lineCap: .round)
            )
        }
        .frame(height: 210)
        .accessibilityHidden(true)
    }

    private func drawThreeBandWaveform(
        ctx: inout GraphicsContext,
        rect: CGRect,
        low: [Float],
        mid: [Float],
        high: [Float],
        activeMinX: CGFloat,
        activeMaxX: CGFloat
    ) {
        let count = min(low.count, min(mid.count, high.count))
        guard count > 0 else { return }
        let step = rect.width / CGFloat(count)
        let barW = max(1.4, step * 0.68)
        let midY = rect.midY
        let maxHalfH = (rect.height - 12) * 0.5

        for i in 0..<count {
            let x = rect.minX + CGFloat(i) * step + (step - barW) * 0.5
            let inActiveRegion = (x + barW * 0.5) >= activeMinX && (x + barW * 0.5) <= activeMaxX
            let alpha: Double = inActiveRegion ? 0.95 : 0.32

            let lowH = max(2, CGFloat(low[i]) * maxHalfH)
            let midH = max(1.5, CGFloat(mid[i]) * maxHalfH)
            let highH = max(1, CGFloat(high[i]) * maxHalfH)

            ctx.fill(
                Path(roundedRect: CGRect(x: x, y: midY - lowH, width: barW, height: lowH * 2), cornerRadius: barW * 0.4),
                with: .color(Self.waveLowColor.opacity(alpha))
            )
            ctx.fill(
                Path(roundedRect: CGRect(x: x, y: midY - midH, width: barW, height: midH * 2), cornerRadius: barW * 0.4),
                with: .color(Self.waveMidColor.opacity(alpha))
            )
            ctx.fill(
                Path(roundedRect: CGRect(x: x, y: midY - highH, width: barW, height: highH * 2), cornerRadius: barW * 0.4),
                with: .color(Self.waveHighColor.opacity(alpha))
            )
        }
    }

    private func drawFaderCurve(
        ctx: inout GraphicsContext,
        rect: CGRect,
        samples: [Float],
        startX: CGFloat,
        endX: CGFloat
    ) {
        guard samples.count >= 2 else { return }
        let spanW = endX - startX
        let padY: CGFloat = 6
        let usableH = max(8, rect.height - padY * 2)
        var path = Path()
        for (i, sample) in samples.enumerated() {
            let frac = CGFloat(i) / CGFloat(samples.count - 1)
            let x = startX + frac * spanW
            let y = rect.maxY - padY - CGFloat(min(1, max(0, sample))) * usableH
            if i == 0 {
                path.move(to: CGPoint(x: x, y: y))
            } else {
                path.addLine(to: CGPoint(x: x, y: y))
            }
        }
        ctx.stroke(
            path,
            with: .color(Self.faderYellowColor.opacity(0.95)),
            style: StrokeStyle(lineWidth: 2.0, lineCap: .round, lineJoin: .round)
        )
    }
}
