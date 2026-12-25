import CryptoKit
import Foundation
import OSLog
import ReChordCore
#if canImport(UIKit)
import UIKit
#endif

extension CanvasRepository {
    // MARK: - Pure Scoring & Matching Helpers (Testable, Android Parity)

    /// Validates that a Canvas media stream URL is HTTPS-only, public, and free of embedded credentials.
    internal static func isSafeCanvasMediaURL(_ url: URL) -> Bool {
        ModuleSandboxPolicy.isAllowedURL(url, allowPrivateLAN: false)
    }

    internal static func normalizeForMatch(_ raw: String) -> String {
        CanvasArtwork.normalizeForMatch(raw)
    }

    internal static func splitArtists(_ raw: String) -> [String] {
        CanvasArtwork.splitArtists(raw)
    }

    static func normalizedBoundaryWords(_ raw: String) -> String {
        var out = ""
        out.reserveCapacity(raw.count)
        var lastWasSpace = true
        for scalar in raw.lowercased().unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                out.unicodeScalars.append(scalar)
                lastWasSpace = false
            } else if !lastWasSpace {
                out.append(" ")
                lastWasSpace = true
            }
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    internal static func isCompilationAlbum(_ albumName: String, ignoringMarkersIn wanted: String? = nil) -> Bool {
        let targetWords = normalizedBoundaryWords(albumName)
        guard !targetWords.isEmpty else { return false }
        let paddedTarget = " \(targetWords) "
        let paddedWanted = wanted.map { " \(normalizedBoundaryWords($0)) " } ?? ""
        let markers = [
            "playlist", "set list", "essentials", "dj mix", "mixed",
            "apple music", "today s hits", "session",
            "greatest hits", "best of", "now that s what i call", "top hits",
            "essential", "anthology", "collection", "hits of", "party hits",
            "workout", "compilation", "various artists",
        ]
        return markers.contains { marker in
            let needle = " \(marker) "
            guard paddedTarget.contains(needle) else { return false }
            if !paddedWanted.isEmpty && paddedWanted.contains(needle) {
                return false
            }
            return true
        }
    }

    /// Android `AppleMusicCanvas.score` parity: exact artist gate, title + album match weights,
    /// and edition-word bonuses/penalties to prefer the matching studio release.
    internal static func scoreAppleHit(
        _ song: [String: Any],
        wantTitle: String,
        wantArtist: String,
        wantAlbum: String?
    ) -> Int? {
        guard let attrs = song["attributes"] as? [String: Any],
              let hitTitle = attrs["name"] as? String,
              let hitArtist = attrs["artistName"] as? String else {
            return nil
        }
        let hitAlbum = (attrs["albumName"] as? String) ?? ""
        if isCompilationAlbum(hitTitle, ignoringMarkersIn: wantTitle)
            || (!hitAlbum.isEmpty && isCompilationAlbum(hitAlbum, ignoringMarkersIn: wantAlbum ?? wantTitle)) {
            return nil
        }

        let wantArtists = splitArtists(wantArtist)
        let hitArtists = splitArtists(hitArtist)
        guard !wantArtists.isEmpty, !hitArtists.isEmpty else { return nil }
        guard wantArtists.allSatisfy({ want in hitArtists.contains(want) }) else {
            return nil
        }

        let normWantTitle = normalizeForMatch(wantTitle)
        let normHitTitle = normalizeForMatch(hitTitle)
        guard !normWantTitle.isEmpty, !normHitTitle.isEmpty else { return nil }

        var score = 10
        if normHitTitle == normWantTitle {
            score += 15
        } else if normHitTitle.contains(normWantTitle) || normWantTitle.contains(normHitTitle) {
            score += 7
        } else {
            score -= 10
        }

        if let wantAlbum, !wantAlbum.isEmpty, !hitAlbum.isEmpty {
            let normWantAlbum = CanvasArtwork.normalizeAlbumForMatch(wantAlbum)
            let normHitAlbum = CanvasArtwork.normalizeAlbumForMatch(hitAlbum)
            if !normWantAlbum.isEmpty && !normHitAlbum.isEmpty {
                if normHitAlbum == normWantAlbum {
                    score += 20
                } else if normHitAlbum.contains(normWantAlbum) || normWantAlbum.contains(normHitAlbum) {
                    score += 10
                }
            }
        }

        for word in editionWords {
            let inWanted = wantTitle.localizedCaseInsensitiveContains(word)
            let inHit = hitTitle.localizedCaseInsensitiveContains(word)
            if inWanted && inHit {
                score += 5
            } else if inHit {
                score -= 3
            }
        }

        if attrs["editorialVideo"] is [String: Any] {
            score += 2
        }
        return score
    }

