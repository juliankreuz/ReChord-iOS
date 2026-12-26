// ReChordNetwork — Connection testing & single-service Sources helpers for WebDAV and SMB.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Network
import ReChordCore

public enum RemoteConnectionError: LocalizedError, Sendable {
    case invalidAddress
    case missingShare
    case httpStatus(Int)
    case timedOut
    case unreachable(String)

    public var errorDescription: String? {
        switch self {
        case .invalidAddress:
            return "Enter a valid server address."
        case .missingShare:
            return "Enter a share name."
        case .httpStatus(401), .httpStatus(403):
            return "Authentication failed. Check your username and password."
        case .httpStatus(let code):
            return "Server returned HTTP \(code)."
        case .timedOut:
            return "Connection timed out."
        case .unreachable(let reason):
            return reason.isEmpty ? "Unable to reach server." : reason
        }
    }
}

extension WebDAVClient {
    /// Probes a WebDAV server URL with a single `PROPFIND Depth: 1` call and returns a human-readable summary.
    public func testConnection(
        urlString rawURL: String,
        username: String,
        password: String
    ) async -> Result<String, Error> {
        let trimmed = Self.sanitizeBaseURL(rawURL)
        guard let url = URL(string: trimmed),
              Self.normalizedOrigin(for: url) != nil else {
            return .failure(RemoteConnectionError.invalidAddress)
        }
        do {
            let entries = try await listDirectory(
                at: url,
                username: username.trimmingCharacters(in: .whitespacesAndNewlines),
                password: password
            )
            let count = entries.count
            let label = count == 1 ? "Connected · 1 item" : "Connected · \(count) items"
            return .success(label)
        } catch let err as WebDAVError {
            switch err {
            case .invalidURL:
                return .failure(RemoteConnectionError.invalidAddress)
            case .httpStatus(let code):
                return .failure(RemoteConnectionError.httpStatus(code))
            case .parseFailed:
                return .failure(RemoteConnectionError.unreachable("Unexpected WebDAV response."))
            case .crossOriginRedirectBlocked:
                return .failure(RemoteConnectionError.unreachable("Blocked cross-origin redirect."))
            case .responseTooLarge:
                return .failure(RemoteConnectionError.unreachable("Directory response was too large."))
            }
        } catch {
            return .failure(RemoteConnectionError.unreachable(error.localizedDescription))
        }
    }
}

/// Native `Network.framework` TCP reachability tester for SMB shares (default TCP port 445 or custom `host:port`).
public enum SMBConnectionTester {
    public struct EndpointParts: Sendable, Equatable {
        public let host: String
        public let port: UInt16
    }

    /// Strips `smb://`, leading `\\` or `//`, embedded `user:pass@` userinfo, and any trailing `/share/path`.
    /// Returns the clean host (with optional `:port` or `[ipv6]:port`) safe for storage and display.
    public static func sanitizeHost(_ raw: String) -> String {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return "" }
        if cleaned.lowercased().hasPrefix("smb://") {
            cleaned = String(cleaned.dropFirst("smb://".count))
        }
        cleaned = cleaned.replacingOccurrences(of: "\\", with: "/")
        while cleaned.hasPrefix("/") {
            cleaned.removeFirst()
        }
        if let slashIdx = cleaned.firstIndex(of: "/") {
            cleaned = String(cleaned[..<slashIdx])
        }
        // Never allow embedded user:pass@ credentials to leak into persisted config or UI.
        if let atIdx = cleaned.lastIndex(of: "@") {
            cleaned = String(cleaned[cleaned.index(after: atIdx)...])
        }
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Parses `"nas.local"`, `"192.168.1.10:4445"`, `"smb://nas.local/Music"`, `"\\\\nas\\Music"`, or `"[fe80::1]:445"`.
    public static func parseEndpoint(_ raw: String) -> EndpointParts? {
        let cleaned = sanitizeHost(raw)
        guard !cleaned.isEmpty else { return nil }

        // Bracketed IPv6 literal: [::1] or [::1]:4445
        if cleaned.hasPrefix("["), let closeIdx = cleaned.firstIndex(of: "]") {
            let host = String(cleaned[cleaned.index(after: cleaned.startIndex)..<closeIdx])
            guard !host.isEmpty else { return nil }
            let remainder = cleaned[cleaned.index(after: closeIdx)...]
            if remainder.hasPrefix(":"), let port = UInt16(remainder.dropFirst()), port > 0 {
                return EndpointParts(host: host, port: port)
            }
            return EndpointParts(host: host, port: 445)
        }

        // Host:port (only when single colon, so bare IPv6 stays intact)
        let colons = cleaned.filter { $0 == ":" }.count
        if colons == 1, let colonIdx = cleaned.lastIndex(of: ":") {
            let host = String(cleaned[..<colonIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
            let portStr = String(cleaned[cleaned.index(after: colonIdx)...])
            guard !host.isEmpty, let port = UInt16(portStr), port > 0 else { return nil }
            return EndpointParts(host: host, port: port)
        }
        return EndpointParts(host: cleaned, port: 445)
    }

    public static func testConnection(
        host rawHost: String,
        share rawShare: String,
        timeoutSeconds: Double = 5.0
    ) async -> Result<String, Error> {
        let trimmedShare = rawShare.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedShare.isEmpty else {
            return .failure(RemoteConnectionError.missingShare)
        }
        guard let parts = parseEndpoint(rawHost),
              let nwPort = NWEndpoint.Port(rawValue: parts.port) else {
            return .failure(RemoteConnectionError.invalidAddress)
        }
        if ModuleSandboxPolicy.classifyHost(parts.host) == .alwaysBlocked {
            return .failure(RemoteConnectionError.invalidAddress)
        }

        let endpointHost = NWEndpoint.Host(parts.host)
        let connection = NWConnection(host: endpointHost, port: nwPort, using: .tcp)
        let probe = SMBProbeBox(connection: connection)
        let queue = DispatchQueue(label: "com.music.rechord.smb.probe")

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard probe.attach(continuation) else { return }

                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        probe.finish(.success("Reachable · \(parts.host):\(parts.port)/\(trimmedShare)"))
                    case .failed(let error):
                        probe.finish(.failure(RemoteConnectionError.unreachable(error.localizedDescription)))
                    case .cancelled:
                        probe.finish(.failure(RemoteConnectionError.timedOut))
                    case .waiting:
                        // Allow transient network interface transitions to recover until .ready, .failed, or timeout.
                        break
                    default:
                        break
                    }
                }

                connection.start(queue: queue)
                queue.asyncAfter(deadline: .now() + timeoutSeconds) {
                    probe.finish(.failure(RemoteConnectionError.timedOut))
                }
            }
        } onCancel: {
            probe.cancel()
        }
    }
}

