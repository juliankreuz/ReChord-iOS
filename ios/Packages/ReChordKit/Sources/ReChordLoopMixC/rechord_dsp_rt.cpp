// ReChordLoopMixC — Lock-free SPSC ring, 20-slot RBJ biquad EQ + PeakLimiter, Spectrum Tap, and LoopMix bridge.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

#include "rechord_dsp_rt.h"
#include "loopmix/loop_mix_renderer.h"

#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <cstddef>
#include <cstring>
#include <memory>
#include <vector>

namespace {

constexpr double kPi = 3.14159265358979323846;
constexpr size_t kMaxEqSlots = 20;
constexpr float kLimiterCeiling = 0.985f;
constexpr double kLimiterReleaseSeconds = 0.1;
constexpr double kMinSampleRate = 8000.0;
constexpr double kMaxSampleRate = 1536000.0;

inline double sanitize_sample_rate(double sr) {
    if (!std::isfinite(sr) || sr < kMinSampleRate) {
        return 48000.0;
    }
    return std::min(sr, kMaxSampleRate);
}

inline float sanitize_sample(float x) {
    return std::isfinite(x) ? x : 0.0f;
}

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
        const float next_z1 = c.b1 * x - c.a1 * y + z2[ch];
        const float next_z2 = c.b2 * x - c.a2 * y;
        if (!std::isfinite(y) || !std::isfinite(next_z1) || !std::isfinite(next_z2)) {
            z1[ch] = 0.0f;
            z2[ch] = 0.0f;
            return 0.0f;
        }
        z1[ch] = next_z1;
        z2[ch] = next_z2;
        return y;
    }
};

BiquadCoeffs compute_biquad(const ReChordEqSlotC& slot, double sample_rate) {
    BiquadCoeffs c{};
    if (!std::isfinite(sample_rate) || sample_rate < kMinSampleRate ||
        !std::isfinite(slot.gain_db) || !std::isfinite(slot.frequency_hz) || !std::isfinite(slot.q) ||
        std::abs(slot.gain_db) < 0.01f || slot.frequency_hz <= 0.0f) {
        return c;
    }
    const double nyquist = sample_rate * 0.49;
    const double freq = std::clamp(static_cast<double>(slot.frequency_hz), 10.0, nyquist);
    const double q = std::clamp(static_cast<double>(slot.q), 0.1, 30.0);
    const double gain_db = std::clamp(static_cast<double>(slot.gain_db), -48.0, 48.0);
    const double A = std::pow(10.0, gain_db / 40.0);
    const double w0 = 2.0 * kPi * freq / sample_rate;
    const double cosw = std::cos(w0);
    const double sinw = std::sin(w0);
    // Q-form alpha matches EqCurve.sectionGainDb across peaking, low-shelf, and high-shelf filters.
    const double alpha = sinw / (2.0 * q);

    double b0 = 1.0, b1 = 0.0, b2 = 0.0, a0 = 1.0, a1 = 0.0, a2 = 0.0;
    if (slot.kind == 0) {
        // Peaking bell
        b0 = 1.0 + alpha * A;
        b1 = -2.0 * cosw;
        b2 = 1.0 - alpha * A;
        a0 = 1.0 + alpha / A;
        a1 = -2.0 * cosw;
        a2 = 1.0 - alpha / A;
    } else if (slot.kind == 1) {
        // Low shelf (Q-form)
        const double twoSqrtAAlpha = 2.0 * std::sqrt(A) * alpha;
        b0 = A * ((A + 1.0) - (A - 1.0) * cosw + twoSqrtAAlpha);
        b1 = 2.0 * A * ((A - 1.0) - (A + 1.0) * cosw);
        b2 = A * ((A + 1.0) - (A - 1.0) * cosw - twoSqrtAAlpha);
        a0 = (A + 1.0) + (A - 1.0) * cosw + twoSqrtAAlpha;
        a1 = -2.0 * ((A - 1.0) + (A + 1.0) * cosw);
        a2 = (A + 1.0) + (A - 1.0) * cosw - twoSqrtAAlpha;
    } else {
        // High shelf (Q-form)
        const double twoSqrtAAlpha = 2.0 * std::sqrt(A) * alpha;
        b0 = A * ((A + 1.0) + (A - 1.0) * cosw + twoSqrtAAlpha);
        b1 = -2.0 * A * ((A - 1.0) + (A + 1.0) * cosw);
        b2 = A * ((A + 1.0) + (A - 1.0) * cosw - twoSqrtAAlpha);
        a0 = (A + 1.0) - (A - 1.0) * cosw + twoSqrtAAlpha;
        a1 = 2.0 * ((A - 1.0) - (A + 1.0) * cosw);
        a2 = (A + 1.0) - (A - 1.0) * cosw - twoSqrtAAlpha;
    }

    if (!std::isfinite(a0) || std::abs(a0) < 1e-12) return c;
    const float fb0 = static_cast<float>(b0 / a0);
    const float fb1 = static_cast<float>(b1 / a0);
    const float fb2 = static_cast<float>(b2 / a0);
    const float fa1 = static_cast<float>(a1 / a0);
    const float fa2 = static_cast<float>(a2 / a0);
    if (!std::isfinite(fb0) || !std::isfinite(fb1) || !std::isfinite(fb2) ||
        !std::isfinite(fa1) || !std::isfinite(fa2)) {
        return c;
    }
    c.b0 = fb0;
    c.b1 = fb1;
    c.b2 = fb2;
    c.a1 = fa1;
    c.a2 = fa2;
    c.active = true;
    return c;
}

