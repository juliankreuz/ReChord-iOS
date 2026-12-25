import CryptoKit
import Foundation
import OSLog
import ReChordCore
#if canImport(UIKit)
import UIKit
#endif

extension CanvasRepository {
    // MARK: - Provider 1: Apple Music Editorial Video

    static var storefront: String {
        if let region = Locale.current.region?.identifier, region.count == 2 {
            return region.lowercased()
        }
        return "us"
    }

    static var countryCodeUpper: String {
        storefront.uppercased()
    }

    struct ProviderOutcome {
        let artwork: CanvasArtwork?
        let networkSucceeded: Bool
    }

    struct AppleHTTPResult {
        let data: Data?
        let statusCode: Int?
    }

    func searchAppleMusic(title: String, artist: String, album: String?) async -> ProviderOutcome {
        guard let bearer = await appleBearerToken() else {
            return ProviderOutcome(artwork: nil, networkSucceeded: false)
        }

        var baseTermParts: [String] = []
        if !title.localizedCaseInsensitiveContains(artist) {
            baseTermParts.append(artist)
        }
        baseTermParts.append(title)

        var termParts = baseTermParts
        let appendedAlbum = album.map { !$0.isEmpty && !title.localizedCaseInsensitiveContains($0) } ?? false
        if appendedAlbum, let album {
            termParts.append(album)
        }

        func queryAppleHits(term: String, storefront: String) async -> (hits: [[String: Any]], statusCode: Int?, networkSucceeded: Bool) {
            var comps = URLComponents(string: "\(Self.appleAmpBase)/\(storefront)/search")
            comps?.queryItems = [
                URLQueryItem(name: "term", value: term),
                URLQueryItem(name: "types", value: "songs"),
                URLQueryItem(name: "limit", value: "10"),
                URLQueryItem(name: "extend", value: "editorialVideo"),
                URLQueryItem(name: "include", value: "albums"),
            ]
            guard let url = comps?.url else {
                return ([], nil, false)
            }
            let result = await appleGet(url: url, bearer: bearer)
            guard let data = result.data,
                  let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                return ([], result.statusCode, false)
            }
            let hits = (((root["results"] as? [String: Any])?["songs"] as? [String: Any])?["data"] as? [[String: Any]]) ?? []
            return (hits, result.statusCode, true)
        }

        var activeStorefront = Self.storefront
        var primaryQuery = await queryAppleHits(term: termParts.joined(separator: " "), storefront: activeStorefront)
        if !primaryQuery.networkSucceeded,
           activeStorefront != "us",
           primaryQuery.statusCode == 400 || primaryQuery.statusCode == 404 {
            activeStorefront = "us"
            primaryQuery = await queryAppleHits(term: termParts.joined(separator: " "), storefront: activeStorefront)
        }
        guard primaryQuery.networkSucceeded else {
            return ProviderOutcome(artwork: nil, networkSucceeded: false)
        }

        var hits = primaryQuery.hits
        if hits.isEmpty && appendedAlbum {
            let fallbackQuery = await queryAppleHits(term: baseTermParts.joined(separator: " "), storefront: activeStorefront)
            if fallbackQuery.networkSucceeded {
                hits = fallbackQuery.hits
            }
        }
        let ranked: [(Int, [String: Any])] = hits.compactMap { songDict in
            guard let s = Self.scoreAppleHit(songDict, wantTitle: title, wantArtist: artist, wantAlbum: album) else {
                return nil
            }
            return (s, songDict)
        }.sorted { $0.0 > $1.0 }

        var seenAlbumIds = Set<String>()
        for (score, songDict) in ranked {
            if Task.isCancelled || score < Self.minAppleScore { break }
            guard let attrs = songDict["attributes"] as? [String: Any] else { continue }
            let songName = attrs["name"] as? String
            let songArtist = attrs["artistName"] as? String
            let albumName = attrs["albumName"] as? String

            if let video = attrs["editorialVideo"] as? [String: Any],
               let urls = Self.extractAppleMotionURLs(from: video) {
                let candidate = CanvasArtwork(
                    url: urls.primary,
                    fallbackURL: urls.alternate,
                    portraitURL: urls.tall,
                    title: songName,
                    artist: songArtist,
                    album: albumName,
                    source: .apple
                )
                if candidate.matches(wantTitle: title, wantArtist: artist, wantAlbum: album) {
                    return ProviderOutcome(artwork: candidate, networkSucceeded: true)
                }
            }

            if !Task.isCancelled,
               let albumId = Self.extractAppleAlbumId(from: songDict),
               seenAlbumIds.insert(albumId).inserted,
               let albumArt = await fetchAppleAlbum(
                albumId: albumId,
                storefront: activeStorefront,
                bearer: bearer,
                songTitle: songName,
                songArtist: songArtist,
                ignoringMarkersIn: album ?? title
               ),
               albumArt.matches(wantTitle: title, wantArtist: artist, wantAlbum: album) {
                return ProviderOutcome(artwork: albumArt, networkSucceeded: true)
            }
        }

