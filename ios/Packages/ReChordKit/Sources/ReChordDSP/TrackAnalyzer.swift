// ReChordDSP — Swift 6 async wrapper over native/analyzer (C++17 IEEE-exact DSP).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import ReChordAnalyzerC

/// Whole-track offline DSP analysis result (tempo, key, loudness, structure, mix cues).
public struct TrackAnalysisResult: Codable, Sendable, Equatable {
    public let duration: Double
    public let bpm: Double
    public let beatInterval: Double
    public let firstBeat: Double
    public let beatConfidence: Double
    public let key: String
    public let keyConfidence: Double
    public let audibleStartTime: Double
    public let mixInTime: Double
    public let mixOutTime: Double
    public let introEndTime: Double
    public let outroStartTime: Double
    public let contentEndTime: Double
    public let loudnessLufs: Double
    public let peakDbfs: Double
    public let dynamicRangeDb: Double
    public let vocalProbability: Double
    public let beats: [Double]
    public let downbeats: [Double]
    public let phraseBoundaries: [Double]

    public init(
        duration: Double = 0,
        bpm: Double = 0,
        beatInterval: Double = 0,
        firstBeat: Double = 0,
        beatConfidence: Double = 0,
        key: String = "",
        keyConfidence: Double = 0,
        audibleStartTime: Double = 0,
        mixInTime: Double = 0,
        mixOutTime: Double = 0,
        introEndTime: Double = 0,
        outroStartTime: Double = 0,
        contentEndTime: Double = 0,
        loudnessLufs: Double = 0,
        peakDbfs: Double = 0,
        dynamicRangeDb: Double = 0,
        vocalProbability: Double = 0,
        beats: [Double] = [],
        downbeats: [Double] = [],
        phraseBoundaries: [Double] = []
    ) {
        self.duration = duration
        self.bpm = bpm
        self.beatInterval = beatInterval
        self.firstBeat = firstBeat
        self.beatConfidence = beatConfidence
        self.key = key
        self.keyConfidence = keyConfidence
        self.audibleStartTime = audibleStartTime
        self.mixInTime = mixInTime
        self.mixOutTime = mixOutTime
        self.introEndTime = introEndTime
        self.outroStartTime = outroStartTime
        self.contentEndTime = contentEndTime
        self.loudnessLufs = loudnessLufs
        self.peakDbfs = peakDbfs
        self.dynamicRangeDb = dynamicRangeDb
        self.vocalProbability = vocalProbability
        self.beats = beats
        self.downbeats = downbeats
        self.phraseBoundaries = phraseBoundaries
    }

    public static let empty = TrackAnalysisResult(
        duration: 0,
        bpm: 0,
        beatInterval: 0,
        firstBeat: 0,
        beatConfidence: 0,
        key: "",
        keyConfidence: 0,
        audibleStartTime: 0,
        mixInTime: 0,
        mixOutTime: 0,
        introEndTime: 0,
        outroStartTime: 0,
        contentEndTime: 0,
        loudnessLufs: 0,
        peakDbfs: 0,
        dynamicRangeDb: 0,
        vocalProbability: 0,
        beats: [],
        downbeats: [],
        phraseBoundaries: []
    )
}

/// Offline audio analyzer bridged to `native/analyzer/` on background threads.
public enum TrackAnalyzer {
    public static let analysisSampleRate: Double = 11_025.0
    private static let minSampleRate: Double = 1_000.0
    private static let maxSampleRate: Double = 1_536_000.0

    /// Resamples mono Float32 PCM using the anti-aliased windowed-sinc resampler in `native/analyzer/resampler.cpp`.
    public static func resampleMono(
        _ samples: [Float],
        from inputRate: Double,
        to outputRate: Double
    ) -> [Float] {
        guard !samples.isEmpty,
              inputRate.isFinite, outputRate.isFinite,
              inputRate >= minSampleRate, inputRate <= maxSampleRate,
              outputRate >= minSampleRate, outputRate <= maxSampleRate else {
            return []
        }
        var outCount: Int = 0
        guard let rawPtr = samples.withUnsafeBufferPointer({ buf in
            rechord_resample_mono(buf.baseAddress, buf.count, inputRate, outputRate, &outCount)
        }) else {
            return []
        }
        defer { rechord_free_float_buffer(rawPtr) }
        guard outCount > 0 else { return [] }
        return Array(UnsafeBufferPointer(start: rawPtr, count: outCount))
    }

    /// Runs whole-track DSP analysis on a background task (never blocks main or real-time audio thread).
    public static func analyzeMonoPCM(
        _ samples: [Float],
        sampleRate: Double,
        duration: Double
    ) async -> TrackAnalysisResult {
        guard !samples.isEmpty,
              sampleRate.isFinite,
              sampleRate >= minSampleRate,
              sampleRate <= maxSampleRate else {
            return .empty
        }
        let safeDuration = (duration.isFinite && duration >= 0) ? duration : 0.0

        return await Task.detached(priority: .utility) {
            let input: [Float]
            let rate: Double
            if abs(sampleRate - analysisSampleRate) > 1.0 {
                input = resampleMono(samples, from: sampleRate, to: analysisSampleRate)
                rate = analysisSampleRate
            } else {
                input = samples
                rate = sampleRate
            }
            guard !input.isEmpty else { return TrackAnalysisResult.empty }

            var raw = input.withUnsafeBufferPointer { buf in
                rechord_analyze_track(buf.baseAddress, buf.count, rate, safeDuration)
            }
            defer { rechord_free_analysis_result(&raw) }

            let keyString = withUnsafePointer(to: &raw.key) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: 16) { cStr in
                    String(cString: cStr)
                }
            }

            let beats = raw.beats.map { Array(UnsafeBufferPointer(start: $0, count: raw.beat_count)) } ?? []
            let downbeats = raw.downbeats.map { Array(UnsafeBufferPointer(start: $0, count: raw.downbeat_count)) } ?? []
            let phrases = raw.phrase_boundaries.map {
                Array(UnsafeBufferPointer(start: $0, count: raw.phrase_boundary_count))
            } ?? []

            return TrackAnalysisResult(
                duration: raw.duration,
                bpm: raw.bpm,
                beatInterval: raw.beat_interval,
                firstBeat: raw.first_beat,
                beatConfidence: raw.beat_confidence,
                key: keyString,
                keyConfidence: raw.key_confidence,
                audibleStartTime: raw.audible_start_time,
                mixInTime: raw.mix_in_time,
                mixOutTime: raw.mix_out_time,
                introEndTime: raw.intro_end_time,
                outroStartTime: raw.outro_start_time,
                contentEndTime: raw.content_end_time,
                loudnessLufs: raw.loudness_lufs,
                peakDbfs: raw.peak_dbfs,
                dynamicRangeDb: raw.dynamic_range_db,
                vocalProbability: raw.vocal_probability,
                beats: beats,
                downbeats: downbeats,
                phraseBoundaries: phrases
            )
        }.value
    }
}
