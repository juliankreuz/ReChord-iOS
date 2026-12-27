// ReChordLoopMixC — Real-time lock-free audio DSP & Signalsmith LoopMix C ABI.
// Strictly zero heap allocations and zero locks inside all `*_process` / `*_read` / `*_write` audio-thread functions.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

#ifndef RECHORD_DSP_RT_H
#define RECHORD_DSP_RT_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// MARK: - 1. Lock-Free SPSC Stereo Float32 Ring Buffer
typedef struct ReChordRingBuffer ReChordRingBuffer;

/// Creates a power-of-two capacity stereo float32 ring buffer (capacity in stereo frames).
ReChordRingBuffer* rechord_ring_create(size_t min_frame_capacity);
void rechord_ring_destroy(ReChordRingBuffer* ring);
/// Requests a consumer-owned flush of all frames currently written (lock-free, safe from control thread).
void rechord_ring_reset(ReChordRingBuffer* ring);
/// Applies any pending flush on the consumer (audio) thread (also called automatically inside `read_planar`).
void rechord_ring_apply_pending_flush(ReChordRingBuffer* ring);
size_t rechord_ring_available_read(const ReChordRingBuffer* ring);
size_t rechord_ring_available_write(const ReChordRingBuffer* ring);
/// Writes up to `frame_count` planar stereo frames. Real-time safe, lock-free.
size_t rechord_ring_write_planar(ReChordRingBuffer* ring, const float* left, const float* right, size_t frame_count);
/// Reads up to `frame_count` planar stereo frames. Real-time safe, lock-free.
size_t rechord_ring_read_planar(ReChordRingBuffer* ring, float* left, float* right, size_t frame_count);

// MARK: - 2. Real-Time 20-Slot Biquad Equalizer + PeakLimiter (Zero-Lock Parameter Updates)
typedef struct ReChordEqEngine ReChordEqEngine;

typedef struct {
    int32_t kind;        // 0 = bell, 1 = lowShelf, 2 = highShelf
    float frequency_hz;
    float gain_db;
    float q;
} ReChordEqSlotC;

ReChordEqEngine* rechord_eq_create(double sample_rate);
void rechord_eq_destroy(ReChordEqEngine* eq);
void rechord_eq_set_sample_rate(ReChordEqEngine* eq, double sample_rate);
void rechord_eq_reset_state(ReChordEqEngine* eq);
/// Thread-safe parameter update from main/control thread; audio thread swaps atomically on next block.
/// `balance` in `[-1.0, 1.0]` pans stereo output matching Android `EqualizerProcessor` (`min(1, 1 - bal)` / `min(1, 1 + bal)`).
void rechord_eq_update(
    ReChordEqEngine* eq,
    bool enabled,
    float preamp_db,
    float replay_gain_db,
    bool limiter_enabled,
    float balance,
    const ReChordEqSlotC* slots,
    size_t slot_count
);
/// Processes planar stereo float32 buffers in-place on the real-time audio thread.
/// When bypassed/disabled, returns immediately without modifying samples (bit-exact passthrough).
void rechord_eq_process_planar(
    ReChordEqEngine* eq,
    float* left,
    float* right,
    size_t frame_count
);

// MARK: - 3. Lock-Free Mono Spectrum Tap (for Poster Rim Visualizer)
typedef struct ReChordSpectrumTap ReChordSpectrumTap;

ReChordSpectrumTap* rechord_spectrum_create(size_t capacity_samples);
void rechord_spectrum_destroy(ReChordSpectrumTap* tap);
/// Audio thread pushes mono mixdown samples (lock-free, never blocks).
void rechord_spectrum_push_planar(ReChordSpectrumTap* tap, const float* left, const float* right, size_t frame_count);
/// UI/DSP thread copies the latest `sample_count` mono samples into `dest`. Returns samples copied.
size_t rechord_spectrum_copy_latest(const ReChordSpectrumTap* tap, float* dest, size_t sample_count);

// MARK: - 3b. Lock-Free Latency-Compensated Heard Bass Tracker (Android HeardSpectrum Parity)
typedef struct ReChordHeardBass ReChordHeardBass;

ReChordHeardBass* rechord_heard_bass_create(void);
void rechord_heard_bass_destroy(ReChordHeardBass* tracker);
/// Resets filter & invalidates buffered history cleanly from any thread (lock-free).
void rechord_heard_bass_clear(ReChordHeardBass* tracker);
/// Audio thread observes planar stereo (or mono when `right == NULL`) frames whose first frame plays at `first_frame_time_us`.
/// Strictly wait-free, lock-free, and allocation-free. Never modifies input samples.
void rechord_heard_bass_observe_planar(
    ReChordHeardBass* tracker,
    const float* left,
    const float* right,
    size_t frame_count,
    double sample_rate,
    int64_t first_frame_time_us
);
/// Audio thread observes interleaved Float32 frames whose first frame plays at `first_frame_time_us`.
/// Strictly wait-free, lock-free, and allocation-free. Never modifies input samples.
void rechord_heard_bass_observe_interleaved(
    ReChordHeardBass* tracker,
    const float* interleaved,
    int32_t channel_count,
    size_t frame_count,
    double sample_rate,
    int64_t first_frame_time_us
);
/// Reads the heard bass loudness in `[0, 1]` at `query_time_us`, or `-1.0f` when unheard/stale.
/// Lock-free and allocation-free from any thread.
float rechord_heard_bass_read(const ReChordHeardBass* tracker, int64_t query_time_us);

