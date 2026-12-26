// ReChordNetwork — Domain models for YouTube Music InnerTube, PlayerClient profiles, and resolved streams.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import ReChordCore

/// Identity of an InnerTube client used to mint and fetch googlevideo media URLs.
public struct PlayerClientProfile: Sendable, Equatable {
    public let clientName: String
    public let clientVersion: String
    public let clientId: String
    public let userAgent: String
    public let origin: String?
    public let osName: String?
    public let osVersion: String?
    public let deviceModel: String?

    public var referer: String? { origin.map { "\($0)/" } }

    public init(
        clientName: String,
        clientVersion: String,
        clientId: String,
        userAgent: String,
        origin: String? = nil,
        osName: String? = nil,
        osVersion: String? = nil,
        deviceModel: String? = nil
    ) {
        self.clientName = clientName
        self.clientVersion = clientVersion
        self.clientId = clientId
        self.userAgent = userAgent
        self.origin = origin
        self.osName = osName
        self.osVersion = osVersion
        self.deviceModel = deviceModel
    }

    /// HTTP headers the media request must send so googlevideo does not throttle or reject with 403.
    public func mediaHeaders() -> [String: String] {
        var headers: [String: String] = ["User-Agent": userAgent]
        if let origin { headers["Origin"] = origin }
        if let referer { headers["Referer"] = referer }
        return headers
    }

    public static let musicOrigin = "https://music.youtube.com"
    public static let youtubeOrigin = "https://www.youtube.com"

    public static let webUserAgent =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/141.0.0.0 Safari/537.36"

    public static let visionOS = PlayerClientProfile(
        clientName: "VISIONOS",
        clientVersion: "0.1",
        clientId: "101",
        userAgent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15",
        osName: "visionOS",
        osVersion: "1.0"
    )

    public static let ios = PlayerClientProfile(
        clientName: "IOS",
        clientVersion: "21.26.4",
        clientId: "5",
        userAgent: "com.google.ios.youtube/21.26.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)",
        osName: "iPhone",
        osVersion: "18.3.2.22D82",
        deviceModel: "iPhone16,2"
    )

    public static let iosRecent = PlayerClientProfile(
        clientName: "IOS",
        clientVersion: "21.29.1",
        clientId: "5",
        userAgent: "com.google.ios.youtube/21.29.1 (iPhone16,2; U; CPU iOS 18_5 like Mac OS X;)",
        osName: "iPhone",
        osVersion: "18.5.22F76",
        deviceModel: "iPhone16,2"
    )

    public static let androidVR = PlayerClientProfile(
        clientName: "ANDROID_VR",
        clientVersion: "1.65.10",
        clientId: "28",
        userAgent: "com.google.android.apps.youtube.vr.oculus/1.65.10 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip",
        osName: "Android",
        osVersion: "12L",
        deviceModel: "Quest 3"
    )

    public static let androidMusic = PlayerClientProfile(
        clientName: "ANDROID_MUSIC",
        clientVersion: "8.39.42",
        clientId: "21",
        userAgent: "com.google.android.apps.youtube.music/8.39.42 (Linux; U; Android 15; en_US; Pixel 9 Pro; Build/AP4A.250205.002) gzip",
        osName: "Android",
        osVersion: "15",
        deviceModel: "Pixel 9 Pro"
    )

    public static let webRemix = PlayerClientProfile(
        clientName: "WEB_REMIX",
        clientVersion: "1.20260707.12.00",
        clientId: "67",
        userAgent: webUserAgent,
        origin: musicOrigin
    )

    public static let web = PlayerClientProfile(
        clientName: "WEB",
        clientVersion: "2.20260708.00.00",
        clientId: "1",
        userAgent: webUserAgent,
        origin: youtubeOrigin
    )

    public static let tvHtml5 = PlayerClientProfile(
        clientName: "TVHTML5",
        clientVersion: "7.20260707.07.00",
        clientId: "7",
        userAgent: "Mozilla/5.0(SMART-TV; Linux; Tizen 4.0.0.2) AppleWebkit/605.1.15 (KHTML, like Gecko) SamsungBrowser/9.2 TV Safari/605.1.15",
        origin: youtubeOrigin
    )

