// ReChordCoreTests — Regression tests for portrait Speaker placement/size
// and portrait Poster stage sizing + sloped rim geometry (Android parity).

import Foundation
import Testing
@testable import ReChordCore
import ReChordSkinMath

@Suite("Batch 2 — Speaker & Poster Portrait Geometry")
struct Batch2FixesCoreTests {

    @Test("SpeakerDriverGeometry portrait close-up stays off-left and large compared to full view")
    func speakerPortraitCloseUpVsFull() {
        let stage = SkinSize(width: 402, height: 874)
        let closeUp = SpeakerDriverGeometry(
            stageSize: stage,
            mountTopInset: 59,
            maxDiscBottom: 600,
            landscape: false,
            whole: false,
            centered: false,
            full: false
        )
        let fullView = SpeakerDriverGeometry(
            stageSize: stage,
            mountTopInset: 59,
            maxDiscBottom: 600,
            landscape: false,
            whole: false,
            centered: false,
            full: true
        )

        // Close-up portrait Speaker is anchored off-left and large (matching Android SpeakerDriver.kt).
        #expect(closeUp.center.x < stage.width * 0.25)
        #expect(closeUp.radius >= stage.width * 0.65)
        #expect(closeUp.radius > fullView.radius * 1.4)

        // Full view centers the driver horizontally and shrinks it to fit whole.
        #expect(abs(fullView.center.x - stage.width * 0.5) < 0.01)
        #expect(fullView.radius <= stage.width * 0.45)
    }

    @Test("PosterRimGeometry.portraitStageMetrics extends full-width artwork near orientation rail without clipping lyrics")
    func posterPortraitStageMetricsStandardAndCompact() {
        // iPhone 18 Pro portrait metrics (402 x 874, 34pt bottom safe inset, 128pt footer)
        let pro = PosterRimGeometry.portraitStageMetrics(
            fullHeight: 874,
            stageWidth: 402,
            bottomSafeInset: 34,
            estimatedFooterHeight: 128,
            compact: false
        )
        // artworkLimit = 874 - 34 - 128 - 76 = 636; lyricsRoom = 178.08; coverHeight = 457.92
        #expect(pro.artworkLimit > 600)
        #expect(pro.coverHeight > 430)
        #expect(pro.coverHeight <= 402 * 1.22 + 0.01)
        #expect(pro.stageHeight == pro.coverHeight + pro.seekFooter)
        #expect(pro.stageHeight / 874.0 > 0.52)
        // Leaves dedicated lyrics room below cover before credits deck
        #expect(pro.artworkLimit - pro.coverHeight >= 112.0)
        // Reference curve height is strictly positive and bounded by cover height
        #expect(pro.curveHeight > 250 && pro.curveHeight < pro.coverHeight)

        // Compact phone (iPhone SE: 375 x 667, 0pt bottom inset, 124pt footer)
        let compact = PosterRimGeometry.portraitStageMetrics(
            fullHeight: 667,
            stageWidth: 375,
            bottomSafeInset: 0,
            estimatedFooterHeight: 124,
            compact: true
        )
        #expect(compact.coverHeight >= 280)
        #expect(compact.artworkLimit - compact.coverHeight >= 112.0)
        #expect(compact.curveHeight > 150 && compact.curveHeight < compact.coverHeight)
    }

    @Test("PosterRimGeometry applies referenceCurveHeight for Android portrait sloped rim")
    func posterRimReferenceCurveHeight() {
        let pro = PosterRimGeometry.portraitStageMetrics(
            fullHeight: 874,
            stageWidth: 402,
            bottomSafeInset: 34,
            estimatedFooterHeight: 128,
            compact: false
        )
        let rim = PosterRimGeometry(
            size: SkinSize(width: 402, height: pro.stageHeight),
            sideways: false,
            referenceCurveHeight: pro.curveHeight
        )
        // Portrait rim starts lowest at left (p0) and slopes upward toward right (p3) by 0.33 * curveHeight.
        #expect(rim.p0.x == 0)
        #expect(rim.p3.x == 402)
        let expectedDrop = pro.curveHeight * 0.33
        #expect(abs((rim.p0.y - rim.p3.y) - expectedDrop) < 0.01)
    }

