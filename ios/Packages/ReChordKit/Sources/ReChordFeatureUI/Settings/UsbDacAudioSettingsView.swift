// ReChordFeatureUI — Live Audio Fidelity card, responsive pinned scaffold, and USB & DAC Audio settings subpage.
// Exact parity with Android SettingsAudioSections.kt PinnedAudioFidelityScaffold & iOS CoreAudio Pure Path terminology.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordDesignSystem
import SwiftUI

// MARK: - Responsive Pinned Audio Fidelity Container (Android PinnedAudioFidelityScaffold Parity)

struct PinnedAudioFidelityScrollContainer<Content: View>: View {
    let player: ReChordPlayerEngine
    let colors: ReChordColors
    let onTapPipeline: () -> Void
    @ViewBuilder let content: (_ isPinned: Bool) -> Content

    var body: some View {
        GeometryReader { geo in
            // Pin on portrait phones & tablets (>= 460pt tall); scroll inline on short landscape viewports.
            let shouldPin = geo.size.height >= 460
            if shouldPin {
                VStack(spacing: 0) {
                    LiveAudioFidelityCard(player: player, colors: colors, onTapPipeline: onTapPipeline)
                        .padding(.bottom, 8)
                        .background(colors.background)
                    Rectangle()
                        .fill(colors.outline.opacity(0.65))
                        .frame(height: 0.5)
                    ScrollView {
                        VStack(spacing: 0) {
                            content(true)
                        }
                        .padding(.bottom, 28)
                    }
                }
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        LiveAudioFidelityCard(player: player, colors: colors, onTapPipeline: onTapPipeline)
                        content(false)
                    }
                    .padding(.bottom, 28)
                }
            }
        }
        .background(colors.background.ignoresSafeArea())
    }
}

// MARK: - Pinned Live Audio Fidelity Card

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
        return ReChordPalette.warningAmber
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
        .padding(.horizontal, 16)
        .padding(.top, 12)
    }
}

// MARK: - Dedicated USB & DAC Audio Subpage (iOS CoreAudio Pure Path)

struct UsbDacAudioSettingsSubmenu: View {
    let player: ReChordPlayerEngine
    @Binding var showPipeline: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        PinnedAudioFidelityScrollContainer(player: player, colors: colors, onTapPipeline: { showPipeline = true }) { isPinned in
            ReChordSettingsGroup(
                header: ReChordL10n.string("usb_dac_audio", fallback: "USB & DAC Audio"),
                footer: ReChordL10n.string(
                    "usb_dac_audio_footer",
                    fallback: "Pure Path connects CoreAudio directly to your USB DAC without software EQ or mixing. For full headroom, classify your USB DAC as \"Other Device\" in iOS Settings → Sounds & Haptics → Headphone Safety."
                ),
                topSpacing: isPinned ? 14 : 20,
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
                    title: ReChordL10n.string("pure_path_always_bypass", fallback: "Pure Path (Always Bypass DSP)"),
                    subtitle: ReChordL10n.string(
                        "pure_path_always_bypass_subtitle",
                        fallback: "Bypass all software DSP stages on every output"
                    ),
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
                    title: ReChordL10n.string("usb_dop_title", fallback: "DSD over PCM (DoP)"),
                    subtitle: ReChordL10n.format(
                        "usb_dop_subtitle",
                        fallback: "Encapsulate DSD streams for compatible USB DACs (requires %@ volume)",
                        (1.0).formatted(.percent)
                    ),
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
        .navigationTitle(ReChordL10n.string("usb_dac_audio", fallback: "USB & DAC Audio"))
    }
}
