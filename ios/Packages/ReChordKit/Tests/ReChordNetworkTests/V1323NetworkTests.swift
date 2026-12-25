// ReChordNetworkTests — Comprehensive unit tests for ReChord v1.32.1–v1.32.3 network parity.
// Covers QobuzBundleExtractor, QobuzClient matching/token normalization/quality ladder,
// JellyfinConfig.matchesSavedOrigin, InnerTubeParser album carousels & header thumbnails,
// OnlineMusicStore artist discography merging, and PlaylistLinkImporter error propagation.

import Foundation
import ReChordCore
import Testing
@testable import ReChordNetwork

@Suite("ReChord v1.32.3 Network Parity")
struct V1323NetworkTests {

    // MARK: - QobuzBundleExtractor & Signing

    @Test("QobuzBundleExtractor extracts bundle path, parses appId & secrets, signs MD5, and verifies statuses strictly")
    func qobuzBundleExtractionAndSigning() throws {
        let html = """
        <!doctype html>
        <html><head><script src="/resources/7.1.3-b011/bundle.js"></script></head></html>
        """
        #expect(QobuzBundleExtractor.findBundleScriptPath(in: html) == "/resources/7.1.3-b011/bundle.js")
        #expect(QobuzBundleExtractor.findBundleScriptPath(in: "<html>no script</html>") == nil)

        // Construct a synthetic bundle.js matching Qobuz's seed + info + extras base64 pattern
        let expectedSecret = "0123456789abcdef0123456789abcdef"
        let encoded = Data(expectedSecret.utf8).base64EncodedString()
        let padding44 = String(repeating: "A", count: 44)
        let fullToken = encoded + padding44
        let split1 = fullToken.index(fullToken.startIndex, offsetBy: 16)
        let split2 = fullToken.index(split1, offsetBy: 20)
        let seed = String(fullToken[..<split1])
        let info = String(fullToken[split1..<split2])
        let extras = String(fullToken[split2...])

        let bundleJs = """
        var cfg={production:{api:{appId:"950096963",appSecret:""}}};
        h.initialSeed("\(seed)",window.utimezone.berlin);
        {name:"Europe/Berlin",info:"\(info)",extras:"\(extras)"}
        """
        let parsed = try #require(QobuzBundleExtractor.parseBundle(bundleJs))
        #expect(parsed.appId == "950096963")
        #expect(parsed.candidateSecrets == [expectedSecret])

        // Known MD5 signature vector matching Android QobuzBundleExtractor.signGetFileUrl
        let sig = QobuzBundleExtractor.signGetFileUrl(
            trackId: "5966783",
            formatId: 27,
            requestTs: "1700000000",
            appSecret: "testsecret"
        )
        let expectedPayload = "trackgetFileUrlformat_id27intentstreamtrack_id59667831700000000testsecret"
        #expect(sig == QobuzBundleExtractor.md5Hex(expectedPayload))
        #expect(sig.count == 32)

        // Only 200/401/402 confirm a valid signature; 400, 429, 5xx must be rejected
        #expect(QobuzBundleExtractor.isAcceptedVerifyStatus(200) == true)
        #expect(QobuzBundleExtractor.isAcceptedVerifyStatus(401) == true)
        #expect(QobuzBundleExtractor.isAcceptedVerifyStatus(402) == true)
        #expect(QobuzBundleExtractor.isAcceptedVerifyStatus(400) == false)
        #expect(QobuzBundleExtractor.isAcceptedVerifyStatus(429) == false)
        #expect(QobuzBundleExtractor.isAcceptedVerifyStatus(500) == false)
        #expect(QobuzBundleExtractor.isAcceptedVerifyStatus(503) == false)

        // Geo-blocked URL detection
        #expect(QobuzBundleExtractor.isGeoBlockedURL("https://www.qobuz.com/unavailable") == true)
        #expect(QobuzBundleExtractor.isGeoBlockedURL("https://www.qobuz.com/us-en/discover") == true)
        #expect(QobuzBundleExtractor.isGeoBlockedURL("https://play.qobuz.com/discover") == false)
        #expect(QobuzBundleExtractor.isGeoBlockedURL("https://play.qobuz.com/login") == false)
    }

