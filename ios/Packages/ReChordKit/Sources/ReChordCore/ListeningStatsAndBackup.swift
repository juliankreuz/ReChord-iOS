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

@MainActor
@Observable
public final class ListeningStatsStore {
    public private(set) var buckets: [ListeningMonthBucket] = []
    public private(set) var recentPlays: [RecentPlayItem] = []

    private let storageURL: URL
    private let historyURL: URL
    private static let maxRecentPlays = 200
    private var hasHydratedFromDisk = false
    private var hydrationTask: Task<Void, Never>?
    private var pendingClearedAll = false
    private var pendingClearedHistory = false
    private var pendingReplacedBuckets = false
    private var pendingRemovedHistoryIds: Set<UUID> = []
    private var hasPendingStatsWrite = false
    private var hasPendingHistoryWrite = false
    private var statsWritesLocked = false
    private var historyWritesLocked = false

    public var isStatsWriteLocked: Bool { statsWritesLocked }
    public var isHistoryWriteLocked: Bool { historyWritesLocked }

    private struct DiskSnapshot: Sendable {
        let buckets: PersistedDecodeResult<[ListeningMonthBucket]>
        let recentPlays: PersistedDecodeResult<[RecentPlayItem]>
    }

    public init(storageURL: URL? = nil, deferDiskLoad: Bool = false) {
        if let storageURL {
            self.storageURL = storageURL
            self.historyURL = storageURL.deletingLastPathComponent().appendingPathComponent("listening_history_v1.json")
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            let dir = appSupport.appendingPathComponent("ReChord/Stats", isDirectory: true)
            if !deferDiskLoad {
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            }
            self.storageURL = dir.appendingPathComponent("listening_stats_v1.json")
            self.historyURL = dir.appendingPathComponent("listening_history_v1.json")
        }
        if !deferDiskLoad {
            load()
            hasHydratedFromDisk = true
        }
    }

    /// Loads persisted monthly listening stats and recent-play history off `@MainActor` when initialized
    /// with `deferDiskLoad: true`, merging any plays recorded during launch without overwriting disk data.
    public func hydrateFromDiskIfNeeded() async {
        if hasHydratedFromDisk { return }
        if let existingTask = hydrationTask {
            await existingTask.value
            return
        }
        let statsURL = storageURL
        let recentsURL = historyURL
        let task = Task { @MainActor [weak self] in
            let snapshot = await Task.detached(priority: .utility) {
                Self.readDiskSnapshot(statsURL: statsURL, historyURL: recentsURL)
            }.value
            guard let self else { return }
            self.applyHydratedSnapshot(snapshot)
            self.hydrationTask = nil
        }
        hydrationTask = task
        await task.value
    }

    public func recordPlay(song: Song, listenedSeconds: Double, at date: Date = Date()) {
        let clampedSeconds = ReChordSafeMath.clampedFinite(listenedSeconds, min: 0, max: 86_400 * 7, default: 0)
        let sanitizedSong = Self.sanitizedSong(song)
        let key = Self.monthKey(for: date)
        let idx: Int
        if let existing = buckets.firstIndex(where: { $0.monthKey == key }) {
            idx = existing
        } else {
            buckets.append(ListeningMonthBucket(monthKey: key))
            idx = buckets.count - 1
        }

        buckets[idx].totalPlays = ReChordSafeMath.saturatingAdd(buckets[idx].totalPlays, 1)
        buckets[idx].totalSeconds = Self.sanitizeTotalSeconds(buckets[idx].totalSeconds + clampedSeconds)

        if var existing = buckets[idx].tracks[sanitizedSong.videoId] {
            existing.playCount = ReChordSafeMath.saturatingAdd(existing.playCount, 1)
            existing.totalSeconds = Self.sanitizeTotalSeconds(existing.totalSeconds + clampedSeconds)
            existing.lastPlayedAt = date
            if existing.thumbnailURL == nil {
                existing.thumbnailURL = sanitizedSong.thumbnailURL
            }
            buckets[idx].tracks[sanitizedSong.videoId] = existing
        } else {
            buckets[idx].tracks[sanitizedSong.videoId] = ListeningEntry(
                videoId: sanitizedSong.videoId,
                title: sanitizedSong.title,
                artist: sanitizedSong.artist,
                albumName: sanitizedSong.albumName,
                thumbnailURL: sanitizedSong.thumbnailURL,
                playCount: 1,
                totalSeconds: clampedSeconds,
                lastPlayedAt: date
            )
        }
        buckets.sort { $0.monthKey > $1.monthKey }

        // Avoid consecutive duplicate entries when resuming or re-tapping the same track within seconds.
        if recentPlays.first?.song.videoId == sanitizedSong.videoId,
           let lastDate = recentPlays.first?.playedAt,
           abs(date.timeIntervalSince(lastDate)) < 15 {
            recentPlays[0] = RecentPlayItem(song: sanitizedSong, playedAt: date)
        } else {
            recentPlays.insert(RecentPlayItem(song: sanitizedSong, playedAt: date), at: 0)
            if recentPlays.count > Self.maxRecentPlays {
                recentPlays.removeLast(recentPlays.count - Self.maxRecentPlays)
            }
        }
        if hasHydratedFromDisk {
            save()
        } else {
            hasPendingStatsWrite = true
            hasPendingHistoryWrite = true
        }
    }

    private static func sanitizeTotalSeconds(_ value: Double) -> Double {
        ReChordSafeMath.clampedFinite(value, min: 0, max: 1e12, default: 0)
    }

    private static func sanitizedSong(_ song: Song) -> Song {
        let validDuration = song.durationSeconds.flatMap { ($0.isFinite && $0 >= 0) ? $0 : nil }
        let validRgTrack = song.replayGainTrackDb.flatMap { $0.isFinite ? $0 : nil }
        let validRgAlbum = song.replayGainAlbumDb.flatMap { $0.isFinite ? $0 : nil }
        let validCueStart = song.cueStartSeconds.flatMap { ($0.isFinite && $0 >= 0) ? $0 : nil }
        let validCueEnd = song.cueEndSeconds.flatMap { ($0.isFinite && $0 >= 0) ? $0 : nil }

        let unchanged = (song.durationSeconds == nil) == (validDuration == nil)
            && (song.replayGainTrackDb == nil) == (validRgTrack == nil)
            && (song.replayGainAlbumDb == nil) == (validRgAlbum == nil)
            && (song.cueStartSeconds == nil) == (validCueStart == nil)
            && (song.cueEndSeconds == nil) == (validCueEnd == nil)
        if unchanged {
            return song
        }

        return Song(
            videoId: song.videoId,
            title: song.title,
            artist: song.artist,
            thumbnailURL: song.thumbnailURL,
            durationSeconds: validDuration,
            artistId: song.artistId,
            artists: song.artists,
            albumId: song.albumId,
            albumName: song.albumName,
            albumArtist: song.albumArtist,
            genre: song.genre,
            trackNumber: song.trackNumber,
            discNumber: song.discNumber,
            year: song.year,
            isVideo: song.isVideo,
            isVideoOrigin: song.isVideoOrigin,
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
            replayGainTrackDb: validRgTrack,
            replayGainAlbumDb: validRgAlbum,
            cueStartSeconds: validCueStart,
            cueEndSeconds: validCueEnd,
            dateAdded: song.dateAdded
        )
    }

