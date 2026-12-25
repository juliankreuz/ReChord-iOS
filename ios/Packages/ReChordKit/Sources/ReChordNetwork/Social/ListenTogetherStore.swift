import CryptoKit
import Foundation
import Observation
import ReChordCore
import Synchronization

/// Validates Listen Together server URLs, probes server health, and maintains a WebSocket sync session.
/// Never surfaces the built-in default server address in UI, placeholders, or logs (Android parity).
@MainActor
@Observable
public final class ListenTogetherStore {
    public static let codeLength: Int = 6
    static let fallbackDefaultServerEndpoint = "https://bitchord-listen-together.onrender.com"
    static let infoPlistServerKey = "RECHORD_LISTEN_TOGETHER_SERVER"
    static let customServerDefaultsKey = "rechord.party.customServerURL"
    static let nicknameDefaultsKey = "rechord.party.nickname"
    static let tokenCodeDefaultsKey = "rechord.party.tokenCode"
    static let tokenEndpointDefaultsKey = "rechord.party.tokenEndpoint"
    static let pseudonymSecretAccount = "rechord.party.pseudonymSecret"
    static let installDeviceIdAccount = "rechord.party.deviceId"
    static let guestUserIdAccount = "rechord.party.guestUserId"
    static let bearerTokenAccount = "rechord.party.token"
    static let codeAlphabet = Array("ABCDEFGHJKMNPQRSTUVWXYZ23456789")

    static var defaultServerEndpoint: String {
        if let raw = Bundle.main.object(forInfoDictionaryKey: infoPlistServerKey) as? String {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, case .valid = validateServerURL(trimmed) {
                return trimmed
            }
        }
        return fallbackDefaultServerEndpoint
    }

    public internal(set) var state: ListenTogetherConnectionState = .disconnected
    public internal(set) var party = PartySyncState()
    public internal(set) var clock = ServerClock()
    public internal(set) var lastError: String?

    /// Optional custom server URL configured by the user (empty means using the built-in default server).
    public var customServerURL: String {
        didSet {
            defaults.set(customServerURL, forKey: Self.customServerDefaultsKey)
        }
    }

    /// Saved listener nickname for creating or joining a party.
    public var nickname: String {
        didSet {
            defaults.set(nickname, forKey: Self.nicknameDefaultsKey)
        }
    }

    public internal(set) var serverHealth: PartyServerHealth = .unknown
    public internal(set) var serverConnectionState: PartyServerConnectionState = .checking
    public internal(set) var isHost: Bool = false
    public internal(set) var maxMembers: Int = 5
    public internal(set) var hostOnlyControls: Bool = false
    public internal(set) var partyAutoplayEnabled: Bool = false
    public internal(set) var partyMembers: [PartyMember] = []
    public internal(set) var recentActivity: [PartyActivityItem] = []

    /// Ephemeral invite-link server override for the current party session only (never persisted to `customServerURL`).
    public internal(set) var activeSessionServerURL: String?

    /// Active server endpoint used internally for WebSocket / health connections.
    public var serverURLString: String {
        get {
            if let sessionOverride = activeSessionServerURL?.trimmingCharacters(in: .whitespacesAndNewlines),
               !sessionOverride.isEmpty {
                return sessionOverride
            }
            let custom = customServerURL.trimmingCharacters(in: .whitespacesAndNewlines)
            return custom.isEmpty ? Self.defaultServerEndpoint : custom
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            customServerURL = Self.isDefaultEndpoint(trimmed) ? "" : trimmed
        }
    }

    public var inParty: Bool {
        (state == .connected || state == .connecting) && !party.roomCode.isEmpty
    }

    public var isConnected: Bool {
        inParty
    }

    struct TransportHandles: Sendable {
        var socketTask: URLSessionWebSocketTask?
        var receiveTask: Task<Void, Never>?
        var pingTask: Task<Void, Never>?
        var reconnectTask: Task<Void, Never>?
    }

    let transportHandles = Mutex(TransportHandles())
    let session: URLSession
    let webSocketSession: URLSession
    let defaults: UserDefaults
    let keychain: KeychainStore

