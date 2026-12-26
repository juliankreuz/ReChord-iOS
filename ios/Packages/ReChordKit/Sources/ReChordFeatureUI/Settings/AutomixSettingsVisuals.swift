// ReChordFeatureUI — Monochrome Automix settings preview visuals (Android AutomixSettingsVisuals.kt parity).
// Single-clock driven animations with 0 Hz static fallback when disabled, Pure Path active, or Reduce Motion enabled.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordCore
import ReChordDesignSystem
import SwiftUI

// MARK: - Monochrome Preview Card Container

struct AutomixPreviewCard<Content: View>: View {
    let colors: ReChordColors
    let dimmed: Bool
    @ViewBuilder let content: () -> Content

    init(colors: ReChordColors, dimmed: Bool = false, @ViewBuilder content: @escaping () -> Content) {
        self.colors = colors
        self.dimmed = dimmed
        self.content = content
    }

    var body: some View {
        content()
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(colors.surfaceContainerHigh.opacity(colors.isDark ? 0.55 : 0.72))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(colors.outline.opacity(0.65), lineWidth: 0.75)
            )
            .padding(.horizontal, 14)
            .padding(.bottom, 10)
            .opacity(dimmed ? 0.45 : 1.0)
            .accessibilityHidden(true)
    }
}

// MARK: - 1. Transition Style Envelope Preview (28 Capsule Bars + Contour Curves)

struct AutomixStylePreview: View {
    let preset: AutomixStylePreset
    let phase: Double
    let compact: Bool
    let colors: ReChordColors

    private static let capsuleCount = 28

    private var curveTag: String {
        switch preset {
        case .auto, .smooth:
            return ReChordL10n.string("automix_preview_curve_scurve", fallback: "S-Curve")
        case .rise:
            return ReChordL10n.string("automix_preview_curve_filter", fallback: "Filter")
        case .clubBlend:
            return ReChordL10n.string("automix_preview_curve_bass_swap", fallback: "Bass Swap")
        case .fade:
            return ReChordL10n.string("automix_preview_curve_low_cpu", fallback: "Low CPU")
        }
    }

    var body: some View {
        HStack(spacing: compact ? 8 : 10) {
            Canvas { ctx, size in
                let w = size.width
                let h = size.height
                let count = Self.capsuleCount
                let gap: CGFloat = compact ? 1.5 : 2.0
                let barW = max(1.5, (w - CGFloat(count - 1) * gap) / CGFloat(count))
                let maxBarH = h - 6
                let primaryColor = colors.onBackground
                let secondaryColor = colors.onSurfaceVariant

                var outPath = Path()
                var inPath = Path()

                for i in 0..<count {
                    let t = Double(i) / Double(max(1, count - 1))
                    let env = AutomixArtworkRevealMath.styleEnvelopePair(preset: preset, x: t)
                    let x = CGFloat(i) * (barW + gap)

                    let outH = max(2.0, CGFloat(env.outgoing) * maxBarH * 0.82)
                    let inH = max(2.0, CGFloat(env.incoming) * maxBarH * 0.82)

                    let outRect = CGRect(
                        x: x,
                        y: (h - outH) * 0.5,
                        width: barW,
                        height: outH
                    )
                    let inRect = CGRect(
                        x: x,
                        y: (h - inH) * 0.5,
                        width: barW,
                        height: inH
                    )

                    let dist = abs(t - phase)
                    let glow = max(0.0, 1.0 - dist / 0.16)

                    let outAlpha = (0.18 + 0.45 * env.outgoing) + glow * 0.25
                    let inAlpha = (0.16 + 0.55 * env.incoming) + glow * 0.28

                    ctx.fill(
                        Path(roundedRect: outRect, cornerRadius: barW * 0.5),
                        with: .color(secondaryColor.opacity(min(0.95, outAlpha)))
                    )
                    ctx.fill(
                        Path(roundedRect: inRect, cornerRadius: barW * 0.5),
                        with: .color(primaryColor.opacity(min(0.98, inAlpha)))
                    )

                    let cx = x + barW * 0.5
                    let outY = h - 3 - CGFloat(env.outgoing) * (h - 6)
                    let inY = h - 3 - CGFloat(env.incoming) * (h - 6)
                    if i == 0 {
                        outPath.move(to: CGPoint(x: cx, y: outY))
                        inPath.move(to: CGPoint(x: cx, y: inY))
                    } else {
                        outPath.addLine(to: CGPoint(x: cx, y: outY))
                        inPath.addLine(to: CGPoint(x: cx, y: inY))
                    }
                }

                ctx.stroke(
                    outPath,
                    with: .color(secondaryColor.opacity(0.62)),
                    style: StrokeStyle(lineWidth: compact ? 1.1 : 1.4, lineCap: .round, lineJoin: .round, dash: [3, 2])
                )
                ctx.stroke(
                    inPath,
                    with: .color(primaryColor.opacity(0.88)),
                    style: StrokeStyle(lineWidth: compact ? 1.3 : 1.6, lineCap: .round, lineJoin: .round)
                )

                let sweepX = CGFloat(phase) * w
                var playhead = Path()
                playhead.move(to: CGPoint(x: sweepX, y: 2))
                playhead.addLine(to: CGPoint(x: sweepX, y: h - 2))
                ctx.stroke(
                    playhead,
                    with: .color(primaryColor.opacity(0.55)),
                    style: StrokeStyle(lineWidth: 1.2, lineCap: .round)
                )
            }
            .frame(height: compact ? 28 : 42)

            if !compact {
                Text(curveTag)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(colors.onBackground)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        Capsule()
                            .fill(colors.onBackground.opacity(colors.isDark ? 0.12 : 0.08))
                    )
                    .fixedSize()
            }
        }
    }
}

