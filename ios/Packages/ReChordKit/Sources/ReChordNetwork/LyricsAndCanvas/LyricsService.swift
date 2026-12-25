// ReChordNetwork — Multi-provider Synced Lyrics engine (Local .lrc, BetterLyrics TTML, LyricsPlus, SimpMusic, LRCLIB).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Observation
import ReChordCore
import Synchronization

/// Actor-isolated multi-provider synced lyrics fetcher with caching and per-song offset persistence.
public actor LyricsService {
    public static let shared = LyricsService()

    private let session: URLSession
    private var cache: [String: LyricsResult] = [:]
    private var cacheOrder: [String] = []
    private var negativeCache: [String: Date] = [:]
    private var inFlight: [String: Task<LyricsResult?, Never>] = [:]
    private var cacheGeneration: UInt64 = 0
    private static let maxCacheEntries = 128
    private static let negativeCacheTTLSeconds: TimeInterval = 600
    private var lastGoodLyricsPlusHost: String?

    private static let lyricsPlusMirrors = [
        "https://lyricsplus.prjktla.my.id",
        "https://lyricsplus.binimum.org",
    ]
    private static let betterLyricsBase = "https://lyrics-api.boidu.dev/getLyrics"
    private static let simpMusicMirrors = [
        "https://api-lyrics.simpmusic.org/v1/",
        "https://musicfy-yt-music-server.onrender.com/v1/",
    ]
    private static let lrcLibBase = "https://lrclib.net/api"
    private static let offsetDefaultsPrefix = "rechord.lyrics.offset."

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.httpShouldSetCookies = false
            config.httpCookieStorage = nil
            config.urlCache = nil
            config.timeoutIntervalForRequest = 7
            config.timeoutIntervalForResource = 12
            config.httpAdditionalHeaders = [
                "User-Agent": "ReChord/1.0 (iOS)",
                "Accept": "application/json, text/plain, application/xml, */*",
            ]
            self.session = URLSession(configuration: config)
        }
    }

    /// Computes a stable identity key for lyrics caching, offset persistence, and romanization,
    /// avoiding ephemeral per-queue-entry UUIDs (`Song.queueEntryId`).
    public nonisolated static func stableSongKey(for song: Song) -> String {
        let vid = song.videoId.trimmingCharacters(in: .whitespacesAndNewlines)
        if !vid.isEmpty {
            return vid
        }
        if let localURL = song.localURL {
            return "local:\(localURL.standardizedFileURL.path)"
        }
        let title = song.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let artist = song.artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "meta:\(title)|\(artist)"
    }

    // MARK: - Per-Song Timing Offset Persistence

    public nonisolated static func savedOffsetMs(forSongId songId: String) -> Int64 {
        AppSettings.clampLyricsOffsetMs(Int64(UserDefaults.standard.integer(forKey: offsetDefaultsPrefix + songId)))
    }

    public nonisolated static func saveOffsetMs(_ offsetMs: Int64, forSongId songId: String) {
        let clamped = max(-5_000, min(5_000, offsetMs))
        if clamped == 0 {
            UserDefaults.standard.removeObject(forKey: offsetDefaultsPrefix + songId)
        } else {
            UserDefaults.standard.set(Int(clamped), forKey: offsetDefaultsPrefix + songId)
        }
    }

    // MARK: - Fetch Pipeline

    public func lyrics(
        for song: Song,
        provider: LyricsProviderKind = .auto,
        allowNetwork: Bool = true
    ) async -> LyricsResult? {
        let stableKey = Self.stableSongKey(for: song)
        let cacheKey = "\(stableKey)#\(provider.rawValue)#\(allowNetwork ? "net" : "local")"
        if let cached = cache[cacheKey] {
            if let idx = cacheOrder.firstIndex(of: cacheKey) {
                cacheOrder.remove(at: idx)
            }
            cacheOrder.append(cacheKey)
            return cached
        }
        if let missedAt = negativeCache[cacheKey] {
            if Date().timeIntervalSince(missedAt) < Self.negativeCacheTTLSeconds {
                return nil
            }
            negativeCache.removeValue(forKey: cacheKey)
        }
        if let existingTask = inFlight[cacheKey] {
            return await existingTask.value
        }

        let gen = cacheGeneration
        let task = Task<LyricsResult?, Never> {
            await self.performFetch(for: song, stableKey: stableKey, provider: provider, allowNetwork: allowNetwork)
        }
        inFlight[cacheKey] = task
        let fetched = await task.value
        if inFlight[cacheKey] == task {
            inFlight.removeValue(forKey: cacheKey)
        }

        if gen == cacheGeneration && !Task.isCancelled {
            if let fetched {
                negativeCache.removeValue(forKey: cacheKey)
                storeInCache(fetched, forKey: cacheKey)
            } else if allowNetwork {
                storeNegativeCache(forKey: cacheKey)
            }
        }
        return fetched
    }

    private func performFetch(
        for song: Song,
        stableKey: String,
        provider: LyricsProviderKind,
        allowNetwork: Bool
    ) async -> LyricsResult? {
        if !allowNetwork {
            switch provider {
            case .auto, .localLrc:
                return loadLocalSidecar(for: song, stableKey: stableKey)
            case .betterLyrics, .lyricsPlus, .simpMusic, .lrcLib:
                return nil
            }
        }
        switch provider {
        case .auto:
            return await fetchWaterfall(for: song, stableKey: stableKey)
        case .localLrc:
            return loadLocalSidecar(for: song, stableKey: stableKey)
        case .betterLyrics:
            return await fetchBetterLyrics(for: song, stableKey: stableKey)
        case .lyricsPlus:
            return await fetchLyricsPlus(for: song, stableKey: stableKey)
        case .simpMusic:
            return await fetchSimpMusic(for: song, stableKey: stableKey)
        case .lrcLib:
            return await fetchLrcLib(for: song, stableKey: stableKey)
        }
    }

    public func clearCache() {
        cacheGeneration &+= 1
        let pending = inFlight.values
        inFlight.removeAll()
        for task in pending {
            task.cancel()
        }
        cache.removeAll()
        cacheOrder.removeAll()
        negativeCache.removeAll()
    }

    public func purgeMemoryCache() {
        clearCache()
    }

    /// Current cached lyrics count (for bounded-cache diagnostics & tests).
    public var cacheCount: Int {
        cache.count
    }

    private func storeInCache(_ result: LyricsResult, forKey key: String) {
        cache[key] = result
        cacheOrder.removeAll { $0 == key }
        cacheOrder.append(key)
        while cacheOrder.count > Self.maxCacheEntries {
            let evicted = cacheOrder.removeFirst()
            cache.removeValue(forKey: evicted)
        }
    }

    private func storeNegativeCache(forKey key: String) {
        negativeCache[key] = Date()
        if negativeCache.count > Self.maxCacheEntries {
            if let oldestKey = negativeCache.min(by: { $0.value < $1.value })?.key {
                negativeCache.removeValue(forKey: oldestKey)
            }
        }
    }

    private func fetchWaterfall(for song: Song, stableKey: String) async -> LyricsResult? {
        if let local = loadLocalSidecar(for: song, stableKey: stableKey) {
            return local
        }

        if let primary = await fetchOnlineWaterfall(for: song, stableKey: stableKey) {
            return primary
        }

        // Secondary karaoke fallback: only activates when the primary strict lookup misses
        // AND the title explicitly identifies a karaoke / backing track upload.
        let fallbacks = LyricsQueryHelper.karaokeFallbackQueries(title: song.title, artist: song.artist)
        for pair in fallbacks {
            let synthetic = Song(
                videoId: song.videoId,
                title: pair.title,
                artist: pair.artist,
                durationSeconds: song.durationSeconds,
                albumName: nil,
                sourceKind: song.sourceKind
            )
            if let hit = await fetchOnlineWaterfall(for: synthetic, stableKey: stableKey, skipVideoIdLookup: true) {
                return LyricsResult(songId: stableKey, lines: hit.lines, provider: hit.provider)
            }
        }
        return nil
    }

    private func fetchOnlineWaterfall(for song: Song, stableKey: String, skipVideoIdLookup: Bool = false) async -> LyricsResult? {
        // 1. BetterLyrics (Apple TTML word/syllable-synced)
        let better = await fetchBetterLyrics(for: song, stableKey: stableKey)
        if let better, better.isWordSynced {
            return better
        }

        // 2. LyricsPlus (multi-mirror race, syllable-synced JSON)
        if let plus = await fetchLyricsPlus(for: song, stableKey: stableKey), plus.isSynced {
            return plus
        }

        // 3. SimpMusic (exact YouTube videoId lookup, richSync/synced)
        if !skipVideoIdLookup, let simp = await fetchSimpMusic(for: song, stableKey: stableKey), simp.isSynced {
            return simp
        }

        // 4. LRCLIB (line-synced or plain fallback)
        if let lrc = await fetchLrcLib(for: song, stableKey: stableKey) {
            return lrc
        }

        // 5. Non-word-synced BetterLyrics fallback if any
        return better
    }

    // MARK: - Provider 1: Local .lrc Sidecar

    private func loadLocalSidecar(for song: Song, stableKey: String) -> LyricsResult? {
        guard let localURL = song.localURL else { return nil }
        let lrcURL = localURL.deletingPathExtension().appendingPathExtension("lrc")
        guard FileManager.default.fileExists(atPath: lrcURL.path) else { return nil }
        let text = (try? String(contentsOf: lrcURL, encoding: .utf8))
            ?? (try? String(contentsOf: lrcURL, encoding: .isoLatin1))
        guard let text else { return nil }
        let lines = LyricsParser.parseAuto(text)
        guard !lines.isEmpty else { return nil }
        return LyricsResult(songId: stableKey, lines: lines, provider: .localLrc)
    }

    // MARK: - Provider 2: BetterLyrics (Apple TTML)

    private func fetchBetterLyrics(for song: Song, stableKey: String) async -> LyricsResult? {
        guard var components = URLComponents(string: Self.betterLyricsBase) else { return nil }
        var items = [
            URLQueryItem(name: "s", value: LyricsQueryHelper.forLyricsSearch(song.title)),
            URLQueryItem(name: "a", value: LyricsQueryHelper.artistForLyricsSearch(song.artist)),
        ]
        if let dur = song.durationSeconds, dur.isFinite, dur > 0 {
            let safeDur = ReChordSafeMath.safeInt(dur, min: 1, max: 86_400)
            items.append(URLQueryItem(name: "d", value: String(safeDur)))
        }
        if let album = song.albumName, !album.isEmpty {
            items.append(URLQueryItem(name: "al", value: album))
        }
        components.queryItems = items
        guard let url = components.url, let body = await httpGetString(url) else { return nil }
        let lines = LyricsParser.parseAuto(body)
        guard !lines.isEmpty else { return nil }
        return LyricsResult(songId: stableKey, lines: lines, provider: .betterLyrics)
    }

    // MARK: - Provider 3: LyricsPlus (Concurrent Mirror Race)

    private func fetchLyricsPlus(for song: Song, stableKey: String) async -> LyricsResult? {
        let hosts: [String]
        if let sticky = lastGoodLyricsPlusHost {
            hosts = [sticky] + Self.lyricsPlusMirrors.filter { $0 != sticky }
        } else {
            hosts = Self.lyricsPlusMirrors
        }

        return await withTaskGroup(of: (String, [LyricLine]?)?.self) { group in
            for host in hosts {
                group.addTask { [session] in
                    let lines = await Self.fetchLyricsPlusMirror(host: host, song: song, session: session)
                    return (host, lines)
                }
            }
            for await result in group {
                if let (host, optLines) = result, let lines = optLines, !lines.isEmpty {
                    lastGoodLyricsPlusHost = host
                    group.cancelAll()
                    return LyricsResult(songId: stableKey, lines: lines, provider: .lyricsPlus)
                }
            }
            return nil
        }
    }

    private static func fetchLyricsPlusMirror(host: String, song: Song, session: URLSession) async -> [LyricLine]? {
        guard var comps = URLComponents(string: "\(host)/v2/lyrics/get") else { return nil }
        let secs: Int = {
            guard let d = song.durationSeconds, d.isFinite, d > 0 else { return -1 }
            return ReChordSafeMath.safeInt(d, min: 1, max: 86_400)
        }()
        var items = [
            URLQueryItem(name: "title", value: LyricsQueryHelper.forLyricsSearch(song.title)),
            URLQueryItem(name: "artist", value: LyricsQueryHelper.artistForLyricsSearch(song.artist)),
            URLQueryItem(name: "duration", value: String(secs)),
        ]
        if let album = song.albumName, !album.isEmpty {
            items.append(URLQueryItem(name: "album", value: album))
        }
        if song.videoId.count == 11 {
            items.append(URLQueryItem(name: "id", value: song.videoId))
        }
        comps.queryItems = items
        guard let url = comps.url else { return nil }
        guard let (data, response) = try? await session.data(from: url),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let body = String(data: data, encoding: .utf8) else {
            return nil
        }
        return decodeLyricsPlusJSON(body)
    }

    /// Parses LyricsPlus v2 structured syllable JSON or fallback synced/plain strings.
    public static func decodeLyricsPlusJSON(_ body: String) -> [LyricLine]? {
        guard let data = body.data(using: .utf8),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return nil
        }
        if (json["isError"] as? Bool) == true || (json["ok"] as? Bool) == false { return nil }
        if let synced = json["syncedLyrics"] as? String, !synced.isEmpty {
            let parsed = LyricsParser.parseAuto(synced)
            if !parsed.isEmpty { return parsed }
        }
        if let rows = json["lyrics"] as? [[String: Any]] {
            var lines: [LyricLine] = []
            for row in rows {
                guard let startMs = int64Value(row["time"]) else { continue }
                let durationMs = int64Value(row["duration"])
                let text = (row["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let syllabus = row["syllabus"] as? [[String: Any]] ?? []
                let words = mergeLyricsPlusSyllables(syllabus)
                if !words.isEmpty {
                    lines.append(
                        LyricLine(
                            id: lines.count,
                            timeMs: min(startMs, words[0].startMs),
                            text: words.map(\.text).joined(separator: " "),
                            words: words,
                            sungUntilMs: durationMs.map { ReChordSafeMath.saturatingAdd(startMs, max(0, $0)) }
                        )
                    )
                } else if !text.isEmpty {
                    lines.append(
                        LyricLine(
                            id: lines.count,
                            timeMs: startMs,
                            text: text,
                            sungUntilMs: durationMs.flatMap { $0 > 0 ? ReChordSafeMath.saturatingAdd(startMs, $0) : nil }
                        )
                    )
                }
            }
            if !lines.isEmpty {
                lines.sort { $0.timeMs < $1.timeMs }
                return lines
            }
        }
        if let plain = json["plainLyrics"] as? String, !plain.isEmpty {
            return LyricsParser.parsePlain(plain)
        }
        return nil
    }

    private static func mergeLyricsPlusSyllables(_ items: [[String: Any]]) -> [LyricWord] {
        var words: [LyricWord] = []
        var run: [(startMs: Int64, endMs: Int64, text: String)] = []

        func flush() {
            guard !run.isEmpty else { return }
            var combined = ""
            var syls: [LyricSyllable] = []
            for item in run {
                let s = combined.count
                combined += item.text
                let e = combined.count
                syls.append(LyricSyllable(startMs: item.startMs, endMs: item.endMs, startChar: s, endChar: e))
            }
            let norm = LyricSyllable.normalized(syls, length: combined.count)
            let start = run.first?.startMs ?? 0
            let end = run.last?.endMs ?? start
            if !combined.isEmpty {
                words.append(LyricWord(startMs: start, endMs: max(start, end), text: combined, syllables: norm))
            }
            run.removeAll(keepingCapacity: true)
        }

        for item in items {
            guard let start = int64Value(item["time"]),
                  let rawText = item["text"] as? String else {
                continue
            }
            let dur = int64Value(item["duration"]) ?? 250
            let end = ReChordSafeMath.saturatingAdd(start, max(1, dur))
            let hasLeadingSpace = rawText.first?.isWhitespace == true
            let hasTrailingSpace = rawText.last?.isWhitespace == true
            let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)

            if hasLeadingSpace { flush() }
            if !trimmed.isEmpty {
                run.append((start, end, trimmed))
            }
            if hasTrailingSpace { flush() }
        }
        flush()
        return words
    }

    // MARK: - Provider 4: SimpMusic (Exact YouTube videoId)

    private func fetchSimpMusic(for song: Song, stableKey: String) async -> LyricsResult? {
        let videoId = song.videoId
        guard videoId.count == 11,
              videoId.unicodeScalars.allSatisfy({
                  ($0.value >= 48 && $0.value <= 57) // 0-9
                  || ($0.value >= 65 && $0.value <= 90) // A-Z
                  || ($0.value >= 97 && $0.value <= 122) // a-z
                  || $0 == "_" || $0 == "-"
              }) else {
            return nil
        }
        for base in Self.simpMusicMirrors {
            guard let url = URL(string: base + videoId),
                  let body = await httpGetString(url),
                  let data = body.data(using: .utf8),
                  let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  (json["success"] as? Bool) == true,
                  let tracks = json["data"] as? [[String: Any]] else {
                continue
            }
            let targetSec = song.durationSeconds.flatMap {
                ($0.isFinite && $0 > 0) ? ReChordSafeMath.safeInt($0, min: 1, max: 86_400) : nil
            } ?? 0
            let filtered = tracks.filter { track in
                guard targetSec > 0, let dur = track["duration"] as? Int else { return true }
                let diff = ReChordSafeMath.saturatingSubtract(Int64(dur), Int64(targetSec))
                return diff >= -10 && diff <= 10
            }
            for track in filtered {
                if let rich = track["richSyncLyrics"] as? String {
                    let lines = LyricsParser.parseAuto(rich)
                    if !lines.isEmpty {
                        return LyricsResult(songId: stableKey, lines: lines, provider: .simpMusic)
                    }
                }
                if let synced = track["syncedLyrics"] as? String {
                    let lines = LyricsParser.parseAuto(synced)
                    if !lines.isEmpty {
                        return LyricsResult(songId: stableKey, lines: lines, provider: .simpMusic)
                    }
                }
                if let plain = track["plainLyrics"] as? String {
                    let lines = LyricsParser.parsePlain(plain)
                    if !lines.isEmpty {
                        return LyricsResult(songId: stableKey, lines: lines, provider: .simpMusic)
                    }
                }
            }
        }
        return nil
    }

    // MARK: - Provider 5: LRCLIB

    private func fetchLrcLib(for song: Song, stableKey: String) async -> LyricsResult? {
        // Direct exact get first
        if var comps = URLComponents(string: "\(Self.lrcLibBase)/get") {
            var items = [
                URLQueryItem(name: "track_name", value: LyricsQueryHelper.forLyricsSearch(song.title)),
                URLQueryItem(name: "artist_name", value: LyricsQueryHelper.artistForLyricsSearch(song.artist)),
            ]
            if let album = song.albumName, !album.isEmpty {
                items.append(URLQueryItem(name: "album_name", value: album))
            }
            if let dur = song.durationSeconds, dur.isFinite, dur > 0 {
                let safeDur = ReChordSafeMath.safeInt(dur, min: 1, max: 86_400)
                items.append(URLQueryItem(name: "duration", value: String(safeDur)))
            }
            comps.queryItems = items
            if let url = comps.url, let body = await httpGetString(url),
               let result = parseLrcLibSingle(body, songId: stableKey) {
                return result
            }
        }

        // Search fallback
        if var comps = URLComponents(string: "\(Self.lrcLibBase)/search") {
            comps.queryItems = [
                URLQueryItem(name: "q", value: "\(song.title) \(song.artist)"),
            ]
            if let url = comps.url, let body = await httpGetString(url),
               let data = body.data(using: .utf8),
               let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] {
                let targetSec: Double = if let d = song.durationSeconds, d.isFinite, d > 0 { d } else { 0 }
                let sorted = list.sorted { a, b in
                    let aSynced = (a["syncedLyrics"] as? String)?.isEmpty == false ? 1 : 0
                    let bSynced = (b["syncedLyrics"] as? String)?.isEmpty == false ? 1 : 0
                    if aSynced != bSynced { return aSynced > bSynced }
                    let durationDiff: ([String: Any]) -> Double = { item in
                        guard let d = item["duration"] as? Double, d.isFinite else {
                            return .greatestFiniteMagnitude
                        }
                        let diff = abs(d - targetSec)
                        return diff.isFinite ? diff : .greatestFiniteMagnitude
                    }
                    return durationDiff(a) < durationDiff(b)
                }
                for item in sorted {
                    if let synced = item["syncedLyrics"] as? String, !synced.isEmpty {
                        let lines = LyricsParser.parseAuto(synced)
                        if !lines.isEmpty {
                            return LyricsResult(songId: stableKey, lines: lines, provider: .lrcLib)
                        }
                    }
                    if let plain = item["plainLyrics"] as? String, !plain.isEmpty {
                        let lines = LyricsParser.parsePlain(plain)
                        if !lines.isEmpty {
                            return LyricsResult(songId: stableKey, lines: lines, provider: .lrcLib)
                        }
                    }
                }
            }
        }
        return nil
    }

    private func parseLrcLibSingle(_ body: String, songId: String) -> LyricsResult? {
        guard let data = body.data(using: .utf8),
              let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return nil
        }
        if let synced = dict["syncedLyrics"] as? String, !synced.isEmpty {
            let lines = LyricsParser.parseAuto(synced)
            if !lines.isEmpty {
                return LyricsResult(songId: songId, lines: lines, provider: .lrcLib)
            }
        }
        if let plain = dict["plainLyrics"] as? String, !plain.isEmpty {
            let lines = LyricsParser.parsePlain(plain)
            if !lines.isEmpty {
                return LyricsResult(songId: songId, lines: lines, provider: .lrcLib)
            }
        }
        return nil
    }

    private func httpGetString(_ url: URL) async -> String? {
        guard let (data, response) = try? await session.data(from: url),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    private static func int64Value(_ raw: Any?) -> Int64? {
        let maxTimeMs: Int64 = 86_400_000 * 7
        if let i = raw as? Int64 { return max(0, min(maxTimeMs, i)) }
        if let i = raw as? Int { return max(0, min(maxTimeMs, Int64(i))) }
        if let d = raw as? Double {
            guard d.isFinite else { return nil }
            return ReChordSafeMath.safeRoundedInt64(d, min: 0, max: maxTimeMs)
        }
        if let s = raw as? String, let d = Double(s.trimmingCharacters(in: .whitespacesAndNewlines)) {
            guard d.isFinite else { return nil }
            return ReChordSafeMath.safeRoundedInt64(d, min: 0, max: maxTimeMs)
        }
        return nil
    }
}

