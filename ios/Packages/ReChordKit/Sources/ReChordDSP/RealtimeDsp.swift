// ReChordDSP — Real-time safe Swift wrappers for SPSC Ring Buffer, 20-slot EQ, and vDSP Spectrum Tap.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Accelerate
import Foundation
import ReChordCore
import ReChordLoopMixC

/// Real-time safe lock-free 20-slot Equalizer (12-band + Tone Pad or up to 20-band PEQ) + PeakLimiter engine.
/// Control thread calls `apply(...)`; audio thread calls `processPlanar(...)` without locks or allocations.
public final class RealtimeEqualizer: @unchecked Sendable {
    public let rawHandle: OpaquePointer

    public init(sampleRate: Double = 48_000) {
        let safeRate = (sampleRate.isFinite && sampleRate >= 8_000) ? sampleRate : 48_000
        guard let handle = rechord_eq_create(safeRate) else {
            preconditionFailure("Failed to allocate ReChordEqEngine")
        }
        self.rawHandle = handle
    }

    deinit {
        rechord_eq_destroy(rawHandle)
    }

    public func setSampleRate(_ sampleRate: Double) {
        guard sampleRate.isFinite, sampleRate >= 8_000 else { return }
        withExtendedLifetime(self) {
            rechord_eq_set_sample_rate(rawHandle, sampleRate)
        }
    }

    public func resetState() {
        withExtendedLifetime(self) {
            rechord_eq_reset_state(rawHandle)
        }
    }

    public func apply(
        enabled: Bool,
        curve: EqCurve,
        replayGainDb: Float = 0,
        limiterEnabled: Bool = true,
        balance: Float = 0
    ) {
        let count = curve.activeSlotCount
        var cSlots: [ReChordEqSlotC] = []
        cSlots.reserveCapacity(count)
        for i in 0..<count {
            cSlots.append(ReChordEqSlotC(
                kind: curve.kinds[i].rawValue,
                frequency_hz: curve.frequenciesHz[i],
                gain_db: curve.gainsDb[i],
                q: curve.qs[i]
            ))
        }
        withExtendedLifetime(self) {
            if cSlots.isEmpty {
                rechord_eq_update(rawHandle, enabled, curve.preampDb, replayGainDb, limiterEnabled, balance, nil, 0)
            } else {
                cSlots.withUnsafeBufferPointer { ptr in
                    rechord_eq_update(rawHandle, enabled, curve.preampDb, replayGainDb, limiterEnabled, balance, ptr.baseAddress, ptr.count)
                }
            }
        }
    }

    /// Real-time audio thread entry point — strictly lock-free and allocation-free.
    @inline(__always)
    public func processPlanar(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frameCount: Int) {
        guard frameCount > 0 else { return }
        withExtendedLifetime(self) {
            rechord_eq_process_planar(rawHandle, left, right, frameCount)
        }
    }
}

/// Real-time safe lock-free In-App Spatial Audio (Stereo Widener + 15ms Delayed Crossfeed + Limiter).
/// Exact DSP parity with Android `SpatialAudioProcessor.kt`.
public final class RealtimeSpatialAudio: @unchecked Sendable {
    public let rawHandle: OpaquePointer

    public init(sampleRate: Double = 48_000) {
        let safeRate = (sampleRate.isFinite && sampleRate >= 8_000) ? sampleRate : 48_000
        guard let handle = rechord_spatial_create(safeRate) else {
            preconditionFailure("Failed to allocate ReChordSpatialEngine")
        }
        self.rawHandle = handle
    }

    deinit {
        rechord_spatial_destroy(rawHandle)
    }

    public func setSampleRate(_ sampleRate: Double) {
        guard sampleRate.isFinite, sampleRate >= 8_000 else { return }
        withExtendedLifetime(self) {
            rechord_spatial_set_sample_rate(rawHandle, sampleRate)
        }
    }

    public func setEnabled(_ enabled: Bool) {
        withExtendedLifetime(self) {
            rechord_spatial_set_enabled(rawHandle, enabled)
        }
    }

