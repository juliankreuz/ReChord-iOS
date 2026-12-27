// ReChordNetwork — Resilient recursive JSON parser for YouTube Music InnerTube responses.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import ReChordCore

public enum InnerTubeParser {

    /// Parses a `browse` or `search` JSON payload into normalized shelves and items.
    /// For playlist pages (`musicPlaylistShelfRenderer`), strictly isolates the playlist track shelf
    /// from sibling `"Suggestions"` `musicShelfRenderer` items so suggested tracks never pollute
    /// playlist playback, track count, or reordering.
    public static func parseBrowsePage(_ root: [String: Any]) -> BrowsePage {
        let title = extractHeaderTitle(root)
        let headerThumbnailURL = extractHeaderThumbnailURL(root)
        let isOwnedPlaylist = parsePlaylistOwned(root)

        if findFirstDictionary(forKey: "musicPlaylistShelfRenderer", in: root) != nil {
            let playlist = parsePlaylistShelf(root)
            var shelves: [BrowseShelf] = []
            if !playlist.songs.isEmpty {
                shelves.append(BrowseShelf(title: "Tracks", items: playlist.songs.map { .song($0) }, layout: .list))
            }
            // Preserve any related carousel shelves (e.g. "Related playlists") without pulling song suggestions.
            let pageArtist = extractPageHeaderArtistCredit(root)
            var carouselShelves: [BrowseShelf] = []
            collectCarouselShelves(in: root, fallbackArtist: pageArtist, into: &carouselShelves)
            for shelf in carouselShelves {
                let collectionsOnly = shelf.items.filter {
                    if case .collection = $0 { return true }
                    return false
                }
                if !collectionsOnly.isEmpty {
                    shelves.append(BrowseShelf(
                        id: shelf.id,
                        title: shelf.title,
                        subtitle: shelf.subtitle,
                        items: collectionsOnly,
                        layout: shelf.layout,
                        subjectBrowseId: shelf.subjectBrowseId,
                        moreBrowseId: shelf.moreBrowseId,
                        moreParams: shelf.moreParams
                    ))
                }
            }
            return BrowsePage(
                title: title ?? playlist.title,
                shelves: shelves,
                continuationToken: playlist.continuationToken,
                headerThumbnailURL: headerThumbnailURL,
                isOwnedPlaylist: isOwnedPlaylist
            )
        }

        let pageArtist = extractPageHeaderArtistCredit(root)
        let headerYear = extractAlbumHeaderYear(root)
        var shelves: [BrowseShelf] = []
        collectShelves(in: root, fallbackArtist: pageArtist, into: &shelves)
        if let headerYear {
            let headerDate = String(format: "%04d", headerYear)
            shelves = shelves.map { shelf in
                let updatedItems = shelf.items.map { item -> BrowseItem in
                    guard case .song(let song) = item, song.year == nil && song.releaseDate == nil else {
                        return item
                    }
                    return .song(song.applyingTagUpdates(year: .some(headerYear), releaseDate: .some(headerDate)))
                }
                return BrowseShelf(
                    id: shelf.id,
                    title: shelf.title,
                    subtitle: shelf.subtitle,
                    items: updatedItems,
                    layout: shelf.layout,
                    subjectBrowseId: shelf.subjectBrowseId,
                    moreBrowseId: shelf.moreBrowseId,
                    moreParams: shelf.moreParams
                )
            }
        }

        let continuation = findFirstContinuationToken(in: root)
        return BrowsePage(
            title: title,
            shelves: shelves,
            continuationToken: continuation,
            headerThumbnailURL: headerThumbnailURL,
            isOwnedPlaylist: isOwnedPlaylist
        )
    }

    /// Detects whether a YouTube Music playlist browse payload belongs to the signed-in account
    /// (mirrors Android `InnertubeParser.parsePlaylistOwned`).
    /// Returns `true` when explicit playlist ownership/edit controls are present, `false` when it is a
    /// read-only playlist page, and `nil` for non-playlist pages.
    public static func parsePlaylistOwned(_ root: [String: Any]) -> Bool? {
        if findFirstDictionary(forKey: "musicEditablePlaylistDetailHeaderRenderer", in: root) != nil {
            return true
        }
        let hasPlaylistShelf = findFirstDictionary(forKey: "musicPlaylistShelfRenderer", in: root) != nil
        if containsStrictPlaylistOwnershipSignal(in: root, allowTrackRemoveSignal: hasPlaylistShelf) {
            return true
        }
        if hasPlaylistShelf {
            return false
        }
        return nil
    }

