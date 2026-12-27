// ReChordPlayerEngine — Progressive lossless & WebM/Opus stream activation and decode restarts.
import AVFAudio
import AVFoundation
import Foundation
import Observation
import OSLog
import ReChordCore
import ReChordDSP
import Synchronization

extension ReChordPlayerEngine {
    func activateAndPlayProgressiveLossless(
        resolved: RemoteAudioSource,
        for song: Song,
        startAtSeconds: Double?,
        notifyStarted: Bool,
        autoPlay: Bool,
        loadGeneration: UInt64? = nil,
        seamlessUpgrade: Bool = false
    ) async {
        // For non-upgrade loads, immediately silence any outgoing stream before buffering the new track.
        // For Seamless Quality Upgrade, keep the live stream playing until the candidate stream prepares cleanly!
        let stream = ProgressiveLosslessStream(
            url: resolved.url,
            headers: resolved.headers,
            codecName: resolved.codecName
        )
        if !seamlessUpgrade {
            remotePlayer.stop()
            activeProgressiveStream?.cancel()
            activeProgressiveStream = stream
            activeWebMOpusStream?.cancel()
            activeWebMOpusStream = nil
            activeLocalPlaybackURL = nil
            activeLocalMetadata = nil
            decodeTask?.cancel()
            decodeTask = nil
            isBuffering = true
        }

        do {
            let info = try await stream.prepare()
            if Task.isCancelled
                || currentSong?.videoId != song.videoId
                || (!seamlessUpgrade && activeProgressiveStream !== stream)
                || (seamlessUpgrade && (!isPlaying || !wantsPlayback))
                || (loadGeneration != nil && trackLoadGeneration != loadGeneration) {
                stream.cancel()
                return
            }

            // Capture fresh playback position & play intent and stop any previous 48 kHz transport
            // *before* negotiating the USB DAC hardware clock so CoreAudio UAC2 is free to switch rates.
            let swapOffsetSeconds: Double
            let effectiveAutoPlay: Bool
            if seamlessUpgrade {
                swapOffsetSeconds = clock.currentTime
                effectiveAutoPlay = isPlaying && wantsPlayback
                remotePlayer.stop()
                activeProgressiveStream?.cancel()
                activeProgressiveStream = stream
                activeWebMOpusStream?.cancel()
                activeWebMOpusStream = nil
                activeLocalPlaybackURL = nil
                activeLocalMetadata = nil
                decodeTask?.cancel()
                decodeTask = nil
            } else {
                swapOffsetSeconds = startAtSeconds ?? 0
                effectiveAutoPlay = autoPlay && wantsPlayback
            }

            let matchNativeRate = true
            let route = await negotiateAudioSessionForTrack(
                preferredSampleRateHz: info.sampleRateHz,
                matchNativeRate: matchNativeRate
            )
            if Task.isCancelled
                || currentSong?.videoId != song.videoId
                || activeProgressiveStream !== stream
                || (seamlessUpgrade && (!isPlaying || !wantsPlayback))
                || (loadGeneration != nil && trackLoadGeneration != loadGeneration) {
                stream.cancel()
                return
            }

            let targetGraphRate = Double(route.hardwareSampleRateHz > 0 ? route.hardwareSampleRateHz : info.sampleRateHz)
            let preferDirect = settings.isPurePathEffective(for: route.routeKind)
            let actualGraphRate = try ensureEngineConfigured(
                sampleRate: targetGraphRate,
                startImmediately: effectiveAutoPlay,
                preferDirectOutput: preferDirect
            )
            restoreUnityOutputVolume()

            let rawTrackDuration = info.durationSeconds ?? song.durationSeconds ?? 0
            let trackDuration = ReChordSafeMath.clampedFinite(rawTrackDuration, min: 0, max: 86_400.0 * 7, default: 0)
            let startOffset = ReChordSafeMath.clampedFinite(swapOffsetSeconds, min: 0, max: max(trackDuration, 86_400.0 * 7), default: 0)
            let totalOutputFrames = ReChordSafeMath.safeRoundedInt64(trackDuration * actualGraphRate, min: 0, default: 0)
            let startOutputFrame = ReChordSafeMath.safeRoundedInt64(startOffset * actualGraphRate, min: 0, default: 0)
            let generation = renderState.configureTrack(
                sampleRate: actualGraphRate,
                startFrame: startOutputFrame,
                totalFrames: totalOutputFrames
            )
            timePitchNode?.reset()

            usingRemoteTransport = false
            currentRouteSnapshot = route
            activeStreamSourceKind = resolved.sourceKind
            activeStreamSourceName = resolved.sourceName
            activeFormat = PlaybackAudioFormat(
                codecName: info.codecName,
                sourceSampleRateHz: info.sampleRateHz,
                outputSampleRateHz: Int(actualGraphRate.rounded()),
                sourceBitDepth: info.isLossless ? info.bitDepth : nil,
                outputBitDepth: 32,
                bitrateKbps: resolved.bitrateKbps > 0 ? resolved.bitrateKbps : nil,
                channelCount: info.channelCount,
                routeKind: route.routeKind,
                outputPortName: route.portName,
                systemOutputVolume: route.systemOutputVolume,
                isDSD: info.codecName.uppercased() == "DSD",
                isDoPActive: false,
                isDolbyAtmos: info.isDolbyAtmos
            )

            clock.duration = trackDuration
            clock.currentTime = startOffset
            syncDspSettings()
            recomputeFidelity()

            decodeTask = Self.makeProgressiveDecodeTask(
                stream: stream,
                startOffset: startOffset,
                targetGraphRate: actualGraphRate,
                generation: generation,
                renderState: renderState,
                onDurationUpdated: { [weak self] measuredDuration in
                    Task { @MainActor [weak self] in
                        let safeMeasured = ReChordSafeMath.clampedFinite(measuredDuration, min: 0, max: 86_400.0 * 7, default: 0)
                        guard let self, self.activeProgressiveStream === stream, safeMeasured > 0 else { return }
                        self.handleMeasuredDurationUpdate(safeMeasured)
                    }
                },
                onError: { [weak self] errorMessage in
                    Task { @MainActor [weak self] in
                        guard let self, self.activeProgressiveStream === stream else { return }
                        self.handleDecodeError(errorMessage)
                    }
                }
            )

            if effectiveAutoPlay {
                startEngineIfNeeded()
            } else {
                stream.suspendDownload()
            }
            isBuffering = false
            isPlaying = effectiveAutoPlay
            renderState.setPlaying(effectiveAutoPlay)
            if notifyStarted && effectiveAutoPlay {
                onTrackStarted?(song)
            }
            startClockLoop()
            updateNowPlayingMetadata()
        } catch {
            stream.cancel()
            // If a background seamless upgrade failed before swap, keep the live stream playing undisturbed.
            if seamlessUpgrade && activeProgressiveStream !== stream {
                Self.logger.warning("Seamless quality upgrade failed before swap (keeping active stream): \(error.localizedDescription, privacy: .public)")
                return
            }
            if Task.isCancelled || currentSong?.videoId != song.videoId || (loadGeneration != nil && trackLoadGeneration != loadGeneration) {
                return
            }
            Self.logger.error("Progressive lossless playback failed (\(resolved.codecName, privacy: .public)): \(error.localizedDescription, privacy: .public)")
            if activeProgressiveStream === stream {
                activeProgressiveStream = nil
            }
            // Fall back cleanly to YouTube if a Qobuz or addon lossless stream failed to open/download.
            if (resolved.sourceKind == .addon || resolved.sourceKind == .qobuz),
               !hasAttemptedFallbackForCurrentTrack,
               song.sourceKind == .youtube,
               let fallbackResolver = remoteFallbackStreamResolver {
                hasAttemptedFallbackForCurrentTrack = true
                do {
                    let fallback = try await fallbackResolver(song)
                    if Task.isCancelled || currentSong?.videoId != song.videoId || (loadGeneration != nil && trackLoadGeneration != loadGeneration) { return }
                    await activateAndPlayRemote(
                        resolved: fallback,
                        for: song,
                        startAtSeconds: startAtSeconds,
                        notifyStarted: notifyStarted,
                        autoPlay: autoPlay,
                        loadGeneration: loadGeneration
                    )
                    return
                } catch {
                    if Task.isCancelled { return }
                }
            }
            isBuffering = false
            isPlaying = false
            renderState.setPlaying(false)
            lastError = error.localizedDescription
            updateNowPlayingMetadata()
        }
    }