// MARK: - MainActor Observable Lyrics Store

@MainActor
@Observable
public final class LyricsStore {
    public private(set) var currentSongId: String?
    public private(set) var result: LyricsResult?
    public private(set) var isLoading: Bool = false
    /// Per-song timing offset in milliseconds (`-5_000...5_000`).
    public private(set) var songOffsetMs: Int64 = 0
    /// Global timing offset applied to every song (`-5_000...5_000`, synced with `AppSettings.globalLyricsOffsetMs`).
    public private(set) var globalOffsetMs: Int64 = 0
    /// Effective timing offset applied to lyrics highlighting, auto-scroll, and line-tap seeking.
    public var offsetMs: Int64 {
        AppSettings.clampLyricsOffsetMs(globalOffsetMs + songOffsetMs)
    }
    public var preferredProvider: LyricsProviderKind = .auto
    public var translatedLines: [Int: String] = [:]
    public var displayMode: LyricsDisplayMode = .original
    public private(set) var romanizationState: LyricsRomanizationState = .idle
    public var autoRomanizeEnabled: Bool = true
    public var targetLanguageTag: String = Locale.current.identifier
    public var isLocalOnlyMode: Bool = false

    public var showTranslation: Bool {
        get { displayMode == .translated }
        set {
            if newValue {
                romanizationTask?.cancel()
                if romanizationState == .loading {
                    romanizationState = .idle
                }
                displayMode = .translated
            } else if displayMode == .translated {
                displayMode = .original
            }
        }
    }

