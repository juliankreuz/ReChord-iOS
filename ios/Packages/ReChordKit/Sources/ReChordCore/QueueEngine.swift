// ReChordCore — Pure deterministic 4-tier playback queue engine.
// Single write owner for queue ordering, Play Next, Add to Queue, Shuffle, and Undo.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation

/// Queue persistence & lookahead window constants matching upstream ReChord v1.31.0 `QueueWindow.kt`.
public enum QueueWindowConstants: Sendable {
    /// Target number of upcoming tracks kept ahead of the active track in queue window / persistence.
    public static let windowAhead: Int = 50
    /// Low-water threshold at which the playback engine refills upcoming context tracks.
    public static let lowWater: Int = 25
    /// Maximum upcoming tracks shared with a Listen Together party (excluding the currently playing track).
    public static let maxPartyUpcomingQueue: Int = 25
    /// Total maximum published party queue size (current track + upcoming).
    public static let maxPublishedPartyQueue: Int = 1 + maxPartyUpcomingQueue
}

/// Immutable snapshot of the active playback queue.
public struct QueueState: Sendable, Equatable {
    public var items: [Song]
    public var currentIndex: Int?
    public var isShuffled: Bool
    public var repeatMode: RepeatMode
    /// Original unshuffled order of context items so turning Shuffle off restores exact order.
    public var unshuffledContextOrder: [String]

    public init(
        items: [Song] = [],
        currentIndex: Int? = nil,
        isShuffled: Bool = false,
        repeatMode: RepeatMode = .off,
        unshuffledContextOrder: [String] = []
    ) {
        self.items = items
        self.currentIndex = currentIndex
        self.isShuffled = isShuffled
        self.repeatMode = repeatMode
        self.unshuffledContextOrder = unshuffledContextOrder
    }

    public var currentSong: Song? {
        guard let idx = currentIndex, items.indices.contains(idx) else { return nil }
        return items[idx]
    }

    public var nextSong: Song? {
        guard let nextIdx = nextIndex(manual: false), items.indices.contains(nextIdx) else { return nil }
        return items[nextIdx]
    }

    public var previousSong: Song? {
        guard let prevIdx = previousIndex(), items.indices.contains(prevIdx) else { return nil }
        return items[prevIdx]
    }

    public func nextIndex(manual: Bool) -> Int? {
        guard let idx = currentIndex, !items.isEmpty else { return nil }
        if !manual && repeatMode == .one {
            return idx
        }
        if idx + 1 < items.count {
            return idx + 1
        }
        if repeatMode == .all {
            return 0
        }
        return nil
    }

    public func previousIndex() -> Int? {
        guard let idx = currentIndex, !items.isEmpty else { return nil }
        if idx > 0 {
            return idx - 1
        }
        if repeatMode == .all {
            return items.count - 1
        }
        return nil
    }
}

/// Pure, crash-free reducer for all queue mutations (Play, Play Next, Add to Queue, Move, Remove, Shuffle).
public enum QueueEngine {

    /// Assigns a fresh unique `queueEntryId` and target `QueueTier` to a song.
    private static func stamped(_ song: Song, tier: QueueTier) -> Song {
        var copy = song
        copy.queueTier = tier
        copy.queueEntryId = UUID().uuidString
        return copy
    }

    /// Starts playback from a collection at `startIndex`.
    public static func startContext(
        songs: [Song],
        startIndex: Int = 0,
        shuffle: Bool = false,
        repeatMode: RepeatMode = .off
    ) -> QueueState {
        guard !songs.isEmpty else {
            return QueueState(repeatMode: repeatMode)
        }
        let clampedStart = max(0, min(songs.count - 1, startIndex))
        let stampedSongs = songs.map { stamped($0, tier: .context) }
        let originalOrder = stampedSongs.compactMap(\.queueEntryId)

        if !shuffle {
            return QueueState(
                items: stampedSongs,
                currentIndex: clampedStart,
                isShuffled: false,
                repeatMode: repeatMode,
                unshuffledContextOrder: originalOrder
            )
        }

        let current = stampedSongs[clampedStart]
        var remaining = stampedSongs
        remaining.remove(at: clampedStart)
        remaining.shuffle()
        return QueueState(
            items: [current] + remaining,
            currentIndex: 0,
            isShuffled: true,
            repeatMode: repeatMode,
            unshuffledContextOrder: originalOrder
        )
    }

