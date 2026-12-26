// ReChordCore — Automix transition presets, options, and live status models (Android v1.32.4 parity).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation

/// User-selectable AutoMix transition character, matching ReChord Android `AutomixStylePreset`.
public enum AutomixStylePreset: String, Codable, Sendable, CaseIterable, Identifiable, Hashable {
    /// Adapts per track pair using beat confidence, tempo, and musical key.
    case auto = "AUTO"
    /// Longer, gentle equal-power blend with a soft bass handoff.
    case smooth = "SMOOTH"
    /// Rising filter sweep into the incoming track's entry.
    case rise = "RISE"
    /// Tight beat-locked DJ blend with a punchy bass swap and loop-mix support.
    case clubBlend = "CLUB_BLEND"
    /// Low-CPU equal-power crossfade without time-stretching.
    case fade = "FADE"

    public var id: String { rawValue }

    /// Whether this preset permits time-stretched loop mixing.
    public var allowsLoopMix: Bool {
        self != .fade && self != .rise
    }

    public var titleLocalizationKey: String {
        switch self {
        case .auto: return "automix_style_auto"
        case .smooth: return "automix_style_smooth"
        case .rise: return "automix_style_rise"
        case .clubBlend: return "automix_style_club_blend"
        case .fade: return "automix_style_fade"
        }
    }

    public var subtitleLocalizationKey: String {
        switch self {
        case .auto: return "automix_style_auto_subtitle"
        case .smooth: return "automix_style_smooth_subtitle"
        case .rise: return "automix_style_rise_subtitle"
        case .clubBlend: return "automix_style_club_blend_subtitle"
        case .fade: return "automix_style_fade_subtitle"
        }
    }

    public var fallbackTitle: String {
        switch self {
        case .auto: return "Auto"
        case .smooth: return "Smooth"
        case .rise: return "Rise"
        case .clubBlend: return "Club Blend"
        case .fade: return "Fade (Low CPU)"
        }
    }

    public var fallbackSubtitle: String {
        switch self {
        case .auto: return "Adapts each transition using tempo, beats, and musical key"
        case .smooth: return "Longer, gentle blend with a soft bass handoff"
        case .rise: return "Rising filter sweep that builds into the next song"
        case .clubBlend: return "Tight beat-locked mix with a punchy bass swap"
        case .fade: return "Clean equal-power fade without time-stretching"
        }
    }
}

/// Analysis thread/power profile for AutoMix, matching Android `AutomixPerformanceMode`.
public enum AutomixPerformanceMode: String, Codable, Sendable, CaseIterable, Identifiable, Hashable {
    case efficient = "EFFICIENT"
    case balanced = "BALANCED"
    case performance = "PERFORMANCE"

    public var id: String { rawValue }

    public var inferenceThreads: Int {
        switch self {
        case .efficient: return 1
        case .balanced: return 2
        case .performance: return 4
        }
    }

    /// Whether background AutoMix analysis should yield to playback rather than compete with it.
    public var yieldsToPlayback: Bool { self == .efficient }

    public var titleLocalizationKey: String {
        switch self {
        case .efficient: return "automix_mode_efficient"
        case .balanced: return "automix_mode_balanced"
        case .performance: return "automix_mode_performance"
        }
    }

    public var subtitleLocalizationKey: String {
        switch self {
        case .efficient: return "automix_mode_efficient_subtitle"
        case .balanced: return "automix_mode_balanced_subtitle"
        case .performance: return "automix_mode_performance_subtitle"
        }
    }

    public var previewLabelKey: String {
        switch self {
        case .efficient: return "automix_preview_perf_efficient"
        case .balanced: return "automix_preview_perf_balanced"
        case .performance: return "automix_preview_perf_performance"
        }
    }

    public var fallbackPreviewLabel: String {
        switch self {
        case .efficient: return "1T · Beat only"
        case .balanced: return "Beat + Vocal"
        case .performance: return "Full · Priority"
        }
    }

    public var fallbackTitle: String {
        switch self {
        case .efficient: return "Efficient"
        case .balanced: return "Balanced"
        case .performance: return "Performance"
        }
    }

    public var fallbackSubtitle: String {
        switch self {
        case .efficient: return "Gentler on battery and thermals; may take longer to arm"
        case .balanced: return "Fast analysis with modest battery use"
        case .performance: return "Fastest analysis; higher CPU and battery draw"
        }
    }

