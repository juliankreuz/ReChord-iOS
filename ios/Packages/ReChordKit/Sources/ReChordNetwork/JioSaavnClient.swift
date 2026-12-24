// ReChordNetwork — Native JioSaavn 320 kbps catalog search & CommonCrypto DES/ECB URL decryption.
// Exact parity with app/src/main/java/com/music/bitchord/data/jiosaavn/JioSaavnService.kt.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import CommonCrypto
import Foundation
import ReChordCore

public struct SaavnStream: Sendable, Equatable {
    public let url: URL
    public let kbps: Int?

    public init(url: URL, kbps: Int?) {
        self.url = url
        self.kbps = kbps
    }
}

public actor JioSaavnClient {
    public static let shared = JioSaavnClient()
    public static let minimumUsableKbps = 96

    private static let baseURLString = "https://www.jiosaavn.com/api.php"
    private static let desKeyBytes: [UInt8] = Array("38346591".utf8)
    private static let renditionRegex = try? NSRegularExpression(
        pattern: "_(48|96|160|320)\\.(mp4|aac|mp3)(?=[?#]|$)",
        options: [.caseInsensitive]
    )

    private let session: URLSession

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.httpShouldSetCookies = false
            config.httpCookieStorage = nil
            config.httpCookieAcceptPolicy = .never
            config.urlCache = nil
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.timeoutIntervalForRequest = 6
            config.timeoutIntervalForResource = 10
            self.session = URLSession(configuration: config)
        }
    }

    // MARK: - Search & Stream

    public func searchSongs(query: String, limit: Int = 10) async -> [Song] {
        guard limit > 0, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        let items: [URLQueryItem] = [
            URLQueryItem(name: "__call", value: "search.getResults"),
            URLQueryItem(name: "_format", value: "json"),
            URLQueryItem(name: "_marker", value: "0"),
            URLQueryItem(name: "api_version", value: "4"),
            URLQueryItem(name: "ctx", value: "android"),
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "p", value: "1"),
            URLQueryItem(name: "n", value: String(max(1, limit))),
        ]
        guard let data = await fetchAPI(queryItems: items),
              let decoded = try? JSONDecoder().decode(RawSearchResponse.self, from: data) else {
            return []
        }

        // Prioritize explicit recordings ahead of clean duplicates
        let prioritized = decoded.results.sorted { $0.isExplicit && !$1.isExplicit }
        return prioritized.prefix(limit).map { raw in
            let cleanTitle = Self.unescapeHTML(raw.title)
            let artists = raw.moreInfo.artistMap.primaryArtists
                .map { Self.unescapeHTML($0.name) }
                .filter { !$0.isEmpty }
            let artistName = artists.isEmpty ? "Unknown Artist" : artists.joined(separator: ", ")
            let album = Self.unescapeHTML(raw.moreInfo.album)
            let highResThumb = raw.image
                .replacingOccurrences(of: "150x150", with: "500x500")
                .replacingOccurrences(of: "50x50", with: "500x500")
                .replacingOccurrences(of: "http://", with: "https://")

            return Song(
                videoId: "saavn:\(raw.id)",
                title: cleanTitle,
                artist: artistName,
                thumbnailURL: URL(string: highResThumb),
                durationSeconds: Double(raw.moreInfo.duration),
                albumName: album.isEmpty ? nil : album,
                isExplicit: raw.isExplicit,
                sourceKind: .jiosaavn,
                codecName: "AAC",
                bitrateKbps: raw.moreInfo.supports320 ? 320 : 160
            )
        }
    }

    public func resolveStream(saavnSongId: String) async -> ResolvedStream? {
        let cleanId = saavnSongId.hasPrefix("saavn:") ? String(saavnSongId.dropFirst(6)) : saavnSongId
        let items: [URLQueryItem] = [
            URLQueryItem(name: "__call", value: "song.getDetails"),
            URLQueryItem(name: "_format", value: "json"),
            URLQueryItem(name: "_marker", value: "0"),
            URLQueryItem(name: "api_version", value: "4"),
            URLQueryItem(name: "ctx", value: "android"),
            URLQueryItem(name: "pids", value: cleanId),
        ]
        guard let data = await fetchAPI(queryItems: items),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        let songDict: [String: Any]?
        if let exact = root[cleanId] as? [String: Any] {
            songDict = exact
        } else if let songsArr = root["songs"] as? [[String: Any]], let first = songsArr.first {
            songDict = first
        } else {
            songDict = root.keys.sorted().compactMap { root[$0] as? [String: Any] }.first
        }
        guard let songDict,
              let songData = try? JSONSerialization.data(withJSONObject: songDict),
              let raw = try? JSONDecoder().decode(RawSongItem.self, from: songData) else {
            return nil
        }

        guard let decrypted = Self.decryptMediaURL(raw.moreInfo.encryptedMediaUrl),
              let best = Self.selectBestStream(decryptedURL: decrypted, supports320: raw.moreInfo.supports320) else {
            return nil
        }
        if let kbps = best.kbps, kbps <= Self.minimumUsableKbps {
            return nil
        }

        return ResolvedStream(
            url: best.url,
            headers: [:],
            mimeType: "audio/mp4",
            codecName: "AAC",
            bitrateKbps: best.kbps ?? 320,
            sourceKind: .jiosaavn
        )
    }

    // MARK: - Pure Crypto & Rendition Selection (Unit-Tested)

    /// Decrypts JioSaavn's Base64 DES/ECB/PKCS5Padding encrypted media URL using Apple CommonCrypto.
    public static func decryptMediaURL(_ encryptedBase64: String) -> String? {
        let trimmed = encryptedBase64.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let cipherData = Data(base64Encoded: trimmed) else { return nil }

        let outCapacity = cipherData.count + kCCBlockSizeDES
        var outBytes = [UInt8](repeating: 0, count: outCapacity)
        var outLength: Int = 0

        let status = cipherData.withUnsafeBytes { cipherPtr in
            CCCrypt(
                CCOperation(kCCDecrypt),
                CCAlgorithm(kCCAlgorithmDES),
                CCOptions(kCCOptionECBMode | kCCOptionPKCS7Padding),
                desKeyBytes,
                kCCKeySizeDES,
                nil,
                cipherPtr.baseAddress,
                cipherData.count,
                &outBytes,
                outCapacity,
                &outLength
            )
        }
        guard status == kCCSuccess, outLength > 0 else { return nil }
        return String(bytes: outBytes.prefix(outLength), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Selects the highest JioSaavn rendition without losing query parameters or falsely promoting non-320 tracks.
    public static func selectBestStream(decryptedURL: String, supports320: Bool) -> SaavnStream? {
        let trimmed = decryptedURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let originalURL = URL(string: trimmed),
              let scheme = originalURL.scheme?.lowercased(),
              (scheme == "https" || scheme == "http"),
              let host = originalURL.host,
              !host.isEmpty else { return nil }
        guard let regex = renditionRegex else { return SaavnStream(url: originalURL, kbps: nil) }

        let nsRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        guard let match = regex.firstMatch(in: trimmed, range: nsRange),
              let fullRange = Range(match.range, in: trimmed),
              let kbpsRange = Range(match.range(at: 1), in: trimmed),
              let extRange = Range(match.range(at: 2), in: trimmed),
              let offeredKbps = Int(trimmed[kbpsRange]) else {
            return SaavnStream(url: originalURL, kbps: nil)
        }

        if !supports320 {
            return SaavnStream(url: originalURL, kbps: offeredKbps)
        }

        let ext = String(trimmed[extRange])
        var upgraded = trimmed
        upgraded.replaceSubrange(fullRange, with: "_320.\(ext)")
        guard let upgradedURL = URL(string: upgraded) else {
            return SaavnStream(url: originalURL, kbps: offeredKbps)
        }
        return SaavnStream(url: upgradedURL, kbps: 320)
    }

    public static func unescapeHTML(_ raw: String) -> String {
        raw.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#039;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - HTTP Plumbing

    private func fetchAPI(queryItems: [URLQueryItem]) async -> Data? {
        guard var components = URLComponents(string: Self.baseURLString) else { return nil }
        components.queryItems = queryItems
        guard let url = components.url else { return nil }

        var req = URLRequest(url: url)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(PlayerClientProfile.webUserAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("49.36.0.1", forHTTPHeaderField: "X-Forwarded-For")
        req.setValue("49.36.0.1", forHTTPHeaderField: "X-Real-IP")
        req.setValue("en-IN,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        req.setValue("explicit_content=1", forHTTPHeaderField: "Cookie")

        guard let (data, response) = try? await session.data(for: req),
              let http = response as? HTTPURLResponse,
              http.statusCode == 200 else {
            return nil
        }
        return data
    }

    // MARK: - Raw Codable Models

    private struct RawArtistItem: Decodable {
        let name: String
    }

    private struct RawArtistMap: Decodable {
        let primaryArtists: [RawArtistItem]
        enum CodingKeys: String, CodingKey { case primaryArtists = "primary_artists" }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            primaryArtists = (try? c.decode([RawArtistItem].self, forKey: .primaryArtists)) ?? []
        }
        init() { primaryArtists = [] }
    }

    private struct RawMoreInfo: Decodable {
        let album: String
        let encryptedMediaUrl: String
        let duration: String
        let has320: String
        let artistMap: RawArtistMap

        var supports320: Bool { has320.lowercased() == "true" }

        enum CodingKeys: String, CodingKey {
            case album
            case encryptedMediaUrl = "encrypted_media_url"
            case duration
            case has320 = "320kbps"
            case artistMap
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            album = (try? c.decode(String.self, forKey: .album)) ?? ""
            encryptedMediaUrl = (try? c.decode(String.self, forKey: .encryptedMediaUrl)) ?? ""
            duration = (try? c.decode(String.self, forKey: .duration)) ?? ""
            has320 = (try? c.decode(String.self, forKey: .has320)) ?? ""
            artistMap = (try? c.decode(RawArtistMap.self, forKey: .artistMap)) ?? RawArtistMap()
        }

        init() {
            album = ""; encryptedMediaUrl = ""; duration = ""; has320 = ""; artistMap = RawArtistMap()
        }
    }

    private struct RawSongItem: Decodable {
        let id: String
        let title: String
        let image: String
        let explicitContent: String
        let moreInfo: RawMoreInfo

        var isExplicit: Bool {
            explicitContent == "1" || explicitContent.lowercased() == "true"
        }

        enum CodingKeys: String, CodingKey {
            case id, title, image
            case explicitContent = "explicit_content"
            case moreInfo = "more_info"
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = (try? c.decode(String.self, forKey: .id)) ?? ""
            title = (try? c.decode(String.self, forKey: .title)) ?? ""
            image = (try? c.decode(String.self, forKey: .image)) ?? ""
            explicitContent = (try? c.decode(String.self, forKey: .explicitContent)) ?? ""
            moreInfo = (try? c.decode(RawMoreInfo.self, forKey: .moreInfo)) ?? RawMoreInfo()
        }
    }

    private struct RawSearchResponse: Decodable {
        let results: [RawSongItem]
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            results = (try? c.decode([RawSongItem].self, forKey: .results)) ?? []
        }
        enum CodingKeys: String, CodingKey { case results }
    }
}
