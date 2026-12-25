// ReChordFeatureUI — Dedicated Automix Settings subpage (Android AutomixSettingsScreen.kt v1.32.4 parity).
// Strict monochrome iOS HIG styling with custom transition-curve previews and live Liquid Glass badge preview.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordDesignSystem
import ReChordPlayerUI
import SwiftUI

struct AutomixSettingsView: View {
    let player: ReChordPlayerEngine

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private var isBypassedByPurePath: Bool {
        player.isEffectivePurePathActive
    }

    private var isAutomixControlsDisabled: Bool {
        isBypassedByPurePath || !player.settings.automixEnabled
    }

    private var previewStatus: AutomixLiveStatus {
        let phase: AutomixLivePhase = switch player.settings.automixStylePreset {
        case .auto, .clubBlend: .beatmatching
        case .smooth: .blending
        case .rise: .filterSweep
        case .fade: .handingOver
        }
        return AutomixLiveStatus(
            phase: phase,
            outgoingBpm: 122,
            incomingBpm: 124,
            beatmatched: player.settings.automixStylePreset != .fade,
            bassSwapActive: player.settings.automixStylePreset == .clubBlend || player.settings.automixStylePreset == .auto,
            filterActive: player.settings.automixStylePreset == .rise,
            loudnessActive: player.settings.automixLoudnessMatch,
            harmonicMatch: player.settings.automixHarmonicAware,
            progress: 0.48
        )
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                // Group 1: Master Automix Toggle
                ReChordSettingsGroup(
                    header: ReChordL10n.string("automix_engine_section", fallback: "Transition Engine"),
                    footer: isBypassedByPurePath
                        ? ReChordL10n.string(
                            "automix_pure_path_footer",
                            fallback: "AutoMix is temporarily bypassed while Pure Path bit-perfect mode is active."
                        )
                        : ReChordL10n.string(
                            "automix_footer",
                            fallback: "Analyzes tempo, beat grids, loudness, and musical key to create seamless DJ-style transitions between songs."
                        ),
                    topSpacing: 16,
                    colors: colors
                ) {
                    ReChordSettingsToggleRow(
                        icon: "waveform.path.ecg",
                        title: ReChordL10n.string("automix", fallback: "AutoMix"),
                        subtitle: ReChordL10n.string(
                            "automix_subtitle",
                            fallback: "Seamless beat-matched and loudness-balanced transitions"
                        ),
                        isOn: Binding(
                            get: { player.settings.automixEnabled },
                            set: { enabled in
                                player.settings.automixEnabled = enabled
                                player.syncDspSettings()
                                if enabled {
                                    player.applySmartQueueOrderingIfEligible()
                                }
                                player.refreshAutomixPlanIfNeeded()
                            }
                        ),
                        disabled: isBypassedByPurePath,
                        colors: colors
                    )
                }

                // Group 2: Transition Style Presets with Monochrome Curve Previews
                ReChordSettingsGroup(
                    header: ReChordL10n.string("automix_style_title", fallback: "Transition style"),
                    colors: colors
                ) {
                    ForEach(Array(AutomixStylePreset.allCases.enumerated()), id: \.element.id) { index, preset in
                        if index > 0 {
                            ReChordRowDivider(startInset: 68, colors: colors)
                        }
                        presetRow(preset)
                    }
                }
                .opacity(isAutomixControlsDisabled ? 0.45 : 1.0)
                .disabled(isAutomixControlsDisabled)

                // Group 3: Mixing Intelligence
                ReChordSettingsGroup(
                    header: ReChordL10n.string("automix_intelligence_section", fallback: "Mixing Intelligence"),
                    colors: colors
                ) {
                    ReChordSettingsToggleRow(
                        icon: "dial.medium",
                        title: ReChordL10n.string("automix_loudness_title", fallback: "Loudness matching"),
                        subtitle: ReChordL10n.string(
                            "automix_loudness_subtitle",
                            fallback: "Gently match perceived volume across the handoff without boosting peaks"
                        ),
                        isOn: Binding(
                            get: { player.settings.automixLoudnessMatch },
                            set: {
                                player.settings.automixLoudnessMatch = $0
                                player.refreshAutomixPlanIfNeeded()
                            }
                        ),
                        disabled: isAutomixControlsDisabled,
                        colors: colors
                    )

                    ReChordRowDivider(colors: colors)

                    ReChordSettingsToggleRow(
                        icon: "music.quarternote.3",
                        title: ReChordL10n.string("automix_harmonic_title", fallback: "Harmonic key-aware mixing"),
                        subtitle: ReChordL10n.string(
                            "automix_harmonic_subtitle",
                            fallback: "Soften blends when musical keys clash and hold longer overlaps when keys match"
                        ),
                        isOn: Binding(
                            get: { player.settings.automixHarmonicAware },
                            set: {
                                player.settings.automixHarmonicAware = $0
                                player.refreshAutomixPlanIfNeeded()
                            }
                        ),
                        disabled: isAutomixControlsDisabled,
                        colors: colors
                    )

                    ReChordRowDivider(colors: colors)

                    ReChordSettingsToggleRow(
                        icon: "line.3.horizontal.decrease.circle",
                        title: ReChordL10n.string("automix_smart_queue_title", fallback: "Smart queue ordering"),
                        subtitle: ReChordL10n.string(
                            "automix_smart_queue_subtitle",
                            fallback: "Order shuffled and mixed queues by tempo and harmonic compatibility"
                        ),
                        isOn: Binding(
                            get: { player.settings.automixSmartQueueOrder },
                            set: { enabled in
                                player.settings.automixSmartQueueOrder = enabled
                                if enabled {
                                    player.applySmartQueueOrderingIfEligible()
                                    player.refreshAutomixPlanIfNeeded()
                                }
                            }
                        ),
                        disabled: isAutomixControlsDisabled,
                        colors: colors
                    )
                }

                // Group 4: Live Mixing Indicator & Preview
                ReChordSettingsGroup(
                    header: ReChordL10n.string("automix_live_section", fallback: "Live Indicator"),
                    colors: colors
                ) {
                    ReChordSettingsToggleRow(
                        icon: "sparkles",
                        title: ReChordL10n.string("automix_live_badge_title", fallback: "Show Live Mixing badge"),
                        subtitle: ReChordL10n.string(
                            "automix_live_badge_subtitle",
                            fallback: "Display real-time BPM ramp and transition phase in Now Playing"
                        ),
                        isOn: Binding(
                            get: { player.settings.automixLiveBadge },
                            set: { player.settings.automixLiveBadge = $0 }
                        ),
                        disabled: isAutomixControlsDisabled,
                        colors: colors
                    )

                    if player.settings.automixLiveBadge {
                        ReChordRowDivider(startInset: 16, colors: colors)

                        VStack(spacing: 8) {
                            AutomixStatusBadgeView(
                                status: previewStatus,
                                reduceMotion: systemReduceMotion || player.settings.reduceAnimation,
                                compact: false
                            )
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .padding(.horizontal, 12)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color(white: colors.isDark ? 0.08 : 0.14))
                        )
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .opacity(isAutomixControlsDisabled ? 0.55 : 1.0)
                    }
                }
            }
            .padding(.bottom, 28)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle(ReChordL10n.string("automix", fallback: "AutoMix"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func presetRow(_ preset: AutomixStylePreset) -> some View {
        let isSelected = player.settings.automixStylePreset == preset
        return Button {
            ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
            player.settings.automixStylePreset = preset
            player.refreshAutomixPlanIfNeeded()
        } label: {
            HStack(spacing: 12) {
                AutomixStyleCurvePreview(preset: preset, isSelected: isSelected, colors: colors)
                    .frame(width: 44, height: 30)

                VStack(alignment: .leading, spacing: 2) {
                    Text(ReChordL10n.string(preset.titleLocalizationKey, fallback: preset.fallbackTitle))
                        .font(.system(size: 16, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(colors.onBackground)
                    Text(ReChordL10n.string(preset.subtitleLocalizationKey, fallback: preset.fallbackSubtitle))
                        .font(.system(size: 12.5))
                        .foregroundStyle(colors.onSurfaceVariant)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 8)

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(colors.primary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(minHeight: 54)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Monochrome Transition Curve Thumbnail

private struct AutomixStyleCurvePreview: View {
    let preset: AutomixStylePreset
    let isSelected: Bool
    let colors: ReChordColors

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            let insetX: CGFloat = 4
            let topY: CGFloat = 6
            let botY: CGFloat = h - 6
            let spanW = w - insetX * 2
            let spanH = botY - topY

            let outStroke = isSelected ? colors.primary : colors.onSurfaceVariant.opacity(0.75)
            let inStroke = isSelected ? colors.primary.opacity(0.65) : colors.onSurfaceVariant.opacity(0.45)

            var outgoing = Path()
            var incoming = Path()

            switch preset {
            case .auto:
                // Balanced S-curve overlap
                outgoing.move(to: CGPoint(x: insetX, y: topY))
                outgoing.addCurve(
                    to: CGPoint(x: insetX + spanW, y: botY),
                    control1: CGPoint(x: insetX + spanW * 0.45, y: topY),
                    control2: CGPoint(x: insetX + spanW * 0.55, y: botY)
                )
                incoming.move(to: CGPoint(x: insetX, y: botY))
                incoming.addCurve(
                    to: CGPoint(x: insetX + spanW, y: topY),
                    control1: CGPoint(x: insetX + spanW * 0.45, y: botY),
                    control2: CGPoint(x: insetX + spanW * 0.55, y: topY)
                )

            case .smooth:
                // Wide gentle equal-power arc
                outgoing.move(to: CGPoint(x: insetX, y: topY))
                outgoing.addQuadCurve(
                    to: CGPoint(x: insetX + spanW, y: botY),
                    control: CGPoint(x: insetX + spanW * 0.65, y: topY + spanH * 0.12)
                )
                incoming.move(to: CGPoint(x: insetX, y: botY))
                incoming.addQuadCurve(
                    to: CGPoint(x: insetX + spanW, y: topY),
                    control: CGPoint(x: insetX + spanW * 0.35, y: topY + spanH * 0.12)
                )

            case .rise:
                // Rising filter sweep ramp before sharp handoff
                outgoing.move(to: CGPoint(x: insetX, y: topY + spanH * 0.1))
                outgoing.addLine(to: CGPoint(x: insetX + spanW * 0.65, y: topY + spanH * 0.35))
                outgoing.addLine(to: CGPoint(x: insetX + spanW, y: botY))

                incoming.move(to: CGPoint(x: insetX, y: botY))
                incoming.addQuadCurve(
                    to: CGPoint(x: insetX + spanW, y: topY),
                    control: CGPoint(x: insetX + spanW * 0.72, y: botY - spanH * 0.15)
                )

            case .clubBlend:
                // Tight step bass-swap plateau in the center
                outgoing.move(to: CGPoint(x: insetX, y: topY))
                outgoing.addLine(to: CGPoint(x: insetX + spanW * 0.45, y: topY))
                outgoing.addLine(to: CGPoint(x: insetX + spanW * 0.55, y: botY))
                outgoing.addLine(to: CGPoint(x: insetX + spanW, y: botY))

                incoming.move(to: CGPoint(x: insetX, y: botY))
                incoming.addLine(to: CGPoint(x: insetX + spanW * 0.45, y: botY))
                incoming.addLine(to: CGPoint(x: insetX + spanW * 0.55, y: topY))
                incoming.addLine(to: CGPoint(x: insetX + spanW, y: topY))

            case .fade:
                // Linear/clean crossfade X
                outgoing.move(to: CGPoint(x: insetX, y: topY))
                outgoing.addLine(to: CGPoint(x: insetX + spanW, y: botY))

                incoming.move(to: CGPoint(x: insetX, y: botY))
                incoming.addLine(to: CGPoint(x: insetX + spanW, y: topY))
            }

            ctx.stroke(outgoing, with: .color(outStroke), style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
            ctx.stroke(incoming, with: .color(inStroke), style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round, dash: [3, 2]))
        }
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? colors.primary.opacity(0.10) : colors.surfaceContainerHigh.opacity(0.7))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(isSelected ? colors.primary.opacity(0.45) : colors.outline, lineWidth: 0.75)
        )
    }
}
