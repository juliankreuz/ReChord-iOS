// ReChordNetwork — Multi-client YouTube Music stream resolver with byte-range verification & TTL cache.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import ReChordCore

/// Resolves YouTube Music `videoId` values into verified, directly playable audio (and optional video) URLs.
/// Tries native visionOS / iOS / Android VR / Android Music / Web Remix clients in priority order and probes each
/// candidate URL with a tiny byte-range GET before caching or returning it to the audio engine.
public actor StreamResolver {
    public static let shared = StreamResolver()

    /// Byte offset past YouTube's unauthenticated 1 MiB preview boundary (matches Android ReChord's `AUTH_BOUNDARY_BYTES`).
    static let authBoundaryBytes: Int64 = 1_048_576
    static let probeWindowBytes: Int64 = 16_384

    private let innerTube: InnerTubeClient
    private let probeSession: URLSession
    private var cache: [String: ResolvedStream] = [:]
    private var inFlight: [String: Task<ResolvedStream, Error>] = [:]
    private let clientOrder: [PlayerClientProfile] = [
        .visionOS,
        .ios,
        .androidVR,
        .androidMusic,
        .iosRecent,
        .webRemix,
    ]

    public init(innerTube: InnerTubeClient = .shared) {
        self.innerTube = innerTube
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 8
        self.probeSession = URLSession(configuration: config)
    }

    public func invalidate(videoId: String) {
        cache.removeValue(forKey: videoId)
    }

    public func clearCache() {
        cache.removeAll()
    }

    /// Resolves and verifies the best playable audio (and optional verified video) stream for `videoId`.
    public func resolve(
        videoId: String,
        maxKbps: Int = Int.max,
        poToken: String? = nil
    ) async throws -> ResolvedStream {
        if let cached = cache[videoId], !cached.isExpired {
            return cached
        }
        if let existing = inFlight[videoId] {
            return try await existing.value
        }

        let task = Task<ResolvedStream, Error> {
            try await performResolution(videoId: videoId, maxKbps: maxKbps, poToken: poToken)
        }
        inFlight[videoId] = task
        defer { inFlight[videoId] = nil }

        let resolved = try await task.value
        cache[videoId] = resolved
        return resolved
    }

    private func performResolution(
        videoId: String,
        maxKbps: Int,
        poToken: String?
    ) async throws -> ResolvedStream {
        var lastError: Error = InnerTubeError.unplayable("No playable audio streams found for \(videoId).")

        for profile in clientOrder {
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
                let adaptive = streamingData["adaptiveFormats"] as? [[String: Any]] ?? []
                let muxed = streamingData["formats"] as? [[String: Any]] ?? []
                let allFormats = adaptive + muxed

                let candidates = selectBestAudioCandidates(from: allFormats, maxKbps: maxKbps)
                let hlsURL = (streamingData["hlsManifestUrl"] as? String).flatMap(URL.init(string:))
                let profileHeaders = profile.mediaHeaders()

                for candidate in candidates {
                    let mintingClient = PlayerClientProfile.forStreamURL(candidate.url)
                    let headers = mintingClient.mediaHeaders()
                    let effectiveLength = candidate.contentLength ?? Self.extractContentLength(from: candidate.url)
                    if await probeStreamURL(candidate.url, contentLength: effectiveLength, headers: headers) {
                        let verifiedVideo = await resolveVerifiedVideo(
                            hlsURL: hlsURL,
                            hlsHeaders: profileHeaders,
                            formats: allFormats
                        )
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
                            videoHeaders: verifiedVideo?.headers
                        )
                    }
                }

                // Native Apple AVPlayer fallback: if adaptive MP4 formats didn't pass probe, try HLS manifest.
                // YouTube's visionOS / iOS HLS master playlists carry both audio and video variants, so when
                // the HLS playlist includes video renditions we pass `videoURL = hlsURL` and RemoteStreamPlayer
                // renders directly from the active audioPlayer with zero extra network requests or 403 failures.
                if let hlsURL {
                    let hlsProbe = await probeHLSManifest(hlsURL, headers: profileHeaders)
                    if hlsProbe.playable {
                        let videoChoice: (url: URL, headers: [String: String])?
                        if hlsProbe.hasVideo {
                            videoChoice = (hlsURL, profileHeaders)
                        } else {
                            videoChoice = await resolveVerifiedMP4Video(from: allFormats)
                        }
                        return ResolvedStream(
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
                            videoHeaders: videoChoice?.headers
                        )
                    }
                }
            } catch {
                lastError = error
            }
        }

        throw lastError
    }

    private struct AudioCandidate {
        let url: URL
        let mimeType: String
        let codecName: String
        let bitrateKbps: Int
        let sampleRateHz: Int?
        let contentLength: Int64?
        let isMP4Native: Bool
    }

    private func selectBestAudioCandidates(from formats: [[String: Any]], maxKbps: Int) -> [AudioCandidate] {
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
            let isMP4 = lowerMime.contains("audio/mp4") || lowerMime.contains("mp4a")
            let codecName = isMP4 ? "AAC" : (lowerMime.contains("opus") ? "OPUS" : "AUDIO")

            candidates.append(AudioCandidate(
                url: url,
                mimeType: mimeType,
                codecName: codecName,
                bitrateKbps: kbps,
                sampleRateHz: sampleRate,
                contentLength: contentLength,
                isMP4Native: isMP4
            ))
        }

        let withinCeiling = candidates.filter { $0.bitrateKbps <= maxKbps }
        let pool = withinCeiling.isEmpty ? candidates : withinCeiling

        // Prefer native CoreAudio MP4/AAC first (zero transcode, guaranteed AVPlayer & AVAudioFile support),
        // then highest bitrate within ceiling.
        let mp4Only = pool.filter { $0.isMP4Native }
        let finalPool = mp4Only.isEmpty ? pool : mp4Only
        return finalPool.sorted { lhs, rhs in
            if lhs.isMP4Native != rhs.isMP4Native {
                return lhs.isMP4Native
            }
            return lhs.bitrateKbps > rhs.bitrateKbps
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
    /// so URLs that 403 mid-stream (e.g. un-PoTokened ANDROID_VR/IOS) are rejected before reaching AVPlayer.
    private func probeStreamURL(_ url: URL, contentLength: Int64?, headers: [String: String]) async -> Bool {
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue(Self.probeRangeHeader(contentLength: contentLength), forHTTPHeaderField: "Range")
        for (k, v) in headers {
            req.setValue(v, forHTTPHeaderField: k)
        }
        do {
            let (data, response) = try await probeSession.data(for: req)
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
            let (data, response) = try await probeSession.data(for: req)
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
            let (data, response) = try await probeSession.data(for: req)
            guard let http = response as? HTTPURLResponse else { return (false, false) }
            guard (200...299).contains(http.statusCode), !data.isEmpty else { return (false, false) }
            let text = String(data: data, encoding: .utf8) ?? ""
            guard text.contains("#EXTM3U") else { return (false, false) }
            return (true, Self.hlsManifestHasVideo(text))
        } catch {
            return (false, false)
        }
    }

    private func extractExpiry(from url: URL) -> Date {
        if let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let rawExpire = components.queryItems?.first(where: { $0.name == "expire" })?.value,
           let epoch = TimeInterval(rawExpire) {
            // Keep a 5-minute safety margin before actual googlevideo expiry
            return Date(timeIntervalSince1970: max(Date().timeIntervalSince1970 + 60, epoch - 300))
        }
        return Date().addingTimeInterval(3_600)
    }
}
