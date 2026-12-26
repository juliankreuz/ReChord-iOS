import Foundation
import OSLog
import ReChordCore

private final class AddonRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let allowPrivateLAN: Bool
    private let resolveDNS: Bool

    init(allowPrivateLAN: Bool, resolveDNS: Bool = true) {
        self.allowPrivateLAN = allowPrivateLAN
        self.resolveDNS = resolveDNS
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let nextURL = request.url,
              ModuleSandboxPolicy.isAllowedURL(nextURL, allowPrivateLAN: allowPrivateLAN),
              (!resolveDNS || ModuleSandboxPolicy.areResolvedAddressesAllowed(for: nextURL, allowPrivateLAN: allowPrivateLAN)) else {
            completionHandler(nil)
            return
        }
        let originURL = response.url ?? task.originalRequest?.url
        if let prevScheme = originURL?.scheme?.lowercased(),
           prevScheme == "https",
           nextURL.scheme?.lowercased() != "https" {
            completionHandler(nil)
            return
        }
        var sanitized = request
        if let originURL, !WebDAVClient.sameOrigin(originURL, nextURL) {
            sanitized.setValue(nil, forHTTPHeaderField: "Authorization")
            sanitized.setValue(nil, forHTTPHeaderField: "Cookie")
        }
        completionHandler(sanitized)
    }
}

