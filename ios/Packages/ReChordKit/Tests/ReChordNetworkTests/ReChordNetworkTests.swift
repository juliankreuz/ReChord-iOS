import CommonCrypto
import Foundation
import Testing
@testable import ReChordCore
@testable import ReChordNetwork

@Suite("ReChordNetwork InnerTube, JioSaavn, Add-ons & JavaScriptCore Sandbox")
struct ReChordNetworkTests {

    @Test("InnerTube SAPISIDHASH produces deterministic SHA-1 authorization header")
    func sapisidHashDeterministic() {
        let cookie = "PREF=tz=UTC; SAPISID=test_sapisid_12345; SID=abc"
        #expect(InnerTubeClient.extractSAPISID(fromCookie: cookie) == "test_sapisid_12345")

        let header = InnerTubeClient.sapisidHash(
            sapisid: "test_sapisid_12345",
            origin: "https://music.youtube.com",
            timestampSeconds: 1_700_000_000
        )
        #expect(header.hasPrefix("SAPISIDHASH 1700000000_"))
        #expect(header.count == "SAPISIDHASH 1700000000_".count + 40)
    }

    @Test("PlayerClientProfile infers minting client headers and chunk range from googlevideo URL")
    func playerClientInference() throws {
        let vrURL = try #require(URL(string: "https://rr1---sn.googlevideo.com/videoplayback?c=ANDROID_VR&cver=1.65.10"))
        let vrProfile = PlayerClientProfile.forStreamURL(vrURL)
        #expect(vrProfile.clientName == "ANDROID_VR")
        #expect(vrProfile.origin == nil)
        #expect(PlayerClientProfile.rangeBytesFor(vrURL) == 512 * 1024)

        let webURL = try #require(URL(string: "https://rr2---sn.googlevideo.com/videoplayback?c=WEB_REMIX&cver=1.20260707.12.00"))
        let webProfile = PlayerClientProfile.forStreamURL(webURL)
        #expect(webProfile.clientName == "WEB_REMIX")
        #expect(webProfile.mediaHeaders()["Origin"] == "https://music.youtube.com")
        #expect(PlayerClientProfile.rangeBytesFor(webURL) == 1024 * 1024)

        let visionURL = try #require(URL(string: "https://rr3---sn.googlevideo.com/videoplayback?c=VISIONOS&cver=0.1"))
        let visionProfile = PlayerClientProfile.forStreamURL(visionURL)
        #expect(visionProfile.clientName == "VISIONOS")
        #expect(StreamResolver.probeRangeHeader(contentLength: 4_200_000) == "bytes=1048576-1064959")
        #expect(StreamResolver.probeRangeHeader(contentLength: 500_000) == "bytes=0-16383")
    }

    @Test("StreamResolver detects video variants in HLS master playlists")
    func hlsMasterPlaylistVideoDetection() {
        let videoMaster = """
        #EXTM3U
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="audio",NAME="English",URI="audio.m3u8"
        #EXT-X-STREAM-INF:BANDWIDTH=2400000,RESOLUTION=1280x720,CODECS="avc1.64001f,mp4a.40.2",AUDIO="audio"
        video_720p.m3u8
        """
        #expect(StreamResolver.hlsManifestHasVideo(videoMaster))

        let audioOnlyMaster = """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=128000,CODECS="mp4a.40.2"
        audio_128k.m3u8
        """
        #expect(!StreamResolver.hlsManifestHasVideo(audioOnlyMaster))
    }

    @Test("InnerTubeParser parses musicResponsiveListItemRenderer songs and durations")
    func innerTubeParserExtractsSongs() {
        let mockPayload: [String: Any] = [
            "contents": [
                "musicShelfRenderer": [
                    "title": ["runs": [["text": "Top Songs"]]],
                    "contents": [
                        [
                            "musicResponsiveListItemRenderer": [
                                "playlistItemData": ["videoId": "dQw4w9WgXcQ"],
                                "flexColumns": [
                                    [
                                        "musicResponsiveListItemFlexColumnRenderer": [
                                            "text": ["runs": [["text": "Never Gonna Give You Up"]]]
                                        ]
                                    ],
                                    [
                                        "musicResponsiveListItemFlexColumnRenderer": [
                                            "text": ["runs": [["text": "Song • Rick Astley • 3:33"]]]
                                        ]
                                    ],
                                ],
                            ]
                        ]
                    ],
                ]
            ]
        ]

        let page = InnerTubeParser.parseBrowsePage(mockPayload)
        #expect(page.shelves.count == 1)
        #expect(page.shelves[0].title == "Top Songs")
        if case .song(let song) = page.shelves[0].items.first {
            #expect(song.videoId == "dQw4w9WgXcQ")
            #expect(song.title == "Never Gonna Give You Up")
            #expect(song.artist == "Rick Astley")
            #expect(song.durationSeconds == 213)
        } else {
            Issue.record("Expected parsed song item")
        }
    }