    public var isEnabled: Bool {
        withExtendedLifetime(self) {
            rechord_spatial_is_enabled(rawHandle)
        }
    }

    public func resetState() {
        withExtendedLifetime(self) {
            rechord_spatial_reset_state(rawHandle)
        }
    }

    /// Real-time audio thread entry point (planar Float32 stereo) — strictly lock-free and allocation-free.
    @inline(__always)
    public func processPlanar(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frameCount: Int) {
        guard frameCount > 0 else { return }
        withExtendedLifetime(self) {
            rechord_spatial_process_planar(rawHandle, left, right, frameCount)
        }
    }

    /// Real-time audio thread entry point (interleaved Float32 stereo) — strictly lock-free and allocation-free.
    @inline(__always)
    public func processInterleaved(_ stereo: UnsafeMutablePointer<Float>, frameCount: Int) {
        guard frameCount > 0 else { return }
        withExtendedLifetime(self) {
            rechord_spatial_process_interleaved(rawHandle, stereo, frameCount)
        }
    }
}

/// Lock-free SPSC stereo ring buffer for bridging decoder threads to CoreAudio render callbacks.
public final class AudioRingBuffer: @unchecked Sendable {
    public let rawHandle: OpaquePointer

    public init(minFrameCapacity: Int = 65_536) {
        let clampedCap = max(256, minFrameCapacity)
        guard let handle = rechord_ring_create(clampedCap) else {
            preconditionFailure("Failed to allocate ReChordRingBuffer")
        }
        self.rawHandle = handle
    }

    deinit {
        rechord_ring_destroy(rawHandle)
    }

    /// Requests a consumer-owned flush of all currently buffered frames (lock-free, safe from control thread).
    public func reset() {
        withExtendedLifetime(self) {
            rechord_ring_reset(rawHandle)
        }
    }

    /// Applies any pending flush on the consumer (audio) thread (also applied automatically in `readPlanar`).
    @inline(__always)
    public func applyPendingFlush() {
        withExtendedLifetime(self) {
            rechord_ring_apply_pending_flush(rawHandle)
        }
    }

    public var availableReadFrames: Int {
        withExtendedLifetime(self) {
            rechord_ring_available_read(rawHandle)
        }
    }

    public var availableWriteFrames: Int {
        withExtendedLifetime(self) {
            rechord_ring_available_write(rawHandle)
        }
    }

    @inline(__always)
    public func writePlanar(left: UnsafePointer<Float>, right: UnsafePointer<Float>, frameCount: Int) -> Int {
        guard frameCount > 0 else { return 0 }
        return withExtendedLifetime(self) {
            rechord_ring_write_planar(rawHandle, left, right, frameCount)
        }
    }

    @inline(__always)
    public func readPlanar(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frameCount: Int) -> Int {
        guard frameCount > 0 else { return 0 }
        return withExtendedLifetime(self) {
            rechord_ring_read_planar(rawHandle, left, right, frameCount)
        }
    }
}

/// Lock-free FFT spectrum analyzer powered by Apple Accelerate (`vDSP`) for Poster Rim Visualizer.
/// Audio thread calls `pushPlanar(...)`; UI thread calls `computeBands()` / `computeBassEnergy()` on one thread.
public final class SpectrumAnalyzer: @unchecked Sendable {
    public let tapHandle: OpaquePointer
    public let fftSize: Int
    public let bandCount: Int

    private let log2n: vDSP_Length
    private let fftSetup: FFTSetup?
    private let bandBinRanges: [(start: Int, end: Int)]
    private let bassBandCount: Int
    private let bassBinLimit: Int
    private var window: [Float]
    private var timeBuffer: [Float]
    private var realBuffer: [Float]
    private var imagBuffer: [Float]
    private var magnitudes: [Float]
    private var smoothedBands: [Float]

