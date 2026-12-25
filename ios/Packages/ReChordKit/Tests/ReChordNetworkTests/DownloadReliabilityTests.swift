// ReChordNetworkTests — Reliability tests for BackgroundDownloadSession foreground fallback,
// redirect header sanitization, DownloadStore validation/metadata enrichment, and
// OnlineMusicStore downloadTrack error propagation & ignoreExistingDownload re-download bypass.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import ReChordCore
@testable import ReChordNetwork
import Synchronization
import Testing

private final class PrimaryFailURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) -> (URLResponse?, Data?, Error?))?
    private static let lock = NSLock()

    static func setHandler(_ h: (@Sendable (URLRequest) -> (URLResponse?, Data?, Error?))?) {
        lock.lock()
        handler = h
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        let h = Self.handler
        Self.lock.unlock()
        guard let h else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let (response, data, error) = h(request)
        if let error {
            client?.urlProtocol(self, didFailWithError: error)
            return
        }
        if let response {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        if let data {
            client?.urlProtocol(self, didLoad: data)
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private final class ForegroundFallbackURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) -> (URLResponse?, Data?, Error?))?
    private static let lock = NSLock()

    static func setHandler(_ h: (@Sendable (URLRequest) -> (URLResponse?, Data?, Error?))?) {
        lock.lock()
        handler = h
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        let h = Self.handler
        Self.lock.unlock()
        guard let h else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let (response, data, error) = h(request)
        if let error {
            client?.urlProtocol(self, didFailWithError: error)
            return
        }
        if let response {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        if let data {
            client?.urlProtocol(self, didLoad: data)
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite("Download Reliability, Fallback & Validation", .serialized)
struct DownloadReliabilityTests {
    func makeMockSession(protocolClass: AnyClass) -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [protocolClass]
        return URLSession(configuration: cfg)
    }

    @Test("BackgroundDownloadSession falls back to in-process foreground session on HTTP 403 and transport errors")
    func backgroundSessionFallsBackToForeground() async throws {
        let stagingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord-bg-fb-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: stagingDir) }

        let expectedPayload = Data(repeating: 0x3C, count: 2048)
        let primaryHits = Mutex<Int>(0)
        let foregroundHits = Mutex<Int>(0)

        PrimaryFailURLProtocol.setHandler { req in
            primaryHits.withLock { $0 += 1 }
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 403,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "text/html"]
            )!
            return (resp, Data("Forbidden".utf8), nil)
        }
        ForegroundFallbackURLProtocol.setHandler { req in
            foregroundHits.withLock { $0 += 1 }
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Type": "audio/webm",
                    "Content-Length": "\(expectedPayload.count)"
                ]
            )!
            return (resp, expectedPayload, nil)
        }
        defer {
            PrimaryFailURLProtocol.setHandler(nil)
            ForegroundFallbackURLProtocol.setHandler(nil)
        }

        let session = BackgroundDownloadSession(
            identifier: "com.rechord.test.fallback.\(UUID().uuidString)",
            forceEphemeral: true,
            stagingDirectory: stagingDir,
            protocolClasses: [PrimaryFailURLProtocol.self],
            foregroundProtocolClasses: [ForegroundFallbackURLProtocol.self],
            enableForegroundFallback: true
        )
        defer { session.invalidateAndCancel() }

        let req = URLRequest(url: URL(string: "https://example.invalid/audio.webm")!)
        let (fileURL, response) = try await session.download(request: req, videoId: "fb-vid-1")
        defer { try? FileManager.default.removeItem(at: fileURL) }

        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(try Data(contentsOf: fileURL) == expectedPayload)
        #expect(primaryHits.withLock { $0 } == 1)
        #expect(foregroundHits.withLock { $0 } == 1)
        #expect(session.pendingDownloadsSnapshot().isEmpty)

        // Transport error on primary must also fall back to foreground session.
        PrimaryFailURLProtocol.setHandler { _ in
            primaryHits.withLock { $0 += 1 }
            return (nil, nil, URLError(.backgroundSessionWasDisconnected))
        }
        let (fileURL2, response2) = try await session.download(request: req, videoId: "fb-vid-2")
        defer { try? FileManager.default.removeItem(at: fileURL2) }

        #expect((response2 as? HTTPURLResponse)?.statusCode == 200)
        #expect(try Data(contentsOf: fileURL2) == expectedPayload)
        #expect(primaryHits.withLock { $0 } == 2)
        #expect(foregroundHits.withLock { $0 } == 2)
    }

    @Test("DownloadStore rejects HLS manifests, HTML error pages, and empty payloads with clear errors")
    @MainActor
    func downloadStoreRejectsInvalidStreamsAndPayloads() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord-dl-validate-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = DownloadStore(
            directory: tempDir,
            documentsDirectory: tempDir,
            session: makeMockSession(protocolClass: ForegroundFallbackURLProtocol.self)
        )

        // 1. HLS manifest rejected before network request
        let hlsSong = Song(videoId: "hls-1", title: "HLS Song", artist: "Artist", sourceKind: .youtube)
        let hlsStream = ResolvedStream(
            url: URL(string: "https://example.invalid/master.m3u8")!,
            mimeType: "application/vnd.apple.mpegurl",
            codecName: "AAC"
        )
        store.enqueueDownload(song: hlsSong, stream: hlsStream)
        if case .failed(let msg) = store.activeStates[hlsSong.videoId] {
            #expect(msg.localizedCaseInsensitiveContains("HLS"))
        } else {
            Issue.record("Expected HLS stream to fail cleanly")
        }
        #expect(store.trackedSongs[hlsSong.videoId]?.title == "HLS Song")
        #expect(store.activeTaskCount == 0)

        // Dismiss clears failed state & tracked song metadata
        store.dismissState(videoId: hlsSong.videoId)
        #expect(store.activeStates[hlsSong.videoId] == nil)
        #expect(store.trackedSongs[hlsSong.videoId] == nil)

        // 2. HTML error page returned with HTTP 200 rejected
        let htmlSong = Song(videoId: "html-1", title: "HTML Song", artist: "Artist", sourceKind: .youtube)
        ForegroundFallbackURLProtocol.setHandler { req in
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "text/html; charset=utf-8"]
            )!
            return (resp, Data("<html>error</html>".utf8), nil)
        }
        defer { ForegroundFallbackURLProtocol.setHandler(nil) }

        store.enqueueDownload(
            song: htmlSong,
            stream: ResolvedStream(
                url: URL(string: "https://example.invalid/track.m4a")!,
                mimeType: "audio/mp4",
                codecName: "AAC"
            )
        )
        for _ in 0..<60 {
            if store.activeTaskCount == 0 { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        if case .failed(let msg) = store.activeStates[htmlSong.videoId] {
            #expect(msg.localizedCaseInsensitiveContains("unsupported"))
        } else {
            Issue.record("Expected text/html payload to fail, got \(String(describing: store.activeStates[htmlSong.videoId]))")
        }
        #expect(store.localSong(for: htmlSong.videoId) == nil)

        // 3. Empty 0-byte audio response rejected
        let emptySong = Song(videoId: "empty-1", title: "Empty Song", artist: "Artist", sourceKind: .youtube)
        ForegroundFallbackURLProtocol.setHandler { req in
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "audio/mp4"]
            )!
            return (resp, Data(), nil)
        }
        store.enqueueDownload(
            song: emptySong,
            stream: ResolvedStream(
                url: URL(string: "https://example.invalid/empty.m4a")!,
                mimeType: "audio/mp4",
                codecName: "AAC"
            )
        )
        for _ in 0..<60 {
            if store.activeTaskCount == 0 { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        if case .failed(let msg) = store.activeStates[emptySong.videoId] {
            #expect(msg.localizedCaseInsensitiveContains("empty"))
        } else {
            Issue.record("Expected 0-byte payload to fail, got \(String(describing: store.activeStates[emptySong.videoId]))")
        }
        #expect(store.localSong(for: emptySong.videoId) == nil)
    }

    @Test("DownloadStore attaches default User-Agent and persists resolved codec and quality metadata")
    @MainActor
    func downloadStoreEnrichesMetadataAndSetsUserAgent() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord-dl-meta-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let capturedUA = Mutex<String?>(nil)
        let payload = Data(repeating: 0x1A, count: 1024)
        ForegroundFallbackURLProtocol.setHandler { req in
            capturedUA.withLock { $0 = req.value(forHTTPHeaderField: "User-Agent") }
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Type": "audio/webm",
                    "Content-Length": "\(payload.count)"
                ]
            )!
            return (resp, payload, nil)
        }
        defer { ForegroundFallbackURLProtocol.setHandler(nil) }

        let store = DownloadStore(
            directory: tempDir,
            documentsDirectory: tempDir,
            session: makeMockSession(protocolClass: ForegroundFallbackURLProtocol.self)
        )
        let song = Song(videoId: "meta-opus-1", title: "Opus Track", artist: "Artist", sourceKind: .youtube)
        let stream = ResolvedStream(
            url: URL(string: "https://example.invalid/opus.webm")!,
            headers: [:],
            mimeType: "audio/webm; codecs=\"opus\"",
            codecName: "OPUS",
            bitrateKbps: 160,
            sampleRateHz: 48_000,
            bitDepth: nil,
            sourceKind: .youtube
        )
        store.enqueueDownload(song: song, stream: stream)

        for _ in 0..<60 {
            if store.activeTaskCount == 0 && store.localSong(for: song.videoId) != nil { break }
            try await Task.sleep(for: .milliseconds(25))
        }

        #expect(capturedUA.withLock { $0 } == ReChordVersion.userAgent)
        let saved = try #require(store.localSong(for: song.videoId))
        #expect(saved.codecName == "OPUS")
        #expect(saved.bitrateKbps == 160)
        #expect(saved.sampleRateHz == 48_000)
        #expect(saved.localURL?.pathExtension.lowercased() == "webm")
        #expect(store.trackedSongs[song.videoId] == nil)
    }

    @Test("OnlineMusicStore.resolvePlayableStream bypasses existing download when ignoreExistingDownload is true")
    @MainActor
    func resolvePlayableStreamIgnoreExistingDownload() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord-dl-bypass-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suite = "rechord.test.dl.bypass.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let existingFile = tempDir.appendingPathComponent("already.m4a")
        try Data("stub-audio".utf8).write(to: existingFile)

        let downloads = DownloadStore(directory: tempDir, documentsDirectory: tempDir)
        let song = Song(videoId: "bypass-vid-1", title: "Existing Song", artist: "Artist", sourceKind: .youtube)
        downloads.enqueueDownload(
            song: song,
            stream: ResolvedStream(url: existingFile, mimeType: "audio/mp4", codecName: "AAC"),
            options: DownloadRequestOptions(saveMode: .documentsFiles, wifiOnly: false)
        )
        for _ in 0..<60 {
            if downloads.activeTaskCount == 0 && downloads.localSong(for: song.videoId) != nil { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(downloads.localSong(for: song.videoId) != nil)

        let store = OnlineMusicStore(downloads: downloads, defaults: defaults)
        // Normal playback returns local file:// immediately even in Local Only mode.
        store.isLocalOnlyMode = true
        let playbackStream = try await store.resolvePlayableStream(for: song)
        #expect(playbackStream.url.isFileURL)

        // Re-download mode (`ignoreExistingDownload: true`) MUST bypass local file:// and hit the online guard.
        var bypassedLocalCopy = false
        do {
            _ = try await store.resolvePlayableStream(for: song, ignoreExistingDownload: true)
        } catch {
            bypassedLocalCopy = true
        }
        #expect(bypassedLocalCopy)
    }

    @Test("OnlineMusicStore.downloadTrack surfaces resolution errors into DownloadStore.activeStates")
    @MainActor
    func downloadTrackSurfacesResolutionFailure() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord-dl-err-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suite = "rechord.test.dl.err.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let downloads = DownloadStore(directory: tempDir, documentsDirectory: tempDir)
        let store = OnlineMusicStore(downloads: downloads, defaults: defaults)
        let settings = AppSettings(defaults: defaults)
        settings.downloadWifiOnly = false

        // An addon track referencing an unconfigured addon ID fails immediately during stream resolution.
        let brokenAddonSong = Song(
            videoId: "addon:missing-addon:track-99",
            title: "Broken Addon Track",
            artist: "Artist",
            sourceKind: .addon
        )

        var threw = false
        do {
            try await store.downloadTrack(brokenAddonSong, settings: settings)
        } catch {
            threw = true
        }
        #expect(threw)
        if case .failed(let message) = downloads.activeStates[brokenAddonSong.videoId] {
            #expect(!message.isEmpty)
        } else {
            Issue.record("Expected failed state after stream resolution error, got \(String(describing: downloads.activeStates[brokenAddonSong.videoId]))")
        }
        #expect(downloads.trackedSongs[brokenAddonSong.videoId]?.title == "Broken Addon Track")
    }

    @Test("BackgroundDownloadSession strips auth headers on cross-origin redirect and preserves them on same-origin redirect")
    func backgroundSessionRedirectHeaderSanitization() async throws {
        let stagingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord-bg-redir-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: stagingDir) }

        let session = BackgroundDownloadSession(
            identifier: "com.rechord.test.redir.\(UUID().uuidString)",
            forceEphemeral: true,
            stagingDirectory: stagingDir
        )
        defer { session.invalidateAndCancel() }

        let tempSession = URLSession(configuration: .ephemeral)
        defer { tempSession.invalidateAndCancel() }

        let originURL = try #require(URL(string: "https://origin.example.invalid/audio.flac"))
        let sameOriginTarget = try #require(URL(string: "https://origin.example.invalid/cdn/audio.flac"))
        let crossOriginTarget = try #require(URL(string: "https://other.example.invalid/cdn/audio.flac"))

        var originalReq = URLRequest(url: originURL)
        originalReq.setValue("Bearer secret", forHTTPHeaderField: "Authorization")
        originalReq.setValue("emby-secret", forHTTPHeaderField: "X-Emby-Token")
        originalReq.setValue("mb-secret", forHTTPHeaderField: "X-MediaBrowser-Token")
        originalReq.setValue("session=1", forHTTPHeaderField: "Cookie")
        originalReq.setValue("ReChordTest/1.0", forHTTPHeaderField: "User-Agent")

        let task = tempSession.downloadTask(with: originalReq)
        let redirectResp = try #require(HTTPURLResponse(
            url: originURL,
            statusCode: 302,
            httpVersion: "HTTP/1.1",
            headerFields: nil
        ))

        var sameOriginReq = originalReq
        sameOriginReq.url = sameOriginTarget
        let sameOriginResult: URLRequest? = await withCheckedContinuation { cont in
            session.urlSession(
                tempSession,
                task: task,
                willPerformHTTPRedirection: redirectResp,
                newRequest: sameOriginReq
            ) { result in
                cont.resume(returning: result)
            }
        }
        #expect(sameOriginResult?.value(forHTTPHeaderField: "Authorization") == "Bearer secret")
        #expect(sameOriginResult?.value(forHTTPHeaderField: "X-Emby-Token") == "emby-secret")
        #expect(sameOriginResult?.value(forHTTPHeaderField: "Cookie") == "session=1")

        var crossOriginReq = originalReq
        crossOriginReq.url = crossOriginTarget
        let crossOriginResult: URLRequest? = await withCheckedContinuation { cont in
            session.urlSession(
                tempSession,
                task: task,
                willPerformHTTPRedirection: redirectResp,
                newRequest: crossOriginReq
            ) { result in
                cont.resume(returning: result)
            }
        }
        #expect(crossOriginResult?.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(crossOriginResult?.value(forHTTPHeaderField: "X-Emby-Token") == nil)
        #expect(crossOriginResult?.value(forHTTPHeaderField: "X-MediaBrowser-Token") == nil)
        #expect(crossOriginResult?.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(crossOriginResult?.value(forHTTPHeaderField: "User-Agent") == "ReChordTest/1.0")
    }

    @Test("DownloadStore.cancelDownload preserves existing offline file and ignores stale preparing tokens")
    @MainActor
    func cancelDownloadPreservesFileAndIgnoresStaleToken() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord-dl-cancel-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suite = "rechord.test.dl.cancel.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let webmSource = tempDir.appendingPathComponent("existing.webm")
        try Data(repeating: 0x1A, count: 1200).write(to: webmSource)

        let downloads = DownloadStore(directory: tempDir, documentsDirectory: tempDir)
        let song = Song(videoId: "cancel-vid-1", title: "Saved Opus Track", artist: "Artist", sourceKind: .youtube)
        downloads.enqueueDownload(
            song: song,
            stream: ResolvedStream(url: webmSource, mimeType: "audio/webm", codecName: "OPUS"),
            options: DownloadRequestOptions(saveMode: .documentsFiles, wifiOnly: false)
        )
        for _ in 0..<60 {
            if downloads.activeTaskCount == 0 && downloads.localSong(for: song.videoId) != nil { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let savedURL = try #require(downloads.localSong(for: song.videoId)?.localURL)
        #expect(FileManager.default.fileExists(atPath: savedURL.path))

        // Verify resolvePlayableStream infers audio/webm + OPUS for downloaded .webm tracks
        let store = OnlineMusicStore(downloads: downloads, defaults: defaults)
        let resolved = try await store.resolvePlayableStream(for: song)
        #expect(resolved.url.isFileURL)
        #expect(resolved.mimeType == "audio/webm")
        #expect(resolved.codecName == "OPUS")

        // Simulate a re-download preparing, then user taps Cancel -> existing saved file MUST remain intact!
        let staleToken = downloads.markPreparing(song: song)
        downloads.cancelDownload(videoId: song.videoId)
        #expect(downloads.activeStates[song.videoId] == nil)
        #expect(downloads.localSong(for: song.videoId) != nil)
        #expect(FileManager.default.fileExists(atPath: savedURL.path))

        // Stale resolution failure using the invalidated token must NOT resurrect a Failed row.
        downloads.markFailed(song: song, message: "Stale timeout", preparingToken: staleToken)
        #expect(downloads.activeStates[song.videoId] == nil)
    }

    @Test("PlayerClientProfile.rangeBytesFor enforces HTTP/HTTPS scheme, exact googlevideo.com host, and client chunk caps")
    func rangeBytesForHostAndClientValidation() throws {
        let vrURL = try #require(URL(string: "https://rr2---sn-abc.googlevideo.com/videoplayback?c=ANDROID_VR&clen=1024"))
        let tvSimpleURL = try #require(URL(string: "https://rr2---sn-abc.googlevideo.com/videoplayback?c=TVHTML5_SIMPLY_EMBEDDED_PLAYER&clen=1024"))
        let iosURL = try #require(URL(string: "https://rr1---sn-xyz.googlevideo.com/videoplayback?c=IOS&clen=1024"))
        let rootGV = try #require(URL(string: "https://googlevideo.com/videoplayback?c=WEB_REMIX"))
        let fileGV = try #require(URL(string: "file://googlevideo.com/local.m4a"))
        let spoofed = try #require(URL(string: "https://evilgooglevideo.com/videoplayback?c=ANDROID_VR"))
        let other = try #require(URL(string: "https://cdn.example.invalid/audio.flac"))

        #expect(PlayerClientProfile.rangeBytesFor(vrURL) == 512 * 1024)
        #expect(PlayerClientProfile.rangeBytesFor(tvSimpleURL) == 512 * 1024)
        #expect(PlayerClientProfile.rangeBytesFor(iosURL) == 1024 * 1024)
        #expect(PlayerClientProfile.rangeBytesFor(rootGV) == 1024 * 1024)
        #expect(PlayerClientProfile.rangeBytesFor(fileGV) == Int64.max)
        #expect(PlayerClientProfile.rangeBytesFor(spoofed) == Int64.max)
        #expect(PlayerClientProfile.rangeBytesFor(other) == Int64.max)
    }

    @Test("BackgroundDownloadSession.parseContentRange enforces strict RFC bytes syntax")
    func parseContentRangeStrictSyntax() {
        let valid = BackgroundDownloadSession.parseContentRange("bytes 0-524287/1200000")
        #expect(valid == BackgroundDownloadSession.ParsedContentRange(start: 0, end: 524_287, total: 1_200_000))

        let unknownTotal = BackgroundDownloadSession.parseContentRange("bytes 0-0/*")
        #expect(unknownTotal == BackgroundDownloadSession.ParsedContentRange(start: 0, end: 0, total: nil))

        #expect(BackgroundDownloadSession.parseContentRange("items 0-0/1234") == nil)
        #expect(BackgroundDownloadSession.parseContentRange("bytes */1234") == nil)
        #expect(BackgroundDownloadSession.parseContentRange("bytes 10-5/100") == nil)
        #expect(BackgroundDownloadSession.parseContentRange("bytes 0-100/100") == nil)
        #expect(BackgroundDownloadSession.parseContentRange("") == nil)
    }

}
