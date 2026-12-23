// ReChordNetwork — Native iOS 18+ DNS-over-HTTPS (Secure DNS) manager via Apple Network.framework.
// Preserves single-App-ID sideloading (no NetworkExtension entitlements required).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Network
import os
import ReChordCore
import Synchronization

/// Applies ReChord's Secure DNS (DoH) preference process-wide via `NWParameters.PrivacyContext.default`.
@MainActor
public final class SecureDnsManager {
    public static let shared = SecureDnsManager()

    private nonisolated static let logger = Logger(subsystem: "com.rechord.app", category: "SecureDns")
    private nonisolated static let applyQueue = DispatchQueue(
        label: "com.rechord.network.securedns",
        qos: .userInitiated
    )
    private nonisolated static let latestGeneration = Mutex(0)

    public private(set) var activeMode: SecureDnsMode = .off
    public private(set) var effectiveEndpointURL: URL?
    public private(set) var lastError: String?

    private var hasAppliedConfiguration = false

    private init() {}

    /// Applies the selected `SecureDnsMode` and optional custom DoH endpoint URL to Apple's
    /// process-wide `NWParameters.PrivacyContext.default` (used by `URLSession` and `NWConnection`).
    /// Returns `true` if encrypted DNS is active, `false` when off or invalid custom URL.
    @discardableResult
    public func apply(mode: SecureDnsMode, customUrl: String) -> Bool {
        let generation = Self.latestGeneration.withLock { value -> Int in
            value &+= 1
            return value
        }
        let endpointURL = SecureDnsConfig.resolvedEndpointURL(mode: mode, customUrl: customUrl)
        let invalidCustom = (mode == .custom && endpointURL == nil)
        let effectiveMode: SecureDnsMode = invalidCustom ? .off : mode

        // Avoid touching `NWParameters.PrivacyContext.default` on cold launch when system DNS is already active.
        if !hasAppliedConfiguration && endpointURL == nil {
            activeMode = effectiveMode
            effectiveEndpointURL = nil
            lastError = invalidCustom ? "Invalid custom Secure DNS URL (must be https:// with a valid host)." : nil
            hasAppliedConfiguration = true
            return false
        }

        let applied = Self.applyQueue.sync {
            Self.applyToPrivacyContextIfCurrent(
                generation: generation,
                mode: effectiveMode,
                endpointURL: endpointURL
            )
        }
        guard let applied else {
            return effectiveEndpointURL != nil
        }
        activeMode = applied ? effectiveMode : .off
        effectiveEndpointURL = applied ? endpointURL : nil
        lastError = invalidCustom ? "Invalid custom Secure DNS URL (must be https:// with a valid host)." : nil
        hasAppliedConfiguration = true
        return applied
    }

    /// Applies Secure DNS off `@MainActor` serialized onto `applyQueue` so rapid updates never race.
    @discardableResult
    public func applyAsync(mode: SecureDnsMode, customUrl: String) async -> Bool {
        let generation = Self.latestGeneration.withLock { value -> Int in
            value &+= 1
            return value
        }
        let endpointURL = SecureDnsConfig.resolvedEndpointURL(mode: mode, customUrl: customUrl)
        let invalidCustom = (mode == .custom && endpointURL == nil)
        let effectiveMode: SecureDnsMode = invalidCustom ? .off : mode

        if !hasAppliedConfiguration && endpointURL == nil {
            activeMode = effectiveMode
            effectiveEndpointURL = nil
            lastError = invalidCustom ? "Invalid custom Secure DNS URL (must be https:// with a valid host)." : nil
            hasAppliedConfiguration = true
            return false
        }

        hasAppliedConfiguration = true
        let applied: Bool? = await withCheckedContinuation { continuation in
            Self.applyQueue.async {
                let result = Self.applyToPrivacyContextIfCurrent(
                    generation: generation,
                    mode: effectiveMode,
                    endpointURL: endpointURL
                )
                continuation.resume(returning: result)
            }
        }

        guard let applied, Self.latestGeneration.withLock({ $0 }) == generation else {
            return effectiveEndpointURL != nil
        }
        activeMode = applied ? effectiveMode : .off
        effectiveEndpointURL = applied ? endpointURL : nil
        lastError = invalidCustom ? "Invalid custom Secure DNS URL (must be https:// with a valid host)." : nil
        hasAppliedConfiguration = true
        return applied
    }

    /// Returns `true` when `url` targets a LAN/loopback/local host or the custom DoH server itself
    /// and should bypass encrypted DoH via system DNS.
    public nonisolated static func shouldBypassSecureDns(for url: URL, customEndpointURL: URL? = nil) -> Bool {
        guard let host = url.host else { return true }
        return SecureDnsConfig.shouldBypassSecureDns(hostname: host, customDoHHost: customEndpointURL?.host)
    }

    nonisolated private static func applyToPrivacyContextIfCurrent(
        generation: Int,
        mode: SecureDnsMode,
        endpointURL: URL?
    ) -> Bool? {
        guard latestGeneration.withLock({ $0 }) == generation else {
            return nil
        }
        return applyToPrivacyContext(mode: mode, endpointURL: endpointURL)
    }

    nonisolated private static func applyToPrivacyContext(mode: SecureDnsMode, endpointURL: URL?) -> Bool {
        let privacyContext = NWParameters.PrivacyContext.default

        guard let endpointURL else {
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
        Self.logger.info(
            "Secure DNS active (mode=\(mode.rawValue, privacy: .public), host=\(endpointURL.host ?? "unknown", privacy: .private), bootstraps=\(bootstrapEndpoints.count))"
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
