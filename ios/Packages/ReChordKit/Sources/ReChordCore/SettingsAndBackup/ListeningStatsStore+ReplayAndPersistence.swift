import Foundation
import Observation

extension ListeningStatsStore {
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

    func load() {
        applyHydratedSnapshot(Self.readDiskSnapshot(statsURL: storageURL, historyURL: historyURL))
    }

    func applyHydratedSnapshot(_ snapshot: DiskSnapshot) {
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

    nonisolated static func readDiskSnapshot(statsURL: URL, historyURL: URL) -> DiskSnapshot {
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

    func save() {
        if !statsWritesLocked {
            let dir = storageURL.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            if let data = try? JSONEncoder().encode(buckets) {
                try? data.write(to: storageURL, options: .atomic)
            }
        }
        saveHistory()
    }

    func saveHistory() {
        guard !historyWritesLocked else { return }
        let dir = historyURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(recentPlays) {
            try? data.write(to: historyURL, options: .atomic)
        }
    }
}
