// ReChordNetworkTests — Unit tests for Stage 1 (Priority 1A) & Stage 2 (Priority 1B) network features.
// Covers YouTubeCipherSolver (SSRF guard, signatureCipher parsing, isolated JSContext decipher & n-param
// transform, sts/base.js extraction, StreamResolver cipher fallback), InnerTubeClient content locale &
// signatureTimestamp wiring, explicit badge parsing/filtering, BackgroundDownloadSession delegate flow,
// and DownloadStore postDownloadTagHandler.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Synchronization
import Testing
@testable import ReChordCore
@testable import ReChordNetwork

private final class Priority1AMockURLProtocol: URLProtocol {
    private struct WeakBox: @unchecked Sendable {
        weak var value: URLProtocol?
    }

    typealias Handler = @Sendable (URLRequest) -> (HTTPURLResponse, Data, Error?)
    private static let handlerBox = Mutex<Handler?>(nil)

    static func setHandler(_ handler: Handler?) {
        handlerBox.withLock { $0 = handler }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let req = request
        let handler = Self.handlerBox.withLock { $0 }
        let box = WeakBox(value: self)
        DispatchQueue.global(qos: .userInitiated).async {
            guard let proto = box.value else { return }
            guard let handler else {
                proto.client?.urlProtocol(proto, didFailWithError: URLError(.resourceUnavailable))
                return
            }
            let (resp, body, err) = handler(req)
            proto.client?.urlProtocol(proto, didReceive: resp, cacheStoragePolicy: .notAllowed)
            if !body.isEmpty {
                // Deliver in two chunks so URLSessionDownloadDelegate fires didWriteData progress.
                let mid = body.count / 2
                if mid > 0 {
                    proto.client?.urlProtocol(proto, didLoad: body.subdata(in: 0..<mid))
                    proto.client?.urlProtocol(proto, didLoad: body.subdata(in: mid..<body.count))
                } else {
                    proto.client?.urlProtocol(proto, didLoad: body)
                }
            }
            if let err {
                proto.client?.urlProtocol(proto, didFailWithError: err)
            } else {
                proto.client?.urlProtocolDidFinishLoading(proto)
            }
        }
    }

    override func stopLoading() {}
}

@Suite("Priority 1A/1B Network, Cipher Solver, Content Locale & Downloads Tests", .serialized)
struct Priority1ANetworkTests {

