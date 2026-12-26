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
    /// Relative path inside `baseDirectory` to the persisted offline cover artwork sidecar (if any).
    public let localArtworkRelativePath: String?

    public init(
        song: Song,
        relativeFileName: String,
        fileSizeBytes: Int64,
        downloadedAt: Date,
        saveMode: DownloadSaveMode? = nil,
        customFolderBookmarkData: Data? = nil,
        playlistId: String? = nil,
        localArtworkRelativePath: String? = nil
    ) {
        self.song = song
        self.relativeFileName = relativeFileName
        self.fileSizeBytes = fileSizeBytes
        self.downloadedAt = downloadedAt
        self.saveMode = saveMode
        self.customFolderBookmarkData = customFolderBookmarkData
        self.playlistId = playlistId
        self.localArtworkRelativePath = localArtworkRelativePath
    }
}

/// Manages offline audio downloads across App Private, ReChord Files (`Documents`), and Custom Folders.
@MainActor
@Observable
public final class DownloadStore {
    public private(set) var records: [DownloadedTrackRecord] = []
    public private(set) var activeStates: [String: DownloadState] = [:]
    /// Lightweight song snapshots keyed by `videoId` for in-progress and failed downloads so the
    /// Downloads screen can show titles, artists, Retry, and Dismiss actions.
    public private(set) var trackedSongs: [String: Song] = [:]

    private struct ManagedResources: Sendable {
        var tasks: [String: Task<Void, Never>] = [:]
        var activeSecurityScopedFolders: [String: URL] = [:]
    }

    private struct HydratedIndexPayload: Sendable {
        let records: [DownloadedTrackRecord]
        let isCorrupt: Bool
    }

    private struct StagedDownloadFile: Sendable {
        let stagedURL: URL
        let rootDir: URL
        let targetFolder: URL
        let finalRelativePath: String
        let destination: URL
    }

    private nonisolated static let logger = Logger(subsystem: "com.rechord.app", category: "DownloadStore")

    private let baseDirectory: URL
    private let documentsDirectory: URL
    private let indexURL: URL
    private let injectedSession: URLSession?
    private let managedResources = Mutex(ManagedResources())
    /// Optional off-main-thread tag writer hook invoked on the staged file before atomic commit
    /// (wired by `ReChordAppContainer.swift` using `AudioTagEditor`, guarded by `AudioTagEditor.canWrite`).
    public var postDownloadTagHandler: (@Sendable (URL, Song) async -> Void)?
    /// Full post-download metadata + cover-art embedding hook invoked on the staged file before atomic commit.
    public var postDownloadTagWithArtworkHandler: (@Sendable (DownloadPostProcessContext) async -> Void)?
    /// Optional main-actor callback fired after a downloaded audio file is committed to disk.
    public var onDownloadCommitted: (@MainActor (URL) -> Void)?
    private var taskTokens: [String: UUID] = [:]
    private var preparingTokens: [String: UUID] = [:]
    private static let maxTrackedInactiveStates = 128
    private var hasHydratedFromDisk = false
    private var hydrationTask: Task<Void, Never>?
    private var pendingDeletedVideoIds: Set<String> = []
    private var inFlightArtworkCounts: [String: Int] = [:]
    private var hasPendingMutationsBeforeHydration = false
    private var writesLocked = false

    /// Whether the on-disk `downloads-index.json` was found corrupted and write-locked to prevent overwriting user data.
    public var isIndexWriteLocked: Bool {
        writesLocked
    }

    /// Number of currently running download tasks (used by tests to verify zero task leaks).
    public var activeTaskCount: Int {
        managedResources.withLock { $0.tasks.count }
    }

