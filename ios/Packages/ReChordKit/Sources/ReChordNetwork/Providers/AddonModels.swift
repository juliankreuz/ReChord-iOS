// ReChordNetwork — Open HTTP Addon protocol client (/manifest.json, /search, /stream/<id>).
// Mirrors Android ReChord's AddonClient & AddonSource: lenient decoding for real-world addon servers,
// inline streamURL fast path, settings & metadata params, TrackMatcher integration, TTL caching,
// and per-addon 429 rate-limit quiet windows.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import OSLog
import ReChordCore

public struct AddonConfig: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public var name: String
    public var baseURL: String
    public var enabled: Bool
    public var preferredQuality: String?

    public init(
        id: String = UUID().uuidString,
        name: String,
        baseURL: String,
        enabled: Bool = true,
        preferredQuality: String? = nil
    ) {
        self.id = id
        self.name = name
        self.baseURL = AddonClient.normalizeBaseURL(baseURL)
        self.enabled = enabled
        self.preferredQuality = preferredQuality
    }
}

public struct AddonSettingOption: Decodable, Sendable, Equatable {
    public let value: String
    public let label: String?

    enum CodingKeys: String, CodingKey {
        case value, id, label, name
    }

    public init(value: String, label: String? = nil) {
        self.value = value
        self.label = label
    }

    public init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer() {
            if let s = try? single.decode(String.self) {
                self.value = s
                self.label = nil
                return
            }
            if let i = try? single.decode(Int.self) {
                self.value = String(i)
                self.label = nil
                return
            }
            if let b = try? single.decode(Bool.self) {
                self.value = b ? "true" : "false"
                self.label = nil
                return
            }
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let v = try? c.decode(String.self, forKey: .value) {
            self.value = v
        } else if let v = try? c.decode(Int.self, forKey: .value) {
            self.value = String(v)
        } else if let v = try? c.decode(Bool.self, forKey: .value) {
            self.value = v ? "true" : "false"
        } else if let id = try? c.decode(String.self, forKey: .id) {
            self.value = id
        } else {
            self.value = ""
        }
        self.label = (try? c.decode(String.self, forKey: .label))
            ?? (try? c.decode(String.self, forKey: .name))
    }
}

public struct AddonSetting: Decodable, Sendable, Equatable {
    public let id: String
    public let type: String?
    public let label: String?
    public let defaultValue: String?
    public let options: [AddonSettingOption]

    enum CodingKeys: String, CodingKey {
        case id, key, type, label, name, options, choices
        case defaultValue = "default"
    }

    public init(
        id: String,
        type: String? = nil,
        label: String? = nil,
        defaultValue: String? = nil,
        options: [AddonSettingOption] = []
    ) {
        self.id = id
        self.type = type
        self.label = label
        self.defaultValue = defaultValue
        self.options = options
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id))
            ?? (try? c.decode(String.self, forKey: .key))
            ?? ""
        type = try? c.decode(String.self, forKey: .type)
        label = (try? c.decode(String.self, forKey: .label))
            ?? (try? c.decode(String.self, forKey: .name))
        if let s = try? c.decode(String.self, forKey: .defaultValue) {
            defaultValue = s
        } else if let b = try? c.decode(Bool.self, forKey: .defaultValue) {
            defaultValue = b ? "true" : "false"
        } else if let i = try? c.decode(Int.self, forKey: .defaultValue) {
            defaultValue = String(i)
        } else if let d = try? c.decode(Double.self, forKey: .defaultValue) {
            defaultValue = String(d)
        } else {
            defaultValue = nil
        }
        let decodedOptions = (try? c.decode([AddonSettingOption].self, forKey: .options))
            ?? (try? c.decode([AddonSettingOption].self, forKey: .choices))
            ?? []
        options = decodedOptions.filter { !$0.value.isEmpty }
    }
}

public struct AddonManifest: Decodable, Sendable, Equatable {
    public let id: String
    public let name: String?
    public let version: String?
    public let description: String?
    public let resources: [String]
    public let searchMetadata: Bool?
    public let qualityOptions: [String]
    public let settings: [AddonSetting]
    public let allowDownloads: Bool?
    public let checkValidLossless: Bool?

    /// Matches Android `AddonManifest`: playable when `resources` is empty (implicit search+stream)
    /// or declares `"search"` (tracks may carry inline `streamURL` without declaring `"stream"`).
    public var isPlayable: Bool {
        if resources.isEmpty { return true }
        let lower = Set(resources.map { $0.lowercased() })
        return lower.contains("search")
    }

