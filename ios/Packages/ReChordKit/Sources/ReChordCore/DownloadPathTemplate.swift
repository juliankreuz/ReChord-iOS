// ReChordCore — Pure parser, validator, and renderer for download folder/file path templates.
// Matches Android ReChord's `DownloadPathTemplate.kt` semantics and safety guarantees.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation

/// Pure parser, validator, and renderer for download folder/file path templates.
///
/// Folders are separated by `/`; the final segment is the file stem (extension
/// is appended by the caller). Empty tag values drop their adjacent separator,
/// empty folder segments are omitted (never `"Unknown"`), and every segment is
/// sanitised and capped in UTF-8 bytes to stay safely within filesystem limits.
public enum DownloadPathTemplate {
    public static let defaultTemplate = "{albumartist}/{album}/{artist} - {title}"
    public static let defaultPlaylistTemplate = "Playlists/{playlist}/{tracknumber} - {artist} - {title}"

    public static let songPresets: [String] = [
        defaultTemplate,
        "{artist} - {title}",
        "{albumartist}/{album}/{title}",
        "{albumartist}/{artist} - {album}/{artist} - {title}",
    ]

    public static let playlistPresets: [String] = [
        defaultPlaylistTemplate,
        "Playlists/{playlist}/{artist} - {title}",
    ]

    public static let allowedTags: [String] = [
        "artist",
        "albumartist",
        "title",
        "album",
        "tracknumber",
        "playlist",
    ]

    private static let allowedTagSet: Set<String> = Set(allowedTags)

    /// Maximum UTF-8 bytes per folder segment.
    public static let maxFolderBytes = 100
    /// Maximum UTF-8 bytes for the rendered file stem (leaves room for ` (n)` + `.ext`).
    public static let maxStemBytes = 180
    /// Hard filesystem ceiling for a single path component in UTF-8 bytes.
    public static let maxFileNameBytes = 255

    private static let reservedDeviceNames: Set<String> = [
        "CON", "PRN", "AUX", "NUL",
        "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
        "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9",
    ]

    private static let illegalCharScalars: Set<Unicode.Scalar> = Set(
        "\\/:*?\"<>|".unicodeScalars
    )

    private static let separatorScalars: Set<Unicode.Scalar> = Set(
        " \t\r\n-–—_.,".unicodeScalars
    )

    public struct Metadata: Sendable, Equatable {
        public let title: String
        public let artist: String
        public let albumArtist: String?
        public let album: String?
        public let trackNumber: Int?
        public let playlist: String?
        public let id: String

        public init(
            title: String,
            artist: String,
            albumArtist: String? = nil,
            album: String? = nil,
            trackNumber: Int? = nil,
            playlist: String? = nil,
            id: String = ""
        ) {
            self.title = title
            self.artist = artist
            self.albumArtist = albumArtist
            self.album = album
            self.trackNumber = trackNumber
            self.playlist = playlist
            self.id = id
        }
    }

    public struct RenderedPath: Sendable, Equatable {
        public let folders: [String]
        public let fileName: String

        public init(folders: [String], fileName: String) {
            self.folders = folders
            self.fileName = fileName
        }

        public var relativeFolder: String {
            folders.joined(separator: "/")
        }

        public var relativePath: String {
            folders.isEmpty ? fileName : "\(relativeFolder)/\(fileName)"
        }
    }

    public enum ValidationError: Sendable, Equatable {
        case empty
        case leadingSlash
        case trailingSlash
        case emptySegment
        case parentTraversal
        case driveOrSchemePrefix
        case unclosedBrace
        case strayClosingBrace
        case nestedBrace
        case emptyTag
        case unknownTag(found: String, suggestion: String?)
        case illegalCharacter(Character)
        case missingUniqueTag

        public var defaultMessage: String {
            switch self {
            case .empty:
                return "Template cannot be empty."
            case .leadingSlash:
                return "Template cannot start with /."
            case .trailingSlash:
                return "Template cannot end with / — it must end with a file name."
            case .emptySegment:
                return "Template cannot contain empty folder segments (//)."
            case .parentTraversal:
                return "Template cannot contain .. segments."
            case .driveOrSchemePrefix:
                return "Template cannot start with a drive letter or URI prefix."
            case .unclosedBrace:
                return "Unclosed { in template."
            case .strayClosingBrace:
                return "Unexpected } without matching {."
            case .nestedBrace:
                return "Nested { inside a tag is not allowed."
            case .emptyTag:
                return "Empty {} tag is not allowed."
            case let .unknownTag(found, suggestion):
                if let suggestion {
                    return "Unknown tag {\(found)}. Did you mean {\(suggestion)}?"
                }
                return "Unknown tag {\(found)}."
            case let .illegalCharacter(char):
                return "Character '\(char)' is not allowed in file or folder names."
            case .missingUniqueTag:
                return "The file name part must include {title}."
            }
        }
    }

