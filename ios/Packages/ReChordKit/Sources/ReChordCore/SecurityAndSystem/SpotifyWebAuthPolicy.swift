// ReChordCore — Pure HTTPS allowlist & sp_dc extraction policy for Spotify web sign-in
// (Android SpotifyLoginScreen.kt parity). Zero UIKit/WebKit dependencies.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation

public enum SpotifyWebAuthPolicy {
    /// Spotify Accounts login URL redirecting back into the Spotify Web Player upon sign-in.
    public static let loginURLString =
        "https://accounts.spotify.com/login?continue=https%3A%2F%2Fopen.spotify.com%2F"

    public static var loginURL: URL {
        // Guaranteed valid constant HTTPS URL.
        URL(string: loginURLString)!
    }

    /// Allowed HTTPS host suffixes matching Android `SpotifyLoginScreen.kt` plus iOS WebView OAuth/captcha CDNs.
    public static let allowedLoginHostSuffixes: [String] = [
        "spotify.com",
        "scdn.co",
        "google.com",
        "gstatic.com",
        "googleapis.com",
        "facebook.com",
        "fbcdn.net",
        "apple.com",
        "icloud.com",
        "recaptcha.net",
        "hcaptcha.com",
        "cloudflare.com",
    ]

    /// Cookie / website-data domains scoped strictly to Spotify so signing in or disconnecting
    /// never clears YouTube Music, Qobuz, or Discord WebView sessions.
    public static let spotifySessionHostSuffixes: [String] = [
        "spotify.com",
        "scdn.co",
    ]

    /// Returns `true` when `url` is an HTTPS URL belonging to Spotify or an allowed OAuth/login provider.
    public static func isAllowedLoginURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              !host.isEmpty else {
            return false
        }
        return matchesAnySuffix(host: host, suffixes: allowedLoginHostSuffixes)
    }

    /// Returns `true` when `url` has landed on the Spotify Web Player (`https://open.spotify.com/...`)
    /// or Spotify Accounts post-login status page (`https://accounts.spotify.com/.../status`).
    public static func isSpotifyWebPlayerURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased() else {
            return false
        }
        if host == "open.spotify.com" {
            return true
        }
        if host == "accounts.spotify.com" {
            let path = url.path.lowercased()
            return path == "/status" || path.hasSuffix("/status")
        }
        return false
    }

    /// Returns `true` when a cookie domain or website-data display name belongs strictly to Spotify.
    public static func isSpotifySessionDomain(_ domain: String) -> Bool {
        let normalized = domain
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !normalized.isEmpty else { return false }
        return matchesAnySuffix(host: normalized, suffixes: spotifySessionHostSuffixes)
    }

    /// Extracts a non-empty `sp_dc` session token strictly from Spotify-domain cookies,
    /// filtering out expired cookies when an expiry date is present.
    public static func extractSpDcToken(
        from cookies: [(name: String, value: String, domain: String, expiresDate: Date?)],
        now: Date = Date()
    ) -> String? {
        let unexpired = cookies.compactMap { cookie -> (name: String, value: String, domain: String)? in
            if let expiresDate = cookie.expiresDate, expiresDate <= now {
                return nil
            }
            return (name: cookie.name, value: cookie.value, domain: cookie.domain)
        }
        return extractSpDcToken(from: unexpired)
    }

    /// Extracts a non-empty `sp_dc` session token strictly from `spotify.com` domain cookies.
    public static func extractSpDcToken(
        from cookies: [(name: String, value: String, domain: String)]
    ) -> String? {
        var fallbackCandidate: String?
        for cookie in cookies {
            guard cookie.name == "sp_dc" else { continue }
            let normalizedDomain = cookie.domain
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
                .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            guard normalizedDomain == "spotify.com" || normalizedDomain.hasSuffix(".spotify.com") else {
                continue
            }
            let rawValue = cookie.value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let value = validatedSpDcToken(rawValue) else { continue }
            if normalizedDomain == "spotify.com" || normalizedDomain == "open.spotify.com" {
                return value
            }
            if fallbackCandidate == nil {
                fallbackCandidate = value
            }
        }
        return fallbackCandidate
    }

    /// Normalizes a manually pasted `sp_dc` token or full `Cookie` header containing `sp_dc=...`.
    /// Rejects non-`sp_dc` cookie pairs and any token containing embedded whitespace, control characters, or semicolons.
    public static func normalizeManualSpDcInput(_ raw: String) -> String? {
        var candidate = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.isEmpty else { return nil }

        // Strip an optional leading "Cookie:" HTTP request header prefix (case-insensitive).
        if candidate.lowercased().hasPrefix("cookie:") {
            candidate = String(candidate.dropFirst("cookie:".count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !candidate.isEmpty else { return nil }
        }

        // Handle full Cookie header pastes such as "sp_t=abc; sp_dc=AQ...; sp_key=xyz"
        // or single "sp_dc=AQ..." pairs.
        if candidate.contains(";") || candidate.contains("=") {
            var sawSpDcPair = false
            for part in candidate.split(separator: ";") {
                let piece = part.trimmingCharacters(in: .whitespacesAndNewlines)
                if piece.hasPrefix("sp_dc=") {
                    sawSpDcPair = true
                    let value = String(piece.dropFirst("sp_dc=".count))
                        .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'")))
                    if value.isEmpty {
                        // Skip cleared host-only pairs like `sp_dc=; sp_dc=AQB...`.
                        continue
                    }
                    if let valid = validatedSpDcToken(value) {
                        return valid
                    }
                    return nil
                }
            }
            if sawSpDcPair || candidate.contains(";") {
                return nil
            }
            // Strip matching outer quotes before inspecting trailing Base64 `=` / `==` padding.
            let unquoted = candidate.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            if let eqIdx = unquoted.firstIndex(of: "=") {
                let suffix = unquoted[eqIdx...]
                let isTrailingBase64Padding = eqIdx > unquoted.startIndex
                    && suffix.count <= 2
                    && suffix.allSatisfy { $0 == "=" }
                if !isTrailingBase64Padding {
                    return nil
                }
            }
            return validatedSpDcToken(unquoted)
        }

        let cleaned = candidate.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        return validatedSpDcToken(cleaned)
    }

    private static func validatedSpDcToken(_ token: String) -> String? {
        guard !token.isEmpty else { return nil }
        let forbidden = CharacterSet.whitespacesAndNewlines
            .union(.controlCharacters)
            .union(CharacterSet(charactersIn: ";"))
        guard token.rangeOfCharacter(from: forbidden) == nil else {
            return nil
        }
        return token
    }

    private static func matchesAnySuffix(host: String, suffixes: [String]) -> Bool {
        suffixes.contains { suffix in
            host == suffix || host.hasSuffix("." + suffix)
        }
    }
}
