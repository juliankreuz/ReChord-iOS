// ReChordLibrary — Local lyrics resolution & persistence (.lrc sidecar, .txt plain sidecar,
// and lossless container embedding for FLAC/MP3).
// 1:1 parity with Android LocalLyricsSaver.kt.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import ReChordCore

/// Resolved lyrics payload ready for saving as `.lrc`, `.txt`, or embedding into container metadata.
public struct PreparedLocalLyrics: Sendable, Equatable {
    public let syncedLrc: String?
    public let enhancedLrc: String?
    public let plainText: String
    public let sourceLabel: String
    /// Original on-disk `.lrc` text when loaded locally, preserving headers & word timings on re-save.
    public let rawSyncedSidecar: String?

    public init(
        syncedLrc: String?,
        enhancedLrc: String?,
        plainText: String,
        sourceLabel: String,
        rawSyncedSidecar: String? = nil
    ) {
        self.syncedLrc = syncedLrc
        self.enhancedLrc = enhancedLrc
        self.plainText = plainText
        self.sourceLabel = sourceLabel
        self.rawSyncedSidecar = rawSyncedSidecar
    }

    public var isSynced: Bool {
        guard let syncedLrc else { return false }
        return !syncedLrc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var sidecarLrcText: String? {
        rawSyncedSidecar ?? syncedLrc
    }

    public var embedText: String {
        syncedLrc ?? plainText
    }
}

public enum LocalLyricsSaveFormat: String, CaseIterable, Identifiable, Sendable {
    case syncedLrc
    case plainTxt
    case embedInFile

    public var id: String { rawValue }
}

public enum LocalLyricsSaveOutcome: Sendable, Equatable {
    case savedSidecar(URL)
    case embeddedInFile(URL)
    case needsDocumentExport(suggestedFilename: String, content: String)
}

public enum LocalLyricsSaver {
    public static let maxSidecarBytes = 8 * 1024 * 1024

    /// True if the song supports in-file metadata embedding (standalone FLAC/MP3, never split `.cue`).
    public static func canEmbed(for song: Song) -> Bool {
        AudioTagEditor.canEmbedLyrics(for: song)
    }

    /// Formats parsed `LyricLine`s into a `PreparedLocalLyrics` payload.
    public static func prepare(
        from lines: [LyricLine],
        sourceLabel: String,
        rawLocalText: String? = nil
    ) -> PreparedLocalLyrics? {
        guard lines.contains(where: { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            return nil
        }
        let plain = LyricsSerializer.formatPlainText(lines)
        guard !plain.isEmpty else { return nil }
        let synced = LyricsSerializer.formatSyncedLrc(lines)
        let enhancedRaw = LyricsSerializer.toEnhancedLrc(lines)
        let enhanced: String? = {
            guard synced != nil,
                  !enhancedRaw.isEmpty,
                  enhancedRaw.count <= AudioTagEditor.maxEmbeddedLyricsChars else {
                return nil
            }
            return enhancedRaw
        }()
        let rawSidecar: String? = {
            guard synced != nil, let raw = rawLocalText?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
                return nil
            }
            return String(raw.prefix(AudioTagEditor.maxEmbeddedLyricsChars))
        }()
        return PreparedLocalLyrics(
            syncedLrc: synced,
            enhancedLrc: enhanced,
            plainText: plain,
            sourceLabel: sourceLabel,
            rawSyncedSidecar: rawSidecar
        )
    }

    /// Reads an existing sibling `.lrc` sidecar (or `lyrics.lrc` for `.m3u8` offline packages), bounded to `maxSidecarBytes`.
    /// Returns `nil` for virtual `.cue` slices or missing/empty files.
    public static func readSyncedSidecar(for song: Song) -> String? {
        guard !LyricsSerializer.isCueVirtualSlice(song), !song.isCueSplitTrack, let localURL = song.localURL else {
            return nil
        }
        let parent = localURL.deletingLastPathComponent()
        let candidate: URL
        if localURL.pathExtension.lowercased() == "m3u8" {
            candidate = parent.appendingPathComponent("lyrics.lrc")
        } else {
            let base = localURL.deletingPathExtension().lastPathComponent
            guard !base.isEmpty else { return nil }
            candidate = parent.appendingPathComponent("\(base).lrc")
        }
        return readBoundedTextFile(at: candidate, maxBytes: maxSidecarBytes)
    }

