// ReChordPlayerEngine — Local decode, AVAudioEngine graph setup & nonisolated render/decode factories.
import AVFAudio
import AVFoundation
import Foundation
import Observation
import OSLog
import ReChordCore
import ReChordDSP
import Synchronization

extension ReChordPlayerEngine {
    func startDecoding(url: URL, song: Song, startOffsetSeconds: Double, autoPlay: Bool, notifyStarted: Bool? = nil) {
        let shouldNotifyStarted = notifyStarted ?? (startOffsetSeconds == 0)
        sessionActivationTask?.cancel()
        sessionActivationTask = nil
        decodeTask?.cancel()
        decodeTask = nil
        activeProgressiveStream?.cancel()
        activeProgressiveStream = nil
        activeWebMOpusStream?.cancel()
        activeWebMOpusStream = nil
        activeLocalPlaybackURL = url
        activeLocalMetadata = nil
        isBuffering = true
        renderState.setPlaying(false)
        restoreUnityOutputVolume()
        if activeSecurityScopedURL != url {
            releaseSecurityScopedResource()
            if url.startAccessingSecurityScopedResource() {
                activeSecurityScopedURL = url
            }
        }

        let loadGen = trackLoadGeneration
        let matchNativeRate = true
        let songSnapshot = song

        sessionActivationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                // Probe format and open AVAudioFile off @MainActor so disk I/O never stalls the UI thread.
                let metadata = try await Task.detached(priority: .userInitiated) { () throws -> ActiveLocalTrackMetadata in
                    let file = try AVAudioFile(forReading: url)
                    let fileFormat = file.processingFormat
                    let rawFileSampleRate = fileFormat.sampleRate
                    guard rawFileSampleRate.isFinite, rawFileSampleRate >= 8_000, rawFileSampleRate <= 1_536_000 else {
                        throw NSError(domain: "ReChordPlayerEngine", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid audio sample rate."])
                    }
                    let fileSampleRate = rawFileSampleRate
                    let sourceRateInt = ReChordSafeMath.safeRoundedInt(fileSampleRate, min: 8_000, max: 1_536_000, default: 48_000)
                    let probed = StreamFormatProbe.probe(fileURL: url)
                    let asbd = file.fileFormat.streamDescription.pointee
                    let detectedCodec: String = {
                        if let p = probed?.codecName { return p }
                        switch asbd.mFormatID {
                        case kAudioFormatFLAC: return "FLAC"
                        case kAudioFormatAppleLossless: return "ALAC"
                        case kAudioFormatLinearPCM: return url.pathExtension.lowercased().hasPrefix("aif") ? "AIFF" : "WAV"
                        case kAudioFormatMPEGLayer3: return "MP3"
                        case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2: return "AAC"
                        case kAudioFormatOpus: return "OPUS"
                        case kAudioFormatEnhancedAC3: return "EAC3"
                        default: return songSnapshot.codecName ?? url.pathExtension.uppercased()
                        }
                    }()
                    let isLosslessDetected = probed?.isLossless ?? ["flac", "alac", "wav", "aiff", "pcm", "dsd"].contains {
                        detectedCodec.lowercased().contains($0)
                    }
                    let fileBitDepth: Int? = {
                        guard isLosslessDetected else { return nil }
                        if let pb = probed?.bitDepth, pb > 0 { return pb }
                        if let d = file.fileFormat.settings[AVLinearPCMBitDepthKey] as? Int, d > 0 { return d }
                        if asbd.mBitsPerChannel > 0 { return Int(asbd.mBitsPerChannel) }
                        return songSnapshot.bitDepth ?? 16
                    }()
                    let channelCount = Int(fileFormat.channelCount)
                    let fileLength = file.length
                    let cueStart = ReChordSafeMath.clampedFinite(songSnapshot.cueStartSeconds ?? 0, min: 0, max: 86_400.0 * 7, default: 0)
                    let fileDuration = max(0, Double(fileLength) / fileSampleRate)
                    let cueEndClean: Double? = {
                        guard let end = songSnapshot.cueEndSeconds, end.isFinite, end > cueStart else { return nil }
                        return min(end, fileDuration)
                    }()
                    let trackDuration: Double = {
                        if let end = cueEndClean {
                            return max(0, end - cueStart)
                        }
                        return max(0, fileDuration - cueStart)
                    }()
                    return ActiveLocalTrackMetadata(
                        url: url,
                        songVideoId: songSnapshot.videoId,
                        fileSampleRate: fileSampleRate,
                        sourceRateInt: sourceRateInt,
                        fileLength: fileLength,
                        detectedCodec: detectedCodec,
                        fileBitDepth: fileBitDepth,
                        channelCount: channelCount,
                        isDolbyAtmos: (probed?.isDolbyAtmos ?? false) || asbd.mFormatID == kAudioFormatEnhancedAC3,
                        cueStart: cueStart,
                        cueEnd: cueEndClean,
                        trackDuration: trackDuration
                    )
                }.value

                guard !Task.isCancelled, self.trackLoadGeneration == loadGen, self.currentSong?.videoId == songSnapshot.videoId else {
                    if self.activeLocalPlaybackURL == url && self.trackLoadGeneration != loadGen {
                        self.releaseSecurityScopedResource()
                    }
                    return
                }

                // Negotiate CoreAudio hardware sample rate off the main thread (native bit-exact USB DAC switching)
                let route = await self.negotiateAudioSessionForTrack(
                    preferredSampleRateHz: metadata.sourceRateInt,
                    matchNativeRate: matchNativeRate
                )
                guard !Task.isCancelled, self.trackLoadGeneration == loadGen, self.currentSong?.videoId == songSnapshot.videoId else {
                    return
                }

                let effectiveAutoPlay = autoPlay && self.wantsPlayback
                let preferDirect = self.settings.isPurePathEffective(for: route.routeKind)
                // Route local Dolby Atmos & multichannel (>2ch) files through AVPlayer when not forced to
                // stereo Pure Path so iOS decodes native Atmos objects & Apple Spatial Audio (AirPods / speakers).
                if (metadata.isDolbyAtmos || metadata.channelCount > 2) && !preferDirect {
                    let localSource = RemoteAudioSource(
                        url: url,
                        codecName: metadata.detectedCodec,
                        bitrateKbps: songSnapshot.bitrateKbps ?? 0,
                        sampleRateHz: metadata.sourceRateInt,
                        bitDepth: metadata.fileBitDepth,
                        sourceKind: songSnapshot.sourceKind
                    )
                    await self.activateAndPlayRemote(
                        resolved: localSource,
                        for: songSnapshot,
                        startAtSeconds: startOffsetSeconds > 0 ? startOffsetSeconds : nil,
                        notifyStarted: effectiveAutoPlay && shouldNotifyStarted,
                        autoPlay: effectiveAutoPlay,
                        loadGeneration: loadGen
                    )
                    return
                }
                let targetGraphRate = Double(route.hardwareSampleRateHz > 0 ? route.hardwareSampleRateHz : metadata.sourceRateInt)
                let actualGraphRate = try self.ensureEngineConfigured(
                    sampleRate: targetGraphRate,
                    startImmediately: effectiveAutoPlay,
                    preferDirectOutput: preferDirect
                )
                self.restoreUnityOutputVolume()

                self.currentRouteSnapshot = route
                self.activeLocalMetadata = metadata
                self.activeFormat = PlaybackAudioFormat(
                    codecName: metadata.detectedCodec,
                    sourceSampleRateHz: metadata.sourceRateInt,
                    outputSampleRateHz: Int(actualGraphRate.rounded()),
                    sourceBitDepth: metadata.fileBitDepth,
                    outputBitDepth: 32,
                    bitrateKbps: songSnapshot.bitrateKbps,
                    channelCount: metadata.channelCount,
                    routeKind: route.routeKind,
                    outputPortName: route.portName,
                    systemOutputVolume: route.systemOutputVolume,
                    isDSD: metadata.detectedCodec.uppercased() == "DSD",
                    isDoPActive: false,
                    isDolbyAtmos: metadata.isDolbyAtmos
                )

                self.syncDspSettings()
                self.handleMeasuredDurationUpdate(metadata.trackDuration)
                self.restartLocalDecode(
                    metadata: metadata,
                    startOffsetSeconds: startOffsetSeconds,
                    autoPlay: effectiveAutoPlay
                )
                self.isBuffering = false
                if effectiveAutoPlay && shouldNotifyStarted {
                    self.onTrackStarted?(songSnapshot)
                }
                self.updateNowPlayingMetadata()
            } catch {
                guard !Task.isCancelled, self.trackLoadGeneration == loadGen else { return }
                // Some local Dolby Atmos / E-AC-3 containers (.m4a / .mp4 / .ec3) cannot be opened by
                // AVAudioFile; fall back seamlessly to AVPlayer so iOS decodes native Dolby Atmos.
                let ext = url.pathExtension.lowercased()
                let fallbackProbe = StreamFormatProbe.probe(fileURL: url)
                let shouldTryAVPlayerFallback = (fallbackProbe?.isDolbyAtmos == true)
                    || ext == "ec3" || ext == "eac3" || ext == "ac3" || ext == "mp4" || ext == "m4a"
                if shouldTryAVPlayerFallback {
                    let effectiveAutoPlay = autoPlay && self.wantsPlayback
                    let fallbackSource = RemoteAudioSource(
                        url: url,
                        codecName: fallbackProbe?.codecName ?? (ext == "ec3" || ext == "eac3" ? "EAC3" : songSnapshot.codecName ?? ext.uppercased()),
                        bitrateKbps: songSnapshot.bitrateKbps ?? 0,
                        sampleRateHz: fallbackProbe?.sampleRateHz ?? songSnapshot.sampleRateHz,
                        bitDepth: fallbackProbe?.bitDepth ?? songSnapshot.bitDepth,
                        sourceKind: songSnapshot.sourceKind
                    )
                    await self.activateAndPlayRemote(
                        resolved: fallbackSource,
                        for: songSnapshot,
                        startAtSeconds: startOffsetSeconds > 0 ? startOffsetSeconds : nil,
                        notifyStarted: effectiveAutoPlay && shouldNotifyStarted,
                        autoPlay: effectiveAutoPlay,
                        loadGeneration: loadGen
                    )
                    return
                }
                self.releaseSecurityScopedResource()
                self.activeLocalMetadata = nil
                self.isBuffering = false
                self.isPlaying = false
                self.renderState.setPlaying(false)
                self.lastError = "Unable to open audio file: \(error.localizedDescription)"
                self.updateNowPlayingMetadata()
            }
        }
    }

    /// Lightweight seek/reconfigure path for local files using cached metadata (zero synchronous main-thread I/O).
    func restartLocalDecode(
        metadata: ActiveLocalTrackMetadata,
        startOffsetSeconds: Double,
        autoPlay: Bool
    ) {
        decodeTask?.cancel()
        decodeTask = nil
        let targetGraphRate = engineSampleRate > 0 ? engineSampleRate : Double(metadata.sourceRateInt)
        let safeOffset = ReChordSafeMath.clampedFinite(startOffsetSeconds, min: 0, max: metadata.trackDuration, default: 0)
        let startSecondsInFile = metadata.cueStart + safeOffset
        let startFrameInFile = AVAudioFramePosition(
            ReChordSafeMath.safeRoundedInt64(startSecondsInFile * metadata.fileSampleRate, min: 0, max: metadata.fileLength, default: 0)
        )
        let endFrameInFile: AVAudioFramePosition = {
            if let cueEnd = metadata.cueEnd {
                let endPos = AVAudioFramePosition(
                    ReChordSafeMath.safeRoundedInt64(cueEnd * metadata.fileSampleRate, min: 0, max: metadata.fileLength, default: metadata.fileLength)
                )
                return min(metadata.fileLength, endPos)
            }
            return metadata.fileLength
        }()

        let totalOutputFrames = ReChordSafeMath.safeRoundedInt64(metadata.trackDuration * targetGraphRate, min: 0, default: 0)
        let startOutputFrame = ReChordSafeMath.safeRoundedInt64(safeOffset * targetGraphRate, min: 0, default: 0)
        let generation = renderState.configureTrack(
            sampleRate: targetGraphRate,
            startFrame: startOutputFrame,
            totalFrames: totalOutputFrames
        )
        timePitchNode?.reset()

        clock.currentTime = safeOffset
        syncDspSettings()
        recomputeFidelity()

        let expectedVideoId = metadata.songVideoId
        decodeTask = Self.makeLocalDecodeTask(
            url: metadata.url,
            startFrame: startFrameInFile,
            endFrame: endFrameInFile,
            targetGraphRate: targetGraphRate,
            generation: generation,
            renderState: renderState,
            onError: { [weak self] errorMessage in
                Task { @MainActor [weak self] in
                    guard let self, self.currentSong?.videoId == expectedVideoId else { return }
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

    func handleDecodeError(_ message: String) {
        playbackFadeTask?.cancel()
        playbackFadeTask = nil
        restoreUnityOutputVolume()
        isBuffering = false
        isPlaying = false
        wantsPlayback = false
        renderState.setPlaying(false)
        clockTask?.cancel()
        clockTask = nil
        lastError = message
        updateNowPlayingMetadata()
    }

    var shouldPreferDirectOutputGraph: Bool {
        isEffectivePurePathActive
    }

    @discardableResult
    func ensureEngineConfigured(
        sampleRate: Double,
        startImmediately: Bool = true,
        preferDirectOutput: Bool? = nil,
        skipDirectOutputAttempt: Bool = false
    ) throws -> Double {
        let safeSampleRate = (sampleRate.isFinite && sampleRate >= 8_000 && sampleRate <= 1_536_000)
            ? sampleRate
            : 48_000
        let wantDirectOutput = preferDirectOutput ?? shouldPreferDirectOutputGraph
        if let existing = engine,
           abs(engineSampleRate - safeSampleRate) < 1.0,
           requestedDirectOutputGraph == wantDirectOutput {
            let liveFormat = existing.outputNode.outputFormat(forBus: 0)
            let liveHardwareRate = liveFormat.sampleRate
            let hardwareRateMatches = liveFormat.channelCount > 0
                && liveHardwareRate.isFinite
                && liveHardwareRate >= 8_000
                && liveHardwareRate <= 1_536_000
                && abs(liveHardwareRate - safeSampleRate) < 1.0
            if hardwareRateMatches {
                applyPlaybackTuningToNodes()
                if startImmediately && !existing.isRunning {
                    do {
                        try ReChordObjCExceptionGuard.run {
                            try existing.start()
                        }
                        syncOutputLatency()
                        return engineSampleRate
                    } catch {
                        // Fall through to teardownEngine() + buildEngine(...) so a direct
                        // outputNode graph that rejects start() cleanly falls back to unity mainMixerNode.
                        Self.logger.warning("Reused AVAudioEngine.start() failed (\(error.localizedDescription, privacy: .public)); rebuilding audio graph.")
                    }
                } else {
                    syncOutputLatency()
                    return engineSampleRate
                }
            }
        }

        teardownEngine()

        func buildEngine(
            directToOutput: Bool,
            omitTimePitch: Bool,
            preferredRate: Double,
            allowPostStartRebuild: Bool
        ) throws -> (AVAudioEngine, AVAudioSourceNode, AVAudioUnitTimePitch?, Double, Bool) {
            let newEngine = AVAudioEngine()
            do {
                let hwOutFormat = newEngine.outputNode.outputFormat(forBus: 0)
                let hasLiveHardwareOutput = hwOutFormat.channelCount > 0
                    && hwOutFormat.sampleRate.isFinite
                    && hwOutFormat.sampleRate >= 8_000
                    && hwOutFormat.sampleRate <= 1_536_000
                if !hasLiveHardwareOutput && (startImmediately || directToOutput) {
                    throw NSError(
                        domain: "ReChordPlayerEngine",
                        code: -3,
                        userInfo: [NSLocalizedDescriptionKey: "Audio hardware output is temporarily unavailable during route configuration."]
                    )
                }

                let effectiveRate: Double = {
                    guard hasLiveHardwareOutput else { return preferredRate }
                    // Match outputNode's live hardware clock whenever direct output or rate divergence is present
                    // so AVAudioEngine never encounters a hardware-vs-graph mismatch.
                    if directToOutput || abs(hwOutFormat.sampleRate - preferredRate) >= 1.0 {
                        return hwOutFormat.sampleRate
                    }
                    return preferredRate
                }()
                let safeRateInt = ReChordSafeMath.safeRoundedInt(effectiveRate, min: 0, max: 2_000_000, default: 0)
                guard let stereoFormat = AVAudioFormat(
                    commonFormat: .pcmFormatFloat32,
                    sampleRate: effectiveRate,
                    channels: 2,
                    interleaved: false
                ) else {
                    throw NSError(
                        domain: "ReChordPlayerEngine",
                        code: -2,
                        userInfo: [NSLocalizedDescriptionKey: "Unsupported audio output sample rate (\(safeRateInt) Hz)."]
                    )
                }

                let node = Self.makeSourceNode(format: stereoFormat, renderState: renderState)
                newEngine.attach(node)

                let canConnectDirect = directToOutput
                    && hasLiveHardwareOutput
                    && hwOutFormat.channelCount == 2
                    && abs(hwOutFormat.sampleRate - effectiveRate) < 1.0

                let attachedTimePitch: AVAudioUnitTimePitch?
                if canConnectDirect {
                    // Direct sourceNode -> outputNode bypasses AVAudioMixerNode and AVAudioUnitTimePitch completely.
                    try ReChordObjCExceptionGuard.run {
                        newEngine.connect(node, to: newEngine.outputNode, format: stereoFormat)
                    }
                    attachedTimePitch = nil
                } else if omitTimePitch {
                    // Pure Path fallback (e.g. multichannel USB DAC whose outputNode is >2ch or direct fallback):
                    // still omit AVAudioUnitTimePitch completely and keep unity-gain mainMixerNode.
                    try ReChordObjCExceptionGuard.run {
                        newEngine.connect(node, to: newEngine.mainMixerNode, format: stereoFormat)
                    }
                    newEngine.mainMixerNode.outputVolume = 1.0
                    attachedTimePitch = nil
                } else {
                    let tp = AVAudioUnitTimePitch()
                    let tpActive = settings.isPlaybackTuningActive
                    tp.rate = tpActive ? PlaybackTuning.clampSpeed(settings.playbackSpeed) : 1.0
                    tp.pitch = tpActive ? settings.effectivePlaybackPitchCents : 0.0
                    tp.bypass = !tpActive
                    newEngine.attach(tp)
                    try ReChordObjCExceptionGuard.run {
                        newEngine.connect(node, to: tp, format: stereoFormat)
                        newEngine.connect(tp, to: newEngine.mainMixerNode, format: stereoFormat)
                    }
                    newEngine.mainMixerNode.outputVolume = 1.0
                    attachedTimePitch = tp
                }

                try ReChordObjCExceptionGuard.run {
                    newEngine.prepare()
                }
                if startImmediately {
                    try ReChordObjCExceptionGuard.run {
                        try newEngine.start()
                    }
                    // If hardware clock switched on start(), rebuild once so sourceNode, decoders,
                    // and EQ all match the live clock instead of running at mismatched speed/pitch.
                    let postStartRate = newEngine.outputNode.outputFormat(forBus: 0).sampleRate
                    if allowPostStartRebuild,
                       postStartRate.isFinite,
                       postStartRate >= 8_000,
                       postStartRate <= 1_536_000,
                       abs(postStartRate - effectiveRate) >= 1.0 {
                        newEngine.stop()
                        newEngine.reset()
                        return try buildEngine(
                            directToOutput: directToOutput,
                            omitTimePitch: omitTimePitch,
                            preferredRate: postStartRate,
                            allowPostStartRebuild: false
                        )
                    }
                }
                return (newEngine, node, attachedTimePitch, effectiveRate, canConnectDirect)
            } catch {
                newEngine.stop()
                newEngine.reset()
                throw error
            }
        }

        let built: (AVAudioEngine, AVAudioSourceNode, AVAudioUnitTimePitch?, Double, Bool)
        if skipDirectOutputAttempt {
            built = try buildEngine(
                directToOutput: false,
                omitTimePitch: wantDirectOutput,
                preferredRate: safeSampleRate,
                allowPostStartRebuild: true
            )
        } else {
            do {
                built = try buildEngine(
                    directToOutput: wantDirectOutput,
                    omitTimePitch: wantDirectOutput,
                    preferredRate: safeSampleRate,
                    allowPostStartRebuild: true
                )
            } catch {
                guard wantDirectOutput else { throw error }
                // Defensive fallback: if an unusual hardware driver (such as an MFi Lightning/USB DAC)
                // rejects direct outputNode wiring with an Error or NSException, fall back cleanly to
                // unity-gain mainMixerNode while still omitting AVAudioUnitTimePitch.
                Self.logger.warning("Direct CoreAudio outputNode graph rejected (\(error.localizedDescription, privacy: .public)); falling back to unity mainMixerNode.")
                built = try buildEngine(
                    directToOutput: false,
                    omitTimePitch: wantDirectOutput,
                    preferredRate: safeSampleRate,
                    allowPostStartRebuild: true
                )
            }
        }

        self.engine = built.0
        self.sourceNode = built.1
        self.timePitchNode = built.2
        self.engineSampleRate = built.3
        self.requestedDirectOutputGraph = wantDirectOutput
        self.isDirectOutputGraphActive = built.4
        syncOutputLatency()

        configChangeObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: built.0,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleEngineConfigurationChange()
            }
        }
        return built.3
    }

    /// Constructs the real-time CoreAudio `AVAudioSourceNode` strictly outside `@MainActor` isolation.
    /// In Swift 6, creating an Obj-C render block inside a `@MainActor` method implicitly binds the closure
    /// to the main queue and traps with `BUG IN CLIENT OF LIBDISPATCH` when CoreAudio's IO thread invokes it.
    nonisolated internal static func makeSourceNode(
        format: AVAudioFormat,
        renderState: PlaybackRenderState
    ) -> AVAudioSourceNode {
        let sampleRate = format.sampleRate
        return AVAudioSourceNode(format: format) { _, timestamp, frameCount, audioBufferList -> OSStatus in
            let frames = Int(frameCount)
            guard frames > 0 else { return noErr }
            let requiredBytes = frames * MemoryLayout<Float>.size
            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard abl.count >= 2,
                  Int(abl[0].mDataByteSize) >= requiredBytes,
                  Int(abl[1].mDataByteSize) >= requiredBytes,
                  let left = abl[0].mData?.assumingMemoryBound(to: Float.self),
                  let right = abl[1].mData?.assumingMemoryBound(to: Float.self) else {
                return noErr
            }
            let hostTime: UInt64 = timestamp.pointee.mFlags.contains(.hostTimeValid)
                ? timestamp.pointee.mHostTime
                : 0
            renderState.render(
                frameCount: frames,
                leftOut: left,
                rightOut: right,
                sampleRate: sampleRate,
                hostTime: hostTime
            )
            return noErr
        }
    }

    /// Launches the local `AVAudioFile` decode loop on a dedicated non-cooperative decode queue.
    nonisolated static func makeLocalDecodeTask(
        url: URL,
        startFrame: AVAudioFramePosition,
        endFrame: AVAudioFramePosition,
        targetGraphRate: Double,
        generation: UInt64,
        renderState: PlaybackRenderState,
        onError: (@Sendable (String) -> Void)? = nil
    ) -> DecodeCancellationToken {
        let token = DecodeCancellationToken()
        decodeQueue.async {
            AudioTrackDecoder.decodeLoop(
                url: url,
                startFrame: startFrame,
                endFrame: endFrame,
                targetSampleRate: targetGraphRate,
                generation: generation,
                renderState: renderState,
                cancellationToken: token,
                onError: onError
            )
        }
        return token
    }

    /// Launches the progressive CoreAudio decode loop on a dedicated non-cooperative decode queue.
    nonisolated static func makeProgressiveDecodeTask(
        stream: ProgressiveLosslessStream,
        startOffset: Double,
        targetGraphRate: Double,
        generation: UInt64,
        renderState: PlaybackRenderState,
        onDurationUpdated: (@Sendable (Double) -> Void)?,
        onError: (@Sendable (String) -> Void)? = nil
    ) -> DecodeCancellationToken {
        let token = DecodeCancellationToken()
        decodeQueue.async {
            stream.decodeLoop(
                startSeconds: startOffset,
                targetSampleRate: targetGraphRate,
                generation: generation,
                renderState: renderState,
                cancellationToken: token,
                onDurationUpdated: onDurationUpdated,
                onError: onError
            )
        }
        return token
    }

    /// Launches the WebM/Opus EBML demux + CoreAudio Opus decode loop on a dedicated non-cooperative decode queue.
    nonisolated static func makeWebMOpusDecodeTask(
        stream: ProgressiveWebMOpusStream,
        startOffset: Double,
        targetGraphRate: Double,
        generation: UInt64,
        renderState: PlaybackRenderState,
        onDurationUpdated: (@Sendable (Double) -> Void)?,
        onError: (@Sendable (String) -> Void)? = nil
    ) -> DecodeCancellationToken {
        let token = DecodeCancellationToken()
        decodeQueue.async {
            stream.decodeLoop(
                startSeconds: startOffset,
                targetSampleRate: targetGraphRate,
                generation: generation,
                renderState: renderState,
                cancellationToken: token,
                onDurationUpdated: onDurationUpdated,
                onError: onError
            )
        }
        return token
    }

    func startEngineIfNeeded() {
        guard let engine else { return }
        if !engine.isRunning {
            do {
                try ReChordObjCExceptionGuard.run {
                    try engine.start()
                }
            } catch {
                Self.logger.error("AVAudioEngine.start() failed: \(error.localizedDescription, privacy: .public)")
                let failedDirect = isDirectOutputGraphActive
                let wantDirect = requestedDirectOutputGraph
                let targetRate = engineSampleRate
                teardownEngine()
                needsEngineReconfigureOnResume = true
                if failedDirect {
                    do {
                        let rebuiltRate = try ensureEngineConfigured(
                            sampleRate: targetRate,
                            startImmediately: true,
                            preferDirectOutput: wantDirect,
                            skipDirectOutputAttempt: true
                        )
                        if abs(rebuiltRate - targetRate) < 1.0 {
                            needsEngineReconfigureOnResume = false
                            lastError = nil
                            return
                        }
                        // Hardware clock shifted during fallback; tear down so next reconfigure rebuilds decoders too.
                        teardownEngine()
                        needsEngineReconfigureOnResume = true
                    } catch {
                        Self.logger.error("Fallback AVAudioEngine.start() failed: \(error.localizedDescription, privacy: .public)")
                        lastError = "Audio output could not start: \(error.localizedDescription)"
                        return
                    }
                }
                lastError = "Audio output could not start: \(error.localizedDescription)"
            }
        }
    }

    func teardownEngine() {
        if let observer = configChangeObserver {
            NotificationCenter.default.removeObserver(observer)
            configChangeObserver = nil
        }
        engine?.stop()
        if let tp = timePitchNode {
            engine?.detach(tp)
        }
        if let node = sourceNode {
            engine?.detach(node)
        }
        engine?.reset()
        timePitchNode = nil
        sourceNode = nil
        engine = nil
        requestedDirectOutputGraph = false
        isDirectOutputGraphActive = false
    }

}