    public var declaresStreamResource: Bool {
        if resources.isEmpty { return true }
        return resources.contains { $0.lowercased() == "stream" }
    }

    enum CodingKeys: String, CodingKey {
        case id, name, version, description, resources, settings
        case searchMetadataSnake = "search_metadata"
        case searchMetadataCamel = "searchMetadata"
        case qualityOptionsSnake = "quality_options"
        case qualityOptionsCamel = "qualityOptions"
        case allowDownloadsSnake = "allow_downloads"
        case allowDownloadsCamel = "allowDownloads"
        case checkValidLosslessSnake = "check_valid_lossless"
        case checkValidLosslessCamel = "checkValidLossless"
    }

    public init(
        id: String,
        name: String? = nil,
        version: String? = nil,
        description: String? = nil,
        resources: [String] = [],
        searchMetadata: Bool? = nil,
        qualityOptions: [String] = [],
        settings: [AddonSetting] = [],
        allowDownloads: Bool? = nil,
        checkValidLossless: Bool? = nil
    ) {
        self.id = id
        self.name = name
        self.version = version
        self.description = description
        self.resources = resources
        self.searchMetadata = searchMetadata
        self.qualityOptions = qualityOptions
        self.settings = settings
        self.allowDownloads = allowDownloads
        self.checkValidLossless = checkValidLossless
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? ""
        name = try? c.decode(String.self, forKey: .name)
        version = try? c.decode(String.self, forKey: .version)
        description = try? c.decode(String.self, forKey: .description)
        resources = (try? c.decode([String].self, forKey: .resources)) ?? []
        searchMetadata = (try? c.decode(Bool.self, forKey: .searchMetadataCamel))
            ?? (try? c.decode(Bool.self, forKey: .searchMetadataSnake))
        qualityOptions = (try? c.decode([String].self, forKey: .qualityOptionsCamel))
            ?? (try? c.decode([String].self, forKey: .qualityOptionsSnake))
            ?? []
        settings = (try? c.decode([AddonSetting].self, forKey: .settings)) ?? []
        allowDownloads = (try? c.decode(Bool.self, forKey: .allowDownloadsCamel))
            ?? (try? c.decode(Bool.self, forKey: .allowDownloadsSnake))
        checkValidLossless = (try? c.decode(Bool.self, forKey: .checkValidLosslessCamel))
            ?? (try? c.decode(Bool.self, forKey: .checkValidLosslessSnake))
    }
}

