// Settings — Playback category (4-group Android SettingsAudioSections.kt parity + Apple iOS Guidelines).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordDesignSystem
import SwiftUI

struct PlaybackSettingsSubmenu: View {
    let player: ReChordPlayerEngine
    @Binding var showEqualizer: Bool
    @Binding var showSpeedPitch: Bool
    @Binding var showPipeline: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    private var isBypassed: Bool {
        player.isEffectivePurePathActive
    }

    private var usbDacStatusValue: String {
        if player.settings.purePathBitPerfect {
            return "Pure Path"
        }
        if player.isAutoUsbPurePathActive {
            return "USB Pure Path"
        }
        if player.settings.usbDacAutoPurePath {
            return "Auto USB"
        }
        if player.settings.nativeSampleRateMatching {
            return "Native Rate"
        }
        return "Standard"
    }

    private var purePathSubtitle: String {
        if player.isAutoUsbPurePathActive {
            return ReChordL10n.string(
                "pure_path_usb_auto_active",
                fallback: "Auto-active on connected USB DAC"
            )
        }
        return ReChordL10n.string(
            "pure_path_always_bypass_subtitle",
            fallback: "Bypass all software DSP stages on every output"
        )
    }

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        PinnedAudioFidelityScrollContainer(player: player, colors: colors, onTapPipeline: { showPipeline = true }) { isPinned in
            // Group 1: Audio Output
            ReChordSettingsGroup(
                header: ReChordL10n.string("playback_group_audio_output", fallback: "Audio Output"),
                topSpacing: isPinned ? 14 : 20,
                colors: colors
            ) {
                ReChordSettingsToggleRow(
                    icon: "waveform",
                    title: ReChordL10n.string("bit_perfect_output", fallback: "Bit-Perfect Output"),
                    subtitle: purePathSubtitle,
                    isOn: Binding(
                        get: { player.settings.purePathBitPerfect },
                        set: { newValue in
                            player.settings.purePathBitPerfect = newValue
                            player.applyOutputRoutingSettings()
                        }
                    ),
                    colors: colors
                )

                ReChordRowDivider(colors: colors)

                NavigationLink {
                    UsbDacAudioSettingsSubmenu(player: player, showPipeline: $showPipeline)
                } label: {
                    ReChordSettingsRow(
                        icon: "cable.connector",
                        title: ReChordL10n.string("usb_dac_audio", fallback: "USB & DAC Audio"),
                        subtitle: ReChordL10n.string(
                            "usb_dac_audio_subtitle",
                            fallback: "Pure Path, native sample-rate matching, and DSD over PCM"
                        ),
                        value: usbDacStatusValue,
                        showChevron: true,
                        colors: colors
                    )
                }
                .buttonStyle(.plain)

                ReChordRowDivider(colors: colors)

                Button {
                    showPipeline = true
                } label: {
                    ReChordSettingsRow(
                        icon: "waveform.path.ecg",
                        title: ReChordL10n.string("audio_pipeline", fallback: "Audio Pipeline"),
                        value: player.currentSong != nil
                            ? "\(player.fidelityAssessment.score)/100"
                            : ReChordL10n.string("audio_pipeline_idle", fallback: "Idle"),
                        showChevron: true,
                        colors: colors
                    )
                }
                .buttonStyle(.plain)
            }

            // Group 2: Sound & Effects (exact Android order + inline ReplayGain & Speaker Loudness sub-row)
            ReChordSettingsGroup(
                header: ReChordL10n.string("playback_group_sound_effects", fallback: "Sound & Effects"),
                footer: isBypassed
                    ? ReChordL10n.string(
                        "bit_perfect_bypassed_footer",
                        fallback: "Bit-Perfect output is ready, so the faded settings are bypassed and Dolby Atmos versions aren't requested. They work again when the DAC is disconnected or the mode is off."
                    )
                    : nil,
                colors: colors
            ) {
                Button {
                    showEqualizer = true
                } label: {
                    ReChordSettingsRow(
                        icon: "slider.vertical.3",
                        title: ReChordL10n.string("equalizer", fallback: "Equalizer"),
                        subtitle: ReChordL10n.string("equalizer_peq_row_subtitle", fallback: "Tone Pad, 12-Band EQ, and 20-Band PEQ profiles"),
                        value: player.activeEqualizerStatusLabel,
                        showChevron: true,
                        colors: colors
                    )
                }
                .buttonStyle(.plain)
                .opacity(isBypassed ? 0.45 : 1.0)

                ReChordRowDivider(colors: colors)

                Button {
                    showSpeedPitch = true
                } label: {
                    ReChordSettingsRow(
                        icon: "gauge.with.needle",
                        title: ReChordL10n.string("speed_pitch_title", fallback: "Speed & Pitch"),
                        subtitle: isBypassed
                            ? ReChordL10n.string(
                                "speed_pitch_bit_perfect_bypassed",
                                fallback: "Bypassed while Pure Path (Bit-Perfect) is active."
                            )
                            : ReChordL10n.string(
                                "speed_pitch_subtitle",
                                fallback: "Playback tempo, semitone pitch, and A=432 Hz tuning"
                            ),
                        value: player.activeSpeedPitchStatusLabel,
                        showChevron: true,
                        colors: colors
                    )
                }
                .buttonStyle(.plain)
                .opacity(isBypassed ? 0.45 : 1.0)

                ReChordRowDivider(colors: colors)

                ReChordSettingsToggleRow(
                    icon: "dot.radiowaves.left.and.right",
                    title: ReChordL10n.string("spatial_audio", fallback: "Spatial audio"),
                    subtitle: player.activeFormat.isSpatialDolbyAtmos
                        ? ReChordL10n.string(
                            "spatial_audio_atmos_subtitle",
                            fallback: "Paused while playing native Dolby Atmos"
                        )
                        : ReChordL10n.string(
                            "spatial_audio_subtitle",
                            fallback: "Widen stereo soundstage"
                        ),
                    isOn: Binding(
                        get: { !isBypassed && player.settings.spatialAudio },
                        set: { newValue in
                            guard !isBypassed else { return }
                            player.settings.spatialAudio = newValue
                            player.syncDspSettings()
                        }
                    ),
                    disabled: isBypassed,
                    colors: colors
                )

                ReChordRowDivider(colors: colors)

                ReChordSettingsToggleRow(
                    icon: "speaker.wave.3",
                    title: ReChordL10n.string("loudness_normalization", fallback: "Loudness normalization"),
                    subtitle: ReChordL10n.string(
                        "loudness_normalization_subtitle",
                        fallback: "Levels every track to the same loudness"
                    ),
                    isOn: Binding(
                        get: { player.settings.audioNormalization },
                        set: { newValue in
                            player.settings.audioNormalization = newValue
                            player.syncDspSettings()
                        }
                    ),
                    disabled: isBypassed,
                    colors: colors
                )

                if player.settings.audioNormalization {
                    ReChordSettingsSubRow(
                        icon: "speaker.slash",
                        title: ReChordL10n.string("loudness_off_on_speaker", fallback: "Disable on Phone Speaker"),
                        subtitle: ReChordL10n.string(
                            "loudness_off_on_speaker_subtitle",
                            fallback: "Turns loudness normalization off while playing on the phone's speaker"
                        ),
                        isOn: Binding(
                            get: { player.settings.loudnessOffOnSpeaker },
                            set: { newValue in
                                player.settings.loudnessOffOnSpeaker = newValue
                                player.syncDspSettings()
                            }
                        ),
                        disabled: isBypassed,
                        colors: colors
                    )
                }

                ReChordRowDivider(colors: colors)

                ReplayGainSettingsSection(player: player, colors: colors)
            }

            // Group 3: Transitions & Mixing (exact Android order + Gapless)
            ReChordSettingsGroup(
                header: ReChordL10n.string("playback_group_transitions", fallback: "Transitions"),
                colors: colors
            ) {
                NavigationLink {
                    AutomixSettingsView(player: player)
                } label: {
                    ReChordSettingsRow(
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
                        value: isBypassed
                            ? ReChordL10n.string("bypassed", fallback: "Bypassed")
                            : (player.settings.automixEnabled
                                ? ReChordL10n.string(
                                    player.settings.automixStylePreset.titleLocalizationKey,
                                    fallback: player.settings.automixStylePreset.fallbackTitle
                                )
                                : ReChordL10n.string("off", fallback: "Off")),
                        showChevron: true,
                        colors: colors
                    )
                }
                .buttonStyle(.plain)
                .opacity(isBypassed ? 0.45 : 1.0)

                if !player.settings.automixEnabled {
                    ReChordRowDivider(colors: colors)
                    sliderSettingRow(
                        icon: "shuffle.circle",
                        title: ReChordL10n.string("crossfade", fallback: "Crossfade"),
                        subtitle: ReChordL10n.string("crossfade_subtitle", fallback: "Blends one track into the next"),
                        valueText: player.settings.crossfadeSeconds == 0
                            ? ReChordL10n.string("off", fallback: "Off")
                            : "\(Int(player.settings.crossfadeSeconds))s",
                        value: Binding(
                            get: { player.settings.crossfadeSeconds },
                            set: { newValue in
                                player.settings.crossfadeSeconds = newValue.rounded()
                                player.syncDspSettings()
                                player.refreshAutomixPlanIfNeeded()
                            }
                        ),
                        range: 0...12,
                        step: 1,
                        disabled: isBypassed,
                        colors: colors
                    )
                }

                ReChordRowDivider(colors: colors)

                sliderSettingRow(
                    icon: "waveform.path",
                    title: ReChordL10n.string("playback_fade", fallback: "Fade on play, pause & skip"),
                    subtitle: ReChordL10n.string(
                        "playback_fade_subtitle",
                        fallback: "Smoothly fades volume when starting, pausing, or skipping tracks"
                    ),
                    valueText: player.settings.playbackFadeMs == 0
                        ? ReChordL10n.string("off", fallback: "Off")
                        : "\(player.settings.playbackFadeMs) ms",
                    value: Binding(
                        get: { Double(player.settings.playbackFadeMs / 100) },
                        set: { step in
                            player.settings.playbackFadeMs = Int(step.rounded()) * 100
                        }
                    ),
                    range: 0...10,
                    step: 1,
                    disabled: isBypassed,
                    colors: colors
                )

                ReChordRowDivider(colors: colors)

                ReChordSettingsToggleRow(
                    icon: "forward.end",
                    title: ReChordL10n.string("skip_silence", fallback: "Skip silence"),
                    subtitle: ReChordL10n.string("skip_silence_subtitle", fallback: "Trim gaps longer than a second"),
                    isOn: Binding(
                        get: { player.settings.skipSilence },
                        set: { newValue in
                            player.settings.skipSilence = newValue
                            player.syncDspSettings()
                        }
                    ),
                    disabled: isBypassed,
                    colors: colors
                )

                ReChordRowDivider(colors: colors)

                ReChordSettingsToggleRow(
                    icon: "link",
                    title: ReChordL10n.string("gapless_playback", fallback: "Gapless Playback"),
                    subtitle: ReChordL10n.string(
                        "gapless_playback_subtitle",
                        fallback: "Seamless transitions across live albums and continuous mixes"
                    ),
                    isOn: Binding(
                        get: { player.settings.gaplessPlayback },
                        set: { player.settings.gaplessPlayback = $0 }
                    ),
                    colors: colors
                )
            }

            // Group 4: Queue & Behavior
            ReChordSettingsGroup(
                header: ReChordL10n.string("playback_group_queue_behavior", fallback: "Queue & Behavior"),
                colors: colors
            ) {
                ReChordSettingsToggleRow(
                    icon: "shuffle",
                    title: ReChordL10n.string("play_resets_shuffle", fallback: "Play resets shuffle"),
                    subtitle: ReChordL10n.string(
                        "play_resets_shuffle_subtitle",
                        fallback: "Off: Play keeps shuffle as you left it. On: Play on an album or playlist turns shuffle off so it plays in order."
                    ),
                    isOn: Binding(
                        get: { player.settings.playResetsShuffle },
                        set: { player.settings.playResetsShuffle = $0 }
                    ),
                    colors: colors
                )

                ReChordRowDivider(colors: colors)

                ReChordSettingsToggleRow(
                    icon: "square.stack",
                    title: ReChordL10n.string("continue_next_album", fallback: "Continue to next album"),
                    subtitle: ReChordL10n.string(
                        "continue_next_album_subtitle",
                        fallback: "When an album finishes, automatically play the next album before Autoplay"
                    ),
                    isOn: Binding(
                        get: { player.settings.continueNextAlbum },
                        set: { player.settings.continueNextAlbum = $0 }
                    ),
                    colors: colors
                )

                ReChordRowDivider(colors: colors)

                ReChordSettingsToggleRow(
                    icon: "moon.zzz",
                    title: ReChordL10n.string("sleep_timer_fade_out", fallback: "Fade out before pausing"),
                    subtitle: ReChordL10n.string(
                        "sleep_timer_fade_out_subtitle",
                        fallback: "Gradually lowers volume over the last 30 seconds"
                    ),
                    isOn: Binding(
                        get: { player.settings.sleepTimerFadeOut },
                        set: { player.settings.sleepTimerFadeOut = $0 }
                    ),
                    colors: colors
                )
            }
        }
        .navigationTitle(ReChordL10n.string("playback", fallback: "Playback"))
    }

    private func sliderSettingRow(
        icon: String,
        title: String,
        subtitle: String,
        valueText: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        disabled: Bool,
        colors: ReChordColors
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 14) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .regular))
                    .foregroundStyle(colors.onBackground)
                    .frame(width: 22, height: 22)
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(title)
                            .font(.system(size: 16))
                            .foregroundStyle(colors.onBackground)
                        Spacer()
                        Text(valueText)
                            .font(.system(size: 15).monospacedDigit())
                            .foregroundStyle(colors.onSurfaceVariant)
                    }
                    Text(subtitle)
                        .font(.system(size: 13))
                        .foregroundStyle(colors.onSurfaceVariant)
                        .lineLimit(2)
                }
            }

            Slider(value: value, in: range, step: step)
                .tint(colors.primary)
                .disabled(disabled)
                .padding(.leading, 36)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .opacity(disabled ? 0.45 : 1.0)
    }
}
