// ReChordAudio — 100% lock-free real-time render state & background AVAudioFile decoder.
// Zero locks, zero allocations, and zero Swift ARC mutations inside CoreAudio's render callback.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import AVFAudio
import Darwin
import Foundation
import OSLog
import ReChordDSP
import Synchronization

/// Wait-free cancellation token for dedicated-queue blocking audio decode loops.
/// Prevents `Thread.sleep` / `NSCondition.wait` decode loops from occupying Swift's cooperative thread pool.
final class DecodeCancellationToken: Sendable {
    private let cancelled = Atomic<Bool>(false)

    var isCancelled: Bool {
        cancelled.load(ordering: .acquiring)
    }

    func cancel() {
        cancelled.store(true, ordering: .releasing)
    }
}

/// Wait-free, lock-free Mach monotonic clock helper for aligning CoreAudio render host timestamps
/// with UI display-link reads.
enum MachHostClock {
    private static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        if info.denom == 0 {
            info.numer = 1
            info.denom = 1
        }
        return info
    }()

    /// Forces one-time `mach_timebase_info` initialization off the real-time audio thread.
    static func warmUp() {
        _ = timebase
    }

    /// Converts Mach absolute ticks to microseconds without syscalls, locks, or overflow traps.
    @inline(__always)
    static func hostTimeToMicros(_ hostTime: UInt64) -> Int64 {
        let info = timebase
        let nanos: UInt64
        if info.numer == info.denom {
            nanos = hostTime
        } else {
            let d = UInt64(info.denom)
            let n = UInt64(info.numer)
            nanos = (hostTime / d) &* n &+ ((hostTime % d) &* n) / d
        }
        return Int64(bitPattern: nanos / 1_000)
    }

    @inline(__always)
    static func nowMicros() -> Int64 {
        hostTimeToMicros(mach_absolute_time())
    }
}

/// Snapshot of real-time playback transport counters sampled by the main-actor UI clock.
struct PlaybackRenderSnapshot: Sendable, Equatable {
    let seconds: Double
    let reachedEnd: Bool
    let isPlaying: Bool
}

/// Lock-free, allocation-free secondary deck mixer for real-time CoreAudio AutoMix overlap.
/// All buffers are preallocated once in `init` and freed in `deinit`. Render-thread state
/// (1-pole crossover/HPF scalars) is mutated exclusively inside CoreAudio's render callback.
final class DualDeckMixState: @unchecked Sendable {
    static let maxScratchFrames = 4_096

    let secondaryRing: AudioRingBuffer
    private let scratchLeft: UnsafeMutablePointer<Float>
    private let scratchRight: UnsafeMutablePointer<Float>

    private let activeFlag = Atomic<Bool>(false)
    private let resetFiltersFlag = Atomic<Bool>(false)
    private let mixGeneration = Atomic<UInt64>(0)
    private let readyGeneration = Atomic<UInt64>(0)
    private let outgoingGainBits = Atomic<UInt32>(Float(1.0).bitPattern)
    private let incomingGainBits = Atomic<UInt32>(Float(0.0).bitPattern)
    private let bassSwapBits = Atomic<UInt32>(Float(0.0).bitPattern)
    private let filterSweepBits = Atomic<UInt32>(Float(0.0).bitPattern)
    private let mixedFrameCount = Atomic<Int64>(0)

    // Render-thread-only 1-pole filter states (zero synchronization needed).
    private var outLpL: Float = 0
    private var outLpR: Float = 0
    private var inLpL: Float = 0
    private var inLpR: Float = 0
    private var outHpfLpL: Float = 0
    private var outHpfLpR: Float = 0

    init(minFrameCapacity: Int = 65_536) {
        self.secondaryRing = AudioRingBuffer(minFrameCapacity: minFrameCapacity)
        self.scratchLeft = .allocate(capacity: Self.maxScratchFrames)
        self.scratchRight = .allocate(capacity: Self.maxScratchFrames)
        self.scratchLeft.initialize(repeating: 0, count: Self.maxScratchFrames)
        self.scratchRight.initialize(repeating: 0, count: Self.maxScratchFrames)
    }