    public init(
        directory: URL? = nil,
        documentsDirectory: URL? = nil,
        deferDiskLoad: Bool = false,
        session: URLSession? = nil
    ) {
        let dir = directory ?? Self.defaultDownloadsDirectory()
        self.baseDirectory = dir
        self.documentsDirectory = documentsDirectory ?? (directory ?? Self.defaultDocumentsDownloadsDirectory())
        self.indexURL = dir.appendingPathComponent("downloads-index.json")
        self.injectedSession = session
        if !deferDiskLoad {
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            } catch {
                Self.logger.error("Failed to create downloads directory: \(error.localizedDescription, privacy: .private)")
            }
            loadIndex()
            hasHydratedFromDisk = true
        }
    }

    /// Loads and validates `downloads-index.json` off `@MainActor` when initialized with `deferDiskLoad: true`,
    /// eliminating synchronous disk reads and per-track `fileExists` calls during cold launch.
    public func hydrateFromDiskIfNeeded() async {
        if hasHydratedFromDisk { return }
        if let existingTask = hydrationTask {
            await existingTask.value
            return
        }
        let baseDir = baseDirectory
        let docsDir = documentsDirectory
        let idxURL = indexURL
        let task = Task { @MainActor [weak self] in
            let loaded = await Task.detached(priority: .utility) {
                Self.readAndValidateIndex(indexURL: idxURL, baseDirectory: baseDir, documentsDirectory: docsDir)
            }.value
            guard let self else { return }
            self.applyHydratedIndex(loaded)
            self.hydrationTask = nil
        }
        hydrationTask = task
        await task.value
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

    /// Resolves `relativePath` strictly inside `base`, blocking `..`, absolute paths, backslashes,
    /// null bytes, and symlink escapes outside `base`.
    public nonisolated static func safeChildURL(base: URL, relativePath: String) -> URL? {
        let trimmed = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("/"),
              !trimmed.hasPrefix("~"),
              !trimmed.contains("\0"),
              !trimmed.contains("\\") else {
            return nil
        }
        let parts = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty else { return nil }
        for part in parts {
            if part.isEmpty || part == "." || part == ".." {
                return nil
            }
        }
        let canonicalBase = base.resolvingSymlinksInPath().standardizedFileURL
        let candidate = canonicalBase.appendingPathComponent(trimmed).resolvingSymlinksInPath().standardizedFileURL
        let basePrefix = canonicalBase.path.hasSuffix("/") ? canonicalBase.path : canonicalBase.path + "/"
        guard candidate.path.hasPrefix(basePrefix), candidate.path != canonicalBase.path else {
            return nil
        }
        return candidate
    }

    public func localSong(for videoId: String) -> Song? {
        guard let record = records.first(where: { $0.song.videoId == videoId }) else { return nil }
        guard let fileURL = resolvedURL(for: record),
              FileManager.default.fileExists(atPath: fileURL.path) else {
            return nil
        }
        let offlineThumbURL: URL? = {
            if let rel = record.localArtworkRelativePath, !rel.isEmpty,
               let artURL = Self.safeChildURL(base: baseDirectory, relativePath: rel),
               FileManager.default.fileExists(atPath: artURL.path) {
                return artURL
            }
            return record.song.thumbnailURL
        }()
        return Song(
            videoId: record.song.videoId,
            title: record.song.title,
            artist: record.song.artist,
            thumbnailURL: offlineThumbURL,
            durationSeconds: record.song.durationSeconds,
            albumName: record.song.albumName,
            albumArtist: record.song.albumArtist,
            genre: record.song.genre,
            trackNumber: record.song.trackNumber,
            discNumber: record.song.discNumber,
            year: record.song.year,
            localURL: fileURL,
            sourceKind: .download,
            codecName: record.song.codecName,
            sampleRateHz: record.song.sampleRateHz,
            bitDepth: record.song.bitDepth,
            bitrateKbps: record.song.bitrateKbps,
            dateAdded: record.downloadedAt,
            dateModified: record.downloadedAt,
            fileSizeBytes: record.fileSizeBytes
        )
    }

    public func allDownloadedSongs() -> [Song] {
        records.compactMap { localSong(for: $0.song.videoId) }
    }

    public var totalStorageBytes: Int64 {
        records.reduce(0) { $0 + $1.fileSizeBytes }
    }

    /// Marks a download as preparing (resolving stream URL) so UI reflects immediate progress.
    /// Returns a unique preparation token used to ignore stale or cancelled resolution completions.
    @discardableResult
    public func markPreparing(song: Song) -> UUID {
        let videoId = song.videoId
        let token = UUID()
        preparingTokens[videoId] = token
        trackedSongs[videoId] = song
        if case .downloading(let existing) = activeStates[videoId], existing > 0.02 {
            return token
        }
        activeStates[videoId] = .downloading(progress: 0.02)
        return token
    }

    /// Returns true if `token` is still the active preparation token for `videoId`.
    public func isPreparingTokenValid(_ token: UUID, for videoId: String) -> Bool {
        preparingTokens[videoId] == token
    }

    /// Clears a preparing state if resolution was cancelled before an actual download task started.
    public func clearPreparing(videoId: String, token: UUID? = nil) {
        if let token, preparingTokens[videoId] != token {
            return
        }
        preparingTokens.removeValue(forKey: videoId)
        guard taskTokens[videoId] == nil else { return }
        if case .downloading(let progress) = activeStates[videoId], progress <= 0.02 {
            activeStates.removeValue(forKey: videoId)
            trackedSongs.removeValue(forKey: videoId)
        }
    }

    /// Marks a download attempt as failed with a human-readable reason (including pre-enqueue resolution errors).
    /// When `preparingToken` is provided, stale or cancelled resolution attempts are ignored safely.
    public func markFailed(song: Song, message: String, preparingToken: UUID? = nil) {
        let videoId = song.videoId
        if let preparingToken, preparingTokens[videoId] != preparingToken {
            return
        }
        preparingTokens.removeValue(forKey: videoId)
        trackedSongs[videoId] = song
        let cleaned = message.trimmingCharacters(in: .whitespacesAndNewlines)
        activeStates[videoId] = .failed(cleaned.isEmpty ? "Download failed" : cleaned)
        trimInactiveStatesIfNeeded()
    }

    /// Cancels an in-flight or preparing download without deleting any already-saved offline copy.
    public func cancelDownload(videoId: String) {
        let active = managedResources.withLock { $0.tasks.removeValue(forKey: videoId) }
        active?.cancel()
        taskTokens[videoId] = nil
        preparingTokens.removeValue(forKey: videoId)
        activeStates.removeValue(forKey: videoId)
        trackedSongs.removeValue(forKey: videoId)
    }

    /// Dismisses a non-active (failed/completed) status banner for `videoId`.
    public func dismissState(videoId: String) {
        if case .downloading = activeStates[videoId] {
            return
        }
        activeStates.removeValue(forKey: videoId)
        trackedSongs.removeValue(forKey: videoId)
    }

    /// Marks a download attempt as blocked by the user's Wi-Fi-only preference.
    public func markBlockedByWifiOnly(videoId: String) {
        activeStates[videoId] = .failed("Waiting for Wi-Fi (Download over Wi-Fi only is enabled)")
        trimInactiveStatesIfNeeded()
    }

    /// Marks a download attempt as blocked by the user's Wi-Fi-only preference while retaining song metadata for UI.
    public func markBlockedByWifiOnly(song: Song) {
        trackedSongs[song.videoId] = song
        markBlockedByWifiOnly(videoId: song.videoId)
    }

    /// Returns true when the resolved stream points to an HLS manifest rather than a direct audio file.
    public nonisolated static func isHLSPlaylist(mimeType: String, url: URL) -> Bool {
        let lowerMime = mimeType.lowercased()
        if lowerMime.contains("mpegurl") {
            return true
        }
        return url.pathExtension.lowercased() == "m3u8"
    }

    /// Returns true when an HTTP response Content-Type clearly indicates an error page or playlist instead of audio.
    public nonisolated static func isUnsupportedDownloadContentType(_ contentType: String?) -> Bool {
        guard let raw = contentType?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return false
        }
        let mediaType = raw.split(separator: ";", maxSplits: 1).first
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() } ?? ""
        if mediaType.contains("mpegurl") {
            return true
        }
        if mediaType.hasPrefix("text/") || mediaType == "application/json" || mediaType == "application/xml" {
            return true
        }
        return false
    }

    public func enqueueDownload(
        song: Song,
        stream: ResolvedStream,
        options: DownloadRequestOptions = DownloadRequestOptions(),
        playlistId: String? = nil,
        preparingToken: UUID? = nil,
        refreshStream: (@Sendable () async throws -> ResolvedStream?)? = nil
    ) {
        let videoId = song.videoId
        if let preparingToken, preparingTokens[videoId] != preparingToken {
            return
        }
        preparingTokens.removeValue(forKey: videoId)

        // Cancel any previously running task before evaluating guards so a prior task
        // can never race ahead and overwrite a new failure or retry state.
        let previousTask = managedResources.withLock { $0.tasks.removeValue(forKey: videoId) }
        previousTask?.cancel()
        taskTokens[videoId] = nil

        trackedSongs[videoId] = song
        if options.wifiOnly && options.isCellularOrExpensive {
            markBlockedByWifiOnly(song: song)
            return
        }
        if Self.isHLSPlaylist(mimeType: stream.mimeType, url: stream.url) {
            markFailed(song: song, message: "HLS playlist streams cannot be saved directly for offline playback.")
            return
        }
        let scheme = stream.url.scheme?.lowercased() ?? ""
        guard scheme == "http" || scheme == "https" || scheme == "file" else {
            markFailed(song: song, message: "Unsupported download URL scheme.")
            return
        }

        let token = UUID()
        taskTokens[videoId] = token
        activeStates[videoId] = .downloading(progress: 0.05)

        let customSession = self.injectedSession
        let tagHandler = self.postDownloadTagHandler
        let tagWithArtworkHandler = self.postDownloadTagWithArtworkHandler
        let artworkBaseDir = self.baseDirectory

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
                await self.hydrateFromDiskIfNeeded()
                try Task.checkCancellation()
                guard self.taskTokens[videoId] == token else { return }

                var request = URLRequest(url: stream.url)
                request.allowsCellularAccess = !options.wifiOnly
                request.allowsExpensiveNetworkAccess = !options.wifiOnly
                var hasUserAgent = false
                for (k, v) in stream.headers {
                    if k.caseInsensitiveCompare("User-Agent") == .orderedSame {
                        hasUserAgent = true
                    }
                    request.setValue(v, forHTTPHeaderField: k)
                }
                if !hasUserAgent {
                    request.setValue(ReChordVersion.userAgent, forHTTPHeaderField: "User-Agent")
                }
                let (tempURL, response): (URL, URLResponse)
                var effectiveStream = stream
                let googleVideoChunkLimit = PlayerClientProfile.rangeBytesFor(stream.url)
                let progressHandler: @Sendable (Double) -> Void = { [weak self] ratio in
                    Task { @MainActor [weak self] in
                        guard let self, self.taskTokens[videoId] == token else { return }
                        let clamped = max(0.05, min(0.95, ratio))
                        self.activeStates[videoId] = .downloading(progress: clamped)
                    }
                }
                if googleVideoChunkLimit < Int64.max {
                    let chunked = try await BackgroundDownloadSession.shared.downloadChunked(
                        request: request,
                        videoId: videoId,
                        expectedContentLength: stream.contentLength,
                        maxChunkBytes: googleVideoChunkLimit,
                        initialMimeType: stream.mimeType,
                        session: customSession,
                        refreshStream: refreshStream,
                        onProgress: progressHandler
                    )
                    tempURL = chunked.0
                    response = chunked.1
                    if let refreshed = chunked.2 {
                        effectiveStream = refreshed
                    }
                } else if let customSession {
                    (tempURL, response) = try await customSession.download(for: request)
                } else {
                    (tempURL, response) = try await BackgroundDownloadSession.shared.download(
                        request: request,
                        videoId: videoId,
                        onProgress: progressHandler
                    )
                }
                defer {
                    try? FileManager.default.removeItem(at: tempURL)
                }
                try Task.checkCancellation()
                guard self.taskTokens[videoId] == token else { return }

                if let http = response as? HTTPURLResponse {
                    guard (200...299).contains(http.statusCode) else {
                        if self.taskTokens[videoId] == token {
                            self.activeStates[videoId] = .failed("HTTP \(http.statusCode)")
                        }
                        return
                    }
                    let contentType = http.value(forHTTPHeaderField: "Content-Type")
                    if Self.isUnsupportedDownloadContentType(contentType) {
                        if self.taskTokens[videoId] == token {
                            self.activeStates[videoId] = .failed("Server returned an unsupported response instead of audio.")
                        }
                        return
                    }
                }

                let ext = Self.fileExtension(for: effectiveStream.mimeType, fallbackCodec: effectiveStream.codecName)
                let enrichedSong = Self.enrichSongMetadata(song, from: effectiveStream, options: options)
                let fetchedArtwork = await Self.fetchAndPersistDownloadArtwork(
                    for: enrichedSong,
                    stream: effectiveStream,
                    baseDirectory: artworkBaseDir,
                    session: customSession
                )
                let inFlightArtRel = fetchedArtwork?.relativePath ?? ""
                if !inFlightArtRel.isEmpty {
                    self.inFlightArtworkCounts[inFlightArtRel, default: 0] += 1
                }
                defer {
                    if !inFlightArtRel.isEmpty {
                        let remaining = (self.inFlightArtworkCounts[inFlightArtRel] ?? 1) - 1
                        if remaining > 0 { self.inFlightArtworkCounts[inFlightArtRel] = remaining }
                        else { self.inFlightArtworkCounts.removeValue(forKey: inFlightArtRel) }
                    }
                }
                let metadata = DownloadPathTemplate.metadataFor(
                    song: enrichedSong,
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

                let (rootDir, effectiveMode, effectiveBookmark, needsStopScope) = self.resolveRootDirectory(
                    saveMode: options.saveMode,
                    bookmarkData: options.customFolderBookmarkData
                )
                defer {
                    if needsStopScope {
                        rootDir.stopAccessingSecurityScopedResource()
                    }
                }

                let existingRelativeForSameSong = self.records.first(where: { $0.song.videoId == videoId })?.relativeFileName
                let staged = try await Task.detached(priority: .utility) { () async throws -> StagedDownloadFile in
                    let fm = FileManager.default
                    let tempAttrs = try? fm.attributesOfItem(atPath: tempURL.path)
                    let tempSize = (tempAttrs?[.size] as? NSNumber)?.int64Value ?? 0
                    guard tempSize > 0 else {
                        throw NSError(
                            domain: "DownloadStore",
                            code: -2,
                            userInfo: [NSLocalizedDescriptionKey: "Downloaded audio file was empty."]
                        )
                    }
                    try fm.createDirectory(at: rootDir, withIntermediateDirectories: true)

                    let targetFolder: URL
                    if rendered.folders.isEmpty {
                        targetFolder = rootDir
                    } else {
                        guard let validatedFolder = Self.safeChildURL(base: rootDir, relativePath: rendered.relativeFolder) else {
                            throw URLError(.cannotCreateFile)
                        }
                        targetFolder = validatedFolder
                    }
                    try fm.createDirectory(at: targetFolder, withIntermediateDirectories: true)

                    let desiredRelative = rendered.relativePath
                    let finalFileName: String
                    if existingRelativeForSameSong == desiredRelative {
                        finalFileName = rendered.fileName
                    } else {
                        let initialDest = targetFolder.appendingPathComponent(rendered.fileName)
                        if fm.fileExists(atPath: initialDest.path) {
                            finalFileName = DownloadPathTemplate.nextAvailableName(rendered.fileName) { candidate in
                                fm.fileExists(atPath: targetFolder.appendingPathComponent(candidate).path)
                            }
                        } else {
                            finalFileName = rendered.fileName
                        }
                    }

                    let finalRelativePath = rendered.folders.isEmpty
                        ? finalFileName
                        : "\(rendered.relativeFolder)/\(finalFileName)"
                    guard let destination = Self.safeChildURL(base: rootDir, relativePath: finalRelativePath) else {
                        throw URLError(.cannotCreateFile)
                    }

                    // Preserve real file extension on the hidden staging file so `AudioTagEditor.canWrite(url:)`
                    // can inspect `.flac`/`.mp3` and write metadata tags before the atomic commit.
                    let stagedURL = targetFolder.appendingPathComponent(".\(UUID().uuidString).\(ext)")
                    var stagedReady = false
                    defer {
                        if !stagedReady {
                            try? fm.removeItem(at: stagedURL)
                        }
                    }
                    do {
                        try fm.moveItem(at: tempURL, to: stagedURL)
                    } catch {
                        try fm.copyItem(at: tempURL, to: stagedURL)
                    }
                    if let tagWithArtworkHandler {
                        let ctx = DownloadPostProcessContext(
                            stagedFileURL: stagedURL,
                            song: enrichedSong,
                            artworkData: fetchedArtwork?.data,
                            artworkIsPng: fetchedArtwork?.isPng ?? false,
                            localArtworkURL: fetchedArtwork?.fileURL
                        )
                        await tagWithArtworkHandler(ctx)
                    } else if let tagHandler {
                        await tagHandler(stagedURL, enrichedSong)
                    }
                    stagedReady = true
                    return StagedDownloadFile(
                        stagedURL: stagedURL,
                        rootDir: rootDir,
                        targetFolder: targetFolder,
                        finalRelativePath: finalRelativePath,
                        destination: destination
                    )
                }.value

                var committed = false
                defer {
                    if !committed {
                        try? FileManager.default.removeItem(at: staged.stagedURL)
                    }
                }
                guard !Task.isCancelled, self.taskTokens[videoId] == token else {
                    return
                }

                let fm = FileManager.default
                var destination = staged.destination
                var finalRelativePath = staged.finalRelativePath
                let latestExistingRelative = self.records.first(where: { $0.song.videoId == videoId })?.relativeFileName
                if latestExistingRelative != finalRelativePath, fm.fileExists(atPath: destination.path) {
                    let nextName = DownloadPathTemplate.nextAvailableName(rendered.fileName) { candidate in
                        fm.fileExists(atPath: staged.targetFolder.appendingPathComponent(candidate).path)
                    }
                    let nextRelative = rendered.folders.isEmpty ? nextName : "\(rendered.relativeFolder)/\(nextName)"
                    guard let safeNext = Self.safeChildURL(base: staged.rootDir, relativePath: nextRelative) else {
                        throw URLError(.cannotCreateFile)
                    }
                    finalRelativePath = nextRelative
                    destination = safeNext
                }

                if fm.fileExists(atPath: destination.path) {
                    _ = try fm.replaceItemAt(destination, withItemAt: staged.stagedURL, backupItemName: nil, options: [])
                } else {
                    try fm.moveItem(at: staged.stagedURL, to: destination)
                }
                committed = true

                if effectiveMode != .customFolder {
                    Self.excludeFromBackup(staged.rootDir)
                    Self.excludeFromBackup(staged.targetFolder)
                    Self.excludeFromBackup(destination)
                }

                let attrs = try? fm.attributesOfItem(atPath: destination.path)
                let fileSizeBytes = (attrs?[.size] as? NSNumber)?.int64Value ?? 0

                let localArtRel = (fetchedArtwork?.relativePath.isEmpty == false) ? fetchedArtwork?.relativePath : nil
                let record = DownloadedTrackRecord(
                    song: enrichedSong,
                    relativeFileName: finalRelativePath,
                    fileSizeBytes: fileSizeBytes,
                    downloadedAt: Date(),
                    saveMode: effectiveMode,
                    customFolderBookmarkData: effectiveBookmark,
                    playlistId: playlistId,
                    localArtworkRelativePath: localArtRel
                )
                self.records.removeAll { $0.song.videoId == videoId }
                self.records.insert(record, at: 0)
                self.saveIndex()
                self.trackedSongs.removeValue(forKey: videoId)
                self.activeStates[videoId] = .completed(localURL: destination)
                self.onDownloadCommitted?(destination)
            } catch is CancellationError {
                if self.taskTokens[videoId] == token {
                    self.activeStates.removeValue(forKey: videoId)
                    self.trackedSongs.removeValue(forKey: videoId)
                }
            } catch let urlError as URLError where urlError.code == .cancelled {
                if self.taskTokens[videoId] == token {
                    self.activeStates.removeValue(forKey: videoId)
                    self.trackedSongs.removeValue(forKey: videoId)
                }
            } catch {
                if self.taskTokens[videoId] == token {
                    Self.logger.error("Download failed for \(videoId, privacy: .private): \(error.localizedDescription, privacy: .public)")
                    self.activeStates[videoId] = .failed(error.localizedDescription)
                }
            }
        }
        managedResources.withLock { $0.tasks[videoId] = downloadTask }
    }

    public func deleteDownload(videoId: String) {
        let active = managedResources.withLock { $0.tasks.removeValue(forKey: videoId) }
        active?.cancel()
        taskTokens[videoId] = nil
        preparingTokens.removeValue(forKey: videoId)
        if let record = records.first(where: { $0.song.videoId == videoId }) {
            let (root, _, _, needsStop) = resolveRootDirectory(
                saveMode: record.saveMode ?? .appPrivate,
                bookmarkData: record.customFolderBookmarkData
            )
            defer { if needsStop { root.stopAccessingSecurityScopedResource() } }
            if let fileURL = Self.safeChildURL(base: root, relativePath: record.relativeFileName),
               FileManager.default.fileExists(atPath: fileURL.path) {
                do {
                    try FileManager.default.removeItem(at: fileURL)
                } catch {
                    Self.logger.warning("Failed to remove downloaded audio file: \(error.localizedDescription, privacy: .private)")
                }
            }
        }
        records.removeAll { $0.song.videoId == videoId }
        activeStates.removeValue(forKey: videoId)
        trackedSongs.removeValue(forKey: videoId)
        let activeArtworkPaths = Set(records.compactMap(\.localArtworkRelativePath))
            .union(inFlightArtworkCounts.keys)
        let artBaseDir = baseDirectory
        Task.detached(priority: .utility) {
            Self.reclaimOrphanedArtworkSidecars(keeping: activeArtworkPaths, baseDirectory: artBaseDir)
        }
        if hasHydratedFromDisk {
            saveIndex()
        } else {
            pendingDeletedVideoIds.insert(videoId)
            hasPendingMutationsBeforeHydration = true
        }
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
            Self.logger.warning("Failed to resolve custom download folder bookmark: \(error.localizedDescription, privacy: .private)")
            return nil
        }
        let key = folderURL.path
        if let existing = managedResources.withLock({ $0.activeSecurityScopedFolders[key] }) {
            return existing
        }
        guard folderURL.startAccessingSecurityScopedResource() else {
            Self.logger.warning("Failed to start security-scoped access for custom download folder.")
            return nil
        }
        managedResources.withLock { $0.activeSecurityScopedFolders[key] = folderURL }
        return folderURL
    }

    /// Resolves the on-disk URL for a persisted record, honoring legacy and modern save modes.
    private func resolvedURL(for record: DownloadedTrackRecord) -> URL? {
        switch record.saveMode {
        case .none, .appPrivate:
            return Self.safeChildURL(base: baseDirectory, relativePath: record.relativeFileName)
        case .documentsFiles:
            return Self.safeChildURL(base: documentsDirectory, relativePath: record.relativeFileName)
        case .customFolder:
            guard let bookmark = record.customFolderBookmarkData else {
                return Self.safeChildURL(base: documentsDirectory, relativePath: record.relativeFileName)
            }
            guard let folderURL = accessCustomFolder(bookmarkData: bookmark) else {
                return nil
            }
            return Self.safeChildURL(base: folderURL, relativePath: record.relativeFileName)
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
                Self.logger.error("Failed to create Documents downloads directory: \(error.localizedDescription, privacy: .private)")
            }
            return (documentsDirectory, .documentsFiles, nil, false)
        case .customFolder:
            if let bookmarkData, let folderURL = accessCustomFolder(bookmarkData: bookmarkData) {
                return (folderURL, .customFolder, bookmarkData, false)
            }
            do {
                try FileManager.default.createDirectory(at: documentsDirectory, withIntermediateDirectories: true)
            } catch {
                Self.logger.error("Failed to create fallback downloads directory: \(error.localizedDescription, privacy: .private)")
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
            trackedSongs.removeValue(forKey: key)
        }
    }

    private func loadIndex() {
        applyHydratedIndex(
            Self.readAndValidateIndex(
                indexURL: indexURL,
                baseDirectory: baseDirectory,
                documentsDirectory: documentsDirectory
            )
        )
    }

    private func applyHydratedIndex(_ loaded: HydratedIndexPayload) {
        hasHydratedFromDisk = true
        if loaded.isCorrupt {
            writesLocked = true
        }
        if records.isEmpty && pendingDeletedVideoIds.isEmpty {
            records = loaded.records
        } else {
            let existingIds = Set(records.map(\.song.videoId))
            var merged = records
            for record in loaded.records {
                let vid = record.song.videoId
                if pendingDeletedVideoIds.contains(vid) {
                    removeDownloadedFile(for: record)
                    continue
                }
                if existingIds.contains(vid) {
                    continue
                }
                merged.append(record)
            }
            records = merged
        }
        let shouldPersist = hasPendingMutationsBeforeHydration
        pendingDeletedVideoIds.removeAll()
        hasPendingMutationsBeforeHydration = false
        if shouldPersist {
            saveIndex()
        }
    }

    private func removeDownloadedFile(for record: DownloadedTrackRecord) {
        let (root, _, _, needsStop) = resolveRootDirectory(
            saveMode: record.saveMode ?? .appPrivate,
            bookmarkData: record.customFolderBookmarkData
        )
        defer { if needsStop { root.stopAccessingSecurityScopedResource() } }
        guard let fileURL = Self.safeChildURL(base: root, relativePath: record.relativeFileName) else {
            return
        }
        if FileManager.default.fileExists(atPath: fileURL.path) {
            do {
                try FileManager.default.removeItem(at: fileURL)
            } catch {
                Self.logger.warning("Failed to remove downloaded audio file: \(error.localizedDescription, privacy: .private)")
            }
        }
    }

    nonisolated private static func readAndValidateIndex(
        indexURL: URL,
        baseDirectory: URL,
        documentsDirectory: URL
    ) -> HydratedIndexPayload {
        do {
            try FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        } catch {
            Self.logger.error("Failed to create downloads directory: \(error.localizedDescription, privacy: .private)")
        }
        guard FileManager.default.fileExists(atPath: indexURL.path) else {
            return HydratedIndexPayload(records: [], isCorrupt: false)
        }
        let data: Data
        do {
            data = try Data(contentsOf: indexURL)
        } catch {
            Self.logger.error("Failed to read downloads index: \(error.localizedDescription, privacy: .private)")
            ReChordPersistenceCodable.quarantineCorruptFile(at: indexURL)
            return HydratedIndexPayload(records: [], isCorrupt: true)
        }
        let decoded: [DownloadedTrackRecord]
        switch ReChordPersistenceCodable.decodeLossyArray(DownloadedTrackRecord.self, from: data) {
        case .empty:
            return HydratedIndexPayload(records: [], isCorrupt: false)
        case .corrupt:
            Self.logger.error("Downloads index is corrupted; quarantining and write-locking index")
            ReChordPersistenceCodable.quarantineCorruptFile(at: indexURL)
            return HydratedIndexPayload(records: [], isCorrupt: true)
        case .loaded(let items, let dropped):
            if dropped > 0 {
                Self.logger.warning("Recovered downloads index with \(dropped) malformed entry(ies); quarantining backup copy")
                ReChordPersistenceCodable.quarantineCorruptFile(at: indexURL)
            }
            decoded = items
        }
        let valid = decoded.filter { record in
            switch record.saveMode {
            case .customFolder:
                // Avoid eagerly probing security-scoped external volumes at cold launch;
                // still validate relative path safety lexically.
                return Self.safeChildURL(base: baseDirectory, relativePath: record.relativeFileName) != nil
            case .none, .appPrivate:
                guard let url = Self.safeChildURL(base: baseDirectory, relativePath: record.relativeFileName) else {
                    return false
                }
                return FileManager.default.fileExists(atPath: url.path)
            case .documentsFiles:
                guard let url = Self.safeChildURL(base: documentsDirectory, relativePath: record.relativeFileName) else {
                    return false
                }
                return FileManager.default.fileExists(atPath: url.path)
            }
        }
        return HydratedIndexPayload(records: valid, isCorrupt: false)
    }

    private func saveIndex() {
        guard !writesLocked else {
            Self.logger.warning("Skipping downloads index write because existing index file was corrupted and write-locked")
            return
        }
        do {
            try FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
            Self.excludeFromBackup(baseDirectory)
            let data = try JSONEncoder().encode(records)
            try data.write(to: indexURL, options: .atomic)
            Self.excludeFromBackup(indexURL)
        } catch {
            Self.logger.error("Failed to persist downloads index: \(error.localizedDescription, privacy: .private)")
        }
    }

    /// Marks an app-managed download directory or file as excluded from iCloud/iTunes backup (App Store Guideline 2.23).
    public nonisolated static func excludeFromBackup(_ url: URL) {
        var mutableURL = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutableURL.setResourceValues(values)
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
}
