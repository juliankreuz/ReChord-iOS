// ReChordNetwork — Animated cover art / Canvas repository (Android CanvasRepository parity).
// Chain: Apple Music editorialVideo (square + tall portrait) -> Tidal videoCover -> Community manifest.
// Features bounded LRU cache with `withAlbum` reusability, in-flight deduplication, negative-hit TTL
// (never caching offline errors), cellular gating, bounded disk cache for progressive MP4 clips,
// and memory-warning cache trimming.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import CryptoKit
import Foundation
import OSLog
import ReChordCore
#if canImport(UIKit)
import UIKit
#endif

let canvasRepoLogger = Logger(subsystem: "com.rechord.ios", category: "CanvasRepository")

/// Fetches, scores, and caches animated cover art (`CanvasArtwork`) for tracks.
public actor CanvasRepository {
    public static let shared = CanvasRepository()

    static let userAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
    static let appleWebPlayerURL = "https://music.apple.com/us/browse"
    static let appleAmpBase = "https://amp-api.music.apple.com/v1/catalog"
    static let tidalSearchURL = "https://api.tidal.com/v1/search"
    static let tidalEmbedToken = "vNVdglQOjFJJGG2U"
    static let communityManifestURL = "https://vivimusicanvas.mkmdevilmi.workers.dev/canvas.json"

    static let minAppleScore = 12
    static let maxCacheEntries = 200
    static let maxCommunityEntries = 5_000
    static let maxJsonResponseBytes = 2 * 1024 * 1024
    static let maxHtmlResponseBytes = 8 * 1024 * 1024
    static let maxScriptResponseBytes = 10 * 1024 * 1024
    static let maxMediaFileBytes = 15 * 1024 * 1024
    static let maxDiskCacheBytes: Int64 = 40 * 1024 * 1024
    static let trimDiskCacheBytes: Int64 = 10 * 1024 * 1024
    static let positiveTTLSeconds: TimeInterval = 6 * 60 * 60
    static let negativeTTLSeconds: TimeInterval = 30 * 60
    static let tokenRetryBackoffSeconds: TimeInterval = 10 * 60
    static let tokenTransientBackoffSeconds: TimeInterval = 60
    static let communityTTLSeconds: TimeInterval = 30 * 60

    static let appleScriptPathRegex = try? NSRegularExpression(pattern: #"/assets/index(?:-legacy)?[~-][A-Za-z0-9_-]+\.js"#, options: [])
    static let jwtPatternRegex = try? NSRegularExpression(pattern: #"ey[A-Za-z0-9_-]+\.ey[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+"#, options: [])

    static let editionWords = [
        "deluxe", "expanded", "remastered", "remix", "version", "edit", "mix", "bonus",
    ]

    public enum CachedMediaResult: Sendable, Equatable {
        case cached(URL)
        case failed
    }

    struct CacheEntry {
        let artwork: CanvasArtwork?
        let withAlbum: Bool
        let expiresAt: Date

        /// Reuses a cached hit only if it still satisfies newly supplied album metadata;
        /// misses reached without an album name remain provisional for album backfill.
        func isReusable(wantTitle: String, wantArtist: String, wantAlbum: String?) -> Bool {
            let hasAlbum = !(wantAlbum?.isEmpty ?? true)
            if let artwork {
                if hasAlbum && !self.withAlbum {
                    return artwork.matches(wantTitle: wantTitle, wantArtist: wantArtist, wantAlbum: wantAlbum)
                }
                return true
            }
            return self.withAlbum || !hasAlbum
        }
    }

    internal struct CommunityEntry: Sendable, Equatable {
        let song: String
        let artist: String
        let album: String
        let normalizedSong: String
        let normalizedArtist: String
        let normalizedAlbum: String
        let url: URL
    }

    struct InFlightFetch {
        let id: UUID
        let task: Task<CanvasArtwork?, Never>
        var waiters: Set<UUID>
    }

    struct InFlightMediaDownload {
        let id: UUID
        let task: Task<CachedMediaResult, Never>
        var waiters: Set<UUID>
    }

    let session: URLSession
    let diskCacheDirectory: URL
    var cache: [String: CacheEntry] = [:]
    var cacheOrder: [String] = []
    var inFlight: [String: InFlightFetch] = [:]
    var inFlightMediaDownloads: [URL: InFlightMediaDownload] = [:]

    // Apple Music web-player JWT state
    var cachedAppleToken: String?
    var appleTokenExpiresAt: Date = .distantPast
    var appleTokenRetryAfter: Date = .distantPast
    var rejectedAppleTokens: Set<String> = []
    var inFlightAppleTokenTask: Task<String?, Never>?

    // Community manifest cache
    var communityEntries: [CommunityEntry] = []
    var communityFetchedAt: Date = .distantPast
    var inFlightCommunityTask: Task<(entries: [CommunityEntry], networkSucceeded: Bool), Never>?

    public init(session: URLSession? = nil, diskCacheDirectory: URL? = nil) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 15
            config.timeoutIntervalForResource = 25
            config.httpShouldSetCookies = false
            config.httpCookieStorage = nil
            config.urlCache = nil
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            self.session = URLSession(configuration: config)
        }
        if let diskCacheDirectory {
            self.diskCacheDirectory = diskCacheDirectory
        } else {
            let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.diskCacheDirectory = base.appendingPathComponent("ReChordCanvas", isDirectory: true)
        }
    }

    /// Trims cached canvas results under memory pressure (never drops active playback files).
    public func trimMemory() {
        cache.removeAll(keepingCapacity: false)
        cacheOrder.removeAll(keepingCapacity: false)
        communityEntries.removeAll(keepingCapacity: false)
        communityFetchedAt = .distantPast
        pruneDiskCache(maxBytes: Self.trimDiskCacheBytes, minAgeSeconds: 300)
    }

    /// Returns a cached result immediately if fresh and reusable for `song`'s current album knowledge.
    public func cachedArtwork(for song: Song) -> (hit: Bool, artwork: CanvasArtwork?) {
        let cleanTitle = CanvasArtwork.cleanTitleForLookup(song.title)
        let cleanArtist = CanvasArtwork.cleanArtistForLookup(song.artist)
        let trimmedAlbum = song.albumName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let album = (trimmedAlbum?.isEmpty == false) ? trimmedAlbum : nil
        let key = Self.cacheKey(songId: song.videoId, title: cleanTitle, artist: cleanArtist)
        guard let entry = cache[key] else { return (false, nil) }
        if Date() >= entry.expiresAt {
            cache.removeValue(forKey: key)
            cacheOrder.removeAll { $0 == key }
            return (false, nil)
        }
        guard entry.isReusable(wantTitle: cleanTitle, wantArtist: cleanArtist, wantAlbum: album) else {
            return (false, nil)
        }
        return (true, entry.artwork)
    }

    /// Fetches animated cover art for `song`, deduplicating concurrent callers and respecting cellular/offline gating.
    public func fetch(
        for song: Song,
        allowCellular: Bool,
        isCellularOrExpensive: Bool,
        isOffline: Bool = false
    ) async -> CanvasArtwork? {
        let cleanTitle = CanvasArtwork.cleanTitleForLookup(song.title)
        let cleanArtist = CanvasArtwork.cleanArtistForLookup(song.artist)
        guard !cleanTitle.isEmpty,
              !cleanArtist.isEmpty,
              cleanArtist.caseInsensitiveCompare("Unknown Artist") != .orderedSame else {
            return nil
        }

        // Gate network/cellular policy BEFORE checking the URL cache because cached entries hold
        // remote video stream URLs (not offline video bytes) that AVPlayer would stream immediately.
        if isOffline || (isCellularOrExpensive && !allowCellular) || Task.isCancelled {
            return nil
        }

        let trimmedAlbum = song.albumName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let album = (trimmedAlbum?.isEmpty == false) ? trimmedAlbum : nil
        let hasAlbum = album != nil

        let key = Self.cacheKey(songId: song.videoId, title: cleanTitle, artist: cleanArtist)
        if let entry = cache[key] {
            if Date() < entry.expiresAt {
                if entry.isReusable(wantTitle: cleanTitle, wantArtist: cleanArtist, wantAlbum: album) {
                    touchLRU(key)
                    return entry.artwork
                }
            } else {
                cache.removeValue(forKey: key)
                cacheOrder.removeAll { $0 == key }
            }
        }

        // Separate in-flight key when album is present so late album backfill doesn't coalesce onto a blind miss.
        let flightKey = hasAlbum ? "\(key)|album=\(Self.normalizeForMatch(album ?? ""))" : "\(key)|noalbum"
        let waiterId = UUID()
        let entryId: UUID
        let task: Task<CanvasArtwork?, Never>
        if var existing = inFlight[flightKey] {
            existing.waiters.insert(waiterId)
            inFlight[flightKey] = existing
            entryId = existing.id
            task = existing.task
        } else {
            let newId = UUID()
            let newTask = Task<CanvasArtwork?, Never> {
                defer { self.finishInFlight(forKey: flightKey, entryId: newId) }
                var anyNetworkSuccess = false

                let apple = await self.searchAppleMusic(title: cleanTitle, artist: cleanArtist, album: album)
                if apple.networkSucceeded { anyNetworkSuccess = true }
                if let art = apple.artwork, art.matches(wantTitle: cleanTitle, wantArtist: cleanArtist, wantAlbum: album) {
                    self.storeCacheEntry(art, forKey: key, withAlbum: hasAlbum, ttl: Self.positiveTTLSeconds)
                    return art
                }

                if !Task.isCancelled {
                    let tidal = await self.searchTidal(title: cleanTitle, artist: cleanArtist, album: album)
                    if tidal.networkSucceeded { anyNetworkSuccess = true }
                    if let art = tidal.artwork, art.matches(wantTitle: cleanTitle, wantArtist: cleanArtist, wantAlbum: album) {
                        self.storeCacheEntry(art, forKey: key, withAlbum: hasAlbum, ttl: Self.positiveTTLSeconds)
                        return art
                    }
                }

                if !Task.isCancelled {
                    let community = await self.searchCommunity(title: cleanTitle, artist: cleanArtist, album: album)
                    if community.networkSucceeded { anyNetworkSuccess = true }
                    if let art = community.artwork, art.matches(wantTitle: cleanTitle, wantArtist: cleanArtist, wantAlbum: album) {
                        self.storeCacheEntry(art, forKey: key, withAlbum: hasAlbum, ttl: Self.positiveTTLSeconds)
                        return art
                    }
                }

                // Only store a negative-hit entry when at least one upstream responded cleanly
                // (never cache offline/timeout errors so regaining connectivity immediately works).
                // Preserve any existing positive entry that still matches this lookup; replace
                // stale/non-reusable `withAlbum: false` entries when an album-scoped miss occurs.
                let existingReusablePositive: Bool = {
                    guard let existing = self.cache[key],
                          existing.artwork != nil,
                          Date() < existing.expiresAt else { return false }
                    return existing.isReusable(
                        wantTitle: cleanTitle,
                        wantArtist: cleanArtist,
                        wantAlbum: album
                    )
                }()
                if !Task.isCancelled && anyNetworkSuccess && !existingReusablePositive {
                    self.storeCacheEntry(nil, forKey: key, withAlbum: hasAlbum, ttl: Self.negativeTTLSeconds)
                }
                return nil
            }
            inFlight[flightKey] = InFlightFetch(id: newId, task: newTask, waiters: [waiterId])
            entryId = newId
            task = newTask
        }

        return await withTaskCancellationHandler {
            let result = await task.value
            releaseInFlightWaiter(forKey: flightKey, entryId: entryId, waiterId: waiterId)
            return Task.isCancelled ? nil : result
        } onCancel: {
            Task { await self.releaseInFlightWaiter(forKey: flightKey, entryId: entryId, waiterId: waiterId) }
        }
    }

    // MARK: - Bounded Disk Cache for Progressive MP4 Clips

    /// Returns whether `url` is an HLS playlist that `AVPlayer` streams natively without local file caching.
    public nonisolated static func isHLSStreamURL(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if ext == "m3u8" || ext == "m3u" { return true }
        return url.path.lowercased().contains(".m3u8")
    }

    /// Downloads and caches a progressive `.mp4` canvas clip locally so `AVPlayer` plays hosts without
    /// HTTP `206` byte-range support (e.g., Community Canvas Workers) and avoids re-downloading on every loop.
    public func cachedLocalMediaURL(
        for remoteURL: URL,
        allowCellular: Bool = true,
        isCellularOrExpensive: Bool = false,
        isOffline: Bool = false
    ) async -> CachedMediaResult {
        guard !Self.isHLSStreamURL(remoteURL), Self.isSafeCanvasMediaURL(remoteURL) else {
            return .failed
        }

        let destination = diskCacheFileURL(for: remoteURL)
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path),
           let attrs = try? fm.attributesOfItem(atPath: destination.path),
           let size = attrs[.size] as? NSNumber,
           size.intValue > 0 {
            try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: destination.path)
            return .cached(destination)
        }

        if isOffline || (isCellularOrExpensive && !allowCellular) || Task.isCancelled {
            return .failed
        }

        let waiterId = UUID()
        let entryId: UUID
        let task: Task<CachedMediaResult, Never>
        if var existing = inFlightMediaDownloads[remoteURL] {
            existing.waiters.insert(waiterId)
            inFlightMediaDownloads[remoteURL] = existing
            entryId = existing.id
            task = existing.task
        } else {
            let newId = UUID()
            let session = self.session
            let cacheDir = self.diskCacheDirectory
            let newTask = Task<CachedMediaResult, Never> {
                defer { self.finishInFlightMedia(forURL: remoteURL, entryId: newId) }
                var req = URLRequest(url: remoteURL)
                req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
                do {
                    let (tempURL, response) = try await session.download(for: req)
                    defer { try? FileManager.default.removeItem(at: tempURL) }
                    guard !Task.isCancelled,
                          let http = response as? HTTPURLResponse,
                          (200..<300).contains(http.statusCode) else {
                        return .failed
                    }
                    if let mime = http.mimeType?.lowercased(),
                       mime.hasPrefix("text/") || mime.contains("json") || mime.contains("html") {
                        return .failed
                    }
                    let attrs = try FileManager.default.attributesOfItem(atPath: tempURL.path)
                    let fileSize = (attrs[.size] as? NSNumber)?.intValue ?? 0
                    guard fileSize > 0, fileSize <= Self.maxMediaFileBytes else {
                        return .failed
                    }
                    try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
                    let staging = cacheDir.appendingPathComponent("\(UUID().uuidString).tmp")
                    defer { try? FileManager.default.removeItem(at: staging) }
                    try FileManager.default.moveItem(at: tempURL, to: staging)
                    if FileManager.default.fileExists(atPath: destination.path) {
                        _ = try FileManager.default.replaceItemAt(destination, withItemAt: staging)
                    } else {
                        try FileManager.default.moveItem(at: staging, to: destination)
                    }
                    try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: destination.path)
                    self.pruneDiskCache(maxBytes: Self.maxDiskCacheBytes, minAgeSeconds: 0)
                    return .cached(destination)
                } catch {
                    canvasRepoLogger.debug("Canvas MP4 cache download failed: \(error.localizedDescription, privacy: .public)")
                    return .failed
                }
            }
            inFlightMediaDownloads[remoteURL] = InFlightMediaDownload(id: newId, task: newTask, waiters: [waiterId])
            entryId = newId
            task = newTask
        }

        return await withTaskCancellationHandler {
            let result = await task.value
            releaseInFlightMediaWaiter(forURL: remoteURL, entryId: entryId, waiterId: waiterId)
            return Task.isCancelled ? .failed : result
        } onCancel: {
            Task { await self.releaseInFlightMediaWaiter(forURL: remoteURL, entryId: entryId, waiterId: waiterId) }
        }
    }

    func finishInFlightMedia(forURL url: URL, entryId: UUID) {
        guard inFlightMediaDownloads[url]?.id == entryId else { return }
        inFlightMediaDownloads.removeValue(forKey: url)
    }

    func releaseInFlightMediaWaiter(forURL url: URL, entryId: UUID, waiterId: UUID) {
        guard var entry = inFlightMediaDownloads[url], entry.id == entryId else { return }
        entry.waiters.remove(waiterId)
        if entry.waiters.isEmpty {
            inFlightMediaDownloads.removeValue(forKey: url)
            entry.task.cancel()
        } else {
            inFlightMediaDownloads[url] = entry
        }
    }

    func diskCacheFileURL(for remoteURL: URL) -> URL {
        let digest = SHA256.hash(data: Data(remoteURL.absoluteString.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        let ext = remoteURL.pathExtension.lowercased()
        let safeExt = (ext == "mp4" || ext == "mov" || ext == "m4v") ? ext : "mp4"
        return diskCacheDirectory.appendingPathComponent("\(hex).\(safeExt)")
    }

    func pruneDiskCache(maxBytes: Int64, minAgeSeconds: TimeInterval) {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: diskCacheDirectory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        let now = Date()
        var entries: [(url: URL, size: Int64, modified: Date)] = []
        var totalBytes: Int64 = 0
        for fileURL in urls {
            guard let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) else {
                continue
            }
            let size = Int64(values.fileSize ?? 0)
            let modified = values.contentModificationDate ?? .distantPast
            entries.append((fileURL, size, modified))
            totalBytes += size
        }

        guard totalBytes > maxBytes else { return }
        entries.sort { $0.modified < $1.modified }
        for entry in entries where totalBytes > maxBytes {
            if minAgeSeconds > 0, now.timeIntervalSince(entry.modified) < minAgeSeconds {
                continue
            }
            if (try? fm.removeItem(at: entry.url)) != nil {
                totalBytes -= entry.size
            }
        }
    }

    // MARK: - In-Memory LRU & Flight Management

    func finishInFlight(forKey key: String, entryId: UUID) {
        if inFlight[key]?.id == entryId {
            inFlight.removeValue(forKey: key)
        }
    }

    func releaseInFlightWaiter(forKey key: String, entryId: UUID, waiterId: UUID) {
        guard var entry = inFlight[key], entry.id == entryId else { return }
        entry.waiters.remove(waiterId)
        if entry.waiters.isEmpty {
            inFlight.removeValue(forKey: key)
            entry.task.cancel()
        } else {
            inFlight[key] = entry
        }
    }

    func storeCacheEntry(_ artwork: CanvasArtwork?, forKey key: String, withAlbum: Bool, ttl: TimeInterval) {
        cache[key] = CacheEntry(
            artwork: artwork,
            withAlbum: withAlbum,
            expiresAt: Date().addingTimeInterval(ttl)
        )
        touchLRU(key)
        while cacheOrder.count > Self.maxCacheEntries {
            let evicted = cacheOrder.removeFirst()
            cache.removeValue(forKey: evicted)
        }
    }

    func touchLRU(_ key: String) {
        cacheOrder.removeAll { $0 == key }
        cacheOrder.append(key)
    }

    internal static func cacheKey(songId: String, title: String, artist: String) -> String {
        let normTitle = normalizeForMatch(title)
        let normArtist = normalizeForMatch(artist)
        return "\(songId)|\(normTitle)|\(normArtist)"
    }
}
