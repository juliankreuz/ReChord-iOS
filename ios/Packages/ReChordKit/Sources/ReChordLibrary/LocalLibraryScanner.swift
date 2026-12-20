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
}

public struct LocalLibrarySnapshot: Sendable, Equatable {
    public let songs: [Song]
    public let albums: [LocalAlbumGroup]
    public let hiResCount: Int
    public let losslessCount: Int
    public let scannedFolderCount: Int

    public static let empty = LocalLibrarySnapshot(
        songs: [],
        albums: [],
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

/// Background actor responsible for scanning local audio files, parsing `.cue` sheets,
/// and reading audio metadata without ever touching the main thread.
public actor LocalLibraryScanner {
    public init() {}

    public func scan(folderURLs: [URL]) async -> LocalLibrarySnapshot {
        var discoveredSongs: [Song] = []
        var cueClaimedAudioPaths: Set<String> = []

        for folder in folderURLs {
            let scoped = folder.startAccessingSecurityScopedResource()
            defer {
                if scoped { folder.stopAccessingSecurityScopedResource() }
            }

            let fileURLs = enumerateFiles(in: folder)
            let cueFiles = fileURLs.filter { $0.pathExtension.lowercased() == "cue" }
            let audioFiles = fileURLs.filter { SupportedAudioFiles.isPlayableAudio($0) }

            // 1. Parse .cue sheets first so split tracks replace monolithic disc images cleanly.
            for cueURL in cueFiles {
                if Task.isCancelled { return .empty }
                if let text = (try? String(contentsOf: cueURL, encoding: .utf8))
                    ?? (try? String(contentsOf: cueURL, encoding: .isoLatin1)) {
                    let sheet = CueSheetParser.parse(text)
                    let dir = cueURL.deletingLastPathComponent()
                    for entry in sheet.tracks {
                        let targetAudio = dir.appendingPathComponent(entry.fileName)
                        guard FileManager.default.fileExists(atPath: targetAudio.path),
                              SupportedAudioFiles.isPlayableAudio(targetAudio) else { continue }
                        cueClaimedAudioPaths.insert(targetAudio.standardizedFileURL.path)
                        let baseMeta = await readAudioMetadata(url: targetAudio)
                        let duration: Double? = {
                            if let end = entry.endSeconds {
                                return max(0, end - entry.startSeconds)
                            }
                            if let total = baseMeta.durationSeconds {
                                return max(0, total - entry.startSeconds)
                            }
                            return nil
                        }()
                        discoveredSongs.append(Song(
                            videoId: "cue::\(targetAudio.standardizedFileURL.path)#\(entry.trackNumber)",
                            title: entry.title,
                            artist: entry.performer ?? sheet.albumPerformer ?? baseMeta.artist,
                            durationSeconds: duration,
                            albumName: sheet.albumTitle ?? baseMeta.albumName,
                            trackNumber: entry.trackNumber,
                            year: sheet.year ?? baseMeta.year,
                            localURL: targetAudio,
                            sourceKind: .local,
                            codecName: baseMeta.codecName,
                            sampleRateHz: baseMeta.sampleRateHz,
                            bitDepth: baseMeta.bitDepth,
                            channelCount: baseMeta.channelCount,
                            cueStartSeconds: entry.startSeconds,
                            cueEndSeconds: entry.endSeconds,
                            dateAdded: baseMeta.dateAdded
                        ))
                    }
                }
            }

            // 2. Scan standalone audio files (skipping images already expanded by a .cue sheet).
            for audioURL in audioFiles {
                if Task.isCancelled { return .empty }
                if cueClaimedAudioPaths.contains(audioURL.standardizedFileURL.path) { continue }
                let song = await readAudioMetadata(url: audioURL)
                discoveredSongs.append(song)
            }
        }

        // Pre-sort once off main thread so SwiftUI lists never sort inside `body`.
        let sortedSongs = discoveredSongs.sorted { lhs, rhs in
            lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }

        let grouped = Dictionary(grouping: sortedSongs) { song in
            "\(song.artist)::\(song.albumName ?? "Unknown Album")"
        }
        let albums: [LocalAlbumGroup] = grouped.values.compactMap { tracks in
            guard let first = tracks.first else { return nil }
            let ordered = tracks.sorted {
                ($0.trackNumber ?? Int.max, $0.title) < ($1.trackNumber ?? Int.max, $1.title)
            }
            return LocalAlbumGroup(
                title: first.albumName ?? "Unknown Album",
                artist: first.artist,
                songs: ordered,
                isHiRes: ordered.contains(where: \.isHiRes),
                isLossless: ordered.contains(where: \.isLossless)
            )
        }.sorted { lhs, rhs in
            lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }

        let hiResCount = sortedSongs.filter(\.isHiRes).count
        let losslessCount = sortedSongs.filter(\.isLossless).count

        return LocalLibrarySnapshot(
            songs: sortedSongs,
            albums: albums,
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
                if let value = try? await item.load(.stringValue), !value.isEmpty {
                    switch key {
                    case .commonKeyTitle: title = value
                    case .commonKeyArtist: artist = value
                    case .commonKeyAlbumName: albumName = value
                    default: break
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
            localURL: url,
            sourceKind: .local,
            codecName: codecName,
            sampleRateHz: sampleRateHz,
            bitDepth: bitDepth,
            channelCount: channelCount,
            dateAdded: dateAdded
        )
    }
}

/// Observable store owning the app's Local Hi-Res Library & Security-Scoped Folder Bookmarks.
@MainActor
@Observable
public final class LocalLibraryStore {
    public private(set) var snapshot: LocalLibrarySnapshot = .empty
    public private(set) var isScanning: Bool = false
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
        snapshot = .empty
        bookmarkedFolders = []
        persistBookmarks()
    }

    public func refresh() {
        scanTask?.cancel()
        isScanning = true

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
        scanTask = Task { [weak self] in
            let result = await scannerRef.scan(folderURLs: roots)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self?.snapshot = result
                self?.isScanning = false
            }
        }
    }

    private func persistBookmarks() {
        if let data = try? JSONEncoder().encode(bookmarkedFolders) {
            defaults.set(data, forKey: Self.bookmarksKey)
        }
    }
}
