// ReChordNetwork — Delegate-driven URLSession background download coordinator for iOS offline tracks.
// Uses `URLSessionConfiguration.background` inside real iOS app bundles (with persisted pending manifest
// and live `didWriteData` progress), and falls back safely to ephemeral delegate sessions in SwiftPM/CLI tests.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import OSLog
import ReChordCore
import Synchronization

/// Typed transfer failures surfaced by chunked or direct download helpers.
public enum DownloadTransferError: Error, LocalizedError, Sendable, Equatable {
    case httpStatus(Int)
    case unsupportedContentType
    case missingContentLength
    case stalled(Int64)
    case unexpectedFullResponse
    case contentRangeMismatch
    case exceedsSizeLimit

    public var errorDescription: String? {
        switch self {
        case .httpStatus(let code):
            return "HTTP \(code)"
        case .unsupportedContentType:
            return "Server returned an unsupported response instead of audio."
        case .missingContentLength:
            return "Track unavailable: could not determine stream length."
        case .stalled(let bytes):
            return "Download stalled at \(bytes)B."
        case .unexpectedFullResponse:
            return "Server ignored byte range mid-download."
        case .contentRangeMismatch:
            return "Server returned an invalid byte range."
        case .exceedsSizeLimit:
            return "Download exceeds maximum supported file size."
        }
    }
}

/// Persisted record for an in-flight background download so app relaunches can audit or clean up pending tasks.
public struct PendingBackgroundDownload: Codable, Sendable, Equatable {
    public let videoId: String
    public let taskIdentifier: Int
    public let startedAt: Date

    public init(videoId: String, taskIdentifier: Int, startedAt: Date = Date()) {
        self.videoId = videoId
        self.taskIdentifier = taskIdentifier
        self.startedAt = startedAt
    }
}

