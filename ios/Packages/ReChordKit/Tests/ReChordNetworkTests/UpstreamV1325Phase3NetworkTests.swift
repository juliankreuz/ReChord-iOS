// ReChordNetworkTests — Phase 3 tests for LyricsService embedded/sidecar priority & cache invalidation,
// LyricsStore multi-track resolution, Jellyfin transient 503/URLError retry + 401/403 fail-fast,
// and WebDAV transient retry + recursive scan containment, case-sensitivity & skippable subdirs.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Synchronization
import Testing
@testable import ReChordCore
@testable import ReChordNetwork

private final class Phase3MockURLProtocol: URLProtocol {
    private static let handlerLock = Mutex<(@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?>(nil)

    static func setHandler(_ newHandler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?) {
        handlerLock.withLock { $0 = newHandler }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let current = Self.handlerLock.withLock { $0 }
        guard let current else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }
        do {
            let (response, data) = try current(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

@Suite("Phase 3 — Embedded Lyrics, Jellyfin & WebDAV Hardening", .serialized)
struct UpstreamV1325Phase3NetworkTests {

    private func makeMockSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Phase3MockURLProtocol.self]
        return URLSession(configuration: config)
    }

    // MARK: - LyricsService Embedded, Sidecar & Cache Invalidation

    @Test("LyricsService reads embedded lyrics, prefers online synced over plain local, evicts negative cache, and blocks CUE")
    func lyricsServiceEmbeddedPriorityAndInvalidation() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rechord-p3-net-lyr-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let audioURL = dir.appendingPathComponent("song.flac")
        try Data("stub".utf8).write(to: audioURL)
        let song = Song(videoId: "local:song1", title: "My Song", artist: "Artist", localURL: audioURL, sourceKind: .local)

        let networkCalls = Mutex(0)
        let returnOnlineSynced = Mutex(false)
        Phase3MockURLProtocol.setHandler { req in
            networkCalls.withLock { $0 += 1 }
            let url = req.url!
            if returnOnlineSynced.withLock({ $0 }), url.host == "lrclib.net" {
                let body = Data(#"{"syncedLyrics":"[00:04.00]Online synced wins"}"#.utf8)
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, body)
            }
            return (HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
        }
        defer { Phase3MockURLProtocol.setHandler(nil) }

        let session = makeMockSession()
        defer { session.invalidateAndCancel() }

        // 1. Synced embedded lyrics short-circuit network completely
        let embeddedState = Mutex<String?>("[00:02.00]Embedded synced line")
        let service = LyricsService(session: session) { _ in
            embeddedState.withLock { $0 }
        }

        let res1 = try #require(await service.lyrics(for: song, provider: .auto, allowNetwork: true))
        #expect(res1.provider == .embedded)
        #expect(res1.isSynced == true)
        #expect(res1.lines.first?.text == "Embedded synced line")
        #expect(networkCalls.withLock { $0 } == 0)

        // 2. Plain unsynced embedded lyrics allow network lookup; when network misses, plain embedded is returned
        embeddedState.withLock { $0 = "Plain line one\nPlain line two" }
        await service.invalidateCache(for: song)
        let res2 = try #require(await service.lyrics(for: song, provider: .auto, allowNetwork: true))
        #expect(res2.provider == .embedded)
        #expect(res2.isSynced == false)
        #expect(res2.lines.map(\.text) == ["Plain line one", "Plain line two"])
        #expect(networkCalls.withLock { $0 } > 0)

        // 3. When online returns synced lyrics, online synced beats plain unsynced embedded lyrics
        returnOnlineSynced.withLock { $0 = true }
        await service.invalidateCache(for: song)
        let resOnline = try #require(await service.lyrics(for: song, provider: .auto, allowNetwork: true))
        #expect(resOnline.provider == .lrcLib)
        #expect(resOnline.isSynced == true)
        #expect(resOnline.lines.first?.text == "Online synced wins")

        // 4. Negative cache eviction: miss -> negative cached -> write .lrc + invalidateCache -> hits immediately
        returnOnlineSynced.withLock { $0 = false }
        embeddedState.withLock { $0 = nil }
        await service.invalidateCache(for: song)
        let miss = await service.lyrics(for: song, provider: .auto, allowNetwork: true)
        #expect(miss == nil)

        networkCalls.withLock { $0 = 0 }
        let lrcURL = dir.appendingPathComponent("song.lrc")
        try "[00:05.00]Fresh sidecar lyric".write(to: lrcURL, atomically: true, encoding: .utf8)
        await service.invalidateCache(for: song)
        let res3 = try #require(await service.lyrics(for: song, provider: .auto, allowNetwork: true))
        #expect(res3.provider == .localLrc)
        #expect(res3.isSynced == true)
        #expect(res3.lines.first?.text == "Fresh sidecar lyric")
        #expect(networkCalls.withLock { $0 } == 0)

        // 5. Virtual CUE slice never reads shared image sidecar or embedded lyrics
        let cueSong = Song(
            videoId: "cue::album::01",
            title: "Cue Track",
            artist: "Artist",
            localURL: audioURL,
            sourceKind: .local
        )
        let cueRes = await service.lyrics(for: cueSong, provider: .auto, allowNetwork: false)
        #expect(cueRes == nil)
    }

    @Test("LyricsStore.resolvedMultiLines stacks romanization and translation and invalidateAndReload refreshes disk sidecars")
    @MainActor
    func lyricsStoreMultiTrackAndInvalidateReload() async throws {
        struct StubRomanizer: LyricsRomanizing {
            func romanize(trackId: String, lines: [LyricLine], targetLanguageTag: String) async -> LyricsRomanizationResult {
                .romanized(
                    lines: lines.map { LyricLine(id: $0.id, timeMs: $0.timeMs, text: "Yoru ni kakeru") },
                    sourceLanguage: "ja",
                    fromCache: false
                )
            }
        }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rechord-p3-store-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let audioURL = dir.appendingPathComponent("track.flac")
        try Data("stub".utf8).write(to: audioURL)
        let lrcURL = dir.appendingPathComponent("track.lrc")
        try "[00:01.00]夜に駆ける".write(to: lrcURL, atomically: true, encoding: .utf8)
        let song = Song(videoId: "jp1", title: "Yoru", artist: "YOASOBI", localURL: audioURL, sourceKind: .local)

        let service = LyricsService()
        let store = LyricsStore(service: service, romanizer: StubRomanizer())
        store.isLocalOnlyMode = true
        store.autoRomanizeEnabled = true
        store.loadIfNeeded(for: song)

        for _ in 0..<40 where !store.showingRomanization {
            try? await Task.sleep(for: .milliseconds(10))
        }
        store.applyTranslatedLines([0: "Racing into the night"])

        let stacked = store.resolvedMultiLines(swapped: false, includeRomanization: true, includeTranslation: true)
        #expect(stacked.primary.first?.text == "夜に駆ける")
        #expect(stacked.subTracks.count == 2)
        #expect(stacked.subTracks[0].lines.first?.text == "Yoru ni kakeru")
        #expect(stacked.subTracks[0].isRomanization == true)
        #expect(stacked.subTracks[1].lines.first?.text == "Racing into the night")
        #expect(stacked.subTracks[1].isRomanization == false)

        // Update sidecar on disk -> invalidateAndReload refreshes store.result
        try "[00:02.00]Updated local lyric".write(to: lrcURL, atomically: true, encoding: .utf8)
        store.invalidateAndReload(for: song)
        for _ in 0..<40 where store.result?.lines.first?.text != "Updated local lyric" {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(store.result?.lines.first?.text == "Updated local lyric")
    }

    // MARK: - Jellyfin Scan Retry & Fail-Fast Parity (JellyfinMappingTest.kt)

    @Test("JellyfinClient retries transient 503 & URLError on songs/playlists and fails fast on 401/403")
    func jellyfinRetry503URLErrorAndFailFast401403() async throws {
        let requestCount = Mutex(0)
        let page1Items = (0..<500).map { #"{"Id":"p1-\#($0)","Name":"Track \#($0)"}"# }.joined(separator: ",")
        let page1Body = Data(#"{"Items":[\#(page1Items)],"TotalRecordCount":502}"#.utf8)
        let page2Body = Data(#"{"Items":[{"Id":"p2-0","Name":"Final A"},{"Id":"p2-1","Name":"Final B"}],"TotalRecordCount":502}"#.utf8)
        let playlistBody = Data(#"{"Items":[{"Id":"pl-1","Name":"Mix","ChildCount":12}]}"#.utf8)

        Phase3MockURLProtocol.setHandler { req in
            let n = requestCount.withLock { val -> Int in
                val += 1
                return val
            }
            let url = req.url!
            switch n {
            case 1:
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, page1Body)
            case 2:
                return (HTTPURLResponse(url: url, statusCode: 503, httpVersion: nil, headerFields: nil)!, Data())
            case 3:
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, page2Body)
            case 4:
                return (HTTPURLResponse(url: url, statusCode: 401, httpVersion: nil, headerFields: nil)!, Data())
            case 5:
                return (HTTPURLResponse(url: url, statusCode: 403, httpVersion: nil, headerFields: nil)!, Data())
            case 6:
                throw URLError(.networkConnectionLost)
            case 7:
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, playlistBody)
            default:
                return (HTTPURLResponse(url: url, statusCode: 500, httpVersion: nil, headerFields: nil)!, Data())
            }
        }
        defer { Phase3MockURLProtocol.setHandler(nil) }

        let session = makeMockSession()
        defer { session.invalidateAndCancel() }
        let client = JellyfinClient(session: session)

        // Page 1 (200) -> Page 2 (503 transient -> retried -> 200) = 502 tracks in 3 requests
        let songs = try await client.listAudioSongs(
            baseURL: "https://jf.example.com",
            userId: "user-1",
            token: "tok-1",
            deviceId: "dev-1"
        )
        #expect(songs.count == 502)
        #expect(songs.last?.title == "Final B")
        #expect(requestCount.withLock { $0 } == 3)

        // 401 fails fast without retry (request #4)
        var gotExpired = false
        do {
            _ = try await client.listAudioSongs(baseURL: "https://jf.example.com", userId: "user-1", token: "tok-1", deviceId: "dev-1")
        } catch JellyfinError.sessionExpired {
            gotExpired = true
        }
        #expect(gotExpired == true)
        #expect(requestCount.withLock { $0 } == 4)

        // 403 fails fast without retry (request #5)
        var gotDenied = false
        do {
            _ = try await client.listAudioSongs(baseURL: "https://jf.example.com", userId: "user-1", token: "tok-1", deviceId: "dev-1")
        } catch JellyfinError.accessDenied {
            gotDenied = true
        }
        #expect(gotDenied == true)
        #expect(requestCount.withLock { $0 } == 5)

        // listPlaylists retries transient URLError(.networkConnectionLost) once and succeeds (requests #6 & #7)
        let playlists = try await client.listPlaylists(
            baseURL: "https://jf.example.com",
            userId: "user-1",
            token: "tok-1",
            deviceId: "dev-1"
        )
        #expect(playlists.count == 1)
        #expect(playlists.first?.name == "Mix")
        #expect(requestCount.withLock { $0 } == 7)
    }

    // MARK: - WebDAV Transient Retry, Case-Sensitivity, Root Containment & Auth Propagation

    @Test("WebDAVClient retries 503, preserves case-distinct paths, blocks root escapes, skips 403/404/410, and propagates 401/root errors")
    func webdavHardening() async throws {
        let liveLowerAttempts = Mutex(0)
        let escapedVisited = Mutex(false)
        let rootXML = """
        <?xml version="1.0" encoding="utf-8"?>
        <D:multistatus xmlns:D="DAV:">
          <D:response><D:href>/music/</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat></D:response>
          <D:response><D:href>/music/Live/</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat></D:response>
          <D:response><D:href>/music/LIVE/</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat></D:response>
          <D:response><D:href>/other/</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat></D:response>
          <D:response><D:href>/music/forbidden/</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat></D:response>
          <D:response><D:href>/music/missing/</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat></D:response>
          <D:response><D:href>/music/gone/</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat></D:response>
        </D:multistatus>
        """
        let liveMixedXML = """
        <?xml version="1.0" encoding="utf-8"?>
        <D:multistatus xmlns:D="DAV:">
          <D:response><D:href>/music/Live/</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat></D:response>
          <D:response><D:href>/music/Live/set1.flac</D:href><D:propstat><D:prop><D:displayname>set1.flac</D:displayname></D:prop></D:propstat></D:response>
        </D:multistatus>
        """
        let liveUpperXML = """
        <?xml version="1.0" encoding="utf-8"?>
        <D:multistatus xmlns:D="DAV:">
          <D:response><D:href>/music/LIVE/</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat></D:response>
          <D:response><D:href>/music/LIVE/set2.flac</D:href><D:propstat><D:prop><D:displayname>set2.flac</D:displayname></D:prop></D:propstat></D:response>
        </D:multistatus>
        """
        let authSubdirRootXML = """
        <?xml version="1.0" encoding="utf-8"?>
        <D:multistatus xmlns:D="DAV:">
          <D:response><D:href>/auth-test/</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat></D:response>
          <D:response><D:href>/auth-test/private/</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat></D:response>
        </D:multistatus>
        """

        Phase3MockURLProtocol.setHandler { req in
            let url = req.url!
            let path = url.path.hasSuffix("/") && url.path.count > 1 ? String(url.path.dropLast()) : url.path
            switch path {
            case "/music":
                return (HTTPURLResponse(url: url, statusCode: 207, httpVersion: nil, headerFields: nil)!, Data(rootXML.utf8))
            case "/music/Live":
                let attempt = liveLowerAttempts.withLock { v -> Int in
                    v += 1
                    return v
                }
                if attempt == 1 {
                    return (HTTPURLResponse(url: url, statusCode: 503, httpVersion: nil, headerFields: nil)!, Data())
                }
                return (HTTPURLResponse(url: url, statusCode: 207, httpVersion: nil, headerFields: nil)!, Data(liveMixedXML.utf8))
            case "/music/LIVE":
                return (HTTPURLResponse(url: url, statusCode: 207, httpVersion: nil, headerFields: nil)!, Data(liveUpperXML.utf8))
            case "/other":
                escapedVisited.withLock { $0 = true }
                return (HTTPURLResponse(url: url, statusCode: 207, httpVersion: nil, headerFields: nil)!, Data())
            case "/music/forbidden":
                return (HTTPURLResponse(url: url, statusCode: 403, httpVersion: nil, headerFields: nil)!, Data())
            case "/music/missing":
                return (HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
            case "/music/gone":
                return (HTTPURLResponse(url: url, statusCode: 410, httpVersion: nil, headerFields: nil)!, Data())
            case "/auth-test":
                return (HTTPURLResponse(url: url, statusCode: 207, httpVersion: nil, headerFields: nil)!, Data(authSubdirRootXML.utf8))
            case "/auth-test/private":
                return (HTTPURLResponse(url: url, statusCode: 401, httpVersion: nil, headerFields: nil)!, Data())
            default:
                return (HTTPURLResponse(url: url, statusCode: 403, httpVersion: nil, headerFields: nil)!, Data())
            }
        }
        defer { Phase3MockURLProtocol.setHandler(nil) }

        let session = makeMockSession()
        defer { session.invalidateAndCancel() }
        let client = WebDAVClient(session: session)

        // 1. Both case-distinct dirs (/music/Live/ & /music/LIVE/) scanned, /other/ blocked, 403/404/410 skipped
        let rootURL = try #require(URL(string: "https://nas.example.com/music/"))
        let audioFiles = try await client.listAudioFilesRecursively(at: rootURL)
        #expect(Set(audioFiles.map(\.name)) == ["set1.flac", "set2.flac"])
        #expect(liveLowerAttempts.withLock { $0 } == 2)
        #expect(escapedVisited.withLock { $0 } == false)

        // 2. Subdirectory 401 must propagate (never silently skipped)
        let authRoot = try #require(URL(string: "https://nas.example.com/auth-test/"))
        var subdirThrew401 = false
        do {
            _ = try await client.listAudioFilesRecursively(at: authRoot)
        } catch WebDAVError.httpStatus(401) {
            subdirThrew401 = true
        }
        #expect(subdirThrew401 == true)

        // 3. Root 403 must NOT be skipped
        let forbiddenRoot = try #require(URL(string: "https://nas.example.com/root-forbidden/"))
        var rootThrew403 = false
        do {
            _ = try await client.listAudioFilesRecursively(at: forbiddenRoot)
        } catch WebDAVError.httpStatus(403) {
            rootThrew403 = true
        }
        #expect(rootThrew403 == true)

        // 4. Embedded user:pass@ credentials in URL are rejected
        let credURL = try #require(URL(string: "https://user:pass@nas.example.com/music/"))
        var rejectedCred = false
        do {
            _ = try await client.listDirectory(at: credURL)
        } catch WebDAVError.invalidURL {
            rejectedCred = true
        }
        #expect(rejectedCred == true)

        // 5. Empty root path ("https://nas.example.com") excludes self-entry "/"
        let bareRootXML = """
        <?xml version="1.0" encoding="utf-8"?>
        <D:multistatus xmlns:D="DAV:">
          <D:response><D:href>/</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat></D:response>
          <D:response><D:href>/song.flac</D:href><D:propstat><D:prop><D:displayname>song.flac</D:displayname></D:prop></D:propstat></D:response>
        </D:multistatus>
        """
        let bareRoot = try #require(URL(string: "https://nas.example.com"))
        let bareEntries = WebDAVClient.parsePropfindXML(Data(bareRootXML.utf8), baseURL: bareRoot)
        #expect(bareEntries.count == 1)
        #expect(bareEntries.first?.name == "song.flac")
    }
}
