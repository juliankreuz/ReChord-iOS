import Foundation
import Observation
import ReChordCore

extension OnlineMusicStore {
    /// Loads YouTube Music's signed-in Library feeds (`VLLM` Liked Music, `FEmusic_liked_videos` Songs,
    /// Playlists, Albums, Artists, Subscriptions, Podcasts).
    public func loadLibrary(force: Bool = false) async {
        if !force && isLoadingLibrary { return }
        if !force && (!libraryShelves.isEmpty || !youtubeLikedSongs.isEmpty || !librarySongs.isEmpty) { return }
        if force {
            libraryLoadGeneration += 1
            playlistOwnershipCache.removeAll()
        }
        let generation = libraryLoadGeneration
        let signedIn = await innerTube.isSignedIn
        if generation == libraryLoadGeneration {
            isSignedInToYouTube = signedIn
        }
        guard signedIn else {
            if generation == libraryLoadGeneration {
                libraryShelves = []
                youtubeLikedSongs = []
                youtubeLikedSongIds = []
                librarySongs = []
                likedContinuationToken = nil
                seenLikedContinuationTokens.removeAll()
                playlistOwnershipCache.removeAll()
                libraryError = nil
                isLoadingLibrary = false
            }
            return
        }

        isLoadingLibrary = true
        libraryError = nil
        defer {
            if generation == libraryLoadGeneration {
                isLoadingLibrary = false
            }
        }
        do {
            let result = try await innerTube.browseLibraryFeeds()
            guard generation == libraryLoadGeneration else { return }
            libraryShelves = result.shelves
            youtubeLikedSongs = result.likedSongs
            youtubeLikedSongIds = Set(result.likedSongs.map(\.videoId))
            librarySongs = result.librarySongs
            likedContinuationToken = result.likedContinuationToken
            seenLikedContinuationTokens.removeAll()
            sessionExpiredNotice = nil
        } catch {
            guard generation == libraryLoadGeneration else { return }
            if let ytError = error as? InnerTubeError, ytError == .sessionExpired {
                sessionExpiredNotice = ytError.localizedDescription
            }
            libraryError = error.localizedDescription
        }
    }

    /// Appends the next continuation page of `VLLM` Liked Music songs, skipping video-only
    /// continuation pages cleanly instead of terminating pagination prematurely.
    public func loadMoreLikedSongs() async {
        guard !isLoadingMoreLikedSongs, let initialToken = likedContinuationToken, !initialToken.isEmpty else { return }
        let generation = libraryLoadGeneration
        isLoadingMoreLikedSongs = true
        defer {
            if generation == libraryLoadGeneration {
                isLoadingMoreLikedSongs = false
            }
        }
        do {
            var seen = youtubeLikedSongIds
            var merged = youtubeLikedSongs
            var currentToken: String? = initialToken
            var pagesFetched = 0
            var addedAnyAudio = false
            let maxPagesPerRequest = 3

            while let token = currentToken, !token.isEmpty, pagesFetched < maxPagesPerRequest {
                guard seenLikedContinuationTokens.insert(token).inserted else {
                    currentToken = nil
                    break
                }
                pagesFetched += 1
                let page = try await innerTube.browsePlaylistContinuation(token: token)
                guard generation == libraryLoadGeneration else { return }
                for song in page.songs where !song.isVideo && seen.insert(song.videoId).inserted {
                    merged.append(song)
                    addedAnyAudio = true
                }
                if let next = page.continuationToken,
                   !next.isEmpty,
                   next != token,
                   !seenLikedContinuationTokens.contains(next),
                   !page.songs.isEmpty {
                    currentToken = next
                } else {
                    currentToken = nil
                }
                if addedAnyAudio {
                    break
                }
            }

            guard generation == libraryLoadGeneration else { return }
            youtubeLikedSongs = merged
            youtubeLikedSongIds = seen
            likedContinuationToken = currentToken
            syncPlaylistTrackCount(
                playlistId: "VLLM",
                count: merged.count,
                hasMore: likedContinuationToken != nil
            )
        } catch {
            if generation == libraryLoadGeneration {
                likedContinuationToken = nil
            }
        }
    }

