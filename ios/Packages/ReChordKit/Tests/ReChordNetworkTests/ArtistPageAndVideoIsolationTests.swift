// ReChordNetworkTests — Unit tests for Artist Page parity (Featured Album, Top Songs, ordered carousels,
// Subscribers & Monthly Listeners, Subscribe state), hardlocked video isolation across Artist/Home/Library,
// and Download artwork URL upgrading & orphan sidecar reclamation.

import Foundation
import Testing
@testable import ReChordCore
@testable import ReChordNetwork

@Suite("Artist Page Parity, Video Isolation & Download Artwork")
struct ArtistPageAndVideoIsolationTests {

    private func makeArtistResponseJSON() -> [String: Any] {
        [
            "header": [
                "musicImmersiveHeaderRenderer": [
                    "title": ["runs": [["text": "Daft Punk"]]],
                    "description": ["runs": [["text": "French electronic music duo formed in Paris in 1993."]]],
                    "monthlyListenerCount": ["runs": [["text": "24.8M monthly audience"]]],
                    "subscriptionButton": [
                        "subscribeButtonRenderer": [
                            "channelId": "UC_kRDKYrUlrbtrSiyu5Tflg",
                            "subscribed": true,
                            "subscriberCountText": ["runs": [["text": "4.2M subscribers"]]],
                        ],
                    ],
                ],
            ],
            "contents": [
                "singleColumnBrowseResultsRenderer": [
                    "tabs": [[
                        "tabRenderer": [
                            "content": [
                                "sectionListRenderer": [
                                    "contents": [
                                        // Top Songs shelf containing 1 audio track + 1 music video (video MUST be filtered out!)
                                        [
                                            "musicShelfRenderer": [
                                                "title": ["runs": [["text": "Songs"]]],
                                                "bottomEndpoint": [
                                                    "browseEndpoint": ["browseId": "VLPL_TOP_SONGS"],
                                                ],
                                                "contents": [
                                                    [
                                                        "musicResponsiveListItemRenderer": [
                                                            "flexColumns": [
                                                                [
                                                                    "musicResponsiveListItemFlexColumnRenderer": [
                                                                        "text": [
                                                                            "runs": [[
                                                                                "text": "Get Lucky",
                                                                                "navigationEndpoint": [
                                                                                    "watchEndpoint": [
                                                                                        "videoId": "audio000001",
                                                                                        "watchEndpointMusicSupportedConfigs": [
                                                                                            "watchEndpointMusicConfig": [
                                                                                                "musicVideoType": "MUSIC_VIDEO_TYPE_ATV",
                                                                                            ],
                                                                                        ],
                                                                                    ],
                                                                                ],
                                                                            ]],
                                                                        ],
                                                                    ],
                                                                ],
                                                                [
                                                                    "musicResponsiveListItemFlexColumnRenderer": [
                                                                        "text": ["runs": [["text": "Daft Punk"]]],
                                                                    ],
                                                                ],
                                                            ],
                                                        ],
                                                    ],
                                                    [
                                                        "musicResponsiveListItemRenderer": [
                                                            "flexColumns": [
                                                                [
                                                                    "musicResponsiveListItemFlexColumnRenderer": [
                                                                        "text": [
                                                                            "runs": [[
                                                                                "text": "Around the World (Official Video)",
                                                                                "navigationEndpoint": [
                                                                                    "watchEndpoint": [
                                                                                        "videoId": "video000001",
                                                                                        "watchEndpointMusicSupportedConfigs": [
                                                                                            "watchEndpointMusicConfig": [
                                                                                                "musicVideoType": "MUSIC_VIDEO_TYPE_OMV",
                                                                                            ],
                                                                                        ],
                                                                                    ],
                                                                                ],
                                                                            ]],
                                                                        ],
                                                                    ],
                                                                ],
                                                                [
                                                                    "musicResponsiveListItemFlexColumnRenderer": [
                                                                        "text": ["runs": [["text": "Daft Punk"]]],
                                                                    ],
                                                                ],
                                                            ],
                                                        ],
                                                    ],
                                                ],
                                            ],
                                        ],
                                        // Albums carousel (older + newer MPRE release to verify topRelease selection)
                                        [
                                            "musicCarouselShelfRenderer": [
                                                "header": [
                                                    "musicCarouselShelfBasicHeaderRenderer": [
                                                        "title": ["runs": [["text": "Albums"]]],
                                                        "moreContentButton": [
                                                            "buttonRenderer": [
                                                                "navigationEndpoint": [
                                                                    "browseEndpoint": ["browseId": "MPAD_ALBUMS"],
                                                                ],
                                                            ],
                                                        ],
                                                    ],
                                                ],
                                                "contents": [
                                                    [
                                                        "musicTwoRowItemRenderer": [
                                                            "title": ["runs": [["text": "Discovery"]]],
                                                            "subtitle": ["runs": [["text": "Album • 2001"]]],
                                                            "navigationEndpoint": [
                                                                "browseEndpoint": ["browseId": "MPREb_DISCOVERY"],
                                                            ],
                                                        ],
                                                    ],
                                                    [
                                                        "musicTwoRowItemRenderer": [
                                                            "title": ["runs": [["text": "Random Access Memories"]]],
                                                            "subtitle": ["runs": [["text": "Album • 2013"]]],
                                                            "navigationEndpoint": [
                                                                "browseEndpoint": ["browseId": "MPREb_RAM2013"],
                                                            ],
                                                        ],
                                                    ],
                                                ],
                                            ],
                                        ],
                                        // Dedicated Videos carousel (must stay isolated & intact)
                                        [
                                            "musicCarouselShelfRenderer": [
                                                "header": [
                                                    "musicCarouselShelfBasicHeaderRenderer": [
                                                        "title": ["runs": [["text": "Videos"]]],
                                                    ],
                                                ],
                                                "contents": [
                                                    [
                                                        "musicTwoRowItemRenderer": [
                                                            "title": ["runs": [["text": "Instant Crush (Video)"]]],
                                                            "subtitle": ["runs": [["text": "Daft Punk • 600M views"]]],
                                                            "navigationEndpoint": [
                                                                "watchEndpoint": [
                                                                    "videoId": "vidCrush001",
                                                                    "watchEndpointMusicSupportedConfigs": [
                                                                        "watchEndpointMusicConfig": [
                                                                            "musicVideoType": "MUSIC_VIDEO_TYPE_OMV",
                                                                        ],
                                                                    ],
                                                                ],
                                                            ],
                                                        ],
                                                    ],
                                                ],
                                            ],
                                        ],
                                        // Fans might also like (circular artist cards with monthly listeners subtitle)
                                        [
                                            "musicCarouselShelfRenderer": [
                                                "header": [
                                                    "musicCarouselShelfBasicHeaderRenderer": [
                                                        "title": ["runs": [["text": "Fans might also like"]]],
                                                    ],
                                                ],
                                                "contents": [
                                                    [
                                                        "musicTwoRowItemRenderer": [
                                                            "title": ["runs": [["text": "Justice"]]],
                                                            "subtitle": ["runs": [["text": "3.1M monthly audience"]]],
                                                            "navigationEndpoint": [
                                                                "browseEndpoint": ["browseId": "UC_JUSTICE001"],
                                                            ],
                                                        ],
                                                    ],
                                                ],
                                            ],
                                        ],
                                    ],
                                ],
                            ],
                        ],
                    ]],
                ],
            ],
        ]
    }

