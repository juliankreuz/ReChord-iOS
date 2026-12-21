// ReChordAudio — Real-time safe AVAudioEngine playback engine with lock-free SPSC ring buffer,
// CoreAudio USB DAC native sample-rate switching, Pure Path bypass, 15-slot EQ, and isolated PlaybackClock.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import AVFAudio
import AVFoundation
import Foundation
import Observation
import ReChordCore
import ReChordDSP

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
    public private(set) var activeFormat: PlaybackAudioFormat = PlaybackAudioFormat()
    public private(set) var fidelityAssessment: AudioFidelity.Assessment
    public private(set) var activeStreamSourceKind: TrackSourceKind? = nil
    public private(set) var activeStreamSourceName: String? = nil

    public let clock = PlaybackClock()
    public let settings: AppSettings

    /// Optional async stream resolver injected by `ReChordNetwork` for online sources (YouTube Music, JioSaavn, Add-ons).
    public var remoteStreamResolver: (@MainActor (Song) async throws -> RemoteAudioSource)?
    /// Optional YouTube fallback resolver used if a Direct Source Stream addon URL fails at AVPlayerItem load time.
    public var remoteFallbackStreamResolver: (@MainActor (Song) async throws -> RemoteAudioSource)?
    /// Optional background lossless upgrade resolver for Seamless Quality Upgrade mode.
    public var seamlessUpgradeResolver: (@MainActor (Song) async -> RemoteAudioSource?)?
    /// Optional hook invoked whenever a track starts playing (used for Listening History & Replay stats).
    public var onTrackStarted: (@MainActor (Song) -> Void)?

    public var currentSong: Song? { queue.currentSong }
    public var spectrumAnalyzer: SpectrumAnalyzer { renderState.spectrum }
    public var isUsingRemoteTransport: Bool { usingRemoteTransport }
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

    private let sessionSupervisor = AudioSessionSupervisor()
    private let nowPlayingBridge = NowPlayingBridge()
    private let renderState: PlaybackRenderState
    private let remotePlayer = RemoteStreamPlayer()

    private var usingRemoteTransport: Bool = false
    private var videoDisplayRequested: Bool = false
    private var hasAttemptedFallbackForCurrentTrack: Bool = false
    private var resolveTask: Task<Void, Never>?
    private var seamlessUpgradeTask: Task<Void, Never>?
    private var sessionActivationTask: Task<Void, Never>?
    private var sleepTimerTask: Task<Void, Never>?
    private var engine: AVAudioEngine?
    private var sourceNode: AVAudioSourceNode?
    private var engineSampleRate: Double = 48_000
    private var decodeTask: Task<Void, Never>?
    private var clockTask: Task<Void, Never>?
    private var idleReleaseTask: Task<Void, Never>?
    private var configChangeObserver: NSObjectProtocol?
    private var activeSecurityScopedURL: URL?

    public init(settings: AppSettings) {
        self.settings = settings
        self.renderState = PlaybackRenderState(sampleRate: 48_000)
        self.fidelityAssessment = AudioFidelity.assess(AudioFidelity.Inputs(routeKind: .speaker))

        remotePlayer.onTrackEnded = { [weak self] in
            self?.skipNext(manual: false)
        }
        remotePlayer.onVideoStateChanged = { [weak self] hasVideo, activePlayer in
            guard let self else { return }
            self.hasActiveVideoTrack = hasVideo
            self.activeVideoPlayer = activePlayer
        }
        remotePlayer.onPlaybackError = { [weak self] message in
            guard let self else { return }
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

    // MARK: - Queue & Transport Controls

    public func playCollection(_ songs: [Song], startIndex: Int = 0, shuffle: Bool = false) {
        queue = QueueEngine.startContext(
            songs: songs,
            startIndex: startIndex,
            shuffle: shuffle,
            repeatMode: queue.repeatMode
        )
        loadAndPlayCurrent()
    }

    public func playNext(_ song: Song) {
        let wasEmpty = queue.currentSong == nil
        queue = QueueEngine.playNext(song, in: queue)
        if wasEmpty { loadAndPlayCurrent() }
    }

    public func addToQueue(_ song: Song) {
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
        if isPlaying {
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
            renderState.setSpectrumEnabled(false)
            if !isPlaying {
                // App is paused in background: release audio hardware & session quickly so iOS can suspend.
                scheduleIdleHardwareRelease(delay: .milliseconds(500))
            } else {
                // Reconfigure clock loop to low-power background cadence (0 Hz remote / adaptive local).
                startClockLoop()
            }
        } else {
            remotePlayer.setVideoVisible(videoDisplayRequested)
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
        remotePlayer.setVideoVisible(active && isAppForeground)
    }

    /// Enables or disables real-time spectrum sample capture (disabled during Pure Path / background).
    public func setSpectrumActive(_ active: Bool) {
        renderState.setSpectrumEnabled(active && isAppForeground && !settings.purePathBitPerfect)
    }

    public func pause() {
        sessionActivationTask?.cancel()
        sessionActivationTask = nil
        isPlaying = false
        clockTask?.cancel()
        clockTask = nil
        if usingRemoteTransport {
            remotePlayer.pause()
        } else {
            renderState.setPlaying(false)
        }
        updateNowPlayingMetadata()
        // Keep USB DAC / AVAudioEngine warm briefly in foreground for pop-free quick resume,
        // then pause engine & deactivate AVAudioSession so iOS and DAC enter low-power sleep.
        scheduleIdleHardwareRelease(delay: isAppForeground ? idleHardwareReleaseDelay : .milliseconds(500))
    }

    public func resume() {
        guard currentSong != nil else { return }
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
                self.startClockLoop()
                self.updateNowPlayingMetadata()
            }
            return
        }
        startEngineIfNeeded()
        renderState.setPlaying(true)
        startClockLoop()
        updateNowPlayingMetadata()
    }

    public func stop() {
        cancelIdleHardwareRelease()
        sessionActivationTask?.cancel()
        sessionActivationTask = nil
        resolveTask?.cancel()
        resolveTask = nil
        seamlessUpgradeTask?.cancel()
        seamlessUpgradeTask = nil
        hasAttemptedFallbackForCurrentTrack = false
        activeStreamSourceKind = nil
        activeStreamSourceName = nil
        decodeTask?.cancel()
        decodeTask = nil
        clockTask?.cancel()
        clockTask = nil
        isPlaying = false
        usingRemoteTransport = false
        remotePlayer.stop()
        renderState.setPlaying(false)
        renderState.setSpectrumEnabled(false)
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
        guard let nextIdx = queue.nextIndex(manual: manual) else {
            pause()
            return
        }
        queue.currentIndex = nextIdx
        loadAndPlayCurrent()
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
        guard let url = song.localURL else { return }
        startDecoding(url: url, song: song, startOffsetSeconds: clamped, autoPlay: isPlaying)
        updateNowPlayingMetadata()
    }

    /// Syncs EQ, Pure Path, and ReplayGain settings atomically to the real-time audio thread.
    public func syncDspSettings() {
        let bypass = settings.purePathBitPerfect
        let rgEnabled = settings.replayGainEnabled && settings.replayGainMode != .off
        let eqOn = !bypass && (settings.eqEnabled || rgEnabled)
        let curve = settings.eqEnabled && !bypass ? settings.activeEqCurve : .flat
        let rgDb: Float = {
            guard !bypass && rgEnabled else { return 0 }
            switch settings.replayGainMode {
            case .off: return 0
            case .track: return currentSong?.replayGainTrackDb ?? currentSong?.replayGainAlbumDb ?? 0
            case .album: return currentSong?.replayGainAlbumDb ?? currentSong?.replayGainTrackDb ?? 0
            }
        }()
        renderState.eq.apply(enabled: eqOn, curve: curve, replayGainDb: rgDb)
        recomputeFidelity()
    }

    // MARK: - Internal Playback Pipeline

    private func loadAndPlayCurrent() {
        cancelIdleHardwareRelease()
        sessionActivationTask?.cancel()
        sessionActivationTask = nil
        isAudioHardwareSuspendedForIdle = false
        lastError = nil
        resolveTask?.cancel()
        resolveTask = nil
        seamlessUpgradeTask?.cancel()
        seamlessUpgradeTask = nil
        hasAttemptedFallbackForCurrentTrack = false
        restoreUnityOutputVolume()
        guard let song = currentSong else {
            stop()
            return
        }
        if let url = song.localURL {
            usingRemoteTransport = false
            activeStreamSourceKind = song.sourceKind
            activeStreamSourceName = song.sourceKind == .download ? "Downloads" : "Local Music"
            remotePlayer.stop()
            startDecoding(url: url, song: song, startOffsetSeconds: 0, autoPlay: true)
            return
        }
        guard let resolver = remoteStreamResolver else {
            lastError = "No playable audio source URL for \(song.title)."
            isPlaying = false
            return
        }

        decodeTask?.cancel()
        decodeTask = nil
        renderState.setPlaying(false)
        teardownEngine()
        usingRemoteTransport = true
        activeStreamSourceKind = song.sourceKind
        activeStreamSourceName = nil
        isBuffering = true
        clock.reset(duration: song.durationSeconds ?? 0)

        resolveTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let resolved = try await resolver(song)
                if Task.isCancelled || self.currentSong?.videoId != song.videoId { return }
                if resolved.url.isFileURL {
                    self.usingRemoteTransport = false
                    self.activeStreamSourceKind = .download
                    self.activeStreamSourceName = "Downloads"
                    self.remotePlayer.stop()
                    self.startDecoding(url: resolved.url, song: song, startOffsetSeconds: 0, autoPlay: true)
                    return
                }
                await self.activateAndPlayRemote(resolved: resolved, for: song, startAtSeconds: nil, notifyStarted: true)
                if resolved.sourceKind == .youtube,
                   self.settings.seamlessQualityUpgrade,
                   !self.settings.directSourceStream,
                   let upgrader = self.seamlessUpgradeResolver {
                    self.seamlessUpgradeTask = Task { @MainActor [weak self] in
                        guard let self else { return }
                        guard let upgraded = await upgrader(song) else { return }
                        guard !Task.isCancelled,
                              self.currentSong?.videoId == song.videoId,
                              self.usingRemoteTransport,
                              self.activeStreamSourceKind != .addon else { return }
                        let resumePos = self.clock.currentTime
                        let wasPlaying = self.isPlaying
                        await self.activateAndPlayRemote(
                            resolved: upgraded,
                            for: song,
                            startAtSeconds: resumePos > 0.5 ? resumePos : nil,
                            notifyStarted: false,
                            autoPlay: wasPlaying
                        )
                    }
                }
            } catch {
                if Task.isCancelled { return }
                self.isBuffering = false
                self.isPlaying = false
                self.lastError = error.localizedDescription
            }
        }
    }

    private func activateAndPlayRemote(
        resolved: RemoteAudioSource,
        for song: Song,
        startAtSeconds: Double?,
        notifyStarted: Bool,
        autoPlay: Bool = true
    ) async {
        let route = await sessionSupervisor.activateAsync(
            preferredSampleRateHz: resolved.sampleRateHz,
            matchNativeRate: false
        )
        if Task.isCancelled || currentSong?.videoId != song.videoId { return }
        restoreUnityOutputVolume()
        activeStreamSourceKind = resolved.sourceKind
        activeStreamSourceName = resolved.sourceName
        activeFormat = PlaybackAudioFormat(
            codecName: resolved.codecName,
            sourceSampleRateHz: resolved.sampleRateHz ?? 48_000,
            outputSampleRateHz: route.hardwareSampleRateHz,
            sourceBitDepth: resolved.bitDepth ?? 16,
            outputBitDepth: 32,
            bitrateKbps: resolved.bitrateKbps > 0 ? resolved.bitrateKbps : nil,
            channelCount: 2,
            routeKind: route.routeKind,
            outputPortName: route.portName,
            systemOutputVolume: route.systemOutputVolume
        )
        recomputeFidelity()
        remotePlayer.load(source: resolved, autoPlay: autoPlay, startAtSeconds: startAtSeconds)
        isBuffering = false
        isPlaying = autoPlay
        if notifyStarted {
            onTrackStarted?(song)
        }
        startClockLoop()
        updateNowPlayingMetadata()
    }

    private func startDecoding(url: URL, song: Song, startOffsetSeconds: Double, autoPlay: Bool) {
        sessionActivationTask?.cancel()
        sessionActivationTask = nil
        decodeTask?.cancel()
        decodeTask = nil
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
            let fileBitDepth = (file.fileFormat.settings[AVLinearPCMBitDepthKey] as? Int) ?? song.bitDepth ?? 16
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
                        codecName: song.codecName ?? url.pathExtension.uppercased(),
                        sourceSampleRateHz: sourceRateInt,
                        outputSampleRateHz: Int(targetGraphRate.rounded()),
                        sourceBitDepth: fileBitDepth,
                        outputBitDepth: 32,
                        bitrateKbps: song.bitrateKbps,
                        channelCount: channelCount,
                        routeKind: route.routeKind,
                        outputPortName: route.portName,
                        systemOutputVolume: route.systemOutputVolume,
                        isDSD: false,
                        isDoPActive: false
                    )

                    self.clock.duration = trackDuration
                    self.clock.currentTime = startOffsetSeconds
                    self.syncDspSettings()
                    self.recomputeFidelity()

                    let renderStateRef = self.renderState
                    let targetRate = targetGraphRate

                    self.decodeTask = Task.detached(priority: .userInitiated) {
                        AudioTrackDecoder.decodeLoop(
                            url: url,
                            startFrame: startFrameInFile,
                            endFrame: endFrameInFile,
                            targetSampleRate: targetRate,
                            generation: generation,
                            renderState: renderStateRef
                        )
                    }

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

        let stateRef = renderState
        let node = AVAudioSourceNode(format: stereoFormat) { _, _, frameCount, audioBufferList -> OSStatus in
            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard abl.count >= 2,
                  let left = abl[0].mData?.assumingMemoryBound(to: Float.self),
                  let right = abl[1].mData?.assumingMemoryBound(to: Float.self) else {
                return noErr
            }
            stateRef.render(frameCount: Int(frameCount), leftOut: left, rightOut: right)
            return noErr
        }

        newEngine.attach(node)
        newEngine.connect(node, to: newEngine.mainMixerNode, format: stereoFormat)
        newEngine.mainMixerNode.outputVolume = 1.0
        newEngine.prepare()
        try newEngine.start()

        self.engine = newEngine
        self.sourceNode = node
        self.engineSampleRate = sampleRate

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

    private func startEngineIfNeeded() {
        guard let engine else { return }
        if !engine.isRunning {
            try? engine.start()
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
        if let song = currentSong, let url = song.localURL {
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

    private func updateActiveRouteSnapshot() {
        let route = sessionSupervisor.currentRoute
        activeFormat = PlaybackAudioFormat(
            codecName: activeFormat.codecName,
            sourceSampleRateHz: activeFormat.sourceSampleRateHz,
            outputSampleRateHz: route.hardwareSampleRateHz,
            sourceBitDepth: activeFormat.sourceBitDepth,
            outputBitDepth: activeFormat.outputBitDepth,
            channelCount: activeFormat.channelCount,
            routeKind: route.routeKind,
            outputPortName: route.portName,
            systemOutputVolume: route.systemOutputVolume,
            isDSD: activeFormat.isDSD,
            isDoPActive: activeFormat.isDoPActive
        )
        recomputeFidelity()
    }

    private func recomputeFidelity() {
        let bypass = settings.purePathBitPerfect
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
            while !Task.isCancelled {
                guard let self, self.isPlaying else { return }
                if self.usingRemoteTransport {
                    if !self.isAppForeground { return }
                    let dur = self.remotePlayer.durationSeconds()
                    if dur > 0 { self.clock.duration = dur }
                    self.clock.currentTime = self.remotePlayer.currentSeconds()
                    self.remotePlayer.syncVideoDriftIfNeeded()
                    try? await Task.sleep(for: .milliseconds(100))
                } else {
                    let snap = self.renderState.playbackSnapshot()
                    if snap.isPlaying {
                        self.clock.currentTime = min(self.clock.duration, max(0, snap.seconds))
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
