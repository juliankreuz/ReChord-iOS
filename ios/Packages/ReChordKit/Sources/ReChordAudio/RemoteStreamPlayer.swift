// ReChordAudio — Remote HTTPS stream source contract & AVPlayer streaming bridge for online tracks.
// Keeps local/downloaded/WebM-Opus/Lossless tracks on our zero-lock AVAudioEngine path while enabling
// instant playback of YouTube Music, JioSaavn, and Open Add-on streams with custom HTTP headers
// and frame-locked Music Video rendering (both on AVPlayer audio and synced to CoreAudio AVAudioEngine).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import AVFoundation
import Foundation
import ReChordCore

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
        videoHeaders: [String: String]? = nil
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
    private(set) var audioPlayer: AVPlayer?
    private(set) var videoPlayer: AVPlayer?
    private var endObserver: NSObjectProtocol?
    private var failObserver: NSObjectProtocol?
    private var statusObservation: NSKeyValueObservation?
    private var videoStatusObservation: NSKeyValueObservation?
    private var pendingVideoURL: URL?
    private var pendingVideoAssetOptions: [String: Any] = [:]
    private var videoSharesAudioPlayer: Bool = false
    private var isVideoVisible: Bool = false
    private var externalClockSeconds: Double = 0
    private var externalClockPlaying: Bool = false

    var hasVideoTrack: Bool { pendingVideoURL != nil }
    var onTrackEnded: (() -> Void)?
    var onPlaybackError: ((String) -> Void)?
    var onVideoStateChanged: ((_ hasVideo: Bool, _ activePlayer: AVPlayer?) -> Void)?
    var onMeasuredFormat: ((MeasuredRemoteAudioFormat) -> Void)?
    private var formatInspectTask: Task<Void, Never>?
    private var loadGeneration: UInt64 = 0

    func load(source: RemoteAudioSource, autoPlay: Bool, startAtSeconds: Double? = nil) {
        stop()
        loadGeneration &+= 1
        let generation = loadGeneration

        var assetOptions: [String: Any] = [:]
        if !source.headers.isEmpty {
            assetOptions["AVURLAssetHTTPHeaderFieldsKey"] = source.headers
        }
        let asset = AVURLAsset(url: source.url, options: assetOptions)
        let item = AVPlayerItem(asset: asset)
        let player = AVPlayer(playerItem: item)
        player.automaticallyWaitsToMinimizeStalling = true

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.onTrackEnded?()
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
                self?.onPlaybackError?(message)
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

        pendingVideoURL = source.videoURL
        videoSharesAudioPlayer = (source.videoURL != nil && source.videoURL == source.url)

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
                guard finished, autoPlay, let owner = self else { return }
                Task { @MainActor in
                    guard owner.loadGeneration == generation else { return }
                    owner.audioPlayer?.play()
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

    func play() {
        audioPlayer?.volume = 1.0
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

    func pause() {
        audioPlayer?.pause()
        if !videoSharesAudioPlayer {
            videoPlayer?.pause()
        }
    }

    func seek(to seconds: Double) {
        let target = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
        audioPlayer?.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        if !videoSharesAudioPlayer {
            videoPlayer?.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        }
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
                if asbd.mSampleRate > 0 {
                    sampleRateHz = Int(asbd.mSampleRate.rounded())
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

            let bitrateKbps: Int? = estimatedRate > 0 ? Int((estimatedRate / 1000.0).rounded()) : nil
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

    private func notifyVideoState() {
        onVideoStateChanged?(hasVideoTrack, videoPlayer)
    }

    func stop() {
        loadGeneration &+= 1
        formatInspectTask?.cancel()
        formatInspectTask = nil
        statusObservation?.invalidate()
        statusObservation = nil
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