    public init(fftSize: Int = 1024, bandCount: Int = 32) {
        // Strictly enforce a bounded power-of-two FFT size in [256, 16384] so (1 << log2n) == self.fftSize.
        let requested = max(256, min(16_384, fftSize))
        var powerOfTwo = 256
        var log2Value: vDSP_Length = 8
        while powerOfTwo < requested && powerOfTwo < 16_384 {
            powerOfTwo <<= 1
            log2Value += 1
        }
        self.fftSize = powerOfTwo
        self.bandCount = max(8, min(128, bandCount))
        self.log2n = log2Value
        self.fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))

        // Precompute log-frequency bin ranges once (avoids 64+ exp() calls per UI frame).
        let half = powerOfTwo / 2
        let minBin = 1
        let maxBin = max(minBin + 1, half - 1)
        let logMin = log(Double(minBin))
        let logMax = log(Double(maxBin))
        var ranges: [(start: Int, end: Int)] = []
        ranges.reserveCapacity(self.bandCount)
        for b in 0..<self.bandCount {
            let f0 = Double(b) / Double(self.bandCount)
            let f1 = Double(b + 1) / Double(self.bandCount)
            let start = max(minBin, min(maxBin - 1, Int(exp(logMin + (logMax - logMin) * f0))))
            let end = max(start + 1, min(maxBin, Int(exp(logMin + (logMax - logMin) * f1))))
            ranges.append((start: start, end: end))
        }
        self.bandBinRanges = ranges
        self.bassBandCount = min(5, self.bandCount)
        let lastBassEnd = self.bassBandCount > 0 ? ranges[self.bassBandCount - 1].end : min(half, 8)
        self.bassBinLimit = min(half, max(1, lastBassEnd))

        guard let handle = rechord_spectrum_create(powerOfTwo * 4) else {
            preconditionFailure("Failed to allocate ReChordSpectrumTap")
        }
        self.tapHandle = handle
        self.window = Array(repeating: 0, count: powerOfTwo)
        vDSP_hann_window(&self.window, vDSP_Length(powerOfTwo), Int32(vDSP_HANN_NORM))

        self.timeBuffer = Array(repeating: 0, count: powerOfTwo)
        self.realBuffer = Array(repeating: 0, count: half)
        self.imagBuffer = Array(repeating: 0, count: half)
        self.magnitudes = Array(repeating: 0, count: half)
        self.smoothedBands = Array(repeating: 0, count: self.bandCount)
    }

    deinit {
        if let setup = fftSetup {
            vDSP_destroy_fftsetup(setup)
        }
        rechord_spectrum_destroy(tapHandle)
    }

    /// Real-time audio thread push — lock-free and allocation-free.
    @inline(__always)
    public func pushPlanar(left: UnsafePointer<Float>, right: UnsafePointer<Float>, frameCount: Int) {
        guard frameCount > 0 else { return }
        withExtendedLifetime(self) {
            rechord_spectrum_push_planar(tapHandle, left, right, frameCount)
        }
    }

    @inline(__always)
    private func runForwardFFT(magnitudeBinCount: Int) -> Bool {
        guard let setup = fftSetup else { return false }
        let copied = withExtendedLifetime(self) {
            timeBuffer.withUnsafeMutableBufferPointer { dst in
                rechord_spectrum_copy_latest(tapHandle, dst.baseAddress, fftSize)
            }
        }
        guard copied == fftSize else { return false }

        // Apply Hann window in-place via raw buffer pointers to avoid Swift Array COW copies on every UI frame.
        let n = vDSP_Length(fftSize)
        timeBuffer.withUnsafeMutableBufferPointer { timeBuf in
            window.withUnsafeBufferPointer { winBuf in
                guard let tBase = timeBuf.baseAddress, let wBase = winBuf.baseAddress else { return }
                vDSP_vmul(tBase, 1, wBase, 1, tBase, 1, n)
            }
        }

        let half = fftSize / 2
        let magCount = min(half, max(1, magnitudeBinCount))
        realBuffer.withUnsafeMutableBufferPointer { realPtr in
            imagBuffer.withUnsafeMutableBufferPointer { imagPtr in
                guard let realBase = realPtr.baseAddress,
                      let imagBase = imagPtr.baseAddress else { return }
                var split = DSPSplitComplex(realp: realBase, imagp: imagBase)
                timeBuffer.withUnsafeBufferPointer { srcPtr in
                    guard let srcBase = srcPtr.baseAddress else { return }
                    srcBase.withMemoryRebound(to: DSPComplex.self, capacity: half) { complexPtr in
                        vDSP_ctoz(complexPtr, 2, &split, 1, vDSP_Length(half))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&split, 1, &magnitudes, 1, vDSP_Length(magCount))
            }
        }
        return true
    }

    @inline(__always)
    private func updateBand(at index: Int) -> Float {
        let range = bandBinRanges[index]
        var peak: Float = 0
        let invN = 1.0 / Float(fftSize)
        for bin in range.start..<range.end {
            let rawMag = magnitudes[bin]
            let mag = (rawMag.isFinite && rawMag > 0) ? (sqrt(rawMag) * invN) : 0
            if mag > peak { peak = mag }
        }
        let db = 20.0 * log10(max(peak, 1e-5))
        let normalized = db.isFinite ? max(0, min(1, (db + 60.0) / 54.0)) : 0
        let prev = smoothedBands[index]
        let next = normalized > prev ? (prev + (normalized - prev) * 0.65) : (prev * 0.84)
        smoothedBands[index] = next.isFinite ? next : 0
        return smoothedBands[index]
    }

    /// Computes normalized logarithmic frequency bands `[0...1]` on the UI/timer thread at <= 60 Hz.
    public func computeBands() -> [Float] {
        guard runForwardFFT(magnitudeBinCount: fftSize / 2) else { return smoothedBands }
        for b in 0..<bandCount {
            _ = updateBand(at: b)
        }
        return smoothedBands
    }

    /// Zero-allocation scalar sub-bass/kick band energy `[0...1]` (~40 Hz – 220 Hz) for the Speaker skin.
    /// Computes only the lowest 5 bass bands and avoids `[Float]` array copying at 60 Hz.
    public func computeBassEnergy() -> Float {
        guard bassBandCount >= 5 else { return 0 }
        if runForwardFFT(magnitudeBinCount: bassBinLimit) {
            for b in 0..<bassBandCount {
                _ = updateBand(at: b)
            }
        }
        let weighted = smoothedBands[0] * 0.30
            + smoothedBands[1] * 0.28
            + smoothedBands[2] * 0.22
            + smoothedBands[3] * 0.12
            + smoothedBands[4] * 0.08
        return weighted.isFinite ? min(1.0, max(0.0, weighted)) : 0
    }
}

