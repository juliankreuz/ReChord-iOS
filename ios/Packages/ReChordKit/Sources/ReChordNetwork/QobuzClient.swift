// ReChordNetwork — First-party Qobuz Hi-Res client, bundle extractor, Keychain-backed store (v1.32.1-v1.32.3 parity).
// Zero secrets hardcoded: dynamically extracts play.qobuz.com web-player app credentials or uses optional user override.
// Stores user_auth_token and app credentials strictly in KeychainStore (never UserDefaults or backups).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import CryptoKit
import Foundation
import Observation
import ReChordCore

// MARK: - Errors

public enum QobuzError: LocalizedError, Sendable, Equatable {
    case notSignedIn
    case invalidAuthToken
    case authExpired(String)
    case geoBlocked(String)
    case invalidSignature(String)
    case bundleExtractionFailed(String)
    case networkError(String)

    public var errorDescription: String? {
        switch self {
        case .notSignedIn:
            return "Not signed in to Qobuz"
        case .invalidAuthToken:
            return "Invalid Qobuz auth token"
        case .authExpired(let message):
            return message
        case .geoBlocked(let message):
            return message
        case .invalidSignature(let message):
            return message
        case .bundleExtractionFailed(let message):
            return message
        case .networkError(let message):
            return message
        }
    }
}

// MARK: - Quality Tier & Models

public enum QobuzQualityTier: Int, Codable, Sendable, CaseIterable, Identifiable {
    case mp3_320 = 5
    case cdFlac = 6
    case hiRes96 = 7
    case hiRes192 = 27

    public var id: Int { rawValue }
    public var formatId: Int { rawValue }

    public var optionValue: String {
        switch self {
        case .hiRes192: return "hires_192"
        case .hiRes96: return "hires_96"
        case .cdFlac: return "cd_flac"
        case .mp3_320: return "mp3_320"
        }
    }

    public var label: String {
        switch self {
        case .hiRes192: return "Hi-Res (24-bit / 192 kHz)"
        case .hiRes96: return "Hi-Res (24-bit / 96 kHz)"
        case .cdFlac: return "CD Lossless (16-bit / 44.1 kHz)"
        case .mp3_320: return "MP3 320 kbps"
        }
    }

    public var shortBadge: String {
        switch self {
        case .hiRes192: return "24/192"
        case .hiRes96: return "24/96"
        case .cdFlac: return "16/44.1"
        case .mp3_320: return "320k"
        }
    }

    public var isLossless: Bool {
        self != .mp3_320
    }

    public static func fromOptionValue(_ value: String?) -> QobuzQualityTier {
        switch value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "hires_192", "27": return .hiRes192
        case "hires_96", "7": return .hiRes96
        case "cd_flac", "6": return .cdFlac
        case "mp3_320", "5": return .mp3_320
        default: return .hiRes192
        }
    }

    /// Descending format ladder (`27 -> 7 -> 6 -> 5`) so preview-only higher tiers step down cleanly.
    public static func fallbackLadder(startingAt tier: QobuzQualityTier) -> [QobuzQualityTier] {
        switch tier {
        case .hiRes192: return [.hiRes192, .hiRes96, .cdFlac, .mp3_320]
        case .hiRes96: return [.hiRes96, .cdFlac, .mp3_320]
        case .cdFlac: return [.cdFlac, .mp3_320]
        case .mp3_320: return [.mp3_320]
        }
    }
}

public struct QobuzAppCredentials: Sendable, Equatable {
    public let appId: String
    public let appSecret: String

    public init(appId: String, appSecret: String) {
        self.appId = appId
        self.appSecret = appSecret
    }
}

public struct QobuzUser: Codable, Sendable, Equatable {
    public struct CredentialParameters: Codable, Sendable, Equatable {
        public let losslessStreaming: Bool?
        public let hiresStreaming: Bool?
        public let hiresPurchasesStreaming: Bool?
        public let mobileStreaming: Bool?
        public let offlineStreaming: Bool?
        public let label: String?
        public let shortLabel: String?

        enum CodingKeys: String, CodingKey {
            case losslessStreaming = "lossless_streaming"
            case hiresStreaming = "hires_streaming"
            case hiresPurchasesStreaming = "hires_purchases_streaming"
            case mobileStreaming = "mobile_streaming"
            case offlineStreaming = "offline_streaming"
            case label
            case shortLabel = "short_label"
        }
    }

    public struct Credential: Codable, Sendable, Equatable {
        public let label: String?
        public let description: String?
        public let parameters: CredentialParameters?
    }

    public struct Subscription: Codable, Sendable, Equatable {
        public let offer: String?
        public let endDate: String?

        enum CodingKeys: String, CodingKey {
            case offer
            case endDate = "end_date"
        }
    }

    public let id: Int64
    public let login: String?
    public let displayName: String?
    public let email: String?
    public let credential: Credential?
    public let subscription: Subscription?

    enum CodingKeys: String, CodingKey {
        case id
        case login
        case displayName = "display_name"
        case email
        case credential
        case subscription
    }

    public var bestName: String {
        for candidate in [displayName, login, email] {
            if let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
                return trimmed
            }
        }
        return "Qobuz"
    }

    public var canStreamFullTracks: Bool {
        if let params = credential?.parameters {
            if params.hiresStreaming == true || params.losslessStreaming == true || params.mobileStreaming == true {
                return true
            }
        }
        if let offer = subscription?.offer?.trimmingCharacters(in: .whitespacesAndNewlines), !offer.isEmpty {
            return true
        }
        if let label = credential?.label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
            return !label.lowercased().contains("free")
        }
        return false
    }

    public var subscriptionLabel: String? {
        for candidate in [
            credential?.parameters?.shortLabel,
            credential?.parameters?.label,
            credential?.label,
            subscription?.offer,
        ] {
            if let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
                return trimmed
            }
        }
        return nil
    }
}

