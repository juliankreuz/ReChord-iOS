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

private let canvasRepoLogger = Logger(subsystem: "com.rechord.ios", category: "CanvasRepository")

/// Fetches, scores, and caches animated cover art (`CanvasArtwork`) for tracks.
public actor CanvasRepository {
    public static let shared = CanvasRepository()

    private static let userAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
    private static let appleWebPlayerURL = "https://music.apple.com/us/browse"
    private static let appleAmpBase = "https://amp-api.music.apple.com/v1/catalog"
    private static let tidalSearchURL = "https://api.tidal.com/v1/search"
    private static let tidalEmbedToken = "vNVdglQOjFJJGG2U"
    private static let communityManifestURL = "https://vivimusicanvas.mkmdevilmi.workers.dev/canvas.json"

    private static let minAppleScore = 12
    private static let maxCacheEntries = 200
    private static let maxCommunityEntries = 5_000
    private static let maxJsonResponseBytes = 2 * 1024 * 1024
    private static let maxHtmlResponseBytes = 8 * 1024 * 1024
    private static let maxScriptResponseBytes = 10 * 1024 * 1024
    private static let maxMediaFileBytes = 15 * 1024 * 1024
    private static let maxDiskCacheBytes: Int64 = 40 * 1024 * 1024
    private static let trimDiskCacheBytes: Int64 = 10 * 1024 * 1024
    private static let positiveTTLSeconds: TimeInterval = 6 * 60 * 60
    private static let negativeTTLSeconds: TimeInterval = 30 * 60
    private static let tokenRetryBackoffSeconds: TimeInterval = 10 * 60
    private static let tokenTransientBackoffSeconds: TimeInterval = 60
    private static let communityTTLSeconds: TimeInterval = 30 * 60

    private static let appleScriptPathRegex = try? NSRegularExpression(pattern: #"/assets/index(?:-legacy)?[~-][A-Za-z0-9_-]+\.js"#, options: [])
    private static let jwtPatternRegex = try? NSRegularExpression(pattern: #"ey[A-Za-z0-9_-]+\.ey[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+"#, options: [])

    private static let editionWords = [
        "deluxe", "expanded", "remastered", "remix", "version", "edit", "mix", "bonus",
    ]

    public enum CachedMediaResult: Sendable, Equatable {
        case cached(URL)
        case failed
    }

    private struct CacheEntry {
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

    private struct InFlightFetch {
        let id: UUID
        let task: Task<CanvasArtwork?, Never>
        var waiters: Set<UUID>
    }

    private struct InFlightMediaDownload {
        let id: UUID
        let task: Task<CachedMediaResult, Never>
        var waiters: Set<UUID>
    }

    private let session: URLSession
    private let diskCacheDirectory: URL
    private var cache: [String: CacheEntry] = [:]
    private var cacheOrder: [String] = []
    private var inFlight: [String: InFlightFetch] = [:]
    private var inFlightMediaDownloads: [URL: InFlightMediaDownload] = [:]

    // Apple Music web-player JWT state
    private var cachedAppleToken: String?
    private var appleTokenExpiresAt: Date = .distantPast
    private var appleTokenRetryAfter: Date = .distantPast
    private var rejectedAppleTokens: Set<String> = []
    private var inFlightAppleTokenTask: Task<String?, Never>?

    // Community manifest cache
    private var communityEntries: [CommunityEntry] = []
    private var communityFetchedAt: Date = .distantPast
    private var inFlightCommunityTask: Task<(entries: [CommunityEntry], networkSucceeded: Bool), Never>?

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

    private func finishInFlightMedia(forURL url: URL, entryId: UUID) {
        guard inFlightMediaDownloads[url]?.id == entryId else { return }
        inFlightMediaDownloads.removeValue(forKey: url)
    }

    private func releaseInFlightMediaWaiter(forURL url: URL, entryId: UUID, waiterId: UUID) {
        guard var entry = inFlightMediaDownloads[url], entry.id == entryId else { return }
        entry.waiters.remove(waiterId)
        if entry.waiters.isEmpty {
            inFlightMediaDownloads.removeValue(forKey: url)
            entry.task.cancel()
        } else {
            inFlightMediaDownloads[url] = entry
        }
    }

    private func diskCacheFileURL(for remoteURL: URL) -> URL {
        let digest = SHA256.hash(data: Data(remoteURL.absoluteString.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        let ext = remoteURL.pathExtension.lowercased()
        let safeExt = (ext == "mp4" || ext == "mov" || ext == "m4v") ? ext : "mp4"
        return diskCacheDirectory.appendingPathComponent("\(hex).\(safeExt)")
    }

    private func pruneDiskCache(maxBytes: Int64, minAgeSeconds: TimeInterval) {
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

    private func finishInFlight(forKey key: String, entryId: UUID) {
        if inFlight[key]?.id == entryId {
            inFlight.removeValue(forKey: key)
        }
    }

    private func releaseInFlightWaiter(forKey key: String, entryId: UUID, waiterId: UUID) {
        guard var entry = inFlight[key], entry.id == entryId else { return }
        entry.waiters.remove(waiterId)
        if entry.waiters.isEmpty {
            inFlight.removeValue(forKey: key)
            entry.task.cancel()
        } else {
            inFlight[key] = entry
        }
    }

    private func storeCacheEntry(_ artwork: CanvasArtwork?, forKey key: String, withAlbum: Bool, ttl: TimeInterval) {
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

    private func touchLRU(_ key: String) {
        cacheOrder.removeAll { $0 == key }
        cacheOrder.append(key)
    }

    internal static func cacheKey(songId: String, title: String, artist: String) -> String {
        let normTitle = normalizeForMatch(title)
        let normArtist = normalizeForMatch(artist)
        return "\(songId)|\(normTitle)|\(normArtist)"
    }

    // MARK: - Provider 1: Apple Music Editorial Video

    private static var storefront: String {
        if let region = Locale.current.region?.identifier, region.count == 2 {
            return region.lowercased()
        }
        return "us"
    }

    private static var countryCodeUpper: String {
        storefront.uppercased()
    }

    private struct ProviderOutcome {
        let artwork: CanvasArtwork?
        let networkSucceeded: Bool
    }

    private struct AppleHTTPResult {
        let data: Data?
        let statusCode: Int?
    }

    private func searchAppleMusic(title: String, artist: String, album: String?) async -> ProviderOutcome {
        guard let bearer = await appleBearerToken() else {
            return ProviderOutcome(artwork: nil, networkSucceeded: false)
        }

        var baseTermParts: [String] = []
        if !title.localizedCaseInsensitiveContains(artist) {
            baseTermParts.append(artist)
        }
        baseTermParts.append(title)

        var termParts = baseTermParts
        let appendedAlbum = album.map { !$0.isEmpty && !title.localizedCaseInsensitiveContains($0) } ?? false
        if appendedAlbum, let album {
            termParts.append(album)
        }

        func queryAppleHits(term: String, storefront: String) async -> (hits: [[String: Any]], statusCode: Int?, networkSucceeded: Bool) {
            var comps = URLComponents(string: "\(Self.appleAmpBase)/\(storefront)/search")
            comps?.queryItems = [
                URLQueryItem(name: "term", value: term),
                URLQueryItem(name: "types", value: "songs"),
                URLQueryItem(name: "limit", value: "10"),
                URLQueryItem(name: "extend", value: "editorialVideo"),
                URLQueryItem(name: "include", value: "albums"),
            ]
            guard let url = comps?.url else {
                return ([], nil, false)
            }
            let result = await appleGet(url: url, bearer: bearer)
            guard let data = result.data,
                  let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                return ([], result.statusCode, false)
            }
            let hits = (((root["results"] as? [String: Any])?["songs"] as? [String: Any])?["data"] as? [[String: Any]]) ?? []
            return (hits, result.statusCode, true)
        }

        var activeStorefront = Self.storefront
        var primaryQuery = await queryAppleHits(term: termParts.joined(separator: " "), storefront: activeStorefront)
        if !primaryQuery.networkSucceeded,
           activeStorefront != "us",
           primaryQuery.statusCode == 400 || primaryQuery.statusCode == 404 {
            activeStorefront = "us"
            primaryQuery = await queryAppleHits(term: termParts.joined(separator: " "), storefront: activeStorefront)
        }
        guard primaryQuery.networkSucceeded else {
            return ProviderOutcome(artwork: nil, networkSucceeded: false)
        }

        var hits = primaryQuery.hits
        if hits.isEmpty && appendedAlbum {
            let fallbackQuery = await queryAppleHits(term: baseTermParts.joined(separator: " "), storefront: activeStorefront)
            if fallbackQuery.networkSucceeded {
                hits = fallbackQuery.hits
            }
        }
        let ranked: [(Int, [String: Any])] = hits.compactMap { songDict in
            guard let s = Self.scoreAppleHit(songDict, wantTitle: title, wantArtist: artist, wantAlbum: album) else {
                return nil
            }
            return (s, songDict)
        }.sorted { $0.0 > $1.0 }

        var seenAlbumIds = Set<String>()
        for (score, songDict) in ranked {
            if Task.isCancelled || score < Self.minAppleScore { break }
            guard let attrs = songDict["attributes"] as? [String: Any] else { continue }
            let songName = attrs["name"] as? String
            let songArtist = attrs["artistName"] as? String
            let albumName = attrs["albumName"] as? String

            if let video = attrs["editorialVideo"] as? [String: Any],
               let urls = Self.extractAppleMotionURLs(from: video) {
                let candidate = CanvasArtwork(
                    url: urls.primary,
                    fallbackURL: urls.alternate,
                    portraitURL: urls.tall,
                    title: songName,
                    artist: songArtist,
                    album: albumName,
                    source: .apple
                )
                if candidate.matches(wantTitle: title, wantArtist: artist, wantAlbum: album) {
                    return ProviderOutcome(artwork: candidate, networkSucceeded: true)
                }
            }

            if !Task.isCancelled,
               let albumId = Self.extractAppleAlbumId(from: songDict),
               seenAlbumIds.insert(albumId).inserted,
               let albumArt = await fetchAppleAlbum(
                albumId: albumId,
                storefront: activeStorefront,
                bearer: bearer,
                songTitle: songName,
                songArtist: songArtist,
                ignoringMarkersIn: album ?? title
               ),
               albumArt.matches(wantTitle: title, wantArtist: artist, wantAlbum: album) {
                return ProviderOutcome(artwork: albumArt, networkSucceeded: true)
            }
        }

        return ProviderOutcome(artwork: nil, networkSucceeded: true)
    }

    private func fetchAppleAlbum(
        albumId: String,
        storefront: String,
        bearer: String,
        songTitle: String?,
        songArtist: String?,
        ignoringMarkersIn requestedText: String? = nil
    ) async -> CanvasArtwork? {
        var comps = URLComponents(string: "\(Self.appleAmpBase)/\(storefront)/albums/\(albumId)")
        comps?.queryItems = [URLQueryItem(name: "extend", value: "editorialVideo")]
        guard let url = comps?.url,
              let data = await appleGet(url: url, bearer: bearer).data,
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let albumDict = (root["data"] as? [[String: Any]])?.first,
              let attrs = albumDict["attributes"] as? [String: Any] else {
            return nil
        }

        let albumName = (attrs["name"] as? String) ?? ""
        if Self.isCompilationAlbum(albumName, ignoringMarkersIn: requestedText) { return nil }
        guard let video = attrs["editorialVideo"] as? [String: Any],
              let urls = Self.extractAppleMotionURLs(from: video) else {
            return nil
        }

        return CanvasArtwork(
            url: urls.primary,
            fallbackURL: urls.alternate,
            portraitURL: urls.tall,
            title: songTitle,
            artist: songArtist ?? (attrs["artistName"] as? String),
            album: albumName.isEmpty ? nil : albumName,
            source: .apple
        )
    }

    private func appleBearerToken() async -> String? {
        let now = Date()
        if let token = cachedAppleToken, now < appleTokenExpiresAt.addingTimeInterval(-60) {
            return token
        }
        if now < appleTokenRetryAfter {
            return nil
        }
        if let existing = inFlightAppleTokenTask {
            return await existing.value
        }

        let task = Task<String?, Never> {
            defer { self.inFlightAppleTokenTask = nil }
            return await self.fetchAppleBearerTokenUncached()
        }
        inFlightAppleTokenTask = task
        return await task.value
    }

    private func fetchAppleBearerTokenUncached() async -> String? {
        let now = Date()
        guard let pageURL = URL(string: Self.appleWebPlayerURL),
              let htmlData = await rawGet(
                url: pageURL,
                headers: ["User-Agent": Self.userAgent],
                maxBytes: Self.maxHtmlResponseBytes
              ),
              let html = String(data: htmlData, encoding: .utf8) else {
            canvasRepoLogger.debug("Apple Music web player HTML fetch failed; backing off")
            appleTokenRetryAfter = now.addingTimeInterval(Self.tokenTransientBackoffSeconds)
            return nil
        }

        let scriptPaths = Self.matches(regex: Self.appleScriptPathRegex, in: html)
        for path in scriptPaths {
            guard let scriptURL = URL(string: "https://music.apple.com\(path)"),
                  let scriptData = await rawGet(
                    url: scriptURL,
                    headers: ["User-Agent": Self.userAgent],
                    maxBytes: Self.maxScriptResponseBytes
                  ),
                  let script = String(data: scriptData, encoding: .utf8) else {
                continue
            }
            let rawTokens = Self.matches(regex: Self.jwtPatternRegex, in: script)
            let validCandidates: [(String, Date)] = rawTokens.compactMap { jwt in
                guard !rejectedAppleTokens.contains(jwt),
                      let exp = Self.jwtExpiry(jwt),
                      exp > now else {
                    return nil
                }
                return (jwt, exp)
            }
            guard !validCandidates.isEmpty else { continue }
            let chosen = validCandidates.first(where: { Self.isAppleWebPlayerToken($0.0) }) ?? validCandidates[0]
            cachedAppleToken = chosen.0
            appleTokenExpiresAt = chosen.1
            canvasRepoLogger.debug("Apple Music web player token acquired (expires \(chosen.1, privacy: .public))")
            return chosen.0
        }

        canvasRepoLogger.debug("No usable Apple Music JWT in \(scriptPaths.count) bundle(s); backing off")
        appleTokenRetryAfter = now.addingTimeInterval(Self.tokenRetryBackoffSeconds)
        return nil
    }

    private func appleGet(url: URL, bearer: String) async -> AppleHTTPResult {
        var req = URLRequest(url: url)
        req.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        req.setValue("https://music.apple.com", forHTTPHeaderField: "Origin")
        req.setValue("https://music.apple.com/", forHTTPHeaderField: "Referer")
        req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse else {
                return AppleHTTPResult(data: nil, statusCode: nil)
            }
            if (200..<300).contains(http.statusCode) {
                guard data.count <= Self.maxJsonResponseBytes else {
                    return AppleHTTPResult(data: nil, statusCode: http.statusCode)
                }
                return AppleHTTPResult(data: data, statusCode: http.statusCode)
            }
            if http.statusCode == 401 {
                rejectedAppleTokens.insert(bearer)
                if cachedAppleToken == bearer {
                    cachedAppleToken = nil
                    appleTokenExpiresAt = .distantPast
                }
            }
            return AppleHTTPResult(data: nil, statusCode: http.statusCode)
        } catch {
            return AppleHTTPResult(data: nil, statusCode: nil)
        }
    }

    // MARK: - Provider 2: Tidal Video Cover

    private func searchTidal(title: String, artist: String, album: String?) async -> ProviderOutcome {
        let query = (album?.isEmpty == false) ? "\(album!) \(artist) \(title)" : "\(artist) \(title)"
        var comps = URLComponents(string: Self.tidalSearchURL)
        comps?.queryItems = [
            URLQueryItem(name: "query", value: query),
            URLQueryItem(name: "limit", value: "10"),
            URLQueryItem(name: "types", value: "TRACKS"),
            URLQueryItem(name: "countryCode", value: Self.countryCodeUpper),
        ]
        guard let url = comps?.url,
              let data = await rawGet(url: url, headers: [
                "X-Tidal-Token": Self.tidalEmbedToken,
                "User-Agent": Self.userAgent,
              ]),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return ProviderOutcome(artwork: nil, networkSucceeded: false)
        }

        let items = ((root["tracks"] as? [String: Any])?["items"] as? [[String: Any]]) ?? []
        for track in items {
            guard let trackTitle = track["title"] as? String else { continue }
            let artistObjs = (track["artists"] as? [[String: Any]]) ?? []
            let artists = artistObjs.compactMap { $0["name"] as? String }
            guard Self.isTidalMatch(gotTitle: trackTitle, gotArtists: artists, wantTitle: title, wantArtist: artist) else {
                continue
            }
            guard let albumObj = track["album"] as? [String: Any],
                  let videoCover = albumObj["videoCover"] as? String,
                  let videoURL = Self.tidalCoverURL(from: videoCover) else {
                continue
            }
            let candidate = CanvasArtwork(
                url: videoURL,
                title: trackTitle,
                artist: artists.isEmpty ? nil : artists.joined(separator: ", "),
                album: albumObj["title"] as? String,
                source: .tidal
            )
            if candidate.matches(wantTitle: title, wantArtist: artist, wantAlbum: album) {
                return ProviderOutcome(artwork: candidate, networkSucceeded: true)
            }
        }
        return ProviderOutcome(artwork: nil, networkSucceeded: true)
    }

    // MARK: - Provider 3: Community Manifest

    private func searchCommunity(title: String, artist: String, album: String?) async -> ProviderOutcome {
        let loaded = await loadCommunityManifest()
        guard loaded.networkSucceeded else {
            return ProviderOutcome(artwork: nil, networkSucceeded: false)
        }
        let wantTitle = Self.normalizeForMatch(title)
        let wantArtist = Self.normalizeForMatch(artist)
        let wantAlbum = album.map(CanvasArtwork.normalizeAlbumForMatch)
        guard !wantTitle.isEmpty, !wantArtist.isEmpty else {
            return ProviderOutcome(artwork: nil, networkSucceeded: true)
        }

        for entry in loaded.entries {
            let song = entry.normalizedSong
            let credited = entry.normalizedArtist
            let listed = entry.normalizedAlbum
            let titleOK = !song.isEmpty && (wantTitle.contains(song) || song.contains(wantTitle))
            let artistOK = !credited.isEmpty && (wantArtist.contains(credited) || credited.contains(wantArtist))
            let albumOK = listed.isEmpty || (wantAlbum?.isEmpty ?? true) || listed == wantAlbum
            if titleOK && artistOK && albumOK {
                let candidate = CanvasArtwork(
                    url: entry.url,
                    title: entry.song,
                    artist: entry.artist,
                    album: entry.album.isEmpty ? nil : entry.album,
                    source: .community
                )
                if candidate.matches(wantTitle: title, wantArtist: artist, wantAlbum: album) {
                    return ProviderOutcome(artwork: candidate, networkSucceeded: true)
                }
            }
        }
        return ProviderOutcome(artwork: nil, networkSucceeded: true)
    }

    private func loadCommunityManifest() async -> (entries: [CommunityEntry], networkSucceeded: Bool) {
        if !communityEntries.isEmpty, Date().timeIntervalSince(communityFetchedAt) < Self.communityTTLSeconds {
            return (communityEntries, true)
        }
        if let existing = inFlightCommunityTask {
            return await existing.value
        }

        let task = Task<(entries: [CommunityEntry], networkSucceeded: Bool), Never> {
            defer { self.inFlightCommunityTask = nil }
            guard let url = URL(string: Self.communityManifestURL),
                  let data = await self.rawGet(
                    url: url,
                    headers: ["User-Agent": Self.userAgent],
                    maxBytes: Self.maxJsonResponseBytes
                  ) else {
                return (self.communityEntries, !self.communityEntries.isEmpty)
            }

            let parsed = Self.parseCommunityManifest(data: data)
            if !parsed.isEmpty {
                self.communityEntries = parsed
                self.communityFetchedAt = Date()
            } else if !self.communityEntries.isEmpty {
                self.communityFetchedAt = Date()
            }
            return (self.communityEntries, !parsed.isEmpty || !self.communityEntries.isEmpty)
        }
        inFlightCommunityTask = task
        return await task.value
    }

    internal static func parseCommunityManifest(data: Data) -> [CommunityEntry] {
        guard let root = try? JSONSerialization.jsonObject(with: data) else { return [] }
        let rawList: [[String: Any]]
        if let arr = root as? [[String: Any]] {
            rawList = arr
        } else if let dict = root as? [String: Any],
                  let arr = (dict["items"] as? [[String: Any]])
                    ?? (dict["entries"] as? [[String: Any]])
                    ?? (dict["canvases"] as? [[String: Any]])
                    ?? (dict["data"] as? [[String: Any]]) {
            rawList = arr
        } else {
            return []
        }

        var parsed: [CommunityEntry] = []
        let cappedCount = min(rawList.count, Self.maxCommunityEntries)
        parsed.reserveCapacity(cappedCount)
        for item in rawList.prefix(cappedCount) {
            let song = (item["song"] as? String) ?? (item["title"] as? String) ?? ""
            let artist = (item["artist"] as? String) ?? ""
            let album = (item["album"] as? String) ?? ""
            let rawURL = (item["url"] as? String) ?? (item["canvasUrl"] as? String) ?? (item["videoUrl"] as? String) ?? ""
            guard !song.isEmpty, !artist.isEmpty,
                  let mediaURL = URL(string: rawURL),
                  Self.isSafeCanvasMediaURL(mediaURL) else {
                continue
            }
            parsed.append(CommunityEntry(
                song: song,
                artist: artist,
                album: album,
                normalizedSong: Self.normalizeForMatch(song),
                normalizedArtist: Self.normalizeForMatch(artist),
                normalizedAlbum: CanvasArtwork.normalizeAlbumForMatch(album),
                url: mediaURL
            ))
        }
        return parsed
    }

    private nonisolated func rawGet(
        url: URL,
        headers: [String: String],
        maxBytes: Int = CanvasRepository.maxJsonResponseBytes
    ) async -> Data? {
        var req = URLRequest(url: url)
        for (k, v) in headers {
            req.setValue(v, forHTTPHeaderField: k)
        }
        do {
            let (bytes, response) = try await session.bytes(for: req)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode) else {
                return nil
            }
            if http.expectedContentLength > Int64(maxBytes) {
                canvasRepoLogger.debug("Canvas rawGet Content-Length exceeded maxBytes (\(http.expectedContentLength) > \(maxBytes)) for \(url.host ?? "", privacy: .public)")
                return nil
            }
            var data = Data()
            if http.expectedContentLength > 0 && http.expectedContentLength <= Int64(maxBytes) {
                data.reserveCapacity(Int(http.expectedContentLength))
            }
            for try await byte in bytes {
                if data.count >= maxBytes {
                    canvasRepoLogger.debug("Canvas rawGet stream exceeded maxBytes (\(maxBytes)) for \(url.host ?? "", privacy: .public)")
                    return nil
                }
                data.append(byte)
            }
            return data
        } catch {
            return nil
        }
    }

    // MARK: - Pure Scoring & Matching Helpers (Testable, Android Parity)

    /// Validates that a Canvas media stream URL is HTTPS-only, public, and free of embedded credentials.
    internal static func isSafeCanvasMediaURL(_ url: URL) -> Bool {
        ModuleSandboxPolicy.isAllowedURL(url, allowPrivateLAN: false)
    }

    internal static func normalizeForMatch(_ raw: String) -> String {
        CanvasArtwork.normalizeForMatch(raw)
    }

    internal static func splitArtists(_ raw: String) -> [String] {
        CanvasArtwork.splitArtists(raw)
    }

    private static func normalizedBoundaryWords(_ raw: String) -> String {
        var out = ""
        out.reserveCapacity(raw.count)
        var lastWasSpace = true
        for scalar in raw.lowercased().unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                out.unicodeScalars.append(scalar)
                lastWasSpace = false
            } else if !lastWasSpace {
                out.append(" ")
                lastWasSpace = true
            }
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    internal static func isCompilationAlbum(_ albumName: String, ignoringMarkersIn wanted: String? = nil) -> Bool {
        let targetWords = normalizedBoundaryWords(albumName)
        guard !targetWords.isEmpty else { return false }
        let paddedTarget = " \(targetWords) "
        let paddedWanted = wanted.map { " \(normalizedBoundaryWords($0)) " } ?? ""
        let markers = [
            "playlist", "set list", "essentials", "dj mix", "mixed",
            "apple music", "today s hits", "session",
            "greatest hits", "best of", "now that s what i call", "top hits",
            "essential", "anthology", "collection", "hits of", "party hits",
            "workout", "compilation", "various artists",
        ]
        return markers.contains { marker in
            let needle = " \(marker) "
            guard paddedTarget.contains(needle) else { return false }
            if !paddedWanted.isEmpty && paddedWanted.contains(needle) {
                return false
            }
            return true
        }
    }

    /// Android `AppleMusicCanvas.score` parity: exact artist gate, title + album match weights,
    /// and edition-word bonuses/penalties to prefer the matching studio release.
    internal static func scoreAppleHit(
        _ song: [String: Any],
        wantTitle: String,
        wantArtist: String,
        wantAlbum: String?
    ) -> Int? {
        guard let attrs = song["attributes"] as? [String: Any],
              let hitTitle = attrs["name"] as? String,
              let hitArtist = attrs["artistName"] as? String else {
            return nil
        }
        let hitAlbum = (attrs["albumName"] as? String) ?? ""
        if isCompilationAlbum(hitTitle, ignoringMarkersIn: wantTitle)
            || (!hitAlbum.isEmpty && isCompilationAlbum(hitAlbum, ignoringMarkersIn: wantAlbum ?? wantTitle)) {
            return nil
        }

        let wantArtists = splitArtists(wantArtist)
        let hitArtists = splitArtists(hitArtist)
        guard !wantArtists.isEmpty, !hitArtists.isEmpty else { return nil }
        guard wantArtists.allSatisfy({ want in hitArtists.contains(want) }) else {
            return nil
        }

        let normWantTitle = normalizeForMatch(wantTitle)
        let normHitTitle = normalizeForMatch(hitTitle)
        guard !normWantTitle.isEmpty, !normHitTitle.isEmpty else { return nil }

        var score = 10
        if normHitTitle == normWantTitle {
            score += 15
        } else if normHitTitle.contains(normWantTitle) || normWantTitle.contains(normHitTitle) {
            score += 7
        } else {
            score -= 10
        }

        if let wantAlbum, !wantAlbum.isEmpty, !hitAlbum.isEmpty {
            let normWantAlbum = CanvasArtwork.normalizeAlbumForMatch(wantAlbum)
            let normHitAlbum = CanvasArtwork.normalizeAlbumForMatch(hitAlbum)
            if !normWantAlbum.isEmpty && !normHitAlbum.isEmpty {
                if normHitAlbum == normWantAlbum {
                    score += 20
                } else if normHitAlbum.contains(normWantAlbum) || normWantAlbum.contains(normHitAlbum) {
                    score += 10
                }
            }
        }

        for word in editionWords {
            let inWanted = wantTitle.localizedCaseInsensitiveContains(word)
            let inHit = hitTitle.localizedCaseInsensitiveContains(word)
            if inWanted && inHit {
                score += 5
            } else if inHit {
                score -= 3
            }
        }

        if attrs["editorialVideo"] is [String: Any] {
            score += 2
        }
        return score
    }

    internal static func extractAppleMotionURLs(from video: [String: Any]) -> (primary: URL, alternate: URL?, tall: URL?)? {
        func link(_ key: String) -> URL? {
            guard let asset = video[key] as? [String: Any] else { return nil }
            let raw = (asset["video"] as? String)
                ?? (asset["videoUrl"] as? String)
                ?? (asset["hlsUrl"] as? String)
                ?? (asset["url"] as? String)
            guard let raw, !raw.isEmpty, let url = URL(string: raw), isSafeCanvasMediaURL(url) else { return nil }
            return url
        }

        let square = link("motionDetailSquare") ?? link("motionSquareVideo1x1")
        let raw = link("motionDetailRaw")
        let tall = link("motionDetailTall") ?? link("motionTallVideo3x4")
        guard let primary = square ?? raw ?? tall else { return nil }
        let alternate = [square, raw, tall].compactMap { $0 }.first(where: { $0 != primary })
        return (primary, alternate, tall)
    }

    internal static func extractAppleAlbumId(from song: [String: Any]) -> String? {
        if let rel = song["relationships"] as? [String: Any],
           let albums = rel["albums"] as? [String: Any],
           let data = albums["data"] as? [[String: Any]],
           let firstId = data.first?["id"] as? String,
           !firstId.isEmpty, !firstId.hasPrefix("pl.") {
            return firstId
        }
        guard let attrs = song["attributes"] as? [String: Any],
              let webURL = attrs["url"] as? String,
              let albumRange = webURL.range(of: "/album/") else {
            return nil
        }
        let after = String(webURL[albumRange.upperBound...])
        let beforeQuery = after.split(separator: "?").first.map(String.init) ?? after
        let tail = beforeQuery.split(separator: "/").last.map(String.init) ?? ""
        return (!tail.isEmpty && tail.allSatisfy(\.isNumber)) ? tail : nil
    }

    internal static func isTidalMatch(
        gotTitle: String,
        gotArtists: [String],
        wantTitle: String,
        wantArtist: String
    ) -> Bool {
        guard normalizeForMatch(gotTitle) == normalizeForMatch(wantTitle) else { return false }
        let wanted = splitArtists(wantArtist)
        let credited = gotArtists.flatMap(splitArtists)
        guard !wanted.isEmpty, !credited.isEmpty else { return false }
        return wanted.allSatisfy { w in credited.contains(w) }
    }

    internal static func tidalCoverURL(from coverId: String) -> URL? {
        let parts = coverId.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 5,
              parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy({ $0.isASCII && $0.isHexDigit }) }) else {
            return nil
        }
        guard let url = URL(string: "https://resources.tidal.com/videos/\(parts.joined(separator: "/"))/1280x1280.mp4"),
              isSafeCanvasMediaURL(url) else {
            return nil
        }
        return url
    }

    private static func matches(regex: NSRegularExpression?, in text: String) -> [String] {
        guard let regex else { return [] }
        let ns = text as NSString
        var seen = Set<String>()
        var out: [String] = []
        for match in regex.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length)) {
            let val = ns.substring(with: match.range)
            if seen.insert(val).inserted {
                out.append(val)
            }
        }
        return out
    }

    private static func decodeBase64URL(_ part: String) -> Data? {
        var b64 = part.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let rem = b64.count % 4
        if rem != 0 {
            b64.append(String(repeating: "=", count: 4 - rem))
        }
        return Data(base64Encoded: b64)
    }

    private static func isAppleWebPlayerToken(_ jwt: String) -> Bool {
        let parts = jwt.split(separator: ".")
        guard parts.count >= 2,
              let hData = decodeBase64URL(String(parts[0])),
              let pData = decodeBase64URL(String(parts[1])),
              let header = String(data: hData, encoding: .utf8),
              let payload = String(data: pData, encoding: .utf8) else {
            return false
        }
        return header.contains("WebPlayKid") || payload.contains("AMPWebPlay")
    }

    private static func jwtExpiry(_ jwt: String) -> Date? {
        let parts = jwt.split(separator: ".")
        guard parts.count >= 2,
              let pData = decodeBase64URL(String(parts[1])),
              let obj = (try? JSONSerialization.jsonObject(with: pData)) as? [String: Any],
              let exp = (obj["exp"] as? Double) ?? (obj["exp"] as? Int).map(Double.init) else {
            return nil
        }
        return Date(timeIntervalSince1970: exp)
    }
}
