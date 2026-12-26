// ReChordNetwork — Download artwork fetching, persistent offline artwork sidecars,
// orphan cleanup, and enriched metadata hand-off to `AudioTagEditor`.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import CryptoKit
import Foundation
import ReChordCore

/// Payload passed off-main-thread to the app container's post-download tagger before atomic commit.
public struct DownloadPostProcessContext: Sendable {
    public let stagedFileURL: URL
    public let song: Song
    public let artworkData: Data?
    public let artworkIsPng: Bool
    public let localArtworkURL: URL?

    public init(
        stagedFileURL: URL,
        song: Song,
        artworkData: Data?,
        artworkIsPng: Bool = false,
        localArtworkURL: URL? = nil
    ) {
        self.stagedFileURL = stagedFileURL
        self.song = song
        self.artworkData = artworkData
        self.artworkIsPng = artworkIsPng
        self.localArtworkURL = localArtworkURL
    }
}

/// Serializes sidecar file writes and orphan reclamation with monotonic write epochs so a stale
/// cleanup snapshot can never delete a freshly written artwork sidecar for an in-flight download.
actor DownloadArtworkSidecarCoordinator {
    static let shared = DownloadArtworkSidecarCoordinator()

    private var writeEpoch: UInt64 = 0
    private var protectedUntilEpoch: [String: UInt64] = [:]
    private var activeReclaimStartEpochs: [UUID: UInt64] = [:]

    func writeSidecarIfNeeded(_ data: Data, to fileURL: URL, directory: URL) throws {
        writeEpoch &+= 1
        if !activeReclaimStartEpochs.isEmpty {
            protectedUntilEpoch["Artwork/\(fileURL.lastPathComponent)"] = writeEpoch
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        DownloadStore.excludeFromBackup(directory)
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            try data.write(to: fileURL, options: .atomic)
            DownloadStore.excludeFromBackup(fileURL)
        }
    }

    func reclaimOrphans(
        baseDirectory: URL,
        activePathsProvider: @Sendable () async -> Set<String>?
    ) async {
        let reclaimId = UUID()
        let startEpoch = writeEpoch
        activeReclaimStartEpochs[reclaimId] = startEpoch
        defer {
            activeReclaimStartEpochs.removeValue(forKey: reclaimId)
            if let oldestActive = activeReclaimStartEpochs.values.min() {
                protectedUntilEpoch = protectedUntilEpoch.filter { $0.value > oldestActive }
            } else {
                protectedUntilEpoch.removeAll(keepingCapacity: true)
            }
        }

        // Fetch fresh active + in-flight paths on MainActor; abort fail-closed if store is gone/unhydrated.
        guard let liveActivePaths = await activePathsProvider() else {
            return
        }
        var keepPaths = liveActivePaths
        for (relPath, epoch) in protectedUntilEpoch where epoch > startEpoch {
            keepPaths.insert(relPath)
        }

        let artDir = DownloadStore.artworkSidecarDirectory(baseDirectory: baseDirectory)
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: artDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return
        }
        for url in entries {
            let rel = "Artwork/\(url.lastPathComponent)"
            if !keepPaths.contains(rel) {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }
}

extension DownloadStore {
    /// Directory storing persistent offline cover artwork sidecars alongside the download catalog.
    nonisolated static func artworkSidecarDirectory(baseDirectory: URL) -> URL {
        baseDirectory.appendingPathComponent("Artwork", isDirectory: true)
    }

    /// Marks an app-managed download directory or file as excluded from iCloud/iTunes backup (App Store Guideline 2.23).
    public nonisolated static func excludeFromBackup(_ url: URL) {
        var mutableURL = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutableURL.setResourceValues(values)
    }

    static func defaultDownloadsDirectory() -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return support.appendingPathComponent("ReChord/Downloads", isDirectory: true)
    }

    static func defaultDocumentsDownloadsDirectory() -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? defaultDownloadsDirectory()
        return docs.appendingPathComponent("Downloads", isDirectory: true)
    }

    /// Schedules serialized orphan artwork reclamation once the download catalog is hydrated from disk
    /// and not write-locked due to a corrupted index.
    func scheduleOrphanArtworkCleanup() {
        guard hasHydratedFromDisk, !writesLocked else { return }
        let artBaseDir = baseDirectory
        Task.detached(priority: .utility) { [weak self] in
            await DownloadArtworkSidecarCoordinator.shared.reclaimOrphans(baseDirectory: artBaseDir) { [weak self] in
                await MainActor.run {
                    guard let self, self.hasHydratedFromDisk, !self.writesLocked else { return nil }
                    return Set(self.records.compactMap(\.localArtworkRelativePath))
                        .union(self.inFlightArtworkCounts.keys)
                }
            }
        }
    }

    /// Deterministic candidate sidecar relative paths for an in-flight download so concurrent
    /// deletes cannot reclaim a sidecar before the download commits.
    nonisolated static func candidateArtworkSidecarRelativePaths(
        for song: Song,
        stream: ResolvedStream
    ) -> [String] {
        let candidateURL = upgradedArtworkURL(from: stream.resolvedArtworkURL ?? song.thumbnailURL)
            ?? stream.resolvedArtworkURL
            ?? song.thumbnailURL
        guard let candidateURL else { return [] }
        let digest = artworkSidecarDigest(for: candidateURL)
        return ["Artwork/\(digest).jpg", "Artwork/\(digest).png", "Artwork/\(digest).webp", "Artwork/\(digest).gif"]
    }

    private nonisolated static func artworkSidecarDigest(for url: URL) -> String {
        SHA256.hash(data: Data(url.absoluteString.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    /// Upgrades Google/YouTube Music thumbnail URLs (`lh3.googleusercontent.com` / `yt3.ggpht.com`)
    /// to high-resolution square artwork (`=w1200-h1200-l90-rj`) before downloading & embedding.
    public nonisolated static func upgradedArtworkURL(from url: URL?) -> URL? {
        guard let url else { return nil }
        guard let host = url.host?.lowercased(),
              host.contains("googleusercontent.com") || host.contains("ggpht.com") else {
            return url
        }
        let raw = url.absoluteString
        if let eqRange = raw.range(of: "=[a-zA-Z0-9_-]+$", options: .regularExpression) {
            let upgraded = String(raw[..<eqRange.lowerBound]) + "=w1200-h1200-l90-rj"
            return URL(string: upgraded) ?? url
        }
        return url
    }

    /// Returns the verified image extension and PNG flag for `data`, or `nil` if `data` is not a recognized image.
    nonisolated static func verifiedArtworkFormat(for data: Data) -> (ext: String, isPng: Bool)? {
        guard data.count >= 4 else { return nil }
        return data.withUnsafeBytes { rawBuf in
            let bytes = rawBuf.bindMemory(to: UInt8.self)
            guard bytes.count >= 4 else { return nil }
            if bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47 {
                return ("png", true)
            }
            if bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF {
                return ("jpg", false)
            }
            if bytes.count >= 12,
               bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46,
               bytes[8] == 0x57 && bytes[9] == 0x45 && bytes[10] == 0x42 && bytes[11] == 0x50 {
                return ("webp", false)
            }
            if bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x38 {
                return ("gif", false)
            }
            return nil
        }
    }

    /// Fetches cover artwork bytes off the main thread, verifies image headers, persists a deduplicated
    /// offline sidecar file under `<baseDirectory>/Artwork/<sha256>.<ext>`, and returns `(bytes, isPng, relativePath, fileURL)`.
    nonisolated static func fetchAndPersistDownloadArtwork(
        for song: Song,
        stream: ResolvedStream,
        baseDirectory: URL,
        session: URLSession?,
        allowsCellular: Bool = true
    ) async -> (data: Data, isPng: Bool, relativePath: String, fileURL: URL?)? {
        guard !Task.isCancelled else { return nil }
        let candidateURL = upgradedArtworkURL(from: stream.resolvedArtworkURL ?? song.thumbnailURL)
            ?? stream.resolvedArtworkURL
            ?? song.thumbnailURL
        guard let candidateURL else { return nil }

        let rawData: Data?
        if candidateURL.isFileURL {
            rawData = try? Data(contentsOf: candidateURL)
        } else {
            rawData = await fetchArtworkBytes(
                primary: candidateURL,
                fallback: (stream.resolvedArtworkURL ?? song.thumbnailURL),
                session: session,
                allowsCellular: allowsCellular
            )
        }

        guard !Task.isCancelled,
              let rawData,
              !rawData.isEmpty,
              rawData.count <= 15 * 1024 * 1024,
              let format = verifiedArtworkFormat(for: rawData) else {
            return nil
        }

        let digest = artworkSidecarDigest(for: candidateURL)
        let fileName = "\(digest).\(format.ext)"
        let artDir = artworkSidecarDirectory(baseDirectory: baseDirectory)
        let fileURL = artDir.appendingPathComponent(fileName)

        do {
            try await DownloadArtworkSidecarCoordinator.shared.writeSidecarIfNeeded(
                rawData,
                to: fileURL,
                directory: artDir
            )
            return (rawData, format.isPng, "Artwork/\(fileName)", fileURL)
        } catch {
            return (rawData, format.isPng, "", nil)
        }
    }

    private nonisolated static func fetchArtworkBytes(
        primary: URL,
        fallback: URL?,
        session: URLSession?,
        allowsCellular: Bool = true
    ) async -> Data? {
        let urlSession = session ?? URLSession.shared
        var candidates: [URL] = [primary]
        if let fallback, fallback != primary {
            candidates.append(fallback)
        }
        for url in candidates {
            guard !Task.isCancelled else { return nil }
            guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
                continue
            }
            var req = URLRequest(url: url)
            req.timeoutInterval = 12
            req.cachePolicy = .returnCacheDataElseLoad
            req.allowsCellularAccess = allowsCellular
            req.allowsExpensiveNetworkAccess = allowsCellular
            req.setValue(ReChordVersion.userAgent, forHTTPHeaderField: "User-Agent")
            if let (data, resp) = try? await urlSession.data(for: req),
               let http = resp as? HTTPURLResponse,
               (200..<300).contains(http.statusCode),
               !data.isEmpty,
               data.count <= 15 * 1024 * 1024 {
                if let contentType = http.value(forHTTPHeaderField: "Content-Type")?.lowercased(),
                   !contentType.isEmpty,
                   !contentType.contains("image/"),
                   !contentType.contains("application/octet-stream") {
                    continue
                }
                guard verifiedArtworkFormat(for: data) != nil else {
                    continue
                }
                return data
            }
        }
        return nil
    }

    /// Removes artwork sidecars in `<baseDirectory>/Artwork` that are no longer referenced by any download record.
    nonisolated static func reclaimOrphanedArtworkSidecars(
        keeping activeRelativePaths: Set<String>,
        baseDirectory: URL
    ) {
        let artDir = artworkSidecarDirectory(baseDirectory: baseDirectory)
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: artDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return
        }
        for url in entries {
            let rel = "Artwork/\(url.lastPathComponent)"
            if !activeRelativePaths.contains(rel) {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    nonisolated static func fileExtension(for mimeType: String, fallbackCodec: String) -> String {
        let lower = mimeType.lowercased()
        if lower.contains("flac") { return "flac" }
        if lower.contains("mp4") || lower.contains("aac") { return "m4a" }
        if lower.contains("mpeg") || lower.contains("mp3") { return "mp3" }
        if lower.contains("wav") { return "wav" }
        if lower.contains("webm") || lower.contains("opus") { return "webm" }
        return fallbackCodec.lowercased() == "flac" ? "flac" : "m4a"
    }

    nonisolated static func enrichSongMetadata(
        _ song: Song,
        from stream: ResolvedStream,
        options: DownloadRequestOptions? = nil
    ) -> Song {
        let resolvedCodec: String? = {
            let trimmed = stream.codecName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
            return song.codecName
        }()
        let resolvedBitrate: Int? = stream.bitrateKbps > 0 ? stream.bitrateKbps : song.bitrateKbps
        let resolvedSampleRate: Int? = stream.sampleRateHz ?? song.sampleRateHz
        let resolvedBitDepth: Int? = stream.bitDepth ?? song.bitDepth
        let resolvedTitle: String = {
            if !song.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return song.title
            }
            return stream.resolvedTitle ?? song.title
        }()
        let resolvedArtist: String = {
            if !song.artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               song.artist != "Unknown Artist" {
                return song.artist
            }
            return stream.resolvedAuthor ?? song.artist
        }()
        let resolvedAlbumArtist: String? = {
            if let explicit = options?.explicitAlbumArtist?.trimmingCharacters(in: .whitespacesAndNewlines),
               !explicit.isEmpty {
                return explicit
            }
            return song.albumArtist
        }()
        let resolvedTrackNumber: Int? = options?.trackNumber ?? song.trackNumber
        let resolvedThumb: URL? = stream.resolvedArtworkURL ?? song.thumbnailURL

        return Song(
            videoId: song.videoId,
            title: resolvedTitle,
            artist: resolvedArtist,
            thumbnailURL: resolvedThumb,
            durationSeconds: song.durationSeconds,
            artistId: song.artistId,
            artists: song.artists,
            albumId: song.albumId,
            albumName: song.albumName,
            albumArtist: resolvedAlbumArtist,
            genre: song.genre,
            trackNumber: resolvedTrackNumber,
            discNumber: song.discNumber,
            year: song.year,
            isVideo: song.isVideo,
            isVideoOrigin: song.isVideoOrigin,
            isExplicit: song.isExplicit,
            setVideoId: song.setVideoId,
            queueTier: song.queueTier,
            queueEntryId: song.queueEntryId,
            radioName: song.radioName,
            localURL: song.localURL,
            sourceKind: song.sourceKind,
            codecName: resolvedCodec,
            sampleRateHz: resolvedSampleRate,
            bitDepth: resolvedBitDepth,
            channelCount: song.channelCount,
            bitrateKbps: resolvedBitrate,
            replayGainTrackDb: song.replayGainTrackDb,
            replayGainAlbumDb: song.replayGainAlbumDb,
            cueStartSeconds: song.cueStartSeconds,
            cueEndSeconds: song.cueEndSeconds,
            dateAdded: song.dateAdded,
            dateModified: song.dateModified,
            fileSizeBytes: song.fileSizeBytes
        )
    }
}
