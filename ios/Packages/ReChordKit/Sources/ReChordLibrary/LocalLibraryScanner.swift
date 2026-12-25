// ReChordLibrary — Background-actor local hi-res library scanner + security-scoped folder bookmarks.
// Zero main-thread disk I/O; pre-computes sorted/grouped library projections off main thread.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import AVFAudio
import AVFoundation
import Foundation
import Observation
import ReChordCore

public struct BookmarkedFolder: Codable, Sendable, Hashable, Identifiable {
    public static let builtInDocumentsID = "builtin::documents"

    public let id: String
    public let displayName: String
    public let bookmarkData: Data
    public var includeSubfolders: Bool
    public let isBuiltInDocuments: Bool

    public init(
        id: String = UUID().uuidString,
        displayName: String,
        bookmarkData: Data,
        includeSubfolders: Bool = true,
        isBuiltInDocuments: Bool = false
    ) {
        self.id = id
        self.displayName = displayName
        self.bookmarkData = bookmarkData
        self.includeSubfolders = includeSubfolders
        self.isBuiltInDocuments = isBuiltInDocuments
    }

    private enum CodingKeys: String, CodingKey {
        case id, displayName, bookmarkData, includeSubfolders, isBuiltInDocuments
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        displayName = try container.decode(String.self, forKey: .displayName)
        bookmarkData = try container.decode(Data.self, forKey: .bookmarkData)
        includeSubfolders = try container.decodeIfPresent(Bool.self, forKey: .includeSubfolders) ?? true
        isBuiltInDocuments = try container.decodeIfPresent(Bool.self, forKey: .isBuiltInDocuments)
            ?? (id == Self.builtInDocumentsID)
    }

    /// Creates a bookmark entry representing the built-in ReChord Documents folder (`On My iPhone › ReChord`).
    public static func builtInDocuments(
        displayName: String = "ReChord",
        includeSubfolders: Bool = true
    ) -> BookmarkedFolder {
        BookmarkedFolder(
            id: builtInDocumentsID,
            displayName: displayName,
            bookmarkData: Data(),
            includeSubfolders: includeSubfolders,
            isBuiltInDocuments: true
        )
    }

    /// Creates a persisted security-scoped bookmark entry from a user-selected directory URL.
    public static func from(url: URL, includeSubfolders: Bool = true) -> BookmarkedFolder? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped { url.stopAccessingSecurityScopedResource() }
        }
        #if os(iOS)
        let options: URL.BookmarkCreationOptions = []
        #else
        let options: URL.BookmarkCreationOptions = [.withSecurityScope]
        #endif
        guard let data = try? url.bookmarkData(
            options: options,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        ) else {
            return nil
        }
        let name = url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent
        return BookmarkedFolder(
            displayName: name,
            bookmarkData: data,
            includeSubfolders: includeSubfolders,
            isBuiltInDocuments: false
        )
    }
}

public struct LocalScanTarget: Sendable, Hashable {
    public let url: URL
    public let includeSubfolders: Bool

    public init(url: URL, includeSubfolders: Bool = true) {
        self.url = url
        self.includeSubfolders = includeSubfolders
    }
}

public struct LocalExcludedTarget: Sendable, Hashable {
    public let standardizedPath: String
    public let includeSubfolders: Bool

    public init(url: URL, includeSubfolders: Bool = true) {
        self.standardizedPath = LocalLibraryScanner.canonicalPath(for: url)
        self.includeSubfolders = includeSubfolders
    }

    public init(standardizedPath: String, includeSubfolders: Bool = true) {
        self.standardizedPath = LocalLibraryScanner.normalizePathString(standardizedPath)
        self.includeSubfolders = includeSubfolders
    }

    public func excludes(fileURL: URL) -> Bool {
        let parent = LocalLibraryScanner.canonicalPath(for: fileURL.deletingLastPathComponent())
        if includeSubfolders {
            return parent == standardizedPath || parent.hasPrefix(standardizedPath + "/")
        }
        return parent == standardizedPath
    }
}

public struct LocalAlbumGroup: Sendable, Hashable, Identifiable {
    public var id: String { "\(artist)::\(title)" }
    public let title: String
    public let artist: String
    public let songs: [Song]
    public let isHiRes: Bool
    public let isLossless: Bool

    public init(title: String, artist: String, songs: [Song], isHiRes: Bool, isLossless: Bool) {
        self.title = title
        self.artist = artist
        self.songs = songs
        self.isHiRes = isHiRes
        self.isLossless = isLossless
    }
}

public struct LocalPlaylistGroup: Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let fileURL: URL
    public let songs: [Song]

    public init(id: String? = nil, name: String, fileURL: URL, songs: [Song]) {
        self.id = id ?? fileURL.standardizedFileURL.path
        self.name = name
        self.fileURL = fileURL
        self.songs = songs
    }
}

public struct LocalDirectoryGroup: Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let path: String
    public let songs: [Song]
    public let isHiRes: Bool
    public let isLossless: Bool

    public init(id: String? = nil, name: String, path: String, songs: [Song], isHiRes: Bool, isLossless: Bool) {
        self.id = id ?? path
        self.name = name
        self.path = path
        self.songs = songs
        self.isHiRes = isHiRes
        self.isLossless = isLossless
    }
}

public struct LocalLibrarySnapshot: Sendable, Equatable {
    public let songs: [Song]
    public let albums: [LocalAlbumGroup]
    public let playlists: [LocalPlaylistGroup]
    public let directories: [LocalDirectoryGroup]
    public let hiResCount: Int
    public let losslessCount: Int
    public let scannedFolderCount: Int

    public init(
        songs: [Song],
        albums: [LocalAlbumGroup],
        playlists: [LocalPlaylistGroup] = [],
        directories: [LocalDirectoryGroup] = [],
        hiResCount: Int,
        losslessCount: Int,
        scannedFolderCount: Int
    ) {
        self.songs = songs
        self.albums = albums
        self.playlists = playlists
        self.directories = directories
        self.hiResCount = hiResCount
        self.losslessCount = losslessCount
        self.scannedFolderCount = scannedFolderCount
    }

    public static let empty = LocalLibrarySnapshot(
        songs: [],
        albums: [],
        playlists: [],
        directories: [],
        hiResCount: 0,
        losslessCount: 0,
        scannedFolderCount: 0
    )
}

/// Supported native Apple CoreAudio + lossless extensions (extended in Phase 4 with DSD/FFmpeg).
public enum SupportedAudioFiles {
    public static let nativeExtensions: Set<String> = [
        "flac", "alac", "m4a", "wav", "aiff", "aif", "aifc", "mp3", "aac", "caf", "mp4",
    ]
    public static let extendedExtensions: Set<String> = [
        "dsf", "dff", "opus", "ogg", "webm", "mka", "ape", "wv",
    ]

