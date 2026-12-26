// ReChordCore — Playback speed, semitone pitch shift, and concert-pitch tuning (440 / 432 / 528 Hz).
// Exact 1:1 numerical parity with shared/src/commonMain/kotlin/com/music/bitchord/playback/PlaybackTuning.kt.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation

/// Mutually exclusive concert-pitch tuning standards relative to modern 12-TET A4 = 440 Hz.
public enum ConcertTuning: String, Codable, Sendable, CaseIterable, Identifiable {
    /// Standard modern concert pitch: A4 = 440.00 Hz (C5 = 523.25 Hz).
    case standard440
    /// Verdi / A4 = 432 Hz tuning: shifts pitch down 31.77 cents (432 / 440).
    case a4_432
    /// Solfeggio C5 = 528 Hz tuning: shifts pitch up 15.64 cents (528 / 523.2511 Hz, A4 ≈ 444.0 Hz).
    case c5_528

    public var id: String { rawValue }

    /// Linear pitch multiplier relative to A4 = 440 Hz.
    public var pitchRatio: Float {
        switch self {
        case .standard440:
            return 1.0
        case .a4_432:
            return 432.0 / 440.0
        case .c5_528:
            return Float(528.0 / (440.0 * pow(2.0, 3.0 / 12.0)))
        }
    }

    /// Pitch offset in cents (`1200 * log2(pitchRatio)`) for `AVAudioUnitTimePitch`.
    public var pitchCents: Float {
        switch self {
        case .standard440:
            return 0.0
        case .a4_432:
            return Float(1_200.0 * log2(432.0 / 440.0))
        case .c5_528:
            return Float(1_200.0 * log2(528.0 / (440.0 * pow(2.0, 3.0 / 12.0))))
        }
    }

    /// Android cross-platform backup token (`STANDARD_440`, `A4_432`, `C5_528`).
    public var androidRawValue: String {
        switch self {
        case .standard440: return "STANDARD_440"
        case .a4_432: return "A4_432"
        case .c5_528: return "C5_528"
        }
    }

    public static func fromStored(_ raw: String?) -> ConcertTuning? {
        guard let token = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !token.isEmpty else {
            return nil
        }
        switch token {
        case "standard440", "standard_440", "440", "440hz":
            return .standard440
        case "a4_432", "a4432", "432", "432hz":
            return .a4_432
        case "c5_528", "c5528", "528", "528hz":
            return .c5_528
        default:
            return nil
        }
    }
}

/// Pure math, bounds, and display formatters for independent playback speed (tempo),
/// pitch shift (semitones), and concert-pitch tuning (440 / 432 / 528 Hz).
public enum PlaybackTuning {
    public static let speedMin: Float = 0.50
    public static let speedMax: Float = 2.00
    public static let speedDefault: Float = 1.00

    public static let pitchSemitonesMin: Float = -12.0
    public static let pitchSemitonesMax: Float = 12.0
    public static let pitchSemitonesDefault: Float = 0.0

    public static let pitchFactorMin: Float = 0.50
    public static let pitchFactorMax: Float = 2.00

    public static let speedPresets: [Float] = [0.75, 1.0, 1.25, 1.5]

    public static func clampSpeed(_ speed: Float) -> Float {
        guard speed.isFinite else { return speedDefault }
        return max(speedMin, min(speedMax, speed))
    }

    public static func clampSemitones(_ semitones: Float) -> Float {
        guard semitones.isFinite else { return pitchSemitonesDefault }
        return max(pitchSemitonesMin, min(pitchSemitonesMax, semitones))
    }

    /// Converts semitone offset + concert tuning into a linear pitch multiplier clamped to `[0.50, 2.00]`.
    public static func effectivePitch(semitones: Float, tuning: ConcertTuning) -> Float {
        let clampedSt = clampSemitones(semitones)
        let semitoneFactor = Float(pow(2.0, Double(clampedSt) / 12.0))
        let combined = semitoneFactor * tuning.pitchRatio
        guard combined.isFinite else { return 1.0 }
        return max(pitchFactorMin, min(pitchFactorMax, combined))
    }

    /// Converts semitone offset + concert tuning into cents (`-1200...1200`) for `AVAudioUnitTimePitch.pitch`.
    public static func effectivePitchCents(semitones: Float, tuning: ConcertTuning) -> Float {
        let ratio = effectivePitch(semitones: semitones, tuning: tuning)
        guard abs(ratio - 1.0) >= 1e-5 else { return 0.0 }
        let cents = Float(1_200.0 * log2(Double(ratio)))
        guard cents.isFinite else { return 0.0 }
        return max(-1_200.0, min(1_200.0, cents))
    }

    public static func isDefault(speed: Float, semitones: Float, tuning: ConcertTuning) -> Bool {
        abs(clampSpeed(speed) - speedDefault) < 0.005
            && abs(clampSemitones(semitones)) < 0.05
            && tuning == .standard440
    }

    public static func formatSpeed(_ speed: Float) -> String {
        let s = clampSpeed(speed)
        let hundredths = Int((s * 100.0).rounded())
        let whole = hundredths / 100
        let rem = hundredths % 100
        if rem == 0 {
            return "\(whole).0×"
        }
        if rem % 10 == 0 {
            return "\(whole).\(rem / 10)×"
        }
        let padded = rem < 10 ? "0\(rem)" : "\(rem)"
        return "\(whole).\(padded)×"
    }

    public static func formatSemitones(_ semitones: Float) -> String {
        let st = clampSemitones(semitones)
        if abs(st) < 0.05 { return "0 st" }
        let sign = st > 0 ? "+" : "-"
        let tenths = Int((abs(st) * 10.0).rounded())
        if tenths % 10 == 0 {
            return "\(sign)\(tenths / 10) st"
        }
        return "\(sign)\(tenths / 10).\(tenths % 10) st"
    }

    /// Compact status summary for Settings row and Now Playing menu (e.g. `"1.0×"`, `"1.25× · 432 Hz"`, `"+2 st · 528 Hz"`).
    public static func formatSummary(speed: Float, semitones: Float, tuning: ConcertTuning) -> String {
        var parts: [String] = []
        let s = clampSpeed(speed)
        let st = clampSemitones(semitones)
        if abs(s - speedDefault) >= 0.005 || (abs(st) < 0.05 && tuning == .standard440) {
            parts.append(formatSpeed(s))
        }
        if abs(st) >= 0.05 {
            parts.append(formatSemitones(st))
        }
        switch tuning {
        case .standard440:
            break
        case .a4_432:
            parts.append("432 Hz")
        case .c5_528:
            parts.append("528 Hz")
        }
        return parts.joined(separator: " · ")
    }
}
