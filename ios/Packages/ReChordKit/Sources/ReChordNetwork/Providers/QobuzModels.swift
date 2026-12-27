// ReChordNetwork — First-party Qobuz Hi-Res client, bundle extractor, Keychain-backed store (v1.32.1-v1.32.3 parity).
// Zero secrets hardcoded: dynamically extracts play.qobuz.com web-player app credentials or uses optional user override.
// Stores user_auth_token and app credentials strictly in KeychainStore (never UserDefaults or backups).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import CryptoKit
import Foundation
import Observation
import ReChordCore

// MARK: - Errors

public enum QobuzError: LocalizedError, Sendable, Equatable {
    case notSignedIn
    case invalidAuthToken
    case authExpired(String)
    case geoBlocked(String)
    case invalidSignature(String)
    case bundleExtractionFailed(String)
    case networkError(String)

    public var errorDescription: String? {
        switch self {
        case .notSignedIn:
            return "Not signed in to Qobuz"
        case .invalidAuthToken:
            return "Invalid Qobuz auth token"
        case .authExpired(let message):
            return message
        case .geoBlocked(let message):
            return message
        case .invalidSignature(let message):
            return message
        case .bundleExtractionFailed(let message):
            return message
        case .networkError(let message):
            return message
        }
    }
}

// MARK: - Quality Tier & Models

public enum QobuzQualityTier: Int, Codable, Sendable, CaseIterable, Identifiable {
    case mp3_320 = 5
    case cdFlac = 6
    case hiRes96 = 7
    case hiRes192 = 27

    public var id: Int { rawValue }
    public var formatId: Int { rawValue }

    public var optionValue: String {
        switch self {
        case .hiRes192: return "hires_192"
        case .hiRes96: return "hires_96"
        case .cdFlac: return "cd_flac"
        case .mp3_320: return "mp3_320"
        }
    }

    public var label: String {
        switch self {
        case .hiRes192: return "Hi-Res (24-bit / 192 kHz)"
        case .hiRes96: return "Hi-Res (24-bit / 96 kHz)"
        case .cdFlac: return "CD Lossless (16-bit / 44.1 kHz)"
        case .mp3_320: return "MP3 320 kbps"
        }
    }

    public var shortBadge: String {
        switch self {
        case .hiRes192: return "24/192"
        case .hiRes96: return "24/96"
        case .cdFlac: return "16/44.1"
        case .mp3_320: return "320k"
        }
    }

    public var isLossless: Bool {
        self != .mp3_320
    }

    public static func fromOptionValue(_ value: String?) -> QobuzQualityTier {
        switch value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "hires_192", "27": return .hiRes192
        case "hires_96", "7": return .hiRes96
        case "cd_flac", "6": return .cdFlac
        case "mp3_320", "5": return .mp3_320
        default: return .hiRes192
        }
    }

    /// Descending format ladder (`27 -> 7 -> 6 -> 5`) so preview-only higher tiers step down cleanly.
    public static func fallbackLadder(startingAt tier: QobuzQualityTier) -> [QobuzQualityTier] {
        switch tier {
        case .hiRes192: return [.hiRes192, .hiRes96, .cdFlac, .mp3_320]
        case .hiRes96: return [.hiRes96, .cdFlac, .mp3_320]
        case .cdFlac: return [.cdFlac, .mp3_320]
        case .mp3_320: return [.mp3_320]
        }
    }
}

public struct QobuzAppCredentials: Sendable, Equatable {
    public let appId: String
    public let appSecret: String

    public init(appId: String, appSecret: String) {
        self.appId = appId
        self.appSecret = appSecret
    }
}

public struct QobuzUser: Codable, Sendable, Equatable {
    public struct CredentialParameters: Codable, Sendable, Equatable {
        public let losslessStreaming: Bool?
        public let hiresStreaming: Bool?
        public let hiresPurchasesStreaming: Bool?
        public let mobileStreaming: Bool?
        public let offlineStreaming: Bool?
        public let label: String?
        public let shortLabel: String?

        enum CodingKeys: String, CodingKey {
            case losslessStreaming = "lossless_streaming"
            case hiresStreaming = "hires_streaming"
            case hiresPurchasesStreaming = "hires_purchases_streaming"
            case mobileStreaming = "mobile_streaming"
            case offlineStreaming = "offline_streaming"
            case label
            case shortLabel = "short_label"
        }
    }

    public struct Credential: Codable, Sendable, Equatable {
        public let label: String?
        public let description: String?
        public let parameters: CredentialParameters?
    }

    public struct Subscription: Codable, Sendable, Equatable {
        public let offer: String?
        public let endDate: String?

        enum CodingKeys: String, CodingKey {
            case offer
            case endDate = "end_date"
        }
    }

    public let id: Int64
    public let login: String?
    public let displayName: String?
    public let email: String?
    public let credential: Credential?
    public let subscription: Subscription?

    enum CodingKeys: String, CodingKey {
        case id
        case login
        case displayName = "display_name"
        case email
        case credential
        case subscription
    }