/// Lock-free, latency-compensated 120 Hz Butterworth heard-bass tracker matching Android `HeardSpectrum.kt`.
/// Audio thread calls `observePlanar` / `observeInterleaved` with the audible timestamp of the first frame
/// (zero locks, zero allocations, zero modification of PCM samples).
/// UI thread calls `readBass(atTimeUs:)` at display refresh rate and receives `[0...1]` or `-1` when unheard/stale.
public final class HeardBassAnalyzer: @unchecked Sendable {
    public let rawHandle: OpaquePointer

    public init() {
        guard let handle = rechord_heard_bass_create() else {
            preconditionFailure("Failed to allocate ReChordHeardBass")
        }
        self.rawHandle = handle
    }

    deinit {
        rechord_heard_bass_destroy(rawHandle)
    }

    public func clear() {
        withExtendedLifetime(self) {
            rechord_heard_bass_clear(rawHandle)
        }
    }

    /// Real-time audio thread entry point — strictly lock-free and allocation-free.
    @inline(__always)
    public func observePlanar(
        left: UnsafePointer<Float>,
        right: UnsafePointer<Float>?,
        frameCount: Int,
        sampleRate: Double,
        firstFrameTimeUs: Int64
    ) {
        guard frameCount > 0, sampleRate.isFinite, sampleRate > 0 else { return }
        withExtendedLifetime(self) {
            rechord_heard_bass_observe_planar(rawHandle, left, right, frameCount, sampleRate, firstFrameTimeUs)
        }
    }

