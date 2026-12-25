// ReChordAudio — Bounded, atomic disk LRU cache for recently streamed online audio.
// Stores container/codec/source metadata alongside SHA-256 keyed files in Caches/ReChordStreamAudio
// so cached WebM/Opus, FLAC, and MP4/AAC streams route through the exact matching decoder on replay.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import CryptoKit
import Foundation
import Observation
import OSLog
import ReChordCore
import Synchronization

/// MainActor-observable, zero-disk-I/O mirror of cached stream video IDs for instant SwiftUI menu state.
@MainActor
@Observable
public final class StreamAudioCacheStatus {
    public static let shared = StreamAudioCacheStatus()

    public private(set) var cachedVideoIds: Set<String> = []
    private var lastGeneration: UInt64 = 0

    public init() {}

    public func isCached(videoId: String) -> Bool {
        cachedVideoIds.contains(videoId)
    }

    public func warmUp() {
        Task {
            await StreamAudioCache.shared.refreshSharedStatus()
        }
    }

    internal func sync(videoIds: Set<String>, generation: UInt64) {
        guard generation >= lastGeneration else { return }
        lastGeneration = generation
        if cachedVideoIds != videoIds {
            cachedVideoIds = videoIds
        }
    }
}

/// Chunk-streaming `URLSessionDataDelegate` that writes HTTP response bodies directly into a `.part`
/// file in OS buffer chunks (zero byte-by-byte async hops), enforces a hard byte cap, verifies
/// `Content-Length` completeness, and strips auth headers fail-closed on cross-origin redirects.
private final class StreamCacheTransferDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private struct ActiveTransfer {
        let partURL: URL
        let maxBytes: Int64
        var fileHandle: FileHandle?
        var expectedLength: Int64 = -1
        var writtenBytes: Int64 = 0
        var failed: Bool = false
        let continuation: CheckedContinuation<(URL, Int64)?, Never>
    }

    private struct State {
        var transfers: [Int: ActiveTransfer] = [:]
        var activeTasks: [Int: URLSessionDataTask] = [:]
        var earlyCancelledTaskIds: Set<Int> = []
    }

    private let state = Mutex(State())
    private let delegateQueue: OperationQueue
    private var sessionStorage: URLSession!

    override init() {
        let q = OperationQueue()
        q.name = "com.rechord.streamcache.transfer"
        q.maxConcurrentOperationCount = 1
        self.delegateQueue = q
        super.init()
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpShouldSetCookies = false
        cfg.httpCookieStorage = nil
        cfg.httpCookieAcceptPolicy = .never
        cfg.urlCache = nil
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 120
        self.sessionStorage = URLSession(configuration: cfg, delegate: self, delegateQueue: q)
    }

    func downloadBounded(request: URLRequest, to partURL: URL, maxBytes: Int64) async -> (URL, Int64)? {
        guard !Task.isCancelled else { return nil }
        let task = sessionStorage.dataTask(with: request)
        let taskId = task.taskIdentifier

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let shouldCancel = state.withLock { s -> Bool in
                    if s.earlyCancelledTaskIds.remove(taskId) != nil || Task.isCancelled {
                        return true
                    }
                    s.transfers[taskId] = ActiveTransfer(
                        partURL: partURL,
                        maxBytes: maxBytes,
                        continuation: continuation
                    )
                    s.activeTasks[taskId] = task
                    return false
                }
                if shouldCancel {
                    task.cancel()
                    try? FileManager.default.removeItem(at: partURL)
                    continuation.resume(returning: nil)
                    return
                }
                task.resume()
            }
        } onCancel: {
            let taskToCancel = self.state.withLock { s -> URLSessionDataTask? in
                if let active = s.activeTasks[taskId] {
                    return active
                }
                s.earlyCancelledTaskIds.insert(taskId)
                return nil
            }
            taskToCancel?.cancel()
        }
    }

    func urlSession(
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

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        let taskId = dataTask.taskIdentifier
        guard let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode) else {
            state.withLock { $0.transfers[taskId]?.failed = true }
            completionHandler(.cancel)
            return
        }
        let expected = http.expectedContentLength
        let allow: Bool = state.withLock { s in
            guard var entry = s.transfers[taskId] else { return false }
            if expected > entry.maxBytes {
                entry.failed = true
                s.transfers[taskId] = entry
                return false
            }
            entry.expectedLength = expected
            let fm = FileManager.default
            do {
                try fm.createDirectory(at: entry.partURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                fm.createFile(atPath: entry.partURL.path, contents: nil)
                entry.fileHandle = try FileHandle(forWritingTo: entry.partURL)
                s.transfers[taskId] = entry
                return true
            } catch {
                entry.failed = true
                s.transfers[taskId] = entry
                return false
            }
        }
        completionHandler(allow ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !data.isEmpty else { return }
        let taskId = dataTask.taskIdentifier
        let shouldCancel: Bool = state.withLock { s in
            guard var entry = s.transfers[taskId], !entry.failed, let handle = entry.fileHandle else {
                return true
            }
            let nextTotal = entry.writtenBytes + Int64(data.count)
            if nextTotal > entry.maxBytes {
                entry.failed = true
                try? handle.close()
                entry.fileHandle = nil
                s.transfers[taskId] = entry
                return true
            }
            do {
                try handle.write(contentsOf: data)
                entry.writtenBytes = nextTotal
                s.transfers[taskId] = entry
                return false
            } catch {
                entry.failed = true
                try? handle.close()
                entry.fileHandle = nil
                s.transfers[taskId] = entry
                return true
            }
        }
        if shouldCancel {
            dataTask.cancel()
        }
    }

    private struct FinishedTransfer: Sendable {
        let partURL: URL
        let expectedLength: Int64
        let writtenBytes: Int64
        let failed: Bool
        let continuation: CheckedContinuation<(URL, Int64)?, Never>
    }

    func invalidate() {
        sessionStorage.finishTasksAndInvalidate()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let taskId = task.taskIdentifier
        let finished: FinishedTransfer? = state.withLock { s in
            s.activeTasks.removeValue(forKey: taskId)
            guard let entry = s.transfers.removeValue(forKey: taskId) else { return nil }
            try? entry.fileHandle?.close()
            return FinishedTransfer(
                partURL: entry.partURL,
                expectedLength: entry.expectedLength,
                writtenBytes: entry.writtenBytes,
                failed: entry.failed,
                continuation: entry.continuation
            )
        }
        guard let entry = finished else { return }

        let lengthComplete = (entry.expectedLength <= 0 || entry.writtenBytes == entry.expectedLength)
        if error == nil && !entry.failed && entry.writtenBytes > 0 && lengthComplete {
            entry.continuation.resume(returning: (entry.partURL, entry.writtenBytes))
        } else {
            try? FileManager.default.removeItem(at: entry.partURL)
            entry.continuation.resume(returning: nil)
        }
    }
}