public struct AddonTrack: Decodable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let artist: String?
    public let album: String?
    public let duration: Double?
    public let artwork: String?
    public let quality: String?
    public let format: String?
    public let streamURL: String?
    public let sampleRate: Int?
    public let bitDepth: Int?
    public let bitrateKbps: Int?
    public let atmos: Bool

    public var isHiRes: Bool {
        if let rate = sampleRate, rate > 48_000 { return true }
        if let bits = bitDepth, bits > 16 { return true }
        let q = (quality ?? format ?? "").lowercased()
        return q.contains("hi_res") || q.contains("hires") || q.contains("hi-res") || q.contains("24")
    }

    public var isLossless: Bool {
        if isHiRes { return true }
        let q = (quality ?? format ?? "").lowercased()
        return q.contains("flac") || q.contains("lossless") || q.contains("alac") || q.contains("wav") || q.contains("pcm")
    }

    enum CodingKeys: String, CodingKey {
        case id, title, name, artist, artists, album, duration, artwork, quality, format, codec, atmos
        case artworkURL = "artworkUrl"
        case artworkSnake = "artwork_url"
        case albumArtworkURL = "albumArtworkUrl"
        case thumbnail
        case audioQuality = "audioQuality"
        case audioQualitySnake = "audio_quality"
        case audioMode = "audioMode"
        case audioModes = "audioModes"
        case streamURL = "streamUrl"
        case streamURLSnake = "stream_url"
        case url
        case sampleRate = "sampleRate"
        case sampleRateSnake = "sample_rate"
        case bitDepth = "bitDepth"
        case bitDepthSnake = "bit_depth"
        case bitrate
    }

    public init(
        id: String,
        title: String,
        artist: String? = nil,
        album: String? = nil,
        duration: Double? = nil,
        artwork: String? = nil,
        quality: String? = nil,
        format: String? = nil,
        streamURL: String? = nil,
        sampleRate: Int? = nil,
        bitDepth: Int? = nil,
        bitrateKbps: Int? = nil,
        atmos: Bool = false
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.artwork = artwork
        self.quality = quality
        self.format = format
        self.streamURL = streamURL
        self.sampleRate = sampleRate
        self.bitDepth = bitDepth
        self.bitrateKbps = bitrateKbps
        self.atmos = atmos
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = AddonDecoding.decodeString(c, keys: [.id]) ?? ""
        title = AddonDecoding.decodeString(c, keys: [.title, .name]) ?? ""

        if let a = try? c.decode(String.self, forKey: .artist), !a.isEmpty {
            artist = a
        } else if let list = try? c.decode([String].self, forKey: .artists), !list.isEmpty {
            artist = list.joined(separator: ", ")
        } else {
            artist = nil
        }

        album = try? c.decode(String.self, forKey: .album)
        duration = AddonDecoding.decodeDuration(c, key: .duration)
        artwork = AddonDecoding.decodeString(c, keys: [.artwork, .artworkURL, .artworkSnake, .albumArtworkURL, .thumbnail])
        quality = AddonDecoding.decodeString(c, keys: [.audioQuality, .audioQualitySnake, .quality])
        format = AddonDecoding.decodeString(c, keys: [.format, .codec])
        streamURL = AddonDecoding.decodeString(c, keys: [.streamURL, .streamURLSnake, .url])
        sampleRate = AddonDecoding.decodeInt(c, keys: [.sampleRate, .sampleRateSnake])
        bitDepth = AddonDecoding.decodeInt(c, keys: [.bitDepth, .bitDepthSnake])
        if let rawBitrate = AddonDecoding.decodeInt(c, keys: [.bitrate]) {
            bitrateKbps = rawBitrate > 10_000 ? rawBitrate / 1000 : rawBitrate
        } else {
            bitrateKbps = nil
        }
        let atmosFlag = (try? c.decode(Bool.self, forKey: .atmos)) ?? false
        let mode = (try? c.decode(String.self, forKey: .audioMode))?.lowercased() ?? ""
        let modes = ((try? c.decode([String].self, forKey: .audioModes)) ?? []).map { $0.lowercased() }
        atmos = atmosFlag || mode.contains("atmos") || modes.contains { $0.contains("atmos") }
    }
}

public struct AddonSearchResponse: Decodable, Sendable {
    public let tracks: [AddonTrack]

    public init(from decoder: Decoder) throws {
        // Support both `{ "tracks": [...] }`, `{ "results": [...] }`, `{ "items": [...] }`, and bare `[...]` arrays
        if let single = try? decoder.singleValueContainer(),
           let directArray = try? single.decode([AddonTrack].self) {
            self.tracks = directArray
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.tracks = (try? c.decode([AddonTrack].self, forKey: .tracks))
            ?? (try? c.decode([AddonTrack].self, forKey: .results))
            ?? (try? c.decode([AddonTrack].self, forKey: .items))
            ?? (try? c.decode([AddonTrack].self, forKey: .songs))
            ?? []
    }

    enum CodingKeys: String, CodingKey {
        case tracks, results, items, songs
    }
}

public struct AddonStreamResponse: Decodable, Sendable, Equatable {
    public let url: String?
    public let headers: [String: String]?
    public let mimeType: String?
    public let codec: String?
    public let container: String?
    public let quality: String?
    public let bitrateKbps: Int?
    public let sampleRate: Int?
    public let bitDepth: Int?
    public let encrypted: Bool
    public let error: String?

