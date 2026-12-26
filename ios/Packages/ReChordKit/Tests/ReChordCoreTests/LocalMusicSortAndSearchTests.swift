// ReChordCoreTests — Unit tests for LocalMusicSort (all 12 categories), CompactLocalSortSpec,
// LocalMusicSortEngine (sortSongs, sortGroups, applicableCompactSpecs, formatPlaytime),
// LocalSearchMatcher (diacritics & multi-token), and AppSettings per-category sort/view persistence.

import Foundation
import Testing
@testable import ReChordCore

@Suite("Local Music Sort, Search & Per-Category Parity")
struct LocalMusicSortAndSearchTests {

    private func makeSong(
        id: String,
        title: String,
        artist: String = "Artist",
        album: String? = "Album",
        genre: String? = nil,
        year: Int? = nil,
        trackNumber: Int? = nil,
        discNumber: Int? = nil,
        durationSeconds: Double? = 180,
        sampleRateHz: Int? = nil,
        dateAdded: Date? = nil,
        dateModified: Date? = nil,
        fileSizeBytes: Int64? = nil,
        path: String? = nil
    ) -> Song {
        Song(
            videoId: id,
            title: title,
            artist: artist,
            thumbnailURL: nil,
            durationSeconds: durationSeconds,
            albumName: album,
            genre: genre,
            trackNumber: trackNumber,
            discNumber: discNumber,
            year: year,
            localURL: path.map { URL(fileURLWithPath: $0) },
            sourceKind: .local,
            sampleRateHz: sampleRateHz,
            dateAdded: dateAdded,
            dateModified: dateModified,
            fileSizeBytes: fileSizeBytes
        )
    }

    @Test("All 12 LocalMusicCategory sort options and labels match Android 1:1")
    func categorySortOptionsParity() {
        #expect(LocalMusicCategory.allCases.count == 12)
        #expect(LocalMusicCategory.songs.sortOptions.count == 26)
        #expect(LocalMusicCategory.hiRes.sortOptions.count == 26)
        #expect(LocalMusicCategory.recentlyAdded.sortOptions.count == 26)
        #expect(LocalMusicCategory.recentlyAdded.defaultSort == .dateAdded)
        #expect(LocalMusicCategory.years.defaultSort == .yearDesc)
        #expect(LocalMusicCategory.recentlyPlayed.sortOptions.isEmpty)
        #expect(LocalMusicCategory.mostPlayed.sortOptions.isEmpty)

        // Name vs Title label parity
        for cat: LocalMusicCategory in [.artists, .albumArtists, .genres, .folders, .playlists] {
            #expect(cat.usesNameSortLabel == true)
        }
        for cat: LocalMusicCategory in [.songs, .hiRes, .albums, .years] {
            #expect(cat.usesNameSortLabel == false)
        }
    }

    @Test("applicableCompactSpecs hides absent metadata fields while retaining activeSort")
    func applicableCompactSpecsFiltering() {
        let minimalSongs = [
            makeSong(id: "1", title: "Alpha", durationSeconds: nil, sampleRateHz: nil, fileSizeBytes: nil, path: nil),
            makeSong(id: "2", title: "Beta", durationSeconds: nil, sampleRateHz: nil, fileSizeBytes: nil, path: nil),
        ]
        let specs = LocalMusicSortEngine.applicableCompactSpecs(
            for: .songs,
            songs: minimalSongs,
            activeSort: .sampleRateDesc
        )
        let ids = Set(specs.map(\.id))
        #expect(ids.contains("title"))
        #expect(ids.contains("artist"))
        #expect(ids.contains("album"))
        // Missing metadata fields are hidden...
        #expect(!ids.contains("genre"))
        #expect(!ids.contains("fileSize"))
        #expect(!ids.contains("trackNumber"))
        // ...except activeSort is always preserved so the user can see/toggle their current sort.
        #expect(ids.contains("sampleRate"))
    }

    @Test("CompactLocalSortSpec toggles Asc ↔ Desc on active field and applies default on inactive field")
    func compactSpecToggleBehavior() {
        let specs = LocalMusicSortEngine.allCompactSpecs(useNameLabel: false)
        let titleSpec = specs.first(where: { $0.id == "title" })!
        #expect(titleSpec.nextSort(from: .artistAsc) == .titleAsc)
        #expect(titleSpec.nextSort(from: .titleAsc) == .titleDesc)
        #expect(titleSpec.nextSort(from: .titleDesc) == .titleAsc)
    }

