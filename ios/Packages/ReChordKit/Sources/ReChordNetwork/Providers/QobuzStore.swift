import CryptoKit
import Foundation
import Observation
import ReChordCore

// MARK: - Observable Qobuz Account Store

@MainActor
@Observable
public final class QobuzStore {
    public static let shared = QobuzStore()

    public private(set) var isSignedIn: Bool = false
    public private(set) var userId: String?
    public private(set) var displayName: String = ""
    public private(set) var subscriptionLabel: String?
    public private(set) var canStream: Bool = false
    public private(set) var isVerifying: Bool = false
    public private(set) var errorMessage: String?

    public var preferredQuality: QobuzQualityTier {
        didSet {
            defaults.set(preferredQuality.optionValue, forKey: Keys.preferredQuality)
        }
    }

    private let defaults: UserDefaults
    private let keychain: KeychainStore
    private let client: QobuzClient
    private var sessionGeneration: UInt64 = 0

    private enum Keys {
        static let userId = "rechord.qobuz.userId"
        static let displayName = "rechord.qobuz.displayName"
        static let subscriptionLabel = "rechord.qobuz.subscriptionLabel"
        static let canStream = "rechord.qobuz.canStream"
        static let preferredQuality = "rechord.qobuz.preferredQuality"
    }

    public init(
        defaults: UserDefaults = .standard,
        keychain: KeychainStore = KeychainStore(),
        client: QobuzClient = .shared
    ) {
        self.defaults = defaults
        self.keychain = keychain
        self.client = client
        self.preferredQuality = QobuzQualityTier.fromOptionValue(defaults.string(forKey: Keys.preferredQuality))
        self.userId = defaults.string(forKey: Keys.userId)
        self.displayName = defaults.string(forKey: Keys.displayName) ?? ""
        self.subscriptionLabel = defaults.string(forKey: Keys.subscriptionLabel)
        self.canStream = defaults.bool(forKey: Keys.canStream)
        self.isSignedIn = QobuzClient.normalizeAuthToken(
            try? keychain.string(forAccount: QobuzClient.keychainAccountToken)
        ) != nil
    }

    public var hasActiveToken: Bool {
        QobuzClient.normalizeAuthToken(
            try? keychain.string(forAccount: QobuzClient.keychainAccountToken)
        ) != nil
    }

    public var savedCustomAppId: String {
        (try? keychain.string(forAccount: QobuzClient.keychainAccountCustomAppId)) ?? ""
    }

    public var savedCustomAppSecret: String {
        (try? keychain.string(forAccount: QobuzClient.keychainAccountCustomAppSecret)) ?? ""
    }

    /// Signs in using a captured WebView or pasted `user_auth_token`, verifying subscription entitlement.
    public func signIn(
        userAuthToken rawToken: String,
        customAppId: String? = nil,
        customAppSecret: String? = nil,
        userId hintUserId: String? = nil,
        hintAppId: String? = nil
    ) async -> Result<QobuzUser, Error> {
        guard let cleanToken = QobuzClient.normalizeAuthToken(rawToken) else {
            let err = QobuzError.invalidAuthToken
            errorMessage = err.localizedDescription
            return .failure(err)
        }
        sessionGeneration &+= 1
        let gen = sessionGeneration
        isVerifying = true
        errorMessage = nil
        defer {
            if sessionGeneration == gen {
                isVerifying = false
            }
        }

        do {
            let user = try await client.verifySession(
                userAuthToken: cleanToken,
                customAppId: customAppId,
                customAppSecret: customAppSecret,
                userId: hintUserId,
                hintAppId: hintAppId
            )
            guard sessionGeneration == gen else {
                return .failure(CancellationError())
            }
            try keychain.setString(cleanToken, forAccount: QobuzClient.keychainAccountToken)
            let manualId = customAppId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let manualSecret = customAppSecret?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !manualId.isEmpty && !manualSecret.isEmpty {
                try keychain.setString(manualId, forAccount: QobuzClient.keychainAccountCustomAppId)
                try keychain.setString(manualSecret, forAccount: QobuzClient.keychainAccountCustomAppSecret)
            } else {
                try? keychain.remove(account: QobuzClient.keychainAccountCustomAppId)
                try? keychain.remove(account: QobuzClient.keychainAccountCustomAppSecret)
            }
            applyProfile(user)
            isSignedIn = true
            await client.clearCaches()
            return .success(user)
        } catch is CancellationError {
            return .failure(CancellationError())
        } catch {
            if Task.isCancelled || (error as? URLError)?.code == .cancelled {
                return .failure(CancellationError())
            }
            if sessionGeneration == gen {
                errorMessage = error.localizedDescription
            }
            return .failure(error)
        }
    }