    deinit {
        scratchLeft.deallocate()
        scratchRight.deallocate()
    }

    var isActive: Bool {
        activeFlag.load(ordering: .acquiring)
    }

    var renderedMixedFrames: Int64 {
        mixedFrameCount.load(ordering: .acquiring)
    }

    @discardableResult
    func prepareForNewMix(resetRingImmediately: Bool = true) -> UInt64 {
        activeFlag.store(false, ordering: .releasing)
        let (_, newGen) = mixGeneration.wrappingAdd(1, ordering: .acquiringAndReleasing)
        outgoingGainBits.store(Float(1.0).bitPattern, ordering: .releasing)
        incomingGainBits.store(Float(0.0).bitPattern, ordering: .releasing)
        bassSwapBits.store(Float(0.0).bitPattern, ordering: .releasing)
        filterSweepBits.store(Float(0.0).bitPattern, ordering: .releasing)
        mixedFrameCount.store(0, ordering: .releasing)
        resetFiltersFlag.store(true, ordering: .releasing)
        if resetRingImmediately {
            secondaryRing.reset()
            readyGeneration.store(newGen, ordering: .releasing)
        }
        return newGen
    }

    /// Called strictly on the serial producer queue (`secondaryDecodeQueue`) before writing PCM,
    /// guaranteeing any prior cancelled producer has exited before `secondaryRing.reset()` runs.
    func beginProducer(generation: UInt64) -> Bool {
        guard mixGeneration.load(ordering: .acquiring) == generation else { return false }
        secondaryRing.reset()
        mixedFrameCount.store(0, ordering: .releasing)
        resetFiltersFlag.store(true, ordering: .releasing)
        readyGeneration.store(generation, ordering: .releasing)
        return true
    }

    func updateGains(outgoing: Float, incoming: Float, bassSwap: Float, filterSweep: Float, active: Bool) {
        let clampedOut = outgoing.isFinite ? min(1.0, max(0.0, outgoing)) : 1.0
        let clampedIn = incoming.isFinite ? min(1.0, max(0.0, incoming)) : 0.0
        let clampedBass = bassSwap.isFinite ? min(1.0, max(0.0, bassSwap)) : 0.0
        let clampedFilter = filterSweep.isFinite ? min(1.0, max(0.0, filterSweep)) : 0.0
        outgoingGainBits.store(clampedOut.bitPattern, ordering: .relaxed)
        incomingGainBits.store(clampedIn.bitPattern, ordering: .relaxed)
        bassSwapBits.store(clampedBass.bitPattern, ordering: .relaxed)
        filterSweepBits.store(clampedFilter.bitPattern, ordering: .relaxed)
        activeFlag.store(active, ordering: .releasing)
    }

    func disarm() {
        activeFlag.store(false, ordering: .releasing)
        _ = mixGeneration.wrappingAdd(1, ordering: .acquiringAndReleasing)
        secondaryRing.reset()
        outgoingGainBits.store(Float(1.0).bitPattern, ordering: .releasing)
        incomingGainBits.store(Float(0.0).bitPattern, ordering: .releasing)
        bassSwapBits.store(Float(0.0).bitPattern, ordering: .releasing)
        filterSweepBits.store(Float(0.0).bitPattern, ordering: .releasing)
        mixedFrameCount.store(0, ordering: .releasing)
        resetFiltersFlag.store(true, ordering: .releasing)
    }

    @inline(__always)
    private static func sanitizeSample(_ x: Float) -> Float {
        guard x.isFinite else { return 0 }
        return abs(x) < 1e-20 ? 0 : x
    }