    internal static func extractAppleMotionURLs(from video: [String: Any]) -> (primary: URL, alternate: URL?, tall: URL?)? {
        func link(_ key: String) -> URL? {
            guard let asset = video[key] as? [String: Any] else { return nil }
            let raw = (asset["video"] as? String)
                ?? (asset["videoUrl"] as? String)
                ?? (asset["hlsUrl"] as? String)
                ?? (asset["url"] as? String)
            guard let raw, !raw.isEmpty, let url = URL(string: raw), isSafeCanvasMediaURL(url) else { return nil }
            return url
        }

        let square = link("motionDetailSquare") ?? link("motionSquareVideo1x1")
        let raw = link("motionDetailRaw")
        let tall = link("motionDetailTall") ?? link("motionTallVideo3x4")
        guard let primary = square ?? raw ?? tall else { return nil }
        let alternate = [square, raw, tall].compactMap { $0 }.first(where: { $0 != primary })
        return (primary, alternate, tall)
    }

    internal static func extractAppleAlbumId(from song: [String: Any]) -> String? {
        if let rel = song["relationships"] as? [String: Any],
           let albums = rel["albums"] as? [String: Any],
           let data = albums["data"] as? [[String: Any]],
           let firstId = data.first?["id"] as? String,
           !firstId.isEmpty, !firstId.hasPrefix("pl.") {
            return firstId
        }
        guard let attrs = song["attributes"] as? [String: Any],
              let webURL = attrs["url"] as? String,
              let albumRange = webURL.range(of: "/album/") else {
            return nil
        }
        let after = String(webURL[albumRange.upperBound...])
        let beforeQuery = after.split(separator: "?").first.map(String.init) ?? after
        let tail = beforeQuery.split(separator: "/").last.map(String.init) ?? ""
        return (!tail.isEmpty && tail.allSatisfy(\.isNumber)) ? tail : nil
    }

    internal static func isTidalMatch(
        gotTitle: String,
        gotArtists: [String],
        wantTitle: String,
        wantArtist: String
    ) -> Bool {
        guard normalizeForMatch(gotTitle) == normalizeForMatch(wantTitle) else { return false }
        let wanted = splitArtists(wantArtist)
        let credited = gotArtists.flatMap(splitArtists)
        guard !wanted.isEmpty, !credited.isEmpty else { return false }
        return wanted.allSatisfy { w in credited.contains(w) }
    }

    internal static func tidalCoverURL(from coverId: String) -> URL? {
        let parts = coverId.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 5,
              parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy({ $0.isASCII && $0.isHexDigit }) }) else {
            return nil
        }
        guard let url = URL(string: "https://resources.tidal.com/videos/\(parts.joined(separator: "/"))/1280x1280.mp4"),
              isSafeCanvasMediaURL(url) else {
            return nil
        }
        return url
    }

    static func matches(regex: NSRegularExpression?, in text: String) -> [String] {
        guard let regex else { return [] }
        let ns = text as NSString
        var seen = Set<String>()
        var out: [String] = []
        for match in regex.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length)) {
            let val = ns.substring(with: match.range)
            if seen.insert(val).inserted {
                out.append(val)
            }
        }
        return out
    }

    static func decodeBase64URL(_ part: String) -> Data? {
        var b64 = part.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let rem = b64.count % 4
        if rem != 0 {
            b64.append(String(repeating: "=", count: 4 - rem))
        }
        return Data(base64Encoded: b64)
    }

    static func isAppleWebPlayerToken(_ jwt: String) -> Bool {
        let parts = jwt.split(separator: ".")
        guard parts.count >= 2,
              let hData = decodeBase64URL(String(parts[0])),
              let pData = decodeBase64URL(String(parts[1])),
              let header = String(data: hData, encoding: .utf8),
              let payload = String(data: pData, encoding: .utf8) else {
            return false
        }
        return header.contains("WebPlayKid") || payload.contains("AMPWebPlay")
    }

    static func jwtExpiry(_ jwt: String) -> Date? {
        let parts = jwt.split(separator: ".")
        guard parts.count >= 2,
              let pData = decodeBase64URL(String(parts[1])),
              let obj = (try? JSONSerialization.jsonObject(with: pData)) as? [String: Any],
              let exp = (obj["exp"] as? Double) ?? (obj["exp"] as? Int).map(Double.init) else {
            return nil
        }
        return Date(timeIntervalSince1970: exp)
    }
}
