import Foundation
import Observation
import ReChordCore

extension OnlineMusicStore {
    // MARK: - Saved Account Sessions Keychain Helpers

    func activeAccountIndex() -> Int? {
        if let activeAccountId,
           let idx = googleAccounts.firstIndex(where: { $0.accountId == activeAccountId }) {
            return idx
        }
        return googleAccounts.isEmpty ? nil : 0
    }

    func activeProfileIndex(in account: GoogleAccountSession) -> Int? {
        if let activeProfileId,
           let idx = account.profiles.firstIndex(where: { $0.profileId == activeProfileId }) {
            return idx
        }
        if let accActive = account.activeProfileId,
           let idx = account.profiles.firstIndex(where: { $0.profileId == accActive }) {
            return idx
        }
        return account.profiles.isEmpty ? nil : 0
    }

    func upsertSavedAccount(from credentials: YouTubeSessionCredentials, mode: YouTubeSignInMode) {
        let normalizedSync = InnerTubeClient.normalizeDataSyncId(credentials.dataSyncId)
        let cleanPageId = credentials.pageId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectivePageId = (cleanPageId?.isEmpty == false) ? cleanPageId : nil
        let accountId = GoogleAccountSession.makeAccountId(cookie: credentials.cookie, dataSyncId: normalizedSync)
        let profileId = YouTubeProfile.makeProfileId(
            pageId: effectivePageId,
            dataSyncId: normalizedSync,
            name: "YouTube Music"
        )
        let defaultProfile = YouTubeProfile(
            profileId: profileId,
            name: "YouTube Music",
            handle: "",
            avatarURL: nil,
            pageId: effectivePageId,
            dataSyncId: normalizedSync,
            authUser: credentials.authUser,
            isBrandAccount: effectivePageId != nil
        )

        if let existingIdx = googleAccounts.firstIndex(where: { $0.accountId == accountId }) {
            var existing = googleAccounts[existingIdx]
            existing.cookie = credentials.cookie
            existing.visitorData = credentials.visitorData ?? existing.visitorData
            existing.clientVersion = credentials.clientVersion ?? existing.clientVersion
            if !existing.profiles.contains(where: { $0.profileId == profileId }) {
                if existing.profiles.isEmpty {
                    existing.profiles = [defaultProfile]
                } else {
                    existing.profiles.insert(defaultProfile, at: 0)
                }
            }
            existing.activeProfileId = profileId
            googleAccounts[existingIdx] = existing
            activeAccountId = existing.accountId
            activeProfileId = profileId
        } else {
            let newSession = GoogleAccountSession(
                accountId: accountId,
                cookie: credentials.cookie,
                name: "",
                email: "",
                profiles: [defaultProfile],
                activeProfileId: profileId,
                visitorData: credentials.visitorData,
                clientVersion: credentials.clientVersion
            )
            if mode == .replaceActive,
               let activeId = activeAccountId,
               let idx = googleAccounts.firstIndex(where: { $0.accountId == activeId }) {
                googleAccounts[idx] = newSession
            } else {
                googleAccounts.append(newSession)
            }
            activeAccountId = newSession.accountId
            activeProfileId = profileId
        }
        persistSavedSessions()
    }

    func hydrateSavedSessionsIfNeeded() async {
        if hasHydratedSavedSessions { return }
        if let existingTask = savedSessionsHydrationTask {
            await existingTask.value
            return
        }
        let keychainStore = keychain
        let accountKey = Self.savedSessionsKeychainAccount
        let task = Task { @MainActor [weak self] in
            let snapshot = await Task.detached(priority: .userInitiated) { () -> SavedAccountSessionsSnapshot? in
                guard let raw = try? keychainStore.string(forAccount: accountKey),
                      let data = raw.data(using: .utf8),
                      let decoded = try? JSONDecoder().decode(SavedAccountSessionsSnapshot.self, from: data) else {
                    return nil
                }
                return decoded
            }.value
            guard let self else { return }
            self.applyHydratedSavedSessions(snapshot)
            self.savedSessionsHydrationTask = nil
        }
        savedSessionsHydrationTask = task
        await task.value
    }

