// ReChordAudio — Producer-thread click-free Skip Silence processor & lock-free timeline sync.
// Keeps all silence analysis off CoreAudio's real-time render callback while delivering
// exact, non-premature skipped-frame clock advancement when buffered audio drains.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Darwin
import Foundation
import Synchronization

/// Output of one producer-thread silence-filtering pass over an in-place stereo planar PCM chunk.
public struct SkipSilenceChunkResult: Sendable, Equatable {
    /// Number of audible/kept frames compacted at the front of `left` and `right`.
    public let emittedFrames: Int
    /// Number of silent frames dropped from this chunk.
    public let skippedFrames: Int

    public init(emittedFrames: Int, skippedFrames: Int) {
        self.emittedFrames = emittedFrames
        self.skippedFrames = skippedFrames
    }
}

/// Lock-free, per-generation SPSC marker ring that synchronizes producer-thread skipped silence frames
/// with CoreAudio's real-time render thread so `AtomicTransportCounters` advances at the exact audible
/// moment and never triggers premature track end while audible frames remain in `AudioRingBuffer`.
///
/// Uses 8 independent generation slots (mirroring `AtomicTransportCounters` `kGenSlots`) so a late
/// producer or consumer from generation `G1` can never clobber indices or leak markers into `G2`.
/// Zero locks, zero allocations, zero ARC mutations on the RT thread.
public final class SkipSilenceTimelineSync: @unchecked Sendable {
    private static let genSlotCount = 8
    private static let genSlotMask = genSlotCount - 1
    private static let capacity = 2048
    private static let mask = capacity - 1

    // Flat unmanaged buffers: zero Swift ARC retain/release operations on CoreAudio's RT thread.
    private let generations: UnsafeMutablePointer<Atomic<UInt64>>
    private let producedRingFrames: UnsafeMutablePointer<Atomic<Int64>>
    private let consumedRingFrames: UnsafeMutablePointer<Atomic<Int64>>
    private let writeIndices: UnsafeMutablePointer<Atomic<Int>>
    private let readIndices: UnsafeMutablePointer<Atomic<Int>>
    /// Producer-thread-only overflow accumulators (one per generation slot).
    private let producerOverflowSkipped: UnsafeMutablePointer<Int64>
    /// Flat `genSlotCount * capacity` marker ring storage.
    private let triggerFrames: UnsafeMutablePointer<Int64>
    private let skippedCounts: UnsafeMutablePointer<Int64>

    public init() {
        let n = Self.genSlotCount
        let totalMarkers = n * Self.capacity
        self.generations = .allocate(capacity: n)
        self.producedRingFrames = .allocate(capacity: n)
        self.consumedRingFrames = .allocate(capacity: n)
        self.writeIndices = .allocate(capacity: n)
        self.readIndices = .allocate(capacity: n)
        self.producerOverflowSkipped = .allocate(capacity: n)
        self.triggerFrames = .allocate(capacity: totalMarkers)
        self.skippedCounts = .allocate(capacity: totalMarkers)

        for i in 0..<n {
            generations.advanced(by: i).initialize(to: Atomic<UInt64>(0))
            producedRingFrames.advanced(by: i).initialize(to: Atomic<Int64>(0))
            consumedRingFrames.advanced(by: i).initialize(to: Atomic<Int64>(0))
            writeIndices.advanced(by: i).initialize(to: Atomic<Int>(0))
            readIndices.advanced(by: i).initialize(to: Atomic<Int>(0))
            producerOverflowSkipped.advanced(by: i).initialize(to: 0)
        }
        triggerFrames.initialize(repeating: 0, count: totalMarkers)
        skippedCounts.initialize(repeating: 0, count: totalMarkers)
    }