    @Test("InnerTubeParser.parseArtistPage extracts non-video Top Songs, ordered carousels, topRelease, and About stats")
    func parseArtistPageParity() {
        let page = InnerTubeParser.parseArtistPage(makeArtistResponseJSON(), browseId: "UC_kRDKYrUlrbtrSiyu5Tflg")

        #expect(page.title == "Daft Punk")
        #expect(page.description == "French electronic music duo formed in Paris in 1993.")
        #expect(page.subscriberCountText == "4.2M subscribers")
        #expect(page.monthlyListenerCount == "24.8M monthly audience")
        #expect(page.subscriptionChannelId == "UC_kRDKYrUlrbtrSiyu5Tflg")
        #expect(page.isSubscribed == true)
        #expect(page.moreSongsBrowseId == "VLPL_TOP_SONGS")

        // Top Songs hardlocks video isolation: OMV video excluded, ATV audio song kept
        #expect(page.topSongs.count == 1)
        #expect(page.topSongs.first?.videoId == "audio000001")
        #expect(page.topSongs.allSatisfy { !$0.isVideo })

        // Ordered carousels preserved: Albums -> Videos -> Fans might also like
        #expect(page.shelves.map(\.title) == ["Albums", "Videos", "Fans might also like"])
        #expect(page.shelves[1].isVideoShelf == true)
        #expect(page.shelves[2].isArtistCardShelf == true)

        // Featured album (`topRelease`) picks newest MPRE release (2013 > 2001)
        #expect(page.topRelease?.browseId == "MPREb_RAM2013")
        #expect(page.topRelease?.releaseYear == 2013)

        // Related artist card retains monthly listeners subtitle
        if case .collection(let related)? = page.shelves[2].items.first {
            #expect(related.title == "Justice")
            #expect(related.subtitle == "3.1M monthly audience")
        } else {
            Issue.record("Expected related artist collection item")
        }
    }

