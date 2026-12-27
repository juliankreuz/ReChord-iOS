// ReChordNetwork — Positive-only match cache, singleflight deduplication, and bounded-concurrency
// TrackMatcher pipeline with loose-match retry & direct provider fallback (#150 parity).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import ReChordCore

/// Actor-isolated positive-only match cache with concurrent singleflight deduplication.
/// Negative/failed lookups are never cached so retrying or switching to loose mode always re-queries.
actor PlaylistMatchCache {
    static let shared = PlaylistMatchCache()

    private struct InFlightEntry {
        let id: UUID
        let task: Task<Void, Never>
        var waiters: [UUID: CheckedContinuation<Song?, Error>]
        var cachePositive: Bool
    }

    private static let maxEntries = 1_000
    private var positiveMatches: [String: Song] = [:]
    private var insertionOrder: [String] = []
    private var inFlight: [String: InFlightEntry] = [:]
    private var pendingWaiters: Set<UUID> = []

    func cachedSong(for key: String) -> Song? {
        positiveMatches[key]
    }

    func waiterCount(for key: String) -> Int {
        inFlight[key]?.waiters.count ?? 0
    }

    func clear() {
        positiveMatches.removeAll()
        insertionOrder.removeAll()
    }

    private func attachWaiter(
        key: String,
        waiterId: UUID,
        cachePositive: Bool,
        operation: @escaping @Sendable () async throws -> Song?,
        continuation: CheckedContinuation<Song?, Error>
    ) {
        let wasPending = pendingWaiters.remove(waiterId) != nil
        if Task.isCancelled || !wasPending {
            continuation.resume(throwing: CancellationError())
            return
        }
        if cachePositive, let cached = positiveMatches[key] {
            continuation.resume(returning: cached)
            return
        }
        if var existing = inFlight[key] {
            existing.waiters[waiterId] = continuation
            existing.cachePositive = existing.cachePositive || cachePositive
            inFlight[key] = existing
            return
        }
        let entryId = UUID()
        let task = Task<Void, Never> {
            do {
                let result = try await operation()
                self.finishInFlight(key: key, entryId: entryId, result: .success(result))
            } catch {
                self.finishInFlight(key: key, entryId: entryId, result: .failure(error))
            }
        }
        inFlight[key] = InFlightEntry(
            id: entryId,
            task: task,
            waiters: [waiterId: continuation],
            cachePositive: cachePositive
        )
    }

    private func finishInFlight(key: String, entryId: UUID, result: Result<Song?, Error>) {
        guard let entry = inFlight[key], entry.id == entryId else { return }
        inFlight.removeValue(forKey: key)
        if case .success(let song?) = result, entry.cachePositive {
            store(song, for: key)
        }
        for continuation in entry.waiters.values {
            continuation.resume(with: result)
        }
    }

    private func cancelWaiter(for key: String, waiterId: UUID) {
        if pendingWaiters.remove(waiterId) != nil {
            return
        }
        guard var entry = inFlight[key],
              let continuation = entry.waiters.removeValue(forKey: waiterId) else {
            return
        }
        if entry.waiters.isEmpty {
            inFlight.removeValue(forKey: key)
            entry.task.cancel()
        } else {
            inFlight[key] = entry
        }
        continuation.resume(throwing: CancellationError())
    }

    func resolve(
        key: String,
        cachePositive: Bool,
        operation: @escaping @Sendable () async throws -> Song?
    ) async throws -> Song? {
        try Task.checkCancellation()
        if cachePositive, let cached = positiveMatches[key] {
            return cached
        }

        let waiterId = UUID()
        pendingWaiters.insert(waiterId)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.attachWaiter(
                    key: key,
                    waiterId: waiterId,
                    cachePositive: cachePositive,
                    operation: operation,
                    continuation: continuation
                )
            }
        } onCancel: {
            Task { await self.cancelWaiter(for: key, waiterId: waiterId) }
        }
    }

    private func store(_ song: Song, for key: String) {
        if positiveMatches[key] == nil {
            insertionOrder.append(key)
            if insertionOrder.count > Self.maxEntries {
                let evicted = insertionOrder.removeFirst()
                positiveMatches.removeValue(forKey: evicted)
            }
        }
        positiveMatches[key] = song
    }
}

