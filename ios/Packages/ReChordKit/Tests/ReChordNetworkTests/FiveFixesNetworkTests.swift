// ReChordNetworkTests — Unit tests for CanvasRepository matching/scoring, InnerTubeParser artist credit
// & header fallback extraction (eliminating "Unknown Artist"), widescreen video detection, search video
// filtering, and StreamResolver videoDetails metadata extraction.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import ReChordCore
import Testing
@testable import ReChordNetwork

@Suite("Canvas Matching, Metadata Artist Credits & Search Video Filtering")
struct FiveFixesNetworkTests {

    // MARK: - CanvasRepository Matching & Scoring

    @Test("CanvasRepository Apple scoring accepts exact match and rejects wrong artist or compilation")
    func appleCanvasScoringStrictness() {
        let exact: [String: Any] = [
            "attributes": [
                "name": "Blinding Lights",
                "artistName": "The Weeknd",
                "albumName": "After Hours",
                "editorialVideo": ["motionDetailSquare": ["video": "https://mvod.itunes.apple.com/square.m3u8"]],
            ]
        ]
        let score = CanvasRepository.scoreAppleHit(
            exact,
            wantTitle: "Blinding Lights",
            wantArtist: "The Weeknd",
            wantAlbum: "After Hours"
        )
        #expect((score ?? -1) >= 12)

        let wrongArtist: [String: Any] = [
            "attributes": [
                "name": "Blinding Lights",
                "artistName": "Cover Band",
                "albumName": "After Hours",
            ]
        ]
        #expect(
            CanvasRepository.scoreAppleHit(
                wrongArtist,
                wantTitle: "Blinding Lights",
                wantArtist: "The Weeknd",
                wantAlbum: "After Hours"
            ) == nil
        )

