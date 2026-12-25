// ReChordCore — Shared finite/range-clamped numeric conversions & saturating arithmetic.
// Prevents Swift `Int`/`Int64(Double)` traps and signed integer overflow on untrusted media,
// remote JSON/TTML/LRC payloads, binary headers, and UI scrubbers.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation

public enum ReChordSafeMath {
    private static let int64UpperLimitDouble = Double(Int64.max) // exact 2^63
    private static let int64LowerLimitDouble = Double(Int64.min) // exact -2^63
    private static let intUpperLimitDouble = Double(Int.max)
    private static let intLowerLimitDouble = Double(Int.min)

    /// Safely converts a `Double` to `Int64` by truncation toward zero, clamping to `[lower, upper]`
    /// and returning `fallback` for `NaN` / `±Inf`. Never traps on overflow.
    @inline(__always)
    public static func safeInt64(
        _ value: Double,
        min lower: Int64 = Int64.min,
        max upper: Int64 = Int64.max,
        default fallback: Int64 = 0
    ) -> Int64 {
        guard value.isFinite else { return Swift.min(upper, Swift.max(lower, fallback)) }
        let raw: Int64
        if value >= int64UpperLimitDouble {
            raw = Int64.max
        } else if value <= int64LowerLimitDouble {
            raw = Int64.min
        } else {
            raw = Int64(value)
        }
        return Swift.min(upper, Swift.max(lower, raw))
    }

    /// Safely converts a `Double` to `Int64` after `.rounded()`, clamping to `[lower, upper]`
    /// and returning `fallback` for `NaN` / `±Inf`. Never traps on overflow.
    @inline(__always)
    public static func safeRoundedInt64(
        _ value: Double,
        min lower: Int64 = Int64.min,
        max upper: Int64 = Int64.max,
        default fallback: Int64 = 0
    ) -> Int64 {
        guard value.isFinite else { return Swift.min(upper, Swift.max(lower, fallback)) }
        return safeInt64(value.rounded(), min: lower, max: upper, default: fallback)
    }

    /// Safely converts a `Double` to `Int` by truncation toward zero, clamping to `[lower, upper]`
    /// and returning `fallback` for `NaN` / `±Inf`. Never traps on overflow.
    @inline(__always)
    public static func safeInt(
        _ value: Double,
        min lower: Int = Int.min,
        max upper: Int = Int.max,
        default fallback: Int = 0
    ) -> Int {
        guard value.isFinite else { return Swift.min(upper, Swift.max(lower, fallback)) }
        let raw: Int
        if value >= intUpperLimitDouble {
            raw = Int.max
        } else if value <= intLowerLimitDouble {
            raw = Int.min
        } else {
            raw = Int(value)
        }
        return Swift.min(upper, Swift.max(lower, raw))
    }

    /// Safely converts a `Double` to `Int` after `.rounded()`, clamping to `[lower, upper]`
    /// and returning `fallback` for `NaN` / `±Inf`. Never traps on overflow.
    @inline(__always)
    public static func safeRoundedInt(
        _ value: Double,
        min lower: Int = Int.min,
        max upper: Int = Int.max,
        default fallback: Int = 0
    ) -> Int {
        guard value.isFinite else { return Swift.min(upper, Swift.max(lower, fallback)) }
        return safeInt(value.rounded(), min: lower, max: upper, default: fallback)
    }

    /// Clamps a `Double` to `[lower, upper]`, substituting `fallback` when non-finite.
    @inline(__always)
    public static func clampedFinite(
        _ value: Double,
        min lower: Double = -.greatestFiniteMagnitude,
        max upper: Double = .greatestFiniteMagnitude,
        default fallback: Double = 0
    ) -> Double {
        guard value.isFinite else { return Swift.min(upper, Swift.max(lower, fallback)) }
        return Swift.min(upper, Swift.max(lower, value))
    }

    /// Saturating signed 64-bit addition (never traps on overflow).
    @inline(__always)
    public static func saturatingAdd(_ a: Int64, _ b: Int64) -> Int64 {
        let (sum, overflow) = a.addingReportingOverflow(b)
        if overflow {
            return b >= 0 ? Int64.max : Int64.min
        }
        return sum
    }

    /// Saturating signed 64-bit subtraction (never traps on overflow).
    @inline(__always)
    public static func saturatingSubtract(_ a: Int64, _ b: Int64) -> Int64 {
        let (diff, overflow) = a.subtractingReportingOverflow(b)
        if overflow {
            return b >= 0 ? Int64.min : Int64.max
        }
        return diff
    }

    /// Saturating signed `Int` addition (never traps on overflow).
    @inline(__always)
    public static func saturatingAdd(_ a: Int, _ b: Int) -> Int {
        let (sum, overflow) = a.addingReportingOverflow(b)
        if overflow {
            return b >= 0 ? Int.max : Int.min
        }
        return sum
    }