inline float compute_limiter_release_coef(double sample_rate) {
    const double sr = sanitize_sample_rate(sample_rate);
    const float coef = static_cast<float>(1.0 - std::exp(-1.0 / (kLimiterReleaseSeconds * sr)));
    return (std::isfinite(coef) && coef > 0.0f && coef <= 1.0f) ? coef : 1.0f;
}

struct EqSnapshot {
    bool enabled = false;
    bool limiter_enabled = true;
    float linear_gain_left = 1.0f;
    float linear_gain_right = 1.0f;
    float limiter_release_coef = 1.0f;
    size_t slot_count = 0;
    uint64_t topology_gen = 0;
    std::array<BiquadCoeffs, kMaxEqSlots> coeffs{};
};

} // namespace

// MARK: - SPSC Ring Buffer Implementation

struct ReChordRingBuffer {
    size_t capacity;
    size_t mask;
    std::vector<float> left;
    std::vector<float> right;
    // Separate cache lines prevent false sharing between consumer, producer, and control flush.
    alignas(64) std::atomic<size_t> read_idx{0};
    alignas(64) std::atomic<size_t> write_idx{0};
    alignas(64) std::atomic<size_t> flush_to_idx{0};

    explicit ReChordRingBuffer(size_t min_cap)
        : capacity(next_power_of_two(std::max<size_t>(256, min_cap))),
          mask(capacity - 1),
          left(capacity, 0.0f),
          right(capacity, 0.0f) {}
};

// MARK: - Equalizer Engine Implementation (Wait-Free Triple Buffer)

struct ReChordEqEngine {
    // Control-thread-only cached parameters (serialized by `control_lock`, never touched by audio thread).
    std::atomic_flag control_lock = ATOMIC_FLAG_INIT;
    double cached_sample_rate = 48000.0;
    bool cached_enabled = false;
    bool cached_limiter_enabled = true;
    float cached_preamp_db = 0.0f;
    float cached_replay_gain_db = 0.0f;
    float cached_balance = 0.0f;
    size_t cached_slot_count = 0;
    uint64_t cached_topology_gen = 0;
    std::array<ReChordEqSlotC, kMaxEqSlots> cached_slots{};

    // Wait-free triple buffer: {writer_idx, ready_state >> 1, reader_idx} is always a permutation of {0, 1, 2}.
    EqSnapshot slots[3]{};
    int writer_idx = 0;
    alignas(64) std::atomic<int> ready_state{(1 << 1) | 0}; // bit 0 = has_new_snapshot
    std::atomic<bool> reset_requested{false};

    // Audio-thread-only state
    alignas(64) int reader_idx = 2;
    uint64_t applied_topology_gen = 0;
    std::array<BiquadState, kMaxEqSlots> states{};
    float limiter_reduction = 1.0f;

    explicit ReChordEqEngine(double sr) : cached_sample_rate(sanitize_sample_rate(sr)) {
        const float rel = compute_limiter_release_coef(cached_sample_rate);
        for (int i = 0; i < 3; ++i) {
            slots[i].limiter_release_coef = rel;
        }
    }

    // Must be called only while holding `control_lock` on a control thread.
    void rebuild_and_publish_locked() {
        EqSnapshot& target = slots[writer_idx];
        target.enabled = cached_enabled;
        target.limiter_enabled = cached_limiter_enabled;
        const float safe_preamp = std::isfinite(cached_preamp_db) ? cached_preamp_db : 0.0f;
        const float safe_rg = std::isfinite(cached_replay_gain_db) ? cached_replay_gain_db : 0.0f;
        const float total_db = std::clamp(safe_preamp + safe_rg, -96.0f, 48.0f);
        const float lin = static_cast<float>(std::pow(10.0, static_cast<double>(total_db) / 20.0));
        const float base_gain = (std::isfinite(lin) && lin >= 0.0f) ? lin : 1.0f;
        // Exact stereo balance trim matching Android EqualizerProcessor.kt (L = min(1, 1 - b), R = min(1, 1 + b)).
        const float safe_balance = std::isfinite(cached_balance) ? std::clamp(cached_balance, -1.0f, 1.0f) : 0.0f;
        target.linear_gain_left = base_gain * std::min(1.0f, 1.0f - safe_balance);
        target.linear_gain_right = base_gain * std::min(1.0f, 1.0f + safe_balance);
        target.limiter_release_coef = compute_limiter_release_coef(cached_sample_rate);
        target.slot_count = std::min(cached_slot_count, kMaxEqSlots);
        target.topology_gen = cached_topology_gen;
        for (size_t i = 0; i < target.slot_count; ++i) {
            target.coeffs[i] = compute_biquad(cached_slots[i], cached_sample_rate);
        }
        for (size_t i = target.slot_count; i < kMaxEqSlots; ++i) {
            target.coeffs[i] = BiquadCoeffs{};
        }
        const int prev = ready_state.exchange((writer_idx << 1) | 1, std::memory_order_acq_rel);
        writer_idx = prev >> 1;
    }
};

