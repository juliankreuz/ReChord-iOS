// ReChordCore — Local Replay Listening Stats, Listening History & cross-platform ReChord BackupFile v1 JSON codec.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Observation

// MARK: - Listening Stats, History & Replay

public struct ListeningEntry: Codable, Sendable, Equatable, Identifiable {
    public var id: String { videoId }
    public let videoId: String
    public var title: String
    public var artist: String
    public var albumName: String?
    public var thumbnailURL: URL?
    public var playCount: Int
    public var totalSeconds: Double
    public var lastPlayedAt: Date

    public init(
        videoId: String,
        title: String,
        artist: String,
        albumName: String? = nil,
        thumbnailURL: URL? = nil,
        playCount: Int = 1,
        totalSeconds: Double = 0,
        lastPlayedAt: Date = Date()
    ) {
        self.videoId = videoId
        self.title = title
        self.artist = artist
        self.albumName = albumName
        self.thumbnailURL = thumbnailURL
        self.playCount = playCount
        self.totalSeconds = totalSeconds
        self.lastPlayedAt = lastPlayedAt
    }
}

/// Chronological history record shown on the Android-parity History screen.
public struct RecentPlayItem: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let song: Song
    public let playedAt: Date

    public init(id: UUID = UUID(), song: Song, playedAt: Date = Date()) {
        self.id = id
        self.song = song
        self.playedAt = playedAt
    }
}

public struct ListeningMonthBucket: Codable, Sendable, Equatable, Identifiable {
    public var id: String { monthKey }
    /// `YYYY-MM` UTC month key.
    public let monthKey: String
    public var totalPlays: Int
    public var totalSeconds: Double
    public var tracks: [String: ListeningEntry]

    public init(
        monthKey: String,
        totalPlays: Int = 0,
        totalSeconds: Double = 0,
        tracks: [String: ListeningEntry] = [:]
    ) {
        self.monthKey = monthKey
        self.totalPlays = totalPlays
        self.totalSeconds = totalSeconds
        self.tracks = tracks
    }
}

public struct ArtistListenSummary: Identifiable, Sendable, Equatable {
    public var id: String { artist }
    public let artist: String
    public let playCount: Int
    public let totalSeconds: Double
    public let artworkURL: URL?

    public init(
        artist: String,
        playCount: Int,
        totalSeconds: Double,
        artworkURL: URL? = nil
    ) {
        self.artist = artist
        self.playCount = playCount
        self.totalSeconds = totalSeconds
        self.artworkURL = artworkURL
    }
}

public struct AlbumListenSummary: Identifiable, Sendable, Equatable {
    public var id: String { "\(albumName)|\(artist ?? "")" }
    public let albumName: String
    public let artist: String?
    public let artworkURL: URL?
    public let playCount: Int
    public let totalSeconds: Double

    public init(
        albumName: String,
        artist: String? = nil,
        artworkURL: URL? = nil,
        playCount: Int,
        totalSeconds: Double
    ) {
        self.albumName = albumName
        self.artist = artist
        self.artworkURL = artworkURL
        self.playCount = playCount
        self.totalSeconds = totalSeconds
    }
}

/// Which Replay headline fact a credit card summarizes (Android `ReplayStoryPage` parity).
public enum ReplayHeroCardKind: String, Sendable, Equatable, Hashable, CaseIterable {
    case minutes
    case topSong
    case topArtist
    case topAlbum
}

/// One headline Replay credit card shown on Library and Replay (Android `ReplayHeroCard` parity).
public struct ReplayHeroCard: Identifiable, Sendable, Equatable, Hashable {
    public var id: String { kind.rawValue }
    public let kind: ReplayHeroCardKind
    public let label: String
    public let value: String
    public let detail: String?
    public let artworkURL: URL?

    public init(
        kind: ReplayHeroCardKind,
        label: String,
        value: String,
        detail: String?,
        artworkURL: URL?
    ) {
        self.kind = kind
        self.label = label
        self.value = value
        self.detail = detail
        self.artworkURL = artworkURL
    }
}

public struct ReplaySummary: Sendable, Equatable {
    public let totalPlays: Int
    public let totalMinutes: Int
    public let totalSeconds: Double
    public let monthCount: Int
    public let topTracks: [ListeningEntry]
    public let topArtists: [ArtistListenSummary]
    public let topAlbums: [AlbumListenSummary]
    /// `MM/YY` of the earliest month recorded on this device, matching Android `ReplayState.memberSince`.
    public let memberSince: String?

    public var isEmpty: Bool {
        totalPlays == 0 && topTracks.isEmpty
    }

    public init(
        totalPlays: Int,
        totalMinutes: Int,
        monthCount: Int,
        topTracks: [ListeningEntry],
        topArtists: [ArtistListenSummary],
        topAlbums: [AlbumListenSummary] = [],
        totalSeconds: Double? = nil,
        memberSince: String? = nil
    ) {
        self.totalPlays = totalPlays
        self.totalMinutes = totalMinutes
        self.totalSeconds = totalSeconds ?? Double(totalMinutes) * 60.0
        self.monthCount = monthCount
        self.topTracks = topTracks
        self.topArtists = topArtists
        self.topAlbums = topAlbums
        self.memberSince = memberSince
    }

    /// Formats grouped minutes matching Android `ReplayModel.formatMinutes` (`Int` minutes with thousands separator).
    public static func formatMinutes(seconds: Double) -> String {
        let clamped = ReChordSafeMath.clampedFinite(seconds, min: 0, max: 1e12, default: 0)
        let mins = ReChordSafeMath.safeInt(clamped / 60.0, min: 0)
        return Self.formatGrouped(mins)
    }