    /// Reads an existing sibling `.txt` plain-lyrics sidecar, bounded to `LyricsSerializer.maxLyricsChars * 4` bytes.
    public static func readPlainTxtSidecar(for song: Song) -> String? {
        guard !LyricsSerializer.isCueVirtualSlice(song),
              !song.isCueSplitTrack,
              let localURL = song.localURL,
              localURL.pathExtension.lowercased() != "m3u8" else {
            return nil
        }
        let parent = localURL.deletingLastPathComponent()
        let base = localURL.deletingPathExtension().lastPathComponent
        guard !base.isEmpty else { return nil }
        let candidate = parent.appendingPathComponent("\(base).txt")
        return readBoundedTextFile(at: candidate, maxBytes: LyricsSerializer.maxLyricsChars * 4)
    }

    /// Resolves local-only lyrics from disk in priority order, falling through unparseable/empty candidates:
    /// 1. Sibling `.lrc` (or `lyrics.lrc` for `.m3u8`) — preserves raw `.lrc` sidecar text
    /// 2. Embedded container tags (`RECHORD_LYRICS` / `LYRICS` / `USLT` / `©lyr`)
    /// 3. Sibling `.txt` sidecar
    public static func prepareLocal(for song: Song) async -> PreparedLocalLyrics? {
        guard !LyricsSerializer.isCueVirtualSlice(song), !song.isCueSplitTrack, let localURL = song.localURL else {
            return nil
        }
        if let sidecar = readSyncedSidecar(for: song) {
            let parsed = LyricsParser.parseAuto(sidecar)
            if let prepared = prepare(from: parsed, sourceLabel: "Local", rawLocalText: sidecar) {
                return prepared
            }
        }
        if let embedded = await AudioTagEditor.readEmbeddedLyrics(from: localURL) {
            let parsed = LyricsParser.parseAuto(embedded)
            // Do not pass raw embedded bytes as rawSyncedSidecar (may be TTML XML or QRC).
            if let prepared = prepare(from: parsed, sourceLabel: "Local", rawLocalText: nil) {
                return prepared
            }
        }
        if let txt = readPlainTxtSidecar(for: song) {
            let parsed = LyricsParser.parsePlain(txt)
            if let prepared = prepare(from: parsed, sourceLabel: "Local", rawLocalText: nil) {
                return prepared
            }
        }
        return nil
    }

    /// Computes the exact on-disk sibling filename for direct sidecar writes, matching `readSyncedSidecar`
    /// and `LyricsService.loadLocalSidecar` (including `lyrics.lrc` for `.m3u8` offline packages and
    /// preserving APFS-valid stem characters like `?` or trailing dots).
    public static func directSidecarFilename(for song: Song, extension ext: String) -> String {
        let cleanExt = ext.trimmingCharacters(in: CharacterSet(charactersIn: ".").union(.whitespacesAndNewlines)).lowercased()
        if !LyricsSerializer.isCueVirtualSlice(song), !song.isCueSplitTrack, let localURL = song.localURL {
            if localURL.pathExtension.lowercased() == "m3u8" && cleanExt == "lrc" {
                return "lyrics.lrc"
            }
            let rawStem = localURL.deletingPathExtension().lastPathComponent
            if !rawStem.isEmpty && !rawStem.contains("/") && rawStem != "." && rawStem != ".." {
                return cleanExt.isEmpty ? rawStem : "\(rawStem).\(cleanExt)"
            }
        }
        return LyricsSerializer.sidecarFilename(for: song, extension: cleanExt)
    }

