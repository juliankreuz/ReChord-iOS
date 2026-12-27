// ReChordNetwork — External playlist fetchers & payload parsers for Spotify (private + public),
// Qobuz, Deezer (with short-link resolution), Apple Music, and YouTube Music (#150 parity).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import ReChordCore

extension PlaylistLinkImporter {
    private static let embedTrackLimit = 100
    private static let pageSize = 100
    private static let maxSpotifyPages = 50
    private static let maxSpotifyTracks = 5_000
    private static let pathfinderV1URL = "https://api-partner.spotify.com/pathfinder/v1/query"
    private static let pathfinderV2URL = "https://api-partner.spotify.com/pathfinder/v2/query"
    private static let fetchPlaylistV1Hash = "19ff1327c29e99c208c86d7a9d8f1929cfdf3d3202a0ff4253c821f1901aa94d"
    private static let fetchPlaylistV2Hash = "346811f856fb0b7e4f6c59f8ebea78dd081c6e2fb01b77c954b26259d5fc6763"

    // MARK: - Pure Payload Parsers (Testable)

    /// Parses Spotify's public embed HTML (`<script id="__NEXT_DATA__">`) into title, tracks, and anonymous access token.
    public static func parseSpotifyEmbedHTML(
        _ html: String
    ) throws -> (title: String, tracks: [PlaylistImportTrack], accessToken: String?) {
        let detailed = try parseSpotifyEmbedHTMLDetailed(html)
        return (detailed.title, detailed.tracks, detailed.accessToken)
    }

    /// Parses Spotify's public embed HTML including optional playlist cover artwork URL.
    public static func parseSpotifyEmbedHTMLDetailed(
        _ html: String
    ) throws -> (title: String, tracks: [PlaylistImportTrack], accessToken: String?, coverUrl: String?) {
        guard let jsonString = extractScriptTag(id: "__NEXT_DATA__", in: html),
              let data = jsonString.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw PlaylistLinkImportError.parseFailure(
                "Could not parse Spotify playlist metadata. Make sure the playlist is public or connect Spotify in Settings."
            )
        }

        let props = (root["props"] as? [String: Any])?["pageProps"] as? [String: Any]
        let state = props?["state"] as? [String: Any]
        let entity = ((state?["data"] as? [String: Any])?["entity"] as? [String: Any])
            ?? (props?["entity"] as? [String: Any])

        guard let entity else {
            throw PlaylistLinkImportError.parseFailure(
                "Spotify playlist is private or unavailable. Connect Spotify in Settings or make the playlist public."
            )
        }

        let title = (entity["name"] as? String)
            ?? (entity["title"] as? String)
            ?? "Imported Spotify Playlist"

        let coverUrl = largestSpotifyImageURL(from: entity["coverArt"] as? [String: Any])
            ?? largestSpotifyImageURL(from: entity["visualIdentity"] as? [String: Any])

        let rawList = (entity["trackList"] as? [[String: Any]])
            ?? (entity["tracks"] as? [[String: Any]])
            ?? []

        var tracks: [PlaylistImportTrack] = []
        tracks.reserveCapacity(rawList.count)
        for obj in rawList {
            let rawTitle = (obj["title"] as? String) ?? (obj["name"] as? String) ?? ""
            let cleanTitle = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanTitle.isEmpty else { continue }
            let subtitle: String
            if let direct = obj["subtitle"] as? String {
                subtitle = direct
            } else if let artists = obj["artists"] as? [[String: Any]] {
                subtitle = artists.compactMap { $0["name"] as? String }.joined(separator: ", ")
            } else {
                subtitle = ""
            }
            let durationMs = (obj["duration"] as? Int) ?? (obj["durationMs"] as? Int)
            tracks.append(
                PlaylistImportTrack(
                    title: cleanTitle,
                    artist: subtitle.trimmingCharacters(in: .whitespacesAndNewlines),
                    durationMs: durationMs
                )
            )
        }

        guard !tracks.isEmpty else {
            throw PlaylistLinkImportError.noTracksFound("No tracks found in public Spotify playlist.")
        }

