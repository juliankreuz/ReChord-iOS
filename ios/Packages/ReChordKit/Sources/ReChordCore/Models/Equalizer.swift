// ReChordCore — 12-band + 3-slot Tone Pad Equalizer & Peak Limiter math.
// Exact numerical parity with shared/src/commonMain/kotlin/com/music/bitchord/playback/{EqualizerCurve,EqualizerPreset,PeakLimiter}.kt.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation

public enum FilterKind: Int32, Codable, Sendable, Equatable {
    case bell = 0
    case lowShelf = 1
    case highShelf = 2
}

public struct FilterSlot: Sendable, Equatable {
    public let kind: FilterKind
    public let frequencyHz: Float

    public init(kind: FilterKind, frequencyHz: Float) {
        self.kind = kind
        self.frequencyHz = frequencyHz
    }
}

/// Fixed 15-slot equalizer topology (slots 0...11 = 12 manual bands, slots 12...14 = tone pad).
public enum EqLayout {
    public static let legacy7BandsHz: [Float] = [60, 150, 400, 1_000, 2_500, 6_000, 14_000]

    public static let manualBandsHz: [Float] = [
        31, 55, 100, 175, 315, 560, 1_000, 1_800, 3_200, 5_600, 10_000, 16_000,
    ]

    public static let manualBandLabels: [String] = [
        "31", "55", "100", "175", "315", "560", "1k", "1.8k", "3.2k", "5.6k", "10k", "16k",
    ]

    public static let manualQ: Float = 2.95
    public static let manualEdgeBellQ: Float = 1.75
    public static let manualShelfQ: Float = 0.707

    public static let manualFirst = 0
    public static let manualCount = 12
    public static let toneLow = 12
    public static let toneMid = 13
    public static let toneHigh = 14
    public static let slotCount = 15
    /// Upper bound of active filter slots supported by the real-time SVF equalizer (15 fixed or up to 20 PEQ).
    public static let maxSlots = 20

    public static let manualRangeDb: Float = 12.0
    public static let preampRangeDb: Float = 12.0
    public static let toneSteps = 5
    public static let toneDbPerStep: Float = 1.2

    public static let slots: [FilterSlot] = {
        var result: [FilterSlot] = []
        result.reserveCapacity(slotCount)
        for (index, hz) in manualBandsHz.enumerated() {
            let kind: FilterKind
            if index == 0 {
                kind = .lowShelf
            } else if index == manualBandsHz.count - 1 {
                kind = .highShelf
            } else {
                kind = .bell
            }
            result.append(FilterSlot(kind: kind, frequencyHz: hz))
        }
        result.append(FilterSlot(kind: .lowShelf, frequencyHz: 250))
        result.append(FilterSlot(kind: .bell, frequencyHz: 1_000))
        result.append(FilterSlot(kind: .highShelf, frequencyHz: 4_000))
        return result
    }()
}

/// Rendered 15-slot (or up to 20-slot PEQ) EQ curve with computed make-up preamp attenuation.
public struct EqCurve: Sendable, Equatable {
    public let gainsDb: [Float]
    public let qs: [Float]
    public let preampDb: Float
    public let kinds: [FilterKind]
    public let frequenciesHz: [Float]

    private static let makeupFraction: Float = 0.5
    private static let responsePoints = 96

    public init(
        gainsDb: [Float],
        qs: [Float],
        preampDb: Float,
        kinds: [FilterKind] = EqLayout.slots.map(\.kind),
        frequenciesHz: [Float] = EqLayout.slots.map(\.frequencyHz)
    ) {
        self.gainsDb = gainsDb
        self.qs = qs
        self.preampDb = preampDb
        self.kinds = kinds
        self.frequenciesHz = frequenciesHz
    }

    public var activeSlotCount: Int {
        min(EqLayout.maxSlots, min(gainsDb.count, min(qs.count, min(kinds.count, frequenciesHz.count))))
    }

    public var isEffectivelyFlat: Bool {
        guard preampDb.isFinite, abs(preampDb) < 0.01 else { return false }
        for idx in 0..<activeSlotCount where !gainsDb[idx].isFinite || abs(gainsDb[idx]) >= 0.01 {
            return false
        }
        return true
    }

