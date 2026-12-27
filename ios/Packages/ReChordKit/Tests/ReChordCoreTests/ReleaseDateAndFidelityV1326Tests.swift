// ReChordCoreTests — Unit tests for v1.32.6 release-date parsing & sorting (#92/#143)
// and DSD-as-PCM software-volume fidelity verdict (5f28bea1).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Testing
@testable import ReChordCore

@Suite("v1.32.6 Release Date & DSD Fidelity Parity")
struct ReleaseDateAndFidelityV1326Tests {

    private struct TestGroup {
        let id: String
        let title: String
        let songs: [Song]
    }

    @Test("ReleaseDateParser normalizes YYYY-MM-DD, YYYY-MM, YYYY, compact YYYYMMDD, and rejects invalid dates")
    func releaseDateParserFormats() {
        #expect(ReleaseDateParser.parseReleaseDate("2024-03-15") == "2024-03-15")
        #expect(ReleaseDateParser.parseReleaseDate("2024-03-15T00:00:00Z") == "2024-03-15")
        #expect(ReleaseDateParser.parseReleaseDate("2024/3/5") == "2024-03-05")
        #expect(ReleaseDateParser.parseReleaseDate("20240315") == "2024-03-15")
        #expect(ReleaseDateParser.parseReleaseDate("2024-03") == "2024-03")
        #expect(ReleaseDateParser.parseReleaseDate("2024") == "2024")
        #expect(ReleaseDateParser.parseReleaseDate("2024-02-29") == "2024-02-29")
        // Non-leap-year Feb 29 falls back gracefully rather than producing an impossible date.
        #expect(ReleaseDateParser.parseReleaseDate("2023-02-29") != "2023-02-29")
        #expect(ReleaseDateParser.parseReleaseDate("not-a-date") == nil)
        #expect(ReleaseDateParser.parseReleaseDate("") == nil)

        #expect(ReleaseDateParser.parseYear("2024-03-15") == 2024)
        #expect(ReleaseDateParser.parseYear("1999-11") == 1999)
        #expect(ReleaseDateParser.parseYear("1977") == 1977)
        #expect(ReleaseDateParser.parseYear("nope") == nil)
    }

    @Test("ReleaseDateParser combines ID3v2.3 TYER + TDAT (DDMM) and prefers more specific dates")
    func id3DateCombinationAndSpecificity() {
        #expect(ReleaseDateParser.resolveID3ReleaseDate(year: 2021, primary: nil, fallback: "2021", tdat: "1407") == "2021-07-14")
        #expect(ReleaseDateParser.resolveID3ReleaseDate(year: 2021, primary: "2021-07-14", fallback: "2021", tdat: "0101") == "2021-07-14")
        #expect(ReleaseDateParser.resolveID3ReleaseDate(year: 2021, primary: "2021", fallback: nil, tdat: "1407") == "2021-07-14")
        #expect(ReleaseDateParser.resolveID3ReleaseDate(year: 2021, primary: nil, fallback: "2021", tdat: "9999") == "2021")

        #expect(ReleaseDateParser.preferMoreSpecific("2021", "2021-07-14") == "2021-07-14")
        #expect(ReleaseDateParser.preferMoreSpecific("2021-07-14", "2021") == "2021-07-14")
        #expect(ReleaseDateParser.preferMoreSpecific("2021-07", "2021-07-14") == "2021-07-14")
    }

    @Test("ReleaseDateParser normalizedKey produces comparable chronological integer keys")
    func normalizedSortKeys() {
        let k1 = ReleaseDateParser.normalizedKey(releaseDate: "2024-01-05", year: 2024)
        let k2 = ReleaseDateParser.normalizedKey(releaseDate: "2024-03-15", year: 2024)
        let k3 = ReleaseDateParser.normalizedKey(releaseDate: "2024-03", year: 2024)
        let k4 = ReleaseDateParser.normalizedKey(releaseDate: nil, year: 2024)
        let missing = ReleaseDateParser.normalizedKey(releaseDate: nil, year: nil)

        #expect(k1 == 2024_0105)
        #expect(k2 == 2024_0315)
        #expect(k3 == 2024_0300)
        #expect(k4 == 2024_0000)
        #expect(missing == nil)
        #expect(k4! < k1! && k1! < k3! && k3! < k2!)
    }