    private static func sanitizeBucket(_ bucket: ListeningMonthBucket) -> ListeningMonthBucket {
        var clean = bucket
        clean.totalPlays = max(0, clean.totalPlays)
        clean.totalSeconds = sanitizeTotalSeconds(clean.totalSeconds)
        for (vid, entry) in clean.tracks {
            var e = entry
            e.playCount = max(0, e.playCount)
            e.totalSeconds = sanitizeTotalSeconds(e.totalSeconds)
            clean.tracks[vid] = e
        }
        return clean
    }

    private static func mergeBuckets(_ lhs: ListeningMonthBucket, _ rhs: ListeningMonthBucket) -> ListeningMonthBucket {
        var merged = sanitizeBucket(lhs)
        let incoming = sanitizeBucket(rhs)
        merged.totalPlays = ReChordSafeMath.saturatingAdd(merged.totalPlays, incoming.totalPlays)
        merged.totalSeconds = sanitizeTotalSeconds(merged.totalSeconds + incoming.totalSeconds)
        for (vid, diskEntry) in incoming.tracks {
            if var current = merged.tracks[vid] {
                current.playCount = ReChordSafeMath.saturatingAdd(current.playCount, diskEntry.playCount)
                current.totalSeconds = sanitizeTotalSeconds(current.totalSeconds + diskEntry.totalSeconds)
                if diskEntry.lastPlayedAt > current.lastPlayedAt {
                    current.lastPlayedAt = diskEntry.lastPlayedAt
                }
                if current.thumbnailURL == nil {
                    current.thumbnailURL = diskEntry.thumbnailURL
                }
                if current.albumName == nil || current.albumName?.isEmpty == true {
                    current.albumName = diskEntry.albumName
                }
                merged.tracks[vid] = current
            } else {
                merged.tracks[vid] = diskEntry
            }
        }
        return merged
    }

    public func removeRecentPlay(id: UUID) {
        recentPlays.removeAll { $0.id == id }
        if hasHydratedFromDisk {
            saveHistory()
        } else {
            pendingRemovedHistoryIds.insert(id)
            hasPendingHistoryWrite = true
        }
    }

    public func clearHistory() {
        recentPlays = []
        historyWritesLocked = false
        if hasHydratedFromDisk {
            saveHistory()
        } else {
            pendingClearedHistory = true
            pendingRemovedHistoryIds.removeAll()
            hasPendingHistoryWrite = true
        }
    }

    public func mergeAll(with imported: [ListeningMonthBucket]) {
        guard !imported.isEmpty else { return }
        statsWritesLocked = false
        var mergedByMonth: [String: ListeningMonthBucket] = Dictionary(
            buckets.map { ($0.monthKey, Self.sanitizeBucket($0)) },
            uniquingKeysWith: Self.mergeBuckets
        )
        for rawBucket in imported {
            let clean = Self.sanitizeBucket(rawBucket)
            if let existing = mergedByMonth[clean.monthKey] {
                mergedByMonth[clean.monthKey] = Self.mergeBuckets(existing, clean)
            } else {
                mergedByMonth[clean.monthKey] = clean
            }
        }
        buckets = mergedByMonth.values.sorted { $0.monthKey > $1.monthKey }
        if hasHydratedFromDisk {
            save()
        } else {
            hasPendingStatsWrite = true
        }
    }

    public func replaceAll(with imported: [ListeningMonthBucket]) {
        statsWritesLocked = false
        let deduped = Dictionary(
            imported.map { ($0.monthKey, Self.sanitizeBucket($0)) },
            uniquingKeysWith: Self.mergeBuckets
        )
        buckets = deduped.values.sorted { $0.monthKey > $1.monthKey }
        if hasHydratedFromDisk {
            save()
        } else {
            pendingReplacedBuckets = true
            hasPendingStatsWrite = true
        }
    }

    public func clearAll() {
        statsWritesLocked = false
        historyWritesLocked = false
        buckets = []
        recentPlays = []
        if hasHydratedFromDisk {
            save()
        } else {
            pendingClearedAll = true
            pendingClearedHistory = true
            pendingReplacedBuckets = true
            pendingRemovedHistoryIds.removeAll()
            hasPendingStatsWrite = true
            hasPendingHistoryWrite = true
        }
    }

    /// Earliest recorded month formatted as `MM/YY` (Android `ReplayState.memberSince` parity).
    public var memberSince: String? {
        guard let earliest = buckets.map(\.monthKey).min() else { return nil }
        return ReplaySummary.formatMemberSince(monthKey: earliest)
    }

