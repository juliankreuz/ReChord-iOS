// ReChordNetwork — ListenBrainz Scrobbling Outbox & Listen Together WebSocket + ServerClock sync.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Observation
import ReChordCore

// MARK: - ListenBrainz Scrobbling + Durable Retry Outbox

public struct PendingScrobble: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let artist: String
    public let track: String
    public let album: String?
    public let durationSeconds: Int?
    public let listenedAtSeconds: Int64
    public var retryCount: Int

    public init(
        id: String = UUID().uuidString,
        artist: String,
        track: String,
        album: String? = nil,
        durationSeconds: Int? = nil,
        listenedAtSeconds: Int64,
        retryCount: Int = 0
    ) {
        self.id = id
        self.artist = artist
        self.track = track
        self.album = album
        self.durationSeconds = durationSeconds
        self.listenedAtSeconds = listenedAtSeconds
        self.retryCount = retryCount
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
    private let keychain = KeychainStore()
    private let outboxURL: URL
    private var outbox: [PendingScrobble] = []

    public init(session: URLSession? = nil, outboxURL: URL? = nil) {
        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.default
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
        if let data = try? Data(contentsOf: self.outboxURL),
           let decoded = try? JSONDecoder().decode([PendingScrobble].self, from: data) {
            self.outbox = decoded
        }
    }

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
        let dur = song.durationSeconds.map { Int($0.rounded()) }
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
        let entry = PendingScrobble(
            artist: song.artist,
            track: song.title,
            album: song.albumName,
            durationSeconds: song.durationSeconds.map { Int($0.rounded()) },
            listenedAtSeconds: Int64(startedAt.timeIntervalSince1970)
        )
        let outcome = await submitSingle(entry)
        if case .retryableFailure = outcome {
            outbox.append(entry)
            saveOutbox()
        }
        return outcome
    }

    public func flushOutbox() async -> Int {
        guard !outbox.isEmpty else { return 0 }
        var remaining: [PendingScrobble] = []
        var delivered = 0
        for var item in outbox {
            let outcome = await submitSingle(item)
            switch outcome {
            case .accepted:
                delivered += 1
            case .unauthorized:
                remaining.append(item)
            case .retryableFailure:
                item.retryCount += 1
                if item.retryCount < 8 {
                    remaining.append(item)
                }
            case .permanentFailure:
                break
            }
        }
        outbox = remaining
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

/// Validates Listen Together server URLs and maintains a WebSocket sync session via `URLSessionWebSocketTask`.
@MainActor
@Observable
public final class ListenTogetherStore {
    public private(set) var state: ListenTogetherConnectionState = .disconnected
    public private(set) var party = PartySyncState()
    public private(set) var clock = ServerClock()
    public private(set) var lastError: String?
    public var serverURLString: String = "wss://party.rechord.app"

    private var socketTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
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
            return .invalid("Use a valid wss:// or https:// host.")
        }
        if comps.query != nil || comps.fragment != nil {
            return .invalid("Server URL must not contain query parameters or fragments.")
        }
        var normalized = comps
        if scheme == "https" { normalized.scheme = "wss" }
        if scheme == "http" { normalized.scheme = "ws" }
        guard let url = normalized.url else {
            return .invalid("Malformed server URL.")
        }
        return .valid(url)
    }

    public func joinRoom(code: String, displayName: String) {
        let cleanCode = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !cleanCode.isEmpty else {
            lastError = "Enter a room code."
            return
        }
        switch Self.validateServerURL(serverURLString) {
        case .invalid(let msg):
            lastError = msg
            state = .error
            return
        case .valid(let baseURL):
            disconnect()
            var wsURL = baseURL.appendingPathComponent("ws")
            if var comps = URLComponents(url: wsURL, resolvingAgainstBaseURL: false) {
                comps.queryItems = [
                    URLQueryItem(name: "room", value: cleanCode),
                    URLQueryItem(name: "name", value: displayName.isEmpty ? "iOS Listener" : displayName),
                ]
                wsURL = comps.url ?? wsURL
            }
            lastError = nil
            state = .connecting
            party = PartySyncState(roomCode: cleanCode, members: [displayName.isEmpty ? "You" : displayName])

            let task = session.webSocketTask(with: wsURL)
            socketTask = task
            task.resume()
            state = .connected
            startReceiveLoop(task: task)
            startPingLoop(task: task)
        }
    }

    public func sendPlaybackCommand(type: String, positionMs: Double, song: Song? = nil) {
        guard let socketTask else { return }
        var dict: [String: Any] = [
            "type": type,
            "positionMs": Int64(positionMs.rounded()),
            "clientMs": Int64(Date().timeIntervalSince1970 * 1000.0),
        ]
        if let song {
            dict["videoId"] = song.videoId
            dict["title"] = song.title
            dict["artist"] = song.artist
        }
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              let text = String(data: data, encoding: .utf8) else {
            return
        }
        Task {
            try? await socketTask.send(.string(text))
        }
    }

    public func disconnect() {
        receiveTask?.cancel()
        pingTask?.cancel()
        socketTask?.cancel(with: .normalClosure, reason: nil)
        socketTask = nil
        state = .disconnected
    }

    private func startReceiveLoop(task: URLSessionWebSocketTask) {
        receiveTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let message = try await task.receive()
                    if case .string(let text) = message {
                        self?.handleInboundMessage(text)
                    }
                } catch {
                    if !Task.isCancelled {
                        self?.lastError = error.localizedDescription
                        self?.state = .error
                    }
                    break
                }
            }
        }
    }

    private func startPingLoop(task: URLSessionWebSocketTask) {
        pingTask = Task { [weak self] in
            while !Task.isCancelled {
                let nowMs = Int64(Date().timeIntervalSince1970 * 1000.0)
                let ping = "{\"type\":\"ping\",\"t0\":\(nowMs)}"
                try? await task.send(.string(ping))
                // Once clock offset is locked (>= 4 RTT samples), double ping interval to reduce radio wakeups.
                let intervalSeconds: Int = (self?.clock.sampleCount ?? 0) >= 4 ? 30 : 15
                try? await Task.sleep(for: .seconds(intervalSeconds))
            }
        }
    }

    private func handleInboundMessage(_ text: String) {
        guard let data = text.data(using: .utf8),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let type = json["type"] as? String else {
            return
        }
        let nowMs = Date().timeIntervalSince1970 * 1000.0
        switch type {
        case "pong":
            if let t0 = json["t0"] as? Double, let serverMs = json["serverMs"] as? Double {
                clock.recordSample(clientSendMs: t0, serverTimeMs: serverMs, clientReceiveMs: nowMs)
            }
        case "state":
            party.videoId = json["videoId"] as? String ?? party.videoId
            party.trackTitle = json["title"] as? String ?? party.trackTitle
            party.trackArtist = json["artist"] as? String ?? party.trackArtist
            party.anchorPositionMs = json["positionMs"] as? Double ?? party.anchorPositionMs
            party.anchorServerTimeMs = json["serverMs"] as? Double ?? nowMs
            party.isPlaying = json["isPlaying"] as? Bool ?? party.isPlaying
            if let members = json["members"] as? [String] {
                party.members = members
            }
        default:
            break
        }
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
            let cfg = URLSessionConfiguration.default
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