    public static let flat = EqCurve.of(
        gainsDb: Array(repeating: 0, count: EqLayout.slotCount),
        qs: Array(repeating: 0.707, count: EqLayout.slotCount)
    )

    /// Renders an imported `PeqProfile` into an `EqCurve` backed by `EqLayout.maxSlots` (20) slots.
    /// When `autoPreamp` is true and the profile's own preamp is 0 dB, applies automatic peak headroom
    /// compensation; when the profile already specifies a non-zero preamp (AutoEQ / squig.link),
    /// honors the profile preamp without double-attenuating.
    public static func parametric(
        profile: PeqProfile?,
        autoPreamp: Bool = true
    ) -> EqCurve {
        guard let profile else { return .flat }
        let count = min(profile.bands.count, EqLayout.maxSlots)
        var gains = Array(repeating: Float(0), count: EqLayout.maxSlots)
        var qs = Array(repeating: Float(0.707), count: EqLayout.maxSlots)
        var kinds = Array(repeating: FilterKind.bell, count: EqLayout.maxSlots)
        var freqs = Array(repeating: Float(1_000), count: EqLayout.maxSlots)
        for i in 0..<count {
            let band = profile.bands[i]
            gains[i] = sanitizeDb(band.gainDb, range: 24.0)
            qs[i] = band.q.isFinite ? max(0.1, min(20.0, band.q)) : 0.707
            kinds[i] = band.kind
            freqs[i] = band.frequencyHz.isFinite ? max(20.0, min(20_000.0, band.frequencyHz)) : 1_000.0
        }
        let profilePreamp = sanitizeDb(profile.preampDb, range: 24.0)
        let effectivePreamp: Float
        if autoPreamp && abs(profilePreamp) < 0.01 {
            let computed = computePreamp(
                gainsDb: gains,
                qs: qs,
                kinds: kinds,
                frequenciesHz: freqs,
                count: count
            )
            effectivePreamp = sanitizeDb(computed, range: 24.0)
        } else {
            effectivePreamp = profilePreamp
        }
        return EqCurve(
            gainsDb: gains,
            qs: qs,
            preampDb: effectivePreamp,
            kinds: kinds,
            frequenciesHz: freqs
        )
    }

    public static func of(gainsDb: [Float], qs: [Float]) -> EqCurve {
        var normGains = Array(repeating: Float(0), count: EqLayout.slotCount)
        var normQs = Array(repeating: Float(0.707), count: EqLayout.slotCount)
        for slot in 0..<EqLayout.slotCount {
            if slot < gainsDb.count {
                normGains[slot] = sanitizeDb(gainsDb[slot], range: EqLayout.manualRangeDb * 2)
            }
            if slot < qs.count, qs[slot].isFinite, qs[slot] > 0 {
                normQs[slot] = max(0.1, min(20.0, qs[slot]))
            }
        }
        return EqCurve(gainsDb: normGains, qs: normQs, preampDb: computePreamp(gainsDb: normGains, qs: normQs))
    }

    public static func manual(
        bandsDb: [Float],
        manualPreampDb: Float = 0,
        autoPreamp: Bool = true
    ) -> EqCurve {
        var gains = Array(repeating: Float(0), count: EqLayout.slotCount)
        var qs = Array(repeating: Float(0.707), count: EqLayout.slotCount)
        for band in 0..<EqLayout.manualCount {
            let slot = EqLayout.manualFirst + band
            let raw = band < bandsDb.count ? bandsDb[band] : 0
            gains[slot] = sanitizeDb(raw, range: EqLayout.manualRangeDb)
            if EqLayout.slots[slot].kind != .bell {
                qs[slot] = EqLayout.manualShelfQ
            } else if band == 1 || band == EqLayout.manualCount - 2 {
                qs[slot] = EqLayout.manualEdgeBellQ
            } else {
                qs[slot] = EqLayout.manualQ
            }
        }
        let userPreamp = sanitizeDb(manualPreampDb, range: EqLayout.preampRangeDb)
        let effectivePreamp: Float
        if autoPreamp {
            let summed = computePreamp(gainsDb: gains, qs: qs) + userPreamp
            effectivePreamp = max(-EqLayout.preampRangeDb * 2, min(EqLayout.preampRangeDb, summed))
        } else {
            effectivePreamp = userPreamp
        }
        return EqCurve(gainsDb: gains, qs: qs, preampDb: effectivePreamp)
    }

