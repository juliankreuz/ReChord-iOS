// ReChordNetwork — Unified Online Music Coordinator across YouTube Music, JioSaavn, Open Add-ons & Downloads.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Observation
import ReChordCore

/// Summary report returned by bulk add-on import (Android `BulkSourceImportDialog` parity).
public struct BulkAddonImportResult: Sendable, Equatable {
    public let added: Int
    public let skippedDuplicates: Int
    public let failures: [String]

    public init(added: Int, skippedDuplicates: Int, failures: [String]) {
        self.added = added
        self.skippedDuplicates = skippedDuplicates
        self.failures = failures
    }

    public var summaryLine: String {
        "Added \(added) · Skipped \(skippedDuplicates) duplicates · \(failures.count) failed"
    }
}

/// Unified source manager powering Home, Explore, Search, Add-ons, and Playback stream resolution.
@MainActor
@Observable
public final class OnlineMusicStore {
    public static let maxBulkImportURLs = 50

    public private(set) var homeShelves: [BrowseShelf] = []
    public private(set) var exploreShelves: [BrowseShelf] = []
    public private(set) var isLoadingHome: Bool = false
    public private(set) var isSignedInToYouTube: Bool = false
    public private(set) var lastHomeError: String?

    public var addons: [AddonConfig] {
        didSet { persistAddons() }
    }

    public let innerTube: InnerTubeClient
    public let streamResolver: StreamResolver
    public let jioSaavn: JioSaavnClient
    public let downloads: DownloadStore

    private let defaults: UserDefaults
    private var addonClients: [String: AddonClient] = [:]
    private static let addonsKey = "rechord.network.addons"

    public init(
        innerTube: InnerTubeClient = .shared,
        streamResolver: StreamResolver = .shared,
        jioSaavn: JioSaavnClient = .shared,
        downloads: DownloadStore = DownloadStore(),
        defaults: UserDefaults = .standard
    ) {
        self.innerTube = innerTube
        self.streamResolver = streamResolver
        self.jioSaavn = jioSaavn
        self.downloads = downloads
        self.defaults = defaults

        if let data = defaults.data(forKey: Self.addonsKey),
           let decoded = try? JSONDecoder().decode([AddonConfig].self, from: data) {
            self.addons = decoded
        } else {
            self.addons = []
        }

        Task {
            await refreshAuthState()
        }
    }

    public func refreshAuthState() async {
        isSignedInToYouTube = await innerTube.isSignedIn
    }

    public func saveYouTubeSession(_ credentials: YouTubeSessionCredentials?) async {
        await innerTube.setSession(credentials)
        await refreshAuthState()
        await refreshHome()
    }

