// ReChordCore — AutoMix visual transition state, MixViewPopup dual-deck models,
// Camelot wheel key badges, and preset crossfade envelope math (Android parity).
// Zero UI / AVFoundation / Combine dependencies.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation

// MARK: - Live Visual Transition State (All 5 Skins + MiniPlayer)

public enum AutomixVisualPhase: String, Codable, Sendable, Equatable {
    case armed
    case mixing
    case completed
    case cancelled
}

/// Synchronized visual transition state published by `ReChordPlayerEngine` during
/// an AutoMix blend and consumed by Default, Poster, Vinyl, Tape Deck, Speaker, and MiniPlayer.
public struct AutomixVisualState: Sendable, Equatable {
    public let generation: UInt64
    public let outgoingSong: Song
    public let incomingSong: Song
    public let phase: AutomixVisualPhase
    /// Normalized transition progress in `0...1`.
    public let progress: Double
    /// Normalized progress fraction where bass swap centers (`0.15...0.85`).
    public let swapFraction: Double
    public let stylePreset: AutomixStylePreset
    public let outgoingBpm: Double
    public let incomingBpm: Double
    public let outgoingKey: String
    public let incomingKey: String
    public let crossfadeDurationSeconds: Double

    public init(
        generation: UInt64,
        outgoingSong: Song,
        incomingSong: Song,
        phase: AutomixVisualPhase,
        progress: Double,
        swapFraction: Double = 0.5,
        stylePreset: AutomixStylePreset = .auto,
        outgoingBpm: Double = 0,
        incomingBpm: Double = 0,
        outgoingKey: String = "",
        incomingKey: String = "",
        crossfadeDurationSeconds: Double = 6.0
    ) {
        self.generation = generation
        self.outgoingSong = outgoingSong
        self.incomingSong = incomingSong
        self.phase = phase
        self.progress = progress.isFinite ? min(1.0, max(0.0, progress)) : 0.0
        self.swapFraction = swapFraction.isFinite ? min(0.85, max(0.15, swapFraction)) : 0.5
        self.stylePreset = stylePreset
        self.outgoingBpm = outgoingBpm.isFinite ? max(0, outgoingBpm) : 0
        self.incomingBpm = incomingBpm.isFinite ? max(0, incomingBpm) : 0
        self.outgoingKey = outgoingKey
        self.incomingKey = incomingKey
        self.crossfadeDurationSeconds = crossfadeDurationSeconds.isFinite ? max(0.5, crossfadeDurationSeconds) : 6.0
    }

    public var isMixActive: Bool {
        phase == .mixing
    }
}

// MARK: - Pure Envelope & Artwork Reveal Math (Android Parity)

public enum AutomixArtworkRevealMath: Sendable {
    /// Smoothstep artwork reveal curve matching Android `AutoMixArtworkTuning.revealProgress`.
    public static func easedReveal(progress: Double) -> Double {
        let t = progress.isFinite ? min(1.0, max(0.0, progress)) : 0.0
        return t * t * (3.0 - 2.0 * t)
    }

    /// Soft crossfade blur radius (in points) during the first 82% of incoming reveal,
    /// returning 0 when `reduceMotion` is enabled or reveal is complete.
    public static func incomingBlurRadius(eased: Double, reduceMotion: Bool, maxRadius: Double = 10.0) -> Double {
        guard !reduceMotion else { return 0.0 }
        let endProgress = 0.82
        let e = eased.isFinite ? min(1.0, max(0.0, eased)) : 0.0
        guard e > 0.0 && e < endProgress else { return 0.0 }
        let remaining = 1.0 - (e / endProgress)
        return maxRadius * remaining * remaining
    }

