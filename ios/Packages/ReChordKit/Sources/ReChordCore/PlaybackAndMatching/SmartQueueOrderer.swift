// ReChordCore — Harmonic compatibility & Smart Queue Orderer over cached track analyses (Android v1.32.4 parity).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation

/// Lightweight, Sendable analysis summary consumed by `SmartQueueOrderer` without depending on `ReChordDSP`.
public struct SmartQueueTrackAnalysis: Sendable, Equatable {
    public let bpm: Double
    public let key: String
    public let keyConfidence: Double
    public let energyStart: Double?
    public let energyEnd: Double?
    public let loudnessLufs: Double

    public init(
        bpm: Double,
        key: String = "",
        keyConfidence: Double = 0,
        energyStart: Double? = nil,
        energyEnd: Double? = nil,
        loudnessLufs: Double = -14.0
    ) {
        self.bpm = bpm
        self.key = key
        self.keyConfidence = keyConfidence
        self.energyStart = energyStart
        self.energyEnd = energyEnd
        self.loudnessLufs = loudnessLufs
    }

    public var isUsable: Bool {
        bpm.isFinite && bpm > 0
    }
}

/// Pure BPM + harmonic key + energy queue orderer matching Android's `SmartQueueOrderer`.
///
/// Uses greedy nearest-neighbor selection capped at `maxWindow` tracks:
/// 1. Octave-folded BPM proximity (55%)
/// 2. Harmonic key compatibility (35%)
/// 3. Energy continuity (10%)
public enum SmartQueueOrderer {
    public static let maxWindow = 50

    public struct Entry<T: Sendable>: Sendable {
        public let item: T
        public let analysis: SmartQueueTrackAnalysis?

        public init(item: T, analysis: SmartQueueTrackAnalysis?) {
            self.item = item
            self.analysis = analysis
        }
    }

    /// Reorders `upcoming` to flow smoothly after `anchor`.
    /// Items beyond `maxWindow` stay untouched; unanalyzed items stay in relative order after analyzed ones.
    public static func order<T: Sendable>(
        anchor: SmartQueueTrackAnalysis?,
        upcoming: [Entry<T>]
    ) -> [T] {
        guard upcoming.count >= 2 else { return upcoming.map(\.item) }
        let windowSize = min(upcoming.count, maxWindow)
        let window = Array(upcoming.prefix(windowSize))
        let tail = Array(upcoming.dropFirst(windowSize))

        var analyzed = window.filter { $0.analysis?.isUsable == true }
        guard analyzed.count >= 2 else { return upcoming.map(\.item) }
        let unanalyzed = window.filter { $0.analysis?.isUsable != true }

        var ordered: [T] = []
        ordered.reserveCapacity(upcoming.count)

        var current = (anchor?.isUsable == true) ? anchor : nil
        if current == nil {
            let first = analyzed.removeFirst()
            ordered.append(first.item)
            current = first.analysis
        }

        while !analyzed.isEmpty {
            var bestIdx = 0
            var bestScore = -Double.infinity
            for i in analyzed.indices {
                guard let candidate = analyzed[i].analysis else { continue }
                let score = current.map { transitionFlowScore(outgoing: $0, incoming: candidate) } ?? 0.0
                if score > bestScore {
                    bestScore = score
                    bestIdx = i
                }
            }
            let chosen = analyzed.remove(at: bestIdx)
            ordered.append(chosen.item)
            current = chosen.analysis
        }

        ordered.append(contentsOf: unanalyzed.map(\.item))
        ordered.append(contentsOf: tail.map(\.item))
        return ordered
    }

    /// Folds `incomingBpm` by half or double octave to match `outgoingBpm` as closely as possible.
    public static func alignTempoOctave(outgoingBpm: Double, incomingBpm: Double) -> Double {
        guard outgoingBpm > 0, incomingBpm > 0, outgoingBpm.isFinite, incomingBpm.isFinite else {
            return incomingBpm
        }
        let candidates = [incomingBpm, incomingBpm * 2.0, incomingBpm * 0.5]
        return candidates.min { abs($0 - outgoingBpm) < abs($1 - outgoingBpm) } ?? incomingBpm
    }

    /// Continuous harmonic compatibility score in `0.0...1.0` using circle-of-fifths (Camelot wheel) distance.
    /// Returns `1.0` for identical keys, `0.85` for fifth/fourth moves, `0.80` for relative major/minor,
    /// `0.65` for nearby compatible keys, `0.5` when either key is missing/unparseable, and `0.1` for clashes.
    public static func harmonicCompatibilityScore(_ left: String, _ right: String) -> Double {
        guard let (lf, lMinor) = splitKey(left), let (rf, rMinor) = splitKey(right) else { return 0.5 }
        let wheelDist = min((lf - rf + 12) % 12, (rf - lf + 12) % 12)
        let sameMode = lMinor == rMinor
        if sameMode && wheelDist == 0 { return 1.0 }
        if sameMode && wheelDist == 1 { return 0.85 }
        if !sameMode && wheelDist == 0 { return 0.80 }
        if (sameMode && wheelDist == 2) || (!sameMode && wheelDist == 1) { return 0.65 }
        return 0.1
    }