    /// Called strictly on CoreAudio's real-time render thread.
    /// Zero locks, zero heap allocations, zero Objective-C/Swift ARC operations.
    @inline(__always)
    func mixInPlace(
        leftOut: UnsafeMutablePointer<Float>,
        rightOut: UnsafeMutablePointer<Float>,
        frameCount: Int,
        sampleRate: Double
    ) {
        guard activeFlag.load(ordering: .acquiring) else {
            secondaryRing.applyPendingFlush()
            return
        }
        let gen = mixGeneration.load(ordering: .acquiring)
        let producerReady = readyGeneration.load(ordering: .acquiring) == gen
        if resetFiltersFlag.exchange(false, ordering: .acquiring) {
            outLpL = 0; outLpR = 0
            inLpL = 0; inLpR = 0
            outHpfLpL = 0; outHpfLpR = 0
        }

        let outGain = Float(bitPattern: outgoingGainBits.load(ordering: .relaxed))
        let inGain = Float(bitPattern: incomingGainBits.load(ordering: .relaxed))
        let bassSwap = Float(bitPattern: bassSwapBits.load(ordering: .relaxed))
        let filterSweep = Float(bitPattern: filterSweepBits.load(ordering: .relaxed))

        let sr = max(8_000.0, sampleRate)
        // 1-pole low-band crossover (~180 Hz) for bass swap
        let bassAlpha = Float(1.0 - exp(-2.0 * Double.pi * 180.0 / sr))
        // Sweeping high-pass cutoff (60 Hz -> 1,400 Hz) for Rise / DJ Filter blends
        let hpfCutoff = 60.0 + Double(filterSweep) * 1_340.0
        let hpfAlpha = Float(1.0 - exp(-2.0 * Double.pi * hpfCutoff / sr))
        let useBass = bassSwap > 0.01
        let useFilter = filterSweep > 0.02

        var offset = 0
        var totalMixed = 0
        while offset < frameCount {
            let chunk = min(frameCount - offset, Self.maxScratchFrames)
            let secRead = producerReady
                ? secondaryRing.readPlanar(left: scratchLeft, right: scratchRight, frameCount: chunk)
                : 0
            totalMixed += secRead

            for i in 0..<chunk {
                let idx = offset + i
                var oL = Self.sanitizeSample(leftOut[idx])
                var oR = Self.sanitizeSample(rightOut[idx])
                var iL: Float = i < secRead ? Self.sanitizeSample(scratchLeft[i]) : 0
                var iR: Float = i < secRead ? Self.sanitizeSample(scratchRight[i]) : 0

                if useFilter {
                    outHpfLpL = Self.sanitizeSample(outHpfLpL + hpfAlpha * (oL - outHpfLpL))
                    outHpfLpR = Self.sanitizeSample(outHpfLpR + hpfAlpha * (oR - outHpfLpR))
                    let hpL = oL - outHpfLpL
                    let hpR = oR - outHpfLpR
                    oL = oL * (1.0 - filterSweep) + hpL * filterSweep
                    oR = oR * (1.0 - filterSweep) + hpR * filterSweep
                }

                if useBass {
                    outLpL = Self.sanitizeSample(outLpL + bassAlpha * (oL - outLpL))
                    outLpR = Self.sanitizeSample(outLpR + bassAlpha * (oR - outLpR))
                    inLpL = Self.sanitizeSample(inLpL + bassAlpha * (iL - inLpL))
                    inLpR = Self.sanitizeSample(inLpR + bassAlpha * (iR - inLpR))
                    let outHiL = oL - outLpL
                    let outHiR = oR - outLpR
                    let inHiL = iL - inLpL
                    let inHiR = iR - inLpR
                    // Duck outgoing bass and bring in incoming bass cleanly across swap window
                    let outBassScale = 1.0 - 0.85 * bassSwap
                    let inBassScale = 0.25 + 0.75 * bassSwap
                    oL = outHiL + outLpL * outBassScale
                    oR = outHiR + outLpR * outBassScale
                    iL = inHiL + inLpL * inBassScale
                    iR = inHiR + inLpR * inBassScale
                }

                var sumL = oL * outGain + iL * inGain
                var sumR = oR * outGain + iR * inGain
                if !sumL.isFinite { sumL = 0 }
                if !sumR.isFinite { sumR = 0 }
                // Soft clamp to prevent digital clipping during dense dual-deck overlaps
                if sumL > 1.0 { sumL = 1.0 } else if sumL < -1.0 { sumL = -1.0 }
                if sumR > 1.0 { sumR = 1.0 } else if sumR < -1.0 { sumR = -1.0 }
                leftOut[idx] = sumL
                rightOut[idx] = sumR
            }
            offset += chunk
        }
        if totalMixed > 0 && mixGeneration.load(ordering: .acquiring) == gen {
            mixedFrameCount.wrappingAdd(Int64(totalMixed), ordering: .relaxed)
        }
    }
}

