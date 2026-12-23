// ReChordAnalyzerC — C ABI implementation bridging native/analyzer to Swift 6.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

#include "rechord_analyzer.h"
#include "analyzer/audio_analysis.h"
#include "analyzer/resampler.h"

#include <cmath>
#include <cstdlib>
#include <cstring>
#include <vector>

namespace {

constexpr double kMinAnalysisSampleRate = 1000.0;
constexpr double kMaxAnalysisSampleRate = 1536000.0;

double* copy_doubles(const std::vector<double>& src, size_t* out_count) {
    if (src.empty()) {
        *out_count = 0;
        return nullptr;
    }
    auto* buf = static_cast<double*>(std::malloc(src.size() * sizeof(double)));
    if (!buf) {
        *out_count = 0;
        return nullptr;
    }
    std::memcpy(buf, src.data(), src.size() * sizeof(double));
    *out_count = src.size();
    return buf;
}

} // namespace

extern "C" {

float* rechord_resample_mono(
    const float* input,
    size_t input_count,
    double input_rate,
    double output_rate,
    size_t* out_count
) {
    if (!out_count) return nullptr;
    *out_count = 0;
    if (!input || input_count == 0 ||
        !std::isfinite(input_rate) || !std::isfinite(output_rate) ||
        input_rate < kMinAnalysisSampleRate || input_rate > kMaxAnalysisSampleRate ||
        output_rate < kMinAnalysisSampleRate || output_rate > kMaxAnalysisSampleRate) {
        return nullptr;
    }
    try {
        std::vector<float> in_vec(input, input + input_count);
        for (float& s : in_vec) {
            if (!std::isfinite(s)) s = 0.0f;
        }
        std::vector<float> resampled = bitchord::smart::Resample(in_vec, input_rate, output_rate);
        if (resampled.empty()) return nullptr;

        auto* out = static_cast<float*>(std::malloc(resampled.size() * sizeof(float)));
        if (!out) return nullptr;
        std::memcpy(out, resampled.data(), resampled.size() * sizeof(float));
        *out_count = resampled.size();
        return out;
    } catch (...) {
        *out_count = 0;
        return nullptr;
    }
}

void rechord_free_float_buffer(float* ptr) {
    std::free(ptr);
}

ReChordAnalysisResultC rechord_analyze_track(
    const float* samples,
    size_t sample_count,
    double sample_rate,
    double supplied_duration
) {
    ReChordAnalysisResultC out{};
    if (!samples || sample_count == 0 ||
        !std::isfinite(sample_rate) ||
        sample_rate < kMinAnalysisSampleRate || sample_rate > kMaxAnalysisSampleRate) {
        return out;
    }
    const double safe_duration = (std::isfinite(supplied_duration) && supplied_duration >= 0.0)
        ? supplied_duration
        : 0.0;

    try {
        std::vector<float> pcm(samples, samples + sample_count);
        for (float& s : pcm) {
            if (!std::isfinite(s)) s = 0.0f;
        }
        const auto res = bitchord::smart::AnalyzeAudio(pcm, sample_rate, safe_duration);

        out.duration = std::isfinite(res.duration) ? res.duration : 0.0;
        out.bpm = std::isfinite(res.bpm) ? res.bpm : 0.0;
        out.beat_interval = std::isfinite(res.beat_interval) ? res.beat_interval : 0.0;
        out.first_beat = std::isfinite(res.first_beat) ? res.first_beat : 0.0;
        out.beat_confidence = std::isfinite(res.beat_confidence) ? res.beat_confidence : 0.0;
        out.key_confidence = std::isfinite(res.key_confidence) ? res.key_confidence : 0.0;
        std::strncpy(out.key, res.key.c_str(), sizeof(out.key) - 1);
        out.key[sizeof(out.key) - 1] = '\0';

        out.audible_start_time = std::isfinite(res.audible_start_time) ? res.audible_start_time : 0.0;
        out.pickup_time = std::isfinite(res.pickup_time) ? res.pickup_time : 0.0;
        out.pickup_confidence = std::isfinite(res.pickup_confidence) ? res.pickup_confidence : 0.0;
        out.mix_in_time = std::isfinite(res.mix_in_time) ? res.mix_in_time : 0.0;
        out.mix_in_confidence = std::isfinite(res.mix_in_confidence) ? res.mix_in_confidence : 0.0;
        out.intro_end_time = std::isfinite(res.intro_end_time) ? res.intro_end_time : 0.0;
        out.outro_start_time = std::isfinite(res.outro_start_time) ? res.outro_start_time : 0.0;
        out.content_end_time = std::isfinite(res.content_end_time) ? res.content_end_time : 0.0;
        out.mix_out_time = std::isfinite(res.mix_out_time) ? res.mix_out_time : 0.0;
        out.loudness_lufs = std::isfinite(res.loudness_lufs) ? res.loudness_lufs : 0.0;
        out.peak_dbfs = std::isfinite(res.peak_dbfs) ? res.peak_dbfs : 0.0;
        out.dynamic_range_db = std::isfinite(res.dynamic_range_db) ? res.dynamic_range_db : 0.0;
        out.vocal_probability = std::isfinite(res.vocal_probability) ? res.vocal_probability : 0.0;

        out.beats = copy_doubles(res.beats, &out.beat_count);
        out.downbeats = copy_doubles(res.downbeats, &out.downbeat_count);
        out.phrase_boundaries = copy_doubles(res.phrase_boundaries, &out.phrase_boundary_count);
        return out;
    } catch (...) {
        rechord_free_analysis_result(&out);
        return ReChordAnalysisResultC{};
    }
}

void rechord_free_analysis_result(ReChordAnalysisResultC* result) {
    if (!result) return;
    std::free(result->beats);
    std::free(result->downbeats);
    std::free(result->phrase_boundaries);
    result->beats = nullptr;
    result->downbeats = nullptr;
    result->phrase_boundaries = nullptr;
    result->beat_count = 0;
    result->downbeat_count = 0;
    result->phrase_boundary_count = 0;
}

} // extern "C"
