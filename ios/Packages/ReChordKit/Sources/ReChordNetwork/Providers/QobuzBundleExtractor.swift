import CryptoKit
import Foundation
import Observation
import ReChordCore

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