    /// Builds a one-off playback queue matching Android `QueueTimeline.buildOneOffQueue`:
    /// `[tappedSong (.context)] + upcoming (.userQueue & .appendQueue)`.
    /// Prevents Search / single-track taps from flooding the queue with unrelated search results
    /// while preserving any songs the user explicitly queued via Play Next / Add to Queue.
    public static func buildOneOffQueue(
        from state: QueueState,
        tappedSong: Song
    ) -> QueueState {
        let tapped = stamped(tappedSong, tier: .context)
        let upcomingUser: [Song]
        if let current = state.currentIndex, state.items.indices.contains(current) {
            upcomingUser = state.items[(current + 1)...].filter {
                $0.queueTier == .userQueue || $0.queueTier == .appendQueue
            }
        } else {
            upcomingUser = []
        }
        return QueueState(
            items: [tapped] + upcomingUser,
            currentIndex: 0,
            isShuffled: false,
            repeatMode: state.repeatMode,
            unshuffledContextOrder: [tapped.queueEntryId].compactMap { $0 }
        )
    }

    /// Finds the insertion index for user-queued tracks matching upstream `QueueTimeline.findUserQueueInsertionIndex`.
    /// - "Play Next" (`isNext: true`) inserts at the head of `.userQueue` (immediately after `currentIndex`).
    /// - "Add to Queue" (`isNext: false`) inserts at the tail of `.userQueue` (FIFO order, ahead of
    ///   `.context`, legacy `.appendQueue`, and `.autoplay`).
    public static func findUserQueueInsertionIndex(
        timeline: [Song],
        currentIndex: Int,
        isNext: Bool
    ) -> Int {
        if timeline.isEmpty { return 0 }
        let start = max(0, min(timeline.count, currentIndex + 1))
        if isNext { return start }
        for i in stride(from: timeline.count - 1, through: start, by: -1) {
            if timeline[i].queueTier == .userQueue {
                return i + 1
            }
        }
        return start
    }

    /// Inserts a track at the head of the `USER_QUEUE` tier (immediately after `currentIndex`).
    public static func playNext(_ song: Song, in state: QueueState) -> QueueState {
        var next = state
        let entry = stamped(song, tier: .userQueue)
        guard let current = next.currentIndex, next.items.indices.contains(current) else {
            next.items = [entry]
            next.currentIndex = 0
            return next
        }
        let insertAt = findUserQueueInsertionIndex(timeline: next.items, currentIndex: current, isNext: true)
        next.items.insert(entry, at: insertAt)
        return next
    }

    /// Appends a track to the tail of `USER_QUEUE` (FIFO order, ahead of `.context`, legacy `.appendQueue`, and `.autoplay`).
    public static func addToQueue(_ song: Song, in state: QueueState) -> QueueState {
        var next = state
        let entry = stamped(song, tier: .userQueue)
        guard !next.items.isEmpty else {
            next.items = [entry]
            next.currentIndex = 0
            return next
        }
        let current = next.currentIndex ?? -1
        let insertAt = findUserQueueInsertionIndex(timeline: next.items, currentIndex: current, isNext: false)
        next.items.insert(entry, at: insertAt)
        if next.currentIndex == nil {
            next.currentIndex = 0
        }
        return next
    }

    /// Removes the item at `index` safely, keeping `currentIndex` valid.
    public static func remove(at index: Int, in state: QueueState) -> QueueState {
        var next = state
        guard next.items.indices.contains(index) else { return next }
        next.items.remove(at: index)
        guard !next.items.isEmpty else {
            next.currentIndex = nil
            return next
        }
        if let current = next.currentIndex {
            if index < current {
                next.currentIndex = current - 1
            } else if index == current {
                next.currentIndex = min(current, next.items.count - 1)
            }
        }
        return next
    }

    /// Moves an item safely without corrupting `currentIndex`.
    public static func move(from source: Int, to destination: Int, in state: QueueState) -> QueueState {
        var next = state
        guard next.items.indices.contains(source),
              destination >= 0, destination < next.items.count,
              source != destination else {
            return next
        }
        let previousCurrent = next.currentIndex
        let currentId = next.currentSong?.queueEntryId
        let moved = next.items.remove(at: source)
        next.items.insert(moved, at: destination)
        if let currentId, let newIdx = next.items.firstIndex(where: { $0.queueEntryId == currentId }) {
            next.currentIndex = newIdx
        } else if let current = previousCurrent {
            if source == current {
                next.currentIndex = destination
            } else if source < current && destination >= current {
                next.currentIndex = current - 1
            } else if source > current && destination <= current {
                next.currentIndex = current + 1
            }
        }
        return next
    }

