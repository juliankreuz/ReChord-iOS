// ReChordLoopMixC — Lock-free In-App Spatial Audio (Stereo Widener + Delayed Crossfeed + Soft Limiter).
// Exact DSP parity with Android SpatialAudioProcessor.kt (250% M/S width, 15ms low-passed crossfeed,
// 0.82 makeup gain, and 100ms soft peak limiter). Strictly allocation-free and lock-free on the audio thread.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

#include "rechord_dsp_rt.h"

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstring>

namespace {

constexpr float kWidthGain = 2.5f;
constexpr float kOutputGain = 0.82f;
constexpr float kCrossfeedGain = 0.2f;
constexpr float kLowpassCoeff = 0.3f;
constexpr double kDelayMs = 15.0;
// Covers up to 409.6 kHz stereo (384 kHz = 5,760 samples) with zero runtime heap allocations.
constexpr size_t kMaxDelaySamples = 6144;
constexpr float kLimiterCeiling = 0.985f;
constexpr float kLimiterReleaseSec = 0.100f;

inline double sanitize_sample_rate(double rate) {
    if (!std::isfinite(rate) || rate < 8000.0) {
        return 48000.0;
    }
    return std::min(rate, 384000.0);
}

inline size_t delay_samples_for_rate(double rate) {
    const double raw = std::round(sanitize_sample_rate(rate) * (kDelayMs / 1000.0));
    if (!std::isfinite(raw) || raw < 1.0) {
        return 1;
    }
    const size_t n = static_cast<size_t>(raw);
    return std::min(std::max<size_t>(1, n), kMaxDelaySamples);
}

inline float release_coeff_for_rate(double rate) {
    const double sr = sanitize_sample_rate(rate);
    return static_cast<float>(std::exp(-1.0 / (kLimiterReleaseSec * sr)));
}

} // namespace

struct ReChordSpatialEngine {
    std::atomic<bool> enabled{false};
    std::atomic<double> target_sample_rate{48000.0};
    std::atomic<uint64_t> reset_epoch{0};

    // Audio-thread-owned state (never mutated off the render thread after creation)
    double active_sample_rate{48000.0};
    size_t delay_size{720};
    size_t delay_idx{0};
    float lp_l{0.0f};
    float lp_r{0.0f};
    float limiter_gain{1.0f};
    float limiter_release{0.99979f};
    uint64_t applied_reset_epoch{0};
    bool was_enabled{false};
    float delay_left[kMaxDelaySamples]{};
    float delay_right[kMaxDelaySamples]{};

    explicit ReChordSpatialEngine(double initial_rate) {
        const double sr = sanitize_sample_rate(initial_rate);
        target_sample_rate.store(sr, std::memory_order_relaxed);
        active_sample_rate = sr;
        delay_size = delay_samples_for_rate(sr);
        limiter_release = release_coeff_for_rate(sr);
        std::memset(delay_left, 0, sizeof(delay_left));
        std::memset(delay_right, 0, sizeof(delay_right));
    }

    inline void clear_audio_state() {
        std::memset(delay_left, 0, delay_size * sizeof(float));
        std::memset(delay_right, 0, delay_size * sizeof(float));
        delay_idx = 0;
        lp_l = 0.0f;
        lp_r = 0.0f;
        limiter_gain = 1.0f;
    }

    inline bool prepare_render() {
        const bool is_enabled = enabled.load(std::memory_order_acquire);
        const double desired_sr = target_sample_rate.load(std::memory_order_acquire);
        const uint64_t epoch = reset_epoch.load(std::memory_order_acquire);

        bool needs_clear = false;
        if (std::abs(desired_sr - active_sample_rate) > 1.0) {
            active_sample_rate = desired_sr;
            delay_size = delay_samples_for_rate(desired_sr);
            limiter_release = release_coeff_for_rate(desired_sr);
            needs_clear = true;
        }
        if (epoch != applied_reset_epoch) {
            applied_reset_epoch = epoch;
            needs_clear = true;
        }
        if (is_enabled && !was_enabled) {
            needs_clear = true;
        }
        was_enabled = is_enabled;

        if (!is_enabled) {
            if (needs_clear) {
                clear_audio_state();
            }
            return false;
        }
        if (needs_clear) {
            clear_audio_state();
        }
        return true;
    }

