// ReChordNetwork — Offline background audio downloads manager & persisted download catalog.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Observation
import OSLog
import ReChordCore
import Synchronization

public enum DownloadState: Sendable, Equatable {
    case idle
    case downloading(progress: Double)
    case completed(localURL: URL)
    case failed(String)
}

/// Configuration snapshot applied when saving a new offline download.
public struct DownloadRequestOptions: Sendable, Equatable {
    public let saveMode: DownloadSaveMode
    public let customFolderBookmarkData: Data?
    public let template: String
    public let isPlaylist: Bool
    public let playlistTitle: String?
    public let trackNumber: Int?
    public let explicitAlbumArtist: String?
    public let wifiOnly: Bool
    public let isCellularOrExpensive: Bool

    public init(
        saveMode: DownloadSaveMode = .documentsFiles,
        customFolderBookmarkData: Data? = nil,
        template: String = DownloadPathTemplate.defaultTemplate,
        isPlaylist: Bool = false,
        playlistTitle: String? = nil,
        trackNumber: Int? = nil,
        explicitAlbumArtist: String? = nil,
        wifiOnly: Bool = true,
        isCellularOrExpensive: Bool = false
    ) {
        self.saveMode = saveMode
        self.customFolderBookmarkData = customFolderBookmarkData
        self.template = template
        self.isPlaylist = isPlaylist
        self.playlistTitle = playlistTitle
        self.trackNumber = trackNumber
        self.explicitAlbumArtist = explicitAlbumArtist
        self.wifiOnly = wifiOnly
        self.isCellularOrExpensive = isCellularOrExpensive
    }
}

public struct DownloadedTrackRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: String { song.videoId }
    public let song: Song
    /// Relative path inside the resolved root directory (may contain template subfolders).
    public let relativeFileName: String
    public let fileSizeBytes: Int64
    public let downloadedAt: Date
    /// Storage mode used when this file was saved (`nil` for legacy v1 records stored in `baseDirectory`).
    public let saveMode: DownloadSaveMode?
    /// Security-scoped folder bookmark if saved into a user-selected custom folder.
    public let customFolderBookmarkData: Data?
    /// Optional playlist identifier if downloaded as part of a synced playlist.
    public let playlistId: String?

    public init(
        song: Song,
        relativeFileName: String,
        fileSizeBytes: Int64,
        downloadedAt: Date,
        saveMode: DownloadSaveMode? = nil,
        customFolderBookmarkData: Data? = nil,
        playlistId: String? = nil
    ) {
        self.song = song
        self.relativeFileName = relativeFileName
        self.fileSizeBytes = fileSizeBytes
        self.downloadedAt = downloadedAt
        self.saveMode = saveMode
        self.customFolderBookmarkData = customFolderBookmarkData
        self.playlistId = playlistId
    }
}

/// Manages offline audio downloads across App Private, ReChord Files (`Documents`), and Custom Folders.
@MainActor
@Observable
public final class DownloadStore {
    public private(set) var records: [DownloadedTrackRecord] = []
    public private(set) var activeStates: [String: DownloadState] = [:]

    private struct ManagedResources: Sendable {
        var tasks: [String: Task<Void, Never>] = [:]
        var activeSecurityScopedFolders: [String: URL] = [:]
    }

    private static let logger = Logger(subsystem: "com.rechord.app", category: "DownloadStore")

    private let baseDirectory: URL
    private let documentsDirectory: URL
    private let indexURL: URL
    private let managedResources = Mutex(ManagedResources())
    private var taskTokens: [String: UUID] = [:]
    private static let maxTrackedInactiveStates = 128

    /// Number of currently running download tasks (used by tests to verify zero task leaks).
    public var activeTaskCount: Int {
        managedResources.withLock { $0.tasks.count }
    }