    // MARK: - QobuzClient Normalization, Quality Ladder & Track Matching

    @Test("QobuzClient normalizes auth tokens, builds descending quality ladders, and ranks ISRC/explicit/Hi-Res tracks")
    func qobuzTokenQualityAndTrackRanking() throws {
        #expect(QobuzClient.normalizeAuthToken("  \"abc123token\"  ") == "abc123token")
        #expect(QobuzClient.normalizeAuthToken("   ") == nil)
        #expect(QobuzClient.normalizeAuthToken("bad\ntoken") == nil)
        #expect(QobuzClient.normalizeAuthToken("bad\rtoken") == nil)

        #expect(QobuzQualityTier.fallbackLadder(startingAt: .hiRes192) == [.hiRes192, .hiRes96, .cdFlac, .mp3_320])
        #expect(QobuzQualityTier.fallbackLadder(startingAt: .hiRes96) == [.hiRes96, .cdFlac, .mp3_320])
        #expect(QobuzQualityTier.fallbackLadder(startingAt: .cdFlac) == [.cdFlac, .mp3_320])
        #expect(QobuzQualityTier.fallbackLadder(startingAt: .mp3_320) == [.mp3_320])

        // Exact ISRC picks highest-resolution Hi-Res edition
        let cdTrack = QobuzTrack(
            id: 1001,
            title: "Time",
            duration: 413,
            isrc: "GBAYE0300001",
            parentalWarning: false,
            streamable: true,
            hires: false,
            hiresStreamable: false,
            maximumBitDepth: 16,
            maximumSamplingRate: 44.1,
            performer: .init(name: "Pink Floyd")
        )
        let hiResTrack = QobuzTrack(
            id: 1002,
            title: "Time",
            duration: 413,
            isrc: "gbaye0300001",
            parentalWarning: false,
            streamable: true,
            hires: true,
            hiresStreamable: true,
            maximumBitDepth: 24,
            maximumSamplingRate: 192.0,
            performer: .init(name: "Pink Floyd")
        )
        let isrcBest = QobuzClient.pickBestTrack(
            candidates: [cdTrack, hiResTrack],
            title: "Time",
            artist: "Pink Floyd",
            isrc: "GBAYE0300001"
        )
        #expect(isrcBest?.id == 1002)

        // Explicit parity preference when ISRC is absent
        let cleanEdition = QobuzTrack(
            id: 2001,
            title: "HUMBLE.",
            duration: 177,
            parentalWarning: false,
            streamable: true,
            hires: true,
            hiresStreamable: true,
            maximumBitDepth: 24,
            maximumSamplingRate: 44.1,
            performer: .init(name: "Kendrick Lamar")
        )
        let explicitEdition = QobuzTrack(
            id: 2002,
            title: "HUMBLE.",
            duration: 177,
            parentalWarning: true,
            streamable: true,
            hires: true,
            hiresStreamable: true,
            maximumBitDepth: 24,
            maximumSamplingRate: 44.1,
            performer: .init(name: "Kendrick Lamar")
        )
        let explicitPick = QobuzClient.pickBestTrack(
            candidates: [cleanEdition, explicitEdition],
            title: "HUMBLE.",
            artist: "Kendrick Lamar",
            durationSeconds: 177,
            isExplicit: true
        )
        #expect(explicitPick?.id == 2002)
    }

    // MARK: - Jellyfin Origin Binding

