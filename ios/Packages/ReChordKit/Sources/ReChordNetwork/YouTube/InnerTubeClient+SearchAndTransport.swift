import CryptoKit
import Foundation
import ReChordCore

extension InnerTubeClient {
    /// Builds the InnerTube `ACTION_SET_CUSTOM_THUMBNAIL` payload for a Scotty blob ID.
    public nonisolated static func buildSetCustomThumbnailAction(blobId: String) -> [String: Any] {
        [
            "action": "ACTION_SET_CUSTOM_THUMBNAIL",
            "addedCustomThumbnail": [
                "imageKey": [
                    "type": "PLAYLIST_IMAGE_TYPE_CUSTOM_THUMBNAIL",
                    "name": "studio_square_thumbnail",
                ],
                "playlistScottyEncryptedBlobId": blobId,
            ],
        ]
    }

    /// Extracts the encrypted Scotty blob ID from YouTube Music's upload response body.
    public nonisolated static func parseScottyBlobId(_ rawBody: String) -> String? {
        var trimmed = rawBody.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix(")]}'") {
            trimmed = String(trimmed.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !trimmed.isEmpty, !trimmed.hasPrefix("<"),
              let data = trimmed.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        if let top = (json["encryptedBlobId"] as? String) ?? (json["playlistScottyEncryptedBlobId"] as? String),
           !top.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return top
        }
        if let nested = json["data"] as? [String: Any],
           let inner = (nested["encryptedBlobId"] as? String) ?? (nested["playlistScottyEncryptedBlobId"] as? String),
           !inner.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return inner
        }
        return nil
    }

    /// Verifies that a Scotty resumable upload redirect URL stays strictly on HTTPS `*.youtube.com` / `*.google.com`.
    public nonisolated static func isAllowedUploadUrl(_ rawURL: String) -> Bool {
        guard let url = URL(string: rawURL),
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased() else {
            return false
        }
        return host == "youtube.com" || host.hasSuffix(".youtube.com")
            || host == "google.com" || host.hasSuffix(".google.com")
    }