    @Test("LocalMusicSortEngine sorts songs by dateModified, fileSize, sampleRate, genre, filename, folderPath, and trackNumber")
    func sortSongsExtendedFields() {
        let t1 = Date(timeIntervalSince1970: 1_700_000_000)
        let t2 = Date(timeIntervalSince1970: 1_710_000_000)
        let a = makeSong(
            id: "a",
            title: "The Beta",
            genre: "Rock",
            trackNumber: 2,
            discNumber: 1,
            sampleRateHz: 44_100,
            dateModified: t1,
            fileSizeBytes: 5_000_000,
            path: "/Music/ZFolder/02_song.flac"
        )
        let b = makeSong(
            id: "b",
            title: "Alpha",
            genre: "Ambient",
            trackNumber: 1,
            discNumber: 1,
            sampleRateHz: 192_000,
            dateModified: t2,
            fileSizeBytes: 50_000_000,
            path: "/Music/AFolder/01_song.flac"
        )

        #expect(LocalMusicSortEngine.sortSongs([a, b], by: .dateModified).map(\.videoId) == ["b", "a"])
        #expect(LocalMusicSortEngine.sortSongs([a, b], by: .dateModifiedOldest).map(\.videoId) == ["a", "b"])
        #expect(LocalMusicSortEngine.sortSongs([a, b], by: .fileSizeDesc).map(\.videoId) == ["b", "a"])
        #expect(LocalMusicSortEngine.sortSongs([a, b], by: .sampleRateDesc).map(\.videoId) == ["b", "a"])
        #expect(LocalMusicSortEngine.sortSongs([a, b], by: .genreAsc).map(\.videoId) == ["b", "a"])
        #expect(LocalMusicSortEngine.sortSongs([a, b], by: .filenameAsc).map(\.videoId) == ["b", "a"])
        #expect(LocalMusicSortEngine.sortSongs([a, b], by: .folderPathAsc).map(\.videoId) == ["b", "a"])
        #expect(LocalMusicSortEngine.sortSongs([a, b], by: .trackNumberAsc).map(\.videoId) == ["b", "a"])
        // Article stripping ("The Beta" -> "Beta" vs "Alpha")
        #expect(LocalMusicSortEngine.sortSongs([a, b], by: .titleAsc, ignoreArticles: .the).map(\.videoId) == ["b", "a"])
    }

    @Test("LocalMusicSortEngine.sortGroups aggregates track count, total duration, file size, and sample rate")
    func sortGroupsAggregates() {
        struct MockGroup {
            let name: String
            let songs: [Song]
        }
        let small = MockGroup(
            name: "Small",
            songs: [makeSong(id: "1", title: "One", durationSeconds: 120, sampleRateHz: 44_100, fileSizeBytes: 1_000)]
        )
        let big = MockGroup(
            name: "Big",
            songs: [
                makeSong(id: "2", title: "Two", durationSeconds: 200, sampleRateHz: 96_000, fileSizeBytes: 5_000),
                makeSong(id: "3", title: "Three", durationSeconds: 200, sampleRateHz: 192_000, fileSizeBytes: 5_000),
            ]
        )

        let byCount = LocalMusicSortEngine.sortGroups([small, big], by: .trackCountDesc, title: \.name, songs: \.songs)
        #expect(byCount.map(\.name) == ["Big", "Small"])

        let byDuration = LocalMusicSortEngine.sortGroups([small, big], by: .durationDesc, title: \.name, songs: \.songs)
        #expect(byDuration.map(\.name) == ["Big", "Small"])

        let byRate = LocalMusicSortEngine.sortGroups([small, big], by: .sampleRateAsc, title: \.name, songs: \.songs)
        #expect(byRate.map(\.name) == ["Small", "Big"])
    }

    @Test("formatPlaytime matches Android duration formatting")
    func formatPlaytimeOutput() {
        #expect(LocalMusicSortEngine.formatPlaytime(seconds: 45) == nil)
        #expect(LocalMusicSortEngine.formatPlaytime(seconds: 2460) == "41 min")
        #expect(LocalMusicSortEngine.formatPlaytime(seconds: 3600) == "1h")
        #expect(LocalMusicSortEngine.formatPlaytime(seconds: 5100) == "1h 25m")
    }

    @Test("LocalSearchMatcher performs diacritic-folded multi-token matching across metadata, filename, and folder")
    func diacriticAndMultiTokenSearch() {
        let song = makeSong(
            id: "caf",
            title: "Café del Mar",
            artist: "Björk",
            album: "Homogenic",
            genre: "Electrónica",
            path: "/Music/Icelandic/01_cafe.flac"
        )

        #expect(LocalSearchMatcher(query: "cafe bjork").matches(song: song))
        #expect(LocalSearchMatcher(query: "electronica icelandic").matches(song: song))
        #expect(LocalSearchMatcher(query: "01_cafe.flac").matches(song: song))
        #expect(!LocalSearchMatcher(query: "cafe mozart").matches(song: song))
    }

    @Test("AppSettings persists per-category LocalMusicSort and LocalViewMode independently")
    @MainActor
    func appSettingsPerCategoryPersistence() {
        let suiteName = "rechord.test.local.percat.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        #expect(settings.localSort(for: .recentlyAdded) == .dateAdded)
        #expect(settings.localSort(for: .years) == .yearDesc)
        #expect(settings.localSort(for: .albums) == .titleAsc)

        settings.setLocalSort(.sampleRateDesc, for: .hiRes)
        settings.setLocalSort(.trackCountDesc, for: .albums)
        settings.setLocalViewMode(.grid, for: .albums)
        settings.setLocalViewMode(.list, for: .artists)

        let reloaded = AppSettings(defaults: defaults)
        #expect(reloaded.localSort(for: .hiRes) == .sampleRateDesc)
        #expect(reloaded.localSort(for: .albums) == .trackCountDesc)
        #expect(reloaded.localViewMode(for: .albums) == .grid)
        #expect(reloaded.localViewMode(for: .artists) == .list)
    }
}