// MARK: - Spectrum Tap Implementation (Atomic Samples — Zero C++17 Data Races)

struct ReChordSpectrumTap {
    size_t capacity;
    size_t mask;
    std::unique_ptr<std::atomic<float>[]> samples;
    alignas(64) std::atomic<size_t> write_pos{0};

    explicit ReChordSpectrumTap(size_t min_cap)
        : capacity(next_power_of_two(std::max<size_t>(512, min_cap))),
          mask(capacity - 1),
          samples(std::make_unique<std::atomic<float>[]>(capacity)) {
        for (size_t i = 0; i < capacity; ++i) {
            samples[i].store(0.0f, std::memory_order_relaxed);
        }
    }
};

// MARK: - Lock-Free Latency-Compensated Heard Bass Tracker (Android HeardSpectrum Parity)

struct ReChordHeardBass {
    static constexpr size_t kHistory = 256;
    static constexpr size_t kMask = kHistory - 1;
    static constexpr double kHopSeconds = 0.02;
    static constexpr double kBassHz = 120.0;
    static constexpr int64_t kReadingLastsUs = 100'000;

    struct Slot {
        std::atomic<uint32_t> seq{0};
        std::atomic<int64_t> time_us{0};
        std::atomic<float> bass{0.0f};
    };

    // Audio-thread-only filter & hop state
    double configured_rate = 0.0;
    int64_t hop_frames = 960;
    int64_t frames_in_hop = 0;
    float bass_peak = 0.0f;
    double b0 = 0.0;
    double a1 = 0.0;
    double a2 = 0.0;
    double z1 = 0.0;
    double z2 = 0.0;
    int64_t last_filed_time_us = 0;
    bool has_last_filed = false;

    // Lock-free cross-thread history ring
    std::array<Slot, kHistory> slots{};
    std::atomic<uint64_t> write_count{0};
    std::atomic<uint64_t> valid_start{0};
    std::atomic<uint64_t> clear_gen{0};
    std::atomic<uint64_t> applied_clear_gen{0};

    static inline float loudness(float peak) {
        // Compile-time constant 1 / ln(19) avoids ___cxa_guard_acquire mutex on the real-time audio thread.
        static constexpr float kInvLn19 = 0.33962326f;
        const float clamped_peak = (std::isfinite(peak) && peak > 0.0f) ? peak : 0.0f;
        const float v = std::log(1.0f + clamped_peak * 18.0f) * kInvLn19;
        return std::isfinite(v) ? std::clamp(v, 0.0f, 1.0f) : 0.0f;
    }

    void configure_if_needed(double sample_rate) {
        if (!std::isfinite(sample_rate) || sample_rate < kMinSampleRate || sample_rate > kMaxSampleRate) return;
        if (std::abs(sample_rate - configured_rate) < 0.5) return;
        configured_rate = sample_rate;
        hop_frames = std::max<int64_t>(1, static_cast<int64_t>(sample_rate * kHopSeconds));
        frames_in_hop = 0;
        bass_peak = 0.0f;
        z1 = 0.0;
        z2 = 0.0;
        const double clamped_hz = std::min(kBassHz, sample_rate * 0.45);
        const double w = 2.0 * kPi * clamped_hz / sample_rate;
        const double cos_w = std::cos(w);
        const double alpha = std::sin(w) / std::sqrt(2.0);
        const double inv_a0 = 1.0 / (1.0 + alpha);
        b0 = (1.0 - cos_w) * 0.5 * inv_a0;
        a1 = -2.0 * cos_w * inv_a0;
        a2 = (1.0 - alpha) * inv_a0;
    }

    void apply_pending_clear_if_needed() {
        const uint64_t req = clear_gen.load(std::memory_order_acquire);
        const uint64_t applied = applied_clear_gen.load(std::memory_order_relaxed);
        if (req == applied) return;
        frames_in_hop = 0;
        bass_peak = 0.0f;
        z1 = 0.0;
        z2 = 0.0;
        has_last_filed = false;
        const uint64_t w = write_count.load(std::memory_order_relaxed);
        valid_start.store(w, std::memory_order_release);
        applied_clear_gen.store(req, std::memory_order_release);
    }

    inline void tick_sample(float mono, size_t frame_index, double sample_rate, int64_t first_frame_time_us) {
        const double x = static_cast<double>(sanitize_sample(mono));
        const double low = b0 * x + z1;
        const double next_z1 = 2.0 * b0 * x - a1 * low + z2;
        const double next_z2 = b0 * x - a2 * low;
        if (!std::isfinite(low) || !std::isfinite(next_z1) || !std::isfinite(next_z2)) {
            z1 = 0.0;
            z2 = 0.0;
        } else {
            z1 = next_z1;
            z2 = next_z2;
            const float level = static_cast<float>(std::abs(low));
            if (std::isfinite(level) && level > bass_peak) bass_peak = level;
        }

        if (++frames_in_hop >= hop_frames) {
            // Filed under where the hop starts: drawing the frame takes about as long as the hop lasts.
            const int64_t hop_offset_frames = static_cast<int64_t>(frame_index) + 1 - hop_frames;
            const double offset_us_d = static_cast<double>(hop_offset_frames) * 1'000'000.0 / sample_rate;
            const int64_t offset_us = std::isfinite(offset_us_d) ? static_cast<int64_t>(std::llround(offset_us_d)) : 0;
            const int64_t hop_time_us = first_frame_time_us + offset_us;
            file_hop(hop_time_us, loudness(bass_peak));
            frames_in_hop = 0;
            bass_peak = 0.0f;
        }
    }