    enum CodingKeys: String, CodingKey {
        case url, headers, codec, format, quality, bitrate, container, encrypted, error
        case streamURL = "streamUrl"
        case streamURLSnake = "stream_url"
        case mimeType = "mimeType"
        case mimeTypeSnake = "mime_type"
        case mediaType = "mediaType"
        case fileCodec = "fileCodec"
        case audioCodec = "audioCodec"
        case containerFormat = "containerFormat"
        case streamQuality = "streamQuality"
        case audioQuality = "audioQuality"
        case sampleRate = "sampleRate"
        case sampleRateSnake = "sample_rate"
        case bitDepth = "bitDepth"
        case bitDepthSnake = "bit_depth"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        url = AddonDecoding.decodeString(c, keys: [.url, .streamURL, .streamURLSnake])
        headers = try? c.decode([String: String].self, forKey: .headers)
        mimeType = AddonDecoding.decodeString(c, keys: [.mimeType, .mimeTypeSnake, .mediaType])
        codec = AddonDecoding.decodeString(c, keys: [.codec, .fileCodec, .audioCodec, .format])
        container = AddonDecoding.decodeString(c, keys: [.container, .containerFormat])
        quality = AddonDecoding.decodeString(c, keys: [.audioQuality, .streamQuality, .quality])
        if let rawBitrate = AddonDecoding.decodeInt(c, keys: [.bitrate]) {
            bitrateKbps = rawBitrate > 10_000 ? rawBitrate / 1000 : rawBitrate
        } else {
            bitrateKbps = nil
        }
        sampleRate = AddonDecoding.decodeInt(c, keys: [.sampleRate, .sampleRateSnake])
        bitDepth = AddonDecoding.decodeInt(c, keys: [.bitDepth, .bitDepthSnake])
        encrypted = (try? c.decode(Bool.self, forKey: .encrypted)) ?? false
        error = try? c.decode(String.self, forKey: .error)
    }
}

private enum AddonDecoding {
    static func decodeString<K: CodingKey>(_ c: KeyedDecodingContainer<K>, keys: [K]) -> String? {
        for key in keys {
            if let s = try? c.decode(String.self, forKey: key) {
                let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            } else if let i = try? c.decode(Int64.self, forKey: key) {
                return String(i)
            }
        }
        return nil
    }

    static func decodeInt<K: CodingKey>(_ c: KeyedDecodingContainer<K>, keys: [K]) -> Int? {
        for key in keys {
            if let i = try? c.decode(Int.self, forKey: key) {
                return i
            } else if let d = try? c.decode(Double.self, forKey: key), d.isFinite {
                return ReChordSafeMath.safeRoundedInt(d)
            } else if let s = try? c.decode(String.self, forKey: key),
                      let d = Double(s.trimmingCharacters(in: .whitespacesAndNewlines)), d.isFinite {
                return ReChordSafeMath.safeRoundedInt(d)
            }
        }
        return nil
    }

    static func decodeDuration<K: CodingKey>(_ c: KeyedDecodingContainer<K>, key: K) -> Double? {
        let maxDurationSeconds: Double = 86_400 * 7
        if let d = try? c.decode(Double.self, forKey: key), d.isFinite, d > 0 {
            let normalized = d > 10_000 ? d / 1000.0 : d
            return (normalized.isFinite && normalized > 0 && normalized <= maxDurationSeconds) ? normalized : nil
        }
        if let i = try? c.decode(Int.self, forKey: key), i > 0 {
            let normalized = i > 10_000 ? Double(i) / 1000.0 : Double(i)
            return (normalized.isFinite && normalized > 0 && normalized <= maxDurationSeconds) ? normalized : nil
        }
        if let s = try? c.decode(String.self, forKey: key) {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if let d = Double(trimmed), d.isFinite, d > 0 {
                let normalized = d > 10_000 ? d / 1000.0 : d
                return (normalized.isFinite && normalized > 0 && normalized <= maxDurationSeconds) ? normalized : nil
            }
            let rawParts = trimmed.split(separator: ":")
            let parts = rawParts.compactMap { part -> Double? in
                guard let v = Double(part), v.isFinite, v >= 0 else { return nil }
                return v
            }
            guard parts.count == rawParts.count else { return nil }
            let total: Double?
            if parts.count == 2 {
                total = parts[0] * 60 + parts[1]
            } else if parts.count == 3 {
                total = parts[0] * 3600 + parts[1] * 60 + parts[2]
            } else {
                total = nil
            }
            if let total, total.isFinite, total > 0, total <= maxDurationSeconds {
                return total
            }
        }
        return nil
    }
}

public enum AddonError: Error, LocalizedError, Sendable {
    case invalidBaseURL
    case invalidManifest(String)
    case rateLimited
    case httpStatus(Int)
    case encryptedStream
    case serverError(String)

    public var errorDescription: String? {
        switch self {
        case .invalidBaseURL: return "Invalid add-on URL."
        case .invalidManifest(let msg): return msg
        case .rateLimited: return "Add-on is rate-limited; backing off briefly."
        case .httpStatus(let code): return "Add-on server returned HTTP \(code)."
        case .encryptedStream: return "Add-on returned a DRM-encrypted stream."
        case .serverError(let msg): return msg
        }
    }
}
