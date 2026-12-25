// ReChordCore — Single-App-ID `rechord://` and `rechord-preview://` deep-link parser and route model.
// Pure Foundation value types (zero UI/Network deps) for deterministic unit testing.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation

/// Top-level tab destinations addressable via `rechord://tab/<name>` or `rechord://<name>`.
public enum ReChordDeepLinkTab: String, Sendable, Equatable, Hashable {
    case home
    case library
    case local
    case search
}

/// Online collection types addressable via `rechord://album/<id>`, `rechord://playlist/<id>`, or `rechord://artist/<id>`.
public enum ReChordDeepLinkCollectionKind: String, Sendable, Equatable, Hashable {
    case album
    case playlist
    case artist
}

/// Unique wrapper so opening the same `rechord://` deep link twice still triggers SwiftUI state observation.
public struct ReChordDeepLinkRequest: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let link: ReChordDeepLink

    public init(id: UUID = UUID(), link: ReChordDeepLink) {
        self.id = id
        self.link = link
    }
}

/// Parsed in-app `rechord://` (Prod) or `rechord-preview://` (Preview) deep link.
public enum ReChordDeepLink: Sendable, Equatable, Hashable {
    /// Allowed custom URL schemes accepted by `parse(_:)`.
    public static let supportedSchemes: Set<String> = ["rechord", "rechord-preview"]

    /// Listen Together invite (`rechord://party/<CODE>[?server=<URL>]`).
    case party(code: String, serverURL: String?)
    /// Direct track playback (`rechord://track/<videoId>`, `rechord://play/<videoId>`, `rechord://watch?v=<videoId>`).
    case track(videoId: String)
    /// Online album, playlist, or artist browse sheet (`rechord://album/<id>`, `rechord://playlist/<id>`, `rechord://artist/<id>`).
    case collection(kind: ReChordDeepLinkCollectionKind, browseId: String)
    /// Pre-populated playlist link import (`rechord://import?url=<https://...>`).
    case importPlaylist(url: URL)
    /// Switch active tab (`rechord://tab/<home|library|local|search>`).
    case tab(ReChordDeepLinkTab)

    /// True when handling this route requires online network access and must be blocked in `Local Only` mode.
    public var requiresOnlineMode: Bool {
        switch self {
        case .party, .track, .collection, .importPlaylist:
            return true
        case .tab:
            return false
        }
    }

