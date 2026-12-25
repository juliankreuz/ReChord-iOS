// ReChordCore — Offline-safe Local Music favorite artist model & normalization helpers (Android v1.32.4 parity).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation

/// A Local Music artist or album-artist starred/favorited by the listener to their Library.
///
/// Persisted in `AppSettings` and exported/restored in `ReChordBackupCodec` v1 so favorites
/// work offline without signing in and survive local backups.
public struct FavoriteLocalArtist: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: String { browseId }
    public let browseId: String
    public let title: String
    public let thumbnailUrl: String?

    public init(browseId: String, title: String, thumbnailUrl: String? = nil) {
        self.browseId = browseId
        self.title = title
        self.thumbnailUrl = thumbnailUrl
    }

    /// Canonicalizes both iOS (`"artist::..."` / `"albumArtist::..."`) and Android (`"local_artist:..."` /
    /// `"local_album_artist:..."`) artist browse IDs onto the iOS canonical form so backups restored across
    /// platforms stay synced with Local Music tiles without duplicate Library cards.
    public static func canonicalBrowseId(_ browseId: String) -> String {
        let trimmed = browseId.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("local_artist:") {
            return "artist::" + String(trimmed.dropFirst("local_artist:".count))
        }
        if trimmed.hasPrefix("local:artist:") {
            return "artist::" + String(trimmed.dropFirst("local:artist:".count))
        }
        if trimmed.hasPrefix("local_album_artist:") {
            return "albumArtist::" + String(trimmed.dropFirst("local_album_artist:".count))
        }
        if trimmed.hasPrefix("local:albumArtist:") {
            return "albumArtist::" + String(trimmed.dropFirst("local:albumArtist:".count))
        }
        return trimmed
    }

    /// Returns true if `browseId` identifies a Local Music artist or album-artist group
    /// (supports both iOS `"artist::..."` / `"albumArtist::..."` and Android `"local_artist:"` / `"local_album_artist:"` prefixes).
    public static func isValidArtistBrowseId(_ browseId: String) -> Bool {
        let canonical = canonicalBrowseId(browseId)
        guard !canonical.isEmpty else { return false }
        let prefixes = ["artist::", "albumArtist::"]
        for prefix in prefixes where canonical.hasPrefix(prefix) {
            return canonical.count > prefix.count
        }
        return false
    }

    /// Normalizes a list of favorite local artists, canonicalizing cross-platform IDs and dropping invalid IDs, blank titles, and duplicates while preserving order.
    public static func sanitize(_ artists: [FavoriteLocalArtist]) -> [FavoriteLocalArtist] {
        var seen = Set<String>()
        var result: [FavoriteLocalArtist] = []
        result.reserveCapacity(artists.count)
        for entry in artists {
            let id = canonicalBrowseId(entry.browseId)
            let title = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isValidArtistBrowseId(id), !title.isEmpty, seen.insert(id).inserted else {
                continue
            }
            let thumb = entry.thumbnailUrl?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            result.append(FavoriteLocalArtist(
                browseId: id,
                title: title,
                thumbnailUrl: (thumb?.isEmpty == false) ? thumb : nil
            ))
        }
        return result
    }

    /// Toggles `artist` in `current`: removes when present by canonical `browseId`, or prepends (newest first) when absent.
    public static func toggled(
        in current: [FavoriteLocalArtist],
        artist: FavoriteLocalArtist
    ) -> [FavoriteLocalArtist] {
        let id = canonicalBrowseId(artist.browseId)
        guard isValidArtistBrowseId(id) else { return current }
        if current.contains(where: { canonicalBrowseId($0.browseId) == id }) {
            return current.filter { canonicalBrowseId($0.browseId) != id }
        }
        let title = artist.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return current }
        let thumb = artist.thumbnailUrl?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = FavoriteLocalArtist(
            browseId: id,
            title: title,
            thumbnailUrl: (thumb?.isEmpty == false) ? thumb : nil
        )
        return [normalized] + current
    }

    /// Encodes `artists` into a compact JSON string matching Android's `favorite_local_artists_json` format.
    public static func encodeJSONString(_ artists: [FavoriteLocalArtist]) -> String {
        guard let data = try? JSONEncoder().encode(sanitize(artists)),
              let text = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return text
    }

    /// Decodes a JSON string of favorite local artists, returning `nil` when `raw` is missing, blank, or invalid JSON.
    public static func decodeJSONStringStrict(_ raw: String?) -> [FavoriteLocalArtist]? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([FavoriteLocalArtist].self, from: data) else {
            return nil
        }
        return sanitize(decoded)
    }

    /// Decodes a JSON string of favorite local artists, returning an empty array on invalid input.
    public static func decodeJSONString(_ raw: String?) -> [FavoriteLocalArtist] {
        decodeJSONStringStrict(raw) ?? []
    }
}