    public var showingRomanization: Bool {
        displayMode == .romanized
    }

    public var showingTranslation: Bool {
        displayMode == .translated
    }

    /// Exact Android sub-line opacity: `0.74` for romanization pronunciation, `0.56` for translation.
    public var subAlpha: Double {
        showingRomanization ? 0.74 : 0.56
    }

    /// Active secondary lyric track (romanized or translated), aligned 1:1 with `result.lines`.
    public var activeSecondaryLines: [LyricLine]? {
        switch displayMode {
        case .original:
            return nil
        case .romanized:
            if case .ready(let lines) = romanizationState {
                return lines
            }
            return nil
        case .translated:
            guard let original = result?.lines, !translatedLines.isEmpty else { return nil }
            return original.map { line in
                let mappedText = translatedLines[line.id] ?? line.text
                return LyricLine(
                    id: line.id,
                    timeMs: line.timeMs,
                    text: mappedText,
                    words: LyricsRomanizer.retimeWords(source: line, transformed: mappedText),
                    sungUntilMs: line.sungUntilMs,
                    background: line.background,
                    alignment: line.alignment
                )
            }
        }
    }

    /// Primary & secondary lines for Poster, Full Lyrics, and Share Cards (matching Android `resolveLyricsLines`).
    public func resolvedLines(swapped: Bool) -> (primary: [LyricLine], subLines: [LyricLine]?) {
        LyricsLineResolver.resolve(
            original: result?.lines ?? [],
            activeSecondary: activeSecondaryLines,
            swap: swapped
        )
    }

