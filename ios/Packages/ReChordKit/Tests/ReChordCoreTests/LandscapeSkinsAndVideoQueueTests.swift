// ReChordCoreTests — Unit tests for Music Video queue parity (`QueueBuilder.takesVideos`)
// and enlarged safe-area landscape Vinyl & Tape Deck geometry invariants (zero Dynamic Island overlap).

import Foundation
import Testing
@testable import ReChordCore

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

    @Test("Landscape Vinyl geometry stays strictly inside leading safe area with enlarged disc")
    func vinylLandscapeSafeClearance() {
        // Typical iPhone 17 safe stage width (~46% of ~740pt safe width = ~340pt) x full height (~393pt)
        let stage = SkinSize(width: 345, height: 393)

        let cropped = VinylTonearmGeometry(stageSize: stage, landscape: true, fullDisc: false)
        #expect(cropped.platterCenter.x - cropped.platterRadius >= 4.0)
        #expect(cropped.platterRadius >= stage.width * 0.45)
        #expect(cropped.innerGrooveAngleRad != cropped.outerGrooveAngleRad)

        let whole = VinylTonearmGeometry(stageSize: stage, landscape: true, fullDisc: true)
        #expect(whole.platterCenter.x - whole.platterRadius >= 4.0)
        #expect(whole.platterRadius >= stage.width * 0.40)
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
