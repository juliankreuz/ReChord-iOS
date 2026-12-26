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

    /// Validates a Discord user token against `/api/v10/users/@me` and returns the full `DiscordUserProfile`.
    public func verifyTokenProfile(_ rawToken: String) async throws -> DiscordUserProfile {
        let token = DiscordRPCFormatter.normalizeLegacyToken(rawToken)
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
            let id = (json["id"] as? String) ?? ""
            let username = (json["username"] as? String) ?? "discord_user"
            let global = (json["global_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let display = (global?.isEmpty == false) ? global! : username
            let avatar = json["avatar"] as? String
            return DiscordUserProfile(id: id, username: username, displayName: display, avatarHash: avatar)
        }
        return DiscordUserProfile(id: "", username: "discord_user", displayName: "Discord User", avatarHash: nil)
    }

    /// Validates a Discord user token against `/api/v10/users/@me` and returns the display name or username.
    public func verifyToken(_ rawToken: String) async throws -> String {
        let profile = try await verifyTokenProfile(rawToken)
        return profile.displayName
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

// MARK: - Cross-Module Social Presence Notifications

public extension Notification.Name {
    static let rechordDiscordCredentialsDidChange = Notification.Name("com.rechord.discord.credentialsDidChange")
    static let rechordDiscordSessionDidExpire = Notification.Name("com.rechord.discord.sessionDidExpire")
    static let rechordListenBrainzTokenDidChange = Notification.Name("com.rechord.listenbrainz.tokenDidChange")
}
