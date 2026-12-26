// ReChordLibraryTests — Phase 3 tests for FLAC & MP3 (ID3v2.3/v2.4) embedded lyrics
// read/write, frame flags, tag/artwork preservation, CUE-slice refusal, and LocalLyricsSaver sidecar flows.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Testing
@testable import ReChordCore
@testable import ReChordLibrary

@Suite("Phase 3 — Local Lyrics Saver & Embedded Tag Lyrics")
struct UpstreamV1325Phase3LibraryTests {

    private func makeMinimalFlac(audioBytes: Data = Data([0xFF, 0xF8, 0x69, 0x10, 0x22, 0x33, 0x44, 0x55])) -> Data {
        var flac = Data("fLaC".utf8)
        flac.append(contentsOf: [0x80, 0x00, 0x00, 34]) // isLast=1, STREAMINFO len=34
        flac.append(Data(repeating: 0xAA, count: 34))
        flac.append(audioBytes)
        return flac
    }

    private func encodeSynchsafe(_ value: Int) -> [UInt8] {
        [
            UInt8((value >> 21) & 0x7F),
            UInt8((value >> 14) & 0x7F),
            UInt8((value >> 7) & 0x7F),
            UInt8(value & 0x7F),
        ]
    }

    private func makeID3v23Header(title: String, artist: String) -> Data {
        func utf16Frame(_ id: String, _ text: String) -> Data {
            var payload = Data([0x01, 0xFF, 0xFE])
            if let encoded = text.data(using: .utf16LittleEndian) {
                payload.append(encoded)
            }
            var frame = Data(id.utf8)
            let sz = payload.count
            frame.append(contentsOf: [
                UInt8((sz >> 24) & 0xFF),
                UInt8((sz >> 16) & 0xFF),
                UInt8((sz >> 8) & 0xFF),
                UInt8(sz & 0xFF),
            ])
            frame.append(contentsOf: [0x00, 0x00])
            frame.append(payload)
            return frame
        }
        var frames = Data()
        frames.append(utf16Frame("TIT2", title))
        frames.append(utf16Frame("TPE1", artist))
        var header = Data("ID3".utf8)
        header.append(contentsOf: [0x03, 0x00, 0x00]) // ID3v2.3
        header.append(contentsOf: encodeSynchsafe(frames.count))
        header.append(frames)
        return header
    }