    public enum ValidationWarning: Sendable, Equatable {
        case playlistTagInSongTemplate

        public var defaultMessage: String {
            switch self {
            case .playlistTagInSongTemplate:
                return "{playlist} is empty for single songs and albums; its folder segment will be skipped."
            }
        }
    }

    public struct ValidationResult: Sendable, Equatable {
        public let error: ValidationError?
        public let warning: ValidationWarning?

        public init(error: ValidationError? = nil, warning: ValidationWarning? = nil) {
            self.error = error
            self.warning = warning
        }

        public var isValid: Bool { error == nil }
    }

    private enum Token {
        case literal(String)
        case tag(String)
    }

    private struct ParsedSegment {
        let tokens: [Token]
        let error: ValidationError?
    }

    private struct ResolvedPart {
        let text: String
        let isTag: Bool
        let isEmptyTag: Bool
    }

    public static func validate(_ rawTemplate: String, isPlaylist: Bool = false) -> ValidationResult {
        let template = rawTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        if template.isEmpty { return ValidationResult(error: .empty) }
        if template.hasPrefix("/") { return ValidationResult(error: .leadingSlash) }
        if template.hasSuffix("/") { return ValidationResult(error: .trailingSlash) }
        if hasDriveOrSchemePrefix(template) {
            return ValidationResult(error: .driveOrSchemePrefix)
        }

        let segments = template.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        var usesPlaylistTag = false
        var lastSegmentHasUniqueTag = false

        for (index, segment) in segments.enumerated() {
            let trimmed = segment.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { return ValidationResult(error: .emptySegment) }
            if trimmed == ".." || trimmed == "." {
                return ValidationResult(error: .parentTraversal)
            }

            let parsed = parseSegment(segment)
            if let err = parsed.error { return ValidationResult(error: err) }

            for token in parsed.tokens {
                switch token {
                case let .literal(text):
                    if let bad = text.first(where: { isIllegalTemplateChar($0) }) {
                        return ValidationResult(error: .illegalCharacter(bad))
                    }
                case let .tag(name):
                    if !allowedTagSet.contains(name) {
                        return ValidationResult(
                            error: .unknownTag(found: name, suggestion: suggestTag(name))
                        )
                    }
                    if name == "playlist" { usesPlaylistTag = true }
                    if index == segments.count - 1 && name == "title" {
                        lastSegmentHasUniqueTag = true
                    }
                }
            }
        }

        if !lastSegmentHasUniqueTag {
            return ValidationResult(error: .missingUniqueTag)
        }

        let warning: ValidationWarning? = (!isPlaylist && usesPlaylistTag) ? .playlistTagInSongTemplate : nil
        return ValidationResult(error: nil, warning: warning)
    }

