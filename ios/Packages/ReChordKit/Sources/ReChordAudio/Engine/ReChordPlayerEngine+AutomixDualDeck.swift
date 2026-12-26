// ReChordPlayerEngine — Lock-free dual-deck AutoMix pre-decoder, visual state feed & MixViewPopup builder.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import AVFAudio
import AVFoundation
import Foundation
import ReChordCore
import ReChordDSP

extension ReChordPlayerEngine {
    /// Cancels any active AutoMix visual transition & dual-deck mix when the user scrubs or skips manually
    /// (matches Android `PlayerHost.onAutoMixScrubIntent`).
    public func cancelAutomixVisualForScrub() {
        disarmAutomixSecondaryDeck()
        if automixVisualState != nil {
            automixVisualState = nil
        }
        if automixLiveStatus != nil {
            automixLiveStatus = nil
            if playbackFadeTask == nil && !isSleepTimerFadingOut {
                restoreUnityOutputVolume()
            }
        }
        automixActiveWindow = nil
    }

    /// Disarms and cancels any armed secondary AutoMix deck without disturbing the primary track.
    internal func disarmAutomixSecondaryDeck() {
        automixSecondaryDecodeTask?.cancel()
        automixSecondaryDecodeTask = nil
        automixSecondaryArmedSongId = nil
        automixSecondaryStartSeconds = 0
        renderState.dualDeck.disarm()
    }

    /// Consumes and returns a pending beat-aligned AutoMix handoff start offset for `song`, if armed.
    /// Always clears any stale pending offset even on mismatch so aborted handoffs never leak into later tracks.
    internal func consumePendingAutomixStartOffset(for song: Song) -> Double {
        let matched = automixPendingStartOffsetSongId == song.videoId
        let offset = matched ? max(0, automixPendingStartOffsetSeconds) : 0
        automixPendingStartOffsetSongId = nil
        automixPendingStartOffsetSeconds = 0
        return offset
    }

    /// Clears any armed handoff start offset (used on stop, manual skip, seek, queue mutation, or Pure Path).
    internal func clearPendingAutomixStartOffset() {
        automixPendingStartOffsetSongId = nil
        automixPendingStartOffsetSeconds = 0
    }

    /// Rebuilds the dual-deck `MixTransitionViewModel` consumed by `MixViewPopup`.
    internal func rebuildAutomixMixViewModel(
        outgoing: Song,
        incoming: Song,
        summary: AutomixUpcomingSummary,
        analysing: Bool
    ) {
        let outDur = clock.duration > 0 ? clock.duration : (outgoing.durationSeconds ?? 0)
        let inDur = incoming.durationSeconds ?? automixAnalysisCache[incoming.videoId]?.duration ?? outDur
        let outKey = automixAnalysisCache[outgoing.videoId]?.key ?? ""
        let inKey = automixAnalysisCache[incoming.videoId]?.key ?? ""
        automixMixViewModel = MixTransitionViewModel.build(
            outgoingSong: outgoing,
            incomingSong: incoming,
            outgoingDurationSeconds: max(1.0, outDur),
            incomingDurationSeconds: max(1.0, inDur),
            summary: summary,
            outgoingKey: outKey,
            incomingKey: inKey,
            analysing: analysing
        )
    }

