// ReChordCore — Pure cleartext HTTP host policy (Android CleartextGuard.kt parity).
// Allows plain HTTP strictly for RFC 1918 LAN, Tailscale/CGNAT (100.64.0.0/10),
// loopback, link-local, and local-network hostnames with zero DNS lookups.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Darwin
import Foundation

public enum CleartextGuard: Sendable {
    public static let localSuffixes: [String] = [
        ".localhost",
        ".local",
        ".lan",
        ".home",
        ".home.arpa",
        ".internal",
        ".localdomain",
        ".ts.net",
    ]

    /// Returns `true` when `url` is HTTPS or targets a private/local/Tailscale host.
    public static func isAllowed(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        if scheme == "https" { return true }
        guard scheme == "http", let encodedHost = url.host(percentEncoded: true) else { return false }
        if encodedHost.contains("%") {
            // Under RFC 3986, literal `:` only appears in percent-encoded URL hosts for bracketed
            // IPv6 literals (never DNS reg-names, which must percent-encode `:`). Only permit a
            // single RFC 6874 `%25` zone delimiter after an IPv6 address prefix with no other `%`.
            guard let zoneRange = encodedHost.range(of: "%25") else { return false }
            let prefix = encodedHost[..<zoneRange.lowerBound]
            let zone = encodedHost[zoneRange.upperBound...]
            guard prefix.contains(":"),
                  !prefix.contains("%"),
                  !zone.contains("%") else {
                return false
            }
            return isPrivateOrLocalHost("\(prefix)%\(zone)")
        }
        return isPrivateOrLocalHost(encodedHost)
    }

    /// Upgrades cleartext `http://` URLs targeting public internet hosts to `https://`
    /// so iOS App Transport Security does not silently drop remote covers or assets,
    /// while leaving HTTPS and private/LAN hosts (`CleartextGuard.isAllowed`) untouched.
    public static func upgradingPublicHTTPToHTTPS(_ url: URL) -> URL {
        guard url.scheme?.lowercased() == "http",
              !isAllowed(url),
              var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url
        }
        comps.scheme = "https"
        return comps.url ?? url
    }

    /// Returns `true` when `rawHost` is a private LAN, Tailscale/CGNAT,
    /// loopback, link-local, or local-network hostname, using pure parsing with
    /// zero DNS lookups.
    public static func isPrivateOrLocalHost(_ rawHost: String) -> Bool {
        var trimmed = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        // Reject ASCII control characters (including NUL `\0` before C-string / inet_pton calls).
        if trimmed.unicodeScalars.contains(where: { $0.value <= 0x1F || $0.value == 0x7F }) {
            return false
        }
        if trimmed.hasPrefix("[") {
            trimmed.removeFirst()
        }
        if trimmed.hasSuffix("]") {
            trimmed.removeLast()
        }
        trimmed = trimmed.lowercased()

        let hadTrailingDot = trimmed.hasSuffix(".")
        while trimmed.hasSuffix(".") {
            trimmed.removeLast()
        }
        let host = trimmed
        guard !host.isEmpty else { return false }
        if host == "localhost" { return true }

        if let octets = parseIPv4Octets(host) {
            return isPrivateIPv4(octets)
        }

        if host.contains(":") {
            return isPrivateIPv6(host)
        }

        // Reject percent-encoded/zone characters in non-IPv6 hostnames.
        if host.contains("%") {
            return false
        }

        if !host.contains(".") {
            if hadTrailingDot { return false }
            // Reject integer/hex IP encodings (e.g. 134744072 or 0x08080808).
            let allAsciiDigits = host.unicodeScalars.allSatisfy { $0.value >= 48 && $0.value <= 57 }
            if allAsciiDigits || host.hasPrefix("0x") {
                return false
            }
            return true
        }

        return localSuffixes.contains { suffix in
            host.count > suffix.count && host.hasSuffix(suffix)
        }
    }

    private static func isPrivateIPv6(_ host: String) -> Bool {
        let addressPart: String
        if let pct = host.firstIndex(of: "%") {
            let prefix = host[..<pct]
            let zone = host[host.index(after: pct)...]
            // Only accept RFC 6874 zone IDs after a real IPv6 address prefix (`:` before `%`)
            // with non-empty RFC 6874 unreserved zone characters.
            guard prefix.contains(":"),
                  !zone.isEmpty,
                  zone.unicodeScalars.allSatisfy({ scalar in
                      (scalar.value >= 0x30 && scalar.value <= 0x39) // 0-9
                          || (scalar.value >= 0x61 && scalar.value <= 0x7A) // a-z
                          || scalar == "-" || scalar == "." || scalar == "_" || scalar == "~"
                  }) else {
                return false
            }
            addressPart = String(prefix)
        } else {
            addressPart = host
        }
        var addr = in6_addr()
        guard addressPart.withCString({ inet_pton(AF_INET6, $0, &addr) }) == 1 else {
            return false
        }
        let bytes: [UInt8] = withUnsafeBytes(of: &addr) { Array($0) }
        guard bytes.count == 16 else { return false }

        // Loopback ::1
        let prefix15Zero = bytes[0..<15].allSatisfy { $0 == 0 }
        if prefix15Zero && bytes[15] == 1 {
            return true
        }

        // IPv4-mapped ::ffff:0:0/96
        let prefix10Zero = bytes[0..<10].allSatisfy { $0 == 0 }
        if prefix10Zero && bytes[10] == 0xFF && bytes[11] == 0xFF {
            return isPrivateIPv4((Int(bytes[12]), Int(bytes[13]), Int(bytes[14]), Int(bytes[15])))
        }

        // Unique local fc00::/7 or link-local fe80::/10
        if (bytes[0] & 0xFE) == 0xFC {
            return true
        }
        if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80 {
            return true
        }
        return false
    }

    private static func isPrivateIPv4(_ octets: (Int, Int, Int, Int)) -> Bool {
        let (a, b, _, _) = octets
        return a == 127
            || a == 10
            || (a == 172 && (16...31).contains(b))
            || (a == 192 && b == 168)
            || (a == 169 && b == 254)
            || (a == 100 && (64...127).contains(b))
    }

    private static func parseIPv4Octets(_ host: String) -> (Int, Int, Int, Int)? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var values: [Int] = []
        values.reserveCapacity(4)
        for part in parts {
            guard !part.isEmpty, part.count <= 3,
                  part.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 }) else {
                return nil
            }
            if part.count > 1 && part.first == "0" {
                return nil
            }
            guard let value = Int(part), (0...255).contains(value) else {
                return nil
            }
            values.append(value)
        }
        return (values[0], values[1], values[2], values[3])
    }
}