    private func makeMockSession() -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [Priority1AMockURLProtocol.self]
        cfg.httpShouldSetCookies = false
        cfg.httpCookieStorage = nil
        cfg.urlCache = nil
        return URLSession(configuration: cfg)
    }

    // MARK: - YouTubeCipherSolver

    @Test("YouTubeCipherSolver enforces strict HTTPS *.googlevideo.com SSRF guard")
    func cipherSolverSSRFGuard() {
        #expect(YouTubeCipherSolver.isAllowedStreamURL(URL(string: "https://rr1---sn-abc.googlevideo.com/videoplayback?itag=251")!) == true)
        #expect(YouTubeCipherSolver.isAllowedStreamURL(URL(string: "https://googlevideo.com/videoplayback")!) == true)
        #expect(YouTubeCipherSolver.isAllowedStreamURL(URL(string: "http://rr1---sn-abc.googlevideo.com/videoplayback")!) == false)
        #expect(YouTubeCipherSolver.isAllowedStreamURL(URL(string: "https://googlevideo.com.evil.example/videoplayback")!) == false)
        #expect(YouTubeCipherSolver.isAllowedStreamURL(URL(string: "https://127.0.0.1/videoplayback")!) == false)
        #expect(YouTubeCipherSolver.isAllowedStreamURL(URL(string: "file:///etc/passwd")!) == false)
    }

    @Test("YouTubeCipherSolver parses signatureCipher, extracts sts/base.js, and deciphers signature + n-param in isolated JSContext")
    func cipherSolverIsolatedEvaluation() {
        let rawCipher = "s=ABCDEF1234&sp=sig&url=https%3A%2F%2Frr3---sn-test.googlevideo.com%2Fvideoplayback%3Fitag%3D251%26n%3Dxyz9"
        let payload = YouTubeCipherSolver.parseSignatureCipher(rawCipher)
        #expect(payload != nil)
        #expect(payload?.sp == "sig")
        #expect(payload?.s == "ABCDEF1234")

        // Rejected non-googlevideo URL in signatureCipher
        let evilCipher = "s=ABC&sp=sig&url=https%3A%2F%2Fevil.example%2Fsteal"
        #expect(YouTubeCipherSolver.parseSignatureCipher(evilCipher) == nil)

        // Synthetic YouTube player HTML + base.js fixture
        let html = #"{"jsUrl":"/s/player/abc12345/player_ias.vflset/en_US/base.js"}"#
        #expect(YouTubeCipherSolver.extractBaseJsPath(from: html) == "/s/player/abc12345/player_ias.vflset/en_US/base.js")

        let syntheticBaseJs = """
        var _yt_player={};
        var config={signatureTimestamp:20145};
        var ab={
            r:function(a){a.reverse()},
            s:function(a,b){a.splice(0,b)}
        };
        var de=function(a){a=a.split("");ab.r(a);ab.s(a,2);return a.join("")};
        c&&(c=de(decodeURIComponent(c)));
        var nArr=[nf];
        function nf(a){return a.split("").reverse().join("")+"ok"}
        (b=a.get("n"))&&(b=nArr[0](b),a.set("n",b));
        """

        #expect(YouTubeCipherSolver.extractSignatureTimestamp(from: syntheticBaseJs) == 20145)
        // "ABCDEF1234" reversed -> "4321FEDCBA", splice(0,2) -> "21FEDCBA"
        #expect(YouTubeCipherSolver.decipherSignature("ABCDEF1234", script: syntheticBaseJs) == "21FEDCBA")
        // "xyz9" reversed + "ok" -> "9zyxok"
        #expect(YouTubeCipherSolver.transformNParameter("xyz9", script: syntheticBaseJs) == "9zyxok")

        let solvedURL = YouTubeCipherSolver.applySolvedCipher(to: payload!, script: syntheticBaseJs)
        #expect(solvedURL != nil)
        let comps = URLComponents(url: solvedURL!, resolvingAgainstBaseURL: false)
        #expect(comps?.queryItems?.first(where: { $0.name == "sig" })?.value == "21FEDCBA")
        #expect(comps?.queryItems?.first(where: { $0.name == "n" })?.value == "9zyxok")
    }

    // MARK: - InnerTube Content Locale & Signature Timestamp

    @Test("InnerTubeClient normalizes both display names and ISO codes for hl/gl and injects them + sts into playerData")
    func innerTubeContentLocaleAndSts() async throws {
        #expect(InnerTubeClient.normalizeLanguageCode("System") == nil)
        #expect(InnerTubeClient.normalizeLanguageCode("English") == "en")
        #expect(InnerTubeClient.normalizeLanguageCode("日本語") == "ja")
        #expect(InnerTubeClient.normalizeLanguageCode("한국어") == "ko")
        #expect(InnerTubeClient.normalizeLanguageCode("zh-TW") == "zh-TW")

        #expect(InnerTubeClient.normalizeRegionCode("Auto") == nil)
        #expect(InnerTubeClient.normalizeRegionCode("Japan") == "JP")
        #expect(InnerTubeClient.normalizeRegionCode("South Korea") == "KR")
        #expect(InnerTubeClient.normalizeRegionCode("Philippines") == "PH")
        #expect(InnerTubeClient.normalizeRegionCode("de") == "DE")

        let capturedBody = Mutex<Data?>(nil)
        let capturedAcceptLang = Mutex<String?>(nil)
        Priority1AMockURLProtocol.setHandler { req in
            // URLRequest.httpBody may be moved to httpBodyStream by URLProtocol
            if let body = req.httpBody {
                capturedBody.withLock { $0 = body }
            } else if let stream = req.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var data = Data()
                var buf = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let n = stream.read(&buf, maxLength: buf.count)
                    if n <= 0 { break }
                    data.append(buf, count: n)
                }
                capturedBody.withLock { $0 = data }
            }
            capturedAcceptLang.withLock { $0 = req.value(forHTTPHeaderField: "Accept-Language") }
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            return (resp, Data("{\"playabilityStatus\":{\"status\":\"OK\"}}".utf8), nil)
        }
        defer { Priority1AMockURLProtocol.setHandler(nil) }

        let client = InnerTubeClient(session: makeMockSession())
        await client.setContentLocale(language: "日本語", region: "Japan")
        _ = try await client.playerData(
            videoId: "dQw4w9WgXcQ",
            profile: .webRemix,
            signatureTimestamp: 20145
        )

        let bodyData = try #require(capturedBody.withLock { $0 })
        let json = try #require(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        let context = try #require(json["context"] as? [String: Any])
        let clientDict = try #require(context["client"] as? [String: Any])
        #expect(clientDict["hl"] as? String == "ja")
        #expect(clientDict["gl"] as? String == "JP")
        #expect(capturedAcceptLang.withLock { $0 }?.hasPrefix("ja") == true)

        let playbackCtx = try #require(json["playbackContext"] as? [String: Any])
        let contentPlaybackCtx = try #require(playbackCtx["contentPlaybackContext"] as? [String: Any])
        #expect(contentPlaybackCtx["signatureTimestamp"] as? Int == 20145)
    }

    // MARK: - Explicit Content Parsing & Filtering

    @Test("InnerTubeParser.hasExplicitBadge detects MUSIC_EXPLICIT_BADGE and OnlineMusicStore filters explicit items")
    func explicitBadgeParsingAndFiltering() {
        let explicitRenderer: [String: Any] = [
            "badges": [
                [
                    "musicInlineBadgeRenderer": [
                        "icon": ["iconType": "MUSIC_EXPLICIT_BADGE"]
                    ]
                ]
            ]
        ]
        let cleanRenderer: [String: Any] = [
            "badges": [
                [
                    "musicInlineBadgeRenderer": [
                        "icon": ["iconType": "MUSIC_VIDEO"]
                    ]
                ]
            ]
        ]
        #expect(InnerTubeParser.hasExplicitBadge(explicitRenderer) == true)
        #expect(InnerTubeParser.hasExplicitBadge(cleanRenderer) == false)

        let cleanSong = Song(videoId: "s1", title: "Clean", artist: "Artist", isExplicit: false)
        let explicitSong = Song(videoId: "s2", title: "Explicit", artist: "Artist", isExplicit: true)

        #expect(OnlineMusicStore.filterExplicitSongs([cleanSong, explicitSong], hideExplicit: false).count == 2)
        let filteredSongs = OnlineMusicStore.filterExplicitSongs([cleanSong, explicitSong], hideExplicit: true)
        #expect(filteredSongs.map(\.videoId) == ["s1"])

        let shelf = BrowseShelf(
            id: "shelf-1",
            title: "Quick picks",
            items: [.song(cleanSong), .song(explicitSong)]
        )
        let filteredShelves = OnlineMusicStore.filterExplicitShelves([shelf], hideExplicit: true)
        #expect(filteredShelves.count == 1)
        #expect(filteredShelves[0].items.count == 1)

        // Shelf containing only explicit songs is omitted entirely when hideExplicit == true.
        let allExplicitShelf = BrowseShelf(id: "shelf-2", title: "All Explicit", items: [.song(explicitSong)])
        #expect(OnlineMusicStore.filterExplicitShelves([allExplicitShelf], hideExplicit: true).isEmpty)

        let searchFiltered = OnlineMusicStore.filterExplicitSearchResults(
            OnlineSearchResults(
                topResult: .song(explicitSong),
                songs: [cleanSong, explicitSong]
            ),
            hideExplicit: true
        )
        #expect(searchFiltered.topResult == nil)
        #expect(searchFiltered.songs.map(\.videoId) == ["s1"])
    }

    // MARK: - BackgroundDownloadSession & Post-Download Tagging

    @Test("BackgroundDownloadSession uses safe ephemeral mode in tests, reports progress, preserves file, and cleans up manifest")
    func backgroundDownloadSessionFlow() async throws {
        let stagingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord-bg-dl-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: stagingDir) }

        let payload = Data(repeating: 0x5A, count: 4096)
        Priority1AMockURLProtocol.setHandler { req in
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Length": "\(payload.count)"]
            )!
            return (resp, payload, nil)
        }
        defer { Priority1AMockURLProtocol.setHandler(nil) }

        let bgSession = BackgroundDownloadSession(
            identifier: "com.rechord.test.downloads.\(UUID().uuidString)",
            forceEphemeral: true,
            stagingDirectory: stagingDir,
            protocolClasses: [Priority1AMockURLProtocol.self]
        )
        defer { bgSession.invalidateAndCancel() }

        #expect(bgSession.isUsingBackgroundConfiguration == false)

        let progressValues = Mutex<[Double]>([])
        let req = URLRequest(url: URL(string: "https://example.invalid/track.flac")!)
        let (fileURL, response) = try await bgSession.download(request: req, videoId: "bg-vid-1") { p in
            progressValues.withLock { $0.append(p) }
        }
        defer { try? FileManager.default.removeItem(at: fileURL) }

        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(try Data(contentsOf: fileURL) == payload)
        #expect(progressValues.withLock { !$0.isEmpty && ($0.last ?? 0) >= 0.99 })
        #expect(bgSession.pendingDownloadsSnapshot().isEmpty)
    }

    @Test("DownloadStore invokes postDownloadTagHandler on staged file with real extension before atomic commit")
    @MainActor
    func downloadStorePostDownloadTagHandler() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord-tag-dl-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let payload = Data("fLaCstubpayload".utf8)
        Priority1AMockURLProtocol.setHandler { req in
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Length": "\(payload.count)"]
            )!
            return (resp, payload, nil)
        }
        defer { Priority1AMockURLProtocol.setHandler(nil) }

        let store = DownloadStore(
            directory: tempDir,
            documentsDirectory: tempDir,
            session: makeMockSession()
        )

        let taggedExtension = Mutex<String?>(nil)
        let taggedVideoId = Mutex<String?>(nil)
        store.postDownloadTagHandler = { stagedURL, song in
            taggedExtension.withLock { $0 = stagedURL.pathExtension.lowercased() }
            taggedVideoId.withLock { $0 = song.videoId }
        }

        let song = Song(
            videoId: "tag-test-1",
            title: "Tagged FLAC",
            artist: "Artist",
            albumName: "Album",
            sourceKind: .youtube
        )
        let stream = ResolvedStream(
            url: URL(string: "https://example.invalid/stream.flac")!,
            mimeType: "audio/flac",
            codecName: "FLAC"
        )
        store.enqueueDownload(song: song, stream: stream)

        for _ in 0..<60 {
            if store.activeTaskCount == 0 && store.localSong(for: song.videoId) != nil {
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }

        #expect(store.activeTaskCount == 0)
        #expect(taggedExtension.withLock { $0 } == "flac")
        #expect(taggedVideoId.withLock { $0 } == "tag-test-1")
    }
}