    public static func isPlayableAudio(_ url: URL) -> Bool {
        nativeExtensions.contains(url.pathExtension.lowercased())
    }
}

/// Background actor responsible for scanning local audio files, parsing `.cue` sheets and local playlists,
/// and reading audio metadata without ever touching the main thread.
public actor LocalLibraryScanner {
    private static let playlistExtensions: Set<String> = ["m3u", "m3u8", "pls"]

    public init() {}

    /// Reads metadata for a single local audio file URL (e.g., opened via `.onOpenURL`).
    public func scanSingleFile(at url: URL) async -> Song {
        await readAudioMetadata(url: url)
    }

    /// Canonicalizes a file URL by resolving symlinks (`/var` ↔ `/private/var`),
    /// standardizing path components, and stripping trailing slashes.
    public nonisolated static func canonicalPath(for url: URL) -> String {
        normalizePathString(url.resolvingSymlinksInPath().standardizedFileURL.path)
    }

    public nonisolated static func normalizePathString(_ raw: String) -> String {
        var path = raw
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        return path
    }

    public func scan(
        folderURLs: [URL],
        onProgress: (@Sendable (Int, Int) -> Void)? = nil
    ) async -> LocalLibrarySnapshot {
        await scan(
            targets: folderURLs.map { LocalScanTarget(url: $0, includeSubfolders: true) },
            excludedTargets: [],
            minDurationSeconds: 0,
            onProgress: onProgress
        )
    }

    public func scan(
        targets: [LocalScanTarget],
        excludedTargets: [LocalExcludedTarget] = [],
        minDurationSeconds: Int = 0,
        onProgress: (@Sendable (Int, Int) -> Void)? = nil
    ) async -> LocalLibrarySnapshot {
        var discoveredSongs: [Song] = []
        var cueClaimedAudioPaths: Set<String> = []
        var seenAudioPaths: Set<String> = []
        var seenCuePaths: Set<String> = []
        var seenVideoIds: Set<String> = []
        var rootEntries: [(folder: URL, files: [URL], cueFiles: [URL], audioFiles: [URL])] = []

        for target in targets {
            let folder = target.url
            let scoped = folder.startAccessingSecurityScopedResource()
            defer {
                if scoped { folder.stopAccessingSecurityScopedResource() }
            }
            let rawFiles = enumerateFiles(in: folder, includeSubfolders: target.includeSubfolders)
            let fileURLs: [URL]
            if excludedTargets.isEmpty {
                fileURLs = rawFiles
            } else {
                fileURLs = rawFiles.filter { url in
                    !excludedTargets.contains { $0.excludes(fileURL: url) }
                }
            }
            let cueFiles = fileURLs.filter { $0.pathExtension.lowercased() == "cue" }
            let audioFiles = fileURLs.filter { SupportedAudioFiles.isPlayableAudio($0) }
            rootEntries.append((folder, fileURLs, cueFiles, audioFiles))
        }

        let totalWork = rootEntries.reduce(0) { $0 + $1.cueFiles.count + $1.audioFiles.count }
        var processed = 0
        onProgress?(0, totalWork)

        // Pass 1: Parse ALL .cue sheets across ALL scan roots BEFORE scanning standalone audio files,
        // preventing a monolithic disc image in root A from duplicating a .cue in root B.
        var cueImageMetaCache: [String: Song] = [:]
        var dirListingCache: [String: [String: URL]] = [:]
        for entry in rootEntries {
            let scoped = entry.folder.startAccessingSecurityScopedResource()
            defer {
                if scoped { entry.folder.stopAccessingSecurityScopedResource() }
            }

            for cueURL in entry.cueFiles {
                if Task.isCancelled { return .empty }
                let stdCuePath = Self.canonicalPath(for: cueURL)
                if seenCuePaths.insert(stdCuePath).inserted,
                   let rawData = try? Data(contentsOf: cueURL),
                   rawData.count <= 4 * 1024 * 1024,
                   let text = String(data: rawData, encoding: .utf8) ?? String(data: rawData, encoding: .isoLatin1) {
                    let sheet = CueSheetParser.parse(text)
                    let dir = cueURL.deletingLastPathComponent()
                    let canonicalDir = Self.canonicalPath(for: dir)
                    let dirPrefix = canonicalDir.hasSuffix("/") ? canonicalDir : canonicalDir + "/"
                    for trackEntry in sheet.tracks {
                        // Reject absolute paths or `../` traversal outside the CUE sheet's directory.
                        let rawName = trackEntry.fileName.replacingOccurrences(of: "\\", with: "/")
                        guard !rawName.isEmpty, !rawName.hasPrefix("/") else { continue }
                        var candidate = dir.appendingPathComponent(rawName)
                        if !FileManager.default.fileExists(atPath: candidate.path) {
                            // Case-insensitive filename fallback for case-sensitive APFS volumes.
                            let listing: [String: URL]
                            if let cached = dirListingCache[canonicalDir] {
                                listing = cached
                            } else {
                                let contents = (try? FileManager.default.contentsOfDirectory(
                                    at: dir,
                                    includingPropertiesForKeys: nil,
                                    options: [.skipsHiddenFiles]
                                )) ?? []
                                var map: [String: URL] = [:]
                                for item in contents {
                                    map[item.lastPathComponent.lowercased()] = item
                                }
                                dirListingCache[canonicalDir] = map
                                listing = map
                            }
                            let leafLower = URL(fileURLWithPath: rawName).lastPathComponent.lowercased()
                            if let matched = listing[leafLower] {
                                candidate = matched
                            }
                        }
                        guard FileManager.default.fileExists(atPath: candidate.path),
                              SupportedAudioFiles.isPlayableAudio(candidate) else { continue }
                        let canonicalAudio = Self.canonicalPath(for: candidate)
                        guard canonicalAudio.hasPrefix(dirPrefix) else { continue }
                        if excludedTargets.contains(where: { $0.excludes(fileURL: candidate) }) {
                            continue
                        }
                        cueClaimedAudioPaths.insert(canonicalAudio)
                        let baseMeta: Song
                        if let cached = cueImageMetaCache[canonicalAudio] {
                            baseMeta = cached
                        } else {
                            let loaded = await readAudioMetadata(url: candidate)
                            cueImageMetaCache[canonicalAudio] = loaded
                            baseMeta = loaded
                        }
                        let duration: Double? = {
                            if let end = trackEntry.endSeconds {
                                return max(0, end - trackEntry.startSeconds)
                            }
                            if let total = baseMeta.durationSeconds {
                                return max(0, total - trackEntry.startSeconds)
                            }
                            return nil
                        }()
                        if minDurationSeconds > 0, let d = duration, d < Double(minDurationSeconds) {
                            continue
                        }
                        let cueVideoId = "cue::\(canonicalAudio)#\(trackEntry.trackNumber)"
                        guard seenVideoIds.insert(cueVideoId).inserted else { continue }
                        discoveredSongs.append(Song(
                            videoId: cueVideoId,
                            title: trackEntry.title,
                            artist: trackEntry.performer ?? sheet.albumPerformer ?? baseMeta.artist,
                            durationSeconds: duration,
                            albumName: sheet.albumTitle ?? baseMeta.albumName,
                            albumArtist: sheet.albumPerformer ?? baseMeta.albumArtist,
                            genre: baseMeta.genre,
                            trackNumber: trackEntry.trackNumber,
                            discNumber: baseMeta.discNumber,
                            year: sheet.year ?? baseMeta.year,
                            localURL: candidate,
                            sourceKind: .local,
                            codecName: baseMeta.codecName,
                            sampleRateHz: baseMeta.sampleRateHz,
                            bitDepth: baseMeta.bitDepth,
                            channelCount: baseMeta.channelCount,
                            cueStartSeconds: trackEntry.startSeconds,
                            cueEndSeconds: trackEntry.endSeconds,
                            dateAdded: baseMeta.dateAdded,
                            isMqa: baseMeta.isMqa,
                            mqaOriginalSampleRateHz: baseMeta.mqaOriginalSampleRateHz
                        ))
                    }
                }
                processed += 1
                if processed % 10 == 0 || processed == totalWork {
                    onProgress?(processed, totalWork)
                }
            }
        }

        // Pass 2: Scan standalone audio files (skipping images already expanded by any .cue sheet or already seen).
        for entry in rootEntries {
            let scoped = entry.folder.startAccessingSecurityScopedResource()
            defer {
                if scoped { entry.folder.stopAccessingSecurityScopedResource() }
            }

            for audioURL in entry.audioFiles {
                if Task.isCancelled { return .empty }
                let stdPath = Self.canonicalPath(for: audioURL)
                if !cueClaimedAudioPaths.contains(stdPath), seenAudioPaths.insert(stdPath).inserted {
                    let song = await readAudioMetadata(url: audioURL)
                    let meetsDuration = minDurationSeconds <= 0
                        || song.durationSeconds == nil
                        || (song.durationSeconds ?? 0) >= Double(minDurationSeconds)
                    if meetsDuration, seenVideoIds.insert(song.videoId).inserted {
                        discoveredSongs.append(song)
                    }
                }
                processed += 1
                if processed % 10 == 0 || processed == totalWork {
                    onProgress?(processed, totalWork)
                }
            }
        }

        // Pre-sort once off main thread so SwiftUI lists never sort inside `body`.
        let sortedSongs = discoveredSongs.sorted { lhs, rhs in
            lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }

        let grouped = Dictionary(grouping: sortedSongs) { song in
            "\(song.albumArtist ?? song.artist)::\(song.albumName ?? "Unknown Album")"
        }
        let albums: [LocalAlbumGroup] = grouped.values.compactMap { tracks in
            guard let first = tracks.first else { return nil }
            let ordered = tracks.sorted {
                ($0.discNumber ?? 1, $0.trackNumber ?? Int.max, $0.title)
                    < ($1.discNumber ?? 1, $1.trackNumber ?? Int.max, $1.title)
            }
            return LocalAlbumGroup(
                title: first.albumName ?? "Unknown Album",
                artist: first.albumArtist ?? first.artist,
                songs: ordered,
                isHiRes: ordered.contains(where: \.isHiRes),
                isLossless: ordered.contains(where: \.isLossless)
            )
        }.sorted { lhs, rhs in
            lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }

        // Build lookup maps for resolving .m3u / .m3u8 / .pls playlist entries.
        // Exclude CUE-split tracks from single-file maps and only allow filename fallback when unique.
        var songByPath: [String: Song] = [:]
        var filenameCounts: [String: Int] = [:]
        var filenameCandidate: [String: Song] = [:]
        for song in sortedSongs where !song.isCueSplitTrack {
            if let localURL = song.localURL {
                let stdPath = Self.canonicalPath(for: localURL)
                if songByPath[stdPath] == nil {
                    songByPath[stdPath] = song
                }
                let filenameKey = localURL.lastPathComponent.lowercased()
                filenameCounts[filenameKey, default: 0] += 1
                if filenameCandidate[filenameKey] == nil {
                    filenameCandidate[filenameKey] = song
                }
            }
        }
        var uniqueSongByFilename: [String: Song] = [:]
        for (key, count) in filenameCounts where count == 1 {
            uniqueSongByFilename[key] = filenameCandidate[key]
        }

        // 3. Parse local .m3u / .m3u8 / .pls playlists
        var playlists: [LocalPlaylistGroup] = []
        var seenPlaylistPaths = Set<String>()
        for entry in rootEntries {
            let scoped = entry.folder.startAccessingSecurityScopedResource()
            defer {
                if scoped { entry.folder.stopAccessingSecurityScopedResource() }
            }
            let localPlaylists = entry.files.filter { Self.playlistExtensions.contains($0.pathExtension.lowercased()) }
            for plURL in localPlaylists {
                let stdPath = Self.canonicalPath(for: plURL)
                guard seenPlaylistPaths.insert(stdPath).inserted else { continue }
                guard let plData = try? Data(contentsOf: plURL),
                      plData.count <= 4 * 1024 * 1024,
                      let content = String(data: plData, encoding: .utf8)
                        ?? String(data: plData, encoding: .isoLatin1) else {
                    continue
                }
                let ext = plURL.pathExtension.lowercased()
                let parsedEntries = ext == "pls"
                    ? PlaylistParser.parsePLS(content)
                    : PlaylistParser.parseM3U(content)
                let baseDir = plURL.deletingLastPathComponent()
                var resolvedSongs: [Song] = []
                var seenTrackIds = Set<String>()
                for plEntry in parsedEntries {
                    let normalizedLoc = plEntry.location.replacingOccurrences(of: "\\", with: "/")
                    // Skip non-file URI schemes (http://, https://, rtsp://, etc.)
                    if let schemeRange = normalizedLoc.range(of: "://") {
                        let scheme = normalizedLoc[..<schemeRange.lowerBound].lowercased()
                        guard scheme == "file" else { continue }
                    }
                    let resolvedURL: URL
                    if normalizedLoc.lowercased().hasPrefix("file://"), let fileURL = URL(string: normalizedLoc) {
                        resolvedURL = fileURL
                    } else if normalizedLoc.hasPrefix("/") {
                        let rawURL = URL(fileURLWithPath: normalizedLoc)
                        if FileManager.default.fileExists(atPath: rawURL.path) {
                            resolvedURL = rawURL
                        } else if let decoded = normalizedLoc.removingPercentEncoding {
                            resolvedURL = URL(fileURLWithPath: decoded)
                        } else {
                            resolvedURL = rawURL
                        }
                    } else {
                        let rawURL = baseDir.appendingPathComponent(normalizedLoc)
                        if FileManager.default.fileExists(atPath: rawURL.path) {
                            resolvedURL = rawURL
                        } else if let decoded = normalizedLoc.removingPercentEncoding {
                            resolvedURL = baseDir.appendingPathComponent(decoded)
                        } else {
                            resolvedURL = rawURL
                        }
                    }
                    let matched = songByPath[Self.canonicalPath(for: resolvedURL)]
                        ?? uniqueSongByFilename[resolvedURL.lastPathComponent.lowercased()]
                    if let matched, seenTrackIds.insert(matched.videoId).inserted {
                        resolvedSongs.append(matched)
                    }
                }
                if !resolvedSongs.isEmpty {
                    let name = plURL.deletingPathExtension().lastPathComponent
                    playlists.append(LocalPlaylistGroup(
                        name: name.isEmpty ? "Playlist" : name,
                        fileURL: plURL,
                        songs: resolvedSongs
                    ))
                }
            }
        }
        playlists.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        // 4. Group songs by parent directory for folder browsing
        let dirGrouped = Dictionary(grouping: sortedSongs) { song -> String in
            guard let localURL = song.localURL else { return "" }
            return Self.canonicalPath(for: localURL.deletingLastPathComponent())
        }
        let directories: [LocalDirectoryGroup] = dirGrouped.compactMap { path, tracks in
            guard !path.isEmpty, !tracks.isEmpty else { return nil }
            let dirURL = URL(fileURLWithPath: path)
            let name = dirURL.lastPathComponent.isEmpty ? path : dirURL.lastPathComponent
            let ordered = tracks.sorted {
                ($0.discNumber ?? 1, $0.trackNumber ?? Int.max, $0.title)
                    < ($1.discNumber ?? 1, $1.trackNumber ?? Int.max, $1.title)
            }
            return LocalDirectoryGroup(
                name: name,
                path: path,
                songs: ordered,
                isHiRes: ordered.contains(where: \.isHiRes),
                isLossless: ordered.contains(where: \.isLossless)
            )
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        let hiResCount = sortedSongs.filter(\.isHiRes).count
        let losslessCount = sortedSongs.filter(\.isLossless).count

        return LocalLibrarySnapshot(
            songs: sortedSongs,
            albums: albums,
            playlists: playlists,
            directories: directories,
            hiResCount: hiResCount,
            losslessCount: losslessCount,
            scannedFolderCount: targets.count
        )
    }

    private func enumerateFiles(in root: URL, includeSubfolders: Bool) -> [URL] {
        var options: FileManager.DirectoryEnumerationOptions = [.skipsHiddenFiles, .skipsPackageDescendants]
        if !includeSubfolders {
            options.insert(.skipsSubdirectoryDescendants)
        }
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .creationDateKey],
            options: options
        ) else {
            return []
        }
        var results: [URL] = []
        while let next = enumerator.nextObject() as? URL {
            if let values = try? next.resourceValues(forKeys: [.isRegularFileKey]),
               values.isRegularFile == true {
                results.append(next)
            }
        }
        return results
    }

    private func readAudioMetadata(url: URL) async -> Song {
        let fallbackTitle = url.deletingPathExtension().lastPathComponent
        var title = fallbackTitle
        var artist = "Unknown Artist"
        var albumName: String? = nil
        var albumArtist: String? = nil
        var genre: String? = nil
        var year: Int? = nil
        var trackNumber: Int? = nil
        var discNumber: Int? = nil
        var durationSeconds: Double? = nil
        var sampleRateHz: Int? = nil
        var bitDepth: Int? = nil
        var channelCount: Int? = nil
        var codecName = url.pathExtension.uppercased()

        let probed = StreamFormatProbe.probe(fileURL: url)
        if let probed {
            codecName = probed.codecName
            sampleRateHz = probed.sampleRateHz
            bitDepth = probed.bitDepth
            channelCount = probed.channelCount
        }

        if let audioFile = try? AVAudioFile(forReading: url) {
            let sr = audioFile.processingFormat.sampleRate
            if sr > 0 {
                if sampleRateHz == nil {
                    sampleRateHz = Int(sr.rounded())
                }
                durationSeconds = Double(audioFile.length) / sr
            }
            if channelCount == nil {
                channelCount = Int(audioFile.processingFormat.channelCount)
            }
            let asbd = audioFile.fileFormat.streamDescription.pointee
            if probed == nil {
                switch asbd.mFormatID {
                case kAudioFormatFLAC: codecName = "FLAC"
                case kAudioFormatAppleLossless: codecName = "ALAC"
                case kAudioFormatLinearPCM:
                    codecName = url.pathExtension.lowercased().hasPrefix("aif") ? "AIFF" : "WAV"
                case kAudioFormatMPEGLayer3: codecName = "MP3"
                case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2:
                    codecName = "AAC"
                case kAudioFormatOpus: codecName = "OPUS"
                case kAudioFormatEnhancedAC3: codecName = "EAC3"
                default: break
                }
            }
            if bitDepth == nil {
                if let depth = audioFile.fileFormat.settings[AVLinearPCMBitDepthKey] as? Int, depth > 0 {
                    bitDepth = depth
                } else if asbd.mBitsPerChannel > 0 {
                    bitDepth = Int(asbd.mBitsPerChannel)
                }
            }
        }

        let asset = AVURLAsset(url: url)
        if let commonMeta = try? await asset.load(.commonMetadata) {
            for item in commonMeta {
                guard let key = item.commonKey else { continue }
                if let value = try? await item.load(.stringValue) {
                    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { continue }
                    switch key {
                    case .commonKeyTitle: title = trimmed
                    case .commonKeyArtist: artist = trimmed
                    case .commonKeyAlbumName: albumName = trimmed
                    case .commonKeyType:
                        if genre == nil { genre = trimmed }
                    case .commonKeyCreationDate:
                        if year == nil { year = Self.parseYear(from: trimmed) }
                    default: break
                    }
                }
            }
        }

        // Read format-specific tags (ID3, iTunes/MP4, QuickTime, Vorbis/FLAC) for albumArtist, genre, year, track & disc numbers.
        if let formats = try? await asset.load(.availableMetadataFormats) {
            for format in formats {
                guard let items = try? await asset.loadMetadata(for: format) else { continue }
                for item in items {
                    let identifierRaw = item.identifier?.rawValue.lowercased() ?? ""
                    let keyRaw = (item.key as? String)?.lowercased() ?? ""

                    if artist == "Unknown Artist",
                       identifierRaw.hasSuffix("/tpe1") || identifierRaw.hasSuffix("/©art")
                        || identifierRaw.hasSuffix("/artist")
                        || keyRaw == "tpe1" || keyRaw == "©art" || keyRaw == "artist" || keyRaw == "author" {
                        if let val = try? await item.load(.stringValue) {
                            let trimmed = val.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !trimmed.isEmpty { artist = trimmed }
                        }
                    } else if albumArtist == nil,
                       identifierRaw.contains("albumartist") || identifierRaw.hasSuffix("/tpe2") || identifierRaw.hasSuffix("/aart")
                        || keyRaw == "tpe2" || keyRaw == "aart" || keyRaw == "albumartist" || keyRaw == "album_artist" {
                        if let val = try? await item.load(.stringValue) {
                            let trimmed = val.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !trimmed.isEmpty { albumArtist = trimmed }
                        }
                    } else if genre == nil,
                              identifierRaw.contains("genre") || identifierRaw.hasSuffix("/tcon") || identifierRaw.hasSuffix("/gnre")
                                || keyRaw == "tcon" || keyRaw == "genre" || keyRaw == "©gen" {
                        if let val = try? await item.load(.stringValue) {
                            let cleaned = Self.cleanGenre(val)
                            if let cleaned { genre = cleaned }
                        }
                    } else if year == nil,
                              identifierRaw.contains("year") || identifierRaw.contains("releasedate") || identifierRaw.contains("creationdate")
                                || identifierRaw.hasSuffix("/tyer") || identifierRaw.hasSuffix("/tdrc") || identifierRaw.hasSuffix("/©day")
                                || keyRaw == "tyer" || keyRaw == "tdrc" || keyRaw == "date" || keyRaw == "year" || keyRaw == "©day" {
                        if let val = try? await item.load(.stringValue), let parsed = Self.parseYear(from: val) {
                            year = parsed
                        } else if let num = try? await item.load(.numberValue), (1000...2999).contains(num.intValue) {
                            year = num.intValue
                        }
                    } else if trackNumber == nil,
                              identifierRaw.contains("tracknumber") || identifierRaw.hasSuffix("/trck") || identifierRaw.hasSuffix("/trkn")
                                || keyRaw == "trck" || keyRaw == "trkn" || keyRaw == "tracknumber" {
                        if let val = try? await item.load(.stringValue), let parsed = Self.parseLeadingPositiveInt(from: val) {
                            trackNumber = parsed
                        } else if let num = try? await item.load(.numberValue), num.intValue > 0 {
                            trackNumber = num.intValue
                        } else if let data = try? await item.load(.dataValue), let parsed = Self.parseBinaryIndexPair(data) {
                            trackNumber = parsed
                        }
                    } else if discNumber == nil,
                              identifierRaw.contains("discnumber") || identifierRaw.hasSuffix("/tpos") || identifierRaw.hasSuffix("/disk")
                                || keyRaw == "tpos" || keyRaw == "disk" || keyRaw == "discnumber" {
                        if let val = try? await item.load(.stringValue), let parsed = Self.parseLeadingPositiveInt(from: val) {
                            discNumber = parsed
                        } else if let num = try? await item.load(.numberValue), num.intValue > 0 {
                            discNumber = num.intValue
                        } else if let data = try? await item.load(.dataValue), let parsed = Self.parseBinaryIndexPair(data) {
                            discNumber = parsed
                        }
                    }
                }
            }
        }

        var isMqa = false
        var mqaOriginalSampleRateHz: Int?

        // Fallback for FLAC files with leading padding/ID3v2 tags or missing AVAsset Vorbis metadata.
        if url.pathExtension.lowercased() == "flac",
           let flacMeta = TolerantFlacMetadataParser.parse(fileURL: url) {
            codecName = "FLAC"
            if sampleRateHz == nil { sampleRateHz = flacMeta.sampleRateHz }
            if bitDepth == nil { bitDepth = flacMeta.bitDepth }
            if channelCount == nil { channelCount = flacMeta.channelCount }
            if durationSeconds == nil { durationSeconds = flacMeta.durationSeconds }
            if title == fallbackTitle, let t = flacMeta.title, !t.isEmpty { title = t }
            if artist == "Unknown Artist", let a = flacMeta.artist, !a.isEmpty { artist = a }
            if albumName == nil, let al = flacMeta.albumName, !al.isEmpty { albumName = al }
            if albumArtist == nil, let aa = flacMeta.albumArtist, !aa.isEmpty { albumArtist = aa }
            if genre == nil, let g = flacMeta.genre, !g.isEmpty { genre = g }
            if year == nil { year = flacMeta.year }
            if trackNumber == nil { trackNumber = flacMeta.trackNumber }
            if discNumber == nil { discNumber = flacMeta.discNumber }
            if flacMeta.isMqa {
                isMqa = true
                mqaOriginalSampleRateHz = flacMeta.mqaOriginalSampleRateHz
            }
        }

        if artist == "Unknown Artist", let aa = albumArtist, !aa.isEmpty {
            artist = aa
        }

        let dateAdded = (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate
        return Song(
            videoId: "local::\(url.standardizedFileURL.path)",
            title: title,
            artist: artist,
            durationSeconds: durationSeconds,
            albumName: albumName,
            albumArtist: albumArtist,
            genre: genre,
            trackNumber: trackNumber,
            discNumber: discNumber,
            year: year,
            localURL: url,
            sourceKind: .local,
            codecName: codecName,
            sampleRateHz: sampleRateHz,
            bitDepth: bitDepth,
            channelCount: channelCount,
            dateAdded: dateAdded,
            isMqa: isMqa,
            mqaOriginalSampleRateHz: mqaOriginalSampleRateHz
        )
    }

    private static func parseYear(from raw: String) -> Int? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 4 else { return nil }
        let prefix = String(trimmed.prefix(4))
        guard let y = Int(prefix), (1000...2999).contains(y) else { return nil }
        return y
    }

    private static func parseLeadingPositiveInt(from raw: String) -> Int? {
        let head = raw.split(separator: "/").first.map(String.init) ?? raw
        let digits = head.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let val = Int(digits), val > 0 else { return nil }
        return val
    }

    private static func parseBinaryIndexPair(_ data: Data) -> Int? {
        // MP4 `trkn` / `disk` atoms store 2 zero bytes followed by a big-endian UInt16 index.
        guard data.count >= 4 else { return nil }
        let index = Int(UInt16(data[2]) << 8 | UInt16(data[3]))
        return index > 0 ? index : nil
    }

    private static func cleanGenre(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // Strip legacy ID3 numeric wrappers like "(17)Rock" -> "Rock"
        if trimmed.hasPrefix("("), let close = trimmed.firstIndex(of: ")") {
            let after = String(trimmed[trimmed.index(after: close)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            return after.isEmpty ? nil : after
        }
        return trimmed
    }
}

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
        isScanning = false
        scanProcessedCount = 0
        scanTotalCount = 0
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
            }
        }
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