    public init(directory: URL? = nil, documentsDirectory: URL? = nil) {
        let dir = directory ?? Self.defaultDownloadsDirectory()
        self.baseDirectory = dir
        self.documentsDirectory = documentsDirectory ?? (directory ?? Self.defaultDocumentsDownloadsDirectory())
        self.indexURL = dir.appendingPathComponent("downloads-index.json")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            Self.logger.error("Failed to create downloads directory: \(error.localizedDescription, privacy: .public)")
        }
        loadIndex()
    }

    deinit {
        let resources = managedResources.withLock { state -> ManagedResources in
            let old = state
            state = ManagedResources()
            return old
        }
        for task in resources.tasks.values {
            task.cancel()
        }
        for folderURL in resources.activeSecurityScopedFolders.values {
            folderURL.stopAccessingSecurityScopedResource()
        }
    }

    public func localSong(for videoId: String) -> Song? {
        guard let record = records.first(where: { $0.song.videoId == videoId }) else { return nil }
        guard let fileURL = resolvedURL(for: record),
              FileManager.default.fileExists(atPath: fileURL.path) else {
            return nil
        }
        return Song(
            videoId: record.song.videoId,
            title: record.song.title,
            artist: record.song.artist,
            thumbnailURL: record.song.thumbnailURL,
            durationSeconds: record.song.durationSeconds,
            albumName: record.song.albumName,
            albumArtist: record.song.albumArtist,
            trackNumber: record.song.trackNumber,
            localURL: fileURL,
            sourceKind: .download,
            codecName: record.song.codecName,
            sampleRateHz: record.song.sampleRateHz,
            bitDepth: record.song.bitDepth,
            bitrateKbps: record.song.bitrateKbps,
            dateAdded: record.downloadedAt
        )
    }

    public func allDownloadedSongs() -> [Song] {
        records.compactMap { localSong(for: $0.song.videoId) }
    }

    public var totalStorageBytes: Int64 {
        records.reduce(0) { $0 + $1.fileSizeBytes }
    }

    /// Marks a download attempt as blocked by the user's Wi-Fi-only preference.
    public func markBlockedByWifiOnly(videoId: String) {
        activeStates[videoId] = .failed("Waiting for Wi-Fi (Download over Wi-Fi only is enabled)")
        trimInactiveStatesIfNeeded()
    }

    public func enqueueDownload(
        song: Song,
        stream: ResolvedStream,
        options: DownloadRequestOptions = DownloadRequestOptions(),
        playlistId: String? = nil
    ) {
        let videoId = song.videoId
        if options.wifiOnly && options.isCellularOrExpensive {
            markBlockedByWifiOnly(videoId: videoId)
            return
        }

        let previousTask = managedResources.withLock { $0.tasks.removeValue(forKey: videoId) }
        previousTask?.cancel()
        let token = UUID()
        taskTokens[videoId] = token
        activeStates[videoId] = .downloading(progress: 0.05)

        let ext = Self.fileExtension(for: stream.mimeType, fallbackCodec: stream.codecName)
        let metadata = DownloadPathTemplate.metadataFor(
            song: song,
            explicitAlbumArtist: options.explicitAlbumArtist,
            playlistTitle: options.playlistTitle,
            trackNumberOverride: options.trackNumber
        )
        let rendered = DownloadPathTemplate.render(
            template: options.template,
            metadata: metadata,
            extension: ext,
            isPlaylist: options.isPlaylist
        )

        let downloadTask = Task { [weak self] in
            defer {
                if let self, self.taskTokens[videoId] == token {
                    self.managedResources.withLock { $0.tasks[videoId] = nil }
                    self.taskTokens[videoId] = nil
                    self.trimInactiveStatesIfNeeded()
                }
            }
            guard let self else { return }
            do {
                var request = URLRequest(url: stream.url)
                for (k, v) in stream.headers {
                    request.setValue(v, forHTTPHeaderField: k)
                }
                let (tempURL, response) = try await URLSession.shared.download(for: request)
                try Task.checkCancellation()
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    self.activeStates[videoId] = .failed("HTTP \(http.statusCode)")
                    return
                }

                let (rootDir, effectiveMode, effectiveBookmark, needsStopScope) = self.resolveRootDirectory(
                    saveMode: options.saveMode,
                    bookmarkData: options.customFolderBookmarkData
                )
                defer {
                    if needsStopScope {
                        rootDir.stopAccessingSecurityScopedResource()
                    }
                }

                var targetFolder = rootDir
                for folder in rendered.folders {
                    targetFolder = targetFolder.appendingPathComponent(folder, isDirectory: true)
                }
                try FileManager.default.createDirectory(at: targetFolder, withIntermediateDirectories: true)

                // If another track already owns the exact filename, allocate `stem (n).ext`.
                let existingRelativeForSameSong = self.records.first(where: { $0.song.videoId == videoId })?.relativeFileName
                let desiredRelative = rendered.relativePath
                let finalFileName: String
                if existingRelativeForSameSong == desiredRelative {
                    finalFileName = rendered.fileName
                } else {
                    let initialDest = targetFolder.appendingPathComponent(rendered.fileName)
                    if FileManager.default.fileExists(atPath: initialDest.path) {
                        finalFileName = DownloadPathTemplate.nextAvailableName(rendered.fileName) { candidate in
                            FileManager.default.fileExists(atPath: targetFolder.appendingPathComponent(candidate).path)
                        }
                    } else {
                        finalFileName = rendered.fileName
                    }
                }

                let destination = targetFolder.appendingPathComponent(finalFileName)
                if FileManager.default.fileExists(atPath: destination.path) {
                    try? FileManager.default.removeItem(at: destination)
                }
                try FileManager.default.moveItem(at: tempURL, to: destination)

                let finalRelativePath = rendered.folders.isEmpty
                    ? finalFileName
                    : "\(rendered.relativeFolder)/\(finalFileName)"
                let attrs = try? FileManager.default.attributesOfItem(atPath: destination.path)
                let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0

                let record = DownloadedTrackRecord(
                    song: song,
                    relativeFileName: finalRelativePath,
                    fileSizeBytes: size,
                    downloadedAt: Date(),
                    saveMode: effectiveMode,
                    customFolderBookmarkData: effectiveBookmark,
                    playlistId: playlistId
                )
                self.records.removeAll { $0.song.videoId == videoId }
                self.records.insert(record, at: 0)
                self.saveIndex()
                self.activeStates[videoId] = .completed(localURL: destination)
            } catch is CancellationError {
                if self.taskTokens[videoId] == token {
                    self.activeStates.removeValue(forKey: videoId)
                }
            } catch {
                self.activeStates[videoId] = .failed(error.localizedDescription)
            }
        }
        managedResources.withLock { $0.tasks[videoId] = downloadTask }
    }

    public func deleteDownload(videoId: String) {
        let active = managedResources.withLock { $0.tasks.removeValue(forKey: videoId) }
        active?.cancel()
        taskTokens[videoId] = nil
        if let record = records.first(where: { $0.song.videoId == videoId }) {
            let (root, _, _, needsStop) = resolveRootDirectory(
                saveMode: record.saveMode ?? .appPrivate,
                bookmarkData: record.customFolderBookmarkData
            )
            defer { if needsStop { root.stopAccessingSecurityScopedResource() } }
            let fileURL = root.appendingPathComponent(record.relativeFileName)
            if FileManager.default.fileExists(atPath: fileURL.path) {
                do {
                    try FileManager.default.removeItem(at: fileURL)
                } catch {
                    Self.logger.warning("Failed to remove downloaded audio file: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
        records.removeAll { $0.song.videoId == videoId }
        activeStates.removeValue(forKey: videoId)
        saveIndex()
    }

    /// Resolves and retains security-scoped access for a custom folder bookmark until `deinit`.
    private func accessCustomFolder(bookmarkData: Data) -> URL? {
        #if os(macOS)
        let options: URL.BookmarkResolutionOptions = .withSecurityScope
        #else
        let options: URL.BookmarkResolutionOptions = []
        #endif
        var isStale = false
        let folderURL: URL
        do {
            folderURL = try URL(
                resolvingBookmarkData: bookmarkData,
                options: options,
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
        } catch {
            Self.logger.warning("Failed to resolve custom download folder bookmark: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        let key = folderURL.path
        if let existing = managedResources.withLock({ $0.activeSecurityScopedFolders[key] }) {
            return existing
        }
        if folderURL.startAccessingSecurityScopedResource() {
            managedResources.withLock { $0.activeSecurityScopedFolders[key] = folderURL }
        }
        return folderURL
    }

    /// Resolves the on-disk URL for a persisted record, honoring legacy and modern save modes.
    private func resolvedURL(for record: DownloadedTrackRecord) -> URL? {
        switch record.saveMode {
        case .none, .appPrivate:
            return baseDirectory.appendingPathComponent(record.relativeFileName)
        case .documentsFiles:
            return documentsDirectory.appendingPathComponent(record.relativeFileName)
        case .customFolder:
            guard let bookmark = record.customFolderBookmarkData else {
                return documentsDirectory.appendingPathComponent(record.relativeFileName)
            }
            guard let folderURL = accessCustomFolder(bookmarkData: bookmark) else {
                return nil
            }
            return folderURL.appendingPathComponent(record.relativeFileName)
        }
    }

    private func resolveRootDirectory(
        saveMode: DownloadSaveMode,
        bookmarkData: Data?
    ) -> (url: URL, effectiveMode: DownloadSaveMode, bookmark: Data?, needsStopScope: Bool) {
        switch saveMode {
        case .appPrivate:
            return (baseDirectory, .appPrivate, nil, false)
        case .documentsFiles:
            do {
                try FileManager.default.createDirectory(at: documentsDirectory, withIntermediateDirectories: true)
            } catch {
                Self.logger.error("Failed to create Documents downloads directory: \(error.localizedDescription, privacy: .public)")
            }
            return (documentsDirectory, .documentsFiles, nil, false)
        case .customFolder:
            if let bookmarkData, let folderURL = accessCustomFolder(bookmarkData: bookmarkData) {
                return (folderURL, .customFolder, bookmarkData, false)
            }
            do {
                try FileManager.default.createDirectory(at: documentsDirectory, withIntermediateDirectories: true)
            } catch {
                Self.logger.error("Failed to create fallback downloads directory: \(error.localizedDescription, privacy: .public)")
            }
            return (documentsDirectory, .documentsFiles, nil, false)
        }
    }

    private func trimInactiveStatesIfNeeded() {
        let inactiveKeys = activeStates.compactMap { key, state -> String? in
            if case .downloading = state { return nil }
            return key
        }
        guard inactiveKeys.count > Self.maxTrackedInactiveStates else { return }
        let overflow = inactiveKeys.count - Self.maxTrackedInactiveStates
        for key in inactiveKeys.prefix(overflow) {
            activeStates.removeValue(forKey: key)
        }
    }

    private func loadIndex() {
        guard FileManager.default.fileExists(atPath: indexURL.path) else {
            return
        }
        let data: Data
        do {
            data = try Data(contentsOf: indexURL)
        } catch {
            Self.logger.error("Failed to read downloads index: \(error.localizedDescription, privacy: .public)")
            return
        }
        let decoded: [DownloadedTrackRecord]
        do {
            decoded = try JSONDecoder().decode([DownloadedTrackRecord].self, from: data)
        } catch {
            Self.logger.error("Failed to decode downloads index: \(error.localizedDescription, privacy: .public)")
            return
        }
        records = decoded.filter { record in
            if record.saveMode == .customFolder {
                // Avoid eagerly probing security-scoped external volumes at cold launch; keep record intact.
                return true
            }
            guard let url = resolvedURL(for: record) else { return false }
            return FileManager.default.fileExists(atPath: url.path)
        }
    }

    private func saveIndex() {
        do {
            let data = try JSONEncoder().encode(records)
            try data.write(to: indexURL, options: .atomic)
        } catch {
            Self.logger.error("Failed to persist downloads index: \(error.localizedDescription, privacy: .public)")
        }
    }

    private static func defaultDownloadsDirectory() -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return support.appendingPathComponent("ReChord/Downloads", isDirectory: true)
    }

    private static func defaultDocumentsDownloadsDirectory() -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? defaultDownloadsDirectory()
        return docs.appendingPathComponent("Downloads", isDirectory: true)
    }

    private static func fileExtension(for mimeType: String, fallbackCodec: String) -> String {
        let lower = mimeType.lowercased()
        if lower.contains("flac") { return "flac" }
        if lower.contains("mp4") || lower.contains("aac") { return "m4a" }
        if lower.contains("mpeg") || lower.contains("mp3") { return "mp3" }
        if lower.contains("wav") { return "wav" }
        if lower.contains("webm") || lower.contains("opus") { return "webm" }
        return fallbackCodec.lowercased() == "flac" ? "flac" : "m4a"
    }
}