    @Test("NowPlayingLayoutPreviewMetrics gives Vinyl, Poster, and Speaker actual portrait scale with rotate-pill clearance")
    func layoutPickerPortraitPreviewGeometryParity() {
        let stage = NowPlayingLayoutPreviewMetrics.portraitStageSize()
        #expect(stage.width == 408)
        #expect(stage.height == 776)

        // 1. Portrait Vinyl preview uses full 408×776 stage + maxDiscBottom instead of cramped 440pt VStack.
        let maxBottomWithVol = NowPlayingLayoutPreviewMetrics.portraitDeckMaxBottom(hideVolumeBar: false)
        let maxBottomNoVol = NowPlayingLayoutPreviewMetrics.portraitDeckMaxBottom(hideVolumeBar: true)
        let vinylWithVol = VinylTonearmGeometry(
            stageSize: stage,
            landscape: false,
            fullDisc: false,
            mountTopInset: 0,
            maxDiscBottom: maxBottomWithVol
        )
        let vinylNoVol = VinylTonearmGeometry(
            stageSize: stage,
            landscape: false,
            fullDisc: false,
            mountTopInset: 0,
            maxDiscBottom: maxBottomNoVol
        )
        // Actual portrait Vinyl radius is ~274pt (with volume) / ~287pt (without), vs old broken 196pt.
        #expect(vinylWithVol.platterRadius >= 270)
        #expect(vinylNoVol.platterRadius >= 285)
        #expect(vinylWithVol.platterCenter.x < stage.width * 0.25)
        #expect(vinylWithVol.platterCenter.y + vinylWithVol.platterRadius <= maxBottomWithVol + 0.01)

        // 2. Portrait Poster preview uses PosterRimGeometry.portraitStageMetrics (~438–457pt vs old 365pt)
        // and right-hand sloped rim clears the 6-pill rail (including the top rotate button).
        for hideVol in [false, true] {
            let metrics = NowPlayingLayoutPreviewMetrics.portraitPosterMetrics(hideVolumeBar: hideVol)
            let footer = NowPlayingLayoutPreviewMetrics.portraitFooterHeight(hideVolumeBar: hideVol)
            #expect(metrics.stageHeight >= (hideVol ? 450 : 435))
            #expect(metrics.curveHeight > 250 && metrics.curveHeight < metrics.coverHeight)

            let rim = PosterRimGeometry(
                size: SkinSize(width: stage.width, height: metrics.stageHeight),
                sideways: false,
                referenceCurveHeight: metrics.curveHeight
            )
            let sixPillRailTopY = stage.height - footer - 4.0 - 288.0
            #expect(rim.p3.y + PosterRimGeometry.seekRimGap < sixPillRailTopY)
        }

        // 3. Portrait Speaker preview preserves full close-up and whole-speaker sizing on 408×776 stage.
        let speakerCloseUp = SpeakerDriverGeometry(
            stageSize: stage,
            mountTopInset: 18,
            maxDiscBottom: maxBottomWithVol,
            landscape: false,
            whole: false,
            centered: false,
            full: false
        )
        let speakerWhole = SpeakerDriverGeometry(
            stageSize: stage,
            mountTopInset: 18,
            maxDiscBottom: maxBottomWithVol,
            landscape: false,
            whole: true,
            centered: false,
            full: true
        )
        #expect(speakerCloseUp.radius >= 270)
        #expect(speakerCloseUp.center.x < stage.width * 0.25)
        #expect(abs(speakerWhole.center.x - stage.width * 0.5) < 0.01)
        #expect(speakerWhole.radius >= 175)
    }

    @Test("CanvasArtwork.nextFallbackURL never self-loops when portraitURL equals url and reaches fallbackURL")
    func canvasArtworkNextFallbackNoSelfLoop() throws {
        let tall = try #require(URL(string: "https://mvod.itunes.apple.com/tall.m3u8"))
        let alt = try #require(URL(string: "https://mvod.itunes.apple.com/alt.m3u8"))

        // Tall-only Canvas (portraitURL == url, no fallbackURL) returns nil instead of self-looping.
        let tallOnly = CanvasArtwork(url: tall, fallbackURL: nil, portraitURL: tall)
        #expect(tallOnly.nextFallbackURL(after: tall) == nil)

        // Tall-primary Canvas with distinct fallbackURL advances directly to fallbackURL.
        let tallWithFallback = CanvasArtwork(url: tall, fallbackURL: alt, portraitURL: tall)
        #expect(tallWithFallback.nextFallbackURL(after: tall) == alt)
        #expect(tallWithFallback.nextFallbackURL(after: alt) == nil)

        // Standard Apple Music square + tall Canvas (fallbackURL == portraitURL) must be acyclic (no 2-cycle).
        let square = try #require(URL(string: "https://mvod.itunes.apple.com/square.m3u8"))
        let squareAndTall = CanvasArtwork(url: square, fallbackURL: tall, portraitURL: tall)
        #expect(squareAndTall.nextFallbackURL(after: tall) == square)
        #expect(squareAndTall.nextFallbackURL(after: square) == nil)
    }
}