/// Completely lock-free playback transport state shared between the UI/decoder and CoreAudio render callback.
/// Uses C++17 `std::atomic` via `AtomicTransportCounters` so the real-time audio thread never acquires
/// any mutex or lock on iOS 17.0+.
final class PlaybackRenderState: Sendable {
    let ring: AudioRingBuffer
    let dualDeck: DualDeckMixState
    let eq: RealtimeEqualizer
    let spatial: RealtimeSpatialAudio
    let spectrum: SpectrumAnalyzer
    let heardBass: HeardBassAnalyzer
    let skipTimeline: SkipSilenceTimelineSync
    private let counters: AtomicTransportCounters
    private let skipSilenceFlag = Atomic<Bool>(false)

    init(sampleRate: Double) {
        MachHostClock.warmUp()
        self.ring = AudioRingBuffer(minFrameCapacity: 131_072)
        self.dualDeck = DualDeckMixState(minFrameCapacity: 65_536)
        self.eq = RealtimeEqualizer(sampleRate: sampleRate)
        self.spatial = RealtimeSpatialAudio(sampleRate: sampleRate)
        self.spectrum = SpectrumAnalyzer(fftSize: 1024, bandCount: 32)
        self.heardBass = HeardBassAnalyzer()
        self.skipTimeline = SkipSilenceTimelineSync()
        self.counters = AtomicTransportCounters(sampleRate: sampleRate)
    }

    var isPlaying: Bool {
        counters.isPlaying
    }

    var isSkipSilenceEnabled: Bool {
        skipSilenceFlag.load(ordering: .acquiring)
    }

    func setSkipSilenceEnabled(_ enabled: Bool) {
        skipSilenceFlag.store(enabled, ordering: .releasing)
    }

    func setSpectrumEnabled(_ enabled: Bool) {
        counters.setSpectrumEnabled(enabled)
        if !enabled {
            heardBass.clear()
        }
    }

    var outputLatencyUs: Int64 {
        counters.outputLatencyUs
    }

    func setOutputLatencyUs(_ latencyUs: Int64) {
        counters.setOutputLatencyUs(max(0, latencyUs))
    }

    func configureTrack(sampleRate: Double, startFrame: Int64, totalFrames: Int64) -> UInt64 {
        // Flush ring BEFORE publishing the new generation so old-generation frames cannot credit
        // the new generation's SkipSilenceTimelineSync consumed cursor.
        ring.reset()
        dualDeck.disarm()
        let nextGen = counters.configure(sampleRate: sampleRate, startFrame: startFrame, totalFrames: totalFrames)
        skipTimeline.reset(generation: nextGen)
        eq.setSampleRate(sampleRate)
        spatial.setSampleRate(sampleRate)
        spatial.resetState()
        heardBass.clear()
        return nextGen
    }

    func setPlaying(_ playing: Bool) {
        counters.setPlaying(playing)
        if !playing {
            heardBass.clear()
        }
    }

    func markEOF(generation: UInt64) {
        counters.markEOF(generation: generation)
    }

    func currentGeneration() -> UInt64 {
        counters.currentGeneration
    }

    func playbackSnapshot() -> PlaybackRenderSnapshot {
        let snap = counters.snapshot()
        return PlaybackRenderSnapshot(
            seconds: snap.seconds,
            reachedEnd: snap.reachedEnd,
            isPlaying: snap.isPlaying
        )
    }

