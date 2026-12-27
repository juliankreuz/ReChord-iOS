// ReChordPlayerEngine — Stop-after-track queue target, Smart Queue Ordering & AutoMix runtime (v1.32.4 parity).
import AVFAudio
import AVFoundation
import Foundation
import Observation
import OSLog
import ReChordCore
import ReChordDSP

extension ReChordPlayerEngine {
    // MARK: - Stop After Selected Track (Android #137 Parity)

    /// Returns true when `entryId` (`Song.id`) is currently armed as the stop-after target.
    public func isStopAfterTrack(entryId: String) -> Bool {
        sleepTimerStopAfterEntryId == entryId
    }

    /// Toggles stopping playback automatically after `entryId` finishes playing.
    public func toggleStopAfterTrack(entryId: String, title: String) {
        if sleepTimerStopAfterEntryId == entryId {
            cancelSleepTimer()
        } else {
            setSleepTimer(.afterQueueEntry(entryId: entryId, title: title))
        }
    }

    /// Clears `sleepTimerStopAfterEntryId` if the target entry is no longer at or after `currentIndex`.
    internal func reconcileStopAfterTrackWithQueue() {
        guard let targetId = sleepTimerStopAfterEntryId else { return }
        guard let currentIdx = queue.currentIndex,
              let targetIdx = queue.items.firstIndex(where: { $0.id == targetId }),
              targetIdx >= currentIdx else {
            sleepTimerStopAfterEntryId = nil
            sleepTimerStopAfterTitle = nil
            return
        }
    }

    // MARK: - Smart Queue Ordering (Android #133 Parity)

