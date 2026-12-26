// ReChordFeatureUI — Dedicated Automix [BETA] Settings subpage (Android AutomixSettingsPage 1:1 parity).
// Strict monochrome iOS HIG styling with single-clock previews, style & performance sheets, and 0 Hz static fallback.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordDesignSystem
import SwiftUI

struct AutomixSettingsView: View {
    let player: ReChordPlayerEngine

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.scenePhase) private var scenePhase

    @State private var showStylePicker = false
    @State private var showPerformancePicker = false

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private var isBypassedByPurePath: Bool {
        player.isEffectivePurePathActive
    }

    private var isAutomixControlsDisabled: Bool {
        isBypassedByPurePath || !player.settings.automixEnabled
    }

    private var shouldAnimatePreviews: Bool {
        !isAutomixControlsDisabled
            && !systemReduceMotion
            && !player.settings.reduceAnimation
            && !player.settings.highPerformanceMode
            && scenePhase == .active
            && !showStylePicker
            && !showPerformancePicker
    }

    var body: some View {
        settingsContent
            .background(colors.background.ignoresSafeArea())
            .navigationTitle(ReChordL10n.string("automix", fallback: "Automix [BETA]"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .sheet(isPresented: $showStylePicker) {
                AutomixStylePickerSheet(player: player, colors: colors)
            }
            .sheet(isPresented: $showPerformancePicker) {
                AutomixPerformancePickerSheet(player: player, colors: colors)
            }
    }

    private var settingsContent: some View {
        ScrollView {
            VStack(spacing: 0) {
                // Group 1: Master Automix [BETA] toggle (matches Android AutomixSettingsPage)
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
                        icon: "sparkles",
                        title: ReChordL10n.string("automix", fallback: "Automix [BETA]"),
                        subtitle: player.settings.automixEnabled
                            ? ReChordL10n.string(
                                "automix_enabled_subtitle",
                                fallback: "Times and blends every transition from the tracks themselves. Turn it off if the phone gets hot or playback stutters."
                            )
                            : ReChordL10n.string(
                                "automix_disabled_subtitle",
                                fallback: "Times and blends transitions automatically, without a slider. Performance may vary on slower devices."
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

                if player.settings.automixEnabled {
                    // Group 2: Transition Style & Automix Performance (picker rows + inline previews)
                    ReChordSettingsGroup(
                        header: ReChordL10n.string("automix_style_title", fallback: "Transition style"),
                        colors: colors
                    ) {
                        Button {
                            ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
                            showStylePicker = true
                        } label: {
                            ReChordSettingsRow(
                                icon: "waveform.path.ecg",
                                title: ReChordL10n.string("automix_style_title", fallback: "Transition style"),
                                subtitle: ReChordL10n.string(
                                    player.settings.automixStylePreset.subtitleLocalizationKey,
                                    fallback: player.settings.automixStylePreset.fallbackSubtitle
                                ),
                                value: ReChordL10n.string(
                                    player.settings.automixStylePreset.titleLocalizationKey,
                                    fallback: player.settings.automixStylePreset.fallbackTitle
                                ),
                                showChevron: true,
                                colors: colors
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(isAutomixControlsDisabled)

                        AutomixPreviewCard(colors: colors, dimmed: isAutomixControlsDisabled) {
                            AutomixPhaseClock(animated: shouldAnimatePreviews) { phase in
                                AutomixStylePreview(
                                    preset: player.settings.automixStylePreset,
                                    phase: phase,
                                    compact: false,
                                    colors: colors
                                )
                            }
                        }

                        ReChordRowDivider(colors: colors)

                        Button {
                            ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
                            showPerformancePicker = true
                        } label: {
                            ReChordSettingsRow(
                                icon: "cpu",
                                title: ReChordL10n.string("automix_performance", fallback: "Automix performance"),
                                subtitle: ReChordL10n.string(
                                    "automix_performance_subtitle",
                                    fallback: "Sets how much CPU background analysis may use"
                                ),
                                value: ReChordL10n.string(
                                    player.settings.automixPerformanceMode.titleLocalizationKey,
                                    fallback: player.settings.automixPerformanceMode.fallbackTitle
                                ),
                                showChevron: true,
                                colors: colors
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(isAutomixControlsDisabled)

                        AutomixPreviewCard(colors: colors, dimmed: isAutomixControlsDisabled) {
                            AutomixPerformancePreview(
                                mode: player.settings.automixPerformanceMode,
                                compact: false,
                                colors: colors
                            )
                        }
                    }
                    .opacity(isAutomixControlsDisabled ? 0.45 : 1.0)

                    // Group 3: Mixing Intelligence & Visual Transitions (6 toggles + 6 live previews)
                    ReChordSettingsGroup(
                        header: ReChordL10n.string("automix_intelligence_section", fallback: "Mixing Intelligence"),
                        colors: colors
                    ) {
                        // 1. Loudness matching
                        ReChordSettingsToggleRow(
                            icon: "dial.medium",
                            title: ReChordL10n.string("automix_loudness_title", fallback: "Loudness matching"),
                            subtitle: ReChordL10n.string(
                                "automix_loudness_subtitle",
                                fallback: "Gently levels louder tracks during transitions so volume stays even"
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
                        AutomixPreviewCard(colors: colors, dimmed: isAutomixControlsDisabled) {
                            AutomixLoudnessMatchPreview(enabled: player.settings.automixLoudnessMatch, colors: colors)
                        }

                        ReChordRowDivider(colors: colors)

                        // 2. Harmonic key-aware mixing
                        ReChordSettingsToggleRow(
                            icon: "music.quarternote.3",
                            title: ReChordL10n.string("automix_harmonic_title", fallback: "Harmonic key-aware mixing"),
                            subtitle: ReChordL10n.string(
                                "automix_harmonic_subtitle",
                                fallback: "Adapts overlaps when musical keys clash for cleaner blends"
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
                        AutomixPreviewCard(colors: colors, dimmed: isAutomixControlsDisabled) {
                            AutomixHarmonicKeyPreview(enabled: player.settings.automixHarmonicAware, colors: colors)
                        }

                        ReChordRowDivider(colors: colors)

                        // 3. Live Mixing indicator
                        ReChordSettingsToggleRow(
                            icon: "dot.radiowaves.left.and.right",
                            title: ReChordL10n.string("automix_live_badge_title", fallback: "Live Mixing indicator"),
                            subtitle: ReChordL10n.string(
                                "automix_live_badge_subtitle",
                                fallback: "Show a Mixing badge in the player while a transition is active"
                            ),
                            isOn: Binding(
                                get: { player.settings.automixLiveBadge },
                                set: { player.settings.automixLiveBadge = $0 }
                            ),
                            disabled: isAutomixControlsDisabled,
                            colors: colors
                        )
                        AutomixPreviewCard(colors: colors, dimmed: isAutomixControlsDisabled) {
                            AutomixPhaseClock(animated: shouldAnimatePreviews && player.settings.automixLiveBadge) { phase in
                                AutomixLiveBadgePreview(
                                    enabled: player.settings.automixLiveBadge,
                                    phase: phase,
                                    colors: colors
                                )
                            }
                        }

                        ReChordRowDivider(colors: colors)

                        // 4. Smart queue ordering
                        ReChordSettingsToggleRow(
                            icon: "line.3.horizontal.decrease.circle",
                            title: ReChordL10n.string("automix_smart_queue_title", fallback: "Smart queue ordering"),
                            subtitle: ReChordL10n.string(
                                "automix_smart_queue_subtitle",
                                fallback: "Order upcoming non-album tracks by tempo and key using cached analysis"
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
                        AutomixPreviewCard(colors: colors, dimmed: isAutomixControlsDisabled) {
                            AutomixSmartQueuePreview(enabled: player.settings.automixSmartQueueOrder, colors: colors)
                        }

                        ReChordRowDivider(colors: colors)

                        // 5. Art transition
                        ReChordSettingsToggleRow(
                            icon: "photo.on.rectangle.angled",
                            title: ReChordL10n.string("automix_art_transition", fallback: "Art transition"),
                            subtitle: ReChordL10n.string(
                                "automix_art_transition_subtitle",
                                fallback: "Smoothly blends cover art between tracks during AutoMix on the Default layout."
                            ),
                            isOn: Binding(
                                get: { player.settings.automixArtTransition },
                                set: { player.settings.automixArtTransition = $0 }
                            ),
                            disabled: isAutomixControlsDisabled,
                            colors: colors
                        )
                        AutomixPreviewCard(colors: colors, dimmed: isAutomixControlsDisabled) {
                            AutomixPhaseClock(animated: shouldAnimatePreviews && player.settings.automixArtTransition) { phase in
                                AutomixArtTransitionPreview(
                                    enabled: player.settings.automixArtTransition,
                                    phase: phase,
                                    colors: colors
                                )
                            }
                        }

                        ReChordRowDivider(colors: colors)

                        // 6. Mini-player art transition
                        ReChordSettingsToggleRow(
                            icon: "dock.rectangle",
                            title: ReChordL10n.string("automix_mini_art_transition", fallback: "Mini-player art transition"),
                            subtitle: ReChordL10n.string(
                                "automix_mini_art_transition_subtitle",
                                fallback: "Shows artwork transitions in the mini-player during AutoMix on the Default layout."
                            ),
                            isOn: Binding(
                                get: { player.settings.automixMiniArtTransition },
                                set: { player.settings.automixMiniArtTransition = $0 }
                            ),
                            disabled: isAutomixControlsDisabled,
                            colors: colors
                        )
                        AutomixPreviewCard(colors: colors, dimmed: isAutomixControlsDisabled) {
                            AutomixPhaseClock(animated: shouldAnimatePreviews && player.settings.automixMiniArtTransition) { phase in
                                AutomixMiniArtTransitionPreview(
                                    enabled: player.settings.automixMiniArtTransition,
                                    phase: phase,
                                    colors: colors
                                )
                            }
                        }
                    }
                    .opacity(isAutomixControlsDisabled ? 0.45 : 1.0)
                }
            }
            .padding(.bottom, 28)
        }
    }
}

private struct AutomixPhaseClock<Content: View>: View {
    let animated: Bool
    @ViewBuilder let content: (Double) -> Content

    var body: some View {
        if animated {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                let elapsed = context.date.timeIntervalSinceReferenceDate
                let raw = (elapsed.truncatingRemainder(dividingBy: 3.8)) / 3.8
                content(raw < 0 ? raw + 1.0 : raw)
            }
        } else {
            content(0.52)
        }
    }
}

// MARK: - Transition Style Picker Sheet

private struct AutomixStylePickerSheet: View {
    let player: ReChordPlayerEngine
    let colors: ReChordColors
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                ReChordSettingsGroup(topSpacing: 14, colors: colors) {
                    ForEach(Array(AutomixStylePreset.allCases.enumerated()), id: \.element.id) { index, preset in
                        if index > 0 {
                            ReChordRowDivider(startInset: 16, colors: colors)
                        }
                        let isSelected = player.settings.automixStylePreset == preset
                        Button {
                            ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
                            player.settings.automixStylePreset = preset
                            player.refreshAutomixPlanIfNeeded()
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                AutomixStylePreview(preset: preset, phase: 0.52, compact: true, colors: colors)
                                    .frame(width: 68)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(ReChordL10n.string(preset.titleLocalizationKey, fallback: preset.fallbackTitle))
                                        .font(.system(size: 15.5, weight: isSelected ? .semibold : .regular))
                                        .foregroundStyle(colors.onBackground)
                                    Text(ReChordL10n.string(preset.subtitleLocalizationKey, fallback: preset.fallbackSubtitle))
                                        .font(.system(size: 12.5))
                                        .foregroundStyle(colors.onSurfaceVariant)
                                        .fixedSize(horizontal: false, vertical: true)
                                }

                                Spacer(minLength: 8)

                                if isSelected {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 14.5, weight: .semibold))
                                        .foregroundStyle(colors.primary)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
                .padding(.bottom, 20)
            }
            .background(colors.background.ignoresSafeArea())
            .navigationTitle(ReChordL10n.string("automix_style_title", fallback: "Transition style"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(ReChordL10n.string("done", fallback: "Done")) {
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .tint(colors.primary)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

// MARK: - Automix Performance Picker Sheet

private struct AutomixPerformancePickerSheet: View {
    let player: ReChordPlayerEngine
    let colors: ReChordColors
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                ReChordSettingsGroup(
                    footer: ReChordL10n.string(
                        "automix_performance_warning",
                        fallback: "Higher performance analyses tracks faster, but can use more battery and make the phone warmer."
                    ),
                    topSpacing: 14,
                    colors: colors
                ) {
                    ForEach(Array(AutomixPerformanceMode.allCases.enumerated()), id: \.element.id) { index, mode in
                        if index > 0 {
                            ReChordRowDivider(startInset: 16, colors: colors)
                        }
                        let isSelected = player.settings.automixPerformanceMode == mode
                        Button {
                            ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
                            player.settings.automixPerformanceMode = mode
                            player.refreshAutomixPlanIfNeeded()
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                AutomixPerformancePreview(mode: mode, compact: true, colors: colors)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(ReChordL10n.string(mode.titleLocalizationKey, fallback: mode.fallbackTitle))
                                        .font(.system(size: 15.5, weight: isSelected ? .semibold : .regular))
                                        .foregroundStyle(colors.onBackground)
                                    Text(ReChordL10n.string(mode.subtitleLocalizationKey, fallback: mode.fallbackSubtitle))
                                        .font(.system(size: 12.5))
                                        .foregroundStyle(colors.onSurfaceVariant)
                                        .fixedSize(horizontal: false, vertical: true)
                                }

                                Spacer(minLength: 8)

                                if isSelected {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 14.5, weight: .semibold))
                                        .foregroundStyle(colors.primary)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
                .padding(.bottom, 20)
            }
            .background(colors.background.ignoresSafeArea())
            .navigationTitle(ReChordL10n.string("automix_performance", fallback: "Automix performance"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(ReChordL10n.string("done", fallback: "Done")) {
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .tint(colors.primary)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
