import Foundation
import ReChordCore

extension InnerTubeParser {
    struct RunCredits {
        let artistDisplay: String?
        let artistRefs: [ArtistRef]
        let albumId: String?
        let albumTitle: String?
        let showName: String?
    }

    static let metadataTypeWords: Set<String> = [
        "song", "video", "single", "ep", "album", "podcast", "episode", "playlist",
    ]

    static let tallyRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"^\s*\d[\d.,\s]*[kmb]?\s+(?:plays?|views?|listeners?|songs?|tracks?|episodes?|subscribers?|months?|years?|weeks?|days?|hours?|minutes?)\b"#,
        options: [.caseInsensitive]
    )

    static let yearRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"^(?:19|20)\d{2}$"#,
        options: []
    )

    static func isSeparatorText(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed == "•" || trimmed == "·" || trimmed == "|"
    }

    static func splitMetadataParts(_ raw: String) -> [String] {
        raw
            .replacingOccurrences(of: " · ", with: " • ")
            .components(separatedBy: " • ")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    static func extractRuns(from node: Any?) -> [[String: Any]] {
        guard let dict = node as? [String: Any],
              let runs = dict["runs"] as? [[String: Any]] else {
            return []
        }
        return runs
    }

    static func flexColumnRuns(_ flexColumns: [[String: Any]], startingAt startIndex: Int) -> [[String: Any]] {
        guard flexColumns.count > startIndex else { return [] }
        var out: [[String: Any]] = []
        for idx in startIndex..<flexColumns.count {
            if let renderer = flexColumns[idx]["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any] {
                let runs = extractRuns(from: renderer["text"])
                if !runs.isEmpty {
                    if !out.isEmpty {
                        out.append(["text": " • "])
                    }
                    out.append(contentsOf: runs)
                }
            }
        }
        return out
    }

    static func runPageClassification(_ run: [String: Any]) -> (kind: String, browseId: String)? {
        guard let nav = run["navigationEndpoint"] as? [String: Any],
              let browse = nav["browseEndpoint"] as? [String: Any],
              let browseId = browse["browseId"] as? String, !browseId.isEmpty else {
            return nil
        }
        let pageType = ((browse["browseEndpointContextSupportedConfigs"] as? [String: Any])?[
            "browseEndpointContextMusicConfig"
        ] as? [String: Any])?["pageType"] as? String
        if pageType == "MUSIC_PAGE_TYPE_ALBUM" || browseId.hasPrefix("MPRE") || browseId.hasPrefix("OLAK") {
            return ("album", browseId)
        }
        if pageType == "MUSIC_PAGE_TYPE_ARTIST"
            || pageType == "MUSIC_PAGE_TYPE_USER_CHANNEL"
            || pageType == "MUSIC_PAGE_TYPE_LIBRARY_ARTIST"
            || browseId.hasPrefix("UC")
            || browseId.hasPrefix("MPLA") {
            return ("artist", browseId)
        }
        if pageType == "MUSIC_PAGE_TYPE_PODCAST_SHOW_DETAIL_PAGE" || browseId.hasPrefix("MPSPP") {
            return ("show", browseId)
        }
        return nil
    }

    /// Mirrors Android `InnertubeParser.artistNamesFromRuns` + `creditsOf`:
    /// captures linked artist runs AND any unlinked collaborator names sharing the same bullet group
    /// (e.g. `"Artist A, Unlinked Collaborator & Artist B • Album • 3:45"`).
    static func artistCreditsFromRuns(_ runs: [[String: Any]]) -> RunCredits {
        guard !runs.isEmpty else {
            return RunCredits(artistDisplay: nil, artistRefs: [], albumId: nil, albumTitle: nil, showName: nil)
        }

        // Partition runs into bullet-delimited groups (` • ` / ` · `).
        var groups: [[[String: Any]]] = [[]]
        for run in runs {
            let text = (run["text"] as? String) ?? ""
            if isSeparatorText(text) {
                if !groups[groups.count - 1].isEmpty {
                    groups.append([])
                }
            } else {
                groups[groups.count - 1].append(run)
            }
        }

        var artistRefs: [ArtistRef] = []
        var seenArtistIds = Set<String>()
        var artistNames: [String] = []
        var seenNames = Set<String>()
        var albumId: String?
        var albumTitle: String?
        var showName: String?

        for group in groups {
            var groupHasArtistLink = false
            for run in group {
                let text = ((run["text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                if let cls = runPageClassification(run) {
                    switch cls.kind {
                    case "artist":
                        groupHasArtistLink = true
                        if seenArtistIds.insert(cls.browseId).inserted {
                            artistRefs.append(ArtistRef(name: text, browseId: cls.browseId))
                        }
                    case "album":
                        if albumId == nil {
                            albumId = cls.browseId
                            albumTitle = text
                        }
                    case "show":
                        if showName == nil {
                            showName = text
                        }
                    default:
                        break
                    }
                }
            }

            if groupHasArtistLink {
                for run in group {
                    let raw = (run["text"] as? String) ?? ""
                    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty || trimmed == "," || trimmed == "&" || trimmed == "and" { continue }
                    if let cls = runPageClassification(run) {
                        guard cls.kind == "artist" else { continue }
                        // Preserve linked artist names verbatim (e.g. "Simon & Garfunkel", "Earth, Wind & Fire", "10 Years").
                        let key = trimmed.lowercased()
                        if seenNames.insert(key).inserted {
                            artistNames.append(trimmed)
                        }
                        continue
                    }
                    // Split unlinked collaborator runs like ", Collaborator" or " & Collaborator" cleanly.
                    let pieces = trimmed
                        .components(separatedBy: CharacterSet(charactersIn: ",&"))
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty && !isNonArtistSegment($0) }
                    for piece in pieces {
                        let key = piece.lowercased()
                        if seenNames.insert(key).inserted {
                            artistNames.append(piece)
                        }
                    }
                }
            }
        }

        let display: String?
        if !artistNames.isEmpty {
            display = artistNames.joined(separator: ", ")
        } else if !artistRefs.isEmpty {
            display = artistRefs.map(\.name).joined(separator: ", ")
        } else {
            display = nil
        }

        return RunCredits(
            artistDisplay: display,
            artistRefs: artistRefs,
            albumId: albumId,
            albumTitle: albumTitle,
            showName: showName
        )
    }

    /// Extracts page-level artist fallback credit from Album/Single/EP or Artist page headers
    /// (mirrors Android `InnertubeParser.pageCredit`), so track rows that omit the artist column
    /// never display `"Unknown Artist"`.
    static func extractPageHeaderArtistCredit(_ root: [String: Any]) -> String? {
        // 1. Artist pages (`musicImmersiveHeaderRenderer` / `musicVisualHeaderRenderer`): title IS the artist.
        let artistHeaderKeys = ["musicImmersiveHeaderRenderer", "musicVisualHeaderRenderer"]
        for key in artistHeaderKeys {
            if let header = findFirstDictionary(forKey: key, in: root),
               let name = runsText(header["title"])?.trimmingCharacters(in: .whitespacesAndNewlines),
               !name.isEmpty {
                return name
            }
        }

        // 2. Album / Single / EP detail headers (`straplineTextOne` or `subtitle` runs).
        // Never treat Playlist / Mix headers as track artist fallbacks (their strapline is the curator/owner).
        let releaseHeaderKeys = [
            "musicResponsiveHeaderRenderer",
            "musicDetailHeaderRenderer",
        ]
        for key in releaseHeaderKeys {
            guard let header = findFirstDictionary(forKey: key, in: root) else { continue }
            let subtitleParts = splitMetadataParts(runsText(header["subtitle"]) ?? "")
            let isPlaylistOrMixHeader = subtitleParts.contains { part in
                let lower = part.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                return lower == "playlist" || lower.hasSuffix(" playlist") || lower == "mix"
            }
            if isPlaylistOrMixHeader { continue }
            let candidateFields = ["straplineTextOne", "subtitle"]
            for field in candidateFields {
                let runs = extractRuns(from: header[field])
                if !runs.isEmpty {
                    let credits = artistCreditsFromRuns(runs)
                    if let display = credits.artistDisplay, !display.isEmpty {
                        return display
                    }
                    if field == "straplineTextOne" {
                        let parts = splitMetadataParts(runsText(header[field]) ?? "")
                        let filtered = parts.filter { !isNonArtistSegment($0) }
                        if let first = filtered.first, !first.isEmpty {
                            return first
                        }
                    }
                }
            }
        }
        return nil
    }

    /// Extracts a 4-digit release year from an album/single/EP detail header subtitle
    /// (e.g. `"Album • 2024"` -> `2024`), skipping playlist/mix headers.
    static func extractAlbumHeaderYear(_ root: [String: Any]) -> Int? {
        let releaseHeaderKeys = [
            "musicResponsiveHeaderRenderer",
            "musicDetailHeaderRenderer",
        ]
        for key in releaseHeaderKeys {
            guard let header = findFirstDictionary(forKey: key, in: root) else { continue }
            let subtitleRaw = runsText(header["subtitle"]) ?? ""
            let subtitleParts = splitMetadataParts(subtitleRaw)
            let isPlaylistOrMixHeader = subtitleParts.contains { part in
                let lower = part.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                return lower == "playlist" || lower.hasSuffix(" playlist") || lower == "mix"
            }
            if isPlaylistOrMixHeader { continue }
            for part in subtitleParts {
                let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
                if let year = ReleaseDateParser.parseYear(trimmed), trimmed.count == 4 {
                    return year
                }
            }
        }
        return nil
    }

    static func isNonArtistSegment(_ part: String) -> Bool {
        let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        let lower = trimmed.lowercased()
        if metadataTypeWords.contains(lower) { return true }
        if parseDurationText(trimmed) != nil { return true }
        if lower.contains("plays") || lower.contains("views") || lower.contains("listeners")
            || lower.contains("subscribers") || lower.contains("monthly audience") {
            return true
        }
        let range = NSRange(trimmed.startIndex..., in: trimmed)
        if let yearRegex, yearRegex.firstMatch(in: trimmed, options: [], range: range) != nil {
            return true
        }
        if let tallyRegex, tallyRegex.firstMatch(in: trimmed, options: [], range: range) != nil {
            return true
        }
        return false
    }

    static func extractArtistFromParts(_ parts: [String], fallbackArtist: String? = nil) -> String {
        extractArtistAndAlbumFromParts(parts, fallbackArtist: fallbackArtist).artist
    }

    static func extractArtistAndAlbumFromParts(
        _ parts: [String],
        fallbackArtist: String? = nil
    ) -> (artist: String, album: String?) {
        let filtered = parts.filter { !isNonArtistSegment($0) }
        let cleanFallback = fallbackArtist?.trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = filtered.first
            ?? (cleanFallback?.isEmpty == false ? cleanFallback : nil)
            ?? "Unknown Artist"
        let album = filtered.count >= 2 ? filtered[1] : nil
        return (artist, album)
    }

    public static func parseDurationText(_ text: String?) -> Double? {
        guard let text else { return nil }
        let rawParts = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":", omittingEmptySubsequences: false)
        guard rawParts.count == 2 || rawParts.count == 3 else { return nil }
        var values: [Double] = []
        values.reserveCapacity(rawParts.count)
        for part in rawParts {
            guard !part.isEmpty,
                  part.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let number = Double(part),
                  number.isFinite,
                  number >= 0 else {
                return nil
            }
            values.append(number)
        }
        let total: Double
        if values.count == 2 {
            total = values[0] * 60 + values[1]
        } else {
            total = values[0] * 3600 + values[1] * 60 + values[2]
        }
        guard total.isFinite, total >= 0, total <= 86_400 * 7 else { return nil }
        return total
    }

    static func extractContinuationTokenFromItem(_ node: Any) -> String? {
        guard let dict = node as? [String: Any],
              let itemRenderer = dict["continuationItemRenderer"] as? [String: Any] else {
            return nil
        }
        return extractTokenFromContinuationEndpoint(itemRenderer["continuationEndpoint"])
    }

    static func extractTokenFromContinuationEndpoint(_ endpointObj: Any?) -> String? {
        guard let endpoint = endpointObj as? [String: Any] else { return nil }
        if let command = endpoint["continuationCommand"] as? [String: Any],
           let token = command["token"] as? String, !token.isEmpty {
            return token
        }
        if let executor = endpoint["commandExecutorCommand"] as? [String: Any],
           let commands = executor["commands"] as? [[String: Any]] {
            for cmd in commands {
                if let cont = cmd["continuationCommand"] as? [String: Any],
                   let token = cont["token"] as? String, !token.isEmpty {
                    return token
                }
            }
        }
        return nil
    }

    static func findFirstContinuationToken(in node: Any) -> String? {
        if let dict = node as? [String: Any] {
            if let next = dict["nextContinuationData"] as? [String: Any],
               let token = next["continuation"] as? String, !token.isEmpty {
                return token
            }
            if let itemRenderer = dict["continuationItemRenderer"] as? [String: Any],
               let token = extractTokenFromContinuationEndpoint(itemRenderer["continuationEndpoint"]) {
                return token
            }
            if let token = extractTokenFromContinuationEndpoint(dict["continuationEndpoint"]) {
                return token
            }
            for value in dict.values {
                if let token = findFirstContinuationToken(in: value) { return token }
            }
        } else if let array = node as? [Any] {
            for element in array {
                if let token = findFirstContinuationToken(in: element) { return token }
            }
        }
        return nil
    }

    static func collectSuggestions(in node: Any, into out: inout [String]) {
        if let dict = node as? [String: Any] {
            if let renderer = dict["searchSuggestionRenderer"] as? [String: Any],
               let text = runsText(renderer["suggestion"]), !text.isEmpty {
                out.append(text)
                return
            }
            for value in dict.values {
                collectSuggestions(in: value, into: &out)
            }
        } else if let array = node as? [Any] {
            for element in array {
                collectSuggestions(in: element, into: &out)
            }
        }
    }

    static func collectTypeahead(
        in node: Any,
        seenQueries: inout Set<String>,
        seenItems: inout Set<String>,
        queries: inout [String],
        items: inout [BrowseItem]
    ) {
        if let dict = node as? [String: Any] {
            if let renderer = dict["searchSuggestionRenderer"] as? [String: Any],
               let text = runsText(renderer["suggestion"])?.trimmingCharacters(in: .whitespacesAndNewlines),
               !text.isEmpty {
                if seenQueries.insert(text.lowercased()).inserted {
                    queries.append(text)
                }
                return
            }
            if let listItem = dict["musicResponsiveListItemRenderer"] as? [String: Any],
               let parsed = parseResponsiveListItem(listItem),
               seenItems.insert(parsed.id).inserted {
                items.append(parsed)
                return
            }
            for value in dict.values {
                collectTypeahead(
                    in: value,
                    seenQueries: &seenQueries,
                    seenItems: &seenItems,
                    queries: &queries,
                    items: &items
                )
            }
        } else if let array = node as? [Any] {
            for element in array {
                collectTypeahead(
                    in: element,
                    seenQueries: &seenQueries,
                    seenItems: &seenItems,
                    queries: &queries,
                    items: &items
                )
            }
        }
    }
}
