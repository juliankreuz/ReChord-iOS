// ReChordCore — Persistent store for locally saved / imported playlists (Android LocalPlaylistStore parity).
// Used when importing a playlist link while signed out or as an automatic local fallback if YouTube Music create fails.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Observation

/// A playlist imported from a link and saved locally on-device (shown in Library's "On device" shelf).
public struct ImportedLocalPlaylist: Codable, Sendable, Equatable, Hashable, Identifiable {
    public static let browseIdPrefix = "local:playlist:"
    public static let importedIdPrefix = "sp_local_"

    public let id: String
    public var title: String
    public var songs: [Song]
    public let createdAt: Date

    public var browseId: String { Self.browseIdPrefix + id }
    public var artworkSong: Song? { songs.first }

    public init(
        id: String = Self.importedIdPrefix + UUID().uuidString.lowercased(),
        title: String,
        songs: [Song],
        createdAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.songs = songs
        self.createdAt = createdAt
    }
}

/// Persistent on-device store for imported playlists, matching Android `LocalPlaylistStore`.
@MainActor
@Observable
public final class ImportedPlaylistStore {
    public private(set) var playlists: [ImportedLocalPlaylist] = []

    private let storageURL: URL
    private var writesLocked = false

    public init(storageURL: URL? = nil) {
        if let storageURL {
            self.storageURL = storageURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            let dir = appSupport.appendingPathComponent("ReChord/ImportedPlaylists", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            self.storageURL = dir.appendingPathComponent("imported_playlists_v1.json")
        }
        load()
    }

    @discardableResult
    public func savePlaylist(title: String, songs: [Song]) -> ImportedLocalPlaylist {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = trimmed.isEmpty ? "Imported Playlist" : trimmed
        let created = ImportedLocalPlaylist(title: resolvedTitle, songs: songs)
        playlists.insert(created, at: 0)
        persist()
        return created
    }

    public func renamePlaylist(id: String, title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[idx].title = trimmed
        persist()
    }

    public func deletePlaylist(id: String) {
        let before = playlists.count
        playlists.removeAll { $0.id == id }
        if playlists.count != before {
            persist()
        }
    }

    public func playlist(forBrowseId browseId: String) -> ImportedLocalPlaylist? {
        playlists.first { $0.browseId == browseId }
    }

    private func load() {
        guard FileManager.default.fileExists(atPath: storageURL.path) else { return }
        do {
            let data = try Data(contentsOf: storageURL)
            guard !data.isEmpty else { return }
            let decoded = try JSONDecoder().decode([ImportedLocalPlaylist].self, from: data)
            playlists = decoded
        } catch {
            // Preserve the unreadable file on disk rather than silently clobbering user data.
            writesLocked = true
        }
    }

    private func persist() {
        guard !writesLocked else { return }
        let dir = storageURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(playlists) {
            try? data.write(to: storageURL, options: .atomic)
        }
    }
}
