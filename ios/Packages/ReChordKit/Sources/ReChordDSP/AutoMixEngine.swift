// ReChordDSP — Beat-matched AutoMix planner & Signalsmith Stretch transition renderer.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import ReChordCore
import ReChordLoopMixC

/// Beat-locked transition schedule between an outgoing and incoming track.
public struct AutoMixPlan: Sendable, Equatable {
    public let outgoingBpm: Double
    public let incomingBpm: Double
    public let outgoingMixOutSeconds: Double
    public let incomingMixInSeconds: Double
    public let crossfadeDurationSeconds: Double
    /// Playback tempo stretch ratio applied to incoming track during the blend (clamped to [0.94, 1.06]).
    public let tempoMatchRatio: Double
    public let isBeatMatched: Bool
    /// Transition rendering style chosen by the planner & user style preset.
    public let transitionStyle: AutomixTransitionStyle
    /// User-selected style preset used to shape this plan.
    public let stylePreset: AutomixStylePreset
    /// Whether a low-end bass swap is active during the transition.
    public let bassSwap: Bool
    /// Normalized progress fraction (`0.15...0.85`) where the bass handoff centers.
    public let bassSwapFraction: Double
    /// Filter sweep intensity (`0.0...1.0`), non-zero for `RISE` / `DJ_FILTER` blends.
    public let filterSweep: Double
    /// Attenuation-only loudness leveling (in dB, `[-6.0, 0.0]`) applied to the outgoing track.
    public let outgoingGainDb: Double
    /// Attenuation-only loudness leveling (in dB, `[-6.0, 0.0]`) applied to the incoming track.
    public let incomingGainDb: Double
    /// Continuous harmonic compatibility score (`0.0...1.0`) between outgoing and incoming keys.
    public let harmonicScore: Double
    /// True when both tracks have trusted keys that are harmonically compatible.
    public let harmonicCompatible: Bool
    /// Estimated vocal clash intensity (`0.0...1.0`) across the transition window.
    public let vocalClash: Double

    public init(
        outgoingBpm: Double,
        incomingBpm: Double,
        outgoingMixOutSeconds: Double,
        incomingMixInSeconds: Double,
        crossfadeDurationSeconds: Double,
        tempoMatchRatio: Double,
        isBeatMatched: Bool,
        transitionStyle: AutomixTransitionStyle = .equalPowerFade,
        stylePreset: AutomixStylePreset = .auto,
        bassSwap: Bool = false,
        bassSwapFraction: Double = 0.5,
        filterSweep: Double = 0.0,
        outgoingGainDb: Double = 0.0,
        incomingGainDb: Double = 0.0,
        harmonicScore: Double = 0.5,
        harmonicCompatible: Bool = false,
        vocalClash: Double = 0.0
    ) {
        self.outgoingBpm = outgoingBpm
        self.incomingBpm = incomingBpm
        self.outgoingMixOutSeconds = outgoingMixOutSeconds
        self.incomingMixInSeconds = incomingMixInSeconds
        self.crossfadeDurationSeconds = crossfadeDurationSeconds
        self.tempoMatchRatio = tempoMatchRatio
        self.isBeatMatched = isBeatMatched
        self.transitionStyle = transitionStyle
        self.stylePreset = stylePreset
        self.bassSwap = bassSwap
        self.bassSwapFraction = bassSwapFraction
        self.filterSweep = filterSweep
        self.outgoingGainDb = outgoingGainDb
        self.incomingGainDb = incomingGainDb
        self.harmonicScore = harmonicScore
        self.harmonicCompatible = harmonicCompatible
        self.vocalClash = vocalClash
    }

    /// True when attenuation-only loudness leveling is active on either side.
    public var loudnessActive: Bool {
        abs(outgoingGainDb) >= 0.5 || abs(incomingGainDb) >= 0.5
    }