    /// Re-verifies the saved Qobuz session on demand without discarding valid state on transient errors.
    public func refreshSession() async {
        guard let token = QobuzClient.normalizeAuthToken(
            try? keychain.string(forAccount: QobuzClient.keychainAccountToken)
        ) else {
            isSignedIn = false
            return
        }
        sessionGeneration &+= 1
        let gen = sessionGeneration
        isVerifying = true
        defer {
            if sessionGeneration == gen {
                isVerifying = false
            }
        }
        let customId = savedCustomAppId
        let customSecret = savedCustomAppSecret
        do {
            let user = try await client.verifySession(
                userAuthToken: token,
                customAppId: customId.isEmpty ? nil : customId,
                customAppSecret: customSecret.isEmpty ? nil : customSecret,
                userId: userId
            )
            guard sessionGeneration == gen else { return }
            applyProfile(user)
            isSignedIn = true
            errorMessage = nil
        } catch is CancellationError {
            return
        } catch let err as QobuzError {
            guard sessionGeneration == gen else { return }
            if case .authExpired(let msg) = err {
                errorMessage = msg
                canStream = false
                defaults.set(false, forKey: Keys.canStream)
            } else {
                errorMessage = err.localizedDescription
            }
        } catch {
            if Task.isCancelled || (error as? URLError)?.code == .cancelled {
                return
            }
            guard sessionGeneration == gen else { return }
            errorMessage = error.localizedDescription
        }
    }

    public func signOut() {
        sessionGeneration &+= 1
        try? keychain.remove(account: QobuzClient.keychainAccountToken)
        try? keychain.remove(account: QobuzClient.keychainAccountAppId)
        try? keychain.remove(account: QobuzClient.keychainAccountAppSecret)
        try? keychain.remove(account: QobuzClient.keychainAccountCustomAppId)
        try? keychain.remove(account: QobuzClient.keychainAccountCustomAppSecret)
        defaults.removeObject(forKey: Keys.userId)
        defaults.removeObject(forKey: Keys.displayName)
        defaults.removeObject(forKey: Keys.subscriptionLabel)
        defaults.removeObject(forKey: Keys.canStream)
        isSignedIn = false
        isVerifying = false
        userId = nil
        displayName = ""
        subscriptionLabel = nil
        canStream = false
        errorMessage = nil
        Task { await client.clearCaches() }
    }

    /// Resolves a direct Qobuz stream for a `qobuz:<trackId>` track ID directly without searching.
    public func resolveTrackById(
        _ rawTrackId: String,
        requestedTier: QobuzQualityTier? = nil
    ) async -> ResolvedStream? {
        guard isSignedIn, canStream else { return nil }
        let trackId = rawTrackId.hasPrefix("qobuz:")
            ? String(rawTrackId.dropFirst("qobuz:".count))
            : rawTrackId
        guard !trackId.isEmpty else { return nil }
        let tier = requestedTier ?? preferredQuality
        let gen = sessionGeneration
        do {
            guard let fileUrl = try await client.getTrackFileUrl(
                trackId: trackId,
                requestedTier: tier
            ),
                  let streamURL = URL(string: fileUrl.url) else {
                return nil
            }
            return Self.makeResolvedStream(from: fileUrl, url: streamURL)
        } catch let err as QobuzError {
            if case .authExpired(let msg) = err, sessionGeneration == gen {
                errorMessage = msg
                canStream = false
                defaults.set(false, forKey: Keys.canStream)
            }
            return nil
        } catch {
            return nil
        }
    }

    private enum DirectResolveOutcome: Sendable {
        case resolved(ResolvedStream?)
        case authExpired(String)
    }

    /// Resolves a direct Qobuz stream for an arbitrary track (title/artist/album/duration/explicit).
    /// Returns `nil` silently when Qobuz is signed out, disabled, unsubscribed, or the track is unavailable.
    public func resolveDirectStream(
        for song: Song,
        qobuzEnabled: Bool,
        preferLossless: Bool,
        timeoutSeconds: UInt64 = 12
    ) async -> ResolvedStream? {
        guard qobuzEnabled, isSignedIn, canStream else { return nil }
        let query = [song.title, song.artist]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !query.isEmpty else { return nil }

        let requestedTier: QobuzQualityTier = preferLossless ? preferredQuality : .mp3_320
        let apiClient = self.client
        let title = song.title
        let artist = song.artist
        let albumName = song.albumName
        let durationSeconds = song.durationSeconds
        let isExplicit = song.isExplicit
        let gen = sessionGeneration

        let outcome = await withTaskGroup(of: DirectResolveOutcome.self) { group in
            group.addTask {
                do {
                    let candidates = try await apiClient.searchTracks(query: query, limit: 20)
                    guard let matched = QobuzClient.pickBestTrack(
                        candidates: candidates,
                        title: title,
                        artist: artist,
                        albumName: albumName,
                        durationSeconds: durationSeconds,
                        isExplicit: isExplicit
                    ) else {
                        return .resolved(nil)
                    }
                    guard let fileUrl = try await apiClient.getTrackFileUrl(
                        trackId: String(matched.id),
                        requestedTier: requestedTier
                    ),
                          let streamURL = URL(string: fileUrl.url) else {
                        return .resolved(nil)
                    }
                    return .resolved(Self.makeResolvedStream(
                        from: fileUrl,
                        url: streamURL,
                        artworkURL: matched.bestArtworkURL,
                        title: matched.fullTitle,
                        artist: matched.bestArtist
                    ))
                } catch let err as QobuzError {
                    if case .authExpired(let msg) = err {
                        return .authExpired(msg)
                    }
                    return .resolved(nil)
                } catch {
                    return .resolved(nil)
                }
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(timeoutSeconds))
                return .resolved(nil)
            }
            let first = await group.next() ?? .resolved(nil)
            group.cancelAll()
            return first
        }

