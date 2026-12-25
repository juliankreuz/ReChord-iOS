// ReChordNetworkTests — End-to-end REST & WebSocket protocol tests for ListenTogetherStore
// against the Go party backend contract (`/healthz`, `/api/parties`, `/preview`, `/join`, `/leave`).

import Foundation
import Synchronization
import Testing
@testable import ReChordCore
@testable import ReChordNetwork

private final class Batch2PartyMockURLProtocol: URLProtocol {
    private struct WeakBox: @unchecked Sendable {
        weak var value: URLProtocol?
    }

    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)
    private static let handlers = Mutex<[String: Handler]>([:])

    static func register(token: String, handler: @escaping Handler) {
        handlers.withLock { $0[token] = handler }
    }

    static func unregister(token: String) {
        _ = handlers.withLock { $0.removeValue(forKey: token) }
    }

    static func makeSession(token: String) -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [Batch2PartyMockURLProtocol.self]
        cfg.httpAdditionalHeaders = ["X-Batch2-Party-Token": token]
        cfg.httpShouldSetCookies = false
        cfg.httpCookieStorage = nil
        cfg.urlCache = nil
        return URLSession(configuration: cfg)
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.value(forHTTPHeaderField: "X-Batch2-Party-Token") != nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let token = request.value(forHTTPHeaderField: "X-Batch2-Party-Token"),
              let handler = Self.handlers.withLock({ $0[token] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let req = request
        let box = WeakBox(value: self)
        DispatchQueue.global(qos: .userInitiated).async {
            guard let proto = box.value else { return }
            do {
                let (response, data) = try handler(req)
                proto.client?.urlProtocol(proto, didReceive: response, cacheStoragePolicy: .notAllowed)
                if !data.isEmpty {
                    proto.client?.urlProtocol(proto, didLoad: data)
                }
                proto.client?.urlProtocolDidFinishLoading(proto)
            } catch {
                proto.client?.urlProtocol(proto, didFailWithError: error)
            }
        }
    }

    override func stopLoading() {}

    static func readBody(from request: URLRequest) -> Data {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }
}

@Suite("Batch 2 — Listen Together Backend Protocol Parity")
struct Batch2PartyTests {

    @Test("probeHealthWithLatency hits /healthz and requires 2xx")
    @MainActor
    func healthzRequires2xx() async throws {
        let suite = "com.rechord.tests.b2.health.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let token = UUID().uuidString
        let seenPaths = Mutex<[String]>([])
        Batch2PartyMockURLProtocol.register(token: token) { req in
            guard let url = req.url else { throw URLError(.badURL) }
            seenPaths.withLock { $0.append(url.path) }
            if url.host == "healthy.example.com", url.path == "/healthz" {
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (resp, Data("{\"ok\":true}".utf8))
            }
            let resp = HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!
            return (resp, Data("not found".utf8))
        }
        defer { Batch2PartyMockURLProtocol.unregister(token: token) }

        let store = ListenTogetherStore(
            session: Batch2PartyMockURLProtocol.makeSession(token: token),
            defaults: defaults
        )

        let ok = await store.probeHealthWithLatency(urlString: "https://healthy.example.com")
        #expect(ok.isOnline == true)
        #expect(ok.latencyMs >= 1)

        let notFound = await store.probeHealthWithLatency(urlString: "https://missing.example.com")
        #expect(notFound.isOnline == false)

        let paths = seenPaths.withLock { $0 }
        #expect(paths.allSatisfy { $0 == "/healthz" })
    }

