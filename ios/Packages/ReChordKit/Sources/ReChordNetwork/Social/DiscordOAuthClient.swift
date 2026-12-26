// ReChordNetwork — Discord OAuth2 PKCE authentication, token lifecycle, and presence formatting.
// Aligned with upstream ReChord v1.31.0 DiscordApplication.kt & DiscordOAuth.kt.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import CryptoKit
import Foundation
import ReChordCore
import Security

/// Canonical Discord OAuth2 application constants matching upstream `DiscordApplication.kt`.
public enum DiscordApplication: Sendable {
    public static let clientId = "1581905664471732328"
    public static let authorizeURL = "https://discord.com/oauth2/authorize"
    public static let tokenURL = "https://discord.com/api/v10/oauth2/token"
    public static let userInfoURL = "https://discord.com/api/v10/users/@me"
    public static let redirectScheme = "rechord-auth"
    public static let redirectURI = "rechord-auth://discord/callback"
    public static let scopes = "openid sdk.social_layer_presence"
}

/// PKCE S256 verifier + challenge pair.
public struct DiscordPKCEPair: Sendable, Equatable {
    public let codeVerifier: String
    public let codeChallenge: String

    public init(codeVerifier: String, codeChallenge: String) {
        self.codeVerifier = codeVerifier
        self.codeChallenge = codeChallenge
    }
}

/// One in-flight OAuth2 authorization session.
public struct DiscordOAuthSession: Sendable, Equatable {
    public let authorizeURL: URL
    public let redirectURI: String
    public let codeVerifier: String
    public let state: String
}

/// Stored Discord OAuth2 token bundle persisted exclusively in `KeychainStore`.
public struct DiscordOAuthTokens: Codable, Sendable, Equatable {
    public let accessToken: String
    public let refreshToken: String?
    public let expiresAtEpochSeconds: Int64
    public let tokenType: String
    public let scope: String?

    public init(
        accessToken: String,
        refreshToken: String?,
        expiresAtEpochSeconds: Int64,
        tokenType: String = "Bearer",
        scope: String? = nil
    ) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAtEpochSeconds = expiresAtEpochSeconds
        self.tokenType = tokenType
        self.scope = scope
    }

    public func isExpired(nowEpochSeconds: Int64 = Int64(Date().timeIntervalSince1970), leewaySeconds: Int64 = 60) -> Bool {
        expiresAtEpochSeconds <= ReChordSafeMath.saturatingAdd(nowEpochSeconds, leewaySeconds)
    }
}

/// Outcome of refreshing an expired OAuth2 access token.
public enum DiscordTokenRefreshOutcome: Sendable, Equatable {
    case refreshed(DiscordOAuthTokens)
    case revoked
    case transientFailure(String)
}

/// Profile returned by `/api/v10/users/@me` or Gateway `READY`.
public struct DiscordUserProfile: Sendable, Equatable {
    public let id: String
    public let username: String
    public let displayName: String
    public let avatarHash: String?

    public init(id: String, username: String, displayName: String, avatarHash: String?) {
        self.id = id
        self.username = username
        self.displayName = displayName
        self.avatarHash = avatarHash
    }
}

/// Callback URL validation outcome.
public enum DiscordCallbackResult: Sendable, Equatable {
    case code(String)
    case error(String)
    case invalidState
}

/// Auth connection mode surfaced in Discord Settings.
public enum DiscordAuthMode: String, Sendable, Equatable {
    case disconnected
    case oauth
    case legacyToken
    case sessionExpired
}

public enum DiscordOAuthError: Error, LocalizedError, Sendable {
    case invalidURL
    case unauthorized(String)
    case httpError(Int, String)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Invalid Discord OAuth URL."
        case .unauthorized(let msg):
            return msg
        case .httpError(let code, let msg):
            return "Discord returned HTTP \(code): \(msg)"
        case .invalidResponse:
            return "Discord returned an unexpected response."
        }
    }
}

