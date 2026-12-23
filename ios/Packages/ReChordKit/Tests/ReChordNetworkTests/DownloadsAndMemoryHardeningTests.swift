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

    @Test("DownloadStore deferred hydration loads valid files and honors pre-hydration deletes")
    @MainActor
    func downloadStoreDeferredHydrationAndEarlyDelete() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord_dl_deferred_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileA = tempDir.appendingPathComponent("a.flac")
        let fileB = tempDir.appendingPathComponent("b.flac")
        try Data("flacA".utf8).write(to: fileA)
        try Data("flacB".utf8).write(to: fileB)

        let recA = DownloadedTrackRecord(
            song: Song(videoId: "vidA", title: "Track A", artist: "Artist A"),
            relativeFileName: "a.flac",
            fileSizeBytes: 5,
            downloadedAt: Date(),
            saveMode: .appPrivate
        )
        let recB = DownloadedTrackRecord(
            song: Song(videoId: "vidB", title: "Track B", artist: "Artist B"),
            relativeFileName: "b.flac",
            fileSizeBytes: 5,
            downloadedAt: Date(),
            saveMode: .appPrivate
        )
        let indexData = try JSONEncoder().encode([recA, recB])
        try indexData.write(to: tempDir.appendingPathComponent("downloads-index.json"))

        let deferred = DownloadStore(directory: tempDir, documentsDirectory: tempDir, deferDiskLoad: true)
        #expect(deferred.records.isEmpty)

        // Delete track A before hydration finishes; track B must survive and track A must not resurrect.
        deferred.deleteDownload(videoId: "vidA")
        await deferred.hydrateFromDiskIfNeeded()

        #expect(deferred.records.count == 1)
        #expect(deferred.records.first?.song.videoId == "vidB")
        #expect(!FileManager.default.fileExists(atPath: fileA.path))
        #expect(FileManager.default.fileExists(atPath: fileB.path))
    }

    @Test("InnerTubeClient lazy Keychain load and OnlineMusicStore deferred startup hydrate without races")
    @MainActor
    func deferredStartupHydratesKeychainAndStores() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord_online_deferred_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suite = "rechord.test.deferred.online.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let sessionKeychain = KeychainStore(service: "com.music.rechord.ios.tests.lazy.\(UUID().uuidString)")
        let innerTubeKeychain = KeychainStore(service: "com.music.rechord.ios.tests.it.\(UUID().uuidString)")
        defer {
            try? sessionKeychain.remove(account: "rechord.ytm.savedSessions.v1")
            try? innerTubeKeychain.remove(account: "rechord.ytm.sessionCookie")
            try? innerTubeKeychain.remove(account: "rechord.ytm.sessionMetadata")
        }

        // Seed InnerTube Keychain directly to verify lazy actor hydration & legacy `||` self-healing.
        try innerTubeKeychain.setString("SAPISID=lazy_sapisid; SID=lazy_sid", forAccount: "rechord.ytm.sessionCookie")
        let legacyMeta = #"{"dataSyncId":"998877||","pageId":null,"authUser":"0","visitorData":"CgLazy","clientVersion":"1.20260707.12.00"}"#
        try innerTubeKeychain.setString(legacyMeta, forAccount: "rechord.ytm.sessionMetadata")

        let lazyClient = InnerTubeClient(keychain: innerTubeKeychain)
        #expect(await lazyClient.isSignedIn)
        let hydratedCreds = await lazyClient.currentSessionCredentials()
        #expect(hydratedCreds?.dataSyncId == "998877")

        // Verify explicit sign-out before any Keychain read does not resurrect stale Keychain state.
        let signOutClient = InnerTubeClient(keychain: innerTubeKeychain)
        await signOutClient.setSession(nil)
        #expect(await !signOutClient.isSignedIn)
        #expect(await signOutClient.currentSessionCredentials() == nil)

        // Seed 2 saved Google accounts + 1 imported playlist to verify OnlineMusicStore deferred hydration.
        let acc1 = GoogleAccountSession(accountId: "acc1", cookie: "SAPISID=a1; SID=s1", name: "Primary")
        let acc2 = GoogleAccountSession(accountId: "acc2", cookie: "SAPISID=a2; SID=s2", name: "Secondary")
        let snap = SavedAccountSessionsSnapshot(accounts: [acc1, acc2], activeAccountId: "acc1", activeProfileId: nil)
        let snapJSON = String(data: try JSONEncoder().encode(snap), encoding: .utf8)!
        try sessionKeychain.setString(snapJSON, forAccount: "rechord.ytm.savedSessions.v1")

        let playlistsURL = tempDir.appendingPathComponent("imported.json")
        let seedPlaylists = ImportedPlaylistStore(storageURL: playlistsURL)
        _ = seedPlaylists.savePlaylist(title: "Saved Mix", songs: [Song(videoId: "p1", title: "One", artist: "Two")])

        let deferredDownloads = DownloadStore(directory: tempDir, documentsDirectory: tempDir, deferDiskLoad: true)
        let deferredPlaylists = ImportedPlaylistStore(storageURL: playlistsURL, deferDiskLoad: true)
        let store = OnlineMusicStore(
            innerTube: signOutClient,
            downloads: deferredDownloads,
            importedPlaylists: deferredPlaylists,
            defaults: defaults,
            keychain: sessionKeychain,
            deferStartupIO: true
        )

        #expect(store.googleAccounts.isEmpty)
        #expect(store.importedPlaylists.playlists.isEmpty)

        await store.hydrateStartupStateIfNeeded()
        #expect(store.googleAccounts.count == 2)
        #expect(store.activeAccountId == "acc1")
        #expect(store.importedPlaylists.playlists.count == 1)

        // SecureDnsManager `.off` async path must return false cleanly without failing.
        let dnsEnabled = await SecureDnsManager.shared.applyAsync(mode: .off, customUrl: "")
        #expect(!dnsEnabled)
    }
}
