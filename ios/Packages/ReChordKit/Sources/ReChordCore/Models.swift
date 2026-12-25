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
        isMqa: Bool = false,
        mqaOriginalSampleRateHz: Int? = nil
    ) {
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
        self.year = year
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
        self.isMqa = isMqa
        self.mqaOriginalSampleRateHz = mqaOriginalSampleRateHz
    }

    /// Returns a copy of this track with updated title/artist metadata while preserving all audio, queue, and local fields.
    public func withMetadata(title: String? = nil, artist: String? = nil) -> Song {
        let resolvedTitle = title ?? self.title
        let resolvedArtist = artist ?? self.artist
        let resolvedArtists: [ArtistRef] = (self.artists.isEmpty && !resolvedArtist.isEmpty && resolvedArtist.caseInsensitiveCompare("Unknown Artist") != .orderedSame)
            ? [ArtistRef(name: resolvedArtist, browseId: self.artistId)]
            : self.artists
        return Song(
            videoId: videoId,
            title: resolvedTitle,
            artist: resolvedArtist,
            thumbnailURL: thumbnailURL,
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
            isMqa: isMqa,
            mqaOriginalSampleRateHz: mqaOriginalSampleRateHz
        )
    }

    /// True when this track is a virtual slice of a monolithic album image defined by a `.cue` sheet.
    /// Tag writers and file deleters must never mutate the shared backing image from a CUE-split track.
    public var isCueSplitTrack: Bool {
        cueStartSeconds != nil || cueEndSeconds != nil || videoId.hasPrefix("cue::")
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
        self.year = try c.decodeIfPresent(Int.self, forKey: .year)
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

/// Playback repeat modes.
public enum RepeatMode: String, Codable, Sendable, CaseIterable {
    case off
    case all
    case one

    public var next: RepeatMode {
        switch self {
        case .off: return .all
        case .all: return .one
        case .one: return .off
        }
    }
}

/// The 5 Now Playing skins supported across ReChord.
public enum NowPlayingSkin: String, Codable, Sendable, CaseIterable, Identifiable {
    case `default`
    case vinyl
    case poster
    case tapeDeck
    case speaker

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .default: return "Default"
        case .vinyl: return "Vinyl"
        case .poster: return "Poster"
        case .tapeDeck: return "Tape Deck"
        case .speaker: return "Speaker"
        }
    }

    /// True for deck-style skins built on the turntable/deck frame (Vinyl, Tape Deck, Speaker).
    public var isDeck: Bool {
        self == .vinyl || self == .tapeDeck || self == .speaker
    }

    /// True for deck skins that stay put on swipe and run an in-place track change animation.
    public var holdsStillOnSwipe: Bool {
        self == .tapeDeck || self == .speaker
    }
}

/// Speaker driver cone surface textures matching upstream ReChord v1.31.0 `SpeakerConeFinish`.
public enum SpeakerConeFinish: String, Codable, Sendable, CaseIterable, Identifiable {
    case paper
    case woven
    case aluminum

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .paper: return "Paper"
        case .woven: return "Woven"
        case .aluminum: return "Aluminum"
        }
    }
}

/// Speaker chassis & cone color modes matching upstream ReChord v1.31.0 `SpeakerColorMode`.
public enum SpeakerColorMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case graphite
    case album
    case custom

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .graphite: return "Graphite"
        case .album: return "Album"
        case .custom: return "Custom"
        }
    }
}

/// Vinyl Studio finishes (16 finishes matching ReChord Android).
public enum VinylFinish: String, Codable, Sendable, CaseIterable, Identifiable {
    case classicBlack
    case obsidianGold
    case pearlWhite
    case crimsonRuby
    case cobaltBlue
    case emeraldJade
    case amberHoney
    case smokedClear
    case frostedIce
    case roseQuartz
    case violetHaze
    case midnightSplatter
    case goldMetallic
    case silverChrome
    case copperBronze
    case artworkMatched
    case pictureDisc

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .classicBlack: return "Classic Black"
        case .obsidianGold: return "Obsidian Gold"
        case .pearlWhite: return "Pearl White"
        case .crimsonRuby: return "Crimson Ruby"
        case .cobaltBlue: return "Cobalt Blue"
        case .emeraldJade: return "Emerald Jade"
        case .amberHoney: return "Amber Honey"
        case .smokedClear: return "Smoked Clear"
        case .frostedIce: return "Frosted Ice"
        case .roseQuartz: return "Rose Quartz"
        case .violetHaze: return "Violet Haze"
        case .midnightSplatter: return "Midnight Splatter"
        case .goldMetallic: return "Gold Metallic"
        case .silverChrome: return "Silver Chrome"
        case .copperBronze: return "Copper Bronze"
        case .artworkMatched: return "Artwork Matched"
        case .pictureDisc: return "Picture Disc"
        }
    }
}

