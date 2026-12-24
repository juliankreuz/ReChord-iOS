// ReChordNetwork — Native Swift 6 YouTube Music InnerTube (WEB_REMIX) client with Keychain auth & SAPISIDHASH.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import CryptoKit
import Foundation
import ReChordCore

public enum InnerTubeError: Error, LocalizedError, Sendable, Equatable {
    case invalidURL
    case httpStatus(Int)
    case sessionExpired
    case invalidJSON
    case unplayable(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL: return "Invalid InnerTube endpoint URL."
        case .httpStatus(let code): return "YouTube Music responded with HTTP \(code)."
        case .sessionExpired: return "Your YouTube Music session expired. Please sign in again."
        case .invalidJSON: return "Unable to decode YouTube Music response."
        case .unplayable(let reason): return reason
        }
    }
}

/// Captured YouTube Music account session metadata mirroring Android's `YtMusicLoginScreen.kt` `ytcfg` probe.
public struct YouTubeSessionCredentials: Sendable, Equatable, Codable {
    public let cookie: String
    public let dataSyncId: String?
    public let pageId: String?
    public let authUser: String
    public let visitorData: String?
    public let clientVersion: String?
    public let loggedIn: Bool

    public init(
        cookie: String,
        dataSyncId: String? = nil,
        pageId: String? = nil,
        authUser: String = "0",
        visitorData: String? = nil,
        clientVersion: String? = nil,
        loggedIn: Bool = false
    ) {
        self.cookie = cookie
        self.dataSyncId = dataSyncId
        self.pageId = pageId
        self.authUser = authUser.isEmpty ? "0" : authUser
        self.visitorData = visitorData
        self.clientVersion = clientVersion
        self.loggedIn = loggedIn
    }
}

private struct PersistedSessionMetadata: Codable {
    let dataSyncId: String?
    let pageId: String?
    let authUser: String
    let visitorData: String?
    let clientVersion: String?
}

/// Parsed identity from `https://music.youtube.com/` live HTML shell (mirrors Android `Innertube.SessionScope`).
public struct InnerTubeSessionShell: Sendable, Equatable {
    public let loggedIn: Bool
    public let pageId: String?
    public let dataSyncId: String?
    public let authUser: String
    public let visitorData: String?
    public let clientVersion: String?

    public init(
        loggedIn: Bool,
        pageId: String?,
        dataSyncId: String?,
        authUser: String,
        visitorData: String?,
        clientVersion: String?
    ) {
        self.loggedIn = loggedIn
        self.pageId = pageId
        self.dataSyncId = dataSyncId
        self.authUser = authUser
        self.visitorData = visitorData
        self.clientVersion = clientVersion
    }
}

