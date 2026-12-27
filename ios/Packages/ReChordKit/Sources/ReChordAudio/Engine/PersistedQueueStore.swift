// ReChordAudio — Race-free cold-start playback queue & position persistence (Android f4443265 parity).
// Saves a bounded window around the active track atomically to Application Support and guarantees
// that an empty launch state never overwrites a persisted queue before cold-start restore finishes.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import ReChordCore

/// Codable snapshot of the active queue window and playhead position.
public struct PersistedQueueSnapshot: Codable, Sendable, Equatable {
    public let items: [Song]
    public let currentIndex: Int?
    public let positionSeconds: Double
    public let isShuffled: Bool
    public let repeatMode: RepeatMode
    public let unshuffledContextOrder: [String]
    public let savedAt: Date

    public init(
        items: [Song],
        currentIndex: Int?,
        positionSeconds: Double,
        isShuffled: Bool,
        repeatMode: RepeatMode,
        unshuffledContextOrder: [String],
        savedAt: Date = Date()
    ) {
        self.items = items
        self.currentIndex = currentIndex
        self.positionSeconds = positionSeconds.isFinite ? max(0, positionSeconds) : 0
        self.isShuffled = isShuffled
        self.repeatMode = repeatMode
        self.unshuffledContextOrder = unshuffledContextOrder
        self.savedAt = savedAt
    }

    /// Builds a bounded window snapshot around `queue.currentIndex` (up to 50 tracks behind and
    /// `QueueWindowConstants.windowAhead` ahead, capped at 200 items) so persistence stays fast and compact.
    public static func from(
        queue: QueueState,
        positionSeconds: Double,
        maxBehind: Int = 50,
        maxAhead: Int = QueueWindowConstants.windowAhead
    ) -> PersistedQueueSnapshot? {
        guard !queue.items.isEmpty else { return nil }
        let idx = queue.currentIndex.map { max(0, min(queue.items.count - 1, $0)) } ?? 0
        let start = max(0, idx - maxBehind)
        let end = min(queue.items.count, idx + maxAhead + 1)
        let slice = Array(queue.items[start..<end])
        let remappedIndex = idx - start
        let sliceEntryIds = Set(slice.compactMap(\.queueEntryId))
        let filteredOrder = queue.unshuffledContextOrder.filter { sliceEntryIds.contains($0) }
        return PersistedQueueSnapshot(
            items: slice,
            currentIndex: slice.indices.contains(remappedIndex) ? remappedIndex : nil,
            positionSeconds: positionSeconds,
            isShuffled: queue.isShuffled,
            repeatMode: queue.repeatMode,
            unshuffledContextOrder: filteredOrder
        )
    }

    /// Reconstructs a `QueueState`, optionally filtering out online-only tracks when `localOnly` is active.
    public func restoredQueue(localOnly: Bool) -> (queue: QueueState, positionSeconds: Double)? {
        guard !items.isEmpty else { return nil }
        if !localOnly {
            let clampedIndex = currentIndex.map { max(0, min(items.count - 1, $0)) } ?? 0
            let state = QueueState(
                items: items,
                currentIndex: clampedIndex,
                isShuffled: isShuffled,
                repeatMode: repeatMode,
                unshuffledContextOrder: unshuffledContextOrder
            )
            return (state, positionSeconds)
        }

        let currentSongId = currentIndex.flatMap { items.indices.contains($0) ? items[$0].id : nil }
        let localItems = items.filter { song in
            if song.sourceKind == .jellyfin || song.sourceKind == .webdav || song.sourceKind == .smb {
                return true
            }
            return song.localURL?.isFileURL == true
        }
        guard !localItems.isEmpty else { return nil }
        let remappedIdx = currentSongId.flatMap { id in localItems.firstIndex(where: { $0.id == id }) } ?? 0
        let keptEntryIds = Set(localItems.compactMap(\.queueEntryId))
        let state = QueueState(
            items: localItems,
            currentIndex: remappedIdx,
            isShuffled: isShuffled,
            repeatMode: repeatMode,
            unshuffledContextOrder: unshuffledContextOrder.filter { keptEntryIds.contains($0) }
        )
        let keptPosition = (currentSongId != nil && localItems[remappedIdx].id == currentSongId) ? positionSeconds : 0
        return (state, keptPosition)
    }
}

