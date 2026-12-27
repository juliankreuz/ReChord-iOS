// ReChordCore — Core domain models shared across audio, library, network, and UI layers.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation

/// Tier of an item in the playback queue, matching ReChord's 4-tier queue model.
public enum QueueTier: String, Codable, Sendable, Hashable, CaseIterable {
    /// Explicitly queued by the listener to play next ("Play Next").
    case userQueue
    /// Part of the active Album, Playlist, Folder, or Artist context.
    case context
    /// Explicitly appended to the end of the current context ("Add to Queue"), before AutoPlay.
    case appendQueue
    /// Dynamically generated radio recommendations appended when context and manual queues end.
    case autoplay

    public var isManualQueue: Bool {
        self == .userQueue || self == .appendQueue
    }

    /// Songs queued on purpose (`userQueue` / `appendQueue`) are always shared with the party.
    /// Personal album/playlist context tails (`context`) stay out of the party queue.
    /// Host-supplied `autoplay` suggestions are shared while party AutoPlay is enabled.
    public func isSharedInParty(partyAutoplayEnabled: Bool = false) -> Bool {
        switch self {
        case .userQueue, .appendQueue: return true
        case .autoplay: return partyAutoplayEnabled
        case .context: return false
        }
    }
}

/// Identity of one occurrence in a live queue, independent of timeline index.
public struct QueueEntryIdentity: Codable, Sendable, Hashable {
    public let mediaId: String
    public let queueEntryId: String?
    public let occurrence: Int

    public init(mediaId: String, queueEntryId: String?, occurrence: Int) {
        self.mediaId = mediaId
        self.queueEntryId = queueEntryId
        self.occurrence = occurrence
    }
}

/// One credited artist on a track.
public struct ArtistRef: Codable, Sendable, Hashable, Identifiable {
    public var id: String { browseId ?? name }
    public let name: String
    public let browseId: String?

    public init(name: String, browseId: String? = nil) {
        self.name = name
        self.browseId = browseId
    }
}

/// Where a track originates from.
public enum TrackSourceKind: String, Codable, Sendable, Hashable {
    case local
    case youtube
    case jiosaavn
    case qobuz
    case addon
    case smb
    case webdav
    case jellyfin
    case download
}

/// A playable track across Local Hi-Res, Downloads, SMB/WebDAV, and Online sources.
public struct Song: Codable, Sendable, Hashable, Identifiable {
    public var id: String { queueEntryId ?? videoId }

    public let videoId: String
    public let title: String
    public let artist: String
    public let thumbnailURL: URL?
    public let durationSeconds: Double?
    public let artistId: String?
    public let artists: [ArtistRef]
    public let albumId: String?
    public let albumName: String?
    public let albumArtist: String?
    public let genre: String?
    public let trackNumber: Int?
    public let discNumber: Int?
    public let year: Int?
    /// Canonical ISO release date (`"YYYY-MM-DD"`, `"YYYY-MM"`, or `"YYYY"`) when available.
    public let releaseDate: String?
    public let isVideo: Bool
    public let isVideoOrigin: Bool
    public let isExplicit: Bool
    public let setVideoId: String?
    public var queueTier: QueueTier
    public var queueEntryId: String?
    public let radioName: String?

    // Local / Offline fields
    public let localURL: URL?
    public let sourceKind: TrackSourceKind
    public let codecName: String?
    public let sampleRateHz: Int?
    public let bitDepth: Int?
    public let channelCount: Int?
    public let bitrateKbps: Int?
    public let replayGainTrackDb: Float?
    public let replayGainAlbumDb: Float?
    public let cueStartSeconds: Double?
    public let cueEndSeconds: Double?
    public let dateAdded: Date?
    public let dateModified: Date?
    public let fileSizeBytes: Int64?
    public let isMqa: Bool
    public let mqaOriginalSampleRateHz: Int?

