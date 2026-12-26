// ReChordUI — Animated cover art (Canvas) video player & overlay for Default and Poster skins.
// Uses a strictly muted AVPlayer + AVPlayerLayer that never interrupts AVAudioEngine /
// AVAudioSession / AirPlay audio, loops cleanly on both HLS (.m3u8) and locally-cached MP4 streams,
// fades in only after isReadyForDisplay, supports portrait/square/fallback URL retry, waits
// ALBUM_SETTLE_MS (700 ms) for late album metadata backfill, preserves matching clips across
// version switches, and pauses cleanly during transitions or when backgrounded/paused.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import AVFoundation
import CoreMedia
import Foundation
import OSLog
import ReChordCore
import ReChordNetwork
import ReChordDesignSystem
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
    public let isPausedForTransition: Bool
    public let enabled: Bool
    public let allowCellular: Bool
    public let preferPortrait: Bool
    public let reduceAnimation: Bool
    public let onReadyChanged: ((Bool) -> Void)?

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    @State private var artwork: CanvasArtwork?
    @State private var loadedVideoId: String = ""
    @State private var isVideoReady: Bool = false

    /// Android `ALBUM_SETTLE_MS` (700 ms): gives async album metadata backfill a beat to land
    /// before launching a blind network search when `song.albumName` starts nil.
    private static let albumSettleNanoseconds: UInt64 = 700_000_000

    private var networkMonitor: NetworkPathMonitor { NetworkPathMonitor.shared }

    public init(
        song: Song?,
        isPlaying: Bool,
        isActive: Bool = true,
        isPausedForTransition: Bool = false,
        enabled: Bool,
        allowCellular: Bool,
        preferPortrait: Bool = false,
        reduceAnimation: Bool = false,
        onReadyChanged: ((Bool) -> Void)? = nil
    ) {
        self.song = song
        self.isPlaying = isPlaying
        self.isActive = isActive
        self.isPausedForTransition = isPausedForTransition
        self.enabled = enabled
        self.allowCellular = allowCellular
        self.preferPortrait = preferPortrait
        self.reduceAnimation = reduceAnimation
        self.onReadyChanged = onReadyChanged
    }

    private var effectiveReduceMotion: Bool {
        reduceAnimation || systemReduceMotion
    }

    private var effectiveEnabled: Bool {
        enabled && isActive && !effectiveReduceMotion
    }

    private var isBlockedByNetwork: Bool {
        networkMonitor.activeKind == .offline
            || (networkMonitor.isOnCellularOrExpensive && !allowCellular)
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

    private func artworkBelongsToCurrentSong(_ candidate: CanvasArtwork, song: Song) -> Bool {
        if !loadedVideoId.isEmpty && loadedVideoId == song.videoId {
            return true
        }
        return candidate.matches(wantTitle: song.title, wantArtist: song.artist, wantAlbum: song.albumName)
    }

    public var body: some View {
        // Use a materialized ZStack + Color.clear (never an empty Group) so `.task(id: fetchKey)`
        // always runs even when `artwork` starts as `nil`, and so the layer fills the artwork frame.
        ZStack {
            Color.clear
            if effectiveEnabled,
               !isBlockedByNetwork,
               let song,
               let artwork,
               artworkBelongsToCurrentSong(artwork, song: song) {
                CanvasArtworkPlayerView(
                    artwork: artwork,
                    preferPortrait: preferPortrait,
                    shouldPlay: isPlaying && isActive && !isPausedForTransition && scenePhase == .active,
                    allowCellular: allowCellular,
                    isCellularOrExpensive: networkMonitor.isOnCellularOrExpensive,
                    isOffline: networkMonitor.activeKind == .offline,
                    onReadyChanged: { ready in
                        if isVideoReady != ready {
                            isVideoReady = ready
                            onReadyChanged?(ready)
                        }
                    }
                )
                // Keep a tiny non-zero pre-ready opacity (0.01) so CoreAnimation never culls the
                // AVPlayerLayer before `isReadyForDisplay` transitions to true; the layer draws
                // clear pixels until the first video frame arrives, then fades smoothly to 1.0.
                .opacity(isVideoReady ? 1.0 : 0.01)
                .animation(effectiveReduceMotion ? nil : .easeInOut(duration: 0.35), value: isVideoReady)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: fetchKey) {
            guard effectiveEnabled, !isBlockedByNetwork, let song else {
                artwork = nil
                loadedVideoId = ""
                if isVideoReady {
                    isVideoReady = false
                    onReadyChanged?(false)
                }
                return
            }

            let targetVideoId = song.videoId
            let cached = await CanvasRepository.shared.cachedArtwork(for: song)
            if Task.isCancelled { return }
            if cached.hit {
                if let cachedArt = cached.artwork, cachedArt == artwork {
                    // Same clip already mounted (e.g. album metadata backfill or version switch); preserve readiness.
                    loadedVideoId = targetVideoId
                    return
                }
                isVideoReady = false
                loadedVideoId = targetVideoId
                artwork = cached.artwork
                return
            }

            // Preserve an already-playing clip across track version switches / album backfill
            // if it still matches the active song (Android `rememberCanvasArtwork` parity).
            let preserved: CanvasArtwork?
            if let existing = artwork,
               existing.matches(wantTitle: song.title, wantArtist: song.artist, wantAlbum: song.albumName) {
                preserved = existing
            } else {
                preserved = nil
                loadedVideoId = ""
                artwork = nil
                isVideoReady = false
            }

            let hasAlbum = !(song.albumName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            if preserved == nil && !hasAlbum {
                try? await Task.sleep(nanoseconds: Self.albumSettleNanoseconds)
                if Task.isCancelled { return }
            }

            let resolved = await CanvasRepository.shared.fetch(
                for: song,
                allowCellular: allowCellular,
                isCellularOrExpensive: networkMonitor.isOnCellularOrExpensive,
                isOffline: networkMonitor.activeKind == .offline
            )
            if Task.isCancelled { return }

            let finalArtwork = resolved ?? preserved
            if finalArtwork != artwork {
                isVideoReady = false
            }
            loadedVideoId = targetVideoId
            artwork = finalArtwork
        }
    }
}

#if canImport(UIKit)
/// Strictly muted looping `AVPlayerLayer` host for animated cover art.
public struct CanvasArtworkPlayerView: UIViewRepresentable {
    public let artwork: CanvasArtwork
    public let preferPortrait: Bool
    public let shouldPlay: Bool
    public let allowCellular: Bool
    public let isCellularOrExpensive: Bool
    public let isOffline: Bool
    public let onReadyChanged: (Bool) -> Void

    public init(
        artwork: CanvasArtwork,
        preferPortrait: Bool = false,
        shouldPlay: Bool,
        allowCellular: Bool = true,
        isCellularOrExpensive: Bool = false,
        isOffline: Bool = false,
        onReadyChanged: @escaping (Bool) -> Void
    ) {
        self.artwork = artwork
        self.preferPortrait = preferPortrait
        self.shouldPlay = shouldPlay
        self.allowCellular = allowCellular
        self.isCellularOrExpensive = isCellularOrExpensive
        self.isOffline = isOffline
        self.onReadyChanged = onReadyChanged
    }

    public func makeUIView(context: Context) -> CanvasPlayerLayerView {
        let view = CanvasPlayerLayerView()
        view.onReadyChanged = onReadyChanged
        view.configure(
            artwork: artwork,
            preferPortrait: preferPortrait,
            shouldPlay: shouldPlay,
            allowCellular: allowCellular,
            isCellularOrExpensive: isCellularOrExpensive,
            isOffline: isOffline
        )
        return view
    }

    public func updateUIView(_ uiView: CanvasPlayerLayerView, context: Context) {
        uiView.onReadyChanged = onReadyChanged
        uiView.configure(
            artwork: artwork,
            preferPortrait: preferPortrait,
            shouldPlay: shouldPlay,
            allowCellular: allowCellular,
            isCellularOrExpensive: isCellularOrExpensive,
            isOffline: isOffline
        )
    }

    public static func dismantleUIView(_ uiView: CanvasPlayerLayerView, coordinator: ()) {
        uiView.teardown()
    }
}

/// UIView backed directly by an `AVPlayerLayer` with a single muted `AVPlayer`.
/// Uses `.AVPlayerItemDidPlayToEndTime` seek-to-zero looping so both Apple Music HLS (`.m3u8`)
/// and locally-cached progressive MP4 streams loop reliably with a single decoder pipeline.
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
    private var allowCellular: Bool = true
    private var isCellularOrExpensive: Bool = false
    private var isOffline: Bool = false
    private var wasNetworkBlocked: Bool = false
    private var preferredTargetURL: URL?
    private var activeURL: URL?
    private var attemptedURLs: Set<URL> = []
    private var shouldPlay: Bool = false
    private var hasPermanentlyFailed: Bool = false
    private var lastReportedReady: Bool = false
    private var loadGeneration: UInt64 = 0
    private var readyDispatchTask: Task<Void, Never>?
    private var mediaPrepTask: Task<Void, Never>?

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

    public func configure(
        artwork: CanvasArtwork,
        preferPortrait: Bool,
        shouldPlay: Bool,
        allowCellular: Bool = true,
        isCellularOrExpensive: Bool = false,
        isOffline: Bool = false
    ) {
        self.shouldPlay = shouldPlay
        self.allowCellular = allowCellular
        self.isCellularOrExpensive = isCellularOrExpensive
        self.isOffline = isOffline

        let isNetworkBlocked = isOffline || (isCellularOrExpensive && !allowCellular)
        let unblockedNow = wasNetworkBlocked && !isNetworkBlocked
        wasNetworkBlocked = isNetworkBlocked

        let targetURL = artwork.preferredURL(preferPortrait: preferPortrait)
        let needsReload = currentArtwork != artwork
            || preferredTargetURL != targetURL
            || (hasPermanentlyFailed && unblockedNow)
        currentArtwork = artwork
        currentPreferPortrait = preferPortrait
        if needsReload {
            preferredTargetURL = targetURL
            attemptedURLs.removeAll(keepingCapacity: true)
            hasPermanentlyFailed = false
            loadURL(targetURL)
        } else if isNetworkBlocked, let activeURL, CanvasRepository.isHLSStreamURL(activeURL) {
            loadGeneration &+= 1
            mediaPrepTask?.cancel()
            mediaPrepTask = nil
            clearPlaybackObservers()
            player.pause()
            player.replaceCurrentItem(with: nil)
            playerLayer.player = nil
            playerLayer.player = player
            reportReady(false)
            handleFailure(for: activeURL)
        }

        applyPlaybackState()
    }

    public func teardown() {
        loadGeneration &+= 1
        mediaPrepTask?.cancel()
        mediaPrepTask = nil
        readyDispatchTask?.cancel()
        readyDispatchTask = nil
        onReadyChanged = nil
        clearPlaybackObservers()
        player.pause()
        player.replaceCurrentItem(with: nil)
        playerLayer.player = nil
        activeURL = nil
        preferredTargetURL = nil
        currentArtwork = nil
        attemptedURLs.removeAll(keepingCapacity: false)
        hasPermanentlyFailed = false
        wasNetworkBlocked = false
        lastReportedReady = false
    }

    /// Registers `AVPlayerLayer.isReadyForDisplay` KVO outside `@MainActor` isolation so
    /// CoreAnimation/AVFoundation background notifications never trip Swift 6 executor assertions.
    nonisolated private static func observeReadyForDisplay(
        on layer: AVPlayerLayer,
        onChange: @escaping @Sendable (Bool) -> Void
    ) -> NSKeyValueObservation {
        layer.observe(\.isReadyForDisplay, options: [.initial, .new]) { observed, _ in
            onChange(observed.isReadyForDisplay)
        }
    }

    /// Registers `AVPlayerItem.status` KVO outside `@MainActor` isolation so AVFoundation
    /// background notifications never trip Swift 6 executor assertions.
    nonisolated private static func observeItemStatus(
        on item: AVPlayerItem,
        onChange: @escaping @Sendable (AVPlayerItem.Status, String?) -> Void
    ) -> NSKeyValueObservation {
        item.observe(\.status, options: [.initial, .new]) { observed, _ in
            onChange(observed.status, observed.error?.localizedDescription)
        }
    }

    private func evaluateReadiness(for item: AVPlayerItem, generation: UInt64, url: URL) {
        guard loadGeneration == generation,
              !hasPermanentlyFailed,
              activeURL == url,
              player.currentItem === item else {
            return
        }
        let ready = item.status == .readyToPlay && playerLayer.isReadyForDisplay
        if ready {
            canvasPlayerLogger.debug("Canvas frame ready: \(url.lastPathComponent, privacy: .public)")
        }
        reportReady(ready)
    }

    private func loadURL(_ url: URL) {
        loadGeneration &+= 1
        let generation = loadGeneration
        mediaPrepTask?.cancel()
        mediaPrepTask = nil
        clearPlaybackObservers()
        player.pause()
        player.replaceCurrentItem(with: nil)
        // Detach and reattach the player so AVPlayerLayer discards any previous track's retained frame
        // and resets `isReadyForDisplay` cleanly before loading the incoming clip.
        playerLayer.player = nil
        playerLayer.player = player
        reportReady(false)

        activeURL = url
        attemptedURLs.insert(url)

        if CanvasRepository.isHLSStreamURL(url) {
            if isOffline || (isCellularOrExpensive && !allowCellular) {
                handleFailure(for: url)
            } else {
                attachPlaybackItem(sourceURL: url, playbackURL: url, generation: generation)
            }
        } else {
            let allowCell = allowCellular
            let onCellular = isCellularOrExpensive
            let offline = isOffline
            // Cache progressive MP4 clips locally before handing them to AVPlayer so hosts without
            // HTTP 206 byte-range support (e.g., Community Workers) decode cleanly and never re-download per loop.
            mediaPrepTask = Task { @MainActor [weak self] in
                let cached = await CanvasRepository.shared.cachedLocalMediaURL(
                    for: url,
                    allowCellular: allowCell,
                    isCellularOrExpensive: onCellular,
                    isOffline: offline
                )
                guard let self,
                      !Task.isCancelled,
                      self.loadGeneration == generation,
                      self.activeURL == url,
                      !self.hasPermanentlyFailed else {
                    return
                }
                switch cached {
                case .cached(let localURL):
                    self.attachPlaybackItem(sourceURL: url, playbackURL: localURL, generation: generation)
                case .failed:
                    self.handleFailure(for: url)
                }
            }
        }
    }

    private func attachPlaybackItem(sourceURL url: URL, playbackURL: URL, generation: UInt64) {
        guard loadGeneration == generation, activeURL == url, !hasPermanentlyFailed else { return }

        let asset = AVURLAsset(url: playbackURL)
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 4.0
        item.canUseNetworkResourcesForLiveStreamingWhilePaused = false
        item.allowedAudioSpatializationFormats = []

        player.replaceCurrentItem(with: item)

        // Observe first-frame readiness + item status off-MainActor to avoid Swift 6 KVO crashes.
        readyObservation = Self.observeReadyForDisplay(on: playerLayer) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.evaluateReadiness(for: item, generation: generation, url: url)
            }
        }

        itemStatusObservation = Self.observeItemStatus(on: item) { [weak self] status, errorMessage in
            Task { @MainActor [weak self] in
                guard let self, self.loadGeneration == generation, self.activeURL == url else { return }
                switch status {
                case .failed:
                    canvasPlayerLogger.debug("Canvas item failed (\(url.lastPathComponent, privacy: .public)): \(errorMessage ?? "unknown", privacy: .public)")
                    self.handleFailure(for: url)
                case .readyToPlay:
                    self.evaluateReadiness(for: item, generation: generation, url: url)
                default:
                    break
                }
            }
        }

        didPlayToEndToken = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.loadGeneration == generation, !self.hasPermanentlyFailed, self.activeURL == url else { return }
                self.player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        guard let self, self.loadGeneration == generation, !self.hasPermanentlyFailed, self.activeURL == url else { return }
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
                guard let self, self.loadGeneration == generation, self.activeURL == url else { return }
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
        guard lastReportedReady != ready else { return }
        lastReportedReady = ready
        readyDispatchTask?.cancel()
        readyDispatchTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            self.onReadyChanged?(ready)
        }
    }
}
#else
/// Non-UIKit fallback (macOS SwiftPM test host).
public struct CanvasArtworkPlayerView: View {
    public let artwork: CanvasArtwork
    public let preferPortrait: Bool
    public let shouldPlay: Bool
    public let allowCellular: Bool
    public let isCellularOrExpensive: Bool
    public let isOffline: Bool
    public let onReadyChanged: (Bool) -> Void

    public init(
        artwork: CanvasArtwork,
        preferPortrait: Bool = false,
        shouldPlay: Bool,
        allowCellular: Bool = true,
        isCellularOrExpensive: Bool = false,
        isOffline: Bool = false,
        onReadyChanged: @escaping (Bool) -> Void
    ) {
        self.artwork = artwork
        self.preferPortrait = preferPortrait
        self.shouldPlay = shouldPlay
        self.allowCellular = allowCellular
        self.isCellularOrExpensive = isCellularOrExpensive
        self.isOffline = isOffline
        self.onReadyChanged = onReadyChanged
    }

    public var body: some View {
        EmptyView()
    }
}
#endif