        let token = ((state?["settings"] as? [String: Any])?["session"] as? [String: Any])?["accessToken"] as? String
        return (title, tracks, token, coverUrl)
    }

    /// Parses Apple Music's public playlist HTML (`<script id="serialized-server-data">`).
    public static func parseAppleMusicHTML(
        _ html: String
    ) throws -> (title: String, tracks: [PlaylistImportTrack], partial: Bool) {
        let detailed = try parseAppleMusicHTMLDetailed(html)
        return (detailed.title, detailed.tracks, detailed.partial)
    }

    /// Parses Apple Music's public playlist HTML including optional cover URL.
    public static func parseAppleMusicHTMLDetailed(_ html: String) throws -> ExternalPlaylistFetch {
        guard let jsonString = extractScriptTag(id: "serialized-server-data", in: html),
              let data = jsonString.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) else {
            throw PlaylistLinkImportError.parseFailure("Apple Music did not expose playlist data.")
        }

        let dataArray: [Any]?
        if let arr = root as? [Any] {
            dataArray = arr
        } else if let dict = root as? [String: Any] {
            dataArray = dict["data"] as? [Any]
        } else {
            dataArray = nil
        }

        let page = (dataArray?.first as? [String: Any])?["data"] as? [String: Any]
        let sections = (page?["sections"] as? [[String: Any]]) ?? []
        let header = (sections.first { ($0["itemKind"] as? String) == "containerDetailHeaderLockup" }?["items"] as? [[String: Any]])?.first

        var tracks: [PlaylistImportTrack] = []
        for section in sections where (section["itemKind"] as? String) == "trackLockup" {
            let items = (section["items"] as? [[String: Any]]) ?? []
            for item in items {
                guard let rawTitle = item["title"] as? String else { continue }
                let cleanTitle = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleanTitle.isEmpty else { continue }
                let subtitleLinks = (item["subtitleLinks"] as? [[String: Any]]) ?? []
                let linkedArtists = subtitleLinks.compactMap { $0["title"] as? String }
                let artist = (item["artistName"] as? String) ?? linkedArtists.joined(separator: ", ")
                let durationMs: Int?
                if let intVal = item["duration"] as? Int {
                    durationMs = intVal
                } else if let strVal = item["duration"] as? String {
                    durationMs = Int(strVal)
                } else {
                    durationMs = nil
                }
                tracks.append(
                    PlaylistImportTrack(
                        title: cleanTitle,
                        artist: artist.trimmingCharacters(in: .whitespacesAndNewlines),
                        durationMs: durationMs
                    )
                )
            }
        }

        guard !tracks.isEmpty else {
            throw PlaylistLinkImportError.noTracksFound("No readable tracks in this Apple Music playlist.")
        }

        let headerTitle = (header?["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = (headerTitle?.isEmpty == false ? headerTitle : nil) ?? "Apple Music"
        let declaredCount: Int
        if let n = header?["trackCount"] as? Int {
            declaredCount = n
        } else if let s = header?["trackCount"] as? String, let n = Int(s) {
            declaredCount = n
        } else {
            declaredCount = tracks.count
        }
        let artworkTemplate = ((header?["artwork"] as? [String: Any])?["dictionary"] as? [String: Any])?["url"] as? String
            ?? (header?["artwork"] as? [String: Any])?["url"] as? String
        let coverUrl = artworkTemplate?
            .replacingOccurrences(of: "{w}", with: "600")
            .replacingOccurrences(of: "{h}", with: "600")
            .replacingOccurrences(of: "{f}", with: "jpg")

        return ExternalPlaylistFetch(
            title: title,
            tracks: tracks,
            partial: declaredCount > tracks.count,
            coverUrl: coverUrl
        )
    }

    /// Parses the initial response from `https://api.deezer.com/playlist/<id>`.
    public static func parseDeezerPlaylist(_ body: String) throws -> DeezerPlaylistPage {
        guard let data = body.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw PlaylistLinkImportError.parseFailure("Deezer returned an unexpected response.")
        }
        if let err = root["error"] as? [String: Any] {
            let code = err["code"] as? Int
            if code == 800 {
                throw PlaylistLinkImportError.parseFailure(
                    "This Deezer playlist is private or unavailable. Make it public to import by link."
                )
            }
            let message = (err["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            throw PlaylistLinkImportError.parseFailure(message?.isEmpty == false ? message! : "Deezer playlist unavailable.")
        }
        let rawTitle = (root["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = (rawTitle?.isEmpty == false ? rawTitle : nil) ?? "Deezer"
        let coverUrl = [
            root["picture_xl"] as? String,
            root["picture_big"] as? String,
            root["picture_medium"] as? String,
        ].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        let expectedTotal = root["nb_tracks"] as? Int
        let tracksObj = root["tracks"] as? [String: Any]
        let items = (tracksObj?["data"] as? [[String: Any]]) ?? []
        let tracks = items.compactMap(parseDeezerTrack)
        let rawNext = (tracksObj?["next"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let nextUrl = rawNext?.isEmpty == false ? rawNext : nil
        return DeezerPlaylistPage(
            title: title,
            coverUrl: coverUrl,
            tracks: tracks,
            nextUrl: nextUrl,
            expectedTotal: expectedTotal
        )
    }

    /// Parses a paginated Deezer tracks page (`next` cursor URL).
    public static func parseDeezerTracksPage(_ body: String) throws -> (tracks: [PlaylistImportTrack], nextUrl: String?) {
        guard let data = body.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw PlaylistLinkImportError.parseFailure("Deezer tracks page was invalid.")
        }
        if let err = root["error"] as? [String: Any] {
            let msg = (err["message"] as? String) ?? "Deezer tracks page returned an error."
            throw PlaylistLinkImportError.parseFailure(msg)
        }
        let items = (root["data"] as? [[String: Any]]) ?? []
        let tracks = items.compactMap(parseDeezerTrack)
        let rawNext = (root["next"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let nextUrl = rawNext?.isEmpty == false ? rawNext : nil
        return (tracks, nextUrl)
    }

    private static func parseDeezerTrack(_ item: [String: Any]) -> PlaylistImportTrack? {
        guard let rawTitle = item["title"] as? String else { return nil }
        let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        let artist = ((item["artist"] as? [String: Any])?["name"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let durationSec = item["duration"] as? Int
        return PlaylistImportTrack(
            title: title,
            artist: artist,
            durationMs: durationSec.flatMap { $0 > 0 ? $0 * 1000 : nil }
        )
    }

    // MARK: - Service Fetchers

    static func fetchSpotifyPlaylist(
        playlistId: String,
        spotifyCookie: String?,
        session: URLSession
    ) async throws -> ExternalPlaylistFetch {
        let resolvedCookie: String
        if let spotifyCookie {
            resolvedCookie = spotifyCookie.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            resolvedCookie = await SpotifyAccountStore.shared.savedCookie()
        }

        // Try signed-in private/public Spotify web-player API first when sp_dc cookie is connected.
        if !resolvedCookie.isEmpty {
            do {
                if let authenticated = try await fetchAuthenticatedSpotifyPlaylist(
                    playlistId: playlistId,
                    spDcCookie: resolvedCookie,
                    session: session
                ) {
                    return authenticated
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch let urlError as URLError where urlError.code == .cancelled {
                throw CancellationError()
            } catch {
                // Fall through to public embed so public playlists still work if sp_dc expired.
            }
        }

        // Public embed fallback
        guard let embedURL = URL(string: "https://open.spotify.com/embed/playlist/\(playlistId)") else {
            throw PlaylistLinkImportError.unsupportedLink
        }
        var request = URLRequest(url: embedURL)
        request.setValue(browserUserAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            if http.statusCode == 401 || http.statusCode == 403 || http.statusCode == 404 {
                throw PlaylistLinkImportError.parseFailure(
                    resolvedCookie.isEmpty
                        ? "This Spotify playlist is private or unavailable. Connect Spotify in Settings or make the playlist public."
                        : "This Spotify playlist is unavailable or your Spotify session expired. Reconnect Spotify in Settings."
                )
            }
            throw PlaylistLinkImportError.httpFailure(service: "Spotify", code: http.statusCode)
        }
        let html = String(data: data, encoding: .utf8) ?? ""
        var parsed = try parseSpotifyEmbedHTMLDetailed(html)

        var partial = false
        if parsed.tracks.count >= embedTrackLimit {
            if let token = parsed.accessToken, !token.isEmpty {
                do {
                    let (extra, paginationPartial) = try await fetchRemainingSpotifyTracks(
                        playlistId: playlistId,
                        token: token,
                        startOffset: parsed.tracks.count,
                        session: session
                    )
                    if !extra.isEmpty {
                        parsed.tracks.append(contentsOf: extra)
                    }
                    partial = paginationPartial
                } catch is CancellationError {
                    throw CancellationError()
                } catch let urlError as URLError where urlError.code == .cancelled {
                    throw CancellationError()
                } catch {
                    partial = true
                }
            } else {
                partial = true
            }
        }

        return ExternalPlaylistFetch(
            title: parsed.title,
            tracks: parsed.tracks,
            partial: partial,
            coverUrl: parsed.coverUrl
        )
    }

    private static func fetchAuthenticatedSpotifyPlaylist(
        playlistId: String,
        spDcCookie: String,
        session: URLSession
    ) async throws -> ExternalPlaylistFetch? {
        guard let tokenURL = URL(string: "https://open.spotify.com/get_access_token?reason=transport&productType=web_player") else {
            return nil
        }
        var tokenReq = URLRequest(url: tokenURL)
        tokenReq.setValue(browserUserAgent, forHTTPHeaderField: "User-Agent")
        tokenReq.setValue("sp_dc=\(spDcCookie)", forHTTPHeaderField: "Cookie")
        tokenReq.setValue("application/json", forHTTPHeaderField: "Accept")
        let (tokenData, tokenResp) = try await session.data(for: tokenReq)
        try Task.checkCancellation()
        guard let tokenHttp = tokenResp as? HTTPURLResponse, (200...299).contains(tokenHttp.statusCode),
              let tokenObj = try? JSONSerialization.jsonObject(with: tokenData) as? [String: Any],
              let bearer = tokenObj["accessToken"] as? String, !bearer.isEmpty,
              (tokenObj["isAnonymous"] as? Bool) != true else {
            return nil
        }

        var collected: [PlaylistImportTrack] = []
        var title: String?
        var coverUrl: String?
        var offset = 0
        var pagesFetched = 0
        var partial = false

        while pagesFetched < maxSpotifyPages && collected.count < maxSpotifyTracks {
            try Task.checkCancellation()
            pagesFetched += 1
            let bodyObj: [String: Any] = [
                "operationName": "fetchPlaylist",
                "variables": [
                    "uri": "spotify:playlist:\(playlistId)",
                    "offset": offset,
                    "limit": pageSize,
                    "enableWatchFeedEntrypoint": false,
                ],
                "extensions": [
                    "persistedQuery": [
                        "version": 1,
                        "sha256Hash": fetchPlaylistV2Hash,
                    ],
                ],
            ]
            guard let url = URL(string: pathfinderV2URL),
                  let bodyData = try? JSONSerialization.data(withJSONObject: bodyObj) else {
                break
            }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.httpBody = bodyData
            req.setValue(browserUserAgent, forHTTPHeaderField: "User-Agent")
            req.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
            req.setValue("WebPlayer", forHTTPHeaderField: "App-platform")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("application/json", forHTTPHeaderField: "Accept")

            let data: Data
            let resp: URLResponse
            do {
                (data, resp) = try await session.data(for: req)
            } catch {
                if isCancellationError(error) || Task.isCancelled {
                    throw CancellationError()
                }
                if collected.isEmpty { return nil }
                partial = true
                break
            }
            try Task.checkCancellation()
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let playlistV2 = (root["data"] as? [String: Any])?["playlistV2"] as? [String: Any],
                  let content = playlistV2["content"] as? [String: Any],
                  let items = content["items"] as? [[String: Any]] else {
                if collected.isEmpty { return nil }
                partial = true
                break
            }

            if offset == 0 {
                if let name = playlistV2["name"] as? String,
                   !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    title = name.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                coverUrl = largestSpotifyImageURL(from: playlistV2["images"] as? [String: Any])
            }

            if items.isEmpty {
                let totalCount = content["totalCount"] as? Int ?? 0
                if totalCount > offset { partial = true }
                break
            }

            for item in items {
                if collected.count >= maxSpotifyTracks {
                    partial = true
                    break
                }
                if let track = parseSpotifyPathfinderTrack(item) {
                    collected.append(track)
                }
            }

            let totalCount = content["totalCount"] as? Int ?? 0
            offset = ReChordSafeMath.saturatingAdd(offset, items.count)
            if totalCount <= 0 || offset >= totalCount {
                break
            }
            if pagesFetched >= maxSpotifyPages || collected.count >= maxSpotifyTracks {
                partial = true
                break
            }
        }

        guard !collected.isEmpty else { return nil }
        return ExternalPlaylistFetch(
            title: title ?? "Imported Spotify Playlist",
            tracks: collected,
            partial: partial,
            coverUrl: coverUrl
        )
    }

    private static func fetchRemainingSpotifyTracks(
        playlistId: String,
        token: String,
        startOffset: Int,
        session: URLSession
    ) async throws -> (tracks: [PlaylistImportTrack], partial: Bool) {
        var out: [PlaylistImportTrack] = []
        var offset = max(0, startOffset)
        var pagesFetched = 0
        var partial = false

        while pagesFetched < maxSpotifyPages && out.count < maxSpotifyTracks {
            try Task.checkCancellation()
            pagesFetched += 1
            let variables = #"{"uri":"spotify:playlist:\#(playlistId)","offset":\#(offset),"limit":\#(pageSize),"enableWatchFeedEntrypoint":false}"#
            let extensions = #"{"persistedQuery":{"version":1,"sha256Hash":"\#(fetchPlaylistV1Hash)"}}"#
            var comps = URLComponents(string: pathfinderV1URL)
            comps?.queryItems = [
                URLQueryItem(name: "operationName", value: "fetchPlaylist"),
                URLQueryItem(name: "variables", value: variables),
                URLQueryItem(name: "extensions", value: extensions),
            ]
            guard let url = comps?.url else {
                partial = true
                break
            }
            var request = URLRequest(url: url)
            request.setValue(browserUserAgent, forHTTPHeaderField: "User-Agent")
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("WebPlayer", forHTTPHeaderField: "App-platform")
            request.setValue("application/json", forHTTPHeaderField: "Accept")

            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await session.data(for: request)
            } catch {
                if isCancellationError(error) || Task.isCancelled {
                    throw CancellationError()
                }
                partial = true
                break
            }
            try Task.checkCancellation()
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                partial = true
                break
            }
            guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let content = (((root["data"] as? [String: Any])?["playlistV2"] as? [String: Any])?["content"] as? [String: Any]),
                  let items = content["items"] as? [[String: Any]] else {
                partial = true
                break
            }
            guard !items.isEmpty else {
                let totalCount = content["totalCount"] as? Int ?? 0
                if totalCount > offset { partial = true }
                break
            }

            for item in items {
                if out.count >= maxSpotifyTracks {
                    partial = true
                    break
                }
                if let track = parseSpotifyPathfinderTrack(item) {
                    out.append(track)
                }
            }

            let totalCount = content["totalCount"] as? Int ?? 0
            offset = ReChordSafeMath.saturatingAdd(offset, items.count)
            if totalCount <= 0 || offset >= totalCount { break }
            if pagesFetched >= maxSpotifyPages || out.count >= maxSpotifyTracks {
                partial = true
                break
            }
        }
        return (out, partial)
    }

    private static func parseSpotifyPathfinderTrack(_ item: [String: Any]) -> PlaylistImportTrack? {
        guard let trackData = (item["itemV2"] as? [String: Any])?["data"] as? [String: Any],
              let rawName = trackData["name"] as? String else {
            return nil
        }
        let title = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        let artistItems = ((trackData["artists"] as? [String: Any])?["items"] as? [[String: Any]]) ?? []
        let artist = artistItems
            .compactMap { ($0["profile"] as? [String: Any])?["name"] as? String }
            .joined(separator: ", ")
        let durationMs = (trackData["trackDuration"] as? [String: Any])?["totalMilliseconds"] as? Int
            ?? (trackData["duration"] as? [String: Any])?["totalMilliseconds"] as? Int
        return PlaylistImportTrack(title: title, artist: artist, durationMs: durationMs)
    }

    private static func largestSpotifyImageURL(from container: [String: Any]?) -> String? {
        guard let container else { return nil }
        var sources: [[String: Any]] = []
        if let direct = container["sources"] as? [[String: Any]] {
            sources.append(contentsOf: direct)
        }
        if let items = container["items"] as? [[String: Any]] {
            for item in items {
                if let nested = item["sources"] as? [[String: Any]] {
                    sources.append(contentsOf: nested)
                }
            }
        }
        let best = sources.max { ($0["width"] as? Int ?? 0) < ($1["width"] as? Int ?? 0) }
        let url = (best?["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return url?.isEmpty == false ? url : nil
    }

    static func fetchQobuzPlaylist(
        playlistId: String,
        qobuzClient: QobuzClient,
        qobuzCanStream: Bool
    ) async throws -> ExternalPlaylistFetch {
        let fetched = try await qobuzClient.fetchPlaylist(playlistId: playlistId)
        let coverFallback = fetched.coverUrl.flatMap(URL.init(string:))
        let tracks: [PlaylistImportTrack] = fetched.tracks.map { track in
            let fallbackSong: Song?
            if qobuzCanStream && track.streamable {
                let srHz = track.maximumSamplingRate.map { Int(($0 * 1000.0).rounded()) }
                fallbackSong = Song(
                    videoId: "qobuz:\(track.id)",
                    title: track.fullTitle,
                    artist: track.bestArtist,
                    thumbnailURL: track.bestArtworkURL ?? coverFallback,
                    durationSeconds: track.duration > 0 ? Double(track.duration) : nil,
                    albumName: track.album?.title,
                    releaseDate: ReleaseDateParser.parseReleaseDate(track.album?.releaseDateOriginal),
                    isExplicit: track.parentalWarning,
                    sourceKind: .qobuz,
                    codecName: "FLAC",
                    sampleRateHz: srHz,
                    bitDepth: track.maximumBitDepth
                )
            } else {
                fallbackSong = nil
            }
            return PlaylistImportTrack(
                title: track.fullTitle,
                artist: track.bestArtist,
                durationMs: track.duration > 0 ? track.duration * 1000 : nil,
                directFallbackSong: fallbackSong
            )
        }
        return ExternalPlaylistFetch(
            title: fetched.title,
            tracks: tracks,
            partial: fetched.partial,
            coverUrl: fetched.coverUrl
        )
    }

    static func resolveDeezerShortLink(url: URL, session: URLSession) async throws -> String {
        let allowedHosts = deezerHosts.union(deezerShortHosts)
        var currentURL = url
        for _ in 0..<5 {
            try Task.checkCancellation()
            if let playlistId = extractDeezerPlaylistId(from: currentURL.absoluteString) {
                return playlistId
            }
            guard currentURL.scheme?.lowercased() == "https",
                  let host = currentURL.host?.lowercased(),
                  allowedHosts.contains(host),
                  !CleartextGuard.isPrivateOrLocalHost(host) else {
                throw PlaylistLinkImportError.parseFailure("That Deezer link does not point to a playlist.")
            }
            var request = URLRequest(url: currentURL)
            request.httpMethod = "HEAD"
            request.setValue(browserUserAgent, forHTTPHeaderField: "User-Agent")
            let (_, response) = try await manualRedirectSession.data(for: request)
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse,
                  (300...399).contains(http.statusCode),
                  let location = http.value(forHTTPHeaderField: "Location"),
                  let nextURL = URL(string: location, relativeTo: currentURL)?.absoluteURL else {
                if let finalURL = response.url?.absoluteString,
                   let playlistId = extractDeezerPlaylistId(from: finalURL) {
                    return playlistId
                }
                throw PlaylistLinkImportError.parseFailure("That Deezer link does not point to a playlist.")
            }
            currentURL = nextURL
        }
        if let playlistId = extractDeezerPlaylistId(from: currentURL.absoluteString) {
            return playlistId
        }
        throw PlaylistLinkImportError.parseFailure("That Deezer link does not point to a playlist.")
    }

    static func fetchDeezerPlaylist(
        playlistId: String,
        session: URLSession
    ) async throws -> ExternalPlaylistFetch {
        guard let firstURL = URL(string: "https://api.deezer.com/playlist/\(playlistId)") else {
            throw PlaylistLinkImportError.unsupportedLink
        }
        var firstReq = URLRequest(url: firstURL)
        firstReq.setValue(browserUserAgent, forHTTPHeaderField: "User-Agent")
        let (firstData, firstResp) = try await session.data(for: firstReq)
        try Task.checkCancellation()
        if let http = firstResp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw PlaylistLinkImportError.httpFailure(service: "Deezer", code: http.statusCode)
        }
        let firstBody = String(data: firstData, encoding: .utf8) ?? ""
        let firstPage = try parseDeezerPlaylist(firstBody)
        var tracks = firstPage.tracks
        var nextUrl = firstPage.nextUrl
        var partial = false
        var seen = Set<String>()

        while let rawNext = nextUrl {
            try Task.checkCancellation()
            guard seen.insert(rawNext).inserted, seen.count <= 100,
                  let pageURL = URL(string: rawNext),
                  pageURL.scheme?.lowercased() == "https",
                  let host = pageURL.host?.lowercased(),
                  host == "api.deezer.com" else {
                partial = true
                break
            }
            do {
                var pageReq = URLRequest(url: pageURL)
                pageReq.setValue(browserUserAgent, forHTTPHeaderField: "User-Agent")
                let (pageData, pageResp) = try await session.data(for: pageReq)
                try Task.checkCancellation()
                guard let http = pageResp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                    partial = true
                    break
                }
                let pageBody = String(data: pageData, encoding: .utf8) ?? ""
                let parsed = try parseDeezerTracksPage(pageBody)
                tracks.append(contentsOf: parsed.tracks)
                nextUrl = parsed.nextUrl
            } catch {
                if isCancellationError(error) || Task.isCancelled {
                    throw CancellationError()
                }
                partial = true
                break
            }
        }

        if let expected = firstPage.expectedTotal, tracks.count < expected {
            partial = true
        }
        guard !tracks.isEmpty else {
            throw PlaylistLinkImportError.noTracksFound("No readable tracks in this Deezer playlist.")
        }
        return ExternalPlaylistFetch(
            title: firstPage.title,
            tracks: tracks,
            partial: partial,
            coverUrl: firstPage.coverUrl
        )
    }

    static func fetchAppleMusicPlaylist(
        url: URL,
        session: URLSession
    ) async throws -> ExternalPlaylistFetch {
        var request = URLRequest(url: url)
        request.setValue(browserUserAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw PlaylistLinkImportError.httpFailure(service: "Apple Music", code: http.statusCode)
        }
        let html = String(data: data, encoding: .utf8) ?? ""
        return try parseAppleMusicHTMLDetailed(html)
    }

    static func fetchYouTubePlaylist(
        playlistId: String,
        innerTube: InnerTubeClient
    ) async throws -> PlaylistLinkPreview {
        let browseId = "VL\(playlistId)"
        let first = try await innerTube.browse(browseId: browseId)
        try Task.checkCancellation()

        var songs: [Song] = []
        var seenIds = Set<String>()
        for shelf in first.shelves {
            for item in shelf.items {
                if case .song(let song) = item, !song.videoId.isEmpty, seenIds.insert(song.videoId).inserted {
                    songs.append(song)
                }
            }
        }

        var seenTokens = Set<String>()
        var nextToken = first.continuationToken
        var partial = false
        while let token = nextToken, !token.isEmpty {
            try Task.checkCancellation()
            if !seenTokens.insert(token).inserted || seenTokens.count > 200 {
                partial = true
                break
            }
            do {
                let page = try await innerTube.browsePlaylistContinuation(token: token)
                var added = false
                for song in page.songs where !song.videoId.isEmpty && seenIds.insert(song.videoId).inserted {
                    songs.append(song)
                    added = true
                }
                if !added || page.continuationToken == token {
                    break
                }
                nextToken = page.continuationToken
            } catch {
                if isCancellationError(error) || Task.isCancelled {
                    throw CancellationError()
                }
                partial = true
                break
            }
        }
        try Task.checkCancellation()

        let title = first.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let coverUrl = first.headerThumbnailURL?.absoluteString ?? songs.first?.thumbnailURL?.absoluteString
        return PlaylistLinkPreview(
            title: (title?.isEmpty == false ? title : nil) ?? "YouTube Music",
            songs: songs,
            missed: [],
            partial: partial,
            coverUrl: coverUrl
        )
    }

    private static func extractScriptTag(id: String, in html: String) -> String? {
        let escapedId = NSRegularExpression.escapedPattern(for: id)
        let pattern = #"<script[^>]*id="\#(escapedId)"[^>]*>(.*?)</script>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else {
            return nil
        }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        guard let match = regex.firstMatch(in: html, options: [], range: range),
              match.numberOfRanges > 1,
              let bodyRange = Range(match.range(at: 1), in: html) else {
            return nil
        }
        return String(html[bodyRange])
    }
}