/// Actor-isolated disk store for cold-start queue restoration with an explicit restore gate.
public actor PersistedQueueStore {
    public static let shared = PersistedQueueStore()

    private let storageURL: URL
    private var hasCompletedRestore = false
    private var lastSavedGeneration: UInt64 = 0

    public init(storageURL: URL? = nil) {
        if let storageURL {
            self.storageURL = storageURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            let dir = appSupport.appendingPathComponent("ReChord/Playback", isDirectory: true)
            self.storageURL = dir.appendingPathComponent("queue_state_v1.json")
        }
    }

    /// Loads the persisted queue snapshot and opens the write gate for subsequent saves.
    public func loadForColdStart(localOnly: Bool) -> (queue: QueueState, positionSeconds: Double)? {
        defer { hasCompletedRestore = true }
        guard FileManager.default.fileExists(atPath: storageURL.path),
              let data = try? Data(contentsOf: storageURL),
              !data.isEmpty,
              let snapshot = try? JSONDecoder().decode(PersistedQueueSnapshot.self, from: data) else {
            return nil
        }
        return snapshot.restoredQueue(localOnly: localOnly)
    }

    /// Persists `snapshot` atomically. When `allowBeforeRestore` is false, writes are ignored until
    /// cold-start restore has completed so launch-time empty state never wipes a saved queue.
    /// When `generation` is provided, older out-of-order writes are dropped so newer snapshots are never overwritten.
    public func save(
        _ snapshot: PersistedQueueSnapshot?,
        allowBeforeRestore: Bool = false,
        generation: UInt64? = nil
    ) {
        guard hasCompletedRestore || allowBeforeRestore else { return }
        if let generation {
            guard generation >= lastSavedGeneration else { return }
            lastSavedGeneration = generation
        }
        if allowBeforeRestore {
            hasCompletedRestore = true
        }
        let fm = FileManager.default
        guard let snapshot, !snapshot.items.isEmpty else {
            try? fm.removeItem(at: storageURL)
            return
        }
        let dir = storageURL.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let encoded = try? JSONEncoder().encode(snapshot) else { return }
        try? encoded.write(to: storageURL, options: [.atomic])
    }
}

extension ReChordPlayerEngine {
    /// Restores the last saved queue and playhead position on cold start without waking audio hardware.
    /// If the user already started playback or mutated the queue before restore completes, the restored
    /// snapshot is discarded so user intent is never overwritten.
    public func restorePersistedQueueIfNeeded() async {
        guard !didMutateQueueSinceLaunch, queue.items.isEmpty else {
            hasCompletedColdStartRestore = true
            return
        }
        guard let restored = await queueStore.loadForColdStart(localOnly: isLocalOnlyMode) else {
            hasCompletedColdStartRestore = true
            return
        }
        guard !didMutateQueueSinceLaunch, queue.items.isEmpty else {
            hasCompletedColdStartRestore = true
            return
        }
        queue = restored.queue
        let restoredSong = queue.currentSong
        let duration = restoredSong?.durationSeconds ?? 0
        let clampedPos: Double = {
            guard restored.positionSeconds.isFinite && restored.positionSeconds > 0 else { return 0 }
            return duration > 0 ? min(duration, restored.positionSeconds) : restored.positionSeconds
        }()
        clock.duration = max(0, duration)
        clock.currentTime = clampedPos
        if let restoredSong, clampedPos > 1.0 {
            pendingRestoredStartOffset = (videoId: restoredSong.videoId, seconds: clampedPos)
        } else {
            pendingRestoredStartOffset = nil
        }
        hasCompletedColdStartRestore = true
        updateNowPlayingMetadata(refreshLiveClock: false)
    }

    /// Consumes a one-shot restored start offset matching `song` when the user presses Play after cold start.
    func consumePendingRestoredStartOffset(for song: Song) -> Double? {
        guard let pending = pendingRestoredStartOffset else { return nil }
        pendingRestoredStartOffset = nil
        guard pending.videoId == song.videoId, pending.seconds.isFinite, pending.seconds >= 0 else {
            return nil
        }
        return pending.seconds
    }

    /// Schedules a debounced (or immediate) atomic write of the current queue window and playhead position.
    func schedulePersistQueue(fromUserMutation: Bool = true, immediate: Bool = false) {
        if fromUserMutation {
            didMutateQueueSinceLaunch = true
        }
        guard didMutateQueueSinceLaunch || hasCompletedColdStartRestore else { return }
        queuePersistTask?.cancel()
        queuePersistGeneration &+= 1
        let generation = queuePersistGeneration
        let allowBeforeRestore = didMutateQueueSinceLaunch
        let store = queueStore
        if immediate {
            let snapshot = PersistedQueueSnapshot.from(queue: queue, positionSeconds: clock.currentTime)
            queuePersistTask = Task {
                guard !Task.isCancelled else { return }
                await store.save(snapshot, allowBeforeRestore: allowBeforeRestore, generation: generation)
            }
            return
        }
        queuePersistTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(600))
            } catch {
                return
            }
            guard let self, !Task.isCancelled, self.queuePersistGeneration == generation else { return }
            let snapshot = PersistedQueueSnapshot.from(queue: self.queue, positionSeconds: self.clock.currentTime)
            let allow = self.didMutateQueueSinceLaunch
            await store.save(snapshot, allowBeforeRestore: allow, generation: generation)
        }
    }

    /// Immediately persists the current queue and live playhead position (called on app backgrounding).
    public func persistQueueNow() {
        guard didMutateQueueSinceLaunch || hasCompletedColdStartRestore else { return }
        let livePosition: Double = {
            if isPlaying && usingRemoteTransport && remotePlayer.audioPlayer != nil {
                let live = remotePlayer.currentSeconds()
                if live.isFinite && live > 0 {
                    return clock.duration > 0 ? min(clock.duration, live) : live
                }
            }
            return clock.currentTime
        }()
        queuePersistTask?.cancel()
        queuePersistGeneration &+= 1
        let generation = queuePersistGeneration
        let snapshot = PersistedQueueSnapshot.from(queue: queue, positionSeconds: livePosition)
        let allowBeforeRestore = didMutateQueueSinceLaunch
        let store = queueStore
        queuePersistTask = Task {
            guard !Task.isCancelled else { return }
            await store.save(snapshot, allowBeforeRestore: allowBeforeRestore, generation: generation)
        }
    }
}
