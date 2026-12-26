// ReChordLibraryTests — Unit tests for multi-format download metadata & cover-art embedding
// across MP4/M4A (with stco/co64 offset patching), Matroska/WebM (Tags + Attachments),
// FLAC/MP3 extended tags, and cover-image normalization.

import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import ReChordLibrary

@Suite("Multi-Format AudioTagEditor (MP4 / Matroska / FLAC / MP3)")
struct AudioTagEditorFormatTests {

    private func makeBox(_ type: String, body: Data) -> Data {
        var data = Data()
        let fourCC = type.data(using: .isoLatin1) ?? Data(type.utf8)
        let total = UInt32(4 + fourCC.count + body.count).bigEndian
        withUnsafeBytes(of: total) { data.append(contentsOf: $0) }
        data.append(fourCC)
        data.append(body)
        return data
    }

    private func makeSyntheticMP4(useCo64: Bool = false) -> (mp4: Data, mdatPayload: Data) {
        let ftyp = makeBox("ftyp", body: Data("M4A \0\0\0\0M4A isom".utf8))
        let mdatPayload = Data([0xDE, 0xAD, 0xBE, 0xEF, 0x11, 0x22, 0x33, 0x44])

        // Build moov -> trak -> mdia -> minf -> stbl -> stco (or co64) pointing to mdat payload.
        let chunkOffsetPlaceholder: Data
        if useCo64 {
            var body = Data([0, 0, 0, 0, 0, 0, 0, 1]) // version/flags + entryCount=1
            var offset = UInt64(0).bigEndian
            withUnsafeBytes(of: &offset) { body.append(contentsOf: $0) }
            chunkOffsetPlaceholder = makeBox("co64", body: body)
        } else {
            var body = Data([0, 0, 0, 0, 0, 0, 0, 1]) // version/flags + entryCount=1
            var offset = UInt32(0).bigEndian
            withUnsafeBytes(of: &offset) { body.append(contentsOf: $0) }
            chunkOffsetPlaceholder = makeBox("stco", body: body)
        }
        let stbl = makeBox("stbl", body: chunkOffsetPlaceholder)
        let minf = makeBox("minf", body: stbl)
        let mdia = makeBox("mdia", body: minf)
        let trak = makeBox("trak", body: mdia)
        var moov = makeBox("moov", body: trak)

        let mdatPayloadOffset = ftyp.count + moov.count + 8
        // Patch initial chunk offset inside moov so it points accurately to mdatPayload.
        if useCo64 {
            var val = UInt64(mdatPayloadOffset).bigEndian
            let valBytes = withUnsafeBytes(of: &val) { Data($0) }
            moov.replaceSubrange((moov.count - 8)..<moov.count, with: valBytes)
        } else {
            var val = UInt32(mdatPayloadOffset).bigEndian
            let valBytes = withUnsafeBytes(of: &val) { Data($0) }
            moov.replaceSubrange((moov.count - 4)..<moov.count, with: valBytes)
        }

        let mdat = makeBox("mdat", body: mdatPayload)
        var mp4 = Data()
        mp4.append(ftyp)
        mp4.append(moov)
        mp4.append(mdat)
        return (mp4, mdatPayload)
    }

    private func makeSyntheticWebM() -> (webm: Data, clusterPayload: Data) {
        // Minimal EBML header (0x1A45DFA3, size 4 -> 0x84, 4 zero bytes)
        let ebmlHeader = Data([0x1A, 0x45, 0xDF, 0xA3, 0x84, 0x42, 0x86, 0x81, 0x01])
        // Cluster (0x1F43B675, size 8 -> 0x88, 8 payload bytes)
        let clusterPayload = Data([0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08])
        var cluster = Data([0x1F, 0x43, 0xB6, 0x75, 0x88])
        cluster.append(clusterPayload)
        // Segment (0x18538067) with finite 1-byte VINT size
        var webm = Data()
        webm.append(ebmlHeader)
        webm.append(contentsOf: [0x18, 0x53, 0x80, 0x67, UInt8(0x80 | cluster.count)])
        webm.append(cluster)
        return (webm, clusterPayload)
    }