    /// Extracts a newly committed playlist cover URL from a `browse/edit_playlist` JSON response
    /// (`newHeader`, `playlistHeader`, or header replacement `actions`).
    public static func extractEditPlaylistCoverURL(_ root: [String: Any]) -> URL? {
        for key in ["newHeader", "playlistHeader", "header"] {
            if let section = root[key], let url = extractBestThumbnailURL(section) {
                return url
            }
        }
        if let actions = root["actions"] as? [[String: Any]] {
            for action in actions {
                if let url = extractBestThumbnailURL(action) {
                    return url
                }
            }
        }
        return nil
    }

    private static func containsStrictPlaylistOwnershipSignal(in node: Any, allowTrackRemoveSignal: Bool) -> Bool {
        if let dict = node as? [String: Any] {
            if dict["musicEditablePlaylistDetailHeaderRenderer"] != nil
                || dict["editableDetails"] != nil
                || dict["deletePlaylistEndpoint"] != nil
                || dict["playlistEditorEndpoint"] != nil {
                return true
            }
            if let action = dict["action"] as? String {
                if action == "ACTION_SET_PLAYLIST_NAME"
                    || action == "ACTION_SET_CUSTOM_THUMBNAIL"
                    || action == "ACTION_MOVE_VIDEO_BEFORE" {
                    return true
                }
                if allowTrackRemoveSignal && action == "ACTION_REMOVE_VIDEO" {
                    return true
                }
            }
            if let editEndpoint = dict["playlistEditEndpoint"] as? [String: Any],
               let actions = editEndpoint["actions"] as? [[String: Any]] {
                for act in actions {
                    if let action = act["action"] as? String {
                        if action == "ACTION_SET_PLAYLIST_NAME"
                            || action == "ACTION_SET_CUSTOM_THUMBNAIL"
                            || action == "ACTION_MOVE_VIDEO_BEFORE" {
                            return true
                        }
                        if allowTrackRemoveSignal && action == "ACTION_REMOVE_VIDEO" {
                            return true
                        }
                    }
                }
            }
            for child in dict.values {
                if containsStrictPlaylistOwnershipSignal(in: child, allowTrackRemoveSignal: allowTrackRemoveSignal) {
                    return true
                }
            }
        } else if let array = node as? [Any] {
            for element in array {
                if containsStrictPlaylistOwnershipSignal(in: element, allowTrackRemoveSignal: allowTrackRemoveSignal) {
                    return true
                }
            }
        }
        return false
    }

    /// Parses carousel shelves attached to a browse page (for example an album's "Other versions" shelf
    /// or an artist's discography shelves), supporting both single-column and two-column browse responses.
    public static func parseBrowseSections(_ root: [String: Any]) -> [BrowseShelf] {
        let pageArtist = extractPageHeaderArtistCredit(root)
        var shelves: [BrowseShelf] = []
        collectCarouselShelves(in: root, fallbackArtist: pageArtist, into: &shelves)
        return shelves
    }

    static func collectCarouselShelves(
        in node: Any,
        fallbackArtist: String?,
        into shelves: inout [BrowseShelf]
    ) {
        guard let dict = node as? [String: Any] else {
            if let array = node as? [Any] {
                for element in array {
                    collectCarouselShelves(in: element, fallbackArtist: fallbackArtist, into: &shelves)
                }
            }
            return
        }
        if let carousel = dict["musicCarouselShelfRenderer"] as? [String: Any] {
            let header = carousel["header"] as? [String: Any]
            let basicHeader = header?["musicCarouselShelfBasicHeaderRenderer"] as? [String: Any]
            let title = extractShelfTitle(header) ?? ""
            let subtitle = runsText(basicHeader?["strapline"]) ?? ""
            let subjectBrowseId = extractSubjectBrowseId(from: basicHeader?["title"])
            let moreEndpoint = extractMoreEndpoint(from: basicHeader)
            let contents = carousel["contents"] as? [Any] ?? []
            let items = contents.compactMap { parseBrowseItemWithCredit($0, fallbackArtist: fallbackArtist) }
            let firstIsList = (contents.first as? [String: Any])?["musicResponsiveListItemRenderer"] != nil
            let layout = inferShelfLayout(title: title, items: items, fromList: firstIsList)
            if !title.isEmpty && !items.isEmpty {
                shelves.append(BrowseShelf(
                    title: title,
                    subtitle: subtitle,
                    items: items,
                    layout: layout,
                    subjectBrowseId: subjectBrowseId ?? moreEndpoint?.browseId,
                    moreBrowseId: moreEndpoint?.browseId,
                    moreParams: moreEndpoint?.params
                ))
            }
            return
        }
        for key in dict.keys.sorted() {
            if let value = dict[key] {
                collectCarouselShelves(in: value, fallbackArtist: fallbackArtist, into: &shelves)
            }
        }
    }

