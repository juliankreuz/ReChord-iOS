// ReChordNetwork — Native Swift 6 YouTube Music InnerTube (WEB_REMIX) client with Keychain auth & SAPISIDHASH.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import CryptoKit
import Foundation
import ReChordCore

public enum InnerTubeError: Error, LocalizedError, Sendable, Equatable {
    case invalidURL
    case httpStatus(Int)
    case sessionExpired
    case playlistCoverRefused
    case invalidJSON
    case unplayable(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL: return "Invalid InnerTube endpoint URL."
        case .httpStatus(let code): return "YouTube Music responded with HTTP \(code)."
        case .sessionExpired: return "Your YouTube Music session expired. Please sign in again."
        case .playlistCoverRefused:
            return "YouTube Music refused to change this cover. You can only change covers on playlists you own, and Brand channels may need a fresh sign-in."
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

struct PersistedSessionMetadata: Codable {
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

    static let musicBase = "https://music.youtube.com/youtubei/v1"
    static let youtubeBase = "https://www.youtube.com/youtubei/v1"
    static let cookieKeychainAccount = "rechord.ytm.sessionCookie"
    static let metadataKeychainAccount = "rechord.ytm.sessionMetadata"
    static let visitorRegex = try? NSRegularExpression(pattern: "Cg[A-Za-z0-9_%-]{40,}")
    static let loggedInRegex = try? NSRegularExpression(pattern: #""LOGGED_IN"\s*:\s*(true|false)"#)
    static let dataSyncIdRegex = try? NSRegularExpression(pattern: #""DATASYNC_ID"\s*:\s*"([^"]+)""#)
    static let pageIdRegex = try? NSRegularExpression(pattern: #""DELEGATED_SESSION_ID"\s*:\s*"([^"]+)""#)
    static let sessionIndexRegex = try? NSRegularExpression(pattern: #""SESSION_INDEX"\s*:\s*"?(\d+)"#)
    static let visitorDataRegex = try? NSRegularExpression(pattern: #""VISITOR_DATA"\s*:\s*"([^"]+)""#)
    static let clientVersionRegex = try? NSRegularExpression(pattern: #""INNERTUBE_CLIENT_VERSION"\s*:\s*"([^"]+)""#)

    let injectedSession: URLSession?
    var lazySession: URLSession?
    var overrideLanguageCode: String?
    var overrideRegionCode: String?
    var session: URLSession {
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
    let keychain: KeychainStore
    var hasLoadedKeychainSession: Bool = false
    var cookie: String?
    var visitorData: String?
    var visitorDataIsSessionBound: Bool = false
    var webRemixVersion: String = PlayerClientProfile.webRemix.clientVersion
    var authUser: String = "0"
    var pageId: String?
    var dataSyncId: String?
    var sessionScopeResolved: Bool = false
    var scopeGeneration: Int = 0
    var scopeTask: Task<Void, Never>?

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
    func ensureKeychainSessionLoaded() {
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

    func performSessionScopeFetch(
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
}