    /// Displayed lines for compact inline strip & plain Poster fallback (active secondary or original).
    public var displayedLines: [LyricLine] {
        activeSecondaryLines ?? (result?.lines ?? [])
    }

    /// Convenience `LyricsResult` carrying `displayedLines` for inline lyric strips.
    public var displayedResult: LyricsResult? {
        guard let result else { return nil }
        guard let secondary = activeSecondaryLines else { return result }
        return LyricsResult(songId: result.songId, lines: secondary, provider: result.provider)
    }

    private struct TaskHandles: Sendable {
        var loadTask: Task<Void, Never>?
        var romanizationTask: Task<Void, Never>?
    }

    private let service: LyricsService
    private let romanizer: any LyricsRomanizing
    private let taskHandles = Mutex(TaskHandles())

    private var loadTask: Task<Void, Never>? {
        get { taskHandles.withLock { $0.loadTask } }
        set { taskHandles.withLock { $0.loadTask = newValue } }
    }

    private var romanizationTask: Task<Void, Never>? {
        get { taskHandles.withLock { $0.romanizationTask } }
        set { taskHandles.withLock { $0.romanizationTask = newValue } }
    }

    public init(
        service: LyricsService = .shared,
        romanizer: any LyricsRomanizing = LyricsRomanizer.shared
    ) {
        self.service = service
        self.romanizer = romanizer
    }

