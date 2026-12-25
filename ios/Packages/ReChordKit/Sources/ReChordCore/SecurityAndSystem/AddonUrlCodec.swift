// ReChordCore — Portable add-on share blob / share link codec (Android v1.32.4 AddonUrlCodec parity).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation

/// Encodes and decodes portable add-on share blobs and share links.
///
/// Accepts raw JSON (`{"url":"..."}` / `{"baseUrl":"..."}`), standard or URL-safe base64
/// (padded or unpadded), and share links carrying the blob in `rechord-addon://`,
/// `bitchord-addon://`, `#<blob>`, or `?c=<blob>`. Plain URLs pass through `resolve(_:)`
/// unchanged, and non-`http(s)` decoded URLs are rejected.
public enum AddonUrlCodec {
    private static let sharePrefixes = ["rechord-addon://", "bitchord-addon://"]

    /// Unpadded base64url encoding of `{"url":"<trimmed>"}`, or `""` for invalid/non-HTTP URLs.
    public static func encode(_ baseUrl: String) -> String {
        let trimmed = baseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidHttpURL(trimmed),
              let payloadData = try? JSONSerialization.data(withJSONObject: ["url": trimmed], options: []) else {
            return ""
        }
        return payloadData.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Convenience share link using `rechord-addon://<blob>`.
    public static func encodeShareLink(_ baseUrl: String) -> String {
        let blob = encode(baseUrl)
        guard !blob.isEmpty else { return "" }
        return "rechord-addon://\(blob)"
    }

    /// Decodes a share blob, share link, or JSON snippet into an `http(s)` URL string,
    /// or returns `nil` when `raw` is a plain URL or not a valid share payload.
    public static func decode(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("{") {
            return extractHttpURL(trimmed)
        }
        for candidate in extractPayloadCandidates(trimmed) {
            if let resolved = decodeBase64Payload(candidate) {
                return resolved
            }
        }
        return nil
    }

    /// Returns the decoded URL if `raw` is a valid share blob/link/JSON snippet, otherwise `raw`.
    public static func resolve(_ raw: String) -> String {
        decode(raw) ?? raw
    }

    private static func extractPayloadCandidates(_ trimmed: String) -> [String] {
        var out: [String] = []
        let lower = trimmed.lowercased()
        if let prefix = sharePrefixes.first(where: { lower.hasPrefix($0) }) {
            let rest = String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            if let q = extractQueryParamC(rest) {
                out.append(q)
            }
            if let hashIdx = rest.firstIndex(of: "#") {
                let fragment = String(rest[rest.index(after: hashIdx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !fragment.isEmpty { out.append(fragment) }
            }
            let beforeQuery = rest.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? rest
            let beforeHash = beforeQuery.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? beforeQuery
            let body = beforeHash.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if !body.isEmpty { out.append(body) }
            return out
        }

        if trimmed.contains("://") {
            if let q = extractQueryParamC(trimmed) {
                out.append(q)
            }
            if let hashIdx = trimmed.firstIndex(of: "#") {
                let fragment = String(trimmed[trimmed.index(after: hashIdx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !fragment.isEmpty { out.append(fragment) }
            }
            return out
        }

        if trimmed.hasPrefix("#") {
            let bareFragment = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
            if !bareFragment.isEmpty { out.append(bareFragment) }
            return out
        }

        out.append(trimmed)
        return out
    }

    private static func extractQueryParamC(_ input: String) -> String? {
        guard let qIdx = input.firstIndex(of: "?") else { return nil }
        let afterQ = String(input[input.index(after: qIdx)...])
        let query = afterQ.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? afterQ
        guard !query.isEmpty else { return nil }
        for pair in query.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { continue }
            if parts[0].lowercased() == "c" {
                let value = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty { return value }
            }
        }
        return nil
    }

    private static func decodeBase64Payload(_ candidate: String) -> String? {
        let unescaped = decodePercentEscapes(candidate)
        let compact = unescaped
            .filter { !$0.isWhitespace }
            .trimmingCharacters(in: CharacterSet(charactersIn: "="))
        guard !compact.isEmpty, compact.count % 4 != 1 else { return nil }
        let isValidBase64Chars = compact.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 0x41 && v <= 0x5A) // A-Z
                || (v >= 0x61 && v <= 0x7A) // a-z
                || (v >= 0x30 && v <= 0x39) // 0-9
                || v == 0x2B || v == 0x2F || v == 0x5F || v == 0x2D // + / _ -
        }
        guard isValidBase64Chars else { return nil }

        let standard = compact
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let padded: String
        switch standard.count % 4 {
        case 2: padded = standard + "=="
        case 3: padded = standard + "="
        default: padded = standard
        }
        guard let data = Data(base64Encoded: padded),
              let decoded = String(data: data, encoding: .utf8) else {
            return nil
        }
        return extractHttpURL(decoded)
    }

    /// Decodes `%XX` byte escapes without converting literal base64 `+` characters into spaces.
    private static func decodePercentEscapes(_ input: String) -> String {
        guard input.contains("%") else { return input }
        let bytes = Array(input.utf8)
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var i = 0
        while i < bytes.count {
            if bytes[i] == 0x25, i + 2 < bytes.count,
               let hi = hexNibble(bytes[i + 1]),
               let lo = hexNibble(bytes[i + 2]) {
                out.append((hi << 4) | lo)
                i += 3
                continue
            }
            out.append(bytes[i])
            i += 1
        }
        return String(bytes: out, encoding: .utf8) ?? input
    }

    private static func hexNibble(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: return byte - 0x30
        case 0x41...0x46: return byte - 0x41 + 10
        case 0x61...0x66: return byte - 0x61 + 10
        default: return nil
        }
    }

    private static func isValidHttpURL(_ candidate: String) -> Bool {
        guard !candidate.isEmpty,
              let parsed = URL(string: candidate),
              let scheme = parsed.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = parsed.host, !host.isEmpty,
              parsed.user == nil,
              parsed.password == nil else {
            return false
        }
        return true
    }

    private static func extractHttpURL(_ jsonText: String) -> String? {
        guard let data = jsonText.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] else {
            return nil
        }
        let primary = (obj["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = (obj["baseUrl"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = (primary?.isEmpty == false ? primary : nil)
            ?? (fallback?.isEmpty == false ? fallback : nil)
        guard let candidate, isValidHttpURL(candidate) else {
            return nil
        }
        return candidate
    }
}
