import Foundation
import OSLog
import ReChordCore

extension AddonClient {
    // MARK: - Stream Byte Verification & Format Negotiation

    /// Probes the first 64 KB of an addon stream URL so codec, bit depth, and sample rate reflect
    /// the real delivered audio bytes rather than requested quality tiers (never fakes lossless).
    func buildVerifiedResolvedStream(
        streamURL: URL,
        headers: [String: String],
        declaredCodec: String?,
        declaredMimeType: String?,
        declaredSampleRate: Int?,
        declaredBitDepth: Int?,
        declaredBitrateKbps: Int?,
        addonName: String?,
        resolvedArtworkURL: URL? = nil
    ) async throws -> ResolvedStream {
        guard await isURLAllowedWithDNS(streamURL) else {
            throw AddonError.invalidBaseURL
        }
        let cleanHeaders = Self.sanitizeStreamHeaders(headers)
        let probed = await probeStreamBytes(url: streamURL, headers: cleanHeaders)
        if probed.rejectedAsNonAudio {
            throw AddonError.serverError("Add-on returned a non-audio stream response.")
        }

        let probeFormat = probed.format
        let effectiveMime = probed.contentType ?? declaredMimeType
        let inferredCodec = Self.inferCodecName(
            codec: declaredCodec,
            mimeType: effectiveMime,
            url: streamURL
        )
        // Byte-level probe always wins over server JSON hints; never fabricate "FLAC" when unverified.
        let codecName = probeFormat?.codecName ?? inferredCodec ?? "AAC"
        let isLossless = probeFormat?.isLossless ?? Self.isLosslessCodec(codecName)

        let sampleRate = probeFormat?.sampleRateHz ?? declaredSampleRate
        let bitDepth: Int? = isLossless ? (probeFormat?.bitDepth ?? declaredBitDepth) : nil
        let bitrate = declaredBitrateKbps ?? 0

        var effectiveHeaders = cleanHeaders
        if !effectiveHeaders.keys.contains(where: { $0.caseInsensitiveCompare("User-Agent") == .orderedSame }) {
            effectiveHeaders["User-Agent"] = Self.userAgent
        }

        return ResolvedStream(
            url: streamURL,
            headers: effectiveHeaders,
            mimeType: effectiveMime ?? Self.defaultMimeType(forCodec: codecName),
            codecName: codecName,
            bitrateKbps: bitrate,
            sampleRateHz: sampleRate,
            bitDepth: bitDepth,
            sourceKind: .addon,
            sourceName: addonName,
            resolvedArtworkURL: resolvedArtworkURL.map { CleartextGuard.upgradingPublicHTTPToHTTPS($0) }
        )
    }

    struct StreamProbeResult {
        let format: ProbedAudioFormat?
        let contentType: String?
        let rejectedAsNonAudio: Bool
    }

