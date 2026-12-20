// ReChordNetwork — Native Swift 6 YouTube Music InnerTube (WEB_REMIX) client with Keychain auth & SAPISIDHASH.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import CryptoKit
import Foundation
import ReChordCore

public enum InnerTubeError: Error, LocalizedError, Sendable {
    case invalidURL
    case httpStatus(Int)
    case invalidJSON
    case unplayable(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL: return "Invalid InnerTube endpoint URL."
        case .httpStatus(let code): return "YouTube Music responded with HTTP \(code)."
        case .invalidJSON: return "Unable to decode YouTube Music response."
        case .unplayable(let reason): return reason
        }
    }
}

/// Actor-isolated YouTube Music InnerTube client (`WEB_REMIX` + multi-client `player` requests).
public actor InnerTubeClient {
    public static let shared = InnerTubeClient()

    private static let musicBase = "https://music.youtube.com/youtubei/v1"
    private static let youtubeBase = "https://www.youtube.com/youtubei/v1"
    private static let cookieKeychainAccount = "rechord.ytm.sessionCookie"
    private static let visitorRegex = try? NSRegularExpression(pattern: "Cg[A-Za-z0-9_%-]{40,}")

    private let session: URLSession
    private let keychain = KeychainStore()
    private var cookie: String?
    private var visitorData: String?
    private var webRemixVersion: String = PlayerClientProfile.webRemix.clientVersion
    private var authUser: String = "0"
    private var pageId: String?
    private var dataSyncId: String?

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 12
            config.timeoutIntervalForResource = 25
            config.httpShouldSetCookies = false
            self.session = URLSession(configuration: config)
        }
        self.cookie = try? keychain.string(forAccount: Self.cookieKeychainAccount)
    }

    // MARK: - Account Session & SAPISIDHASH

    public var isSignedIn: Bool {
        guard let cookie, !cookie.isEmpty else { return false }
        return Self.extractSAPISID(fromCookie: cookie) != nil
    }

    public func setSessionCookie(_ newCookie: String?) {
        let trimmed = newCookie?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = (trimmed?.isEmpty == false) ? trimmed : nil
        if normalized != cookie {
            cookie = normalized
            visitorData = nil
            pageId = nil
            dataSyncId = nil
            authUser = "0"
            if let normalized {
                try? keychain.setString(normalized, forAccount: Self.cookieKeychainAccount)
            } else {
                try? keychain.remove(account: Self.cookieKeychainAccount)
            }
        }
    }

    public func currentCookie() -> String? {
        cookie
    }

    /// Extracts `SAPISID` or `__Secure-3PAPISID` value from a standard Cookie header string.
    public static func extractSAPISID(fromCookie cookie: String) -> String? {
        let pairs = cookie.split(separator: ";")
        var fallback: String?
        for pair in pairs {
            let trimmed = pair.trimmingCharacters(in: .whitespaces)
            guard let eq = trimmed.firstIndex(of: "=") else { continue }
            let key = String(trimmed[..<eq])
            let value = String(trimmed[trimmed.index(after: eq)...])
            if key == "SAPISID" && !value.isEmpty {
                return value
            }
            if key == "__Secure-3PAPISID" && !value.isEmpty {
                fallback = value
            }
        }
        return fallback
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

    // MARK: - Visitor Data Bootstrap

    public func ensureVisitorData(forceRefresh: Bool = false) async -> String? {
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

    public func browseExplore() async throws -> BrowsePage {
        let json = try await postMusic(endpoint: "browse", bodyExtras: ["browseId": "FEmusic_explore"])
        return InnerTubeParser.parseBrowsePage(json)
    }

    public func browseLibrary() async throws -> BrowsePage {
        let json = try await postMusic(endpoint: "browse", bodyExtras: ["browseId": "FEmusic_library_landing"])
        return InnerTubeParser.parseBrowsePage(json)
    }

    public func browse(browseId: String, params: String? = nil) async throws -> BrowsePage {
        var extras: [String: Any] = ["browseId": browseId]
        if let params, !params.isEmpty { extras["params"] = params }
        let json = try await postMusic(endpoint: "browse", bodyExtras: extras)
        return InnerTubeParser.parseBrowsePage(json)
    }

    /// InnerTube `params` token for YouTube Music's "Songs" search filter.
    public static let songsSearchParams = "EgWKAQIIAWoKEAkQBRAKEAMQBA%3D%3D"

    public func search(query: String, params: String? = nil) async throws -> BrowsePage {
        var extras: [String: Any] = ["query": query]
        if let params, !params.isEmpty { extras["params"] = params }
        let json = try await postMusic(endpoint: "search", bodyExtras: extras)
        return InnerTubeParser.parseBrowsePage(json)
    }

    /// Anonymous search typeahead suggestions (deliberately omits cookies so intermediate keystrokes are not logged).
    public func searchSuggestions(query: String) async -> [String] {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        guard let json = try? await postMusic(
            endpoint: "music/get_search_suggestions",
            bodyExtras: ["input": query],
            includeAuth: false
        ) else {
            return []
        }
        return InnerTubeParser.parseSearchSuggestions(json)
    }

    /// Fetches `/youtubei/v1/player` raw JSON `Data` (strictly `Sendable`) using a specific `PlayerClientProfile`.
    public func playerData(
        videoId: String,
        profile: PlayerClientProfile,
        poToken: String? = nil
    ) async throws -> Data {
        let visitor = await ensureVisitorData()
        let base = profile.origin == PlayerClientProfile.musicOrigin ? Self.musicBase : Self.youtubeBase
        guard var components = URLComponents(string: "\(base)/player") else {
            throw InnerTubeError.invalidURL
        }
        components.queryItems = [URLQueryItem(name: "prettyPrint", value: "false")]
        guard let url = components.url else { throw InnerTubeError.invalidURL }

        var clientObj: [String: Any] = [
            "clientName": profile.clientName,
            "clientVersion": profile.clientVersion,
            "hl": Self.currentLanguageCode(),
            "gl": Self.currentRegionCode(),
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

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(profile.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(profile.clientId, forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(profile.clientVersion, forHTTPHeaderField: "X-YouTube-Client-Version")
        if let visitor { request.setValue(visitor, forHTTPHeaderField: "X-Goog-Visitor-Id") }
        if let origin = profile.origin {
            request.setValue(origin, forHTTPHeaderField: "Origin")
            request.setValue(origin, forHTTPHeaderField: "X-Origin")
            request.setValue("\(origin)/", forHTTPHeaderField: "Referer")
        }
        if let cookie, profile.clientName == "WEB_REMIX" || profile.clientName == "WEB" {
            applyAuthHeaders(to: &request, cookie: cookie, origin: profile.origin ?? PlayerClientProfile.musicOrigin)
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
        bodyExtras: [String: Any],
        includeAuth: Bool = true
    ) async throws -> [String: Any] {
        let visitor = await ensureVisitorData()
        guard var components = URLComponents(string: "\(Self.musicBase)/\(endpoint)") else {
            throw InnerTubeError.invalidURL
        }
        let hl = Self.currentLanguageCode()
        components.queryItems = [
            URLQueryItem(name: "prettyPrint", value: "false"),
            URLQueryItem(name: "hl", value: hl),
        ]
        guard let url = components.url else { throw InnerTubeError.invalidURL }

        var clientObj: [String: Any] = [
            "clientName": "WEB_REMIX",
            "clientVersion": webRemixVersion,
            "hl": hl,
            "gl": Self.currentRegionCode(),
        ]
        if let visitor { clientObj["visitorData"] = visitor }

        var userObj: [String: Any] = ["lockedSafetyMode": false]
        if includeAuth, let dataSyncId {
            userObj["onBehalfOfUser"] = dataSyncId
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
        request.setValue(PlayerClientProfile.musicOrigin, forHTTPHeaderField: "Origin")
        request.setValue(PlayerClientProfile.musicOrigin, forHTTPHeaderField: "X-Origin")
        request.setValue("\(PlayerClientProfile.musicOrigin)/", forHTTPHeaderField: "Referer")
        request.setValue(PlayerClientProfile.webRemix.clientId, forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(webRemixVersion, forHTTPHeaderField: "X-YouTube-Client-Version")
        if let visitor { request.setValue(visitor, forHTTPHeaderField: "X-Goog-Visitor-Id") }

        if includeAuth, let cookie {
            applyAuthHeaders(to: &request, cookie: cookie, origin: PlayerClientProfile.musicOrigin)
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

    private func applyAuthHeaders(to request: inout URLRequest, cookie: String, origin: String) {
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        request.setValue(authUser, forHTTPHeaderField: "X-Goog-AuthUser")
        if let pageId { request.setValue(pageId, forHTTPHeaderField: "X-Goog-PageId") }
        if let sapisid = Self.extractSAPISID(fromCookie: cookie) {
            request.setValue(Self.sapisidHash(sapisid: sapisid, origin: origin), forHTTPHeaderField: "Authorization")
        }
    }

    private static func currentLanguageCode() -> String {
        Locale.current.language.languageCode?.identifier ?? "en"
    }

    private static func currentRegionCode() -> String {
        Locale.current.region?.identifier ?? "US"
    }
}
