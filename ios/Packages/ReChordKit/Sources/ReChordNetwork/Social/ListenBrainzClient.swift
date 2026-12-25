// ReChordNetwork — ListenBrainz Scrobbling Outbox & Listen Together WebSocket + ServerClock sync.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import CryptoKit
import Foundation
import Observation
import ReChordCore
import Synchronization

// MARK: - ListenBrainz Scrobbling + Durable Retry Outbox

public struct PendingScrobble: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let artist: String
    public let track: String
    public let album: String?
    public let durationSeconds: Int?
    public let listenedAtSeconds: Int64
    public var retryCount: Int
    public var nextRetryAtEpochSeconds: Int64?

    public init(
        id: String = UUID().uuidString,
        artist: String,
        track: String,
        album: String? = nil,
        durationSeconds: Int? = nil,
        listenedAtSeconds: Int64,
        retryCount: Int = 0,
        nextRetryAtEpochSeconds: Int64? = nil
    ) {
        self.id = id
        self.artist = artist
        self.track = track
        self.album = album
        self.durationSeconds = durationSeconds
        self.listenedAtSeconds = listenedAtSeconds
        self.retryCount = retryCount
        self.nextRetryAtEpochSeconds = nextRetryAtEpochSeconds
    }
}

public enum ScrobbleSubmissionOutcome: Sendable, Equatable {
    case accepted
    case unauthorized
    case retryableFailure(Int)
    case permanentFailure(Int)

    public static func classify(httpStatus: Int) -> ScrobbleSubmissionOutcome {
        switch httpStatus {
        case 200...299: return .accepted
        case 401, 403: return .unauthorized
        case 429, 500...599, -1: return .retryableFailure(httpStatus)
        default: return .permanentFailure(httpStatus)
        }
    }
}

