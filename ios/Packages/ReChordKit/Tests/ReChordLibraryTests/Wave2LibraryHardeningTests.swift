// ReChordLibraryTests — Wave 2 regression tests for crash-safe streaming tag editing,
// CUE-split refusal, BOM playlist/CUE parsing, large-PICTURE FLAC scanning, and ArtworkCache hygiene.

import Foundation
import Testing
@testable import ReChordCore
@testable import ReChordLibrary

@Suite("Wave 2 Library & Tag Editor Hardening")
struct Wave2LibraryHardeningTests {

    // MARK: - Synthetic Container Helpers

    private static func makeSynchsafe(_ value: Int) -> [UInt8] {
        [
            UInt8((value >> 21) & 0x7F),
            UInt8((value >> 14) & 0x7F),
            UInt8((value >> 7) & 0x7F),
            UInt8(value & 0x7F),
        ]
    }

    private static func makeID3Frame(id: String, body: Data, v24: Bool) -> Data {
        var out = Data(id.utf8.prefix(4))
        let len = body.count
        if v24 {
            out.append(contentsOf: makeSynchsafe(len))
        } else {
            out.append(contentsOf: [
                UInt8((len >> 24) & 0xFF),
                UInt8((len >> 16) & 0xFF),
                UInt8((len >> 8) & 0xFF),
                UInt8(len & 0xFF),
            ])
        }
        out.append(contentsOf: [0x00, 0x00]) // flags
        out.append(body)
        return out
    }

    private static func makeID3TextFrame(id: String, text: String, v24: Bool) -> Data {
        var body = Data([0x03]) // UTF-8 encoding
        body.append(Data(text.utf8))
        return makeID3Frame(id: id, body: body, v24: v24)
    }

    private static func makeSyntheticMP3(v24: Bool, includeAPIC: Bool, audioBytes: Data = Data(repeating: 0xFF, count: 2048)) -> Data {
        var frames = Data()
        frames.append(makeID3TextFrame(id: "TIT2", text: "Original Title", v24: v24))
        frames.append(makeID3TextFrame(id: "TPE1", text: "Original Artist", v24: v24))
        frames.append(makeID3TextFrame(id: "TALB", text: "Original Album", v24: v24))
        frames.append(makeID3TextFrame(id: v24 ? "TDRC" : "TYER", text: "2020", v24: v24))
        frames.append(makeID3TextFrame(id: "TRCK", text: "1", v24: v24))
        // Unmanaged custom TXXX frame (ReplayGain)
        var txxxBody = Data([0x03])
        txxxBody.append(Data("REPLAYGAIN_TRACK_GAIN\0-6.50 dB".utf8))
        frames.append(makeID3Frame(id: "TXXX", body: txxxBody, v24: v24))
        if includeAPIC {
            var apicBody = Data([0x00]) // ISO-8859-1
            apicBody.append(Data("image/jpeg\0".utf8))
            apicBody.append(0x03) // Front cover
            apicBody.append(0x00) // empty description
            apicBody.append(Data([0xFF, 0xD8, 0xFF, 0xE0, 0x01, 0x02, 0x03, 0x04]))
            frames.append(makeID3Frame(id: "APIC", body: apicBody, v24: v24))
        }
        var mp3 = Data("ID3".utf8)
        mp3.append(v24 ? 0x04 : 0x03)
        mp3.append(0x00)
        mp3.append(0x00) // flags
        mp3.append(contentsOf: makeSynchsafe(frames.count))
        mp3.append(frames)
        mp3.append(audioBytes)
        return mp3
    }

    private static func makeFLACBlock(type: UInt8, isLast: Bool, payload: Data) -> Data {
        var block = Data()
        block.append((isLast ? 0x80 : 0x00) | (type & 0x7F))
        let len = payload.count
        block.append(UInt8((len >> 16) & 0xFF))
        block.append(UInt8((len >> 8) & 0xFF))
        block.append(UInt8(len & 0xFF))
        block.append(payload)
        return block
    }

