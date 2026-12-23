// ReChord for iOS — Universal iPhone & iPad App Entry Point (iOS 26+ Liquid Glass).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE in repository root).

import MetricKit
import OSLog
import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordNetwork
import ReChordUI
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Collects on-device animation hitch, hang, and crash diagnostics via Apple MetricKit (zero external tracking).
private final class ReChordMetricsSubscriber: NSObject, MXMetricManagerSubscriber, @unchecked Sendable {
    private let logger = Logger(subsystem: "com.rechord.ios", category: "MetricKit")

    override init() {
        super.init()
        MXMetricManager.shared.add(self)
    }

    deinit {
        MXMetricManager.shared.remove(self)
    }

    func didReceive(_ payloads: [MXMetricPayload]) {
        for payload in payloads {
            if let animation = payload.animationMetrics {
                logger.info("MetricKit scroll hitch time ratio: \(animation.scrollHitchTimeRatio.value, privacy: .public)")
            }
        }
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads {
            if let crashes = payload.crashDiagnostics, !crashes.isEmpty {
                logger.error("MetricKit received \(crashes.count, privacy: .public) crash diagnostic(s)")
            }
            if let hangs = payload.hangDiagnostics, !hangs.isEmpty {
                logger.error("MetricKit received \(hangs.count, privacy: .public) hang diagnostic(s)")
            }
        }
    }
}

#if os(iOS)
/// Lets the Now Playing "Rotate player" pill temporarily pin the screen to landscape or portrait.
@MainActor
final class ReChordAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        PlayerOrientationController.shared.supportedOrientations
    }
}
#endif

@main
struct ReChordApp: App {
    #if os(iOS)
    @UIApplicationDelegateAdaptor(ReChordAppDelegate.self) private var appDelegate
    #endif
    @Environment(\.scenePhase) private var scenePhase
    @State private var settings: AppSettings
    @State private var player: ReChordPlayerEngine
    @State private var library: LocalLibraryStore
    @State private var online: OnlineMusicStore
    private let metricsSubscriber = ReChordMetricsSubscriber()

