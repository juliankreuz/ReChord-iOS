// ReChordLibrary — Bounded ImageIO artwork cache for local tags & remote URLs.
// Prevents OOM crashes, duplicate network fetches, and 120Hz scroll hitches.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
#if canImport(UIKit)
import UIKit
#endif

/// Extracted RGB color palette derived from album artwork for dynamic Now Playing backdrops
/// and song-reactive lyrics typography (Android `ArtworkPalette.kt` + `MeshGradient.kt` parity).
public struct ArtworkTintSample: Sendable, Equatable {
    public let primaryRed: Double
    public let primaryGreen: Double
    public let primaryBlue: Double
    public let secondaryRed: Double
    public let secondaryGreen: Double
    public let secondaryBlue: Double
    public let accentRed: Double
    public let accentGreen: Double
    public let accentBlue: Double
    public let deepRed: Double
    public let deepGreen: Double
    public let deepBlue: Double

    /// Four distinct vivid backdrop mesh blobs (Android `MeshGradient.kt` `tuned()` parity).
    public let blob1Red: Double
    public let blob1Green: Double
    public let blob1Blue: Double
    public let blob2Red: Double
    public let blob2Green: Double
    public let blob2Blue: Double
    public let blob3Red: Double
    public let blob3Green: Double
    public let blob3Blue: Double
    public let blob4Red: Double
    public let blob4Green: Double
    public let blob4Blue: Double

    /// Dimmed mesh base (`L = 0.12`, Android `MeshGradient.kt` `dimmed()` parity).
    public let meshBaseRed: Double
    public let meshBaseGreen: Double
    public let meshBaseBlue: Double

    /// Contrast-lifted dynamic lyrics accent (`DARK_ACCENT_MIN_LUMINANCE = 0.56`, Android `ArtworkPalette.kt` parity).
    /// Remains pure white `(1, 1, 1)` for neutral/monochrome covers.
    public let lyricAccentRed: Double
    public let lyricAccentGreen: Double
    public let lyricAccentBlue: Double

    /// Minimum WCAG relative luminance for dark-theme lyrics accent over matching gradients.
    public static let darkAccentMinLuminance: Double = 0.56
    /// Saturation threshold below which artwork is treated as neutral/monochrome.
    public static let chromaticSaturationThreshold: Double = 0.12

    public static let neutral = ArtworkTintSample(
        primaryRed: 0.16, primaryGreen: 0.16, primaryBlue: 0.16,
        secondaryRed: 0.10, secondaryGreen: 0.10, secondaryBlue: 0.10,
        accentRed: 0.22, accentGreen: 0.22, accentBlue: 0.22,
        deepRed: 0.06, deepGreen: 0.06, deepBlue: 0.06,
        blob1Red: 0.20, blob1Green: 0.20, blob1Blue: 0.20,
        blob2Red: 0.16, blob2Green: 0.16, blob2Blue: 0.16,
        blob3Red: 0.13, blob3Green: 0.13, blob3Blue: 0.13,
        blob4Red: 0.18, blob4Green: 0.18, blob4Blue: 0.18,
        meshBaseRed: 0.07, meshBaseGreen: 0.07, meshBaseBlue: 0.07,
        lyricAccentRed: 1.0, lyricAccentGreen: 1.0, lyricAccentBlue: 1.0
    )

    public init(
        primaryRed: Double,
        primaryGreen: Double,
        primaryBlue: Double,
        secondaryRed: Double,
        secondaryGreen: Double,
        secondaryBlue: Double,
        accentRed: Double? = nil,
        accentGreen: Double? = nil,
        accentBlue: Double? = nil,
        deepRed: Double? = nil,
        deepGreen: Double? = nil,
        deepBlue: Double? = nil,
        blob1Red: Double? = nil,
        blob1Green: Double? = nil,
        blob1Blue: Double? = nil,
        blob2Red: Double? = nil,
        blob2Green: Double? = nil,
        blob2Blue: Double? = nil,
        blob3Red: Double? = nil,
        blob3Green: Double? = nil,
        blob3Blue: Double? = nil,
        blob4Red: Double? = nil,
        blob4Green: Double? = nil,
        blob4Blue: Double? = nil,
        meshBaseRed: Double? = nil,
        meshBaseGreen: Double? = nil,
        meshBaseBlue: Double? = nil,
        lyricAccentRed: Double? = nil,
        lyricAccentGreen: Double? = nil,
        lyricAccentBlue: Double? = nil
    ) {
        self.primaryRed = primaryRed
        self.primaryGreen = primaryGreen
        self.primaryBlue = primaryBlue
        self.secondaryRed = secondaryRed
        self.secondaryGreen = secondaryGreen
        self.secondaryBlue = secondaryBlue
        let aR = accentRed ?? min(0.85, primaryRed * 1.15)
        let aG = accentGreen ?? min(0.85, primaryGreen * 1.15)
        let aB = accentBlue ?? min(0.85, primaryBlue * 1.15)
        let dR = deepRed ?? max(0.03, secondaryRed * 0.55)
        let dG = deepGreen ?? max(0.03, secondaryGreen * 0.55)
        let dB = deepBlue ?? max(0.03, secondaryBlue * 0.55)
        self.accentRed = aR
        self.accentGreen = aG
        self.accentBlue = aB
        self.deepRed = dR
        self.deepGreen = dG
        self.deepBlue = dB
        self.blob1Red = blob1Red ?? primaryRed
        self.blob1Green = blob1Green ?? primaryGreen
        self.blob1Blue = blob1Blue ?? primaryBlue
        self.blob2Red = blob2Red ?? aR
        self.blob2Green = blob2Green ?? aG
        self.blob2Blue = blob2Blue ?? aB
        self.blob3Red = blob3Red ?? secondaryRed
        self.blob3Green = blob3Green ?? secondaryGreen
        self.blob3Blue = blob3Blue ?? secondaryBlue
        self.blob4Red = blob4Red ?? dR
        self.blob4Green = blob4Green ?? dG
        self.blob4Blue = blob4Blue ?? dB
        self.meshBaseRed = meshBaseRed ?? dR
        self.meshBaseGreen = meshBaseGreen ?? dG
        self.meshBaseBlue = meshBaseBlue ?? dB
        self.lyricAccentRed = lyricAccentRed ?? 1.0
        self.lyricAccentGreen = lyricAccentGreen ?? 1.0
        self.lyricAccentBlue = lyricAccentBlue ?? 1.0
    }

