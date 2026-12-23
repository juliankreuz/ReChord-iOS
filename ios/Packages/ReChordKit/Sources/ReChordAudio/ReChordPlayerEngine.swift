// ReChordAudio — Real-time safe AVAudioEngine playback engine with lock-free SPSC ring buffer,
// CoreAudio USB DAC native sample-rate switching, Pure Path bypass, 15-slot EQ, and isolated PlaybackClock.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import AVFAudio
import AVFoundation
import Foundation
import Observation
import OSLog
import ReChordCore
import ReChordDSP
import Synchronization

/// High-frequency playback clock isolated from root UI state so 60/120Hz progress ticks
/// never trigger unnecessary SwiftUI re-renders in lists, tabs, or player chrome.
@MainActor
@Observable
public final class PlaybackClock {
    public var currentTime: Double = 0
    public var duration: Double = 0
    public var progress: Double {
        guard duration > 0 else { return 0 }
        return max(0, min(1, currentTime / duration))
    }

    public init() {}

    public func reset(duration: Double = 0) {
        self.currentTime = 0
        self.duration = max(0, duration)
    }
}

/// Primary playback controller owning `AVAudioEngine`, `QueueState`, `AudioSessionSupervisor`,
/// `AudioFidelity.Assessment`, and Lock Screen integration.
@MainActor
@Observable
public final class ReChordPlayerEngine {
    public private(set) var queue: QueueState = QueueState()
    public private(set) var isPlaying: Bool = false
    public private(set) var isBuffering: Bool = false
    public private(set) var lastError: String?
    public internal(set) var activeFormat: PlaybackAudioFormat = PlaybackAudioFormat()
    public private(set) var fidelityAssessment: AudioFidelity.Assessment
    public private(set) var activeStreamSourceKind: TrackSourceKind? = nil
    public private(set) var activeStreamSourceName: String? = nil
    public private(set) var isUpgradingQuality: Bool = false
    /// Reflects the listener's play/pause intent even while buffering (Android `wantsPlayback` parity).
    public private(set) var wantsPlayback: Bool = false

    public let clock = PlaybackClock()
    public let settings: AppSettings

    /// Optional async stream resolver injected by `ReChordNetwork` for online sources (YouTube Music, JioSaavn, Add-ons).
    public var remoteStreamResolver: (@MainActor (Song) async throws -> RemoteAudioSource)?
    /// Optional YouTube fallback resolver used if a Direct Source Stream addon URL fails at AVPlayerItem load time.
    public var remoteFallbackStreamResolver: (@MainActor (Song) async throws -> RemoteAudioSource)?
    /// Optional MP4/AAC last-resort fallback used if WebM/Opus fails to open or decode.
    public var remoteMP4FallbackStreamResolver: (@MainActor (Song) async throws -> RemoteAudioSource)?
    /// Optional background lossless upgrade resolver for Seamless Quality Upgrade mode.
    public var seamlessUpgradeResolver: (@MainActor (Song) async -> RemoteAudioSource?)?
    /// Optional on-demand video stream resolver invoked strictly when the user enables Music Video mode.
    public var videoStreamResolver: (@MainActor (Song) async -> (url: URL, headers: [String: String])?)?
    /// Optional music-only Autoplay refill provider invoked when reaching the end of the queue.
    public var autoplayRefillProvider: (@MainActor (Song, [Song]) async -> [Song])?
    /// Optional hook invoked whenever a track starts playing (used for Listening History & Replay stats).
    public var onTrackStarted: (@MainActor (Song) -> Void)?
    /// True while connected to a Listen Together party (keeps YouTube sync consistent and skips add-on swaps / video autoplay).
    public var isInListenTogetherParty: Bool = false

    public var currentSong: Song? { queue.currentSong }
    public var spectrumAnalyzer: SpectrumAnalyzer { renderState.spectrum }
    public var isUsingRemoteTransport: Bool { usingRemoteTransport }
    public var currentRouteSnapshot: AudioRouteSnapshot { sessionSupervisor.currentRoute }
    public private(set) var activeLoudnessGainDb: Double? = nil
    public private(set) var activeLoudnessSource: String? = nil

    /// Active audio decoder engine name for the Audio Pipeline pop-up.
    public var activeDecoderName: String {
        if activeFormat.isDSD {
            return activeFormat.isDoPActive
                ? "DSD over PCM (DoP)"
                : "DSD to PCM (native FIR decimator)"
        }
        if usingRemoteTransport {
            return "AVPlayer (CoreMedia)"
        }
        if activeWebMOpusStream != nil {
            return "WebM / Opus (CoreAudio)"
        }
        if activeProgressiveStream != nil {
            return "Progressive Lossless (CoreAudio)"
        }
        if activeLocalPlaybackURL != nil || currentSong?.localURL != nil {
            return "AVAudioFile (CoreAudio)"
        }
        return "—"
    }

    /// Concise negotiated output summary for the Audio Output flyout's Audio Pipeline row.
    public var activeOutputFormatSummary: String {
        AudioOutputLabelFormatter.pipelineRowSummary(for: activeFormat)
    }

    public private(set) var activeVideoPlayer: AVPlayer? = nil
    public private(set) var hasActiveVideoTrack: Bool = false
    public private(set) var isAppForeground: Bool = true
    public private(set) var isAudioHardwareSuspendedForIdle: Bool = false

    // MARK: - Sleep Timer
    public private(set) var sleepTimerEndDate: Date? = nil
    public private(set) var sleepTimerEndOfTrack: Bool = false
    public private(set) var sleepTimerRemainingSeconds: Int = 0
    public var isSleepTimerActive: Bool { sleepTimerEndOfTrack || sleepTimerEndDate != nil }
    public var sleepTimerStatusLabel: String? {
        if sleepTimerEndOfTrack { return "End of track" }
        guard sleepTimerEndDate != nil, sleepTimerRemainingSeconds > 0 else { return nil }
        let mins = sleepTimerRemainingSeconds / 60
        let secs = sleepTimerRemainingSeconds % 60
        if mins > 0 {
            return String(format: "%d:%02d", mins, secs)
        }
        return "\(secs)s"
    }

    /// Grace window before pausing `AVAudioEngine` and releasing `AVAudioSession` after user pauses
    /// in the foreground (keeps quick bit-perfect USB DAC pause/resume instant with zero re-clock pop).
    public var idleHardwareReleaseDelay: Duration = .seconds(8)
    /// Duration of the gentle volume fade-out before pausing when Sleep Timer Fade Out is enabled.
    public var sleepTimerFadeDuration: Duration = .seconds(3)

    private static let logger = Logger(subsystem: "com.rechord.app", category: "PlayerEngine")
    /// Dedicated non-cooperative queue for blocking PCM/Opus/FLAC decode loops so `Thread.sleep`
    /// and `NSCondition.wait` never occupy Swift's cooperative concurrency thread pool.
    nonisolated private static let decodeQueue = DispatchQueue(
        label: "com.rechord.audio.decode",
        qos: .userInitiated,
        attributes: .concurrent
    )

    private struct ManagedHandles: Sendable {
        var activeProgressiveStream: ProgressiveLosslessStream?
        var activeWebMOpusStream: ProgressiveWebMOpusStream?
        var resolveTask: Task<Void, Never>?
        var seamlessUpgradeTask: Task<Void, Never>?
        var sessionActivationTask: Task<Void, Never>?
        var sleepTimerTask: Task<Void, Never>?
        var autoplayRefillTask: Task<Void, Never>?
        var videoResolveTask: Task<Void, Never>?
        var decodeTask: DecodeCancellationToken?
        var clockTask: Task<Void, Never>?
        var idleReleaseTask: Task<Void, Never>?
        var activeSecurityScopedURL: URL?
    }

    private let sessionSupervisor = AudioSessionSupervisor()
    private let nowPlayingBridge = NowPlayingBridge()
    private let renderState: PlaybackRenderState
    private let remotePlayer = RemoteStreamPlayer()
    private let managedHandles = Mutex(ManagedHandles())

    private var usingRemoteTransport: Bool = false
    private var videoDisplayRequested: Bool = false
    private var spectrumRequested: Bool = false
    private var hasAttemptedFallbackForCurrentTrack: Bool = false
    private var activeLocalPlaybackURL: URL?
    private var trackLoadGeneration: UInt64 = 0
    // Mutated strictly on @MainActor; stopped/removed in deinit when no other references exist.
    @ObservationIgnored private nonisolated(unsafe) var engine: AVAudioEngine?
    @ObservationIgnored private var sourceNode: AVAudioSourceNode?
    @ObservationIgnored private var engineSampleRate: Double = 48_000
    @ObservationIgnored private nonisolated(unsafe) var configChangeObserver: NSObjectProtocol?

    private var activeProgressiveStream: ProgressiveLosslessStream? {
        get { managedHandles.withLock { $0.activeProgressiveStream } }
        set { managedHandles.withLock { $0.activeProgressiveStream = newValue } }
    }
    private var activeWebMOpusStream: ProgressiveWebMOpusStream? {
        get { managedHandles.withLock { $0.activeWebMOpusStream } }
        set { managedHandles.withLock { $0.activeWebMOpusStream = newValue } }
    }
    private var resolveTask: Task<Void, Never>? {
        get { managedHandles.withLock { $0.resolveTask } }
        set { managedHandles.withLock { $0.resolveTask = newValue } }
    }
    private var seamlessUpgradeTask: Task<Void, Never>? {
        get { managedHandles.withLock { $0.seamlessUpgradeTask } }
        set { managedHandles.withLock { $0.seamlessUpgradeTask = newValue } }
    }
    private var sessionActivationTask: Task<Void, Never>? {
        get { managedHandles.withLock { $0.sessionActivationTask } }
        set { managedHandles.withLock { $0.sessionActivationTask = newValue } }
    }
    private var sleepTimerTask: Task<Void, Never>? {
        get { managedHandles.withLock { $0.sleepTimerTask } }
        set { managedHandles.withLock { $0.sleepTimerTask = newValue } }
    }
    private var autoplayRefillTask: Task<Void, Never>? {
        get { managedHandles.withLock { $0.autoplayRefillTask } }
        set { managedHandles.withLock { $0.autoplayRefillTask = newValue } }
    }
    private var videoResolveTask: Task<Void, Never>? {
        get { managedHandles.withLock { $0.videoResolveTask } }
        set { managedHandles.withLock { $0.videoResolveTask = newValue } }
    }
    private var decodeTask: DecodeCancellationToken? {
        get { managedHandles.withLock { $0.decodeTask } }
        set { managedHandles.withLock { $0.decodeTask = newValue } }
    }
    private var clockTask: Task<Void, Never>? {
        get { managedHandles.withLock { $0.clockTask } }
        set { managedHandles.withLock { $0.clockTask = newValue } }
    }
    private var idleReleaseTask: Task<Void, Never>? {
        get { managedHandles.withLock { $0.idleReleaseTask } }
        set { managedHandles.withLock { $0.idleReleaseTask = newValue } }
    }
    private var activeSecurityScopedURL: URL? {
        get { managedHandles.withLock { $0.activeSecurityScopedURL } }
        set { managedHandles.withLock { $0.activeSecurityScopedURL = newValue } }
    }

