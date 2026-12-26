// ReChordNetwork — MainActor Observable Lyrics Store (provider selection, offsets,
// auto-romanization, translation overlay, and multi-track line resolution).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Observation
import ReChordCore
import Synchronization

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
    public var showingRomanization: Bool = false
    public var showingTranslation: Bool = false
    public private(set) var romanizationState: LyricsRomanizationState = .idle
    public var autoRomanizeEnabled: Bool = true
    public var targetLanguageTag: String = Locale.current.identifier
    public var isLocalOnlyMode: Bool = false

    public var displayMode: LyricsDisplayMode {
        get {
            if showingTranslation { return .translated }
            if showingRomanization { return .romanized }
            return .original
        }
        set {
            switch newValue {
            case .original:
                showingRomanization = false
                showingTranslation = false
            case .romanized:
                showingRomanization = true
                showingTranslation = false
            case .translated:
                showingTranslation = true
            }
        }
    }

    public var showTranslation: Bool {
        get { showingTranslation }
        set { showingTranslation = newValue }
    }

    /// Exact Android sub-line opacity: `0.74` for romanization pronunciation, `0.56` for translation.
    public var subAlpha: Double {
        if showingTranslation { return 0.56 }
        if showingRomanization { return 0.74 }
        return 0.56
    }

    /// Retimed translated lines aligned 1:1 with `result.lines` when translation is available.
    public var retimedTranslatedLines: [LyricLine]? {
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

    /// Active single secondary lyric track (prefers translation when both are active for 1-line strips).
    public var activeSecondaryLines: [LyricLine]? {
        if showingTranslation, let translated = retimedTranslatedLines {
            return translated
        }
        if showingRomanization, case .ready(let lines) = romanizationState {
            return lines
        }
        return nil
    }

    /// Primary & secondary lines for Poster, Full Lyrics, and Share Cards (matching Android `resolveLyricsLines`).
    public func resolvedLines(swapped: Bool) -> (primary: [LyricLine], subLines: [LyricLine]?) {
        LyricsLineResolver.resolve(
            original: result?.lines ?? [],
            activeSecondary: activeSecondaryLines,
            swap: swapped
        )
    }

    /// Multi-track resolver returning primary + 0, 1, or 2 sub-tracks (supports simultaneous romanization + translation).
    public func resolvedMultiLines(
        swapped: Bool,
        includeRomanization: Bool? = nil,
        includeTranslation: Bool? = nil
    ) -> ResolvedLyricsLines {
        let wantRom = includeRomanization ?? showingRomanization
        let wantTrans = includeTranslation ?? showingTranslation
        let romLines: [LyricLine]? = {
            guard wantRom, case .ready(let lines) = romanizationState else { return nil }
            return lines
        }()
        let transLines: [LyricLine]? = wantTrans ? retimedTranslatedLines : nil
        return LyricsLineResolver.resolveMulti(
            original: result?.lines ?? [],
            romanized: romLines,
            translated: transLines,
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
              !showingRomanization,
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
            showingRomanization = false
            showingTranslation = false
            romanizationState = .idle
            songOffsetMs = 0
            isLoading = false
            return
        }
        let stableKey = LyricsService.stableSongKey(for: song)
        if currentSongId == stableKey && (result != nil || isLoading) {
            if autoRomanizeEnabled,
               !showingRomanization,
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
        showingRomanization = false
        showingTranslation = false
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
               !self.showingRomanization,
               self.romanizationState == .idle,
               let lines = fetched?.lines,
               !lines.isEmpty {
                self.startAutoRomanization(songId: stableKey, lines: lines)
            }
        }
    }

    /// Invalidates cached lyrics for `song` (e.g. after saving a local `.lrc` sidecar or embedding tags)
    /// and immediately reloads if `song` is the currently active track.
    public func invalidateAndReload(for song: Song) {
        let stableKey = LyricsService.stableSongKey(for: song)
        let shouldReload = (currentSongId == stableKey)
        if shouldReload {
            loadTask?.cancel()
            romanizationTask?.cancel()
            isLoading = true
        }
        let service = self.service
        let task = Task { [weak self] in
            await service.invalidateCache(for: song)
            guard !Task.isCancelled, let self, shouldReload, self.currentSongId == stableKey else { return }
            self.reload(for: song)
        }
        if shouldReload {
            loadTask = task
        }
    }

    /// Manually toggles romanization on/off (matches Android `toggleRomanization`, independent of translation).
    public func toggleRomanization() {
        switch romanizationState {
        case .ready:
            showingRomanization.toggle()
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
                    self.showingRomanization = true
                case .alreadyRomanized:
                    self.romanizationState = .alreadyRomanized
                case .unavailable:
                    self.romanizationState = .idle
                }
            }
        }
    }

    /// Applies translated lines without disturbing active romanization (supports simultaneous display).
    public func applyTranslatedLines(_ mapped: [Int: String]) {
        translatedLines = mapped
        showingTranslation = !mapped.isEmpty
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
                self.showingRomanization = true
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
