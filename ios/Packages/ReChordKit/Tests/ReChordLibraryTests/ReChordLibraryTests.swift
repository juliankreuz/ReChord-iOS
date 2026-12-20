import CoreGraphics
import Foundation
import Testing
@testable import ReChordLibrary

@Suite("ReChordLibrary Parsers")
struct ReChordLibraryTests {

    @Test("CUE sheet parser splits multi-track album image with 75 fps CD frames")
    func cueSheetParsing() {
        let cue = """
        REM DATE 1973
        PERFORMER "Pink Floyd"
        TITLE "The Dark Side of the Moon"
        FILE "DarkSide.flac" WAVE
          TRACK 01 AUDIO
            TITLE "Speak to Me"
            PERFORMER "Pink Floyd"
            INDEX 01 00:00:00
          TRACK 02 AUDIO
            TITLE "Breathe (In the Air)"
            INDEX 01 01:07:37
          TRACK 03 AUDIO
            TITLE "On the Run"
            INDEX 01 03:56:00
        """

        let parsed = CueSheetParser.parse(cue)
        #expect(parsed.albumTitle == "The Dark Side of the Moon")
        #expect(parsed.albumPerformer == "Pink Floyd")
        #expect(parsed.year == 1973)
        #expect(parsed.tracks.count == 3)

        #expect(parsed.tracks[0].title == "Speak to Me")
        #expect(parsed.tracks[0].startSeconds == 0.0)
        #expect(abs((parsed.tracks[0].endSeconds ?? 0) - (67.0 + 37.0 / 75.0)) < 1e-4)

        #expect(parsed.tracks[1].title == "Breathe (In the Air)")
        #expect(parsed.tracks[1].performer == "Pink Floyd") // inherits album performer
        #expect(abs(parsed.tracks[1].startSeconds - (67.0 + 37.0 / 75.0)) < 1e-4)
        #expect(abs((parsed.tracks[1].endSeconds ?? 0) - 236.0) < 1e-4)

        #expect(parsed.tracks[2].endSeconds == nil)
    }

    @Test("M3U8 parser extracts EXTINF duration, title, and locations")
    func m3u8Parsing() {
        let m3u = """
        #EXTM3U
        #EXTINF:245,Daft Punk - Giorgio by Moroder
        /Music/RAM/03 - Giorgio by Moroder.flac
        #EXTINF:-1,Live Radio
        https://stream.example.com/hi-res
        """

        let entries = PlaylistParser.parseM3U(m3u)
        #expect(entries.count == 2)
        #expect(entries[0].title == "Daft Punk - Giorgio by Moroder")
        #expect(entries[0].durationSeconds == 245)
        #expect(entries[0].location == "/Music/RAM/03 - Giorgio by Moroder.flac")
        #expect(entries[1].durationSeconds == nil)
    }

    @Test("PLS parser sorts numbered entries and extracts titles and lengths")
    func plsParsing() {
        let pls = """
        [playlist]
        File2=track2.flac
        Title2=Second Track
        Length2=180
        File1=track1.flac
        Title1=First Track
        Length1=210
        NumberOfEntries=2
        """

        let entries = PlaylistParser.parsePLS(pls)
        #expect(entries.count == 2)
        #expect(entries[0].location == "track1.flac")
        #expect(entries[0].title == "First Track")
        #expect(entries[0].durationSeconds == 210)
        #expect(entries[1].location == "track2.flac")
    }

    @Test("ArtworkCache upgrades tiny Googleusercontent thumbnails and leaves external URLs intact")
    func artworkURLNormalization() {
        let tinyYT = URL(string: "https://lh3.googleusercontent.com/abc123=w60-h60-l90-rj")!
        let medium = ArtworkCache.normalizedRemoteURL(tinyYT, targetPixels: 320)
        #expect(medium.absoluteString == "https://lh3.googleusercontent.com/abc123=w544-h544-l90-rj")

        let large = ArtworkCache.normalizedRemoteURL(tinyYT, targetPixels: 720)
        #expect(large.absoluteString == "https://lh3.googleusercontent.com/abc123=w720-h720-l90-rj")

        let shortSuffix = URL(string: "https://yt3.ggpht.com/xyz=s60-c-k-c0x00ffffff-no-rj")!
        let small = ArtworkCache.normalizedRemoteURL(shortSuffix, targetPixels: 128)
        #expect(small.absoluteString == "https://yt3.ggpht.com/xyz=w256-h256-l90-rj")

        let external = URL(string: "https://cdn.example.com/covers/album.jpg?size=60")!
        #expect(ArtworkCache.normalizedRemoteURL(external, targetPixels: 512) == external)
    }

    @Test("ArtworkCache extracts darkened artwork tint preserving chromatic bias without purple bias")
    func artworkTintExtraction() {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let ctx = CGContext(
            data: nil,
            width: 16,
            height: 16,
            bitsPerComponent: 8,
            bytesPerRow: 16 * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        )!
        // Fill with vivid crimson/red artwork
        ctx.setFillColor(red: 0.85, green: 0.15, blue: 0.18, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        let image = ctx.makeImage()!

        let sample = ArtworkCache.extractTintSample(from: image)
        #expect(sample.primaryRed > sample.primaryGreen)
        #expect(sample.primaryRed > sample.primaryBlue)
        // Luminance must stay dark-washed so white Now Playing chrome stays legible
        let primaryLum = 0.299 * sample.primaryRed + 0.587 * sample.primaryGreen + 0.114 * sample.primaryBlue
        #expect(primaryLum <= 0.30)

        // Neutral fallback must be charcoal-neutral, never purple
        #expect(abs(ArtworkTintSample.neutral.primaryRed - ArtworkTintSample.neutral.primaryBlue) < 0.05)
    }
}