    /// Returns `(outgoingEnvelope, incomingEnvelope)` in `0...1` across `x` in `0...1`
    /// matching Android `AutomixSettingsVisuals.kt` `styleEnvelopePair`.
    public static func styleEnvelopePair(preset: AutomixStylePreset, x: Double) -> (outgoing: Double, incoming: Double) {
        let t = x.isFinite ? min(1.0, max(0.0, x)) : 0.0
        switch preset {
        case .auto:
            let u = min(1.0, max(0.0, (t - 0.22) / 0.56))
            let s = 0.5 - 0.5 * cos(u * .pi)
            return (1.0 - s, s)
        case .smooth:
            let u = min(1.0, max(0.0, (t - 0.12) / 0.76))
            let s = u * u * (3.0 - 2.0 * u)
            return (1.0 - s, s)
        case .rise:
            let uOut = min(1.0, max(0.0, (t - 0.30) / 0.44))
            let uIn = min(1.0, max(0.0, (t - 0.20) / 0.46))
            return (1.0 - pow(uOut, 2.1), pow(uIn, 0.55))
        case .clubBlend:
            let outEnv: Double
            if t < 0.22 {
                outEnv = 1.0
            } else if t < 0.47 {
                outEnv = 0.90
            } else if t < 0.53 {
                outEnv = 0.90 - ((t - 0.47) / 0.06) * 0.38
            } else if t < 0.80 {
                outEnv = 0.52 * (1.0 - (t - 0.53) / 0.27)
            } else {
                outEnv = 0.0
            }
            let inEnv: Double
            if t < 0.20 {
                inEnv = 0.0
            } else if t < 0.47 {
                inEnv = 0.52 * ((t - 0.20) / 0.27)
            } else if t < 0.53 {
                inEnv = 0.52 + ((t - 0.47) / 0.06) * 0.38
            } else if t < 0.78 {
                inEnv = 0.90
            } else {
                inEnv = 1.0
            }
            return (min(1.0, max(0.0, outEnv)), min(1.0, max(0.0, inEnv)))
        case .fade:
            let u = min(1.0, max(0.0, (t - 0.26) / 0.48))
            return (1.0 - u, u)
        }
    }

    /// Evaluates audio crossfade `(outgoingGain, incomingGain)` shaped by `AutomixStylePreset`.
    public static func audioCrossfadeGains(preset: AutomixStylePreset, progress: Double) -> (outgoing: Float, incoming: Float) {
        let p = progress.isFinite ? min(1.0, max(0.0, progress)) : 0.0
        switch preset {
        case .fade:
            let angle = p * (.pi / 2.0)
            return (Float(cos(angle)), Float(sin(angle)))
        case .smooth:
            let s = p * p * (3.0 - 2.0 * p)
            let angle = s * (.pi / 2.0)
            return (Float(cos(angle)), Float(sin(angle)))
        case .rise:
            let outG = pow(1.0 - p, 1.55)
            let inG = pow(p, 0.72)
            return (Float(min(1.0, max(0.0, outG))), Float(min(1.0, max(0.0, inG))))
        case .clubBlend:
            let (o, i) = styleEnvelopePair(preset: .clubBlend, x: 0.20 + p * 0.60)
            // Keep equal-power floor during central overlap
            let angle = p * (.pi / 2.0)
            let outBlend = 0.55 * o + 0.45 * cos(angle)
            let inBlend = 0.55 * i + 0.45 * sin(angle)
            return (Float(min(1.0, max(0.0, outBlend))), Float(min(1.0, max(0.0, inBlend))))
        case .auto:
            let s = 0.5 - 0.5 * cos(p * .pi)
            let angle = s * (.pi / 2.0)
            return (Float(cos(angle)), Float(sin(angle)))
        }
    }
}

// MARK: - Camelot Key Wheel (Android MixViewPopup.kt Parity)

public struct AutomixCamelotKey: Sendable, Equatable {
    public let code: String
    public let red: Double
    public let green: Double
    public let blue: Double

