import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
#if canImport(UIKit)
import UIKit
#endif

/// Thread-safe wrapper around `NSCache<NSString, CGImage>` (`NSCache` is explicitly thread-safe in Foundation)
/// enabling zero-latency synchronous RAM hits on Frame 0 before any async actor hop.
private final class SendableImageRAMCache: @unchecked Sendable {
    let storage: NSCache<NSString, CGImage>

    init(maxBytes: Int, maxCount: Int) {
        let c = NSCache<NSString, CGImage>()
        c.totalCostLimit = maxBytes
        c.countLimit = maxCount
        self.storage = c
    }

    func object(forKey key: String) -> CGImage? {
        storage.object(forKey: key as NSString)
    }

    func setObject(_ image: CGImage, forKey key: String, cost: Int) {
        storage.setObject(image, forKey: key as NSString, cost: cost)
    }

    func removeObject(forKey key: String) {
        storage.removeObject(forKey: key as NSString)
    }

    func removeAllObjects() {
        storage.removeAllObjects()
    }
}

/// Strips auth headers (`X-Emby-Token`, `Authorization`) when an artwork request redirects across origins.
private final class ArtworkRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let fromURL = task.currentRequest?.url ?? task.originalRequest?.url,
              let toURL = request.url else {
            var sanitized = request
            sanitized.setValue(nil, forHTTPHeaderField: "X-Emby-Token")
            sanitized.setValue(nil, forHTTPHeaderField: "Authorization")
            completionHandler(sanitized)
            return
        }
        let fromScheme = fromURL.scheme?.lowercased()
        let toScheme = toURL.scheme?.lowercased()
        let fromHost = fromURL.host?.lowercased()
        let toHost = toURL.host?.lowercased()
        let fromPort = fromURL.port ?? (fromScheme == "https" ? 443 : 80)
        let toPort = toURL.port ?? (toScheme == "https" ? 443 : 80)
        if fromScheme != toScheme || fromHost != toHost || fromPort != toPort {
            var sanitized = request
            sanitized.setValue(nil, forHTTPHeaderField: "X-Emby-Token")
            sanitized.setValue(nil, forHTTPHeaderField: "Authorization")
            completionHandler(sanitized)
            return
        }
        completionHandler(request)
    }
}

private final class ArtworkHeaderProviderBox: @unchecked Sendable {
    private let lock = NSLock()
    private var provider: (@Sendable (URL) -> [String: String])?

    func set(_ next: (@Sendable (URL) -> [String: String])?) {
        lock.withLock { provider = next }
    }

    func headers(for url: URL) -> [String: String] {
        let fn = lock.withLock { provider }
        return fn?(url) ?? [:]
    }
}

private final class MissingLocalArtworkBox: @unchecked Sendable {
    private let lock = NSLock()
    private var paths: Set<String> = []
    private var order: [String] = []
    private let maxEntries: Int

    init(maxEntries: Int) {
        self.maxEntries = maxEntries
    }

    func contains(_ path: String) -> Bool {
        lock.withLock { paths.contains(path) }
    }

    var count: Int {
        lock.withLock { paths.count }
    }

    func record(_ path: String) {
        lock.withLock {
            guard !paths.contains(path) else { return }
            paths.insert(path)
            order.append(path)
            while order.count > maxEntries {
                let evicted = order.removeFirst()
                paths.remove(evicted)
            }
        }
    }

    func remove(_ path: String) {
        lock.withLock {
            if paths.remove(path) != nil {
                order.removeAll { $0 == path }
            }
        }
    }

    func removeAll() {
        lock.withLock {
            paths.removeAll()
            order.removeAll()
        }
    }
}

