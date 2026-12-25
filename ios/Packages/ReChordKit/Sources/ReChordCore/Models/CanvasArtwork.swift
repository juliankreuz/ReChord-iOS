// ReChordCore — Animated cover art / Canvas domain models (Android CanvasArtwork parity).
// Zero UIKit/SwiftUI/AVFoundation dependencies.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation

/// Source provider that supplied an animated cover art stream.
public enum CanvasSource: String, Codable, Sendable, Equatable, Hashable {
    case apple
    case tidal
    case community
    case other
}

/// Resolved animated cover art (motion artwork / canvas loop) for a track.
/// Mirrors Android `CanvasArtwork.kt`.
public struct CanvasArtwork: Codable, Sendable, Equatable, Hashable {
    /// Primary square (1:1) animated video stream URL (HLS `.m3u8` or `.mp4`).
    public let url: URL
    /// Optional fallback stream URL used if the primary stream fails to load.
    public let fallbackURL: URL?
    /// Optional tall portrait (3:4 / 9:16) motion stream URL for full-bleed Portrait Default skin.
    public let portraitURL: URL?
    public let title: String?
    public let artist: String?
    public let album: String?
    public let source: CanvasSource

    public init(
        url: URL,
        fallbackURL: URL? = nil,
        portraitURL: URL? = nil,
        title: String? = nil,
        artist: String? = nil,
        album: String? = nil,
        source: CanvasSource = .apple
    ) {
        self.url = url
        self.fallbackURL = fallbackURL
        self.portraitURL = portraitURL
        self.title = title
        self.artist = artist
        self.album = album
        self.source = source
    }

    /// Returns the preferred stream URL for the requested framing (`preferPortrait` uses tall artwork when available).
    public func preferredURL(preferPortrait: Bool) -> URL {
        if preferPortrait, let portraitURL {
            return portraitURL
        }
        return url
    }

    /// Returns the fallback URL if the initial URL fails (acyclic order: portrait -> square -> explicit fallback).
    public func nextFallbackURL(after failedURL: URL) -> URL? {
        if let portraitURL, failedURL == portraitURL, url != portraitURL {
            return url
        }
        if failedURL == url, let fallbackURL, fallbackURL != url, fallbackURL != portraitURL {
            return fallbackURL
        }
        return nil
    }

    /// Verifies that this resolved clip genuinely belongs to the requested track (Android `CanvasArtwork.matches` parity).
    /// Title and credited artists must match once punctuation, case, accents, and packaging noise are stripped.
    /// Album is only enforced when both sides provide one (with Apple's trailing `- Single` / `- EP` normalized).
    public func matches(wantTitle: String, wantArtist: String, wantAlbum: String?) -> Bool {
        let cleanedWantTitle = Self.cleanTitleForLookup(wantTitle)
        let normWantTitle = Self.normalizeForMatch(cleanedWantTitle)
        let titleOK: Bool
        if let title, !normWantTitle.isEmpty {
            let normTitle = Self.normalizeForMatch(Self.cleanTitleForLookup(title))
            titleOK = normTitle == normWantTitle
        } else {
            titleOK = true
        }

        let cleanedWantArtist = Self.cleanArtistForLookup(wantArtist)
        let wantArtists = Self.splitArtists(cleanedWantArtist)
        let artistOK: Bool
        if let artist, !wantArtists.isEmpty {
            let ourArtists = Self.splitArtists(artist)
            artistOK = !ourArtists.isEmpty && wantArtists.allSatisfy { want in
                ourArtists.contains(want)
            }
        } else {
            artistOK = true
        }

        let albumOK: Bool
        if let album, !album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let wantAlbum, !wantAlbum.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let normAlbum = Self.normalizeAlbumForMatch(album)
            let normWantAlbum = Self.normalizeAlbumForMatch(wantAlbum)
            albumOK = normAlbum.isEmpty || normWantAlbum.isEmpty || normAlbum == normWantAlbum
        } else {
            albumOK = true
        }

