import Foundation
import ReChordCore

extension InnerTubeParser {
    // MARK: - Shelf Extraction

    static func collectShelves(
        in node: Any,
        fallbackArtist: String? = nil,
        albumHeaderYear: Int? = nil,
        into shelves: inout [BrowseShelf]
    ) {
        var didStampAlbumHeaderYear = false
        collectShelves(
            in: node,
            fallbackArtist: fallbackArtist,
            albumHeaderYear: albumHeaderYear,
            didStampAlbumHeaderYear: &didStampAlbumHeaderYear,
            into: &shelves
        )
    }

    private static func collectShelves(
        in node: Any,
        fallbackArtist: String?,
        albumHeaderYear: Int?,
        didStampAlbumHeaderYear: inout Bool,
        into shelves: inout [BrowseShelf]
    ) {
        guard let dict = node as? [String: Any] else {
            if let array = node as? [Any] {
                for element in array {
                    collectShelves(
                        in: element,
                        fallbackArtist: fallbackArtist,
                        albumHeaderYear: albumHeaderYear,
                        didStampAlbumHeaderYear: &didStampAlbumHeaderYear,
                        into: &shelves
                    )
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
            let rawItems = contents.compactMap { parseBrowseItemWithCredit($0, fallbackArtist: fallbackArtist) }
            let items: [BrowseItem]
            if let headerYear = albumHeaderYear,
               !didStampAlbumHeaderYear,
               rawItems.contains(where: { if case .song = $0 { return true }; return false }) {
                didStampAlbumHeaderYear = true
                let headerDate = String(format: "%04d", headerYear)
                items = rawItems.map { item in
                    guard case .song(let song) = item, song.year == nil && song.releaseDate == nil else {
                        return item
                    }
                    return .song(song.applyingTagUpdates(year: .some(headerYear), releaseDate: .some(headerDate)))
                }
            } else {
                items = rawItems
            }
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
                collectShelves(
                    in: nested,
                    fallbackArtist: fallbackArtist,
                    albumHeaderYear: albumHeaderYear,
                    didStampAlbumHeaderYear: &didStampAlbumHeaderYear,
                    into: &shelves
                )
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
            collectShelves(
                in: value,
                fallbackArtist: fallbackArtist,
                albumHeaderYear: albumHeaderYear,
                didStampAlbumHeaderYear: &didStampAlbumHeaderYear,
                into: &shelves
            )
        }
    }

    static func collectMoodGenreSections(in node: Any, into sections: inout [MoodGenreSection]) {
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

    static func inferShelfLayout(title: String, items: [BrowseItem], fromList: Bool) -> BrowseShelfLayout {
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

    static func collectLibraryItems(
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

    static func parseBrowseItem(_ element: Any) -> BrowseItem? {
        parseBrowseItemWithCredit(element, fallbackArtist: nil)
    }

    static func parseBrowseItemWithCredit(_ element: Any, fallbackArtist: String?) -> BrowseItem? {
        guard let dict = element as? [String: Any] else { return nil }
        if let listItem = dict["musicResponsiveListItemRenderer"] as? [String: Any] {
            return parseResponsiveListItem(listItem, fallbackArtist: fallbackArtist)
        }
        if let twoRow = dict["musicTwoRowItemRenderer"] as? [String: Any] {
            return parseTwoRowItem(twoRow, fallbackArtist: fallbackArtist)
        }
        return nil
    }

    static func parseResponsiveListItem(_ item: [String: Any], fallbackArtist: String? = nil) -> BrowseItem? {
        let flexColumns = item["flexColumns"] as? [[String: Any]] ?? []
        let title = flexColumnText(flexColumns, index: 0) ?? ""
        guard !title.isEmpty else { return nil }

        let subtitleRaw = flexColumnText(flexColumns, index: 1) ?? ""
        let subtitleParts = splitMetadataParts(subtitleRaw)
        let thumbURL = extractBestThumbnailURL(item["thumbnail"])
            ?? extractBestThumbnailURL(item["thumbnailRenderer"])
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

        let playlistItemData = item["playlistItemData"] as? [String: Any]
        let setVideoId = (playlistItemData?["playlistSetVideoId"] as? String)
            ?? (playlistItemData?["setVideoId"] as? String)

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
                setVideoId: setVideoId,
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
                setVideoId: setVideoId,
                sourceKind: .youtube,
                codecName: nil
            )
            return .song(song)
        }

        return nil
    }

    /// The artist a `musicCardShelfRenderer` is promoting (only when the card opens an artist page).
    static func cardShelfArtistCredit(_ card: [String: Any]) -> String? {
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

    static func parseTwoRowItem(_ item: [String: Any], fallbackArtist: String? = nil) -> BrowseItem? {
        guard let title = runsText(item["title"]), !title.isEmpty else { return nil }
        let subtitle = runsText(item["subtitle"]) ?? ""
        let thumbURL = extractBestThumbnailURL(item["thumbnailRenderer"])
            ?? extractBestThumbnailURL(item["thumbnail"])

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

    static func parseCardShelfTopItem(_ card: [String: Any], fallbackArtist: String? = nil) -> BrowseItem? {
        guard let title = runsText(card["title"]), !title.isEmpty else { return nil }
        let subtitle = runsText(card["subtitle"]) ?? ""
        let parts = splitMetadataParts(subtitle)
        let thumbURL = extractBestThumbnailURL(card["thumbnail"])
            ?? extractBestThumbnailURL(card["thumbnailRenderer"])
            ?? extractBestThumbnailURL((card["header"] as? [String: Any])?["thumbnail"])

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

    static func extractCardVideoId(from card: [String: Any]) -> String? {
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
}
