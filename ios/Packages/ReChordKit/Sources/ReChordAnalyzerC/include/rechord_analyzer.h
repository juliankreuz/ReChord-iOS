// ReChordAnalyzerC — Pure C ABI bridge over native/analyzer (C++17, IEEE-exact).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

#ifndef RECHORD_ANALYZER_H
#define RECHORD_ANALYZER_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    double duration;
    double bpm;
    double beat_interval;
    double first_beat;
    double beat_confidence;
    double key_confidence;
    char key[16];
    double audible_start_time;
    double pickup_time;
    double pickup_confidence;
    double mix_in_time;
    double mix_in_confidence;
    double intro_end_time;
    double outro_start_time;
    double content_end_time;
    double mix_out_time;
    double loudness_lufs;
    double peak_dbfs;
    double dynamic_range_db;
    double vocal_probability;
    double* beats;
    size_t beat_count;
    double* downbeats;
    size_t downbeat_count;
    double* phrase_boundaries;
    size_t phrase_boundary_count;
} ReChordAnalysisResultC;

/// Resamples contiguous mono Float32 PCM from `input_rate` to `output_rate` using windowed-sinc anti-alias filter.
/// Caller must free returned buffer with `rechord_free_float_buffer`.
float* rechord_resample_mono(
    const float* input,
    size_t input_count,
    double input_rate,
    double output_rate,
    size_t* out_count
);

void rechord_free_float_buffer(float* ptr);

/// Runs offline DSP whole-track analysis (tempo, key, loudness, structure, mix cues).
/// Expects contiguous mono Float32 PCM (typically resampled to 11,025 Hz).
/// Must be called on a background worker thread (never main or audio render thread).
/// Caller must free dynamic arrays with `rechord_free_analysis_result`.
ReChordAnalysisResultC rechord_analyze_track(
    const float* samples,
    size_t sample_count,
    double sample_rate,
    double supplied_duration
);

void rechord_free_analysis_result(ReChordAnalysisResultC* result);

#ifdef __cplusplus
}
#endif

#endif // RECHORD_ANALYZER_H