    /// Infers the minting client from a googlevideo stream URL's `c` and `cver` query parameters.
    public static func forStreamURL(_ url: URL) -> PlayerClientProfile {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let name = components.queryItems?.first(where: { $0.name == "c" })?.value?.uppercased() else {
            return .ios
        }
        let version = components.queryItems?.first(where: { $0.name == "cver" })?.value
        if name == "VISIONOS" { return .visionOS }
        if name.hasPrefix("IOS") {
            return version == iosRecent.clientVersion ? .iosRecent : .ios
        }
        if name == "ANDROID_VR" { return .androidVR }
        if name == "ANDROID_MUSIC" { return .androidMusic }
        if name.hasPrefix("TVHTML5") { return .tvHtml5 }
        if name == "WEB_REMIX" { return .webRemix }
        if name.hasPrefix("WEB") || name == "MWEB" { return .web }
        return .ios
    }

    /// Recommended maximum HTTP Range chunk size for a googlevideo URL.
    public static func rangeBytesFor(_ url: URL) -> Int64 {
        let scheme = url.scheme?.lowercased() ?? ""
        guard scheme == "http" || scheme == "https" else {
            return Int64.max
        }
        guard let host = url.host?.lowercased(),
              host == "googlevideo.com" || host.hasSuffix(".googlevideo.com") else {
            return Int64.max
        }
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let name = components?.queryItems?.first(where: { $0.name == "c" })?.value?.uppercased()
        if name == "ANDROID_VR" || name?.hasPrefix("TVHTML5_SIMPLY") == true {
            return 512 * 1024
        }
        return 1024 * 1024
    }
}

/// Resolved playable stream returned by YouTube Music, JioSaavn, or an Open Add-on.
public struct ResolvedStream: Sendable, Equatable {
    public let url: URL
    public let headers: [String: String]
    public let mimeType: String
    public let codecName: String
    public let bitrateKbps: Int
    public let sampleRateHz: Int?
    public let bitDepth: Int?
    public let contentLength: Int64?
    public let expiresAt: Date
    public let sourceKind: TrackSourceKind
    public let sourceName: String?
    public let videoURL: URL?
    public let videoHeaders: [String: String]?
    /// Author/artist extracted from player `videoDetails.author` (with `" - Topic"` stripped) for metadata backfill.
    public let resolvedAuthor: String?
    /// Title extracted from player `videoDetails.title` for metadata backfill.
    public let resolvedTitle: String?
    /// Best artwork URL resolved alongside the stream (Qobuz, YouTube `videoDetails`, or Add-ons).
    public let resolvedArtworkURL: URL?

    public init(
        url: URL,
        headers: [String: String] = [:],
        mimeType: String = "audio/mp4",
        codecName: String = "AAC",
        bitrateKbps: Int = 128,
        sampleRateHz: Int? = nil,
        bitDepth: Int? = nil,
        contentLength: Int64? = nil,
        expiresAt: Date = Date().addingTimeInterval(3600),
        sourceKind: TrackSourceKind = .youtube,
        sourceName: String? = nil,
        videoURL: URL? = nil,
        videoHeaders: [String: String]? = nil,
        resolvedAuthor: String? = nil,
        resolvedTitle: String? = nil,
        resolvedArtworkURL: URL? = nil
    ) {
        self.url = url
        self.headers = headers
        self.mimeType = mimeType
        self.codecName = codecName
        self.bitrateKbps = bitrateKbps
        self.sampleRateHz = sampleRateHz
        self.bitDepth = bitDepth
        self.contentLength = contentLength
        self.expiresAt = expiresAt
        self.sourceKind = sourceKind
        self.sourceName = sourceName
        self.videoURL = videoURL
        self.videoHeaders = videoHeaders
        self.resolvedAuthor = resolvedAuthor
        self.resolvedTitle = resolvedTitle
        self.resolvedArtworkURL = resolvedArtworkURL
    }

    public var isExpired: Bool {
        Date() >= expiresAt
    }
}

/// Item displayed on Home, Explore, Library, and Detail shelves.
public enum BrowseItem: Sendable, Hashable, Identifiable {
    case song(Song)
    case collection(BrowseCollection)

