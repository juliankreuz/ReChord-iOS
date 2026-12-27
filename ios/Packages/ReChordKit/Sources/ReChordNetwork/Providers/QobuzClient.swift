import CryptoKit
import Foundation
import Observation
import ReChordCore

// MARK: - Qobuz Redirect Security Delegate

/// Blocks HTTPS -> HTTP downgrades and strips Qobuz auth headers whenever a redirect leaves
/// `www.qobuz.com` or `play.qobuz.com`.
private final class QobuzRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private static let allowedAuthHosts: Set<String> = ["www.qobuz.com", "play.qobuz.com"]

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let nextURL = request.url,
              nextURL.scheme?.lowercased() == "https" else {
            completionHandler(nil)
            return
        }
        let nextHost = nextURL.host?.lowercased() ?? ""
        if Self.allowedAuthHosts.contains(nextHost) {
            completionHandler(request)
            return
        }
        var sanitized = request
        sanitized.setValue(nil, forHTTPHeaderField: "X-User-Auth-Token")
        sanitized.setValue(nil, forHTTPHeaderField: "X-App-Id")
        sanitized.setValue(nil, forHTTPHeaderField: "Authorization")
        completionHandler(sanitized)
    }
}

// MARK: - Qobuz API Client Actor

public actor QobuzClient {
    public static let shared = QobuzClient()

    private static let apiBase = "https://www.qobuz.com/api.json/0.2"
    private static let searchTTL: TimeInterval = 5 * 60
    private static let streamTTL: TimeInterval = 2 * 60
    private static let maxCachedSearches = 64
    private static let maxCachedStreams = 64

    private struct TimedValue<T> {
        let value: T
        let expiresAt: Date
    }

    private let session: URLSession
    private let ownsSession: Bool
    private let keychain: KeychainStore
    private let nowSec: @Sendable () -> Int64
    private let bundleExtractor: @Sendable (String?) async throws -> QobuzAppCredentials

    private var cachedCredentials: QobuzAppCredentials?
    private var searchCache: [String: TimedValue<[QobuzTrack]>] = [:]
    private var streamCache: [String: TimedValue<QobuzFileUrlResponse>] = [:]

    public static let keychainAccountToken = "qobuz.user_auth_token"
    public static let keychainAccountAppId = "qobuz.app_id"
    public static let keychainAccountAppSecret = "qobuz.app_secret"
    public static let keychainAccountCustomAppId = "qobuz.custom_app_id"
    public static let keychainAccountCustomAppSecret = "qobuz.custom_app_secret"

    public init(
        session: URLSession? = nil,
        keychain: KeychainStore = KeychainStore(),
        nowSec: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970) },
        bundleExtractor: (@Sendable (String?) async throws -> QobuzAppCredentials)? = nil
    ) {
        let resolvedSession: URLSession
        if let session {
            resolvedSession = session
            self.ownsSession = false
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.httpShouldSetCookies = false
            config.httpCookieStorage = nil
            config.urlCache = nil
            config.timeoutIntervalForRequest = 12
            config.timeoutIntervalForResource = 20
            resolvedSession = URLSession(
                configuration: config,
                delegate: QobuzRedirectDelegate(),
                delegateQueue: nil
            )
            self.ownsSession = true
        }
        self.session = resolvedSession
        self.keychain = keychain
        self.nowSec = nowSec
        if let bundleExtractor {
            self.bundleExtractor = bundleExtractor
        } else {
            self.bundleExtractor = { token in
                try await QobuzBundleExtractor.extract(session: resolvedSession, userAuthToken: token)
            }
        }
    }

    deinit {
        if ownsSession {
            session.finishTasksAndInvalidate()
        }
    }

    /// Sanitizes tokens captured from WebView/JS or pasted manually: strips whitespace
    /// and surrounding/escaped quotes, and rejects empty or `"null"` / `"undefined"`.
    public static func normalizeAuthToken(_ raw: String?) -> String? {
        guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for _ in 0..<2 {
            cleaned = cleaned.replacingOccurrences(of: "\\\"", with: "\"")
            if cleaned.hasPrefix("\"") && cleaned.hasSuffix("\"") && cleaned.count >= 2 {
                cleaned = String(cleaned.dropFirst().dropLast())
            }
            if cleaned.hasPrefix("'") && cleaned.hasSuffix("'") && cleaned.count >= 2 {
                cleaned = String(cleaned.dropFirst().dropLast())
            }
            cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !cleaned.isEmpty else { return nil }
        let lower = cleaned.lowercased()
        if lower == "null" || lower == "undefined" { return nil }
        if cleaned.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
            return nil
        }
        return cleaned
    }

    public static func parseApiErrorMessage(_ body: String) -> String? {
        guard !body.isEmpty,
              let data = body.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let msg = obj["message"] as? String else {
            return nil
        }
        let trimmed = msg.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public static func isGeoBlockedResponse(statusCode: Int, body: String, apiMessage: String?) -> Bool {
        if statusCode == 451 { return true }
        let combined = "\(apiMessage ?? "") \(body)".lowercased()
        return combined.contains("not available in your country")
            || combined.contains("unavailable in your country")
            || combined.contains("not yet available in your country")
            || combined.contains("not available in your region")
            || combined.contains("country not supported")
            || combined.contains("geo-block")
            || combined.contains("geoblock")
    }

    /// Ranks Qobuz candidates against a target track using `TrackMatcher`, preferring Hi-Res
    /// and matching explicit/clean parity and exact ISRC when available.
    public static func pickBestTrack(
        candidates: [QobuzTrack],
        title: String,
        artist: String,
        albumName: String? = nil,
        durationSeconds: Double? = nil,
        isExplicit: Bool? = nil,
        isrc: String? = nil
    ) -> QobuzTrack? {
        let streamable = candidates.filter { $0.id > 0 && !$0.title.isEmpty && $0.streamable }
        guard !streamable.isEmpty else { return nil }

        // Exact ISRC match takes precedence (preferring highest bit depth / sample rate).
        if let cleanIsrc = isrc?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
           !cleanIsrc.isEmpty {
            let isrcMatches = streamable.filter {
                $0.isrc?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == cleanIsrc
            }
            if !isrcMatches.isEmpty {
                return highestQualityTrack(in: isrcMatches)
            }
        }

        let target = TrackMatcher.Target(
            title: title,
            artist: artist,
            albumName: albumName,
            durationSeconds: durationSeconds.flatMap { ($0.isFinite && $0 > 0) ? Int($0.rounded()) : nil }
        )

        func scoreBucket(_ pool: [QobuzTrack]) -> QobuzTrack? {
            let mapped = pool.map { track in
                TrackMatcher.Candidate(
                    id: String(track.id),
                    title: track.fullTitle,
                    artist: track.bestArtist,
                    albumName: track.album?.title,
                    durationSeconds: track.duration > 0 ? track.duration : nil
                )
            }
            guard let best = TrackMatcher.best(candidates: mapped, target: target),
                  let bestTrack = pool.first(where: { String($0.id) == best.id }) else {
                return nil
            }
            // If multiple versions tie on metadata (e.g. CD 16-bit vs Hi-Res 24-bit/192 kHz),
            // pick the highest-resolution version with matching explicit parity.
            let siblings = pool.filter {
                $0.fullTitle.caseInsensitiveCompare(bestTrack.fullTitle) == .orderedSame
                    && $0.bestArtist.caseInsensitiveCompare(bestTrack.bestArtist) == .orderedSame
                    && abs($0.duration - bestTrack.duration) <= 3
            }
            return highestQualityTrack(in: siblings.isEmpty ? [bestTrack] : siblings)
        }

        if let isExplicit {
            let parityPool = streamable.filter { $0.parentalWarning == isExplicit }
            if let matched = scoreBucket(parityPool) {
                return matched
            }
        }
        return scoreBucket(streamable)
    }

    private static func highestQualityTrack(in tracks: [QobuzTrack]) -> QobuzTrack? {
        tracks.max { lhs, rhs in
            let lhsRank = (lhs.isHiRes ? 1_000_000 : 0)
                + (lhs.maximumBitDepth ?? 16) * 10_000
                + Int((lhs.maximumSamplingRate ?? 44.1) * 10)
            let rhsRank = (rhs.isHiRes ? 1_000_000 : 0)
                + (rhs.maximumBitDepth ?? 16) * 10_000
                + Int((rhs.maximumSamplingRate ?? 44.1) * 10)
            return lhsRank < rhsRank
        }
    }

    public func clearCaches() {
        searchCache.removeAll()
        streamCache.removeAll()
        cachedCredentials = nil
    }

    public func ensureAppCredentials(
        forceRefresh: Bool = false,
        customAppId: String? = nil,
        customAppSecret: String? = nil,
        userAuthToken: String? = nil,
        allowSavedCustomOverride: Bool = true
    ) async throws -> QobuzAppCredentials {
        let cleanId = customAppId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cleanSecret = customAppSecret?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !cleanId.isEmpty && !cleanSecret.isEmpty {
            return QobuzAppCredentials(appId: cleanId, appSecret: cleanSecret)
        }
        if !forceRefresh {
            if allowSavedCustomOverride, let custom = loadCustomAppCredentialsFromKeychain() {
                return custom
            }
            if let cached = cachedCredentials {
                return cached
            }
            if let stored = loadAppCredentialsFromKeychain() {
                cachedCredentials = stored
                return stored
            }
        }
        let token = Self.normalizeAuthToken(userAuthToken) ?? loadTokenFromKeychain()
        let extracted = try await bundleExtractor(token)
        saveAppCredentialsToKeychain(extracted)
        return extracted
    }

    public func verifySession(
        userAuthToken: String,
        customAppId: String? = nil,
        customAppSecret: String? = nil,
        userId: String? = nil,
        hintAppId: String? = nil
    ) async throws -> QobuzUser {
        guard let cleanToken = Self.normalizeAuthToken(userAuthToken) else {
            throw QobuzError.invalidAuthToken
        }

        let resolvedAppId: String
        let manualId = customAppId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let manualSecret = customAppSecret?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cleanHintId = hintAppId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let fallbackAppId: String? = {
            if !manualId.isEmpty { return manualId }
            if !cleanHintId.isEmpty { return cleanHintId }
            return loadAppCredentialsFromKeychain()?.appId
        }()

        // Only skip auto-extraction when the user supplied a complete manual override pair;
        // otherwise extract and cache appId + appSecret while VPN / sign-in network is active.
        if !manualId.isEmpty && !manualSecret.isEmpty {
            resolvedAppId = manualId
        } else {
            do {
                resolvedAppId = try await ensureAppCredentials(
                    userAuthToken: cleanToken,
                    allowSavedCustomOverride: false
                ).appId
            } catch is CancellationError {
                throw CancellationError()
            } catch let geo as QobuzError {
                if case .geoBlocked = geo { throw geo }
                if let fallbackAppId {
                    resolvedAppId = fallbackAppId
                } else {
                    throw geo
                }
            } catch {
                if Task.isCancelled || (error as? URLError)?.code == .cancelled {
                    throw CancellationError()
                }
                if let fallbackAppId {
                    resolvedAppId = fallbackAppId
                } else {
                    throw QobuzError.bundleExtractionFailed(
                        "Could not determine Qobuz app ID. Try signing in again."
                    )
                }
            }
        }

        var components = URLComponents(string: "\(Self.apiBase)/user/get")!
        if let userId = userId?.trimmingCharacters(in: .whitespacesAndNewlines), !userId.isEmpty {
            components.queryItems = [URLQueryItem(name: "user_id", value: userId)]
        }
        guard let url = components.url else {
            throw QobuzError.networkError("Invalid Qobuz user/get URL")
        }

        var request = URLRequest(url: url)
        request.setValue(resolvedAppId, forHTTPHeaderField: "X-App-Id")
        request.setValue(cleanToken, forHTTPHeaderField: "X-User-Auth-Token")
        request.setValue(QobuzBundleExtractor.desktopUserAgent, forHTTPHeaderField: "User-Agent")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if Task.isCancelled || (error as? URLError)?.code == .cancelled {
                throw CancellationError()
            }
            throw error
        }
        guard let http = response as? HTTPURLResponse else {
            throw QobuzError.networkError("Invalid response from Qobuz")
        }
        let body = String(data: data, encoding: .utf8) ?? ""
        if http.statusCode == 200 {
            return try JSONDecoder().decode(QobuzUser.self, from: data)
        }
        let apiMessage = Self.parseApiErrorMessage(body)
        if Self.isGeoBlockedResponse(statusCode: http.statusCode, body: body, apiMessage: apiMessage) {
            throw QobuzError.geoBlocked(
                apiMessage ?? "Qobuz is unavailable in this region (HTTP \(http.statusCode)). A VPN may be required."
            )
        }
        if http.statusCode == 401 || http.statusCode == 403 {
            throw QobuzError.authExpired(
                apiMessage ?? "Qobuz session expired or token is invalid (HTTP \(http.statusCode))"
            )
        }
        throw QobuzError.networkError(apiMessage ?? "Qobuz account check failed (HTTP \(http.statusCode))")
    }

    public func searchTracks(query: String, limit: Int = 25, tokenOverride: String? = nil) async throws -> [QobuzTrack] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let clampedLimit = max(1, min(50, limit))
        let cacheKey = "\(trimmed.lowercased())|\(clampedLimit)"
        let now = Date()
        if let cached = searchCache[cacheKey], cached.expiresAt > now {
            return cached.value
        }

        guard let token = Self.normalizeAuthToken(tokenOverride) ?? loadTokenFromKeychain() else {
            throw QobuzError.notSignedIn
        }
        let creds = try await ensureAppCredentials(userAuthToken: token)

        var components = URLComponents(string: "\(Self.apiBase)/track/search")!
        components.queryItems = [
            URLQueryItem(name: "query", value: trimmed),
            URLQueryItem(name: "limit", value: String(clampedLimit)),
        ]
        guard let url = components.url else { return [] }

        var request = URLRequest(url: url)
        request.setValue(creds.appId, forHTTPHeaderField: "X-App-Id")
        request.setValue(token, forHTTPHeaderField: "X-User-Auth-Token")
        request.setValue(QobuzBundleExtractor.desktopUserAgent, forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw QobuzError.networkError("Invalid Qobuz search response")
        }
        let body = String(data: data, encoding: .utf8) ?? ""
        if http.statusCode == 200 {
            let parsed = try JSONDecoder().decode(QobuzTrackSearchResponse.self, from: data)
            let items = parsed.tracks?.items ?? []
            if searchCache.count >= Self.maxCachedSearches {
                searchCache.removeAll()
            }
            searchCache[cacheKey] = TimedValue(value: items, expiresAt: now.addingTimeInterval(Self.searchTTL))
            return items
        }
        let apiMessage = Self.parseApiErrorMessage(body)
        if Self.isGeoBlockedResponse(statusCode: http.statusCode, body: body, apiMessage: apiMessage) {
            throw QobuzError.geoBlocked(apiMessage ?? "Qobuz unavailable in this region")
        }
        if http.statusCode == 401 {
            throw QobuzError.authExpired(apiMessage ?? "Qobuz session expired (HTTP 401)")
        }
        throw QobuzError.networkError(apiMessage ?? "Qobuz search failed (HTTP \(http.statusCode))")
    }

    /// Resolves the highest non-preview stream URL starting at `requestedTier`,
    /// stepping down `27 -> 7 -> 6 -> 5` if a higher tier returns a 30s sample,
    /// and refreshing bundle credentials once on HTTP 400 signature rejection.
    public func getTrackFileUrl(
        trackId: String,
        requestedTier: QobuzQualityTier = .hiRes192,
        tokenOverride: String? = nil
    ) async throws -> QobuzFileUrlResponse? {
        let cleanTrackId = trackId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTrackId.isEmpty else { return nil }

        let cacheKey = "\(cleanTrackId)|\(requestedTier.formatId)"
        let now = Date()
        if let cached = streamCache[cacheKey], cached.expiresAt > now {
            return cached.value
        }

        guard let token = Self.normalizeAuthToken(tokenOverride) ?? loadTokenFromKeychain() else {
            throw QobuzError.notSignedIn
        }
        var creds = try await ensureAppCredentials(userAuthToken: token)
        var refreshedBundle = false

        for tier in QobuzQualityTier.fallbackLadder(startingAt: requestedTier) {
            try Task.checkCancellation()
            let response: QobuzFileUrlResponse?
            do {
                response = try await requestFileUrl(
                    trackId: cleanTrackId,
                    formatId: tier.formatId,
                    userAuthToken: token,
                    creds: creds
                )
            } catch let err as QobuzError {
                if case .invalidSignature = err, !refreshedBundle {
                    refreshedBundle = true
                    creds = try await ensureAppCredentials(forceRefresh: true, userAuthToken: token)
                    response = try await requestFileUrl(
                        trackId: cleanTrackId,
                        formatId: tier.formatId,
                        userAuthToken: token,
                        creds: creds
                    )
                } else {
                    throw err
                }
            }

            if let response, !response.url.isEmpty, !response.isPreviewOrRestricted {
                if streamCache.count >= Self.maxCachedStreams {
                    streamCache.removeAll()
                }
                streamCache[cacheKey] = TimedValue(value: response, expiresAt: now.addingTimeInterval(Self.streamTTL))
                return response
            }
        }
        return nil
    }

    private func requestFileUrl(
        trackId: String,
        formatId: Int,
        userAuthToken: String,
        creds: QobuzAppCredentials
    ) async throws -> QobuzFileUrlResponse? {
        let ts = String(nowSec())
        let sig = QobuzBundleExtractor.signGetFileUrl(
            trackId: trackId,
            formatId: formatId,
            requestTs: ts,
            appSecret: creds.appSecret
        )
        var components = URLComponents(string: "\(Self.apiBase)/track/getFileUrl")!
        components.queryItems = [
            URLQueryItem(name: "track_id", value: trackId),
            URLQueryItem(name: "format_id", value: String(formatId)),
            URLQueryItem(name: "intent", value: "stream"),
            URLQueryItem(name: "request_ts", value: ts),
            URLQueryItem(name: "request_sig", value: sig),
        ]
        guard let url = components.url else { return nil }

        var request = URLRequest(url: url)
        request.setValue(creds.appId, forHTTPHeaderField: "X-App-Id")
        request.setValue(userAuthToken, forHTTPHeaderField: "X-User-Auth-Token")
        request.setValue(QobuzBundleExtractor.desktopUserAgent, forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw QobuzError.networkError("Invalid Qobuz stream response")
        }
        let body = String(data: data, encoding: .utf8) ?? ""
        switch http.statusCode {
        case 200:
            return try JSONDecoder().decode(QobuzFileUrlResponse.self, from: data)
        case 400:
            throw QobuzError.invalidSignature("Qobuz rejected request signature (HTTP 400)")
        case 402, 404:
            return nil
        default:
            let apiMessage = Self.parseApiErrorMessage(body)
            if Self.isGeoBlockedResponse(statusCode: http.statusCode, body: body, apiMessage: apiMessage) {
                throw QobuzError.geoBlocked(apiMessage ?? "Qobuz stream blocked in this region")
            }
            if http.statusCode == 401 {
                throw QobuzError.authExpired(apiMessage ?? "Qobuz session expired (HTTP 401)")
            }
            throw QobuzError.networkError(apiMessage ?? "Qobuz stream failed (HTTP \(http.statusCode))")
        }
    }

    /// Fetches a public or private Qobuz playlist via `/api.json/0.2/playlist/get`, paginating
    /// 100 tracks per request up to 5,000 tracks (matching Android `QobuzClient.fetchPlaylist` #150).
    public func fetchPlaylist(
        playlistId: String,
        tokenOverride: String? = nil
    ) async throws -> QobuzPlaylistFetchResult {
        let cleanId = playlistId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty, cleanId.count <= 20, cleanId.allSatisfy(\.isASCII), cleanId.allSatisfy(\.isNumber) else {
            throw QobuzError.networkError("Invalid Qobuz playlist ID.")
        }

        let token = Self.normalizeAuthToken(tokenOverride) ?? loadTokenFromKeychain()
        let creds = try await ensureAppCredentials(userAuthToken: token)

        let pageSize = 100
        let maxPages = 50
        let maxTracks = 5_000
        var offset = 0
        var pagesFetched = 0
        var totalExpected: Int? = nil
        var partial = false
        var title: String?
        var coverUrl: String?
        var tracks: [QobuzTrack] = []

        while pagesFetched < maxPages && tracks.count < maxTracks && (totalExpected.map { offset < $0 } ?? true) {
            try Task.checkCancellation()
            pagesFetched += 1

            var components = URLComponents(string: "\(Self.apiBase)/playlist/get")!
            components.queryItems = [
                URLQueryItem(name: "playlist_id", value: cleanId),
                URLQueryItem(name: "extra", value: "tracks"),
                URLQueryItem(name: "limit", value: String(pageSize)),
                URLQueryItem(name: "offset", value: String(offset)),
                URLQueryItem(name: "app_id", value: creds.appId),
            ]
            guard let url = components.url else {
                throw QobuzError.networkError("Invalid Qobuz playlist URL.")
            }

            var request = URLRequest(url: url)
            request.setValue(creds.appId, forHTTPHeaderField: "X-App-Id")
            if let token {
                request.setValue(token, forHTTPHeaderField: "X-User-Auth-Token")
            }
            request.setValue(QobuzBundleExtractor.desktopUserAgent, forHTTPHeaderField: "User-Agent")
            request.setValue("application/json", forHTTPHeaderField: "Accept")

            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await session.data(for: request)
            } catch {
                if error is CancellationError || (error as? URLError)?.code == .cancelled || Task.isCancelled {
                    throw CancellationError()
                }
                if offset > 0 && !tracks.isEmpty {
                    partial = true
                    break
                }
                throw error
            }
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse else {
                if offset > 0 && !tracks.isEmpty {
                    partial = true
                    break
                }
                throw QobuzError.networkError("Invalid Qobuz playlist response.")
            }

            let body = String(data: data, encoding: .utf8) ?? ""
            if !(200...299).contains(http.statusCode) {
                let apiMessage = Self.parseApiErrorMessage(body)
                if Self.isGeoBlockedResponse(statusCode: http.statusCode, body: body, apiMessage: apiMessage) {
                    throw QobuzError.geoBlocked(apiMessage ?? "Qobuz is blocked in this region.")
                }
                if offset > 0 && !tracks.isEmpty {
                    partial = true
                    break
                }
                if http.statusCode == 401 || http.statusCode == 403 || http.statusCode == 404 {
                    let msg = token == nil
                        ? "This Qobuz playlist is private or unavailable. Sign in to Qobuz in Settings or make the playlist public."
                        : "This Qobuz playlist is unavailable or your Qobuz session expired."
                    throw QobuzError.networkError(msg)
                }
                throw QobuzError.networkError(apiMessage ?? "Qobuz playlist unavailable (HTTP \(http.statusCode)).")
            }

            let decoded: QobuzPlaylistResponse
            do {
                decoded = try JSONDecoder().decode(QobuzPlaylistResponse.self, from: data)
            } catch {
                if offset > 0 && !tracks.isEmpty {
                    partial = true
                    break
                }
                throw error
            }
            if offset == 0 {
                if let name = decoded.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                    title = name
                }
                let rawCover = decoded.images300?.first(where: { !$0.isEmpty })
                    ?? decoded.imageRectangle?.first(where: { !$0.isEmpty })
                coverUrl = rawCover.map { raw in
                    URL(string: raw).map { CleartextGuard.upgradingPublicHTTPToHTTPS($0).absoluteString } ?? raw
                }
            }
            let declaredTotal = decoded.tracks?.total ?? decoded.tracksCount ?? 0
            if declaredTotal > 0 {
                totalExpected = declaredTotal
            }
            let pageItems = decoded.tracks?.items ?? []
            if pageItems.isEmpty {
                if let expected = totalExpected, expected > tracks.count {
                    partial = true
                }
                break
            }
            for item in pageItems where !item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if tracks.count >= maxTracks {
                    partial = true
                    break
                }
                tracks.append(item)
            }
            offset += pageItems.count
            if let expected = totalExpected {
                if offset >= expected {
                    break
                }
            } else if pageItems.count < pageSize {
                break
            }
            if pagesFetched >= maxPages, totalExpected.map({ offset < $0 }) ?? (pageItems.count == pageSize) {
                partial = true
            }
        }

        guard !tracks.isEmpty else {
            throw QobuzError.networkError("No readable tracks in this Qobuz playlist.")
        }

        return QobuzPlaylistFetchResult(
            title: title ?? "Qobuz",
            coverUrl: coverUrl,
            tracks: tracks,
            partial: partial
        )
    }

    private func loadTokenFromKeychain() -> String? {
        Self.normalizeAuthToken(try? keychain.string(forAccount: Self.keychainAccountToken))
    }

    private func loadCustomAppCredentialsFromKeychain() -> QobuzAppCredentials? {
        guard let id = try? keychain.string(forAccount: Self.keychainAccountCustomAppId),
              let secret = try? keychain.string(forAccount: Self.keychainAccountCustomAppSecret),
              !id.isEmpty, !secret.isEmpty else {
            return nil
        }
        return QobuzAppCredentials(appId: id, appSecret: secret)
    }

    private func loadAppCredentialsFromKeychain() -> QobuzAppCredentials? {
        guard let id = try? keychain.string(forAccount: Self.keychainAccountAppId),
              let secret = try? keychain.string(forAccount: Self.keychainAccountAppSecret),
              !id.isEmpty, !secret.isEmpty else {
            return nil
        }
        return QobuzAppCredentials(appId: id, appSecret: secret)
    }

    private func saveAppCredentialsToKeychain(_ creds: QobuzAppCredentials) {
        cachedCredentials = creds
        try? keychain.setString(creds.appId, forAccount: Self.keychainAccountAppId)
        try? keychain.setString(creds.appSecret, forAccount: Self.keychainAccountAppSecret)
    }
}