    public static func fromStored(_ raw: String?) -> AutomixPerformanceMode? {
        guard let token = raw?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
              !token.isEmpty else {
            return nil
        }
        return AutomixPerformanceMode(rawValue: token)
    }
}

/// User-configurable AutoMix options passed into the transition planner.
public struct AutomixOptions: Sendable, Equatable {
    public let preset: AutomixStylePreset
    public let loudnessMatchEnabled: Bool
    public let harmonicAwareEnabled: Bool

    public init(
        preset: AutomixStylePreset = .auto,
        loudnessMatchEnabled: Bool = true,
        harmonicAwareEnabled: Bool = true
    ) {
        self.preset = preset
        self.loudnessMatchEnabled = loudnessMatchEnabled
        self.harmonicAwareEnabled = harmonicAwareEnabled
    }
}

/// Transition rendering style chosen by the AutoMix planner.
public enum AutomixTransitionStyle: String, Codable, Sendable, Equatable {
    case djBlend = "DJ_BLEND"
    case djFilter = "DJ_FILTER"
    case equalPowerFade = "EQUAL_POWER_FADE"

    public var localizationKey: String {
        switch self {
        case .djBlend: return "automix_transition_dj_blend"
        case .djFilter: return "automix_transition_dj_filter"
        case .equalPowerFade: return "automix_transition_equal_power_fade"
        }
    }

    public var fallbackTitle: String {
        switch self {
        case .djBlend: return "Beatmatch Blend"
        case .djFilter: return "Filter Sweep"
        case .equalPowerFade: return "Equal-Power Fade"
        }
    }
}

/// Distinct live phases AutoMix moves through during an audible transition.
public enum AutomixLivePhase: String, Codable, Sendable, Equatable {
    case loopingBeat = "LOOPING_BEAT"
    case rampingTempo = "RAMPING_TEMPO"
    case beatmatching = "BEATMATCHING"
    case filterSweep = "FILTER_SWEEP"
    case swappingBass = "SWAPPING_BASS"
    case clearingVocals = "CLEARING_VOCALS"
    case levelingVolume = "LEVELING_VOLUME"
    case blending = "BLENDING"
    case handingOver = "HANDING_OVER"

    public var localizationKey: String {
        switch self {
        case .loopingBeat: return "automix_phase_looping_beat"
        case .rampingTempo: return "automix_phase_ramping_tempo"
        case .beatmatching: return "automix_phase_beatmatching"
        case .filterSweep: return "automix_phase_filter_sweep"
        case .swappingBass: return "automix_phase_swapping_bass"
        case .clearingVocals: return "automix_phase_clearing_vocals"
        case .levelingVolume: return "automix_phase_leveling_volume"
        case .blending: return "automix_phase_blending"
        case .handingOver: return "automix_phase_handing_over"
        }
    }

    public var fallbackLabel: String {
        switch self {
        case .loopingBeat: return "Looping beat"
        case .rampingTempo: return "Ramping tempo"
        case .beatmatching: return "Beatmatching"
        case .filterSweep: return "Filter sweep"
        case .swappingBass: return "Swapping bass"
        case .clearingVocals: return "Clearing vocals"
        case .levelingVolume: return "Leveling volume"
        case .blending: return "Blending smoothly"
        case .handingOver: return "Handing over"
        }
    }
}

/// Lightweight, immutable snapshot of what AutoMix is actively doing right now.
public struct AutomixLiveStatus: Sendable, Equatable {
    public let phase: AutomixLivePhase
    public let outgoingBpm: Int
    public let incomingBpm: Int
    public let beatmatched: Bool
    public let bassSwapActive: Bool
    public let filterActive: Bool
    public let loudnessActive: Bool
    public let harmonicMatch: Bool
    public let progress: Double