    func restartProgressiveDecode(
        stream: ProgressiveLosslessStream,
        startOffsetSeconds: Double,
        autoPlay: Bool
    ) {
        decodeTask?.cancel()
        decodeTask = nil
        stream.wakeReaders()
        let targetGraphRate = engineSampleRate > 0 ? engineSampleRate : 48_000
        let safeDuration = ReChordSafeMath.clampedFinite(clock.duration, min: 0, max: 86_400.0 * 7, default: 0)
        let safeOffset = ReChordSafeMath.clampedFinite(startOffsetSeconds, min: 0, max: 86_400.0 * 7, default: 0)
        let totalOutputFrames = ReChordSafeMath.safeRoundedInt64(safeDuration * targetGraphRate, min: 0, default: 0)
        let startOutputFrame = ReChordSafeMath.safeRoundedInt64(safeOffset * targetGraphRate, min: 0, default: 0)
        let generation = renderState.configureTrack(
            sampleRate: targetGraphRate,
            startFrame: startOutputFrame,
            totalFrames: totalOutputFrames
        )
        timePitchNode?.reset()
        decodeTask = Self.makeProgressiveDecodeTask(
            stream: stream,
            startOffset: safeOffset,
            targetGraphRate: targetGraphRate,
            generation: generation,
            renderState: renderState,
            onDurationUpdated: nil,
            onError: { [weak self] errorMessage in
                Task { @MainActor [weak self] in
                    guard let self, self.activeProgressiveStream === stream else { return }
                    self.handleDecodeError(errorMessage)
                }
            }
        )
        if autoPlay {
            startEngineIfNeeded()
        }
        isPlaying = autoPlay
        renderState.setPlaying(autoPlay)
        startClockLoop()
    }

