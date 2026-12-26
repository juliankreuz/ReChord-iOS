// ReChordNetworkTests — Tests for categorized InnerTube search parsing (non-English Top Result,
// Songs / Artists / Albums / Playlists / More, artistId/albumId extraction, and continuation merging).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import ReChordCore
import Testing
@testable import ReChordNetwork

@Suite("Search Categorization & Continuation Parity")
struct SearchCategorizationParityTests {
    private func songRow(
        videoId: String,
        title: String,
        artistName: String,
        artistId: String,
        albumName: String,
        albumId: String
    ) -> [String: Any] {
        [
            "musicResponsiveListItemRenderer": [
                "playlistItemData": ["videoId": videoId],
                "flexColumns": [
                    [
                        "musicResponsiveListItemFlexColumnRenderer": [
                            "text": ["runs": [["text": title]]]
                        ]
                    ],
                    [
                        "musicResponsiveListItemFlexColumnRenderer": [
                            "text": [
                                "runs": [
                                    [
                                        "text": artistName,
                                        "navigationEndpoint": [
                                            "browseEndpoint": [
                                                "browseId": artistId,
                                                "browseEndpointContextSupportedConfigs": [
                                                    "browseEndpointContextMusicConfig": [
                                                        "pageType": "MUSIC_PAGE_TYPE_ARTIST"
                                                    ]
                                                ]
                                            ]
                                        ]
                                    ],
                                    ["text": " • "],
                                    [
                                        "text": albumName,
                                        "navigationEndpoint": [
                                            "browseEndpoint": [
                                                "browseId": albumId,
                                                "browseEndpointContextSupportedConfigs": [
                                                    "browseEndpointContextMusicConfig": [
                                                        "pageType": "MUSIC_PAGE_TYPE_ALBUM"
                                                    ]
                                                ]
                                            ]
                                        ]
                                    ],
                                    ["text": " • "],
                                    ["text": "4:08"]
                                ]
                            ]
                        ]
                    ]
                ]
            ] as [String: Any]
        ]
    }

    private func browseRow(browseId: String, pageType: String, title: String, subtitle: String) -> [String: Any] {
        [
            "musicResponsiveListItemRenderer": [
                "navigationEndpoint": [
                    "browseEndpoint": [
                        "browseId": browseId,
                        "browseEndpointContextSupportedConfigs": [
                            "browseEndpointContextMusicConfig": ["pageType": pageType]
                        ]
                    ]
                ],
                "flexColumns": [
                    ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": title]]]]],
                    ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": subtitle]]]]]
                ]
            ] as [String: Any]
        ]
    }

    @Test("Non-English Top Result card is detected structurally and categorized sections populate More & metadata")
    func parsesNonEnglishTopResultAndCategorizedSections() {
        let topCard: [String: Any] = [
            "musicCardShelfRenderer": [
                "header": [
                    "musicCardShelfHeaderBasicRenderer": [
                        "title": ["runs": [["text": "Melhor resultado"]]]
                    ]
                ],
                "title": ["runs": [["text": "Daft Punk"]]],
                "subtitle": ["runs": [["text": "Artista"]]],
                "onTap": [
                    "browseEndpoint": [
                        "browseId": "UC_DAFT",
                        "browseEndpointContextSupportedConfigs": [
                            "browseEndpointContextMusicConfig": ["pageType": "MUSIC_PAGE_TYPE_ARTIST"]
                        ]
                    ]
                ]
            ] as [String: Any]
        ]

        let songsShelf: [String: Any] = [
            "musicShelfRenderer": [
                "title": ["runs": [["text": "Songs"]]],
                "contents": [
                    songRow(
                        videoId: "vid_ram_1",
                        title: "Instant Crush",
                        artistName: "Daft Punk",
                        artistId: "UC_DAFT",
                        albumName: "Random Access Memories",
                        albumId: "MPREb_RAM"
                    )
                ],
                "continuations": [
                    ["nextContinuationData": ["continuation": "CONT_TOKEN_PAGE_2"]]
                ]
            ] as [String: Any]
        ]

        let mixedShelf: [String: Any] = [
            "musicShelfRenderer": [
                "title": ["runs": [["text": "More"]]],
                "contents": [
                    browseRow(browseId: "UC_DAFT", pageType: "MUSIC_PAGE_TYPE_ARTIST", title: "Daft Punk", subtitle: "Artist"),
                    browseRow(browseId: "UC_JUSTICE", pageType: "MUSIC_PAGE_TYPE_ARTIST", title: "Justice", subtitle: "Artist"),
                    browseRow(browseId: "MPREb_RAM", pageType: "MUSIC_PAGE_TYPE_ALBUM", title: "Random Access Memories", subtitle: "Album"),
                    browseRow(browseId: "VLPL_ELECTRO", pageType: "MUSIC_PAGE_TYPE_PLAYLIST", title: "French Touch Essentials", subtitle: "Playlist"),
                    browseRow(browseId: "MPSPP_POD1", pageType: "MUSIC_PAGE_TYPE_PODCAST_SHOW_DETAIL_PAGE", title: "Synth Stories", subtitle: "Podcast")
                ]
            ] as [String: Any]
        ]

        let root: [String: Any] = [
            "contents": [topCard, songsShelf, mixedShelf]
        ]

        let results = InnerTubeParser.parseSearchResults(root)

        // Top Result detected structurally even with Portuguese header "Melhor resultado"
        guard case .collection(let topCol)? = results.topResult else {
            Issue.record("Expected topResult collection from musicCardShelfRenderer")
            return
        }
        #expect(topCol.browseId == "UC_DAFT")
        #expect(topCol.kind == .artist)

        // Top Result deduplicated from artists list; Justice remains
        #expect(results.artists.map(\.browseId) == ["UC_JUSTICE"])
        #expect(results.albums.map(\.browseId) == ["MPREb_RAM"])
        #expect(results.playlists.map(\.browseId) == ["VLPL_ELECTRO"])
        #expect(results.more.map(\.browseId) == ["MPSPP_POD1"])
        #expect(results.more.first?.kind == .other)
        #expect(results.continuationToken == "CONT_TOKEN_PAGE_2")

        // Song carries extracted artistId, artists, and albumId for Open Artist / Open Album navigation
        let song = results.songs.first
        #expect(song?.videoId == "vid_ram_1")
        #expect(song?.artistId == "UC_DAFT")
        #expect(song?.albumId == "MPREb_RAM")
        #expect(song?.artists.first?.id == "UC_DAFT")
    }

