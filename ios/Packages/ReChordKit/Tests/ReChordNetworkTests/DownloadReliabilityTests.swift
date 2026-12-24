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
    private func makeMockSession(protocolClass: AnyClass) -> URLSession {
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

    @Test("DownloadStore uses bounded sequential Range chunks for googlevideo.com and reassembles exact bytes")
    @MainActor
    func chunkedGoogleVideoDownloadReassemblesAndEnforcesRanges() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord-gv-chunk-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // 1.2 MiB payload (> 2 x 512 KiB chunks for ANDROID_VR) with deterministic byte pattern.
        let totalSize = 1_200_000
        var payload = Data(count: totalSize)
        payload.withUnsafeMutableBytes { raw in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            for i in 0..<totalSize {
                ptr[i] = UInt8((i &* 31 &+ 7) & 0xFF)
            }
        }
        let expectedPayload = payload
        let observedRanges = Mutex<[String]>([])
        let observedUAs = Mutex<[String]>([])

        ChunkedGoogleVideoURLProtocol.setHandler { request in
            let url = request.url!
            let rangeHeader = request.value(forHTTPHeaderField: "Range")
            if let rangeHeader {
                observedRanges.withLock { $0.append(rangeHeader) }
            }
            if let ua = request.value(forHTTPHeaderField: "User-Agent") {
                observedUAs.withLock { $0.append(ua) }
            }
            // Mirror real googlevideo.com: reject unbounded GETs with HTTP 403!
            guard let rangeHeader, rangeHeader.hasPrefix("bytes=") else {
                let resp = HTTPURLResponse(url: url, statusCode: 403, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (resp, Data())
            }
            let parts = rangeHeader.dropFirst("bytes=".count).split(separator: "-")
            let start = Int(parts[0]) ?? 0
            let end = min(expectedPayload.count - 1, Int(parts[1]) ?? (expectedPayload.count - 1))
            let slice = expectedPayload[start...end]
            let resp = HTTPURLResponse(
                url: url,
                statusCode: 206,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Type": "audio/webm",
                    "Content-Range": "bytes \(start)-\(end)/\(expectedPayload.count)",
                    "Content-Length": "\(slice.count)",
                ]
            )!
            return (resp, Data(slice))
        }
        defer { ChunkedGoogleVideoURLProtocol.setHandler(nil) }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ChunkedGoogleVideoURLProtocol.self]
        let mockSession = URLSession(configuration: config)
        defer { mockSession.invalidateAndCancel() }

        let downloads = DownloadStore(directory: tempDir, documentsDirectory: tempDir, session: mockSession)
        let song = Song(videoId: "gv-opus-1", title: "Chunked Opus", artist: "Artist", sourceKind: .youtube)
        let gvURL = try #require(
            URL(string: "https://rr2---sn-test.googlevideo.com/videoplayback?c=ANDROID_VR&clen=\(totalSize)")
        )
        let stream = ResolvedStream(
            url: gvURL,
            headers: PlayerClientProfile.androidVR.mediaHeaders(),
            mimeType: "audio/webm; codecs=\"opus\"",
            codecName: "OPUS",
            bitrateKbps: 160,
            sampleRateHz: 48_000,
            contentLength: Int64(totalSize)
        )

        downloads.enqueueDownload(
            song: song,
            stream: stream,
            options: DownloadRequestOptions(saveMode: .documentsFiles, wifiOnly: false)
        )
        for _ in 0..<120 {
            if downloads.activeTaskCount == 0 && downloads.localSong(for: song.videoId) != nil { break }
            try await Task.sleep(for: .milliseconds(25))
        }

        let local = try #require(downloads.localSong(for: song.videoId))
        let savedURL = try #require(local.localURL)
        #expect(savedURL.pathExtension.lowercased() == "webm")
        let savedBytes = try Data(contentsOf: savedURL)
        #expect(savedBytes == expectedPayload)

        let ranges = observedRanges.withLock { $0 }
        #expect(ranges == [
            "bytes=0-524287",
            "bytes=524288-1048575",
            "bytes=1048576-1199999",
        ])
        let uas = observedUAs.withLock { $0 }
        #expect(uas.allSatisfy { $0 == PlayerClientProfile.androidVR.userAgent })
    }

    @Test("downloadChunked probes bytes=0-0 when clen is absent and recovers once from HTTP 403 via refreshStream")
    @MainActor
    func chunkedGoogleVideoProbeAndSingle403Refresh() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord-gv-refresh-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let freshPayload = Data((0..<24_000).map { UInt8($0 & 0xFF) })
        let staleURL = try #require(URL(string: "https://rr1---sn-stale.googlevideo.com/videoplayback?c=ANDROID_VR"))
        let freshURL = try #require(URL(string: "https://rr2---sn-fresh.googlevideo.com/videoplayback?c=IOS"))
        let refreshCalls = Mutex<Int>(0)
        let observedRanges = Mutex<[(host: String, range: String?)]>([])

        ChunkedGoogleVideoRefreshURLProtocol.setHandler { request in
            let url = request.url!
            let rangeHeader = request.value(forHTTPHeaderField: "Range")
            observedRanges.withLock { $0.append((url.host ?? "", rangeHeader)) }
            if url.host == "rr1---sn-stale.googlevideo.com" {
                let resp = HTTPURLResponse(url: url, statusCode: 403, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (resp, Data())
            }
            guard let rangeHeader, rangeHeader.hasPrefix("bytes=") else {
                let resp = HTTPURLResponse(url: url, statusCode: 403, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (resp, Data())
            }
            let parts = rangeHeader.dropFirst("bytes=".count).split(separator: "-")
            let start = Int(parts[0]) ?? 0
            let end = min(freshPayload.count - 1, Int(parts[1]) ?? (freshPayload.count - 1))
            let slice = freshPayload[start...end]
            let resp = HTTPURLResponse(
                url: url,
                statusCode: 206,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Type": "audio/mp4",
                    "Content-Range": "bytes \(start)-\(end)/\(freshPayload.count)",
                    "Content-Length": "\(slice.count)",
                ]
            )!
            return (resp, Data(slice))
        }
        defer { ChunkedGoogleVideoRefreshURLProtocol.setHandler(nil) }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ChunkedGoogleVideoRefreshURLProtocol.self]
        let mockSession = URLSession(configuration: config)
        defer { mockSession.invalidateAndCancel() }

        let downloads = DownloadStore(directory: tempDir, documentsDirectory: tempDir, session: mockSession)
        let song = Song(videoId: "gv-refresh-1", title: "Refreshed Track", artist: "Artist", sourceKind: .youtube)
        let initialStream = ResolvedStream(
            url: staleURL,
            headers: PlayerClientProfile.androidVR.mediaHeaders(),
            mimeType: "audio/webm; codecs=\"opus\"",
            codecName: "OPUS",
            bitrateKbps: 160,
            sampleRateHz: 48_000,
            contentLength: nil
        )

        downloads.enqueueDownload(
            song: song,
            stream: initialStream,
            options: DownloadRequestOptions(saveMode: .documentsFiles, wifiOnly: false),
            refreshStream: {
                refreshCalls.withLock { $0 += 1 }
                return ResolvedStream(
                    url: freshURL,
                    headers: PlayerClientProfile.ios.mediaHeaders(),
                    mimeType: "audio/mp4; codecs=\"mp4a.40.2\"",
                    codecName: "AAC",
                    bitrateKbps: 129,
                    sampleRateHz: 44_100,
                    contentLength: nil
                )
            }
        )
        for _ in 0..<120 {
            if downloads.activeTaskCount == 0 && downloads.localSong(for: song.videoId) != nil { break }
            try await Task.sleep(for: .milliseconds(25))
        }

        let local = try #require(downloads.localSong(for: song.videoId))
        let savedURL = try #require(local.localURL)
        // Refreshed stream switched from WebM/OPUS to MP4/AAC — saved extension and codec MUST match!
        #expect(savedURL.pathExtension.lowercased() == "m4a")
        #expect(local.codecName == "AAC")
        #expect(try Data(contentsOf: savedURL) == freshPayload)
        #expect(refreshCalls.withLock { $0 } == 1)

        let ranges = observedRanges.withLock { $0 }
        #expect(ranges.contains { $0.host == "rr1---sn-stale.googlevideo.com" && $0.range == "bytes=0-0" })
        #expect(ranges.contains { $0.host == "rr2---sn-fresh.googlevideo.com" && $0.range == "bytes=0-0" })
        #expect(ranges.contains { $0.host == "rr2---sn-fresh.googlevideo.com" && $0.range == "bytes=0-\(freshPayload.count - 1)" })
    }

    @Test("downloadChunked truncates and restarts from byte 0 on mid-download 403 and caps refresh to once")
    func chunkedMidDownload403RestartsCleanlyAndCapsRefresh() async throws {
        let stagingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord-gv-mid403-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: stagingDir) }

        let bgSession = BackgroundDownloadSession(
            identifier: "com.rechord.test.mid403.\(UUID().uuidString)",
            forceEphemeral: true,
            stagingDirectory: stagingDir
        )
        defer { bgSession.invalidateAndCancel() }

        let oldChunk0 = Data(repeating: 0xAA, count: 1024)
        let freshPayload = Data(repeating: 0xBB, count: 2048)
        let oldURL = try #require(URL(string: "https://rr1---sn-mid.googlevideo.com/videoplayback?c=ANDROID_VR&clen=2048"))
        let freshURL = try #require(URL(string: "https://rr2---sn-midfresh.googlevideo.com/videoplayback?c=ANDROID_VR&clen=2048"))

        ChunkedEdgeCaseURLProtocol.setHandler { request in
            let url = request.url!
            let range = request.value(forHTTPHeaderField: "Range") ?? ""
            if url.host == "rr1---sn-mid.googlevideo.com" {
                if range == "bytes=0-1023" {
                    let resp = HTTPURLResponse(
                        url: url,
                        statusCode: 206,
                        httpVersion: "HTTP/1.1",
                        headerFields: [
                            "Content-Type": "audio/webm",
                            "Content-Range": "bytes 0-1023/2048",
                            "Content-Length": "1024",
                        ]
                    )!
                    return (resp, oldChunk0)
                }
                let resp = HTTPURLResponse(url: url, statusCode: 403, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (resp, Data())
            }
            let parts = range.dropFirst("bytes=".count).split(separator: "-")
            let start = Int(parts[0]) ?? 0
            let end = min(freshPayload.count - 1, Int(parts[1]) ?? (freshPayload.count - 1))
            let slice = freshPayload[start...end]
            let resp = HTTPURLResponse(
                url: url,
                statusCode: 206,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Type": "audio/webm",
                    "Content-Range": "bytes \(start)-\(end)/\(freshPayload.count)",
                    "Content-Length": "\(slice.count)",
                ]
            )!
            return (resp, Data(slice))
        }
        defer { ChunkedEdgeCaseURLProtocol.setHandler(nil) }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [ChunkedEdgeCaseURLProtocol.self]
        let mockSession = URLSession(configuration: cfg)
        defer { mockSession.invalidateAndCancel() }

        let (tempURL, _, refreshed) = try await bgSession.downloadChunked(
            request: URLRequest(url: oldURL),
            videoId: "mid-403",
            expectedContentLength: 2048,
            maxChunkBytes: 1024,
            session: mockSession,
            refreshStream: {
                ResolvedStream(
                    url: freshURL,
                    headers: PlayerClientProfile.androidVR.mediaHeaders(),
                    mimeType: "audio/webm",
                    codecName: "OPUS",
                    contentLength: 2048
                )
            }
        )
        defer { try? FileManager.default.removeItem(at: tempURL) }

        // Must be 100% 0xBB from freshURL — zero 0xAA bytes spliced from oldURL!
        #expect(refreshed?.url == freshURL)
        #expect(try Data(contentsOf: tempURL) == freshPayload)

        // Now verify single-refresh cap when BOTH initial and refreshed URLs 403, and zero leaked temp files.
        let refreshCount = Mutex<Int>(0)
        ChunkedEdgeCaseURLProtocol.setHandler { request in
            let resp = HTTPURLResponse(url: request.url!, statusCode: 403, httpVersion: "HTTP/1.1", headerFields: nil)!
            return (resp, Data())
        }
        var caughtStatus: DownloadTransferError? = nil
        do {
            _ = try await bgSession.downloadChunked(
                request: URLRequest(url: oldURL),
                videoId: "double-403",
                expectedContentLength: 2048,
                maxChunkBytes: 1024,
                session: mockSession,
                refreshStream: {
                    refreshCount.withLock { $0 += 1 }
                    return ResolvedStream(url: freshURL, mimeType: "audio/webm", codecName: "OPUS", contentLength: 2048)
                }
            )
        } catch let err as DownloadTransferError {
            caughtStatus = err
        }
        #expect(caughtStatus == .httpStatus(403))
        #expect(refreshCount.withLock { $0 } == 1)
        let leftover = (try? FileManager.default.contentsOfDirectory(atPath: stagingDir.path)) ?? []
        #expect(leftover.filter { $0.hasPrefix("chunked-") && $0 != tempURL.lastPathComponent }.isEmpty)
    }

    @Test("downloadChunked validates HTTP 200 vs 206, Content-Range offset mismatch, and unsupported Content-Type")
    func chunkedValidationEdgeCases() async throws {
        let stagingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord-gv-edges-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: stagingDir) }

        let bgSession = BackgroundDownloadSession(
            identifier: "com.rechord.test.edges.\(UUID().uuidString)",
            forceEphemeral: true,
            stagingDirectory: stagingDir
        )
        defer { bgSession.invalidateAndCancel() }

        let testURL = try #require(URL(string: "https://rr1---sn-edge.googlevideo.com/videoplayback?c=IOS&clen=2048"))
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [ChunkedEdgeCaseURLProtocol.self]
        let mockSession = URLSession(configuration: cfg)
        defer { mockSession.invalidateAndCancel() }

        // 1. Full 200 OK at position 0 succeeds cleanly.
        let fullPayload = Data(repeating: 0x55, count: 2048)
        ChunkedEdgeCaseURLProtocol.setHandler { request in
            let resp = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Type": "audio/mp4",
                    "Content-Length": "\(fullPayload.count)",
                ]
            )!
            return (resp, fullPayload)
        }
        defer { ChunkedEdgeCaseURLProtocol.setHandler(nil) }
        let (okURL, _, _) = try await bgSession.downloadChunked(
            request: URLRequest(url: testURL),
            videoId: "edge-200-ok",
            expectedContentLength: 2048,
            maxChunkBytes: 1024,
            session: mockSession
        )
        #expect(try Data(contentsOf: okURL) == fullPayload)
        try? FileManager.default.removeItem(at: okURL)

        // 2. HTTP 200 OK on chunk 2 (position > 0) fails with unexpectedFullResponse.
        ChunkedEdgeCaseURLProtocol.setHandler { request in
            let range = request.value(forHTTPHeaderField: "Range") ?? ""
            if range == "bytes=0-1023" {
                let resp = HTTPURLResponse(
                    url: request.url!,
                    statusCode: 206,
                    httpVersion: "HTTP/1.1",
                    headerFields: [
                        "Content-Type": "audio/mp4",
                        "Content-Range": "bytes 0-1023/2048",
                        "Content-Length": "1024",
                    ]
                )!
                return (resp, Data(repeating: 0x11, count: 1024))
            }
            let resp = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "audio/mp4", "Content-Length": "2048"]
            )!
            return (resp, fullPayload)
        }
        var err200Mid: DownloadTransferError? = nil
        do {
            _ = try await bgSession.downloadChunked(
                request: URLRequest(url: testURL),
                videoId: "edge-200-mid",
                expectedContentLength: 2048,
                maxChunkBytes: 1024,
                session: mockSession
            )
        } catch let e as DownloadTransferError {
            err200Mid = e
        }
        #expect(err200Mid == .unexpectedFullResponse)

        // 3. Mismatched Content-Range start offset fails with contentRangeMismatch.
        ChunkedEdgeCaseURLProtocol.setHandler { request in
            let resp = HTTPURLResponse(
                url: request.url!,
                statusCode: 206,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Type": "audio/mp4",
                    "Content-Range": "bytes 500-1523/2048",
                    "Content-Length": "1024",
                ]
            )!
            return (resp, Data(repeating: 0x22, count: 1024))
        }
        var errMismatch: DownloadTransferError? = nil
        do {
            _ = try await bgSession.downloadChunked(
                request: URLRequest(url: testURL),
                videoId: "edge-range-mismatch",
                expectedContentLength: 2048,
                maxChunkBytes: 1024,
                session: mockSession
            )
        } catch let e as DownloadTransferError {
            errMismatch = e
        }
        #expect(errMismatch == .contentRangeMismatch)

        // 4. Unsupported Content-Type fails with unsupportedContentType and cleans up temp file.
        ChunkedEdgeCaseURLProtocol.setHandler { request in
            let resp = HTTPURLResponse(
                url: request.url!,
                statusCode: 206,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Type": "text/html; charset=utf-8",
                    "Content-Range": "bytes 0-1023/2048",
                ]
            )!
            return (resp, Data("<html>error</html>".utf8))
        }
        var errContentType: DownloadTransferError? = nil
        do {
            _ = try await bgSession.downloadChunked(
                request: URLRequest(url: testURL),
                videoId: "edge-html",
                expectedContentLength: 2048,
                maxChunkBytes: 1024,
                session: mockSession
            )
        } catch let e as DownloadTransferError {
            errContentType = e
        }
        #expect(errContentType == .unsupportedContentType)

        let leftover = (try? FileManager.default.contentsOfDirectory(atPath: stagingDir.path)) ?? []
        #expect(leftover.filter { $0.hasPrefix("chunked-") }.isEmpty)
    }
}

