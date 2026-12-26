import CryptoKit
import Foundation
import ReChordCore

extension InnerTubeClient {
    // MARK: - Public Endpoints

    public func browseHome() async throws -> BrowsePage {
        let json = try await postMusic(endpoint: "browse", bodyExtras: ["browseId": "FEmusic_home"])
        return InnerTubeParser.parseBrowsePage(json)
    }

    public func browseContinuation(token: String) async throws -> BrowsePage {
        let json = try await postMusic(
            endpoint: "browse",
            queryItems: [
                URLQueryItem(name: "ctoken", value: token),
                URLQueryItem(name: "continuation", value: token),
                URLQueryItem(name: "type", value: "next"),
            ],
            bodyExtras: ["continuation": token]
        )
        return InnerTubeParser.parseHomeContinuation(json)
    }

    public func browseHistory() async throws -> [Song] {
        guard isSignedIn else { return [] }
        let json = try await postMusic(endpoint: "browse", bodyExtras: ["browseId": "FEmusic_history"])
        return InnerTubeParser.parseHistorySongs(json)
    }

    /// Fetches the active signed-in YouTube Music account profile (name, email/handle, avatar URL).
    public func accountMenu() async throws -> YouTubeAccountInfo? {
        guard isSignedIn else { return nil }
        let json = try await postMusic(endpoint: "account/account_menu", bodyExtras: [:])
        return InnerTubeParser.parseAccount(json)
    }

    // MARK: - Watch Queue / Radio Endpoints (Android Innertube.kt Parity)

    /// Fetches the YouTube Music `RDAMVM` audio-only radio watch queue seeded by `videoId`.
    public func next(videoId: String) async throws -> [String: Any] {
        try await postMusic(
            endpoint: "next",
            bodyExtras: [
                "videoId": videoId,
                "playlistId": "RDAMVM\(videoId)",
                "isAudioOnly": true,
            ]
        )
    }

    /// Fetches a YouTube Music watch queue started from a playlist (radio, mix, or editorial playlist)
    /// with `isAudioOnly: true` so YouTube Music pairs videos with their catalog `ATV` song counterparts.
    public func nextPlaylist(
        playlistId: String,
        videoId: String? = nil,
        params: String? = nil
    ) async throws -> [String: Any] {
        var extras: [String: Any] = [
            "playlistId": playlistId,
            "isAudioOnly": true,
        ]
        if let videoId, !videoId.isEmpty {
            extras["videoId"] = videoId
        }
        if let params, !params.isEmpty {
            extras["params"] = params
        }
        return try await postMusic(endpoint: "next", bodyExtras: extras)
    }

    /// Fetches the next continuation page of a watch queue.
    public func nextQueuePage(continuation token: String) async throws -> [String: Any] {
        try await postMusic(
            endpoint: "next",
            queryItems: [
                URLQueryItem(name: "ctoken", value: token),
                URLQueryItem(name: "continuation", value: token),
                URLQueryItem(name: "type", value: "next"),
            ],
            bodyExtras: ["continuation": token]
        )
    }

    /// High-level helper returning the parsed music-first `RDAMVM` watch queue page for a seed track.
    public func watchRadioQueue(
        seedVideoId: String,
        continuation: String? = nil,
        preferAudio: Bool = true
    ) async throws -> WatchQueuePage {
        let json: [String: Any]
        if let continuation, !continuation.isEmpty {
            json = try await nextQueuePage(continuation: continuation)
        } else {
            json = try await nextPlaylist(playlistId: "RDAMVM\(seedVideoId)", videoId: seedVideoId)
        }
        return InnerTubeParser.parseWatchQueue(json, preferAudio: preferAudio, preferVideo: !preferAudio)
    }

    /// High-level helper returning a playlist's tracks resolved through `next` as catalog audio (`ATV`) where paired.
    public func watchPlaylistAsAudio(
        playlistId: String,
        videoId: String? = nil,
        params: String? = nil
    ) async throws -> WatchQueuePage {
        let json = try await nextPlaylist(playlistId: playlistId, videoId: videoId, params: params)
        return InnerTubeParser.parseWatchQueue(json, preferAudio: true, preferVideo: false)
    }