    @Test("OnlineSearchResults.appending merges new items without duplicates and updates continuation token")
    func appendingMergesPaginationCleanly() {
        let s1 = Song(videoId: "v1", title: "One", artist: "Artist")
        let s2 = Song(videoId: "v2", title: "Two", artist: "Artist")
        let m1 = BrowseCollection(browseId: "POD1", title: "Show 1", subtitle: "Podcast", thumbnailURL: nil, kind: .other)
        let m2 = BrowseCollection(browseId: "POD2", title: "Show 2", subtitle: "Podcast", thumbnailURL: nil, kind: .other)

        let page1 = OnlineSearchResults(
            topResult: .song(s1),
            songs: [s1],
            more: [m1],
            continuationToken: "TOK_2"
        )
        let page2 = OnlineSearchResults(
            songs: [s1, s2],
            more: [m1, m2],
            continuationToken: "TOK_3"
        )

        let merged = page1.appending(page2)
        #expect(merged.songs.map(\.videoId) == ["v1", "v2"])
        #expect(merged.more.map(\.browseId) == ["POD1", "POD2"])
        #expect(merged.continuationToken == "TOK_3")
        #expect(merged.topResult != nil)
    }

    @Test("OnlineMusicStore.interleaveSearchLists merges Qobuz and add-on results round-robin without duplicates")
    func interleaveSearchListsRoundRobinDeduplicates() {
        let q1 = Song(videoId: "qobuz:1", title: "Q1", artist: "A", sourceKind: .qobuz)
        let q2 = Song(videoId: "qobuz:2", title: "Q2", artist: "A", sourceKind: .qobuz)
        let a1 = Song(videoId: "addon:1", title: "A1", artist: "B", sourceKind: .addon)
        let aDup = Song(videoId: "qobuz:1", title: "Q1 Dup", artist: "A", sourceKind: .addon)
        let a2 = Song(videoId: "addon:2", title: "A2", artist: "B", sourceKind: .addon)

        let interleaved = OnlineMusicStore.interleaveSearchLists([[q1, q2], [a1, aDup, a2]])
        #expect(interleaved.map(\.videoId) == ["qobuz:1", "addon:1", "qobuz:2", "addon:2"])
    }

    @Test("QobuzTrack.bestArtworkURL upgrades HTTP cover links to HTTPS for iOS ATS")
    func qobuzTrackBestArtworkUpgradesHTTP() throws {
        let json = """
        {
          "id": 9001,
          "title": "Lossless Track",
          "album": {
            "title": "Master Album",
            "image": {
              "large": "http://static.qobuz.com/images/covers/aa/bb/cover_600.jpg"
            }
          }
        }
        """
        let track = try JSONDecoder().decode(QobuzTrack.self, from: Data(json.utf8))
        #expect(track.bestArtworkURL?.absoluteString == "https://static.qobuz.com/images/covers/aa/bb/cover_600.jpg")
    }
}
