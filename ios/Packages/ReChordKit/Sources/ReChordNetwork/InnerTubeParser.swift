// ReChordNetwork — Resilient recursive JSON parser for YouTube Music InnerTube responses.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import ReChordCore

public enum InnerTubeParser {

    /// Parses a `browse` or `search` JSON payload into normalized shelves and items.
    public static func parseBrowsePage(_ root: [String: Any]) -> BrowsePage {
        let pageArtist = extractPageHeaderArtistCredit(root)
        var shelves: [BrowseShelf] = []
        collectShelves(in: root, fallbackArtist: pageArtist, into: &shelves)

        let title = extractHeaderTitle(root)
        let headerThumbnailURL = extractHeaderThumbnailURL(root)
        let continuation = findFirstContinuationToken(in: root)
        return BrowsePage(
            title: title,
            shelves: shelves,
            continuationToken: continuation,
            headerThumbnailURL: headerThumbnailURL
        )
    }

    /// Parses carousel shelves attached to a browse page (for example an album's "Other versions" shelf
    /// or an artist's discography shelves), supporting both single-column and two-column browse responses.
    public static func parseBrowseSections(_ root: [String: Any]) -> [BrowseShelf] {
        let pageArtist = extractPageHeaderArtistCredit(root)
        var shelves: [BrowseShelf] = []
        collectCarouselShelves(in: root, fallbackArtist: pageArtist, into: &shelves)
        return shelves
    }

