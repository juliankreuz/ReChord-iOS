// ReChordPlayerUI — Unified Audio Quality Tier Badge with fixed reserved height
// across all 5 Now Playing layouts (Default, Vinyl, Poster, Tape Deck, Speaker — portrait & landscape).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordCore
import ReChordDesignSystem
import SwiftUI

/// Single source of truth for the Now Playing audio quality & format pill across all layouts.
/// Strictly driven by measured `PlaybackAudioFormat` (never faked): renders earned tier badges
/// (`Hi-Res Lossless`, `Lossless`, `Dolby Atmos`, `High quality`, pulsing `Upgrading quality`
/// with `waveform.badge.plus`) alongside the live codec/rate/bitrate, and reserves an exact
/// fixed vertical height even when empty so surrounding Now Playing chrome never shifts.
public struct AudioQualityTierBadge: View {
    public static let standardHeight: CGFloat = 26
    public static let compactHeight: CGFloat = 22

    public let format: PlaybackAudioFormat
    public let fallbackFormatText: String?
    public let isUpgrading: Bool
    public let compact: Bool
    public let reduceMotion: Bool
    public let hapticEnabled: Bool
    public let onTap: () -> Void

    @State private var pulseOpacity: Double = 1.0

    public init(
        format: PlaybackAudioFormat,
        fallbackFormatText: String? = nil,
        isUpgrading: Bool = false,
        compact: Bool = false,
        reduceMotion: Bool = false,
        hapticEnabled: Bool = true,
        onTap: @escaping () -> Void
    ) {
        self.format = format
        self.fallbackFormatText = fallbackFormatText
        self.isUpgrading = isUpgrading
        self.compact = compact
        self.reduceMotion = reduceMotion
        self.hapticEnabled = hapticEnabled
        self.onTap = onTap
    }

    private var fixedHeight: CGFloat {
        compact ? Self.compactHeight : Self.standardHeight
    }

    private var tier: AudioQualityTier {
        format.qualityTier(isUpgrading: isUpgrading)
    }

    private var measuredTechText: String? {
        format.technicalBadgeText ?? fallbackFormatText
    }

    private var labelText: String? {
        switch tier {
        case .upgrading:
            return ReChordL10n.string("upgrading_quality", fallback: "Upgrading quality")
        case .hiResLossless:
            let base = ReChordL10n.string("hi_res_lossless", fallback: "Hi-Res Lossless")
            if let tech = measuredTechText {
                return compact ? "Hi-Res · \(tech)" : "\(base) · \(tech)"
            }
            return base
        case .lossless:
            let base = ReChordL10n.string("lossless", fallback: "Lossless")
            if let tech = measuredTechText {
                return "\(base) · \(tech)"
            }
            return base
        case .dolbyAtmos:
            return ReChordL10n.string("dolby_atmos", fallback: "Dolby Atmos")
        case .highQuality:
            let base = ReChordL10n.string("high_quality", fallback: "High quality")
            if let tech = measuredTechText {
                return compact ? "HQ · \(tech)" : "\(base) · \(tech)"
            }
            return base
        case .none:
            return measuredTechText
        }
    }

    private var iconName: String {
        switch tier {
        case .upgrading: return "waveform.badge.plus"
        case .hiResLossless, .lossless: return "waveform.circle.fill"
        case .dolbyAtmos: return "dot.radiowaves.left.and.right"
        case .highQuality: return "headphones"
        case .none: return "waveform"
        }
    }

    private var foregroundColor: Color {
        switch tier {
        case .hiResLossless: return ReChordPalette.hiResGold
        case .lossless, .dolbyAtmos: return .white.opacity(0.92)
        case .highQuality: return .white.opacity(0.82)
        case .upgrading: return .white.opacity(0.78)
        case .none: return .white.opacity(0.76)
        }
    }

    private var backgroundColor: Color {
        switch tier {
        case .hiResLossless: return ReChordPalette.hiResGold.opacity(0.16)
        case .lossless, .dolbyAtmos: return Color.white.opacity(0.12)
        case .highQuality, .upgrading: return Color.white.opacity(0.09)
        case .none: return Color.white.opacity(0.08)
        }
    }

    public var body: some View {
        ZStack {
            if let labelText {
                Button {
                    ReChordHaptics.tap(enabled: hapticEnabled)
                    onTap()
                } label: {
                    HStack(spacing: compact ? 4 : 5) {
                        Image(systemName: iconName)
                            .font(.system(size: compact ? 9.5 : 10.5, weight: .semibold))
                            .opacity(tier == .upgrading ? pulseOpacity : 1.0)
                        Text(labelText)
                            .font(.system(size: compact ? 10.5 : 11.5, weight: .semibold).monospacedDigit())
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                    }
                    .foregroundStyle(foregroundColor)
                    .padding(.horizontal, compact ? 7.5 : 9.5)
                    .frame(height: fixedHeight)
                    .background(backgroundColor, in: Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                tier == .hiResLossless ? ReChordPalette.hiResGold.opacity(0.28) : Color.white.opacity(0.12),
                                lineWidth: 0.6
                            )
                    )
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(labelText)
                .task(id: tier == .upgrading && !reduceMotion) {
                    if tier == .upgrading && !reduceMotion {
                        pulseOpacity = 1.0
                        withAnimation(.easeInOut(duration: 0.85).repeatForever(autoreverses: true)) {
                            pulseOpacity = 0.38
                        }
                    } else {
                        withAnimation(nil) {
                            pulseOpacity = 1.0
                        }
                    }
                }
            } else {
                // Reserve identical height when no format has loaded yet so layout never shifts.
                Color.clear
                    .frame(width: 1, height: fixedHeight)
                    .accessibilityHidden(true)
            }
        }
        .frame(height: fixedHeight)
        .animation(nil, value: labelText)
    }
}