    /// Arms the lock-free secondary CoreAudio deck (`renderState.dualDeck.secondaryRing`) with the
    /// incoming local/downloaded track starting at `plan.incomingMixInSeconds` so both tracks overlap
    /// seamlessly with zero main-thread I/O or RT allocations.
    internal func armAutomixSecondaryDeckIfReady(incoming: Song, plan: AutoMixPlan) {
        guard !usingRemoteTransport,
              isAutomixCurrentlyAllowed,
              automixSecondaryArmedSongId != incoming.videoId,
              let fileURL = incoming.localURL,
              fileURL.isFileURL else {
            return
        }
        // Skip WebM/Opus files (decoded via custom demuxer) on secondary AVAudioFile deck.
        if ProgressiveWebMOpusStream.shouldUseWebMOpusStreamer(
            codecName: incoming.codecName ?? "",
            mimeType: "",
            url: fileURL
        ) {
            return
        }

        disarmAutomixSecondaryDeck()
        let token = DecodeCancellationToken()
        automixSecondaryDecodeTask = token
        automixSecondaryArmedSongId = incoming.videoId
        let cueBase = max(0, incoming.cueStartSeconds ?? 0)
        let mixInOffset = max(0, plan.incomingMixInSeconds)
        automixSecondaryStartSeconds = mixInOffset
        let targetRate = engineSampleRate > 0 ? engineSampleRate : 48_000
        let maxBlendDecodeSeconds = min(20.0, max(6.0, plan.crossfadeDurationSeconds + 6.0))
        let dualDeck = renderState.dualDeck
        let mixGen = dualDeck.prepareForNewMix(resetRingImmediately: false)

        Self.secondaryDecodeQueue.async {
            Self.decodeSecondaryDeckBlocking(
                url: fileURL,
                startSeconds: cueBase + mixInOffset,
                maxDurationSeconds: maxBlendDecodeSeconds,
                targetSampleRate: targetRate,
                dualDeck: dualDeck,
                generation: mixGen,
                token: token
            )
        }
    }

    /// Blocking producer loop running strictly on `secondaryDecodeQueue` (never main thread or RT thread).
    private nonisolated static func decodeSecondaryDeckBlocking(
        url: URL,
        startSeconds: Double,
        maxDurationSeconds: Double,
        targetSampleRate: Double,
        dualDeck: DualDeckMixState,
        generation: UInt64,
        token: DecodeCancellationToken
    ) {
        guard !token.isCancelled else { return }
        guard dualDeck.beginProducer(generation: generation) else { return }
        let ring = dualDeck.secondaryRing
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        guard let file = try? AVAudioFile(forReading: url) else { return }
        let fileFormat = file.processingFormat
        let srcRate = fileFormat.sampleRate
        guard srcRate >= 8_000, srcRate <= 384_000 else { return }

        let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: targetSampleRate,
            channels: 2,
            interleaved: false
        )
        guard let targetFormat else { return }

        let startFrame = AVAudioFramePosition(max(0, min(Double(file.length), (startSeconds * srcRate).rounded())))
        if startFrame < file.length {
            file.framePosition = startFrame
        } else {
            return
        }

        let maxTargetFrames = Int64((maxDurationSeconds * targetSampleRate).rounded())
        var writtenTotal: Int64 = 0
        let readChunk: AVAudioFrameCount = 4_096
        let outChunk = AVAudioFrameCount(max(4_096, Int((Double(readChunk) * (targetSampleRate / srcRate)).rounded(.up)) + 512))
        guard let readBuf = AVAudioPCMBuffer(pcmFormat: fileFormat, frameCapacity: readChunk),
              let outBuf = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outChunk),
              let converter = AVAudioConverter(from: fileFormat, to: targetFormat) else {
            return
        }

        let minSpaceThreshold = min(Int(readChunk * 2), 8_192)
        while !token.isCancelled && writtenTotal < maxTargetFrames {
            if ring.availableWriteFrames < minSpaceThreshold {
                Thread.sleep(forTimeInterval: 0.06)
                continue
            }
            readBuf.frameLength = 0
            do {
                try file.read(into: readBuf, frameCount: readChunk)
            } catch {
                break
            }
            if readBuf.frameLength == 0 { break }

            outBuf.frameLength = 0
            var provided = false
            var convErr: NSError?
            _ = converter.convert(to: outBuf, error: &convErr) { _, status in
                if provided {
                    status.pointee = .noDataNow
                    return nil
                }
                provided = true
                status.pointee = .haveData
                return readBuf
            }
            let frames = Int(outBuf.frameLength)
            guard frames > 0, let channels = outBuf.floatChannelData else { continue }
            let left = channels[0]
            let right = outBuf.format.channelCount >= 2 ? channels[1] : channels[0]

            var offset = 0
            while offset < frames && !token.isCancelled {
                let wrote = ring.writePlanar(
                    left: left.advanced(by: offset),
                    right: right.advanced(by: offset),
                    frameCount: frames - offset
                )
                if wrote > 0 {
                    offset += wrote
                    writtenTotal += Int64(wrote)
                } else {
                    Thread.sleep(forTimeInterval: 0.01)
                }
            }
        }
    }
}
