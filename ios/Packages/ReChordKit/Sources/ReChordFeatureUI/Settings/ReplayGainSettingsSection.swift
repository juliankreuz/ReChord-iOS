// ReChordFeatureUI — Inline ReplayGain settings block (Off / Track / Album / Smart + Preamp + Prevent Clipping + live dB).
// Exact 1:1 parity with Android SettingsAudioSections.kt ReplayGainSettingsControls.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordDesignSystem
import SwiftUI

struct ReplayGainSettingsSection: View {
    let player: ReChordPlayerEngine
    let colors: ReChordColors

    private var isBypassed: Bool {
        player.isEffectivePurePathActive
    }

    private var activeGainLabel: String? {
        guard !isBypassed,
              player.settings.replayGainMode != .off,
              let source = player.activeLoudnessSource,
              source.hasPrefix("ReplayGain"),
              let gainDb = player.activeLoudnessGainDb else {
            return nil
        }
        let formatted = String(format: "%+.1f", gainDb)
        return ReChordL10n.format("loudness_gain_db", fallback: "%1$@ dB", formatted)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ReChordSettingsRow(
                icon: "waveform",
                title: ReChordL10n.string("replaygain_title", fallback: "ReplayGain"),
                subtitle: ReChordL10n.string(
                    "replaygain_subtitle",
                    fallback: "Normalize local files using embedded ReplayGain tags. Automatically bypassed during Bit-Perfect playback."
                ),
                value: activeGainLabel,
                colors: colors
            )

            Picker(
                ReChordL10n.string("replaygain_title", fallback: "ReplayGain"),
                selection: Binding(
                    get: { player.settings.replayGainMode },
                    set: { newMode in
                        ReChordHaptics.tick(enabled: player.settings.hapticFeedback)
                        player.settings.replayGainMode = newMode
                        player.syncDspSettings()
                    }
                )
            ) {
                ForEach(ReplayGainMode.allCases) { mode in
                    Text(ReChordL10n.string(mode.localizationKey, fallback: mode.shortLabel))
                        .tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .disabled(isBypassed)
            .padding(.leading, 52)
            .padding(.trailing, 16)
            .padding(.bottom, 14)

            if player.settings.replayGainMode != .off {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 14) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 18, weight: .regular))
                            .foregroundStyle(colors.onBackground)
                            .frame(width: 22, height: 22)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(ReChordL10n.string("replaygain_preamp", fallback: "ReplayGain preamp"))
                                    .font(.system(size: 16))
                                    .foregroundStyle(colors.onBackground)
                                Spacer()
                                Text(String(format: "%+.1f dB", player.settings.replayGainPreampDb))
                                    .font(.system(size: 15).monospacedDigit())
                                    .foregroundStyle(colors.onSurfaceVariant)
                            }
                            Text(ReChordL10n.string(
                                "replaygain_preamp_subtitle",
                                fallback: "Extra gain applied alongside ReplayGain tags"
                            ))
                            .font(.system(size: 13))
                            .foregroundStyle(colors.onSurfaceVariant)
                            .lineLimit(2)
                        }
                    }

                    Slider(
                        value: Binding(
                            get: { player.settings.replayGainPreampDb },
                            set: { raw in
                                player.settings.replayGainPreampDb = (raw * 2.0).rounded() / 2.0
                                player.syncDspSettings()
                            }
                        ),
                        in: -6.0...6.0,
                        step: 0.5
                    )
                    .tint(colors.primary)
                    .disabled(isBypassed)
                    .padding(.leading, 36)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

                ReChordSettingsSubRow(
                    icon: "speaker.wave.2",
                    title: ReChordL10n.string("replaygain_prevent_clipping", fallback: "Prevent clipping"),
                    subtitle: ReChordL10n.string(
                        "replaygain_prevent_clipping_subtitle",
                        fallback: "Lower gain automatically if a file’s peak would exceed full scale"
                    ),
                    isOn: Binding(
                        get: { player.settings.replayGainPreventClipping },
                        set: { newValue in
                            player.settings.replayGainPreventClipping = newValue
                            player.syncDspSettings()
                        }
                    ),
                    disabled: isBypassed,
                    colors: colors
                )
            }
        }
        .opacity(isBypassed ? 0.45 : 1.0)
    }
}