    init() {
        let appSettings = AppSettings()
        SecureDnsManager.shared.apply(
            mode: appSettings.secureDnsMode,
            customUrl: appSettings.secureDnsCustomUrl
        )
        let audioEngine = ReChordPlayerEngine(settings: appSettings)
        let onlineStore = OnlineMusicStore()
        onlineStore.isLocalOnlyMode = (appSettings.appMode == .localOnly)
        appSettings.onSongLiked = { [weak appSettings, weak onlineStore] song in
            guard let settings = appSettings,
                  let online = onlineStore,
                  settings.autoDownloadLiked,
                  settings.appMode != .localOnly,
                  !online.isLocalOnlyMode,
                  song.sourceKind != .local,
                  song.localURL == nil,
                  online.downloads.localSong(for: song.videoId) == nil else {
                return
            }
            Task { @MainActor in
                try? await online.downloadTrack(song, settings: settings)
            }
        }

        // Bridge ReChordNetwork stream resolution (including Add-on lossless priority, YouTube Opus, and fallbacks)
        // into ReChordAudio without creating circular module dependencies.
        audioEngine.remoteStreamResolver = { [weak audioEngine] song in
            guard appSettings.appMode != .localOnly else {
                throw InnerTubeError.unplayable("Online streaming is disabled in Local Only mode.")
            }
            let tier = OnlineMusicStore.addonQualityTier(
                for: appSettings.wifiAudioQuality,
                dolbyAtmos: appSettings.dolbyAtmosSpatial
            )
            let inParty = audioEngine?.isInListenTogetherParty ?? false
            let resolved = try await onlineStore.resolvePlayableStream(
                for: song,
                directSourceStream: appSettings.directSourceStream,
                qualityTier: tier,
                inParty: inParty,
                preferAudioOnly: appSettings.preferAudioOnly
            )
            return Self.makeRemoteSource(from: resolved)
        }
        audioEngine.remoteFallbackStreamResolver = { song in
            guard appSettings.appMode != .localOnly else {
                throw InnerTubeError.unplayable("Online streaming is disabled in Local Only mode.")
            }
            let resolved = try await onlineStore.resolveYouTubeFallback(
                for: song,
                includeVideo: song.isVideo && !appSettings.preferAudioOnly,
                preferAudioOnly: appSettings.preferAudioOnly,
                preferOpus: true
            )
            return Self.makeRemoteSource(from: resolved)
        }
        audioEngine.remoteMP4FallbackStreamResolver = { song in
            guard appSettings.appMode != .localOnly else {
                throw InnerTubeError.unplayable("Online streaming is disabled in Local Only mode.")
            }
            let resolved = try await onlineStore.resolveYouTubeMP4Fallback(
                for: song,
                includeVideo: song.isVideo && !appSettings.preferAudioOnly,
                preferAudioOnly: appSettings.preferAudioOnly
            )
            return Self.makeRemoteSource(from: resolved)
        }
        audioEngine.seamlessUpgradeResolver = { [weak audioEngine] song in
            guard appSettings.appMode != .localOnly else {
                return nil
            }
            let inParty = audioEngine?.isInListenTogetherParty ?? false
            let tier = OnlineMusicStore.addonQualityTier(
                for: appSettings.wifiAudioQuality,
                dolbyAtmos: appSettings.dolbyAtmosSpatial
            )
            guard let resolved = await onlineStore.resolveAddonUpgrade(
                for: song,
                qualityTier: tier,
                inParty: inParty,
                preferAudioOnly: appSettings.preferAudioOnly
            ) else {
                return nil
            }
            return Self.makeRemoteSource(from: resolved)
        }
        audioEngine.videoStreamResolver = { song in
            guard appSettings.appMode != .localOnly else {
                return nil
            }
            return await onlineStore.resolveVideoStream(for: song)
        }
        audioEngine.autoplayRefillProvider = { [weak audioEngine] seed, existing in
            guard appSettings.appMode != .localOnly else {
                return []
            }
            let inParty = audioEngine?.isInListenTogetherParty ?? false
            return await onlineStore.fetchRadioQueue(
                for: seed,
                existingQueue: existing,
                limit: 20,
                preferAudioOnly: appSettings.preferAudioOnly,
                inParty: inParty
            )
        }

        _settings = State(initialValue: appSettings)
        _player = State(initialValue: audioEngine)
        _library = State(initialValue: LocalLibraryStore())
        _online = State(initialValue: onlineStore)
    }

    private static func makeRemoteSource(from resolved: ResolvedStream) -> RemoteAudioSource {
        RemoteAudioSource(
            url: resolved.url,
            headers: resolved.headers,
            mimeType: resolved.mimeType,
            codecName: resolved.codecName,
            bitrateKbps: resolved.bitrateKbps,
            sampleRateHz: resolved.sampleRateHz,
            bitDepth: resolved.bitDepth,
            sourceKind: resolved.sourceKind,
            sourceName: resolved.sourceName,
            videoURL: resolved.videoURL,
            videoHeaders: resolved.videoHeaders
        )
    }

    var body: some Scene {
        WindowGroup {
            ReChordRootView(player: player, library: library, online: online)
                .onChange(of: scenePhase, initial: true) { _, phase in
                    player.setAppForeground(phase == .active)
                }
                #if canImport(UIKit)
                .task {
                    let warnings = AsyncStream<Void> { continuation in
                        let token = NotificationCenter.default.addObserver(
                            forName: UIApplication.didReceiveMemoryWarningNotification,
                            object: nil,
                            queue: .main
                        ) { _ in
                            continuation.yield(())
                        }
                        let box = ObserverTokenBox(token)
                        continuation.onTermination = { _ in
                            NotificationCenter.default.removeObserver(box.token)
                        }
                    }
                    for await _ in warnings {
                        await ArtworkCache.shared.purgeAll()
                        await online.purgeMemoryCaches()
                        TapeDeckTextureCache.shared.purgeAll()
                        VinylTextureCache.shared.purgeAll()
                        MeshBackdropCache.shared.purgeAll()
                    }
                }
                #endif
        }
    }
}

#if canImport(UIKit)
private final class ObserverTokenBox: @unchecked Sendable {
    let token: NSObjectProtocol
    init(_ token: NSObjectProtocol) { self.token = token }
}
#endif