    @Test("FLAC embedded lyrics round-trip preserves tags, artwork, and audio bytes and clears stale word lyrics")
    func flacEmbeddedLyricsRoundTrip() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rechord-p3-flac-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let audioTail = Data([0xFF, 0xF8, 0x69, 0x10, 0xDE, 0xAD, 0xBE, 0xEF])
        let baseTags = AudioTagPayload(title: "Nights", artist: "Frank Ocean", album: "Blonde", year: "2016", trackNumber: "9")
        let tagged = try AudioTagEditor.rewriteFlacVorbisComments(makeMinimalFlac(audioBytes: audioTail), tags: baseTags)
        let fakeJpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 0xFF, 0xD9])
        let withArt = try AudioTagEditor.rewriteFlacArtwork(tagged, jpegData: fakeJpeg)

        let fileURL = dir.appendingPathComponent("09 Nights.flac")
        try withArt.write(to: fileURL)

        let synced = "[00:01.00]Round your city\n[00:05.00]Round the clock"
        let enhanced = "[00:01.00]<00:01.00>Round <00:01.40>your <00:01.80>city<00:02.40>"

        try await AudioTagEditor.writeLyrics(plainOrSynced: "\0" + synced + "\0", enhancedLrc: enhanced, to: fileURL)

        // Word-timed RECHORD_LYRICS is preferred on read-back
        let readWord = await AudioTagEditor.readEmbeddedLyrics(from: fileURL)
        #expect(readWord == enhanced)

        // Existing metadata tags, picture block, and audio bytes must be untouched (and LYRICS populated)
        var expectedSyncedTags = baseTags
        expectedSyncedTags.lyrics = synced
        let readTags = try await AudioTagEditor.readTags(from: fileURL)
        #expect(readTags == expectedSyncedTags)
        let diskBytes = try Data(contentsOf: fileURL)
        #expect(diskBytes.suffix(audioTail.count) == audioTail)
        #expect(AudioTagEditor.flacHeaderContainsPicture(diskBytes))

        // Overwrite with plain lyrics (enhancedLrc == nil) -> stale RECHORD_LYRICS must be stripped
        let plain = "Round your city\nRound the clock"
        try await AudioTagEditor.writeLyrics(plainOrSynced: plain, enhancedLrc: nil, to: fileURL)
        let readPlain = await AudioTagEditor.readEmbeddedLyrics(from: fileURL)
        #expect(readPlain == plain)
        var expectedPlainTags = baseTags
        expectedPlainTags.lyrics = plain
        #expect(try await AudioTagEditor.readTags(from: fileURL) == expectedPlainTags)
    }

    @Test("MP3 ID3v2.3 & ID3v2.4 embedded lyrics preserve frames, handle grouped+DLI TXXX flags, and strip stale word lyrics")
    func mp3Id3v23AndV24LyricsRoundTrip() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rechord-p3-mp3-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fakeMpeg = Data([0xFF, 0xFB, 0x90, 0x00, 0x11, 0x22, 0x33, 0x44])
        let fakeJpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 0xFF, 0xD9])

        // 1. ID3v2.3 (UTF-16LE with BOM)
        var v23FileBytes = makeID3v23Header(title: "夜に駆ける", artist: "YOASOBI")
        v23FileBytes.append(fakeMpeg)
        v23FileBytes = try AudioTagEditor.rewriteID3v2Artwork(v23FileBytes, jpegData: fakeJpeg)
        let v23URL = dir.appendingPathComponent("v23.mp3")
        try v23FileBytes.write(to: v23URL)

        let syncedUnicode = "[00:01.20]沈むように溶けてゆくように"
        let enhancedUnicode = "[00:01.20]<00:01.20>沈むように <00:02.00>溶けてゆくように<00:03.10>"
        try await AudioTagEditor.writeLyrics(plainOrSynced: syncedUnicode, enhancedLrc: enhancedUnicode, to: v23URL)

        let readV23 = await AudioTagEditor.readEmbeddedLyrics(from: v23URL)
        #expect(readV23 == enhancedUnicode)

        let v23Disk = try Data(contentsOf: v23URL)
        #expect(v23Disk[3] == 3) // Keeps ID3v2.3 version
        #expect(v23Disk.suffix(fakeMpeg.count) == fakeMpeg)
        #expect(AudioTagEditor.id3HeaderContainsAPIC(v23Disk))
        let v23Tags = try await AudioTagEditor.readTags(from: v23URL)
        #expect(v23Tags.title == "夜に駆ける")
        #expect(v23Tags.artist == "YOASOBI")

        // Replacing with USLT-only removes stale TXXX:RECHORD_LYRICS
        try await AudioTagEditor.writeLyrics(plainOrSynced: syncedUnicode, enhancedLrc: nil, to: v23URL)
        #expect(await AudioTagEditor.readEmbeddedLyrics(from: v23URL) == syncedUnicode)

        // 2. ID3v2.4 TXXX:RECHORD_LYRICS with Grouping (0x40) + Data Length Indicator (0x01) flags must be stripped on overwrite
        var rawTxxxBody = Data([0x03])
        rawTxxxBody.append(contentsOf: "RECHORD_LYRICS".utf8)
        rawTxxxBody.append(0x00)
        rawTxxxBody.append(contentsOf: "[00:01.00]<00:01.00>Stale<00:02.00>".utf8)

        var flaggedPayload = Data([0x07]) // 1-byte group ID
        flaggedPayload.append(contentsOf: encodeSynchsafe(rawTxxxBody.count)) // 4-byte DLI
        flaggedPayload.append(rawTxxxBody)

        var flaggedFrame = Data("TXXX".utf8)
        flaggedFrame.append(contentsOf: encodeSynchsafe(flaggedPayload.count))
        flaggedFrame.append(contentsOf: [0x00, 0x41]) // grouped (0x40) | hasDataLength (0x01)
        flaggedFrame.append(flaggedPayload)

        var flaggedMp3 = Data("ID3".utf8)
        flaggedMp3.append(contentsOf: [0x04, 0x00, 0x00])
        flaggedMp3.append(contentsOf: encodeSynchsafe(flaggedFrame.count))
        flaggedMp3.append(flaggedFrame)
        flaggedMp3.append(fakeMpeg)

        let flaggedURL = dir.appendingPathComponent("flagged_v24.mp3")
        try flaggedMp3.write(to: flaggedURL)
        #expect(await AudioTagEditor.readEmbeddedLyrics(from: flaggedURL) == "[00:01.00]<00:01.00>Stale<00:02.00>")

        try await AudioTagEditor.writeLyrics(plainOrSynced: "[00:03.00]Fresh USLT", enhancedLrc: nil, to: flaggedURL)
        #expect(await AudioTagEditor.readEmbeddedLyrics(from: flaggedURL) == "[00:03.00]Fresh USLT")

        // 3. Untagged MP3 -> creates valid ID3v2.4 header with UTF-8 USLT
        let untaggedURL = dir.appendingPathComponent("untagged.mp3")
        try fakeMpeg.write(to: untaggedURL)
        try await AudioTagEditor.writeLyrics(plainOrSynced: "[00:02.00]Hello World", enhancedLrc: nil, to: untaggedURL)
        let untaggedDisk = try Data(contentsOf: untaggedURL)
        #expect(untaggedDisk[3] == 4)
        #expect(untaggedDisk.suffix(fakeMpeg.count) == fakeMpeg)
        #expect(await AudioTagEditor.readEmbeddedLyrics(from: untaggedURL) == "[00:02.00]Hello World")
    }

    @Test("LocalLyricsSaver handles .lrc/.txt/.bak, .m3u8 write+read, APFS special stems, fallthrough, and CUE protection")
    func localLyricsSaverSidecarAndCueProtection() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rechord-p3-saver-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let flacURL = dir.appendingPathComponent("01 Who?.flac")
        try makeMinimalFlac().write(to: flacURL)
        let song = Song(
            videoId: "local:01",
            title: "Who?",
            artist: "Artist",
            localURL: flacURL,
            sourceKind: .local
        )

        let lines = [
            LyricLine(id: 0, timeMs: 1_000, text: "First line"),
            LyricLine(id: 1, timeMs: 4_500, text: "Second line"),
        ]
        let prepared = try #require(LocalLyricsSaver.prepare(from: lines, sourceLabel: "LRCLIB"))
        #expect(prepared.isSynced == true)
        #expect(prepared.plainText == "First line\nSecond line")

        // 1. Save synced .lrc sidecar preserving APFS-valid stem ("01 Who?.lrc") and read it back
        let lrcOutcome = try await LocalLyricsSaver.save(prepared, format: .syncedLrc, for: song)
        let expectedLrcURL = dir.appendingPathComponent("01 Who?.lrc")
        #expect(lrcOutcome == .savedSidecar(expectedLrcURL))
        #expect(try String(contentsOf: expectedLrcURL, encoding: .utf8) == prepared.syncedLrc)
        let readBackSpecial = try #require(await LocalLyricsSaver.prepareLocal(for: song))
        #expect(readBackSpecial.plainText == "First line\nSecond line")

        // 2. Saving modified .lrc backs up previous content to .bak before atomic replace
        let updatedLines = [
            LyricLine(id: 0, timeMs: 1_000, text: "Updated first line"),
            LyricLine(id: 1, timeMs: 5_000, text: "Updated second line"),
        ]
        let updatedPrepared = try #require(LocalLyricsSaver.prepare(from: updatedLines, sourceLabel: "LRCLIB"))
        _ = try await LocalLyricsSaver.save(updatedPrepared, format: .syncedLrc, for: song)
        let backupURL = dir.appendingPathComponent("01 Who?.lrc.bak")
        #expect(FileManager.default.fileExists(atPath: backupURL.path))
        #expect(try String(contentsOf: backupURL, encoding: .utf8) == prepared.syncedLrc)
        #expect(try String(contentsOf: expectedLrcURL, encoding: .utf8) == updatedPrepared.syncedLrc)

        // 3. Save plain .txt sidecar
        let txtOutcome = try await LocalLyricsSaver.save(prepared, format: .plainTxt, for: song)
        let expectedTxtURL = dir.appendingPathComponent("01 Who?.txt")
        #expect(txtOutcome == .savedSidecar(expectedTxtURL))
        #expect(try String(contentsOf: expectedTxtURL, encoding: .utf8) == "First line\nSecond line")

        // 4. Embed into FLAC via LocalLyricsSaver & verify header-only unparseable .lrc falls through to embedded
        let embedOutcome = try await LocalLyricsSaver.save(prepared, format: .embedInFile, for: song)
        #expect(embedOutcome == .embeddedInFile(flacURL))
        #expect(await AudioTagEditor.readEmbeddedLyrics(from: flacURL) == prepared.embedText)

        // Replace sidecar with unparseable metadata-only tags -> prepareLocal falls through to embedded FLAC lyrics
        try "<invalid-xml>".write(to: expectedLrcURL, atomically: true, encoding: .utf8)
        let fellThrough = try #require(await LocalLyricsSaver.prepareLocal(for: song))
        #expect(fellThrough.plainText == "First line\nSecond line")
        #expect(fellThrough.rawSyncedSidecar == nil)

        // 5. Embedded TTML XML does NOT leak raw XML into rawSyncedSidecar
        let ttml = """
        <tt xmlns="http://www.w3.org/ns/ttml"><body><div><p begin="1.000" end="3.000">TTML line</p></div></body></tt>
        """
        try await AudioTagEditor.writeLyrics(plainOrSynced: ttml, enhancedLrc: nil, to: flacURL)
        try? FileManager.default.removeItem(at: expectedLrcURL)
        let ttmlPrepared = try #require(await LocalLyricsSaver.prepareLocal(for: song))
        #expect(ttmlPrepared.rawSyncedSidecar == nil)
        #expect(ttmlPrepared.sidecarLrcText?.contains("<tt") == false)
        #expect(ttmlPrepared.sidecarLrcText?.contains("[00:01.00]TTML line") == true)

        // 6. .m3u8 offline package writes AND reads back sibling lyrics.lrc
        let hlsDir = dir.appendingPathComponent("hls_pkg")
        try FileManager.default.createDirectory(at: hlsDir, withIntermediateDirectories: true)
        let m3u8URL = hlsDir.appendingPathComponent("playlist.m3u8")
        try "#EXTM3U\n".write(to: m3u8URL, atomically: true, encoding: .utf8)
        let hlsSong = Song(videoId: "hls:1", title: "HLS Track", artist: "Artist", localURL: m3u8URL, sourceKind: .local)
        let hlsSave = try await LocalLyricsSaver.save(prepared, format: .syncedLrc, for: hlsSong)
        let expectedHlsLrc = hlsDir.appendingPathComponent("lyrics.lrc")
        #expect(hlsSave == .savedSidecar(expectedHlsLrc))
        let hlsPrepared = try #require(await LocalLyricsSaver.prepareLocal(for: hlsSong))
        #expect(hlsPrepared.plainText == "First line\nSecond line")

        // 7. Virtual CUE slices (both #cue: and cue:: prefix without timestamps) refuse embedding & skip sidecar reads
        let cuePrefixSong = Song(
            videoId: "cue::album::01",
            title: "Cue Prefix Slice",
            artist: "Artist",
            localURL: flacURL,
            sourceKind: .local
        )
        #expect(LyricsSerializer.isCueVirtualSlice(cuePrefixSong) == true)
        #expect(LocalLyricsSaver.canEmbed(for: cuePrefixSong) == false)
        #expect(await LocalLyricsSaver.prepareLocal(for: cuePrefixSong) == nil)
        var threwCueError = false
        do {
            _ = try await LocalLyricsSaver.save(prepared, format: .embedInFile, for: cuePrefixSong)
        } catch AudioTagEditorError.cueSplitTrackUnsupported {
            threwCueError = true
        }
        #expect(threwCueError == true)
    }
}