        switch outcome {
        case .resolved(let stream):
            return stream
        case .authExpired(let msg):
            if sessionGeneration == gen {
                errorMessage = msg
                canStream = false
                defaults.set(false, forKey: Keys.canStream)
            }
            return nil
        }
    }

    /// Searches Qobuz tracks and maps them to `Song` entries with HTTPS album artwork
    /// (matches Android `SearchViewModelDelegate` Qobuz + Add-on search parity).
    public func searchSongs(query: String, limit: Int = 20) async throws -> [Song] {
        guard isSignedIn, canStream else { return [] }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let gen = sessionGeneration
        do {
            let tracks = try await client.searchTracks(query: trimmed, limit: limit)
            return tracks.filter(\.streamable).map { track in
                let srHz = track.maximumSamplingRate.map { Int(($0 * 1000.0).rounded()) }
                return Song(
                    videoId: "qobuz:\(track.id)",
                    title: track.fullTitle,
                    artist: track.bestArtist,
                    thumbnailURL: track.bestArtworkURL,
                    durationSeconds: track.duration > 0 ? Double(track.duration) : nil,
                    albumName: track.album?.title,
                    releaseDate: ReleaseDateParser.parseReleaseDate(track.album?.releaseDateOriginal),
                    isExplicit: track.parentalWarning,
                    sourceKind: .qobuz,
                    codecName: preferredQuality == .mp3_320 ? "MP3" : "FLAC",
                    sampleRateHz: srHz,
                    bitDepth: track.maximumBitDepth
                )
            }
        } catch let err as QobuzError {
            if case .authExpired(let msg) = err, sessionGeneration == gen {
                errorMessage = msg
                canStream = false
                defaults.set(false, forKey: Keys.canStream)
            }
            throw err
        }
    }

    private nonisolated static func makeResolvedStream(
        from fileUrl: QobuzFileUrlResponse,
        url streamURL: URL,
        artworkURL: URL? = nil,
        title: String? = nil,
        artist: String? = nil
    ) -> ResolvedStream {
        let mimeType = fileUrl.isLossless ? "audio/flac" : "audio/mpeg"
        let bitrateKbps: Int = {
            if !fileUrl.isLossless { return 320 }
            let sr = fileUrl.resolvedSampleRateHz ?? 44_100
            let bd = fileUrl.resolvedBitDepth ?? 16
            return max(700, (sr * bd * 2) / 1000)
        }()
        return ResolvedStream(
            url: streamURL,
            headers: ["User-Agent": QobuzBundleExtractor.desktopUserAgent],
            mimeType: mimeType,
            codecName: fileUrl.resolvedCodec,
            bitrateKbps: bitrateKbps,
            sampleRateHz: fileUrl.resolvedSampleRateHz,
            bitDepth: fileUrl.resolvedBitDepth,
            expiresAt: Date().addingTimeInterval(110),
            sourceKind: .qobuz,
            sourceName: "Qobuz",
            resolvedAuthor: artist,
            resolvedTitle: title,
            resolvedArtworkURL: artworkURL
        )
    }

    private func applyProfile(_ user: QobuzUser) {
        let idStr = user.id > 0 ? String(user.id) : nil
        self.userId = idStr
        self.displayName = user.bestName
        self.subscriptionLabel = user.subscriptionLabel
        self.canStream = user.canStreamFullTracks
        if let idStr {
            defaults.set(idStr, forKey: Keys.userId)
        } else {
            defaults.removeObject(forKey: Keys.userId)
        }
        defaults.set(user.bestName, forKey: Keys.displayName)
        if let label = user.subscriptionLabel {
            defaults.set(label, forKey: Keys.subscriptionLabel)
        } else {
            defaults.removeObject(forKey: Keys.subscriptionLabel)
        }
        defaults.set(user.canStreamFullTracks, forKey: Keys.canStream)
    }
}