    // MARK: - Pure Color Science Helpers (Unit-Testable)

    /// WCAG 2.1 linear-light relative luminance in `[0, 1]`.
    public static func relativeLuminance(r: Double, g: Double, b: Double) -> Double {
        func linear(_ c: Double) -> Double {
            let clamped = max(0, min(1, c))
            return clamped <= 0.04045 ? (clamped / 12.92) : pow((clamped + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }

    public static func rgbToHSL(_ r: Double, _ g: Double, _ b: Double) -> (h: Double, s: Double, l: Double) {
        let rc = max(0, min(1, r))
        let gc = max(0, min(1, g))
        let bc = max(0, min(1, b))
        let maxC = max(rc, max(gc, bc))
        let minC = min(rc, min(gc, bc))
        let l = (maxC + minC) * 0.5
        let delta = maxC - minC
        guard delta > 1e-6 else { return (0, 0, l) }
        let s = delta / (1.0 - abs(2.0 * l - 1.0))
        var h: Double
        if maxC == rc {
            h = 60.0 * (((gc - bc) / delta).truncatingRemainder(dividingBy: 6.0))
        } else if maxC == gc {
            h = 60.0 * (((bc - rc) / delta) + 2.0)
        } else {
            h = 60.0 * (((rc - gc) / delta) + 4.0)
        }
        if h < 0 { h += 360.0 }
        return (h, max(0, min(1, s)), max(0, min(1, l)))
    }

    public static func hslToRGB(_ h: Double, _ s: Double, _ l: Double) -> (r: Double, g: Double, b: Double) {
        let hue = ((h.truncatingRemainder(dividingBy: 360.0)) + 360.0).truncatingRemainder(dividingBy: 360.0)
        let sat = max(0, min(1, s))
        let lig = max(0, min(1, l))
        let c = (1.0 - abs(2.0 * lig - 1.0)) * sat
        let x = c * (1.0 - abs(((hue / 60.0).truncatingRemainder(dividingBy: 2.0)) - 1.0))
        let m = lig - c * 0.5
        let (r1, g1, b1): (Double, Double, Double)
        switch hue {
        case 0..<60: (r1, g1, b1) = (c, x, 0)
        case 60..<120: (r1, g1, b1) = (x, c, 0)
        case 120..<180: (r1, g1, b1) = (0, c, x)
        case 180..<240: (r1, g1, b1) = (0, x, c)
        case 240..<300: (r1, g1, b1) = (x, 0, c)
        default: (r1, g1, b1) = (c, 0, x)
        }
        return (max(0, min(1, r1 + m)), max(0, min(1, g1 + m)), max(0, min(1, b1 + m)))
    }

    /// Keeps neutral/monochrome artwork neutral instead of inventing a maroon/red hue.
    public static func adaptedArtworkSaturation(_ source: Double, minimum: Double, maximum: Double) -> Double {
        let sat = max(0, min(1, source))
        if sat < chromaticSaturationThreshold {
            return sat
        }
        return max(minimum, min(maximum, sat))
    }

    /// Raises HSL lightness (preserving hue & saturation) until WCAG relative luminance >= `minLuminance`.
    public static func liftLuminance(
        r: Double,
        g: Double,
        b: Double,
        minLuminance: Double = darkAccentMinLuminance
    ) -> (r: Double, g: Double, b: Double) {
        if relativeLuminance(r: r, g: g, b: b) >= minLuminance {
            return (r, g, b)
        }
        let hsl = rgbToHSL(r, g, b)
        var lo = hsl.l
        var hi = 0.96
        for _ in 0..<12 {
            let mid = (lo + hi) * 0.5
            let cand = hslToRGB(hsl.h, hsl.s, mid)
            if relativeLuminance(r: cand.r, g: cand.g, b: cand.b) < minLuminance {
                lo = mid
            } else {
                hi = mid
            }
        }
        return hslToRGB(hsl.h, hsl.s, hi)
    }

    /// Android `ArtworkPalette.kt` dark-theme lyrics accent: vibrant swatch boosted to sat `0.55..1.0`,
    /// lightness `0.62..0.78`, and lifted to `>= 0.56` WCAG luminance. Monochrome art returns pure white.
    public static func computeLyricAccent(fromVibrantRGB rgb: (Double, Double, Double)) -> (r: Double, g: Double, b: Double) {
        let hsl = rgbToHSL(rgb.0, rgb.1, rgb.2)
        if hsl.s < chromaticSaturationThreshold {
            return (1.0, 1.0, 1.0)
        }
        let sat = adaptedArtworkSaturation(hsl.s, minimum: 0.55, maximum: 1.0)
        let lig = max(0.62, min(0.78, hsl.l))
        let base = hslToRGB(hsl.h, sat, lig)
        return liftLuminance(r: base.r, g: base.g, b: base.b, minLuminance: darkAccentMinLuminance)
    }

    /// Android `MeshGradient.kt` 4-swatch selection, dedupe (`hueGap >= 15°` or `lightnessGap >= 0.12`),
    /// expansion (`+24°` hue / `+0.12` lightness), and tuning (`sat * 1.35`, `lightness 0.28..0.58`).
    public static func computeMeshSwatches(
        fromRankedRGB candidates: [(Double, Double, Double)]
    ) -> (blobs: [(Double, Double, Double)], base: (Double, Double, Double)) {
        func isClose(_ a: (Double, Double, Double), _ b: (Double, Double, Double)) -> Bool {
            let ha = rgbToHSL(a.0, a.1, a.2)
            let hb = rgbToHSL(b.0, b.1, b.2)
            let rawGap = abs(ha.h - hb.h)
            let hueGap = min(rawGap, 360.0 - rawGap)
            return hueGap < 15.0 && abs(ha.l - hb.l) < 0.12
        }

        var distinct: [(Double, Double, Double)] = []
        for c in candidates {
            if !distinct.contains(where: { isClose($0, c) }) {
                distinct.append(c)
                if distinct.count == 4 { break }
            }
        }

        if distinct.isEmpty {
            let fallback: [(Double, Double, Double)] = [
                (0.20, 0.20, 0.20),
                (0.16, 0.16, 0.16),
                (0.13, 0.13, 0.13),
                (0.18, 0.18, 0.18),
            ]
            return (fallback, (0.07, 0.07, 0.07))
        }

        let seedCount = distinct.count
        let hueOffsets: [Double] = [-12.0, 10.0, -20.0]
        let lightOffsets: [Double] = [0.10, -0.09, 0.16]
        var step = 0
        while distinct.count < 4 {
            let src = distinct[(distinct.count - seedCount) % seedCount]
            let hsl = rgbToHSL(src.0, src.1, src.2)
            let hDelta = hueOffsets[step % hueOffsets.count]
            let lDelta = lightOffsets[step % lightOffsets.count]
            var nextH = (hsl.h + hDelta).truncatingRemainder(dividingBy: 360.0)
            if nextH < 0 { nextH += 360.0 }
            let nextL = max(0.20, min(0.70, hsl.l + lDelta))
            // Keep monochrome covers neutral when expanding
            let nextS = hsl.s < chromaticSaturationThreshold ? 0.0 : hsl.s
            distinct.append(hslToRGB(nextH, nextS, nextL))
            step += 1
        }

        let tuned = distinct.prefix(4).map { rgb -> (Double, Double, Double) in
            let hsl = rgbToHSL(rgb.0, rgb.1, rgb.2)
            if hsl.s < chromaticSaturationThreshold {
                let l = max(0.14, min(0.28, hsl.l))
                return (l, l, l)
            }
            let s = min(1.0, hsl.s * 1.35)
            let l = max(0.28, min(0.58, hsl.l))
            return hslToRGB(hsl.h, s, l)
        }

        let firstHSL = rgbToHSL(tuned[0].0, tuned[0].1, tuned[0].2)
        let base = firstHSL.s < chromaticSaturationThreshold
            ? (0.07, 0.07, 0.07)
            : hslToRGB(firstHSL.h, firstHSL.s, 0.12)
        return (Array(tuned), base)
    }
}

/// Thread-safe wrapper around `NSCache<NSString, CGImage>` (`NSCache` is explicitly thread-safe in Foundation)
/// enabling zero-latency synchronous RAM hits on Frame 0 before any async actor hop.
private final class SendableImageRAMCache: @unchecked Sendable {
    let storage: NSCache<NSString, CGImage>

    init(maxBytes: Int, maxCount: Int) {
        let c = NSCache<NSString, CGImage>()
        c.totalCostLimit = maxBytes
        c.countLimit = maxCount
        self.storage = c
    }

    func object(forKey key: String) -> CGImage? {
        storage.object(forKey: key as NSString)
    }

    func setObject(_ image: CGImage, forKey key: String, cost: Int) {
        storage.setObject(image, forKey: key as NSString, cost: cost)
    }

    func removeObject(forKey key: String) {
        storage.removeObject(forKey: key as NSString)
    }

    func removeAllObjects() {
        storage.removeAllObjects()
    }
}

/// Strips auth headers (`X-Emby-Token`, `Authorization`) when an artwork request redirects across origins.
private final class ArtworkRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let fromURL = task.currentRequest?.url ?? task.originalRequest?.url,
              let toURL = request.url else {
            var sanitized = request
            sanitized.setValue(nil, forHTTPHeaderField: "X-Emby-Token")
            sanitized.setValue(nil, forHTTPHeaderField: "Authorization")
            completionHandler(sanitized)
            return
        }
        let fromScheme = fromURL.scheme?.lowercased()
        let toScheme = toURL.scheme?.lowercased()
        let fromHost = fromURL.host?.lowercased()
        let toHost = toURL.host?.lowercased()
        let fromPort = fromURL.port ?? (fromScheme == "https" ? 443 : 80)
        let toPort = toURL.port ?? (toScheme == "https" ? 443 : 80)
        if fromScheme != toScheme || fromHost != toHost || fromPort != toPort {
            var sanitized = request
            sanitized.setValue(nil, forHTTPHeaderField: "X-Emby-Token")
            sanitized.setValue(nil, forHTTPHeaderField: "Authorization")
            completionHandler(sanitized)
            return
        }
        completionHandler(request)
    }
}

private final class ArtworkHeaderProviderBox: @unchecked Sendable {
    private let lock = NSLock()
    private var provider: (@Sendable (URL) -> [String: String])?

