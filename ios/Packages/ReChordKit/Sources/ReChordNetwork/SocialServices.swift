// ReChordNetwork — ListenBrainz Scrobbling Outbox & Listen Together WebSocket + ServerClock sync.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import CryptoKit
import Foundation
import Observation
import ReChordCore
import Synchronization

// MARK: - ListenBrainz Scrobbling + Durable Retry Outbox

public struct PendingScrobble: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let artist: String
    public let track: String
    public let album: String?
    public let durationSeconds: Int?
    public let listenedAtSeconds: Int64
    public var retryCount: Int
    public var nextRetryAtEpochSeconds: Int64?

    public init(
        id: String = UUID().uuidString,
        artist: String,
        track: String,
        album: String? = nil,
        durationSeconds: Int? = nil,
        listenedAtSeconds: Int64,
        retryCount: Int = 0,
        nextRetryAtEpochSeconds: Int64? = nil
    ) {
        self.id = id
        self.artist = artist
        self.track = track
        self.album = album
        self.durationSeconds = durationSeconds
        self.listenedAtSeconds = listenedAtSeconds
        self.retryCount = retryCount
        self.nextRetryAtEpochSeconds = nextRetryAtEpochSeconds
    }
}

public enum ScrobbleSubmissionOutcome: Sendable, Equatable {
    case accepted
    case unauthorized
    case retryableFailure(Int)
    case permanentFailure(Int)

    public static func classify(httpStatus: Int) -> ScrobbleSubmissionOutcome {
        switch httpStatus {
        case 200...299: return .accepted
        case 401, 403: return .unauthorized
        case 429, 500...599, -1: return .retryableFailure(httpStatus)
        default: return .permanentFailure(httpStatus)
        }
    }
}

public actor ListenBrainzClient {
    public static let shared = ListenBrainzClient()
    public static let submitEndpoint = URL(string: "https://api.listenbrainz.org/1/submit-listens")
    private static let tokenKeychainAccount = "rechord.listenbrainz.token"
    private static let minListenTimestamp: Int64 = 1_033_430_400

    private let session: URLSession
    private let keychain: KeychainStore
    private let outboxURL: URL
    private var outbox: [PendingScrobble] = []
    private var isFlushing = false
    private var writesLocked = false

    public init(
        session: URLSession? = nil,
        outboxURL: URL? = nil,
        keychainService: String = "com.rechord.app.keychain"
    ) {
        self.keychain = KeychainStore(service: keychainService)
        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.httpShouldSetCookies = false
            cfg.httpCookieStorage = nil
            cfg.urlCache = nil
            cfg.timeoutIntervalForRequest = 10
            cfg.timeoutIntervalForResource = 20
            self.session = URLSession(configuration: cfg)
        }
        if let outboxURL {
            self.outboxURL = outboxURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            let dir = appSupport.appendingPathComponent("ReChord/Scrobble", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            self.outboxURL = dir.appendingPathComponent("listenbrainz_outbox.json")
        }
        if FileManager.default.fileExists(atPath: self.outboxURL.path) {
            if let data = try? Data(contentsOf: self.outboxURL) {
                switch ReChordPersistenceCodable.decodeLossyArray(PendingScrobble.self, from: data) {
                case .empty:
                    self.outbox = []
                case .loaded(let decoded, let dropped):
                    if dropped > 0 {
                        ReChordPersistenceCodable.quarantineCorruptFile(at: self.outboxURL)
                    }
                    self.outbox = decoded
                case .corrupt:
                    ReChordPersistenceCodable.quarantineCorruptFile(at: self.outboxURL)
                    self.writesLocked = true
                    self.outbox = []
                }
            } else {
                ReChordPersistenceCodable.quarantineCorruptFile(at: self.outboxURL)
                self.writesLocked = true
            }
        }
    }

    public func isOutboxWriteLocked() -> Bool { writesLocked }

    public func savedToken() -> String {
        (try? keychain.string(forAccount: Self.tokenKeychainAccount)) ?? ""
    }

    public func hasSavedToken() -> Bool {
        !savedToken().isEmpty
    }

    public func setToken(_ token: String?) {
        let trimmed = token?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            try? keychain.remove(account: Self.tokenKeychainAccount)
        } else {
            try? keychain.setString(trimmed, forAccount: Self.tokenKeychainAccount)
        }
    }

    public func pendingCount() -> Int { outbox.count }

    /// Builds a standards-compliant ListenBrainz JSON submission body (`playing_now` or `single`).
    public static func buildPayloadData(
        listenType: String,
        artist: String,
        track: String,
        album: String?,
        durationSeconds: Int?,
        listenedAtSeconds: Int64?
    ) throws -> Data {
        var additional: [String: Any] = [
            "submission_client": "ReChord",
            "submission_client_version": "1.0.0-ios",
        ]
        if let dur = durationSeconds, dur > 0 {
            additional["duration_ms"] = dur * 1000
        }
        var meta: [String: Any] = [
            "artist_name": artist,
            "track_name": track,
            "additional_info": additional,
        ]
        if let album, !album.isEmpty {
            meta["release_name"] = album
        }
        var item: [String: Any] = ["track_metadata": meta]
        if let ts = listenedAtSeconds {
            let safeTs = ts >= minListenTimestamp ? ts : Int64(Date().timeIntervalSince1970)
            item["listened_at"] = safeTs
        }
        let root: [String: Any] = [
            "listen_type": listenType,
            "payload": [item],
        ]
        return try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys])
    }

    public func submitPlayingNow(song: Song) async -> Bool {
        let token = savedToken()
        guard !token.isEmpty else { return false }
        let dur = song.durationSeconds.flatMap {
            ($0.isFinite && $0 > 0) ? ReChordSafeMath.safeRoundedInt($0, min: 1, max: 86_400) : nil
        }
        guard let body = try? Self.buildPayloadData(
            listenType: "playing_now",
            artist: song.artist,
            track: song.title,
            album: song.albumName,
            durationSeconds: dur,
            listenedAtSeconds: nil
        ) else {
            return false
        }
        let status = await post(token: token, body: body)
        return (200...299).contains(status)
    }

    public func enqueueAndSubmit(song: Song, startedAt: Date) async -> ScrobbleSubmissionOutcome {
        let safeDur = song.durationSeconds.flatMap {
            ($0.isFinite && $0 > 0) ? ReChordSafeMath.safeRoundedInt($0, min: 1, max: 86_400) : nil
        }
        let startedEpoch = ReChordSafeMath.safeInt64(startedAt.timeIntervalSince1970, min: 0, max: Int64.max, default: 0)
        let entry = PendingScrobble(
            artist: song.artist,
            track: song.title,
            album: song.albumName,
            durationSeconds: safeDur,
            listenedAtSeconds: startedEpoch
        )
        let outcome = await submitSingle(entry)
        if case .retryableFailure = outcome {
            outbox.append(entry)
            saveOutbox()
        }
        return outcome
    }

    public func flushOutbox(ignoreBackoff: Bool = false) async -> Int {
        guard !isFlushing, !outbox.isEmpty else { return 0 }
        isFlushing = true
        defer { isFlushing = false }

        let snapshot = outbox
        var delivered = 0
        flushLoop: for item in snapshot {
            let nowEpoch = ReChordSafeMath.safeInt64(Date().timeIntervalSince1970, min: 0, max: Int64.max, default: 0)
            if !ignoreBackoff, let nextRetry = item.nextRetryAtEpochSeconds, nextRetry > nowEpoch {
                continue
            }
            let outcome = await submitSingle(item)
            guard let idx = outbox.firstIndex(where: { $0.id == item.id }) else {
                continue
            }
            switch outcome {
            case .accepted:
                outbox.remove(at: idx)
                delivered += 1
            case .unauthorized:
                break flushLoop
            case .retryableFailure:
                let nextRetryCount = outbox[idx].retryCount + 1
                if nextRetryCount >= 8 {
                    outbox.remove(at: idx)
                } else {
                    let backoffSeconds = min(Int64(3600), Int64(1 << min(nextRetryCount, 10)) * 15)
                    let retryNow = ReChordSafeMath.safeInt64(Date().timeIntervalSince1970, min: 0, max: Int64.max, default: 0)
                    outbox[idx].retryCount = nextRetryCount
                    outbox[idx].nextRetryAtEpochSeconds = ReChordSafeMath.saturatingAdd(retryNow, backoffSeconds)
                }
            case .permanentFailure:
                outbox.remove(at: idx)
            }
        }
        saveOutbox()
        return delivered
    }

    private func submitSingle(_ item: PendingScrobble) async -> ScrobbleSubmissionOutcome {
        let token = savedToken()
        guard !token.isEmpty else { return .unauthorized }
        guard let body = try? Self.buildPayloadData(
            listenType: "single",
            artist: item.artist,
            track: item.track,
            album: item.album,
            durationSeconds: item.durationSeconds,
            listenedAtSeconds: item.listenedAtSeconds
        ) else {
            return .permanentFailure(400)
        }
        let status = await post(token: token, body: body)
        return ScrobbleSubmissionOutcome.classify(httpStatus: status)
    }

    private func post(token: String, body: Data) async -> Int {
        guard let url = Self.submitEndpoint else { return -1 }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("Token \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = body
        do {
            let (_, response) = try await session.data(for: req)
            return (response as? HTTPURLResponse)?.statusCode ?? -1
        } catch {
            return -1
        }
    }

    private func saveOutbox() {
        guard !writesLocked else { return }
        guard let data = try? JSONEncoder().encode(outbox) else { return }
        try? data.write(to: outboxURL, options: .atomic)
    }
}

