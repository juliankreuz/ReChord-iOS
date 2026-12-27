// ReChordPlayerEngine — Sleep Timer, foreground/video/spectrum hooks, pause & resume.
import AVFAudio
import AVFoundation
import Foundation
import Observation
import OSLog
import ReChordCore
import ReChordDSP
import Synchronization

extension ReChordPlayerEngine {
    // MARK: - Sleep Timer Controls

    public func setSleepTimer(_ preset: SleepTimerPreset) {
        sleepTimerTask?.cancel()
        sleepTimerTask = nil
        restoreUnityOutputVolume()
        switch preset {
        case .off:
            sleepTimerEndDate = nil
            sleepTimerEndOfTrack = false
            sleepTimerStopAfterEntryId = nil
            sleepTimerStopAfterTitle = nil
            sleepTimerRemainingSeconds = 0
        case .endOfTrack:
            sleepTimerEndDate = nil
            sleepTimerEndOfTrack = true
            sleepTimerStopAfterEntryId = nil
            sleepTimerStopAfterTitle = nil
            sleepTimerRemainingSeconds = 0
        case .afterQueueEntry(let entryId, let title):
            sleepTimerEndDate = nil
            sleepTimerEndOfTrack = false
            sleepTimerStopAfterEntryId = entryId
            sleepTimerStopAfterTitle = title
            sleepTimerRemainingSeconds = 0
            reconcileStopAfterTrackWithQueue()
        case .minutes(let mins):
            let clampedMins = min(720, max(1, mins))
            let end = Date().addingTimeInterval(TimeInterval(clampedMins * 60))
            sleepTimerEndOfTrack = false
            sleepTimerStopAfterEntryId = nil
            sleepTimerStopAfterTitle = nil
            sleepTimerEndDate = end
            sleepTimerRemainingSeconds = clampedMins * 60
            sleepTimerTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    guard let self, let target = self.sleepTimerEndDate else { return }
                    let remaining = Int(ceil(target.timeIntervalSinceNow))
                    if remaining <= 0 {
                        self.sleepTimerRemainingSeconds = 0
                        self.sleepTimerEndDate = nil
                        await self.finishSleepTimerPlayback()
                        self.sleepTimerTask = nil
                        return
                    }
                    self.sleepTimerRemainingSeconds = remaining
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        }
        refreshAutomixPlanIfNeeded()
    }

    /// Gently fades playback output gain to zero when `settings.sleepTimerFadeOut` is enabled,
    /// then pauses and restores unity gain for the next manual Play.
    internal func finishSleepTimerPlayback() async {
        playbackFadeTask?.cancel()
        playbackFadeTask = nil
        isSleepTimerFadingOut = true
        defer { isSleepTimerFadingOut = false }
        if settings.sleepTimerFadeOut && isPlaying && !isEffectivePurePathActive && !isDirectOutputGraphActive {
            let steps = 20
            let stepDuration = sleepTimerFadeDuration / steps
            for step in 1...steps {
                if Task.isCancelled || !isPlaying {
                    restoreUnityOutputVolume()
                    return
                }
                let gain = Float(steps - step) / Float(steps)
                applyPlaybackOutputVolume(gain)
                do {
                    try await Task.sleep(for: stepDuration)
                } catch {
                    restoreUnityOutputVolume()
                    return
                }
            }
        }
        pauseInternal(fromInterruption: false, skipFade: true)
        restoreUnityOutputVolume()
    }

    func applyPlaybackOutputVolume(_ gain: Float) {
        let clamped = max(0, min(1, gain))
        if !usingRemoteTransport && isDirectOutputGraphActive {
            // Direct outputNode wiring bypasses mainMixerNode completely; keep reported software gain at unity.
            currentAppOutputGain = 1.0
            return
        }
        currentAppOutputGain = clamped
        remotePlayer.setVolume(clamped)
        // Never touch `engine?.mainMixerNode` when wired in direct-to-outputNode mode, because
        // accessing the lazy property instantiates Apple's AVAudioMixerNode on the audio graph.
        if !isDirectOutputGraphActive {
            engine?.mainMixerNode.outputVolume = clamped
        }
    }