    func set(_ next: (@Sendable (URL) -> [String: String])?) {
        lock.withLock { provider = next }
    }

    func headers(for url: URL) -> [String: String] {
        let fn = lock.withLock { provider }
        return fn?(url) ?? [:]
    }
}

private final class MissingLocalArtworkBox: @unchecked Sendable {
    private let lock = NSLock()
    private var paths: Set<String> = []
    private var order: [String] = []
    private let maxEntries: Int

    init(maxEntries: Int) {
        self.maxEntries = maxEntries
    }

    func contains(_ path: String) -> Bool {
        lock.withLock { paths.contains(path) }
    }

    var count: Int {
        lock.withLock { paths.count }
    }

    func record(_ path: String) {
        lock.withLock {
            guard !paths.contains(path) else { return }
            paths.insert(path)
            order.append(path)
            while order.count > maxEntries {
                let evicted = order.removeFirst()
                paths.remove(evicted)
            }
        }
    }

    func remove(_ path: String) {
        lock.withLock {
            if paths.remove(path) != nil {
                order.removeAll { $0 == path }
            }
        }
    }

    func removeAll() {
        lock.withLock {
            paths.removeAll()
            order.removeAll()
        }
    }
}

/// Bounded LRU memory + disk-backed cache of downsampled `CGImage` thumbnails for embedded local & remote covers.
public actor ArtworkCache {
    public typealias RequestHeadersProvider = @Sendable (URL) -> [String: String]
    public static let shared = ArtworkCache()

    private nonisolated let ramCache: SendableImageRAMCache
    private nonisolated let headerProviderBox = ArtworkHeaderProviderBox()
    private nonisolated let missingLocalBox = MissingLocalArtworkBox(maxEntries: ArtworkCache.maxMissingLocalEntries)
    private let redirectGuard: ArtworkRedirectGuard
    private let session: URLSession
    private var inFlight: [String: Task<CGImage?, Never>] = [:]
    private var tintCache: [String: ArtworkTintSample] = [:]
    private var tintOrder: [String] = []
    private var purgeGeneration: UInt64 = 0
    private static let maxTintEntries = 256
    private static let maxMissingLocalEntries = 1_024
    private static let maxRemoteArtworkBytes = 16 * 1024 * 1024

    public init(maxBytes: Int = 64 * 1024 * 1024, maxCount: Int = 320, session: URLSession? = nil) {
        self.ramCache = SendableImageRAMCache(maxBytes: maxBytes, maxCount: maxCount)
        let guardDelegate = ArtworkRedirectGuard()
        self.redirectGuard = guardDelegate

        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.default
            let cacheDirectory = FileManager.default
                .urls(for: .cachesDirectory, in: .userDomainMask)
                .first?
                .appendingPathComponent("ReChordArtworkCache", isDirectory: true)
            config.urlCache = URLCache(
                memoryCapacity: 32 * 1024 * 1024,
                diskCapacity: 128 * 1024 * 1024,
                directory: cacheDirectory
            )
            config.requestCachePolicy = .returnCacheDataElseLoad
            config.timeoutIntervalForRequest = 15
            config.httpMaximumConnectionsPerHost = 6
            self.session = URLSession(configuration: config, delegate: guardDelegate, delegateQueue: nil)
        }
    }