// MARK: - 4. Signalsmith Stretch LoopMix Renderer Handle (AutoMix)
typedef struct ReChordLoopMixHandle ReChordLoopMixHandle;

ReChordLoopMixHandle* rechord_loopmix_create(int32_t sample_rate);
void rechord_loopmix_destroy(ReChordLoopMixHandle* handle);
void rechord_loopmix_prepare(ReChordLoopMixHandle* handle);
int64_t rechord_loopmix_first_frame(const ReChordLoopMixHandle* handle);
void rechord_loopmix_render(ReChordLoopMixHandle* handle, int64_t frame, float* interleaved_stereo, int32_t frame_count);

// MARK: - 5. Native C++17 DSD64-DSD1024 -> 176.4 kHz Float32 PCM FIR Decimator
typedef struct ReChordDsdDecimator ReChordDsdDecimator;

ReChordDsdDecimator* rechord_dsd_create(
    int32_t channels,
    int32_t decimation,
    int64_t total_dsd_samples,
    const double* coefficients,
    int32_t tap_count
);
void rechord_dsd_destroy(ReChordDsdDecimator* decimator);
void rechord_dsd_reset(ReChordDsdDecimator* decimator, int64_t byte_pos, int64_t output_frame);
/// Decodes interleaved MSB-first DSD bytes into interleaved float32 PCM frames.
/// Pass `bytes == NULL` and `byte_count == 0` at EOF to flush the FIR tail.
/// Returns output frames produced, or -1 on invalid arguments.
int32_t rechord_dsd_decode(
    ReChordDsdDecimator* decimator,
    const uint8_t* bytes,
    int32_t byte_count,
    float* output_interleaved,
    int32_t max_output_floats
);

// MARK: - 6. Lock-Free Transport Atomics (iOS 17+ compatible, zero locks on real-time audio thread)
typedef struct ReChordTransportAtomics ReChordTransportAtomics;

ReChordTransportAtomics* rechord_transport_create(double initial_sample_rate);
void rechord_transport_destroy(ReChordTransportAtomics* state);
uint64_t rechord_transport_configure(
    ReChordTransportAtomics* state,
    double sample_rate,
    int64_t start_frame,
    int64_t total_frames
);
void rechord_transport_set_playing(ReChordTransportAtomics* state, bool playing);
bool rechord_transport_is_playing(const ReChordTransportAtomics* state);
void rechord_transport_set_spectrum_enabled(ReChordTransportAtomics* state, bool enabled);
bool rechord_transport_is_spectrum_enabled(const ReChordTransportAtomics* state);
void rechord_transport_set_output_latency_us(ReChordTransportAtomics* state, int64_t latency_us);
int64_t rechord_transport_output_latency_us(const ReChordTransportAtomics* state);
void rechord_transport_mark_eof(ReChordTransportAtomics* state, uint64_t generation);
uint64_t rechord_transport_generation(const ReChordTransportAtomics* state);
void rechord_transport_advance_rendered(ReChordTransportAtomics* state, int64_t frames, uint64_t generation);
void rechord_transport_check_eof_end(ReChordTransportAtomics* state, uint64_t generation);
void rechord_transport_snapshot(
    const ReChordTransportAtomics* state,
    double* out_seconds,
    bool* out_reached_end,
    bool* out_is_playing
);

// MARK: - 7. Lock-Free In-App Spatial Audio (Stereo Widener + 15ms Delayed Crossfeed + Soft Limiter)
typedef struct ReChordSpatialEngine ReChordSpatialEngine;

ReChordSpatialEngine* rechord_spatial_create(double sample_rate);
void rechord_spatial_destroy(ReChordSpatialEngine* engine);
void rechord_spatial_set_sample_rate(ReChordSpatialEngine* engine, double sample_rate);
void rechord_spatial_set_enabled(ReChordSpatialEngine* engine, bool enabled);
bool rechord_spatial_is_enabled(const ReChordSpatialEngine* engine);
void rechord_spatial_reset_state(ReChordSpatialEngine* engine);
void rechord_spatial_process_planar(
    ReChordSpatialEngine* engine,
    float* left,
    float* right,
    size_t frame_count
);
void rechord_spatial_process_interleaved(
    ReChordSpatialEngine* engine,
    float* interleaved_stereo,
    size_t frame_count
);

#ifdef __cplusplus
}
#endif

#include "rechord_objc_try.h"

#endif // RECHORD_DSP_RT_H