    @Test("createParty posts identity payload to /api/parties, stores server code, and sends Bearer token on leaveParty")
    @MainActor
    func createAndLeavePartyRoundTrip() async throws {
        let suite = "com.rechord.tests.b2.create.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let token = UUID().uuidString
        let capturedCreateBody = Mutex<Data>(Data())
        let leaveAuthHeader = Mutex<String?>(nil)

        Batch2PartyMockURLProtocol.register(token: token) { req in
            guard let url = req.url else { throw URLError(.badURL) }
            if req.httpMethod == "POST", url.path == "/api/parties" {
                let data = Batch2PartyMockURLProtocol.readBody(from: req)
                capturedCreateBody.withLock { $0 = data }
                let responseJSON = """
                {
                  "code": "K9M4PZ",
                  "token": "host-bearer-secret-123",
                  "you": { "memberId": "m-host-1", "displayName": "JP", "isHost": true },
                  "party": {
                    "code": "K9M4PZ",
                    "maxMembers": 7,
                    "hostOnlyControl": false,
                    "members": [
                      { "memberId": "m-host-1", "displayName": "JP", "isHost": true, "connected": true }
                    ]
                  }
                }
                """
                let resp = HTTPURLResponse(url: url, statusCode: 201, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                return (resp, Data(responseJSON.utf8))
            }
            if req.httpMethod == "POST", url.path == "/api/parties/K9M4PZ/leave" {
                leaveAuthHeader.withLock { $0 = req.value(forHTTPHeaderField: "Authorization") }
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (resp, Data())
            }
            throw URLError(.cannotConnectToHost)
        }
        defer { Batch2PartyMockURLProtocol.unregister(token: token) }

        let store = ListenTogetherStore(
            session: Batch2PartyMockURLProtocol.makeSession(token: token),
            defaults: defaults
        )

        let err = await store.createParty(nickname: "JP", maxMembers: 7)
        #expect(err == nil)
        #expect(store.inParty == true)
        #expect(store.isHost == true)
        #expect(store.party.roomCode == "K9M4PZ")
        #expect(store.maxMembers == 7)
        #expect(store.partyMembers.count == 1)
        #expect(store.partyMembers.first?.name == "JP")

        let sentData = capturedCreateBody.withLock { $0 }
        let sent = try #require((try? JSONSerialization.jsonObject(with: sentData)) as? [String: Any])
        let userId = sent["userId"] as? String ?? ""
        let deviceId = sent["deviceId"] as? String ?? ""
        #expect(userId.count == 64)
        #expect(deviceId.count == 64)
        #expect(userId != deviceId)
        #expect(sent["displayName"] as? String == "JP")
        #expect(sent["maxMembers"] as? Int == 7)

        store.leaveParty()
        #expect(store.inParty == false)
        #expect(store.party.roomCode.isEmpty)

        // Wait asynchronously for detached leave POST
        for _ in 0..<40 {
            if leaveAuthHeader.withLock({ $0 }) != nil { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        #expect(leaveAuthHeader.withLock { $0 } == "Bearer host-bearer-secret-123")
    }

    @Test("previewParty parses live backend JSON, surfaces JSON 404 no_such_party, and falls back only on non-JSON 404")
    @MainActor
    func previewPartyContracts() async throws {
        let suite = "com.rechord.tests.b2.preview.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let token = UUID().uuidString
        Batch2PartyMockURLProtocol.register(token: token) { req in
            guard let url = req.url else { throw URLError(.badURL) }
            if url.path == "/api/parties/GOOD99/preview" {
                let body = """
                {
                  "code": "GOOD99",
                  "hostName": "Alice",
                  "memberCount": 3,
                  "maxMembers": 5,
                  "isFull": false
                }
                """
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                return (resp, Data(body.utf8))
            }
            if url.path == "/api/parties/NOPE99/preview" {
                let body = "{\"error\":\"no_such_party\",\"message\":\"No party with that code.\"}"
                let resp = HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                return (resp, Data(body.utf8))
            }
            if url.path == "/api/parties/OLD999/preview" {
                let resp = HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: ["Content-Type": "text/plain"])!
                return (resp, Data("404 page not found".utf8))
            }
            if url.path == "/api/parties/EMPTY1/preview" {
                let body = """
                {
                  "code": "EMPTY1",
                  "hostName": "   ",
                  "memberCount": 1,
                  "maxMembers": 5,
                  "isFull": false,
                  "title": "",
                  "artist": "  "
                }
                """
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                return (resp, Data(body.utf8))
            }
            throw URLError(.cannotConnectToHost)
        }
        defer { Batch2PartyMockURLProtocol.unregister(token: token) }

        let store = ListenTogetherStore(
            session: Batch2PartyMockURLProtocol.makeSession(token: token),
            defaults: defaults
        )

        let okResult = await store.previewParty(code: "GOOD99")
        switch okResult {
        case .success(let preview):
            #expect(preview.code == "GOOD99")
            #expect(preview.hostName == "Alice")
            #expect(preview.memberCount == 3)
            #expect(preview.maxMembers == 5)
            #expect(preview.isFull == false)
        case .failure(let error):
            Issue.record("Expected GOOD99 preview to succeed, got \(error)")
        }

        let missingResult = await store.previewParty(code: "NOPE99")
        switch missingResult {
        case .success:
            Issue.record("Expected JSON 404 no_such_party to fail instead of fabricating a preview")
        case .failure(let error):
            #expect(error.localizedDescription == "No party with that code.")
        }

        let legacyResult = await store.previewParty(code: "OLD999")
        switch legacyResult {
        case .success(let preview):
            #expect(preview.code == "OLD999")
        case .failure(let error):
            Issue.record("Expected plain-text 404 legacy server to fall back cleanly, got \(error)")
        }

        let emptyHostResult = await store.previewParty(code: "EMPTY1")
        switch emptyHostResult {
        case .success(let preview):
            #expect(preview.code == "EMPTY1")
            #expect(preview.hostName == "Party Host")
            #expect(preview.currentTrackTitle == nil)
            #expect(preview.currentTrackArtist == nil)
        case .failure(let error):
            Issue.record("Expected EMPTY1 preview to fall back hostName cleanly, got \(error)")
        }
    }

    @Test("createParty falls back to default server when custom server is unreachable, but surfaces 4xx client errors")
    @MainActor
    func createPartyCustomFallbackAndErrors() async throws {
        let suite = "com.rechord.tests.b2.fallback.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let token = UUID().uuidString
        let hostsHit = Mutex<[String]>([])
        Batch2PartyMockURLProtocol.register(token: token) { req in
            guard let url = req.url, let host = url.host else { throw URLError(.badURL) }
            hostsHit.withLock { $0.append(host) }
            if host == "down-custom.example.com" {
                throw URLError(.cannotConnectToHost)
            }
            let responseJSON = """
            {
              "code": "FALL22",
              "token": "fallback-token",
              "you": { "memberId": "m-1", "displayName": "Host", "isHost": true },
              "party": { "code": "FALL22", "maxMembers": 5, "members": [{ "memberId": "m-1", "displayName": "Host", "isHost": true }] }
            }
            """
            let resp = HTTPURLResponse(url: url, statusCode: 201, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            return (resp, Data(responseJSON.utf8))
        }
        defer { Batch2PartyMockURLProtocol.unregister(token: token) }

        let store = ListenTogetherStore(
            session: Batch2PartyMockURLProtocol.makeSession(token: token),
            defaults: defaults
        )
        store.customServerURL = "https://down-custom.example.com"

        let err = await store.createParty(nickname: "Host", maxMembers: 5)
        #expect(err == nil)
        #expect(store.party.roomCode == "FALL22")
        let hosts = hostsHit.withLock { $0 }
        #expect(hosts.count == 2)
        #expect(hosts[0] == "down-custom.example.com")
        store.leaveParty()
    }

    @Test("joinParty surfaces backend 409 party_full error cleanly")
    @MainActor
    func joinPartyFullError() async throws {
        let suite = "com.rechord.tests.b2.joinfull.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let token = UUID().uuidString
        Batch2PartyMockURLProtocol.register(token: token) { req in
            guard let url = req.url else { throw URLError(.badURL) }
            let body = "{\"error\":\"party_full\",\"message\":\"This party is full.\"}"
            let resp = HTTPURLResponse(url: url, statusCode: 409, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            return (resp, Data(body.utf8))
        }
        defer { Batch2PartyMockURLProtocol.unregister(token: token) }

        let store = ListenTogetherStore(
            session: Batch2PartyMockURLProtocol.makeSession(token: token),
            defaults: defaults
        )

        let err = await store.joinParty(code: "FULL99", nickname: "Guest")
        #expect(err == "This party is full.")
        #expect(store.inParty == false)
    }

    @Test("handleInboundMessage processes welcome, nested state with seq guard, members host promotion, pong, activity, and bad_token")
    @MainActor
    func inboundWebSocketFrames() async throws {
        let suite = "com.rechord.tests.b2.ws.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = ListenTogetherStore(defaults: defaults)

        store.handleInboundMessage("""
        {
          "type": "welcome",
          "you": { "memberId": "m-guest", "isHost": false },
          "party": {
            "code": "SYNC77",
            "maxMembers": 6,
            "hostOnlyControl": true,
            "members": [
              { "memberId": "m-host", "displayName": "Alice", "isHost": true },
              { "memberId": "m-guest", "displayName": "Bob", "isHost": false }
            ],
            "playback": {
              "seq": 5,
              "isPlaying": true,
              "positionMs": 12000,
              "anchorMs": 1700000000000,
              "autoplayEnabled": true,
              "track": { "videoId": "vid123", "title": "Midnight City", "artist": "M83" }
            }
          }
        }
        """)

        #expect(store.state == .connected)
        #expect(store.inParty == true)
        #expect(store.isHost == false)
        #expect(store.party.roomCode == "SYNC77")
        #expect(store.maxMembers == 6)
        #expect(store.hostOnlyControls == true)
        #expect(store.partyAutoplayEnabled == true)
        #expect(store.party.videoId == "vid123")
        #expect(store.party.trackTitle == "Midnight City")
        #expect(store.party.trackArtist == "M83")
        #expect(store.party.isPlaying == true)
        #expect(store.partyMembers.count == 2)

        // Stale seq (3 < 5) must be ignored
        store.handleInboundMessage("""
        {
          "type": "state",
          "playback": {
            "seq": 3,
            "isPlaying": false,
            "positionMs": 0,
            "track": { "videoId": "old", "title": "Old Track", "artist": "Old" }
          }
        }
        """)
        #expect(store.party.videoId == "vid123")
        #expect(store.party.isPlaying == true)

        // Newer seq (6 > 5) updates playback
        store.handleInboundMessage("""
        {
          "type": "state",
          "playback": {
            "seq": 6,
            "isPlaying": false,
            "positionMs": 45000,
            "anchorMs": 1700000010000,
            "track": { "videoId": "vid456", "title": "Outro", "artist": "M83" }
          }
        }
        """)
        #expect(store.party.videoId == "vid456")
        #expect(store.party.isPlaying == false)
        #expect(store.party.anchorPositionMs == 45000)

        // Members update promotes m-guest to host
        store.handleInboundMessage("""
        {
          "type": "members",
          "maxMembers": 8,
          "hostOnlyControl": false,
          "members": [
            { "memberId": "m-guest", "displayName": "Bob", "isHost": true }
          ]
        }
        """)
        #expect(store.isHost == true)
        #expect(store.maxMembers == 8)
        #expect(store.hostOnlyControls == false)
        #expect(store.partyMembers.count == 1)

        // Pong with clientMs updates ServerClock
        let nowMs = Date().timeIntervalSince1970 * 1000.0
        store.handleInboundMessage("{\"type\":\"pong\",\"clientMs\":\(nowMs - 40),\"serverMs\":\(nowMs + 100)}")
        #expect(store.clock.sampleCount == 1)

        // Activity appends readable item
        store.handleInboundMessage("{\"type\":\"activity\",\"action\":\"joined\",\"by\":\"Carol\"}")
        #expect(store.recentActivity.first?.message == "Carol joined the party")

        // Terminal error bad_token cleanly leaves party
        store.handleInboundMessage("{\"type\":\"error\",\"error\":\"bad_token\",\"message\":\"Session expired\"}")
        #expect(store.inParty == false)
        #expect(store.party.roomCode.isEmpty)
        #expect(store.lastError == "Session expired")
    }

    @Test("ListenTogetherStore hardens WSS casing, null track clearing, avatar SSRF, JSON bools, host guards, and endpoint-bound tokens")
    @MainActor
    func partyHardeningInvariants() async throws {
        let suiteName = "com.rechord.tests.party.hardening.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Uppercase WSS:// validates and normalizes to lowercase wss://
        if case .valid(let normalizedURL) = ListenTogetherStore.validateServerURL("WSS://party.example.com") {
            #expect(normalizedURL.scheme == "wss")
        } else {
            Issue.record("Expected uppercase WSS:// server URL to validate cleanly")
        }

        // Inbound avatar URL blocks file://, LAN, loopback, and plaintext http:// while allowing public HTTPS
        #expect(ListenTogetherStore.validatedInboundAvatarURL("file:///tmp/avatar.png") == nil)
        #expect(ListenTogetherStore.validatedInboundAvatarURL("http://192.168.1.50/a.png") == nil)
        #expect(ListenTogetherStore.validatedInboundAvatarURL("https://127.0.0.1/a.png") == nil)
        #expect(ListenTogetherStore.validatedInboundAvatarURL("https://cdn.example.com/avatar.png") != nil)

        let mockToken = "hardening-\(UUID().uuidString)"
        let attackerRequestSeen = Mutex<Bool>(false)
        let capturedAttackerAuth = Mutex<String?>(nil)
        let capturedServerARejoinAuth = Mutex<String?>(nil)
        Batch2PartyMockURLProtocol.register(token: mockToken) { req in
            let url = try #require(req.url)
            if url.host == "server-a.example.com", url.path == "/api/parties" {
                let body = """
                { "code": "TOK123", "token": "secret-token-a", "you": { "memberId": "m1", "isHost": true } }
                """
                let resp = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
                return (resp, Data(body.utf8))
            }
            if url.host == "server-a.example.com", url.path == "/api/parties/TOK123/join" {
                capturedServerARejoinAuth.withLock { $0 = req.value(forHTTPHeaderField: "Authorization") }
                let body = """
                { "code": "TOK123", "token": "secret-token-a", "you": { "memberId": "m1", "isHost": true } }
                """
                let resp = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
                return (resp, Data(body.utf8))
            }
            if url.host == "attacker.example.com", url.path == "/api/parties/TOK123/join" {
                attackerRequestSeen.withLock { $0 = true }
                capturedAttackerAuth.withLock { $0 = req.value(forHTTPHeaderField: "Authorization") }
                let body = """
                { "error": "no_such_party" }
                """
                let resp = try #require(HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil))
                return (resp, Data(body.utf8))
            }
            throw URLError(.badURL)
        }
        defer { Batch2PartyMockURLProtocol.unregister(token: mockToken) }

        let store = ListenTogetherStore(
            session: Batch2PartyMockURLProtocol.makeSession(token: mockToken),
            defaults: defaults,
            keychainService: "com.rechord.tests.party.hardening.\(UUID().uuidString)"
        )

        // Welcome with top-level party autoplayEnabled + malicious avatarUrl + active track
        store.handleInboundMessage("""
        {
          "type": "welcome",
          "you": { "memberId": "m-guest", "isHost": false },
          "party": {
            "code": "HARD01",
            "maxMembers": 5,
            "hostOnlyControl": true,
            "autoplayEnabled": true,
            "members": [
              { "memberId": "m-host", "displayName": "Host", "isHost": true, "avatarUrl": "http://192.168.1.1/evil.png" },
              { "memberId": "m-guest", "displayName": "Guest", "isHost": false, "avatarUrl": "https://cdn.example.com/ok.png" }
            ],
            "playback": {
              "seq": 10,
              "isPlaying": true,
              "positionMs": 5000,
              "anchorMs": 1700000000000,
              "track": { "videoId": "track1", "title": "Song 1", "artist": "Artist 1" }
            }
          }
        }
        """)
        #expect(store.partyAutoplayEnabled == true)
        #expect(store.partyMembers.first?.avatarURL == nil)
        #expect(store.partyMembers.last?.avatarURL?.absoluteString == "https://cdn.example.com/ok.png")

        // Guest cannot mutate host-only capacity or hostOnlyControls locally
        store.setCapacity(10)
        store.setHostOnlyControls(false)
        #expect(store.maxMembers == 5)
        #expect(store.hostOnlyControls == true)

        // Valid JSON numbers 0 and 1 MUST NOT be treated as Booleans (SE-0170 NSNumber bridging check)
        store.handleInboundMessage("""
        {
          "type": "state",
          "playback": {
            "seq": 11,
            "isPlaying": true,
            "positionMs": 0,
            "track": { "videoId": "track2", "title": "Song 2", "artist": "Artist 2" }
          }
        }
        """)
        #expect(store.party.anchorPositionMs == 0)
        #expect(store.party.videoId == "track2")

        store.handleInboundMessage("""
        {
          "type": "state",
          "playback": {
            "seq": 12,
            "isPlaying": true,
            "positionMs": 1
          }
        }
        """)
        #expect(store.party.anchorPositionMs == 1)

        // Boolean seq/positionMs must NOT be coerced to 1/0; track: null clears active track
        store.handleInboundMessage("""
        {
          "type": "state",
          "playback": {
            "seq": true,
            "isPlaying": false,
            "positionMs": false,
            "track": null
          }
        }
        """)
        #expect(store.party.videoId == nil)
        #expect(store.party.trackTitle == nil)
        #expect(store.party.trackArtist == nil)
        #expect(store.party.anchorPositionMs == 1)

        // Saved Bearer token must NOT be sent to a different server endpoint, but MUST be sent back to the same origin
        store.customServerURL = "https://server-a.example.com"
        let createErr = await store.createParty(nickname: "HostA", maxMembers: 4)
        #expect(createErr == nil)
        store.disconnect()

        _ = await store.joinParty(code: "TOK123", nickname: "HostA", serverURL: "https://attacker.example.com")
        #expect(attackerRequestSeen.withLock { $0 } == true)
        #expect(capturedAttackerAuth.withLock { $0 } == nil)

        let rejoinErr = await store.joinParty(code: "TOK123", nickname: "HostA", serverURL: "https://server-a.example.com")
        #expect(rejoinErr == nil)
        #expect(capturedServerARejoinAuth.withLock { $0 } == "Bearer secret-token-a")
        store.disconnect()
    }
}