    inline void process_frame(float& l_ref, float& r_ref) {
        const float left = std::isfinite(l_ref) ? l_ref : 0.0f;
        const float right = std::isfinite(r_ref) ? r_ref : 0.0f;

        // Mid/Side widening (250% side gain)
        const float mid = (left + right) * 0.5f;
        const float side = (left - right) * 0.5f * kWidthGain;

        float widened_l = mid + side;
        float widened_r = mid - side;

        // 15ms delayed low-passed acoustic crossfeed (head-shadow simulation)
        const float delayed_r = delay_right[delay_idx];
        const float delayed_l = delay_left[delay_idx];
        lp_l += kLowpassCoeff * (delayed_r - lp_l);
        lp_r += kLowpassCoeff * (delayed_l - lp_r);

        widened_l += lp_l * kCrossfeedGain;
        widened_r += lp_r * kCrossfeedGain;

        // Record original dry stereo input into the delay line
        delay_left[delay_idx] = left;
        delay_right[delay_idx] = right;
        delay_idx += 1;
        if (delay_idx >= delay_size) {
            delay_idx = 0;
        }

        float out_l = widened_l * kOutputGain;
        float out_r = widened_r * kOutputGain;

        // Soft peak limiter (matching Android PeakLimiter / ReChordEqEngine ceiling)
        const float peak = std::max(std::abs(out_l), std::abs(out_r));
        if (peak > kLimiterCeiling) {
            const float target = kLimiterCeiling / peak;
            if (target < limiter_gain) {
                limiter_gain = target;
            }
        } else {
            limiter_gain = 1.0f - (1.0f - limiter_gain) * limiter_release;
            if (limiter_gain > 0.99999f) {
                limiter_gain = 1.0f;
            }
        }
        l_ref = out_l * limiter_gain;
        r_ref = out_r * limiter_gain;
    }
};

extern "C" {

ReChordSpatialEngine* rechord_spatial_create(double sample_rate) {
    return new ReChordSpatialEngine(sample_rate);
}

void rechord_spatial_destroy(ReChordSpatialEngine* engine) {
    delete engine;
}

void rechord_spatial_set_sample_rate(ReChordSpatialEngine* engine, double sample_rate) {
    if (!engine) return;
    engine->target_sample_rate.store(sanitize_sample_rate(sample_rate), std::memory_order_release);
}

void rechord_spatial_set_enabled(ReChordSpatialEngine* engine, bool enabled) {
    if (!engine) return;
    engine->enabled.store(enabled, std::memory_order_release);
}

bool rechord_spatial_is_enabled(const ReChordSpatialEngine* engine) {
    if (!engine) return false;
    return engine->enabled.load(std::memory_order_acquire);
}

void rechord_spatial_reset_state(ReChordSpatialEngine* engine) {
    if (!engine) return;
    engine->reset_epoch.fetch_add(1, std::memory_order_acq_rel);
}

void rechord_spatial_process_planar(
    ReChordSpatialEngine* engine,
    float* left,
    float* right,
    size_t frame_count
) {
    if (!engine || !left || !right || frame_count == 0) return;
    if (!engine->prepare_render()) return;
    for (size_t i = 0; i < frame_count; ++i) {
        engine->process_frame(left[i], right[i]);
    }
}

void rechord_spatial_process_interleaved(
    ReChordSpatialEngine* engine,
    float* interleaved_stereo,
    size_t frame_count
) {
    if (!engine || !interleaved_stereo || frame_count == 0) return;
    if (!engine->prepare_render()) return;
    for (size_t i = 0; i < frame_count; ++i) {
        engine->process_frame(interleaved_stereo[i * 2], interleaved_stereo[i * 2 + 1]);
    }
}

} // extern "C"