    public init(
        phase: AutomixLivePhase,
        outgoingBpm: Int = 0,
        incomingBpm: Int = 0,
        beatmatched: Bool = false,
        bassSwapActive: Bool = false,
        filterActive: Bool = false,
        loudnessActive: Bool = false,
        harmonicMatch: Bool = false,
        progress: Double = 0
    ) {
        self.phase = phase
        self.outgoingBpm = outgoingBpm
        self.incomingBpm = incomingBpm
        self.beatmatched = beatmatched
        self.bassSwapActive = bassSwapActive
        self.filterActive = filterActive
        self.loudnessActive = loudnessActive
        self.harmonicMatch = harmonicMatch
        self.progress = Self.clampFinite(progress, min: 0, max: 1, fallback: 0)
    }

    private static func clampFinite(_ value: Double, min lo: Double, max hi: Double, fallback: Double) -> Double {
        guard value.isFinite else { return fallback }
        return min(max(value, lo), hi)
    }

    /// True when both BPMs are known and differ by at least 1 BPM.
    public var hasTempoRamp: Bool {
        outgoingBpm > 0 && incomingBpm > 0 && abs(outgoingBpm - incomingBpm) >= 1
    }

    /// Resolves the live status for a standard/DJ crossfade blend at normalized `progress` (`0...1`).
    public static func resolveFade(
        progress: Double,
        style: AutomixTransitionStyle,
        preset: AutomixStylePreset,
        bassSwap: Bool,
        bassSwapFraction: Double = 0.5,
        filterActive: Bool,
        vocalClash: Double,
        loudnessActive: Bool,
        outgoingBpm: Double,
        incomingBpm: Double,
        harmonicMatch: Bool
    ) -> AutomixLiveStatus {
        let p = clampFinite(progress, min: 0, max: 1, fallback: 0)
        let clampedSwap = clampFinite(bassSwapFraction, min: 0.15, max: 0.85, fallback: 0.5)
        let safeVocalClash = vocalClash.isFinite ? vocalClash : 0
        let inBassSwap = bassSwap && abs(p - clampedSwap) <= 0.14
        let beatmatched = style == .djBlend
        let phase: AutomixLivePhase
        if inBassSwap {
            phase = .swappingBass
        } else if p >= 0.72 {
            phase = .handingOver
        } else if safeVocalClash >= 0.35 && p >= 0.2 && p <= 0.72 {
            phase = .clearingVocals
        } else if style == .djFilter || preset == .rise {
            phase = .filterSweep
        } else if beatmatched {
            phase = .beatmatching
        } else if loudnessActive && p < 0.45 {
            phase = .levelingVolume
        } else {
            phase = .blending
        }
        let safeOutBpm = (outgoingBpm.isFinite && outgoingBpm > 0 && outgoingBpm < 10_000) ? Int(outgoingBpm.rounded()) : 0
        let safeInBpm = (incomingBpm.isFinite && incomingBpm > 0 && incomingBpm < 10_000) ? Int(incomingBpm.rounded()) : 0
        return AutomixLiveStatus(
            phase: phase,
            outgoingBpm: safeOutBpm,
            incomingBpm: safeInBpm,
            beatmatched: beatmatched,
            bassSwapActive: inBassSwap,
            filterActive: filterActive || phase == .filterSweep,
            loudnessActive: loudnessActive,
            harmonicMatch: harmonicMatch,
            progress: p
        )
    }

    /// Resolves the live status for a beat-locked LoopMix using its mix clock timestamps.
    public static func resolveLoop(
        mixSeconds: Double,
        rampStartSeconds: Double,
        swapSeconds: Double,
        exitStartSeconds: Double,
        releaseSeconds: Double,
        outgoingBpm: Double,
        incomingBpm: Double,
        harmonicMatch: Bool
    ) -> AutomixLiveStatus {
        let safeMix = mixSeconds.isFinite ? mixSeconds : 0
        let safeRampStart = rampStartSeconds.isFinite ? rampStartSeconds : 0
        let safeSwap = swapSeconds.isFinite ? swapSeconds : 0
        let safeExitStart = exitStartSeconds.isFinite ? exitStartSeconds : Double.greatestFiniteMagnitude
        let safeRelease = releaseSeconds.isFinite ? releaseSeconds : 0.001
        let swapWindow = clampFinite((safeRelease - safeRampStart) * 0.12, min: 0.6, max: 1.8, fallback: 0.6)
        let inBassSwap = abs(safeMix - safeSwap) <= swapWindow
        let phase: AutomixLivePhase
        if inBassSwap {
            phase = .swappingBass
        } else if safeMix >= safeExitStart {
            phase = .filterSweep
        } else if safeMix >= safeRampStart {
            phase = .rampingTempo
        } else {
            phase = .loopingBeat
        }
        let duration = max(safeRelease, 0.001)
        let safeOutBpm = (outgoingBpm.isFinite && outgoingBpm > 0 && outgoingBpm < 10_000) ? Int(outgoingBpm.rounded()) : 0
        let safeInBpm = (incomingBpm.isFinite && incomingBpm > 0 && incomingBpm < 10_000) ? Int(incomingBpm.rounded()) : 0
        return AutomixLiveStatus(
            phase: phase,
            outgoingBpm: safeOutBpm,
            incomingBpm: safeInBpm,
            beatmatched: true,
            bassSwapActive: inBassSwap,
            filterActive: phase == .filterSweep,
            loudnessActive: false,
            harmonicMatch: harmonicMatch,
            progress: clampFinite(safeMix / duration, min: 0, max: 1, fallback: 0)
        )
    }
}

