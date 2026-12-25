// ReChordCoreTests — Unit tests for Music Video queue parity (`QueueBuilder.takesVideos`)
// and enlarged safe-area landscape Vinyl & Tape Deck geometry invariants (zero Dynamic Island overlap).

import Foundation
import Testing
@testable import ReChordCore
import ReChordSkinMath

@Suite("Landscape Skin Clearance & Music Video Queue Parity")
struct LandscapeSkinsAndVideoQueueTests {

    private func makeSong(id: String, isVideo: Bool) -> Song {
        Song(
            videoId: id,
            title: "Track \(id)",
            artist: "Artist",
            isVideo: isVideo
        )
    }

    @Test("QueueBuilder.takesVideos only continues with videos for explicit non-party video seeds")
    func takesVideosParity() {
        let audioSeed = makeSong(id: "audio1", isVideo: false)
        let videoSeed = makeSong(id: "video1", isVideo: true)

        #expect(QueueBuilder.takesVideos(seed: audioSeed, preferAudioOnly: false, inParty: false) == false)
        #expect(QueueBuilder.takesVideos(seed: videoSeed, preferAudioOnly: false, inParty: false) == true)
        #expect(QueueBuilder.takesVideos(seed: videoSeed, preferAudioOnly: true, inParty: false) == false)
        #expect(QueueBuilder.takesVideos(seed: videoSeed, preferAudioOnly: false, inParty: true) == false)
    }

    @Test("Landscape Vinyl geometry matches Android enlarged proportions for cropped and full-disc modes")
    func vinylLandscapeSafeClearance() {
        // Typical iPhone 17 safe stage width (~46% of ~740pt safe width = ~345pt) x full height (~393pt)
        let stage = SkinSize(width: 345, height: 393)

        // Cropped landscape mode enlarges the disc off the leading edge (Android VinylRecord.kt parity)
        let cropped = VinylTonearmGeometry(stageSize: stage, landscape: true, fullDisc: false)
        let expectedCroppedR = min(stage.height * 0.56, stage.width * 0.62)
        #expect(abs(cropped.platterRadius - expectedCroppedR) < 0.5)
        #expect(cropped.platterCenter.x - cropped.platterRadius < 0, "Cropped landscape disc should bleed off leading edge like Android")
        #expect(cropped.platterCenter.x + cropped.platterRadius <= stage.width + 18.0)
        #expect(cropped.innerGrooveAngleRad != cropped.outerGrooveAngleRad)

        // Full-disc landscape mode keeps the entire disc inside the leading edge while staying enlarged
        let whole = VinylTonearmGeometry(stageSize: stage, landscape: true, fullDisc: true)
        let expectedWholeR = min(stage.height * 0.48, stage.width * 0.44)
        #expect(abs(whole.platterRadius - expectedWholeR) < 0.5)
        #expect(whole.platterCenter.x - whole.platterRadius >= 4.0)
        #expect(whole.innerGrooveAngleRad != whole.outerGrooveAngleRad)

        // Portrait cropped Vinyl (used regardless of "Full disc in landscape" setting) stays dramatically larger
        let portraitStage = SkinSize(width: 393, height: 852)
        let portraitCropped = VinylTonearmGeometry(stageSize: portraitStage, landscape: false, fullDisc: false)
        let portraitShrunk = VinylTonearmGeometry(stageSize: portraitStage, landscape: false, fullDisc: true)
        #expect(portraitCropped.platterRadius > portraitStage.width * 0.68)
        #expect(portraitCropped.platterRadius > portraitShrunk.platterRadius * 1.65)
    }

    @Test("Landscape Tape Deck geometry keeps both reels and bottom transport inside safe bounds")
    func tapeDeckLandscapeSafeClearance() {
        let stage = SkinSize(width: 360, height: 393)

        for mode in [TapeReelLayoutMode.cropped, .staggered, .level] {
            let geom = TapeReelsGeometry(stageSize: stage, layout: mode)
            #expect(geom.supply.x - geom.radius >= 3.9, "Supply reel must not cross leading safe edge in \(mode)")
            if mode != .cropped {
                #expect(geom.takeUp.x + geom.radius <= stage.width - 3.9, "Take-up reel must fit inside width in \(mode)")
            }
            if let pinch = geom.pinch {
                #expect(pinch.y + geom.pinchRadius <= stage.height - 10.0, "Bottom transport must not clip in \(mode)")
            }
        }
    }
}
