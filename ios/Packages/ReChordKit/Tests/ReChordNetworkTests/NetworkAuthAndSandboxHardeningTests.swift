// ReChordNetworkTests — Wave 2 regression tests for Downloads, WebDAV, Discord OAuth,
// ListenBrainz, Listen Together, StreamResolver, AddonClient, JS Sandbox, Secure DNS,
// PlaylistLinkImporter, and LyricsService hardening.

import Foundation
import Synchronization
import Testing
@testable import ReChordCore
@testable import ReChordNetwork

/// Thread-safe URLProtocol stub scoped per test using a custom header/host router.
private final class Wave2MockURLProtocol: URLProtocol {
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
        cfg.protocolClasses = [Wave2MockURLProtocol.self]
        cfg.httpAdditionalHeaders = ["X-Wave2-Test-Token": token]
        cfg.httpShouldSetCookies = false
        cfg.httpCookieStorage = nil
        cfg.urlCache = nil
        return URLSession(configuration: cfg)
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.value(forHTTPHeaderField: "X-Wave2-Test-Token") != nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let token = request.value(forHTTPHeaderField: "X-Wave2-Test-Token"),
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
        guard let stream = request.httpBodyStream else {
            return Data()
        }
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

@Suite("Wave 2 Network, Auth, Sandbox & Downloads Hardening")
struct Wave2NetworkHardeningTests {

    // MARK: - DownloadStore (H30, M22)

    @Test("DownloadStore rejects path traversal, quarantines corrupt index, and treats URLError.cancelled cleanly")
    @MainActor
    func downloadStoreTraversalCorruptAndCancellation() async throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord_w2_dl_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        // Path traversal containment
        #expect(DownloadStore.safeChildURL(base: base, relativePath: "../escape.flac") == nil)
        #expect(DownloadStore.safeChildURL(base: base, relativePath: "sub/../../escape.flac") == nil)
        #expect(DownloadStore.safeChildURL(base: base, relativePath: "/etc/passwd") == nil)
        #expect(DownloadStore.safeChildURL(base: base, relativePath: "Artist/Album/Track.flac") != nil)

        // Corrupt index write-lock & quarantine
        let idxURL = base.appendingPathComponent("downloads-index.json")
        let garbage = Data("{{corrupt_index".utf8)
        try garbage.write(to: idxURL)

        let token = UUID().uuidString
        Wave2MockURLProtocol.register(token: token) { _ in
            throw URLError(.cancelled)
        }
        defer { Wave2MockURLProtocol.unregister(token: token) }

        let store = DownloadStore(
            directory: base,
            documentsDirectory: base,
            session: Wave2MockURLProtocol.makeSession(token: token)
        )
        #expect(store.isIndexWriteLocked == true)
        let files = try FileManager.default.contentsOfDirectory(atPath: base.path)
        #expect(files.contains(where: { $0.hasPrefix("downloads-index.corrupt-") }))

        // URLError.cancelled must clear active state instead of recording `.failed`
        let song = Song(videoId: "dl_cancel_1", title: "Cancel Test", artist: "Artist")
        let stream = ResolvedStream(
            url: URL(string: "https://cdn.example.com/audio.flac")!,
            headers: ["X-Wave2-Test-Token": token],
            mimeType: "audio/flac",
            codecName: "FLAC"
        )
        store.enqueueDownload(
            song: song,
            stream: stream,
            options: DownloadRequestOptions(saveMode: .appPrivate, wifiOnly: false)
        )
        for _ in 0..<40 where store.activeTaskCount > 0 {
            try? await Task.sleep(for: .milliseconds(25))
        }
        #expect(store.activeStates["dl_cancel_1"] == nil)
        #expect(try Data(contentsOf: idxURL) == garbage)
    }