/// Planned upcoming AutoMix summary published for Now Playing live markers & Mix Overview sheet.
public struct AutomixUpcomingSummary: Sendable, Equatable {
    public let outgoingSongId: String
    public let incomingSongId: String
    public let incomingTitle: String
    public let incomingArtist: String
    public let incomingArtworkURL: URL?
    public let outgoingBpm: Double
    public let incomingBpm: Double
    public let outgoingMixOutSeconds: Double
    public let incomingMixInSeconds: Double
    public let crossfadeDurationSeconds: Double
    public let style: AutomixTransitionStyle
    public let preset: AutomixStylePreset
    public let isBeatMatched: Bool
    public let bassSwap: Bool
    public let filterSweep: Bool
    public let loudnessGainOutDb: Double
    public let loudnessGainInDb: Double
    public let harmonicScore: Double
    public let harmonicCompatible: Bool

    public init(
        outgoingSongId: String,
        incomingSongId: String,
        incomingTitle: String,
        incomingArtist: String,
        incomingArtworkURL: URL? = nil,
        outgoingBpm: Double,
        incomingBpm: Double,
        outgoingMixOutSeconds: Double,
        incomingMixInSeconds: Double,
        crossfadeDurationSeconds: Double,
        style: AutomixTransitionStyle,
        preset: AutomixStylePreset,
        isBeatMatched: Bool,
        bassSwap: Bool,
        filterSweep: Bool,
        loudnessGainOutDb: Double = 0,
        loudnessGainInDb: Double = 0,
        harmonicScore: Double = 0.5,
        harmonicCompatible: Bool = false
    ) {
        self.outgoingSongId = outgoingSongId
        self.incomingSongId = incomingSongId
        self.incomingTitle = incomingTitle
        self.incomingArtist = incomingArtist
        self.incomingArtworkURL = incomingArtworkURL
        self.outgoingBpm = outgoingBpm
        self.incomingBpm = incomingBpm
        self.outgoingMixOutSeconds = outgoingMixOutSeconds
        self.incomingMixInSeconds = incomingMixInSeconds
        self.crossfadeDurationSeconds = crossfadeDurationSeconds
        self.style = style
        self.preset = preset
        self.isBeatMatched = isBeatMatched
        self.bassSwap = bassSwap
        self.filterSweep = filterSweep
        self.loudnessGainOutDb = loudnessGainOutDb
        self.loudnessGainInDb = loudnessGainInDb
        self.harmonicScore = harmonicScore
        self.harmonicCompatible = harmonicCompatible
    }

    public var loudnessActive: Bool {
        abs(loudnessGainOutDb) >= 0.5 || abs(loudnessGainInDb) >= 0.5
    }
}

/// Effective AutoMix transition window after guarding against late-arriving plans, seeks, or
/// duration updates past the originally planned mix-out cue (Android #140 `SmartArmWindow` parity).
public struct SmartAutomixWindow: Sendable, Equatable {
    public let startSeconds: Double
    public let endSeconds: Double
    public let fadeSeconds: Double
    public let reanchored: Bool

    public init(
        startSeconds: Double,
        endSeconds: Double,
        fadeSeconds: Double,
        reanchored: Bool = false
    ) {
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
        self.fadeSeconds = fadeSeconds
        self.reanchored = reanchored
    }
}
