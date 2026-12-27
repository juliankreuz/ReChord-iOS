// ReChordPlayerUI — Shared formatting & verdict helpers extracted from AudioPipelineSheet (<1,000-line guardrail).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import ReChordAudio
import ReChordCore
import ReChordDesignSystem

@MainActor
enum AudioPipelineFormatter {
    static func activeSourceName(player: ReChordPlayerEngine) -> String {
        if let name = player.activeStreamSourceName, !name.isEmpty {
            if (player.activeStreamSourceKind == .addon || player.activeStreamSourceKind == .qobuz)
                && player.currentSong?.sourceKind == .youtube {
                return "\(name) (Direct Source)"
            }
            return name
        }
        guard let kind = player.activeStreamSourceKind ?? player.currentSong?.sourceKind else { return "—" }
        switch kind {
        case .local: return "Local Music"
        case .download: return "Downloads"
        case .youtube: return "YouTube Music"
        case .jiosaavn: return "JioSaavn"
        case .addon: return "Open Add-on"
        case .qobuz: return "Qobuz"
        case .webdav: return "WebDAV"
        case .jellyfin: return "Jellyfin"
        case .smb: return "SMB"
        }
    }

    static func routeTypeLabel(routeKind: AudioRouteKind) -> String {
        switch routeKind {
        case .usbDAC: return "USB"
        case .wiredHeadphones: return "Wired"
        case .bluetooth: return "Bluetooth"
        case .airPlay: return "AirPlay"
        case .hdmi: return "HDMI"
        case .carAudio: return "Car Audio"
        case .speaker: return ReChordAudioOutputLabels.currentFormFactor == .pad ? "iPad Speaker" : "iPhone Speaker"
        case .unknown: return "Audio Output"
        }
    }

    static func channelsText(channelCount: Int) -> String {
        switch channelCount {
        case 1: return ReChordL10n.string("mono", fallback: "Mono")
        case 2: return ReChordL10n.string("stereo", fallback: "Stereo")
        case let n where n > 2: return "\(n) (Surround)"
        default: return "—"
        }
    }

    static func pcmDataRateText(format: PlaybackAudioFormat) -> String {
        guard format.isLossless,
              let rate = format.sourceSampleRateHz, rate > 0 else { return "—" }
        let bits = format.sourceBitDepth ?? 16
        let channels = max(1, format.channelCount)
        let kbps = (rate * bits * channels) / 1000
        return kbps > 0 ? "\(kbps) kbps" : "—"
    }

    static func buffersText(format: PlaybackAudioFormat, route: AudioRouteSnapshot) -> String {
        let dur = route.ioBufferDurationSeconds
        let rate = Double(format.outputSampleRateHz ?? route.hardwareSampleRateHz)
        guard dur.isFinite, rate.isFinite, dur > 0, rate > 0 else { return "—" }
        let frames = ReChordSafeMath.safeRoundedInt(dur * rate, min: 0, max: 1_000_000)
        let ms = ReChordSafeMath.safeRoundedInt(dur * 1000.0, min: 0, max: 100_000)
        return "\(ms) ms (\(frames) frames)"
    }

    static func loudnessGainText(player: ReChordPlayerEngine) -> String {
        let rgOn = player.settings.replayGainEnabled && player.settings.replayGainMode != .off
        guard rgOn else { return ReChordL10n.string("off", fallback: "Off") }
        guard let db = player.activeLoudnessGainDb else { return "—" }
        let formatted = String(format: "%+.1f dB", db)
        if let src = player.activeLoudnessSource, !src.isEmpty {
            return "\(formatted) · \(src)"
        }
        return formatted
    }

    /// Formatted EQ preset text for the Audio Pipeline DSP stage (matches Android AudioPipelineDialog.kt v1.32.5).
    static func eqPresetText(player: ReChordPlayerEngine) -> String {
        if player.isEffectivePurePathActive || player.isUsingRemoteTransport {
            return ReChordL10n.string("bypassed", fallback: "Bypassed")
        }
        guard player.settings.eqEnabled else {
            return ReChordL10n.string("off", fallback: "Off")
        }
        switch player.settings.eqMode {
        case .dynamic:
            return ReChordL10n.string("equalizer_dynamic", fallback: "Tone Pad")
        case .parametric:
            if let active = player.settings.activePeqProfile {
                return "PEQ · \(active.name)"
            }
            return ReChordL10n.string("equalizer_peq", fallback: "PEQ")
        case .manual:
            if let custom = player.settings.customEqPresets.first(where: {
                $0.matches(bandsDb: player.settings.eqBandsDb, preampDb: player.settings.eqPreampDb)
            }) {
                return custom.name
            }
            return EqualizerPreset.matching(bandsDb: player.settings.eqBandsDb).displayName
        }
    }

