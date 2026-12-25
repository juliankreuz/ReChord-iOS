// ReChordNetworkTests — Bounded sequential Range chunked download, probe, 403 refresh,
// and Content-Range validation tests (serialized with DownloadReliabilityTests).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import ReChordCore
@testable import ReChordNetwork
import Synchronization
import Testing

extension DownloadReliabilityTests {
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