    public var id: String {
        switch self {
        case .song(let song): return "song:\(song.id)"
        case .collection(let col): return "col:\(col.browseId)"
        }
    }

    public var title: String {
        switch self {
        case .song(let s): return s.title
        case .collection(let c): return c.title
        }
    }

    public var subtitle: String {
        switch self {
        case .song(let s): return s.artist
        case .collection(let c): return c.subtitle
        }
    }

    public var thumbnailURL: URL? {
        switch self {
        case .song(let s): return s.thumbnailURL
        case .collection(let c): return c.thumbnailURL
        }
    }

    public var isVideoItem: Bool {
        if case .song(let song) = self { return song.isVideo }
        return false
    }
}

public enum BrowseCollectionKind: String, Sendable, Hashable {
    case album
    case playlist
    case artist
    case other
}

public struct BrowseCollection: Sendable, Hashable, Identifiable {
    public var id: String { browseId }
    public let browseId: String
    public let title: String
    public let subtitle: String
    public let thumbnailURL: URL?
    public let kind: BrowseCollectionKind

    public init(
        browseId: String,
        title: String,
        subtitle: String,
        thumbnailURL: URL?,
        kind: BrowseCollectionKind
    ) {
        self.browseId = browseId
        self.title = title
        self.subtitle = subtitle
        self.thumbnailURL = thumbnailURL
        self.kind = kind
    }

    /// Extracts a 4-digit release year from `subtitle` (e.g. `"Album • 2024"` -> `2024`).
    public var releaseYear: Int? {
        let pattern = #"\b(19\d{2}|20\d{2})\b"#
        guard let range = subtitle.range(of: pattern, options: .regularExpression) else {
            return nil
        }
        return Int(subtitle[range])
    }
}

/// Layout style for a Home/Explore shelf (mirrors Android `ShelfLayout`).
public enum BrowseShelfLayout: String, Sendable, Hashable {
    /// Horizontal row of square album/playlist cards or circular artist cards.
    case carousel
    /// Horizontally-paged 4-rows-per-column compact track list (Recents, Quick picks, Listen again).
    case list
}