    func applyHydratedSavedSessions(_ snapshot: SavedAccountSessionsSnapshot?) {
        hasHydratedSavedSessions = true
        let hadPreHydrationMutation = hasModifiedSavedSessionsBeforeHydration
        hasModifiedSavedSessionsBeforeHydration = false

        if let snapshot {
            if !hadPreHydrationMutation {
                googleAccounts = snapshot.accounts
                activeAccountId = snapshot.activeAccountId ?? snapshot.accounts.first?.accountId
                activeProfileId = snapshot.activeProfileId ?? snapshot.accounts.first?.resolvedActiveProfile?.profileId
            } else {
                let existingIds = Set(googleAccounts.map(\.accountId))
                for account in snapshot.accounts where !existingIds.contains(account.accountId) {
                    googleAccounts.append(account)
                }
                if activeAccountId == nil {
                    activeAccountId = snapshot.activeAccountId ?? googleAccounts.first?.accountId
                }
                if activeProfileId == nil {
                    activeProfileId = snapshot.activeProfileId ?? googleAccounts.first?.resolvedActiveProfile?.profileId
                }
            }
        }

        if hadPreHydrationMutation {
            persistSavedSessions()
        }
    }

    func loadSavedSessionsFromKeychain() {
        guard let raw = try? keychain.string(forAccount: Self.savedSessionsKeychainAccount),
              let data = raw.data(using: .utf8),
              let snapshot = try? JSONDecoder().decode(SavedAccountSessionsSnapshot.self, from: data) else {
            return
        }
        googleAccounts = snapshot.accounts
        activeAccountId = snapshot.activeAccountId ?? snapshot.accounts.first?.accountId
        activeProfileId = snapshot.activeProfileId ?? snapshot.accounts.first?.resolvedActiveProfile?.profileId
    }

    func persistSavedSessions() {
        guard hasHydratedSavedSessions else {
            hasModifiedSavedSessionsBeforeHydration = true
            return
        }
        if googleAccounts.isEmpty {
            try? keychain.remove(account: Self.savedSessionsKeychainAccount)
            return
        }
        let snapshot = SavedAccountSessionsSnapshot(
            accounts: googleAccounts,
            activeAccountId: activeAccountId,
            activeProfileId: activeProfileId
        )
        if let encoded = try? JSONEncoder().encode(snapshot),
           let json = String(data: encoded, encoding: .utf8) {
            try? keychain.setString(json, forAccount: Self.savedSessionsKeychainAccount)
        }
    }

    /// Refreshes the full Home feed: `FEmusic_home` (+ automatic first continuation page if sparse)
    /// and `FEmusic_history` (Recents) in parallel, then synthesizes `topPicks`.
    public func refreshHome(force: Bool = false) async {
        if !force && isLoadingHome { return }
        if force {
            homeLoadGeneration += 1
        }
        let generation = homeLoadGeneration
        isLoadingHome = true
        lastHomeError = nil
        sessionExpiredNotice = nil
        defer {
            if generation == homeLoadGeneration {
                isLoadingHome = false
            }
        }

        let signedIn = await innerTube.isSignedIn
        if generation == homeLoadGeneration {
            isSignedInToYouTube = signedIn
        }

        async let homeResult: Result<BrowsePage, Error> = {
            do {
                return .success(try await self.innerTube.browseHome())
            } catch {
                return .failure(error)
            }
        }()

        async let historySongs: [Song] = {
            guard signedIn else { return [] }
            return (try? await self.innerTube.browseHistory()) ?? []
        }()

        let (homeOutcome, recents) = await (homeResult, historySongs)
        guard generation == homeLoadGeneration else { return }

        switch homeOutcome {
        case .success(let firstPage):
            var shelves = firstPage.shelves
            var nextToken = firstPage.continuationToken

            // YouTube Music's page 1 often returns only 2-3 shelves; pull 1 continuation immediately
            // so Home opens with a rich set of categories like Android.
            if shelves.count < 5, let token = nextToken {
                if let page2 = try? await innerTube.browseContinuation(token: token),
                   generation == homeLoadGeneration {
                    shelves = Self.mergeUniqueShelves(existing: shelves, incoming: page2.shelves)
                    nextToken = page2.continuationToken
                }
            }
            guard generation == homeLoadGeneration else { return }

            let filteredRecents = filterSongsIfNeeded(recents.filter { !$0.isVideo })
            if !filteredRecents.isEmpty {
                recentsShelf = BrowseShelf(
                    id: "recents",
                    title: "Recents",
                    items: filteredRecents.map { .song($0) },
                    layout: .list
                )
            } else {
                recentsShelf = nil
            }
            homeShelves = filterShelvesIfNeeded(shelves.compactMap { $0.isolatingVideos() })
            homeContinuationToken = nextToken
            rebuildTopPicks()

        case .failure(let error):
            if let ytError = error as? InnerTubeError, ytError == .sessionExpired {
                sessionExpiredNotice = ytError.localizedDescription
            }
            lastHomeError = error.localizedDescription
        }
    }