    /// Lists Personal + Brand YouTube channels available under the current Google cookie via InnerTube.
    public func accountsList() async throws -> [YouTubeAccountChannel] {
        guard isSignedIn else { return [] }
        let json = try await postMusic(endpoint: "account/accounts_list", bodyExtras: [:])
        return InnerTubeParser.parseAccountChannels(json)
    }

    /// Fallback channel switcher endpoint (`www.youtube.com/getAccountSwitcherEndpoint`) returning XSSI-prefixed JSON.
    public func accountSwitcher() async throws -> [YouTubeAccountChannel] {
        guard isSignedIn, let cookie, !cookie.isEmpty else { return [] }
        await ensureSessionScope()
        guard let url = URL(string: "\(PlayerClientProfile.youtubeOrigin)/getAccountSwitcherEndpoint") else {
            throw InnerTubeError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(PlayerClientProfile.webUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(effectiveAcceptLanguageHeader(), forHTTPHeaderField: "Accept-Language")
        request.setValue(PlayerClientProfile.youtubeOrigin, forHTTPHeaderField: "X-Origin")
        request.setValue("\(PlayerClientProfile.youtubeOrigin)/", forHTTPHeaderField: "Referer")
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        request.setValue(authUser, forHTTPHeaderField: "X-Goog-AuthUser")
        if let sapisid = Self.extractSAPISID(fromCookie: cookie) {
            request.setValue(
                Self.sapisidHash(sapisid: sapisid, origin: PlayerClientProfile.youtubeOrigin),
                forHTTPHeaderField: "Authorization"
            )
        }

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw InnerTubeError.httpStatus(http.statusCode)
        }
        let cleanedData = Self.stripXSSIPrefix(data)
        guard let json = try JSONSerialization.jsonObject(with: cleanedData) as? [String: Any] else {
            throw InnerTubeError.invalidJSON
        }
        return InnerTubeParser.parseAccountChannels(json)
    }

    /// Strips Google's XSSI protection prefix (`)]}'` + optional newline/whitespace) before JSON decoding.
    public static func stripXSSIPrefix(_ data: Data) -> Data {
        guard let raw = String(data: data, encoding: .utf8) else { return data }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix(")]}'") else { return data }
        let stripped = String(trimmed.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines)
        return Data(stripped.utf8)
    }

    public func browseExplore() async throws -> BrowsePage {
        let json = try await postMusic(endpoint: "browse", bodyExtras: ["browseId": "FEmusic_explore"])
        return InnerTubeParser.parseBrowsePage(json)
    }

    public func browseMoodAndGenres() async throws -> [MoodGenreSection] {
        let json = try await postMusic(endpoint: "browse", bodyExtras: ["browseId": "FEmusic_moods_and_genres"])
        return InnerTubeParser.parseMoodAndGenres(json)
    }

    public func browseMoodCategory(params: String) async throws -> BrowsePage {
        try await browse(browseId: TopPickMood.categoryBrowseId, params: params)
    }

    /// Fetches and parses a YouTube Music artist page (`UC...` / `MPLA...`) with Top Songs (non-video),
    /// ordered carousels (`Albums`, `Singles & EPs`, `Videos`, `Live performances`, `Featured on`,
    /// `Playlists by <artist>`, `Fans might also like`), subscriber count, monthly listeners, and bio.
    public func browseArtistPage(browseId: String) async throws -> BrowsePage {
        let json = try await postMusic(endpoint: "browse", bodyExtras: ["browseId": browseId])
        return InnerTubeParser.parseArtistPage(json, browseId: browseId)
    }

    /// Subscribes or unsubscribes the signed-in account to/from an artist channel (`UC...`).
    public func setSubscribed(channelId: String, subscribed: Bool) async throws {
        guard isSignedIn else { throw InnerTubeError.sessionExpired }
        let cleanId = channelId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty else { return }
        let endpoint = subscribed ? "subscription/subscribe" : "subscription/unsubscribe"
        let json = try await postMusic(endpoint: endpoint, bodyExtras: ["channelIds": [cleanId]])
        if let errorObj = json["error"] as? [String: Any] {
            let message = (errorObj["message"] as? String)
                ?? (errorObj["status"] as? String)
                ?? "Subscription update failed"
            throw InnerTubeError.unplayable(message)
        }
    }

    public func browseLibrary() async throws -> BrowsePage {
        let json = try await postMusic(endpoint: "browse", bodyExtras: ["browseId": "FEmusic_library_landing"])
        return InnerTubeParser.parseBrowsePage(json)
    }

    /// Mirrors Android `YtMusicRepository.library()` — fetches YouTube Music's library feeds in parallel
    /// with full continuation pagination (`VLLM` Liked Music, `FEmusic_liked_videos` Songs,
    /// Playlists, Albums, Artists, Subscriptions, Podcasts), propagating auth/network failures instead of returning empty.
    public func browseLibraryFeeds() async throws -> LibraryFeedSyncResult {
        guard isSignedIn else { return LibraryFeedSyncResult() }
        // Resolve session scope once upfront before fanning out parallel library requests.
        await ensureSessionScope()

        let collectionFeeds: [(id: String, title: String, layout: BrowseShelfLayout)] = [
            ("FEmusic_liked_playlists", "Playlists", .carousel),
            ("FEmusic_liked_albums", "Albums", .carousel),
            ("FEmusic_library_corpus_track_artists", "Artists", .carousel),
            ("FEmusic_library_corpus_artists", "Subscriptions", .carousel),
            ("FEmusic_library_non_music_audio_list", "Podcasts", .carousel),
        ]

        async let likedResultTask: Result<(songs: [Song], continuation: String?), Error> = {
            do {
                return .success(try await self.browsePlaylistSongsPaged(browseId: "VLLM", maxPages: 3))
            } catch {
                return .failure(error)
            }
        }()

        async let librarySongsResultTask: Result<[Song], Error> = {
            do {
                let items = try await self.browseLibraryItemsPaged(browseId: "FEmusic_liked_videos", maxPages: 5)
                let songs: [Song] = items.compactMap { item in
                    if case .song(let song) = item, !song.isVideo { return song }
                    return nil
                }
                return .success(songs)
            } catch {
                return .failure(error)
            }
        }()

        let collectionOutcomes: [(Int, Result<BrowseShelf?, Error>)] = await withTaskGroup(
            of: (Int, Result<BrowseShelf?, Error>).self
        ) { group in
            for (idx, feed) in collectionFeeds.enumerated() {
                group.addTask {
                    do {
                        let items = try await self.browseLibraryItemsPaged(browseId: feed.id, maxPages: 10)
                        guard !items.isEmpty else { return (idx, .success(nil)) }
                        let rawShelf = BrowseShelf(
                            id: feed.id,
                            title: feed.title,
                            items: items,
                            layout: feed.layout,
                            moreBrowseId: feed.id
                        )
                        return (idx, .success(rawShelf.isolatingVideos()))
                    } catch {
                        return (idx, .failure(error))
                    }
                }
            }
            var out: [(Int, Result<BrowseShelf?, Error>)] = []
            for await outcome in group {
                out.append(outcome)
            }
            return out.sorted { $0.0 < $1.0 }
        }

        let likedOutcome = await likedResultTask
        let librarySongsOutcome = await librarySongsResultTask

        var successCount = 0
        var sessionExpiredError: Error?
        var firstError: Error?

        func recordError(_ error: Error) {
            if let ytError = error as? InnerTubeError, ytError == .sessionExpired {
                sessionExpiredError = ytError
            }
            if firstError == nil {
                firstError = error
            }
        }

        var likedSongs: [Song] = []
        var likedContinuation: String?
        switch likedOutcome {
        case .success(let liked):
            successCount += 1
            likedSongs = liked.songs.filter { !$0.isVideo }
            likedContinuation = liked.continuation
        case .failure(let error):
            recordError(error)
        }

        var librarySongs: [Song] = []
        switch librarySongsOutcome {
        case .success(let songs):
            successCount += 1
            let likedIds = Set(likedSongs.map(\.videoId))
            librarySongs = songs.filter { !likedIds.contains($0.videoId) }
            if librarySongs.isEmpty {
                librarySongs = songs
            }
        case .failure(let error):
            recordError(error)
        }

        var orderedShelves: [BrowseShelf] = []
        for (_, outcome) in collectionOutcomes {
            switch outcome {
            case .success(let shelf):
                successCount += 1
                if let shelf {
                    orderedShelves.append(shelf)
                }
            case .failure(let error):
                recordError(error)
            }
        }

        if successCount == 0 {
            if let sessionExpiredError {
                throw sessionExpiredError
            }
            if let firstError {
                throw firstError
            }
        }

        // Ensure a Liked Music collection tile leads Playlists when signed in (matching Android)
        // and replace generic "Auto playlist" subtitles with the live Liked Music track count.
        if !likedSongs.isEmpty {
            let countLabel = PlaylistTrackCountParser.formatShelfTrackCount(
                count: likedSongs.count,
                hasMore: likedContinuation != nil
            )
            let likedCollection = BrowseCollection(
                browseId: "VLLM",
                title: "Liked Music",
                subtitle: countLabel,
                thumbnailURL: likedSongs.first?.thumbnailURL,
                kind: .playlist
            )
            if let playlistIdx = orderedShelves.firstIndex(where: { $0.id == "FEmusic_liked_playlists" }) {
                var items = orderedShelves[playlistIdx].items
                let existingLikedIdx = items.firstIndex { item in
                    if case .collection(let col) = item {
                        return col.browseId == "VLLM"
                            || col.browseId == "VL_LM"
                            || col.title.caseInsensitiveCompare("Liked Music") == .orderedSame
                    }
                    return false
                }
                if let existingLikedIdx, case .collection(let existingCol) = items[existingLikedIdx] {
                    let updatedCol = BrowseCollection(
                        browseId: existingCol.browseId,
                        title: existingCol.title,
                        subtitle: countLabel,
                        thumbnailURL: existingCol.thumbnailURL ?? likedSongs.first?.thumbnailURL,
                        kind: .playlist
                    )
                    items[existingLikedIdx] = .collection(updatedCol)
                } else {
                    items.insert(.collection(likedCollection), at: 0)
                }
                let old = orderedShelves[playlistIdx]
                orderedShelves[playlistIdx] = BrowseShelf(
                    id: old.id,
                    title: old.title,
                    items: items,
                    layout: old.layout,
                    moreBrowseId: old.moreBrowseId,
                    moreParams: old.moreParams
                )
            } else {
                orderedShelves.insert(
                    BrowseShelf(
                        id: "FEmusic_liked_playlists",
                        title: "Playlists",
                        items: [.collection(likedCollection)],
                        layout: .carousel,
                        moreBrowseId: "FEmusic_liked_playlists"
                    ),
                    at: 0
                )
            }
        }

        return LibraryFeedSyncResult(
            shelves: orderedShelves,
            likedSongs: likedSongs,
            librarySongs: librarySongs,
            likedContinuationToken: likedContinuation
        )
    }

    /// Paginates a single YouTube Music Library feed (`FEmusic_liked_*`, `FEmusic_library_*`) up to `maxPages`.
    func browseLibraryItemsPaged(browseId: String, maxPages: Int = 10) async throws -> [BrowseItem] {
        let firstJson = try await postMusic(endpoint: "browse", bodyExtras: ["browseId": browseId])
        var page = InnerTubeParser.parseLibraryItemPage(firstJson)
        var allItems: [BrowseItem] = []
        var seen = Set<String>()
        for item in page.items where seen.insert(item.id).inserted {
            allItems.append(item)
        }

        var pagesFetched = 1
        while pagesFetched < maxPages, let token = page.continuationToken, !token.isEmpty {
            let nextJson = try await postBrowseContinuation(token: token)
            let nextPage = InnerTubeParser.parseLibraryItemPage(nextJson)
            var addedAny = false
            for item in nextPage.items where seen.insert(item.id).inserted {
                allItems.append(item)
                addedAny = true
            }
            pagesFetched += 1
            if !addedAny || nextPage.continuationToken == token {
                break
            }
            page = nextPage
        }
        return allItems
    }

    /// Paginates a playlist shelf (`VLLM` Liked Music) strictly without `"Suggestions"` items.
    func browsePlaylistSongsPaged(browseId: String, maxPages: Int = 3) async throws -> (songs: [Song], continuation: String?) {
        let firstJson = try await postMusic(endpoint: "browse", bodyExtras: ["browseId": browseId])
        let page = InnerTubeParser.parsePlaylistShelf(firstJson)
        var allSongs: [Song] = []
        var seenIds = Set<String>()
        for song in page.songs where seenIds.insert(song.videoId).inserted {
            allSongs.append(song)
        }

        var pagesFetched = 1
        var nextToken = page.continuationToken
        while pagesFetched < maxPages, let token = nextToken, !token.isEmpty {
            let nextJson = try await postBrowseContinuation(token: token)
            let nextPage = InnerTubeParser.parsePlaylistShelf(nextJson)
            var addedAny = false
            for song in nextPage.songs where seenIds.insert(song.videoId).inserted {
                allSongs.append(song)
                addedAny = true
            }
            pagesFetched += 1
            if !addedAny || nextPage.continuationToken == token {
                nextToken = nil
                break
            }
            nextToken = nextPage.continuationToken
        }
        return (allSongs, nextToken)
    }

    /// Loads one continuation page for a playlist shelf (`VLLM` or playlist detail).
    public func browsePlaylistContinuation(token: String) async throws -> PlaylistShelfPage {
        let json = try await postBrowseContinuation(token: token)
        return InnerTubeParser.parsePlaylistShelf(json)
    }

    func postBrowseContinuation(token: String) async throws -> [String: Any] {
        try await postMusic(
            endpoint: "browse",
            queryItems: [
                URLQueryItem(name: "ctoken", value: token),
                URLQueryItem(name: "continuation", value: token),
                URLQueryItem(name: "type", value: "next"),
            ],
            bodyExtras: ["continuation": token]
        )
    }

    /// Creates a new private/unlisted/public YouTube Music playlist, optionally seeded with initial `videoIds`,
    /// and returns its canonical `playlistId` (without any leading `VL` prefix).
    public func createPlaylist(
        title: String,
        description: String = "",
        privacyStatus: String = "PRIVATE",
        videoIds: [String] = []
    ) async throws -> String? {
        guard isSignedIn else { throw InnerTubeError.sessionExpired }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var extras: [String: Any] = [
            "title": trimmed,
            "description": description,
            "privacyStatus": privacyStatus,
        ]
        let cleanIds = videoIds
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !cleanIds.isEmpty {
            extras["videoIds"] = cleanIds
        }
        let json = try await postMusic(
            endpoint: "playlist/create",
            bodyExtras: extras
        )
        if let errorObj = json["error"] as? [String: Any] {
            let status = (errorObj["status"] as? String)
                ?? (errorObj["message"] as? String)
                ?? "Playlist creation failed"
            throw InnerTubeError.unplayable(status)
        }
        if let rawId = (json["playlistId"] as? String) ?? Self.findNestedString(in: json, key: "playlistId") {
            let canonical = Self.canonicalPlaylistId(rawId)
            return canonical.isEmpty ? nil : canonical
        }
        return nil
    }

    /// Recursively searches a JSON object/array for the first non-empty string value matching `key`.
    static func findNestedString(in value: Any, key: String) -> String? {
        if let dict = value as? [String: Any] {
            if let direct = dict[key] as? String, !direct.isEmpty {
                return direct
            }
            for child in dict.values {
                if let found = findNestedString(in: child, key: key) {
                    return found
                }
            }
        } else if let array = value as? [Any] {
            for item in array {
                if let found = findNestedString(in: item, key: key) {
                    return found
                }
            }
        }
        return nil
    }

    /// Normalizes a YouTube Music playlist ID by stripping any leading `VL` browse prefix.
    public static func canonicalPlaylistId(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("VL"), trimmed.count > 2 {
            return String(trimmed.dropFirst(2))
        }
        return trimmed
    }

    /// Executes one or more YouTube Music `browse/edit_playlist` actions.
    @discardableResult
    public func editPlaylist(playlistId: String, actions: [[String: Any]]) async throws -> [String: Any] {
        guard isSignedIn else { throw InnerTubeError.sessionExpired }
        let cleanId = Self.canonicalPlaylistId(playlistId)
        guard !cleanId.isEmpty, !actions.isEmpty else { return [:] }
        return try await postMusic(
            endpoint: "browse/edit_playlist",
            bodyExtras: [
                "playlistId": cleanId,
                "actions": actions,
            ]
        )
    }

    /// Validates a `browse/edit_playlist` JSON response, throwing a typed error when YouTube Music
    /// returns `STATUS_FAILED` or `error.status == "PERMISSION_DENIED"` / `code == 403`.
    func validateEditPlaylistResponse(_ json: [String: Any], isCoverUpdate: Bool = false) throws {
        if let errorObj = json["error"] as? [String: Any] {
            let status = (errorObj["status"] as? String)?.uppercased() ?? ""
            let code = errorObj["code"] as? Int
            let message = (errorObj["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            if status == "PERMISSION_DENIED" || code == 403 {
                throw isCoverUpdate ? InnerTubeError.playlistCoverRefused : InnerTubeError.httpStatus(403)
            }
            if status == "UNAUTHENTICATED" || code == 401 {
                throw InnerTubeError.sessionExpired
            }
            if let message, !message.isEmpty {
                throw InnerTubeError.unplayable(message)
            }
            throw InnerTubeError.unplayable(status.isEmpty ? "Playlist update failed." : status)
        }
        if let status = (json["status"] as? String)?.uppercased(), status == "STATUS_FAILED" {
            if isCoverUpdate {
                throw InnerTubeError.playlistCoverRefused
            }
            let detail = Self.findNestedString(in: json, key: "message")
                ?? Self.findNestedString(in: json, key: "text")
                ?? "YouTube Music couldn't update this playlist."
            throw InnerTubeError.unplayable(detail)
        }
    }

    /// Adds one or more YouTube video IDs to a user playlist (`ACTION_ADD_VIDEO`).
    public func addSongsToPlaylist(playlistId: String, videoIds: [String]) async throws {
        let cleanIds = videoIds.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !cleanIds.isEmpty else { return }
        let actions: [[String: Any]] = cleanIds.map { vid in
            [
                "action": "ACTION_ADD_VIDEO",
                "addedVideoId": vid,
                "dedupeOption": "DEDUPE_OPTION_SKIP",
            ]
        }
        let response = try await editPlaylist(playlistId: playlistId, actions: actions)
        try validateEditPlaylistResponse(response)
    }

    /// Removes a track from a user playlist (`ACTION_REMOVE_VIDEO`).
    public func removeSongFromPlaylist(playlistId: String, videoId: String, setVideoId: String?) async throws {
        var action: [String: Any] = [
            "action": "ACTION_REMOVE_VIDEO",
            "removedVideoId": videoId,
        ]
        if let setVideoId, !setVideoId.isEmpty {
            action["setVideoId"] = setVideoId
        }
        let response = try await editPlaylist(playlistId: playlistId, actions: [action])
        try validateEditPlaylistResponse(response)
    }

    /// Reorders a track inside a user-owned playlist (`ACTION_MOVE_VIDEO_BEFORE`).
    /// Pass `movedBeforeSetVideoId == nil` to move the track to the end of the playlist.
    public func reorderPlaylistSong(
        playlistId: String,
        setVideoId: String,
        movedBeforeSetVideoId: String?
    ) async throws {
        let cleanSetId = setVideoId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanSetId.isEmpty else { return }
        var action: [String: Any] = [
            "action": "ACTION_MOVE_VIDEO_BEFORE",
            "setVideoId": cleanSetId,
        ]
        if let beforeId = movedBeforeSetVideoId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !beforeId.isEmpty {
            action["movedBeforeSetVideoId"] = beforeId
        }
        let response = try await editPlaylist(playlistId: playlistId, actions: [action])
        try validateEditPlaylistResponse(response)
    }

    /// Renames a user playlist and optionally updates its description.
    public func renamePlaylist(playlistId: String, title: String, description: String? = nil) async throws {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return }
        var actions: [[String: Any]] = [
            ["action": "ACTION_SET_PLAYLIST_NAME", "playlistName": trimmedTitle],
        ]
        if let description {
            actions.append(["action": "ACTION_SET_PLAYLIST_DESCRIPTION", "playlistDescription": description])
        }
        let response = try await editPlaylist(playlistId: playlistId, actions: actions)
        try validateEditPlaylistResponse(response)
    }

    /// Deletes a user-owned YouTube Music playlist.
    public func deletePlaylist(playlistId: String) async throws {
        guard isSignedIn else { throw InnerTubeError.sessionExpired }
        let cleanId = Self.canonicalPlaylistId(playlistId)
        guard !cleanId.isEmpty else { return }
        _ = try await postMusic(
            endpoint: "playlist/delete",
            bodyExtras: ["playlistId": cleanId]
        )
    }
}
