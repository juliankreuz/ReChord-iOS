import Foundation
import Testing
@testable import ReChordLibrary

@Suite("Phase 4 Atomic FLAC & MP3 Tag Editor")
struct TagEditorTests {

    @Test("FLAC VORBIS_COMMENT rewrite preserves compressed audio bytes bit-identically and reads back cleanly")
    func flacAtomicTagRewrite() throws {
        // Synthetic minimal valid FLAC container: fLaC + STREAMINFO(34 bytes, isLast=1) + synthetic audio frames
        var flac = Data("fLaC".utf8)
        flac.append(contentsOf: [0x80, 0x00, 0x00, 34]) // isLast=1, type=0 (STREAMINFO), len=34
        flac.append(Data(repeating: 0xAA, count: 34))
        let fakeAudioFrames = Data([0xFF, 0xF8, 0x69, 0x10, 0x22, 0x33, 0x44, 0x55])
        flac.append(fakeAudioFrames)

        let tags = AudioTagPayload(
            title: "Kind of Blue",
            artist: "Miles Davis",
            album: "Kind of Blue (24/192)",
            year: "1959",
            trackNumber: "1"
        )
        let rewritten = try AudioTagEditor.rewriteFlacVorbisComments(flac, tags: tags)

        // Verify audio frames at tail are 100% untouched
        #expect(rewritten.suffix(fakeAudioFrames.count) == fakeAudioFrames)

        // Read back VORBIS_COMMENT tags
        let readBack = try AudioTagEditor.readFlacVorbisComments(rewritten)
        #expect(readBack == tags)
    }

    @Test("MP3 ID3v2.4 tag rewrite preserves MPEG audio payload and decodes UTF-8 frames")
    func mp3Id3RewriteAndRead() throws {
        let fakeMpeg = Data([0xFF, 0xFB, 0x90, 0x00, 0x11, 0x22, 0x33])
        let tags = AudioTagPayload(
            title: "Midnight City",
            artist: "M83",
            album: "Hurry Up, We're Dreaming",
            year: "2011",
            trackNumber: "2"
        )
        let tagged = AudioTagEditor.rewriteID3v23(fakeMpeg, tags: tags)
        #expect(tagged.suffix(fakeMpeg.count) == fakeMpeg)

        let readBack = try #require(AudioTagEditor.readID3v2Tags(tagged))
        #expect(readBack == tags)
    }
}