    /// Result of saving an imported playlist (either to YouTube Music or locally on device).
    public struct PlaylistImportSaveResult: Sendable, Equatable {
        public let browseId: String
        public let title: String
        public let savedLocally: Bool
        public let fellBackToLocal: Bool
        public let addedCount: Int
        public let partialFailure: Bool
        public let collection: BrowseCollection?
        public let localPlaylist: ImportedLocalPlaylist?

        public init(
            browseId: String,
            title: String,
            savedLocally: Bool,
            fellBackToLocal: Bool = false,
            addedCount: Int,
            partialFailure: Bool = false,
            collection: BrowseCollection? = nil,
            localPlaylist: ImportedLocalPlaylist? = nil
        ) {
            self.browseId = browseId
            self.title = title
            self.savedLocally = savedLocally
            self.fellBackToLocal = fellBackToLocal
            self.addedCount = addedCount
            self.partialFailure = partialFailure
            self.collection = collection
            self.localPlaylist = localPlaylist
        }
    }

    /// Creates a new YouTube Music playlist matching Android `MainViewModel.createPlaylist`:
    /// sends `privacyStatus` + initial batch of up to 50 `videoIds`, chunks any remainder in 50s,
    /// optimistically prepends the new playlist to the Library `Playlists` shelf, and triggers a background refresh.
    @discardableResult
    public func createYouTubePlaylist(
        title: String,
        privacy: PlaylistPrivacy = .private,
        description: String = "",
        songs: [Song] = []
    ) async throws -> String? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = trimmed.isEmpty ? "New playlist" : trimmed

        var seenIds = Set<String>()
        let uniqueSongs = songs.filter { song in
            !song.videoId.isEmpty && seenIds.insert(song.videoId).inserted
        }
        let initialBatch = Array(uniqueSongs.prefix(50))
        let createdId = try await innerTube.createPlaylist(
            title: resolvedTitle,
            description: description,
            privacyStatus: privacy.apiValue,
            videoIds: initialBatch.map(\.videoId)
        )
        guard let createdId, !createdId.isEmpty else {
            return nil
        }

        let canonicalId = InnerTubeClient.canonicalPlaylistId(createdId)
        var acceptedSongs = initialBatch
        if uniqueSongs.count > 50 {
            let remainder = Array(uniqueSongs.dropFirst(50))
            var offset = 0
            while offset < remainder.count {
                let end = min(offset + 50, remainder.count)
                let chunk = Array(remainder[offset..<end])
                try await innerTube.addSongsToPlaylist(
                    playlistId: canonicalId,
                    videoIds: chunk.map(\.videoId)
                )
                acceptedSongs.append(contentsOf: chunk)
                offset = end
            }
        }

        _ = publishCreatedPlaylist(
            playlistId: canonicalId,
            title: resolvedTitle,
            songs: acceptedSongs
        )

