// ReChordAnalyzerC — C ABI implementation bridging native/analyzer to Swift 6.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

#include "rechord_analyzer.h"
#include "analyzer/audio_analysis.h"
#include "analyzer/resampler.h"

#include <cstdlib>
#include <cstring>
#include <vector>

namespace {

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
    if (!input || input_count == 0 || input_rate <= 0.0 || output_rate <= 0.0) {
        return nullptr;
    }
    std::vector<float> in_vec(input, input + input_count);
    std::vector<float> resampled = bitchord::smart::Resample(in_vec, input_rate, output_rate);
    if (resampled.empty()) return nullptr;

    auto* out = static_cast<float*>(std::malloc(resampled.size() * sizeof(float)));
    if (!out) return nullptr;
    std::memcpy(out, resampled.data(), resampled.size() * sizeof(float));
    *out_count = resampled.size();
    return out;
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
    if (!samples || sample_count == 0 || sample_rate <= 0.0) {
        return out;
    }

    std::vector<float> pcm(samples, samples + sample_count);
    const auto res = bitchord::smart::AnalyzeAudio(pcm, sample_rate, supplied_duration);

    out.duration = res.duration;
    out.bpm = res.bpm;
    out.beat_interval = res.beat_interval;
    out.first_beat = res.first_beat;
    out.beat_confidence = res.beat_confidence;
    out.key_confidence = res.key_confidence;
    std::strncpy(out.key, res.key.c_str(), sizeof(out.key) - 1);
    out.key[sizeof(out.key) - 1] = '\0';

    out.audible_start_time = res.audible_start_time;
    out.pickup_time = res.pickup_time;
    out.pickup_confidence = res.pickup_confidence;
    out.mix_in_time = res.mix_in_time;
    out.mix_in_confidence = res.mix_in_confidence;
    out.intro_end_time = res.intro_end_time;
    out.outro_start_time = res.outro_start_time;
    out.content_end_time = res.content_end_time;
    out.mix_out_time = res.mix_out_time;
    out.loudness_lufs = res.loudness_lufs;
    out.peak_dbfs = res.peak_dbfs;
    out.dynamic_range_db = res.dynamic_range_db;
    out.vocal_probability = res.vocal_probability;

    out.beats = copy_doubles(res.beats, &out.beat_count);
    out.downbeats = copy_doubles(res.downbeats, &out.downbeat_count);
    out.phrase_boundaries = copy_doubles(res.phrase_boundaries, &out.phrase_boundary_count);
    return out;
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
