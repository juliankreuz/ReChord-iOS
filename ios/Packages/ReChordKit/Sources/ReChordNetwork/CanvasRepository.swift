// ReChordNetwork — Animated cover art / Canvas repository (Android CanvasRepository parity).
// Chain: Apple Music editorialVideo (square + tall portrait) -> Tidal videoCover -> Community manifest.
// Features bounded LRU cache, in-flight request deduplication, negative-hit TTL (never caching offline errors),
// cellular gating, and memory-warning cache trimming.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import ReChordCore
#if canImport(UIKit)
import UIKit
#endif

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
    private static let maxScriptResponseBytes = 8 * 1024 * 1024
    private static let positiveTTLSeconds: TimeInterval = 6 * 60 * 60
    private static let negativeTTLSeconds: TimeInterval = 30 * 60
    private static let tokenRetryBackoffSeconds: TimeInterval = 10 * 60
    private static let tokenTransientBackoffSeconds: TimeInterval = 60
    private static let communityTTLSeconds: TimeInterval = 30 * 60

    private static let bracketedSuffixRegex = try? NSRegularExpression(pattern: #"\s*[\(\[][^\)\]]*[\)\]]"#, options: [])
    private static let nonAlnumRegex = try? NSRegularExpression(pattern: #"[^\p{L}\p{N}]+"#, options: [])
    private static let appleScriptPathRegex = try? NSRegularExpression(pattern: #"/assets/index(?:-legacy)?[~-][A-Za-z0-9_-]+\.js"#, options: [])
    private static let jwtPatternRegex = try? NSRegularExpression(pattern: #"ey[A-Za-z0-9_-]+\.ey[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+"#, options: [])

    private struct CacheEntry {
        let artwork: CanvasArtwork?
        let expiresAt: Date
    }

    private struct CommunityEntry: Sendable {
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

    private let session: URLSession
    private var cache: [String: CacheEntry] = [:]
    private var cacheOrder: [String] = []
    private var inFlight: [String: InFlightFetch] = [:]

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

    public init(session: URLSession? = nil) {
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
    }

    /// Trims cached canvas results under memory pressure (never drops active playback).
    public func trimMemory() {
        cache.removeAll(keepingCapacity: false)
        cacheOrder.removeAll(keepingCapacity: false)
        communityEntries.removeAll(keepingCapacity: false)
        communityFetchedAt = .distantPast
    }

    /// Returns a cached result immediately if fresh; `nil` means either cache miss or cached negative hit.
    public func cachedArtwork(for song: Song) -> (hit: Bool, artwork: CanvasArtwork?) {
        let key = Self.cacheKey(songId: song.videoId, title: song.title, artist: song.artist)
        guard let entry = cache[key] else { return (false, nil) }
        if Date() >= entry.expiresAt {
            cache.removeValue(forKey: key)
            cacheOrder.removeAll { $0 == key }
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
        let cleanTitle = song.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanArtist = song.artist.trimmingCharacters(in: .whitespacesAndNewlines)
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

        let key = Self.cacheKey(songId: song.videoId, title: cleanTitle, artist: cleanArtist)
        if let entry = cache[key], Date() < entry.expiresAt {
            touchLRU(key)
            return entry.artwork
        }

        let waiterId = UUID()
        let entryId: UUID
        let task: Task<CanvasArtwork?, Never>
        if var existing = inFlight[key] {
            existing.waiters.insert(waiterId)
            inFlight[key] = existing
            entryId = existing.id
            task = existing.task
        } else {
            let newId = UUID()
            let album = song.albumName?.trimmingCharacters(in: .whitespacesAndNewlines)
            let newTask = Task<CanvasArtwork?, Never> {
                defer { self.finishInFlight(forKey: key, entryId: newId) }
                var anyNetworkSuccess = false

                let apple = await self.searchAppleMusic(title: cleanTitle, artist: cleanArtist, album: album)
                if apple.networkSucceeded { anyNetworkSuccess = true }
                if let art = apple.artwork {
                    self.storeCacheEntry(art, forKey: key, ttl: Self.positiveTTLSeconds)
                    return art
                }

                if !Task.isCancelled {
                    let tidal = await self.searchTidal(title: cleanTitle, artist: cleanArtist, album: album)
                    if tidal.networkSucceeded { anyNetworkSuccess = true }
                    if let art = tidal.artwork {
                        self.storeCacheEntry(art, forKey: key, ttl: Self.positiveTTLSeconds)
                        return art
                    }
                }

                if !Task.isCancelled {
                    let community = await self.searchCommunity(title: cleanTitle, artist: cleanArtist, album: album)
                    if community.networkSucceeded { anyNetworkSuccess = true }
                    if let art = community.artwork {
                        self.storeCacheEntry(art, forKey: key, ttl: Self.positiveTTLSeconds)
                        return art
                    }
                }

                // Only store a negative-hit entry when at least one upstream responded cleanly
                // (never cache offline/timeout errors so regaining connectivity immediately works).
                if !Task.isCancelled && anyNetworkSuccess {
                    self.storeCacheEntry(nil, forKey: key, ttl: Self.negativeTTLSeconds)
                }
                return nil
            }
            inFlight[key] = InFlightFetch(id: newId, task: newTask, waiters: [waiterId])
            entryId = newId
            task = newTask
        }

        return await withTaskCancellationHandler {
            let result = await task.value
            releaseInFlightWaiter(forKey: key, entryId: entryId, waiterId: waiterId)
            return Task.isCancelled ? nil : result
        } onCancel: {
            Task { await self.releaseInFlightWaiter(forKey: key, entryId: entryId, waiterId: waiterId) }
        }
    }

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

    private func storeCacheEntry(_ artwork: CanvasArtwork?, forKey key: String, ttl: TimeInterval) {
        cache[key] = CacheEntry(artwork: artwork, expiresAt: Date().addingTimeInterval(ttl))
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

        func queryAppleHits(term: String) async -> (hits: [[String: Any]], networkSucceeded: Bool) {
            var comps = URLComponents(string: "\(Self.appleAmpBase)/\(Self.storefront)/search")
            comps?.queryItems = [
                URLQueryItem(name: "term", value: term),
                URLQueryItem(name: "types", value: "songs"),
                URLQueryItem(name: "limit", value: "10"),
                URLQueryItem(name: "extend", value: "editorialVideo"),
                URLQueryItem(name: "include", value: "albums"),
            ]
            guard let url = comps?.url,
                  let data = await appleGet(url: url, bearer: bearer),
                  let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                return ([], false)
            }
            let hits = (((root["results"] as? [String: Any])?["songs"] as? [String: Any])?["data"] as? [[String: Any]]) ?? []
            return (hits, true)
        }

        let primaryQuery = await queryAppleHits(term: termParts.joined(separator: " "))
        guard primaryQuery.networkSucceeded else {
            return ProviderOutcome(artwork: nil, networkSucceeded: false)
        }
        var hits = primaryQuery.hits
        if hits.isEmpty && appendedAlbum {
            let fallbackQuery = await queryAppleHits(term: baseTermParts.joined(separator: " "))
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
                return ProviderOutcome(
                    artwork: CanvasArtwork(
                        url: urls.primary,
                        fallbackURL: urls.alternate,
                        portraitURL: urls.tall,
                        title: songName,
                        artist: songArtist,
                        album: albumName,
                        source: .apple
                    ),
                    networkSucceeded: true
                )
            }

            if !Task.isCancelled,
               let albumId = Self.extractAppleAlbumId(from: songDict),
               seenAlbumIds.insert(albumId).inserted,
               let albumArt = await fetchAppleAlbum(albumId: albumId, bearer: bearer, songTitle: songName, songArtist: songArtist) {
                return ProviderOutcome(artwork: albumArt, networkSucceeded: true)
            }
        }

        return ProviderOutcome(artwork: nil, networkSucceeded: true)
    }

    private func fetchAppleAlbum(
        albumId: String,
        bearer: String,
        songTitle: String?,
        songArtist: String?
    ) async -> CanvasArtwork? {
        var comps = URLComponents(string: "\(Self.appleAmpBase)/\(Self.storefront)/albums/\(albumId)")
        comps?.queryItems = [URLQueryItem(name: "extend", value: "editorialVideo")]
        guard let url = comps?.url,
              let data = await appleGet(url: url, bearer: bearer),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let albumDict = (root["data"] as? [[String: Any]])?.first,
              let attrs = albumDict["attributes"] as? [String: Any] else {
            return nil
        }

        let albumName = (attrs["name"] as? String) ?? ""
        if Self.isCompilationAlbum(albumName) { return nil }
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
                maxBytes: Self.maxJsonResponseBytes
              ),
              let html = String(data: htmlData, encoding: .utf8) else {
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
            return chosen.0
        }

        appleTokenRetryAfter = now.addingTimeInterval(Self.tokenRetryBackoffSeconds)
        return nil
    }

    private func appleGet(url: URL, bearer: String) async -> Data? {
        var req = URLRequest(url: url)
        req.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        req.setValue("https://music.apple.com", forHTTPHeaderField: "Origin")
        req.setValue("https://music.apple.com/", forHTTPHeaderField: "Referer")
        req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse else { return nil }
            if (200..<300).contains(http.statusCode) {
                guard data.count <= Self.maxJsonResponseBytes else { return nil }
                return data
            }
            if http.statusCode == 401 {
                rejectedAppleTokens.insert(bearer)
                if cachedAppleToken == bearer {
                    cachedAppleToken = nil
                    appleTokenExpiresAt = .distantPast
                }
            }
            return nil
        } catch {
            return nil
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
            return ProviderOutcome(
                artwork: CanvasArtwork(
                    url: videoURL,
                    title: trackTitle,
                    artist: artists.isEmpty ? nil : artists.joined(separator: ", "),
                    album: albumObj["title"] as? String,
                    source: .tidal
                ),
                networkSucceeded: true
            )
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
        let wantAlbum = album.map(Self.normalizeForMatch)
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
                return ProviderOutcome(
                    artwork: CanvasArtwork(
                        url: entry.url,
                        title: entry.song,
                        artist: entry.artist,
                        album: entry.album.isEmpty ? nil : entry.album,
                        source: .community
                    ),
                    networkSucceeded: true
                )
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
                  ),
                  let root = try? JSONSerialization.jsonObject(with: data) else {
                return (self.communityEntries, !self.communityEntries.isEmpty)
            }

            let rawList: [[String: Any]]
            if let arr = root as? [[String: Any]] {
                rawList = arr
            } else if let dict = root as? [String: Any],
                      let arr = (dict["entries"] as? [[String: Any]]) ?? (dict["canvases"] as? [[String: Any]]) ?? (dict["data"] as? [[String: Any]]) {
                rawList = arr
            } else {
                rawList = []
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
                    normalizedAlbum: Self.normalizeForMatch(album),
                    url: mediaURL
                ))
            }
            self.communityEntries = parsed
            self.communityFetchedAt = Date()
            return (parsed, true)
        }
        inFlightCommunityTask = task
        return await task.value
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
                bytes.task.cancel()
                return nil
            }
            if http.expectedContentLength > 0 && http.expectedContentLength > Int64(maxBytes) {
                bytes.task.cancel()
                return nil
            }
            var data = Data()
            if http.expectedContentLength > 0 {
                data.reserveCapacity(min(Int(http.expectedContentLength), maxBytes))
            }
            for try await byte in bytes {
                if data.count >= maxBytes {
                    bytes.task.cancel()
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
        var s = raw.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .init(identifier: "en_US_POSIX"))
        if let regex = bracketedSuffixRegex {
            s = regex.stringByReplacingMatches(in: s, options: [], range: NSRange(s.startIndex..., in: s), withTemplate: "")
        }
        if let regex = nonAlnumRegex {
            s = regex.stringByReplacingMatches(in: s, options: [], range: NSRange(s.startIndex..., in: s), withTemplate: " ")
        }
        return s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    internal static func splitArtists(_ raw: String) -> [String] {
        let folded = raw.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .init(identifier: "en_US_POSIX"))
        let separators = [",", "&", "·", "•", ";", " feat.", " feat ", " ft.", " ft ", " x ", " with "]
        var chunks = [folded]
        for sep in separators {
            chunks = chunks.flatMap { $0.components(separatedBy: sep) }
        }
        return chunks.map(normalizeForMatch).filter { !$0.isEmpty }
    }

    internal static func isCompilationAlbum(_ albumName: String) -> Bool {
        let lower = albumName.lowercased()
        let markers = [
            "greatest hits", "best of", "now that's what i call", "top hits",
            "essential", "anthology", "collection", "hits of", "party hits",
            "workout", "compilation", "various artists",
        ]
        return markers.contains { lower.contains($0) }
    }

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
        if !hitAlbum.isEmpty, isCompilationAlbum(hitAlbum) {
            return nil
        }

        let normWantTitle = normalizeForMatch(wantTitle)
        let normHitTitle = normalizeForMatch(hitTitle)
        guard !normWantTitle.isEmpty, !normHitTitle.isEmpty else { return nil }

        let wantArtists = splitArtists(wantArtist)
        let hitArtists = splitArtists(hitArtist)
        let artistMatched = wantArtists.contains { w in
            hitArtists.contains { h in h == w || h.contains(w) || w.contains(h) }
        }
        guard artistMatched else { return nil }

        var score = 0
        if normHitTitle == normWantTitle {
            score += 12
        } else if normHitTitle.contains(normWantTitle) || normWantTitle.contains(normHitTitle) {
            score += 6
        } else {
            return nil
        }

        if wantArtists.allSatisfy({ w in hitArtists.contains(where: { $0 == w }) }) {
            score += 6
        } else {
            score += 3
        }

        if let wantAlbum, !wantAlbum.isEmpty, !hitAlbum.isEmpty {
            let normWantAlbum = normalizeForMatch(wantAlbum)
            let normHitAlbum = normalizeForMatch(hitAlbum)
            if normHitAlbum == normWantAlbum {
                score += 6
            } else if normHitAlbum.contains(normWantAlbum) || normWantAlbum.contains(normHitAlbum) {
                score += 3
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
        let credited = gotArtists.map(normalizeForMatch).filter { !$0.isEmpty }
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