public struct BrowseShelf: Sendable, Hashable, Identifiable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let items: [BrowseItem]
    public let layout: BrowseShelfLayout
    public let subjectBrowseId: String?
    public let moreBrowseId: String?
    public let moreParams: String?
    public let isTopCard: Bool
    public let isDedicatedVideoShelf: Bool

    public init(
        id: String = UUID().uuidString,
        title: String,
        subtitle: String = "",
        items: [BrowseItem],
        layout: BrowseShelfLayout = .carousel,
        subjectBrowseId: String? = nil,
        moreBrowseId: String? = nil,
        moreParams: String? = nil,
        isTopCard: Bool = false,
        isDedicatedVideoShelf: Bool = false
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.items = items
        self.layout = layout
        self.subjectBrowseId = subjectBrowseId
        self.moreBrowseId = moreBrowseId
        self.moreParams = moreParams
        self.isTopCard = isTopCard
        self.isDedicatedVideoShelf = isDedicatedVideoShelf
    }

    /// Canonical `HomeSections` key for this shelf.
    public var sectionKey: String {
        HomeSections.key(title: title, moreBrowseId: moreBrowseId, moreParams: moreParams)
    }

    /// Single source of truth for titles that identify a dedicated video shelf across YouTube Music locales.
    public static func isVideoShelfTitle(_ title: String) -> Bool {
        let lower = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        let exactMatches: Set<String> = [
            "videos", "video", "vidéos", "vídeos", "filmy", "videolar",
            "видео", "動画", "동영상", "视频", "影片", "วิดีโอ", "סרטונים", "वीडियो",
            "live performances", "performances live", "actuaciones en directo",
            "apresentações ao vivo", "live-auftritte", "esibizioni dal vivo",
            "występy na żywo", "canlı performanslar", "выступления вживую",
            "ライブ パフォーマンス", "ライブパフォーマンス", "라이브 공연",
            "现场演出", "現場演出", "การแสดงสด", "הופעות חיות",
            "लाइव परफॉर्मेंस", "penampilan live", "biểu diễn trực tiếp",
        ]
        if exactMatches.contains(lower) {
            return true
        }
        let substrings = [
            "music video", "video chart", "recommended music video", "top music video",
            "live performance", "vidéos musicales", "vídeos musicales", "vídeos de música",
            "musikvideos", "video musicali", "teledyski", "müzik videoları",
            "клипы", "ミュージック ビデオ", "뮤직비디오", "音乐视频", "音樂影片",
        ]
        return substrings.contains { lower.contains($0) }
    }

    /// True when this shelf is a dedicated video shelf (`Videos`, `Live performances`, `Music videos`,
    /// `Video charts`, or a parser-verified Artist video carousel). Videos are strictly confined to these shelves
    /// and never mix into audio shelves.
    public var isVideoShelf: Bool {
        isDedicatedVideoShelf || Self.isVideoShelfTitle(title)
    }

    /// True when this shelf displays circular artist portraits (`Fans might also like`, `Artists`, `Subscriptions`).
    public var isArtistCardShelf: Bool {
        let lower = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.contains("fans might also like")
            || lower.contains("similar artists")
            || lower == "artists"
            || lower == "subscriptions" {
            return true
        }
        guard !items.isEmpty else { return false }
        return items.allSatisfy { item in
            if case .collection(let col) = item { return col.kind == .artist }
            return false
        }
    }

    /// Android `VIDEO_WORD` check (`\bvideos?\b`) identifying video-compilation browse cards
    /// (excluding plain playlists/albums/artists with standard `VL`/`PL`/`MPRE`/`UC` IDs).
    public static func isVideoCompilationCard(_ col: BrowseCollection) -> Bool {
        if col.browseId.hasPrefix("VL")
            || col.browseId.hasPrefix("PL")
            || col.browseId.hasPrefix("MPRE")
            || col.browseId.hasPrefix("UC")
            || col.browseId.hasPrefix("MPLA") {
            return false
        }
        let pattern = #"\bvideos?\b"#
        return col.title.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
            || col.subtitle.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Hardlocks video isolation: dedicated video shelves remain intact, while non-video shelves
    /// drop any `song.isVideo == true` items and video-compilation cards so videos never leak into audio shelves.
    public func isolatingVideos() -> BrowseShelf? {
        if isVideoShelf {
            return self
        }
        let kept = items.filter { item in
            switch item {
            case .song(let song):
                return !song.isVideo
            case .collection(let col):
                return !Self.isVideoCompilationCard(col)
            }
        }
        guard !kept.isEmpty else { return nil }
        if kept.count == items.count { return self }
        return BrowseShelf(
            id: id,
            title: title,
            subtitle: subtitle,
            items: kept,
            layout: layout,
            subjectBrowseId: subjectBrowseId,
            moreBrowseId: moreBrowseId,
            moreParams: moreParams,
            isTopCard: isTopCard
        )
    }

    /// Selects an artist's featured/latest `MPRE` release across their discography shelves,
    /// mirroring Android `List<HomeShelf>.topRelease()` (highest release year wins; ties preserve YouTube order).
    public static func topRelease(from shelves: [BrowseShelf]) -> BrowseCollection? {
        var best: BrowseCollection?
        var bestYear: Int = Int.min
        for shelf in shelves where !shelf.isVideoShelf {
            for item in shelf.items {
                guard case .collection(let col) = item,
                      col.browseId.hasPrefix("MPRE") else { continue }
                let year = col.releaseYear ?? Int.min + 1
                if best == nil || year > bestYear {
                    best = col
                    bestYear = year
                }
            }
        }
        return best
    }

    /// Whether this shelf is an artist- or album-specific spotlight shelf rather than a recurring Home category.
    public var isArtistOrAlbumShelf: Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if HomeSections.retainLegacyLabel(key: sectionKey, title: trimmed) { return false }
        if HomeSections.isSubjectBrowseId(subjectBrowseId) || HomeSections.isSubjectBrowseId(moreBrowseId) {
            return true
        }
        if items.contains(where: { item in
            if case .collection(let col) = item {
                return col.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    .caseInsensitiveCompare(trimmed) == .orderedSame
                    && HomeSections.isSubjectBrowseId(col.browseId)
            }
            return false
        }) {
            return true
        }
        let songs = items.compactMap { item -> Song? in
            if case .song(let s) = item { return s }
            return nil
        }
        guard !songs.isEmpty, songs.count == items.count else { return false }
        let allSameArtist = songs.allSatisfy { song in
            song.artist
                .components(separatedBy: CharacterSet(charactersIn: "•·"))
                .contains { $0.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(trimmed) == .orderedSame }
        }
        let allSameAlbum = songs.allSatisfy { song in
            song.albumName?.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(trimmed) == .orderedSame
        }
        return allSameArtist || allSameAlbum
    }

    public var isRecurringHomeShelf: Bool {
        if HomeSections.removed(title: title) || isArtistOrAlbumShelf { return false }
        return HomeSections.retainLegacyLabel(key: sectionKey, title: title) || items.count > 1
    }
}