    @Test("JellyfinConfig.matchesSavedOrigin enforces scheme+host+port equality and supports legacy scheme-less migration")
    func jellyfinMatchesSavedOrigin() {
        #expect(JellyfinConfig.matchesSavedOrigin("https://media.example.com/jf", savedOrigin: "https://media.example.com:443") == true)
        // Downgrade from HTTPS to HTTP on same host MUST fail
        #expect(JellyfinConfig.matchesSavedOrigin("http://media.example.com:443/jf", savedOrigin: "https://media.example.com:443") == false)
        #expect(JellyfinConfig.matchesSavedOrigin("http://media.example.com/jf", savedOrigin: "https://media.example.com:443") == false)
        // Port change MUST fail
        #expect(JellyfinConfig.matchesSavedOrigin("https://media.example.com:8443/jf", savedOrigin: "https://media.example.com:443") == false)
        // Legacy scheme-less origin saved pre-v1.32 still migrates cleanly
        #expect(JellyfinConfig.matchesSavedOrigin("https://media.example.com/jf", savedOrigin: "media.example.com:443") == true)
        #expect(JellyfinConfig.matchesSavedOrigin("http://192.168.1.50:8096", savedOrigin: "192.168.1.50:8096") == true)
    }

    // MARK: - InnerTube Album Carousels & Header Artwork + Artist Discography Merge