    /// Returns true when `raw` parses as a valid Camelot or standard musical key.
    public static func isValidMusicalKey(_ raw: String) -> Bool {
        splitKey(raw) != nil
    }

    /// True when two musical keys are harmonically compatible on the Camelot wheel (or either key is unknown).
    public static func areHarmonicallyCompatible(_ left: String, _ right: String) -> Bool {
        guard let (lf, lMinor) = splitKey(left), let (rf, rMinor) = splitKey(right) else { return true }
        let wheelDist = min((lf - rf + 12) % 12, (rf - lf + 12) % 12)
        let sameMode = lMinor == rMinor
        return (sameMode && wheelDist <= 1) || (!sameMode && wheelDist == 0)
    }

    /// Higher is smoother (`0.0...1.0`): BPM proximity (55%) + harmonic compatibility (35%) + energy continuity (10%).
    public static func transitionFlowScore(
        outgoing: SmartQueueTrackAnalysis,
        incoming: SmartQueueTrackAnalysis
    ) -> Double {
        let bpmScore: Double
        if outgoing.bpm.isFinite && incoming.bpm.isFinite && outgoing.bpm > 0 && incoming.bpm > 0 {
            let folded = alignTempoOctave(outgoingBpm: outgoing.bpm, incomingBpm: incoming.bpm)
            let relDiff = abs(folded - outgoing.bpm) / outgoing.bpm
            bpmScore = min(max(1.0 - (relDiff / 0.25), 0.0), 1.0)
        } else {
            bpmScore = 0.5
        }

        let outKey = outgoing.keyConfidence >= 0.25 ? outgoing.key : ""
        let inKey = incoming.keyConfidence >= 0.25 ? incoming.key : ""
        let keyScore = harmonicCompatibilityScore(outKey, inKey)

        let energyScore: Double
        if let outE = outgoing.energyEnd, let inE = incoming.energyStart, outE.isFinite, inE.isFinite {
            energyScore = 1.0 - min(max(abs(outE - inE), 0.0), 1.0)
        } else {
            energyScore = 0.5
        }

        return bpmScore * 0.55 + keyScore * 0.35 + energyScore * 0.10
    }

    /// Maps Camelot notation (`1A`..`12B`) or standard note names (`C major`, `Am`, `F# minor`)
    /// onto `(circleOfFifthsIndex: 0...11, isMinor: Bool)` where relative major/minor share the same wheel index.
    private static func splitKey(_ raw: String) -> (Int, Bool)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()

        // Camelot notation: "1A"..."12A" (minor), "1B"..."12B" (major).
        // 8B (C major) & 8A (A minor) map to wheel index 0; each +1 Camelot step advances +1 fifth.
        if lower.count >= 2, let last = lower.last, (last == "a" || last == "b"),
           let camelot = Int(lower.dropLast()), (1...12).contains(camelot) {
            let fifths = (camelot + 4) % 12
            return (fifths, last == "a")
        }

        let parts = lower.split(whereSeparator: { $0.isWhitespace })
        guard let head = parts.first else { return nil }
        var token = String(head)
        var isMinor = false

        if parts.count >= 2 {
            let tail = String(parts[1])
            if tail.hasPrefix("min") || tail == "m" {
                isMinor = true
            } else if tail.hasPrefix("maj") {
                isMinor = false
            }
        } else if token.hasSuffix("m") && !token.hasSuffix("maj") && token.count >= 2 {
            isMinor = true
            token = String(token.dropLast())
        }

        let noteMap: [String: Int] = [
            "c": 0, "b#": 0,
            "c#": 1, "db": 1,
            "d": 2,
            "d#": 3, "eb": 3,
            "e": 4, "fb": 4,
            "f": 5, "e#": 5,
            "f#": 6, "gb": 6,
            "g": 7,
            "g#": 8, "ab": 8,
            "a": 9,
            "a#": 10, "bb": 10,
            "b": 11, "cb": 11,
        ]
        guard let pitch = noteMap[token] else { return nil }
        let relMajorPitch = isMinor ? (pitch + 3) % 12 : pitch
        let fifths = (relMajorPitch * 7) % 12
        return (fifths, isMinor)
    }
}
