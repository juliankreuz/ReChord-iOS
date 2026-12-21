// ReChordNetwork — Open HTTP Addon protocol client (/manifest.json, /search, /stream/<id>).
// Mirrors Android ReChord's AddonClient & AddonSource: lenient decoding for real-world addon servers,
// inline streamURL fast path, settings & metadata params, TrackMatcher integration, TTL caching,
// and per-addon 429 rate-limit quiet windows.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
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

public struct AddonSetting: Decodable, Sendable, Equatable {
    public let id: String
    public let type: String?
    public let label: String?
    public let defaultValue: String?

    enum CodingKeys: String, CodingKey {
        case id, key, type, label, name
        case defaultValue = "default"
    }

    public init(id: String, type: String? = nil, label: String? = nil, defaultValue: String? = nil) {
        self.id = id
        self.type = type
        self.label = label
        self.defaultValue = defaultValue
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
                return Int(d.rounded())
            } else if let s = try? c.decode(String.self, forKey: key),
                      let d = Double(s.trimmingCharacters(in: .whitespacesAndNewlines)), d.isFinite {
                return Int(d.rounded())
            }
        }
        return nil
    }

    static func decodeDuration<K: CodingKey>(_ c: KeyedDecodingContainer<K>, key: K) -> Double? {
        if let d = try? c.decode(Double.self, forKey: key), d.isFinite, d > 0 {
            return d > 10_000 ? d / 1000.0 : d
        }
        if let i = try? c.decode(Int.self, forKey: key), i > 0 {
            return i > 10_000 ? Double(i) / 1000.0 : Double(i)
        }
        if let s = try? c.decode(String.self, forKey: key) {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if let d = Double(trimmed), d.isFinite, d > 0 {
                return d > 10_000 ? d / 1000.0 : d
            }
            let parts = trimmed.split(separator: ":").compactMap { Double($0) }
            if parts.count == 2 {
                return parts[0] * 60 + parts[1]
            } else if parts.count == 3 {
                return parts[0] * 3600 + parts[1] * 60 + parts[2]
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

/// Actor-isolated client for one Open HTTP Add-on server.
public actor AddonClient {
    public let baseURL: String
    private let preferredQuality: String?
    private let session: URLSession
    private var cachedManifest: AddonManifest?
    private var quietUntil: Date = .distantPast
    private var searchCache: [String: (expiresAt: Date, tracks: [AddonTrack])] = [:]

    public init(baseURL: String, preferredQuality: String? = nil, session: URLSession? = nil) {
        self.baseURL = Self.normalizeBaseURL(baseURL)
        self.preferredQuality = preferredQuality
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 8
            config.timeoutIntervalForResource = 12
            self.session = URLSession(configuration: config)
        }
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
        var items = [
            URLQueryItem(name: "q", value: trimmed),
            URLQueryItem(name: "quality", value: effectiveQuality),
        ]
        if manifest?.searchMetadata == true {
            if let title, !title.isEmpty {
                items.append(URLQueryItem(name: "title", value: title))
            }
            if let artist, !artist.isEmpty {
                items.append(URLQueryItem(name: "artist", value: artist))
            }
        }
        for setting in manifest?.settings ?? [] {
            if !setting.id.isEmpty, let def = setting.defaultValue, !def.isEmpty,
               !items.contains(where: { $0.name == setting.id }) {
                items.append(URLQueryItem(name: setting.id, value: def))
            }
        }
        components.queryItems = items
        guard let url = components.url else { throw AddonError.invalidBaseURL }

        let response: AddonSearchResponse = try await getJSON(url: url)
        searchCache[cacheKey] = (Date().addingTimeInterval(60), response.tracks)
        return response.tracks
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
                codecName: Self.inferCodecName(codec: track.format, quality: track.quality, mimeType: nil, url: track.streamURL.flatMap(URL.init(string:))),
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
        let manifest = try? await fetchManifest(forceRefresh: false)
        guard let encodedId = trackId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              var components = URLComponents(string: "\(baseURL)/stream/\(encodedId)") else {
            throw AddonError.invalidBaseURL
        }
        let effectiveQuality = preferredQuality ?? tier
        var items = [URLQueryItem(name: "quality", value: effectiveQuality)]
        for setting in manifest?.settings ?? [] {
            if !setting.id.isEmpty, let def = setting.defaultValue, !def.isEmpty,
               !items.contains(where: { $0.name == setting.id }) {
                items.append(URLQueryItem(name: setting.id, value: def))
            }
        }
        components.queryItems = items
        guard let url = components.url else { throw AddonError.invalidBaseURL }

        let response: AddonStreamResponse = try await getJSON(url: url)
        if let err = response.error, !err.isEmpty {
            throw AddonError.serverError(err)
        }
        if response.encrypted {
            throw AddonError.encryptedStream
        }
        guard let urlStr = response.url, let streamURL = URL(string: urlStr),
              let scheme = streamURL.scheme?.lowercased(), (scheme == "http" || scheme == "https") else {
            throw AddonError.invalidBaseURL
        }

        let codecName = Self.inferCodecName(
            codec: response.codec ?? response.container,
            quality: response.quality ?? effectiveQuality,
            mimeType: response.mimeType,
            url: streamURL
        )
        let isLossless = Self.isLosslessCodec(codecName)
        let bitDepth = response.bitDepth ?? (isLossless ? (Self.inferBitDepth(quality: response.quality ?? effectiveQuality)) : nil)
        let sampleRate = response.sampleRate ?? (isLossless ? 44_100 : 48_000)
        let bitrate = response.bitrateKbps ?? (isLossless ? 1411 : 320)

        return ResolvedStream(
            url: streamURL,
            headers: response.headers ?? [:],
            mimeType: response.mimeType ?? (isLossless ? "audio/flac" : "audio/mp4"),
            codecName: codecName,
            bitrateKbps: bitrate,
            sampleRateHz: sampleRate,
            bitDepth: bitDepth,
            sourceKind: .addon,
            sourceName: addonName ?? manifest?.name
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
               let scheme = inlineURL.scheme?.lowercased(),
               (scheme == "http" || scheme == "https") {
                let codec = Self.inferCodecName(codec: track.format, quality: track.quality ?? tier, mimeType: nil, url: inlineURL)
                let lossless = Self.isLosslessCodec(codec)
                return ResolvedStream(
                    url: inlineURL,
                    headers: [:],
                    mimeType: lossless ? "audio/flac" : "audio/mp4",
                    codecName: codec,
                    bitrateKbps: track.bitrateKbps ?? (lossless ? 1411 : 320),
                    sampleRateHz: track.sampleRate ?? (lossless ? 44_100 : 48_000),
                    bitDepth: track.bitDepth ?? (lossless ? Self.inferBitDepth(quality: track.quality ?? tier) : nil),
                    sourceKind: .addon,
                    sourceName: addonName
                )
            }

            // Standard path: /stream/{id}
            if let resolved = try? await resolveStream(trackId: track.id, tier: tier, addonName: addonName) {
                return resolved
            }
        }
        return nil
    }

    // MARK: - Codec & Format Helpers

    private static func makeCandidate(from track: AddonTrack) -> TrackMatcher.Candidate {
        TrackMatcher.Candidate(
            id: track.id,
            title: track.title,
            artist: track.artist ?? "",
            albumName: track.album,
            durationSeconds: track.duration.map { Int($0.rounded()) },
            isLossless: track.isLossless,
            isHiRes: track.isHiRes
        )
    }

    static func inferCodecName(codec: String?, quality: String?, mimeType: String?, url: URL?) -> String {
        let candidates = [codec, mimeType, url?.pathExtension, quality]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        for raw in candidates {
            if raw.contains("flac") { return "FLAC" }
            if raw.contains("alac") { return "ALAC" }
            if raw.contains("wav") || raw.contains("pcm") { return "WAV" }
            if raw.contains("aiff") { return "AIFF" }
            if raw.contains("dsd") || raw.contains("dsf") { return "DSD" }
            if raw.contains("ec-3") || raw.contains("eac3") || raw.contains("atmos") { return "ATMOS" }
            if raw.contains("opus") { return "OPUS" }
            if raw.contains("mp3") || raw.contains("mpeg") { return "MP3" }
            if raw.contains("aac") || raw.contains("mp4a") || raw.contains("m4a") { return "AAC" }
            if raw.contains("ogg") || raw.contains("vorbis") { return "OGG" }
            if raw.contains("lossless") || raw.contains("hi_res") || raw.contains("hires") { return "FLAC" }
        }
        return "FLAC"
    }

    private static func isLosslessCodec(_ codec: String) -> Bool {
        let lower = codec.lowercased()
        return ["flac", "alac", "wav", "aiff", "pcm", "dsd"].contains { lower.contains($0) }
    }

    private static func inferBitDepth(quality: String?) -> Int {
        let q = (quality ?? "").lowercased()
        if q.contains("24") || q.contains("hi_res") || q.contains("hires") || q.contains("hi-res") {
            return 24
        }
        return 16
    }

    // MARK: - Rate-Limit Aware HTTP GET

    private func getJSON<T: Decodable>(url: URL) async throws -> T {
        if Date() < quietUntil {
            throw AddonError.rateLimited
        }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("ReChord-iOS/1.0", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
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