    public var summary: ReplaySummary {
        var artworkByVideoId: [String: URL] = [:]
        for recent in recentPlays {
            if let url = recent.song.thumbnailURL, artworkByVideoId[recent.song.videoId] == nil {
                artworkByVideoId[recent.song.videoId] = url
            }
        }

        var totalPlays = 0
        var totalSecs = 0.0
        var trackMap: [String: ListeningEntry] = [:]
        var artistPlays: [String: (plays: Int, secs: Double, topTrackPlays: Int, artworkURL: URL?)] = [:]
        var albumPlays: [String: (albumName: String, artist: String?, plays: Int, secs: Double, artworkURL: URL?)] = [:]

        for bucket in buckets {
            totalPlays = ReChordSafeMath.saturatingAdd(totalPlays, max(0, bucket.totalPlays))
            totalSecs = Self.sanitizeTotalSeconds(totalSecs + Self.sanitizeTotalSeconds(bucket.totalSeconds))
            for (vid, rawEntry) in bucket.tracks {
                var entry = rawEntry
                if entry.thumbnailURL == nil {
                    entry.thumbnailURL = artworkByVideoId[vid]
                }
                if var acc = trackMap[vid] {
                    acc.playCount = ReChordSafeMath.saturatingAdd(acc.playCount, max(0, entry.playCount))
                    acc.totalSeconds = Self.sanitizeTotalSeconds(acc.totalSeconds + Self.sanitizeTotalSeconds(entry.totalSeconds))
                    if entry.lastPlayedAt > acc.lastPlayedAt { acc.lastPlayedAt = entry.lastPlayedAt }
                    if acc.thumbnailURL == nil { acc.thumbnailURL = entry.thumbnailURL }
                    if acc.albumName == nil || acc.albumName?.isEmpty == true { acc.albumName = entry.albumName }
                    trackMap[vid] = acc
                } else {
                    trackMap[vid] = entry
                }
            }
        }

        for entry in trackMap.values {
            let trimmedArtist = entry.artist.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedArtist.isEmpty {
                let prev = artistPlays[trimmedArtist] ?? (0, 0, -1, nil)
                let nextArtwork: URL?
                let nextTopPlays: Int
                if let art = entry.thumbnailURL, entry.playCount > prev.topTrackPlays || prev.artworkURL == nil {
                    nextArtwork = art
                    nextTopPlays = entry.playCount
                } else {
                    nextArtwork = prev.artworkURL
                    nextTopPlays = prev.topTrackPlays
                }
                artistPlays[trimmedArtist] = (
                    ReChordSafeMath.saturatingAdd(prev.plays, max(0, entry.playCount)),
                    Self.sanitizeTotalSeconds(prev.secs + Self.sanitizeTotalSeconds(entry.totalSeconds)),
                    nextTopPlays,
                    nextArtwork
                )
            }

            if let rawAlbum = entry.albumName?.trimmingCharacters(in: .whitespacesAndNewlines),
               !rawAlbum.isEmpty {
                let albumKey = "\(rawAlbum.lowercased())|\(trimmedArtist.lowercased())"
                let prev = albumPlays[albumKey] ?? (rawAlbum, trimmedArtist.isEmpty ? nil : trimmedArtist, 0, 0, nil)
                albumPlays[albumKey] = (
                    prev.albumName,
                    prev.artist ?? (trimmedArtist.isEmpty ? nil : trimmedArtist),
                    ReChordSafeMath.saturatingAdd(prev.plays, max(0, entry.playCount)),
                    Self.sanitizeTotalSeconds(prev.secs + Self.sanitizeTotalSeconds(entry.totalSeconds)),
                    prev.artworkURL ?? entry.thumbnailURL
                )
            }
        }

        let topTracks = trackMap.values
            .sorted { a, b in
                if a.playCount != b.playCount { return a.playCount > b.playCount }
                return Self.sanitizeTotalSeconds(a.totalSeconds) > Self.sanitizeTotalSeconds(b.totalSeconds)
            }
            .prefix(10)

        let topArtists = artistPlays
            .map {
                ArtistListenSummary(
                    artist: $0.key,
                    playCount: $0.value.plays,
                    totalSeconds: Self.sanitizeTotalSeconds($0.value.secs),
                    artworkURL: $0.value.artworkURL
                )
            }
            .sorted { a, b in
                if a.playCount != b.playCount { return a.playCount > b.playCount }
                return Self.sanitizeTotalSeconds(a.totalSeconds) > Self.sanitizeTotalSeconds(b.totalSeconds)
            }
            .prefix(10)

        let topAlbums = albumPlays.values
            .map {
                AlbumListenSummary(
                    albumName: $0.albumName,
                    artist: $0.artist,
                    artworkURL: $0.artworkURL,
                    playCount: $0.plays,
                    totalSeconds: Self.sanitizeTotalSeconds($0.secs)
                )
            }
            .sorted { a, b in
                if a.playCount != b.playCount { return a.playCount > b.playCount }
                return Self.sanitizeTotalSeconds(a.totalSeconds) > Self.sanitizeTotalSeconds(b.totalSeconds)
            }
            .prefix(10)

        let safeTotalSecs = Self.sanitizeTotalSeconds(totalSecs)
        return ReplaySummary(
            totalPlays: totalPlays,
            totalMinutes: ReChordSafeMath.safeRoundedInt(safeTotalSecs / 60.0, min: 0),
            monthCount: buckets.count,
            topTracks: Array(topTracks),
            topArtists: Array(topArtists),
            topAlbums: Array(topAlbums),
            totalSeconds: safeTotalSecs,
            memberSince: memberSince
        )
    }

    /// Builds an annual Replay summary for `year` (matching Android `ListeningStats.year`).
    /// When on-device `YYYY-*` buckets are empty (e.g. fresh install) and `fallbackSongs` are provided
    /// from the user's YouTube Music history/home feed, synthesizes a graceful starter summary so
    /// the December Replay badge and story remain interactive until local plays accumulate.
    public func yearSummary(for year: Int, fallbackSongs: [Song] = []) -> ReplayYearSummary {
        let prefix = String(format: "%04d-", year)
        let yearBuckets = buckets
            .filter { $0.monthKey.hasPrefix(prefix) }
            .sorted { $0.monthKey < $1.monthKey }

        var artworkByVideoId: [String: URL] = [:]
        for recent in recentPlays {
            if let url = recent.song.thumbnailURL, artworkByVideoId[recent.song.videoId] == nil {
                artworkByVideoId[recent.song.videoId] = url
            }
        }
        for song in fallbackSongs {
            if let url = song.thumbnailURL, artworkByVideoId[song.videoId] == nil {
                artworkByVideoId[song.videoId] = url
            }
        }

        var totalPlays = 0
        var totalSecs = 0.0
        var trackMap: [String: ListeningEntry] = [:]
        var artistPlays: [String: (plays: Int, secs: Double)] = [:]
        var monthTops: [ReplayYearMonthTop] = []

        for bucket in yearBuckets {
            totalPlays = ReChordSafeMath.saturatingAdd(totalPlays, max(0, bucket.totalPlays))
            totalSecs = Self.sanitizeTotalSeconds(totalSecs + Self.sanitizeTotalSeconds(bucket.totalSeconds))
            var bestInMonth: ListeningEntry?
            for (vid, rawEntry) in bucket.tracks {
                var entry = rawEntry
                if entry.thumbnailURL == nil {
                    entry.thumbnailURL = artworkByVideoId[vid]
                }
                if let currentBest = bestInMonth {
                    if entry.playCount > currentBest.playCount ||
                        (entry.playCount == currentBest.playCount && entry.totalSeconds > currentBest.totalSeconds) {
                        bestInMonth = entry
                    }
                } else {
                    bestInMonth = entry
                }

                if var acc = trackMap[vid] {
                    acc.playCount = ReChordSafeMath.saturatingAdd(acc.playCount, max(0, entry.playCount))
                    acc.totalSeconds = Self.sanitizeTotalSeconds(acc.totalSeconds + Self.sanitizeTotalSeconds(entry.totalSeconds))
                    if entry.lastPlayedAt > acc.lastPlayedAt { acc.lastPlayedAt = entry.lastPlayedAt }
                    if acc.thumbnailURL == nil { acc.thumbnailURL = entry.thumbnailURL }
                    trackMap[vid] = acc
                } else {
                    trackMap[vid] = entry
                }
                let prev = artistPlays[entry.artist] ?? (0, 0)
                artistPlays[entry.artist] = (
                    ReChordSafeMath.saturatingAdd(prev.plays, max(0, entry.playCount)),
                    Self.sanitizeTotalSeconds(prev.secs + Self.sanitizeTotalSeconds(entry.totalSeconds))
                )
            }
            if let bestInMonth,
               let monthPart = bucket.monthKey.split(separator: "-").last,
               let monthNum = Int(monthPart), (1...12).contains(monthNum) {
                monthTops.append(ReplayYearMonthTop(monthKey: bucket.monthKey, monthNumber: monthNum, topTrack: bestInMonth))
            }
        }

        if totalPlays == 0 && !fallbackSongs.isEmpty {
            var seen = Set<String>()
            var starterTracks: [ListeningEntry] = []
            var starterArtists: [String: (plays: Int, secs: Double)] = [:]
            for song in fallbackSongs where seen.insert(song.videoId).inserted {
                let rawDur = song.durationSeconds.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil } ?? 180
                let secs = max(min(rawDur, 86_400), 60)
                starterTracks.append(ListeningEntry(
                    videoId: song.videoId,
                    title: song.title,
                    artist: song.artist,
                    albumName: song.albumName,
                    thumbnailURL: song.thumbnailURL,
                    playCount: 1,
                    totalSeconds: secs
                ))
                let prev = starterArtists[song.artist] ?? (0, 0)
                starterArtists[song.artist] = (prev.plays + 1, Self.sanitizeTotalSeconds(prev.secs + secs))
            }
            let topArtists = starterArtists
                .map { ArtistListenSummary(artist: $0.key, playCount: $0.value.plays, totalSeconds: Self.sanitizeTotalSeconds($0.value.secs)) }
                .sorted { a, b in
                    if a.playCount != b.playCount { return a.playCount > b.playCount }
                    return Self.sanitizeTotalSeconds(a.totalSeconds) > Self.sanitizeTotalSeconds(b.totalSeconds)
                }
                .prefix(10)
            let totalFallbackSecs = Self.sanitizeTotalSeconds(starterTracks.reduce(0.0) { $0 + Self.sanitizeTotalSeconds($1.totalSeconds) })
            let summary = ReplaySummary(
                totalPlays: starterTracks.count,
                totalMinutes: ReChordSafeMath.safeRoundedInt(totalFallbackSecs / 60.0, min: 0),
                monthCount: 1,
                topTracks: Array(starterTracks.prefix(10)),
                topArtists: Array(topArtists),
                totalSeconds: totalFallbackSecs
            )
            return ReplayYearSummary(
                year: year,
                summary: summary,
                uniqueTrackCount: starterTracks.count,
                uniqueArtistCount: starterArtists.count,
                monthTops: [],
                leadArtworkURL: starterTracks.first?.thumbnailURL
            )
        }