    private func makeTinyJPEG() -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(
            data: nil,
            width: 32,
            height: 32,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.setFillColor(CGColor(red: 0.2, green: 0.2, blue: 0.2, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        let img = ctx.makeImage()!
        let mutable = NSMutableData()
        let dest = CGImageDestinationCreateWithData(mutable, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, img, nil)
        CGImageDestinationFinalize(dest)
        return mutable as Data
    }

    @Test("canWrite supports flac, mp3, m4a, mp4, and webm")
    func canWriteAllSupportedFormats() {
        for ext in ["flac", "mp3", "m4a", "mp4", "webm"] {
            #expect(AudioTagEditor.canWrite(url: URL(fileURLWithPath: "/tmp/track.\(ext)")))
        }
        #expect(!AudioTagEditor.canWrite(url: URL(fileURLWithPath: "/tmp/track.wav")))
    }

    @Test("MP4/M4A rewrite embeds full tags + cover art and patches stco offsets by exact moov delta")
    func mp4TagsArtworkAndStcoPatch() throws {
        let (mp4, mdatPayload) = makeSyntheticMP4(useCo64: false)
        let cover = makeTinyJPEG()
        let tags = AudioTagPayload(
            title: "Midnight",
            artist: "M83",
            album: "Hurry Up",
            year: "2011",
            trackNumber: "3",
            albumArtist: "M83",
            genre: "Synthpop",
            discNumber: "1",
            lyrics: "Waiting in a car"
        )

        let rewritten = try AudioTagEditor.rewriteMP4TagsAndArtwork(
            mp4,
            tags: tags,
            artworkData: cover,
            artworkIsPng: false
        )

        #expect(rewritten.suffix(mdatPayload.count) == mdatPayload)
        #expect(AudioTagEditor.mp4ContainsArtwork(rewritten))
        let readBack = try #require(AudioTagEditor.readMP4Tags(rewritten))
        #expect(readBack.title == "Midnight")
        #expect(readBack.artist == "M83")
        #expect(readBack.album == "Hurry Up")
        #expect(readBack.albumArtist == "M83")
        #expect(readBack.year == "2011")
        #expect(readBack.trackNumber == "3")
        #expect(readBack.discNumber == "1")
        #expect(readBack.genre == "Synthpop")
        #expect(readBack.lyrics == "Waiting in a car")

        // Verify stco chunk offset now points directly to mdatPayload inside rewritten buffer
        let stcoMarker = Data("stco".utf8)
        let stcoRange = try #require(rewritten.range(of: stcoMarker))
        let offsetIndex = stcoRange.upperBound + 8
        let patchedOffset = rewritten[offsetIndex..<(offsetIndex + 4)].reduce(0) { ($0 << 8) | Int($1) }
        #expect(rewritten[patchedOffset..<(patchedOffset + mdatPayload.count)] == mdatPayload)
    }

    @Test("MP4/M4A rewrite patches 64-bit co64 chunk offsets accurately")
    func mp4Co64OffsetPatch() throws {
        let (mp4, mdatPayload) = makeSyntheticMP4(useCo64: true)
        let tags = AudioTagPayload(title: "Co64 Track", artist: "Artist", album: "Album")
        let rewritten = try AudioTagEditor.rewriteMP4TagsAndArtwork(mp4, tags: tags, artworkData: nil)

        let co64Range = try #require(rewritten.range(of: Data("co64".utf8)))
        let offsetIndex = co64Range.upperBound + 8
        let patchedOffset = rewritten[offsetIndex..<(offsetIndex + 8)].reduce(0) { ($0 << 8) | Int($1) }
        #expect(rewritten[patchedOffset..<(patchedOffset + mdatPayload.count)] == mdatPayload)
    }

    @Test("Matroska/WebM rewrite embeds Tags + Cover Attachment and reads back cleanly")
    func matroskaTagsAndCoverRoundTrip() throws {
        let (webm, clusterPayload) = makeSyntheticWebM()
        let cover = makeTinyJPEG()
        let tags = AudioTagPayload(
            title: "Opus Track",
            artist: "Boards of Canada",
            album: "Geogaddi",
            year: "2002",
            trackNumber: "5",
            albumArtist: "Boards of Canada",
            genre: "Electronic",
            lyrics: "Orange"
        )

        let rewritten = try AudioTagEditor.rewriteMatroskaTagsAndArtwork(
            webm,
            tags: tags,
            artworkData: cover,
            artworkIsPng: false
        )

        // Original Cluster audio bytes must still exist intact
        #expect(rewritten.range(of: clusterPayload) != nil)

        let readTags = try #require(AudioTagEditor.readMatroskaTags(rewritten))
        #expect(readTags.title == "Opus Track")
        #expect(readTags.artist == "Boards of Canada")
        #expect(readTags.album == "Geogaddi")
        #expect(readTags.albumArtist == "Boards of Canada")
        #expect(readTags.year == "2002")
        #expect(readTags.trackNumber == "5")
        #expect(readTags.genre == "Electronic")
        #expect(readTags.lyrics == "Orange")

        let extractedCover = try #require(AudioTagEditor.extractMatroskaArtwork(rewritten))
        #expect(extractedCover == cover)
    }

    @Test("FLAC and MP3 preserve extended tags (albumArtist, genre, discNumber, lyrics)")
    func flacAndMp3ExtendedTags() throws {
        var flac = Data("fLaC".utf8)
        flac.append(contentsOf: [0x80, 0x00, 0x00, 34])
        flac.append(Data(repeating: 0xAA, count: 34))
        flac.append(Data([0xFF, 0xF8, 0x69, 0x10]))

        let tags = AudioTagPayload(
            title: "Track One",
            artist: "Soloist",
            album: "Greatest",
            year: "2024",
            trackNumber: "4",
            albumArtist: "Various Artists",
            genre: "Jazz",
            discNumber: "2",
            lyrics: "Hello world"
        )
        let rewrittenFlac = try AudioTagEditor.rewriteFlacVorbisComments(flac, tags: tags)
        let readFlac = try AudioTagEditor.readFlacVorbisComments(rewrittenFlac)
        #expect(readFlac.title == "Track One")
        #expect(readFlac.artist == "Soloist")
        #expect(readFlac.album == "Greatest")
        #expect(readFlac.year == "2024")
        #expect(readFlac.trackNumber == "4")
        #expect(readFlac.albumArtist == "Various Artists")
        #expect(readFlac.genre == "Jazz")
        #expect(readFlac.discNumber == "2")
        #expect(AudioTagEditor.readFlacEmbeddedLyrics(rewrittenFlac) == "Hello world")

        let fakeMpeg = Data([0xFF, 0xFB, 0x90, 0x00, 0x11, 0x22])
        let rewrittenMp3 = AudioTagEditor.rewriteID3v23(fakeMpeg, tags: tags)
        let readMp3 = try #require(AudioTagEditor.readID3v2Tags(rewrittenMp3))
        #expect(readMp3.title == "Track One")
        #expect(readMp3.albumArtist == "Various Artists")
        #expect(readMp3.genre == "Jazz")
        #expect(readMp3.discNumber == "2")
        #expect(AudioTagEditor.readID3v2EmbeddedLyrics(rewrittenMp3) == "Hello world")
    }

    @Test("normalizeCoverImage produces bounded JPEG cover bytes")
    func coverImageNormalization() {
        let jpeg = makeTinyJPEG()
        let normalized = AudioTagEditor.normalizeCoverImage(jpeg, maxSide: 1000)
        #expect(normalized != nil)
        #expect(normalized?.isPng == false)
        #expect((normalized?.data.count ?? 0) > 100)
    }

    @Test("Matroska re-tag preserves Cluster relative offsets via Void padding and retains unmanaged tags")
    func matroskaVoidOffsetAndUnmanagedTagPreservation() throws {
        // Build EBML + Segment(8-byte VINT) containing: Tags(TITLE + custom ENCODER) followed by Cluster.
        let ebmlHeader = Data([0x1A, 0x45, 0xDF, 0xA3, 0x84, 0x42, 0x86, 0x81, 0x01])
        func wrapEBML(_ id: [UInt8], _ body: Data) -> Data {
            var d = Data(id)
            d.append(UInt8(0x80 | body.count))
            d.append(body)
            return d
        }
        let customSimple = wrapEBML([0x67, 0xC8], wrapEBML([0x45, 0xA3], Data("ENCODER".utf8)) + wrapEBML([0x44, 0x87], Data("Lavf60".utf8)))
        let titleSimple = wrapEBML([0x67, 0xC8], wrapEBML([0x45, 0xA3], Data("TITLE".utf8)) + wrapEBML([0x44, 0x87], Data("Old".utf8)))
        let initialTags = wrapEBML([0x12, 0x54, 0xC3, 0x67], wrapEBML([0x73, 0x73], customSimple + titleSimple))
        let clusterPayload = Data([0xCA, 0xFE, 0xBA, 0xBE, 0x10, 0x20, 0x30, 0x40])
        let cluster = wrapEBML([0x1F, 0x43, 0xB6, 0x75], clusterPayload)

        let segBody = initialTags + cluster
        var segSize8 = [UInt8](repeating: 0, count: 8)
        segSize8[0] = 0x01
        segSize8[7] = UInt8(segBody.count)
        let webm = ebmlHeader + Data([0x18, 0x53, 0x80, 0x67]) + Data(segSize8) + segBody

        let originalClusterOffset = try #require(webm.range(of: clusterPayload)).lowerBound

        let updated = try AudioTagEditor.rewriteMatroskaTagsAndArtwork(
            webm,
            tags: AudioTagPayload(title: "New Title", artist: "Artist"),
            artworkData: nil
        )
        let newClusterOffset = try #require(updated.range(of: clusterPayload)).lowerBound
        // Cluster byte offset must be 100% unchanged thanks to equal-length Void (0xEC) replacement!
        #expect(newClusterOffset == originalClusterOffset)

        let readBack = try #require(AudioTagEditor.readMatroskaTags(updated))
        #expect(readBack.title == "New Title")
        #expect(readBack.artist == "Artist")
        // Unmanaged custom SimpleTag ("ENCODER" / "Lavf60") must still be present in rewritten Tags!
        #expect(updated.range(of: Data("ENCODER".utf8)) != nil)
        #expect(updated.range(of: Data("Lavf60".utf8)) != nil)
    }

    @Test("Matroska unknown-size Cluster scanning still finds trailing Tags")
    func matroskaUnknownSizeClusterReading() throws {
        let ebmlHeader = Data([0x1A, 0x45, 0xDF, 0xA3, 0x84, 0x42, 0x86, 0x81, 0x01])
        // Unknown-size Cluster (0x1F43B675 + 0x01FFFFFFFFFFFFFF) followed by 6 audio bytes
        let unknownCluster = Data([0x1F, 0x43, 0xB6, 0x75, 0x01, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66])
        let webm = ebmlHeader + Data([0x18, 0x53, 0x80, 0x67, 0x01, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]) + unknownCluster

        let updated = try AudioTagEditor.rewriteMatroskaTagsAndArtwork(
            webm,
            tags: AudioTagPayload(title: "Live Stream Opus", artist: "Streamer"),
            artworkData: nil
        )
        let readBack = try #require(AudioTagEditor.readMatroskaTags(updated))
        #expect(readBack.title == "Live Stream Opus")
        #expect(readBack.artist == "Streamer")
    }

    @Test("MP4 rewrite fails closed on malformed existing udta box instead of dropping unmanaged atoms")
    func mp4FailsClosedOnMalformedUdta() throws {
        let ftyp = makeBox("ftyp", body: Data("M4A \0\0\0\0M4A isom".utf8))
        let corruptUdta = makeBox("udta", body: Data([0xFF, 0xFF, 0xFF, 0xFF, 0x6D, 0x65, 0x74, 0x61])) // invalid child size
        let moov = makeBox("moov", body: corruptUdta)
        let mdat = makeBox("mdat", body: Data([0x01, 0x02, 0x03, 0x04]))
        let mp4 = ftyp + moov + mdat

        #expect(throws: AudioTagEditorError.self) {
            _ = try AudioTagEditor.rewriteMP4TagsAndArtwork(
                mp4,
                tags: AudioTagPayload(title: "Should Fail"),
                artworkData: nil
            )
        }
    }

    @Test("Matroska unknown-size element with 0..4 trailing bytes does not crash OOB")
    func matroskaUnknownSizeShortTailNoCrash() throws {
        let ebmlHeader = Data([0x1A, 0x45, 0xDF, 0xA3, 0x84, 0x42, 0x86, 0x81, 0x01])
        let segHeader = Data([0x18, 0x53, 0x80, 0x67, 0x01, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF])
        for tail in [Data(), Data([0x12]), Data([0x12, 0x54]), Data([0x12, 0x54, 0xC3]), Data([0x12, 0x54, 0xC3, 0x67])] {
            let unknownCluster = Data([0x1F, 0x43, 0xB6, 0x75, 0x01, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]) + tail
            let webm = ebmlHeader + segHeader + unknownCluster
            #expect(AudioTagEditor.readMatroskaTags(webm) == nil)
            #expect(AudioTagEditor.extractMatroskaArtwork(webm) == nil)
        }
    }

    @Test("Matroska repeated edits at Segment EOF do not bloat with trailing Void padding and prioritize cover artwork")
    func matroskaRepeatedEditNoBloatAndCoverPriority() throws {
        let ebmlHeader = Data([0x1A, 0x45, 0xDF, 0xA3, 0x84, 0x42, 0x86, 0x81, 0x01])
        func wrapEBML(_ id: [UInt8], _ body: Data) -> Data {
            var d = Data(id)
            d.append(UInt8(0x80 | body.count))
            d.append(body)
            return d
        }
        let cluster = wrapEBML([0x1F, 0x43, 0xB6, 0x75], Data([0xE7, 0x81, 0x00, 0xA3, 0x82, 0x81, 0x00]))
        // Non-cover attachment with no FileMimeType (e.g. notes.txt)
        let notesFile = wrapEBML(
            [0x61, 0xA7],
            wrapEBML([0x46, 0x6E], Data("notes.txt".utf8)) + wrapEBML([0x46, 0x5C], Data("hello".utf8))
        )
        let initialAttachments = wrapEBML([0x19, 0x41, 0xA4, 0x69], notesFile)
        let segBody = cluster + initialAttachments
        let webm = ebmlHeader + Data([0x18, 0x53, 0x80, 0x67, 0x01, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]) + segBody

        let jpeg = makeTinyJPEG()
        let pass1 = try AudioTagEditor.rewriteMatroskaTagsAndArtwork(
            webm,
            tags: AudioTagPayload(title: "Pass 1", artist: "Artist"),
            artworkData: jpeg,
            artworkIsPng: false
        )
        let pass2 = try AudioTagEditor.rewriteMatroskaTagsAndArtwork(
            pass1,
            tags: AudioTagPayload(title: "Pass 2", artist: "Artist"),
            artworkData: jpeg,
            artworkIsPng: false
        )
        let pass3 = try AudioTagEditor.rewriteMatroskaTagsAndArtwork(
            pass2,
            tags: AudioTagPayload(title: "Pass 3", artist: "Artist"),
            artworkData: jpeg,
            artworkIsPng: false
        )
        // Trailing Tags/Attachments are stripped instead of Void-padded, so size stays constant across edits.
        #expect(pass2.count == pass1.count)
        #expect(pass3.count == pass1.count)
        // Cover extraction returns the JPEG cover, not the non-image notes.txt attachment.
        #expect(AudioTagEditor.extractMatroskaArtwork(pass3) == jpeg)
        #expect(AudioTagEditor.readMatroskaTags(pass3)?.title == "Pass 3")
    }

    @Test("FLAC and MP3 writeTagsAndArtwork succeed with non-empty lyrics and when preserving existing embedded lyrics")
    func flacAndMp3LyricsReadBackVerification() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord_lyrics_verify_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Minimal valid FLAC file on disk
        let flacURL = dir.appendingPathComponent("track.flac")
        var flac = Data("fLaC".utf8)
        flac.append(0x80)
        flac.append(contentsOf: [0x00, 0x00, 0x22])
        flac.append(Data(repeating: 0x00, count: 34))
        flac.append(contentsOf: [0xFF, 0xF8, 0x69, 0x02])
        try flac.write(to: flacURL)

        let withLyrics = AudioTagPayload(title: "Song", artist: "Artist", album: "Album", lyrics: "Line one\nLine two")
        try await AudioTagEditor.writeTagsAndArtwork(withLyrics, artworkData: nil, to: flacURL)
        let readFlac1 = try await AudioTagEditor.readTags(from: flacURL)
        #expect(readFlac1.lyrics == "Line one\nLine two")

        // Now edit tags with empty lyrics -> must preserve existing LYRICS and pass read-back verification!
        let editedNoLyrics = AudioTagPayload(title: "Song v2", artist: "Artist", album: "Album", lyrics: "")
        try await AudioTagEditor.writeTagsAndArtwork(editedNoLyrics, artworkData: makeTinyJPEG(), to: flacURL)
        let readFlac2 = try await AudioTagEditor.readTags(from: flacURL)
        #expect(readFlac2.title == "Song v2")
        #expect(readFlac2.lyrics == "Line one\nLine two")

        // 2. Minimal valid MP3 file on disk
        let mp3URL = dir.appendingPathComponent("track.mp3")
        try Data([0xFF, 0xFB, 0x90, 0x00, 0x11, 0x22, 0x33, 0x44]).write(to: mp3URL)

        try await AudioTagEditor.writeTagsAndArtwork(withLyrics, artworkData: nil, to: mp3URL)
        let readMp31 = try await AudioTagEditor.readTags(from: mp3URL)
        #expect(readMp31.lyrics == "Line one\nLine two")

        // Edit tags with empty lyrics -> must preserve existing USLT and pass read-back verification!
        try await AudioTagEditor.writeTagsAndArtwork(editedNoLyrics, artworkData: makeTinyJPEG(), to: mp3URL)
        let readMp32 = try await AudioTagEditor.readTags(from: mp3URL)
        #expect(readMp32.title == "Song v2")
        #expect(readMp32.lyrics == "Line one\nLine two")
    }