    /// Loads the next `FEmusic_home` continuation page as the user scrolls near the bottom of Home.
    public func loadMoreHome() async {
        guard !isLoadingHome, !isLoadingMoreHome, let token = homeContinuationToken else { return }
        let generation = homeLoadGeneration
        isLoadingMoreHome = true
        defer {
            if generation == homeLoadGeneration {
                isLoadingMoreHome = false
            }
        }

        do {
            let nextPage = try await innerTube.browseContinuation(token: token)
            guard generation == homeLoadGeneration else { return }
            homeShelves = Self.mergeUniqueShelves(
                existing: homeShelves,
                incoming: filterShelvesIfNeeded(nextPage.shelves.compactMap { $0.isolatingVideos() })
            )
            homeContinuationToken = nextPage.continuationToken
            rebuildTopPicks()
        } catch {
            // Stop retrying a broken continuation token until the next full refresh.
            if generation == homeLoadGeneration {
                homeContinuationToken = nil
            }
        }
    }

    public func refreshExplore(force: Bool = false) async {
        if !force && isLoadingExplore { return }
        if force {
            exploreLoadGeneration += 1
        }
        let generation = exploreLoadGeneration
        isLoadingExplore = true
        defer {
            if generation == exploreLoadGeneration {
                isLoadingExplore = false
            }
        }

        async let explorePage: BrowsePage? = try? await innerTube.browseExplore()
        async let moods: [MoodGenreSection]? = try? await innerTube.browseMoodAndGenres()

        let (page, moodSections) = await (explorePage, moods)
        guard generation == exploreLoadGeneration else { return }

        if let page {
            exploreShelves = filterShelvesIfNeeded(page.shelves.compactMap { $0.isolatingVideos() })
        }
        if let moodSections, !moodSections.isEmpty {
            moodGenreSections = moodSections
        }
        rebuildTopPicks()
    }

    /// Applies content language/region overrides to `InnerTubeClient` and clears cached mood shelves.
    public func applyContentLocale(language: String, region: String) async {
        await innerTube.setContentLocale(language: language, region: region)
        moodCategoryCache.removeAll()
    }

    /// Fetches playlist shelves for a specific Mood or Genre category, caching results in memory.
    public func browseMoodCategory(browseId: String = TopPickMood.categoryBrowseId, params: String?) async throws -> [BrowseShelf] {
        let cacheKey = "\(browseId):\(params ?? "")"
        if let cached = moodCategoryCache[cacheKey] {
            return filterShelvesIfNeeded(cached)
        }
        let page = try await innerTube.browse(browseId: browseId, params: params)
        let isolatedShelves = page.shelves.compactMap { $0.isolatingVideos() }
        if moodCategoryCache.count >= 48 {
            moodCategoryCache.removeAll()
        }
        moodCategoryCache[cacheKey] = isolatedShelves
        return filterShelvesIfNeeded(isolatedShelves)
    }

    public func browseCollection(browseId: String, params: String? = nil) async throws -> BrowsePage {
        let page = try await innerTube.browse(browseId: browseId, params: params)
        return filterPageIfNeeded(page)
    }

    /// Fetches a full structured artist page (`UC...` / `MPLA...`) with Top Songs (non-video),
    /// ordered discography/video/related carousels, subscriber & monthly listener counts, and bio.
    public func browseArtistPage(browseId: String) async throws -> BrowsePage {
        let page = try await innerTube.browseArtistPage(browseId: browseId)
        return filterPageIfNeeded(page)
    }

    /// Subscribes or unsubscribes the signed-in account to/from an artist channel and refreshes Library.
    public func setSubscribed(channelId: String, subscribed: Bool) async throws {
        try await innerTube.setSubscribed(channelId: channelId, subscribed: subscribed)
        Task { [weak self] in
            await self?.loadLibrary(force: true)
        }
    }