    /// Real-time audio thread entry point — strictly lock-free and allocation-free.
    @inline(__always)
    public func observeInterleaved(
        samples: UnsafePointer<Float>,
        channelCount: Int32,
        frameCount: Int,
        sampleRate: Double,
        firstFrameTimeUs: Int64
    ) {
        guard frameCount > 0, channelCount > 0, sampleRate.isFinite, sampleRate > 0 else { return }
        withExtendedLifetime(self) {
            rechord_heard_bass_observe_interleaved(rawHandle, samples, channelCount, frameCount, sampleRate, firstFrameTimeUs)
        }
    }

    /// Returns heard bass loudness in `[0...1]` at `queryTimeUs`, or `-1` when unheard/stale.
    @inline(__always)
    public func readBass(atTimeUs queryTimeUs: Int64) -> Float {
        withExtendedLifetime(self) {
            rechord_heard_bass_read(rawHandle, queryTimeUs)
        }
    }
}

/// Lock-free C++17 `std::atomic` transport counters compatible back to iOS 17.0 / macOS 14.0.
/// Guaranteed lock-free, wait-free, allocation-free, and ARC-free on CoreAudio's real-time render thread.
public final class AtomicTransportCounters: @unchecked Sendable {
    private let handle: OpaquePointer

    public init(sampleRate: Double) {
        let safeRate = (sampleRate.isFinite && sampleRate >= 8_000) ? sampleRate : 48_000
        guard let created = rechord_transport_create(safeRate) else {
            preconditionFailure("Failed to allocate ReChordTransportAtomics")
        }
        self.handle = created
    }

    deinit {
        rechord_transport_destroy(handle)
    }

    @discardableResult
    public func configure(sampleRate: Double, startFrame: Int64, totalFrames: Int64) -> UInt64 {
        let safeRate = (sampleRate.isFinite && sampleRate >= 8_000) ? sampleRate : 48_000
        return withExtendedLifetime(self) {
            rechord_transport_configure(handle, safeRate, max(0, startFrame), max(0, totalFrames))
        }
    }

    public func setPlaying(_ playing: Bool) {
        withExtendedLifetime(self) {
            rechord_transport_set_playing(handle, playing)
        }
    }

    public var isPlaying: Bool {
        withExtendedLifetime(self) {
            rechord_transport_is_playing(handle)
        }
    }

    public func setSpectrumEnabled(_ enabled: Bool) {
        withExtendedLifetime(self) {
            rechord_transport_set_spectrum_enabled(handle, enabled)
        }
    }

    public var isSpectrumEnabled: Bool {
        withExtendedLifetime(self) {
            rechord_transport_is_spectrum_enabled(handle)
        }
    }

    public func setOutputLatencyUs(_ latencyUs: Int64) {
        withExtendedLifetime(self) {
            rechord_transport_set_output_latency_us(handle, latencyUs)
        }
    }

    public var outputLatencyUs: Int64 {
        withExtendedLifetime(self) {
            rechord_transport_output_latency_us(handle)
        }
    }

    public func markEOF(generation: UInt64) {
        withExtendedLifetime(self) {
            rechord_transport_mark_eof(handle, generation)
        }
    }

    public var currentGeneration: UInt64 {
        withExtendedLifetime(self) {
            rechord_transport_generation(handle)
        }
    }

    @inline(__always)
    public func advanceRendered(frames: Int64, generation: UInt64) {
        guard frames > 0 else { return }
        withExtendedLifetime(self) {
            rechord_transport_advance_rendered(handle, frames, generation)
        }
    }

    @inline(__always)
    public func checkEOFEnd(generation: UInt64) {
        withExtendedLifetime(self) {
            rechord_transport_check_eof_end(handle, generation)
        }
    }

    public func snapshot() -> (seconds: Double, reachedEnd: Bool, isPlaying: Bool) {
        var sec: Double = 0
        var reachedEnd = false
        var playing = false
        withExtendedLifetime(self) {
            rechord_transport_snapshot(handle, &sec, &reachedEnd, &playing)
        }
        return (sec, reachedEnd, playing)
    }
}