    func restoreUnityOutputVolume() {
        applyPlaybackOutputVolume(1.0)
    }

    public func cancelSleepTimer() {
        setSleepTimer(.off)
    }

    public func togglePlayPause() {
        if isPlaying || (wantsPlayback && isBuffering) {
            pause()
        } else {
            resume()
        }
    }

    /// Republishes fresh Now Playing metadata during transient system transitions (e.g. swiping
    /// home or opening Control Center) so Dynamic Island immediately reflects live playback state.
    public func refreshNowPlayingForSystemTransition() {
        guard currentSong != nil else { return }
        updateNowPlayingMetadata()
    }

    /// Updates foreground visibility so background playback keeps bit-perfect audio uninterrupted
    /// while eliminating unnecessary UI timers, spectrum writes, and muted video decoding.
    public func setAppForeground(_ foreground: Bool) {
        guard isAppForeground != foreground else { return }
        isAppForeground = foreground

        if !foreground {
            // Stop hardware video decode immediately when screen locks or app leaves foreground.
            remotePlayer.setVideoVisible(false)
            syncSpectrumCaptureState()
            let keepBackgroundAutomix = isPlaying && isAutomixCurrentlyAllowed && (automixActivePlan != nil || automixLiveStatus != nil)
            if usingRemoteTransport && automixLiveStatus != nil && !keepBackgroundAutomix {
                automixLiveStatus = nil
                restoreUnityOutputVolume()
            }
            if !isPlaying {
                if currentSong != nil {
                    updateNowPlayingMetadata()
                }
                // App is paused in background: release audio hardware & session after a short grace window
                // so quick app-switches preserve Lock Screen / Dynamic Island pause state without holding hardware indefinitely.
                // Never deactivate while a track is actively resolving/prebuffering for playback, or if already idle-suspended.
                if !(wantsPlayback && isBuffering) && !isAudioHardwareSuspendedForIdle {
                    scheduleIdleHardwareRelease(delay: backgroundIdleHardwareReleaseDelay)
                }
            } else {
                // Publish fresh live timing, rate, and artwork before backgrounding so iOS Dynamic Island
                // and Lock Screen take over seamlessly when ReChord is minimized.
                updateNowPlayingMetadata()
                // Reconfigure clock loop to low-power background cadence (0 Hz remote / adaptive local).
                startClockLoop()
            }
        } else {
            remotePlayer.setVideoVisible(videoDisplayRequested)
            syncSpectrumCaptureState()
            if isPlaying {
                cancelIdleHardwareRelease()
                refreshClockImmediately()
                startClockLoop()
            } else if wantsPlayback && isBuffering {
                cancelIdleHardwareRelease()
            } else if idleReleaseTask != nil && !isAudioHardwareSuspendedForIdle {
                // Returning from a quick app-switch while paused: replace the shorter background grace
                // timer with the foreground window so audio hardware isn't dropped immediately upon return.
                scheduleIdleHardwareRelease(delay: idleHardwareReleaseDelay)
            }
        }
    }

    /// Controls lazy attachment of the muted Music Video `AVPlayer` so zero video bandwidth or
    /// hardware decode power is used unless the user is actively watching video in the foreground.
    public func setVideoDisplayActive(_ active: Bool) {
        let changed = videoDisplayRequested != active
        videoDisplayRequested = active
        if changed {
            refreshAutomixPlanIfNeeded()
        }
        let shouldShow = active && isAppForeground
        remotePlayer.setVideoVisible(shouldShow)
        if shouldShow && !usingRemoteTransport {
            remotePlayer.syncVideoToExternalClock(seconds: clock.currentTime, playing: isPlaying, forceSeek: true)
        }
        videoResolveTask?.cancel()
        videoResolveTask = nil
        if shouldShow,
           !remotePlayer.hasPendingVideoSource,
           let song = currentSong,
           song.isYouTubeTrack,
           let resolver = videoStreamResolver {
            let expectedVideoId = song.videoId
            let loadGen = trackLoadGeneration
            videoResolveTask = Task { @MainActor [weak self] in
                guard let resolved = await resolver(song) else { return }
                guard let self,
                      !Task.isCancelled,
                      self.trackLoadGeneration == loadGen,
                      self.currentSong?.videoId == expectedVideoId,
                      self.videoDisplayRequested,
                      self.isAppForeground else { return }
                self.remotePlayer.attachOnDemandVideo(
                    url: resolved.url,
                    headers: resolved.headers,
                    externalSeconds: self.usingRemoteTransport ? nil : self.clock.currentTime,
                    externalPlaying: self.usingRemoteTransport ? nil : self.isPlaying
                )
            }
        }
    }

