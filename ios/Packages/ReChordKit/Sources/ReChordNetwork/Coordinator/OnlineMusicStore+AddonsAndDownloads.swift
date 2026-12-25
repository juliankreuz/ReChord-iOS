import Foundation
import Observation
import ReChordCore

extension OnlineMusicStore {
    /// Background Qobuz / addon lookup used by Seamless Quality Upgrade mode while YouTube Opus audio is already playing.
    /// Prioritizes Qobuz (when signed in & enabled), then enabled add-ons for lossless output on audio tracks;
    /// skips user-selected music videos and parties.
    public func resolveAddonUpgrade(
        for song: Song,
        qualityTier: String = "LOSSLESS",
        inParty: Bool = false,
        preferAudioOnly: Bool = false,
        allowVideo: Bool = false
    ) async -> ResolvedStream? {
        let keepAsMusicVideo = !allowVideo && (song.isVideoOrigin || (song.isVideo && !preferAudioOnly))
        guard !isLocalOnlyMode, song.sourceKind == .youtube, !inParty, !keepAsMusicVideo else { return nil }
        if qobuzEnabled && qobuz.isSignedIn && qobuz.canStream {
            let preferLossless = qualityTier != "LOW"
            if let qobuzStream = await qobuz.resolveDirectStream(
                for: song,
                qobuzEnabled: qobuzEnabled,
                preferLossless: preferLossless
            ) {
                return qobuzStream
            }
        }
        let activeAddons = addons.filter(\.enabled)
        guard !activeAddons.isEmpty else { return nil }
        return await resolveFromEnabledAddons(
            for: song,
            addons: activeAddons,
            qualityTier: qualityTier,
            timeoutSeconds: 20
        )
    }

