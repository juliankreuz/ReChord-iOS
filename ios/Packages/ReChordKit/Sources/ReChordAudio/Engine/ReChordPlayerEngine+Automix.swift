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
    }

    // MARK: - AutoMix Planning & Live Mixing Clock

    /// Refreshes the planned AutoMix transition for the active track → next queued track.
    public func refreshAutomixPlanIfNeeded() {
        automixTask?.cancel()
        automixTask = nil
        if automixLiveStatus != nil {
            automixLiveStatus = nil
            restoreUnityOutputVolume()
        }
        automixActivePlan = nil
        automixTransitionTriggeredForSongId = nil

        guard settings.automixEnabled,
              !isEffectivePurePathActive,
              let outgoing = currentSong,
              let nextIdx = queue.nextIndex(manual: false),
              queue.items.indices.contains(nextIdx) else {
            upcomingAutomixSummary = nil
            isAnalyzingAutomix = false
            return
        }

        // Respect Stop After Track / End of Track boundaries: never plan a blend past a stop point.
        if sleepTimerEndOfTrack || sleepTimerStopAfterEntryId == outgoing.id {
            upcomingAutomixSummary = nil
            isAnalyzingAutomix = false
            return
        }

        let outDuration = max(clock.duration, outgoing.durationSeconds ?? 0)
        // Wait until stream/file duration is known before publishing an active mix-out cue;
        // otherwise outgoingMixOutSeconds would collapse to 0s and fade out immediately.
        guard outDuration > 8.0 else {
            upcomingAutomixSummary = nil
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
        automixActivePlan = immediatePlan
        upcomingAutomixSummary = immediatePlan.upcomingSummary(outgoingSongId: outgoing.videoId, incomingSong: incoming)

        // If either local/cached file is unanalyzed, analyze off-main-thread.
        let outFileURL = (cachedOut == nil) ? outgoing.localURL : nil
        let inFileURL = (cachedIn == nil) ? incoming.localURL : nil
        guard outFileURL != nil || inFileURL != nil else {
            isAnalyzingAutomix = false
            return
        }

        isAnalyzingAutomix = true
        automixTask = Task { @MainActor [weak self] in
            async let outAnalyzed = Self.analyzeOptionalLocalFileOffMain(outFileURL)
            async let inAnalyzed = Self.analyzeOptionalLocalFileOffMain(inFileURL)
            let (outRes, inRes) = await (outAnalyzed, inAnalyzed)
            guard let self, !Task.isCancelled else { return }
            self.automixTask = nil
            self.isAnalyzingAutomix = false
            guard self.trackLoadGeneration == loadGen,
                  self.settings.automixEnabled,
                  !self.isEffectivePurePathActive else {
                return
            }
            if let outRes { self.storeAutomixAnalysis(outRes, for: outgoing.videoId) }
            if let inRes { self.storeAutomixAnalysis(inRes, for: incoming.videoId) }

            let refined = AutoMixPlanner.planTransition(
                outgoing: self.automixAnalysisCache[outgoing.videoId],
                incoming: self.automixAnalysisCache[incoming.videoId],
                outgoingDurationSeconds: max(self.clock.duration, outDuration),
                defaultCrossfadeSeconds: defaultCrossfade,
                options: self.settings.automixOptions
            )
            self.automixActivePlan = refined
            self.upcomingAutomixSummary = refined.upcomingSummary(
                outgoingSongId: outgoing.videoId,
                incomingSong: incoming
            )
        }
    }

    /// Updates live AutoMix phase, attenuation-only loudness ramp, and smooth transition handoff on clock ticks.
    internal func updateAutomixClockTick(currentTime: Double, duration: Double) {
        guard settings.automixEnabled,
              !isEffectivePurePathActive,
              duration > 8.0,
              let song = currentSong,
              !sleepTimerEndOfTrack,
              sleepTimerStopAfterEntryId != song.id,
              let plan = automixActivePlan else {
            if automixLiveStatus != nil {
                automixLiveStatus = nil
                restoreUnityOutputVolume()
            }
            return
        }

        let fadeDuration = max(2.0, min(12.0, plan.crossfadeDurationSeconds))
        let plannedOut = plan.outgoingMixOutSeconds > 0 ? plan.outgoingMixOutSeconds : max(0, duration - fadeDuration)
        let start = min(max(0, plannedOut), max(0, duration - 1.5))
        let end = min(duration, start + fadeDuration)
        guard end > start + 0.5, currentTime >= start else {
            if automixLiveStatus != nil {
                automixLiveStatus = nil
                restoreUnityOutputVolume()
            }
            return
        }

        let progress = min(max((currentTime - start) / (end - start), 0.0), 1.0)
        let nextStatus = plan.liveStatus(progress: progress)
        if let existing = automixLiveStatus {
            let phaseOrFlagsChanged = existing.phase != nextStatus.phase
                || existing.bassSwapActive != nextStatus.bassSwapActive
                || existing.filterActive != nextStatus.filterActive
            if phaseOrFlagsChanged || abs(existing.progress - nextStatus.progress) >= 0.04 {
                automixLiveStatus = nextStatus
            }
        } else {
            automixLiveStatus = nextStatus
        }

        // Smooth equal-power fade-out with attenuation-only loudness leveling (never boosting > 1.0).
        let (outGain, _) = AutoMixPlan.equalPowerGains(progress: progress)
        let loudnessScale = Float(pow(10.0, min(0.0, plan.outgoingGainDb) / 20.0))
        applyPlaybackOutputVolume(max(0.02, min(1.0, outGain * loudnessScale)))

        if progress >= 0.96 && automixTransitionTriggeredForSongId != song.id {
            automixTransitionTriggeredForSongId = song.id
            automixLiveStatus = nil
            restoreUnityOutputVolume()
            skipNext(manual: false)
        }
    }

    internal func storeAutomixAnalysis(_ result: TrackAnalysisResult, for videoId: String) {
        if automixAnalysisCache.count >= 64 {
            automixAnalysisCache.removeAll(keepingCapacity: true)
        }
        automixAnalysisCache[videoId] = result
    }

    private nonisolated static func analyzeOptionalLocalFileOffMain(_ url: URL?) async -> TrackAnalysisResult? {
        guard let url else { return nil }
        return await analyzeLocalFileOffMain(url)
    }

    /// Reads and downsamples mono PCM to `TrackAnalyzer.analysisSampleRate` (11,025 Hz) off the main actor
    /// and analyzes tempo, key, loudness, and cue points. Cooperates with structured task cancellation.
    private nonisolated static func analyzeLocalFileOffMain(_ url: URL) async -> TrackAnalysisResult? {
        let worker = Task.detached(priority: .utility) { () async -> TrackAnalysisResult? in
            guard !Task.isCancelled, url.isFileURL else { return nil }
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            guard let file = try? AVAudioFile(forReading: url) else { return nil }
            let format = file.processingFormat
            let sr = format.sampleRate
            guard sr >= 8_000, sr <= 384_000 else { return nil }

            let totalDuration = Double(file.length) / sr
            let maxAnalyzeSeconds = 600.0 // 10 min cap (~26 MB at 11,025 Hz Float32 mono)
            let maxSourceFrames = Int(min(Double(file.length), sr * maxAnalyzeSeconds))
            let wasTruncated = Double(file.length) > sr * maxAnalyzeSeconds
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