    /// Called strictly on CoreAudio's real-time render thread.
    /// Guaranteed lock-free, wait-free, allocation-free, and ARC-free.
    func render(
        frameCount: Int,
        leftOut: UnsafeMutablePointer<Float>,
        rightOut: UnsafeMutablePointer<Float>,
        sampleRate: Double = 48_000,
        hostTime: UInt64 = 0
    ) {
        guard counters.isPlaying else {
            // Apply any control-thread flush while paused so producer write capacity is reclaimed immediately.
            ring.applyPendingFlush()
            dualDeck.secondaryRing.applyPendingFlush()
            memset(leftOut, 0, frameCount * MemoryLayout<Float>.size)
            memset(rightOut, 0, frameCount * MemoryLayout<Float>.size)
            return
        }

        let renderGen = counters.currentGeneration
        let read = ring.readPlanar(left: leftOut, right: rightOut, frameCount: frameCount)
        if read < frameCount {
            let remaining = frameCount - read
            memset(leftOut.advanced(by: read), 0, remaining * MemoryLayout<Float>.size)
            memset(rightOut.advanced(by: read), 0, remaining * MemoryLayout<Float>.size)
        }

        let dueSkipped = skipTimeline.consumeAndDrainSkipped(renderedFrames: read, generation: renderGen)

        if read > 0 {
            dualDeck.mixInPlace(leftOut: leftOut, rightOut: rightOut, frameCount: read, sampleRate: sampleRate)
            eq.processPlanar(left: leftOut, right: rightOut, frameCount: read)
            spatial.processPlanar(left: leftOut, right: rightOut, frameCount: read)
            if counters.isSpectrumEnabled {
                spectrum.pushPlanar(left: leftOut, right: rightOut, frameCount: read)
                let baseTimeUs = hostTime > 0
                    ? MachHostClock.hostTimeToMicros(hostTime)
                    : MachHostClock.nowMicros()
                let clampedLatencyUs = max(0, min(10_000_000, counters.outputLatencyUs))
                let audibleTimeUs = baseTimeUs > (Int64.max - clampedLatencyUs)
                    ? Int64.max
                    : (baseTimeUs + clampedLatencyUs)
                heardBass.observePlanar(
                    left: leftOut,
                    right: rightOut,
                    frameCount: read,
                    sampleRate: sampleRate,
                    firstFrameTimeUs: audibleTimeUs
                )
            }
            counters.advanceRendered(frames: Int64(read) + dueSkipped, generation: renderGen)
        } else {
            if dueSkipped > 0 {
                counters.advanceRendered(frames: dueSkipped, generation: renderGen)
            }
            counters.checkEOFEnd(generation: renderGen)
        }
    }
}

/// Background audio producer decoding from `AVAudioFile` into `PlaybackRenderState`'s SPSC ring buffer.
enum AudioTrackDecoder {
    /// Computes power-saving sleep duration when the SPSC ring buffer has plenty of buffered audio.
    /// Keeps generous headroom against underruns (even at 384 kHz bit-perfect PCM) while cutting
    /// CPU thread wakeups by >85% during playback and >95% while paused.
    static func idleSleepInterval(isPlaying: Bool, bufferedFrames: Int, sampleRate: Double) -> TimeInterval {
        if !isPlaying {
            return 0.15
        }
        let safeRate = max(8_000.0, sampleRate)
        let bufferedSeconds = Double(max(0, bufferedFrames)) / safeRate
        return min(0.060, max(0.012, bufferedSeconds * 0.25))
    }

    /// Computes the output PCM buffer frame capacity needed for a given source-to-target sample rate
    /// conversion ratio so extreme upsampling (e.g., 44.1 kHz → 384 kHz = 8.7×) never truncates frames.
    static func requiredOutputFrameCapacity(
        inputFrames: AVAudioFrameCount,
        sourceSampleRate: Double,
        targetSampleRate: Double
    ) -> AVAudioFrameCount {
        let baseInput = max(1, Int(inputFrames))
        let ratio: Double
        if sourceSampleRate.isFinite, targetSampleRate.isFinite, sourceSampleRate > 0, targetSampleRate > 0 {
            ratio = max(1.0, targetSampleRate / sourceSampleRate)
        } else {
            ratio = 1.0
        }
        let scaled = Int(ceil(Double(baseInput) * ratio)) + 1024
        let capacity = min(262_144, max(baseInput * 4, scaled))
        return AVAudioFrameCount(capacity)
    }

    private static let logger = Logger(subsystem: "com.rechord.app", category: "AudioTrackDecoder")