    func activateAndPlayProgressiveWebMOpus(
        resolved: RemoteAudioSource,
        for song: Song,
        startAtSeconds: Double?,
        notifyStarted: Bool,
        autoPlay: Bool,
        loadGeneration: UInt64? = nil,
        seamlessUpgrade: Bool = false
    ) async {
        if resolved.url.isFileURL, activeSecurityScopedURL != resolved.url {
            releaseSecurityScopedResource()
            if resolved.url.startAccessingSecurityScopedResource() {
                activeSecurityScopedURL = resolved.url
            }
        }
        let stream = ProgressiveWebMOpusStream(
            url: resolved.url,
            headers: resolved.headers
        )
        if !seamlessUpgrade {
            remotePlayer.stop()
            activeProgressiveStream?.cancel()
            activeProgressiveStream = nil
            activeWebMOpusStream?.cancel()
            activeWebMOpusStream = stream
            activeLocalPlaybackURL = nil
            activeLocalMetadata = nil
            decodeTask?.cancel()
            decodeTask = nil
            isBuffering = true
        }

        do {
            let info = try await stream.prepare()
            if Task.isCancelled
                || currentSong?.videoId != song.videoId
                || (!seamlessUpgrade && activeWebMOpusStream !== stream)
                || (seamlessUpgrade && (!isPlaying || !wantsPlayback))
                || (loadGeneration != nil && trackLoadGeneration != loadGeneration) {
                stream.cancel()
                if resolved.url.isFileURL, activeSecurityScopedURL == resolved.url {
                    releaseSecurityScopedResource()
                }
                return
            }

            // Preflight AudioToolbox Opus decoder before committing so any unsupported environment
            // falls back cleanly to MP4/AAC without disrupting a live stream during seamless upgrades.
            _ = try CoreAudioOpusDecoder(inputChannels: info.channelCount, outputSampleRate: Double(info.sampleRateHz))

            let swapOffsetSeconds: Double
            let effectiveAutoPlay: Bool
            if seamlessUpgrade {
                swapOffsetSeconds = clock.currentTime
                effectiveAutoPlay = isPlaying && wantsPlayback
                remotePlayer.stop()
                activeProgressiveStream?.cancel()
                activeProgressiveStream = nil
                activeWebMOpusStream?.cancel()
                activeWebMOpusStream = stream
                activeLocalPlaybackURL = nil
                activeLocalMetadata = nil
                decodeTask?.cancel()
                decodeTask = nil
            } else {
                swapOffsetSeconds = startAtSeconds ?? 0
                effectiveAutoPlay = autoPlay && wantsPlayback
            }

            let matchNativeRate = true
            let route = await negotiateAudioSessionForTrack(
                preferredSampleRateHz: info.sampleRateHz,
                matchNativeRate: matchNativeRate
            )
            if Task.isCancelled
                || currentSong?.videoId != song.videoId
                || activeWebMOpusStream !== stream
                || (seamlessUpgrade && (!isPlaying || !wantsPlayback))
                || (loadGeneration != nil && trackLoadGeneration != loadGeneration) {
                stream.cancel()
                if resolved.url.isFileURL, activeSecurityScopedURL == resolved.url {
                    releaseSecurityScopedResource()
                }
                return
            }

            let targetGraphRate = Double(route.hardwareSampleRateHz > 0 ? route.hardwareSampleRateHz : info.sampleRateHz)
            if abs(targetGraphRate - Double(info.sampleRateHz)) >= 1.0 {
                _ = try CoreAudioOpusDecoder(inputChannels: info.channelCount, outputSampleRate: targetGraphRate)
            }

            let preferDirect = settings.isPurePathEffective(for: route.routeKind)
            let actualGraphRate = try ensureEngineConfigured(
                sampleRate: targetGraphRate,
                startImmediately: effectiveAutoPlay,
                preferDirectOutput: preferDirect
            )
            restoreUnityOutputVolume()

            let rawDuration = info.durationSeconds ?? song.durationSeconds ?? 0
            let trackDuration = ReChordSafeMath.clampedFinite(rawDuration, min: 0, max: 86_400.0 * 7, default: 0)
            let startOffset = ReChordSafeMath.clampedFinite(
                swapOffsetSeconds,
                min: 0,
                max: trackDuration > 0 ? trackDuration : 86_400.0 * 7,
                default: 0
            )
            let totalOutputFrames = ReChordSafeMath.safeRoundedInt64(trackDuration * actualGraphRate, min: 0, default: 0)
            let startOutputFrame = ReChordSafeMath.safeRoundedInt64(startOffset * actualGraphRate, min: 0, default: 0)
            let generation = renderState.configureTrack(
                sampleRate: actualGraphRate,
                startFrame: startOutputFrame,
                totalFrames: totalOutputFrames
            )
            timePitchNode?.reset()

            usingRemoteTransport = false
            activeStreamSourceKind = resolved.sourceKind
            activeStreamSourceName = resolved.sourceName
            activeFormat = PlaybackAudioFormat(
                codecName: "OPUS",
                sourceSampleRateHz: info.sampleRateHz,
                outputSampleRateHz: Int(actualGraphRate.rounded()),
                sourceBitDepth: nil,
                outputBitDepth: 32,
                bitrateKbps: resolved.bitrateKbps > 0 ? resolved.bitrateKbps : nil,
                channelCount: info.channelCount,
                routeKind: route.routeKind,
                outputPortName: route.portName,
                systemOutputVolume: route.systemOutputVolume,
                isDSD: false,
                isDoPActive: false,
                isDolbyAtmos: false
            )

            clock.duration = trackDuration
            clock.currentTime = startOffset
            syncDspSettings()
            recomputeFidelity()

            decodeTask = Self.makeWebMOpusDecodeTask(
                stream: stream,
                startOffset: startOffset,
                targetGraphRate: actualGraphRate,
                generation: generation,
                renderState: renderState,
                onDurationUpdated: { [weak self] measuredDuration in
                    Task { @MainActor [weak self] in
                        let safeMeasured = ReChordSafeMath.clampedFinite(measuredDuration, min: 0, max: 86_400.0 * 7, default: 0)
                        guard let self, self.activeWebMOpusStream === stream, safeMeasured > 0 else { return }
                        self.handleMeasuredDurationUpdate(safeMeasured)
                    }
                },
                onError: { [weak self] errorMessage in
                    Task { @MainActor [weak self] in
                        guard let self, self.activeWebMOpusStream === stream else { return }
                        self.handleDecodeError(errorMessage)
                    }
                }
            )

            if let videoURL = resolved.videoURL {
                remotePlayer.attachOnDemandVideo(
                    url: videoURL,
                    headers: resolved.videoHeaders ?? [:],
                    externalSeconds: startOffset,
                    externalPlaying: effectiveAutoPlay
                )
            }

            if effectiveAutoPlay {
                startEngineIfNeeded()
            } else {
                stream.suspendDownload()
            }
            isBuffering = false
            isPlaying = effectiveAutoPlay
            renderState.setPlaying(effectiveAutoPlay)
            if notifyStarted && effectiveAutoPlay {
                onTrackStarted?(song)
            }
            startClockLoop()
            updateNowPlayingMetadata()
        } catch {
            stream.cancel()
            if resolved.url.isFileURL, activeSecurityScopedURL == resolved.url {
                releaseSecurityScopedResource()
            }
            if seamlessUpgrade && activeWebMOpusStream !== stream {
                Self.logger.warning("Seamless Opus upgrade failed before swap: \(error.localizedDescription, privacy: .public)")
                return
            }
            if Task.isCancelled || currentSong?.videoId != song.videoId || (loadGeneration != nil && trackLoadGeneration != loadGeneration) {
                return
            }
            Self.logger.error("WebM Opus playback failed: \(error.localizedDescription, privacy: .public)")
            if activeWebMOpusStream === stream {
                activeWebMOpusStream = nil
            }
            if !hasAttemptedFallbackForCurrentTrack,
               !isLocalOnlyMode,
               song.sourceKind == .youtube,
               let fallbackResolver = remoteMP4FallbackStreamResolver ?? remoteFallbackStreamResolver {
                hasAttemptedFallbackForCurrentTrack = true
                do {
                    let fallback = try await fallbackResolver(song)
                    if Task.isCancelled || currentSong?.videoId != song.videoId || (loadGeneration != nil && trackLoadGeneration != loadGeneration) { return }
                    await activateAndPlayRemote(
                        resolved: fallback,
                        for: song,
                        startAtSeconds: startAtSeconds,
                        notifyStarted: notifyStarted,
                        autoPlay: autoPlay,
                        loadGeneration: loadGeneration
                    )
                    return
                } catch {
                    if Task.isCancelled { return }
                }
            }
            isBuffering = false
            isPlaying = false
            renderState.setPlaying(false)
            lastError = error.localizedDescription
            updateNowPlayingMetadata()
        }
    }

