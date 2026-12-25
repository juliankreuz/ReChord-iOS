import CryptoKit
import Foundation
import Observation
import ReChordCore
import Synchronization

// MARK: - Discord Rich Presence Keychain Store & Profile Verification

public actor DiscordAccountStore {
    public static let shared = DiscordAccountStore()
    private static let tokenKeychainAccount = "rechord.discord.token"
    private let keychain = KeychainStore()
    private let session: URLSession

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.httpShouldSetCookies = false
            cfg.httpCookieStorage = nil
            cfg.urlCache = nil
            cfg.timeoutIntervalForRequest = 10
            self.session = URLSession(configuration: cfg)
        }
    }

    public func savedToken() -> String {
        (try? keychain.string(forAccount: Self.tokenKeychainAccount)) ?? ""
    }

    public func hasToken() -> Bool {
        !savedToken().isEmpty
    }

    public func setToken(_ token: String?) {
        let trimmed = token?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            try? keychain.remove(account: Self.tokenKeychainAccount)
        } else {
            try? keychain.setString(trimmed, forAccount: Self.tokenKeychainAccount)
        }
    }

    /// Validates a Discord user token against `/api/v10/users/@me` and returns the display name or username.
    public func verifyToken(_ rawToken: String) async throws -> String {
        let token = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty, let url = URL(string: "https://discord.com/api/v10/users/@me") else {
            throw URLError(.userAuthenticationRequired)
        }
        var req = URLRequest(url: url)
        req.setValue(token, forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw URLError(.userAuthenticationRequired)
        }
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let global = json["global_name"] as? String, !global.isEmpty { return global }
            if let username = json["username"] as? String, !username.isEmpty { return username }
        }
        return "Discord User"
    }
}

// MARK: - Spotify Playlist Import Keychain Store

public actor SpotifyAccountStore {
    public static let shared = SpotifyAccountStore()
    private static let cookieKeychainAccount = "rechord.spotify.spdc"
    private let keychain = KeychainStore()

    public init() {}

    public func savedCookie() -> String {
        (try? keychain.string(forAccount: Self.cookieKeychainAccount)) ?? ""
    }

    public func isConnected() -> Bool {
        !savedCookie().isEmpty
    }

    public func setCookie(_ rawCookie: String?) {
        let trimmed = rawCookie?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            try? keychain.remove(account: Self.cookieKeychainAccount)
        } else {
            try? keychain.setString(trimmed, forAccount: Self.cookieKeychainAccount)
        }
    }
}
