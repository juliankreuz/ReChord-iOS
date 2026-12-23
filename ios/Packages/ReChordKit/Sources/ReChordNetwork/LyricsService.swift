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
    private static let maxCacheEntries = 128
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
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 7
            config.timeoutIntervalForResource = 12
            config.httpAdditionalHeaders = [
                "User-Agent": "ReChord/1.0 (iOS)",
                "Accept": "application/json, text/plain, application/xml, */*",
            ]
            self.session = URLSession(configuration: config)
        }
    }

    // MARK: - Per-Song Timing Offset Persistence

    public nonisolated static func savedOffsetMs(forSongId songId: String) -> Int64 {
        Int64(UserDefaults.standard.integer(forKey: offsetDefaultsPrefix + songId))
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
        provider: LyricsProviderKind = .auto
    ) async -> LyricsResult? {
        let cacheKey = "\(song.id)#\(provider.rawValue)"
        if let cached = cache[cacheKey] {
            if let idx = cacheOrder.firstIndex(of: cacheKey) {
                cacheOrder.remove(at: idx)
            }
            cacheOrder.append(cacheKey)
            return cached
        }

        let fetched: LyricsResult?
        switch provider {
        case .auto:
            fetched = await fetchWaterfall(for: song)
        case .localLrc:
            fetched = loadLocalSidecar(for: song)
        case .betterLyrics:
            fetched = await fetchBetterLyrics(for: song)
        case .lyricsPlus:
            fetched = await fetchLyricsPlus(for: song)
        case .simpMusic:
            fetched = await fetchSimpMusic(for: song)
        case .lrcLib:
            fetched = await fetchLrcLib(for: song)
        }

        if let fetched {
            storeInCache(fetched, forKey: cacheKey)
        }
        return fetched
    }

    public func clearCache() {
        cache.removeAll()
        cacheOrder.removeAll()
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

    private func fetchWaterfall(for song: Song) async -> LyricsResult? {
        if let local = loadLocalSidecar(for: song) {
            return local
        }

        if let primary = await fetchOnlineWaterfall(for: song) {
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
            if let hit = await fetchOnlineWaterfall(for: synthetic, skipVideoIdLookup: true) {
                return LyricsResult(songId: song.id, lines: hit.lines, provider: hit.provider)
            }
        }
        return nil
    }

    private func fetchOnlineWaterfall(for song: Song, skipVideoIdLookup: Bool = false) async -> LyricsResult? {
        // 1. BetterLyrics (Apple TTML word/syllable-synced)
        let better = await fetchBetterLyrics(for: song)
        if let better, better.isWordSynced {
            return better
        }

        // 2. LyricsPlus (multi-mirror race, syllable-synced JSON)
        if let plus = await fetchLyricsPlus(for: song), plus.isSynced {
            return plus
        }

        // 3. SimpMusic (exact YouTube videoId lookup, richSync/synced)
        if !skipVideoIdLookup, let simp = await fetchSimpMusic(for: song), simp.isSynced {
            return simp
        }

        // 4. LRCLIB (line-synced or plain fallback)
        if let lrc = await fetchLrcLib(for: song) {
            return lrc
        }

        // 5. Non-word-synced BetterLyrics fallback if any
        return better
    }

    // MARK: - Provider 1: Local .lrc Sidecar

    private func loadLocalSidecar(for song: Song) -> LyricsResult? {
        guard let localURL = song.localURL else { return nil }
        let lrcURL = localURL.deletingPathExtension().appendingPathExtension("lrc")
        guard FileManager.default.fileExists(atPath: lrcURL.path) else { return nil }
        let text = (try? String(contentsOf: lrcURL, encoding: .utf8))
            ?? (try? String(contentsOf: lrcURL, encoding: .isoLatin1))
        guard let text else { return nil }
        let lines = LyricsParser.parseAuto(text)
        guard !lines.isEmpty else { return nil }
        return LyricsResult(songId: song.id, lines: lines, provider: .localLrc)
    }

    // MARK: - Provider 2: BetterLyrics (Apple TTML)

    private func fetchBetterLyrics(for song: Song) async -> LyricsResult? {
        guard var components = URLComponents(string: Self.betterLyricsBase) else { return nil }
        var items = [
            URLQueryItem(name: "s", value: LyricsQueryHelper.forLyricsSearch(song.title)),
            URLQueryItem(name: "a", value: LyricsQueryHelper.artistForLyricsSearch(song.artist)),
        ]
        if let dur = song.durationSeconds, dur > 0 {
            items.append(URLQueryItem(name: "d", value: String(Int(dur))))
        }
        if let album = song.albumName, !album.isEmpty {
            items.append(URLQueryItem(name: "al", value: album))
        }
        components.queryItems = items
        guard let url = components.url, let body = await httpGetString(url) else { return nil }
        let lines = LyricsParser.parseAuto(body)
        guard !lines.isEmpty else { return nil }
        return LyricsResult(songId: song.id, lines: lines, provider: .betterLyrics)
    }

    // MARK: - Provider 3: LyricsPlus (Concurrent Mirror Race)

    private func fetchLyricsPlus(for song: Song) async -> LyricsResult? {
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
                    return LyricsResult(songId: song.id, lines: lines, provider: .lyricsPlus)
                }
            }
            return nil
        }
    }

    private static func fetchLyricsPlusMirror(host: String, song: Song, session: URLSession) async -> [LyricLine]? {
        guard var comps = URLComponents(string: "\(host)/v2/lyrics/get") else { return nil }
        let secs = (song.durationSeconds ?? 0) > 0 ? Int(song.durationSeconds ?? 0) : -1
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
                            sungUntilMs: durationMs.map { startMs + $0 }
                        )
                    )
                } else if !text.isEmpty {
                    lines.append(
                        LyricLine(
                            id: lines.count,
                            timeMs: startMs,
                            text: text,
                            sungUntilMs: durationMs.flatMap { $0 > 0 ? startMs + $0 : nil }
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
            let end = start + max(1, dur)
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

    private func fetchSimpMusic(for song: Song) async -> LyricsResult? {
        let videoId = song.videoId
        guard videoId.count == 11 else { return nil }
        for base in Self.simpMusicMirrors {
            guard let url = URL(string: base + videoId),
                  let body = await httpGetString(url),
                  let data = body.data(using: .utf8),
                  let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  (json["success"] as? Bool) == true,
                  let tracks = json["data"] as? [[String: Any]] else {
                continue
            }
            let targetSec = Int(song.durationSeconds ?? 0)
            let filtered = tracks.filter { track in
                guard targetSec > 0, let dur = track["duration"] as? Int else { return true }
                return abs(dur - targetSec) <= 10
            }
            for track in filtered {
                if let rich = track["richSyncLyrics"] as? String {
                    let lines = LyricsParser.parseAuto(rich)
                    if !lines.isEmpty {
                        return LyricsResult(songId: song.id, lines: lines, provider: .simpMusic)
                    }
                }
                if let synced = track["syncedLyrics"] as? String {
                    let lines = LyricsParser.parseAuto(synced)
                    if !lines.isEmpty {
                        return LyricsResult(songId: song.id, lines: lines, provider: .simpMusic)
                    }
                }
                if let plain = track["plainLyrics"] as? String {
                    let lines = LyricsParser.parsePlain(plain)
                    if !lines.isEmpty {
                        return LyricsResult(songId: song.id, lines: lines, provider: .simpMusic)
                    }
                }
            }
        }
        return nil
    }

    // MARK: - Provider 5: LRCLIB

    private func fetchLrcLib(for song: Song) async -> LyricsResult? {
        // Direct exact get first
        if var comps = URLComponents(string: "\(Self.lrcLibBase)/get") {
            var items = [
                URLQueryItem(name: "track_name", value: LyricsQueryHelper.forLyricsSearch(song.title)),
                URLQueryItem(name: "artist_name", value: LyricsQueryHelper.artistForLyricsSearch(song.artist)),
            ]
            if let album = song.albumName, !album.isEmpty {
                items.append(URLQueryItem(name: "album_name", value: album))
            }
            if let dur = song.durationSeconds, dur > 0 {
                items.append(URLQueryItem(name: "duration", value: String(Int(dur))))
            }
            comps.queryItems = items
            if let url = comps.url, let body = await httpGetString(url),
               let result = parseLrcLibSingle(body, songId: song.id) {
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
                let targetSec = song.durationSeconds ?? 0
                let sorted = list.sorted { a, b in
                    let aSynced = (a["syncedLyrics"] as? String)?.isEmpty == false ? 1 : 0
                    let bSynced = (b["syncedLyrics"] as? String)?.isEmpty == false ? 1 : 0
                    if aSynced != bSynced { return aSynced > bSynced }
                    let aDiff = abs((a["duration"] as? Double ?? targetSec) - targetSec)
                    let bDiff = abs((b["duration"] as? Double ?? targetSec) - targetSec)
                    return aDiff < bDiff
                }
                for item in sorted {
                    if let synced = item["syncedLyrics"] as? String, !synced.isEmpty {
                        let lines = LyricsParser.parseAuto(synced)
                        if !lines.isEmpty {
                            return LyricsResult(songId: song.id, lines: lines, provider: .lrcLib)
                        }
                    }
                    if let plain = item["plainLyrics"] as? String, !plain.isEmpty {
                        let lines = LyricsParser.parsePlain(plain)
                        if !lines.isEmpty {
                            return LyricsResult(songId: song.id, lines: lines, provider: .lrcLib)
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
        if let i = raw as? Int64 { return i }
        if let i = raw as? Int { return Int64(i) }
        if let d = raw as? Double { return Int64(d.rounded()) }
        if let s = raw as? String, let d = Double(s) { return Int64(d.rounded()) }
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
    public private(set) var offsetMs: Int64 = 0
    public var preferredProvider: LyricsProviderKind = .auto
    public var translatedLines: [Int: String] = [:]
    public var displayMode: LyricsDisplayMode = .original
    public private(set) var romanizationState: LyricsRomanizationState = .idle
    public var autoRomanizeEnabled: Bool = true
    public var targetLanguageTag: String = Locale.current.identifier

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
            offsetMs = 0
            isLoading = false
            return
        }
        if currentSongId == song.id && (result != nil || isLoading) {
            if autoRomanizeEnabled,
               displayMode == .original,
               romanizationState == .idle,
               let lines = result?.lines,
               !lines.isEmpty {
                startAutoRomanization(songId: song.id, lines: lines)
            }
            return
        }
        reload(for: song)
    }

    public func reload(for song: Song) {
        loadTask?.cancel()
        romanizationTask?.cancel()
        currentSongId = song.id
        offsetMs = LyricsService.savedOffsetMs(forSongId: song.id)
        result = nil
        translatedLines = [:]
        displayMode = .original
        romanizationState = .idle
        isLoading = true

        let provider = preferredProvider
        loadTask = Task { [weak self, service] in
            let fetched = await service.lyrics(for: song, provider: provider)
            guard !Task.isCancelled, let self, self.currentSongId == song.id else { return }
            self.result = fetched
            self.isLoading = false
            if self.autoRomanizeEnabled,
               self.displayMode == .original,
               self.romanizationState == .idle,
               let lines = fetched?.lines,
               !lines.isEmpty {
                self.startAutoRomanization(songId: song.id, lines: lines)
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
            let romanizer = self.romanizer
            romanizationTask = Task { [weak self] in
                let outcome = await romanizer.romanize(
                    trackId: songId,
                    lines: lines,
                    targetLanguageTag: target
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
        let romanizer = self.romanizer
        romanizationTask = Task { [weak self] in
            let outcome = await romanizer.romanize(
                trackId: songId,
                lines: lines,
                targetLanguageTag: target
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

    public func nudgeOffset(by deltaMs: Int64) {
        guard let songId = currentSongId else { return }
        offsetMs = max(-5_000, min(5_000, offsetMs + deltaMs))
        LyricsService.saveOffsetMs(offsetMs, forSongId: songId)
    }

    public func resetOffset() {
        guard let songId = currentSongId else { return }
        offsetMs = 0
        LyricsService.saveOffsetMs(0, forSongId: songId)
    }
}