// MARK: - Listen Together ServerClock & WebSocket Sync Client

/// NTP-style monotonic server clock estimator keeping party playback synchronized within ~30ms.
public struct ServerClock: Sendable, Equatable {
    public private(set) var offsetMs: Double = 0
    public private(set) var bestRttMs: Double = .infinity
    public private(set) var sampleCount: Int = 0

    public init() {}

    /// Incorporates one ping/pong exchange (`t0` client send, `serverTimeMs`, `t1` client receive).
    public mutating func recordSample(clientSendMs: Double, serverTimeMs: Double, clientReceiveMs: Double) {
        let rtt = max(0, clientReceiveMs - clientSendMs)
        let midpoint = clientSendMs + rtt / 2.0
        let sampleOffset = serverTimeMs - midpoint
        sampleCount += 1

        if sampleCount == 1 || rtt <= bestRttMs {
            bestRttMs = rtt
            offsetMs = sampleOffset
        } else {
            // Exponentially smooth higher-RTT samples so occasional jitter never pulls the clock off
            offsetMs = offsetMs * 0.85 + sampleOffset * 0.15
        }
    }

    public func estimatedServerTimeMs(clientNowMs: Double) -> Double {
        clientNowMs + offsetMs
    }

    /// Computes where this device should be right now given a party anchor `(positionMs, serverTimeMs, isPlaying)`.
    public func expectedPositionMs(
        anchorPositionMs: Double,
        anchorServerTimeMs: Double,
        isPlaying: Bool,
        clientNowMs: Double
    ) -> Double {
        guard isPlaying else { return max(0, anchorPositionMs) }
        let elapsed = max(0, estimatedServerTimeMs(clientNowMs: clientNowMs) - anchorServerTimeMs)
        return max(0, anchorPositionMs + elapsed)
    }
}

public enum ListenTogetherURLValidation: Sendable, Equatable {
    case valid(URL)
    case invalid(String)
}

public enum ListenTogetherConnectionState: String, Sendable, Equatable {
    case disconnected
    case connecting
    case connected
    case error
}

public struct PartyMember: Identifiable, Sendable, Equatable {
    public let id: String
    public var name: String
    public var isHost: Bool
    public var avatarURL: URL?

    public init(id: String = UUID().uuidString, name: String, isHost: Bool = false, avatarURL: URL? = nil) {
        self.id = id
        self.name = name
        self.isHost = isHost
        self.avatarURL = avatarURL
    }
}

public struct PartyActivityItem: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let message: String
    public let timestamp: Date

    public init(id: UUID = UUID(), message: String, timestamp: Date = Date()) {
        self.id = id
        self.message = message
        self.timestamp = timestamp
    }
}

public struct PartyPreview: Sendable, Equatable {
    public let code: String
    public let hostName: String
    public let memberCount: Int
    public let maxMembers: Int
    public let isFull: Bool
    public let currentTrackTitle: String?
    public let currentTrackArtist: String?

    public init(
        code: String,
        hostName: String,
        memberCount: Int,
        maxMembers: Int,
        isFull: Bool = false,
        currentTrackTitle: String? = nil,
        currentTrackArtist: String? = nil
    ) {
        self.code = code
        self.hostName = hostName
        self.memberCount = memberCount
        self.maxMembers = maxMembers
        self.isFull = isFull
        self.currentTrackTitle = currentTrackTitle
        self.currentTrackArtist = currentTrackArtist
    }
}

public enum PartyServerHealth: Sendable, Equatable {
    case unknown
    case checking
    case online(latencyMs: Int, isFallback: Bool)
    case offline
}

public enum PartyServerConnectionState: Sendable, Equatable {
    case checking
    case defaultOnline(latencyMs: Int)
    case customOnline(latencyMs: Int)
    case customFallback(latencyMs: Int)
    case offline
}

public struct PartySyncState: Sendable, Equatable {
    public var roomCode: String
    public var videoId: String?
    public var trackTitle: String?
    public var trackArtist: String?
    public var anchorPositionMs: Double
    public var anchorServerTimeMs: Double
    public var isPlaying: Bool
    public var members: [String]

    public init(
        roomCode: String = "",
        videoId: String? = nil,
        trackTitle: String? = nil,
        trackArtist: String? = nil,
        anchorPositionMs: Double = 0,
        anchorServerTimeMs: Double = 0,
        isPlaying: Bool = false,
        members: [String] = []
    ) {
        self.roomCode = roomCode
        self.videoId = videoId
        self.trackTitle = trackTitle
        self.trackArtist = trackArtist
        self.anchorPositionMs = anchorPositionMs
        self.anchorServerTimeMs = anchorServerTimeMs
        self.isPlaying = isPlaying
        self.members = members
    }
}

