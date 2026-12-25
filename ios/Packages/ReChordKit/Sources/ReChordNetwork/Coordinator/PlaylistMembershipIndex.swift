// ReChordNetwork — Deterministic playlist membership index & pending optimistic mutation overlay.
// Aligned with upstream ReChord v1.31.0 PlaylistMembershipIndex.kt & PlaylistPendingMutations.kt.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation

/// An in-flight or recently committed playlist add/remove overlay so UI shows accurate membership
/// immediately without waiting for YouTube Music server propagation.
public struct PendingPlaylistMutation: Sendable, Equatable {
    public enum Kind: String, Sendable, Equatable {
        case add
        case remove
    }

    public let playlistId: String
    public let videoId: String
    public let kind: Kind
    public let createdAt: Date

    public init(playlistId: String, videoId: String, kind: Kind, createdAt: Date = Date()) {
        self.playlistId = playlistId
        self.videoId = videoId
        self.kind = kind
        self.createdAt = createdAt
    }
}

/// Pure, deterministic index mapping `playlistId -> Set<videoId>` with a bounded pending-mutation overlay.
public struct PlaylistMembershipIndex: Sendable, Equatable {
    public static let pendingTTLSeconds: TimeInterval = 45.0

    private var serverMembership: [String: Set<String>] = [:]
    private var pendingMutations: [PendingPlaylistMutation] = []

    public init(serverMembership: [String: Set<String>] = [:]) {
        self.serverMembership = serverMembership
    }

    /// True if a server snapshot has been hydrated for `playlistId`.
    public func hasServerSnapshot(for playlistId: String) -> Bool {
        serverMembership[playlistId] != nil
    }

    /// Replaces the known server membership for `playlistId` and clears settled pending mutations.
    public mutating func updateServerSnapshot(
        playlistId: String,
        videoIds: Set<String>,
        now: Date = Date()
    ) {
        serverMembership[playlistId] = videoIds
        pruneExpired(now: now)
        pendingMutations.removeAll { mutation in
            guard mutation.playlistId == playlistId else { return false }
            switch mutation.kind {
            case .add:
                return videoIds.contains(mutation.videoId)
            case .remove:
                return !videoIds.contains(mutation.videoId)
            }
        }
    }

    /// Records an optimistic local mutation (add or remove) for one or more tracks.
    public mutating func recordMutation(
        playlistId: String,
        videoIds: [String],
        kind: PendingPlaylistMutation.Kind,
        now: Date = Date()
    ) {
        pruneExpired(now: now)
        for vid in videoIds where !vid.isEmpty {
            pendingMutations.removeAll { $0.playlistId == playlistId && $0.videoId == vid }
            pendingMutations.append(
                PendingPlaylistMutation(playlistId: playlistId, videoId: vid, kind: kind, createdAt: now)
            )
        }
    }

    /// Effective membership set for `playlistId` combining server snapshot and active pending mutations.
    public func effectiveVideoIds(for playlistId: String, now: Date = Date()) -> Set<String> {
        var result = serverMembership[playlistId] ?? []
        for mutation in pendingMutations where mutation.playlistId == playlistId {
            guard now.timeIntervalSince(mutation.createdAt) <= Self.pendingTTLSeconds else { continue }
            switch mutation.kind {
            case .add:
                result.insert(mutation.videoId)
            case .remove:
                result.remove(mutation.videoId)
            }
        }
        return result
    }

    /// True if `videoId` is already in `playlistId` (server snapshot + pending mutations).
    public func contains(videoId: String, in playlistId: String, now: Date = Date()) -> Bool {
        effectiveVideoIds(for: playlistId, now: now).contains(videoId)
    }

    /// Returns how many of `videoIds` are already present in `playlistId` (used for bulk duplicate badge).
    public func duplicateCount(of videoIds: [String], in playlistId: String, now: Date = Date()) -> Int {
        guard !videoIds.isEmpty else { return 0 }
        let existing = effectiveVideoIds(for: playlistId, now: now)
        return videoIds.reduce(into: 0) { count, vid in
            if existing.contains(vid) { count += 1 }
        }
    }

    /// Filters `videoIds` down to only those NOT already in `playlistId`.
    public func nonDuplicateVideoIds(from videoIds: [String], for playlistId: String, now: Date = Date()) -> [String] {
        let existing = effectiveVideoIds(for: playlistId, now: now)
        var seen = Set<String>()
        return videoIds.filter { vid in
            !existing.contains(vid) && seen.insert(vid).inserted
        }
    }

    private mutating func pruneExpired(now: Date) {
        pendingMutations.removeAll { now.timeIntervalSince($0.createdAt) > Self.pendingTTLSeconds }
    }
}