    /// Enables or disables real-time read-only spectrum & heard-bass capture (disabled in background or when unused).
    public func setSpectrumActive(_ active: Bool) {
        spectrumRequested = active
        syncSpectrumCaptureState()
    }

    func syncSpectrumCaptureState() {
        // Read-only observation never modifies PCM samples, so it stays active even in Pure Path
        // (matching Android PrecisionAudioSink / HeardSpectrum), disabled only in background or when unused.
        let enabled = spectrumRequested && isAppForeground
        renderState.setSpectrumEnabled(enabled)
        remotePlayer.setSpectrumEnabled(enabled)
    }

    func syncOutputLatency() {
        let clampLatency: (TimeInterval?) -> TimeInterval = { raw in
            guard let raw, raw.isFinite, raw > 0 else { return 0 }
            return min(5.0, raw)
        }
        let sessionLatency = clampLatency(sessionSupervisor.currentRoute.outputLatencySeconds)
        let sourceLatency = clampLatency(sourceNode?.outputPresentationLatency)
        let timePitchLatency: TimeInterval = {
            guard let tp = timePitchNode, !tp.bypass else { return 0 }
            return clampLatency(tp.latency)
        }()
        let outputLatency = clampLatency(engine?.outputNode.presentationLatency)
        // `sourceNode.outputPresentationLatency` already includes downstream node & hardware latency;
        // add `timePitchNode.latency` only to `sessionLatency` and `outputLatency` so it is never double-counted.
        let effectiveSeconds = min(
            10.0,
            max(0, max(sessionLatency + timePitchLatency, max(sourceLatency, outputLatency + timePitchLatency)))
        )
        let latencyUs = ReChordSafeMath.safeRoundedInt64(
            effectiveSeconds * 1_000_000.0,
            min: 0,
            max: 10_000_000,
            default: 0
        )
        renderState.setOutputLatencyUs(latencyUs)
    }

    /// Samples the live latency-compensated heard bass loudness `[0...1]` matching Android `HeardSpectrum.bass()`,
    /// or returns `-1` when unheard, stale, paused, or unavailable.
    public func sampleBassEnergy() -> Float {
        guard isPlaying, isAppForeground else {
            return -1
        }
        if usingRemoteTransport {
            return remotePlayer.sampleBassEnergy()
        }
        return renderState.heardBass.readBass(atTimeUs: MachHostClock.nowMicros())
    }

    public func pause() {
        pauseInternal(fromInterruption: false)
    }