// MARK: - 2. Performance Mode 3-Segment Meter Preview

struct AutomixPerformancePreview: View {
    let mode: AutomixPerformanceMode
    let compact: Bool
    let colors: ReChordColors

    private var activeSegments: Int {
        switch mode {
        case .efficient: return 1
        case .balanced: return 2
        case .performance: return 3
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 4) {
                ForEach(1...3, id: \.self) { index in
                    Capsule()
                        .fill(index <= activeSegments ? colors.onBackground : colors.outline.opacity(0.55))
                        .frame(width: compact ? 14 : 26, height: compact ? 5 : 6)
                }
            }

            if !compact {
                Spacer(minLength: 8)
                Text(ReChordL10n.string(mode.previewLabelKey, fallback: mode.fallbackPreviewLabel))
                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(colors.onSurfaceVariant)
                    .lineLimit(1)
            }
        }
    }
}

// MARK: - 3. Loudness Matching Preview

struct AutomixLoudnessMatchPreview: View {
    let enabled: Bool
    let colors: ReChordColors

    private let levelsOff: [CGFloat] = [0.95, 0.88, 0.92, 0.42, 0.36, 0.46]
    private let levelsOn: [CGFloat] = [0.68, 0.72, 0.70, 0.69, 0.71, 0.68]

    var body: some View {
        HStack(spacing: 10) {
            Canvas { ctx, size in
                let bars = enabled ? levelsOn : levelsOff
                let w = size.width
                let h = size.height
                let count = bars.count
                let gap: CGFloat = 5
                let barW = max(6, (w - CGFloat(count - 1) * gap) / CGFloat(count))

                if enabled {
                    let refY = h * 0.29
                    var refLine = Path()
                    refLine.move(to: CGPoint(x: 0, y: refY))
                    refLine.addLine(to: CGPoint(x: w, y: refY))
                    ctx.stroke(
                        refLine,
                        with: .color(colors.onBackground.opacity(0.45)),
                        style: StrokeStyle(lineWidth: 1, dash: [3, 3])
                    )
                }

                for (idx, level) in bars.enumerated() {
                    let bh = max(4, level * (h - 4))
                    let x = CGFloat(idx) * (barW + gap)
                    let rect = CGRect(x: x, y: h - bh, width: barW, height: bh)
                    let isIncoming = idx >= 3
                    let fillColor = isIncoming
                        ? colors.onBackground.opacity(enabled ? 0.9 : 0.45)
                        : colors.onSurfaceVariant.opacity(enabled ? 0.65 : 0.75)
                    ctx.fill(Path(roundedRect: rect, cornerRadius: 3), with: .color(fillColor))
                }
            }
            .frame(height: 28)

            Text(
                enabled
                    ? ReChordL10n.string("automix_preview_matched", fallback: "Matched")
                    : ReChordL10n.string("off", fallback: "Off")
            )
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(enabled ? colors.onBackground : colors.onSurfaceVariant)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Capsule().fill(colors.onBackground.opacity(colors.isDark ? 0.12 : 0.08)))
            .fixedSize()
        }
    }
}