/// Tape Deck Studio metallic finishes (5 finishes matching ReChord Android).
public enum TapeDeckFinish: String, Codable, Sendable, CaseIterable, Identifiable {
    case brushedSilver
    case matteGraphite
    case champagneGold
    case midnightAnodized
    case rawTitanium

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .brushedSilver: return "Brushed Silver"
        case .matteGraphite: return "Matte Graphite"
        case .champagneGold: return "Champagne Gold"
        case .midnightAnodized: return "Midnight Anodized"
        case .rawTitanium: return "Raw Titanium"
        }
    }
}

/// Expressive synced lyrics animation styles.
public enum LyricsStyle: String, Codable, Sendable, CaseIterable, Identifiable {
    case `default`
    case motion
    case wave
    case lift
    case plain

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .default: return "Default"
        case .motion: return "Motion"
        case .wave: return "Wave"
        case .lift: return "Lift"
        case .plain: return "Plain"
        }
    }
}

/// Active iOS audio route category.
public enum AudioRouteKind: String, Codable, Sendable, Hashable {
    case speaker
    case wiredHeadphones
    case usbDAC
    case bluetooth
    case airPlay
    case hdmi
    case carAudio
    case unknown

    public var displayName: String {
        switch self {
        case .speaker: return "Built-In Speaker"
        case .wiredHeadphones: return "Wired Headphones"
        case .usbDAC: return "USB Audio DAC"
        case .bluetooth: return "Bluetooth Wireless"
        case .airPlay: return "AirPlay"
        case .hdmi: return "HDMI"
        case .carAudio: return "Car Audio"
        case .unknown: return "Audio Output"
        }
    }

    /// True when CoreAudio can switch this output's hardware sample-rate clock natively (USB UAC2, wired, HDMI).
    /// Fixed-clock routes (built-in speaker, Bluetooth, AirPlay, CarPlay) always run at their fixed clock and
    /// must never undergo audio-session deactivation cycles for native sample-rate matching.
    public var supportsNativeClockSwitching: Bool {
        switch self {
        case .usbDAC, .wiredHeadphones, .hdmi:
            return true
        case .speaker, .bluetooth, .airPlay, .carAudio, .unknown:
            return false
        }
    }
}

/// User-facing audio quality tier aligned with Android `LosslessOrStats` / `NerdStats.kt`.
public enum AudioQualityTier: String, Sendable, Equatable {
    case upgrading
    case hiResLossless
    case lossless
    case dolbyAtmos
    case highQuality
    case none
}

/// Physical device class used for user-facing built-in audio output labels (`"This iPhone"` / `"This iPad"`).
public enum DeviceFormFactor: String, Sendable, Equatable {
    case phone
    case pad
    case mac
}

/// Pure, platform-neutral formatter for audio output device labels and Audio Pipeline summaries.
public enum AudioOutputLabelFormatter {
    /// Returns the built-in device speaker label for the current form factor when no localized override is supplied.
    public static func defaultBuiltInLabel(
        for formFactor: DeviceFormFactor,
        phoneLabel: String = "This iPhone",
        padLabel: String = "This iPad",
        macLabel: String = "This Mac"
    ) -> String {
        switch formFactor {
        case .phone: return phoneLabel
        case .pad: return padLabel
        case .mac: return macLabel
        }
    }

