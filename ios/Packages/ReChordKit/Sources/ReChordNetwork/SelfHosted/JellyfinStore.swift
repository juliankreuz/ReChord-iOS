import Foundation
import Observation
import ReChordCore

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