    func resolveFromEnabledAddons(
        for song: Song,
        addons activeAddons: [AddonConfig],
        qualityTier: String,
        timeoutSeconds: UInt64
    ) async -> ResolvedStream? {
        let target = TrackMatcher.Target(song: song)
        let workItems: [(AddonClient, String, String)] = activeAddons.map { config in
            (clientFor(config), config.name, config.preferredQuality ?? qualityTier)
        }

        return await withTaskGroup(of: ResolvedStream?.self) { group in
            group.addTask {
                for (client, name, tier) in workItems {
                    if Task.isCancelled { return nil }
                    if let resolved = await client.resolveDirectStream(for: target, addonName: name, tier: tier) {
                        return resolved
                    }
                }
                return nil
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(timeoutSeconds))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    public func downloadTrack(
        _ song: Song,
        settings: AppSettings? = nil,
        playlistId: String? = nil,
        playlistTitle: String? = nil,
        trackNumber: Int? = nil,
        explicitAlbumArtist: String? = nil
    ) async throws {
        if isLocalOnlyMode || settings?.appMode == .localOnly {
            throw InnerTubeError.unplayable("Online downloads are disabled in Local Only mode.")
        }
        switch song.sourceKind {
        case .local, .download, .jellyfin, .webdav, .smb:
            throw InnerTubeError.unplayable("This track source cannot be downloaded from online catalogs.")
        case .youtube:
            guard song.isYouTubeTrack else {
                throw InnerTubeError.unplayable("This track source cannot be downloaded from online catalogs.")
            }
        case .jiosaavn, .addon, .qobuz:
            break
        }

        let wifiOnly = settings?.downloadWifiOnly ?? true
        let onCellularOrExpensive = NetworkPathMonitor.shared.isOnCellularOrExpensive
        if wifiOnly && onCellularOrExpensive {
            downloads.markBlockedByWifiOnly(song: song)
            throw InnerTubeError.unplayable("Waiting for Wi-Fi (Download over Wi-Fi only is enabled).")
        }

        let prepToken = downloads.markPreparing(song: song)

        let quality = settings?.downloadQuality ?? .high
        let stream: ResolvedStream
        do {
            var resolved: ResolvedStream
            if quality.keepsLossless {
                resolved = try await resolvePlayableStream(
                    for: song,
                    directSourceStream: true,
                    qualityTier: "LOSSLESS",
                    preferAudioOnly: true,
                    ignoreExistingDownload: true
                )
            } else if song.sourceKind == .jiosaavn || song.sourceKind == .addon || song.sourceKind == .qobuz {
                resolved = try await resolvePlayableStream(
                    for: song,
                    directSourceStream: false,
                    qualityTier: quality == .standard ? "LOW" : "HIGH",
                    preferAudioOnly: true,
                    ignoreExistingDownload: true
                )
            } else if quality == .high,
                      (settings?.directSourceStream ?? true),
                      (addons.contains(where: \.enabled) || (qobuzEnabled && qobuz.isSignedIn && qobuz.canStream)) {
                resolved = try await resolvePlayableStream(
                    for: song,
                    directSourceStream: true,
                    qualityTier: "HIGH",
                    preferAudioOnly: true,
                    ignoreExistingDownload: true
                )
            } else {
                resolved = try await resolveYouTubeFallback(
                    for: song,
                    includeVideo: false,
                    preferAudioOnly: true,
                    preferOpus: true,
                    maxKbps: quality.maxKbps
                )
            }

            if DownloadStore.isHLSPlaylist(mimeType: resolved.mimeType, url: resolved.url) {
                if song.sourceKind == .youtube {
                    resolved = try await resolveYouTubeMP4Fallback(
                        for: song,
                        includeVideo: false,
                        preferAudioOnly: true
                    )
                }
                if DownloadStore.isHLSPlaylist(mimeType: resolved.mimeType, url: resolved.url) {
                    throw InnerTubeError.unplayable(
                        "This stream is only available as an HLS playlist and cannot be downloaded directly."
                    )
                }
            }
            stream = resolved
        } catch is CancellationError {
            downloads.clearPreparing(videoId: song.videoId, token: prepToken)
            throw CancellationError()
        } catch let urlError as URLError where urlError.code == .cancelled {
            downloads.clearPreparing(videoId: song.videoId, token: prepToken)
            throw CancellationError()
        } catch {
            downloads.markFailed(song: song, message: error.localizedDescription, preparingToken: prepToken)
            throw error
        }

        // If the user cancelled or started a newer retry while stream resolution was in flight, abort safely.
        guard downloads.isPreparingTokenValid(prepToken, for: song.videoId) else {
            return
        }

        let isPlaylist = playlistTitle != nil
        let template = isPlaylist
            ? (settings?.downloadPlaylistTemplate ?? DownloadPathTemplate.defaultPlaylistTemplate)
            : (settings?.downloadTemplate ?? DownloadPathTemplate.defaultTemplate)
        let options = DownloadRequestOptions(
            saveMode: settings?.downloadSaveMode ?? .documentsFiles,
            customFolderBookmarkData: settings?.downloadFolderBookmarkData,
            template: template,
            isPlaylist: isPlaylist,
            playlistTitle: playlistTitle,
            trackNumber: trackNumber,
            explicitAlbumArtist: explicitAlbumArtist,
            wifiOnly: wifiOnly,
            isCellularOrExpensive: onCellularOrExpensive
        )
        let refreshStream: (@Sendable () async throws -> ResolvedStream?)?
        if stream.sourceKind == .youtube {
            let maxKbps = quality.maxKbps
            refreshStream = { @MainActor [weak self] in
                guard let self else { return nil }
                var fresh = try await self.resolveYouTubeFallback(
                    for: song,
                    includeVideo: false,
                    preferAudioOnly: true,
                    preferOpus: true,
                    maxKbps: maxKbps,
                    bypassCache: true
                )
                if DownloadStore.isHLSPlaylist(mimeType: fresh.mimeType, url: fresh.url) {
                    fresh = try await self.resolveYouTubeMP4Fallback(
                        for: song,
                        includeVideo: false,
                        preferAudioOnly: true,
                        bypassCache: true
                    )
                }
                guard !DownloadStore.isHLSPlaylist(mimeType: fresh.mimeType, url: fresh.url) else {
                    return nil
                }
                return fresh
            }
        } else {
            refreshStream = nil
        }

        downloads.enqueueDownload(
            song: song,
            stream: stream,
            options: options,
            playlistId: playlistId,
            preparingToken: prepToken,
            refreshStream: refreshStream
        )
    }

    /// Downloads any missing tracks from a previously downloaded playlist when `syncDownloadedPlaylists` is ON.
    public func syncDownloadedPlaylistIfEnabled(
        playlistId: String,
        playlistTitle: String,
        songs: [Song],
        settings: AppSettings
    ) async {
        guard settings.syncDownloadedPlaylists,
              !isLocalOnlyMode,
              settings.appMode != .localOnly else { return }
        if settings.downloadWifiOnly && NetworkPathMonitor.shared.isOnCellularOrExpensive {
            return
        }
        let hasPlaylistDownloads = downloads.records.contains { $0.playlistId == playlistId }
        guard hasPlaylistDownloads else { return }
        for (index, song) in songs.enumerated() {
            if Task.isCancelled { break }
            if downloads.localSong(for: song.videoId) != nil { continue }
            if case .downloading = downloads.activeStates[song.videoId] { continue }
            try? await downloadTrack(
                song,
                settings: settings,
                playlistId: playlistId,
                playlistTitle: playlistTitle,
                trackNumber: index + 1
            )
        }
    }

    // MARK: - Add-on Management (Single, Bulk Import, Priority Reordering)

    /// Parses pasted multi-line bulk import text: trims whitespace, strips inline `#` comments preceded by
    /// whitespace (while preserving URL `#<encoded-addon>` share fragments), and drops blank/comment-only lines.
    nonisolated public static func parseBulkAddonURLs(_ rawText: String) -> [String] {
        rawText
            .components(separatedBy: .newlines)
            .compactMap { rawLine -> String? in
                let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return nil }
                // Strip inline comment `# ...` only when preceded by whitespace so URL `#<encoded>` fragments stay intact.
                var cleaned = trimmed
                var idx = cleaned.startIndex
                while idx < cleaned.endIndex {
                    if cleaned[idx] == "#", idx > cleaned.startIndex {
                        let prev = cleaned[cleaned.index(before: idx)]
                        if prev.isWhitespace {
                            cleaned = String(cleaned[..<idx]).trimmingCharacters(in: .whitespacesAndNewlines)
                            break
                        }
                    }
                    idx = cleaned.index(after: idx)
                }
                guard !cleaned.isEmpty else { return nil }
                if cleaned.hasPrefix("#") {
                    return AddonUrlCodec.decode(cleaned) != nil ? cleaned : nil
                }
                return cleaned
            }
    }

    nonisolated static let sensitiveAddonQueryNames: Set<String> = [
        "token", "access_token", "apikey", "api_key", "key", "auth", "secret", "password", "pass",
    ]

    /// Validates that a normalized URL has an allowed http/https origin, rejects embedded userinfo
    /// and blocked metadata/link-local hosts, and strips fragments, nested share payloads, and sensitive auth query tokens before persistence.
    nonisolated public static func validateAddonURL(_ rawURL: String) throws -> String {
        let normalized = AddonClient.normalizeBaseURL(rawURL)
        guard var components = URLComponents(string: normalized),
              let scheme = components.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = components.host,
              !host.isEmpty,
              components.user == nil,
              components.password == nil,
              ModuleSandboxPolicy.classifyHost(host) != .alwaysBlocked else {
            throw AddonError.invalidBaseURL
        }
        components.fragment = nil
        if let items = components.queryItems {
            let filtered = items.filter { item in
                let lowerName = item.name.lowercased()
                if sensitiveAddonQueryNames.contains(lowerName) {
                    return false
                }
                if lowerName == "c", let val = item.value, AddonUrlCodec.decode(val) != nil {
                    return false
                }
                return true
            }
            components.queryItems = filtered.isEmpty ? nil : filtered
        }
        guard let cleaned = components.string else {
            throw AddonError.invalidBaseURL
        }
        let finalURL = AddonClient.stripManifestAndTrailingSlashes(cleaned)
        guard AddonUrlCodec.decode(finalURL) == nil else {
            throw AddonError.invalidBaseURL
        }
        return finalURL
    }

    /// Returns an existing installed add-on sharing the same normalized base URL (case-insensitive).
    public func duplicateAddon(forNormalizedURL normalized: String) -> AddonConfig? {
        addons.first { $0.baseURL.caseInsensitiveCompare(normalized) == .orderedSame }
    }

    /// Probes an add-on URL without modifying the installed list.
    /// Always assigns a local colon-free UUID as `AddonConfig.id` so untrusted manifests
    /// can never spoof or collide with another installed add-on's ID.
    public func testAddon(rawURL: String) async throws -> AddonConfig {
        let normalized = try Self.validateAddonURL(rawURL)
        let client = AddonClient(baseURL: normalized)
        let manifest = try await client.fetchManifest(forceRefresh: true)
        let localId = UUID().uuidString.replacingOccurrences(of: ":", with: "").lowercased()
        let displayName = (manifest.name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? manifest.name!
            : (manifest.id.isEmpty ? (URL(string: normalized)?.host ?? "Add-on") : manifest.id)
        return AddonConfig(
            id: localId,
            name: displayName,
            baseURL: normalized,
            enabled: true
        )
    }

    public func testAndAddAddon(rawURL: String, replacingId: String? = nil) async throws -> AddonConfig {
        let config = try await testAddon(rawURL: rawURL)
        upsertAddon(config, replacingId: replacingId)
        return config
    }

    /// Inserts or updates a validated add-on config, keeping single write ownership & persistence.
    public func upsertAddon(
        _ config: AddonConfig,
        replacingId: String? = nil,
        preservePreferredQuality: Bool = true
    ) {
        var storedConfig = config
        if let replacingId, let idx = addons.firstIndex(where: { $0.id == replacingId }) {
            let preserveEnabled = addons[idx].enabled
            let preserveQuality = addons[idx].preferredQuality
            storedConfig.enabled = preserveEnabled
            if preservePreferredQuality {
                storedConfig.preferredQuality = storedConfig.preferredQuality ?? preserveQuality
            }
            addons[idx] = storedConfig
            addonClients.removeValue(forKey: replacingId)
        } else if let idx = addons.firstIndex(where: {
            $0.id == storedConfig.id || $0.baseURL.caseInsensitiveCompare(storedConfig.baseURL) == .orderedSame
        }) {
            addons[idx] = storedConfig
        } else {
            addons.append(storedConfig)
        }
        addonClients[storedConfig.id] = AddonClient(
            baseURL: storedConfig.baseURL,
            preferredQuality: storedConfig.preferredQuality
        )
    }

    /// Batch counterpart to single add-on install (exact Android `BulkSourceImportDialog` semantics):
    /// preserves pasted order, skips duplicate pasted or already-installed URLs, and never aborts on failure.
    public func bulkImportAddons(
        rawText: String,
        identifier: ((String) async throws -> AddonConfig)? = nil,
        onProgress: ((Int, Int) -> Void)? = nil
    ) async -> BulkAddonImportResult {
        let entries = Self.parseBulkAddonURLs(rawText)
        guard entries.count <= Self.maxBulkImportURLs else {
            return BulkAddonImportResult(
                added: 0,
                skippedDuplicates: 0,
                failures: ["Please import no more than \(Self.maxBulkImportURLs) URLs at a time."]
            )
        }

        var added = 0
        var skipped = 0
        var failures: [String] = []
        var seenNormalized: Set<String> = []

        for (index, rawLine) in entries.enumerated() {
            onProgress?(index + 1, entries.count)

            let normalized: String
            do {
                normalized = try Self.validateAddonURL(rawLine)
            } catch {
                failures.append("Line \(index + 1): \(error.localizedDescription)")
                continue
            }

            let dedupeKey = normalized.lowercased()
            if !seenNormalized.insert(dedupeKey).inserted {
                skipped += 1
                continue
            }

            if duplicateAddon(forNormalizedURL: normalized) != nil {
                skipped += 1
                continue
            }

            do {
                let config: AddonConfig
                if let identifier {
                    config = try await identifier(normalized)
                } else {
                    config = try await testAddon(rawURL: normalized)
                }
                if duplicateAddon(forNormalizedURL: config.baseURL) != nil ||
                    addons.contains(where: { $0.id == config.id }) {
                    skipped += 1
                } else {
                    addons.append(config)
                    addonClients[config.id] = AddonClient(baseURL: config.baseURL, preferredQuality: config.preferredQuality)
                    added += 1
                }
            } catch {
                let reason = error.localizedDescription.isEmpty ? "Unrecognized source" : error.localizedDescription
                failures.append("Line \(index + 1): \(reason)")
            }
        }

        return BulkAddonImportResult(added: added, skippedDuplicates: skipped, failures: failures)
    }

    public func setAddonEnabled(id: String, enabled: Bool) {
        guard let idx = addons.firstIndex(where: { $0.id == id }) else { return }
        addons[idx].enabled = enabled
    }

    public func setAddonPreferredQuality(id: String, quality: String?) {
        guard let idx = addons.firstIndex(where: { $0.id == id }) else { return }
        addons[idx].preferredQuality = quality
        addonClients.removeValue(forKey: id)
    }

    public func moveAddon(fromIndex: Int, toIndex: Int) {
        guard fromIndex != toIndex,
              addons.indices.contains(fromIndex),
              addons.indices.contains(toIndex) else { return }
        let item = addons.remove(at: fromIndex)
        addons.insert(item, at: toIndex)
    }

    public func removeAddon(id: String) {
        addons.removeAll { $0.id == id }
        addonClients.removeValue(forKey: id)
    }

    func clientFor(_ config: AddonConfig) -> AddonClient {
        if let existing = addonClients[config.id] { return existing }
        let client = AddonClient(baseURL: config.baseURL, preferredQuality: config.preferredQuality)
        addonClients[config.id] = client
        return client
    }

    func persistAddons() {
        if let data = try? JSONEncoder().encode(addons) {
            defaults.set(data, forKey: Self.addonsKey)
        }
    }

    // MARK: - Online Playlist Management & Membership Index (Upstream v1.31.0 Parity)

    /// Returns user playlists currently loaded in the signed-in YouTube Music library (excluding Liked Music `VLLM`).
    public var userEditablePlaylists: [BrowseCollection] {
        guard let shelf = libraryShelves.first(where: { $0.id == "FEmusic_liked_playlists" }) else {
            return []
        }
        return shelf.items.compactMap { item -> BrowseCollection? in
            guard case .collection(let col) = item else { return nil }
            let id = col.browseId
            guard id != "VLLM", id != "VL_LM", id != "VLSE", !id.isEmpty else { return nil }
            return col
        }
    }

    /// Updates the local membership index whenever a playlist's track list is fetched.
    public func recordPlaylistMembership(playlistId: String, songs: [Song]) {
        let canonical = InnerTubeClient.canonicalPlaylistId(playlistId)
        playlistMembership.updateServerSnapshot(
            playlistId: canonical,
            videoIds: Set(songs.map(\.videoId))
        )
    }

    /// Adds one or more tracks to a YouTube Music playlist and records optimistic pending membership.
    public func addSongsToOnlinePlaylist(playlistId: String, songs: [Song]) async throws {
        let canonical = InnerTubeClient.canonicalPlaylistId(playlistId)
        let videoIds = songs.map(\.videoId).filter { !$0.isEmpty }
        guard !canonical.isEmpty, !videoIds.isEmpty else { return }
        try await innerTube.addSongsToPlaylist(playlistId: canonical, videoIds: videoIds)
        playlistMembership.recordMutation(playlistId: canonical, videoIds: videoIds, kind: .add)
    }

    /// Removes a track from a YouTube Music playlist and updates optimistic pending membership.
    public func removeSongFromOnlinePlaylist(playlistId: String, song: Song) async throws {
        let canonical = InnerTubeClient.canonicalPlaylistId(playlistId)
        guard !canonical.isEmpty, !song.videoId.isEmpty else { return }
        try await innerTube.removeSongFromPlaylist(
            playlistId: canonical,
            videoId: song.videoId,
            setVideoId: song.setVideoId
        )
        playlistMembership.recordMutation(playlistId: canonical, videoIds: [song.videoId], kind: .remove)
    }

    /// Renames a user-owned YouTube Music playlist and refreshes the Library shelves.
    public func renameOnlinePlaylist(playlistId: String, title: String, description: String? = nil) async throws {
        try await innerTube.renamePlaylist(playlistId: playlistId, title: title, description: description)
        await loadLibrary(force: true)
    }

    /// Deletes a user-owned YouTube Music playlist and refreshes the Library shelves.
    public func deleteOnlinePlaylist(playlistId: String) async throws {
        try await innerTube.deletePlaylist(playlistId: playlistId)
        await loadLibrary(force: true)
    }

    /// Uploads a custom square cover image to a user-owned YouTube Music playlist and refreshes Library.
    public func uploadOnlinePlaylistCover(playlistId: String, jpegData: Data) async throws {
        try await innerTube.uploadPlaylistCover(playlistId: playlistId, imageData: jpegData, mimeType: "image/jpeg")
        await loadLibrary(force: true)
    }

    /// Evicts transient stream, add-on, lyrics, mood-browse, Qobuz, and JS runtime caches under memory pressure.
    public func purgeMemoryCaches() async {
        moodCategoryCache.removeAll()
        artistDiscographyCache.removeAll()
        await streamResolver.clearCache()
        for client in addonClients.values {
            await client.clearCache()
        }
        await QobuzClient.shared.clearCaches()
        await LyricsService.shared.clearCache()
        await JavaScriptModuleRuntime.shared.purgeAll()
    }
}