    @Test("DownloadStore preserves existing file on failed re-download and atomically replaces it on success")
    @MainActor
    func downloadStoreAtomicReplacement() async throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord_w2_dl_atom_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let payloadV1 = Data("V1_FLAC_BYTES".utf8)
        let payloadV2 = Data("V2_UPDATED_FLAC_BYTES".utf8)
        let mode = Mutex<Int>(1) // 1 = v1 200, 2 = 500 fail, 3 = v2 200
        let token = UUID().uuidString
        Wave2MockURLProtocol.register(token: token) { req in
            switch mode.withLock({ $0 }) {
            case 1:
                let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (resp, payloadV1)
            case 2:
                let resp = HTTPURLResponse(url: req.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!
                return (resp, Data())
            default:
                let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (resp, payloadV2)
            }
        }
        defer { Wave2MockURLProtocol.unregister(token: token) }

        let store = DownloadStore(
            directory: base,
            documentsDirectory: base,
            session: Wave2MockURLProtocol.makeSession(token: token)
        )
        let song = Song(videoId: "dl_atom_1", title: "Atomic Song", artist: "Artist")
        let stream = ResolvedStream(
            url: URL(string: "https://cdn.example.com/atomic.flac")!,
            headers: ["X-Wave2-Test-Token": token],
            mimeType: "audio/flac",
            codecName: "FLAC"
        )
        let opts = DownloadRequestOptions(saveMode: .appPrivate, template: "{title}", wifiOnly: false)

        // 1. Initial download succeeds (v1)
        store.enqueueDownload(song: song, stream: stream, options: opts)
        for _ in 0..<60 where store.activeTaskCount > 0 {
            try? await Task.sleep(for: .milliseconds(25))
        }
        guard case .completed(let localURL) = store.activeStates["dl_atom_1"] else {
            Issue.record("Expected completed v1 download state, got \(String(describing: store.activeStates["dl_atom_1"]))")
            return
        }
        #expect(try Data(contentsOf: localURL) == payloadV1)

        // 2. Re-download fails with HTTP 500 — v1 file on disk MUST remain intact
        mode.withLock { $0 = 2 }
        store.enqueueDownload(song: song, stream: stream, options: opts)
        for _ in 0..<60 where store.activeTaskCount > 0 {
            try? await Task.sleep(for: .milliseconds(25))
        }
        if case .failed = store.activeStates["dl_atom_1"] {
            // Expected
        } else {
            Issue.record("Expected failed state on HTTP 500")
        }
        #expect(try Data(contentsOf: localURL) == payloadV1)

        // 3. Re-download succeeds (v2) — atomically replaces v1 at the same destination
        mode.withLock { $0 = 3 }
        store.enqueueDownload(song: song, stream: stream, options: opts)
        for _ in 0..<60 where store.activeTaskCount > 0 {
            try? await Task.sleep(for: .milliseconds(25))
        }
        guard case .completed(let replacedURL) = store.activeStates["dl_atom_1"] else {
            Issue.record("Expected completed v2 download state")
            return
        }
        #expect(replacedURL == localURL)
        #expect(try Data(contentsOf: replacedURL) == payloadV2)
    }

    // MARK: - WebDAV (C14, M24)

