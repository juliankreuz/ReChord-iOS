// ReChordLibraryTests — Unit tests for tolerant FLAC metadata & audio frame sync parsing
// (Upstream v1.31.0 ID3v2-prefixed / padded FLAC & RFC 9639 CRC-8 sync verification).

import Foundation
import Testing
@testable import ReChordLibrary

@Suite("Tolerant FLAC Metadata Parser (v1.31.0)")
struct TolerantFlacParserTests {

    /// Builds a minimal valid FLAC byte stream with optional leading ID3v2 header,
    /// STREAMINFO block, VORBIS_COMMENT block, and a valid CRC-8 FLAC audio frame header.
    private func makeSyntheticFlac(
        prependID3v2: Bool,
        sampleRate: Int = 96_000,
        channels: Int = 2,
        bitDepth: Int = 24,
        totalSamples: Int64 = 96_000 * 180,
        tags: [String] = ["TITLE=Hi-Res Test", "ARTIST=ReChord Lab", "ALBUM=Reference Masters", "TRACKNUMBER=3/10", "DATE=2026"]
    ) -> Data {
        var bytes: [UInt8] = []

        if prependID3v2 {
            // Minimal ID3v2.3 header with 16 bytes of dummy tag payload (syncsafe size = 16)
            bytes.append(contentsOf: [0x49, 0x44, 0x33, 0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x10])
            bytes.append(contentsOf: [UInt8](repeating: 0x00, count: 16))
        }

        // fLaC magic
        bytes.append(contentsOf: [0x66, 0x4C, 0x61, 0x43])

        // Block 0: STREAMINFO (type 0, not last -> 0x00, length = 34)
        bytes.append(contentsOf: [0x00, 0x00, 0x00, 34])
        var si = [UInt8](repeating: 0, count: 34)
        // Min/max block size = 4096
        si[0] = 0x10; si[1] = 0x00; si[2] = 0x10; si[3] = 0x00
        // Bytes 10..17 pack: sampleRate(20) | (channels-1)(3) | (bps-1)(5) | totalSamples(36)
        let sr = UInt64(sampleRate) & 0xFFFFF
        let ch = UInt64(channels - 1) & 0x7
        let bps = UInt64(bitDepth - 1) & 0x1F
        let ts = UInt64(totalSamples) & 0xF_FFFF_FFFF
        let packed = (sr << 44) | (ch << 41) | (bps << 36) | ts
        for i in 0..<8 {
            si[10 + i] = UInt8((packed >> (56 - i * 8)) & 0xFF)
        }
        bytes.append(contentsOf: si)

        // Block 1: VORBIS_COMMENT (type 4, last -> 0x84)
        var vc: [UInt8] = []
        func appendLE32(_ v: UInt32) {
            vc.append(UInt8(v & 0xFF))
            vc.append(UInt8((v >> 8) & 0xFF))
            vc.append(UInt8((v >> 16) & 0xFF))
            vc.append(UInt8((v >> 24) & 0xFF))
        }
        let vendor = Array("ReChordTest".utf8)
        appendLE32(UInt32(vendor.count))
        vc.append(contentsOf: vendor)
        appendLE32(UInt32(tags.count))
        for tag in tags {
            let utf8 = Array(tag.utf8)
            appendLE32(UInt32(utf8.count))
            vc.append(contentsOf: utf8)
        }
        let vcLen = vc.count
        bytes.append(0x84)
        bytes.append(UInt8((vcLen >> 16) & 0xFF))
        bytes.append(UInt8((vcLen >> 8) & 0xFF))
        bytes.append(UInt8(vcLen & 0xFF))
        bytes.append(contentsOf: vc)

        // Append 5 bytes of trailing garbage, then a valid RFC 9639 FLAC audio frame header with CRC-8
        bytes.append(contentsOf: [0xDE, 0xAD, 0xFF, 0xF8, 0x00]) // false sync with bad CRC
        // Real frame header: sync 0xFF 0xF8, blockSizeCode 0xC (4096) | sampleRateCode 0x9 (44.1kHz) -> 0xC9,
        // channel 0x1 (stereo) | bps 0x4 (16-bit) | reserved 0 -> 0x18, frameNumber 0x00
        let frameHeader: [UInt8] = [0xFF, 0xF8, 0xC9, 0x18, 0x00]
        var crc: UInt8 = 0
        for b in frameHeader {
            crc ^= b
            for _ in 0..<8 {
                crc = (crc & 0x80) != 0 ? ((crc << 1) ^ 0x07) : (crc << 1)
            }
        }
        bytes.append(contentsOf: frameHeader)
        bytes.append(crc)

        return Data(bytes)
    }

    @Test("Parses ID3v2-prefixed FLAC STREAMINFO and Vorbis Comments cleanly")
    func parsesID3PrefixedFlac() throws {
        let data = makeSyntheticFlac(prependID3v2: true)
        let parsed = try #require(TolerantFlacMetadataParser.parse(data: data))

        #expect(parsed.title == "Hi-Res Test")
        #expect(parsed.artist == "ReChord Lab")
        #expect(parsed.albumName == "Reference Masters")
        #expect(parsed.trackNumber == 3)
        #expect(parsed.year == 2026)
        #expect(parsed.sampleRateHz == 96_000)
        #expect(parsed.bitDepth == 24)
        #expect(parsed.channelCount == 2)
        #expect(abs((parsed.durationSeconds ?? 0) - 180.0) < 0.01)
    }

    @Test("Skips false 0xFFF8 bytes and locates valid CRC-8 FLAC audio frame offset")
    func locatesCRCValidatedFlacFrame() throws {
        let data = makeSyntheticFlac(prependID3v2: false)
        let bytes = Array(data)
        // Expected valid frame sits right at the end (6 bytes long: 5 header + 1 CRC-8)
        let expectedOffset = bytes.count - 6
        let found = try #require(TolerantFlacMetadataParser.findValidFlacFrameOffset(in: bytes, startingAt: bytes.count - 11))
        #expect(found == expectedOffset)
    }
}
