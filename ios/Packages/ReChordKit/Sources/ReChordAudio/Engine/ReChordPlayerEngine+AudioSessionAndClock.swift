// ReChordPlayerEngine — Audio session/USB rate negotiation, observers, fidelity, clock loop & Now Playing.
import AVFAudio
import AVFoundation
import Foundation
import Observation
import OSLog
import ReChordCore
import ReChordDSP
import Synchronization

extension ReChordPlayerEngine {
    /// Negotiates the CoreAudio `AVAudioSession` sample rate for the active track.
    /// Tears down any live `AVAudioEngine` *before* requesting a different sample rate so no active
    /// IOProc pins an external USB DAC to its previous 48 kHz clock.
    func negotiateAudioSessionForTrack(
        preferredSampleRateHz: Int?,
        matchNativeRate: Bool,
        forceRateRenegotiation: Bool = false,
        preserveRemoteTransport: Bool = false
    ) async -> AudioRouteSnapshot {
        let nativeMatchingSetting = settings.nativeSampleRateMatching
        let purePathSetting = settings.purePathBitPerfect
        let autoUsbPurePathSetting = settings.usbDacAutoPurePath
        let matchPolicy: @Sendable (AudioRouteKind) -> Bool = { routeKind in
            guard matchNativeRate, routeKind.supportsNativeClockSwitching else { return false }
            return nativeMatchingSetting || purePathSetting || (autoUsbPurePathSetting && routeKind == .usbDAC)
        }

        var currentRoute = sessionSupervisor.currentRoute
        let wantsRateMatchingAnyRoute = matchNativeRate
            && (nativeMatchingSetting || purePathSetting || autoUsbPurePathSetting)
        if wantsRateMatchingAnyRoute,
           let targetRate = preferredSampleRateHz,
           targetRate >= 8_000 {
            // If audio hardware was previously idle-suspended, tear down any paused AVAudioEngine
            // before re-activating so no stale RemoteIO unit stays alive during cold-start reclocking.
            if engine != nil && isAudioHardwareSuspendedForIdle {
                teardownEngine()
            }
            // If an active engine exists and the cached route looks fixed or unknown, refresh the live
            // CoreAudio route snapshot first so a newly attached USB DAC is never pinned to the
            // previous engine's IOProc even when engineSampleRate happens to match targetRate.
            if engine != nil && !matchPolicy(currentRoute.routeKind) {
                currentRoute = await sessionSupervisor.refreshRouteSnapshotAsync()
                guard !Task.isCancelled else { return currentRoute }
            }
            if matchPolicy(currentRoute.routeKind) {
                let currentHardwareRate = currentRoute.hardwareSampleRateHz
                let currentEngineRate = engineSampleRate.isFinite
                    ? ReChordSafeMath.safeRoundedInt(engineSampleRate, min: 0, max: 2_000_000, default: 0)
                    : 0
                if forceRateRenegotiation
                    || abs(currentHardwareRate - targetRate) >= 1
                    || (engine != nil && abs(currentEngineRate - targetRate) >= 1)
                    || (!preserveRemoteTransport && usingRemoteTransport) {
                    if !preserveRemoteTransport && usingRemoteTransport {
                        remotePlayer.stop()
                        usingRemoteTransport = false
                    }
                    teardownEngine()
                }
            }
        }
        activeSessionRenegotiations += 1
        defer {
            activeSessionRenegotiations = max(0, activeSessionRenegotiations - 1)
            if activeSessionRenegotiations == 0 && pendingRouteSwitchDuringRenegotiation {
                pendingRouteSwitchDuringRenegotiation = false
                if wantsPlayback && (isPlaying || isBuffering) && currentSong != nil {
                    routeReconfigureTask?.cancel()
                    routeReconfigureTask = Task { @MainActor [weak self] in
                        guard let self else { return }
                        await self.reconfigureActiveOutputPipeline(forceRateRenegotiation: true)
                    }
                } else if currentSong != nil {
                    needsEngineReconfigureOnResume = true
                    teardownEngine()
                }
            }
        }
        let route = await sessionSupervisor.activateAsync(
            preferredSampleRateHz: preferredSampleRateHz,
            matchNativeRateForRoute: matchPolicy,
            forceRateRenegotiation: forceRateRenegotiation
        )
        currentRouteSnapshot = route
        // Latch `lastNegotiatedRateKey` once negotiation completes for this route + desired rate so
        // trailing `routeChangeNotification` events from our own session cycle never cause an infinite
        // reconfigure loop on fixed-rate (e.g. 48 kHz-only) USB DACs. Late asynchronous UAC2 clock
        // locks are handled cleanly by `lateHardwareRateLock` in `.routeChanged` and by
        // `handleEngineConfigurationChange`.
        if matchPolicy(route.routeKind), let targetRate = preferredSampleRateHz, targetRate >= 8_000 {
            lastNegotiatedRateKey = RouteRateNegotiationKey(
                routeKind: route.routeKind,
                portName: route.portName,
                desiredSampleRateHz: targetRate
            )
        } else {
            lastNegotiatedRateKey = nil
        }
        return route
    }

