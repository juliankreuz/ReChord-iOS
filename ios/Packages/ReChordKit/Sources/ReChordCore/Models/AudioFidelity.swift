// ReChordCore — Honest CoreAudio-aware Audio Fidelity scoring (adapted from ReChord / Auris).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation

/// Diagnostic estimate of modifications between decoded PCM and the audio output on iOS.
///
/// Mirrors ReChord Android's Auris-inspired 0–100 scoring rules while remaining honest
/// about Apple's CoreAudio architecture: iOS natively switches USB DAC hardware rates via
/// CoreAudio UAC2, but does not expose a hardware-level bit-perfect attestation API.
public enum AudioFidelity {

    public enum Verification: String, Sendable, Equatable {
        /// CoreAudio USB DAC matched native sample rate, full bit depth, DSP bypassed, unity volume.
        case nativeRateMatch
        /// No known alterations in app path, but downstream mixer behavior cannot be proven.
        case unverified
        /// Known sample alterations (resampling, Bluetooth re-encoding, DSP, or software attenuation).
        case modified
    }

    public struct Deduction: Sendable, Equatable, Identifiable {
        public var id: String { label }
        public let label: String
        public let points: Int

        public init(label: String, points: Int) {
            self.label = label
            self.points = points
        }
    }

    public struct Inputs: Sendable, Equatable {
        public let routeKind: AudioRouteKind
        public let outputPortName: String
        public let sourceSampleRateHz: Int?
        public let outputSampleRateHz: Int?
        public let sourceBitDepth: Int?
        public let outputBitDepth: Int?
        public let dspBypassed: Bool
        public let equalizerActive: Bool
        public let equalizerMode: EqualizerMode
        public let spatialActive: Bool
        public let replayGainActive: Bool
        public let crossfadeOrAutomixActive: Bool
        public let playbackRateModified: Bool
        /// True when Speed, Pitch, or Concert Tuning (432 / 528 Hz) is active.
        public let speedPitchActive: Bool
        public let isDSD: Bool
        public let isDoPActive: Bool
        /// System output volume (0...1). On iOS CoreAudio UAC2 USB DACs, this tracks the DAC's hardware
        /// volume Feature Unit rather than software PCM scaling (DoP and MQA still require 100% unity).
        public let systemOutputVolume: Float
        /// In-app software gain (0...1) applied inside ReChord before CoreAudio output.
        /// Values below 1.0 attenuate PCM in software.
        public let inAppSoftwareVolume: Float
        /// True when AVAudioSourceNode connects directly to AVAudioEngine.outputNode without mainMixerNode.
        public let directOutputGraphActive: Bool
        /// True when Pure Path / Bit-Perfect Mode is enabled by the listener.
        public let purePathRequested: Bool
        /// True when the active stream carries MQA-encoded Vorbis/container metadata.
        public let isMqa: Bool
        /// Original studio sample rate in Hz reported by MQA metadata when `isMqa` is true.
        public let mqaOriginalSampleRateHz: Int?

        public init(
            routeKind: AudioRouteKind,
            outputPortName: String = "",
            sourceSampleRateHz: Int? = nil,
            outputSampleRateHz: Int? = nil,
            sourceBitDepth: Int? = nil,
            outputBitDepth: Int? = nil,
            dspBypassed: Bool = false,
            equalizerActive: Bool = false,
            equalizerMode: EqualizerMode = .manual,
            spatialActive: Bool = false,
            replayGainActive: Bool = false,
            crossfadeOrAutomixActive: Bool = false,
            playbackRateModified: Bool = false,
            speedPitchActive: Bool = false,
            isDSD: Bool = false,
            isDoPActive: Bool = false,
            systemOutputVolume: Float = 1.0,
            inAppSoftwareVolume: Float = 1.0,
            directOutputGraphActive: Bool = false,
            purePathRequested: Bool = false,
            isMqa: Bool = false,
            mqaOriginalSampleRateHz: Int? = nil
        ) {
            self.routeKind = routeKind
            self.outputPortName = outputPortName
            self.sourceSampleRateHz = sourceSampleRateHz
            self.outputSampleRateHz = outputSampleRateHz
            self.sourceBitDepth = sourceBitDepth
            self.outputBitDepth = outputBitDepth
            self.dspBypassed = dspBypassed
            self.equalizerActive = equalizerActive
            self.equalizerMode = equalizerMode
            self.spatialActive = spatialActive
            self.replayGainActive = replayGainActive
            self.crossfadeOrAutomixActive = crossfadeOrAutomixActive
            self.playbackRateModified = playbackRateModified
            self.speedPitchActive = speedPitchActive
            self.isDSD = isDSD
            self.isDoPActive = isDoPActive
            self.systemOutputVolume = systemOutputVolume
            self.inAppSoftwareVolume = inAppSoftwareVolume
            self.directOutputGraphActive = directOutputGraphActive
            self.purePathRequested = purePathRequested
            self.isMqa = isMqa
            self.mqaOriginalSampleRateHz = mqaOriginalSampleRateHz
        }
    }