    deinit {
        let handles = taskHandles.withLock { state -> TaskHandles in
            let old = state
            state = TaskHandles()
            return old
        }
        handles.loadTask?.cancel()
        handles.romanizationTask?.cancel()
    }

    public func setAutoRomanize(_ enabled: Bool, targetLanguageTag: String? = nil) {
        autoRomanizeEnabled = enabled
        if let targetLanguageTag, !targetLanguageTag.isEmpty {
            self.targetLanguageTag = targetLanguageTag
        }
        guard enabled,
              displayMode == .original,
              romanizationState == .idle,
              let songId = currentSongId,
              let lines = result?.lines,
              !lines.isEmpty
        else { return }
        startAutoRomanization(songId: songId, lines: lines)
    }

    public func loadIfNeeded(for song: Song?) {
        guard let song else {
            loadTask?.cancel()
            romanizationTask?.cancel()
            currentSongId = nil
            result = nil
            translatedLines = [:]
            displayMode = .original
            romanizationState = .idle
            songOffsetMs = 0
            isLoading = false
            return
        }
        let stableKey = LyricsService.stableSongKey(for: song)
        if currentSongId == stableKey && (result != nil || isLoading) {
            if autoRomanizeEnabled,
               displayMode == .original,
               romanizationState == .idle,
               let lines = result?.lines,
               !lines.isEmpty {
                startAutoRomanization(songId: stableKey, lines: lines)
            }
            return
        }
        reload(for: song)
    }

