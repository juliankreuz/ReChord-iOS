// ReChordNetwork — Discord Gateway v10/v9 WebSocket client for live Rich Presence.
// Aligned 1:1 with Android DiscordWebSocket.kt, KizzyRPC.kt & DiscordRPC.kt.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import OSLog
import ReChordCore

// MARK: - Gateway Protocol Types

public enum DiscordGatewayOpcode: Int, Sendable, Equatable {
    case dispatch = 0
    case heartbeat = 1
    case identify = 2
    case presenceUpdate = 3
    case resume = 6
    case reconnect = 7
    case invalidSession = 9
    case hello = 10
    case heartbeatAck = 11
}

public struct DiscordGatewayFrame: Sendable {
    public let op: Int
    public let seq: Int?
    public let eventName: String?
    public let dataJSON: Data?

    public init(op: Int, seq: Int?, eventName: String?, dataJSON: Data?) {
        self.op = op
        self.seq = seq
        self.eventName = eventName
        self.dataJSON = dataJSON
    }
}

public struct DiscordPresenceButton: Sendable, Equatable {
    public let label: String
    public let url: String

    public init(label: String, url: String) {
        self.label = label
        self.url = url
    }
}

public struct DiscordGatewayPresencePayload: Sendable, Equatable {
    public let status: String
    public let afk: Bool
    public let sinceMs: Int64?
    public let activityName: String?
    public let details: String?
    public let detailsURL: String?
    public let state: String?
    public let activityType: Int
    public let statusDisplayType: Int
    public let startTimeMs: Int64?
    public let endTimeMs: Int64?
    public let largeImage: String?
    public let largeText: String?
    public let buttons: [DiscordPresenceButton]
    public let applicationId: String?

    public var hasActivity: Bool {
        activityName != nil
    }

    public static func cleared(status: String) -> DiscordGatewayPresencePayload {
        DiscordGatewayPresencePayload(
            status: DiscordPresenceStatus.fromStored(status).rawValue,
            afk: false,
            sinceMs: 0,
            activityName: nil,
            details: nil,
            detailsURL: nil,
            state: nil,
            activityType: DiscordActivityKind.listening.gatewayTypeCode,
            statusDisplayType: 1,
            startTimeMs: nil,
            endTimeMs: nil,
            largeImage: nil,
            largeText: nil,
            buttons: [],
            applicationId: nil
        )
    }
}

public struct DiscordGatewayUpdateRequest: Sendable {
    public let song: Song
    public let positionMs: Int64
    public let durationMs: Int64
    public let playbackSpeed: Float
    public let useDetails: Bool
    public let status: String
    public let button1Text: String
    public let button1Visible: Bool
    public let button2Text: String
    public let button2Visible: Bool
    public let activityKind: DiscordActivityKind
    public let activityName: String
    public let audioQuality: String?
    public let artworkSource: DiscordArtworkSource
    public let localOnly: Bool

    public init(
        song: Song,
        positionMs: Int64,
        durationMs: Int64,
        playbackSpeed: Float = 1.0,
        useDetails: Bool = false,
        status: String = "online",
        button1Text: String = "",
        button1Visible: Bool = true,
        button2Text: String = "",
        button2Visible: Bool = true,
        activityKind: DiscordActivityKind = .listening,
        activityName: String = "",
        audioQuality: String? = nil,
        artworkSource: DiscordArtworkSource = .auto,
        localOnly: Bool = false
    ) {
        self.song = song
        self.positionMs = positionMs
        self.durationMs = durationMs
        self.playbackSpeed = playbackSpeed
        self.useDetails = useDetails
        self.status = status
        self.button1Text = button1Text
        self.button1Visible = button1Visible
        self.button2Text = button2Text
        self.button2Visible = button2Visible
        self.activityKind = activityKind
        self.activityName = activityName
        self.audioQuality = audioQuality
        self.artworkSource = artworkSource
        self.localOnly = localOnly
    }
}

// MARK: - Discord Gateway Client

