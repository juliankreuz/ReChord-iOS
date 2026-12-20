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

/// Extracted RGB color pair derived from album artwork for dynamic Now Playing backdrops.
public struct ArtworkTintSample: Sendable, Equatable {
    public let primaryRed: Double
    public let primaryGreen: Double
    public let primaryBlue: Double
    public let secondaryRed: Double
    public let secondaryGreen: Double
    public let secondaryBlue: Double

    public static let neutral = ArtworkTintSample(
        primaryRed: 0.14, primaryGreen: 0.14, primaryBlue: 0.16,
        secondaryRed: 0.08, secondaryGreen: 0.08, secondaryBlue: 0.09
    )

    public init(
        primaryRed: Double,
        primaryGreen: Double,
        primaryBlue: Double,
        secondaryRed: Double,
        secondaryGreen: Double,
        secondaryBlue: Double
    ) {
        self.primaryRed = primaryRed
        self.primaryGreen = primaryGreen
        self.primaryBlue = primaryBlue
        self.secondaryRed = secondaryRed
        self.secondaryGreen = secondaryGreen
        self.secondaryBlue = secondaryBlue
    }
}

/// Bounded LRU memory + disk-backed cache of downsampled `CGImage` thumbnails for embedded local & remote covers.
public actor ArtworkCache {
    public static let shared = ArtworkCache()

    private let cache: NSCache<NSString, CGImage>
    private let session: URLSession
    private var inFlight: [String: Task<CGImage?, Never>] = [:]
    private var tintCache: [String: ArtworkTintSample] = [:]

    public init(maxBytes: Int = 64 * 1024 * 1024, maxCount: Int = 320, session: URLSession? = nil) {
        let c = NSCache<NSString, CGImage>()
        c.totalCostLimit = maxBytes
        c.countLimit = maxCount
        self.cache = c

        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.default
            config.urlCache = URLCache(
                memoryCapacity: 32 * 1024 * 1024,
                diskCapacity: 128 * 1024 * 1024,
                diskPath: "ReChordArtworkCache"
            )
            config.requestCachePolicy = .returnCacheDataElseLoad
            config.timeoutIntervalForRequest = 15
            config.httpMaximumConnectionsPerHost = 6
            self.session = URLSession(configuration: config)
        }
    }

    public func purgeAll() {
        cache.removeAllObjects()
        tintCache.removeAll()
        session.configuration.urlCache?.removeAllCachedResponses()
    }

    public func diskUsageBytes() -> Int64 {
        let disk = Int64(session.configuration.urlCache?.currentDiskUsage ?? 0)
        let mem = Int64(session.configuration.urlCache?.currentMemoryUsage ?? 0)
        return disk + mem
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
        let key = "file:\(url.standardizedFileURL.path)#\(boundedSize)"
        if let hit = cache.object(forKey: key as NSString) {
            return hit
        }
        if let existing = inFlight[key] {
            return await existing.value
        }

        let task = Task<CGImage?, Never>(priority: .utility) {
            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped { url.stopAccessingSecurityScopedResource() }
            }
            let asset = AVURLAsset(url: url)
            guard let metadata = try? await asset.load(.commonMetadata) else { return nil }
            for item in metadata where item.commonKey == .commonKeyArtwork {
                if let data = try? await item.load(.dataValue),
                   let image = Self.downsample(data: data, maxPixelSize: boundedSize) {
                    return image
                }
            }
            return nil
        }

        inFlight[key] = task
        let result = await task.value
        inFlight[key] = nil

        if let result {
            store(result, forKey: key)
        }
        return result
    }

    /// Fetches, downsamples, and caches remote artwork (YouTube Music, Googleusercontent, Add-ons) with singleflight.
    public func thumbnail(forRemoteURL url: URL, maxPixelSize: Int = 256) async -> CGImage? {
        let boundedSize = max(32, maxPixelSize)
        let effectiveURL = Self.normalizedRemoteURL(url, targetPixels: boundedSize)
        let key = "url:\(effectiveURL.absoluteString)#\(boundedSize)"
        if let hit = cache.object(forKey: key as NSString) {
            return hit
        }
        if let existing = inFlight[key] {
            return await existing.value
        }

        let urlSession = self.session
        let task = Task<CGImage?, Never>(priority: .utility) {
            var request = URLRequest(url: effectiveURL)
            request.cachePolicy = .returnCacheDataElseLoad
            request.setValue(
                "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148",
                forHTTPHeaderField: "User-Agent"
            )
            do {
                let (data, response) = try await urlSession.data(for: request)
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    return nil
                }
                if let decoded = Self.downsample(data: data, maxPixelSize: boundedSize) {
                    return decoded
                }
                // Fallback to original URL if resized googleusercontent variant failed
                if effectiveURL != url {
                    let (fallbackData, fallbackResp) = try await urlSession.data(from: url)
                    if let http = fallbackResp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                        return nil
                    }
                    return Self.downsample(data: fallbackData, maxPixelSize: boundedSize)
                }
                return nil
            } catch {
                return nil
            }
        }

        inFlight[key] = task
        let result = await task.value
        inFlight[key] = nil

        if let result {
            store(result, forKey: key)
        }
        return result
    }

    /// Returns a cached or freshly extracted color sample for a track's artwork.
    public func tintSample(forKey key: String, image: CGImage) -> ArtworkTintSample {
        if let cached = tintCache[key] {
            return cached
        }
        let sample = Self.extractTintSample(from: image)
        if tintCache.count > 128 {
            tintCache.removeAll(keepingCapacity: true)
        }
        tintCache[key] = sample
        return sample
    }

    private func store(_ image: CGImage, forKey key: String) {
        let cost = image.bytesPerRow * image.height
        cache.setObject(image, forKey: key as NSString, cost: cost)
    }

    /// Upgrades tiny YouTube Music / Googleusercontent thumbnails (e.g. `=w60-h60`) to match requested size.
    public static func normalizedRemoteURL(_ url: URL, targetPixels: Int) -> URL {
        guard let host = url.host?.lowercased(),
              host.contains("googleusercontent.com") || host.contains("ggpht.com") else {
            return url
        }
        let raw = url.absoluteString
        let desired = targetPixels >= 512 ? 720 : (targetPixels >= 240 ? 544 : 256)
        // Match trailing Google image resize suffix like `=w120-h120-l90-rj` or `=s120-c`
        if let eqRange = raw.range(of: "=", options: .backwards) {
            let suffix = String(raw[eqRange.upperBound...])
            if suffix.contains("w") && suffix.contains("h") {
                let updated = String(raw[..<eqRange.lowerBound]) + "=w\(desired)-h\(desired)-l90-rj"
                return URL(string: updated) ?? url
            }
            if suffix.hasPrefix("s") {
                let updated = String(raw[..<eqRange.lowerBound]) + "=w\(desired)-h\(desired)-l90-rj"
                return URL(string: updated) ?? url
            }
        }
        return url
    }

    /// Downsamples raw image bytes using `ImageIO` into a clean sRGB RGBA8 `CGImage` ready for 120Hz GPU display.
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

    /// Redraws non-standard pixel formats (e.g. WebP/YUV/indexed) into standard sRGB premultiplied RGBA8.
    /// Prevents CoreVideo/Metal `-6680` pixel buffer warnings on Simulator and ensures uniform GPU upload.
    private static func normalizeToSRGB(_ image: CGImage) -> CGImage? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }

    /// Extracts two cohesive, darkened artwork colors for Now Playing dynamic backdrops (never purple fallback).
    public static func extractTintSample(from image: CGImage) -> ArtworkTintSample {
        let dim = 12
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

        var sumR = 0.0, sumG = 0.0, sumB = 0.0, count = 0.0
        var bestScore = -1.0
        var bestR = 0.16, bestG = 0.16, bestB = 0.18

        for i in 0..<(dim * dim) {
            let offset = i * 4
            let a = Double(pixels[offset + 3]) / 255.0
            guard a > 0.25 else { continue }
            let r = Double(pixels[offset]) / 255.0
            let g = Double(pixels[offset + 1]) / 255.0
            let b = Double(pixels[offset + 2]) / 255.0

            sumR += r
            sumG += g
            sumB += b
            count += 1.0

            let maxC = max(r, max(g, b))
            let minC = min(r, min(g, b))
            let sat = maxC > 0.001 ? (maxC - minC) / maxC : 0.0
            let lum = 0.299 * r + 0.587 * g + 0.114 * b
            // Favor mid-luminance, chromatic regions matching Android's ArtworkPalette seed heuristic.
            let lumWeight = 1.0 - abs(lum - 0.45) * 1.4
            let score = sat * 0.72 + max(0.0, lumWeight) * 0.28
            if score > bestScore && lum > 0.08 && lum < 0.90 {
                bestScore = score
                bestR = r
                bestG = g
                bestB = b
            }
        }

        guard count > 0 else { return .neutral }
        let avgR = sumR / count
        let avgG = sumG / count
        let avgB = sumB / count

        // Clamp brightness so white chrome/typography over the backdrop stays effortlessly legible.
        func darkWash(_ r: Double, _ g: Double, _ b: Double, cap: Double) -> (Double, Double, Double) {
            let lum = 0.299 * r + 0.587 * g + 0.114 * b
            let scale = lum > cap ? (cap / max(0.001, lum)) : 1.0
            return (
                min(0.45, max(0.04, r * scale)),
                min(0.45, max(0.04, g * scale)),
                min(0.45, max(0.04, b * scale))
            )
        }

        let p = darkWash(bestR, bestG, bestB, cap: 0.26)
        let s = darkWash(avgR, avgG, avgB, cap: 0.14)
        return ArtworkTintSample(
            primaryRed: p.0, primaryGreen: p.1, primaryBlue: p.2,
            secondaryRed: s.0, secondaryGreen: s.1, secondaryBlue: s.2
        )
    }
}
