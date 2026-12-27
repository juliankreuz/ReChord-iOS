// ReChordAudio — Remote HTTPS stream source contract & AVPlayer streaming bridge for online tracks.
// Keeps local/downloaded/WebM-Opus/Lossless tracks on our zero-lock AVAudioEngine path while enabling
// instant playback of YouTube Music, JioSaavn, and Open Add-on streams with custom HTTP headers
// and frame-locked Music Video rendering (both on AVPlayer audio and synced to CoreAudio AVAudioEngine).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import AVFoundation
import Foundation
import MediaToolbox
import ReChordCore
import ReChordDSP
import Synchronization

/// Per-item, lock-free context owned by `MTAudioProcessingTap` for stereo spatial widening
/// (non-Atmos stereo items only) and read-only heard-bass observation.
/// Each `AVPlayerItem` gets its own instance so overlapping teardown never causes concurrent writers.
private final class RemoteAudioTapContext: @unchecked Sendable {
    let analyzer = HeardBassAnalyzer()
    let spatial = RealtimeSpatialAudio()
    let enabled = Atomic<Bool>(false)
    let spatialEnabled = Atomic<Bool>(false)
    var sampleRate: Double = 48_000
    var channelCount: Int32 = 2
    var isNonInterleaved: Bool = true
    var isFloat32: Bool = true
}

/// Playable remote stream descriptor handed to `ReChordPlayerEngine` by `ReChordNetwork`.
public struct RemoteAudioSource: Sendable, Equatable {
    public let url: URL
    public let headers: [String: String]
    public let mimeType: String?
    public let codecName: String
    public let bitrateKbps: Int
    public let sampleRateHz: Int?
    public let bitDepth: Int?
    public let sourceKind: TrackSourceKind
    public let sourceName: String?
    public let videoURL: URL?
    public let videoHeaders: [String: String]?
    public let resolvedAuthor: String?
    public let resolvedTitle: String?
    public let resolvedArtworkURL: URL?

    public init(
        url: URL,
        headers: [String: String] = [:],
        mimeType: String? = nil,
        codecName: String = "OPUS",
        bitrateKbps: Int = 128,
        sampleRateHz: Int? = nil,
        bitDepth: Int? = nil,
        sourceKind: TrackSourceKind = .youtube,
        sourceName: String? = nil,
        videoURL: URL? = nil,
        videoHeaders: [String: String]? = nil,
        resolvedAuthor: String? = nil,
        resolvedTitle: String? = nil,
        resolvedArtworkURL: URL? = nil
    ) {
        self.url = url
        self.headers = headers
        self.mimeType = mimeType
        self.codecName = codecName
        self.bitrateKbps = bitrateKbps
        self.sampleRateHz = sampleRateHz
        self.bitDepth = bitDepth
        self.sourceKind = sourceKind
        self.sourceName = sourceName
        self.videoURL = videoURL
        self.videoHeaders = videoHeaders
        self.resolvedAuthor = resolvedAuthor
        self.resolvedTitle = resolvedTitle
        self.resolvedArtworkURL = resolvedArtworkURL
    }

    public var isLossless: Bool {
        let lower = codecName.lowercased()
        return ["flac", "alac", "wav", "aiff", "pcm", "dsd"].contains { lower.contains($0) }
    }
}

/// Measured audio track format extracted from `AVPlayerItem` once `readyToPlay`.
struct MeasuredRemoteAudioFormat: Sendable, Equatable {
    let codecName: String?
    let sampleRateHz: Int?
    let bitDepth: Int?
    let bitrateKbps: Int?
    let channelCount: Int?
    let isDolbyAtmos: Bool
}

/// Manages `AVPlayer` playback for remote HTTP/HTTPS streams with custom `User-Agent`/`Origin`/`Referer`
/// headers and frame-locked Music Video rendering (either directly from an HLS audio+video master stream
/// or via a lazily-attached muted secondary video `AVPlayer` synced to AVPlayer OR external AVAudioEngine clock).
@MainActor
final class RemoteStreamPlayer {
    private(set) nonisolated(unsafe) var audioPlayer: AVPlayer?
    private(set) nonisolated(unsafe) var videoPlayer: AVPlayer?
    private nonisolated(unsafe) var endObserver: NSObjectProtocol?
    private nonisolated(unsafe) var failObserver: NSObjectProtocol?
    private nonisolated(unsafe) var statusObservation: NSKeyValueObservation?
    private nonisolated(unsafe) var timeControlStatusObservation: NSKeyValueObservation?
    private nonisolated(unsafe) var videoStatusObservation: NSKeyValueObservation?
    private var pendingVideoURL: URL?
    private var pendingVideoAssetOptions: [String: Any] = [:]
    private var videoSharesAudioPlayer: Bool = false
    private var isVideoVisible: Bool = false
    private var externalClockSeconds: Double = 0
    private var externalClockPlaying: Bool = false