    @Test("InnerTubeParser parses musicCardShelfRenderer and itemSectionRenderer YouTube Music search results")
    func innerTubeParserExtractsSearchCardAndItemSections() {
        let mockSearchPayload: [String: Any] = [
            "contents": [
                "tabbedSearchResultsRenderer": [
                    "tabs": [
                        [
                            "tabRenderer": [
                                "content": [
                                    "sectionListRenderer": [
                                        "contents": [
                                            [
                                                "musicCardShelfRenderer": [
                                                    "header": [
                                                        "musicCardShelfHeaderBasicRenderer": [
                                                            "title": ["runs": [["text": "Top result"]]]
                                                        ]
                                                    ],
                                                    "title": ["runs": [["text": "Perfect"]]],
                                                    "subtitle": ["runs": [["text": "Video • Ed Sheeran • 4.2B views • 4:42"]]],
                                                    "onTap": ["watchEndpoint": ["videoId": "2Vv-BfVoq4g"]],
                                                ]
                                            ],
                                            [
                                                "itemSectionRenderer": [
                                                    "contents": [
                                                        [
                                                            "musicResponsiveListItemRenderer": [
                                                                "flexColumns": [
                                                                    [
                                                                        "musicResponsiveListItemFlexColumnRenderer": [
                                                                            "text": [
                                                                                "runs": [
                                                                                    [
                                                                                        "text": "Perfect",
                                                                                        "navigationEndpoint": [
                                                                                            "watchEndpoint": ["videoId": "ORrFJ63nlcA"]
                                                                                        ]
                                                                                    ]
                                                                                ]
                                                                            ]
                                                                        ]
                                                                    ],
                                                                    [
                                                                        "musicResponsiveListItemFlexColumnRenderer": [
                                                                            "text": ["runs": [["text": "Ed Sheeran • ÷ (Deluxe) • 4:24"]]]
                                                                        ]
                                                                    ],
                                                                ]
                                                            ]
                                                        ]
                                                    ]
                                                ]
                                            ],
                                            [
                                                "itemSectionRenderer": [
                                                    "contents": [
                                                        [
                                                            "musicResponsiveListItemRenderer": [
                                                                "playlistItemData": ["videoId": "ah4jxqEUekI"],
                                                                "flexColumns": [
                                                                    [
                                                                        "musicResponsiveListItemFlexColumnRenderer": [
                                                                            "text": ["runs": [["text": "Shape of You"]]]
                                                                        ]
                                                                    ],
                                                                    [
                                                                        "musicResponsiveListItemFlexColumnRenderer": [
                                                                            "text": ["runs": [["text": "Song • Ed Sheeran • 3:54"]]]
                                                                        ]
                                                                    ],
                                                                ]
                                                            ]
                                                        ]
                                                    ]
                                                ]
                                            ],
                                        ]
                                    ]
                                ]
                            ]
                        ]
                    ]
                ]
            ]
        ]

        let page = InnerTubeParser.parseBrowsePage(mockSearchPayload)
        #expect(page.shelves.count == 2)
        #expect(page.shelves[0].title == "Top result")
        #expect(page.shelves[1].title == "Results")

        let allSongs: [Song] = page.shelves.flatMap { shelf in
            shelf.items.compactMap { item in
                if case .song(let s) = item { return s }
                return nil
            }
        }
        #expect(allSongs.count == 3)
        #expect(allSongs[0].videoId == "2Vv-BfVoq4g")
        #expect(allSongs[0].artist == "Ed Sheeran")
        #expect(allSongs[0].durationSeconds == 282)
        #expect(allSongs[1].videoId == "ORrFJ63nlcA")
        #expect(allSongs[1].albumName == "÷ (Deluxe)")
        #expect(allSongs[1].durationSeconds == 264)
        #expect(allSongs[2].videoId == "ah4jxqEUekI")
    }

