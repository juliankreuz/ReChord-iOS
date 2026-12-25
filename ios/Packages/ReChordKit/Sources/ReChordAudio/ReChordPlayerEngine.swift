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
    public internal(set) var queue: QueueState = QueueState()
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
    /// Optional online track version converter invoked by "Convert to video" / "Convert to audio".
    public var trackVersionConverter: (@MainActor (Song, Bool) async -> Song?)?
    /// Optional music-only Autoplay refill provider invoked when reaching the end of the queue.
    public var autoplayRefillProvider: (@MainActor (Song, [Song]) async -> [Song])?
    /// Optional provider invoked at the end of a non-repeating album when `continueNextAlbum` is enabled.
    public var nextAlbumProvider: (@MainActor (Song) async -> [Song])?
    /// Optional preloader invoked after the current track starts when `preloadNextTrack` is enabled.
    public var preloadNextSongHandler: (@MainActor (Song) async -> Void)?
    /// Optional hook invoked whenever a track starts playing (used for Listening History & Replay stats).
    public var onTrackStarted: (@MainActor (Song) -> Void)?
    /// Optional async artwork data provider used to populate iOS Lock Screen & Control Center artwork.
    public var artworkDataProvider: (@MainActor (Song) async -> Data?)?
    /// True while connected to a Listen Together party (keeps YouTube sync consistent and skips add-on swaps / video autoplay).
    public var isInListenTogetherParty: Bool = false

    public var currentSong: Song? { queue.currentSong }
    public var spectrumAnalyzer: SpectrumAnalyzer { renderState.spectrum }
    public var isUsingRemoteTransport: Bool { usingRemoteTransport }
    public var currentRouteSnapshot: AudioRouteSnapshot { sessionSupervisor.currentRoute }
    public private(set) var activeLoudnessGainDb: Double? = nil
    public private(set) var activeLoudnessSource: String? = nil
    /// True when `AVAudioSourceNode` connects directly to `AVAudioEngine.outputNode` (no `mainMixerNode`).
    public private(set) var isDirectOutputGraphActive: Bool = false

    /// True when software DSP is bypassed for the current route — either global Pure Path is on,
    /// or Auto Pure Path on USB DAC is active while a USB DAC is connected.
    public var isEffectivePurePathActive: Bool {
        settings.isPurePathEffective(for: activeFormat.routeKind)
    }

    /// True specifically when Pure Path was engaged automatically because a USB DAC is connected
    /// (global Pure Path is off, Auto Pure Path on USB DAC is on, and current route is `.usbDAC`).
    public var isAutoUsbPurePathActive: Bool {
        !settings.purePathBitPerfect && settings.usbDacAutoPurePath && activeFormat.routeKind == .usbDAC
    }

    /// Route-aware Equalizer status label (shows "Bypassed" when Pure Path or USB Auto Pure Path is active).
    public var activeEqualizerStatusLabel: String {
        settings.activeEqualizerLabel(for: activeFormat.routeKind)
    }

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

    // MARK: - Per-Track Quality & Version Overrides (SongActionsMenu Parity)
    public enum TrackQualityOverride: Sendable, Equatable {
        case upgraded
        case original
    }
    public internal(set) var manualQualityOverrides: [String: TrackQualityOverride] = [:]
    public private(set) var isConvertingMediaVersion: Bool = false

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
    /// Duration of the smooth volume ramp on user pause/resume when `settings.playbackFade` is enabled.
    public var playbackFadeDuration: Duration = .milliseconds(160)

    private static let logger = Logger(subsystem: "com.rechord.app", category: "PlayerEngine")
    /// Dedicated non-cooperative serial queue for blocking PCM/Opus/FLAC decode loops so `Thread.sleep`
    /// and `NSCondition.wait` never occupy Swift's cooperative thread pool and the SPSC ring buffer
    /// strictly maintains single-producer ownership across rapid seeks/skips.
    nonisolated private static let decodeQueue = DispatchQueue(
        label: "com.rechord.audio.decode",
        qos: .userInitiated
    )

    private struct ActiveLocalTrackMetadata: Sendable {
        let url: URL
        let songVideoId: String
        let fileSampleRate: Double
        let sourceRateInt: Int
        let fileLength: AVAudioFramePosition
        let detectedCodec: String
        let fileBitDepth: Int?
        let channelCount: Int
        let isDolbyAtmos: Bool
        let cueStart: Double
        let cueEnd: Double?
        let trackDuration: Double
    }

    private struct RouteRateNegotiationKey: Equatable {
        let routeKind: AudioRouteKind
        let portName: String
        let desiredSampleRateHz: Int
    }

    private struct ManagedHandles: Sendable {
        var activeProgressiveStream: ProgressiveLosslessStream?
        var activeWebMOpusStream: ProgressiveWebMOpusStream?
        var resolveTask: Task<Void, Never>?
        var seamlessUpgradeTask: Task<Void, Never>?
        var sessionActivationTask: Task<Void, Never>?
        var routeReconfigureTask: Task<Void, Never>?
        var sleepTimerTask: Task<Void, Never>?
        var autoplayRefillTask: Task<Void, Never>?
        var nextAlbumTask: Task<Void, Never>?
        var preloadNextTask: Task<Void, Never>?
        var streamCacheTask: Task<Void, Never>?
        var playbackFadeTask: Task<Void, Never>?
        var videoResolveTask: Task<Void, Never>?
        var nowPlayingArtworkTask: Task<Void, Never>?
        var decodeTask: DecodeCancellationToken?
        var clockTask: Task<Void, Never>?
        var idleReleaseTask: Task<Void, Never>?
        var activeSecurityScopedURL: URL?
    }

    private let sessionSupervisor: AudioSessionSupervisor
    private let nowPlayingBridge = NowPlayingBridge()
    private let renderState: PlaybackRenderState
    private let remotePlayer = RemoteStreamPlayer()
    private let managedHandles = Mutex(ManagedHandles())

    private var usingRemoteTransport: Bool = false
    private var videoDisplayRequested: Bool = false
    private var spectrumRequested: Bool = false
    private var hasAttemptedFallbackForCurrentTrack: Bool = false
    private var wasPlayingBeforeInterruption: Bool = false
    private var needsEngineReconfigureOnResume: Bool = false
    private var needsSeekOnResume: Bool = false
    private var activeSessionRenegotiations: Int = 0
    private var pendingRouteSwitchDuringRenegotiation: Bool = false
    private var isRenegotiatingAudioSession: Bool { activeSessionRenegotiations > 0 }
    private var requestedDirectOutputGraph: Bool = false
    private var lastNegotiatedRateKey: RouteRateNegotiationKey? = nil
    private var currentAppOutputGain: Float = 1.0
    private var cachedNowPlayingArtworkSongId: String? = nil
    private var activeLocalMetadata: ActiveLocalTrackMetadata? = nil
    @ObservationIgnored private var hasBootstrappedAudioSystem: Bool = false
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
    private var routeReconfigureTask: Task<Void, Never>? {
        get { managedHandles.withLock { $0.routeReconfigureTask } }
        set { managedHandles.withLock { $0.routeReconfigureTask = newValue } }
    }
    private var sleepTimerTask: Task<Void, Never>? {
        get { managedHandles.withLock { $0.sleepTimerTask } }
        set { managedHandles.withLock { $0.sleepTimerTask = newValue } }
    }
    private var autoplayRefillTask: Task<Void, Never>? {
        get { managedHandles.withLock { $0.autoplayRefillTask } }
        set { managedHandles.withLock { $0.autoplayRefillTask = newValue } }
    }
    private var nextAlbumTask: Task<Void, Never>? {
        get { managedHandles.withLock { $0.nextAlbumTask } }
        set { managedHandles.withLock { $0.nextAlbumTask = newValue } }
    }
    private var preloadNextTask: Task<Void, Never>? {
        get { managedHandles.withLock { $0.preloadNextTask } }
        set { managedHandles.withLock { $0.preloadNextTask = newValue } }
    }
    private var streamCacheTask: Task<Void, Never>? {
        get { managedHandles.withLock { $0.streamCacheTask } }
        set { managedHandles.withLock { $0.streamCacheTask = newValue } }
    }
    private var playbackFadeTask: Task<Void, Never>? {
        get { managedHandles.withLock { $0.playbackFadeTask } }
        set { managedHandles.withLock { $0.playbackFadeTask = newValue } }
    }
    private var videoResolveTask: Task<Void, Never>? {
        get { managedHandles.withLock { $0.videoResolveTask } }
        set { managedHandles.withLock { $0.videoResolveTask = newValue } }
    }
    private var nowPlayingArtworkTask: Task<Void, Never>? {
        get { managedHandles.withLock { $0.nowPlayingArtworkTask } }
        set { managedHandles.withLock { $0.nowPlayingArtworkTask = newValue } }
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

    public convenience init(settings: AppSettings, deferAudioSetup: Bool = false) {
        self.init(settings: settings, sessionSupervisor: AudioSessionSupervisor(), deferAudioSetup: deferAudioSetup)
    }

    internal init(
        settings: AppSettings,
        sessionSupervisor: AudioSessionSupervisor,
        deferAudioSetup: Bool = false
    ) {
        self.settings = settings
        self.sessionSupervisor = sessionSupervisor
        self.renderState = PlaybackRenderState(sampleRate: 48_000)
        self.fidelityAssessment = AudioFidelity.assess(AudioFidelity.Inputs(routeKind: .speaker))

        remotePlayer.onTrackEnded = { [weak self] in
            guard let self, self.wantsPlayback, self.isPlaying, !self.isBuffering, self.resolveTask == nil else { return }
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
            let dur = self.remotePlayer.durationSeconds()
            if dur.isFinite && dur > 0 && abs(dur - self.clock.duration) >= 0.05 {
                self.clock.duration = dur
                self.updateNowPlayingMetadata()
            }
        }
        remotePlayer.onPlaybackError = { [weak self] message in
            guard let self else { return }
            Self.logger.error("AVPlayer playback error: \(message, privacy: .public)")
            if (self.activeStreamSourceKind == .addon || self.activeStreamSourceKind == .qobuz),
               !self.hasAttemptedFallbackForCurrentTrack,
               let song = self.currentSong,
               song.sourceKind == .youtube,
               let fallbackResolver = self.remoteFallbackStreamResolver {
                self.hasAttemptedFallbackForCurrentTrack = true
                let loadGen = self.trackLoadGeneration
                let resumeAt = self.clock.currentTime > 1.0 ? self.clock.currentTime : nil
                let shouldPlay = self.wantsPlayback
                self.remotePlayer.stop()
                self.isBuffering = true
                self.lastError = nil
                self.resolveTask?.cancel()
                self.resolveTask = Task { @MainActor [weak self] in
                    guard let self else { return }
                    defer {
                        if self.trackLoadGeneration == loadGen {
                            self.resolveTask = nil
                        }
                    }
                    do {
                        let fallback = try await fallbackResolver(song)
                        if Task.isCancelled || self.trackLoadGeneration != loadGen || self.currentSong?.videoId != song.videoId { return }
                        await self.activateAndPlayRemote(
                            resolved: fallback,
                            for: song,
                            startAtSeconds: resumeAt,
                            notifyStarted: false,
                            autoPlay: shouldPlay,
                            loadGeneration: loadGen
                        )
                    } catch {
                        if Task.isCancelled || self.trackLoadGeneration != loadGen { return }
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

        if !deferAudioSetup {
            bootstrapAudioSystemIfNeeded()
        }
        syncDspSettings()
        recomputeFidelity()
    }

    /// Idempotently attaches audio session observers and remote lock-screen command targets.
    /// Deferred until after frame 1 on app launch so `AVAudioSession` and `MPRemoteCommandCenter`
    /// XPC calls never block startup, and invoked lazily if playback starts first.
    public func bootstrapAudioSystemIfNeeded() {
        guard !hasBootstrappedAudioSystem else { return }
        hasBootstrappedAudioSystem = true
        setupObservers()
        nowPlayingBridge.configureRemoteCommands(RemoteCommandHandlers(
            play: { [weak self] in self?.resume() },
            pause: { [weak self] in self?.pause() },
            togglePlayPause: { [weak self] in self?.togglePlayPause() },
            next: { [weak self] in self?.skipNext(manual: true) },
            previous: { [weak self] in self?.skipPrevious() },
            seek: { [weak self] seconds in self?.seek(to: seconds) }
        ))
    }

    /// Post-first-frame async bootstrap: wires observers and remote commands, then refreshes the
    /// initial hardware audio route snapshot off `@MainActor` on `AudioSessionSupervisor`'s serial queue.
    public func bootstrapAudioSystemAsync() async {
        bootstrapAudioSystemIfNeeded()
        _ = await sessionSupervisor.refreshRouteSnapshotAsync()
        updateActiveRouteSnapshot()
        syncDspSettings()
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
        handles.routeReconfigureTask?.cancel()
        handles.sleepTimerTask?.cancel()
        handles.autoplayRefillTask?.cancel()
        handles.nextAlbumTask?.cancel()
        handles.preloadNextTask?.cancel()
        handles.streamCacheTask?.cancel()
        handles.playbackFadeTask?.cancel()
        handles.videoResolveTask?.cancel()
        handles.nowPlayingArtworkTask?.cancel()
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

    /// Returns true if `song` can be played in Local Only mode without online streaming catalogs
    /// (local library files, downloaded offline copies, or user-configured personal LAN/self-hosted servers).
    public static func isLocallyPlayable(_ song: Song) -> Bool {
        if song.sourceKind == .jellyfin || song.sourceKind == .webdav || song.sourceKind == .smb {
            return true
        }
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
        nextAlbumTask?.cancel()
        nextAlbumTask = nil
        preloadNextTask?.cancel()
        preloadNextTask = nil
        streamCacheTask?.cancel()
        streamCacheTask = nil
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

    /// Plays a single tapped track (e.g. from Search) without dumping unrelated search results into the queue.
    /// Mirrors Android `AppPlaybackActions.playRadio` -> `QueueTimeline.buildOneOffQueue`:
    /// keeps `[tappedSong] + upcoming user-queued tracks`, then relies on autoplay radio (`preferAudio = !song.isVideo`).
    public func playOneOff(_ song: Song) {
        if isLocalOnlyMode && !Self.isLocallyPlayable(song) {
            lastError = "Online streaming is disabled in Local Only mode."
            return
        }
        queue = QueueEngine.buildOneOffQueue(from: queue, tappedSong: song)
        loadAndPlayCurrent()
    }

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
        let effectiveShuffle = shuffle || (!settings.playResetsShuffle && queue.isShuffled)
        queue = QueueEngine.startContext(
            songs: effectiveSongs,
            startIndex: effectiveStartIndex,
            shuffle: effectiveShuffle,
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

    /// Convenience overload removing all queue entries matching `song` (by local path when local, or `videoId`).
    public func removeSongsFromQueue(matching song: Song) {
        if let localPath = song.localURL?.standardizedFileURL.path {
            removeSongsFromQueue { candidate in
                candidate.localURL?.standardizedFileURL.path == localPath
                    && candidate.cueStartSeconds == song.cueStartSeconds
                    && candidate.cueEndSeconds == song.cueEndSeconds
            }
        } else {
            let targetId = song.videoId
            removeSongsFromQueue { $0.videoId == targetId }
        }
    }

    /// Removes all queue entries matching `predicate` in reverse index order, stopping or advancing safely if current was removed.
    public func removeSongsFromQueue(matching predicate: (Song) -> Bool) {
        let indices = queue.items.enumerated().compactMap { predicate($0.element) ? $0.offset : nil }
        guard !indices.isEmpty else { return }
        let removedCurrent = queue.currentIndex.map { indices.contains($0) } ?? false
        for idx in indices.sorted(by: >) {
            queue = QueueEngine.remove(at: idx, in: queue)
        }
        if removedCurrent {
            if queue.currentSong != nil {
                loadAndPlayCurrent()
            } else {
                stop()
            }
        }
    }

    /// Returns true if `song` is currently playing from an upgraded add-on source or marked as upgraded.
    public func isTrackUpgraded(_ song: Song) -> Bool {
        if currentSong?.videoId == song.videoId {
            if manualQualityOverrides[song.videoId] == .original { return false }
            return activeStreamSourceKind == .addon || activeStreamSourceKind == .qobuz || manualQualityOverrides[song.videoId] == .upgraded
        }
        return manualQualityOverrides[song.videoId] == .upgraded
    }

    /// Manually upgrades `song` to an add-on lossless/high-res stream when available.
    /// If `song` is currently playing, swaps seamlessly at the active playback position.
    public func upgradeQuality(for song: Song) {
        guard !isLocalOnlyMode, song.localURL == nil, song.isYouTubeTrack,
              let upgrader = seamlessUpgradeResolver else { return }
        if manualQualityOverrides[song.videoId] == .original {
            manualQualityOverrides.removeValue(forKey: song.videoId)
        }
        if currentSong?.videoId == song.videoId {
            seamlessUpgradeTask?.cancel()
            seamlessUpgradeTask = nil
            scheduleSeamlessUpgrade(
                for: song,
                loadGeneration: trackLoadGeneration,
                upgrader: upgrader,
                manualRequest: true
            )
        } else {
            playCollection([song], startIndex: 0, shuffle: false)
            if currentSong?.videoId == song.videoId {
                seamlessUpgradeTask?.cancel()
                seamlessUpgradeTask = nil
                scheduleSeamlessUpgrade(
                    for: song,
                    loadGeneration: trackLoadGeneration,
                    upgrader: upgrader,
                    manualRequest: true
                )
            }
        }
    }

    /// Reverts `song` back to its original YouTube audio source, clearing any cached add-on upgrade.
    public func revertToOriginal(for song: Song) {
        manualQualityOverrides[song.videoId] = .original
        streamCacheTask?.cancel()
        streamCacheTask = nil
        let targetVideoId = song.videoId
        Task {
            await StreamAudioCache.shared.remove(videoId: targetVideoId)
        }
        guard currentSong?.videoId == song.videoId else { return }
        seamlessUpgradeTask?.cancel()
        seamlessUpgradeTask = nil
        isUpgradingQuality = false
        guard let fallback = remoteFallbackStreamResolver else { return }
        let loadGen = trackLoadGeneration
        resolveTask?.cancel()
        resolveTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let original = try await fallback(song)
                guard !Task.isCancelled,
                      !self.isLocalOnlyMode,
                      self.trackLoadGeneration == loadGen,
                      self.currentSong?.videoId == song.videoId else { return }
                let resumePos = self.clock.currentTime
                let wasPlaying = self.wantsPlayback
                let activeSeamless = self.isPlaying && self.wantsPlayback
                await self.activateAndPlayRemote(
                    resolved: original,
                    for: song,
                    startAtSeconds: resumePos > 0.5 ? resumePos : nil,
                    notifyStarted: false,
                    autoPlay: wasPlaying,
                    loadGeneration: loadGen,
                    seamlessUpgrade: activeSeamless
                )
            } catch {
                Self.logger.warning("Revert to original failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Converts an online YouTube track between Audio and Music Video mode.
    /// Returns true if the track is now in Video mode, false if in Audio mode.
    @discardableResult
    public func convertTrackMediaMode(for song: Song, toVideo: Bool) async -> Bool {
        guard !isLocalOnlyMode, song.isYouTubeTrack else { return false }
        guard !isConvertingMediaVersion else { return videoDisplayRequested }
        isConvertingMediaVersion = true
        defer { isConvertingMediaVersion = false }

        let wasCurrent = currentSong?.videoId == song.videoId
        let loadGen = trackLoadGeneration

        let convertedCandidate: Song
        if let converter = trackVersionConverter, let resolved = await converter(song, toVideo) {
            convertedCandidate = resolved
        } else {
            convertedCandidate = Song(
                videoId: song.videoId,
                title: song.title,
                artist: song.artist,
                thumbnailURL: song.thumbnailURL,
                durationSeconds: song.durationSeconds,
                artistId: song.artistId,
                artists: song.artists,
                albumId: song.albumId,
                albumName: song.albumName,
                albumArtist: song.albumArtist,
                genre: song.genre,
                trackNumber: song.trackNumber,
                discNumber: song.discNumber,
                year: song.year,
                isVideo: toVideo,
                isVideoOrigin: song.isVideoOrigin,
                isExplicit: song.isExplicit,
                setVideoId: song.setVideoId,
                queueTier: song.queueTier,
                queueEntryId: song.queueEntryId,
                radioName: song.radioName,
                localURL: song.localURL,
                sourceKind: song.sourceKind
            )
        }

        guard !isLocalOnlyMode else { return false }
        if wasCurrent && (trackLoadGeneration != loadGen || currentSong?.videoId != song.videoId) {
            return videoDisplayRequested
        }

        let wasInQueue = queue.items.contains(where: { $0.videoId == song.videoId })
        // Update matching queue items in place while preserving queueEntryId & tier.
        if wasInQueue {
            let updatedItems = queue.items.map { item -> Song in
                guard item.videoId == song.videoId else { return item }
                return Song(
                    videoId: convertedCandidate.videoId,
                    title: convertedCandidate.title,
                    artist: convertedCandidate.artist,
                    thumbnailURL: convertedCandidate.thumbnailURL ?? item.thumbnailURL,
                    durationSeconds: convertedCandidate.durationSeconds ?? item.durationSeconds,
                    artistId: convertedCandidate.artistId ?? item.artistId,
                    artists: convertedCandidate.artists.isEmpty ? item.artists : convertedCandidate.artists,
                    albumId: convertedCandidate.albumId ?? item.albumId,
                    albumName: convertedCandidate.albumName ?? item.albumName,
                    albumArtist: convertedCandidate.albumArtist ?? item.albumArtist,
                    genre: convertedCandidate.genre ?? item.genre,
                    trackNumber: item.trackNumber,
                    discNumber: item.discNumber,
                    year: item.year,
                    isVideo: toVideo,
                    isVideoOrigin: toVideo,
                    isExplicit: convertedCandidate.isExplicit || item.isExplicit,
                    setVideoId: item.setVideoId,
                    queueTier: item.queueTier,
                    queueEntryId: item.queueEntryId,
                    radioName: item.radioName,
                    localURL: item.localURL,
                    sourceKind: convertedCandidate.sourceKind
                )
            }
            queue = QueueState(
                items: updatedItems,
                currentIndex: queue.currentIndex,
                isShuffled: queue.isShuffled,
                repeatMode: queue.repeatMode,
                unshuffledContextOrder: queue.unshuffledContextOrder
            )
        }

        if wasCurrent {
            if convertedCandidate.videoId == song.videoId {
                setVideoDisplayActive(toVideo)
                if !toVideo,
                   activeStreamSourceKind == .youtube,
                   settings.seamlessQualityUpgrade,
                   manualQualityOverrides[song.videoId] != .original,
                   let upgrader = seamlessUpgradeResolver {
                    scheduleSeamlessUpgrade(for: convertedCandidate, loadGeneration: trackLoadGeneration, upgrader: upgrader)
                }
            } else {
                videoDisplayRequested = toVideo
                loadAndPlayCurrent()
            }
        } else if !wasInQueue {
            videoDisplayRequested = toVideo
            playCollection([convertedCandidate], startIndex: 0, shuffle: false)
        }
        return toVideo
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
        if settings.sleepTimerFadeOut && isPlaying && !isEffectivePurePathActive && !isDirectOutputGraphActive {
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
        pauseInternal(fromInterruption: false, skipFade: true)
        restoreUnityOutputVolume()
    }

    private func applyPlaybackOutputVolume(_ gain: Float) {
        let clamped = max(0, min(1, gain))
        if !usingRemoteTransport && isDirectOutputGraphActive {
            // Direct outputNode wiring bypasses mainMixerNode completely; keep reported software gain at unity.
            currentAppOutputGain = 1.0
            return
        }
        currentAppOutputGain = clamped
        remotePlayer.setVolume(clamped)
        // Never touch `engine?.mainMixerNode` when wired in direct-to-outputNode mode, because
        // accessing the lazy property instantiates Apple's AVAudioMixerNode on the audio graph.
        if !isDirectOutputGraphActive {
            engine?.mainMixerNode.outputVolume = clamped
        }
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
           song.isYouTubeTrack,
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
        pauseInternal(fromInterruption: false)
    }

    private func pauseInternal(fromInterruption: Bool, skipFade: Bool = false) {
        if !fromInterruption {
            wasPlayingBeforeInterruption = false
        }
        let wasAudiblyPlaying = isPlaying
        wantsPlayback = false
        playbackFadeTask?.cancel()
        playbackFadeTask = nil
        sessionActivationTask?.cancel()
        sessionActivationTask = nil
        autoplayRefillTask?.cancel()
        autoplayRefillTask = nil
        nextAlbumTask?.cancel()
        nextAlbumTask = nil
        if resolveTask != nil {
            resolveTask?.cancel()
            resolveTask = nil
        }
        seamlessUpgradeTask?.cancel()
        seamlessUpgradeTask = nil
        isUpgradingQuality = false
        isBuffering = false
        isPlaying = false
        clockTask?.cancel()
        clockTask = nil

        if !fromInterruption && !skipFade && wasAudiblyPlaying && settings.playbackFade && !isEffectivePurePathActive {
            let fadeDuration = playbackFadeDuration
            let fadeLoadGen = trackLoadGeneration
            playbackFadeTask = Task { @MainActor [weak self] in
                guard let self else { return }
                let steps = 8
                let stepDuration = fadeDuration / steps
                for step in 1...steps {
                    if Task.isCancelled || self.wantsPlayback || self.trackLoadGeneration != fadeLoadGen {
                        return
                    }
                    let gain = Float(steps - step) / Float(steps)
                    self.applyPlaybackOutputVolume(gain)
                    do {
                        try await Task.sleep(for: stepDuration)
                    } catch {
                        return
                    }
                }
                guard !Task.isCancelled, !self.wantsPlayback, self.trackLoadGeneration == fadeLoadGen else { return }
                self.haltActiveTransportForPause()
                self.restoreUnityOutputVolume()
                self.playbackFadeTask = nil
                self.scheduleIdleHardwareRelease(delay: self.isAppForeground ? self.idleHardwareReleaseDelay : .milliseconds(500))
            }
            updateNowPlayingMetadata()
            return
        }

        haltActiveTransportForPause()
        restoreUnityOutputVolume()
        updateNowPlayingMetadata()
        // Keep USB DAC / AVAudioEngine warm briefly in foreground for pop-free quick resume,
        // then pause engine & deactivate AVAudioSession so iOS and DAC enter low-power sleep.
        scheduleIdleHardwareRelease(delay: isAppForeground ? idleHardwareReleaseDelay : .milliseconds(500))
    }

    private func haltActiveTransportForPause() {
        if usingRemoteTransport {
            remotePlayer.pause()
        } else {
            renderState.setPlaying(false)
            activeProgressiveStream?.suspendDownload()
            activeWebMOpusStream?.suspendDownload()
            remotePlayer.syncVideoToExternalClock(seconds: clock.currentTime, playing: false)
        }
    }

    private func beginPlaybackFadeInIfEnabled() {
        playbackFadeTask?.cancel()
        playbackFadeTask = nil
        guard settings.playbackFade && !isEffectivePurePathActive else {
            restoreUnityOutputVolume()
            return
        }
        let fadeDuration = playbackFadeDuration
        let fadeLoadGen = trackLoadGeneration
        applyPlaybackOutputVolume(0.0)
        playbackFadeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let steps = 8
            let stepDuration = fadeDuration / steps
            for step in 1...steps {
                if Task.isCancelled || !self.isPlaying || self.trackLoadGeneration != fadeLoadGen {
                    return
                }
                let gain = Float(step) / Float(steps)
                self.applyPlaybackOutputVolume(gain)
                do {
                    try await Task.sleep(for: stepDuration)
                } catch {
                    return
                }
            }
            guard !Task.isCancelled, self.isPlaying, self.trackLoadGeneration == fadeLoadGen else { return }
            self.restoreUnityOutputVolume()
            self.playbackFadeTask = nil
        }
    }

    public func resume() {
        guard let song = currentSong else { return }
        if isLocalOnlyMode && !Self.isLocallyPlayable(song) {
            purgeOnlineTracksForLocalOnlyMode()
            return
        }
        wasPlayingBeforeInterruption = false
        wantsPlayback = true
        playbackFadeTask?.cancel()
        playbackFadeTask = nil
        cancelIdleHardwareRelease()
        sessionActivationTask?.cancel()
        sessionActivationTask = nil
        routeReconfigureTask?.cancel()
        routeReconfigureTask = nil
        restoreUnityOutputVolume()
        if usingRemoteTransport {
            if remotePlayer.audioPlayer == nil {
                loadAndPlayCurrent()
                return
            }
            isPlaying = true
            if isAudioHardwareSuspendedForIdle || needsEngineReconfigureOnResume {
                let preferredRate = activeFormat.sourceSampleRateHz
                sessionActivationTask = Task { @MainActor [weak self] in
                    guard let self else { return }
                    let route = await self.negotiateAudioSessionForTrack(
                        preferredSampleRateHz: preferredRate,
                        matchNativeRate: preferredRate != nil,
                        forceRateRenegotiation: self.needsEngineReconfigureOnResume
                    )
                    guard !Task.isCancelled, self.isPlaying, self.usingRemoteTransport else { return }
                    self.isAudioHardwareSuspendedForIdle = false
                    self.needsEngineReconfigureOnResume = false
                    self.updateActiveRouteSnapshot(with: route)
                    let willFade = self.settings.playbackFade && !self.isEffectivePurePathActive
                    self.beginPlaybackFadeInIfEnabled()
                    self.remotePlayer.play(resetVolume: !willFade)
                    self.startClockLoop()
                    self.updateNowPlayingMetadata()
                }
                return
            }
            let willFade = settings.playbackFade && !isEffectivePurePathActive
            beginPlaybackFadeInIfEnabled()
            remotePlayer.play(resetVolume: !willFade)
            startClockLoop()
            updateNowPlayingMetadata()
            return
        }
        if engine == nil && !needsEngineReconfigureOnResume && !needsSeekOnResume {
            loadAndPlayCurrent()
            return
        }
        isPlaying = true
        if isAudioHardwareSuspendedForIdle || needsEngineReconfigureOnResume || needsSeekOnResume {
            let preferredRate = activeFormat.sourceSampleRateHz
            let forceRenegotiate = needsEngineReconfigureOnResume
            sessionActivationTask = Task { @MainActor [weak self] in
                guard let self else { return }
                let route = await self.negotiateAudioSessionForTrack(
                    preferredSampleRateHz: preferredRate,
                    matchNativeRate: true,
                    forceRateRenegotiation: forceRenegotiate
                )
                guard !Task.isCancelled, self.isPlaying, !self.usingRemoteTransport else { return }
                self.updateActiveRouteSnapshot(with: route)
                self.syncDspSettings()
                let needsRebuild = self.needsEngineReconfigureOnResume
                    || self.engine == nil
                    || self.requestedDirectOutputGraph != self.shouldPreferDirectOutputGraph
                let needsDeferredSeek = self.needsSeekOnResume
                let resumePos = self.clock.currentTime
                self.isAudioHardwareSuspendedForIdle = false
                self.needsEngineReconfigureOnResume = false
                self.needsSeekOnResume = false
                let targetRate = Double(route.hardwareSampleRateHz > 0 ? route.hardwareSampleRateHz : (preferredRate ?? 48_000))
                if needsRebuild || needsDeferredSeek || abs(self.engineSampleRate - targetRate) >= 1.0 {
                    let preferDirect = self.settings.isPurePathEffective(for: route.routeKind)
                    if let progressive = self.activeProgressiveStream {
                        do {
                            let actualRate = try self.ensureEngineConfigured(sampleRate: targetRate, preferDirectOutput: preferDirect)
                            progressive.resumeDownload()
                            self.restartProgressiveDecode(stream: progressive, startOffsetSeconds: resumePos, autoPlay: true)
                            self.updateActiveRouteSnapshot(with: route, verifiedGraphSampleRateHz: Int(actualRate.rounded()))
                            self.updateNowPlayingMetadata()
                        } catch {
                            self.handleDecodeError("Unable to configure audio engine: \(error.localizedDescription)")
                        }
                        return
                    }
                    if let webmOpus = self.activeWebMOpusStream {
                        do {
                            let actualRate = try self.ensureEngineConfigured(sampleRate: targetRate, preferDirectOutput: preferDirect)
                            webmOpus.resumeDownload()
                            self.restartWebMOpusDecode(stream: webmOpus, startOffsetSeconds: resumePos, autoPlay: true)
                            self.updateActiveRouteSnapshot(with: route, verifiedGraphSampleRateHz: Int(actualRate.rounded()))
                            self.updateNowPlayingMetadata()
                        } catch {
                            self.handleDecodeError("Unable to configure audio engine: \(error.localizedDescription)")
                        }
                        return
                    }
                    if let meta = self.activeLocalMetadata, meta.songVideoId == song.videoId {
                        do {
                            let actualRate = try self.ensureEngineConfigured(sampleRate: targetRate, preferDirectOutput: preferDirect)
                            self.restartLocalDecode(metadata: meta, startOffsetSeconds: resumePos, autoPlay: true)
                            self.updateActiveRouteSnapshot(with: route, verifiedGraphSampleRateHz: Int(actualRate.rounded()))
                            self.updateNowPlayingMetadata()
                        } catch {
                            self.handleDecodeError("Unable to configure audio engine: \(error.localizedDescription)")
                        }
                        return
                    }
                    if let url = self.activeLocalPlaybackURL ?? song.localURL {
                        self.startDecoding(url: url, song: song, startOffsetSeconds: resumePos, autoPlay: true)
                        return
                    }
                    if self.engine == nil {
                        self.loadAndPlayCurrent()
                        return
                    }
                }
                self.activeProgressiveStream?.resumeDownload()
                self.activeWebMOpusStream?.resumeDownload()
                self.startEngineIfNeeded()
                guard self.engine?.isRunning == true else {
                    self.isPlaying = false
                    self.wantsPlayback = false
                    self.renderState.setPlaying(false)
                    self.updateNowPlayingMetadata()
                    return
                }
                self.beginPlaybackFadeInIfEnabled()
                self.renderState.setPlaying(true)
                self.remotePlayer.syncVideoToExternalClock(seconds: self.clock.currentTime, playing: true, forceSeek: true)
                self.startClockLoop()
                self.updateNowPlayingMetadata()
            }
            return
        }
        activeProgressiveStream?.resumeDownload()
        activeWebMOpusStream?.resumeDownload()
        startEngineIfNeeded()
        guard engine?.isRunning == true else {
            isPlaying = false
            wantsPlayback = false
            renderState.setPlaying(false)
            updateNowPlayingMetadata()
            return
        }
        beginPlaybackFadeInIfEnabled()
        renderState.setPlaying(true)
        remotePlayer.syncVideoToExternalClock(seconds: clock.currentTime, playing: true, forceSeek: true)
        startClockLoop()
        updateNowPlayingMetadata()
    }

    public func stop() {
        wasPlayingBeforeInterruption = false
        needsEngineReconfigureOnResume = false
        needsSeekOnResume = false
        wantsPlayback = false
        trackLoadGeneration &+= 1
        cancelIdleHardwareRelease()
        sessionActivationTask?.cancel()
        sessionActivationTask = nil
        routeReconfigureTask?.cancel()
        routeReconfigureTask = nil
        pendingRouteSwitchDuringRenegotiation = false
        lastNegotiatedRateKey = nil
        resolveTask?.cancel()
        resolveTask = nil
        seamlessUpgradeTask?.cancel()
        seamlessUpgradeTask = nil
        autoplayRefillTask?.cancel()
        autoplayRefillTask = nil
        nextAlbumTask?.cancel()
        nextAlbumTask = nil
        preloadNextTask?.cancel()
        preloadNextTask = nil
        streamCacheTask?.cancel()
        streamCacheTask = nil
        playbackFadeTask?.cancel()
        playbackFadeTask = nil
        videoResolveTask?.cancel()
        videoResolveTask = nil
        nowPlayingArtworkTask?.cancel()
        nowPlayingArtworkTask = nil
        cachedNowPlayingArtworkSongId = nil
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
        activeLocalMetadata = nil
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
        // End of album / queue: if Continue Next Album is enabled on natural track end, advance to the next album.
        if !manual,
           settings.continueNextAlbum,
           queue.repeatMode == .off,
           let seed = currentSong,
           let provider = nextAlbumProvider {
            nextAlbumTask?.cancel()
            let seedId = seed.videoId
            let loadGen = trackLoadGeneration
            isBuffering = true
            isPlaying = false
            wantsPlayback = true
            decodeTask?.cancel()
            decodeTask = nil
            renderState.setPlaying(false)
            activeProgressiveStream?.suspendDownload()
            activeWebMOpusStream?.suspendDownload()
            remotePlayer.stop()
            clockTask?.cancel()
            clockTask = nil
            nextAlbumTask = Task { @MainActor [weak self] in
                let nextSongs = await provider(seed)
                guard let self, !Task.isCancelled else { return }
                self.nextAlbumTask = nil
                guard self.trackLoadGeneration == loadGen, self.currentSong?.videoId == seedId else { return }
                let allowedNext = self.isLocalOnlyMode
                    ? nextSongs.filter { Self.isLocallyPlayable($0) }
                    : nextSongs
                if !allowedNext.isEmpty {
                    self.playCollection(allowedNext, startIndex: 0, shuffle: false)
                    return
                }
                self.attemptAutoplayOrPauseAfterEnd(seed: seed)
            }
            return
        }
        if let seed = currentSong {
            attemptAutoplayOrPauseAfterEnd(seed: seed)
            return
        }
        pause()
    }

    private func attemptAutoplayOrPauseAfterEnd(seed: Song) {
        // End of queue: if Autoplay is enabled (`!dontRepeatSongs`), extend with music-only RDAMVM tracks.
        if !isLocalOnlyMode,
           !settings.dontRepeatSongs,
           seed.isYouTubeTrack || seed.sourceKind == .jiosaavn || seed.sourceKind == .addon || seed.sourceKind == .qobuz,
           let refill = autoplayRefillProvider {
            autoplayRefillTask?.cancel()
            let existing = queue.items
            let seedId = seed.videoId
            isBuffering = true
            isPlaying = false
            wantsPlayback = true
            // Silence BOTH AVPlayer and CoreAudio decode paths while fetching Autoplay additions.
            decodeTask?.cancel()
            decodeTask = nil
            renderState.setPlaying(false)
            activeProgressiveStream?.suspendDownload()
            activeWebMOpusStream?.suspendDownload()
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
        isBuffering = false
        wantsPlayback = false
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
        guard let song = currentSong, seconds.isFinite else { return }
        nextAlbumTask?.cancel()
        nextAlbumTask = nil
        let safeDuration = ReChordSafeMath.clampedFinite(clock.duration, min: 0, max: 86_400.0 * 7, default: 0)
        let upper = safeDuration > 0 ? safeDuration : min(max(0, seconds), 86_400.0 * 7)
        let clamped = ReChordSafeMath.clampedFinite(seconds, min: 0, max: upper, default: 0)
        clock.currentTime = clamped
        if usingRemoteTransport {
            remotePlayer.seek(to: clamped)
            updateNowPlayingMetadata()
            return
        }
        // Never wake AVAudioEngine against a deactivated AVAudioSession when seeking while paused & idle-suspended.
        if !isPlaying && (isAudioHardwareSuspendedForIdle || needsEngineReconfigureOnResume || engine == nil) {
            decodeTask?.cancel()
            decodeTask = nil
            renderState.setPlaying(false)
            needsSeekOnResume = true
            remotePlayer.syncVideoToExternalClock(seconds: clamped, playing: false, forceSeek: true)
            updateNowPlayingMetadata()
            return
        }
        if let progressive = activeProgressiveStream {
            if isPlaying { progressive.resumeDownload() }
            restartProgressiveDecode(stream: progressive, startOffsetSeconds: clamped, autoPlay: isPlaying)
            remotePlayer.syncVideoToExternalClock(seconds: clamped, playing: isPlaying, forceSeek: true)
            updateNowPlayingMetadata()
            return
        }
        if let webmOpus = activeWebMOpusStream {
            if isPlaying { webmOpus.resumeDownload() }
            restartWebMOpusDecode(stream: webmOpus, startOffsetSeconds: clamped, autoPlay: isPlaying)
            remotePlayer.syncVideoToExternalClock(seconds: clamped, playing: isPlaying, forceSeek: true)
            updateNowPlayingMetadata()
            return
        }
        if let meta = activeLocalMetadata, meta.songVideoId == song.videoId {
            restartLocalDecode(metadata: meta, startOffsetSeconds: clamped, autoPlay: isPlaying)
            updateNowPlayingMetadata()
            return
        }
        guard let url = activeLocalPlaybackURL ?? song.localURL else { return }
        startDecoding(url: url, song: song, startOffsetSeconds: clamped, autoPlay: isPlaying)
        updateNowPlayingMetadata()
    }

    /// Syncs EQ, Pure Path (global or USB DAC Auto Pure Path), Skip Silence, ReplayGain, and Loudness Normalization settings atomically.
    public func syncDspSettings() {
        let bypass = isEffectivePurePathActive
        if bypass && playbackFadeTask != nil {
            playbackFadeTask?.cancel()
            playbackFadeTask = nil
            restoreUnityOutputVolume()
        }
        renderState.setSkipSilenceEnabled(settings.skipSilence && !bypass)
        let rgEnabled = settings.replayGainEnabled && settings.replayGainMode != .off
        let curve = settings.eqEnabled && !bypass ? settings.activeEqCurve : .flat
        let rgInfo: (db: Float, source: String?) = {
            guard !bypass else { return (0, nil) }
            if rgEnabled {
                let baseGain: (db: Float, label: String)?
                switch settings.replayGainMode {
                case .off:
                    baseGain = nil
                case .track:
                    if let trackDb = currentSong?.replayGainTrackDb {
                        baseGain = (trackDb, "ReplayGain Track")
                    } else if let albumDb = currentSong?.replayGainAlbumDb {
                        baseGain = (albumDb, "ReplayGain Album")
                    } else {
                        baseGain = nil
                    }
                case .album:
                    if let albumDb = currentSong?.replayGainAlbumDb {
                        baseGain = (albumDb, "ReplayGain Album")
                    } else if let trackDb = currentSong?.replayGainTrackDb {
                        baseGain = (trackDb, "ReplayGain Track")
                    } else {
                        baseGain = nil
                    }
                }
                if let baseGain {
                    var adjusted = baseGain.db + Float(settings.replayGainPreampDb)
                    if settings.replayGainPreventClipping {
                        adjusted = min(adjusted, 0.0)
                    }
                    adjusted = max(-24.0, min(12.0, adjusted))
                    return (adjusted, baseGain.label)
                }
                return (0, nil)
            }
            if settings.audioNormalization,
               let normDb = currentSong?.replayGainTrackDb ?? currentSong?.replayGainAlbumDb {
                let clamped = max(-15.0, min(3.0, normDb))
                return (clamped, "Loudness Normalization")
            }
            return (0, nil)
        }()
        let eqOn = !bypass && (settings.eqEnabled || rgInfo.source != nil)
        let rgDb = rgInfo.db
        activeLoudnessGainDb = rgInfo.source != nil ? Double(rgDb) : nil
        activeLoudnessSource = rgInfo.source
        renderState.eq.apply(enabled: eqOn, curve: curve, replayGainDb: rgDb)
        syncSpectrumCaptureState()
        recomputeFidelity()
    }

    /// Applies changes to Pure Path, Auto Pure Path on USB DAC, or Native USB DAC Rate Matching immediately:
    /// syncs DSP bypass right away and, when a track is actively playing, renegotiates the CoreAudio hardware
    /// sample rate and direct-to-outputNode graph cleanly without requiring a manual track restart.
    public func applyOutputRoutingSettings() {
        lastNegotiatedRateKey = nil
        syncDspSettings()
        let desiredGraphDirect = shouldPreferDirectOutputGraph
        let desiredRate = activeFormat.sourceSampleRateHz
        let matchRate = settings.shouldMatchNativeSampleRate(for: activeFormat.routeKind)
        let rateMismatch: Bool = {
            guard matchRate, let src = desiredRate, src >= 8_000 else { return false }
            let out = activeFormat.outputSampleRateHz ?? sessionSupervisor.currentRoute.hardwareSampleRateHz
            return abs(out - src) >= 1
        }()
        let graphMismatch = !usingRemoteTransport && engine != nil && requestedDirectOutputGraph != desiredGraphDirect

        guard currentSong != nil else { return }
        if !isPlaying || !wantsPlayback {
            if rateMismatch || graphMismatch {
                needsEngineReconfigureOnResume = true
                teardownEngine()
            }
            return
        }
        guard rateMismatch || graphMismatch else { return }
        routeReconfigureTask?.cancel()
        routeReconfigureTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.reconfigureActiveOutputPipeline(forceRateRenegotiation: rateMismatch)
        }
    }

    // MARK: - Internal Playback Pipeline

    private func loadAndPlayCurrent() {
        bootstrapAudioSystemIfNeeded()
        trackLoadGeneration &+= 1
        let loadGen = trackLoadGeneration
        cancelIdleHardwareRelease()
        sessionActivationTask?.cancel()
        sessionActivationTask = nil
        routeReconfigureTask?.cancel()
        routeReconfigureTask = nil
        pendingRouteSwitchDuringRenegotiation = false
        lastNegotiatedRateKey = nil
        isAudioHardwareSuspendedForIdle = false
        needsEngineReconfigureOnResume = false
        needsSeekOnResume = false
        lastError = nil
        resolveTask?.cancel()
        resolveTask = nil
        seamlessUpgradeTask?.cancel()
        seamlessUpgradeTask = nil
        autoplayRefillTask?.cancel()
        autoplayRefillTask = nil
        nextAlbumTask?.cancel()
        nextAlbumTask = nil
        preloadNextTask?.cancel()
        preloadNextTask = nil
        streamCacheTask?.cancel()
        streamCacheTask = nil
        playbackFadeTask?.cancel()
        playbackFadeTask = nil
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
            if ProgressiveWebMOpusStream.shouldUseWebMOpusStreamer(
                codecName: song.codecName ?? "",
                mimeType: "",
                url: url
            ) {
                decodeTask?.cancel()
                decodeTask = nil
                renderState.setPlaying(false)
                teardownEngine()
                isBuffering = true
                clock.reset(duration: song.durationSeconds ?? 0)
                updateNowPlayingMetadata()
                let localSource = RemoteAudioSource(
                    url: url,
                    headers: [:],
                    mimeType: "audio/webm",
                    codecName: song.codecName ?? "OPUS",
                    bitrateKbps: song.bitrateKbps ?? 0,
                    sampleRateHz: song.sampleRateHz,
                    bitDepth: song.bitDepth,
                    sourceKind: song.sourceKind,
                    sourceName: song.sourceKind == .download ? "Downloads" : "Local Music"
                )
                resolveTask = Task { @MainActor [weak self] in
                    guard let self else { return }
                    defer {
                        if self.trackLoadGeneration == loadGen {
                            self.resolveTask = nil
                        }
                    }
                    await self.activateAndPlayProgressiveWebMOpus(
                        resolved: localSource,
                        for: song,
                        startAtSeconds: nil,
                        notifyStarted: true,
                        autoPlay: self.wantsPlayback,
                        loadGeneration: loadGen
                    )
                    guard !Task.isCancelled, self.trackLoadGeneration == loadGen else { return }
                    self.schedulePreloadNextIfEligible(loadGeneration: loadGen)
                }
                return
            }
            startDecoding(url: url, song: song, startOffsetSeconds: 0, autoPlay: true)
            schedulePreloadNextIfEligible(loadGeneration: loadGen)
            return
        }
        if isLocalOnlyMode && !Self.isLocallyPlayable(song) {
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
                let keepAsMusicVideo = song.isVideo && !self.settings.preferAudioOnly
                let canUseStreamCache = self.settings.cacheStreamedAudio
                    && !self.videoDisplayRequested
                    && !keepAsMusicVideo
                if canUseStreamCache,
                   let (cached, cachedURL) = await StreamAudioCache.shared.cachedEntry(for: song.videoId) {
                    if Task.isCancelled || self.trackLoadGeneration != loadGen || self.currentSong?.videoId != song.videoId {
                        return
                    }
                    let shouldPlay = self.wantsPlayback
                    let cachedSource = RemoteAudioSource(
                        url: cachedURL,
                        headers: [:],
                        mimeType: cached.mimeType,
                        codecName: cached.codecName,
                        bitrateKbps: cached.bitrateKbps,
                        sampleRateHz: cached.sampleRateHz,
                        bitDepth: cached.bitDepth,
                        sourceKind: cached.sourceKind,
                        sourceName: cached.sourceName ?? "Stream Cache"
                    )
                    if cached.requiresWebMOpusStreamer {
                        await self.activateAndPlayProgressiveWebMOpus(
                            resolved: cachedSource,
                            for: song,
                            startAtSeconds: nil,
                            notifyStarted: true,
                            autoPlay: shouldPlay,
                            loadGeneration: loadGen
                        )
                    } else {
                        self.usingRemoteTransport = false
                        self.activeStreamSourceKind = cached.sourceKind
                        self.activeStreamSourceName = cached.sourceName ?? "Stream Cache"
                        self.remotePlayer.stop()
                        self.startDecoding(url: cachedURL, song: song, startOffsetSeconds: 0, autoPlay: shouldPlay)
                    }
                    guard !Task.isCancelled, self.trackLoadGeneration == loadGen else { return }
                    self.schedulePreloadNextIfEligible(loadGeneration: loadGen)
                    if !cached.isLossless,
                       cached.sourceKind == .youtube,
                       self.settings.seamlessQualityUpgrade,
                       !self.settings.directSourceStream,
                       !self.isInListenTogetherParty,
                       !keepAsMusicVideo,
                       self.manualQualityOverrides[song.videoId] != .original,
                       let upgrader = self.seamlessUpgradeResolver {
                        self.scheduleSeamlessUpgrade(for: song, loadGeneration: loadGen, upgrader: upgrader)
                    }
                    return
                }

                let resolved = try await resolver(song)
                if Task.isCancelled || self.trackLoadGeneration != loadGen || self.currentSong?.videoId != song.videoId {
                    return
                }
                let effectiveSong = self.backfillMetadataIfNeeded(for: song, from: resolved)
                let shouldPlay = self.wantsPlayback
                if resolved.url.isFileURL {
                    if ProgressiveWebMOpusStream.shouldUseWebMOpusStreamer(
                        codecName: resolved.codecName,
                        mimeType: resolved.mimeType,
                        url: resolved.url
                    ) {
                        await self.activateAndPlayProgressiveWebMOpus(
                            resolved: resolved,
                            for: effectiveSong,
                            startAtSeconds: nil,
                            notifyStarted: true,
                            autoPlay: shouldPlay,
                            loadGeneration: loadGen
                        )
                    } else {
                        self.usingRemoteTransport = false
                        self.activeStreamSourceKind = .download
                        self.activeStreamSourceName = "Downloads"
                        self.remotePlayer.stop()
                        self.startDecoding(url: resolved.url, song: effectiveSong, startOffsetSeconds: 0, autoPlay: shouldPlay)
                    }
                    guard !Task.isCancelled, self.trackLoadGeneration == loadGen else { return }
                    self.schedulePreloadNextIfEligible(loadGeneration: loadGen)
                    return
                }
                await self.activateAndPlayRemote(
                    resolved: resolved,
                    for: effectiveSong,
                    startAtSeconds: nil,
                    notifyStarted: true,
                    autoPlay: shouldPlay,
                    loadGeneration: loadGen
                )
                guard !Task.isCancelled, self.trackLoadGeneration == loadGen else { return }
                if canUseStreamCache {
                    self.scheduleStreamAudioCachingIfEligible(source: resolved, videoId: song.videoId, loadGeneration: loadGen)
                }
                self.schedulePreloadNextIfEligible(loadGeneration: loadGen)
                if self.videoDisplayRequested,
                   self.isAppForeground,
                   !self.remotePlayer.hasPendingVideoSource {
                    self.setVideoDisplayActive(true)
                }
                if resolved.sourceKind == .youtube,
                   self.settings.seamlessQualityUpgrade,
                   !self.settings.directSourceStream,
                   !self.isInListenTogetherParty,
                   !keepAsMusicVideo,
                   self.manualQualityOverrides[song.videoId] != .original,
                   let upgrader = self.seamlessUpgradeResolver {
                    self.scheduleSeamlessUpgrade(for: effectiveSong, loadGeneration: loadGen, upgrader: upgrader)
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

    /// Backfills missing or `"Unknown Artist"` track metadata using `videoDetails` returned during stream resolution.
    @discardableResult
    internal func backfillMetadataIfNeeded(for song: Song, from resolved: RemoteAudioSource) -> Song {
        let needsArtist = song.artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || song.artist.caseInsensitiveCompare("Unknown Artist") == .orderedSame
        let needsTitle = song.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let trimmedAuthor = resolved.resolvedAuthor?.trimmingCharacters(in: .whitespacesAndNewlines)
        let validAuthor: String? = (trimmedAuthor.map { !$0.isEmpty && $0.caseInsensitiveCompare("Unknown Artist") != .orderedSame } == true) ? trimmedAuthor : nil
        let trimmedTitle = resolved.resolvedTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let validTitle: String? = (trimmedTitle?.isEmpty == false) ? trimmedTitle : nil
        let nextArtist: String? = needsArtist ? validAuthor : nil
        let nextTitle: String? = needsTitle ? validTitle : nil
        guard nextArtist != nil || nextTitle != nil else { return song }

        let updated = song.withMetadata(title: nextTitle, artist: nextArtist)
        if let idx = queue.currentIndex,
           queue.items.indices.contains(idx),
           queue.items[idx].videoId == song.videoId {
            var nextQueue = queue
            nextQueue.items[idx] = updated
            queue = nextQueue
            updateNowPlayingMetadata()
        }
        return updated
    }

    private func scheduleSeamlessUpgrade(
        for song: Song,
        loadGeneration loadGen: UInt64,
        upgrader: @escaping @MainActor (Song) async -> RemoteAudioSource?,
        manualRequest: Bool = false
    ) {
        isUpgradingQuality = true
        seamlessUpgradeTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.trackLoadGeneration == loadGen {
                    self.isUpgradingQuality = false
                }
            }
            guard let self else { return }
            guard let upgraded = await upgrader(song) else { return }
            guard !Task.isCancelled,
                  !self.isLocalOnlyMode,
                  self.trackLoadGeneration == loadGen,
                  self.currentSong?.videoId == song.videoId,
                  self.activeStreamSourceKind != .addon,
                  self.activeStreamSourceKind != .qobuz else { return }
            if manualRequest {
                // Cancel any still-in-flight YouTube resolve so it cannot overwrite the manual upgrade.
                self.resolveTask?.cancel()
                self.resolveTask = nil
                self.manualQualityOverrides[song.videoId] = .upgraded
            }
            let resumePos = self.clock.currentTime
            let wasPlaying = self.wantsPlayback
            let activeSeamless = self.isPlaying && self.wantsPlayback
            await self.activateAndPlayRemote(
                resolved: upgraded,
                for: song,
                startAtSeconds: resumePos > 0.5 ? resumePos : nil,
                notifyStarted: false,
                autoPlay: manualRequest ? wasPlaying : activeSeamless,
                loadGeneration: loadGen,
                seamlessUpgrade: manualRequest ? activeSeamless : true
            )
            if self.settings.cacheStreamedAudio && !self.videoDisplayRequested {
                self.scheduleStreamAudioCachingIfEligible(source: upgraded, videoId: song.videoId, loadGeneration: loadGen)
            }
        }
    }

    private func scheduleStreamAudioCachingIfEligible(
        source: RemoteAudioSource,
        videoId: String,
        loadGeneration loadGen: UInt64
    ) {
        guard settings.cacheStreamedAudio, !source.url.isFileURL else { return }
        streamCacheTask?.cancel()
        let maxMb = settings.maxStreamAudioCacheMb
        streamCacheTask = Task(priority: .utility) { [weak self] in
            await StreamAudioCache.shared.updateMaxMegabytes(maxMb)
            guard !Task.isCancelled else { return }
            _ = await StreamAudioCache.shared.cacheRemoteStreamIfEligible(source: source, videoId: videoId)
            await MainActor.run { [weak self] in
                if let self, self.trackLoadGeneration == loadGen {
                    self.streamCacheTask = nil
                }
            }
        }
    }

    private func schedulePreloadNextIfEligible(loadGeneration loadGen: UInt64) {
        preloadNextTask?.cancel()
        preloadNextTask = nil
        guard settings.preloadNextTrack,
              !isLocalOnlyMode,
              let handler = preloadNextSongHandler,
              let nextIdx = queue.nextIndex(manual: false),
              queue.items.indices.contains(nextIdx) else {
            return
        }
        let nextSong = queue.items[nextIdx]
        guard nextSong.localURL == nil else { return }
        preloadNextTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(750))
            guard let self,
                  !Task.isCancelled,
                  !self.isLocalOnlyMode,
                  self.trackLoadGeneration == loadGen,
                  self.settings.preloadNextTrack else { return }
            await handler(nextSong)
            if self.trackLoadGeneration == loadGen {
                self.preloadNextTask = nil
            }
        }
    }

    private func activateAndPlayRemote(
        resolved: RemoteAudioSource,
        for song: Song,
        startAtSeconds: Double?,
        notifyStarted: Bool,
        autoPlay: Bool = true,
        loadGeneration: UInt64? = nil,
        seamlessUpgrade: Bool = false
    ) async {
        guard !isLocalOnlyMode || Self.isLocallyPlayable(song) else { return }
        // Route verified remote lossless streams (FLAC / ALAC / WAV / AIFF) through CoreAudio AVAudioEngine
        // so raw HTTP FLAC plays natively with full bit-perfect / DSP / ReplayGain / Spectrum support.
        if ProgressiveLosslessStream.supportsCoreAudioStreaming(codecName: resolved.codecName) {
            await activateAndPlayProgressiveLossless(
                resolved: resolved,
                for: song,
                startAtSeconds: startAtSeconds,
                notifyStarted: notifyStarted,
                autoPlay: autoPlay,
                loadGeneration: loadGeneration,
                seamlessUpgrade: seamlessUpgrade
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
                loadGeneration: loadGeneration,
                seamlessUpgrade: seamlessUpgrade
            )
            return
        }

        activeProgressiveStream?.cancel()
        activeProgressiveStream = nil
        activeWebMOpusStream?.cancel()
        activeWebMOpusStream = nil
        activeLocalPlaybackURL = nil
        activeLocalMetadata = nil
        decodeTask?.cancel()
        decodeTask = nil
        renderState.setPlaying(false)
        teardownEngine()
        usingRemoteTransport = true

        let route = await negotiateAudioSessionForTrack(
            preferredSampleRateHz: resolved.sampleRateHz,
            matchNativeRate: resolved.sampleRateHz != nil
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
        loadGeneration: UInt64? = nil,
        seamlessUpgrade: Bool = false
    ) async {
        // For non-upgrade loads, immediately silence any outgoing stream before buffering the new track.
        // For Seamless Quality Upgrade, keep the live stream playing until the candidate stream prepares cleanly!
        let stream = ProgressiveLosslessStream(
            url: resolved.url,
            headers: resolved.headers,
            codecName: resolved.codecName
        )
        if !seamlessUpgrade {
            remotePlayer.stop()
            activeProgressiveStream?.cancel()
            activeProgressiveStream = stream
            activeWebMOpusStream?.cancel()
            activeWebMOpusStream = nil
            activeLocalPlaybackURL = nil
            activeLocalMetadata = nil
            decodeTask?.cancel()
            decodeTask = nil
            isBuffering = true
        }

        do {
            let info = try await stream.prepare()
            if Task.isCancelled
                || currentSong?.videoId != song.videoId
                || (!seamlessUpgrade && activeProgressiveStream !== stream)
                || (seamlessUpgrade && (!isPlaying || !wantsPlayback))
                || (loadGeneration != nil && trackLoadGeneration != loadGeneration) {
                stream.cancel()
                return
            }

            // Capture fresh playback position & play intent and stop any previous 48 kHz transport
            // *before* negotiating the USB DAC hardware clock so CoreAudio UAC2 is free to switch rates.
            let swapOffsetSeconds: Double
            let effectiveAutoPlay: Bool
            if seamlessUpgrade {
                swapOffsetSeconds = clock.currentTime
                effectiveAutoPlay = isPlaying && wantsPlayback
                remotePlayer.stop()
                activeProgressiveStream?.cancel()
                activeProgressiveStream = stream
                activeWebMOpusStream?.cancel()
                activeWebMOpusStream = nil
                activeLocalPlaybackURL = nil
                activeLocalMetadata = nil
                decodeTask?.cancel()
                decodeTask = nil
            } else {
                swapOffsetSeconds = startAtSeconds ?? 0
                effectiveAutoPlay = autoPlay && wantsPlayback
            }

            let matchNativeRate = true
            let route = await negotiateAudioSessionForTrack(
                preferredSampleRateHz: info.sampleRateHz,
                matchNativeRate: matchNativeRate
            )
            if Task.isCancelled
                || currentSong?.videoId != song.videoId
                || activeProgressiveStream !== stream
                || (seamlessUpgrade && (!isPlaying || !wantsPlayback))
                || (loadGeneration != nil && trackLoadGeneration != loadGeneration) {
                stream.cancel()
                return
            }

            let targetGraphRate = Double(route.hardwareSampleRateHz > 0 ? route.hardwareSampleRateHz : info.sampleRateHz)
            let preferDirect = settings.isPurePathEffective(for: route.routeKind)
            let actualGraphRate = try ensureEngineConfigured(
                sampleRate: targetGraphRate,
                startImmediately: effectiveAutoPlay,
                preferDirectOutput: preferDirect
            )
            restoreUnityOutputVolume()

            let rawTrackDuration = info.durationSeconds ?? song.durationSeconds ?? 0
            let trackDuration = ReChordSafeMath.clampedFinite(rawTrackDuration, min: 0, max: 86_400.0 * 7, default: 0)
            let startOffset = ReChordSafeMath.clampedFinite(swapOffsetSeconds, min: 0, max: max(trackDuration, 86_400.0 * 7), default: 0)
            let totalOutputFrames = ReChordSafeMath.safeRoundedInt64(trackDuration * actualGraphRate, min: 0, default: 0)
            let startOutputFrame = ReChordSafeMath.safeRoundedInt64(startOffset * actualGraphRate, min: 0, default: 0)
            let generation = renderState.configureTrack(
                sampleRate: actualGraphRate,
                startFrame: startOutputFrame,
                totalFrames: totalOutputFrames
            )

            usingRemoteTransport = false
            activeStreamSourceKind = resolved.sourceKind
            activeStreamSourceName = resolved.sourceName
            activeFormat = PlaybackAudioFormat(
                codecName: info.codecName,
                sourceSampleRateHz: info.sampleRateHz,
                outputSampleRateHz: Int(actualGraphRate.rounded()),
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
                targetGraphRate: actualGraphRate,
                generation: generation,
                renderState: renderState,
                onDurationUpdated: { [weak self] measuredDuration in
                    Task { @MainActor [weak self] in
                        let safeMeasured = ReChordSafeMath.clampedFinite(measuredDuration, min: 0, max: 86_400.0 * 7, default: 0)
                        guard let self, self.activeProgressiveStream === stream, safeMeasured > 0 else { return }
                        self.clock.duration = safeMeasured
                        self.updateNowPlayingMetadata()
                    }
                },
                onError: { [weak self] errorMessage in
                    Task { @MainActor [weak self] in
                        guard let self, self.activeProgressiveStream === stream else { return }
                        self.handleDecodeError(errorMessage)
                    }
                }
            )

            if effectiveAutoPlay {
                startEngineIfNeeded()
            } else {
                stream.suspendDownload()
            }
            isBuffering = false
            isPlaying = effectiveAutoPlay
            renderState.setPlaying(effectiveAutoPlay)
            if notifyStarted && effectiveAutoPlay {
                onTrackStarted?(song)
            }
            startClockLoop()
            updateNowPlayingMetadata()
        } catch {
            stream.cancel()
            // If a background seamless upgrade failed before swap, keep the live stream playing undisturbed.
            if seamlessUpgrade && activeProgressiveStream !== stream {
                Self.logger.warning("Seamless quality upgrade failed before swap (keeping active stream): \(error.localizedDescription, privacy: .public)")
                return
            }
            if Task.isCancelled || currentSong?.videoId != song.videoId || (loadGeneration != nil && trackLoadGeneration != loadGeneration) {
                return
            }
            Self.logger.error("Progressive lossless playback failed (\(resolved.codecName, privacy: .public)): \(error.localizedDescription, privacy: .public)")
            if activeProgressiveStream === stream {
                activeProgressiveStream = nil
            }
            // Fall back cleanly to YouTube if a Qobuz or addon lossless stream failed to open/download.
            if (resolved.sourceKind == .addon || resolved.sourceKind == .qobuz),
               !hasAttemptedFallbackForCurrentTrack,
               song.sourceKind == .youtube,
               let fallbackResolver = remoteFallbackStreamResolver {
                hasAttemptedFallbackForCurrentTrack = true
                do {
                    let fallback = try await fallbackResolver(song)
                    if Task.isCancelled || currentSong?.videoId != song.videoId || (loadGeneration != nil && trackLoadGeneration != loadGeneration) { return }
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

    private func restartProgressiveDecode(
        stream: ProgressiveLosslessStream,
        startOffsetSeconds: Double,
        autoPlay: Bool
    ) {
        decodeTask?.cancel()
        decodeTask = nil
        stream.wakeReaders()
        let targetGraphRate = engineSampleRate > 0 ? engineSampleRate : 48_000
        let safeDuration = ReChordSafeMath.clampedFinite(clock.duration, min: 0, max: 86_400.0 * 7, default: 0)
        let safeOffset = ReChordSafeMath.clampedFinite(startOffsetSeconds, min: 0, max: 86_400.0 * 7, default: 0)
        let totalOutputFrames = ReChordSafeMath.safeRoundedInt64(safeDuration * targetGraphRate, min: 0, default: 0)
        let startOutputFrame = ReChordSafeMath.safeRoundedInt64(safeOffset * targetGraphRate, min: 0, default: 0)
        let generation = renderState.configureTrack(
            sampleRate: targetGraphRate,
            startFrame: startOutputFrame,
            totalFrames: totalOutputFrames
        )
        decodeTask = Self.makeProgressiveDecodeTask(
            stream: stream,
            startOffset: safeOffset,
            targetGraphRate: targetGraphRate,
            generation: generation,
            renderState: renderState,
            onDurationUpdated: nil,
            onError: { [weak self] errorMessage in
                Task { @MainActor [weak self] in
                    guard let self, self.activeProgressiveStream === stream else { return }
                    self.handleDecodeError(errorMessage)
                }
            }
        )
        if autoPlay {
            startEngineIfNeeded()
        }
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
        loadGeneration: UInt64? = nil,
        seamlessUpgrade: Bool = false
    ) async {
        if resolved.url.isFileURL, activeSecurityScopedURL != resolved.url {
            releaseSecurityScopedResource()
            if resolved.url.startAccessingSecurityScopedResource() {
                activeSecurityScopedURL = resolved.url
            }
        }
        let stream = ProgressiveWebMOpusStream(
            url: resolved.url,
            headers: resolved.headers
        )
        if !seamlessUpgrade {
            remotePlayer.stop()
            activeProgressiveStream?.cancel()
            activeProgressiveStream = nil
            activeWebMOpusStream?.cancel()
            activeWebMOpusStream = stream
            activeLocalPlaybackURL = nil
            activeLocalMetadata = nil
            decodeTask?.cancel()
            decodeTask = nil
            isBuffering = true
        }

        do {
            let info = try await stream.prepare()
            if Task.isCancelled
                || currentSong?.videoId != song.videoId
                || (!seamlessUpgrade && activeWebMOpusStream !== stream)
                || (seamlessUpgrade && (!isPlaying || !wantsPlayback))
                || (loadGeneration != nil && trackLoadGeneration != loadGeneration) {
                stream.cancel()
                if resolved.url.isFileURL, activeSecurityScopedURL == resolved.url {
                    releaseSecurityScopedResource()
                }
                return
            }

            // Preflight AudioToolbox Opus decoder before committing so any unsupported environment
            // falls back cleanly to MP4/AAC without disrupting a live stream during seamless upgrades.
            _ = try CoreAudioOpusDecoder(inputChannels: info.channelCount, outputSampleRate: Double(info.sampleRateHz))

            let swapOffsetSeconds: Double
            let effectiveAutoPlay: Bool
            if seamlessUpgrade {
                swapOffsetSeconds = clock.currentTime
                effectiveAutoPlay = isPlaying && wantsPlayback
                remotePlayer.stop()
                activeProgressiveStream?.cancel()
                activeProgressiveStream = nil
                activeWebMOpusStream?.cancel()
                activeWebMOpusStream = stream
                activeLocalPlaybackURL = nil
                activeLocalMetadata = nil
                decodeTask?.cancel()
                decodeTask = nil
            } else {
                swapOffsetSeconds = startAtSeconds ?? 0
                effectiveAutoPlay = autoPlay && wantsPlayback
            }

            let matchNativeRate = true
            let route = await negotiateAudioSessionForTrack(
                preferredSampleRateHz: info.sampleRateHz,
                matchNativeRate: matchNativeRate
            )
            if Task.isCancelled
                || currentSong?.videoId != song.videoId
                || activeWebMOpusStream !== stream
                || (seamlessUpgrade && (!isPlaying || !wantsPlayback))
                || (loadGeneration != nil && trackLoadGeneration != loadGeneration) {
                stream.cancel()
                if resolved.url.isFileURL, activeSecurityScopedURL == resolved.url {
                    releaseSecurityScopedResource()
                }
                return
            }

            let targetGraphRate = Double(route.hardwareSampleRateHz > 0 ? route.hardwareSampleRateHz : info.sampleRateHz)
            if abs(targetGraphRate - Double(info.sampleRateHz)) >= 1.0 {
                _ = try CoreAudioOpusDecoder(inputChannels: info.channelCount, outputSampleRate: targetGraphRate)
            }

            let preferDirect = settings.isPurePathEffective(for: route.routeKind)
            let actualGraphRate = try ensureEngineConfigured(
                sampleRate: targetGraphRate,
                startImmediately: effectiveAutoPlay,
                preferDirectOutput: preferDirect
            )
            restoreUnityOutputVolume()

            let rawDuration = info.durationSeconds ?? song.durationSeconds ?? 0
            let trackDuration = ReChordSafeMath.clampedFinite(rawDuration, min: 0, max: 86_400.0 * 7, default: 0)
            let startOffset = ReChordSafeMath.clampedFinite(
                swapOffsetSeconds,
                min: 0,
                max: trackDuration > 0 ? trackDuration : 86_400.0 * 7,
                default: 0
            )
            let totalOutputFrames = ReChordSafeMath.safeRoundedInt64(trackDuration * actualGraphRate, min: 0, default: 0)
            let startOutputFrame = ReChordSafeMath.safeRoundedInt64(startOffset * actualGraphRate, min: 0, default: 0)
            let generation = renderState.configureTrack(
                sampleRate: actualGraphRate,
                startFrame: startOutputFrame,
                totalFrames: totalOutputFrames
            )

            usingRemoteTransport = false
            activeStreamSourceKind = resolved.sourceKind
            activeStreamSourceName = resolved.sourceName
            activeFormat = PlaybackAudioFormat(
                codecName: "OPUS",
                sourceSampleRateHz: info.sampleRateHz,
                outputSampleRateHz: Int(actualGraphRate.rounded()),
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
                targetGraphRate: actualGraphRate,
                generation: generation,
                renderState: renderState,
                onDurationUpdated: { [weak self] measuredDuration in
                    Task { @MainActor [weak self] in
                        let safeMeasured = ReChordSafeMath.clampedFinite(measuredDuration, min: 0, max: 86_400.0 * 7, default: 0)
                        guard let self, self.activeWebMOpusStream === stream, safeMeasured > 0 else { return }
                        self.clock.duration = safeMeasured
                        self.updateNowPlayingMetadata()
                    }
                },
                onError: { [weak self] errorMessage in
                    Task { @MainActor [weak self] in
                        guard let self, self.activeWebMOpusStream === stream else { return }
                        self.handleDecodeError(errorMessage)
                    }
                }
            )

            if let videoURL = resolved.videoURL {
                remotePlayer.attachOnDemandVideo(
                    url: videoURL,
                    headers: resolved.videoHeaders ?? [:],
                    externalSeconds: startOffset,
                    externalPlaying: effectiveAutoPlay
                )
            }

            if effectiveAutoPlay {
                startEngineIfNeeded()
            } else {
                stream.suspendDownload()
            }
            isBuffering = false
            isPlaying = effectiveAutoPlay
            renderState.setPlaying(effectiveAutoPlay)
            if notifyStarted && effectiveAutoPlay {
                onTrackStarted?(song)
            }
            startClockLoop()
            updateNowPlayingMetadata()
        } catch {
            stream.cancel()
            if resolved.url.isFileURL, activeSecurityScopedURL == resolved.url {
                releaseSecurityScopedResource()
            }
            if seamlessUpgrade && activeWebMOpusStream !== stream {
                Self.logger.warning("Seamless Opus upgrade failed before swap: \(error.localizedDescription, privacy: .public)")
                return
            }
            if Task.isCancelled || currentSong?.videoId != song.videoId || (loadGeneration != nil && trackLoadGeneration != loadGeneration) {
                return
            }
            Self.logger.error("WebM Opus playback failed: \(error.localizedDescription, privacy: .public)")
            if activeWebMOpusStream === stream {
                activeWebMOpusStream = nil
            }
            if !hasAttemptedFallbackForCurrentTrack,
               !isLocalOnlyMode,
               song.sourceKind == .youtube,
               let fallbackResolver = remoteMP4FallbackStreamResolver ?? remoteFallbackStreamResolver {
                hasAttemptedFallbackForCurrentTrack = true
                do {
                    let fallback = try await fallbackResolver(song)
                    if Task.isCancelled || currentSong?.videoId != song.videoId || (loadGeneration != nil && trackLoadGeneration != loadGeneration) { return }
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
        stream.wakeReaders()
        let targetGraphRate = engineSampleRate > 0 ? engineSampleRate : 48_000
        let safeDuration = ReChordSafeMath.clampedFinite(clock.duration, min: 0, max: 86_400.0 * 7, default: 0)
        let safeOffset = ReChordSafeMath.clampedFinite(startOffsetSeconds, min: 0, max: 86_400.0 * 7, default: 0)
        let totalOutputFrames = ReChordSafeMath.safeRoundedInt64(safeDuration * targetGraphRate, min: 0, default: 0)
        let startOutputFrame = ReChordSafeMath.safeRoundedInt64(safeOffset * targetGraphRate, min: 0, default: 0)
        let generation = renderState.configureTrack(
            sampleRate: targetGraphRate,
            startFrame: startOutputFrame,
            totalFrames: totalOutputFrames
        )
        decodeTask = Self.makeWebMOpusDecodeTask(
            stream: stream,
            startOffset: safeOffset,
            targetGraphRate: targetGraphRate,
            generation: generation,
            renderState: renderState,
            onDurationUpdated: nil,
            onError: { [weak self] errorMessage in
                Task { @MainActor [weak self] in
                    guard let self, self.activeWebMOpusStream === stream else { return }
                    self.handleDecodeError(errorMessage)
                }
            }
        )
        if autoPlay {
            startEngineIfNeeded()
        }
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
        activeLocalMetadata = nil
        isBuffering = true
        restoreUnityOutputVolume()
        if activeSecurityScopedURL != url {
            releaseSecurityScopedResource()
            if url.startAccessingSecurityScopedResource() {
                activeSecurityScopedURL = url
            }
        }

        let loadGen = trackLoadGeneration
        let matchNativeRate = true
        let songSnapshot = song

        sessionActivationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                // Probe format and open AVAudioFile off @MainActor so disk I/O never stalls the UI thread.
                let metadata = try await Task.detached(priority: .userInitiated) { () throws -> ActiveLocalTrackMetadata in
                    let file = try AVAudioFile(forReading: url)
                    let fileFormat = file.processingFormat
                    let rawFileSampleRate = fileFormat.sampleRate
                    guard rawFileSampleRate.isFinite, rawFileSampleRate >= 8_000, rawFileSampleRate <= 1_536_000 else {
                        throw NSError(domain: "ReChordPlayerEngine", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid audio sample rate."])
                    }
                    let fileSampleRate = rawFileSampleRate
                    let sourceRateInt = ReChordSafeMath.safeRoundedInt(fileSampleRate, min: 8_000, max: 1_536_000, default: 48_000)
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
                        default: return songSnapshot.codecName ?? url.pathExtension.uppercased()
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
                        return songSnapshot.bitDepth ?? 16
                    }()
                    let channelCount = Int(fileFormat.channelCount)
                    let fileLength = file.length
                    let cueStart = ReChordSafeMath.clampedFinite(songSnapshot.cueStartSeconds ?? 0, min: 0, max: 86_400.0 * 7, default: 0)
                    let fileDuration = max(0, Double(fileLength) / fileSampleRate)
                    let cueEndClean: Double? = {
                        guard let end = songSnapshot.cueEndSeconds, end.isFinite, end > cueStart else { return nil }
                        return min(end, fileDuration)
                    }()
                    let trackDuration: Double = {
                        if let end = cueEndClean {
                            return max(0, end - cueStart)
                        }
                        return max(0, fileDuration - cueStart)
                    }()
                    return ActiveLocalTrackMetadata(
                        url: url,
                        songVideoId: songSnapshot.videoId,
                        fileSampleRate: fileSampleRate,
                        sourceRateInt: sourceRateInt,
                        fileLength: fileLength,
                        detectedCodec: detectedCodec,
                        fileBitDepth: fileBitDepth,
                        channelCount: channelCount,
                        isDolbyAtmos: probed?.isDolbyAtmos ?? false,
                        cueStart: cueStart,
                        cueEnd: cueEndClean,
                        trackDuration: trackDuration
                    )
                }.value

                guard !Task.isCancelled, self.trackLoadGeneration == loadGen, self.currentSong?.videoId == songSnapshot.videoId else {
                    if self.activeLocalPlaybackURL == url && self.trackLoadGeneration != loadGen {
                        self.releaseSecurityScopedResource()
                    }
                    return
                }

                // Negotiate CoreAudio hardware sample rate off the main thread (native bit-exact USB DAC switching)
                let route = await self.negotiateAudioSessionForTrack(
                    preferredSampleRateHz: metadata.sourceRateInt,
                    matchNativeRate: matchNativeRate
                )
                guard !Task.isCancelled, self.trackLoadGeneration == loadGen, self.currentSong?.videoId == songSnapshot.videoId else {
                    return
                }

                let effectiveAutoPlay = autoPlay && self.wantsPlayback
                let targetGraphRate = Double(route.hardwareSampleRateHz > 0 ? route.hardwareSampleRateHz : metadata.sourceRateInt)
                let preferDirect = self.settings.isPurePathEffective(for: route.routeKind)
                let actualGraphRate = try self.ensureEngineConfigured(
                    sampleRate: targetGraphRate,
                    startImmediately: effectiveAutoPlay,
                    preferDirectOutput: preferDirect
                )
                self.restoreUnityOutputVolume()

                self.activeLocalMetadata = metadata
                self.activeFormat = PlaybackAudioFormat(
                    codecName: metadata.detectedCodec,
                    sourceSampleRateHz: metadata.sourceRateInt,
                    outputSampleRateHz: Int(actualGraphRate.rounded()),
                    sourceBitDepth: metadata.fileBitDepth,
                    outputBitDepth: 32,
                    bitrateKbps: songSnapshot.bitrateKbps,
                    channelCount: metadata.channelCount,
                    routeKind: route.routeKind,
                    outputPortName: route.portName,
                    systemOutputVolume: route.systemOutputVolume,
                    isDSD: metadata.detectedCodec.uppercased() == "DSD",
                    isDoPActive: false,
                    isDolbyAtmos: metadata.isDolbyAtmos
                )

                self.clock.duration = metadata.trackDuration
                self.syncDspSettings()
                self.restartLocalDecode(
                    metadata: metadata,
                    startOffsetSeconds: startOffsetSeconds,
                    autoPlay: effectiveAutoPlay
                )
                self.isBuffering = false
                if effectiveAutoPlay && startOffsetSeconds == 0 {
                    self.onTrackStarted?(songSnapshot)
                }
                self.updateNowPlayingMetadata()
            } catch {
                guard !Task.isCancelled, self.trackLoadGeneration == loadGen else { return }
                self.releaseSecurityScopedResource()
                self.activeLocalMetadata = nil
                self.isBuffering = false
                self.isPlaying = false
                self.renderState.setPlaying(false)
                self.lastError = "Unable to open audio file: \(error.localizedDescription)"
                self.updateNowPlayingMetadata()
            }
        }
    }

    /// Lightweight seek/reconfigure path for local files using cached metadata (zero synchronous main-thread I/O).
    private func restartLocalDecode(
        metadata: ActiveLocalTrackMetadata,
        startOffsetSeconds: Double,
        autoPlay: Bool
    ) {
        decodeTask?.cancel()
        decodeTask = nil
        let targetGraphRate = engineSampleRate > 0 ? engineSampleRate : Double(metadata.sourceRateInt)
        let safeOffset = ReChordSafeMath.clampedFinite(startOffsetSeconds, min: 0, max: metadata.trackDuration, default: 0)
        let startSecondsInFile = metadata.cueStart + safeOffset
        let startFrameInFile = AVAudioFramePosition(
            ReChordSafeMath.safeRoundedInt64(startSecondsInFile * metadata.fileSampleRate, min: 0, max: metadata.fileLength, default: 0)
        )
        let endFrameInFile: AVAudioFramePosition = {
            if let cueEnd = metadata.cueEnd {
                let endPos = AVAudioFramePosition(
                    ReChordSafeMath.safeRoundedInt64(cueEnd * metadata.fileSampleRate, min: 0, max: metadata.fileLength, default: metadata.fileLength)
                )
                return min(metadata.fileLength, endPos)
            }
            return metadata.fileLength
        }()

        let totalOutputFrames = ReChordSafeMath.safeRoundedInt64(metadata.trackDuration * targetGraphRate, min: 0, default: 0)
        let startOutputFrame = ReChordSafeMath.safeRoundedInt64(safeOffset * targetGraphRate, min: 0, default: 0)
        let generation = renderState.configureTrack(
            sampleRate: targetGraphRate,
            startFrame: startOutputFrame,
            totalFrames: totalOutputFrames
        )

        clock.currentTime = safeOffset
        syncDspSettings()
        recomputeFidelity()

        let expectedVideoId = metadata.songVideoId
        decodeTask = Self.makeLocalDecodeTask(
            url: metadata.url,
            startFrame: startFrameInFile,
            endFrame: endFrameInFile,
            targetGraphRate: targetGraphRate,
            generation: generation,
            renderState: renderState,
            onError: { [weak self] errorMessage in
                Task { @MainActor [weak self] in
                    guard let self, self.currentSong?.videoId == expectedVideoId else { return }
                    self.handleDecodeError(errorMessage)
                }
            }
        )

        if autoPlay {
            startEngineIfNeeded()
        }
        isPlaying = autoPlay
        renderState.setPlaying(autoPlay)
        startClockLoop()
    }

    private func handleDecodeError(_ message: String) {
        playbackFadeTask?.cancel()
        playbackFadeTask = nil
        restoreUnityOutputVolume()
        isBuffering = false
        isPlaying = false
        wantsPlayback = false
        renderState.setPlaying(false)
        clockTask?.cancel()
        clockTask = nil
        lastError = message
        updateNowPlayingMetadata()
    }

    private var shouldPreferDirectOutputGraph: Bool {
        isEffectivePurePathActive
    }

    @discardableResult
    private func ensureEngineConfigured(
        sampleRate: Double,
        startImmediately: Bool = true,
        preferDirectOutput: Bool? = nil
    ) throws -> Double {
        let wantDirectOutput = preferDirectOutput ?? shouldPreferDirectOutputGraph
        if let existing = engine,
           abs(engineSampleRate - sampleRate) < 1.0,
           requestedDirectOutputGraph == wantDirectOutput {
            if startImmediately && !existing.isRunning {
                try existing.start()
            }
            syncOutputLatency()
            return engineSampleRate
        }

        teardownEngine()

        func buildEngine(directToOutput: Bool) throws -> (AVAudioEngine, AVAudioSourceNode, Double, Bool) {
            let newEngine = AVAudioEngine()
            let hwOutFormat = newEngine.outputNode.outputFormat(forBus: 0)
            let effectiveRate: Double = {
                if hwOutFormat.sampleRate.isFinite && hwOutFormat.sampleRate >= 8_000 && hwOutFormat.sampleRate <= 1_536_000 {
                    // When direct-to-outputNode is requested, always match outputNode's true hardware clock;
                    // otherwise prefer the negotiated session rate if it matches hardware closely.
                    if directToOutput || abs(hwOutFormat.sampleRate - sampleRate) >= 1.0 {
                        return hwOutFormat.sampleRate
                    }
                }
                return sampleRate
            }()
            guard let stereoFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: effectiveRate,
                channels: 2,
                interleaved: false
            ) else {
                throw NSError(
                    domain: "ReChordPlayerEngine",
                    code: -2,
                    userInfo: [NSLocalizedDescriptionKey: "Unsupported audio output sample rate (\(Int(effectiveRate.rounded())) Hz)."]
                )
            }

            let node = Self.makeSourceNode(format: stereoFormat, renderState: renderState)
            newEngine.attach(node)

            let canConnectDirect = directToOutput
                && hwOutFormat.channelCount == 2
                && hwOutFormat.sampleRate.isFinite
                && abs(hwOutFormat.sampleRate - effectiveRate) < 1.0

            if canConnectDirect {
                // Direct sourceNode -> outputNode bypasses AVAudioMixerNode completely (zero hidden mixer/SRC).
                newEngine.connect(node, to: newEngine.outputNode, format: stereoFormat)
            } else {
                newEngine.connect(node, to: newEngine.mainMixerNode, format: stereoFormat)
                newEngine.mainMixerNode.outputVolume = 1.0
            }

            newEngine.prepare()
            if startImmediately {
                try newEngine.start()
            }
            return (newEngine, node, effectiveRate, canConnectDirect)
        }

        let built: (AVAudioEngine, AVAudioSourceNode, Double, Bool)
        do {
            built = try buildEngine(directToOutput: wantDirectOutput)
        } catch {
            guard wantDirectOutput else { throw error }
            // Defensive fallback: if an unusual hardware driver rejects direct outputNode wiring,
            // fall back cleanly to unity-gain mainMixerNode so playback never fails.
            Self.logger.warning("Direct CoreAudio outputNode graph rejected (\(error.localizedDescription, privacy: .public)); falling back to unity mainMixerNode.")
            built = try buildEngine(directToOutput: false)
        }

        self.engine = built.0
        self.sourceNode = built.1
        self.engineSampleRate = built.2
        self.requestedDirectOutputGraph = wantDirectOutput
        self.isDirectOutputGraphActive = built.3
        syncOutputLatency()

        configChangeObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: built.0,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleEngineConfigurationChange()
            }
        }
        return built.2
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
        renderState: PlaybackRenderState,
        onError: (@Sendable (String) -> Void)? = nil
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
                cancellationToken: token,
                onError: onError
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
        onDurationUpdated: (@Sendable (Double) -> Void)?,
        onError: (@Sendable (String) -> Void)? = nil
    ) -> DecodeCancellationToken {
        let token = DecodeCancellationToken()
        decodeQueue.async {
            stream.decodeLoop(
                startSeconds: startOffset,
                targetSampleRate: targetGraphRate,
                generation: generation,
                renderState: renderState,
                cancellationToken: token,
                onDurationUpdated: onDurationUpdated,
                onError: onError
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
        onDurationUpdated: (@Sendable (Double) -> Void)?,
        onError: (@Sendable (String) -> Void)? = nil
    ) -> DecodeCancellationToken {
        let token = DecodeCancellationToken()
        decodeQueue.async {
            stream.decodeLoop(
                startSeconds: startOffset,
                targetSampleRate: targetGraphRate,
                generation: generation,
                renderState: renderState,
                cancellationToken: token,
                onDurationUpdated: onDurationUpdated,
                onError: onError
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
        requestedDirectOutputGraph = false
        isDirectOutputGraphActive = false
    }

    /// Negotiates the CoreAudio `AVAudioSession` sample rate for the active track.
    /// Tears down any live `AVAudioEngine` *before* requesting a different sample rate so no active
    /// IOProc pins an external USB DAC to its previous 48 kHz clock.
    private func negotiateAudioSessionForTrack(
        preferredSampleRateHz: Int?,
        matchNativeRate: Bool,
        forceRateRenegotiation: Bool = false
    ) async -> AudioRouteSnapshot {
        let nativeMatchingSetting = settings.nativeSampleRateMatching
        let purePathSetting = settings.purePathBitPerfect
        let autoUsbPurePathSetting = settings.usbDacAutoPurePath
        let matchPolicy: @Sendable (AudioRouteKind) -> Bool = { routeKind in
            guard matchNativeRate, routeKind.supportsNativeClockSwitching else { return false }
            return nativeMatchingSetting || purePathSetting || (autoUsbPurePathSetting && routeKind == .usbDAC)
        }

        let currentRouteKind = sessionSupervisor.currentRoute.routeKind
        if matchPolicy(currentRouteKind), let targetRate = preferredSampleRateHz, targetRate >= 8_000 {
            let currentHardwareRate = sessionSupervisor.currentRoute.hardwareSampleRateHz
            let currentEngineRate = Int(engineSampleRate.rounded())
            if forceRateRenegotiation
                || abs(currentHardwareRate - targetRate) >= 1
                || (engine != nil && abs(currentEngineRate - targetRate) >= 1) {
                teardownEngine()
            }
        }
        activeSessionRenegotiations += 1
        defer {
            activeSessionRenegotiations = max(0, activeSessionRenegotiations - 1)
            if activeSessionRenegotiations == 0 && pendingRouteSwitchDuringRenegotiation {
                pendingRouteSwitchDuringRenegotiation = false
                if wantsPlayback && (isPlaying || isBuffering) && currentSong != nil {
                    routeReconfigureTask?.cancel()
                    routeReconfigureTask = Task { @MainActor [weak self] in
                        guard let self else { return }
                        await self.reconfigureActiveOutputPipeline(forceRateRenegotiation: true)
                    }
                } else if currentSong != nil {
                    needsEngineReconfigureOnResume = true
                    teardownEngine()
                }
            }
        }
        let route = await sessionSupervisor.activateAsync(
            preferredSampleRateHz: preferredSampleRateHz,
            matchNativeRateForRoute: matchPolicy,
            forceRateRenegotiation: forceRateRenegotiation
        )
        if matchPolicy(route.routeKind), let targetRate = preferredSampleRateHz, targetRate >= 8_000 {
            lastNegotiatedRateKey = RouteRateNegotiationKey(
                routeKind: route.routeKind,
                portName: route.portName,
                desiredSampleRateHz: targetRate
            )
        } else {
            lastNegotiatedRateKey = nil
        }
        return route
    }

    /// Rebuilds the active playback pipeline after a route switch (e.g. USB DAC hot-plug),
    /// engine configuration change, or live Pure Path / sample-rate setting toggle.
    private func reconfigureActiveOutputPipeline(forceRateRenegotiation: Bool) async {
        let loadGen = trackLoadGeneration
        let resumePos = clock.currentTime

        if !isPlaying || !wantsPlayback {
            needsEngineReconfigureOnResume = true
            teardownEngine()
            let route = await sessionSupervisor.refreshRouteSnapshotAsync()
            guard !Task.isCancelled else { return }
            updateActiveRouteSnapshot(with: route)
            syncDspSettings()
            return
        }

        let sourceRate = activeFormat.sourceSampleRateHz
        let currentRouteKind = sessionSupervisor.currentRoute.routeKind != .unknown
            ? sessionSupervisor.currentRoute.routeKind
            : activeFormat.routeKind
        let matchNativeRate = sourceRate != nil && settings.shouldMatchNativeSampleRate(for: currentRouteKind)

        if usingRemoteTransport {
            guard matchNativeRate else {
                let route = await sessionSupervisor.refreshRouteSnapshotAsync()
                guard !Task.isCancelled, trackLoadGeneration == loadGen else { return }
                updateActiveRouteSnapshot(with: route)
                syncDspSettings()
                if isPlaying && wantsPlayback && usingRemoteTransport,
                   (remotePlayer.audioPlayer?.rate ?? 0) == 0 {
                    remotePlayer.play(resetVolume: true)
                }
                return
            }
            remotePlayer.pause()
            let route = await negotiateAudioSessionForTrack(
                preferredSampleRateHz: sourceRate,
                matchNativeRate: true,
                forceRateRenegotiation: forceRateRenegotiation
            )
            guard !Task.isCancelled, trackLoadGeneration == loadGen else { return }
            updateActiveRouteSnapshot(with: route)
            syncDspSettings()
            guard isPlaying && wantsPlayback && usingRemoteTransport else {
                needsEngineReconfigureOnResume = true
                return
            }
            remotePlayer.play(resetVolume: true)
            return
        }

        decodeTask?.cancel()
        decodeTask = nil
        renderState.setPlaying(false)
        teardownEngine()

        let route = await negotiateAudioSessionForTrack(
            preferredSampleRateHz: sourceRate,
            matchNativeRate: sourceRate != nil,
            forceRateRenegotiation: forceRateRenegotiation
        )
        guard !Task.isCancelled, trackLoadGeneration == loadGen else { return }
        guard isPlaying && wantsPlayback else {
            needsEngineReconfigureOnResume = true
            teardownEngine()
            updateActiveRouteSnapshot(with: route)
            syncDspSettings()
            return
        }

        updateActiveRouteSnapshot(with: route)
        syncDspSettings()

        let currentPos = clock.currentTime > 0 ? clock.currentTime : resumePos
        let preferDirect = settings.isPurePathEffective(for: route.routeKind)

        if let progressive = activeProgressiveStream {
            let targetRate = Double(route.hardwareSampleRateHz > 0 ? route.hardwareSampleRateHz : (sourceRate ?? 48_000))
            do {
                let actualRate = try ensureEngineConfigured(
                    sampleRate: targetRate,
                    startImmediately: true,
                    preferDirectOutput: preferDirect
                )
                restoreUnityOutputVolume()
                restartProgressiveDecode(stream: progressive, startOffsetSeconds: currentPos, autoPlay: true)
                updateActiveRouteSnapshot(with: route, verifiedGraphSampleRateHz: Int(actualRate.rounded()))
                return
            } catch {
                Self.logger.error("Failed to reconfigure engine for progressive lossless stream: \(error.localizedDescription, privacy: .public)")
                needsEngineReconfigureOnResume = true
                handleDecodeError("Unable to reconfigure audio output: \(error.localizedDescription)")
                return
            }
        }
        if let webmOpus = activeWebMOpusStream {
            let targetRate = Double(route.hardwareSampleRateHz > 0 ? route.hardwareSampleRateHz : 48_000)
            do {
                let actualRate = try ensureEngineConfigured(
                    sampleRate: targetRate,
                    startImmediately: true,
                    preferDirectOutput: preferDirect
                )
                restoreUnityOutputVolume()
                restartWebMOpusDecode(stream: webmOpus, startOffsetSeconds: currentPos, autoPlay: true)
                updateActiveRouteSnapshot(with: route, verifiedGraphSampleRateHz: Int(actualRate.rounded()))
                return
            } catch {
                Self.logger.error("Failed to reconfigure engine for WebM/Opus stream: \(error.localizedDescription, privacy: .public)")
                needsEngineReconfigureOnResume = true
                handleDecodeError("Unable to reconfigure audio output: \(error.localizedDescription)")
                return
            }
        }
        if let meta = activeLocalMetadata, meta.songVideoId == currentSong?.videoId {
            let targetRate = Double(route.hardwareSampleRateHz > 0 ? route.hardwareSampleRateHz : meta.sourceRateInt)
            do {
                let actualRate = try ensureEngineConfigured(
                    sampleRate: targetRate,
                    startImmediately: true,
                    preferDirectOutput: preferDirect
                )
                restoreUnityOutputVolume()
                restartLocalDecode(metadata: meta, startOffsetSeconds: currentPos, autoPlay: true)
                updateActiveRouteSnapshot(with: route, verifiedGraphSampleRateHz: Int(actualRate.rounded()))
                return
            } catch {
                Self.logger.error("Failed to reconfigure engine for local track: \(error.localizedDescription, privacy: .public)")
                needsEngineReconfigureOnResume = true
                handleDecodeError("Unable to reconfigure audio output: \(error.localizedDescription)")
                return
            }
        }
        if let song = currentSong, let url = activeLocalPlaybackURL ?? song.localURL {
            startDecoding(url: url, song: song, startOffsetSeconds: currentPos, autoPlay: true)
        } else {
            teardownEngine()
            updateActiveRouteSnapshot(with: route)
        }
    }

    private func handleEngineConfigurationChange() {
        // Ignore notifications triggered while we are actively cycling AVAudioSession for a rate switch.
        guard !isRenegotiatingAudioSession else { return }
        let wasPlaying = isPlaying && wantsPlayback
        if !wasPlaying {
            // Defer AVAudioEngine rebuild until resume so route/config churn while paused never wakes hardware.
            needsEngineReconfigureOnResume = true
            teardownEngine()
            Task { @MainActor [weak self] in
                guard let self else { return }
                let route = await self.sessionSupervisor.refreshRouteSnapshotAsync()
                self.updateActiveRouteSnapshot(with: route)
                self.syncDspSettings()
            }
            return
        }
        routeReconfigureTask?.cancel()
        routeReconfigureTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let freshRoute = await self.sessionSupervisor.refreshRouteSnapshotAsync()
            guard !Task.isCancelled else { return }
            let desiredRate = self.activeFormat.sourceSampleRateHz
            let matchRate = desiredRate != nil && self.settings.shouldMatchNativeSampleRate(for: freshRoute.routeKind)
            let rateKey = desiredRate.map {
                RouteRateNegotiationKey(routeKind: freshRoute.routeKind, portName: freshRoute.portName, desiredSampleRateHz: $0)
            }
            let shouldForceRenegotiate = matchRate
                && desiredRate != nil
                && abs(freshRoute.hardwareSampleRateHz - (desiredRate ?? 0)) >= 1
                && rateKey != self.lastNegotiatedRateKey
            await self.reconfigureActiveOutputPipeline(forceRateRenegotiation: shouldForceRenegotiate)
        }
    }

    private func setupObservers() {
        sessionSupervisor.onEvent = { [weak self] event in
            self?.handleAudioSessionEvent(event)
        }
        sessionSupervisor.startObserving()
    }

    /// Handles audio session interruption, route-change, and media-services-reset events cleanly.
    internal func handleAudioSessionEvent(_ event: AudioSessionEvent) {
        switch event {
        case .routeChanged(let snapshot, let shouldPause):
            let previousRouteKind = activeFormat.routeKind
            let previousPortName = activeFormat.outputPortName
            let routeSwitched = snapshot.routeKind != previousRouteKind || snapshot.portName != previousPortName

            if shouldPause {
                pauseInternal(fromInterruption: false, skipFade: true)
            }
            updateActiveRouteSnapshot(with: snapshot)
            // Always re-sync DSP immediately when entering/leaving a USB DAC so Auto Pure Path engages or restores EQ.
            syncDspSettings()

            if shouldPause {
                if routeSwitched {
                    lastNegotiatedRateKey = nil
                    needsEngineReconfigureOnResume = true
                    teardownEngine()
                }
                return
            }

            if isRenegotiatingAudioSession {
                if routeSwitched {
                    lastNegotiatedRateKey = nil
                    pendingRouteSwitchDuringRenegotiation = true
                }
                return
            }

            let desiredRate = activeFormat.sourceSampleRateHz
            let matchRate = desiredRate != nil && settings.shouldMatchNativeSampleRate(for: snapshot.routeKind)
            let rateKey = desiredRate.map {
                RouteRateNegotiationKey(routeKind: snapshot.routeKind, portName: snapshot.portName, desiredSampleRateHz: $0)
            }
            let rateMismatch = matchRate
                && desiredRate != nil
                && abs(snapshot.hardwareSampleRateHz - (desiredRate ?? 0)) >= 1
                && rateKey != lastNegotiatedRateKey
            let graphMismatch = !usingRemoteTransport && engine != nil && requestedDirectOutputGraph != shouldPreferDirectOutputGraph

            if routeSwitched || rateMismatch || graphMismatch {
                if routeSwitched {
                    lastNegotiatedRateKey = nil
                }
                if !isPlaying || !wantsPlayback {
                    needsEngineReconfigureOnResume = true
                    teardownEngine()
                } else if currentSong != nil {
                    routeReconfigureTask?.cancel()
                    routeReconfigureTask = Task { @MainActor [weak self] in
                        guard let self else { return }
                        await self.reconfigureActiveOutputPipeline(forceRateRenegotiation: routeSwitched || rateMismatch)
                    }
                }
            }
        case .interruptionBegan:
            if isPlaying || wantsPlayback {
                wasPlayingBeforeInterruption = true
            }
            pauseInternal(fromInterruption: true)
        case .interruptionEnded(let shouldResume):
            let shouldAutoResume = shouldResume && wasPlayingBeforeInterruption
            wasPlayingBeforeInterruption = false
            if shouldAutoResume {
                // Force AVAudioSession re-activation even after brief interruptions (< idleHardwareReleaseDelay).
                isAudioHardwareSuspendedForIdle = true
                resume()
            }
        case .mediaServicesReset:
            wasPlayingBeforeInterruption = false
            needsEngineReconfigureOnResume = true
            isAudioHardwareSuspendedForIdle = true
            lastNegotiatedRateKey = nil
            pendingRouteSwitchDuringRenegotiation = false
            decodeTask?.cancel()
            decodeTask = nil
            teardownEngine()
            remotePlayer.stop()
            pauseInternal(fromInterruption: false, skipFade: true)
        case .volumeChanged:
            let verifiedRate = (!usingRemoteTransport && engine != nil && engineSampleRate > 0)
                ? Int(engineSampleRate.rounded())
                : nil
            updateActiveRouteSnapshot(with: sessionSupervisor.currentRoute, verifiedGraphSampleRateHz: verifiedRate)
        }
    }

    public func updateActiveRouteSnapshot() {
        updateActiveRouteSnapshot(with: sessionSupervisor.currentRoute)
    }

    private func updateActiveRouteSnapshot(
        with route: AudioRouteSnapshot,
        verifiedGraphSampleRateHz: Int? = nil
    ) {
        let reportedOutputRate = verifiedGraphSampleRateHz ?? route.hardwareSampleRateHz
        activeFormat = PlaybackAudioFormat(
            codecName: activeFormat.codecName,
            sourceSampleRateHz: activeFormat.sourceSampleRateHz,
            outputSampleRateHz: reportedOutputRate,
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
        let effectivePurePath = isEffectivePurePathActive
        let bypass = effectivePurePath || usingRemoteTransport
        let rgActive = !bypass
            && activeLoudnessSource != nil
            && abs(activeLoudnessGainDb ?? 0) > 0.001
        let inputs = AudioFidelity.Inputs(
            routeKind: activeFormat.routeKind,
            outputPortName: activeFormat.outputPortName,
            sourceSampleRateHz: activeFormat.sourceSampleRateHz,
            outputSampleRateHz: activeFormat.outputSampleRateHz,
            sourceBitDepth: activeFormat.sourceBitDepth,
            outputBitDepth: activeFormat.outputBitDepth,
            dspBypassed: bypass,
            equalizerActive: !bypass && settings.eqEnabled && settings.activeEqCurve != .flat,
            replayGainActive: rgActive,
            crossfadeOrAutomixActive: !bypass && settings.crossfadeSeconds > 0,
            playbackRateModified: false,
            isDSD: activeFormat.isDSD,
            isDoPActive: activeFormat.isDoPActive,
            systemOutputVolume: activeFormat.systemOutputVolume,
            inAppSoftwareVolume: currentAppOutputGain,
            directOutputGraphActive: !usingRemoteTransport && isDirectOutputGraphActive,
            purePathRequested: effectivePurePath,
            isMqa: currentSong?.isMqa ?? false,
            mqaOriginalSampleRateHz: currentSong?.mqaOriginalSampleRateHz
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
            if dur > 0 {
                let changed = abs(dur - clock.duration) >= 0.05
                clock.duration = dur
                if changed { updateNowPlayingMetadata() }
            }
            clock.currentTime = remotePlayer.currentSeconds()
        } else {
            let snap = renderState.playbackSnapshot()
            let elapsed = max(0, snap.seconds)
            clock.currentTime = clock.duration > 0 ? min(clock.duration, elapsed) : elapsed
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
                        self.updateNowPlayingMetadata()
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
                        let elapsed = max(0, snap.seconds)
                        let nextTime = self.clock.duration > 0 ? min(self.clock.duration, elapsed) : elapsed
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
        let song = currentSong
        nowPlayingBridge.updateNowPlaying(
            song: song,
            elapsedSeconds: clock.currentTime,
            durationSeconds: clock.duration,
            isPlaying: isPlaying
        )
        guard let song else {
            nowPlayingArtworkTask?.cancel()
            nowPlayingArtworkTask = nil
            cachedNowPlayingArtworkSongId = nil
            return
        }
        guard cachedNowPlayingArtworkSongId != song.videoId,
              let provider = artworkDataProvider else {
            return
        }
        cachedNowPlayingArtworkSongId = song.videoId
        nowPlayingArtworkTask?.cancel()
        let songSnapshot = song
        nowPlayingArtworkTask = Task { @MainActor [weak self] in
            let data = await provider(songSnapshot)
            guard let self, !Task.isCancelled, self.currentSong?.videoId == songSnapshot.videoId else { return }
            if let data {
                self.nowPlayingBridge.updateNowPlaying(
                    song: self.currentSong ?? songSnapshot,
                    elapsedSeconds: self.clock.currentTime,
                    durationSeconds: self.clock.duration,
                    isPlaying: self.isPlaying,
                    artworkData: data
                )
            } else {
                // Allow retry on next metadata refresh if artwork was still loading.
                if self.cachedNowPlayingArtworkSongId == songSnapshot.videoId {
                    self.cachedNowPlayingArtworkSongId = nil
                }
            }
        }
    }

    private func releaseSecurityScopedResource() {
        if let url = activeSecurityScopedURL {
            url.stopAccessingSecurityScopedResource()
            activeSecurityScopedURL = nil
        }
    }
}
