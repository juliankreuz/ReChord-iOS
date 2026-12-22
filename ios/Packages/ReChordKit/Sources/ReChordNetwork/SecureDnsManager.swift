// ReChordNetwork — Native iOS 18+ DNS-over-HTTPS (Secure DNS) manager via Apple Network.framework.
// Preserves single-App-ID sideloading (no NetworkExtension entitlements required).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Network
import os
import ReChordCore

/// Applies ReChord's Secure DNS (DoH) preference process-wide via `NWParameters.PrivacyContext.default`.
@MainActor
public final class SecureDnsManager {
    public static let shared = SecureDnsManager()

    private static let logger = Logger(subsystem: "com.rechord.app", category: "SecureDns")

    public private(set) var activeMode: SecureDnsMode = .off
    public private(set) var effectiveEndpointURL: URL?

    private init() {}

    /// Applies the selected `SecureDnsMode` and optional custom DoH endpoint URL to Apple's
    /// process-wide `NWParameters.PrivacyContext.default` (used by `URLSession` and `NWConnection`).
    /// Returns `true` if encrypted DNS is active, `false` when off or invalid custom URL.
    @discardableResult
    public func apply(mode: SecureDnsMode, customUrl: String) -> Bool {
        activeMode = mode
        let privacyContext = NWParameters.PrivacyContext.default

        guard let endpointURL = SecureDnsConfig.resolvedEndpointURL(mode: mode, customUrl: customUrl) else {
            effectiveEndpointURL = nil
            privacyContext.requireEncryptedNameResolution(false, fallbackResolver: nil)
            privacyContext.flushCache()
            Self.logger.info("Secure DNS disabled (mode=\(mode.rawValue, privacy: .public))")
            return false
        }

        let bootstrapEndpoints = Self.makeBootstrapEndpoints(for: mode.bootstrapIPs)
        let resolver = NWParameters.PrivacyContext.ResolverConfiguration.https(
            endpointURL,
            serverAddresses: bootstrapEndpoints
        )
        privacyContext.requireEncryptedNameResolution(true, fallbackResolver: resolver)
        privacyContext.flushCache()
        effectiveEndpointURL = endpointURL
        Self.logger.info(
            "Secure DNS active (mode=\(mode.rawValue, privacy: .public), host=\(endpointURL.host ?? "unknown", privacy: .public), bootstraps=\(bootstrapEndpoints.count))"
        )
        return true
    }

    /// Converts IPv4/IPv6 bootstrap IP literals into `NWEndpoint.hostPort(..., port: .https)` values.
    public nonisolated static func makeBootstrapEndpoints(for ipStrings: [String]) -> [NWEndpoint] {
        var endpoints: [NWEndpoint] = []
        endpoints.reserveCapacity(ipStrings.count)
        for raw in ipStrings {
            if let v4 = IPv4Address(raw) {
                endpoints.append(.hostPort(host: .ipv4(v4), port: .https))
            } else if let v6 = IPv6Address(raw) {
                endpoints.append(.hostPort(host: .ipv6(v6), port: .https))
            }
        }
        return endpoints
    }
}