    public func saveYouTubeCookie(_ cookie: String?) async {
        if let trimmed = cookie?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
            await saveYouTubeSession(YouTubeSessionCredentials(cookie: trimmed))
        } else {
            await saveYouTubeSession(nil)
        }
    }

    public func refreshHome() async {
        guard !isLoadingHome else { return }
        isLoadingHome = true
        lastHomeError = nil
        defer { isLoadingHome = false }
        do {
            let page = try await innerTube.browseHome()
            homeShelves = page.shelves
        } catch {
            lastHomeError = error.localizedDescription
        }
    }

    public func refreshExplore() async {
        do {
            let page = try await innerTube.browseExplore()
            exploreShelves = page.shelves
        } catch {
            // Keep prior shelves on transient offline error
        }
    }

    public func browseCollection(browseId: String) async throws -> BrowsePage {
        try await innerTube.browse(browseId: browseId)
    }

    // MARK: - Unified Multi-Source Search

    public enum SearchScope: String, CaseIterable, Identifiable, Sendable {
        case youtube = "YouTube Music"
        case jiosaavn = "JioSaavn"
        case addons = "Add-ons"
        case local = "Local"

        public var id: String { rawValue }
    }

    public func search(query: String, scope: SearchScope) async -> [Song] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        switch scope {
        case .youtube:
            // Prefer YouTube Music's Songs filter so artist-name and artist+track searches return clean playable songs.
            var songs: [Song] = []
            if let songsPage = try? await innerTube.search(
                query: trimmed,
                params: InnerTubeClient.songsSearchParams
            ) {
                songs = Self.extractUniqueSongs(from: songsPage)
            }
            // Fall back to unfiltered search (Top Result + itemSectionRenderer rows) if the Songs filter returned empty.
            if songs.isEmpty, let allPage = try? await innerTube.search(query: trimmed) {
                songs = Self.extractUniqueSongs(from: allPage)
            }
            return songs
        case .jiosaavn:
            return await jioSaavn.searchSongs(query: trimmed, limit: 20)
        case .addons:
            var results: [Song] = []
            for config in addons where config.enabled {
                let client = clientFor(config)
                if let tracks = try? await client.search(query: trimmed, configId: config.id) {
                    results.append(contentsOf: tracks)
                }
            }
            return results
        case .local:
            return []
        }
    }

    public func searchSuggestions(for query: String) async -> [String] {
        await innerTube.searchSuggestions(query: query)
    }

    private static func extractUniqueSongs(from page: BrowsePage) -> [Song] {
        var seenVideoIds: Set<String> = []
        var songs: [Song] = []
        for shelf in page.shelves {
            for item in shelf.items {
                if case .song(let song) = item, seenVideoIds.insert(song.videoId).inserted {
                    songs.append(song)
                }
            }
        }
        return songs
    }

    // MARK: - Unified Stream Resolution for Playback & Downloads

    public func resolvePlayableStream(for song: Song) async throws -> ResolvedStream {
        // 1. Offline downloaded copy always wins (zero network, CoreAudio AVAudioEngine path)
        if let downloaded = downloads.localSong(for: song.videoId), let localURL = downloaded.localURL {
            return ResolvedStream(
                url: localURL,
                codecName: downloaded.codecName ?? "M4A",
                bitrateKbps: downloaded.bitrateKbps ?? 320,
                sampleRateHz: downloaded.sampleRateHz,
                sourceKind: .download
            )
        }

        // 2. Dispatch by source kind
        switch song.sourceKind {
        case .jiosaavn:
            if let stream = await jioSaavn.resolveStream(saavnSongId: song.videoId) {
                return stream
            }
            throw InnerTubeError.unplayable("JioSaavn did not return a playable stream for \(song.title).")

        case .addon:
            let parts = song.videoId.split(separator: ":", maxSplits: 2)
            if parts.count == 3, let config = addons.first(where: { $0.id == String(parts[1]) }) {
                return try await clientFor(config).resolveStream(trackId: String(parts[2]))
            }
            throw AddonError.invalidBaseURL

        default:
            return try await streamResolver.resolve(videoId: song.videoId)
        }
    }

    public func downloadTrack(_ song: Song) async throws {
        let stream = try await resolvePlayableStream(for: song)
        downloads.enqueueDownload(song: song, stream: stream)
    }

    // MARK: - Add-on Management (Single, Bulk Import, Priority Reordering)

    /// Parses pasted multi-line bulk import text: trims whitespace, drops blank lines and `#` comments.
    public static func parseBulkAddonURLs(_ rawText: String) -> [String] {
        rawText
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
    }

    /// Validates that a normalized URL has an http/https scheme and non-empty host.
    public static func validateAddonURL(_ rawURL: String) throws -> String {
        let normalized = AddonClient.normalizeBaseURL(rawURL)
        guard let url = URL(string: normalized),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = url.host,
              !host.isEmpty else {
            throw AddonError.invalidBaseURL
        }
        return normalized
    }

    /// Returns an existing installed add-on sharing the same normalized base URL (case-insensitive).
    public func duplicateAddon(forNormalizedURL normalized: String) -> AddonConfig? {
        addons.first { $0.baseURL.caseInsensitiveCompare(normalized) == .orderedSame }
    }

    /// Probes an add-on URL without modifying the installed list.
    public func testAddon(rawURL: String) async throws -> AddonConfig {
        let normalized = try Self.validateAddonURL(rawURL)
        let client = AddonClient(baseURL: normalized)
        let manifest = try await client.fetchManifest(forceRefresh: true)
        return AddonConfig(
            id: manifest.id,
            name: manifest.name ?? manifest.id,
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
    public func upsertAddon(_ config: AddonConfig, replacingId: String? = nil) {
        if let replacingId, let idx = addons.firstIndex(where: { $0.id == replacingId }) {
            let preserveEnabled = addons[idx].enabled
            let preserveQuality = addons[idx].preferredQuality
            var updated = config
            updated.enabled = preserveEnabled
            updated.preferredQuality = updated.preferredQuality ?? preserveQuality
            addons[idx] = updated
            addonClients.removeValue(forKey: replacingId)
        } else if let idx = addons.firstIndex(where: {
            $0.id == config.id || $0.baseURL.caseInsensitiveCompare(config.baseURL) == .orderedSame
        }) {
            addons[idx] = config
        } else {
            addons.append(config)
        }
        addonClients[config.id] = AddonClient(baseURL: config.baseURL, preferredQuality: config.preferredQuality)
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

    private func clientFor(_ config: AddonConfig) -> AddonClient {
        if let existing = addonClients[config.id] { return existing }
        let client = AddonClient(baseURL: config.baseURL, preferredQuality: config.preferredQuality)
        addonClients[config.id] = client
        return client
    }

    private func persistAddons() {
        if let data = try? JSONEncoder().encode(addons) {
            defaults.set(data, forKey: Self.addonsKey)
        }
    }
}
