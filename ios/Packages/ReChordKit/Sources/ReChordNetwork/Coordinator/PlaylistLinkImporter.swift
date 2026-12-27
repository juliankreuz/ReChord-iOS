// ReChordNetwork — Multi-service Playlist Link Importer (Android PlaylistLinkImporter.kt + SpotifyImporter.kt parity).
// Supports Spotify (public + signed-in private), Apple Music, Qobuz, Deezer (incl. short links),
// and YouTube / YouTube Music playlist links with cached + singleflight TrackMatcher resolution.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import ReChordCore

/// Single track metadata parsed from an external playlist link before YouTube Music matching.
public struct PlaylistImportTrack: Sendable, Equatable, Hashable, Identifiable {
    public var id: String { "\(title.lowercased())|\(artist.lowercased())|\(durationMs ?? -1)" }
    public let title: String
    public let artist: String
    public let durationMs: Int?
    /// Optional directly playable track from the originating provider (e.g. Qobuz when signed in)
    /// used when YouTube Music matching finds no equivalent.
    public let directFallbackSong: Song?

    public init(
        title: String,
        artist: String,
        durationMs: Int? = nil,
        directFallbackSong: Song? = nil
    ) {
        self.title = title
        self.artist = artist
        self.durationMs = durationMs
        self.directFallbackSong = directFallbackSong
    }
}

/// Preview of a parsed and matched external playlist before saving to YouTube Music or on-device storage.
public struct PlaylistLinkPreview: Sendable, Equatable {
    public let title: String
    public let songs: [Song]
    public let missed: [PlaylistImportTrack]
    public let partial: Bool
    public let coverUrl: String?

    public init(
        title: String,
        songs: [Song],
        missed: [PlaylistImportTrack] = [],
        partial: Bool = false,
        coverUrl: String? = nil
    ) {
        self.title = title
        self.songs = songs
        self.missed = missed
        self.partial = partial
        self.coverUrl = coverUrl
    }
}

/// Raw external playlist payload before track matching.
public struct ExternalPlaylistFetch: Sendable, Equatable {
    public let title: String
    public let tracks: [PlaylistImportTrack]
    public let partial: Bool
    public let coverUrl: String?

    public init(
        title: String,
        tracks: [PlaylistImportTrack],
        partial: Bool = false,
        coverUrl: String? = nil
    ) {
        self.title = title
        self.tracks = tracks
        self.partial = partial
        self.coverUrl = coverUrl
    }
}

/// Parsed page from Deezer's public playlist API.
public struct DeezerPlaylistPage: Sendable, Equatable {
    public let title: String
    public let coverUrl: String?
    public let tracks: [PlaylistImportTrack]
    public let nextUrl: String?
    public let expectedTotal: Int?

    public init(
        title: String,
        coverUrl: String?,
        tracks: [PlaylistImportTrack],
        nextUrl: String?,
        expectedTotal: Int?
    ) {
        self.title = title
        self.coverUrl = coverUrl
        self.tracks = tracks
        self.nextUrl = nextUrl
        self.expectedTotal = expectedTotal
    }
}

public enum PlaylistLinkImportError: Error, LocalizedError, Sendable, Equatable {
    case unsupportedLink
    case httpFailure(service: String, code: Int)
    case parseFailure(String)
    case noTracksFound(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedLink:
            return "Enter an Apple Music, Deezer, Qobuz, Spotify, or YouTube Music playlist link."
        case .httpFailure(let service, let code):
            return "\(service) playlist unavailable (HTTP \(code))."
        case .parseFailure(let message):
            return message
        case .noTracksFound(let message):
            return message
        }
    }
}

/// Parses Spotify, Apple Music, Qobuz, Deezer, and YouTube Music playlist links and matches tracks on YouTube Music.
public enum PlaylistLinkImporter: Sendable {
    public static let importLanguageOptions: [String] = [
        "Tamil",
        "Telugu",
        "Kannada",
        "Malayalam",
        "Hindi",
        "English",
        "Multilingual",
        "No Preference",
        "Manual / Other",
    ]

    static let knownLanguages: [String] = [
        "Tamil", "Telugu", "Kannada", "Malayalam", "Hindi",
        "English", "Punjabi", "Marathi", "Bengali", "Bhojpuri", "Gujarati",
    ]

    static let browserUserAgent =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36"