    public init(settings: AppSettings) {
        self.settings = settings
        self.renderState = PlaybackRenderState(sampleRate: 48_000)
        self.fidelityAssessment = AudioFidelity.assess(AudioFidelity.Inputs(routeKind: .speaker))

        remotePlayer.onTrackEnded = { [weak self] in
            guard let self, !self.isBuffering, self.resolveTask == nil else { return }
            self.skipNext(manual: false)
        }
        remotePlayer.onVideoStateChanged = { [weak self] hasVideo, activePlayer in
            guard let self else { return }
            self.hasActiveVideoTrack = hasVideo
            self.activeVideoPlayer = activePlayer
        }
        remotePlayer.onMeasuredFormat = { [weak self] measured in
            guard let self, self.usingRemoteTransport else { return }
            let nextCodec = measured.codecName ?? self.activeFormat.codecName
            let nextIsLossless: Bool = {
                guard let c = nextCodec?.lowercased() else { return false }
                return ["flac", "alac", "wav", "aiff", "pcm", "dsd"].contains { c.contains($0) }
            }()
            self.activeFormat = PlaybackAudioFormat(
                codecName: nextCodec,
                sourceSampleRateHz: measured.sampleRateHz ?? self.activeFormat.sourceSampleRateHz,
                outputSampleRateHz: self.activeFormat.outputSampleRateHz,
                sourceBitDepth: nextIsLossless ? (measured.bitDepth ?? self.activeFormat.sourceBitDepth) : nil,
                outputBitDepth: self.activeFormat.outputBitDepth,
                bitrateKbps: measured.bitrateKbps ?? self.activeFormat.bitrateKbps,
                channelCount: measured.channelCount ?? self.activeFormat.channelCount,
                routeKind: self.activeFormat.routeKind,
                outputPortName: self.activeFormat.outputPortName,
                systemOutputVolume: self.activeFormat.systemOutputVolume,
                isDSD: self.activeFormat.isDSD,
                isDoPActive: self.activeFormat.isDoPActive,
                isDolbyAtmos: measured.isDolbyAtmos || self.activeFormat.isDolbyAtmos
            )
            self.recomputeFidelity()
        }
        remotePlayer.onPlaybackError = { [weak self] message in
            guard let self else { return }
            Self.logger.error("AVPlayer playback error: \(message, privacy: .public)")
            if self.activeStreamSourceKind == .addon,
               !self.hasAttemptedFallbackForCurrentTrack,
               let song = self.currentSong,
               song.sourceKind == .youtube,
               let fallbackResolver = self.remoteFallbackStreamResolver {
                self.hasAttemptedFallbackForCurrentTrack = true
                let resumeAt = self.clock.currentTime > 1.0 ? self.clock.currentTime : nil
                self.remotePlayer.stop()
                self.isBuffering = true
                self.lastError = nil
                self.resolveTask?.cancel()
                self.resolveTask = Task { @MainActor [weak self] in
                    guard let self else { return }
                    do {
                        let fallback = try await fallbackResolver(song)
                        if Task.isCancelled || self.currentSong?.videoId != song.videoId { return }
                        await self.activateAndPlayRemote(resolved: fallback, for: song, startAtSeconds: resumeAt, notifyStarted: false)
                    } catch {
                        if Task.isCancelled { return }
                        self.isPlaying = false
                        self.isBuffering = false
                        self.lastError = message
                        self.clockTask?.cancel()
                        self.clockTask = nil
                        self.updateNowPlayingMetadata()
                    }
                }
                return
            }
            self.isPlaying = false
            self.isBuffering = false
            self.lastError = message
            self.clockTask?.cancel()
            self.clockTask = nil
            self.updateNowPlayingMetadata()
        }

        setupObservers()
        nowPlayingBridge.configureRemoteCommands(RemoteCommandHandlers(
            play: { [weak self] in self?.resume() },
            pause: { [weak self] in self?.pause() },
            togglePlayPause: { [weak self] in self?.togglePlayPause() },
            next: { [weak self] in self?.skipNext(manual: true) },
            previous: { [weak self] in self?.skipPrevious() },
            seek: { [weak self] seconds in self?.seek(to: seconds) }
        ))
        syncDspSettings()
        recomputeFidelity()
    }

    deinit {
        if let observer = configChangeObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        let handles = managedHandles.withLock { state -> ManagedHandles in
            let old = state
            state = ManagedHandles()
            return old
        }
        handles.resolveTask?.cancel()
        handles.seamlessUpgradeTask?.cancel()
        handles.sessionActivationTask?.cancel()
        handles.sleepTimerTask?.cancel()
        handles.autoplayRefillTask?.cancel()
        handles.videoResolveTask?.cancel()
        handles.decodeTask?.cancel()
        handles.clockTask?.cancel()
        handles.idleReleaseTask?.cancel()
        handles.activeProgressiveStream?.cancel()
        handles.activeWebMOpusStream?.cancel()
        engine?.stop()
        if let url = handles.activeSecurityScopedURL {
            url.stopAccessingSecurityScopedResource()
        }
    }

    // MARK: - Local Only Mode Policy (Android QueueAutoplay.kt Parity)

    /// Returns true if `song` can be played strictly on-device without online network streaming
    /// (local library files or already-downloaded offline copies with a `file://` URL).
    public static func isLocallyPlayable(_ song: Song) -> Bool {
        guard let url = song.localURL else { return false }
        return url.isFileURL
    }

    private var isLocalOnlyMode: Bool {
        settings.appMode == .localOnly
    }

    /// Immediately purges online tracks and stops/blocks online playback when switching to Local Only mode
    /// (matches Android `QueueAutoplay.purgeOnlineTracksForLocalOnlyMode()`).
    public func purgeOnlineTracksForLocalOnlyMode() {
        autoplayRefillTask?.cancel()
        autoplayRefillTask = nil
        resolveTask?.cancel()
        resolveTask = nil
        seamlessUpgradeTask?.cancel()
        seamlessUpgradeTask = nil
        videoResolveTask?.cancel()
        videoResolveTask = nil
        isUpgradingQuality = false

        let previousSong = currentSong
        let previousWasOnline = previousSong.map { !Self.isLocallyPlayable($0) } ?? false
        let keptItems = queue.items.filter { song in
            song.queueTier != .autoplay && Self.isLocallyPlayable(song)
        }

        if keptItems.count == queue.items.count && !previousWasOnline {
            return
        }

        if keptItems.isEmpty {
            queue = QueueState(repeatMode: queue.repeatMode)
            stop()
            lastError = nil
            return
        }

        // Preserve the currently playing local track if it survived; otherwise point at the first
        // remaining local track in a paused state without unexpectedly auto-starting audio.
        let newIndex: Int
        if let previousSong,
           !previousWasOnline,
           let survivingIdx = keptItems.firstIndex(where: { $0.id == previousSong.id }) {
            newIndex = survivingIdx
        } else {
            newIndex = 0
        }

        queue = QueueState(
            items: keptItems,
            currentIndex: newIndex,
            isShuffled: queue.isShuffled,
            repeatMode: queue.repeatMode
        )

        if previousWasOnline {
            // Stop the active online transport cleanly and settle paused on the remaining local track.
            stop()
            lastError = nil
            if let surviving = currentSong {
                clock.reset(duration: surviving.durationSeconds ?? 0)
                updateNowPlayingMetadata()
            }
        }
    }

    // MARK: - Queue & Transport Controls

    public func playCollection(_ songs: [Song], startIndex: Int = 0, shuffle: Bool = false) {
        let effectiveSongs: [Song]
        let effectiveStartIndex: Int
        if isLocalOnlyMode {
            let targetId = songs.indices.contains(startIndex) ? songs[startIndex].id : nil
            let localOnly = songs.filter(Self.isLocallyPlayable)
            guard !localOnly.isEmpty else {
                lastError = "Online streaming is disabled in Local Only mode."
                return
            }
            effectiveSongs = localOnly
            if let targetId, let matchedIdx = localOnly.firstIndex(where: { $0.id == targetId }) {
                effectiveStartIndex = matchedIdx
            } else {
                effectiveStartIndex = 0
            }
        } else {
            effectiveSongs = songs
            effectiveStartIndex = startIndex
        }
        queue = QueueEngine.startContext(
            songs: effectiveSongs,
            startIndex: effectiveStartIndex,
            shuffle: shuffle,
            repeatMode: queue.repeatMode
        )
        loadAndPlayCurrent()
    }

    public func playNext(_ song: Song) {
        if isLocalOnlyMode && !Self.isLocallyPlayable(song) {
            lastError = "Online streaming is disabled in Local Only mode."
            return
        }
        let wasEmpty = queue.currentSong == nil
        queue = QueueEngine.playNext(song, in: queue)
        if wasEmpty { loadAndPlayCurrent() }
    }

