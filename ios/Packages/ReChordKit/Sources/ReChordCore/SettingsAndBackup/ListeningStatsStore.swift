import Foundation
import Observation

@MainActor
@Observable
public final class ListeningStatsStore {
    public internal(set) var buckets: [ListeningMonthBucket] = []
    public internal(set) var recentPlays: [RecentPlayItem] = []

    let storageURL: URL
    let historyURL: URL
    static let maxRecentPlays = 200
    var hasHydratedFromDisk = false
    var hydrationTask: Task<Void, Never>?
    var pendingClearedAll = false
    var pendingClearedHistory = false
    var pendingReplacedBuckets = false
    var pendingRemovedHistoryIds: Set<UUID> = []
    var hasPendingStatsWrite = false
    var hasPendingHistoryWrite = false
    var statsWritesLocked = false
    var historyWritesLocked = false

    public var isStatsWriteLocked: Bool { statsWritesLocked }
    public var isHistoryWriteLocked: Bool { historyWritesLocked }

    struct DiskSnapshot: Sendable {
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

    static func sanitizeTotalSeconds(_ value: Double) -> Double {
        ReChordSafeMath.clampedFinite(value, min: 0, max: 1e12, default: 0)
    }

    static func sanitizedSong(_ song: Song) -> Song {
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

    static func sanitizeBucket(_ bucket: ListeningMonthBucket) -> ListeningMonthBucket {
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

    static func mergeBuckets(_ lhs: ListeningMonthBucket, _ rhs: ListeningMonthBucket) -> ListeningMonthBucket {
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
}
