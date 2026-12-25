import Foundation
import Testing
@testable import ReChordCore
@testable import ReChordNetwork

@Suite("Phase 5 Social, Replay Stats, ServerClock & Backup v1")
struct Phase5Tests {

    @Test("ReChordBackupCodec v1 round-trips typed settings + Replay listening buckets and rejects future schema versions")
    func backupV1RoundTripAndValidation() throws {
        let bucket = ListeningMonthBucket(
            monthKey: "2026-12",
            totalPlays: 12,
            totalSeconds: 2_400,
            tracks: [
                "vid1": ListeningEntry(videoId: "vid1", title: "Time", artist: "Pink Floyd", playCount: 4, totalSeconds: 1_200)
            ]
        )
        let original = ReChordBackupFile(
            versionName: "1.0.0-ios",
            exportedAt: "2026-12-20T00:00:00Z",
            settings: [
                "purePathBitPerfect": .bool(true),
                "eqToneX": .int(2),
                "nowPlayingSkin": .string("vinyl"),
            ],
            listening: [bucket]
        )
        let encoded = try ReChordBackupCodec.encode(original)
        let decoded = try ReChordBackupCodec.decode(encoded)
        #expect(decoded == original)
        #expect(decoded.settings["purePathBitPerfect"]?.boolValue == true)
        #expect(decoded.settings["eqToneX"]?.intValue == 2)
        #expect(decoded.settings["nowPlayingSkin"]?.stringValue == "vinyl")

        // Future schema version must be rejected cleanly
        let future = ReChordBackupFile(version: 99, settings: ["x": .bool(true)])
        let futureData = try ReChordBackupCodec.encode(future)
        #expect(throws: BackupError.unsupportedSchemaVersion(99)) {
            _ = try ReChordBackupCodec.decode(futureData)
        }
    }

    @Test("ListeningStatsStore aggregates Replay plays, minutes, top tracks, and top artists")
    @MainActor
    func listeningStatsReplayAggregation() throws {
        let tempFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord-stats-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempFile) }

        let store = ListeningStatsStore(storageURL: tempFile)
        let s1 = Song(videoId: "a1", title: "Track A", artist: "Artist One")
        let s2 = Song(videoId: "b2", title: "Track B", artist: "Artist Two")
        store.recordPlay(song: s1, listenedSeconds: 180)
        store.recordPlay(song: s1, listenedSeconds: 180)
        store.recordPlay(song: s2, listenedSeconds: 240)

        let summary = store.summary
        #expect(summary.totalPlays == 3)
        #expect(summary.totalMinutes == 10)
        #expect(summary.topTracks.first?.videoId == "a1")
        #expect(summary.topTracks.first?.playCount == 2)
        #expect(summary.topArtists.first?.artist == "Artist One")
    }

    @Test("ServerClock estimates RTT-compensated offset and projects playing vs paused party positions")
    func serverClockSyncAndProjection() {
        var clock = ServerClock()
        // Client sent at 1000ms, received at 1040ms (RTT 40ms, midpoint 1020ms), server was at 5020ms -> offset = +4000ms
        clock.recordSample(clientSendMs: 1_000, serverTimeMs: 5_020, clientReceiveMs: 1_040)
        #expect(abs(clock.bestRttMs - 40.0) < 0.01)
        #expect(abs(clock.offsetMs - 4_000.0) < 0.01)

        // Anchor: track at 10_000ms when server was at 5_000ms; client now is 2_000ms -> server is 6_000ms -> expected = 11_000ms
        let projectedPlaying = clock.expectedPositionMs(
            anchorPositionMs: 10_000,
            anchorServerTimeMs: 5_000,
            isPlaying: true,
            clientNowMs: 2_000
        )
        #expect(abs(projectedPlaying - 11_000.0) < 0.01)

        let projectedPaused = clock.expectedPositionMs(
            anchorPositionMs: 10_000,
            anchorServerTimeMs: 5_000,
            isPlaying: false,
            clientNowMs: 2_000
        )
        #expect(abs(projectedPaused - 10_000.0) < 0.01)
    }

    @Test("ListenBrainz payload builder formats playing_now & single JSON and classifies HTTP retry status codes")
    func listenBrainzPayloadAndRetryClassification() throws {
        let data = try ListenBrainzClient.buildPayloadData(
            listenType: "single",
            artist: "Daft Punk",
            track: "Giorgio by Moroder",
            album: "Random Access Memories",
            durationSeconds: 544,
            listenedAtSeconds: 1_700_000_000
        )
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["listen_type"] as? String == "single")
        let payload = try #require((json["payload"] as? [[String: Any]])?.first)
        #expect(payload["listened_at"] as? Int64 == 1_700_000_000)
        let meta = try #require(payload["track_metadata"] as? [String: Any])
        #expect(meta["artist_name"] as? String == "Daft Punk")
        #expect(meta["release_name"] as? String == "Random Access Memories")

        #expect(ScrobbleSubmissionOutcome.classify(httpStatus: 200) == .accepted)
        #expect(ScrobbleSubmissionOutcome.classify(httpStatus: 401) == .unauthorized)
        #expect(ScrobbleSubmissionOutcome.classify(httpStatus: 503) == .retryableFailure(503))
        #expect(ScrobbleSubmissionOutcome.classify(httpStatus: 400) == .permanentFailure(400))
    }

    @Test("ListenTogether URL validator normalizes https -> wss and rejects invalid URLs")
    @MainActor
    func listenTogetherURLValidation() {
        if case .valid(let url) = ListenTogetherStore.validateServerURL("https://party.rechord.app") {
            #expect(url.scheme == "wss")
        } else {
            Issue.record("Expected valid normalized wss URL")
        }
        if case .invalid = ListenTogetherStore.validateServerURL("wss://party.rechord.app?bad=1") {
            // Expected
        } else {
            Issue.record("Expected query URL to be rejected")
        }
    }
}