    /// Parses a `FEmusic_home` continuation response (`continuationContents`) into shelves + next token.
    public static func parseHomeContinuation(_ root: [String: Any]) -> BrowsePage {
        var shelves: [BrowseShelf] = []
        collectShelves(in: root, fallbackArtist: nil, into: &shelves)
        let continuation = findFirstContinuationToken(in: root)
        return BrowsePage(title: nil, shelves: shelves, continuationToken: continuation)
    }

    /// Parses a YouTube Music Library feed page or continuation response (`FEmusic_liked_*`, `FEmusic_library_*`),
    /// walking both `musicTwoRowItemRenderer` and `musicResponsiveListItemRenderer` and deduplicating by item ID.
    public static func parseLibraryItemPage(_ root: [String: Any]) -> LibraryItemPage {
        var items: [BrowseItem] = []
        var seen = Set<String>()
        collectLibraryItems(in: root, seen: &seen, into: &items)
        let continuation = findFirstContinuationToken(in: root)
        return LibraryItemPage(items: items, continuationToken: continuation)
    }

    /// Parses a playlist shelf response (`VLLM` Liked Music or playlist continuation) strictly from
    /// `musicPlaylistShelfRenderer`, `musicPlaylistShelfContinuation`, or `appendContinuationItemsAction`,
    /// never merging sibling `"Suggestions"` `musicShelfRenderer` items.
    public static func parsePlaylistShelf(_ root: [String: Any]) -> PlaylistShelfPage {
        let title = extractHeaderTitle(root)
        let pageArtist = extractPageHeaderArtistCredit(root)
        var songs: [Song] = []
        var seenVideoIds = Set<String>()
        var continuation: String?

        func appendSongs(from elements: [Any]) {
            for element in elements {
                if let item = parseBrowseItemWithCredit(element, fallbackArtist: pageArtist),
                   case .song(let song) = item {
                    let dedupeKey = song.setVideoId ?? song.videoId
                    if seenVideoIds.insert(dedupeKey).inserted {
                        songs.append(song)
                    }
                } else if continuation == nil,
                          let token = extractContinuationTokenFromItem(element) {
                    continuation = token
                }
            }
        }

        if let playlistShelf = findFirstDictionary(forKey: "musicPlaylistShelfRenderer", in: root) {
            if let contents = playlistShelf["contents"] as? [Any] {
                appendSongs(from: contents)
            }
            if continuation == nil {
                continuation = findFirstContinuationToken(in: playlistShelf)
            }
        }

        if let playlistContinuation = findFirstDictionary(forKey: "musicPlaylistShelfContinuation", in: root) {
            if let contents = playlistContinuation["contents"] as? [Any] {
                appendSongs(from: contents)
            }
            if continuation == nil {
                continuation = findFirstContinuationToken(in: playlistContinuation)
            }
        }

        if let actions = root["onResponseReceivedActions"] as? [[String: Any]] {
            for action in actions {
                if let append = action["appendContinuationItemsAction"] as? [String: Any],
                   let contItems = append["continuationItems"] as? [Any] {
                    appendSongs(from: contItems)
                }
            }
        }

        return PlaylistShelfPage(title: title, songs: songs, continuationToken: continuation)
    }

    /// Parses `FEmusic_history` listening history into unique newest-first songs (mirrors Android `fetchHistory`).
    public static func parseHistorySongs(_ root: [String: Any], limit: Int = 20) -> [Song] {
        let page = parseBrowsePage(root)
        var seen: Set<String> = []
        var songs: [Song] = []
        for shelf in page.shelves {
            for item in shelf.items {
                if case .song(let song) = item, seen.insert(song.videoId).inserted {
                    songs.append(song)
                    if songs.count >= limit {
                        return songs
                    }
                }
            }
        }
        return songs
    }

    /// Parses `FEmusic_moods_and_genres` navigation button grids, dropping the duplicate "For you" shortcut section.
    public static func parseMoodAndGenres(_ root: [String: Any]) -> [MoodGenreSection] {
        var rawSections: [MoodGenreSection] = []
        collectMoodGenreSections(in: root, into: &rawSections)

        return rawSections.enumerated().compactMap { index, section in
            let laterKeys: Set<String> = Set(
                rawSections.dropFirst(index + 1).flatMap { later in
                    later.items.map { "\($0.browseId)|\($0.params ?? "")" }
                }
            )
            let isDuplicateShortcuts = section.items.contains {
                laterKeys.contains("\($0.browseId)|\($0.params ?? "")")
            }
            if isDuplicateShortcuts || section.title.caseInsensitiveCompare("For you") == .orderedSame {
                return nil
            }
            return section
        }
    }

