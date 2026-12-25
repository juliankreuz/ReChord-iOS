import CryptoKit
import Foundation
import Observation
import ReChordCore
import Synchronization

extension ListenTogetherStore {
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

    func activatePartySession(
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

    func resetLocalPartyState(clearError: Bool) {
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

    func handleTerminalServerDisconnect(message: String?) {
        clearBearerToken()
        disconnect()
        resetLocalPartyState(clearError: false)
        if let message, !message.isEmpty {
            lastError = message
        }
    }

    func appendActivity(_ message: String) {
        recentActivity.insert(PartyActivityItem(message: message), at: 0)
        if recentActivity.count > 12 {
            recentActivity = Array(recentActivity.prefix(12))
        }
    }

    func sendControlPayload(_ dict: [String: Any]) {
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
}
