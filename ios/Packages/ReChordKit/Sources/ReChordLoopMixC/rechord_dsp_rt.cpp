// ReChordLoopMixC — Lock-free SPSC ring, 15-slot RBJ biquad EQ + PeakLimiter, Spectrum Tap, and LoopMix bridge.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

#include "rechord_dsp_rt.h"
#include "loopmix/loop_mix_renderer.h"

#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <cstring>
#include <memory>
#include <vector>

namespace {

constexpr double kPi = 3.14159265358979323846;
constexpr size_t kMaxEqSlots = 15;
constexpr float kLimiterCeiling = 0.985f;
constexpr double kLimiterReleaseSeconds = 0.1;

size_t next_power_of_two(size_t n) {
    size_t p = 1;
    while (p < n && p < (size_t(1) << 24)) {
        p <<= 1;
    }
    return p;
}

struct BiquadCoeffs {
    float b0 = 1.0f;
    float b1 = 0.0f;
    float b2 = 0.0f;
    float a1 = 0.0f;
    float a2 = 0.0f;
    bool active = false;
};

struct BiquadState {
    float z1[2] = {0.0f, 0.0f};
    float z2[2] = {0.0f, 0.0f};

    void reset() {
        z1[0] = z1[1] = 0.0f;
        z2[0] = z2[1] = 0.0f;
    }

    inline float tick(int ch, float x, const BiquadCoeffs& c) {
        const float y = c.b0 * x + z1[ch];
        z1[ch] = c.b1 * x - c.a1 * y + z2[ch];
        z2[ch] = c.b2 * x - c.a2 * y;
        return y;
    }
};

BiquadCoeffs compute_biquad(const ReChordEqSlotC& slot, double sample_rate) {
    BiquadCoeffs c{};
    if (sample_rate <= 0.0 || std::abs(slot.gain_db) < 0.01f || slot.frequency_hz <= 0.0f) {
        return c;
    }
    const double nyquist = sample_rate * 0.49;
    const double freq = std::clamp(static_cast<double>(slot.frequency_hz), 10.0, nyquist);
    const double q = std::max(0.1, static_cast<double>(slot.q));
    const double A = std::pow(10.0, static_cast<double>(slot.gain_db) / 40.0);
    const double w0 = 2.0 * kPi * freq / sample_rate;
    const double cosw = std::cos(w0);
    const double sinw = std::sin(w0);

    double b0 = 1.0, b1 = 0.0, b2 = 0.0, a0 = 1.0, a1 = 0.0, a2 = 0.0;
    if (slot.kind == 0) {
        // Peaking bell
        const double alpha = sinw / (2.0 * q);
        b0 = 1.0 + alpha * A;
        b1 = -2.0 * cosw;
        b2 = 1.0 - alpha * A;
        a0 = 1.0 + alpha / A;
        a1 = -2.0 * cosw;
        a2 = 1.0 - alpha / A;
    } else if (slot.kind == 1) {
        // Low shelf
        const double alpha = (sinw / 2.0) * std::sqrt((A + 1.0 / A) * (1.0 / q - 1.0) + 2.0);
        const double twoSqrtAAlpha = 2.0 * std::sqrt(A) * (std::isfinite(alpha) ? alpha : sinw / (2.0 * q));
        b0 = A * ((A + 1.0) - (A - 1.0) * cosw + twoSqrtAAlpha);
        b1 = 2.0 * A * ((A - 1.0) - (A + 1.0) * cosw);
        b2 = A * ((A + 1.0) - (A - 1.0) * cosw - twoSqrtAAlpha);
        a0 = (A + 1.0) + (A - 1.0) * cosw + twoSqrtAAlpha;
        a1 = -2.0 * ((A - 1.0) + (A + 1.0) * cosw);
        a2 = (A + 1.0) + (A - 1.0) * cosw - twoSqrtAAlpha;
    } else {
        // High shelf
        const double alpha = (sinw / 2.0) * std::sqrt((A + 1.0 / A) * (1.0 / q - 1.0) + 2.0);
        const double twoSqrtAAlpha = 2.0 * std::sqrt(A) * (std::isfinite(alpha) ? alpha : sinw / (2.0 * q));
        b0 = A * ((A + 1.0) + (A - 1.0) * cosw + twoSqrtAAlpha);
        b1 = -2.0 * A * ((A - 1.0) + (A + 1.0) * cosw);
        b2 = A * ((A + 1.0) + (A - 1.0) * cosw - twoSqrtAAlpha);
        a0 = (A + 1.0) - (A - 1.0) * cosw + twoSqrtAAlpha;
        a1 = 2.0 * ((A - 1.0) - (A + 1.0) * cosw);
        a2 = (A + 1.0) - (A - 1.0) * cosw - twoSqrtAAlpha;
    }

    if (std::abs(a0) < 1e-12) return c;
    c.b0 = static_cast<float>(b0 / a0);
    c.b1 = static_cast<float>(b1 / a0);
    c.b2 = static_cast<float>(b2 / a0);
    c.a1 = static_cast<float>(a1 / a0);
    c.a2 = static_cast<float>(a2 / a0);
    c.active = true;
    return c;
}

struct EqSnapshot {
    bool enabled = false;
    float linear_gain = 1.0f;
    size_t slot_count = 0;
    std::array<BiquadCoeffs, kMaxEqSlots> coeffs{};
};

} // namespace

