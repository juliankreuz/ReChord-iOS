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
}
