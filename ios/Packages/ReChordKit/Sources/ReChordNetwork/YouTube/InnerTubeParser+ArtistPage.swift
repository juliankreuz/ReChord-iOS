// ReChordNetwork — Dedicated YouTube Music Artist Page parser (Android InnertubeParser.parseArtistPage parity).
// Extracts Top Songs (non-video only), ordered discography/video/related carousels,
// subscriber count, monthly listeners, subscribe toggle state, description, and Radio/Shuffle targets.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import ReChordCore

extension InnerTubeParser {
    /// Parses a YouTube Music artist browse payload (`UC...` / `MPLA...`) into a structured `BrowsePage`
    /// with strict video isolation:
    /// - `topSongs`: non-video tracks from `musicShelfRenderer` (+ `moreSongsBrowseId`)
    /// - `shelves`: ordered `musicCarouselShelfRenderer` sections (`Albums`, `Singles & EPs`,
    ///   `Videos`, `Live performances`, `Featured on`, `Playlists by <artist>`, `Fans might also like`),
    ///   hardlocking videos strictly to video shelves
    /// - `description`, `subscriberCountText`, `monthlyListenerCount`, `subscriptionChannelId`,
    ///   `isSubscribed`, `radioPlaylistId`, `shufflePlaylistId`
    public static func parseArtistPage(_ root: [String: Any], browseId: String) -> BrowsePage {
        let headerRenderer = extractArtistHeaderRenderer(from: root)
        let title = runsText(headerRenderer?["title"]) ?? extractHeaderTitle(root)
        let headerThumbnailURL = extractBestThumbnailURL(headerRenderer?["thumbnail"])
            ?? extractBestThumbnailURL(headerRenderer?["foregroundThumbnail"])
            ?? extractHeaderThumbnailURL(root)

        var description = runsText(headerRenderer?["description"])
        var monthlyListenerCount = runsText(headerRenderer?["monthlyListenerCount"])
        let subscriptionInfo = extractArtistSubscriptionInfo(from: headerRenderer, fallbackChannelId: browseId)
        let radioPlaylistId = extractArtistButtonPlaylistId(from: headerRenderer?["startRadioButton"])
        let shufflePlaylistId = extractArtistButtonPlaylistId(from: headerRenderer?["playButton"])

        var topSongs: [Song] = []
        var seenTopSongIds: Set<String> = []
        var moreSongsBrowseId: String?
        var orderedShelves: [BrowseShelf] = []

        let sectionContents = extractArtistSectionContents(from: root)
        for entry in sectionContents {
            guard let dict = entry as? [String: Any] else { continue }

            // 1. Top Songs (`musicShelfRenderer`) — strictly non-video audio tracks!
            if let songShelf = dict["musicShelfRenderer"] as? [String: Any] {
                let rawShelfTitle = runsText(songShelf["title"]) ?? ""
                let normalizedTitle = rawShelfTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let isTopSongsShelf = !BrowseShelf.isVideoShelfTitle(rawShelfTitle)
                    && (normalizedTitle.isEmpty
                        || normalizedTitle == "songs"
                        || normalizedTitle == "top songs"
                        || topSongs.isEmpty)
                guard isTopSongsShelf else { continue }

                if moreSongsBrowseId == nil,
                   let bottomEndpoint = extractBrowseEndpoint(songShelf["bottomEndpoint"]) {
                    moreSongsBrowseId = bottomEndpoint.browseId
                }
                let rows = songShelf["contents"] as? [Any] ?? []
                for row in rows {
                    guard let parsed = parseBrowseItemWithCredit(row, fallbackArtist: title),
                          case .song(let song) = parsed,
                          !song.isVideo else {
                        continue
                    }
                    if seenTopSongIds.insert(song.videoId).inserted {
                        topSongs.append(song)
                    }
                }
                continue
            }

            // 2. Carousel shelves (`Albums`, `Singles & EPs`, `Videos`, `Live performances`,
            //    `Featured on`, `Playlists by <artist>`, `Fans might also like`)
            if let carousel = dict["musicCarouselShelfRenderer"] as? [String: Any] {
                let header = carousel["header"] as? [String: Any]
                let basicHeader = header?["musicCarouselShelfBasicHeaderRenderer"] as? [String: Any]
                let shelfTitle = extractShelfTitle(header) ?? ""
                let shelfSubtitle = runsText(basicHeader?["strapline"]) ?? ""
                let subjectBrowseId = extractSubjectBrowseId(from: basicHeader?["title"])
                let moreEndpoint = extractMoreEndpoint(from: basicHeader)
                let rawContents = carousel["contents"] as? [Any] ?? []
                let isDedicatedVideoShelf = BrowseShelf.isVideoShelfTitle(shelfTitle)

                let parsedItems: [BrowseItem] = rawContents.compactMap { raw in
                    guard let item = parseBrowseItemWithCredit(raw, fallbackArtist: title) else {
                        return nil
                    }
                    if isDedicatedVideoShelf {
                        if case .song(let song) = item, !song.isVideo {
                            return .song(markAsVideo(song))
                        }
                        return item
                    }
                    // Hardlock non-video artist carousels against video songs & video-compilation cards.
                    switch item {
                    case .song(let song):
                        return song.isVideo ? nil : item
                    case .collection(let col):
                        return BrowseShelf.isVideoCompilationCard(col) ? nil : item
                    }
                }

                if !shelfTitle.isEmpty, !parsedItems.isEmpty {
                    let shelf = BrowseShelf(
                        title: shelfTitle,
                        subtitle: shelfSubtitle,
                        items: parsedItems,
                        layout: .carousel,
                        subjectBrowseId: subjectBrowseId ?? moreEndpoint?.browseId,
                        moreBrowseId: moreEndpoint?.browseId,
                        moreParams: moreEndpoint?.params
                    )
                    orderedShelves.append(shelf)
                }
                continue
            }

            // 3. About the artist (`musicDescriptionShelfRenderer`)
            if let descShelf = dict["musicDescriptionShelfRenderer"] as? [String: Any] {
                if (description ?? "").isEmpty,
                   let text = runsText(descShelf["description"]), !text.isEmpty {
                    description = text
                }
                if (monthlyListenerCount ?? "").isEmpty,
                   let subheader = runsText(descShelf["subheader"]), !subheader.isEmpty,
                   subheader.localizedCaseInsensitiveContains("monthly") || subheader.localizedCaseInsensitiveContains("listener") {
                    monthlyListenerCount = subheader
                }
            }
        }

        // Fallback recursive scan if a variant response wraps shelves inside an unusual container.
        if orderedShelves.isEmpty && topSongs.isEmpty {
            let fallbackPage = parseBrowsePage(root)
            for shelf in fallbackPage.shelves {
                let lower = shelf.title.lowercased()
                if lower == "songs" || lower == "top songs" {
                    for item in shelf.items {
                        if case .song(let song) = item, !song.isVideo, seenTopSongIds.insert(song.videoId).inserted {
                            topSongs.append(song)
                        }
                    }
                    if moreSongsBrowseId == nil {
                        moreSongsBrowseId = shelf.moreBrowseId
                    }
                } else if let isolated = shelf.isolatingVideos() {
                    orderedShelves.append(isolated)
                }
            }
        }

        let cleanDescription = description?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanMonthly = monthlyListenerCount?.trimmingCharacters(in: .whitespacesAndNewlines)

        return BrowsePage(
            title: title,
            shelves: orderedShelves,
            continuationToken: findFirstContinuationToken(in: root),
            headerThumbnailURL: headerThumbnailURL,
            isOwnedPlaylist: nil,
            topSongs: topSongs,
            moreSongsBrowseId: moreSongsBrowseId,
            description: cleanDescription?.isEmpty == false ? cleanDescription : nil,
            subscriberCountText: subscriptionInfo.subscriberCountText,
            monthlyListenerCount: cleanMonthly?.isEmpty == false ? cleanMonthly : nil,
            subscriptionChannelId: subscriptionInfo.channelId,
            isSubscribed: subscriptionInfo.isSubscribed,
            radioPlaylistId: radioPlaylistId,
            shufflePlaylistId: shufflePlaylistId
        )
    }

