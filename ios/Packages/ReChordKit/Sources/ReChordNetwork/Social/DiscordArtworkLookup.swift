// ReChordNetwork — Online album artwork catalog lookup for Discord Rich Presence.
// Aligned 1:1 with Android DiscordArtworkLookup.kt (Apple Music / Deezer / YouTube Music fallback).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import ReChordCore

/// Resolves HTTPS album cover URLs for local, SMB, WebDAV, Jellyfin, or downloaded tracks
/// whose artwork URI Discord's media proxy cannot fetch directly.
public actor DiscordArtworkLookup {
    public static let shared = DiscordArtworkLookup()

    private static let sourceTimeoutSeconds: TimeInterval = 4.0
    private static let transientBackoffSeconds: TimeInterval = 45.0
    private static let artSizePx = 500
    private static let maxResponseBytes = 256 * 1024
    private static let maxCacheEntries = 128
    private static let maxBackoffEntries = 64
    private static let missSentinel = ""

    private static let genericAlbums: Set<String> = [
        "unknown", "unknown album", "<unknown>", "null",
        "downloads", "download", "music", "audio", "local", "single", "singles",
    ]
    private static let genericArtists: Set<String> = [
        "unknown", "unknown artist", "<unknown>", "various artists", "various", "null",
    ]

    private enum LookupOutcome {
        case hit(String)
        case miss
        case transientError
    }

    private let session: URLSession
    private var cache: [String: String] = [:]
    private var cacheOrder: [String] = []
    private var transientBackoffUntil: [String: Date] = [:]

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.httpShouldSetCookies = false
            cfg.httpCookieStorage = nil
            cfg.urlCache = nil
            cfg.timeoutIntervalForRequest = Self.sourceTimeoutSeconds
            cfg.timeoutIntervalForResource = Self.sourceTimeoutSeconds + 1.0
            self.session = URLSession(configuration: cfg)
        }
    }

    public func trimMemory() {
        cache.removeAll()
        cacheOrder.removeAll()
        transientBackoffUntil.removeAll()
    }

    public func clearTransientBackoff() {
        transientBackoffUntil.removeAll()
    }

    /// Resolves an HTTPS album artwork URL for `song` from `source`, or `nil` when disabled, offline,
    /// or no confident catalog match is found.
    public func resolve(
        song: Song,
        source: DiscordArtworkSource,
        localOnly: Bool = false
    ) async -> String? {
        guard source != .off else { return nil }

        let artist = Self.cleanArtist(song.artist)
        let album = Self.cleanAlbum(song.albumName)
        let title = Self.cleanTitle(song.title)
        guard !artist.isEmpty || !album.isEmpty || !title.isEmpty else { return nil }

        let key = Self.cacheKey(source: source, artist: artist, album: album, title: title, localOnly: localOnly)
        if let cached = readCache(key) {
            return cached.isEmpty ? nil : cached
        }
        let now = Date()
        if let backoffUntil = transientBackoffUntil[key], now < backoffUntil {
            return nil
        }

        let order: [DiscordArtworkSource]
        switch source {
        case .auto:
            order = localOnly ? [.appleMusic, .deezer] : [.appleMusic, .deezer, .youtubeMusic]
        default:
            order = [source]
        }

        var hadTransientError = false
        let useAlbum = !album.isEmpty
        let query = Self.buildQuery(artist: artist, album: album, title: title)
        let (primaryHit, primaryTransient) = await runProviders(
            order: order,
            query: query,
            albumMode: useAlbum,
            artist: artist,
            album: album,
            title: title
        )
        if let primaryHit {
            writeCache(key, value: primaryHit)
            return primaryHit
        }
        hadTransientError = hadTransientError || primaryTransient

        if useAlbum && !title.isEmpty && Self.normalize(title) != Self.normalize(album) {
            let trackQuery = Self.buildQuery(artist: artist, album: "", title: title)
            let (trackHit, trackTransient) = await runProviders(
                order: order,
                query: trackQuery,
                albumMode: false,
                artist: artist,
                album: "",
                title: title
            )
            if let trackHit {
                writeCache(key, value: trackHit)
                return trackHit
            }
            hadTransientError = hadTransientError || trackTransient
        }

        if DiscordRPCFormatter.isYouTubeVideoId(song.videoId),
           (source == .auto || source == .youtubeMusic) {
            let ytFallback = "https://i.ytimg.com/vi/\(song.videoId)/hqdefault.jpg"
            if !hadTransientError {
                writeCache(key, value: ytFallback)
            }
            return ytFallback
        }

        if hadTransientError {
            recordTransientBackoff(key)
        } else {
            transientBackoffUntil.removeValue(forKey: key)
            writeCache(key, value: Self.missSentinel)
        }
        return nil
    }

    // MARK: - Provider Dispatch

    private func runProviders(
        order: [DiscordArtworkSource],
        query: String,
        albumMode: Bool,
        artist: String,
        album: String,
        title: String
    ) async -> (hit: String?, transientError: Bool) {
        var hadTransient = false
        for provider in order {
            let outcome: LookupOutcome
            switch provider {
            case .appleMusic:
                outcome = await lookupITunes(
                    query: query,
                    albumMode: albumMode,
                    targetArtist: artist,
                    targetAlbum: album,
                    targetTitle: title
                )
            case .deezer:
                outcome = await lookupDeezer(
                    query: query,
                    albumMode: albumMode,
                    targetArtist: artist,
                    targetAlbum: album,
                    targetTitle: title
                )
            case .youtubeMusic, .auto, .off:
                outcome = .miss
            }
            switch outcome {
            case .hit(let url) where Self.isSafeHTTPSURL(url):
                return (url, hadTransient)
            case .transientError:
                hadTransient = true
            case .hit, .miss:
                break
            }
        }
        return (nil, hadTransient)
    }

    private func lookupITunes(
        query: String,
        albumMode: Bool,
        targetArtist: String,
        targetAlbum: String,
        targetTitle: String
    ) async -> LookupOutcome {
        var comps = URLComponents(string: "https://itunes.apple.com/search")
        comps?.queryItems = [
            URLQueryItem(name: "term", value: query),
            URLQueryItem(name: "entity", value: albumMode ? "album" : "song"),
            URLQueryItem(name: "limit", value: "6"),
        ]
        guard let url = comps?.url,
              let data = await httpGetData(url: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = json["results"] as? [[String: Any]] else {
            return .transientError
        }
        for item in results {
            let candArtist = (item["artistName"] as? String) ?? ""
            let candAlbum = (item["collectionName"] as? String) ?? ""
            let candTrack = (item["trackName"] as? String) ?? ""
            guard Self.matchesCandidate(
                candArtist: candArtist,
                candAlbum: candAlbum,
                candTrack: candTrack,
                targetArtist: targetArtist,
                targetAlbum: targetAlbum,
                targetTitle: targetTitle
            ) else {
                continue
            }
            let rawURL = (item["artworkUrl100"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? (item["artworkUrl60"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            guard let rawURL else { continue }
            let upgraded = Self.upgradeITunesArtworkURL(rawURL, sizePx: Self.artSizePx)
            if Self.isSafeHTTPSURL(upgraded) {
                return .hit(upgraded)
            }
        }
        return .miss
    }

    private func lookupDeezer(
        query: String,
        albumMode: Bool,
        targetArtist: String,
        targetAlbum: String,
        targetTitle: String
    ) async -> LookupOutcome {
        let endpoint = albumMode ? "album" : "track"
        var comps = URLComponents(string: "https://api.deezer.com/search/\(endpoint)")
        comps?.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "limit", value: "6"),
        ]
        guard let url = comps?.url,
              let data = await httpGetData(url: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = json["data"] as? [[String: Any]] else {
            return .transientError
        }
        for row in rows {
            let albumObj = albumMode ? row : (row["album"] as? [String: Any])
            let candArtist = ((row["artist"] as? [String: Any])?["name"] as? String) ?? ""
            let candAlbum = albumMode
                ? ((row["title"] as? String) ?? "")
                : ((albumObj?["title"] as? String) ?? "")
            let candTrack = albumMode ? "" : ((row["title"] as? String) ?? "")
            guard Self.matchesCandidate(
                candArtist: candArtist,
                candAlbum: candAlbum,
                candTrack: candTrack,
                targetArtist: targetArtist,
                targetAlbum: targetAlbum,
                targetTitle: targetTitle
            ) else {
                continue
            }
            let urlStr = (albumObj?["cover_big"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? (albumObj?["cover_xl"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? (albumObj?["cover_medium"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            if let urlStr, Self.isSafeHTTPSURL(urlStr) {
                return .hit(urlStr)
            }
        }
        return .miss
    }

    private func httpGetData(url: URL) async -> Data? {
        var req = URLRequest(url: url)
        req.setValue(ReChordVersion.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  data.count <= Self.maxResponseBytes else {
                return nil
            }
            return data
        } catch {
            return nil
        }
    }

    // MARK: - Cache Helpers

    private func readCache(_ key: String) -> String? {
        guard let val = cache[key] else { return nil }
        if let idx = cacheOrder.firstIndex(of: key) {
            cacheOrder.remove(at: idx)
            cacheOrder.append(key)
        }
        return val
    }

    private func writeCache(_ key: String, value: String) {
        cache[key] = value
        if let idx = cacheOrder.firstIndex(of: key) {
            cacheOrder.remove(at: idx)
        }
        cacheOrder.append(key)
        while cacheOrder.count > Self.maxCacheEntries {
            let evicted = cacheOrder.removeFirst()
            cache.removeValue(forKey: evicted)
        }
    }

    private func recordTransientBackoff(_ key: String) {
        if transientBackoffUntil.count >= Self.maxBackoffEntries {
            let now = Date()
            transientBackoffUntil = transientBackoffUntil.filter { $0.value > now }
            if transientBackoffUntil.count >= Self.maxBackoffEntries,
               let oldest = transientBackoffUntil.min(by: { $0.value < $1.value })?.key {
                transientBackoffUntil.removeValue(forKey: oldest)
            }
        }
        transientBackoffUntil[key] = Date().addingTimeInterval(Self.transientBackoffSeconds)
    }

    // MARK: - Pure Normalization & Matching Helpers (Testable)

    public nonisolated static func cleanArtist(_ raw: String?) -> String {
        let stripped = stripFeatured(raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !genericArtists.contains(stripped.lowercased()) else { return "" }
        let first = stripped.split(separator: ";", maxSplits: 1).first
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        return genericArtists.contains(first.lowercased()) ? "" : first
    }

    public nonisolated static func cleanAlbum(_ raw: String?) -> String {
        let stripped = stripEdition(raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return genericAlbums.contains(stripped.lowercased()) ? "" : stripped
    }

    public nonisolated static func cleanTitle(_ raw: String?) -> String {
        stripEdition(stripFeatured(raw ?? "")).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public nonisolated static func buildQuery(artist: String, album: String, title: String) -> String {
        let primary = album.isEmpty ? title : album
        return [artist, primary].filter { !$0.isEmpty }.joined(separator: " ")
    }

    public nonisolated static func cacheKey(
        source: DiscordArtworkSource,
        artist: String,
        album: String,
        title: String,
        localOnly: Bool = false
    ) -> String {
        let scope = (source == .auto && localOnly) ? "auto_local" : source.rawValue
        return "\(scope)|\(normalize(artist))|\(normalize(album.isEmpty ? title : album))"
    }

    public nonisolated static func upgradeITunesArtworkURL(_ rawURL: String, sizePx: Int = 500) -> String {
        let pattern = #"/\d+x\d+bb\.(jpg|png|webp)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return rawURL
        }
        let range = NSRange(rawURL.startIndex..., in: rawURL)
        return regex.stringByReplacingMatches(in: rawURL, range: range, withTemplate: "/\(sizePx)x\(sizePx)bb.$1")
    }

    public nonisolated static func isSafeHTTPSURL(_ url: String?) -> Bool {
        guard let url, !url.isEmpty, url.hasPrefix("https://") else { return false }
        return !url.contains("\"") && !url.contains("\\") && !url.contains("\n") && !url.contains("\r")
    }

    public nonisolated static func matchesCandidate(
        candArtist: String,
        candAlbum: String,
        candTrack: String,
        targetArtist: String,
        targetAlbum: String,
        targetTitle: String
    ) -> Bool {
        if targetArtist.isEmpty {
            let normAlbum = normalize(targetAlbum)
            guard normAlbum.count >= 4 else { return false }
            return normalize(stripEdition(candAlbum)) == normAlbum
        }
        guard fuzzyMatch(candidate: candArtist, target: targetArtist) else { return false }
        if !targetAlbum.isEmpty {
            return fuzzyMatch(candidate: candAlbum, target: targetAlbum)
                || fuzzyMatch(candidate: candTrack, target: targetAlbum)
        }
        if !targetTitle.isEmpty {
            return fuzzyMatch(candidate: candTrack, target: targetTitle)
                || fuzzyMatch(candidate: candAlbum, target: targetTitle)
        }
        return false
    }

    private nonisolated static func fuzzyMatch(candidate: String, target: String) -> Bool {
        let normCand = normalize(stripFeatured(stripEdition(candidate)))
        let normTarget = normalize(target)
        guard !normCand.isEmpty, !normTarget.isEmpty else { return false }
        if normCand == normTarget { return true }
        if normTarget.count < 3 || normCand.count < 3 { return false }
        if containsWholePhrase(haystack: normCand, needle: normTarget)
            || (normCand.count * 4 >= normTarget.count * 3 && containsWholePhrase(haystack: normTarget, needle: normCand)) {
            return true
        }
        let targetTokens = Set(normTarget.split(separator: " ").filter { $0.count >= 2 })
        guard !targetTokens.isEmpty else { return false }
        let candTokens = Set(normCand.split(separator: " ").filter { $0.count >= 2 })
        let overlap = targetTokens.filter { candTokens.contains($0) }.count
        if targetTokens.count <= 2 {
            return overlap == targetTokens.count
        }
        return overlap * 4 >= targetTokens.count * 3
    }

    private nonisolated static func containsWholePhrase(haystack: String, needle: String) -> Bool {
        " \(haystack) ".contains(" \(needle) ")
    }

    public nonisolated static func normalize(_ raw: String) -> String {
        let lower = raw.lowercased()
        let cleaned = lower.unicodeScalars.map { scalar -> Character in
            (CharacterSet.alphanumerics.contains(scalar) || CharacterSet.whitespaces.contains(scalar))
                ? Character(scalar)
                : " "
        }
        return String(cleaned)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private nonisolated static func stripFeatured(_ raw: String) -> String {
        let pattern = #"\s*(?:[\(\[](?:feat\.?|ft\.?|featuring)\b[^\)\]]*[\)\]]|\b(?:feat\.?|ft\.?|featuring)\b.*$)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return raw
        }
        return regex.stringByReplacingMatches(in: raw, range: NSRange(raw.startIndex..., in: raw), withTemplate: "")
    }

    private nonisolated static func stripEdition(_ raw: String) -> String {
        let pattern = #"\s*[\(\[](?:deluxe|remaster(?:ed)?|expanded|special|anniversary|bonus|explicit|clean|standard|live|mono|stereo|single|ep|version|\d{4}\s*remaster)[^\)\]]*[\)\]]"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return raw
        }
        return regex.stringByReplacingMatches(in: raw, range: NSRange(raw.startIndex..., in: raw), withTemplate: "")
    }
}
