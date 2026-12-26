// ReChordPlayerUI — Dedicated Equalizer Preset picker (Custom + 16 localized Built-in presets).
// Matches Android EqualizerPresetPage with rename & delete management and Apple iOS HIG chrome.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordDesignSystem
import SwiftUI

struct EqualizerPresetPage: View {
    let player: ReChordPlayerEngine
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    @State private var renamingPreset: CustomEqualizerPreset?
    @State private var renameDraft = ""
    @State private var deletingPreset: CustomEqualizerPreset?

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    var body: some View {
        let bands = player.settings.eqBandsDb
        let preampDb = player.settings.eqPreampDb
        let matchingCustom = player.settings.customEqPresets.first { $0.matches(bandsDb: bands, preampDb: preampDb) }
        let activeBuiltIn = matchingCustom == nil ? EqualizerPreset.matching(bandsDb: bands) : .custom

        ScrollView {
            VStack(spacing: 0) {
                if !player.settings.customEqPresets.isEmpty {
                    ReChordSettingsGroup(
                        header: ReChordL10n.string("equalizer_custom_presets", fallback: "Custom presets"),
                        topSpacing: 16,
                        colors: colors
                    ) {
                        let customs = player.settings.customEqPresets
                        ForEach(Array(customs.enumerated()), id: \.element.id) { idx, custom in
                            if idx > 0 {
                                ReChordRowDivider(startInset: 16, colors: colors)
                            }
                            customPresetRow(custom, isSelected: matchingCustom?.id == custom.id)
                        }
                    }
                }

                ReChordSettingsGroup(
                    header: ReChordL10n.string("equalizer_builtin_presets", fallback: "Built-in presets"),
                    topSpacing: player.settings.customEqPresets.isEmpty ? 16 : 24,
                    colors: colors
                ) {
                    let builtIns = EqualizerPreset.allCases.filter { $0 != .custom }
                    ForEach(Array(builtIns.enumerated()), id: \.element.id) { idx, preset in
                        if idx > 0 {
                            ReChordRowDivider(startInset: 16, colors: colors)
                        }
                        let selected = activeBuiltIn == preset && abs(preampDb) < 0.05
                        Button {
                            ReChordHaptics.tick(enabled: player.settings.hapticFeedback)
                            player.settings.applyPreset(preset)
                            player.syncDspSettings()
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                Text(ReChordL10n.string(preset.localizationKey, fallback: preset.displayName))
                                    .font(.body)
                                    .foregroundStyle(selected ? colors.primary : colors.onBackground)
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
                    }
                }
            }
            .padding(.bottom, 28)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle(ReChordL10n.string("equalizer_preset", fallback: "Preset"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .alert(
            ReChordL10n.string("equalizer_rename_preset_title", fallback: "Rename preset"),
            isPresented: Binding(
                get: { renamingPreset != nil },
                set: { if !$0 { renamingPreset = nil } }
            )
        ) {
            TextField(
                ReChordL10n.string("equalizer_preset", fallback: "Preset"),
                text: $renameDraft
            )
            Button(ReChordL10n.string("save", fallback: "Save")) {
                if let target = renamingPreset {
                    _ = player.settings.renameCustomPreset(id: target.id, newName: renameDraft)
                }
                renamingPreset = nil
                renameDraft = ""
            }
            Button(ReChordL10n.string("cancel", fallback: "Cancel"), role: .cancel) {
                renamingPreset = nil
                renameDraft = ""
            }
        }
        .confirmationDialog(
            ReChordL10n.string("delete", fallback: "Delete"),
            isPresented: Binding(
                get: { deletingPreset != nil },
                set: { if !$0 { deletingPreset = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let target = deletingPreset {
                Button(ReChordL10n.string("delete", fallback: "Delete"), role: .destructive) {
                    player.settings.deleteCustomPreset(id: target.id)
                    deletingPreset = nil
                }
            }
            Button(ReChordL10n.string("cancel", fallback: "Cancel"), role: .cancel) {
                deletingPreset = nil
            }
        } message: {
            if let target = deletingPreset {
                Text(
                    ReChordL10n.format(
                        "equalizer_delete_preset_confirm",
                        fallback: "Delete custom preset \"%1$@\"?",
                        target.name
                    )
                )
            }
        }
    }

    private func customPresetRow(_ custom: CustomEqualizerPreset, isSelected: Bool) -> some View {
        HStack(spacing: 4) {
            Button {
                ReChordHaptics.tick(enabled: player.settings.hapticFeedback)
                player.settings.applyCustomPreset(custom)
                player.syncDspSettings()
                dismiss()
            } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(custom.name)
                            .font(.body.weight(isSelected ? .semibold : .regular))
                            .foregroundStyle(isSelected ? colors.primary : colors.onBackground)
                            .lineLimit(1)
                        if abs(custom.preampDb) >= 0.05 {
                            Text(
                                "\(ReChordL10n.string("equalizer_preamp", fallback: "Preamp")) \(String(format: "%+.1f dB", custom.preampDb))"
                            )
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(colors.onSurfaceVariant)
                            .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 4)
                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(colors.primary)
                    }
                }
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                renameDraft = custom.name
                renamingPreset = custom
            } label: {
                Image(systemName: "pencil")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(colors.onSurfaceVariant)
                    .frame(width: 40, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(ReChordL10n.string("rename", fallback: "Rename"))

            Button {
                deletingPreset = custom
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(colors.onSurfaceVariant)
                    .frame(width: 40, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(ReChordL10n.string("delete", fallback: "Delete"))
        }
        .padding(.leading, 16)
        .padding(.trailing, 6)
    }
}
