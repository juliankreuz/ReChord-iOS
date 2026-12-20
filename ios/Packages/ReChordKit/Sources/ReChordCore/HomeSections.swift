// ReChordCore — Android HomeSections.kt & TopPicks.kt parity models for the Home screen.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation

/// Canonical Home section identifiers, visibility defaults, and editorial ordering (mirrors Android `HomeSections.kt`).
public enum HomeSections {
    public static let carousel = "carousel"
    public static let continueListening = "continue"
    public static let release = "release"
    public static let song = "song"
    public static let artist = "artist"
    public static let recents = "recents"
    public static let explore = "explore"
    public static let radio = "radio"
    public static let quickPicks = "quick-picks"
    public static let moods = "moods"
    public static let topSongs = "top-songs"
    public static let trending = "trending"

    public static let cards: [String] = [continueListening, release, song, artist]
    public static let shelves: [String] = [recents, explore, radio, quickPicks, moods, topSongs, trending]

    public static let editorialOrder: [String] = [
        recents,
        quickPicks,
        "feed:mixed for you",
        "feed:your daily discover",
        "feed:fresh finds, old favorites",
        "feed:listen again",
        "feed:from your library",
        "feed:from the community",
    ]

    private static let removedTitles: Set<String> = [
        "music videos", "new music videos", "albums & singles", "new albums & singles",
        "albums and singles", "new albums and singles", "new releases", "bản phát hành mới", "最新リリース",
        "video âm nhạc", "video âm nhạc mới", "ミュージック ビデオ", "新しいミュージック ビデオ",
    ]

    private static let generalShelfTitles: Set<String> = [
        "recents", "recently played", "quick picks", "mixed for you", "your daily discover",
        "daily discover", "fresh finds, old favorites", "listen again", "from your library",
        "from the community", "forgotten favorites", "featured playlist", "featured playlists",
        "find your mood", "top songs", "trending",
    ]

    /// Default visibility mirrors Android: every section is visible except `top-songs` and `trending` unless opted in.
    public static func visible(_ key: String, overrides: [String: Bool]) -> Bool {
        overrides[key] ?? (key != topSongs && key != trending)
    }

    public static func removed(title: String) -> Bool {
        let normalized = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return removedTitles.contains(normalized)
            || normalized.contains(" - ")
            || normalized.contains(" – ")
            || normalized.contains(" — ")
    }