public struct BrowsePage: Sendable, Equatable {
    public let title: String?
    public let shelves: [BrowseShelf]
    public let continuationToken: String?
    public let headerThumbnailURL: URL?
    /// True when the page's YouTube Music header/controls confirm the signed-in account owns/can edit this playlist,
    /// false when it is a read-only playlist, and nil for non-playlist pages.
    public let isOwnedPlaylist: Bool?
    /// Artist page non-video Top Songs (`musicShelfRenderer`).
    public let topSongs: [Song]
    /// Artist page "Show all" browseId for Top Songs.
    public let moreSongsBrowseId: String?
    /// Artist or album description ("About the artist").
    public let description: String?
    /// Artist subscriber count text (e.g. `"1.2M subscribers"` or `"1.2M"`).
    public let subscriberCountText: String?
    /// Artist monthly listener count text (e.g. `"42.1M monthly audience"` / `"18.5M monthly listeners"`).
    public let monthlyListenerCount: String?
    /// Artist channelId used by `subscription/subscribe` & `subscription/unsubscribe`.
    public let subscriptionChannelId: String?
    /// Whether the signed-in account is currently subscribed to this artist.
    public let isSubscribed: Bool?
    /// Watch playlistId for artist Radio (`startRadioButton`).
    public let radioPlaylistId: String?
    /// Watch playlistId for artist Shuffle (`playButton`).
    public let shufflePlaylistId: String?

    public init(
        title: String? = nil,
        shelves: [BrowseShelf] = [],
        continuationToken: String? = nil,
        headerThumbnailURL: URL? = nil,
        isOwnedPlaylist: Bool? = nil,
        topSongs: [Song] = [],
        moreSongsBrowseId: String? = nil,
        description: String? = nil,
        subscriberCountText: String? = nil,
        monthlyListenerCount: String? = nil,
        subscriptionChannelId: String? = nil,
        isSubscribed: Bool? = nil,
        radioPlaylistId: String? = nil,
        shufflePlaylistId: String? = nil
    ) {
        self.title = title
        self.shelves = shelves
        self.continuationToken = continuationToken
        self.headerThumbnailURL = headerThumbnailURL
        self.isOwnedPlaylist = isOwnedPlaylist
        self.topSongs = topSongs
        self.moreSongsBrowseId = moreSongsBrowseId
        self.description = description
        self.subscriberCountText = subscriberCountText
        self.monthlyListenerCount = monthlyListenerCount
        self.subscriptionChannelId = subscriptionChannelId
        self.isSubscribed = isSubscribed
        self.radioPlaylistId = radioPlaylistId
        self.shufflePlaylistId = shufflePlaylistId
    }

    /// Featured/newest `MPRE` release from this artist's discography shelves.
    public var topRelease: BrowseCollection? {
        BrowseShelf.topRelease(from: shelves)
    }
}

/// One parsed page from a YouTube Music Library feed (`FEmusic_liked_*`, `FEmusic_library_*`).
public struct LibraryItemPage: Sendable, Equatable {
    public let items: [BrowseItem]
    public let continuationToken: String?

    public init(items: [BrowseItem] = [], continuationToken: String? = nil) {
        self.items = items
        self.continuationToken = continuationToken
    }
}

