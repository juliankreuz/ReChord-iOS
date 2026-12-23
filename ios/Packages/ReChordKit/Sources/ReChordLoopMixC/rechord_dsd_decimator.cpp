// ReChordLoopMixC — Native C++17 DSD -> 176.4 kHz float32 PCM FIR decimator.
// Ported directly from ReChord's nibble-lookup FIR decimator with zero JNI dependencies.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

#include "rechord_dsp_rt.h"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <new>
#include <vector>

struct ReChordDsdDecimator {
    int32_t channels;
    int32_t decimation;
    int32_t groups;
    int32_t position = 0;
    int32_t full = 0;
    int64_t samples;
    int64_t source = 0;
    int64_t frame = 0;
    std::vector<double> coefficients;
    std::vector<float> lookup;
    std::vector<uint16_t> history;

    ReChordDsdDecimator(int32_t c, int32_t d, int64_t s, std::vector<double> taps)
        : channels(c),
          decimation(d),
          groups(static_cast<int32_t>(taps.size()) / 8),
          samples(s),
          coefficients(std::move(taps)),
          lookup(static_cast<size_t>(groups) * 32),
          history(static_cast<size_t>(groups) * static_cast<size_t>(c), 0) {
        for (int32_t g = 0; g < groups; ++g) {
            for (int32_t n = 0; n < 2; ++n) {
                for (int32_t v = 0; v < 16; ++v) {
                    double sum = 0.0;
                    for (int32_t b = 0; b < 4; ++b) {
                        sum += coefficients[static_cast<size_t>(g * 8 + n * 4 + b)] *
                               ((v & (1 << b)) ? 1.0 : -1.0);
                    }
                    lookup[static_cast<size_t>(g * 32 + n * 16 + v)] = static_cast<float>(sum);
                }
            }
        }
    }

    inline double value(int32_t group, int32_t byte_val) const {
        return static_cast<double>(lookup[static_cast<size_t>(group * 32 + (byte_val & 15))]) +
               static_cast<double>(lookup[static_cast<size_t>(group * 32 + 16 + ((byte_val >> 4) & 15))]);
    }

    bool push(const uint8_t* input, int32_t valid, float* output) {
        if ((history[static_cast<size_t>(position)] >> 8) == 8) --full;
        if (valid == 8) ++full;
        for (int32_t c = 0; c < channels; ++c) {
            history[static_cast<size_t>(c * groups + position)] =
                static_cast<uint16_t>((valid << 8) | (valid ? input[c] : 0));
        }
        ++source;
        const bool ready = source * 8 >= frame * decimation + static_cast<int64_t>(groups) * 4;
        if (ready) {
            int32_t ring = position;
            if (full == groups) {
                double left = 0.0;
                double right = 0.0;
                for (int32_t g = 0; g < groups; ++g) {
                    left += value(g, history[static_cast<size_t>(ring)]);
                    if (channels == 2) {
                        right += value(g, history[static_cast<size_t>(groups + ring)]);
                    }
                    ring = (ring - 1) & (groups - 1);
                }
                output[0] = static_cast<float>(left);
                if (channels == 2) output[1] = static_cast<float>(right);
            } else {
                for (int32_t c = 0; c < channels; ++c) {
                    double sum = 0.0;
                    ring = position;
                    for (int32_t g = 0; g < groups; ++g) {
                        const int32_t packed = history[static_cast<size_t>(c * groups + ring)];
                        const int32_t count = packed >> 8;
                        if (count == 8) {
                            sum += value(g, packed);
                        } else {
                            for (int32_t b = 8 - count; b < 8; ++b) {
                                sum += coefficients[static_cast<size_t>(g * 8 + b)] *
                                       ((packed & (1 << b)) ? 1.0 : -1.0);
                            }
                        }
                        ring = (ring - 1) & (groups - 1);
                    }
                    output[c] = static_cast<float>(sum);
                }
            }
            ++frame;
        }
        position = (position + 1) & (groups - 1);
        return ready;
    }
};

extern "C" {

ReChordDsdDecimator* rechord_dsd_create(
    int32_t channels,
    int32_t decimation,
    int64_t total_dsd_samples,
    const double* coefficients,
    int32_t tap_count
) {
    if (!coefficients || channels < 1 || channels > 2 || total_dsd_samples <= 0 || total_dsd_samples > (INT64_MAX / 16)) {
        return nullptr;
    }
    if (decimation != 16 && decimation != 32 && decimation != 64 &&
        decimation != 128 && decimation != 256) {
        return nullptr;
    }
    if (tap_count != 32 * decimation) {
        return nullptr;
    }
    for (int32_t i = 0; i < tap_count; ++i) {
        if (!std::isfinite(coefficients[i])) {
            return nullptr;
        }
    }
    try {
        std::vector<double> taps(coefficients, coefficients + tap_count);
        return new ReChordDsdDecimator(channels, decimation, total_dsd_samples, std::move(taps));
    } catch (...) {
        return nullptr;
    }
}

void rechord_dsd_destroy(ReChordDsdDecimator* decimator) {
    delete decimator;
}

void rechord_dsd_reset(ReChordDsdDecimator* decimator, int64_t byte_pos, int64_t output_frame) {
    if (!decimator || byte_pos < 0 || output_frame < 0) return;
    const int64_t max_bytes = (decimator->samples + 7) / 8;
    const int64_t total_frames = (decimator->samples + decimator->decimation - 1) / decimator->decimation;
    decimator->source = std::min(byte_pos, max_bytes);
    decimator->frame = std::min(output_frame, total_frames);
    decimator->position = 0;
    decimator->full = 0;
    std::fill(decimator->history.begin(), decimator->history.end(), 0);
}

int32_t rechord_dsd_decode(
    ReChordDsdDecimator* d,
    const uint8_t* bytes,
    int32_t byte_count,
    float* output_interleaved,
    int32_t max_output_floats
) {
    if (!d || !output_interleaved || byte_count < 0 || byte_count > 8192 ||
        (byte_count % d->channels) != 0 || (!bytes && byte_count != 0)) {
        return -1;
    }
    const int64_t total = (d->samples + d->decimation - 1) / d->decimation;
    const int32_t count = byte_count / d->channels;
    if (d->frame >= total) return 0;

    if ((bytes && (d->source + count) > (d->samples + 7) / 8) ||
        (!bytes && d->source * 8 < d->samples)) {
        return -1;
    }

    const int64_t end_source = bytes
        ? (d->source + count)
        : ((total * d->decimation + static_cast<int64_t>(d->groups) * 4 + 7) / 8);
    const int64_t last_frame = (end_source * 8 - static_cast<int64_t>(d->groups) * 4) / d->decimation;
    const int64_t needed = std::max<int64_t>(0, std::min(total, last_frame + 1) - d->frame);
    if (needed * d->channels > max_output_floats) {
        return -1;
    }

    int32_t produced = 0;
    for (int32_t i = 0; d->source < end_source && d->frame < total; ++i) {
        const int32_t valid = bytes
            ? static_cast<int32_t>(std::min<int64_t>(8, d->samples - d->source * 8))
            : 0;
        const uint8_t* src_ptr = bytes ? (bytes + i * d->channels) : nullptr;
        if (d->push(src_ptr, valid, output_interleaved + produced * d->channels)) {
            ++produced;
        }
    }
    return produced;
}

} // extern "C"