    /// Parses `/music/get_search_suggestions` responses into plain query strings.
    public static func parseSearchSuggestions(_ root: [String: Any]) -> [String] {
        var results: [String] = []
        collectSuggestions(in: root, into: &results)
        return results
    }

    /// Parses `/music/get_search_suggestions` into both text completions and direct media entities.
    public static func parseSearchTypeahead(_ root: [String: Any]) -> SearchTypeaheadResult {
        var queries: [String] = []
        var items: [BrowseItem] = []
        var seenQueries: Set<String> = []
        var seenItems: Set<String> = []
        collectTypeahead(
            in: root,
            seenQueries: &seenQueries,
            seenItems: &seenItems,
            queries: &queries,
            items: &items
        )
        return SearchTypeaheadResult(queries: queries, items: items)
    }

    /// Parses a YouTube Music `/search` payload into Android-style structured results
    /// (`topResult` from `musicCardShelfRenderer` + deduplicated `songs`, `artists`, `albums`, `playlists`, `more` + `continuationToken`).
    /// Mirrors Android `InnertubeParser.parseSearchPage(response, includeVideos)`:
    /// when `includeVideos == false` (All / Songs tabs), music videos (`song.isVideo == true`) are excluded
    /// from both `topResult` and `songs` so video uploads never mix into audio queues.
    public static func parseSearchResults(
        _ root: [String: Any],
        includeVideos: Bool = false
    ) -> OnlineSearchResults {
        let page = parseBrowsePage(root)
        var topResult: BrowseItem?
        var songs: [Song] = []
        var artists: [BrowseCollection] = []
        var albums: [BrowseCollection] = []
        var playlists: [BrowseCollection] = []
        var more: [BrowseCollection] = []

        var seenSongs: Set<String> = []
        var seenArtists: Set<String> = []
        var seenAlbums: Set<String> = []
        var seenPlaylists: Set<String> = []
        var seenMore: Set<String> = []

        for shelf in page.shelves {
            let lowerTitle = shelf.title.lowercased()
            let isTopShelf = shelf.isTopCard || lowerTitle.contains("top result")
            let isVideoShelf = lowerTitle == "videos" || lowerTitle.contains("music video")
            if !includeVideos && isVideoShelf {
                continue
            }
            for (idx, item) in shelf.items.enumerated() {
                if isTopShelf && idx == 0 && topResult == nil {
                    if case .song(let topSong) = item, !includeVideos && topSong.isVideo {
                        continue
                    }
                    topResult = item
                    continue
                }
                switch item {
                case .song(let song):
                    if !includeVideos && song.isVideo {
                        continue
                    }
                    if seenSongs.insert(song.videoId).inserted {
                        songs.append(song)
                    }
                case .collection(let col):
                    let inferredKind: BrowseCollectionKind
                    if lowerTitle.contains("artist") {
                        inferredKind = .artist
                    } else if lowerTitle.contains("album") {
                        inferredKind = .album
                    } else if lowerTitle.contains("playlist") {
                        inferredKind = .playlist
                    } else if lowerTitle.contains("podcast") || lowerTitle.contains("profile") {
                        inferredKind = .other
                    } else {
                        inferredKind = col.kind
                    }
                    let normalized = col.kind == inferredKind
                        ? col
                        : BrowseCollection(
                            browseId: col.browseId,
                            title: col.title,
                            subtitle: col.subtitle,
                            thumbnailURL: col.thumbnailURL,
                            kind: inferredKind
                        )
                    switch inferredKind {
                    case .artist:
                        if seenArtists.insert(normalized.browseId).inserted { artists.append(normalized) }
                    case .album:
                        if seenAlbums.insert(normalized.browseId).inserted { albums.append(normalized) }
                    case .playlist:
                        if seenPlaylists.insert(normalized.browseId).inserted { playlists.append(normalized) }
                    case .other:
                        if seenMore.insert(normalized.browseId).inserted { more.append(normalized) }
                    }
                }
            }
        }

        // Remove topResult duplicate from its matching section if already featured in the Top Result card.
        if let topResult {
            switch topResult {
            case .song(let topSong):
                songs.removeAll { $0.videoId == topSong.videoId }
            case .collection(let topCol):
                switch topCol.kind {
                case .artist: artists.removeAll { $0.browseId == topCol.browseId }
                case .album: albums.removeAll { $0.browseId == topCol.browseId }
                case .playlist: playlists.removeAll { $0.browseId == topCol.browseId }
                case .other: more.removeAll { $0.browseId == topCol.browseId }
                }
            }
        }

        return OnlineSearchResults(
            topResult: topResult,
            songs: songs,
            artists: artists,
            albums: albums,
            playlists: playlists,
            more: more,
            continuationToken: page.continuationToken
        )
    }
}
