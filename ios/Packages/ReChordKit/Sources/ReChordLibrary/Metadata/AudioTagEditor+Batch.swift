// ReChordLibrary — Bulk album tag editing patch model & crash-safe batch runner (#152 parity).
// Applies shared Album / Artist / Album Artist / Genre / Release Date / Disc edits (and optional
// cover artwork) across all tracks in an album without clobbering mixed or untouched fields.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import ReChordCore

/// Describes how a single album-level field should be updated during a bulk tag edit.
public enum BatchTagFieldEdit: Sendable, Equatable {
    /// Leave every track's existing value untouched.
    case unchanged
    /// Overwrite every track's field with the given trimmed value.
    case set(String)
    /// Explicitly clear the field on every track.
    case clear
}

/// Complete patch produced by the bulk album tag editor.
public struct BatchAlbumTagPatch: Sendable, Equatable {
    public var album: BatchTagFieldEdit
    public var artist: BatchTagFieldEdit
    public var albumArtist: BatchTagFieldEdit
    public var genre: BatchTagFieldEdit
    public var releaseDate: BatchTagFieldEdit
    public var discNumber: BatchTagFieldEdit
    public var artworkData: Data?
    public var artworkIsPng: Bool

    public init(
        album: BatchTagFieldEdit = .unchanged,
        artist: BatchTagFieldEdit = .unchanged,
        albumArtist: BatchTagFieldEdit = .unchanged,
        genre: BatchTagFieldEdit = .unchanged,
        releaseDate: BatchTagFieldEdit = .unchanged,
        discNumber: BatchTagFieldEdit = .unchanged,
        artworkData: Data? = nil,
        artworkIsPng: Bool = false
    ) {
        self.album = album
        self.artist = artist
        self.albumArtist = albumArtist
        self.genre = genre
        self.releaseDate = releaseDate
        self.discNumber = discNumber
        self.artworkData = artworkData
        self.artworkIsPng = artworkIsPng
    }

    public var hasTagChanges: Bool {
        album != .unchanged
            || artist != .unchanged
            || albumArtist != .unchanged
            || genre != .unchanged
            || releaseDate != .unchanged
            || discNumber != .unchanged
    }

    public var hasAnyChanges: Bool {
        hasTagChanges || artworkData != nil
    }

    /// Computes initial shared vs mixed state for each editable album field across `songs`.
    public struct InitialFieldState: Sendable, Equatable {
        public let value: String
        public let isMixed: Bool

        public init(value: String, isMixed: Bool) {
            self.value = value
            self.isMixed = isMixed
        }
    }

    public struct InitialSummary: Sendable, Equatable {
        public let album: InitialFieldState
        public let artist: InitialFieldState
        public let albumArtist: InitialFieldState
        public let genre: InitialFieldState
        public let releaseDate: InitialFieldState
        public let discNumber: InitialFieldState

        public static func from(songs: [Song]) -> InitialSummary {
            func summarize(_ extractor: (Song) -> String?) -> InitialFieldState {
                let values = songs.map { extractor($0)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
                let distinct = Set(values)
                if distinct.count <= 1 {
                    return InitialFieldState(value: distinct.first ?? "", isMixed: false)
                }
                return InitialFieldState(value: "", isMixed: true)
            }
            return InitialSummary(
                album: summarize(\.albumName),
                artist: summarize { $0.artist },
                albumArtist: summarize(\.albumArtist),
                genre: summarize(\.genre),
                releaseDate: summarize(\.effectiveReleaseDate),
                discNumber: summarize { $0.discNumber.map(String.init) }
            )
        }
    }

    /// Resolves a user text edit against an initial field state:
    /// - If the field started mixed and the user left it blank, returns `.unchanged` so mixed tracks are never wiped.
    /// - If the trimmed value equals the initial uniform value, returns `.unchanged`.
    /// - If the user cleared a uniform non-empty value, returns `.clear`.
    /// - Otherwise returns `.set(trimmed)`.
    public static func resolveEdit(
        draft: String,
        initial: InitialFieldState
    ) -> BatchTagFieldEdit {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if initial.isMixed {
            return trimmed.isEmpty ? .unchanged : .set(trimmed)
        }
        if trimmed == initial.value {
            return .unchanged
        }
        return trimmed.isEmpty ? .clear : .set(trimmed)
    }

    /// Applies this patch onto an existing per-track `AudioTagPayload`, preserving Title, Track #,
    /// Lyrics, and all untouched fields.
    public func applied(to existing: AudioTagPayload) -> AudioTagPayload {
        var next = existing
        func apply(_ edit: BatchTagFieldEdit, to field: inout String) {
            switch edit {
            case .unchanged: break
            case .set(let val): field = val
            case .clear: field = ""
            }
        }
        apply(album, to: &next.album)
        apply(artist, to: &next.artist)
        apply(albumArtist, to: &next.albumArtist)
        apply(genre, to: &next.genre)
        apply(releaseDate, to: &next.year)
        apply(discNumber, to: &next.discNumber)
        return next
    }

