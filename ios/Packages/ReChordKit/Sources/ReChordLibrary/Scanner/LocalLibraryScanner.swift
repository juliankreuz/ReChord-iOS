import AVFAudio
import AVFoundation
import Foundation
import Observation
import ReChordCore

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
                            releaseDate: sheet.year.map { String(format: "%04d", $0) } ?? baseMeta.releaseDate,
                            localURL: candidate,
                            sourceKind: .local,
                            codecName: baseMeta.codecName,
                            sampleRateHz: baseMeta.sampleRateHz,
                            bitDepth: baseMeta.bitDepth,
                            channelCount: baseMeta.channelCount,
                            cueStartSeconds: trackEntry.startSeconds,
                            cueEndSeconds: trackEntry.endSeconds,
                            dateAdded: baseMeta.dateAdded,
                            dateModified: baseMeta.dateModified,
                            fileSizeBytes: baseMeta.fileSizeBytes,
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
            includingPropertiesForKeys: [
                .isRegularFileKey,
                .creationDateKey,
                .contentModificationDateKey,
                .fileSizeKey,
            ],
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
        var releaseDate: String? = nil
        var id3PrimaryDate: String? = nil
        var id3FallbackDate: String? = nil
        var id3TdatRaw: String? = nil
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
                        if let parsedDate = ReleaseDateParser.parseReleaseDate(trimmed) {
                            releaseDate = ReleaseDateParser.preferMoreSpecific(releaseDate, parsedDate)
                            if year == nil { year = ReleaseDateParser.parseYear(parsedDate) }
                        } else if year == nil {
                            year = Self.parseYear(from: trimmed)
                        }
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
                    } else if identifierRaw.hasSuffix("/tdat") || keyRaw == "tdat" {
                        if let val = try? await item.load(.stringValue) {
                            let trimmed = val.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !trimmed.isEmpty { id3TdatRaw = trimmed }
                        }
                    } else if identifierRaw.contains("year") || identifierRaw.contains("releasedate") || identifierRaw.contains("creationdate")
                                || identifierRaw.hasSuffix("/tyer") || identifierRaw.hasSuffix("/tdrc") || identifierRaw.hasSuffix("/tdrl")
                                || identifierRaw.hasSuffix("/tdor") || identifierRaw.hasSuffix("/tory") || identifierRaw.hasSuffix("/©day")
                                || keyRaw == "tyer" || keyRaw == "tdrc" || keyRaw == "tdrl" || keyRaw == "tdor"
                                || keyRaw == "tory" || keyRaw == "date" || keyRaw == "originaldate" || keyRaw == "year" || keyRaw == "©day" {
                        let isFallbackTag = identifierRaw.hasSuffix("/tdrl") || identifierRaw.hasSuffix("/tdor")
                            || identifierRaw.hasSuffix("/tory") || identifierRaw.hasSuffix("/originaldate")
                            || keyRaw == "tdrl" || keyRaw == "tdor" || keyRaw == "tory" || keyRaw == "originaldate"
                        if let val = try? await item.load(.stringValue) {
                            let parsedDate = ReleaseDateParser.parseReleaseDate(val)
                            if isFallbackTag {
                                id3FallbackDate = ReleaseDateParser.preferMoreSpecific(id3FallbackDate, parsedDate)
                            } else {
                                id3PrimaryDate = ReleaseDateParser.preferMoreSpecific(id3PrimaryDate, parsedDate)
                                releaseDate = ReleaseDateParser.preferMoreSpecific(releaseDate, parsedDate)
                                if year == nil, let parsedYear = ReleaseDateParser.parseYear(parsedDate ?? val) {
                                    year = parsedYear
                                }
                            }
                        } else if let num = try? await item.load(.numberValue), (1000...2999).contains(num.intValue) {
                            if isFallbackTag {
                                id3FallbackDate = ReleaseDateParser.preferMoreSpecific(
                                    id3FallbackDate,
                                    String(format: "%04d", num.intValue)
                                )
                            } else if year == nil {
                                year = num.intValue
                            }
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
        let extLower = url.pathExtension.lowercased()

        // Fallback for FLAC files with leading padding/ID3v2 tags or missing AVAsset Vorbis metadata.
        if extLower == "flac",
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
            releaseDate = ReleaseDateParser.preferMoreSpecific(releaseDate, flacMeta.releaseDate)
            if year == nil { year = flacMeta.year }
            if trackNumber == nil { trackNumber = flacMeta.trackNumber }
            if discNumber == nil { discNumber = flacMeta.discNumber }
            if flacMeta.isMqa {
                isMqa = true
                mqaOriginalSampleRateHz = flacMeta.mqaOriginalSampleRateHz
            }
        } else if extLower == "webm",
                  let mkvMeta = AudioTagEditor.readMatroskaTags(from: url) {
            if title == fallbackTitle, !mkvMeta.title.isEmpty { title = mkvMeta.title }
            if artist == "Unknown Artist", !mkvMeta.artist.isEmpty { artist = mkvMeta.artist }
            if albumName == nil, !mkvMeta.album.isEmpty { albumName = mkvMeta.album }
            if albumArtist == nil, !mkvMeta.albumArtist.isEmpty { albumArtist = mkvMeta.albumArtist }
            if genre == nil, !mkvMeta.genre.isEmpty { genre = mkvMeta.genre }
            if let mkvDate = ReleaseDateParser.parseReleaseDate(mkvMeta.year) {
                releaseDate = ReleaseDateParser.preferMoreSpecific(releaseDate, mkvDate)
                if year == nil { year = ReleaseDateParser.parseYear(mkvDate) }
            } else if year == nil, let parsedYear = Self.parseYear(from: mkvMeta.year) {
                year = parsedYear
            }
            if trackNumber == nil, let parsedTrack = Self.parseLeadingPositiveInt(from: mkvMeta.trackNumber) {
                trackNumber = parsedTrack
            }
            if discNumber == nil, let parsedDisc = Self.parseLeadingPositiveInt(from: mkvMeta.discNumber) {
                discNumber = parsedDisc
            }
        } else if (extLower == "ogg" || extLower == "oga" || extLower == "opus"),
                  let oggMeta = AudioTagEditor.readOggTags(from: url) {
            if title == fallbackTitle, !oggMeta.title.isEmpty { title = oggMeta.title }
            if artist == "Unknown Artist", !oggMeta.artist.isEmpty { artist = oggMeta.artist }
            if albumName == nil, !oggMeta.album.isEmpty { albumName = oggMeta.album }
            if albumArtist == nil, !oggMeta.albumArtist.isEmpty { albumArtist = oggMeta.albumArtist }
            if genre == nil, !oggMeta.genre.isEmpty { genre = oggMeta.genre }
            if let oggDate = ReleaseDateParser.parseReleaseDate(oggMeta.year) {
                releaseDate = ReleaseDateParser.preferMoreSpecific(releaseDate, oggDate)
                if year == nil { year = ReleaseDateParser.parseYear(oggDate) }
            } else if year == nil, let parsedYear = Self.parseYear(from: oggMeta.year) {
                year = parsedYear
            }
            if trackNumber == nil, let parsedTrack = Self.parseLeadingPositiveInt(from: oggMeta.trackNumber) {
                trackNumber = parsedTrack
            }
            if discNumber == nil, let parsedDisc = Self.parseLeadingPositiveInt(from: oggMeta.discNumber) {
                discNumber = parsedDisc
            }
        }

        let hasPrimaryReleaseInfo = id3PrimaryDate != nil || releaseDate != nil || year != nil
        if let resolvedId3 = ReleaseDateParser.resolveID3ReleaseDate(
            year: year,
            primary: id3PrimaryDate ?? releaseDate,
            fallback: hasPrimaryReleaseInfo ? nil : id3FallbackDate,
            tdat: id3TdatRaw
        ) {
            releaseDate = ReleaseDateParser.preferMoreSpecific(releaseDate, resolvedId3)
            if year == nil {
                year = ReleaseDateParser.parseYear(releaseDate)
            }
        }

        if artist == "Unknown Artist", let aa = albumArtist, !aa.isEmpty {
            artist = aa
        }

        let resValues = try? url.resourceValues(forKeys: [
            .creationDateKey,
            .contentModificationDateKey,
            .fileSizeKey,
        ])
        let dateAdded = resValues?.creationDate
        let dateModified = resValues?.contentModificationDate ?? dateAdded
        let fileSizeBytes = resValues?.fileSize.map(Int64.init)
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
            releaseDate: releaseDate,
            localURL: url,
            sourceKind: .local,
            codecName: codecName,
            sampleRateHz: sampleRateHz,
            bitDepth: bitDepth,
            channelCount: channelCount,
            dateAdded: dateAdded,
            dateModified: dateModified,
            fileSizeBytes: fileSizeBytes,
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
