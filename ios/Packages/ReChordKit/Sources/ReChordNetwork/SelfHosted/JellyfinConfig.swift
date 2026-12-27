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
        releaseDate: String? = nil,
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
            releaseDate: ReleaseDateParser.parseReleaseDate(releaseDate),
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