    func probeStreamBytes(url: URL, headers: [String: String]) async -> StreamProbeResult {
        guard await isURLAllowedWithDNS(url) else {
            return StreamProbeResult(format: nil, contentType: nil, rejectedAsNonAudio: true)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 6
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        for (k, v) in Self.sanitizeStreamHeaders(headers) {
            request.setValue(v, forHTTPHeaderField: k)
        }
        // Always apply Range LAST so server-provided headers can never widen the byte probe.
        request.setValue("bytes=0-65535", forHTTPHeaderField: "Range")
        do {
            let (data, response) = try await readBoundedBytes(for: request, maxBytes: Self.maxProbeBytes, truncateAtLimit: true)
            let http = response as? HTTPURLResponse
            let ct = http?.value(forHTTPHeaderField: "Content-Type")
            if let status = http?.statusCode, !(200...299).contains(status) {
                return StreamProbeResult(format: nil, contentType: ct, rejectedAsNonAudio: status >= 400)
            }
            let format = StreamFormatProbe.probe(data: data, contentType: ct, url: url)
            if format == nil, let lowerCT = ct?.lowercased(),
               (lowerCT.contains("text/html") || lowerCT.contains("application/json") || lowerCT.contains("text/plain")) {
                return StreamProbeResult(format: nil, contentType: ct, rejectedAsNonAudio: true)
            }
            return StreamProbeResult(format: format, contentType: ct, rejectedAsNonAudio: false)
        } catch {
            // Network timeout/probe error: don't blindly mark as rejected (let playback transport try or fail cleanly)
            return StreamProbeResult(format: nil, contentType: nil, rejectedAsNonAudio: false)
        }
    }

    func readBoundedBytes(
        for request: URLRequest,
        maxBytes: Int,
        truncateAtLimit: Bool
    ) async throws -> (Data, URLResponse) {
        let (stream, response) = try await session.bytes(for: request)
        var data = Data()
        let expected = response.expectedContentLength
        if !truncateAtLimit && expected > Int64(maxBytes) {
            throw AddonError.serverError("Add-on response exceeded maximum size.")
        }
        if expected > 0 && expected <= Int64(maxBytes) {
            data.reserveCapacity(Int(expected))
        }
        for try await byte in stream {
            if data.count >= maxBytes {
                if truncateAtLimit {
                    break
                } else {
                    throw AddonError.serverError("Add-on response exceeded maximum size.")
                }
            }
            data.append(byte)
        }
        return (data, response)
    }

    /// Negotiates addon query parameters matching Android `AddonClient.settingsFor(...)`.
    /// Declared manifest defaults go first; then `quality` is matched against the addon's own option list;
    /// finally `atmos` is pinned to the user's Dolby Atmos preference.
    static func settingsFor(
        tier: String,
        manifest: AddonManifest?,
        preferredQuality: String? = nil,
        dolbyAtmos: Bool = false
    ) -> [(String, String)] {
        let declared = manifest?.settings ?? []
        var orderedKeys: [String] = []
        var params: [String: String] = [:]

        func setParam(_ key: String, _ value: String) {
            if params[key] == nil {
                orderedKeys.append(key)
            }
            params[key] = value
        }

        for setting in declared {
            let key = setting.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { continue }
            if let def = setting.defaultValue, !def.isEmpty {
                setParam(key, def)
            }
        }

        let normalizedTier = tier.trimmingCharacters(in: .whitespacesAndNewlines)
        if !normalizedTier.isEmpty {
            let qualitySetting = declared.first { $0.id.lowercased() == "quality" }
            let optionValues: [String] = {
                let fromSetting = qualitySetting?.options.map(\.value).filter { !$0.isEmpty } ?? []
                if !fromSetting.isEmpty { return fromSetting }
                return manifest?.qualityOptions.filter { !$0.isEmpty } ?? []
            }()

            let upperTier = normalizedTier.uppercased()
            let wantsBestLossless = (upperTier == "LOSSLESS" || upperTier == "HI_RES_LOSSLESS")
            let picked = preferredQuality?.trimmingCharacters(in: .whitespacesAndNewlines)
            let validPicked = (picked?.isEmpty == false) ? picked : nil

            let chosen: String?
            if !wantsBestLossless {
                chosen = matchTier(upperTier, options: optionValues)
            } else if manifest == nil {
                chosen = validPicked
            } else if let validPicked,
                      let exact = optionValues.first(where: { $0.caseInsensitiveCompare(validPicked) == .orderedSame }) {
                chosen = exact
            } else {
                // Best-effort top tier: prefer first option listed by manifest (matches Android AddonClient.kt:251)
                chosen = optionValues.first
            }

            setParam("quality", chosen ?? normalizedTier)
        }

        let atmosSetting = declared.first { $0.id.lowercased() == "atmos" }
        let atmosOffWords: Set<String> = ["false", "off", "never", "no", "none", "stereo", "0"]
        if !dolbyAtmos {
            if let atmosSetting {
                let opts = atmosSetting.options.map(\.value)
                let defaultLower = atmosSetting.defaultValue?.lowercased() ?? ""
                let offOpt = opts.first { atmosOffWords.contains($0.lowercased()) }
                    ?? (atmosOffWords.contains(defaultLower) ? atmosSetting.defaultValue : nil)
                    ?? ((defaultLower == "true" || atmosSetting.type?.lowercased() == "boolean") ? "false" : "never")
                setParam("atmos", offOpt)
            } else {
                params.removeValue(forKey: "atmos")
                orderedKeys.removeAll { $0 == "atmos" }
            }
        } else if let atmosSetting {
            let current = params["atmos"]
            if current == nil || atmosOffWords.contains(current?.lowercased() ?? "") {
                let opts = atmosSetting.options.map(\.value)
                let onOpt = opts.first { $0.caseInsensitiveCompare("auto") == .orderedSame }
                    ?? opts.first { !atmosOffWords.contains($0.lowercased()) }
                    ?? (current?.lowercased() == "false" ? "true" : "auto")
                setParam("atmos", onOpt)
            }
        } else {
            setParam("atmos", "auto")
        }

        return orderedKeys.compactMap { key in
            guard let val = params[key] else { return nil }
            return (key, val)
        }
    }

    static func matchTier(_ tier: String, options: [String]) -> String? {
        guard !options.isEmpty else { return nil }
        if let exact = options.first(where: { $0.caseInsensitiveCompare(tier) == .orderedSame }) {
            return exact
        }
        let wanted: [String]
        switch tier.uppercased() {
        case "ATMOS":
            wanted = ["atmos", "dolby", "spatial", "immersive"]
        case "LOW":
            wanted = ["low", "standard", "normal", "96", "128", "aac"]
        default:
            wanted = ["high", "320", "mp3", "aac", "medium"]
        }
        return options.first { opt in
            let lower = opt.lowercased()
            return wanted.contains { lower.contains($0) }
        } ?? options.first
    }

    // MARK: - Codec & Format Helpers

    static func makeCandidate(from track: AddonTrack) -> TrackMatcher.Candidate {
        TrackMatcher.Candidate(
            id: track.id,
            title: track.title,
            artist: track.artist ?? "",
            albumName: track.album,
            durationSeconds: track.duration.flatMap {
                ($0.isFinite && $0 > 0) ? ReChordSafeMath.safeRoundedInt($0, min: 0, max: 86_400 * 7) : nil
            },
            isLossless: track.isLossless,
            isHiRes: track.isHiRes
        )
    }

    /// Infers codec strictly from explicit codec/container/MIME/extension signals — never from requested quality tier,
    /// and never defaults unknown streams to `"FLAC"`.
    static func inferCodecName(codec: String?, mimeType: String?, url: URL?) -> String? {
        let candidates = [codec, mimeType, url?.pathExtension]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        for raw in candidates {
            if raw.contains("flac") { return "FLAC" }
            if raw.contains("alac") { return "ALAC" }
            if raw.contains("wav") || raw.contains("pcm") { return "WAV" }
            if raw.contains("aiff") || raw.contains("aif") { return "AIFF" }
            if raw.contains("dsd") || raw.contains("dsf") || raw.contains("dff") { return "DSD" }
            if raw.contains("ec-3") || raw.contains("eac3") || raw.contains("atmos") || raw.contains("ac-4") { return "EAC3" }
            if raw.contains("ac-3") || raw.contains("ac3") { return "AC3" }
            if raw.contains("opus") { return "OPUS" }
            if raw.contains("mp3") || raw.contains("mpeg") { return "MP3" }
            if raw.contains("aac") || raw.contains("mp4a") || raw.contains("mp4") || raw.contains("m4a") { return "AAC" }
            if raw.contains("ogg") || raw.contains("vorbis") { return "OGG" }
        }
        return nil
    }

    static func isLosslessCodec(_ codec: String) -> Bool {
        let lower = codec.lowercased()
        return ["flac", "alac", "wav", "aiff", "pcm", "dsd"].contains { lower.contains($0) }
    }

    static func defaultMimeType(forCodec codec: String) -> String {
        switch codec.uppercased() {
        case "FLAC": return "audio/flac"
        case "WAV": return "audio/wav"
        case "AIFF": return "audio/aiff"
        case "MP3": return "audio/mpeg"
        case "OPUS": return "audio/opus"
        case "OGG": return "audio/ogg"
        default: return "audio/mp4"
        }
    }

    // MARK: - Rate-Limit Aware HTTP GET

    static var userAgent: String { ReChordVersion.userAgent }

    /// Parses an HTTP `Retry-After` header value in either delta-seconds or HTTP-date (RFC 1123 / RFC 850 / asctime) form.
    internal static func parseRetryAfterSeconds(_ raw: String?, now: Date = Date()) -> TimeInterval? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        if let seconds = TimeInterval(trimmed), seconds.isFinite {
            return max(0, seconds)
        }
        let formats = [
            "EEE, dd MMM yyyy HH:mm:ss zzz",
            "EEEE, dd-MMM-yy HH:mm:ss zzz",
            "EEE MMM d HH:mm:ss yyyy",
        ]
        for format in formats {
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.timeZone = TimeZone(secondsFromGMT: 0)
            df.dateFormat = format
            if let date = df.date(from: trimmed) {
                return max(0, date.timeIntervalSince(now))
            }
        }
        return nil
    }

