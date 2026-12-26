// ReChordPlayerUI — Native iOS HIG Speed, Pitch & Concert Tuning sheet (440 / A4 432 / C5 528 Hz).
// Mirrors Android SpeedPitchDialog.kt behavior & monochrome visual grammar with immediate Lock Screen rate sync.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordDesignSystem
import SwiftUI

public struct SpeedAndPitchSheet: View {
    public let player: ReChordPlayerEngine

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    public init(player: ReChordPlayerEngine) {
        self.player = player
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private var isDefault: Bool {
        !player.settings.isPlaybackTuningActive
    }

    private var isBypassedByPurePath: Bool {
        player.isEffectivePurePathActive
    }

    private var isPitchControlsDisabled: Bool {
        isBypassedByPurePath || player.isUsingRemoteTransport
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if isBypassedByPurePath {
                        infoBanner(
                            text: ReChordL10n.string(
                                "speed_pitch_bit_perfect_bypassed",
                                fallback: "Bypassed while Pure Path (Bit-Perfect) is active."
                            ),
                            accent: ReChordPalette.warningAmber
                        )
                    } else if player.isUsingRemoteTransport {
                        infoBanner(
                            text: ReChordL10n.string(
                                "speed_pitch_remote_hint",
                                fallback: "Speed applies to streaming tracks; pitch and concert tuning apply to local, downloaded, and lossless streams."
                            ),
                            accent: colors.onSurfaceVariant
                        )
                    }

                    speedCard
                    pitchCard
                    concertTuningCard
                }
                .padding(16)
            }
            .background(colors.background.ignoresSafeArea())
            .tint(colors.primary)
            .navigationTitle(ReChordL10n.string("speed_pitch_title", fallback: "Speed & Pitch"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if !isDefault {
                        Button(ReChordL10n.string("speed_pitch_reset", fallback: "Reset")) {
                            player.settings.resetPlaybackTuning()
                            player.applyPlaybackTuning()
                            ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(ReChordL10n.string("done", fallback: "Done")) {
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.height(590), .large])
        .presentationDragIndicator(.visible)
        .tint(colors.primary)
    }

    // MARK: - Speed Card

    private var speedCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(ReChordL10n.string("playback_speed", fallback: "Speed"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(colors.onBackground)
                Spacer()
                Text(PlaybackTuning.formatSpeed(player.settings.playbackSpeed))
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(colors.onBackground)
            }

            Slider(
                value: Binding(
                    get: { Double(PlaybackTuning.clampSpeed(player.settings.playbackSpeed)) },
                    set: { raw in
                        let snapped = Float((raw * 20.0).rounded() / 20.0)
                        player.settings.playbackSpeed = PlaybackTuning.clampSpeed(snapped)
                        player.applyPlaybackTuning()
                    }
                ),
                in: Double(PlaybackTuning.speedMin)...Double(PlaybackTuning.speedMax),
                step: 0.05
            )
            .tint(colors.primary)
            .disabled(isBypassedByPurePath)

            HStack(spacing: 8) {
                ForEach(PlaybackTuning.speedPresets, id: \.self) { preset in
                    let selected = abs(PlaybackTuning.clampSpeed(player.settings.playbackSpeed) - preset) < 0.01
                    Button {
                        player.settings.playbackSpeed = preset
                        player.applyPlaybackTuning()
                        ReChordHaptics.tick(enabled: player.settings.hapticFeedback)
                    } label: {
                        Text(PlaybackTuning.formatSpeed(preset))
                            .font(.caption.weight(selected ? .semibold : .regular).monospacedDigit())
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: 44)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(selected ? colors.primary.opacity(0.16) : colors.surfaceContainerHigh.opacity(0.65))
                            )
                            .overlay {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(
                                        selected ? colors.primary : colors.outline.opacity(0.55),
                                        lineWidth: 1
                                    )
                            }
                            .foregroundStyle(selected ? colors.primary : colors.onBackground)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isBypassedByPurePath)
                }
            }
        }
        .padding(14)
        .background(cardBackground)
        .opacity(isBypassedByPurePath ? 0.45 : 1.0)
    }

    // MARK: - Pitch Card

    private var pitchCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(ReChordL10n.string("playback_pitch", fallback: "Pitch"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(colors.onBackground)
                Spacer()
                Text(PlaybackTuning.formatSemitones(player.settings.playbackPitchSemitones))
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(colors.onBackground)
            }

            Slider(
                value: Binding(
                    get: { Double(PlaybackTuning.clampSemitones(player.settings.playbackPitchSemitones)) },
                    set: { raw in
                        let snapped = Float((raw * 2.0).rounded() / 2.0)
                        player.settings.playbackPitchSemitones = PlaybackTuning.clampSemitones(snapped)
                        player.applyPlaybackTuning()
                    }
                ),
                in: Double(PlaybackTuning.pitchSemitonesMin)...Double(PlaybackTuning.pitchSemitonesMax),
                step: 0.5
            )
            .tint(colors.primary)
            .disabled(isPitchControlsDisabled)

            HStack {
                Text("-12 st")
                Spacer()
                Button {
                    player.settings.playbackPitchSemitones = 0
                    player.applyPlaybackTuning()
                    ReChordHaptics.tick(enabled: player.settings.hapticFeedback)
                } label: {
                    Text("0 st")
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isPitchControlsDisabled)
                Spacer()
                Text("+12 st")
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(colors.onSurfaceVariant)
        }
        .padding(14)
        .background(cardBackground)
        .opacity(isPitchControlsDisabled ? 0.45 : 1.0)
    }

    // MARK: - Concert Tuning Card

    private var concertTuningCard: some View {
        let options: [(ConcertTuning, String)] = [
            (.standard440, ReChordL10n.string("concert_tuning_440", fallback: "440 Hz")),
            (.a4_432, ReChordL10n.string("concert_tuning_432", fallback: "A4 432 Hz")),
            (.c5_528, ReChordL10n.string("concert_tuning_528", fallback: "C5 528 Hz")),
        ]

        return VStack(alignment: .leading, spacing: 10) {
            Text(ReChordL10n.string("concert_tuning_title", fallback: "Concert tuning"))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(colors.onBackground)

            HStack(spacing: 8) {
                ForEach(options, id: \.0.id) { option, label in
                    let selected = player.settings.concertTuning == option
                    Button {
                        player.settings.concertTuning = option
                        player.applyPlaybackTuning()
                        ReChordHaptics.tick(enabled: player.settings.hapticFeedback)
                    } label: {
                        Text(label)
                            .font(.caption.weight(selected ? .semibold : .regular).monospacedDigit())
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity)
                            .frame(minHeight: 44)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(selected ? colors.primary.opacity(0.16) : colors.surfaceContainerHigh.opacity(0.65))
                            )
                            .overlay {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(
                                        selected ? colors.primary : colors.outline.opacity(0.55),
                                        lineWidth: 1
                                    )
                            }
                            .foregroundStyle(selected ? colors.primary : colors.onBackground)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isPitchControlsDisabled)
                }
            }

            Text(concertTuningSubtitle(player.settings.concertTuning))
                .font(.caption)
                .foregroundStyle(colors.onSurfaceVariant)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .background(cardBackground)
        .opacity(isPitchControlsDisabled ? 0.45 : 1.0)
    }

    private func concertTuningSubtitle(_ tuning: ConcertTuning) -> String {
        switch tuning {
        case .standard440:
            return ReChordL10n.string("concert_tuning_440_subtitle", fallback: "Standard concert pitch (A4 = 440 Hz)")
        case .a4_432:
            return ReChordL10n.string("tuning_432hz_subtitle", fallback: "Shift concert pitch down 31.8 cents (432/440 Hz)")
        case .c5_528:
            return ReChordL10n.string("concert_tuning_528_subtitle", fallback: "Shift C5 to 528 Hz (+15.6 cents, A4 ≈ 444 Hz)")
        }
    }

    private func infoBanner(text: String, accent: Color) -> some View {
        Label(text, systemImage: "info.circle")
            .font(.footnote)
            .foregroundStyle(accent)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(cardBackground)
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(accent.opacity(0.32), lineWidth: 0.75)
            }
    }

    @ViewBuilder
    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(colors.surfaceVariant)
            .overlay {
                if colors.isAmoled {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(colors.outline, lineWidth: 0.75)
                }
            }
    }
}
