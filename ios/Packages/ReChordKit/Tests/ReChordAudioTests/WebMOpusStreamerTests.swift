// ReChordAudioTests — Unit tests for WebM/Matroska Opus demuxing, RFC 6716 frame counting,
// routing classification, and CoreAudio kAudioFormatOpus decoder creation.

import Foundation
import Testing
@testable import ReChordAudio

@Suite("WebM Opus Demuxer & CoreAudio Decoder")
struct WebMOpusStreamerTests {

    @Test("EBML element ID, VINT size, unknown size, and signed VINT decoding")
    func ebmlPrimitives() {
        // 4-byte EBML header ID 0x1A45DFA3
        let ebmlID = WebMOpusDemuxer.readElementID(from: [0x1A, 0x45, 0xDF, 0xA3], at: 0)
        #expect(ebmlID?.id == WebMOpusDemuxer.idEBML)
        #expect(ebmlID?.length == 4)

        // 1-byte TrackEntry ID 0xAE
        let trackID = WebMOpusDemuxer.readElementID(from: [0xAE], at: 0)
        #expect(trackID?.id == WebMOpusDemuxer.idTrackEntry)
        #expect(trackID?.length == 1)

        // 1-byte VINT size: 0x85 -> size 5
        let size1 = WebMOpusDemuxer.readVINTSize(from: [0x85], at: 0)
        #expect(size1?.size == 5)
        #expect(size1?.length == 1)

        // Unknown size: 0xFF (1-byte all data bits 1) -> nil size
        let unknown = WebMOpusDemuxer.readVINTSize(from: [0xFF], at: 0)
        #expect(unknown?.size == nil)
        #expect(unknown?.length == 1)

        // Signed 1-byte VINT: bias is 63; raw 63 (0xBF) -> 0, raw 73 (0xC9) -> +10, raw 53 (0xB5) -> -10
        #expect(WebMOpusDemuxer.readSignedVINT(from: [0xBF], at: 0)?.value == 0)
        #expect(WebMOpusDemuxer.readSignedVINT(from: [0xC9], at: 0)?.value == 10)
        #expect(WebMOpusDemuxer.readSignedVINT(from: [0xB5], at: 0)?.value == -10)
    }

    @Test("OpusHead RFC 7845 parser extracts channels, pre-skip, rate, and output gain")
    func opusHeadParsing() {
        var bytes = Array("OpusHead".utf8)
        bytes.append(1)           // version
        bytes.append(2)           // channels = 2
        bytes.append(contentsOf: [0x38, 0x01]) // pre-skip = 312 (LE)
        bytes.append(contentsOf: [0x80, 0xBB, 0x00, 0x00]) // 48000 Hz (LE)
        bytes.append(contentsOf: [0x00, 0x00]) // output gain = 0 dB
        bytes.append(0)           // mapping family

        let parsed = WebMOpusDemuxer.parseOpusHead(bytes)
        #expect(parsed != nil)
        #expect(parsed?.channels == 2)
        #expect(parsed?.preSkip == 312)
        #expect(parsed?.sampleRate == 48_000)
        #expect(abs((parsed?.gainLinear ?? 0) - 1.0) < 0.001)

        // Reject invalid magic
        #expect(WebMOpusDemuxer.parseOpusHead([UInt8](repeating: 0, count: 19)) == nil)
    }

    @Test("RFC 6716 Opus TOC frame counting across 20ms, 10ms, dual-frame, and multi-frame packets")
    func opusTOCFrameCounts() {
        // Config 31 (CELT FB 20ms = 960 samples), code 0 (1 frame): (31 << 3) | 0 = 0xF8
        #expect(WebMOpusDemuxer.opusPacketFrameCount48k(Data([0xF8, 0x01])) == 960)
        // Config 30 (CELT FB 10ms = 480 samples), code 1 (2 equal frames): (30 << 3) | 1 = 0xF1
        #expect(WebMOpusDemuxer.opusPacketFrameCount48k(Data([0xF1, 0x01, 0x02])) == 960)
        // Config 13 (Hybrid FB 20ms = 960 samples), code 3 (arbitrary count = 3): (13 << 3) | 3 = 0x6B
        #expect(WebMOpusDemuxer.opusPacketFrameCount48k(Data([0x6B, 0x03, 0x00])) == 2880)
        // Empty packet -> 0
        #expect(WebMOpusDemuxer.opusPacketFrameCount48k(Data()) == 0)
    }

    @Test("Synthetic WebM header parser locates A_OPUS track, pre-skip, and first Cluster offset")
    func syntheticWebMHeaderParsing() {
        func elem(_ id: [UInt8], _ body: [UInt8]) -> [UInt8] {
            precondition(body.count < 127)
            return id + [UInt8(0x80 | body.count)] + body
        }

        // Minimal EBML header
        let ebml = elem([0x1A, 0x45, 0xDF, 0xA3], elem([0x42, 0x82], Array("webm".utf8)))

        // Info: TimestampScale = 1_000_000 (0x0F4240)
        let tsScale = elem([0x2A, 0xD7, 0xB1], [0x0F, 0x42, 0x40])
        let info = elem([0x15, 0x49, 0xA9, 0x66], tsScale)

        // OpusHead CodecPrivate
        var opusHead = Array("OpusHead".utf8)
        opusHead.append(contentsOf: [1, 2, 0x38, 0x01, 0x80, 0xBB, 0x00, 0x00, 0x00, 0x00, 0])

        let trackNum = elem([0xD7], [0x01])
        let trackType = elem([0x83], [0x02]) // Audio
        let codecID = elem([0x86], Array("A_OPUS".utf8))
        let codecPrivate = elem([0x63, 0xA2], opusHead)
        let trackEntry = elem([0xAE], trackNum + trackType + codecID + codecPrivate)
        let tracks = elem([0x16, 0x54, 0xAE, 0x6B], trackEntry)

        // Cluster marker immediately after Tracks
        let cluster = elem([0x1F, 0x43, 0xB6, 0x75], elem([0xE7], [0x00]))

        let segmentBody = info + tracks + cluster
        // 2-byte VINT size for segment
        let segSize = segmentBody.count
        let segSizeBytes: [UInt8] = [UInt8(0x40 | ((segSize >> 8) & 0x3F)), UInt8(segSize & 0xFF)]
        let fileBytes = ebml + [0x18, 0x53, 0x80, 0x67] + segSizeBytes + segmentBody

        let header = WebMOpusDemuxer.parseHeader(from: Data(fileBytes))
        #expect(header != nil)
        #expect(header?.audioTrackNumber == 1)
        #expect(header?.channelCount == 2)
        #expect(header?.sampleRateHz == 48_000)
        #expect(header?.preSkipSamples48k == 312)
        #expect((header?.firstClusterOffset ?? -1) > 0)
    }