        return titleOK && artistOK && albumOK
    }

    // MARK: - Lookup Cleanup & Matching Normalization (Android CanvasRepository + CanvasArtwork parity)

    private static let trackNumberPrefixRegex = try? NSRegularExpression(
        pattern: #"^\d{1,3}\s*(?:[-._)]\s+)"#,
        options: []
    )
    private static let lookupNoiseRegex = try? NSRegularExpression(
        pattern: #"\((?:from|official|lyrical|video|audio)[^)]*\)|\[[^\]]*\]|\b(?:official (?:video|audio|music video)|lyrical|full song|4k video)\b"#,
        options: [.caseInsensitive]
    )
    private static let artistCreditSplitRegex = try? NSRegularExpression(
        pattern: #"(?:\s*;\s*|\s+/\s+|\s+\bfeat\.?\b|\s+\bft\.?\b|\s+\bfeaturing\b)"#,
        options: [.caseInsensitive]
    )
    private static let bracketedSuffixRegex = try? NSRegularExpression(
        pattern: #"\s*[\(\[][^\)\]]*[\)\]]"#,
        options: []
    )
    private static let nonAlnumRegex = try? NSRegularExpression(
        pattern: #"[^\p{L}\p{N}]+"#,
        options: []
    )
    private static let artistSeparatorRegex = try? NSRegularExpression(
        pattern: #"(?:\s*,\s*|\s*&\s*|\s*·\s*|\s*•\s*|\s*;\s*|\s+×\s+|\s+x\s+|\bfeat\.?\b|\bft\.?\b|\bfeaturing\b|\bwith\b)"#,
        options: [.caseInsensitive]
    )
    private static let releaseSuffixRegex = try? NSRegularExpression(
        pattern: #"\s*-\s*(?:single|ep)\s*$"#,
        options: [.caseInsensitive]
    )

    /// Strips YouTube Music packaging (`(Official Video)`, `[Audio]`, `| ...`, track-number prefixes)
    /// before searching catalog providers or verifying matches.
    public static func cleanTitleForLookup(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let withoutPrefix: String
        if let regex = trackNumberPrefixRegex {
            withoutPrefix = regex.stringByReplacingMatches(
                in: trimmed,
                options: [],
                range: NSRange(trimmed.startIndex..., in: trimmed),
                withTemplate: ""
            )
        } else {
            withoutPrefix = trimmed
        }
        return cleanNoise(withoutPrefix)
    }

    /// Strips collaborator suffixes (`;`, `/`, `feat.`, `ft.`, `featuring`) and video noise from artist credits
    /// so catalog search terms stay focused on the primary credited artist.
    public static func cleanArtistForLookup(_ raw: String) -> String {
        let base = cleanNoise(raw)
        guard !base.isEmpty else { return "" }
        let primary: String
        if let regex = artistCreditSplitRegex,
           let firstMatch = regex.firstMatch(in: base, options: [], range: NSRange(base.startIndex..., in: base)),
           let splitRange = Range(firstMatch.range, in: base) {
            primary = String(base[..<splitRange.lowerBound])
        } else {
            primary = base
        }
        let trailingPunct = CharacterSet(charactersIn: ",;/&-\t\n\r ")
        let cleaned = primary.trimmingCharacters(in: trailingPunct)
        return cleaned.isEmpty ? base : cleaned
    }

    /// Strips diacritics, case, bracketed suffixes, and punctuation while preserving Unicode letters & digits
    /// so international/CJK/Korean/Cyrillic tracks match cleanly.
    public static func normalizeForMatch(_ raw: String) -> String {
        let folded = raw.folding(
            options: [.diacriticInsensitive, .caseInsensitive],
            locale: Locale(identifier: "en_US_POSIX")
        )
        let withoutBrackets: String
        if let regex = bracketedSuffixRegex {
            let stripped = regex.stringByReplacingMatches(
                in: folded,
                options: [],
                range: NSRange(folded.startIndex..., in: folded),
                withTemplate: ""
            )
            withoutBrackets = stripped.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? folded : stripped
        } else {
            withoutBrackets = folded
        }
        let alnumOnly: String
        if let regex = nonAlnumRegex {
            alnumOnly = regex.stringByReplacingMatches(
                in: withoutBrackets,
                options: [],
                range: NSRange(withoutBrackets.startIndex..., in: withoutBrackets),
                withTemplate: " "
            )
        } else {
            alnumOnly = withoutBrackets
        }
        return alnumOnly.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Normalizes album names for comparison, stripping Apple Music's trailing `- Single` / `- EP` tags.
    public static func normalizeAlbumForMatch(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let withoutReleaseSuffix: String
        if let regex = releaseSuffixRegex {
            let stripped = regex.stringByReplacingMatches(
                in: trimmed,
                options: [],
                range: NSRange(trimmed.startIndex..., in: trimmed),
                withTemplate: ""
            )
            withoutReleaseSuffix = stripped.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? trimmed : stripped
        } else {
            withoutReleaseSuffix = trimmed
        }
        return normalizeForMatch(withoutReleaseSuffix)
    }

    /// Splits a multi-artist credit string into normalized individual artist names.
    public static func splitArtists(_ raw: String) -> [String] {
        let folded = raw.folding(
            options: [.diacriticInsensitive, .caseInsensitive],
            locale: Locale(identifier: "en_US_POSIX")
        )
        guard !folded.isEmpty else { return [] }
        let separated: String
        if let regex = artistSeparatorRegex {
            separated = regex.stringByReplacingMatches(
                in: folded,
                options: [],
                range: NSRange(folded.startIndex..., in: folded),
                withTemplate: "\u{001F}"
            )
        } else {
            separated = folded
        }
        return separated
            .split(separator: "\u{001F}")
            .map { normalizeForMatch(String($0)) }
            .filter { !$0.isEmpty }
    }

    private static func cleanNoise(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let withoutNoise: String
        if let regex = lookupNoiseRegex {
            withoutNoise = regex.stringByReplacingMatches(
                in: trimmed,
                options: [],
                range: NSRange(trimmed.startIndex..., in: trimmed),
                withTemplate: " "
            )
        } else {
            withoutNoise = trimmed
        }
        let beforePipe = withoutNoise.components(separatedBy: " | ").first ?? withoutNoise
        let collapsed = beforePipe.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return collapsed.isEmpty ? trimmed : collapsed
    }
}