    public static func tone(x: Int, y: Int, focused: Bool) -> EqCurve {
        var gains = Array(repeating: Float(0), count: EqLayout.slotCount)
        var qs = Array(repeating: Float(0.707), count: EqLayout.slotCount)
        let clampedX = max(-EqLayout.toneSteps, min(EqLayout.toneSteps, x))
        let clampedY = max(-EqLayout.toneSteps, min(EqLayout.toneSteps, y))
        let tilt = Float(clampedX) * EqLayout.toneDbPerStep
        let contour = Float(clampedY) * EqLayout.toneDbPerStep

        gains[EqLayout.toneLow] = -tilt
        gains[EqLayout.toneHigh] = tilt
        gains[EqLayout.toneMid] = contour

        let shelfQ: Float = focused ? 0.9 : 0.5
        let bellQ: Float = focused ? 2.2 : 0.7
        qs[EqLayout.toneLow] = shelfQ
        qs[EqLayout.toneHigh] = shelfQ
        qs[EqLayout.toneMid] = bellQ
        return EqCurve.of(gainsDb: gains, qs: qs)
    }

    /// Log-frequency migrates legacy 7-band storage (or any shorter/longer backup) onto 12 bands.
    public static func migrateBands(_ saved: [Float]) -> [Float] {
        guard !saved.isEmpty else {
            return Array(repeating: 0, count: EqLayout.manualCount)
        }
        if saved.count == EqLayout.manualCount {
            return saved.map { sanitizeDb($0, range: EqLayout.manualRangeDb) }
        }
        if saved.count == EqLayout.legacy7BandsHz.count {
            let cleanSaved = saved.map { sanitizeDb($0, range: EqLayout.manualRangeDb) }
            let oldLog = EqLayout.legacy7BandsHz.map { log10(Double($0)) }
            return EqLayout.manualBandsHz.map { targetHz in
                let x = log10(Double(targetHz))
                let raw: Float
                if x <= oldLog[0] {
                    raw = cleanSaved[0]
                } else if x >= oldLog[oldLog.count - 1] {
                    raw = cleanSaved[cleanSaved.count - 1]
                } else {
                    var i = 0
                    while i < oldLog.count - 2 && x > oldLog[i + 1] {
                        i += 1
                    }
                    let span = max(1e-6, oldLog[i + 1] - oldLog[i])
                    let t = Float(max(0.0, min(1.0, (x - oldLog[i]) / span)))
                    raw = cleanSaved[i] + (cleanSaved[i + 1] - cleanSaved[i]) * t
                }
                let snapped = (raw * 2.0).rounded() / 2.0
                return sanitizeDb(snapped, range: EqLayout.manualRangeDb)
            }
        }
        return (0..<EqLayout.manualCount).map { index in
            let raw = index < saved.count ? saved[index] : 0
            return sanitizeDb(raw, range: EqLayout.manualRangeDb)
        }
    }

    public static func sectionGainDb(slot: FilterSlot, gainDb: Float, q: Float, hz: Float) -> Float {
        guard gainDb.isFinite, q.isFinite, q > 0, hz.isFinite, hz > 0, slot.frequencyHz > 0 else { return 0 }
        guard abs(gainDb) >= 0.01 else { return 0 }
        let safeQ = max(0.1, min(20.0, Double(q)))
        let safeGain = max(-24.0, min(24.0, Double(gainDb)))
        let a = pow(10.0, safeGain / 40.0)
        let a2 = a * a
        let x = Double(hz) / Double(slot.frequencyHz)
        let x2 = x * x
        let qq = safeQ * safeQ
        let magnitude: Double
        switch slot.kind {
        case .bell:
            let flat = (1.0 - x2) * (1.0 - x2)
            let denom = flat + x2 / (a2 * qq)
            guard denom > 0 else { return 0 }
            magnitude = sqrt((flat + x2 * a2 / qq) / denom)
        case .lowShelf:
            let common = x2 * a / qq
            let denom = (1.0 - a * x2) * (1.0 - a * x2) + common
            guard denom > 0 else { return 0 }
            magnitude = a * sqrt(((a - x2) * (a - x2) + common) / denom)
        case .highShelf:
            let common = x2 * a / qq
            let denom = (a - x2) * (a - x2) + common
            guard denom > 0 else { return 0 }
            magnitude = a * sqrt(((1.0 - a * x2) * (1.0 - a * x2) + common) / denom)
        }
        guard magnitude.isFinite, magnitude > 0 else { return 0 }
        let db = 20.0 * log10(magnitude)
        return db.isFinite ? Float(db) : 0
    }

