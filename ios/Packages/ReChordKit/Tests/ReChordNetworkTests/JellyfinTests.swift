// ReChordNetworkTests — Unit tests for Jellyfin v1.32.0 client, origin-pinned auth,
// redirect header stripping, and LyricsStore combined global + per-song offsets.

import Foundation
import ReChordCore
import Testing
@testable import ReChordNetwork

private final class MockJellyfinURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?

    static func setHandler(_ newHandler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?) {
        lock.withLock { handler = newHandler }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let currentHandler = Self.lock.withLock { Self.handler }
        guard let currentHandler else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }
        do {
            let (response, data) = try currentHandler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

@Suite("Jellyfin & v1.32.0 Network Parity", .serialized)
struct JellyfinTests {

    private func makeMockSession(delegate: URLSessionTaskDelegate? = JellyfinRedirectDelegate()) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockJellyfinURLProtocol.self]
        return URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    }

    // MARK: - JellyfinConfig URL, Origin, Header, & Song Mapping

    @Test("JellyfinConfig normalizes URLs, preserves base paths, and rejects unsafe URLs")
    func configURLNormalizationAndValidation() {
        #expect(JellyfinConfig.normalizeURL("  https://music.example.com/jellyfin///  ") == "https://music.example.com/jellyfin")
        #expect(JellyfinConfig.hasValidServerURL("https://music.example.com") == true)
        #expect(JellyfinConfig.hasValidServerURL("http://192.168.1.50:8096/jellyfin") == true)
        #expect(JellyfinConfig.hasValidServerURL("http://[::1]:8096") == true)

        // Rejects embedded userinfo, queries, fragments, non-HTTP schemes
        #expect(JellyfinConfig.hasValidServerURL("https://user:pass@music.example.com") == false)
        #expect(JellyfinConfig.hasValidServerURL("https://music.example.com?token=1") == false)
        #expect(JellyfinConfig.hasValidServerURL("https://music.example.com#frag") == false)
        #expect(JellyfinConfig.hasValidServerURL("ftp://music.example.com") == false)
        #expect(JellyfinConfig.hasValidServerURL("javascript:alert(1)") == false)
        #expect(JellyfinConfig.hasValidServerURL("") == false)

        // Origin binding resolves default ports
        #expect(JellyfinConfig.originOf("https://Music.Example.com/jellyfin") == "https://music.example.com:443")
        #expect(JellyfinConfig.originOf("http://Music.Example.com") == "http://music.example.com:80")
        #expect(JellyfinConfig.originOf("http://[::1]:8096/app") == "http://::1:8096")
    }

    @Test("JellyfinConfig streamURL and imageURL never contain credentials and preserve base paths")
    func configStreamAndImageURLs() throws {
        let stream = try #require(
            JellyfinConfig.streamURL(
                baseURL: "https://media.example.com/jellyfin/",
                itemId: "item 123/abc",
                container: "FLAC"
            )
        )
        #expect(stream.absoluteString == "https://media.example.com/jellyfin/Audio/item%20123%2Fabc/stream?static=true&container=flac")
        #expect(!stream.absoluteString.lowercased().contains("token"))
        #expect(!stream.absoluteString.lowercased().contains("api_key"))

        let image = try #require(
            JellyfinConfig.imageURL(
                baseURL: "https://media.example.com/jellyfin",
                itemId: "abc",
                tag: "tag123",
                maxSize: 5000
            )
        )
        #expect(image.absoluteString == "https://media.example.com/jellyfin/Items/abc/Images/Primary?maxWidth=2048&maxHeight=2048&quality=90&tag=tag123")
    }

    @Test("JellyfinConfig authorizationHeader strips quotes and CRLF injection")
    func configAuthorizationHeaderSanitization() {
        let header = JellyfinConfig.authorizationHeader(
            deviceId: "dev\"1\r\nX-Injected: evil",
            token: "tok\"en\nline",
            version: "1.32.0",
            clientName: "Re\"Chord",
            deviceName: "iOS\r"
        )
        #expect(!header.contains("\r"))
        #expect(!header.contains("\n"))
        #expect(header.contains("Client=\"ReChord\""))
        #expect(header.contains("Device=\"iOS\""))
        #expect(header.contains("DeviceId=\"dev1X-Injected: evil\""))
        #expect(header.contains("Token=\"tokenline\""))
    }

    @Test("JellyfinConfig maps Audio item fields to Song with .jellyfin sourceKind and artwork fallback")
    func configSongMappingAndTicks() {
        #expect(JellyfinConfig.formatDurationFromTicks(2_150_000_000) == "3:35")
        #expect(JellyfinConfig.formatDurationFromTicks(36_610_000_000) == "1:01:01")
        #expect(JellyfinConfig.formatDurationFromTicks(0) == nil)

        let song = JellyfinConfig.songFromFields(
            baseURL: "https://jf.example.com",
            itemId: "track42",
            title: "Bohemian Rhapsody",
            artist: "Queen",
            albumName: "A Night at the Opera",
            albumArtist: "Queen",
            runTimeTicks: 3_550_000_000,
            primaryImageTag: nil,
            albumId: "alb7",
            albumPrimaryImageTag: "albTag",
            container: "flac",
            genre: "Rock",
            year: 1975,
            sampleRateHz: 96_000,
            bitDepth: 24,
            channels: 2,
            discNumber: 1,
            trackNumber: 11
        )

        #expect(song.videoId == "jellyfin:track42")
        #expect(song.sourceKind == .jellyfin)
        #expect(song.isYouTubeTrack == false)
        #expect(song.codecName == "FLAC")
        #expect(song.sampleRateHz == 96_000)
        #expect(song.bitDepth == 24)
        #expect(song.durationSeconds == 355.0)
        #expect(song.thumbnailURL?.absoluteString.contains("/Items/alb7/Images/Primary") == true)
        #expect(song.thumbnailURL?.absoluteString.contains("tag=albTag") == true)
    }

    // MARK: - JellyfinAuth Origin Pinning

    @Test("JellyfinAuth pins token strictly to exact scheme + host + port and rejects control chars")
    func authOriginPinning() throws {
        let auth = JellyfinAuth()
        auth.update(fromURL: "https://jf.local:8920/jellyfin", token: "secret-token-123", userId: "u1")

        let matchingURL = try #require(URL(string: "https://jf.local:8920/jellyfin/Audio/1/stream?static=true"))
        let wrongScheme = try #require(URL(string: "http://jf.local:8920/jellyfin/Audio/1/stream?static=true"))
        let wrongPort = try #require(URL(string: "https://jf.local:8096/jellyfin/Audio/1/stream?static=true"))
        let wrongHost = try #require(URL(string: "https://evil.local:8920/jellyfin/Audio/1/stream?static=true"))

        #expect(auth.headers(for: matchingURL) == ["X-Emby-Token": "secret-token-123"])
        #expect(auth.headers(for: wrongScheme).isEmpty)
        #expect(auth.headers(for: wrongPort).isEmpty)
        #expect(auth.headers(for: wrongHost).isEmpty)

        // Rejects tokens with spaces or control characters
        auth.update(fromURL: "https://jf.local:8920", token: "bad token\r\n", userId: "u1")
        #expect(auth.token == nil)
        #expect(auth.headers(for: matchingURL).isEmpty)
    }

    // MARK: - JellyfinRedirectDelegate Cross-Origin Guard

    @Test("JellyfinRedirectDelegate strips X-Emby-Token and Authorization on cross-origin or HTTPS downgrade")
    func redirectDelegateStripsAuthHeaders() async throws {
        let delegate = JellyfinRedirectDelegate()
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }

        let fromURL = try #require(URL(string: "https://jf.example.com/Audio/1/stream?static=true"))
        var origReq = URLRequest(url: fromURL)
        origReq.setValue("secret", forHTTPHeaderField: "X-Emby-Token")
        origReq.setValue("MediaBrowser Token=\"secret\"", forHTTPHeaderField: "Authorization")
        let task = session.dataTask(with: origReq)

        let redirectResp = try #require(
            HTTPURLResponse(url: fromURL, statusCode: 302, httpVersion: nil, headerFields: nil)
        )

        // 1. Cross-origin redirect -> headers stripped
        let crossURL = try #require(URL(string: "https://cdn.other.example.com/file.flac"))
        var crossReq = URLRequest(url: crossURL)
        crossReq.setValue("secret", forHTTPHeaderField: "X-Emby-Token")
        crossReq.setValue("MediaBrowser Token=\"secret\"", forHTTPHeaderField: "Authorization")

        let sanitizedCross: URLRequest? = await withCheckedContinuation { cont in
            delegate.urlSession(session, task: task, willPerformHTTPRedirection: redirectResp, newRequest: crossReq) {
                cont.resume(returning: $0)
            }
        }
        #expect(sanitizedCross?.value(forHTTPHeaderField: "X-Emby-Token") == nil)
        #expect(sanitizedCross?.value(forHTTPHeaderField: "Authorization") == nil)

        // 2. HTTPS -> HTTP downgrade on same host -> headers stripped
        let downgradeURL = try #require(URL(string: "http://jf.example.com/Audio/1/stream?static=true"))
        var downgradeReq = URLRequest(url: downgradeURL)
        downgradeReq.setValue("secret", forHTTPHeaderField: "X-Emby-Token")
        downgradeReq.setValue("MediaBrowser Token=\"secret\"", forHTTPHeaderField: "Authorization")

        let sanitizedDowngrade: URLRequest? = await withCheckedContinuation { cont in
            delegate.urlSession(session, task: task, willPerformHTTPRedirection: redirectResp, newRequest: downgradeReq) {
                cont.resume(returning: $0)
            }
        }
        #expect(sanitizedDowngrade?.value(forHTTPHeaderField: "X-Emby-Token") == nil)
        #expect(sanitizedDowngrade?.value(forHTTPHeaderField: "Authorization") == nil)

        // 3. Same-origin redirect -> headers preserved
        let sameURL = try #require(URL(string: "https://jf.example.com/Audio/1/stream?static=true&v=2"))
        var sameReq = URLRequest(url: sameURL)
        sameReq.setValue("secret", forHTTPHeaderField: "X-Emby-Token")

        let preservedSame: URLRequest? = await withCheckedContinuation { cont in
            delegate.urlSession(session, task: task, willPerformHTTPRedirection: redirectResp, newRequest: sameReq) {
                cont.resume(returning: $0)
            }
        }
        #expect(preservedSame?.value(forHTTPHeaderField: "X-Emby-Token") == "secret")
    }

    // MARK: - JellyfinClient REST Requests (Mocked URLProtocol)

    @Test("JellyfinClient ping, authenticateByName, and listAudioSongs handle success and auth errors")
    func clientRestFlow() async throws {
        defer { MockJellyfinURLProtocol.setHandler(nil) }

        MockJellyfinURLProtocol.setHandler { request in
            let url = try #require(request.url)
            let path = url.path
            if path.hasSuffix("/System/Info/Public") {
                let body = #"{"ServerName":"Studio Jellyfin","Version":"10.10.0"}"#.data(using: .utf8)!
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (resp, body)
            }
            if path.hasSuffix("/Users/AuthenticateByName") {
                let authHeader = request.value(forHTTPHeaderField: "Authorization") ?? ""
                guard authHeader.hasPrefix("MediaBrowser ") else {
                    let resp = HTTPURLResponse(url: url, statusCode: 400, httpVersion: nil, headerFields: nil)!
                    return (resp, Data())
                }
                let body = #"{"AccessToken":"tok-xyz","User":{"Id":"uid-1","Name":"Alice"}}"#.data(using: .utf8)!
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (resp, body)
            }
            if path.contains("/Users/uid-1/Items") {
                guard request.value(forHTTPHeaderField: "X-Emby-Token") == "tok-xyz" else {
                    let resp = HTTPURLResponse(url: url, statusCode: 401, httpVersion: nil, headerFields: nil)!
                    return (resp, Data())
                }
                let body = """
                {
                  "TotalRecordCount": 1,
                  "Items": [
                    {
                      "Id": "item-1",
                      "Name": "So What",
                      "Artists": ["Miles Davis"],
                      "Album": "Kind of Blue",
                      "AlbumId": "alb-1",
                      "AlbumPrimaryImageTag": "img-1",
                      "RunTimeTicks": 5620000000,
                      "ProductionYear": 1959,
                      "IndexNumber": 1,
                      "ParentIndexNumber": 1,
                      "Genres": ["Jazz"],
                      "MediaSources": [
                        {
                          "Container": "flac",
                          "MediaStreams": [
                            { "Type": "Audio", "Codec": "flac", "SampleRate": 192000, "BitDepth": 24, "Channels": 2 }
                          ]
                        }
                      ]
                    }
                  ]
                }
                """.data(using: .utf8)!
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (resp, body)
            }
            let resp = HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!
            return (resp, Data())
        }

        let client = JellyfinClient(session: makeMockSession())

        let serverName = try await client.ping(baseURL: "https://jf.example.com")
        #expect(serverName == "Studio Jellyfin")

        let authSession = try await client.authenticateByName(
            baseURL: "https://jf.example.com",
            username: "Alice",
            password: "pw",
            deviceId: "dev-test"
        )
        #expect(authSession.accessToken == "tok-xyz")
        #expect(authSession.userId == "uid-1")

        let songs = try await client.listAudioSongs(
            baseURL: "https://jf.example.com",
            userId: "uid-1",
            token: "tok-xyz",
            deviceId: "dev-test"
        )
        #expect(songs.count == 1)
        #expect(songs[0].videoId == "jellyfin:item-1")
        #expect(songs[0].title == "So What")
        #expect(songs[0].artist == "Miles Davis")
        #expect(songs[0].sampleRateHz == 192_000)
        #expect(songs[0].bitDepth == 24)
        #expect(songs[0].sourceKind == .jellyfin)

        // 401 maps to .sessionExpired
        await #expect(throws: JellyfinError.sessionExpired) {
            _ = try await client.listAudioSongs(
                baseURL: "https://jf.example.com",
                userId: "uid-1",
                token: "wrong-token",
                deviceId: "dev-test"
            )
        }
    }

    // MARK: - LyricsStore Global + Per-Song Offset Combination

    @Test("LyricsStore combines global and per-song offsets within ±5000 ms and resets independently")
    @MainActor
    func lyricsStoreGlobalAndPerSongOffset() {
        let suiteName = "rechord.test.lyrics.offset.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        let store = LyricsStore()
        let songId = "test-v132-\(UUID().uuidString)"
        store.seedForTesting(
            songId: songId,
            result: LyricsResult(songId: songId, lines: [], provider: .lrcLib)
        )
        defer { LyricsService.saveOffsetMs(0, forSongId: songId) }

        store.nudgeGlobalOffset(by: 600, settings: settings)
        #expect(store.globalOffsetMs == 600)
        #expect(settings.globalLyricsOffsetMs == 600)
        #expect(store.songOffsetMs == 0)
        #expect(store.offsetMs == 600)

        store.nudgeOffset(by: -200)
        #expect(store.songOffsetMs == -200)
        #expect(store.offsetMs == 400)

        // Combined effective offset clamps to ±5000 ms
        store.nudgeGlobalOffset(by: 4_500, settings: settings)
        #expect(store.globalOffsetMs == 5_000)
        store.nudgeOffset(by: 1_000)
        #expect(store.songOffsetMs == 800)
        #expect(store.offsetMs == 5_000)

        // Resetting global preserves per-song offset
        store.resetGlobalOffset(settings: settings)
        #expect(store.globalOffsetMs == 0)
        #expect(settings.globalLyricsOffsetMs == 0)
        #expect(store.songOffsetMs == 800)
        #expect(store.offsetMs == 800)

        // Resetting per-song zeroes effective offset
        store.resetOffset()
        #expect(store.songOffsetMs == 0)
        #expect(store.offsetMs == 0)
    }
}