    deinit {
        let n = Self.genSlotCount
        generations.deinitialize(count: n)
        producedRingFrames.deinitialize(count: n)
        consumedRingFrames.deinitialize(count: n)
        writeIndices.deinitialize(count: n)
        readIndices.deinitialize(count: n)
        generations.deallocate()
        producedRingFrames.deallocate()
        consumedRingFrames.deallocate()
        writeIndices.deallocate()
        readIndices.deallocate()
        producerOverflowSkipped.deallocate()
        triggerFrames.deallocate()
        skippedCounts.deallocate()
    }

    /// Resets the dedicated slot for `generation` on the control thread.
    /// Invalidates the slot's generation first, zeroes all cursors/indices, and publishes
    /// `generation` last with release ordering so the RT thread never observes half-reset state.
    public func reset(generation: UInt64) {
        guard generation > 0 else { return }
        let idx = Int(generation & UInt64(Self.genSlotMask))
        generations[idx].store(0, ordering: .releasing)
        producedRingFrames[idx].store(0, ordering: .relaxed)
        consumedRingFrames[idx].store(0, ordering: .relaxed)
        writeIndices[idx].store(0, ordering: .relaxed)
        readIndices[idx].store(0, ordering: .relaxed)
        producerOverflowSkipped[idx] = 0
        generations[idx].store(generation, ordering: .releasing)
    }

    /// Records audible frames successfully written into `AudioRingBuffer` (producer thread).
    @inline(__always)
    public func recordProduced(frames: Int, generation: UInt64) {
        guard frames > 0, generation > 0 else { return }
        let idx = Int(generation & UInt64(Self.genSlotMask))
        guard generations[idx].load(ordering: .acquiring) == generation else { return }
        if producerOverflowSkipped[idx] > 0 {
            tryFlushOverflow(slotIndex: idx)
        }
        _ = producedRingFrames[idx].wrappingAdd(Int64(frames), ordering: .relaxed)
    }

    /// Enqueues skipped silent frames anchored at the current producer ring cursor (producer thread).
    /// When the consumer drains up to that cursor, the skipped frames are added to the transport clock.
    public func recordSkipped(frames: Int, generation: UInt64) {
        guard frames > 0, generation > 0 else { return }
        let idx = Int(generation & UInt64(Self.genSlotMask))
        guard generations[idx].load(ordering: .acquiring) == generation else { return }

        let totalToRecord = producerOverflowSkipped[idx] &+ Int64(frames)
        let trigger = producedRingFrames[idx].load(ordering: .relaxed)
        let w = writeIndices[idx].load(ordering: .relaxed)
        let r = readIndices[idx].load(ordering: .acquiring)
        let nextW = (w + 1) & Self.mask
        if nextW == r {
            // Marker ring transiently full: coalesce on producer thread without dropping frames.
            producerOverflowSkipped[idx] = totalToRecord
            return
        }
        producerOverflowSkipped[idx] = 0
        let base = idx * Self.capacity
        triggerFrames[base + w] = trigger
        skippedCounts[base + w] = totalToRecord
        writeIndices[idx].store(nextW, ordering: .releasing)
    }

    /// Advances the consumer's rendered ring cursor and returns any skipped silence frames whose
    /// trigger point has now passed the audio output (CoreAudio RT thread — strictly lock-free & ARC-free).
    @inline(__always)
    public func consumeAndDrainSkipped(renderedFrames: Int, generation: UInt64) -> Int64 {
        guard generation > 0 else { return 0 }
        let idx = Int(generation & UInt64(Self.genSlotMask))
        guard generations[idx].load(ordering: .acquiring) == generation else { return 0 }

        let consumed: Int64
        if renderedFrames > 0 {
            consumed = consumedRingFrames[idx].wrappingAdd(Int64(renderedFrames), ordering: .relaxed).newValue
        } else {
            consumed = consumedRingFrames[idx].load(ordering: .relaxed)
        }

        var r = readIndices[idx].load(ordering: .relaxed)
        let w = writeIndices[idx].load(ordering: .acquiring)
        let base = idx * Self.capacity
        var totalSkipped: Int64 = 0
        while r != w {
            if triggerFrames[base + r] <= consumed {
                totalSkipped &+= skippedCounts[base + r]
                r = (r + 1) & Self.mask
            } else {
                break
            }
        }
        if totalSkipped > 0 {
            readIndices[idx].store(r, ordering: .releasing)
        }
        return totalSkipped
    }

