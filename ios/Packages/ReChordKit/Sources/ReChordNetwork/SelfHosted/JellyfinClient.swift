import Foundation
import Observation
import ReChordCore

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
            let urlString = "\(normalized)/Users/\(encodedUserId)/Items?IncludeItemTypes=Audio&Recursive=true&SortBy=AlbumArtist,Album,ParentIndexNumber,IndexNumber,SortName&SortOrder=Ascending&Fields=MediaSources,Genres,AlbumArtist,Artists,RunTimeTicks,ProductionYear,PremiereDate&StartIndex=\(startIndex)&Limit=\(Self.pageSize)"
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

            let page = try await fetchJSONWithRetry(ItemsResponse.self, request: request)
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
        let decoded = try await fetchJSONWithRetry(PlaylistResponse.self, request: request)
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
        let urlString = "\(normalized)/Playlists/\(encodedPlaylistId)/Items?UserId=\(encodedUserId)&Fields=MediaSources,Genres,AlbumArtist,Artists,RunTimeTicks,ProductionYear,PremiereDate&Limit=\(Self.pageSize)"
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
        let decoded = try await fetchJSONWithRetry(ItemsResponse.self, request: request)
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

    private static func isTransientHTTPStatus(_ code: Int) -> Bool {
        code == 502 || code == 503 || code == 504
    }

    private static func isTransientNetworkError(_ error: URLError) -> Bool {
        switch error.code {
        case .timedOut,
             .networkConnectionLost,
             .cannotConnectToHost,
             .cannotFindHost,
             .dnsLookupFailed,
             .notConnectedToInternet,
             .resourceUnavailable,
             .cannotLoadFromNetwork:
            return true
        default:
            return false
        }
    }

    private func fetchJSONWithRetry<T: Decodable>(
        _ type: T.Type,
        request: URLRequest,
        maxBytes: Int = JellyfinClient.maxPageBodyBytes
    ) async throws -> T {
        var lastError: Error?
        for attempt in 0...1 {
            try Task.checkCancellation()
            do {
                let (data, response) = try await fetchBounded(
                    request: request,
                    maxBytes: maxBytes,
                    drainErrorBody: false
                )
                switch response.statusCode {
                case 200..<300:
                    return try JSONDecoder().decode(T.self, from: data)
                case 401:
                    throw JellyfinError.sessionExpired
                case 403:
                    throw JellyfinError.accessDenied
                case let code where Self.isTransientHTTPStatus(code) && attempt == 0:
                    lastError = JellyfinError.httpError(code)
                    continue
                default:
                    throw JellyfinError.httpError(response.statusCode)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch let err as JellyfinError {
                throw err
            } catch let urlErr as URLError where urlErr.code == .cancelled {
                throw CancellationError()
            } catch let urlErr as URLError where attempt == 0 && Self.isTransientNetworkError(urlErr) {
                lastError = urlErr
                continue
            } catch {
                throw error
            }
        }
        throw lastError ?? JellyfinError.httpError(503)
    }

    private func fetchBounded(
        request: URLRequest,
        maxBytes: Int,
        drainErrorBody: Bool = true
    ) async throws -> (Data, HTTPURLResponse) {
        let (bytes, response) = try await session.bytes(for: request)
        var finished = false
        defer {
            if !finished {
                bytes.task.cancel()
            }
        }
        guard let http = response as? HTTPURLResponse else {
            throw JellyfinError.invalidResponse("Non-HTTP response from Jellyfin server")
        }
        if !drainErrorBody && !(200..<300).contains(http.statusCode) {
            return (Data(), http)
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
        finished = true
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
            releaseDate: item.premiereDate,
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
        let premiereDate: String?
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
            case premiereDate = "PremiereDate"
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
