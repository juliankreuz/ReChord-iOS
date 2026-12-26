// ReChordCore — Parametric EQ (PEQ) models, EqualizerMode, and AutoEQ / APO / Poweramp parser.
// Exact 1:1 parity with shared/src/commonMain/kotlin/com/music/bitchord/playback/PeqProfile.kt.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation

/// Active Equalizer operating mode (mutually exclusive: one curve drives the DSP at a time).
public enum EqualizerMode: String, Codable, Sendable, CaseIterable, Identifiable {
    /// Interactive 2D Tone Pad (tilt, contour, and bandwidth focus).
    case dynamic
    /// 12-band graphic sliders and preset list.
    case manual
    /// Imported parametric EQ profile (Equalizer APO / AutoEQ / squig.link / Poweramp).
    case parametric

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .dynamic: return "Tone Pad"
        case .manual: return "12-Band"
        case .parametric: return "PEQ"
        }
    }

    /// Android cross-platform backup token (`DYNAMIC`, `MANUAL`, `PARAMETRIC`).
    public var androidRawValue: String {
        switch self {
        case .dynamic: return "DYNAMIC"
        case .manual: return "MANUAL"
        case .parametric: return "PARAMETRIC"
        }
    }

    public static func fromStored(_ raw: String?) -> EqualizerMode? {
        guard let token = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !token.isEmpty else {
            return nil
        }
        switch token {
        case "dynamic", "tonepad", "tone_pad":
            return .dynamic
        case "manual", "12band", "12_band":
            return .manual
        case "parametric", "peq":
            return .parametric
        default:
            return nil
        }
    }
}

/// One parametric filter band imported from Equalizer APO / AutoEQ / squig.link / Poweramp.
public struct ParametricBand: Codable, Sendable, Hashable {
    public let kind: FilterKind
    public let frequencyHz: Float
    public let gainDb: Float
    public let q: Float

    public init(kind: FilterKind, frequencyHz: Float, gainDb: Float, q: Float) {
        self.kind = kind
        self.frequencyHz = PeqProfileParser.sanitize(
            frequencyHz,
            min: PeqProfileParser.minFrequencyHz,
            max: PeqProfileParser.maxFrequencyHz,
            fallback: 1_000
        )
        self.gainDb = PeqProfileParser.sanitize(
            gainDb,
            min: -PeqProfileParser.maxGainDb,
            max: PeqProfileParser.maxGainDb,
            fallback: 0
        )
        self.q = PeqProfileParser.sanitize(
            q,
            min: PeqProfileParser.minQ,
            max: PeqProfileParser.maxQ,
            fallback: PeqProfileParser.defaultQ
        )
    }
}

