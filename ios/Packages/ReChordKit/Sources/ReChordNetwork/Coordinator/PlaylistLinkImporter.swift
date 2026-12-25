// ReChordNetwork — Multi-service Playlist Link Importer (Android PlaylistLinkImporter.kt + SpotifyImporter.kt parity).
// Supports public Spotify, Apple Music, and YouTube / YouTube Music playlist links and resolves tracks via TrackMatcher.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import ReChordCore

/// Single track metadata parsed from an external playlist link before YouTube Music matching.
public struct PlaylistImportTrack: Sendable, Equatable, Hashable, Identifiable {
    public var id: String { "\(title.lowercased())|\(artist.lowercased())|\(durationMs ?? -1)" }
    public let title: String
    public let artist: String
    public let durationMs: Int?

    public init(title: String, artist: String, durationMs: Int? = nil) {
        self.title = title
        self.artist = artist
        self.durationMs = durationMs
    }
}

/// Preview of a parsed and matched external playlist before saving to YouTube Music or on-device storage.
public struct PlaylistLinkPreview: Sendable, Equatable {
    public let title: String
    public let songs: [Song]
    public let missed: [PlaylistImportTrack]
    public let partial: Bool

    public init(
        title: String,
        songs: [Song],
        missed: [PlaylistImportTrack] = [],
        partial: Bool = false
    ) {
        self.title = title
        self.songs = songs
        self.missed = missed
        self.partial = partial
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
            return "Enter an Apple Music, Spotify, or YouTube Music playlist link."
        case .httpFailure(let service, let code):
            return "\(service) playlist unavailable (HTTP \(code))."
        case .parseFailure(let message):
            return message
        case .noTracksFound(let message):
            return message
        }
    }
}