    /// Collects all unique `MPREb*` album/single release items referenced by an artist page's shelves.
    public nonisolated static func collectArtistReleases(from shelves: [BrowseShelf]) -> [BrowseCollection] {
        var seen: Set<String> = []
        var releases: [BrowseCollection] = []
        for shelf in shelves {
            for item in shelf.items {
                if case .collection(let col) = item,
                   col.browseId.hasPrefix("MPREb"),
                   seen.insert(col.browseId).inserted {
                    releases.append(col)
                }
            }
        }
        return releases
    }

    /// Merges base artist songs with tracks hydrated from album/single releases, deduplicating by `videoId`
    /// and backfilling missing track artwork from the parent release thumbnail.
    public nonisolated static func mergeDiscographyTracks(
        baseSongs: [Song],
        releases: [BrowseCollection],
        tracksByReleaseId: [String: [Song]]
    ) -> [Song] {
        var merged: [Song] = []
        var seen: Set<String> = []
        for song in baseSongs where seen.insert(song.videoId).inserted {
            merged.append(song)
        }
        for release in releases {
            guard let tracks = tracksByReleaseId[release.browseId] else { continue }
            for track in tracks where seen.insert(track.videoId).inserted {
                if track.thumbnailURL == nil, let releaseThumb = release.thumbnailURL {
                    merged.append(Song(
                        videoId: track.videoId,
                        title: track.title,
                        artist: track.artist,
                        thumbnailURL: releaseThumb,
                        durationSeconds: track.durationSeconds,
                        artistId: track.artistId,
                        artists: track.artists,
                        albumId: track.albumId ?? release.browseId,
                        albumName: track.albumName ?? release.title,
                        albumArtist: track.albumArtist,
                        genre: track.genre,
                        trackNumber: track.trackNumber,
                        discNumber: track.discNumber,
                        year: track.year,
                        isVideo: track.isVideo,
                        isVideoOrigin: track.isVideoOrigin,
                        isExplicit: track.isExplicit,
                        setVideoId: track.setVideoId,
                        queueTier: track.queueTier,
                        queueEntryId: track.queueEntryId,
                        radioName: track.radioName,
                        localURL: track.localURL,
                        sourceKind: track.sourceKind
                    ))
                } else {
                    merged.append(track)
                }
            }
        }
        return merged
    }

    /// Hydrates an artist's full song discography across their `MPREb*` albums/singles (plus any
    /// discography "See all" shelves) with bounded 4-way concurrency, progressive `onBatch` updates,
    /// strict `CancellationError` propagation, and bounded cache hygiene (partial failures are never cached).
    static let maxHydratedArtistReleases = 80