    @Test("WebDAVClient strips userinfo, blocks cross-origin/downgraded hrefs, and prioritizes 200 over 404 propstat")
    func webdavOriginAndPropstatHardening() throws {
        #expect(WebDAVClient.sanitizeBaseURL("https://alice:secret@nas.example.com/dav") == "https://nas.example.com/dav")

        let base = URL(string: "https://nas.example.com/dav/")!
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <D:multistatus xmlns:D="DAV:">
          <D:response>
            <D:href>https://evil.example.com/steal.flac</D:href>
            <D:propstat><D:prop><D:getcontentlength>1024</D:getcontentlength></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat>
          </D:response>
          <D:response>
            <D:href>http://nas.example.com/dav/downgraded.flac</D:href>
            <D:propstat><D:prop><D:getcontentlength>1024</D:getcontentlength></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat>
          </D:response>
          <D:response>
            <D:href>/dav/good.flac</D:href>
            <D:propstat><D:prop><D:displayname>Good Track</D:displayname><D:getcontentlength>4096</D:getcontentlength></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat>
            <D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop><D:status>HTTP/1.1 404 Not Found</D:status></D:propstat>
          </D:response>
        </D:multistatus>
        """
        let entries = WebDAVClient.parsePropfindXML(Data(xml.utf8), baseURL: base)
        #expect(entries.count == 1)
        #expect(entries[0].url.absoluteString == "https://nas.example.com/dav/good.flac")
        #expect(entries[0].isDirectory == false)
        #expect(entries[0].contentLength == 4096)
    }

    // MARK: - Discord OAuth (H31, M21)

    @Test("DiscordOAuthClient encodes + strictly, validates callback URI, deduplicates concurrent refreshes, blocks stale-refresh resurrection, and preserves tokens on non-invalid_grant errors")
    func discordOAuthHardening() async {
        // Strict RFC 3986 form encoding encodes `+` as `%2B`
        let encoded = DiscordOAuthClient.formURLEncode([("code", "abc+def/ghi=1")])
        #expect(encoded == "code=abc%2Bdef%2Fghi%3D1")

        // Strict callback scheme/host/path validation
        let wrongHost = URL(string: "rechord-auth://evil/callback?state=ok&code=123")!
        if case .error = DiscordOAuthClient.parseCallback(url: wrongHost, expectedState: "ok") {
            // Expected
        } else {
            Issue.record("Expected callback with wrong host to be rejected")
        }
        let validCB = URL(string: "rechord-auth://discord/callback?state=ok&code=123")!
        #expect(DiscordOAuthClient.parseCallback(url: validCB, expectedState: "ok") == .code("123"))

        // Singleflight concurrent refresh with deterministic overlap
        let callCount = Mutex<Int>(0)
        let token = UUID().uuidString
        Wave2MockURLProtocol.register(token: token) { req in
            Thread.sleep(forTimeInterval: 0.08)
            let count = callCount.withLock { c -> Int in
                c += 1
                return c
            }
            let body = #"{"access_token":"new_tok_\#(count)","refresh_token":"rot_ref","expires_in":3600}"#
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data(body.utf8))
        }
        defer { Wave2MockURLProtocol.unregister(token: token) }

        let service = "com.rechord.tests.w2.discord.\(UUID().uuidString)"
        let client = DiscordOAuthClient(
            session: Wave2MockURLProtocol.makeSession(token: token),
            keychainService: service
        )
        defer {
            Task { await client.clearTokens() }
        }

        async let r1 = client.refreshAccessToken(refreshToken: "same_refresh")
        async let r2 = client.refreshAccessToken(refreshToken: "same_refresh")
        let (o1, o2) = await (r1, r2)
        #expect(o1 == o2)
        #expect(callCount.withLock { $0 } == 1)

        // Clearing tokens while a refresh is in flight must NOT resurrect tokens
        let gateEntered = Mutex<Bool>(false)
        let gateRelease = DispatchSemaphore(value: 0)
        let logoutToken = UUID().uuidString
        Wave2MockURLProtocol.register(token: logoutToken) { req in
            gateEntered.withLock { $0 = true }
            _ = gateRelease.wait(timeout: .now() + 2.0)
            let body = #"{"access_token":"zombie_tok","refresh_token":"zombie_ref","expires_in":3600}"#
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data(body.utf8))
        }
        defer { Wave2MockURLProtocol.unregister(token: logoutToken) }

        let logoutClient = DiscordOAuthClient(
            session: Wave2MockURLProtocol.makeSession(token: logoutToken),
            keychainService: service
        )
        let inFlight = Task { await logoutClient.refreshAccessToken(refreshToken: "rot_ref") }
        for _ in 0..<200 where !gateEntered.withLock({ $0 }) {
            try? await Task.sleep(for: .milliseconds(10))
        }
        await logoutClient.clearTokens()
        gateRelease.signal()
        let logoutOutcome = await inFlight.value
        if case .transientFailure = logoutOutcome {
            // Expected: stale refresh aborted
        } else {
            Issue.record("Expected stale refresh after clearTokens() to not save tokens, got \(logoutOutcome)")
        }
        #expect(await logoutClient.loadTokens() == nil)

        // 400 without `invalid_grant` must NOT revoke tokens
        let token400 = UUID().uuidString
        Wave2MockURLProtocol.register(token: token400) { req in
            let body = #"{"error":"temporarily_unavailable","error_description":"Try again"}"#
            let resp = HTTPURLResponse(url: req.url!, statusCode: 400, httpVersion: nil, headerFields: nil)!
            return (resp, Data(body.utf8))
        }
        defer { Wave2MockURLProtocol.unregister(token: token400) }

        let client2 = DiscordOAuthClient(
            session: Wave2MockURLProtocol.makeSession(token: token400),
            keychainService: service
        )
        let outcome = await client2.refreshAccessToken(refreshToken: "rot_ref")
        if case .transientFailure = outcome {
            // Expected
        } else {
            Issue.record("Expected transientFailure for non-invalid_grant 400, got \(outcome)")
        }
    }

    // MARK: - ListenBrainz & ListenTogether (H31)

    @Test("ListenBrainzClient preserves items enqueued concurrently during flushOutbox and quarantines corrupt outbox")
    func listenBrainzConcurrentOutboxAndCorruptQuarantine() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord_w2_lb_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let corruptURL = dir.appendingPathComponent("corrupt_outbox.json")
        try Data("not-json".utf8).write(to: corruptURL)
        let corruptClient = ListenBrainzClient(outboxURL: corruptURL)
        #expect(await corruptClient.isOutboxWriteLocked() == true)

        let outboxURL = dir.appendingPathComponent("outbox.json")
        let phase = Mutex<Int>(0) // 0 = 503 initial, 1 = gated flush (200 for First, 503 for Second)
        let flushEntered = Mutex<Bool>(false)
        let flushRelease = DispatchSemaphore(value: 0)
        let token = UUID().uuidString
        Wave2MockURLProtocol.register(token: token) { req in
            let bodyText = String(data: Wave2MockURLProtocol.readBody(from: req), encoding: .utf8) ?? ""
            let currentPhase = phase.withLock { $0 }
            if currentPhase == 0 {
                let resp = HTTPURLResponse(url: req.url!, statusCode: 503, httpVersion: nil, headerFields: nil)!
                return (resp, Data("{}".utf8))
            }
            if bodyText.contains("First") {
                flushEntered.withLock { $0 = true }
                _ = flushRelease.wait(timeout: .now() + 2.0)
                let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (resp, Data("{}".utf8))
            }
            let resp = HTTPURLResponse(url: req.url!, statusCode: 503, httpVersion: nil, headerFields: nil)!
            return (resp, Data("{}".utf8))
        }
        defer { Wave2MockURLProtocol.unregister(token: token) }

        let svc = "com.rechord.tests.w2.lb.\(UUID().uuidString)"
        let client = ListenBrainzClient(
            session: Wave2MockURLProtocol.makeSession(token: token),
            outboxURL: outboxURL,
            keychainService: svc
        )
        await client.setToken("test-lb-token")
        defer {
            Task { await client.setToken(nil) }
        }

        let s1 = Song(videoId: "lb1", title: "First", artist: "Artist", durationSeconds: 200)
        let outcome = await client.enqueueAndSubmit(song: s1, startedAt: Date())
        #expect(outcome == .retryableFailure(503))
        #expect(await client.pendingCount() == 1)

        // Start flushing First (suspended inside HTTP request), enqueue Second concurrently
        phase.withLock { $0 = 1 }
        let flushTask = Task { await client.flushOutbox(ignoreBackoff: true) }
        for _ in 0..<200 where !flushEntered.withLock({ $0 }) {
            try? await Task.sleep(for: .milliseconds(10))
        }

        let s2 = Song(videoId: "lb2", title: "Second", artist: "Artist", durationSeconds: 210)
        let secondOutcome = await client.enqueueAndSubmit(song: s2, startedAt: Date())
        #expect(secondOutcome == .retryableFailure(503))

        flushRelease.signal()
        let delivered = await flushTask.value
        #expect(delivered == 1)
        // Second item enqueued mid-flush MUST still be preserved in the outbox!
        #expect(await client.pendingCount() == 1)
    }

    @Test("ListenTogetherStore invite serverURL stays ephemeral, never overwrites customServerURL, and is reflected in inviteLink")
    @MainActor
    func listenTogetherInviteServerEphemeral() async throws {
        let suite = "com.rechord.tests.w2.party.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let token = UUID().uuidString
        Wave2MockURLProtocol.register(token: token) { req in
            guard let url = req.url else { throw URLError(.badURL) }
            if req.httpMethod == "POST", url.path.hasSuffix("/api/parties/ABCDEF/join") {
                let body = """
                {
                  "code": "ABCDEF",
                  "token": "ephemeral-invite-token",
                  "you": { "memberId": "m-guest", "displayName": "Tester", "isHost": false },
                  "party": {
                    "code": "ABCDEF",
                    "maxMembers": 5,
                    "hostOnlyControl": false,
                    "members": [
                      { "memberId": "m-host", "displayName": "Host", "isHost": true, "connected": true },
                      { "memberId": "m-guest", "displayName": "Tester", "isHost": false, "connected": true }
                    ]
                  }
                }
                """
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                return (resp, Data(body.utf8))
            }
            if req.httpMethod == "POST", url.path.hasSuffix("/leave") {
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (resp, Data())
            }
            throw URLError(.cannotConnectToHost)
        }
        defer { Wave2MockURLProtocol.unregister(token: token) }

        let store = ListenTogetherStore(
            session: Wave2MockURLProtocol.makeSession(token: token),
            defaults: defaults
        )
        store.customServerURL = "wss://my-custom.example.com"

        // Invalid invite URL must be rejected without touching customServerURL
        let err = await store.joinParty(code: "ABCDEF", nickname: "Tester", serverURL: "http://evil.example.com")
        #expect(err != nil)
        #expect(store.customServerURL == "wss://my-custom.example.com")
        #expect(store.activeSessionServerURL == nil)

        // Link-local metadata host must be rejected even over https/wss
        if case .invalid = ListenTogetherStore.validateServerURL("wss://169.254.169.254") {
            // Expected
        } else {
            Issue.record("Expected metadata link-local host to be rejected by validateServerURL")
        }

        // Valid invite URL sets ephemeral session override without overwriting customServerURL
        let okErr = await store.joinParty(code: "ABCDEF", nickname: "Tester", serverURL: "https://invite.example.com")
        #expect(okErr == nil)
        #expect(store.customServerURL == "wss://my-custom.example.com")
        #expect(store.activeSessionServerURL == "https://invite.example.com")
        #expect(store.inviteLink(for: "ABCDEF").contains("invite.example.com"))
        store.leaveParty()
        #expect(store.activeSessionServerURL == nil)
    }

    // MARK: - AddonClient & JS Sandbox (C15, H26, M19)

    @Test("AddonClient blocks private/SSRF stream URLs, rejects traversal trackIds pre-network, and sanitizes headers")
    func addonClientSsrfAndHeaderAllowlist() async throws {
        let hitCount = Mutex<Int>(0)
        let token = UUID().uuidString
        Wave2MockURLProtocol.register(token: token) { req in
            hitCount.withLock { $0 += 1 }
            let body = """
            {
              "url": "http://169.254.169.254/latest/meta-data/",
              "headers": {
                "Cookie": "stolen=1",
                "Host": "evil",
                "Range": "bytes=0-1",
                "Referer": "https://addon.example.com"
              }
            }
            """
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data(body.utf8))
        }
        defer { Wave2MockURLProtocol.unregister(token: token) }

        let client = AddonClient(
            baseURL: "https://addon.example.com",
            session: Wave2MockURLProtocol.makeSession(token: token)
        )

        // Header allowlist + CRLF injection guard
        let cleaned = AddonClient.sanitizeStreamHeaders([
            "Cookie": "stolen=1",
            "Host": "evil",
            "Range": "bytes=0-1",
            "Referer": "https://addon.example.com",
            "User-Agent": "bad\r\nX-Injected: 1",
        ])
        #expect(cleaned == ["Referer": "https://addon.example.com"])

        // Traversal trackId must be rejected BEFORE any HTTP request is issued
        do {
            _ = try await client.resolveStream(trackId: "../secret", tier: "LOSSLESS")
            Issue.record("Expected path-traversal trackId to be rejected")
        } catch {
            // Expected
        }
        #expect(hitCount.withLock { $0 } == 0)

        // SSRF stream URL in top-level AddonStreamResponse must be blocked
        do {
            _ = try await client.resolveStream(trackId: "track123", tier: "LOSSLESS")
            Issue.record("Expected SSRF stream URL to be blocked")
        } catch {
            // Expected
        }
        #expect(hitCount.withLock { $0 } >= 1)
    }

    @Test("JavaScriptModuleRuntime resists global JSON.stringify hijacking and enforces source size limits")
    func jsSandboxJsonHijackAndLimits() async throws {
        let runtime = JavaScriptModuleRuntime()
        let hijackScript = """
        JSON.stringify = function() { return '{"hijacked":true}'; };
        exports.ping = function() { return { ok: true, value: 42 }; };
        """
        try await runtime.loadModule(
            moduleId: "w2_hijack_test",
            sourceCode: hijackScript
        )
        let raw = try await runtime.callExport(moduleId: "w2_hijack_test", functionName: "ping")
        #expect(raw.contains("\"ok\":true") || raw.contains("\"value\":42"))
        #expect(!raw.contains("hijacked"))

        // Oversized module source (> 2 MiB) must be rejected before evaluation
        let huge = String(repeating: "a", count: 2 * 1024 * 1024 + 1024)
        do {
            try await runtime.loadModule(
                moduleId: "w2_huge_test",
                sourceCode: huge
            )
            Issue.record("Expected oversized script to be rejected")
        } catch {
            // Expected
        }
        await runtime.purgeAll()
    }

    // MARK: - StreamResolver & SecureDnsManager (H27, H29)

    @Test("StreamResolver invalidateAll clears cache cleanly and SecureDnsManager bypasses local/loopback and custom DoH hosts")
    func streamResolverAndSecureDns() async {
        let resolver = StreamResolver()
        await resolver.invalidateAll()
        #expect(await resolver.cacheCount == 0)

        let customDoH = URL(string: "https://dns.example.com/dns-query")!
        #expect(SecureDnsManager.shouldBypassSecureDns(for: URL(string: "https://localhost:8080/a")!) == true)
        #expect(SecureDnsManager.shouldBypassSecureDns(for: URL(string: "http://192.168.1.10/dav")!) == true)
        #expect(SecureDnsManager.shouldBypassSecureDns(for: URL(string: "https://dns.example.com/dns-query")!, customEndpointURL: customDoH) == true)
        #expect(SecureDnsManager.shouldBypassSecureDns(for: URL(string: "https://music.youtube.com/")!, customEndpointURL: customDoH) == false)
    }

    // MARK: - LyricsService (H31)

    @Test("LyricsService keys cache & offsets by stable videoId and blocks network calls in Local-Only mode")
    func lyricsServiceStableKeyAndLocalOnly() async {
        let s1 = Song(videoId: "yt123456789", title: "Song", artist: "Artist", queueEntryId: UUID().uuidString)
        let s2 = Song(videoId: "yt123456789", title: "Song", artist: "Artist", queueEntryId: UUID().uuidString)
        #expect(s1.id != s2.id)
        #expect(LyricsService.stableSongKey(for: s1) == "yt123456789")
        #expect(LyricsService.stableSongKey(for: s1) == LyricsService.stableSongKey(for: s2))

        // Local-Only mode must NEVER touch URLSession
        let networkHit = Mutex<Bool>(false)
        let token = UUID().uuidString
        Wave2MockURLProtocol.register(token: token) { req in
            networkHit.withLock { $0 = true }
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data())
        }
        defer { Wave2MockURLProtocol.unregister(token: token) }

        let service = LyricsService(session: Wave2MockURLProtocol.makeSession(token: token))
        let res = await service.lyrics(for: s1, provider: .auto, allowNetwork: false)
        #expect(res == nil)
        #expect(networkHit.withLock { $0 } == false)
    }
}
