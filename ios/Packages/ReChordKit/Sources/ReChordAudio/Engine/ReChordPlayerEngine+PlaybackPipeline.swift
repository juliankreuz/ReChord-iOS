// ReChordPlayerEngine — Active track load, metadata backfill, seamless upgrade, caching & remote playback.
import AVFAudio
import AVFoundation
import Foundation
import Observation
import OSLog
import ReChordCore
import ReChordDSP
import Synchronization

extension ReChordPlayerEngine {
    // MARK: - Internal Playback Pipeline

    func loadAndPlayCurrent() {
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
        if isAudioHardwareSuspendedForIdle && engine != nil {
            teardownEngine()
        }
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
        automixTask?.cancel()
        automixTask = nil
        disarmAutomixSecondaryDeck()
        automixLiveStatus = nil
        automixVisualState = nil
        automixMixViewModel = nil
        upcomingAutomixSummary = nil
        automixActivePlan = nil
        automixActiveWindow = nil
        automixTransitionTriggeredForSongId = nil
        resetAutomixArmRetries()
        isAnalyzingAutomix = false
        reconcileStopAfterTrackWithQueue()
        hasAttemptedFallbackForCurrentTrack = false
        isUpgradingQuality = false
        activeProgressiveStream?.cancel()
        activeProgressiveStream = nil
        activeWebMOpusStream?.cancel()
        activeWebMOpusStream = nil
        activeLocalPlaybackURL = nil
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
        let automixOffset = consumePendingAutomixStartOffset(for: song)
        let restoredOffset = consumePendingRestoredStartOffset(for: song) ?? 0
        let initialOffset = automixOffset > 0.05 ? automixOffset : restoredOffset
        let initialStartAt: Double? = initialOffset > 0.05 ? initialOffset : nil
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
                restoreUnityOutputVolume()
                isBuffering = true
                clock.reset(duration: song.durationSeconds ?? 0)
                if initialOffset > 0.05 { clock.currentTime = initialOffset }
                updateNowPlayingMetadata(refreshLiveClock: false)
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
                        startAtSeconds: initialStartAt,
                        notifyStarted: true,
                        autoPlay: self.wantsPlayback,
                        loadGeneration: loadGen
                    )
                    guard !Task.isCancelled, self.trackLoadGeneration == loadGen else { return }
                    self.schedulePreloadNextIfEligible(loadGeneration: loadGen)
                    self.refreshAutomixPlanIfNeeded()
                }
                return
            }
            clock.reset(duration: song.durationSeconds ?? 0)
            startDecoding(url: url, song: song, startOffsetSeconds: initialOffset, autoPlay: true, notifyStarted: true)
            schedulePreloadNextIfEligible(loadGeneration: loadGen)
            refreshAutomixPlanIfNeeded()
            return
        }
        if isLocalOnlyMode && !Self.isLocallyPlayable(song) {
            wantsPlayback = false
            isPlaying = false
            isBuffering = false
            renderState.setPlaying(false)
            remotePlayer.stop()
            restoreUnityOutputVolume()
            lastError = "Online streaming is disabled in Local Only mode."
            updateNowPlayingMetadata()
            return
        }
        guard let resolver = remoteStreamResolver else {
            renderState.setPlaying(false)
            remotePlayer.stop()
            restoreUnityOutputVolume()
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
        restoreUnityOutputVolume()
        usingRemoteTransport = true
        activeStreamSourceKind = song.sourceKind
        activeStreamSourceName = nil
        isPlaying = false
        isBuffering = true
        clock.reset(duration: song.durationSeconds ?? 0)
        if initialOffset > 0.05 { clock.currentTime = initialOffset }
        updateNowPlayingMetadata(refreshLiveClock: false)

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
                    let inFlightSeekOffset = self.consumePendingRestoredStartOffset(for: song)
                    let effectiveStartOffset = inFlightSeekOffset ?? initialOffset
                    let effectiveStartAt: Double? = effectiveStartOffset > 0.05 ? effectiveStartOffset : nil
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
                            startAtSeconds: effectiveStartAt,
                            notifyStarted: true,
                            autoPlay: shouldPlay,
                            loadGeneration: loadGen
                        )
                    } else {
                        self.usingRemoteTransport = false
                        self.activeStreamSourceKind = cached.sourceKind
                        self.activeStreamSourceName = cached.sourceName ?? "Stream Cache"
                        self.remotePlayer.stop()
                        self.startDecoding(url: cachedURL, song: song, startOffsetSeconds: effectiveStartOffset, autoPlay: shouldPlay)
                    }
                    guard !Task.isCancelled, self.trackLoadGeneration == loadGen else { return }
                    self.schedulePreloadNextIfEligible(loadGeneration: loadGen)
                    self.refreshAutomixPlanIfNeeded()
                    if !cached.isLossless,
                       cached.sourceKind == .youtube,
                       self.settings.seamlessQualityUpgrade,
                       !self.settings.directSourceStream,
                       !self.isInListenTogetherParty,
                       !keepAsMusicVideo,
                       !song.isVideoOrigin,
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
                let inFlightSeekOffset = self.consumePendingRestoredStartOffset(for: song)
                let effectiveStartOffset = inFlightSeekOffset ?? initialOffset
                let effectiveStartAt: Double? = effectiveStartOffset > 0.05 ? effectiveStartOffset : nil
                if resolved.url.isFileURL {
                    if ProgressiveWebMOpusStream.shouldUseWebMOpusStreamer(
                        codecName: resolved.codecName,
                        mimeType: resolved.mimeType,
                        url: resolved.url
                    ) {
                        await self.activateAndPlayProgressiveWebMOpus(
                            resolved: resolved,
                            for: effectiveSong,
                            startAtSeconds: effectiveStartAt,
                            notifyStarted: true,
                            autoPlay: shouldPlay,
                            loadGeneration: loadGen
                        )
                    } else {
                        self.usingRemoteTransport = false
                        self.activeStreamSourceKind = .download
                        self.activeStreamSourceName = "Downloads"
                        self.remotePlayer.stop()
                        self.startDecoding(url: resolved.url, song: effectiveSong, startOffsetSeconds: effectiveStartOffset, autoPlay: shouldPlay)
                    }
                    guard !Task.isCancelled, self.trackLoadGeneration == loadGen else { return }
                    self.schedulePreloadNextIfEligible(loadGeneration: loadGen)
                    self.refreshAutomixPlanIfNeeded()
                    return
                }
                await self.activateAndPlayRemote(
                    resolved: resolved,
                    for: effectiveSong,
                    startAtSeconds: effectiveStartAt,
                    notifyStarted: true,
                    autoPlay: shouldPlay,
                    loadGeneration: loadGen
                )
                guard !Task.isCancelled, self.trackLoadGeneration == loadGen else { return }
                if canUseStreamCache {
                    self.scheduleStreamAudioCachingIfEligible(source: resolved, videoId: song.videoId, loadGeneration: loadGen)
                }
                self.schedulePreloadNextIfEligible(loadGeneration: loadGen)
                self.refreshAutomixPlanIfNeeded()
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
                   !effectiveSong.isVideoOrigin,
                   self.manualQualityOverrides[song.videoId] != .original,
                   let upgrader = self.seamlessUpgradeResolver {
                    self.scheduleSeamlessUpgrade(for: effectiveSong, loadGeneration: loadGen, upgrader: upgrader)
                }
            } catch {
                if Task.isCancelled || self.trackLoadGeneration != loadGen { return }
                if self.pendingRestoredStartOffset == nil && restoredOffset > 0.05 && self.currentSong?.videoId == song.videoId {
                    self.pendingRestoredStartOffset = (videoId: song.videoId, seconds: restoredOffset)
                    self.clock.currentTime = restoredOffset
                }
                self.isBuffering = false
                self.isPlaying = false
                self.wantsPlayback = false
                self.isUpgradingQuality = false
                self.lastError = error.localizedDescription
                self.updateNowPlayingMetadata(refreshLiveClock: false)
            }
        }
    }

    /// Backfills missing or `"Unknown Artist"` track metadata and inherits cover art from
    /// resolved stream providers (YouTube `videoDetails`, Qobuz, or Add-ons).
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
        let resolvedArtwork = resolved.resolvedArtworkURL.map { CleartextGuard.upgradingPublicHTTPToHTTPS($0) }
        let shouldInheritArtwork: Bool = {
            guard let resolvedArtwork else { return false }
            if song.thumbnailURL == nil { return true }
            if (resolved.sourceKind == .qobuz || resolved.sourceKind == .addon)
                && song.thumbnailURL != resolvedArtwork {
                return true
            }
            return false
        }()
        let nextArtwork: URL? = shouldInheritArtwork ? resolvedArtwork : nil
        guard nextArtist != nil || nextTitle != nil || nextArtwork != nil else { return song }

        let updated = song.withMetadata(title: nextTitle, artist: nextArtist, thumbnailURL: nextArtwork)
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

    func scheduleSeamlessUpgrade(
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
            if !manualRequest && self.isInListenTogetherParty { return }
            guard let upgraded = await upgrader(song) else { return }
            guard !Task.isCancelled,
                  !self.isLocalOnlyMode,
                  (manualRequest || !self.isInListenTogetherParty),
                  !self.isRenegotiatingAudioSession,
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
            let effectiveSong = self.backfillMetadataIfNeeded(for: song, from: upgraded)
            let resumePos = self.clock.currentTime
            let wasPlaying = self.wantsPlayback
            let activeSeamless = self.isPlaying && self.wantsPlayback
            await self.activateAndPlayRemote(
                resolved: upgraded,
                for: effectiveSong,
                startAtSeconds: resumePos > 0.5 ? resumePos : nil,
                notifyStarted: false,
                autoPlay: manualRequest ? wasPlaying : activeSeamless,
                loadGeneration: loadGen,
                seamlessUpgrade: manualRequest ? activeSeamless : true
            )
            if self.trackLoadGeneration == loadGen && self.settings.automixEnabled && !self.isEffectivePurePathActive {
                self.refreshAutomixPlanIfNeeded()
            }
            if self.settings.cacheStreamedAudio && !self.videoDisplayRequested {
                self.scheduleStreamAudioCachingIfEligible(source: upgraded, videoId: song.videoId, loadGeneration: loadGen)
            }
        }
    }

    func scheduleStreamAudioCachingIfEligible(
        source: RemoteAudioSource,
        videoId: String,
        loadGeneration loadGen: UInt64
    ) {
        guard settings.cacheStreamedAudio, !source.url.isFileURL else { return }
        streamCacheTask?.cancel()
        let maxMb = settings.maxStreamAudioCacheMb
        let isUnlimited = settings.streamAudioCacheUnlimited
        streamCacheTask = Task(priority: .utility) { [weak self] in
            if isUnlimited {
                await StreamAudioCache.shared.updateMaxBytes(Int64.max / 2)
            } else {
                await StreamAudioCache.shared.updateMaxMegabytes(maxMb)
            }
            guard !Task.isCancelled else { return }
            _ = await StreamAudioCache.shared.cacheRemoteStreamIfEligible(source: source, videoId: videoId)
            await MainActor.run { [weak self] in
                if let self, self.trackLoadGeneration == loadGen {
                    self.streamCacheTask = nil
                }
            }
        }
    }

    func schedulePreloadNextIfEligible(loadGeneration loadGen: UInt64) {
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

    func activateAndPlayRemote(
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
        remotePlayer.stop()
        teardownEngine()
        usingRemoteTransport = true

        let route = await negotiateAudioSessionForTrack(
            preferredSampleRateHz: resolved.sampleRateHz,
            matchNativeRate: resolved.sampleRateHz != nil,
            preserveRemoteTransport: true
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
        syncDspSettings()
        remotePlayer.load(source: resolved, autoPlay: effectiveAutoPlay, startAtSeconds: startAtSeconds)
        isBuffering = false
        isPlaying = effectiveAutoPlay
        if notifyStarted && effectiveAutoPlay {
            onTrackStarted?(song)
        }
        startClockLoop()
        updateNowPlayingMetadata(refreshLiveClock: startAtSeconds == nil)
    }

}
