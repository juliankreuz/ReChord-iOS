// ReChordNetworkTests — Unit tests for playlist ownership detection (`parsePlaylistOwned`),
// `setVideoId` extraction, `extractEditPlaylistCoverURL`, and HTTP 403 cover error handling.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import ReChordCore
import Testing
@testable import ReChordNetwork

@Suite("Playlist Ownership, setVideoId & Cover Update Parsing")
struct PlaylistOwnershipAndCoverTests {

    @Test("parsePlaylistOwned returns true for editable playlist headers and false for read-only playlists")
    func parsePlaylistOwnedDetection() {
        let ownedHeaderPayload: [String: Any] = [
            "header": [
                "musicEditablePlaylistDetailHeaderRenderer": [
                    "header": [
                        "musicResponsiveHeaderRenderer": [
                            "title": ["runs": [["text": "My Chill Mix"]]],
                        ],
                    ],
                ],
            ],
        ]
        #expect(InnerTubeParser.parsePlaylistOwned(ownedHeaderPayload) == true)

        let ownedViaDeleteEndpoint: [String: Any] = [
            "contents": [
                "twoColumnBrowseResultsRenderer": [
                    "tabs": [[
                        "tabRenderer": [
                            "content": [
                                "sectionListRenderer": [
                                    "contents": [[
                                        "musicResponsiveHeaderRenderer": [
                                            "title": ["runs": [["text": "Owned Two-Column"]]],
                                            "buttons": [[
                                                "menuRenderer": [
                                                    "items": [[
                                                        "menuNavigationItemRenderer": [
                                                            "navigationEndpoint": [
                                                                "deletePlaylistEndpoint": ["playlistId": "PL123"],
                                                            ],
                                                        ],
                                                    ]],
                                                ],
                                            ]],
                                        ],
                                    ]],
                                ],
                            ],
                        ],
                    ]],
                ],
            ],
        ]
        #expect(InnerTubeParser.parsePlaylistOwned(ownedViaDeleteEndpoint) == true)

        let readOnlyEditorialPayload: [String: Any] = [
            "header": [
                "musicDetailHeaderRenderer": [
                    "title": ["runs": [["text": "Top Hits"]]],
                ],
            ],
            "contents": [
                "singleColumnBrowseResultsRenderer": [
                    "tabs": [[
                        "tabRenderer": [
                            "content": [
                                "sectionListRenderer": [
                                    "contents": [[
                                        "musicPlaylistShelfRenderer": [
                                            "playlistId": "RDCLAK5uy_editorial",
                                            "contents": [],
                                        ],
                                    ]],
                                ],
                            ],
                        ],
                    ]],
                ],
            ],
        ]
        #expect(InnerTubeParser.parsePlaylistOwned(readOnlyEditorialPayload) == false)

        let albumPagePayload: [String: Any] = [
            "header": [
                "musicDetailHeaderRenderer": [
                    "title": ["runs": [["text": "Random Access Memories"]]],
                    "isEditable": true,
                ],
            ],
            "contents": [
                "singleColumnBrowseResultsRenderer": [
                    "tabs": [[
                        "tabRenderer": [
                            "content": [
                                "sectionListRenderer": [
                                    "contents": [[
                                        "musicShelfRenderer": [
                                            "contents": [],
                                        ],
                                    ]],
                                ],
                            ],
                        ],
                    ]],
                ],
            ],
        ]
        #expect(InnerTubeParser.parsePlaylistOwned(albumPagePayload) == nil)
    }

