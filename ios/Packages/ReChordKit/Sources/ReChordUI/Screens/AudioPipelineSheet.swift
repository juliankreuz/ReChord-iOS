// ReChordUI — Audio Pipeline & Fidelity Score sheet (honest CoreAudio USB UAC2 diagnostics).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import SwiftUI

public struct AudioPipelineSheet: View {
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

    private var assessment: AudioFidelity.Assessment { player.fidelityAssessment }
    private var format: PlaybackAudioFormat { player.activeFormat }

    private var activeSourceDisplayLabel: String? {
        if let name = player.activeStreamSourceName, !name.isEmpty {
            if player.activeStreamSourceKind == .addon && player.currentSong?.sourceKind == .youtube {
                return "\(name) (Direct Source)"
            }
            return name
        }
        guard let kind = player.activeStreamSourceKind ?? player.currentSong?.sourceKind else { return nil }
        switch kind {
        case .local: return "Local Music"
        case .download: return "Downloads"
        case .youtube: return "YouTube Music"
        case .jiosaavn: return "JioSaavn"
        case .addon: return "Open Add-on"
        case .webdav: return "WebDAV"
        case .smb: return "SMB"
        }
    }

    private var scoreColor: Color {
        switch assessment.score {
        case 95...100: return ReChordPalette.verifiedGreen
        case 75..<95: return ReChordPalette.hiResGold
        default: return ReChordPalette.warningAmber
        }
    }

    public var body: some View {
        NavigationStack {
            List {
                // Score hero card
                Section {
                    HStack(spacing: 20) {
                        ZStack {
                            Circle()
                                .stroke(scoreColor.opacity(0.2), lineWidth: 8)
                            Circle()
                                .trim(from: 0, to: CGFloat(assessment.score) / 100.0)
                                .stroke(scoreColor, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                            VStack(spacing: 0) {
                                Text("\(assessment.score)")
                                    .font(.title2.bold().monospacedDigit())
                                    .foregroundStyle(colors.onBackground)
                                Text("/ 100")
                                    .font(.caption2)
                                    .foregroundStyle(colors.onSurfaceVariant)
                            }
                        }
                        .frame(width: 78, height: 78)

                        VStack(alignment: .leading, spacing: 4) {
                            Text(assessment.grade)
                                .font(.headline)
                                .foregroundStyle(colors.onBackground)
                            Text(assessment.outputLabel)
                                .font(.subheadline)
                                .foregroundStyle(colors.onSurfaceVariant)
                            Text(assessment.verificationDetail)
                                .font(.caption)
                                .foregroundStyle(colors.onSurfaceVariant)
                        }
                    }
                    .padding(.vertical, 6)
                }
                .listRowBackground(colors.surfaceVariant)

                // Pure Path control
                Section("Bit-Perfect & Sample Rate") {
                    Toggle(isOn: Binding(
                        get: { player.settings.purePathBitPerfect },
                        set: { newValue in
                            player.settings.purePathBitPerfect = newValue
                            player.syncDspSettings()
                        }
                    )) {
                        Label("Pure Path (Bypass DSP)", systemImage: "waveform.path.ecg")
                    }
                    .tint(colors.primary)

                    Toggle(isOn: Binding(
                        get: { player.settings.nativeSampleRateMatching },
                        set: { player.settings.nativeSampleRateMatching = $0 }
                    )) {
                        Label("Native USB DAC Rate Matching", systemImage: "cable.connector")
                    }
                    .tint(colors.primary)
                }
                .listRowBackground(colors.surfaceVariant)

                // Signal chain telemetry
                Section("Signal Chain") {
                    if let sourceLabel = activeSourceDisplayLabel {
                        LabeledContent("Stream Source", value: sourceLabel)
                    }
                    LabeledContent("Source Codec", value: format.codecName ?? "—")
                    if let kbps = format.bitrateKbps, kbps > 0 {
                        LabeledContent("Bitrate", value: "\(kbps) kbps")
                    }
                    LabeledContent(
                        "Source Rate",
                        value: format.sourceSampleRateHz.map(AudioFidelity.formatRate) ?? "—"
                    )
                    LabeledContent(
                        "CoreAudio Output Rate",
                        value: format.outputSampleRateHz.map(AudioFidelity.formatRate) ?? "—"
                    )
                    LabeledContent(
                        "Precision",
                        value: "\(format.sourceBitDepth ?? 16)-bit → Float32 CoreAudio"
                    )
                    LabeledContent("Active Output", value: format.outputPortName)
                    LabeledContent(
                        "System Volume",
                        value: "\(Int((format.systemOutputVolume * 100).rounded()))%"
                    )
                }
                .listRowBackground(colors.surfaceVariant)

                // Deductions / active DSP stages
                if !assessment.deductions.isEmpty {
                    Section("Path Adjustments") {
                        ForEach(assessment.deductions) { deduction in
                            HStack {
                                Text(deduction.label)
                                    .font(.subheadline)
                                    .foregroundStyle(colors.onBackground)
                                Spacer()
                                Text("-\(deduction.points)")
                                    .font(.subheadline.monospacedDigit().weight(.semibold))
                                    .foregroundStyle(ReChordPalette.warningAmber)
                            }
                        }
                    }
                    .listRowBackground(colors.surfaceVariant)
                }

                Section {
                    Text(
                        "iOS CoreAudio natively drives USB-C and Lightning DACs at the track's sample rate when Pure Path is enabled and system volume is at 100%. This score reflects known software-path modifications, not hardware bus attestation."
                    )
                    .font(.caption)
                    .foregroundStyle(colors.onSurfaceVariant)
                }
                .listRowBackground(colors.surfaceVariant)
            }
            .scrollContentBackground(.hidden)
            .background(colors.background.ignoresSafeArea())
            .navigationTitle("Audio Pipeline")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .tint(colors.primary)
    }
}