public actor ListenBrainzClient {
    public static let shared = ListenBrainzClient()
    public static let submitEndpoint = URL(string: "https://api.listenbrainz.org/1/submit-listens")
    private static let tokenKeychainAccount = "rechord.listenbrainz.token"
    private static let minListenTimestamp: Int64 = 1_033_430_400

    private let session: URLSession
    private let keychain: KeychainStore
    private let outboxURL: URL
    private var outbox: [PendingScrobble] = []
    private var isFlushing = false
    private var writesLocked = false

    public init(
        session: URLSession? = nil,
        outboxURL: URL? = nil,
        keychainService: String = "com.rechord.app.keychain"
    ) {
        self.keychain = KeychainStore(service: keychainService)
        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.httpShouldSetCookies = false
            cfg.httpCookieStorage = nil
            cfg.urlCache = nil
            cfg.timeoutIntervalForRequest = 10
            cfg.timeoutIntervalForResource = 20
            self.session = URLSession(configuration: cfg)
        }
        if let outboxURL {
            self.outboxURL = outboxURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            let dir = appSupport.appendingPathComponent("ReChord/Scrobble", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            self.outboxURL = dir.appendingPathComponent("listenbrainz_outbox.json")
        }
        if FileManager.default.fileExists(atPath: self.outboxURL.path) {
            if let data = try? Data(contentsOf: self.outboxURL) {
                switch ReChordPersistenceCodable.decodeLossyArray(PendingScrobble.self, from: data) {
                case .empty:
                    self.outbox = []
                case .loaded(let decoded, let dropped):
                    if dropped > 0 {
                        ReChordPersistenceCodable.quarantineCorruptFile(at: self.outboxURL)
                    }
                    self.outbox = decoded
                case .corrupt:
                    ReChordPersistenceCodable.quarantineCorruptFile(at: self.outboxURL)
                    self.writesLocked = true
                    self.outbox = []
                }
            } else {
                ReChordPersistenceCodable.quarantineCorruptFile(at: self.outboxURL)
                self.writesLocked = true
            }
        }
    }

    public func isOutboxWriteLocked() -> Bool { writesLocked }

    public func savedToken() -> String {
        (try? keychain.string(forAccount: Self.tokenKeychainAccount)) ?? ""
    }

    public func hasSavedToken() -> Bool {
        !savedToken().isEmpty
    }

    public func setToken(_ token: String?) {
        let trimmed = token?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            try? keychain.remove(account: Self.tokenKeychainAccount)
        } else {
            try? keychain.setString(trimmed, forAccount: Self.tokenKeychainAccount)
        }
    }

    public func pendingCount() -> Int { outbox.count }

    /// Builds a standards-compliant ListenBrainz JSON submission body (`playing_now` or `single`).
    public static func buildPayloadData(
        listenType: String,
        artist: String,
        track: String,
        album: String?,
        durationSeconds: Int?,
        listenedAtSeconds: Int64?
    ) throws -> Data {
        var additional: [String: Any] = [
            "submission_client": "ReChord",
            "submission_client_version": "1.0.0-ios",
        ]
        if let dur = durationSeconds, dur > 0 {
            additional["duration_ms"] = dur * 1000
        }
        var meta: [String: Any] = [
            "artist_name": artist,
            "track_name": track,
            "additional_info": additional,
        ]
        if let album, !album.isEmpty {
            meta["release_name"] = album
        }
        var item: [String: Any] = ["track_metadata": meta]
        if let ts = listenedAtSeconds {
            let safeTs = ts >= minListenTimestamp ? ts : Int64(Date().timeIntervalSince1970)
            item["listened_at"] = safeTs
        }
        let root: [String: Any] = [
            "listen_type": listenType,
            "payload": [item],
        ]
        return try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys])
    }

    public func submitPlayingNow(song: Song) async -> Bool {
        let token = savedToken()
        guard !token.isEmpty else { return false }
        let dur = song.durationSeconds.flatMap {
            ($0.isFinite && $0 > 0) ? ReChordSafeMath.safeRoundedInt($0, min: 1, max: 86_400) : nil
        }
        guard let body = try? Self.buildPayloadData(
            listenType: "playing_now",
            artist: song.artist,
            track: song.title,
            album: song.albumName,
            durationSeconds: dur,
            listenedAtSeconds: nil
        ) else {
            return false
        }
        let status = await post(token: token, body: body)
        return (200...299).contains(status)
    }

    public func enqueueAndSubmit(song: Song, startedAt: Date) async -> ScrobbleSubmissionOutcome {
        let safeDur = song.durationSeconds.flatMap {
            ($0.isFinite && $0 > 0) ? ReChordSafeMath.safeRoundedInt($0, min: 1, max: 86_400) : nil
        }
        let startedEpoch = ReChordSafeMath.safeInt64(startedAt.timeIntervalSince1970, min: 0, max: Int64.max, default: 0)
        let entry = PendingScrobble(
            artist: song.artist,
            track: song.title,
            album: song.albumName,
            durationSeconds: safeDur,
            listenedAtSeconds: startedEpoch
        )
        let outcome = await submitSingle(entry)
        if case .retryableFailure = outcome {
            outbox.append(entry)
            saveOutbox()
        }
        return outcome
    }

    public func flushOutbox(ignoreBackoff: Bool = false) async -> Int {
        guard !isFlushing, !outbox.isEmpty else { return 0 }
        isFlushing = true
        defer { isFlushing = false }

        let snapshot = outbox
        var delivered = 0
        flushLoop: for item in snapshot {
            let nowEpoch = ReChordSafeMath.safeInt64(Date().timeIntervalSince1970, min: 0, max: Int64.max, default: 0)
            if !ignoreBackoff, let nextRetry = item.nextRetryAtEpochSeconds, nextRetry > nowEpoch {
                continue
            }
            let outcome = await submitSingle(item)
            guard let idx = outbox.firstIndex(where: { $0.id == item.id }) else {
                continue
            }
            switch outcome {
            case .accepted:
                outbox.remove(at: idx)
                delivered += 1
            case .unauthorized:
                break flushLoop
            case .retryableFailure:
                let nextRetryCount = outbox[idx].retryCount + 1
                if nextRetryCount >= 8 {
                    outbox.remove(at: idx)
                } else {
                    let backoffSeconds = min(Int64(3600), Int64(1 << min(nextRetryCount, 10)) * 15)
                    let retryNow = ReChordSafeMath.safeInt64(Date().timeIntervalSince1970, min: 0, max: Int64.max, default: 0)
                    outbox[idx].retryCount = nextRetryCount
                    outbox[idx].nextRetryAtEpochSeconds = ReChordSafeMath.saturatingAdd(retryNow, backoffSeconds)
                }
            case .permanentFailure:
                outbox.remove(at: idx)
            }
        }
        saveOutbox()
        return delivered
    }

    private func submitSingle(_ item: PendingScrobble) async -> ScrobbleSubmissionOutcome {
        let token = savedToken()
        guard !token.isEmpty else { return .unauthorized }
        guard let body = try? Self.buildPayloadData(
            listenType: "single",
            artist: item.artist,
            track: item.track,
            album: item.album,
            durationSeconds: item.durationSeconds,
            listenedAtSeconds: item.listenedAtSeconds
        ) else {
            return .permanentFailure(400)
        }
        let status = await post(token: token, body: body)
        return ScrobbleSubmissionOutcome.classify(httpStatus: status)
    }

    private func post(token: String, body: Data) async -> Int {
        guard let url = Self.submitEndpoint else { return -1 }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("Token \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = body
        do {
            let (_, response) = try await session.data(for: req)
            return (response as? HTTPURLResponse)?.statusCode ?? -1
        } catch {
            return -1
        }
    }

    private func saveOutbox() {
        guard !writesLocked else { return }
        guard let data = try? JSONEncoder().encode(outbox) else { return }
        try? data.write(to: outboxURL, options: .atomic)
    }
}
