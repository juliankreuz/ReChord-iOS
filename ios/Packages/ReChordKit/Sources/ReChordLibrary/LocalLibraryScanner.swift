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
        var playlistFiles: [URL] = []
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
            let foundPlaylists = fileURLs.filter { Self.playlistExtensions.contains($0.pathExtension.lowercased()) }
            playlistFiles.append(contentsOf: foundPlaylists)
            rootEntries.append((folder, fileURLs, cueFiles, audioFiles))
        }

        let totalWork = rootEntries.reduce(0) { $0 + $1.cueFiles.count + $1.audioFiles.count }
        var processed = 0
        onProgress?(0, totalWork)

        for entry in rootEntries {
            let scoped = entry.folder.startAccessingSecurityScopedResource()
            defer {
                if scoped { entry.folder.stopAccessingSecurityScopedResource() }
            }

            // 1. Parse .cue sheets first so split tracks replace monolithic disc images cleanly.
            for cueURL in entry.cueFiles {
                if Task.isCancelled { return .empty }
                let stdCuePath = Self.canonicalPath(for: cueURL)
                if seenCuePaths.insert(stdCuePath).inserted,
                   let text = (try? String(contentsOf: cueURL, encoding: .utf8))
                    ?? (try? String(contentsOf: cueURL, encoding: .isoLatin1)) {
                    let sheet = CueSheetParser.parse(text)
                    let dir = cueURL.deletingLastPathComponent()
                    for trackEntry in sheet.tracks {
                        let targetAudio = dir.appendingPathComponent(trackEntry.fileName)
                        guard FileManager.default.fileExists(atPath: targetAudio.path),
                              SupportedAudioFiles.isPlayableAudio(targetAudio) else { continue }
                        let canonicalAudio = Self.canonicalPath(for: targetAudio)
                        cueClaimedAudioPaths.insert(canonicalAudio)
                        let baseMeta = await readAudioMetadata(url: targetAudio)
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
                        discoveredSongs.append(Song(
                            videoId: "cue::\(canonicalAudio)#\(trackEntry.trackNumber)",
                            title: trackEntry.title,
                            artist: trackEntry.performer ?? sheet.albumPerformer ?? baseMeta.artist,
                            durationSeconds: duration,
                            albumName: sheet.albumTitle ?? baseMeta.albumName,
                            albumArtist: sheet.albumPerformer ?? baseMeta.albumArtist,
                            genre: baseMeta.genre,
                            trackNumber: trackEntry.trackNumber,
                            discNumber: baseMeta.discNumber,
                            year: sheet.year ?? baseMeta.year,
                            localURL: targetAudio,
                            sourceKind: .local,
                            codecName: baseMeta.codecName,
                            sampleRateHz: baseMeta.sampleRateHz,
                            bitDepth: baseMeta.bitDepth,
                            channelCount: baseMeta.channelCount,
                            cueStartSeconds: trackEntry.startSeconds,
                            cueEndSeconds: trackEntry.endSeconds,
                            dateAdded: baseMeta.dateAdded
                        ))
                    }
                }
                processed += 1
                if processed % 10 == 0 || processed == totalWork {
                    onProgress?(processed, totalWork)
                }
            }

            // 2. Scan standalone audio files (skipping images already expanded by a .cue sheet or already seen).
            for audioURL in entry.audioFiles {
                if Task.isCancelled { return .empty }
                let stdPath = Self.canonicalPath(for: audioURL)
                if !cueClaimedAudioPaths.contains(stdPath), seenAudioPaths.insert(stdPath).inserted {
                    let song = await readAudioMetadata(url: audioURL)
                    let meetsDuration = minDurationSeconds <= 0
                        || song.durationSeconds == nil
                        || (song.durationSeconds ?? 0) >= Double(minDurationSeconds)
                    if meetsDuration {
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

        // Build lookup maps for resolving .m3u / .m3u8 / .pls playlist entries
        var songByPath: [String: Song] = [:]
        var songByFilename: [String: Song] = [:]
        for song in sortedSongs {
            if let localURL = song.localURL {
                let stdPath = Self.canonicalPath(for: localURL)
                if songByPath[stdPath] == nil {
                    songByPath[stdPath] = song
                }
                let filenameKey = localURL.lastPathComponent.lowercased()
                if songByFilename[filenameKey] == nil {
                    songByFilename[filenameKey] = song
                }
            }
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
                guard let content = (try? String(contentsOf: plURL, encoding: .utf8))
                    ?? (try? String(contentsOf: plURL, encoding: .isoLatin1)) else {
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
                    let resolvedURL: URL
                    if normalizedLoc.hasPrefix("file://"), let fileURL = URL(string: normalizedLoc) {
                        resolvedURL = fileURL
                    } else if normalizedLoc.hasPrefix("/") {
                        resolvedURL = URL(fileURLWithPath: normalizedLoc)
                    } else {
                        resolvedURL = baseDir.appendingPathComponent(normalizedLoc)
                    }
                    let matched = songByPath[Self.canonicalPath(for: resolvedURL)]
                        ?? songByFilename[resolvedURL.lastPathComponent.lowercased()]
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

                    if albumArtist == nil,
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
            dateAdded: dateAdded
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

/// Observable store owning the app's Local Hi-Res Library & Security-Scoped Folder Bookmarks.
@MainActor
@Observable
public final class LocalLibraryStore {
    public private(set) var snapshot: LocalLibrarySnapshot = .empty
    public private(set) var isScanning: Bool = false
    public private(set) var scanProcessedCount: Int = 0
    public private(set) var scanTotalCount: Int = 0
    public private(set) var scanMode: LocalMusicScanMode = .notConfigured
    public private(set) var bookmarkedFolders: [BookmarkedFolder] = []
    public private(set) var excludedFolders: [BookmarkedFolder] = []
    public private(set) var expiredFolderIds: Set<String> = []
    public var minDurationSeconds: Int = 0

    private let scanner = LocalLibraryScanner()
    private let defaults: UserDefaults
    private var scanTask: Task<Void, Never>?
    private var scanGeneration: Int = 0

    private static let bookmarksKey = "rechord.library.folderBookmarks"
    private static let excludedKey = "rechord.library.excludedFolders"
    private static let scanModeKey = "rechord.library.scanMode"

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

    public nonisolated static func resolveBookmarkOffMain(
        _ folder: BookmarkedFolder,
        builtInDocumentsURL: URL? = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
    ) -> URL? {
        if folder.isBuiltInDocuments || folder.id == BookmarkedFolder.builtInDocumentsID {
            return builtInDocumentsURL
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
        return resolved
    }

    public func resolveFolderURL(_ folder: BookmarkedFolder) -> URL? {
        Self.resolveBookmarkOffMain(folder, builtInDocumentsURL: Self.builtInDocumentsURL)
    }

    public func isFolderExpired(_ folder: BookmarkedFolder) -> Bool {
        if folder.isBuiltInDocuments || folder.id == BookmarkedFolder.builtInDocumentsID {
            return false
        }
        if expiredFolderIds.contains(folder.id) {
            return true
        }
        return resolveFolderURL(folder) == nil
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
        guard let folder = BookmarkedFolder.from(url: url, includeSubfolders: includeSubfolders) else {
            return
        }
        let newPath = LocalLibraryScanner.canonicalPath(for: url)
        let alreadyExists = bookmarkedFolders.contains { existing in
            if let existingURL = resolveFolderURL(existing) {
                return LocalLibraryScanner.canonicalPath(for: existingURL) == newPath
            }
            return existing.displayName == folder.displayName
        }
        if !alreadyExists {
            bookmarkedFolders.append(folder)
        }
        if scanMode == .notConfigured {
            scanMode = .specificFolders
        }
        persistState()
        refresh()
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

    /// Safely clears the in-app local library index and resets scan configuration without touching user audio files.
    public func clearIndex() {
        cancelScan()
        snapshot = .empty
        scanMode = .notConfigured
        bookmarkedFolders = []
        excludedFolders = []
        expiredFolderIds = []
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

            if activeMode == .specificFolders {
                for folder in foldersSnapshot {
                    if Task.isCancelled { return }
                    if let resolved = LocalLibraryStore.resolveBookmarkOffMain(folder, builtInDocumentsURL: docsURL) {
                        targets.append(LocalScanTarget(url: resolved, includeSubfolders: folder.includeSubfolders))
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
                    if let resolved = LocalLibraryStore.resolveBookmarkOffMain(folder, builtInDocumentsURL: docsURL) {
                        targets.append(LocalScanTarget(url: resolved, includeSubfolders: folder.includeSubfolders))
                    } else {
                        newlyExpired.insert(folder.id)
                    }
                }
                for folder in excludedSnapshot {
                    if Task.isCancelled { return }
                    if let resolved = LocalLibraryStore.resolveBookmarkOffMain(folder, builtInDocumentsURL: docsURL) {
                        excluded.append(LocalExcludedTarget(url: resolved, includeSubfolders: folder.includeSubfolders))
                    } else {
                        newlyExpired.insert(folder.id)
                    }
                }
            }

            let expiredToReport = newlyExpired
            await MainActor.run { [weak self] in
                guard let self, self.scanGeneration == activeGeneration else { return }
                self.expiredFolderIds = expiredToReport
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
                self.snapshot = result
                self.isScanning = false
                self.scanProcessedCount = 0
                self.scanTotalCount = 0
            }
        }
    }

    private func persistState() {
        defaults.set(scanMode.rawValue, forKey: Self.scanModeKey)
        if let data = try? JSONEncoder().encode(bookmarkedFolders) {
            defaults.set(data, forKey: Self.bookmarksKey)
        }
        if let data = try? JSONEncoder().encode(excludedFolders) {
            defaults.set(data, forKey: Self.excludedKey)
        }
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
}

public enum TolerantFlacMetadataParser: Sendable {
    private static let maxHeaderScanBytes = 256 * 1024
    private static let maxVorbisBlockBytes = 2 * 1024 * 1024
    private static let flacMagic: [UInt8] = [0x66, 0x4C, 0x61, 0x43] // "fLaC"

    public static func parse(fileURL: URL) -> FlacParsedMetadata? {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return nil }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: maxHeaderScanBytes), !header.isEmpty else {
            return nil
        }
        return parse(data: header)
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
            firstAudioFrameOffset: audioFrameOffset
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