    /// Writes a decoded stereo float PCM buffer into `renderState.ring`, applying optional Skip Silence
    /// compaction on the decoder thread and aborting cleanly on cancellation or generation change.
    private static func pushBufferToRing(
        _ bufferToPush: AVAudioPCMBuffer,
        sampleRate: Double,
        skipProcessor: inout SkipSilenceProcessor,
        generation: UInt64,
        renderState: PlaybackRenderState,
        cancellationToken: DecodeCancellationToken
    ) {
        guard let channels = bufferToPush.floatChannelData else { return }
        let leftPtr = channels[0]
        let rightPtr = bufferToPush.format.channelCount >= 2 ? channels[1] : channels[0]
        let rawTotal = Int(bufferToPush.frameLength)
        let result = skipProcessor.processInPlace(
            left: leftPtr,
            right: rightPtr,
            frameCount: rawTotal,
            sampleRate: sampleRate,
            enabled: renderState.isSkipSilenceEnabled
        )
        let total = result.emittedFrames
        var written = 0
        while written < total && !cancellationToken.isCancelled && renderState.currentGeneration() == generation {
            let n = renderState.ring.writePlanar(
                left: leftPtr.advanced(by: written),
                right: rightPtr.advanced(by: written),
                frameCount: total - written
            )
            if n > 0 {
                renderState.skipTimeline.recordProduced(frames: n, generation: generation)
                written += n
            }
            if written < total {
                Thread.sleep(forTimeInterval: renderState.isPlaying ? 0.012 : 0.15)
            }
        }
        if result.skippedFrames > 0 && !cancellationToken.isCancelled && renderState.currentGeneration() == generation {
            renderState.skipTimeline.recordSkipped(frames: result.skippedFrames, generation: generation)
        }
    }

    /// Decodes stereo Float32 PCM on a dedicated non-cooperative background decode queue.
    /// Uses mastering-grade `AVAudioConverter` only when source sample rate or channel layout differs.
    /// Only calls `renderState.markEOF` on clean normal EOF (never on cancellation, generation change,
    /// or decode/read errors — errors are delivered via `onError` instead).
    static func decodeLoop(
        url: URL,
        startFrame: AVAudioFramePosition,
        endFrame: AVAudioFramePosition,
        targetSampleRate: Double,
        generation: UInt64,
        renderState: PlaybackRenderState,
        cancellationToken: DecodeCancellationToken = DecodeCancellationToken(),
        onError: (@Sendable (String) -> Void)? = nil
    ) {
        let isStillActive: () -> Bool = {
            !cancellationToken.isCancelled && renderState.currentGeneration() == generation
        }

        let file: AVAudioFile
        do {
            file = try AVAudioFile(forReading: url)
        } catch {
            Self.logger.error("Failed to open audio file for decoding: \(error.localizedDescription, privacy: .public)")
            if isStillActive() {
                onError?("Unable to open audio file: \(error.localizedDescription)")
            }
            return
        }
        let srcFormat = file.processingFormat
        guard let dstFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: targetSampleRate,
            channels: 2,
            interleaved: false
        ) else {
            if isStillActive() {
                onError?("Unsupported output audio format.")
            }
            return
        }

        let needsConversion = abs(srcFormat.sampleRate - targetSampleRate) > 0.5 || srcFormat.channelCount != 2
        let converter: AVAudioConverter? = needsConversion ? AVAudioConverter(from: srcFormat, to: dstFormat) : nil
        if needsConversion && converter == nil {
            if isStillActive() {
                onError?("Unable to initialize audio sample-rate converter.")
            }
            return
        }
        if let converter {
            converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
            converter.sampleRateConverterAlgorithm = AVSampleRateConverterAlgorithm_Mastering
        }

