// ReChordLibraryTests — Unit tests for Ogg Vorbis / Ogg Opus tag & cover-art editing,
// M4B / ALAC format support, and bulk album tag editing (#152 parity).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Testing
@testable import ReChordCore
@testable import ReChordLibrary

@Suite("Ogg/Opus/M4B/ALAC Tagging & Bulk Album Tag Editor (#152)")
struct AudioTagEditorExtendedFormatTests {

    private func makeOggPage(
        headerType: UInt8,
        granule: UInt64,
        serial: UInt32,
        sequence: UInt32,
        packets: [[UInt8]]
    ) -> Data {
        var segTable: [UInt8] = []
        var body: [UInt8] = []
        for pkt in packets {
            var remaining = pkt.count
            while remaining >= 255 {
                segTable.append(255)
                remaining -= 255
            }
            segTable.append(UInt8(remaining))
            body.append(contentsOf: pkt)
        }
        var page: [UInt8] = [0x4F, 0x67, 0x67, 0x53, 0x00, headerType]
        var g = granule.littleEndian
        withUnsafeBytes(of: &g) { page.append(contentsOf: $0) }
        var s = serial.littleEndian
        withUnsafeBytes(of: &s) { page.append(contentsOf: $0) }
        var seq = sequence.littleEndian
        withUnsafeBytes(of: &seq) { page.append(contentsOf: $0) }
        page.append(contentsOf: [0, 0, 0, 0]) // CRC placeholder
        page.append(UInt8(segTable.count))
        page.append(contentsOf: segTable)
        page.append(contentsOf: body)

        let crc = AudioTagEditor.oggCrc32(page)
        var crcLE = crc.littleEndian
        withUnsafeBytes(of: &crcLE) { bytes in
            for i in 0..<4 { page[22 + i] = bytes[i] }
        }
        return Data(page)
    }

    private func makeSyntheticOggOpus(
        initialComments: [(String, String)] = [("TITLE", "Old Opus"), ("R128_TRACK_GAIN", "-256")]
    ) -> Data {
        // Page 0: OpusHead (19 bytes)
        var opusHead: [UInt8] = Array("OpusHead".utf8)
        opusHead.append(contentsOf: [1, 2, 0, 0, 0x80, 0xBB, 0, 0, 0, 0, 0])
        // Page 1: OpusTags
        var opusTags: [UInt8] = Array("OpusTags".utf8)
        let vendor = Array("ReChordTest".utf8)
        var vLen = UInt32(vendor.count).littleEndian
        withUnsafeBytes(of: &vLen) { opusTags.append(contentsOf: $0) }
        opusTags.append(contentsOf: vendor)
        var cCount = UInt32(initialComments.count).littleEndian
        withUnsafeBytes(of: &cCount) { opusTags.append(contentsOf: $0) }
        for (k, v) in initialComments {
            let entry = Array("\(k)=\(v)".utf8)
            var eLen = UInt32(entry.count).littleEndian
            withUnsafeBytes(of: &eLen) { opusTags.append(contentsOf: $0) }
            opusTags.append(contentsOf: entry)
        }
        // Page 2: Dummy audio packet
        let audioPacket: [UInt8] = [0xFC, 0x01, 0x02, 0x03, 0x04, 0x05]

        var out = Data()
        out.append(makeOggPage(headerType: 0x02, granule: 0, serial: 0x11223344, sequence: 0, packets: [opusHead]))
        out.append(makeOggPage(headerType: 0x00, granule: 0, serial: 0x11223344, sequence: 1, packets: [opusTags]))
        out.append(makeOggPage(headerType: 0x04, granule: 960, serial: 0x11223344, sequence: 2, packets: [audioPacket]))
        return out
    }