/// A named parametric equalizer profile with preamp and up to `PeqProfileParser.maxParametricBands` filters.
public struct PeqProfile: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let preampDb: Float
    public let bands: [ParametricBand]

    public init(id: String, name: String, preampDb: Float, bands: [ParametricBand]) {
        self.id = id
        self.name = name
        self.preampDb = PeqProfileParser.sanitize(
            preampDb,
            min: -PeqProfileParser.maxGainDb,
            max: PeqProfileParser.maxGainDb,
            fallback: 0
        )
        self.bands = Array(bands.prefix(PeqProfileParser.maxParametricBands))
    }

    /// Encodes profiles into Android's `equalizer_peq_profiles` JSON array format for cross-platform backups.
    public static func encodeAndroidJSONString(_ profiles: [PeqProfile]) -> String {
        let array: [[String: Any]] = profiles.map { profile in
            let bandDicts: [[String: Any]] = profile.bands.prefix(PeqProfileParser.maxParametricBands).map { band in
                [
                    "kind": Self.androidKindName(band.kind),
                    "freq": Double(band.frequencyHz),
                    "gain": Double(band.gainDb),
                    "q": Double(band.q),
                ]
            }
            return [
                "id": profile.id,
                "name": profile.name,
                "preamp": Double(profile.preampDb),
                "bands": bandDicts,
            ]
        }
        guard let data = try? JSONSerialization.data(withJSONObject: array, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return text
    }

    /// Strictly decodes Android (`equalizer_peq_profiles`) or iOS Codable JSON strings.
    /// Returns `nil` when the payload is malformed (non-JSON or non-array), so callers never wipe
    /// existing profiles on corrupt backups. Returns `[]` for an explicit valid empty array `"[]"`.
    public static func decodeAndroidJSONStringStrict(_ raw: String) -> [PeqProfile]? {
        guard let data = raw.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data, options: []),
              let items = parsed as? [Any] else {
            return nil
        }
        var result: [PeqProfile] = []
        result.reserveCapacity(items.count)
        for item in items {
            guard let obj = item as? [String: Any],
                  let id = (obj["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !id.isEmpty,
                  let name = (obj["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty,
                  let bandsRaw = obj["bands"] as? [Any] else {
                continue
            }
            let preamp = PeqProfileParser.extractFloat(obj["preamp"])
                ?? PeqProfileParser.extractFloat(obj["preampDb"])
                ?? 0
            var bands: [ParametricBand] = []
            bands.reserveCapacity(min(bandsRaw.count, PeqProfileParser.maxParametricBands))
            for bandEl in bandsRaw {
                guard bands.count < PeqProfileParser.maxParametricBands else { break }
                guard let bo = bandEl as? [String: Any] else { continue }
                let kind = Self.parseStoredKind(bo["kind"]) ?? .bell
                let freq = PeqProfileParser.extractFloat(bo["freq"])
                    ?? PeqProfileParser.extractFloat(bo["frequencyHz"])
                    ?? PeqProfileParser.extractFloat(bo["frequency"])
                    ?? 1_000
                let gain = PeqProfileParser.extractFloat(bo["gain"])
                    ?? PeqProfileParser.extractFloat(bo["gainDb"])
                    ?? 0
                let q = PeqProfileParser.extractFloat(bo["q"]) ?? PeqProfileParser.defaultQ
                bands.append(ParametricBand(kind: kind, frequencyHz: freq, gainDb: gain, q: q))
            }
            result.append(PeqProfile(id: id, name: name, preampDb: preamp, bands: bands))
        }
        if !items.isEmpty && result.isEmpty {
            return nil
        }
        return result
    }

    private static func androidKindName(_ kind: FilterKind) -> String {
        switch kind {
        case .bell: return "BELL"
        case .lowShelf: return "LOW_SHELF"
        case .highShelf: return "HIGH_SHELF"
        }
    }

    private static func parseStoredKind(_ value: Any?) -> FilterKind? {
        if let str = value as? String {
            switch str.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
            case "BELL", "PK", "PEQ", "PEAKING": return .bell
            case "LOW_SHELF", "LOWSHELF", "LS", "LSC", "LSH", "LSQ": return .lowShelf
            case "HIGH_SHELF", "HIGHSHELF", "HS", "HSC", "HSH", "HSQ": return .highShelf
            default: return nil
            }
        }
        if let num = value as? NSNumber, !PeqProfileParser.isJSONBoolean(num) {
            return FilterKind(rawValue: num.int32Value)
        }
        return nil
    }
}

/// Outcome of parsing a PEQ `.txt` or `.json` file.
public enum PeqParseResult: Sendable, Equatable {
    case success([PeqProfile])
    case failure(String)
}

/// Pure parser for:
/// - Equalizer APO / AutoEQ / squig.link `.txt` files (`Preamp:` and `Filter N: ON <PK|LS|HS|...> Fc <freq> [Hz|kHz] Gain <dB> [Q <q>]`)
/// - Poweramp Equalizer `.json` presets (single preset object or JSON array of presets)
public enum PeqProfileParser {
    /// Maximum parametric bands supported per PEQ profile (matches fixed wait-free DSP slot pool).
    public static let maxParametricBands = 20
    public static let minFrequencyHz: Float = 20
    public static let maxFrequencyHz: Float = 20_000
    public static let maxGainDb: Float = 24
    public static let minQ: Float = 0.1
    public static let maxQ: Float = 20
    public static let defaultQ: Float = 0.707

    private static let preampRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"^\s*Preamp\s*:\s*([+-]?\d+(?:[.,]\d+)?)\s*(?:dB)?\b"#,
        options: [.caseInsensitive]
    )

    private static let filterRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"^\s*Filter(?:\s+\d+)?\s*:\s*(ON|OFF)\s+([A-Za-z0-9_]+)\s+Fc\s+([+-]?\d+(?:[.,]\d+)?)\s*(kHz|Hz)?\s+Gain\s+([+-]?\d+(?:[.,]\d+)?)\s*(?:dB)?(?:\s+Q\s+([+-]?\d+(?:[.,]\d+)?))?"#,
        options: [.caseInsensitive]
    )

    public static func parse(
        _ rawText: String,
        fallbackName: String = "Imported PEQ",
        idGenerator: ((String, Int) -> String)? = nil
    ) -> PeqParseResult {
        var cleaned = rawText
        if cleaned.hasPrefix("\u{FEFF}") {
            cleaned.removeFirst()
        }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            return .failure("Empty file")
        }
        let trimmedFallback = fallbackName.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeName = trimmedFallback.isEmpty ? "Imported PEQ" : trimmedFallback
        let makeId = idGenerator ?? defaultProfileId
        if cleaned.hasPrefix("{") || cleaned.hasPrefix("[") {
            return parsePowerampJson(cleaned, fallbackName: safeName, idGenerator: makeId)
        }
        return parseEqualizerApoTxt(cleaned, fallbackName: safeName, idGenerator: makeId)
    }

    private static func parseEqualizerApoTxt(
        _ text: String,
        fallbackName: String,
        idGenerator: (String, Int) -> String
    ) -> PeqParseResult {
        var preampDb: Float = 0
        var bands: [ParametricBand] = []
        var detectedName: String?

        text.enumerateLines { rawLine, _ in
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { return }
            if line.hasPrefix("#") {
                if detectedName == nil {
                    let comment = line.dropFirst().trimmingCharacters(in: .whitespacesAndNewlines)
                    if comment.lowercased().hasPrefix("name:") {
                        let candidate = comment.dropFirst("name:".count).trimmingCharacters(in: .whitespacesAndNewlines)
                        if !candidate.isEmpty {
                            detectedName = candidate
                        }
                    }
                }
                return
            }

            let nsLine = line as NSString
            let fullRange = NSRange(location: 0, length: nsLine.length)

            if let regex = preampRegex,
               let match = regex.firstMatch(in: line, options: [], range: fullRange),
               let token = captureGroup(1, in: match, of: nsLine),
               let parsed = parseDecimal(token) {
                preampDb = sanitize(parsed, min: -maxGainDb, max: maxGainDb, fallback: 0)
                return
            }

            if let regex = filterRegex,
               let match = regex.firstMatch(in: line, options: [], range: fullRange),
               let state = captureGroup(1, in: match, of: nsLine),
               state.caseInsensitiveCompare("ON") == .orderedSame,
               let typeToken = captureGroup(2, in: match, of: nsLine),
               let kind = mapApoFilterType(typeToken),
               let freqToken = captureGroup(3, in: match, of: nsLine),
               let freqRaw = parseDecimal(freqToken),
               let gainToken = captureGroup(5, in: match, of: nsLine),
               let gainRaw = parseDecimal(gainToken) {
                let unit = captureGroup(4, in: match, of: nsLine) ?? ""
                let freqHz = unit.caseInsensitiveCompare("kHz") == .orderedSame ? freqRaw * 1_000 : freqRaw
                let qRaw = captureGroup(6, in: match, of: nsLine).flatMap(parseDecimal) ?? defaultQ
                if bands.count < maxParametricBands {
                    bands.append(
                        ParametricBand(
                            kind: kind,
                            frequencyHz: freqHz,
                            gainDb: gainRaw,
                            q: qRaw
                        )
                    )
                }
            }
        }

        if bands.isEmpty && abs(preampDb) < 0.01 {
            return .failure("No valid PEQ bands found")
        }

        let name = detectedName ?? fallbackName
        return .success([
            PeqProfile(
                id: idGenerator(name, 0),
                name: name,
                preampDb: preampDb,
                bands: bands
            )
        ])
    }

    private static func parsePowerampJson(
        _ text: String,
        fallbackName: String,
        idGenerator: (String, Int) -> String
    ) -> PeqParseResult {
        guard let data = text.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            return .failure("Invalid JSON")
        }

        let objects: [[String: Any]]
        if let dict = root as? [String: Any] {
            objects = [dict]
        } else if let array = root as? [Any] {
            objects = array.compactMap { $0 as? [String: Any] }
        } else {
            objects = []
        }

        guard !objects.isEmpty else {
            return .failure("No presets found in JSON")
        }

        var profiles: [PeqProfile] = []
        for (index, obj) in objects.enumerated() {
            let candidateName = (obj["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let rawName: String
            if let candidateName, !candidateName.isEmpty {
                rawName = candidateName
            } else {
                rawName = objects.count == 1 ? fallbackName : "\(fallbackName) \(index + 1)"
            }
            let preamp = sanitize(
                extractFloat(obj["preamp"]) ?? extractFloat(obj["preampDb"]) ?? 0,
                min: -maxGainDb,
                max: maxGainDb,
                fallback: 0
            )
            guard let bandsArray = obj["bands"] as? [Any] else { continue }
            var bands: [ParametricBand] = []
            for bandEl in bandsArray {
                guard let bandObj = bandEl as? [String: Any] else { continue }
                if let enabled = extractBool(bandObj["enabled"]), !enabled {
                    continue
                }
                guard let kind = mapPowerampType(bandObj["type"]) ?? mapPowerampType(bandObj["kind"]),
                      let freq = extractFloat(bandObj["frequency"])
                        ?? extractFloat(bandObj["freq"])
                        ?? extractFloat(bandObj["frequencyHz"]) else {
                    continue
                }
                let gain = extractFloat(bandObj["gain"]) ?? extractFloat(bandObj["gainDb"]) ?? 0
                let q = extractFloat(bandObj["q"]) ?? defaultQ
                if bands.count < maxParametricBands {
                    bands.append(ParametricBand(kind: kind, frequencyHz: freq, gainDb: gain, q: q))
                }
            }
            if !bands.isEmpty || abs(preamp) >= 0.01 {
                profiles.append(
                    PeqProfile(
                        id: idGenerator(rawName, index),
                        name: rawName,
                        preampDb: preamp,
                        bands: bands
                    )
                )
            }
        }

        guard !profiles.isEmpty else {
            return .failure("No valid PEQ bands found in JSON")
        }
        return .success(profiles)
    }

    private static func mapApoFilterType(_ token: String) -> FilterKind? {
        switch token.uppercased() {
        case "PK", "PEQ", "PEAKING":
            return .bell
        case "LS", "LSC", "LSH", "LSQ", "LOW_SHELF", "LOWSHELF":
            return .lowShelf
        case "HS", "HSC", "HSH", "HSQ", "HIGH_SHELF", "HIGHSHELF":
            return .highShelf
        default:
            return nil
        }
    }

    /// Poweramp EQ numeric band types:
    /// 0 = Low Pass (unsupported), 1 = High Pass (unsupported), 2 = Band Pass (unsupported),
    /// 3 = Peaking, 4 = Low Shelf, 5 = High Shelf.
    /// Also accepts string names ("peaking", "low_shelf", "high_shelf", "PK", "LSC", "HSC", etc.).
    private static func mapPowerampType(_ raw: Any?) -> FilterKind? {
        if let num = raw as? NSNumber, !isJSONBoolean(num) {
            switch num.intValue {
            case 3: return .bell
            case 4: return .lowShelf
            case 5: return .highShelf
            default: return nil
            }
        }
        if let text = (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            if let intCode = Int(text) {
                switch intCode {
                case 3: return .bell
                case 4: return .lowShelf
                case 5: return .highShelf
                default: return nil
                }
            }
            if let apo = mapApoFilterType(text) {
                return apo
            }
            switch text.lowercased() {
            case "bell", "peak", "peaking": return .bell
            case "lowshelf", "low_shelf", "low shelf", "ls": return .lowShelf
            case "highshelf", "high_shelf", "high shelf", "hs": return .highShelf
            default: return nil
            }
        }
        return nil
    }

    private static func captureGroup(_ index: Int, in match: NSTextCheckingResult, of source: NSString) -> String? {
        guard index < match.numberOfRanges else { return nil }
        let range = match.range(at: index)
        guard range.location != NSNotFound, range.length > 0 else { return nil }
        return source.substring(with: range)
    }

    private static func parseDecimal(_ token: String) -> Float? {
        let normalized = token.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard let value = Float(normalized), value.isFinite else { return nil }
        return value
    }

    static func sanitize(_ value: Float, min minVal: Float, max maxVal: Float, fallback: Float) -> Float {
        guard value.isFinite else { return fallback }
        return Swift.max(minVal, Swift.min(maxVal, value))
    }

    static func isJSONBoolean(_ number: NSNumber) -> Bool {
        CFGetTypeID(number as CFTypeRef) == CFBooleanGetTypeID()
    }

    static func extractFloat(_ raw: Any?) -> Float? {
        if let num = raw as? NSNumber, !isJSONBoolean(num) {
            let f = num.floatValue
            return f.isFinite ? f : nil
        }
        if let str = raw as? String {
            return parseDecimal(str)
        }
        return nil
    }

    private static func extractBool(_ raw: Any?) -> Bool? {
        if let num = raw as? NSNumber, isJSONBoolean(num) {
            return num.boolValue
        }
        if let str = (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            if str == "true" { return true }
            if str == "false" { return false }
        }
        return nil
    }

    /// Stable deterministic profile ID across launches (FNV-1a 32-bit hash).
    public static func defaultProfileId(name: String, index: Int) -> String {
        let lowered = name.lowercased()
        var slug = ""
        var lastWasUnderscore = false
        for scalar in lowered.unicodeScalars {
            let isAsciiAlnum = (0x61...0x7A).contains(scalar.value) || (0x30...0x39).contains(scalar.value)
            if isAsciiAlnum {
                slug.unicodeScalars.append(scalar)
                lastWasUnderscore = false
            } else if !lastWasUnderscore && !slug.isEmpty {
                slug.append("_")
                lastWasUnderscore = true
            }
        }
        while slug.hasSuffix("_") { slug.removeLast() }
        if slug.count > 24 {
            slug = String(slug.prefix(24))
        }
        if slug.isEmpty {
            slug = "peq"
        }
        var hash: UInt32 = 2_166_136_261
        for byte in name.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 16_777_619
        }
        let mixed = hash ^ (UInt32(truncatingIfNeeded: index) &* 2_654_435_761)
        return "peq_\(slug)_\(String(mixed, radix: 36))"
    }
}