// MARK: - 4. Harmonic Key-Aware Mixing Preview

struct AutomixHarmonicKeyPreview: View {
    let enabled: Bool
    let colors: ReChordColors

    var body: some View {
        HStack(spacing: 8) {
            keyBadge("8A", emphasized: enabled)

            Canvas { ctx, size in
                let midY = size.height * 0.5
                var path = Path()
                if enabled {
                    path.move(to: CGPoint(x: 2, y: midY))
                    path.addQuadCurve(
                        to: CGPoint(x: size.width - 2, y: midY),
                        control: CGPoint(x: size.width * 0.5, y: 2)
                    )
                } else {
                    path.move(to: CGPoint(x: 2, y: midY))
                    path.addLine(to: CGPoint(x: size.width - 2, y: midY))
                }
                ctx.stroke(
                    path,
                    with: .color(enabled ? colors.onBackground.opacity(0.8) : colors.onSurfaceVariant.opacity(0.45)),
                    style: StrokeStyle(
                        lineWidth: 1.5,
                        lineCap: .round,
                        dash: enabled ? [] : [3, 3]
                    )
                )
            }
            .frame(height: 18)

            keyBadge("9A", emphasized: enabled)

            Spacer(minLength: 6)

            Text(
                enabled
                    ? ReChordL10n.string("automix_preview_blend", fallback: "Blend")
                    : ReChordL10n.string("automix_preview_cut", fallback: "Cut")
            )
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(enabled ? colors.onBackground : colors.onSurfaceVariant)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Capsule().fill(colors.onBackground.opacity(colors.isDark ? 0.12 : 0.08)))
            .fixedSize()
        }
    }

    private func keyBadge(_ code: String, emphasized: Bool) -> some View {
        Text(code)
            .font(.system(size: 11.5, weight: .bold, design: .monospaced))
            .foregroundStyle(emphasized ? colors.background : colors.onSurfaceVariant)
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(
                Capsule().fill(emphasized ? colors.onBackground : colors.onBackground.opacity(colors.isDark ? 0.12 : 0.08))
            )
    }
}

// MARK: - 5. Live Mixing Badge Preview

struct AutomixLiveBadgePreview: View {
    let enabled: Bool
    let phase: Double
    let colors: ReChordColors