    public init(code: String, red: Double, green: Double, blue: Double) {
        self.code = code
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// Maps a musical key string (e.g. `"Am"`, `"C major"`, `"F#m"`, `"8A"`) to its Camelot code & pill color.
    public static func resolve(_ rawKey: String) -> AutomixCamelotKey? {
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let upper = trimmed.uppercased()

        // Direct Camelot notation (e.g. "8A", "12B")
        if let code = canonicalCamelotCode(upper) {
            return colorForCamelot(code)
        }

        // Standard pitch + mode parsing (e.g. "Am", "C minor", "F# major", "Bb")
        let normalized = upper
            .replacingOccurrences(of: "♯", with: "#")
            .replacingOccurrences(of: "♭", with: "B")
        let isMinor = normalized.contains("MIN") || (normalized.hasSuffix("M") && !normalized.hasSuffix("MAJ"))
        var root = normalized
            .replacingOccurrences(of: "MINOR", with: "")
            .replacingOccurrences(of: "MAJOR", with: "")
            .replacingOccurrences(of: "MIN", with: "")
            .replacingOccurrences(of: "MAJ", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if root.hasSuffix("M") {
            root.removeLast()
        }
        root = root.trimmingCharacters(in: .whitespacesAndNewlines)

        let majorToCamelot: [String: String] = [
            "B": "1B", "CB": "1B",
            "F#": "2B", "GB": "2B",
            "DB": "3B", "C#": "3B",
            "AB": "4B", "G#": "4B",
            "EB": "5B", "D#": "5B",
            "BB": "6B", "A#": "6B",
            "F": "7B",
            "C": "8B",
            "G": "9B",
            "D": "10B",
            "A": "11B",
            "E": "12B",
        ]
        let minorToCamelot: [String: String] = [
            "G#": "1A", "AB": "1A",
            "D#": "2A", "EB": "2A",
            "A#": "3A", "BB": "3A",
            "F": "4A",
            "C": "5A",
            "G": "6A",
            "D": "7A",
            "A": "8A",
            "E": "9A",
            "B": "10A",
            "F#": "11A", "GB": "11A",
            "C#": "12A", "DB": "12A",
        ]
        if let code = isMinor ? minorToCamelot[root] : majorToCamelot[root] {
            return colorForCamelot(code)
        }
        return nil
    }

    private static func canonicalCamelotCode(_ s: String) -> String? {
        guard s.count == 2 || s.count == 3,
              let mode = s.last, mode == "A" || mode == "B",
              let num = Int(s.dropLast()),
              (1...12).contains(num) else {
            return nil
        }
        return "\(num)\(mode)"
    }

    private static func colorForCamelot(_ code: String) -> AutomixCamelotKey {
        let num = Int(code.dropLast()) ?? 1
        // 12 evenly spaced pastel hues around the Camelot wheel matching Android MixViewPopup
        let palette: [(Double, Double, Double)] = [
            (0.42, 0.88, 0.78), // 1
            (0.46, 0.87, 0.62), // 2
            (0.64, 0.88, 0.50), // 3
            (0.86, 0.85, 0.45), // 4
            (0.95, 0.72, 0.44), // 5
            (0.95, 0.56, 0.48), // 6
            (0.94, 0.48, 0.66), // 7
            (0.84, 0.52, 0.88), // 8
            (0.65, 0.58, 0.94), // 9
            (0.48, 0.70, 0.96), // 10
            (0.42, 0.82, 0.94), // 11
            (0.40, 0.88, 0.86), // 12
        ]
        let rgb = palette[(num - 1) % palette.count]
        return AutomixCamelotKey(code: code, red: rgb.0, green: rgb.1, blue: rgb.2)
    }
}

// MARK: - Dual-Deck MixViewPopup Models (Android MixViewPopup.kt Parity)

public struct MixTransitionDeckModel: Sendable, Equatable {
    public let songId: String
    public let title: String
    public let artist: String
    public let artworkURL: URL?
    public let localURL: URL?
    public let bpm: Double
    public let key: String
    public let durationSeconds: Double
    public let analysing: Bool
    /// Normalized 3-band waveform peaks (`0...1`) across the deck viewport (lows, mids, highs).
    public let waveLow: [Float]
    public let waveMid: [Float]
    public let waveHigh: [Float]

    public init(
        songId: String,
        title: String,
        artist: String,
        artworkURL: URL? = nil,
        localURL: URL? = nil,
        bpm: Double = 0,
        key: String = "",
        durationSeconds: Double = 0,
        analysing: Bool = false,
        waveLow: [Float] = [],
        waveMid: [Float] = [],
        waveHigh: [Float] = []
    ) {
        self.songId = songId
        self.title = title
        self.artist = artist
        self.artworkURL = artworkURL
        self.localURL = localURL
        self.bpm = bpm
        self.key = key
        self.durationSeconds = durationSeconds
        self.analysing = analysing
        self.waveLow = waveLow
        self.waveMid = waveMid
        self.waveHigh = waveHigh
    }
}

public struct MixTransitionViewModel: Sendable, Equatable {
    public let outgoing: MixTransitionDeckModel
    public let incoming: MixTransitionDeckModel
    public let outStartSeconds: Double
    public let outEndSeconds: Double
    public let inStartSeconds: Double
    public let inEndSeconds: Double
    public let beats: Int
    public let beatMarks: [Float]
    public let fadeOut: [Float]
    public let fadeIn: [Float]
    public let bassSwapFraction: Double
    public let stylePreset: AutomixStylePreset
    public let harmonicCompatible: Bool

    public init(
        outgoing: MixTransitionDeckModel,
        incoming: MixTransitionDeckModel,
        outStartSeconds: Double,
        outEndSeconds: Double,
        inStartSeconds: Double,
        inEndSeconds: Double,
        beats: Int,
        beatMarks: [Float],
        fadeOut: [Float],
        fadeIn: [Float],
        bassSwapFraction: Double = -1,
        stylePreset: AutomixStylePreset = .auto,
        harmonicCompatible: Bool = false
    ) {
        self.outgoing = outgoing
        self.incoming = incoming
        self.outStartSeconds = outStartSeconds
        self.outEndSeconds = outEndSeconds
        self.inStartSeconds = inStartSeconds
        self.inEndSeconds = inEndSeconds
        self.beats = beats
        self.beatMarks = beatMarks
        self.fadeOut = fadeOut
        self.fadeIn = fadeIn
        self.bassSwapFraction = bassSwapFraction
        self.stylePreset = stylePreset
        self.harmonicCompatible = harmonicCompatible
    }

    /// Synthesizes deterministic, musically shaped 3-band waveform peaks for a track ID & BPM
    /// when raw PCM peaks are not yet decoded (e.g. online streams or pre-analysis preview).
    public static func synthesizeBands(
        seed: String,
        bpm: Double,
        columnCount: Int = 72
    ) -> (low: [Float], mid: [Float], high: [Float]) {
        let count = max(16, min(128, columnCount))
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in seed.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        var low = [Float](repeating: 0, count: count)
        var mid = [Float](repeating: 0, count: count)
        var high = [Float](repeating: 0, count: count)
        let beatPeriod = bpm > 40 ? max(4.0, min(14.0, 960.0 / bpm)) : 8.0
        for i in 0..<count {
            hash ^= hash >> 12
            hash ^= hash << 25
            hash ^= hash >> 27
            let r1 = Float((hash &* 2_685_821_657_736_338_717) >> 40) / Float(1 << 24)
            let r2 = Float(((hash >> 7) &* 2_685_821_657_736_338_717) >> 40) / Float(1 << 24)
            let r3 = Float(((hash >> 13) &* 2_685_821_657_736_338_717) >> 40) / Float(1 << 24)
            let beatPulse = Float(0.55 + 0.45 * abs(sin(Double(i) * .pi / beatPeriod)))
            let l = min(0.98, max(0.18, (0.42 + 0.54 * r1) * beatPulse))
            let m = min(l * 0.88, max(0.12, (0.28 + 0.46 * r2) * (0.7 + 0.3 * beatPulse)))
            let h = min(m * 0.78, max(0.06, 0.16 + 0.34 * r3))
            low[i] = l
            mid[i] = m
            high[i] = h
        }
        return (low, mid, high)
    }

    /// Builds a complete dual-deck `MixTransitionViewModel` from the current track, incoming track,
    /// planned transition metrics, and optional analysis metadata.
    public static func build(
        outgoingSong: Song,
        incomingSong: Song,
        outgoingDurationSeconds: Double,
        incomingDurationSeconds: Double,
        summary: AutomixUpcomingSummary,
        outgoingKey: String = "",
        incomingKey: String = "",
        analysing: Bool = false
    ) -> MixTransitionViewModel {
        let outDur = max(1.0, outgoingDurationSeconds)
        let inDur = max(1.0, incomingDurationSeconds)
        let fadeDur = max(2.0, summary.crossfadeDurationSeconds)
        let outStart = min(max(0, summary.outgoingMixOutSeconds), max(0, outDur - 1.0))
        let outEnd = min(outDur, outStart + fadeDur)
        let inStart = min(max(0, summary.incomingMixInSeconds), max(0, inDur - 1.0))
        let inEnd = min(inDur, inStart + fadeDur)

        let avgBpm: Double = {
            if summary.outgoingBpm > 40 && summary.incomingBpm > 40 {
                return (summary.outgoingBpm + summary.incomingBpm) * 0.5
            }
            return max(summary.outgoingBpm, summary.incomingBpm)
        }()
        let beats: Int = {
            guard summary.isBeatMatched && avgBpm > 40 else { return 0 }
            let raw = Int(((outEnd - outStart) * (avgBpm / 60.0)).rounded())
            return max(4, min(64, (raw / 4) * 4))
        }()
        let beatMarks: [Float] = {
            guard beats > 0 else { return [] }
            return (0...beats).map { Float($0) / Float(beats) }
        }()

        let curvePoints = 32
        var fadeOut = [Float](repeating: 1, count: curvePoints)
        var fadeIn = [Float](repeating: 0, count: curvePoints)
        for i in 0..<curvePoints {
            let t = Double(i) / Double(curvePoints - 1)
            let (o, n) = AutomixArtworkRevealMath.audioCrossfadeGains(preset: summary.preset, progress: t)
            fadeOut[i] = o
            fadeIn[i] = n
        }

        let outBands = synthesizeBands(seed: outgoingSong.videoId + ":out", bpm: summary.outgoingBpm)
        let inBands = synthesizeBands(seed: incomingSong.videoId + ":in", bpm: summary.incomingBpm)

        let outDeck = MixTransitionDeckModel(
            songId: outgoingSong.videoId,
            title: outgoingSong.title,
            artist: outgoingSong.artist,
            artworkURL: outgoingSong.thumbnailURL,
            localURL: outgoingSong.localURL,
            bpm: summary.outgoingBpm,
            key: outgoingKey,
            durationSeconds: outDur,
            analysing: analysing,
            waveLow: outBands.low,
            waveMid: outBands.mid,
            waveHigh: outBands.high
        )
        let inDeck = MixTransitionDeckModel(
            songId: incomingSong.videoId,
            title: incomingSong.title,
            artist: incomingSong.artist,
            artworkURL: incomingSong.thumbnailURL,
            localURL: incomingSong.localURL,
            bpm: summary.incomingBpm,
            key: incomingKey,
            durationSeconds: inDur,
            analysing: analysing,
            waveLow: inBands.low,
            waveMid: inBands.mid,
            waveHigh: inBands.high
        )
        return MixTransitionViewModel(
            outgoing: outDeck,
            incoming: inDeck,
            outStartSeconds: outStart,
            outEndSeconds: outEnd,
            inStartSeconds: inStart,
            inEndSeconds: inEnd,
            beats: beats,
            beatMarks: beatMarks,
            fadeOut: fadeOut,
            fadeIn: fadeIn,
            bassSwapFraction: summary.bassSwap ? 0.5 : -1.0,
            stylePreset: summary.preset,
            harmonicCompatible: summary.harmonicCompatible
        )
    }
}
