// ReChordNetwork — ListenBrainz Scrobbling Outbox, Primary-Artist Extraction & Token Validation.
// Aligned 1:1 with Android ListenBrainzManager.kt & PrimaryArtist.kt.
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
    public let startMs: Int64?
    public let endMs: Int64?
    public var retryCount: Int
    public var nextRetryAtEpochSeconds: Int64?

    public init(
        id: String = UUID().uuidString,
        artist: String,
        track: String,
        album: String? = nil,
        durationSeconds: Int? = nil,
        listenedAtSeconds: Int64,
        startMs: Int64? = nil,
        endMs: Int64? = nil,
        retryCount: Int = 0,
        nextRetryAtEpochSeconds: Int64? = nil
    ) {
        self.id = id
        self.artist = artist
        self.track = track
        self.album = album
        self.durationSeconds = durationSeconds
        self.listenedAtSeconds = listenedAtSeconds
        self.startMs = startMs
        self.endMs = endMs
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

public enum ListenBrainzTokenValidation: Sendable, Equatable {
    case valid(username: String)
    case invalid
    case networkError(String)
}

public actor ListenBrainzClient {
    public static let shared = ListenBrainzClient()
    public static let submitEndpoint = URL(string: "https://api.listenbrainz.org/1/submit-listens")
    public static let validateEndpoint = URL(string: "https://api.listenbrainz.org/1/validate-token")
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

    // MARK: - Eligibility & Primary Artist Helpers (Android ListenBrainzManager.kt + PrimaryArtist.kt Parity)

    /// Returns the first credited artist when joint credits are separated by `,`, ` & `, or ` ＆ `.
    /// Preserves single artist names such as `"AC/DC"` intact.
    public nonisolated static func primaryArtist(from raw: String) -> String {
        let pattern = #"\s*,\s*|\s+&\s+|\s+＆\s+"#
        if let regex = try? NSRegularExpression(pattern: pattern),
           let match = regex.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
           let range = Range(match.range, in: raw) {
            let prefix = raw[..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            if !prefix.isEmpty {
                return prefix
            }
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? raw : trimmed
    }

    /// Official ListenBrainz submission rule matching Android `ListenBrainzManager.qualifiesAsListen`:
    /// counts if the track played to natural end, reached at least 4 minutes (240s),
    /// or played at least half of its duration.
    public nonisolated static func qualifiesAsListen(
        ended: Bool,
        playedMs: Int64,
        durationMs: Int64?
    ) -> Bool {
        if ended { return true }
        if playedMs <= 0 { return false }
        if playedMs >= 240_000 { return true }
        guard let durationMs, durationMs > 0 else { return false }
        let halfThreshold = (durationMs + 1) / 2
        return playedMs >= halfThreshold
    }

    /// Parses `"M:SS"` duration text into milliseconds, returning `0` if invalid.
    public nonisolated static func parseDurationMs(_ text: String?) -> Int64 {
        guard let text else { return 0 }
        let parts = text.split(separator: ":")
        guard parts.count == 2,
              let minutes = Int64(parts[0]),
              let seconds = Int64(parts[1]),
              minutes >= 0, seconds >= 0 else {
            return 0
        }
        return (minutes * 60 + seconds) * 1_000
    }

    // MARK: - Token Validation (`/1/validate-token`)

    /// Validates a ListenBrainz user token against `/1/validate-token` and returns the associated username.
    public func validateToken(_ rawToken: String) async -> ListenBrainzTokenValidation {
        let token = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return .invalid }
        guard let url = Self.validateEndpoint else { return .networkError("Invalid endpoint") }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("Token \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await session.data(for: req)
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            if status == 401 || status == 403 {
                return .invalid
            }
            guard (200...299).contains(status) else {
                return .networkError("HTTP \(status)")
            }
            return Self.parseValidationResponse(data)
        } catch {
            return .networkError(error.localizedDescription)
        }
    }

    public nonisolated static func parseValidationResponse(_ data: Data) -> ListenBrainzTokenValidation {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let valid = json["valid"] as? Bool else {
            return .networkError("Unexpected response from ListenBrainz")
        }
        guard valid else { return .invalid }
        let username = (json["user_name"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return .valid(username: username)
    }

    // MARK: - Payload Building & Submission

    /// Builds a standards-compliant ListenBrainz JSON submission body (`playing_now` or `single`).
    public nonisolated static func buildPayloadData(
        listenType: String,
        artist: String,
        track: String,
        album: String?,
        durationSeconds: Int?,
        listenedAtSeconds: Int64?,
        positionMs: Int64? = nil,
        startMs: Int64? = nil,
        endMs: Int64? = nil
    ) throws -> Data {
        var additional: [String: Any] = [
            "submission_client": "ReChord",
            "submission_client_version": "1.0.0-ios",
        ]
        if let dur = durationSeconds, dur > 0 {
            additional["duration_ms"] = dur * 1000
        }
        if let positionMs, positionMs >= 0 {
            additional["position_ms"] = positionMs
        }
        if let startMs, startMs > 0 {
            additional["start_ms"] = startMs
        }
        if let endMs, endMs > 0 {
            additional["end_ms"] = endMs
        }
        var meta: [String: Any] = [
            "artist_name": artist,
            "track_name": track,
            "additional_info": additional,
        ]
        if let album, !album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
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

    public func submitPlayingNow(
        song: Song,
        positionMs: Int64 = 0,
        durationMsOverride: Int64? = nil,
        primaryArtistOnly: Bool = false
    ) async -> Bool {
        let token = savedToken()
        guard !token.isEmpty else { return false }
        let durSeconds: Int? = {
            if let override = durationMsOverride, override > 0 {
                return ReChordSafeMath.safeRoundedInt(Double(override) / 1000.0, min: 1, max: 86_400)
            }
            return song.durationSeconds.flatMap {
                ($0.isFinite && $0 > 0) ? ReChordSafeMath.safeRoundedInt($0, min: 1, max: 86_400) : nil
            }
        }()
        let artist = primaryArtistOnly ? Self.primaryArtist(from: song.artist) : song.artist
        guard let body = try? Self.buildPayloadData(
            listenType: "playing_now",
            artist: artist,
            track: song.title,
            album: song.albumName,
            durationSeconds: durSeconds,
            listenedAtSeconds: nil,
            positionMs: max(0, positionMs)
        ) else {
            return false
        }
        let status = await post(token: token, body: body)
        return (200...299).contains(status)
    }

    public func enqueueAndSubmit(
        song: Song,
        startedAt: Date,
        endedAt: Date = Date(),
        durationMsOverride: Int64? = nil,
        primaryArtistOnly: Bool = false
    ) async -> ScrobbleSubmissionOutcome {
        let safeDur: Int? = {
            if let override = durationMsOverride, override > 0 {
                return ReChordSafeMath.safeRoundedInt(Double(override) / 1000.0, min: 1, max: 86_400)
            }
            return song.durationSeconds.flatMap {
                ($0.isFinite && $0 > 0) ? ReChordSafeMath.safeRoundedInt($0, min: 1, max: 86_400) : nil
            }
        }()
        let startedEpoch = ReChordSafeMath.safeInt64(startedAt.timeIntervalSince1970, min: 0, max: Int64.max, default: 0)
        let startMs = ReChordSafeMath.safeInt64(startedAt.timeIntervalSince1970 * 1000.0, min: 0, max: Int64.max, default: 0)
        let endMs = ReChordSafeMath.safeInt64(endedAt.timeIntervalSince1970 * 1000.0, min: 0, max: Int64.max, default: 0)
        let artist = primaryArtistOnly ? Self.primaryArtist(from: song.artist) : song.artist
        let entry = PendingScrobble(
            artist: artist,
            track: song.title,
            album: song.albumName,
            durationSeconds: safeDur,
            listenedAtSeconds: startedEpoch,
            startMs: startMs,
            endMs: endMs
        )
        let outcome = await submitSingle(entry)
        if case .retryableFailure = outcome {
            outbox.append(entry)
            if outbox.count > 500 {
                outbox.removeFirst(outbox.count - 500)
            }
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
            case .retryableFailure(let code):
                let nextRetryCount = outbox[idx].retryCount + 1
                if nextRetryCount >= 8 {
                    outbox.remove(at: idx)
                } else {
                    let backoffSeconds = min(Int64(3600), Int64(1 << min(nextRetryCount, 10)) * 15)
                    let retryNow = ReChordSafeMath.safeInt64(Date().timeIntervalSince1970, min: 0, max: Int64.max, default: 0)
                    outbox[idx].retryCount = nextRetryCount
                    outbox[idx].nextRetryAtEpochSeconds = ReChordSafeMath.saturatingAdd(retryNow, backoffSeconds)
                }
                if code == 429 || code < 0 {
                    break flushLoop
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
            listenedAtSeconds: item.listenedAtSeconds,
            startMs: item.startMs,
            endMs: item.endMs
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