    public func reload(for song: Song) {
        loadTask?.cancel()
        romanizationTask?.cancel()
        let stableKey = LyricsService.stableSongKey(for: song)
        currentSongId = stableKey
        songOffsetMs = LyricsService.savedOffsetMs(forSongId: stableKey)
        result = nil
        translatedLines = [:]
        displayMode = .original
        romanizationState = .idle
        isLoading = true

        let provider = preferredProvider
        let allowNetwork = !isLocalOnlyMode
        loadTask = Task { [weak self, service] in
            let fetched = await service.lyrics(for: song, provider: provider, allowNetwork: allowNetwork)
            guard !Task.isCancelled, let self, self.currentSongId == stableKey else { return }
            self.result = fetched
            self.isLoading = false
            if self.autoRomanizeEnabled,
               self.displayMode == .original,
               self.romanizationState == .idle,
               let lines = fetched?.lines,
               !lines.isEmpty {
                self.startAutoRomanization(songId: stableKey, lines: lines)
            }
        }
    }

    /// Manually toggles romanization on/off (matches Android `toggleRomanization`).
    public func toggleRomanization() {
        switch romanizationState {
        case .ready:
            displayMode = showingRomanization ? .original : .romanized
        case .loading, .alreadyRomanized:
            break
        case .idle:
            guard let songId = currentSongId,
                  let lines = result?.lines,
                  !lines.isEmpty
            else { return }
            romanizationTask?.cancel()
            romanizationState = .loading
            let target = targetLanguageTag
            let allowNetwork = !isLocalOnlyMode
            let romanizer = self.romanizer
            romanizationTask = Task { [weak self] in
                let outcome = await romanizer.romanize(
                    trackId: songId,
                    lines: lines,
                    targetLanguageTag: target,
                    allowNetwork: allowNetwork
                )
                guard !Task.isCancelled,
                      let self,
                      self.currentSongId == songId,
                      self.result?.lines == lines
                else { return }
                switch outcome {
                case .romanized(let romanizedLines, _, _):
                    self.romanizationState = .ready(romanizedLines)
                    self.displayMode = .romanized
                case .alreadyRomanized:
                    self.romanizationState = .alreadyRomanized
                case .unavailable:
                    self.romanizationState = .idle
                }
            }
        }
    }

