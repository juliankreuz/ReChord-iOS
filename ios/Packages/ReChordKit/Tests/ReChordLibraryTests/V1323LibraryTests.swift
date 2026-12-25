// ReChordLibraryTests — Unit tests for ReChord v1.32.1–v1.32.3 library parity.
// Covers FLAC Vorbis MQA detection (MQAENCODER / ENCODER + ORIGINALSAMPLERATE)
// and ArtworkCache bounded missing-local negative cache & invalidation.

import Foundation
import Testing
@testable import ReChordLibrary

@Suite("ReChord v1.32.3 Library Parity")
struct V1323LibraryTests {

    @Test("TolerantFlacMetadataParser.parseMqaInfo detects MQAENCODER and MQAEncode tags")
    func flacMqaVorbisDetection() {
        let standardMqa = TolerantFlacMetadataParser.parseMqaInfo(comments: [
            "TITLE": "Studio Master",
            "MQAENCODER": "MQAEncode v1.1, 2.3.3+800",
            "ORIGINALSAMPLERATE": "192000",
        ])
        #expect(standardMqa.isMqa == true)
        #expect(standardMqa.originalSampleRateHz == 192_000)

        let encoderFallback = TolerantFlacMetadataParser.parseMqaInfo(comments: [
            "encoder": "MQAEncode v2.0",
            "originalsamplerate": "88200",
        ])
        #expect(encoderFallback.isMqa == true)
        #expect(encoderFallback.originalSampleRateHz == 88_200)

        let mqaWithoutOrigRate = TolerantFlacMetadataParser.parseMqaInfo(comments: [
            "MQAENCODER": "MQAEncode v1.1",
            "ORIGINALSAMPLERATE": "not-a-number",
        ])
        #expect(mqaWithoutOrigRate.isMqa == true)
        #expect(mqaWithoutOrigRate.originalSampleRateHz == nil)

        let plainFlac = TolerantFlacMetadataParser.parseMqaInfo(comments: [
            "ENCODER": "reference libFLAC 1.4.3",
            "ORIGINALSAMPLERATE": "96000",
        ])
        #expect(plainFlac.isMqa == false)
        #expect(plainFlac.originalSampleRateHz == nil)
    }

    @Test("ArtworkCache caches missing local artwork paths and clears on invalidation / rescan")
    func artworkCacheMissingLocalNegativeCache() async throws {
        let tempAudioURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord_no_art_\(UUID().uuidString).flac")
        try Data([0x66, 0x4C, 0x61, 0x43]).write(to: tempAudioURL)
        defer { try? FileManager.default.removeItem(at: tempAudioURL) }

        let cache = ArtworkCache()
        #expect(cache.isKnownMissingLocalArtwork(for: tempAudioURL) == false)

        // Loading artwork from an existing file with no embedded artwork records it in the negative cache
        let img = await cache.thumbnail(forAudioURL: tempAudioURL, maxPixelSize: 128)
        #expect(img == nil)
        #expect(cache.isKnownMissingLocalArtwork(for: tempAudioURL) == true)

        // Targeted invalidation removes that path
        await cache.invalidate(forAudioURL: tempAudioURL)
        #expect(cache.isKnownMissingLocalArtwork(for: tempAudioURL) == false)

        // Full rescan clear wipes the negative cache synchronously
        _ = await cache.thumbnail(forAudioURL: tempAudioURL, maxPixelSize: 128)
        #expect(cache.isKnownMissingLocalArtwork(for: tempAudioURL) == true)
        cache.clearMissingLocalCache()
        #expect(cache.isKnownMissingLocalArtwork(for: tempAudioURL) == false)
    }
}