    /// Equal-power crossfade gains `(outgoingGain, incomingGain)` for normalized transition progress `t` in [0, 1].
    public static func equalPowerGains(progress t: Double) -> (outgoing: Float, incoming: Float) {
        let safeT = t.isFinite ? t : 0.0
        let clamped = min(1.0, max(0.0, safeT))
        let angle = clamped * (.pi / 2.0)
        return (Float(cos(angle)), Float(sin(angle)))
    }

    /// Resolves the live UI mixing status snapshot at normalized progress `t` in `0...1`.
    public func liveStatus(progress t: Double) -> AutomixLiveStatus {
        AutomixLiveStatus.resolveFade(
            progress: t,
            style: transitionStyle,
            preset: stylePreset,
            bassSwap: bassSwap,
            bassSwapFraction: bassSwapFraction,
            filterActive: filterSweep > 0.05,
            vocalClash: vocalClash,
            loudnessActive: loudnessActive,
            outgoingBpm: outgoingBpm,
            incomingBpm: incomingBpm,
            harmonicMatch: harmonicCompatible
        )
    }

    /// Converts this DSP plan into a lightweight `ReChordCore` summary for UI surfaces.
    public func upcomingSummary(outgoingSongId: String, incomingSong: Song) -> AutomixUpcomingSummary {
        AutomixUpcomingSummary(
            outgoingSongId: outgoingSongId,
            incomingSongId: incomingSong.videoId,
            incomingTitle: incomingSong.title,
            incomingArtist: incomingSong.artist,
            incomingArtworkURL: incomingSong.thumbnailURL,
            outgoingBpm: outgoingBpm,
            incomingBpm: incomingBpm,
            outgoingMixOutSeconds: outgoingMixOutSeconds,
            incomingMixInSeconds: incomingMixInSeconds,
            crossfadeDurationSeconds: crossfadeDurationSeconds,
            style: transitionStyle,
            preset: stylePreset,
            isBeatMatched: isBeatMatched,
            bassSwap: bassSwap,
            filterSweep: filterSweep > 0.05,
            loudnessGainOutDb: outgoingGainDb,
            loudnessGainInDb: incomingGainDb,
            harmonicScore: harmonicScore,
            harmonicCompatible: harmonicCompatible
        )
    }
}

public extension TrackAnalysisResult {
    /// Projects a `TrackAnalysisResult` into the pure `ReChordCore` model consumed by `SmartQueueOrderer`.
    var asSmartQueueAnalysis: SmartQueueTrackAnalysis {
        SmartQueueTrackAnalysis(
            bpm: bpm,
            key: key,
            keyConfidence: keyConfidence,
            energyStart: nil,
            energyEnd: nil,
            loudnessLufs: loudnessLufs
        )
    }
}

/// Computes beat-matched AutoMix transition plans from `TrackAnalysisResult` BPM/cue/key/loudness metadata
/// and wraps the native `SignalsmithStretch` C++17 `ReChordLoopMixHandle`.
public enum AutoMixPlanner {
    private static let maxTempoStretchDelta = 0.06 // +/- 6% pitch-preserving DJ window
    private static let maxLoudnessAttenuationDb = 6.0
    private static let defaultFilterSweep = 0.65

    /// Minimum tail duration required to re-anchor a late AutoMix fade cleanly (Android #140 parity).
    public static let minLateFadeSeconds: Double = 2.5
    /// Maximum bounded retry attempts when arming an AutoMix pair fails (Android #140 parity).
    public static let maxArmRetries: Int = 2
    /// Cooldown between bounded AutoMix arm retries in seconds.
    public static let armRetryCooldownSeconds: Double = 3.0
    /// Extra grace window while an incoming stream is still buffering at the fade point.
    public static let lateBufferGraceSeconds: Double = 3.0

    /// Returns true when a failed AutoMix pair may be armed again under bounded retries + cooldown.
    public static func canAttemptArm(attempts: Int, now: TimeInterval, retryAfter: TimeInterval) -> Bool {
        guard now.isFinite, retryAfter.isFinite else { return false }
        return attempts < maxArmRetries && now >= retryAfter
    }

