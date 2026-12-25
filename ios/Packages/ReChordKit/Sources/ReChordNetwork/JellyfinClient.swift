// ReChordNetwork — Jellyfin music server client, origin-pinned auth, and observable store (v1.32.0 parity).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Observation
import ReChordCore

// MARK: - Errors

public enum JellyfinError: LocalizedError, Sendable, Equatable {
    case invalidServerURL
    case usernameRequired
    case invalidCredentials
    case accessDenied
    case sessionExpired
    case httpError(Int)
    case responseTooLarge
    case invalidResponse(String)

    public var errorDescription: String? {
        switch self {
        case .invalidServerURL:
            return "Enter a valid Jellyfin server URL"
        case .usernameRequired:
            return "Username is required"
        case .invalidCredentials:
            return "Invalid username or password"
        case .accessDenied:
            return "Access denied by Jellyfin server"
        case .sessionExpired:
            return "Session expired — sign in again in Sources"
        case .httpError(let code):
            return "Failed to reach Jellyfin (HTTP \(code))"
        case .responseTooLarge:
            return "Jellyfin response exceeded the maximum allowed size"
        case .invalidResponse(let detail):
            return detail
        }
    }
}

// MARK: - Models

public struct JellyfinAuthSession: Sendable, Equatable {
    public let accessToken: String
    public let userId: String
    public let userName: String
    public let serverName: String?

    public init(accessToken: String, userId: String, userName: String, serverName: String?) {
        self.accessToken = accessToken
        self.userId = userId
        self.userName = userName
        self.serverName = serverName
    }
}

public struct JellyfinPlaylist: Identifiable, Sendable, Hashable {
    public let id: String
    public let name: String
    public let trackCount: Int
    public let thumbnailURL: URL?

    public init(id: String, name: String, trackCount: Int, thumbnailURL: URL?) {
        self.id = id
        self.name = name
        self.trackCount = trackCount
        self.thumbnailURL = thumbnailURL
    }
}

// MARK: - Pure Config & URL Helpers (JellyfinConfig.kt parity)

public enum JellyfinConfig: Sendable {
    public static let sourceName = "Jellyfin"
    public static let browseId = "JELLYFIN"
    public static let ticksPerSecond: Int64 = 10_000_000
    public static let defaultClientName = "ReChord"
    public static let defaultDeviceName = "iOS"

    /// Trims whitespace and strips trailing slashes while preserving base paths (e.g. `/jellyfin`).
    public static func normalizeURL(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        return trimmed
    }

