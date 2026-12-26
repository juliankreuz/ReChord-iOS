// ReChordNetwork — Multi-client YouTube Music stream resolver with Opus priority, byte-range verification & TTL cache.
// Mirrors Android StreamResolver.kt: always prefers Opus (`audio/webm; codecs="opus"` itag 251 &
// `audio/mp4; codecs="opus"` itag 774) before AAC/HLS fallback, and never probes video streams
// unless explicitly requested (user-selected Music Video or Music Video mode active).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import ReChordCore

/// Resolves YouTube Music `videoId` values into verified, directly playable audio (and optional video) URLs.
/// Prioritizes Opus-capable Android/Web clients (`androidVR`, `androidMusic`, `webRemix`) ahead of Apple clients
/// so YouTube Music audio always plays in Opus when available, falling back cleanly to AAC/HLS only when needed.
public actor StreamResolver {
    public static let shared = StreamResolver()

    /// Byte offset past YouTube's unauthenticated 1 MiB preview boundary (matches Android ReChord's `AUTH_BOUNDARY_BYTES`).
    static let authBoundaryBytes: Int64 = 1_048_576
    static let probeWindowBytes: Int64 = 16_384

    private let innerTube: InnerTubeClient
    private let probeSession: URLSession
    private let cipherSolver: YouTubeCipherSolver
    private var cache: [String: ResolvedStream] = [:]
    private var cacheOrder: [String] = []
    private var inFlight: [String: Task<ResolvedStream, Error>] = [:]
    private var invalidationGen: Int = 0
    private static let maxCacheEntries = 128
    private static let maxProbesPerClient = 4
    private static let maxProbeResponseBytes = 32_768
    private static let maxHLSManifestBytes = 512 * 1024

    /// Client order aligned with Android InnerTubeX: Opus-capable adaptive clients first, Apple HLS/MP4 clients as fallback.
    private let clientOrder: [PlayerClientProfile] = [
        .androidVR,
        .androidMusic,
        .webRemix,
        .visionOS,
        .ios,
        .iosRecent,
    ]

    /// Fallback client order when explicitly requesting MP4/AAC/HLS (e.g. if a WebM Opus stream fails to open).
    private let appleFallbackClientOrder: [PlayerClientProfile] = [
        .visionOS,
        .ios,
        .iosRecent,
        .androidVR,
        .androidMusic,
        .webRemix,
    ]

    public init(
        innerTube: InnerTubeClient = .shared,
        probeSession: URLSession? = nil,
        cipherSolver: YouTubeCipherSolver = .shared
    ) {
        self.innerTube = innerTube
        self.cipherSolver = cipherSolver
        if let probeSession {
            self.probeSession = probeSession
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.httpShouldSetCookies = false
            config.httpCookieStorage = nil
            config.httpCookieAcceptPolicy = .never
            config.urlCache = nil
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.timeoutIntervalForRequest = 6
            config.timeoutIntervalForResource = 8
            self.probeSession = URLSession(configuration: config)
        }
    }

    /// Computes a deterministic cache/in-flight key incorporating every resolution parameter and auth generation.
    internal static func makeCacheKey(
        videoId: String,
        preferOpus: Bool,
        includeVideo: Bool,
        maxKbps: Int,
        poToken: String?,
        authGeneration: Int
    ) -> String {
        let poHash: UInt64 = {
            guard let poToken, !poToken.isEmpty else { return 0 }
            // Deterministic FNV-1a 64-bit hash (stable across runs, avoids leaking raw poToken in keys).
            var h: UInt64 = 14_695_981_039_346_656_037
            for b in poToken.utf8 {
                h ^= UInt64(b)
                h = h &* 1_099_511_628_211
            }
            return h
        }()
        return "\(videoId)|\(preferOpus ? "opus" : "mp4")|\(includeVideo ? "vid" : "aud")|\(maxKbps)|\(poHash)|\(authGeneration)"
    }

    public func invalidate(videoId: String) {
        let prefix = "\(videoId)|"
        let matching = cache.keys.filter { $0.hasPrefix(prefix) }
        for key in matching {
            cache.removeValue(forKey: key)
        }
        cacheOrder.removeAll { $0.hasPrefix(prefix) }
    }

    /// Invalidates all cached and in-flight streams (e.g. on account/profile switch or sign-out).
    public func invalidateAll() {
        invalidationGen &+= 1
        for (_, task) in inFlight {
            task.cancel()
        }
        inFlight.removeAll()
        cache.removeAll()
        cacheOrder.removeAll()
    }

    public func clearCache() {
        invalidateAll()
    }

    /// Current cached stream count (for bounded-cache diagnostics & unit tests).
    public var cacheCount: Int {
        cache.count
    }

    private func storeInCache(_ stream: ResolvedStream, forKey key: String) {
        // Sweep expired entries before storing so stale URLs never accumulate.
        let expiredKeys = cache.compactMap { $0.value.isExpired ? $0.key : nil }
        for expired in expiredKeys {
            cache.removeValue(forKey: expired)
            cacheOrder.removeAll { $0 == expired }
        }
        cache[key] = stream
        cacheOrder.removeAll { $0 == key }
        cacheOrder.append(key)
        while cacheOrder.count > Self.maxCacheEntries {
            let evicted = cacheOrder.removeFirst()
            cache.removeValue(forKey: evicted)
        }
    }

    /// Resolves and verifies the best playable audio stream for `videoId`.
    /// By default (`includeVideo == false`, `preferOpus == true`), resolves **audio-only Opus** formats first
    /// (itag 251 WebM/Opus or itag 774 MP4/Opus) and never fetches or probes video streams during normal music playback.
    public func resolve(
        videoId: String,
        maxKbps: Int = Int.max,
        poToken: String? = nil,
        includeVideo: Bool = false,
        preferOpus: Bool = true
    ) async throws -> ResolvedStream {
        let gen = invalidationGen
        let cacheKey = Self.makeCacheKey(
            videoId: videoId,
            preferOpus: preferOpus,
            includeVideo: includeVideo,
            maxKbps: maxKbps,
            poToken: poToken,
            authGeneration: gen
        )
        if let cached = cache[cacheKey], !cached.isExpired, (!includeVideo || cached.videoURL != nil) {
            return cached
        }
        if let existing = inFlight[cacheKey] {
            return try await existing.value
        }

        let task = Task<ResolvedStream, Error> {
            try await performResolution(
                videoId: videoId,
                maxKbps: maxKbps,
                poToken: poToken,
                includeVideo: includeVideo,
                preferOpus: preferOpus
            )
        }
        inFlight[cacheKey] = task
        defer {
            if invalidationGen == gen {
                inFlight[cacheKey] = nil
            }
        }

        let resolved = try await task.value
        // Only cache if no auth switch / invalidation happened while the resolution was in flight.
        if invalidationGen == gen {
            storeInCache(resolved, forKey: cacheKey)
        }
        return resolved
    }

    /// On-demand video-only resolver called exclusively when the user explicitly selects a Music Video
    /// or turns Music Video mode ON. Never invoked during normal audio playback.
    public func resolveVideoOnly(
        videoId: String,
        poToken: String? = nil
    ) async -> (url: URL, headers: [String: String])? {
        let prefix = "\(videoId)|"
        if let cached = cache.first(where: { $0.key.hasPrefix(prefix) && !$0.value.isExpired && $0.value.videoURL != nil })?.value,
           let videoURL = cached.videoURL {
            return (videoURL, cached.videoHeaders ?? cached.headers)
        }
        // Prefer Apple-native HLS/MP4 video clients first for smooth AVPlayerLayer video playback.
        for profile in appleFallbackClientOrder {
            guard let rawData = try? await innerTube.playerData(videoId: videoId, profile: profile, poToken: poToken),
                  let json = (try? JSONSerialization.jsonObject(with: rawData)) as? [String: Any],
                  let streamingData = json["streamingData"] as? [String: Any] else {
                continue
            }
            let adaptive = streamingData["adaptiveFormats"] as? [[String: Any]] ?? []
            let muxed = streamingData["formats"] as? [[String: Any]] ?? []
            let allFormats = adaptive + muxed
            let hlsURL = (streamingData["hlsManifestUrl"] as? String).flatMap(URL.init(string:))
            let profileHeaders = profile.mediaHeaders()
            if let verified = await resolveVerifiedVideo(
                hlsURL: hlsURL,
                hlsHeaders: profileHeaders,
                formats: allFormats
            ) {
                return verified
            }
        }
        return nil
    }

    private func performResolution(
        videoId: String,
        maxKbps: Int,
        poToken: String?,
        includeVideo: Bool,
        preferOpus: Bool
    ) async throws -> ResolvedStream {
        var lastError: Error = InnerTubeError.unplayable("No playable audio streams found for \(videoId).")
        let profiles = preferOpus ? clientOrder : appleFallbackClientOrder
        var deferredFallback: ResolvedStream? = nil

        for profile in profiles {
            try Task.checkCancellation()
            do {
                let rawData = try await innerTube.playerData(videoId: videoId, profile: profile, poToken: poToken)
                guard let json = (try? JSONSerialization.jsonObject(with: rawData)) as? [String: Any] else {
                    continue
                }
                if let playability = json["playabilityStatus"] as? [String: Any],
                   let status = playability["status"] as? String,
                   status != "OK" {
                    let reason = (playability["reason"] as? String) ?? status
                    lastError = InnerTubeError.unplayable(reason)
                    continue
                }
                guard let streamingData = json["streamingData"] as? [String: Any] else {
                    continue
                }
                let videoDetailsMeta = Self.extractVideoDetailsMetadata(from: json)
                let adaptive = streamingData["adaptiveFormats"] as? [[String: Any]] ?? []
                let muxed = streamingData["formats"] as? [[String: Any]] ?? []
                let allFormats = adaptive + muxed

                let candidates = Self.selectBestAudioCandidates(
                    from: allFormats,
                    maxKbps: maxKbps,
                    preferOpus: preferOpus
                )
                let hlsURL = (streamingData["hlsManifestUrl"] as? String).flatMap(URL.init(string:))
                let profileHeaders = profile.mediaHeaders()

                for candidate in candidates.prefix(Self.maxProbesPerClient) {
                    try Task.checkCancellation()
                    // When preferring Opus, if a client only offers AAC, save the first verified AAC as a fallback
                    // while giving the remaining Opus-capable clients a chance to deliver real Opus first.
                    if preferOpus && !candidate.isOpus && deferredFallback != nil {
                        continue
                    }
                    let mintingClient = PlayerClientProfile.forStreamURL(candidate.url)
                    let headers = mintingClient.mediaHeaders()
                    let effectiveLength = candidate.contentLength ?? Self.extractContentLength(from: candidate.url)
                    var verifiedURL: URL? = nil
                    if profile.clientName == "WEB_REMIX",
                       let transformed = await cipherSolver.transformNIfNeeded(url: candidate.url),
                       transformed != candidate.url,
                       await probeStreamURL(transformed, contentLength: effectiveLength, headers: headers) {
                        verifiedURL = transformed
                    } else if await probeStreamURL(candidate.url, contentLength: effectiveLength, headers: headers) {
                        verifiedURL = candidate.url
                    }
                    if let resolvedURL = verifiedURL {
                        let verifiedVideo: (url: URL, headers: [String: String])? = includeVideo
                            ? await resolveVerifiedVideo(
                                hlsURL: hlsURL,
                                hlsHeaders: profileHeaders,
                                formats: allFormats
                            )
                            : nil
                        let stream = ResolvedStream(
                            url: resolvedURL,
                            headers: headers,
                            mimeType: candidate.mimeType,
                            codecName: candidate.codecName,
                            bitrateKbps: candidate.bitrateKbps,
                            sampleRateHz: candidate.sampleRateHz,
                            contentLength: effectiveLength,
                            expiresAt: extractExpiry(from: resolvedURL),
                            sourceKind: .youtube,
                            videoURL: verifiedVideo?.url,
                            videoHeaders: verifiedVideo?.headers,
                            resolvedAuthor: videoDetailsMeta.author,
                            resolvedTitle: videoDetailsMeta.title,
                            resolvedArtworkURL: videoDetailsMeta.artworkURL
                        )
                        if !preferOpus || candidate.isOpus {
                            return stream
                        }
                        deferredFallback = stream
                        break
                    }
                }

                // Cipher fallback for formats delivering `signatureCipher` / `cipher` instead of direct `url`.
                if let cipherStream = await resolveCipherCandidates(
                    from: allFormats,
                    hlsURL: hlsURL,
                    profileHeaders: profileHeaders,
                    maxKbps: maxKbps,
                    preferOpus: preferOpus,
                    includeVideo: includeVideo,
                    hasDeferredFallback: deferredFallback != nil,
                    resolvedAuthor: videoDetailsMeta.author,
                    resolvedTitle: videoDetailsMeta.title,
                    resolvedArtworkURL: videoDetailsMeta.artworkURL
                ) {
                    if !preferOpus || cipherStream.codecName == "OPUS" {
                        return cipherStream
                    }
                    if deferredFallback == nil {
                        deferredFallback = cipherStream
                    }
                }

                // Native Apple AVPlayer HLS fallback (only used if adaptive streams didn't deliver Opus/MP4).
                if deferredFallback == nil, let hlsURL {
                    let hlsProbe = await probeHLSManifest(hlsURL, headers: profileHeaders)
                    if hlsProbe.playable {
                        let videoChoice: (url: URL, headers: [String: String])?
                        if includeVideo {
                            if hlsProbe.hasVideo {
                                videoChoice = (hlsURL, profileHeaders)
                            } else {
                                videoChoice = await resolveVerifiedMP4Video(from: allFormats)
                            }
                        } else {
                            videoChoice = nil
                        }
                        let hlsStream = ResolvedStream(
                            url: hlsURL,
                            headers: profileHeaders,
                            mimeType: "application/vnd.apple.mpegurl",
                            codecName: "AAC",
                            bitrateKbps: 128,
                            sampleRateHz: 44_100,
                            contentLength: nil,
                            expiresAt: extractExpiry(from: hlsURL),
                            sourceKind: .youtube,
                            videoURL: videoChoice?.url,
                            videoHeaders: videoChoice?.headers,
                            resolvedAuthor: videoDetailsMeta.author,
                            resolvedTitle: videoDetailsMeta.title,
                            resolvedArtworkURL: videoDetailsMeta.artworkURL
                        )
                        if !preferOpus {
                            return hlsStream
                        }
                        deferredFallback = hlsStream
                    }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
            }
        }

        try Task.checkCancellation()
        if let fallback = deferredFallback {
            return fallback
        }

        // Last-resort WEB_REMIX cipher pass with active `signatureTimestamp` (`sts`) from player `base.js`.
        if let sts = await cipherSolver.signatureTimestamp(),
           let rawData = try? await innerTube.playerData(
               videoId: videoId,
               profile: .webRemix,
               poToken: poToken,
               signatureTimestamp: sts
           ),
           let json = (try? JSONSerialization.jsonObject(with: rawData)) as? [String: Any],
           let streamingData = json["streamingData"] as? [String: Any] {
            let stsMeta = Self.extractVideoDetailsMetadata(from: json)
            let adaptive = streamingData["adaptiveFormats"] as? [[String: Any]] ?? []
            let muxed = streamingData["formats"] as? [[String: Any]] ?? []
            let allFormats = adaptive + muxed
            let hlsURL = (streamingData["hlsManifestUrl"] as? String).flatMap(URL.init(string:))
            let profileHeaders = PlayerClientProfile.webRemix.mediaHeaders()
            if let solved = await resolveCipherCandidates(
                from: allFormats,
                hlsURL: hlsURL,
                profileHeaders: profileHeaders,
                maxKbps: maxKbps,
                preferOpus: preferOpus,
                includeVideo: includeVideo,
                hasDeferredFallback: false,
                resolvedAuthor: stsMeta.author,
                resolvedTitle: stsMeta.title,
                resolvedArtworkURL: stsMeta.artworkURL
            ) {
                return solved
            }
        }
        throw lastError
    }

    internal static func extractVideoDetailsMetadata(from json: [String: Any]) -> (author: String?, title: String?, artworkURL: URL?) {
        guard let details = json["videoDetails"] as? [String: Any] else {
            return (nil, nil, nil)
        }
        var author = (details["author"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let raw = author, !raw.isEmpty {
            if raw.lowercased().hasSuffix(" - topic") {
                let stripped = String(raw.dropLast(" - topic".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                author = stripped.isEmpty ? raw : stripped
            }
            if author?.caseInsensitiveCompare("Unknown Artist") == .orderedSame {
                author = nil
            }
        } else {
            author = nil
        }
        let rawTitle = (details["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = (rawTitle?.isEmpty == false) ? rawTitle : nil
        let artworkURL: URL? = {
            guard let thumbContainer = details["thumbnail"] as? [String: Any],
                  let thumbnails = thumbContainer["thumbnails"] as? [[String: Any]],
                  !thumbnails.isEmpty else {
                return nil
            }
            let best = thumbnails.max { lhs, rhs in
                let lw = lhs["width"] as? Int ?? 0
                let rw = rhs["width"] as? Int ?? 0
                return lw < rw
            }
            guard let raw = (best?["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty,
                  let parsed = URL(string: raw.hasPrefix("//") ? "https:\(raw)" : raw) else {
                return nil
            }
            return CleartextGuard.upgradingPublicHTTPToHTTPS(parsed)
        }()
        return (author, title, artworkURL)
    }

    private func resolveCipherCandidates(
        from formats: [[String: Any]],
        hlsURL: URL?,
        profileHeaders: [String: String],
        maxKbps: Int,
        preferOpus: Bool,
        includeVideo: Bool,
        hasDeferredFallback: Bool,
        resolvedAuthor: String? = nil,
        resolvedTitle: String? = nil,
        resolvedArtworkURL: URL? = nil
    ) async -> ResolvedStream? {
        var cipherFormats: [(rawCipher: String, dict: [String: Any])] = []
        for fmt in formats {
            guard fmt["url"] == nil,
                  let mimeType = fmt["mimeType"] as? String,
                  mimeType.lowercased().hasPrefix("audio/") else {
                continue
            }
            if let rawCipher = (fmt["signatureCipher"] as? String) ?? (fmt["cipher"] as? String),
               !rawCipher.isEmpty {
                cipherFormats.append((rawCipher, fmt))
            }
        }
        guard !cipherFormats.isEmpty else { return nil }

        var unlockedFormats: [[String: Any]] = []
        for entry in cipherFormats.prefix(Self.maxProbesPerClient * 2) {
            if Task.isCancelled { return nil }
            if let solvedURL = await cipherSolver.resolveCipherFormat(entry.rawCipher) {
                var copy = entry.dict
                copy["url"] = solvedURL.absoluteString
                unlockedFormats.append(copy)
            }
        }
        guard !unlockedFormats.isEmpty else { return nil }

        let candidates = Self.selectBestAudioCandidates(
            from: unlockedFormats,
            maxKbps: maxKbps,
            preferOpus: preferOpus
        )
        for candidate in candidates.prefix(Self.maxProbesPerClient) {
            if Task.isCancelled { return nil }
            if preferOpus && !candidate.isOpus && hasDeferredFallback {
                continue
            }
            let mintingClient = PlayerClientProfile.forStreamURL(candidate.url)
            let headers = mintingClient.mediaHeaders()
            let effectiveLength = candidate.contentLength ?? Self.extractContentLength(from: candidate.url)
            if await probeStreamURL(candidate.url, contentLength: effectiveLength, headers: headers) {
                let verifiedVideo: (url: URL, headers: [String: String])? = includeVideo
                    ? await resolveVerifiedVideo(
                        hlsURL: hlsURL,
                        hlsHeaders: profileHeaders,
                        formats: formats
                    )
                    : nil
                return ResolvedStream(
                    url: candidate.url,
                    headers: headers,
                    mimeType: candidate.mimeType,
                    codecName: candidate.codecName,
                    bitrateKbps: candidate.bitrateKbps,
                    sampleRateHz: candidate.sampleRateHz,
                    contentLength: effectiveLength,
                    expiresAt: extractExpiry(from: candidate.url),
                    sourceKind: .youtube,
                    videoURL: verifiedVideo?.url,
                    videoHeaders: verifiedVideo?.headers,
                    resolvedAuthor: resolvedAuthor,
                    resolvedTitle: resolvedTitle,
                    resolvedArtworkURL: resolvedArtworkURL
                )
            }
        }
        // Solved cipher URLs all failed byte-range verification: invalidate cached base.js so
        // a rotated YouTube player script is re-fetched cleanly on the next pass.
        if !candidates.isEmpty {
            await cipherSolver.invalidateCache()
        }
        return nil
    }

    internal struct AudioCandidate: Sendable, Equatable {
        let url: URL
        let mimeType: String
        let codecName: String
        let bitrateKbps: Int
        let sampleRateHz: Int?
        let contentLength: Int64?
        let isOpus: Bool
        let isMP4Native: Bool
    }

    /// Selects and ranks playable audio candidates matching Android StreamResolver priority:
    /// - When `preferOpus == true` (default): Opus streams (`audio/mp4; codecs="opus"` itag 774 and
    ///   `audio/webm; codecs="opus"` itag 251) ALWAYS rank ahead of AAC, ordered by highest bitrate within ceiling.
    /// - When `preferOpus == false`: MP4/AAC native streams rank first (used strictly as fallback if WebM Opus fails).
    internal static func selectBestAudioCandidates(
        from formats: [[String: Any]],
        maxKbps: Int,
        preferOpus: Bool = true
    ) -> [AudioCandidate] {
        var candidates: [AudioCandidate] = []
        for fmt in formats {
            guard let rawURL = fmt["url"] as? String,
                  let url = URL(string: rawURL),
                  let mimeType = fmt["mimeType"] as? String,
                  mimeType.lowercased().hasPrefix("audio/") else {
                continue
            }
            let bitrateBps = (fmt["averageBitrate"] as? Int) ?? (fmt["bitrate"] as? Int) ?? 128_000
            let kbps = max(1, bitrateBps / 1000)
            let sampleRate = (fmt["audioSampleRate"] as? String).flatMap(Int.init)
            let contentLength = (fmt["contentLength"] as? String).flatMap(Int64.init)
            let lowerMime = mimeType.lowercased()
            let itag = fmt["itag"] as? Int
            let isOpus = lowerMime.contains("opus") || itag == 251 || itag == 250 || itag == 249 || itag == 774
            let isMP4 = lowerMime.contains("audio/mp4") || lowerMime.contains("mp4a")
            let codecName: String
            if isOpus {
                codecName = "OPUS"
            } else if isMP4 {
                codecName = "AAC"
            } else if lowerMime.contains("vorbis") {
                codecName = "VORBIS"
            } else {
                codecName = "AUDIO"
            }

            candidates.append(AudioCandidate(
                url: url,
                mimeType: mimeType,
                codecName: codecName,
                bitrateKbps: kbps,
                sampleRateHz: sampleRate ?? (isOpus ? 48_000 : nil),
                contentLength: contentLength,
                isOpus: isOpus,
                isMP4Native: isMP4
            ))
        }

        let withinCeiling = candidates.filter { $0.bitrateKbps <= maxKbps }
        let pool = withinCeiling.isEmpty ? candidates : withinCeiling

        if preferOpus {
            return pool.sorted { lhs, rhs in
                if lhs.isOpus != rhs.isOpus {
                    return lhs.isOpus
                }
                if lhs.bitrateKbps != rhs.bitrateKbps {
                    return lhs.bitrateKbps > rhs.bitrateKbps
                }
                // Tie-break same-bitrate Opus: MP4/Opus (itag 774) and WebM/Opus (itag 251) both work cleanly
                if lhs.isMP4Native != rhs.isMP4Native {
                    return lhs.isMP4Native
                }
                return false
            }
        } else {
            let mp4Only = pool.filter { $0.isMP4Native && !$0.isOpus }
            let finalPool = mp4Only.isEmpty ? pool : mp4Only
            return finalPool.sorted { lhs, rhs in
                if lhs.isMP4Native != rhs.isMP4Native {
                    return lhs.isMP4Native
                }
                return lhs.bitrateKbps > rhs.bitrateKbps
            }
        }
    }

    /// Resolves a verified playable video stream: prefers Apple-native HLS master playlists containing video
    /// renditions (avoiding YouTube's adaptive video 403/PoToken restrictions), falling back to probed MP4 video.
    private func resolveVerifiedVideo(
        hlsURL: URL?,
        hlsHeaders: [String: String],
        formats: [[String: Any]]
    ) async -> (url: URL, headers: [String: String])? {
        if let hlsURL {
            let probe = await probeHLSManifest(hlsURL, headers: hlsHeaders)
            if probe.playable && probe.hasVideo {
                return (hlsURL, hlsHeaders)
            }
        }
        return await resolveVerifiedMP4Video(from: formats)
    }

    private func resolveVerifiedMP4Video(from formats: [[String: Any]]) async -> (url: URL, headers: [String: String])? {
        let candidates = selectBestVideoCandidates(from: formats)
        for url in candidates.prefix(3) {
            let headers = PlayerClientProfile.forStreamURL(url).mediaHeaders()
            if await probeVideoURL(url, headers: headers) {
                return (url, headers)
            }
        }
        return nil
    }

    private func selectBestVideoCandidates(from formats: [[String: Any]]) -> [URL] {
        let mp4Videos = formats.compactMap { fmt -> (URL, Int, Bool)? in
            guard let raw = fmt["url"] as? String,
                  let url = URL(string: raw),
                  let mime = fmt["mimeType"] as? String,
                  mime.lowercased().contains("video/mp4") else {
                return nil
            }
            let height = fmt["height"] as? Int ?? 0
            guard height > 0 && height <= 1080 else { return nil }
            let isH264 = mime.lowercased().contains("avc1")
            return (url, height, isH264)
        }
        // Prefer H.264 (universal hardware decode) and 720p/1080p
        return mp4Videos
            .sorted { lhs, rhs in
                if lhs.2 != rhs.2 { return lhs.2 }
                return lhs.1 > rhs.1
            }
            .map(\.0)
    }

    /// Inspects an HLS master playlist to confirm whether it advertises playable video stream variants.
    public static func hlsManifestHasVideo(_ manifestText: String) -> Bool {
        let lines = manifestText.components(separatedBy: .newlines)
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("#EXT-X-STREAM-INF:") else { continue }
            let upper = trimmed.uppercased()
            if upper.contains("RESOLUTION=") {
                return true
            }
            if upper.contains("AVC1") || upper.contains("HVC1") || upper.contains("HEV1") || upper.contains("AV01") {
                return true
            }
        }
        return false
    }

    /// Computes the Range header for probing past YouTube's 1 MiB unauthenticated boundary when the track is long enough.
    static func probeRangeHeader(contentLength: Int64?) -> String {
        if let length = contentLength, length > authBoundaryBytes + probeWindowBytes {
            let start = authBoundaryBytes
            let end = min(start + probeWindowBytes - 1, length - 1)
            return "bytes=\(start)-\(end)"
        }
        return "bytes=0-\(probeWindowBytes - 1)"
    }

    private static func extractContentLength(from url: URL) -> Int64? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?
            .first(where: { $0.name == "clen" })?
            .value
            .flatMap(Int64.init)
    }

    /// Probes past YouTube's 1 MiB auth boundary (when applicable) and verifies `audio/*` Content-Type
    /// so URLs that 403 mid-stream (e.g. un-PoTokened ANDROID_VR/IOS) are rejected before reaching playback.
    private func probeStreamURL(_ url: URL, contentLength: Int64?, headers: [String: String]) async -> Bool {
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue(Self.probeRangeHeader(contentLength: contentLength), forHTTPHeaderField: "Range")
        for (k, v) in headers {
            req.setValue(v, forHTTPHeaderField: k)
        }
        do {
            let (data, response) = try await readBoundedProbe(for: req, maxBytes: Self.maxProbeResponseBytes)
            guard let http = response as? HTTPURLResponse else { return false }
            guard (http.statusCode == 200 || http.statusCode == 206), !data.isEmpty else { return false }
            if let contentType = http.value(forHTTPHeaderField: "Content-Type")?.lowercased(),
               !contentType.hasPrefix("audio/") && !contentType.contains("octet-stream") {
                return false
            }
            return true
        } catch {
            return false
        }
    }

    private func probeVideoURL(_ url: URL, headers: [String: String]) async -> Bool {
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("bytes=0-\(Self.probeWindowBytes - 1)", forHTTPHeaderField: "Range")
        for (k, v) in headers {
            req.setValue(v, forHTTPHeaderField: k)
        }
        do {
            let (data, response) = try await readBoundedProbe(for: req, maxBytes: Self.maxProbeResponseBytes)
            guard let http = response as? HTTPURLResponse else { return false }
            guard (http.statusCode == 200 || http.statusCode == 206), !data.isEmpty else { return false }
            if let contentType = http.value(forHTTPHeaderField: "Content-Type")?.lowercased(),
               !contentType.hasPrefix("video/") && !contentType.contains("octet-stream") {
                return false
            }
            return true
        } catch {
            return false
        }
    }

    private func probeHLSManifest(_ url: URL, headers: [String: String]) async -> (playable: Bool, hasVideo: Bool) {
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        for (k, v) in headers {
            req.setValue(v, forHTTPHeaderField: k)
        }
        do {
            let (data, response) = try await readBoundedProbe(for: req, maxBytes: Self.maxHLSManifestBytes)
            guard let http = response as? HTTPURLResponse else { return (false, false) }
            guard (200...299).contains(http.statusCode), !data.isEmpty else { return (false, false) }
            let text = String(data: data, encoding: .utf8) ?? ""
            guard text.contains("#EXTM3U") else { return (false, false) }
            return (true, Self.hlsManifestHasVideo(text))
        } catch {
            return (false, false)
        }
    }

    private func readBoundedProbe(for request: URLRequest, maxBytes: Int) async throws -> (Data, URLResponse) {
        let (stream, response) = try await probeSession.bytes(for: request)
        var data = Data()
        data.reserveCapacity(min(maxBytes, 16_384))
        for try await byte in stream {
            data.append(byte)
            if data.count >= maxBytes { break }
        }
        return (data, response)
    }

    private func extractExpiry(from url: URL) -> Date {
        let now = Date().timeIntervalSince1970
        let maxExpiry = now + 24 * 3_600
        if let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let rawExpire = components.queryItems?.first(where: { $0.name == "expire" })?.value,
           let epoch = TimeInterval(rawExpire),
           epoch.isFinite,
           epoch > now {
            // Keep a 5-minute safety margin before actual googlevideo expiry, clamped to [now + 60s, now + 24h].
            let safeEpoch = min(maxExpiry, max(now + 60, epoch - 300))
            return Date(timeIntervalSince1970: safeEpoch)
        }
        return Date(timeIntervalSince1970: now + 3_600)
    }
}
