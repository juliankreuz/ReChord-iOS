// ReChordPlayerUI — Dynamic Tone Pad + 12-Band Manual EQ + 20-Band PEQ + Limiter & L/R Balance.
// Exact 1:1 visual & behavioral parity with Android EqualizerScreen.kt using Apple iOS HIG monochrome grammar.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordDesignSystem
import SwiftUI

public struct EqualizerSheet: View {
    public let player: ReChordPlayerEngine
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    @State private var showSavePresetAlert = false
    @State private var newPresetName = ""

    public init(player: ReChordPlayerEngine) {
        self.player = player
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private var isBypassedByPurePath: Bool {
        player.isEffectivePurePathActive
    }

    private var isControlsActive: Bool {
        player.settings.eqEnabled && !isBypassedByPurePath
    }

    private var matchingCustomPreset: CustomEqualizerPreset? {
        player.settings.customEqPresets.first {
            $0.matches(bandsDb: player.settings.eqBandsDb, preampDb: player.settings.eqPreampDb)
        }
    }

    private var activePresetLabel: String {
        if let custom = matchingCustomPreset {
            return custom.name
        }
        let builtIn = EqualizerPreset.matching(bandsDb: player.settings.eqBandsDb)
        if builtIn != .custom && abs(player.settings.eqPreampDb) < 0.05 {
            return ReChordL10n.string(builtIn.localizationKey, fallback: builtIn.displayName)
        }
        return ReChordL10n.string("eq_preset_custom", fallback: "Custom")
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    if isBypassedByPurePath {
                        purePathBanner
                    }

                    // Master Enable Toggle Group (matches Android EqualizerScreen top SettingsGroup)
                    ReChordSettingsGroup(
                        footer: ReChordL10n.string(
                            "equalizer_footer",
                            fallback: "Shapes the sound inside ReChord, before it reaches the system."
                        ),
                        topSpacing: isBypassedByPurePath ? 14 : 16,
                        colors: colors
                    ) {
                        ReChordSettingsToggleRow(
                            icon: "slider.vertical.3",
                            title: ReChordL10n.string("equalizer", fallback: "Equalizer"),
                            isOn: Binding(
                                get: { player.settings.eqEnabled },
                                set: { newValue in
                                    ReChordHaptics.tick(enabled: player.settings.hapticFeedback)
                                    player.settings.eqEnabled = newValue
                                    player.syncDspSettings()
                                }
                            ),
                            disabled: isBypassedByPurePath,
                            colors: colors
                        )
                    }

                    // Dimmed apparatus when off or bypassed by Pure Path (Android 0.38 alpha, 220ms)
                    VStack(spacing: 0) {
                        // Mode Segmented Control: Dynamic | Manual | PEQ
                        Picker(
                            ReChordL10n.string("equalizer", fallback: "Equalizer"),
                            selection: Binding(
                                get: { player.settings.eqMode },
                                set: { newMode in
                                    ReChordHaptics.tick(enabled: player.settings.hapticFeedback)
                                    player.settings.eqMode = newMode
                                    player.syncDspSettings()
                                }
                            )
                        ) {
                            Text(ReChordL10n.string("equalizer_dynamic", fallback: "Dynamic")).tag(EqualizerMode.dynamic)
                            Text(ReChordL10n.string("equalizer_manual", fallback: "Manual")).tag(EqualizerMode.manual)
                            Text(ReChordL10n.string("equalizer_peq", fallback: "PEQ")).tag(EqualizerMode.parametric)
                        }
                        .pickerStyle(.segmented)
                        .disabled(!isControlsActive)
                        .padding(.horizontal, 16)
                        .padding(.top, 18)

                        switch player.settings.eqMode {
                        case .dynamic:
                            dynamicModeSection
                        case .manual:
                            manualModeSection
                        case .parametric:
                            PeqEditorSection(
                                player: player,
                                colors: colors,
                                isControlsDisabled: !isControlsActive
                            )
                            autoPreampAndLimiterGroup
                        }

                        // L / R Stereo Balance (always shown below active mode, matching Android)
                        ReChordSettingsGroup(
                            header: ReChordL10n.string("equalizer_balance", fallback: "Balance"),
                            footer: ReChordL10n.string(
                                "equalizer_balance_footer",
                                fallback: "Shifts the sound towards one ear by quietening the other."
                            ),
                            topSpacing: 22,
                            colors: colors
                        ) {
                            EqualizerBalanceControl(
                                balance: player.settings.eqBalance,
                                enabled: isControlsActive,
                                hapticsEnabled: player.settings.hapticFeedback,
                                colors: colors
                            ) { updated in
                                player.settings.eqBalance = updated
                                player.syncDspSettings()
                            }
                        }
                    }
                    .opacity(isControlsActive ? 1.0 : 0.38)
                    .animation(
                        (systemReduceMotion || player.settings.reduceAnimation) ? nil : .easeInOut(duration: 0.22),
                        value: isControlsActive
                    )
                }
                .padding(.bottom, 32)
            }
            .background(colors.background.ignoresSafeArea())
            .tint(colors.primary)
            .navigationTitle(ReChordL10n.string("equalizer", fallback: "Equalizer"))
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
            .alert(
                ReChordL10n.string("equalizer_save_preset_title", fallback: "Save equalizer preset"),
                isPresented: $showSavePresetAlert
            ) {
                TextField(
                    ReChordL10n.string("equalizer_preset", fallback: "Preset"),
                    text: $newPresetName
                )
                Button(ReChordL10n.string("save", fallback: "Save")) {
                    let trimmed = newPresetName.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        player.settings.saveCustomPreset(name: trimmed)
                    }
                    newPresetName = ""
                }
                Button(ReChordL10n.string("cancel", fallback: "Cancel"), role: .cancel) {
                    newPresetName = ""
                }
            } message: {
                Text(
                    ReChordL10n.string(
                        "equalizer_save_preset_hint",
                        fallback: "Save the current 12-band curve and preamp settings."
                    )
                )
            }
        }
        .tint(colors.primary)
    }

    // MARK: - Pure Path Banner

    private var purePathBanner: some View {
        Label(
            player.isAutoUsbPurePathActive
                ? ReChordL10n.string(
                    "equalizer_pure_path_bypassed_auto",
                    fallback: "Equalizer is automatically bypassed while a USB DAC is connected. Your curve resumes on Bluetooth or speakers."
                )
                : ReChordL10n.string(
                    "equalizer_pure_path_bypassed_manual",
                    fallback: "Equalizer is bypassed while Pure Path (Bit-Perfect) is active."
                ),
            systemImage: "info.circle"
        )
        .font(.footnote)
        .foregroundStyle(ReChordPalette.warningAmber)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(colors.surfaceVariant)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(ReChordPalette.warningAmber.opacity(0.35), lineWidth: 0.75)
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
    }

    // MARK: - Dynamic Mode (11x11 Tone Pad + Tilt/Contour Readout + Broad/Focused)

    private var dynamicModeSection: some View {
        ReChordSettingsGroup(
            header: ReChordL10n.string("equalizer_tone", fallback: "Tone"),
            footer: player.settings.eqToneFocused
                ? ReChordL10n.string(
                    "equalizer_focused_footer",
                    fallback: "Drag left for a warmer sound and right for a brighter one; down scoops the middle, up brings it forward. Focused works on narrower stretches, so it changes less around what it moves."
                )
                : ReChordL10n.string(
                    "equalizer_broad_footer",
                    fallback: "Drag left for a warmer sound and right for a brighter one; down scoops the middle, up brings it forward. Broad moves wide stretches of the spectrum at once."
                ),
            topSpacing: 18,
            colors: colors
        ) {
            EqualizerTonePadCanvas(
                toneX: Binding(
                    get: { player.settings.eqToneX },
                    set: { player.settings.eqToneX = $0 }
                ),
                toneY: Binding(
                    get: { player.settings.eqToneY },
                    set: { player.settings.eqToneY = $0 }
                ),
                enabled: isControlsActive,
                hapticsEnabled: player.settings.hapticFeedback,
                colors: colors
            ) { newX, newY in
                player.settings.eqToneX = newX
                player.settings.eqToneY = newY
                player.syncDspSettings()
            }

            EqualizerToneReadout(
                toneX: player.settings.eqToneX,
                toneY: player.settings.eqToneY,
                colors: colors
            )

            ReChordRowDivider(startInset: 16, colors: colors)

            toneChoiceRow(
                label: ReChordL10n.string("equalizer_broad", fallback: "Broad"),
                selected: !player.settings.eqToneFocused
            ) {
                player.settings.eqToneFocused = false
                player.syncDspSettings()
            }

            ReChordRowDivider(startInset: 16, colors: colors)

            toneChoiceRow(
                label: ReChordL10n.string("equalizer_focused", fallback: "Focused"),
                selected: player.settings.eqToneFocused
            ) {
                player.settings.eqToneFocused = true
                player.syncDspSettings()
            }
        }
    }

    private func toneChoiceRow(label: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            guard isControlsActive, !selected else { return }
            ReChordHaptics.tick(enabled: player.settings.hapticFeedback)
            action()
        } label: {
            HStack {
                Text(label)
                    .font(.body)
                    .foregroundStyle(colors.onBackground)
                Spacer()
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(colors.primary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isControlsActive)
    }

    // MARK: - Manual Mode (Preset Row + Preamp & 12-Band Faders + Save/Reset + Auto Preamp & Limiter)

    private var manualModeSection: some View {
        VStack(spacing: 0) {
            ReChordSettingsGroup(topSpacing: 18, colors: colors) {
                NavigationLink {
                    EqualizerPresetPage(player: player)
                } label: {
                    ReChordSettingsRow(
                        icon: "waveform",
                        title: ReChordL10n.string("equalizer_preset", fallback: "Preset"),
                        value: activePresetLabel,
                        showChevron: true,
                        colors: colors
                    )
                }
                .buttonStyle(.plain)
                .disabled(!isControlsActive)
            }

            ReChordSettingsGroup(
                header: ReChordL10n.string("equalizer_bands", fallback: "Bands"),
                footer: ReChordL10n.string(
                    "equalizer_bands_footer",
                    fallback: "Moving a band leaves the preset behind and the curve becomes your own."
                ),
                topSpacing: 20,
                colors: colors
            ) {
                EqualizerManualBandBoard(
                    preampDb: player.settings.eqPreampDb,
                    bandsDb: player.settings.eqBandsDb,
                    enabled: isControlsActive,
                    hapticsEnabled: player.settings.hapticFeedback,
                    colors: colors,
                    onPreampChange: { updated in
                        player.settings.eqPreampDb = updated
                        player.syncDspSettings()
                    },
                    onBandChange: { index, updated in
                        var bands = player.settings.eqBandsDb
                        if index < bands.count {
                            bands[index] = updated
                            player.settings.eqBandsDb = bands
                            player.syncDspSettings()
                        }
                    }
                )

                ReChordRowDivider(startInset: 16, colors: colors)

                Button {
                    newPresetName = matchingCustomPreset?.name ?? ""
                    showSavePresetAlert = true
                } label: {
                    ReChordSettingsRow(
                        icon: "bookmark.fill",
                        title: ReChordL10n.string("equalizer_save_preset", fallback: "Save as preset"),
                        colors: colors
                    )
                }
                .buttonStyle(.plain)
                .disabled(!isControlsActive)

                ReChordRowDivider(startInset: 16, colors: colors)

                Button(role: .destructive) {
                    ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
                    player.settings.applyPreset(.flat)
                    player.settings.eqPreampDb = 0
                    player.syncDspSettings()
                } label: {
                    Text(ReChordL10n.string("equalizer_reset", fallback: "Reset all bands"))
                        .font(.body)
                        .foregroundStyle(ReChordPalette.accentRed)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 14)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!isControlsActive)
            }

            autoPreampAndLimiterGroup
        }
    }

    // MARK: - Auto Preamp & Peak Limiter Group (shared by Manual & PEQ tabs, matching Android)

    private var autoPreampAndLimiterGroup: some View {
        ReChordSettingsGroup(topSpacing: 20, colors: colors) {
            ReChordSettingsToggleRow(
                icon: "slider.horizontal.3",
                title: ReChordL10n.string("equalizer_auto_preamp", fallback: "Auto preamp"),
                subtitle: ReChordL10n.string(
                    "equalizer_auto_preamp_subtitle",
                    fallback: "Automatically lower headroom to prevent clipping when boosting bands"
                ),
                isOn: Binding(
                    get: { player.settings.eqAutoPreamp },
                    set: {
                        player.settings.eqAutoPreamp = $0
                        player.syncDspSettings()
                    }
                ),
                disabled: !isControlsActive,
                colors: colors
            )

            ReChordRowDivider(colors: colors)

            ReChordSettingsToggleRow(
                icon: "waveform.path.ecg",
                title: ReChordL10n.string("equalizer_limiter", fallback: "Limiter"),
                subtitle: ReChordL10n.string(
                    "equalizer_limiter_subtitle",
                    fallback: "Prevent output distortion when boosted frequencies exceed full scale"
                ),
                isOn: Binding(
                    get: { player.settings.eqLimiterEnabled },
                    set: {
                        player.settings.eqLimiterEnabled = $0
                        player.syncDspSettings()
                    }
                ),
                disabled: !isControlsActive,
                colors: colors
            )
        }
    }
}