    @Test("BrowseShelf.isolatingVideos strips videos and video-compilation cards from audio shelves while keeping Videos shelf")
    func videoIsolationHardlock() {
        let audioSong = Song(videoId: "a1", title: "Audio", artist: "A", thumbnailURL: nil, isVideo: false)
        let videoSong = Song(videoId: "v1", title: "Official Video", artist: "A", thumbnailURL: nil, isVideo: true)
        let videoCard = BrowseCollection(browseId: "FEmusic_video_mix", title: "Top Music Videos", subtitle: "Videos", thumbnailURL: nil, kind: .other)
        let albumCard = BrowseCollection(browseId: "MPREb_123", title: "Videos Tape", subtitle: "Album • 2022", thumbnailURL: nil, kind: .album)

        let audioShelf = BrowseShelf(
            title: "Quick picks",
            items: [.song(audioSong), .song(videoSong), .collection(videoCard), .collection(albumCard)]
        )
        let isolatedAudio = audioShelf.isolatingVideos()
        #expect(isolatedAudio?.items.count == 2)
        #expect(isolatedAudio?.items.contains(where: \.isVideoItem) == false)

        let videoShelf = BrowseShelf(title: "Live performances", items: [.song(videoSong)])
        #expect(videoShelf.isVideoShelf == true)
        #expect(videoShelf.isolatingVideos()?.items.count == 1)
    }

    @Test("DownloadStore upgrades Google/YouTube artwork URLs to w1200-h1200-l90-rj and reclaims orphan sidecars")
    func downloadArtworkUpgradeAndCleanup() throws {
        let small = URL(string: "https://lh3.googleusercontent.com/abc123=w120-h120-l90-rj")!
        let upgraded = DownloadStore.upgradedArtworkURL(from: small)
        #expect(upgraded?.absoluteString == "https://lh3.googleusercontent.com/abc123=w1200-h1200-l90-rj")

        let external = URL(string: "https://cdn.example.com/cover.jpg")!
        #expect(DownloadStore.upgradedArtworkURL(from: external) == external)

        // Verify orphan sidecar cleanup keeps referenced files and deletes unreferenced ones
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("rechord_art_\(UUID().uuidString)", isDirectory: true)
        let artDir = tempDir.appendingPathComponent("Artwork", isDirectory: true)
        try FileManager.default.createDirectory(at: artDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let kept = artDir.appendingPathComponent("keep.jpg")
        let orphan = artDir.appendingPathComponent("orphan.jpg")
        try Data([1, 2, 3]).write(to: kept)
        try Data([4, 5, 6]).write(to: orphan)

        DownloadStore.reclaimOrphanedArtworkSidecars(keeping: ["Artwork/keep.jpg"], baseDirectory: tempDir)
        #expect(FileManager.default.fileExists(atPath: kept.path))
        #expect(!FileManager.default.fileExists(atPath: orphan.path))
    }
}