        file.framePosition = max(0, min(file.length, startFrame))
        let chunkFrames: AVAudioFrameCount = 4096
        let outCapacity = requiredOutputFrameCapacity(
            inputFrames: chunkFrames,
            sourceSampleRate: srcFormat.sampleRate,
            targetSampleRate: targetSampleRate
        )
        guard let readBuffer = AVAudioPCMBuffer(pcmFormat: srcFormat, frameCapacity: chunkFrames),
              let outBuffer = AVAudioPCMBuffer(pcmFormat: dstFormat, frameCapacity: outCapacity) else {
            if isStillActive() {
                onError?("Unable to allocate audio decode buffers.")
            }
            return
        }

        var reachedNormalEOF = false
        var decodeErrorMessage: String? = nil
        var skipProcessor = SkipSilenceProcessor()

        while isStillActive() {
            let remainingFileFrames = endFrame - file.framePosition
            if remainingFileFrames <= 0 {
                reachedNormalEOF = true
                break
            }

            if renderState.ring.availableWriteFrames < Int(chunkFrames * 2) {
                let sleepSec = idleSleepInterval(
                    isPlaying: renderState.isPlaying,
                    bufferedFrames: renderState.ring.availableReadFrames,
                    sampleRate: targetSampleRate
                )
                Thread.sleep(forTimeInterval: sleepSec)
                continue
            }

            let framesToRead = AVAudioFrameCount(min(Int64(chunkFrames), remainingFileFrames))
            do {
                try file.read(into: readBuffer, frameCount: framesToRead)
            } catch {
                Self.logger.error("Audio file read failed during decode: \(error.localizedDescription, privacy: .public)")
                decodeErrorMessage = "Audio file read failed: \(error.localizedDescription)"
                break
            }
            if readBuffer.frameLength == 0 {
                reachedNormalEOF = true
                break
            }

            if let converter {
                var provided = false
                // Drain converter in case a single input block expands beyond one output buffer.
                while isStillActive() {
                    outBuffer.frameLength = 0
                    var convError: NSError?
                    let status = converter.convert(to: outBuffer, error: &convError) { _, outStatus in
                        if provided {
                            outStatus.pointee = .noDataNow
                            return nil
                        }
                        provided = true
                        outStatus.pointee = .haveData
                        return readBuffer
                    }
                    if status == .error || convError != nil {
                        let msg = convError?.localizedDescription ?? "Audio format conversion error."
                        Self.logger.error("Audio converter error: \(msg, privacy: .public)")
                        decodeErrorMessage = msg
                        break
                    }
                    if outBuffer.frameLength > 0 {
                        pushBufferToRing(
                            outBuffer,
                            sampleRate: targetSampleRate,
                            skipProcessor: &skipProcessor,
                            generation: generation,
                            renderState: renderState,
                            cancellationToken: cancellationToken
                        )
                    }
                    if status == .inputRanDry || status == .endOfStream || outBuffer.frameLength == 0 {
                        break
                    }
                }
                if decodeErrorMessage != nil {
                    break
                }
            } else {
                pushBufferToRing(
                    readBuffer,
                    sampleRate: targetSampleRate,
                    skipProcessor: &skipProcessor,
                    generation: generation,
                    renderState: renderState,
                    cancellationToken: cancellationToken
                )
            }
        }

        // On clean normal EOF, flush the converter's residual SRC/FIR tail before marking EOF.
        if reachedNormalEOF, decodeErrorMessage == nil, isStillActive(), let converter {
            for _ in 0..<16 where isStillActive() {
                outBuffer.frameLength = 0
                var convError: NSError?
                let status = converter.convert(to: outBuffer, error: &convError) { _, outStatus in
                    outStatus.pointee = .endOfStream
                    return nil
                }
                if status == .error || convError != nil {
                    break
                }
                if outBuffer.frameLength > 0 {
                    pushBufferToRing(
                        outBuffer,
                        sampleRate: targetSampleRate,
                        skipProcessor: &skipProcessor,
                        generation: generation,
                        renderState: renderState,
                        cancellationToken: cancellationToken
                    )
                }
                if status == .endOfStream || outBuffer.frameLength == 0 {
                    break
                }
            }
        }

        if let errorMsg = decodeErrorMessage {
            if isStillActive() {
                onError?(errorMsg)
            }
            return
        }

        if reachedNormalEOF && isStillActive() {
            renderState.markEOF(generation: generation)
        }
    }
}