    var hasVideoTrack: Bool { pendingVideoURL != nil }
    var onTrackEnded: (() -> Void)?
    var onPlaybackError: ((String) -> Void)?
    var onBufferingChanged: ((Bool) -> Void)?
    var onVideoStateChanged: ((_ hasVideo: Bool, _ activePlayer: AVPlayer?) -> Void)?
    var onMeasuredFormat: ((MeasuredRemoteAudioFormat) -> Void)?
    private let formatInspectTaskBox = Mutex<Task<Void, Never>?>(nil)
    private var formatInspectTask: Task<Void, Never>? {
        get { formatInspectTaskBox.withLock { $0 } }
        set { formatInspectTaskBox.withLock { $0 = newValue } }
    }
    private var loadGeneration: UInt64 = 0
    private var desiredPlayIntent: Bool = false
    private(set) var desiredPlaybackRate: Float = 1.0
    private var isSpectrumEnabled: Bool = false
    private var isSpatialAudioEnabled: Bool = false
    private var isPurePathActive: Bool = false
    private var currentSourceIsHLS: Bool = false
    private var currentItemIsSpatialOrMultichannel: Bool = false
    private var activeTapContext: RemoteAudioTapContext?

    /// True when the active `AVPlayerItem` has our stereo `MTAudioProcessingTap` attached
    /// (non-HLS, non-Atmos, stereo) so ReChord's in-app Spatial Audio stereo widener is active.
    var isSpatialWidenerActiveOnCurrentItem: Bool {
        guard isSpatialAudioEnabled, !isPurePathActive, !currentSourceIsHLS, !currentItemIsSpatialOrMultichannel else {
            return false
        }
        return activeTapContext != nil
    }