// MARK: - Tolerant Padded FLAC Metadata & Frame Sync Parser (Upstream v1.31.0 Parity)

/// Parsed STREAMINFO and Vorbis Comment metadata recovered from a FLAC file,
/// including files with stray leading zero-padding or prepended ID3v2 headers.
public struct FlacParsedMetadata: Sendable, Equatable {
    public let sampleRateHz: Int?
    public let bitDepth: Int?
    public let channelCount: Int?
    public let durationSeconds: Double?
    public let title: String?
    public let artist: String?
    public let albumName: String?
    public let albumArtist: String?
    public let genre: String?
    public let year: Int?
    public let trackNumber: Int?
    public let discNumber: Int?
    public let firstAudioFrameOffset: Int?
    public let isMqa: Bool
    public let mqaOriginalSampleRateHz: Int?

    public init(
        sampleRateHz: Int?,
        bitDepth: Int?,
        channelCount: Int?,
        durationSeconds: Double?,
        title: String?,
        artist: String?,
        albumName: String?,
        albumArtist: String?,
        genre: String?,
        year: Int?,
        trackNumber: Int?,
        discNumber: Int?,
        firstAudioFrameOffset: Int?,
        isMqa: Bool = false,
        mqaOriginalSampleRateHz: Int? = nil
    ) {
        self.sampleRateHz = sampleRateHz
        self.bitDepth = bitDepth
        self.channelCount = channelCount
        self.durationSeconds = durationSeconds
        self.title = title
        self.artist = artist
        self.albumName = albumName
        self.albumArtist = albumArtist
        self.genre = genre
        self.year = year
        self.trackNumber = trackNumber
        self.discNumber = discNumber
        self.firstAudioFrameOffset = firstAudioFrameOffset
        self.isMqa = isMqa
        self.mqaOriginalSampleRateHz = mqaOriginalSampleRateHz
    }
}

