// Settings — Live audio fidelity card, USB/DAC audio & Playback category submenus.
import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordNetwork
import ReChordDesignSystem
import SwiftUI

// MARK: - Pinned Live Audio Fidelity Card (Upstream v1.32.0 SettingsAudioSections.kt Parity)

struct LiveAudioFidelityCard: View {
    let player: ReChordPlayerEngine
    let colors: ReChordColors
    let onTapPipeline: () -> Void

    private var hasActiveTrack: Bool {
        player.currentSong != nil
    }

    private var assessment: AudioFidelity.Assessment {
        player.fidelityAssessment
    }

    private var routeLabel: String {
        switch player.activeFormat.routeKind {
        case .usbDAC: return "USB DAC"
        case .wiredHeadphones: return "Wired"
        case .bluetooth: return "Bluetooth"
        case .airPlay: return "AirPlay"
        case .hdmi: return "HDMI"
        case .carAudio: return "Car Audio"
        case .speaker:
            return ReChordAudioOutputLabels.currentFormFactor == .pad ? "iPad Speaker" : "iPhone Speaker"
        case .unknown: return "Audio Output"
        }
    }

    private var accentColor: Color {
        guard hasActiveTrack else { return colors.onSurfaceVariant }
        if assessment.isBitPerfectCandidate || assessment.score >= 95 {
            return ReChordPalette.verifiedGreen
        }
        if assessment.score >= 80 {
            return colors.primary
        }
        return Color.orange
    }

    private var summarySubtitle: String {
        guard hasActiveTrack else {
            return ReChordL10n.string(
                "live_audio_fidelity_idle",
                fallback: "Play a track to see live score"
            )
        }
        if let topDeduction = assessment.deductions.first {
            return "\(topDeduction.label) (-\(topDeduction.points))"
        }
        return assessment.verificationDetail
    }

    var body: some View {
        Button(action: onTapPipeline) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 12) {
                    ZStack {
                        Circle()
                            .stroke(colors.outline, lineWidth: 3)
                            .frame(width: 46, height: 46)
                        if hasActiveTrack {
                            Circle()
                                .trim(from: 0, to: CGFloat(max(0, min(100, assessment.score))) / 100.0)
                                .stroke(accentColor, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                                .frame(width: 46, height: 46)
                        }
                        Text(hasActiveTrack ? "\(assessment.score)" : "—")
                            .font(.system(size: 15, weight: .bold).monospacedDigit())
                            .foregroundStyle(colors.onBackground)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(ReChordL10n.string("live_audio_fidelity_title", fallback: "Audio Fidelity"))
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(colors.onBackground)
                            if hasActiveTrack {
                                Text(assessment.grade)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(accentColor)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(accentColor.opacity(0.14), in: Capsule())
                            }
                        }
                        Text(summarySubtitle)
                            .font(.system(size: 13))
                            .foregroundStyle(colors.onSurfaceVariant)
                            .lineLimit(2)
                    }

                    Spacer(minLength: 4)

                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(colors.onSurfaceVariant.opacity(0.75))
                }

                HStack(spacing: 8) {
                    Label(routeLabel, systemImage: player.activeFormat.routeKind == .usbDAC ? "cable.connector" : "speaker.wave.2")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(colors.onSurfaceVariant)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(colors.surfaceVariant, in: Capsule())

                    if player.isEffectivePurePathActive {
                        Label(
                            player.isAutoUsbPurePathActive ? "USB Pure Path" : "Pure Path",
                            systemImage: "waveform"
                        )
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(ReChordPalette.verifiedGreen)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(ReChordPalette.verifiedGreen.opacity(0.14), in: Capsule())
                    }

                    Spacer(minLength: 0)
                }
            }
            .padding(14)
            .background(colors.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(colors.outline, lineWidth: 0.75)
            }
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityHint(
            ReChordL10n.string("live_audio_fidelity_tap_details", fallback: "Tap to inspect full audio pipeline")
        )
        .padding(.horizontal, 20)
        .padding(.top, 16)
    }
}

// MARK: - Dedicated USB & DAC Audio Subpage (Upstream v1.32.0 SettingsAudioSections.kt Parity)