/// Validates Listen Together server URLs, probes server health, and maintains a WebSocket sync session.
/// Never surfaces the built-in default server address in UI, placeholders, or logs (Android parity).
@MainActor
@Observable
public final class ListenTogetherStore {
    public static let codeLength: Int = 6
    private static let fallbackDefaultServerEndpoint = "https://bitchord-listen-together.onrender.com"
    private static let infoPlistServerKey = "RECHORD_LISTEN_TOGETHER_SERVER"
    private static let customServerDefaultsKey = "rechord.party.customServerURL"
    private static let nicknameDefaultsKey = "rechord.party.nickname"
    private static let tokenCodeDefaultsKey = "rechord.party.tokenCode"
    private static let tokenEndpointDefaultsKey = "rechord.party.tokenEndpoint"
    private static let pseudonymSecretAccount = "rechord.party.pseudonymSecret"
    private static let installDeviceIdAccount = "rechord.party.deviceId"
    private static let guestUserIdAccount = "rechord.party.guestUserId"
    private static let bearerTokenAccount = "rechord.party.token"
    private static let codeAlphabet = Array("ABCDEFGHJKMNPQRSTUVWXYZ23456789")

    private static var defaultServerEndpoint: String {
        if let raw = Bundle.main.object(forInfoDictionaryKey: infoPlistServerKey) as? String {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, case .valid = validateServerURL(trimmed) {
                return trimmed
            }
        }
        return fallbackDefaultServerEndpoint
    }

    public private(set) var state: ListenTogetherConnectionState = .disconnected
    public private(set) var party = PartySyncState()
    public private(set) var clock = ServerClock()
    public private(set) var lastError: String?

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

    public private(set) var serverHealth: PartyServerHealth = .unknown
    public private(set) var serverConnectionState: PartyServerConnectionState = .checking
    public private(set) var isHost: Bool = false
    public private(set) var maxMembers: Int = 5
    public private(set) var hostOnlyControls: Bool = false
    public private(set) var partyAutoplayEnabled: Bool = false
    public private(set) var partyMembers: [PartyMember] = []
    public private(set) var recentActivity: [PartyActivityItem] = []

    /// Ephemeral invite-link server override for the current party session only (never persisted to `customServerURL`).
    public private(set) var activeSessionServerURL: String?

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

    private struct TransportHandles: Sendable {
        var socketTask: URLSessionWebSocketTask?
        var receiveTask: Task<Void, Never>?
        var pingTask: Task<Void, Never>?
        var reconnectTask: Task<Void, Never>?
    }

    private let transportHandles = Mutex(TransportHandles())
    private let session: URLSession
    private let webSocketSession: URLSession
    private let defaults: UserDefaults
    private let keychain: KeychainStore

    private var activeTransportEndpoint: String?
    private var activeBearerToken: String?
    private var youMemberId: String?
    private var lastPlaybackSeq: Int64 = -1
    private var sessionGeneration: UInt64 = 0
    private var pendingSessionRequestGeneration: UInt64 = 0
    private var reconnectAttempt: Int = 0

    // In-memory fallbacks when Keychain is unavailable (e.g., headless macOS SwiftPM test runner).
    private var cachedPseudonymSecret: Data?
    private var cachedInstallDeviceId: String?
    private var cachedGuestUserId: String?
    private var cachedBearerToken: String?
    private var cachedBearerTokenEndpoint: String?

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

