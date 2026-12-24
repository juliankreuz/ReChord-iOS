// ReChordLibraryTests — Priority 2 unit tests for embedded artwork writing (FLAC PICTURE + MP3 APIC),
// CUE-split write/delete guards, and LocalLibraryStore hide/restore/delete flows.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Testing
@testable import ReChordCore
@testable import ReChordLibrary

@Suite("Priority 2 Local Artwork Writer & Library Management")
struct Priority2LocalActionsTests {

    private func makeSyntheticFlac(audioTail: Data) -> Data {
        var flac = Data("fLaC".utf8)
        // isLast=1, type=0 (STREAMINFO), length=34
        flac.append(contentsOf: [0x80, 0x00, 0x00, 34])
        flac.append(Data(repeating: 0xAB, count: 34))
        flac.append(audioTail)
        return flac
    }

    private func makeSyntheticJpeg(seed: UInt8) -> Data {
        // Minimal SOI + APP0 + payload + EOI marker bytes
        var data = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])
        data.append(Data(repeating: seed, count: 64))
        data.append(contentsOf: [0xFF, 0xD9])
        return data
    }

    @Test("FLAC writeArtwork embeds METADATA_BLOCK_PICTURE, preserves tags & audio frames, and replaces cleanly")
    func flacArtworkRoundTrip() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord-p2-flac-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let flacURL = tempDir.appendingPathComponent("track.flac")
        let audioTail = Data([0xFF, 0xF8, 0x69, 0x10, 0x11, 0x22, 0x33, 0x44, 0x55])
        let tags = AudioTagPayload(
            title: "So What",
            artist: "Miles Davis",
            album: "Kind of Blue",
            year: "1959",
            trackNumber: "1"
        )
        let taggedFlac = try AudioTagEditor.rewriteFlacVorbisComments(
            makeSyntheticFlac(audioTail: audioTail),
            tags: tags
        )
        try taggedFlac.write(to: flacURL)

        let art1 = makeSyntheticJpeg(seed: 0x31)
        try await AudioTagEditor.writeArtwork(art1, to: flacURL)

        let afterFirst = try Data(contentsOf: flacURL)
        #expect(afterFirst.suffix(audioTail.count) == audioTail)
        #expect(try AudioTagEditor.readFlacVorbisComments(afterFirst) == tags)
        #expect(afterFirst.range(of: art1) != nil)

        // Second artwork write replaces the first PICTURE block instead of duplicating
        let art2 = makeSyntheticJpeg(seed: 0x77)
        try await AudioTagEditor.writeArtwork(art2, to: flacURL)
        let afterSecond = try Data(contentsOf: flacURL)
        #expect(afterSecond.suffix(audioTail.count) == audioTail)
        #expect(try AudioTagEditor.readFlacVorbisComments(afterSecond) == tags)
        #expect(afterSecond.range(of: art2) != nil)
        #expect(afterSecond.range(of: art1) == nil)
    }

    @Test("MP3 writeArtwork embeds APIC frame, preserves ID3v2 tags & MPEG audio, and replaces cleanly")
    func mp3ArtworkRoundTrip() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord-p2-mp3-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let mp3URL = tempDir.appendingPathComponent("track.mp3")
        let mpegPayload = Data([0xFF, 0xFB, 0x90, 0x00, 0xDE, 0xAD, 0xBE, 0xEF])
        let tags = AudioTagPayload(
            title: "Time",
            artist: "Pink Floyd",
            album: "The Dark Side of the Moon",
            year: "1973",
            trackNumber: "4"
        )
        let taggedMp3 = AudioTagEditor.rewriteID3v23(mpegPayload, tags: tags)
        try taggedMp3.write(to: mp3URL)

        let art1 = makeSyntheticJpeg(seed: 0x42)
        try await AudioTagEditor.writeArtwork(art1, to: mp3URL)

        let afterFirst = try Data(contentsOf: mp3URL)
        #expect(afterFirst.suffix(mpegPayload.count) == mpegPayload)
        #expect(AudioTagEditor.readID3v2Tags(afterFirst) == tags)
        #expect(afterFirst.range(of: Data("APIC".utf8)) != nil)
        #expect(afterFirst.range(of: art1) != nil)

        let art2 = makeSyntheticJpeg(seed: 0x99)
        try await AudioTagEditor.writeArtwork(art2, to: mp3URL)
        let afterSecond = try Data(contentsOf: mp3URL)
        #expect(afterSecond.suffix(mpegPayload.count) == mpegPayload)
        #expect(AudioTagEditor.readID3v2Tags(afterSecond) == tags)
        #expect(afterSecond.range(of: art2) != nil)
        #expect(afterSecond.range(of: art1) == nil)
    }

    @Test("AudioTagEditor.writeArtwork refuses CUE-split tracks without touching file")
    func artworkRefusesCueSplitTrack() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord-p2-cue-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let flacURL = tempDir.appendingPathComponent("album_image.flac")
        let original = makeSyntheticFlac(audioTail: Data([0xFF, 0xF8, 0x01, 0x02]))
        try original.write(to: flacURL)

        let cueSong = Song(
            videoId: "cue-track-1",
            title: "Track 1",
            artist: "Artist",
            localURL: flacURL,
            sourceKind: .local,
            cueStartSeconds: 0,
            cueEndSeconds: 180
        )

        await #expect {
            try await AudioTagEditor.writeArtwork(makeSyntheticJpeg(seed: 0x11), to: flacURL, for: cueSong)
        } throws: { error in
            if case AudioTagEditorError.cueSplitTrackUnsupported = error { return true }
            return false
        }
        #expect(try Data(contentsOf: flacURL) == original)
    }

    @Test("LocalLibraryStore hides/restores tracks, refuses CUE delete, and deletes standalone files")
    @MainActor
    func localLibraryRemoveRestoreAndDelete() async throws {
        let suiteName = "rechord.p2.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord-p2-lib-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let standaloneURL = tempDir.appendingPathComponent("standalone.flac")
        let cueBackingURL = tempDir.appendingPathComponent("album.flac")
        try Data("fLaC".utf8).write(to: standaloneURL)
        try Data("fLaC".utf8).write(to: cueBackingURL)

        let standaloneSong = Song(
            videoId: "local-standalone",
            title: "Standalone",
            artist: "Artist A",
            localURL: standaloneURL,
            sourceKind: .local
        )
        let cueSong = Song(
            videoId: "local-cue",
            title: "CUE Track",
            artist: "Artist B",
            localURL: cueBackingURL,
            sourceKind: .local,
            cueStartSeconds: 10,
            cueEndSeconds: 120
        )

        let store = LocalLibraryStore(defaults: defaults)
        store.snapshot = LocalLibrarySnapshot(
            songs: [standaloneSong, cueSong],
            albums: [],
            playlists: [],
            directories: [],
            hiResCount: 0,
            losslessCount: 0,
            scannedFolderCount: 1
        )

        // 1) Remove from library hides song without deleting file
        store.removeSongFromLibrary(standaloneSong)
        #expect(store.hiddenSongKeys.contains(LocalLibraryStore.hiddenKey(for: standaloneSong)))
        #expect(store.snapshot.songs.count == 1)
        #expect(FileManager.default.fileExists(atPath: standaloneURL.path))

        // 2) Restore hidden tracks clears hiddenSongKeys
        store.restoreHiddenSongs()
        #expect(store.hiddenSongKeys.isEmpty)

        // 3) Delete from device refuses CUE-split tracks and leaves backing file untouched
        await #expect {
            try await store.deleteSongFromDevice(cueSong)
        } throws: { error in
            if case LocalLibraryError.cueSplitDeleteUnsupported = error { return true }
            return false
        }
        #expect(FileManager.default.fileExists(atPath: cueBackingURL.path))

        // 4) Delete from device removes standalone file and clears it from snapshot
        store.snapshot = LocalLibrarySnapshot(
            songs: [standaloneSong, cueSong],
            albums: [],
            playlists: [],
            directories: [],
            hiResCount: 0,
            losslessCount: 0,
            scannedFolderCount: 1
        )
        try await store.deleteSongFromDevice(standaloneSong)
        #expect(!FileManager.default.fileExists(atPath: standaloneURL.path))
        #expect(store.snapshot.songs.count == 1)
        #expect(store.snapshot.songs.first?.videoId == cueSong.videoId)
    }
}
