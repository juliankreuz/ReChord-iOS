// ReChordPlayerEngine — Stop, skipNext/autoplay, skipPrevious, seek, DSP & routing sync.
import AVFAudio
import AVFoundation
import Foundation
import Observation
import OSLog
import ReChordCore
import ReChordDSP
import Synchronization

extension ReChordPlayerEngine {
    public func stop() {
        wasPlayingBeforeInterruption = false
        needsEngineReconfigureOnResume = false
        needsSeekOnResume = false
        wantsPlayback = false
        trackLoadGeneration &+= 1
        cancelIdleHardwareRelease()
        sessionActivationTask?.cancel()
        sessionActivationTask = nil
        routeReconfigureTask?.cancel()
        routeReconfigureTask = nil
        pendingRouteSwitchDuringRenegotiation = false
        lastNegotiatedRateKey = nil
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
        nowPlayingArtworkTask?.cancel()
        nowPlayingArtworkTask = nil
        automixTask?.cancel()
        automixTask = nil
        disarmAutomixSecondaryDeck()
        automixLiveStatus = nil
        automixVisualState = nil
        automixMixViewModel = nil
        automixPendingStartOffsetSongId = nil
        automixPendingStartOffsetSeconds = 0
        pendingRestoredStartOffset = nil
        upcomingAutomixSummary = nil
        isAnalyzingAutomix = false
        automixActivePlan = nil
        automixActiveWindow = nil
        automixTransitionTriggeredForSongId = nil
        resetAutomixArmRetries()
        sleepTimerEndOfTrack = false
        sleepTimerStopAfterEntryId = nil
        sleepTimerStopAfterTitle = nil
        cachedNowPlayingArtworkSongId = nil
        hasAttemptedFallbackForCurrentTrack = false
        isUpgradingQuality = false
        isBuffering = false
        activeStreamSourceKind = nil
        activeStreamSourceName = nil
        activeProgressiveStream?.cancel()
        activeProgressiveStream = nil
        activeWebMOpusStream?.cancel()
        activeWebMOpusStream = nil
        activeLocalPlaybackURL = nil
        activeLocalMetadata = nil
        decodeTask?.cancel()
        decodeTask = nil
        clockTask?.cancel()
        clockTask = nil
        isPlaying = false
        usingRemoteTransport = false
        remotePlayer.stop()
        renderState.setPlaying(false)
        spectrumRequested = false
        syncSpectrumCaptureState()
        renderState.ring.reset()
        teardownEngine()
        restoreUnityOutputVolume()
        sessionSupervisor.deactivate()
        isAudioHardwareSuspendedForIdle = true
        releaseSecurityScopedResource()
        clock.reset(duration: 0)
        nowPlayingBridge.updateNowPlaying(song: nil, elapsedSeconds: 0, durationSeconds: 0, isPlaying: false)
    }

    public func skipNext(manual: Bool = true) {
        if manual {
            automixPendingStartOffsetSongId = nil
            automixPendingStartOffsetSeconds = 0
            cancelAutomixVisualForScrub()
        }
        if !manual, let finished = currentSong {
            onNaturalTrackEnded?(finished, clock.currentTime, clock.duration)
        }
        let shouldStopForEntry = sleepTimerStopAfterEntryId != nil && sleepTimerStopAfterEntryId == currentSong?.id
        if !manual && (sleepTimerEndOfTrack || shouldStopForEntry) {
            clearPendingAutomixStartOffset()
            sleepTimerEndOfTrack = false
            sleepTimerStopAfterEntryId = nil
            sleepTimerStopAfterTitle = nil
            pause()
            return
        }
        if let nextIdx = queue.nextIndex(manual: manual) {
            pendingRestoredStartOffset = nil
            queue.currentIndex = nextIdx
            reconcileStopAfterTrackWithQueue()
            schedulePersistQueue()
            loadAndPlayCurrent()
            return
        }
        // End of album / queue: if Continue Next Album is enabled on natural track end, advance to the next album.
        if !manual,
           settings.continueNextAlbum,
           queue.repeatMode == .off,
           let seed = currentSong,
           let provider = nextAlbumProvider {
            nextAlbumTask?.cancel()
            let seedId = seed.videoId
            let loadGen = trackLoadGeneration
            isBuffering = true
            isPlaying = false
            wantsPlayback = true
            decodeTask?.cancel()
            decodeTask = nil
            renderState.setPlaying(false)
            activeProgressiveStream?.suspendDownload()
            activeWebMOpusStream?.suspendDownload()
            remotePlayer.stop()
            clockTask?.cancel()
            clockTask = nil
            nextAlbumTask = Task { @MainActor [weak self] in
                let nextSongs = await provider(seed)
                guard let self, !Task.isCancelled else { return }
                self.nextAlbumTask = nil
                guard self.trackLoadGeneration == loadGen, self.currentSong?.videoId == seedId else { return }
                let allowedNext = self.isLocalOnlyMode
                    ? nextSongs.filter { Self.isLocallyPlayable($0) }
                    : nextSongs
                if !allowedNext.isEmpty {
                    self.playCollection(allowedNext, startIndex: 0, shuffle: false)
                    return
                }
                self.attemptAutoplayOrPauseAfterEnd(seed: seed)
            }
            return
        }
        if let seed = currentSong {
            attemptAutoplayOrPauseAfterEnd(seed: seed)
            return
        }
        pause()
    }