    /// Parses `(host, effectivePort)` for an `http://` or `https://` URL, rejecting embedded credentials.
    public static func hostPortOf(_ raw: String) -> (host: String, port: Int)? {
        let normalized = normalizeURL(raw)
        guard !normalized.isEmpty,
              let components = URLComponents(string: normalized),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return nil
        }
        // Reject embedded userinfo (`https://user:pass@host`) to prevent credential smuggling.
        if components.user != nil || components.password != nil {
            return nil
        }
        guard let rawHost = components.host?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawHost.isEmpty else {
            return nil
        }
        let host = rawHost
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            .lowercased()
        guard !host.isEmpty else { return nil }
        let port = components.port ?? (scheme == "https" ? 443 : 80)
        guard (1...65_535).contains(port) else { return nil }
        return (host, port)
    }

    /// Normalized `scheme://host:port` origin used to bind session tokens safely.
    public static func originOf(_ raw: String) -> String? {
        let normalized = normalizeURL(raw)
        let lower = normalized.lowercased()
        let isHttps: Bool
        if lower.hasPrefix("https://") {
            isHttps = true
        } else if lower.hasPrefix("http://") {
            isHttps = false
        } else {
            return nil
        }
        guard let (host, port) = hostPortOf(normalized) else { return nil }
        return "\(isHttps ? "https" : "http")://\(host):\(port)"
    }

    public static func originOf(_ url: URL) -> String? {
        originOf(url.absoluteString)
    }

    /// True when `raw` is a valid HTTP/HTTPS Jellyfin base URL with no embedded userinfo, query, or fragment
    /// and allowed by `CleartextGuard` (HTTPS or private/LAN/Tailscale/loopback HTTP).
    public static func hasValidServerURL(_ raw: String) -> Bool {
        let normalized = normalizeURL(raw)
        guard let components = URLComponents(string: normalized),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              components.user == nil,
              components.password == nil,
              components.query == nil,
              components.fragment == nil,
              let url = components.url,
              CleartextGuard.isAllowed(url) else {
            return false
        }
        return hostPortOf(normalized) != nil
    }

    public static func isConfigured(url: String, userId: String, token: String) -> Bool {
        hasValidServerURL(url)
            && !userId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public static func isSameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
        guard let lOrigin = originOf(lhs), let rOrigin = originOf(rhs) else { return false }
        return lOrigin == rOrigin
    }

    /// Whether `savedOrigin` authorizes `url`. Matches exact `scheme://host:port`
    /// origins and legacy scheme-less `"host:port"` entries saved before v1.32.0.
    public static func matchesSavedOrigin(_ url: String, savedOrigin: String?) -> Bool {
        guard let current = originOf(url) else { return false }
        let saved = savedOrigin?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !saved.isEmpty else { return false }
        if saved.caseInsensitiveCompare(current) == .orderedSame { return true }
        if saved.contains("://") { return false }
        guard let (host, port) = hostPortOf(url) else { return false }
        let legacy = "\(host):\(port)"
        return saved.caseInsensitiveCompare(legacy) == .orderedSame
    }

    public static func idFor(itemId: String) -> String {
        "jellyfin:\(itemId.trimmingCharacters(in: .whitespacesAndNewlines))"
    }

    public static func isJellyfinId(_ videoId: String) -> Bool {
        videoId.hasPrefix("jellyfin:")
    }

    public static func itemIdOf(_ videoId: String) -> String? {
        guard isJellyfinId(videoId) else { return nil }
        let stripped = String(videoId.dropFirst("jellyfin:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        return stripped.isEmpty ? nil : stripped
    }

    /// Direct original-file stream endpoint (`static=true`). Never puts credentials in the URL.
    public static func streamURL(baseURL: String, itemId: String, container: String? = nil) -> URL? {
        guard hasValidServerURL(baseURL) else { return nil }
        let base = normalizeURL(baseURL)
        let cleanId = itemId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty else { return nil }
        let encodedId = encodePathSegment(cleanId)
        var urlString = "\(base)/Audio/\(encodedId)/stream?static=true"
        if let container = container?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !container.isEmpty {
            urlString += "&container=\(encodeQueryValue(container))"
        }
        return URL(string: urlString)
    }

    /// Primary artwork endpoint for an item or album. Never puts credentials in the URL.
    public static func imageURL(
        baseURL: String,
        itemId: String,
        tag: String? = nil,
        maxSize: Int = 800
    ) -> URL? {
        guard hasValidServerURL(baseURL) else { return nil }
        let base = normalizeURL(baseURL)
        let cleanId = itemId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty else { return nil }
        let encodedId = encodePathSegment(cleanId)
        let clampedSize = max(64, min(2048, maxSize))
        var urlString = "\(base)/Items/\(encodedId)/Images/Primary?maxWidth=\(clampedSize)&maxHeight=\(clampedSize)&quality=90"
        if let tag = tag?.trimmingCharacters(in: .whitespacesAndNewlines), !tag.isEmpty {
            urlString += "&tag=\(encodeQueryValue(tag))"
        }
        return URL(string: urlString)
    }

    /// Formats the Jellyfin `MediaBrowser` `Authorization` header while stripping quotes and CRLF.
    public static func authorizationHeader(
        deviceId: String,
        token: String? = nil,
        version: String = ReChordVersion.marketingVersion,
        clientName: String = defaultClientName,
        deviceName: String = defaultDeviceName
    ) -> String {
        func clean(_ value: String) -> String {
            value
                .replacingOccurrences(of: "\"", with: "")
                .replacingOccurrences(of: "\r", with: "")
                .replacingOccurrences(of: "\n", with: "")
        }
        var header = "MediaBrowser Client=\"\(clean(clientName))\", Device=\"\(clean(deviceName))\", DeviceId=\"\(clean(deviceId))\", Version=\"\(clean(version))\""
        if let token {
            let cleanedToken = clean(token).trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanedToken.isEmpty {
                header += ", Token=\"\(cleanedToken)\""
            }
        }
        return header
    }

    public static func durationSeconds(fromTicks runTimeTicks: Int64?) -> Double? {
        guard let ticks = runTimeTicks, ticks > 0 else { return nil }
        let seconds = Double(ticks) / Double(ticksPerSecond)
        return (seconds.isFinite && seconds > 0) ? seconds : nil
    }

    public static func formatDurationFromTicks(_ runTimeTicks: Int64?) -> String? {
        guard let ticks = runTimeTicks, ticks > 0 else { return nil }
        let totalSeconds = ticks / ticksPerSecond
        guard totalSeconds > 0 else { return nil }
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        if hours > 0 {
            return String(format: "%lld:%02lld:%02lld", hours, minutes, seconds)
        }
        return String(format: "%lld:%02lld", minutes, seconds)
    }

    /// Maps Jellyfin Audio item fields into a `Song` with `sourceKind: .jellyfin`.
    public static func songFromFields(
        baseURL: String,
        itemId: String,
        title: String,
        artist: String,
        albumName: String?,
        albumArtist: String?,
        runTimeTicks: Int64?,
        primaryImageTag: String?,
        albumId: String?,
        albumPrimaryImageTag: String?,
        container: String?,
        genre: String?,
        year: Int?,
        sampleRateHz: Int?,
        bitDepth: Int?,
        channels: Int?,
        discNumber: Int?,
        trackNumber: Int? = nil
    ) -> Song {
        let trimmedPrimaryTag = primaryImageTag?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAlbumId = albumId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAlbumTag = albumPrimaryImageTag?.trimmingCharacters(in: .whitespacesAndNewlines)

        let thumbURL: URL?
        if let tag = trimmedPrimaryTag, !tag.isEmpty {
            thumbURL = imageURL(baseURL: baseURL, itemId: itemId, tag: tag)
        } else if let albId = trimmedAlbumId, !albId.isEmpty, let albTag = trimmedAlbumTag, !albTag.isEmpty {
            thumbURL = imageURL(baseURL: baseURL, itemId: albId, tag: albTag)
        } else if let albId = trimmedAlbumId, !albId.isEmpty {
            thumbURL = imageURL(baseURL: baseURL, itemId: albId, tag: nil)
        } else {
            thumbURL = nil
        }

        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanAlbumArtist = albumArtist?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedArtist: String
        if !cleanArtist.isEmpty {
            resolvedArtist = cleanArtist
        } else if let aa = cleanAlbumArtist, !aa.isEmpty {
            resolvedArtist = aa
        } else {
            resolvedArtist = "Unknown Artist"
        }

        let cleanAlbum = albumName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanGenre = genre?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanCodec = container?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()

        return Song(
            videoId: idFor(itemId: itemId),
            title: cleanTitle.isEmpty ? "Untitled" : cleanTitle,
            artist: resolvedArtist,
            thumbnailURL: thumbURL,
            durationSeconds: durationSeconds(fromTicks: runTimeTicks),
            albumId: (trimmedAlbumId?.isEmpty == false) ? trimmedAlbumId : nil,
            albumName: (cleanAlbum?.isEmpty == false) ? cleanAlbum : nil,
            albumArtist: (cleanAlbumArtist?.isEmpty == false) ? cleanAlbumArtist : nil,
            genre: (cleanGenre?.isEmpty == false) ? cleanGenre : nil,
            trackNumber: (trackNumber ?? 0) > 0 ? trackNumber : nil,
            discNumber: (discNumber ?? 0) > 0 ? discNumber : nil,
            year: (year ?? 0) > 0 ? year : nil,
            sourceKind: .jellyfin,
            codecName: (cleanCodec?.isEmpty == false) ? cleanCodec : nil,
            sampleRateHz: (sampleRateHz ?? 0) > 0 ? sampleRateHz : nil,
            bitDepth: (bitDepth ?? 0) > 0 ? bitDepth : nil,
            channelCount: (channels ?? 0) > 0 ? channels : nil
        )
    }

    public static func encodePathSegment(_ raw: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?&#%")
        return raw.addingPercentEncoding(withAllowedCharacters: allowed) ?? raw
    }

    private static func encodeQueryValue(_ raw: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+#%")
        return raw.addingPercentEncoding(withAllowedCharacters: allowed) ?? raw
    }
}

// MARK: - Origin-Pinned In-Memory Auth Snapshot (JellyfinAuth.kt parity)

/// Thread-safe, atomic in-memory Jellyfin credentials snapshot used by artwork & stream requests.
/// Stored as a single immutable value so concurrent server edits can never pair one server's
/// host/port with another server's token.
public final class JellyfinAuth: @unchecked Sendable {
    public static let shared = JellyfinAuth()

    private struct Credentials: Sendable, Equatable {
        let isHttps: Bool
        let host: String
        let port: Int
        let token: String
        let userId: String?
    }

    private let lock = NSLock()
    private var state: Credentials?

    public init() {}

    public var isHttps: Bool? { lock.withLock { state?.isHttps } }
    public var host: String? { lock.withLock { state?.host } }
    public var port: Int? { lock.withLock { state?.port } }
    public var token: String? { lock.withLock { state?.token } }
    public var userId: String? { lock.withLock { state?.userId } }

    public func update(
        host: String?,
        port: Int?,
        isHttps: Bool = true,
        token: String?,
        userId: String?
    ) {
        let cleanToken = token?.trimmingCharacters(in: .whitespacesAndNewlines)
        let validToken = cleanToken.flatMap { Self.isValidHeaderToken($0) ? $0 : nil }
        let cleanHost = host?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            .lowercased()
        let next: Credentials?
        if let cleanHost, !cleanHost.isEmpty,
           let port, (1...65_535).contains(port),
           let validToken {
            next = Credentials(
                isHttps: isHttps,
                host: cleanHost,
                port: port,
                token: validToken,
                userId: userId?.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        } else {
            next = nil
        }
        lock.withLock { state = next }
    }

    public func update(fromURL url: String, token: String?, userId: String?) {
        let normalized = JellyfinConfig.normalizeURL(url)
        guard JellyfinConfig.hasValidServerURL(normalized),
              let (host, port) = JellyfinConfig.hostPortOf(normalized),
              let cleanToken = token?.trimmingCharacters(in: .whitespacesAndNewlines), !cleanToken.isEmpty,
              let cleanUserId = userId?.trimmingCharacters(in: .whitespacesAndNewlines), !cleanUserId.isEmpty else {
            clear()
            return
        }
        let isHttps = normalized.lowercased().hasPrefix("https://")
        update(host: host, port: port, isHttps: isHttps, token: cleanToken, userId: cleanUserId)
    }

    public func clear() {
        lock.withLock { state = nil }
    }

    /// Atomically checks scheme + host + port and returns the matching session token, or `nil`.
    public func tokenFor(host requestHost: String, port requestPort: Int, isHttps requestIsHttps: Bool) -> String? {
        guard let current = lock.withLock({ state }) else { return nil }
        guard current.isHttps == requestIsHttps else { return nil }
        let normalizedHost = requestHost
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            .lowercased()
        guard normalizedHost == current.host && requestPort == current.port else { return nil }
        return current.token
    }

    public func tokenFor(url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else {
            return nil
        }
        let isHttps = scheme == "https"
        let port = url.port ?? (isHttps ? 443 : 80)
        return tokenFor(host: host, port: port, isHttps: isHttps)
    }

    public func shouldAuthorize(url: URL) -> Bool {
        tokenFor(url: url) != nil
    }

    /// Returns `["X-Emby-Token": token]` strictly when `url` matches the configured server's exact origin.
    public func headers(for url: URL) -> [String: String] {
        guard let token = tokenFor(url: url) else { return [:] }
        return ["X-Emby-Token": token]
    }

    public static func isValidHeaderToken(_ value: String) -> Bool {
        !value.isEmpty && value.unicodeScalars.allSatisfy { scalar in
            scalar.value >= 0x21 && scalar.value <= 0x7E
        }
    }
}

// MARK: - Cross-Origin Redirect Header Guard

/// Strips `X-Emby-Token` and `Authorization` whenever an HTTP redirect leaves the original
/// scheme+host+port origin or downgrades HTTPS to HTTP.
public final class JellyfinRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    public override init() {
        super.init()
    }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let fromURL = task.currentRequest?.url ?? task.originalRequest?.url,
              let toURL = request.url else {
            completionHandler(nil)
            return
        }
        // Reject HTTPS -> HTTP SSL downgrade redirects and public cleartext targets outright.
        if (fromURL.scheme?.lowercased() == "https" && toURL.scheme?.lowercased() == "http")
            || !CleartextGuard.isAllowed(toURL) {
            completionHandler(nil)
            return
        }
        guard JellyfinConfig.isSameOrigin(fromURL, toURL) else {
            var sanitized = request
            sanitized.setValue(nil, forHTTPHeaderField: "X-Emby-Token")
            sanitized.setValue(nil, forHTTPHeaderField: "Authorization")
            completionHandler(sanitized)
            return
        }
        completionHandler(request)
    }
}