struct UsbDacAudioSettingsSubmenu: View {
    let player: ReChordPlayerEngine
    @Binding var showPipeline: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            VStack(spacing: 0) {
                LiveAudioFidelityCard(player: player, colors: colors) {
                    showPipeline = true
                }

                ReChordSettingsGroup(
                    header: ReChordL10n.string("usb_dac_audio", fallback: "USB & DAC Audio"),
                    footer: ReChordL10n.string(
                        "usb_dac_audio_footer",
                        fallback: "Pure Path connects CoreAudio directly to your USB DAC without software EQ or mixing. For full headroom, classify your USB DAC as \"Other Device\" in iOS Settings → Sounds & Haptics → Headphone Safety."
                    ),
                    colors: colors
                ) {
                    ReChordSettingsToggleRow(
                        icon: "cable.connector.horizontal",
                        title: ReChordL10n.string("usb_dac_auto_pure_path", fallback: "Auto Pure Path on USB DAC"),
                        subtitle: ReChordL10n.string(
                            "usb_dac_auto_pure_path_subtitle",
                            fallback: "Automatically bypass EQ & effects on USB DACs while keeping them for Bluetooth & speakers"
                        ),
                        isOn: Binding(
                            get: { player.settings.usbDacAutoPurePath },
                            set: {
                                player.settings.usbDacAutoPurePath = $0
                                player.applyOutputRoutingSettings()
                            }
                        ),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "waveform",
                        title: "Pure Path (Always Bypass DSP)",
                        subtitle: "Bypass all software DSP stages on every output",
                        isOn: Binding(
                            get: { player.settings.purePathBitPerfect },
                            set: {
                                player.settings.purePathBitPerfect = $0
                                player.applyOutputRoutingSettings()
                            }
                        ),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "cable.connector",
                        title: ReChordL10n.string("bit_perfect_action_match_dac_rate", fallback: "Match DAC sample rate"),
                        subtitle: ReChordL10n.string(
                            "match_dac_sample_rate_subtitle",
                            fallback: "Match USB DAC hardware clock to track sample rate"
                        ),
                        isOn: Binding(
                            get: { player.settings.nativeSampleRateMatching },
                            set: {
                                player.settings.nativeSampleRateMatching = $0
                                player.applyOutputRoutingSettings()
                            }
                        ),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "cpu",
                        title: "USB only · DSD over PCM (DoP)",
                        subtitle: "Encapsulate DSD streams for compatible USB DACs (requires 100% volume)",
                        isOn: Binding(
                            get: { player.settings.enableDoP },
                            set: {
                                player.settings.enableDoP = $0
                                player.applyOutputRoutingSettings()
                            }
                        ),
                        colors: colors
                    )
                }
            }
            .padding(.bottom, 24)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle(ReChordL10n.string("usb_dac_audio", fallback: "USB & DAC Audio"))
    }
}

// MARK: - Category 2: Playback (Android SettingsAudioSections.kt v1.32.0 Parity)

struct PlaybackSettingsSubmenu: View {
    let player: ReChordPlayerEngine
    @Binding var showEqualizer: Bool
    @Binding var showSpeedPitch: Bool
    @Binding var showPipeline: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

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

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            VStack(spacing: 0) {
                // Pinned live Audio Fidelity card at top of Playback
                LiveAudioFidelityCard(player: player, colors: colors) {
                    showPipeline = true
                }

                // Group 1: Audio Output
                ReChordSettingsGroup(
                    header: ReChordL10n.string("playback_group_audio_output", fallback: "Audio Output"),
                    colors: colors
                ) {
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
                            title: "Audio Pipeline Diagnostics",
                            value: player.currentSong != nil ? "\(player.fidelityAssessment.score)/100" : "Idle",
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)
                }