    private static func collectCarouselShelves(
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
                   case .song(let song) = item,
                   seenVideoIds.insert(song.videoId).inserted {
                    songs.append(song)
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

    // MARK: - Shelf Extraction

    private static func collectShelves(
        in node: Any,
        fallbackArtist: String? = nil,
        into shelves: inout [BrowseShelf]
    ) {
        guard let dict = node as? [String: Any] else {
            if let array = node as? [Any] {
                for element in array {
                    collectShelves(in: element, fallbackArtist: fallbackArtist, into: &shelves)
                }
            }
            return
        }

        if let carousel = dict["musicCarouselShelfRenderer"] as? [String: Any] {
            let header = carousel["header"] as? [String: Any]
            let basicHeader = header?["musicCarouselShelfBasicHeaderRenderer"] as? [String: Any]
            let title = extractShelfTitle(header) ?? "Recommended"
            let subtitle = runsText(basicHeader?["strapline"]) ?? ""
            let subjectBrowseId = extractSubjectBrowseId(from: basicHeader?["title"])
            let moreEndpoint = extractMoreEndpoint(from: basicHeader)
            let contents = carousel["contents"] as? [Any] ?? []
            let items = contents.compactMap { parseBrowseItemWithCredit($0, fallbackArtist: fallbackArtist) }
            let firstIsList = (contents.first as? [String: Any])?["musicResponsiveListItemRenderer"] != nil
            let layout = inferShelfLayout(title: title, items: items, fromList: firstIsList)
            if !items.isEmpty {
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

        if let listShelf = dict["musicShelfRenderer"] as? [String: Any] {
            let title = runsText(listShelf["title"]) ?? "Songs"
            let subjectBrowseId = extractSubjectBrowseId(from: listShelf["title"])
            let moreEndpoint = extractBrowseEndpoint(listShelf["bottomEndpoint"])
            let contents = listShelf["contents"] as? [Any] ?? []
            let items = contents.compactMap { parseBrowseItemWithCredit($0, fallbackArtist: fallbackArtist) }
            let layout = inferShelfLayout(title: title, items: items, fromList: true)
            if !items.isEmpty {
                shelves.append(BrowseShelf(
                    title: title,
                    items: items,
                    layout: layout,
                    subjectBrowseId: subjectBrowseId ?? moreEndpoint?.browseId,
                    moreBrowseId: moreEndpoint?.browseId,
                    moreParams: moreEndpoint?.params
                ))
            }
            return
        }

        if let playlistShelf = dict["musicPlaylistShelfRenderer"] as? [String: Any] {
            let contents = playlistShelf["contents"] as? [Any] ?? []
            let items = contents.compactMap { parseBrowseItemWithCredit($0, fallbackArtist: fallbackArtist) }
            if !items.isEmpty {
                shelves.append(BrowseShelf(title: "Tracks", items: items, layout: .list))
            }
            return
        }

        if let cardShelf = dict["musicCardShelfRenderer"] as? [String: Any] {
            let header = cardShelf["header"] as? [String: Any]
            let title = extractShelfTitle(header) ?? "Top Result"
            var items: [BrowseItem] = []
            if let topItem = parseCardShelfTopItem(cardShelf, fallbackArtist: fallbackArtist) {
                items.append(topItem)
            }
            let contents = cardShelf["contents"] as? [Any] ?? []
            // Rows inside an artist's promoted card often list only "Song • 4:30"; bill them to the card's artist.
            let cardArtist = cardShelfArtistCredit(cardShelf) ?? fallbackArtist
            items.append(contentsOf: contents.compactMap { parseBrowseItemWithCredit($0, fallbackArtist: cardArtist) })
            if !items.isEmpty {
                shelves.append(BrowseShelf(title: title, items: items, isTopCard: true))
            }
            return
        }

        if let itemSection = dict["itemSectionRenderer"] as? [String: Any] {
            let contents = itemSection["contents"] as? [Any] ?? []
            var directItems: [BrowseItem] = []
            var nestedElements: [Any] = []
            for element in contents {
                if let item = parseBrowseItemWithCredit(element, fallbackArtist: fallbackArtist) {
                    directItems.append(item)
                } else {
                    nestedElements.append(element)
                }
            }
            if !directItems.isEmpty {
                if let last = shelves.last, last.title == "Results" {
                    shelves[shelves.count - 1] = BrowseShelf(
                        id: last.id,
                        title: last.title,
                        items: last.items + directItems,
                        layout: last.layout
                    )
                } else {
                    shelves.append(BrowseShelf(title: "Results", items: directItems, layout: .list))
                }
            }
            for nested in nestedElements {
                collectShelves(in: nested, fallbackArtist: fallbackArtist, into: &shelves)
            }
            return
        }

        if let grid = dict["gridRenderer"] as? [String: Any] {
            let title = extractShelfTitle(grid["header"]) ?? "Library"
            let contents = grid["items"] as? [Any] ?? []
            let items = contents.compactMap { parseBrowseItemWithCredit($0, fallbackArtist: fallbackArtist) }
            if !items.isEmpty {
                shelves.append(BrowseShelf(title: title, items: items))
            }
            return
        }

        for value in dict.values {
            collectShelves(in: value, fallbackArtist: fallbackArtist, into: &shelves)
        }
    }

    private static func collectMoodGenreSections(in node: Any, into sections: inout [MoodGenreSection]) {
        guard let dict = node as? [String: Any] else {
            if let array = node as? [Any] {
                for element in array {
                    collectMoodGenreSections(in: element, into: &sections)
                }
            }
            return
        }

        if let grid = dict["gridRenderer"] as? [String: Any] {
            let title = extractShelfTitle(grid["header"]) ?? ""
            let rawItems = grid["items"] as? [Any] ?? []
            let parsedItems: [MoodGenreItem] = rawItems.compactMap { raw in
                guard let itemDict = raw as? [String: Any],
                      let button = itemDict["musicNavigationButtonRenderer"] as? [String: Any] else {
                    return nil
                }
                let clickEndpoint = (button["clickCommand"] as? [String: Any])?["browseEndpoint"] as? [String: Any]
                let navEndpoint = (button["navigationEndpoint"] as? [String: Any])?["browseEndpoint"] as? [String: Any]
                guard let endpoint = clickEndpoint ?? navEndpoint,
                      let browseId = endpoint["browseId"] as? String, !browseId.isEmpty,
                      let label = runsText(button["buttonText"]), !label.isEmpty else {
                    return nil
                }
                let params = endpoint["params"] as? String
                let solid = button["solid"] as? [String: Any]
                let stripeColor: UInt32?
                if let intVal = solid?["leftStripeColor"] as? Int64 {
                    stripeColor = UInt32(truncatingIfNeeded: intVal)
                } else if let strVal = solid?["leftStripeColor"] as? String, let parsed = UInt64(strVal) {
                    stripeColor = UInt32(truncatingIfNeeded: parsed)
                } else {
                    stripeColor = nil
                }
                return MoodGenreItem(
                    title: label,
                    browseId: browseId,
                    params: params,
                    stripeColorARGB: stripeColor
                )
            }
            if !title.isEmpty && !parsedItems.isEmpty {
                sections.append(MoodGenreSection(title: title, items: parsedItems))
            }
            return
        }

        for value in dict.values {
            collectMoodGenreSections(in: value, into: &sections)
        }
    }

    private static func inferShelfLayout(title: String, items: [BrowseItem], fromList: Bool) -> BrowseShelfLayout {
        let key = HomeSections.key(title: title)
        if key == HomeSections.recents || key == HomeSections.quickPicks || key == "feed:listen again" {
            return .list
        }
        let allSongs = !items.isEmpty && items.allSatisfy { item in
            if case .song = item { return true }
            return false
        }
        return (fromList && allSongs) ? .list : .carousel
    }

    private static func collectLibraryItems(
        in node: Any,
        seen: inout Set<String>,
        into items: inout [BrowseItem]
    ) {
        if let dict = node as? [String: Any] {
            if let listItem = dict["musicResponsiveListItemRenderer"] as? [String: Any] {
                if let parsed = parseResponsiveListItem(listItem), seen.insert(parsed.id).inserted {
                    items.append(parsed)
                }
                return
            }
            if let twoRow = dict["musicTwoRowItemRenderer"] as? [String: Any] {
                if let parsed = parseTwoRowItem(twoRow), seen.insert(parsed.id).inserted {
                    items.append(parsed)
                }
                return
            }
            for value in dict.values {
                collectLibraryItems(in: value, seen: &seen, into: &items)
            }
        } else if let array = node as? [Any] {
            for element in array {
                collectLibraryItems(in: element, seen: &seen, into: &items)
            }
        }
    }

    private static func parseBrowseItem(_ element: Any) -> BrowseItem? {
        parseBrowseItemWithCredit(element, fallbackArtist: nil)
    }

    private static func parseBrowseItemWithCredit(_ element: Any, fallbackArtist: String?) -> BrowseItem? {
        guard let dict = element as? [String: Any] else { return nil }
        if let listItem = dict["musicResponsiveListItemRenderer"] as? [String: Any] {
            return parseResponsiveListItem(listItem, fallbackArtist: fallbackArtist)
        }
        if let twoRow = dict["musicTwoRowItemRenderer"] as? [String: Any] {
            return parseTwoRowItem(twoRow, fallbackArtist: fallbackArtist)
        }
        return nil
    }

    private static func parseResponsiveListItem(_ item: [String: Any], fallbackArtist: String? = nil) -> BrowseItem? {
        let flexColumns = item["flexColumns"] as? [[String: Any]] ?? []
        let title = flexColumnText(flexColumns, index: 0) ?? ""
        guard !title.isEmpty else { return nil }

        let subtitleRaw = flexColumnText(flexColumns, index: 1) ?? ""
        let subtitleParts = splitMetadataParts(subtitleRaw)
        let thumbURL = extractBestThumbnailURL(item["thumbnail"])
        let isExplicit = hasExplicitBadge(item)

        func resolvedTrackMetadata() -> (artist: String, albumName: String?, refs: (artists: [ArtistRef], albumId: String?, albumTitle: String?), duration: Double?) {
            let duration = parseDurationText(subtitleParts.last) ?? parseDurationText(fixedColumnText(item))
            let refs = extractFlexColumnBrowseRefs(from: flexColumns)
            let secondaryRuns = flexColumnRuns(flexColumns, startingAt: 1)
            let runCredits = artistCreditsFromRuns(secondaryRuns)
            let knownAlbum = refs.albumTitle ?? runCredits.albumTitle
            var partsForArtist = subtitleParts
            if let knownAlbum, !knownAlbum.isEmpty,
               let albumIdx = partsForArtist.lastIndex(where: { $0.caseInsensitiveCompare(knownAlbum) == .orderedSame }) {
                partsForArtist.remove(at: albumIdx)
            }
            let (partArtist, partAlbum) = extractArtistAndAlbumFromParts(partsForArtist, fallbackArtist: fallbackArtist)
            let resolvedArtist: String
            if let linked = runCredits.artistDisplay, !linked.isEmpty {
                resolvedArtist = linked
            } else if !refs.artists.isEmpty {
                resolvedArtist = refs.artists.map(\.name).joined(separator: ", ")
            } else if let show = runCredits.showName, !show.isEmpty, partArtist == "Unknown Artist" {
                resolvedArtist = show
            } else {
                resolvedArtist = partArtist
            }
            return (resolvedArtist, knownAlbum ?? partAlbum, refs, duration)
        }

        // 1. Direct track identity (`playlistItemData.videoId` or `navigationEndpoint.watchEndpoint.videoId`)
        if let directVideoId = extractDirectVideoId(from: item) {
            let meta = resolvedTrackMetadata()
            let isVideo = detectIsVideo(in: item, subtitle: subtitleRaw)
            let song = Song(
                videoId: directVideoId,
                title: title,
                artist: meta.artist,
                thumbnailURL: thumbURL,
                durationSeconds: meta.duration,
                artistId: meta.refs.artists.first?.browseId,
                artists: meta.refs.artists,
                albumId: meta.refs.albumId,
                albumName: meta.albumName,
                isVideo: isVideo,
                isExplicit: isExplicit,
                sourceKind: .youtube,
                codecName: nil
            )
            return .song(song)
        }

        // 2. Collection browse target (`navigationEndpoint.browseEndpoint.browseId` except `MPED` podcast episodes)
        if let browse = extractBrowseEndpoint(from: item), !browse.browseId.hasPrefix("MPED") {
            let kind = inferCollectionKind(
                browseId: browse.browseId,
                subtitle: subtitleRaw,
                pageType: browse.pageType
            )
            return .collection(BrowseCollection(
                browseId: browse.browseId,
                title: title,
                subtitle: subtitleRaw,
                thumbnailURL: thumbURL,
                kind: kind
            ))
        }

        // 3. Fallback playable videoId (overlay play button, flex-column watchEndpoint, or `MPED<videoId>`)
        if let videoId = extractVideoId(from: item) ?? extractMPEDVideoId(from: item) {
            let meta = resolvedTrackMetadata()
            let isVideo = detectIsVideo(in: item, subtitle: subtitleRaw)
            let song = Song(
                videoId: videoId,
                title: title,
                artist: meta.artist,
                thumbnailURL: thumbURL,
                durationSeconds: meta.duration,
                artistId: meta.refs.artists.first?.browseId,
                artists: meta.refs.artists,
                albumId: meta.refs.albumId,
                albumName: meta.albumName,
                isVideo: isVideo,
                isExplicit: isExplicit,
                sourceKind: .youtube,
                codecName: nil
            )
            return .song(song)
        }

        return nil
    }

    /// The artist a `musicCardShelfRenderer` is promoting (only when the card opens an artist page).
    private static func cardShelfArtistCredit(_ card: [String: Any]) -> String? {
        guard let onTap = card["onTap"] as? [String: Any],
              let browse = onTap["browseEndpoint"] as? [String: Any],
              let config = (browse["browseEndpointContextSupportedConfigs"] as? [String: Any])?["browseEndpointContextMusicConfig"] as? [String: Any],
              let pageType = config["pageType"] as? String,
              pageType.contains("ARTIST"),
              let name = runsText(card["title"]), !name.isEmpty else {
            return nil
        }
        return name
    }

    private static func parseTwoRowItem(_ item: [String: Any], fallbackArtist: String? = nil) -> BrowseItem? {
        guard let title = runsText(item["title"]), !title.isEmpty else { return nil }
        let subtitle = runsText(item["subtitle"]) ?? ""
        let thumbURL = extractBestThumbnailURL(item["thumbnailRenderer"])

        // Check `navigationEndpoint.browseEndpoint.browseId` BEFORE overlay `watchEndpoint.videoId`
        // so album/playlist/artist cards with a play-button overlay are never misclassified as songs.
        if let browse = extractBrowseEndpoint(from: item), !browse.browseId.hasPrefix("MPED") {
            let kind = inferCollectionKind(
                browseId: browse.browseId,
                subtitle: subtitle,
                pageType: browse.pageType
            )
            return .collection(BrowseCollection(
                browseId: browse.browseId,
                title: title,
                subtitle: subtitle,
                thumbnailURL: thumbURL,
                kind: kind
            ))
        }

        if let videoId = extractVideoId(from: item) ?? extractMPEDVideoId(from: item) {
            let subRuns = extractRuns(from: item["subtitle"])
            let runCredits = artistCreditsFromRuns(subRuns)
            let parts = splitMetadataParts(subtitle)
            let (partArtist, partAlbum) = extractArtistAndAlbumFromParts(parts, fallbackArtist: fallbackArtist)
            let artist = runCredits.artistDisplay ?? (partArtist == "Unknown Artist" ? (runCredits.showName ?? partArtist) : partArtist)
            let isVideo = detectIsVideo(in: item, subtitle: subtitle)
            return .song(Song(
                videoId: videoId,
                title: title,
                artist: artist,
                thumbnailURL: thumbURL,
                artistId: runCredits.artistRefs.first?.browseId,
                artists: runCredits.artistRefs,
                albumId: runCredits.albumId,
                albumName: runCredits.albumTitle ?? partAlbum,
                isVideo: isVideo,
                isExplicit: hasExplicitBadge(item),
                sourceKind: .youtube,
                codecName: nil
            ))
        }

        return nil
    }

    private static func parseCardShelfTopItem(_ card: [String: Any], fallbackArtist: String? = nil) -> BrowseItem? {
        guard let title = runsText(card["title"]), !title.isEmpty else { return nil }
        let subtitle = runsText(card["subtitle"]) ?? ""
        let parts = splitMetadataParts(subtitle)
        let thumbURL = extractBestThumbnailURL(card["thumbnail"])

        if let videoId = extractCardVideoId(from: card) {
            let duration = parseDurationText(parts.last)
            let subRuns = extractRuns(from: card["subtitle"])
            let runCredits = artistCreditsFromRuns(subRuns)
            let (partArtist, partAlbum) = extractArtistAndAlbumFromParts(parts, fallbackArtist: fallbackArtist)
            let artist = runCredits.artistDisplay ?? (partArtist == "Unknown Artist" ? (runCredits.showName ?? partArtist) : partArtist)
            let isVideo = detectIsVideo(in: card, subtitle: subtitle)
            return .song(Song(
                videoId: videoId,
                title: title,
                artist: artist,
                thumbnailURL: thumbURL,
                durationSeconds: duration,
                artistId: runCredits.artistRefs.first?.browseId,
                artists: runCredits.artistRefs,
                albumId: runCredits.albumId,
                albumName: runCredits.albumTitle ?? partAlbum,
                isVideo: isVideo,
                isExplicit: hasExplicitBadge(card),
                sourceKind: .youtube,
                codecName: nil
            ))
        }

        if let onTap = card["onTap"] as? [String: Any],
           let browse = onTap["browseEndpoint"] as? [String: Any],
           let browseId = browse["browseId"] as? String, !browseId.isEmpty {
            let kind = inferCollectionKind(browseId: browseId, subtitle: subtitle)
            return .collection(BrowseCollection(
                browseId: browseId,
                title: title,
                subtitle: subtitle,
                thumbnailURL: thumbURL,
                kind: kind
            ))
        }

        return nil
    }

    private static func extractCardVideoId(from card: [String: Any]) -> String? {
        if let onTap = card["onTap"] as? [String: Any],
           let watch = onTap["watchEndpoint"] as? [String: Any],
           let vid = watch["videoId"] as? String, !vid.isEmpty {
            return vid
        }
        if let titleDict = card["title"] as? [String: Any],
           let runs = titleDict["runs"] as? [[String: Any]] {
            for run in runs {
                if let nav = run["navigationEndpoint"] as? [String: Any],
                   let watch = nav["watchEndpoint"] as? [String: Any],
                   let vid = watch["videoId"] as? String, !vid.isEmpty {
                    return vid
                }
            }
        }
        if let buttons = card["buttons"] as? [[String: Any]] {
            for button in buttons {
                if let renderer = button["buttonRenderer"] as? [String: Any],
                   let command = renderer["command"] as? [String: Any],
                   let watch = command["watchEndpoint"] as? [String: Any],
                   let vid = watch["videoId"] as? String, !vid.isEmpty {
                    return vid
                }
            }
        }
        return extractVideoId(from: card)
    }

    // MARK: - Helpers

    private static func extractSubjectBrowseId(from titleNode: Any?) -> String? {
        guard let dict = titleNode as? [String: Any],
              let runs = dict["runs"] as? [[String: Any]] else {
            return nil
        }
        for run in runs {
            if let nav = run["navigationEndpoint"] as? [String: Any],
               let browse = nav["browseEndpoint"] as? [String: Any],
               let browseId = browse["browseId"] as? String, !browseId.isEmpty {
                return browseId
            }
        }
        return nil
    }

    private static func extractBrowseEndpoint(_ node: Any?) -> (browseId: String, params: String?)? {
        guard let dict = node as? [String: Any] else { return nil }
        let browse = (dict["browseEndpoint"] as? [String: Any])
            ?? ((dict["navigationEndpoint"] as? [String: Any])?["browseEndpoint"] as? [String: Any])
            ?? ((dict["clickCommand"] as? [String: Any])?["browseEndpoint"] as? [String: Any])
        guard let browse,
              let browseId = browse["browseId"] as? String, !browseId.isEmpty else {
            return nil
        }
        return (browseId, browse["params"] as? String)
    }

    private static func extractMoreEndpoint(from basicHeader: [String: Any]?) -> (browseId: String, params: String?)? {
        guard let basicHeader else { return nil }
        if let more = basicHeader["moreContentButton"] as? [String: Any] {
            if let endpoint = extractBrowseEndpoint(more["buttonRenderer"]) { return endpoint }
            if let endpoint = extractBrowseEndpoint(more["musicMoreContentButtonRenderer"]) { return endpoint }
        }
        if let title = basicHeader["title"] as? [String: Any],
           let runs = title["runs"] as? [[String: Any]] {
            for run in runs {
                if let endpoint = extractBrowseEndpoint(run) { return endpoint }
            }
        }
        if let endIcons = basicHeader["endIcons"] as? [[String: Any]] {
            for icon in endIcons {
                if let endpoint = extractBrowseEndpoint(icon["musicNavigationButtonRenderer"]) { return endpoint }
            }
        }
        return extractBrowseEndpoint(basicHeader)
    }

    private static func extractHeaderTitle(_ root: [String: Any]) -> String? {
        guard let header = root["header"] as? [String: Any] else { return nil }
        for renderer in header.values {
            if let dict = renderer as? [String: Any], let title = runsText(dict["title"]), !title.isEmpty {
                return title
            }
        }
        return nil
    }

    private static func extractHeaderThumbnailURL(_ root: [String: Any]) -> URL? {
        if let header = root["header"] as? [String: Any] {
            for renderer in header.values {
                if let dict = renderer as? [String: Any] {
                    if let url = extractBestThumbnailURL(dict["thumbnail"]) {
                        return url
                    }
                    if let url = extractBestThumbnailURL(dict["foregroundThumbnail"]) {
                        return url
                    }
                }
            }
        }
        if let twoCol = findFirstDictionary(forKey: "twoColumnBrowseResultsRenderer", in: root) {
            if let header = findFirstDictionary(forKey: "musicResponsiveHeaderRenderer", in: twoCol) {
                if let url = extractBestThumbnailURL(header["thumbnail"]) {
                    return url
                }
                if let url = extractBestThumbnailURL(header["foregroundThumbnail"]) {
                    return url
                }
            }
            if let tabs = twoCol["tabs"] as? [[String: Any]] {
                for tab in tabs {
                    if let url = extractBestThumbnailURL(tab["tabRenderer"]) {
                        return url
                    }
                }
            }
        }
        return nil
    }

    private static func extractShelfTitle(_ header: Any?) -> String? {
        guard let dict = header as? [String: Any] else { return nil }
        if let basic = dict["musicCarouselShelfBasicHeaderRenderer"] as? [String: Any] {
            return runsText(basic["title"])
        }
        if let cardHeader = dict["musicCardShelfHeaderBasicRenderer"] as? [String: Any] {
            return runsText(cardHeader["title"])
        }
        if let gridHeader = dict["gridHeaderRenderer"] as? [String: Any] {
            return runsText(gridHeader["title"])
        }
        return runsText(dict["title"])
    }

    private static func flexColumnText(_ columns: [[String: Any]], index: Int) -> String? {
        guard columns.indices.contains(index),
              let renderer = columns[index]["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any] else {
            return nil
        }
        return runsText(renderer["text"])
    }

    private static func fixedColumnText(_ item: [String: Any]) -> String? {
        guard let fixed = item["fixedColumns"] as? [[String: Any]],
              let first = fixed.first?["musicResponsiveListItemFixedColumnRenderer"] as? [String: Any] else {
            return nil
        }
        return runsText(first["text"])
    }

    private static func runsText(_ obj: Any?) -> String? {
        guard let dict = obj as? [String: Any] else { return nil }
        if let simple = dict["simpleText"] as? String { return simple }
        guard let runs = dict["runs"] as? [[String: Any]] else { return nil }
        let joined = runs.compactMap { $0["text"] as? String }.joined()
        return joined.isEmpty ? nil : joined
    }

    private static func extractDirectVideoId(from item: [String: Any]) -> String? {
        if let playlistData = item["playlistItemData"] as? [String: Any],
           let vid = playlistData["videoId"] as? String, !vid.isEmpty {
            return vid
        }
        if let nav = item["navigationEndpoint"] as? [String: Any],
           let watch = nav["watchEndpoint"] as? [String: Any],
           let vid = watch["videoId"] as? String, !vid.isEmpty {
            return vid
        }
        return nil
    }

    private static func extractVideoId(from item: [String: Any]) -> String? {
        if let direct = extractDirectVideoId(from: item) {
            return direct
        }
        if let overlay = item["overlay"] as? [String: Any],
           let renderer = overlay["musicItemThumbnailOverlayRenderer"] as? [String: Any],
           let content = renderer["content"] as? [String: Any],
           let playBtn = content["musicPlayButtonRenderer"] as? [String: Any],
           let nav = playBtn["playNavigationEndpoint"] as? [String: Any],
           let watch = nav["watchEndpoint"] as? [String: Any],
           let vid = watch["videoId"] as? String, !vid.isEmpty {
            return vid
        }
        if let flexColumns = item["flexColumns"] as? [[String: Any]],
           let first = flexColumns.first?["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any],
           let text = first["text"] as? [String: Any],
           let runs = text["runs"] as? [[String: Any]] {
            for run in runs {
                if let nav = run["navigationEndpoint"] as? [String: Any],
                   let watch = nav["watchEndpoint"] as? [String: Any],
                   let vid = watch["videoId"] as? String, !vid.isEmpty {
                    return vid
                }
            }
        }
        return nil
    }

    private static func extractBrowseEndpoint(from item: [String: Any]) -> (browseId: String, pageType: String?)? {
        let endpoint: [String: Any]? = {
            if let nav = item["navigationEndpoint"] as? [String: Any],
               let browse = nav["browseEndpoint"] as? [String: Any] {
                return browse
            }
            if let titleDict = item["title"] as? [String: Any],
               let runs = titleDict["runs"] as? [[String: Any]] {
                for run in runs {
                    if let nav = run["navigationEndpoint"] as? [String: Any],
                       let browse = nav["browseEndpoint"] as? [String: Any] {
                        return browse
                    }
                }
            }
            return nil
        }()
        guard let browse = endpoint,
              let id = browse["browseId"] as? String, !id.isEmpty else {
            return nil
        }
        let supported = browse["browseEndpointContextSupportedConfigs"] as? [String: Any]
        let musicConfig = supported?["browseEndpointContextMusicConfig"] as? [String: Any]
        let pageType = musicConfig?["pageType"] as? String
        return (id, pageType)
    }

    private static func extractMPEDVideoId(from item: [String: Any]) -> String? {
        guard let browse = extractBrowseEndpoint(from: item),
              browse.browseId.hasPrefix("MPED") else {
            return nil
        }
        let suffix = String(browse.browseId.dropFirst(4))
        return suffix.isEmpty ? nil : suffix
    }

    private static func extractBestThumbnailURL(_ node: Any?) -> URL? {
        guard let dict = node as? [String: Any] else { return nil }
        if let thumbs = dict["thumbnails"] as? [[String: Any]] {
            let sorted = thumbs.sorted { ($0["width"] as? Int ?? 0) < ($1["width"] as? Int ?? 0) }
            if let raw = sorted.last?["url"] as? String {
                let normalized = raw.hasPrefix("//") ? "https:\(raw)" : raw
                return URL(string: normalized)
            }
        }
        for value in dict.values {
            if let url = extractBestThumbnailURL(value) {
                return url
            }
        }
        return nil
    }

    private static func extractFlexColumnBrowseRefs(
        from flexColumns: [[String: Any]]
    ) -> (artists: [ArtistRef], albumId: String?, albumTitle: String?) {
        var artists: [ArtistRef] = []
        var seenArtists: Set<String> = []
        var albumId: String?
        var albumTitle: String?

        for column in flexColumns.dropFirst() {
            guard let renderer = column["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any],
                  let textDict = renderer["text"] as? [String: Any],
                  let runs = textDict["runs"] as? [[String: Any]] else { continue }
            for run in runs {
                guard let label = run["text"] as? String, !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      let nav = run["navigationEndpoint"] as? [String: Any],
                      let browse = nav["browseEndpoint"] as? [String: Any],
                      let browseId = browse["browseId"] as? String, !browseId.isEmpty else { continue }
                let pageType = ((browse["browseEndpointContextSupportedConfigs"] as? [String: Any])?[
                    "browseEndpointContextMusicConfig"
                ] as? [String: Any])?["pageType"] as? String
                if pageType == "MUSIC_PAGE_TYPE_ALBUM" || browseId.hasPrefix("MPRE") || browseId.hasPrefix("OLAK") {
                    if albumId == nil {
                        albumId = browseId
                        albumTitle = label
                    }
                } else if pageType == "MUSIC_PAGE_TYPE_ARTIST"
                    || pageType == "MUSIC_PAGE_TYPE_USER_CHANNEL"
                    || pageType == "MUSIC_PAGE_TYPE_LIBRARY_ARTIST"
                    || browseId.hasPrefix("UC")
                    || browseId.hasPrefix("MPLA") {
                    if seenArtists.insert(browseId).inserted {
                        artists.append(ArtistRef(name: label, browseId: browseId))
                    }
                }
            }
        }
        return (artists, albumId, albumTitle)
    }

    private static func inferCollectionKind(
        browseId: String,
        subtitle: String,
        pageType: String? = nil
    ) -> BrowseCollectionKind {
        if let pageType {
            switch pageType {
            case "MUSIC_PAGE_TYPE_ALBUM":
                return .album
            case "MUSIC_PAGE_TYPE_ARTIST", "MUSIC_PAGE_TYPE_USER_CHANNEL", "MUSIC_PAGE_TYPE_LIBRARY_ARTIST":
                return .artist
            case "MUSIC_PAGE_TYPE_PLAYLIST":
                return .playlist
            case "MUSIC_PAGE_TYPE_PODCAST_SHOW_DETAIL_PAGE":
                return .other
            default:
                break
            }
        }
        if browseId.hasPrefix("MPRE") || browseId.hasPrefix("OLAK") || subtitle.localizedCaseInsensitiveContains("album") {
            return .album
        }
        if browseId.hasPrefix("UC") || browseId.hasPrefix("MPLA") || subtitle.localizedCaseInsensitiveContains("artist") {
            return .artist
        }
        if browseId.hasPrefix("VL") || browseId.hasPrefix("PL") || browseId.hasPrefix("RDCLAK") || browseId.hasPrefix("RDAMPL") || browseId == "LM" || subtitle.localizedCaseInsensitiveContains("playlist") {
            return .playlist
        }
        return .other
    }

    private struct RunCredits {
        let artistDisplay: String?
        let artistRefs: [ArtistRef]
        let albumId: String?
        let albumTitle: String?
        let showName: String?
    }

    private static let metadataTypeWords: Set<String> = [
        "song", "video", "single", "ep", "album", "podcast", "episode", "playlist",
    ]

    private static let tallyRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"^\s*\d[\d.,\s]*[kmb]?\s+(?:plays?|views?|listeners?|songs?|tracks?|episodes?|subscribers?|months?|years?|weeks?|days?|hours?|minutes?)\b"#,
        options: [.caseInsensitive]
    )

    private static let yearRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"^(?:19|20)\d{2}$"#,
        options: []
    )

    private static func isSeparatorText(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed == "•" || trimmed == "·" || trimmed == "|"
    }

    private static func splitMetadataParts(_ raw: String) -> [String] {
        raw
            .replacingOccurrences(of: " · ", with: " • ")
            .components(separatedBy: " • ")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func extractRuns(from node: Any?) -> [[String: Any]] {
        guard let dict = node as? [String: Any],
              let runs = dict["runs"] as? [[String: Any]] else {
            return []
        }
        return runs
    }

    private static func flexColumnRuns(_ flexColumns: [[String: Any]], startingAt startIndex: Int) -> [[String: Any]] {
        guard flexColumns.count > startIndex else { return [] }
        var out: [[String: Any]] = []
        for idx in startIndex..<flexColumns.count {
            if let renderer = flexColumns[idx]["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any] {
                let runs = extractRuns(from: renderer["text"])
                if !runs.isEmpty {
                    if !out.isEmpty {
                        out.append(["text": " • "])
                    }
                    out.append(contentsOf: runs)
                }
            }
        }
        return out
    }

    private static func runPageClassification(_ run: [String: Any]) -> (kind: String, browseId: String)? {
        guard let nav = run["navigationEndpoint"] as? [String: Any],
              let browse = nav["browseEndpoint"] as? [String: Any],
              let browseId = browse["browseId"] as? String, !browseId.isEmpty else {
            return nil
        }
        let pageType = ((browse["browseEndpointContextSupportedConfigs"] as? [String: Any])?[
            "browseEndpointContextMusicConfig"
        ] as? [String: Any])?["pageType"] as? String
        if pageType == "MUSIC_PAGE_TYPE_ALBUM" || browseId.hasPrefix("MPRE") || browseId.hasPrefix("OLAK") {
            return ("album", browseId)
        }
        if pageType == "MUSIC_PAGE_TYPE_ARTIST"
            || pageType == "MUSIC_PAGE_TYPE_USER_CHANNEL"
            || pageType == "MUSIC_PAGE_TYPE_LIBRARY_ARTIST"
            || browseId.hasPrefix("UC")
            || browseId.hasPrefix("MPLA") {
            return ("artist", browseId)
        }
        if pageType == "MUSIC_PAGE_TYPE_PODCAST_SHOW_DETAIL_PAGE" || browseId.hasPrefix("MPSPP") {
            return ("show", browseId)
        }
        return nil
    }

    /// Mirrors Android `InnertubeParser.artistNamesFromRuns` + `creditsOf`:
    /// captures linked artist runs AND any unlinked collaborator names sharing the same bullet group
    /// (e.g. `"Artist A, Unlinked Collaborator & Artist B • Album • 3:45"`).
    private static func artistCreditsFromRuns(_ runs: [[String: Any]]) -> RunCredits {
        guard !runs.isEmpty else {
            return RunCredits(artistDisplay: nil, artistRefs: [], albumId: nil, albumTitle: nil, showName: nil)
        }

        // Partition runs into bullet-delimited groups (` • ` / ` · `).
        var groups: [[[String: Any]]] = [[]]
        for run in runs {
            let text = (run["text"] as? String) ?? ""
            if isSeparatorText(text) {
                if !groups[groups.count - 1].isEmpty {
                    groups.append([])
                }
            } else {
                groups[groups.count - 1].append(run)
            }
        }

        var artistRefs: [ArtistRef] = []
        var seenArtistIds = Set<String>()
        var artistNames: [String] = []
        var seenNames = Set<String>()
        var albumId: String?
        var albumTitle: String?
        var showName: String?

        for group in groups {
            var groupHasArtistLink = false
            for run in group {
                let text = ((run["text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                if let cls = runPageClassification(run) {
                    switch cls.kind {
                    case "artist":
                        groupHasArtistLink = true
                        if seenArtistIds.insert(cls.browseId).inserted {
                            artistRefs.append(ArtistRef(name: text, browseId: cls.browseId))
                        }
                    case "album":
                        if albumId == nil {
                            albumId = cls.browseId
                            albumTitle = text
                        }
                    case "show":
                        if showName == nil {
                            showName = text
                        }
                    default:
                        break
                    }
                }
            }

            if groupHasArtistLink {
                for run in group {
                    let raw = (run["text"] as? String) ?? ""
                    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty || trimmed == "," || trimmed == "&" || trimmed == "and" { continue }
                    if let cls = runPageClassification(run) {
                        guard cls.kind == "artist" else { continue }
                        // Preserve linked artist names verbatim (e.g. "Simon & Garfunkel", "Earth, Wind & Fire", "10 Years").
                        let key = trimmed.lowercased()
                        if seenNames.insert(key).inserted {
                            artistNames.append(trimmed)
                        }
                        continue
                    }
                    // Split unlinked collaborator runs like ", Collaborator" or " & Collaborator" cleanly.
                    let pieces = trimmed
                        .components(separatedBy: CharacterSet(charactersIn: ",&"))
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty && !isNonArtistSegment($0) }
                    for piece in pieces {
                        let key = piece.lowercased()
                        if seenNames.insert(key).inserted {
                            artistNames.append(piece)
                        }
                    }
                }
            }
        }

        let display: String?
        if !artistNames.isEmpty {
            display = artistNames.joined(separator: ", ")
        } else if !artistRefs.isEmpty {
            display = artistRefs.map(\.name).joined(separator: ", ")
        } else {
            display = nil
        }

        return RunCredits(
            artistDisplay: display,
            artistRefs: artistRefs,
            albumId: albumId,
            albumTitle: albumTitle,
            showName: showName
        )
    }

    /// Extracts page-level artist fallback credit from Album/Single/EP or Artist page headers
    /// (mirrors Android `InnertubeParser.pageCredit`), so track rows that omit the artist column
    /// never display `"Unknown Artist"`.
    private static func extractPageHeaderArtistCredit(_ root: [String: Any]) -> String? {
        // 1. Artist pages (`musicImmersiveHeaderRenderer` / `musicVisualHeaderRenderer`): title IS the artist.
        let artistHeaderKeys = ["musicImmersiveHeaderRenderer", "musicVisualHeaderRenderer"]
        for key in artistHeaderKeys {
            if let header = findFirstDictionary(forKey: key, in: root),
               let name = runsText(header["title"])?.trimmingCharacters(in: .whitespacesAndNewlines),
               !name.isEmpty {
                return name
            }
        }

        // 2. Album / Single / EP detail headers (`straplineTextOne` or `subtitle` runs).
        // Never treat Playlist / Mix headers as track artist fallbacks (their strapline is the curator/owner).
        let releaseHeaderKeys = [
            "musicResponsiveHeaderRenderer",
            "musicDetailHeaderRenderer",
        ]
        for key in releaseHeaderKeys {
            guard let header = findFirstDictionary(forKey: key, in: root) else { continue }
            let subtitleParts = splitMetadataParts(runsText(header["subtitle"]) ?? "")
            let isPlaylistOrMixHeader = subtitleParts.contains { part in
                let lower = part.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                return lower == "playlist" || lower.hasSuffix(" playlist") || lower == "mix"
            }
            if isPlaylistOrMixHeader { continue }
            let candidateFields = ["straplineTextOne", "subtitle"]
            for field in candidateFields {
                let runs = extractRuns(from: header[field])
                if !runs.isEmpty {
                    let credits = artistCreditsFromRuns(runs)
                    if let display = credits.artistDisplay, !display.isEmpty {
                        return display
                    }
                    if field == "straplineTextOne" {
                        let parts = splitMetadataParts(runsText(header[field]) ?? "")
                        let filtered = parts.filter { !isNonArtistSegment($0) }
                        if let first = filtered.first, !first.isEmpty {
                            return first
                        }
                    }
                }
            }
        }
        return nil
    }

    private static func isNonArtistSegment(_ part: String) -> Bool {
        let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        let lower = trimmed.lowercased()
        if metadataTypeWords.contains(lower) { return true }
        if parseDurationText(trimmed) != nil { return true }
        if lower.contains("plays") || lower.contains("views") || lower.contains("listeners")
            || lower.contains("subscribers") || lower.contains("monthly audience") {
            return true
        }
        let range = NSRange(trimmed.startIndex..., in: trimmed)
        if let yearRegex, yearRegex.firstMatch(in: trimmed, options: [], range: range) != nil {
            return true
        }
        if let tallyRegex, tallyRegex.firstMatch(in: trimmed, options: [], range: range) != nil {
            return true
        }
        return false
    }

    private static func extractArtistFromParts(_ parts: [String], fallbackArtist: String? = nil) -> String {
        extractArtistAndAlbumFromParts(parts, fallbackArtist: fallbackArtist).artist
    }

    private static func extractArtistAndAlbumFromParts(
        _ parts: [String],
        fallbackArtist: String? = nil
    ) -> (artist: String, album: String?) {
        let filtered = parts.filter { !isNonArtistSegment($0) }
        let cleanFallback = fallbackArtist?.trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = filtered.first
            ?? (cleanFallback?.isEmpty == false ? cleanFallback : nil)
            ?? "Unknown Artist"
        let album = filtered.count >= 2 ? filtered[1] : nil
        return (artist, album)
    }

    public static func parseDurationText(_ text: String?) -> Double? {
        guard let text else { return nil }
        let rawParts = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":", omittingEmptySubsequences: false)
        guard rawParts.count == 2 || rawParts.count == 3 else { return nil }
        var values: [Double] = []
        values.reserveCapacity(rawParts.count)
        for part in rawParts {
            guard !part.isEmpty,
                  part.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let number = Double(part),
                  number.isFinite,
                  number >= 0 else {
                return nil
            }
            values.append(number)
        }
        let total: Double
        if values.count == 2 {
            total = values[0] * 60 + values[1]
        } else {
            total = values[0] * 3600 + values[1] * 60 + values[2]
        }
        guard total.isFinite, total >= 0, total <= 86_400 * 7 else { return nil }
        return total
    }

    private static func extractContinuationTokenFromItem(_ node: Any) -> String? {
        guard let dict = node as? [String: Any],
              let itemRenderer = dict["continuationItemRenderer"] as? [String: Any] else {
            return nil
        }
        return extractTokenFromContinuationEndpoint(itemRenderer["continuationEndpoint"])
    }

    private static func extractTokenFromContinuationEndpoint(_ endpointObj: Any?) -> String? {
        guard let endpoint = endpointObj as? [String: Any] else { return nil }
        if let command = endpoint["continuationCommand"] as? [String: Any],
           let token = command["token"] as? String, !token.isEmpty {
            return token
        }
        if let executor = endpoint["commandExecutorCommand"] as? [String: Any],
           let commands = executor["commands"] as? [[String: Any]] {
            for cmd in commands {
                if let cont = cmd["continuationCommand"] as? [String: Any],
                   let token = cont["token"] as? String, !token.isEmpty {
                    return token
                }
            }
        }
        return nil
    }

    private static func findFirstContinuationToken(in node: Any) -> String? {
        if let dict = node as? [String: Any] {
            if let next = dict["nextContinuationData"] as? [String: Any],
               let token = next["continuation"] as? String, !token.isEmpty {
                return token
            }
            if let itemRenderer = dict["continuationItemRenderer"] as? [String: Any],
               let token = extractTokenFromContinuationEndpoint(itemRenderer["continuationEndpoint"]) {
                return token
            }
            if let token = extractTokenFromContinuationEndpoint(dict["continuationEndpoint"]) {
                return token
            }
            for value in dict.values {
                if let token = findFirstContinuationToken(in: value) { return token }
            }
        } else if let array = node as? [Any] {
            for element in array {
                if let token = findFirstContinuationToken(in: element) { return token }
            }
        }
        return nil
    }

    private static func collectSuggestions(in node: Any, into out: inout [String]) {
        if let dict = node as? [String: Any] {
            if let renderer = dict["searchSuggestionRenderer"] as? [String: Any],
               let text = runsText(renderer["suggestion"]), !text.isEmpty {
                out.append(text)
                return
            }
            for value in dict.values {
                collectSuggestions(in: value, into: &out)
            }
        } else if let array = node as? [Any] {
            for element in array {
                collectSuggestions(in: element, into: &out)
            }
        }
    }

    private static func collectTypeahead(
        in node: Any,
        seenQueries: inout Set<String>,
        seenItems: inout Set<String>,
        queries: inout [String],
        items: inout [BrowseItem]
    ) {
        if let dict = node as? [String: Any] {
            if let renderer = dict["searchSuggestionRenderer"] as? [String: Any],
               let text = runsText(renderer["suggestion"])?.trimmingCharacters(in: .whitespacesAndNewlines),
               !text.isEmpty {
                if seenQueries.insert(text.lowercased()).inserted {
                    queries.append(text)
                }
                return
            }
            if let listItem = dict["musicResponsiveListItemRenderer"] as? [String: Any],
               let parsed = parseResponsiveListItem(listItem),
               seenItems.insert(parsed.id).inserted {
                items.append(parsed)
                return
            }
            for value in dict.values {
                collectTypeahead(
                    in: value,
                    seenQueries: &seenQueries,
                    seenItems: &seenItems,
                    queries: &queries,
                    items: &items
                )
            }
        } else if let array = node as? [Any] {
            for element in array {
                collectTypeahead(
                    in: element,
                    seenQueries: &seenQueries,
                    seenItems: &seenItems,
                    queries: &queries,
                    items: &items
                )
            }
        }
    }

    // MARK: - Account & Channel Switcher Parsing (Android InnertubeParser.kt Parity)

    /// Parses `youtubei/v1/account/account_menu` (`activeAccountHeaderRenderer`).
    public static func parseAccount(_ json: [String: Any]) -> YouTubeAccountInfo? {
        guard let header = findFirstDictionary(forKey: "activeAccountHeaderRenderer", in: json) else {
            return nil
        }
        let name = runsText(header["accountName"])?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let email = (
            runsText(header["email"]) ??
            runsText(header["channelHandle"]) ??
            ""
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        let avatarURL = extractBestThumbnailURL(header["accountPhoto"])
        guard !name.isEmpty || !email.isEmpty || avatarURL != nil else { return nil }
        return YouTubeAccountInfo(
            name: name.isEmpty ? email : name,
            email: email,
            avatarURL: avatarURL
        )
    }

    /// Parses `youtubei/v1/account/accounts_list` and `www.youtube.com/getAccountSwitcherEndpoint`
    /// (`accountItem` entries with `pageId` / `datasyncIdToken`), deduplicating by `pageId ?? dataSyncId`.
    public static func parseAccountChannels(_ json: [String: Any]) -> [YouTubeAccountChannel] {
        var out: [YouTubeAccountChannel] = []
        var seen: Set<String> = []
        collectAccountItems(in: json, seen: &seen, out: &out)
        return out
    }

    private static func findFirstDictionary(forKey key: String, in node: Any) -> [String: Any]? {
        if let dict = node as? [String: Any] {
            if let match = dict[key] as? [String: Any] {
                return match
            }
            for value in dict.values {
                if let match = findFirstDictionary(forKey: key, in: value) {
                    return match
                }
            }
        } else if let array = node as? [Any] {
            for element in array {
                if let match = findFirstDictionary(forKey: key, in: element) {
                    return match
                }
            }
        }
        return nil
    }

    private static func findFirstString(forKey key: String, in node: Any) -> String? {
        if let dict = node as? [String: Any] {
            if let raw = dict[key] as? String {
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
            for value in dict.values {
                if let match = findFirstString(forKey: key, in: value) {
                    return match
                }
            }
        } else if let array = node as? [Any] {
            for element in array {
                if let match = findFirstString(forKey: key, in: element) {
                    return match
                }
            }
        }
        return nil
    }

    private static func collectAccountItems(
        in node: Any,
        seen: inout Set<String>,
        out: inout [YouTubeAccountChannel]
    ) {
        if let dict = node as? [String: Any] {
            if let item = dict["accountItem"] as? [String: Any] {
                let name = runsText(item["accountName"])?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let pageId = findFirstString(forKey: "pageId", in: item)
                let rawSyncId = findFirstString(forKey: "datasyncIdToken", in: item)
                    ?? findFirstString(forKey: "dataSyncId", in: item)
                let dataSyncId = InnerTubeClient.normalizeDataSyncId(rawSyncId)

                let dedupeKey = pageId ?? dataSyncId
                if !name.isEmpty, let key = dedupeKey, seen.insert(key).inserted {
                    let subtitle = (
                        runsText(item["channelHandle"]) ??
                        runsText(item["accountByline"]) ??
                        ""
                    ).trimmingCharacters(in: .whitespacesAndNewlines)
                    let avatarURL = extractBestThumbnailURL(item["accountPhoto"])
                    let activeOnWeb = (item["isSelected"] as? Bool) == true
                    out.append(
                        YouTubeAccountChannel(
                            key: key,
                            name: name,
                            subtitle: subtitle,
                            avatarURL: avatarURL,
                            pageId: pageId,
                            dataSyncId: dataSyncId,
                            activeOnWeb: activeOnWeb
                        )
                    )
                }
            }
            for value in dict.values {
                collectAccountItems(in: value, seen: &seen, out: &out)
            }
        } else if let array = node as? [Any] {
            for element in array {
                collectAccountItems(in: element, seen: &seen, out: &out)
            }
        }
    }

    // MARK: - Watch Queue / Radio Parsing & Music-vs-Video Detection (Android InnertubeParser.kt Parity)

    /// Parses a YouTube Music `youtubei/v1/next` watch queue response (`RDAMVM` radio or playlist watch queue).
    /// When `preferAudio` is true (default), every `playlistPanelVideoWrapperRenderer` pair resolves to its
    /// `MUSIC_VIDEO_TYPE_ATV` (catalog song) counterpart instead of the `OMV`/`UGC` music video.
    public static func parseWatchQueue(
        _ root: [String: Any],
        preferAudio: Bool = true,
        preferVideo: Bool = false
    ) -> WatchQueuePage {
        var songs: [Song] = []
        var seenIds = Set<String>()
        collectWatchQueueSongs(
            in: root,
            preferAudio: preferAudio,
            preferVideo: preferVideo,
            seenIds: &seenIds,
            out: &songs
        )
        let continuation = extractWatchQueueContinuation(in: root)
        return WatchQueuePage(songs: songs, continuation: continuation)
    }

    /// Detects whether an InnerTube item represents a music video (`OMV`/`UGC`) rather than a catalog audio track (`ATV`).
    /// Matches Android `InnertubeParser.kt`: checks `watchEndpointMusicConfig.musicVideoType`
    /// first, then subtitle `"views"`/`"video"`, then non-square widescreen thumbnail aspect ratio
    /// (`width > height * 1.15`, excluding podcast episodes).
    public static func detectIsVideo(in item: [String: Any], subtitle: String) -> Bool {
        if let videoType = extractMusicVideoType(in: item) {
            if videoType == "MUSIC_VIDEO_TYPE_ATV" {
                return false
            }
            if videoType == "MUSIC_VIDEO_TYPE_OMV"
                || videoType == "MUSIC_VIDEO_TYPE_UGC"
                || videoType == "MUSIC_VIDEO_TYPE_OFFICIAL_SOURCE_MUSIC" {
                return true
            }
            if videoType == "MUSIC_VIDEO_TYPE_PODCAST_EPISODE" {
                return false
            }
        }
        let lowerSub = subtitle.lowercased()
        let parts = splitMetadataParts(lowerSub)
        if parts.contains(where: { $0 == "podcast" || $0 == "episode" }) || extractMPEDVideoId(from: item) != nil {
            return false
        }
        if parts.contains(where: { $0.contains("views") || $0 == "video" }) {
            return true
        }
        if thumbnailsAreNotSquare(in: item["thumbnail"] ?? item["thumbnailRenderer"]) {
            return true
        }
        return false
    }

    private static func thumbnailsAreNotSquare(in node: Any?) -> Bool {
        guard let dict = node as? [String: Any] else { return false }
        if let thumbs = dict["thumbnails"] as? [[String: Any]], !thumbs.isEmpty {
            let best = thumbs.max(by: { ($0["width"] as? Int ?? 0) < ($1["width"] as? Int ?? 0) })
            if let w = best?["width"] as? Int, let h = best?["height"] as? Int, w > 0, h > 0 {
                return Double(w) > Double(h) * 1.15
            }
            return false
        }
        for value in dict.values {
            if thumbnailsAreNotSquare(in: value) {
                return true
            }
        }
        return false
    }

    private static func extractMusicVideoType(in node: Any) -> String? {
        if let dict = node as? [String: Any] {
            if let direct = dict["musicVideoType"] as? String, !direct.isEmpty {
                return direct
            }
            // Check canonical watchEndpoint paths first to avoid walking unrelated menu endpoints
            if let nav = dict["navigationEndpoint"] as? [String: Any],
               let type = extractWatchConfigVideoType(from: nav) {
                return type
            }
            if let onTap = dict["onTap"] as? [String: Any],
               let type = extractWatchConfigVideoType(from: onTap) {
                return type
            }
            if let overlay = dict["overlay"] as? [String: Any],
               let type = extractMusicVideoType(in: overlay) {
                return type
            }
            if let flex = dict["flexColumns"] as? [Any] {
                for col in flex {
                    if let type = extractMusicVideoType(in: col) {
                        return type
                    }
                }
            }
            if let watch = dict["watchEndpoint"] as? [String: Any],
               let type = extractWatchConfigVideoType(from: ["watchEndpoint": watch]) {
                return type
            }
            if let playBtn = dict["musicPlayButtonRenderer"] as? [String: Any],
               let ep = playBtn["playNavigationEndpoint"] as? [String: Any],
               let type = extractWatchConfigVideoType(from: ep) {
                return type
            }
        } else if let array = node as? [Any] {
            for element in array {
                if let type = extractMusicVideoType(in: element) {
                    return type
                }
            }
        }
        return nil
    }

    private static func extractWatchConfigVideoType(from endpoint: [String: Any]) -> String? {
        guard let watch = endpoint["watchEndpoint"] as? [String: Any],
              let configs = watch["watchEndpointMusicSupportedConfigs"] as? [String: Any],
              let musicConfig = configs["watchEndpointMusicConfig"] as? [String: Any],
              let videoType = musicConfig["musicVideoType"] as? String,
              !videoType.isEmpty else {
            return nil
        }
        return videoType
    }

    private static func collectWatchQueueSongs(
        in node: Any,
        preferAudio: Bool,
        preferVideo: Bool,
        seenIds: inout Set<String>,
        out: inout [Song]
    ) {
        if let dict = node as? [String: Any] {
            if let wrapper = dict["playlistPanelVideoWrapperRenderer"] as? [String: Any] {
                if let song = parseWatchWrapper(wrapper, preferAudio: preferAudio, preferVideo: preferVideo),
                   seenIds.insert(song.videoId).inserted {
                    out.append(song)
                }
                return
            }
            if let panelVideo = dict["playlistPanelVideoRenderer"] as? [String: Any] {
                if let song = parsePanelVideoRenderer(panelVideo),
                   seenIds.insert(song.videoId).inserted {
                    out.append(song)
                }
                return
            }
            for value in dict.values {
                collectWatchQueueSongs(
                    in: value,
                    preferAudio: preferAudio,
                    preferVideo: preferVideo,
                    seenIds: &seenIds,
                    out: &out
                )
            }
        } else if let array = node as? [Any] {
            for element in array {
                collectWatchQueueSongs(
                    in: element,
                    preferAudio: preferAudio,
                    preferVideo: preferVideo,
                    seenIds: &seenIds,
                    out: &out
                )
            }
        }
    }

    private static func parseWatchWrapper(
        _ wrapper: [String: Any],
        preferAudio: Bool,
        preferVideo: Bool
    ) -> Song? {
        let primaryDict = (wrapper["primaryRenderer"] as? [String: Any])?["playlistPanelVideoRenderer"] as? [String: Any]
        let primary = primaryDict.flatMap(parsePanelVideoRenderer)

        var counterparts: [Song] = []
        if let list = wrapper["counterpart"] as? [[String: Any]] {
            for entry in list {
                if let cpRenderer = (entry["counterpartRenderer"] as? [String: Any])?["playlistPanelVideoRenderer"] as? [String: Any],
                   let cpSong = parsePanelVideoRenderer(cpRenderer) {
                    counterparts.append(cpSong)
                }
            }
        }

        if preferAudio {
            if let primary, !primary.isVideo { return primary }
            if let audioCounterpart = counterparts.first(where: { !$0.isVideo }) {
                return audioCounterpart
            }
            return primary ?? counterparts.first
        }

        if preferVideo {
            if let primary, primary.isVideo { return primary }
            if let videoCounterpart = counterparts.first(where: { $0.isVideo }) {
                return videoCounterpart
            }
            return primary ?? counterparts.first
        }

        return primary ?? counterparts.first
    }

    private static func parsePanelVideoRenderer(_ renderer: [String: Any]) -> Song? {
        let videoId = (renderer["videoId"] as? String)
            ?? ((renderer["navigationEndpoint"] as? [String: Any])?["watchEndpoint"] as? [String: Any])?["videoId"] as? String
        guard let videoId, !videoId.isEmpty else { return nil }
        guard let title = runsText(renderer["title"])?.trimmingCharacters(in: .whitespacesAndNewlines),
              !title.isEmpty else { return nil }

        let bylineNode = renderer["longBylineText"] ?? renderer["shortBylineText"]
        let longByline = runsText(bylineNode) ?? ""
        let bylineRuns = extractRuns(from: bylineNode)
        let runCredits = artistCreditsFromRuns(bylineRuns)
        let bylineParts = splitMetadataParts(longByline)
        let (partArtist, partAlbum) = extractArtistAndAlbumFromParts(bylineParts, fallbackArtist: nil)
        let artist = runCredits.artistDisplay ?? (partArtist == "Unknown Artist" ? (runCredits.showName ?? partArtist) : partArtist)
        let duration = parseDurationText(runsText(renderer["lengthText"]))
        let thumbURL = extractBestThumbnailURL(renderer["thumbnail"])
        let isVideo = detectIsVideo(in: renderer, subtitle: longByline)

        return Song(
            videoId: videoId,
            title: title,
            artist: artist,
            thumbnailURL: thumbURL,
            durationSeconds: duration,
            artistId: runCredits.artistRefs.first?.browseId,
            artists: runCredits.artistRefs,
            albumId: runCredits.albumId,
            albumName: runCredits.albumTitle ?? partAlbum,
            isVideo: isVideo,
            isExplicit: hasExplicitBadge(renderer),
            sourceKind: .youtube,
            codecName: nil
        )
    }

    /// Detects YouTube Music's `MUSIC_EXPLICIT_BADGE` inside `badges` or `subtitleBadges`.
    public static func hasExplicitBadge(_ item: [String: Any]) -> Bool {
        let badgeKeys = ["badges", "subtitleBadges"]
        for key in badgeKeys {
            guard let badges = item[key] as? [[String: Any]] else { continue }
            for badge in badges {
                if let inline = badge["musicInlineBadgeRenderer"] as? [String: Any] {
                    if let icon = inline["icon"] as? [String: Any],
                       let iconType = icon["iconType"] as? String,
                       iconType == "MUSIC_EXPLICIT_BADGE" {
                        return true
                    }
                    if let acc = inline["accessibilityData"] as? [String: Any],
                       let inner = acc["accessibilityData"] as? [String: Any],
                       let label = inner["label"] as? String,
                       label.caseInsensitiveCompare("Explicit") == .orderedSame {
                        return true
                    }
                }
            }
        }
        return false
    }

    private static func extractWatchQueueContinuation(in node: Any) -> String? {
        if let dict = node as? [String: Any] {
            if let radio = dict["nextRadioContinuationData"] as? [String: Any],
               let token = radio["continuation"] as? String, !token.isEmpty {
                return token
            }
            if let next = dict["nextContinuationData"] as? [String: Any],
               let token = next["continuation"] as? String, !token.isEmpty {
                return token
            }
            for value in dict.values {
                if let token = extractWatchQueueContinuation(in: value) {
                    return token
                }
            }
        } else if let array = node as? [Any] {
            for element in array {
                if let token = extractWatchQueueContinuation(in: element) {
                    return token
                }
            }
        }
        return nil
    }
}

/// Parsed page from YouTube Music `youtubei/v1/next` watch queue / radio response.
public struct WatchQueuePage: Sendable, Equatable {
    public let songs: [Song]
    public let continuation: String?

    public init(songs: [Song] = [], continuation: String? = nil) {
        self.songs = songs
        self.continuation = continuation
    }
}