    private static func computePreamp(gainsDb: [Float], qs: [Float]) -> Float {
        var peak: Float = 0
        for point in 0..<responsePoints {
            let fraction = Double(point) / Double(responsePoints - 1)
            let hz = Float(20.0 * pow(1_000.0, fraction))
            var sum: Float = 0
            for slot in 0..<EqLayout.slotCount {
                let g = slot < gainsDb.count ? gainsDb[slot] : 0
                let q = slot < qs.count ? qs[slot] : 0.707
                sum += sectionGainDb(slot: EqLayout.slots[slot], gainDb: g, q: q, hz: hz)
            }
            if sum.isFinite, sum > peak { peak = sum }
        }
        return -peak * makeupFraction
    }

    private static func computePreamp(
        gainsDb: [Float],
        qs: [Float],
        kinds: [FilterKind],
        frequenciesHz: [Float],
        count: Int
    ) -> Float {
        let clampedCount = min(count, min(gainsDb.count, min(qs.count, min(kinds.count, frequenciesHz.count))))
        guard clampedCount > 0 else { return 0 }
        var peak: Float = 0
        for point in 0..<responsePoints {
            let fraction = Double(point) / Double(responsePoints - 1)
            let hz = Float(20.0 * pow(1_000.0, fraction))
            var sum: Float = 0
            for slot in 0..<clampedCount {
                let filterSlot = FilterSlot(kind: kinds[slot], frequencyHz: frequenciesHz[slot])
                sum += sectionGainDb(slot: filterSlot, gainDb: gainsDb[slot], q: qs[slot], hz: hz)
            }
            if sum.isFinite, sum > peak { peak = sum }
        }
        return -peak * makeupFraction
    }

    private static func sanitizeDb(_ value: Float, range: Float) -> Float {
        guard value.isFinite else { return 0 }
        return max(-range, min(range, value))
    }
}

