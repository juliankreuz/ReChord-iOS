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

extension DownloadStore {
    /// Directory storing persistent offline cover artwork sidecars alongside the download catalog.
    nonisolated static func artworkSidecarDirectory(baseDirectory: URL) -> URL {
        baseDirectory.appendingPathComponent("Artwork", isDirectory: true)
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

    /// Fetches cover artwork bytes off the main thread, persists a deduplicated offline sidecar file
    /// under `<baseDirectory>/Artwork/<sha256>.<ext>`, and returns `(bytes, isPng, relativePath, fileURL)`.
    nonisolated static func fetchAndPersistDownloadArtwork(
        for song: Song,
        stream: ResolvedStream,
        baseDirectory: URL,
        session: URLSession?
    ) async -> (data: Data, isPng: Bool, relativePath: String, fileURL: URL)? {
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
                session: session
            )
        }

        guard let rawData, !rawData.isEmpty, rawData.count <= 15 * 1024 * 1024 else {
            return nil
        }

        let isPng = rawData.count >= 8
            && rawData[0] == 0x89 && rawData[1] == 0x50 && rawData[2] == 0x4E && rawData[3] == 0x47
        let ext = isPng ? "png" : "jpg"
        let digest = SHA256.hash(data: Data(candidateURL.absoluteString.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        let fileName = "\(digest).\(ext)"
        let artDir = artworkSidecarDirectory(baseDirectory: baseDirectory)
        let fileURL = artDir.appendingPathComponent(fileName)

        do {
            try FileManager.default.createDirectory(at: artDir, withIntermediateDirectories: true)
            Self.excludeFromBackup(artDir)
            if !FileManager.default.fileExists(atPath: fileURL.path) {
                try rawData.write(to: fileURL, options: .atomic)
                Self.excludeFromBackup(fileURL)
            }
            return (rawData, isPng, "Artwork/\(fileName)", fileURL)
        } catch {
            return (rawData, isPng, "", fileURL)
        }
    }

    private nonisolated static func fetchArtworkBytes(
        primary: URL,
        fallback: URL?,
        session: URLSession?
    ) async -> Data? {
        let urlSession = session ?? URLSession.shared
        var candidates: [URL] = [primary]
        if let fallback, fallback != primary {
            candidates.append(fallback)
        }
        for url in candidates {
            guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
                continue
            }
            var req = URLRequest(url: url)
            req.timeoutInterval = 12
            req.cachePolicy = .returnCacheDataElseLoad
            req.setValue(ReChordVersion.userAgent, forHTTPHeaderField: "User-Agent")
            if let (data, resp) = try? await urlSession.data(for: req),
               let http = resp as? HTTPURLResponse,
               (200..<300).contains(http.statusCode),
               !data.isEmpty,
               data.count <= 15 * 1024 * 1024 {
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