        let compilation: [String: Any] = [
            "attributes": [
                "name": "Blinding Lights",
                "artistName": "Various Artists",
                "albumName": "Top Hits 2020",
            ]
        ]
        #expect(
            CanvasRepository.scoreAppleHit(
                compilation,
                wantTitle: "Blinding Lights",
                wantArtist: "The Weeknd",
                wantAlbum: nil
            ) == nil
        )
    }

    @Test("CanvasRepository extracts Apple square, raw fallback, and tall portrait motion URLs")
    func appleMotionURLExtraction() {
        let video: [String: Any] = [
            "motionDetailSquare": ["video": "https://mvod.itunes.apple.com/square.m3u8"],
            "motionDetailRaw": ["video": "https://mvod.itunes.apple.com/raw.m3u8"],
            "motionDetailTall": ["video": "https://mvod.itunes.apple.com/tall.m3u8"],
        ]
        let extracted = CanvasRepository.extractAppleMotionURLs(from: video)
        #expect(extracted?.primary.absoluteString == "https://mvod.itunes.apple.com/square.m3u8")
        #expect(extracted?.alternate?.absoluteString == "https://mvod.itunes.apple.com/raw.m3u8")
        #expect(extracted?.tall?.absoluteString == "https://mvod.itunes.apple.com/tall.m3u8")
    }

    @Test("CanvasRepository Tidal cover URL formatting and artist matching")
    func tidalCoverURLAndMatching() {
        let url = CanvasRepository.tidalCoverURL(from: "a1b2c3d4-e5f6-7890-abcd-ef1234567890")
        #expect(url?.absoluteString == "https://resources.tidal.com/videos/a1b2c3d4/e5f6/7890/abcd/ef1234567890/1280x1280.mp4")
        #expect(CanvasRepository.tidalCoverURL(from: "invalid-id") == nil)

        #expect(
            CanvasRepository.isTidalMatch(
                gotTitle: "Starboy (feat. Daft Punk)",
                gotArtists: ["The Weeknd", "Daft Punk"],
                wantTitle: "Starboy",
                wantArtist: "The Weeknd, Daft Punk"
            ) == true
        )
        #expect(
            CanvasRepository.isTidalMatch(
                gotTitle: "Starboy",
                gotArtists: ["Someone Else"],
                wantTitle: "Starboy",
                wantArtist: "The Weeknd"
            ) == false
        )
    }

    // MARK: - InnerTubeParser Artist Credits & Fallback Header

    @Test("InnerTubeParser extracts linked artist + unlinked collaborator in same bullet group")
    func parserExtractsLinkedAndUnlinkedCollaborators() {
        let payload: [String: Any] = [
            "contents": [
                "tabbedSearchResultsRenderer": [
                    "tabs": [[
                        "tabRenderer": [
                            "content": [
                                "sectionListRenderer": [
                                    "contents": [[
                                        "musicShelfRenderer": [
                                            "title": ["runs": [["text": "Songs"]]],
                                            "contents": [[
                                                "musicResponsiveListItemRenderer": [
                                                    "playlistItemData": ["videoId": "vid12345678"],
                                                    "flexColumns": [
                                                        [
                                                            "musicResponsiveListItemFlexColumnRenderer": [
                                                                "text": ["runs": [["text": "Collaboration Track"]]]
                                                            ]
                                                        ],
                                                        [
                                                            "musicResponsiveListItemFlexColumnRenderer": [
                                                                "text": [
                                                                    "runs": [
                                                                        ["text": "Song"],
                                                                        ["text": " • "],
                                                                        [
                                                                            "text": "Primary Artist",
                                                                            "navigationEndpoint": [
                                                                                "browseEndpoint": [
                                                                                    "browseId": "UCprimary123",
                                                                                    "browseEndpointContextSupportedConfigs": [
                                                                                        "browseEndpointContextMusicConfig": [
                                                                                            "pageType": "MUSIC_PAGE_TYPE_ARTIST"
                                                                                        ]
                                                                                    ],
                                                                                ]
                                                                            ],
                                                                        ],
                                                                        ["text": " & "],
                                                                        ["text": "Guest Singer"],
                                                                        ["text": " • "],
                                                                        ["text": "Album Name"],
                                                                        ["text": " • "],
                                                                        ["text": "3:42"],
                                                                    ]
                                                                ]
                                                            ]
                                                        ],
                                                    ],
                                                ]
                                            ]],
                                        ]
                                    ]]
                                ]
                            ]
                        ]
                    ]]
                ]
            ]
        ]

        let results = InnerTubeParser.parseSearchResults(payload)
        #expect(results.songs.count == 1)
        #expect(results.songs.first?.artist == "Primary Artist, Guest Singer")
        #expect(results.songs.first?.artistId == "UCprimary123")
    }

    @Test("InnerTubeParser album browse page backfills header artist on tracks lacking inline artist column")
    func parserBackfillsAlbumPageHeaderArtist() {
        let albumBrowsePayload: [String: Any] = [
            "header": [
                "musicDetailHeaderRenderer": [
                    "title": ["runs": [["text": "Random Access Memories"]]],
                    "subtitle": [
                        "runs": [
                            ["text": "Album"],
                            ["text": " • "],
                            [
                                "text": "Daft Punk",
                                "navigationEndpoint": [
                                    "browseEndpoint": [
                                        "browseId": "UCdaftpunk",
                                        "browseEndpointContextSupportedConfigs": [
                                            "browseEndpointContextMusicConfig": [
                                                "pageType": "MUSIC_PAGE_TYPE_ARTIST"
                                            ]
                                        ],
                                    ]
                                ],
                            ],
                            ["text": " • "],
                            ["text": "2013"],
                        ]
                    ],
                ]
            ],
            "contents": [
                "singleColumnBrowseResultsRenderer": [
                    "tabs": [[
                        "tabRenderer": [
                            "content": [
                                "sectionListRenderer": [
                                    "contents": [[
                                        "musicShelfRenderer": [
                                            "contents": [[
                                                "musicResponsiveListItemRenderer": [
                                                    "playlistItemData": ["videoId": "dp_track_01"],
                                                    "flexColumns": [
                                                        [
                                                            "musicResponsiveListItemFlexColumnRenderer": [
                                                                "text": ["runs": [["text": "Give Life Back to Music"]]]
                                                            ]
                                                        ],
                                                        [
                                                            "musicResponsiveListItemFlexColumnRenderer": [
                                                                "text": ["runs": [["text": "12M plays"]]]
                                                            ]
                                                        ],
                                                    ],
                                                ]
                                            ]],
                                        ]
                                    ]]
                                ]
                            ]
                        ]
                    ]]
                ]
            ],
        ]

        let page = InnerTubeParser.parseBrowsePage(albumBrowsePayload)
        let songs: [Song] = page.shelves.flatMap(\.items).compactMap { item in
            if case .song(let s) = item { return s }
            return nil
        }
        #expect(songs.count == 1)
        #expect(songs.first?.artist == "Daft Punk")
        #expect(songs.first?.artist != "Unknown Artist")
    }

    // MARK: - Search Video Filtering & Widescreen Detection

    @Test("InnerTubeParser drops Videos shelf and widescreen video rows unless includeVideos is true")
    func parserFiltersVideosOutOfDefaultSearch() {
        let songRow: [String: Any] = [
            "musicResponsiveListItemRenderer": [
                "playlistItemData": ["videoId": "audio_00001"],
                "thumbnail": [
                    "musicThumbnailRenderer": [
                        "thumbnail": [
                            "thumbnails": [["url": "https://lh3.googleusercontent.com/sq", "width": 544, "height": 544]]
                        ]
                    ]
                ],
                "flexColumns": [
                    ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": "Audio Song"]]]]],
                    ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": "Artist One"], ["text": " • "], ["text": "3:20"]]]]],
                ],
            ]
        ]

        let widescreenVideoRow: [String: Any] = [
            "musicResponsiveListItemRenderer": [
                "playlistItemData": ["videoId": "video_00002"],
                "thumbnail": [
                    "musicThumbnailRenderer": [
                        "thumbnail": [
                            "thumbnails": [["url": "https://i.ytimg.com/vi/video_00002/hqdefault.jpg", "width": 480, "height": 270]]
                        ]
                    ]
                ],
                "flexColumns": [
                    ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": "Official Music Video"]]]]],
                    ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": "Artist One"], ["text": " • "], ["text": "5M views"], ["text": " • "], ["text": "3:45"]]]]],
                ],
            ]
        ]

        let payload: [String: Any] = [
            "contents": [
                "tabbedSearchResultsRenderer": [
                    "tabs": [[
                        "tabRenderer": [
                            "content": [
                                "sectionListRenderer": [
                                    "contents": [
                                        [
                                            "musicShelfRenderer": [
                                                "title": ["runs": [["text": "Songs"]]],
                                                "contents": [songRow, widescreenVideoRow],
                                            ]
                                        ],
                                        [
                                            "musicShelfRenderer": [
                                                "title": ["runs": [["text": "Videos"]]],
                                                "contents": [widescreenVideoRow],
                                            ]
                                        ],
                                    ]
                                ]
                            ]
                        ]
                    ]]
                ]
            ]
        ]

        let audioOnly = InnerTubeParser.parseSearchResults(payload, includeVideos: false)
        #expect(audioOnly.songs.map(\.videoId) == ["audio_00001"])
        #expect(audioOnly.songs.allSatisfy { !$0.isVideo })

        let withVideos = InnerTubeParser.parseSearchResults(payload, includeVideos: true)
        #expect(withVideos.songs.contains(where: { $0.videoId == "video_00002" && $0.isVideo }))
    }

    // MARK: - StreamResolver videoDetails Metadata

    @Test("StreamResolver strips Topic suffix from videoDetails author")
    func streamResolverStripsTopicSuffix() {
        let json: [String: Any] = [
            "videoDetails": [
                "title": "Instant Crush",
                "author": "Daft Punk - Topic",
            ]
        ]
        let meta = StreamResolver.extractVideoDetailsMetadata(from: json)
        #expect(meta.author == "Daft Punk")
        #expect(meta.title == "Instant Crush")
    }

    @Test("InnerTubeParser preserves linked artist names with &, commas, and numeric words")
    func parserPreservesLinkedArtistPunctuationAndNumbers() {
        let row: [String: Any] = [
            "musicResponsiveListItemRenderer": [
                "playlistItemData": ["videoId": "sg_track_01"],
                "flexColumns": [
                    ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": "The Sound of Silence"]]]]],
                    ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [
                        [
                            "text": "Simon & Garfunkel",
                            "navigationEndpoint": [
                                "browseEndpoint": [
                                    "browseId": "UCsimon",
                                    "browseEndpointContextSupportedConfigs": [
                                        "browseEndpointContextMusicConfig": ["pageType": "MUSIC_PAGE_TYPE_ARTIST"]
                                    ]
                                ]
                            ]
                        ],
                        ["text": " & "],
                        [
                            "text": "10 Years",
                            "navigationEndpoint": [
                                "browseEndpoint": [
                                    "browseId": "UC10years",
                                    "browseEndpointContextSupportedConfigs": [
                                        "browseEndpointContextMusicConfig": ["pageType": "MUSIC_PAGE_TYPE_ARTIST"]
                                    ]
                                ]
                            ]
                        ],
                        ["text": " • "],
                        ["text": "3:05"]
                    ]]]],
                ],
            ]
        ]
        let payload: [String: Any] = [
            "contents": [
                "singleColumnBrowseResultsRenderer": [
                    "tabs": [[
                        "tabRenderer": [
                            "content": [
                                "sectionListRenderer": [
                                    "contents": [[
                                        "musicShelfRenderer": [
                                            "title": ["runs": [["text": "Songs"]]],
                                            "contents": [row],
                                        ]
                                    ]]
                                ]
                            ]
                        ]
                    ]]
                ]
            ]
        ]
        let page = InnerTubeParser.parseBrowsePage(payload)
        let songs: [Song] = page.shelves.flatMap(\.items).compactMap { if case .song(let s) = $0 { s } else { nil } }
        #expect(songs.first?.artist == "Simon & Garfunkel, 10 Years")
    }

    @Test("InnerTubeParser ignores playlist curator fallback and strips linked album from artist fallback")
    func parserIgnoresPlaylistCuratorAndAlbumAsArtist() {
        let playlistPayload: [String: Any] = [
            "header": [
                "musicResponsiveHeaderRenderer": [
                    "title": ["runs": [["text": "My Mix"]]],
                    "subtitle": ["runs": [["text": "Playlist"], ["text": " • "], ["text": "2026"]]],
                    "straplineTextOne": ["runs": [["text": "YouTube Music"]]],
                ]
            ],
            "contents": [
                "singleColumnBrowseResultsRenderer": [
                    "tabs": [[
                        "tabRenderer": [
                            "content": [
                                "sectionListRenderer": [
                                    "contents": [[
                                        "musicPlaylistShelfRenderer": [
                                            "contents": [[
                                                "musicResponsiveListItemRenderer": [
                                                    "playlistItemData": ["videoId": "pl_track_01"],
                                                    "flexColumns": [
                                                        ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": "Track A"]]]]],
                                                        ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [
                                                            ["text": "12M plays"],
                                                            ["text": " • "],
                                                            [
                                                                "text": "Midnights",
                                                                "navigationEndpoint": [
                                                                    "browseEndpoint": [
                                                                        "browseId": "MPREb_midnights",
                                                                        "browseEndpointContextSupportedConfigs": [
                                                                            "browseEndpointContextMusicConfig": ["pageType": "MUSIC_PAGE_TYPE_ALBUM"]
                                                                        ]
                                                                    ]
                                                                ]
                                                            ]
                                                        ]]]],
                                                    ],
                                                ]
                                            ]]
                                        ]
                                    ]]
                                ]
                            ]
                        ]
                    ]]
                ]
            ]
        ]
        let page = InnerTubeParser.parseBrowsePage(playlistPayload)
        let songs: [Song] = page.shelves.flatMap(\.items).compactMap { if case .song(let s) = $0 { s } else { nil } }
        #expect(songs.count == 1)
        // Must NOT stamp playlist curator ("YouTube Music") or linked album ("Midnights") as artist.
        #expect(songs.first?.artist == "Unknown Artist")
        #expect(songs.first?.albumName == "Midnights")
    }

    @Test("CanvasRepository rejects SSRF/LAN/non-HTTPS URLs, malformed Tidal UUIDs, and splits case-insensitive artists")
    func canvasRepositoryHardeningChecks() throws {
        // SSRF / plaintext / credentialed URLs rejected in Apple motion extractor
        let evilVideo: [String: Any] = [
            "motionDetailSquare": ["video": "http://192.168.1.10/canvas.mp4"],
            "motionDetailRaw": ["video": "file:///etc/passwd"],
            "motionDetailTall": ["video": "https://user:pass@127.0.0.1/tall.m3u8"],
        ]
        #expect(CanvasRepository.extractAppleMotionURLs(from: evilVideo) == nil)

        // Valid public HTTPS Apple motion URLs pass
        let goodVideo: [String: Any] = [
            "motionDetailSquare": ["video": "https://mvod.itunes.apple.com/sq.m3u8"],
            "motionDetailTall": ["video": "https://mvod.itunes.apple.com/tall.m3u8"],
        ]
        let extracted = CanvasRepository.extractAppleMotionURLs(from: goodVideo)
        #expect(extracted?.primary.absoluteString == "https://mvod.itunes.apple.com/sq.m3u8")
        #expect(extracted?.tall?.absoluteString == "https://mvod.itunes.apple.com/tall.m3u8")

        // Tidal UUID rejects path traversal & non-hex segments
        #expect(CanvasRepository.tidalCoverURL(from: "aaaa-bb-cc-dd-../evil") == nil)
        #expect(CanvasRepository.tidalCoverURL(from: "zzzz-1111-2222-3333-4444") == nil)
        #expect(CanvasRepository.tidalCoverURL(from: "a1b2c3d4-1111-2222-3333-444455556666") != nil)

        // Case-insensitive artist splitting ("Feat." / "FT.")
        #expect(CanvasRepository.splitArtists("Drake Feat. Rihanna") == ["drake", "rihanna"])
        #expect(CanvasRepository.splitArtists("Artist A FT. Artist B") == ["artist a", "artist b"])
    }
}