// MARK: - SPSC Ring Buffer Implementation

struct ReChordRingBuffer {
    size_t capacity;
    size_t mask;
    std::vector<float> left;
    std::vector<float> right;
    std::atomic<size_t> read_idx{0};
    std::atomic<size_t> write_idx{0};

    explicit ReChordRingBuffer(size_t min_cap)
        : capacity(next_power_of_two(std::max<size_t>(256, min_cap))),
          mask(capacity - 1),
          left(capacity, 0.0f),
          right(capacity, 0.0f) {}
};

// MARK: - Equalizer Engine Implementation (Double-Buffered Lock-Free Swap)

struct ReChordEqEngine {
    double sample_rate;
    // Double-buffered parameter snapshots for lock-free updates.
    EqSnapshot buffers[2];
    std::atomic<int> active_index{0};
    std::atomic<uint64_t> generation{0};
    std::atomic<bool> reset_requested{false};

    // Audio-thread-only state
    uint64_t seen_generation = 0;
    EqSnapshot current{};
    std::array<BiquadState, kMaxEqSlots> states{};
    float limiter_release_coef = 1.0f;
    float limiter_reduction = 1.0f;

    explicit ReChordEqEngine(double sr) : sample_rate(sr > 0 ? sr : 48000.0) {
        update_limiter_coef();
    }

    void update_limiter_coef() {
        limiter_release_coef = sample_rate > 0.0
            ? static_cast<float>(1.0 - std::exp(-1.0 / (kLimiterReleaseSeconds * sample_rate)))
            : 1.0f;
    }
};

// MARK: - Spectrum Tap Implementation

struct ReChordSpectrumTap {
    size_t capacity;
    size_t mask;
    std::vector<float> samples;
    std::atomic<size_t> write_pos{0};

    explicit ReChordSpectrumTap(size_t min_cap)
        : capacity(next_power_of_two(std::max<size_t>(512, min_cap))),
          mask(capacity - 1),
          samples(capacity, 0.0f) {}
};

// MARK: - LoopMix Handle Implementation

struct ReChordLoopMixHandle {
    bitchord::loopmix::Renderer renderer;
    explicit ReChordLoopMixHandle(int32_t sr) : renderer(sr) {}
};


struct ReChordTransportAtomics {
    std::atomic<bool> is_playing{false};
    std::atomic<bool> spectrum_enabled{false};
    std::atomic<int64_t> rendered_frames{0};
    std::atomic<int64_t> base_frame_offset{0};
    std::atomic<int64_t> total_track_frames{0};
    std::atomic<bool> eof_reached{false};
    std::atomic<bool> track_end_signaled{false};
    std::atomic<uint64_t> sample_rate_bits{0};
    std::atomic<uint64_t> generation{0};

    explicit ReChordTransportAtomics(double rate) {
        uint64_t bits = 0;
        static_assert(sizeof(bits) == sizeof(rate), "double must be 64-bit");
        std::memcpy(&bits, &rate, sizeof(bits));
        sample_rate_bits.store(bits, std::memory_order_relaxed);
    }
};

