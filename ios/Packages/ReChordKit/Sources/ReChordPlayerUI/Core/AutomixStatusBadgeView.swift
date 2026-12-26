// ReChordPlayerUI — Monochrome Liquid Glass live AutoMix status indicator badge (Android AutomixStatusUi.kt parity).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordCore
import ReChordDesignSystem
import SwiftUI

/// Live AutoMix status pill displayed in Now Playing during active transitions (and previewed in Automix Settings).
public struct AutomixStatusBadgeView: View {
    public let status: AutomixLiveStatus
    public let reduceMotion: Bool
    public let compact: Bool

    @Environment(\.rechordReduceDynamicBlur) private var reduceDynamicBlur
    @State private var pulse = false

    public init(
        status: AutomixLiveStatus,
        reduceMotion: Bool = false,
        compact: Bool = false
    ) {
        self.status = status
        self.reduceMotion = reduceMotion
        self.compact = compact
    }

    private var phaseLabel: String {
        if status.phase == .rampingTempo, status.hasTempoRamp {
            return String(
                format: ReChordL10n.string(
                    "automix_phase_ramping_tempo_bpm",
                    fallback: "Ramping %1$d → %2$d BPM"
                ),
                status.outgoingBpm,
                status.incomingBpm
            )
        }
        return ReChordL10n.string(status.phase.localizationKey, fallback: status.phase.fallbackLabel)
    }

    private var tempoSummary: String? {
        if status.phase == .rampingTempo && status.hasTempoRamp {
            return nil
        }
        guard status.outgoingBpm > 0, status.incomingBpm > 0 else {
            return nil
        }
        if status.outgoingBpm == status.incomingBpm { return "\(status.outgoingBpm) BPM" }
        return "\(status.outgoingBpm) → \(status.incomingBpm) BPM"
    }

    private var activeTechniqueTags: [String] {
        var tags: [String] = []
        if status.beatmatched && status.phase != .beatmatching {
            tags.append(ReChordL10n.string("automix_chip_beatmatch", fallback: "Beatmatch"))
        }
        if status.bassSwapActive && status.phase != .swappingBass {
            tags.append(ReChordL10n.string("automix_chip_bass_swap", fallback: "Bass Swap"))
        }
        if status.filterActive && status.phase != .filterSweep {
            tags.append(ReChordL10n.string("automix_chip_filter", fallback: "Filter"))
        }
        if status.loudnessActive && status.phase != .levelingVolume {
            tags.append(ReChordL10n.string("automix_chip_loudness", fallback: "Loudness"))
        }
        if status.harmonicMatch {
            tags.append(ReChordL10n.string("automix_chip_key_match", fallback: "Key Match"))
        }
        return tags
    }

    public var body: some View {
        HStack(spacing: compact ? 5 : 7) {
            Circle()
                .fill(Color.white)
                .frame(width: compact ? 5 : 6, height: compact ? 5 : 6)
                .scaleEffect(pulse ? 1.25 : 0.85)
                .opacity(pulse ? 1.0 : 0.55)

            Text(phaseLabel)
                .font(.system(size: compact ? 10.5 : 11.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.94))
                .lineLimit(1)
                .layoutPriority(1)

            if let tempo = tempoSummary {
                Text(tempo)
                    .font(.system(size: compact ? 10 : 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(1)
                    .layoutPriority(0.8)
            }

            if !compact {
                ForEach(activeTechniqueTags.prefix(1), id: \.self) { tag in
                    Text(tag)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.86))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.white.opacity(0.14), in: Capsule())
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, compact ? 9 : 11)
        .padding(.vertical, compact ? 4 : 5.5)
        .background {
            if reduceDynamicBlur {
                Capsule(style: .continuous)
                    .fill(Color(white: 0.14))
            } else {
                ZStack {
                    Capsule(style: .continuous)
                        .fill(.ultraThinMaterial)
                    Capsule(style: .continuous)
                        .fill(Color.black.opacity(0.58))
                }
                .environment(\.colorScheme, .dark)
            }
        }
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.75)
        )
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            ReChordL10n.string("automix_live_badge_a11y", fallback: "AutoMix active") + ": \(phaseLabel)"
        )
    }
}