    public struct Assessment: Sendable, Equatable {
        public let score: Int
        public let grade: String
        public let activeEffects: [String]
        public let effectsBypassed: Bool
        public let deductions: [Deduction]
        public let verification: Verification
        public let verificationDetail: String
        public let outputLabel: String
        public let isBitPerfectCandidate: Bool
        public let isMqaPassthrough: Bool
        /// True when software volume attenuation (< 100%) is active while playing MQA,
        /// reminding the listener to set volume to 100% for DAC MQA unfolding without penalizing score.
        public let mqaNeedsUnityVolume: Bool
        /// True when in-app software volume is attenuated below 100% (not muted).
        public let softwareVolumeAttenuated: Bool
        /// True when a DSD stream fell back to PCM decimation while volume was below 100%.
        public let dsdBlockedBySoftwareVolume: Bool
    }

    private static let bluetoothCodecPoints = 12
    private static let narrowEncodingPoints = 12
    private static let resamplePoints = 8
    private static let dsdConversionPoints = 6
    private static let loudnessPoints = 4
    private static let equalizerPoints = 8
    private static let spatialPoints = 8
    private static let automixPoints = 6
    private static let speedPitchPoints = 8
    private static let speedPoints = 10
    private static let volumeAttenuationPoints = 4

    public static func assess(_ inputs: Inputs) -> Assessment {
        var deductions: [Deduction] = []

        if inputs.routeKind == .bluetooth {
            deductions.append(Deduction(label: "Bluetooth wireless codec re-encoding", points: bluetoothCodecPoints))
        }

        if let srcBits = inputs.sourceBitDepth, srcBits > 0,
           let outBits = inputs.outputBitDepth, outBits > 0,
           outBits < srcBits {
            deductions.append(Deduction(
                label: "Output precision narrowed (\(srcBits)-bit → \(outBits)-bit)",
                points: narrowEncodingPoints
            ))
        }

        let appNotMuted = inputs.inAppSoftwareVolume.isFinite && inputs.inAppSoftwareVolume > 0.001
        let systemNotMuted = inputs.systemOutputVolume.isFinite && inputs.systemOutputVolume > 0.001
        let softwareAttenuated = inputs.inAppSoftwareVolume.isFinite
            && inputs.inAppSoftwareVolume > 0.001
            && inputs.inAppSoftwareVolume < 0.995
        let usbVolumeAttenuated = inputs.routeKind == .usbDAC
            && inputs.systemOutputVolume.isFinite
            && inputs.systemOutputVolume > 0.001
            && inputs.systemOutputVolume < 0.995
        let dsdBlockedBySoftwareVolume = inputs.isDSD
            && !inputs.isDoPActive
            && inputs.routeKind == .usbDAC
            && inputs.dspBypassed
            && appNotMuted
            && systemNotMuted
            && (softwareAttenuated || usbVolumeAttenuated)

        if inputs.isDSD && !inputs.isDoPActive {
            deductions.append(Deduction(
                label: dsdBlockedBySoftwareVolume
                    ? "DSD converted to PCM · set volume to 100% for DoP"
                    : "DSD decimated to PCM",
                points: dsdConversionPoints
            ))
        }

        if let srcRate = inputs.sourceSampleRateHz, srcRate > 0,
           let outRate = inputs.outputSampleRateHz, outRate > 0,
           srcRate != outRate {
            deductions.append(Deduction(
                label: "Resampled \(formatRate(srcRate)) → \(formatRate(outRate))",
                points: resamplePoints
            ))
        }

        var activeEffects: [String] = []
        if !inputs.dspBypassed {
            if inputs.replayGainActive {
                activeEffects.append("ReplayGain / Loudness")
                deductions.append(Deduction(label: "ReplayGain / Loudness", points: loudnessPoints))
            }
            if inputs.equalizerActive {
                let eqLabel: String
                switch inputs.equalizerMode {
                case .parametric:
                    eqLabel = "Parametric EQ"
                case .dynamic:
                    eqLabel = "Tone Pad Equalizer"
                case .manual:
                    eqLabel = "12-Band Equalizer"
                }
                activeEffects.append(eqLabel)
                deductions.append(Deduction(label: eqLabel, points: equalizerPoints))
            }
            if inputs.spatialActive {
                activeEffects.append("Spatial audio")
                deductions.append(Deduction(label: "Spatial audio", points: spatialPoints))
            }
            if inputs.crossfadeOrAutomixActive {
                activeEffects.append("Crossfade / AutoMix")
                deductions.append(Deduction(label: "Crossfade / AutoMix", points: automixPoints))
            }
            if inputs.speedPitchActive {
                activeEffects.append("Speed & Pitch")
                deductions.append(Deduction(label: "Speed & Pitch", points: speedPitchPoints))
            } else if inputs.playbackRateModified {
                activeEffects.append("Playback Speed")
                deductions.append(Deduction(label: "Playback Speed", points: speedPoints))
            }
        }

        if !inputs.inAppSoftwareVolume.isFinite || inputs.inAppSoftwareVolume <= 0.001 {
            deductions.append(Deduction(label: "App output muted", points: 100))
        } else if softwareAttenuated && inputs.isDoPActive {
            let pct = max(1, min(99, Int((inputs.inAppSoftwareVolume * 100).rounded())))
            deductions.append(Deduction(
                label: "In-app volume below 100% (\(pct)%) · 100% required for DoP",
                points: volumeAttenuationPoints
            ))
        }

        if inputs.routeKind == .usbDAC || (inputs.routeKind == .wiredHeadphones && inputs.purePathRequested) {
            let vol = inputs.systemOutputVolume
            if !vol.isFinite || vol <= 0.001 {
                deductions.append(Deduction(label: "System output muted", points: 100))
            } else if inputs.routeKind == .usbDAC && vol < 0.995 && inputs.isDoPActive {
                let pct = max(1, min(99, Int((vol * 100).rounded())))
                deductions.append(Deduction(
                    label: "USB volume below 100% (\(pct)%) · 100% required for DoP",
                    points: volumeAttenuationPoints
                ))
            }
        }

        let totalPenalty = deductions.reduce(0) { $0 + $1.points }
        let score = max(0, min(100, 100 - totalPenalty))

        let ratesKnownAndMatched: Bool = {
            guard let src = inputs.sourceSampleRateHz, src > 0,
                  let out = inputs.outputSampleRateHz, out > 0 else {
                return false
            }
            return src == out
        }()

        let isWiredDongleBitPerfectCandidate = inputs.routeKind == .wiredHeadphones
            && inputs.purePathRequested
            && inputs.dspBypassed
            && ratesKnownAndMatched
            && deductions.isEmpty
            && activeEffects.isEmpty

        let isUSBBitPerfectCandidate = (inputs.routeKind == .usbDAC
            && ratesKnownAndMatched
            && deductions.isEmpty
            && (inputs.dspBypassed || activeEffects.isEmpty))
            || isWiredDongleBitPerfectCandidate

        let verification: Verification
        if !deductions.isEmpty {
            verification = .modified
        } else if isUSBBitPerfectCandidate {
            verification = .nativeRateMatch
        } else {
            verification = .unverified
        }

        let wiredPurePathVolumeAttenuated = inputs.routeKind == .wiredHeadphones
            && inputs.purePathRequested
            && inputs.systemOutputVolume.isFinite
            && inputs.systemOutputVolume > 0.001
            && inputs.systemOutputVolume < 0.995
        let mqaNeedsUnityVolume = inputs.isMqa
            && isUSBBitPerfectCandidate
            && (softwareAttenuated || usbVolumeAttenuated || wiredPurePathVolumeAttenuated)
        let isMqaPassthrough = inputs.isMqa && isUSBBitPerfectCandidate && !mqaNeedsUnityVolume
        let transportTag = inputs.routeKind == .usbDAC ? "CoreAudio USB UAC2" : "CoreAudio Wired Direct"

        let verificationDetail: String
        switch verification {
        case .nativeRateMatch:
            if inputs.isDoPActive {
                verificationDetail = "DoP DSD stream matched to CoreAudio USB DAC at unity gain"
            } else if isMqaPassthrough {
                if let orig = inputs.mqaOriginalSampleRateHz, orig > 0 {
                    verificationDetail = "MQA passthrough (\(formatRate(orig)) studio master) via \(transportTag) · DSP bypassed"
                } else {
                    verificationDetail = "MQA passthrough via \(transportTag) · DSP bypassed"
                }
            } else {
                let graphTag = inputs.directOutputGraphActive ? "Direct output" : "DSP bypassed"
                if inputs.systemOutputVolume.isFinite && inputs.systemOutputVolume > 0.001 && inputs.systemOutputVolume < 0.995 {
                    let pct = max(1, min(99, Int((inputs.systemOutputVolume * 100).rounded())))
                    verificationDetail = "Native rate matched via \(transportTag) · \(graphTag) · Volume \(pct)%"
                } else {
                    verificationDetail = "Native rate matched via \(transportTag) · \(graphTag)"
                }
            }
        case .unverified:
            verificationDetail = "Original quality · Handled by iOS CoreAudio"
        case .modified:
            verificationDetail = "Audio adjusted in playback path"
        }

        let outputLabel: String
        if deductions.count == 1 && inputs.routeKind == .bluetooth {
            outputLabel = "Bluetooth Wireless"
        } else if !deductions.isEmpty {
            outputLabel = "Modified · \(inputs.routeKind.displayName)"
        } else if isUSBBitPerfectCandidate {
            if inputs.isDoPActive {
                outputLabel = "CoreAudio USB (DoP)"
            } else if isMqaPassthrough {
                outputLabel = inputs.routeKind == .usbDAC ? "CoreAudio USB (MQA Passthrough)" : "CoreAudio Wired (MQA Passthrough)"
            } else {
                outputLabel = inputs.routeKind == .usbDAC ? "CoreAudio USB (Bit-Exact)" : "CoreAudio Wired (Bit-Exact)"
            }
        } else {
            outputLabel = inputs.routeKind.displayName
        }

        let grade: String
        if isUSBBitPerfectCandidate {
            grade = isMqaPassthrough ? "MQA Passthrough" : "Bit-Perfect (CoreAudio)"
        } else if deductions.isEmpty && ratesKnownAndMatched {
            grade = "Original Quality"
        } else if score == 100 {
            grade = "Original Quality"
        } else {
            grade = gradeForScore(score)
        }

        return Assessment(
            score: score,
            grade: grade,
            activeEffects: activeEffects,
            effectsBypassed: inputs.dspBypassed,
            deductions: deductions,
            verification: verification,
            verificationDetail: verificationDetail,
            outputLabel: outputLabel,
            isBitPerfectCandidate: isUSBBitPerfectCandidate,
            isMqaPassthrough: isMqaPassthrough,
            mqaNeedsUnityVolume: mqaNeedsUnityVolume,
            softwareVolumeAttenuated: softwareAttenuated,
            dsdBlockedBySoftwareVolume: dsdBlockedBySoftwareVolume
        )
    }