/// Actor-isolated YouTube Music InnerTube client (`WEB_REMIX` + multi-client `player` requests).
public actor InnerTubeClient {
    public static let shared = InnerTubeClient()

    private static let musicBase = "https://music.youtube.com/youtubei/v1"
    private static let youtubeBase = "https://www.youtube.com/youtubei/v1"
    private static let cookieKeychainAccount = "rechord.ytm.sessionCookie"
    private static let metadataKeychainAccount = "rechord.ytm.sessionMetadata"
    private static let visitorRegex = try? NSRegularExpression(pattern: "Cg[A-Za-z0-9_%-]{40,}")
    private static let loggedInRegex = try? NSRegularExpression(pattern: #""LOGGED_IN"\s*:\s*(true|false)"#)
    private static let dataSyncIdRegex = try? NSRegularExpression(pattern: #""DATASYNC_ID"\s*:\s*"([^"]+)""#)
    private static let pageIdRegex = try? NSRegularExpression(pattern: #""DELEGATED_SESSION_ID"\s*:\s*"([^"]+)""#)
    private static let sessionIndexRegex = try? NSRegularExpression(pattern: #""SESSION_INDEX"\s*:\s*"?(\d+)"#)
    private static let visitorDataRegex = try? NSRegularExpression(pattern: #""VISITOR_DATA"\s*:\s*"([^"]+)""#)
    private static let clientVersionRegex = try? NSRegularExpression(pattern: #""INNERTUBE_CLIENT_VERSION"\s*:\s*"([^"]+)""#)

    private let injectedSession: URLSession?
    private var lazySession: URLSession?
    private var overrideLanguageCode: String?
    private var overrideRegionCode: String?
    private var session: URLSession {
        if let injectedSession {
            return injectedSession
        }
        if let lazySession {
            return lazySession
        }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 25
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let created = URLSession(configuration: config)
        lazySession = created
        return created
    }
    private let keychain: KeychainStore
    private var hasLoadedKeychainSession: Bool = false
    private var cookie: String?
    private var visitorData: String?
    private var visitorDataIsSessionBound: Bool = false
    private var webRemixVersion: String = PlayerClientProfile.webRemix.clientVersion
    private var authUser: String = "0"
    private var pageId: String?
    private var dataSyncId: String?
    private var sessionScopeResolved: Bool = false
    private var scopeGeneration: Int = 0
    private var scopeTask: Task<Void, Never>?

    public init(session: URLSession? = nil, keychain: KeychainStore = KeychainStore()) {
        self.injectedSession = session
        self.keychain = keychain
        // Always refresh session scope against live music.youtube.com on cold relaunch (matching Android `Innertube.kt`).
        // Keychain loading is performed lazily inside actor-isolated methods so `InnerTubeClient.shared`
        // initialization never executes synchronous `SecItemCopyMatching` IPC on `@MainActor`.
        self.sessionScopeResolved = false
    }

    /// Loads persisted session cookie and normalized metadata from Keychain once on the actor's
    /// background executor (never on `@MainActor`).
    private func ensureKeychainSessionLoaded() {
        guard !hasLoadedKeychainSession else { return }
        hasLoadedKeychainSession = true

        self.cookie = try? keychain.string(forAccount: Self.cookieKeychainAccount)
        if let rawMeta = try? keychain.string(forAccount: Self.metadataKeychainAccount),
           let data = rawMeta.data(using: .utf8),
           let meta = try? JSONDecoder().decode(PersistedSessionMetadata.self, from: data) {
            let normalizedPageId = Self.nonEmpty(meta.pageId)
            // Self-heal any legacy Keychain entry that stored raw `DATASYNC_ID` containing `"||"`.
            let normalizedSyncId = normalizedPageId ?? Self.normalizeDataSyncId(meta.dataSyncId)
            self.pageId = normalizedPageId
            self.dataSyncId = normalizedSyncId
            self.authUser = meta.authUser.isEmpty ? "0" : meta.authUser
            self.visitorData = Self.nonEmpty(meta.visitorData)
            if let version = Self.nonEmpty(meta.clientVersion), Self.isValidWebRemixVersion(version) {
                self.webRemixVersion = version
            }
            // Persist migrated metadata immediately if raw `||` was cleaned up.
            if normalizedSyncId != meta.dataSyncId {
                let cleaned = PersistedSessionMetadata(
                    dataSyncId: normalizedSyncId,
                    pageId: normalizedPageId,
                    authUser: self.authUser,
                    visitorData: self.visitorData,
                    clientVersion: self.webRemixVersion
                )
                if let encoded = try? JSONEncoder().encode(cleaned),
                   let json = String(data: encoded, encoding: .utf8) {
                    try? keychain.setString(json, forAccount: Self.metadataKeychainAccount)
                }
            }
        }
    }

    // MARK: - DataSyncId & Cookie Hygiene (Android DataSyncId.kt / YtMusicLoginScreen.kt Parity)

    /// Normalizes YouTube's `DATASYNC_ID` (`"<account>||<delegated>"` or `"<account>||"`) to the single ID
    /// Google expects in `context.user.onBehalfOfUser`. Sending a raw value containing `"||"` triggers HTTP 401.
    public static func normalizeDataSyncId(_ raw: String?) -> String? {
        guard let trimmed = nonEmpty(raw) else { return nil }
        guard let separatorRange = trimmed.range(of: "||") else {
            return trimmed
        }
        let after = String(trimmed[separatorRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        if !after.isEmpty {
            return after
        }
        let before = String(trimmed[..<separatorRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        return before.isEmpty ? nil : before
    }

    /// Filters a WebView cookie jar strictly to cookies applicable to `https://music.youtube.com`
    /// (excluding `.google.com` / `accounts.google.com` cookies that collide on `SAPISID` / `SID`)
    /// and deduplicates by cookie name preferring the most specific host (`music.youtube.com` > `.youtube.com`).
    public static func filterYouTubeMusicCookies(_ cookies: [HTTPCookie]) -> String {
        let now = Date()
        var chosen: [String: (specificity: Int, value: String)] = [:]
        for cookie in cookies {
            if let expires = cookie.expiresDate, expires <= now {
                continue
            }
            let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            let specificity: Int
            if domain == "music.youtube.com" {
                specificity = 3
            } else if domain == "youtube.com" {
                specificity = 2
            } else {
                // Exclude google.com, accounts.google.com, studio.youtube.com, etc.
                continue
            }
            if let existing = chosen[cookie.name] {
                if specificity >= existing.specificity {
                    chosen[cookie.name] = (specificity, cookie.value)
                }
            } else {
                chosen[cookie.name] = (specificity, cookie.value)
            }
        }
        return chosen.keys.sorted().compactMap { name in
            guard let entry = chosen[name] else { return nil }
            return "\(name)=\(entry.value)"
        }.joined(separator: "; ")
    }

    /// Parses live `ytcfg` identity fields from the HTML of `https://music.youtube.com/`.
    public static func parseSessionShell(html: String) -> InnerTubeSessionShell {
        let loggedIn = firstCapture(loggedInRegex, in: html) == "true"
        let clientVersion = nonEmpty(firstCapture(clientVersionRegex, in: html))
            .flatMap { isValidWebRemixVersion($0) ? $0 : nil }
        guard loggedIn else {
            return InnerTubeSessionShell(
                loggedIn: false,
                pageId: nil,
                dataSyncId: nil,
                authUser: "0",
                visitorData: nil,
                clientVersion: clientVersion
            )
        }
        let pageId = nonEmpty(firstCapture(pageIdRegex, in: html))
        let dataSyncId = pageId ?? normalizeDataSyncId(firstCapture(dataSyncIdRegex, in: html))
        let authUser = nonEmpty(firstCapture(sessionIndexRegex, in: html)) ?? "0"
        let visitorData = nonEmpty(firstCapture(visitorDataRegex, in: html))
        return InnerTubeSessionShell(
            loggedIn: true,
            pageId: pageId,
            dataSyncId: dataSyncId,
            authUser: authUser,
            visitorData: visitorData,
            clientVersion: clientVersion
        )
    }

    /// Builds an authentic iOS/iPadOS Mobile Safari User-Agent matching WebKit's real browser fingerprint.
    /// Avoids spoofing desktop Windows Chrome inside `WKWebView`, which triggers Google's "browser may not be secure" block.
    public static func mobileSafariUserAgent(systemVersion: String, isPad: Bool = false) -> String {
        let components = systemVersion
            .split(separator: ".")
            .compactMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        let major = components.first ?? 18
        let minor = components.count > 1 ? components[1] : 5
        let dottedVersion = "\(major).\(minor)"
        let underscoredVersion = "\(major)_\(minor)"
        if isPad {
            return "Mozilla/5.0 (iPad; CPU OS \(underscoredVersion) like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(dottedVersion) Mobile/15E148 Safari/604.1"
        }
        return "Mozilla/5.0 (iPhone; CPU iPhone OS \(underscoredVersion) like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(dottedVersion) Mobile/15E148 Safari/604.1"
    }

    // MARK: - Account Session & SAPISIDHASH

    public var isSignedIn: Bool {
        ensureKeychainSessionLoaded()
        guard let cookie, !cookie.isEmpty else { return false }
        return Self.extractSAPISID(fromCookie: cookie) != nil
    }

    public func setSession(_ credentials: YouTubeSessionCredentials?) {
        hasLoadedKeychainSession = true
        scopeGeneration += 1
        scopeTask?.cancel()
        scopeTask = nil

        let trimmedCookie = Self.nonEmpty(credentials?.cookie)
        guard let credentials, let normalizedCookie = trimmedCookie else {
            cookie = nil
            visitorData = nil
            visitorDataIsSessionBound = false
            pageId = nil
            dataSyncId = nil
            authUser = "0"
            webRemixVersion = PlayerClientProfile.webRemix.clientVersion
            sessionScopeResolved = false
            try? keychain.remove(account: Self.cookieKeychainAccount)
            try? keychain.remove(account: Self.metadataKeychainAccount)
            return
        }

        let cleanPageId = Self.nonEmpty(credentials.pageId)
        let cleanDataSyncId = cleanPageId ?? Self.normalizeDataSyncId(credentials.dataSyncId)
        let cleanVisitor = Self.nonEmpty(credentials.visitorData)
        let cleanVersion = Self.nonEmpty(credentials.clientVersion)
            .flatMap { Self.isValidWebRemixVersion($0) ? $0 : nil }
        let cleanAuthUser = Self.nonEmpty(credentials.authUser) ?? "0"

        cookie = normalizedCookie
        if credentials.loggedIn {
            // Verified live page capture (mirrors Android `adoptSessionScope`).
            // Only skip the desktop shell fetch if we already received a valid `1.x` WEB_REMIX version.
            pageId = cleanPageId
            dataSyncId = cleanDataSyncId
            authUser = cleanAuthUser
            visitorData = cleanVisitor
            visitorDataIsSessionBound = cleanVisitor != nil
            sessionScopeResolved = (cleanVersion != nil)
        } else {
            // Manual cookie paste or unverified metadata: defer scope hydration to live `fetchSessionScope()`.
            pageId = cleanPageId
            dataSyncId = cleanDataSyncId
            authUser = cleanAuthUser
            visitorData = cleanVisitor
            visitorDataIsSessionBound = false
            sessionScopeResolved = false
        }

        if let cleanVersion {
            webRemixVersion = cleanVersion
        } else {
            webRemixVersion = PlayerClientProfile.webRemix.clientVersion
        }

        persistCurrentSession()
    }

    public func setSessionCookie(_ newCookie: String?) {
        if let trimmed = Self.nonEmpty(newCookie) {
            setSession(YouTubeSessionCredentials(cookie: trimmed))
        } else {
            setSession(nil)
        }
    }

    public func currentCookie() -> String? {
        ensureKeychainSessionLoaded()
        return cookie
    }

    public func currentSessionCredentials() -> YouTubeSessionCredentials? {
        ensureKeychainSessionLoaded()
        guard let cookie, !cookie.isEmpty else { return nil }
        return YouTubeSessionCredentials(
            cookie: cookie,
            dataSyncId: dataSyncId,
            pageId: pageId,
            authUser: authUser,
            visitorData: visitorData,
            clientVersion: webRemixVersion,
            loggedIn: sessionScopeResolved
        )
    }

    /// Extracts `SAPISID`, `__Secure-3PAPISID`, or `__Secure-1PAPISID` from a Cookie header string.
    public static func extractSAPISID(fromCookie cookie: String) -> String? {
        let pairs = cookie.split(separator: ";")
        var thirdPartyFallback: String?
        var firstPartyFallback: String?
        for pair in pairs {
            let trimmed = pair.trimmingCharacters(in: .whitespaces)
            guard let eq = trimmed.firstIndex(of: "=") else { continue }
            let key = String(trimmed[..<eq]).trimmingCharacters(in: .whitespaces)
            let value = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            guard !value.isEmpty else { continue }
            if key == "SAPISID" {
                return value
            }
            if key == "__Secure-3PAPISID" {
                thirdPartyFallback = value
            } else if key == "__Secure-1PAPISID" {
                firstPartyFallback = value
            }
        }
        return thirdPartyFallback ?? firstPartyFallback
    }

    /// Computes Google's `SAPISIDHASH <unix>_<sha1(unix + " " + sapisid + " " + origin)>` Authorization header.
    public static func sapisidHash(
        sapisid: String,
        origin: String = PlayerClientProfile.musicOrigin,
        timestampSeconds: Int = Int(Date().timeIntervalSince1970)
    ) -> String {
        let payload = "\(timestampSeconds) \(sapisid) \(origin)"
        let digest = Insecure.SHA1.hash(data: Data(payload.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return "SAPISIDHASH \(timestampSeconds)_\(hex)"
    }

    // MARK: - Session Scope & Visitor Data Hydration

    /// Hydrates live `LOGGED_IN`, normalized `DATASYNC_ID`, `DELEGATED_SESSION_ID`, `SESSION_INDEX`,
    /// `VISITOR_DATA`, and `INNERTUBE_CLIENT_VERSION` from `https://music.youtube.com/` on relaunch or 401.
    public func ensureSessionScope(
        force: Bool = false,
        preserveSelectedBrandChannel: Bool = true
    ) async {
        ensureKeychainSessionLoaded()
        guard let activeCookie = cookie, !activeCookie.isEmpty else { return }
        if !force && sessionScopeResolved { return }

        if let existingTask = scopeTask {
            if !force {
                await existingTask.value
                return
            }
            existingTask.cancel()
            scopeTask = nil
        }

        scopeGeneration += 1
        let gen = scopeGeneration
        let task = Task { [weak self] in
            guard let self else { return }
            await self.performSessionScopeFetch(
                expectedCookie: activeCookie,
                expectedGeneration: gen,
                preserveSelectedBrandChannel: preserveSelectedBrandChannel
            )
        }
        scopeTask = task
        await task.value
        if scopeGeneration == gen {
            scopeTask = nil
        }
    }

    private func performSessionScopeFetch(
        expectedCookie: String,
        expectedGeneration: Int,
        preserveSelectedBrandChannel: Bool
    ) async {
        guard let url = URL(string: "\(PlayerClientProfile.musicOrigin)/") else {
            sessionScopeResolved = true
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(PlayerClientProfile.webUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(effectiveAcceptLanguageHeader(), forHTTPHeaderField: "Accept-Language")
        request.setValue(expectedCookie, forHTTPHeaderField: "Cookie")
        request.setValue(authUser, forHTTPHeaderField: "X-Goog-AuthUser")
        if preserveSelectedBrandChannel, let activePageId = pageId, !activePageId.isEmpty {
            request.setValue(activePageId, forHTTPHeaderField: "X-Goog-PageId")
        }
        if let sapisid = Self.extractSAPISID(fromCookie: expectedCookie) {
            request.setValue(
                Self.sapisidHash(sapisid: sapisid, origin: PlayerClientProfile.musicOrigin),
                forHTTPHeaderField: "Authorization"
            )
        }

        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let html = String(data: data, encoding: .utf8) else {
            // Network/offline failure: keep normalized cached scope rather than clobbering credentials.
            if !Task.isCancelled && scopeGeneration == expectedGeneration && cookie == expectedCookie {
                sessionScopeResolved = true
            }
            return
        }

        // Guard against account or Brand-channel profile switching while fetch was in flight.
        guard scopeGeneration == expectedGeneration && cookie == expectedCookie else { return }

        let shell = Self.parseSessionShell(html: html)
        if let version = shell.clientVersion {
            webRemixVersion = version
        }
        if shell.loggedIn {
            // Preserve an explicitly selected Brand channel across cold relaunches when the generic
            // HTML shell reports no `DELEGATED_SESSION_ID` (`shell.pageId == nil`).
            if preserveSelectedBrandChannel, let activeBrandPageId = pageId, !activeBrandPageId.isEmpty, shell.pageId == nil {
                if dataSyncId == nil {
                    dataSyncId = activeBrandPageId
                }
            } else {
                pageId = shell.pageId
                dataSyncId = shell.dataSyncId
            }
            authUser = shell.authUser
            if let shellVisitor = shell.visitorData {
                visitorData = shellVisitor
                visitorDataIsSessionBound = true
            }
        } else {
            // Shell reported signed-out: NEVER send an unverified `onBehalfOfUser` or `X-Goog-PageId`.
            pageId = nil
            dataSyncId = nil
            authUser = "0"
            visitorDataIsSessionBound = false
        }
        sessionScopeResolved = true
        persistCurrentSession()
    }

    public func ensureVisitorData(forceRefresh: Bool = false) async -> String? {
        ensureKeychainSessionLoaded()
        if !forceRefresh, let visitorData, !visitorData.isEmpty {
            return visitorData
        }
        guard let url = URL(string: "https://www.youtube.com/sw.js_data") else { return visitorData }
        var req = URLRequest(url: url)
        req.setValue(PlayerClientProfile.webUserAgent, forHTTPHeaderField: "User-Agent")
        if let (data, _) = try? await session.data(for: req),
           let text = String(data: data, encoding: .utf8),
           let regex = Self.visitorRegex {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            if let match = regex.firstMatch(in: text, range: range),
               let swiftRange = Range(match.range, in: text) {
                let minted = String(text[swiftRange])
                self.visitorData = minted
                self.visitorDataIsSessionBound = false
                return minted
            }
        }
        return visitorData
    }

    // MARK: - Public Endpoints

    public func browseHome() async throws -> BrowsePage {
        let json = try await postMusic(endpoint: "browse", bodyExtras: ["browseId": "FEmusic_home"])
        return InnerTubeParser.parseBrowsePage(json)
    }

    public func browseContinuation(token: String) async throws -> BrowsePage {
        let json = try await postMusic(
            endpoint: "browse",
            queryItems: [
                URLQueryItem(name: "ctoken", value: token),
                URLQueryItem(name: "continuation", value: token),
                URLQueryItem(name: "type", value: "next"),
            ],
            bodyExtras: ["continuation": token]
        )
        return InnerTubeParser.parseHomeContinuation(json)
    }

    public func browseHistory() async throws -> [Song] {
        guard isSignedIn else { return [] }
        let json = try await postMusic(endpoint: "browse", bodyExtras: ["browseId": "FEmusic_history"])
        return InnerTubeParser.parseHistorySongs(json)
    }

    /// Fetches the active signed-in YouTube Music account profile (name, email/handle, avatar URL).
    public func accountMenu() async throws -> YouTubeAccountInfo? {
        guard isSignedIn else { return nil }
        let json = try await postMusic(endpoint: "account/account_menu", bodyExtras: [:])
        return InnerTubeParser.parseAccount(json)
    }

    // MARK: - Watch Queue / Radio Endpoints (Android Innertube.kt Parity)

    /// Fetches the YouTube Music `RDAMVM` audio-only radio watch queue seeded by `videoId`.
    public func next(videoId: String) async throws -> [String: Any] {
        try await postMusic(
            endpoint: "next",
            bodyExtras: [
                "videoId": videoId,
                "playlistId": "RDAMVM\(videoId)",
                "isAudioOnly": true,
            ]
        )
    }

    /// Fetches a YouTube Music watch queue started from a playlist (radio, mix, or editorial playlist)
    /// with `isAudioOnly: true` so YouTube Music pairs videos with their catalog `ATV` song counterparts.
    public func nextPlaylist(
        playlistId: String,
        videoId: String? = nil,
        params: String? = nil
    ) async throws -> [String: Any] {
        var extras: [String: Any] = [
            "playlistId": playlistId,
            "isAudioOnly": true,
        ]
        if let videoId, !videoId.isEmpty {
            extras["videoId"] = videoId
        }
        if let params, !params.isEmpty {
            extras["params"] = params
        }
        return try await postMusic(endpoint: "next", bodyExtras: extras)
    }

    /// Fetches the next continuation page of a watch queue.
    public func nextQueuePage(continuation token: String) async throws -> [String: Any] {
        try await postMusic(
            endpoint: "next",
            queryItems: [
                URLQueryItem(name: "ctoken", value: token),
                URLQueryItem(name: "continuation", value: token),
                URLQueryItem(name: "type", value: "next"),
            ],
            bodyExtras: ["continuation": token]
        )
    }

    /// High-level helper returning the parsed music-first `RDAMVM` watch queue page for a seed track.
    public func watchRadioQueue(
        seedVideoId: String,
        continuation: String? = nil,
        preferAudio: Bool = true
    ) async throws -> WatchQueuePage {
        let json: [String: Any]
        if let continuation, !continuation.isEmpty {
            json = try await nextQueuePage(continuation: continuation)
        } else {
            json = try await nextPlaylist(playlistId: "RDAMVM\(seedVideoId)", videoId: seedVideoId)
        }
        return InnerTubeParser.parseWatchQueue(json, preferAudio: preferAudio, preferVideo: !preferAudio)
    }

    /// High-level helper returning a playlist's tracks resolved through `next` as catalog audio (`ATV`) where paired.
    public func watchPlaylistAsAudio(
        playlistId: String,
        videoId: String? = nil,
        params: String? = nil
    ) async throws -> WatchQueuePage {
        let json = try await nextPlaylist(playlistId: playlistId, videoId: videoId, params: params)
        return InnerTubeParser.parseWatchQueue(json, preferAudio: true, preferVideo: false)
    }

    /// Lists Personal + Brand YouTube channels available under the current Google cookie via InnerTube.
    public func accountsList() async throws -> [YouTubeAccountChannel] {
        guard isSignedIn else { return [] }
        let json = try await postMusic(endpoint: "account/accounts_list", bodyExtras: [:])
        return InnerTubeParser.parseAccountChannels(json)
    }

    /// Fallback channel switcher endpoint (`www.youtube.com/getAccountSwitcherEndpoint`) returning XSSI-prefixed JSON.
    public func accountSwitcher() async throws -> [YouTubeAccountChannel] {
        guard isSignedIn, let cookie, !cookie.isEmpty else { return [] }
        await ensureSessionScope()
        guard let url = URL(string: "\(PlayerClientProfile.youtubeOrigin)/getAccountSwitcherEndpoint") else {
            throw InnerTubeError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(PlayerClientProfile.webUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(effectiveAcceptLanguageHeader(), forHTTPHeaderField: "Accept-Language")
        request.setValue(PlayerClientProfile.youtubeOrigin, forHTTPHeaderField: "X-Origin")
        request.setValue("\(PlayerClientProfile.youtubeOrigin)/", forHTTPHeaderField: "Referer")
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        request.setValue(authUser, forHTTPHeaderField: "X-Goog-AuthUser")
        if let sapisid = Self.extractSAPISID(fromCookie: cookie) {
            request.setValue(
                Self.sapisidHash(sapisid: sapisid, origin: PlayerClientProfile.youtubeOrigin),
                forHTTPHeaderField: "Authorization"
            )
        }

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw InnerTubeError.httpStatus(http.statusCode)
        }
        let cleanedData = Self.stripXSSIPrefix(data)
        guard let json = try JSONSerialization.jsonObject(with: cleanedData) as? [String: Any] else {
            throw InnerTubeError.invalidJSON
        }
        return InnerTubeParser.parseAccountChannels(json)
    }

    /// Strips Google's XSSI protection prefix (`)]}'` + optional newline/whitespace) before JSON decoding.
    public static func stripXSSIPrefix(_ data: Data) -> Data {
        guard let raw = String(data: data, encoding: .utf8) else { return data }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix(")]}'") else { return data }
        let stripped = String(trimmed.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines)
        return Data(stripped.utf8)
    }

    public func browseExplore() async throws -> BrowsePage {
        let json = try await postMusic(endpoint: "browse", bodyExtras: ["browseId": "FEmusic_explore"])
        return InnerTubeParser.parseBrowsePage(json)
    }

    public func browseMoodAndGenres() async throws -> [MoodGenreSection] {
        let json = try await postMusic(endpoint: "browse", bodyExtras: ["browseId": "FEmusic_moods_and_genres"])
        return InnerTubeParser.parseMoodAndGenres(json)
    }

    public func browseMoodCategory(params: String) async throws -> BrowsePage {
        try await browse(browseId: TopPickMood.categoryBrowseId, params: params)
    }

    public func browseLibrary() async throws -> BrowsePage {
        let json = try await postMusic(endpoint: "browse", bodyExtras: ["browseId": "FEmusic_library_landing"])
        return InnerTubeParser.parseBrowsePage(json)
    }

    /// Mirrors Android `YtMusicRepository.library()` — fetches YouTube Music's library feeds in parallel
    /// with full continuation pagination (`VLLM` Liked Music, `FEmusic_liked_videos` Songs,
    /// Playlists, Albums, Artists, Subscriptions, Podcasts), propagating auth/network failures instead of returning empty.
    public func browseLibraryFeeds() async throws -> LibraryFeedSyncResult {
        guard isSignedIn else { return LibraryFeedSyncResult() }
        // Resolve session scope once upfront before fanning out parallel library requests.
        await ensureSessionScope()

        let collectionFeeds: [(id: String, title: String, layout: BrowseShelfLayout)] = [
            ("FEmusic_liked_playlists", "Playlists", .carousel),
            ("FEmusic_liked_albums", "Albums", .carousel),
            ("FEmusic_library_corpus_track_artists", "Artists", .carousel),
            ("FEmusic_library_corpus_artists", "Subscriptions", .carousel),
            ("FEmusic_library_non_music_audio_list", "Podcasts", .carousel),
        ]

        async let likedResultTask: Result<(songs: [Song], continuation: String?), Error> = {
            do {
                return .success(try await self.browsePlaylistSongsPaged(browseId: "VLLM", maxPages: 3))
            } catch {
                return .failure(error)
            }
        }()

        async let librarySongsResultTask: Result<[Song], Error> = {
            do {
                let items = try await self.browseLibraryItemsPaged(browseId: "FEmusic_liked_videos", maxPages: 5)
                let songs: [Song] = items.compactMap { item in
                    if case .song(let song) = item { return song }
                    return nil
                }
                return .success(songs)
            } catch {
                return .failure(error)
            }
        }()

        let collectionOutcomes: [(Int, Result<BrowseShelf?, Error>)] = await withTaskGroup(
            of: (Int, Result<BrowseShelf?, Error>).self
        ) { group in
            for (idx, feed) in collectionFeeds.enumerated() {
                group.addTask {
                    do {
                        let items = try await self.browseLibraryItemsPaged(browseId: feed.id, maxPages: 10)
                        guard !items.isEmpty else { return (idx, .success(nil)) }
                        let shelf = BrowseShelf(
                            id: feed.id,
                            title: feed.title,
                            items: items,
                            layout: feed.layout,
                            moreBrowseId: feed.id
                        )
                        return (idx, .success(shelf))
                    } catch {
                        return (idx, .failure(error))
                    }
                }
            }
            var out: [(Int, Result<BrowseShelf?, Error>)] = []
            for await outcome in group {
                out.append(outcome)
            }
            return out.sorted { $0.0 < $1.0 }
        }

        let likedOutcome = await likedResultTask
        let librarySongsOutcome = await librarySongsResultTask

        var successCount = 0
        var sessionExpiredError: Error?
        var firstError: Error?

        func recordError(_ error: Error) {
            if let ytError = error as? InnerTubeError, ytError == .sessionExpired {
                sessionExpiredError = ytError
            }
            if firstError == nil {
                firstError = error
            }
        }

        var likedSongs: [Song] = []
        var likedContinuation: String?
        switch likedOutcome {
        case .success(let liked):
            successCount += 1
            likedSongs = liked.songs
            likedContinuation = liked.continuation
        case .failure(let error):
            recordError(error)
        }

        var librarySongs: [Song] = []
        switch librarySongsOutcome {
        case .success(let songs):
            successCount += 1
            let likedIds = Set(likedSongs.map(\.videoId))
            librarySongs = songs.filter { !likedIds.contains($0.videoId) }
            if librarySongs.isEmpty {
                librarySongs = songs
            }
        case .failure(let error):
            recordError(error)
        }

        var orderedShelves: [BrowseShelf] = []
        for (_, outcome) in collectionOutcomes {
            switch outcome {
            case .success(let shelf):
                successCount += 1
                if let shelf {
                    orderedShelves.append(shelf)
                }
            case .failure(let error):
                recordError(error)
            }
        }

        if successCount == 0 {
            if let sessionExpiredError {
                throw sessionExpiredError
            }
            if let firstError {
                throw firstError
            }
        }

        // Ensure a Liked Music collection tile leads Playlists when signed in (matching Android).
        if !likedSongs.isEmpty {
            let countLabel = likedContinuation != nil
                ? "\(likedSongs.count)+ songs"
                : "\(likedSongs.count) songs"
            let likedCollection = BrowseCollection(
                browseId: "VLLM",
                title: "Liked Music",
                subtitle: countLabel,
                thumbnailURL: likedSongs.first?.thumbnailURL,
                kind: .playlist
            )
            if let playlistIdx = orderedShelves.firstIndex(where: { $0.id == "FEmusic_liked_playlists" }) {
                var items = orderedShelves[playlistIdx].items
                let hasLiked = items.contains { item in
                    if case .collection(let col) = item {
                        return col.browseId == "VLLM"
                            || col.browseId == "VL_LM"
                            || col.title.caseInsensitiveCompare("Liked Music") == .orderedSame
                    }
                    return false
                }
                if !hasLiked {
                    items.insert(.collection(likedCollection), at: 0)
                    let old = orderedShelves[playlistIdx]
                    orderedShelves[playlistIdx] = BrowseShelf(
                        id: old.id,
                        title: old.title,
                        items: items,
                        layout: old.layout,
                        moreBrowseId: old.moreBrowseId,
                        moreParams: old.moreParams
                    )
                }
            } else {
                orderedShelves.insert(
                    BrowseShelf(
                        id: "FEmusic_liked_playlists",
                        title: "Playlists",
                        items: [.collection(likedCollection)],
                        layout: .carousel,
                        moreBrowseId: "FEmusic_liked_playlists"
                    ),
                    at: 0
                )
            }
        }

        return LibraryFeedSyncResult(
            shelves: orderedShelves,
            likedSongs: likedSongs,
            librarySongs: librarySongs,
            likedContinuationToken: likedContinuation
        )
    }

    /// Paginates a single YouTube Music Library feed (`FEmusic_liked_*`, `FEmusic_library_*`) up to `maxPages`.
    private func browseLibraryItemsPaged(browseId: String, maxPages: Int = 10) async throws -> [BrowseItem] {
        let firstJson = try await postMusic(endpoint: "browse", bodyExtras: ["browseId": browseId])
        var page = InnerTubeParser.parseLibraryItemPage(firstJson)
        var allItems: [BrowseItem] = []
        var seen = Set<String>()
        for item in page.items where seen.insert(item.id).inserted {
            allItems.append(item)
        }

        var pagesFetched = 1
        while pagesFetched < maxPages, let token = page.continuationToken, !token.isEmpty {
            let nextJson = try await postBrowseContinuation(token: token)
            let nextPage = InnerTubeParser.parseLibraryItemPage(nextJson)
            var addedAny = false
            for item in nextPage.items where seen.insert(item.id).inserted {
                allItems.append(item)
                addedAny = true
            }
            pagesFetched += 1
            if !addedAny || nextPage.continuationToken == token {
                break
            }
            page = nextPage
        }
        return allItems
    }

    /// Paginates a playlist shelf (`VLLM` Liked Music) strictly without `"Suggestions"` items.
    private func browsePlaylistSongsPaged(browseId: String, maxPages: Int = 3) async throws -> (songs: [Song], continuation: String?) {
        let firstJson = try await postMusic(endpoint: "browse", bodyExtras: ["browseId": browseId])
        var page = InnerTubeParser.parsePlaylistShelf(firstJson)
        var allSongs: [Song] = []
        var seenIds = Set<String>()
        for song in page.songs where seenIds.insert(song.videoId).inserted {
            allSongs.append(song)
        }

        var pagesFetched = 1
        var nextToken = page.continuationToken
        while pagesFetched < maxPages, let token = nextToken, !token.isEmpty {
            let nextJson = try await postBrowseContinuation(token: token)
            let nextPage = InnerTubeParser.parsePlaylistShelf(nextJson)
            var addedAny = false
            for song in nextPage.songs where seenIds.insert(song.videoId).inserted {
                allSongs.append(song)
                addedAny = true
            }
            pagesFetched += 1
            if !addedAny || nextPage.continuationToken == token {
                nextToken = nil
                break
            }
            nextToken = nextPage.continuationToken
        }
        return (allSongs, nextToken)
    }

    /// Loads one continuation page for a playlist shelf (`VLLM` or playlist detail).
    public func browsePlaylistContinuation(token: String) async throws -> PlaylistShelfPage {
        let json = try await postBrowseContinuation(token: token)
        return InnerTubeParser.parsePlaylistShelf(json)
    }

    private func postBrowseContinuation(token: String) async throws -> [String: Any] {
        try await postMusic(
            endpoint: "browse",
            queryItems: [
                URLQueryItem(name: "ctoken", value: token),
                URLQueryItem(name: "continuation", value: token),
                URLQueryItem(name: "type", value: "next"),
            ],
            bodyExtras: ["continuation": token]
        )
    }

    /// Creates a new private/unlisted/public YouTube Music playlist, optionally seeded with initial `videoIds`,
    /// and returns its canonical `playlistId` (without any leading `VL` prefix).
    public func createPlaylist(
        title: String,
        description: String = "",
        privacyStatus: String = "PRIVATE",
        videoIds: [String] = []
    ) async throws -> String? {
        guard isSignedIn else { throw InnerTubeError.sessionExpired }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var extras: [String: Any] = [
            "title": trimmed,
            "description": description,
            "privacyStatus": privacyStatus,
        ]
        let cleanIds = videoIds
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !cleanIds.isEmpty {
            extras["videoIds"] = cleanIds
        }
        let json = try await postMusic(
            endpoint: "playlist/create",
            bodyExtras: extras
        )
        if let errorObj = json["error"] as? [String: Any] {
            let status = (errorObj["status"] as? String)
                ?? (errorObj["message"] as? String)
                ?? "Playlist creation failed"
            throw InnerTubeError.unplayable(status)
        }
        if let rawId = (json["playlistId"] as? String) ?? Self.findNestedString(in: json, key: "playlistId") {
            let canonical = Self.canonicalPlaylistId(rawId)
            return canonical.isEmpty ? nil : canonical
        }
        return nil
    }

    /// Recursively searches a JSON object/array for the first non-empty string value matching `key`.
    private static func findNestedString(in value: Any, key: String) -> String? {
        if let dict = value as? [String: Any] {
            if let direct = dict[key] as? String, !direct.isEmpty {
                return direct
            }
            for child in dict.values {
                if let found = findNestedString(in: child, key: key) {
                    return found
                }
            }
        } else if let array = value as? [Any] {
            for item in array {
                if let found = findNestedString(in: item, key: key) {
                    return found
                }
            }
        }
        return nil
    }

    /// Normalizes a YouTube Music playlist ID by stripping any leading `VL` browse prefix.
    public static func canonicalPlaylistId(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("VL"), trimmed.count > 2 {
            return String(trimmed.dropFirst(2))
        }
        return trimmed
    }

    /// Executes one or more YouTube Music `browse/edit_playlist` actions.
    @discardableResult
    public func editPlaylist(playlistId: String, actions: [[String: Any]]) async throws -> [String: Any] {
        guard isSignedIn else { throw InnerTubeError.sessionExpired }
        let cleanId = Self.canonicalPlaylistId(playlistId)
        guard !cleanId.isEmpty, !actions.isEmpty else { return [:] }
        return try await postMusic(
            endpoint: "browse/edit_playlist",
            bodyExtras: [
                "playlistId": cleanId,
                "actions": actions,
            ]
        )
    }

    /// Adds one or more YouTube video IDs to a user playlist (`ACTION_ADD_VIDEO`).
    public func addSongsToPlaylist(playlistId: String, videoIds: [String]) async throws {
        let cleanIds = videoIds.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !cleanIds.isEmpty else { return }
        let actions: [[String: Any]] = cleanIds.map { vid in
            [
                "action": "ACTION_ADD_VIDEO",
                "addedVideoId": vid,
                "dedupeOption": "DEDUPE_OPTION_SKIP",
            ]
        }
        _ = try await editPlaylist(playlistId: playlistId, actions: actions)
    }

    /// Removes a track from a user playlist (`ACTION_REMOVE_VIDEO`).
    public func removeSongFromPlaylist(playlistId: String, videoId: String, setVideoId: String?) async throws {
        var action: [String: Any] = [
            "action": "ACTION_REMOVE_VIDEO",
            "removedVideoId": videoId,
        ]
        if let setVideoId, !setVideoId.isEmpty {
            action["setVideoId"] = setVideoId
        }
        _ = try await editPlaylist(playlistId: playlistId, actions: [action])
    }

    /// Renames a user playlist and optionally updates its description.
    public func renamePlaylist(playlistId: String, title: String, description: String? = nil) async throws {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return }
        var actions: [[String: Any]] = [
            ["action": "ACTION_SET_PLAYLIST_NAME", "playlistName": trimmedTitle],
        ]
        if let description {
            actions.append(["action": "ACTION_SET_PLAYLIST_DESCRIPTION", "playlistDescription": description])
        }
        _ = try await editPlaylist(playlistId: playlistId, actions: actions)
    }

    /// Deletes a user-owned YouTube Music playlist.
    public func deletePlaylist(playlistId: String) async throws {
        guard isSignedIn else { throw InnerTubeError.sessionExpired }
        let cleanId = Self.canonicalPlaylistId(playlistId)
        guard !cleanId.isEmpty else { return }
        _ = try await postMusic(
            endpoint: "playlist/delete",
            bodyExtras: ["playlistId": cleanId]
        )
    }

    /// Builds the InnerTube `ACTION_SET_CUSTOM_THUMBNAIL` payload for a Scotty blob ID.
    public nonisolated static func buildSetCustomThumbnailAction(blobId: String) -> [String: Any] {
        [
            "action": "ACTION_SET_CUSTOM_THUMBNAIL",
            "addedCustomThumbnail": [
                "imageKey": [
                    "type": "PLAYLIST_IMAGE_TYPE_CUSTOM_THUMBNAIL",
                    "name": "studio_square_thumbnail",
                ],
                "playlistScottyEncryptedBlobId": blobId,
            ],
        ]
    }

    /// Extracts the encrypted Scotty blob ID from YouTube Music's upload response body.
    public nonisolated static func parseScottyBlobId(_ rawBody: String) -> String? {
        var trimmed = rawBody.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix(")]}'") {
            trimmed = String(trimmed.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !trimmed.isEmpty, !trimmed.hasPrefix("<"),
              let data = trimmed.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        if let top = (json["encryptedBlobId"] as? String) ?? (json["playlistScottyEncryptedBlobId"] as? String),
           !top.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return top
        }
        if let nested = json["data"] as? [String: Any],
           let inner = (nested["encryptedBlobId"] as? String) ?? (nested["playlistScottyEncryptedBlobId"] as? String),
           !inner.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return inner
        }
        return nil
    }

    /// Verifies that a Scotty resumable upload redirect URL stays strictly on HTTPS `*.youtube.com` / `*.google.com`.
    public nonisolated static func isAllowedUploadUrl(_ rawURL: String) -> Bool {
        guard let url = URL(string: rawURL),
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased() else {
            return false
        }
        return host == "youtube.com" || host.hasSuffix(".youtube.com")
            || host == "google.com" || host.hasSuffix(".google.com")
    }

    /// Uploads a square JPEG/PNG cover image via YouTube Music's Scotty resumable endpoint and binds it to `playlistId`.
    public func uploadPlaylistCover(
        playlistId: String,
        imageData: Data,
        mimeType: String = "image/jpeg"
    ) async throws {
        guard isSignedIn, let cookie else { throw InnerTubeError.sessionExpired }
        guard !imageData.isEmpty else { throw InnerTubeError.unplayable("Cover image data is empty.") }

        let startURLString = "\(PlayerClientProfile.musicOrigin)/playlist_image_upload/playlist_custom_thumbnail"
        guard let startURL = URL(string: startURLString) else { throw InnerTubeError.invalidURL }

        func makeUploadRequest(url: URL) -> URLRequest {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 30
            req.setValue(PlayerClientProfile.musicOrigin, forHTTPHeaderField: "Origin")
            req.setValue(PlayerClientProfile.musicOrigin, forHTTPHeaderField: "X-Origin")
            req.setValue("\(PlayerClientProfile.musicOrigin)/", forHTTPHeaderField: "Referer")
            req.setValue(PlayerClientProfile.webRemix.clientId, forHTTPHeaderField: "X-YouTube-Client-Name")
            req.setValue(webRemixVersion, forHTTPHeaderField: "X-YouTube-Client-Version")
            if let visitorData { req.setValue(visitorData, forHTTPHeaderField: "X-Goog-Visitor-Id") }
            applyAuthHeaders(
                to: &req,
                cookie: cookie,
                origin: PlayerClientProfile.musicOrigin,
                includeDelegatedScope: true
            )
            return req
        }

        // Step 1: Initiate Scotty resumable upload session
        var startReq = makeUploadRequest(url: startURL)
        startReq.setValue("start", forHTTPHeaderField: "X-Goog-Upload-Command")
        startReq.setValue("resumable", forHTTPHeaderField: "X-Goog-Upload-Protocol")
        startReq.setValue(String(imageData.count), forHTTPHeaderField: "X-Goog-Upload-Header-Content-Length")
        startReq.setValue(mimeType, forHTTPHeaderField: "X-Goog-Upload-Header-Content-Type")

        let (_, startResp) = try await session.data(for: startReq)
        guard let startHTTP = startResp as? HTTPURLResponse,
              (200...299).contains(startHTTP.statusCode),
              let uploadURLRaw = startHTTP.value(forHTTPHeaderField: "X-Goog-Upload-URL"),
              Self.isAllowedUploadUrl(uploadURLRaw),
              let uploadURL = URL(string: uploadURLRaw) else {
            throw InnerTubeError.unplayable("YouTube Music couldn't update this cover. Your account may need verification.")
        }

        // Step 2: Upload bytes and finalize
        var finalizeReq = makeUploadRequest(url: uploadURL)
        finalizeReq.setValue("upload, finalize", forHTTPHeaderField: "X-Goog-Upload-Command")
        finalizeReq.setValue("0", forHTTPHeaderField: "X-Goog-Upload-Offset")
        finalizeReq.setValue(mimeType, forHTTPHeaderField: "Content-Type")
        finalizeReq.httpBody = imageData

        let (finalizeData, finalizeResp) = try await session.data(for: finalizeReq)
        guard let finalizeHTTP = finalizeResp as? HTTPURLResponse,
              (200...299).contains(finalizeHTTP.statusCode),
              let bodyText = String(data: finalizeData, encoding: .utf8),
              let blobId = Self.parseScottyBlobId(bodyText) else {
            throw InnerTubeError.invalidJSON
        }

        // Step 3: Commit custom thumbnail to playlist
        _ = try await editPlaylist(
            playlistId: playlistId,
            actions: [Self.buildSetCustomThumbnailAction(blobId: blobId)]
        )
    }

    public func browse(browseId: String, params: String? = nil) async throws -> BrowsePage {
        var extras: [String: Any] = ["browseId": browseId]
        if let params, !params.isEmpty { extras["params"] = params }
        let json = try await postMusic(endpoint: "browse", bodyExtras: extras)
        if browseId == "VLLM" || browseId == "VL_LM" {
            let playlist = InnerTubeParser.parsePlaylistShelf(json)
            let shelves = playlist.songs.isEmpty
                ? []
                : [BrowseShelf(title: "Tracks", items: playlist.songs.map { .song($0) }, layout: .list)]
            return BrowsePage(
                title: playlist.title ?? "Liked Music",
                shelves: shelves,
                continuationToken: playlist.continuationToken
            )
        }
        return InnerTubeParser.parseBrowsePage(json)
    }

    /// InnerTube `params` token for YouTube Music's "Songs" search filter.
    public static let songsSearchParams = InnerTubeSearchFilter.songs.params ?? "EgWKAQIIAWoKEAkQChAFEAMQBA=="

    public func search(query: String, params: String? = nil) async throws -> BrowsePage {
        var extras: [String: Any] = ["query": query]
        if let params, !params.isEmpty { extras["params"] = params }
        let json = try await postMusic(endpoint: "search", bodyExtras: extras)
        return InnerTubeParser.parseBrowsePage(json)
    }

    public func searchRich(query: String, filter: InnerTubeSearchFilter = .all) async throws -> OnlineSearchResults {
        var extras: [String: Any] = ["query": query]
        if let params = filter.params, !params.isEmpty { extras["params"] = params }
        let json = try await postMusic(endpoint: "search", bodyExtras: extras)
        return InnerTubeParser.parseSearchResults(json, includeVideos: filter == .videos)
    }

    public func searchRichContinuation(token: String, includeVideos: Bool = false) async throws -> OnlineSearchResults {
        let json = try await postMusic(endpoint: "search", bodyExtras: ["continuation": token])
        return InnerTubeParser.parseSearchResults(json, includeVideos: includeVideos)
    }

    /// Anonymous search typeahead suggestions (deliberately omits cookies so intermediate keystrokes are not logged).
    public func searchSuggestions(query: String) async -> [String] {
        await searchTypeahead(query: query).queries
    }

    /// Anonymous search typeahead returning both query completions and live media entities.
    public func searchTypeahead(query: String) async -> SearchTypeaheadResult {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return SearchTypeaheadResult()
        }
        guard let json = try? await postMusic(
            endpoint: "music/get_search_suggestions",
            bodyExtras: ["input": query],
            includeAuth: false
        ) else {
            return SearchTypeaheadResult()
        }
        return InnerTubeParser.parseSearchTypeahead(json)
    }

    /// Updates the InnerTube content language (`hl`) and region (`gl`) override.
    /// Accepts both ISO codes (`"en"`, `"US"`) and Settings display labels (`"English"`, `"United States"`).
    /// Pass `"System"`, `"Auto"`, or an empty string to fall back to the device's system `Locale`.
    public func setContentLocale(language: String, region: String) {
        overrideLanguageCode = Self.normalizeLanguageCode(language)
        overrideRegionCode = Self.normalizeRegionCode(region)
    }

    /// Maps Settings language display names or ISO codes to InnerTube `hl` codes (`nil` = system locale).
    public static func normalizeLanguageCode(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        switch trimmed.lowercased() {
        case "system", "auto", "default":
            return nil
        case "english":
            return "en"
        case "español", "espanol", "spanish":
            return "es"
        case "français", "francais", "french":
            return "fr"
        case "deutsch", "german":
            return "de"
        case "日本語", "japanese":
            return "ja"
        case "한국어", "korean":
            return "ko"
        case "português", "portugues", "portuguese":
            return "pt"
        case "中文", "chinese":
            return "zh"
        default:
            // Accept valid BCP-47 short codes like "en", "pt-BR", "zh-TW", "zh-Hans"; reject arbitrary text.
            let parts = trimmed.replacingOccurrences(of: "_", with: "-").split(separator: "-")
            guard !parts.isEmpty, parts.count <= 3,
                  parts[0].count >= 2, parts[0].count <= 3,
                  parts[0].allSatisfy({ $0.isASCII && $0.isLetter }) else {
                return nil
            }
            var normalized = [parts[0].lowercased()]
            for sub in parts.dropFirst() {
                guard sub.count >= 2, sub.count <= 4,
                      sub.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
                    return nil
                }
                normalized.append(sub.count == 2 ? sub.uppercased() : sub.capitalized)
            }
            return normalized.joined(separator: "-")
        }
    }

    /// Maps Settings region display names or ISO codes to InnerTube `gl` region codes (`nil` = system locale).
    public static func normalizeRegionCode(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        switch trimmed.lowercased() {
        case "system", "auto", "default":
            return nil
        case "united states", "usa":
            return "US"
        case "united kingdom", "uk":
            return "GB"
        case "canada":
            return "CA"
        case "japan":
            return "JP"
        case "south korea", "korea":
            return "KR"
        case "germany":
            return "DE"
        case "france":
            return "FR"
        case "philippines":
            return "PH"
        case "india":
            return "IN"
        case "brazil":
            return "BR"
        default:
            let upper = trimmed.uppercased()
            guard upper.count == 2, upper.allSatisfy({ $0.isASCII && $0.isLetter }) else {
                return nil
            }
            return upper
        }
    }

    /// Returns the active InnerTube `(language, region)` pair after applying any user override.
    public func activeContentLocale() -> (language: String, region: String) {
        (effectiveLanguageCode(), effectiveRegionCode())
    }

    /// Fetches `/youtubei/v1/player` raw JSON `Data` (strictly `Sendable`) using a specific `PlayerClientProfile`.
    public func playerData(
        videoId: String,
        profile: PlayerClientProfile,
        poToken: String? = nil,
        signatureTimestamp: Int? = nil
    ) async throws -> Data {
        ensureKeychainSessionLoaded()
        if cookie != nil, profile.clientName == "WEB_REMIX" || profile.clientName == "WEB" {
            await ensureSessionScope()
        }
        let visitor = await ensureVisitorData()
        let base = profile.origin == PlayerClientProfile.musicOrigin ? Self.musicBase : Self.youtubeBase
        guard var components = URLComponents(string: "\(base)/player") else {
            throw InnerTubeError.invalidURL
        }
        components.queryItems = [URLQueryItem(name: "prettyPrint", value: "false")]
        guard let url = components.url else { throw InnerTubeError.invalidURL }

        var clientObj: [String: Any] = [
            "clientName": profile.clientName,
            "clientVersion": profile.clientName == "WEB_REMIX" ? webRemixVersion : profile.clientVersion,
            "hl": effectiveLanguageCode(),
            "gl": effectiveRegionCode(),
        ]
        if let osName = profile.osName { clientObj["osName"] = osName }
        if let osVersion = profile.osVersion { clientObj["osVersion"] = osVersion }
        if let model = profile.deviceModel { clientObj["deviceModel"] = model }
        if let visitor { clientObj["visitorData"] = visitor }

        var payload: [String: Any] = [
            "videoId": videoId,
            "contentCheckOk": true,
            "racyCheckOk": true,
            "context": [
                "client": clientObj,
                "user": ["lockedSafetyMode": false],
                "request": ["useSsl": true],
            ],
        ]
        if let poToken, !poToken.isEmpty {
            payload["serviceIntegrityDimensions"] = ["poToken": poToken]
        }
        if let signatureTimestamp, signatureTimestamp > 0 {
            payload["playbackContext"] = [
                "contentPlaybackContext": [
                    "signatureTimestamp": signatureTimestamp
                ]
            ]
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(profile.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(effectiveAcceptLanguageHeader(), forHTTPHeaderField: "Accept-Language")
        request.setValue(profile.clientId, forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(
            profile.clientName == "WEB_REMIX" ? webRemixVersion : profile.clientVersion,
            forHTTPHeaderField: "X-YouTube-Client-Version"
        )
        if let visitor { request.setValue(visitor, forHTTPHeaderField: "X-Goog-Visitor-Id") }
        if let origin = profile.origin {
            request.setValue(origin, forHTTPHeaderField: "Origin")
            request.setValue(origin, forHTTPHeaderField: "X-Origin")
            request.setValue("\(origin)/", forHTTPHeaderField: "Referer")
        }
        if let cookie, profile.clientName == "WEB_REMIX" || profile.clientName == "WEB" {
            applyAuthHeaders(to: &request, cookie: cookie, origin: profile.origin ?? PlayerClientProfile.musicOrigin, includeDelegatedScope: true)
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw InnerTubeError.httpStatus(http.statusCode)
        }
        return data
    }

    // MARK: - Internal WEB_REMIX Transport

    private func postMusic(
        endpoint: String,
        queryItems: [URLQueryItem] = [],
        bodyExtras: [String: Any],
        includeAuth: Bool = true
    ) async throws -> [String: Any] {
        if includeAuth {
            ensureKeychainSessionLoaded()
        }
        if includeAuth && cookie != nil {
            await ensureSessionScope()
        }

        let initialGen = scopeGeneration
        let initialCookie = cookie
        do {
            return try await performPostMusic(
                endpoint: endpoint,
                queryItems: queryItems,
                bodyExtras: bodyExtras,
                includeAuth: includeAuth,
                includeDelegatedScope: true
            )
        } catch InnerTubeError.httpStatus(401) where includeAuth && cookie != nil {
            // If an account/profile switch happened while the first request was in flight,
            // do not mutate the new session's delegated scope.
            guard scopeGeneration == initialGen && cookie == initialCookie else {
                throw InnerTubeError.httpStatus(401)
            }
            // Self-heal HTTP 401: refresh live session scope once from music.youtube.com,
            // preserving the user's selected Brand channel first.
            await ensureSessionScope(force: true, preserveSelectedBrandChannel: true)
            let refreshedGen = scopeGeneration
            guard cookie == initialCookie else {
                throw InnerTubeError.httpStatus(401)
            }
            do {
                return try await performPostMusic(
                    endpoint: endpoint,
                    queryItems: queryItems,
                    bodyExtras: bodyExtras,
                    includeAuth: true,
                    includeDelegatedScope: true
                )
            } catch InnerTubeError.httpStatus(401) {
                guard scopeGeneration == refreshedGen && cookie == initialCookie else {
                    throw InnerTubeError.httpStatus(401)
                }
                // Second fallback: probe once WITHOUT `onBehalfOfUser` / `X-Goog-PageId`.
                // Only clear persisted Brand channel scope if the un-delegated call actually succeeds!
                if dataSyncId != nil || pageId != nil {
                    do {
                        let response = try await performPostMusic(
                            endpoint: endpoint,
                            queryItems: queryItems,
                            bodyExtras: bodyExtras,
                            includeAuth: true,
                            includeDelegatedScope: false
                        )
                        if scopeGeneration == refreshedGen && cookie == initialCookie {
                            dataSyncId = nil
                            pageId = nil
                            persistCurrentSession()
                        }
                        return response
                    } catch InnerTubeError.httpStatus(401) {
                        throw InnerTubeError.sessionExpired
                    }
                }
                throw InnerTubeError.sessionExpired
            }
        }
    }

    private func performPostMusic(
        endpoint: String,
        queryItems: [URLQueryItem],
        bodyExtras: [String: Any],
        includeAuth: Bool,
        includeDelegatedScope: Bool
    ) async throws -> [String: Any] {
        let visitor = await ensureVisitorData()
        guard var components = URLComponents(string: "\(Self.musicBase)/\(endpoint)") else {
            throw InnerTubeError.invalidURL
        }
        let hl = effectiveLanguageCode()
        var mergedQuery = [
            URLQueryItem(name: "prettyPrint", value: "false"),
            URLQueryItem(name: "hl", value: hl),
        ]
        mergedQuery.append(contentsOf: queryItems)
        components.queryItems = mergedQuery
        guard let url = components.url else { throw InnerTubeError.invalidURL }

        var clientObj: [String: Any] = [
            "clientName": "WEB_REMIX",
            "clientVersion": webRemixVersion,
            "hl": hl,
            "gl": effectiveRegionCode(),
        ]
        if let visitor { clientObj["visitorData"] = visitor }

        var userObj: [String: Any] = ["lockedSafetyMode": false]
        if includeAuth, includeDelegatedScope, let normalizedSync = Self.normalizeDataSyncId(dataSyncId) {
            userObj["onBehalfOfUser"] = normalizedSync
        }

        var body: [String: Any] = [
            "context": [
                "client": clientObj,
                "user": userObj,
                "request": ["useSsl": true],
            ],
        ]
        for (k, v) in bodyExtras {
            body[k] = v
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(PlayerClientProfile.webUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(effectiveAcceptLanguageHeader(), forHTTPHeaderField: "Accept-Language")
        request.setValue(PlayerClientProfile.musicOrigin, forHTTPHeaderField: "Origin")
        request.setValue(PlayerClientProfile.musicOrigin, forHTTPHeaderField: "X-Origin")
        request.setValue("\(PlayerClientProfile.musicOrigin)/", forHTTPHeaderField: "Referer")
        request.setValue(PlayerClientProfile.webRemix.clientId, forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(webRemixVersion, forHTTPHeaderField: "X-YouTube-Client-Version")
        if let visitor { request.setValue(visitor, forHTTPHeaderField: "X-Goog-Visitor-Id") }

        if includeAuth, let cookie {
            applyAuthHeaders(
                to: &request,
                cookie: cookie,
                origin: PlayerClientProfile.musicOrigin,
                includeDelegatedScope: includeDelegatedScope
            )
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw InnerTubeError.httpStatus(http.statusCode)
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw InnerTubeError.invalidJSON
        }
        if visitorData == nil,
           let ctx = json["responseContext"] as? [String: Any],
           let v = ctx["visitorData"] as? String, !v.isEmpty {
            visitorData = v
        }
        return json
    }

    private func applyAuthHeaders(
        to request: inout URLRequest,
        cookie: String,
        origin: String,
        includeDelegatedScope: Bool
    ) {
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        request.setValue(authUser, forHTTPHeaderField: "X-Goog-AuthUser")
        if includeDelegatedScope, let pageId, !pageId.isEmpty {
            request.setValue(pageId, forHTTPHeaderField: "X-Goog-PageId")
        }
        if let sapisid = Self.extractSAPISID(fromCookie: cookie) {
            request.setValue(Self.sapisidHash(sapisid: sapisid, origin: origin), forHTTPHeaderField: "Authorization")
        }
    }

    private func persistCurrentSession() {
        guard let cookie, !cookie.isEmpty else { return }
        try? keychain.setString(cookie, forAccount: Self.cookieKeychainAccount)
        let metadata = PersistedSessionMetadata(
            dataSyncId: Self.normalizeDataSyncId(dataSyncId),
            pageId: pageId,
            authUser: authUser,
            visitorData: visitorData,
            clientVersion: webRemixVersion
        )
        if let encoded = try? JSONEncoder().encode(metadata),
           let json = String(data: encoded, encoding: .utf8) {
            try? keychain.setString(json, forAccount: Self.metadataKeychainAccount)
        }
    }

    private static func isValidWebRemixVersion(_ version: String) -> Bool {
        // WEB_REMIX versions always look like "1.YYYYMMDD.XX.XX" (never mobile web "2.x").
        version.hasPrefix("1.")
    }

    private static func nonEmpty(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func firstCapture(_ regex: NSRegularExpression?, in text: String) -> String? {
        guard let regex else { return nil }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: nsRange),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[range])
    }

    private func effectiveLanguageCode() -> String {
        overrideLanguageCode ?? Self.currentLanguageCode()
    }

    private func effectiveRegionCode() -> String {
        overrideRegionCode ?? Self.currentRegionCode()
    }

    private func effectiveAcceptLanguageHeader() -> String {
        let lang = effectiveLanguageCode()
        if lang.contains("-") || lang.contains("_") {
            let base = lang.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? lang
            return "\(lang),\(base);q=0.9"
        }
        let region = effectiveRegionCode()
        return "\(lang)-\(region),\(lang);q=0.9"
    }

    private static func currentLanguageCode() -> String {
        Locale.current.language.languageCode?.identifier ?? "en"
    }

    private static func currentRegionCode() -> String {
        Locale.current.region?.identifier ?? "US"
    }
}