    func attemptAutoplayOrPauseAfterEnd(seed: Song) {
        // End of queue: if Autoplay is enabled (`!dontRepeatSongs`), extend with music-only RDAMVM tracks.
        if !isLocalOnlyMode,
           !settings.dontRepeatSongs,
           seed.isYouTubeTrack || seed.sourceKind == .jiosaavn || seed.sourceKind == .addon || seed.sourceKind == .qobuz,
           let refill = autoplayRefillProvider {
            autoplayRefillTask?.cancel()
            let existing = queue.items
            let seedId = seed.videoId
            isBuffering = true
            isPlaying = false
            wantsPlayback = true
            // Silence BOTH AVPlayer and CoreAudio decode paths while fetching Autoplay additions.
            decodeTask?.cancel()
            decodeTask = nil
            renderState.setPlaying(false)
            activeProgressiveStream?.suspendDownload()
            activeWebMOpusStream?.suspendDownload()
            remotePlayer.stop()
            clockTask?.cancel()
            clockTask = nil
            autoplayRefillTask = Task { @MainActor [weak self] in
                let additions = await refill(seed, existing)
                guard let self, !Task.isCancelled, !self.isLocalOnlyMode else { return }
                self.autoplayRefillTask = nil
                guard self.currentSong?.videoId == seedId else { return }
                guard !additions.isEmpty else {
                    self.isBuffering = false
                    self.wantsPlayback = false
                    self.pause()
                    return
                }
                let previousCount = self.queue.items.count
                self.queue = QueueEngine.appendAutoplay(additions, in: self.queue)
                if self.queue.items.indices.contains(previousCount) {
                    self.queue.currentIndex = previousCount
                    self.schedulePersistQueue(fromUserMutation: false)
                    self.loadAndPlayCurrent()
                } else {
                    self.isBuffering = false
                    self.pause()
                }
            }
            return
        }
        isBuffering = false
        wantsPlayback = false
        pause()
    }

    public func skipPrevious() {
        automixPendingStartOffsetSongId = nil
        automixPendingStartOffsetSeconds = 0
        cancelAutomixVisualForScrub()
        if clock.currentTime > 3.0 {
            seek(to: 0)
            return
        }
        guard let prevIdx = queue.previousIndex() else {
            seek(to: 0)
            return
        }
        pendingRestoredStartOffset = nil
        queue.currentIndex = prevIdx
        reconcileStopAfterTrackWithQueue()
        schedulePersistQueue()
        loadAndPlayCurrent()
    }