                // Group 2: Sound & Effects
                ReChordSettingsGroup(
                    header: ReChordL10n.string("playback_group_sound_effects", fallback: "Sound & Effects"),
                    colors: colors
                ) {
                    NavigationLink {
                        ReplayGainModePickerView(player: player)
                    } label: {
                        ReChordSettingsRow(
                            icon: "speaker.wave.2",
                            title: "ReplayGain",
                            subtitle: player.isEffectivePurePathActive
                                ? (player.isAutoUsbPurePathActive ? "Auto-bypassed on USB DAC" : "Bypassed while Pure Path is active")
                                : "Balance loudness across tracks and albums",
                            value: player.settings.replayGainMode.displayName,
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(player.isEffectivePurePathActive)
                    .opacity(player.isEffectivePurePathActive ? 0.45 : 1.0)

                    ReChordRowDivider(colors: colors)

                    ReChordSettingsToggleRow(
                        icon: "waveform.badge.magnifyingglass",
                        title: "Audio Normalization",
                        subtitle: "Keep perceived volume steady across mixed playlists",
                        isOn: Binding(
                            get: { player.settings.audioNormalization },
                            set: {
                                player.settings.audioNormalization = $0
                                player.syncDspSettings()
                            }
                        ),
                        disabled: player.isEffectivePurePathActive,
                        colors: colors
                    )

                    ReChordRowDivider(colors: colors)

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

                    ReChordRowDivider(colors: colors)

                    Button {
                        showSpeedPitch = true
                    } label: {
                        ReChordSettingsRow(
                            icon: "gauge.with.needle",
                            title: ReChordL10n.string("speed_pitch_title", fallback: "Speed & Pitch"),
                            subtitle: player.isEffectivePurePathActive
                                ? ReChordL10n.string("speed_pitch_bit_perfect_bypassed", fallback: "Bypassed while Direct USB Bit-Perfect output is active.")
                                : ReChordL10n.string("speed_pitch_subtitle", fallback: "Playback tempo, semitone pitch, and A=432 Hz tuning"),
                            value: player.activeSpeedPitchStatusLabel,
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)
                    .opacity(player.isEffectivePurePathActive ? 0.50 : 1.0)
                }

                // Group 3: Transitions
                ReChordSettingsGroup(
                    header: ReChordL10n.string("playback_group_transitions", fallback: "Transitions"),
                    colors: colors
                ) {
                    NavigationLink {
                        AutomixSettingsView(player: player)
                    } label: {
                        ReChordSettingsRow(
                            icon: "waveform.path.ecg",
                            title: ReChordL10n.string("automix", fallback: "AutoMix"),
                            subtitle: player.isEffectivePurePathActive
                                ? (player.isAutoUsbPurePathActive ? "Auto-bypassed on USB DAC" : "Bypassed while Pure Path is active")
                                : ReChordL10n.string(
                                    "automix_subtitle",
                                    fallback: "Seamless beat-matched and loudness-balanced transitions"
                                ),
                            value: player.isEffectivePurePathActive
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
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "link",
                        title: "Gapless Playback",
                        subtitle: "Seamless transitions across live albums and continuous mixes",
                        isOn: Binding(
                            get: { player.settings.gaplessPlayback },
                            set: { player.settings.gaplessPlayback = $0 }
                        ),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "forward.end",
                        title: "Skip Silence",
                        subtitle: "Trim extended silent intros and outros",
                        isOn: Binding(
                            get: { player.settings.skipSilence },
                            set: {
                                player.settings.skipSilence = $0
                                player.syncDspSettings()
                            }
                        ),
                        disabled: player.isEffectivePurePathActive,
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "waveform.path",
                        title: "Playback Fade",
                        subtitle: "Smooth short fade when starting or pausing playback",
                        isOn: Binding(
                            get: { player.settings.playbackFade },
                            set: { player.settings.playbackFade = $0 }
                        ),
                        disabled: player.isEffectivePurePathActive,
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Label("Crossfade", systemImage: "shuffle.circle")
                                .font(.system(size: 16))
                                .foregroundStyle(colors.onBackground)
                            Spacer()
                            Text(player.settings.crossfadeSeconds == 0 ? "Off" : "\(Int(player.settings.crossfadeSeconds))s")
                                .font(.system(size: 15).monospacedDigit())
                                .foregroundStyle(colors.onSurfaceVariant)
                        }
                        Slider(
                            value: Binding(
                                get: { player.settings.crossfadeSeconds },
                                set: {
                                    player.settings.crossfadeSeconds = $0.rounded()
                                    player.syncDspSettings()
                                    player.refreshAutomixPlanIfNeeded()
                                }
                            ),
                            in: 0...12,
                            step: 1
                        )
                        .tint(colors.primary)
                        .disabled(player.isEffectivePurePathActive)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .opacity(player.isEffectivePurePathActive ? 0.45 : 1.0)
                }

                // Group 4: Queue & Behavior
                ReChordSettingsGroup(
                    header: ReChordL10n.string("playback_group_queue_behavior", fallback: "Queue & Behavior"),
                    colors: colors
                ) {
                    ReChordSettingsToggleRow(
                        icon: "shuffle",
                        title: "Play Resets Shuffle",
                        subtitle: "Turn shuffle off when starting a specific track or album",
                        isOn: Binding(
                            get: { player.settings.playResetsShuffle },
                            set: { player.settings.playResetsShuffle = $0 }
                        ),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "square.stack",
                        title: "Continue to Next Album",
                        subtitle: "Automatically queue the next album when the current one finishes",
                        isOn: Binding(
                            get: { player.settings.continueNextAlbum },
                            set: { player.settings.continueNextAlbum = $0 }
                        ),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "moon.zzz",
                        title: "Sleep Timer Fade Out",
                        subtitle: "Gently lower volume before pausing when Sleep Timer ends",
                        isOn: Binding(
                            get: { player.settings.sleepTimerFadeOut },
                            set: { player.settings.sleepTimerFadeOut = $0 }
                        ),
                        colors: colors
                    )
                }
            }
            .padding(.bottom, 24)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle(ReChordL10n.string("playback", fallback: "Playback"))
    }
}

struct ReplayGainModePickerView: View {
    let player: ReChordPlayerEngine
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            VStack(spacing: 0) {
                ReChordSettingsGroup(header: "ReplayGain Mode", colors: colors) {
                    ForEach(Array(ReplayGainMode.allCases.enumerated()), id: \.element.id) { idx, mode in
                        if idx > 0 {
                            ReChordRowDivider(startInset: 16, colors: colors)
                        }
                        Button {
                            player.settings.replayGainMode = mode
                            player.syncDspSettings()
                        } label: {
                            HStack {
                                Text(mode.displayName)
                                    .font(.system(size: 16))
                                    .foregroundStyle(colors.onBackground)
                                Spacer()
                                if player.settings.replayGainMode == mode {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(colors.primary)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }

                ReChordSettingsGroup(
                    header: "Gain & Headroom",
                    footer: "Preamp shifts target loudness for ReplayGain tracks. Prevent Clipping limits positive gain using peak metadata.",
                    colors: colors
                ) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Preamp")
                                .font(.system(size: 16))
                                .foregroundStyle(colors.onBackground)
                            Spacer()
                            Text(String(format: "%+.1f dB", player.settings.replayGainPreampDb))
                                .font(.system(size: 15).monospacedDigit())
                                .foregroundStyle(colors.onSurfaceVariant)
                        }
                        Slider(
                            value: Binding(
                                get: { player.settings.replayGainPreampDb },
                                set: {
                                    player.settings.replayGainPreampDb = ($0 * 2).rounded() / 2
                                    player.syncDspSettings()
                                }
                            ),
                            in: -6.0...6.0,
                            step: 0.5
                        )
                        .tint(colors.primary)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)

                    ReChordRowDivider(startInset: 16, colors: colors)

                    ReChordSettingsToggleRow(
                        icon: "shield.lefthalf.filled",
                        title: "Prevent Clipping",
                        subtitle: "Protect dynamic peaks from digital distortion",
                        isOn: Binding(
                            get: { player.settings.replayGainPreventClipping },
                            set: {
                                player.settings.replayGainPreventClipping = $0
                                player.syncDspSettings()
                            }
                        ),
                        colors: colors
                    )
                }
            }
            .padding(.bottom, 24)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle("ReplayGain")
    }
}
