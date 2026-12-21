// ReChordAudio — Remote HTTPS stream source contract & AVPlayer streaming bridge for online tracks.
// Keeps local/downloaded tracks on our zero-lock AVAudioEngine bit-perfect path while enabling
// instant playback of YouTube Music, JioSaavn, and Open Add-on streams with custom HTTP headers
// and frame-locked Music Video rendering.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import AVFoundation
import Foundation
import ReChordCore

/// Playable remote stream descriptor handed to `ReChordPlayerEngine` by `ReChordNetwork`.
public struct RemoteAudioSource: Sendable, Equatable {
    public let url: URL
    public let headers: [String: String]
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
        codecName: String = "AAC",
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
        self.codecName = codecName
        self.bitrateKbps = bitrateKbps
        self.sampleRateHz = sampleRateHz
        self.bitDepth = bitDepth
        self.sourceKind = sourceKind
        self.sourceName = sourceName
        self.videoURL = videoURL
        self.videoHeaders = videoHeaders
    }
}

/// Manages `AVPlayer` playback for remote HTTP/HTTPS streams with custom `User-Agent`/`Origin`/`Referer`
/// headers and frame-locked Music Video rendering (either directly from an HLS audio+video master stream
/// or via a lazily-attached muted secondary video `AVPlayer`).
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

    var hasVideoTrack: Bool { pendingVideoURL != nil }
    var onTrackEnded: (() -> Void)?
    var onPlaybackError: ((String) -> Void)?
    var onVideoStateChanged: ((_ hasVideo: Bool, _ activePlayer: AVPlayer?) -> Void)?

    func load(source: RemoteAudioSource, autoPlay: Bool, startAtSeconds: Double? = nil) {
        stop()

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

        statusObservation = item.observe(\.status, options: [.new]) { [weak self] observedItem, _ in
            guard observedItem.status == .failed else { return }
            let message = observedItem.error?.localizedDescription ?? "Unable to open audio stream."
            Task { @MainActor [weak self] in
                self?.onPlaybackError?(message)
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
            player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { _ in
                if autoPlay {
                    Task { @MainActor in
                        player.play()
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
            let audioPlaying = (audioPlayer?.timeControlStatus == .playing)
                || (audioPlayer?.timeControlStatus == .waitingToPlayAtSpecifiedRate)
                || ((audioPlayer?.rate ?? 0) > 0)
            attachVideoPlayerIfNeeded(autoPlay: audioPlaying)
        } else {
            detachVideoPlayer()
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
        guard isVideoVisible, !videoSharesAudioPlayer, let videoPlayer, let audioPlayer else { return }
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
            videoStatusObservation = vItem.observe(\.status, options: [.new]) { [weak self] item, _ in
                guard item.status == .readyToPlay else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.isVideoVisible else { return }
                    let playing = (self.audioPlayer?.timeControlStatus == .playing)
                        || ((self.audioPlayer?.rate ?? 0) > 0)
                    self.syncVideoToAudio(playing: playing)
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

    private func notifyVideoState() {
        onVideoStateChanged?(hasVideoTrack, videoPlayer)
    }

    func stop() {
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
        if !shared {
            videoPlayer?.pause()
            videoPlayer?.replaceCurrentItem(with: nil)
        }
        videoPlayer = nil
        notifyVideoState()
    }
}