    var activeTransportEndpoint: String?
    var activeBearerToken: String?
    var youMemberId: String?
    var lastPlaybackSeq: Int64 = -1
    var sessionGeneration: UInt64 = 0
    var pendingSessionRequestGeneration: UInt64 = 0
    var reconnectAttempt: Int = 0

    // In-memory fallbacks when Keychain is unavailable (e.g., headless macOS SwiftPM test runner).
    var cachedPseudonymSecret: Data?
    var cachedInstallDeviceId: String?
    var cachedGuestUserId: String?
    var cachedBearerToken: String?
    var cachedBearerTokenEndpoint: String?

    public init(
        session: URLSession? = nil,
        defaults: UserDefaults = .standard,
        keychainService: String = "com.music.rechord.ios.secrets"
    ) {
        if let session {
            self.session = session
            self.webSocketSession = session
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.httpShouldSetCookies = false
            cfg.httpCookieStorage = nil
            cfg.httpCookieAcceptPolicy = .never
            cfg.urlCache = nil
            cfg.timeoutIntervalForRequest = 15
            cfg.timeoutIntervalForResource = 30
            self.session = URLSession(configuration: cfg)

            let wsCfg = URLSessionConfiguration.ephemeral
            wsCfg.httpShouldSetCookies = false
            wsCfg.httpCookieStorage = nil
            wsCfg.httpCookieAcceptPolicy = .never
            wsCfg.urlCache = nil
            // Keep long-lived party sockets alive across 25s ping intervals and multi-hour sessions.
            wsCfg.timeoutIntervalForRequest = 60
            wsCfg.timeoutIntervalForResource = 604_800
            self.webSocketSession = URLSession(configuration: wsCfg)
        }
        self.defaults = defaults
        self.keychain = KeychainStore(service: keychainService)
        self.customServerURL = defaults.string(forKey: Self.customServerDefaultsKey) ?? ""
        self.nickname = defaults.string(forKey: Self.nicknameDefaultsKey) ?? ""
    }

    deinit {
        let handles = transportHandles.withLock { state -> TransportHandles in
            let old = state
            state = TransportHandles()
            return old
        }
        handles.reconnectTask?.cancel()
        handles.receiveTask?.cancel()
        handles.pingTask?.cancel()
        handles.socketTask?.cancel(with: .normalClosure, reason: nil)
    }

    public static func validateServerURL(_ raw: String) -> ListenTogetherURLValidation {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else {
            return .invalid("Server URL cannot be empty or contain whitespace.")
        }
        guard let comps = URLComponents(string: trimmed),
              let scheme = comps.scheme?.lowercased(),
              (scheme == "wss" || scheme == "ws" || scheme == "https" || scheme == "http"),
              let host = comps.host, !host.isEmpty else {
            return .invalid("Use a valid https:// or wss:// server address.")
        }
        if comps.user != nil || comps.password != nil {
            return .invalid("Server URL must not contain embedded credentials.")
        }
        if comps.query != nil || comps.fragment != nil {
            return .invalid("Server URL must not contain query parameters or fragments.")
        }
        if ModuleSandboxPolicy.classifyHost(host) == .alwaysBlocked {
            return .invalid("Server address is blocked by network policy.")
        }
        if (scheme == "ws" || scheme == "http") && !ModuleSandboxPolicy.isPrivateOrLocalHost(host) {
            return .invalid("Use https:// or wss:// for public servers (http:// and ws:// are only allowed on local networks).")
        }
        var normalized = comps
        normalized.scheme = (scheme == "https" || scheme == "wss") ? "wss" : "ws"
        guard let url = normalized.url else {
            return .invalid("Malformed server URL.")
        }
        return .valid(url)
    }

    static func httpBaseURL(from raw: String) -> URL? {
        guard case .valid(let wsURL) = validateServerURL(raw),
              var comps = URLComponents(url: wsURL, resolvingAgainstBaseURL: false) else {
            return nil
        }
        let lowerScheme = comps.scheme?.lowercased()
        if lowerScheme == "wss" { comps.scheme = "https" }
        if lowerScheme == "ws" { comps.scheme = "http" }
        while comps.path.hasSuffix("/") {
            comps.path.removeLast()
        }
        return comps.url
    }

