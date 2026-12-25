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

    public var isWriteLocked: Bool { writesLocked }
    private var hasHydratedFromDisk = false
    private var hydrationTask: Task<Void, Never>?
    private var pendingDeletedIds: Set<String> = []
    private var pendingRenamedTitles: [String: String] = [:]
    private var hasPendingMutationsBeforeHydration = false

    private enum DiskLoadResult: Sendable {
        case empty
        case loaded([ImportedLocalPlaylist])
        case corrupt
    }

    public init(storageURL: URL? = nil, deferDiskLoad: Bool = false) {
        if let storageURL {
            self.storageURL = storageURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            let dir = appSupport.appendingPathComponent("ReChord/ImportedPlaylists", isDirectory: true)
            if !deferDiskLoad {
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            }
            self.storageURL = dir.appendingPathComponent("imported_playlists_v1.json")
        }
        if !deferDiskLoad {
            load()
            hasHydratedFromDisk = true
        }
    }

    /// Loads persisted imported playlists off `@MainActor` when initialized with `deferDiskLoad: true`,
    /// merging any in-memory additions/renames/deletes made before hydration completed without clobbering disk data.
    public func hydrateFromDiskIfNeeded() async {
        if hasHydratedFromDisk { return }
        if let existingTask = hydrationTask {
            await existingTask.value
            return
        }
        let url = storageURL
        let task = Task { @MainActor [weak self] in
            let result = await Task.detached(priority: .utility) {
                Self.readFromDisk(at: url)
            }.value
            guard let self else { return }
            self.applyHydratedDiskResult(result)
            self.hydrationTask = nil
        }
        hydrationTask = task
        await task.value
    }

    @discardableResult
    public func savePlaylist(title: String, songs: [Song]) -> ImportedLocalPlaylist {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = trimmed.isEmpty ? "Imported Playlist" : trimmed
        let created = ImportedLocalPlaylist(title: resolvedTitle, songs: songs)
        playlists.insert(created, at: 0)
        if hasHydratedFromDisk {
            persist()
        } else {
            hasPendingMutationsBeforeHydration = true
        }
        return created
    }

    public func renamePlaylist(id: String, title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let idx = playlists.firstIndex(where: { $0.id == id }) {
            playlists[idx].title = trimmed
            if hasHydratedFromDisk {
                persist()
            } else {
                pendingRenamedTitles[id] = trimmed
                hasPendingMutationsBeforeHydration = true
            }
        } else if !hasHydratedFromDisk {
            pendingRenamedTitles[id] = trimmed
            hasPendingMutationsBeforeHydration = true
        }
    }

    public func deletePlaylist(id: String) {
        let before = playlists.count
        playlists.removeAll { $0.id == id }
        if hasHydratedFromDisk {
            if playlists.count != before {
                persist()
            }
        } else {
            pendingDeletedIds.insert(id)
            pendingRenamedTitles.removeValue(forKey: id)
            hasPendingMutationsBeforeHydration = true
        }
    }

    public func playlist(forBrowseId browseId: String) -> ImportedLocalPlaylist? {
        playlists.first { $0.browseId == browseId }
    }

    private func load() {
        applyHydratedDiskResult(Self.readFromDisk(at: storageURL))
    }

    private func applyHydratedDiskResult(_ result: DiskLoadResult) {
        hasHydratedFromDisk = true
        switch result {
        case .corrupt:
            // Preserve the unreadable file on disk rather than silently clobbering user data.
            writesLocked = true
        case .empty:
            if hasPendingMutationsBeforeHydration {
                persist()
            }
        case .loaded(let diskPlaylists):
            let pendingCreated = playlists
            let createdIds = Set(pendingCreated.map(\.id))
            var mergedDisk: [ImportedLocalPlaylist] = []
            mergedDisk.reserveCapacity(diskPlaylists.count)
            for var item in diskPlaylists {
                if pendingDeletedIds.contains(item.id) || createdIds.contains(item.id) {
                    continue
                }
                if let renamed = pendingRenamedTitles[item.id] {
                    item.title = renamed
                }
                mergedDisk.append(item)
            }
            playlists = pendingCreated + mergedDisk
            if hasPendingMutationsBeforeHydration {
                persist()
            }
        }
        pendingDeletedIds.removeAll()
        pendingRenamedTitles.removeAll()
        hasPendingMutationsBeforeHydration = false
    }

    nonisolated private static func readFromDisk(at url: URL) -> DiskLoadResult {
        guard FileManager.default.fileExists(atPath: url.path) else { return .empty }
        do {
            let data = try Data(contentsOf: url)
            guard !data.isEmpty else { return .empty }
            switch ReChordPersistenceCodable.decodeLossyArray(ImportedLocalPlaylist.self, from: data) {
            case .empty:
                return .empty
            case .loaded(let decoded, let dropped):
                if dropped > 0 {
                    ReChordPersistenceCodable.quarantineCorruptFile(at: url)
                }
                return .loaded(decoded)
            case .corrupt:
                ReChordPersistenceCodable.quarantineCorruptFile(at: url)
                return .corrupt
            }
        } catch {
            ReChordPersistenceCodable.quarantineCorruptFile(at: url)
            return .corrupt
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
