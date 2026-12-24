// ReChordUI — Animated cover art (Canvas) video player & overlay for Default and Poster skins.
// Uses a strictly muted AVPlayer + AVPlayerLayer that never interrupts AVAudioEngine /
// AVAudioSession / AirPlay audio, loops cleanly on both HLS (.m3u8) and MP4 streams, fades in
// only after isReadyForDisplay, supports portrait/square/fallback URL retry, and pauses when
// backgrounded or paused.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import AVFoundation
import CoreMedia
import Foundation
import OSLog
import ReChordCore
import ReChordNetwork
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

private let canvasPlayerLogger = Logger(subsystem: "com.rechord.ios", category: "CanvasPlayer")

/// Drop-in SwiftUI overlay that resolves and loops animated cover art (`CanvasArtwork`) on top
/// of static cover art, fading in smoothly only once the first video frame is ready to display.
public struct CanvasArtworkOverlay: View {
    public let song: Song?
    public let isPlaying: Bool
    public let isActive: Bool
    public let enabled: Bool
    public let allowCellular: Bool
    public let preferPortrait: Bool
    public let reduceAnimation: Bool

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    @State private var artwork: CanvasArtwork?
    @State private var loadedSongKey: String = ""
    @State private var isVideoReady: Bool = false

    private var networkMonitor: NetworkPathMonitor { NetworkPathMonitor.shared }

    public init(
        song: Song?,
        isPlaying: Bool,
        isActive: Bool = true,
        enabled: Bool,
        allowCellular: Bool,
        preferPortrait: Bool = false,
        reduceAnimation: Bool = false
    ) {
        self.song = song
        self.isPlaying = isPlaying
        self.isActive = isActive
        self.enabled = enabled
        self.allowCellular = allowCellular
        self.preferPortrait = preferPortrait
        self.reduceAnimation = reduceAnimation
    }

    private var effectiveReduceMotion: Bool {
        reduceAnimation || systemReduceMotion
    }

    private var effectiveEnabled: Bool {
        enabled && isActive && !effectiveReduceMotion
    }

    private var songIdentityKey: String {
        guard let song else { return "" }
        return "\(song.videoId)|\(song.title)|\(song.artist)|\(song.albumName ?? "")"
    }

    private struct FetchKey: Equatable {
        let songKey: String
        let effectiveEnabled: Bool
        let allowCellular: Bool
        let isCellularOrExpensive: Bool
        let isOffline: Bool
    }

    private var fetchKey: FetchKey {
        FetchKey(
            songKey: songIdentityKey,
            effectiveEnabled: effectiveEnabled,
            allowCellular: allowCellular,
            isCellularOrExpensive: networkMonitor.isOnCellularOrExpensive,
            isOffline: networkMonitor.activeKind == .offline
        )
    }

    public var body: some View {
        // Use a materialized ZStack + Color.clear (never an empty Group) so `.task(id: fetchKey)`
        // always runs even when `artwork` starts as `nil`, and so the layer fills the artwork frame.
        ZStack {
            Color.clear
            if effectiveEnabled, let artwork {
                CanvasArtworkPlayerView(
                    artwork: artwork,
                    preferPortrait: preferPortrait,
                    shouldPlay: isPlaying && isActive && scenePhase == .active,
                    onReadyChanged: { ready in
                        if isVideoReady != ready {
                            isVideoReady = ready
                        }
                    }
                )
                .opacity(isVideoReady ? 1 : 0)
                .animation(effectiveReduceMotion ? nil : .easeInOut(duration: 0.35), value: isVideoReady)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: fetchKey) {
            guard effectiveEnabled, let song else {
                artwork = nil
                loadedSongKey = ""
                isVideoReady = false
                return
            }

            let targetKey = songIdentityKey
            if loadedSongKey != targetKey {
                artwork = nil
                isVideoReady = false
            }

            let cached = await CanvasRepository.shared.cachedArtwork(for: song)
            if Task.isCancelled { return }
            if cached.hit {
                loadedSongKey = targetKey
                artwork = cached.artwork
                if cached.artwork == nil {
                    isVideoReady = false
                }
                return
            }

            let resolved = await CanvasRepository.shared.fetch(
                for: song,
                allowCellular: allowCellular,
                isCellularOrExpensive: networkMonitor.isOnCellularOrExpensive,
                isOffline: networkMonitor.activeKind == .offline
            )
            if Task.isCancelled { return }
            loadedSongKey = targetKey
            artwork = resolved
            if resolved == nil {
                isVideoReady = false
            }
        }
    }
}

#if canImport(UIKit)
/// Strictly muted looping `AVPlayerLayer` host for animated cover art.
public struct CanvasArtworkPlayerView: UIViewRepresentable {
    public let artwork: CanvasArtwork
    public let preferPortrait: Bool
    public let shouldPlay: Bool
    public let onReadyChanged: (Bool) -> Void