    /// Formats listening duration matching Android `ReplayModel.formatListening`.
    public static func formatListeningDuration(seconds: Double) -> String {
        let clamped = ReChordSafeMath.clampedFinite(seconds, min: 0, max: 1e12, default: 0)
        let mins = ReChordSafeMath.safeInt(clamped / 60.0, min: 0)
        if mins < 60 {
            return "\(mins) min"
        }
        if mins < 1_440 {
            return "\(mins / 60)h \(mins % 60)m"
        }
        return "\(Self.formatGrouped(mins)) min"
    }

    /// Formats an integer with US-style grouping separators matching Android `ReplayModel.grouped`.
    public static func formatGrouped(_ value: Int) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    /// Converts a `YYYY-MM` bucket key to Android's credit-card `MM/YY` date format.
    public static func formatMemberSince(monthKey: String) -> String? {
        let parts = monthKey.split(separator: "-")
        guard parts.count == 2,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              (1...12).contains(month) else {
            return nil
        }
        return String(format: "%02d/%02d", month, Int(year.magnitude % 100))
    }

    /// Builds up to four headline cards in Android `ReplaySummary.cards()` order:
    /// Minutes listened, Top song, Top artist, Top album (omitting empty categories).
    public func heroCards(
        minutesLabel: String = "Minutes listened",
        topSongLabel: String = "Top song",
        topArtistLabel: String = "Top artist",
        topAlbumLabel: String = "Top album",
        periodLabel: String = "Lifetime",
        playCountText: (Int) -> String = { count in
            let grouped = ReplaySummary.formatGrouped(count)
            return count == 1 ? "\(grouped) play" : "\(grouped) plays"
        }
    ) -> [ReplayHeroCard] {
        guard !isEmpty else { return [] }
        var cards: [ReplayHeroCard] = []

        let leadArt = topTracks.first(where: { $0.thumbnailURL != nil })?.thumbnailURL
        cards.append(
            ReplayHeroCard(
                kind: .minutes,
                label: minutesLabel,
                value: Self.formatMinutes(seconds: totalSeconds),
                detail: "\(playCountText(totalPlays)) · \(periodLabel)",
                artworkURL: leadArt
            )
        )

        if let song = topTracks.first {
            let songDetail = song.artist.isEmpty
                ? playCountText(song.playCount)
                : "\(song.artist) · \(playCountText(song.playCount))"
            cards.append(
                ReplayHeroCard(
                    kind: .topSong,
                    label: topSongLabel,
                    value: song.title,
                    detail: songDetail,
                    artworkURL: song.thumbnailURL ?? leadArt
                )
            )
        }

        if let artist = topArtists.first {
            let artistDetail = "\(Self.formatListeningDuration(seconds: artist.totalSeconds)) · \(playCountText(artist.playCount))"
            cards.append(
                ReplayHeroCard(
                    kind: .topArtist,
                    label: topArtistLabel,
                    value: artist.artist,
                    detail: artistDetail,
                    artworkURL: artist.artworkURL ?? leadArt
                )
            )
        }

        if let album = topAlbums.first {
            let parts = [album.artist, Self.formatListeningDuration(seconds: album.totalSeconds)]
                .compactMap { $0?.isEmpty == false ? $0 : nil }
            cards.append(
                ReplayHeroCard(
                    kind: .topAlbum,
                    label: topAlbumLabel,
                    value: album.albumName,
                    detail: parts.isEmpty ? nil : parts.joined(separator: " · "),
                    artworkURL: album.artworkURL ?? leadArt
                )
            )
        }

        return cards
    }
}

/// Top track recorded for a single calendar month inside a Replay year story.
public struct ReplayYearMonthTop: Sendable, Equatable, Identifiable {
    public var id: String { monthKey }
    /// `YYYY-MM` key.
    public let monthKey: String
    /// Calendar month number (`1...12`).
    public let monthNumber: Int
    public let topTrack: ListeningEntry

    public init(monthKey: String, monthNumber: Int, topTrack: ListeningEntry) {
        self.monthKey = monthKey
        self.monthNumber = monthNumber
        self.topTrack = topTrack
    }
}

/// Annual Replay story snapshot matching Android `ReplayYearData` / `ReplayYear`.
public struct ReplayYearSummary: Sendable, Equatable {
    public let year: Int
    public let summary: ReplaySummary
    public let uniqueTrackCount: Int
    public let uniqueArtistCount: Int
    public let monthTops: [ReplayYearMonthTop]
    public let leadArtworkURL: URL?

    public var isEmpty: Bool {
        summary.totalPlays == 0 && summary.topTracks.isEmpty
    }

    public init(
        year: Int,
        summary: ReplaySummary,
        uniqueTrackCount: Int,
        uniqueArtistCount: Int,
        monthTops: [ReplayYearMonthTop],
        leadArtworkURL: URL?
    ) {
        self.year = year
        self.summary = summary
        self.uniqueTrackCount = uniqueTrackCount
        self.uniqueArtistCount = uniqueArtistCount
        self.monthTops = monthTops
        self.leadArtworkURL = leadArtworkURL
    }
}

/// Calendar availability rule matching Android `ReplayYear.yearShown(today)`.
public enum ReplayYearRule {
    /// Returns `year` only during December (`1...31`), or `nil` in all other months.
    public static func yearShown(on date: Date = Date(), calendar: Calendar = .current) -> Int? {
        let comps = calendar.dateComponents([.year, .month], from: date)
        guard comps.month == 12, let year = comps.year else { return nil }
        return year
    }

    /// Short 2-digit Replay label matching Android `ReplayYearButton.kt` (`"REPLAY'26"`).
    public static func pillLabel(for year: Int) -> String {
        let twoDigits = String(format: "%02d", Int(year.magnitude % 100))
        return "REPLAY'\(twoDigits)"
    }
}