public struct QobuzTrack: Codable, Sendable, Equatable {
    public struct Artist: Codable, Sendable, Equatable {
        public let name: String?
    }

    public struct AlbumImage: Codable, Sendable, Equatable {
        public let large: String?
        public let small: String?
        public let thumbnail: String?
    }

    public struct Album: Codable, Sendable, Equatable {
        public let title: String?
        public let artist: Artist?
        public let image: AlbumImage?
    }

    public let id: Int64
    public let title: String
    public let version: String?
    public let duration: Int
    public let isrc: String?
    public let parentalWarning: Bool
    public let streamable: Bool
    public let hires: Bool
    public let hiresStreamable: Bool
    public let maximumBitDepth: Int?
    public let maximumSamplingRate: Double?
    public let performer: Artist?
    public let album: Album?

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case version
        case duration
        case isrc
        case parentalWarning = "parental_warning"
        case streamable
        case hires
        case hiresStreamable = "hires_streamable"
        case maximumBitDepth = "maximum_bit_depth"
        case maximumSamplingRate = "maximum_sampling_rate"
        case performer
        case album
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? c.decode(Int64.self, forKey: .id)) ?? 0
        self.title = (try? c.decode(String.self, forKey: .title)) ?? ""
        self.version = try? c.decodeIfPresent(String.self, forKey: .version)
        self.duration = (try? c.decode(Int.self, forKey: .duration)) ?? 0
        self.isrc = try? c.decodeIfPresent(String.self, forKey: .isrc)
        self.parentalWarning = (try? c.decode(Bool.self, forKey: .parentalWarning)) ?? false
        self.streamable = (try? c.decode(Bool.self, forKey: .streamable)) ?? true
        self.hires = (try? c.decode(Bool.self, forKey: .hires)) ?? false
        self.hiresStreamable = (try? c.decode(Bool.self, forKey: .hiresStreamable)) ?? false
        self.maximumBitDepth = try? c.decodeIfPresent(Int.self, forKey: .maximumBitDepth)
        self.maximumSamplingRate = try? c.decodeIfPresent(Double.self, forKey: .maximumSamplingRate)
        self.performer = try? c.decodeIfPresent(Artist.self, forKey: .performer)
        self.album = try? c.decodeIfPresent(Album.self, forKey: .album)
    }

    public init(
        id: Int64,
        title: String,
        version: String? = nil,
        duration: Int = 0,
        isrc: String? = nil,
        parentalWarning: Bool = false,
        streamable: Bool = true,
        hires: Bool = false,
        hiresStreamable: Bool = false,
        maximumBitDepth: Int? = nil,
        maximumSamplingRate: Double? = nil,
        performer: Artist? = nil,
        album: Album? = nil
    ) {
        self.id = id
        self.title = title
        self.version = version
        self.duration = duration
        self.isrc = isrc
        self.parentalWarning = parentalWarning
        self.streamable = streamable
        self.hires = hires
        self.hiresStreamable = hiresStreamable
        self.maximumBitDepth = maximumBitDepth
        self.maximumSamplingRate = maximumSamplingRate
        self.performer = performer
        self.album = album
    }

    public var fullTitle: String {
        let base = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let ver = version?.trimmingCharacters(in: .whitespacesAndNewlines),
              !ver.isEmpty,
              !base.localizedCaseInsensitiveContains(ver) else {
            return base
        }
        return "\(base) (\(ver))"
    }

    public var bestArtist: String {
        for candidate in [performer?.name, album?.artist?.name] {
            if let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
                return trimmed
            }
        }
        return "Unknown Artist"
    }

    public var bestArtworkURL: URL? {
        for candidate in [album?.image?.large, album?.image?.small, album?.image?.thumbnail] {
            if let raw = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
               !raw.isEmpty,
               let url = URL(string: raw) {
                return url
            }
        }
        return nil
    }

    public var isHiRes: Bool {
        hiresStreamable || hires || (maximumBitDepth ?? 0) >= 24 || (maximumSamplingRate ?? 0) > 48.0
    }
}

public struct QobuzFileUrlResponse: Codable, Sendable, Equatable {
    public struct Restriction: Codable, Sendable, Equatable {
        public let code: String?
    }

    public let trackId: Int64
    public let duration: Int
    public let url: String
    public let formatId: Int
    public let mimeType: String?
    public let samplingRateKhz: Double?
    public let bitDepth: Int?
    public let sample: Bool
    public let restrictions: [Restriction]

    enum CodingKeys: String, CodingKey {
        case trackId = "track_id"
        case duration
        case url
        case formatId = "format_id"
        case mimeType = "mime_type"
        case samplingRateKhz = "sampling_rate"
        case bitDepth = "bit_depth"
        case sample
        case restrictions
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.trackId = (try? c.decode(Int64.self, forKey: .trackId)) ?? 0
        self.duration = (try? c.decode(Int.self, forKey: .duration)) ?? 0
        self.url = (try? c.decode(String.self, forKey: .url)) ?? ""
        self.formatId = (try? c.decode(Int.self, forKey: .formatId)) ?? 0
        self.mimeType = try? c.decodeIfPresent(String.self, forKey: .mimeType)
        self.samplingRateKhz = try? c.decodeIfPresent(Double.self, forKey: .samplingRateKhz)
        self.bitDepth = try? c.decodeIfPresent(Int.self, forKey: .bitDepth)
        self.sample = (try? c.decode(Bool.self, forKey: .sample)) ?? false
        self.restrictions = (try? c.decode([Restriction].self, forKey: .restrictions)) ?? []
    }