    /// Applies translated lines and switches display mode to `.translated`, cancelling pending romanization.
    public func applyTranslatedLines(_ mapped: [Int: String]) {
        romanizationTask?.cancel()
        if romanizationState == .loading {
            romanizationState = .idle
        }
        translatedLines = mapped
        displayMode = mapped.isEmpty ? .original : .translated
    }

    private func startAutoRomanization(songId: String, lines: [LyricLine]) {
        guard romanizationState == .idle else { return }
        romanizationTask?.cancel()
        romanizationState = .loading
        let target = targetLanguageTag
        let allowNetwork = !isLocalOnlyMode
        let romanizer = self.romanizer
        romanizationTask = Task { [weak self] in
            let outcome = await romanizer.romanize(
                trackId: songId,
                lines: lines,
                targetLanguageTag: target,
                allowNetwork: allowNetwork
            )
            guard let self, self.currentSongId == songId, self.result?.lines == lines else { return }
            if Task.isCancelled {
                if self.romanizationState == .loading {
                    self.romanizationState = .idle
                }
                return
            }
            switch outcome {
            case .romanized(let romanizedLines, _, _):
                self.romanizationState = .ready(romanizedLines)
                if self.displayMode == .original {
                    self.displayMode = .romanized
                }
            case .alreadyRomanized:
                self.romanizationState = .alreadyRomanized
            case .unavailable:
                if self.romanizationState == .loading {
                    self.romanizationState = .idle
                }
            }
        }
    }