/// Built-in 12-band presets matching ReChord Android.
public enum EqualizerPreset: String, Codable, Sendable, CaseIterable, Identifiable {
    case flat
    case acoustic
    case bassBoost
    case bassCut
    case vocal
    case trebleBoost
    case trebleCut
    case loudness
    case spokenWord
    case electronic
    case rock
    case hipHop
    case jazz
    case classical
    case smallSpeakers
    case lateNight
    case custom

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .flat: return "Flat"
        case .acoustic: return "Acoustic"
        case .bassBoost: return "Bass Boost"
        case .bassCut: return "Bass Cut"
        case .vocal: return "Vocal"
        case .trebleBoost: return "Treble Boost"
        case .trebleCut: return "Treble Cut"
        case .loudness: return "Loudness"
        case .spokenWord: return "Spoken Word"
        case .electronic: return "Electronic"
        case .rock: return "Rock"
        case .hipHop: return "Hip-Hop"
        case .jazz: return "Jazz"
        case .classical: return "Classical"
        case .smallSpeakers: return "Small Speakers"
        case .lateNight: return "Late Night"
        case .custom: return "Custom"
        }
    }

    /// Localization catalog key matching `App/Localizable.xcstrings` & Android `R.string.eq_preset_*`.
    public var localizationKey: String {
        switch self {
        case .flat: return "eq_preset_flat"
        case .acoustic: return "eq_preset_acoustic"
        case .bassBoost: return "eq_preset_bass_boost"
        case .bassCut: return "eq_preset_bass_cut"
        case .vocal: return "eq_preset_vocal"
        case .trebleBoost: return "eq_preset_treble_boost"
        case .trebleCut: return "eq_preset_treble_cut"
        case .loudness: return "eq_preset_loudness"
        case .spokenWord: return "eq_preset_spoken_word"
        case .electronic: return "eq_preset_electronic"
        case .rock: return "eq_preset_rock"
        case .hipHop: return "eq_preset_hip_hop"
        case .jazz: return "eq_preset_jazz"
        case .classical: return "eq_preset_classical"
        case .smallSpeakers: return "eq_preset_small_speakers"
        case .lateNight: return "eq_preset_late_night"
        case .custom: return "eq_preset_custom"
        }
    }

    public var bandsDb: [Float] {
        switch self {
        case .flat:          return [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        case .acoustic:      return [3, 2.5, 1.5, 1, 0, 1.5, 2, 2.5, 2, 2, 1.5, 1]
        case .bassBoost:     return [6, 5.5, 4, 2.5, 1, 0, 0, 0, 0, 0, 0, 0]
        case .bassCut:       return [-6, -5.5, -4, -2.5, -1, 0, 0, 0, 0, 0, 0, 0]
        case .vocal:         return [-3, -2.5, -1.5, 0, 1.5, 3.5, 3.5, 2.5, 1.5, 0.5, -0.5, -1]
        case .trebleBoost:   return [0, 0, 0, 0, 0, 0, 1, 2, 3, 4, 4.5, 5]
        case .trebleCut:     return [0, 0, 0, 0, 0, 0, -1, -2, -3, -4, -4.5, -5]
        case .loudness:      return [6, 5, 3.5, 1.5, 0, -1.5, -1.5, 0, 1.5, 3, 4, 5]
        case .spokenWord:    return [-5, -4.5, -2.5, 0, 2, 4, 3.5, 2.5, 1.5, 0, -1.5, -2.5]
        case .electronic:    return [5.5, 4.5, 3, 0.5, -1, 0, 0.5, 1.5, 2.5, 3.5, 4, 4]
        case .rock:          return [4.5, 3.5, 2.5, 0.5, -1, -1.5, 0, 1.5, 2.5, 3, 3.5, 3.5]
        case .hipHop:        return [6, 5.5, 4, 2, 0, -1, 0, 1, 2, 2.5, 2.5, 2.5]
        case .jazz:          return [3, 2.5, 1.5, 0.5, 0, 1, 1.5, 1.5, 2, 2, 2.5, 2.5]
        case .classical:     return [3, 2.5, 2, 1, 0, 0, 0.5, 1.5, 2, 2.5, 3, 3]
        case .smallSpeakers: return [5, 4.5, 4, 3, 1.5, 0.5, 0, -0.5, -1, -1.5, -2, -2]
        case .lateNight:     return [3, 2.5, 1, 0.5, 0, 1.5, 1.5, 0.5, -0.5, -1.5, -2.5, -3]
        case .custom:        return [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        }
    }

    public static func matching(bandsDb: [Float]) -> EqualizerPreset {
        for preset in allCases where preset != .custom {
            let target = preset.bandsDb
            guard target.count == bandsDb.count else { continue }
            if zip(target, bandsDb).allSatisfy({ abs($0 - $1) < 0.05 }) {
                return preset
            }
        }
        return .custom
    }
}

/// User-saved custom equalizer preset.
public struct CustomEqualizerPreset: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let bandsDb: [Float]
    public let preampDb: Float

    public init(id: String = UUID().uuidString, name: String, bandsDb: [Float], preampDb: Float = 0) {
        self.id = id
        self.name = name
        self.bandsDb = bandsDb
        self.preampDb = preampDb
    }

    public func matches(bandsDb: [Float], preampDb: Float) -> Bool {
        let normalized = EqCurve.migrateBands(self.bandsDb)
        guard normalized.count == bandsDb.count else { return false }
        guard abs(self.preampDb - preampDb) < 0.05 else { return false }
        return zip(normalized, bandsDb).allSatisfy { abs($0 - $1) < 0.05 }
    }
}