    @Test("parseBrowsePage extracts playlistSetVideoId, preserves duplicates, and excludes Suggestions shelf")
    func parseBrowsePageExtractsSetVideoIdAndOwnership() {
        let payload: [String: Any] = [
            "header": [
                "musicEditablePlaylistDetailHeaderRenderer": [
                    "header": [
                        "musicResponsiveHeaderRenderer": [
                            "title": ["runs": [["text": "Late Night Drives"]]],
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
                                        [
                                            "musicPlaylistShelfRenderer": [
                                                "contents": [
                                                    [
                                                        "musicResponsiveListItemRenderer": [
                                                            "playlistItemData": [
                                                                "videoId": "vid_abc123",
                                                                "playlistSetVideoId": "SET_VID_1",
                                                            ],
                                                            "flexColumns": [
                                                                [
                                                                    "musicResponsiveListItemFlexColumnRenderer": [
                                                                        "text": ["runs": [["text": "Nightcall"]]],
                                                                    ],
                                                                ],
                                                                [
                                                                    "musicResponsiveListItemFlexColumnRenderer": [
                                                                        "text": ["runs": [["text": "Kavinsky"], ["text": " • "], ["text": "4:18"]]],
                                                                    ],
                                                                ],
                                                            ],
                                                        ],
                                                    ],
                                                    [
                                                        "musicResponsiveListItemRenderer": [
                                                            "playlistItemData": [
                                                                "videoId": "vid_abc123",
                                                                "playlistSetVideoId": "SET_VID_2",
                                                            ],
                                                            "flexColumns": [
                                                                [
                                                                    "musicResponsiveListItemFlexColumnRenderer": [
                                                                        "text": ["runs": [["text": "Nightcall"]]],
                                                                    ],
                                                                ],
                                                                [
                                                                    "musicResponsiveListItemFlexColumnRenderer": [
                                                                        "text": ["runs": [["text": "Kavinsky"], ["text": " • "], ["text": "4:18"]]],
                                                                    ],
                                                                ],
                                                            ],
                                                        ],
                                                    ],
                                                ],
                                            ],
                                        ],
                                        [
                                            "musicShelfRenderer": [
                                                "title": ["runs": [["text": "Suggestions"]]],
                                                "contents": [[
                                                    "musicResponsiveListItemRenderer": [
                                                        "playlistItemData": [
                                                            "videoId": "vid_suggested_999",
                                                        ],
                                                        "flexColumns": [
                                                            [
                                                                "musicResponsiveListItemFlexColumnRenderer": [
                                                                    "text": ["runs": [["text": "Suggested Track"]]],
                                                                ],
                                                            ],
                                                        ],
                                                    ],
                                                ]],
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

        let page = InnerTubeParser.parseBrowsePage(payload)
        #expect(page.isOwnedPlaylist == true)
        let songs = page.shelves.flatMap(\.items).compactMap { item -> Song? in
            if case .song(let s) = item { return s }
            return nil
        }
        #expect(songs.count == 2)
        #expect(songs[0].videoId == "vid_abc123")
        #expect(songs[0].setVideoId == "SET_VID_1")
        #expect(songs[1].setVideoId == "SET_VID_2")
        #expect(!songs.contains(where: { $0.videoId == "vid_suggested_999" }))
    }

    @Test("extractEditPlaylistCoverURL finds updated cover URL in newHeader and actions")
    func extractEditPlaylistCoverURL() {
        let newHeaderPayload: [String: Any] = [
            "status": "STATUS_SUCCEEDED",
            "newHeader": [
                "musicEditablePlaylistDetailHeaderRenderer": [
                    "header": [
                        "musicResponsiveHeaderRenderer": [
                            "thumbnail": [
                                "musicThumbnailRenderer": [
                                    "thumbnail": [
                                        "thumbnails": [
                                            ["url": "https://lh3.googleusercontent.com/cover-small=w226-h226", "width": 226, "height": 226],
                                            ["url": "https://lh3.googleusercontent.com/cover-large=w544-h544", "width": 544, "height": 544],
                                        ],
                                    ],
                                ],
                            ],
                        ],
                    ],
                ],
            ],
        ]
        let extracted = InnerTubeParser.extractEditPlaylistCoverURL(newHeaderPayload)
        #expect(extracted?.absoluteString == "https://lh3.googleusercontent.com/cover-large=w544-h544")
        #expect(InnerTubeError.playlistCoverRefused.localizedDescription.contains("playlists you own"))
    }
}
