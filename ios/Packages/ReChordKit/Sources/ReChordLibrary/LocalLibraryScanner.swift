// ReChordLibrary — Background-actor local hi-res library scanner + security-scoped folder bookmarks.
// Zero main-thread disk I/O; pre-computes sorted/grouped library projections off main thread.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import AVFAudio
import AVFoundation
import Foundation
import Observation
import ReChordCore

public struct BookmarkedFolder: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let displayName: String
    public let bookmarkData: Data

    public init(id: String = UUID().uuidString, displayName: String, bookmarkData: Data) {
        self.id = id
        self.displayName = displayName
        self.bookmarkData = bookmarkData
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

    public func scan(
        folderURLs: [URL],
        onProgress: (@Sendable (Int, Int) -> Void)? = nil
    ) async -> LocalLibrarySnapshot {
        var discoveredSongs: [Song] = []
        var cueClaimedAudioPaths: Set<String> = []
        var playlistFiles: [URL] = []
        var rootEntries: [(folder: URL, files: [URL], cueFiles: [URL], audioFiles: [URL])] = []

        for folder in folderURLs {
            let scoped = folder.startAccessingSecurityScopedResource()
            defer {
                if scoped { folder.stopAccessingSecurityScopedResource() }
            }
            let fileURLs = enumerateFiles(in: folder)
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
                if let text = (try? String(contentsOf: cueURL, encoding: .utf8))
                    ?? (try? String(contentsOf: cueURL, encoding: .isoLatin1)) {
                    let sheet = CueSheetParser.parse(text)
                    let dir = cueURL.deletingLastPathComponent()
                    for trackEntry in sheet.tracks {
                        let targetAudio = dir.appendingPathComponent(trackEntry.fileName)
                        guard FileManager.default.fileExists(atPath: targetAudio.path),
                              SupportedAudioFiles.isPlayableAudio(targetAudio) else { continue }
                        cueClaimedAudioPaths.insert(targetAudio.standardizedFileURL.path)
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
                        discoveredSongs.append(Song(
                            videoId: "cue::\(targetAudio.standardizedFileURL.path)#\(trackEntry.trackNumber)",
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

            // 2. Scan standalone audio files (skipping images already expanded by a .cue sheet).
            for audioURL in entry.audioFiles {
                if Task.isCancelled { return .empty }
                if !cueClaimedAudioPaths.contains(audioURL.standardizedFileURL.path) {
                    let song = await readAudioMetadata(url: audioURL)
                    discoveredSongs.append(song)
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
                let stdPath = localURL.standardizedFileURL.path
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
                let stdPath = plURL.standardizedFileURL.path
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
                        resolvedURL = fileURL.standardizedFileURL
                    } else if normalizedLoc.hasPrefix("/") {
                        resolvedURL = URL(fileURLWithPath: normalizedLoc).standardizedFileURL
                    } else {
                        resolvedURL = baseDir.appendingPathComponent(normalizedLoc).standardizedFileURL
                    }
                    let matched = songByPath[resolvedURL.path]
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
            song.localURL?.deletingLastPathComponent().standardizedFileURL.path ?? ""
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
            scannedFolderCount: folderURLs.count
        )
    }

    private func enumerateFiles(in root: URL) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .creationDateKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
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
        let codecName = url.pathExtension.uppercased()

        if let audioFile = try? AVAudioFile(forReading: url) {
            let sr = audioFile.processingFormat.sampleRate
            if sr > 0 {
                sampleRateHz = Int(sr.rounded())
                durationSeconds = Double(audioFile.length) / sr
            }
            channelCount = Int(audioFile.processingFormat.channelCount)
            if let depth = audioFile.fileFormat.settings[AVLinearPCMBitDepthKey] as? Int, depth > 0 {
                bitDepth = depth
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
    public private(set) var bookmarkedFolders: [BookmarkedFolder] = []

    private let scanner = LocalLibraryScanner()
    private let defaults: UserDefaults
    private var scanTask: Task<Void, Never>?

    private static let bookmarksKey = "rechord.library.folderBookmarks"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.bookmarksKey),
           let decoded = try? JSONDecoder().decode([BookmarkedFolder].self, from: data) {
            self.bookmarkedFolders = decoded
        }
    }

    public func addFolder(url: URL) {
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
            return
        }
        let folder = BookmarkedFolder(displayName: url.lastPathComponent, bookmarkData: data)
        if !bookmarkedFolders.contains(where: { $0.displayName == folder.displayName }) {
            bookmarkedFolders.append(folder)
            persistBookmarks()
        }
        refresh()
    }

    public func removeFolder(_ folder: BookmarkedFolder) {
        bookmarkedFolders.removeAll { $0.id == folder.id }
        persistBookmarks()
        refresh()
    }

    /// Safely clears the in-app local library index and saved folder bookmarks without touching user audio files.
    public func clearIndex() {
        scanTask?.cancel()
        scanTask = nil
        isScanning = false
        scanProcessedCount = 0
        scanTotalCount = 0
        snapshot = .empty
        bookmarkedFolders = []
        persistBookmarks()
    }

    public func refresh() {
        scanTask?.cancel()
        isScanning = true
        scanProcessedCount = 0
        scanTotalCount = 0

        var roots: [URL] = []
        if let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
            roots.append(docs)
        }
        for folder in bookmarkedFolders {
            var isStale = false
            #if os(iOS)
            let resolveOptions: URL.BookmarkResolutionOptions = []
            #else
            let resolveOptions: URL.BookmarkResolutionOptions = [.withSecurityScope]
            #endif
            if let resolved = try? URL(
                resolvingBookmarkData: folder.bookmarkData,
                options: resolveOptions,
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) {
                roots.append(resolved)
            }
        }

        let scannerRef = scanner
        let progressHandler: @Sendable (Int, Int) -> Void = { [weak self] processed, total in
            let store = self
            Task { @MainActor in
                store?.scanProcessedCount = processed
                store?.scanTotalCount = total
            }
        }
        scanTask = Task { [weak self] in
            let result = await scannerRef.scan(folderURLs: roots, onProgress: progressHandler)
            guard !Task.isCancelled else { return }
            self?.snapshot = result
            self?.isScanning = false
            self?.scanProcessedCount = 0
            self?.scanTotalCount = 0
        }
    }

    private func persistBookmarks() {
        if let data = try? JSONEncoder().encode(bookmarkedFolders) {
            defaults.set(data, forKey: Self.bookmarksKey)
        }
    }
}
