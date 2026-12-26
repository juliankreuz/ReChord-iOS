import Foundation
import Observation
import ReChordCore

extension OnlineMusicStore {
    // MARK: - Unified Multi-Source Search

    public enum SearchScope: String, CaseIterable, Identifiable, Sendable {
        case youtube = "YouTube Music"
        case jiosaavn = "JioSaavn"
        case addons = "Add-ons"
        case local = "Local"

        public var id: String { rawValue }
    }

    public func search(query: String, scope: SearchScope) async -> [Song] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        switch scope {
        case .youtube:
            // Prefer YouTube Music's Songs filter so artist-name and artist+track searches return clean playable songs.
            var songs: [Song] = []
            if let songsPage = try? await innerTube.search(
                query: trimmed,
                params: InnerTubeClient.songsSearchParams
            ) {
                songs = Self.extractUniqueSongs(from: songsPage)
            }
            // Fall back to unfiltered search (Top Result + itemSectionRenderer rows) if the Songs filter returned empty.
            if songs.isEmpty, let allPage = try? await innerTube.search(query: trimmed) {
                songs = Self.extractUniqueSongs(from: allPage)
            }
            return filterSongsIfNeeded(songs)
        case .jiosaavn:
            return filterSongsIfNeeded(await jioSaavn.searchSongs(query: trimmed, limit: 20))
        case .addons:
            var sourceLists: [[Song]] = []
            if qobuzEnabled && qobuz.isSignedIn && qobuz.canStream,
               let qobuzTracks = try? await qobuz.searchSongs(query: trimmed, limit: 20),
               !qobuzTracks.isEmpty {
                sourceLists.append(qobuzTracks)
            }
            for config in addons where config.enabled {
                let client = clientFor(config)
                if let tracks = try? await client.search(query: trimmed, configId: config.id), !tracks.isEmpty {
                    sourceLists.append(tracks)
                }
            }
            return filterSongsIfNeeded(Self.interleaveSearchLists(sourceLists))
        case .local:
            return []
        }
    }

    public func searchSuggestions(for query: String) async -> [String] {
        await innerTube.searchSuggestions(query: query)
    }

    public func searchTypeahead(for query: String) async -> SearchTypeaheadResult {
        let raw = await innerTube.searchTypeahead(query: query)
        guard hideExplicitContent else { return raw }
        let filteredItems = raw.items.filter { item in
            if case .song(let song) = item { return !song.isExplicit }
            return true
        }
        return SearchTypeaheadResult(queries: raw.queries, items: filteredItems)
    }

    public func searchRich(query: String, filter: InnerTubeSearchFilter = .all) async -> OnlineSearchResults {
        (try? await searchRichChecked(query: query, filter: filter)) ?? OnlineSearchResults()
    }

    public func searchRichContinuation(token: String, includeVideos: Bool = false) async throws -> OnlineSearchResults {
        let results = try await innerTube.searchRichContinuation(token: token, includeVideos: includeVideos)
        return filterSearchResultsIfNeeded(results)
    }

    /// Checked non-YouTube search that throws if every enabled add-on fails, rather than silently returning empty.
    public func searchScopeChecked(query: String, scope: SearchScope) async throws -> [Song] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        switch scope {
        case .jiosaavn:
            return filterSongsIfNeeded(await jioSaavn.searchSongs(query: trimmed, limit: 20))
        case .addons:
            let enabled = addons.filter(\.enabled)
            let qobuzActive = qobuzEnabled && qobuz.isSignedIn && qobuz.canStream
            guard qobuzActive || !enabled.isEmpty else { return [] }
            var sourceLists: [[Song]] = []
            var firstError: Error?
            var succeededAny = false
            if qobuzActive {
                do {
                    let qobuzTracks = try await qobuz.searchSongs(query: trimmed, limit: 20)
                    succeededAny = true
                    if !qobuzTracks.isEmpty {
                        sourceLists.append(qobuzTracks)
                    }
                } catch {
                    if error is CancellationError { throw error }
                    if firstError == nil { firstError = error }
                }
            }
            for config in enabled {
                let client = clientFor(config)
                do {
                    let tracks = try await client.search(query: trimmed, configId: config.id)
                    succeededAny = true
                    if !tracks.isEmpty {
                        sourceLists.append(tracks)
                    }
                } catch {
                    if error is CancellationError { throw error }
                    if firstError == nil { firstError = error }
                }
            }
            if !succeededAny, let firstError {
                throw firstError
            }
            return filterSongsIfNeeded(Self.interleaveSearchLists(sourceLists))
        case .youtube, .local:
            return await search(query: trimmed, scope: scope)
        }
    }

    /// Like `searchRich`, but a network/server failure is thrown instead of looking like "no results".
    /// One automatic retry covers cold-start timeouts; cancellation is never retried.
    public func searchRichChecked(query: String, filter: InnerTubeSearchFilter = .all) async throws -> OnlineSearchResults {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return OnlineSearchResults() }
        do {
            return filterSearchResultsIfNeeded(try await innerTube.searchRich(query: trimmed, filter: filter))
        } catch {
            if Self.isRetryableSearchError(error) {
                try await Task.sleep(for: .milliseconds(600))
                return filterSearchResultsIfNeeded(try await innerTube.searchRich(query: trimmed, filter: filter))
            }
            throw error
        }
    }

    nonisolated static func isRetryableSearchError(_ error: Error) -> Bool {
        if error is CancellationError { return false }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .cancelled, .notConnectedToInternet, .internationalRoamingOff, .dataNotAllowed, .badURL, .unsupportedURL:
                return false
            default:
                return true
            }
        }
        if let tube = error as? InnerTubeError {
            switch tube {
            case .httpStatus(let code): return code >= 500 || code == 429
            case .invalidJSON: return true
            case .invalidURL, .sessionExpired, .playlistCoverRefused, .unplayable: return false
            }
        }
        return false
    }

    /// Round-robin interleaves results from Qobuz and enabled add-ons while deduplicating by `videoId`
    /// (matches Android `SearchViewModelDelegate` multi-source interleaving).
    nonisolated static func interleaveSearchLists(_ lists: [[Song]]) -> [Song] {
        guard !lists.isEmpty else { return [] }
        let maxCount = lists.map(\.count).max() ?? 0
        var seenIds: Set<String> = []
        var merged: [Song] = []
        for idx in 0..<maxCount {
            for list in lists where idx < list.count {
                let song = list[idx]
                if seenIds.insert(song.videoId).inserted {
                    merged.append(song)
                }
            }
        }
        return merged
    }

    static func extractUniqueSongs(from page: BrowsePage) -> [Song] {
        var seenVideoIds: Set<String> = []
        var songs: [Song] = []
        for shelf in page.shelves where !shelf.isVideoShelf {
            for item in shelf.items {
                if case .song(let song) = item,
                   !song.isVideo,
                   seenVideoIds.insert(song.videoId).inserted {
                    songs.append(song)
                }
            }
        }
        return songs
    }

    // MARK: - Unified Stream Resolution for Playback & Downloads

    /// Maps ReChord's streaming quality & Atmos toggles into Open Add-on quality tier identifiers.
    nonisolated public static func addonQualityTier(
        for quality: StreamingAudioQuality,
        dolbyAtmos: Bool = false
    ) -> String {
        if dolbyAtmos { return "ATMOS" }
        switch quality {
        case .lossless: return "HI_RES_LOSSLESS"
        case .high: return "HIGH"
        case .medium: return "HIGH"
        case .low: return "LOW"
        }
    }

    public func resolvePlayableStream(
        for song: Song,
        directSourceStream: Bool = true,
        qualityTier: String = "LOSSLESS",
        inParty: Bool = false,
        preferAudioOnly: Bool = true,
        ignoreExistingDownload: Bool = false,
        isSpeculativePreload: Bool = false
    ) async throws -> ResolvedStream {
        // 1. Offline downloaded copy always wins for playback (zero network, CoreAudio AVAudioEngine path),
        //    unless explicitly bypassed by re-download resolution.
        if !ignoreExistingDownload,
           let downloaded = downloads.localSong(for: song.videoId),
           let localURL = downloaded.localURL {
            let ext = localURL.pathExtension.lowercased()
            let inferredMimeType: String = {
                switch ext {
                case "webm": return "audio/webm"
                case "flac": return "audio/flac"
                case "mp3": return "audio/mpeg"
                case "wav": return "audio/wav"
                case "m4a", "mp4": return "audio/mp4"
                default: return ""
                }
            }()
            let inferredCodec: String = {
                if let existing = downloaded.codecName, !existing.isEmpty { return existing }
                switch ext {
                case "webm": return "OPUS"
                case "flac": return "FLAC"
                case "mp3": return "MP3"
                case "wav": return "WAV"
                default: return "M4A"
                }
            }()
            return ResolvedStream(
                url: localURL,
                mimeType: inferredMimeType,
                codecName: inferredCodec,
                bitrateKbps: downloaded.bitrateKbps ?? 320,
                sampleRateHz: downloaded.sampleRateHz,
                bitDepth: downloaded.bitDepth,
                sourceKind: .download,
                sourceName: "Downloads"
            )
        }

        // Defense-in-depth: never resolve or stream online sources while App Mode is Local Only.
        if isLocalOnlyMode {
            throw InnerTubeError.unplayable("Online streaming is disabled in Local Only mode.")
        }

        // 2. Dispatch by source kind
        switch song.sourceKind {
        case .jiosaavn:
            if let stream = await jioSaavn.resolveStream(saavnSongId: song.videoId) {
                return stream
            }
            throw InnerTubeError.unplayable("JioSaavn did not return a playable stream for \(song.title).")

        case .qobuz:
            let preferLossless = qualityTier != "LOW"
            if let direct = await qobuz.resolveTrackById(
                song.videoId,
                requestedTier: preferLossless ? qobuz.preferredQuality : .mp3_320
            ) {
                return direct
            }
            throw InnerTubeError.unplayable("Qobuz did not return a playable stream for \(song.title).")

        case .addon:
            if isSpeculativePreload {
                throw InnerTubeError.unplayable("Speculative preload skipped for custom add-ons.")
            }
            let parts = song.videoId.split(separator: ":", maxSplits: 2)
            if parts.count == 3, let config = addons.first(where: { $0.id == String(parts[1]) }) {
                return try await clientFor(config).resolveStream(
                    trackId: String(parts[2]),
                    tier: config.preferredQuality ?? qualityTier,
                    addonName: config.name
                )
            }
            throw AddonError.invalidBaseURL

        case .webdav, .jellyfin, .smb, .local, .download:
            throw InnerTubeError.unplayable("Track source '\(song.sourceKind.rawValue)' is resolved directly outside YouTube Music.")

        default:
            // User-selected music video (when Prefer Music-Only is OFF) or video-origin upload stays on its
            // exact video upload instead of being automatically swapped to an audio-only add-on (Android #134 parity).
            let keepAsMusicVideo = song.isVideo && !preferAudioOnly
            // Direct Source Stream: prioritize Qobuz (when signed in & enabled), then enabled add-ons,
            // ahead of YouTube Music Opus whenever playing an audio track outside a Listen Together party.
            // Speculative next-track preloads preserve Qobuz look-ahead but skip custom HTTP add-ons so
            // rate-limited community add-on servers are never hammered by background prefetch bursts.
            if directSourceStream && !inParty && !keepAsMusicVideo && !song.isVideoOrigin {
                if qobuzEnabled && qobuz.isSignedIn && qobuz.canStream {
                    let preferLossless = qualityTier != "LOW"
                    if let qobuzStream = await qobuz.resolveDirectStream(
                        for: song,
                        qobuzEnabled: qobuzEnabled,
                        preferLossless: preferLossless
                    ) {
                        return qobuzStream
                    }
                }
                if !isSpeculativePreload {
                    let activeAddons = addons.filter(\.enabled)
                    if !activeAddons.isEmpty {
                        if let direct = await resolveFromEnabledAddons(
                            for: song,
                            addons: activeAddons,
                            qualityTier: qualityTier,
                            timeoutSeconds: 18
                        ) {
                            return direct
                        }
                    }
                }
            }
            return try await resolveYouTubeFallback(
                for: song,
                includeVideo: keepAsMusicVideo,
                preferAudioOnly: preferAudioOnly,
                preferOpus: true
            )
        }
    }

    /// YouTube Music stream resolution matching Android StreamResolver & MusicOnlyPlayback parity:
    /// - Always prefers Opus (`itag 251` WebM/Opus or `itag 774` MP4/Opus) ahead of AAC.
    /// - Audio tracks (`!song.isVideo`) resolve audio-only Opus without fetching video renditions.
    /// - Music videos (`song.isVideo`) stay as their selected video ONLY when `preferAudioOnly == false`
    ///   (user explicitly picked a music video on a playlist or in a video-seeded queue). When
    ///   `preferAudioOnly == true`, swaps to the paired `MUSIC_VIDEO_TYPE_ATV` catalog audio track first.
    public func resolveYouTubeFallback(
        for song: Song,
        includeVideo: Bool = false,
        preferAudioOnly: Bool = true,
        preferOpus: Bool = true,
        maxKbps: Int = Int.max,
        bypassCache: Bool = false
    ) async throws -> ResolvedStream {
        if isLocalOnlyMode {
            throw InnerTubeError.unplayable("Online streaming is disabled in Local Only mode.")
        }
        var targetVideoId = song.videoId
        let shouldSwapToCatalogAudio = song.isVideo && preferAudioOnly && !includeVideo
        if shouldSwapToCatalogAudio,
           let page = try? await innerTube.watchRadioQueue(seedVideoId: song.videoId, preferAudio: true),
           let pairedAudio = page.songs.first,
           !pairedAudio.isVideo,
           pairedAudio.videoId != song.videoId,
           QueueBuilder.isSameRecording(song, pairedAudio) {
            targetVideoId = pairedAudio.videoId
        }
        if bypassCache {
            await streamResolver.invalidate(videoId: targetVideoId)
        }
        let base = try await streamResolver.resolve(
            videoId: targetVideoId,
            maxKbps: maxKbps,
            includeVideo: includeVideo,
            preferOpus: preferOpus
        )
        return ResolvedStream(
            url: base.url,
            headers: base.headers,
            mimeType: base.mimeType,
            codecName: base.codecName,
            bitrateKbps: base.bitrateKbps,
            sampleRateHz: base.sampleRateHz,
            bitDepth: base.bitDepth,
            contentLength: base.contentLength,
            expiresAt: base.expiresAt,
            sourceKind: .youtube,
            sourceName: "YouTube Music",
            videoURL: base.videoURL,
            videoHeaders: base.videoHeaders,
            resolvedAuthor: base.resolvedAuthor,
            resolvedTitle: base.resolvedTitle,
            resolvedArtworkURL: base.resolvedArtworkURL
        )
    }

    /// Last-resort MP4/AAC YouTube fallback if a progressive WebM/Opus stream fails to decode on a track.
    public func resolveYouTubeMP4Fallback(
        for song: Song,
        includeVideo: Bool = false,
        preferAudioOnly: Bool = true,
        bypassCache: Bool = false
    ) async throws -> ResolvedStream {
        try await resolveYouTubeFallback(
            for: song,
            includeVideo: includeVideo,
            preferAudioOnly: preferAudioOnly,
            preferOpus: false,
            bypassCache: bypassCache
        )
    }

    /// On-demand video stream lookup used strictly when the user turns Music Video mode ON.
    public func resolveVideoStream(for song: Song) async -> (url: URL, headers: [String: String])? {
        guard !isLocalOnlyMode, song.sourceKind == .youtube else { return nil }
        return await streamResolver.resolveVideoOnly(videoId: song.videoId)
    }

    /// Finds the official Music Video counterpart (`toVideo == true`) or audio-only catalog track
    /// (`toVideo == false`) for an online YouTube track (Android `Convert to video` / `Convert to audio` parity).
    public func findCounterpartMediaVersion(for song: Song, toVideo: Bool) async -> Song? {
        guard !isLocalOnlyMode, song.isYouTubeTrack else { return nil }
        if toVideo {
            if await resolveVideoStream(for: song) != nil {
                return Song(
                    videoId: song.videoId,
                    title: song.title,
                    artist: song.artist,
                    thumbnailURL: song.thumbnailURL,
                    durationSeconds: song.durationSeconds,
                    artistId: song.artistId,
                    artists: song.artists,
                    albumId: song.albumId,
                    albumName: song.albumName,
                    albumArtist: song.albumArtist,
                    genre: song.genre,
                    trackNumber: song.trackNumber,
                    discNumber: song.discNumber,
                    year: song.year,
                    isVideo: true,
                    isVideoOrigin: true,
                    isExplicit: song.isExplicit,
                    setVideoId: song.setVideoId,
                    queueTier: song.queueTier,
                    queueEntryId: song.queueEntryId,
                    radioName: song.radioName,
                    localURL: song.localURL,
                    sourceKind: song.sourceKind
                )
            }
        }

        let query = "\(song.title) \(song.artist)".trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return nil }
        let hits: [Song]
        if toVideo {
            // Standard audio search hardlocks out videos; use the dedicated Videos search filter
            // when resolving an audio track's video counterpart.
            hits = await searchRich(query: query, filter: .videos).songs
        } else {
            hits = await search(query: query, scope: .youtube)
        }
        let matchingKind = hits.filter { candidate in
            candidate.isYouTubeTrack && candidate.isVideo == toVideo
        }
        if let best = matchingKind.first(where: {
            $0.videoId != song.videoId
                && $0.title.localizedCaseInsensitiveContains(song.title)
        }) ?? matchingKind.first(where: { $0.videoId != song.videoId }) {
            return best
        }
        return nil
    }

    /// Resolves metadata for a single YouTube Music track ID opened from a `rechord://track/<id>` deep link.
    /// Returns `nil` in `Local Only` mode or when cancelled so no stale online tracks are emitted.
    public func resolveSongForDeepLink(videoId: String) async -> Song? {
        let cleanId = videoId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isLocalOnlyMode, !cleanId.isEmpty else { return nil }
        if let page = try? await innerTube.watchRadioQueue(seedVideoId: cleanId, preferAudio: true) {
            guard !Task.isCancelled, !isLocalOnlyMode else { return nil }
            if let exact = page.songs.first(where: { $0.videoId == cleanId }) {
                return exact
            }
        }
        guard !Task.isCancelled, !isLocalOnlyMode else { return nil }
        return Song(
            videoId: cleanId,
            title: cleanId,
            artist: "YouTube Music",
            sourceKind: .youtube
        )
    }

    /// Fetches a YouTube Music radio / autoplay queue seeded by `seed` using `RDAMVM` +
    /// `playlistPanelVideoWrapperRenderer` + `QueueBuilder.extend` (Android `Autoplay.takesVideos` parity).
    /// - Audio seeds ALWAYS prefer catalog audio tracks (`!isVideo`).
    /// - User-selected music video seeds (`seed.isVideo && !preferAudioOnly && !inParty`) continue with music videos.
    public func fetchRadioQueue(
        for seed: Song,
        existingQueue: [Song] = [],
        limit: Int = 25,
        preferAudioOnly: Bool = true,
        inParty: Bool = false
    ) async -> [Song] {
        guard !isLocalOnlyMode,
              seed.isYouTubeTrack || seed.sourceKind == .jiosaavn || seed.sourceKind == .addon || seed.sourceKind == .qobuz else {
            return []
        }
        let baseline = existingQueue.isEmpty ? [seed] : existingQueue
        let wantVideos = QueueBuilder.takesVideos(
            seed: seed,
            preferAudioOnly: preferAudioOnly,
            inParty: inParty
        )

        if let page = try? await innerTube.watchRadioQueue(seedVideoId: seed.videoId, preferAudio: !wantVideos),
           !page.songs.isEmpty {
            let extended = QueueBuilder.extend(
                existing: baseline,
                candidates: filterSongsIfNeeded(page.songs),
                limit: limit,
                preferVideos: wantVideos
            )
            if !extended.isEmpty {
                return extended
            }
        }

        // Fallback: YouTube Music Songs/Videos search, respecting audio vs video preference.
        let query = "\(seed.artist) \(seed.title)".trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        let searchHits: [Song] = wantVideos
            ? await searchRich(query: query, filter: .videos).songs
            : await search(query: query, scope: .youtube)
        return QueueBuilder.extend(
            existing: baseline,
            candidates: filterSongsIfNeeded(searchHits),
            limit: limit,
            preferVideos: wantVideos
        )
    }

    /// Resolves a YouTube Music playlist via `next` (`isAudioOnly: true`) so editorial video rows
    /// are paired directly with their catalog `MUSIC_VIDEO_TYPE_ATV` audio counterparts (Android `playlistAsAudio` parity).
    public func fetchPlaylistAsAudio(playlistId: String) async -> [Song] {
        guard let page = try? await innerTube.watchPlaylistAsAudio(playlistId: playlistId) else {
            return []
        }
        return filterSongsIfNeeded(page.songs)
    }

    // MARK: - Explicit Content Filtering

    func filterSongsIfNeeded(_ songs: [Song]) -> [Song] {
        Self.filterExplicitSongs(songs, hideExplicit: hideExplicitContent)
    }

    func filterShelvesIfNeeded(_ shelves: [BrowseShelf]) -> [BrowseShelf] {
        Self.filterExplicitShelves(shelves, hideExplicit: hideExplicitContent)
    }

    func filterPageIfNeeded(_ page: BrowsePage) -> BrowsePage {
        Self.filterExplicitPage(page, hideExplicit: hideExplicitContent)
    }

    func filterSearchResultsIfNeeded(_ results: OnlineSearchResults) -> OnlineSearchResults {
        Self.filterExplicitSearchResults(results, hideExplicit: hideExplicitContent)
    }

    public nonisolated static func filterExplicitSongs(_ songs: [Song], hideExplicit: Bool) -> [Song] {
        guard hideExplicit else { return songs }
        return songs.filter { !$0.isExplicit }
    }

    public nonisolated static func filterExplicitShelves(_ shelves: [BrowseShelf], hideExplicit: Bool) -> [BrowseShelf] {
        guard hideExplicit else { return shelves }
        return shelves.compactMap { shelf in
            let kept = shelf.items.filter { item in
                if case .song(let s) = item { return !s.isExplicit }
                return true
            }
            guard !kept.isEmpty else { return nil }
            return BrowseShelf(
                id: shelf.id,
                title: shelf.title,
                subtitle: shelf.subtitle,
                items: kept,
                layout: shelf.layout,
                subjectBrowseId: shelf.subjectBrowseId,
                moreBrowseId: shelf.moreBrowseId,
                moreParams: shelf.moreParams,
                isTopCard: shelf.isTopCard,
                isDedicatedVideoShelf: shelf.isDedicatedVideoShelf
            )
        }
    }

    public nonisolated static func filterExplicitPage(_ page: BrowsePage, hideExplicit: Bool) -> BrowsePage {
        guard hideExplicit else { return page }
        return BrowsePage(
            title: page.title,
            shelves: filterExplicitShelves(page.shelves, hideExplicit: true),
            continuationToken: page.continuationToken,
            headerThumbnailURL: page.headerThumbnailURL,
            isOwnedPlaylist: page.isOwnedPlaylist,
            topSongs: filterExplicitSongs(page.topSongs, hideExplicit: true),
            moreSongsBrowseId: page.moreSongsBrowseId,
            description: page.description,
            subscriberCountText: page.subscriberCountText,
            monthlyListenerCount: page.monthlyListenerCount,
            subscriptionChannelId: page.subscriptionChannelId,
            isSubscribed: page.isSubscribed,
            radioPlaylistId: page.radioPlaylistId,
            shufflePlaylistId: page.shufflePlaylistId
        )
    }

    public nonisolated static func filterExplicitSearchResults(
        _ results: OnlineSearchResults,
        hideExplicit: Bool
    ) -> OnlineSearchResults {
        guard hideExplicit else { return results }
        let filteredTop: BrowseItem?
        if case .song(let s) = results.topResult, s.isExplicit {
            filteredTop = nil
        } else {
            filteredTop = results.topResult
        }
        return OnlineSearchResults(
            topResult: filteredTop,
            songs: results.songs.filter { !$0.isExplicit },
            artists: results.artists,
            albums: results.albums,
            playlists: results.playlists,
            more: results.more,
            continuationToken: results.continuationToken
        )
    }
}
