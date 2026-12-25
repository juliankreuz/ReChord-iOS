import Foundation
import ReChordCore

extension InnerTubeParser {
    // MARK: - Helpers

    static func extractSubjectBrowseId(from titleNode: Any?) -> String? {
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

    static func extractBrowseEndpoint(_ node: Any?) -> (browseId: String, params: String?)? {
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

    static func extractMoreEndpoint(from basicHeader: [String: Any]?) -> (browseId: String, params: String?)? {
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

    static func extractHeaderTitle(_ root: [String: Any]) -> String? {
        guard let header = root["header"] as? [String: Any] else { return nil }
        for renderer in header.values {
            if let dict = renderer as? [String: Any], let title = runsText(dict["title"]), !title.isEmpty {
                return title
            }
        }
        return nil
    }

    static func extractHeaderThumbnailURL(_ root: [String: Any]) -> URL? {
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

    static func extractShelfTitle(_ header: Any?) -> String? {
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

    static func flexColumnText(_ columns: [[String: Any]], index: Int) -> String? {
        guard columns.indices.contains(index),
              let renderer = columns[index]["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any] else {
            return nil
        }
        return runsText(renderer["text"])
    }

    static func fixedColumnText(_ item: [String: Any]) -> String? {
        guard let fixed = item["fixedColumns"] as? [[String: Any]],
              let first = fixed.first?["musicResponsiveListItemFixedColumnRenderer"] as? [String: Any] else {
            return nil
        }
        return runsText(first["text"])
    }

    static func runsText(_ obj: Any?) -> String? {
        guard let dict = obj as? [String: Any] else { return nil }
        if let simple = dict["simpleText"] as? String { return simple }
        guard let runs = dict["runs"] as? [[String: Any]] else { return nil }
        let joined = runs.compactMap { $0["text"] as? String }.joined()
        return joined.isEmpty ? nil : joined
    }

    static func extractDirectVideoId(from item: [String: Any]) -> String? {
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

    static func extractVideoId(from item: [String: Any]) -> String? {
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

    static func extractBrowseEndpoint(from item: [String: Any]) -> (browseId: String, pageType: String?)? {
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

    static func extractMPEDVideoId(from item: [String: Any]) -> String? {
        guard let browse = extractBrowseEndpoint(from: item),
              browse.browseId.hasPrefix("MPED") else {
            return nil
        }
        let suffix = String(browse.browseId.dropFirst(4))
        return suffix.isEmpty ? nil : suffix
    }

    static func extractBestThumbnailURL(_ node: Any?) -> URL? {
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

    static func extractFlexColumnBrowseRefs(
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

    static func inferCollectionKind(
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
}