    /// Registers an optional per-URL auth header provider (e.g. origin-pinned Jellyfin `X-Emby-Token`).
    public nonisolated func setRequestHeadersProvider(_ provider: RequestHeadersProvider?) {
        headerProviderBox.set(provider)
    }

    /// Quantizes arbitrary view point sizes into 3 stable pixel buckets (`256`, `512`, `1024`) so
    /// Portrait ↔ Landscape resizes reuse the same decoded bitmap with zero cache-key churn.
    public static func cacheBucketPixels(for requestedPixels: Int) -> Int {
        let clamped = max(32, requestedPixels)
        if clamped <= 256 { return 256 }
        if clamped <= 512 { return 512 }
        return 1024
    }

    public static func fileCacheKey(for audioURL: URL, maxPixelSize: Int) -> String {
        "file:\(audioURL.standardizedFileURL.path)#\(max(32, maxPixelSize))"
    }

    public static func remoteCacheKey(for remoteURL: URL, maxPixelSize: Int) -> String {
        let boundedSize = max(32, maxPixelSize)
        let effectiveURL = Self.normalizedRemoteURL(remoteURL, targetPixels: boundedSize)
        return "url:\(effectiveURL.absoluteString)#\(boundedSize)"
    }

    /// Lock-free synchronous RAM cache lookup safe to call from `@MainActor` during SwiftUI `body`
    /// evaluation so cached covers appear on Frame 0 with zero placeholder flash.
    /// Falls back to a larger already-resident bucket (`512` / `1024`) when available, and optionally
    /// falls back to a smaller already-resident bucket (`512` / `256`, e.g. MiniPlayer cover) when
    /// `allowSmallerFallback` is `true` so dock transitions paint instantly while `1024px` decodes.
    public nonisolated func cachedThumbnailSync(
        forAudioURL audioURL: URL?,
        remoteURL: URL?,
        maxPixelSize: Int = 256,
        allowSmallerFallback: Bool = false
    ) -> CGImage? {
        let bounded = max(32, maxPixelSize)
        var candidateSizes = [bounded]
        if bounded < 512 { candidateSizes.append(512) }
        if bounded < 1024 { candidateSizes.append(1024) }
        if allowSmallerFallback {
            if bounded > 512 { candidateSizes.append(512) }
            if bounded > 256 { candidateSizes.append(256) }
        }

        if let audioURL {
            for px in candidateSizes {
                let key = Self.fileCacheKey(for: audioURL, maxPixelSize: px)
                if let hit = ramCache.object(forKey: key) {
                    return hit
                }
            }
        }
        if let remoteURL {
            for px in candidateSizes {
                let key = Self.remoteCacheKey(for: remoteURL, maxPixelSize: px)
                if let hit = ramCache.object(forKey: key) {
                    return hit
                }
            }
        }
        return nil
    }