/// One parsed page from a playlist shelf (`VLLM` Liked Music or playlist continuations),
/// strictly scoped to playlist track entries (excluding "Suggestions" shelves).
public struct PlaylistShelfPage: Sendable, Equatable {
    public let title: String?
    public let songs: [Song]
    public let continuationToken: String?

    public init(title: String? = nil, songs: [Song] = [], continuationToken: String? = nil) {
        self.title = title
        self.songs = songs
        self.continuationToken = continuationToken
    }
}

/// Complete synced YouTube Music Library result across all feeds (`VLLM`, Library Songs, Playlists, Albums, Artists, Subscriptions, Podcasts).
public struct LibraryFeedSyncResult: Sendable, Equatable {
    public let shelves: [BrowseShelf]
    public let likedSongs: [Song]
    public let librarySongs: [Song]
    public let likedContinuationToken: String?

    public init(
        shelves: [BrowseShelf] = [],
        likedSongs: [Song] = [],
        librarySongs: [Song] = [],
        likedContinuationToken: String? = nil
    ) {
        self.shelves = shelves
        self.likedSongs = likedSongs
        self.librarySongs = librarySongs
        self.likedContinuationToken = likedContinuationToken
    }
}

/// One Mood or Genre button from YouTube Music's `FEmusic_moods_and_genres` page.
public struct MoodGenreItem: Sendable, Hashable, Identifiable {
    public var id: String { "\(browseId):\(params ?? title)" }
    public let title: String
    public let browseId: String
    public let params: String?
    public let stripeColorARGB: UInt32?

    public init(
        title: String,
        browseId: String,
        params: String? = nil,
        stripeColorARGB: UInt32? = nil
    ) {
        self.title = title
        self.browseId = browseId
        self.params = params
        self.stripeColorARGB = stripeColorARGB
    }
}

/// A named group of Mood or Genre tiles (e.g. "Moods & moments", "Genres").
public struct MoodGenreSection: Sendable, Hashable, Identifiable {
    public var id: String { title }
    public let title: String
    public let items: [MoodGenreItem]

    public init(title: String, items: [MoodGenreItem]) {
        self.title = title
        self.items = items
    }
}

/// Arranges Home feed shelves using Android's `HomeSections.arrange` visibility and editorial ordering,
/// while hardlocking video isolation on all non-video shelves.
public enum HomeFeedArranger {
    public static func arrange(
        shelves: [BrowseShelf],
        overrides: [String: Bool],
        hideVideos: Bool = false
    ) -> [BrowseShelf] {
        var seenKeys: Set<String> = []
        let filtered: [BrowseShelf] = shelves.compactMap { shelf in
            if hideVideos && shelf.isVideoShelf {
                return nil
            }
            guard let isolated = shelf.isolatingVideos() else { return nil }
            guard isolated.isRecurringHomeShelf else { return nil }
            guard HomeSections.visible(isolated.sectionKey, overrides: overrides) else { return nil }
            let dedupeKey = "\(isolated.sectionKey)|\(isolated.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())"
            guard seenKeys.insert(dedupeKey).inserted else { return nil }
            return isolated
        }
        return filtered.sorted { lhs, rhs in
            HomeSections.editorialRank(for: lhs.sectionKey) < HomeSections.editorialRank(for: rhs.sectionKey)
        }
    }
}

/// Active signed-in YouTube Music account summary from `youtubei/v1/account/account_menu`.
public struct YouTubeAccountInfo: Sendable, Equatable, Hashable {
    public let name: String
    public let email: String
    public let avatarURL: URL?

    public init(name: String, email: String, avatarURL: URL? = nil) {
        self.name = name
        self.email = email
        self.avatarURL = avatarURL
    }
}

/// Personal or Brand YouTube channel selectable under a Google login (`accounts_list` / `getAccountSwitcherEndpoint`).
public struct YouTubeAccountChannel: Sendable, Equatable, Hashable, Identifiable {
    public var id: String { key }
    public let key: String
    public let name: String
    public let subtitle: String
    public let avatarURL: URL?
    public let pageId: String?
    public let dataSyncId: String?
    public let activeOnWeb: Bool