    @Test("JioSaavn DES/ECB decryption and 320kbps rendition rewrite preserve query parameters")
    func jioSaavnCryptoAndRendition() throws {
        let plain = "https://aac.saavncdn.com/123/track_96.mp4?token=xyz123"
        let keyBytes = Array("38346591".utf8)
        let plainData = Data(plain.utf8)
        var cipherBytes = [UInt8](repeating: 0, count: plainData.count + kCCBlockSizeDES)
        var cipherLen = 0

        let status = plainData.withUnsafeBytes { ptr in
            CCCrypt(
                CCOperation(kCCEncrypt),
                CCAlgorithm(kCCAlgorithmDES),
                CCOptions(kCCOptionECBMode | kCCOptionPKCS7Padding),
                keyBytes,
                kCCKeySizeDES,
                nil,
                ptr.baseAddress,
                plainData.count,
                &cipherBytes,
                cipherBytes.count,
                &cipherLen
            )
        }
        #expect(status == kCCSuccess)
        let encryptedB64 = Data(cipherBytes.prefix(cipherLen)).base64EncodedString()

        let decrypted = JioSaavnClient.decryptMediaURL(encryptedB64)
        #expect(decrypted == plain)

        let upgraded = JioSaavnClient.selectBestStream(decryptedURL: plain, supports320: true)
        #expect(upgraded?.kbps == 320)
        #expect(upgraded?.url.absoluteString == "https://aac.saavncdn.com/123/track_320.mp4?token=xyz123")

        let honest96 = JioSaavnClient.selectBestStream(decryptedURL: plain, supports320: false)
        #expect(honest96?.kbps == 96)
        #expect(honest96?.url.absoluteString == plain)
    }

    @Test("AddonClient normalizes base URLs and validates playable manifests")
    func addonBaseURLAndManifest() throws {
        #expect(AddonClient.normalizeBaseURL("https://addon.example.com/manifest.json/") == "https://addon.example.com")
        let manifest = AddonManifest(id: "lossless-demo", name: "Demo", resources: ["search", "stream"])
        #expect(manifest.isPlayable)
        let incomplete = AddonManifest(id: "search-only", resources: ["search"])
        #expect(!incomplete.isPlayable)
    }