/// Actor-isolated client for one Open HTTP Add-on server.
public actor AddonClient {
    static let logger = Logger(subsystem: "com.rechord.app", category: "AddonClient")
    public let baseURL: String
    let allowPrivateLAN: Bool
    let preferredQuality: String?
    let session: URLSession
    private let redirectDelegate: AddonRedirectDelegate?
    var cachedManifest: AddonManifest?
    var quietUntil: ContinuousClock.Instant? = nil
    var retryEligibleAt: ContinuousClock.Instant? = nil
    var searchCache: [String: (expiresAt: Date, tracks: [AddonTrack])] = [:]
    var searchCacheOrder: [String] = []
    static let maxSearchCacheEntries = 128
    static let maxJSONResponseBytes = 4 * 1024 * 1024
    static let maxProbeBytes = 65_536
    static let maxRetryAfterSeconds: TimeInterval = 60.0
    static let maxCallWaitSeconds: TimeInterval = 8.0
    static let maxSearchHintLength = 200

    static let allowedStreamHeaderNames: Set<String> = [
        "user-agent", "referer", "origin", "accept", "accept-language", "x-playback-session-id",
    ]

    static let trackIdAllowedCharacters: CharacterSet = {
        var set = CharacterSet.urlPathAllowed
        set.remove(charactersIn: "/?#%")
        return set
    }()

    public init(baseURL: String, preferredQuality: String? = nil, session: URLSession? = nil) {
        let normalized = Self.normalizeBaseURL(baseURL)
        self.baseURL = normalized
        self.allowPrivateLAN = URL(string: normalized)?.host.map {
            ModuleSandboxPolicy.isPrivateOrLocalHost($0)
        } ?? false
        self.preferredQuality = preferredQuality
        if let session {
            self.session = session
            self.redirectDelegate = nil
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.httpShouldSetCookies = false
            config.httpCookieStorage = nil
            config.httpCookieAcceptPolicy = .never
            config.urlCache = nil
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.timeoutIntervalForRequest = 12
            config.timeoutIntervalForResource = 18
            let delegate = AddonRedirectDelegate(allowPrivateLAN: self.allowPrivateLAN)
            self.redirectDelegate = delegate
            self.session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        }
    }

    deinit {
        if redirectDelegate != nil {
            session.finishTasksAndInvalidate()
        }
    }

    func isURLAllowedWithDNS(_ url: URL) async -> Bool {
        guard ModuleSandboxPolicy.isAllowedURL(url, allowPrivateLAN: allowPrivateLAN) else {
            return false
        }
        guard redirectDelegate != nil else {
            return true
        }
        let allowPrivate = self.allowPrivateLAN
        return await Task.detached(priority: .utility) {
            ModuleSandboxPolicy.areResolvedAddressesAllowed(for: url, allowPrivateLAN: allowPrivate)
        }.value
    }

    internal static func sanitizeStreamHeaders(_ raw: [String: String]) -> [String: String] {
        var out: [String: String] = [:]
        for (key, value) in raw {
            let cleanKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard allowedStreamHeaderNames.contains(cleanKey.lowercased()) else { continue }
            guard !value.unicodeScalars.contains(where: { $0 == "\r" || $0 == "\n" || $0.value < 0x20 || $0.value == 0x7F }) else { continue }
            out[cleanKey] = value
        }
        return out
    }

    /// Strips `/manifest.json` and trailing slashes without decoding share links.
    public static func stripManifestAndTrailingSlashes(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        if s.lowercased().hasSuffix("/manifest.json") {
            s = String(s.dropLast("/manifest.json".count))
        }
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    /// Resolves any add-on share code/link/JSON via `AddonUrlCodec`, then strips `/manifest.json` and trailing slashes.
    public static func normalizeBaseURL(_ raw: String) -> String {
        stripManifestAndTrailingSlashes(AddonUrlCodec.resolve(raw))
    }

    public func fetchManifest(forceRefresh: Bool = false) async throws -> AddonManifest {
        if !forceRefresh, let cachedManifest { return cachedManifest }
        guard let url = URL(string: "\(baseURL)/manifest.json") else {
            throw AddonError.invalidBaseURL
        }
        do {
            let manifest: AddonManifest = try await getJSON(url: url)
            guard !manifest.id.trimmingCharacters(in: .whitespaces).isEmpty else {
                throw AddonError.invalidManifest("Server responded, but not with a valid add-on manifest.")
            }
            guard manifest.isPlayable else {
                throw AddonError.invalidManifest("Add-on must declare a 'search' resource.")
            }
            cachedManifest = manifest
            return manifest
        } catch AddonError.httpStatus(404) {
            // Lenient fallback matching Android AddonClient: probe `/search?q=test` when manifest.json is absent.
            guard let probeURL = URL(string: "\(baseURL)/search?q=test") else {
                throw AddonError.invalidBaseURL
            }
            let _: AddonSearchResponse = try await getJSON(url: probeURL)
            let hostId = URL(string: baseURL)?.host ?? baseURL
            let synthetic = AddonManifest(
                id: hostId,
                name: hostId,
                version: nil,
                description: nil,
                resources: ["search", "stream"],
                searchMetadata: false
            )
            cachedManifest = synthetic
            return synthetic
        }
    }

    /// Searches raw `AddonTrack` entries with optional metadata hints and short TTL cache.
    public func searchTracks(
        query: String,
        title: String? = nil,
        artist: String? = nil,
        tier: String = "LOSSLESS"
    ) async throws -> [AddonTrack] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let manifest = try? await fetchManifest(forceRefresh: false)
        let effectiveQuality = preferredQuality ?? tier
        let cacheKey = "\(trimmed.lowercased())|\(effectiveQuality)|\((title ?? "").lowercased())|\((artist ?? "").lowercased())"
        if let cached = searchCache[cacheKey], Date() < cached.expiresAt {
            return cached.tracks
        }

        guard var components = URLComponents(string: "\(baseURL)/search") else {
            throw AddonError.invalidBaseURL
        }
        let negotiatedParams = Self.settingsFor(
            tier: tier,
            manifest: manifest,
            preferredQuality: preferredQuality,
            dolbyAtmos: tier.uppercased() == "ATMOS"
        )
        var items = [URLQueryItem(name: "q", value: trimmed)]
        if let rawTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines), !rawTitle.isEmpty {
            items.append(URLQueryItem(name: "title", value: String(rawTitle.prefix(Self.maxSearchHintLength))))
        }
        if let rawArtist = artist?.trimmingCharacters(in: .whitespacesAndNewlines), !rawArtist.isEmpty {
            items.append(URLQueryItem(name: "artist", value: String(rawArtist.prefix(Self.maxSearchHintLength))))
        }
        for (key, value) in negotiatedParams where !items.contains(where: { $0.name == key }) {
            items.append(URLQueryItem(name: key, value: value))
        }
        components.queryItems = items
        guard let url = components.url else { throw AddonError.invalidBaseURL }

        let response: AddonSearchResponse = try await getJSON(url: url)
        let now = Date()
        let expired = searchCache.compactMap { $0.value.expiresAt <= now ? $0.key : nil }
        for key in expired {
            searchCache.removeValue(forKey: key)
            searchCacheOrder.removeAll { $0 == key }
        }
        searchCache[cacheKey] = (now.addingTimeInterval(60), response.tracks)
        searchCacheOrder.removeAll { $0 == cacheKey }
        searchCacheOrder.append(cacheKey)
        while searchCacheOrder.count > Self.maxSearchCacheEntries {
            let evicted = searchCacheOrder.removeFirst()
            searchCache.removeValue(forKey: evicted)
        }
        return response.tracks
    }

    public func clearCache() {
        searchCache.removeAll()
        searchCacheOrder.removeAll()
    }

    public func search(query: String, configId: String, tier: String = "LOSSLESS") async throws -> [Song] {
        let tracks = try await searchTracks(query: query, tier: tier)
        return tracks.map { track in
            Song(
                videoId: "addon:\(configId):\(track.id)",
                title: track.title,
                artist: track.artist?.isEmpty == false ? (track.artist ?? "Unknown Artist") : "Unknown Artist",
                thumbnailURL: track.artwork.flatMap(URL.init(string:)).map { CleartextGuard.upgradingPublicHTTPToHTTPS($0) },
                durationSeconds: track.duration,
                albumName: track.album,
                sourceKind: .addon,
                codecName: Self.inferCodecName(
                    codec: track.format,
                    mimeType: nil,
                    url: track.streamURL.flatMap(URL.init(string:))
                ),
                sampleRateHz: track.sampleRate,
                bitDepth: track.bitDepth,
                bitrateKbps: track.bitrateKbps
            )
        }
    }

    public func resolveStream(
        trackId: String,
        tier: String = "LOSSLESS",
        addonName: String? = nil,
        artworkURL: URL? = nil
    ) async throws -> ResolvedStream {
        let trimmedTrackId = trackId.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasForbiddenTrackIdChars = trimmedTrackId.contains("/")
            || trimmedTrackId.contains("\\")
            || trimmedTrackId.contains("..")
            || trimmedTrackId.contains("%")
            || trimmedTrackId.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
        guard !trimmedTrackId.isEmpty,
              trimmedTrackId != ".",
              !hasForbiddenTrackIdChars,
              let encodedId = trimmedTrackId.addingPercentEncoding(withAllowedCharacters: Self.trackIdAllowedCharacters),
              var components = URLComponents(string: "\(baseURL)/stream/\(encodedId)") else {
            throw AddonError.invalidBaseURL
        }
        let manifest = try? await fetchManifest(forceRefresh: false)
        let negotiatedParams = Self.settingsFor(
            tier: tier,
            manifest: manifest,
            preferredQuality: preferredQuality,
            dolbyAtmos: tier.uppercased() == "ATMOS"
        )
        components.queryItems = negotiatedParams.map { URLQueryItem(name: $0.0, value: $0.1) }
        guard let url = components.url else { throw AddonError.invalidBaseURL }

        let response: AddonStreamResponse = try await getJSON(url: url)
        if let err = response.error, !err.isEmpty {
            throw AddonError.serverError(err)
        }
        if response.encrypted {
            throw AddonError.encryptedStream
        }
        guard let urlStr = response.url,
              let streamURL = URL(string: urlStr),
              ModuleSandboxPolicy.isAllowedURL(streamURL, allowPrivateLAN: allowPrivateLAN) else {
            throw AddonError.invalidBaseURL
        }

        let headers = Self.sanitizeStreamHeaders(response.headers ?? [:])
        return try await buildVerifiedResolvedStream(
            streamURL: streamURL,
            headers: headers,
            declaredCodec: response.codec ?? response.container,
            declaredMimeType: response.mimeType,
            declaredSampleRate: response.sampleRate,
            declaredBitDepth: response.bitDepth,
            declaredBitrateKbps: response.bitrateKbps,
            addonName: addonName ?? manifest?.name,
            resolvedArtworkURL: artworkURL
        )
    }

    /// Direct Source Stream lookup: searches this addon using `TrackMatcher.queries(for:)`,
    /// ranks candidates with `TrackMatcher`, and resolves the top candidate (either via inline `streamURL` or `/stream/{id}`).
    public func resolveDirectStream(
        for target: TrackMatcher.Target,
        addonName: String,
        tier: String = "LOSSLESS"
    ) async -> ResolvedStream? {
        if let quietUntil, ContinuousClock.now < quietUntil { return nil }
        let queries = TrackMatcher.queries(for: target)
        guard !queries.isEmpty else { return nil }

        var allTracks: [AddonTrack] = []
        var seenIds = Set<String>()

        for query in queries.prefix(2) {
            if Task.isCancelled { return nil }
            guard let tracks = try? await searchTracks(
                query: query,
                title: target.title,
                artist: target.artist,
                tier: tier
            ) else {
                continue
            }
            for track in tracks where !track.id.isEmpty && seenIds.insert(track.id).inserted {
                allTracks.append(track)
            }
            // Stop issuing fallback queries as soon as we have a confident match
            let candidates = allTracks.map(Self.makeCandidate)
            if !TrackMatcher.ranked(candidates: candidates, target: target).isEmpty {
                break
            }
        }

        let tracksById = Dictionary(uniqueKeysWithValues: allTracks.map { ($0.id, $0) })
        let rankedCandidates = TrackMatcher.ranked(
            candidates: allTracks.map(Self.makeCandidate),
            target: target
        )
        guard !rankedCandidates.isEmpty else { return nil }

        for candidate in rankedCandidates.prefix(3) {
            if Task.isCancelled { return nil }
            guard let track = tracksById[candidate.id] else { continue }

            // Fast path: inline streamURL on the search track
            if let inlineStr = track.streamURL,
               let inlineURL = URL(string: inlineStr),
               ModuleSandboxPolicy.isAllowedURL(inlineURL, allowPrivateLAN: allowPrivateLAN) {
                if let verified = try? await buildVerifiedResolvedStream(
                    streamURL: inlineURL,
                    headers: [:],
                    declaredCodec: track.format,
                    declaredMimeType: nil,
                    declaredSampleRate: track.sampleRate,
                    declaredBitDepth: track.bitDepth,
                    declaredBitrateKbps: track.bitrateKbps,
                    addonName: addonName
                ) {
                    return verified
                }
            }

            // Standard path: /stream/{id}
            if let resolved = try? await resolveStream(trackId: track.id, tier: tier, addonName: addonName) {
                return resolved
            }
        }
        return nil
    }
}