extension PlaylistLinkImporter {
    static func isCancellationError(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    /// Clears the in-memory positive match cache (intended for unit tests and manual reset).
    public static func clearMatchCache() async {
        await PlaylistMatchCache.shared.clear()
    }

    static func cacheKey(for track: PlaylistImportTrack, language: String?, allowLooseMatches: Bool) -> String {
        let titleKey = track.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let artistKey = track.artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let durBucket = track.durationMs.map { $0 / 3_000 } ?? -1
        let langKey = language?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        return "\(titleKey)|\(artistKey)|\(durBucket)|\(langKey)|\(allowLooseMatches ? "loose" : "strict")"
    }

    static func resolveTracks(
        _ tracks: [PlaylistImportTrack],
        language: String?,
        allowLooseMatches: Bool,
        innerTube: InnerTubeClient,
        onProgress: @escaping @Sendable (Int, Int) -> Void
    ) async throws -> ([Song], [PlaylistImportTrack]) {
        guard !tracks.isEmpty else { return ([], []) }

        let cleanLang: String? = {
            guard let raw = language?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty,
                  raw.caseInsensitiveCompare("No Preference") != .orderedSame,
                  raw.caseInsensitiveCompare("Multilingual") != .orderedSame else {
                return nil
            }
            return raw
        }()

        let total = tracks.count
        let maxConcurrency = 4
        var matchedByIndex: [Int: Song] = [:]
        var missedByIndex: [Int: PlaylistImportTrack] = [:]
        var completed = 0

        try await withThrowingTaskGroup(of: (Int, Song?, PlaylistImportTrack).self) { group in
            var nextIndex = 0

            func enqueue(_ idx: Int) {
                let track = tracks[idx]
                group.addTask {
                    try Task.checkCancellation()
                    let key = cacheKey(for: track, language: cleanLang, allowLooseMatches: allowLooseMatches)
                    let ytMatch: Song?
                    do {
                        ytMatch = try await PlaylistMatchCache.shared.resolve(
                            key: key,
                            cachePositive: !allowLooseMatches
                        ) {
                            do {
                                return try await matchSingleTrack(
                                    track,
                                    language: cleanLang,
                                    allowLooseMatches: allowLooseMatches,
                                    innerTube: innerTube
                                )
                            } catch where isCancellationError(error) {
                                throw CancellationError()
                            } catch {
                                try Task.checkCancellation()
                                return try await matchSingleTrack(
                                    track,
                                    language: cleanLang,
                                    allowLooseMatches: allowLooseMatches,
                                    innerTube: innerTube
                                )
                            }
                        }
                    } catch where isCancellationError(error) {
                        throw CancellationError()
                    } catch {
                        ytMatch = nil
                    }
                    let finalMatch = ytMatch ?? track.directFallbackSong
                    return (idx, finalMatch, track)
                }
            }

            while nextIndex < min(maxConcurrency, total) {
                enqueue(nextIndex)
                nextIndex += 1
            }

            for try await (idx, song, track) in group {
                try Task.checkCancellation()
                if let song {
                    matchedByIndex[idx] = song
                } else {
                    missedByIndex[idx] = track
                }
                completed += 1
                onProgress(completed, total)

                if nextIndex < total {
                    enqueue(nextIndex)
                    nextIndex += 1
                }
            }
        }

        var songs: [Song] = []
        var missed: [PlaylistImportTrack] = []
        for idx in 0..<total {
            if let song = matchedByIndex[idx] {
                songs.append(song)
            } else if let track = missedByIndex[idx] {
                missed.append(track)
            }
        }
        return (songs, missed)
    }

    /// Matches a single imported track against caller-supplied search closures, propagating
    /// search/network errors instead of collapsing transient failures into a permanent miss.
    public static func matchTrackWith(
        _ track: PlaylistImportTrack,
        language: String? = nil,
        allowLooseMatches: Bool = false,
        search: @Sendable (String) async throws -> [Song],
        videoSearch: (@Sendable (String) async throws -> [Song])? = nil
    ) async throws -> Song? {
        let target = TrackMatcher.Target(
            title: track.title,
            artist: track.artist,
            durationSeconds: track.durationMs.map { $0 / 1000 }
        )
        let cleanedTitle = TrackMatcher.titleQuery(target)
        let cleanedArtist = TrackMatcher.primaryArtist(track.artist)
        let effectiveTitle = cleanedTitle.isEmpty ? track.title.trimmingCharacters(in: .whitespacesAndNewlines) : cleanedTitle
        let effectiveArtist = cleanedArtist.isEmpty ? track.artist.trimmingCharacters(in: .whitespacesAndNewlines) : cleanedArtist
        let baseQuery = [effectiveTitle, effectiveArtist].filter { !$0.isEmpty }.joined(separator: " ")
        let query = if let language { "\(baseQuery) \(language)".trimmingCharacters(in: .whitespaces) } else { baseQuery }
        guard !query.isEmpty else { return nil }

        func makeCandidates(from pool: [Song]) -> [TrackMatcher.Candidate] {
            pool.map { song in
                TrackMatcher.Candidate(
                    id: song.videoId,
                    title: song.title,
                    artist: song.artist,
                    albumName: song.albumName,
                    durationSeconds: song.durationSeconds.flatMap { ($0.isFinite && $0 > 0) ? ReChordSafeMath.safeRoundedInt($0, min: 1, max: 86_400) : nil }
                )
            }
        }

        func filterNonConflictingLanguage(_ pool: [Song], language: String) -> [Song] {
            let conflicting = knownLanguages.filter { $0.caseInsensitiveCompare(language) != .orderedSame }
            return pool.filter { candidate in
                let meta = "\(candidate.title) \(candidate.artist) \(candidate.albumName ?? "")".lowercased()
                return !conflicting.contains { other in
                    let lower = other.lowercased()
                    return meta.contains("(\(lower))")
                        || meta.contains("\(lower) version")
                        || meta.contains("\(lower) song")
                }
            }
        }

        func pickBest(in pool: [Song], matcher: ([TrackMatcher.Candidate], TrackMatcher.Target) -> TrackMatcher.Candidate?) -> Song? {
            guard !pool.isEmpty else { return nil }
            let overall = matcher(makeCandidates(from: pool), target).flatMap { chosen in
                pool.first { $0.videoId == chosen.id }
            }
            guard let language else { return overall }
            let preferredPool = filterNonConflictingLanguage(pool, language: language)
            let preferred = matcher(makeCandidates(from: preferredPool), target).flatMap { chosen in
                preferredPool.first { $0.videoId == chosen.id }
            }
            return preferred ?? overall
        }

        let songs = try await search(query)
        let nonConflictingSongs = language.map { filterNonConflictingLanguage(songs, language: $0) } ?? songs

        if let matchedSong = pickBest(in: songs, matcher: { TrackMatcher.best(candidates: $0, target: $1) }) {
            return matchedSong
        }

        if let videoSearch {
            let videos = try await videoSearch(query)
            if let matchedVideo = pickBest(in: videos, matcher: { TrackMatcher.bestVideoFallback(candidates: $0, target: $1) }) {
                return matchedVideo
            }
        }

        if allowLooseMatches {
            if let loosePreferred = nonConflictingSongs.first {
                return loosePreferred
            }
            if let looseAny = songs.first {
                return looseAny
            }
        }

        return nil
    }

    private static func matchSingleTrack(
        _ track: PlaylistImportTrack,
        language: String?,
        allowLooseMatches: Bool,
        innerTube: InnerTubeClient
    ) async throws -> Song? {
        try await matchTrackWith(
            track,
            language: language,
            allowLooseMatches: allowLooseMatches,
            search: { query in
                try await innerTube.searchRich(query: query, filter: .songs).songs
            },
            videoSearch: { query in
                try await innerTube.searchRich(query: query, filter: .videos).songs
            }
        )
    }
}