    public init(
        videoId: String,
        title: String,
        artist: String,
        thumbnailURL: URL? = nil,
        durationSeconds: Double? = nil,
        artistId: String? = nil,
        artists: [ArtistRef] = [],
        albumId: String? = nil,
        albumName: String? = nil,
        albumArtist: String? = nil,
        genre: String? = nil,
        trackNumber: Int? = nil,
        discNumber: Int? = nil,
        year: Int? = nil,
        releaseDate: String? = nil,
        isVideo: Bool = false,
        isVideoOrigin: Bool? = nil,
        isExplicit: Bool = false,
        setVideoId: String? = nil,
        queueTier: QueueTier = .context,
        queueEntryId: String? = nil,
        radioName: String? = nil,
        localURL: URL? = nil,
        sourceKind: TrackSourceKind = .local,
        codecName: String? = nil,
        sampleRateHz: Int? = nil,
        bitDepth: Int? = nil,
        channelCount: Int? = nil,
        bitrateKbps: Int? = nil,
        replayGainTrackDb: Float? = nil,
        replayGainAlbumDb: Float? = nil,
        cueStartSeconds: Double? = nil,
        cueEndSeconds: Double? = nil,
        dateAdded: Date? = nil,
        dateModified: Date? = nil,
        fileSizeBytes: Int64? = nil,
        isMqa: Bool = false,
        mqaOriginalSampleRateHz: Int? = nil
    ) {
        let normalizedDate = ReleaseDateParser.parseReleaseDate(releaseDate)
        let resolvedYear = (year.flatMap { $0 > 0 ? $0 : nil }) ?? ReleaseDateParser.parseYear(normalizedDate)
        self.videoId = videoId
        self.title = title
        self.artist = artist
        self.thumbnailURL = thumbnailURL
        self.durationSeconds = durationSeconds
        self.artistId = artistId
        self.artists = artists
        self.albumId = albumId
        self.albumName = albumName
        self.albumArtist = albumArtist
        self.genre = genre
        self.trackNumber = trackNumber
        self.discNumber = discNumber
        self.year = resolvedYear
        self.releaseDate = normalizedDate
        self.isVideo = isVideo
        self.isVideoOrigin = isVideoOrigin ?? isVideo
        self.isExplicit = isExplicit
        self.setVideoId = setVideoId
        self.queueTier = queueTier
        self.queueEntryId = queueEntryId
        self.radioName = radioName
        self.localURL = localURL
        self.sourceKind = sourceKind
        self.codecName = codecName
        self.sampleRateHz = sampleRateHz
        self.bitDepth = bitDepth
        self.channelCount = channelCount
        self.bitrateKbps = bitrateKbps
        self.replayGainTrackDb = replayGainTrackDb
        self.replayGainAlbumDb = replayGainAlbumDb
        self.cueStartSeconds = cueStartSeconds
        self.cueEndSeconds = cueEndSeconds
        self.dateAdded = dateAdded
        self.dateModified = dateModified
        self.fileSizeBytes = fileSizeBytes
        self.isMqa = isMqa
        self.mqaOriginalSampleRateHz = mqaOriginalSampleRateHz
    }

    /// Comparable integer release-date key (`YYYYMMDD`, `YYYYMM00`, or `YYYY0000`) for chronological sorting.
    public var normalizedReleaseDateKey: Int? {
        ReleaseDateParser.normalizedKey(releaseDate: releaseDate, year: year)
    }

    /// Best human-readable release date (`"YYYY-MM-DD"`, `"YYYY-MM"`, or `"YYYY"`).
    public var effectiveReleaseDate: String? {
        if let parsed = ReleaseDateParser.parseReleaseDate(releaseDate) {
            return parsed
        }
        if let year, (1000...2999).contains(year) {
            return String(format: "%04d", year)
        }
        return nil
    }

    /// Returns a copy of this track with updated title/artist/artwork metadata while preserving all audio, queue, and local fields.
    public func withMetadata(
        title: String? = nil,
        artist: String? = nil,
        thumbnailURL: URL? = nil
    ) -> Song {
        let resolvedTitle = title ?? self.title
        let resolvedArtist = artist ?? self.artist
        let resolvedThumbnailURL = thumbnailURL ?? self.thumbnailURL
        let resolvedArtists: [ArtistRef] = (self.artists.isEmpty && !resolvedArtist.isEmpty && resolvedArtist.caseInsensitiveCompare("Unknown Artist") != .orderedSame)
            ? [ArtistRef(name: resolvedArtist, browseId: self.artistId)]
            : self.artists
        return Song(
            videoId: videoId,
            title: resolvedTitle,
            artist: resolvedArtist,
            thumbnailURL: resolvedThumbnailURL,
            durationSeconds: durationSeconds,
            artistId: artistId,
            artists: resolvedArtists,
            albumId: albumId,
            albumName: albumName,
            albumArtist: albumArtist,
            genre: genre,
            trackNumber: trackNumber,
            discNumber: discNumber,
            year: year,
            releaseDate: releaseDate,
            isVideo: isVideo,
            isVideoOrigin: isVideoOrigin,
            isExplicit: isExplicit,
            setVideoId: setVideoId,
            queueTier: queueTier,
            queueEntryId: queueEntryId,
            radioName: radioName,
            localURL: localURL,
            sourceKind: sourceKind,
            codecName: codecName,
            sampleRateHz: sampleRateHz,
            bitDepth: bitDepth,
            channelCount: channelCount,
            bitrateKbps: bitrateKbps,
            replayGainTrackDb: replayGainTrackDb,
            replayGainAlbumDb: replayGainAlbumDb,
            cueStartSeconds: cueStartSeconds,
            cueEndSeconds: cueEndSeconds,
            dateAdded: dateAdded,
            dateModified: dateModified,
            fileSizeBytes: fileSizeBytes,
            isMqa: isMqa,
            mqaOriginalSampleRateHz: mqaOriginalSampleRateHz
        )
    }

