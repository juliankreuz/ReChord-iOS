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

private final class AddonRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let allowPrivateLAN: Bool
    private let resolveDNS: Bool

    init(allowPrivateLAN: Bool, resolveDNS: Bool = true) {
        self.allowPrivateLAN = allowPrivateLAN
        self.resolveDNS = resolveDNS
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let nextURL = request.url,
              ModuleSandboxPolicy.isAllowedURL(nextURL, allowPrivateLAN: allowPrivateLAN),
              (!resolveDNS || ModuleSandboxPolicy.areResolvedAddressesAllowed(for: nextURL, allowPrivateLAN: allowPrivateLAN)) else {
            completionHandler(nil)
            return
        }
        let originURL = response.url ?? task.originalRequest?.url
        if let prevScheme = originURL?.scheme?.lowercased(),
           prevScheme == "https",
           nextURL.scheme?.lowercased() != "https" {
            completionHandler(nil)
            return
        }
        var sanitized = request
        if let originURL, !WebDAVClient.sameOrigin(originURL, nextURL) {
            sanitized.setValue(nil, forHTTPHeaderField: "Authorization")
            sanitized.setValue(nil, forHTTPHeaderField: "Cookie")
        }
        completionHandler(sanitized)
    }
}

/// Actor-isolated client for one Open HTTP Add-on server.
public actor AddonClient {
    private static let logger = Logger(subsystem: "com.rechord.app", category: "AddonClient")
    public let baseURL: String
    private let allowPrivateLAN: Bool
    private let preferredQuality: String?
    private let session: URLSession
    private let redirectDelegate: AddonRedirectDelegate?
    private var cachedManifest: AddonManifest?
    private var quietUntil: Date = .distantPast
    private var searchCache: [String: (expiresAt: Date, tracks: [AddonTrack])] = [:]
    private var searchCacheOrder: [String] = []
    private static let maxSearchCacheEntries = 128
    private static let maxJSONResponseBytes = 4 * 1024 * 1024
    private static let maxProbeBytes = 65_536

    private static let allowedStreamHeaderNames: Set<String> = [
        "user-agent", "referer", "origin", "accept", "accept-language", "x-playback-session-id",
    ]

    private static let trackIdAllowedCharacters: CharacterSet = {
        var set = CharacterSet.urlPathAllowed
        set.remove(charactersIn: "/?#%")
        return set
    }()

    public init(baseURL: String, preferredQuality: String? = nil, session: URLSession? = nil) {
        let normalized = Self.normalizeBaseURL(baseURL)
        self.baseURL = normalized
        self.allowPrivateLAN = URL(string: normalized)?.host.map {
            ModuleSandboxPolicy.isPrivateOrLocalHost($0)
        } ?? false
        self.preferredQuality = preferredQuality
        if let session {
            self.session = session
            self.redirectDelegate = nil
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.httpShouldSetCookies = false
            config.httpCookieStorage = nil
            config.httpCookieAcceptPolicy = .never
            config.urlCache = nil
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.timeoutIntervalForRequest = 12
            config.timeoutIntervalForResource = 18
            let delegate = AddonRedirectDelegate(allowPrivateLAN: self.allowPrivateLAN)
            self.redirectDelegate = delegate
            self.session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        }
    }

    deinit {
        if redirectDelegate != nil {
            session.finishTasksAndInvalidate()
        }
    }

    private func isURLAllowedWithDNS(_ url: URL) async -> Bool {
        guard ModuleSandboxPolicy.isAllowedURL(url, allowPrivateLAN: allowPrivateLAN) else {
            return false
        }
        guard redirectDelegate != nil else {
            return true
        }
        let allowPrivate = self.allowPrivateLAN
        return await Task.detached(priority: .utility) {
            ModuleSandboxPolicy.areResolvedAddressesAllowed(for: url, allowPrivateLAN: allowPrivate)
        }.value
    }

    internal static func sanitizeStreamHeaders(_ raw: [String: String]) -> [String: String] {
        var out: [String: String] = [:]
        for (key, value) in raw {
            let cleanKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard allowedStreamHeaderNames.contains(cleanKey.lowercased()) else { continue }
            guard !value.unicodeScalars.contains(where: { $0 == "\r" || $0 == "\n" || $0.value < 0x20 || $0.value == 0x7F }) else { continue }
            out[cleanKey] = value
        }
        return out
    }

    /// Strips `/manifest.json` and trailing slashes from a user-pasted add-on URL.
    public static func normalizeBaseURL(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        if s.lowercased().hasSuffix("/manifest.json") {
            s = String(s.dropLast("/manifest.json".count))
        }
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    public func fetchManifest(forceRefresh: Bool = false) async throws -> AddonManifest {
        if !forceRefresh, let cachedManifest { return cachedManifest }
        guard let url = URL(string: "\(baseURL)/manifest.json") else {
            throw AddonError.invalidBaseURL
        }
        do {
            let manifest: AddonManifest = try await getJSON(url: url)
            guard !manifest.id.trimmingCharacters(in: .whitespaces).isEmpty else {
                throw AddonError.invalidManifest("Server responded, but not with a valid add-on manifest.")
            }
            guard manifest.isPlayable else {
                throw AddonError.invalidManifest("Add-on must declare a 'search' resource.")
            }
            cachedManifest = manifest
            return manifest
        } catch AddonError.httpStatus(404) {
            // Lenient fallback matching Android AddonClient: probe `/search?q=test` when manifest.json is absent.
            guard let probeURL = URL(string: "\(baseURL)/search?q=test") else {
                throw AddonError.invalidBaseURL
            }
            let _: AddonSearchResponse = try await getJSON(url: probeURL)
            let hostId = URL(string: baseURL)?.host ?? baseURL
            let synthetic = AddonManifest(
                id: hostId,
                name: hostId,
                version: nil,
                description: nil,
                resources: ["search", "stream"],
                searchMetadata: false
            )
            cachedManifest = synthetic
            return synthetic
        }
    }

    /// Searches raw `AddonTrack` entries with optional metadata hints and short TTL cache.
    public func searchTracks(
        query: String,
        title: String? = nil,
        artist: String? = nil,
        tier: String = "LOSSLESS"
    ) async throws -> [AddonTrack] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let manifest = try? await fetchManifest(forceRefresh: false)
        let effectiveQuality = preferredQuality ?? tier
        let cacheKey = "\(trimmed.lowercased())|\(effectiveQuality)|\((title ?? "").lowercased())|\((artist ?? "").lowercased())"
        if let cached = searchCache[cacheKey], Date() < cached.expiresAt {
            return cached.tracks
        }

        guard var components = URLComponents(string: "\(baseURL)/search") else {
            throw AddonError.invalidBaseURL
        }
        let negotiatedParams = Self.settingsFor(
            tier: tier,
            manifest: manifest,
            preferredQuality: preferredQuality,
            dolbyAtmos: tier.uppercased() == "ATMOS"
        )
        var items = [URLQueryItem(name: "q", value: trimmed)]
        if manifest?.searchMetadata == true {
            if let title, !title.isEmpty {
                items.append(URLQueryItem(name: "title", value: title))
            }
            if let artist, !artist.isEmpty {
                items.append(URLQueryItem(name: "artist", value: artist))
            }
        }
        for (key, value) in negotiatedParams where !items.contains(where: { $0.name == key }) {
            items.append(URLQueryItem(name: key, value: value))
        }
        components.queryItems = items
        guard let url = components.url else { throw AddonError.invalidBaseURL }

        let response: AddonSearchResponse = try await getJSON(url: url)
        let now = Date()
        let expired = searchCache.compactMap { $0.value.expiresAt <= now ? $0.key : nil }
        for key in expired {
            searchCache.removeValue(forKey: key)
            searchCacheOrder.removeAll { $0 == key }
        }
        searchCache[cacheKey] = (now.addingTimeInterval(60), response.tracks)
        searchCacheOrder.removeAll { $0 == cacheKey }
        searchCacheOrder.append(cacheKey)
        while searchCacheOrder.count > Self.maxSearchCacheEntries {
            let evicted = searchCacheOrder.removeFirst()
            searchCache.removeValue(forKey: evicted)
        }
        return response.tracks
    }

    public func clearCache() {
        searchCache.removeAll()
        searchCacheOrder.removeAll()
    }

    public func search(query: String, configId: String, tier: String = "LOSSLESS") async throws -> [Song] {
        let tracks = try await searchTracks(query: query, tier: tier)
        return tracks.map { track in
            Song(
                videoId: "addon:\(configId):\(track.id)",
                title: track.title,
                artist: track.artist?.isEmpty == false ? (track.artist ?? "Unknown Artist") : "Unknown Artist",
                thumbnailURL: track.artwork.flatMap(URL.init(string:)),
                durationSeconds: track.duration,
                albumName: track.album,
                sourceKind: .addon,
                codecName: Self.inferCodecName(
                    codec: track.format,
                    mimeType: nil,
                    url: track.streamURL.flatMap(URL.init(string:))
                ),
                sampleRateHz: track.sampleRate,
                bitDepth: track.bitDepth,
                bitrateKbps: track.bitrateKbps
            )
        }
    }

    public func resolveStream(
        trackId: String,
        tier: String = "LOSSLESS",
        addonName: String? = nil
    ) async throws -> ResolvedStream {
        let trimmedTrackId = trackId.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasForbiddenTrackIdChars = trimmedTrackId.contains("/")
            || trimmedTrackId.contains("\\")
            || trimmedTrackId.contains("..")
            || trimmedTrackId.contains("%")
            || trimmedTrackId.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
        guard !trimmedTrackId.isEmpty,
              trimmedTrackId != ".",
              !hasForbiddenTrackIdChars,
              let encodedId = trimmedTrackId.addingPercentEncoding(withAllowedCharacters: Self.trackIdAllowedCharacters),
              var components = URLComponents(string: "\(baseURL)/stream/\(encodedId)") else {
            throw AddonError.invalidBaseURL
        }
        let manifest = try? await fetchManifest(forceRefresh: false)
        let negotiatedParams = Self.settingsFor(
            tier: tier,
            manifest: manifest,
            preferredQuality: preferredQuality,
            dolbyAtmos: tier.uppercased() == "ATMOS"
        )
        components.queryItems = negotiatedParams.map { URLQueryItem(name: $0.0, value: $0.1) }
        guard let url = components.url else { throw AddonError.invalidBaseURL }

        let response: AddonStreamResponse = try await getJSON(url: url)
        if let err = response.error, !err.isEmpty {
            throw AddonError.serverError(err)
        }
        if response.encrypted {
            throw AddonError.encryptedStream
        }
        guard let urlStr = response.url,
              let streamURL = URL(string: urlStr),
              ModuleSandboxPolicy.isAllowedURL(streamURL, allowPrivateLAN: allowPrivateLAN) else {
            throw AddonError.invalidBaseURL
        }

        let headers = Self.sanitizeStreamHeaders(response.headers ?? [:])
        return try await buildVerifiedResolvedStream(
            streamURL: streamURL,
            headers: headers,
            declaredCodec: response.codec ?? response.container,
            declaredMimeType: response.mimeType,
            declaredSampleRate: response.sampleRate,
            declaredBitDepth: response.bitDepth,
            declaredBitrateKbps: response.bitrateKbps,
            addonName: addonName ?? manifest?.name
        )
    }

    /// Direct Source Stream lookup: searches this addon using `TrackMatcher.queries(for:)`,
    /// ranks candidates with `TrackMatcher`, and resolves the top candidate (either via inline `streamURL` or `/stream/{id}`).
    public func resolveDirectStream(
        for target: TrackMatcher.Target,
        addonName: String,
        tier: String = "LOSSLESS"
    ) async -> ResolvedStream? {
        if Date() < quietUntil { return nil }
        let queries = TrackMatcher.queries(for: target)
        guard !queries.isEmpty else { return nil }

        var allTracks: [AddonTrack] = []
        var seenIds = Set<String>()

        for query in queries.prefix(2) {
            if Task.isCancelled { return nil }
            guard let tracks = try? await searchTracks(
                query: query,
                title: target.title,
                artist: target.artist,
                tier: tier
            ) else {
                continue
            }
            for track in tracks where !track.id.isEmpty && seenIds.insert(track.id).inserted {
                allTracks.append(track)
            }
            // Stop issuing fallback queries as soon as we have a confident match
            let candidates = allTracks.map(Self.makeCandidate)
            if !TrackMatcher.ranked(candidates: candidates, target: target).isEmpty {
                break
            }
        }

        let tracksById = Dictionary(uniqueKeysWithValues: allTracks.map { ($0.id, $0) })
        let rankedCandidates = TrackMatcher.ranked(
            candidates: allTracks.map(Self.makeCandidate),
            target: target
        )
        guard !rankedCandidates.isEmpty else { return nil }

        for candidate in rankedCandidates.prefix(3) {
            if Task.isCancelled { return nil }
            guard let track = tracksById[candidate.id] else { continue }

            // Fast path: inline streamURL on the search track
            if let inlineStr = track.streamURL,
               let inlineURL = URL(string: inlineStr),
               ModuleSandboxPolicy.isAllowedURL(inlineURL, allowPrivateLAN: allowPrivateLAN) {
                if let verified = try? await buildVerifiedResolvedStream(
                    streamURL: inlineURL,
                    headers: [:],
                    declaredCodec: track.format,
                    declaredMimeType: nil,
                    declaredSampleRate: track.sampleRate,
                    declaredBitDepth: track.bitDepth,
                    declaredBitrateKbps: track.bitrateKbps,
                    addonName: addonName
                ) {
                    return verified
                }
            }

            // Standard path: /stream/{id}
            if let resolved = try? await resolveStream(trackId: track.id, tier: tier, addonName: addonName) {
                return resolved
            }
        }
        return nil
    }

    // MARK: - Stream Byte Verification & Format Negotiation

    /// Probes the first 64 KB of an addon stream URL so codec, bit depth, and sample rate reflect
    /// the real delivered audio bytes rather than requested quality tiers (never fakes lossless).
    private func buildVerifiedResolvedStream(
        streamURL: URL,
        headers: [String: String],
        declaredCodec: String?,
        declaredMimeType: String?,
        declaredSampleRate: Int?,
        declaredBitDepth: Int?,
        declaredBitrateKbps: Int?,
        addonName: String?
    ) async throws -> ResolvedStream {
        guard await isURLAllowedWithDNS(streamURL) else {
            throw AddonError.invalidBaseURL
        }
        let cleanHeaders = Self.sanitizeStreamHeaders(headers)
        let probed = await probeStreamBytes(url: streamURL, headers: cleanHeaders)
        if probed.rejectedAsNonAudio {
            throw AddonError.serverError("Add-on returned a non-audio stream response.")
        }

        let probeFormat = probed.format
        let effectiveMime = probed.contentType ?? declaredMimeType
        let inferredCodec = Self.inferCodecName(
            codec: declaredCodec,
            mimeType: effectiveMime,
            url: streamURL
        )
        // Byte-level probe always wins over server JSON hints; never fabricate "FLAC" when unverified.
        let codecName = probeFormat?.codecName ?? inferredCodec ?? "AAC"
        let isLossless = probeFormat?.isLossless ?? Self.isLosslessCodec(codecName)

        let sampleRate = probeFormat?.sampleRateHz ?? declaredSampleRate
        let bitDepth: Int? = isLossless ? (probeFormat?.bitDepth ?? declaredBitDepth) : nil
        let bitrate = declaredBitrateKbps ?? 0

        var effectiveHeaders = cleanHeaders
        if !effectiveHeaders.keys.contains(where: { $0.caseInsensitiveCompare("User-Agent") == .orderedSame }) {
            effectiveHeaders["User-Agent"] = Self.userAgent
        }

        return ResolvedStream(
            url: streamURL,
            headers: effectiveHeaders,
            mimeType: effectiveMime ?? Self.defaultMimeType(forCodec: codecName),
            codecName: codecName,
            bitrateKbps: bitrate,
            sampleRateHz: sampleRate,
            bitDepth: bitDepth,
            sourceKind: .addon,
            sourceName: addonName
        )
    }

    private struct StreamProbeResult {
        let format: ProbedAudioFormat?
        let contentType: String?
        let rejectedAsNonAudio: Bool
    }

    private func probeStreamBytes(url: URL, headers: [String: String]) async -> StreamProbeResult {
        guard await isURLAllowedWithDNS(url) else {
            return StreamProbeResult(format: nil, contentType: nil, rejectedAsNonAudio: true)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 6
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        for (k, v) in Self.sanitizeStreamHeaders(headers) {
            request.setValue(v, forHTTPHeaderField: k)
        }
        // Always apply Range LAST so server-provided headers can never widen the byte probe.
        request.setValue("bytes=0-65535", forHTTPHeaderField: "Range")
        do {
            let (data, response) = try await readBoundedBytes(for: request, maxBytes: Self.maxProbeBytes, truncateAtLimit: true)
            let http = response as? HTTPURLResponse
            let ct = http?.value(forHTTPHeaderField: "Content-Type")
            if let status = http?.statusCode, !(200...299).contains(status) {
                return StreamProbeResult(format: nil, contentType: ct, rejectedAsNonAudio: status >= 400)
            }
            let format = StreamFormatProbe.probe(data: data, contentType: ct, url: url)
            if format == nil, let lowerCT = ct?.lowercased(),
               (lowerCT.contains("text/html") || lowerCT.contains("application/json") || lowerCT.contains("text/plain")) {
                return StreamProbeResult(format: nil, contentType: ct, rejectedAsNonAudio: true)
            }
            return StreamProbeResult(format: format, contentType: ct, rejectedAsNonAudio: false)
        } catch {
            // Network timeout/probe error: don't blindly mark as rejected (let playback transport try or fail cleanly)
            return StreamProbeResult(format: nil, contentType: nil, rejectedAsNonAudio: false)
        }
    }

    private func readBoundedBytes(
        for request: URLRequest,
        maxBytes: Int,
        truncateAtLimit: Bool
    ) async throws -> (Data, URLResponse) {
        let (stream, response) = try await session.bytes(for: request)
        var data = Data()
        let expected = response.expectedContentLength
        if !truncateAtLimit && expected > Int64(maxBytes) {
            throw AddonError.serverError("Add-on response exceeded maximum size.")
        }
        if expected > 0 && expected <= Int64(maxBytes) {
            data.reserveCapacity(Int(expected))
        }
        for try await byte in stream {
            if data.count >= maxBytes {
                if truncateAtLimit {
                    break
                } else {
                    throw AddonError.serverError("Add-on response exceeded maximum size.")
                }
            }
            data.append(byte)
        }
        return (data, response)
    }

    /// Negotiates addon query parameters matching Android `AddonClient.settingsFor(...)`.
    /// Declared manifest defaults go first; then `quality` is matched against the addon's own option list;
    /// finally `atmos` is pinned to the user's Dolby Atmos preference.
    static func settingsFor(
        tier: String,
        manifest: AddonManifest?,
        preferredQuality: String? = nil,
        dolbyAtmos: Bool = false
    ) -> [(String, String)] {
        let declared = manifest?.settings ?? []
        var orderedKeys: [String] = []
        var params: [String: String] = [:]

        func setParam(_ key: String, _ value: String) {
            if params[key] == nil {
                orderedKeys.append(key)
            }
            params[key] = value
        }

        for setting in declared {
            let key = setting.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { continue }
            if let def = setting.defaultValue, !def.isEmpty {
                setParam(key, def)
            }
        }

        let normalizedTier = tier.trimmingCharacters(in: .whitespacesAndNewlines)
        if !normalizedTier.isEmpty {
            let qualitySetting = declared.first { $0.id.lowercased() == "quality" }
            let optionValues: [String] = {
                let fromSetting = qualitySetting?.options.map(\.value).filter { !$0.isEmpty } ?? []
                if !fromSetting.isEmpty { return fromSetting }
                return manifest?.qualityOptions.filter { !$0.isEmpty } ?? []
            }()

            let upperTier = normalizedTier.uppercased()
            let wantsBestLossless = (upperTier == "LOSSLESS" || upperTier == "HI_RES_LOSSLESS")
            let picked = preferredQuality?.trimmingCharacters(in: .whitespacesAndNewlines)
            let validPicked = (picked?.isEmpty == false) ? picked : nil

            let chosen: String?
            if !wantsBestLossless {
                chosen = matchTier(upperTier, options: optionValues)
            } else if manifest == nil {
                chosen = validPicked
            } else if let validPicked,
                      let exact = optionValues.first(where: { $0.caseInsensitiveCompare(validPicked) == .orderedSame }) {
                chosen = exact
            } else {
                // Best-effort top tier: prefer first option listed by manifest (matches Android AddonClient.kt:251)
                chosen = optionValues.first
            }

            setParam("quality", chosen ?? normalizedTier)
        }

        let atmosSetting = declared.first { $0.id.lowercased() == "atmos" }
        let atmosOffWords: Set<String> = ["false", "off", "never", "no", "none", "stereo", "0"]
        if !dolbyAtmos {
            if let atmosSetting {
                let opts = atmosSetting.options.map(\.value)
                let defaultLower = atmosSetting.defaultValue?.lowercased() ?? ""
                let offOpt = opts.first { atmosOffWords.contains($0.lowercased()) }
                    ?? (atmosOffWords.contains(defaultLower) ? atmosSetting.defaultValue : nil)
                    ?? ((defaultLower == "true" || atmosSetting.type?.lowercased() == "boolean") ? "false" : "never")
                setParam("atmos", offOpt)
            } else {
                params.removeValue(forKey: "atmos")
                orderedKeys.removeAll { $0 == "atmos" }
            }
        } else if let atmosSetting {
            let current = params["atmos"]
            if current == nil || atmosOffWords.contains(current?.lowercased() ?? "") {
                let opts = atmosSetting.options.map(\.value)
                let onOpt = opts.first { $0.caseInsensitiveCompare("auto") == .orderedSame }
                    ?? opts.first { !atmosOffWords.contains($0.lowercased()) }
                    ?? (current?.lowercased() == "false" ? "true" : "auto")
                setParam("atmos", onOpt)
            }
        } else {
            setParam("atmos", "auto")
        }

        return orderedKeys.compactMap { key in
            guard let val = params[key] else { return nil }
            return (key, val)
        }
    }

    private static func matchTier(_ tier: String, options: [String]) -> String? {
        guard !options.isEmpty else { return nil }
        if let exact = options.first(where: { $0.caseInsensitiveCompare(tier) == .orderedSame }) {
            return exact
        }
        let wanted: [String]
        switch tier.uppercased() {
        case "ATMOS":
            wanted = ["atmos", "dolby", "spatial", "immersive"]
        case "LOW":
            wanted = ["low", "standard", "normal", "96", "128", "aac"]
        default:
            wanted = ["high", "320", "mp3", "aac", "medium"]
        }
        return options.first { opt in
            let lower = opt.lowercased()
            return wanted.contains { lower.contains($0) }
        } ?? options.first
    }

    // MARK: - Codec & Format Helpers

    private static func makeCandidate(from track: AddonTrack) -> TrackMatcher.Candidate {
        TrackMatcher.Candidate(
            id: track.id,
            title: track.title,
            artist: track.artist ?? "",
            albumName: track.album,
            durationSeconds: track.duration.flatMap {
                ($0.isFinite && $0 > 0) ? ReChordSafeMath.safeRoundedInt($0, min: 0, max: 86_400 * 7) : nil
            },
            isLossless: track.isLossless,
            isHiRes: track.isHiRes
        )
    }

    /// Infers codec strictly from explicit codec/container/MIME/extension signals — never from requested quality tier,
    /// and never defaults unknown streams to `"FLAC"`.
    static func inferCodecName(codec: String?, mimeType: String?, url: URL?) -> String? {
        let candidates = [codec, mimeType, url?.pathExtension]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        for raw in candidates {
            if raw.contains("flac") { return "FLAC" }
            if raw.contains("alac") { return "ALAC" }
            if raw.contains("wav") || raw.contains("pcm") { return "WAV" }
            if raw.contains("aiff") || raw.contains("aif") { return "AIFF" }
            if raw.contains("dsd") || raw.contains("dsf") || raw.contains("dff") { return "DSD" }
            if raw.contains("ec-3") || raw.contains("eac3") || raw.contains("atmos") || raw.contains("ac-4") { return "EAC3" }
            if raw.contains("ac-3") || raw.contains("ac3") { return "AC3" }
            if raw.contains("opus") { return "OPUS" }
            if raw.contains("mp3") || raw.contains("mpeg") { return "MP3" }
            if raw.contains("aac") || raw.contains("mp4a") || raw.contains("mp4") || raw.contains("m4a") { return "AAC" }
            if raw.contains("ogg") || raw.contains("vorbis") { return "OGG" }
        }
        return nil
    }

    private static func isLosslessCodec(_ codec: String) -> Bool {
        let lower = codec.lowercased()
        return ["flac", "alac", "wav", "aiff", "pcm", "dsd"].contains { lower.contains($0) }
    }

    private static func defaultMimeType(forCodec codec: String) -> String {
        switch codec.uppercased() {
        case "FLAC": return "audio/flac"
        case "WAV": return "audio/wav"
        case "AIFF": return "audio/aiff"
        case "MP3": return "audio/mpeg"
        case "OPUS": return "audio/opus"
        case "OGG": return "audio/ogg"
        default: return "audio/mp4"
        }
    }

    // MARK: - Rate-Limit Aware HTTP GET

    static var userAgent: String { ReChordVersion.userAgent }

    private func getJSON<T: Decodable>(url: URL) async throws -> T {
        if Date() < quietUntil {
            throw AddonError.rateLimited
        }
        guard await isURLAllowedWithDNS(url) else {
            throw AddonError.invalidBaseURL
        }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")

        let (data, response) = try await readBoundedBytes(for: request, maxBytes: Self.maxJSONResponseBytes, truncateAtLimit: false)
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 429 {
                let retryAfter = (http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)) ?? 15.0
                quietUntil = Date().addingTimeInterval(min(120, max(5, retryAfter)))
                throw AddonError.rateLimited
            }
            guard (200...299).contains(http.statusCode) else {
                throw AddonError.httpStatus(http.statusCode)
            }
        }
        return try JSONDecoder().decode(T.self, from: data)
    }
}
