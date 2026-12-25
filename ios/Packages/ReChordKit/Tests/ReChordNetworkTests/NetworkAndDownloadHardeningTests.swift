// ReChordNetworkTests — Wave 1 regression tests for LyricsPlus/AddonClient numeric fuzzing
// and iCloud backup exclusion of downloaded offline audio.

import Foundation
import Testing
@testable import ReChordCore
@testable import ReChordNetwork

@Suite("Wave 1 Network & Downloads Hardening")
struct Wave1NetworkHardeningTests {

    @Test("LyricsService.decodeLyricsPlusJSON resists NaN/Inf/huge numeric timestamps without trapping")
    func lyricsPlusJsonFuzzing() {
        let payload = """
        {
          "lyrics": [
            { "time": "NaN", "duration": "Inf", "text": "Bad strings" },
            { "time": "1e308", "duration": "1e308", "text": "Huge strings" },
            { "time": 1000, "duration": 9223372036854775807, "text": "Huge int duration",
              "syllabus": [
                { "time": 1000, "duration": 9223372036854775807, "text": "Hello " },
                { "time": "1e300", "duration": "1e300", "text": "world" }
              ]
            }
          ]
        }
        """
        let lines = LyricsService.decodeLyricsPlusJSON(payload)
        #expect(lines != nil)
        #expect((lines?.count ?? 0) >= 1)
    }

    @Test("AddonTrack decoding handles huge numeric strings and malformed colon durations safely")
    func addonTrackNumericFuzzing() throws {
        let json = """
        {
          "id": "t1",
          "title": "Fuzz Track",
          "artist": "Fuzz Artist",
          "duration": "1e308:00",
          "bitDepth": "1e308",
          "sampleRate": 1e308
        }
        """
        let data = try #require(json.data(using: .utf8))
        let track = try JSONDecoder().decode(AddonTrack.self, from: data)
        #expect(track.id == "t1")
        #expect(track.duration == nil)

        let badNaNDuration = """
        {
          "id": "t2",
          "title": "NaN Duration",
          "duration": "NaN:30"
        }
        """
        let track2 = try JSONDecoder().decode(AddonTrack.self, from: Data(badNaNDuration.utf8))
        #expect(track2.duration == nil)

        let validColonDuration = """
        {
          "id": "t3",
          "title": "Valid Colon",
          "duration": "3:45"
        }
        """
        let track3 = try JSONDecoder().decode(AddonTrack.self, from: Data(validColonDuration.utf8))
        #expect(track3.duration == 225.0)
    }

    @Test("DownloadStore.excludeFromBackup marks offline download directories and files as excluded from iCloud backup")
    func downloadStoreBackupExclusion() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord_backup_excl_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileURL = tempDir.appendingPathComponent("track.flac")
        try Data("fLaC".utf8).write(to: fileURL)

        DownloadStore.excludeFromBackup(tempDir)
        DownloadStore.excludeFromBackup(fileURL)

        let dirValues = try tempDir.resourceValues(forKeys: [.isExcludedFromBackupKey])
        let fileValues = try fileURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(dirValues.isExcludedFromBackup == true)
        #expect(fileValues.isExcludedFromBackup == true)
    }
}