    /// Resolves what to display for an active audio route, replacing generic iOS built-in port names
    /// (`"Speaker"`, `"Receiver"`, `"iPhone Speaker"`, etc.) with `"This iPhone"` or `"This iPad"`.
    public static func displayName(
        routeKind: AudioRouteKind,
        rawPortName: String,
        formFactor: DeviceFormFactor,
        phoneLabel: String = "This iPhone",
        padLabel: String = "This iPad",
        macLabel: String = "This Mac",
        wiredLabel: String = "Wired headphones",
        usbFallbackLabel: String = "USB Audio",
        hdmiLabel: String = "HDMI"
    ) -> String {
        let trimmed = rawPortName.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        let isGenericBuiltIn = trimmed.isEmpty
            || lower == "speaker"
            || lower == "receiver"
            || lower == "built-in speaker"
            || lower == "built-in receiver"
            || lower == "iphone speaker"
            || lower == "ipad speaker"
            || lower == "iphone"
            || lower == "ipad"
            || lower == "this phone"

        switch routeKind {
        case .speaker:
            return defaultBuiltInLabel(
                for: formFactor,
                phoneLabel: phoneLabel,
                padLabel: padLabel,
                macLabel: macLabel
            )
        case .wiredHeadphones:
            if isGenericBuiltIn || lower == "headphones" || lower == "wired headphones" || lower == "line out" {
                return wiredLabel
            }
            return trimmed
        case .usbDAC:
            return (trimmed.isEmpty || isGenericBuiltIn) ? usbFallbackLabel : trimmed
        case .hdmi:
            return (trimmed.isEmpty || isGenericBuiltIn || lower == "hdmi") ? hdmiLabel : trimmed
        case .bluetooth, .airPlay, .carAudio:
            return trimmed.isEmpty ? routeKind.displayName : trimmed
        case .unknown:
            return isGenericBuiltIn
                ? defaultBuiltInLabel(for: formFactor, phoneLabel: phoneLabel, padLabel: padLabel, macLabel: macLabel)
                : trimmed
        }
    }

    /// Concise negotiated output summary shown in the Audio Output flyout's Audio Pipeline row.
    public static func pipelineRowSummary(for format: PlaybackAudioFormat) -> String {
        var parts: [String] = []
        if let codec = format.codecName?.trimmingCharacters(in: .whitespacesAndNewlines), !codec.isEmpty {
            parts.append(codec.uppercased())
        }
        if format.isLossless, let bits = format.sourceBitDepth, bits > 0 {
            parts.append("\(bits)-bit")
        }
        if let rate = format.outputSampleRateHz ?? format.sourceSampleRateHz, rate > 0 {
            parts.append(AudioFidelity.formatRate(rate))
        }
        if parts.isEmpty {
            return format.routeKind.displayName
        }
        return parts.joined(separator: " · ")
    }
}

/// Snapshot of the currently negotiated audio pipeline format.
public struct PlaybackAudioFormat: Sendable, Equatable {
    public let codecName: String?
    public let sourceSampleRateHz: Int?
    public let outputSampleRateHz: Int?
    public let sourceBitDepth: Int?
    public let outputBitDepth: Int?
    public let bitrateKbps: Int?
    public let channelCount: Int
    public let routeKind: AudioRouteKind
    public let outputPortName: String
    public let systemOutputVolume: Float
    public let isDSD: Bool
    public let isDoPActive: Bool
    public let isDolbyAtmos: Bool

    public static let empty = PlaybackAudioFormat()

    public init(
        codecName: String? = nil,
        sourceSampleRateHz: Int? = nil,
        outputSampleRateHz: Int? = nil,
        sourceBitDepth: Int? = nil,
        outputBitDepth: Int? = nil,
        bitrateKbps: Int? = nil,
        channelCount: Int = 2,
        routeKind: AudioRouteKind = .speaker,
        outputPortName: String = "Speaker",
        systemOutputVolume: Float = 1.0,
        isDSD: Bool = false,
        isDoPActive: Bool = false,
        isDolbyAtmos: Bool = false
    ) {
        self.codecName = codecName
        self.sourceSampleRateHz = sourceSampleRateHz
        self.outputSampleRateHz = outputSampleRateHz
        self.sourceBitDepth = sourceBitDepth
        self.outputBitDepth = outputBitDepth
        self.bitrateKbps = bitrateKbps
        self.channelCount = channelCount
        self.routeKind = routeKind
        self.outputPortName = outputPortName
        self.systemOutputVolume = systemOutputVolume
        self.isDSD = isDSD
        self.isDoPActive = isDoPActive
        self.isDolbyAtmos = isDolbyAtmos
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
        let rate = sourceSampleRateHz ?? 0
        let bits = sourceBitDepth ?? 0
        return rate > 48_000 || bits > 16
    }