    public func seek(to seconds: Double) {
        guard let song = currentSong, seconds.isFinite else { return }
        nextAlbumTask?.cancel()
        nextAlbumTask = nil
        let safeDuration = ReChordSafeMath.clampedFinite(clock.duration, min: 0, max: 86_400.0 * 7, default: 0)
        let upper = safeDuration > 0 ? safeDuration : min(max(0, seconds), 86_400.0 * 7)
        let clamped = ReChordSafeMath.clampedFinite(seconds, min: 0, max: upper, default: 0)
        clock.currentTime = clamped
        onSeekCompleted?(clamped)
        // Seeking cancels any in-flight AutoMix blend and re-arms the track pair (Android #140 parity).
        automixTransitionTriggeredForSongId = nil
        automixActiveWindow = nil
        automixPendingStartOffsetSongId = nil
        automixPendingStartOffsetSeconds = 0
        resetAutomixArmRetries()
        let hadLiveAutomix = automixLiveStatus != nil || automixVisualState != nil
        cancelAutomixVisualForScrub()
        if hadLiveAutomix {
            automixLiveStatus = nil
            if !isSleepTimerFadingOut && playbackFadeTask == nil {
                restoreUnityOutputVolume()
            }
        }
        if isAutomixCurrentlyAllowed && automixActivePlan == nil {
            refreshAutomixPlanIfNeeded()
        }
        if usingRemoteTransport && remotePlayer.audioPlayer != nil {
            remotePlayer.seek(to: clamped)
            updateNowPlayingMetadata(refreshLiveClock: false)
            schedulePersistQueue(fromUserMutation: false)
            return
        }
        // If this track was restored on cold start and has not yet loaded any transport/engine,
        // update the pending restored start offset without waking hardware or setting `needsSeekOnResume`.
        if !isPlaying,
           engine == nil,
           activeLocalMetadata == nil,
           activeProgressiveStream == nil,
           activeWebMOpusStream == nil,
           remotePlayer.audioPlayer == nil {
            pendingRestoredStartOffset = (clamped > 0.05 || resolveTask != nil) ? (videoId: song.videoId, seconds: clamped) : nil
            updateNowPlayingMetadata(refreshLiveClock: false)
            schedulePersistQueue(fromUserMutation: false)
            return
        }
        // Never wake AVAudioEngine against a deactivated AVAudioSession when seeking while paused & idle-suspended.
        if !isPlaying && (isAudioHardwareSuspendedForIdle || needsEngineReconfigureOnResume || engine == nil) {
            decodeTask?.cancel()
            decodeTask = nil
            renderState.setPlaying(false)
            needsSeekOnResume = true
            remotePlayer.syncVideoToExternalClock(seconds: clamped, playing: false, forceSeek: true)
            updateNowPlayingMetadata(refreshLiveClock: false)
            schedulePersistQueue(fromUserMutation: false)
            return
        }
        if let progressive = activeProgressiveStream {
            if isPlaying { progressive.resumeDownload() }
            restartProgressiveDecode(stream: progressive, startOffsetSeconds: clamped, autoPlay: isPlaying)
            remotePlayer.syncVideoToExternalClock(seconds: clamped, playing: isPlaying, forceSeek: true)
            updateNowPlayingMetadata(refreshLiveClock: false)
            schedulePersistQueue(fromUserMutation: false)
            return
        }
        if let webmOpus = activeWebMOpusStream {
            if isPlaying { webmOpus.resumeDownload() }
            restartWebMOpusDecode(stream: webmOpus, startOffsetSeconds: clamped, autoPlay: isPlaying)
            remotePlayer.syncVideoToExternalClock(seconds: clamped, playing: isPlaying, forceSeek: true)
            updateNowPlayingMetadata(refreshLiveClock: false)
            schedulePersistQueue(fromUserMutation: false)
            return
        }
        if let meta = activeLocalMetadata, meta.songVideoId == song.videoId {
            restartLocalDecode(metadata: meta, startOffsetSeconds: clamped, autoPlay: isPlaying)
            updateNowPlayingMetadata(refreshLiveClock: false)
            schedulePersistQueue(fromUserMutation: false)
            return
        }
        guard let url = activeLocalPlaybackURL ?? song.localURL else { return }
        startDecoding(url: url, song: song, startOffsetSeconds: clamped, autoPlay: isPlaying)
        updateNowPlayingMetadata(refreshLiveClock: false)
        schedulePersistQueue(fromUserMutation: false)
    }