    @Test("LocalMusicSortEngine sorts by full release date and keeps missing dates last in both directions")
    func localSortFullReleaseDateAndMissingLast() {
        let jan = Song(videoId: "jan", title: "Jan", artist: "A", thumbnailURL: nil, year: 2024, releaseDate: "2024-01-10", sourceKind: .local)
        let dec = Song(videoId: "dec", title: "Dec", artist: "A", thumbnailURL: nil, year: 2024, releaseDate: "2024-12-01", sourceKind: .local)
        let yearOnly = Song(videoId: "yr", title: "YearOnly", artist: "A", thumbnailURL: nil, year: 2023, sourceKind: .local)
        let missing = Song(videoId: "none", title: "NoDate", artist: "A", thumbnailURL: nil, year: nil, releaseDate: nil, sourceKind: .local)

        let newest = LocalMusicSortEngine.sortSongs([missing, jan, yearOnly, dec], by: .yearDesc)
        #expect(newest.map(\.videoId) == ["dec", "jan", "yr", "none"])

        let oldest = LocalMusicSortEngine.sortSongs([missing, dec, yearOnly, jan], by: .yearAsc)
        #expect(oldest.map(\.videoId) == ["yr", "jan", "dec", "none"])

        // Folders and Playlists also expose Release Date sort options (#143).
        #expect(LocalMusicCategory.folders.sortOptions.contains(.yearDesc))
        #expect(LocalMusicCategory.folders.sortOptions.contains(.yearAsc))
        #expect(LocalMusicCategory.playlists.sortOptions.contains(.yearDesc))
        #expect(LocalMusicCategory.playlists.sortOptions.contains(.yearAsc))
    }

    @Test("LocalMusicSortEngine sorts groups by newest/oldest track release date with undated groups last")
    func groupReleaseDateSorting() {
        let g1 = TestGroup(
            id: "g1",
            title: "Early 2024",
            songs: [
                Song(videoId: "1", title: "T1", artist: "A", thumbnailURL: nil, year: 2024, releaseDate: "2024-02-01", sourceKind: .local),
            ]
        )
        let g2 = TestGroup(
            id: "g2",
            title: "Late 2024",
            songs: [
                Song(videoId: "2", title: "T2", artist: "A", thumbnailURL: nil, year: 2024, releaseDate: "2024-11-20", sourceKind: .local),
            ]
        )
        let gNone = TestGroup(
            id: "gNone",
            title: "Undated",
            songs: [
                Song(videoId: "3", title: "T3", artist: "A", thumbnailURL: nil, sourceKind: .local),
            ]
        )

        let desc = LocalMusicSortEngine.sortGroups([gNone, g1, g2], by: .yearDesc, title: \.title, songs: \.songs)
        #expect(desc.map(\.id) == ["g2", "g1", "gNone"])

        let asc = LocalMusicSortEngine.sortGroups([gNone, g2, g1], by: .yearAsc, title: \.title, songs: \.songs)
        #expect(asc.map(\.id) == ["g1", "g2", "gNone"])
    }