    /// Attempts a crash-safe sibling write next to `song.localURL` (backing up any differing existing sidecar to `.bak`).
    /// Returns the written `URL` on success, or `nil` when the parent directory is missing or read-only
    /// (caller should fall back to SwiftUI `.fileExporter` with `LyricsSerializer.sidecarFilename(for:extension:)`).
    public static func writeSidecarDirect(
        for song: Song,
        extension ext: String,
        content: String
    ) -> URL? {
        guard let localURL = song.localURL else { return nil }
        let parent = localURL.deletingLastPathComponent()
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: parent.path, isDirectory: &isDir),
              isDir.boolValue,
              fm.isWritableFile(atPath: parent.path) else {
            return nil
        }
        let filename = directSidecarFilename(for: song, extension: ext)
        let target = parent.appendingPathComponent(filename)
        let bytes = Data(content.utf8)
        let tempURL = parent.appendingPathComponent(".\(filename).rechord.\(UUID().uuidString).tmp")
        var cleanedUp = false
        defer {
            if !cleanedUp {
                try? fm.removeItem(at: tempURL)
            }
        }

        do {
            if fm.fileExists(atPath: target.path),
               let existing = try? Data(contentsOf: target),
               existing != bytes {
                var backup = parent.appendingPathComponent("\(filename).bak")
                var suffix = 1
                while fm.fileExists(atPath: backup.path) {
                    backup = parent.appendingPathComponent("\(filename).bak\(suffix)")
                    suffix += 1
                }
                try fm.copyItem(at: target, to: backup)
            }

            try bytes.write(to: tempURL, options: .atomic)
            if fm.fileExists(atPath: target.path) {
                _ = try fm.replaceItemAt(target, withItemAt: tempURL)
            } else {
                try fm.moveItem(at: tempURL, to: target)
            }
            cleanedUp = true
            return target
        } catch {
            return nil
        }
    }

    /// Saves `prepared` lyrics in the requested format (`.lrc`, `.txt`, or embedded container tag).
    public static func save(
        _ prepared: PreparedLocalLyrics,
        format: LocalLyricsSaveFormat,
        for song: Song
    ) async throws -> LocalLyricsSaveOutcome {
        switch format {
        case .syncedLrc:
            guard let content = prepared.sidecarLrcText, !content.isEmpty else {
                throw AudioTagEditorError.malformedContainer("Synced lyrics are not available for this track.")
            }
            if let written = writeSidecarDirect(for: song, extension: "lrc", content: content) {
                return .savedSidecar(written)
            }
            return .needsDocumentExport(
                suggestedFilename: LyricsSerializer.sidecarFilename(for: song, extension: "lrc"),
                content: content
            )

        case .plainTxt:
            guard !prepared.plainText.isEmpty else {
                throw AudioTagEditorError.malformedContainer("Plain lyrics are empty.")
            }
            if let written = writeSidecarDirect(for: song, extension: "txt", content: prepared.plainText) {
                return .savedSidecar(written)
            }
            return .needsDocumentExport(
                suggestedFilename: LyricsSerializer.sidecarFilename(for: song, extension: "txt"),
                content: prepared.plainText
            )

        case .embedInFile:
            if song.isCueSplitTrack || LyricsSerializer.isCueVirtualSlice(song) {
                throw AudioTagEditorError.cueSplitTrackUnsupported
            }
            guard let url = song.localURL else {
                throw AudioTagEditorError.ioFailed("Track does not have a local file URL.")
            }
            try await AudioTagEditor.writeLyrics(
                plainOrSynced: prepared.embedText,
                enhancedLrc: prepared.enhancedLrc,
                to: url,
                for: song
            )
            return .embeddedInFile(url)
        }
    }

    private static func readBoundedTextFile(at url: URL, maxBytes: Int) -> String? {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else {
            return nil
        }
        guard let attrs = try? fm.attributesOfItem(atPath: url.path),
              let size = (attrs[.size] as? NSNumber)?.intValue,
              size > 0, size <= maxBytes else {
            return nil
        }
        guard let data = try? Data(contentsOf: url) else { return nil }
        let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed?.isEmpty == false) ? trimmed : nil
    }
}