    @Test("MP4 preserves QuickTime udta zero terminator, trkn/disk totals, and fails closed on fMP4 mfra")
    func mp4QuickTimeUdtaTotalsAndFragmentedGuard() throws {
        let ftyp = makeBox("ftyp", body: Data("M4A \0\0\0\0M4A isom".utf8))
        let hdlr = makeBox("hdlr", body: Data(repeating: 0, count: 25))
        let ilst = makeBox("ilst", body: Data())
        let meta = makeBox("meta", body: Data([0, 0, 0, 0]) + hdlr + ilst)
        // QuickTime udta with trailing 4-byte 0x00000000 terminator
        let udta = makeBox("udta", body: meta + Data([0, 0, 0, 0]))
        let moov = makeBox("moov", body: udta)
        let mdat = makeBox("mdat", body: Data([0xAA, 0xBB, 0xCC, 0xDD]))
        let qtMP4 = ftyp + moov + mdat

        let payload = AudioTagPayload(
            title: "QuickTime Track",
            artist: "Apple",
            trackNumber: "3/12",
            discNumber: "1/2"
        )
        let updated = try AudioTagEditor.rewriteMP4TagsAndArtwork(qtMP4, tags: payload, artworkData: nil)
        let readBack = try #require(AudioTagEditor.readMP4Tags(updated))
        #expect(readBack.title == "QuickTime Track")
        #expect(readBack.trackNumber == "3/12")
        #expect(readBack.discNumber == "1/2")

        // Fragmented MP4 with trailing `mfra` must fail closed instead of silently invalidating absolute offsets.
        let mfra = makeBox("mfra", body: Data(repeating: 0, count: 16))
        let fmp4WithMfra = ftyp + moov + mdat + mfra
        #expect(throws: AudioTagEditorError.self) {
            _ = try AudioTagEditor.rewriteMP4TagsAndArtwork(fmp4WithMfra, tags: payload, artworkData: nil)
        }
    }

    @Test("Matroska alternating tag-only and artwork-only edits avoid unbounded Void bloat")
    func matroskaAlternatingEditsAvoidVoidBloat() throws {
        let (baseWebM, _) = makeSyntheticWebM()
        let jpeg1 = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10]) + Data(repeating: 0x22, count: 96)
        let jpeg2 = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10]) + Data(repeating: 0x33, count: 96)

        // Initial tag + artwork pair
        var working = try AudioTagEditor.rewriteMatroskaTagsAndArtwork(
            baseWebM,
            tags: AudioTagPayload(title: "Track 1", artist: "Artist"),
            artworkData: jpeg1
        )
        let baselineSize = working.count

        // Alternate tag-only and artwork-only edits 4 times; size must stay constant (zero Void accumulation).
        for round in 1...4 {
            working = try AudioTagEditor.rewriteMatroskaTagsAndArtwork(
                working,
                tags: AudioTagPayload(title: "Track \(round)", artist: "Artist"),
                artworkData: nil
            )
            let art = (round % 2 == 0) ? jpeg1 : jpeg2
            working = try AudioTagEditor.rewriteMatroskaTagsAndArtwork(
                working,
                tags: nil,
                artworkData: art
            )
        }

        #expect(working.count == baselineSize)
        #expect(AudioTagEditor.readMatroskaTags(working)?.title == "Track 4")
        #expect(AudioTagEditor.extractMatroskaArtwork(working) == jpeg1)
    }

    @Test("MP4 supports QuickTime headerless meta boxes and preserves siblings across multiple udta boxes")
    func mp4QuickTimeHeaderlessMetaAndMultiUdta() throws {
        let ftyp = makeBox("ftyp", body: Data("M4A \0\0\0\0M4A isom".utf8))
        let customSibling = makeBox("name", body: Data("KeepMe".utf8))
        let firstUdta = makeBox("udta", body: customSibling)

        let hdlr = makeBox("hdlr", body: Data(repeating: 0, count: 25))
        let namData = makeBox("data", body: Data([0, 0, 0, 1, 0, 0, 0, 0]) + Data("QT Title".utf8))
        let namAtom = makeBox("\u{00A9}nam", body: namData)
        let ilst = makeBox("ilst", body: namAtom)
        // Legacy QuickTime meta omits the 4-byte FullBox version/flags prefix.
        let qtMeta = makeBox("meta", body: hdlr + ilst)
        let secondUdta = makeBox("udta", body: qtMeta)

        let moov = makeBox("moov", body: firstUdta + secondUdta)
        let mdat = makeBox("mdat", body: Data([0xAA, 0xBB, 0xCC, 0xDD]))
        let qtMP4 = ftyp + moov + mdat

        let initialRead = try #require(AudioTagEditor.readMP4Tags(qtMP4))
        #expect(initialRead.title == "QT Title")

        let updated = try AudioTagEditor.rewriteMP4TagsAndArtwork(
            qtMP4,
            tags: AudioTagPayload(title: "Updated QT", artist: "Artist"),
            artworkData: nil
        )
        let readBack = try #require(AudioTagEditor.readMP4Tags(updated))
        #expect(readBack.title == "Updated QT")
        #expect(readBack.artist == "Artist")
        #expect(updated.range(of: Data("KeepMe".utf8)) != nil)
    }

    @Test("FLAC and MP3 writeTags with non-empty lyrics clear stale RECHORD_LYRICS tags")
    func writeTagsClearsStaleWordTimedLyrics() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord_stale_lyr_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // FLAC
        let flacURL = dir.appendingPathComponent("track.flac")
        var flac = Data("fLaC".utf8)
        flac.append(0x80)
        flac.append(contentsOf: [0x00, 0x00, 0x22])
        flac.append(Data(repeating: 0x00, count: 34))
        flac.append(contentsOf: [0xFF, 0xF8, 0x69, 0x02])
        try flac.write(to: flacURL)

        try await AudioTagEditor.writeLyrics(
            plainOrSynced: "[00:01.00]Old plain",
            enhancedLrc: "[00:01.00]<00:01.00>Old word-timed",
            to: flacURL
        )
        #expect(await AudioTagEditor.readEmbeddedLyrics(from: flacURL) == "[00:01.00]<00:01.00>Old word-timed")

        try await AudioTagEditor.writeTags(
            AudioTagPayload(title: "Edited", artist: "Artist", lyrics: "Brand new lyrics"),
            to: flacURL
        )
        #expect(await AudioTagEditor.readEmbeddedLyrics(from: flacURL) == "Brand new lyrics")

        // MP3
        let mp3URL = dir.appendingPathComponent("track.mp3")
        try Data([0xFF, 0xFB, 0x90, 0x00, 0x11, 0x22, 0x33, 0x44]).write(to: mp3URL)

        try await AudioTagEditor.writeLyrics(
            plainOrSynced: "[00:01.00]Old plain",
            enhancedLrc: "[00:01.00]<00:01.00>Old word-timed",
            to: mp3URL
        )
        #expect(await AudioTagEditor.readEmbeddedLyrics(from: mp3URL) == "[00:01.00]<00:01.00>Old word-timed")

        try await AudioTagEditor.writeTags(
            AudioTagPayload(title: "Edited", artist: "Artist", lyrics: "Brand new lyrics"),
            to: mp3URL
        )
        #expect(await AudioTagEditor.readEmbeddedLyrics(from: mp3URL) == "Brand new lyrics")
    }

    @Test("MP4 and WebM writeLyrics preserve existing tags and cover artwork in a single atomic pass")
    func mp4AndWebMLyricsPreserveExistingTagsAndArtwork() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord_mp4_webm_lyr_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let jpeg = makeTinyJPEG()
        let initialTags = AudioTagPayload(title: "Keep Title", artist: "Keep Artist", album: "Keep Album", trackNumber: "2/9")

        // MP4
        let mp4URL = dir.appendingPathComponent("track.m4a")
        try makeSyntheticMP4().mp4.write(to: mp4URL)
        try await AudioTagEditor.writeTagsAndArtwork(initialTags, artworkData: jpeg, to: mp4URL)
        try await AudioTagEditor.writeLyrics(plainOrSynced: "[00:05.00]MP4 synced line", to: mp4URL)

        let mp4Tags = try await AudioTagEditor.readTags(from: mp4URL)
        #expect(mp4Tags.title == "Keep Title")
        #expect(mp4Tags.artist == "Keep Artist")
        #expect(mp4Tags.trackNumber == "2/9")
        #expect(mp4Tags.lyrics == "[00:05.00]MP4 synced line")
        #expect(AudioTagEditor.mp4ContainsArtwork(try Data(contentsOf: mp4URL)))

        // WebM
        let webmURL = dir.appendingPathComponent("track.webm")
        try makeSyntheticWebM().webm.write(to: webmURL)
        try await AudioTagEditor.writeTagsAndArtwork(initialTags, artworkData: jpeg, to: webmURL)
        try await AudioTagEditor.writeLyrics(plainOrSynced: "[00:05.00]WebM synced line", to: webmURL)

        let webmTags = try await AudioTagEditor.readTags(from: webmURL)
        #expect(webmTags.title == "Keep Title")
        #expect(webmTags.artist == "Keep Artist")
        #expect(webmTags.lyrics == "[00:05.00]WebM synced line")
        #expect(AudioTagEditor.extractMatroskaArtwork(from: webmURL) == jpeg)
    }

    @Test("writeTagsAndArtwork rejects non-image artwork bytes and auto-detects PNG magic headers")
    func writeTagsAndArtworkValidatesImageSignature() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord_art_sig_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let webmURL = dir.appendingPathComponent("track.webm")
        try makeSyntheticWebM().webm.write(to: webmURL)

        await #expect(throws: AudioTagEditorError.self) {
            try await AudioTagEditor.writeTagsAndArtwork(
                nil,
                artworkData: Data("<html>Not an image</html>".utf8),
                to: webmURL
            )
        }

        // PNG bytes passed with artworkIsPng: false should still be tagged as image/png / cover.png.
        let fakePng = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00])
        try await AudioTagEditor.writeTagsAndArtwork(nil, artworkData: fakePng, artworkIsPng: false, to: webmURL)
        let saved = try Data(contentsOf: webmURL)
        #expect(saved.range(of: Data("image/png".utf8)) != nil)
        #expect(saved.range(of: Data("cover.png".utf8)) != nil)
    }

    @Test("MP4 preserves QuickTime mdta/keys meta verbatim, emits hdlr first, and fails closed on pre-moov sidx")
    func mp4MdtaPreservationHdlrOrderAndPreMoovSidx() throws {
        let ftyp = makeBox("ftyp", body: Data("M4A \0\0\0\0M4A isom".utf8))
        // QuickTime mdta meta box with `keys` and indexed `ilst`
        let mdtaHdlr = makeBox("hdlr", body: Data([0, 0, 0, 0, 0, 0, 0, 0]) + Data("mdta".utf8) + Data(repeating: 0, count: 13))
        let mdtaKeys = makeBox("keys", body: Data([0, 0, 0, 0, 0, 0, 0, 1]) + makeBox("mdta", body: Data("com.apple.quicktime.custom".utf8)))
        let mdtaMeta = makeBox("meta", body: Data([0, 0, 0, 0]) + mdtaHdlr + mdtaKeys)

        // iTunes mdir meta box where a `free` sibling precedes `hdlr` (to verify hdlr-first normalization)
        let freeSibling = makeBox("free", body: Data(repeating: 0x55, count: 8))
        let mdirHdlr = makeBox("hdlr", body: Data([0, 0, 0, 0, 0, 0, 0, 0]) + Data("mdirappl".utf8) + Data(repeating: 0, count: 9))
        let namData = makeBox("data", body: Data([0, 0, 0, 1, 0, 0, 0, 0]) + Data("Original".utf8))
        let mdirIlst = makeBox("ilst", body: makeBox("\u{00A9}nam", body: namData))
        let mdirMeta = makeBox("meta", body: Data([0, 0, 0, 0]) + freeSibling + mdirHdlr + mdirIlst)

        let udta = makeBox("udta", body: mdtaMeta + mdirMeta)
        let moov = makeBox("moov", body: udta)
        let mdat = makeBox("mdat", body: Data([0x11, 0x22, 0x33, 0x44]))
        let mp4 = ftyp + moov + mdat

        // Reading must skip mdta and read from mdir
        #expect(AudioTagEditor.readMP4Tags(mp4)?.title == "Original")

        // Writing must preserve mdta/keys verbatim AND emit `hdlr` immediately after meta version/flags
        let rewritten = try AudioTagEditor.rewriteMP4TagsAndArtwork(
            mp4,
            tags: AudioTagPayload(title: "Updated Title", artist: "Artist"),
            artworkData: nil
        )
        #expect(AudioTagEditor.readMP4Tags(rewritten)?.title == "Updated Title")
        #expect(rewritten.range(of: Data("com.apple.quicktime.custom".utf8)) != nil)
        #expect(rewritten.range(of: mdtaMeta) != nil)

        // Verify the rewritten mdir `meta` box has `hdlr` as its very first child box (offset +12 from `meta` start)
        let mdirRange = try #require(rewritten.range(of: Data("mdirappl".utf8)))
        let hdlrTypeRange = try #require(rewritten[..<mdirRange.lowerBound].range(of: Data("hdlr".utf8), options: .backwards))
        let metaTypeRange = try #require(rewritten[..<hdlrTypeRange.lowerBound].range(of: Data("meta".utf8), options: .backwards))
        // `meta` (4) + version/flags (4) + hdlr size (4) == 12 bytes between "meta" and "hdlr" FourCCs
        #expect(hdlrTypeRange.lowerBound - metaTypeRange.lowerBound == 12)

        // Pre-moov `sidx` followed by `moof` must fail closed; standard post-moov `sidx` passes cleanly.
        let sidx = makeBox("sidx", body: Data(repeating: 0, count: 24))
        let tfhdRelative = makeBox("tfhd", body: Data([0, 0x02, 0x00, 0x00, 0, 0, 0, 1]))
        let moof = makeBox("moof", body: makeBox("traf", body: tfhdRelative))

        let preMoovSidxFmp4 = ftyp + sidx + moov + moof + mdat
        #expect(throws: AudioTagEditorError.self) {
            _ = try AudioTagEditor.rewriteMP4TagsAndArtwork(
                preMoovSidxFmp4,
                tags: AudioTagPayload(title: "Should Reject"),
                artworkData: nil
            )
        }

        let postMoovSidxFmp4 = ftyp + moov + sidx + moof + mdat
        let dashRewritten = try AudioTagEditor.rewriteMP4TagsAndArtwork(
            postMoovSidxFmp4,
            tags: AudioTagPayload(title: "DASH Valid"),
            artworkData: nil
        )
        #expect(AudioTagEditor.readMP4Tags(dashRewritten)?.title == "DASH Valid")
    }

    @Test("Matroska patches SeekHead Tags/Attachments Seek entries to Void and preserves non-track Target containers")
    func matroskaSeekHeadPatchingAndTargetContainerPreservation() throws {
        let ebmlHeader = Data([0x1A, 0x45, 0xDF, 0xA3, 0x84, 0x42, 0x86, 0x81, 0x01])
        func wrapEBML(_ id: [UInt8], _ body: Data) -> Data {
            var d = Data(id)
            if body.count < 126 {
                d.append(UInt8(0x80 | body.count))
            } else {
                d.append(UInt8(0x40 | ((body.count >> 8) & 0x3F)))
                d.append(UInt8(body.count & 0xFF))
            }
            d.append(body)
            return d
        }

        // Build SeekHead with 3 entries: Info (0x1549A966), Tags (0x1254C367), Attachments (0x1941A469)
        let seekInfo = wrapEBML([0x4D, 0xBB], wrapEBML([0x53, 0xAB], Data([0x15, 0x49, 0xA9, 0x66])) + wrapEBML([0x53, 0xAC], Data([0x20])))
        let seekTags = wrapEBML([0x4D, 0xBB], wrapEBML([0x53, 0xAB], Data([0x12, 0x54, 0xC3, 0x67])) + wrapEBML([0x53, 0xAC], Data([0x40])))
        let seekAtt = wrapEBML([0x4D, 0xBB], wrapEBML([0x53, 0xAB], Data([0x19, 0x41, 0xA4, 0x69])) + wrapEBML([0x53, 0xAC], Data([0x80])))
        let seekHead = wrapEBML([0x11, 0x4D, 0x9B, 0x74], seekInfo + seekTags + seekAtt)

        // Non-track <Tag> #1: FFmpeg stream-level technical tag with TagTrackUID (0x63C5)
        let techTargets = wrapEBML([0x63, 0xC0], wrapEBML([0x63, 0xC5], Data([0x01])))
        let techSimple = wrapEBML([0x67, 0xC8], wrapEBML([0x45, 0xA3], Data("DURATION".utf8)) + wrapEBML([0x44, 0x87], Data("00:03:45.000".utf8)))
        let techTag = wrapEBML([0x73, 0x73], techTargets + techSimple)

        // Non-track <Tag> #2: Album-level <Tag> (TargetTypeValue=50) whose TITLE must NOT overwrite track TITLE
        let albumTargets = wrapEBML([0x63, 0xC0], wrapEBML([0x68, 0xCA], Data([50])))
        let albumTitleSimple = wrapEBML([0x67, 0xC8], wrapEBML([0x45, 0xA3], Data("TITLE".utf8)) + wrapEBML([0x44, 0x87], Data("Parent Album Title".utf8)))
        let albumTag = wrapEBML([0x73, 0x73], albumTargets + albumTitleSimple)

        // Track-level <Tag> (TargetTypeValue=30)
        let trackTargets = wrapEBML([0x63, 0xC0], wrapEBML([0x68, 0xCA], Data([30])))
        let trackTitleSimple = wrapEBML([0x67, 0xC8], wrapEBML([0x45, 0xA3], Data("TITLE".utf8)) + wrapEBML([0x44, 0x87], Data("Initial Song".utf8)))
        let trackTag = wrapEBML([0x73, 0x73], trackTargets + trackTitleSimple)

        let initialTags = wrapEBML([0x12, 0x54, 0xC3, 0x67], techTag + albumTag + trackTag)
        let clusterPayload = Data([0xDE, 0xAD, 0xC0, 0xDE, 0x01, 0x02, 0x03, 0x04])
        let cluster = wrapEBML([0x1F, 0x43, 0xB6, 0x75], clusterPayload)

        let segBody = seekHead + initialTags + cluster
        var segSize8 = [UInt8](repeating: 0, count: 8)
        segSize8[0] = 0x01
        segSize8[6] = UInt8((segBody.count >> 8) & 0xFF)
        segSize8[7] = UInt8(segBody.count & 0xFF)
        let webm = ebmlHeader + Data([0x18, 0x53, 0x80, 0x67]) + Data(segSize8) + segBody

        // Initial read must pick Track TITLE ("Initial Song"), NOT Album TITLE ("Parent Album Title")!
        #expect(AudioTagEditor.readMatroskaTags(webm)?.title == "Initial Song")
        let originalClusterOffset = try #require(webm.range(of: clusterPayload)).lowerBound

        let updated = try AudioTagEditor.rewriteMatroskaTagsAndArtwork(
            webm,
            tags: AudioTagPayload(title: "Renamed Song", artist: "Artist"),
            artworkData: makeTinyJPEG(),
            artworkIsPng: false
        )

        // 1. Cluster byte offset must stay 100% unchanged!
        let newClusterOffset = try #require(updated.range(of: clusterPayload)).lowerBound
        #expect(newClusterOffset == originalClusterOffset)

        // 2. Inside SeekHead (bytes before Cluster), Info SeekID survives while Tags & Attachments SeekIDs are Voided!
        let seekHeadRegion = updated[..<newClusterOffset]
        #expect(seekHeadRegion.range(of: Data([0x53, 0xAB, 0x84, 0x15, 0x49, 0xA9, 0x66])) != nil)
        #expect(seekHeadRegion.range(of: Data([0x53, 0xAB, 0x84, 0x12, 0x54, 0xC3, 0x67])) == nil)
        #expect(seekHeadRegion.range(of: Data([0x53, 0xAB, 0x84, 0x19, 0x41, 0xA4, 0x69])) == nil)

        // 3. Track TITLE reads back as "Renamed Song", while techTag (TagTrackUID) and albumTag (TargetTypeValue=50) survive verbatim!
        #expect(AudioTagEditor.readMatroskaTags(updated)?.title == "Renamed Song")
        #expect(updated.range(of: techTag) != nil)
        #expect(updated.range(of: albumTag) != nil)
    }

    @Test("Matroska trailing repack voids SeekHead entries for shifted untouched Tags or Attachments")
    func matroskaTrailingRepackInvalidatesShiftedSeekHeadEntries() throws {
        let ebmlHeader = Data([0x1A, 0x45, 0xDF, 0xA3, 0x84, 0x42, 0x86, 0x81, 0x01])
        func wrapEBML(_ id: [UInt8], _ body: Data) -> Data {
            var d = Data(id)
            if body.count < 126 {
                d.append(UInt8(0x80 | body.count))
            } else {
                d.append(UInt8(0x40 | ((body.count >> 8) & 0x3F)))
                d.append(UInt8(body.count & 0xFF))
            }
            d.append(body)
            return d
        }

        let seekCluster = wrapEBML([0x4D, 0xBB], wrapEBML([0x53, 0xAB], Data([0x1F, 0x43, 0xB6, 0x75])) + wrapEBML([0x53, 0xAC], Data([0x20])))
        let seekTags = wrapEBML([0x4D, 0xBB], wrapEBML([0x53, 0xAB], Data([0x12, 0x54, 0xC3, 0x67])) + wrapEBML([0x53, 0xAC], Data([0x40])))
        let seekAtt = wrapEBML([0x4D, 0xBB], wrapEBML([0x53, 0xAB], Data([0x19, 0x41, 0xA4, 0x69])) + wrapEBML([0x53, 0xAC], Data([0x80])))
        let seekHead = wrapEBML([0x11, 0x4D, 0x9B, 0x74], seekCluster + seekTags + seekAtt)

        let clusterPayload = Data([0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88])
        let cluster = wrapEBML([0x1F, 0x43, 0xB6, 0x75], clusterPayload)
        let trailingTags = wrapEBML(
            [0x12, 0x54, 0xC3, 0x67],
            wrapEBML([0x73, 0x73], wrapEBML([0x67, 0xC8], wrapEBML([0x45, 0xA3], Data("TITLE".utf8)) + wrapEBML([0x44, 0x87], Data("Old".utf8))))
        )
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0xAA, 0xBB])
        let trailingAtt = wrapEBML(
            [0x19, 0x41, 0xA4, 0x69],
            wrapEBML([0x61, 0xA7], wrapEBML([0x46, 0x60], Data("image/jpeg".utf8)) + wrapEBML([0x46, 0x5C], jpeg))
        )

        func makeSegment(_ body: Data) -> Data {
            var segSize8 = [UInt8](repeating: 0, count: 8)
            segSize8[0] = 0x01
            segSize8[6] = UInt8((body.count >> 8) & 0xFF)
            segSize8[7] = UInt8(body.count & 0xFF)
            return ebmlHeader + Data([0x18, 0x53, 0x80, 0x67]) + Data(segSize8) + body
        }

        // Case 1: [SeekHead, Cluster, Tags, Attachments] + tag-only edit shifts Attachments backward -> both Seek(Tags) & Seek(Attachments) voided!
        let webmTagBeforeAtt = makeSegment(seekHead + cluster + trailingTags + trailingAtt)
        let tagOnlyResult = try AudioTagEditor.rewriteMatroskaTagsAndArtwork(
            webmTagBeforeAtt,
            tags: AudioTagPayload(title: "New", artist: "Artist"),
            artworkData: nil
        )
        let clusterOff1 = try #require(tagOnlyResult.range(of: clusterPayload)).lowerBound
        let head1 = tagOnlyResult[..<clusterOff1]
        #expect(head1.range(of: Data([0x53, 0xAB, 0x84, 0x1F, 0x43, 0xB6, 0x75])) != nil)
        #expect(head1.range(of: Data([0x53, 0xAB, 0x84, 0x12, 0x54, 0xC3, 0x67])) == nil)
        #expect(head1.range(of: Data([0x53, 0xAB, 0x84, 0x19, 0x41, 0xA4, 0x69])) == nil)
        #expect(AudioTagEditor.extractMatroskaArtwork(tagOnlyResult) == jpeg)

        // Case 2: [SeekHead, Cluster, Attachments, Tags] + artwork-only edit shifts Tags backward -> both Seek(Attachments) & Seek(Tags) voided!
        let webmAttBeforeTag = makeSegment(seekHead + cluster + trailingAtt + trailingTags)
        let newJpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0xCC, 0xDD])
        let artOnlyResult = try AudioTagEditor.rewriteMatroskaTagsAndArtwork(
            webmAttBeforeTag,
            tags: nil,
            artworkData: newJpeg,
            artworkIsPng: false
        )
        let clusterOff2 = try #require(artOnlyResult.range(of: clusterPayload)).lowerBound
        let head2 = artOnlyResult[..<clusterOff2]
        #expect(head2.range(of: Data([0x53, 0xAB, 0x84, 0x1F, 0x43, 0xB6, 0x75])) != nil)
        #expect(head2.range(of: Data([0x53, 0xAB, 0x84, 0x12, 0x54, 0xC3, 0x67])) == nil)
        #expect(head2.range(of: Data([0x53, 0xAB, 0x84, 0x19, 0x41, 0xA4, 0x69])) == nil)
        #expect(AudioTagEditor.readMatroskaTags(artOnlyResult)?.title == "Old")
        #expect(AudioTagEditor.extractMatroskaArtwork(artOnlyResult) == newJpeg)
    }
}