/// Metadata recorded for each cached streamed audio file so playback preserves exact codec routing
/// (e.g., `.webm` Opus through `WebMOpusStreamer`, `.flac`/`.m4a` through CoreAudio/AVAudioFile)
/// and knows whether a background lossless upgrade should still be attempted.
public struct StreamAudioCacheEntry: Codable, Sendable, Equatable {
    public let videoId: String
    public let fileName: String
    public let mimeType: String
    public let codecName: String
    public let bitrateKbps: Int
    public let sampleRateHz: Int?
    public let bitDepth: Int?
    public let sourceKind: TrackSourceKind
    public let sourceName: String?
    public let isLossless: Bool
    public let byteSize: Int64
    public var lastAccessedAt: Date

    public init(
        videoId: String,
        fileName: String,
        mimeType: String,
        codecName: String,
        bitrateKbps: Int,
        sampleRateHz: Int? = nil,
        bitDepth: Int? = nil,
        sourceKind: TrackSourceKind = .youtube,
        sourceName: String? = nil,
        isLossless: Bool = false,
        byteSize: Int64,
        lastAccessedAt: Date = Date()
    ) {
        self.videoId = videoId
        self.fileName = fileName
        self.mimeType = mimeType
        self.codecName = codecName
        self.bitrateKbps = bitrateKbps
        self.sampleRateHz = sampleRateHz
        self.bitDepth = bitDepth
        self.sourceKind = sourceKind
        self.sourceName = sourceName
        self.isLossless = isLossless
        self.byteSize = byteSize
        self.lastAccessedAt = lastAccessedAt
    }