    /// Rebuilds the active playback pipeline after a route switch (e.g. USB DAC hot-plug),
    /// engine configuration change, or live Pure Path / sample-rate setting toggle.
    /// Retries up to 2 times with bounded backoff when CoreAudio output start fails transiently
    /// (e.g. locked/backgrounded output reconfiguration, matching Android f8d3c131 resilience).
    func reconfigureActiveOutputPipeline(forceRateRenegotiation: Bool, retryCount: Int = 0) async {
        let loadGen = trackLoadGeneration
        let resumePos = clock.currentTime

        if !isPlaying || !wantsPlayback {
            needsEngineReconfigureOnResume = true
            teardownEngine()
            let route = await sessionSupervisor.refreshRouteSnapshotAsync()
            guard !Task.isCancelled else { return }
            updateActiveRouteSnapshot(with: route)
            syncDspSettings()
            return
        }

        let sourceRate = activeFormat.sourceSampleRateHz
        let currentRouteKind = sessionSupervisor.currentRoute.routeKind != .unknown
            ? sessionSupervisor.currentRoute.routeKind
            : activeFormat.routeKind
        let matchNativeRate = sourceRate != nil && settings.shouldMatchNativeSampleRate(for: currentRouteKind)

        if usingRemoteTransport {
            guard matchNativeRate else {
                let route = await sessionSupervisor.refreshRouteSnapshotAsync()
                guard !Task.isCancelled, trackLoadGeneration == loadGen else { return }
                updateActiveRouteSnapshot(with: route)
                syncDspSettings()
                if isPlaying && wantsPlayback && usingRemoteTransport,
                   (remotePlayer.audioPlayer?.rate ?? 0) == 0 {
                    remotePlayer.play(resetVolume: true)
                }
                return
            }
            remotePlayer.pause()
            let route = await negotiateAudioSessionForTrack(
                preferredSampleRateHz: sourceRate,
                matchNativeRate: true,
                forceRateRenegotiation: forceRateRenegotiation,
                preserveRemoteTransport: true
            )
            guard !Task.isCancelled, trackLoadGeneration == loadGen else { return }
            updateActiveRouteSnapshot(with: route)
            syncDspSettings()
            guard isPlaying && wantsPlayback && usingRemoteTransport else {
                needsEngineReconfigureOnResume = true
                return
            }
            remotePlayer.play(resetVolume: true)
            updateNowPlayingMetadata()
            return
        }

        disarmAutomixSecondaryDeck()
        automixLiveStatus = nil
        automixVisualState = nil
        decodeTask?.cancel()
        decodeTask = nil
        renderState.setPlaying(false)
        teardownEngine()

        let route = await negotiateAudioSessionForTrack(
            preferredSampleRateHz: sourceRate,
            matchNativeRate: sourceRate != nil,
            forceRateRenegotiation: forceRateRenegotiation
        )
        guard !Task.isCancelled, trackLoadGeneration == loadGen else { return }
        guard isPlaying && wantsPlayback else {
            needsEngineReconfigureOnResume = true
            teardownEngine()
            updateActiveRouteSnapshot(with: route)
            syncDspSettings()
            return
        }

        updateActiveRouteSnapshot(with: route)
        syncDspSettings()

        let currentPos = clock.currentTime > 0 ? clock.currentTime : resumePos
        let preferDirect = settings.isPurePathEffective(for: route.routeKind)

        if let progressive = activeProgressiveStream {
            let targetRate = Double(route.hardwareSampleRateHz > 0 ? route.hardwareSampleRateHz : (sourceRate ?? 48_000))
            do {
                let actualRate = try ensureEngineConfigured(
                    sampleRate: targetRate,
                    startImmediately: true,
                    preferDirectOutput: preferDirect
                )
                needsEngineReconfigureOnResume = false
                restoreUnityOutputVolume()
                restartProgressiveDecode(stream: progressive, startOffsetSeconds: currentPos, autoPlay: true)
                updateActiveRouteSnapshot(with: route, verifiedGraphSampleRateHz: Int(actualRate.rounded()))
                updateNowPlayingMetadata()
                return
            } catch {
                Self.logger.error("Failed to reconfigure engine for progressive lossless stream (attempt \(retryCount + 1)): \(error.localizedDescription, privacy: .public)")
                if await retryOutputReconfigureIfEligible(retryCount: retryCount, loadGeneration: loadGen) {
                    return
                }
                needsEngineReconfigureOnResume = true
                handleDecodeError("Unable to reconfigure audio output: \(error.localizedDescription)")
                return
            }
        }
        if let webmOpus = activeWebMOpusStream {
            let targetRate = Double(route.hardwareSampleRateHz > 0 ? route.hardwareSampleRateHz : 48_000)
            do {
                let actualRate = try ensureEngineConfigured(
                    sampleRate: targetRate,
                    startImmediately: true,
                    preferDirectOutput: preferDirect
                )
                needsEngineReconfigureOnResume = false
                restoreUnityOutputVolume()
                restartWebMOpusDecode(stream: webmOpus, startOffsetSeconds: currentPos, autoPlay: true)
                updateActiveRouteSnapshot(with: route, verifiedGraphSampleRateHz: Int(actualRate.rounded()))
                updateNowPlayingMetadata()
                return
            } catch {
                Self.logger.error("Failed to reconfigure engine for WebM/Opus stream (attempt \(retryCount + 1)): \(error.localizedDescription, privacy: .public)")
                if await retryOutputReconfigureIfEligible(retryCount: retryCount, loadGeneration: loadGen) {
                    return
                }
                needsEngineReconfigureOnResume = true
                handleDecodeError("Unable to reconfigure audio output: \(error.localizedDescription)")
                return
            }
        }
        if let meta = activeLocalMetadata, meta.songVideoId == currentSong?.videoId {
            let targetRate = Double(route.hardwareSampleRateHz > 0 ? route.hardwareSampleRateHz : meta.sourceRateInt)
            do {
                let actualRate = try ensureEngineConfigured(
                    sampleRate: targetRate,
                    startImmediately: true,
                    preferDirectOutput: preferDirect
                )
                needsEngineReconfigureOnResume = false
                restoreUnityOutputVolume()
                restartLocalDecode(metadata: meta, startOffsetSeconds: currentPos, autoPlay: true)
                updateActiveRouteSnapshot(with: route, verifiedGraphSampleRateHz: Int(actualRate.rounded()))
                updateNowPlayingMetadata()
                return
            } catch {
                Self.logger.error("Failed to reconfigure engine for local track (attempt \(retryCount + 1)): \(error.localizedDescription, privacy: .public)")
                if await retryOutputReconfigureIfEligible(retryCount: retryCount, loadGeneration: loadGen) {
                    return
                }
                needsEngineReconfigureOnResume = true
                handleDecodeError("Unable to reconfigure audio output: \(error.localizedDescription)")
                return
            }
        }
        if let song = currentSong, let url = activeLocalPlaybackURL ?? song.localURL {
            startDecoding(url: url, song: song, startOffsetSeconds: currentPos, autoPlay: true)
        } else {
            teardownEngine()
            updateActiveRouteSnapshot(with: route)
        }
    }