    /// Warms adjacent queue track artwork into RAM off the main thread so disc swaps have zero decode delay.
    public func prefetch(
        forAudioURL audioURL: URL?,
        remoteURL: URL?,
        maxPixelSize: Int = 1024
    ) async {
        guard audioURL != nil || remoteURL != nil else { return }
        if cachedThumbnailSync(forAudioURL: audioURL, remoteURL: remoteURL, maxPixelSize: maxPixelSize) != nil {
            return
        }
        _ = await thumbnail(forAudioURL: audioURL, remoteURL: remoteURL, maxPixelSize: maxPixelSize)
    }

    public func purgeAll() {
        purgeGeneration &+= 1
        for (_, task) in inFlight {
            task.cancel()
        }
        inFlight.removeAll()
        ramCache.removeAllObjects()
        tintCache.removeAll()
        tintOrder.removeAll()
        missingLocalBox.removeAll()
        session.configuration.urlCache?.removeAllCachedResponses()
    }

    /// Updates the disk cache budget in megabytes (wired to `AppSettings.maxArtworkCacheMb`).
    public func updateDiskCacheLimit(megabytes: Int) {
        let clampedMb = max(32, min(2048, megabytes))
        session.configuration.urlCache?.diskCapacity = clampedMb * 1024 * 1024
    }

    /// Invalidates all cached thumbnail buckets and extracted tint samples for a local audio file.
    public func invalidate(forAudioURL url: URL) {
        purgeGeneration &+= 1
        let pathPrefix = url.standardizedFileURL.path
        let fileKeyPrefix = "file:\(pathPrefix)#"
        for px in [32, 64, 128, 256, 512, 1024] {
            let key = Self.fileCacheKey(for: url, maxPixelSize: px)
            ramCache.removeObject(forKey: key)
        }
        for key in Array(inFlight.keys) where key.hasPrefix(fileKeyPrefix) {
            inFlight[key]?.cancel()
            inFlight[key] = nil
            ramCache.removeObject(forKey: key)
        }
        tintCache = tintCache.filter { !$0.key.contains(pathPrefix) }
        tintOrder.removeAll { $0.contains(pathPrefix) }
        missingLocalBox.remove(pathPrefix)
    }

    /// Invalidates all negative-cached local no-art entries (e.g. after a local library rescan).
    public nonisolated func clearMissingLocalCache() {
        missingLocalBox.removeAll()
    }

    public nonisolated func isKnownMissingLocalArtwork(for audioURL: URL) -> Bool {
        missingLocalBox.contains(audioURL.standardizedFileURL.path)
    }

    public nonisolated var missingLocalArtworkCount: Int {
        missingLocalBox.count
    }

    private func recordMissingLocalArtwork(path: String) {
        missingLocalBox.record(path)
    }

    /// Invalidates all cached thumbnail buckets for a remote artwork URL.
    public func invalidate(forRemoteURL url: URL) {
        purgeGeneration &+= 1
        let buckets = [32, 64, 128, 256, 512, 1024]
        var prefixes = Set<String>(["url:\(url.absoluteString)#"])
        for px in buckets {
            let key = Self.remoteCacheKey(for: url, maxPixelSize: px)
            ramCache.removeObject(forKey: key)
            let normalized = Self.normalizedRemoteURL(url, targetPixels: px)
            prefixes.insert("url:\(normalized.absoluteString)#")
        }
        for key in Array(inFlight.keys) where prefixes.contains(where: { key.hasPrefix($0) }) {
            inFlight[key]?.cancel()
            inFlight[key] = nil
            ramCache.removeObject(forKey: key)
        }
    }

    public func diskUsageBytes() -> Int64 {
        Int64(session.configuration.urlCache?.currentDiskUsage ?? 0)
    }

    /// Loads artwork from a local audio file first, falling back to a remote thumbnail URL.
    public func thumbnail(
        forAudioURL audioURL: URL?,
        remoteURL: URL?,
        maxPixelSize: Int = 256
    ) async -> CGImage? {
        if let audioURL, let localImage = await thumbnail(forAudioURL: audioURL, maxPixelSize: maxPixelSize) {
            return localImage
        }
        if let remoteURL {
            return await thumbnail(forRemoteURL: remoteURL, maxPixelSize: maxPixelSize)
        }
        return nil
    }

    /// Loads and downsamples embedded artwork from a local audio file off the main thread.
    /// Singleflight deduplication ensures N list cells for the same album trigger only 1 decode.
    public func thumbnail(forAudioURL url: URL, maxPixelSize: Int = 256) async -> CGImage? {
        let boundedSize = max(32, maxPixelSize)
        let standardizedPath = url.standardizedFileURL.path
        let key = Self.fileCacheKey(for: url, maxPixelSize: boundedSize)
        if let hit = ramCache.object(forKey: key) {
            return hit
        }
        if missingLocalBox.contains(standardizedPath) {
            return nil
        }
        if let existing = inFlight[key] {
            return await existing.value
        }

        let generation = purgeGeneration
        enum LocalExtractOutcome: Sendable {
            case found(CGImage)
            case confirmedNoArtwork
            case transientFailure
        }
        let task = Task.detached(priority: .utility) { () -> LocalExtractOutcome in
            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped { url.stopAccessingSecurityScopedResource() }
            }
            let asset = AVURLAsset(url: url)
            let metadata: [AVMetadataItem]
            do {
                metadata = try await asset.load(.commonMetadata)
            } catch {
                return Self.isTransientLocalLoadError(error, filePath: standardizedPath)
                    ? .transientFailure
                    : .confirmedNoArtwork
            }
            let artworkItems = metadata.filter { $0.commonKey == .commonKeyArtwork }
            if artworkItems.isEmpty {
                return .confirmedNoArtwork
            }
            var hadTransientLoadError = false
            for item in artworkItems {
                if Task.isCancelled { return .transientFailure }
                do {
                    if let data = try await item.load(.dataValue),
                       data.count <= Self.maxRemoteArtworkBytes,
                       let image = Self.downsample(data: data, maxPixelSize: boundedSize) {
                        return .found(image)
                    }
                } catch {
                    if Self.isTransientLocalLoadError(error, filePath: standardizedPath) {
                        hadTransientLoadError = true
                    }
                }
            }
            return hadTransientLoadError ? .transientFailure : .confirmedNoArtwork
        }