    public func addToQueue(_ song: Song) {
        if isLocalOnlyMode && !Self.isLocallyPlayable(song) {
            lastError = "Online streaming is disabled in Local Only mode."
            return
        }
        let wasEmpty = queue.currentSong == nil
        queue = QueueEngine.addToQueue(song, in: queue)
        if wasEmpty { loadAndPlayCurrent() }
    }

    public func removeFromQueue(at index: Int) {
        let removedCurrent = (index == queue.currentIndex)
        queue = QueueEngine.remove(at: index, in: queue)
        if removedCurrent {
            if queue.currentSong != nil {
                loadAndPlayCurrent()
            } else {
                stop()
            }
        }
    }

    public func moveQueueItem(from source: Int, to destination: Int) {
        queue = QueueEngine.move(from: source, to: destination, in: queue)
    }

    public func jumpToQueueIndex(_ index: Int) {
        guard queue.items.indices.contains(index) else { return }
        queue.currentIndex = index
        loadAndPlayCurrent()
    }

    public func toggleShuffle() {
        queue = QueueEngine.toggleShuffle(in: queue)
    }

    public func cycleRepeatMode() {
        queue.repeatMode = queue.repeatMode.next
    }

    public func clearQueue() {
        guard let current = queue.currentSong else {
            queue = QueueState(items: [], currentIndex: 0, isShuffled: false, repeatMode: queue.repeatMode)
            return
        }
        queue = QueueState(
            items: [current],
            currentIndex: 0,
            isShuffled: false,
            repeatMode: queue.repeatMode
        )
    }

    // MARK: - Sleep Timer Controls

    public func setSleepTimer(_ preset: SleepTimerPreset) {
        sleepTimerTask?.cancel()
        sleepTimerTask = nil
        restoreUnityOutputVolume()
        switch preset {
        case .off:
            sleepTimerEndDate = nil
            sleepTimerEndOfTrack = false
            sleepTimerRemainingSeconds = 0
        case .endOfTrack:
            sleepTimerEndDate = nil
            sleepTimerEndOfTrack = true
            sleepTimerRemainingSeconds = 0
        case .minutes(let mins):
            let clampedMins = min(720, max(1, mins))
            let end = Date().addingTimeInterval(TimeInterval(clampedMins * 60))
            sleepTimerEndOfTrack = false
            sleepTimerEndDate = end
            sleepTimerRemainingSeconds = clampedMins * 60
            sleepTimerTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    guard let self, let target = self.sleepTimerEndDate else { return }
                    let remaining = Int(ceil(target.timeIntervalSinceNow))
                    if remaining <= 0 {
                        self.sleepTimerRemainingSeconds = 0
                        self.sleepTimerEndDate = nil
                        await self.finishSleepTimerPlayback()
                        self.sleepTimerTask = nil
                        return
                    }
                    self.sleepTimerRemainingSeconds = remaining
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        }
    }

    /// Gently fades playback output gain to zero when `settings.sleepTimerFadeOut` is enabled,
    /// then pauses and restores unity gain for the next manual Play.
    internal func finishSleepTimerPlayback() async {
        if settings.sleepTimerFadeOut && isPlaying {
            let steps = 20
            let stepDuration = sleepTimerFadeDuration / steps
            for step in 1...steps {
                if Task.isCancelled || !isPlaying {
                    restoreUnityOutputVolume()
                    return
                }
                let gain = Float(steps - step) / Float(steps)
                applyPlaybackOutputVolume(gain)
                do {
                    try await Task.sleep(for: stepDuration)
                } catch {
                    restoreUnityOutputVolume()
                    return
                }
            }
        }
        pause()
        restoreUnityOutputVolume()
    }

    private func applyPlaybackOutputVolume(_ gain: Float) {
        let clamped = max(0, min(1, gain))
        remotePlayer.setVolume(clamped)
        engine?.mainMixerNode.outputVolume = clamped
    }

    private func restoreUnityOutputVolume() {
        applyPlaybackOutputVolume(1.0)
    }

    public func cancelSleepTimer() {
        setSleepTimer(.off)
    }

    public func togglePlayPause() {
        if isPlaying || (wantsPlayback && isBuffering) {
            pause()
        } else {
            resume()
        }
    }

    /// Updates foreground visibility so background playback keeps bit-perfect audio uninterrupted
    /// while eliminating unnecessary UI timers, spectrum writes, and muted video decoding.
    public func setAppForeground(_ foreground: Bool) {
        guard isAppForeground != foreground else { return }
        isAppForeground = foreground

        if !foreground {
            // Stop hardware video decode immediately when screen locks or app leaves foreground.
            remotePlayer.setVideoVisible(false)
            syncSpectrumCaptureState()
            if !isPlaying {
                // App is paused in background: release audio hardware & session quickly so iOS can suspend.
                scheduleIdleHardwareRelease(delay: .milliseconds(500))
            } else {
                // Reconfigure clock loop to low-power background cadence (0 Hz remote / adaptive local).
                startClockLoop()
            }
        } else {
            remotePlayer.setVideoVisible(videoDisplayRequested)
            syncSpectrumCaptureState()
            if isPlaying {
                refreshClockImmediately()
                startClockLoop()
            }
        }
    }

    /// Controls lazy attachment of the muted Music Video `AVPlayer` so zero video bandwidth or
    /// hardware decode power is used unless the user is actively watching video in the foreground.
    public func setVideoDisplayActive(_ active: Bool) {
        videoDisplayRequested = active
        let shouldShow = active && isAppForeground
        remotePlayer.setVideoVisible(shouldShow)
        if shouldShow && !usingRemoteTransport {
            remotePlayer.syncVideoToExternalClock(seconds: clock.currentTime, playing: isPlaying, forceSeek: true)
        }
        videoResolveTask?.cancel()
        videoResolveTask = nil
        if shouldShow,
           !remotePlayer.hasPendingVideoSource,
           let song = currentSong,
           song.sourceKind != .local,
           let resolver = videoStreamResolver {
            let expectedVideoId = song.videoId
            let loadGen = trackLoadGeneration
            videoResolveTask = Task { @MainActor [weak self] in
                guard let resolved = await resolver(song) else { return }
                guard let self,
                      !Task.isCancelled,
                      self.trackLoadGeneration == loadGen,
                      self.currentSong?.videoId == expectedVideoId,
                      self.videoDisplayRequested,
                      self.isAppForeground else { return }
                self.remotePlayer.attachOnDemandVideo(
                    url: resolved.url,
                    headers: resolved.headers,
                    externalSeconds: self.usingRemoteTransport ? nil : self.clock.currentTime,
                    externalPlaying: self.usingRemoteTransport ? nil : self.isPlaying
                )
            }
        }
    }

    /// Enables or disables real-time read-only spectrum & heard-bass capture (disabled in background or when unused).
    public func setSpectrumActive(_ active: Bool) {
        spectrumRequested = active
        syncSpectrumCaptureState()
    }

    private func syncSpectrumCaptureState() {
        // Read-only observation never modifies PCM samples, so it stays active even in Pure Path
        // (matching Android PrecisionAudioSink / HeardSpectrum), disabled only in background or when unused.
        let enabled = spectrumRequested && isAppForeground
        renderState.setSpectrumEnabled(enabled)
        remotePlayer.setSpectrumEnabled(enabled)
    }

    private func syncOutputLatency() {
        let sessionLatency = sessionSupervisor.currentRoute.outputLatencySeconds
        let sourceLatency = sourceNode?.outputPresentationLatency ?? 0
        let outputLatency = engine?.outputNode.presentationLatency ?? 0
        let effectiveSeconds = max(0, max(sessionLatency, max(sourceLatency, outputLatency)))
        renderState.setOutputLatencyUs(Int64((effectiveSeconds * 1_000_000.0).rounded()))
    }

    /// Samples the live latency-compensated heard bass loudness `[0...1]` matching Android `HeardSpectrum.bass()`,
    /// or returns `-1` when unheard, stale, paused, or unavailable.
    public func sampleBassEnergy() -> Float {
        guard isPlaying, isAppForeground else {
            return -1
        }
        if usingRemoteTransport {
            return remotePlayer.sampleBassEnergy()
        }
        return renderState.heardBass.readBass(atTimeUs: MachHostClock.nowMicros())
    }

    public func pause() {
        wantsPlayback = false
        sessionActivationTask?.cancel()
        sessionActivationTask = nil
        autoplayRefillTask?.cancel()
        autoplayRefillTask = nil
        if resolveTask != nil {
            resolveTask?.cancel()
            resolveTask = nil
        }
        isBuffering = false
        isPlaying = false
        clockTask?.cancel()
        clockTask = nil
        if usingRemoteTransport {
            remotePlayer.pause()
        } else {
            renderState.setPlaying(false)
            remotePlayer.syncVideoToExternalClock(seconds: clock.currentTime, playing: false)
        }
        updateNowPlayingMetadata()
        // Keep USB DAC / AVAudioEngine warm briefly in foreground for pop-free quick resume,
        // then pause engine & deactivate AVAudioSession so iOS and DAC enter low-power sleep.
        scheduleIdleHardwareRelease(delay: isAppForeground ? idleHardwareReleaseDelay : .milliseconds(500))
    }