    private func retryOutputReconfigureIfEligible(retryCount: Int, loadGeneration loadGen: UInt64) async -> Bool {
        guard retryCount < 2, wantsPlayback, isPlaying else { return false }
        // Engine was torn down before reconfigure; mark rebuild required so a pause/resume
        // during the retry backoff never tries to start a nil AVAudioEngine.
        needsEngineReconfigureOnResume = true
        let delayMs: UInt64 = retryCount == 0 ? 250 : 600
        try? await Task.sleep(for: .milliseconds(delayMs))
        guard !Task.isCancelled, trackLoadGeneration == loadGen, wantsPlayback, isPlaying else {
            return true
        }
        await reconfigureActiveOutputPipeline(forceRateRenegotiation: true, retryCount: retryCount + 1)
        return true
    }

    func handleEngineConfigurationChange() {
        // Ignore notifications triggered while we are actively cycling AVAudioSession for a rate switch.
        guard !isRenegotiatingAudioSession else { return }
        let wasPlaying = isPlaying && wantsPlayback
        if !wasPlaying {
            // Defer AVAudioEngine rebuild until resume so route/config churn while paused never wakes hardware.
            needsEngineReconfigureOnResume = true
            teardownEngine()
            Task { @MainActor [weak self] in
                guard let self else { return }
                let route = await self.sessionSupervisor.refreshRouteSnapshotAsync()
                self.updateActiveRouteSnapshot(with: route)
                self.syncDspSettings()
            }
            return
        }
        routeReconfigureTask?.cancel()
        routeReconfigureTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let freshRoute = await self.sessionSupervisor.refreshRouteSnapshotAsync()
            guard !Task.isCancelled else { return }
            let desiredRate = self.activeFormat.sourceSampleRateHz
            let matchRate = desiredRate != nil && self.settings.shouldMatchNativeSampleRate(for: freshRoute.routeKind)
            let rateKey = desiredRate.map {
                RouteRateNegotiationKey(routeKind: freshRoute.routeKind, portName: freshRoute.portName, desiredSampleRateHz: $0)
            }
            let shouldForceRenegotiate = matchRate
                && desiredRate != nil
                && abs(freshRoute.hardwareSampleRateHz - (desiredRate ?? 0)) >= 1
                && rateKey != self.lastNegotiatedRateKey
            await self.reconfigureActiveOutputPipeline(forceRateRenegotiation: shouldForceRenegotiate)
        }
    }

    func setupObservers() {
        sessionSupervisor.onEvent = { [weak self] event in
            self?.handleAudioSessionEvent(event)
        }
        sessionSupervisor.startObserving()
    }

    /// Handles audio session interruption, route-change, and media-services-reset events cleanly.
    internal func handleAudioSessionEvent(_ event: AudioSessionEvent) {
        switch event {
        case .routeChanged(let snapshot, let shouldPause):
            let previousRouteKind = activeFormat.routeKind
            let previousPortName = activeFormat.outputPortName
            let routeSwitched = snapshot.routeKind != previousRouteKind || snapshot.portName != previousPortName

            if shouldPause {
                pauseInternal(fromInterruption: false, skipFade: true)
            }
            let verifiedRateForSameRoute = routeSwitched ? nil : currentVerifiedGraphSampleRateHz
            updateActiveRouteSnapshot(with: snapshot, verifiedGraphSampleRateHz: verifiedRateForSameRoute)
            // Always re-sync DSP immediately when entering/leaving a USB DAC so Auto Pure Path engages or restores EQ.
            syncDspSettings()
            if currentSong != nil {
                updateNowPlayingMetadata()
            }

            if shouldPause {
                if routeSwitched {
                    lastNegotiatedRateKey = nil
                    needsEngineReconfigureOnResume = true
                    teardownEngine()
                }
                return
            }

            if isRenegotiatingAudioSession {
                if routeSwitched {
                    lastNegotiatedRateKey = nil
                    pendingRouteSwitchDuringRenegotiation = true
                }
                return
            }

            let desiredRate = activeFormat.sourceSampleRateHz
            let matchRate = desiredRate != nil && settings.shouldMatchNativeSampleRate(for: snapshot.routeKind)
            let rateKey = desiredRate.map {
                RouteRateNegotiationKey(routeKind: snapshot.routeKind, portName: snapshot.portName, desiredSampleRateHz: $0)
            }
            let configuredGraphRateHz: Int? = (!usingRemoteTransport && engine != nil && engineSampleRate.isFinite && engineSampleRate >= 8_000)
                ? Int(engineSampleRate.rounded())
                : nil
            let effectiveHardwareRate = verifiedRateForSameRoute ?? snapshot.hardwareSampleRateHz
            // Detect a late UAC2 hardware clock lock where CoreAudio finished switching to `desiredRate`
            // after our activation poll window closed, while our configured AVAudioEngine graph is still on the old rate.
            let lateHardwareRateLock = Self.shouldTriggerLateHardwareRateLock(
                routeSwitched: routeSwitched,
                matchRate: matchRate,
                desiredRateHz: desiredRate,
                snapshotRateHz: snapshot.hardwareSampleRateHz,
                configuredGraphRateHz: configuredGraphRateHz
            )
            let rateMismatch = matchRate
                && desiredRate != nil
                && abs(effectiveHardwareRate - (desiredRate ?? 0)) >= 1
                && rateKey != lastNegotiatedRateKey
            let graphMismatch = !usingRemoteTransport && engine != nil && requestedDirectOutputGraph != shouldPreferDirectOutputGraph

            if routeSwitched || rateMismatch || lateHardwareRateLock || graphMismatch {
                if routeSwitched {
                    lastNegotiatedRateKey = nil
                }
                if !isPlaying || !wantsPlayback {
                    needsEngineReconfigureOnResume = true
                    teardownEngine()
                } else if currentSong != nil {
                    let shouldForceRenegotiation = routeSwitched || (rateMismatch && !lateHardwareRateLock)
                    routeReconfigureTask?.cancel()
                    routeReconfigureTask = Task { @MainActor [weak self] in
                        guard let self else { return }
                        await self.reconfigureActiveOutputPipeline(forceRateRenegotiation: shouldForceRenegotiation)
                    }
                }
            }
        case .spatialCapabilitiesChanged(let snapshot):
            let sameRoute = snapshot.routeKind == activeFormat.routeKind && snapshot.portName == activeFormat.outputPortName
            updateActiveRouteSnapshot(
                with: snapshot,
                verifiedGraphSampleRateHz: sameRoute ? currentVerifiedGraphSampleRateHz : nil
            )
            syncDspSettings()
        case .interruptionBegan:
            if isPlaying || wantsPlayback {
                wasPlayingBeforeInterruption = true
            }
            pauseInternal(fromInterruption: true)
            // iOS has already deactivated our AVAudioSession; mark local hardware suspended immediately
            // so manual resume always re-negotiates the session/USB DAC clock and idleReleaseTask cannot
            // spuriously deactivate another app's active audio session.
            cancelIdleHardwareRelease()
            engine?.pause()
            isAudioHardwareSuspendedForIdle = true
        case .interruptionEnded(let shouldResume):
            let shouldAutoResume = shouldResume && wasPlayingBeforeInterruption
            wasPlayingBeforeInterruption = false
            if shouldAutoResume {
                // Force AVAudioSession re-activation even after brief interruptions (< idleHardwareReleaseDelay).
                isAudioHardwareSuspendedForIdle = true
                resume()
            }
        case .mediaServicesReset:
            wasPlayingBeforeInterruption = false
            needsEngineReconfigureOnResume = true
            isAudioHardwareSuspendedForIdle = true
            lastNegotiatedRateKey = nil
            pendingRouteSwitchDuringRenegotiation = false
            decodeTask?.cancel()
            decodeTask = nil
            teardownEngine()
            remotePlayer.stop()
            pauseInternal(fromInterruption: false, skipFade: true)
        case .volumeChanged:
            let route = sessionSupervisor.currentRoute
            let sameRoute = route.routeKind == activeFormat.routeKind && route.portName == activeFormat.outputPortName
            updateActiveRouteSnapshot(
                with: route,
                verifiedGraphSampleRateHz: sameRoute ? currentVerifiedGraphSampleRateHz : nil
            )
        }
    }

    internal static func shouldTriggerLateHardwareRateLock(
        routeSwitched: Bool,
        matchRate: Bool,
        desiredRateHz: Int?,
        snapshotRateHz: Int,
        configuredGraphRateHz: Int?
    ) -> Bool {
        guard !routeSwitched,
              matchRate,
              let desired = desiredRateHz, desired >= 8_000,
              let configured = configuredGraphRateHz, configured >= 8_000 else {
            return false
        }
        return abs(snapshotRateHz - desired) < 1 && abs(configured - desired) >= 1
    }

    private var currentVerifiedGraphSampleRateHz: Int? {
        guard !usingRemoteTransport,
              !isAudioHardwareSuspendedForIdle,
              let engine,
              engine.isRunning else {
            return nil
        }
        let liveRate = engine.outputNode.outputFormat(forBus: 0).sampleRate
        if liveRate.isFinite && liveRate >= 8_000 && liveRate <= 1_536_000 {
            return Int(liveRate.rounded())
        }
        return (engineSampleRate.isFinite && engineSampleRate >= 8_000 && engineSampleRate <= 1_536_000)
            ? Int(engineSampleRate.rounded())
            : nil
    }

    public func updateActiveRouteSnapshot() {
        let route = sessionSupervisor.currentRoute
        let sameRoute = route.routeKind == activeFormat.routeKind && route.portName == activeFormat.outputPortName
        updateActiveRouteSnapshot(
            with: route,
            verifiedGraphSampleRateHz: sameRoute ? currentVerifiedGraphSampleRateHz : nil
        )
    }

    func updateActiveRouteSnapshot(
        with route: AudioRouteSnapshot,
        verifiedGraphSampleRateHz: Int? = nil
    ) {
        currentRouteSnapshot = route
        let reportedOutputRate = verifiedGraphSampleRateHz ?? route.hardwareSampleRateHz
        activeFormat = PlaybackAudioFormat(
            codecName: activeFormat.codecName,
            sourceSampleRateHz: activeFormat.sourceSampleRateHz,
            outputSampleRateHz: reportedOutputRate,
            sourceBitDepth: activeFormat.sourceBitDepth,
            outputBitDepth: activeFormat.outputBitDepth,
            bitrateKbps: activeFormat.bitrateKbps,
            channelCount: activeFormat.channelCount,
            routeKind: route.routeKind,
            outputPortName: route.portName,
            systemOutputVolume: route.systemOutputVolume,
            isDSD: activeFormat.isDSD,
            isDoPActive: activeFormat.isDoPActive,
            isDolbyAtmos: activeFormat.isDolbyAtmos
        )
        syncOutputLatency()
        recomputeFidelity()
    }

    func recomputeFidelity() {
        // AVPlayer bypasses our AVAudioEngine EQ/ReplayGain/AutoMix graph, but still applies playback speed when not in Pure Path.
        let effectivePurePath = isEffectivePurePathActive
        let coreAudioDspBypass = effectivePurePath || usingRemoteTransport
        let speedModified = !effectivePurePath && abs(PlaybackTuning.clampSpeed(settings.playbackSpeed) - 1.0) >= 0.005
        let remoteSpeedActive = usingRemoteTransport && speedModified
        let speedPitchActive = !effectivePurePath && (usingRemoteTransport ? remoteSpeedActive : settings.isPlaybackTuningActive)
        let spatialActive = isSpatialAudioEffectActive
        let dspBypassed = effectivePurePath || (usingRemoteTransport && !remoteSpeedActive && !spatialActive)
        let rgActive = !coreAudioDspBypass
            && activeLoudnessSource != nil
            && abs(activeLoudnessGainDb ?? 0) > 0.001
        let eqActiveForFidelity = !coreAudioDspBypass
            && settings.eqEnabled
            && (!settings.activeEqCurve(for: activeFormat.routeKind).isEffectivelyFlat || abs(settings.eqBalance) >= 0.005)
        let inputs = AudioFidelity.Inputs(
            routeKind: activeFormat.routeKind,
            outputPortName: activeFormat.outputPortName,
            sourceSampleRateHz: activeFormat.sourceSampleRateHz,
            outputSampleRateHz: activeFormat.outputSampleRateHz,
            sourceBitDepth: activeFormat.sourceBitDepth,
            outputBitDepth: activeFormat.outputBitDepth,
            dspBypassed: dspBypassed,
            equalizerActive: eqActiveForFidelity,
            equalizerMode: settings.eqMode,
            spatialActive: spatialActive,
            replayGainActive: rgActive,
            crossfadeOrAutomixActive: !coreAudioDspBypass && (settings.crossfadeSeconds > 0 || settings.automixEnabled),
            playbackRateModified: speedModified,
            speedPitchActive: speedPitchActive,
            isDSD: activeFormat.isDSD,
            isDoPActive: activeFormat.isDoPActive,
            systemOutputVolume: activeFormat.systemOutputVolume,
            inAppSoftwareVolume: currentAppOutputGain,
            directOutputGraphActive: !usingRemoteTransport && isDirectOutputGraphActive,
            purePathRequested: effectivePurePath,
            isMqa: currentSong?.isMqa ?? false,
            mqaOriginalSampleRateHz: currentSong?.mqaOriginalSampleRateHz
        )
        fidelityAssessment = AudioFidelity.assess(inputs)
    }

    func scheduleIdleHardwareRelease(delay: Duration) {
        idleReleaseTask?.cancel()
        idleReleaseTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            guard let self, !self.isPlaying, !(self.wantsPlayback && self.isBuffering), !Task.isCancelled else { return }
            self.engine?.pause()
            self.sessionSupervisor.deactivate()
            self.isAudioHardwareSuspendedForIdle = true
        }
    }

    func cancelIdleHardwareRelease() {
        idleReleaseTask?.cancel()
        idleReleaseTask = nil
    }

    func refreshClockImmediately() {
        if usingRemoteTransport {
            let dur = remotePlayer.durationSeconds()
            handleMeasuredDurationUpdate(dur)
            clock.currentTime = remotePlayer.currentSeconds()
        } else {
            let snap = renderState.playbackSnapshot()
            let elapsed = max(0, snap.seconds)
            clock.currentTime = clock.duration > 0 ? min(clock.duration, elapsed) : elapsed
        }
    }

    func startClockLoop() {
        clockTask?.cancel()
        clockTask = nil
        guard isPlaying else { return }

        // Power optimization: remote AVPlayer fires .AVPlayerItemDidPlayToEndTime natively and
        // MPNowPlayingInfoCenter extrapolates Lock Screen time automatically — 0 Hz polling in background
        // unless AutoMix is actively armed for an upcoming transition!
        if usingRemoteTransport && !isAppForeground && !(isAutomixCurrentlyAllowed && (automixActivePlan != nil || automixLiveStatus != nil)) {
            return
        }

        clockTask = Task { @MainActor [weak self] in
            var tickCount: UInt64 = 0
            while !Task.isCancelled {
                guard let self, self.isPlaying else { return }
                tickCount &+= 1
                if self.usingRemoteTransport {
                    let allowBackgroundAutomix = self.isAutomixCurrentlyAllowed
                        && (self.automixActivePlan != nil || self.automixLiveStatus != nil)
                    if !self.isAppForeground && !allowBackgroundAutomix { return }
                    let dur = self.remotePlayer.durationSeconds()
                    self.handleMeasuredDurationUpdate(dur)
                    let nextTime = self.remotePlayer.currentSeconds()
                    if abs(nextTime - self.clock.currentTime) >= 0.02 {
                        self.clock.currentTime = nextTime
                    }
                    if self.isAppForeground && self.videoDisplayRequested && (tickCount % 5 == 0) {
                        self.remotePlayer.syncVideoDriftIfNeeded()
                    }
                    self.updateAutomixClockTick(currentTime: self.clock.currentTime, duration: self.clock.duration)
                    guard !Task.isCancelled, self.isPlaying else { return }
                    if self.isAppForeground {
                        try? await Task.sleep(for: .milliseconds(100))
                    } else {
                        let sleepMs: Int
                        if self.automixLiveStatus != nil {
                            sleepMs = 150
                        } else if let mixOut = self.automixActivePlan?.outgoingMixOutSeconds, mixOut > 0 {
                            let untilMixOut = max(0, mixOut - self.clock.currentTime)
                            if untilMixOut > 12.0 {
                                sleepMs = Int(min(5_000.0, max(1_000.0, (untilMixOut - 8.0) * 1_000.0)))
                            } else {
                                sleepMs = 200
                            }
                        } else {
                            sleepMs = 2_000
                        }
                        try? await Task.sleep(for: .milliseconds(sleepMs))
                    }
                } else {
                    let snap = self.renderState.playbackSnapshot()
                    if snap.isPlaying {
                        let elapsed = max(0, snap.seconds)
                        let nextTime = self.clock.duration > 0 ? min(self.clock.duration, elapsed) : elapsed
                        if abs(nextTime - self.clock.currentTime) >= 0.02 {
                            self.clock.currentTime = nextTime
                        }
                        if self.isAppForeground && self.videoDisplayRequested && (tickCount % 5 == 0) {
                            self.remotePlayer.syncVideoToExternalClock(seconds: self.clock.currentTime, playing: true)
                        }
                        if snap.reachedEnd {
                            self.skipNext(manual: false)
                            return
                        }
                        self.updateAutomixClockTick(currentTime: self.clock.currentTime, duration: self.clock.duration)
                        guard !Task.isCancelled, self.isPlaying else { return }
                    }
                    if self.isAppForeground {
                        try? await Task.sleep(for: .milliseconds(100))
                    } else {
                        // Adaptive low-power background polling for local/bit-perfect tracks:
                        // wakes at 1 Hz mid-track and tightens to 150-250 ms near mix-out or track end.
                        let speedScale = max(0.5, Double(self.effectivePlaybackSpeed))
                        let endRemaining = max(0, self.clock.duration - self.clock.currentTime) / speedScale
                        let sleepMs: Int
                        if self.automixLiveStatus != nil {
                            sleepMs = 150
                        } else if let mixOut = self.automixActivePlan?.outgoingMixOutSeconds, mixOut > 0 {
                            let untilMixOut = max(0, mixOut - self.clock.currentTime) / speedScale
                            let effectiveRemaining = min(endRemaining, untilMixOut)
                            sleepMs = Int(min(1_000.0, max(200.0, effectiveRemaining * 500.0)))
                        } else {
                            sleepMs = Int(min(1_000.0, max(250.0, endRemaining * 500.0)))
                        }
                        try? await Task.sleep(for: .milliseconds(sleepMs))
                    }
                }
            }
        }
    }

    private func refreshLivePlayheadIfPlaying() {
        guard currentSong != nil && isPlaying && !isBuffering else { return }
        if usingRemoteTransport {
            if remotePlayer.audioPlayer != nil {
                let live = remotePlayer.currentSeconds()
                if live.isFinite && live > 0 {
                    clock.currentTime = clock.duration > 0 ? min(clock.duration, live) : live
                }
            }
        } else {
            let snap = renderState.playbackSnapshot()
            if snap.isPlaying {
                let elapsed = max(0, snap.seconds)
                clock.currentTime = clock.duration > 0 ? min(clock.duration, elapsed) : elapsed
            }
        }
    }

    func updateNowPlayingMetadata(refreshLiveClock: Bool = true) {
        let song = currentSong
        // Refresh live playhead before publishing Now Playing metadata so background route switches,
        // Pure Path toggles, or speed changes never rewind Lock Screen elapsed time to a stale foreground value.
        // Callers performing an explicit seek pass `refreshLiveClock: false` so an in-flight async AVPlayer.seek
        // cannot overwrite `clock.currentTime` with the pre-seek position.
        if refreshLiveClock {
            refreshLivePlayheadIfPlaying()
        }
        let activeRate = Double(effectivePlaybackSpeed)
        nowPlayingBridge.updateNowPlaying(
            song: song,
            elapsedSeconds: clock.currentTime,
            durationSeconds: clock.duration,
            isPlaying: isPlaying,
            playbackRate: activeRate
        )
        guard let song else {
            nowPlayingArtworkTask?.cancel()
            nowPlayingArtworkTask = nil
            cachedNowPlayingArtworkSongId = nil
            return
        }
        guard cachedNowPlayingArtworkSongId != song.videoId,
              let provider = artworkDataProvider else {
            return
        }
        cachedNowPlayingArtworkSongId = song.videoId
        nowPlayingArtworkTask?.cancel()
        let songSnapshot = song
        nowPlayingArtworkTask = Task { @MainActor [weak self] in
            let data = await provider(songSnapshot)
            guard let self, !Task.isCancelled, self.currentSong?.videoId == songSnapshot.videoId else { return }
            if let data {
                self.refreshLivePlayheadIfPlaying()
                self.nowPlayingBridge.updateNowPlaying(
                    song: self.currentSong ?? songSnapshot,
                    elapsedSeconds: self.clock.currentTime,
                    durationSeconds: self.clock.duration,
                    isPlaying: self.isPlaying,
                    playbackRate: Double(self.effectivePlaybackSpeed),
                    artworkData: data
                )
            } else {
                // Allow retry on next metadata refresh if artwork was still loading.
                if self.cachedNowPlayingArtworkSongId == songSnapshot.videoId {
                    self.cachedNowPlayingArtworkSongId = nil
                }
            }
        }
    }

    func releaseSecurityScopedResource() {
        if let url = activeSecurityScopedURL {
            url.stopAccessingSecurityScopedResource()
            activeSecurityScopedURL = nil
        }
    }
}