private final class ChunkedEdgeCaseURLProtocol: URLProtocol, @unchecked Sendable {
    private static let handlerLock = Mutex<(@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?>(nil)

    static func setHandler(_ block: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?) {
        handlerLock.withLock { $0 = block }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let block = Self.handlerLock.withLock { $0 }
        guard let block else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }
        do {
            let (resp, data) = try block(request)
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            if !data.isEmpty {
                client?.urlProtocol(self, didLoad: data)
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private final class ChunkedGoogleVideoURLProtocol: URLProtocol, @unchecked Sendable {
    private static let handlerLock = Mutex<(@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?>(nil)

    static func setHandler(_ block: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?) {
        handlerLock.withLock { $0 = block }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let block = Self.handlerLock.withLock { $0 }
        guard let block else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }
        do {
            let (resp, data) = try block(request)
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            if !data.isEmpty {
                client?.urlProtocol(self, didLoad: data)
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private final class ChunkedGoogleVideoRefreshURLProtocol: URLProtocol, @unchecked Sendable {
    private static let handlerLock = Mutex<(@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?>(nil)

    static func setHandler(_ block: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?) {
        handlerLock.withLock { $0 = block }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let block = Self.handlerLock.withLock { $0 }
        guard let block else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }
        do {
            let (resp, data) = try block(request)
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            if !data.isEmpty {
                client?.urlProtocol(self, didLoad: data)
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