    public init(
        trackId: Int64,
        duration: Int,
        url: String,
        formatId: Int,
        mimeType: String? = nil,
        samplingRateKhz: Double? = nil,
        bitDepth: Int? = nil,
        sample: Bool = false,
        restrictions: [Restriction] = []
    ) {
        self.trackId = trackId
        self.duration = duration
        self.url = url
        self.formatId = formatId
        self.mimeType = mimeType
        self.samplingRateKhz = samplingRateKhz
        self.bitDepth = bitDepth
        self.sample = sample
        self.restrictions = restrictions
    }

    /// True when Qobuz returned a 30-second sample or a restricted stream.
    public var isPreviewOrRestricted: Bool {
        if sample { return true }
        if !restrictions.isEmpty { return true }
        return false
    }

    public var resolvedCodec: String {
        if formatId == QobuzQualityTier.mp3_320.formatId { return "MP3" }
        if let mime = mimeType?.lowercased() {
            if mime.contains("flac") { return "FLAC" }
            if mime.contains("mpeg") { return "MP3" }
        }
        return [6, 7, 27].contains(formatId) ? "FLAC" : "MP3"
    }

    public var isLossless: Bool {
        resolvedCodec == "FLAC"
    }

    public var resolvedSampleRateHz: Int? {
        guard let khz = samplingRateKhz, khz.isFinite, khz > 0 else { return nil }
        return Int((khz * 1000.0).rounded())
    }

    public var resolvedBitDepth: Int? {
        guard isLossless else { return nil }
        if let bitDepth, bitDepth > 0 { return bitDepth }
        switch formatId {
        case 27, 7: return 24
        case 6: return 16
        default: return nil
        }
    }
}

private struct QobuzTrackSearchResponse: Codable, Sendable {
    struct TracksContainer: Codable, Sendable {
        let items: [QobuzTrack]?
    }
    let tracks: TracksContainer?
}

// MARK: - Bundle Extractor & Request Signing (QobuzBundleExtractor.kt parity)

public enum QobuzBundleExtractor: Sendable {
    public static let loginPageURL = "https://play.qobuz.com/login"
    private static let playOrigin = "https://play.qobuz.com"
    private static let verifyTrackId = "5966783"
    public static let desktopUserAgent =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    public static func isGeoBlockedURL(_ rawURL: String) -> Bool {
        let lower = rawURL.lowercased()
        if lower.contains("/unavailable")
            || lower.contains("/not-available")
            || lower.contains("geo-blocked")
            || lower.contains("country-not-supported") {
            return true
        }
        // Only treat `/discover` as geo-blocked on `www.qobuz.com` (marketing redirect for
        // unsupported regions); `play.qobuz.com/discover` is the signed-in Web Player home.
        if let parsed = URL(string: rawURL),
           parsed.host?.lowercased() == "www.qobuz.com",
           parsed.path.lowercased().contains("/discover") {
            return true
        }
        return false
    }

    public static func findBundleScriptPath(in loginHtml: String) -> String? {
        let pattern = #"<script[^>]+src=["'](/resources/[^"']+/bundle\.js)["']"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(loginHtml.startIndex..., in: loginHtml)
        guard let match = regex.firstMatch(in: loginHtml, range: range),
              let capture = Range(match.range(at: 1), in: loginHtml) else {
            return nil
        }
        return String(loginHtml[capture])
    }

    /// Pure parser mirroring Android `QobuzBundleExtractor.parseBundle`.
    /// Returns `(appId, candidateSecrets)` or `nil` if the bundle format didn't match.
    public static func parseBundle(_ bundleJs: String) -> (appId: String, candidateSecrets: [String])? {
        let fullRange = NSRange(bundleJs.startIndex..., in: bundleJs)

        func firstCapture(_ pattern: String) -> String? {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: bundleJs, range: fullRange),
                  let r = Range(match.range(at: 1), in: bundleJs) else {
                return nil
            }
            return String(bundleJs[r])
        }