    public init(
        artwork: CanvasArtwork,
        preferPortrait: Bool = false,
        shouldPlay: Bool,
        onReadyChanged: @escaping (Bool) -> Void
    ) {
        self.artwork = artwork
        self.preferPortrait = preferPortrait
        self.shouldPlay = shouldPlay
        self.onReadyChanged = onReadyChanged
    }

    public func makeUIView(context: Context) -> CanvasPlayerLayerView {
        let view = CanvasPlayerLayerView()
        view.onReadyChanged = onReadyChanged
        view.configure(artwork: artwork, preferPortrait: preferPortrait, shouldPlay: shouldPlay)
        return view
    }

    public func updateUIView(_ uiView: CanvasPlayerLayerView, context: Context) {
        uiView.onReadyChanged = onReadyChanged
        uiView.configure(artwork: artwork, preferPortrait: preferPortrait, shouldPlay: shouldPlay)
    }

    public static func dismantleUIView(_ uiView: CanvasPlayerLayerView, coordinator: ()) {
        uiView.teardown()
    }
}

/// UIView backed directly by an `AVPlayerLayer` with a single muted `AVPlayer`.
/// Uses `.AVPlayerItemDidPlayToEndTime` seek-to-zero looping so both Apple Music HLS (`.m3u8`)
/// and progressive MP4 streams loop reliably with a single decoder pipeline.
@MainActor
public final class CanvasPlayerLayerView: UIView {
    public override class var layerClass: AnyClass {
        AVPlayerLayer.self
    }

    private var playerLayer: AVPlayerLayer {
        // Guaranteed by `layerClass` override above.
        layer as? AVPlayerLayer ?? AVPlayerLayer()
    }

    var onReadyChanged: ((Bool) -> Void)?

    private let player: AVPlayer
    private var currentArtwork: CanvasArtwork?
    private var currentPreferPortrait: Bool = false
    private var activeURL: URL?
    private var attemptedURLs: Set<URL> = []
    private var shouldPlay: Bool = false
    private var hasPermanentlyFailed: Bool = false
    private var lastReportedReady: Bool = false

    private var readyObservation: NSKeyValueObservation?
    private var itemStatusObservation: NSKeyValueObservation?
    private nonisolated(unsafe) var didPlayToEndToken: NSObjectProtocol?
    private nonisolated(unsafe) var failedToEndToken: NSObjectProtocol?

    public override init(frame: CGRect) {
        let player = AVPlayer()
        // Strictly muted and non-interfering with AVAudioEngine / AVAudioSession / AirPlay audio.
        player.isMuted = true
        player.volume = 0
        player.actionAtItemEnd = .none
        player.preventsDisplaySleepDuringVideoPlayback = false
        player.allowsExternalPlayback = false
        player.audiovisualBackgroundPlaybackPolicy = .pauses
        player.automaticallyWaitsToMinimizeStalling = true
        self.player = player

        super.init(frame: frame)

        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
        clipsToBounds = true

        playerLayer.player = player
        playerLayer.videoGravity = .resizeAspectFill
        playerLayer.backgroundColor = UIColor.clear.cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        if let token = didPlayToEndToken {
            NotificationCenter.default.removeObserver(token)
        }
        if let token = failedToEndToken {
            NotificationCenter.default.removeObserver(token)
        }
    }

    public func configure(artwork: CanvasArtwork, preferPortrait: Bool, shouldPlay: Bool) {
        self.shouldPlay = shouldPlay

        let targetURL = artwork.preferredURL(preferPortrait: preferPortrait)
        let artworkChanged = currentArtwork != artwork || currentPreferPortrait != preferPortrait
        if artworkChanged {
            currentArtwork = artwork
            currentPreferPortrait = preferPortrait
            attemptedURLs.removeAll(keepingCapacity: true)
            hasPermanentlyFailed = false
            loadURL(targetURL)
        }

        applyPlaybackState()
    }