public enum TolerantFlacMetadataParser: Sendable {
    private static let maxHeaderScanBytes = 256 * 1024
    private static let maxVorbisBlockBytes = 2 * 1024 * 1024
    private static let flacMagic: [UInt8] = [0x66, 0x4C, 0x61, 0x43] // "fLaC"

    /// Parses MQA identity and original studio sample rate from lowercased Vorbis comments.
    public static func parseMqaInfo(comments: [String: String]) -> (isMqa: Bool, originalSampleRateHz: Int?) {
        let lowercased = Dictionary(comments.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { first, _ in first })
        let encoder = lowercased["encoder"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let mqa = lowercased["mqaencoder"] != nil || encoder.lowercased().hasPrefix("mqaencode")
        guard mqa else { return (false, nil) }
        let origRate = lowercased["originalsamplerate"]
            .flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .flatMap { $0 > 0 ? $0 : nil }
        return (true, origRate)
    }

    public static func parse(fileURL: URL) -> FlacParsedMetadata? {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return nil }
        defer { try? handle.close() }
        let fileSize = (try? handle.seekToEnd()) ?? 0
        guard fileSize >= 8 else { return nil }
        try? handle.seek(toOffset: 0)

        // Seek past arbitrarily large prepended ID3v2 headers (>256 KB) before scanning for `fLaC`.
        var scanStart: UInt64 = 0
        if let probe = try? handle.read(upToCount: 10), probe.count == 10 {
            let p = [UInt8](probe)
            if p[0] == 0x49 && p[1] == 0x44 && p[2] == 0x33 {
                let ver = p[3]
                let flags = p[5]
                let id3Size = UInt64((Int(p[6] & 0x7F) << 21) | (Int(p[7] & 0x7F) << 14) | (Int(p[8] & 0x7F) << 7) | Int(p[9] & 0x7F))
                let footerLen: UInt64 = (ver == 4 && (flags & 0x10) != 0) ? 10 : 0
                let afterId3 = 10 + id3Size + footerLen
                if afterId3 + 4 <= fileSize {
                    scanStart = afterId3
                }
            }
        }

        try? handle.seek(toOffset: scanStart)
        let probeWindowLen = Int(min(UInt64(131_076), fileSize - scanStart))
        guard probeWindowLen >= 4,
              let windowData = try? handle.read(upToCount: probeWindowLen) else {
            return nil
        }
        let windowBytes = [UInt8](windowData)
        guard windowBytes.count >= 4 else { return nil }
        var relativeMagic: Int?
        for idx in 0...(windowBytes.count - 4) {
            if windowBytes[idx] == flacMagic[0]
                && windowBytes[idx + 1] == flacMagic[1]
                && windowBytes[idx + 2] == flacMagic[2]
                && windowBytes[idx + 3] == flacMagic[3] {
                relativeMagic = idx
                break
            }
        }
        guard let rel = relativeMagic else { return nil }

        var offset = scanStart + UInt64(rel) + 4
        var sampleRateHz: Int?
        var bitDepth: Int?
        var channelCount: Int?
        var durationSeconds: Double?
        var title: String?
        var artist: String?
        var albumName: String?
        var albumArtist: String?
        var genre: String?
        var year: Int?
        var trackNumber: Int?
        var discNumber: Int?
        var isMqa = false
        var mqaOriginalSampleRateHz: Int?
        var metadataBlocksVisited = 0

        // Structurally seek past arbitrarily large PICTURE/PADDING blocks without capping at 256 KB.
        while offset + 4 <= fileSize && metadataBlocksVisited < 64 {
            metadataBlocksVisited += 1
            try? handle.seek(toOffset: offset)
            guard let hdr = try? handle.read(upToCount: 4), hdr.count == 4 else { break }
            let h = [UInt8](hdr)
            let isLast = (h[0] & 0x80) != 0
            let blockType = h[0] & 0x7F
            let blockLength = (Int(h[1]) << 16) | (Int(h[2]) << 8) | Int(h[3])
            offset += 4
            guard blockLength >= 0, offset + UInt64(blockLength) <= fileSize else { break }

            if blockType == 0 && blockLength >= 34 {
                if let si = try? handle.read(upToCount: 34), si.count >= 18 {
                    let b = [UInt8](si)
                    let sr = (Int(b[10]) << 12) | (Int(b[11]) << 4) | (Int(b[12]) >> 4)
                    let ch = ((Int(b[12]) >> 1) & 0x07) + 1
                    let bps = (((Int(b[12]) & 0x01) << 4) | (Int(b[13]) >> 4)) + 1
                    let totalSamples: UInt64 = (UInt64(b[13] & 0x0F) << 32)
                        | (UInt64(b[14]) << 24)
                        | (UInt64(b[15]) << 16)
                        | (UInt64(b[16]) << 8)
                        | UInt64(b[17])
                    if sr > 0 { sampleRateHz = sr }
                    if ch > 0 { channelCount = ch }
                    if bps > 0 { bitDepth = bps }
                    if sr > 0 && totalSamples > 0 {
                        durationSeconds = Double(totalSamples) / Double(sr)
                    }
                }
            } else if blockType == 4 && blockLength <= maxVorbisBlockBytes {
                if let vcData = try? handle.read(upToCount: blockLength), vcData.count == blockLength {
                    let vcBytes = [UInt8](vcData)
                    let comments = parseVorbisComments(bytes: vcBytes, start: 0, length: blockLength)
                    if title == nil { title = comments["title"] }
                    if artist == nil { artist = comments["artist"] }
                    if albumName == nil { albumName = comments["album"] }
                    if albumArtist == nil { albumArtist = comments["albumartist"] ?? comments["album_artist"] }
                    if genre == nil { genre = comments["genre"] }
                    if year == nil, let rawDate = comments["date"] ?? comments["year"] {
                        let prefix = String(rawDate.prefix(4))
                        if let y = Int(prefix), (1000...2999).contains(y) { year = y }
                    }
                    if trackNumber == nil, let rawTrack = comments["tracknumber"] {
                        let head = rawTrack.split(separator: "/").first.map(String.init) ?? rawTrack
                        if let n = Int(head.trimmingCharacters(in: .whitespaces)), n > 0 { trackNumber = n }
                    }
                    if discNumber == nil, let rawDisc = comments["discnumber"] {
                        let head = rawDisc.split(separator: "/").first.map(String.init) ?? rawDisc
                        if let n = Int(head.trimmingCharacters(in: .whitespaces)), n > 0 { discNumber = n }
                    }
                    let mqaInfo = parseMqaInfo(comments: comments)
                    if mqaInfo.isMqa {
                        isMqa = true
                        mqaOriginalSampleRateHz = mqaInfo.originalSampleRateHz ?? mqaOriginalSampleRateHz
                    }
                }
            }

            offset += UInt64(blockLength)
            if isLast { break }
        }

        var audioFrameOffset: Int?
        if offset < fileSize {
            try? handle.seek(toOffset: offset)
            let frameScanLen = Int(min(UInt64(131_072), fileSize - offset))
            if frameScanLen >= 6, let frameData = try? handle.read(upToCount: frameScanLen) {
                if let relFrame = findValidFlacFrameOffset(in: [UInt8](frameData), startingAt: 0),
                   let absFrame = Int(exactly: offset + UInt64(relFrame)) {
                    audioFrameOffset = absFrame
                }
            }
        }

        return FlacParsedMetadata(
            sampleRateHz: sampleRateHz,
            bitDepth: bitDepth,
            channelCount: channelCount,
            durationSeconds: durationSeconds,
            title: title,
            artist: artist,
            albumName: albumName,
            albumArtist: albumArtist,
            genre: genre,
            year: year,
            trackNumber: trackNumber,
            discNumber: discNumber,
            firstAudioFrameOffset: audioFrameOffset,
            isMqa: isMqa,
            mqaOriginalSampleRateHz: mqaOriginalSampleRateHz
        )
    }