    func pauseInternal(fromInterruption: Bool, skipFade: Bool = false) {
        if !fromInterruption {
            wasPlayingBeforeInterruption = false
        }
        let wasAudiblyPlaying = isPlaying
        if wasAudiblyPlaying && usingRemoteTransport && !isAppForeground && remotePlayer.audioPlayer != nil {
            let live = remotePlayer.currentSeconds()
            if live.isFinite && live > 0 {
                clock.currentTime = clock.duration > 0 ? min(clock.duration, live) : live
            }
        }
        wantsPlayback = false
        playbackFadeTask?.cancel()
        playbackFadeTask = nil
        sessionActivationTask?.cancel()
        sessionActivationTask = nil
        autoplayRefillTask?.cancel()
        autoplayRefillTask = nil
        nextAlbumTask?.cancel()
        nextAlbumTask = nil
        if resolveTask != nil {
            resolveTask?.cancel()
            resolveTask = nil
            if let song = currentSong,
               engine == nil,
               remotePlayer.audioPlayer == nil,
               clock.currentTime > 1.0 {
                pendingRestoredStartOffset = (videoId: song.videoId, seconds: clock.currentTime)
            }
        }
        seamlessUpgradeTask?.cancel()
        seamlessUpgradeTask = nil
        isUpgradingQuality = false
        isBuffering = false
        isPlaying = false
        disarmAutomixSecondaryDeck()
        automixVisualState = nil
        if automixLiveStatus != nil {
            automixLiveStatus = nil
            restoreUnityOutputVolume()
        }
        clockTask?.cancel()
        clockTask = nil

        if !fromInterruption && !skipFade && wasAudiblyPlaying && settings.playbackFadeMs > 0 && !isEffectivePurePathActive {
            let fadeDuration = playbackFadeDuration
            let fadeLoadGen = trackLoadGeneration
            let steps = max(6, min(24, settings.playbackFadeMs / 25))
            playbackFadeTask = Task { @MainActor [weak self] in
                guard let self else { return }
                let stepDuration = fadeDuration / steps
                for step in 1...steps {
                    if Task.isCancelled || self.wantsPlayback || self.trackLoadGeneration != fadeLoadGen {
                        return
                    }
                    let gain = Float(steps - step) / Float(steps)
                    self.applyPlaybackOutputVolume(gain)
                    do {
                        try await Task.sleep(for: stepDuration)
                    } catch {
                        return
                    }
                }
                guard !Task.isCancelled, !self.wantsPlayback, self.trackLoadGeneration == fadeLoadGen else { return }
                self.haltActiveTransportForPause()
                self.restoreUnityOutputVolume()
                self.playbackFadeTask = nil
                self.schedulePersistQueue(fromUserMutation: false, immediate: true)
                self.scheduleIdleHardwareRelease(delay: self.isAppForeground ? self.idleHardwareReleaseDelay : self.backgroundIdleHardwareReleaseDelay)
            }
            updateNowPlayingMetadata()
            return
        }

        haltActiveTransportForPause()
        restoreUnityOutputVolume()
        updateNowPlayingMetadata()
        schedulePersistQueue(fromUserMutation: false, immediate: true)
        // Keep USB DAC / AVAudioEngine warm briefly in foreground for pop-free quick resume,
        // then pause engine & deactivate AVAudioSession so iOS and DAC enter low-power sleep.
        scheduleIdleHardwareRelease(delay: isAppForeground ? idleHardwareReleaseDelay : backgroundIdleHardwareReleaseDelay)
    }

    func haltActiveTransportForPause() {
        if usingRemoteTransport {
            remotePlayer.pause()
        } else {
            renderState.setPlaying(false)
            activeProgressiveStream?.suspendDownload()
            activeWebMOpusStream?.suspendDownload()
            remotePlayer.syncVideoToExternalClock(seconds: clock.currentTime, playing: false)
        }
    }

