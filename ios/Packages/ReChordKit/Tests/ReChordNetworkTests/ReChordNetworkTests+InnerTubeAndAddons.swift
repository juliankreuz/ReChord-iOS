import Foundation
import Testing
@testable import ReChordCore
@testable import ReChordNetwork

extension ReChordNetworkTests {
    @Test("InnerTubeParser parses Home continuations, Moods & Genres grids, and HomeFeedArranger orders shelves")
    func homeContinuationMoodsAndOrdering() {
        let moodPayload: [String: Any] = [
            "contents": [
                "singleColumnBrowseResultsRenderer": [
                    "tabs": [[
                        "tabRenderer": [
                            "content": [
                                "sectionListRenderer": [
                                    "contents": [
                                        [
                                            "gridRenderer": [
                                                "header": ["gridHeaderRenderer": ["title": ["runs": [["text": "For you"]]]]],
                                                "items": [[
                                                    "musicNavigationButtonRenderer": [
                                                        "buttonText": ["runs": [["text": "Chill"]]],
                                                        "clickCommand": ["browseEndpoint": ["browseId": "FEmusic_moods_and_genres_category", "params": "p_chill"]],
                                                    ]
                                                ]],
                                            ]
                                        ],
                                        [
                                            "gridRenderer": [
                                                "header": ["gridHeaderRenderer": ["title": ["runs": [["text": "Moods & moments"]]]]],
                                                "items": [
                                                    [
                                                        "musicNavigationButtonRenderer": [
                                                            "buttonText": ["runs": [["text": "Chill"]]],
                                                            "solid": ["leftStripeColor": 4281558697],
                                                            "clickCommand": ["browseEndpoint": ["browseId": "FEmusic_moods_and_genres_category", "params": "p_chill"]],
                                                        ]
                                                    ],
                                                    [
                                                        "musicNavigationButtonRenderer": [
                                                            "buttonText": ["runs": [["text": "Focus"]]],
                                                            "clickCommand": ["browseEndpoint": ["browseId": "FEmusic_moods_and_genres_category", "params": "p_focus"]],
                                                        ]
                                                    ],
                                                ],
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

        let sections = InnerTubeParser.parseMoodAndGenres(moodPayload)
        #expect(sections.count == 1)
        #expect(sections[0].title == "Moods & moments")
        #expect(sections[0].items.map(\.title) == ["Chill", "Focus"])

        let continuationPayload: [String: Any] = [
            "continuationContents": [
                "sectionListContinuation": [
                    "contents": [[
                        "musicCarouselShelfRenderer": [
                            "header": ["musicCarouselShelfBasicHeaderRenderer": ["title": ["runs": [["text": "Mixed for you"]]]]],
                            "contents": [
                                [
                                    "musicTwoRowItemRenderer": [
                                        "title": ["runs": [["text": "My Supermix"]]],
                                        "subtitle": ["runs": [["text": "Playlist"]]],
                                        "navigationEndpoint": ["browseEndpoint": ["browseId": "VLRDCLAK5uy_mix1"]],
                                    ]
                                ],
                                [
                                    "musicTwoRowItemRenderer": [
                                        "title": ["runs": [["text": "Discover Mix"]]],
                                        "subtitle": ["runs": [["text": "Playlist"]]],
                                        "navigationEndpoint": ["browseEndpoint": ["browseId": "VLRDCLAK5uy_mix2"]],
                                    ]
                                ],
                            ],
                        ]
                    ]],
                    "continuations": [[
                        "nextContinuationData": ["continuation": "token_page_3"]
                    ]],
                ]
            ]
        ]
        let contPage = InnerTubeParser.parseHomeContinuation(continuationPayload)
        #expect(contPage.shelves.count == 1)
        #expect(contPage.shelves[0].title == "Mixed for you")
        #expect(contPage.continuationToken == "token_page_3")

        let songItem = BrowseItem.song(Song(videoId: "v1", title: "Track", artist: "Artist"))
        let songItem2 = BrowseItem.song(Song(videoId: "v2", title: "Track 2", artist: "Artist 2"))
        let feed = [
            BrowseShelf(title: "Trending", items: [songItem, songItem2]),
            BrowseShelf(title: "Listen again", items: [songItem, songItem2], layout: .list),
            BrowseShelf(title: "Quick picks", items: [songItem, songItem2], layout: .list),
            BrowseShelf(title: "Recents", items: [songItem, songItem2], layout: .list),
            BrowseShelf(title: "New music videos", items: [songItem, songItem2]),
        ]
        let defaultArranged = HomeFeedArranger.arrange(shelves: feed, overrides: [:])
        #expect(defaultArranged.map(\.title) == ["Recents", "Quick picks", "Listen again"])

        let withTrending = HomeFeedArranger.arrange(shelves: feed, overrides: [HomeSections.trending: true])
        #expect(withTrending.map(\.title) == ["Recents", "Quick picks", "Listen again", "Trending"])
    }

    @Test("InnerTubeParser parses account_menu, accounts_list / switcher channels, XSSI prefix, and SAPISID precedence")
    func accountMenuAndChannelSwitcherParsing() {
        let menuPayload: [String: Any] = [
            "actions": [[
                "openPopupAction": [
                    "popup": [
                        "multiPageMenuRenderer": [
                            "header": [
                                "activeAccountHeaderRenderer": [
                                    "accountName": ["runs": [["text": "Alex Rivera"]]],
                                    "email": ["runs": [["text": "alex@example.com"]]],
                                    "accountPhoto": [
                                        "thumbnails": [
                                            ["url": "https://yt3.ggpht.com/small=s48", "width": 48, "height": 48],
                                            ["url": "https://yt3.ggpht.com/large=s176", "width": 176, "height": 176],
                                        ]
                                    ],
                                ]
                            ]
                        ]
                    ]
                ]
            ]]
        ]

        let account = InnerTubeParser.parseAccount(menuPayload)
        #expect(account?.name == "Alex Rivera")
        #expect(account?.email == "alex@example.com")
        #expect(account?.avatarURL?.absoluteString == "https://yt3.ggpht.com/large=s176")

        let channelsPayload: [String: Any] = [
            "actions": [[
                "getMultiPageMenuAction": [
                    "menu": [
                        "multiPageMenuRenderer": [
                            "sections": [[
                                "accountSectionListRenderer": [
                                    "contents": [[
                                        "accountItemSectionRenderer": [
                                            "contents": [
                                                [
                                                    "accountItem": [
                                                        "accountName": ["simpleText": "Alex Personal"],
                                                        "channelHandle": ["simpleText": "@alexpersonal"],
                                                        "accountPhoto": ["thumbnails": [["url": "https://yt3.ggpht.com/p=s88", "width": 88, "height": 88]]],
                                                        "isSelected": true,
                                                        "serviceEndpoint": [
                                                            "selectActiveIdentityEndpoint": [
                                                                "supportedTokens": [[
                                                                    "datasyncIdToken": ["datasyncIdToken": "1001||"]
                                                                ]]
                                                            ]
                                                        ],
                                                    ]
                                                ],
                                                [
                                                    "accountItem": [
                                                        "accountName": ["simpleText": "Studio Brand"],
                                                        "accountByline": ["runs": [["text": "1.2K subscribers"]]],
                                                        "accountPhoto": ["thumbnails": [["url": "https://yt3.ggpht.com/b=s88", "width": 88, "height": 88]]],
                                                        "isSelected": false,
                                                        "serviceEndpoint": [
                                                            "selectActiveIdentityEndpoint": [
                                                                "supportedTokens": [
                                                                    ["pageIdToken": ["pageId": "11442233"]],
                                                                    ["datasyncIdToken": ["datasyncIdToken": "1001||11442233"]],
                                                                ]
                                                            ]
                                                        ],
                                                    ]
                                                ],
                                                // Duplicate Brand entry must be deduplicated
                                                [
                                                    "accountItem": [
                                                        "accountName": ["simpleText": "Studio Brand Dup"],
                                                        "serviceEndpoint": [
                                                            "selectActiveIdentityEndpoint": [
                                                                "supportedTokens": [
                                                                    ["pageIdToken": ["pageId": "11442233"]]
                                                                ]
                                                            ]
                                                        ],
                                                    ]
                                                ],
                                            ]
                                        ]
                                    ]]
                                ]
                            ]]
                        ]
                    ]
                ]
            ]]
        ]

        let channels = InnerTubeParser.parseAccountChannels(channelsPayload)
        #expect(channels.count == 2)
        #expect(channels[0].name == "Alex Personal")
        #expect(channels[0].pageId == nil)
        #expect(channels[0].dataSyncId == "1001")
        #expect(channels[0].activeOnWeb == true)
        #expect(channels[1].name == "Studio Brand")
        #expect(channels[1].pageId == "11442233")
        #expect(channels[1].dataSyncId == "11442233")
        #expect(channels[1].activeOnWeb == false)

        let xssiRaw = Data(")]}'\n{\"ok\":true}".utf8)
        let cleaned = InnerTubeClient.stripXSSIPrefix(xssiRaw)
        #expect(String(data: cleaned, encoding: .utf8) == "{\"ok\":true}")

        #expect(InnerTubeClient.extractSAPISID(fromCookie: "__Secure-1PAPISID=one; __Secure-3PAPISID=three; SAPISID=plain") == "plain")
        #expect(InnerTubeClient.extractSAPISID(fromCookie: "__Secure-1PAPISID=one; __Secure-3PAPISID=three") == "three")
        #expect(InnerTubeClient.extractSAPISID(fromCookie: "__Secure-1PAPISID=one") == "one")
    }

    @Test("AddonClient decodes lenient real-world manifests, inline streamUrl tracks, float audio telemetry, and bps bitrates")
    func addonLenientProtocolDecoding() throws {
        let manifestJSON = Data(#"""
        {
            "id": "hi-res-bridge",
            "name": "Hi-Res Bridge",
            "resources": ["search"],
            "searchMetadata": true,
            "qualityOptions": ["HI_RES_LOSSLESS", "LOSSLESS"],
            "settings": [
                { "id": "region", "type": "select", "default": "US" }
            ]
        }
        """#.utf8)
        let manifest = try JSONDecoder().decode(AddonManifest.self, from: manifestJSON)
        #expect(manifest.isPlayable)
        #expect(manifest.searchMetadata == true)
        #expect(manifest.qualityOptions == ["HI_RES_LOSSLESS", "LOSSLESS"])
        #expect(manifest.settings.first?.id == "region")
        #expect(manifest.settings.first?.defaultValue == "US")

        let searchJSON = Data(#"""
        {
            "tracks": [
                {
                    "id": 987654,
                    "title": "Midnight City",
                    "artists": ["M83"],
                    "album": "Hurry Up, We're Dreaming",
                    "duration": "4:03",
                    "artworkUrl": "https://cdn.example.com/art.jpg",
                    "audioQuality": "HI_RES_LOSSLESS",
                    "streamUrl": "https://cdn.example.com/track.flac",
                    "sampleRate": 96000.0,
                    "bitDepth": 24.0,
                    "bitrate": 2840000
                }
            ]
        }
        """#.utf8)
        let searchResp = try JSONDecoder().decode(AddonSearchResponse.self, from: searchJSON)
        let track = try #require(searchResp.tracks.first)
        #expect(track.id == "987654")
        #expect(track.artist == "M83")
        #expect(track.duration == 243)
        #expect(track.streamURL == "https://cdn.example.com/track.flac")
        #expect(track.sampleRate == 96_000)
        #expect(track.bitDepth == 24)
        #expect(track.bitrateKbps == 2840)
        #expect(track.isHiRes)
        #expect(track.isLossless)

        let streamJSON = Data(#"""
        {
            "url": "https://stream.example.com/lossless.flac",
            "fileCodec": "flac",
            "mediaType": "audio/flac",
            "sampleRate": 44100.0,
            "bitDepth": 16.0,
            "bitrate": 950000,
            "encrypted": false
        }
        """#.utf8)
        let streamResp = try JSONDecoder().decode(AddonStreamResponse.self, from: streamJSON)
        #expect(streamResp.url == "https://stream.example.com/lossless.flac")
        #expect(streamResp.codec == "flac")
        #expect(streamResp.sampleRate == 44_100)
        #expect(streamResp.bitDepth == 16)
        #expect(streamResp.bitrateKbps == 950)
        #expect(!streamResp.encrypted)

        let tierLossless = OnlineMusicStore.addonQualityTier(for: .lossless, dolbyAtmos: false)
        let tierHigh = OnlineMusicStore.addonQualityTier(for: .high, dolbyAtmos: false)
        let tierMed = OnlineMusicStore.addonQualityTier(for: .medium, dolbyAtmos: false)
        let tierLow = OnlineMusicStore.addonQualityTier(for: .low, dolbyAtmos: false)
        let tierAtmos = OnlineMusicStore.addonQualityTier(for: .lossless, dolbyAtmos: true)
        #expect(tierLossless == "HI_RES_LOSSLESS")
        #expect(tierHigh == "HIGH")
        #expect(tierMed == "HIGH")
        #expect(tierLow == "LOW")
        #expect(tierAtmos == "ATMOS")
    }

    @Test("InnerTubeParser.parseLibraryItemPage prioritizes browseId over play overlay, maps MPED episodes, and extracts modern continuation tokens")
    func parseLibraryItemPageClassificationAndContinuation() {
        let payload: [String: Any] = [
            "contents": [
                "singleColumnBrowseResultsRenderer": [
                    "tabs": [[
                        "tabRenderer": [
                            "content": [
                                "sectionListRenderer": [
                                    "contents": [[
                                        "gridRenderer": [
                                            "items": [
                                                // Album card that also carries a play-button thumbnail overlay watchEndpoint
                                                [
                                                    "musicTwoRowItemRenderer": [
                                                        "title": ["runs": [["text": "Random Access Memories"]]],
                                                        "subtitle": ["runs": [["text": "Album • Daft Punk"]]],
                                                        "navigationEndpoint": [
                                                            "browseEndpoint": [
                                                                "browseId": "MPREb_ram123",
                                                                "browseEndpointContextSupportedConfigs": [
                                                                    "browseEndpointContextMusicConfig": [
                                                                        "pageType": "MUSIC_PAGE_TYPE_ALBUM"
                                                                    ]
                                                                ]
                                                            ]
                                                        ],
                                                        "thumbnailOverlay": [
                                                            "musicItemThumbnailOverlayRenderer": [
                                                                "content": [
                                                                    "musicPlayButtonRenderer": [
                                                                        "playNavigationEndpoint": [
                                                                            "watchEndpoint": ["videoId": "overlay_track_1"]
                                                                        ]
                                                                    ]
                                                                ]
                                                            ]
                                                        ]
                                                    ]
                                                ],
                                                // Podcast episode card with MPED browseId must map to .song
                                                [
                                                    "musicTwoRowItemRenderer": [
                                                        "title": ["runs": [["text": "Episode 42"]]],
                                                        "subtitle": ["runs": [["text": "Audio Show"]]],
                                                        "navigationEndpoint": [
                                                            "browseEndpoint": ["browseId": "MPEDabc12345678"]
                                                        ]
                                                    ]
                                                ],
                                                // Responsive list playlist row with play overlay must remain .collection
                                                [
                                                    "musicResponsiveListItemRenderer": [
                                                        "navigationEndpoint": [
                                                            "browseEndpoint": [
                                                                "browseId": "VLPL_my_mix_99",
                                                                "browseEndpointContextSupportedConfigs": [
                                                                    "browseEndpointContextMusicConfig": [
                                                                        "pageType": "MUSIC_PAGE_TYPE_PLAYLIST"
                                                                    ]
                                                                ]
                                                            ]
                                                        ],
                                                        "overlay": [
                                                            "musicItemThumbnailOverlayRenderer": [
                                                                "content": [
                                                                    "musicPlayButtonRenderer": [
                                                                        "playNavigationEndpoint": [
                                                                            "watchEndpoint": ["videoId": "overlay_track_2"]
                                                                        ]
                                                                    ]
                                                                ]
                                                            ]
                                                        ],
                                                        "flexColumns": [
                                                            [
                                                                "musicResponsiveListItemFlexColumnRenderer": [
                                                                    "text": ["runs": [["text": "Late Night Drive"]]]
                                                                ]
                                                            ],
                                                            [
                                                                "musicResponsiveListItemFlexColumnRenderer": [
                                                                    "text": ["runs": [["text": "Playlist • 24 tracks"]]]
                                                                ]
                                                            ]
                                                        ]
                                                    ]
                                                ],
                                                // Modern continuationItemRenderer token
                                                [
                                                    "continuationItemRenderer": [
                                                        "continuationEndpoint": [
                                                            "continuationCommand": ["token": "modern_lib_token_p2"]
                                                        ]
                                                    ]
                                                ]
                                            ]
                                        ]
                                    ]]
                                ]
                            ]
                        ]
                    ]]
                ]
            ]
        ]

        let page = InnerTubeParser.parseLibraryItemPage(payload)
        #expect(page.items.count == 3)
        #expect(page.continuationToken == "modern_lib_token_p2")

        if case .collection(let album) = page.items[0] {
            #expect(album.id == "MPREb_ram123")
            #expect(album.kind == .album)
            #expect(album.title == "Random Access Memories")
        } else {
            Issue.record("Expected album collection, not song from thumbnail overlay")
        }

        if case .song(let ep) = page.items[1] {
            #expect(ep.videoId == "abc12345678")
            #expect(ep.title == "Episode 42")
        } else {
            Issue.record("Expected MPED podcast episode to map to .song")
        }

        if case .collection(let playlist) = page.items[2] {
            #expect(playlist.id == "VLPL_my_mix_99")
            #expect(playlist.kind == .playlist)
            #expect(playlist.title == "Late Night Drive")
        } else {
            Issue.record("Expected responsive playlist row to remain .collection")
        }

        // Verify commandExecutorCommand wrapped continuation token extraction
        let executorPayload: [String: Any] = [
            "continuationContents": [
                "gridContinuation": [
                    "items": [[
                        "continuationItemRenderer": [
                            "continuationEndpoint": [
                                "commandExecutorCommand": [
                                    "commands": [
                                        ["continuationCommand": ["token": "executor_token_p3"]]
                                    ]
                                ]
                            ]
                        ]
                    ]]
                ]
            ]
        ]
        let execPage = InnerTubeParser.parseLibraryItemPage(executorPayload)
        #expect(execPage.continuationToken == "executor_token_p3")
    }

    @Test("InnerTubeParser.parsePlaylistShelf scopes strictly to playlist tracks and excludes sibling Suggestions shelf")
    func parsePlaylistShelfExcludesSuggestionsAndHandlesAppendContinuation() {
        func mockSongRow(videoId: String, title: String, artist: String) -> [String: Any] {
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
                                "text": ["runs": [["text": "\(artist) • 3:20"]]]
                            ]
                        ]
                    ]
                ]
            ]
        }

        let vllmPayload: [String: Any] = [
            "contents": [
                "twoColumnBrowseResultsRenderer": [
                    "secondaryContents": [
                        "sectionListRenderer": [
                            "contents": [
                                [
                                    "musicPlaylistShelfRenderer": [
                                        "playlistId": "LM",
                                        "contents": [
                                            mockSongRow(videoId: "liked_vid_1", title: "Liked One", artist: "Artist A"),
                                            mockSongRow(videoId: "liked_vid_2", title: "Liked Two", artist: "Artist B"),
                                            [
                                                "continuationItemRenderer": [
                                                    "continuationEndpoint": [
                                                        "continuationCommand": ["token": "vllm_next_page"]
                                                    ]
                                                ]
                                            ]
                                        ]
                                    ]
                                ],
                                // Sibling Suggestions shelf MUST NOT be merged into Liked Music tracks
                                [
                                    "musicShelfRenderer": [
                                        "title": ["runs": [["text": "Suggestions"]]],
                                        "contents": [
                                            mockSongRow(videoId: "suggested_vid_9", title: "Suggested Song", artist: "Other")
                                        ],
                                        "continuations": [[
                                            "nextContinuationData": ["continuation": "suggestions_wrong_token"]
                                        ]]
                                    ]
                                ]
                            ]
                        ]
                    ]
                ]
            ]
        ]

        let page1 = InnerTubeParser.parsePlaylistShelf(vllmPayload)
        #expect(page1.songs.map(\.videoId) == ["liked_vid_1", "liked_vid_2"])
        #expect(page1.continuationToken == "vllm_next_page")

        let continuationPayload: [String: Any] = [
            "onResponseReceivedActions": [[
                "appendContinuationItemsAction": [
                    "continuationItems": [
                        mockSongRow(videoId: "liked_vid_3", title: "Liked Three", artist: "Artist C"),
                        [
                            "continuationItemRenderer": [
                                "continuationEndpoint": [
                                    "continuationCommand": ["token": "vllm_page_3"]
                                ]
                            ]
                        ]
                    ]
                ]
            ]]
        ]

        let page2 = InnerTubeParser.parsePlaylistShelf(continuationPayload)
        #expect(page2.songs.map(\.videoId) == ["liked_vid_3"])
        #expect(page2.continuationToken == "vllm_page_3")
    }

    @Test("AddonClient negotiates quality against manifest options and never fabricates FLAC when codec is unknown")
    func addonManifestQualityNegotiationAndHonestCodec() throws {
        let manifestJSON = Data("""
        {
            "id": "demo-source",
            "name": "Demo Source",
            "resources": ["search", "stream"],
            "settings": [
                {
                    "id": "quality",
                    "type": "select",
                    "default": "lossless",
                    "options": [
                        { "value": "lossless", "label": "Lossless" },
                        { "value": "hires_only", "label": "Hi-Res Only" },
                        { "value": "high", "label": "High" },
                        { "value": "low", "label": "Low" }
                    ]
                },
                {
                    "id": "atmos",
                    "type": "boolean",
                    "default": "false"
                },
                {
                    "id": "country",
                    "type": "select",
                    "default": "US",
                    "options": ["US", "GB", "JP"]
                }
            ]
        }
        """.utf8)
        let manifest = try JSONDecoder().decode(AddonManifest.self, from: manifestJSON)
        #expect(manifest.settings.count == 3)
        #expect(manifest.settings[0].options.map(\.value) == ["lossless", "hires_only", "high", "low"])
        #expect(manifest.settings[2].options.map(\.value) == ["US", "GB", "JP"])

        // Requesting HI_RES_LOSSLESS picks options.first ("lossless") rather than hardcoded "HI_RES_LOSSLESS" or restrictive "hires_only"
        let losslessSettings = Dictionary(uniqueKeysWithValues: AddonClient.settingsFor(
            tier: "HI_RES_LOSSLESS",
            manifest: manifest,
            preferredQuality: nil,
            dolbyAtmos: false
        ))
        #expect(losslessSettings["quality"] == "lossless")
        #expect(losslessSettings["atmos"] == "false")
        #expect(losslessSettings["country"] == "US")

        // Explicit user preferredQuality matching manifest options is respected
        let preferredHiRes = Dictionary(uniqueKeysWithValues: AddonClient.settingsFor(
            tier: "HI_RES_LOSSLESS",
            manifest: manifest,
            preferredQuality: "hires_only",
            dolbyAtmos: false
        ))
        #expect(preferredHiRes["quality"] == "hires_only")

        // HIGH / LOW tiers map to matching manifest options
        let highSettings = Dictionary(uniqueKeysWithValues: AddonClient.settingsFor(tier: "HIGH", manifest: manifest, preferredQuality: nil, dolbyAtmos: false))
        #expect(highSettings["quality"] == "high")

        let lowSettings = Dictionary(uniqueKeysWithValues: AddonClient.settingsFor(tier: "LOW", manifest: manifest, preferredQuality: nil, dolbyAtmos: false))
        #expect(lowSettings["quality"] == "low")

        let atmosSettings = Dictionary(uniqueKeysWithValues: AddonClient.settingsFor(tier: "ATMOS", manifest: manifest, preferredQuality: nil, dolbyAtmos: true))
        #expect(atmosSettings["atmos"] == "true")

        // Honest codec inference: never defaults unknown to "FLAC"
        let unknownURL = try #require(URL(string: "https://cdn.example.com/stream?id=123"))
        let genericURL = try #require(URL(string: "https://cdn.example.com/stream"))
        let m4aURL = try #require(URL(string: "https://cdn.example.com/stream.m4a"))
        #expect(AddonClient.inferCodecName(codec: nil, mimeType: nil, url: unknownURL) == nil)
        #expect(AddonClient.inferCodecName(codec: nil, mimeType: "audio/mp4", url: genericURL) == "AAC")
        #expect(AddonClient.inferCodecName(codec: nil, mimeType: "audio/flac", url: genericURL) == "FLAC")
        #expect(AddonClient.inferCodecName(codec: "alac", mimeType: nil, url: m4aURL) == "ALAC")
    }

    @Test("InnerTubeParser parseWatchQueue picks ATV audio counterpart over OMV music video and extracts continuation")
    func watchQueuePrefersAudioCounterpart() {
        let omvRenderer: [String: Any] = [
            "videoId": "vidOMV12345",
            "title": ["runs": [["text": "Blinding Lights (Official Video)"]]],
            "longBylineText": ["runs": [["text": "The Weeknd • 850M views • 4:23"]]],
            "lengthText": ["runs": [["text": "4:23"]]],
            "navigationEndpoint": [
                "watchEndpoint": [
                    "videoId": "vidOMV12345",
                    "watchEndpointMusicSupportedConfigs": [
                        "watchEndpointMusicConfig": [
                            "musicVideoType": "MUSIC_VIDEO_TYPE_OMV"
                        ]
                    ]
                ]
            ]
        ]

        let atvRenderer: [String: Any] = [
            "videoId": "audATV67890",
            "title": ["runs": [["text": "Blinding Lights"]]],
            "longBylineText": ["runs": [["text": "The Weeknd • After Hours • 2020"]]],
            "lengthText": ["runs": [["text": "3:20"]]],
            "navigationEndpoint": [
                "watchEndpoint": [
                    "videoId": "audATV67890",
                    "watchEndpointMusicSupportedConfigs": [
                        "watchEndpointMusicConfig": [
                            "musicVideoType": "MUSIC_VIDEO_TYPE_ATV"
                        ]
                    ]
                ]
            ]
        ]

        let standaloneMusicRenderer: [String: Any] = [
            "videoId": "audATV11111",
            "title": ["runs": [["text": "Save Your Tears"]]],
            "longBylineText": ["runs": [["text": "The Weeknd • After Hours • 2020"]]],
            "lengthText": ["runs": [["text": "3:35"]]],
            "navigationEndpoint": [
                "watchEndpoint": [
                    "videoId": "audATV11111",
                    "watchEndpointMusicSupportedConfigs": [
                        "watchEndpointMusicConfig": [
                            "musicVideoType": "MUSIC_VIDEO_TYPE_ATV"
                        ]
                    ]
                ]
            ]
        ]

        let payload: [String: Any] = [
            "contents": [
                "singleColumnMusicWatchNextResultsRenderer": [
                    "tabbedRenderer": [
                        "watchNextTabbedResultsRenderer": [
                            "tabs": [[
                                "tabRenderer": [
                                    "content": [
                                        "musicQueueRenderer": [
                                            "content": [
                                                "playlistPanelRenderer": [
                                                    "contents": [
                                                        [
                                                            "playlistPanelVideoWrapperRenderer": [
                                                                "primaryRenderer": [
                                                                    "playlistPanelVideoRenderer": omvRenderer
                                                                ],
                                                                "counterpart": [[
                                                                    "counterpartRenderer": [
                                                                        "playlistPanelVideoRenderer": atvRenderer
                                                                    ]
                                                                ]]
                                                            ]
                                                        ],
                                                        [
                                                            "playlistPanelVideoRenderer": standaloneMusicRenderer
                                                        ]
                                                    ],
                                                    "continuations": [[
                                                        "nextRadioContinuationData": [
                                                            "continuation": "RADIO_CONT_TOKEN_42"
                                                        ]
                                                    ]]
                                                ]
                                            ]
                                        ]
                                    ]
                                ]
                            ]]
                        ]
                    ]
                ]
            ]
        ]

        let audioPage = InnerTubeParser.parseWatchQueue(payload, preferAudio: true, preferVideo: false)
        #expect(audioPage.songs.count == 2)
        #expect(audioPage.songs[0].videoId == "audATV67890")
        #expect(audioPage.songs[0].isVideo == false)
        #expect(audioPage.songs[1].videoId == "audATV11111")
        #expect(audioPage.songs[1].isVideo == false)
        #expect(audioPage.continuation == "RADIO_CONT_TOKEN_42")

        // When preferVideo is requested, wrapper keeps the OMV video entry
        let videoPage = InnerTubeParser.parseWatchQueue(payload, preferAudio: false, preferVideo: true)
        #expect(videoPage.songs.first?.videoId == "vidOMV12345")
        #expect(videoPage.songs.first?.isVideo == true)
    }

    @Test("InnerTubeParser detectIsVideo distinguishes ATV audio from OMV, UGC, and views-subtitle videos")
    func detectIsVideoClassification() {
        let atvNode: [String: Any] = [
            "navigationEndpoint": [
                "watchEndpoint": [
                    "watchEndpointMusicSupportedConfigs": [
                        "watchEndpointMusicConfig": ["musicVideoType": "MUSIC_VIDEO_TYPE_ATV"]
                    ]
                ]
            ]
        ]
        let omvNode: [String: Any] = [
            "navigationEndpoint": [
                "watchEndpoint": [
                    "watchEndpointMusicSupportedConfigs": [
                        "watchEndpointMusicConfig": ["musicVideoType": "MUSIC_VIDEO_TYPE_OMV"]
                    ]
                ]
            ]
        ]
        let ugcNode: [String: Any] = [
            "navigationEndpoint": [
                "watchEndpoint": [
                    "watchEndpointMusicSupportedConfigs": [
                        "watchEndpointMusicConfig": ["musicVideoType": "MUSIC_VIDEO_TYPE_UGC"]
                    ]
                ]
            ]
        ]

        #expect(InnerTubeParser.detectIsVideo(in: atvNode, subtitle: "Song • Artist • 3:20") == false)
        #expect(InnerTubeParser.detectIsVideo(in: omvNode, subtitle: "Artist • 3:20") == true)
        #expect(InnerTubeParser.detectIsVideo(in: ugcNode, subtitle: "Artist • 3:20") == true)
        #expect(InnerTubeParser.detectIsVideo(in: [:], subtitle: "Video • Artist • 12M views • 4:05") == true)
        #expect(InnerTubeParser.detectIsVideo(in: [:], subtitle: "Song • Artist • 12M plays • 3:40") == false)
    }
}
