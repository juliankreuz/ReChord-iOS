import Foundation
import Observation
import OSLog
import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordNetwork
import ReChordDesignSystem
import ReChordPlayerUI
#if canImport(UIKit)
import UIKit
#endif

/// Composition container that owns and wires ReChord's core stores, audio engine bridges,
/// URL/file-open handling, post-launch bootstrap, and memory-warning cache purges.
@MainActor
@Observable
public final class ReChordAppContainer {
    public let settings: AppSettings
    public let player: ReChordPlayerEngine
    public let library: LocalLibraryStore
    public let online: OnlineMusicStore
    public let statsStore: ListeningStatsStore
    public let remoteLibraries: RemoteLibraryStore
    public let jellyfinStore: JellyfinStore
    public let listenTogether: ListenTogetherStore
    public let scrobblePresence: ScrobblePresenceCoordinator

    public private(set) var incomingDeepLink: ReChordDeepLinkRequest?
    private var hasActivatedScene = false
    private var didRunPostLaunchBootstrap = false

    #if os(iOS)
    public static var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        PlayerOrientationController.shared.supportedOrientations
    }
    #endif

    public init() {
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

        // Write full metadata tags + normalized embedded cover artwork onto newly downloaded tracks
        // across .flac, .mp3, .m4a, .mp4, and .webm before atomic commit.
        downloadStore.postDownloadTagWithArtworkHandler = { context in
            let stagedURL = context.stagedFileURL
            let song = context.song
            guard AudioTagEditor.canWrite(url: stagedURL) else { return }
            let payload = AudioTagPayload(
                title: song.title,
                artist: song.artist,
                album: song.albumName ?? "",
                year: song.effectiveReleaseDate ?? "",
                trackNumber: song.trackNumber.map(String.init) ?? "",
                albumArtist: song.albumArtist ?? "",
                genre: song.genre ?? "",
                discNumber: song.discNumber.map(String.init) ?? ""
            )
            let normalizedCover = context.artworkData.flatMap { AudioTagEditor.normalizeCoverImage($0) }
            let embeddableArtwork: (data: Data, isPng: Bool)? = {
                if let normalizedCover {
                    return normalizedCover
                }
                guard let raw = context.artworkData, raw.count >= 4 else { return nil }
                // Only fall back to raw bytes when they carry verified JPEG or PNG signatures;
                // never embed HTML, WebP, or corrupt responses mislabeled as JPEG.
                let isJpeg = raw[raw.startIndex] == 0xFF
                    && raw[raw.index(raw.startIndex, offsetBy: 1)] == 0xD8
                    && raw[raw.index(raw.startIndex, offsetBy: 2)] == 0xFF
                let isPng = raw[raw.startIndex] == 0x89
                    && raw[raw.index(raw.startIndex, offsetBy: 1)] == 0x50
                    && raw[raw.index(raw.startIndex, offsetBy: 2)] == 0x4E
                    && raw[raw.index(raw.startIndex, offsetBy: 3)] == 0x47
                if isPng { return (raw, true) }
                if isJpeg { return (raw, false) }
                return nil
            }()
            do {
                try await AudioTagEditor.writeTagsAndArtwork(
                    payload,
                    artworkData: embeddableArtwork?.data,
                    artworkIsPng: embeddableArtwork?.isPng ?? false,
                    to: stagedURL,
                    for: song
                )
                await ArtworkCache.shared.invalidate(forAudioURL: stagedURL)
            } catch {
                Logger(subsystem: "com.rechord.ios", category: "DownloadTagging")
                    .warning("Post-download tag+artwork write skipped: \(error.localizedDescription, privacy: .public)")
            }
        }

        // Invalidate cached thumbnails for committed downloads and refresh Local Music off-main if the file
        // was saved inside a configured (and non-excluded) local music directory.
        downloadStore.onDownloadCommitted = { [weak localLibraryStore, weak appSettings] committedURL in
            Task { @MainActor [weak localLibraryStore, weak appSettings] in
                await ArtworkCache.shared.invalidate(forAudioURL: committedURL)
                guard let library = localLibraryStore,
                      let settings = appSettings,
                      library.isConfigured else {
                    return
                }
                library.refreshIfContainingFile(
                    committedURL,
                    minDurationSeconds: settings.effectiveLocalMinDurationSeconds
                )
            }
        }

        // Attach origin-pinned Jellyfin X-Emby-Token headers to artwork fetches without placing tokens in URLs.
        ArtworkCache.shared.setRequestHeadersProvider { url in
            JellyfinAuth.shared.headers(for: url)
        }

        // Wire embedded container lyrics reading (FLAC Vorbis, MP3 ID3v2 USLT/TXXX, AVAsset) into LyricsService
        // synchronously at startup without introducing a ReChordNetwork -> ReChordLibrary dependency cycle.
        LyricsService.shared.setEmbeddedLyricsReader { url in
            await AudioTagEditor.readEmbeddedLyrics(from: url)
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
                dolbyAtmos: appSettings.dolbyAtmosSpatial && !(audioEngine?.isEffectivePurePathActive ?? false)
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
                dolbyAtmos: appSettings.dolbyAtmosSpatial && !(audioEngine?.isEffectivePurePathActive ?? false)
            )
            guard let resolved = await onlineStore.resolveAddonUpgrade(
                for: song,
                qualityTier: tier,
                inParty: inParty,
                preferAudioOnly: appSettings.preferAudioOnly,
                allowVideo: true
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
                  nextSong.sourceKind != .addon,
                  nextSong.sourceKind != .webdav,
                  nextSong.sourceKind != .jellyfin else {
                return
            }
            let isCellular = NetworkPathMonitor.shared.isOnCellularOrExpensive
            let activeQuality = isCellular ? appSettings.mobileAudioQuality : appSettings.wifiAudioQuality
            let tier = OnlineMusicStore.addonQualityTier(
                for: activeQuality,
                dolbyAtmos: appSettings.dolbyAtmosSpatial && !(audioEngine?.isEffectivePurePathActive ?? false)
            )
            let inParty = audioEngine?.isInListenTogetherParty ?? false
            let effectiveDirectStream = appSettings.directSourceStream
                && audioEngine?.manualQualityOverrides[nextSong.videoId] != .original
            guard let resolved = try? await onlineStore.resolvePlayableStream(
                for: nextSong,
                directSourceStream: effectiveDirectStream,
                qualityTier: tier,
                inParty: inParty,
                preferAudioOnly: appSettings.preferAudioOnly,
                isSpeculativePreload: true
            ) else {
                return
            }
            // Avoid poisoning StreamAudioCache with lossy YouTube Opus when Direct Source Stream
            // + enabled add-ons are active (speculative preloads intentionally skip add-ons to save quota).
            let skipCacheToPreserveAddonLossless = resolved.sourceKind == .youtube
                && effectiveDirectStream
                && onlineStore.addons.contains(where: \.enabled)
                && !nextSong.isVideoOrigin
                && !(nextSong.isVideo && !appSettings.preferAudioOnly)
            if appSettings.cacheStreamedAudio && !isCellular && !resolved.url.isFileURL && !skipCacheToPreserveAddonLossless {
                if appSettings.streamAudioCacheUnlimited {
                    await StreamAudioCache.shared.updateMaxBytes(Int64.max / 2)
                } else {
                    await StreamAudioCache.shared.updateMaxMegabytes(appSettings.maxStreamAudioCacheMb)
                }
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

        self.settings = appSettings
        self.player = audioEngine
        self.library = localLibraryStore
        self.online = onlineStore
        self.statsStore = listeningStats
        self.remoteLibraries = remoteLibraryStore
        self.jellyfinStore = jellyfin
        self.listenTogether = listenTogetherStore
        self.scrobblePresence = ScrobblePresenceCoordinator(player: audioEngine, settings: appSettings)
    }

    public func consumeDeepLink() {
        incomingDeepLink = nil
    }

    public func handleSceneActive(_ isActive: Bool, isInactive: Bool) {
        if isActive {
            hasActivatedScene = true
            player.setAppForeground(true)
        } else if !isInactive {
            hasActivatedScene = true
            player.setAppForeground(false)
            player.persistQueueNow()
        } else if hasActivatedScene {
            // Transient `.inactive` fires while swiping home, pulling Control Center, or showing
            // system alerts. Keep the audio session warm and republish live Now Playing metadata so
            // Dynamic Island and Control Center immediately reflect the active playhead and artwork.
            player.refreshNowPlayingForSystemTransition()
        }
    }

    public func runPostLaunchBootstrapIfNeeded() async {
        guard !didRunPostLaunchBootstrap else { return }
        didRunPostLaunchBootstrap = true
        await ArtworkCache.shared.updateDiskCacheLimit(megabytes: settings.maxArtworkCacheMb)
        if settings.streamAudioCacheUnlimited {
            await StreamAudioCache.shared.updateMaxBytes(Int64.max / 2)
        } else {
            await StreamAudioCache.shared.updateMaxMegabytes(settings.maxStreamAudioCacheMb)
        }
        AppleWatchBridge.shared.activateIfSupported()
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
        async let queueRestore: Void = player.restorePersistedQueueIfNeeded()
        async let statsBoot: Void = statsStore.hydrateFromDiskIfNeeded()
        async let onlineBoot: Void = online.hydrateStartupStateIfNeeded()
        _ = await (audioBoot, queueRestore, statsBoot, onlineBoot)
        scrobblePresence.start()
        await scrobblePresence.flushListenBrainzOnBootstrap()
    }

    public func handleMemoryWarning() async {
        await ArtworkCache.shared.purgeAll()
        await CanvasRepository.shared.trimMemory()
        await online.purgeMemoryCaches()
        await scrobblePresence.handleMemoryWarning()
        TapeDeckTextureCache.shared.purgeAll()
        VinylTextureCache.shared.purgeAll()
        SpeakerTextureCache.shared.purgeAll()
        MeshBackdropCache.shared.purgeAll()
    }

    public func handleIncomingURL(_ url: URL) {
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

    public nonisolated static func makeRemoteSource(from resolved: ResolvedStream) -> RemoteAudioSource {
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
            resolvedTitle: resolved.resolvedTitle,
            resolvedArtworkURL: resolved.resolvedArtworkURL
        )
    }
}