        let topTracks = trackMap.values
            .sorted { a, b in
                if a.playCount != b.playCount { return a.playCount > b.playCount }
                return Self.sanitizeTotalSeconds(a.totalSeconds) > Self.sanitizeTotalSeconds(b.totalSeconds)
            }
            .prefix(10)

        let topArtists = artistPlays
            .map { ArtistListenSummary(artist: $0.key, playCount: $0.value.plays, totalSeconds: Self.sanitizeTotalSeconds($0.value.secs)) }
            .sorted { a, b in
                if a.playCount != b.playCount { return a.playCount > b.playCount }
                return Self.sanitizeTotalSeconds(a.totalSeconds) > Self.sanitizeTotalSeconds(b.totalSeconds)
            }
            .prefix(10)

        let safeTotalSecs = Self.sanitizeTotalSeconds(totalSecs)
        let summary = ReplaySummary(
            totalPlays: totalPlays,
            totalMinutes: ReChordSafeMath.safeRoundedInt(safeTotalSecs / 60.0, min: 0),
            monthCount: yearBuckets.count,
            topTracks: Array(topTracks),
            topArtists: Array(topArtists),
            totalSeconds: safeTotalSecs
        )
        return ReplayYearSummary(
            year: year,
            summary: summary,
            uniqueTrackCount: trackMap.count,
            uniqueArtistCount: artistPlays.count,
            monthTops: monthTops,
            leadArtworkURL: topTracks.first?.thumbnailURL
        )
    }

    public static func monthKey(for date: Date) -> String {
        let cal = Calendar(identifier: .gregorian)
        let comps = cal.dateComponents(in: TimeZone(secondsFromGMT: 0) ?? .current, from: date)
        let year = comps.year ?? 2026
        let month = comps.month ?? 1
        return String(format: "%04d-%02d", year, month)
    }

    private func load() {
        applyHydratedSnapshot(Self.readDiskSnapshot(statsURL: storageURL, historyURL: historyURL))
    }

    private func applyHydratedSnapshot(_ snapshot: DiskSnapshot) {
        hasHydratedFromDisk = true
        switch snapshot.buckets {
        case .corrupt:
            if !pendingClearedAll && !pendingReplacedBuckets {
                statsWritesLocked = true
            }
        case .empty:
            break
        case .loaded(let diskBuckets, _):
            if !pendingClearedAll && !pendingReplacedBuckets {
                if buckets.isEmpty {
                    let deduped = Dictionary(
                        diskBuckets.map { ($0.monthKey, Self.sanitizeBucket($0)) },
                        uniquingKeysWith: Self.mergeBuckets
                    )
                    buckets = deduped.values.sorted { $0.monthKey > $1.monthKey }
                } else if !diskBuckets.isEmpty {
                    var mergedByMonth: [String: ListeningMonthBucket] = Dictionary(
                        buckets.map { ($0.monthKey, Self.sanitizeBucket($0)) },
                        uniquingKeysWith: Self.mergeBuckets
                    )
                    for diskBucket in diskBuckets {
                        let cleanDisk = Self.sanitizeBucket(diskBucket)
                        if let existing = mergedByMonth[cleanDisk.monthKey] {
                            mergedByMonth[cleanDisk.monthKey] = Self.mergeBuckets(existing, cleanDisk)
                        } else {
                            mergedByMonth[cleanDisk.monthKey] = cleanDisk
                        }
                    }
                    buckets = mergedByMonth.values.sorted { $0.monthKey > $1.monthKey }
                }
            }
        }

        switch snapshot.recentPlays {
        case .corrupt:
            if !pendingClearedAll && !pendingClearedHistory {
                historyWritesLocked = true
            }
        case .empty:
            break
        case .loaded(let diskHistory, _):
            if !pendingClearedAll && !pendingClearedHistory {
                if recentPlays.isEmpty && pendingRemovedHistoryIds.isEmpty {
                    recentPlays = diskHistory
                } else if !diskHistory.isEmpty {
                    var seenIds = Set(recentPlays.map(\.id))
                    var mergedHistory = recentPlays
                    for item in diskHistory {
                        if pendingRemovedHistoryIds.contains(item.id) || seenIds.contains(item.id) {
                            continue
                        }
                        seenIds.insert(item.id)
                        mergedHistory.append(item)
                    }
                    if mergedHistory.count > Self.maxRecentPlays {
                        mergedHistory.removeLast(mergedHistory.count - Self.maxRecentPlays)
                    }
                    recentPlays = mergedHistory
                }
            }
        }

        let shouldWriteStats = hasPendingStatsWrite
        let shouldWriteHistory = hasPendingHistoryWrite
        pendingClearedAll = false
        pendingClearedHistory = false
        pendingReplacedBuckets = false
        pendingRemovedHistoryIds.removeAll()
        hasPendingStatsWrite = false
        hasPendingHistoryWrite = false

        if shouldWriteStats {
            save()
        } else if shouldWriteHistory {
            saveHistory()
        }
    }

    nonisolated private static func readDiskSnapshot(statsURL: URL, historyURL: URL) -> DiskSnapshot {
        let bucketsResult: PersistedDecodeResult<[ListeningMonthBucket]>
        if FileManager.default.fileExists(atPath: statsURL.path) {
            if let data = try? Data(contentsOf: statsURL) {
                switch ReChordPersistenceCodable.decodeLossyArray(ListeningMonthBucket.self, from: data) {
                case .empty:
                    bucketsResult = .empty
                case .loaded(let decoded, let dropped):
                    if dropped > 0 {
                        ReChordPersistenceCodable.quarantineCorruptFile(at: statsURL)
                    }
                    bucketsResult = .loaded(decoded.sorted { $0.monthKey > $1.monthKey }, droppedElements: dropped)
                case .corrupt:
                    ReChordPersistenceCodable.quarantineCorruptFile(at: statsURL)
                    bucketsResult = .corrupt
                }
            } else {
                bucketsResult = .corrupt
            }
        } else {
            bucketsResult = .empty
        }

        let historyResult: PersistedDecodeResult<[RecentPlayItem]>
        if FileManager.default.fileExists(atPath: historyURL.path) {
            if let hData = try? Data(contentsOf: historyURL) {
                switch ReChordPersistenceCodable.decodeLossyArray(RecentPlayItem.self, from: hData) {
                case .empty:
                    historyResult = .empty
                case .loaded(let decoded, let dropped):
                    if dropped > 0 {
                        ReChordPersistenceCodable.quarantineCorruptFile(at: historyURL)
                    }
                    historyResult = .loaded(decoded, droppedElements: dropped)
                case .corrupt:
                    ReChordPersistenceCodable.quarantineCorruptFile(at: historyURL)
                    historyResult = .corrupt
                }
            } else {
                historyResult = .corrupt
            }
        } else {
            historyResult = .empty
        }

        return DiskSnapshot(buckets: bucketsResult, recentPlays: historyResult)
    }

    private func save() {
        if !statsWritesLocked {
            let dir = storageURL.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            if let data = try? JSONEncoder().encode(buckets) {
                try? data.write(to: storageURL, options: .atomic)
            }
        }
        saveHistory()
    }

    private func saveHistory() {
        guard !historyWritesLocked else { return }
        let dir = historyURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(recentPlays) {
            try? data.write(to: historyURL, options: .atomic)
        }
    }
}