    func restartWebMOpusDecode(
        stream: ProgressiveWebMOpusStream,
        startOffsetSeconds: Double,
        autoPlay: Bool
    ) {
        decodeTask?.cancel()
        decodeTask = nil
        stream.wakeReaders()
        let targetGraphRate = engineSampleRate > 0 ? engineSampleRate : 48_000
        let safeDuration = ReChordSafeMath.clampedFinite(clock.duration, min: 0, max: 86_400.0 * 7, default: 0)
        let safeOffset = ReChordSafeMath.clampedFinite(startOffsetSeconds, min: 0, max: 86_400.0 * 7, default: 0)
        let totalOutputFrames = ReChordSafeMath.safeRoundedInt64(safeDuration * targetGraphRate, min: 0, default: 0)
        let startOutputFrame = ReChordSafeMath.safeRoundedInt64(safeOffset * targetGraphRate, min: 0, default: 0)
        let generation = renderState.configureTrack(
            sampleRate: targetGraphRate,
            startFrame: startOutputFrame,
            totalFrames: totalOutputFrames
        )
        timePitchNode?.reset()
        decodeTask = Self.makeWebMOpusDecodeTask(
            stream: stream,
            startOffset: safeOffset,
            targetGraphRate: targetGraphRate,
            generation: generation,
            renderState: renderState,
            onDurationUpdated: nil,
            onError: { [weak self] errorMessage in
                Task { @MainActor [weak self] in
                    guard let self, self.activeWebMOpusStream === stream else { return }
                    self.handleDecodeError(errorMessage)
                }
            }
        )
        if autoPlay {
            startEngineIfNeeded()
        }
        isPlaying = autoPlay
        renderState.setPlaying(autoPlay)
        startClockLoop()
    }

}