    void file_hop(int64_t hop_time_us, float bass_level) {
        const uint64_t w = write_count.load(std::memory_order_relaxed);
        if (has_last_filed && hop_time_us <= last_filed_time_us) {
            // Timeline stepped back (seek or output replay): invalidate later readings.
            valid_start.store(w, std::memory_order_release);
        }
        Slot& slot = slots[w & kMask];
        const uint32_t s = slot.seq.load(std::memory_order_relaxed);
        slot.seq.store(s + 1, std::memory_order_relaxed);
        std::atomic_thread_fence(std::memory_order_release);
        slot.time_us.store(hop_time_us, std::memory_order_relaxed);
        slot.bass.store(bass_level, std::memory_order_relaxed);
        slot.seq.store(s + 2, std::memory_order_release);
        write_count.store(w + 1, std::memory_order_release);
        last_filed_time_us = hop_time_us;
        has_last_filed = true;
    }
};

// MARK: - LoopMix Handle Implementation

struct ReChordLoopMixHandle {
    bitchord::loopmix::Renderer renderer;
    explicit ReChordLoopMixHandle(int32_t sr) : renderer(sr) {}
};

// MARK: - Lock-Free Transport Atomics (Per-Generation Slot Ring)

struct ReChordTransportAtomics {
    static constexpr size_t kGenSlots = 16; // power of 2
    struct GenSlot {
        std::atomic<uint64_t> generation{0};
        std::atomic<uint64_t> sample_rate_bits{0};
        std::atomic<int64_t> base_frame_offset{0};
        std::atomic<int64_t> total_track_frames{0};
        std::atomic<int64_t> rendered_frames{0};
    };

    std::atomic<bool> is_playing{false};
    std::atomic<bool> spectrum_enabled{false};
    std::atomic<int64_t> output_latency_us{0};
    // Published monotonic generation; slots[gen & (kGenSlots - 1)] is fully initialized BEFORE `generation` advances.
    std::atomic<uint64_t> generation{0};
    GenSlot slots[kGenSlots];
    // Monotonic generation tags eliminate boolean EOF/track-end TOCTOU races across track transitions.
    std::atomic<uint64_t> eof_generation{0};
    std::atomic<uint64_t> track_end_generation{0};

    explicit ReChordTransportAtomics(double rate) {
        const double safe_rate = sanitize_sample_rate(rate);
        uint64_t bits = 0;
        static_assert(sizeof(bits) == sizeof(safe_rate), "double must be 64-bit");
        std::memcpy(&bits, &safe_rate, sizeof(bits));
        slots[0].sample_rate_bits.store(bits, std::memory_order_relaxed);
    }
};

