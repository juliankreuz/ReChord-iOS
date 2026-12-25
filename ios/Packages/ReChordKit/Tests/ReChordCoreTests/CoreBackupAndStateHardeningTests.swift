// ReChordCoreTests — Wave 2 regression tests for persistence corruption quarantine/write-locks,
// lossy array decoding with heterogeneous elements, backup merge & clamping, queue shuffle/move
// invariants, download path template safety, USB DAC fidelity gating, ADPCM non-lossless, and TTML edge cases.

import Foundation
import Testing
@testable import ReChordCore

@Suite("Wave 2 Core State, Backup & Persistence Hardening")
struct Wave2CoreHardeningTests {

    @Test("Song decodes legacy JSON missing isVideoOrigin without failing")
    func legacySongDecode() throws {
        let legacyJSON = """
        {
          "videoId": "abc12345678",
          "title": "Legacy Track",
          "artist": "Legacy Artist",
          "artists": [],
          "sourceKind": "youtube"
        }
        """
        let decoded = try JSONDecoder().decode(Song.self, from: Data(legacyJSON.utf8))
        #expect(decoded.videoId == "abc12345678")
        #expect(decoded.isVideoOrigin == false)
    }

    @Test("Lossy array decoding skips null, primitive, and nested array elements without failing")
    func lossyArraySkipsHeterogeneousElements() {
        struct Item: Codable, Equatable { let id: String }
        let mixedJSON = """
        [
          {"id": "first"},
          null,
          123,
          "bad",
          ["nested"],
          {"wrong": true},
          {"id": "second"}
        ]
        """
        let result = ReChordPersistenceCodable.decodeLossyArray(Item.self, from: Data(mixedJSON.utf8))
        if case .loaded(let items, let dropped) = result {
            #expect(items == [Item(id: "first"), Item(id: "second")])
            #expect(dropped == 5)
        } else {
            Issue.record("Expected .loaded from heterogeneous JSON array, got \(result)")
        }
    }

    @Test("Corrupted JSON stores quarantine bad files/blobs and write-lock instead of wiping user data")
    @MainActor
    func corruptStoresQuarantineAndWriteLock() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord_w2_corrupt_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. ListeningStatsStore corrupt file
        let statsURL = dir.appendingPathComponent("stats.json")
        let garbage = Data("{not valid json!!!".utf8)
        try garbage.write(to: statsURL)

        let statsStore = ListeningStatsStore(storageURL: statsURL)
        #expect(statsStore.isStatsWriteLocked == true)
        // Recording a play must NOT overwrite the corrupted file on disk
        statsStore.recordPlay(song: Song(videoId: "v1", title: "T", artist: "A"), listenedSeconds: 120)
        #expect(try Data(contentsOf: statsURL) == garbage)
        let siblings = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(siblings.contains(where: { $0.hasPrefix("stats.corrupt-") }))

        // 2. ImportedPlaylistStore corrupt file
        let playlistsURL = dir.appendingPathComponent("imported_playlists.json")
        try garbage.write(to: playlistsURL)
        let playlistStore = ImportedPlaylistStore(storageURL: playlistsURL)
        #expect(playlistStore.isWriteLocked == true)
        _ = playlistStore.savePlaylist(title: "New", songs: [])
        #expect(try Data(contentsOf: playlistsURL) == garbage)

        // 3. SearchHistoryStore corrupt UserDefaults blob
        let suite = "com.rechord.tests.w2.corrupt.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(garbage, forKey: "rechord.search.history.v1")

        let historyStore = SearchHistoryStore(defaults: defaults, storageKey: "rechord.search.history.v1")
        #expect(historyStore.isWriteLocked == true)
        historyStore.recordQuery("hello")
        #expect(defaults.data(forKey: "rechord.search.history.v1") == garbage)
        #expect(defaults.data(forKey: "rechord.search.history.v1.corruptBackup") == garbage)
        // Explicit user clearAll unlocks writes
        historyStore.clearAll()
        #expect(historyStore.isWriteLocked == false)

