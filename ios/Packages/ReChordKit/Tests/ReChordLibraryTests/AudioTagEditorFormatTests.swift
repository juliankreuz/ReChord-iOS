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
        let total = UInt32(8 + body.count).bigEndian
        withUnsafeBytes(of: total) { data.append(contentsOf: $0) }
        data.append(contentsOf: type.utf8)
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
}
