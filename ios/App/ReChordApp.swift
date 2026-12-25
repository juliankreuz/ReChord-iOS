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
/// Lets the Now Playing "Rotate player" pill temporarily pin the screen to landscape or portrait,
/// and bridges iOS background URLSession completion events into `BackgroundDownloadSession`.
@MainActor
final class ReChordAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        PlayerOrientationController.shared.supportedOrientations
    }

    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        final class CompletionBox: @unchecked Sendable {
            private var handler: (() -> Void)?
            init(_ handler: @escaping () -> Void) { self.handler = handler }
            @MainActor func invokeOnce() {
                handler?()
                handler = nil
            }
        }
        let box = CompletionBox(completionHandler)
        BackgroundDownloadSession.shared.handleEventsForBackgroundURLSession(
            identifier: identifier,
            completionHandler: {
                Task { @MainActor in
                    box.invokeOnce()
                }
            }
        )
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
    @State private var statsStore: ListeningStatsStore
    @State private var remoteLibraries: RemoteLibraryStore
    @State private var jellyfinStore: JellyfinStore
    @State private var listenTogether: ListenTogetherStore
    @State private var incomingDeepLink: ReChordDeepLinkRequest?
    @State private var hasActivatedScene = false
    @State private var didRunPostLaunchBootstrap = false
    private let metricsSubscriber = ReChordMetricsSubscriber()

    init() {
        let appSettings = AppSettings()
        let audioEngine = ReChordPlayerEngine(settings: appSettings, deferAudioSetup: true)
        let downloadStore = DownloadStore(deferDiskLoad: true)
        let importedPlaylists = ImportedPlaylistStore(deferDiskLoad: true)
        let onlineStore = OnlineMusicStore(
            downloads: downloadStore,
            importedPlaylists: importedPlaylists,
            deferStartupIO: true
        )
        let localLibraryStore = LocalLibraryStore()
        let listeningStats = ListeningStatsStore(deferDiskLoad: true)
        let remoteLibraryStore = RemoteLibraryStore()
        let jellyfin = JellyfinStore()
        let listenTogetherStore = ListenTogetherStore()
        onlineStore.isLocalOnlyMode = (appSettings.appMode == .localOnly)
        onlineStore.hideExplicitContent = appSettings.hideExplicitContent
        onlineStore.qobuzEnabled = appSettings.qobuzEnabled

        // Write FLAC Vorbis / MP3 ID3v2 tags onto newly downloaded tracks before atomic commit,
        // strictly guarded by `AudioTagEditor.canWrite(url:)` so unsupported formats (.m4a/.webm) skip safely.
        downloadStore.postDownloadTagHandler = { stagedURL, song in
            guard AudioTagEditor.canWrite(url: stagedURL) else { return }
            let payload = AudioTagPayload(
                title: song.title,
                artist: song.artist,
                album: song.albumName ?? ""
            )
            do {
                try await AudioTagEditor.writeTags(payload, to: stagedURL, for: song)
            } catch {
                Logger(subsystem: "com.rechord.ios", category: "DownloadTagging")
                    .warning("Post-download tag write skipped: \(error.localizedDescription, privacy: .public)")
            }
        }

        // Attach origin-pinned Jellyfin X-Emby-Token headers to artwork fetches without placing tokens in URLs.
        ArtworkCache.shared.setRequestHeadersProvider { url in
            JellyfinAuth.shared.headers(for: url)
        }

        appSettings.onSongLiked = { [weak appSettings, weak onlineStore] song in
            guard let settings = appSettings,
                  let online = onlineStore,
                  settings.autoDownloadLiked,
                  settings.appMode != .localOnly,
                  !online.isLocalOnlyMode,
                  song.sourceKind != .local,
                  song.sourceKind != .jellyfin,
                  song.sourceKind != .webdav,
                  song.sourceKind != .smb,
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
        audioEngine.remoteStreamResolver = { [weak audioEngine, weak remoteLibraryStore, weak jellyfin] song in
            if song.sourceKind == .webdav {
                guard let resolved = remoteLibraryStore?.resolveWebDAVPlayback(for: song) else {
                    throw WebDAVError.invalidURL
                }
                let ext = resolved.url.pathExtension.uppercased()
                return RemoteAudioSource(
                    url: resolved.url,
                    headers: resolved.headers,
                    codecName: ext.isEmpty ? "AAC" : ext,
                    bitrateKbps: 0,
                    sourceKind: .webdav,
                    sourceName: resolved.serverName
                )
            }
            if song.sourceKind == .jellyfin {
                guard let resolved = await MainActor.run(body: { jellyfin?.resolvePlayback(for: song) }) else {
                    throw JellyfinError.sessionExpired
                }
                return RemoteAudioSource(
                    url: resolved.url,
                    headers: resolved.headers,
                    codecName: song.codecName ?? "AAC",
                    bitrateKbps: song.bitrateKbps ?? 0,
                    sampleRateHz: song.sampleRateHz,
                    bitDepth: song.bitDepth,
                    sourceKind: .jellyfin,
                    sourceName: resolved.serverName
                )
            }
            guard appSettings.appMode != .localOnly else {
                throw InnerTubeError.unplayable("Online streaming is disabled in Local Only mode.")
            }
            let activeQuality = NetworkPathMonitor.shared.isOnCellularOrExpensive
                ? appSettings.mobileAudioQuality
                : appSettings.wifiAudioQuality
            let tier = OnlineMusicStore.addonQualityTier(
                for: activeQuality,
                dolbyAtmos: appSettings.dolbyAtmosSpatial
            )
            let inParty = audioEngine?.isInListenTogetherParty ?? false
            let effectiveDirectStream = appSettings.directSourceStream
                && audioEngine?.manualQualityOverrides[song.videoId] != .original
            let resolved = try await onlineStore.resolvePlayableStream(
                for: song,
                directSourceStream: effectiveDirectStream,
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
            let activeQuality = NetworkPathMonitor.shared.isOnCellularOrExpensive
                ? appSettings.mobileAudioQuality
                : appSettings.wifiAudioQuality
            let tier = OnlineMusicStore.addonQualityTier(
                for: activeQuality,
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
        audioEngine.preloadNextSongHandler = { [weak audioEngine] nextSong in
            guard appSettings.appMode != .localOnly,
                  appSettings.preloadNextTrack,
                  nextSong.localURL == nil,
                  nextSong.sourceKind != .local,
                  nextSong.sourceKind != .webdav,
                  nextSong.sourceKind != .jellyfin else {
                return
            }
            let isCellular = NetworkPathMonitor.shared.isOnCellularOrExpensive
            let activeQuality = isCellular ? appSettings.mobileAudioQuality : appSettings.wifiAudioQuality
            let tier = OnlineMusicStore.addonQualityTier(
                for: activeQuality,
                dolbyAtmos: appSettings.dolbyAtmosSpatial
            )
            let inParty = audioEngine?.isInListenTogetherParty ?? false
            let effectiveDirectStream = appSettings.directSourceStream
                && audioEngine?.manualQualityOverrides[nextSong.videoId] != .original
            guard let resolved = try? await onlineStore.resolvePlayableStream(
                for: nextSong,
                directSourceStream: effectiveDirectStream,
                qualityTier: tier,
                inParty: inParty,
                preferAudioOnly: appSettings.preferAudioOnly
            ) else {
                return
            }
            if appSettings.cacheStreamedAudio && !isCellular && !resolved.url.isFileURL {
                await StreamAudioCache.shared.updateMaxMegabytes(appSettings.maxStreamAudioCacheMb)
                _ = await StreamAudioCache.shared.cacheRemoteStreamIfEligible(
                    source: Self.makeRemoteSource(from: resolved),
                    videoId: nextSong.videoId
                )
            }
        }
        audioEngine.nextAlbumProvider = { [weak localLibraryStore] seed in
            guard let albums = localLibraryStore?.snapshot.albums, albums.count > 1 else {
                return []
            }
            let sorted = albums.sorted {
                $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
            }
            if let currentIdx = sorted.firstIndex(where: { group in
                group.songs.contains(where: { $0.videoId == seed.videoId })
            }) {
                let nextIdx = currentIdx + 1
                return sorted.indices.contains(nextIdx) ? sorted[nextIdx].songs : []
            }
            if let albumName = seed.albumName, !albumName.isEmpty,
               let currentIdx = sorted.firstIndex(where: {
                   $0.title.localizedCaseInsensitiveCompare(albumName) == .orderedSame
               }) {
                let nextIdx = currentIdx + 1
                return sorted.indices.contains(nextIdx) ? sorted[nextIdx].songs : []
            }
            return []
        }
        audioEngine.videoStreamResolver = { song in
            guard appSettings.appMode != .localOnly else {
                return nil
            }
            return await onlineStore.resolveVideoStream(for: song)
        }
        audioEngine.trackVersionConverter = { song, toVideo in
            guard appSettings.appMode != .localOnly else {
                return nil
            }
            return await onlineStore.findCounterpartMediaVersion(for: song, toVideo: toVideo)
        }
        StreamAudioCacheStatus.shared.warmUp()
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
        audioEngine.artworkDataProvider = { song in
            #if canImport(UIKit)
            guard let cgImage = await ArtworkCache.shared.thumbnail(
                forAudioURL: song.localURL,
                remoteURL: song.thumbnailURL,
                maxPixelSize: 512
            ) else {
                return nil
            }
            return await Task.detached(priority: .utility) {
                UIImage(cgImage: cgImage).jpegData(compressionQuality: 0.85)
            }.value
            #else
            return nil
            #endif
        }

        _settings = State(initialValue: appSettings)
        _player = State(initialValue: audioEngine)
        _library = State(initialValue: localLibraryStore)
        _online = State(initialValue: onlineStore)
        _statsStore = State(initialValue: listeningStats)
        _remoteLibraries = State(initialValue: remoteLibraryStore)
        _jellyfinStore = State(initialValue: jellyfin)
        _listenTogether = State(initialValue: listenTogetherStore)
    }

    @MainActor
    private func handleIncomingURL(_ url: URL) {
        if let deepLink = ReChordDeepLink.parse(url) {
            incomingDeepLink = ReChordDeepLinkRequest(link: deepLink)
            return
        }
        guard url.isFileURL else { return }
        let ext = url.pathExtension.lowercased()
        let librarySnapshot = library.snapshot.songs
        let playerRef = player

        if ext == "m3u" || ext == "m3u8" || ext == "pls" {
            Task.detached(priority: .userInitiated) {
                let scoped = url.startAccessingSecurityScopedResource()
                defer {
                    if scoped { url.stopAccessingSecurityScopedResource() }
                }
                guard let data = try? Data(contentsOf: url),
                      data.count <= 4 * 1024 * 1024,
                      let content = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
                    return
                }
                let entries = ext == "pls"
                    ? PlaylistParser.parsePLS(content)
                    : PlaylistParser.parseM3U(content)
                guard !entries.isEmpty else { return }

                let byPath: [String: Song] = Dictionary(
                    librarySnapshot.compactMap { song in
                        song.localURL.map { (LocalLibraryScanner.canonicalPath(for: $0), song) }
                    },
                    uniquingKeysWith: { first, _ in first }
                )
                let baseDir = url.deletingLastPathComponent()
                let scanner = LocalLibraryScanner()
                var resolvedSongs: [Song] = []
                resolvedSongs.reserveCapacity(entries.count)

                for entry in entries {
                    let loc = entry.location.trimmingCharacters(in: .whitespacesAndNewlines)
                    if loc.isEmpty { continue }
                    let lower = loc.lowercased()
                    if lower.hasPrefix("http://") || lower.hasPrefix("https://") { continue }

                    let candidateURL: URL
                    if lower.hasPrefix("file://"), let parsed = URL(string: loc) {
                        candidateURL = parsed
                    } else {
                        let decoded = loc.removingPercentEncoding ?? loc
                        if decoded.hasPrefix("/") {
                            candidateURL = URL(fileURLWithPath: decoded)
                        } else {
                            candidateURL = baseDir.appendingPathComponent(decoded)
                        }
                    }

                    let canonical = LocalLibraryScanner.canonicalPath(for: candidateURL)
                    if let existing = byPath[canonical] {
                        resolvedSongs.append(existing)
                    } else if SupportedAudioFiles.isPlayableAudio(candidateURL),
                              FileManager.default.isReadableFile(atPath: candidateURL.path) {
                        let scanned = await scanner.scanSingleFile(at: candidateURL)
                        resolvedSongs.append(scanned)
                    }
                }

                guard !resolvedSongs.isEmpty else { return }
                let songsToPlay = resolvedSongs
                await MainActor.run {
                    playerRef.playCollection(songsToPlay, startIndex: 0)
                }
            }
            return
        }

        guard SupportedAudioFiles.isPlayableAudio(url) else { return }
        Task.detached(priority: .userInitiated) {
            let scoped = url.startAccessingSecurityScopedResource()
            let scanner = LocalLibraryScanner()
            let song = await scanner.scanSingleFile(at: url)
            if scoped {
                url.stopAccessingSecurityScopedResource()
            }
            await MainActor.run {
                playerRef.playCollection([song], startIndex: 0)
            }
        }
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
            videoHeaders: resolved.videoHeaders,
            resolvedAuthor: resolved.resolvedAuthor,
            resolvedTitle: resolved.resolvedTitle
        )
    }

    var body: some Scene {
        WindowGroup {
            ReChordRootView(
                player: player,
                library: library,
                online: online,
                statsStore: statsStore,
                remoteLibraries: remoteLibraries,
                jellyfin: jellyfinStore,
                listenTogether: listenTogether,
                incomingDeepLink: incomingDeepLink,
                onConsumeDeepLink: { incomingDeepLink = nil }
            )
                .onOpenURL { url in
                    handleIncomingURL(url)
                }
                .onChange(of: settings.qobuzEnabled) { _, enabled in
                    online.qobuzEnabled = enabled
                }
                .onChange(of: scenePhase, initial: true) { _, phase in
                    switch phase {
                    case .active:
                        hasActivatedScene = true
                        player.setAppForeground(true)
                    case .background:
                        hasActivatedScene = true
                        player.setAppForeground(false)
                    case .inactive:
                        // Avoid scheduling AVAudioSession deactivation on the initial cold-launch `.inactive`
                        // phase before the window scene has activated.
                        if hasActivatedScene {
                            player.setAppForeground(false)
                        }
                    @unknown default:
                        break
                    }
                }
                .task {
                    guard !didRunPostLaunchBootstrap else { return }
                    didRunPostLaunchBootstrap = true
                    await ArtworkCache.shared.updateDiskCacheLimit(megabytes: settings.maxArtworkCacheMb)
                    await StreamAudioCache.shared.updateMaxMegabytes(settings.maxStreamAudioCacheMb)
                    online.hideExplicitContent = settings.hideExplicitContent
                    online.qobuzEnabled = settings.qobuzEnabled
                    await online.applyContentLocale(
                        language: settings.contentLanguage,
                        region: settings.contentRegion
                    )
                    _ = await SecureDnsManager.shared.applyAsync(
                        mode: settings.secureDnsMode,
                        customUrl: settings.secureDnsCustomUrl
                    )
                    async let audioBoot: Void = player.bootstrapAudioSystemAsync()
                    async let statsBoot: Void = statsStore.hydrateFromDiskIfNeeded()
                    async let onlineBoot: Void = online.hydrateStartupStateIfNeeded()
                    _ = await (audioBoot, statsBoot, onlineBoot)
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
                        await CanvasRepository.shared.trimMemory()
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
