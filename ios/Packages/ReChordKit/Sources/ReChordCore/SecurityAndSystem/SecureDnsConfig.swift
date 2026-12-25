// ReChordCore — Pure DNS-over-HTTPS (Secure DNS) configuration, validation, and local-host bypass rules.
// Aligned with upstream ReChord v1.31.0 SecureDns.kt.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Built-in DNS-over-HTTPS (DoH) provider options matching Android `SecureDnsMode`.
public enum SecureDnsMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case off
    case cloudflare
    case google
    case quad9
    case adguard
    case custom

    public var id: String { rawValue }

    /// Built-in DoH endpoint URL string, or `nil` for `.off` and `.custom`.
    public var endpointURLString: String? {
        switch self {
        case .off, .custom:
            return nil
        case .cloudflare:
            return "https://cloudflare-dns.com/dns-query"
        case .google:
            return "https://dns.google/dns-query"
        case .quad9:
            return "https://dns.quad9.net/dns-query"
        case .adguard:
            return "https://dns.adguard-dns.com/dns-query"
        }
    }

    /// Bootstrap IP literals (IPv4 + IPv6) so DoH resolves even on networks blocking port-53 DNS.
    public var bootstrapIPs: [String] {
        switch self {
        case .off, .custom:
            return []
        case .cloudflare:
            return ["1.1.1.1", "1.0.0.1", "2606:4700:4700::1111", "2606:4700:4700::1001"]
        case .google:
            return ["8.8.8.8", "8.8.4.4", "2001:4860:4860::8888", "2001:4860:4860::8844"]
        case .quad9:
            return ["9.9.9.9", "149.112.112.112", "2620:fe::fe", "2620:fe::9"]
        case .adguard:
            return ["94.140.14.14", "94.140.15.15", "2a10:50c0::ad1:ff", "2a10:50c0::ad2:ff"]
        }
    }

    public var displayName: String {
        switch self {
        case .off: return "Off"
        case .cloudflare: return "Cloudflare"
        case .google: return "Google"
        case .quad9: return "Quad9"
        case .adguard: return "AdGuard"
        case .custom: return "Custom"
        }
    }

    public var subtitle: String {
        switch self {
        case .off: return "Use system DNS"
        case .cloudflare: return "1.1.1.1 · cloudflare-dns.com"
        case .google: return "8.8.8.8 · dns.google"
        case .quad9: return "9.9.9.9 · dns.quad9.net"
        case .adguard: return "94.140.14.14 · dns.adguard-dns.com"
        case .custom: return "Custom HTTPS DoH endpoint"
        }
    }

    /// Parses either lowercase Swift rawValue or uppercase Android enum name (e.g. `"CLOUDFLARE"`).
    public static func fromStored(_ raw: String?) -> SecureDnsMode {
        guard let raw, !raw.isEmpty else { return .off }
        return SecureDnsMode(rawValue: raw.lowercased()) ?? .off
    }
}

/// Pure validation and LAN-bypass helpers for Secure DNS (RFC 8484 DoH).
public enum SecureDnsConfig: Sendable {
    private static let localSuffixes: [String] = [
        ".localhost",
        ".local",
        ".lan",
        ".home",
        ".home.arpa",
        ".internal",
        ".localdomain",
    ]

    /// Validates and normalizes a user-provided DoH endpoint URL.
    /// Requires `https://`, a non-empty host, no whitespace, and no embedded credentials (userinfo).
    /// Returns `nil` when invalid.
    public static func normalizeCustomURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains(where: { $0.isWhitespace }) else {
            return nil
        }
        guard let components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "https",
              let host = components.host,
              !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        // Reject embedded credentials (https://user:pass@host/dns-query)
        if components.user != nil || components.password != nil {
            return nil
        }
        return components.url
    }

    /// Resolves the effective HTTPS DoH URL for a `(mode, customUrl)` pair, or `nil` when inactive/invalid.
    public static func resolvedEndpointURL(mode: SecureDnsMode, customUrl: String) -> URL? {
        switch mode {
        case .off:
            return nil
        case .custom:
            return normalizeCustomURL(customUrl)
        case .cloudflare, .google, .quad9, .adguard:
            return mode.endpointURLString.flatMap(URL.init(string:))
        }
    }

    /// Returns `true` when `hostname` should bypass DoH and resolve via system DNS:
    /// IP literals, loopback/local/LAN suffixes, single-label LAN names, RFC 1918/4193 literals,
    /// or the custom DoH server's own hostname (preventing recursive lookups).
    public static func shouldBypassSecureDns(hostname: String, customDoHHost: String? = nil) -> Bool {
        var normalized = hostname.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while normalized.hasSuffix(".") {
            normalized.removeLast()
        }
        if normalized.isEmpty { return true }
        if isIPLiteral(normalized) { return true }
        if normalized == "localhost" { return true }
        if localSuffixes.contains(where: { normalized.hasSuffix($0) }) { return true }
        if !normalized.contains(".") { return true }
        if let customHost = customDoHHost {
            var normCustom = customHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            while normCustom.hasSuffix(".") {
                normCustom.removeLast()
            }
            if !normCustom.isEmpty && normalized == normCustom {
                return true
            }
        }
        return false
    }

    /// True if `host` is a strict IPv4 or IPv6 literal (including bracketed IPv6 and optional link-local zone ID).
    public static func isIPLiteral(_ host: String) -> Bool {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped: String
        if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") && trimmed.count >= 2 {
            stripped = String(trimmed.dropFirst().dropLast())
        } else {
            stripped = trimmed
        }
        guard !stripped.isEmpty else { return false }

        var ipv4 = in_addr()
        if inet_pton(AF_INET, stripped, &ipv4) == 1 {
            return true
        }

        let ipv6Candidate: String
        if let zoneIndex = stripped.firstIndex(of: "%") {
            ipv6Candidate = String(stripped[..<zoneIndex])
        } else {
            ipv6Candidate = stripped
        }
        guard !ipv6Candidate.isEmpty else { return false }
        var ipv6 = in6_addr()
        if inet_pton(AF_INET6, ipv6Candidate, &ipv6) == 1 {
            return true
        }
        return false
    }
}