    /// Uploads a square JPEG/PNG cover image via YouTube Music's Scotty resumable endpoint and binds it to `playlistId`.
    /// Returns the fresh cover thumbnail URL when YouTube Music includes `newHeader` in the `edit_playlist` response.
    @discardableResult
    public func uploadPlaylistCover(
        playlistId: String,
        imageData: Data,
        mimeType: String = "image/jpeg"
    ) async throws -> URL? {
        ensureKeychainSessionLoaded()
        guard isSignedIn, cookie != nil else { throw InnerTubeError.sessionExpired }
        guard !imageData.isEmpty else { throw InnerTubeError.unplayable("Cover image data is empty.") }

        // Ensure fresh Brand-channel / X-Goog-PageId / X-Goog-AuthUser / visitorData scope before Step 1.
        await ensureSessionScope()
        let visitor = await ensureVisitorData()

        let startURLString = "\(PlayerClientProfile.musicOrigin)/playlist_image_upload/playlist_custom_thumbnail"
        guard let startURL = URL(string: startURLString) else { throw InnerTubeError.invalidURL }

        func makeUploadRequest(url: URL, includeDelegatedScope: Bool) throws -> URLRequest {
            guard let activeCookie = cookie, !activeCookie.isEmpty else {
                throw InnerTubeError.sessionExpired
            }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 30
            req.setValue(PlayerClientProfile.webUserAgent, forHTTPHeaderField: "User-Agent")
            req.setValue(effectiveAcceptLanguageHeader(), forHTTPHeaderField: "Accept-Language")
            req.setValue(PlayerClientProfile.musicOrigin, forHTTPHeaderField: "Origin")
            req.setValue(PlayerClientProfile.musicOrigin, forHTTPHeaderField: "X-Origin")
            req.setValue("\(PlayerClientProfile.musicOrigin)/", forHTTPHeaderField: "Referer")
            req.setValue(PlayerClientProfile.webRemix.clientId, forHTTPHeaderField: "X-YouTube-Client-Name")
            req.setValue(webRemixVersion, forHTTPHeaderField: "X-YouTube-Client-Version")
            if let visitor { req.setValue(visitor, forHTTPHeaderField: "X-Goog-Visitor-Id") }
            applyAuthHeaders(
                to: &req,
                cookie: activeCookie,
                origin: PlayerClientProfile.musicOrigin,
                includeDelegatedScope: includeDelegatedScope
            )
            return req
        }

        func performScottyUpload(includeDelegatedScope: Bool) async throws -> (blobId: String?, statusCode: Int) {
            // Step 1: Initiate Scotty resumable upload session
            var startReq = try makeUploadRequest(url: startURL, includeDelegatedScope: includeDelegatedScope)
            startReq.setValue("start", forHTTPHeaderField: "X-Goog-Upload-Command")
            startReq.setValue("resumable", forHTTPHeaderField: "X-Goog-Upload-Protocol")
            startReq.setValue(String(imageData.count), forHTTPHeaderField: "X-Goog-Upload-Header-Content-Length")
            startReq.setValue(mimeType, forHTTPHeaderField: "X-Goog-Upload-Header-Content-Type")

            let (_, startResp) = try await session.data(for: startReq)
            guard let startHTTP = startResp as? HTTPURLResponse else {
                throw InnerTubeError.invalidJSON
            }
            guard (200...299).contains(startHTTP.statusCode) else {
                return (nil, startHTTP.statusCode)
            }
            guard let uploadURLRaw = startHTTP.value(forHTTPHeaderField: "X-Goog-Upload-URL"),
                  Self.isAllowedUploadUrl(uploadURLRaw),
                  let uploadURL = URL(string: uploadURLRaw) else {
                throw InnerTubeError.playlistCoverRefused
            }

            // Step 2: Upload bytes and finalize
            var finalizeReq = try makeUploadRequest(url: uploadURL, includeDelegatedScope: includeDelegatedScope)
            finalizeReq.setValue("upload, finalize", forHTTPHeaderField: "X-Goog-Upload-Command")
            finalizeReq.setValue("0", forHTTPHeaderField: "X-Goog-Upload-Offset")
            finalizeReq.setValue(mimeType, forHTTPHeaderField: "Content-Type")
            finalizeReq.httpBody = imageData

            let (finalizeData, finalizeResp) = try await session.data(for: finalizeReq)
            guard let finalizeHTTP = finalizeResp as? HTTPURLResponse else {
                throw InnerTubeError.invalidJSON
            }
            guard (200...299).contains(finalizeHTTP.statusCode) else {
                return (nil, finalizeHTTP.statusCode)
            }
            guard let bodyText = String(data: finalizeData, encoding: .utf8),
                  let blobId = Self.parseScottyBlobId(bodyText) else {
                throw InnerTubeError.invalidJSON
            }
            return (blobId, finalizeHTTP.statusCode)
        }

        var uploadAttempt = try await performScottyUpload(includeDelegatedScope: true)
        if uploadAttempt.blobId == nil, (uploadAttempt.statusCode == 401 || uploadAttempt.statusCode == 403) {
            await ensureSessionScope(force: true, preserveSelectedBrandChannel: true)
            uploadAttempt = try await performScottyUpload(includeDelegatedScope: true)
            if uploadAttempt.blobId == nil,
               uploadAttempt.statusCode == 403,
               (dataSyncId != nil || pageId != nil) {
                uploadAttempt = try await performScottyUpload(includeDelegatedScope: false)
            }
        }

        guard let blobId = uploadAttempt.blobId else {
            if uploadAttempt.statusCode == 401 {
                throw InnerTubeError.sessionExpired
            }
            if uploadAttempt.statusCode == 403 {
                throw InnerTubeError.playlistCoverRefused
            }
            throw InnerTubeError.httpStatus(uploadAttempt.statusCode)
        }

        // Step 3: Commit custom thumbnail to playlist and validate response / Brand-channel retry
        let action = Self.buildSetCustomThumbnailAction(blobId: blobId)
        do {
            let firstResponse = try await editPlaylist(playlistId: playlistId, actions: [action])
            try validateEditPlaylistResponse(firstResponse, isCoverUpdate: true)
            return InnerTubeParser.extractEditPlaylistCoverURL(firstResponse)
        } catch let error as InnerTubeError {
            let shouldRetryScope: Bool
            switch error {
            case .playlistCoverRefused, .httpStatus(403), .unplayable:
                shouldRetryScope = true
            default:
                shouldRetryScope = false
            }
            guard shouldRetryScope else { throw error }

            await ensureSessionScope(force: true, preserveSelectedBrandChannel: true)
            do {
                let retryResponse = try await editPlaylist(playlistId: playlistId, actions: [action])
                try validateEditPlaylistResponse(retryResponse, isCoverUpdate: true)
                return InnerTubeParser.extractEditPlaylistCoverURL(retryResponse)
            } catch InnerTubeError.httpStatus(403) {
                throw InnerTubeError.playlistCoverRefused
            }
        }
    }