// MARK: - Cross-Platform ReChord BackupFile v1

public struct BackupPrefValue: Codable, Sendable, Equatable {
    public let type: String
    public let value: String?
    public let values: [String]?

    public init(type: String, value: String? = nil, values: [String]? = nil) {
        self.type = type
        self.value = value
        self.values = values
    }

    public static func bool(_ v: Bool) -> BackupPrefValue { BackupPrefValue(type: "bool", value: v ? "true" : "false") }
    public static func int(_ v: Int) -> BackupPrefValue { BackupPrefValue(type: "int", value: String(v)) }
    public static func float(_ v: Float) -> BackupPrefValue { BackupPrefValue(type: "float", value: String(v)) }
    public static func string(_ v: String) -> BackupPrefValue { BackupPrefValue(type: "string", value: v) }
    public static func stringSet(_ v: [String]) -> BackupPrefValue { BackupPrefValue(type: "stringSet", values: v) }

    public var boolValue: Bool? {
        guard type == "bool", let v = value?.lowercased() else { return nil }
        if v == "true" { return true }
        if v == "false" { return false }
        return nil
    }
    public var intValue: Int? { type == "int" ? value.flatMap(Int.init) : nil }
    public var floatValue: Float? { type == "float" ? value.flatMap(Float.init) : nil }
    public var stringValue: String? { type == "string" ? value : nil }
}

public struct ReChordBackupFile: Codable, Sendable, Equatable {
    public static let schemaVersion = 1
    public static let appTag = "rechord"

    public let app: String
    public let version: Int
    public let versionName: String
    public let exportedAt: String
    public let settings: [String: BackupPrefValue]
    public let listening: [ListeningMonthBucket]

    public init(
        app: String = ReChordBackupFile.appTag,
        version: Int = ReChordBackupFile.schemaVersion,
        versionName: String = ReChordVersion.backupVersionName,
        exportedAt: String = ISO8601DateFormatter().string(from: Date()),
        settings: [String: BackupPrefValue] = [:],
        listening: [ListeningMonthBucket] = []
    ) {
        self.app = app
        self.version = version
        self.versionName = versionName
        self.exportedAt = exportedAt
        self.settings = settings
        self.listening = listening
    }
}

public enum BackupError: Error, Sendable, Equatable {
    case invalidFormat
    case unsupportedSchemaVersion(Int)
    case foreignBackup
}

public enum BackupListeningRestoreMode: String, Sendable, Equatable {
    case merge
    case replace
}

public struct BackupImportSummary: Sendable, Equatable {
    public let months: Int
    public let settingsCount: Int
    public let versionName: String
    public let exportedAt: String
}

public enum ReChordBackupCodec {
    public static func suggestedFilename(date: Date = Date()) -> String {
        let fmt = DateFormatter()
        fmt.calendar = Calendar(identifier: .gregorian)
        fmt.dateFormat = "yyyy-MM-dd"
        return "rechord-backup-\(fmt.string(from: date)).json"
    }