    /// Determines whether an in-flight dual-deck AutoMix arming operation has timed out, granting a bounded grace
    /// period while buffering before the fade point when enough track tail remains (pure Android #140 parity contract).
    public static func shouldTimeoutArming(
        now: TimeInterval,
        armDeadline: TimeInterval,
        atFadePoint: Bool,
        fadePointReachedAt: TimeInterval,
        isBuffering: Bool,
        outgoingRemaining: Double
    ) -> Bool {
        guard now.isFinite, armDeadline.isFinite, outgoingRemaining.isFinite else { return true }
        if now <= armDeadline { return false }
        if !isBuffering { return true }
        if !atFadePoint { return false }
        if outgoingRemaining <= minLateFadeSeconds { return true }
        let graceStart = (fadePointReachedAt.isFinite && fadePointReachedAt > 0) ? fadePointReachedAt : armDeadline
        return now > graceStart + lateBufferGraceSeconds
    }

    /// Resolves the effective AutoMix fade window for the current playhead and track duration.
    /// If playback has moved past the originally planned window (due to seeking, late analysis, or
    /// duration refinement) while at least `minLateFadeSeconds` remains before track end, re-anchors
    /// the blend smoothly into the remaining tail instead of skipping AutoMix silently.
    public static func resolveEffectiveSmartWindow(
        currentTime: Double,
        duration: Double,
        plannedStart: Double,
        plannedEnd: Double,
        plannedFade: Double
    ) -> SmartAutomixWindow? {
        guard currentTime.isFinite, duration.isFinite,
              plannedStart.isFinite, plannedEnd.isFinite, plannedFade.isFinite,
              duration > 0, plannedFade > 0 else {
            return nil
        }
        let safeCurrent = max(0, currentTime)
        let clampedEnd = min(max(plannedEnd, 0), duration)
        let keepThreshold = min(minLateFadeSeconds, plannedFade)
        if clampedEnd - safeCurrent >= keepThreshold {
            let clampedStart = min(max(plannedStart, 0), clampedEnd)
            return SmartAutomixWindow(
                startSeconds: clampedStart,
                endSeconds: clampedEnd,
                fadeSeconds: plannedFade,
                reanchored: false
            )
        }
        let remainingToDuration = duration - safeCurrent
        guard remainingToDuration >= minLateFadeSeconds else { return nil }
        let effectiveFade = min(plannedFade, remainingToDuration)
        let effectiveStart = max(safeCurrent, duration - effectiveFade)
        return SmartAutomixWindow(
            startSeconds: effectiveStart,
            endSeconds: duration,
            fadeSeconds: effectiveFade,
            reanchored: true
        )
    }

    /// Computes attenuation-only loudness leveling (`outgoingGainDb`, `incomingGainDb`) in `[-6.0, 0.0]` dB.
    /// Only the louder side is attenuated so CoreAudio / AVAudioEngine never clips or boosts noise.
    public static func computeTransitionLoudnessMatchDb(
        outgoing: TrackAnalysisResult?,
        incoming: TrackAnalysisResult?
    ) -> (outgoingDb: Double, incomingDb: Double) {
        guard let out = outgoing, let inc = incoming,
              out.loudnessLufs.isFinite, inc.loudnessLufs.isFinite,
              out.loudnessLufs > -60, out.loudnessLufs < 0,
              inc.loudnessLufs > -60, inc.loudnessLufs < 0 else {
            return (0.0, 0.0)
        }
        let diffDb = out.loudnessLufs - inc.loudnessLufs
        guard diffDb.isFinite, abs(diffDb) >= 0.5 else { return (0.0, 0.0) }
        if diffDb > 0.0 {
            return (-min(diffDb, maxLoudnessAttenuationDb), 0.0)
        } else {
            return (0.0, -min(-diffDb, maxLoudnessAttenuationDb))
        }
    }