        // 4. AppSettings corrupt pinned playlists blob
        let pinnedKey = "rechord.library.pinnedPlaylistIds"
        defaults.set(garbage, forKey: pinnedKey)
        let settings = AppSettings(defaults: defaults)
        #expect(settings.corruptedKeys.contains(pinnedKey))
        settings.togglePinnedPlaylist("pl_1")
        #expect(defaults.data(forKey: pinnedKey) == garbage)
    }

    @Test("ImportedPlaylistStore preserves renames made before deferred disk hydration completes")
    @MainActor
    func importedPlaylistPreHydrationRename() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord_w2_pl_rename_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let url = dir.appendingPathComponent("imported.json")
        let seedStore = ImportedPlaylistStore(storageURL: url)
        let saved = seedStore.savePlaylist(title: "Old Name", songs: [Song(videoId: "s1", title: "Song", artist: "Artist")])

        let deferred = ImportedPlaylistStore(storageURL: url, deferDiskLoad: true)
        deferred.renamePlaylist(id: saved.id, title: "Renamed Before Load")
        await deferred.hydrateFromDiskIfNeeded()

        #expect(deferred.playlists.first(where: { $0.id == saved.id })?.title == "Renamed Before Load")
    }

    @Test("ReChordBackupCodec defaults to merging listening stats, round-trips eqBandsDb, and clamps malicious settings")
    @MainActor
    func backupMergeRoundTripAndClamping() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord_w2_backup_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let srcSuite = "com.rechord.tests.w2.bk.src.\(UUID().uuidString)"
        let dstSuite = "com.rechord.tests.w2.bk.dst.\(UUID().uuidString)"
        let srcDefaults = try #require(UserDefaults(suiteName: srcSuite))
        let dstDefaults = try #require(UserDefaults(suiteName: dstSuite))
        defer {
            srcDefaults.removePersistentDomain(forName: srcSuite)
            dstDefaults.removePersistentDomain(forName: dstSuite)
        }

        let srcSettings = AppSettings(defaults: srcDefaults)
        srcSettings.eqBandsDb = [3.5, 2.0, 0.0, -1.5, -3.0, 1.0, 2.5, 4.0, 1.5, 0.5, -0.5, 2.0]
        let srcStats = ListeningStatsStore(storageURL: dir.appendingPathComponent("src.json"))
        srcStats.recordPlay(song: Song(videoId: "src1", title: "Src Song", artist: "Src Artist"), listenedSeconds: 180)

        var snapshot = ReChordBackupCodec.exportSnapshot(settings: srcSettings, stats: srcStats)
        // Tamper with settings values to test clamping & malicious DNS rejection
        var tampered = snapshot.settings
        tampered["crossfadeSeconds"] = .float(999.0)
        tampered["eqPreampDb"] = .float(-99.0)
        tampered["eqBalance"] = .float(5.0)
        tampered["eqToneX"] = .int(99)
        tampered["localMinDurationSeconds"] = .int(999_999)
        tampered["maxArtworkCacheMb"] = .int(999_999)
        tampered["secureDnsMode"] = .string(SecureDnsMode.custom.rawValue)
        tampered["secureDnsCustomUrl"] = .string("http://127.0.0.1/evil")
        snapshot = ReChordBackupFile(
            app: snapshot.app,
            version: snapshot.version,
            versionName: snapshot.versionName,
            exportedAt: snapshot.exportedAt,
            settings: tampered,
            listening: snapshot.listening
        )

        let dstSettings = AppSettings(defaults: dstDefaults)
        let dstStats = ListeningStatsStore(storageURL: dir.appendingPathComponent("dst.json"))
        dstStats.recordPlay(song: Song(videoId: "dst1", title: "Existing Local Song", artist: "Local Artist"), listenedSeconds: 200)

        // Default mode is `.merge`: existing listening history must NOT be wiped
        _ = ReChordBackupCodec.apply(snapshot, to: dstSettings, stats: dstStats)

        let allTrackedIds = Set(dstStats.buckets.flatMap { $0.tracks.keys })
        #expect(allTrackedIds.contains("src1"))
        #expect(allTrackedIds.contains("dst1"))

        // eqBandsDb round-tripped at manual 12-band layout
        #expect(dstSettings.eqBandsDb.count == EqLayout.manualCount)
        #expect(abs(dstSettings.eqBandsDb[0] - 3.5) < 0.01)

        // Clamped & safe values
        #expect(dstSettings.crossfadeSeconds == 12.0)
        #expect(dstSettings.eqPreampDb == -12.0)
        #expect(dstSettings.eqBalance == 1.0)
        #expect(dstSettings.eqToneX == 5)
        #expect(dstSettings.localMinDurationSeconds == 600)
        #expect(dstSettings.maxArtworkCacheMb == 2048)
        // Malicious custom DNS fell back to .off
        #expect(dstSettings.secureDnsMode == .off)
    }

    @Test("QueueEngine shuffle-off from non-context track does not duplicate played context tracks, and move handles nil queueEntryId")
    func queueEngineShuffleAndMoveInvariants() {
        let c1 = Song(videoId: "c1", title: "C1", artist: "A")
        let c2 = Song(videoId: "c2", title: "C2", artist: "A")
        let c3 = Song(videoId: "c3", title: "C3", artist: "A")
        let userNext = Song(videoId: "u1", title: "U1", artist: "B")

        var state = QueueEngine.startContext(songs: [c1, c2, c3], startIndex: 0)
        state = QueueEngine.playNext(userNext, in: state)
        state = QueueEngine.toggleShuffle(in: state)
        // Advance onto the Play Next (`.userQueue`) track
        state.currentIndex = state.nextIndex(manual: true)
        #expect(state.currentSong?.videoId == "u1")

        // Turn shuffle OFF while current track is non-`.context`
        state = QueueEngine.toggleShuffle(in: state)
        let videoIds = state.items.map(\.videoId)
        #expect(Set(videoIds).count == videoIds.count)
        #expect(state.currentSong?.videoId == "u1")

        // Test move when items have nil queueEntryId
        let s1 = Song(videoId: "dup", title: "S1", artist: "A", queueEntryId: nil)
        let s2 = Song(videoId: "dup", title: "S2", artist: "A", queueEntryId: nil)
        let s3 = Song(videoId: "other", title: "S3", artist: "A", queueEntryId: nil)
        let rawState = QueueState(items: [s1, s2, s3], currentIndex: 1)
        let moved = QueueEngine.move(from: 0, to: 2, in: rawState)
        #expect(moved.currentIndex == 0)
        #expect(moved.currentSong?.title == "S2")
    }

    @Test("DownloadPathTemplate sanitizes extensions and bounds nextAvailableName collisions")
    func downloadPathTemplateSafety() {
        let meta = DownloadPathTemplate.Metadata(title: "Track", artist: "Artist")
        let rendered = DownloadPathTemplate.render(
            template: "{title}",
            metadata: meta,
            extension: "../../evil.exe\0"
        )
        #expect(!rendered.fileName.contains(".."))
        #expect(!rendered.fileName.contains("/"))
        #expect(!rendered.fileName.contains("\0"))

        // Always-exists predicate must terminate quickly with UUID fallback instead of spinning forever
        let fallback = DownloadPathTemplate.nextAvailableName("song.flac") { _ in true }
        #expect(fallback.hasPrefix("song ("))
        #expect(fallback.hasSuffix(").flac"))
    }

    @Test("AudioFidelity preserves 100/100 score for non-muted volume, flags MQA unity-volume warning, and classifies ADPCM as non-lossless")
    func audioFidelityAndAdpcmClassification() {
        // v1.32.4 parity (#135): non-muted volume below 100% no longer penalizes Bit-Perfect score,
        // while keeping softwareVolumeAttenuated diagnostic flag true for Audio Pipeline UI.
        let appScaled = AudioFidelity.Inputs(
            routeKind: .usbDAC,
            outputPortName: "USB DAC",
            sourceSampleRateHz: 96_000,
            outputSampleRateHz: 96_000,
            sourceBitDepth: 24,
            outputBitDepth: 24,
            dspBypassed: true,
            systemOutputVolume: 1.0,
            inAppSoftwareVolume: 0.7,
            purePathRequested: false
        )
        let assessment = AudioFidelity.assess(appScaled)
        #expect(assessment.score == 100)
        #expect(assessment.isBitPerfectCandidate == true)
        #expect(assessment.softwareVolumeAttenuated == true)
        #expect(assessment.deductions.isEmpty)

        // MQA on USB DAC below 100% keeps 100/100 score, sets mqaNeedsUnityVolume warning, and disables MQA passthrough.
        let mqaScaled = AudioFidelity.Inputs(
            routeKind: .usbDAC,
            outputPortName: "USB DAC",
            sourceSampleRateHz: 48_000,
            outputSampleRateHz: 48_000,
            sourceBitDepth: 24,
            outputBitDepth: 24,
            dspBypassed: true,
            systemOutputVolume: 0.7,
            purePathRequested: true,
            isMqa: true
        )
        let mqaAssessment = AudioFidelity.assess(mqaScaled)
        #expect(mqaAssessment.score == 100)
        #expect(mqaAssessment.isBitPerfectCandidate == true)
        #expect(mqaAssessment.isMqaPassthrough == false)
        #expect(mqaAssessment.mqaNeedsUnityVolume == true)
        #expect(mqaAssessment.deductions.isEmpty)

        // Muted output still deducts -100 -> score 0.
        let muted = AudioFidelity.assess(AudioFidelity.Inputs(
            routeKind: .usbDAC,
            outputPortName: "USB DAC",
            sourceSampleRateHz: 44_100,
            outputSampleRateHz: 44_100,
            sourceBitDepth: 16,
            outputBitDepth: 32,
            dspBypassed: true,
            systemOutputVolume: 0.0
        ))
        #expect(muted.score == 0)
        #expect(muted.verification == .modified)

        let adpcmSong = Song(videoId: "adpcm1", title: "ADPCM", artist: "A", codecName: "ADPCM")
        #expect(adpcmSong.isLossless == false)
        let adpcmFormat = PlaybackAudioFormat(
            codecName: "ADPCM",
            sourceSampleRateHz: 44_100,
            outputSampleRateHz: 44_100,
            sourceBitDepth: 16,
            routeKind: .usbDAC,
            outputPortName: "USB DAC"
        )
        #expect(adpcmFormat.isLossless == false)
    }

    @Test("TTML parser preserves untimed spans in mixed paragraphs and emits background-only paragraphs")
    func ttmlUntimedSpansAndBackgroundOnlyParagraphs() {
        let ttml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata">
          <body>
            <div>
              <p begin="00:00:01.000" end="00:00:04.000"><span>Untimed</span> <span begin="00:00:02.000" end="00:00:03.000">Timed</span></p>
              <p begin="00:00:05.000" end="00:00:08.000"><span ttm:role="x-bg">(Ooh yeah)</span></p>
              <p begin="00:00:09.000" end="00:00:12.000" ttm:role="x-bg">Background paragraph</p>
            </div>
          </body>
        </tt>
        """
        let lines = LyricsParser.parseTTML(ttml)
        #expect(lines.count == 3)
        #expect(lines[0].text.contains("Untimed"))
        #expect(lines[0].text.contains("Timed"))
        #expect(lines[1].text.contains("Ooh yeah"))
        #expect(lines[1].background == nil)
        #expect(lines[2].text.contains("Background paragraph"))
        #expect(lines[2].background == nil)
    }
}