    func getJSON<T: Decodable>(url: URL) async throws -> T {
        if let quietUntil, ContinuousClock.now < quietUntil {
            throw AddonError.rateLimited
        }
        guard await isURLAllowedWithDNS(url) else {
            throw AddonError.invalidBaseURL
        }
        if let quietUntil, ContinuousClock.now < quietUntil {
            throw AddonError.rateLimited
        }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")

        for attempt in 0..<2 {
            let (data, response) = try await readBoundedBytes(for: request, maxBytes: Self.maxJSONResponseBytes, truncateAtLimit: false)
            if let http = response as? HTTPURLResponse {
                if http.statusCode == 429 {
                    let parsed = Self.parseRetryAfterSeconds(http.value(forHTTPHeaderField: "Retry-After"))
                    let retrySeconds = parsed ?? 15.0
                    let now = ContinuousClock.now
                    let clampedCooldown = min(Self.maxRetryAfterSeconds, max(5.0, retrySeconds))
                    let myDeadline = now.advanced(by: .seconds(clampedCooldown))
                    if let existing = quietUntil {
                        quietUntil = max(existing, myDeadline)
                    } else {
                        quietUntil = myDeadline
                    }
                    if let parsed, parsed > 0 {
                        let parsedEligible = now.advanced(by: .seconds(min(Self.maxRetryAfterSeconds, parsed)))
                        if let existingEligible = retryEligibleAt {
                            retryEligibleAt = max(existingEligible, parsedEligible)
                        } else {
                            retryEligibleAt = parsedEligible
                        }
                    }

                    if attempt == 0,
                       let parsed,
                       parsed > 0,
                       parsed <= Self.maxCallWaitSeconds,
                       quietUntil == myDeadline {
                        try await Task.sleep(for: .seconds(parsed))
                        let wakeNow = ContinuousClock.now
                        if let eligible = retryEligibleAt, wakeNow < eligible {
                            throw AddonError.rateLimited
                        }
                        guard quietUntil == myDeadline else {
                            throw AddonError.rateLimited
                        }
                        quietUntil = nil
                        retryEligibleAt = nil
                        continue
                    }
                    throw AddonError.rateLimited
                }
                guard (200...299).contains(http.statusCode) else {
                    throw AddonError.httpStatus(http.statusCode)
                }
            }
            return try JSONDecoder().decode(T.self, from: data)
        }
        throw AddonError.rateLimited
    }
}