    public static func planTransition(
        outgoing: TrackAnalysisResult?,
        incoming: TrackAnalysisResult?,
        outgoingDurationSeconds: Double,
        defaultCrossfadeSeconds: Double = 6.0,
        options: AutomixOptions = AutomixOptions()
    ) -> AutoMixPlan {
        let safeDuration = (outgoingDurationSeconds.isFinite && outgoingDurationSeconds > 0) ? outgoingDurationSeconds : 0.0
        let safeDefaultCrossfade = defaultCrossfadeSeconds.isFinite ? defaultCrossfadeSeconds : 6.0
        let fallbackCrossfade = max(2.0, min(12.0, safeDefaultCrossfade))

        let trustedOutKey = (outgoing?.keyConfidence ?? 0) >= 0.25 ? (outgoing?.key ?? "") : ""
        let trustedInKey = (incoming?.keyConfidence ?? 0) >= 0.25 ? (incoming?.key ?? "") : ""
        let harmonicScore = SmartQueueOrderer.harmonicCompatibilityScore(trustedOutKey, trustedInKey)
        let bothKeysTrusted = SmartQueueOrderer.isValidMusicalKey(trustedOutKey)
            && SmartQueueOrderer.isValidMusicalKey(trustedInKey)
        let harmonicCompatible = bothKeysTrusted && SmartQueueOrderer.areHarmonicallyCompatible(trustedOutKey, trustedInKey)
        let keyClash = options.harmonicAwareEnabled && bothKeysTrusted && !harmonicCompatible

        let vocalClash: Double = {
            guard let out = outgoing, let inc = incoming,
                  out.vocalProbability.isFinite, inc.vocalProbability.isFinite else { return 0.0 }
            return min(max(min(out.vocalProbability, inc.vocalProbability), 0.0), 1.0)
        }()

        let (loudOutDb, loudInDb) = options.loudnessMatchEnabled
            ? computeTransitionLoudnessMatchDb(outgoing: outgoing, incoming: incoming)
            : (0.0, 0.0)

        guard let out = outgoing, let inc = incoming,
              out.bpm.isFinite, inc.bpm.isFinite,
              out.beatConfidence.isFinite, inc.beatConfidence.isFinite,
              out.bpm > 40, out.bpm < 300,
              inc.bpm > 40, inc.bpm < 300,
              out.beatConfidence > 0.2, inc.beatConfidence > 0.2 else {
            let safeOutBpm = (outgoing?.bpm.isFinite == true && (outgoing?.bpm ?? 0) > 0) ? (outgoing?.bpm ?? 0) : 0
            let safeIncBpm = (incoming?.bpm.isFinite == true && (incoming?.bpm ?? 0) > 0) ? (incoming?.bpm ?? 0) : 0
            let effectiveFallback = keyClash ? min(fallbackCrossfade, 4.0) : fallbackCrossfade
            let base = AutoMixPlan(
                outgoingBpm: safeOutBpm,
                incomingBpm: safeIncBpm,
                outgoingMixOutSeconds: max(0, safeDuration - effectiveFallback),
                incomingMixInSeconds: 0,
                crossfadeDurationSeconds: effectiveFallback,
                tempoMatchRatio: 1.0,
                isBeatMatched: false,
                transitionStyle: .equalPowerFade,
                stylePreset: options.preset,
                bassSwap: false,
                bassSwapFraction: 0.5,
                filterSweep: 0.0,
                outgoingGainDb: loudOutDb,
                incomingGainDb: loudInDb,
                harmonicScore: harmonicScore,
                harmonicCompatible: harmonicCompatible,
                vocalClash: vocalClash
            )
            return applyPreset(base, options: options, safeDuration: safeDuration, keyClash: keyClash)
        }

        // Handle half-time / double-time BPM equivalents (e.g. 70 BPM vs 140 BPM)
        let effectiveIncomingBpm = SmartQueueOrderer.alignTempoOctave(outgoingBpm: out.bpm, incomingBpm: inc.bpm)
        let rawRatio = out.bpm / effectiveIncomingBpm
        let canBeatMatch = rawRatio.isFinite && abs(rawRatio - 1.0) <= maxTempoStretchDelta && !keyClash
        let ratio = canBeatMatch ? rawRatio : 1.0

        // 16-beat (4-bar) musical transition window clamped to [4s, 12s]; shorten cleanly on key clash
        let beatSeconds = 60.0 / out.bpm
        var musicalCrossfade = min(12.0, max(4.0, beatSeconds * 16.0))
        if keyClash {
            musicalCrossfade = min(musicalCrossfade, 4.0)
        }

        let crossfade = canBeatMatch ? musicalCrossfade : (keyClash ? min(fallbackCrossfade, 4.0) : fallbackCrossfade)
        let mixOut = (out.mixOutTime.isFinite && out.mixOutTime > 0)
            ? min(max(0, safeDuration - 1.5), out.mixOutTime)
            : max(0, safeDuration - crossfade)
        let mixIn = (inc.mixInTime.isFinite && inc.mixInTime > 0) ? inc.mixInTime : 0.0

        let rawStyle: AutomixTransitionStyle
        if canBeatMatch {
            rawStyle = .djBlend
        } else if keyClash {
            rawStyle = .equalPowerFade
        } else {
            rawStyle = .djFilter
        }

        let base = AutoMixPlan(
            outgoingBpm: out.bpm,
            incomingBpm: effectiveIncomingBpm,
            outgoingMixOutSeconds: max(0, mixOut),
            incomingMixInSeconds: mixIn,
            crossfadeDurationSeconds: crossfade,
            tempoMatchRatio: ratio,
            isBeatMatched: canBeatMatch,
            transitionStyle: rawStyle,
            stylePreset: options.preset,
            bassSwap: canBeatMatch,
            bassSwapFraction: 0.5,
            filterSweep: rawStyle == .djFilter ? defaultFilterSweep : 0.0,
            outgoingGainDb: loudOutDb,
            incomingGainDb: loudInDb,
            harmonicScore: harmonicScore,
            harmonicCompatible: harmonicCompatible,
            vocalClash: vocalClash
        )
        return applyPreset(base, options: options, safeDuration: safeDuration, keyClash: keyClash)
    }