    static let youtubeHosts: Set<String> = [
        "music.youtube.com", "www.youtube.com", "youtube.com", "m.youtube.com",
    ]
    static let qobuzHosts: Set<String> = [
        "open.qobuz.com", "play.qobuz.com", "www.qobuz.com", "qobuz.com",
    ]
    static let deezerHosts: Set<String> = [
        "deezer.com", "www.deezer.com", "m.deezer.com",
    ]
    static let deezerShortHosts: Set<String> = [
        "dzr.page.link", "deezer.page.link", "link.deezer.com",
    ]

    /// Redirect guard rejecting HTTPS->HTTP downgrades, private/loopback SSRF targets,
    /// and stripping Cookie/Authorization headers on cross-origin redirects.
    private final class SafeImportRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            guard let targetURL = request.url,
                  targetURL.scheme?.lowercased() == "https",
                  let targetHost = targetURL.host,
                  !targetHost.isEmpty,
                  !CleartextGuard.isPrivateOrLocalHost(targetHost) else {
                completionHandler(nil)
                return
            }
            var sanitized = request
            let origURL = task.originalRequest?.url ?? response.url
            let sameOrigin = origURL?.scheme?.lowercased() == targetURL.scheme?.lowercased()
                && origURL?.host?.lowercased() == targetHost.lowercased()
                && origURL?.port == targetURL.port
            if !sameOrigin {
                sanitized.setValue(nil, forHTTPHeaderField: "Cookie")
                sanitized.setValue(nil, forHTTPHeaderField: "Authorization")
            }
            completionHandler(sanitized)
        }
    }

    /// No-redirect delegate used by manual-hop short-link resolution so `Location` headers
    /// can be host-validated before issuing any follow-up request and no arbitrary HTML body is downloaded.
    final class ManualRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    private static let safeRedirectDelegate = SafeImportRedirectDelegate()
    static let manualRedirectSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpShouldSetCookies = false
        cfg.httpCookieStorage = nil
        cfg.urlCache = nil
        cfg.timeoutIntervalForRequest = 10
        cfg.timeoutIntervalForResource = 15
        return URLSession(configuration: cfg, delegate: ManualRedirectDelegate(), delegateQueue: nil)
    }()

    static let defaultSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpShouldSetCookies = false
        cfg.httpCookieStorage = nil
        cfg.urlCache = nil
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 30
        return URLSession(configuration: cfg, delegate: safeRedirectDelegate, delegateQueue: nil)
    }()

    // MARK: - Link Extraction & Service Detection (Pure / Testable)

    private static let trailingPunctuation = CharacterSet(charactersIn: ".,;:!?)>]\"'")

    /// Extracts the first supported playlist URI (`spotify:playlist:...`) or HTTP(S) URL from raw pasted or shared text.
    public static func extractSupportedUrl(from raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let pattern = #"(?:spotify:playlist:[A-Za-z0-9]{22}|https?://\S+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        let matches = regex.matches(in: trimmed, options: [], range: range)
        var firstCleaned: String?
        for match in matches {
            guard let matchRange = Range(match.range, in: trimmed) else { continue }
            var value = String(trimmed[matchRange])
            while let last = value.unicodeScalars.last, trailingPunctuation.contains(last) {
                value.removeLast()
            }
            let cleaned = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { continue }
            if firstCleaned == nil {
                firstCleaned = cleaned
            }
            if isRecognizedPlaylistCandidate(cleaned) {
                return cleaned
            }
        }
        return firstCleaned
    }

    private static func isRecognizedPlaylistCandidate(_ candidate: String) -> Bool {
        if extractSpotifyPlaylistId(from: candidate) != nil { return true }
        if extractYouTubePlaylistId(from: candidate) != nil { return true }
        guard let url = URL(string: candidate), url.scheme?.lowercased() == "https" else {
            return false
        }
        return isAppleMusicPlaylistURL(url)
            || extractQobuzPlaylistId(from: candidate) != nil
            || extractDeezerPlaylistId(from: candidate) != nil
            || isDeezerShortLinkURL(url)
    }

    /// True when `raw` contains a supported third-party playlist link (Spotify, Apple Music, Qobuz, or Deezer).
    public static func isExternalPlaylistLink(_ raw: String) -> Bool {
        guard let candidate = extractSupportedUrl(from: raw) else { return false }
        if extractSpotifyPlaylistId(from: candidate) != nil { return true }
        guard let url = URL(string: candidate), url.scheme?.lowercased() == "https" else {
            return false
        }
        return isAppleMusicPlaylistURL(url)
            || extractQobuzPlaylistId(from: candidate) != nil
            || extractDeezerPlaylistId(from: candidate) != nil
            || isDeezerShortLinkURL(url)
    }

    /// Extracts a 22-character Spotify playlist ID from a Spotify URL or `spotify:playlist:` URI.
    public static func extractSpotifyPlaylistId(from input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.lowercased().hasPrefix("spotify:playlist:") {
            let suffix = trimmed.dropFirst("spotify:playlist:".count)
            let candidate = String(suffix.prefix { $0 != "?" && $0 != "/" })
            return isValidSpotifyId(candidate) ? candidate : nil
        }

        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host?.lowercased(),
              host == "spotify.com" || host.hasSuffix(".spotify.com") else {
            return nil
        }

        let segments = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
        guard let idx = segments.firstIndex(of: "playlist"), idx + 1 < segments.count else {
            return nil
        }
        let candidate = segments[idx + 1]
        return isValidSpotifyId(candidate) ? candidate : nil
    }

    /// Extracts a YouTube / YouTube Music playlist ID (`?list=...`, rejecting `RD*` radio mixes).
    public static func extractYouTubePlaylistId(from input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              youtubeHosts.contains(host),
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let list = comps.queryItems?.first(where: { $0.name == "list" })?.value else {
            return nil
        }
        guard (2...100).contains(list.count),
              !list.hasPrefix("RD"),
              list.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }) else {
            return nil
        }
        return list
    }

    /// Validates an Apple Music playlist URL (`https://music.apple.com/<storefront>/playlist/.../pl.<id>`), rejecting embedded credentials.
    public static func isAppleMusicPlaylistURL(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              components.user == nil,
              components.password == nil,
              components.host?.lowercased() == "music.apple.com" else {
            return false
        }
        let segments = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
        guard segments.count >= 3, segments[1] == "playlist", let last = segments.last else {
            return false
        }
        guard last.hasPrefix("pl."), last.count > 3 else { return false }
        let suffix = last.dropFirst(3)
        return suffix.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }

    /// Extracts a numeric Qobuz playlist ID from `open.qobuz.com` / `play.qobuz.com` / `qobuz.com` playlist links.
    public static func extractQobuzPlaylistId(from input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              comps.scheme?.lowercased() == "https",
              comps.user == nil,
              comps.password == nil,
              let host = comps.host?.lowercased(),
              qobuzHosts.contains(host) else {
            return nil
        }
        let segments = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
        guard let idx = segments.firstIndex(of: "playlist"), idx + 1 < segments.count else {
            return nil
        }
        let candidate = segments[idx + 1]
        guard (1...20).contains(candidate.count),
              candidate.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            return nil
        }
        return candidate
    }

    /// Extracts a numeric Deezer playlist ID from `deezer.com` / `www.deezer.com` / `m.deezer.com` playlist links.
    public static func extractDeezerPlaylistId(from input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              comps.scheme?.lowercased() == "https",
              comps.user == nil,
              comps.password == nil,
              let host = comps.host?.lowercased(),
              deezerHosts.contains(host) else {
            return nil
        }
        let segments = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
        guard let idx = segments.firstIndex(of: "playlist"), idx + 1 < segments.count else {
            return nil
        }
        let candidate = segments[idx + 1]
        guard (1...20).contains(candidate.count),
              candidate.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            return nil
        }
        return candidate
    }

    /// True when `url` is an HTTPS Deezer share short-link (`dzr.page.link`, `deezer.page.link`, `link.deezer.com`).
    public static func isDeezerShortLinkURL(_ url: URL) -> Bool {
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              comps.scheme?.lowercased() == "https",
              comps.user == nil,
              comps.password == nil,
              let host = comps.host?.lowercased() else {
            return false
        }
        return deezerShortHosts.contains(host)
    }

    private static func isValidSpotifyId(_ candidate: String) -> Bool {
        candidate.count == 22 && candidate.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    // MARK: - Full Async Load & Loose-Match Retry Pipeline

    /// Fetches a Spotify, Apple Music, Qobuz, Deezer, or YouTube Music playlist link and resolves tracks.
    public static func load(
        link: String,
        language: String?,
        innerTube: InnerTubeClient = .shared,
        qobuzClient: QobuzClient = .shared,
        qobuzCanStream: Bool = false,
        spotifyCookie: String? = nil,
        session: URLSession? = nil,
        onProgress: @escaping @Sendable (Int, Int) -> Void
    ) async throws -> PlaylistLinkPreview {
        let session = session ?? Self.defaultSession
        let cleaned = extractSupportedUrl(from: link) ?? link.trimmingCharacters(in: .whitespacesAndNewlines)

        // 1. Spotify playlist URL or URI (private signed-in session first, public embed fallback)
        if let spotifyId = extractSpotifyPlaylistId(from: cleaned) {
            let fetched = try await fetchSpotifyPlaylist(
                playlistId: spotifyId,
                spotifyCookie: spotifyCookie,
                session: session
            )
            let (songs, missed) = try await resolveTracks(
                fetched.tracks,
                language: language,
                allowLooseMatches: false,
                innerTube: innerTube,
                onProgress: onProgress
            )
            return PlaylistLinkPreview(
                title: fetched.title,
                songs: songs,
                missed: missed,
                partial: fetched.partial,
                coverUrl: fetched.coverUrl
            )
        }

        guard let url = URL(string: cleaned), url.scheme?.lowercased() == "https" else {
            throw PlaylistLinkImportError.unsupportedLink
        }

        // 2. YouTube / YouTube Music playlist link
        if let ytPlaylistId = extractYouTubePlaylistId(from: cleaned) {
            return try await fetchYouTubePlaylist(playlistId: ytPlaylistId, innerTube: innerTube)
        }

        // 3. Qobuz playlist link
        if let qobuzId = extractQobuzPlaylistId(from: cleaned) {
            let fetched = try await fetchQobuzPlaylist(
                playlistId: qobuzId,
                qobuzClient: qobuzClient,
                qobuzCanStream: qobuzCanStream
            )
            let (songs, missed) = try await resolveTracks(
                fetched.tracks,
                language: language,
                allowLooseMatches: false,
                innerTube: innerTube,
                onProgress: onProgress
            )
            return PlaylistLinkPreview(
                title: fetched.title,
                songs: songs,
                missed: missed,
                partial: fetched.partial,
                coverUrl: fetched.coverUrl
            )
        }

        // 4. Deezer playlist link (direct or short-link redirect)
        if let directDeezerId = extractDeezerPlaylistId(from: cleaned) {
            let fetched = try await fetchDeezerPlaylist(playlistId: directDeezerId, session: session)
            let (songs, missed) = try await resolveTracks(
                fetched.tracks,
                language: language,
                allowLooseMatches: false,
                innerTube: innerTube,
                onProgress: onProgress
            )
            return PlaylistLinkPreview(
                title: fetched.title,
                songs: songs,
                missed: missed,
                partial: fetched.partial,
                coverUrl: fetched.coverUrl
            )
        }

        if isDeezerShortLinkURL(url) {
            let resolvedId = try await resolveDeezerShortLink(url: url, session: session)
            let fetched = try await fetchDeezerPlaylist(playlistId: resolvedId, session: session)
            let (songs, missed) = try await resolveTracks(
                fetched.tracks,
                language: language,
                allowLooseMatches: false,
                innerTube: innerTube,
                onProgress: onProgress
            )
            return PlaylistLinkPreview(
                title: fetched.title,
                songs: songs,
                missed: missed,
                partial: fetched.partial,
                coverUrl: fetched.coverUrl
            )
        }

        // 5. Apple Music playlist link
        guard isAppleMusicPlaylistURL(url) else {
            throw PlaylistLinkImportError.unsupportedLink
        }

        let fetched = try await fetchAppleMusicPlaylist(url: url, session: session)
        let (songs, missed) = try await resolveTracks(
            fetched.tracks,
            language: language,
            allowLooseMatches: false,
            innerTube: innerTube,
            onProgress: onProgress
        )
        return PlaylistLinkPreview(
            title: fetched.title,
            songs: songs,
            missed: missed,
            partial: fetched.partial,
            coverUrl: fetched.coverUrl
        )
    }

    /// Retries unmatched tracks using looser matching rules to rescue near-misses without polluting the strict cache.
    public static func retryMissed(
        _ missed: [PlaylistImportTrack],
        language: String?,
        innerTube: InnerTubeClient = .shared,
        onProgress: @escaping @Sendable (Int, Int) -> Void
    ) async throws -> (songs: [Song], stillMissed: [PlaylistImportTrack]) {
        guard !missed.isEmpty else { return ([], []) }
        return try await resolveTracks(
            missed,
            language: language,
            allowLooseMatches: true,
            innerTube: innerTube,
            onProgress: onProgress
        )
    }
}
