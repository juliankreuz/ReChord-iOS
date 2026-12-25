import CryptoKit
import Foundation
import Observation
import ReChordCore
import Synchronization

extension ListenTogetherStore {
    func openPartySocket(code: String, token: String?, endpoint: String) {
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

    func startReceiveLoop(task: URLSessionWebSocketTask, generation: UInt64) {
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

    func scheduleReconnectIfActive(generation: UInt64) {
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

    func startPingLoop(task: URLSessionWebSocketTask, generation: UInt64) {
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

    func applyPartySnapshot(_ partyJSON: [String: Any], fallbackCode: String) {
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

    static let maxPartyMembersParsed = 64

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

    func applyMembersList(_ memberDicts: [[String: Any]]) {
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

    func applyPlaybackSnapshot(_ playback: [String: Any], nowMs: Double) {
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

    static func jsonDouble(_ raw: Any?) -> Double? {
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

    static func jsonInt64(_ raw: Any?) -> Int64? {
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