    public static func parse(data: Data) -> FlacParsedMetadata? {
        let bytes = [UInt8](data)
        guard let magicOffset = findFlacMagicOffset(in: bytes) else { return nil }

        var offset = magicOffset + 4
        var sampleRateHz: Int?
        var bitDepth: Int?
        var channelCount: Int?
        var durationSeconds: Double?
        var title: String?
        var artist: String?
        var albumName: String?
        var albumArtist: String?
        var genre: String?
        var year: Int?
        var trackNumber: Int?
        var discNumber: Int?
        var isMqa = false
        var mqaOriginalSampleRateHz: Int?
        var metadataBlocksVisited = 0

        while offset + 4 <= bytes.count && metadataBlocksVisited < 64 {
            metadataBlocksVisited += 1
            let headerByte = bytes[offset]
            let isLast = (headerByte & 0x80) != 0
            let blockType = headerByte & 0x7F
            let blockLength = (Int(bytes[offset + 1]) << 16)
                | (Int(bytes[offset + 2]) << 8)
                | Int(bytes[offset + 3])
            offset += 4

            guard blockLength >= 0, offset + blockLength <= bytes.count else { break }

            if blockType == 0 && blockLength >= 34 {
                // STREAMINFO (RFC 9639 §8.2)
                let sr = (Int(bytes[offset + 10]) << 12)
                    | (Int(bytes[offset + 11]) << 4)
                    | (Int(bytes[offset + 12]) >> 4)
                let ch = ((Int(bytes[offset + 12]) >> 1) & 0x07) + 1
                let bps = (((Int(bytes[offset + 12]) & 0x01) << 4)
                    | (Int(bytes[offset + 13]) >> 4)) + 1
                let totalSamples: UInt64 = (UInt64(bytes[offset + 13] & 0x0F) << 32)
                    | (UInt64(bytes[offset + 14]) << 24)
                    | (UInt64(bytes[offset + 15]) << 16)
                    | (UInt64(bytes[offset + 16]) << 8)
                    | UInt64(bytes[offset + 17])

                if sr > 0 { sampleRateHz = sr }
                if ch > 0 { channelCount = ch }
                if bps > 0 { bitDepth = bps }
                if sr > 0 && totalSamples > 0 {
                    durationSeconds = Double(totalSamples) / Double(sr)
                }
            } else if blockType == 4 && blockLength <= maxVorbisBlockBytes {
                // VORBIS_COMMENT
                let comments = parseVorbisComments(bytes: bytes, start: offset, length: blockLength)
                if title == nil { title = comments["title"] }
                if artist == nil { artist = comments["artist"] }
                if albumName == nil { albumName = comments["album"] }
                if albumArtist == nil { albumArtist = comments["albumartist"] ?? comments["album_artist"] }
                if genre == nil { genre = comments["genre"] }
                if year == nil, let rawDate = comments["date"] ?? comments["year"] {
                    let prefix = String(rawDate.prefix(4))
                    if let y = Int(prefix), (1000...2999).contains(y) { year = y }
                }
                if trackNumber == nil, let rawTrack = comments["tracknumber"] {
                    let head = rawTrack.split(separator: "/").first.map(String.init) ?? rawTrack
                    if let n = Int(head.trimmingCharacters(in: .whitespaces)), n > 0 { trackNumber = n }
                }
                if discNumber == nil, let rawDisc = comments["discnumber"] {
                    let head = rawDisc.split(separator: "/").first.map(String.init) ?? rawDisc
                    if let n = Int(head.trimmingCharacters(in: .whitespaces)), n > 0 { discNumber = n }
                }
                let mqaInfo = parseMqaInfo(comments: comments)
                if mqaInfo.isMqa {
                    isMqa = true
                    mqaOriginalSampleRateHz = mqaInfo.originalSampleRateHz ?? mqaOriginalSampleRateHz
                }
            }

            offset += blockLength
            if isLast { break }
        }

        let audioFrameOffset = findValidFlacFrameOffset(in: bytes, startingAt: offset)
        return FlacParsedMetadata(
            sampleRateHz: sampleRateHz,
            bitDepth: bitDepth,
            channelCount: channelCount,
            durationSeconds: durationSeconds,
            title: title,
            artist: artist,
            albumName: albumName,
            albumArtist: albumArtist,
            genre: genre,
            year: year,
            trackNumber: trackNumber,
            discNumber: discNumber,
            firstAudioFrameOffset: audioFrameOffset,
            isMqa: isMqa,
            mqaOriginalSampleRateHz: mqaOriginalSampleRateHz
        )
    }