extern "C" {

// Ring Buffer C API
ReChordRingBuffer* rechord_ring_create(size_t min_frame_capacity) {
    try {
        return new ReChordRingBuffer(min_frame_capacity);
    } catch (...) {
        return nullptr;
    }
}

void rechord_ring_destroy(ReChordRingBuffer* ring) {
    delete ring;
}

void rechord_ring_reset(ReChordRingBuffer* ring) {
    if (!ring) return;
    // Never write read_idx/write_idx from the control thread: advance monotonic flush_to_idx up to current write_idx.
    const size_t w = ring->write_idx.load(std::memory_order_acquire);
    size_t cur = ring->flush_to_idx.load(std::memory_order_relaxed);
    while (static_cast<ptrdiff_t>(w - cur) > 0 &&
           !ring->flush_to_idx.compare_exchange_weak(
               cur, w, std::memory_order_release, std::memory_order_relaxed)) {
    }
}

void rechord_ring_apply_pending_flush(ReChordRingBuffer* ring) {
    if (!ring) return;
    const size_t r = ring->read_idx.load(std::memory_order_relaxed);
    const size_t f = ring->flush_to_idx.load(std::memory_order_acquire);
    if (static_cast<ptrdiff_t>(f - r) > 0) {
        ring->read_idx.store(f, std::memory_order_release);
    }
}

size_t rechord_ring_available_read(const ReChordRingBuffer* ring) {
    if (!ring) return 0;
    const size_t w = ring->write_idx.load(std::memory_order_acquire);
    const size_t r = ring->read_idx.load(std::memory_order_acquire);
    const size_t f = ring->flush_to_idx.load(std::memory_order_acquire);
    const size_t eff_r = (static_cast<ptrdiff_t>(f - r) > 0) ? f : r;
    const ptrdiff_t diff = static_cast<ptrdiff_t>(w - eff_r);
    if (diff <= 0) return 0;
    const size_t avail = static_cast<size_t>(diff);
    return std::min(avail, ring->capacity);
}

size_t rechord_ring_available_write(const ReChordRingBuffer* ring) {
    if (!ring) return 0;
    const size_t w = ring->write_idx.load(std::memory_order_relaxed);
    const size_t r = ring->read_idx.load(std::memory_order_acquire);
    const size_t used = w - r;
    if (used >= ring->capacity) return 0;
    return ring->capacity - used;
}

size_t rechord_ring_write_planar(ReChordRingBuffer* ring, const float* left, const float* right, size_t frame_count) {
    if (!ring || !left || !right || frame_count == 0) return 0;
    const size_t w = ring->write_idx.load(std::memory_order_relaxed);
    const size_t r = ring->read_idx.load(std::memory_order_acquire);
    const size_t used = w - r;
    if (used >= ring->capacity) return 0;
    const size_t avail = ring->capacity - used;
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
    size_t r = ring->read_idx.load(std::memory_order_relaxed);
    const size_t f = ring->flush_to_idx.load(std::memory_order_acquire);
    if (static_cast<ptrdiff_t>(f - r) > 0) {
        r = f;
        ring->read_idx.store(r, std::memory_order_release);
    }
    const size_t w = ring->write_idx.load(std::memory_order_acquire);
    const ptrdiff_t diff = static_cast<ptrdiff_t>(w - r);
    if (diff <= 0) return 0;
    const size_t avail = std::min(static_cast<size_t>(diff), ring->capacity);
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
    try {
        return new ReChordEqEngine(sample_rate);
    } catch (...) {
        return nullptr;
    }
}

void rechord_eq_destroy(ReChordEqEngine* eq) {
    delete eq;
}

void rechord_eq_set_sample_rate(ReChordEqEngine* eq, double sample_rate) {
    if (!eq || !std::isfinite(sample_rate) || sample_rate < kMinSampleRate) return;
    while (eq->control_lock.test_and_set(std::memory_order_acquire)) {}
    eq->cached_sample_rate = sanitize_sample_rate(sample_rate);
    eq->rebuild_and_publish_locked();
    eq->reset_requested.store(true, std::memory_order_release);
    eq->control_lock.clear(std::memory_order_release);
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
    bool limiter_enabled,
    float balance,
    const ReChordEqSlotC* slots,
    size_t slot_count
) {
    if (!eq) return;
    while (eq->control_lock.test_and_set(std::memory_order_acquire)) {}
    const size_t next_slot_count = slots ? std::min(slot_count, kMaxEqSlots) : 0;
    bool topology_changed = (!eq->cached_enabled && enabled) || (next_slot_count != eq->cached_slot_count);
    if (!topology_changed && slots) {
        for (size_t i = 0; i < next_slot_count; ++i) {
            const ReChordEqSlotC& old_slot = eq->cached_slots[i];
            const ReChordEqSlotC& new_slot = slots[i];
            const bool old_freq_finite = std::isfinite(old_slot.frequency_hz);
            const bool new_freq_finite = std::isfinite(new_slot.frequency_hz);
            if (old_slot.kind != new_slot.kind ||
                old_freq_finite != new_freq_finite ||
                (old_freq_finite && std::abs(old_slot.frequency_hz - new_slot.frequency_hz) > 1.0f)) {
                topology_changed = true;
                break;
            }
        }
    }
    if (topology_changed) {
        eq->cached_topology_gen += 1;
    }
    eq->cached_enabled = enabled;
    eq->cached_limiter_enabled = limiter_enabled;
    eq->cached_preamp_db = preamp_db;
    eq->cached_replay_gain_db = replay_gain_db;
    eq->cached_balance = std::isfinite(balance) ? std::clamp(balance, -1.0f, 1.0f) : 0.0f;
    eq->cached_slot_count = next_slot_count;
    for (size_t i = 0; i < next_slot_count; ++i) {
        eq->cached_slots[i] = slots[i];
    }
    for (size_t i = next_slot_count; i < kMaxEqSlots; ++i) {
        eq->cached_slots[i] = ReChordEqSlotC{0, 0.0f, 0.0f, 0.707f};
    }
    eq->rebuild_and_publish_locked();
    eq->control_lock.clear(std::memory_order_release);
}

void rechord_eq_process_planar(
    ReChordEqEngine* eq,
    float* left,
    float* right,
    size_t frame_count
) {
    if (!eq || !left || !right || frame_count == 0) return;

    bool need_reset = eq->reset_requested.exchange(false, std::memory_order_acquire);

    // Strictly wait-free triple-buffer swap on the audio thread (zero locks, zero tearing).
    if (eq->ready_state.load(std::memory_order_acquire) & 1) {
        const int prev = eq->ready_state.exchange((eq->reader_idx << 1) | 0, std::memory_order_acq_rel);
        eq->reader_idx = prev >> 1;
    }

    const EqSnapshot& snap = eq->slots[eq->reader_idx];
    if (snap.topology_gen != eq->applied_topology_gen) {
        eq->applied_topology_gen = snap.topology_gen;
        need_reset = true;
    }
    if (need_reset) {
        for (auto& st : eq->states) st.reset();
        eq->limiter_reduction = 1.0f;
    }

    // True zero-modification passthrough when disabled / Pure Path
    if (!snap.enabled) {
        return;
    }

    const float gain_l = snap.linear_gain_left;
    const float gain_r = snap.linear_gain_right;
    const bool use_limiter = snap.limiter_enabled;
    const size_t slot_count = snap.slot_count;
    // Clear delay lines of any inactive slots (e.g. 12-band <-> Tone Pad swap or 0 dB crossing)
    // while preserving active biquad states during smooth gain slider drags.
    for (size_t s = 0; s < kMaxEqSlots; ++s) {
        if (s >= slot_count || !snap.coeffs[s].active) {
            eq->states[s].reset();
        }
    }
    const float rel = snap.limiter_release_coef;
    float red = use_limiter ? eq->limiter_reduction : 1.0f;
    if (!std::isfinite(red) || red <= 0.0f || red > 1.0f) {
        red = 1.0f;
    }

    for (size_t i = 0; i < frame_count; ++i) {
        float l = sanitize_sample(left[i]);
        float r = sanitize_sample(right[i]);
        for (size_t s = 0; s < slot_count; ++s) {
            const BiquadCoeffs& c = snap.coeffs[s];
            if (c.active) {
                l = eq->states[s].tick(0, l, c);
                r = eq->states[s].tick(1, r, c);
            }
        }
        l *= gain_l;
        r *= gain_r;
        if (!std::isfinite(l)) l = 0.0f;
        if (!std::isfinite(r)) r = 0.0f;
        if (use_limiter) {
            // Stereo-linked PeakLimiter matching ReChord PeakLimiter.kt
            const float peak = std::max(std::abs(l), std::abs(r));
            const float wanted = (std::isfinite(peak) && peak > kLimiterCeiling) ? (kLimiterCeiling / peak) : 1.0f;
            red = wanted < red ? wanted : (red + (wanted - red) * rel);
            if (!std::isfinite(red) || red <= 0.0f || red > 1.0f) {
                red = 1.0f;
            }
            left[i] = sanitize_sample(l * red);
            right[i] = sanitize_sample(r * red);
        } else {
            left[i] = sanitize_sample(l);
            right[i] = sanitize_sample(r);
        }
    }
    eq->limiter_reduction = use_limiter ? red : 1.0f;
}

// Spectrum Tap C API
ReChordSpectrumTap* rechord_spectrum_create(size_t capacity_samples) {
    try {
        return new ReChordSpectrumTap(capacity_samples);
    } catch (...) {
        return nullptr;
    }
}

void rechord_spectrum_destroy(ReChordSpectrumTap* tap) {
    delete tap;
}

void rechord_spectrum_push_planar(ReChordSpectrumTap* tap, const float* left, const float* right, size_t frame_count) {
    if (!tap || !left || !right || frame_count == 0) return;
    size_t pos = tap->write_pos.load(std::memory_order_relaxed);
    const size_t mask = tap->mask;
    std::atomic<float>* dst = tap->samples.get();
    for (size_t i = 0; i < frame_count; ++i) {
        const float sample = sanitize_sample(0.5f * (left[i] + right[i]));
        dst[pos & mask].store(sample, std::memory_order_relaxed);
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
    const std::atomic<float>* src = tap->samples.get();
    for (size_t i = 0; i < count; ++i) {
        dest[i] = src[(start_pos + i) & mask].load(std::memory_order_relaxed);
    }
    return count;
}

// Heard Bass Tracker C API (Android HeardSpectrum Parity)
ReChordHeardBass* rechord_heard_bass_create(void) {
    try {
        return new ReChordHeardBass();
    } catch (...) {
        return nullptr;
    }
}

void rechord_heard_bass_destroy(ReChordHeardBass* tracker) {
    delete tracker;
}

void rechord_heard_bass_clear(ReChordHeardBass* tracker) {
    if (!tracker) return;
    tracker->clear_gen.fetch_add(1, std::memory_order_release);
}

void rechord_heard_bass_observe_planar(
    ReChordHeardBass* tracker,
    const float* left,
    const float* right,
    size_t frame_count,
    double sample_rate,
    int64_t first_frame_time_us
) {
    if (!tracker || !left || frame_count == 0 ||
        !std::isfinite(sample_rate) || sample_rate < kMinSampleRate || sample_rate > kMaxSampleRate) {
        return;
    }
    tracker->apply_pending_clear_if_needed();
    tracker->configure_if_needed(sample_rate);
    if (right) {
        for (size_t i = 0; i < frame_count; ++i) {
            const float mono = 0.5f * (left[i] + right[i]);
            tracker->tick_sample(mono, i, sample_rate, first_frame_time_us);
        }
    } else {
        for (size_t i = 0; i < frame_count; ++i) {
            tracker->tick_sample(left[i], i, sample_rate, first_frame_time_us);
        }
    }
}

void rechord_heard_bass_observe_interleaved(
    ReChordHeardBass* tracker,
    const float* interleaved,
    int32_t channel_count,
    size_t frame_count,
    double sample_rate,
    int64_t first_frame_time_us
) {
    if (!tracker || !interleaved || channel_count <= 0 || frame_count == 0 ||
        !std::isfinite(sample_rate) || sample_rate < kMinSampleRate || sample_rate > kMaxSampleRate) {
        return;
    }
    tracker->apply_pending_clear_if_needed();
    tracker->configure_if_needed(sample_rate);
    if (channel_count == 1) {
        for (size_t i = 0; i < frame_count; ++i) {
            tracker->tick_sample(interleaved[i], i, sample_rate, first_frame_time_us);
        }
    } else if (channel_count == 2) {
        for (size_t i = 0; i < frame_count; ++i) {
            const size_t base = i * 2;
            const float mono = 0.5f * (interleaved[base] + interleaved[base + 1]);
            tracker->tick_sample(mono, i, sample_rate, first_frame_time_us);
        }
    } else {
        const float inv_ch = 1.0f / static_cast<float>(channel_count);
        const size_t ch = static_cast<size_t>(channel_count);
        for (size_t i = 0; i < frame_count; ++i) {
            const size_t base = i * ch;
            float sum = 0.0f;
            for (size_t c = 0; c < ch; ++c) {
                sum += sanitize_sample(interleaved[base + c]);
            }
            tracker->tick_sample(sum * inv_ch, i, sample_rate, first_frame_time_us);
        }
    }
}

float rechord_heard_bass_read(const ReChordHeardBass* tracker, int64_t query_time_us) {
    if (!tracker) return -1.0f;
    const uint64_t req_clear = tracker->clear_gen.load(std::memory_order_acquire);
    if (req_clear != tracker->applied_clear_gen.load(std::memory_order_acquire)) {
        return -1.0f;
    }

    const uint64_t end = tracker->write_count.load(std::memory_order_acquire);
    uint64_t start = tracker->valid_start.load(std::memory_order_acquire);
    const uint64_t earliest = (end > ReChordHeardBass::kHistory) ? (end - ReChordHeardBass::kHistory) : 0;
    if (start < earliest) start = earliest;
    if (end <= start) return -1.0f;

    for (uint64_t idx = end; idx > start; --idx) {
        const uint64_t i = idx - 1;
        const ReChordHeardBass::Slot& slot = tracker->slots[i & ReChordHeardBass::kMask];
        int64_t slot_time_us = 0;
        float slot_bass = 0.0f;
        bool valid = false;

        for (int attempt = 0; attempt < 3; ++attempt) {
            const uint32_t seq1 = slot.seq.load(std::memory_order_acquire);
            if (seq1 & 1u) {
                continue;
            }
            slot_time_us = slot.time_us.load(std::memory_order_relaxed);
            slot_bass = slot.bass.load(std::memory_order_relaxed);
            std::atomic_thread_fence(std::memory_order_acquire);
            const uint32_t seq2 = slot.seq.load(std::memory_order_relaxed);
            if (seq1 == seq2) {
                valid = true;
                break;
            }
        }
        if (!valid) continue;

        if (slot_time_us <= query_time_us) {
            if (query_time_us - slot_time_us <= ReChordHeardBass::kReadingLastsUs) {
                return std::isfinite(slot_bass) ? slot_bass : 0.0f;
            }
            return -1.0f;
        }
    }
    return -1.0f;
}

// LoopMix C API
ReChordLoopMixHandle* rechord_loopmix_create(int32_t sample_rate) {
    if (sample_rate < 8000 || sample_rate > 384000) return nullptr;
    try {
        return new ReChordLoopMixHandle(sample_rate);
    } catch (...) {
        return nullptr;
    }
}

void rechord_loopmix_destroy(ReChordLoopMixHandle* handle) {
    delete handle;
}

void rechord_loopmix_prepare(ReChordLoopMixHandle* handle) {
    if (!handle) return;
    try {
        handle->renderer.prepare();
    } catch (...) {
    }
}

int64_t rechord_loopmix_first_frame(const ReChordLoopMixHandle* handle) {
    if (!handle) return 0;
    try {
        return handle->renderer.firstFrame();
    } catch (...) {
        return 0;
    }
}

void rechord_loopmix_render(ReChordLoopMixHandle* handle, int64_t frame, float* interleaved_stereo, int32_t frame_count) {
    if (!handle || !interleaved_stereo || frame_count <= 0) return;
    try {
        handle->renderer.render(frame, interleaved_stereo, frame_count);
    } catch (...) {
        std::memset(interleaved_stereo, 0, static_cast<size_t>(frame_count) * 2 * sizeof(float));
    }
}

// Lock-Free Transport Atomics C API (iOS 17+ / macOS 14+ compatible)
ReChordTransportAtomics* rechord_transport_create(double initial_sample_rate) {
    try {
        return new ReChordTransportAtomics(initial_sample_rate);
    } catch (...) {
        return nullptr;
    }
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
    const double safe_rate = sanitize_sample_rate(sample_rate);
    const int64_t safe_start = std::max<int64_t>(0, start_frame);
    const int64_t safe_total = std::max<int64_t>(0, total_frames);

    state->is_playing.store(false, std::memory_order_release);
    const uint64_t next_gen = state->generation.load(std::memory_order_relaxed) + 1;
    auto& slot = state->slots[next_gen & (ReChordTransportAtomics::kGenSlots - 1)];

    // Invalidate slot before writing geometry, then publish slot + generation with release semantics.
    // Audio callbacks for old generations write to disjoint slots and can never corrupt `next_gen`.
    slot.generation.store(0, std::memory_order_release);
    uint64_t bits = 0;
    std::memcpy(&bits, &safe_rate, sizeof(bits));
    slot.sample_rate_bits.store(bits, std::memory_order_relaxed);
    slot.base_frame_offset.store(safe_start, std::memory_order_relaxed);
    slot.total_track_frames.store(safe_total, std::memory_order_relaxed);
    slot.rendered_frames.store(0, std::memory_order_relaxed);
    slot.generation.store(next_gen, std::memory_order_release);

    state->generation.store(next_gen, std::memory_order_release);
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

void rechord_transport_set_output_latency_us(ReChordTransportAtomics* state, int64_t latency_us) {
    if (!state) return;
    state->output_latency_us.store(latency_us > 0 ? latency_us : 0, std::memory_order_relaxed);
}

int64_t rechord_transport_output_latency_us(const ReChordTransportAtomics* state) {
    return state ? state->output_latency_us.load(std::memory_order_relaxed) : 0;
}

void rechord_transport_mark_eof(ReChordTransportAtomics* state, uint64_t generation) {
    if (!state || generation == 0) return;
    // Monotonic generation-tagged CAS prevents an old decoder from flagging EOF on a newer track.
    uint64_t cur_eof = state->eof_generation.load(std::memory_order_relaxed);
    while (generation > cur_eof) {
        if (state->generation.load(std::memory_order_acquire) != generation) {
            return;
        }
        if (state->eof_generation.compare_exchange_weak(
                cur_eof, generation, std::memory_order_release, std::memory_order_relaxed)) {
            return;
        }
    }
}

uint64_t rechord_transport_generation(const ReChordTransportAtomics* state) {
    return state ? state->generation.load(std::memory_order_acquire) : 0;
}

void rechord_transport_advance_rendered(ReChordTransportAtomics* state, int64_t frames, uint64_t generation) {
    if (!state || frames <= 0 || generation == 0) return;
    if (state->generation.load(std::memory_order_acquire) != generation) return;
    auto& slot = state->slots[generation & (ReChordTransportAtomics::kGenSlots - 1)];
    if (slot.generation.load(std::memory_order_acquire) != generation) return;

    const int64_t updated = slot.rendered_frames.fetch_add(frames, std::memory_order_acq_rel) + frames;
    const int64_t total = slot.total_track_frames.load(std::memory_order_relaxed);
    const int64_t base = slot.base_frame_offset.load(std::memory_order_relaxed);
    if (state->generation.load(std::memory_order_acquire) != generation) return;

    if (total > 0 && (base >= total || updated >= (total - base))) {
        uint64_t cur_end = state->track_end_generation.load(std::memory_order_relaxed);
        while (generation > cur_end &&
               state->generation.load(std::memory_order_acquire) == generation &&
               !state->track_end_generation.compare_exchange_weak(
                   cur_end, generation, std::memory_order_release, std::memory_order_relaxed)) {
        }
    }
}

void rechord_transport_check_eof_end(ReChordTransportAtomics* state, uint64_t generation) {
    if (!state || generation == 0) return;
    if (state->generation.load(std::memory_order_acquire) != generation) return;
    if (state->eof_generation.load(std::memory_order_acquire) == generation) {
        uint64_t cur_end = state->track_end_generation.load(std::memory_order_relaxed);
        while (generation > cur_end &&
               state->generation.load(std::memory_order_acquire) == generation &&
               !state->track_end_generation.compare_exchange_weak(
                   cur_end, generation, std::memory_order_release, std::memory_order_relaxed)) {
        }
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

    double rate = 0.0;
    int64_t base = 0;
    int64_t rendered = 0;
    uint64_t gen = 0;
    uint64_t end_gen = 0;
    bool playing = false;

    for (int attempt = 0; attempt < 8; ++attempt) {
        const uint64_t g1 = state->generation.load(std::memory_order_acquire);
        const auto& slot = state->slots[g1 & (ReChordTransportAtomics::kGenSlots - 1)];
        if (g1 != 0 && slot.generation.load(std::memory_order_acquire) != g1) {
            continue;
        }
        const uint64_t bits = slot.sample_rate_bits.load(std::memory_order_relaxed);
        std::memcpy(&rate, &bits, sizeof(rate));
        base = slot.base_frame_offset.load(std::memory_order_relaxed);
        rendered = slot.rendered_frames.load(std::memory_order_acquire);
        gen = g1;
        end_gen = state->track_end_generation.load(std::memory_order_acquire);
        playing = state->is_playing.load(std::memory_order_acquire);
        if (state->generation.load(std::memory_order_acquire) == g1 &&
            (g1 == 0 || slot.generation.load(std::memory_order_acquire) == g1)) {
            break;
        }
    }

    const double seconds = (std::isfinite(rate) && rate > 0.0)
        ? ((static_cast<double>(base) + static_cast<double>(rendered)) / rate)
        : 0.0;
    if (out_seconds) *out_seconds = std::isfinite(seconds) ? std::max(0.0, seconds) : 0.0;
    if (out_reached_end) *out_reached_end = (gen != 0 && end_gen == gen);
    if (out_is_playing) *out_is_playing = playing;
}

} // extern "C"
