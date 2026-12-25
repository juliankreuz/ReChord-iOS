// ReChordAudioTests — Wave 1 regression tests for CoreAudioOpusDecoder init error safety,
// WebM EBML 1-frame lacing, malformed header fuzzing, and RFC 6716 Opus TOC duration caps.

import Foundation
import Testing
@testable import ReChordAudio

@Suite("Wave 1 Audio & WebM/Opus Crash Hardening")
struct Wave1AudioHardeningTests {

    @Test("CoreAudioOpusDecoder rejects invalid channel counts & sample rates cleanly without double-free")
    func opusDecoderInitFailureSafe() {
        #expect(throws: Error.self) {
            _ = try CoreAudioOpusDecoder(inputChannels: 0, outputSampleRate: 48_000)
        }
        #expect(throws: Error.self) {
            _ = try CoreAudioOpusDecoder(inputChannels: 99, outputSampleRate: 48_000)
        }
        #expect(throws: Error.self) {
            _ = try CoreAudioOpusDecoder(inputChannels: 2, outputSampleRate: .nan)
        }
        #expect(throws: Error.self) {
            _ = try CoreAudioOpusDecoder(inputChannels: 2, outputSampleRate: -1)
        }
    }

    @Test("WebM EBML 1-frame lacing (laceCount == 0) does not trap on 1..<0 range")
    func ebmlSingleFrameLacingDoesNotTrap() {
        // Track 1 (0x81), relTime = 0 (0x00, 0x00), flags = 0x86 (keyframe + EBML lacing = 3)
        // laceCount byte = 0x00 -> frameCount = 1, remaining payload = [0xF8, 0xAA, 0xBB]
        let payload: [UInt8] = [0x81, 0x00, 0x00, 0x86, 0x00, 0xF8, 0xAA, 0xBB]
        let packets = WebMOpusDemuxer.parseBlockPackets(
            payload: payload,
            expectedTrack: 1,
            clusterTimestampMs: 100,
            timestampScaleNs: 1_000_000
        )
        #expect(packets.count == 1)
        #expect(packets[0].data == Data([0xF8, 0xAA, 0xBB]))
    }

    @Test("WebM block parser handles Xiph, Fixed-size, and EBML malformed lacing without trapping")
    func malformedLacingFuzzing() {
        // Xiph lacing with huge 0xFF run overflowing remaining bytes
        let badXiph: [UInt8] = [0x81, 0x00, 0x00, 0x82, 0x02, 0xFF, 0xFF, 0xFF, 0xFF, 0x01]
        #expect(WebMOpusDemuxer.parseBlockPackets(payload: badXiph, expectedTrack: 1, clusterTimestampMs: 0, timestampScaleNs: 1_000_000).isEmpty)

        // EBML lacing with huge negative delta causing negative frame size
        let badEbml: [UInt8] = [0x81, 0x00, 0x00, 0x86, 0x02, 0x81, 0x80, 0xF8]
        #expect(WebMOpusDemuxer.parseBlockPackets(payload: badEbml, expectedTrack: 1, clusterTimestampMs: 0, timestampScaleNs: 1_000_000).isEmpty)

        // Fixed-size lacing with non-divisible remainder
        let badFixed: [UInt8] = [0x81, 0x00, 0x00, 0x84, 0x02, 0xF8, 0x01]
        #expect(WebMOpusDemuxer.parseBlockPackets(payload: badFixed, expectedTrack: 1, clusterTimestampMs: 0, timestampScaleNs: 1_000_000).isEmpty)

        // Truncated block headers
        #expect(WebMOpusDemuxer.parseBlockPackets(payload: [], expectedTrack: 1, clusterTimestampMs: 0, timestampScaleNs: 1_000_000).isEmpty)
        #expect(WebMOpusDemuxer.parseBlockPackets(payload: [0x81, 0x00], expectedTrack: 1, clusterTimestampMs: 0, timestampScaleNs: 1_000_000).isEmpty)
    }

    @Test("WebM header parser rejects NaN/Inf Duration, overflow Channels, and extreme SamplingFrequency without trapping")
    func webmMalformedHeaderFuzzing() {
        func elem(_ id: [UInt8], _ body: [UInt8]) -> [UInt8] {
            precondition(body.count < 127)
            return id + [UInt8(0x80 | body.count)] + body
        }

        let ebml = elem([0x1A, 0x45, 0xDF, 0xA3], elem([0x42, 0x82], Array("webm".utf8)))
        // Info with TimestampScale = 1_000_000 and Duration = +Infinity (IEEE 754 float64 0x7FF0000000000000)
        let tsScale = elem([0x2A, 0xD7, 0xB1], [0x0F, 0x42, 0x40])
        let infDur = elem([0x44, 0x89], [0x7F, 0xF0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        let info = elem([0x15, 0x49, 0xA9, 0x66], tsScale + infDur)

        // Audio with SamplingFrequency = NaN (0x7FF8000000000000) and Channels = UInt64.max
        let nanRate = elem([0xB5], [0x7F, 0xF8, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        let hugeChannels = elem([0x9F], [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF])
        let audio = elem([0xE1], nanRate + hugeChannels)

        let trackNum = elem([0xD7], [0x01])
        let trackType = elem([0x83], [0x02])
        let codecID = elem([0x86], Array("A_OPUS".utf8))
        let trackEntry = elem([0xAE], trackNum + trackType + codecID + audio)
        let tracks = elem([0x16, 0x54, 0xAE, 0x6B], trackEntry)
        let cluster = elem([0x1F, 0x43, 0xB6, 0x75], elem([0xE7], [0x00]))

        let segmentBody = info + tracks + cluster
        let segSize = segmentBody.count
        let segSizeBytes: [UInt8] = [UInt8(0x40 | ((segSize >> 8) & 0x3F)), UInt8(segSize & 0xFF)]
        let fileBytes = ebml + [0x18, 0x53, 0x80, 0x67] + segSizeBytes + segmentBody

        let header = WebMOpusDemuxer.parseHeader(from: Data(fileBytes))
        #expect(header != nil)
        #expect(header?.durationSeconds == nil)
        #expect(header?.sampleRateHz == 48_000)
        #expect((1...8).contains(header?.channelCount ?? 0))
    }

    @Test("Opus TOC frame counter enforces RFC 6716 120 ms / 5760-sample maximum packet duration")
    func opusTOCRFC6716Cap() {
        // Config 3 (SILK NB 60 ms = 2880 samples/frame), code 3 (arbitrary count = 63):
        // 63 * 2880 would be 181,440 samples, which MUST be capped at 5760 (120 ms).
        let toc: UInt8 = (3 << 3) | 3
        let countByte: UInt8 = 63
        let samples = WebMOpusDemuxer.opusPacketFrameCount48k(Data([toc, countByte, 0x00]))
        #expect(samples <= 5_760)
        #expect(samples > 0)
    }
}
