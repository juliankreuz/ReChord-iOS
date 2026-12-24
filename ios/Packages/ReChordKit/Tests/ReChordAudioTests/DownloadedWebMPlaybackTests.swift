// ReChordAudioTests — Offline playback tests for downloaded WebM/Opus files.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Testing
@testable import ReChordAudio
@testable import ReChordCore

@Suite("Downloaded WebM Opus Offline Playback")
struct DownloadedWebMPlaybackTests {

    /// Builds a valid minimal WebM/Opus file > 1024 bytes so `ProgressiveWebMOpusStream.prepare()`
    /// can parse its EBML header, `A_OPUS` track, and first Cluster directly from disk.
    private func makeSyntheticWebMFile(at url: URL) throws {
        func elem(_ id: [UInt8], _ body: [UInt8]) -> [UInt8] {
            precondition(body.count < 127)
            return id + [UInt8(0x80 | body.count)] + body
        }

        let ebml = elem([0x1A, 0x45, 0xDF, 0xA3], elem([0x42, 0x82], Array("webm".utf8)))
        let tsScale = elem([0x2A, 0xD7, 0xB1], [0x0F, 0x42, 0x40])
        let info = elem([0x15, 0x49, 0xA9, 0x66], tsScale)

        var opusHead = Array("OpusHead".utf8)
        opusHead.append(contentsOf: [1, 2, 0x38, 0x01, 0x80, 0xBB, 0x00, 0x00, 0x00, 0x00, 0])

        let trackNum = elem([0xD7], [0x01])
        let trackType = elem([0x83], [0x02])
        let codecID = elem([0x86], Array("A_OPUS".utf8))
        let codecPrivate = elem([0x63, 0xA2], opusHead)
        let trackEntry = elem([0xAE], trackNum + trackType + codecID + codecPrivate)
        let tracks = elem([0x16, 0x54, 0xAE, 0x6B], trackEntry)
        let cluster = elem([0x1F, 0x43, 0xB6, 0x75], elem([0xE7], [0x00]))

        let segmentBody = info + tracks + cluster
        let segSize = segmentBody.count
        let segSizeBytes: [UInt8] = [UInt8(0x40 | ((segSize >> 8) & 0x3F)), UInt8(segSize & 0xFF)]
        var fileBytes = ebml + [0x18, 0x53, 0x80, 0x67] + segSizeBytes + segmentBody
        if fileBytes.count < 1200 {
            fileBytes.append(contentsOf: repeatElement(UInt8(0), count: 1200 - fileBytes.count))
        }
        try Data(fileBytes).write(to: url)
    }

    @Test("shouldUseWebMOpusStreamer classifies downloaded .webm files accurately without matching M4A/FLAC")
    func webMFileClassification() {
        let webmURL = URL(fileURLWithPath: "/tmp/Downloads/Track.webm")
        let m4aURL = URL(fileURLWithPath: "/tmp/Downloads/Track.m4a")
        let flacURL = URL(fileURLWithPath: "/tmp/Downloads/Track.flac")

        #expect(ProgressiveWebMOpusStream.shouldUseWebMOpusStreamer(codecName: "", mimeType: "", url: webmURL))
        #expect(ProgressiveWebMOpusStream.shouldUseWebMOpusStreamer(codecName: "OPUS", mimeType: "", url: webmURL))
        #expect(!ProgressiveWebMOpusStream.shouldUseWebMOpusStreamer(codecName: "AAC", mimeType: "audio/mp4", url: m4aURL))
        #expect(!ProgressiveWebMOpusStream.shouldUseWebMOpusStreamer(codecName: "FLAC", mimeType: "audio/flac", url: flacURL))
    }

    @Test("ProgressiveWebMOpusStream opens and prepares a downloaded local .webm file without deleting it")
    func localDownloadedWebMPreparesCleanly() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord-webm-dl-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let localWebM = tempDir.appendingPathComponent("Downloaded Song.webm")
        try makeSyntheticWebMFile(at: localWebM)

        let stream = ProgressiveWebMOpusStream(url: localWebM, headers: [:])
        let info = try await stream.prepare()
        #expect(info.sampleRateHz == 48_000)
        #expect(info.channelCount == 2)

        stream.cancel()
        // Canceling playback must NEVER delete the user's downloaded file.
        #expect(FileManager.default.fileExists(atPath: localWebM.path))
    }
}
