// Dynamic 4-Blob Mesh Backdrop Cache & View (shared by NowPlayingView, DetailHeroHeader, ReplayCreditCardView, and ReChordApp).
import CoreGraphics
import ReChordCore
import ReChordLibrary
import SwiftUI
#if os(iOS)
import UIKit
#endif

// MARK: - Dynamic 4-Blob Mesh Backdrop (Android MeshGradient.kt Parity)

@MainActor
public final class MeshBackdropCache: NSObject {
    public static let shared = MeshBackdropCache(maxEntries: 8)

    private struct Key: Hashable {
        let b1: UInt32
        let b2: UInt32
        let b3: UInt32
        let b4: UInt32
        let base: UInt32
    }

    private let maxEntries: Int
    private var entries: [Key: CGImage] = [:]
    private var order: [Key] = []

    init(maxEntries: Int = 8) {
        self.maxEntries = max(1, maxEntries)
        super.init()
        #if canImport(UIKit)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleMemoryWarning),
            name: UIApplication.didReceiveMemoryWarningNotification,
            object: nil
        )
        #endif
    }

    deinit {
        #if canImport(UIKit)
        NotificationCenter.default.removeObserver(self)
        #endif
    }

    #if canImport(UIKit)
    @objc private func handleMemoryWarning() {
        purgeAll()
    }
    #endif

    public func purgeAll() {
        entries.removeAll(keepingCapacity: false)
        order.removeAll(keepingCapacity: false)
    }

    public func backdropImage(for tint: ArtworkTintSample) -> CGImage? {
        let key = Key(
            b1: Self.pack(tint.blob1Red, tint.blob1Green, tint.blob1Blue),
            b2: Self.pack(tint.blob2Red, tint.blob2Green, tint.blob2Blue),
            b3: Self.pack(tint.blob3Red, tint.blob3Green, tint.blob3Blue),
            b4: Self.pack(tint.blob4Red, tint.blob4Green, tint.blob4Blue),
            base: Self.pack(tint.meshBaseRed, tint.meshBaseGreen, tint.meshBaseBlue)
        )
        if let cached = entries[key] {
            if let idx = order.firstIndex(of: key) {
                order.remove(at: idx)
            }
            order.append(key)
            return cached
        }
        guard let image = Self.renderBackdrop(for: tint) else { return nil }
        entries[key] = image
        order.append(key)
        while order.count > maxEntries {
            let evicted = order.removeFirst()
            entries.removeValue(forKey: evicted)
        }
        return image
    }

    private static func pack(_ r: Double, _ g: Double, _ b: Double) -> UInt32 {
        let ri = UInt32(max(0, min(255, Int((r * 255.0).rounded()))))
        let gi = UInt32(max(0, min(255, Int((g * 255.0).rounded()))))
        let bi = UInt32(max(0, min(255, Int((b * 255.0).rounded()))))
        return (ri << 16) | (gi << 8) | bi
    }

    /// Pre-rasterizes the 4 smootherStep radial blobs + dimmed base + top-to-bottom vignette into
    /// a compact 160x240 sRGB CGImage (~150 KB VRAM, < 0.5 ms CPU) so GPU never runs a 64pt full-screen blur.
    private static func renderBackdrop(for tint: ArtworkTintSample) -> CGImage? {
        let width = 160
        let height = 240
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 255, count: bytesPerRow * height)

        // Anchors scaled identically to the former .scaleEffect(1.3) around (0.5, 0.5)
        let anchors: [(Double, Double)] = [
            (0.20, 0.25),
            (0.80, 0.20),
            (0.75, 0.80),
            (0.25, 0.75),
        ]
        let blobs: [(Double, Double, Double)] = [
            (tint.blob1Red, tint.blob1Green, tint.blob1Blue),
            (tint.blob2Red, tint.blob2Green, tint.blob2Blue),
            (tint.blob3Red, tint.blob3Green, tint.blob3Blue),
            (tint.blob4Red, tint.blob4Green, tint.blob4Blue),
        ]
        // Effective blur-softened radius in aspect-normalized space
        let aspect = Double(width) / Double(height)
        let invRadius = 1.0 / 0.88
        let blobAlpha = 0.82

        for y in 0..<height {
            let ny = (Double(y) + 0.5) / Double(height)
            // Inverse of 1.3 scale around center (0.5, 0.5)
            let sy = 0.5 + (ny - 0.5) / 1.3
            // Top-to-bottom readability vignette (0.10 -> 0.38 black overlay)
            let vignetteKeep = 1.0 - (0.10 + 0.28 * ny)
            let rowOffset = y * bytesPerRow

            for x in 0..<width {
                let nx = (Double(x) + 0.5) / Double(width)
                let sx = 0.5 + (nx - 0.5) / 1.3

                var r = tint.meshBaseRed
                var g = tint.meshBaseGreen
                var b = tint.meshBaseBlue

                for i in 0..<4 {
                    let dx = (sx - anchors[i].0) * aspect
                    let dy = sy - anchors[i].1
                    let d = (dx * dx + dy * dy).squareRoot() * invRadius
                    if d < 1.0 {
                        let s = d * d * d * (d * (d * 6.0 - 15.0) + 10.0)
                        let a = blobAlpha * (1.0 - s)
                        let invA = 1.0 - a
                        r = blobs[i].0 * a + r * invA
                        g = blobs[i].1 * a + g * invA
                        b = blobs[i].2 * a + b * invA
                    }
                }

                r *= vignetteKeep
                g *= vignetteKeep
                b *= vignetteKeep

                let idx = rowOffset + x * 4
                pixels[idx] = UInt8(max(0, min(255, Int(r * 255.0))))
                pixels[idx + 1] = UInt8(max(0, min(255, Int(g * 255.0))))
                pixels[idx + 2] = UInt8(max(0, min(255, Int(b * 255.0))))
                pixels[idx + 3] = 255
            }
        }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let data = Data(pixels)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }
}

public struct DynamicMeshBackdropView: View {
    public let tint: ArtworkTintSample
    public let reduceBlur: Bool

    public init(tint: ArtworkTintSample, reduceBlur: Bool) {
        self.tint = tint
        self.reduceBlur = reduceBlur
    }

    public var body: some View {
        ZStack {
            // Unconditional opaque base prevents underlying tabs/Settings from bleeding
            // through during track-to-track artwork/mesh cross-fades.
            Color(red: 0.04, green: 0.04, blue: 0.05)

            if reduceBlur {
                ZStack {
                    LinearGradient(
                        colors: [tint.blob1, tint.blob2, tint.blob3, tint.meshBase],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    LinearGradient(
                        colors: [Color.black.opacity(0.14), Color.black.opacity(0.42)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
            } else if let meshImage = MeshBackdropCache.shared.backdropImage(for: tint) {
                Image(decorative: meshImage, scale: 1.0)
                    .resizable()
                    .interpolation(.high)
            } else {
                tint.meshBase
            }
        }
    }
}