    public init(
        key: String,
        name: String,
        subtitle: String = "",
        avatarURL: URL? = nil,
        pageId: String? = nil,
        dataSyncId: String? = nil,
        activeOnWeb: Bool = false
    ) {
        self.key = key
        self.name = name
        self.subtitle = subtitle
        self.avatarURL = avatarURL
        self.pageId = pageId
        self.dataSyncId = dataSyncId
        self.activeOnWeb = activeOnWeb
    }
}

// MARK: - Search Filters & Rich Search Results (Android Models.kt Parity)

/// YouTube Music search category filter matching Android `SearchFilter`.
public enum InnerTubeSearchFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "All"
    case songs = "Songs"
    case videos = "Videos"
    case albums = "Albums"
    case artists = "Artists"
    case playlists = "Playlists"
    case library = "Library"

    public var id: String { rawValue }

    /// Exact InnerTube `params` token matching Android `Models.kt`.
    public var params: String? {
        switch self {
        case .all: return nil
        case .songs: return "EgWKAQIIAWoKEAkQChAFEAMQBA=="
        case .videos: return "EgWKAQIQAWoKEAkQChAFEAMQBA=="
        case .albums: return "EgWKAQIYAWoKEAkQChAFEAMQBA=="
        case .artists: return "EgWKAQIgAWoKEAkQChAFEAMQBA=="
        case .playlists: return "EgWKAQIoAWoKEAkQChAFEAMQBA=="
        case .library: return "agIYBA=="
        }
    }

    public static func available(signedIn: Bool) -> [InnerTubeSearchFilter] {
        signedIn ? allCases : allCases.filter { $0 != .library }
    }
}

/// Structured search results matching Android `SearchResult` (Top Result + categorized entities).
public struct OnlineSearchResults: Sendable, Equatable {
    public let topResult: BrowseItem?
    public let songs: [Song]
    public let artists: [BrowseCollection]
    public let albums: [BrowseCollection]
    public let playlists: [BrowseCollection]
    public let more: [BrowseCollection]
    public let continuationToken: String?

    public init(
        topResult: BrowseItem? = nil,
        songs: [Song] = [],
        artists: [BrowseCollection] = [],
        albums: [BrowseCollection] = [],
        playlists: [BrowseCollection] = [],
        more: [BrowseCollection] = [],
        continuationToken: String? = nil
    ) {
        self.topResult = topResult
        self.songs = songs
        self.artists = artists
        self.albums = albums
        self.playlists = playlists
        self.more = more
        self.continuationToken = continuationToken
    }

    public var isEmpty: Bool {
        topResult == nil && songs.isEmpty && artists.isEmpty && albums.isEmpty && playlists.isEmpty && more.isEmpty
    }

    /// Merges a continuation page onto this result set while preserving deduplication.
    public func appending(_ next: OnlineSearchResults) -> OnlineSearchResults {
        var mergedSongs = songs
        var seenSongIds = Set(songs.map(\.videoId))
        if case .song(let top) = topResult { seenSongIds.insert(top.videoId) }
        for song in next.songs where seenSongIds.insert(song.videoId).inserted {
            mergedSongs.append(song)
        }

        func mergeCollections(_ existing: [BrowseCollection], _ incoming: [BrowseCollection]) -> [BrowseCollection] {
            var out = existing
            var seen = Set(existing.map(\.browseId))
            if case .collection(let top) = topResult { seen.insert(top.browseId) }
            for col in incoming where seen.insert(col.browseId).inserted {
                out.append(col)
            }
            return out
        }

        return OnlineSearchResults(
            topResult: topResult ?? next.topResult,
            songs: mergedSongs,
            artists: mergeCollections(artists, next.artists),
            albums: mergeCollections(albums, next.albums),
            playlists: mergeCollections(playlists, next.playlists),
            more: mergeCollections(more, next.more),
            continuationToken: next.continuationToken
        )
    }
}

/// Live typeahead response containing text completions and playable/browsable media items.
public struct SearchTypeaheadResult: Sendable, Equatable {
    public let queries: [String]
    public let items: [BrowseItem]

    public init(queries: [String] = [], items: [BrowseItem] = []) {
        self.queries = queries
        self.items = items
    }

    public var isEmpty: Bool {
        queries.isEmpty && items.isEmpty
    }
}