    /// Scans past leading zero-padding or prepended ID3v2 tags to locate the `fLaC` stream marker.
    public static func findFlacMagicOffset(in bytes: [UInt8]) -> Int? {
        guard bytes.count >= 4 else { return nil }
        var start = 0
        // Skip prepended ID3v2 header if present (`ID3` + version(2) + flags(1) + synchsafe size(4))
        if bytes.count >= 10 && bytes[0] == 0x49 && bytes[1] == 0x44 && bytes[2] == 0x33 {
            let size = (Int(bytes[6] & 0x7F) << 21)
                | (Int(bytes[7] & 0x7F) << 14)
                | (Int(bytes[8] & 0x7F) << 7)
                | Int(bytes[9] & 0x7F)
            let afterId3 = 10 + size
            if afterId3 <= bytes.count - 4 {
                start = afterId3
            }
        }
        let scanLimit = min(bytes.count - 4, start + 131_072)
        guard start <= scanLimit else { return nil }
        for idx in start...scanLimit {
            if bytes[idx] == flacMagic[0]
                && bytes[idx + 1] == flacMagic[1]
                && bytes[idx + 2] == flacMagic[2]
                && bytes[idx + 3] == flacMagic[3] {
                return idx
            }
        }
        return nil
    }

    /// Scans past stray pre-frame zero-padding to locate the first RFC 9639 CRC-8-verified FLAC audio frame.
    public static func findValidFlacFrameOffset(in bytes: [UInt8], startingAt start: Int = 0) -> Int? {
        guard start >= 0, bytes.count - start >= 6 else { return nil }
        let limit = min(bytes.count - 5, start + 131_072)
        guard start < limit else { return nil }
        for i in start..<limit {
            if isValidFlacFrameHeader(bytes: bytes, offset: i, limit: bytes.count) {
                return i
            }
        }
        return nil
    }