    @Test("LibrarySortEngine sorts songs by full releaseDate with undated tracks last in both directions")
    func librarySortFullReleaseDate() {
        let s1 = Song(videoId: "s1", title: "One", artist: "A", thumbnailURL: nil, year: 2025, releaseDate: "2025-01-15")
        let s2 = Song(videoId: "s2", title: "Two", artist: "A", thumbnailURL: nil, year: 2025, releaseDate: "2025-09-01")
        let s3 = Song(videoId: "s3", title: "Three", artist: "A", thumbnailURL: nil, year: nil, releaseDate: nil)

        #expect(
            LibrarySortEngine.sortSongs([s3, s1, s2], by: LibrarySortOption(field: .year, direction: .descending)).map(\.videoId)
                == ["s2", "s1", "s3"]
        )
        #expect(
            LibrarySortEngine.sortSongs([s3, s2, s1], by: LibrarySortOption(field: .year, direction: .ascending)).map(\.videoId)
                == ["s1", "s2", "s3"]
        )
    }

    @Test("Song legacy Codable decoding succeeds when releaseDate key is absent")
    func songLegacyCodableBackwardCompatibility() throws {
        let legacyJSON = """
        {
          "videoId": "abc123",
          "title": "Legacy Track",
          "artist": "Classic Artist",
          "year": 1998,
          "sourceKind": "local"
        }
        """
        let decoded = try JSONDecoder().decode(Song.self, from: Data(legacyJSON.utf8))
        #expect(decoded.videoId == "abc123")
        #expect(decoded.year == 1998)
        #expect(decoded.releaseDate == nil)
        #expect(decoded.effectiveReleaseDate == "1998")
    }

    @Test("AudioFidelity flags dsdBlockedBySoftwareVolume when DSD falls back to PCM due to attenuated volume")
    func dsdBlockedBySoftwareVolumeVerdict() {
        let attenuated = AudioFidelity.assess(
            AudioFidelity.Inputs(
                routeKind: .usbDAC,
                sourceSampleRateHz: 176_400,
                outputSampleRateHz: 176_400,
                sourceBitDepth: 1,
                outputBitDepth: 24,
                dspBypassed: true,
                isDSD: true,
                isDoPActive: false,
                systemOutputVolume: 0.75,
                inAppSoftwareVolume: 1.0,
                directOutputGraphActive: true,
                purePathRequested: true
            )
        )
        #expect(attenuated.dsdBlockedBySoftwareVolume == true)
        #expect(attenuated.isBitPerfectCandidate == false)
        #expect(attenuated.deductions.contains(where: { $0.label.localizedCaseInsensitiveContains("DSD") && $0.label.localizedCaseInsensitiveContains("100%") }))

        let unityDoP = AudioFidelity.assess(
            AudioFidelity.Inputs(
                routeKind: .usbDAC,
                sourceSampleRateHz: 176_400,
                outputSampleRateHz: 176_400,
                sourceBitDepth: 1,
                outputBitDepth: 24,
                dspBypassed: true,
                isDSD: true,
                isDoPActive: true,
                systemOutputVolume: 1.0,
                inAppSoftwareVolume: 1.0,
                directOutputGraphActive: true,
                purePathRequested: true
            )
        )
        #expect(unityDoP.dsdBlockedBySoftwareVolume == false)
        #expect(unityDoP.isBitPerfectCandidate == true)

        // Non-USB routes (Bluetooth / Speaker) must NOT report dsdBlockedBySoftwareVolume.
        let bluetoothDsd = AudioFidelity.assess(
            AudioFidelity.Inputs(
                routeKind: .bluetooth,
                sourceSampleRateHz: 176_400,
                outputSampleRateHz: 48_000,
                sourceBitDepth: 1,
                outputBitDepth: 24,
                dspBypassed: true,
                isDSD: true,
                isDoPActive: false,
                systemOutputVolume: 0.75,
                inAppSoftwareVolume: 0.5
            )
        )
        #expect(bluetoothDsd.dsdBlockedBySoftwareVolume == false)

        // Muted USB output (inAppSoftwareVolume == 0) must NOT fire dsdBlockedBySoftwareVolume.
        let mutedUsbDsd = AudioFidelity.assess(
            AudioFidelity.Inputs(
                routeKind: .usbDAC,
                sourceSampleRateHz: 176_400,
                outputSampleRateHz: 176_400,
                sourceBitDepth: 1,
                outputBitDepth: 24,
                dspBypassed: true,
                isDSD: true,
                isDoPActive: false,
                systemOutputVolume: 0.75,
                inAppSoftwareVolume: 0.0,
                directOutputGraphActive: true,
                purePathRequested: true
            )
        )
        #expect(mutedUsbDsd.dsdBlockedBySoftwareVolume == false)

        // Non-finite (NaN) volume readings must be treated as muted, never triggering dsdBlockedBySoftwareVolume.
        let nanAppVolumeUsbDsd = AudioFidelity.assess(
            AudioFidelity.Inputs(
                routeKind: .usbDAC,
                sourceSampleRateHz: 176_400,
                outputSampleRateHz: 176_400,
                sourceBitDepth: 1,
                outputBitDepth: 24,
                dspBypassed: true,
                isDSD: true,
                isDoPActive: false,
                systemOutputVolume: 0.75,
                inAppSoftwareVolume: .nan,
                directOutputGraphActive: true,
                purePathRequested: true
            )
        )
        #expect(nanAppVolumeUsbDsd.dsdBlockedBySoftwareVolume == false)
        #expect(nanAppVolumeUsbDsd.score == 0)

        let nanSystemVolumeUsbDsd = AudioFidelity.assess(
            AudioFidelity.Inputs(
                routeKind: .usbDAC,
                sourceSampleRateHz: 176_400,
                outputSampleRateHz: 176_400,
                sourceBitDepth: 1,
                outputBitDepth: 24,
                dspBypassed: true,
                isDSD: true,
                isDoPActive: false,
                systemOutputVolume: .nan,
                inAppSoftwareVolume: 0.75,
                directOutputGraphActive: true,
                purePathRequested: true
            )
        )
        #expect(nanSystemVolumeUsbDsd.dsdBlockedBySoftwareVolume == false)
        #expect(nanSystemVolumeUsbDsd.score == 0)
    }

    @Test("ReleaseDateParser parses 6-byte YYYY-M dates and Song.applyingTagUpdates(year:) keeps releaseDate consistent")
    func singleDigitMonthAndYearSync() {
        #expect(ReleaseDateParser.parseReleaseDate("2024-3") == "2024-03")
        #expect(ReleaseDateParser.parseReleaseDate("2024/5") == "2024-05")

        let base = Song(videoId: "s1", title: "T", artist: "A", thumbnailURL: nil, year: 2020, releaseDate: "2020-05-10")
        let changedYear = base.applyingTagUpdates(year: .some(2024))
        #expect(changedYear.year == 2024)
        #expect(changedYear.releaseDate == nil)
        #expect(changedYear.effectiveReleaseDate == "2024")

        let clearedYear = base.applyingTagUpdates(year: .some(nil))
        #expect(clearedYear.year == nil)
        #expect(clearedYear.releaseDate == nil)
        #expect(clearedYear.effectiveReleaseDate == nil)
    }
}