    @inline(__always)
    private func tryFlushOverflow(slotIndex idx: Int) {
        let pending = producerOverflowSkipped[idx]
        guard pending > 0 else { return }
        let w = writeIndices[idx].load(ordering: .relaxed)
        let r = readIndices[idx].load(ordering: .acquiring)
        let nextW = (w + 1) & Self.mask
        guard nextW != r else { return }
        producerOverflowSkipped[idx] = 0
        let base = idx * Self.capacity
        triggerFrames[base + w] = producedRingFrames[idx].load(ordering: .relaxed)
        skippedCounts[base + w] = pending
        writeIndices[idx].store(nextW, ordering: .releasing)
    }
}

/// Producer-thread click-free silence suppressor.
/// Detects sustained silence below `-48 dBFS` lasting longer than `minSilenceDurationSeconds` (default 250 ms),
/// compacts audible sub-windows in-place with zero heap allocations, and applies short (~10 ms) raised-cosine
/// micro-fades at skip boundaries (persisting seamlessly across arbitrary chunk boundaries).
public struct SkipSilenceProcessor: Sendable {
    /// Linear peak threshold corresponding to approximately `-48 dBFS`.
    public let linearThreshold: Float
    /// Minimum consecutive silence duration before skipping engages (avoids eating musical rests).
    public let minSilenceDurationSeconds: Double
    /// Raised-cosine micro-fade length applied on skip entry/exit.
    public let rampDurationSeconds: Double

    private var consecutiveSilentFrames: Int = 0
    private var isSkipping: Bool = false
    private var fadeInTotalFrames: Int = 0
    private var fadeInAppliedFrames: Int = 0
    private var hasEmittedAnyAudio: Bool = false

    public init(
        linearThreshold: Float = 0.004,
        minSilenceDurationSeconds: Double = 0.250,
        rampDurationSeconds: Double = 0.010
    ) {
        self.linearThreshold = max(0.0001, linearThreshold)
        self.minSilenceDurationSeconds = max(0.05, minSilenceDurationSeconds)
        self.rampDurationSeconds = max(0.002, rampDurationSeconds)
    }

    public mutating func reset() {
        consecutiveSilentFrames = 0
        isSkipping = false
        fadeInTotalFrames = 0
        fadeInAppliedFrames = 0
        hasEmittedAnyAudio = false
    }