extern "C" {

// Ring Buffer C API
ReChordRingBuffer* rechord_ring_create(size_t min_frame_capacity) {
    return new (std::nothrow) ReChordRingBuffer(min_frame_capacity);
}

void rechord_ring_destroy(ReChordRingBuffer* ring) {
    delete ring;
}

void rechord_ring_reset(ReChordRingBuffer* ring) {
    if (!ring) return;
    ring->read_idx.store(0, std::memory_order_release);
    ring->write_idx.store(0, std::memory_order_release);
}

size_t rechord_ring_available_read(const ReChordRingBuffer* ring) {
    if (!ring) return 0;
    const size_t w = ring->write_idx.load(std::memory_order_acquire);
    const size_t r = ring->read_idx.load(std::memory_order_relaxed);
    return w - r;
}

size_t rechord_ring_available_write(const ReChordRingBuffer* ring) {
    if (!ring) return 0;
    const size_t w = ring->write_idx.load(std::memory_order_relaxed);
    const size_t r = ring->read_idx.load(std::memory_order_acquire);
    return ring->capacity - (w - r);
}

size_t rechord_ring_write_planar(ReChordRingBuffer* ring, const float* left, const float* right, size_t frame_count) {
    if (!ring || !left || !right || frame_count == 0) return 0;
    const size_t w = ring->write_idx.load(std::memory_order_relaxed);
    const size_t r = ring->read_idx.load(std::memory_order_acquire);
    const size_t avail = ring->capacity - (w - r);
    const size_t to_write = std::min(frame_count, avail);
    if (to_write == 0) return 0;

    const size_t start = w & ring->mask;
    const size_t first = std::min(to_write, ring->capacity - start);
    std::memcpy(ring->left.data() + start, left, first * sizeof(float));
    std::memcpy(ring->right.data() + start, right, first * sizeof(float));
    if (to_write > first) {
        const size_t second = to_write - first;
        std::memcpy(ring->left.data(), left + first, second * sizeof(float));
        std::memcpy(ring->right.data(), right + first, second * sizeof(float));
    }
    ring->write_idx.store(w + to_write, std::memory_order_release);
    return to_write;
}

size_t rechord_ring_read_planar(ReChordRingBuffer* ring, float* left, float* right, size_t frame_count) {
    if (!ring || !left || !right || frame_count == 0) return 0;
    const size_t r = ring->read_idx.load(std::memory_order_relaxed);
    const size_t w = ring->write_idx.load(std::memory_order_acquire);
    const size_t avail = w - r;
    const size_t to_read = std::min(frame_count, avail);
    if (to_read == 0) return 0;

    const size_t start = r & ring->mask;
    const size_t first = std::min(to_read, ring->capacity - start);
    std::memcpy(left, ring->left.data() + start, first * sizeof(float));
    std::memcpy(right, ring->right.data() + start, first * sizeof(float));
    if (to_read > first) {
        const size_t second = to_read - first;
        std::memcpy(left + first, ring->left.data(), second * sizeof(float));
        std::memcpy(right + first, ring->right.data(), second * sizeof(float));
    }
    ring->read_idx.store(r + to_read, std::memory_order_release);
    return to_read;
}

// Equalizer C API
ReChordEqEngine* rechord_eq_create(double sample_rate) {
    return new (std::nothrow) ReChordEqEngine(sample_rate);
}

void rechord_eq_destroy(ReChordEqEngine* eq) {
    delete eq;
}

void rechord_eq_set_sample_rate(ReChordEqEngine* eq, double sample_rate) {
    if (!eq || sample_rate <= 0.0) return;
    eq->sample_rate = sample_rate;
    eq->update_limiter_coef();
    eq->reset_requested.store(true, std::memory_order_release);
}

void rechord_eq_reset_state(ReChordEqEngine* eq) {
    if (!eq) return;
    eq->reset_requested.store(true, std::memory_order_release);
}

void rechord_eq_update(
    ReChordEqEngine* eq,
    bool enabled,
    float preamp_db,
    float replay_gain_db,
    const ReChordEqSlotC* slots,
    size_t slot_count
) {
    if (!eq) return;
    const int cur = eq->active_index.load(std::memory_order_relaxed);
    const int next = 1 - cur;
    EqSnapshot& target = eq->buffers[next];
    target.enabled = enabled;
    const float total_db = (std::isfinite(preamp_db) ? preamp_db : 0.0f)
        + (std::isfinite(replay_gain_db) ? replay_gain_db : 0.0f);
    target.linear_gain = static_cast<float>(std::pow(10.0, static_cast<double>(total_db) / 20.0));
    target.slot_count = std::min(slot_count, kMaxEqSlots);
    for (size_t i = 0; i < target.slot_count; ++i) {
        target.coeffs[i] = slots ? compute_biquad(slots[i], eq->sample_rate) : BiquadCoeffs{};
    }
    for (size_t i = target.slot_count; i < kMaxEqSlots; ++i) {
        target.coeffs[i] = BiquadCoeffs{};
    }
    eq->active_index.store(next, std::memory_order_release);
    eq->generation.fetch_add(1, std::memory_order_release);
}

void rechord_eq_process_planar(
    ReChordEqEngine* eq,
    float* left,
    float* right,
    size_t frame_count
) {
    if (!eq || !left || !right || frame_count == 0) return;

    if (eq->reset_requested.exchange(false, std::memory_order_acquire)) {
        for (auto& st : eq->states) st.reset();
        eq->limiter_reduction = 1.0f;
    }

    const uint64_t gen = eq->generation.load(std::memory_order_acquire);
    if (gen != eq->seen_generation) {
        const int idx = eq->active_index.load(std::memory_order_acquire);
        eq->current = eq->buffers[idx];
        eq->seen_generation = gen;
    }

    // True zero-modification passthrough when disabled / Pure Path
    if (!eq->current.enabled) {
        return;
    }

    const float gain = eq->current.linear_gain;
    const size_t slots = eq->current.slot_count;
    const float rel = eq->limiter_release_coef;
    float red = eq->limiter_reduction;

    for (size_t i = 0; i < frame_count; ++i) {
        float l = left[i] * gain;
        float r = right[i] * gain;
        for (size_t s = 0; s < slots; ++s) {
            const BiquadCoeffs& c = eq->current.coeffs[s];
            if (c.active) {
                l = eq->states[s].tick(0, l, c);
                r = eq->states[s].tick(1, r, c);
            }
        }
        // Stereo-linked PeakLimiter matching ReChord PeakLimiter.kt
        const float peak = std::max(std::abs(l), std::abs(r));
        const float wanted = peak > kLimiterCeiling ? (kLimiterCeiling / peak) : 1.0f;
        red = wanted < red ? wanted : (red + (wanted - red) * rel);
        left[i] = l * red;
        right[i] = r * red;
    }
    eq->limiter_reduction = red;
}

// Spectrum Tap C API
ReChordSpectrumTap* rechord_spectrum_create(size_t capacity_samples) {
    return new (std::nothrow) ReChordSpectrumTap(capacity_samples);
}

void rechord_spectrum_destroy(ReChordSpectrumTap* tap) {
    delete tap;
}

void rechord_spectrum_push_planar(ReChordSpectrumTap* tap, const float* left, const float* right, size_t frame_count) {
    if (!tap || !left || !right || frame_count == 0) return;
    size_t pos = tap->write_pos.load(std::memory_order_relaxed);
    const size_t mask = tap->mask;
    float* dst = tap->samples.data();
    for (size_t i = 0; i < frame_count; ++i) {
        dst[pos & mask] = 0.5f * (left[i] + right[i]);
        ++pos;
    }
    tap->write_pos.store(pos, std::memory_order_release);
}

size_t rechord_spectrum_copy_latest(const ReChordSpectrumTap* tap, float* dest, size_t sample_count) {
    if (!tap || !dest || sample_count == 0) return 0;
    const size_t count = std::min(sample_count, tap->capacity);
    const size_t end_pos = tap->write_pos.load(std::memory_order_acquire);
    const size_t start_pos = end_pos - count;
    const size_t mask = tap->mask;
    const float* src = tap->samples.data();
    for (size_t i = 0; i < count; ++i) {
        dest[i] = src[(start_pos + i) & mask];
    }
    return count;
}

// LoopMix C API
ReChordLoopMixHandle* rechord_loopmix_create(int32_t sample_rate) {
    return new (std::nothrow) ReChordLoopMixHandle(sample_rate);
}

void rechord_loopmix_destroy(ReChordLoopMixHandle* handle) {
    delete handle;
}

void rechord_loopmix_prepare(ReChordLoopMixHandle* handle) {
    if (!handle) return;
    handle->renderer.prepare();
}

int64_t rechord_loopmix_first_frame(const ReChordLoopMixHandle* handle) {
    if (!handle) return 0;
    return handle->renderer.firstFrame();
}

void rechord_loopmix_render(ReChordLoopMixHandle* handle, int64_t frame, float* interleaved_stereo, int32_t frame_count) {
    if (!handle || !interleaved_stereo || frame_count <= 0) return;
    handle->renderer.render(frame, interleaved_stereo, frame_count);
}

// Lock-Free Transport Atomics C API (iOS 17+ / macOS 14+ compatible)
ReChordTransportAtomics* rechord_transport_create(double initial_sample_rate) {
    return new (std::nothrow) ReChordTransportAtomics(initial_sample_rate);
}

void rechord_transport_destroy(ReChordTransportAtomics* state) {
    delete state;
}

uint64_t rechord_transport_configure(
    ReChordTransportAtomics* state,
    double sample_rate,
    int64_t start_frame,
    int64_t total_frames
) {
    if (!state) return 0;
    state->is_playing.store(false, std::memory_order_release);
    uint64_t next_gen = state->generation.fetch_add(1, std::memory_order_acq_rel) + 1;
    uint64_t bits = 0;
    std::memcpy(&bits, &sample_rate, sizeof(bits));
    state->sample_rate_bits.store(bits, std::memory_order_relaxed);
    state->base_frame_offset.store(start_frame, std::memory_order_relaxed);
    state->rendered_frames.store(0, std::memory_order_relaxed);
    state->total_track_frames.store(total_frames, std::memory_order_relaxed);
    state->eof_reached.store(false, std::memory_order_relaxed);
    state->track_end_signaled.store(false, std::memory_order_release);
    return next_gen;
}

void rechord_transport_set_playing(ReChordTransportAtomics* state, bool playing) {
    if (!state) return;
    state->is_playing.store(playing, std::memory_order_release);
}

bool rechord_transport_is_playing(const ReChordTransportAtomics* state) {
    return state ? state->is_playing.load(std::memory_order_acquire) : false;
}

void rechord_transport_set_spectrum_enabled(ReChordTransportAtomics* state, bool enabled) {
    if (!state) return;
    state->spectrum_enabled.store(enabled, std::memory_order_relaxed);
}

bool rechord_transport_is_spectrum_enabled(const ReChordTransportAtomics* state) {
    return state ? state->spectrum_enabled.load(std::memory_order_relaxed) : false;
}

void rechord_transport_mark_eof(ReChordTransportAtomics* state, uint64_t generation) {
    if (!state) return;
    if (state->generation.load(std::memory_order_acquire) == generation) {
        state->eof_reached.store(true, std::memory_order_release);
    }
}

uint64_t rechord_transport_generation(const ReChordTransportAtomics* state) {
    return state ? state->generation.load(std::memory_order_acquire) : 0;
}

void rechord_transport_advance_rendered(ReChordTransportAtomics* state, int64_t frames) {
    if (!state || frames <= 0) return;
    int64_t updated = state->rendered_frames.fetch_add(frames, std::memory_order_acq_rel) + frames;
    int64_t total = state->total_track_frames.load(std::memory_order_relaxed);
    int64_t base = state->base_frame_offset.load(std::memory_order_relaxed);
    if (total > 0 && (base + updated) >= total) {
        state->track_end_signaled.store(true, std::memory_order_release);
    }
}

void rechord_transport_check_eof_end(ReChordTransportAtomics* state) {
    if (!state) return;
    if (state->eof_reached.load(std::memory_order_acquire)) {
        state->track_end_signaled.store(true, std::memory_order_release);
    }
}

void rechord_transport_snapshot(
    const ReChordTransportAtomics* state,
    double* out_seconds,
    bool* out_reached_end,
    bool* out_is_playing
) {
    if (!state) {
        if (out_seconds) *out_seconds = 0.0;
        if (out_reached_end) *out_reached_end = false;
        if (out_is_playing) *out_is_playing = false;
        return;
    }
    uint64_t bits = state->sample_rate_bits.load(std::memory_order_relaxed);
    double rate = 0.0;
    std::memcpy(&rate, &bits, sizeof(rate));
    int64_t base = state->base_frame_offset.load(std::memory_order_relaxed);
    int64_t rendered = state->rendered_frames.load(std::memory_order_acquire);
    if (out_seconds) *out_seconds = (rate > 0.0) ? (double(base + rendered) / rate) : 0.0;
    if (out_reached_end) *out_reached_end = state->track_end_signaled.load(std::memory_order_acquire);
    if (out_is_playing) *out_is_playing = state->is_playing.load(std::memory_order_acquire);
}

} // extern "C"