    /// True when the active stream is Dolby Atmos / E-AC-3 JOC.
    public var isSpatialDolbyAtmos: Bool {
        if isDolbyAtmos { return true }
        guard let codec = codecName?.lowercased() else { return false }
        return codec.contains("atmos") || codec.contains("ec-3") || codec.contains("eac3") || codec.contains("ac-4")
    }

    /// True for high-bitrate lossy streams (>= 256 kbps), matching Android `NerdStats.isHiQuality`.
    public var isHiQuality: Bool {
        guard !isLossless && !isSpatialDolbyAtmos else { return false }
        return (bitrateKbps ?? 0) >= 256
    }

    /// Resolves the badge tier displayed on all Now Playing layouts (Android `LosslessOrStats` parity).
    public func qualityTier(isUpgrading: Bool = false) -> AudioQualityTier {
        if isUpgrading { return .upgrading }
        if isLossless && isHiRes { return .hiResLossless }
        if isLossless { return .lossless }
        if isSpatialDolbyAtmos { return .dolbyAtmos }
        if isHiQuality { return .highQuality }
        return .none
    }

    /// Concise live format summary for Now Playing pill and Audio Pipeline sheet.
    public var technicalBadgeText: String? {
        guard let codec = codecName?.trimmingCharacters(in: .whitespacesAndNewlines), !codec.isEmpty else {
            return nil
        }
        var parts: [String] = [codec.uppercased()]
        if isLossless {
            if let bits = sourceBitDepth, bits > 0 {
                parts.append("\(bits)-bit")
            }
            if let rate = sourceSampleRateHz, rate > 0 {
                if rate % 1000 == 0 {
                    parts.append("\(rate / 1000) kHz")
                } else {
                    parts.append(String(format: "%.1f kHz", Double(rate) / 1000.0))
                }
            }
        } else if let kbps = bitrateKbps, kbps > 0 {
            parts.append("\(kbps) kbps")
        } else if let rate = sourceSampleRateHz, rate > 0 {
            if rate % 1000 == 0 {
                parts.append("\(rate / 1000) kHz")
            } else {
                parts.append(String(format: "%.1f kHz", Double(rate) / 1000.0))
            }
        }
        return parts.joined(separator: " · ")
    }

    /// Clean single-line technical stream summary matching Android `NerdStats.Snapshot.describe()`,
    /// omitting unknown placeholders so `"PCM · — / —"` never appears.
    public func nerdStatsSummary(fidelityScore: Int? = nil) -> String? {
        guard let codec = codecName?.trimmingCharacters(in: .whitespacesAndNewlines), !codec.isEmpty else {
            return nil
        }
        var parts: [String] = [codec.uppercased()]
        if let bits = sourceBitDepth, bits > 0 {
            parts.append("\(bits)-bit")
        }
        if let rate = sourceSampleRateHz, rate > 0 {
            parts.append(String(format: "%.1f kHz", Double(rate) / 1000.0))
        }
        if let kbps = bitrateKbps, kbps > 0 {
            parts.append("\(kbps) kbps")
        }
        parts.append(channelCount == 1 ? "Mono" : (channelCount > 2 ? "\(channelCount)ch" : "Stereo"))
        let base = parts.joined(separator: " · ")
        if let fidelityScore {
            return "\(base) → \(outputPortName) (\(fidelityScore)/100)"
        }
        return "\(base) → \(outputPortName)"
    }
}

/// App appearance theme.
public enum AppThemePreference: String, Codable, Sendable, CaseIterable, Identifiable {
    case system
    case light
    case dark
    case amoled

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        case .amoled: return "AMOLED Black"
        }
    }
}

/// ReChord operating mode matching Android `AppMode` (`ONLINE_AND_LOCAL` / `LOCAL_ONLY`).
public enum AppMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case onlineAndLocal
    case localOnly

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .onlineAndLocal: return "Online & Local"
        case .localOnly: return "Local Only"
        }
    }
}