    /// Returns a copy of this track with updated editable local tags while preserving queue, audio, and file identity.
    public func applyingTagUpdates(
        title: String? = nil,
        artist: String? = nil,
        albumName: String?? = nil,
        albumArtist: String?? = nil,
        genre: String?? = nil,
        trackNumber: Int?? = nil,
        discNumber: Int?? = nil,
        year: Int?? = nil,
        releaseDate: String?? = nil
    ) -> Song {
        let nextTitle = title ?? self.title
        let nextArtist = artist ?? self.artist
        let nextAlbum = albumName ?? self.albumName
        let nextAlbumArtist = albumArtist ?? self.albumArtist
        let nextGenre = genre ?? self.genre
        let nextTrack = trackNumber ?? self.trackNumber
        let nextDisc = discNumber ?? self.discNumber
        let nextReleaseDate: String?
        let nextYear: Int?
        if let explicitReleaseDate = releaseDate {
            nextReleaseDate = explicitReleaseDate
            if let explicitYear = year {
                nextYear = explicitYear ?? ReleaseDateParser.parseYear(explicitReleaseDate)
            } else {
                nextYear = ReleaseDateParser.parseYear(explicitReleaseDate)
            }
        } else if let explicitYear = year {
            nextYear = explicitYear
            if explicitYear != ReleaseDateParser.parseYear(self.releaseDate) {
                nextReleaseDate = nil
            } else {
                nextReleaseDate = self.releaseDate
            }
        } else {
            nextReleaseDate = self.releaseDate
            nextYear = self.year
        }
        return Song(
            videoId: videoId,
            title: nextTitle,
            artist: nextArtist,
            thumbnailURL: thumbnailURL,
            durationSeconds: durationSeconds,
            artistId: artistId,
            artists: artists,
            albumId: albumId,
            albumName: nextAlbum,
            albumArtist: nextAlbumArtist,
            genre: nextGenre,
            trackNumber: nextTrack,
            discNumber: nextDisc,
            year: nextYear,
            releaseDate: nextReleaseDate,
            isVideo: isVideo,
            isVideoOrigin: isVideoOrigin,
            isExplicit: isExplicit,
            setVideoId: setVideoId,
            queueTier: queueTier,
            queueEntryId: queueEntryId,
            radioName: radioName,
            localURL: localURL,
            sourceKind: sourceKind,
            codecName: codecName,
            sampleRateHz: sampleRateHz,
            bitDepth: bitDepth,
            channelCount: channelCount,
            bitrateKbps: bitrateKbps,
            replayGainTrackDb: replayGainTrackDb,
            replayGainAlbumDb: replayGainAlbumDb,
            cueStartSeconds: cueStartSeconds,
            cueEndSeconds: cueEndSeconds,
            dateAdded: dateAdded,
            dateModified: dateModified,
            fileSizeBytes: fileSizeBytes,
            isMqa: isMqa,
            mqaOriginalSampleRateHz: mqaOriginalSampleRateHz
        )
    }

    /// Returns a copy of this track tagged as a video (`isVideo = true`, `isVideoOrigin = true`)
    /// while preserving all metadata, queue, and local audio fields.
    public func markedAsVideo() -> Song {
        Song(
            videoId: videoId,
            title: title,
            artist: artist,
            thumbnailURL: thumbnailURL,
            durationSeconds: durationSeconds,
            artistId: artistId,
            artists: artists,
            albumId: albumId,
            albumName: albumName,
            albumArtist: albumArtist,
            genre: genre,
            trackNumber: trackNumber,
            discNumber: discNumber,
            year: year,
            releaseDate: releaseDate,
            isVideo: true,
            isVideoOrigin: true,
            isExplicit: isExplicit,
            setVideoId: setVideoId,
            queueTier: queueTier,
            queueEntryId: queueEntryId,
            radioName: radioName,
            localURL: localURL,
            sourceKind: sourceKind,
            codecName: codecName,
            sampleRateHz: sampleRateHz,
            bitDepth: bitDepth,
            channelCount: channelCount,
            bitrateKbps: bitrateKbps,
            replayGainTrackDb: replayGainTrackDb,
            replayGainAlbumDb: replayGainAlbumDb,
            cueStartSeconds: cueStartSeconds,
            cueEndSeconds: cueEndSeconds,
            dateAdded: dateAdded,
            dateModified: dateModified,
            fileSizeBytes: fileSizeBytes,
            isMqa: isMqa,
            mqaOriginalSampleRateHz: mqaOriginalSampleRateHz
        )
    }