    private static func httpBaseURL(from raw: String) -> URL? {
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

    private static func wsBaseURL(from raw: String) -> URL? {
        guard case .valid(let wsURL) = validateServerURL(raw),
              var comps = URLComponents(url: wsURL, resolvingAgainstBaseURL: false) else {
            return nil
        }
        while comps.path.hasSuffix("/") {
            comps.path.removeLast()
        }
        return comps.url
    }

    private static func isDefaultEndpoint(_ raw: String) -> Bool {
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

    private func loadOrCreatePseudonymSecret() -> Data {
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

    private func loadOrCreateKeychainUUID(account: String, cache: ReferenceWritableKeyPath<ListenTogetherStore, String?>) -> String {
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

    private func pseudonym(namespace: String, raw: String, serverBase: String) -> String {
        let key = SymmetricKey(data: loadOrCreatePseudonymSecret())
        let payload = Data("\(serverBase.lowercased())|\(namespace)|\(raw)".utf8)
        let digest = HMAC<SHA256>.authenticationCode(for: payload, using: key)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func buildIdentityPayload(serverBase: URL, displayName: String, avatarURL: URL?) -> [String: Any] {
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

    private static func normalizedTokenEndpoint(from endpoint: String) -> String? {
        httpBaseURL(from: endpoint)?.absoluteString.lowercased()
    }

    private static func isCancellationError(_ error: Error) -> Bool {
        if Task.isCancelled || error is CancellationError { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
    }

    private func saveBearerToken(_ token: String, forCode code: String, endpoint: String) {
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

    private func savedBearerToken(forCode code: String, endpoint: String) -> String? {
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

    private func clearBearerToken() {
        activeBearerToken = nil
        cachedBearerToken = nil
        cachedBearerTokenEndpoint = nil
        defaults.removeObject(forKey: Self.tokenCodeDefaultsKey)
        defaults.removeObject(forKey: Self.tokenEndpointDefaultsKey)
        try? keychain.remove(account: Self.bearerTokenAccount)
    }

    private func candidateEndpoints(explicitServerURL: String? = nil) -> [String] {
        if let explicit = explicitServerURL?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            return [explicit]
        }
        let custom = customServerURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty && !Self.isDefaultEndpoint(custom) {
            return [custom, Self.defaultServerEndpoint]
        }
        return [Self.defaultServerEndpoint]
    }

    private func parseServerError(statusCode: Int, data: Data) -> (code: String?, message: String) {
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

    private func friendlyMessage(forErrorCode code: String?, statusCode: Int) -> String {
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

    private func friendlyNetworkError(_ error: Error, isCustomServer: Bool) -> String {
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

    // MARK: - REST Party Lifecycle (Create / Preview / Join / Leave)

    /// Creates a new Listen Together party room on the backend as Host and opens its WebSocket session.
    public func createParty(nickname rawName: String, maxMembers limit: Int = 5, avatarURL: URL? = nil) async -> String? {
        let cleanName = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = cleanName.isEmpty ? "Host" : String(cleanName.prefix(80))
        self.nickname = cleanName
        let clampedLimit = max(2, min(10, limit))
        let candidates = candidateEndpoints()
        var lastFailure = "Couldn't create a party. Please try again."
        pendingSessionRequestGeneration &+= 1
        let expectedRequestGen = pendingSessionRequestGeneration

        for (index, endpoint) in candidates.enumerated() {
            if Task.isCancelled || pendingSessionRequestGeneration != expectedRequestGen { return nil }
            let isCustom = !Self.isDefaultEndpoint(endpoint)
            guard let httpBase = Self.httpBaseURL(from: endpoint) else {
                lastFailure = "Invalid party server address."
                continue
            }
            let url = httpBase
                .appendingPathComponent("api")
                .appendingPathComponent("parties")
            var payload = buildIdentityPayload(serverBase: httpBase, displayName: resolvedName, avatarURL: avatarURL)
            payload["maxMembers"] = clampedLimit
            payload["autoplayEnabled"] = partyAutoplayEnabled

            guard let bodyData = try? JSONSerialization.data(withJSONObject: payload) else {
                lastFailure = "Failed to encode party request."
                break
            }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.httpBody = bodyData
            req.timeoutInterval = 15.0

            do {
                let (data, response) = try await session.data(for: req)
                if Task.isCancelled || pendingSessionRequestGeneration != expectedRequestGen { return nil }
                guard let http = response as? HTTPURLResponse else {
                    lastFailure = friendlyNetworkError(URLError(.badServerResponse), isCustomServer: isCustom)
                    continue
                }
                if (200...299).contains(http.statusCode) {
                    guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                          let code = (json["code"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
                          !code.isEmpty,
                          let token = json["token"] as? String,
                          !token.isEmpty else {
                        lastFailure = "Party server returned an unexpected response."
                        break
                    }
                    activatePartySession(
                        code: code,
                        token: token,
                        endpoint: endpoint,
                        explicitSessionOverride: nil,
                        responseJSON: json,
                        fallbackDisplayName: resolvedName,
                        fallbackIsHost: true,
                        fallbackMaxMembers: clampedLimit,
                        fallbackAvatarURL: avatarURL
                    )
                    return nil
                }
                let parsed = parseServerError(statusCode: http.statusCode, data: data)
                lastFailure = parsed.message
                if (400...499).contains(http.statusCode) || index == candidates.count - 1 {
                    break
                }
            } catch {
                if Self.isCancellationError(error) || pendingSessionRequestGeneration != expectedRequestGen {
                    return nil
                }
                lastFailure = friendlyNetworkError(error, isCustomServer: isCustom)
                if index == candidates.count - 1 {
                    break
                }
            }
        }

        if Task.isCancelled || pendingSessionRequestGeneration != expectedRequestGen { return nil }
        lastError = lastFailure
        return lastFailure
    }

    /// Looks up a party preview by 6-character code before committing to join.
    public func previewParty(code rawCode: String, serverURL: String? = nil) async -> Result<PartyPreview, Error> {
        let cleanCode = rawCode.filter { $0.isLetter || $0.isNumber }.uppercased()
        guard cleanCode.count == Self.codeLength else {
            return .failure(NSError(
                domain: "ListenTogether",
                code: 400,
                userInfo: [NSLocalizedDescriptionKey: "Enter a 6-character party code."]
            ))
        }
        if let explicit = serverURL?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            if case .invalid(let reason) = Self.validateServerURL(explicit) {
                return .failure(NSError(
                    domain: "ListenTogether",
                    code: 400,
                    userInfo: [NSLocalizedDescriptionKey: reason]
                ))
            }
        }

        let candidates = candidateEndpoints(explicitServerURL: serverURL)
        var lastErrorObj: Error = NSError(
            domain: "ListenTogether",
            code: -1,
            userInfo: [NSLocalizedDescriptionKey: "Couldn't reach the party server."]
        )

        for (index, endpoint) in candidates.enumerated() {
            if Task.isCancelled { return .failure(CancellationError()) }
            let isCustom = !Self.isDefaultEndpoint(endpoint)
            guard let httpBase = Self.httpBaseURL(from: endpoint) else {
                return .failure(NSError(
                    domain: "ListenTogether",
                    code: 400,
                    userInfo: [NSLocalizedDescriptionKey: "Invalid party server address."]
                ))
            }
            let previewURL = httpBase
                .appendingPathComponent("api")
                .appendingPathComponent("parties")
                .appendingPathComponent(cleanCode)
                .appendingPathComponent("preview")
            var req = URLRequest(url: previewURL)
            req.httpMethod = "GET"
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.timeoutInterval = 12.0

            do {
                let (data, resp) = try await session.data(for: req)
                guard let http = resp as? HTTPURLResponse else {
                    lastErrorObj = NSError(
                        domain: "ListenTogether",
                        code: -1,
                        userInfo: [NSLocalizedDescriptionKey: friendlyNetworkError(URLError(.badServerResponse), isCustomServer: isCustom)]
                    )
                    continue
                }
                if (200...299).contains(http.statusCode),
                   let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                    let resolvedCode = ((json["code"] as? String) ?? cleanCode).uppercased()
                    let rawHost = (json["hostName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let fallbackHost = (json["host"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let memberHost = ((json["members"] as? [[String: Any]])?
                        .first(where: { ($0["isHost"] as? Bool) == true })?["displayName"] as? String)?
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let host = [rawHost, fallbackHost, memberHost]
                        .compactMap { candidate -> String? in
                            guard let candidate, !candidate.isEmpty else { return nil }
                            return candidate
                        }
                        .first ?? "Party Host"
                    let count = (json["memberCount"] as? Int) ?? max(1, (json["members"] as? [Any])?.count ?? 1)
                    let cap = max(2, min(10, (json["maxMembers"] as? Int) ?? 5))
                    let isFull = (json["isFull"] as? Bool) ?? (count >= cap)
                    let playbackTrack = (json["playback"] as? [String: Any])?["track"] as? [String: Any]
                    let rawTitle = ((json["title"] as? String) ?? (playbackTrack?["title"] as? String))?
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let rawArtist = ((json["artist"] as? String) ?? (playbackTrack?["artist"] as? String))?
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let title = (rawTitle?.isEmpty == false) ? rawTitle : nil
                    let artist = (rawArtist?.isEmpty == false) ? rawArtist : nil
                    return .success(PartyPreview(
                        code: resolvedCode,
                        hostName: host,
                        memberCount: count,
                        maxMembers: cap,
                        isFull: isFull,
                        currentTrackTitle: title,
                        currentTrackArtist: artist
                    ))
                }
                // Legacy server without `/preview` returns plain-text 404 (not JSON `{"error":"no_such_party"}`).
                if http.statusCode == 404,
                   ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any]) == nil {
                    return .success(PartyPreview(
                        code: cleanCode,
                        hostName: "Party \(cleanCode)",
                        memberCount: 1,
                        maxMembers: 5,
                        isFull: false
                    ))
                }
                let parsed = parseServerError(statusCode: http.statusCode, data: data)
                lastErrorObj = NSError(
                    domain: "ListenTogether",
                    code: http.statusCode,
                    userInfo: [NSLocalizedDescriptionKey: parsed.message]
                )
                if (400...499).contains(http.statusCode) || index == candidates.count - 1 {
                    return .failure(lastErrorObj)
                }
            } catch {
                if Self.isCancellationError(error) {
                    return .failure(CancellationError())
                }
                lastErrorObj = NSError(
                    domain: "ListenTogether",
                    code: (error as NSError).code,
                    userInfo: [NSLocalizedDescriptionKey: friendlyNetworkError(error, isCustomServer: isCustom)]
                )
                if index == candidates.count - 1 {
                    return .failure(lastErrorObj)
                }
            }
        }
        return .failure(lastErrorObj)
    }

    /// Joins an existing party room on the backend using the confirmed code and listener nickname.
    public func joinParty(code rawCode: String, nickname rawName: String, serverURL: String? = nil, avatarURL: URL? = nil) async -> String? {
        let cleanCode = rawCode.filter { $0.isLetter || $0.isNumber }.uppercased()
        guard cleanCode.count == Self.codeLength else {
            lastError = "Enter a 6-character party code."
            return lastError
        }
        var explicitOverride: String?
        if let rawServer = serverURL?.trimmingCharacters(in: .whitespacesAndNewlines), !rawServer.isEmpty {
            switch Self.validateServerURL(rawServer) {
            case .invalid(let reason):
                lastError = reason
                state = .error
                return reason
            case .valid:
                explicitOverride = rawServer
            }
        }
        let cleanName = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = cleanName.isEmpty ? "Listener" : String(cleanName.prefix(80))
        self.nickname = cleanName

        let candidates = candidateEndpoints(explicitServerURL: explicitOverride)
        var lastFailure = "Couldn't join party \(cleanCode)."
        pendingSessionRequestGeneration &+= 1
        let expectedRequestGen = pendingSessionRequestGeneration

        for (index, endpoint) in candidates.enumerated() {
            if Task.isCancelled || pendingSessionRequestGeneration != expectedRequestGen { return nil }
            let isCustom = !Self.isDefaultEndpoint(endpoint)
            guard let httpBase = Self.httpBaseURL(from: endpoint) else {
                lastFailure = "Invalid party server address."
                continue
            }
            let url = httpBase
                .appendingPathComponent("api")
                .appendingPathComponent("parties")
                .appendingPathComponent(cleanCode)
                .appendingPathComponent("join")
            let payload = buildIdentityPayload(serverBase: httpBase, displayName: resolvedName, avatarURL: avatarURL)
            guard let bodyData = try? JSONSerialization.data(withJSONObject: payload) else {
                lastFailure = "Failed to encode join request."
                break
            }

            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            if let existingToken = savedBearerToken(forCode: cleanCode, endpoint: endpoint) {
                req.setValue("Bearer \(existingToken)", forHTTPHeaderField: "Authorization")
            }
            req.httpBody = bodyData
            req.timeoutInterval = 15.0

            do {
                let (data, response) = try await session.data(for: req)
                if Task.isCancelled || pendingSessionRequestGeneration != expectedRequestGen { return nil }
                guard let http = response as? HTTPURLResponse else {
                    lastFailure = friendlyNetworkError(URLError(.badServerResponse), isCustomServer: isCustom)
                    continue
                }
                if (200...299).contains(http.statusCode) {
                    guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                          let token = json["token"] as? String,
                          !token.isEmpty else {
                        lastFailure = "Party server returned an unexpected response."
                        break
                    }
                    let resolvedCode = ((json["code"] as? String) ?? cleanCode).uppercased()
                    activatePartySession(
                        code: resolvedCode,
                        token: token,
                        endpoint: endpoint,
                        explicitSessionOverride: explicitOverride,
                        responseJSON: json,
                        fallbackDisplayName: resolvedName,
                        fallbackIsHost: false,
                        fallbackMaxMembers: maxMembers,
                        fallbackAvatarURL: avatarURL
                    )
                    return nil
                }
                let parsed = parseServerError(statusCode: http.statusCode, data: data)
                lastFailure = parsed.message
                if (400...499).contains(http.statusCode) || index == candidates.count - 1 {
                    break
                }
            } catch {
                if Self.isCancellationError(error) || pendingSessionRequestGeneration != expectedRequestGen {
                    return nil
                }
                lastFailure = friendlyNetworkError(error, isCustomServer: isCustom)
                if index == candidates.count - 1 {
                    break
                }
            }
        }

        if Task.isCancelled || pendingSessionRequestGeneration != expectedRequestGen { return nil }
        lastError = lastFailure
        return lastFailure
    }

    private func activatePartySession(
        code: String,
        token: String,
        endpoint: String,
        explicitSessionOverride: String?,
        responseJSON: [String: Any],
        fallbackDisplayName: String,
        fallbackIsHost: Bool,
        fallbackMaxMembers: Int,
        fallbackAvatarURL: URL?
    ) {
        disconnect()
        party = PartySyncState()
        partyMembers = []
        hostOnlyControls = false
        partyAutoplayEnabled = false
        youMemberId = nil
        activeSessionServerURL = explicitSessionOverride
        activeTransportEndpoint = endpoint
        saveBearerToken(token, forCode: code, endpoint: endpoint)
        lastPlaybackSeq = -1
        reconnectAttempt = 0
        clock = ServerClock()
        lastError = nil

        if let you = responseJSON["you"] as? [String: Any] {
            youMemberId = you["memberId"] as? String
            isHost = (you["isHost"] as? Bool) ?? fallbackIsHost
        } else {
            youMemberId = nil
            isHost = fallbackIsHost
        }

        if let partyJSON = responseJSON["party"] as? [String: Any] {
            applyPartySnapshot(partyJSON, fallbackCode: code)
        } else {
            maxMembers = max(2, min(10, fallbackMaxMembers))
            hostOnlyControls = false
            party = PartySyncState(roomCode: code, members: [fallbackDisplayName])
            partyMembers = [PartyMember(id: youMemberId ?? "self", name: fallbackDisplayName, isHost: isHost, avatarURL: fallbackAvatarURL)]
        }

        recentActivity = [PartyActivityItem(
            message: isHost ? "\(fallbackDisplayName) created the party" : "\(fallbackDisplayName) joined party \(code)"
        )]
        state = .connecting
        openPartySocket(code: code, token: token, endpoint: endpoint)
    }

    public func setCapacity(_ newLimit: Int) {
        guard !inParty || isHost else { return }
        let clamped = max(max(2, partyMembers.count), min(10, newLimit))
        maxMembers = clamped
        guard inParty else { return }
        sendControlPayload(["type": "control", "action": "setMaxMembers", "maxMembers": clamped])
        appendActivity("Party size set to \(clamped)")
    }

    public func setHostOnlyControls(_ enabled: Bool) {
        guard isHost else { return }
        hostOnlyControls = enabled
        sendControlPayload(["type": "control", "action": "setHostOnlyControl", "enabled": enabled])
        appendActivity(enabled ? "Host-only controls enabled" : "Everyone can control playback")
    }

    /// Host-only AutoPlay toggle controlling whether AutoPlay recommendations are shared in the party queue.
    public func setPartyAutoplayEnabled(_ enabled: Bool) {
        guard isHost else { return }
        partyAutoplayEnabled = enabled
        sendControlPayload(["type": "control", "action": "setAutoplay", "enabled": enabled])
        appendActivity(enabled ? "Party AutoPlay enabled" : "Party AutoPlay disabled")
    }

    public func kickMember(_ member: PartyMember) {
        guard isHost, !member.isHost else { return }
        partyMembers.removeAll { $0.id == member.id }
        party.members = partyMembers.map(\.name)
        sendControlPayload(["type": "control", "action": "kick", "memberId": member.id])
        appendActivity("Removed \(member.name)")
    }

    public func leaveParty() {
        let codeToLeave = party.roomCode
        let endpointToLeave = activeTransportEndpoint ?? serverURLString
        let tokenToLeave = activeBearerToken ?? savedBearerToken(forCode: codeToLeave, endpoint: endpointToLeave)

        clearBearerToken()
        disconnect()
        resetLocalPartyState(clearError: true)

        if !codeToLeave.isEmpty,
           let tokenToLeave,
           !tokenToLeave.isEmpty,
           let httpBase = Self.httpBaseURL(from: endpointToLeave) {
            let leaveURL = httpBase
                .appendingPathComponent("api")
                .appendingPathComponent("parties")
                .appendingPathComponent(codeToLeave)
                .appendingPathComponent("leave")
            var req = URLRequest(url: leaveURL)
            req.httpMethod = "POST"
            req.setValue("Bearer \(tokenToLeave)", forHTTPHeaderField: "Authorization")
            req.timeoutInterval = 6.0
            let urlSession = self.session
            Task.detached {
                _ = try? await urlSession.data(for: req)
            }
        }
    }

    private func resetLocalPartyState(clearError: Bool) {
        activeSessionServerURL = nil
        activeTransportEndpoint = nil
        youMemberId = nil
        lastPlaybackSeq = -1
        reconnectAttempt = 0
        isHost = false
        hostOnlyControls = false
        partyAutoplayEnabled = false
        party = PartySyncState()
        partyMembers = []
        recentActivity = []
        clock = ServerClock()
        if clearError {
            lastError = nil
        }
    }

    private func handleTerminalServerDisconnect(message: String?) {
        clearBearerToken()
        disconnect()
        resetLocalPartyState(clearError: false)
        if let message, !message.isEmpty {
            lastError = message
        }
    }

    private func appendActivity(_ message: String) {
        recentActivity.insert(PartyActivityItem(message: message), at: 0)
        if recentActivity.count > 12 {
            recentActivity = Array(recentActivity.prefix(12))
        }
    }

    private func sendControlPayload(_ dict: [String: Any]) {
        guard let task = transportHandles.withLock({ $0.socketTask }),
              let data = try? JSONSerialization.data(withJSONObject: dict),
              let text = String(data: data, encoding: .utf8) else {
            return
        }
        Task { [weak task] in
            try? await task?.send(.string(text))
        }
    }

    /// Opens a direct WebSocket room connection (kept for backwards compatibility with legacy direct callers).
    public func joinRoom(code: String, displayName: String) {
        let cleanCode = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !cleanCode.isEmpty else {
            lastError = "Enter a room code."
            return
        }
        let endpoint = serverURLString
        switch Self.validateServerURL(endpoint) {
        case .invalid(let msg):
            lastError = msg
            state = .error
            return
        case .valid:
            disconnect()
            activeTransportEndpoint = endpoint
            lastError = nil
            state = .connecting
            let effectiveName = displayName.isEmpty ? "You" : displayName
            party = PartySyncState(roomCode: cleanCode, members: [effectiveName])
            if partyMembers.isEmpty {
                partyMembers = [PartyMember(id: "self", name: effectiveName, isHost: isHost)]
            }
            if let token = savedBearerToken(forCode: cleanCode, endpoint: endpoint) {
                activeBearerToken = token
                openPartySocket(code: cleanCode, token: token, endpoint: endpoint)
            } else {
                activeBearerToken = nil
                openPartySocket(code: cleanCode, token: nil, endpoint: endpoint)
            }
        }
    }

    private func openPartySocket(code: String, token: String?, endpoint: String) {
        guard let wsBase = Self.wsBaseURL(from: endpoint) else {
            lastError = "Invalid party server address."
            state = .error
            return
        }
        sessionGeneration &+= 1
        let generation = sessionGeneration

        let wsURL = wsBase
            .appendingPathComponent("ws")
            .appendingPathComponent("parties")
            .appendingPathComponent(code)
        var req = URLRequest(url: wsURL)
        if let token, !token.isEmpty {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        let task = webSocketSession.webSocketTask(with: req)
        let oldHandles = transportHandles.withLock { handles -> TransportHandles in
            let old = handles
            handles = TransportHandles(socketTask: task)
            return old
        }
        oldHandles.reconnectTask?.cancel()
        oldHandles.receiveTask?.cancel()
        oldHandles.pingTask?.cancel()
        oldHandles.socketTask?.cancel(with: .normalClosure, reason: nil)

        task.resume()
        startReceiveLoop(task: task, generation: generation)
        startPingLoop(task: task, generation: generation)
    }

    public func sendPlaybackCommand(type: String, positionMs: Double, song: Song? = nil) {
        guard !hostOnlyControls || isHost else { return }
        guard let activeSocket = transportHandles.withLock({ $0.socketTask }) else { return }
        let safePos = ReChordSafeMath.safeRoundedInt64(positionMs, min: 0, max: 86_400_000 * 7, default: 0)
        var dict: [String: Any]
        if let song {
            let durationMs = ReChordSafeMath.safeRoundedInt64(
                (song.durationSeconds ?? 0) * 1000.0,
                min: 0,
                max: 86_400_000 * 7,
                default: 0
            )
            var trackDict: [String: Any] = [
                "videoId": song.videoId,
                "title": song.title,
                "artist": song.artist,
                "durationMs": durationMs,
            ]
            if let thumb = song.thumbnailURL?.absoluteString, !thumb.isEmpty {
                trackDict["thumbnailUrl"] = thumb
            }
            dict = [
                "type": "control",
                "action": "setTrack",
                "track": trackDict,
                "positionMs": safePos,
                "isPlaying": (type == "play"),
            ]
            party.videoId = song.videoId
            party.trackTitle = song.title
            party.trackArtist = song.artist
            party.isPlaying = (type == "play")
            appendActivity("Synced \(song.title)")
        } else {
            dict = [
                "type": "control",
                "action": type,
                "positionMs": safePos,
            ]
        }
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              let text = String(data: data, encoding: .utf8) else {
            return
        }
        Task { [weak activeSocket] in
            try? await activeSocket?.send(.string(text))
        }
    }

    /// Sends a lightweight playback heartbeat report to keep server drift/presence updated.
    public func sendPlaybackReport(positionMs: Double, isPlaying: Bool) {
        let safePos = ReChordSafeMath.safeRoundedInt64(positionMs, min: 0, max: 86_400_000 * 7, default: 0)
        sendControlPayload([
            "type": "report",
            "positionMs": safePos,
            "isPlaying": isPlaying,
        ])
    }

    public func disconnect() {
        sessionGeneration &+= 1
        pendingSessionRequestGeneration &+= 1
        let handles = transportHandles.withLock { state -> TransportHandles in
            let old = state
            state = TransportHandles()
            return old
        }
        handles.reconnectTask?.cancel()
        handles.receiveTask?.cancel()
        handles.pingTask?.cancel()
        handles.socketTask?.cancel(with: .normalClosure, reason: nil)
        state = .disconnected
    }

    private func startReceiveLoop(task: URLSessionWebSocketTask, generation: UInt64) {
        let receiveTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let message = try await task.receive()
                    guard let self,
                          self.sessionGeneration == generation,
                          self.transportHandles.withLock({ $0.socketTask === task }) else {
                        break
                    }
                    if case .string(let text) = message {
                        self.handleInboundMessage(text)
                    }
                } catch {
                    if !Task.isCancelled,
                       let self,
                       self.sessionGeneration == generation,
                       self.transportHandles.withLock({ $0.socketTask === task }) {
                        let pingToCancel = self.transportHandles.withLock { state -> Task<Void, Never>? in
                            guard state.socketTask === task else { return nil }
                            let ping = state.pingTask
                            state.pingTask = nil
                            state.socketTask = nil
                            return ping
                        }
                        pingToCancel?.cancel()
                        if let httpStatus = (task.response as? HTTPURLResponse)?.statusCode,
                           (httpStatus == 401 || httpStatus == 403 || httpStatus == 404) {
                            self.handleTerminalServerDisconnect(
                                message: self.friendlyMessage(forErrorCode: nil, statusCode: httpStatus)
                            )
                        } else {
                            self.scheduleReconnectIfActive(generation: generation)
                        }
                    }
                    break
                }
            }
        }
        let previous = transportHandles.withLock { state -> Task<Void, Never>? in
            let old = state.receiveTask
            state.receiveTask = receiveTask
            return old
        }
        previous?.cancel()
    }

    private func scheduleReconnectIfActive(generation: UInt64) {
        guard sessionGeneration == generation,
              !party.roomCode.isEmpty,
              let token = activeBearerToken,
              !token.isEmpty,
              let endpoint = activeTransportEndpoint else {
            state = .disconnected
            return
        }
        state = .connecting
        reconnectAttempt += 1
        let baseDelay = min(30.0, pow(2.0, Double(min(reconnectAttempt - 1, 5))))
        let jitter = Double.random(in: 0.0...0.6)
        let delaySeconds = baseDelay + jitter
        let code = party.roomCode

        let reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delaySeconds))
            guard !Task.isCancelled,
                  let self,
                  self.sessionGeneration == generation,
                  !self.party.roomCode.isEmpty else {
                return
            }
            self.openPartySocket(code: code, token: token, endpoint: endpoint)
        }
        let previous = transportHandles.withLock { state -> Task<Void, Never>? in
            let old = state.reconnectTask
            state.reconnectTask = reconnectTask
            return old
        }
        previous?.cancel()
    }

    private func startPingLoop(task: URLSessionWebSocketTask, generation: UInt64) {
        let pingTask = Task { [weak self] in
            var burstCount = 0
            while !Task.isCancelled {
                guard let self,
                      self.sessionGeneration == generation,
                      self.transportHandles.withLock({ $0.socketTask === task }) else {
                    break
                }
                let nowMs = ReChordSafeMath.safeRoundedInt64(Date().timeIntervalSince1970 * 1000.0, min: 0, max: Int64.max, default: 0)
                let ping = "{\"type\":\"ping\",\"clientMs\":\(nowMs)}"
                do {
                    try await task.send(.string(ping))
                } catch {
                    if !Task.isCancelled {
                        task.cancel(with: .goingAway, reason: nil)
                    }
                    break
                }
                burstCount += 1
                if burstCount < 4 {
                    try? await Task.sleep(for: .milliseconds(300))
                } else {
                    try? await Task.sleep(for: .seconds(25))
                }
            }
        }
        let previous = transportHandles.withLock { state -> Task<Void, Never>? in
            let old = state.pingTask
            state.pingTask = pingTask
            return old
        }
        previous?.cancel()
    }

    internal func handleInboundMessage(_ text: String) {
        guard let data = text.data(using: .utf8),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let type = json["type"] as? String else {
            return
        }
        let nowMs = Date().timeIntervalSince1970 * 1000.0
        switch type {
        case "welcome":
            state = .connected
            lastError = nil
            reconnectAttempt = 0
            if let you = json["you"] as? [String: Any] {
                if let memberId = you["memberId"] as? String, !memberId.isEmpty {
                    youMemberId = memberId
                }
                if let hostFlag = you["isHost"] as? Bool {
                    isHost = hostFlag
                }
            }
            if let partyJSON = json["party"] as? [String: Any] {
                applyPartySnapshot(partyJSON, fallbackCode: party.roomCode)
            }

        case "pong":
            if state == .connecting {
                state = .connected
                reconnectAttempt = 0
            }
            let clientMs = Self.jsonDouble(json["clientMs"]) ?? Self.jsonDouble(json["t0"])
            if let t0 = clientMs, t0.isFinite,
               let serverMs = Self.jsonDouble(json["serverMs"]), serverMs.isFinite {
                clock.recordSample(clientSendMs: t0, serverTimeMs: serverMs, clientReceiveMs: nowMs)
            }

        case "state":
            if state == .connecting {
                state = .connected
                reconnectAttempt = 0
            }
            if let playback = json["playback"] as? [String: Any] {
                applyPlaybackSnapshot(playback, nowMs: nowMs)
            } else {
                applyPlaybackSnapshot(json, nowMs: nowMs)
            }
            if let cap = json["maxMembers"] as? Int {
                maxMembers = max(2, min(10, cap))
            }
            if let hostOnly = (json["hostOnlyControl"] as? Bool) ?? (json["hostOnlyControls"] as? Bool) {
                hostOnlyControls = hostOnly
            }
            if let partyAutoplay = (json["autoplayEnabled"] as? Bool) ?? (json["partyAutoplayEnabled"] as? Bool) {
                partyAutoplayEnabled = partyAutoplay
            }
            if let memberDicts = json["members"] as? [[String: Any]] {
                applyMembersList(memberDicts)
            } else if let members = json["members"] as? [String] {
                party.members = members
                partyMembers = members.enumerated().map { idx, name in
                    PartyMember(id: "member-\(idx)-\(name)", name: name, isHost: idx == 0)
                }
            }

        case "members":
            if let cap = json["maxMembers"] as? Int {
                maxMembers = max(2, min(10, cap))
            }
            if let hostOnly = (json["hostOnlyControl"] as? Bool) ?? (json["hostOnlyControls"] as? Bool) {
                hostOnlyControls = hostOnly
            }
            if let memberDicts = json["members"] as? [[String: Any]] {
                applyMembersList(memberDicts)
            }

        case "activity":
            if let message = json["message"] as? String, !message.isEmpty {
                appendActivity(message)
            } else {
                let by = (json["by"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Someone"
                let action = (json["action"] as? String) ?? ""
                let detail = (json["detail"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let formatted: String
                switch action {
                case "joined": formatted = "\(by) joined the party"
                case "left": formatted = "\(by) left the party"
                case "kicked": formatted = detail.isEmpty ? "\(by) removed a listener" : "\(by) removed \(detail)"
                case "promoted": formatted = detail.isEmpty ? "\(by) became the host" : "\(detail) is now the host"
                case "setTrack": formatted = detail.isEmpty ? "\(by) changed the track" : "\(by) played \(detail)"
                case "play": formatted = "\(by) resumed playback"
                case "pause": formatted = "\(by) paused playback"
                case "seek": formatted = "\(by) seeked"
                default:
                    formatted = detail.isEmpty ? "\(by) updated the party" : "\(by): \(detail)"
                }
                appendActivity(formatted)
            }

        case "error":
            let errCode = json["error"] as? String
            let msg = (json["message"] as? String) ?? friendlyMessage(forErrorCode: errCode, statusCode: 400)
            if errCode == "bad_token" || errCode == "no_such_party" || errCode == "kicked" {
                handleTerminalServerDisconnect(message: msg)
            } else {
                lastError = msg
            }

        case "bye":
            let msg = (json["message"] as? String) ?? "You were disconnected from the party."
            handleTerminalServerDisconnect(message: msg)

        default:
            break
        }
    }

    private func applyPartySnapshot(_ partyJSON: [String: Any], fallbackCode: String) {
        let code = ((partyJSON["code"] as? String) ?? fallbackCode).uppercased()
        if !code.isEmpty {
            party.roomCode = code
        }
        if let cap = partyJSON["maxMembers"] as? Int {
            maxMembers = max(2, min(10, cap))
        }
        if let hostOnly = (partyJSON["hostOnlyControl"] as? Bool) ?? (partyJSON["hostOnlyControls"] as? Bool) {
            hostOnlyControls = hostOnly
        }
        if let partyAutoplay = (partyJSON["autoplayEnabled"] as? Bool) ?? (partyJSON["partyAutoplayEnabled"] as? Bool) {
            partyAutoplayEnabled = partyAutoplay
        }
        if let memberDicts = partyJSON["members"] as? [[String: Any]] {
            applyMembersList(memberDicts)
        }
        if let playback = partyJSON["playback"] as? [String: Any] {
            applyPlaybackSnapshot(playback, nowMs: Date().timeIntervalSince1970 * 1000.0)
        }
    }

    private static let maxPartyMembersParsed = 64

    internal static func validatedInboundAvatarURL(_ raw: String?) -> URL? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed.count <= 1000,
              let url = URL(string: trimmed),
              ModuleSandboxPolicy.isAllowedURL(url, allowPrivateLAN: false) else {
            return nil
        }
        return url
    }

    private func applyMembersList(_ memberDicts: [[String: Any]]) {
        let cappedCount = min(memberDicts.count, Self.maxPartyMembersParsed)
        var parsed: [PartyMember] = []
        parsed.reserveCapacity(cappedCount)
        for (idx, dict) in memberDicts.prefix(cappedCount).enumerated() {
            let memberId = String(((dict["memberId"] as? String) ?? (dict["id"] as? String) ?? "member-\(idx)").prefix(128))
            let name = String(((dict["displayName"] as? String) ?? (dict["name"] as? String) ?? "Listener").prefix(80))
            let hostFlag = (dict["isHost"] as? Bool) ?? false
            let avatarURL = Self.validatedInboundAvatarURL(dict["avatarUrl"] as? String)
            parsed.append(PartyMember(id: memberId, name: name, isHost: hostFlag, avatarURL: avatarURL))
            if let youMemberId, memberId == youMemberId {
                isHost = hostFlag
            }
        }
        partyMembers = parsed
        party.members = parsed.map(\.name)
    }

    private func applyPlaybackSnapshot(_ playback: [String: Any], nowMs: Double) {
        if let seq = Self.jsonInt64(playback["seq"]) {
            if seq < lastPlaybackSeq {
                return
            }
            lastPlaybackSeq = seq
        }
        if playback["track"] is NSNull {
            party.videoId = nil
            party.trackTitle = nil
            party.trackArtist = nil
        } else if let track = playback["track"] as? [String: Any] {
            party.videoId = track["videoId"] as? String ?? party.videoId
            party.trackTitle = track["title"] as? String ?? party.trackTitle
            party.trackArtist = track["artist"] as? String ?? party.trackArtist
        } else {
            party.videoId = playback["videoId"] as? String ?? party.videoId
            party.trackTitle = playback["title"] as? String ?? party.trackTitle
            party.trackArtist = playback["artist"] as? String ?? party.trackArtist
        }
        if let pos = Self.jsonDouble(playback["positionMs"]), pos.isFinite {
            party.anchorPositionMs = ReChordSafeMath.clampedFinite(pos, min: 0, max: 86_400_000 * 7, default: party.anchorPositionMs)
        }
        if let anchor = Self.jsonDouble(playback["anchorMs"]) ?? Self.jsonDouble(playback["serverMs"]), anchor.isFinite {
            party.anchorServerTimeMs = anchor
        } else {
            party.anchorServerTimeMs = clock.estimatedServerTimeMs(clientNowMs: nowMs)
        }
        if let playing = playback["isPlaying"] as? Bool {
            party.isPlaying = playing
        }
        if let autoplay = playback["autoplayEnabled"] as? Bool {
            partyAutoplayEnabled = autoplay
        }
    }

    private static func jsonDouble(_ raw: Any?) -> Double? {
        guard let raw else { return nil }
        if let num = raw as? NSNumber {
            guard CFGetTypeID(num) != CFBooleanGetTypeID() else { return nil }
            return num.doubleValue
        }
        if let d = raw as? Double { return d }
        if let i = raw as? Int { return Double(i) }
        if let i64 = raw as? Int64 { return Double(i64) }
        return nil
    }

    private static func jsonInt64(_ raw: Any?) -> Int64? {
        guard let raw else { return nil }
        if let num = raw as? NSNumber {
            guard CFGetTypeID(num) != CFBooleanGetTypeID() else { return nil }
            return num.int64Value
        }
        if let i64 = raw as? Int64 { return i64 }
        if let i = raw as? Int { return Int64(i) }
        return nil
    }
}


// MARK: - Discord Rich Presence Keychain Store & Profile Verification

public actor DiscordAccountStore {
    public static let shared = DiscordAccountStore()
    private static let tokenKeychainAccount = "rechord.discord.token"
    private let keychain = KeychainStore()
    private let session: URLSession

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.httpShouldSetCookies = false
            cfg.httpCookieStorage = nil
            cfg.urlCache = nil
            cfg.timeoutIntervalForRequest = 10
            self.session = URLSession(configuration: cfg)
        }
    }

    public func savedToken() -> String {
        (try? keychain.string(forAccount: Self.tokenKeychainAccount)) ?? ""
    }

    public func hasToken() -> Bool {
        !savedToken().isEmpty
    }

    public func setToken(_ token: String?) {
        let trimmed = token?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            try? keychain.remove(account: Self.tokenKeychainAccount)
        } else {
            try? keychain.setString(trimmed, forAccount: Self.tokenKeychainAccount)
        }
    }

    /// Validates a Discord user token against `/api/v10/users/@me` and returns the display name or username.
    public func verifyToken(_ rawToken: String) async throws -> String {
        let token = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty, let url = URL(string: "https://discord.com/api/v10/users/@me") else {
            throw URLError(.userAuthenticationRequired)
        }
        var req = URLRequest(url: url)
        req.setValue(token, forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw URLError(.userAuthenticationRequired)
        }
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let global = json["global_name"] as? String, !global.isEmpty { return global }
            if let username = json["username"] as? String, !username.isEmpty { return username }
        }
        return "Discord User"
    }
}

// MARK: - Spotify Playlist Import Keychain Store

public actor SpotifyAccountStore {
    public static let shared = SpotifyAccountStore()
    private static let cookieKeychainAccount = "rechord.spotify.spdc"
    private let keychain = KeychainStore()

    public init() {}

    public func savedCookie() -> String {
        (try? keychain.string(forAccount: Self.cookieKeychainAccount)) ?? ""
    }

    public func isConnected() -> Bool {
        !savedCookie().isEmpty
    }

    public func setCookie(_ rawCookie: String?) {
        let trimmed = rawCookie?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            try? keychain.remove(account: Self.cookieKeychainAccount)
        } else {
            try? keychain.setString(trimmed, forAccount: Self.cookieKeychainAccount)
        }
    }
}