/// Discord OAuth2 PKCE client + Keychain token manager.
public actor DiscordOAuthClient {
    public static let shared = DiscordOAuthClient()

    private static let oauthTokensKeychainAccount = "rechord.discord.oauth.tokens"
    private static let minExpiresInSeconds: Int64 = 60
    private static let maxExpiresInSeconds: Int64 = 86_400 * 30
    private let keychain: KeychainStore
    private let session: URLSession
    private var inFlightRefresh: (refreshToken: String, task: Task<DiscordTokenRefreshOutcome, Never>)?
    private var tokenGeneration: UInt64 = 0

    public init(session: URLSession? = nil, keychainService: String = "com.rechord.app.keychain") {
        self.keychain = KeychainStore(service: keychainService)
        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.httpShouldSetCookies = false
            cfg.httpCookieStorage = nil
            cfg.urlCache = nil
            cfg.timeoutIntervalForRequest = 12
            cfg.timeoutIntervalForResource = 20
            self.session = URLSession(configuration: cfg)
        }
    }

    // MARK: - PKCE & Authorization URL

    public nonisolated static func generatePKCEPair() -> DiscordPKCEPair {
        let verifier = randomURLSafeString(byteCount: 32)
        let challenge = s256Challenge(for: verifier)
        return DiscordPKCEPair(codeVerifier: verifier, codeChallenge: challenge)
    }

    public nonisolated static func s256Challenge(for verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return base64URLEncode(Data(digest))
    }

    public nonisolated static func startAuthorizationSession(
        clientId: String = DiscordApplication.clientId,
        redirectURI: String = DiscordApplication.redirectURI,
        scopes: String = DiscordApplication.scopes
    ) -> DiscordOAuthSession? {
        let pkce = generatePKCEPair()
        let state = randomURLSafeString(byteCount: 24)
        guard var comps = URLComponents(string: DiscordApplication.authorizeURL) else { return nil }
        comps.queryItems = [
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "scope", value: scopes),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: pkce.codeChallenge),
            URLQueryItem(name: "prompt", value: "consent"),
        ]
        guard let url = comps.url else { return nil }
        return DiscordOAuthSession(
            authorizeURL: url,
            redirectURI: redirectURI,
            codeVerifier: pkce.codeVerifier,
            state: state
        )
    }

    public nonisolated static func parseCallback(url: URL, expectedState: String) -> DiscordCallbackResult {
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return .error("Malformed callback URL")
        }
        guard comps.scheme?.lowercased() == DiscordApplication.redirectScheme,
              comps.host?.lowercased() == "discord",
              comps.path == "/callback" else {
            return .error("Unexpected OAuth callback URI")
        }
        let items = comps.queryItems ?? []
        let state = items.first(where: { $0.name == "state" })?.value
        guard !expectedState.isEmpty, state == expectedState else {
            return .invalidState
        }
        if let err = items.first(where: { $0.name == "error" })?.value, !err.isEmpty {
            let desc = items.first(where: { $0.name == "error_description" })?.value
            return .error(desc?.isEmpty == false ? "\(err): \(desc!)" : err)
        }
        guard let code = items.first(where: { $0.name == "code" })?.value, !code.isEmpty else {
            return .error("Missing authorization code")
        }
        return .code(code)
    }

    /// Strict RFC 3986 `application/x-www-form-urlencoded` body encoder (percent-encodes `+`, `&`, `=`, `%`, etc.).
    public nonisolated static func formURLEncode(_ params: [(String, String)]) -> String {
        var allowed = CharacterSet()
        allowed.insert(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return params.map { key, value in
            let ek = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let ev = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(ek)=\(ev)"
        }.joined(separator: "&")
    }

    // MARK: - Keychain Token Storage

    public func loadTokens() -> DiscordOAuthTokens? {
        guard let data = try? keychain.data(forAccount: Self.oauthTokensKeychainAccount) else {
            return nil
        }
        return try? JSONDecoder().decode(DiscordOAuthTokens.self, from: data)
    }

    public func saveTokens(_ tokens: DiscordOAuthTokens) {
        tokenGeneration &+= 1
        if let data = try? JSONEncoder().encode(tokens) {
            try? keychain.setData(data, forAccount: Self.oauthTokensKeychainAccount)
        }
    }

    public func clearTokens() {
        tokenGeneration &+= 1
        inFlightRefresh?.task.cancel()
        inFlightRefresh = nil
        try? keychain.remove(account: Self.oauthTokensKeychainAccount)
    }

    // MARK: - Token Exchange & Refresh

    public func exchangeCode(
        code: String,
        codeVerifier: String,
        clientId: String = DiscordApplication.clientId,
        redirectURI: String = DiscordApplication.redirectURI
    ) async throws -> DiscordOAuthTokens {
        let tokens = try await postTokenRequest(params: [
            ("client_id", clientId),
            ("grant_type", "authorization_code"),
            ("code", code),
            ("redirect_uri", redirectURI),
            ("code_verifier", codeVerifier),
        ])
        inFlightRefresh?.task.cancel()
        inFlightRefresh = nil
        saveTokens(tokens)
        return tokens
    }

    public func refreshAccessToken(
        refreshToken: String,
        clientId: String = DiscordApplication.clientId
    ) async -> DiscordTokenRefreshOutcome {
        if let current = inFlightRefresh, current.refreshToken == refreshToken {
            return await current.task.value
        }
        let startGeneration = tokenGeneration
        let task = Task<DiscordTokenRefreshOutcome, Never> {
            await self.performTokenRefresh(
                refreshToken: refreshToken,
                clientId: clientId,
                startGeneration: startGeneration
            )
        }
        inFlightRefresh = (refreshToken, task)
        let outcome = await task.value
        if inFlightRefresh?.refreshToken == refreshToken {
            inFlightRefresh = nil
        }
        return outcome
    }

    private func performTokenRefresh(
        refreshToken: String,
        clientId: String,
        startGeneration: UInt64
    ) async -> DiscordTokenRefreshOutcome {
        do {
            let refreshed = try await postTokenRequest(params: [
                ("client_id", clientId),
                ("grant_type", "refresh_token"),
                ("refresh_token", refreshToken),
            ])
            guard !Task.isCancelled, tokenGeneration == startGeneration else {
                return .transientFailure("OAuth session changed while refreshing.")
            }
            let merged = DiscordOAuthTokens(
                accessToken: refreshed.accessToken,
                refreshToken: refreshed.refreshToken ?? refreshToken,
                expiresAtEpochSeconds: refreshed.expiresAtEpochSeconds,
                tokenType: refreshed.tokenType,
                scope: refreshed.scope
            )
            saveTokens(merged)
            return .refreshed(merged)
        } catch DiscordOAuthError.unauthorized {
            // Only clear Keychain if the session generation and stored refresh token are unchanged.
            if tokenGeneration == startGeneration,
               let stored = loadTokens(),
               stored.refreshToken == refreshToken {
                clearTokens()
            }
            return .revoked
        } catch {
            return .transientFailure(error.localizedDescription)
        }
    }

    /// Fetches `/api/v10/users/@me` with an OAuth2 Bearer token.
    public func fetchUserProfile(accessToken: String) async throws -> DiscordUserProfile {
        guard let url = URL(string: DiscordApplication.userInfoURL) else {
            throw DiscordOAuthError.invalidURL
        }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        req.setValue(ReChordVersion.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await session.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        if status == 401 {
            throw DiscordOAuthError.unauthorized("Discord OAuth session expired")
        }
        guard (200...299).contains(status) else {
            throw DiscordOAuthError.httpError(status, Self.extractErrorSummary(from: data) ?? "request failed")
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DiscordOAuthError.invalidResponse
        }
        let id = (json["id"] as? String) ?? ""
        let username = (json["username"] as? String) ?? "discord_user"
        let globalName = (json["global_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let display = (globalName?.isEmpty == false ? globalName! : username)
        let avatar = json["avatar"] as? String
        return DiscordUserProfile(id: id, username: username, displayName: display, avatarHash: avatar)
    }

    /// Resolves external artwork URL via Discord's `/applications/{id}/external-assets` endpoint when available.
    public func resolveExternalAsset(accessToken: String, imageURL: URL, isBearer: Bool = true) async -> String? {
        guard let endpoint = URL(
            string: "https://discord.com/api/v10/applications/\(DiscordApplication.clientId)/external-assets"
        ) else {
            return nil
        }
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.setValue(isBearer ? "Bearer \(accessToken)" : accessToken, forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(ReChordVersion.userAgent, forHTTPHeaderField: "User-Agent")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["urls": [imageURL.absoluteString]])
        guard let (data, response) = try? await session.data(for: req),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              let path = rows.first?["external_asset_path"] as? String,
              !path.isEmpty else {
            return nil
        }
        return "mp:\(path)"
    }

    private func postTokenRequest(params: [(String, String)]) async throws -> DiscordOAuthTokens {
        guard let url = URL(string: DiscordApplication.tokenURL) else {
            throw DiscordOAuthError.invalidURL
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(ReChordVersion.userAgent, forHTTPHeaderField: "User-Agent")
        req.httpBody = Self.formURLEncode(params).data(using: .utf8)

        let (data, response) = try await session.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        if status == 400 || status == 401 {
            let errCode = Self.extractOAuthErrorCode(from: data)
            let summary = Self.extractErrorSummary(from: data) ?? errCode ?? "token error"
            if errCode == "invalid_grant" {
                throw DiscordOAuthError.unauthorized(summary)
            }
            throw DiscordOAuthError.httpError(status, summary)
        }
        guard (200...299).contains(status) else {
            throw DiscordOAuthError.httpError(status, Self.extractErrorSummary(from: data) ?? "token error")
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let accessToken = json["access_token"] as? String,
              !accessToken.isEmpty else {
            throw DiscordOAuthError.invalidResponse
        }
        let refreshToken = json["refresh_token"] as? String
        let rawExpiresIn: Int64
        if let i64 = json["expires_in"] as? Int64 {
            rawExpiresIn = i64
        } else if let i = json["expires_in"] as? Int {
            rawExpiresIn = Int64(i)
        } else if let d = json["expires_in"] as? Double, d.isFinite {
            rawExpiresIn = ReChordSafeMath.safeRoundedInt64(d, min: Self.minExpiresInSeconds, max: Self.maxExpiresInSeconds, default: 3600)
        } else {
            rawExpiresIn = 3600
        }
        let clampedExpiresIn = max(Self.minExpiresInSeconds, min(Self.maxExpiresInSeconds, rawExpiresIn))
        let nowEpoch = ReChordSafeMath.safeInt64(Date().timeIntervalSince1970, min: 0, max: Int64.max - Self.maxExpiresInSeconds, default: 0)
        let expiresAt = ReChordSafeMath.saturatingAdd(nowEpoch, clampedExpiresIn)
        let tokenType = (json["token_type"] as? String) ?? "Bearer"
        let scope = json["scope"] as? String
        return DiscordOAuthTokens(
            accessToken: accessToken,
            refreshToken: refreshToken,
            expiresAtEpochSeconds: expiresAt,
            tokenType: tokenType,
            scope: scope
        )
    }

    private nonisolated static func extractOAuthErrorCode(from data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let err = json["error"] as? String else {
            return nil
        }
        let trimmed = err.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.isEmpty ? nil : trimmed
    }

    private nonisolated static func extractErrorSummary(from data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        if let desc = json["error_description"] as? String, !desc.isEmpty { return desc }
        if let msg = json["message"] as? String, !msg.isEmpty { return msg }
        if let err = json["error"] as? String, !err.isEmpty { return err }
        return nil
    }

    private nonisolated static func randomURLSafeString(byteCount: Int) -> String {
        let count = max(16, byteCount)
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess {
            var rng = SystemRandomNumberGenerator()
            for idx in bytes.indices {
                bytes[idx] = UInt8.random(in: 0...UInt8.max, using: &rng)
            }
        }
        return base64URLEncode(Data(bytes))
    }

    private nonisolated static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// Formats compact audio quality + active output device metadata for Discord Rich Presence.
public enum DiscordPresenceFormatter: Sendable {
    /// Returns a compact presence line such as `"FLAC · 24-bit · 96 kHz · AirPods Pro"` or `"AAC · 256 kbps"`.
    public static func formatAudioSummary(
        format: PlaybackAudioFormat,
        showOutputDevice: Bool
    ) -> String? {
        var parts: [String] = []
        if let codec = format.codecName?.trimmingCharacters(in: .whitespacesAndNewlines), !codec.isEmpty {
            parts.append(codec.uppercased())
        }
        if format.isLossless {
            if let bits = format.sourceBitDepth, bits > 0 {
                parts.append("\(bits)-bit")
            }
            if let rate = format.sourceSampleRateHz, rate > 0 {
                if rate % 1000 == 0 {
                    parts.append("\(rate / 1000) kHz")
                } else {
                    parts.append(String(format: "%.1f kHz", Double(rate) / 1000.0))
                }
            }
        } else if let kbps = format.bitrateKbps, kbps > 0 {
            parts.append("\(kbps) kbps")
        }
        if showOutputDevice {
            let port = format.outputPortName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !port.isEmpty {
                parts.append(port)
            } else {
                parts.append(format.routeKind.displayName)
            }
        }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: " · ")
    }
}