    /// Applies this patch onto a `Song` model so app-side state updates immediately even for read-only/CUE tracks.
    public func applied(to song: Song) -> Song {
        func applyOptionalString(_ edit: BatchTagFieldEdit, current: String?) -> String?? {
            switch edit {
            case .unchanged: return nil
            case .set(let v): return .some(v)
            case .clear: return .some(nil)
            }
        }
        let nextArtist: String?
        switch artist {
        case .unchanged: nextArtist = nil
        case .set(let v): nextArtist = v
        case .clear: nextArtist = "Unknown Artist"
        }

        let nextRelease: String??
        let nextYear: Int??
        switch releaseDate {
        case .unchanged:
            nextRelease = nil
            nextYear = nil
        case .set(let v):
            let parsed = ReleaseDateParser.parseReleaseDate(v)
            nextRelease = .some(parsed)
            nextYear = .some(ReleaseDateParser.parseYear(parsed ?? v))
        case .clear:
            nextRelease = .some(nil)
            nextYear = .some(nil)
        }

        let nextDisc: Int??
        switch discNumber {
        case .unchanged:
            nextDisc = nil
        case .set(let v):
            let head = v.split(separator: "/").first.map(String.init) ?? v
            let num = Int(head.trimmingCharacters(in: .whitespacesAndNewlines))
            nextDisc = .some((num ?? 0) > 0 ? num : nil)
        case .clear:
            nextDisc = .some(nil)
        }

        return song.applyingTagUpdates(
            artist: nextArtist,
            albumName: applyOptionalString(album, current: song.albumName),
            albumArtist: applyOptionalString(albumArtist, current: song.albumArtist),
            genre: applyOptionalString(genre, current: song.genre),
            discNumber: nextDisc,
            year: nextYear,
            releaseDate: nextRelease
        )
    }
}

/// Summary counts returned after running `AudioTagEditor.applyBatchAlbumTags`.
public struct BatchAlbumTagResult: Sendable, Equatable {
    public let totalCount: Int
    public let filesWrittenCount: Int
    public let appOnlyCount: Int
    public let updatedSongs: [Song]

    public init(
        totalCount: Int,
        filesWrittenCount: Int,
        appOnlyCount: Int,
        updatedSongs: [Song]
    ) {
        self.totalCount = totalCount
        self.filesWrittenCount = filesWrittenCount
        self.appOnlyCount = appOnlyCount
        self.updatedSongs = updatedSongs
    }
}

extension AudioTagEditor {
    /// Applies a `BatchAlbumTagPatch` across `songs` sequentially off the main thread.
    /// Writable standalone local audio files are updated atomically on disk; CUE-split or
    /// read-only tracks fall back gracefully so the user's edit still reflects cleanly in app state.
    public static func applyBatchAlbumTags(
        _ patch: BatchAlbumTagPatch,
        to songs: [Song],
        folderAccess: @escaping @Sendable (URL, @Sendable () async throws -> Void) async throws -> Void = { url, work in
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            try await work()
        },
        onProgress: (@Sendable (Int, Int) async -> Void)? = nil
    ) async -> BatchAlbumTagResult {
        guard patch.hasAnyChanges, !songs.isEmpty else {
            return BatchAlbumTagResult(
                totalCount: songs.count,
                filesWrittenCount: 0,
                appOnlyCount: 0,
                updatedSongs: songs
            )
        }

        var filesWritten = 0
        var appOnly = 0
        var updated: [Song] = []
        updated.reserveCapacity(songs.count)
        let total = songs.count

        for (index, song) in songs.enumerated() {
            if canEditTags(for: song), let fileURL = song.localURL {
                do {
                    try await folderAccess(fileURL) {
                        var payloadToWrite: AudioTagPayload?
                        if patch.hasTagChanges {
                            let existing = (try? await readTags(from: fileURL)) ?? AudioTagPayload(
                                title: song.title,
                                artist: song.artist,
                                album: song.albumName ?? "",
                                year: song.effectiveReleaseDate ?? "",
                                trackNumber: song.trackNumber.map(String.init) ?? "",
                                albumArtist: song.albumArtist ?? "",
                                genre: song.genre ?? "",
                                discNumber: song.discNumber.map(String.init) ?? ""
                            )
                            var updatedPayload = patch.applied(to: existing)
                            // Batch album edits never modify lyrics; leaving lyrics empty instructs
                            // writeTagsAndArtwork to preserve existing RECHORD_LYRICS / USLT frames verbatim.
                            updatedPayload.lyrics = ""
                            payloadToWrite = updatedPayload
                        }
                        try await writeTagsAndArtwork(
                            payloadToWrite,
                            artworkData: patch.artworkData,
                            artworkIsPng: patch.artworkIsPng,
                            to: fileURL,
                            for: song
                        )
                    }
                    if patch.artworkData != nil {
                        await ArtworkCache.shared.invalidate(forAudioURL: fileURL)
                    }
                    filesWritten += 1
                } catch {
                    appOnly += 1
                }
            } else {
                appOnly += 1
            }

            updated.append(patch.applied(to: song))
            await onProgress?(index + 1, total)
        }

        return BatchAlbumTagResult(
            totalCount: total,
            filesWrittenCount: filesWritten,
            appOnlyCount: appOnly,
            updatedSongs: updated
        )
    }
}