    public static func encode(_ file: ReChordBackupFile) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(file)
    }

    public static func decode(_ data: Data) throws -> ReChordBackupFile {
        guard let file = try? JSONDecoder().decode(ReChordBackupFile.self, from: data) else {
            throw BackupError.invalidFormat
        }
        let lowerApp = file.app.lowercased()
        let recognized = lowerApp == "rechord" || lowerApp == "bitchord"
        let hasPayload = !file.settings.isEmpty || !file.listening.isEmpty
        guard recognized || hasPayload else {
            throw BackupError.foreignBackup
        }
        guard (1...ReChordBackupFile.schemaVersion).contains(file.version) else {
            throw BackupError.unsupportedSchemaVersion(file.version)
        }
        return file
    }

    @MainActor
    public static func exportSnapshot(settings: AppSettings, stats: ListeningStatsStore) -> ReChordBackupFile {
        var map: [String: BackupPrefValue] = [:]
        map["appMode"] = .string(settings.appMode.rawValue)
        map["directSourceStream"] = .bool(settings.directSourceStream)
        map["seamlessQualityUpgrade"] = .bool(settings.seamlessQualityUpgrade)
        map["wifiAudioQuality"] = .string(settings.wifiAudioQuality.rawValue)
        map["mobileAudioQuality"] = .string(settings.mobileAudioQuality.rawValue)
        map["dolbyAtmosSpatial"] = .bool(settings.dolbyAtmosSpatial)
        map["downloadQuality"] = .string(settings.downloadQuality.rawValue)
        map["downloadWifiOnly"] = .bool(settings.downloadWifiOnly)
        map["downloadSaveMode"] = .string(settings.downloadSaveMode.rawValue)
        map["downloadTemplate"] = .string(settings.downloadTemplate)
        map["downloadPlaylistTemplate"] = .string(settings.downloadPlaylistTemplate)
        map["syncDownloadedPlaylists"] = .bool(settings.syncDownloadedPlaylists)
        map["autoDownloadLiked"] = .bool(settings.autoDownloadLiked)
        map["purePathBitPerfect"] = .bool(settings.purePathBitPerfect)
        map["usbDacAutoPurePath"] = .bool(settings.usbDacAutoPurePath)
        map["nativeSampleRateMatching"] = .bool(settings.nativeSampleRateMatching)
        map["enableDoP"] = .bool(settings.enableDoP)
        map["replayGainEnabled"] = .bool(settings.replayGainEnabled)
        map["replayGainMode"] = .string(settings.replayGainMode.rawValue)
        map["crossfadeSeconds"] = .float(Float(settings.crossfadeSeconds))
        map["gaplessPlayback"] = .bool(settings.gaplessPlayback)
        map["skipSilence"] = .bool(settings.skipSilence)
        map["audioNormalization"] = .bool(settings.audioNormalization)
        map["eqEnabled"] = .bool(settings.eqEnabled)
        map["eqUseTonePad"] = .bool(settings.eqUseTonePad)
        map["eqBandsDb"] = .string(settings.eqBandsDb.map { String(format: "%.2f", $0.isFinite ? $0 : 0) }.joined(separator: ","))
        map["eqPreampDb"] = .float(settings.eqPreampDb)
        map["eqAutoPreamp"] = .bool(settings.eqAutoPreamp)
        map["eqToneX"] = .int(settings.eqToneX)
        map["eqToneY"] = .int(settings.eqToneY)
        map["eqToneFocused"] = .bool(settings.eqToneFocused)
        map["eqLimiterEnabled"] = .bool(settings.eqLimiterEnabled)
        map["eqBalance"] = .float(settings.eqBalance)
        map["contentLanguage"] = .string(settings.contentLanguage)
        map["contentRegion"] = .string(settings.contentRegion)
        map["hideExplicitContent"] = .bool(settings.hideExplicitContent)
        map["preferAudioOnly"] = .bool(settings.preferAudioOnly)
        map["nowPlayingSkin"] = .string(settings.nowPlayingSkin.rawValue)
        map["vinylFinish"] = .string(settings.vinylFinish.rawValue)
        map["vinylFullDisc"] = .bool(settings.vinylFullDisc)
        if let hex = settings.vinylCustomColorHex, !hex.isEmpty {
            map["vinylCustomColorHex"] = .string(hex)
        }
        map["tapeDeckFinish"] = .string(settings.tapeDeckFinish.rawValue)
        if let hex = settings.tapeDeckCustomColorHex, !hex.isEmpty {
            map["tapeDeckCustomColorHex"] = .string(hex)
        }
        map["speakerConeFinish"] = .string(settings.speakerConeFinish.rawValue)
        map["speakerColorMode"] = .string(settings.speakerColorMode.rawValue)
        if let hex = settings.speakerCustomColorHex, !hex.isEmpty {
            map["speakerCustomColorHex"] = .string(hex)
        }
        map["speakerFullView"] = .bool(settings.speakerFullView)
        map["speakerMoveWithMusic"] = .bool(settings.speakerMoveWithMusic)
        map["videoAspectSquare"] = .bool(settings.videoAspectSquare)
        map["secureDnsMode"] = .string(settings.secureDnsMode.rawValue)
        if !settings.secureDnsCustomUrl.isEmpty {
            map["secureDnsCustomUrl"] = .string(settings.secureDnsCustomUrl)
        }
        map["discordShowOutputDevice"] = .bool(settings.discordShowOutputDevice)
        map["lyricsStyle"] = .string(settings.lyricsStyle.rawValue)
        map["preferredTheme"] = .string(settings.preferredTheme.rawValue)
        map["hideVolumeBar"] = .bool(settings.hideVolumeBar)
        map["showTotalDuration"] = .bool(settings.showTotalDuration)
        map["hideStatusBarInPlayer"] = .bool(settings.hideStatusBarInPlayer)
        map["posterVisualizer"] = .bool(settings.posterVisualizer)
        map["posterInteractiveLyrics"] = .bool(settings.posterInteractiveLyrics)
        map["autoRomanizeLyrics"] = .bool(settings.autoRomanizeLyrics)
        map["swapTranslatedLyrics"] = .bool(settings.swapTranslatedLyrics)
        map["globalLyricsOffsetMs"] = .int(settings.globalLyricsOffsetMs)
        map["tapeDeckWholeReels"] = .bool(settings.tapeDeckWholeReels)
        map["tapeDeckReelsLevel"] = .bool(settings.tapeDeckReelsLevel)
        map["dynamicArtworkTint"] = .bool(settings.dynamicArtworkTint)
        map["fullBleedArtwork"] = .bool(settings.fullBleedArtwork)
        map["nativeAspectArtwork"] = .bool(settings.nativeAspectArtwork)
        map["fullBleedDetailArtwork"] = .bool(settings.fullBleedDetailArtwork)
        map["detailMeshBackground"] = .bool(settings.detailMeshBackground)
        map["qobuzEnabled"] = .bool(settings.qobuzEnabled)
        map["animatedCoverArt"] = .bool(settings.animatedCoverArt)
        map["posterAnimatedArtwork"] = .bool(settings.posterAnimatedArtwork)
        map["canvasOverCellular"] = .bool(settings.canvasOverCellular)
        map["highPerformanceMode"] = .bool(settings.highPerformanceMode)
        map["reduceDynamicBlur"] = .bool(settings.reduceDynamicBlur)
        map["reduceAnimation"] = .bool(settings.reduceAnimation)
        map["preloadNextTrack"] = .bool(settings.preloadNextTrack)
        map["localMusicLayout"] = .string(settings.localMusicLayout.rawValue)
        map["localIgnoreArticles"] = .string(settings.localIgnoreArticles.rawValue)
        map["localMinDurationSeconds"] = .int(settings.localMinDurationSeconds)
        map["autoScanLocalOnLaunch"] = .bool(settings.autoScanLocalOnLaunch)
        map["maxArtworkCacheMb"] = .int(settings.maxArtworkCacheMb)
        map["cacheStreamedAudio"] = .bool(settings.cacheStreamedAudio)
        map["maxStreamAudioCacheMb"] = .int(settings.maxStreamAudioCacheMb)
        map["keepScreenOnMode"] = .string(settings.keepScreenOnMode.rawValue)
        map["showNerdStats"] = .bool(settings.showNerdStats)
        map["hapticFeedback"] = .bool(settings.hapticFeedback)
        map["appLanguageCode"] = .string(settings.appLanguageCode)
        return ReChordBackupFile(settings: map, listening: stats.buckets)
    }

    @MainActor
    public static func apply(
        _ file: ReChordBackupFile,
        to settings: AppSettings,
        stats: ListeningStatsStore,
        listeningMode: BackupListeningRestoreMode = .merge
    ) -> BackupImportSummary {
        let s = file.settings
        if let v = s["appMode"]?.stringValue.flatMap(AppMode.init) { settings.appMode = v }
        if let v = s["directSourceStream"]?.boolValue { settings.directSourceStream = v }
        if let v = s["seamlessQualityUpgrade"]?.boolValue { settings.seamlessQualityUpgrade = v }
        if let v = s["wifiAudioQuality"]?.stringValue.flatMap(StreamingAudioQuality.init) { settings.wifiAudioQuality = v }
        if let v = s["mobileAudioQuality"]?.stringValue.flatMap(StreamingAudioQuality.init) { settings.mobileAudioQuality = v }
        if let v = s["dolbyAtmosSpatial"]?.boolValue { settings.dolbyAtmosSpatial = v }
        if let v = s["downloadQuality"]?.stringValue.flatMap(DownloadQuality.init) { settings.downloadQuality = v }
        if let v = s["downloadWifiOnly"]?.boolValue { settings.downloadWifiOnly = v }
        if let v = s["downloadSaveMode"]?.stringValue.flatMap(DownloadSaveMode.init) {
            if v == .customFolder && settings.downloadFolderBookmarkData == nil {
                settings.downloadSaveMode = .documentsFiles
            } else {
                settings.downloadSaveMode = v
            }
        }
        if let v = s["downloadTemplate"]?.stringValue,
           DownloadPathTemplate.validate(v, isPlaylist: false).isValid {
            settings.downloadTemplate = v
        }
        if let v = s["downloadPlaylistTemplate"]?.stringValue,
           DownloadPathTemplate.validate(v, isPlaylist: true).isValid {
            settings.downloadPlaylistTemplate = v
        }
        if let v = s["syncDownloadedPlaylists"]?.boolValue { settings.syncDownloadedPlaylists = v }
        if let v = s["autoDownloadLiked"]?.boolValue { settings.autoDownloadLiked = v }
        if let v = s["purePathBitPerfect"]?.boolValue { settings.purePathBitPerfect = v }
        if let v = s["usbDacAutoPurePath"]?.boolValue { settings.usbDacAutoPurePath = v }
        if let v = s["nativeSampleRateMatching"]?.boolValue { settings.nativeSampleRateMatching = v }
        if let v = s["enableDoP"]?.boolValue { settings.enableDoP = v }
        if let v = s["replayGainEnabled"]?.boolValue { settings.replayGainEnabled = v }
        if let v = s["replayGainMode"]?.stringValue.flatMap(ReplayGainMode.init) { settings.replayGainMode = v }
        if let v = s["crossfadeSeconds"]?.floatValue, v.isFinite {
            settings.crossfadeSeconds = max(0.0, min(12.0, Double(v)))
        }
        if let v = s["gaplessPlayback"]?.boolValue { settings.gaplessPlayback = v }
        if let v = s["skipSilence"]?.boolValue { settings.skipSilence = v }
        if let v = s["audioNormalization"]?.boolValue { settings.audioNormalization = v }
        if let v = s["eqEnabled"]?.boolValue { settings.eqEnabled = v }
        if let v = s["eqUseTonePad"]?.boolValue { settings.eqUseTonePad = v }
        if let rawBands = s["eqBandsDb"]?.stringValue, !rawBands.isEmpty {
            let parsed = rawBands.split(separator: ",").compactMap { token -> Float? in
                guard let f = Float(token.trimmingCharacters(in: .whitespaces)), f.isFinite else { return nil }
                return max(-EqLayout.manualRangeDb, min(EqLayout.manualRangeDb, f))
            }
            if !parsed.isEmpty {
                settings.eqBandsDb = EqCurve.migrateBands(parsed)
            }
        }
        if let v = s["eqPreampDb"]?.floatValue, v.isFinite {
            settings.eqPreampDb = max(-EqLayout.preampRangeDb, min(EqLayout.preampRangeDb, v))
        }
        if let v = s["eqAutoPreamp"]?.boolValue { settings.eqAutoPreamp = v }
        if let v = s["eqToneX"]?.intValue {
            settings.eqToneX = max(-EqLayout.toneSteps, min(EqLayout.toneSteps, v))
        }
        if let v = s["eqToneY"]?.intValue {
            settings.eqToneY = max(-EqLayout.toneSteps, min(EqLayout.toneSteps, v))
        }
        if let v = s["eqToneFocused"]?.boolValue { settings.eqToneFocused = v }
        if let v = s["eqLimiterEnabled"]?.boolValue { settings.eqLimiterEnabled = v }
        if let v = s["eqBalance"]?.floatValue, v.isFinite {
            settings.eqBalance = max(-1.0, min(1.0, v))
        }
        if let v = s["contentLanguage"]?.stringValue { settings.contentLanguage = v }
        if let v = s["contentRegion"]?.stringValue { settings.contentRegion = v }
        if let v = s["hideExplicitContent"]?.boolValue { settings.hideExplicitContent = v }
        if let v = s["preferAudioOnly"]?.boolValue { settings.preferAudioOnly = v }
        if let v = s["nowPlayingSkin"]?.stringValue.flatMap(NowPlayingSkin.init) { settings.nowPlayingSkin = v }
        if let v = s["vinylFinish"]?.stringValue.flatMap(VinylFinish.init) { settings.vinylFinish = v }
        if let v = s["vinylFullDisc"]?.boolValue { settings.vinylFullDisc = v }
        if let v = s["vinylCustomColorHex"]?.stringValue { settings.vinylCustomColorHex = v }
        if let v = s["tapeDeckFinish"]?.stringValue.flatMap(TapeDeckFinish.init) { settings.tapeDeckFinish = v }
        if let v = s["tapeDeckCustomColorHex"]?.stringValue { settings.tapeDeckCustomColorHex = v }
        if let v = s["speakerConeFinish"]?.stringValue.flatMap(SpeakerConeFinish.init) { settings.speakerConeFinish = v }
        if let v = s["speakerColorMode"]?.stringValue.flatMap(SpeakerColorMode.init) { settings.speakerColorMode = v }
        if let v = s["speakerCustomColorHex"]?.stringValue { settings.speakerCustomColorHex = v }
        if let v = s["speakerFullView"]?.boolValue { settings.speakerFullView = v }
        if let v = s["speakerMoveWithMusic"]?.boolValue { settings.speakerMoveWithMusic = v }
        if let v = s["videoAspectSquare"]?.boolValue { settings.videoAspectSquare = v }
        if let v = s["secureDnsCustomUrl"]?.stringValue {
            let trimmed = v.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                settings.secureDnsCustomUrl = ""
            } else if let valid = SecureDnsConfig.normalizeCustomURL(trimmed) {
                settings.secureDnsCustomUrl = valid.absoluteString
            }
        }
        if let v = s["secureDnsMode"]?.stringValue {
            let parsedMode = SecureDnsMode.fromStored(v)
            if parsedMode == .custom && SecureDnsConfig.normalizeCustomURL(settings.secureDnsCustomUrl) == nil {
                settings.secureDnsMode = .off
            } else {
                settings.secureDnsMode = parsedMode
            }
        }
        if let v = s["discordShowOutputDevice"]?.boolValue { settings.discordShowOutputDevice = v }
        if let v = s["lyricsStyle"]?.stringValue.flatMap(LyricsStyle.init) { settings.lyricsStyle = v }
        if let v = s["preferredTheme"]?.stringValue.flatMap(AppThemePreference.init) { settings.preferredTheme = v }
        if let v = s["hideVolumeBar"]?.boolValue { settings.hideVolumeBar = v }
        if let v = s["showTotalDuration"]?.boolValue { settings.showTotalDuration = v }
        if let v = s["hideStatusBarInPlayer"]?.boolValue { settings.hideStatusBarInPlayer = v }
        if let v = s["posterVisualizer"]?.boolValue { settings.posterVisualizer = v }
        if let v = s["posterInteractiveLyrics"]?.boolValue { settings.posterInteractiveLyrics = v }
        if let v = s["autoRomanizeLyrics"]?.boolValue { settings.autoRomanizeLyrics = v }
        if let v = s["swapTranslatedLyrics"]?.boolValue { settings.swapTranslatedLyrics = v }
        if let v = (s["globalLyricsOffsetMs"] ?? s["lyrics_offset_ms"])?.intValue {
            settings.globalLyricsOffsetMs = AppSettings.clampLyricsOffsetMs(v)
        }
        if let v = s["tapeDeckWholeReels"]?.boolValue { settings.tapeDeckWholeReels = v }
        if let v = s["tapeDeckReelsLevel"]?.boolValue { settings.tapeDeckReelsLevel = v }
        if let v = s["dynamicArtworkTint"]?.boolValue { settings.dynamicArtworkTint = v }
        if let v = s["fullBleedArtwork"]?.boolValue { settings.fullBleedArtwork = v }
        if let v = (s["nativeAspectArtwork"] ?? s["native_aspect_artwork"])?.boolValue { settings.nativeAspectArtwork = v }
        if let v = (s["fullBleedDetailArtwork"] ?? s["full_bleed_detail_artwork"])?.boolValue { settings.fullBleedDetailArtwork = v }
        if let v = (s["detailMeshBackground"] ?? s["detail_mesh_background"])?.boolValue { settings.detailMeshBackground = v }
        if let v = (s["qobuzEnabled"] ?? s["qobuz_enabled"])?.boolValue { settings.qobuzEnabled = v }
        if let v = (s["animatedCoverArt"] ?? s["animated_canvas"])?.boolValue { settings.animatedCoverArt = v }
        if let v = (s["posterAnimatedArtwork"] ?? s["poster_animated_artwork"])?.boolValue { settings.posterAnimatedArtwork = v }
        if let v = (s["canvasOverCellular"] ?? s["canvas_over_cellular"])?.boolValue { settings.canvasOverCellular = v }
        if let v = s["highPerformanceMode"]?.boolValue { settings.highPerformanceMode = v }
        if let v = s["reduceDynamicBlur"]?.boolValue { settings.reduceDynamicBlur = v }
        if let v = s["reduceAnimation"]?.boolValue { settings.reduceAnimation = v }
        if let v = s["preloadNextTrack"]?.boolValue { settings.preloadNextTrack = v }
        if let v = s["localMusicLayout"]?.stringValue.flatMap(LocalMusicLayout.init) { settings.localMusicLayout = v }
        if let v = s["localIgnoreArticles"]?.stringValue.flatMap(LocalIgnoreArticlesMode.init) { settings.localIgnoreArticles = v }
        if let v = s["localMinDurationSeconds"]?.intValue {
            settings.localMinDurationSeconds = max(0, min(600, v))
        }
        if let v = s["autoScanLocalOnLaunch"]?.boolValue { settings.autoScanLocalOnLaunch = v }
        if let v = s["maxArtworkCacheMb"]?.intValue {
            settings.maxArtworkCacheMb = max(32, min(2048, v))
        }
        if let v = s["cacheStreamedAudio"]?.boolValue { settings.cacheStreamedAudio = v }
        if let v = s["maxStreamAudioCacheMb"]?.intValue {
            settings.maxStreamAudioCacheMb = AppSettings.clampStreamAudioCacheMb(v)
        }
        if let v = s["keepScreenOnMode"]?.stringValue.flatMap(KeepScreenOnMode.init) { settings.keepScreenOnMode = v }
        if let v = s["showNerdStats"]?.boolValue { settings.showNerdStats = v }
        if let v = s["hapticFeedback"]?.boolValue { settings.hapticFeedback = v }
        if let v = s["appLanguageCode"]?.stringValue { settings.appLanguageCode = v }

        if !file.listening.isEmpty {
            switch listeningMode {
            case .merge:
                stats.mergeAll(with: file.listening)
            case .replace:
                stats.replaceAll(with: file.listening)
            }
        }
        return BackupImportSummary(
            months: file.listening.count,
            settingsCount: file.settings.count,
            versionName: file.versionName,
            exportedAt: file.exportedAt
        )
    }
}