        Task { [weak self] in
            await self?.loadLibrary(force: true)
        }
        return canonicalId
    }

    /// Saves imported tracks to YouTube Music when signed in (chunked in 50s, matching Android
    /// `MainViewModel.createPlaylistWithVideoIds`), or directly to `importedPlaylists` on-device
    /// when `saveToDevice` is true, signed out, or if YouTube Music creation fails.
    public func createPlaylistWithImportedSongs(
        title: String,
        privacy: PlaylistPrivacy,
        songs: [Song],
        saveToDevice: Bool = false
    ) async -> PlaylistImportSaveResult {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = trimmed.isEmpty ? "New playlist" : trimmed

        var seenIds = Set<String>()
        let uniqueSongs = songs.filter { song in
            !song.videoId.isEmpty && seenIds.insert(song.videoId).inserted
        }

        let ytEligibleSongs = uniqueSongs.filter { !$0.videoId.contains(":") }
        let requestedYouTubeSave = !saveToDevice && isSignedInToYouTube && !uniqueSongs.isEmpty
        if requestedYouTubeSave && !ytEligibleSongs.isEmpty {
            let initialBatch = Array(ytEligibleSongs.prefix(50))
            do {
                if let createdId = try await innerTube.createPlaylist(
                    title: resolvedTitle,
                    description: "",
                    privacyStatus: privacy.apiValue,
                    videoIds: initialBatch.map(\.videoId)
                ), !createdId.isEmpty {
                    let canonicalId = InnerTubeClient.canonicalPlaylistId(createdId)
                    var acceptedSongs = initialBatch
                    var partialFailure = ytEligibleSongs.count < uniqueSongs.count
                    if ytEligibleSongs.count > 50 {
                        let remainder = Array(ytEligibleSongs.dropFirst(50))
                        var offset = 0
                        while offset < remainder.count {
                            let end = min(offset + 50, remainder.count)
                            let chunk = Array(remainder[offset..<end])
                            do {
                                try await innerTube.addSongsToPlaylist(
                                    playlistId: canonicalId,
                                    videoIds: chunk.map(\.videoId)
                                )
                                acceptedSongs.append(contentsOf: chunk)
                            } catch {
                                partialFailure = true
                            }
                            offset = end
                        }
                    }

                    let collection = publishCreatedPlaylist(
                        playlistId: canonicalId,
                        title: resolvedTitle,
                        songs: acceptedSongs
                    )
                    Task { [weak self] in
                        await self?.loadLibrary(force: true)
                    }
                    return PlaylistImportSaveResult(
                        browseId: collection.browseId,
                        title: resolvedTitle,
                        savedLocally: false,
                        fellBackToLocal: false,
                        addedCount: acceptedSongs.count,
                        partialFailure: partialFailure,
                        collection: collection
                    )
                }
            } catch {
                // Fall through to local on-device storage matching Android `LocalPlaylistStore` fallback.
            }
        }

        let local = importedPlaylists.savePlaylist(title: resolvedTitle, songs: uniqueSongs)
        return PlaylistImportSaveResult(
            browseId: local.browseId,
            title: local.title,
            savedLocally: true,
            fellBackToLocal: requestedYouTubeSave,
            addedCount: local.songs.count,
            localPlaylist: local
        )
    }

    /// Optimistically prepends an acknowledged newly created YouTube Music playlist to the Library `Playlists` shelf
    /// and seeds `playlistMembership` so UI and duplicate checks update immediately.
    @discardableResult
    public func publishCreatedPlaylist(
        playlistId: String,
        title: String,
        songs: [Song] = []
    ) -> BrowseCollection {
        let canonicalId = InnerTubeClient.canonicalPlaylistId(playlistId)
        let browseId = "VL\(canonicalId)"
        let subtitle: String
        if songs.isEmpty {
            subtitle = ""
        } else if songs.count == 1 {
            subtitle = "1 song"
        } else {
            subtitle = "\(songs.count) songs"
        }
        let collection = BrowseCollection(
            browseId: browseId,
            title: title,
            subtitle: subtitle,
            thumbnailURL: songs.first?.thumbnailURL,
            kind: .playlist
        )

        recordPlaylistMembership(playlistId: canonicalId, songs: songs)
        recordPlaylistOwnership(playlistId: canonicalId, isOwned: true)

        let newItem = BrowseItem.collection(collection)
        if let idx = libraryShelves.firstIndex(where: { $0.id == "FEmusic_liked_playlists" }) {
            let existing = libraryShelves[idx]
            let filtered = existing.items.filter { item in
                if case .collection(let c) = item {
                    return InnerTubeClient.canonicalPlaylistId(c.browseId) != canonicalId
                }
                return true
            }
            libraryShelves[idx] = BrowseShelf(
                id: existing.id,
                title: existing.title,
                items: [newItem] + filtered,
                layout: existing.layout,
                moreBrowseId: existing.moreBrowseId,
                moreParams: existing.moreParams
            )
        } else {
            let shelf = BrowseShelf(
                id: "FEmusic_liked_playlists",
                title: "Playlists",
                items: [newItem],
                layout: .carousel,
                moreBrowseId: "FEmusic_liked_playlists"
            )
            libraryShelves.insert(shelf, at: 0)
        }
        return collection
    }

    /// Combines Recents + Home shelves + optional Explore supplements (Top Songs, Trending)
    /// filtered and ordered via Android's `HomeSections.arrange`.
    public func arrangedHomeShelves(overrides: [String: Bool], hideVideos: Bool) -> [BrowseShelf] {
        var combined: [BrowseShelf] = []
        if let recentsShelf {
            combined.append(recentsShelf)
        }
        combined.append(contentsOf: homeShelves)

        // Include Explore's Top Songs & Trending shelves as optional Home supplements (matching Android).
        for shelf in exploreShelves {
            let key = shelf.sectionKey
            if key == HomeSections.topSongs || key == HomeSections.trending {
                combined.append(shelf)
            }
        }

        return HomeFeedArranger.arrange(
            shelves: combined,
            overrides: overrides,
            hideVideos: hideVideos
        )
    }

    func rebuildTopPicks() {
        var picks: [TopPick] = []
        var usedImages: Set<String> = []

        func normalizedArtKey(_ url: URL?) -> String? {
            guard let raw = url?.absoluteString, !raw.isEmpty else { return nil }
            let withoutEq = raw.components(separatedBy: "=").first ?? raw
            return withoutEq.components(separatedBy: "?").first ?? withoutEq
        }

        let allShelves = homeShelves + exploreShelves
        let nonVideoShelves = allShelves.filter { !$0.isVideoShelf }

        // 1. Latest Release / New Albums card
        let releaseShelf = nonVideoShelves.first {
            let lower = $0.title.lowercased()
            return lower.contains("new release") || lower.contains("albums") || lower.contains("fresh")
        }
        if let releaseCol = releaseShelf?.items.compactMap({ item -> BrowseCollection? in
            if case .collection(let c) = item,
               c.kind == .album,
               !BrowseShelf.isVideoCompilationCard(c) {
                return c
            }
            return nil
        }).first {
            if let key = normalizedArtKey(releaseCol.thumbnailURL) { usedImages.insert(key) }
            picks.append(TopPick(
                id: "release:\(releaseCol.browseId)",
                kind: .latestRelease,
                eyebrow: "New Release",
                title: releaseCol.title,
                subtitle: releaseCol.subtitle,
                thumbnailURL: releaseCol.thumbnailURL,
                browseId: releaseCol.browseId
            ))
        }

        // 2. Song Recommendations (from Quick Picks / Mixed / Daily Discover / Recents — audio tracks only)
        let songPool: [Song] = (homeShelves.filter { !$0.isVideoShelf }.flatMap(\.items) + (recentsShelf?.items ?? [])).compactMap { item in
            if case .song(let s) = item, !s.isVideo { return s }
            return nil
        }
        var songPicksAdded = 0
        for song in songPool where songPicksAdded < 2 {
            let artKey = normalizedArtKey(song.thumbnailURL)
            if let artKey, !usedImages.insert(artKey).inserted { continue }
            picks.append(TopPick(
                id: "song:\(song.videoId)",
                kind: .relatedSong,
                eyebrow: "Picked for You",
                title: song.title,
                subtitle: song.artist,
                thumbnailURL: song.thumbnailURL,
                songs: [song] + songPool.filter { $0.videoId != song.videoId }.prefix(15)
            ))
            songPicksAdded += 1
        }

        // 3. Artist & Similar / Featured Playlists (strictly excluding video shelves & video compilation cards)
        let collectionPool: [BrowseCollection] = nonVideoShelves.flatMap(\.items).compactMap { item in
            if case .collection(let c) = item, !BrowseShelf.isVideoCompilationCard(c) { return c }
            return nil
        }
        let artistOrMixPool = collectionPool.filter { $0.kind == .artist } + collectionPool.filter { $0.kind == .playlist }
        var artistPicksAdded = 0
        for col in artistOrMixPool where artistPicksAdded < 2 {
            let artKey = normalizedArtKey(col.thumbnailURL)
            if let artKey, !usedImages.insert(artKey).inserted { continue }
            picks.append(TopPick(
                id: "artist:\(col.browseId)",
                kind: .artistAndSimilar,
                eyebrow: col.kind == .artist ? "Artist Spotlight" : "Made for You",
                title: col.title,
                subtitle: col.subtitle,
                thumbnailURL: col.thumbnailURL,
                browseId: col.browseId,
                isArtistCollection: col.kind == .artist
            ))
            artistPicksAdded += 1
        }

        topPicks = picks
    }

    static func mergeUniqueShelves(existing: [BrowseShelf], incoming: [BrowseShelf]) -> [BrowseShelf] {
        var result = existing
        var seen = Set(existing.map { "\($0.sectionKey)|\($0.title.lowercased())" })
        for shelf in incoming {
            let key = "\(shelf.sectionKey)|\(shelf.title.lowercased())"
            if seen.insert(key).inserted {
                result.append(shelf)
            }
        }
        return result
    }
}
