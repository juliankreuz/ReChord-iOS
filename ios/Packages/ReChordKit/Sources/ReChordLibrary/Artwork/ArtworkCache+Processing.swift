import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import ReChordCore
#if canImport(UIKit)
import UIKit
#endif

extension ArtworkCache {
    static func fetchBoundedImageData(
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

    /// Upgrades public `http://` artwork URLs to `https://` for iOS ATS compatibility and upgrades
    /// tiny YouTube Music / Googleusercontent thumbnails (e.g. `=w60-h60`) to match requested size.
    /// Only rewrites resize directives on the URL path, never mutating `?query=` parameters.
    public static func normalizedRemoteURL(_ url: URL, targetPixels: Int) -> URL {
        let secureURL = CleartextGuard.upgradingPublicHTTPToHTTPS(url)
        guard let host = secureURL.host?.lowercased(),
              host.contains("googleusercontent.com") || host.contains("ggpht.com"),
              var comps = URLComponents(url: secureURL, resolvingAgainstBaseURL: false) else {
            return secureURL
        }
        let path = comps.percentEncodedPath
        let desired = targetPixels >= 512 ? 720 : (targetPixels >= 240 ? 544 : 256)
        // Match trailing Google image resize suffix on the path like `=w120-h120-l90-rj` or `=s120-c`
        if let eqRange = path.range(of: "=", options: .backwards) {
            let suffix = String(path[eqRange.upperBound...])
            if (suffix.contains("w") && suffix.contains("h")) || suffix.hasPrefix("s") {
                comps.percentEncodedPath = String(path[..<eqRange.lowerBound]) + "=w\(desired)-h\(desired)-l90-rj"
                return comps.url ?? secureURL
            }
        }
        return secureURL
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