    static func wsBaseURL(from raw: String) -> URL? {
        guard case .valid(let wsURL) = validateServerURL(raw),
              var comps = URLComponents(url: wsURL, resolvingAgainstBaseURL: false) else {
            return nil
        }
        while comps.path.hasSuffix("/") {
            comps.path.removeLast()
        }
        return comps.url
    }

    static func isDefaultEndpoint(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        if trimmed == defaultServerEndpoint { return true }
        guard let a = httpBaseURL(from: trimmed)?.absoluteString.lowercased(),
              let b = httpBaseURL(from: defaultServerEndpoint)?.absoluteString.lowercased() else {
            return false
        }
        return a == b
    }

    /// Generates an unambiguous 6-character party room code (omitting O/0/I/1/L).
    public static func generateRoomCode() -> String {
        String((0..<codeLength).map { _ in codeAlphabet.randomElement() ?? "R" })
    }

    /// Builds a shareable invite link for the active party (appending custom server only if user set one).
    public func inviteLink(for code: String) -> String {
        let clean = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let activeEndpoint: String
        if let transport = activeTransportEndpoint?.trimmingCharacters(in: .whitespacesAndNewlines),
           !transport.isEmpty {
            activeEndpoint = transport
        } else if let override = activeSessionServerURL?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !override.isEmpty {
            activeEndpoint = override
        } else {
            activeEndpoint = customServerURL.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !activeEndpoint.isEmpty, !Self.isDefaultEndpoint(activeEndpoint) else {
            return "rechord://party/\(clean)"
        }
        var comps = URLComponents()
        comps.scheme = "rechord"
        comps.host = "party"
        comps.path = "/\(clean)"
        comps.queryItems = [URLQueryItem(name: "server", value: activeEndpoint)]
        return comps.url?.absoluteString ?? "rechord://party/\(clean)"
    }

    // MARK: - Pseudonymous Identity & Token Persistence

    func loadOrCreatePseudonymSecret() -> Data {
        if let cached = cachedPseudonymSecret, cached.count >= 32 {
            return cached
        }
        if let stored = try? keychain.data(forAccount: Self.pseudonymSecretAccount), stored.count >= 32 {
            cachedPseudonymSecret = stored
            return stored
        }
        var bytes = [UInt8](repeating: 0, count: 32)
        for idx in bytes.indices {
            bytes[idx] = UInt8.random(in: 0...255)
        }
        let secret = Data(bytes)
        cachedPseudonymSecret = secret
        try? keychain.setData(secret, forAccount: Self.pseudonymSecretAccount)
        return secret
    }

    func loadOrCreateKeychainUUID(account: String, cache: ReferenceWritableKeyPath<ListenTogetherStore, String?>) -> String {
        if let cached = self[keyPath: cache], !cached.isEmpty {
            return cached
        }
        if let stored = try? keychain.string(forAccount: account), !stored.isEmpty {
            self[keyPath: cache] = stored
            return stored
        }
        let fresh = UUID().uuidString.lowercased()
        self[keyPath: cache] = fresh
        try? keychain.setString(fresh, forAccount: account)
        return fresh
    }

    func pseudonym(namespace: String, raw: String, serverBase: String) -> String {
        let key = SymmetricKey(data: loadOrCreatePseudonymSecret())
        let payload = Data("\(serverBase.lowercased())|\(namespace)|\(raw)".utf8)
        let digest = HMAC<SHA256>.authenticationCode(for: payload, using: key)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    func buildIdentityPayload(serverBase: URL, displayName: String, avatarURL: URL?) -> [String: Any] {
        let baseKey = serverBase.absoluteString
        let guestId = loadOrCreateKeychainUUID(account: Self.guestUserIdAccount, cache: \.cachedGuestUserId)
        let deviceId = loadOrCreateKeychainUUID(account: Self.installDeviceIdAccount, cache: \.cachedInstallDeviceId)
        var body: [String: Any] = [
            "userId": pseudonym(namespace: "user", raw: guestId, serverBase: baseKey),
            "deviceId": pseudonym(namespace: "device", raw: deviceId, serverBase: baseKey),
            "displayName": String(displayName.prefix(80)),
        ]
        if let avatarURL,
           let scheme = avatarURL.scheme?.lowercased(),
           (scheme == "https" || scheme == "http"),
           avatarURL.absoluteString.count <= 1000 {
            body["avatarUrl"] = avatarURL.absoluteString
        }
        return body
    }

    static func normalizedTokenEndpoint(from endpoint: String) -> String? {
        httpBaseURL(from: endpoint)?.absoluteString.lowercased()
    }

    static func isCancellationError(_ error: Error) -> Bool {
        if Task.isCancelled || error is CancellationError { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
    }

    func saveBearerToken(_ token: String, forCode code: String, endpoint: String) {
        let normalizedEndpoint = Self.normalizedTokenEndpoint(from: endpoint)
        activeBearerToken = token
        cachedBearerToken = token
        cachedBearerTokenEndpoint = normalizedEndpoint
        defaults.set(code.uppercased(), forKey: Self.tokenCodeDefaultsKey)
        if let normalizedEndpoint {
            defaults.set(normalizedEndpoint, forKey: Self.tokenEndpointDefaultsKey)
        } else {
            defaults.removeObject(forKey: Self.tokenEndpointDefaultsKey)
        }
        try? keychain.setString(token, forAccount: Self.bearerTokenAccount)
    }

    func savedBearerToken(forCode code: String, endpoint: String) -> String? {
        let expectedCode = code.uppercased()
        guard defaults.string(forKey: Self.tokenCodeDefaultsKey)?.uppercased() == expectedCode,
              let expectedEndpoint = Self.normalizedTokenEndpoint(from: endpoint) else {
            return nil
        }
        let storedEndpoint = cachedBearerTokenEndpoint ?? defaults.string(forKey: Self.tokenEndpointDefaultsKey)
        guard storedEndpoint == expectedEndpoint else {
            return nil
        }
        if let active = activeBearerToken, !active.isEmpty { return active }
        if let cached = cachedBearerToken, !cached.isEmpty { return cached }
        if let stored = try? keychain.string(forAccount: Self.bearerTokenAccount), !stored.isEmpty {
            cachedBearerToken = stored
            cachedBearerTokenEndpoint = storedEndpoint
            return stored
        }
        return nil
    }

    func clearBearerToken() {
        activeBearerToken = nil
        cachedBearerToken = nil
        cachedBearerTokenEndpoint = nil
        defaults.removeObject(forKey: Self.tokenCodeDefaultsKey)
        defaults.removeObject(forKey: Self.tokenEndpointDefaultsKey)
        try? keychain.remove(account: Self.bearerTokenAccount)
    }

    func candidateEndpoints(explicitServerURL: String? = nil) -> [String] {
        if let explicit = explicitServerURL?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            return [explicit]
        }
        let custom = customServerURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty && !Self.isDefaultEndpoint(custom) {
            return [custom, Self.defaultServerEndpoint]
        }
        return [Self.defaultServerEndpoint]
    }

    func parseServerError(statusCode: Int, data: Data) -> (code: String?, message: String) {
        if let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            let errCode = json["error"] as? String
            if let msg = json["message"] as? String, !msg.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return (errCode, msg)
            }
            if let errCode {
                return (errCode, friendlyMessage(forErrorCode: errCode, statusCode: statusCode))
            }
        }
        return (nil, friendlyMessage(forErrorCode: nil, statusCode: statusCode))
    }