        guard let appId = firstCapture(#"production:\{api:\{appId:"(\d+)",appSecret:"#)
                ?? firstCapture(#"app_id:"(\d+)""#) else {
            return nil
        }

        guard let seedRegex = try? NSRegularExpression(
            pattern: #"[a-z]\.initialSeed\("([\w=]+)",window\.utimezone\.([a-z]+)\)"#
        ) else {
            return nil
        }

        var seeds: [String: String] = [:]
        var orderedZones: [String] = []
        for match in seedRegex.matches(in: bundleJs, range: fullRange) {
            guard let seedRange = Range(match.range(at: 1), in: bundleJs),
                  let tzRange = Range(match.range(at: 2), in: bundleJs) else { continue }
            let tz = String(bundleJs[tzRange]).lowercased()
            if seeds[tz] == nil {
                orderedZones.append(tz)
            }
            seeds[tz] = String(bundleJs[seedRange])
        }
        guard !seeds.isEmpty else { return nil }

        let tzAlternation = orderedZones.map { tz -> String in
            guard let first = tz.first else { return tz }
            return first.uppercased() + tz.dropFirst()
        }.joined(separator: "|")

        let infoPattern = #"name:"\w+/(\#(tzAlternation))[^"]*",info:"([\w=]+)",extras:"([\w=]+)""#
        guard let infoRegex = try? NSRegularExpression(pattern: infoPattern, options: [.caseInsensitive]) else {
            return nil
        }

        var secrets: [String] = []
        for match in infoRegex.matches(in: bundleJs, range: fullRange) {
            guard let tzRange = Range(match.range(at: 1), in: bundleJs),
                  let infoRange = Range(match.range(at: 2), in: bundleJs),
                  let extrasRange = Range(match.range(at: 3), in: bundleJs) else { continue }
            let tz = String(bundleJs[tzRange]).lowercased()
            guard let seed = seeds[tz] else { continue }
            let combined = seed + String(bundleJs[infoRange]) + String(bundleJs[extrasRange])
            guard combined.count > 44 else { continue }
            let trimmed = String(combined.dropLast(44))
            guard let decodedData = Data(base64Encoded: trimmed),
                  let decoded = String(data: decodedData, encoding: .utf8),
                  !decoded.isEmpty else {
                continue
            }
            if !secrets.contains(decoded) {
                secrets.append(decoded)
            }
        }
        return secrets.isEmpty ? nil : (appId, secrets)
    }

    /// HTTP 400 indicates Invalid Request Signature; 200/401/402 means the signature itself passed.
    /// Transient 429/5xx codes are rejected so rate-limited/failing responses never cache an unverified secret.
    public static func isAcceptedVerifyStatus(_ statusCode: Int) -> Bool {
        statusCode == 200 || statusCode == 401 || statusCode == 402
    }

    public static func signGetFileUrl(
        trackId: String,
        formatId: Int,
        requestTs: String,
        appSecret: String
    ) -> String {
        let payload = "trackgetFileUrlformat_id\(formatId)intentstreamtrack_id\(trackId)\(requestTs)\(appSecret)"
        return md5Hex(payload)
    }

    public static func md5Hex(_ input: String) -> String {
        let digest = Insecure.MD5.hash(data: Data(input.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func extract(
        session: URLSession,
        userAuthToken: String? = nil
    ) async throws -> QobuzAppCredentials {
        let loginHtml = try await fetchText(session: session, urlString: loginPageURL)
        guard let bundlePath = findBundleScriptPath(in: loginHtml) else {
            throw QobuzError.bundleExtractionFailed(
                "Could not load Qobuz app configuration from play.qobuz.com. Try Sign in with Web or Auth Token."
            )
        }
        let bundleJs = try await fetchText(session: session, urlString: playOrigin + bundlePath)
        guard let parsed = parseBundle(bundleJs) else {
            throw QobuzError.bundleExtractionFailed(
                "Could not parse Qobuz app configuration from play.qobuz.com. Try Sign in with Web or Auth Token."
            )
        }

        for candidate in parsed.candidateSecrets {
            try Task.checkCancellation()
            if try await verifySecret(
                session: session,
                appId: parsed.appId,
                secret: candidate,
                userAuthToken: userAuthToken
            ) {
                return QobuzAppCredentials(appId: parsed.appId, appSecret: candidate)
            }
        }
        try Task.checkCancellation()
        throw QobuzError.bundleExtractionFailed(
            "Could not verify Qobuz app credentials. Check your connection or enter credentials under Advanced."
        )
    }

    private static func verifySecret(
        session: URLSession,
        appId: String,
        secret: String,
        userAuthToken: String?
    ) async throws -> Bool {
        let ts = String(Int64(Date().timeIntervalSince1970))
        let sig = signGetFileUrl(
            trackId: verifyTrackId,
            formatId: QobuzQualityTier.mp3_320.formatId,
            requestTs: ts,
            appSecret: secret
        )
        guard let url = URL(
            string: "https://www.qobuz.com/api.json/0.2/track/getFileUrl?track_id=\(verifyTrackId)&format_id=5&intent=stream&request_ts=\(ts)&request_sig=\(sig)"
        ) else {
            return false
        }
        var request = URLRequest(url: url)
        request.setValue(appId, forHTTPHeaderField: "X-App-Id")
        request.setValue(desktopUserAgent, forHTTPHeaderField: "User-Agent")
        if let token = QobuzClient.normalizeAuthToken(userAuthToken) {
            request.setValue(token, forHTTPHeaderField: "X-User-Auth-Token")
        }
        do {
            let (_, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return false }
            return isAcceptedVerifyStatus(http.statusCode)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if Task.isCancelled || (error as? URLError)?.code == .cancelled {
                throw CancellationError()
            }
            return false
        }
    }

    private static func fetchText(session: URLSession, urlString: String) async throws -> String {
        guard let url = URL(string: urlString) else {
            throw QobuzError.bundleExtractionFailed("Invalid Qobuz URL")
        }
        var request = URLRequest(url: url)
        request.setValue(desktopUserAgent, forHTTPHeaderField: "User-Agent")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if Task.isCancelled || (error as? URLError)?.code == .cancelled {
                throw CancellationError()
            }
            throw error
        }
        guard let http = response as? HTTPURLResponse else {
            throw QobuzError.networkError("Invalid response from Qobuz")
        }
        let body = String(data: data, encoding: .utf8) ?? ""
        let finalURL = http.url?.absoluteString ?? urlString
        let lower = body.lowercased()
        let bodyGeoBlocked = lower.contains("not available in your country")
            || lower.contains("unavailable in your country")
            || lower.contains("not yet available in your country")
            || lower.contains("not available in your region")
        if isGeoBlockedURL(finalURL) || http.statusCode == 451 || bodyGeoBlocked {
            throw QobuzError.geoBlocked(
                "Qobuz is not available in this region (HTTP \(http.statusCode)). Turn on a VPN to a Qobuz-supported country to sign in once."
            )
        }
        guard (200..<300).contains(http.statusCode) else {
            throw QobuzError.networkError("Qobuz web player returned HTTP \(http.statusCode)")
        }
        return body
    }
}

// MARK: - Qobuz Redirect Security Delegate

/// Blocks HTTPS -> HTTP downgrades and strips Qobuz auth headers whenever a redirect leaves
/// `www.qobuz.com` or `play.qobuz.com`.
private final class QobuzRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private static let allowedAuthHosts: Set<String> = ["www.qobuz.com", "play.qobuz.com"]

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let nextURL = request.url,
              nextURL.scheme?.lowercased() == "https" else {
            completionHandler(nil)
            return
        }
        let nextHost = nextURL.host?.lowercased() ?? ""
        if Self.allowedAuthHosts.contains(nextHost) {
            completionHandler(request)
            return
        }
        var sanitized = request
        sanitized.setValue(nil, forHTTPHeaderField: "X-User-Auth-Token")
        sanitized.setValue(nil, forHTTPHeaderField: "X-App-Id")
        sanitized.setValue(nil, forHTTPHeaderField: "Authorization")
        completionHandler(sanitized)
    }
}