    public func hydrateArtistAllSongs(
        browseId: String,
        baseSongs: [Song],
        shelves: [BrowseShelf],
        moreSongsBrowseId: String? = nil,
        onBatch: @escaping @MainActor ([Song]) -> Void
    ) async -> [Song] {
        guard !isLocalOnlyMode else {
            return filterSongsIfNeeded(baseSongs)
        }
        if let cached = artistDiscographyCache[browseId], !cached.isEmpty {
            let filtered = filterSongsIfNeeded(cached)
            onBatch(filtered)
            return filtered
        }

        // 0. If the artist page exposes a canonical Top Songs "More songs" endpoint (e.g. `VLOLAK5uy_...`
        //    or `MPADUC...`), fetch it first so non-album singles, remixes, and features are preserved.
        var seedSongs = baseSongs
        var anyFailed = false
        if let moreSongsId = moreSongsBrowseId, !moreSongsId.isEmpty {
            guard !Task.isCancelled else { return filterSongsIfNeeded(baseSongs) }
            do {
                let songsPage = try await innerTube.browse(browseId: moreSongsId)
                let endpointSongs: [Song] = songsPage.shelves.flatMap { shelf -> [Song] in
                    guard let isolated = shelf.isolatingVideos(), !isolated.isVideoShelf else { return [] }
                    return isolated.items.compactMap { item in
                        if case .song(let s) = item, !s.isVideo { return s }
                        return nil
                    }
                }
                if !endpointSongs.isEmpty {
                    var seenIds = Set(seedSongs.map(\.videoId))
                    for song in endpointSongs where seenIds.insert(song.videoId).inserted {
                        seedSongs.append(song)
                    }
                    if seedSongs.count > baseSongs.count {
                        onBatch(filterSongsIfNeeded(seedSongs))
                    }
                }
            } catch is CancellationError {
                return filterSongsIfNeeded(baseSongs)
            } catch {
                anyFailed = true
            }
        }

        // 1. Expand any discography shelf that has a "See all" browse endpoint so full album/single
        //    catalogs beyond the initial preview carousel are discovered.
        var expandedShelves = shelves
        for shelf in shelves {
            guard !Task.isCancelled else { return filterSongsIfNeeded(seedSongs) }
            let shelfHasReleases = shelf.items.contains { item in
                if case .collection(let c) = item { return c.browseId.hasPrefix("MPREb") }
                return false
            }
            if shelfHasReleases, let moreId = shelf.moreBrowseId, !moreId.isEmpty {
                do {
                    let morePage = try await innerTube.browse(browseId: moreId, params: shelf.moreParams)
                    expandedShelves.append(contentsOf: morePage.shelves)
                } catch is CancellationError {
                    return filterSongsIfNeeded(seedSongs)
                } catch {
                    anyFailed = true
                }
            }
        }

        let allReleases = Self.collectArtistReleases(from: expandedShelves)
        let releases = Array(allReleases.prefix(Self.maxHydratedArtistReleases))
        guard !releases.isEmpty else {
            let finalFiltered = filterSongsIfNeeded(seedSongs)
            if !anyFailed && !seedSongs.isEmpty && seedSongs.count > baseSongs.count {
                if artistDiscographyCache.count >= Self.maxArtistDiscographyCache {
                    artistDiscographyCache.removeAll()
                }
                artistDiscographyCache[browseId] = seedSongs
            }
            return finalFiltered
        }

        var tracksByReleaseId: [String: [Song]] = [:]
        var nextIndex = 0
        let maxConcurrency = 4
        let client = self.innerTube
        var releasesSinceLastEmit = 0
        var lastEmitTime = ContinuousClock.now
        var hasUnemittedTracks = false

        await withTaskGroup(of: (String, Result<[Song], Error>).self) { group in
            func enqueueNext() {
                guard nextIndex < releases.count else { return }
                let release = releases[nextIndex]
                nextIndex += 1
                group.addTask {
                    do {
                        let page = try await client.browse(browseId: release.browseId)
                        let songs: [Song] = page.shelves.flatMap { shelf in
                            shelf.items.compactMap { item -> Song? in
                                if case .song(let s) = item, !s.isVideo { return s }
                                return nil
                            }
                        }
                        return (release.browseId, .success(songs))
                    } catch {
                        return (release.browseId, .failure(error))
                    }
                }
            }

            for _ in 0..<min(maxConcurrency, releases.count) {
                enqueueNext()
            }

            while let (releaseId, result) = await group.next() {
                if Task.isCancelled {
                    group.cancelAll()
                    return
                }
                switch result {
                case .success(let fetched):
                    tracksByReleaseId[releaseId] = fetched
                    if !fetched.isEmpty {
                        releasesSinceLastEmit += 1
                        hasUnemittedTracks = true
                        let now = ContinuousClock.now
                        if releasesSinceLastEmit >= 4 || (now - lastEmitTime) >= .milliseconds(250) {
                            let merged = Self.mergeDiscographyTracks(
                                baseSongs: seedSongs,
                                releases: releases,
                                tracksByReleaseId: tracksByReleaseId
                            )
                            onBatch(filterSongsIfNeeded(merged))
                            releasesSinceLastEmit = 0
                            lastEmitTime = now
                            hasUnemittedTracks = false
                        }
                    }
                case .failure(let error):
                    if error is CancellationError {
                        group.cancelAll()
                        return
                    }
                    anyFailed = true
                }
                enqueueNext()
            }
        }

        guard !Task.isCancelled else { return filterSongsIfNeeded(seedSongs) }
        let finalUnfiltered = Self.mergeDiscographyTracks(
            baseSongs: seedSongs,
            releases: releases,
            tracksByReleaseId: tracksByReleaseId
        )
        let finalFiltered = filterSongsIfNeeded(finalUnfiltered)
        if hasUnemittedTracks {
            onBatch(finalFiltered)
        }
        if !anyFailed && !finalUnfiltered.isEmpty && allReleases.count <= Self.maxHydratedArtistReleases {
            if artistDiscographyCache.count >= Self.maxArtistDiscographyCache {
                artistDiscographyCache.removeAll()
            }
            artistDiscographyCache[browseId] = finalUnfiltered
        }
        return finalFiltered
    }
}
