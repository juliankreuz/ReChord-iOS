// SearchView — Loading skeletons, empty states, actions & search pipeline.
import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordNetwork
import ReChordDesignSystem
import SwiftUI

extension SearchView {
    // MARK: - Loading Skeleton & Empty States

    @ViewBuilder
    var loadingSkeletonBody: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                ForEach(0..<6, id: \.self) { idx in
                    HStack(spacing: 12) {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(colors.surfaceVariant)
                            .frame(width: 52, height: 52)
                        VStack(alignment: .leading, spacing: 8) {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(colors.surfaceVariant)
                                .frame(width: idx.isMultiple(of: 2) ? 180 : 140, height: 14)
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(colors.surfaceVariant.opacity(0.75))
                                .frame(width: idx.isMultiple(of: 2) ? 110 : 150, height: 11)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .redacted(reason: .placeholder)
                }
            }
            .padding(.top, 12)
        }
        .background(colors.background)
    }

    @ViewBuilder
    var noResultsBody: some View {
        let message: String = {
            switch scope {
            case .local:
                return ReChordL10n.format(
                    "search_library_no_results",
                    fallback: "Nothing in Local Music matches “%@”.",
                    trimmedQuery
                )
            case .addons:
                return ReChordL10n.format(
                    "search_addons_no_results",
                    fallback: "No addon has “%@”.",
                    trimmedQuery
                )
            case .youtube, .jiosaavn:
                return ReChordL10n.string("no_results", fallback: "No results")
            }
        }()
        emptyStatePrompt(symbol: "magnifyingglass", message: message)
    }

    @ViewBuilder
    var searchFailedBody: some View {
        VStack(spacing: 16) {
            Spacer(minLength: 48)
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(colors.onSurfaceVariant.opacity(0.6))
            Text(ReChordL10n.string("search_failed", fallback: "Couldn’t load results"))
                .font(.system(size: 15))
                .foregroundStyle(colors.onSurfaceVariant)
                .multilineTextAlignment(.center)
            Button {
                ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
                submitSearch(for: trimmedQuery, recordInHistory: false)
            } label: {
                Text(ReChordL10n.string("retry", fallback: "Retry"))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(colors.onBackground)
                    .padding(.horizontal, 22)
                    .frame(height: 38)
                    .background(Capsule().stroke(colors.outline, lineWidth: 1))
            }
            .buttonStyle(.plain)
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .background(colors.background)
    }

    @ViewBuilder
    func emptyStatePrompt(symbol: String, message: String) -> some View {
        VStack(spacing: 12) {
            Spacer(minLength: 48)
            Image(systemName: symbol)
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(colors.onSurfaceVariant.opacity(0.6))
            Text(message)
                .font(.system(size: 15))
                .foregroundStyle(colors.onSurfaceVariant)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 36)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Actions & Search Pipeline

    func scopeLabel(_ scope: OnlineMusicStore.SearchScope) -> String {
        switch scope {
        case .youtube: return ReChordL10n.string("search_source_youtube", fallback: "YouTube")
        case .jiosaavn: return "JioSaavn"
        case .addons: return ReChordL10n.string("search_source_addons", fallback: "Addons")
        case .local: return ReChordL10n.string("library", fallback: "Library")
        }
    }

    func filterLabel(_ filter: InnerTubeSearchFilter) -> String {
        switch filter {
        case .all: return ReChordL10n.string("all", fallback: "All")
        case .songs: return ReChordL10n.string("songs", fallback: "Songs")
        case .videos: return ReChordL10n.string("videos", fallback: "Videos")
        case .albums: return ReChordL10n.string("albums", fallback: "Albums")
        case .artists: return ReChordL10n.string("artists", fallback: "Artists")
        case .playlists: return ReChordL10n.string("playlists", fallback: "Playlists")
        case .library: return ReChordL10n.string("library", fallback: "Library")
        }
    }

    func collectionKindLabel(_ kind: BrowseCollectionKind) -> String {
        switch kind {
        case .artist: return ReChordL10n.string("artist", fallback: "Artist")
        case .album: return ReChordL10n.string("album", fallback: "Album")
        case .playlist: return ReChordL10n.string("playlist", fallback: "Playlist")
        case .other: return ReChordL10n.string("more", fallback: "More")
        }
    }

    func historyType(for kind: BrowseCollectionKind) -> SearchHistoryEntityType {
        switch kind {
        case .artist: return .artist
        case .album: return .album
        case .playlist, .other: return .playlist
        }
    }

    func reconcileActiveScope() {
        if !availableScopes.contains(scope) {
            scope = availableScopes.first ?? .local
        }
    }

    func clearQuery() {
        typeaheadGeneration &+= 1
        searchGeneration &+= 1
        typeaheadTask?.cancel()
        searchTask?.cancel()
        paginationTask?.cancel()
        query = ""
        lastSubmittedQuery = ""
        filter = .all
        typeahead = SearchTypeaheadResult()
        richResults = OnlineSearchResults()
        flatSongs = []
        isSearching = false
        isLoadingMore = false
        isLoadingTypeahead = false
        hasSubmittedCurrentQuery = false
        searchFailed = false
    }

    func handleHistoryTap(_ entry: SearchHistoryEntry) {
        ReChordHaptics.tap(enabled: player.settings.hapticFeedback)
        isSearchFocused = false
        switch entry.type {
        case .query:
            query = entry.query
            submitSearch(for: entry.query)
        case .song:
            if let song = entry.song {
                history.recordSong(song)
                player.playOneOff(song)
            } else {
                query = entry.title
                submitSearch(for: entry.title)
            }
        case .artist, .album, .playlist:
            if let browseId = entry.browseId, !browseId.isEmpty {
                let kind: BrowseCollectionKind = entry.type == .artist ? .artist : (entry.type == .album ? .album : .playlist)
                let col = BrowseCollection(
                    browseId: browseId,
                    title: entry.title,
                    subtitle: entry.subtitle,
                    thumbnailURL: entry.thumbnailURL.flatMap(URL.init(string:)),
                    kind: kind
                )
                history.recordBrowse(
                    type: entry.type,
                    browseId: browseId,
                    title: entry.title,
                    subtitle: entry.subtitle,
                    thumbnailURL: entry.thumbnailURL
                )
                navPath.append(col)
            } else {
                query = entry.title
                submitSearch(for: entry.title)
            }
        }
    }

    func openTopResult(_ item: BrowseItem) {
        isSearchFocused = false
        switch item {
        case .song(let song):
            history.recordSong(song)
            player.playOneOff(song)
        case .collection(let col):
            history.recordBrowse(
                type: historyType(for: col.kind),
                browseId: col.browseId,
                title: col.title,
                subtitle: col.subtitle,
                thumbnailURL: col.thumbnailURL?.absoluteString
            )
            navPath.append(col)
        }
    }

    func playTopResult(_ item: BrowseItem) {
        isSearchFocused = false
        switch item {
        case .song(let song):
            history.recordSong(song)
            player.playOneOff(song)
        case .collection(let col):
            history.recordBrowse(
                type: historyType(for: col.kind),
                browseId: col.browseId,
                title: col.title,
                subtitle: col.subtitle,
                thumbnailURL: col.thumbnailURL?.absoluteString
            )
            Task {
                if let page = try? await online.innerTube.browse(browseId: col.browseId) {
                    let tracks: [Song] = page.shelves.flatMap(\.items).compactMap { item in
                        if case .song(let s) = item { return s }
                        return nil
                    }
                    if !tracks.isEmpty {
                        player.playCollection(tracks, startIndex: 0)
                        return
                    }
                }
                navPath.append(col)
            }
        }
    }

    func secondaryTopResultAction(_ item: BrowseItem) {
        switch item {
        case .song(let song):
            if player.settings.appMode != .localOnly {
                playlistPickerSong = song
            } else {
                player.addToQueue(song)
            }
        case .collection(let col):
            openTopResult(.collection(col))
        }
    }

    func playCollectionResult(_ col: BrowseCollection, shuffle: Bool) {
        isSearchFocused = false
        history.recordBrowse(
            type: historyType(for: col.kind),
            browseId: col.browseId,
            title: col.title,
            subtitle: col.subtitle,
            thumbnailURL: col.thumbnailURL?.absoluteString
        )
        Task {
            if let page = try? await online.browseCollection(browseId: col.browseId) {
                let tracks: [Song] = page.shelves.flatMap(\.items).compactMap { item in
                    if case .song(let s) = item { return s }
                    return nil
                }
                if !tracks.isEmpty {
                    player.playCollection(tracks, startIndex: 0, shuffle: shuffle)
                    return
                }
            }
            navPath.append(col)
        }
    }

    func enqueueCollectionResult(_ col: BrowseCollection) {
        Task {
            if let page = try? await online.browseCollection(browseId: col.browseId) {
                let tracks: [Song] = page.shelves.flatMap(\.items).compactMap { item in
                    if case .song(let s) = item { return s }
                    return nil
                }
                for song in tracks {
                    player.addToQueue(song)
                }
            }
        }
    }

    func loadMoreResultsIfNeeded() {
        guard scope == .youtube,
              !isSearching,
              !isLoadingMore,
              let token = richResults.continuationToken,
              !token.isEmpty else { return }
        let generation = searchGeneration
        isLoadingMore = true
        paginationTask?.cancel()
        paginationTask = Task {
            defer {
                if searchGeneration == generation {
                    isLoadingMore = false
                }
            }
            if let more = try? await online.searchRichContinuation(token: token, includeVideos: filter == .videos),
               !Task.isCancelled,
               searchGeneration == generation {
                richResults = richResults.appending(more)
            }
        }
    }

    func handleQueryTyping(_ text: String) {
        typeaheadGeneration &+= 1
        searchGeneration &+= 1
        typeaheadTask?.cancel()
        searchTask?.cancel()
        paginationTask?.cancel()
        isSearching = false
        isLoadingMore = false
        isLoadingTypeahead = false
        hasSubmittedCurrentQuery = false
        searchFailed = false

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            filter = .all
            typeahead = SearchTypeaheadResult()
            richResults = OnlineSearchResults()
            flatSongs = []
            return
        }

        if scope == .local {
            flatSongs = filterLocalSongs(matching: trimmed)
            hasSubmittedCurrentQuery = true
            return
        }

        if scope == .youtube {
            let generation = typeaheadGeneration
            isLoadingTypeahead = true
            typeaheadTask = Task {
                defer {
                    if typeaheadGeneration == generation {
                        isLoadingTypeahead = false
                    }
                }
                try? await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled, typeaheadGeneration == generation else { return }
                let fetched = await online.searchTypeahead(for: trimmed)
                if !Task.isCancelled && typeaheadGeneration == generation {
                    typeahead = fetched
                }
            }
            return
        }

        // JioSaavn / Add-ons debounced live search (surfaces real errors)
        let activeScope = scope
        let generation = searchGeneration
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(420))
            guard !Task.isCancelled, searchGeneration == generation else { return }
            isSearching = true
            defer {
                if searchGeneration == generation {
                    isSearching = false
                }
            }
            do {
                let found = try await online.searchScopeChecked(query: trimmed, scope: activeScope)
                if !Task.isCancelled && searchGeneration == generation {
                    flatSongs = found
                    searchFailed = false
                    hasSubmittedCurrentQuery = true
                }
            } catch {
                if !Task.isCancelled && !(error is CancellationError) && searchGeneration == generation {
                    flatSongs = []
                    searchFailed = true
                    hasSubmittedCurrentQuery = true
                }
            }
        }
    }

    func submitSearch(for text: String, recordInHistory: Bool = true) {
        typeaheadGeneration &+= 1
        searchGeneration &+= 1
        typeaheadTask?.cancel()
        searchTask?.cancel()
        paginationTask?.cancel()
        isLoadingTypeahead = false
        isLoadingMore = false
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            clearQuery()
            return
        }
        lastSubmittedQuery = trimmed
        if query != trimmed {
            query = trimmed
        }
        searchFailed = false
        isSearchFocused = false

        if recordInHistory && scope != .local {
            history.recordQuery(trimmed)
        }

        if scope == .local {
            flatSongs = filterLocalSongs(matching: trimmed)
            isSearching = false
            hasSubmittedCurrentQuery = true
            return
        }

        let activeScope = scope
        let activeFilter = filter
        let generation = searchGeneration
        richResults = OnlineSearchResults()
        flatSongs = []
        isSearching = true
        hasSubmittedCurrentQuery = true
        searchTask = Task {
            defer {
                if searchGeneration == generation {
                    isSearching = false
                }
            }
            if activeScope == .youtube {
                do {
                    let found = try await online.searchRichChecked(query: trimmed, filter: activeFilter)
                    if !Task.isCancelled && searchGeneration == generation {
                        richResults = found
                        searchFailed = false
                    }
                } catch {
                    if !Task.isCancelled && !(error is CancellationError) && searchGeneration == generation {
                        richResults = OnlineSearchResults()
                        searchFailed = true
                    }
                }
            } else {
                do {
                    let found = try await online.searchScopeChecked(query: trimmed, scope: activeScope)
                    if !Task.isCancelled && searchGeneration == generation {
                        flatSongs = found
                        searchFailed = false
                    }
                } catch {
                    if !Task.isCancelled && !(error is CancellationError) && searchGeneration == generation {
                        flatSongs = []
                        searchFailed = true
                    }
                }
            }
        }
    }

    func filterLocalSongs(matching query: String) -> [Song] {
        let tokens = query
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return [] }
        return library.snapshot.songs.filter { song in
            tokens.allSatisfy { token in
                song.title.localizedCaseInsensitiveContains(token)
                    || song.artist.localizedCaseInsensitiveContains(token)
                    || (song.albumName?.localizedCaseInsensitiveContains(token) ?? false)
            }
        }
    }
}
