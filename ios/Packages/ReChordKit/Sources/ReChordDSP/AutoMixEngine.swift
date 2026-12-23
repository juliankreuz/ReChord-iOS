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

    public init(
        outgoingBpm: Double,
        incomingBpm: Double,
        outgoingMixOutSeconds: Double,
        incomingMixInSeconds: Double,
        crossfadeDurationSeconds: Double,
        tempoMatchRatio: Double,
        isBeatMatched: Bool
    ) {
        self.outgoingBpm = outgoingBpm
        self.incomingBpm = incomingBpm
        self.outgoingMixOutSeconds = outgoingMixOutSeconds
        self.incomingMixInSeconds = incomingMixInSeconds
        self.crossfadeDurationSeconds = crossfadeDurationSeconds
        self.tempoMatchRatio = tempoMatchRatio
        self.isBeatMatched = isBeatMatched
    }

    /// Equal-power crossfade gains `(outgoingGain, incomingGain)` for normalized transition progress `t` in [0, 1].
    public static func equalPowerGains(progress t: Double) -> (outgoing: Float, incoming: Float) {
        let safeT = t.isFinite ? t : 0.0
        let clamped = min(1.0, max(0.0, safeT))
        let angle = clamped * (.pi / 2.0)
        return (Float(cos(angle)), Float(sin(angle)))
    }
}

/// Computes beat-matched AutoMix transition plans from `TrackAnalysisResult` BPM/cue metadata
/// and wraps the native `SignalsmithStretch` C++17 `ReChordLoopMixHandle`.
public enum AutoMixPlanner {
    private static let maxTempoStretchDelta = 0.06 // +/- 6% pitch-preserving DJ window

    public static func planTransition(
        outgoing: TrackAnalysisResult?,
        incoming: TrackAnalysisResult?,
        outgoingDurationSeconds: Double,
        defaultCrossfadeSeconds: Double = 6.0
    ) -> AutoMixPlan {
        let safeDuration = (outgoingDurationSeconds.isFinite && outgoingDurationSeconds > 0) ? outgoingDurationSeconds : 0.0
        let safeDefaultCrossfade = defaultCrossfadeSeconds.isFinite ? defaultCrossfadeSeconds : 6.0
        let fallbackCrossfade = max(2.0, min(12.0, safeDefaultCrossfade))

        guard let out = outgoing, let inc = incoming,
              out.bpm.isFinite, inc.bpm.isFinite,
              out.beatConfidence.isFinite, inc.beatConfidence.isFinite,
              out.bpm > 40, out.bpm < 300,
              inc.bpm > 40, inc.bpm < 300,
              out.beatConfidence > 0.2, inc.beatConfidence > 0.2 else {
            let safeOutBpm = (outgoing?.bpm.isFinite == true && (outgoing?.bpm ?? 0) > 0) ? (outgoing?.bpm ?? 0) : 0
            let safeIncBpm = (incoming?.bpm.isFinite == true && (incoming?.bpm ?? 0) > 0) ? (incoming?.bpm ?? 0) : 0
            return AutoMixPlan(
                outgoingBpm: safeOutBpm,
                incomingBpm: safeIncBpm,
                outgoingMixOutSeconds: max(0, safeDuration - fallbackCrossfade),
                incomingMixInSeconds: 0,
                crossfadeDurationSeconds: fallbackCrossfade,
                tempoMatchRatio: 1.0,
                isBeatMatched: false
            )
        }

        // Handle half-time / double-time BPM equivalents (e.g. 70 BPM vs 140 BPM)
        var effectiveIncomingBpm = inc.bpm
        if effectiveIncomingBpm < out.bpm * 0.65 {
            effectiveIncomingBpm *= 2.0
        } else if effectiveIncomingBpm > out.bpm * 1.55 {
            effectiveIncomingBpm *= 0.5
        }

        let rawRatio = out.bpm / effectiveIncomingBpm
        let canBeatMatch = rawRatio.isFinite && abs(rawRatio - 1.0) <= maxTempoStretchDelta
        let ratio = canBeatMatch ? rawRatio : 1.0

        // 16-beat (4-bar) musical transition window clamped to [4s, 12s]
        let beatSeconds = 60.0 / out.bpm
        let musicalCrossfade = min(12.0, max(4.0, beatSeconds * 16.0))

        let mixOut = (out.mixOutTime.isFinite && out.mixOutTime > 0)
            ? min(max(0, safeDuration - 1.5), out.mixOutTime)
            : max(0, safeDuration - musicalCrossfade)
        let mixIn = (inc.mixInTime.isFinite && inc.mixInTime > 0) ? inc.mixInTime : 0.0

        return AutoMixPlan(
            outgoingBpm: out.bpm,
            incomingBpm: effectiveIncomingBpm,
            outgoingMixOutSeconds: max(0, mixOut),
            incomingMixInSeconds: mixIn,
            crossfadeDurationSeconds: canBeatMatch ? musicalCrossfade : fallbackCrossfade,
            tempoMatchRatio: ratio,
            isBeatMatched: canBeatMatch
        )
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