    @Test("Bulk add-on import parses lines, skips comments/duplicates, preserves order, handles partial failures, and enforces cap")
    @MainActor
    func bulkAddonImportSemanticsAndPriorityPersistence() async {
        let suiteName = "rechord.addons.bulk.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let parsed = OnlineMusicStore.parseBulkAddonURLs("""
        # Comment line should be ignored

          https://alpha.example.com/manifest.json  
        https://beta.example.com/
        # Another comment
        """)
        #expect(parsed == ["https://alpha.example.com/manifest.json", "https://beta.example.com/"])

        let store = OnlineMusicStore(defaults: defaults)
        store.upsertAddon(AddonConfig(id: "existing", name: "Existing", baseURL: "https://existing.example.com"))

        var progressCalls: [(Int, Int)] = []
        let batchInput = """
        # Installed already (case-insensitive duplicate)
        HTTPS://EXISTING.EXAMPLE.COM/manifest.json
        https://first.example.com/manifest.json
        https://first.example.com/
        ftp://bad-scheme.example.com
        https://unreachable.example.com
        https://second.example.com
        """

        enum MockError: LocalizedError {
            case offline
            var errorDescription: String? { "Unreachable host" }
        }

        let result = await store.bulkImportAddons(
            rawText: batchInput,
            identifier: { normalizedURL in
                if normalizedURL.contains("unreachable") {
                    throw MockError.offline
                }
                let host = URL(string: normalizedURL)?.host ?? normalizedURL
                return AddonConfig(id: host, name: host, baseURL: normalizedURL)
            },
            onProgress: { cur, total in
                progressCalls.append((cur, total))
            }
        )

        #expect(progressCalls.count == 6)
        #expect(result.added == 2)
        #expect(result.skippedDuplicates == 2)
        #expect(result.failures.count == 2)
        #expect(result.failures[0].hasPrefix("Line 4:"))
        #expect(result.failures[1] == "Line 5: Unreachable host")
        #expect(result.summaryLine == "Added 2 · Skipped 2 duplicates · 2 failed")

        // Verify exact priority order preserved: existing, first, second
        #expect(store.addons.map(\.id) == ["existing", "first.example.com", "second.example.com"])

        // Test reorder, enable toggle, and preferred quality persistence
        store.moveAddon(fromIndex: 2, toIndex: 0)
        store.setAddonEnabled(id: "first.example.com", enabled: false)
        store.setAddonPreferredQuality(id: "second.example.com", quality: "hires")

        let reloaded = OnlineMusicStore(defaults: defaults)
        #expect(reloaded.addons.map(\.id) == ["second.example.com", "existing", "first.example.com"])
        #expect(reloaded.addons[0].preferredQuality == "hires")
        #expect(reloaded.addons[2].enabled == false)

        // Verify 50-URL cap enforcement
        let overCap = (1...51).map { "https://addon\($0).example.com" }.joined(separator: "\n")
        let capResult = await store.bulkImportAddons(rawText: overCap)
        #expect(capResult.added == 0)
        #expect(capResult.failures.count == 1)
        #expect(capResult.failures[0].contains("50"))
    }

    @Test("JavaScriptModuleRuntime executes sandboxed JS modules via JavaScriptCore and blocks SSRF")
    func javaScriptCoreModuleAndSSRF() async throws {
        let publicURL = try #require(URL(string: "https://api.example.com/search"))
        let metadataURL = try #require(URL(string: "http://169.254.169.254/latest/meta-data/"))
        let loopbackURL = try #require(URL(string: "http://127.0.0.1:8080/admin"))

        #expect(ModuleSandboxPolicy.isAllowedURL(publicURL, allowPrivateLAN: false))
        #expect(!ModuleSandboxPolicy.isAllowedURL(metadataURL, allowPrivateLAN: true))
        #expect(!ModuleSandboxPolicy.isAllowedURL(loopbackURL, allowPrivateLAN: false))
        #expect(ModuleSandboxPolicy.isAllowedURL(loopbackURL, allowPrivateLAN: true))

        let runtime = JavaScriptModuleRuntime()
        let script = """
        function searchTracks(query) {
            return [{ id: "m1", title: "Found: " + query, artist: "JS Artist" }];
        }
        """
        try await runtime.loadModule(moduleId: "unit-test-mod", sourceCode: script)
        #expect(await runtime.isLoaded(moduleId: "unit-test-mod"))

        let jsonOut = try await runtime.callExport(
            moduleId: "unit-test-mod",
            functionName: "searchTracks",
            arguments: ["Daft Punk"]
        )
        #expect(jsonOut.contains("Found: Daft Punk"))
    }

    @Test("InnerTubeClient generates authentic iOS/iPadOS Mobile Safari User-Agent without desktop Chrome spoofing")
    func mobileSafariUserAgentFormat() {
        let iphoneUA = InnerTubeClient.mobileSafariUserAgent(systemVersion: "18.5", isPad: false)
        #expect(iphoneUA.contains("iPhone; CPU iPhone OS 18_5 like Mac OS X"))
        #expect(iphoneUA.contains("Version/18.5 Mobile/15E148 Safari/604.1"))
        #expect(!iphoneUA.contains("Windows"))
        #expect(!iphoneUA.contains("Chrome/"))

        let ipadUA = InnerTubeClient.mobileSafariUserAgent(systemVersion: "26.0.1", isPad: true)
        #expect(ipadUA.contains("iPad; CPU OS 26_0 like Mac OS X"))
        #expect(ipadUA.contains("Version/26.0 Mobile/15E148 Safari/604.1"))
        #expect(!ipadUA.contains("Windows"))
        #expect(!ipadUA.contains("Chrome/"))

        let fallbackUA = InnerTubeClient.mobileSafariUserAgent(systemVersion: "", isPad: false)
        #expect(fallbackUA.contains("Version/18.5 Mobile/15E148 Safari/604.1"))
    }

    @Test("InnerTubeClient stores and clears full YouTubeSessionCredentials including ytcfg metadata")
    func innerTubeSessionCredentialsRoundTrip() async {
        let isolatedKeychain = KeychainStore(service: "com.music.rechord.ios.tests.\(UUID().uuidString)")
        let client = InnerTubeClient(keychain: isolatedKeychain)

        let creds = YouTubeSessionCredentials(
            cookie: "SAPISID=unit_sapisid_99; SID=abc123",
            dataSyncId: "1234567890||",
            pageId: "10987654321",
            authUser: "1",
            visitorData: "Cgt1bml0X3Zpc2l0b3I%3D",
            clientVersion: "1.20260707.12.00"
        )
        await client.setSession(creds)
        #expect(await client.isSignedIn)

        let stored = await client.currentSessionCredentials()
        #expect(stored?.cookie == creds.cookie)
        #expect(stored?.dataSyncId == creds.dataSyncId)
        #expect(stored?.pageId == creds.pageId)
        #expect(stored?.authUser == "1")
        #expect(stored?.visitorData == creds.visitorData)
        #expect(stored?.clientVersion == creds.clientVersion)

        await client.setSession(nil)
        #expect(await !client.isSignedIn)
        #expect(await client.currentSessionCredentials() == nil)
    }
}
