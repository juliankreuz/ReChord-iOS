// ReChordNetworkTests — Local Only network guards, Wi-Fi-only download blocking, cache bounds, and lifecycle leak tests.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import ReChordCore
import ReChordNetwork
import Testing

@Suite("Downloads Enforcement, Local Only Network Guards & Memory Hardening")
struct DownloadsAndMemoryHardeningTests {
    @Test("OnlineMusicStore blocks stream resolution, radio refill, video, and downloads when isLocalOnlyMode is true")
    @MainActor
    func onlineMusicStoreLocalOnlyDefenseInDepth() async {
        let suite = "rechord.test.net.localonly.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = OnlineMusicStore(defaults: defaults)
        store.isLocalOnlyMode = true

        let song = Song(
            videoId: "dQw4w9WgXcQ",
            title: "Test Online Track",
            artist: "Test Artist",
            sourceKind: .youtube
        )

        var streamBlocked = false
        do {
            _ = try await store.resolvePlayableStream(for: song)
        } catch {
            streamBlocked = true
        }
        #expect(streamBlocked)

        var fallbackBlocked = false
        do {
            _ = try await store.resolveYouTubeFallback(for: song)
        } catch {
            fallbackBlocked = true
        }
        #expect(fallbackBlocked)

        let video = await store.resolveVideoStream(for: song)
        #expect(video == nil)

        let radio = await store.fetchRadioQueue(for: song, existingQueue: [song])
        #expect(radio.isEmpty)

        var downloadBlocked = false
        do {
            try await store.downloadTrack(song)
        } catch {
            downloadBlocked = true
        }
        #expect(downloadBlocked)
    }

    @Test("DownloadStore marks Wi-Fi-only cellular blocks and cleans up tasks without leaking")
    @MainActor
    func downloadStoreWifiOnlyBlockingAndTaskCleanup() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord-dl-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = DownloadStore(directory: tempDir, documentsDirectory: tempDir)
        let song = Song(
            videoId: "dl-wifi-test",
            title: "Cellular Blocked Track",
            artist: "Artist",
            albumName: "Album",
            sourceKind: .youtube
        )

        let blockedOptions = DownloadRequestOptions(
            saveMode: .documentsFiles,
            template: DownloadPathTemplate.defaultTemplate,
            wifiOnly: true,
            isCellularOrExpensive: true
        )
        let blockedStream = ResolvedStream(
            url: URL(string: "https://example.invalid/audio.flac")!,
            mimeType: "audio/flac",
            codecName: "FLAC"
        )
        store.enqueueDownload(
            song: song,
            stream: blockedStream,
            options: blockedOptions
        )

        if case .failed(let message) = store.activeStates[song.videoId] {
            #expect(message.localizedCaseInsensitiveContains("Wi-Fi"))
        } else {
            Issue.record("Expected .failed Wi-Fi-only state, got \(String(describing: store.activeStates[song.videoId]))")
        }
        #expect(store.activeTaskCount == 0)

        // Verify local file download into template subfolder hierarchy (Artist/Album/Title.flac)
        let sourceFile = tempDir.appendingPathComponent("source.flac")
        try Data("fLaCtestpayload".utf8).write(to: sourceFile)

        let okOptions = DownloadRequestOptions(
            saveMode: .documentsFiles,
            template: "{artist}/{album}/{title}",
            wifiOnly: true,
            isCellularOrExpensive: false
        )
        let savedSong = Song(
            videoId: "dl-template-test",
            title: "Subfolder Song",
            artist: "Boards of Canada",
            albumName: "Geogaddi",
            sourceKind: .youtube
        )
        let localStream = ResolvedStream(
            url: sourceFile,
            mimeType: "audio/flac",
            codecName: "FLAC"
        )
        store.enqueueDownload(
            song: savedSong,
            stream: localStream,
            options: okOptions
        )

        // Wait briefly for the local file copy task to complete
        for _ in 0..<40 {
            if store.activeTaskCount == 0 && store.localSong(for: savedSong.videoId) != nil {
                break
            }
            try await Task.sleep(for: .milliseconds(25))
        }

        #expect(store.activeTaskCount == 0)
        let record = store.records.first(where: { $0.song.videoId == savedSong.videoId })
        #expect(record != nil)
        #expect(record?.relativeFileName == "Boards of Canada/Geogaddi/Subfolder Song.flac")
        if let localURL = store.localSong(for: savedSong.videoId)?.localURL {
            #expect(FileManager.default.fileExists(atPath: localURL.path))
        } else {
            Issue.record("Expected localSong URL for downloaded track")
        }
    }

    @Test("LyricsStore and ListenTogetherStore deallocate cleanly without retain cycles")
    @MainActor
    func networkStoresDeallocateCleanly() {
        let suite = "rechord.test.net.dealloc.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        weak var weakLyricsStore: LyricsStore?
        weak var weakPartyStore: ListenTogetherStore?

        do {
            let lyricsStore = LyricsStore()
            let partyStore = ListenTogetherStore(defaults: defaults)
            weakLyricsStore = lyricsStore
            weakPartyStore = partyStore
            _ = (lyricsStore, partyStore)
        }

        #expect(weakLyricsStore == nil)
        #expect(weakPartyStore == nil)
    }
}
