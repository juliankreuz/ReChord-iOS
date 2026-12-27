import AVFAudio
import AVFoundation
import Foundation
import Observation
import ReChordCore

public enum LocalLibraryError: Error, Sendable, LocalizedError {
    case cueSplitDeleteUnsupported
    case missingFileURL
    case deleteFailed(String)

    public var errorDescription: String? {
        switch self {
        case .cueSplitDeleteUnsupported:
            return "CUE-split tracks share a single album audio file and cannot be deleted individually."
        case .missingFileURL:
            return "This track does not point to a local audio file."
        case .deleteFailed(let msg):
            return "Could not delete audio file: \(msg)"
        }
    }
}

/// Observable store owning the app's Local Hi-Res Library & Security-Scoped Folder Bookmarks.
@MainActor
@Observable
public final class LocalLibraryStore {
    public internal(set) var snapshot: LocalLibrarySnapshot = .empty
    public private(set) var isScanning: Bool = false
    public private(set) var scanProcessedCount: Int = 0
    public private(set) var scanTotalCount: Int = 0
    public private(set) var scanMode: LocalMusicScanMode = .notConfigured
    public private(set) var bookmarkedFolders: [BookmarkedFolder] = []
    public private(set) var excludedFolders: [BookmarkedFolder] = []
    public private(set) var expiredFolderIds: Set<String> = []
    public private(set) var hiddenSongKeys: Set<String> = []
    public var minDurationSeconds: Int = 0

    private let scanner = LocalLibraryScanner()
    private let defaults: UserDefaults
    private var scanTask: Task<Void, Never>?
    private var scanGeneration: Int = 0
    private var pendingRescanMinDuration: Int?

    private static let bookmarksKey = "rechord.library.folderBookmarks"
    private static let excludedKey = "rechord.library.excludedFolders"
    private static let scanModeKey = "rechord.library.scanMode"
    private static let hiddenSongsKey = "rechord.library.hiddenSongs"

    public var isConfigured: Bool {
        scanMode != .notConfigured
    }