    /// Saturating signed `Int` subtraction (never traps on overflow).
    @inline(__always)
    public static func saturatingSubtract(_ a: Int, _ b: Int) -> Int {
        let (diff, overflow) = a.subtractingReportingOverflow(b)
        if overflow {
            return b >= 0 ? Int.min : Int.max
        }
        return diff
    }

    /// Non-trapping playback clock formatter (`m:ss` or `h:mm:ss`).
    public static func formatPlaybackTime(_ seconds: Double) -> String {
        let clamped = safeInt(seconds, min: 0, max: 359_999, default: 0)
        let h = clamped / 3600
        let m = (clamped % 3600) / 60
        let s = clamped % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }
}


/// Result of decoding a persisted JSON payload (distinguishes absent/empty from corrupted data).
public enum PersistedDecodeResult<Value: Sendable>: Sendable {
    case empty
    case loaded(Value, droppedElements: Int)
    case corrupt
}

private struct LossyAnyCodingKey: CodingKey {
    var stringValue: String
    var intValue: Int?
    init?(stringValue: String) { self.stringValue = stringValue; self.intValue = nil }
    init?(intValue: Int) { self.stringValue = String(intValue); self.intValue = intValue }
}

private struct LossySkipElement: Decodable {
    init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer() {
            if single.decodeNil()
                || (try? single.decode(Bool.self)) != nil
                || (try? single.decode(Int64.self)) != nil
                || (try? single.decode(Double.self)) != nil
                || (try? single.decode(String.self)) != nil {
                return
            }
        }
        if var unkeyed = try? decoder.unkeyedContainer() {
            while !unkeyed.isAtEnd {
                _ = try unkeyed.decode(LossySkipElement.self)
            }
            return
        }
        if let keyed = try? decoder.container(keyedBy: LossyAnyCodingKey.self) {
            for key in keyed.allKeys {
                _ = try keyed.decode(LossySkipElement.self, forKey: key)
            }
            return
        }
    }
}

private struct LossyDecodableArray<Element: Decodable>: Decodable {
    let elements: [Element]
    let totalCount: Int

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var decoded: [Element] = []
        var total = 0
        while !container.isAtEnd {
            total += 1
            if let value = try? container.decode(Element.self) {
                decoded.append(value)
            } else {
                _ = try container.decode(LossySkipElement.self)
            }
        }
        self.elements = decoded
        self.totalCount = total
    }
}

/// Shared resilient JSON decoding and corrupt-file quarantine helpers for local stores.
public enum ReChordPersistenceCodable {
    /// Decodes a JSON array element-by-element so a single malformed record does not discard
    /// the entire store. Returns `.corrupt` if the payload is not a valid JSON array or if
    /// every element in a non-empty array failed to decode.
    public static func decodeLossyArray<Element: Decodable & Sendable>(
        _ type: Element.Type = Element.self,
        from data: Data,
        decoder: JSONDecoder = JSONDecoder()
    ) -> PersistedDecodeResult<[Element]> {
        guard !data.isEmpty else { return .empty }
        do {
            let lossy = try decoder.decode(LossyDecodableArray<Element>.self, from: data)
            if lossy.totalCount > 0 && lossy.elements.isEmpty {
                return .corrupt
            }
            return .loaded(lossy.elements, droppedElements: max(0, lossy.totalCount - lossy.elements.count))
        } catch {
            return .corrupt
        }
    }

    /// Copies a corrupted file beside itself (`<stem>.corrupt-<timestamp>.<ext>`) once so
    /// user data is never silently lost before write-locking or recovery.
    @discardableResult
    public static func quarantineCorruptFile(at url: URL) -> URL? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return nil }
        let dir = url.deletingLastPathComponent()
        let ext = url.pathExtension
        let stem = url.deletingPathExtension().lastPathComponent
        // Avoid duplicating quarantine files on repeated launches if one already exists.
        if let siblings = try? fm.contentsOfDirectory(atPath: dir.path),
           siblings.contains(where: { $0.hasPrefix("\(stem).corrupt-") }) {
            return nil
        }
        let stamp = Int64(Date().timeIntervalSince1970)
        let backupName = ext.isEmpty ? "\(stem).corrupt-\(stamp)" : "\(stem).corrupt-\(stamp).\(ext)"
        let backupURL = dir.appendingPathComponent(backupName)
        do {
            try fm.copyItem(at: url, to: backupURL)
            return backupURL
        } catch {
            return nil
        }
    }

    /// Quarantines a corrupted `UserDefaults` blob under `<key>.corruptBackup` if not already backed up.
    public static func quarantineCorruptDefaultsBlob(_ data: Data, forKey key: String, in defaults: UserDefaults) {
        let backupKey = "\(key).corruptBackup"
        if defaults.data(forKey: backupKey) == nil {
            defaults.set(data, forKey: backupKey)
        }
    }
}