    private static func appendLE32(_ value: UInt32, to data: inout Data) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 24) & 0xFF))
    }

    private static func makeVorbisCommentPayload(vendor: String, entries: [String]) -> Data {
        var out = Data()
        let vData = Data(vendor.utf8)
        appendLE32(UInt32(vData.count), to: &out)
        out.append(vData)
        appendLE32(UInt32(entries.count), to: &out)
        for entry in entries {
            let eData = Data(entry.utf8)
            appendLE32(UInt32(eData.count), to: &out)
            out.append(eData)
        }
        return out
    }

    private static func makeStreamInfoPayload(sampleRate: Int = 96_000, channels: Int = 2, bitsPerSample: Int = 24, totalSamples: UInt64 = 96_000 * 180) -> Data {
        var si = Data(repeating: 0, count: 34)
        // Bytes 10..17 pack: sampleRate (20 bits) | channels-1 (3 bits) | bps-1 (5 bits) | totalSamples (36 bits)
        let sr = UInt64(sampleRate)
        let ch = UInt64(channels - 1)
        let bps = UInt64(bitsPerSample - 1)
        let packed: UInt64 = (sr << 44) | (ch << 41) | (bps << 36) | (totalSamples & 0xF_FFFF_FFFF)
        for i in 0..<8 {
            si[10 + i] = UInt8((packed >> UInt64((7 - i) * 8)) & 0xFF)
        }
        return si
    }

    private static func makeSyntheticFLAC(
        pictureSize: Int = 0,
        audioBytes: Data = Data([0xFF, 0xF8, 0x69, 0x18] + Array(repeating: UInt8(0xAA), count: 1024))
    ) -> Data {
        var data = Data("fLaC".utf8)
        let si = makeStreamInfoPayload()
        let vc = makeVorbisCommentPayload(
            vendor: "reference libFLAC 1.4.3",
            entries: [
                "TITLE=Before Title",
                "ARTIST=Before Artist",
                "ALBUM=Before Album",
                "DATE=2021",
                "TRACKNUMBER=2",
                "REPLAYGAIN_TRACK_GAIN=-7.25 dB",
                "ISRC=USRC17607839",
            ]
        )
        if pictureSize > 0 {
            data.append(makeFLACBlock(type: 0, isLast: false, payload: si))
            data.append(makeFLACBlock(type: 6, isLast: false, payload: Data(repeating: 0xAB, count: pictureSize)))
            data.append(makeFLACBlock(type: 4, isLast: true, payload: vc))
        } else {
            data.append(makeFLACBlock(type: 0, isLast: false, payload: si))
            data.append(makeFLACBlock(type: 4, isLast: true, payload: vc))
        }
        data.append(audioBytes)
        return data
    }

    // MARK: - Tests

    @Test("AudioTagEditor preserves APIC artwork, TXXX ReplayGain, and audio bytes on MP3 ID3v2.3 and ID3v2.4 writes (including padded whitespace)")
    func mp3PreservesArtworkAndUnmanagedFrames() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord_w2_mp3_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        for isV24 in [false, true] {
            let audioTail = Data((0..<4096).map { UInt8($0 & 0xFF) })
            let fileURL = dir.appendingPathComponent(isV24 ? "track_v24.mp3" : "track_v23.mp3")
            try Self.makeSyntheticMP3(v24: isV24, includeAPIC: true, audioBytes: audioTail).write(to: fileURL)

            let updatedWithSpaces = AudioTagPayload(
                title: "  After Title  ",
                artist: "After Artist ",
                album: " After Album",
                year: " 2026 ",
                trackNumber: "9 "
            )
            let expectedTrimmed = AudioTagPayload(
                title: "After Title",
                artist: "After Artist",
                album: "After Album",
                year: "2026",
                trackNumber: "9"
            )
            try await AudioTagEditor.writeTags(updatedWithSpaces, to: fileURL)

            let readBack = try await AudioTagEditor.readTags(from: fileURL)
            #expect(readBack == expectedTrimmed)

            let raw = try Data(contentsOf: fileURL)
            // Verify ID3 version preserved
            #expect(raw[3] == (isV24 ? 0x04 : 0x03))
            // Verify APIC & TXXX unmanaged frames were NOT wiped
            #expect(raw.range(of: Data("APIC".utf8)) != nil)
            #expect(raw.range(of: Data("REPLAYGAIN_TRACK_GAIN".utf8)) != nil)
            // Verify audio frames byte-identical at end of file
            #expect(raw.suffix(audioTail.count) == audioTail)
        }
    }

    @Test("AudioTagEditor preserves unmanaged Vorbis comments, vendor string, and audio payload on FLAC writes")
    func flacPreservesUnmanagedCommentsAndAudio() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord_w2_flac_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let audioTail = Data((0..<4096).map { UInt8(($0 * 7) & 0xFF) })
        let fileURL = dir.appendingPathComponent("sample.flac")
        try Self.makeSyntheticFLAC(pictureSize: 2048, audioBytes: audioTail).write(to: fileURL)

        let updated = AudioTagPayload(
            title: "Remastered Song",
            artist: "Studio Artist",
            album: "Hi-Res LP",
            year: "2025",
            trackNumber: "4"
        )
        try await AudioTagEditor.writeTags(updated, to: fileURL)

        let readBack = try await AudioTagEditor.readTags(from: fileURL)
        #expect(readBack == updated)

        let raw = try Data(contentsOf: fileURL)
        #expect(raw.range(of: Data("reference libFLAC 1.4.3".utf8)) != nil)
        #expect(raw.range(of: Data("REPLAYGAIN_TRACK_GAIN=-7.25 dB".utf8)) != nil)
        #expect(raw.range(of: Data("ISRC=USRC17607839".utf8)) != nil)
        #expect(raw.suffix(audioTail.count) == audioTail)
    }

    @Test("AudioTagEditor refuses edits to CUE-split tracks without touching the backing album file")
    func refusesCueSplitTagEdits() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord_w2_cue_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let flacURL = dir.appendingPathComponent("album.flac")
        let original = Self.makeSyntheticFLAC()
        try original.write(to: flacURL)

        let cueSong = Song(
            videoId: "cue-track-1",
            title: "Track 1",
            artist: "Album Artist",
            localURL: flacURL,
            sourceKind: .local,
            cueStartSeconds: 120.0,
            cueEndSeconds: 300.0
        )
        #expect(cueSong.isCueSplitTrack == true)
        #expect(AudioTagEditor.canEditTags(for: cueSong) == false)

        do {
            try await AudioTagEditor.writeTags(AudioTagPayload(title: "Hacked"), to: flacURL, for: cueSong)
            Issue.record("Expected cueSplitTrackUnsupported error")
        } catch let err as AudioTagEditorError {
            if case .cueSplitTrackUnsupported = err {
                // Expected
            } else {
                Issue.record("Unexpected AudioTagEditorError: \(err)")
            }
        }
        // Backing file must be completely untouched
        #expect(try Data(contentsOf: flacURL) == original)
    }

    @Test("CueSheetParser & PlaylistParser handle UTF-8 BOM and reset stale #EXTINF durations on consecutive headers")
    func bomAndMalformedCuePlaylistParsing() {
        let bomCue = "\u{FEFF}PERFORMER \"BOM Artist\"\nTITLE \"BOM Album\"\nFILE \"album.flac\" WAVE\n  TRACK 01 AUDIO\n    TITLE \"First Track\"\n    INDEX 01 00:00:00\n  TRACK 02 AUDIO\n    TITLE \"Second Track\"\n    INDEX 01 03:45:37\n"
        let sheet = CueSheetParser.parse(bomCue)
        #expect(sheet.albumPerformer == "BOM Artist")
        #expect(sheet.albumTitle == "BOM Album")
        #expect(sheet.tracks.count == 2)
        #expect(sheet.tracks[0].title == "First Track")
        #expect(sheet.tracks[1].startSeconds > 225.0 && sheet.tracks[1].startSeconds < 226.0)

        let bomM3U = "\u{FEFF}#EXTM3U\n#EXTINF:200,Artist One - Track One\n#EXTINF:-1,Live Stream\nstream_entry.flac\n#EXTINF:180,Artist Two - Track Two\ntrack_two.flac\n"
        let entries = PlaylistParser.parseM3U(bomM3U)
        #expect(entries.count == 2)
        // Second #EXTINF:-1 header must reset stale duration 200 and title from the preceding header
        #expect(entries[0].location == "stream_entry.flac")
        #expect(entries[0].durationSeconds == nil)
        #expect(entries[0].title == "Live Stream")
        #expect(entries[1].location == "track_two.flac")
        #expect(entries[1].durationSeconds == 180)
        #expect(entries[1].title == "Artist Two - Track Two")
    }

    @Test("TolerantFlacMetadataParser seeks past >256 KB embedded PICTURE blocks to read Vorbis comments")
    func flacParserSeeksPastLargePictureBlock() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord_w2_bigpic_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let flacURL = dir.appendingPathComponent("large_cover.flac")
        // 350 KB PICTURE block before VORBIS_COMMENT (previously truncated at 256 KB)
        try Self.makeSyntheticFLAC(pictureSize: 350 * 1024).write(to: flacURL)

        let meta = TolerantFlacMetadataParser.parse(fileURL: flacURL)
        #expect(meta != nil)
        #expect(meta?.sampleRateHz == 96_000)
        #expect(meta?.bitDepth == 24)
        #expect(meta?.title == "Before Title")
        #expect(meta?.artist == "Before Artist")
        #expect(meta?.albumName == "Before Album")
    }

    @Test("ArtworkCache remote URL normalization preserves distinguishing query parameters")
    func artworkCachePreservesQueryStrings() async {
        let urlA = URL(string: "https://lh3.googleusercontent.com/art=w60-h60?id=alpha&token=1")!
        let urlB = URL(string: "https://lh3.googleusercontent.com/art=w60-h60?id=beta&token=1")!
        // Different query strings must never collide under the same cache key
        let keyA = ArtworkCache.remoteCacheKey(for: urlA, maxPixelSize: 256)
        let keyB = ArtworkCache.remoteCacheKey(for: urlB, maxPixelSize: 256)
        #expect(keyA != keyB)
        #expect(keyA.contains("id=alpha"))
        #expect(keyB.contains("id=beta"))

        let cache = ArtworkCache.shared
        await cache.invalidate(forRemoteURL: urlA)
        await cache.invalidate(forRemoteURL: urlB)
        #expect(cache.cachedThumbnailSync(forAudioURL: nil, remoteURL: urlA, maxPixelSize: 256) == nil)
        #expect(cache.cachedThumbnailSync(forAudioURL: nil, remoteURL: urlB, maxPixelSize: 256) == nil)
        await cache.updateDiskCacheLimit(megabytes: 128)
        await cache.purgeAll()
    }
}