    private static func gradeForScore(_ score: Int) -> String {
        switch score {
        case 90...: return "Reference"
        case 72...: return "High Fidelity"
        case 55...: return "Mixed Path"
        case 35...: return "Processed"
        default: return "Heavily Processed"
        }
    }

    /// True when iOS's fixed 48 kHz built-in speaker rate is the primary unmuted fidelity limitation
    /// (output rate is actually 48 kHz, differs from source rate, and no mute, bit-depth narrowing,
    /// or DSD conversion takes precedence).
    public static func isFixed48kHzSpeakerResamplingPrimary(
        assessment: Assessment,
        format: PlaybackAudioFormat
    ) -> Bool {
        guard format.routeKind == .speaker,
              assessment.score > 0,
              !assessment.deductions.contains(where: { $0.points >= 100 }),
              let src = format.sourceSampleRateHz, src > 0,
              let out = format.outputSampleRateHz, out > 0,
              abs(out - 48_000) <= 50,
              src != out,
              let firstDeduction = assessment.deductions.first,
              firstDeduction.label.hasPrefix("Resampled ") else {
            return false
        }
        return true
    }

    public static func formatRate(_ hz: Int) -> String {
        if hz % 1000 == 0 {
            return "\(hz / 1000) kHz"
        }
        return String(format: "%.1f kHz", Double(hz) / 1000.0)
    }
}