    /// Processes stereo planar PCM in-place. Kept frames are compacted to `0..<result.emittedFrames`.
    /// Runs strictly on the decoder/producer thread; allocates zero heap memory.
    public mutating func processInPlace(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int,
        sampleRate: Double,
        enabled: Bool
    ) -> SkipSilenceChunkResult {
        guard frameCount > 0 else {
            return SkipSilenceChunkResult(emittedFrames: 0, skippedFrames: 0)
        }
        guard enabled, sampleRate.isFinite, sampleRate >= 8_000 else {
            if isSkipping || consecutiveSilentFrames > 0 || fadeInTotalFrames > 0 {
                consecutiveSilentFrames = 0
                isSkipping = false
                fadeInTotalFrames = 0
                fadeInAppliedFrames = 0
            }
            hasEmittedAnyAudio = true
            return SkipSilenceChunkResult(emittedFrames: frameCount, skippedFrames: 0)
        }

        let windowFrames = max(64, Int((sampleRate * 0.010).rounded()))
        let minSilenceFrames = max(windowFrames * 2, Int((sampleRate * minSilenceDurationSeconds).rounded()))
        let rampFrames = max(32, min(windowFrames, Int((sampleRate * rampDurationSeconds).rounded())))
        let distinctRight = (right != left)

        var readOffset = 0
        var writeOffset = 0
        var skippedFrames = 0

        while readOffset < frameCount {
            let subCount = min(windowFrames, frameCount - readOffset)
            var peak: Float = 0
            for i in 0..<subCount {
                let l = abs(left[readOffset + i])
                if l > peak { peak = l }
                if distinctRight {
                    let r = abs(right[readOffset + i])
                    if r > peak { peak = r }
                }
            }

            if peak < linearThreshold {
                consecutiveSilentFrames += subCount
                // Leading silence before any audible audio can engage skipping faster (after ~125 ms),
                // while mid-track silence waits for the full minSilenceFrames grace period.
                let engageLimit = hasEmittedAnyAudio ? minSilenceFrames : max(windowFrames, minSilenceFrames / 2)
                if consecutiveSilentFrames > engageLimit {
                    if !isSkipping {
                        // Apply a smooth fade-out tail to the most recently kept frames to avoid clicks.
                        let fadeLen = min(rampFrames, writeOffset)
                        if fadeLen > 1 {
                            let start = writeOffset - fadeLen
                            for i in 0..<fadeLen {
                                let t = Float(i) / Float(fadeLen - 1)
                                let gain = 0.5 * (1.0 + cos(Float.pi * t))
                                left[start + i] *= gain
                                if distinctRight {
                                    right[start + i] *= gain
                                }
                            }
                        }
                        isSkipping = true
                        fadeInTotalFrames = rampFrames
                        fadeInAppliedFrames = 0
                    }
                    skippedFrames += subCount
                } else {
                    copyWindowIfNeeded(left: left, right: right, distinctRight: distinctRight, from: readOffset, to: writeOffset, count: subCount)
                    applyPendingFadeIn(left: left, right: right, distinctRight: distinctRight, offset: writeOffset, count: subCount)
                    writeOffset += subCount
                }
            } else {
                consecutiveSilentFrames = 0
                isSkipping = false
                hasEmittedAnyAudio = true
                copyWindowIfNeeded(left: left, right: right, distinctRight: distinctRight, from: readOffset, to: writeOffset, count: subCount)
                applyPendingFadeIn(left: left, right: right, distinctRight: distinctRight, offset: writeOffset, count: subCount)
                writeOffset += subCount
            }

            readOffset += subCount
        }

        return SkipSilenceChunkResult(emittedFrames: writeOffset, skippedFrames: skippedFrames)
    }

    @inline(__always)
    private mutating func applyPendingFadeIn(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        distinctRight: Bool,
        offset: Int,
        count: Int
    ) {
        guard fadeInTotalFrames > 1, fadeInAppliedFrames < fadeInTotalFrames else { return }
        let remaining = fadeInTotalFrames - fadeInAppliedFrames
        let stepCount = min(remaining, count)
        let denom = Float(fadeInTotalFrames - 1)
        for i in 0..<stepCount {
            let t = Float(fadeInAppliedFrames + i) / denom
            let gain = 0.5 * (1.0 - cos(Float.pi * t))
            left[offset + i] *= gain
            if distinctRight {
                right[offset + i] *= gain
            }
        }
        fadeInAppliedFrames += stepCount
        if fadeInAppliedFrames >= fadeInTotalFrames {
            fadeInTotalFrames = 0
            fadeInAppliedFrames = 0
        }
    }

    @inline(__always)
    private func copyWindowIfNeeded(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        distinctRight: Bool,
        from readOffset: Int,
        to writeOffset: Int,
        count: Int
    ) {
        guard readOffset != writeOffset, count > 0 else { return }
        let byteCount = count * MemoryLayout<Float>.size
        memmove(left.advanced(by: writeOffset), left.advanced(by: readOffset), byteCount)
        if distinctRight {
            memmove(right.advanced(by: writeOffset), right.advanced(by: readOffset), byteCount)
        }
    }
}