/// Native Swift 6 Discord Gateway WebSocket client managing Identify/Resume,
/// jittered heartbeats with ACK watchdog, automatic reconnect with backoff,
/// OAuth2 token refresh on close code `4004`, external artwork mirroring, and
/// presence replay after transient disconnects.
public actor DiscordGatewayClient {
    private static let logger = Logger(subsystem: "com.rechord.ios", category: "DiscordGateway")
    private static let initialReconnectDelaySeconds: Double = 2.0
    private static let maxReconnectDelaySeconds: Double = 60.0
    private static let invalidSessionDelaySeconds: Double = 2.5
    private static let maxOAuthRefreshAttempts = 3
    private static let closeCodeAuthFailed = 4004
    private static let fatalCloseCodes: Set<Int> = [4004, 4010, 4011, 4012, 4013, 4014]
    private static let nonResumableCloseCodes: Set<Int> = [4003, 4007, 4009]
    private static let maxExternalAssetCacheEntries = 96

    private var currentToken: String
    private let useOAuthBearer: Bool
    private let tokenProvider: (@Sendable () async -> String?)?
    private let onRefreshToken: (@Sendable (String) async -> DiscordTokenRefreshOutcome)?
    private let onUserReady: (@Sendable (DiscordUserProfile) -> Void)?
    private let onAuthFailed: (@Sendable () -> Void)?

    private let session: URLSession
    private let ownsSession: Bool
    private var webSocketTask: URLSessionWebSocketTask?
    private var connectionLoopTask: Task<Void, Never>?
    private var heartbeatTask: Task<Void, Never>?

    private var closed = false
    private var isSessionReady = false
    private var sequence: Int = 0
    private var sessionId: String?
    private var resumeGatewayURL: String?
    private var awaitingAck = false
    private var immediateRetry = false
    private var oauthRefreshAttempts = 0
    private var currentStatus: String = "online"
    private var lastPresence: DiscordGatewayPresencePayload?
    private var deliveredPresence: DiscordGatewayPresencePayload?
    private var externalAssetCache: [String: String] = [:]
    private var externalAssetCacheOrder: [String] = []

    private var gatewayVersion: Int { useOAuthBearer ? 10 : 9 }
    private var defaultGatewayURL: String { "wss://gateway.discord.gg/?v=\(gatewayVersion)&encoding=json" }

    public init(
        token: String,
        useOAuthBearer: Bool,
        session: URLSession? = nil,
        tokenProvider: (@Sendable () async -> String?)? = nil,
        onRefreshToken: (@Sendable (String) async -> DiscordTokenRefreshOutcome)? = nil,
        onUserReady: (@Sendable (DiscordUserProfile) -> Void)? = nil,
        onAuthFailed: (@Sendable () -> Void)? = nil
    ) {
        self.currentToken = token
        self.useOAuthBearer = useOAuthBearer
        self.tokenProvider = tokenProvider
        self.onRefreshToken = onRefreshToken
        self.onUserReady = onUserReady
        self.onAuthFailed = onAuthFailed
        if let session {
            self.session = session
            self.ownsSession = false
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.httpShouldSetCookies = false
            cfg.httpCookieStorage = nil
            cfg.urlCache = nil
            cfg.timeoutIntervalForRequest = 15
            // WebSockets are long-lived; keep resource timeout very generous.
            cfg.timeoutIntervalForResource = 60 * 60 * 24
            self.session = URLSession(configuration: cfg)
            self.ownsSession = true
        }
    }

    public func isConnectedAndReady() -> Bool {
        !closed && isSessionReady && webSocketTask != nil
    }

    public func isClosed() -> Bool {
        closed
    }

    public func connect() {
        guard !closed else { return }
        if connectionLoopTask == nil {
            connectionLoopTask = Task { [weak self] in
                await self?.runConnectionLoop()
            }
        }
    }

    /// Publishes a live Rich Presence card for `request`.
    public func updateSong(_ request: DiscordGatewayUpdateRequest) async {
        guard !closed else { return }
        currentStatus = DiscordPresenceStatus.fromStored(request.status).rawValue
        connect()

        let resolvedAsset = await resolveArtworkAsset(for: request)
        guard !Task.isCancelled, !closed else { return }

        let nowMs = Int64(Date().timeIntervalSince1970 * 1000.0)
        let payload = Self.buildPresencePayload(
            from: request,
            largeImageAsset: resolvedAsset,
            nowMs: nowMs
        )
        lastPresence = payload
        await sendPresenceIfReady(payload)
    }

    /// Clears the Rich Presence card without closing the WebSocket so resuming playback is instant.
    public func clearActivity(status: String = "online") async {
        currentStatus = DiscordPresenceStatus.fromStored(status).rawValue
        let cleared = DiscordGatewayPresencePayload.cleared(status: currentStatus)
        lastPresence = cleared
        await sendPresenceIfReady(cleared)
    }

    /// Tears down the WebSocket cleanly, optionally clearing an active presence first.
    public func disconnect(clearFirst: Bool = true, status: String = "online") async {
        guard !closed else { return }
        let shouldClear = clearFirst && isSessionReady
        let wsToClose = webSocketTask
        closed = true
        heartbeatTask?.cancel()
        heartbeatTask = nil
        connectionLoopTask?.cancel()
        connectionLoopTask = nil

        if shouldClear, let ws = wsToClose {
            let cleared = DiscordGatewayPresencePayload.cleared(status: status)
            lastPresence = cleared
            if let text = Self.encodePresenceUpdateFrame(cleared) {
                // Best-effort bounded clear so a half-open socket cannot stall teardown for 15s.
                await withTaskGroup(of: Void.self) { group in
                    group.addTask {
                        try? await ws.send(.string(text))
                    }
                    group.addTask {
                        try? await Task.sleep(for: .milliseconds(750))
                    }
                    _ = await group.next()
                    group.cancelAll()
                }
            }
        }

        wsToClose?.cancel(with: .normalClosure, reason: nil)
        webSocketTask = nil
        isSessionReady = false
        deliveredPresence = nil
        if ownsSession {
            session.invalidateAndCancel()
        }
    }

    // MARK: - Connection Loop

    private func runConnectionLoop() async {
        var backoffSeconds = Self.initialReconnectDelaySeconds

        while !closed && !Task.isCancelled {
            let targetURLString: String
            if let resume = resumeGatewayURL, sessionId != nil, sequence > 0 {
                targetURLString = resume
            } else {
                targetURLString = defaultGatewayURL
            }
            guard let url = URL(string: targetURLString) else { break }

            var request = URLRequest(url: url)
            request.setValue(ReChordVersion.userAgent, forHTTPHeaderField: "User-Agent")

            let ws = session.webSocketTask(with: request)
            webSocketTask = ws
            isSessionReady = false
            awaitingAck = false
            deliveredPresence = nil
            ws.resume()

            var didOpen = false
            var closeCode: Int?

            while !closed && !Task.isCancelled {
                do {
                    let message = try await ws.receive()
                    didOpen = true
                    backoffSeconds = Self.initialReconnectDelaySeconds
                    switch message {
                    case .string(let text):
                        if let data = text.data(using: .utf8) {
                            await handleIncomingData(data)
                        }
                    case .data(let data):
                        await handleIncomingData(data)
                    @unknown default:
                        break
                    }
                } catch {
                    let rawCode = ws.closeCode.rawValue
                    if rawCode != 0 {
                        closeCode = rawCode
                    }
                    break
                }
            }

            teardownActiveSocket()

            if closed || Task.isCancelled { break }

            if let code = closeCode, Self.fatalCloseCodes.contains(code) {
                if code == Self.closeCodeAuthFailed,
                   useOAuthBearer,
                   let onRefreshToken,
                   oauthRefreshAttempts < Self.maxOAuthRefreshAttempts {
                    let outcome = await onRefreshToken(currentToken)
                    switch outcome {
                    case .refreshed(let newTokens) where !newTokens.accessToken.isEmpty:
                        oauthRefreshAttempts += 1
                        currentToken = newTokens.accessToken
                        forgetSession()
                        if oauthRefreshAttempts == 1 {
                            continue
                        }
                        try? await Task.sleep(for: .seconds(backoffSeconds))
                        backoffSeconds = min(Self.maxReconnectDelaySeconds, backoffSeconds * 2.0)
                        continue
                    case .transientFailure:
                        forgetSession()
                        try? await Task.sleep(for: .seconds(backoffSeconds))
                        backoffSeconds = min(Self.maxReconnectDelaySeconds, backoffSeconds * 2.0)
                        continue
                    case .revoked, .refreshed:
                        break
                    }
                }
                Self.logger.warning("Discord gateway fatal close code=\(code); stopping reconnect loop")
                forgetSession()
                closed = true
                if code == Self.closeCodeAuthFailed {
                    onAuthFailed?()
                }
                break
            }

            if !didOpen || (closeCode.map { Self.nonResumableCloseCodes.contains($0) } ?? false) {
                forgetSession()
            }

            if immediateRetry {
                immediateRetry = false
                continue
            }

            try? await Task.sleep(for: .seconds(backoffSeconds))
            backoffSeconds = min(Self.maxReconnectDelaySeconds, backoffSeconds * 2.0)
        }
        connectionLoopTask = nil
    }

    private func teardownActiveSocket() {
        isSessionReady = false
        awaitingAck = false
        deliveredPresence = nil
        heartbeatTask?.cancel()
        heartbeatTask = nil
        webSocketTask?.cancel(with: .goingAway, reason: nil)
        webSocketTask = nil
    }

    private func forgetSession() {
        resumeGatewayURL = nil
        sessionId = nil
        sequence = 0
    }

    // MARK: - Frame Handling

    private func handleIncomingData(_ data: Data) async {
        guard let frame = Self.parseIncomingFrame(from: data) else { return }
        if let seq = frame.seq {
            sequence = seq
        }
        guard let opcode = DiscordGatewayOpcode(rawValue: frame.op) else { return }

        switch opcode {
        case .hello:
            let intervalMs = Self.parseHeartbeatIntervalMs(from: frame.dataJSON)
            if sequence > 0, let sessionId, !sessionId.isEmpty {
                await sendResume(sessionId: sessionId)
            } else {
                await sendIdentify()
            }
            startHeartbeatLoop(intervalMs: intervalMs)

        case .dispatch:
            await handleDispatch(eventName: frame.eventName, dataJSON: frame.dataJSON)

        case .heartbeat:
            await sendHeartbeat()

        case .heartbeatAck:
            awaitingAck = false

        case .reconnect:
            immediateRetry = true
            webSocketTask?.cancel(with: .goingAway, reason: nil)

        case .invalidSession:
            forgetSession()
            try? await Task.sleep(for: .seconds(Self.invalidSessionDelaySeconds))
            guard !closed, !Task.isCancelled else { return }
            await sendIdentify()

        default:
            break
        }
    }

    private func handleDispatch(eventName: String?, dataJSON: Data?) async {
        switch eventName {
        case "READY":
            if let dataJSON,
               let json = try? JSONSerialization.jsonObject(with: dataJSON) as? [String: Any] {
                if let sid = json["session_id"] as? String, !sid.isEmpty {
                    sessionId = sid
                }
                if let resumeRaw = json["resume_gateway_url"] as? String, !resumeRaw.isEmpty {
                    resumeGatewayURL = Self.normalizeResumeGatewayURL(resumeRaw, version: gatewayVersion)
                }
                if let userObj = json["user"] as? [String: Any],
                   let profile = Self.parseReadyUserProfile(from: userObj) {
                    onUserReady?(profile)
                }
            }
            await onSessionBecameReady()

        case "RESUMED":
            await onSessionBecameReady()

        default:
            break
        }
    }

    private func onSessionBecameReady() async {
        oauthRefreshAttempts = 0
        isSessionReady = true
        if let presence = lastPresence {
            await sendPresenceIfReady(presence)
        }
    }

    private func startHeartbeatLoop(intervalMs: Int64) {
        heartbeatTask?.cancel()
        guard intervalMs > 0 else { return }
        awaitingAck = false
        let intervalSec = Double(intervalMs) / 1000.0
        let jitter = Double.random(in: 0.15...0.85) * intervalSec
        heartbeatTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(jitter))
            while !Task.isCancelled {
                guard let self else { return }
                let alive = await self.performHeartbeatTick()
                if !alive { return }
                try? await Task.sleep(for: .seconds(intervalSec))
            }
        }
    }

    private func performHeartbeatTick() async -> Bool {
        guard !closed, webSocketTask != nil else { return false }
        if awaitingAck {
            Self.logger.warning("Discord gateway heartbeat unacknowledged; dropping zombie socket")
            webSocketTask?.cancel(with: .goingAway, reason: nil)
            return false
        }
        awaitingAck = true
        return await sendHeartbeat()
    }

    // MARK: - Outgoing Frames

    private func resolveActiveToken() async -> String {
        if useOAuthBearer, let tokenProvider,
           let fresh = await tokenProvider(),
           !fresh.isEmpty {
            currentToken = fresh
        }
        return currentToken
    }

    @discardableResult
    private func sendHeartbeat() async -> Bool {
        guard let text = Self.encodeHeartbeatFrame(sequence: sequence) else { return false }
        return await sendText(text)
    }

    private func sendIdentify() async {
        let token = await resolveActiveToken()
        guard let text = Self.encodeIdentifyFrame(
            token: token,
            useOAuthBearer: useOAuthBearer,
            status: currentStatus
        ) else { return }
        _ = await sendText(text)
    }

    private func sendResume(sessionId: String) async {
        let token = await resolveActiveToken()
        guard let text = Self.encodeResumeFrame(
            token: token,
            useOAuthBearer: useOAuthBearer,
            sessionId: sessionId,
            sequence: sequence
        ) else { return }
        _ = await sendText(text)
    }

    private func sendPresenceIfReady(_ payload: DiscordGatewayPresencePayload) async {
        guard isSessionReady, webSocketTask != nil else { return }
        if deliveredPresence == payload { return }
        guard let text = Self.encodePresenceUpdateFrame(payload) else { return }
        if await sendText(text) {
            deliveredPresence = payload
        }
    }

    private func sendText(_ text: String) async -> Bool {
        guard let ws = webSocketTask else { return false }
        do {
            try await ws.send(.string(text))
            return true
        } catch {
            ws.cancel(with: .goingAway, reason: nil)
            return false
        }
    }

    // MARK: - Artwork Resolution & External Asset Mirroring

    private func resolveArtworkAsset(for request: DiscordGatewayUpdateRequest) async -> String? {
        let song = request.song
        var eagerCandidates: [String] = []
        if song.sourceKind != .jellyfin, !song.videoId.hasPrefix("jellyfin:"),
           let remote = song.thumbnailURL?.absoluteString {
            let normalized = DiscordRPCFormatter.normalizeArtworkURL(remote)
            if DiscordRPCFormatter.isPublicHTTPURL(normalized) {
                eagerCandidates.append(normalized)
            }
        }
        if !eagerCandidates.isEmpty && DiscordRPCFormatter.isYouTubeVideoId(song.videoId) {
            let ytFallback = "https://i.ytimg.com/vi/\(song.videoId)/hqdefault.jpg"
            if !eagerCandidates.contains(ytFallback) {
                eagerCandidates.append(ytFallback)
            }
        }

        for candidate in eagerCandidates {
            if let asset = await mirrorExternalAsset(urlString: candidate) {
                return asset
            }
        }

        if let lookedUp = await DiscordArtworkLookup.shared.resolve(
            song: song,
            source: request.artworkSource,
            localOnly: request.localOnly
        ), DiscordRPCFormatter.isPublicHTTPURL(lookedUp) {
            if let asset = await mirrorExternalAsset(urlString: lookedUp) {
                return asset
            }
        }
        return nil
    }

    private func mirrorExternalAsset(urlString: String) async -> String? {
        if let cached = externalAssetCache[urlString] {
            return cached
        }
        guard let imageURL = URL(string: urlString) else { return nil }
        let token = await resolveActiveToken()
        guard !token.isEmpty else { return nil }
        if let resolved = await DiscordOAuthClient.shared.resolveExternalAsset(
            accessToken: token,
            imageURL: imageURL,
            isBearer: useOAuthBearer
        ) {
            cacheExternalAsset(urlString: urlString, asset: resolved)
            return resolved
        }
        return nil
    }

    private func cacheExternalAsset(urlString: String, asset: String) {
        externalAssetCache[urlString] = asset
        if let idx = externalAssetCacheOrder.firstIndex(of: urlString) {
            externalAssetCacheOrder.remove(at: idx)
        }
        externalAssetCacheOrder.append(urlString)
        while externalAssetCacheOrder.count > Self.maxExternalAssetCacheEntries {
            let evicted = externalAssetCacheOrder.removeFirst()
            externalAssetCache.removeValue(forKey: evicted)
        }
    }

    // MARK: - Pure Static Frame & Payload Builders (Testable)

    public nonisolated static func buildPresencePayload(
        from request: DiscordGatewayUpdateRequest,
        largeImageAsset: String?,
        nowMs: Int64
    ) -> DiscordGatewayPresencePayload {
        let safeSpeed = (request.playbackSpeed.isFinite && request.playbackSpeed > 0) ? request.playbackSpeed : 1.0
        let songDurationMs = Int64((request.song.durationSeconds ?? 0) * 1000.0)
        let timestamps = DiscordRPCFormatter.computeTimestamps(
            nowMs: nowMs,
            positionMs: request.positionMs,
            durationMs: request.durationMs,
            songDurationMs: songDurationMs,
            playbackSpeed: safeSpeed
        )
        let titleWithRate = DiscordRPCFormatter.titleWithPlaybackRate(request.song.title, playbackSpeed: safeSpeed)
        let trackURL = DiscordRPCFormatter.watchURL(for: request.song)

        var buttons: [DiscordPresenceButton] = []
        if request.button1Visible, let trackURL {
            let template = request.button1Text.isEmpty ? DiscordRPCFormatter.defaultButton1 : request.button1Text
            let resolved = DiscordRPCFormatter.resolveVariables(template, song: request.song)
            let label = DiscordRPCFormatter.sanitizeButtonLabel(resolved, fallback: DiscordRPCFormatter.defaultButton1)
            buttons.append(DiscordPresenceButton(label: label, url: trackURL))
        }
        if request.button2Visible {
            let template = request.button2Text.isEmpty ? DiscordRPCFormatter.defaultButton2 : request.button2Text
            let resolved = DiscordRPCFormatter.resolveVariables(template, song: request.song)
            let label = DiscordRPCFormatter.sanitizeButtonLabel(resolved, fallback: DiscordRPCFormatter.defaultButton2)
            buttons.append(DiscordPresenceButton(label: label, url: DiscordRPCFormatter.projectURL))
        }

        let name = DiscordRPCFormatter.sanitizeActivityName(
            request.activityName,
            fallback: DiscordRPCFormatter.defaultAppName
        )
        let details = DiscordRPCFormatter.sanitizePresenceField(titleWithRate)
        let state = DiscordRPCFormatter.sanitizePresenceField(request.song.artist)
        let largeText = DiscordRPCFormatter.sanitizePresenceField(request.audioQuality)

        return DiscordGatewayPresencePayload(
            status: DiscordPresenceStatus.fromStored(request.status).rawValue,
            afk: true,
            sinceMs: nowMs,
            activityName: name,
            details: details,
            detailsURL: trackURL,
            state: state,
            activityType: request.activityKind.gatewayTypeCode,
            statusDisplayType: request.useDetails ? 2 : 1,
            startTimeMs: timestamps.startMs,
            endTimeMs: timestamps.endMs,
            largeImage: largeImageAsset,
            largeText: largeText,
            buttons: buttons,
            applicationId: DiscordApplication.clientId
        )
    }

    public nonisolated static func encodeHeartbeatFrame(sequence: Int) -> String? {
        let dVal: Any = sequence > 0 ? sequence : NSNull()
        return serializeJSON(["op": DiscordGatewayOpcode.heartbeat.rawValue, "d": dVal])
    }

    public nonisolated static func encodeIdentifyFrame(
        token: String,
        useOAuthBearer: Bool,
        status: String = "online"
    ) -> String? {
        if useOAuthBearer {
            let bearer = token.hasPrefix("Bearer ") ? token : "Bearer \(token)"
            let d: [String: Any] = [
                "token": bearer,
                "intents": 0,
                "compress": false,
                "properties": [
                    "os": "iOS",
                    "browser": "Discord iOS",
                    "device": DiscordApplication.clientId,
                ],
            ]
            return serializeJSON(["op": DiscordGatewayOpcode.identify.rawValue, "d": d])
        }
        let d: [String: Any] = [
            "token": token,
            "capabilities": 16381,
            "compress": false,
            "properties": [
                "os": "iOS",
                "browser": "Discord iOS",
                "device": "iPhone",
            ],
            "presence": [
                "status": DiscordPresenceStatus.fromStored(status).rawValue,
                "since": 0,
                "activities": [],
                "afk": false,
            ],
        ]
        return serializeJSON(["op": DiscordGatewayOpcode.identify.rawValue, "d": d])
    }

    public nonisolated static func encodeResumeFrame(
        token: String,
        useOAuthBearer: Bool,
        sessionId: String,
        sequence: Int
    ) -> String? {
        let formattedToken = (useOAuthBearer && !token.hasPrefix("Bearer ")) ? "Bearer \(token)" : token
        let d: [String: Any] = [
            "token": formattedToken,
            "session_id": sessionId,
            "seq": sequence,
        ]
        return serializeJSON(["op": DiscordGatewayOpcode.resume.rawValue, "d": d])
    }

    public nonisolated static func encodePresenceUpdateFrame(_ payload: DiscordGatewayPresencePayload) -> String? {
        var activities: [[String: Any]] = []
        if let name = payload.activityName {
            var activity: [String: Any] = [
                "name": name,
                "type": payload.activityType,
                "status_display_type": payload.statusDisplayType,
            ]
            if let details = payload.details { activity["details"] = details }
            if let detailsURL = payload.detailsURL { activity["details_url"] = detailsURL }
            if let state = payload.state { activity["state"] = state }
            if let appId = payload.applicationId, !appId.isEmpty { activity["application_id"] = appId }
            if payload.startTimeMs != nil || payload.endTimeMs != nil {
                var ts: [String: Any] = [:]
                if let start = payload.startTimeMs { ts["start"] = start }
                if let end = payload.endTimeMs { ts["end"] = end }
                activity["timestamps"] = ts
            }
            if payload.largeImage != nil || payload.largeText != nil {
                var assets: [String: Any] = [:]
                if let img = payload.largeImage { assets["large_image"] = img }
                if let txt = payload.largeText { assets["large_text"] = txt }
                activity["assets"] = assets
            }
            if !payload.buttons.isEmpty {
                activity["buttons"] = payload.buttons.map(\.label)
                activity["metadata"] = ["button_urls": payload.buttons.map(\.url)]
            }
            activities.append(activity)
        }
        var d: [String: Any] = [
            "activities": activities,
            "afk": payload.afk,
            "status": payload.status,
        ]
        if let since = payload.sinceMs {
            d["since"] = since
        } else {
            d["since"] = NSNull()
        }
        return serializeJSON(["op": DiscordGatewayOpcode.presenceUpdate.rawValue, "d": d])
    }

    public nonisolated static func parseIncomingFrame(from data: Data) -> DiscordGatewayFrame? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let op = json["op"] as? Int else {
            return nil
        }
        let seq = json["s"] as? Int
        let eventName = json["t"] as? String
        var dataJSON: Data?
        if let dObj = json["d"], !(dObj is NSNull) {
            dataJSON = try? JSONSerialization.data(withJSONObject: dObj)
        }
        return DiscordGatewayFrame(op: op, seq: seq, eventName: eventName, dataJSON: dataJSON)
    }

    public nonisolated static func parseHeartbeatIntervalMs(from dataJSON: Data?) -> Int64 {
        guard let dataJSON,
              let json = try? JSONSerialization.jsonObject(with: dataJSON) as? [String: Any] else {
            return 41_250
        }
        let raw: Int64
        if let i64 = json["heartbeat_interval"] as? Int64, i64 > 0 {
            raw = i64
        } else if let i = json["heartbeat_interval"] as? Int, i > 0 {
            raw = Int64(i)
        } else {
            return 41_250
        }
        return min(300_000, max(5_000, raw))
    }

    public nonisolated static func normalizeResumeGatewayURL(_ raw: String, version: Int) -> String {
        let fallback = "wss://gateway.discord.gg/?v=\(version)&encoding=json"
        let base = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty,
              let comps = URLComponents(string: base),
              comps.scheme?.lowercased() == "wss",
              comps.user == nil,
              comps.password == nil,
              let host = comps.host?.lowercased(),
              host == "gateway.discord.gg" || host.hasSuffix(".discord.gg") else {
            return fallback
        }
        if base.contains("?") { return base }
        let trimmed = base.hasSuffix("/") ? String(base.dropLast()) : base
        return "\(trimmed)/?v=\(version)&encoding=json"
    }

    public nonisolated static func parseReadyUserProfile(from userObj: [String: Any]) -> DiscordUserProfile? {
        let id = (userObj["id"] as? String) ?? ""
        let username = (userObj["username"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !username.isEmpty else { return nil }
        let globalName = (userObj["global_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let display = (globalName?.isEmpty == false) ? globalName! : username
        let avatarHash = userObj["avatar"] as? String
        return DiscordUserProfile(id: id, username: username, displayName: display, avatarHash: avatarHash)
    }

    private nonisolated static func serializeJSON(_ object: [String: Any]) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }
}