    /// True when this track is a virtual slice of a monolithic album image defined by a `.cue` sheet.
    /// Tag writers and file deleters must never mutate the shared backing image from a CUE-split track.
    public var isCueSplitTrack: Bool {
        cueStartSeconds != nil || cueEndSeconds != nil || videoId.hasPrefix("cue::")
    }

    /// Best remote artwork URL for this track: upgrades public HTTP URLs to HTTPS,
    /// and falls back to YouTube's standard `hqdefault.jpg` cover for YouTube tracks missing an inline thumbnail.
    public var effectiveThumbnailURL: URL? {
        if let thumbnailURL {
            return CleartextGuard.upgradingPublicHTTPToHTTPS(thumbnailURL)
        }
        guard isYouTubeTrack else { return nil }
        let trimmed = videoId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (8...16).contains(trimmed.count),
              trimmed.unicodeScalars.allSatisfy({ scalar in
                  (scalar.value >= 0x30 && scalar.value <= 0x39)
                      || (scalar.value >= 0x41 && scalar.value <= 0x5A)
                      || (scalar.value >= 0x61 && scalar.value <= 0x7A)
                      || scalar == "-" || scalar == "_"
              }) else {
            return nil
        }
        return URL(string: "https://i.ytimg.com/vi/\(trimmed)/hqdefault.jpg")
    }