    /// Parses a `rechord://` or `rechord-preview://` URL into a validated route, failing closed (`nil`) on unsupported schemes or malformed payloads.
    public static func parse(_ url: URL) -> ReChordDeepLink? {
        guard let scheme = url.scheme?.lowercased(), supportedSchemes.contains(scheme) else {
            return nil
        }
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              comps.user == nil,
              comps.password == nil,
              comps.port == nil else {
            return nil
        }
        let host = (comps.host ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !host.isEmpty, !containsControlOrWhitespace(host) else { return nil }

        let rawPathSegments = comps.path.split(separator: "/", omittingEmptySubsequences: true)
        var pathSegments: [String] = []
        pathSegments.reserveCapacity(rawPathSegments.count)
        for segment in rawPathSegments {
            let value = String(segment)
            guard !value.isEmpty, !containsControlOrWhitespace(value) else {
                return nil
            }
            pathSegments.append(value)
        }

        func queryValue(_ name: String) -> String? {
            comps.queryItems?
                .first(where: { $0.name.lowercased() == name })?
                .value?
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        switch host {
        case "party", "listen-together":
            guard pathSegments.count <= 1,
                  let rawCode = pathSegments.first ?? queryValue("code"),
                  let cleanCode = validatedPartyCode(rawCode) else {
                return nil
            }
            let rawServer = queryValue("server")
            let cleanServer: String?
            if let rawServer, !rawServer.isEmpty {
                guard let validatedServer = validatedPartyServerURL(rawServer) else {
                    return nil
                }
                cleanServer = validatedServer
            } else {
                cleanServer = nil
            }
            return .party(code: cleanCode, serverURL: cleanServer)

        case "track", "play", "watch":
            guard pathSegments.count <= 1,
                  let videoId = pathSegments.first ?? queryValue("v") ?? queryValue("id"),
                  isSafeIdentifier(videoId, maxLength: 64) else {
                return nil
            }
            return .track(videoId: videoId)

        case "album", "playlist", "artist":
            guard pathSegments.count <= 1,
                  let kind = ReChordDeepLinkCollectionKind(rawValue: host),
                  let browseId = pathSegments.first ?? queryValue("id") ?? queryValue("list"),
                  isSafeIdentifier(browseId, maxLength: 128) else {
                return nil
            }
            return .collection(kind: kind, browseId: browseId)

        case "import", "import-playlist":
            guard pathSegments.isEmpty,
                  let rawTarget = queryValue("url"),
                  !rawTarget.isEmpty,
                  rawTarget.count <= 2048,
                  !containsControlOrWhitespace(rawTarget),
                  let targetComps = URLComponents(string: rawTarget, encodingInvalidCharacters: false),
                  let targetScheme = targetComps.scheme?.lowercased(),
                  targetScheme == "https" || targetScheme == "http",
                  let targetHost = targetComps.host, !targetHost.isEmpty,
                  targetComps.user == nil && targetComps.password == nil,
                  let targetURL = targetComps.url else {
                return nil
            }
            return .importPlaylist(url: targetURL)

        case "tab":
            guard pathSegments.count <= 1,
                  let rawTab = (pathSegments.first ?? queryValue("name"))?.lowercased(),
                  let tab = ReChordDeepLinkTab(rawValue: rawTab) else {
                return nil
            }
            return .tab(tab)

        case "home", "library", "local", "search":
            guard pathSegments.isEmpty,
                  let tab = ReChordDeepLinkTab(rawValue: host) else {
                return nil
            }
            return .tab(tab)

        default:
            return nil
        }
    }

    private static func containsControlOrWhitespace(_ value: String) -> Bool {
        value.unicodeScalars.contains { scalar in
            scalar.value < 0x20 || scalar.value == 0x7F
                || CharacterSet.whitespacesAndNewlines.contains(scalar)
        }
    }

    private static func validatedPartyServerURL(_ raw: String) -> String? {
        guard raw.count <= 512,
              !containsControlOrWhitespace(raw),
              let serverComps = URLComponents(string: raw, encodingInvalidCharacters: false),
              let scheme = serverComps.scheme?.lowercased(),
              scheme == "https" || scheme == "wss" || scheme == "http" || scheme == "ws",
              let host = serverComps.host, !host.isEmpty,
              serverComps.user == nil,
              serverComps.password == nil,
              serverComps.query == nil,
              serverComps.fragment == nil,
              serverComps.url != nil else {
            return nil
        }
        return raw
    }

    private static func validatedPartyCode(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard trimmed.count == 6,
              trimmed.unicodeScalars.allSatisfy({ scalar in
                  (scalar.value >= 0x30 && scalar.value <= 0x39) || // 0-9
                  (scalar.value >= 0x41 && scalar.value <= 0x5A)    // A-Z
              }) else {
            return nil
        }
        return trimmed
    }

    private static func isSafeIdentifier(_ value: String, maxLength: Int) -> Bool {
        guard !value.isEmpty,
              value.count <= maxLength,
              value != ".",
              !value.contains("..") else {
            return false
        }
        return value.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 0x30 && v <= 0x39) || // 0-9
                   (v >= 0x41 && v <= 0x5A) || // A-Z
                   (v >= 0x61 && v <= 0x7A) || // a-z
                   v == 0x2D ||                // -
                   v == 0x5F ||                // _
                   v == 0x2E                   // .
        }
    }
}