    var body: some View {
        HStack {
            if enabled {
                HStack(spacing: 6) {
                    Circle()
                        .fill(colors.onBackground)
                        .frame(width: 6, height: 6)
                        .opacity(0.45 + 0.55 * sin(phase * .pi))

                    Text(ReChordL10n.string("automix_preview_live_sample", fallback: "Beatmatching · 122 → 124 BPM"))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(colors.onBackground)
                        .lineLimit(1)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    Capsule()
                        .fill(colors.onBackground.opacity(colors.isDark ? 0.12 : 0.08))
                )
                .overlay(
                    Capsule()
                        .stroke(colors.outline.opacity(0.8), lineWidth: 0.75)
                )
            } else {
                Text(ReChordL10n.string("automix_preview_hidden", fallback: "Hidden during mix"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(colors.onSurfaceVariant)
            }
            Spacer(minLength: 0)
        }
    }
}

// MARK: - 6. Smart Queue Ordering Preview

struct AutomixSmartQueuePreview: View {
    let enabled: Bool
    let colors: ReChordColors

    private var chips: [(bpm: String, key: String)] {
        if enabled {
            return [("122", "8A"), ("124", "9A"), ("126", "9A")]
        } else {
            return [("122", "8A"), ("94", "2B"), ("138", "11A")]
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(chips.enumerated()), id: \.offset) { idx, item in
                if idx > 0 {
                    Image(systemName: "arrow.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(colors.onSurfaceVariant.opacity(0.75))
                        .flipsForRightToLeftLayoutDirection(true)
                }
                HStack(spacing: 4) {
                    Text(item.bpm)
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(enabled ? colors.onBackground : colors.onSurfaceVariant)
                    Text(item.key)
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(colors.onSurfaceVariant)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(colors.onBackground.opacity(colors.isDark ? 0.12 : 0.08))
                )
            }
            Spacer(minLength: 0)
        }
    }
}

// MARK: - 7. Art Transition Preview

struct AutomixArtTransitionPreview: View {
    let enabled: Bool
    let phase: Double
    let colors: ReChordColors

    var body: some View {
        let reveal = enabled ? AutomixArtworkRevealMath.easedReveal(progress: phase) : (phase >= 0.5 ? 1.0 : 0.0)
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(colors.onBackground.opacity(colors.isDark ? 0.12 : 0.08))
                    .overlay(
                        Image(systemName: "opticaldisc")
                            .font(.system(size: 14))
                            .foregroundStyle(colors.onSurfaceVariant.opacity(0.85))
                    )

                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(colors.onBackground)
                    .overlay(
                        Image(systemName: "waveform")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(colors.background)
                    )
                    .opacity(reveal)
            }
            .frame(width: 34, height: 34)
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(colors.onBackground.opacity(0.75))
                    .frame(width: 78, height: 6)
                RoundedRectangle(cornerRadius: 2)
                    .fill(colors.onSurfaceVariant.opacity(0.45))
                    .frame(width: 52, height: 5)
            }

            Spacer(minLength: 8)

            Text(
                enabled
                    ? ReChordL10n.string("automix_preview_fade", fallback: "Fade")
                    : ReChordL10n.string("automix_preview_snap", fallback: "Snap")
            )
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(enabled ? colors.onBackground : colors.onSurfaceVariant)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Capsule().fill(colors.onBackground.opacity(colors.isDark ? 0.12 : 0.08)))
            .fixedSize()
        }
    }
}

// MARK: - 8. Mini-Player Art Transition Preview

struct AutomixMiniArtTransitionPreview: View {
    let enabled: Bool
    let phase: Double
    let colors: ReChordColors

    var body: some View {
        let reveal = enabled ? AutomixArtworkRevealMath.easedReveal(progress: phase) : (phase >= 0.5 ? 1.0 : 0.0)
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(colors.surfaceContainerHigh)
                        .overlay(
                            Image(systemName: "music.note")
                                .font(.system(size: 10))
                                .foregroundStyle(colors.onSurfaceVariant)
                        )
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(colors.onBackground)
                        .overlay(
                            Image(systemName: "sparkles")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(colors.background)
                        )
                        .opacity(reveal)
                }
                .frame(width: 24, height: 24)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(colors.onBackground.opacity(0.72))
                        .frame(width: 64, height: 5)
                    RoundedRectangle(cornerRadius: 2)
                        .fill(colors.onSurfaceVariant.opacity(0.4))
                        .frame(width: 40, height: 4)
                }

                Spacer(minLength: 4)

                Image(systemName: "play.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(colors.onBackground.opacity(0.8))
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(
                Capsule()
                    .fill(colors.onBackground.opacity(colors.isDark ? 0.12 : 0.08))
            )

            Text(
                enabled
                    ? ReChordL10n.string("automix_preview_fade", fallback: "Fade")
                    : ReChordL10n.string("automix_preview_snap", fallback: "Snap")
            )
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(enabled ? colors.onBackground : colors.onSurfaceVariant)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Capsule().fill(colors.onBackground.opacity(colors.isDark ? 0.12 : 0.08)))
            .fixedSize()
        }
    }
}

// MARK: - Monochrome BETA Badge

struct AutomixBetaBadge: View {
    let colors: ReChordColors

    var body: some View {
        Text("BETA")
            .font(.system(size: 9.5, weight: .bold, design: .rounded))
            .tracking(0.5)
            .foregroundStyle(colors.onBackground)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                Capsule()
                    .fill(colors.onBackground.opacity(colors.isDark ? 0.12 : 0.08))
            )
            .overlay(
                Capsule()
                    .stroke(colors.outline, lineWidth: 0.75)
            )
    }
}