    deinit {
        let task = formatInspectTaskBox.withLock { box -> Task<Void, Never>? in
            let old = box
            box = nil
            return old
        }
        task?.cancel()
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        if let failObserver {
            NotificationCenter.default.removeObserver(failObserver)
        }
        statusObservation?.invalidate()
        timeControlStatusObservation?.invalidate()
        videoStatusObservation?.invalidate()
        let ap = audioPlayer
        let vp = videoPlayer
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                ap?.currentItem?.audioMix = nil
                ap?.pause()
                ap?.replaceCurrentItem(with: nil)
                vp?.pause()
                vp?.replaceCurrentItem(with: nil)
            }
        } else {
            Task { @MainActor in
                ap?.currentItem?.audioMix = nil
                ap?.pause()
                ap?.replaceCurrentItem(with: nil)
                vp?.pause()
                vp?.replaceCurrentItem(with: nil)
            }
        }
    }

    func load(source: RemoteAudioSource, autoPlay: Bool, startAtSeconds: Double? = nil) {
        stop()
        loadGeneration &+= 1
        let generation = loadGeneration
        desiredPlayIntent = autoPlay

        var assetOptions: [String: Any] = [:]
        if !source.headers.isEmpty {
            assetOptions["AVURLAssetHTTPHeaderFieldsKey"] = source.headers
        }
        let asset = AVURLAsset(url: source.url, options: assetOptions)
        let item = AVPlayerItem(asset: asset)
        item.audioTimePitchAlgorithm = .spectral
        item.allowedAudioSpatializationFormats = isPurePathActive ? [] : .monoStereoAndMultichannel
        let player = AVPlayer(playerItem: item)
        player.automaticallyWaitsToMinimizeStalling = true
        player.defaultRate = desiredPlaybackRate

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.loadGeneration == generation else { return }
                self.onTrackEnded?()
            }
        }

        failObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] notification in
            let message = (notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)?.localizedDescription
                ?? "Remote stream failed to play."
            Task { @MainActor [weak self] in
                guard let self, self.loadGeneration == generation else { return }
                self.onPlaybackError?(message)
            }
        }

        statusObservation = Self.observeItemStatus(item) { [weak self] status, errorMessage in
            guard let owner = self else { return }
            if status == .failed {
                let message = errorMessage ?? "Unable to open audio stream."
                Task { @MainActor in
                    guard owner.loadGeneration == generation else { return }
                    owner.onPlaybackError?(message)
                }
            } else if status == .readyToPlay {
                Task { @MainActor in
                    guard owner.loadGeneration == generation,
                          let currentItem = owner.audioPlayer?.currentItem else { return }
                    owner.inspectMeasuredAudioFormat(for: currentItem)
                }
            }
        }

        timeControlStatusObservation = Self.observeTimeControlStatus(player) { [weak self] _ in
            guard let owner = self else { return }
            Task { @MainActor in
                guard owner.loadGeneration == generation,
                      let currentPlayer = owner.audioPlayer else { return }
                let waiting = (currentPlayer.timeControlStatus == .waitingToPlayAtSpecifiedRate)
                owner.onBufferingChanged?(waiting)
            }
        }

        pendingVideoURL = source.videoURL
        videoSharesAudioPlayer = (source.videoURL != nil && source.videoURL == source.url)
        let urlLower = source.url.absoluteString.lowercased()
        let mimeLower = (source.mimeType ?? "").lowercased()
        currentSourceIsHLS = source.url.pathExtension.lowercased() == "m3u8"
            || urlLower.contains(".m3u8")
            || mimeLower.contains("mpegurl")
            || videoSharesAudioPlayer

        var videoOptions: [String: Any] = [:]
        let effectiveVideoHeaders = source.videoHeaders ?? source.headers
        if !effectiveVideoHeaders.isEmpty {
            videoOptions["AVURLAssetHTTPHeaderFieldsKey"] = effectiveVideoHeaders
        }
        pendingVideoAssetOptions = videoOptions

        audioPlayer = player
        if let startAtSeconds, startAtSeconds > 0.5 {
            let target = CMTime(seconds: startAtSeconds, preferredTimescale: 600)
            Self.seekPlayer(player, to: target) { [weak self] finished in
                guard let owner = self else { return }
                Task { @MainActor in
                    guard owner.loadGeneration == generation, owner.desiredPlayIntent else { return }
                    // Resume both on normal completion AND if superseded by a follow-up seek while play intent remains active.
                    if finished || (owner.audioPlayer?.rate == 0) {
                        owner.audioPlayer?.play()
                    }
                }
            }
        } else if autoPlay {
            player.play()
        }
        if isVideoVisible {
            attachVideoPlayerIfNeeded(autoPlay: autoPlay)
        } else {
            notifyVideoState()
        }
    }

    func setVideoVisible(_ visible: Bool) {
        isVideoVisible = visible
        if visible {
            let audioPlaying: Bool
            if let audioPlayer {
                audioPlaying = (audioPlayer.timeControlStatus == .playing)
                    || (audioPlayer.timeControlStatus == .waitingToPlayAtSpecifiedRate)
                    || (audioPlayer.rate > 0)
            } else {
                audioPlaying = externalClockPlaying
            }
            attachVideoPlayerIfNeeded(autoPlay: audioPlaying)
        } else {
            detachVideoPlayer()
        }
    }

    var hasPendingVideoSource: Bool {
        pendingVideoURL != nil
    }

    /// Attaches an on-demand resolved video URL strictly after the user enables Music Video mode
    /// or selects a Music Video item. Supports both AVPlayer audio and AVAudioEngine (Opus/FLAC) external clock.
    func attachOnDemandVideo(
        url: URL,
        headers: [String: String],
        externalSeconds: Double? = nil,
        externalPlaying: Bool? = nil
    ) {
        if let externalSeconds { externalClockSeconds = max(0, externalSeconds) }
        if let externalPlaying { externalClockPlaying = externalPlaying }
        pendingVideoURL = url
        pendingVideoAssetOptions = headers.isEmpty ? [:] : ["AVURLAssetHTTPHeaderFieldsKey": headers]
        videoSharesAudioPlayer = (audioPlayer != nil && url == (audioPlayer?.currentItem?.asset as? AVURLAsset)?.url)
        if isVideoVisible {
            let audioPlaying: Bool
            if let audioPlayer {
                audioPlaying = (audioPlayer.timeControlStatus == .playing)
                    || (audioPlayer.timeControlStatus == .waitingToPlayAtSpecifiedRate)
                    || (audioPlayer.rate > 0)
            } else {
                audioPlaying = externalClockPlaying
            }
            attachVideoPlayerIfNeeded(autoPlay: audioPlaying)
        } else {
            notifyVideoState()
        }
    }

    /// Syncs a muted video player against an external CoreAudio (`AVAudioEngine`) clock when playing WebM Opus or FLAC.
    func syncVideoToExternalClock(seconds: Double, playing: Bool, forceSeek: Bool = false) {
        externalClockSeconds = max(0, seconds)
        externalClockPlaying = playing
        guard audioPlayer == nil, isVideoVisible, !videoSharesAudioPlayer, let videoPlayer else { return }
        if !playing {
            videoPlayer.pause()
            if forceSeek {
                let target = CMTime(seconds: externalClockSeconds, preferredTimescale: 600)
                videoPlayer.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
            }
            return
        }
        guard videoPlayer.currentItem?.status == .readyToPlay else { return }
        let videoSec = videoPlayer.currentTime().seconds
        if forceSeek || !videoSec.isFinite || abs(externalClockSeconds - videoSec) > 0.45 {
            let target = CMTime(seconds: externalClockSeconds, preferredTimescale: 600)
            videoPlayer.seek(
                to: target,
                toleranceBefore: CMTime(seconds: 0.15, preferredTimescale: 600),
                toleranceAfter: CMTime(seconds: 0.15, preferredTimescale: 600)
            )
        }
        if videoPlayer.rate == 0 {
            videoPlayer.play()
        }
    }

    func play(resetVolume: Bool = true) {
        desiredPlayIntent = true
        if resetVolume {
            audioPlayer?.volume = 1.0
        }
        audioPlayer?.play()
        if isVideoVisible {
            attachVideoPlayerIfNeeded(autoPlay: true)
            if !videoSharesAudioPlayer {
                syncVideoToAudio(playing: true)
            }
        }
    }

    func setVolume(_ volume: Float) {
        audioPlayer?.volume = max(0, min(1, volume))
    }

    /// Updates playback speed without auto-starting a paused `AVPlayer`.
    /// Uses `AVPlayer.defaultRate` so subsequent `play()` calls preserve the configured rate
    /// while keeping `automaticallyWaitsToMinimizeStalling` intact.
    func setPlaybackSpeed(_ speed: Float) {
        let clamped = PlaybackTuning.clampSpeed(speed)
        desiredPlaybackRate = clamped
        if let ap = audioPlayer {
            ap.defaultRate = clamped
            let isActive = desiredPlayIntent && (
                ap.timeControlStatus == .playing
                || ap.timeControlStatus == .waitingToPlayAtSpecifiedRate
                || ap.rate > 0
            )
            if isActive && abs(ap.rate - clamped) >= 0.001 {
                ap.rate = clamped
            }
        }
        if !videoSharesAudioPlayer, let vp = videoPlayer {
            vp.defaultRate = clamped
            let isVideoActive = vp.timeControlStatus == .playing
                || vp.timeControlStatus == .waitingToPlayAtSpecifiedRate
                || vp.rate > 0
            if isVideoActive && abs(vp.rate - clamped) >= 0.001 {
                vp.rate = clamped
            }
        }
    }

    func pause() {
        desiredPlayIntent = false
        activeTapContext?.analyzer.clear()
        audioPlayer?.pause()
        if !videoSharesAudioPlayer {
            videoPlayer?.pause()
        }
    }

    func seek(to seconds: Double) {
        activeTapContext?.analyzer.clear()
        activeTapContext?.spatial.resetState()
        let target = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
        audioPlayer?.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        if !videoSharesAudioPlayer {
            videoPlayer?.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        }
    }

    func setSpectrumEnabled(_ enabled: Bool) {
        isSpectrumEnabled = enabled
        activeTapContext?.enabled.store(enabled, ordering: .relaxed)
        if !enabled {
            activeTapContext?.analyzer.clear()
        }
    }

    func setSpatialAudioEnabled(_ enabled: Bool) {
        isSpatialAudioEnabled = enabled
        let effective = enabled && !isPurePathActive && !currentItemIsSpatialOrMultichannel
        activeTapContext?.spatialEnabled.store(effective, ordering: .releasing)
        activeTapContext?.spatial.setEnabled(effective)
    }

    func setPurePathActive(_ active: Bool) {
        isPurePathActive = active
        audioPlayer?.currentItem?.allowedAudioSpatializationFormats = active ? [] : .monoStereoAndMultichannel
        let effective = isSpatialAudioEnabled && !active && !currentItemIsSpatialOrMultichannel
        activeTapContext?.spatialEnabled.store(effective, ordering: .releasing)
        activeTapContext?.spatial.setEnabled(effective)
    }

    /// Returns heard bass loudness in `[0...1]` aligned to `AVPlayer.currentTime()`, or `-1` when unheard/unavailable.
    func sampleBassEnergy() -> Float {
        guard let player = audioPlayer,
              player.timeControlStatus == .playing,
              let ctx = activeTapContext else {
            return -1
        }
        let time = player.currentTime()
        guard time.isNumeric else { return -1 }
        let sec = time.seconds
        guard sec.isFinite, sec >= 0 else { return -1 }
        let timeUs = ReChordSafeMath.safeRoundedInt64(sec * 1_000_000.0, min: 0, max: Int64.max / 2, default: 0)
        return ctx.analyzer.readBass(atTimeUs: timeUs)
    }

    func currentSeconds() -> Double {
        guard let time = audioPlayer?.currentTime(), time.isNumeric else { return 0 }
        let sec = time.seconds
        return sec.isFinite ? max(0, sec) : 0
    }

    func durationSeconds() -> Double {
        guard let dur = audioPlayer?.currentItem?.duration, dur.isNumeric else { return 0 }
        let sec = dur.seconds
        return sec.isFinite ? max(0, sec) : 0
    }

    /// Periodic drift correction for dual-player (separate adaptive audio + video) streams.
    func syncVideoDriftIfNeeded() {
        guard isVideoVisible, !videoSharesAudioPlayer,
              let videoPlayer, let audioPlayer,
              videoPlayer.currentItem?.status == .readyToPlay else { return }
        let audioSec = audioPlayer.currentTime().seconds
        let videoSec = videoPlayer.currentTime().seconds
        guard audioSec.isFinite, videoSec.isFinite else { return }
        if abs(audioSec - videoSec) > 0.45 {
            let target = CMTime(seconds: max(0, audioSec), preferredTimescale: 600)
            videoPlayer.seek(
                to: target,
                toleranceBefore: CMTime(seconds: 0.15, preferredTimescale: 600),
                toleranceAfter: CMTime(seconds: 0.15, preferredTimescale: 600)
            )
        }
    }

    func syncVideoToAudio(playing: Bool) {
        guard isVideoVisible, !videoSharesAudioPlayer, let videoPlayer else { return }
        if let audioPlayer {
            if playing {
                let audioTime = audioPlayer.currentTime()
                if audioTime.isNumeric {
                    videoPlayer.seek(
                        to: audioTime,
                        toleranceBefore: CMTime(seconds: 0.2, preferredTimescale: 600),
                        toleranceAfter: CMTime(seconds: 0.2, preferredTimescale: 600)
                    )
                }
                videoPlayer.play()
            } else {
                videoPlayer.pause()
            }
        } else {
            syncVideoToExternalClock(seconds: externalClockSeconds, playing: playing, forceSeek: true)
        }
    }

    private func attachVideoPlayerIfNeeded(autoPlay: Bool) {
        guard isVideoVisible, let videoURL = pendingVideoURL else {
            notifyVideoState()
            return
        }

        // Case A: Primary HLS stream already carries audio + video tracks — render audioPlayer directly!
        if videoSharesAudioPlayer, let audioPlayer {
            videoPlayer = audioPlayer
            notifyVideoState()
            return
        }

        // Case B: Separate adaptive video stream — lazily create a muted secondary AVPlayer and sync once ready.
        if videoPlayer == nil || videoPlayer === audioPlayer {
            let vAsset = AVURLAsset(url: videoURL, options: pendingVideoAssetOptions)
            let vItem = AVPlayerItem(asset: vAsset)
            let vPlayer = AVPlayer(playerItem: vItem)
            vPlayer.isMuted = true // Audio-first: audio stream always drives sound
            vPlayer.automaticallyWaitsToMinimizeStalling = true
            vPlayer.defaultRate = desiredPlaybackRate

            videoStatusObservation?.invalidate()
            let generation = loadGeneration
            videoStatusObservation = Self.observeItemStatus(vItem) { [weak self] status, _ in
                guard status == .readyToPlay, let owner = self else { return }
                Task { @MainActor in
                    guard owner.loadGeneration == generation, owner.isVideoVisible else { return }
                    let playing: Bool
                    if let ap = owner.audioPlayer {
                        playing = (ap.timeControlStatus == .playing) || (ap.rate > 0)
                    } else {
                        playing = owner.externalClockPlaying
                    }
                    owner.syncVideoToAudio(playing: playing)
                }
            }
            videoPlayer = vPlayer
        }
        syncVideoToAudio(playing: autoPlay)
        notifyVideoState()
    }

    private func detachVideoPlayer() {
        videoStatusObservation?.invalidate()
        videoStatusObservation = nil
        if videoSharesAudioPlayer {
            // Never pause or clear the shared HLS audioPlayer when hiding video!
            videoPlayer = nil
        } else {
            videoPlayer?.pause()
            videoPlayer?.replaceCurrentItem(with: nil)
            videoPlayer = nil
        }
        notifyVideoState()
    }

    private func inspectMeasuredAudioFormat(for item: AVPlayerItem) {
        formatInspectTask?.cancel()
        formatInspectTask = Task { @MainActor [weak self] in
            guard let self, self.audioPlayer?.currentItem === item else { return }
            let asset = item.asset
            guard let audioTracks = try? await asset.loadTracks(withMediaType: .audio),
                  let track = audioTracks.first else {
                return
            }
            if Task.isCancelled || self.audioPlayer?.currentItem !== item { return }

            let descriptions = (try? await track.load(.formatDescriptions)) ?? []
            let estimatedRate = (try? await track.load(.estimatedDataRate)) ?? 0
            if Task.isCancelled || self.audioPlayer?.currentItem !== item { return }

            var codecName: String? = nil
            var sampleRateHz: Int? = nil
            var bitDepth: Int? = nil
            var channelCount: Int? = nil
            var isDolbyAtmos = false

            if let desc = descriptions.first,
               let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(desc) {
                let asbd = asbdPtr.pointee
                if asbd.mSampleRate.isFinite, asbd.mSampleRate >= 8_000, asbd.mSampleRate <= 1_536_000 {
                    sampleRateHz = ReChordSafeMath.safeRoundedInt(asbd.mSampleRate, min: 8_000, max: 1_536_000, default: 48_000)
                }
                if asbd.mChannelsPerFrame > 0 {
                    channelCount = Int(asbd.mChannelsPerFrame)
                }
                if asbd.mBitsPerChannel > 0 {
                    bitDepth = Int(asbd.mBitsPerChannel)
                }
                switch asbd.mFormatID {
                case kAudioFormatFLAC: codecName = "FLAC"
                case kAudioFormatAppleLossless: codecName = "ALAC"
                case kAudioFormatLinearPCM: codecName = "PCM"
                case kAudioFormatEnhancedAC3:
                    codecName = "EAC3"
                    isDolbyAtmos = true
                case kAudioFormatAC3: codecName = "AC3"
                case kAudioFormatMPEGLayer3: codecName = "MP3"
                case kAudioFormatOpus: codecName = "OPUS"
                case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2, kAudioFormatMPEG4AAC_LD:
                    codecName = "AAC"
                default: break
                }
            }

            let isSpatialOrMultichannel = isDolbyAtmos || (channelCount ?? 2) > 2
            self.currentItemIsSpatialOrMultichannel = isSpatialOrMultichannel
            // Never attach an MTAudioProcessingTap / AVAudioMix to Dolby Atmos or multichannel items:
            // CoreMedia mixes tapped tracks down to stereo PCM, which would destroy native Atmos & Spatial Audio.
            if !self.currentSourceIsHLS && !isSpatialOrMultichannel && item.audioMix == nil {
                self.attachAudioTap(to: item, audioTrack: track)
            }

            let bitrateKbps: Int? = (estimatedRate.isFinite && estimatedRate > 0 && estimatedRate < 1_000_000_000)
                ? ReChordSafeMath.safeRoundedInt(Double(estimatedRate) / 1000.0, min: 1, max: 1_000_000, default: 128)
                : nil
            self.onMeasuredFormat?(MeasuredRemoteAudioFormat(
                codecName: codecName,
                sampleRateHz: sampleRateHz,
                bitDepth: bitDepth,
                bitrateKbps: bitrateKbps,
                channelCount: channelCount,
                isDolbyAtmos: isDolbyAtmos
            ))
        }
    }

    private func attachAudioTap(to item: AVPlayerItem, audioTrack: AVAssetTrack) {
        let context = RemoteAudioTapContext()
        context.enabled.store(isSpectrumEnabled, ordering: .relaxed)
        let spatialOn = isSpatialAudioEnabled && !isPurePathActive && !currentItemIsSpatialOrMultichannel
        context.spatialEnabled.store(spatialOn, ordering: .releasing)
        context.spatial.setEnabled(spatialOn)
        guard let tap = Self.createAudioTap(context: context) else { return }

        let inputParams = AVMutableAudioMixInputParameters(track: audioTrack)
        inputParams.audioTapProcessor = tap
        let audioMix = AVMutableAudioMix()
        audioMix.inputParameters = [inputParams]
        activeTapContext = context
        item.audioMix = audioMix
    }

    nonisolated private static func createAudioTap(context: RemoteAudioTapContext) -> MTAudioProcessingTap? {
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: Unmanaged.passUnretained(context).toOpaque(),
            init: { _, clientInfo, tapStorageOut in
                guard let clientInfo else { return }
                _ = Unmanaged<RemoteAudioTapContext>.fromOpaque(clientInfo).retain()
                tapStorageOut.pointee = clientInfo
            },
            finalize: { tap in
                let storage = MTAudioProcessingTapGetStorage(tap)
                Unmanaged<RemoteAudioTapContext>.fromOpaque(storage).release()
            },
            prepare: { tap, _, processingFormat in
                let storage = MTAudioProcessingTapGetStorage(tap)
                let ctx = Unmanaged<RemoteAudioTapContext>.fromOpaque(storage).takeUnretainedValue()
                let asbd = processingFormat.pointee
                ctx.sampleRate = asbd.mSampleRate > 0 ? asbd.mSampleRate : 48_000
                ctx.channelCount = max(1, Int32(asbd.mChannelsPerFrame))
                ctx.isNonInterleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
                ctx.isFloat32 = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0 && asbd.mBitsPerChannel == 32
                ctx.spatial.setSampleRate(ctx.sampleRate)
            },
            unprepare: nil,
            process: { tap, numberFrames, _, bufferListInOut, numberFramesOut, flagsOut in
                var timeRange = CMTimeRange.zero
                let status = MTAudioProcessingTapGetSourceAudio(
                    tap,
                    numberFrames,
                    bufferListInOut,
                    flagsOut,
                    &timeRange,
                    numberFramesOut
                )
                guard status == noErr else { return }
                let frames = Int(numberFramesOut.pointee)
                guard frames > 0 else { return }

                let storage = MTAudioProcessingTapGetStorage(tap)
                let ctx = Unmanaged<RemoteAudioTapContext>.fromOpaque(storage).takeUnretainedValue()
                if (flagsOut.pointee & kMTAudioProcessingTapFlag_StartOfStream) != 0 {
                    ctx.analyzer.clear()
                    ctx.spatial.resetState()
                }
                guard ctx.isFloat32 else { return }

                let runSpatial = ctx.channelCount == 2 && ctx.spatialEnabled.load(ordering: .acquiring)
                let runBass = ctx.enabled.load(ordering: .relaxed)
                guard runSpatial || runBass else { return }

                let abl = UnsafeMutableAudioBufferListPointer(bufferListInOut)
                if ctx.isNonInterleaved {
                    guard let leftBuf = abl.first,
                          Int(leftBuf.mDataByteSize) >= frames * MemoryLayout<Float>.size,
                          let leftData = leftBuf.mData?.assumingMemoryBound(to: Float.self) else {
                        return
                    }
                    let rightMutable: UnsafeMutablePointer<Float>?
                    if abl.count >= 2,
                       Int(abl[1].mDataByteSize) >= frames * MemoryLayout<Float>.size,
                       let rightRaw = abl[1].mData?.assumingMemoryBound(to: Float.self) {
                        rightMutable = rightRaw
                    } else {
                        rightMutable = nil
                    }
                    if runSpatial, let rightMutable {
                        ctx.spatial.processPlanar(left: leftData, right: rightMutable, frameCount: frames)
                    }
                    if runBass {
                        let startTime = timeRange.start
                        let sec = startTime.seconds
                        guard startTime.isNumeric, sec.isFinite, sec >= 0 else { return }
                        let firstFrameTimeUs = ReChordSafeMath.safeRoundedInt64(sec * 1_000_000.0, min: 0, max: Int64.max / 2, default: 0)
                        ctx.analyzer.observePlanar(
                            left: UnsafePointer(leftData),
                            right: rightMutable.map { UnsafePointer($0) },
                            frameCount: frames,
                            sampleRate: ctx.sampleRate,
                            firstFrameTimeUs: firstFrameTimeUs
                        )
                    }
                } else {
                    let requiredBytes = frames * Int(ctx.channelCount) * MemoryLayout<Float>.size
                    guard let buf = abl.first,
                          Int(buf.mDataByteSize) >= requiredBytes,
                          let data = buf.mData?.assumingMemoryBound(to: Float.self) else {
                        return
                    }
                    if runSpatial {
                        ctx.spatial.processInterleaved(data, frameCount: frames)
                    }
                    if runBass {
                        let startTime = timeRange.start
                        let sec = startTime.seconds
                        guard startTime.isNumeric, sec.isFinite, sec >= 0 else { return }
                        let firstFrameTimeUs = ReChordSafeMath.safeRoundedInt64(sec * 1_000_000.0, min: 0, max: Int64.max / 2, default: 0)
                        ctx.analyzer.observeInterleaved(
                            samples: UnsafePointer(data),
                            channelCount: ctx.channelCount,
                            frameCount: frames,
                            sampleRate: ctx.sampleRate,
                            firstFrameTimeUs: firstFrameTimeUs
                        )
                    }
                }
            }
        )
        var tapOut: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(
            kCFAllocatorDefault,
            &callbacks,
            kMTAudioProcessingTapCreationFlag_PostEffects,
            &tapOut
        )
        guard status == noErr else { return nil }
        return tapOut
    }

    private func notifyVideoState() {
        onVideoStateChanged?(hasVideoTrack, videoPlayer)
    }

    func stop() {
        loadGeneration &+= 1
        desiredPlayIntent = false
        formatInspectTask?.cancel()
        formatInspectTask = nil
        activeTapContext?.enabled.store(false, ordering: .relaxed)
        activeTapContext?.spatialEnabled.store(false, ordering: .releasing)
        activeTapContext?.spatial.setEnabled(false)
        activeTapContext?.analyzer.clear()
        activeTapContext = nil
        currentSourceIsHLS = false
        currentItemIsSpatialOrMultichannel = false
        statusObservation?.invalidate()
        statusObservation = nil
        timeControlStatusObservation?.invalidate()
        timeControlStatusObservation = nil
        videoStatusObservation?.invalidate()
        videoStatusObservation = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        if let failObserver {
            NotificationCenter.default.removeObserver(failObserver)
            self.failObserver = nil
        }
        let shared = videoSharesAudioPlayer
        audioPlayer?.pause()
        audioPlayer?.currentItem?.audioMix = nil
        audioPlayer?.replaceCurrentItem(with: nil)
        audioPlayer = nil
        pendingVideoURL = nil
        pendingVideoAssetOptions = [:]
        videoSharesAudioPlayer = false
        externalClockSeconds = 0
        externalClockPlaying = false
        if !shared {
            videoPlayer?.pause()
            videoPlayer?.replaceCurrentItem(with: nil)
        }
        videoPlayer = nil
        notifyVideoState()
    }

    /// Registers `AVPlayerItem.status` KVO strictly outside `@MainActor` isolation so AVFoundation
    /// media-queue notifications never trigger Swift 6 main-queue assertions.
    nonisolated internal static func observeItemStatus(
        _ item: AVPlayerItem,
        onStatus: @escaping @Sendable (AVPlayerItem.Status, String?) -> Void
    ) -> NSKeyValueObservation {
        item.observe(\.status, options: [.new]) { observedItem, _ in
            onStatus(observedItem.status, observedItem.error?.localizedDescription)
        }
    }

    /// Registers `AVPlayer.timeControlStatus` KVO strictly outside `@MainActor` isolation.
    nonisolated internal static func observeTimeControlStatus(
        _ player: AVPlayer,
        onStatus: @escaping @Sendable (AVPlayer.TimeControlStatus) -> Void
    ) -> NSKeyValueObservation {
        player.observe(\.timeControlStatus, options: [.new]) { observedPlayer, _ in
            onStatus(observedPlayer.timeControlStatus)
        }
    }

    /// Performs an `AVPlayer.seek` completion callback strictly outside `@MainActor` isolation so
    /// AVFoundation media-queue seek completions never trigger Swift 6 main-queue assertions.
    nonisolated internal static func seekPlayer(
        _ player: AVPlayer,
        to target: CMTime,
        onFinished: @escaping @Sendable (Bool) -> Void
    ) {
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { finished in
            onFinished(finished)
        }
    }
}