    public static func retainLegacyLabel(key: String, title: String) -> Bool {
        shelves.contains(key)
            || editorialOrder.contains(key)
            || generalShelfTitles.contains(title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    public static func key(title: String, moreBrowseId: String? = nil, moreParams: String? = nil) -> String {
        let normalized = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch normalized {
        case "recents", "recently played", "gần đây", "nghe gần đây", "最近", "最近再生した曲":
            return recents
        case "quick picks", "lựa chọn nhanh", "chọn nhanh đài phát", "クイック ミックス":
            return quickPicks
        case "top songs", "bài hát hàng đầu", "人気の曲", "トップ ソング":
            return topSongs
        case "trending", "thịnh hành", "đang thịnh hành", "急上昇":
            return trending
        case "mixed for you", "dành riêng cho bạn", "ミックス":
            return "feed:mixed for you"
        case "listen again", "nghe lại", "もう一度聴く":
            return "feed:listen again"
        case "from your library", "từ thư viện của bạn", "ライブラリから":
            return "feed:from your library"
        default:
            if let moreBrowseId, !moreBrowseId.isEmpty {
                return "feed:\(moreBrowseId):\(moreParams ?? "")"
            }
            return "feed:\(normalized)"
        }
    }

    public static func editorialRank(for key: String) -> Int {
        editorialOrder.firstIndex(of: key) ?? editorialOrder.count
    }

    public static func isSubjectBrowseId(_ id: String?) -> Bool {
        guard let id, !id.isEmpty else { return false }
        return id.hasPrefix("UC") || id.hasPrefix("MPRE") || id.hasPrefix("OLAK5uy")
    }
}

/// Kind of featured card shown in Home's Top Picks carousel (mirrors Android `TopPickKind`).
public enum TopPickKind: String, Codable, Sendable, Hashable {
    case continueListening
    case relatedSong
    case latestRelease
    case artistAndSimilar
    case rediscoverLiked
}

/// One card in Home's Featured / Top Picks carousel (mirrors Android `TopPick`).
public struct TopPick: Sendable, Hashable, Identifiable {
    public let id: String
    public let kind: TopPickKind
    public let eyebrow: String
    public let title: String
    public let subtitle: String
    public let thumbnailURL: URL?
    public let browseId: String?
    public let songs: [Song]
    public let isArtistCollection: Bool

    public init(
        id: String,
        kind: TopPickKind,
        eyebrow: String,
        title: String,
        subtitle: String,
        thumbnailURL: URL?,
        browseId: String? = nil,
        songs: [Song] = [],
        isArtistCollection: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.eyebrow = eyebrow
        self.title = title
        self.subtitle = subtitle
        self.thumbnailURL = thumbnailURL
        self.browseId = browseId
        self.songs = songs
        self.isArtistCollection = isArtistCollection
    }
}

/// Curated "Find Your Mood" stations & Moods and Activities categories (mirrors Android `TopPickMood`).
public enum TopPickMood: String, CaseIterable, Codable, Sendable, Hashable, Identifiable {
    // 7 Core "Find Your Mood" stations
    case energy
    case relax
    case feelingBlue
    case feelGood
    case focus
    case heartbreak
    case love

    // 21 Moods & Activities
    case afterHours
    case aloneTime
    case chill
    case commuting
    case eatingCooking
    case evening
    case fitness
    case gaming
    case home
    case morning
    case motivation
    case outdoors
    case party
    case sleep
    case social
    case sports
    case summertime
    case holiday
    case weekend
    case wellbeing
    case work

    public static let categoryBrowseId = "FEmusic_moods_and_genres_category"

    private static let chillCategory = "ggMPOg1uX1JOQWZFeDByc2Jm"
    private static let commuteCategory = "ggMPOg1uX044Z2o5WERLckpU"
    private static let energizeCategory = "ggMPOg1uX2lRZUZiMnNrQnJW"
    private static let feelGoodCategory = "ggMPOg1uXzZQbDB5eThLRTQ3"
    private static let focusCategory = "ggMPOg1uX0NvNGNhWThMYWRh"
    private static let gamingCategory = "ggMPOg1uX3NmUVV4Vzl3WGQ0"
    private static let partyCategory = "ggMPOg1uX0pmQ0s2V0JRclZs"
    private static let romanceCategory = "ggMPOg1uX0FzQ2FhZWtUY211"
    private static let sadCategory = "ggMPOg1uX0JLQ0gySWZKZVY1"
    private static let sleepCategory = "ggMPOg1uX1MxaFQ3Z0JMZkN4"
    private static let workoutCategory = "ggMPOg1uX09LWkhnTjRGRUJh"

    public var id: String { rawValue }

    public static var coreMoods: [TopPickMood] {
        [.energy, .relax, .feelingBlue, .feelGood, .focus, .heartbreak, .love]
    }

    public var isCoreMood: Bool {
        Self.coreMoods.contains(self)
    }

    public var displayTitle: String {
        switch self {
        case .energy: return "Energy"
        case .relax: return "Relax"
        case .feelingBlue: return "Feeling Blue"
        case .feelGood: return "Feel Good"
        case .focus: return "Focus"
        case .heartbreak: return "Heartbreak"
        case .love: return "Love"
        case .afterHours: return "After Hours"
        case .aloneTime: return "Alone Time"
        case .chill: return "Chill"
        case .commuting: return "Commuting"
        case .eatingCooking: return "Eating & Cooking"
        case .evening: return "Evening"
        case .fitness: return "Fitness"
        case .gaming: return "Gaming"
        case .home: return "Home"
        case .morning: return "Morning"
        case .motivation: return "Motivation"
        case .outdoors: return "Outdoors"
        case .party: return "Party"
        case .sleep: return "Sleep"
        case .social: return "Social"
        case .sports: return "Sports"
        case .summertime: return "Summertime"
        case .holiday: return "Holiday"
        case .weekend: return "Weekend"
        case .wellbeing: return "Wellbeing"
        case .work: return "Work"
        }
    }

    public var sfSymbol: String {
        switch self {
        case .energy: return "bolt.fill"
        case .relax: return "wind"
        case .feelingBlue: return "cloud.rain.fill"
        case .feelGood: return "sun.max.fill"
        case .focus: return "scope"
        case .heartbreak: return "heart.slash.fill"
        case .love: return "heart.fill"
        case .afterHours: return "moon.stars.fill"
        case .aloneTime: return "headphones"
        case .chill: return "sparkles"
        case .commuting: return "car.fill"
        case .eatingCooking: return "fork.knife"
        case .evening: return "sunset.fill"
        case .fitness: return "figure.run"
        case .gaming: return "gamecontroller.fill"
        case .home: return "house.fill"
        case .morning: return "sunrise.fill"
        case .motivation: return "flame.fill"
        case .outdoors: return "leaf.fill"
        case .party: return "music.mic"
        case .sleep: return "bed.double.fill"
        case .social: return "person.2.fill"
        case .sports: return "sportscourt.fill"
        case .summertime: return "sun.horizon.fill"
        case .holiday: return "gift.fill"
        case .weekend: return "calendar"
        case .wellbeing: return "figure.mind.and.body"
        case .work: return "briefcase.fill"
        }
    }

    public var params: String {
        switch self {
        case .energy, .motivation, .sports: return Self.energizeCategory
        case .relax, .afterHours, .aloneTime, .chill, .eatingCooking, .evening, .home, .wellbeing:
            return Self.chillCategory
        case .feelingBlue, .heartbreak: return Self.sadCategory
        case .feelGood, .morning, .summertime, .holiday: return Self.feelGoodCategory
        case .focus, .work: return Self.focusCategory
        case .love: return Self.romanceCategory
        case .commuting: return Self.commuteCategory
        case .fitness, .outdoors: return Self.workoutCategory
        case .gaming: return Self.gamingCategory
        case .party, .social, .weekend: return Self.partyCategory
        case .sleep: return Self.sleepCategory
        }
    }

    public var shelfWords: [String] {
        switch self {
        case .relax: return ["unwind", "peaceful", "relaxing", "laidback"]
        case .feelingBlue: return ["sad", "melanchol", "lonely"]
        case .heartbreak: return ["heartbreak", "breakup", "break-up", "broken", "heartache"]
        case .afterHours: return ["deep grooves", "electronic", "jazz", "r&b"]
        case .aloneTime: return ["mellow", "acoustic", "laidback"]
        case .chill: return ["chill", "chilled"]
        case .eatingCooking: return ["coffee", "soul", "jazz", "r&b"]
        case .evening: return ["unwind", "acoustic", "laidback", "jazz"]
        case .fitness: return ["gym", "cardio", "essentials"]
        case .home: return ["coffee shop", "chill pop", "laidback"]
        case .morning: return ["happy", "confident", "pop"]
        case .motivation: return ["motivation", "power", "beast"]
        case .outdoors: return ["outdoor", "running"]
        case .social: return ["party today", "chill party", "throwback"]
        case .sports: return ["beast", "power", "hip-hop"]
        case .summertime: return ["dance", "kicking back", "feel-good pop"]
        case .holiday: return ["throwback", "happy"]
        case .weekend: return ["party today", "dance"]
        case .wellbeing: return ["mindfulness", "meditation", "yoga"]
        case .work: return ["flow", "instrumental", "reading"]
        default: return []
        }
    }
}