    /// Test-only helper to inject a preloaded `LyricsResult` deterministically.
    public func seedForTesting(songId: String, result: LyricsResult) {
        loadTask?.cancel()
        romanizationTask?.cancel()
        currentSongId = songId
        self.result = result
        isLoading = false
        translatedLines = [:]
        displayMode = .original
        romanizationState = .idle
        if autoRomanizeEnabled, !result.lines.isEmpty {
            startAutoRomanization(songId: songId, lines: result.lines)
        }
    }

    public func selectProvider(_ provider: LyricsProviderKind, for song: Song?) {
        preferredProvider = provider
        if let song {
            reload(for: song)
        }
    }

    public func syncGlobalOffset(ms: Int) {
        globalOffsetMs = AppSettings.clampLyricsOffsetMs(Int64(ms))
    }

    public func nudgeOffset(by deltaMs: Int64) {
        guard let songId = currentSongId else { return }
        songOffsetMs = AppSettings.clampLyricsOffsetMs(songOffsetMs + deltaMs)
        LyricsService.saveOffsetMs(songOffsetMs, forSongId: songId)
    }

    public func resetOffset() {
        guard let songId = currentSongId else { return }
        songOffsetMs = 0
        LyricsService.saveOffsetMs(0, forSongId: songId)
    }

    public func nudgeGlobalOffset(by deltaMs: Int64, settings: AppSettings) {
        let next = AppSettings.clampLyricsOffsetMs(globalOffsetMs + deltaMs)
        globalOffsetMs = next
        settings.globalLyricsOffsetMs = Int(next)
    }

    public func resetGlobalOffset(settings: AppSettings) {
        globalOffsetMs = 0
        settings.globalLyricsOffsetMs = 0
    }
}