/// Bounded LRU memory + disk-backed cache of downsampled `CGImage` thumbnails for embedded local & remote covers.
public actor ArtworkCache {
    public typealias RequestHeadersProvider = @Sendable (URL) -> [String: String]
    public static let shared = ArtworkCache()

    private nonisolated let ramCache: SendableImageRAMCache
    private nonisolated let headerProviderBox = ArtworkHeaderProviderBox()
    private nonisolated let missingLocalBox = MissingLocalArtworkBox(maxEntries: ArtworkCache.maxMissingLocalEntries)
    private let redirectGuard: ArtworkRedirectGuard
    private let session: URLSession
    private var inFlight: [String: Task<CGImage?, Never>] = [:]
    private var tintCache: [String: ArtworkTintSample] = [:]
    private var tintOrder: [String] = []
    private var purgeGeneration: UInt64 = 0
    private static let maxTintEntries = 256
    private static let maxMissingLocalEntries = 1_024
    static let maxRemoteArtworkBytes = 16 * 1024 * 1024

    public init(maxBytes: Int = 64 * 1024 * 1024, maxCount: Int = 320, session: URLSession? = nil) {
        self.ramCache = SendableImageRAMCache(maxBytes: maxBytes, maxCount: maxCount)
        let guardDelegate = ArtworkRedirectGuard()
        self.redirectGuard = guardDelegate

        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.default
            let cacheDirectory = FileManager.default
                .urls(for: .cachesDirectory, in: .userDomainMask)
                .first?
                .appendingPathComponent("ReChordArtworkCache", isDirectory: true)
            config.urlCache = URLCache(
                memoryCapacity: 32 * 1024 * 1024,
                diskCapacity: 128 * 1024 * 1024,
                directory: cacheDirectory
            )
            config.requestCachePolicy = .returnCacheDataElseLoad
            config.timeoutIntervalForRequest = 15
            config.httpMaximumConnectionsPerHost = 6
            self.session = URLSession(configuration: config, delegate: guardDelegate, delegateQueue: nil)
        }
    }

    /// Registers an optional per-URL auth header provider (e.g. origin-pinned Jellyfin `X-Emby-Token`).
    public nonisolated func setRequestHeadersProvider(_ provider: RequestHeadersProvider?) {
        headerProviderBox.set(provider)
    }

    /// Quantizes arbitrary view point sizes into 3 stable pixel buckets (`256`, `512`, `1024`) so
    /// Portrait ↔ Landscape resizes reuse the same decoded bitmap with zero cache-key churn.
    public static func cacheBucketPixels(for requestedPixels: Int) -> Int {
        let clamped = max(32, requestedPixels)
        if clamped <= 256 { return 256 }
        if clamped <= 512 { return 512 }
        return 1024
    }

    public static func fileCacheKey(for audioURL: URL, maxPixelSize: Int) -> String {
        "file:\(audioURL.standardizedFileURL.path)#\(max(32, maxPixelSize))"
    }

    public static func remoteCacheKey(for remoteURL: URL, maxPixelSize: Int) -> String {
        let boundedSize = max(32, maxPixelSize)
        let effectiveURL = Self.normalizedRemoteURL(remoteURL, targetPixels: boundedSize)
        return "url:\(effectiveURL.absoluteString)#\(boundedSize)"
    }

    /// Lock-free synchronous RAM cache lookup safe to call from `@MainActor` during SwiftUI `body`
    /// evaluation so cached covers appear on Frame 0 with zero placeholder flash.
    /// Falls back to a larger already-resident bucket (`512` / `1024`) when available, and optionally
    /// falls back to a smaller already-resident bucket (`512` / `256`, e.g. MiniPlayer cover) when
    /// `allowSmallerFallback` is `true` so dock transitions paint instantly while `1024px` decodes.
    public nonisolated func cachedThumbnailSync(
        forAudioURL audioURL: URL?,
        remoteURL: URL?,
        maxPixelSize: Int = 256,
        allowSmallerFallback: Bool = false
    ) -> CGImage? {
        let bounded = max(32, maxPixelSize)
        var candidateSizes = [bounded]
        if bounded < 512 { candidateSizes.append(512) }
        if bounded < 1024 { candidateSizes.append(1024) }
        if allowSmallerFallback {
            if bounded > 512 { candidateSizes.append(512) }
            if bounded > 256 { candidateSizes.append(256) }
        }

        if let audioURL {
            for px in candidateSizes {
                let key = Self.fileCacheKey(for: audioURL, maxPixelSize: px)
                if let hit = ramCache.object(forKey: key) {
                    return hit
                }
            }
        }
        if let remoteURL {
            for px in candidateSizes {
                let key = Self.remoteCacheKey(for: remoteURL, maxPixelSize: px)
                if let hit = ramCache.object(forKey: key) {
                    return hit
                }
            }
        }
        return nil
    }

    /// Warms adjacent queue track artwork into RAM off the main thread so disc swaps have zero decode delay.
    public func prefetch(
        forAudioURL audioURL: URL?,
        remoteURL: URL?,
        maxPixelSize: Int = 1024
    ) async {
        guard audioURL != nil || remoteURL != nil else { return }
        if cachedThumbnailSync(forAudioURL: audioURL, remoteURL: remoteURL, maxPixelSize: maxPixelSize) != nil {
            return
        }
        _ = await thumbnail(forAudioURL: audioURL, remoteURL: remoteURL, maxPixelSize: maxPixelSize)
    }

    public func purgeAll() {
        purgeGeneration &+= 1
        for (_, task) in inFlight {
            task.cancel()
        }
        inFlight.removeAll()
        ramCache.removeAllObjects()
        tintCache.removeAll()
        tintOrder.removeAll()
        missingLocalBox.removeAll()
        session.configuration.urlCache?.removeAllCachedResponses()
    }

    /// Updates the disk cache budget in megabytes (wired to `AppSettings.maxArtworkCacheMb`).
    public func updateDiskCacheLimit(megabytes: Int) {
        let clampedMb = max(32, min(2048, megabytes))
        session.configuration.urlCache?.diskCapacity = clampedMb * 1024 * 1024
    }

    /// Invalidates all cached thumbnail buckets and extracted tint samples for a local audio file.
    public func invalidate(forAudioURL url: URL) {
        purgeGeneration &+= 1
        let pathPrefix = url.standardizedFileURL.path
        let fileKeyPrefix = "file:\(pathPrefix)#"
        for px in [32, 64, 128, 256, 512, 1024] {
            let key = Self.fileCacheKey(for: url, maxPixelSize: px)
            ramCache.removeObject(forKey: key)
        }
        for key in Array(inFlight.keys) where key.hasPrefix(fileKeyPrefix) {
            inFlight[key]?.cancel()
            inFlight[key] = nil
            ramCache.removeObject(forKey: key)
        }
        tintCache = tintCache.filter { !$0.key.contains(pathPrefix) }
        tintOrder.removeAll { $0.contains(pathPrefix) }
        missingLocalBox.remove(pathPrefix)
    }

    /// Invalidates all negative-cached local no-art entries (e.g. after a local library rescan).
    public nonisolated func clearMissingLocalCache() {
        missingLocalBox.removeAll()
    }

    public nonisolated func isKnownMissingLocalArtwork(for audioURL: URL) -> Bool {
        missingLocalBox.contains(audioURL.standardizedFileURL.path)
    }

    public nonisolated var missingLocalArtworkCount: Int {
        missingLocalBox.count
    }

    private func recordMissingLocalArtwork(path: String) {
        missingLocalBox.record(path)
    }

    /// Invalidates all cached thumbnail buckets for a remote artwork URL.
    public func invalidate(forRemoteURL url: URL) {
        purgeGeneration &+= 1
        let buckets = [32, 64, 128, 256, 512, 1024]
        var prefixes = Set<String>(["url:\(url.absoluteString)#"])
        for px in buckets {
            let key = Self.remoteCacheKey(for: url, maxPixelSize: px)
            ramCache.removeObject(forKey: key)
            let normalized = Self.normalizedRemoteURL(url, targetPixels: px)
            prefixes.insert("url:\(normalized.absoluteString)#")
        }
        for key in Array(inFlight.keys) where prefixes.contains(where: { key.hasPrefix($0) }) {
            inFlight[key]?.cancel()
            inFlight[key] = nil
            ramCache.removeObject(forKey: key)
        }
    }

    public func diskUsageBytes() -> Int64 {
        Int64(session.configuration.urlCache?.currentDiskUsage ?? 0)
    }

    /// Loads artwork from a local audio file first, falling back to a remote thumbnail URL.
    public func thumbnail(
        forAudioURL audioURL: URL?,
        remoteURL: URL?,
        maxPixelSize: Int = 256
    ) async -> CGImage? {
        if let audioURL, let localImage = await thumbnail(forAudioURL: audioURL, maxPixelSize: maxPixelSize) {
            return localImage
        }
        if let remoteURL {
            return await thumbnail(forRemoteURL: remoteURL, maxPixelSize: maxPixelSize)
        }
        return nil
    }

    /// Loads and downsamples embedded artwork from a local audio file off the main thread.
    /// Singleflight deduplication ensures N list cells for the same album trigger only 1 decode.
    public func thumbnail(forAudioURL url: URL, maxPixelSize: Int = 256) async -> CGImage? {
        let boundedSize = max(32, maxPixelSize)
        let standardizedPath = url.standardizedFileURL.path
        let key = Self.fileCacheKey(for: url, maxPixelSize: boundedSize)
        if let hit = ramCache.object(forKey: key) {
            return hit
        }
        if missingLocalBox.contains(standardizedPath) {
            return nil
        }
        if let existing = inFlight[key] {
            return await existing.value
        }

        let generation = purgeGeneration
        enum LocalExtractOutcome: Sendable {
            case found(CGImage)
            case confirmedNoArtwork
            case transientFailure
        }
        let task = Task.detached(priority: .utility) { () -> LocalExtractOutcome in
            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped { url.stopAccessingSecurityScopedResource() }
            }
            let extLower = url.pathExtension.lowercased()
            if extLower == "webm" {
                if let mkvArt = AudioTagEditor.extractMatroskaArtwork(from: url),
                   mkvArt.count <= Self.maxRemoteArtworkBytes,
                   let image = Self.downsample(data: mkvArt, maxPixelSize: boundedSize) {
                    return .found(image)
                }
            } else if extLower == "ogg" || extLower == "oga" || extLower == "opus" {
                if let oggData = try? Data(contentsOf: url, options: [.mappedIfSafe]),
                   let oggArt = AudioTagEditor.extractOggArtwork(oggData),
                   oggArt.count <= Self.maxRemoteArtworkBytes,
                   let image = Self.downsample(data: oggArt, maxPixelSize: boundedSize) {
                    return .found(image)
                }
            }
            let asset = AVURLAsset(url: url)
            let metadata: [AVMetadataItem]
            do {
                metadata = try await asset.load(.commonMetadata)
            } catch {
                return Self.isTransientLocalLoadError(error, filePath: standardizedPath)
                    ? .transientFailure
                    : .confirmedNoArtwork
            }
            let artworkItems = metadata.filter { $0.commonKey == .commonKeyArtwork }
            if artworkItems.isEmpty {
                return .confirmedNoArtwork
            }
            var hadTransientLoadError = false
            for item in artworkItems {
                if Task.isCancelled { return .transientFailure }
                do {
                    if let data = try await item.load(.dataValue),
                       data.count <= Self.maxRemoteArtworkBytes,
                       let image = Self.downsample(data: data, maxPixelSize: boundedSize) {
                        return .found(image)
                    }
                } catch {
                    if Self.isTransientLocalLoadError(error, filePath: standardizedPath) {
                        hadTransientLoadError = true
                    }
                }
            }
            return hadTransientLoadError ? .transientFailure : .confirmedNoArtwork
        }

        let imageTask = Task.detached(priority: .utility) { () -> CGImage? in
            let outcome = await withTaskCancellationHandler {
                await task.value
            } onCancel: {
                task.cancel()
            }
            switch outcome {
            case .found(let image): return image
            case .confirmedNoArtwork, .transientFailure: return nil
            }
        }

        inFlight[key] = imageTask
        defer {
            if inFlight[key] == imageTask {
                inFlight[key] = nil
            }
        }
        let outcome = await task.value
        let result: CGImage? = {
            if case .found(let image) = outcome { return image }
            return nil
        }()

        if purgeGeneration == generation {
            switch outcome {
            case .found(let image):
                missingLocalBox.remove(standardizedPath)
                store(image, forKey: key)
            case .confirmedNoArtwork:
                if !Task.isCancelled && FileManager.default.fileExists(atPath: standardizedPath) {
                    recordMissingLocalArtwork(path: standardizedPath)
                }
            case .transientFailure:
                break
            }
        }
        return result
    }

    /// Distinguishes transient local-file load failures (cancellation, missing/evicted/unreadable
    /// file, permission denied, iCloud/POSIX I/O error, media services reset) from permanent
    /// container-format limitations (e.g. `.dsf`/`.opus`/`.ogg` or files without AVFoundation tags).
    private static func isTransientLocalLoadError(_ error: Error, filePath: String) -> Bool {
        if Task.isCancelled || error is CancellationError {
            return true
        }
        guard FileManager.default.isReadableFile(atPath: filePath) else {
            return true
        }
        var current: NSError? = error as NSError
        var depth = 0
        while let nsErr = current, depth < 4 {
            if nsErr.domain == NSURLErrorDomain {
                return true
            }
            if nsErr.domain == NSCocoaErrorDomain {
                switch nsErr.code {
                case NSFileNoSuchFileError,
                     NSFileReadNoSuchFileError,
                     NSFileReadNoPermissionError,
                     NSUserCancelledError,
                     NSUbiquitousFileUnavailableError,
                     NSUbiquitousFileNotUploadedDueToQuotaError,
                     NSUbiquitousFileUbiquityServerNotAvailable:
                    return true
                default:
                    break
                }
            }
            if nsErr.domain == NSPOSIXErrorDomain,
               let posix = POSIXErrorCode(rawValue: Int32(nsErr.code)) {
                switch posix {
                case .EACCES, .EPERM, .ENOENT, .EBUSY, .EAGAIN, .ETIMEDOUT, .EINTR, .EIO:
                    return true
                default:
                    break
                }
            }
            #if os(iOS)
            if nsErr.domain == AVFoundationErrorDomain,
               let avCode = AVError.Code(rawValue: nsErr.code) {
                switch avCode {
                case .mediaServicesWereReset, .operationInterrupted:
                    return true
                default:
                    break
                }
            }
            #endif
            current = nsErr.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        return false
    }

    /// Fetches, downsamples, and caches remote artwork (or local `file://` image sidecars) with singleflight.
    public func thumbnail(forRemoteURL url: URL, maxPixelSize: Int = 256) async -> CGImage? {
        let boundedSize = max(32, maxPixelSize)
        let effectiveURL = url.isFileURL ? url : Self.normalizedRemoteURL(url, targetPixels: boundedSize)
        let key = Self.remoteCacheKey(for: url, maxPixelSize: boundedSize)
        if let hit = ramCache.object(forKey: key) {
            return hit
        }
        if let existing = inFlight[key] {
            return await existing.value
        }

        let generation = purgeGeneration
        if url.isFileURL {
            let fileTask = Task.detached(priority: .utility) { () -> CGImage? in
                guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]),
                      data.count <= Self.maxRemoteArtworkBytes else {
                    return nil
                }
                return Self.downsample(data: data, maxPixelSize: boundedSize)
            }
            inFlight[key] = fileTask
            defer {
                if inFlight[key] == fileTask {
                    inFlight[key] = nil
                }
            }
            let result = await fileTask.value
            if let result, purgeGeneration == generation {
                store(result, forKey: key)
            }
            return result
        }

        let urlSession = self.session
        let headerBox = self.headerProviderBox
        let task = Task.detached(priority: .utility) { () -> CGImage? in
            var request = URLRequest(url: effectiveURL)
            request.cachePolicy = .returnCacheDataElseLoad
            request.setValue(
                "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148",
                forHTTPHeaderField: "User-Agent"
            )
            for (headerKey, headerValue) in headerBox.headers(for: effectiveURL) {
                request.setValue(headerValue, forHTTPHeaderField: headerKey)
            }
            do {
                let (data, response) = try await Self.fetchBoundedImageData(session: urlSession, request: request)
                let primaryOK = (response as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? true
                if primaryOK, let data, let decoded = Self.downsample(data: data, maxPixelSize: boundedSize) {
                    return decoded
                }
                if !primaryOK && effectiveURL == url {
                    return nil
                }
                // Fallback to original URL if resized googleusercontent variant failed
                if effectiveURL != url {
                    var fallbackReq = URLRequest(url: url)
                    fallbackReq.cachePolicy = .returnCacheDataElseLoad
                    for (headerKey, headerValue) in headerBox.headers(for: url) {
                        fallbackReq.setValue(headerValue, forHTTPHeaderField: headerKey)
                    }
                    let (fallbackData, fallbackResp) = try await Self.fetchBoundedImageData(session: urlSession, request: fallbackReq)
                    if let http = fallbackResp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                        return nil
                    }
                    if let fallbackData {
                        return Self.downsample(data: fallbackData, maxPixelSize: boundedSize)
                    }
                }
                return nil
            } catch {
                return nil
            }
        }

        inFlight[key] = task
        defer {
            if inFlight[key] == task {
                inFlight[key] = nil
            }
        }
        let result = await task.value

        if let result, purgeGeneration == generation {
            store(result, forKey: key)
        }
        return result
    }

    /// Returns a cached or freshly extracted color sample for a track's artwork.
    public func tintSample(forKey key: String, image: CGImage) -> ArtworkTintSample {
        if let cached = tintCache[key] {
            if let idx = tintOrder.firstIndex(of: key) {
                tintOrder.remove(at: idx)
            }
            tintOrder.append(key)
            return cached
        }
        let sample = Self.extractTintSample(from: image)
        tintCache[key] = sample
        tintOrder.append(key)
        while tintOrder.count > Self.maxTintEntries {
            let evicted = tintOrder.removeFirst()
            tintCache.removeValue(forKey: evicted)
        }
        return sample
    }

    /// Current tint cache count (used by unit tests to verify bounded LRU eviction).
    public var tintCacheCount: Int {
        tintCache.count
    }

    private func store(_ image: CGImage, forKey key: String) {
        let cost = image.bytesPerRow * image.height
        ramCache.setObject(image, forKey: key, cost: cost)
    }
}