    @Test("SimpleBlock demuxer handles unlaced, Xiph, Fixed-size, and EBML lacing")
    func blockPacketLacing() {
        // Track 1 (0x81), relTime = 0 (0x00, 0x00), unlaced flags = 0x80 (keyframe, lacing=0)
        let unlaced: [UInt8] = [0x81, 0x00, 0x00, 0x80, 0xF8, 0xAA, 0xBB]
        let p0 = WebMOpusDemuxer.parseBlockPackets(
            payload: unlaced, expectedTrack: 1, clusterTimestampMs: 100, timestampScaleNs: 1_000_000
        )
        #expect(p0.count == 1)
        #expect(p0[0].timestampMs == 100)
        #expect(p0[0].data == Data([0xF8, 0xAA, 0xBB]))
        #expect(p0[0].frameCount48k == 960)

        // Fixed-size lacing (flags = 0x04 -> lacing 2): 2 frames (count byte = 1), 2 bytes each
        let fixed: [UInt8] = [0x81, 0x00, 0x00, 0x04, 0x01, 0xF8, 0x11, 0xF8, 0x22]
        let pFixed = WebMOpusDemuxer.parseBlockPackets(
            payload: fixed, expectedTrack: 1, clusterTimestampMs: 200, timestampScaleNs: 1_000_000
        )
        #expect(pFixed.count == 2)
        #expect(pFixed[0].timestampMs == 200)
        #expect(pFixed[1].timestampMs == 220) // +20 ms (960 / 48)

        // Xiph lacing (flags = 0x02 -> lacing 1): 2 frames (count byte = 1), first size = 2, second = 3
        let xiph: [UInt8] = [0x81, 0x00, 0x00, 0x02, 0x01, 0x02, 0xF8, 0x01, 0xF8, 0x02, 0x03]
        let pXiph = WebMOpusDemuxer.parseBlockPackets(
            payload: xiph, expectedTrack: 1, clusterTimestampMs: 0, timestampScaleNs: 1_000_000
        )
        #expect(pXiph.count == 2)
        #expect(pXiph[0].data.count == 2)
        #expect(pXiph[1].data.count == 3)

        // EBML lacing (flags = 0x06 -> lacing 3): 3 frames (count = 2), sizes: 2 (0x82), delta +1 (0xC0 -> 64-63=+1 -> 3), last = 2
        let ebml: [UInt8] = [0x81, 0x00, 0x00, 0x06, 0x02, 0x82, 0xC0, 0xF8, 0x01, 0xF8, 0x02, 0x03, 0xF8, 0x04]
        let pEbml = WebMOpusDemuxer.parseBlockPackets(
            payload: ebml, expectedTrack: 1, clusterTimestampMs: 0, timestampScaleNs: 1_000_000
        )
        #expect(pEbml.count == 3)
        #expect(pEbml.map(\.data.count) == [2, 3, 2])
    }

    @Test("WebM Opus routing predicate separates WebM/Opus (itag 251) from MP4/Opus (itag 774) and AAC")
    func webMOpusRoutingPredicate() throws {
        let webmURL = try #require(URL(string: "https://rr1.googlevideo.com/videoplayback?itag=251&mime=audio%2Fwebm"))
        let mp4OpusURL = try #require(URL(string: "https://rr1.googlevideo.com/videoplayback?itag=774&mime=audio%2Fmp4"))
        let aacURL = try #require(URL(string: "https://rr1.googlevideo.com/videoplayback?itag=140&mime=audio%2Fmp4"))

        #expect(ProgressiveWebMOpusStream.shouldUseWebMOpusStreamer(
            codecName: "Opus",
            mimeType: "audio/webm; codecs=\"opus\"",
            url: webmURL
        ) == true)

        #expect(ProgressiveWebMOpusStream.shouldUseWebMOpusStreamer(
            codecName: "Opus",
            mimeType: "audio/mp4; codecs=\"opus\"",
            url: mp4OpusURL
        ) == false)

        #expect(ProgressiveWebMOpusStream.shouldUseWebMOpusStreamer(
            codecName: "AAC",
            mimeType: "audio/mp4; codecs=\"mp4a.40.2\"",
            url: aacURL
        ) == false)
    }

    @Test("CoreAudio kAudioFormatOpus decoder initializes cleanly on Apple platforms")
    func coreAudioOpusDecoderInit() throws {
        let decoder = try CoreAudioOpusDecoder(inputChannels: 2, outputSampleRate: 48_000)
        #expect(decoder.inputChannels == 2)
        #expect(decoder.outputSampleRate == 48_000)
        decoder.reset()
    }
}