    /// Returns a validated template string, falling back to the default template if invalid or nil.
    public static func effective(_ template: String?, isPlaylist: Bool = false) -> String {
        let fallback = isPlaylist ? defaultPlaylistTemplate : defaultTemplate
        guard let raw = template?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return fallback
        }
        return validate(raw, isPlaylist: isPlaylist).isValid ? raw : fallback
    }

    /// Appends `{tagName}` with a clean space separator when needed.
    public static func insertTag(_ tagName: String, into text: String) -> String {
        let token = "{\(tagName)}"
        if text.isEmpty || text.hasSuffix("/") || text.hasSuffix(" ") || text.hasSuffix("-") {
            return text + token
        }
        return text + " " + token
    }

    /// Resolves `{albumartist}` for a track: explicit album artist first, then `song.albumArtist`,
    /// then lead credited artist, then display `song.artist`.
    public static func albumArtistFor(song: Song, explicitAlbumArtist: String? = nil) -> String? {
        if let explicit = explicitAlbumArtist?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            return explicit
        }
        if let local = song.albumArtist?.trimmingCharacters(in: .whitespacesAndNewlines), !local.isEmpty {
            return local
        }
        if let lead = song.artists.first?.name.trimmingCharacters(in: .whitespacesAndNewlines), !lead.isEmpty {
            return lead
        }
        let artist = song.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        return artist.isEmpty ? nil : artist
    }

    public static func metadataFor(
        song: Song,
        explicitAlbumArtist: String? = nil,
        playlistTitle: String? = nil,
        trackNumberOverride: Int? = nil
    ) -> Metadata {
        Metadata(
            title: song.title,
            artist: song.artist,
            albumArtist: albumArtistFor(song: song, explicitAlbumArtist: explicitAlbumArtist),
            album: song.albumName,
            trackNumber: trackNumberOverride ?? song.trackNumber,
            playlist: playlistTitle,
            id: song.videoId
        )
    }

    public static func render(
        template: String?,
        metadata: Metadata,
        extension ext: String,
        isPlaylist: Bool = false
    ) -> RenderedPath {
        let active = effective(template, isPlaylist: isPlaylist)
        let segments = active.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        var folders: [String] = []
        if segments.count > 1 {
            for segment in segments.dropLast() {
                let rendered = renderSegment(segment, metadata: metadata, maxBytes: maxFolderBytes)
                if !rendered.isEmpty {
                    folders.append(rendered)
                }
            }
        }
        let rawStem = segments.last.map { renderSegment($0, metadata: metadata, maxBytes: maxStemBytes) } ?? ""
        let stem: String
        if !rawStem.isEmpty {
            stem = rawStem
        } else {
            let fallbackId = truncateUTF8(sanitiseSegment(metadata.id), maxBytes: maxStemBytes)
            stem = fallbackId.isEmpty ? "track" : fallbackId
        }
        let sanitizedExtScalars = ext.unicodeScalars.filter { s in
            (s.value >= 48 && s.value <= 57) ||
                (s.value >= 65 && s.value <= 90) ||
                (s.value >= 97 && s.value <= 122)
        }
        let cleanExt = String(String.UnicodeScalarView(sanitizedExtScalars).prefix(16)).lowercased()
        let maxStemForExt = max(1, maxFileNameBytes - (cleanExt.isEmpty ? 0 : cleanExt.utf8.count + 1))
        let fittedStem = truncateUTF8(stem, maxBytes: min(maxStemBytes, maxStemForExt))
        let safeStem = fittedStem.isEmpty ? "track" : fittedStem
        let fileName = cleanExt.isEmpty ? safeStem : "\(safeStem).\(cleanExt)"
        return RenderedPath(folders: folders, fileName: fileName)
    }

    /// Live preview pair: `(withAlbum, withoutAlbum)`.
    public static func preview(template: String, isPlaylist: Bool) -> (withAlbum: String, withoutAlbum: String) {
        let withAlbum = Metadata(
            title: "Blinding Lights",
            artist: "The Weeknd",
            albumArtist: "The Weeknd",
            album: "After Hours",
            trackNumber: isPlaylist ? 1 : 9,
            playlist: isPlaylist ? "Gym Mix" : nil,
            id: "fHI8X4OXluQ"
        )
        let withoutAlbum = Metadata(
            title: "Blinding Lights",
            artist: "The Weeknd",
            albumArtist: "The Weeknd",
            album: nil,
            trackNumber: isPlaylist ? 1 : nil,
            playlist: isPlaylist ? "Gym Mix" : nil,
            id: "fHI8X4OXluQ"
        )
        return (
            render(template: template, metadata: withAlbum, extension: "m4a", isPlaylist: isPlaylist).relativePath,
            render(template: template, metadata: withoutAlbum, extension: "m4a", isPlaylist: isPlaylist).relativePath
        )
    }

    public static func sanitiseSegment(_ raw: String) -> String {
        var replaced = ""
        replaced.reserveCapacity(raw.count)
        for scalar in raw.unicodeScalars {
            if scalar.value < 0x20 || illegalCharScalars.contains(scalar) {
                replaced.append(" ")
            } else {
                replaced.unicodeScalars.append(scalar)
            }
        }
        let collapsed = replaced
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        let trimmed = trimDotsAndSpaces(collapsed)
        guard !trimmed.isEmpty else { return "" }
        let upper = trimmed.uppercased()
        let base = upper.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? upper
        return reservedDeviceNames.contains(base) ? "\(trimmed)_" : trimmed
    }

    /// Truncates `input` to at most `maxBytes` UTF-8 bytes without splitting Unicode scalars.
    public static func truncateUTF8(_ input: String, maxBytes: Int) -> String {
        guard maxBytes > 0, !input.isEmpty else { return "" }
        if input.utf8.count <= maxBytes { return input }
        var result = ""
        result.reserveCapacity(min(input.count, maxBytes))
        var bytes = 0
        for scalar in input.unicodeScalars {
            let scalarBytes = String(scalar).utf8.count
            if bytes + scalarBytes > maxBytes { break }
            result.unicodeScalars.append(scalar)
            bytes += scalarBytes
        }
        return trimTrailingDotsAndSpaces(result)
    }

    /// Allocates `stem (n).ext` guaranteed to stay within `maxBytes` UTF-8 bytes.
    public static func nextAvailableName(
        _ name: String,
        maxBytes: Int = maxFileNameBytes,
        taken: (String) -> Bool
    ) -> String {
        let stem: String
        let ext: String
        if let dotIdx = name.lastIndex(of: "."), dotIdx > name.startIndex {
            stem = String(name[..<dotIdx])
            ext = String(name[dotIdx...])
        } else {
            stem = name
            ext = ""
        }
        let safeMaxBytes = max(16, maxBytes)
        let boundedExt = ext.utf8.count < safeMaxBytes - 8 ? ext : ""
        let extBytes = boundedExt.utf8.count
        for suffix in 2...9_999 {
            let tag = " (\(suffix))"
            let allowedStemBytes = max(1, safeMaxBytes - extBytes - tag.utf8.count)
            let truncated = truncateUTF8(stem, maxBytes: allowedStemBytes)
            let fittedStem = truncated.isEmpty ? truncateUTF8("track", maxBytes: allowedStemBytes) : truncated
            let candidate = "\(fittedStem)\(tag)\(boundedExt)"
            if !taken(candidate) { return candidate }
        }
        let fallbackTag = " (\(UUID().uuidString.prefix(8).lowercased()))"
        let allowedStemBytes = max(1, safeMaxBytes - extBytes - fallbackTag.utf8.count)
        let truncated = truncateUTF8(stem, maxBytes: allowedStemBytes)
        let fittedStem = truncated.isEmpty ? truncateUTF8("track", maxBytes: allowedStemBytes) : truncated
        return "\(fittedStem)\(fallbackTag)\(boundedExt)"
    }

    // MARK: - Private helpers

    private static func renderSegment(_ segment: String, metadata: Metadata, maxBytes: Int) -> String {
        let tokens = parseSegment(segment).tokens
        guard !tokens.isEmpty else { return "" }

        let resolved: [ResolvedPart] = tokens.map { token in
            switch token {
            case let .literal(text):
                return ResolvedPart(text: text, isTag: false, isEmptyTag: false)
            case let .tag(name):
                let value = sanitiseSegment(valueForTag(name, metadata: metadata))
                return ResolvedPart(text: value, isTag: true, isEmptyTag: value.isEmpty)
            }
        }

        var kept: [ResolvedPart] = []
        var i = 0
        while i < resolved.count {
            let part = resolved[i]
            if part.isEmptyTag {
                let next = (i + 1 < resolved.count) ? resolved[i + 1] : nil
                let prev = kept.last
                if let next, !next.isTag, isSeparatorLiteral(next.text) {
                    i += 2
                    continue
                } else if let prev, !prev.isTag, isSeparatorLiteral(prev.text) {
                    kept.removeLast()
                }
                i += 1
                continue
            }
            kept.append(part)
            i += 1
        }

        while let first = kept.first, !first.isTag, isSeparatorLiteral(first.text) {
            kept.removeFirst()
        }
        while let last = kept.last, !last.isTag, isSeparatorLiteral(last.text) {
            kept.removeLast()
        }

        let joined = kept.map(\.text).joined()
        let sanitised = sanitiseSegment(joined)
        return truncateUTF8(sanitised, maxBytes: maxBytes)
    }

    private static func valueForTag(_ name: String, metadata: Metadata) -> String {
        switch name {
        case "artist":
            return metadata.artist
        case "albumartist":
            return metadata.albumArtist ?? ""
        case "title":
            return metadata.title
        case "album":
            return metadata.album ?? ""
        case "tracknumber":
            if let num = metadata.trackNumber, num > 0 {
                return String(format: "%02d", num)
            }
            return ""
        case "playlist":
            return metadata.playlist ?? ""
        default:
            return ""
        }
    }

    private static func parseSegment(_ segment: String) -> ParsedSegment {
        var tokens: [Token] = []
        var literal = ""
        var idx = segment.startIndex

        while idx < segment.endIndex {
            let ch = segment[idx]
            if ch == "{" {
                if !literal.isEmpty {
                    tokens.append(.literal(literal))
                    literal = ""
                }
                let afterOpen = segment.index(after: idx)
                guard let close = segment[afterOpen...].firstIndex(of: "}") else {
                    return ParsedSegment(tokens: [], error: .unclosedBrace)
                }
                let inner = String(segment[afterOpen..<close])
                if inner.contains("{") {
                    return ParsedSegment(tokens: [], error: .nestedBrace)
                }
                if inner.isEmpty {
                    return ParsedSegment(tokens: [], error: .emptyTag)
                }
                tokens.append(.tag(inner))
                idx = segment.index(after: close)
            } else if ch == "}" {
                return ParsedSegment(tokens: [], error: .strayClosingBrace)
            } else {
                literal.append(ch)
                idx = segment.index(after: idx)
            }
        }
        if !literal.isEmpty {
            tokens.append(.literal(literal))
        }
        return ParsedSegment(tokens: tokens, error: nil)
    }

    private static func isSeparatorLiteral(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        return text.unicodeScalars.allSatisfy { separatorScalars.contains($0) }
    }

    private static func isIllegalTemplateChar(_ ch: Character) -> Bool {
        for scalar in ch.unicodeScalars {
            if scalar.value < 0x20 { return true }
            if scalar != "/" && illegalCharScalars.contains(scalar) { return true }
        }
        return false
    }

    private static func hasDriveOrSchemePrefix(_ template: String) -> Bool {
        guard let colon = template.firstIndex(of: ":") else { return false }
        let prefix = template[..<colon]
        guard let first = prefix.unicodeScalars.first,
              (first.value >= 65 && first.value <= 90) || (first.value >= 97 && first.value <= 122) else {
            return false
        }
        return prefix.unicodeScalars.allSatisfy { s in
            (s.value >= 65 && s.value <= 90) ||
                (s.value >= 97 && s.value <= 122) ||
                (s.value >= 48 && s.value <= 57) ||
                s == "+" || s == "." || s == "-"
        }
    }

    private static func trimDotsAndSpaces(_ s: String) -> String {
        var result = s
        while let first = result.first, first == "." || first.isWhitespace {
            result.removeFirst()
        }
        return trimTrailingDotsAndSpaces(result)
    }

    private static func trimTrailingDotsAndSpaces(_ s: String) -> String {
        var result = s
        while let last = result.last, last == "." || last.isWhitespace {
            result.removeLast()
        }
        return result
    }

    private static func suggestTag(_ found: String) -> String? {
        let lower = found.lowercased()
        if lower == "track" || lower == "trackno" || lower == "tracknum" {
            return "tracknumber"
        }
        if let exact = allowedTags.first(where: { $0 == lower }) {
            return exact
        }
        var best: String?
        var bestDist = Int.max
        for candidate in allowedTags {
            let d = levenshtein(lower, candidate)
            if d < bestDist {
                bestDist = d
                best = candidate
            }
        }
        return bestDist <= 2 ? best : nil
    }

    private static func levenshtein(_ a: String, _ b: String) -> Int {
        if a == b { return 0 }
        let aChars = Array(a)
        let bChars = Array(b)
        if aChars.isEmpty { return bChars.count }
        if bChars.isEmpty { return aChars.count }
        var prev = Array(0...bChars.count)
        var curr = Array(repeating: 0, count: bChars.count + 1)
        for i in 1...aChars.count {
            curr[0] = i
            for j in 1...bChars.count {
                let cost = aChars[i - 1] == bChars[j - 1] ? 0 : 1
                curr[j] = min(curr[j - 1] + 1, prev[j] + 1, prev[j - 1] + cost)
            }
            swap(&prev, &curr)
        }
        return prev[bChars.count]
    }
}