/// Streaming audio quality ceiling (matching Android Wi-Fi / Mobile quality pickers).
public enum StreamingAudioQuality: String, Codable, Sendable, CaseIterable, Identifiable {
    case auto
    case high
    case medium
    case low

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: return "Auto"
        case .high: return "High (Lossless / 256+ kbps)"
        case .medium: return "Normal (128 kbps)"
        case .low: return "Data Saver (64 kbps)"
        }
    }

    public var shortLabel: String {
        switch self {
        case .auto: return "Auto"
        case .high: return "High"
        case .medium: return "Normal"
        case .low: return "Low"
        }
    }

    public var maxKbps: Int {
        switch self {
        case .auto, .high: return Int.max
        case .medium: return 160
        case .low: return 72
        }
    }
}

/// Offline download quality ceiling matching Android `DownloadQuality`.
public enum DownloadQuality: String, Codable, Sendable, CaseIterable, Identifiable {
    case standard
    case high
    case lossless

    public var id: String { rawValue }

    /// Best-first ordering for picker menus, matching Android `DownloadQuality.entries.reversed()`.
    public static var bestFirst: [DownloadQuality] {
        [.lossless, .high, .standard]
    }

    public var displayName: String {
        switch self {
        case .standard: return "Standard"
        case .high: return "High"
        case .lossless: return "Lossless"
        }
    }

    public var detail: String {
        switch self {
        case .standard: return "~128 kbps · fits more on the device"
        case .high: return "Best audio on offer; source quality first"
        case .lossless: return "Bit-exact if a source has it, best lossy if not"
        }
    }

    /// Rough per-track storage footprint for a four-minute song.
    public var perTrackEstimate: String {
        switch self {
        case .standard: return "~4 MB"
        case .high: return "~8 MB"
        case .lossless: return "~35 MB"
        }
    }

    /// Ceiling for lossy stream selection (`Int.max` means highest available).
    public var maxKbps: Int {
        switch self {
        case .standard: return 128
        case .high, .lossless: return Int.max
        }
    }

    /// Whether a bit-exact lossless source should be preferred over a lossy stream.
    public var keepsLossless: Bool {
        self == .lossless
    }
}

/// Download storage location policy matching Android `DownloadSaveMode`.
public enum DownloadSaveMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case documentsFiles
    case customFolder
    case appPrivate

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .documentsFiles: return "ReChord Files"
        case .customFolder: return "Custom Folder"
        case .appPrivate: return "App Private"
        }
    }

    public var detail: String {
        switch self {
        case .documentsFiles: return "Visible in the Files app under On My iPhone › ReChord"
        case .customFolder: return "Save into any folder chosen in the Files app"
        case .appPrivate: return "Kept inside ReChord only (hidden from Files)"
        }
    }
}

/// ReplayGain loudness mode matching Android `ReplayGainMode`.
public enum ReplayGainMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case off
    case track
    case album

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .off: return "Off"
        case .track: return "Track Gain"
        case .album: return "Album Gain"
        }
    }
}

/// Keep screen awake policy matching Android `KeepScreenOnMode`.
public enum KeepScreenOnMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case off
    case nowPlaying
    case always

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .off: return "Off"
        case .nowPlaying: return "In Now Playing"
        case .always: return "Always On"
        }
    }
}

/// Whether Local Music has been configured and how it scans storage (Android `LocalMusicScanMode` parity).
public enum LocalMusicScanMode: String, Codable, Sendable, CaseIterable, Identifiable, Hashable {
    case notConfigured
    case allFolders
    case specificFolders

    public var id: String { rawValue }
}

/// Local Music browser layout style matching Android `LocalMusicLayout`.
public enum LocalMusicLayout: String, Codable, Sendable, CaseIterable, Identifiable {
    case hub
    case tabs

    public var id: String { rawValue }

    public var localizationKey: String {
        switch self {
        case .hub: return "local_music_layout_hub"
        case .tabs: return "local_music_layout_tabs"
        }
    }

    public var displayName: String {
        switch self {
        case .hub: return "Menu"
        case .tabs: return "Tabs"
        }
    }
}

/// The 12 customizable Local Music categories matching Android `LocalFolderTab` / `LocalMusicHub.kt`.
public enum LocalMusicCategory: String, Codable, Sendable, CaseIterable, Identifiable, Hashable {
    case songs
    case hiRes
    case albums
    case artists
    case albumArtists
    case genres
    case years
    case folders
    case playlists
    case recentlyAdded
    case recentlyPlayed
    case mostPlayed