    func friendlyMessage(forErrorCode code: String?, statusCode: Int) -> String {
        switch code {
        case "no_such_party": return "No party with that code."
        case "party_full": return "This party is full."
        case "bad_token": return "Your party session expired. Please rejoin."
        case "not_host": return "Only the host can do that."
        case "host_only": return "Only the host can control playback."
        case "rate_limited": return "Too many requests. Try again in a moment."
        default: break
        }
        switch statusCode {
        case 404: return "No party with that code."
        case 409: return "This party is full."
        case 401, 403: return "Your party session expired. Please rejoin."
        case 429: return "Too many requests. Try again in a moment."
        default: return "Party server error (HTTP \(statusCode))."
        }
    }

    func friendlyNetworkError(_ error: Error, isCustomServer: Bool) -> String {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost:
                return "You appear to be offline. Check your internet connection and try again."
            case .timedOut:
                return isCustomServer
                    ? "The custom party server timed out. Try again in a moment."
                    : "The party server is waking up or timed out. Try again in a moment."
            case .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost:
                return isCustomServer
                    ? "Couldn't reach the custom party server. Check its address and try again."
                    : "Couldn't reach the party server. Check your internet connection and try again."
            default:
                break
            }
        }
        return isCustomServer
            ? "Couldn't connect to the custom party server."
            : "Couldn't connect to the party server. Please try again."
    }

    // MARK: - Health Probe

    /// Probes `/healthz` on the supplied server URL and returns `(isOnline, latencyMs)`.
    public func probeHealthWithLatency(urlString: String, timeoutSeconds: TimeInterval = 6.0) async -> (isOnline: Bool, latencyMs: Int) {
        guard let httpBase = Self.httpBaseURL(from: urlString) else {
            return (false, 0)
        }
        let healthURL = httpBase.appendingPathComponent("healthz")

        var req = URLRequest(url: healthURL)
        req.httpMethod = "GET"
        req.timeoutInterval = max(1.0, timeoutSeconds)

        let started = Date()
        do {
            let (_, response) = try await session.data(for: req)
            let elapsedMs = ReChordSafeMath.safeRoundedInt(Date().timeIntervalSince(started) * 1000.0, min: 1, max: 600_000, default: 1)
            if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                return (true, elapsedMs)
            }
            return (false, elapsedMs)
        } catch {
            return (false, 0)
        }
    }

    /// Refreshes top-of-screen server health and custom-server fallback status.
    @discardableResult
    public func refreshServerStatus(timeoutSeconds: TimeInterval = 6.0) async -> PartyServerConnectionState {
        serverHealth = .checking
        serverConnectionState = .checking
        let custom = customServerURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty && !Self.isDefaultEndpoint(custom) {
            let customProbe = await probeHealthWithLatency(urlString: custom, timeoutSeconds: timeoutSeconds)
            if customProbe.isOnline {
                serverHealth = .online(latencyMs: customProbe.latencyMs, isFallback: false)
                serverConnectionState = .customOnline(latencyMs: customProbe.latencyMs)
                return serverConnectionState
            }
            let defaultProbe = await probeHealthWithLatency(urlString: Self.defaultServerEndpoint, timeoutSeconds: timeoutSeconds)
            if defaultProbe.isOnline {
                serverHealth = .online(latencyMs: defaultProbe.latencyMs, isFallback: true)
                serverConnectionState = .customFallback(latencyMs: defaultProbe.latencyMs)
                return serverConnectionState
            }
            serverHealth = .offline
            serverConnectionState = .offline
            return serverConnectionState
        }

        let defaultProbe = await probeHealthWithLatency(urlString: Self.defaultServerEndpoint, timeoutSeconds: timeoutSeconds)
        if defaultProbe.isOnline {
            serverHealth = .online(latencyMs: defaultProbe.latencyMs, isFallback: false)
            serverConnectionState = .defaultOnline(latencyMs: defaultProbe.latencyMs)
        } else {
            serverHealth = .offline
            serverConnectionState = .offline
        }
        return serverConnectionState
    }

    /// Updates or clears the custom server URL and re-checks connectivity.
    @discardableResult
    public func setCustomServerURL(_ raw: String) async -> PartyServerConnectionState {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || Self.isDefaultEndpoint(trimmed) {
            customServerURL = ""
            lastError = nil
            return await refreshServerStatus()
        }
        if case .invalid(let reason) = Self.validateServerURL(trimmed) {
            lastError = reason
            return .offline
        }
        customServerURL = trimmed
        lastError = nil
        return await refreshServerStatus(timeoutSeconds: 6.0)
    }
}