    /// Formatted Speed & Pitch text for the Audio Pipeline DSP stage.
    static func speedPitchText(player: ReChordPlayerEngine) -> String {
        if player.isEffectivePurePathActive {
            return ReChordL10n.string("bypassed", fallback: "Bypassed")
        }
        if player.isUsingRemoteTransport {
            let speed = PlaybackTuning.clampSpeed(player.settings.playbackSpeed)
            if abs(speed - 1.0) >= 0.005 {
                return PlaybackTuning.formatSpeed(speed)
            }
            return ReChordL10n.string("off", fallback: "Off")
        }
        return PlaybackTuning.formatSummary(
            speed: player.settings.playbackSpeed,
            semitones: player.settings.playbackPitchSemitones,
            tuning: player.settings.concertTuning
        )
    }

    /// Formatted Stereo Expand / Spatial Audio value for the Audio Pipeline DSP stage (Android parity: 250% vs 100%).
    static func stereoExpandText(player: ReChordPlayerEngine) -> String {
        if player.isEffectivePurePathActive {
            return ReChordL10n.string("bypassed", fallback: "Bypassed")
        }
        if player.activeFormat.isSpatialDolbyAtmos {
            return "100% (Dolby Atmos)"
        }
        return player.isSpatialAudioEffectActive ? "250%" : "100%"
    }

    static func bitExactVerdict(assessment: AudioFidelity.Assessment, format: PlaybackAudioFormat) -> String {
        if assessment.isBitPerfectCandidate {
            let routeTag = format.routeKind == .usbDAC ? "CoreAudio USB" : "CoreAudio wired"
            if assessment.isMqaPassthrough {
                return "Yes (\(routeTag) MQA Passthrough)"
            }
            if assessment.mqaNeedsUnityVolume {
                return "Yes (\(routeTag) native rate · set 100% for MQA)"
            }
            if assessment.softwareVolumeAttenuated {
                return "Yes (\(routeTag) native rate · software volume)"
            }
            return format.isDoPActive ? "Yes (CoreAudio USB DoP)" : "Yes (\(routeTag) native rate)"
        }
        if assessment.dsdBlockedBySoftwareVolume {
            return ReChordL10n.format(
                "pipeline_dsd_pcm_software_volume",
                fallback: "No — DSD converted to PCM (set volume to %@ for DoP)",
                (1.0).formatted(.percent)
            )
        }
        if AudioFidelity.isFixed48kHzSpeakerResamplingPrimary(assessment: assessment, format: format) {
            return ReChordL10n.string(
                "pipeline_speaker_fixed_48khz",
                fallback: "No — Built-in speaker is fixed at 48 kHz by iOS (connect a USB DAC for native rate)"
            )
        }
        if let muteDeduction = assessment.deductions.first(where: { $0.points >= 100 }) {
            return "No — \(muteDeduction.label)"
        }
        if let firstDeduction = assessment.deductions.first {
            return "No — \(firstDeduction.label)"
        }
        return assessment.verificationDetail
    }

    /// Optional MQA passthrough status value for the Output Device stage (Android v1.32.4 parity).
    static func mqaPassthroughStatus(assessment: AudioFidelity.Assessment, isMqa: Bool) -> String? {
        guard isMqa else { return nil }
        if assessment.isMqaPassthrough {
            return ReChordL10n.format(
                "pipeline_mqa_passthrough_active",
                fallback: "Active (%@ bit-exact unfolding)",
                (1.0).formatted(.percent)
            )
        }
        if assessment.mqaNeedsUnityVolume {
            return ReChordL10n.format(
                "pipeline_mqa_software_volume",
                fallback: "Software volume active (set volume to %@ for MQA unfolding)",
                (1.0).formatted(.percent)
            )
        }
        return ReChordL10n.string(
            "pipeline_mqa_inactive",
            fallback: "Inactive (requires USB DAC Pure Path)"
        )
    }
}