    public func resume() {
        guard let song = currentSong else { return }
        if isLocalOnlyMode && !Self.isLocallyPlayable(song) {
            purgeOnlineTracksForLocalOnlyMode()
            return
        }
        wantsPlayback = true
        cancelIdleHardwareRelease()
        sessionActivationTask?.cancel()
        sessionActivationTask = nil
        restoreUnityOutputVolume()
        if usingRemoteTransport {
            if remotePlayer.audioPlayer == nil {
                loadAndPlayCurrent()
                return
            }
            isPlaying = true
            if isAudioHardwareSuspendedForIdle {
                isAudioHardwareSuspendedForIdle = false
                let preferredRate = activeFormat.sourceSampleRateHz
                sessionActivationTask = Task { @MainActor [weak self] in
                    guard let self else { return }
                    _ = await self.sessionSupervisor.activateAsync(
                        preferredSampleRateHz: preferredRate,
                        matchNativeRate: false
                    )
                    guard !Task.isCancelled, self.isPlaying, self.usingRemoteTransport else { return }
                    self.remotePlayer.play()
                    self.startClockLoop()
                    self.updateNowPlayingMetadata()
                }
                return
            }
            remotePlayer.play()
            startClockLoop()
            updateNowPlayingMetadata()
            return
        }
        if engine == nil {
            loadAndPlayCurrent()
            return
        }
        isPlaying = true
        if isAudioHardwareSuspendedForIdle {
            isAudioHardwareSuspendedForIdle = false
            let preferredRate = activeFormat.sourceSampleRateHz
            let matchRate = settings.nativeSampleRateMatching || settings.purePathBitPerfect
            sessionActivationTask = Task { @MainActor [weak self] in
                guard let self else { return }
                _ = await self.sessionSupervisor.activateAsync(
                    preferredSampleRateHz: preferredRate,
                    matchNativeRate: matchRate
                )
                guard !Task.isCancelled, self.isPlaying, !self.usingRemoteTransport else { return }
                self.startEngineIfNeeded()
                self.renderState.setPlaying(true)
                self.remotePlayer.syncVideoToExternalClock(seconds: self.clock.currentTime, playing: true, forceSeek: true)
                self.startClockLoop()
                self.updateNowPlayingMetadata()
            }
            return
        }
        startEngineIfNeeded()
        renderState.setPlaying(true)
        remotePlayer.syncVideoToExternalClock(seconds: clock.currentTime, playing: true, forceSeek: true)
        startClockLoop()
        updateNowPlayingMetadata()
    }

    public func stop() {
        wantsPlayback = false
        trackLoadGeneration &+= 1
        cancelIdleHardwareRelease()
        sessionActivationTask?.cancel()
        sessionActivationTask = nil
        resolveTask?.cancel()
        resolveTask = nil
        seamlessUpgradeTask?.cancel()
        seamlessUpgradeTask = nil
        autoplayRefillTask?.cancel()
        autoplayRefillTask = nil
        videoResolveTask?.cancel()
        videoResolveTask = nil
        hasAttemptedFallbackForCurrentTrack = false
        isUpgradingQuality = false
        isBuffering = false
        activeStreamSourceKind = nil
        activeStreamSourceName = nil
        activeProgressiveStream?.cancel()
        activeProgressiveStream = nil
        activeWebMOpusStream?.cancel()
        activeWebMOpusStream = nil
        activeLocalPlaybackURL = nil
        decodeTask?.cancel()
        decodeTask = nil
        clockTask?.cancel()
        clockTask = nil
        isPlaying = false
        usingRemoteTransport = false
        remotePlayer.stop()
        renderState.setPlaying(false)
        spectrumRequested = false
        syncSpectrumCaptureState()
        renderState.ring.reset()
        teardownEngine()
        sessionSupervisor.deactivate()
        isAudioHardwareSuspendedForIdle = true
        releaseSecurityScopedResource()
        clock.reset(duration: 0)
        nowPlayingBridge.updateNowPlaying(song: nil, elapsedSeconds: 0, durationSeconds: 0, isPlaying: false)
    }

    public func skipNext(manual: Bool = true) {
        if !manual && sleepTimerEndOfTrack {
            sleepTimerEndOfTrack = false
            pause()
            return
        }
        if let nextIdx = queue.nextIndex(manual: manual) {
            queue.currentIndex = nextIdx
            loadAndPlayCurrent()
            return
        }
        // End of queue: if Autoplay is enabled (`!dontRepeatSongs`), extend with music-only RDAMVM tracks.
        if !isLocalOnlyMode,
           !settings.dontRepeatSongs,
           let seed = currentSong,
           seed.sourceKind != .local,
           let refill = autoplayRefillProvider {
            autoplayRefillTask?.cancel()
            let existing = queue.items
            let seedId = seed.videoId
            isBuffering = true
            isPlaying = false
            wantsPlayback = true
            remotePlayer.stop()
            clockTask?.cancel()
            clockTask = nil
            autoplayRefillTask = Task { @MainActor [weak self] in
                let additions = await refill(seed, existing)
                guard let self, !Task.isCancelled, !self.isLocalOnlyMode else { return }
                self.autoplayRefillTask = nil
                guard self.currentSong?.videoId == seedId else { return }
                guard !additions.isEmpty else {
                    self.isBuffering = false
                    self.wantsPlayback = false
                    self.pause()
                    return
                }
                let previousCount = self.queue.items.count
                self.queue = QueueEngine.appendAutoplay(additions, in: self.queue)
                if self.queue.items.indices.contains(previousCount) {
                    self.queue.currentIndex = previousCount
                    self.loadAndPlayCurrent()
                } else {
                    self.isBuffering = false
                    self.pause()
                }
            }
            return
        }
        pause()
    }

    public func skipPrevious() {
        if clock.currentTime > 3.0 {
            seek(to: 0)
            return
        }
        guard let prevIdx = queue.previousIndex() else {
            seek(to: 0)
            return
        }
        queue.currentIndex = prevIdx
        loadAndPlayCurrent()
    }

    public func seek(to seconds: Double) {
        guard let song = currentSong else { return }
        let clamped = max(0, min(clock.duration > 0 ? clock.duration : seconds, seconds))
        clock.currentTime = clamped
        if usingRemoteTransport {
            remotePlayer.seek(to: clamped)
            updateNowPlayingMetadata()
            return
        }
        if let progressive = activeProgressiveStream {
            restartProgressiveDecode(stream: progressive, startOffsetSeconds: clamped, autoPlay: isPlaying)
            remotePlayer.syncVideoToExternalClock(seconds: clamped, playing: isPlaying, forceSeek: true)
            updateNowPlayingMetadata()
            return
        }
        if let webmOpus = activeWebMOpusStream {
            restartWebMOpusDecode(stream: webmOpus, startOffsetSeconds: clamped, autoPlay: isPlaying)
            remotePlayer.syncVideoToExternalClock(seconds: clamped, playing: isPlaying, forceSeek: true)
            updateNowPlayingMetadata()
            return
        }
        guard let url = activeLocalPlaybackURL ?? song.localURL else { return }
        startDecoding(url: url, song: song, startOffsetSeconds: clamped, autoPlay: isPlaying)
        updateNowPlayingMetadata()
    }

    /// Syncs EQ, Pure Path, and ReplayGain settings atomically to the real-time audio thread.
    public func syncDspSettings() {
        let bypass = settings.purePathBitPerfect
        let rgEnabled = settings.replayGainEnabled && settings.replayGainMode != .off
        let eqOn = !bypass && (settings.eqEnabled || rgEnabled)
        let curve = settings.eqEnabled && !bypass ? settings.activeEqCurve : .flat
        let rgInfo: (db: Float, source: String?) = {
            guard !bypass && rgEnabled else { return (0, nil) }
            switch settings.replayGainMode {
            case .off:
                return (0, nil)
            case .track:
                if let trackDb = currentSong?.replayGainTrackDb {
                    return (trackDb, "ReplayGain Track")
                }
                if let albumDb = currentSong?.replayGainAlbumDb {
                    return (albumDb, "ReplayGain Album")
                }
                return (0, nil)
            case .album:
                if let albumDb = currentSong?.replayGainAlbumDb {
                    return (albumDb, "ReplayGain Album")
                }
                if let trackDb = currentSong?.replayGainTrackDb {
                    return (trackDb, "ReplayGain Track")
                }
                return (0, nil)
            }
        }()
        let rgDb = rgInfo.db
        activeLoudnessGainDb = rgInfo.source != nil ? Double(rgDb) : nil
        activeLoudnessSource = rgInfo.source
        renderState.eq.apply(enabled: eqOn, curve: curve, replayGainDb: rgDb)
        syncSpectrumCaptureState()
        recomputeFidelity()
    }

    // MARK: - Internal Playback Pipeline