        let imageTask = Task.detached(priority: .utility) { () -> CGImage? in
            let outcome = await withTaskCancellationHandler {
                await task.value
            } onCancel: {
                task.cancel()
            }
            switch outcome {
            case .found(let image): return image
            case .confirmedNoArtwork, .transientFailure: return nil
            }
        }

        inFlight[key] = imageTask
        defer {
            if inFlight[key] == imageTask {
                inFlight[key] = nil
            }
        }
        let outcome = await task.value
        let result: CGImage? = {
            if case .found(let image) = outcome { return image }
            return nil
        }()

        if purgeGeneration == generation {
            switch outcome {
            case .found(let image):
                missingLocalBox.remove(standardizedPath)
                store(image, forKey: key)
            case .confirmedNoArtwork:
                if !Task.isCancelled && FileManager.default.fileExists(atPath: standardizedPath) {
                    recordMissingLocalArtwork(path: standardizedPath)
                }
            case .transientFailure:
                break
            }
        }
        return result
    }

    /// Distinguishes transient local-file load failures (cancellation, missing/evicted/unreadable
    /// file, permission denied, iCloud/POSIX I/O error, media services reset) from permanent
    /// container-format limitations (e.g. `.dsf`/`.opus`/`.ogg` or files without AVFoundation tags).
    private static func isTransientLocalLoadError(_ error: Error, filePath: String) -> Bool {
        if Task.isCancelled || error is CancellationError {
            return true
        }
        guard FileManager.default.isReadableFile(atPath: filePath) else {
            return true
        }
        var current: NSError? = error as NSError
        var depth = 0
        while let nsErr = current, depth < 4 {
            if nsErr.domain == NSURLErrorDomain {
                return true
            }
            if nsErr.domain == NSCocoaErrorDomain {
                switch nsErr.code {
                case NSFileNoSuchFileError,
                     NSFileReadNoSuchFileError,
                     NSFileReadNoPermissionError,
                     NSUserCancelledError,
                     NSUbiquitousFileUnavailableError,
                     NSUbiquitousFileNotUploadedDueToQuotaError,
                     NSUbiquitousFileUbiquityServerNotAvailable:
                    return true
                default:
                    break
                }
            }
            if nsErr.domain == NSPOSIXErrorDomain,
               let posix = POSIXErrorCode(rawValue: Int32(nsErr.code)) {
                switch posix {
                case .EACCES, .EPERM, .ENOENT, .EBUSY, .EAGAIN, .ETIMEDOUT, .EINTR, .EIO:
                    return true
                default:
                    break
                }
            }
            #if os(iOS)
            if nsErr.domain == AVFoundationErrorDomain,
               let avCode = AVError.Code(rawValue: nsErr.code) {
                switch avCode {
                case .mediaServicesWereReset, .operationInterrupted:
                    return true
                default:
                    break
                }
            }
            #endif
            current = nsErr.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        return false
    }

    /// Fetches, downsamples, and caches remote artwork (YouTube Music, Googleusercontent, Add-ons) with singleflight.
    public func thumbnail(forRemoteURL url: URL, maxPixelSize: Int = 256) async -> CGImage? {
        let boundedSize = max(32, maxPixelSize)
        let effectiveURL = Self.normalizedRemoteURL(url, targetPixels: boundedSize)
        let key = Self.remoteCacheKey(for: url, maxPixelSize: boundedSize)
        if let hit = ramCache.object(forKey: key) {
            return hit
        }
        if let existing = inFlight[key] {
            return await existing.value
        }

        let generation = purgeGeneration
        let urlSession = self.session
        let headerBox = self.headerProviderBox
        let task = Task.detached(priority: .utility) { () -> CGImage? in
            var request = URLRequest(url: effectiveURL)
            request.cachePolicy = .returnCacheDataElseLoad
            request.setValue(
                "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148",
                forHTTPHeaderField: "User-Agent"
            )
            for (headerKey, headerValue) in headerBox.headers(for: effectiveURL) {
                request.setValue(headerValue, forHTTPHeaderField: headerKey)
            }
            do {
                let (data, response) = try await Self.fetchBoundedImageData(session: urlSession, request: request)
                let primaryOK = (response as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? true
                if primaryOK, let data, let decoded = Self.downsample(data: data, maxPixelSize: boundedSize) {
                    return decoded
                }
                if !primaryOK && effectiveURL == url {
                    return nil
                }
                // Fallback to original URL if resized googleusercontent variant failed
                if effectiveURL != url {
                    var fallbackReq = URLRequest(url: url)
                    fallbackReq.cachePolicy = .returnCacheDataElseLoad
                    for (headerKey, headerValue) in headerBox.headers(for: url) {
                        fallbackReq.setValue(headerValue, forHTTPHeaderField: headerKey)
                    }
                    let (fallbackData, fallbackResp) = try await Self.fetchBoundedImageData(session: urlSession, request: fallbackReq)
                    if let http = fallbackResp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                        return nil
                    }
                    if let fallbackData {
                        return Self.downsample(data: fallbackData, maxPixelSize: boundedSize)
                    }
                }
                return nil
            } catch {
                return nil
            }
        }

        inFlight[key] = task
        defer {
            if inFlight[key] == task {
                inFlight[key] = nil
            }
        }
        let result = await task.value

        if let result, purgeGeneration == generation {
            store(result, forKey: key)
        }
        return result
    }

    /// Returns a cached or freshly extracted color sample for a track's artwork.
    public func tintSample(forKey key: String, image: CGImage) -> ArtworkTintSample {
        if let cached = tintCache[key] {
            if let idx = tintOrder.firstIndex(of: key) {
                tintOrder.remove(at: idx)
            }
            tintOrder.append(key)
            return cached
        }
        let sample = Self.extractTintSample(from: image)
        tintCache[key] = sample
        tintOrder.append(key)
        while tintOrder.count > Self.maxTintEntries {
            let evicted = tintOrder.removeFirst()
            tintCache.removeValue(forKey: evicted)
        }
        return sample
    }

    /// Current tint cache count (used by unit tests to verify bounded LRU eviction).
    public var tintCacheCount: Int {
        tintCache.count
    }

    private func store(_ image: CGImage, forKey key: String) {
        let cost = image.bytesPerRow * image.height
        ramCache.setObject(image, forKey: key, cost: cost)
    }

    private static func fetchBoundedImageData(
        session: URLSession,
        request: URLRequest
    ) async throws -> (Data?, URLResponse) {
        let (bytes, response) = try await session.bytes(for: request)
        if let http = response as? HTTPURLResponse {
            if !(200..<300).contains(http.statusCode) {
                return (nil, response)
            }
            if http.expectedContentLength > Int64(maxRemoteArtworkBytes) {
                return (nil, response)
            }
        }
        var data = Data()
        if response.expectedContentLength > 0, response.expectedContentLength <= Int64(maxRemoteArtworkBytes) {
            data.reserveCapacity(Int(response.expectedContentLength))
        }
        for try await byte in bytes {
            if data.count >= maxRemoteArtworkBytes {
                return (nil, response)
            }
            data.append(byte)
        }
        return (data, response)
    }

    /// Upgrades tiny YouTube Music / Googleusercontent thumbnails (e.g. `=w60-h60`) to match requested size.
    /// Only rewrites resize directives on the URL path, never mutating `?query=` parameters.
    public static func normalizedRemoteURL(_ url: URL, targetPixels: Int) -> URL {
        guard let host = url.host?.lowercased(),
              host.contains("googleusercontent.com") || host.contains("ggpht.com"),
              var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url
        }
        let path = comps.percentEncodedPath
        let desired = targetPixels >= 512 ? 720 : (targetPixels >= 240 ? 544 : 256)
        // Match trailing Google image resize suffix on the path like `=w120-h120-l90-rj` or `=s120-c`
        if let eqRange = path.range(of: "=", options: .backwards) {
            let suffix = String(path[eqRange.upperBound...])
            if (suffix.contains("w") && suffix.contains("h")) || suffix.hasPrefix("s") {
                comps.percentEncodedPath = String(path[..<eqRange.lowerBound]) + "=w\(desired)-h\(desired)-l90-rj"
                return comps.url ?? url
            }
        }
        return url
    }

    /// Downsamples raw image bytes using `ImageIO` into a native sRGB premultiplied BGRA8 `CGImage` ready for 120Hz GPU display.
    public static func downsample(data: Data, maxPixelSize: Int) -> CGImage? {
        guard !data.isEmpty else { return nil }
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            return nil
        }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(32, maxPixelSize),
        ]
        guard let decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
            return nil
        }
        return normalizeToSRGB(decoded) ?? decoded
    }

    /// Redraws decoded artwork into native sRGB premultiplied BGRA8 (`kCVPixelFormatType_32BGRA`)
    /// with CoreGraphics-aligned row strides for zero-conversion Metal/IOSurface texture upload.
    private static func normalizeToSRGB(_ image: CGImage) -> CGImage? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }

    /// Extracts a cohesive artwork palette matching Android `MeshGradient.kt` (4 distinct vivid
    /// mesh blobs + dimmed base) and `ArtworkPalette.kt` (contrast-lifted `lyricAccent` with
    /// `DARK_ACCENT_MIN_LUMINANCE = 0.56`, remaining pure white on monochrome/grayscale sleeves).
    public static func extractTintSample(from image: CGImage) -> ArtworkTintSample {
        let dim = 32
        var pixels = [UInt8](repeating: 0, count: dim * dim * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let ctx = CGContext(
            data: &pixels,
            width: dim,
            height: dim,
            bitsPerComponent: 8,
            bytesPerRow: dim * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return .neutral
        }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: dim, height: dim))

        struct Cluster {
            var sumR: Double = 0
            var sumG: Double = 0
            var sumB: Double = 0
            var count: Int = 0
            var satSum: Double = 0
        }

        // 24 chromatic clusters (12 hue bins × 2 lightness bands) + 2 neutral bins (dark/light).
        var chromaticClusters = [Cluster](repeating: Cluster(), count: 24)
        var neutralClusters = [Cluster](repeating: Cluster(), count: 2)
        var sumR = 0.0, sumG = 0.0, sumB = 0.0, totalCount = 0.0

        for i in 0..<(dim * dim) {
            let offset = i * 4
            let a = Double(pixels[offset + 3]) / 255.0
            guard a > 0.25 else { continue }
            let r = min(1.0, (Double(pixels[offset]) / 255.0) / a)
            let g = min(1.0, (Double(pixels[offset + 1]) / 255.0) / a)
            let b = min(1.0, (Double(pixels[offset + 2]) / 255.0) / a)

            sumR += r
            sumG += g
            sumB += b
            totalCount += 1.0

            let hsl = ArtworkTintSample.rgbToHSL(r, g, b)
            // Default filter rejects near-black and near-white extremes when picking vivid swatches.
            if hsl.s >= ArtworkTintSample.chromaticSaturationThreshold && hsl.l >= 0.08 && hsl.l <= 0.92 {
                let hueBin = min(11, max(0, Int((hsl.h / 30.0).rounded(.down)) % 12))
                let lightBand = hsl.l >= 0.50 ? 1 : 0
                let idx = hueBin * 2 + lightBand
                chromaticClusters[idx].sumR += r
                chromaticClusters[idx].sumG += g
                chromaticClusters[idx].sumB += b
                chromaticClusters[idx].count += 1
                chromaticClusters[idx].satSum += hsl.s
            } else {
                let nIdx = hsl.l >= 0.45 ? 1 : 0
                neutralClusters[nIdx].sumR += r
                neutralClusters[nIdx].sumG += g
                neutralClusters[nIdx].sumB += b
                neutralClusters[nIdx].count += 1
                neutralClusters[nIdx].satSum += hsl.s
            }
        }

        guard totalCount > 0 else { return .neutral }
        let avgRGB = (sumR / totalCount, sumG / totalCount, sumB / totalCount)

        // Rank chromatic clusters by population (Android `paletteSwatches` sorted by population).
        let populatedChromatic = chromaticClusters
            .filter { $0.count >= 4 }
            .sorted { $0.count > $1.count }

        let rankedRGB: [(Double, Double, Double)]
        if !populatedChromatic.isEmpty {
            rankedRGB = populatedChromatic.map { c in
                let n = Double(c.count)
                return (c.sumR / n, c.sumG / n, c.sumB / n)
            }
        } else {
            let populatedNeutral = neutralClusters
                .filter { $0.count >= 4 }
                .sorted { $0.count > $1.count }
            rankedRGB = populatedNeutral.isEmpty
                ? [avgRGB]
                : populatedNeutral.map { c in
                    let n = Double(c.count)
                    return (c.sumR / n, c.sumG / n, c.sumB / n)
                }
        }

        // Android `MeshGradient.kt` 4 vivid distinct swatches + dimmed base.
        let mesh = ArtworkTintSample.computeMeshSwatches(fromRankedRGB: rankedRGB)
        let b1 = mesh.blobs[0]
        let b2 = mesh.blobs[1]
        let b3 = mesh.blobs[2]
        let b4 = mesh.blobs[3]
        let base = mesh.base

        // Android `ArtworkPalette.kt` vibrant swatch: maximizes `saturation * sqrt(population)`.
        let vibrantRGB: (Double, Double, Double)
        if let bestAccent = populatedChromatic.max(by: { lhs, rhs in
            let lhsMeanSat = lhs.satSum / Double(lhs.count)
            let rhsMeanSat = rhs.satSum / Double(rhs.count)
            return (lhsMeanSat * sqrt(Double(lhs.count))) < (rhsMeanSat * sqrt(Double(rhs.count)))
        }) {
            let n = Double(bestAccent.count)
            vibrantRGB = (bestAccent.sumR / n, bestAccent.sumG / n, bestAccent.sumB / n)
        } else {
            vibrantRGB = avgRGB
        }
        let lyricAccent = ArtworkTintSample.computeLyricAccent(fromVibrantRGB: vibrantRGB)

        // Populate backward-compatible darkened backdrop stops (`primary`, `accent`, `secondary`, `deep`)
        // while keeping full vivid Android `MeshGradient.kt` stops on `blob1...blob4`.
        let b1HSL = ArtworkTintSample.rgbToHSL(b1.0, b1.1, b1.2)
        let primary = ArtworkTintSample.hslToRGB(b1HSL.h, b1HSL.s, min(0.28, b1HSL.l))
        let accent = b2
        let secondary = b3
        let deep = base

        return ArtworkTintSample(
            primaryRed: primary.0, primaryGreen: primary.1, primaryBlue: primary.2,
            secondaryRed: secondary.0, secondaryGreen: secondary.1, secondaryBlue: secondary.2,
            accentRed: accent.0, accentGreen: accent.1, accentBlue: accent.2,
            deepRed: deep.0, deepGreen: deep.1, deepBlue: deep.2,
            blob1Red: b1.0, blob1Green: b1.1, blob1Blue: b1.2,
            blob2Red: b2.0, blob2Green: b2.1, blob2Blue: b2.2,
            blob3Red: b3.0, blob3Green: b3.1, blob3Blue: b3.2,
            blob4Red: b4.0, blob4Green: b4.1, blob4Blue: b4.2,
            meshBaseRed: base.0, meshBaseGreen: base.1, meshBaseBlue: base.2,
            lyricAccentRed: lyricAccent.r, lyricAccentGreen: lyricAccent.g, lyricAccentBlue: lyricAccent.b
        )
    }

    private static func rgbToHSV(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
        let maxC = max(r, max(g, b))
        let minC = min(r, min(g, b))
        let delta = maxC - minC
        let v = maxC
        let s = maxC > 0.0001 ? delta / maxC : 0.0
        var h = 0.0
        if delta > 0.0001 {
            if maxC == r {
                h = 60.0 * (((g - b) / delta).truncatingRemainder(dividingBy: 6.0))
            } else if maxC == g {
                h = 60.0 * (((b - r) / delta) + 2.0)
            } else {
                h = 60.0 * (((r - g) / delta) + 4.0)
            }
            if h < 0 { h += 360.0 }
        }
        return (h, s, v)
    }

    private static func hsvToRGB(_ h: Double, _ s: Double, _ v: Double) -> (Double, Double, Double) {
        let c = v * s
        let x = c * (1.0 - abs(((h / 60.0).truncatingRemainder(dividingBy: 2.0)) - 1.0))
        let m = v - c
        let (r1, g1, b1): (Double, Double, Double)
        switch h {
        case 0..<60: (r1, g1, b1) = (c, x, 0)
        case 60..<120: (r1, g1, b1) = (x, c, 0)
        case 120..<180: (r1, g1, b1) = (0, c, x)
        case 180..<240: (r1, g1, b1) = (0, x, c)
        case 240..<300: (r1, g1, b1) = (x, 0, c)
        default: (r1, g1, b1) = (c, 0, x)
        }
        return (r1 + m, g1 + m, b1 + m)
    }
}