// MARK: - REST Client Actor (JellyfinClient.kt parity)

public actor JellyfinClient {
    public static let shared = JellyfinClient()

    public static let pageSize = 500
    public static let maxItems = 25_000
    public static let maxSmallBodyBytes = 1 * 1024 * 1024
    public static let maxPageBodyBytes = 16 * 1024 * 1024

    private let session: URLSession
    private let redirectDelegate: JellyfinRedirectDelegate

    public init(session: URLSession? = nil) {
        let delegate = JellyfinRedirectDelegate()
        self.redirectDelegate = delegate
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.httpShouldSetCookies = false
            config.httpCookieStorage = nil
            config.urlCache = nil
            config.timeoutIntervalForRequest = 12
            config.timeoutIntervalForResource = 25
            config.httpAdditionalHeaders = [
                "User-Agent": ReChordVersion.userAgent,
                "Accept": "application/json",
            ]
            self.session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        }
    }

    // MARK: Public / Auth Endpoints

    /// Pings `/System/Info/Public` and returns the server's display name if available.
    public func ping(baseURL: String) async throws -> String? {
        let normalized = try validatedBaseURL(baseURL)
        guard let url = URL(string: "\(normalized)/System/Info/Public") else {
            throw JellyfinError.invalidServerURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        let (data, response) = try await fetchBounded(request: request, maxBytes: Self.maxSmallBodyBytes)
        guard (200..<300).contains(response.statusCode) else {
            throw JellyfinError.httpError(response.statusCode)
        }
        let info = try? JSONDecoder().decode(PublicSystemInfo.self, from: data)
        let name = info?.serverName?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (name?.isEmpty == false) ? name : nil
    }

    /// Authenticates via `/Users/AuthenticateByName` and returns a session token + user ID.
    public func authenticateByName(
        baseURL: String,
        username: String,
        password: String,
        deviceId: String
    ) async throws -> JellyfinAuthSession {
        let normalized = try validatedBaseURL(baseURL)
        let cleanUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanUser.isEmpty else {
            throw JellyfinError.usernameRequired
        }

        let serverName: String?
        do {
            serverName = try await ping(baseURL: normalized)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            serverName = nil
        }

        guard let url = URL(string: "\(normalized)/Users/AuthenticateByName") else {
            throw JellyfinError.invalidServerURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue(
            JellyfinConfig.authorizationHeader(deviceId: deviceId),
            forHTTPHeaderField: "Authorization"
        )
        request.httpBody = try JSONEncoder().encode(AuthRequest(username: cleanUser, pw: password))

        let (data, response) = try await fetchBounded(request: request, maxBytes: Self.maxSmallBodyBytes)
        switch response.statusCode {
        case 200..<300:
            break
        case 401:
            throw JellyfinError.invalidCredentials
        case 403:
            throw JellyfinError.accessDenied
        default:
            throw JellyfinError.httpError(response.statusCode)
        }

        let parsed = try JSONDecoder().decode(AuthResponse.self, from: data)
        guard let token = parsed.accessToken?.trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty,
              JellyfinAuth.isValidHeaderToken(token) else {
            throw JellyfinError.invalidResponse("Jellyfin did not return an access token")
        }
        guard let userId = parsed.user?.id?.trimmingCharacters(in: .whitespacesAndNewlines),
              !userId.isEmpty else {
            throw JellyfinError.invalidResponse("Jellyfin did not return a user ID")
        }
        let resolvedUserName = parsed.user?.name?.trimmingCharacters(in: .whitespacesAndNewlines)
        return JellyfinAuthSession(
            accessToken: token,
            userId: userId,
            userName: (resolvedUserName?.isEmpty == false) ? resolvedUserName! : cleanUser,
            serverName: serverName
        )
    }

    /// Validates an existing session token against `/Users/{userId}`.
    public func validateSession(
        baseURL: String,
        userId: String,
        token: String,
        deviceId: String
    ) async throws {
        let normalized = try validatedBaseURL(baseURL)
        let cleanUserId = userId.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanUserId.isEmpty, JellyfinAuth.isValidHeaderToken(cleanToken) else {
            throw JellyfinError.sessionExpired
        }
        let encodedUserId = JellyfinConfig.encodePathSegment(cleanUserId)
        guard let url = URL(string: "\(normalized)/Users/\(encodedUserId)") else {
            throw JellyfinError.invalidServerURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(cleanToken, forHTTPHeaderField: "X-Emby-Token")
        request.setValue(
            JellyfinConfig.authorizationHeader(deviceId: deviceId, token: cleanToken),
            forHTTPHeaderField: "Authorization"
        )
        let (_, response) = try await fetchBounded(request: request, maxBytes: Self.maxSmallBodyBytes)
        switch response.statusCode {
        case 200..<300:
            return
        case 401:
            throw JellyfinError.sessionExpired
        case 403:
            throw JellyfinError.accessDenied
        default:
            throw JellyfinError.httpError(response.statusCode)
        }
    }

    /// Best-effort server logout (`/Sessions/Logout`). Swallows errors so local disconnect always succeeds.
    public func logout(baseURL: String, token: String, deviceId: String) async {
        let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let normalized = try? validatedBaseURL(baseURL),
              JellyfinAuth.isValidHeaderToken(cleanToken),
              let url = URL(string: "\(normalized)/Sessions/Logout") else {
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(cleanToken, forHTTPHeaderField: "X-Emby-Token")
        request.setValue(
            JellyfinConfig.authorizationHeader(deviceId: deviceId, token: cleanToken),
            forHTTPHeaderField: "Authorization"
        )
        _ = try? await fetchBounded(request: request, maxBytes: 65_536)
    }

    // MARK: Library Endpoints

    /// Fetches all Audio tracks in the user's Jellyfin library (paginated, bounded at `maxItems`).
    public func listAudioSongs(
        baseURL: String,
        userId: String,
        token: String,
        deviceId: String
    ) async throws -> [Song] {
        let normalized = try validatedBaseURL(baseURL)
        let cleanUserId = userId.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanUserId.isEmpty, JellyfinAuth.isValidHeaderToken(cleanToken) else {
            throw JellyfinError.sessionExpired
        }
        let encodedUserId = JellyfinConfig.encodePathSegment(cleanUserId)

        var collected: [Song] = []
        var startIndex = 0
        while collected.count < Self.maxItems && startIndex < Self.maxItems {
            try Task.checkCancellation()
            let urlString = "\(normalized)/Users/\(encodedUserId)/Items?IncludeItemTypes=Audio&Recursive=true&SortBy=AlbumArtist,Album,ParentIndexNumber,IndexNumber,SortName&SortOrder=Ascending&Fields=MediaSources,Genres,AlbumArtist,Artists,RunTimeTicks,ProductionYear&StartIndex=\(startIndex)&Limit=\(Self.pageSize)"
            guard let url = URL(string: urlString) else {
                throw JellyfinError.invalidServerURL
            }
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.setValue(cleanToken, forHTTPHeaderField: "X-Emby-Token")
            request.setValue(
                JellyfinConfig.authorizationHeader(deviceId: deviceId, token: cleanToken),
                forHTTPHeaderField: "Authorization"
            )

            let (data, response) = try await fetchBounded(request: request, maxBytes: Self.maxPageBodyBytes)
            switch response.statusCode {
            case 200..<300:
                break
            case 401:
                throw JellyfinError.sessionExpired
            case 403:
                throw JellyfinError.accessDenied
            default:
                throw JellyfinError.httpError(response.statusCode)
            }

            let page = try JSONDecoder().decode(ItemsResponse.self, from: data)
            let items = page.items ?? []
            if items.isEmpty { break }

            for item in items {
                if collected.count >= Self.maxItems { break }
                if let song = Self.mapItemToSong(baseURL: normalized, item: item) {
                    collected.append(song)
                }
            }

            startIndex += items.count
            let total = page.totalRecordCount ?? 0
            if items.count < Self.pageSize || (total > 0 && startIndex >= total) {
                break
            }
        }
        return collected
    }

    /// Fetches user playlists from Jellyfin.
    public func listPlaylists(
        baseURL: String,
        userId: String,
        token: String,
        deviceId: String
    ) async throws -> [JellyfinPlaylist] {
        let normalized = try validatedBaseURL(baseURL)
        let cleanUserId = userId.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanUserId.isEmpty, JellyfinAuth.isValidHeaderToken(cleanToken) else {
            throw JellyfinError.sessionExpired
        }
        let encodedUserId = JellyfinConfig.encodePathSegment(cleanUserId)
        let urlString = "\(normalized)/Users/\(encodedUserId)/Items?IncludeItemTypes=Playlist&Recursive=true&SortBy=SortName&SortOrder=Ascending&Fields=ChildCount&Limit=\(Self.pageSize)"
        guard let url = URL(string: urlString) else {
            throw JellyfinError.invalidServerURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(cleanToken, forHTTPHeaderField: "X-Emby-Token")
        request.setValue(
            JellyfinConfig.authorizationHeader(deviceId: deviceId, token: cleanToken),
            forHTTPHeaderField: "Authorization"
        )
        let (data, response) = try await fetchBounded(request: request, maxBytes: Self.maxPageBodyBytes)
        switch response.statusCode {
        case 200..<300:
            break
        case 401:
            throw JellyfinError.sessionExpired
        case 403:
            throw JellyfinError.accessDenied
        default:
            throw JellyfinError.httpError(response.statusCode)
        }
        let decoded = try JSONDecoder().decode(PlaylistResponse.self, from: data)
        return (decoded.items ?? []).compactMap { item in
            guard let id = item.id?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else {
                return nil
            }
            let name = item.name?.trimmingCharacters(in: .whitespacesAndNewlines)
            let thumb = item.imageTags?.primary.flatMap { tag in
                JellyfinConfig.imageURL(baseURL: normalized, itemId: id, tag: tag)
            }
            return JellyfinPlaylist(
                id: id,
                name: (name?.isEmpty == false) ? name! : "Playlist",
                trackCount: max(0, item.childCount ?? 0),
                thumbnailURL: thumb
            )
        }
    }

    /// Fetches audio tracks inside a specific Jellyfin playlist.
    public func listPlaylistItems(
        baseURL: String,
        playlistId: String,
        userId: String,
        token: String,
        deviceId: String
    ) async throws -> [Song] {
        let normalized = try validatedBaseURL(baseURL)
        let cleanUserId = userId.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanPlaylistId = playlistId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanUserId.isEmpty, JellyfinAuth.isValidHeaderToken(cleanToken) else {
            throw JellyfinError.sessionExpired
        }
        guard !cleanPlaylistId.isEmpty else { return [] }
        let encodedPlaylistId = JellyfinConfig.encodePathSegment(cleanPlaylistId)
        let encodedUserId = JellyfinConfig.encodePathSegment(cleanUserId)
        let urlString = "\(normalized)/Playlists/\(encodedPlaylistId)/Items?UserId=\(encodedUserId)&Fields=MediaSources,Genres,AlbumArtist,Artists,RunTimeTicks,ProductionYear&Limit=\(Self.pageSize)"
        guard let url = URL(string: urlString) else {
            throw JellyfinError.invalidServerURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(cleanToken, forHTTPHeaderField: "X-Emby-Token")
        request.setValue(
            JellyfinConfig.authorizationHeader(deviceId: deviceId, token: cleanToken),
            forHTTPHeaderField: "Authorization"
        )
        let (data, response) = try await fetchBounded(request: request, maxBytes: Self.maxPageBodyBytes)
        switch response.statusCode {
        case 200..<300:
            break
        case 401:
            throw JellyfinError.sessionExpired
        case 403:
            throw JellyfinError.accessDenied
        default:
            throw JellyfinError.httpError(response.statusCode)
        }
        let decoded = try JSONDecoder().decode(ItemsResponse.self, from: data)
        return (decoded.items ?? []).compactMap { Self.mapItemToSong(baseURL: normalized, item: $0) }
    }

    // MARK: Internals

    private func validatedBaseURL(_ raw: String) throws -> String {
        guard JellyfinConfig.hasValidServerURL(raw) else {
            throw JellyfinError.invalidServerURL
        }
        let normalized = JellyfinConfig.normalizeURL(raw)
        guard let url = URL(string: normalized), CleartextGuard.isAllowed(url) else {
            throw JellyfinError.invalidServerURL
        }
        return normalized
    }

    private func fetchBounded(request: URLRequest, maxBytes: Int) async throws -> (Data, HTTPURLResponse) {
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw JellyfinError.invalidResponse("Non-HTTP response from Jellyfin server")
        }
        if http.expectedContentLength > Int64(maxBytes) {
            throw JellyfinError.responseTooLarge
        }
        var data = Data()
        if http.expectedContentLength > 0 && http.expectedContentLength <= Int64(maxBytes) {
            data.reserveCapacity(Int(http.expectedContentLength))
        }
        for try await byte in bytes {
            if data.count >= maxBytes {
                throw JellyfinError.responseTooLarge
            }
            data.append(byte)
        }
        return (data, http)
    }

    internal static func mapItemToSong(baseURL: String, item: AudioItem) -> Song? {
        guard let id = item.id?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else {
            return nil
        }
        let source = item.mediaSources?.first
        let audioStream = source?.mediaStreams?.first {
            $0.type?.caseInsensitiveCompare("Audio") == .orderedSame
        }
        let nonEmptyArtists = (item.artists ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let artist: String
        if !nonEmptyArtists.isEmpty {
            artist = nonEmptyArtists.joined(separator: ", ")
        } else {
            artist = item.albumArtist?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        let nonEmptyGenres = (item.genres ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let genre = nonEmptyGenres.isEmpty ? nil : nonEmptyGenres.joined(separator: ", ")

        return JellyfinConfig.songFromFields(
            baseURL: baseURL,
            itemId: id,
            title: item.name ?? "",
            artist: artist,
            albumName: item.album,
            albumArtist: item.albumArtist,
            runTimeTicks: item.runTimeTicks,
            primaryImageTag: item.imageTags?.primary,
            albumId: item.albumId,
            albumPrimaryImageTag: item.albumPrimaryImageTag,
            container: source?.container ?? item.container,
            genre: genre,
            year: item.productionYear,
            sampleRateHz: audioStream?.sampleRate,
            bitDepth: audioStream?.bitDepth,
            channels: audioStream?.channels,
            discNumber: item.parentIndexNumber,
            trackNumber: item.indexNumber
        )
    }

    // MARK: Wire DTOs

    private struct PublicSystemInfo: Decodable {
        let serverName: String?
        enum CodingKeys: String, CodingKey {
            case serverName = "ServerName"
        }
    }

    private struct AuthRequest: Encodable {
        let username: String
        let pw: String
        enum CodingKeys: String, CodingKey {
            case username = "Username"
            case pw = "Pw"
        }
    }

    private struct AuthResponse: Decodable {
        let accessToken: String?
        let user: AuthUser?
        enum CodingKeys: String, CodingKey {
            case accessToken = "AccessToken"
            case user = "User"
        }
    }

    private struct AuthUser: Decodable {
        let id: String?
        let name: String?
        enum CodingKeys: String, CodingKey {
            case id = "Id"
            case name = "Name"
        }
    }

    private struct ItemsResponse: Decodable {
        let items: [AudioItem]?
        let totalRecordCount: Int?
        enum CodingKeys: String, CodingKey {
            case items = "Items"
            case totalRecordCount = "TotalRecordCount"
        }
    }

    internal struct AudioItem: Decodable {
        let id: String?
        let name: String?
        let artists: [String]?
        let albumArtist: String?
        let album: String?
        let albumId: String?
        let albumPrimaryImageTag: String?
        let imageTags: ImageTags?
        let runTimeTicks: Int64?
        let productionYear: Int?
        let genres: [String]?
        let container: String?
        let parentIndexNumber: Int?
        let indexNumber: Int?
        let mediaSources: [MediaSource]?

        enum CodingKeys: String, CodingKey {
            case id = "Id"
            case name = "Name"
            case artists = "Artists"
            case albumArtist = "AlbumArtist"
            case album = "Album"
            case albumId = "AlbumId"
            case albumPrimaryImageTag = "AlbumPrimaryImageTag"
            case imageTags = "ImageTags"
            case runTimeTicks = "RunTimeTicks"
            case productionYear = "ProductionYear"
            case genres = "Genres"
            case container = "Container"
            case parentIndexNumber = "ParentIndexNumber"
            case indexNumber = "IndexNumber"
            case mediaSources = "MediaSources"
        }
    }

    internal struct ImageTags: Decodable {
        let primary: String?
        enum CodingKeys: String, CodingKey {
            case primary = "Primary"
        }
    }

    internal struct MediaSource: Decodable {
        let container: String?
        let size: Int64?
        let mediaStreams: [MediaStream]?
        enum CodingKeys: String, CodingKey {
            case container = "Container"
            case size = "Size"
            case mediaStreams = "MediaStreams"
        }
    }

    internal struct MediaStream: Decodable {
        let type: String?
        let sampleRate: Int?
        let bitDepth: Int?
        let channels: Int?
        enum CodingKeys: String, CodingKey {
            case type = "Type"
            case sampleRate = "SampleRate"
            case bitDepth = "BitDepth"
            case channels = "Channels"
        }
    }

    private struct PlaylistResponse: Decodable {
        let items: [PlaylistItem]?
        enum CodingKeys: String, CodingKey {
            case items = "Items"
        }
    }

    private struct PlaylistItem: Decodable {
        let id: String?
        let name: String?
        let childCount: Int?
        let imageTags: ImageTags?
        enum CodingKeys: String, CodingKey {
            case id = "Id"
            case name = "Name"
            case childCount = "ChildCount"
            case imageTags = "ImageTags"
        }
    }
}

// MARK: - MainActor Observable Jellyfin Store

@MainActor
@Observable
public final class JellyfinStore {
    public private(set) var serverURL: String
    public private(set) var username: String
    public private(set) var userId: String
    public private(set) var serverName: String
    public private(set) var deviceId: String

    public private(set) var songs: [Song] = []
    public private(set) var playlists: [JellyfinPlaylist] = []
    public private(set) var isLoading: Bool = false
    public private(set) var isAuthenticating: Bool = false
    public private(set) var errorMessage: String?
    public private(set) var statusMessage: String?
    public private(set) var lastSyncDate: Date?

    private let defaults: UserDefaults
    private let client: JellyfinClient
    private let auth: JellyfinAuth
    private let keychain: KeychainStore
    private let keychainAccountToken: String
    private let keychainAccountOrigin: String
    private var cachedToken: String?
    private var sessionGeneration: UInt64 = 0

    private enum Keys {
        static let serverURL = "rechord.jellyfin.serverURL"
        static let username = "rechord.jellyfin.username"
        static let userId = "rechord.jellyfin.userId"
        static let serverName = "rechord.jellyfin.serverName"
        static let deviceId = "rechord.jellyfin.deviceId"
    }

    public init(
        defaults: UserDefaults = .standard,
        client: JellyfinClient = .shared,
        auth: JellyfinAuth = .shared,
        keychain: KeychainStore = KeychainStore(),
        keychainPrefix: String = "rechord.jellyfin"
    ) {
        self.defaults = defaults
        self.client = client
        self.auth = auth
        self.keychain = keychain
        self.keychainAccountToken = "\(keychainPrefix).accessToken"
        self.keychainAccountOrigin = "\(keychainPrefix).tokenOrigin"

        let savedURL = JellyfinConfig.normalizeURL(defaults.string(forKey: Keys.serverURL) ?? "")
        let savedUser = defaults.string(forKey: Keys.username) ?? ""
        let savedUserId = defaults.string(forKey: Keys.userId) ?? ""
        let savedServerName = defaults.string(forKey: Keys.serverName) ?? ""
        let savedDeviceId: String
        if let existing = defaults.string(forKey: Keys.deviceId), !existing.isEmpty {
            savedDeviceId = existing
        } else {
            let fresh = UUID().uuidString
            defaults.set(fresh, forKey: Keys.deviceId)
            savedDeviceId = fresh
        }

        self.serverURL = savedURL
        self.username = savedUser
        self.userId = savedUserId
        self.serverName = savedServerName
        self.deviceId = savedDeviceId

        // Bind Keychain token strictly to the saved server's origin (migrating legacy scheme-less origins).
        let currentOrigin = JellyfinConfig.originOf(savedURL)
        let storedOrigin = try? keychain.string(forAccount: self.keychainAccountOrigin)
        let storedToken = try? keychain.string(forAccount: self.keychainAccountToken)
        if let currentOrigin,
           JellyfinConfig.matchesSavedOrigin(savedURL, savedOrigin: storedOrigin),
           let storedToken,
           JellyfinAuth.isValidHeaderToken(storedToken) {
            if storedOrigin?.caseInsensitiveCompare(currentOrigin) != .orderedSame {
                try? keychain.setString(currentOrigin, forAccount: self.keychainAccountOrigin)
            }
            self.cachedToken = storedToken
            auth.update(fromURL: savedURL, token: storedToken, userId: savedUserId)
        } else {
            self.cachedToken = nil
            auth.clear()
        }
    }

    /// True when a valid server URL, user ID, and origin-bound Keychain access token are present.
    public var isConfigured: Bool {
        JellyfinConfig.isConfigured(url: serverURL, userId: userId, token: cachedToken ?? "")
    }

    public var displayServerName: String {
        if !serverName.isEmpty { return serverName }
        if let (host, _) = JellyfinConfig.hostPortOf(serverURL) { return host }
        return JellyfinConfig.sourceName
    }

    public func testConnection(serverURL rawURL: String) async -> Result<String?, Error> {
        isAuthenticating = true
        errorMessage = nil
        statusMessage = nil
        defer { isAuthenticating = false }
        do {
            let name = try await client.ping(baseURL: rawURL)
            return .success(name)
        } catch {
            errorMessage = error.localizedDescription
            return .failure(error)
        }
    }

    public func checkSavedConnection() async -> Result<String?, Error> {
        guard isConfigured, let token = cachedToken else {
            return .failure(JellyfinError.sessionExpired)
        }
        let gen = sessionGeneration
        let targetURL = serverURL
        let targetUserId = userId
        let devId = deviceId
        isAuthenticating = true
        errorMessage = nil
        defer { isAuthenticating = false }
        do {
            try await client.validateSession(
                baseURL: targetURL,
                userId: targetUserId,
                token: token,
                deviceId: devId
            )
            let name = try? await client.ping(baseURL: targetURL)
            guard gen == sessionGeneration else {
                return .failure(JellyfinError.sessionExpired)
            }
            if let name, !name.isEmpty {
                serverName = name
                defaults.set(name, forKey: Keys.serverName)
            }
            return .success(serverName.isEmpty ? nil : serverName)
        } catch {
            if gen == sessionGeneration {
                errorMessage = error.localizedDescription
            }
            return .failure(error)
        }
    }

    public func signInAndSave(
        serverURL rawURL: String,
        username rawUser: String,
        password: String
    ) async -> Result<JellyfinAuthSession, Error> {
        sessionGeneration &+= 1
        let gen = sessionGeneration
        isAuthenticating = true
        errorMessage = nil
        statusMessage = nil
        defer { isAuthenticating = false }

        do {
            let normalized = JellyfinConfig.normalizeURL(rawURL)
            guard let origin = JellyfinConfig.originOf(normalized) else {
                throw JellyfinError.invalidServerURL
            }
            let session = try await client.authenticateByName(
                baseURL: normalized,
                username: rawUser,
                password: password,
                deviceId: deviceId
            )
            guard gen == sessionGeneration else {
                return .failure(JellyfinError.sessionExpired)
            }
            // Persist secret token & origin strictly in Keychain first.
            try keychain.setString(session.accessToken, forAccount: keychainAccountToken)
            try keychain.setString(origin, forAccount: keychainAccountOrigin)

            serverURL = normalized
            username = session.userName
            userId = session.userId
            serverName = session.serverName ?? ""
            cachedToken = session.accessToken

            defaults.set(serverURL, forKey: Keys.serverURL)
            defaults.set(username, forKey: Keys.username)
            defaults.set(userId, forKey: Keys.userId)
            defaults.set(serverName, forKey: Keys.serverName)

            auth.update(fromURL: serverURL, token: session.accessToken, userId: session.userId)
            songs = []
            playlists = []
            lastSyncDate = nil
            return .success(session)
        } catch {
            errorMessage = error.localizedDescription
            return .failure(error)
        }
    }

    public func loadLibrary(force: Bool = false) async {
        guard isConfigured, let token = cachedToken else { return }
        if isLoading { return }
        if !force && !songs.isEmpty && lastSyncDate != nil {
            return
        }
        let gen = sessionGeneration
        let targetURL = serverURL
        let targetUserId = userId
        let devId = deviceId
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            async let fetchedSongs = client.listAudioSongs(
                baseURL: targetURL,
                userId: targetUserId,
                token: token,
                deviceId: devId
            )
            async let fetchedPlaylists = (try? await client.listPlaylists(
                baseURL: targetURL,
                userId: targetUserId,
                token: token,
                deviceId: devId
            )) ?? []

            let (loadedSongs, loadedPlaylists) = try await (fetchedSongs, fetchedPlaylists)
            guard gen == sessionGeneration else { return }
            songs = loadedSongs
            playlists = loadedPlaylists
            lastSyncDate = Date()
        } catch {
            if gen == sessionGeneration {
                errorMessage = error.localizedDescription
            }
        }
    }

    public func loadPlaylistSongs(playlistId: String) async -> [Song] {
        guard isConfigured, let token = cachedToken else { return [] }
        let gen = sessionGeneration
        do {
            let items = try await client.listPlaylistItems(
                baseURL: serverURL,
                playlistId: playlistId,
                userId: userId,
                token: token,
                deviceId: deviceId
            )
            guard gen == sessionGeneration else { return [] }
            return items
        } catch {
            if gen == sessionGeneration {
                errorMessage = error.localizedDescription
            }
            return []
        }
    }

    public func disconnect() async {
        let oldURL = serverURL
        let oldToken = cachedToken
        let devId = deviceId

        // Invalidate any in-flight sync/validation tasks and clear local state immediately.
        sessionGeneration &+= 1
        cachedToken = nil
        serverURL = ""
        username = ""
        userId = ""
        serverName = ""
        songs = []
        playlists = []
        lastSyncDate = nil
        errorMessage = nil
        statusMessage = nil

        auth.clear()
        try? keychain.remove(account: keychainAccountToken)
        try? keychain.remove(account: keychainAccountOrigin)
        defaults.removeObject(forKey: Keys.serverURL)
        defaults.removeObject(forKey: Keys.username)
        defaults.removeObject(forKey: Keys.userId)
        defaults.removeObject(forKey: Keys.serverName)

        if let oldToken, !oldURL.isEmpty {
            await client.logout(baseURL: oldURL, token: oldToken, deviceId: devId)
        }
    }

    /// Resolves a direct playback URL + origin-pinned auth headers for a `.jellyfin` track.
    public func resolvePlayback(for song: Song) -> (url: URL, headers: [String: String], serverName: String)? {
        guard song.sourceKind == .jellyfin,
              let itemId = JellyfinConfig.itemIdOf(song.videoId),
              isConfigured,
              let url = JellyfinConfig.streamURL(baseURL: serverURL, itemId: itemId, container: song.codecName),
              CleartextGuard.isAllowed(url),
              let token = auth.tokenFor(url: url) else {
            return nil
        }
        let headers: [String: String] = [
            "X-Emby-Token": token,
            "Authorization": JellyfinConfig.authorizationHeader(deviceId: deviceId, token: token),
        ]
        return (url: url, headers: headers, serverName: displayServerName)
    }
}