    /// True when this cached stream is a WebM/Matroska Opus container that must play through
    /// `WebMOpusStreamer` rather than `AVAudioFile`.
    public var requiresWebMOpusStreamer: Bool {
        ProgressiveWebMOpusStream.shouldUseWebMOpusStreamer(
            codecName: codecName,
            mimeType: mimeType,
            url: URL(fileURLWithPath: fileName)
        )
    }
}

/// Actor-isolated disk LRU cache for recently streamed online audio tracks.
public actor StreamAudioCache {
    public static let shared = StreamAudioCache(syncsSharedStatus: true)

    /// Maximum single-track size eligible for automatic stream caching (128 MiB).
    public static let maxSingleFileBytes: Int64 = 128 * 1024 * 1024

    private static let logger = Logger(subsystem: "com.rechord.app", category: "StreamAudioCache")

    private struct InFlightDownload {
        let id: UUID
        let isLossless: Bool
        let task: Task<URL?, Never>
    }

    private let directory: URL
    private let indexURL: URL
    private let customSession: URLSession?
    private let transferDelegate: StreamCacheTransferDelegate?
    private let syncsSharedStatus: Bool
    private var maxBytes: Int64
    private var entries: [String: StreamAudioCacheEntry] = [:]
    private var inFlightDownloads: [String: InFlightDownload] = [:]
    private var hasLoadedIndex = false
    private var publishGeneration: UInt64 = 0

    public init(
        directory: URL? = nil,
        maxBytes: Int64 = 512 * 1024 * 1024,
        session: URLSession? = nil,
        syncsSharedStatus: Bool = false
    ) {
        let dir = directory ?? Self.defaultDirectory()
        self.directory = dir
        self.indexURL = dir.appendingPathComponent("stream-cache-index.json")
        self.maxBytes = max(1, maxBytes)
        self.syncsSharedStatus = syncsSharedStatus
        if let session {
            self.customSession = session
            self.transferDelegate = nil
        } else {
            self.customSession = nil
            self.transferDelegate = StreamCacheTransferDelegate()
        }
    }

    deinit {
        transferDelegate?.invalidate()
    }

    public static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("ReChordStreamAudio", isDirectory: true)
    }

    /// Deterministic SHA-256 keyed filename (zero path-traversal surface).
    public static func safeFileName(for videoId: String, mimeType: String, codecName: String) -> String {
        let digest = SHA256.hash(data: Data(videoId.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        let ext = preferredExtension(mimeType: mimeType, codecName: codecName)
        return "\(hex).\(ext)"
    }

    public static func preferredExtension(mimeType: String, codecName: String) -> String {
        let mime = mimeType.lowercased()
        let codec = codecName.lowercased()
        if mime.contains("webm") || codec == "opus" { return "webm" }
        if mime.contains("flac") || codec == "flac" { return "flac" }
        if mime.contains("alac") || codec == "alac" { return "m4a" }
        if mime.contains("mp4") || mime.contains("aac") || codec == "aac" { return "m4a" }
        if mime.contains("mpeg") || codec == "mp3" { return "mp3" }
        if mime.contains("wav") || codec == "wav" { return "wav" }
        if mime.contains("ogg") || codec == "vorbis" { return "ogg" }
        return "m4a"
    }

    /// Updates the LRU byte ceiling and immediately evicts oldest entries if over budget.
    public func updateMaxBytes(_ newMaxBytes: Int64) {
        ensureLoaded()
        maxBytes = max(1, newMaxBytes)
        evictIfNeeded()
        persistIndex()
    }

    /// Updates the LRU byte ceiling from megabytes (matching `AppSettings.maxStreamAudioCacheMb`).
    public func updateMaxMegabytes(_ megabytes: Int) {
        let clamped = Int64(AppSettings.clampStreamAudioCacheMb(megabytes))
        updateMaxBytes(clamped * 1024 * 1024)
    }

    /// Returns the cached entry and local file URL for `videoId` if present and intact, updating LRU timestamp.
    public func cachedEntry(for videoId: String) -> (entry: StreamAudioCacheEntry, fileURL: URL)? {
        ensureLoaded()
        guard var entry = entries[videoId] else { return nil }
        let fileURL = directory.appendingPathComponent(entry.fileName)
        let fm = FileManager.default
        guard fm.fileExists(atPath: fileURL.path),
              let attrs = try? fm.attributesOfItem(atPath: fileURL.path),
              let size = (attrs[.size] as? NSNumber)?.int64Value,
              size > 0 else {
            entries.removeValue(forKey: videoId)
            persistIndex()
            return nil
        }
        entry.lastAccessedAt = Date()
        entries[videoId] = entry
        persistIndex()
        return (entry, fileURL)
    }

    /// Atomically stores stream bytes into the cache, replacing any lower-quality cached version for `videoId`
    /// and enforcing LRU eviction.
    @discardableResult
    public func storeStreamData(
        _ data: Data,
        videoId: String,
        mimeType: String,
        codecName: String,
        bitrateKbps: Int,
        sampleRateHz: Int? = nil,
        bitDepth: Int? = nil,
        sourceKind: TrackSourceKind = .youtube,
        sourceName: String? = nil,
        isLossless: Bool = false
    ) -> URL? {
        ensureLoaded()
        let byteSize = Int64(data.count)
        guard !videoId.isEmpty, byteSize > 0, byteSize <= Self.maxSingleFileBytes else {
            return nil
        }
        // Never overwrite a cached lossless entry with a lossy stream for the same track.
        if let existing = entries[videoId], existing.isLossless && !isLossless {
            return directory.appendingPathComponent(existing.fileName)
        }
        let partURL = directory.appendingPathComponent(".\(UUID().uuidString).part")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: partURL, options: .atomic)
            return commitStagedPartFile(
                partURL: partURL,
                byteSize: byteSize,
                videoId: videoId,
                mimeType: mimeType,
                codecName: codecName,
                bitrateKbps: bitrateKbps,
                sampleRateHz: sampleRateHz,
                bitDepth: bitDepth,
                sourceKind: sourceKind,
                sourceName: sourceName,
                isLossless: isLossless
            )
        } catch {
            try? FileManager.default.removeItem(at: partURL)
            Self.logger.error("Failed to stage stream cache data: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// Atomically commits a downloaded temporary file into the cache and enforces LRU eviction.
    @discardableResult
    public func storeStreamFile(
        from tempFileURL: URL,
        videoId: String,
        mimeType: String,
        codecName: String,
        bitrateKbps: Int,
        sampleRateHz: Int? = nil,
        bitDepth: Int? = nil,
        sourceKind: TrackSourceKind = .youtube,
        sourceName: String? = nil,
        isLossless: Bool = false
    ) -> URL? {
        ensureLoaded()
        let fm = FileManager.default
        guard !videoId.isEmpty,
              let attrs = try? fm.attributesOfItem(atPath: tempFileURL.path),
              let byteSize = (attrs[.size] as? NSNumber)?.int64Value,
              byteSize > 0,
              byteSize <= Self.maxSingleFileBytes else {
            return nil
        }
        if let existing = entries[videoId], existing.isLossless && !isLossless {
            return directory.appendingPathComponent(existing.fileName)
        }
        let partURL = directory.appendingPathComponent(".\(UUID().uuidString).part")
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            try fm.copyItem(at: tempFileURL, to: partURL)
            return commitStagedPartFile(
                partURL: partURL,
                byteSize: byteSize,
                videoId: videoId,
                mimeType: mimeType,
                codecName: codecName,
                bitrateKbps: bitrateKbps,
                sampleRateHz: sampleRateHz,
                bitDepth: bitDepth,
                sourceKind: sourceKind,
                sourceName: sourceName,
                isLossless: isLossless
            )
        } catch {
            try? fm.removeItem(at: partURL)
            Self.logger.error("Failed to stage stream cache file: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// Singleflight bounded background fetch + cache for direct progressive HTTP streams
    /// (skips HLS `.m3u8`, local files, truncated transfers, and responses exceeding `maxSingleFileBytes`).
    @discardableResult
    public func cacheRemoteStreamIfEligible(
        source: RemoteAudioSource,
        videoId: String
    ) async -> URL? {
        ensureLoaded()
        guard !videoId.isEmpty,
              !source.url.isFileURL,
              let scheme = source.url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else {
            return nil
        }
        let effectiveMime = source.mimeType ?? ""
        let lowerMime = effectiveMime.lowercased()
        if lowerMime.contains("mpegurl") || source.url.pathExtension.lowercased() == "m3u8" {
            return nil
        }
        if let existing = entries[videoId] {
            let existingURL = directory.appendingPathComponent(existing.fileName)
            if FileManager.default.fileExists(atPath: existingURL.path),
               existing.isLossless || !source.isLossless {
                return existingURL
            }
        }
        if let existingInFlight = inFlightDownloads[videoId] {
            if source.isLossless && !existingInFlight.isLossless {
                existingInFlight.task.cancel()
                inFlightDownloads.removeValue(forKey: videoId)
            } else {
                return await existingInFlight.task.value
            }
        }

        let customSessionRef = customSession
        let transferDelegateRef = transferDelegate
        let dirRef = directory
        let tokenId = UUID()
        let task = Task<URL?, Never> { [weak self] in
            defer {
                Task { [weak self] in
                    await self?.clearInFlight(videoId: videoId, tokenId: tokenId)
                }
            }
            var request = URLRequest(url: source.url)
            request.setValue(ReChordVersion.userAgent, forHTTPHeaderField: "User-Agent")
            for (k, v) in source.headers {
                request.setValue(v, forHTTPHeaderField: k)
            }
            let partURL = dirRef.appendingPathComponent(".\(UUID().uuidString).part")
            let downloaded: (URL, Int64)?
            if let transferDelegateRef {
                downloaded = await transferDelegateRef.downloadBounded(
                    request: request,
                    to: partURL,
                    maxBytes: Self.maxSingleFileBytes
                )
            } else if let customSessionRef {
                downloaded = await Self.downloadWithCustomSession(
                    request: request,
                    session: customSessionRef,
                    to: partURL,
                    maxBytes: Self.maxSingleFileBytes
                )
            } else {
                downloaded = nil
            }
            guard let (stagedURL, byteSize) = downloaded, !Task.isCancelled, let self else {
                try? FileManager.default.removeItem(at: partURL)
                return nil
            }
            return await self.commitDownloadedPart(
                partURL: stagedURL,
                byteSize: byteSize,
                videoId: videoId,
                mimeType: effectiveMime,
                codecName: source.codecName,
                bitrateKbps: source.bitrateKbps,
                sampleRateHz: source.sampleRateHz,
                bitDepth: source.bitDepth,
                sourceKind: source.sourceKind,
                sourceName: source.sourceName,
                isLossless: source.isLossless
            )
        }
        inFlightDownloads[videoId] = InFlightDownload(id: tokenId, isLossless: source.isLossless, task: task)
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private static func downloadWithCustomSession(
        request: URLRequest,
        session: URLSession,
        to partURL: URL,
        maxBytes: Int64
    ) async -> (URL, Int64)? {
        do {
            let (tempURL, response) = try await session.download(for: request)
            defer { try? FileManager.default.removeItem(at: tempURL) }
            guard !Task.isCancelled else { return nil }
            let expectedLength: Int64
            if let http = response as? HTTPURLResponse {
                guard (200...299).contains(http.statusCode) else { return nil }
                expectedLength = http.expectedContentLength
            } else {
                expectedLength = -1
            }
            let fm = FileManager.default
            guard let attrs = try? fm.attributesOfItem(atPath: tempURL.path),
                  let size = (attrs[.size] as? NSNumber)?.int64Value,
                  size > 0,
                  size <= maxBytes,
                  expectedLength <= 0 || size == expectedLength else {
                return nil
            }
            try fm.createDirectory(at: partURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: tempURL, to: partURL)
            return (partURL, size)
        } catch {
            try? FileManager.default.removeItem(at: partURL)
            return nil
        }
    }

    /// Removes a single cached track from disk and the index.
    public func remove(videoId: String) {
        ensureLoaded()
        inFlightDownloads[videoId]?.task.cancel()
        inFlightDownloads.removeValue(forKey: videoId)
        guard let removed = entries.removeValue(forKey: videoId) else { return }
        let fileURL = directory.appendingPathComponent(removed.fileName)
        try? FileManager.default.removeItem(at: fileURL)
        persistIndex()
    }

    /// Deletes all cached streamed audio files and resets the index.
    public func clearAll() {
        ensureLoaded()
        for entry in inFlightDownloads.values {
            entry.task.cancel()
        }
        inFlightDownloads.removeAll()
        let fm = FileManager.default
        for entry in entries.values {
            try? fm.removeItem(at: directory.appendingPathComponent(entry.fileName))
        }
        entries.removeAll()
        if let contents = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            for item in contents where item.lastPathComponent != indexURL.lastPathComponent {
                try? fm.removeItem(at: item)
            }
        }
        persistIndex()
    }

    /// Total disk usage in bytes across all cached audio files.
    public func diskUsageBytes() -> Int64 {
        ensureLoaded()
        var total: Int64 = 0
        for entry in entries.values {
            total += max(0, entry.byteSize)
        }
        return total
    }

    /// Number of currently cached tracks (used by tests and diagnostics).
    public func entryCount() -> Int {
        ensureLoaded()
        return entries.count
    }

    /// Snapshot of all currently cached video IDs without touching LRU timestamps.
    public func cachedVideoIdsSnapshot() -> Set<String> {
        ensureLoaded()
        return Set(entries.keys)
    }

    /// Loads the disk index if needed and publishes the current cached video IDs to `StreamAudioCacheStatus.shared`.
    public func refreshSharedStatus() {
        ensureLoaded()
        publishStatusIfShared()
    }

    // MARK: - Internal Helpers

    private func clearInFlight(videoId: String, tokenId: UUID) {
        if inFlightDownloads[videoId]?.id == tokenId {
            inFlightDownloads.removeValue(forKey: videoId)
        }
    }

    private func commitDownloadedPart(
        partURL: URL,
        byteSize: Int64,
        videoId: String,
        mimeType: String,
        codecName: String,
        bitrateKbps: Int,
        sampleRateHz: Int?,
        bitDepth: Int?,
        sourceKind: TrackSourceKind,
        sourceName: String?,
        isLossless: Bool
    ) -> URL? {
        ensureLoaded()
        if let existing = entries[videoId], existing.isLossless && !isLossless {
            try? FileManager.default.removeItem(at: partURL)
            return directory.appendingPathComponent(existing.fileName)
        }
        return commitStagedPartFile(
            partURL: partURL,
            byteSize: byteSize,
            videoId: videoId,
            mimeType: mimeType,
            codecName: codecName,
            bitrateKbps: bitrateKbps,
            sampleRateHz: sampleRateHz,
            bitDepth: bitDepth,
            sourceKind: sourceKind,
            sourceName: sourceName,
            isLossless: isLossless
        )
    }

    private func commitStagedPartFile(
        partURL: URL,
        byteSize: Int64,
        videoId: String,
        mimeType: String,
        codecName: String,
        bitrateKbps: Int,
        sampleRateHz: Int?,
        bitDepth: Int?,
        sourceKind: TrackSourceKind,
        sourceName: String?,
        isLossless: Bool
    ) -> URL? {
        let fm = FileManager.default
        let fileName = Self.safeFileName(for: videoId, mimeType: mimeType, codecName: codecName)
        let destURL = directory.appendingPathComponent(fileName)
        let oldFileName = entries[videoId]?.fileName

        do {
            if fm.fileExists(atPath: destURL.path) {
                _ = try fm.replaceItemAt(destURL, withItemAt: partURL)
            } else {
                try fm.moveItem(at: partURL, to: destURL)
            }
        } catch {
            try? fm.removeItem(at: partURL)
            Self.logger.error("Failed to commit stream cache file: \(error.localizedDescription, privacy: .public)")
            return nil
        }

        // Only delete the previous file under a different extension AFTER the new file commits cleanly.
        if let oldFileName, oldFileName != fileName {
            try? fm.removeItem(at: directory.appendingPathComponent(oldFileName))
        }

        entries[videoId] = StreamAudioCacheEntry(
            videoId: videoId,
            fileName: fileName,
            mimeType: mimeType,
            codecName: codecName,
            bitrateKbps: bitrateKbps,
            sampleRateHz: sampleRateHz,
            bitDepth: bitDepth,
            sourceKind: sourceKind,
            sourceName: sourceName,
            isLossless: isLossless,
            byteSize: byteSize,
            lastAccessedAt: Date()
        )
        evictIfNeeded(protectingVideoId: videoId)
        persistIndex()
        return destURL
    }

    private func evictIfNeeded(protectingVideoId: String? = nil) {
        var total = entries.values.reduce(Int64(0)) { $0 + max(0, $1.byteSize) }
        guard total > maxBytes else { return }
        let sortedByOldest = entries.values.sorted { lhs, rhs in
            if lhs.lastAccessedAt != rhs.lastAccessedAt {
                return lhs.lastAccessedAt < rhs.lastAccessedAt
            }
            return lhs.videoId < rhs.videoId
        }
        let fm = FileManager.default
        for candidate in sortedByOldest {
            guard total > maxBytes else { break }
            if candidate.videoId == protectingVideoId {
                continue
            }
            entries.removeValue(forKey: candidate.videoId)
            try? fm.removeItem(at: directory.appendingPathComponent(candidate.fileName))
            total -= max(0, candidate.byteSize)
        }
    }

    private func ensureLoaded() {
        guard !hasLoadedIndex else { return }
        hasLoadedIndex = true
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)

        // Purge any orphaned .part files left by interrupted writes.
        if let contents = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            for item in contents where item.pathExtension == "part" {
                try? fm.removeItem(at: item)
            }
        }

        guard let data = try? Data(contentsOf: indexURL),
              let decoded = try? JSONDecoder().decode([StreamAudioCacheEntry].self, from: data) else {
            entries = [:]
            return
        }

        var valid: [String: StreamAudioCacheEntry] = [:]
        for entry in decoded {
            let fileURL = directory.appendingPathComponent(entry.fileName)
            if fm.fileExists(atPath: fileURL.path) {
                valid[entry.videoId] = entry
            }
        }
        entries = valid
        if valid.count != decoded.count {
            persistIndex()
        } else {
            publishStatusIfShared()
        }
    }

    private func persistIndex() {
        publishStatusIfShared()
        let list = Array(entries.values)
        guard let data = try? JSONEncoder().encode(list) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }

    private func publishStatusIfShared() {
        guard syncsSharedStatus else { return }
        publishGeneration &+= 1
        let gen = publishGeneration
        let ids = Set(entries.keys)
        Task { @MainActor in
            StreamAudioCacheStatus.shared.sync(videoIds: ids, generation: gen)
        }
    }
}
