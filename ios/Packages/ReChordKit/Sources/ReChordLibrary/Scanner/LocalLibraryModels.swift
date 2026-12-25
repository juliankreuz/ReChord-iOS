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
