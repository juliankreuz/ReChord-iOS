import Foundation
import ReChordCore

extension InnerTubeParser {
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

    static func findFirstDictionary(forKey key: String, in node: Any) -> [String: Any]? {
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

    static func findFirstString(forKey key: String, in node: Any) -> String? {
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

    static func collectAccountItems(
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

    static func thumbnailsAreNotSquare(in node: Any?) -> Bool {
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

    static func extractMusicVideoType(in node: Any) -> String? {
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
            if let thumbOverlay = dict["musicItemThumbnailOverlayRenderer"] as? [String: Any],
               let type = extractMusicVideoType(in: thumbOverlay) {
                return type
            }
            if let content = dict["content"] as? [String: Any],
               let type = extractMusicVideoType(in: content) {
                return type
            }
            if let flex = dict["flexColumns"] as? [Any] {
                for col in flex {
                    if let type = extractMusicVideoType(in: col) {
                        return type
                    }
                }
            }
            if let flexRenderer = dict["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any],
               let type = extractMusicVideoType(in: flexRenderer) {
                return type
            }
            if let text = dict["text"] as? [String: Any],
               let type = extractMusicVideoType(in: text) {
                return type
            }
            if let runs = dict["runs"] as? [Any] {
                for run in runs {
                    if let type = extractMusicVideoType(in: run) {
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

    static func extractWatchConfigVideoType(from endpoint: [String: Any]) -> String? {
        guard let watch = endpoint["watchEndpoint"] as? [String: Any],
              let configs = watch["watchEndpointMusicSupportedConfigs"] as? [String: Any],
              let musicConfig = configs["watchEndpointMusicConfig"] as? [String: Any],
              let videoType = musicConfig["musicVideoType"] as? String,
              !videoType.isEmpty else {
            return nil
        }
        return videoType
    }

    static func collectWatchQueueSongs(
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

    static func parseWatchWrapper(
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

    static func parsePanelVideoRenderer(_ renderer: [String: Any]) -> Song? {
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

    static func extractWatchQueueContinuation(in node: Any) -> String? {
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