    /// Syncs EQ, Pure Path (global or USB DAC Auto Pure Path), Skip Silence, ReplayGain, and Loudness Normalization settings atomically.
    public func syncDspSettings() {
        let bypass = isEffectivePurePathActive
        if bypass {
            let hadVolumeEffect = playbackFadeTask != nil || automixLiveStatus != nil || automixVisualState != nil
            playbackFadeTask?.cancel()
            playbackFadeTask = nil
            automixTask?.cancel()
            automixTask = nil
            disarmAutomixSecondaryDeck()
            isAnalyzingAutomix = false
            automixActivePlan = nil
            automixActiveWindow = nil
            automixLiveStatus = nil
            automixVisualState = nil
            automixMixViewModel = nil
            upcomingAutomixSummary = nil
            if hadVolumeEffect {
                restoreUnityOutputVolume()
            }
        } else if isAutomixCurrentlyAllowed && automixActivePlan == nil && currentSong != nil {
            refreshAutomixPlanIfNeeded()
        }
        renderState.setSkipSilenceEnabled(settings.skipSilence && !bypass)
        let rgEnabled = settings.replayGainEnabled && settings.replayGainMode != .off
        let curve = settings.eqEnabled && !bypass ? settings.activeEqCurve(for: activeFormat.routeKind) : .flat
        let isAlbumContext: Bool = {
            guard !queue.isShuffled,
                  let song = currentSong,
                  let album = song.albumName?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !album.isEmpty,
                  let currentIdx = queue.currentIndex,
                  queue.items.indices.contains(currentIdx) else {
                return false
            }
            let prevMatches: Bool = {
                let idx = currentIdx - 1
                guard queue.items.indices.contains(idx),
                      let other = queue.items[idx].albumName?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
                return other.caseInsensitiveCompare(album) == .orderedSame
            }()
            let nextMatches: Bool = {
                let idx = currentIdx + 1
                guard queue.items.indices.contains(idx),
                      let other = queue.items[idx].albumName?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
                return other.caseInsensitiveCompare(album) == .orderedSame
            }()
            return prevMatches || nextMatches
        }()
        let rgInfo: (db: Float, source: String?) = {
            guard !bypass else { return (0, nil) }
            if rgEnabled {
                let baseGain: (db: Float, label: String)?
                switch settings.replayGainMode {
                case .off:
                    baseGain = nil
                case .track:
                    if let trackDb = currentSong?.replayGainTrackDb {
                        baseGain = (trackDb, "ReplayGain Track")
                    } else if let albumDb = currentSong?.replayGainAlbumDb {
                        baseGain = (albumDb, "ReplayGain Album")
                    } else {
                        baseGain = nil
                    }
                case .album:
                    if let albumDb = currentSong?.replayGainAlbumDb {
                        baseGain = (albumDb, "ReplayGain Album")
                    } else if let trackDb = currentSong?.replayGainTrackDb {
                        baseGain = (trackDb, "ReplayGain Track")
                    } else {
                        baseGain = nil
                    }
                case .smart:
                    if isAlbumContext {
                        if let albumDb = currentSong?.replayGainAlbumDb {
                            baseGain = (albumDb, "ReplayGain Album")
                        } else if let trackDb = currentSong?.replayGainTrackDb {
                            baseGain = (trackDb, "ReplayGain Track")
                        } else {
                            baseGain = nil
                        }
                    } else {
                        if let trackDb = currentSong?.replayGainTrackDb {
                            baseGain = (trackDb, "ReplayGain Track")
                        } else if let albumDb = currentSong?.replayGainAlbumDb {
                            baseGain = (albumDb, "ReplayGain Album")
                        } else {
                            baseGain = nil
                        }
                    }
                }
                if let baseGain {
                    var adjusted = baseGain.db + Float(settings.replayGainPreampDb)
                    if settings.replayGainPreventClipping {
                        adjusted = min(adjusted, 0.0)
                    }
                    adjusted = max(-24.0, min(12.0, adjusted))
                    return (adjusted, baseGain.label)
                }
                return (0, nil)
            }
            let skipNormForSpeaker = settings.loudnessOffOnSpeaker && activeFormat.routeKind == .speaker
            if settings.audioNormalization,
               !skipNormForSpeaker,
               let normDb = currentSong?.replayGainTrackDb ?? currentSong?.replayGainAlbumDb {
                let clamped = max(-15.0, min(3.0, normDb))
                return (clamped, "Loudness Normalization")
            }
            return (0, nil)
        }()
        let effectiveBalance = (settings.eqEnabled && !bypass) ? settings.eqBalance : 0
        let hasBalanceTrim = abs(effectiveBalance) >= 0.005
        let eqOn = !bypass && ((settings.eqEnabled && (!curve.isEffectivelyFlat || hasBalanceTrim)) || rgInfo.source != nil)
        let rgDb = rgInfo.db
        activeLoudnessGainDb = rgInfo.source != nil ? Double(rgDb) : nil
        activeLoudnessSource = rgInfo.source
        renderState.eq.apply(
            enabled: eqOn,
            curve: curve,
            replayGainDb: rgDb,
            limiterEnabled: settings.eqLimiterEnabled,
            balance: effectiveBalance
        )
        let spatialOn = !bypass && settings.spatialAudio && !activeFormat.isSpatialDolbyAtmos
        renderState.spatial.setEnabled(spatialOn)
        remotePlayer.setPurePathActive(bypass)
        remotePlayer.setSpatialAudioEnabled(spatialOn)
        applyPlaybackTuningToNodes()
        syncOutputLatency()
        syncSpectrumCaptureState()
        if !isAutomixCurrentlyAllowed {
            clearPendingAutomixStartOffset()
            if automixSecondaryArmedSongId != nil || renderState.dualDeck.isActive {
                disarmAutomixSecondaryDeck()
            }
            if automixVisualState != nil {
                automixVisualState = nil
            }
        }
        recomputeFidelity()
    }

