// ReChordCore — Persistent recent search history store (Android SearchHistory parity).
// Stores both entity clicks (Song, Artist, Album, Playlist) and plain text queries,
// capped at 30 items, deduplicated case-insensitively with newest first.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Observation

public enum SearchHistoryEntityType: String, Codable, Sendable, Equatable, CaseIterable {
    case query
    case song
    case artist
    case album
    case playlist
}

public struct SearchHistoryEntry: Identifiable, Codable, Sendable, Equatable, Hashable {
    public let id: String
    public let type: SearchHistoryEntityType
    public let query: String
    public let title: String
    public let subtitle: String
    public let thumbnailURL: String?
    public let song: Song?
    public let browseId: String?
    public let timestampMs: Int64

    public init(
        id: String,
        type: SearchHistoryEntityType,
        query: String,
        title: String,
        subtitle: String = "",
        thumbnailURL: String? = nil,
        song: Song? = nil,
        browseId: String? = nil,
        timestampMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) {
        self.id = id
        self.type = type
        self.query = query
        self.title = title
        self.subtitle = subtitle
        self.thumbnailURL = thumbnailURL
        self.song = song
        self.browseId = browseId
        self.timestampMs = timestampMs
    }

    public static func textQuery(_ query: String, nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) -> SearchHistoryEntry {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return SearchHistoryEntry(
            id: "query:\(trimmed.lowercased())",
            type: .query,
            query: trimmed,
            title: trimmed,
            subtitle: "",
            thumbnailURL: nil,
            song: nil,
            browseId: nil,
            timestampMs: nowMs
        )
    }

    public static func songEntry(_ song: Song, nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) -> SearchHistoryEntry {
        SearchHistoryEntry(
            id: "song:\(song.id)",
            type: .song,
            query: song.title,
            title: song.title,
            subtitle: song.artist,
            thumbnailURL: song.thumbnailURL?.absoluteString,
            song: song,
            browseId: nil,
            timestampMs: nowMs
        )
    }

    public static func browseEntry(
        type: SearchHistoryEntityType,
        browseId: String,
        title: String,
        subtitle: String,
        thumbnailURL: String?,
        nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) -> SearchHistoryEntry {
        SearchHistoryEntry(
            id: "\(type.rawValue):\(browseId)",
            type: type,
            query: title,
            title: title,
            subtitle: subtitle,
            thumbnailURL: thumbnailURL,
            song: nil,
            browseId: browseId,
            timestampMs: nowMs
        )
    }
}

@MainActor
@Observable
public final class SearchHistoryStore {
    public static let shared = SearchHistoryStore()
    public static let maxEntries = 30
    private static let defaultKey = "rechord.search.history.v1"

    private let defaults: UserDefaults
    private let storageKey: String
    private var writesLocked = false

    public private(set) var entries: [SearchHistoryEntry] = []
    public var isWriteLocked: Bool { writesLocked }

    public init(defaults: UserDefaults = .standard, storageKey: String = "rechord.search.history.v1") {
        self.defaults = defaults
        self.storageKey = storageKey
        if let data = defaults.data(forKey: storageKey), !data.isEmpty {
            switch ReChordPersistenceCodable.decodeLossyArray(SearchHistoryEntry.self, from: data) {
            case .empty:
                break
            case .loaded(let decoded, let dropped):
                if dropped > 0 {
                    ReChordPersistenceCodable.quarantineCorruptDefaultsBlob(data, forKey: storageKey, in: defaults)
                }
                self.entries = Array(decoded.prefix(Self.maxEntries))
            case .corrupt:
                ReChordPersistenceCodable.quarantineCorruptDefaultsBlob(data, forKey: storageKey, in: defaults)
                self.writesLocked = true
            }
        }
    }

    /// Queries-only view (used by Add-ons tab, matching Android SearchScreen).
    public var recentQueries: [SearchHistoryEntry] {
        entries.filter { $0.type == .query }
    }

    public func recordQuery(_ rawQuery: String, nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        record(.textQuery(trimmed, nowMs: nowMs))
    }

    public func recordSong(_ song: Song, nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) {
        record(.songEntry(song, nowMs: nowMs))
    }

    public func recordBrowse(
        type: SearchHistoryEntityType,
        browseId: String,
        title: String,
        subtitle: String,
        thumbnailURL: String?,
        nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
    ) {
        guard !browseId.isEmpty, !title.isEmpty else { return }
        record(
            .browseEntry(
                type: type,
                browseId: browseId,
                title: title,
                subtitle: subtitle,
                thumbnailURL: thumbnailURL,
                nowMs: nowMs
            )
        )
    }

    public func record(_ entry: SearchHistoryEntry) {
        let normalizedId = entry.id.lowercased()
        let normalizedQuery = entry.query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var next = entries.filter { existing in
            if existing.id.lowercased() == normalizedId { return false }
            if entry.type == .query && existing.type == .query && existing.query.lowercased() == normalizedQuery {
                return false
            }
            return true
        }
        next.insert(entry, at: 0)
        if next.count > Self.maxEntries {
            next = Array(next.prefix(Self.maxEntries))
        }
        entries = next
        persist()
    }

    public func remove(id: String) {
        let next = entries.filter { $0.id != id }
        guard next.count != entries.count else { return }
        entries = next
        persist()
    }

    public func clearAll() {
        guard !entries.isEmpty || writesLocked else { return }
        writesLocked = false
        entries = []
        defaults.removeObject(forKey: storageKey)
    }

    private func persist() {
        guard !writesLocked else { return }
        if let data = try? JSONEncoder().encode(entries) {
            defaults.set(data, forKey: storageKey)
        }
    }
}