    /// Reorders upcoming non-album tracks (`.context` / `.autoplay`) after `currentIndex` using
    /// already-cached `TrackAnalysisResult` entries without triggering decoding or touching `.userQueue`.
    public func applySmartQueueOrderingIfEligible() {
        guard settings.automixEnabled,
              settings.automixSmartQueueOrder,
              let currentIdx = queue.currentIndex,
              queue.items.indices.contains(currentIdx) else {
            return
        }
        let upcomingStart = currentIdx + 1
        guard upcomingStart < queue.items.count else { return }

        // Keep explicit user-queued tracks pinned right after current; only order trailing context/autoplay.
        var orderableStart = upcomingStart
        while orderableStart < queue.items.count && queue.items[orderableStart].queueTier == .userQueue {
            orderableStart += 1
        }
        let slice = Array(queue.items[orderableStart...])
        guard slice.count >= 2 else { return }

        // Do not scramble sequential single-album listening when shuffle is off.
        if !queue.isShuffled,
           let firstAlbum = slice.first?.albumName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !firstAlbum.isEmpty,
           slice.allSatisfy({
               ($0.albumName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") == firstAlbum
           }) {
            return
        }

        let anchorId = (orderableStart > upcomingStart ? queue.items[orderableStart - 1] : queue.items[currentIdx]).videoId
        let anchorAnalysis = automixAnalysisCache[anchorId]?.asSmartQueueAnalysis
        let entries = slice.map { song in
            SmartQueueOrderer.Entry(item: song, analysis: automixAnalysisCache[song.videoId]?.asSmartQueueAnalysis)
        }
        let reordered = SmartQueueOrderer.order(anchor: anchorAnalysis, upcoming: entries)
        guard reordered.map(\.id) != slice.map(\.id) else { return }

        var nextItems = Array(queue.items[..<orderableStart])
        nextItems.append(contentsOf: reordered)
        queue = QueueState(
            items: nextItems,
            currentIndex: currentIdx,
            isShuffled: queue.isShuffled,
            repeatMode: queue.repeatMode,
            unshuffledContextOrder: queue.unshuffledContextOrder
        )
        refreshAutomixPlanIfNeeded()
    }

    // MARK: - AutoMix Planning & Live Mixing Clock

    /// Updates `clock.duration` when a stream/player reports a refined measured duration and
    /// refreshes `automixActivePlan` whenever the duration crosses the AutoMix minimum or shifts significantly.
    internal func handleMeasuredDurationUpdate(_ measuredDuration: Double) {
        let oldDur = clock.duration
        guard measuredDuration.isFinite, measuredDuration > 0, abs(measuredDuration - oldDur) >= 0.05 else {
            return
        }
        clock.duration = measuredDuration
        updateNowPlayingMetadata()
        guard isAutomixCurrentlyAllowed else {
            return
        }
        if measuredDuration <= 8.0 {
            if automixActivePlan != nil || upcomingAutomixSummary != nil || automixLiveStatus != nil {
                refreshAutomixPlanIfNeeded()
            }
            return
        }
        let crossedThreshold = oldDur <= 8.0
        let shiftedSignificantly = abs(measuredDuration - oldDur) >= 1.0
        let grewWhileFading = automixLiveStatus != nil && measuredDuration > oldDur + 1.0
        if automixActivePlan == nil || crossedThreshold || (shiftedSignificantly && (automixLiveStatus == nil || grewWhileFading)) {
            refreshAutomixPlanIfNeeded()
        }
    }

    /// Clears bounded AutoMix arm retry state (on seek, manual skip, or track change).
    internal func resetAutomixArmRetries() {
        automixArmRetryPair = nil
        automixArmRetryCount = 0
        automixArmRetryAfter = 0
    }

    /// Records a bounded AutoMix arm failure with cooldown (Android #140 parity).
    internal func recordAutomixArmFailure(
        pairKey: String,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        if automixArmRetryPair != pairKey {
            automixArmRetryPair = pairKey
            automixArmRetryCount = 1
        } else {
            automixArmRetryCount += 1
        }
        automixArmRetryAfter = now + AutoMixPlanner.armRetryCooldownSeconds
    }

    /// Returns true if the pair has not exhausted its bounded arm retries or cooldown.
    internal func canAttemptAutomixArm(
        pairKey: String,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Bool {
        if automixArmRetryPair != pairKey {
            return true
        }
        return AutoMixPlanner.canAttemptArm(
            attempts: automixArmRetryCount,
            now: now,
            retryAfter: automixArmRetryAfter
        )
    }

    /// Resolves the effective AutoMix fade window for `plan`, honoring a latched window once entered
    /// (so a re-anchored late fade ramps monotonically from 0 -> 1) or computing & optionally latching
    /// a fresh window via `AutoMixPlanner.resolveEffectiveSmartWindow` (Android #140 parity).
    internal func resolveEffectiveAutomixWindow(
        plan: AutoMixPlan,
        currentTime: Double,
        duration: Double,
        latchIfEntered: Bool
    ) -> SmartAutomixWindow? {
        if let latched = automixActiveWindow,
           latched.endSeconds > latched.startSeconds + 0.5,
           latched.endSeconds <= duration + 0.5,
           currentTime >= latched.startSeconds {
            return latched
        }
        let fadeDuration = max(2.0, min(12.0, plan.crossfadeDurationSeconds))
        let plannedOut = plan.outgoingMixOutSeconds > 0 ? plan.outgoingMixOutSeconds : max(0, duration - fadeDuration)
        let plannedStart = min(max(0, plannedOut), max(0, duration - 1.5))
        let plannedEnd = min(duration, plannedStart + fadeDuration)
        guard let resolved = AutoMixPlanner.resolveEffectiveSmartWindow(
            currentTime: currentTime,
            duration: duration,
            plannedStart: plannedStart,
            plannedEnd: plannedEnd,
            plannedFade: fadeDuration
        ),
        resolved.endSeconds > resolved.startSeconds + 0.5 else {
            return nil
        }
        if latchIfEntered && currentTime >= resolved.startSeconds {
            automixActiveWindow = resolved
        }
        return resolved
    }

    /// Returns the active AutoMix attenuation gain (`0.02...1.0`) when `currentTime` is inside the active fade window, or `nil` otherwise.
    internal func currentAutomixTargetGain(currentTime: Double, duration: Double) -> Float? {
        guard isAutomixCurrentlyAllowed,
              duration > 8.0,
              let song = currentSong,
              !sleepTimerEndOfTrack,
              sleepTimerStopAfterEntryId != song.id,
              let plan = automixActivePlan else {
            return nil
        }
        guard let window = resolveEffectiveAutomixWindow(
            plan: plan,
            currentTime: currentTime,
            duration: duration,
            latchIfEntered: false
        ),
        currentTime >= window.startSeconds else {
            return nil
        }
        let progress = min(max((currentTime - window.startSeconds) / (window.endSeconds - window.startSeconds), 0.0), 1.0)
        let (outGain, _) = AutomixArtworkRevealMath.audioCrossfadeGains(preset: plan.stylePreset, progress: progress)
        let loudnessScale = Float(pow(10.0, min(0.0, plan.outgoingGainDb) / 20.0))
        return max(0.02, min(1.0, outGain * loudnessScale))
    }

    /// Refreshes the planned AutoMix transition for the active track → next queued track.
    public func refreshAutomixPlanIfNeeded() {
        automixTask?.cancel()
        automixTask = nil
        disarmAutomixSecondaryDeck()
        if automixLiveStatus != nil {
            automixLiveStatus = nil
            if !isSleepTimerFadingOut {
                restoreUnityOutputVolume()
            }
        }
        automixVisualState = nil
        automixActivePlan = nil
        automixActiveWindow = nil
        automixTransitionTriggeredForSongId = nil

        guard isAutomixCurrentlyAllowed,
              let outgoing = currentSong,
              let nextIdx = queue.nextIndex(manual: false),
              nextIdx != queue.currentIndex,
              queue.items.indices.contains(nextIdx) else {
            upcomingAutomixSummary = nil
            automixMixViewModel = nil
            isAnalyzingAutomix = false
            return
        }

        // Respect Stop After Track / End of Track boundaries: never plan a blend past a stop point.
        if sleepTimerEndOfTrack || sleepTimerStopAfterEntryId == outgoing.id {
            upcomingAutomixSummary = nil
            automixMixViewModel = nil
            isAnalyzingAutomix = false
            return
        }

        let outDuration = clock.duration > 0 ? clock.duration : (outgoing.durationSeconds ?? 0)
        // Wait until stream/file duration is known before publishing an active mix-out cue;
        // otherwise outgoingMixOutSeconds would collapse to 0s and fade out immediately.
        guard outDuration > 8.0 else {
            upcomingAutomixSummary = nil
            automixMixViewModel = nil
            isAnalyzingAutomix = false
            return
        }

        let incoming = queue.items[nextIdx]
        let loadGen = trackLoadGeneration
        let defaultCrossfade = settings.crossfadeSeconds > 0 ? settings.crossfadeSeconds : 6.0
        let options = settings.automixOptions

        // Publish an immediate baseline plan using cached analyses (or preset defaults) so UI is instant.
        let cachedOut = automixAnalysisCache[outgoing.videoId]
        let cachedIn = automixAnalysisCache[incoming.videoId]
        let immediatePlan = AutoMixPlanner.planTransition(
            outgoing: cachedOut,
            incoming: cachedIn,
            outgoingDurationSeconds: outDuration,
            defaultCrossfadeSeconds: defaultCrossfade,
            options: options
        )
        let immediateSummary = immediatePlan.upcomingSummary(outgoingSongId: outgoing.videoId, incomingSong: incoming)
        automixActivePlan = immediatePlan
        upcomingAutomixSummary = immediateSummary

        // If either local/cached file is unanalyzed, analyze off-main-thread under bounded retry limits.
        let outFileURL = (cachedOut == nil) ? outgoing.localURL : nil
        let sameTrackAnalysis = outgoing.videoId == incoming.videoId
        let inFileURL = (cachedIn == nil && !sameTrackAnalysis) ? incoming.localURL : nil
        let needsAnalysis = (outFileURL != nil || inFileURL != nil)
        rebuildAutomixMixViewModel(
            outgoing: outgoing,
            incoming: incoming,
            summary: immediateSummary,
            analysing: needsAnalysis
        )
        if isPlaying && usingRemoteTransport && !isAppForeground && automixActivePlan != nil && clockTask == nil {
            startClockLoop()
        }
        guard needsAnalysis else {
            isAnalyzingAutomix = false
            return
        }
        let pairKey = "\(outgoing.videoId)->\(incoming.videoId)"
        guard canAttemptAutomixArm(pairKey: pairKey) else {
            isAnalyzingAutomix = false
            rebuildAutomixMixViewModel(
                outgoing: outgoing,
                incoming: incoming,
                summary: immediateSummary,
                analysing: false
            )
            return
        }

        let outCueStart = outgoing.cueStartSeconds
        let outCueEnd = outgoing.cueEndSeconds
        let inCueStart = incoming.cueStartSeconds
        let inCueEnd = incoming.cueEndSeconds
        let analysisPriority: TaskPriority = switch settings.automixPerformanceMode {
        case .efficient: .background
        case .balanced: .utility
        case .performance: .userInitiated
        }

        isAnalyzingAutomix = true
        automixTask = Task { @MainActor [weak self] in
            async let outAnalyzed = Self.analyzeOptionalLocalFileOffMain(
                outFileURL,
                cueStartSeconds: outCueStart,
                cueEndSeconds: outCueEnd,
                priority: analysisPriority
            )
            async let inAnalyzed = Self.analyzeOptionalLocalFileOffMain(
                inFileURL,
                cueStartSeconds: inCueStart,
                cueEndSeconds: inCueEnd,
                priority: analysisPriority
            )
            let (outRes, inRes) = await (outAnalyzed, inAnalyzed)
            guard let self, !Task.isCancelled else { return }
            self.automixTask = nil
            self.isAnalyzingAutomix = false
            let analysisFailed = (outFileURL != nil && outRes == nil) || (inFileURL != nil && inRes == nil)
            if analysisFailed {
                self.recordAutomixArmFailure(pairKey: pairKey)
            } else if self.automixArmRetryPair == pairKey {
                self.resetAutomixArmRetries()
            }
            let finalOut = outRes ?? cachedOut ?? self.automixAnalysisCache[outgoing.videoId]
            let finalIn = sameTrackAnalysis
                ? finalOut
                : (inRes ?? cachedIn ?? self.automixAnalysisCache[incoming.videoId])
            let protectedKeys: Set<String> = [outgoing.videoId, incoming.videoId]
            if let outRes {
                self.storeAutomixAnalysis(outRes, for: outgoing.videoId, preserving: protectedKeys)
            }
            if let inRes {
                self.storeAutomixAnalysis(inRes, for: incoming.videoId, preserving: protectedKeys)
            }

            guard self.trackLoadGeneration == loadGen,
                  self.isAutomixCurrentlyAllowed,
                  self.currentSong?.id == outgoing.id,
                  self.queue.nextSong?.id == incoming.id,
                  !self.sleepTimerEndOfTrack,
                  self.sleepTimerStopAfterEntryId != outgoing.id else {
                return
            }

            let freshDuration = self.clock.duration > 0 ? self.clock.duration : (outgoing.durationSeconds ?? 0)
            guard freshDuration > 8.0 else { return }
            let freshCrossfade = self.settings.crossfadeSeconds > 0 ? self.settings.crossfadeSeconds : 6.0
            let refined = AutoMixPlanner.planTransition(
                outgoing: finalOut,
                incoming: finalIn,
                outgoingDurationSeconds: freshDuration,
                defaultCrossfadeSeconds: freshCrossfade,
                options: self.settings.automixOptions
            )
            self.automixActivePlan = refined
            if self.automixLiveStatus == nil {
                self.automixActiveWindow = nil
                if self.automixSecondaryArmedSongId == incoming.videoId,
                   abs(refined.incomingMixInSeconds - self.automixSecondaryStartSeconds) > 0.25 {
                    self.disarmAutomixSecondaryDeck()
                }
            }
            let refinedSummary = refined.upcomingSummary(
                outgoingSongId: outgoing.videoId,
                incomingSong: incoming
            )
            self.upcomingAutomixSummary = refinedSummary
            self.rebuildAutomixMixViewModel(
                outgoing: outgoing,
                incoming: incoming,
                summary: refinedSummary,
                analysing: false
            )
        }
    }

    /// Updates live AutoMix phase, dual-deck CoreAudio overlap (or single-deck remote fade),
    /// synchronized visual transition state across all 5 skins + MiniPlayer, and seamless handoff.
    internal func updateAutomixClockTick(currentTime: Double, duration: Double) {
        guard !isSleepTimerFadingOut else { return }
        guard isAutomixCurrentlyAllowed,
              duration > 8.0,
              let song = currentSong,
              !sleepTimerEndOfTrack,
              sleepTimerStopAfterEntryId != song.id,
              let plan = automixActivePlan else {
            if automixLiveStatus != nil || automixVisualState != nil || renderState.dualDeck.isActive {
                disarmAutomixSecondaryDeck()
                automixLiveStatus = nil
                automixVisualState = nil
                if playbackFadeTask == nil {
                    restoreUnityOutputVolume()
                }
            }
            automixActiveWindow = nil
            return
        }

        let nextSong = queue.nextSong

        guard let window = resolveEffectiveAutomixWindow(
            plan: plan,
            currentTime: currentTime,
            duration: duration,
            latchIfEntered: true
        ) else {
            if automixLiveStatus != nil || automixVisualState != nil {
                disarmAutomixSecondaryDeck()
                automixLiveStatus = nil
                automixVisualState = nil
                if playbackFadeTask == nil {
                    restoreUnityOutputVolume()
                }
            }
            return
        }

        // Pre-arm secondary local CoreAudio deck 4 seconds before mix-out so overlap has zero latency.
        if !usingRemoteTransport,
           let incoming = nextSong,
           currentTime >= max(0, window.startSeconds - 4.0) {
            armAutomixSecondaryDeckIfReady(incoming: incoming, plan: plan)
        }

        guard currentTime >= window.startSeconds else {
            if automixLiveStatus != nil || automixVisualState != nil {
                automixLiveStatus = nil
                automixVisualState = nil
                renderState.dualDeck.updateGains(outgoing: 1.0, incoming: 0.0, bassSwap: 0.0, filterSweep: 0.0, active: false)
                if playbackFadeTask == nil {
                    restoreUnityOutputVolume()
                }
            }
            return
        }

        let start = window.startSeconds
        let end = window.endSeconds
        let progress = min(max((currentTime - start) / (end - start), 0.0), 1.0)
        let nextStatus = plan.liveStatus(progress: progress)
        if let existing = automixLiveStatus {
            let phaseOrFlagsChanged = existing.phase != nextStatus.phase
                || existing.bassSwapActive != nextStatus.bassSwapActive
                || existing.filterActive != nextStatus.filterActive
            if phaseOrFlagsChanged || abs(existing.progress - nextStatus.progress) >= 0.03 {
                automixLiveStatus = nextStatus
            }
        } else {
            automixLiveStatus = nextStatus
            automixVisualGeneration &+= 1
        }

        // Publish smooth visual state for Default, Poster, Vinyl, Tape Deck, Speaker & MiniPlayer.
        if let incoming = nextSong {
            let outKey = automixAnalysisCache[song.videoId]?.key ?? ""
            let inKey = automixAnalysisCache[incoming.videoId]?.key ?? ""
            let nextVisual = AutomixVisualState(
                generation: automixVisualGeneration,
                outgoingSong: song,
                incomingSong: incoming,
                phase: .mixing,
                progress: progress,
                swapFraction: plan.bassSwapFraction,
                stylePreset: plan.stylePreset,
                outgoingBpm: plan.outgoingBpm,
                incomingBpm: plan.incomingBpm,
                outgoingKey: outKey,
                incomingKey: inKey,
                crossfadeDurationSeconds: window.fadeSeconds
            )
            if let prev = automixVisualState {
                if prev.generation != nextVisual.generation || abs(prev.progress - nextVisual.progress) >= 0.015 {
                    automixVisualState = nextVisual
                }
            } else {
                automixVisualState = nextVisual
            }
        }

        // Preset-accurate crossfade + attenuation-only loudness leveling + bass swap + filter sweep.
        if playbackFadeTask == nil {
            let (rawOut, rawIn) = AutomixArtworkRevealMath.audioCrossfadeGains(preset: plan.stylePreset, progress: progress)
            let outLoudness = Float(pow(10.0, min(0.0, plan.outgoingGainDb) / 20.0))
            let inLoudness = Float(pow(10.0, min(0.0, plan.incomingGainDb) / 20.0))
            let scaledOut = max(0.02, min(1.0, rawOut * outLoudness))
            let scaledIn = max(0.0, min(1.0, rawIn * inLoudness))

            let bassAmount: Float = {
                guard plan.bassSwap else { return 0 }
                let dist = abs(progress - plan.bassSwapFraction)
                if dist > 0.22 { return progress > plan.bassSwapFraction ? 1.0 : 0.0 }
                let normalized = (progress - (plan.bassSwapFraction - 0.22)) / 0.44
                return Float(min(1.0, max(0.0, normalized)))
            }()
            let filterAmount: Float = {
                guard plan.filterSweep > 0.05 else { return 0 }
                return Float(min(1.0, max(0.0, progress * plan.filterSweep)))
            }()

            if !usingRemoteTransport && automixSecondaryArmedSongId == nextSong?.videoId {
                // Real dual-deck overlap inside CoreAudio render callback — keep unity master mixer volume!
                if !isDirectOutputGraphActive,
                   let mixer = engine?.mainMixerNode,
                   abs(mixer.outputVolume - 1.0) > 0.005 {
                    restoreUnityOutputVolume()
                }
                renderState.dualDeck.updateGains(
                    outgoing: scaledOut,
                    incoming: scaledIn,
                    bassSwap: bassAmount,
                    filterSweep: filterAmount,
                    active: true
                )
            } else {
                // Single-deck fallback (remote AVPlayer / WebM Opus stream) — smooth preset-shaped fade-out.
                applyPlaybackOutputVolume(scaledOut)
            }
        }

        if progress >= 0.96 && automixTransitionTriggeredForSongId != song.id {
            automixTransitionTriggeredForSongId = song.id
            if let incoming = nextSong {
                let overlappedSeconds: Double
                if !usingRemoteTransport && automixSecondaryArmedSongId == incoming.videoId {
                    let sr = engineSampleRate > 0 ? engineSampleRate : 48_000
                    let mixedSec = Double(renderState.dualDeck.renderedMixedFrames) / sr
                    overlappedSeconds = automixSecondaryStartSeconds + max(0, mixedSec)
                } else {
                    overlappedSeconds = max(0, plan.incomingMixInSeconds)
                }
                if overlappedSeconds > 0.05 {
                    automixPendingStartOffsetSongId = incoming.videoId
                    automixPendingStartOffsetSeconds = overlappedSeconds
                }
            }
            disarmAutomixSecondaryDeck()
            automixLiveStatus = nil
            automixVisualState = nil
            // Keep attenuated volume until `skipNext` silences the outgoing transport (avoids a full-volume burst).
            skipNext(manual: false)
            if currentSong?.id == song.id && isPlaying && automixLiveStatus == nil {
                restoreUnityOutputVolume()
            }
        }
    }

    internal func storeAutomixAnalysis(
        _ result: TrackAnalysisResult,
        for videoId: String,
        preserving protectedKeys: Set<String> = []
    ) {
        if automixAnalysisCache[videoId] == nil {
            while automixAnalysisCache.count >= 64 {
                if let evictIdx = automixAnalysisCacheOrder.firstIndex(where: { !protectedKeys.contains($0) }) {
                    let evicted = automixAnalysisCacheOrder.remove(at: evictIdx)
                    automixAnalysisCache.removeValue(forKey: evicted)
                } else {
                    break
                }
            }
            automixAnalysisCacheOrder.append(videoId)
        }
        automixAnalysisCache[videoId] = result
    }

    private nonisolated static func analyzeOptionalLocalFileOffMain(
        _ url: URL?,
        cueStartSeconds: Double?,
        cueEndSeconds: Double?,
        priority: TaskPriority = .utility
    ) async -> TrackAnalysisResult? {
        guard let url else { return nil }
        return await analyzeLocalFileOffMain(
            url,
            cueStartSeconds: cueStartSeconds,
            cueEndSeconds: cueEndSeconds,
            priority: priority
        )
    }

    /// Reads and downsamples mono PCM to `TrackAnalyzer.analysisSampleRate` (11,025 Hz) off the main actor
    /// and analyzes tempo, key, loudness, and cue points. Honors CUE-sheet slice bounds and structured cancellation.
    private nonisolated static func analyzeLocalFileOffMain(
        _ url: URL,
        cueStartSeconds: Double? = nil,
        cueEndSeconds: Double? = nil,
        priority: TaskPriority = .utility
    ) async -> TrackAnalysisResult? {
        let worker = Task.detached(priority: priority) { () async -> TrackAnalysisResult? in
            guard !Task.isCancelled, url.isFileURL else { return nil }
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            guard let file = try? AVAudioFile(forReading: url) else { return nil }
            let format = file.processingFormat
            let sr = format.sampleRate
            guard sr >= 8_000, sr <= 384_000 else { return nil }

            let fileLength = file.length
            let startFrame: AVAudioFramePosition = {
                guard let cueStart = cueStartSeconds, cueStart.isFinite, cueStart > 0 else { return 0 }
                return ReChordSafeMath.safeRoundedInt64(cueStart * sr, min: 0, max: fileLength, default: 0)
            }()
            let endFrame: AVAudioFramePosition = {
                guard let cueEnd = cueEndSeconds, cueEnd.isFinite, cueEnd > (cueStartSeconds ?? 0) else {
                    return fileLength
                }
                return ReChordSafeMath.safeRoundedInt64(cueEnd * sr, min: startFrame, max: fileLength, default: fileLength)
            }()
            let sliceFrames = max(AVAudioFramePosition(0), endFrame - startFrame)
            guard sliceFrames > 2_048 else { return nil }
            if startFrame > 0 {
                file.framePosition = startFrame
            }

            let totalDuration = Double(sliceFrames) / sr
            let maxAnalyzeSeconds = 600.0 // 10 min cap (~26 MB at 11,025 Hz Float32 mono)
            let maxSourceFrames = Int(min(Double(sliceFrames), sr * maxAnalyzeSeconds))
            let wasTruncated = Double(sliceFrames) > sr * maxAnalyzeSeconds
            guard maxSourceFrames > 2_048 else { return nil }

            let targetRate = TrackAnalyzer.analysisSampleRate
            guard let targetFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: targetRate,
                channels: 1,
                interleaved: false
            ) else { return nil }

            let chunkSize: AVAudioFrameCount = 16_384
            let outChunkCapacity = AVAudioFrameCount(max(4_096, Int((Double(chunkSize) * (targetRate / sr)).rounded(.up)) + 512))
            guard let readBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunkSize),
                  let converter = AVAudioConverter(from: format, to: targetFormat),
                  let monoBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outChunkCapacity) else {
                return nil
            }

            let expectedSamples = Int((Double(maxSourceFrames) * (targetRate / sr)).rounded(.up))
            var monoSamples: [Float] = []
            monoSamples.reserveCapacity(min(expectedSamples, 7_000_000))
            var framesRemaining = maxSourceFrames

            while framesRemaining > 0 && !Task.isCancelled {
                let toRead = AVAudioFrameCount(min(Int(chunkSize), framesRemaining))
                readBuffer.frameLength = 0
                do {
                    try file.read(into: readBuffer, frameCount: toRead)
                } catch {
                    break
                }
                let got = readBuffer.frameLength
                if got == 0 { break }
                framesRemaining -= Int(got)

                monoBuffer.frameLength = 0
                var provided = false
                var convErr: NSError?
                _ = converter.convert(to: monoBuffer, error: &convErr) { _, outStatus in
                    if provided {
                        outStatus.pointee = .noDataNow
                        return nil
                    }
                    provided = true
                    outStatus.pointee = .haveData
                    return readBuffer
                }
                if let ptr = monoBuffer.floatChannelData?[0], monoBuffer.frameLength > 0 {
                    monoSamples.append(contentsOf: UnsafeBufferPointer(start: ptr, count: Int(monoBuffer.frameLength)))
                }
            }

            guard !Task.isCancelled, monoSamples.count > 2_048 else { return nil }
            let analyzed = await TrackAnalyzer.analyzeMonoPCM(
                monoSamples,
                sampleRate: targetRate,
                duration: totalDuration
            )
            guard !Task.isCancelled else { return nil }
            if wasTruncated {
                // Zero mixOutTime on truncated long tracks so AutoMixPlanner falls back cleanly to duration - crossfade.
                return TrackAnalysisResult(
                    duration: analyzed.duration,
                    bpm: analyzed.bpm,
                    beatInterval: analyzed.beatInterval,
                    firstBeat: analyzed.firstBeat,
                    beatConfidence: analyzed.beatConfidence,
                    key: analyzed.key,
                    keyConfidence: analyzed.keyConfidence,
                    audibleStartTime: analyzed.audibleStartTime,
                    mixInTime: analyzed.mixInTime,
                    mixOutTime: 0,
                    introEndTime: analyzed.introEndTime,
                    outroStartTime: 0,
                    contentEndTime: totalDuration,
                    loudnessLufs: analyzed.loudnessLufs,
                    peakDbfs: analyzed.peakDbfs,
                    dynamicRangeDb: analyzed.dynamicRangeDb,
                    vocalProbability: analyzed.vocalProbability,
                    beats: analyzed.beats,
                    downbeats: analyzed.downbeats,
                    phraseBoundaries: analyzed.phraseBoundaries
                )
            }
            return analyzed
        }
        return await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
    }
}
