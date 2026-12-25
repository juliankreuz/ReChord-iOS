// ReChordCore — Pure cleartext HTTP host policy (Android CleartextGuard.kt parity).
// Allows plain HTTP strictly for RFC 1918 LAN, Tailscale/CGNAT (100.64.0.0/10),
// loopback, link-local, and local-network hostnames with zero DNS lookups.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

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
        guard scheme == "http", let host = url.host else { return false }
        return isPrivateOrLocalHost(host)
    }

    /// Returns `true` when `rawHost` is a private LAN, Tailscale/CGNAT,
    /// loopback, link-local, or local-network hostname, using pure parsing with
    /// zero DNS lookups.
    public static func isPrivateOrLocalHost(_ rawHost: String) -> Bool {
        var trimmed = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("[") {
            trimmed.removeFirst()
        }
        if trimmed.hasSuffix("]") {
            trimmed.removeLast()
        }
        if let pct = trimmed.firstIndex(of: "%") {
            trimmed = String(trimmed[..<pct])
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
            if host.hasPrefix("::ffff:") {
                let tail = String(host.dropFirst("::ffff:".count))
                if let octets = parseIPv4Octets(tail) {
                    return isPrivateIPv4(octets)
                }
                if let octets = parseMappedIPv4Hex(tail) {
                    return isPrivateIPv4(octets)
                }
            }
            if host == "::1" || host == "0:0:0:0:0:0:0:1" {
                return true
            }
            guard let colon = host.firstIndex(of: ":") else { return false }
            let firstHex = String(host[..<colon])
            guard !firstHex.isEmpty, let first = UInt16(firstHex, radix: 16) else {
                return false
            }
            return (first & 0xFE00) == 0xFC00 || (first & 0xFFC0) == 0xFE80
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

        return localSuffixes.contains { host.hasSuffix($0) }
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

    private static func parseMappedIPv4Hex(_ tail: String) -> (Int, Int, Int, Int)? {
        let parts = tail.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        guard let hi = Int(parts[0], radix: 16), (0...0xFFFF).contains(hi),
              let lo = Int(parts[1], radix: 16), (0...0xFFFF).contains(lo) else {
            return nil
        }
        return ((hi >> 8) & 0xFF, hi & 0xFF, (lo >> 8) & 0xFF, lo & 0xFF)
    }
}