    private static func applyPreset(
        _ plan: AutoMixPlan,
        options: AutomixOptions,
        safeDuration: Double,
        keyClash: Bool
    ) -> AutoMixPlan {
        switch options.preset {
        case .auto:
            return plan
        case .fade:
            return AutoMixPlan(
                outgoingBpm: plan.outgoingBpm,
                incomingBpm: plan.incomingBpm,
                outgoingMixOutSeconds: plan.outgoingMixOutSeconds,
                incomingMixInSeconds: plan.incomingMixInSeconds,
                crossfadeDurationSeconds: plan.crossfadeDurationSeconds,
                tempoMatchRatio: 1.0,
                isBeatMatched: false,
                transitionStyle: .equalPowerFade,
                stylePreset: .fade,
                bassSwap: false,
                bassSwapFraction: 0.5,
                filterSweep: 0.0,
                outgoingGainDb: plan.outgoingGainDb,
                incomingGainDb: plan.incomingGainDb,
                harmonicScore: plan.harmonicScore,
                harmonicCompatible: plan.harmonicCompatible,
                vocalClash: plan.vocalClash
            )
        case .rise:
            return AutoMixPlan(
                outgoingBpm: plan.outgoingBpm,
                incomingBpm: plan.incomingBpm,
                outgoingMixOutSeconds: plan.outgoingMixOutSeconds,
                incomingMixInSeconds: plan.incomingMixInSeconds,
                crossfadeDurationSeconds: plan.crossfadeDurationSeconds,
                tempoMatchRatio: plan.tempoMatchRatio,
                isBeatMatched: plan.isBeatMatched,
                transitionStyle: .djFilter,
                stylePreset: .rise,
                bassSwap: false,
                bassSwapFraction: 0.5,
                filterSweep: defaultFilterSweep,
                outgoingGainDb: plan.outgoingGainDb,
                incomingGainDb: plan.incomingGainDb,
                harmonicScore: plan.harmonicScore,
                harmonicCompatible: plan.harmonicCompatible,
                vocalClash: plan.vocalClash
            )
        case .smooth:
            let longerCrossfade = keyClash
                ? min(plan.crossfadeDurationSeconds, 4.0)
                : min(12.0, max(plan.crossfadeDurationSeconds, 8.0))
            let adjustedMixOut = safeDuration > 0
                ? max(0, min(plan.outgoingMixOutSeconds, safeDuration - longerCrossfade))
                : plan.outgoingMixOutSeconds
            return AutoMixPlan(
                outgoingBpm: plan.outgoingBpm,
                incomingBpm: plan.incomingBpm,
                outgoingMixOutSeconds: adjustedMixOut,
                incomingMixInSeconds: plan.incomingMixInSeconds,
                crossfadeDurationSeconds: longerCrossfade,
                tempoMatchRatio: plan.tempoMatchRatio,
                isBeatMatched: plan.isBeatMatched,
                transitionStyle: plan.transitionStyle,
                stylePreset: .smooth,
                bassSwap: plan.bassSwap,
                bassSwapFraction: min(max(plan.bassSwapFraction, 0.45), 0.65),
                filterSweep: plan.transitionStyle == .djFilter ? defaultFilterSweep * 0.65 : 0.0,
                outgoingGainDb: plan.outgoingGainDb,
                incomingGainDb: plan.incomingGainDb,
                harmonicScore: plan.harmonicScore,
                harmonicCompatible: plan.harmonicCompatible,
                vocalClash: plan.vocalClash
            )
        case .clubBlend:
            return AutoMixPlan(
                outgoingBpm: plan.outgoingBpm,
                incomingBpm: plan.incomingBpm,
                outgoingMixOutSeconds: plan.outgoingMixOutSeconds,
                incomingMixInSeconds: plan.incomingMixInSeconds,
                crossfadeDurationSeconds: plan.crossfadeDurationSeconds,
                tempoMatchRatio: plan.tempoMatchRatio,
                isBeatMatched: plan.isBeatMatched,
                transitionStyle: plan.isBeatMatched ? .djBlend : plan.transitionStyle,
                stylePreset: .clubBlend,
                bassSwap: plan.isBeatMatched || plan.transitionStyle == .djBlend,
                bassSwapFraction: 0.5,
                filterSweep: plan.isBeatMatched ? 0.0 : plan.filterSweep,
                outgoingGainDb: plan.outgoingGainDb,
                incomingGainDb: plan.incomingGainDb,
                harmonicScore: plan.harmonicScore,
                harmonicCompatible: plan.harmonicCompatible,
                vocalClash: plan.vocalClash
            )
        }
    }
}