    public static var builtInDocumentsURL: URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.bookmarksKey),
           let decoded = try? JSONDecoder().decode([BookmarkedFolder].self, from: data) {
            self.bookmarkedFolders = decoded
        }
        if let data = defaults.data(forKey: Self.excludedKey),
           let decoded = try? JSONDecoder().decode([BookmarkedFolder].self, from: data) {
            self.excludedFolders = decoded
        }
        if let hidden = defaults.array(forKey: Self.hiddenSongsKey) as? [String] {
            self.hiddenSongKeys = Set(hidden)
        }
        if let rawMode = defaults.string(forKey: Self.scanModeKey),
           let mode = LocalMusicScanMode(rawValue: rawMode) {
            self.scanMode = mode
        } else if !self.bookmarkedFolders.isEmpty {
            // Preserve access for existing installations that linked folders before scanMode existed.
            self.scanMode = .allFolders
            defaults.set(LocalMusicScanMode.allFolders.rawValue, forKey: Self.scanModeKey)
        } else {
            self.scanMode = .notConfigured
        }
    }

    public struct ResolvedBookmarkResult: Sendable {
        public let url: URL
        public let refreshedBookmarkData: Data?
    }

    /// Resolves a security-scoped bookmark off `@MainActor` and regenerates fresh bookmark data when `isStale == true`.
    public nonisolated static func resolveBookmarkRefreshingOffMain(
        _ folder: BookmarkedFolder,
        builtInDocumentsURL: URL? = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
    ) -> ResolvedBookmarkResult? {
        if folder.isBuiltInDocuments || folder.id == BookmarkedFolder.builtInDocumentsID {
            guard let builtInDocumentsURL else { return nil }
            return ResolvedBookmarkResult(url: builtInDocumentsURL, refreshedBookmarkData: nil)
        }
        guard !folder.bookmarkData.isEmpty else { return nil }
        var isStale = false
        #if os(iOS)
        let resolveOptions: URL.BookmarkResolutionOptions = []
        #else
        let resolveOptions: URL.BookmarkResolutionOptions = [.withSecurityScope]
        #endif
        guard let resolved = try? URL(
            resolvingBookmarkData: folder.bookmarkData,
            options: resolveOptions,
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) else {
            return nil
        }
        let scoped = resolved.startAccessingSecurityScopedResource()
        defer {
            if scoped { resolved.stopAccessingSecurityScopedResource() }
        }
        guard FileManager.default.fileExists(atPath: resolved.path) else {
            return nil
        }
        var refreshed: Data?
        if isStale {
            #if os(iOS)
            refreshed = try? resolved.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            #else
            refreshed = try? resolved.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
            #endif
        }
        return ResolvedBookmarkResult(url: resolved, refreshedBookmarkData: refreshed)
    }

    public nonisolated static func resolveBookmarkOffMain(
        _ folder: BookmarkedFolder,
        builtInDocumentsURL: URL? = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
    ) -> URL? {
        resolveBookmarkRefreshingOffMain(folder, builtInDocumentsURL: builtInDocumentsURL)?.url
    }

    public func resolveFolderURL(_ folder: BookmarkedFolder) -> URL? {
        Self.resolveBookmarkOffMain(folder, builtInDocumentsURL: Self.builtInDocumentsURL)
    }

    /// Non-blocking check backed by the latest background bookmark resolution pass (never does synchronous bookmark XPC on MainActor).
    public func isFolderExpired(_ folder: BookmarkedFolder) -> Bool {
        if folder.isBuiltInDocuments || folder.id == BookmarkedFolder.builtInDocumentsID {
            return false
        }
        return expiredFolderIds.contains(folder.id) || folder.bookmarkData.isEmpty
    }

    /// Grants temporary security-scoped access to the bookmarked parent folder containing `fileURL`
    /// (falling back to `fileURL` itself for Files "Open In" tracks) while `work` executes off-main.
    public func withFolderAccess<T: Sendable>(
        for fileURL: URL,
        _ work: @Sendable () async throws -> T
    ) async rethrows -> T {
        let foldersSnapshot = self.bookmarkedFolders
        let docsURL = Self.builtInDocumentsURL
        let targetCanonical = LocalLibraryScanner.canonicalPath(for: fileURL)

        let parentFolderURL: URL? = await Task.detached(priority: .userInitiated) {
            for folder in foldersSnapshot {
                guard let resolved = Self.resolveBookmarkOffMain(folder, builtInDocumentsURL: docsURL) else { continue }
                let folderCanonical = LocalLibraryScanner.canonicalPath(for: resolved)
                let prefix = folderCanonical.hasSuffix("/") ? folderCanonical : folderCanonical + "/"
                if targetCanonical == folderCanonical || targetCanonical.hasPrefix(prefix) {
                    return resolved
                }
            }
            return nil
        }.value

        let scopeTarget = parentFolderURL ?? fileURL
        let scoped = scopeTarget.startAccessingSecurityScopedResource()
        defer {
            if scoped { scopeTarget.stopAccessingSecurityScopedResource() }
        }
        return try await work()
    }

    public func startScanAll(minDurationSeconds: Int? = nil) {
        scanMode = .allFolders
        persistState()
        refresh(minDurationSeconds: minDurationSeconds)
    }

    public func applyFolderSelection(
        mode: LocalMusicScanMode,
        folders: [BookmarkedFolder],
        excluded: [BookmarkedFolder],
        minDurationSeconds: Int? = nil
    ) {
        scanMode = mode
        bookmarkedFolders = folders
        excludedFolders = excluded
        expiredFolderIds = []
        persistState()
        if mode == .notConfigured {
            cancelScan()
            snapshot = .empty
        } else {
            refresh(minDurationSeconds: minDurationSeconds)
        }
    }

    public func addFolder(url: URL, includeSubfolders: Bool = true) {
        let existingSnapshot = bookmarkedFolders
        let docsURL = Self.builtInDocumentsURL
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let folder = BookmarkedFolder.from(url: url, includeSubfolders: includeSubfolders) else {
                return
            }
            let newPath = LocalLibraryScanner.canonicalPath(for: url)
            let alreadyExists = existingSnapshot.contains { existing in
                if let existingURL = LocalLibraryStore.resolveBookmarkOffMain(existing, builtInDocumentsURL: docsURL) {
                    return LocalLibraryScanner.canonicalPath(for: existingURL) == newPath
                }
                return existing.displayName == folder.displayName
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                if !alreadyExists && !self.bookmarkedFolders.contains(where: { $0.id == folder.id }) {
                    self.bookmarkedFolders.append(folder)
                }
                if self.scanMode == .notConfigured {
                    self.scanMode = .specificFolders
                }
                self.persistState()
                self.refresh()
            }
        }
    }

    public func removeFolder(_ folder: BookmarkedFolder) {
        removeFolders(ids: [folder.id])
    }

    public func removeFolders(ids: Set<String>) {
        guard !ids.isEmpty else { return }
        bookmarkedFolders.removeAll { ids.contains($0.id) }
        expiredFolderIds.subtract(ids)
        if scanMode == .specificFolders && bookmarkedFolders.isEmpty {
            cancelScan()
            snapshot = .empty
            scanMode = .notConfigured
            persistState()
            return
        }
        persistState()
        if isConfigured {
            refresh()
        }
    }

    public func cancelScan() {
        scanGeneration &+= 1
        scanTask?.cancel()
        scanTask = nil
        pendingRescanMinDuration = nil
        isScanning = false
        scanProcessedCount = 0
        scanTotalCount = 0
    }

    /// Checks off `@MainActor` whether `fileURL` belongs to a scanned local folder (and is not in an
    /// excluded folder), then triggers a refresh — or coalesces a trailing follow-up scan if one is
    /// already running so batch downloads never drop newly committed tracks.
    public func refreshIfContainingFile(_ fileURL: URL, minDurationSeconds overrideMinDuration: Int? = nil) {
        guard isConfigured else { return }
        let activeMode = scanMode
        let foldersSnapshot = bookmarkedFolders
        let excludedSnapshot = excludedFolders
        let docsURL = Self.builtInDocumentsURL

        Task.detached(priority: .utility) { [weak self] in
            let committedPath = LocalLibraryScanner.canonicalPath(for: fileURL)
            let parentPath = LocalLibraryScanner.canonicalPath(for: fileURL.deletingLastPathComponent())

            func matchesFolder(_ folderURL: URL, includeSubfolders: Bool) -> Bool {
                let folderPath = LocalLibraryScanner.canonicalPath(for: folderURL)
                if includeSubfolders {
                    return committedPath == folderPath || committedPath.hasPrefix(folderPath + "/")
                }
                return parentPath == folderPath
            }

            if activeMode == .allFolders {
                for excluded in excludedSnapshot {
                    if let exURL = LocalLibraryStore.resolveBookmarkOffMain(excluded, builtInDocumentsURL: docsURL),
                       matchesFolder(exURL, includeSubfolders: excluded.includeSubfolders) {
                        return
                    }
                }
            }

            var matched = false
            if activeMode == .allFolders, let docsURL,
               matchesFolder(docsURL, includeSubfolders: true) {
                matched = true
            }
            if !matched {
                for folder in foldersSnapshot {
                    if let folderURL = LocalLibraryStore.resolveBookmarkOffMain(folder, builtInDocumentsURL: docsURL),
                       matchesFolder(folderURL, includeSubfolders: folder.includeSubfolders) {
                        matched = true
                        break
                    }
                }
            }
            guard matched else { return }

            await MainActor.run { [weak self] in
                guard let self, self.isConfigured else { return }
                if self.isScanning {
                    self.pendingRescanMinDuration = max(0, overrideMinDuration ?? self.minDurationSeconds)
                } else {
                    self.refresh(minDurationSeconds: overrideMinDuration)
                }
            }
        }
    }

    public func forceFullRescan(minDurationSeconds: Int? = nil) {
        refresh(minDurationSeconds: minDurationSeconds)
    }

    /// Canonical hide key for a local song (includes CUE track identity via `videoId`).
    public static func hiddenKey(for song: Song) -> String {
        song.videoId
    }

    /// Removes a local song from the in-app library index without deleting the underlying audio file.
    public func removeSongFromLibrary(_ song: Song) {
        let key = Self.hiddenKey(for: song)
        hiddenSongKeys.insert(key)
        persistState()
        snapshot = Self.filteringSnapshot(snapshot, excludingKeys: hiddenSongKeys)
    }

    /// Restores all tracks previously hidden with `removeSongFromLibrary(_:)` and rescans if configured.
    public func restoreHiddenSongs() {
        guard !hiddenSongKeys.isEmpty else { return }
        hiddenSongKeys.removeAll()
        persistState()
        if isConfigured {
            refresh()
        }
    }

    /// Permanently moves a standalone local audio file to Trash (or deletes it if Trash is unavailable),
    /// invalidates its cached artwork, and removes it from the library snapshot.
    /// Strictly refuses CUE-split tracks so shared album image files are never deleted.
    public func deleteSongFromDevice(_ song: Song) async throws {
        guard !song.isCueSplitTrack else {
            throw LocalLibraryError.cueSplitDeleteUnsupported
        }
        guard let url = song.localURL else {
            throw LocalLibraryError.missingFileURL
        }
        let targetURL = url
        try await withFolderAccess(for: targetURL) {
            try await Task.detached(priority: .userInitiated) {
                let fm = FileManager.default
                guard fm.fileExists(atPath: targetURL.path) else { return }
                do {
                    #if os(iOS) || os(macOS)
                    do {
                        try fm.trashItem(at: targetURL, resultingItemURL: nil)
                    } catch {
                        try fm.removeItem(at: targetURL)
                    }
                    #else
                    try fm.removeItem(at: targetURL)
                    #endif
                } catch {
                    throw LocalLibraryError.deleteFailed(error.localizedDescription)
                }
            }.value
        }
        await ArtworkCache.shared.invalidate(forAudioURL: targetURL)
        let key = Self.hiddenKey(for: song)
        hiddenSongKeys.remove(key)
        let stdPath = targetURL.standardizedFileURL.path
        snapshot = Self.filteringSnapshot(snapshot) { candidate in
            candidate.videoId == song.videoId
                || (!candidate.isCueSplitTrack && candidate.localURL?.standardizedFileURL.path == stdPath)
        }
        persistState()
    }

    /// Safely clears the in-app local library index and resets scan configuration without touching user audio files.
    public func clearIndex() {
        cancelScan()
        snapshot = .empty
        scanMode = .notConfigured
        bookmarkedFolders = []
        excludedFolders = []
        expiredFolderIds = []
        hiddenSongKeys = []
        persistState()
    }

    public func refresh(minDurationSeconds overrideMinDuration: Int? = nil) {
        if let overrideMinDuration {
            self.minDurationSeconds = max(0, overrideMinDuration)
        }
        guard scanMode != .notConfigured else {
            cancelScan()
            snapshot = .empty
            return
        }
        let effectiveMinDuration = max(0, self.minDurationSeconds)
        pendingRescanMinDuration = nil
        let activeMode = self.scanMode
        let foldersSnapshot = self.bookmarkedFolders
        let excludedSnapshot = self.excludedFolders
        let docsURL = Self.builtInDocumentsURL

        scanGeneration &+= 1
        let activeGeneration = scanGeneration
        scanTask?.cancel()
        ArtworkCache.shared.clearMissingLocalCache()
        isScanning = true
        scanProcessedCount = 0
        scanTotalCount = 0

        let scannerRef = scanner
        let progressHandler: @Sendable (Int, Int) -> Void = { [weak self] processed, total in
            let store = self
            Task { @MainActor in
                guard let store, store.scanGeneration == activeGeneration, store.isScanning else { return }
                store.scanProcessedCount = processed
                store.scanTotalCount = total
            }
        }
        scanTask = Task.detached(priority: .userInitiated) { [weak self] in
            var targets: [LocalScanTarget] = []
            var excluded: [LocalExcludedTarget] = []
            var newlyExpired = Set<String>()
            var refreshedBookmarks: [String: Data] = [:]

            if activeMode == .specificFolders {
                for folder in foldersSnapshot {
                    if Task.isCancelled { return }
                    if let res = LocalLibraryStore.resolveBookmarkRefreshingOffMain(folder, builtInDocumentsURL: docsURL) {
                        targets.append(LocalScanTarget(url: res.url, includeSubfolders: folder.includeSubfolders))
                        if let fresh = res.refreshedBookmarkData {
                            refreshedBookmarks[folder.id] = fresh
                        }
                    } else {
                        newlyExpired.insert(folder.id)
                    }
                }
            } else {
                if let docsURL {
                    targets.append(LocalScanTarget(url: docsURL, includeSubfolders: true))
                }
                for folder in foldersSnapshot {
                    if Task.isCancelled { return }
                    if folder.isBuiltInDocuments || folder.id == BookmarkedFolder.builtInDocumentsID {
                        continue
                    }
                    if let res = LocalLibraryStore.resolveBookmarkRefreshingOffMain(folder, builtInDocumentsURL: docsURL) {
                        targets.append(LocalScanTarget(url: res.url, includeSubfolders: folder.includeSubfolders))
                        if let fresh = res.refreshedBookmarkData {
                            refreshedBookmarks[folder.id] = fresh
                        }
                    } else {
                        newlyExpired.insert(folder.id)
                    }
                }
                for folder in excludedSnapshot {
                    if Task.isCancelled { return }
                    if let res = LocalLibraryStore.resolveBookmarkRefreshingOffMain(folder, builtInDocumentsURL: docsURL) {
                        excluded.append(LocalExcludedTarget(url: res.url, includeSubfolders: folder.includeSubfolders))
                        if let fresh = res.refreshedBookmarkData {
                            refreshedBookmarks[folder.id] = fresh
                        }
                    } else {
                        newlyExpired.insert(folder.id)
                    }
                }
            }

            let expiredToReport = newlyExpired
            let freshMap = refreshedBookmarks
            await MainActor.run { [weak self] in
                guard let self, self.scanGeneration == activeGeneration else { return }
                self.expiredFolderIds = expiredToReport
                if !freshMap.isEmpty {
                    var didUpdate = false
                    for i in self.bookmarkedFolders.indices {
                        if let newData = freshMap[self.bookmarkedFolders[i].id] {
                            let old = self.bookmarkedFolders[i]
                            self.bookmarkedFolders[i] = BookmarkedFolder(
                                id: old.id,
                                displayName: old.displayName,
                                bookmarkData: newData,
                                includeSubfolders: old.includeSubfolders,
                                isBuiltInDocuments: old.isBuiltInDocuments
                            )
                            didUpdate = true
                        }
                    }
                    for i in self.excludedFolders.indices {
                        if let newData = freshMap[self.excludedFolders[i].id] {
                            let old = self.excludedFolders[i]
                            self.excludedFolders[i] = BookmarkedFolder(
                                id: old.id,
                                displayName: old.displayName,
                                bookmarkData: newData,
                                includeSubfolders: old.includeSubfolders,
                                isBuiltInDocuments: old.isBuiltInDocuments
                            )
                            didUpdate = true
                        }
                    }
                    if didUpdate {
                        self.persistState()
                    }
                }
            }

            let result = await scannerRef.scan(
                targets: targets,
                excludedTargets: excluded,
                minDurationSeconds: effectiveMinDuration,
                onProgress: progressHandler
            )
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, self.scanGeneration == activeGeneration else { return }
                self.snapshot = Self.filteringSnapshot(result, excludingKeys: self.hiddenSongKeys)
                self.isScanning = false
                self.scanProcessedCount = 0
                self.scanTotalCount = 0
                if let queuedMinDuration = self.pendingRescanMinDuration {
                    self.pendingRescanMinDuration = nil
                    self.refresh(minDurationSeconds: queuedMinDuration)
                }
            }
        }
    }

    /// Applies edited track metadata in-place across songs, albums, playlists, and folders so
    /// single-track and bulk album tag edits take effect immediately (including for read-only/CUE tracks).
    public func applyUpdatedSongs(_ updatedSongs: [Song]) {
        guard !updatedSongs.isEmpty else { return }
        let byId = Dictionary(updatedSongs.map { ($0.videoId, $0) }, uniquingKeysWith: { _, latest in latest })
        let songs = snapshot.songs.map { byId[$0.videoId] ?? $0 }

        // Rebuild album buckets cleanly using the same artist::album key as LocalLibraryScanner
        // so album renames / artist edits regroup accurately without merging distinct artists' albums.
        var albumBuckets: [String: [Song]] = [:]
        var albumOrder: [String] = []
        for song in songs {
            let albumTitle = song.albumName?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedTitle = (albumTitle?.isEmpty == false) ? albumTitle! : "Unknown Album"
            let rawArtist = (song.albumArtist?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                ? song.albumArtist!
                : song.artist
            let artistKey = rawArtist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let key = "\(artistKey)::\(resolvedTitle.lowercased())"
            if albumBuckets[key] == nil {
                albumOrder.append(key)
                albumBuckets[key] = []
            }
            albumBuckets[key]?.append(song)
        }
        let albums: [LocalAlbumGroup] = albumOrder.compactMap { key in
            guard let tracks = albumBuckets[key], !tracks.isEmpty else { return nil }
            let sortedTracks = tracks.sorted { lhs, rhs in
                let ld = lhs.discNumber ?? 1
                let rd = rhs.discNumber ?? 1
                if ld != rd { return ld < rd }
                let lt = lhs.trackNumber ?? Int.max
                let rt = rhs.trackNumber ?? Int.max
                if lt != rt { return lt < rt }
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }
            let title = sortedTracks.compactMap(\.albumName).first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) ?? "Unknown Album"
            let artist = sortedTracks.compactMap(\.albumArtist).first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
                ?? sortedTracks.first?.artist
                ?? "Unknown Artist"
            return LocalAlbumGroup(
                title: title,
                artist: artist,
                songs: sortedTracks,
                isHiRes: sortedTracks.contains(where: \.isHiRes),
                isLossless: sortedTracks.contains(where: \.isLossless)
            )
        }

        let playlists: [LocalPlaylistGroup] = snapshot.playlists.map { group in
            LocalPlaylistGroup(
                id: group.id,
                name: group.name,
                fileURL: group.fileURL,
                songs: group.songs.map { byId[$0.videoId] ?? $0 }
            )
        }
        let directories: [LocalDirectoryGroup] = snapshot.directories.map { group in
            let mapped = group.songs.map { byId[$0.videoId] ?? $0 }
            return LocalDirectoryGroup(
                id: group.id,
                name: group.name,
                path: group.path,
                songs: mapped,
                isHiRes: mapped.contains(where: \.isHiRes),
                isLossless: mapped.contains(where: \.isLossless)
            )
        }
        snapshot = LocalLibrarySnapshot(
            songs: songs,
            albums: albums,
            playlists: playlists,
            directories: directories,
            hiResCount: songs.filter(\.isHiRes).count,
            losslessCount: songs.filter(\.isLossless).count,
            scannedFolderCount: snapshot.scannedFolderCount
        )
    }

    private static func filteringSnapshot(
        _ source: LocalLibrarySnapshot,
        excludingKeys keys: Set<String>
    ) -> LocalLibrarySnapshot {
        guard !keys.isEmpty else { return source }
        return filteringSnapshot(source) { keys.contains(hiddenKey(for: $0)) }
    }

    private static func filteringSnapshot(
        _ source: LocalLibrarySnapshot,
        removing shouldRemove: (Song) -> Bool
    ) -> LocalLibrarySnapshot {
        let songs = source.songs.filter { !shouldRemove($0) }
        guard songs.count != source.songs.count else { return source }

        let albums: [LocalAlbumGroup] = source.albums.compactMap { group in
            let kept = group.songs.filter { !shouldRemove($0) }
            guard !kept.isEmpty else { return nil }
            return LocalAlbumGroup(
                title: group.title,
                artist: group.artist,
                songs: kept,
                isHiRes: kept.contains(where: \.isHiRes),
                isLossless: kept.contains(where: \.isLossless)
            )
        }
        let playlists: [LocalPlaylistGroup] = source.playlists.compactMap { group in
            let kept = group.songs.filter { !shouldRemove($0) }
            guard !kept.isEmpty else { return nil }
            return LocalPlaylistGroup(
                id: group.id,
                name: group.name,
                fileURL: group.fileURL,
                songs: kept
            )
        }
        let directories: [LocalDirectoryGroup] = source.directories.compactMap { group in
            let kept = group.songs.filter { !shouldRemove($0) }
            guard !kept.isEmpty else { return nil }
            return LocalDirectoryGroup(
                id: group.id,
                name: group.name,
                path: group.path,
                songs: kept,
                isHiRes: kept.contains(where: \.isHiRes),
                isLossless: kept.contains(where: \.isLossless)
            )
        }
        return LocalLibrarySnapshot(
            songs: songs,
            albums: albums,
            playlists: playlists,
            directories: directories,
            hiResCount: songs.filter(\.isHiRes).count,
            losslessCount: songs.filter(\.isLossless).count,
            scannedFolderCount: source.scannedFolderCount
        )
    }

    private func persistState() {
        defaults.set(scanMode.rawValue, forKey: Self.scanModeKey)
        if let data = try? JSONEncoder().encode(bookmarkedFolders) {
            defaults.set(data, forKey: Self.bookmarksKey)
        }
        if let data = try? JSONEncoder().encode(excludedFolders) {
            defaults.set(data, forKey: Self.excludedKey)
        }
        defaults.set(Array(hiddenSongKeys).sorted(), forKey: Self.hiddenSongsKey)
    }
}