    public func browse(browseId: String, params: String? = nil) async throws -> BrowsePage {
        var extras: [String: Any] = ["browseId": browseId]
        if let params, !params.isEmpty { extras["params"] = params }
        let json = try await postMusic(endpoint: "browse", bodyExtras: extras)
        if browseId == "VLLM" || browseId == "VL_LM" {
            let playlist = InnerTubeParser.parsePlaylistShelf(json)
            let shelves = playlist.songs.isEmpty
                ? []
                : [BrowseShelf(title: "Tracks", items: playlist.songs.map { .song($0) }, layout: .list)]
            return BrowsePage(
                title: playlist.title ?? "Liked Music",
                shelves: shelves,
                continuationToken: playlist.continuationToken,
                isOwnedPlaylist: false
            )
        }
        return InnerTubeParser.parseBrowsePage(json)
    }

    /// InnerTube `params` token for YouTube Music's "Songs" search filter.
    public static let songsSearchParams = InnerTubeSearchFilter.songs.params ?? "EgWKAQIIAWoKEAkQChAFEAMQBA=="

    public func search(query: String, params: String? = nil) async throws -> BrowsePage {
        var extras: [String: Any] = ["query": query]
        if let params, !params.isEmpty { extras["params"] = params }
        let json = try await postMusic(endpoint: "search", bodyExtras: extras)
        return InnerTubeParser.parseBrowsePage(json)
    }

    public func searchRich(query: String, filter: InnerTubeSearchFilter = .all) async throws -> OnlineSearchResults {
        var extras: [String: Any] = ["query": query]
        if let params = filter.params, !params.isEmpty { extras["params"] = params }
        let json = try await postMusic(endpoint: "search", bodyExtras: extras)
        return InnerTubeParser.parseSearchResults(json, includeVideos: filter == .videos)
    }

    public func searchRichContinuation(token: String, includeVideos: Bool = false) async throws -> OnlineSearchResults {
        let json = try await postMusic(endpoint: "search", bodyExtras: ["continuation": token])
        return InnerTubeParser.parseSearchResults(json, includeVideos: includeVideos)
    }

    /// Anonymous search typeahead suggestions (deliberately omits cookies so intermediate keystrokes are not logged).
    public func searchSuggestions(query: String) async -> [String] {
        await searchTypeahead(query: query).queries
    }