    public var bestName: String {
        for candidate in [displayName, login, email] {
            if let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
                return trimmed
            }
        }
        return "Qobuz"
    }

    public var canStreamFullTracks: Bool {
        if let params = credential?.parameters {
            if params.hiresStreaming == true || params.losslessStreaming == true || params.mobileStreaming == true {
                return true
            }
        }
        if let offer = subscription?.offer?.trimmingCharacters(in: .whitespacesAndNewlines), !offer.isEmpty {
            return true
        }
        if let label = credential?.label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
            return !label.lowercased().contains("free")
        }
        return false
    }

    public var subscriptionLabel: String? {
        for candidate in [
            credential?.parameters?.shortLabel,
            credential?.parameters?.label,
            credential?.label,
            subscription?.offer,
        ] {
            if let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
                return trimmed
            }
        }
        return nil
    }
}

public struct QobuzTrack: Codable, Sendable, Equatable {
    public struct Artist: Codable, Sendable, Equatable {
        public let name: String?
    }

    public struct AlbumImage: Codable, Sendable, Equatable {
        public let large: String?
        public let small: String?
        public let thumbnail: String?
    }

    public struct Album: Codable, Sendable, Equatable {
        public let title: String?
        public let artist: Artist?
        public let image: AlbumImage?
        public let releaseDateOriginal: String?

        enum CodingKeys: String, CodingKey {
            case title
            case artist
            case image
            case releaseDateOriginal = "release_date_original"
        }

        public init(
            title: String? = nil,
            artist: Artist? = nil,
            image: AlbumImage? = nil,
            releaseDateOriginal: String? = nil
        ) {
            self.title = title
            self.artist = artist
            self.image = image
            self.releaseDateOriginal = releaseDateOriginal
        }
    }

    public let id: Int64
    public let title: String
    public let version: String?
    public let duration: Int
    public let isrc: String?
    public let parentalWarning: Bool
    public let streamable: Bool
    public let hires: Bool
    public let hiresStreamable: Bool
    public let maximumBitDepth: Int?
    public let maximumSamplingRate: Double?
    public let performer: Artist?
    public let album: Album?

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case version
        case duration
        case isrc
        case parentalWarning = "parental_warning"
        case streamable
        case hires
        case hiresStreamable = "hires_streamable"
        case maximumBitDepth = "maximum_bit_depth"
        case maximumSamplingRate = "maximum_sampling_rate"
        case performer
        case album
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? c.decode(Int64.self, forKey: .id)) ?? 0
        self.title = (try? c.decode(String.self, forKey: .title)) ?? ""
        self.version = try? c.decodeIfPresent(String.self, forKey: .version)
        self.duration = (try? c.decode(Int.self, forKey: .duration)) ?? 0
        self.isrc = try? c.decodeIfPresent(String.self, forKey: .isrc)
        self.parentalWarning = (try? c.decode(Bool.self, forKey: .parentalWarning)) ?? false
        self.streamable = (try? c.decode(Bool.self, forKey: .streamable)) ?? true
        self.hires = (try? c.decode(Bool.self, forKey: .hires)) ?? false
        self.hiresStreamable = (try? c.decode(Bool.self, forKey: .hiresStreamable)) ?? false
        self.maximumBitDepth = try? c.decodeIfPresent(Int.self, forKey: .maximumBitDepth)
        self.maximumSamplingRate = try? c.decodeIfPresent(Double.self, forKey: .maximumSamplingRate)
        self.performer = try? c.decodeIfPresent(Artist.self, forKey: .performer)
        self.album = try? c.decodeIfPresent(Album.self, forKey: .album)
    }

    public init(
        id: Int64,
        title: String,
        version: String? = nil,
        duration: Int = 0,
        isrc: String? = nil,
        parentalWarning: Bool = false,
        streamable: Bool = true,
        hires: Bool = false,
        hiresStreamable: Bool = false,
        maximumBitDepth: Int? = nil,
        maximumSamplingRate: Double? = nil,
        performer: Artist? = nil,
        album: Album? = nil
    ) {
        self.id = id
        self.title = title
        self.version = version
        self.duration = duration
        self.isrc = isrc
        self.parentalWarning = parentalWarning
        self.streamable = streamable
        self.hires = hires
        self.hiresStreamable = hiresStreamable
        self.maximumBitDepth = maximumBitDepth
        self.maximumSamplingRate = maximumSamplingRate
        self.performer = performer
        self.album = album
    }

    public var fullTitle: String {
        let base = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let ver = version?.trimmingCharacters(in: .whitespacesAndNewlines),
              !ver.isEmpty,
              !base.localizedCaseInsensitiveContains(ver) else {
            return base
        }
        return "\(base) (\(ver))"
    }

    public var bestArtist: String {
        for candidate in [performer?.name, album?.artist?.name] {
            if let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
                return trimmed
            }
        }
        return "Unknown Artist"
    }

    public var bestArtworkURL: URL? {
        for candidate in [album?.image?.large, album?.image?.small, album?.image?.thumbnail] {
            if let raw = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
               !raw.isEmpty,
               let url = URL(string: raw) {
                return CleartextGuard.upgradingPublicHTTPToHTTPS(url)
            }
        }
        return nil
    }

    public var isHiRes: Bool {
        hiresStreamable || hires || (maximumBitDepth ?? 0) >= 24 || (maximumSamplingRate ?? 0) > 48.0
    }
}