    @Test("InnerTubeParser extracts headerThumbnailURL, shelf bottomEndpoint, and Album Other Versions carousels")
    func innerTubeBrowsePageHeaderAndCarousels() throws {
        let json: [String: Any] = [
            "header": [
                "musicImmersiveHeaderRenderer": [
                    "title": ["runs": [["text": "Reference Artist"]]],
                    "thumbnail": [
                        "musicThumbnailRenderer": [
                            "thumbnail": [
                                "thumbnails": [
                                    ["url": "https://lh3.googleusercontent.com/artist-small=w200-h200", "width": 200, "height": 200],
                                    ["url": "https://lh3.googleusercontent.com/artist-large=w1200-h1200", "width": 1200, "height": 1200],
                                ]
                            ]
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
                                    "contents": [
                                        [
                                            "musicShelfRenderer": [
                                                "title": ["runs": [["text": "Songs"]]],
                                                "bottomEndpoint": [
                                                    "browseEndpoint": [
                                                        "browseId": "VLOLAK5uy_allSongs",
                                                        "params": "ggMGCgIQAA%3D%3D",
                                                    ]
                                                ],
                                                "contents": [],
                                            ]
                                        ],
                                        [
                                            "musicCarouselShelfRenderer": [
                                                "header": [
                                                    "musicCarouselShelfBasicHeaderRenderer": [
                                                        "title": ["runs": [["text": "Other versions"]]]
                                                    ]
                                                ],
                                                "contents": [[
                                                    "musicTwoRowItemRenderer": [
                                                        "title": ["runs": [["text": "Deluxe Edition"]]],
                                                        "subtitle": ["runs": [["text": "Album"], ["text": " • "], ["text": "2024"]]],
                                                        "navigationEndpoint": [
                                                            "browseEndpoint": [
                                                                "browseId": "MPREb_deluxe01",
                                                                "browseEndpointContextSupportedConfigs": [
                                                                    "browseEndpointContextMusicConfig": [
                                                                        "pageType": "MUSIC_PAGE_TYPE_ALBUM"
                                                                    ]
                                                                ],
                                                            ]
                                                        ],
                                                        "thumbnailRenderer": [
                                                            "musicThumbnailRenderer": [
                                                                "thumbnail": [
                                                                    "thumbnails": [
                                                                        ["url": "https://lh3.googleusercontent.com/deluxe=w544-h544", "width": 544, "height": 544]
                                                                    ]
                                                                ]
                                                            ]
                                                        ],
                                                    ]
                                                ]],
                                            ]
                                        ],
                                    ]
                                ]
                            ]
                        ]
                    ]]
                ]
            ],
        ]

        let page = InnerTubeParser.parseBrowsePage(json)
        #expect(page.title == "Reference Artist")
        #expect(page.headerThumbnailURL?.absoluteString.contains("artist-large") == true)
        #expect(page.shelves.count >= 1)
        let otherVersions = page.shelves.first { $0.title == "Other versions" }
        #expect(otherVersions != nil)
        if let firstItem = otherVersions?.items.first, case .collection(let col) = firstItem {
            #expect(col.browseId == "MPREb_deluxe01")
            #expect(col.title == "Deluxe Edition")
        } else {
            Issue.record("Expected Deluxe Edition collection in Other versions shelf")
        }

        // Two-column album/playlist layout must extract the header artwork from
        // musicResponsiveHeaderRenderer rather than grabbing a track thumbnail.
        let twoColJson: [String: Any] = [
            "contents": [
                "twoColumnBrowseResultsRenderer": [
                    "tabs": [[
                        "tabRenderer": [
                            "content": [
                                "sectionListRenderer": [
                                    "contents": [[
                                        "musicResponsiveHeaderRenderer": [
                                            "title": ["runs": [["text": "Two-Column Album"]]],
                                            "thumbnail": [
                                                "musicThumbnailRenderer": [
                                                    "thumbnail": [
                                                        "thumbnails": [
                                                            ["url": "https://lh3.googleusercontent.com/album-cover=w1200-h1200", "width": 1200, "height": 1200]
                                                        ]
                                                    ]
                                                ]
                                            ],
                                        ]
                                    ]]
                                ]
                            ]
                        ]
                    ]]
                ]
            ]
        ]
        let twoColPage = InnerTubeParser.parseBrowsePage(twoColJson)
        #expect(twoColPage.headerThumbnailURL?.absoluteString.contains("album-cover") == true)
    }

    @Test("OnlineMusicStore collects unique MPREb releases and deduplicates/backfills discography tracks")
    func artistDiscographyMergeAndBackfill() throws {
        let releaseThumb = try #require(URL(string: "https://lh3.googleusercontent.com/album-art=w544-h544"))
        let albumA = BrowseCollection(
            browseId: "MPREb_albumA",
            title: "Debut Album",
            subtitle: "2022",
            thumbnailURL: releaseThumb,
            kind: .album
        )
        let duplicateAlbumA = BrowseCollection(
            browseId: "MPREb_albumA",
            title: "Debut Album",
            subtitle: "2022",
            thumbnailURL: releaseThumb,
            kind: .album
        )
        let playlistIgnored = BrowseCollection(
            browseId: "VLPL_notARelease",
            title: "Artist Mix",
            subtitle: "",
            thumbnailURL: nil,
            kind: .playlist
        )
        let shelves = [
            BrowseShelf(title: "Albums", items: [.collection(albumA), .collection(duplicateAlbumA), .collection(playlistIgnored)])
        ]
        let releases = OnlineMusicStore.collectArtistReleases(from: shelves)
        #expect(releases.count == 1)
        #expect(releases.first?.browseId == "MPREb_albumA")

        let baseSong = Song(videoId: "vid_1", title: "Hit Single", artist: "Artist")
        let releaseTracks = [
            Song(videoId: "vid_1", title: "Hit Single", artist: "Artist"),
            Song(videoId: "vid_2", title: "Deep Cut", artist: "Artist", thumbnailURL: nil),
        ]
        let merged = OnlineMusicStore.mergeDiscographyTracks(
            baseSongs: [baseSong],
            releases: releases,
            tracksByReleaseId: ["MPREb_albumA": releaseTracks]
        )
        #expect(merged.map(\.videoId as (Song) -> String) == ["vid_1", "vid_2"])
        #expect(merged[1].thumbnailURL == releaseThumb)
        #expect(merged[1].albumName == "Debut Album")
    }

    // MARK: - PlaylistLinkImporter Error & Cancellation Propagation

    @Test("PlaylistLinkImporter.matchTrackWith propagates network failures and CancellationError instead of returning nil")
    func playlistLinkImporterPropagatesErrors() async {
        let track = PlaylistImportTrack(title: "Bohemian Rhapsody", artist: "Queen", durationMs: 354_000)

        struct TransientError: Error {}
        do {
            _ = try await PlaylistLinkImporter.matchTrackWith(track) { _ in
                throw TransientError()
            }
            Issue.record("Expected TransientError to be propagated")
        } catch is TransientError {
            // Expected
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        do {
            _ = try await PlaylistLinkImporter.matchTrackWith(track) { _ in
                throw CancellationError()
            }
            Issue.record("Expected CancellationError to be propagated")
        } catch is CancellationError {
            // Expected
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }
}
