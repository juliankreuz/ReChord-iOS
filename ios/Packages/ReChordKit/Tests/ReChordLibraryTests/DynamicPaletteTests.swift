// ReChordLibraryTests — Unit tests for Android ArtworkPalette.kt & MeshGradient.kt color science parity:
// dynamic lyrics contrast lifting (>= 0.56 WCAG luminance), monochrome neutrality, and 4 vivid mesh blobs.

import Foundation
import Testing
@testable import ReChordLibrary

@Suite("Dynamic Lyrics Accent & Mesh Backdrop Palette")
struct DynamicPaletteTests {

    @Test("Dynamic lyrics accent lifts dark saturated colors to >= 0.56 WCAG luminance")
    func lyricAccentContrastLift() {
        let darkColors: [(Double, Double, Double)] = [
            (0.05, 0.12, 0.72), // deep cobalt blue
            (0.65, 0.04, 0.08), // deep crimson red
            (0.04, 0.38, 0.14), // deep forest green
            (0.42, 0.24, 0.02), // dark amber brown
        ]

        for rgb in darkColors {
            let lifted = ArtworkTintSample.computeLyricAccent(fromVibrantRGB: rgb)
            let lum = ArtworkTintSample.relativeLuminance(r: lifted.r, g: lifted.g, b: lifted.b)
            #expect(lum >= ArtworkTintSample.darkAccentMinLuminance - 0.005)
            // Must remain tinted (not collapsed to pure gray)
            let hsl = ArtworkTintSample.rgbToHSL(lifted.r, lifted.g, lifted.b)
            #expect(hsl.s > 0.35)
        }
    }

    @Test("Monochrome artwork keeps lyrics pure white and mesh swatches neutral charcoal")
    func monochromeNeutrality() {
        let grayAccent = ArtworkTintSample.computeLyricAccent(fromVibrantRGB: (0.32, 0.32, 0.32))
        #expect(grayAccent.r == 1.0 && grayAccent.g == 1.0 && grayAccent.b == 1.0)

        let mesh = ArtworkTintSample.computeMeshSwatches(fromRankedRGB: [(0.45, 0.45, 0.45)])
        #expect(mesh.blobs.count == 4)
        for blob in mesh.blobs {
            let hsl = ArtworkTintSample.rgbToHSL(blob.0, blob.1, blob.2)
            #expect(hsl.s < ArtworkTintSample.chromaticSaturationThreshold)
        }
        let baseHSL = ArtworkTintSample.rgbToHSL(mesh.base.0, mesh.base.1, mesh.base.2)
        #expect(baseHSL.s < ArtworkTintSample.chromaticSaturationThreshold)
    }

    @Test("Chromatic artwork produces 4 distinct vivid mesh blobs over a dimmed base")
    func chromaticMeshExpansion() {
        // Single teal seed should expand into 4 varied swatches with dimmed matching base
        let mesh = ArtworkTintSample.computeMeshSwatches(fromRankedRGB: [(0.08, 0.56, 0.52)])
        #expect(mesh.blobs.count == 4)

        let baseHSL = ArtworkTintSample.rgbToHSL(mesh.base.0, mesh.base.1, mesh.base.2)
        #expect(baseHSL.l <= 0.15)
        #expect(baseHSL.s > 0.2)

        // Blobs should not all be identical
        let uniqueBlobs = Set(mesh.blobs.map { "\(Int($0.0 * 100))-\(Int($0.1 * 100))-\(Int($0.2 * 100))" })
        #expect(uniqueBlobs.count >= 3)
    }

    @Test("Cobalt blue artwork expands harmoniously without drifting into violet/purple")
    func blueArtworkStaysBlueNoPurpleDrift() {
        let mesh = ArtworkTintSample.computeMeshSwatches(fromRankedRGB: [(0.10, 0.32, 0.72)])
        #expect(mesh.blobs.count == 4)
        for blob in mesh.blobs {
            let hsl = ArtworkTintSample.rgbToHSL(blob.0, blob.1, blob.2)
            #expect(hsl.h >= 185.0 && hsl.h <= 240.0, "Expected blue hue without violet drift, got \(hsl.h)°")
        }
    }
}