/// Parses public Spotify, Apple Music, and YouTube Music playlist links and matches tracks on YouTube Music.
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

    private static let knownLanguages: [String] = [
        "Tamil", "Telugu", "Kannada", "Malayalam", "Hindi",
        "English", "Punjabi", "Marathi", "Bengali", "Bhojpuri", "Gujarati",
    ]

    private static let browserUserAgent =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"

    private static let embedTrackLimit = 100
    private static let pageSize = 100
    private static let maxSpotifyPages = 50
    private static let maxSpotifyTracks = 5_000
    private static let pathfinderURL = "https://api-partner.spotify.com/pathfinder/v1/query"
    private static let fetchPlaylistHash = "19ff1327c29e99c208c86d7a9d8f1929cfdf3d3202a0ff4253c821f1901aa94d"

    private static let defaultSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpShouldSetCookies = false
        cfg.httpCookieStorage = nil
        cfg.urlCache = nil
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 30
        return URLSession(configuration: cfg)
    }()

    // MARK: - Link Parsing (Pure / Testable)

    /// Extracts a 22-character Spotify playlist ID from a Spotify URL or `spotify:playlist:` URI.
    public static func extractSpotifyPlaylistId(from input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.hasPrefix("spotify:playlist:") {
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
              host == "music.youtube.com" || host == "www.youtube.com" || host == "youtube.com",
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

    private static func isValidSpotifyId(_ candidate: String) -> Bool {
        candidate.count == 22 && candidate.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    // MARK: - HTML Payload Parsers (Pure / Testable)

    /// Parses Spotify's public embed HTML (`<script id="__NEXT_DATA__">`) into playlist title, tracks, and optional anonymous access token.
    public static func parseSpotifyEmbedHTML(_ html: String) throws -> (title: String, tracks: [PlaylistImportTrack], accessToken: String?) {
        guard let jsonString = extractScriptTag(id: "__NEXT_DATA__", in: html),
              let data = jsonString.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw PlaylistLinkImportError.parseFailure(
                "Could not parse Spotify playlist metadata. Make sure the playlist is public."
            )
        }

        let props = (root["props"] as? [String: Any])?["pageProps"] as? [String: Any]
        let state = props?["state"] as? [String: Any]
        let entity = ((state?["data"] as? [String: Any])?["entity"] as? [String: Any])
            ?? (props?["entity"] as? [String: Any])

        guard let entity else {
            throw PlaylistLinkImportError.parseFailure("Spotify playlist entity missing or private.")
        }

        let title = (entity["name"] as? String)
            ?? (entity["title"] as? String)
            ?? "Imported Spotify Playlist"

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
        return (title, tracks, token)
    }

    /// Parses Apple Music's public playlist HTML (`<script id="serialized-server-data">`) matching Android `PlaylistLinkImporter.parseApplePage`.
    public static func parseAppleMusicHTML(_ html: String) throws -> (title: String, tracks: [PlaylistImportTrack], partial: Bool) {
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
        return (title, tracks, declaredCount > tracks.count)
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

    // MARK: - Full Async Load & Match Pipeline

    /// Fetches a Spotify, Apple Music, or YouTube Music playlist link and resolves tracks on YouTube Music.
    public static func load(
        link: String,
        language: String?,
        innerTube: InnerTubeClient = .shared,
        session: URLSession? = nil,
        onProgress: @escaping @Sendable (Int, Int) -> Void
    ) async throws -> PlaylistLinkPreview {
        let session = session ?? Self.defaultSession
        let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)

        // 1. Spotify playlist URL or URI
        if let spotifyId = extractSpotifyPlaylistId(from: trimmed) {
            let (title, tracks, partial) = try await fetchSpotifyPlaylist(playlistId: spotifyId, session: session)
            let (songs, missed) = try await resolveTracks(
                tracks,
                language: language,
                innerTube: innerTube,
                onProgress: onProgress
            )
            return PlaylistLinkPreview(title: title, songs: songs, missed: missed, partial: partial)
        }

        guard let url = URL(string: trimmed), url.scheme?.lowercased() == "https" else {
            throw PlaylistLinkImportError.unsupportedLink
        }

        // 2. YouTube / YouTube Music playlist link
        if let ytPlaylistId = extractYouTubePlaylistId(from: trimmed) {
            return try await fetchYouTubePlaylist(playlistId: ytPlaylistId, innerTube: innerTube)
        }

        // 3. Apple Music playlist link
        guard isAppleMusicPlaylistURL(url) else {
            throw PlaylistLinkImportError.unsupportedLink
        }

        var request = URLRequest(url: url)
        request.setValue(browserUserAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw PlaylistLinkImportError.httpFailure(service: "Apple Music", code: http.statusCode)
        }
        let html = String(data: data, encoding: .utf8) ?? ""
        let (title, tracks, partial) = try parseAppleMusicHTML(html)
        let (songs, missed) = try await resolveTracks(
            tracks,
            language: language,
            innerTube: innerTube,
            onProgress: onProgress
        )
        return PlaylistLinkPreview(title: title, songs: songs, missed: missed, partial: partial)
    }

    private static func fetchSpotifyPlaylist(
        playlistId: String,
        session: URLSession
    ) async throws -> (title: String, tracks: [PlaylistImportTrack], partial: Bool) {
        guard let embedURL = URL(string: "https://open.spotify.com/embed/playlist/\(playlistId)") else {
            throw PlaylistLinkImportError.unsupportedLink
        }
        var request = URLRequest(url: embedURL)
        request.setValue(browserUserAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw PlaylistLinkImportError.httpFailure(service: "Spotify", code: http.statusCode)
        }
        let html = String(data: data, encoding: .utf8) ?? ""
        var (title, tracks, token) = try parseSpotifyEmbedHTML(html)

        var partial = false
        if tracks.count >= embedTrackLimit {
            if let token, !token.isEmpty {
                do {
                    let (extra, paginationPartial) = try await fetchRemainingSpotifyTracks(
                        playlistId: playlistId,
                        token: token,
                        startOffset: tracks.count,
                        session: session
                    )
                    if !extra.isEmpty {
                        tracks.append(contentsOf: extra)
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

        return (title, tracks, partial)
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
            let extensions = #"{"persistedQuery":{"version":1,"sha256Hash":"\#(fetchPlaylistHash)"}}"#
            var comps = URLComponents(string: pathfinderURL)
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

            let (data, response) = try await session.data(for: request)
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
                if totalCount > offset {
                    partial = true
                }
                break
            }

            for item in items {
                if out.count >= maxSpotifyTracks {
                    partial = true
                    break
                }
                guard let trackData = (item["itemV2"] as? [String: Any])?["data"] as? [String: Any],
                      let rawName = trackData["name"] as? String else {
                    continue
                }
                let title = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty else { continue }
                let artistItems = ((trackData["artists"] as? [String: Any])?["items"] as? [[String: Any]]) ?? []
                let artist = artistItems
                    .compactMap { ($0["profile"] as? [String: Any])?["name"] as? String }
                    .joined(separator: ", ")
                let durationMs = (trackData["trackDuration"] as? [String: Any])?["totalMilliseconds"] as? Int
                out.append(PlaylistImportTrack(title: title, artist: artist, durationMs: durationMs))
            }

            let totalCount = content["totalCount"] as? Int ?? 0
            offset = ReChordSafeMath.saturatingAdd(offset, items.count)
            if totalCount <= 0 || offset >= totalCount {
                break
            }
            if pagesFetched >= maxSpotifyPages || out.count >= maxSpotifyTracks {
                partial = true
                break
            }
        }
        return (out, partial)
    }

    private static func fetchYouTubePlaylist(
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
        }

        let title = first.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        return PlaylistLinkPreview(
            title: (title?.isEmpty == false ? title : nil) ?? "YouTube Music",
            songs: songs,
            missed: [],
            partial: partial
        )
    }

    // MARK: - Bounded-Concurrency Track Matching

    private static func resolveTracks(
        _ tracks: [PlaylistImportTrack],
        language: String?,
        innerTube: InnerTubeClient,
        onProgress: @escaping @Sendable (Int, Int) -> Void
    ) async throws -> ([Song], [PlaylistImportTrack]) {
        guard !tracks.isEmpty else { return ([], []) }

        let cleanLang: String? = {
            guard let raw = language?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty,
                  raw.caseInsensitiveCompare("No Preference") != .orderedSame,
                  raw.caseInsensitiveCompare("Multilingual") != .orderedSame else {
                return nil
            }
            return raw
        }()

        let total = tracks.count
        let maxConcurrency = 4
        var matchedByIndex: [Int: Song] = [:]
        var missedByIndex: [Int: PlaylistImportTrack] = [:]
        var completed = 0

        try await withThrowingTaskGroup(of: (Int, Song?, PlaylistImportTrack).self) { group in
            var nextIndex = 0

            func enqueue(_ idx: Int) {
                let track = tracks[idx]
                group.addTask {
                    try Task.checkCancellation()
                    let match: Song?
                    do {
                        match = try await matchSingleTrack(
                            track,
                            language: cleanLang,
                            innerTube: innerTube
                        )
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        // Retry once on transient network/search failure before falling back so
                        // temporary blips don't silently gray out playlist tracks.
                        try Task.checkCancellation()
                        do {
                            match = try await matchSingleTrack(
                                track,
                                language: cleanLang,
                                innerTube: innerTube
                            )
                        } catch is CancellationError {
                            throw CancellationError()
                        } catch {
                            match = nil
                        }
                    }
                    return (idx, match, track)
                }
            }

            while nextIndex < min(maxConcurrency, total) {
                enqueue(nextIndex)
                nextIndex += 1
            }

            for try await (idx, song, track) in group {
                try Task.checkCancellation()
                if let song {
                    matchedByIndex[idx] = song
                } else {
                    missedByIndex[idx] = track
                }
                completed += 1
                onProgress(completed, total)

                if nextIndex < total {
                    enqueue(nextIndex)
                    nextIndex += 1
                }
            }
        }

        var songs: [Song] = []
        var missed: [PlaylistImportTrack] = []
        for idx in 0..<total {
            if let song = matchedByIndex[idx] {
                songs.append(song)
            } else if let track = missedByIndex[idx] {
                missed.append(track)
            }
        }
        return (songs, missed)
    }

    /// Matches a single imported track against a caller-supplied search closure, propagating
    /// search/network errors instead of collapsing transient failures into a permanent miss.
    /// When the strict `SONGS` search succeeds cleanly with no match and `videoSearch` is provided,
    /// falls back to YouTube `VIDEOS` search via `TrackMatcher.bestVideoFallback` (Android v1.32.4 parity).
    public static func matchTrackWith(
        _ track: PlaylistImportTrack,
        language: String? = nil,
        search: @Sendable (String) async throws -> [Song],
        videoSearch: (@Sendable (String) async throws -> [Song])? = nil
    ) async throws -> Song? {
        let target = TrackMatcher.Target(
            title: track.title,
            artist: track.artist,
            durationSeconds: track.durationMs.map { $0 / 1000 }
        )
        let cleanedTitle = TrackMatcher.titleQuery(target)
        let cleanedArtist = TrackMatcher.primaryArtist(track.artist)
        let effectiveTitle = cleanedTitle.isEmpty ? track.title.trimmingCharacters(in: .whitespacesAndNewlines) : cleanedTitle
        let effectiveArtist = cleanedArtist.isEmpty ? track.artist.trimmingCharacters(in: .whitespacesAndNewlines) : cleanedArtist
        let baseQuery = [effectiveTitle, effectiveArtist].filter { !$0.isEmpty }.joined(separator: " ")
        let query = if let language { "\(baseQuery) \(language)".trimmingCharacters(in: .whitespaces) } else { baseQuery }
        guard !query.isEmpty else { return nil }

        func makeCandidates(from pool: [Song]) -> [TrackMatcher.Candidate] {
            pool.map { song in
                TrackMatcher.Candidate(
                    id: song.videoId,
                    title: song.title,
                    artist: song.artist,
                    albumName: song.albumName,
                    durationSeconds: song.durationSeconds.flatMap { ($0.isFinite && $0 > 0) ? ReChordSafeMath.safeRoundedInt($0, min: 1, max: 86_400) : nil }
                )
            }
        }

        func filterNonConflictingLanguage(_ pool: [Song], language: String) -> [Song] {
            let conflicting = knownLanguages.filter { $0.caseInsensitiveCompare(language) != .orderedSame }
            return pool.filter { candidate in
                let meta = "\(candidate.title) \(candidate.artist) \(candidate.albumName ?? "")".lowercased()
                return !conflicting.contains { other in
                    let lower = other.lowercased()
                    return meta.contains("(\(lower))")
                        || meta.contains("\(lower) version")
                        || meta.contains("\(lower) song")
                }
            }
        }

        func pickBest(in pool: [Song], matcher: ([TrackMatcher.Candidate], TrackMatcher.Target) -> TrackMatcher.Candidate?) -> Song? {
            guard !pool.isEmpty else { return nil }
            let overall = matcher(makeCandidates(from: pool), target).flatMap { chosen in
                pool.first { $0.videoId == chosen.id }
            }
            guard let language else { return overall }
            let preferredPool = filterNonConflictingLanguage(pool, language: language)
            let preferred = matcher(makeCandidates(from: preferredPool), target).flatMap { chosen in
                preferredPool.first { $0.videoId == chosen.id }
            }
            return preferred ?? overall
        }

        let songs = try await search(query)
        if let matchedSong = pickBest(in: songs, matcher: { TrackMatcher.best(candidates: $0, target: $1) }) {
            return matchedSong
        }

        guard let videoSearch else { return nil }
        let videos = try await videoSearch(query)
        return pickBest(in: videos, matcher: { TrackMatcher.bestVideoFallback(candidates: $0, target: $1) })
    }

    private static func matchSingleTrack(
        _ track: PlaylistImportTrack,
        language: String?,
        innerTube: InnerTubeClient
    ) async throws -> Song? {
        try await matchTrackWith(
            track,
            language: language,
            search: { query in
                try await innerTube.searchRich(query: query, filter: .songs).songs
            },
            videoSearch: { query in
                try await innerTube.searchRich(query: query, filter: .videos).songs
            }
        )
    }
}