    func beginPlaybackFadeInIfEnabled() {
        playbackFadeTask?.cancel()
        playbackFadeTask = nil
        guard settings.playbackFadeMs > 0 && !isEffectivePurePathActive else {
            restoreUnityOutputVolume()
            return
        }
        let fadeDuration = playbackFadeDuration
        let fadeLoadGen = trackLoadGeneration
        let steps = max(6, min(24, settings.playbackFadeMs / 25))
        applyPlaybackOutputVolume(0.0)
        playbackFadeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let stepDuration = fadeDuration / steps
            for step in 1...steps {
                if Task.isCancelled || !self.isPlaying || self.trackLoadGeneration != fadeLoadGen || self.isSleepTimerFadingOut {
                    return
                }
                let targetGain: Float = (!self.usingRemoteTransport && self.renderState.dualDeck.isActive)
                    ? 1.0
                    : (self.currentAutomixTargetGain(currentTime: self.clock.currentTime, duration: self.clock.duration) ?? 1.0)
                let gain = targetGain * (Float(step) / Float(steps))
                self.applyPlaybackOutputVolume(gain)
                do {
                    try await Task.sleep(for: stepDuration)
                } catch {
                    return
                }
            }
            guard !Task.isCancelled, self.isPlaying, self.trackLoadGeneration == fadeLoadGen, !self.isSleepTimerFadingOut else { return }
            self.playbackFadeTask = nil
            if !self.usingRemoteTransport && self.renderState.dualDeck.isActive {
                self.restoreUnityOutputVolume()
            } else if let automixGain = self.currentAutomixTargetGain(currentTime: self.clock.currentTime, duration: self.clock.duration) {
                self.applyPlaybackOutputVolume(automixGain)
            } else {
                self.restoreUnityOutputVolume()
            }
        }
    }

    public func resume() {
        guard let song = currentSong else { return }
        if isLocalOnlyMode && !Self.isLocallyPlayable(song) {
            purgeOnlineTracksForLocalOnlyMode()
            return
        }
        wasPlayingBeforeInterruption = false
        wantsPlayback = true
        playbackFadeTask?.cancel()
        playbackFadeTask = nil
        cancelIdleHardwareRelease()
        sessionActivationTask?.cancel()
        sessionActivationTask = nil
        routeReconfigureTask?.cancel()
        routeReconfigureTask = nil
        restoreUnityOutputVolume()
        if usingRemoteTransport {
            if remotePlayer.audioPlayer == nil {
                loadAndPlayCurrent()
                return
            }
            isPlaying = true
            if isAudioHardwareSuspendedForIdle || needsEngineReconfigureOnResume {
                let preferredRate = activeFormat.sourceSampleRateHz
                sessionActivationTask = Task { @MainActor [weak self] in
                    guard let self else { return }
                    let route = await self.negotiateAudioSessionForTrack(
                        preferredSampleRateHz: preferredRate,
                        matchNativeRate: preferredRate != nil,
                        forceRateRenegotiation: self.needsEngineReconfigureOnResume,
                        preserveRemoteTransport: true
                    )
                    guard !Task.isCancelled, self.isPlaying, self.usingRemoteTransport else { return }
                    self.isAudioHardwareSuspendedForIdle = false
                    self.needsEngineReconfigureOnResume = false
                    self.updateActiveRouteSnapshot(with: route)
                    self.syncDspSettings()
                    let willFade = self.settings.playbackFade && !self.isEffectivePurePathActive
                    self.beginPlaybackFadeInIfEnabled()
                    self.remotePlayer.play(resetVolume: !willFade)
                    self.startClockLoop()
                    self.updateNowPlayingMetadata()
                }
                return
            }
            let willFade = settings.playbackFade && !isEffectivePurePathActive
            beginPlaybackFadeInIfEnabled()
            remotePlayer.play(resetVolume: !willFade)
            startClockLoop()
            updateNowPlayingMetadata()
            return
        }
        if engine == nil
            && activeLocalMetadata == nil
            && activeProgressiveStream == nil
            && activeWebMOpusStream == nil
            && remotePlayer.audioPlayer == nil {
            needsEngineReconfigureOnResume = false
            needsSeekOnResume = false
            loadAndPlayCurrent()
            return
        }
        isPlaying = true
        if isAudioHardwareSuspendedForIdle || needsEngineReconfigureOnResume || needsSeekOnResume || engine == nil {
            let preferredRate = activeFormat.sourceSampleRateHz
            let forceRenegotiate = needsEngineReconfigureOnResume
            sessionActivationTask = Task { @MainActor [weak self] in
                guard let self else { return }
                let route = await self.negotiateAudioSessionForTrack(
                    preferredSampleRateHz: preferredRate,
                    matchNativeRate: true,
                    forceRateRenegotiation: forceRenegotiate
                )
                guard !Task.isCancelled, self.isPlaying, !self.usingRemoteTransport else { return }
                self.updateActiveRouteSnapshot(with: route)
                self.syncDspSettings()
                let needsRebuild = self.needsEngineReconfigureOnResume
                    || self.engine == nil
                    || self.requestedDirectOutputGraph != self.shouldPreferDirectOutputGraph
                let needsDeferredSeek = self.needsSeekOnResume
                let resumePos = self.clock.currentTime
                self.isAudioHardwareSuspendedForIdle = false
                self.needsEngineReconfigureOnResume = false
                self.needsSeekOnResume = false
                let targetRate = Double(route.hardwareSampleRateHz > 0 ? route.hardwareSampleRateHz : (preferredRate ?? 48_000))
                if needsRebuild || needsDeferredSeek || abs(self.engineSampleRate - targetRate) >= 1.0 {
                    let preferDirect = self.settings.isPurePathEffective(for: route.routeKind)
                    if let progressive = self.activeProgressiveStream {
                        do {
                            let actualRate = try self.ensureEngineConfigured(sampleRate: targetRate, preferDirectOutput: preferDirect)
                            progressive.resumeDownload()
                            self.restartProgressiveDecode(stream: progressive, startOffsetSeconds: resumePos, autoPlay: true)
                            self.updateActiveRouteSnapshot(with: route, verifiedGraphSampleRateHz: Int(actualRate.rounded()))
                            self.updateNowPlayingMetadata()
                        } catch {
                            self.handleDecodeError("Unable to configure audio engine: \(error.localizedDescription)")
                        }
                        return
                    }
                    if let webmOpus = self.activeWebMOpusStream {
                        do {
                            let actualRate = try self.ensureEngineConfigured(sampleRate: targetRate, preferDirectOutput: preferDirect)
                            webmOpus.resumeDownload()
                            self.restartWebMOpusDecode(stream: webmOpus, startOffsetSeconds: resumePos, autoPlay: true)
                            self.updateActiveRouteSnapshot(with: route, verifiedGraphSampleRateHz: Int(actualRate.rounded()))
                            self.updateNowPlayingMetadata()
                        } catch {
                            self.handleDecodeError("Unable to configure audio engine: \(error.localizedDescription)")
                        }
                        return
                    }
                    if let meta = self.activeLocalMetadata, meta.songVideoId == song.videoId {
                        do {
                            let actualRate = try self.ensureEngineConfigured(sampleRate: targetRate, preferDirectOutput: preferDirect)
                            self.restartLocalDecode(metadata: meta, startOffsetSeconds: resumePos, autoPlay: true)
                            self.updateActiveRouteSnapshot(with: route, verifiedGraphSampleRateHz: Int(actualRate.rounded()))
                            self.updateNowPlayingMetadata()
                        } catch {
                            self.handleDecodeError("Unable to configure audio engine: \(error.localizedDescription)")
                        }
                        return
                    }
                    if let url = self.activeLocalPlaybackURL ?? song.localURL {
                        self.startDecoding(url: url, song: song, startOffsetSeconds: resumePos, autoPlay: true)
                        return
                    }
                    if self.engine == nil {
                        self.loadAndPlayCurrent()
                        return
                    }
                }
                self.activeProgressiveStream?.resumeDownload()
                self.activeWebMOpusStream?.resumeDownload()
                self.startEngineIfNeeded()
                guard self.engine?.isRunning == true else {
                    self.isPlaying = false
                    self.wantsPlayback = false
                    self.renderState.setPlaying(false)
                    self.updateNowPlayingMetadata()
                    return
                }
                self.beginPlaybackFadeInIfEnabled()
                self.renderState.setPlaying(true)
                self.remotePlayer.syncVideoToExternalClock(seconds: self.clock.currentTime, playing: true, forceSeek: true)
                self.startClockLoop()
                self.updateNowPlayingMetadata()
            }
            return
        }
        activeProgressiveStream?.resumeDownload()
        activeWebMOpusStream?.resumeDownload()
        startEngineIfNeeded()
        guard engine?.isRunning == true else {
            isPlaying = false
            wantsPlayback = false
            renderState.setPlaying(false)
            updateNowPlayingMetadata()
            return
        }
        beginPlaybackFadeInIfEnabled()
        renderState.setPlaying(true)
        remotePlayer.syncVideoToExternalClock(seconds: clock.currentTime, playing: true, forceSeek: true)
        startClockLoop()
        updateNowPlayingMetadata()
    }

}