    private func loadAndPlayCurrent() {
        trackLoadGeneration &+= 1
        let loadGen = trackLoadGeneration
        cancelIdleHardwareRelease()
        sessionActivationTask?.cancel()
        sessionActivationTask = nil
        isAudioHardwareSuspendedForIdle = false
        lastError = nil
        resolveTask?.cancel()
        resolveTask = nil
        seamlessUpgradeTask?.cancel()
        seamlessUpgradeTask = nil
        autoplayRefillTask?.cancel()
        autoplayRefillTask = nil
        videoResolveTask?.cancel()
        videoResolveTask = nil
        hasAttemptedFallbackForCurrentTrack = false
        isUpgradingQuality = false
        activeProgressiveStream?.cancel()
        activeProgressiveStream = nil
        activeWebMOpusStream?.cancel()
        activeWebMOpusStream = nil
        activeLocalPlaybackURL = nil
        restoreUnityOutputVolume()
        // Clear previous track's format immediately so stale quality badges never leak across tracks.
        let currentRoute = sessionSupervisor.currentRoute
        activeFormat = PlaybackAudioFormat(
            routeKind: currentRoute.routeKind,
            outputPortName: currentRoute.portName,
            systemOutputVolume: currentRoute.systemOutputVolume
        )
        guard let song = currentSong else {
            stop()
            return
        }
        wantsPlayback = true
        if let url = song.localURL, url.isFileURL {
            usingRemoteTransport = false
            activeStreamSourceKind = song.sourceKind
            activeStreamSourceName = song.sourceKind == .download ? "Downloads" : "Local Music"
            clockTask?.cancel()
            clockTask = nil
            isPlaying = false
            remotePlayer.stop()
            startDecoding(url: url, song: song, startOffsetSeconds: 0, autoPlay: true)
            return
        }
        if isLocalOnlyMode {
            wantsPlayback = false
            isPlaying = false
            isBuffering = false
            remotePlayer.stop()
            lastError = "Online streaming is disabled in Local Only mode."
            updateNowPlayingMetadata()
            return
        }
        guard let resolver = remoteStreamResolver else {
            lastError = "No playable audio source URL for \(song.title)."
            isPlaying = false
            isBuffering = false
            wantsPlayback = false
            return
        }

        // Immediately silence & detach any outgoing remote/local playback before resolving the next track
        // so the previous track never keeps playing or ticks stale progress during track switches.
        decodeTask?.cancel()
        decodeTask = nil
        clockTask?.cancel()
        clockTask = nil
        renderState.setPlaying(false)
        teardownEngine()
        remotePlayer.stop()
        usingRemoteTransport = true
        activeStreamSourceKind = song.sourceKind
        activeStreamSourceName = nil
        isPlaying = false
        isBuffering = true
        clock.reset(duration: song.durationSeconds ?? 0)
        updateNowPlayingMetadata()

        resolveTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.trackLoadGeneration == loadGen {
                    self.resolveTask = nil
                }
            }
            do {
                let resolved = try await resolver(song)
                if Task.isCancelled || self.trackLoadGeneration != loadGen || self.currentSong?.videoId != song.videoId {
                    return
                }
                let shouldPlay = self.wantsPlayback
                if resolved.url.isFileURL {
                    self.usingRemoteTransport = false
                    self.activeStreamSourceKind = .download
                    self.activeStreamSourceName = "Downloads"
                    self.remotePlayer.stop()
                    self.startDecoding(url: resolved.url, song: song, startOffsetSeconds: 0, autoPlay: shouldPlay)
                    return
                }
                await self.activateAndPlayRemote(
                    resolved: resolved,
                    for: song,
                    startAtSeconds: nil,
                    notifyStarted: true,
                    autoPlay: shouldPlay,
                    loadGeneration: loadGen
                )
                guard !Task.isCancelled, self.trackLoadGeneration == loadGen else { return }
                if self.videoDisplayRequested,
                   self.isAppForeground,
                   !self.remotePlayer.hasPendingVideoSource {
                    self.setVideoDisplayActive(true)
                }
                let keepAsMusicVideo = song.isVideo && !self.settings.preferAudioOnly
                if resolved.sourceKind == .youtube,
                   self.settings.seamlessQualityUpgrade,
                   !self.settings.directSourceStream,
                   !self.isInListenTogetherParty,
                   !keepAsMusicVideo,
                   let upgrader = self.seamlessUpgradeResolver {
                    self.isUpgradingQuality = true
                    self.seamlessUpgradeTask = Task { @MainActor [weak self] in
                        defer {
                            self?.isUpgradingQuality = false
                        }
                        guard let self else { return }
                        guard let upgraded = await upgrader(song) else { return }
                        guard !Task.isCancelled,
                              self.trackLoadGeneration == loadGen,
                              self.currentSong?.videoId == song.videoId,
                              self.activeStreamSourceKind != .addon else { return }
                        let resumePos = self.clock.currentTime
                        let wasPlaying = self.isPlaying && self.wantsPlayback
                        await self.activateAndPlayRemote(
                            resolved: upgraded,
                            for: song,
                            startAtSeconds: resumePos > 0.5 ? resumePos : nil,
                            notifyStarted: false,
                            autoPlay: wasPlaying,
                            loadGeneration: loadGen
                        )
                    }
                }
            } catch {
                if Task.isCancelled || self.trackLoadGeneration != loadGen { return }
                self.isBuffering = false
                self.isPlaying = false
                self.wantsPlayback = false
                self.isUpgradingQuality = false
                self.lastError = error.localizedDescription
                self.updateNowPlayingMetadata()
            }
        }
    }

    private func activateAndPlayRemote(
        resolved: RemoteAudioSource,
        for song: Song,
        startAtSeconds: Double?,
        notifyStarted: Bool,
        autoPlay: Bool = true,
        loadGeneration: UInt64? = nil
    ) async {
        guard settings.appMode != .localOnly else { return }
        // Route verified remote lossless streams (FLAC / ALAC / WAV / AIFF) through CoreAudio AVAudioEngine
        // so raw HTTP FLAC plays natively with full bit-perfect / DSP / ReplayGain / Spectrum support.
        if ProgressiveLosslessStream.supportsCoreAudioStreaming(codecName: resolved.codecName) {
            await activateAndPlayProgressiveLossless(
                resolved: resolved,
                for: song,
                startAtSeconds: startAtSeconds,
                notifyStarted: notifyStarted,
                autoPlay: autoPlay,
                loadGeneration: loadGeneration
            )
            return
        }

        // Route YouTube Music WebM/Opus (`audio/webm; codecs="opus"`, itag 251) through our EBML demuxer +
        // Apple AudioToolbox `kAudioFormatOpus` decoder into CoreAudio AVAudioEngine for full Opus fidelity,
        // EQ, ReplayGain, Spectrum, and seeking — with automatic fallback to MP4/AAC if Opus fails.
        if ProgressiveWebMOpusStream.shouldUseWebMOpusStreamer(
            codecName: resolved.codecName,
            mimeType: resolved.mimeType,
            url: resolved.url
        ) {
            await activateAndPlayProgressiveWebMOpus(
                resolved: resolved,
                for: song,
                startAtSeconds: startAtSeconds,
                notifyStarted: notifyStarted,
                autoPlay: autoPlay,
                loadGeneration: loadGeneration
            )
            return
        }

        activeProgressiveStream?.cancel()
        activeProgressiveStream = nil
        activeWebMOpusStream?.cancel()
        activeWebMOpusStream = nil
        activeLocalPlaybackURL = nil
        decodeTask?.cancel()
        decodeTask = nil
        renderState.setPlaying(false)
        teardownEngine()
        usingRemoteTransport = true

        let route = await sessionSupervisor.activateAsync(
            preferredSampleRateHz: resolved.sampleRateHz,
            matchNativeRate: false
        )
        if Task.isCancelled || currentSong?.videoId != song.videoId { return }
        if let loadGeneration, trackLoadGeneration != loadGeneration { return }
        let effectiveAutoPlay = autoPlay && wantsPlayback
        restoreUnityOutputVolume()
        activeStreamSourceKind = resolved.sourceKind
        activeStreamSourceName = resolved.sourceName
        let lowerCodec = resolved.codecName.lowercased()
        let isAtmos = lowerCodec.contains("ec-3") || lowerCodec.contains("eac3") || lowerCodec.contains("atmos") || lowerCodec.contains("ac-4")
        activeFormat = PlaybackAudioFormat(
            codecName: resolved.codecName,
            sourceSampleRateHz: resolved.sampleRateHz ?? 48_000,
            outputSampleRateHz: route.hardwareSampleRateHz,
            sourceBitDepth: resolved.isLossless ? resolved.bitDepth : nil,
            outputBitDepth: 32,
            bitrateKbps: resolved.bitrateKbps > 0 ? resolved.bitrateKbps : nil,
            channelCount: 2,
            routeKind: route.routeKind,
            outputPortName: route.portName,
            systemOutputVolume: route.systemOutputVolume,
            isDSD: false,
            isDoPActive: false,
            isDolbyAtmos: isAtmos
        )
        recomputeFidelity()
        remotePlayer.load(source: resolved, autoPlay: effectiveAutoPlay, startAtSeconds: startAtSeconds)
        isBuffering = false
        isPlaying = effectiveAutoPlay
        if notifyStarted && effectiveAutoPlay {
            onTrackStarted?(song)
        }
        startClockLoop()
        updateNowPlayingMetadata()
    }

    private func activateAndPlayProgressiveLossless(
        resolved: RemoteAudioSource,
        for song: Song,
        startAtSeconds: Double?,
        notifyStarted: Bool,
        autoPlay: Bool,
        loadGeneration: UInt64? = nil
    ) async {
        remotePlayer.stop()
        activeProgressiveStream?.cancel()
        activeProgressiveStream = nil
        activeWebMOpusStream?.cancel()
        activeWebMOpusStream = nil
        activeLocalPlaybackURL = nil
        decodeTask?.cancel()
        decodeTask = nil
        isBuffering = true

        let stream = ProgressiveLosslessStream(
            url: resolved.url,
            headers: resolved.headers,
            codecName: resolved.codecName
        )
        activeProgressiveStream = stream

        do {
            let info = try await stream.prepare()
            if Task.isCancelled || currentSong?.videoId != song.videoId || activeProgressiveStream !== stream || (loadGeneration != nil && trackLoadGeneration != loadGeneration) {
                stream.cancel()
                return
            }

            let matchNativeRate = settings.nativeSampleRateMatching || settings.purePathBitPerfect
            let route = await sessionSupervisor.activateAsync(
                preferredSampleRateHz: info.sampleRateHz,
                matchNativeRate: matchNativeRate
            )
            if Task.isCancelled || currentSong?.videoId != song.videoId || activeProgressiveStream !== stream || (loadGeneration != nil && trackLoadGeneration != loadGeneration) {
                stream.cancel()
                return
            }
            let effectiveAutoPlay = autoPlay && wantsPlayback

            let targetGraphRate = Double(route.hardwareSampleRateHz > 0 ? route.hardwareSampleRateHz : info.sampleRateHz)
            try ensureEngineConfigured(sampleRate: targetGraphRate)
            restoreUnityOutputVolume()

            let trackDuration = info.durationSeconds ?? song.durationSeconds ?? 0
            let startOffset = max(0, startAtSeconds ?? 0)
            let totalOutputFrames = Int64((trackDuration * targetGraphRate).rounded())
            let startOutputFrame = Int64((startOffset * targetGraphRate).rounded())
            let generation = renderState.configureTrack(
                sampleRate: targetGraphRate,
                startFrame: startOutputFrame,
                totalFrames: totalOutputFrames
            )

            usingRemoteTransport = false
            activeStreamSourceKind = resolved.sourceKind
            activeStreamSourceName = resolved.sourceName
            activeFormat = PlaybackAudioFormat(
                codecName: info.codecName,
                sourceSampleRateHz: info.sampleRateHz,
                outputSampleRateHz: Int(targetGraphRate.rounded()),
                sourceBitDepth: info.isLossless ? info.bitDepth : nil,
                outputBitDepth: 32,
                bitrateKbps: resolved.bitrateKbps > 0 ? resolved.bitrateKbps : nil,
                channelCount: info.channelCount,
                routeKind: route.routeKind,
                outputPortName: route.portName,
                systemOutputVolume: route.systemOutputVolume,
                isDSD: info.codecName.uppercased() == "DSD",
                isDoPActive: false,
                isDolbyAtmos: info.isDolbyAtmos
            )

            clock.duration = trackDuration
            clock.currentTime = startOffset
            syncDspSettings()
            recomputeFidelity()

            decodeTask = Self.makeProgressiveDecodeTask(
                stream: stream,
                startOffset: startOffset,
                targetGraphRate: targetGraphRate,
                generation: generation,
                renderState: renderState
            ) { [weak self] measuredDuration in
                Task { @MainActor [weak self] in
                    guard let self, self.activeProgressiveStream === stream, measuredDuration > 0 else { return }
                    self.clock.duration = measuredDuration
                }
            }

            startEngineIfNeeded()
            isBuffering = false
            isPlaying = effectiveAutoPlay
            renderState.setPlaying(effectiveAutoPlay)
            if notifyStarted && effectiveAutoPlay {
                onTrackStarted?(song)
            }
            startClockLoop()
            updateNowPlayingMetadata()
        } catch {
            if Task.isCancelled || currentSong?.videoId != song.videoId {
                stream.cancel()
                return
            }
            Self.logger.error("Progressive lossless playback failed (\(resolved.codecName, privacy: .public)): \(error.localizedDescription, privacy: .public)")
            stream.cancel()
            if activeProgressiveStream === stream {
                activeProgressiveStream = nil
            }
            // Fall back cleanly to YouTube if an addon lossless stream failed to open/download.
            if resolved.sourceKind == .addon,
               !hasAttemptedFallbackForCurrentTrack,
               song.sourceKind == .youtube,
               let fallbackResolver = remoteFallbackStreamResolver {
                hasAttemptedFallbackForCurrentTrack = true
                do {
                    let fallback = try await fallbackResolver(song)
                    if Task.isCancelled || currentSong?.videoId != song.videoId { return }
                    await activateAndPlayRemote(
                        resolved: fallback,
                        for: song,
                        startAtSeconds: startAtSeconds,
                        notifyStarted: notifyStarted,
                        autoPlay: autoPlay
                    )
                    return
                } catch {
                    if Task.isCancelled { return }
                }
            }
            isBuffering = false
            isPlaying = false
            renderState.setPlaying(false)
            lastError = error.localizedDescription
            updateNowPlayingMetadata()
        }
    }

    private func restartProgressiveDecode(
        stream: ProgressiveLosslessStream,
        startOffsetSeconds: Double,
        autoPlay: Bool
    ) {
        decodeTask?.cancel()
        decodeTask = nil
        let targetGraphRate = engineSampleRate > 0 ? engineSampleRate : 48_000
        let totalOutputFrames = Int64((clock.duration * targetGraphRate).rounded())
        let startOutputFrame = Int64((startOffsetSeconds * targetGraphRate).rounded())
        let generation = renderState.configureTrack(
            sampleRate: targetGraphRate,
            startFrame: startOutputFrame,
            totalFrames: totalOutputFrames
        )
        decodeTask = Self.makeProgressiveDecodeTask(
            stream: stream,
            startOffset: startOffsetSeconds,
            targetGraphRate: targetGraphRate,
            generation: generation,
            renderState: renderState,
            onDurationUpdated: nil
        )
        startEngineIfNeeded()
        isPlaying = autoPlay
        renderState.setPlaying(autoPlay)
        startClockLoop()
    }

    private func activateAndPlayProgressiveWebMOpus(
        resolved: RemoteAudioSource,
        for song: Song,
        startAtSeconds: Double?,
        notifyStarted: Bool,
        autoPlay: Bool,
        loadGeneration: UInt64? = nil
    ) async {
        remotePlayer.stop()
        activeProgressiveStream?.cancel()
        activeProgressiveStream = nil
        activeWebMOpusStream?.cancel()
        activeWebMOpusStream = nil
        activeLocalPlaybackURL = nil
        decodeTask?.cancel()
        decodeTask = nil
        isBuffering = true

        let stream = ProgressiveWebMOpusStream(
            url: resolved.url,
            headers: resolved.headers
        )
        activeWebMOpusStream = stream

        do {
            let info = try await stream.prepare()
            if Task.isCancelled || currentSong?.videoId != song.videoId || activeWebMOpusStream !== stream || (loadGeneration != nil && trackLoadGeneration != loadGeneration) {
                stream.cancel()
                return
            }

            let matchNativeRate = settings.nativeSampleRateMatching || settings.purePathBitPerfect
            let route = await sessionSupervisor.activateAsync(
                preferredSampleRateHz: info.sampleRateHz,
                matchNativeRate: matchNativeRate
            )
            if Task.isCancelled || currentSong?.videoId != song.videoId || activeWebMOpusStream !== stream || (loadGeneration != nil && trackLoadGeneration != loadGeneration) {
                stream.cancel()
                return
            }
            let effectiveAutoPlay = autoPlay && wantsPlayback

            let targetGraphRate = Double(route.hardwareSampleRateHz > 0 ? route.hardwareSampleRateHz : info.sampleRateHz)
            // Preflight AudioToolbox Opus decoder before committing so any unsupported environment falls back cleanly to MP4/AAC.
            _ = try CoreAudioOpusDecoder(inputChannels: info.channelCount, outputSampleRate: targetGraphRate)
            try ensureEngineConfigured(sampleRate: targetGraphRate)
            restoreUnityOutputVolume()

            let trackDuration = info.durationSeconds ?? song.durationSeconds ?? 0
            let startOffset = max(0, startAtSeconds ?? 0)
            let totalOutputFrames = Int64((trackDuration * targetGraphRate).rounded())
            let startOutputFrame = Int64((startOffset * targetGraphRate).rounded())
            let generation = renderState.configureTrack(
                sampleRate: targetGraphRate,
                startFrame: startOutputFrame,
                totalFrames: totalOutputFrames
            )

            usingRemoteTransport = false
            activeStreamSourceKind = resolved.sourceKind
            activeStreamSourceName = resolved.sourceName
            activeFormat = PlaybackAudioFormat(
                codecName: "OPUS",
                sourceSampleRateHz: info.sampleRateHz,
                outputSampleRateHz: Int(targetGraphRate.rounded()),
                sourceBitDepth: nil,
                outputBitDepth: 32,
                bitrateKbps: resolved.bitrateKbps > 0 ? resolved.bitrateKbps : nil,
                channelCount: info.channelCount,
                routeKind: route.routeKind,
                outputPortName: route.portName,
                systemOutputVolume: route.systemOutputVolume,
                isDSD: false,
                isDoPActive: false,
                isDolbyAtmos: false
            )

            clock.duration = trackDuration
            clock.currentTime = startOffset
            syncDspSettings()
            recomputeFidelity()

            decodeTask = Self.makeWebMOpusDecodeTask(
                stream: stream,
                startOffset: startOffset,
                targetGraphRate: targetGraphRate,
                generation: generation,
                renderState: renderState
            ) { [weak self] measuredDuration in
                Task { @MainActor [weak self] in
                    guard let self, self.activeWebMOpusStream === stream, measuredDuration > 0 else { return }
                    self.clock.duration = measuredDuration
                }
            }

            if let videoURL = resolved.videoURL {
                remotePlayer.attachOnDemandVideo(
                    url: videoURL,
                    headers: resolved.videoHeaders ?? [:],
                    externalSeconds: startOffset,
                    externalPlaying: effectiveAutoPlay
                )
            }

            startEngineIfNeeded()
            isBuffering = false
            isPlaying = effectiveAutoPlay
            renderState.setPlaying(effectiveAutoPlay)
            if notifyStarted && effectiveAutoPlay {
                onTrackStarted?(song)
            }
            startClockLoop()
            updateNowPlayingMetadata()
        } catch {
            if Task.isCancelled || currentSong?.videoId != song.videoId {
                stream.cancel()
                return
            }
            Self.logger.error("WebM Opus playback failed: \(error.localizedDescription, privacy: .public)")
            stream.cancel()
            if activeWebMOpusStream === stream {
                activeWebMOpusStream = nil
            }
            if !hasAttemptedFallbackForCurrentTrack,
               song.sourceKind == .youtube,
               let fallbackResolver = remoteMP4FallbackStreamResolver ?? remoteFallbackStreamResolver {
                hasAttemptedFallbackForCurrentTrack = true
                do {
                    let fallback = try await fallbackResolver(song)
                    if Task.isCancelled || currentSong?.videoId != song.videoId { return }
                    await activateAndPlayRemote(
                        resolved: fallback,
                        for: song,
                        startAtSeconds: startAtSeconds,
                        notifyStarted: notifyStarted,
                        autoPlay: autoPlay,
                        loadGeneration: loadGeneration
                    )
                    return
                } catch {
                    if Task.isCancelled { return }
                }
            }
            isBuffering = false
            isPlaying = false
            renderState.setPlaying(false)
            lastError = error.localizedDescription
            updateNowPlayingMetadata()
        }
    }

    private func restartWebMOpusDecode(
        stream: ProgressiveWebMOpusStream,
        startOffsetSeconds: Double,
        autoPlay: Bool
    ) {
        decodeTask?.cancel()
        decodeTask = nil
        let targetGraphRate = engineSampleRate > 0 ? engineSampleRate : 48_000
        let totalOutputFrames = Int64((clock.duration * targetGraphRate).rounded())
        let startOutputFrame = Int64((startOffsetSeconds * targetGraphRate).rounded())
        let generation = renderState.configureTrack(
            sampleRate: targetGraphRate,
            startFrame: startOutputFrame,
            totalFrames: totalOutputFrames
        )
        decodeTask = Self.makeWebMOpusDecodeTask(
            stream: stream,
            startOffset: startOffsetSeconds,
            targetGraphRate: targetGraphRate,
            generation: generation,
            renderState: renderState,
            onDurationUpdated: nil
        )
        startEngineIfNeeded()
        isPlaying = autoPlay
        renderState.setPlaying(autoPlay)
        startClockLoop()
    }

    private func startDecoding(url: URL, song: Song, startOffsetSeconds: Double, autoPlay: Bool) {
        sessionActivationTask?.cancel()
        sessionActivationTask = nil
        decodeTask?.cancel()
        decodeTask = nil
        activeProgressiveStream?.cancel()
        activeProgressiveStream = nil
        activeWebMOpusStream?.cancel()
        activeWebMOpusStream = nil
        activeLocalPlaybackURL = url
        isBuffering = true
        restoreUnityOutputVolume()
        releaseSecurityScopedResource()

        if url.startAccessingSecurityScopedResource() {
            activeSecurityScopedURL = url
        }

        do {
            let file = try AVAudioFile(forReading: url)
            let fileFormat = file.processingFormat
            let fileSampleRate = fileFormat.sampleRate
            let sourceRateInt = Int(fileSampleRate.rounded())
            let probed = StreamFormatProbe.probe(fileURL: url)
            let asbd = file.fileFormat.streamDescription.pointee
            let detectedCodec: String = {
                if let p = probed?.codecName { return p }
                switch asbd.mFormatID {
                case kAudioFormatFLAC: return "FLAC"
                case kAudioFormatAppleLossless: return "ALAC"
                case kAudioFormatLinearPCM: return url.pathExtension.lowercased().hasPrefix("aif") ? "AIFF" : "WAV"
                case kAudioFormatMPEGLayer3: return "MP3"
                case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2: return "AAC"
                case kAudioFormatOpus: return "OPUS"
                case kAudioFormatEnhancedAC3: return "EAC3"
                default: return song.codecName ?? url.pathExtension.uppercased()
                }
            }()
            let isLosslessDetected = probed?.isLossless ?? ["flac", "alac", "wav", "aiff", "pcm", "dsd"].contains {
                detectedCodec.lowercased().contains($0)
            }
            let fileBitDepth: Int? = {
                guard isLosslessDetected else { return nil }
                if let pb = probed?.bitDepth, pb > 0 { return pb }
                if let d = file.fileFormat.settings[AVLinearPCMBitDepthKey] as? Int, d > 0 { return d }
                if asbd.mBitsPerChannel > 0 { return Int(asbd.mBitsPerChannel) }
                return song.bitDepth ?? 16
            }()
            let channelCount = Int(fileFormat.channelCount)
            let fileLength = file.length
            let matchNativeRate = settings.nativeSampleRateMatching || settings.purePathBitPerfect

            sessionActivationTask = Task { @MainActor [weak self] in
                guard let self else { return }
                // Negotiate CoreAudio hardware sample rate off the main thread (native bit-exact USB DAC switching)
                let route = await self.sessionSupervisor.activateAsync(
                    preferredSampleRateHz: sourceRateInt,
                    matchNativeRate: matchNativeRate
                )
                guard !Task.isCancelled else { return }

                do {
                    let targetGraphRate = Double(route.hardwareSampleRateHz > 0 ? route.hardwareSampleRateHz : sourceRateInt)
                    try self.ensureEngineConfigured(sampleRate: targetGraphRate)
                    self.restoreUnityOutputVolume()

                    let cueStart = song.cueStartSeconds ?? 0
                    let fileDuration = Double(fileLength) / fileSampleRate
                    let trackDuration: Double
                    if let cueEnd = song.cueEndSeconds, cueEnd > cueStart {
                        trackDuration = min(cueEnd, fileDuration) - cueStart
                    } else {
                        trackDuration = max(0, fileDuration - cueStart)
                    }

                    let startSecondsInFile = cueStart + max(0, min(trackDuration, startOffsetSeconds))
                    let startFrameInFile = AVAudioFramePosition((startSecondsInFile * fileSampleRate).rounded())
                    let endFrameInFile: AVAudioFramePosition = {
                        if let cueEnd = song.cueEndSeconds, cueEnd > cueStart {
                            return min(fileLength, AVAudioFramePosition((cueEnd * fileSampleRate).rounded()))
                        }
                        return fileLength
                    }()

                    let totalOutputFrames = Int64((trackDuration * targetGraphRate).rounded())
                    let startOutputFrame = Int64((startOffsetSeconds * targetGraphRate).rounded())
                    let generation = self.renderState.configureTrack(
                        sampleRate: targetGraphRate,
                        startFrame: startOutputFrame,
                        totalFrames: totalOutputFrames
                    )

                    self.activeFormat = PlaybackAudioFormat(
                        codecName: detectedCodec,
                        sourceSampleRateHz: sourceRateInt,
                        outputSampleRateHz: Int(targetGraphRate.rounded()),
                        sourceBitDepth: fileBitDepth,
                        outputBitDepth: 32,
                        bitrateKbps: song.bitrateKbps,
                        channelCount: channelCount,
                        routeKind: route.routeKind,
                        outputPortName: route.portName,
                        systemOutputVolume: route.systemOutputVolume,
                        isDSD: detectedCodec.uppercased() == "DSD",
                        isDoPActive: false,
                        isDolbyAtmos: probed?.isDolbyAtmos ?? false
                    )

                    self.clock.duration = trackDuration
                    self.clock.currentTime = startOffsetSeconds
                    self.syncDspSettings()
                    self.recomputeFidelity()

                    let renderStateRef = self.renderState
                    let targetRate = targetGraphRate

                    self.decodeTask = Self.makeLocalDecodeTask(
                        url: url,
                        startFrame: startFrameInFile,
                        endFrame: endFrameInFile,
                        targetGraphRate: targetRate,
                        generation: generation,
                        renderState: renderStateRef
                    )

                    self.startEngineIfNeeded()
                    self.isBuffering = false
                    self.isPlaying = autoPlay
                    self.renderState.setPlaying(autoPlay)
                    if autoPlay && startOffsetSeconds == 0 {
                        self.onTrackStarted?(song)
                    }
                    self.startClockLoop()
                    self.updateNowPlayingMetadata()
                } catch {
                    self.isBuffering = false
                    self.isPlaying = false
                    self.renderState.setPlaying(false)
                    self.lastError = "Unable to configure audio engine: \(error.localizedDescription)"
                }
            }
        } catch {
            isBuffering = false
            isPlaying = false
            renderState.setPlaying(false)
            lastError = "Unable to open audio file: \(error.localizedDescription)"
        }
    }

    private func ensureEngineConfigured(sampleRate: Double) throws {
        if let existing = engine, abs(engineSampleRate - sampleRate) < 1.0 {
            if !existing.isRunning {
                try existing.start()
            }
            syncOutputLatency()
            return
        }

        teardownEngine()

        let newEngine = AVAudioEngine()
        guard let stereoFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 2,
            interleaved: false
        ) else {
            return
        }

        let node = Self.makeSourceNode(format: stereoFormat, renderState: renderState)

        newEngine.attach(node)
        newEngine.connect(node, to: newEngine.mainMixerNode, format: stereoFormat)
        newEngine.mainMixerNode.outputVolume = 1.0
        newEngine.prepare()
        try newEngine.start()

        self.engine = newEngine
        self.sourceNode = node
        self.engineSampleRate = sampleRate
        syncOutputLatency()

        configChangeObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: newEngine,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleEngineConfigurationChange()
            }
        }
    }

    /// Constructs the real-time CoreAudio `AVAudioSourceNode` strictly outside `@MainActor` isolation.
    /// In Swift 6, creating an Obj-C render block inside a `@MainActor` method implicitly binds the closure
    /// to the main queue and traps with `BUG IN CLIENT OF LIBDISPATCH` when CoreAudio's IO thread invokes it.
    nonisolated internal static func makeSourceNode(
        format: AVAudioFormat,
        renderState: PlaybackRenderState
    ) -> AVAudioSourceNode {
        let sampleRate = format.sampleRate
        return AVAudioSourceNode(format: format) { _, timestamp, frameCount, audioBufferList -> OSStatus in
            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard abl.count >= 2,
                  let left = abl[0].mData?.assumingMemoryBound(to: Float.self),
                  let right = abl[1].mData?.assumingMemoryBound(to: Float.self) else {
                return noErr
            }
            let hostTime: UInt64 = timestamp.pointee.mFlags.contains(.hostTimeValid)
                ? timestamp.pointee.mHostTime
                : 0
            renderState.render(
                frameCount: Int(frameCount),
                leftOut: left,
                rightOut: right,
                sampleRate: sampleRate,
                hostTime: hostTime
            )
            return noErr
        }
    }

    /// Launches the local `AVAudioFile` decode loop on a dedicated non-cooperative decode queue.
    nonisolated private static func makeLocalDecodeTask(
        url: URL,
        startFrame: AVAudioFramePosition,
        endFrame: AVAudioFramePosition,
        targetGraphRate: Double,
        generation: UInt64,
        renderState: PlaybackRenderState
    ) -> DecodeCancellationToken {
        let token = DecodeCancellationToken()
        decodeQueue.async {
            AudioTrackDecoder.decodeLoop(
                url: url,
                startFrame: startFrame,
                endFrame: endFrame,
                targetSampleRate: targetGraphRate,
                generation: generation,
                renderState: renderState,
                cancellationToken: token
            )
        }
        return token
    }

    /// Launches the progressive CoreAudio decode loop on a dedicated non-cooperative decode queue.
    nonisolated private static func makeProgressiveDecodeTask(
        stream: ProgressiveLosslessStream,
        startOffset: Double,
        targetGraphRate: Double,
        generation: UInt64,
        renderState: PlaybackRenderState,
        onDurationUpdated: (@Sendable (Double) -> Void)?
    ) -> DecodeCancellationToken {
        let token = DecodeCancellationToken()
        decodeQueue.async {
            stream.decodeLoop(
                startSeconds: startOffset,
                targetSampleRate: targetGraphRate,
                generation: generation,
                renderState: renderState,
                cancellationToken: token,
                onDurationUpdated: onDurationUpdated
            )
        }
        return token
    }

    /// Launches the WebM/Opus EBML demux + CoreAudio Opus decode loop on a dedicated non-cooperative decode queue.
    nonisolated private static func makeWebMOpusDecodeTask(
        stream: ProgressiveWebMOpusStream,
        startOffset: Double,
        targetGraphRate: Double,
        generation: UInt64,
        renderState: PlaybackRenderState,
        onDurationUpdated: (@Sendable (Double) -> Void)?
    ) -> DecodeCancellationToken {
        let token = DecodeCancellationToken()
        decodeQueue.async {
            stream.decodeLoop(
                startSeconds: startOffset,
                targetSampleRate: targetGraphRate,
                generation: generation,
                renderState: renderState,
                cancellationToken: token,
                onDurationUpdated: onDurationUpdated
            )
        }
        return token
    }

    private func startEngineIfNeeded() {
        guard let engine else { return }
        if !engine.isRunning {
            do {
                try engine.start()
            } catch {
                Self.logger.error("AVAudioEngine.start() failed: \(error.localizedDescription, privacy: .public)")
                lastError = "Audio output could not start: \(error.localizedDescription)"
            }
        }
    }

    private func teardownEngine() {
        if let observer = configChangeObserver {
            NotificationCenter.default.removeObserver(observer)
            configChangeObserver = nil
        }
        engine?.stop()
        if let node = sourceNode {
            engine?.detach(node)
        }
        sourceNode = nil
        engine = nil
    }

    private func handleEngineConfigurationChange() {
        sessionSupervisor.refreshRouteSnapshot()
        let wasPlaying = isPlaying
        let resumePos = clock.currentTime
        if let progressive = activeProgressiveStream {
            let route = sessionSupervisor.currentRoute
            let targetRate = Double(route.hardwareSampleRateHz > 0 ? route.hardwareSampleRateHz : (activeFormat.sourceSampleRateHz ?? 48_000))
            do {
                try ensureEngineConfigured(sampleRate: targetRate)
                restartProgressiveDecode(stream: progressive, startOffsetSeconds: resumePos, autoPlay: wasPlaying)
                updateActiveRouteSnapshot()
                return
            } catch {
                Self.logger.error("Failed to reconfigure engine for progressive lossless stream: \(error.localizedDescription, privacy: .public)")
            }
        }
        if let webmOpus = activeWebMOpusStream {
            let route = sessionSupervisor.currentRoute
            let targetRate = Double(route.hardwareSampleRateHz > 0 ? route.hardwareSampleRateHz : 48_000)
            do {
                try ensureEngineConfigured(sampleRate: targetRate)
                restartWebMOpusDecode(stream: webmOpus, startOffsetSeconds: resumePos, autoPlay: wasPlaying)
                updateActiveRouteSnapshot()
                return
            } catch {
                Self.logger.error("Failed to reconfigure engine for WebM/Opus stream: \(error.localizedDescription, privacy: .public)")
            }
        }
        if let song = currentSong, let url = activeLocalPlaybackURL ?? song.localURL {
            startDecoding(url: url, song: song, startOffsetSeconds: resumePos, autoPlay: wasPlaying)
        } else {
            teardownEngine()
            recomputeFidelity()
        }
    }

    private func setupObservers() {
        sessionSupervisor.onEvent = { [weak self] event in
            guard let self else { return }
            switch event {
            case .routeChanged(_, let shouldPause):
                if shouldPause {
                    self.pause()
                }
                self.updateActiveRouteSnapshot()
            case .interruptionBegan:
                self.pause()
            case .interruptionEnded(let shouldResume):
                if shouldResume {
                    self.resume()
                }
            case .mediaServicesReset:
                self.teardownEngine()
                self.pause()
            case .volumeChanged:
                self.updateActiveRouteSnapshot()
            }
        }
        sessionSupervisor.startObserving()
    }

    public func updateActiveRouteSnapshot() {
        let route = sessionSupervisor.currentRoute
        activeFormat = PlaybackAudioFormat(
            codecName: activeFormat.codecName,
            sourceSampleRateHz: activeFormat.sourceSampleRateHz,
            outputSampleRateHz: route.hardwareSampleRateHz,
            sourceBitDepth: activeFormat.sourceBitDepth,
            outputBitDepth: activeFormat.outputBitDepth,
            bitrateKbps: activeFormat.bitrateKbps,
            channelCount: activeFormat.channelCount,
            routeKind: route.routeKind,
            outputPortName: route.portName,
            systemOutputVolume: route.systemOutputVolume,
            isDSD: activeFormat.isDSD,
            isDoPActive: activeFormat.isDoPActive,
            isDolbyAtmos: activeFormat.isDolbyAtmos
        )
        syncOutputLatency()
        recomputeFidelity()
    }

    private func recomputeFidelity() {
        // AVPlayer bypasses our AVAudioEngine DSP graph, so only count DSP penalties on the local/CoreAudio path.
        let bypass = settings.purePathBitPerfect || usingRemoteTransport
        let inputs = AudioFidelity.Inputs(
            routeKind: activeFormat.routeKind,
            outputPortName: activeFormat.outputPortName,
            sourceSampleRateHz: activeFormat.sourceSampleRateHz,
            outputSampleRateHz: activeFormat.outputSampleRateHz,
            sourceBitDepth: activeFormat.sourceBitDepth,
            outputBitDepth: activeFormat.outputBitDepth,
            dspBypassed: bypass,
            equalizerActive: !bypass && settings.eqEnabled && settings.activeEqCurve != .flat,
            replayGainActive: !bypass && settings.replayGainEnabled && (currentSong?.replayGainTrackDb ?? 0) != 0,
            crossfadeOrAutomixActive: !bypass && settings.crossfadeSeconds > 0,
            playbackRateModified: false,
            isDSD: activeFormat.isDSD,
            isDoPActive: activeFormat.isDoPActive,
            systemOutputVolume: activeFormat.systemOutputVolume,
            purePathRequested: settings.purePathBitPerfect
        )
        fidelityAssessment = AudioFidelity.assess(inputs)
    }

    private func scheduleIdleHardwareRelease(delay: Duration) {
        idleReleaseTask?.cancel()
        idleReleaseTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            guard let self, !self.isPlaying, !Task.isCancelled else { return }
            self.engine?.pause()
            self.sessionSupervisor.deactivate()
            self.isAudioHardwareSuspendedForIdle = true
        }
    }

    private func cancelIdleHardwareRelease() {
        idleReleaseTask?.cancel()
        idleReleaseTask = nil
    }

    private func refreshClockImmediately() {
        if usingRemoteTransport {
            let dur = remotePlayer.durationSeconds()
            if dur > 0 { clock.duration = dur }
            clock.currentTime = remotePlayer.currentSeconds()
        } else {
            let snap = renderState.playbackSnapshot()
            clock.currentTime = min(clock.duration, max(0, snap.seconds))
        }
    }

    private func startClockLoop() {
        clockTask?.cancel()
        clockTask = nil
        guard isPlaying else { return }

        // Power optimization: remote AVPlayer fires .AVPlayerItemDidPlayToEndTime natively and
        // MPNowPlayingInfoCenter extrapolates Lock Screen time automatically — 0 Hz polling in background!
        if usingRemoteTransport && !isAppForeground {
            return
        }

        clockTask = Task { @MainActor [weak self] in
            var tickCount: UInt64 = 0
            while !Task.isCancelled {
                guard let self, self.isPlaying else { return }
                tickCount &+= 1
                if self.usingRemoteTransport {
                    if !self.isAppForeground { return }
                    let dur = self.remotePlayer.durationSeconds()
                    if dur > 0 && abs(dur - self.clock.duration) >= 0.05 {
                        self.clock.duration = dur
                    }
                    let nextTime = self.remotePlayer.currentSeconds()
                    if abs(nextTime - self.clock.currentTime) >= 0.02 {
                        self.clock.currentTime = nextTime
                    }
                    if self.videoDisplayRequested && (tickCount % 5 == 0) {
                        self.remotePlayer.syncVideoDriftIfNeeded()
                    }
                    try? await Task.sleep(for: .milliseconds(100))
                } else {
                    let snap = self.renderState.playbackSnapshot()
                    if snap.isPlaying {
                        let nextTime = min(self.clock.duration, max(0, snap.seconds))
                        if abs(nextTime - self.clock.currentTime) >= 0.02 {
                            self.clock.currentTime = nextTime
                        }
                        if self.isAppForeground && self.videoDisplayRequested && (tickCount % 5 == 0) {
                            self.remotePlayer.syncVideoToExternalClock(seconds: self.clock.currentTime, playing: true)
                        }
                        if snap.reachedEnd {
                            self.skipNext(manual: false)
                            return
                        }
                    }
                    if self.isAppForeground {
                        try? await Task.sleep(for: .milliseconds(100))
                    } else {
                        // Adaptive low-power background polling for local/bit-perfect tracks:
                        // wakes at 1 Hz mid-track and tightens to 250 ms near end for crisp track handoff.
                        let remaining = max(0, self.clock.duration - self.clock.currentTime)
                        let sleepMs = Int(min(1_000.0, max(250.0, remaining * 500.0)))
                        try? await Task.sleep(for: .milliseconds(sleepMs))
                    }
                }
            }
        }
    }

    private func updateNowPlayingMetadata() {
        nowPlayingBridge.updateNowPlaying(
            song: currentSong,
            elapsedSeconds: clock.currentTime,
            durationSeconds: clock.duration,
            isPlaying: isPlaying
        )
    }

    private func releaseSecurityScopedResource() {
        if let url = activeSecurityScopedURL {
            url.stopAccessingSecurityScopedResource()
            activeSecurityScopedURL = nil
        }
    }
}