    /// Anonymous search typeahead returning both query completions and live media entities.
    public func searchTypeahead(query: String) async -> SearchTypeaheadResult {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return SearchTypeaheadResult()
        }
        guard let json = try? await postMusic(
            endpoint: "music/get_search_suggestions",
            bodyExtras: ["input": query],
            includeAuth: false
        ) else {
            return SearchTypeaheadResult()
        }
        return InnerTubeParser.parseSearchTypeahead(json)
    }

    /// Updates the InnerTube content language (`hl`) and region (`gl`) override.
    /// Accepts both ISO codes (`"en"`, `"US"`) and Settings display labels (`"English"`, `"United States"`).
    /// Pass `"System"`, `"Auto"`, or an empty string to fall back to the device's system `Locale`.
    public func setContentLocale(language: String, region: String) {
        overrideLanguageCode = Self.normalizeLanguageCode(language)
        overrideRegionCode = Self.normalizeRegionCode(region)
    }

    /// Maps Settings language display names or ISO codes to InnerTube `hl` codes (`nil` = system locale).
    public static func normalizeLanguageCode(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        switch trimmed.lowercased() {
        case "system", "auto", "default":
            return nil
        case "english":
            return "en"
        case "español", "espanol", "spanish":
            return "es"
        case "français", "francais", "french":
            return "fr"
        case "deutsch", "german":
            return "de"
        case "日本語", "japanese":
            return "ja"
        case "한국어", "korean":
            return "ko"
        case "português", "portugues", "portuguese":
            return "pt"
        case "中文", "chinese":
            return "zh"
        default:
            // Accept valid BCP-47 short codes like "en", "pt-BR", "zh-TW", "zh-Hans"; reject arbitrary text.
            let parts = trimmed.replacingOccurrences(of: "_", with: "-").split(separator: "-")
            guard !parts.isEmpty, parts.count <= 3,
                  parts[0].count >= 2, parts[0].count <= 3,
                  parts[0].allSatisfy({ $0.isASCII && $0.isLetter }) else {
                return nil
            }
            var normalized = [parts[0].lowercased()]
            for sub in parts.dropFirst() {
                guard sub.count >= 2, sub.count <= 4,
                      sub.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
                    return nil
                }
                normalized.append(sub.count == 2 ? sub.uppercased() : sub.capitalized)
            }
            return normalized.joined(separator: "-")
        }
    }

    /// Maps Settings region display names or ISO codes to InnerTube `gl` region codes (`nil` = system locale).
    public static func normalizeRegionCode(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        switch trimmed.lowercased() {
        case "system", "auto", "default":
            return nil
        case "united states", "usa":
            return "US"
        case "united kingdom", "uk":
            return "GB"
        case "canada":
            return "CA"
        case "japan":
            return "JP"
        case "south korea", "korea":
            return "KR"
        case "germany":
            return "DE"
        case "france":
            return "FR"
        case "philippines":
            return "PH"
        case "india":
            return "IN"
        case "brazil":
            return "BR"
        default:
            let upper = trimmed.uppercased()
            guard upper.count == 2, upper.allSatisfy({ $0.isASCII && $0.isLetter }) else {
                return nil
            }
            return upper
        }
    }

    /// Returns the active InnerTube `(language, region)` pair after applying any user override.
    public func activeContentLocale() -> (language: String, region: String) {
        (effectiveLanguageCode(), effectiveRegionCode())
    }

    /// Fetches `/youtubei/v1/player` raw JSON `Data` (strictly `Sendable`) using a specific `PlayerClientProfile`.
    public func playerData(
        videoId: String,
        profile: PlayerClientProfile,
        poToken: String? = nil,
        signatureTimestamp: Int? = nil
    ) async throws -> Data {
        ensureKeychainSessionLoaded()
        if cookie != nil, profile.clientName == "WEB_REMIX" || profile.clientName == "WEB" {
            await ensureSessionScope()
        }
        let visitor = await ensureVisitorData()
        let base = profile.origin == PlayerClientProfile.musicOrigin ? Self.musicBase : Self.youtubeBase
        guard var components = URLComponents(string: "\(base)/player") else {
            throw InnerTubeError.invalidURL
        }
        components.queryItems = [URLQueryItem(name: "prettyPrint", value: "false")]
        guard let url = components.url else { throw InnerTubeError.invalidURL }

        var clientObj: [String: Any] = [
            "clientName": profile.clientName,
            "clientVersion": profile.clientName == "WEB_REMIX" ? webRemixVersion : profile.clientVersion,
            "hl": effectiveLanguageCode(),
            "gl": effectiveRegionCode(),
        ]
        if let osName = profile.osName { clientObj["osName"] = osName }
        if let osVersion = profile.osVersion { clientObj["osVersion"] = osVersion }
        if let model = profile.deviceModel { clientObj["deviceModel"] = model }
        if let visitor { clientObj["visitorData"] = visitor }

        var payload: [String: Any] = [
            "videoId": videoId,
            "contentCheckOk": true,
            "racyCheckOk": true,
            "context": [
                "client": clientObj,
                "user": ["lockedSafetyMode": false],
                "request": ["useSsl": true],
            ],
        ]
        if let poToken, !poToken.isEmpty {
            payload["serviceIntegrityDimensions"] = ["poToken": poToken]
        }
        if let signatureTimestamp, signatureTimestamp > 0 {
            payload["playbackContext"] = [
                "contentPlaybackContext": [
                    "signatureTimestamp": signatureTimestamp
                ]
            ]
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(profile.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(effectiveAcceptLanguageHeader(), forHTTPHeaderField: "Accept-Language")
        request.setValue(profile.clientId, forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(
            profile.clientName == "WEB_REMIX" ? webRemixVersion : profile.clientVersion,
            forHTTPHeaderField: "X-YouTube-Client-Version"
        )
        if let visitor { request.setValue(visitor, forHTTPHeaderField: "X-Goog-Visitor-Id") }
        if let origin = profile.origin {
            request.setValue(origin, forHTTPHeaderField: "Origin")
            request.setValue(origin, forHTTPHeaderField: "X-Origin")
            request.setValue("\(origin)/", forHTTPHeaderField: "Referer")
        }
        if let cookie, profile.clientName == "WEB_REMIX" || profile.clientName == "WEB" {
            applyAuthHeaders(to: &request, cookie: cookie, origin: profile.origin ?? PlayerClientProfile.musicOrigin, includeDelegatedScope: true)
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw InnerTubeError.httpStatus(http.statusCode)
        }
        return data
    }

    // MARK: - Internal WEB_REMIX Transport

    func postMusic(
        endpoint: String,
        queryItems: [URLQueryItem] = [],
        bodyExtras: [String: Any],
        includeAuth: Bool = true
    ) async throws -> [String: Any] {
        if includeAuth {
            ensureKeychainSessionLoaded()
        }
        if includeAuth && cookie != nil {
            await ensureSessionScope()
        }

        let initialGen = scopeGeneration
        let initialCookie = cookie
        do {
            return try await performPostMusic(
                endpoint: endpoint,
                queryItems: queryItems,
                bodyExtras: bodyExtras,
                includeAuth: includeAuth,
                includeDelegatedScope: true
            )
        } catch InnerTubeError.httpStatus(401) where includeAuth && cookie != nil {
            // If an account/profile switch happened while the first request was in flight,
            // do not mutate the new session's delegated scope.
            guard scopeGeneration == initialGen && cookie == initialCookie else {
                throw InnerTubeError.httpStatus(401)
            }
            // Self-heal HTTP 401: refresh live session scope once from music.youtube.com,
            // preserving the user's selected Brand channel first.
            await ensureSessionScope(force: true, preserveSelectedBrandChannel: true)
            let refreshedGen = scopeGeneration
            guard cookie == initialCookie else {
                throw InnerTubeError.httpStatus(401)
            }
            do {
                return try await performPostMusic(
                    endpoint: endpoint,
                    queryItems: queryItems,
                    bodyExtras: bodyExtras,
                    includeAuth: true,
                    includeDelegatedScope: true
                )
            } catch InnerTubeError.httpStatus(401) {
                guard scopeGeneration == refreshedGen && cookie == initialCookie else {
                    throw InnerTubeError.httpStatus(401)
                }
                // Second fallback: probe once WITHOUT `onBehalfOfUser` / `X-Goog-PageId`.
                // Only clear persisted Brand channel scope if the un-delegated call actually succeeds!
                if dataSyncId != nil || pageId != nil {
                    do {
                        let response = try await performPostMusic(
                            endpoint: endpoint,
                            queryItems: queryItems,
                            bodyExtras: bodyExtras,
                            includeAuth: true,
                            includeDelegatedScope: false
                        )
                        if scopeGeneration == refreshedGen && cookie == initialCookie {
                            dataSyncId = nil
                            pageId = nil
                            persistCurrentSession()
                        }
                        return response
                    } catch InnerTubeError.httpStatus(401) {
                        throw InnerTubeError.sessionExpired
                    }
                }
                throw InnerTubeError.sessionExpired
            }
        }
    }

    func performPostMusic(
        endpoint: String,
        queryItems: [URLQueryItem],
        bodyExtras: [String: Any],
        includeAuth: Bool,
        includeDelegatedScope: Bool
    ) async throws -> [String: Any] {
        let visitor = await ensureVisitorData()
        guard var components = URLComponents(string: "\(Self.musicBase)/\(endpoint)") else {
            throw InnerTubeError.invalidURL
        }
        let hl = effectiveLanguageCode()
        var mergedQuery = [
            URLQueryItem(name: "prettyPrint", value: "false"),
            URLQueryItem(name: "hl", value: hl),
        ]
        mergedQuery.append(contentsOf: queryItems)
        components.queryItems = mergedQuery
        guard let url = components.url else { throw InnerTubeError.invalidURL }

        var clientObj: [String: Any] = [
            "clientName": "WEB_REMIX",
            "clientVersion": webRemixVersion,
            "hl": hl,
            "gl": effectiveRegionCode(),
        ]
        if let visitor { clientObj["visitorData"] = visitor }

        var userObj: [String: Any] = ["lockedSafetyMode": false]
        if includeAuth, includeDelegatedScope, let normalizedSync = Self.normalizeDataSyncId(dataSyncId) {
            userObj["onBehalfOfUser"] = normalizedSync
        }

        var body: [String: Any] = [
            "context": [
                "client": clientObj,
                "user": userObj,
                "request": ["useSsl": true],
            ],
        ]
        for (k, v) in bodyExtras {
            body[k] = v
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(PlayerClientProfile.webUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(effectiveAcceptLanguageHeader(), forHTTPHeaderField: "Accept-Language")
        request.setValue(PlayerClientProfile.musicOrigin, forHTTPHeaderField: "Origin")
        request.setValue(PlayerClientProfile.musicOrigin, forHTTPHeaderField: "X-Origin")
        request.setValue("\(PlayerClientProfile.musicOrigin)/", forHTTPHeaderField: "Referer")
        request.setValue(PlayerClientProfile.webRemix.clientId, forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(webRemixVersion, forHTTPHeaderField: "X-YouTube-Client-Version")
        if let visitor { request.setValue(visitor, forHTTPHeaderField: "X-Goog-Visitor-Id") }

        if includeAuth, let cookie {
            applyAuthHeaders(
                to: &request,
                cookie: cookie,
                origin: PlayerClientProfile.musicOrigin,
                includeDelegatedScope: includeDelegatedScope
            )
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw InnerTubeError.httpStatus(http.statusCode)
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw InnerTubeError.invalidJSON
        }
        if visitorData == nil,
           let ctx = json["responseContext"] as? [String: Any],
           let v = ctx["visitorData"] as? String, !v.isEmpty {
            visitorData = v
        }
        return json
    }

    func applyAuthHeaders(
        to request: inout URLRequest,
        cookie: String,
        origin: String,
        includeDelegatedScope: Bool
    ) {
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        request.setValue(authUser, forHTTPHeaderField: "X-Goog-AuthUser")
        if includeDelegatedScope, let pageId, !pageId.isEmpty {
            request.setValue(pageId, forHTTPHeaderField: "X-Goog-PageId")
        }
        if let sapisid = Self.extractSAPISID(fromCookie: cookie) {
            request.setValue(Self.sapisidHash(sapisid: sapisid, origin: origin), forHTTPHeaderField: "Authorization")
        }
    }

    func persistCurrentSession() {
        guard let cookie, !cookie.isEmpty else { return }
        try? keychain.setString(cookie, forAccount: Self.cookieKeychainAccount)
        let metadata = PersistedSessionMetadata(
            dataSyncId: Self.normalizeDataSyncId(dataSyncId),
            pageId: pageId,
            authUser: authUser,
            visitorData: visitorData,
            clientVersion: webRemixVersion
        )
        if let encoded = try? JSONEncoder().encode(metadata),
           let json = String(data: encoded, encoding: .utf8) {
            try? keychain.setString(json, forAccount: Self.metadataKeychainAccount)
        }
    }

    static func isValidWebRemixVersion(_ version: String) -> Bool {
        // WEB_REMIX versions always look like "1.YYYYMMDD.XX.XX" (never mobile web "2.x").
        version.hasPrefix("1.")
    }

    static func nonEmpty(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    static func firstCapture(_ regex: NSRegularExpression?, in text: String) -> String? {
        guard let regex else { return nil }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: nsRange),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[range])
    }

    func effectiveLanguageCode() -> String {
        overrideLanguageCode ?? Self.currentLanguageCode()
    }

    func effectiveRegionCode() -> String {
        overrideRegionCode ?? Self.currentRegionCode()
    }

    func effectiveAcceptLanguageHeader() -> String {
        let lang = effectiveLanguageCode()
        if lang.contains("-") || lang.contains("_") {
            let base = lang.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? lang
            return "\(lang),\(base);q=0.9"
        }
        let region = effectiveRegionCode()
        return "\(lang)-\(region),\(lang);q=0.9"
    }

    static func currentLanguageCode() -> String {
        Locale.current.language.languageCode?.identifier ?? "en"
    }

    static func currentRegionCode() -> String {
        Locale.current.region?.identifier ?? "US"
    }
}