    /// Toggles shuffle while keeping the currently playing track and manual `USER_QUEUE` intact.
    public static func toggleShuffle(in state: QueueState) -> QueueState {
        var next = state
        guard let currentIdx = next.currentIndex, next.items.indices.contains(currentIdx) else {
            next.isShuffled.toggle()
            return next
        }
        let current = next.items[currentIdx]
        let prefix = Array(next.items[0...currentIdx])
        let upcoming = Array(next.items[(currentIdx + 1)...])

        let userQueued = upcoming.filter { $0.queueTier == .userQueue }
        let appendQueued = upcoming.filter { $0.queueTier == .appendQueue }
        let autoplay = upcoming.filter { $0.queueTier == .autoplay }
        var contextUpcoming = upcoming.filter { $0.queueTier == .context }

        if !next.isShuffled {
            next.isShuffled = true
            contextUpcoming.shuffle()
            next.items = prefix + userQueued + contextUpcoming + appendQueued + autoplay
        } else {
            next.isShuffled = false
            let orderRank = Dictionary(
                next.unshuffledContextOrder.enumerated().map { ($1, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            // Restore all context items relative to current track in original order
            let allContext = next.items.filter { $0.queueTier == .context }
            let sortedContext = allContext.sorted { lhs, rhs in
                let lRank = lhs.queueEntryId.flatMap { orderRank[$0] } ?? Int.max
                let rRank = rhs.queueEntryId.flatMap { orderRank[$0] } ?? Int.max
                return lRank < rRank
            }
            if current.queueTier == .context,
               let currentEntryId = current.queueEntryId,
               let restoredCurrentIdx = sortedContext.firstIndex(where: { $0.queueEntryId == currentEntryId }) {
                let before = Array(sortedContext[0...restoredCurrentIdx])
                let after = Array(sortedContext[(restoredCurrentIdx + 1)...])
                next.items = before + userQueued + after + appendQueued + autoplay
                next.currentIndex = restoredCurrentIdx
            } else {
                // Current track is non-context (e.g. Play Next / Add to Queue): keep played prefix
                // intact and restore only upcoming context tracks so played tracks are never duplicated.
                let sortedUpcomingContext = contextUpcoming.sorted { lhs, rhs in
                    let lRank = lhs.queueEntryId.flatMap { orderRank[$0] } ?? Int.max
                    let rRank = rhs.queueEntryId.flatMap { orderRank[$0] } ?? Int.max
                    return lRank < rRank
                }
                next.items = prefix + userQueued + sortedUpcomingContext + appendQueued + autoplay
            }
        }
        return next
    }

    /// Appends music-only Autoplay tracks at the end of the queue as `.autoplay` tier.
    public static func appendAutoplay(_ songs: [Song], in state: QueueState) -> QueueState {
        guard !songs.isEmpty else { return state }
        var next = state
        let stampedSongs = songs.map { stamped($0, tier: .autoplay) }
        next.items.append(contentsOf: stampedSongs)
        if next.currentIndex == nil, !next.items.isEmpty {
            next.currentIndex = 0
        }
        return next
    }

    // MARK: - Visible Queue History Index Mapping

    /// Returns the true `QueueState.items` indices visible in Queue views, hiding already-played tracks
    /// (`index < currentIndex`) when `showHistory == false`.
    public static func visibleQueueIndices(
        itemCount: Int,
        currentIndex: Int?,
        showHistory: Bool
    ) -> [Int] {
        guard itemCount > 0 else { return [] }
        if showHistory {
            return Array(0..<itemCount)
        }
        let start = max(0, min(itemCount, currentIndex ?? 0))
        return Array(start..<itemCount)
    }

    /// Maps a SwiftUI `List` `.onMove(sourceOffset, destinationOffset)` inside a filtered `visibleIndices`
    /// slice back to the true `(from, to)` indices in `QueueState.items`.
    public static func mapVisibleMove(
        visibleIndices: [Int],
        sourceOffset: Int,
        destinationOffset: Int
    ) -> (from: Int, to: Int)? {
        guard visibleIndices.indices.contains(sourceOffset) else { return nil }
        let clampedDest = max(0, min(visibleIndices.count, destinationOffset))
        let targetVisibleOffset = clampedDest > sourceOffset ? clampedDest - 1 : clampedDest
        guard visibleIndices.indices.contains(targetVisibleOffset) else { return nil }
        let realFrom = visibleIndices[sourceOffset]
        let realTo = visibleIndices[targetVisibleOffset]
        return (realFrom, realTo)
    }
}

/// Pure, deterministic radio / autoplay queue filter matching Android `QueueBuilder.kt`.
/// Keeps music tracks (`!isVideo`) ahead of videos, deduplicates audio/video cuts of the
/// same recording, and caps per-artist repetition so stations stay varied.
public enum QueueBuilder {
    /// Maximum tracks by any non-seed artist in a single batch.
    public static let perArtistLimit = 2
    /// Maximum tracks by the seed track's artist in a single batch.
    public static let seedArtistLimit = 4
    /// Minimum videos needed before a video-seeded station stays video-only.
    public static let minVideoStation = 3

    /// Android `Autoplay.takesVideos(seed)` parity:
    /// A queue/station continues with music videos ONLY when the seed track itself is a user-selected
    /// music video (`seed.isVideo`), "Prefer music-only version" (`preferAudioOnly`) is OFF, and the
    /// listener is not inside a Listen Together party.
    public static func takesVideos(
        seed: Song,
        preferAudioOnly: Bool,
        inParty: Bool = false
    ) -> Bool {
        seed.isVideo && !preferAudioOnly && !inParty
    }

    /// Returns up to `limit` songs from `candidates` worth appending after `existing`:
    /// music-only (`!isVideo`) unless `preferVideos` is true, deduplicated by recording,
    /// and capped per artist.
    public static func extend(
        existing: [Song],
        candidates: [Song],
        limit: Int,
        preferVideos: Bool = false
    ) -> [Song] {
        guard limit > 0, !candidates.isEmpty else { return [] }
        var taken = existing
        var perArtist: [String: Int] = [:]
        let seedArtists = existing.last.map { artistSet($0.artist) } ?? []
        var out: [Song] = []
        out.reserveCapacity(min(limit, candidates.count))

        let songsOnly = candidates.filter { !$0.isVideo }
        let videosOnly = candidates.filter { $0.isVideo }
        let ordered: [Song]
        if preferVideos && videosOnly.count >= minVideoStation {
            ordered = videosOnly
        } else if preferVideos {
            ordered = candidates
        } else {
            ordered = songsOnly.isEmpty ? candidates : songsOnly
        }

        for candidate in ordered {
            if out.count >= limit { break }
            if taken.contains(where: { isSameRecording($0, candidate) }) { continue }

            let artists = artistSet(candidate.artist)
            if let key = artists.min() {
                let cap = artists.contains(where: { seedArtists.contains($0) })
                    ? seedArtistLimit
                    : perArtistLimit
                let played = perArtist[key] ?? 0
                if played >= cap { continue }
                perArtist[key] = played + 1
            }

            taken.append(candidate)
            out.append(candidate)
        }
        return out
    }

    /// Whether two songs represent the same recording (catches audio/video pairs with different IDs).
    public static func isSameRecording(_ a: Song, _ b: Song) -> Bool {
        if a.videoId == b.videoId { return true }
        let title = normalisedTitle(a.title)
        if title.isEmpty || title != normalisedTitle(b.title) { return false }
        let left = artistSet(a.artist)
        let right = artistSet(b.artist)
        return left.isEmpty || right.isEmpty || left.contains(where: { right.contains($0) })
    }

    /// Normalises upload noise (`Official Video`, `(From "...")`, `[4K]`) while keeping remix/cover tags.
    public static func normalisedTitle(_ raw: String) -> String {
        var s = raw.lowercased()
        if let pipeRange = s.range(of: " | ") {
            s = String(s[..<pipeRange.lowerBound])
        }
        s = replaceRegex(noisePattern, in: s, with: " ")
        s = replaceRegex(punctuationPattern, in: s, with: " ")
        s = replaceRegex(spacesPattern, in: s, with: " ")
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Splits artist billing into a canonical set so billing order does not matter.
    public static func artistSet(_ raw: String) -> Set<String> {
        let cleaned = replaceRegex(topicPattern, in: raw.lowercased(), with: " ")
        let parts = splitArtists(cleaned)
        var result = Set<String>()
        for part in parts {
            let norm = replaceRegex(spacesPattern, in: replaceRegex(punctuationPattern, in: part, with: " "), with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !norm.isEmpty {
                result.insert(norm)
            }
        }
        return result
    }

    private static let noisePattern =
        #"\((?:official|lyric|lyrics|lyrical|audio|video|visuali[sz]er|full song|hd|4k)[^)]*\)|\(from[^)]*\)|\[[^\]]*\]|\b(?:official (?:video|audio|music video)|lyrical video|full video|4k video)\b"#
    private static let topicPattern = #"\s*-\s*topic\b"#
    private static let punctuationPattern = #"[^\p{L}\p{N}]+"#
    private static let spacesPattern = #"\s+"#
    private static let artistSeparators = [",", "&", "·", "•", ";", " feat", " ft.", " ft ", " x ", " with "]

    private static func splitArtists(_ input: String) -> [String] {
        var chunks = [input]
        for sep in artistSeparators {
            chunks = chunks.flatMap { $0.components(separatedBy: sep) }
        }
        return chunks
    }

    private static func replaceRegex(_ pattern: String, in input: String, with replacement: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return input
        }
        let range = NSRange(input.startIndex..., in: input)
        return regex.stringByReplacingMatches(in: input, options: [], range: range, withTemplate: replacement)
    }
}