    public var id: String { rawValue }

    public var localizationKey: String {
        switch self {
        case .songs: return "songs"
        case .hiRes: return "local_tab_hi_res"
        case .albums: return "albums"
        case .artists: return "artists"
        case .albumArtists: return "local_album_artists"
        case .genres: return "local_tab_genres"
        case .years: return "local_tab_years"
        case .folders: return "folders"
        case .playlists: return "playlists"
        case .recentlyAdded: return "local_recently_added"
        case .recentlyPlayed: return "local_recently_played"
        case .mostPlayed: return "local_most_played"
        }
    }

    public var displayName: String {
        switch self {
        case .songs: return "Songs"
        case .hiRes: return "Hi-Res"
        case .albums: return "Albums"
        case .artists: return "Artists"
        case .albumArtists: return "Album Artists"
        case .genres: return "Genres"
        case .years: return "Years"
        case .folders: return "Folders"
        case .playlists: return "Playlists"
        case .recentlyAdded: return "Recently Added"
        case .recentlyPlayed: return "Recently Played"
        case .mostPlayed: return "Most Played"
        }
    }

    public var systemImage: String {
        switch self {
        case .songs: return "music.note"
        case .hiRes: return "hifispeaker"
        case .albums: return "square.stack"
        case .artists: return "music.mic"
        case .albumArtists: return "person.2"
        case .genres: return "guitars"
        case .years: return "calendar"
        case .folders: return "folder"
        case .playlists: return "music.note.list"
        case .recentlyAdded: return "calendar.badge.plus"
        case .recentlyPlayed: return "clock.arrow.circlepath"
        case .mostPlayed: return "chart.bar.fill"
        }
    }

    /// Whether this category displays grouped collections that support List / Grid switching.
    public var supportsGridView: Bool {
        switch self {
        case .albums, .artists, .albumArtists, .genres, .years, .folders, .playlists:
            return true
        case .songs, .hiRes, .recentlyAdded, .recentlyPlayed, .mostPlayed:
            return false
        }
    }
}

/// List vs. Grid display preference for Local Music collection tabs (Android `LocalViewMode` parity).
public enum LocalViewMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case list
    case grid

    public var id: String { rawValue }

    public var toggled: LocalViewMode {
        self == .list ? .grid : .list
    }
}

/// Article ignoring policy when sorting local titles/artists.
public enum LocalIgnoreArticlesMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case none
    case the
    case common

    public var id: String { rawValue }

    public var localizationKey: String {
        switch self {
        case .none: return "local_ignore_articles_off"
        case .the: return "local_ignore_articles_the"
        case .common: return "local_ignore_articles_all"
        }
    }

    public var displayName: String {
        switch self {
        case .none: return "Off"
        case .the: return "The"
        case .common: return "The, A, An"
        }
    }
}

/// Sleep timer selection preset matching Android `SongActionsMenu` `SleepTimerPicker`.
public enum SleepTimerPreset: Equatable, Sendable {
    case off
    case endOfTrack
    case minutes(Int)

    public static let minuteOptions: [Int] = [5, 10, 15, 30, 45, 60]
}

/// Who can see a YouTube Music playlist (Android `PlaylistPrivacy` parity).
public enum PlaylistPrivacy: String, Codable, Sendable, CaseIterable, Identifiable, Hashable {
    case `private` = "PRIVATE"
    case unlisted = "UNLISTED"
    case `public` = "PUBLIC"

    public var id: String { rawValue }

    /// Exact YouTube Music InnerTube `privacyStatus` API value.
    public var apiValue: String { rawValue }

    /// Localization key in `Localizable.xcstrings`.
    public var localizationKey: String {
        switch self {
        case .private: return "playlist_privacy_private"
        case .unlisted: return "playlist_privacy_unlisted"
        case .public: return "playlist_privacy_public"
        }
    }

    /// English fallback display label.
    public var fallbackLabel: String {
        switch self {
        case .private: return "Private"
        case .unlisted: return "Unlisted"
        case .public: return "Public"
        }
    }

    /// SF Symbol matching Android `PlaylistPrivacy.icon`.
    public var systemImage: String {
        switch self {
        case .private: return "lock"
        case .unlisted: return "link"
        case .public: return "globe"
        }
    }
}
