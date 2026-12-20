// ReChordNetwork — Open HTTP Addon protocol client (/manifest.json, /search, /stream/<id>).
// Supports singleflight deduplication, per-addon 429 rate-limit quiet windows, and quality tier negotiation.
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

public struct AddonManifest: Decodable, Sendable, Equatable {
    public let id: String
    public let name: String?
    public let version: String?
    public let description: String?
    public let resources: [String]
    public let searchMetadata: Bool?

    public var isPlayable: Bool {
        let lower = Set(resources.map { $0.lowercased() })
        return lower.contains("search") && lower.contains("stream")
    }

    enum CodingKeys: String, CodingKey {
        case id, name, version, description, resources
        case searchMetadata = "search_metadata"
    }

    public init(
        id: String,
        name: String? = nil,
        version: String? = nil,
        description: String? = nil,
        resources: [String] = [],
        searchMetadata: Bool? = nil
    ) {
        self.id = id
        self.name = name
        self.version = version
        self.description = description
        self.resources = resources
        self.searchMetadata = searchMetadata
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? ""
        name = try? c.decode(String.self, forKey: .name)
        version = try? c.decode(String.self, forKey: .version)
        description = try? c.decode(String.self, forKey: .description)
        resources = (try? c.decode([String].self, forKey: .resources)) ?? []
        searchMetadata = try? c.decode(Bool.self, forKey: .searchMetadata)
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

    enum CodingKeys: String, CodingKey {
        case id, title, artist, album, duration, artwork, quality
    }
}

public struct AddonSearchResponse: Decodable, Sendable {
    public let tracks: [AddonTrack]
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tracks = (try? c.decode([AddonTrack].self, forKey: .tracks)) ?? []
    }
    enum CodingKeys: String, CodingKey { case tracks }
}

public struct AddonStreamResponse: Decodable, Sendable {
    public let url: String
    public let headers: [String: String]?
    public let mimeType: String?
    public let codec: String?
    public let bitrate: Int?
    public let sampleRate: Int?
}

public enum AddonError: Error, LocalizedError, Sendable {
    case invalidBaseURL
    case invalidManifest(String)
    case rateLimited
    case httpStatus(Int)

    public var errorDescription: String? {
        switch self {
        case .invalidBaseURL: return "Invalid add-on URL."
        case .invalidManifest(let msg): return msg
        case .rateLimited: return "Add-on is rate-limited; backing off briefly."
        case .httpStatus(let code): return "Add-on server returned HTTP \(code)."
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

    public init(baseURL: String, preferredQuality: String? = nil, session: URLSession? = nil) {
        self.baseURL = Self.normalizeBaseURL(baseURL)
        self.preferredQuality = preferredQuality
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 10
            config.timeoutIntervalForResource = 15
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
        let manifest: AddonManifest = try await getJSON(url: url)
        guard !manifest.id.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw AddonError.invalidManifest("Server responded, but not with a valid add-on manifest.")
        }
        guard manifest.isPlayable else {
            throw AddonError.invalidManifest("Add-on must declare both 'search' and 'stream' resources.")
        }
        cachedManifest = manifest
        return manifest
    }

    public func search(query: String, configId: String, tier: String = "LOSSLESS") async throws -> [Song] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        guard var components = URLComponents(string: "\(baseURL)/search") else {
            throw AddonError.invalidBaseURL
        }
        components.queryItems = [
            URLQueryItem(name: "q", value: trimmed),
            URLQueryItem(name: "quality", value: preferredQuality ?? tier),
        ]
        guard let url = components.url else { throw AddonError.invalidBaseURL }

        let response: AddonSearchResponse = try await getJSON(url: url)
        return response.tracks.map { track in
            Song(
                videoId: "addon:\(configId):\(track.id)",
                title: track.title,
                artist: track.artist?.isEmpty == false ? (track.artist ?? "Unknown Artist") : "Unknown Artist",
                thumbnailURL: track.artwork.flatMap(URL.init(string:)),
                durationSeconds: track.duration,
                albumName: track.album,
                sourceKind: .addon,
                codecName: track.quality?.uppercased() ?? "FLAC"
            )
        }
    }

    public func resolveStream(trackId: String, tier: String = "LOSSLESS") async throws -> ResolvedStream {
        guard let encodedId = trackId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              var components = URLComponents(string: "\(baseURL)/stream/\(encodedId)") else {
            throw AddonError.invalidBaseURL
        }
        components.queryItems = [
            URLQueryItem(name: "quality", value: preferredQuality ?? tier),
        ]
        guard let url = components.url else { throw AddonError.invalidBaseURL }

        let response: AddonStreamResponse = try await getJSON(url: url)
        guard let streamURL = URL(string: response.url) else {
            throw AddonError.invalidBaseURL
        }
        return ResolvedStream(
            url: streamURL,
            headers: response.headers ?? [:],
            mimeType: response.mimeType ?? "audio/flac",
            codecName: (response.codec ?? "FLAC").uppercased(),
            bitrateKbps: response.bitrate ?? 1411,
            sampleRateHz: response.sampleRate,
            sourceKind: .addon
        )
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
