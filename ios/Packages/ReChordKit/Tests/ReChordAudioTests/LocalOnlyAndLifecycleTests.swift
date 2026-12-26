// ReChordAudioTests — Local Only enforcement, queue purge, and teardown lifecycle leak tests.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
@testable import ReChordAudio
import ReChordCore
import Testing

@Suite("Local Only Enforcement & Audio Lifecycle Hardening")
struct LocalOnlyAndLifecycleTests {
    private static func makeLocalSong(id: String = "local-1") -> Song {
        Song(
            videoId: id,
            title: "Local Track \(id)",
            artist: "Local Artist",
            localURL: URL(fileURLWithPath: "/tmp/\(id).flac"),
            sourceKind: .local
        )
    }

    private static func makeOnlineSong(id: String = "yt-1") -> Song {
        Song(
            videoId: id,
            title: "Online Track \(id)",
            artist: "Online Artist",
            localURL: nil,
            sourceKind: .youtube
        )
    }

    @Test("isLocallyPlayable accepts local and downloaded file URLs and rejects online-only songs")
    @MainActor
    func isLocallyPlayableClassification() {
        let local = Self.makeLocalSong()
        let downloaded = Song(
            videoId: "dl-1",
            title: "Downloaded Track",
            artist: "Artist",
            localURL: URL(fileURLWithPath: "/tmp/dl-1.m4a"),
            sourceKind: .download
        )
        let online = Self.makeOnlineSong()

        #expect(ReChordPlayerEngine.isLocallyPlayable(local))
        #expect(ReChordPlayerEngine.isLocallyPlayable(downloaded))
        #expect(!ReChordPlayerEngine.isLocallyPlayable(online))
    }

    @Test("Switching to Local Only blocks online playCollection, playNext, and addToQueue")
    @MainActor
    func localOnlyBlocksOnlinePlaybackAndQueuing() {
        let suite = "rechord.test.localonly.block.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        settings.appMode = .localOnly
        let engine = ReChordPlayerEngine(settings: settings)

        let online1 = Self.makeOnlineSong(id: "yt-1")
        let online2 = Self.makeOnlineSong(id: "yt-2")
        engine.playCollection([online1, online2], startIndex: 0)
        #expect(engine.queue.items.isEmpty)
        #expect(engine.currentSong == nil)
        #expect(!engine.isPlaying)

        engine.playNext(online1)
        engine.addToQueue(online2)
        #expect(engine.queue.items.isEmpty)

        // Adding a local file song is still permitted in Local Only mode
        let local = Self.makeLocalSong(id: "loc-ok")
        engine.addToQueue(local)
        #expect(engine.queue.items.count == 1)
        #expect(engine.queue.items.first?.videoId == "loc-ok")
    }

    @Test("purgeOnlineTracksForLocalOnlyMode empties online-only queue and settles paused on surviving local track")
    @MainActor
    func purgeOnlineTracksBehavior() {
        let suite = "rechord.test.localonly.purge.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        settings.appMode = .onlineAndLocal
        let engine = ReChordPlayerEngine(settings: settings)

        let online1 = Self.makeOnlineSong(id: "yt-a")
        let local1 = Self.makeLocalSong(id: "loc-b")
        let online2 = Self.makeOnlineSong(id: "yt-c")

        // Seed mixed queue without invoking network resolvers (playNext/addToQueue mutate queue directly)
        engine.addToQueue(online1)
        engine.addToQueue(local1)
        engine.addToQueue(online2)
        #expect(engine.queue.items.count == 3)

        // Switch to Local Only & purge: online items removed, surviving local track remains paused (never auto-started)
        settings.appMode = .localOnly
        engine.purgeOnlineTracksForLocalOnlyMode()

        #expect(engine.queue.items.count == 1)
        #expect(engine.queue.items.first?.videoId == "loc-b")
        #expect(!engine.isPlaying)

        // Now test all-online queue purge -> clears queue completely
        let suite2 = "rechord.test.localonly.purge2.\(UUID().uuidString)"
        let defaults2 = UserDefaults(suiteName: suite2)!
        defer { defaults2.removePersistentDomain(forName: suite2) }
        let settings2 = AppSettings(defaults: defaults2)
        settings2.appMode = .onlineAndLocal
        let engine2 = ReChordPlayerEngine(settings: settings2)
        engine2.addToQueue(online1)
        engine2.addToQueue(online2)
        settings2.appMode = .localOnly
        engine2.purgeOnlineTracksForLocalOnlyMode()

        #expect(engine2.queue.items.isEmpty)
        #expect(engine2.currentSong == nil)
        #expect(!engine2.isPlaying)
    }

    @Test("purgeOnlineTracksForLocalOnlyMode unconditionally stops active playback even for a local track")
    @MainActor
    func purgeStopsActiveLocalPlaybackUnconditionally() {
        let suite = "rechord.test.localonly.stopall.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        settings.appMode = .onlineAndLocal
        let engine = ReChordPlayerEngine(settings: settings, deferAudioSetup: true)

        let local1 = Self.makeLocalSong(id: "loc-active")
        engine.addToQueue(local1)
        engine.wantsPlayback = true
        engine.isPlaying = true
        engine.isBuffering = true
        engine.lastError = "Stale stream error"

        settings.appMode = .localOnly
        engine.purgeOnlineTracksForLocalOnlyMode()

        #expect(!engine.isPlaying)
        #expect(!engine.wantsPlayback)
        #expect(!engine.isBuffering)
        #expect(engine.lastError == nil)
        #expect(engine.queue.items.map(\.videoId) == ["loc-active"])
    }

    @Test("AudioSessionSupervisor, RemoteStreamPlayer, and ReChordPlayerEngine deallocate cleanly without retain cycles")
    @MainActor
    func audioComponentsDeallocateWithoutLeaks() {
        let suite = "rechord.test.dealloc.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        weak var weakSupervisor: AudioSessionSupervisor?
        weak var weakRemotePlayer: RemoteStreamPlayer?
        weak var weakEngine: ReChordPlayerEngine?

        do {
            let supervisor = AudioSessionSupervisor()
            let remote = RemoteStreamPlayer()
            let settings = AppSettings(defaults: defaults)
            let engine = ReChordPlayerEngine(settings: settings)
            weakSupervisor = supervisor
            weakRemotePlayer = remote
            weakEngine = engine
            _ = (supervisor, remote, engine)
        }

        #expect(weakSupervisor == nil)
        #expect(weakRemotePlayer == nil)
        #expect(weakEngine == nil)
    }

    @Test("ReChordPlayerEngine deferred audio bootstrap refreshes route off-main and deallocates cleanly")
    @MainActor
    func deferredAudioBootstrapAndLeakCheck() async {
        let suite = "rechord.test.deferred.boot.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        weak var weakEngine: ReChordPlayerEngine?
        do {
            let settings = AppSettings(defaults: defaults)
            let engine = ReChordPlayerEngine(settings: settings, deferAudioSetup: true)
            weakEngine = engine
            await engine.bootstrapAudioSystemAsync()
            // Idempotent repeat call must remain safe.
            await engine.bootstrapAudioSystemAsync()
            #expect(engine.currentRouteSnapshot.hardwareSampleRateHz > 0)
            #expect(engine.currentRouteSnapshot.outputChannels >= 1)
        }
        #expect(weakEngine == nil)
    }
}