// MARK: - Qobuz API Client Actor

public actor QobuzClient {
    public static let shared = QobuzClient()

    private static let apiBase = "https://www.qobuz.com/api.json/0.2"
    private static let searchTTL: TimeInterval = 5 * 60
    private static let streamTTL: TimeInterval = 2 * 60
    private static let maxCachedSearches = 64
    private static let maxCachedStreams = 64

    private struct TimedValue<T> {
        let value: T
        let expiresAt: Date
    }

    private let session: URLSession
    private let ownsSession: Bool
    private let keychain: KeychainStore
    private let nowSec: @Sendable () -> Int64
    private let bundleExtractor: @Sendable (String?) async throws -> QobuzAppCredentials

    private var cachedCredentials: QobuzAppCredentials?
    private var searchCache: [String: TimedValue<[QobuzTrack]>] = [:]
    private var streamCache: [String: TimedValue<QobuzFileUrlResponse>] = [:]

    public static let keychainAccountToken = "qobuz.user_auth_token"
    public static let keychainAccountAppId = "qobuz.app_id"
    public static let keychainAccountAppSecret = "qobuz.app_secret"
    public static let keychainAccountCustomAppId = "qobuz.custom_app_id"
    public static let keychainAccountCustomAppSecret = "qobuz.custom_app_secret"

    public init(
        session: URLSession? = nil,
        keychain: KeychainStore = KeychainStore(),
        nowSec: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970) },
        bundleExtractor: (@Sendable (String?) async throws -> QobuzAppCredentials)? = nil
    ) {
        let resolvedSession: URLSession
        if let session {
            resolvedSession = session
            self.ownsSession = false
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.httpShouldSetCookies = false
            config.httpCookieStorage = nil
            config.urlCache = nil
            config.timeoutIntervalForRequest = 12
            config.timeoutIntervalForResource = 20
            resolvedSession = URLSession(
                configuration: config,
                delegate: QobuzRedirectDelegate(),
                delegateQueue: nil
            )
            self.ownsSession = true
        }
        self.session = resolvedSession
        self.keychain = keychain
        self.nowSec = nowSec
        if let bundleExtractor {
            self.bundleExtractor = bundleExtractor
        } else {
            self.bundleExtractor = { token in
                try await QobuzBundleExtractor.extract(session: resolvedSession, userAuthToken: token)
            }
        }
    }

    deinit {
        if ownsSession {
            session.finishTasksAndInvalidate()
        }
    }

    /// Sanitizes tokens captured from WebView/JS or pasted manually: strips whitespace
    /// and surrounding/escaped quotes, and rejects empty or `"null"` / `"undefined"`.
    public static func normalizeAuthToken(_ raw: String?) -> String? {
        guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for _ in 0..<2 {
            cleaned = cleaned.replacingOccurrences(of: "\\\"", with: "\"")
            if cleaned.hasPrefix("\"") && cleaned.hasSuffix("\"") && cleaned.count >= 2 {
                cleaned = String(cleaned.dropFirst().dropLast())
            }
            if cleaned.hasPrefix("'") && cleaned.hasSuffix("'") && cleaned.count >= 2 {
                cleaned = String(cleaned.dropFirst().dropLast())
            }
            cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !cleaned.isEmpty else { return nil }
        let lower = cleaned.lowercased()
        if lower == "null" || lower == "undefined" { return nil }
        if cleaned.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
            return nil
        }
        return cleaned
    }

    public static func parseApiErrorMessage(_ body: String) -> String? {
        guard !body.isEmpty,
              let data = body.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let msg = obj["message"] as? String else {
            return nil
        }
        let trimmed = msg.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public static func isGeoBlockedResponse(statusCode: Int, body: String, apiMessage: String?) -> Bool {
        if statusCode == 451 { return true }
        let combined = "\(apiMessage ?? "") \(body)".lowercased()
        return combined.contains("not available in your country")
            || combined.contains("unavailable in your country")
            || combined.contains("not yet available in your country")
            || combined.contains("not available in your region")
            || combined.contains("country not supported")
            || combined.contains("geo-block")
            || combined.contains("geoblock")
    }

    /// Ranks Qobuz candidates against a target track using `TrackMatcher`, preferring Hi-Res
    /// and matching explicit/clean parity and exact ISRC when available.
    public static func pickBestTrack(
        candidates: [QobuzTrack],
        title: String,
        artist: String,
        albumName: String? = nil,
        durationSeconds: Double? = nil,
        isExplicit: Bool? = nil,
        isrc: String? = nil
    ) -> QobuzTrack? {
        let streamable = candidates.filter { $0.id > 0 && !$0.title.isEmpty && $0.streamable }
        guard !streamable.isEmpty else { return nil }

        // Exact ISRC match takes precedence (preferring highest bit depth / sample rate).
        if let cleanIsrc = isrc?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
           !cleanIsrc.isEmpty {
            let isrcMatches = streamable.filter {
                $0.isrc?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == cleanIsrc
            }
            if !isrcMatches.isEmpty {
                return highestQualityTrack(in: isrcMatches)
            }
        }

        let target = TrackMatcher.Target(
            title: title,
            artist: artist,
            albumName: albumName,
            durationSeconds: durationSeconds.flatMap { ($0.isFinite && $0 > 0) ? Int($0.rounded()) : nil }
        )

        func scoreBucket(_ pool: [QobuzTrack]) -> QobuzTrack? {
            let mapped = pool.map { track in
                TrackMatcher.Candidate(
                    id: String(track.id),
                    title: track.fullTitle,
                    artist: track.bestArtist,
                    albumName: track.album?.title,
                    durationSeconds: track.duration > 0 ? track.duration : nil
                )
            }
            guard let best = TrackMatcher.best(candidates: mapped, target: target),
                  let bestTrack = pool.first(where: { String($0.id) == best.id }) else {
                return nil
            }
            // If multiple versions tie on metadata (e.g. CD 16-bit vs Hi-Res 24-bit/192 kHz),
            // pick the highest-resolution version with matching explicit parity.
            let siblings = pool.filter {
                $0.fullTitle.caseInsensitiveCompare(bestTrack.fullTitle) == .orderedSame
                    && $0.bestArtist.caseInsensitiveCompare(bestTrack.bestArtist) == .orderedSame
                    && abs($0.duration - bestTrack.duration) <= 3
            }
            return highestQualityTrack(in: siblings.isEmpty ? [bestTrack] : siblings)
        }

        if let isExplicit {
            let parityPool = streamable.filter { $0.parentalWarning == isExplicit }
            if let matched = scoreBucket(parityPool) {
                return matched
            }
        }
        return scoreBucket(streamable)
    }

    private static func highestQualityTrack(in tracks: [QobuzTrack]) -> QobuzTrack? {
        tracks.max { lhs, rhs in
            let lhsRank = (lhs.isHiRes ? 1_000_000 : 0)
                + (lhs.maximumBitDepth ?? 16) * 10_000
                + Int((lhs.maximumSamplingRate ?? 44.1) * 10)
            let rhsRank = (rhs.isHiRes ? 1_000_000 : 0)
                + (rhs.maximumBitDepth ?? 16) * 10_000
                + Int((rhs.maximumSamplingRate ?? 44.1) * 10)
            return lhsRank < rhsRank
        }
    }

    public func clearCaches() {
        searchCache.removeAll()
        streamCache.removeAll()
        cachedCredentials = nil
    }

    public func ensureAppCredentials(
        forceRefresh: Bool = false,
        customAppId: String? = nil,
        customAppSecret: String? = nil,
        userAuthToken: String? = nil,
        allowSavedCustomOverride: Bool = true
    ) async throws -> QobuzAppCredentials {
        let cleanId = customAppId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cleanSecret = customAppSecret?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !cleanId.isEmpty && !cleanSecret.isEmpty {
            return QobuzAppCredentials(appId: cleanId, appSecret: cleanSecret)
        }
        if !forceRefresh {
            if allowSavedCustomOverride, let custom = loadCustomAppCredentialsFromKeychain() {
                return custom
            }
            if let cached = cachedCredentials {
                return cached
            }
            if let stored = loadAppCredentialsFromKeychain() {
                cachedCredentials = stored
                return stored
            }
        }
        let token = Self.normalizeAuthToken(userAuthToken) ?? loadTokenFromKeychain()
        let extracted = try await bundleExtractor(token)
        saveAppCredentialsToKeychain(extracted)
        return extracted
    }

    public func verifySession(
        userAuthToken: String,
        customAppId: String? = nil,
        customAppSecret: String? = nil,
        userId: String? = nil,
        hintAppId: String? = nil
    ) async throws -> QobuzUser {
        guard let cleanToken = Self.normalizeAuthToken(userAuthToken) else {
            throw QobuzError.invalidAuthToken
        }

        let resolvedAppId: String
        let manualId = customAppId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let manualSecret = customAppSecret?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cleanHintId = hintAppId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let fallbackAppId: String? = {
            if !manualId.isEmpty { return manualId }
            if !cleanHintId.isEmpty { return cleanHintId }
            return loadAppCredentialsFromKeychain()?.appId
        }()

        // Only skip auto-extraction when the user supplied a complete manual override pair;
        // otherwise extract and cache appId + appSecret while VPN / sign-in network is active.
        if !manualId.isEmpty && !manualSecret.isEmpty {
            resolvedAppId = manualId
        } else {
            do {
                resolvedAppId = try await ensureAppCredentials(
                    userAuthToken: cleanToken,
                    allowSavedCustomOverride: false
                ).appId
            } catch is CancellationError {
                throw CancellationError()
            } catch let geo as QobuzError {
                if case .geoBlocked = geo { throw geo }
                if let fallbackAppId {
                    resolvedAppId = fallbackAppId
                } else {
                    throw geo
                }
            } catch {
                if Task.isCancelled || (error as? URLError)?.code == .cancelled {
                    throw CancellationError()
                }
                if let fallbackAppId {
                    resolvedAppId = fallbackAppId
                } else {
                    throw QobuzError.bundleExtractionFailed(
                        "Could not determine Qobuz app ID. Try signing in again."
                    )
                }
            }
        }

        var components = URLComponents(string: "\(Self.apiBase)/user/get")!
        if let userId = userId?.trimmingCharacters(in: .whitespacesAndNewlines), !userId.isEmpty {
            components.queryItems = [URLQueryItem(name: "user_id", value: userId)]
        }
        guard let url = components.url else {
            throw QobuzError.networkError("Invalid Qobuz user/get URL")
        }

        var request = URLRequest(url: url)
        request.setValue(resolvedAppId, forHTTPHeaderField: "X-App-Id")
        request.setValue(cleanToken, forHTTPHeaderField: "X-User-Auth-Token")
        request.setValue(QobuzBundleExtractor.desktopUserAgent, forHTTPHeaderField: "User-Agent")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if Task.isCancelled || (error as? URLError)?.code == .cancelled {
                throw CancellationError()
            }
            throw error
        }
        guard let http = response as? HTTPURLResponse else {
            throw QobuzError.networkError("Invalid response from Qobuz")
        }
        let body = String(data: data, encoding: .utf8) ?? ""
        if http.statusCode == 200 {
            return try JSONDecoder().decode(QobuzUser.self, from: data)
        }
        let apiMessage = Self.parseApiErrorMessage(body)
        if Self.isGeoBlockedResponse(statusCode: http.statusCode, body: body, apiMessage: apiMessage) {
            throw QobuzError.geoBlocked(
                apiMessage ?? "Qobuz is unavailable in this region (HTTP \(http.statusCode)). A VPN may be required."
            )
        }
        if http.statusCode == 401 || http.statusCode == 403 {
            throw QobuzError.authExpired(
                apiMessage ?? "Qobuz session expired or token is invalid (HTTP \(http.statusCode))"
            )
        }
        throw QobuzError.networkError(apiMessage ?? "Qobuz account check failed (HTTP \(http.statusCode))")
    }

    public func searchTracks(query: String, limit: Int = 25, tokenOverride: String? = nil) async throws -> [QobuzTrack] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let clampedLimit = max(1, min(50, limit))
        let cacheKey = "\(trimmed.lowercased())|\(clampedLimit)"
        let now = Date()
        if let cached = searchCache[cacheKey], cached.expiresAt > now {
            return cached.value
        }

        guard let token = Self.normalizeAuthToken(tokenOverride) ?? loadTokenFromKeychain() else {
            throw QobuzError.notSignedIn
        }
        let creds = try await ensureAppCredentials(userAuthToken: token)

        var components = URLComponents(string: "\(Self.apiBase)/track/search")!
        components.queryItems = [
            URLQueryItem(name: "query", value: trimmed),
            URLQueryItem(name: "limit", value: String(clampedLimit)),
        ]
        guard let url = components.url else { return [] }

        var request = URLRequest(url: url)
        request.setValue(creds.appId, forHTTPHeaderField: "X-App-Id")
        request.setValue(token, forHTTPHeaderField: "X-User-Auth-Token")
        request.setValue(QobuzBundleExtractor.desktopUserAgent, forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw QobuzError.networkError("Invalid Qobuz search response")
        }
        let body = String(data: data, encoding: .utf8) ?? ""
        if http.statusCode == 200 {
            let parsed = try JSONDecoder().decode(QobuzTrackSearchResponse.self, from: data)
            let items = parsed.tracks?.items ?? []
            if searchCache.count >= Self.maxCachedSearches {
                searchCache.removeAll()
            }
            searchCache[cacheKey] = TimedValue(value: items, expiresAt: now.addingTimeInterval(Self.searchTTL))
            return items
        }
        let apiMessage = Self.parseApiErrorMessage(body)
        if Self.isGeoBlockedResponse(statusCode: http.statusCode, body: body, apiMessage: apiMessage) {
            throw QobuzError.geoBlocked(apiMessage ?? "Qobuz unavailable in this region")
        }
        if http.statusCode == 401 {
            throw QobuzError.authExpired(apiMessage ?? "Qobuz session expired (HTTP 401)")
        }
        throw QobuzError.networkError(apiMessage ?? "Qobuz search failed (HTTP \(http.statusCode))")
    }

    /// Resolves the highest non-preview stream URL starting at `requestedTier`,
    /// stepping down `27 -> 7 -> 6 -> 5` if a higher tier returns a 30s sample,
    /// and refreshing bundle credentials once on HTTP 400 signature rejection.
    public func getTrackFileUrl(
        trackId: String,
        requestedTier: QobuzQualityTier = .hiRes192,
        tokenOverride: String? = nil
    ) async throws -> QobuzFileUrlResponse? {
        let cleanTrackId = trackId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTrackId.isEmpty else { return nil }

        let cacheKey = "\(cleanTrackId)|\(requestedTier.formatId)"
        let now = Date()
        if let cached = streamCache[cacheKey], cached.expiresAt > now {
            return cached.value
        }

        guard let token = Self.normalizeAuthToken(tokenOverride) ?? loadTokenFromKeychain() else {
            throw QobuzError.notSignedIn
        }
        var creds = try await ensureAppCredentials(userAuthToken: token)
        var refreshedBundle = false

        for tier in QobuzQualityTier.fallbackLadder(startingAt: requestedTier) {
            try Task.checkCancellation()
            let response: QobuzFileUrlResponse?
            do {
                response = try await requestFileUrl(
                    trackId: cleanTrackId,
                    formatId: tier.formatId,
                    userAuthToken: token,
                    creds: creds
                )
            } catch let err as QobuzError {
                if case .invalidSignature = err, !refreshedBundle {
                    refreshedBundle = true
                    creds = try await ensureAppCredentials(forceRefresh: true, userAuthToken: token)
                    response = try await requestFileUrl(
                        trackId: cleanTrackId,
                        formatId: tier.formatId,
                        userAuthToken: token,
                        creds: creds
                    )
                } else {
                    throw err
                }
            }

            if let response, !response.url.isEmpty, !response.isPreviewOrRestricted {
                if streamCache.count >= Self.maxCachedStreams {
                    streamCache.removeAll()
                }
                streamCache[cacheKey] = TimedValue(value: response, expiresAt: now.addingTimeInterval(Self.streamTTL))
                return response
            }
        }
        return nil
    }

    private func requestFileUrl(
        trackId: String,
        formatId: Int,
        userAuthToken: String,
        creds: QobuzAppCredentials
    ) async throws -> QobuzFileUrlResponse? {
        let ts = String(nowSec())
        let sig = QobuzBundleExtractor.signGetFileUrl(
            trackId: trackId,
            formatId: formatId,
            requestTs: ts,
            appSecret: creds.appSecret
        )
        var components = URLComponents(string: "\(Self.apiBase)/track/getFileUrl")!
        components.queryItems = [
            URLQueryItem(name: "track_id", value: trackId),
            URLQueryItem(name: "format_id", value: String(formatId)),
            URLQueryItem(name: "intent", value: "stream"),
            URLQueryItem(name: "request_ts", value: ts),
            URLQueryItem(name: "request_sig", value: sig),
        ]
        guard let url = components.url else { return nil }

        var request = URLRequest(url: url)
        request.setValue(creds.appId, forHTTPHeaderField: "X-App-Id")
        request.setValue(userAuthToken, forHTTPHeaderField: "X-User-Auth-Token")
        request.setValue(QobuzBundleExtractor.desktopUserAgent, forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw QobuzError.networkError("Invalid Qobuz stream response")
        }
        let body = String(data: data, encoding: .utf8) ?? ""
        switch http.statusCode {
        case 200:
            return try JSONDecoder().decode(QobuzFileUrlResponse.self, from: data)
        case 400:
            throw QobuzError.invalidSignature("Qobuz rejected request signature (HTTP 400)")
        case 402, 404:
            return nil
        default:
            let apiMessage = Self.parseApiErrorMessage(body)
            if Self.isGeoBlockedResponse(statusCode: http.statusCode, body: body, apiMessage: apiMessage) {
                throw QobuzError.geoBlocked(apiMessage ?? "Qobuz stream blocked in this region")
            }
            if http.statusCode == 401 {
                throw QobuzError.authExpired(apiMessage ?? "Qobuz session expired (HTTP 401)")
            }
            throw QobuzError.networkError(apiMessage ?? "Qobuz stream failed (HTTP \(http.statusCode))")
        }
    }

    private func loadTokenFromKeychain() -> String? {
        Self.normalizeAuthToken(try? keychain.string(forAccount: Self.keychainAccountToken))
    }

    private func loadCustomAppCredentialsFromKeychain() -> QobuzAppCredentials? {
        guard let id = try? keychain.string(forAccount: Self.keychainAccountCustomAppId),
              let secret = try? keychain.string(forAccount: Self.keychainAccountCustomAppSecret),
              !id.isEmpty, !secret.isEmpty else {
            return nil
        }
        return QobuzAppCredentials(appId: id, appSecret: secret)
    }

    private func loadAppCredentialsFromKeychain() -> QobuzAppCredentials? {
        guard let id = try? keychain.string(forAccount: Self.keychainAccountAppId),
              let secret = try? keychain.string(forAccount: Self.keychainAccountAppSecret),
              !id.isEmpty, !secret.isEmpty else {
            return nil
        }
        return QobuzAppCredentials(appId: id, appSecret: secret)
    }

    private func saveAppCredentialsToKeychain(_ creds: QobuzAppCredentials) {
        cachedCredentials = creds
        try? keychain.setString(creds.appId, forAccount: Self.keychainAccountAppId)
        try? keychain.setString(creds.appSecret, forAccount: Self.keychainAccountAppSecret)
    }
}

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
                    return .resolved(Self.makeResolvedStream(from: fileUrl, url: streamURL))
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

    private nonisolated static func makeResolvedStream(
        from fileUrl: QobuzFileUrlResponse,
        url streamURL: URL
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
            sourceName: "Qobuz"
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