    private static func isValidFlacFrameHeader(bytes: [UInt8], offset: Int, limit: Int) -> Bool {
        guard offset + 6 <= limit else { return false }
        // 14-bit sync code 0x3FFE followed by reserved 0 bit
        guard bytes[offset] == 0xFF, (bytes[offset + 1] & 0xFE) == 0xF8 else { return false }
        let blockSizeCode = (bytes[offset + 2] >> 4) & 0x0F
        let sampleRateCode = bytes[offset + 2] & 0x0F
        let channelAssignment = (bytes[offset + 3] >> 4) & 0x0F
        let sampleSizeCode = (bytes[offset + 3] >> 1) & 0x07
        let reservedLow = bytes[offset + 3] & 0x01
        guard blockSizeCode != 0,
              sampleRateCode != 0x0F,
              channelAssignment <= 0x0A,
              sampleSizeCode != 0x03 && sampleSizeCode != 0x07,
              reservedLow == 0 else {
            return false
        }

        // Decode UTF-8 coded frame/sample number length
        var pos = offset + 4
        guard pos < limit else { return false }
        let first = bytes[pos]
        let extraBytes: Int
        if (first & 0x80) == 0 { extraBytes = 0 }
        else if (first & 0xE0) == 0xC0 { extraBytes = 1 }
        else if (first & 0xF0) == 0xE0 { extraBytes = 2 }
        else if (first & 0xF8) == 0xF0 { extraBytes = 3 }
        else if (first & 0xFC) == 0xF8 { extraBytes = 4 }
        else if (first & 0xFE) == 0xFC { extraBytes = 5 }
        else if first == 0xFE { extraBytes = 6 }
        else { return false }
        pos += 1
        guard pos + extraBytes < limit else { return false }
        for k in 0..<extraBytes {
            guard (bytes[pos + k] & 0xC0) == 0x80 else { return false }
        }
        pos += extraBytes

        if blockSizeCode == 0x06 { pos += 1 }
        else if blockSizeCode == 0x07 { pos += 2 }

        if sampleRateCode == 0x0C { pos += 1 }
        else if sampleRateCode == 0x0D || sampleRateCode == 0x0E { pos += 2 }

        guard pos < limit else { return false }
        let expectedCrc = flacCrc8(bytes: bytes, start: offset, end: pos)
        return bytes[pos] == expectedCrc
    }