    /// Applies playback Speed, Pitch, and Concert Tuning (A4=432 Hz / C5=528 Hz) immediately to
    /// CoreAudio (`AVAudioUnitTimePitch`), `AVPlayer` (`defaultRate`/`rate`), Lock Screen metadata, and fidelity.
    public func applyPlaybackTuning() {
        applyPlaybackTuningToNodes()
        syncOutputLatency()
        recomputeFidelity()
        if currentSong != nil {
            updateNowPlayingMetadata()
        }
    }

    internal func applyPlaybackTuningToNodes() {
        let bypass = isEffectivePurePathActive
        let speed = effectivePlaybackSpeed
        let pitchCents = effectivePlaybackPitchCents
        let tpActive = !bypass && settings.isPlaybackTuningActive
        if let tp = timePitchNode {
            let wasBypassed = tp.bypass
            tp.rate = tpActive ? speed : 1.0
            tp.pitch = tpActive ? pitchCents : 0.0
            tp.bypass = !tpActive
            if wasBypassed != tp.bypass {
                tp.reset()
            }
        }
        remotePlayer.setPlaybackSpeed(speed)
    }

    /// Applies changes to Pure Path, Auto Pure Path on USB DAC, or Native USB DAC Rate Matching immediately:
    /// syncs DSP bypass right away and, when a track is actively playing, renegotiates the CoreAudio hardware
    /// sample rate and direct-to-outputNode graph cleanly without requiring a manual track restart.
    public func applyOutputRoutingSettings() {
        lastNegotiatedRateKey = nil
        syncDspSettings()
        if currentSong != nil {
            updateNowPlayingMetadata()
        }
        let desiredGraphDirect = shouldPreferDirectOutputGraph
        let desiredRate = activeFormat.sourceSampleRateHz
        let matchRate = settings.shouldMatchNativeSampleRate(for: activeFormat.routeKind)
        let rateMismatch: Bool = {
            guard matchRate, let src = desiredRate, src >= 8_000 else { return false }
            let out = activeFormat.outputSampleRateHz ?? sessionSupervisor.currentRoute.hardwareSampleRateHz
            return abs(out - src) >= 1
        }()
        let graphMismatch = !usingRemoteTransport && engine != nil && requestedDirectOutputGraph != desiredGraphDirect

        guard currentSong != nil else { return }
        if !isPlaying || !wantsPlayback {
            if rateMismatch || graphMismatch {
                needsEngineReconfigureOnResume = true
                teardownEngine()
            }
            return
        }
        guard rateMismatch || graphMismatch else { return }
        routeReconfigureTask?.cancel()
        routeReconfigureTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.reconfigureActiveOutputPipeline(forceRateRenegotiation: rateMismatch)
        }
    }

}