private final class SMBProbeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var didFinish = false
    private var isCancelled = false
    private var continuation: CheckedContinuation<Result<String, Error>, Never>?
    let connection: NWConnection

    init(connection: NWConnection) {
        self.connection = connection
    }

    func attach(_ continuation: CheckedContinuation<Result<String, Error>, Never>) -> Bool {
        let earlyCancel: Bool
        lock.lock()
        if isCancelled && !didFinish {
            didFinish = true
            earlyCancel = true
        } else {
            self.continuation = continuation
            earlyCancel = false
        }
        lock.unlock()
        if earlyCancel {
            connection.stateUpdateHandler = nil
            connection.cancel()
            continuation.resume(returning: .failure(RemoteConnectionError.timedOut))
            return false
        }
        return true
    }

    func finish(_ result: Result<String, Error>) {
        let pending: CheckedContinuation<Result<String, Error>, Never>?
        lock.lock()
        if didFinish {
            pending = nil
        } else {
            didFinish = true
            pending = continuation
            continuation = nil
        }
        lock.unlock()
        guard let pending else { return }
        connection.stateUpdateHandler = nil
        connection.cancel()
        pending.resume(returning: result)
    }

    func cancel() {
        let pending: CheckedContinuation<Result<String, Error>, Never>?
        lock.lock()
        isCancelled = true
        if didFinish {
            pending = nil
        } else if let existing = continuation {
            didFinish = true
            pending = existing
            continuation = nil
        } else {
            pending = nil
        }
        lock.unlock()
        connection.stateUpdateHandler = nil
        connection.cancel()
        pending?.resume(returning: .failure(RemoteConnectionError.timedOut))
    }
}

extension RemoteLibraryStore {
    public var primaryWebDAV: RemoteServerConfig? {
        servers.first { $0.kind == .webdav }
    }

    public var primarySMB: RemoteServerConfig? {
        servers.first { $0.kind == .smb }
    }

    public func savePrimaryWebDAV(url: String, username: String, password: String) {
        let sanitizedURL = WebDAVClient.sanitizeBaseURL(url)
        let hostLabel = URL(string: sanitizedURL)?.host ?? sanitizedURL
        let existingId = primaryWebDAV?.id ?? "primary-webdav"
        let config = RemoteServerConfig(
            id: existingId,
            name: hostLabel.isEmpty ? "WebDAV" : hostLabel,
            kind: .webdav,
            baseURL: sanitizedURL,
            username: username.trimmingCharacters(in: .whitespacesAndNewlines),
            enabled: true
        )
        saveServer(config, password: password)
    }

    public func disconnectWebDAV() {
        for server in servers where server.kind == .webdav {
            removeServer(id: server.id)
        }
    }

    public func savePrimarySMB(
        host: String,
        share: String,
        basePath: String,
        username: String,
        password: String
    ) {
        let sanitizedHost = SMBConnectionTester.sanitizeHost(host)
        let trimmedShare = share.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedFolder = basePath.trimmingCharacters(in: .whitespacesAndNewlines)
        let display = trimmedShare.isEmpty ? sanitizedHost : "\(sanitizedHost)/\(trimmedShare)"
        let existingId = primarySMB?.id ?? "primary-smb"
        let config = RemoteServerConfig(
            id: existingId,
            name: display.isEmpty ? "SMB" : display,
            kind: .smb,
            baseURL: sanitizedHost,
            smbShare: trimmedShare,
            smbBasePath: trimmedFolder,
            username: username.trimmingCharacters(in: .whitespacesAndNewlines),
            enabled: true
        )
        saveServer(config, password: password)
    }

    public func disconnectSMB() {
        for server in servers where server.kind == .smb {
            removeServer(id: server.id)
        }
    }
}