    private static func flacCrc8(bytes: [UInt8], start: Int, end: Int) -> UInt8 {
        var crc: UInt8 = 0
        for idx in start..<end {
            crc ^= bytes[idx]
            for _ in 0..<8 {
                if (crc & 0x80) != 0 {
                    crc = (crc << 1) ^ 0x07
                } else {
                    crc <<= 1
                }
            }
        }
        return crc
    }

    private static func parseVorbisComments(bytes: [UInt8], start: Int, length: Int) -> [String: String] {
        let end = start + length
        var pos = start
        guard pos + 4 <= end else { return [:] }
        let vendorLen = readUInt32LE(bytes, at: pos)
        pos += 4
        guard vendorLen <= UInt32(end - pos) else { return [:] }
        pos += Int(vendorLen)

        guard pos + 4 <= end else { return [:] }
        let count = min(readUInt32LE(bytes, at: pos), 256)
        pos += 4

        var result: [String: String] = [:]
        for _ in 0..<count {
            guard pos + 4 <= end else { break }
            let len = readUInt32LE(bytes, at: pos)
            pos += 4
            guard len <= UInt32(end - pos) else { break }
            let slice = bytes[pos..<(pos + Int(len))]
            pos += Int(len)
            if let entry = String(bytes: slice, encoding: .utf8),
               let eq = entry.firstIndex(of: "=") {
                let key = entry[..<eq].lowercased()
                let value = entry[entry.index(after: eq)...].trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty && result[key] == nil {
                    result[key] = value
                }
            }
        }
        return result
    }

    private static func readUInt32LE(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }
}