/// Delegate-based download session supporting iOS background transfer continuation, live byte progress,
/// cross-origin auth-header stripping, and automatic in-process fallback when `nsurlsessiond` fails.
/// Never uses `URLSession.download(for:)` on a background configuration (which throws `NSGenericException` on iOS).
public final class BackgroundDownloadSession: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    public static let sessionIdentifier: String = {
        if let bundleId = Bundle.main.bundleIdentifier, !bundleId.isEmpty {
            return "\(bundleId).downloads"
        }
        return "com.rechord.ios.downloads"
    }()
    public static let shared = BackgroundDownloadSession()

    private static let logger = Logger(subsystem: "com.rechord.app", category: "BackgroundDownloadSession")

    private struct TaskKey: Hashable, Sendable {
        let isForeground: Bool
        let taskIdentifier: Int
    }

    private final class DownloadCancelGate: Sendable {
        private struct GateState: Sendable {
            var task: URLSessionDownloadTask?
            var finished = false
            var cancelled = false
        }

        private let gate = Mutex(GateState())

        /// Registers the task if not already cancelled; returns false if cancellation won the race.
        func register(task: URLSessionDownloadTask) -> Bool {
            gate.withLock { s in
                if s.cancelled || Task.isCancelled {
                    s.finished = true
                    return false
                }
                s.task = task
                return true
            }
        }

        /// Cancels the task if still in-flight; no-op once finished (zero leaked keys).
        func cancel() {
            let taskToCancel = gate.withLock { s -> URLSessionDownloadTask? in
                guard !s.finished else { return nil }
                s.cancelled = true
                return s.task
            }
            taskToCancel?.cancel()
        }

        func markFinished() {
            gate.withLock { s in
                s.finished = true
                s.task = nil
            }
        }
    }

    private struct ActiveTaskEntry: Sendable {
        let videoId: String
        let continuation: CheckedContinuation<(URL, URLResponse), Error>
        let onProgress: (@Sendable (Double) -> Void)?
        let cancelGate: DownloadCancelGate
        var movedTempURL: URL?
        var moveError: Error?
    }

    private struct CoordinatorState: Sendable {
        var entries: [TaskKey: ActiveTaskEntry] = [:]
        var backgroundCompletionHandler: (@Sendable () -> Void)?
        var pendingRecords: [Int: PendingBackgroundDownload] = [:]
    }

    private let state = Mutex(CoordinatorState())
    private let sessionIdentifier: String
    private let stagingDirectory: URL
    private let manifestURL: URL
    private let delegateQueue: OperationQueue
    private let manifestQueue = DispatchQueue(label: "com.rechord.downloads.manifest", qos: .utility)
    private var sessionStorage: URLSession!
    private var foregroundSessionStorage: URLSession!
    private var foregroundSessionObjectID: ObjectIdentifier!
    private let fallbackToForegroundOnFailure: Bool

    /// True when running with a genuine iOS `URLSessionConfiguration.background` session.
    public let isUsingBackgroundConfiguration: Bool

    public init(
        identifier: String = BackgroundDownloadSession.sessionIdentifier,
        forceEphemeral: Bool = false,
        stagingDirectory: URL? = nil,
        protocolClasses: [AnyClass]? = nil,
        foregroundProtocolClasses: [AnyClass]? = nil,
        enableForegroundFallback: Bool? = nil
    ) {
        self.sessionIdentifier = identifier
        let queue = OperationQueue()
        queue.name = "com.rechord.downloads.delegate"
        queue.maxConcurrentOperationCount = 1
        // Suspend delegate delivery until both sessions, `foregroundSessionObjectID`, and the persisted
        // pending manifest are fully initialized so relaunch callbacks cannot race `init`.
        queue.isSuspended = true
        self.delegateQueue = queue

        let rootDir: URL
        if let stagingDirectory {
            rootDir = stagingDirectory
        } else {
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            rootDir = caches.appendingPathComponent("ReChordBackgroundDownloads", isDirectory: true)
        }
        self.stagingDirectory = rootDir
        self.manifestURL = rootDir.appendingPathComponent("pending-downloads.json")

        let useBackground: Bool
        #if os(iOS)
        let bundleId = Bundle.main.bundleIdentifier ?? ""
        useBackground = !forceEphemeral && !bundleId.isEmpty && !bundleId.contains("xctest")
        #else
        useBackground = false
        #endif
        self.isUsingBackgroundConfiguration = useBackground
        self.fallbackToForegroundOnFailure = enableForegroundFallback ?? useBackground

        super.init()

        let config: URLSessionConfiguration
        #if os(iOS)
        if useBackground {
            config = URLSessionConfiguration.background(withIdentifier: identifier)
            config.isDiscretionary = false
            config.sessionSendsLaunchEvents = true
            config.waitsForConnectivity = false
        } else {
            config = URLSessionConfiguration.ephemeral
            config.waitsForConnectivity = false
            if let protocolClasses {
                config.protocolClasses = protocolClasses
            }
        }
        #else
        config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        if let protocolClasses {
            config.protocolClasses = protocolClasses
        }
        #endif
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 600

        let fgConfig = URLSessionConfiguration.ephemeral
        fgConfig.waitsForConnectivity = false
        fgConfig.httpShouldSetCookies = false
        fgConfig.httpCookieStorage = nil
        fgConfig.httpCookieAcceptPolicy = .never
        fgConfig.urlCache = nil
        fgConfig.timeoutIntervalForRequest = 30
        fgConfig.timeoutIntervalForResource = 600
        if let fgProtos = foregroundProtocolClasses ?? protocolClasses {
            fgConfig.protocolClasses = fgProtos
        }

        let fgSession = URLSession(configuration: fgConfig, delegate: self, delegateQueue: queue)
        self.foregroundSessionStorage = fgSession
        self.foregroundSessionObjectID = ObjectIdentifier(fgSession)
        self.sessionStorage = URLSession(configuration: config, delegate: self, delegateQueue: queue)
        loadPendingManifest()
        queue.isSuspended = false
    }

    /// Starts a delegate-driven download task and awaits its completion with live progress callbacks.
    /// Automatically uses the in-process foreground session for `file://` URLs or when `nsurlsessiond`
    /// fails/rejects an HTTP transfer on iOS.
    public func download(
        request: URLRequest,
        videoId: String,
        preferForeground: Bool = false,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> (URL, URLResponse) {
        try Task.checkCancellation()
        if preferForeground || request.url?.isFileURL == true {
            return try await performDownload(
                request: request,
                videoId: videoId,
                useForeground: true,
                onProgress: onProgress
            )
        }

        do {
            let result = try await performDownload(
                request: request,
                videoId: videoId,
                useForeground: false,
                onProgress: onProgress
            )
            if fallbackToForegroundOnFailure,
               let http = result.1 as? HTTPURLResponse,
               !(200...299).contains(http.statusCode) {
                try? FileManager.default.removeItem(at: result.0)
                Self.logger.warning(
                    "Background download HTTP \(http.statusCode, privacy: .public) for \(videoId, privacy: .private); retrying in-process"
                )
                return try await performDownload(
                    request: request,
                    videoId: videoId,
                    useForeground: true,
                    onProgress: onProgress
                )
            }
            return result
        } catch is CancellationError {
            throw CancellationError()
        } catch let urlError as URLError where urlError.code == .cancelled {
            throw CancellationError()
        } catch {
            guard fallbackToForegroundOnFailure else {
                throw error
            }
            Self.logger.warning(
                "Background download failed for \(videoId, privacy: .private) (\(error.localizedDescription, privacy: .public)); retrying in-process"
            )
            return try await performDownload(
                request: request,
                videoId: videoId,
                useForeground: true,
                onProgress: onProgress
            )
        }
    }

    /// Maximum file size permitted for a single chunked range download (1 GiB safety cap).
    private static let maxChunkedDownloadBytes: Int64 = 1_073_741_824
    private static let chunkStreamBufferBytes: Int = 65_536
    private static let chunkRefusalCodes: Set<Int> = [403, 404, 410]

    internal struct ParsedContentRange: Sendable, Equatable {
        let start: Int64
        let end: Int64
        let total: Int64?
    }

    /// Strictly parses an HTTP `Content-Range` header of the form `bytes <start>-<end>/<total|*>`.
    internal static func parseContentRange(_ header: String?) -> ParsedContentRange? {
        guard let raw = header?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let lowerPrefix = raw.prefix(6).lowercased()
        guard lowerPrefix == "bytes " else { return nil }
        let spec = raw.dropFirst(6).trimmingCharacters(in: .whitespacesAndNewlines)
        let slashParts = spec.split(separator: "/", omittingEmptySubsequences: false)
        guard slashParts.count == 2 else { return nil }

        let rangePart = slashParts[0].trimmingCharacters(in: .whitespacesAndNewlines)
        let totalPart = slashParts[1].trimmingCharacters(in: .whitespacesAndNewlines)
        let dashParts = rangePart.split(separator: "-", omittingEmptySubsequences: false)
        guard dashParts.count == 2,
              let start = Int64(dashParts[0]),
              let end = Int64(dashParts[1]),
              start >= 0,
              end >= start else {
            return nil
        }

        let total: Int64?
        if totalPart == "*" {
            total = nil
        } else {
            guard let parsedTotal = Int64(totalPart), parsedTotal > end else {
                return nil
            }
            total = parsedTotal
        }
        return ParsedContentRange(start: start, end: end, total: total)
    }

    /// Downloads a stream in bounded sequential HTTP `Range` chunks (required for YouTube `googlevideo.com`,
    /// which returns HTTP 403 or throttles to ~15 KB/s on unbounded full-file `GET` requests).
    /// Streams response bodies incrementally via `URLSession.bytes(for:)` so headers and byte caps are
    /// validated before buffering payload data, and supports a single stream re-resolution on HTTP 403/404/410.
    public func downloadChunked(
        request: URLRequest,
        videoId: String,
        expectedContentLength: Int64?,
        maxChunkBytes: Int64,
        initialMimeType: String = "",
        session: URLSession? = nil,
        refreshStream: (@Sendable () async throws -> ResolvedStream?)? = nil,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> (URL, URLResponse, ResolvedStream?) {
        try Task.checkCancellation()
        guard let initialURL = request.url else {
            throw URLError(.badURL)
        }
        let activeSession: URLSession = session ?? foregroundSessionStorage
        let allowsCellular = request.allowsCellularAccess
        let allowsExpensive = request.allowsExpensiveNetworkAccess

        var activeURL = initialURL
        var activeHeaders = Self.normalizedChunkHeaders(request.allHTTPHeaderFields ?? [:])
        var activeMaxChunk = max(1, maxChunkBytes)
        var refreshedStream: ResolvedStream? = nil
        var didReresolve = false

        func attemptReresolve(for statusCode: Int, at position: Int64) async throws -> Int64? {
            guard !didReresolve, let refreshStream else { return nil }
            didReresolve = true
            Self.logger.warning(
                "Chunked download HTTP \(statusCode, privacy: .public) for \(videoId, privacy: .private) at \(position, privacy: .public)B; re-resolving stream"
            )
            guard let fresh = try await refreshStream() else { return nil }
            let scheme = fresh.url.scheme?.lowercased() ?? ""
            guard (scheme == "http" || scheme == "https"),
                  !DownloadStore.isHLSPlaylist(mimeType: fresh.mimeType, url: fresh.url) else {
                return nil
            }
            let freshHeaders = Self.normalizedChunkHeaders(fresh.headers)
            let freshLimit = PlayerClientProfile.rangeBytesFor(fresh.url)
            let resolvedChunkLimit = freshLimit < Int64.max ? freshLimit : max(1, maxChunkBytes)
            let freshTotal = try await Self.resolveChunkedTotalLength(
                url: fresh.url,
                headers: freshHeaders,
                expectedContentLength: fresh.contentLength,
                allowsCellular: allowsCellular,
                allowsExpensive: allowsExpensive,
                session: activeSession
            )
            activeURL = fresh.url
            activeHeaders = freshHeaders
            activeMaxChunk = resolvedChunkLimit
            refreshedStream = fresh
            return freshTotal
        }

        var total: Int64
        do {
            total = try await Self.resolveChunkedTotalLength(
                url: activeURL,
                headers: activeHeaders,
                expectedContentLength: expectedContentLength,
                allowsCellular: allowsCellular,
                allowsExpensive: allowsExpensive,
                session: activeSession
            )
        } catch DownloadTransferError.httpStatus(let code) where Self.chunkRefusalCodes.contains(code) {
            guard let refreshedTotal = try await attemptReresolve(for: code, at: 0) else {
                throw DownloadTransferError.httpStatus(code)
            }
            total = refreshedTotal
        }

        let fm = FileManager.default
        try fm.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
        let tempURL = stagingDirectory.appendingPathComponent("chunked-\(UUID().uuidString).tmp")
        guard fm.createFile(atPath: tempURL.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }

        var fileHandle: FileHandle? = nil
        var completed = false
        defer {
            if let handle = fileHandle {
                try? handle.close()
            }
            if !completed {
                try? fm.removeItem(at: tempURL)
            }
        }
        fileHandle = try FileHandle(forWritingTo: tempURL)

        var position: Int64 = 0
        var lastResponse: URLResponse? = nil
        var writeBuffer = Data()
        writeBuffer.reserveCapacity(Self.chunkStreamBufferBytes)

        while position < total {
            try Task.checkCancellation()
            let chunkLen = min(activeMaxChunk, total - position)
            let endByte = position + chunkLen - 1

            var chunkReq = URLRequest(url: activeURL)
            chunkReq.httpMethod = "GET"
            chunkReq.cachePolicy = .reloadIgnoringLocalCacheData
            chunkReq.allowsCellularAccess = allowsCellular
            chunkReq.allowsExpensiveNetworkAccess = allowsExpensive
            for (k, v) in activeHeaders {
                chunkReq.setValue(v, forHTTPHeaderField: k)
            }
            chunkReq.setValue("bytes=\(position)-\(endByte)", forHTTPHeaderField: "Range")

            let (asyncBytes, response) = try await activeSession.bytes(for: chunkReq)
            try Task.checkCancellation()

            var isFull200Response = false
            var expected200Length: Int64? = nil
            var effectiveChunkCap: Int64 = chunkLen

            if let http = response as? HTTPURLResponse {
                if Self.chunkRefusalCodes.contains(http.statusCode) {
                    if let refreshedTotal = try await attemptReresolve(for: http.statusCode, at: position) {
                        // Always restart cleanly from byte 0 on refresh so bytes from two different
                        // renditions/itags can never be spliced together.
                        if position > 0 {
                            try fileHandle?.truncate(atOffset: 0)
                            try fileHandle?.seek(toOffset: 0)
                            position = 0
                        }
                        total = refreshedTotal
                        continue
                    }
                    throw DownloadTransferError.httpStatus(http.statusCode)
                }
                guard http.statusCode == 200 || http.statusCode == 206 else {
                    throw DownloadTransferError.httpStatus(http.statusCode)
                }
                if DownloadStore.isUnsupportedDownloadContentType(http.value(forHTTPHeaderField: "Content-Type")) {
                    throw DownloadTransferError.unsupportedContentType
                }

                if http.statusCode == 200 {
                    guard position == 0 else {
                        throw DownloadTransferError.unexpectedFullResponse
                    }
                    if http.expectedContentLength > 0 {
                        guard http.expectedContentLength <= Self.maxChunkedDownloadBytes else {
                            throw DownloadTransferError.exceedsSizeLimit
                        }
                        expected200Length = http.expectedContentLength
                    }
                    isFull200Response = true
                } else {
                    // HTTP 206 Partial Content: strictly validate Content-Range when supplied.
                    if let rawRange = http.value(forHTTPHeaderField: "Content-Range") {
                        guard let parsed = Self.parseContentRange(rawRange),
                              parsed.start == position else {
                            throw DownloadTransferError.contentRangeMismatch
                        }
                        if let serverTotal = parsed.total {
                            guard serverTotal <= Self.maxChunkedDownloadBytes else {
                                throw DownloadTransferError.exceedsSizeLimit
                            }
                            if position == 0 {
                                total = serverTotal
                            } else if serverTotal != total {
                                throw DownloadTransferError.contentRangeMismatch
                            }
                        }
                        effectiveChunkCap = min(chunkLen, total - position)
                    }
                    if http.expectedContentLength > 0,
                       http.expectedContentLength > Self.maxChunkedDownloadBytes - position {
                        throw DownloadTransferError.exceedsSizeLimit
                    }
                }
            }

            writeBuffer.removeAll(keepingCapacity: true)
            var bytesReadForChunk: Int64 = 0
            let maxBytesForThisResponse: Int64 = isFull200Response
                ? Self.maxChunkedDownloadBytes
                : effectiveChunkCap

            for try await byte in asyncBytes {
                if !isFull200Response && bytesReadForChunk >= maxBytesForThisResponse {
                    break
                }
                if bytesReadForChunk >= Self.maxChunkedDownloadBytes - position {
                    throw DownloadTransferError.exceedsSizeLimit
                }
                writeBuffer.append(byte)
                bytesReadForChunk += 1
                if writeBuffer.count >= Self.chunkStreamBufferBytes {
                    try Task.checkCancellation()
                    try fileHandle?.write(contentsOf: writeBuffer)
                    writeBuffer.removeAll(keepingCapacity: true)
                }
            }
            if !writeBuffer.isEmpty {
                try Task.checkCancellation()
                try fileHandle?.write(contentsOf: writeBuffer)
                writeBuffer.removeAll(keepingCapacity: true)
            }

            guard bytesReadForChunk > 0 else {
                throw DownloadTransferError.stalled(position)
            }
            if isFull200Response {
                if let expected200Length, bytesReadForChunk != expected200Length {
                    throw DownloadTransferError.stalled(bytesReadForChunk)
                }
                position = bytesReadForChunk
                lastResponse = response
                onProgress?(1.0)
                break
            }

            position += bytesReadForChunk
            lastResponse = response
            if total > 0 {
                onProgress?(min(1.0, max(0.0, Double(position) / Double(total))))
            }
        }

        guard let finalResponse = lastResponse, position > 0 else {
            throw DownloadTransferError.stalled(position)
        }
        try fileHandle?.close()
        fileHandle = nil
        completed = true
        return (tempURL, finalResponse, refreshedStream)
    }

    private static func normalizedChunkHeaders(_ raw: [String: String]) -> [String: String] {
        var headers: [String: String] = [:]
        var hasUserAgent = false
        for (k, v) in raw {
            if k.caseInsensitiveCompare("Range") == .orderedSame {
                continue
            }
            if k.caseInsensitiveCompare("User-Agent") == .orderedSame {
                hasUserAgent = true
            }
            headers[k] = v
        }
        if !hasUserAgent {
            headers["User-Agent"] = ReChordVersion.userAgent
        }
        return headers
    }

    private static func extractQueryContentLength(from url: URL) -> Int64? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?
            .first(where: { $0.name == "clen" })?
            .value
            .flatMap(Int64.init)
            .flatMap { $0 > 0 ? $0 : nil }
    }

    private static func resolveChunkedTotalLength(
        url: URL,
        headers: [String: String],
        expectedContentLength: Int64?,
        allowsCellular: Bool,
        allowsExpensive: Bool,
        session: URLSession
    ) async throws -> Int64 {
        if let expected = expectedContentLength, expected > 0 {
            guard expected <= maxChunkedDownloadBytes else {
                throw DownloadTransferError.exceedsSizeLimit
            }
            return expected
        }
        if let clen = extractQueryContentLength(from: url) {
            guard clen <= maxChunkedDownloadBytes else {
                throw DownloadTransferError.exceedsSizeLimit
            }
            return clen
        }

        var probeReq = URLRequest(url: url)
        probeReq.httpMethod = "GET"
        probeReq.cachePolicy = .reloadIgnoringLocalCacheData
        probeReq.allowsCellularAccess = allowsCellular
        probeReq.allowsExpensiveNetworkAccess = allowsExpensive
        for (k, v) in headers {
            probeReq.setValue(v, forHTTPHeaderField: k)
        }
        probeReq.setValue("bytes=0-0", forHTTPHeaderField: "Range")

        // Use `bytes(for:)` so only response headers are read — never buffers an ignored-Range 200 OK body in RAM.
        let (_, response) = try await session.bytes(for: probeReq)
        guard let http = response as? HTTPURLResponse else {
            throw DownloadTransferError.missingContentLength
        }
        guard http.statusCode == 200 || http.statusCode == 206 else {
            throw DownloadTransferError.httpStatus(http.statusCode)
        }
        if DownloadStore.isUnsupportedDownloadContentType(http.value(forHTTPHeaderField: "Content-Type")) {
            throw DownloadTransferError.unsupportedContentType
        }
        let total: Int64?
        if http.statusCode == 206 {
            total = parseContentRange(http.value(forHTTPHeaderField: "Content-Range"))?.total
        } else {
            total = http.expectedContentLength > 0 ? http.expectedContentLength : nil
        }
        guard let resolvedTotal = total, resolvedTotal > 0 else {
            throw DownloadTransferError.missingContentLength
        }
        guard resolvedTotal <= maxChunkedDownloadBytes else {
            throw DownloadTransferError.exceedsSizeLimit
        }
        return resolvedTotal
    }

    private func performDownload(
        request: URLRequest,
        videoId: String,
        useForeground: Bool,
        onProgress: (@Sendable (Double) -> Void)?
    ) async throws -> (URL, URLResponse) {
        try Task.checkCancellation()
        let session: URLSession = useForeground ? foregroundSessionStorage : sessionStorage
        let task = session.downloadTask(with: request)
        let key = TaskKey(isForeground: useForeground, taskIdentifier: task.taskIdentifier)
        let cancelGate = DownloadCancelGate()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let registered = state.withLock { s -> Bool in
                    s.entries[key] = ActiveTaskEntry(
                        videoId: videoId,
                        continuation: continuation,
                        onProgress: onProgress,
                        cancelGate: cancelGate
                    )
                    guard cancelGate.register(task: task) else {
                        s.entries.removeValue(forKey: key)
                        return false
                    }
                    if !useForeground {
                        s.pendingRecords[task.taskIdentifier] = PendingBackgroundDownload(
                            videoId: videoId,
                            taskIdentifier: task.taskIdentifier
                        )
                    }
                    return true
                }
                guard registered else {
                    task.cancel()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if !useForeground {
                    persistPendingManifest()
                }
                task.resume()
            }
        } onCancel: {
            cancelGate.cancel()
        }
    }

    /// Cancels all tasks and invalidates both underlying `URLSession` instances (for test teardown).
    public func invalidateAndCancel() {
        sessionStorage.invalidateAndCancel()
        foregroundSessionStorage.invalidateAndCancel()
    }

    /// Registers the system background completion handler delivered by UIKit's `AppDelegate`.
    public func handleEventsForBackgroundURLSession(
        identifier: String,
        completionHandler: @escaping @Sendable () -> Void
    ) {
        guard identifier == sessionIdentifier else {
            completionHandler()
            return
        }
        let previous = state.withLock { s -> (@Sendable () -> Void)? in
            let old = s.backgroundCompletionHandler
            s.backgroundCompletionHandler = completionHandler
            return old
        }
        if let previous {
            DispatchQueue.main.async {
                previous()
            }
        }
    }

    /// Snapshot of currently pending background downloads (used for diagnostics and tests).
    public func pendingDownloadsSnapshot() -> [PendingBackgroundDownload] {
        state.withLock { Array($0.pendingRecords.values) }
    }

    // MARK: - URLSessionDownloadDelegate

    private func taskKey(for session: URLSession, task: URLSessionTask) -> TaskKey {
        TaskKey(
            isForeground: ObjectIdentifier(session) == foregroundSessionObjectID,
            taskIdentifier: task.taskIdentifier
        )
    }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        let fromURL = task.currentRequest?.url ?? task.originalRequest?.url
        let toURL = request.url
        let sameOrigin: Bool
        if let fromURL, let toURL {
            sameOrigin = fromURL.scheme?.lowercased() == toURL.scheme?.lowercased()
                && fromURL.host?.lowercased() == toURL.host?.lowercased()
                && fromURL.port == toURL.port
        } else {
            sameOrigin = false
        }
        if sameOrigin {
            completionHandler(request)
            return
        }
        var sanitized = request
        sanitized.setValue(nil, forHTTPHeaderField: "Authorization")
        sanitized.setValue(nil, forHTTPHeaderField: "X-Emby-Token")
        sanitized.setValue(nil, forHTTPHeaderField: "X-MediaBrowser-Token")
        sanitized.setValue(nil, forHTTPHeaderField: "Cookie")
        completionHandler(sanitized)
    }

    public func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let ratio = min(1.0, max(0.0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
        let key = taskKey(for: session, task: downloadTask)
        let callback = state.withLock { $0.entries[key]?.onProgress }
        callback?(ratio)
    }

    public func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        // Apple deletes `location` immediately after this delegate method returns,
        // so move/copy into our staging directory synchronously before returning.
        let fm = FileManager.default
        let staged = stagingDirectory.appendingPathComponent("bg-\(UUID().uuidString).tmp")
        var movedURL: URL?
        var moveErr: Error?
        do {
            try fm.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
            do {
                try fm.moveItem(at: location, to: staged)
            } catch {
                try fm.copyItem(at: location, to: staged)
            }
            movedURL = staged
        } catch {
            moveErr = error
            Self.logger.error("Failed to preserve downloaded temp file: \(error.localizedDescription, privacy: .public)")
        }

        let key = taskKey(for: session, task: downloadTask)
        state.withLock { s in
            if var entry = s.entries[key] {
                entry.movedTempURL = movedURL
                entry.moveError = moveErr
                s.entries[key] = entry
            } else if let movedURL {
                // Orphaned relaunch completion without an active caller: clean up temp file.
                try? fm.removeItem(at: movedURL)
            }
        }
    }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        let key = taskKey(for: session, task: task)
        let entry = state.withLock { s -> ActiveTaskEntry? in
            if !key.isForeground {
                s.pendingRecords.removeValue(forKey: key.taskIdentifier)
            }
            return s.entries.removeValue(forKey: key)
        }
        if !key.isForeground {
            persistPendingManifest()
        }

        guard let entry else { return }
        entry.cancelGate.markFinished()

        if let error {
            if let moved = entry.movedTempURL {
                try? FileManager.default.removeItem(at: moved)
            }
            if let urlErr = error as? URLError, urlErr.code == .cancelled {
                entry.continuation.resume(throwing: CancellationError())
            } else {
                entry.continuation.resume(throwing: error)
            }
            return
        }

        if let moveErr = entry.moveError {
            entry.continuation.resume(throwing: moveErr)
            return
        }

        guard let fileURL = entry.movedTempURL, let response = task.response else {
            if let moved = entry.movedTempURL {
                try? FileManager.default.removeItem(at: moved)
            }
            entry.continuation.resume(throwing: URLError(.cannotOpenFile))
            return
        }
        entry.continuation.resume(returning: (fileURL, response))
    }

    public func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let handler = state.withLock { s -> (@Sendable () -> Void)? in
            let current = s.backgroundCompletionHandler
            s.backgroundCompletionHandler = nil
            return current
        }
        guard let handler else { return }
        DispatchQueue.main.async {
            handler()
        }
    }

    // MARK: - Pending Manifest Persistence

    private func loadPendingManifest() {
        guard let data = try? Data(contentsOf: manifestURL),
              let decoded = try? JSONDecoder().decode([PendingBackgroundDownload].self, from: data) else {
            return
        }
        state.withLock { s in
            for item in decoded {
                s.pendingRecords[item.taskIdentifier] = item
            }
        }
    }

    private func persistPendingManifest() {
        manifestQueue.async { [weak self] in
            guard let self else { return }
            let records = self.state.withLock { Array($0.pendingRecords.values) }
            let url = self.manifestURL
            let dir = self.stagingDirectory
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let data = try JSONEncoder().encode(records)
                try data.write(to: url, options: .atomic)
            } catch {
                Self.logger.debug("Unable to persist pending download manifest: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