public struct QobuzFileUrlResponse: Codable, Sendable, Equatable {
    public struct Restriction: Codable, Sendable, Equatable {
        public let code: String?
    }

    public let trackId: Int64
    public let duration: Int
    public let url: String
    public let formatId: Int
    public let mimeType: String?
    public let samplingRateKhz: Double?
    public let bitDepth: Int?
    public let sample: Bool
    public let restrictions: [Restriction]

    enum CodingKeys: String, CodingKey {
        case trackId = "track_id"
        case duration
        case url
        case formatId = "format_id"
        case mimeType = "mime_type"
        case samplingRateKhz = "sampling_rate"
        case bitDepth = "bit_depth"
        case sample
        case restrictions
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.trackId = (try? c.decode(Int64.self, forKey: .trackId)) ?? 0
        self.duration = (try? c.decode(Int.self, forKey: .duration)) ?? 0
        self.url = (try? c.decode(String.self, forKey: .url)) ?? ""
        self.formatId = (try? c.decode(Int.self, forKey: .formatId)) ?? 0
        self.mimeType = try? c.decodeIfPresent(String.self, forKey: .mimeType)
        self.samplingRateKhz = try? c.decodeIfPresent(Double.self, forKey: .samplingRateKhz)
        self.bitDepth = try? c.decodeIfPresent(Int.self, forKey: .bitDepth)
        self.sample = (try? c.decode(Bool.self, forKey: .sample)) ?? false
        self.restrictions = (try? c.decode([Restriction].self, forKey: .restrictions)) ?? []
    }

    public init(
        trackId: Int64,
        duration: Int,
        url: String,
        formatId: Int,
        mimeType: String? = nil,
        samplingRateKhz: Double? = nil,
        bitDepth: Int? = nil,
        sample: Bool = false,
        restrictions: [Restriction] = []
    ) {
        self.trackId = trackId
        self.duration = duration
        self.url = url
        self.formatId = formatId
        self.mimeType = mimeType
        self.samplingRateKhz = samplingRateKhz
        self.bitDepth = bitDepth
        self.sample = sample
        self.restrictions = restrictions
    }

    /// True when Qobuz returned a 30-second sample or a restricted stream.
    public var isPreviewOrRestricted: Bool {
        if sample { return true }
        if !restrictions.isEmpty { return true }
        return false
    }

    public var resolvedCodec: String {
        if formatId == QobuzQualityTier.mp3_320.formatId { return "MP3" }
        if let mime = mimeType?.lowercased() {
            if mime.contains("flac") { return "FLAC" }
            if mime.contains("mpeg") { return "MP3" }
        }
        return [6, 7, 27].contains(formatId) ? "FLAC" : "MP3"
    }

    public var isLossless: Bool {
        resolvedCodec == "FLAC"
    }

    public var resolvedSampleRateHz: Int? {
        guard let khz = samplingRateKhz, khz.isFinite, khz > 0 else { return nil }
        return Int((khz * 1000.0).rounded())
    }

    public var resolvedBitDepth: Int? {
        guard isLossless else { return nil }
        if let bitDepth, bitDepth > 0 { return bitDepth }
        switch formatId {
        case 27, 7: return 24
        case 6: return 16
        default: return nil
        }
    }
}

struct QobuzTrackSearchResponse: Codable, Sendable {
    struct TracksContainer: Codable, Sendable {
        let items: [QobuzTrack]?
    }
    let tracks: TracksContainer?
}

/// Decoded page returned by `/api.json/0.2/playlist/get?extra=tracks`.
struct QobuzPlaylistResponse: Codable, Sendable {
    struct TracksContainer: Codable, Sendable {
        let total: Int?
        let items: [QobuzTrack]?
    }
    let name: String?
    let tracksCount: Int?
    let images300: [String]?
    let imageRectangle: [String]?
    let tracks: TracksContainer?

    enum CodingKeys: String, CodingKey {
        case name
        case tracksCount = "tracks_count"
        case images300
        case imageRectangle = "image_rectangle"
        case tracks
    }
}

/// Paginated playlist result returned by `QobuzClient.fetchPlaylist(playlistId:)`.
public struct QobuzPlaylistFetchResult: Sendable, Equatable {
    public let title: String
    public let coverUrl: String?
    public let tracks: [QobuzTrack]
    public let partial: Bool

    public init(title: String, coverUrl: String? = nil, tracks: [QobuzTrack], partial: Bool = false) {
        self.title = title
        self.coverUrl = coverUrl
        self.tracks = tracks
        self.partial = partial
    }
}