    private func makeSyntheticOggVorbis() -> Data {
        // Page 0: Vorbis identification header (\x01vorbis + 23 bytes)
        var idHeader: [UInt8] = [0x01] + Array("vorbis".utf8) + [UInt8](repeating: 0, count: 23)
        idHeader[11] = 2 // 2 channels
        // Page 1: Vorbis comment header (\x03vorbis) + setup header (\x05vorbis)
        var commentHeader: [UInt8] = [0x03] + Array("vorbis".utf8)
        let vendor = Array("ReChordTest".utf8)
        var vLen = UInt32(vendor.count).littleEndian
        withUnsafeBytes(of: &vLen) { commentHeader.append(contentsOf: $0) }
        commentHeader.append(contentsOf: vendor)
        var cCount = UInt32(1).littleEndian
        withUnsafeBytes(of: &cCount) { commentHeader.append(contentsOf: $0) }
        let entry = Array("TITLE=Old Vorbis".utf8)
        var eLen = UInt32(entry.count).littleEndian
        withUnsafeBytes(of: &eLen) { commentHeader.append(contentsOf: $0) }
        commentHeader.append(contentsOf: entry)
        commentHeader.append(0x01) // framing bit

        let setupHeader: [UInt8] = [0x05] + Array("vorbis".utf8) + [0xAA, 0xBB, 0xCC]
        let audioPacket: [UInt8] = [0x10, 0x20, 0x30, 0x40]

        var out = Data()
        out.append(makeOggPage(headerType: 0x02, granule: 0, serial: 0x55667788, sequence: 0, packets: [idHeader]))
        out.append(makeOggPage(headerType: 0x00, granule: 0, serial: 0x55667788, sequence: 1, packets: [commentHeader, setupHeader]))
        out.append(makeOggPage(headerType: 0x04, granule: 1024, serial: 0x55667788, sequence: 2, packets: [audioPacket]))
        return out
    }

    private func makeBox(_ type: String, body: Data) -> Data {
        var data = Data()
        let fourCC = type.data(using: .isoLatin1) ?? Data(type.utf8)
        let total = UInt32(4 + fourCC.count + body.count).bigEndian
        withUnsafeBytes(of: total) { data.append(contentsOf: $0) }
        data.append(fourCC)
        data.append(body)
        return data
    }

    private func makeSyntheticMP4() -> Data {
        let ftyp = makeBox("ftyp", body: Data("M4B \0\0\0\0M4B isom".utf8))
        let mdatPayload = Data([0xDE, 0xAD, 0xBE, 0xEF, 0x11, 0x22, 0x33, 0x44])
        var stcoBody = Data([0, 0, 0, 0, 0, 0, 0, 1])
        var offset = UInt32(0).bigEndian
        withUnsafeBytes(of: &offset) { stcoBody.append(contentsOf: $0) }
        let stbl = makeBox("stbl", body: makeBox("stco", body: stcoBody))
        let minf = makeBox("minf", body: stbl)
        let mdia = makeBox("mdia", body: minf)
        let trak = makeBox("trak", body: mdia)
        var moov = makeBox("moov", body: trak)
        let mdatPayloadOffset = ftyp.count + moov.count + 8
        var val = UInt32(mdatPayloadOffset).bigEndian
        let valBytes = withUnsafeBytes(of: &val) { Data($0) }
        moov.replaceSubrange((moov.count - 4)..<moov.count, with: valBytes)
        let mdat = makeBox("mdat", body: mdatPayload)
        var mp4 = Data()
        mp4.append(ftyp)
        mp4.append(moov)
        mp4.append(mdat)
        return mp4
    }

    @Test("AudioTagEditor.canWrite supports ogg, oga, opus, m4b, and alac")
    func extendedCanWriteFormats() {
        for ext in ["flac", "mp3", "m4a", "m4b", "alac", "mp4", "webm", "ogg", "oga", "opus"] {
            #expect(AudioTagEditor.canWrite(url: URL(fileURLWithPath: "/tmp/sample.\(ext)")) == true)
        }
        #expect(AudioTagEditor.canWrite(url: URL(fileURLWithPath: "/tmp/sample.wav")) == false)
    }

    @Test("Ogg Opus tags and METADATA_BLOCK_PICTURE cover round-trip cleanly while preserving unmanaged comments")
    func oggOpusRoundTripWithCover() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rechord_opus_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("track.opus")
        try makeSyntheticOggOpus().write(to: fileURL)