    public func teardown() {
        clearPlaybackObservers()
        player.pause()
        player.replaceCurrentItem(with: nil)
        activeURL = nil
        currentArtwork = nil
        attemptedURLs.removeAll(keepingCapacity: false)
        hasPermanentlyFailed = false
        reportReady(false)
    }

    private func loadURL(_ url: URL) {
        clearPlaybackObservers()
        player.pause()
        player.replaceCurrentItem(with: nil)
        reportReady(false)

        activeURL = url
        attemptedURLs.insert(url)

        let asset = AVURLAsset(url: url)
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 4.0
        item.canUseNetworkResourcesForLiveStreamingWhilePaused = false
        item.isAudioSpatializationAllowed = false

        player.replaceCurrentItem(with: item)

        // Observe first-frame readiness on the player layer to fade in with zero black flash.
        readyObservation = playerLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
            let ready = layer.isReadyForDisplay
            Task { @MainActor [weak self] in
                guard let self, !self.hasPermanentlyFailed, self.activeURL == url else { return }
                if ready {
                    canvasPlayerLogger.debug("Canvas frame ready: \(url.lastPathComponent, privacy: .public)")
                }
                self.reportReady(ready)
            }
        }

        itemStatusObservation = item.observe(\.status, options: [.new]) { [weak self] observedItem, _ in
            let failed = observedItem.status == .failed
            let errorMessage = observedItem.error?.localizedDescription
            Task { @MainActor [weak self] in
                guard let self, failed, self.activeURL == url else { return }
                canvasPlayerLogger.debug("Canvas item failed (\(url.lastPathComponent, privacy: .public)): \(errorMessage ?? "unknown", privacy: .public)")
                self.handleFailure(for: url)
            }
        }

        didPlayToEndToken = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.hasPermanentlyFailed, self.activeURL == url else { return }
                self.player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        guard let self, !self.hasPermanentlyFailed, self.activeURL == url else { return }
                        self.applyPlaybackState()
                    }
                }
            }
        }

        failedToEndToken = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.activeURL == url else { return }
                self.handleFailure(for: url)
            }
        }

        applyPlaybackState()
    }

    private func handleFailure(for failedURL: URL) {
        guard activeURL == failedURL else { return }
        if let artwork = currentArtwork,
           let fallback = artwork.nextFallbackURL(after: failedURL),
           !attemptedURLs.contains(fallback) {
            loadURL(fallback)
            return
        }

        hasPermanentlyFailed = true
        clearPlaybackObservers()
        player.pause()
        player.replaceCurrentItem(with: nil)
        reportReady(false)
    }

    private func applyPlaybackState() {
        guard !hasPermanentlyFailed, activeURL != nil else {
            player.pause()
            return
        }
        player.isMuted = true
        player.volume = 0
        if shouldPlay {
            player.play()
        } else {
            player.pause()
        }
    }

    private func clearPlaybackObservers() {
        readyObservation?.invalidate()
        readyObservation = nil
        itemStatusObservation?.invalidate()
        itemStatusObservation = nil
        if let token = didPlayToEndToken {
            NotificationCenter.default.removeObserver(token)
            didPlayToEndToken = nil
        }
        if let token = failedToEndToken {
            NotificationCenter.default.removeObserver(token)
            failedToEndToken = nil
        }
    }

    private func reportReady(_ ready: Bool) {
        if lastReportedReady != ready {
            lastReportedReady = ready
            onReadyChanged?(ready)
        }
    }
}
#else
/// Non-UIKit fallback (macOS SwiftPM test host).
public struct CanvasArtworkPlayerView: View {
    public let artwork: CanvasArtwork
    public let preferPortrait: Bool
    public let shouldPlay: Bool
    public let onReadyChanged: (Bool) -> Void

    public init(
        artwork: CanvasArtwork,
        preferPortrait: Bool = false,
        shouldPlay: Bool,
        onReadyChanged: @escaping (Bool) -> Void
    ) {
        self.artwork = artwork
        self.preferPortrait = preferPortrait
        self.shouldPlay = shouldPlay
        self.onReadyChanged = onReadyChanged
    }

    public var body: some View {
        EmptyView()
    }
}
#endif
