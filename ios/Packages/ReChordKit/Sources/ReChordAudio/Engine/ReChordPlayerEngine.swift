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
    public internal(set) var isPlaying: Bool = false
    public internal(set) var isBuffering: Bool = false
    public internal(set) var lastError: String?
    public internal(set) var activeFormat: PlaybackAudioFormat = PlaybackAudioFormat()
    public internal(set) var fidelityAssessment: AudioFidelity.Assessment
    public internal(set) var activeStreamSourceKind: TrackSourceKind? = nil
    public internal(set) var activeStreamSourceName: String? = nil
    public internal(set) var isUpgradingQuality: Bool = false
    /// Reflects the listener's play/pause intent even while buffering (Android `wantsPlayback` parity).
    public internal(set) var wantsPlayback: Bool = false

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
    /// Optional hook invoked after a user or programmatic seek updates `clock.currentTime` (used by Discord Rich Presence).
    public var onSeekCompleted: (@MainActor (Double) -> Void)?
    /// Optional hook invoked when a track reaches natural end (`skipNext(manual: false)`), reporting `(song, elapsedSeconds, durationSeconds)`.
    public var onNaturalTrackEnded: (@MainActor (Song, Double, Double) -> Void)?
    /// Optional async artwork data provider used to populate iOS Lock Screen & Control Center artwork.
    public var artworkDataProvider: (@MainActor (Song) async -> Data?)?
    /// True while connected to a Listen Together party (keeps YouTube sync consistent and skips add-on swaps / video autoplay).
    public var isInListenTogetherParty: Bool = false {
        didSet {
            if oldValue != isInListenTogetherParty {
                refreshAutomixPlanIfNeeded()
            }
        }
    }

    public var currentSong: Song? { queue.currentSong }
    public var spectrumAnalyzer: SpectrumAnalyzer { renderState.spectrum }
    public var isUsingRemoteTransport: Bool { usingRemoteTransport }

    /// True while Now Playing should show the pulsing `"Upgrading quality"` indicator —
    /// either during seamless lossless upgrade or while resolving/buffering an unconfirmed stream.
    public var isShowingUpgradingQualityBadge: Bool {
        let isDiskBacked = currentSong.map {
            $0.localURL?.isFileURL == true || $0.sourceKind == .local || $0.sourceKind == .download
        } ?? false
        return PlaybackAudioFormat.shouldShowUpgradingBadge(
            isUpgradingQuality: isUpgradingQuality,
            isBuffering: isBuffering,
            hasConfirmedFormat: activeFormat.codecName != nil,
            isLocalTrack: isDiskBacked
        )
    }
    public internal(set) var currentRouteSnapshot: AudioRouteSnapshot = AudioRouteSnapshot(
        routeKind: .speaker,
        portName: "Speaker",
        hardwareSampleRateHz: 48_000,
        systemOutputVolume: 1.0
    )
    public internal(set) var activeLoudnessGainDb: Double? = nil
    public internal(set) var activeLoudnessSource: String? = nil
    /// True when `AVAudioSourceNode` connects directly to `AVAudioEngine.outputNode` (no `mainMixerNode`).
    public internal(set) var isDirectOutputGraphActive: Bool = false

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

    /// True when ReChord's in-app Spatial Audio stereo widener is actively processing the current track
    /// (bypassed in Pure Path or whenever the active track is already Dolby Atmos).
    public var isSpatialAudioEffectActive: Bool {
        guard settings.spatialAudio,
              !isEffectivePurePathActive,
              !activeFormat.isSpatialDolbyAtmos else {
            return false
        }
        if usingRemoteTransport {
            return remotePlayer.isSpatialWidenerActiveOnCurrentItem
        }
        return true
    }

    /// True when Apple's system Spatial Audio / Dolby Atmos renderer is active on the current output route.
    public var isAppleSpatialAudioActive: Bool {
        currentRouteSnapshot.isSpatialAudioEnabled
            || currentRouteSnapshot.renderingMode.isSpatialOrAtmos
            || activeFormat.isSpatialDolbyAtmos
    }

    /// Concise Apple Spatial Audio / Dolby Atmos rendering label for Output & Pipeline UI, or nil when stereo.
    public var activeSystemSpatialLabel: String? {
        if activeFormat.isSpatialDolbyAtmos {
            return "Dolby Atmos"
        }
        if let modeLabel = currentRouteSnapshot.renderingMode.displayLabel {
            return modeLabel
        }
        if currentRouteSnapshot.isSpatialAudioEnabled {
            return "Apple Spatial Audio"
        }
        return nil
    }

    /// Route-aware Equalizer status label (shows "Bypassed" when Pure Path or USB Auto Pure Path is active).
    public var activeEqualizerStatusLabel: String {
        settings.activeEqualizerLabel(for: activeFormat.routeKind)
    }

    /// Effective playback speed after honoring Pure Path / USB Auto Pure Path bypass.
    public var effectivePlaybackSpeed: Float {
        isEffectivePurePathActive ? 1.0 : PlaybackTuning.clampSpeed(settings.playbackSpeed)
    }

    /// Effective pitch shift in cents (semitone offset + concert tuning) after honoring Pure Path bypass.
    public var effectivePlaybackPitchCents: Float {
        isEffectivePurePathActive ? 0.0 : settings.effectivePlaybackPitchCents
    }

    /// True when Speed, Pitch, or Concert Tuning is actively modifying playback.
    public var isEffectiveSpeedPitchActive: Bool {
        guard !isEffectivePurePathActive else { return false }
        if usingRemoteTransport {
            return abs(PlaybackTuning.clampSpeed(settings.playbackSpeed) - 1.0) >= 0.005
        }
        return settings.isPlaybackTuningActive
    }

    /// Route-aware Speed & Pitch status label ("1.0×", "Bypassed", or active summary).
    public var activeSpeedPitchStatusLabel: String {
        if isEffectivePurePathActive {
            return "Bypassed"
        }
        if usingRemoteTransport {
            let speed = PlaybackTuning.clampSpeed(settings.playbackSpeed)
            return PlaybackTuning.formatSpeed(speed)
        }
        return settings.activeSpeedPitchLabel(for: activeFormat.routeKind)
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

    public internal(set) var activeVideoPlayer: AVPlayer? = nil
    public internal(set) var hasActiveVideoTrack: Bool = false
    public internal(set) var isAppForeground: Bool = true
    public internal(set) var isAudioHardwareSuspendedForIdle: Bool = false

    // MARK: - Per-Track Quality & Version Overrides (SongActionsMenu Parity)
    public enum TrackQualityOverride: Sendable, Equatable {
        case upgraded
        case original
    }
    public internal(set) var manualQualityOverrides: [String: TrackQualityOverride] = [:]
    public internal(set) var isConvertingMediaVersion: Bool = false

    // MARK: - Sleep Timer
    public internal(set) var sleepTimerEndDate: Date? = nil
    public internal(set) var sleepTimerEndOfTrack: Bool = false
    public internal(set) var sleepTimerStopAfterEntryId: String? = nil
    public internal(set) var sleepTimerStopAfterTitle: String? = nil
    public internal(set) var sleepTimerRemainingSeconds: Int = 0
    public var isSleepTimerActive: Bool {
        sleepTimerEndOfTrack || sleepTimerStopAfterEntryId != nil || sleepTimerEndDate != nil
    }
    public var sleepTimerStatusLabel: String? {
        if let title = sleepTimerStopAfterTitle, sleepTimerStopAfterEntryId != nil {
            return "After \(title)"
        }
        if sleepTimerEndOfTrack { return "End of track" }
        guard sleepTimerEndDate != nil, sleepTimerRemainingSeconds > 0 else { return nil }
        let mins = sleepTimerRemainingSeconds / 60
        let secs = sleepTimerRemainingSeconds % 60
        if mins > 0 {
            return String(format: "%d:%02d", mins, secs)
        }
        return "\(secs)s"
    }

    // MARK: - AutoMix Live & Upcoming State (Android #133 + Dual-Deck Parity)
    public internal(set) var automixLiveStatus: AutomixLiveStatus? = nil
    public internal(set) var upcomingAutomixSummary: AutomixUpcomingSummary? = nil
    public internal(set) var automixVisualState: AutomixVisualState? = nil
    public internal(set) var automixMixViewModel: MixTransitionViewModel? = nil
    public internal(set) var isAnalyzingAutomix: Bool = false

    /// True when Music Video playback is active (AutoMix is disabled for video tracks, matching Android).
    public var isAutomixBlockedByVideo: Bool {
        videoDisplayRequested || activeVideoPlayer != nil || (currentSong?.isVideo == true && !settings.preferAudioOnly)
    }

    /// True when connected to a Listen Together party (AutoMix pauses in party rooms, matching Android).
    public var isAutomixBlockedByParty: Bool {
        isInListenTogetherParty
    }

    /// True when AutoMix is enabled and not blocked by Pure Path, Music Video, or Listen Together party.
    public var isAutomixCurrentlyAllowed: Bool {
        settings.automixEnabled
            && !isEffectivePurePathActive
            && !isAutomixBlockedByVideo
            && !isAutomixBlockedByParty
    }

    @ObservationIgnored var automixAnalysisCache: [String: TrackAnalysisResult] = [:]
    @ObservationIgnored var automixAnalysisCacheOrder: [String] = []
    @ObservationIgnored var automixActivePlan: AutoMixPlan? = nil
    @ObservationIgnored var automixActiveWindow: SmartAutomixWindow? = nil
    @ObservationIgnored var automixTransitionTriggeredForSongId: String? = nil
    @ObservationIgnored var automixArmRetryPair: String? = nil
    @ObservationIgnored var automixArmRetryCount: Int = 0
    @ObservationIgnored var automixArmRetryAfter: TimeInterval = 0
    @ObservationIgnored var automixVisualGeneration: UInt64 = 0
    @ObservationIgnored var automixSecondaryArmedSongId: String? = nil
    @ObservationIgnored var automixSecondaryStartSeconds: Double = 0
    @ObservationIgnored var automixPendingStartOffsetSongId: String? = nil
    @ObservationIgnored var automixPendingStartOffsetSeconds: Double = 0
    @ObservationIgnored var isSleepTimerFadingOut: Bool = false

    /// Grace window before pausing `AVAudioEngine` and releasing `AVAudioSession` after user pauses
    /// in the foreground (keeps quick bit-perfect USB DAC pause/resume instant with zero re-clock pop).
    public var idleHardwareReleaseDelay: Duration = .seconds(8)
    /// Short grace window before releasing audio hardware while paused in the background
    /// (preserves Dynamic Island / Lock Screen pause state across quick app-switches without holding hardware).
    public var backgroundIdleHardwareReleaseDelay: Duration = .seconds(3)
    /// Duration of the gentle volume fade-out before pausing when Sleep Timer Fade Out is enabled.
    public var sleepTimerFadeDuration: Duration = .seconds(3)
    /// Optional override for playback fade duration (primarily for tests); nil uses `settings.playbackFadeMs`.
    public var playbackFadeDurationOverride: Duration? = nil
    /// Effective duration of the smooth volume ramp on user pause/resume when `settings.playbackFadeMs > 0`.
    public var playbackFadeDuration: Duration {
        if let override = playbackFadeDurationOverride { return override }
        return .milliseconds(max(0, settings.playbackFadeMs))
    }

    static let logger = Logger(subsystem: "com.rechord.app", category: "PlayerEngine")
    /// Dedicated non-cooperative serial queue for blocking PCM/Opus/FLAC decode loops so `Thread.sleep`
    /// and `NSCondition.wait` never occupy Swift's cooperative thread pool and the SPSC ring buffer
    /// strictly maintains single-producer ownership across rapid seeks/skips.
    nonisolated static let decodeQueue = DispatchQueue(
        label: "com.rechord.audio.decode",
        qos: .userInitiated
    )
    /// Dedicated serial queue for pre-decoding the incoming AutoMix deck into `renderState.dualDeck.secondaryRing`.
    nonisolated static let secondaryDecodeQueue = DispatchQueue(
        label: "com.rechord.audio.automix.decode",
        qos: .utility
    )

    struct ActiveLocalTrackMetadata: Sendable {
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

    struct RouteRateNegotiationKey: Equatable {
        let routeKind: AudioRouteKind
        let portName: String
        let desiredSampleRateHz: Int
    }

    struct ManagedHandles: Sendable {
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
        var automixTask: Task<Void, Never>?
        var automixSecondaryDecodeTask: DecodeCancellationToken?
        var decodeTask: DecodeCancellationToken?
        var clockTask: Task<Void, Never>?
        var idleReleaseTask: Task<Void, Never>?
        var queuePersistTask: Task<Void, Never>?
        var activeSecurityScopedURL: URL?
    }

    let sessionSupervisor: AudioSessionSupervisor
    let queueStore: PersistedQueueStore
    let nowPlayingBridge = NowPlayingBridge()
    let renderState: PlaybackRenderState
    let remotePlayer = RemoteStreamPlayer()
    let managedHandles = Mutex(ManagedHandles())

    var usingRemoteTransport: Bool = false
    var videoDisplayRequested: Bool = false
    var spectrumRequested: Bool = false
    var hasAttemptedFallbackForCurrentTrack: Bool = false
    var wasPlayingBeforeInterruption: Bool = false
    var needsEngineReconfigureOnResume: Bool = false
    var needsSeekOnResume: Bool = false
    var activeSessionRenegotiations: Int = 0
    var pendingRouteSwitchDuringRenegotiation: Bool = false
    var isRenegotiatingAudioSession: Bool { activeSessionRenegotiations > 0 }
    var requestedDirectOutputGraph: Bool = false
    var lastNegotiatedRateKey: RouteRateNegotiationKey? = nil
    var currentAppOutputGain: Float = 1.0
    var cachedNowPlayingArtworkSongId: String? = nil
    var activeLocalMetadata: ActiveLocalTrackMetadata? = nil
    @ObservationIgnored var hasBootstrappedAudioSystem: Bool = false
    @ObservationIgnored var didMutateQueueSinceLaunch: Bool = false
    @ObservationIgnored var hasCompletedColdStartRestore: Bool = false
    @ObservationIgnored var queuePersistGeneration: UInt64 = 0
    @ObservationIgnored var pendingRestoredStartOffset: (videoId: String, seconds: Double)? = nil
    var activeLocalPlaybackURL: URL?
    var trackLoadGeneration: UInt64 = 0
    // Mutated strictly on @MainActor; stopped/removed in deinit when no other references exist.
    @ObservationIgnored nonisolated(unsafe) var engine: AVAudioEngine?
    @ObservationIgnored var sourceNode: AVAudioSourceNode?
    @ObservationIgnored var timePitchNode: AVAudioUnitTimePitch?
    @ObservationIgnored var engineSampleRate: Double = 48_000
    @ObservationIgnored nonisolated(unsafe) var configChangeObserver: NSObjectProtocol?

    var activeProgressiveStream: ProgressiveLosslessStream? {
        get { managedHandles.withLock { $0.activeProgressiveStream } }
        set { managedHandles.withLock { $0.activeProgressiveStream = newValue } }
    }
    var activeWebMOpusStream: ProgressiveWebMOpusStream? {
        get { managedHandles.withLock { $0.activeWebMOpusStream } }
        set { managedHandles.withLock { $0.activeWebMOpusStream = newValue } }
    }
    var resolveTask: Task<Void, Never>? {
        get { managedHandles.withLock { $0.resolveTask } }
        set { managedHandles.withLock { $0.resolveTask = newValue } }
    }
    var seamlessUpgradeTask: Task<Void, Never>? {
        get { managedHandles.withLock { $0.seamlessUpgradeTask } }
        set { managedHandles.withLock { $0.seamlessUpgradeTask = newValue } }
    }
    var sessionActivationTask: Task<Void, Never>? {
        get { managedHandles.withLock { $0.sessionActivationTask } }
        set { managedHandles.withLock { $0.sessionActivationTask = newValue } }
    }
    var routeReconfigureTask: Task<Void, Never>? {
        get { managedHandles.withLock { $0.routeReconfigureTask } }
        set { managedHandles.withLock { $0.routeReconfigureTask = newValue } }
    }
    var sleepTimerTask: Task<Void, Never>? {
        get { managedHandles.withLock { $0.sleepTimerTask } }
        set { managedHandles.withLock { $0.sleepTimerTask = newValue } }
    }
    var autoplayRefillTask: Task<Void, Never>? {
        get { managedHandles.withLock { $0.autoplayRefillTask } }
        set { managedHandles.withLock { $0.autoplayRefillTask = newValue } }
    }
    var nextAlbumTask: Task<Void, Never>? {
        get { managedHandles.withLock { $0.nextAlbumTask } }
        set { managedHandles.withLock { $0.nextAlbumTask = newValue } }
    }
    var preloadNextTask: Task<Void, Never>? {
        get { managedHandles.withLock { $0.preloadNextTask } }
        set { managedHandles.withLock { $0.preloadNextTask = newValue } }
    }
    var streamCacheTask: Task<Void, Never>? {
        get { managedHandles.withLock { $0.streamCacheTask } }
        set { managedHandles.withLock { $0.streamCacheTask = newValue } }
    }
    var playbackFadeTask: Task<Void, Never>? {
        get { managedHandles.withLock { $0.playbackFadeTask } }
        set { managedHandles.withLock { $0.playbackFadeTask = newValue } }
    }
    var videoResolveTask: Task<Void, Never>? {
        get { managedHandles.withLock { $0.videoResolveTask } }
        set { managedHandles.withLock { $0.videoResolveTask = newValue } }
    }
    var nowPlayingArtworkTask: Task<Void, Never>? {
        get { managedHandles.withLock { $0.nowPlayingArtworkTask } }
        set { managedHandles.withLock { $0.nowPlayingArtworkTask = newValue } }
    }
    var automixTask: Task<Void, Never>? {
        get { managedHandles.withLock { $0.automixTask } }
        set { managedHandles.withLock { $0.automixTask = newValue } }
    }
    var automixSecondaryDecodeTask: DecodeCancellationToken? {
        get { managedHandles.withLock { $0.automixSecondaryDecodeTask } }
        set { managedHandles.withLock { $0.automixSecondaryDecodeTask = newValue } }
    }
    var decodeTask: DecodeCancellationToken? {
        get { managedHandles.withLock { $0.decodeTask } }
        set { managedHandles.withLock { $0.decodeTask = newValue } }
    }
    var clockTask: Task<Void, Never>? {
        get { managedHandles.withLock { $0.clockTask } }
        set { managedHandles.withLock { $0.clockTask = newValue } }
    }
    var idleReleaseTask: Task<Void, Never>? {
        get { managedHandles.withLock { $0.idleReleaseTask } }
        set { managedHandles.withLock { $0.idleReleaseTask = newValue } }
    }
    var queuePersistTask: Task<Void, Never>? {
        get { managedHandles.withLock { $0.queuePersistTask } }
        set { managedHandles.withLock { $0.queuePersistTask = newValue } }
    }
    var activeSecurityScopedURL: URL? {
        get { managedHandles.withLock { $0.activeSecurityScopedURL } }
        set { managedHandles.withLock { $0.activeSecurityScopedURL = newValue } }
    }

    public convenience init(
        settings: AppSettings,
        deferAudioSetup: Bool = false,
        queueStore: PersistedQueueStore = .shared
    ) {
        self.init(
            settings: settings,
            sessionSupervisor: AudioSessionSupervisor(),
            deferAudioSetup: deferAudioSetup,
            queueStore: queueStore
        )
    }

    internal init(
        settings: AppSettings,
        sessionSupervisor: AudioSessionSupervisor,
        deferAudioSetup: Bool = false,
        queueStore: PersistedQueueStore = .shared
    ) {
        self.settings = settings
        self.sessionSupervisor = sessionSupervisor
        self.queueStore = queueStore
        self.renderState = PlaybackRenderState(sampleRate: 48_000)
        self.fidelityAssessment = AudioFidelity.assess(AudioFidelity.Inputs(routeKind: .speaker))

        remotePlayer.onTrackEnded = { [weak self] in
            guard let self, self.wantsPlayback, self.isPlaying, !self.isBuffering, self.resolveTask == nil else { return }
            self.skipNext(manual: false)
        }
        remotePlayer.onVideoStateChanged = { [weak self] hasVideo, activePlayer in
            guard let self else { return }
            let wasActive = self.activeVideoPlayer != nil
            self.hasActiveVideoTrack = hasVideo
            self.activeVideoPlayer = activePlayer
            if wasActive != (activePlayer != nil) {
                self.refreshAutomixPlanIfNeeded()
            }
        }
        remotePlayer.onBufferingChanged = { [weak self] waiting in
            guard let self, self.usingRemoteTransport else { return }
            if waiting {
                if self.wantsPlayback {
                    self.isBuffering = true
                }
            } else {
                self.isBuffering = false
            }
        }
        remotePlayer.onMeasuredFormat = { [weak self] measured in
            guard let self, self.usingRemoteTransport else { return }
            let nextCodec = measured.codecName ?? self.activeFormat.codecName
            let nextIsLossless: Bool = {
                guard let c = nextCodec?.lowercased() else { return false }
                return ["flac", "alac", "wav", "aiff", "pcm", "dsd"].contains { c.contains($0) }
            }()
            let nextSourceRate = measured.sampleRateHz ?? self.activeFormat.sourceSampleRateHz
            self.activeFormat = PlaybackAudioFormat(
                codecName: nextCodec,
                sourceSampleRateHz: nextSourceRate,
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
            self.syncDspSettings()
            let dur = self.remotePlayer.durationSeconds()
            self.handleMeasuredDurationUpdate(dur)
            // If AVPlayer just revealed a native sample rate that differs from the current hardware clock
            // on a native-rate-switching output (e.g. 44.1 / 96 kHz ALAC over USB DAC), renegotiate now.
            if let measuredRate = measured.sampleRateHz,
               measuredRate >= 8_000,
               self.isPlaying,
               self.wantsPlayback,
               self.settings.shouldMatchNativeSampleRate(for: self.activeFormat.routeKind),
               let outRate = self.activeFormat.outputSampleRateHz,
               abs(outRate - measuredRate) >= 1 {
                let rateKey = RouteRateNegotiationKey(
                    routeKind: self.activeFormat.routeKind,
                    portName: self.activeFormat.outputPortName,
                    desiredSampleRateHz: measuredRate
                )
                if rateKey != self.lastNegotiatedRateKey {
                    self.routeReconfigureTask?.cancel()
                    self.routeReconfigureTask = Task { @MainActor [weak self] in
                        guard let self else { return }
                        await self.reconfigureActiveOutputPipeline(forceRateRenegotiation: true)
                    }
                }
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
        nowPlayingBridge.watchSyncEnabledProvider = { [weak self] in
            self?.settings.appleWatchSyncEnabled ?? true
        }
        nowPlayingBridge.watchShowLyricsProvider = { [weak self] in
            self?.settings.appleWatchShowLyrics ?? true
        }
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
        handles.automixTask?.cancel()
        handles.automixSecondaryDecodeTask?.cancel()
        handles.decodeTask?.cancel()
        handles.clockTask?.cancel()
        handles.idleReleaseTask?.cancel()
        handles.queuePersistTask?.cancel()
        handles.activeProgressiveStream?.cancel()
        handles.activeWebMOpusStream?.cancel()
        engine?.stop()
        if let url = handles.activeSecurityScopedURL {
            url.stopAccessingSecurityScopedResource()
        }
    }

}