    /// True when this track originates from YouTube (not local, SMB, WebDAV, Jellyfin, JioSaavn, or addon).
    public var isYouTubeTrack: Bool {
        guard sourceKind == .youtube else { return false }
        let id = videoId.trimmingCharacters(in: .whitespacesAndNewlines)
        if id.isEmpty || id.contains("/") { return false }
        let nonYouTubePrefixes = [
            "local:", "file://", "smb:", "webdav:", "jellyfin:",
            "source:", "spotify:", "jiosaavn:", "qobuz:", "addon:", "cue::"
        ]
        return !nonYouTubePrefixes.contains { id.hasPrefix($0) }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let videoId = try c.decode(String.self, forKey: .videoId)
        let title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        let artist = try c.decodeIfPresent(String.self, forKey: .artist) ?? ""
        let isVideo = try c.decodeIfPresent(Bool.self, forKey: .isVideo) ?? false
        let rawDuration = try c.decodeIfPresent(Double.self, forKey: .durationSeconds)
        let rawRgTrack = try c.decodeIfPresent(Float.self, forKey: .replayGainTrackDb)
        let rawRgAlbum = try c.decodeIfPresent(Float.self, forKey: .replayGainAlbumDb)
        let rawCueStart = try c.decodeIfPresent(Double.self, forKey: .cueStartSeconds)
        let rawCueEnd = try c.decodeIfPresent(Double.self, forKey: .cueEndSeconds)
        let decodedReleaseDate = ReleaseDateParser.parseReleaseDate(
            try? c.decodeIfPresent(String.self, forKey: .releaseDate)
        )
        let decodedYear = try c.decodeIfPresent(Int.self, forKey: .year)

        self.videoId = videoId
        self.title = title
        self.artist = artist
        self.thumbnailURL = try c.decodeIfPresent(URL.self, forKey: .thumbnailURL)
        self.durationSeconds = rawDuration.flatMap { ($0.isFinite && $0 >= 0) ? $0 : nil }
        self.artistId = try c.decodeIfPresent(String.self, forKey: .artistId)
        self.artists = (try? c.decodeIfPresent([ArtistRef].self, forKey: .artists)) ?? []
        self.albumId = try c.decodeIfPresent(String.self, forKey: .albumId)
        self.albumName = try c.decodeIfPresent(String.self, forKey: .albumName)
        self.albumArtist = try c.decodeIfPresent(String.self, forKey: .albumArtist)
        self.genre = try c.decodeIfPresent(String.self, forKey: .genre)
        self.trackNumber = try c.decodeIfPresent(Int.self, forKey: .trackNumber)
        self.discNumber = try c.decodeIfPresent(Int.self, forKey: .discNumber)
        self.year = (decodedYear.flatMap { $0 > 0 ? $0 : nil }) ?? ReleaseDateParser.parseYear(decodedReleaseDate)
        self.releaseDate = decodedReleaseDate
        self.isVideo = isVideo
        self.isVideoOrigin = (try? c.decodeIfPresent(Bool.self, forKey: .isVideoOrigin)) ?? isVideo
        self.isExplicit = (try? c.decodeIfPresent(Bool.self, forKey: .isExplicit)) ?? false
        self.setVideoId = try c.decodeIfPresent(String.self, forKey: .setVideoId)
        self.queueTier = (try? c.decodeIfPresent(QueueTier.self, forKey: .queueTier)) ?? .context
        self.queueEntryId = try c.decodeIfPresent(String.self, forKey: .queueEntryId)
        self.radioName = try c.decodeIfPresent(String.self, forKey: .radioName)
        self.localURL = try c.decodeIfPresent(URL.self, forKey: .localURL)
        self.sourceKind = (try? c.decodeIfPresent(TrackSourceKind.self, forKey: .sourceKind))
            ?? (self.localURL != nil ? .local : .youtube)
        self.codecName = try c.decodeIfPresent(String.self, forKey: .codecName)
        self.sampleRateHz = try c.decodeIfPresent(Int.self, forKey: .sampleRateHz)
        self.bitDepth = try c.decodeIfPresent(Int.self, forKey: .bitDepth)
        self.channelCount = try c.decodeIfPresent(Int.self, forKey: .channelCount)
        self.bitrateKbps = try c.decodeIfPresent(Int.self, forKey: .bitrateKbps)
        self.replayGainTrackDb = rawRgTrack.flatMap { $0.isFinite ? $0 : nil }
        self.replayGainAlbumDb = rawRgAlbum.flatMap { $0.isFinite ? $0 : nil }
        self.cueStartSeconds = rawCueStart.flatMap { ($0.isFinite && $0 >= 0) ? $0 : nil }
        self.cueEndSeconds = rawCueEnd.flatMap { ($0.isFinite && $0 >= 0) ? $0 : nil }
        self.dateAdded = try c.decodeIfPresent(Date.self, forKey: .dateAdded)
        self.dateModified = try? c.decodeIfPresent(Date.self, forKey: .dateModified)
        self.fileSizeBytes = try? c.decodeIfPresent(Int64.self, forKey: .fileSizeBytes)
        self.isMqa = (try? c.decodeIfPresent(Bool.self, forKey: .isMqa)) ?? false
        self.mqaOriginalSampleRateHz = try? c.decodeIfPresent(Int.self, forKey: .mqaOriginalSampleRateHz)
    }

    public var isLossless: Bool {
        guard let codec = codecName?.lowercased() else { return false }
        if codec.contains("adpcm") { return false }
        return ["flac", "alac", "wav", "aiff", "pcm", "dsd", "dsf", "dff", "ape", "wavpack"].contains {
            codec.contains($0)
        }
    }

    public var isHiRes: Bool {
        guard isLossless else { return false }
        let rate = sampleRateHz ?? 0
        let bits = bitDepth ?? 0
        return rate > 48_000 || bits > 16
    }

    public var formattedDuration: String {
        guard let durationSeconds, durationSeconds.isFinite, durationSeconds >= 0 else {
            return "--:--"
        }
        let total = ReChordSafeMath.safeRoundedInt(durationSeconds, min: 0, max: 359_999)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%d:%02d", minutes, seconds)
    }

    public var technicalBadgeText: String? {
        guard let codec = codecName, !codec.isEmpty else { return nil }
        var parts = [isMqa ? "MQA \(codec.uppercased())" : codec.uppercased()]
        if let bitDepth, bitDepth > 0 {
            parts.append("\(bitDepth)-bit")
        }
        let effectiveRate = (isMqa ? mqaOriginalSampleRateHz : nil) ?? sampleRateHz
        if let effectiveRate, effectiveRate > 0 {
            let khz = Double(effectiveRate) / 1000.0
            if effectiveRate % 1000 == 0 {
                parts.append("\(effectiveRate / 1000) kHz")
            } else {
                parts.append(String(format: "%.1f kHz", khz))
            }
        }
        return parts.joined(separator: " · ")
    }
}
