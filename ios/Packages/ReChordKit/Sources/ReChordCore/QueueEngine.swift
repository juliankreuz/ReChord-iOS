// ReChordCore — Pure deterministic 4-tier playback queue engine.
// Single write owner for queue ordering, Play Next, Add to Queue, Shuffle, and Undo.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation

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

    /// Inserts a track into the `USER_QUEUE` tier immediately after existing `USER_QUEUE` items following `currentIndex`.
    public static func playNext(_ song: Song, in state: QueueState) -> QueueState {
        var next = state
        let entry = stamped(song, tier: .userQueue)
        guard let current = next.currentIndex, next.items.indices.contains(current) else {
            next.items = [entry]
            next.currentIndex = 0
            return next
        }
        var insertAt = current + 1
        while insertAt < next.items.count && next.items[insertAt].queueTier == .userQueue {
            insertAt += 1
        }
        next.items.insert(entry, at: insertAt)
        return next
    }

    /// Appends a track into `APPEND_QUEUE` right before any `AUTOPLAY` items.
    public static func addToQueue(_ song: Song, in state: QueueState) -> QueueState {
        var next = state
        let entry = stamped(song, tier: .appendQueue)
        guard !next.items.isEmpty else {
            next.items = [entry]
            next.currentIndex = 0
            return next
        }
        let autoplayStart = next.items.firstIndex(where: { $0.queueTier == .autoplay }) ?? next.items.count
        next.items.insert(entry, at: autoplayStart)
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
        let currentId = next.currentSong?.queueEntryId
        let moved = next.items.remove(at: source)
        next.items.insert(moved, at: destination)
        if let currentId, let newIdx = next.items.firstIndex(where: { $0.queueEntryId == currentId }) {
            next.currentIndex = newIdx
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
                uniqueKeysWithValues: next.unshuffledContextOrder.enumerated().map { ($1, $0) }
            )
            // Restore all context items relative to current track in original order
            let allContext = next.items.filter { $0.queueTier == .context }
            let sortedContext = allContext.sorted { lhs, rhs in
                let lRank = lhs.queueEntryId.flatMap { orderRank[$0] } ?? Int.max
                let rRank = rhs.queueEntryId.flatMap { orderRank[$0] } ?? Int.max
                return lRank < rRank
            }
            if let restoredCurrentIdx = sortedContext.firstIndex(where: { $0.queueEntryId == current.queueEntryId }) {
                let before = Array(sortedContext[0...restoredCurrentIdx])
                let after = Array(sortedContext[(restoredCurrentIdx + 1)...])
                next.items = before + userQueued + after + appendQueued + autoplay
                next.currentIndex = restoredCurrentIdx
            } else {
                next.items = prefix + userQueued + sortedContext.filter { $0.queueEntryId != current.queueEntryId } + appendQueued + autoplay
            }
        }
        return next
    }
}