        return ProviderOutcome(artwork: nil, networkSucceeded: true)
    }

    func fetchAppleAlbum(
        albumId: String,
        storefront: String,
        bearer: String,
        songTitle: String?,
        songArtist: String?,
        ignoringMarkersIn requestedText: String? = nil
    ) async -> CanvasArtwork? {
        var comps = URLComponents(string: "\(Self.appleAmpBase)/\(storefront)/albums/\(albumId)")
        comps?.queryItems = [URLQueryItem(name: "extend", value: "editorialVideo")]
        guard let url = comps?.url,
              let data = await appleGet(url: url, bearer: bearer).data,
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let albumDict = (root["data"] as? [[String: Any]])?.first,
              let attrs = albumDict["attributes"] as? [String: Any] else {
            return nil
        }

        let albumName = (attrs["name"] as? String) ?? ""
        if Self.isCompilationAlbum(albumName, ignoringMarkersIn: requestedText) { return nil }
        guard let video = attrs["editorialVideo"] as? [String: Any],
              let urls = Self.extractAppleMotionURLs(from: video) else {
            return nil
        }

        return CanvasArtwork(
            url: urls.primary,
            fallbackURL: urls.alternate,
            portraitURL: urls.tall,
            title: songTitle,
            artist: songArtist ?? (attrs["artistName"] as? String),
            album: albumName.isEmpty ? nil : albumName,
            source: .apple
        )
    }

    func appleBearerToken() async -> String? {
        let now = Date()
        if let token = cachedAppleToken, now < appleTokenExpiresAt.addingTimeInterval(-60) {
            return token
        }
        if now < appleTokenRetryAfter {
            return nil
        }
        if let existing = inFlightAppleTokenTask {
            return await existing.value
        }

        let task = Task<String?, Never> {
            defer { self.inFlightAppleTokenTask = nil }
            return await self.fetchAppleBearerTokenUncached()
        }
        inFlightAppleTokenTask = task
        return await task.value
    }

    func fetchAppleBearerTokenUncached() async -> String? {
        let now = Date()
        guard let pageURL = URL(string: Self.appleWebPlayerURL),
              let htmlData = await rawGet(
                url: pageURL,
                headers: ["User-Agent": Self.userAgent],
                maxBytes: Self.maxHtmlResponseBytes
              ),
              let html = String(data: htmlData, encoding: .utf8) else {
            canvasRepoLogger.debug("Apple Music web player HTML fetch failed; backing off")
            appleTokenRetryAfter = now.addingTimeInterval(Self.tokenTransientBackoffSeconds)
            return nil
        }

        let scriptPaths = Self.matches(regex: Self.appleScriptPathRegex, in: html)
        for path in scriptPaths {
            guard let scriptURL = URL(string: "https://music.apple.com\(path)"),
                  let scriptData = await rawGet(
                    url: scriptURL,
                    headers: ["User-Agent": Self.userAgent],
                    maxBytes: Self.maxScriptResponseBytes
                  ),
                  let script = String(data: scriptData, encoding: .utf8) else {
                continue
            }
            let rawTokens = Self.matches(regex: Self.jwtPatternRegex, in: script)
            let validCandidates: [(String, Date)] = rawTokens.compactMap { jwt in
                guard !rejectedAppleTokens.contains(jwt),
                      let exp = Self.jwtExpiry(jwt),
                      exp > now else {
                    return nil
                }
                return (jwt, exp)
            }
            guard !validCandidates.isEmpty else { continue }
            let chosen = validCandidates.first(where: { Self.isAppleWebPlayerToken($0.0) }) ?? validCandidates[0]
            cachedAppleToken = chosen.0
            appleTokenExpiresAt = chosen.1
            canvasRepoLogger.debug("Apple Music web player token acquired (expires \(chosen.1, privacy: .public))")
            return chosen.0
        }

        canvasRepoLogger.debug("No usable Apple Music JWT in \(scriptPaths.count) bundle(s); backing off")
        appleTokenRetryAfter = now.addingTimeInterval(Self.tokenRetryBackoffSeconds)
        return nil
    }

    func appleGet(url: URL, bearer: String) async -> AppleHTTPResult {
        var req = URLRequest(url: url)
        req.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        req.setValue("https://music.apple.com", forHTTPHeaderField: "Origin")
        req.setValue("https://music.apple.com/", forHTTPHeaderField: "Referer")
        req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse else {
                return AppleHTTPResult(data: nil, statusCode: nil)
            }
            if (200..<300).contains(http.statusCode) {
                guard data.count <= Self.maxJsonResponseBytes else {
                    return AppleHTTPResult(data: nil, statusCode: http.statusCode)
                }
                return AppleHTTPResult(data: data, statusCode: http.statusCode)
            }
            if http.statusCode == 401 {
                rejectedAppleTokens.insert(bearer)
                if cachedAppleToken == bearer {
                    cachedAppleToken = nil
                    appleTokenExpiresAt = .distantPast
                }
            }
            return AppleHTTPResult(data: nil, statusCode: http.statusCode)
        } catch {
            return AppleHTTPResult(data: nil, statusCode: nil)
        }
    }

    // MARK: - Provider 2: Tidal Video Cover

    func searchTidal(title: String, artist: String, album: String?) async -> ProviderOutcome {
        let query = (album?.isEmpty == false) ? "\(album!) \(artist) \(title)" : "\(artist) \(title)"
        var comps = URLComponents(string: Self.tidalSearchURL)
        comps?.queryItems = [
            URLQueryItem(name: "query", value: query),
            URLQueryItem(name: "limit", value: "10"),
            URLQueryItem(name: "types", value: "TRACKS"),
            URLQueryItem(name: "countryCode", value: Self.countryCodeUpper),
        ]
        guard let url = comps?.url,
              let data = await rawGet(url: url, headers: [
                "X-Tidal-Token": Self.tidalEmbedToken,
                "User-Agent": Self.userAgent,
              ]),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return ProviderOutcome(artwork: nil, networkSucceeded: false)
        }

        let items = ((root["tracks"] as? [String: Any])?["items"] as? [[String: Any]]) ?? []
        for track in items {
            guard let trackTitle = track["title"] as? String else { continue }
            let artistObjs = (track["artists"] as? [[String: Any]]) ?? []
            let artists = artistObjs.compactMap { $0["name"] as? String }
            guard Self.isTidalMatch(gotTitle: trackTitle, gotArtists: artists, wantTitle: title, wantArtist: artist) else {
                continue
            }
            guard let albumObj = track["album"] as? [String: Any],
                  let videoCover = albumObj["videoCover"] as? String,
                  let videoURL = Self.tidalCoverURL(from: videoCover) else {
                continue
            }
            let candidate = CanvasArtwork(
                url: videoURL,
                title: trackTitle,
                artist: artists.isEmpty ? nil : artists.joined(separator: ", "),
                album: albumObj["title"] as? String,
                source: .tidal
            )
            if candidate.matches(wantTitle: title, wantArtist: artist, wantAlbum: album) {
                return ProviderOutcome(artwork: candidate, networkSucceeded: true)
            }
        }
        return ProviderOutcome(artwork: nil, networkSucceeded: true)
    }

    // MARK: - Provider 3: Community Manifest

    func searchCommunity(title: String, artist: String, album: String?) async -> ProviderOutcome {
        let loaded = await loadCommunityManifest()
        guard loaded.networkSucceeded else {
            return ProviderOutcome(artwork: nil, networkSucceeded: false)
        }
        let wantTitle = Self.normalizeForMatch(title)
        let wantArtist = Self.normalizeForMatch(artist)
        let wantAlbum = album.map(CanvasArtwork.normalizeAlbumForMatch)
        guard !wantTitle.isEmpty, !wantArtist.isEmpty else {
            return ProviderOutcome(artwork: nil, networkSucceeded: true)
        }

        for entry in loaded.entries {
            let song = entry.normalizedSong
            let credited = entry.normalizedArtist
            let listed = entry.normalizedAlbum
            let titleOK = !song.isEmpty && (wantTitle.contains(song) || song.contains(wantTitle))
            let artistOK = !credited.isEmpty && (wantArtist.contains(credited) || credited.contains(wantArtist))
            let albumOK = listed.isEmpty || (wantAlbum?.isEmpty ?? true) || listed == wantAlbum
            if titleOK && artistOK && albumOK {
                let candidate = CanvasArtwork(
                    url: entry.url,
                    title: entry.song,
                    artist: entry.artist,
                    album: entry.album.isEmpty ? nil : entry.album,
                    source: .community
                )
                if candidate.matches(wantTitle: title, wantArtist: artist, wantAlbum: album) {
                    return ProviderOutcome(artwork: candidate, networkSucceeded: true)
                }
            }
        }
        return ProviderOutcome(artwork: nil, networkSucceeded: true)
    }

    func loadCommunityManifest() async -> (entries: [CommunityEntry], networkSucceeded: Bool) {
        if !communityEntries.isEmpty, Date().timeIntervalSince(communityFetchedAt) < Self.communityTTLSeconds {
            return (communityEntries, true)
        }
        if let existing = inFlightCommunityTask {
            return await existing.value
        }

        let task = Task<(entries: [CommunityEntry], networkSucceeded: Bool), Never> {
            defer { self.inFlightCommunityTask = nil }
            guard let url = URL(string: Self.communityManifestURL),
                  let data = await self.rawGet(
                    url: url,
                    headers: ["User-Agent": Self.userAgent],
                    maxBytes: Self.maxJsonResponseBytes
                  ) else {
                return (self.communityEntries, !self.communityEntries.isEmpty)
            }

            let parsed = Self.parseCommunityManifest(data: data)
            if !parsed.isEmpty {
                self.communityEntries = parsed
                self.communityFetchedAt = Date()
            } else if !self.communityEntries.isEmpty {
                self.communityFetchedAt = Date()
            }
            return (self.communityEntries, !parsed.isEmpty || !self.communityEntries.isEmpty)
        }
        inFlightCommunityTask = task
        return await task.value
    }

    internal static func parseCommunityManifest(data: Data) -> [CommunityEntry] {
        guard let root = try? JSONSerialization.jsonObject(with: data) else { return [] }
        let rawList: [[String: Any]]
        if let arr = root as? [[String: Any]] {
            rawList = arr
        } else if let dict = root as? [String: Any],
                  let arr = (dict["items"] as? [[String: Any]])
                    ?? (dict["entries"] as? [[String: Any]])
                    ?? (dict["canvases"] as? [[String: Any]])
                    ?? (dict["data"] as? [[String: Any]]) {
            rawList = arr
        } else {
            return []
        }

        var parsed: [CommunityEntry] = []
        let cappedCount = min(rawList.count, Self.maxCommunityEntries)
        parsed.reserveCapacity(cappedCount)
        for item in rawList.prefix(cappedCount) {
            let song = (item["song"] as? String) ?? (item["title"] as? String) ?? ""
            let artist = (item["artist"] as? String) ?? ""
            let album = (item["album"] as? String) ?? ""
            let rawURL = (item["url"] as? String) ?? (item["canvasUrl"] as? String) ?? (item["videoUrl"] as? String) ?? ""
            guard !song.isEmpty, !artist.isEmpty,
                  let mediaURL = URL(string: rawURL),
                  Self.isSafeCanvasMediaURL(mediaURL) else {
                continue
            }
            parsed.append(CommunityEntry(
                song: song,
                artist: artist,
                album: album,
                normalizedSong: Self.normalizeForMatch(song),
                normalizedArtist: Self.normalizeForMatch(artist),
                normalizedAlbum: CanvasArtwork.normalizeAlbumForMatch(album),
                url: mediaURL
            ))
        }
        return parsed
    }

    nonisolated func rawGet(
        url: URL,
        headers: [String: String],
        maxBytes: Int = CanvasRepository.maxJsonResponseBytes
    ) async -> Data? {
        var req = URLRequest(url: url)
        for (k, v) in headers {
            req.setValue(v, forHTTPHeaderField: k)
        }
        do {
            let (bytes, response) = try await session.bytes(for: req)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode) else {
                return nil
            }
            if http.expectedContentLength > Int64(maxBytes) {
                canvasRepoLogger.debug("Canvas rawGet Content-Length exceeded maxBytes (\(http.expectedContentLength) > \(maxBytes)) for \(url.host ?? "", privacy: .public)")
                return nil
            }
            var data = Data()
            if http.expectedContentLength > 0 && http.expectedContentLength <= Int64(maxBytes) {
                data.reserveCapacity(Int(http.expectedContentLength))
            }
            for try await byte in bytes {
                if data.count >= maxBytes {
                    canvasRepoLogger.debug("Canvas rawGet stream exceeded maxBytes (\(maxBytes)) for \(url.host ?? "", privacy: .public)")
                    return nil
                }
                data.append(byte)
            }
            return data
        } catch {
            return nil
        }
    }
}
