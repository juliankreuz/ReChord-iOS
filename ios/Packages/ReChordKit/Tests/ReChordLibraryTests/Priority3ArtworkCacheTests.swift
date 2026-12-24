// ReChordLibraryTests — Regression tests ensuring ArtworkCache never leaks a relative cache dir into CWD.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import ReChordLibrary

@Suite("Priority 3 — ArtworkCache Disk Directory Containment")
struct Priority3ArtworkCacheTests {

    @Test("Initializing ArtworkCache does not create ReChordArtworkCache inside current working directory")
    func artworkCacheDoesNotLeakIntoCurrentDirectory() {
        let cwd = FileManager.default.currentDirectoryPath
        let leakedPath = URL(fileURLWithPath: cwd, isDirectory: true)
            .appendingPathComponent("ReChordArtworkCache", isDirectory: true)
            .path

        let existedBefore = FileManager.default.fileExists(atPath: leakedPath)
        let cache = ArtworkCache(maxBytes: 4 * 1024 * 1024, maxCount: 16)
        _ = cache

        if !existedBefore {
            #expect(!FileManager.default.fileExists(atPath: leakedPath))
        }
    }

    @Test("Downsampled artwork normalizes to native sRGB premultiplied BGRA8 for CoreVideo/Metal")
    func downsampleProducesNativeBGRA8() throws {
        let width = 64
        let height = 64
        let srcSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let srcCtx = try #require(
            CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: srcSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            )
        )
        srcCtx.setFillColor(red: 0.25, green: 0.5, blue: 0.75, alpha: 1.0)
        srcCtx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let srcImage = try #require(srcCtx.makeImage())

        let pngData = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(pngData, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, srcImage, nil)
        #expect(CGImageDestinationFinalize(dest))

        let decoded = try #require(ArtworkCache.downsample(data: pngData as Data, maxPixelSize: 64))
        #expect(decoded.width == 64)
        #expect(decoded.height == 64)
        #expect(decoded.bitsPerComponent == 8)
        #expect(decoded.alphaInfo == .premultipliedFirst)
        #expect(decoded.byteOrderInfo == .order32Little)
        #expect(decoded.colorSpace?.name == CGColorSpace.sRGB)
    }
}