/// Swift 6 RAII wrapper around `ReChordLoopMixHandle` (`SignalsmithStretch` C++17 renderer).
/// Single-threaded renderer ownership (call from one render/decode context at a time).
public final class LoopMixRendererBridge: @unchecked Sendable {
    public let sampleRate: Int
    private var handle: OpaquePointer?

    public init?(sampleRate: Int) {
        guard (8_000...384_000).contains(sampleRate),
              let rate32 = Int32(exactly: sampleRate),
              let created = rechord_loopmix_create(rate32) else {
            return nil
        }
        self.sampleRate = sampleRate
        self.handle = created
    }

    deinit {
        if let handle {
            rechord_loopmix_destroy(handle)
        }
    }

    public func prepare() {
        guard let handle else { return }
        withExtendedLifetime(self) {
            rechord_loopmix_prepare(handle)
        }
    }

    public var firstFrame: Int64 {
        guard let handle else { return 0 }
        return withExtendedLifetime(self) {
            rechord_loopmix_first_frame(handle)
        }
    }

    public func render(frame: Int64, into interleavedStereo: inout [Float], frameCount: Int) {
        guard let handle,
              frameCount > 0,
              let count32 = Int32(exactly: frameCount),
              interleavedStereo.count / 2 >= frameCount else { return }
        withExtendedLifetime(self) {
            interleavedStereo.withUnsafeMutableBufferPointer { ptr in
                guard let base = ptr.baseAddress else { return }
                rechord_loopmix_render(handle, frame, base, count32)
            }
        }
    }
}