        let fakeJpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0xFF, 0xD9])
        let payload = AudioTagPayload(
            title: "Midnight City",
            artist: "M83",
            album: "Hurry Up, We're Dreaming",
            year: "2011-10-18",
            trackNumber: "2",
            albumArtist: "M83",
            genre: "Synthpop",
            discNumber: "1"
        )
        try await AudioTagEditor.writeTagsAndArtwork(payload, artworkData: fakeJpeg, artworkIsPng: false, to: fileURL)

        let readBack = try #require(AudioTagEditor.readOggTags(from: fileURL))
        #expect(readBack.title == "Midnight City")
        #expect(readBack.artist == "M83")
        #expect(readBack.album == "Hurry Up, We're Dreaming")
        #expect(readBack.albumArtist == "M83")
        #expect(readBack.genre == "Synthpop")
        #expect(readBack.year == "2011-10-18")
        #expect(readBack.trackNumber == "2")
        #expect(readBack.discNumber == "1")

        let extractedCover = AudioTagEditor.extractOggArtwork(try Data(contentsOf: fileURL))
        #expect(extractedCover == fakeJpeg)

        // Verify unmanaged ReplayGain/R128 comment survived intact in the rewritten file.
        let rawText = String(decoding: try Data(contentsOf: fileURL), as: UTF8.self)
        #expect(rawText.contains("R128_TRACK_GAIN=-256"))
    }

    @Test("Ogg Vorbis tags and cover round-trip cleanly across Vorbis setup header")
    func oggVorbisRoundTripWithCover() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rechord_vorbis_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("track.ogg")
        try makeSyntheticOggVorbis().write(to: fileURL)

        let fakePng = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00])
        let payload = AudioTagPayload(
            title: "Intro",
            artist: "The xx",
            album: "xx",
            year: "2009-08-14",
            trackNumber: "1",
            albumArtist: "The xx",
            genre: "Indie",
            discNumber: "1"
        )
        try await AudioTagEditor.writeTagsAndArtwork(payload, artworkData: fakePng, artworkIsPng: true, to: fileURL)

        let readBack = try #require(AudioTagEditor.readOggTags(from: fileURL))
        #expect(readBack.title == "Intro")
        #expect(readBack.artist == "The xx")
        #expect(readBack.year == "2009-08-14")
        #expect(AudioTagEditor.extractOggArtwork(try Data(contentsOf: fileURL)) == fakePng)
    }

    @Test("M4B container writes tags cleanly through MP4 box editor")
    func m4bWriteTags() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rechord_m4b_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("chapter1.m4b")
        try makeSyntheticMP4().write(to: fileURL)

        let payload = AudioTagPayload(
            title: "Chapter 1",
            artist: "Author",
            album: "Audiobook",
            year: "2024-06-01",
            trackNumber: "1",
            albumArtist: "Author",
            genre: "Spoken Word",
            discNumber: "1"
        )
        try await AudioTagEditor.writeTags(payload, to: fileURL)
        let bytes = try Data(contentsOf: fileURL)
        let utf8 = String(decoding: bytes, as: UTF8.self)
        #expect(utf8.contains("Chapter 1"))
        #expect(utf8.contains("2024-06-01"))
    }

    @Test("BatchAlbumTagPatch preserves mixed untouched fields and applies bulk updates atomically with CUE fallback")
    func batchAlbumTagPatchAndApply() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rechord_batch_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let opusURL = dir.appendingPathComponent("01.opus")
        try makeSyntheticOggOpus(initialComments: [
            ("TITLE", "Track One"),
            ("ARTIST", "Artist A"),
            ("ALBUM", "Old Album"),
            ("ALBUMARTIST", "Various"),
            ("GENRE", "Electronic"),
            ("DATE", "2020-05-01"),
        ]).write(to: opusURL)

        let track1 = Song(
            videoId: "local:1",
            title: "Track One",
            artist: "Artist A",
            thumbnailURL: nil,
            albumName: "Old Album",
            albumArtist: "Various",
            genre: "Electronic",
            trackNumber: 1,
            discNumber: 1,
            year: 2020,
            releaseDate: "2020-05-01",
            localURL: opusURL,
            sourceKind: .local
        )
        let track2Cue = Song(
            videoId: "local:2",
            title: "Track Two (CUE)",
            artist: "Artist B",
            thumbnailURL: nil,
            albumName: "Old Album",
            albumArtist: "Various",
            genre: "Ambient",
            trackNumber: 2,
            discNumber: 1,
            year: 2020,
            releaseDate: "2020-05-01",
            localURL: opusURL,
            sourceKind: .local,
            cueStartSeconds: 180.0,
            cueEndSeconds: 360.0
        )

        let summary = BatchAlbumTagPatch.InitialSummary.from(songs: [track1, track2Cue])
        #expect(summary.album == .init(value: "Old Album", isMixed: false))
        #expect(summary.artist.isMixed == true)
        #expect(summary.genre.isMixed == true)
        #expect(summary.releaseDate == .init(value: "2020-05-01", isMixed: false))

        // Leaving mixed artist blank resolves to .unchanged; clearing uniform albumArtist resolves to .clear.
        #expect(BatchAlbumTagPatch.resolveEdit(draft: "", initial: summary.artist) == .unchanged)
        #expect(BatchAlbumTagPatch.resolveEdit(draft: "   ", initial: summary.albumArtist) == .clear)
        #expect(BatchAlbumTagPatch.resolveEdit(draft: "New Album", initial: summary.album) == .set("New Album"))

        let patch = BatchAlbumTagPatch(
            album: .set("Remastered Album"),
            artist: .unchanged,
            albumArtist: .clear,
            genre: .unchanged,
            releaseDate: .set("2024-09-12"),
            discNumber: .unchanged
        )

        let result = await AudioTagEditor.applyBatchAlbumTags(patch, to: [track1, track2Cue])
        #expect(result.filesWrittenCount == 1)
        #expect(result.appOnlyCount == 1)
        #expect(result.updatedSongs.count == 2)
        // Mixed per-track artists & genres stay intact on each track!
        #expect(result.updatedSongs[0].artist == "Artist A")
        #expect(result.updatedSongs[0].genre == "Electronic")
        #expect(result.updatedSongs[0].albumName == "Remastered Album")
        #expect(result.updatedSongs[0].albumArtist == nil)
        #expect(result.updatedSongs[0].releaseDate == "2024-09-12")
        #expect(result.updatedSongs[0].year == 2024)
        #expect(result.updatedSongs[1].artist == "Artist B")
        #expect(result.updatedSongs[1].genre == "Ambient")
        #expect(result.updatedSongs[1].albumName == "Remastered Album")

        // Verify track1 file on disk was actually updated.
        let diskTags = try #require(AudioTagEditor.readOggTags(from: opusURL))
        #expect(diskTags.album == "Remastered Album")
        #expect(diskTags.year == "2024-09-12")
        #expect(diskTags.artist == "Artist A")
    }

    @Test("Ogg Vorbis re-pagination handles multi-page setup header without duplicating continuation page")
    func oggVorbisMultiPageSetupHeaderPreserved() throws {
        // Page 0: Vorbis identification header
        var idHeader: [UInt8] = [0x01] + Array("vorbis".utf8) + [UInt8](repeating: 0, count: 23)
        idHeader[11] = 2

        // Small comment header on page 1
        var commentHeader: [UInt8] = [0x03] + Array("vorbis".utf8)
        let vendor = Array("Test".utf8)
        var vLen = UInt32(vendor.count).littleEndian
        withUnsafeBytes(of: &vLen) { commentHeader.append(contentsOf: $0) }
        commentHeader.append(contentsOf: vendor)
        var cCount = UInt32(0).littleEndian
        withUnsafeBytes(of: &cCount) { commentHeader.append(contentsOf: $0) }
        commentHeader.append(0x01)

        // Setup header split across page 1 (255 bytes, continuing) and page 2 (continuation flag 0x01, 40 bytes)
        let setupPart1: [UInt8] = [0x05] + Array("vorbis".utf8) + [UInt8](repeating: 0xAA, count: 248)
        let setupPart2: [UInt8] = [UInt8](repeating: 0xBB, count: 40)
        let audioPacket: [UInt8] = [0x10, 0x20, 0x30, 0x40]

        // Build page 1 manually with commentHeader (complete) + setupPart1 (unterminated 255-byte segment)
        var page1: [UInt8] = [0x4F, 0x67, 0x67, 0x53, 0x00, 0x00]
        var g0 = UInt64(0).littleEndian
        withUnsafeBytes(of: &g0) { page1.append(contentsOf: $0) }
        var serial = UInt32(0x13572468).littleEndian
        withUnsafeBytes(of: &serial) { page1.append(contentsOf: $0) }
        var seq1 = UInt32(1).littleEndian
        withUnsafeBytes(of: &seq1) { page1.append(contentsOf: $0) }
        page1.append(contentsOf: [0, 0, 0, 0])
        page1.append(2) // 2 segments: commentHeader.count, 255
        page1.append(UInt8(commentHeader.count))
        page1.append(255)
        page1.append(contentsOf: commentHeader)
        page1.append(contentsOf: setupPart1)
        var crc1 = AudioTagEditor.oggCrc32(page1).littleEndian
        withUnsafeBytes(of: &crc1) { b in for i in 0..<4 { page1[22 + i] = b[i] } }

        // Page 2: continuation (0x01) finishing setupPart2
        let page2 = makeOggPage(headerType: 0x01, granule: 0, serial: 0x13572468, sequence: 2, packets: [setupPart2])
        // Page 3: audio packet (EOS 0x04)
        let page3 = makeOggPage(headerType: 0x04, granule: 1024, serial: 0x13572468, sequence: 3, packets: [audioPacket])

        var original = Data()
        original.append(makeOggPage(headerType: 0x02, granule: 0, serial: 0x13572468, sequence: 0, packets: [idHeader]))
        original.append(Data(page1))
        original.append(page2)
        original.append(page3)

        let payload = AudioTagPayload(title: "Updated", artist: "Artist", year: "2024-05-01")
        let rewritten = try AudioTagEditor.rewriteOggTagsAndArtwork(original, tags: payload, artworkData: nil, artworkIsPng: false)
        let readBack = try #require(AudioTagEditor.readOggTags(rewritten))
        #expect(readBack.title == "Updated")
        #expect(readBack.year == "2024-05-01")

        // Count OggS pages and ensure zero stray continuation pages after the setup header.
        let bytes = [UInt8](rewritten)
        var pageStarts: [Int] = []
        var i = 0
        while i + 27 <= bytes.count {
            if bytes[i] == 0x4F, bytes[i + 1] == 0x67, bytes[i + 2] == 0x67, bytes[i + 3] == 0x53 {
                pageStarts.append(i)
                let segCount = Int(bytes[i + 26])
                var bodyLen = 0
                for s in 0..<segCount { bodyLen += Int(bytes[i + 27 + s]) }
                i += 27 + segCount + bodyLen
            } else {
                break
            }
        }
        // Page 0 (BOS), Page 1 (comment), Page 2 (re-paginated setup header), Page 3 (audio EOS) = 4 pages total.
        #expect(pageStarts.count == 4)
        // Last page must be the EOS audio page (headerType == 0x04, not a duplicated 0x01 setup continuation).
        #expect(bytes[pageStarts.last! + 5] == 0x04)
    }

    @Test("ID3v2.3 splits YYYY-MM-DD into TYER + TDAT and drops stale TDAT when cleared to year-only")
    func id3v23TyerTdatRoundTrip() throws {
        // Minimal valid ID3v2.3 header with empty payload + 4 audio bytes
        let initialID3v23 = Data([0x49, 0x44, 0x33, 0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xFF, 0xFB, 0x90, 0x00])
        let withFullDate = try AudioTagEditor.rewriteID3v2(
            initialID3v23,
            tags: AudioTagPayload(title: "Song", artist: "Art", year: "2024-11-02")
        )
        let readFull = try #require(AudioTagEditor.readID3v2Tags(withFullDate))
        #expect(readFull.year == "2024-11-02")

        // Now edit to year-only "2025": stale TDAT ("0211") must NOT be resurrected!
        let withYearOnly = try AudioTagEditor.rewriteID3v2(
            withFullDate,
            tags: AudioTagPayload(title: "Song", artist: "Art", year: "2025")
        )
        let readYear = try #require(AudioTagEditor.readID3v2Tags(withYearOnly))
        #expect(readYear.year == "2025")
    }

    @Test("MP3 writeTagsAndArtwork succeeds read-back for ID3v2.3 YYYY-MM and ID3v2.4 non-canonical dates")
    func mp3WriteTagsReadBackVerificationForDates() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rechord_mp3_dates_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let v23URL = dir.appendingPathComponent("v23.mp3")
        try Data([0x49, 0x44, 0x33, 0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xFF, 0xFB, 0x90, 0x00]).write(to: v23URL)
        let song23 = Song(videoId: "mp3_23", title: "Old", artist: "Art", thumbnailURL: nil, localURL: v23URL, sourceKind: .local)
        try await AudioTagEditor.writeTagsAndArtwork(
            AudioTagPayload(title: "Title", artist: "Artist", album: "Album", year: "2024-05"),
            artworkData: nil,
            to: v23URL,
            for: song23
        )
        let read23 = try await AudioTagEditor.readTags(from: v23URL)
        #expect(read23.year == "2024")

        let v24URL = dir.appendingPathComponent("v24.mp3")
        try Data([0x49, 0x44, 0x33, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xFF, 0xFB, 0x90, 0x00]).write(to: v24URL)
        let song24 = Song(videoId: "mp3_24", title: "Old", artist: "Art", thumbnailURL: nil, localURL: v24URL, sourceKind: .local)
        try await AudioTagEditor.writeTagsAndArtwork(
            AudioTagPayload(title: "Title", artist: "Artist", album: "Album", year: "2024/05/17"),
            artworkData: nil,
            to: v24URL,
            for: song24
        )
        let read24 = try await AudioTagEditor.readTags(from: v24URL)
        #expect(read24.year == "2024-05-17")
    }

    @Test("Batch album tag edit preserves embedded RECHORD_LYRICS on MP3")
    func batchAlbumEditPreservesWordTimedLyrics() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rechord_batch_lyr_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let mp3URL = dir.appendingPathComponent("track.mp3")
        try Data([0x49, 0x44, 0x33, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xFF, 0xFB, 0x90, 0x00]).write(to: mp3URL)
        let song = Song(videoId: "mp3_lyr", title: "Track", artist: "Art", thumbnailURL: nil, albumName: "OldAlb", localURL: mp3URL, sourceKind: .local)

        let enhanced = "[00:01.00]<00:01.00>Hello <00:01.50>world"
        try await AudioTagEditor.writeLyrics(plainOrSynced: "[00:01.00]Hello world", enhancedLrc: enhanced, to: mp3URL, for: song)
        #expect(await AudioTagEditor.readEmbeddedLyrics(from: mp3URL) == enhanced)

        let patch = BatchAlbumTagPatch(genre: .set("Electronic"), releaseDate: .set("2025-02-14"))
        let result = await AudioTagEditor.applyBatchAlbumTags(patch, to: [song])
        #expect(result.filesWrittenCount == 1)
        #expect(await AudioTagEditor.readEmbeddedLyrics(from: mp3URL) == enhanced)
    }

    @Test("Ogg/Opus supports multi-page artwork, embedded word-timed lyrics, and fails closed on truncated headers")
    func oggLyricsMultiPageArtworkAndTruncatedGuard() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rechord_ogg_ext_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let opusURL = dir.appendingPathComponent("track.opus")
        let opusData = makeSyntheticOggOpus(initialComments: [("TITLE", "Original"), ("ARTIST", "Artist")])
        try opusData.write(to: opusURL)
        let song = Song(videoId: "opus_lyr", title: "Original", artist: "Artist", thumbnailURL: nil, localURL: opusURL, sourceKind: .local)

        #expect(AudioTagEditor.canEmbedLyrics(for: song) == true)
        let enhanced = "[00:02.00]<00:02.00>Hi <00:02.50>Opus"
        try await AudioTagEditor.writeLyrics(plainOrSynced: "[00:02.00]Hi Opus", enhancedLrc: enhanced, to: opusURL, for: song)
        #expect(await AudioTagEditor.readEmbeddedLyrics(from: opusURL) == enhanced)

        // Multi-page comment header (> 65,025 bytes after base64) must round-trip cleanly with
        // valid RFC 3533 sequence numbers, page CRCs, and intact trailing EOS audio payload.
        let largeCover = Data([0xFF, 0xD8, 0xFF, 0xE0] + [UInt8](repeating: 0xAB, count: 60_000))
        let multiPage = try AudioTagEditor.rewriteOggTagsAndArtwork(opusData, tags: AudioTagPayload(title: "Large", artist: "Art"), artworkData: largeCover, artworkIsPng: false)
        #expect(AudioTagEditor.extractOggArtwork(multiPage) == largeCover)
        #expect(AudioTagEditor.readOggTags(multiPage)?.title == "Large")

        let bytes = Array(multiPage)
        var offset = 0
        var pageSequences: [UInt32] = []
        var lastHeaderType: UInt8 = 0
        var lastBody: [UInt8] = []
        while offset < bytes.count {
            #expect(offset + 27 <= bytes.count)
            #expect(Array(bytes[offset..<(offset + 4)]) == [0x4F, 0x67, 0x67, 0x53])
            lastHeaderType = bytes[offset + 5]
            let seq = UInt32(bytes[offset + 18])
                | (UInt32(bytes[offset + 19]) << 8)
                | (UInt32(bytes[offset + 20]) << 16)
                | (UInt32(bytes[offset + 21]) << 24)
            pageSequences.append(seq)
            let storedCrc = UInt32(bytes[offset + 22])
                | (UInt32(bytes[offset + 23]) << 8)
                | (UInt32(bytes[offset + 24]) << 16)
                | (UInt32(bytes[offset + 25]) << 24)
            let segCount = Int(bytes[offset + 26])
            let bodyStart = offset + 27 + segCount
            let bodyLen = bytes[(offset + 27)..<bodyStart].reduce(0) { $0 + Int($1) }
            let pageEnd = bodyStart + bodyLen
            #expect(pageEnd <= bytes.count)
            var pageForCrc = Array(bytes[offset..<pageEnd])
            pageForCrc[22] = 0; pageForCrc[23] = 0; pageForCrc[24] = 0; pageForCrc[25] = 0
            #expect(AudioTagEditor.oggCrc32(pageForCrc) == storedCrc)
            lastBody = Array(bytes[bodyStart..<pageEnd])
            offset = pageEnd
        }
        #expect(pageSequences.count >= 4)
        #expect(pageSequences == (0..<UInt32(pageSequences.count)).map { $0 })
        #expect((lastHeaderType & 0x04) != 0)
        #expect(lastBody == [0xFC, 0x01, 0x02, 0x03, 0x04, 0x05])

        // Truncated trailing setup header (unterminated 255-byte segment with no continuation page) must fail closed.
        var idHeader: [UInt8] = [0x01] + Array("vorbis".utf8) + [UInt8](repeating: 0, count: 23)
        idHeader[11] = 2
        var commentHeader: [UInt8] = [0x03] + Array("vorbis".utf8)
        var vLen = UInt32(0).littleEndian
        withUnsafeBytes(of: &vLen) { commentHeader.append(contentsOf: $0) }
        var cCount = UInt32(0).littleEndian
        withUnsafeBytes(of: &cCount) { commentHeader.append(contentsOf: $0) }
        commentHeader.append(0x01)
        let partialSetup = [UInt8](repeating: 0x55, count: 255)
        var page1: [UInt8] = [0x4F, 0x67, 0x67, 0x53, 0x00, 0x00]
        var g0 = UInt64(0).littleEndian
        withUnsafeBytes(of: &g0) { page1.append(contentsOf: $0) }
        var serial = UInt32(0x11223344).littleEndian
        withUnsafeBytes(of: &serial) { page1.append(contentsOf: $0) }
        var seq1 = UInt32(1).littleEndian
        withUnsafeBytes(of: &seq1) { page1.append(contentsOf: $0) }
        page1.append(contentsOf: [0, 0, 0, 0, 2, UInt8(commentHeader.count), 255])
        page1.append(contentsOf: commentHeader)
        page1.append(contentsOf: partialSetup)
        var crc1 = AudioTagEditor.oggCrc32(page1).littleEndian
        withUnsafeBytes(of: &crc1) { b in for i in 0..<4 { page1[22 + i] = b[i] } }

        var truncated = Data()
        truncated.append(makeOggPage(headerType: 0x02, granule: 0, serial: 0x11223344, sequence: 0, packets: [idHeader]))
        truncated.append(Data(page1))
        #expect(throws: AudioTagEditorError.self) {
            _ = try AudioTagEditor.rewriteOggTagsAndArtwork(truncated, tags: AudioTagPayload(title: "Bad"), artworkData: nil)
        }

        // Truncated comment packet followed by a non-continuation page (headerType == 0x00) must fail
        // closed on both read and write rather than splicing audio bytes into the comment packet.
        var truncCommentPage: [UInt8] = [0x4F, 0x67, 0x67, 0x53, 0x00, 0x00]
        var g1 = UInt64(0).littleEndian
        withUnsafeBytes(of: &g1) { truncCommentPage.append(contentsOf: $0) }
        var ser2 = UInt32(0x11223344).littleEndian
        withUnsafeBytes(of: &ser2) { truncCommentPage.append(contentsOf: $0) }
        var seqTrunc = UInt32(1).littleEndian
        withUnsafeBytes(of: &seqTrunc) { truncCommentPage.append(contentsOf: $0) }
        truncCommentPage.append(contentsOf: [0, 0, 0, 0, 1, 255])
        var partialOpusTags: [UInt8] = Array("OpusTags".utf8)
        partialOpusTags.append(contentsOf: [UInt8](repeating: 0x00, count: 255 - partialOpusTags.count))
        truncCommentPage.append(contentsOf: partialOpusTags)
        var crcTrunc = AudioTagEditor.oggCrc32(truncCommentPage).littleEndian
        withUnsafeBytes(of: &crcTrunc) { b in for i in 0..<4 { truncCommentPage[22 + i] = b[i] } }

        var opusHeadBytes: [UInt8] = Array("OpusHead".utf8)
        opusHeadBytes.append(contentsOf: [1, 2, 0, 0, 0x80, 0xBB, 0, 0, 0, 0, 0])
        var missingContinuation = Data()
        missingContinuation.append(makeOggPage(headerType: 0x02, granule: 0, serial: 0x11223344, sequence: 0, packets: [opusHeadBytes]))
        missingContinuation.append(Data(truncCommentPage))
        missingContinuation.append(makeOggPage(headerType: 0x00, granule: 960, serial: 0x11223344, sequence: 2, packets: [[0xFC, 0x01, 0x02]]))
        #expect(AudioTagEditor.readOggTags(missingContinuation) == nil)
        #expect(throws: AudioTagEditorError.self) {
            _ = try AudioTagEditor.rewriteOggTagsAndArtwork(missingContinuation, tags: AudioTagPayload(title: "Bad"), artworkData: nil)
        }
    }

    @Test("Ogg lyrics support UNSYNCED LYRICS space variant, prefer LYRICS over UNSYNCEDLYRICS, and reject whitespace-only writes")
    func oggLyricsAliasesPrecedenceAndEmptyGuard() throws {
        let spaceUnsynced = makeSyntheticOggOpus(initialComments: [
            ("TITLE", "Track"),
            ("UNSYNCED LYRICS", "Plain lyrics with space key"),
        ])
        #expect(AudioTagEditor.readOggTags(spaceUnsynced)?.lyrics == "Plain lyrics with space key")
        #expect(AudioTagEditor.readOggEmbeddedLyrics(spaceUnsynced) == "Plain lyrics with space key")

        let mixedOrder = makeSyntheticOggOpus(initialComments: [
            ("TITLE", "Track"),
            ("UNSYNCEDLYRICS", "Unsynced appears first"),
            ("LYRICS", "[00:01.00]Synced appears second"),
        ])
        #expect(AudioTagEditor.readOggEmbeddedLyrics(mixedOrder) == "[00:01.00]Synced appears second")

        let base = makeSyntheticOggOpus(initialComments: [("TITLE", "Track")])
        #expect(throws: AudioTagEditorError.self) {
            _ = try AudioTagEditor.rewriteOggLyrics(base, plainOrSynced: "   \n\t\0  ", enhancedLrc: nil)
        }
    }
}