    // MARK: - Private Artist Header Helpers

    private static func extractArtistHeaderRenderer(from root: [String: Any]) -> [String: Any]? {
        if let header = root["header"] as? [String: Any] {
            for key in [
                "musicImmersiveHeaderRenderer",
                "musicVisualHeaderRenderer",
                "musicDetailHeaderRenderer",
                "musicResponsiveHeaderRenderer",
            ] {
                if let dict = header[key] as? [String: Any] {
                    return dict
                }
            }
        }
        return findFirstDictionary(forKey: "musicImmersiveHeaderRenderer", in: root)
            ?? findFirstDictionary(forKey: "musicVisualHeaderRenderer", in: root)
    }

    private static func extractArtistSubscriptionInfo(
        from header: [String: Any]?,
        fallbackChannelId: String
    ) -> (subscriberCountText: String?, channelId: String?, isSubscribed: Bool?) {
        guard let header else { return (nil, nil, nil) }
        let subContainer = (header["subscriptionButton2"] as? [String: Any])
            ?? (header["subscriptionButton"] as? [String: Any])
        let subButton = (subContainer?["subscribeButtonRenderer"] as? [String: Any])
            ?? findFirstDictionary(forKey: "subscribeButtonRenderer", in: header)

        guard let subButton else {
            return (nil, fallbackChannelId.hasPrefix("UC") ? fallbackChannelId : nil, nil)
        }

        let rawSubText = runsText(subButton["longSubscriberCountText"])
            ?? runsText(subButton["subscriberCountText"])
            ?? runsText(subButton["shortSubscriberCountText"])
            ?? runsText(subButton["subscriberCountWithSubscribeText"])
        let cleanSubText = rawSubText?.trimmingCharacters(in: .whitespacesAndNewlines)

        let channelId = (subButton["channelId"] as? String)
            ?? (fallbackChannelId.hasPrefix("UC") ? fallbackChannelId : nil)
        let isSubscribed = subButton["subscribed"] as? Bool
        return (cleanSubText?.isEmpty == false ? cleanSubText : nil, channelId, isSubscribed)
    }

    private static func extractArtistButtonPlaylistId(from buttonNode: Any?) -> String? {
        guard let dict = buttonNode as? [String: Any] else { return nil }
        if let watch = findFirstDictionary(forKey: "watchEndpoint", in: dict),
           let playlistId = watch["playlistId"] as? String, !playlistId.isEmpty {
            return playlistId
        }
        if let watchPlaylist = findFirstDictionary(forKey: "watchPlaylistEndpoint", in: dict),
           let playlistId = watchPlaylist["playlistId"] as? String, !playlistId.isEmpty {
            return playlistId
        }
        return nil
    }

    private static func extractArtistSectionContents(from root: [String: Any]) -> [Any] {
        if let sectionList = findFirstDictionary(forKey: "sectionListRenderer", in: root),
           let contents = sectionList["contents"] as? [Any] {
            return contents
        }
        return []
    }

    private static func markAsVideo(_ song: Song) -> Song {
        Song(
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
            sourceKind: song.sourceKind,
            codecName: song.codecName,
            sampleRateHz: song.sampleRateHz,
            bitDepth: song.bitDepth,
            channelCount: song.channelCount,
            bitrateKbps: song.bitrateKbps,
            dateAdded: song.dateAdded
        )
    }
}
