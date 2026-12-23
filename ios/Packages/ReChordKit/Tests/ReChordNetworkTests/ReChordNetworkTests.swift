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
        let inlineSearchOnly = AddonManifest(id: "search-only", resources: ["search"])
        #expect(inlineSearchOnly.isPlayable)
        let implicitResources = AddonManifest(id: "implicit", resources: [])
        #expect(implicitResources.isPlayable)
        let lyricsOnly = AddonManifest(id: "lyrics-only", resources: ["lyrics"])
        #expect(!lyricsOnly.isPlayable)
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

    @Test("ModuleSandboxPolicy blocks CIDR, IPv4-mapped IPv6, non-canonical IPv4, credentials, redirects, and oversized bodies")
    func javaScriptSandboxHardening() throws {
        // Private / loopback / CGNAT / ULA / non-canonical IPv4 / credentials must be blocked by default
        let blockedByDefault = [
            "https://127.0.0.2/admin",
            "https://0.0.0.0/",
            "https://0.1.2.3/",
            "https://10.0.0.1/",
            "https://172.16.0.1/",
            "https://172.31.255.254/",
            "https://192.168.1.1/",
            "https://100.64.0.1/",
            "https://[fc00::1]/",
            "https://[fd12:3456::1]/",
            "https://[::1]/",
            "https://[::]/",
            "https://[::ffff:127.0.0.1]/",
            "https://[::ffff:10.0.0.1]/",
            "https://localhost./",
            "https://nas.local./",
            "https://nas/",
            "https://2130706433/",
            "https://0x7f000001/",
            "https://0177.0.0.1/",
            "https://127.1/",
            "https://user:pass@api.example.com/",
        ]
        for raw in blockedByDefault {
            let url = try #require(URL(string: raw), "Invalid test URL: \(raw)")
            #expect(!ModuleSandboxPolicy.isAllowedURL(url, allowPrivateLAN: false), "Expected blocked: \(raw)")
        }

        // Link-local metadata & multicast must remain blocked even when allowPrivateLAN == true
        let alwaysBlocked = [
            "http://169.254.169.254/latest/meta-data/",
            "http://2852039166/latest/meta-data/",
            "http://[::ffff:169.254.169.254]/",
            "http://[fe80::1]/",
            "http://[febf::1]/",
            "http://224.0.0.1/",
            "https://user:pass@192.168.1.5/",
        ]
        for raw in alwaysBlocked {
            let url = try #require(URL(string: raw), "Invalid test URL: \(raw)")
            #expect(!ModuleSandboxPolicy.isAllowedURL(url, allowPrivateLAN: true), "Expected always blocked: \(raw)")
        }

        // Legitimate private LAN hosts work when explicitly enabled
        let allowedOnLAN = [
            "http://192.168.1.10:4533/rest/ping",
            "http://100.64.0.5:8080/api",
            "http://[fd00::1]:8080/api",
            "http://127.0.0.1:8080/api",
        ]
        for raw in allowedOnLAN {
            let url = try #require(URL(string: raw), "Invalid test URL: \(raw)")
            #expect(ModuleSandboxPolicy.isAllowedURL(url, allowPrivateLAN: true), "Expected allowed on LAN: \(raw)")
        }

        // Redirect & streaming byte-limit tests via ephemeral URLProtocol (zero external network)
        final class SandboxStubURLProtocol: URLProtocol {
            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

            override func startLoading() {
                guard let url = request.url else {
                    client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                    return
                }
                switch url.path {
                case "/redirect-to-metadata":
                    let resp = HTTPURLResponse(
                        url: url,
                        statusCode: 302,
                        httpVersion: "HTTP/1.1",
                        headerFields: ["Location": "http://169.254.169.254/latest/meta-data/"]
                    )!
                    let nextReq = URLRequest(url: URL(string: "http://169.254.169.254/latest/meta-data/")!)
                    client?.urlProtocol(self, wasRedirectedTo: nextReq, redirectResponse: resp)
                case "/oversize":
                    let resp = HTTPURLResponse(
                        url: url,
                        statusCode: 200,
                        httpVersion: "HTTP/1.1",
                        headerFields: nil
                    )!
                    client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                    let chunk = Data(repeating: 0x41, count: 600)
                    client?.urlProtocol(self, didLoad: chunk)
                    client?.urlProtocol(self, didLoad: chunk)
                    client?.urlProtocolDidFinishLoading(self)
                default:
                    let resp = HTTPURLResponse(
                        url: url,
                        statusCode: 200,
                        httpVersion: "HTTP/1.1",
                        headerFields: nil
                    )!
                    client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocol(self, didLoad: Data("hello-sandbox".utf8))
                    client?.urlProtocolDidFinishLoading(self)
                }
            }

            override func stopLoading() {}
        }

        let makeConfig: () -> URLSessionConfiguration = {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.protocolClasses = [SandboxStubURLProtocol.self]
            return cfg
        }

        // 1. Forbidden redirect is blocked
        let redirectURL = try #require(URL(string: "https://public.example.com/redirect-to-metadata"))
        let redirectJSON = JavaScriptModuleRuntime.boundedSyncFetch(
            url: redirectURL,
            allowPrivateLAN: false,
            maxBytes: 1024,
            sessionConfiguration: makeConfig(),
            resolveDNS: false
        )
        #expect(redirectJSON.contains("\"ok\":false"))
        #expect(redirectJSON.contains("Blocked redirect"))

        // 2. Oversized streaming response is cancelled mid-transfer
        let oversizeURL = try #require(URL(string: "https://public.example.com/oversize"))
        let oversizeJSON = JavaScriptModuleRuntime.boundedSyncFetch(
            url: oversizeURL,
            allowPrivateLAN: false,
            maxBytes: 1024,
            sessionConfiguration: makeConfig(),
            resolveDNS: false
        )
        #expect(oversizeJSON.contains("\"ok\":false"))
        #expect(oversizeJSON.contains("size limit"))

        // 3. Bounded normal response succeeds
        let okURL = try #require(URL(string: "https://public.example.com/ok"))
        let okJSON = JavaScriptModuleRuntime.boundedSyncFetch(
            url: okURL,
            allowPrivateLAN: false,
            maxBytes: 1024,
            sessionConfiguration: makeConfig(),
            resolveDNS: false
        )
        #expect(okJSON.contains("\"ok\":true"))
        #expect(okJSON.contains("hello-sandbox"))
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

    @Test("InnerTubeClient normalizes DATASYNC_ID, self-heals legacy Keychain metadata on relaunch, and clears cleanly")
    func innerTubeSessionCredentialsRoundTrip() async {
        let isolatedKeychain = KeychainStore(service: "com.music.rechord.ios.tests.\(UUID().uuidString)")
        let client = InnerTubeClient(keychain: isolatedKeychain)

        // Android DataSyncId.kt parity: strip trailing "||", prefer suffix after "||" when delegated.
        #expect(InnerTubeClient.normalizeDataSyncId("1234567890||") == "1234567890")
        #expect(InnerTubeClient.normalizeDataSyncId("1234567890||9876543210") == "9876543210")
        #expect(InnerTubeClient.normalizeDataSyncId("plain_sync_id") == "plain_sync_id")
        #expect(InnerTubeClient.normalizeDataSyncId("||") == nil)
        #expect(InnerTubeClient.normalizeDataSyncId("   ") == nil)

        // When pageId is present, dataSyncId prefers pageId; otherwise normalized DATASYNC_ID.
        let delegatedCreds = YouTubeSessionCredentials(
            cookie: "SAPISID=unit_sapisid_99; SID=abc123",
            dataSyncId: "1234567890||",
            pageId: "10987654321",
            authUser: "1",
            visitorData: "Cgt1bml0X3Zpc2l0b3I%3D",
            clientVersion: "1.20260707.12.00",
            loggedIn: true
        )
        await client.setSession(delegatedCreds)
        #expect(await client.isSignedIn)

        let stored = await client.currentSessionCredentials()
        #expect(stored?.cookie == delegatedCreds.cookie)
        #expect(stored?.dataSyncId == "10987654321")
        #expect(stored?.pageId == "10987654321")
        #expect(stored?.authUser == "1")
        #expect(stored?.visitorData == delegatedCreds.visitorData)
        #expect(stored?.clientVersion == delegatedCreds.clientVersion)

        // Simulate legacy relaunch with raw un-normalized `"1234567890||"` in Keychain.
        let legacyJSON = #"{"dataSyncId":"1234567890||","pageId":null,"authUser":"0","visitorData":"CgTest","clientVersion":"1.20260707.12.00"}"#
        try? isolatedKeychain.setString(legacyJSON, forAccount: "rechord.ytm.sessionMetadata")
        let relaunched = InnerTubeClient(keychain: isolatedKeychain)
        let migrated = await relaunched.currentSessionCredentials()
        #expect(migrated?.dataSyncId == "1234567890")

        await relaunched.setSession(nil)
        #expect(await !relaunched.isSignedIn)
        #expect(await relaunched.currentSessionCredentials() == nil)
    }

    @Test("InnerTubeClient filters cookies strictly to music.youtube.com and parses live session shell")
    func cookieScopingAndShellParsing() throws {
        let googleCookie = try #require(HTTPCookie(properties: [
            .domain: ".google.com",
            .path: "/",
            .name: "SAPISID",
            .value: "wrong_google_sapisid",
        ]))
        let ytRootCookie = try #require(HTTPCookie(properties: [
            .domain: ".youtube.com",
            .path: "/",
            .name: "SAPISID",
            .value: "correct_yt_sapisid",
        ]))
        let musicOverrideCookie = try #require(HTTPCookie(properties: [
            .domain: "music.youtube.com",
            .path: "/",
            .name: "PREF",
            .value: "music_pref",
        ]))
        let ytPrefCookie = try #require(HTTPCookie(properties: [
            .domain: ".youtube.com",
            .path: "/",
            .name: "PREF",
            .value: "root_pref",
        ]))

        let header = InnerTubeClient.filterYouTubeMusicCookies([
            googleCookie, ytPrefCookie, ytRootCookie, musicOverrideCookie,
        ])
        #expect(InnerTubeClient.extractSAPISID(fromCookie: header) == "correct_yt_sapisid")
        #expect(!header.contains("wrong_google_sapisid"))
        #expect(header.contains("PREF=music_pref"))
        #expect(!header.contains("PREF=root_pref"))

        let signedInHTML = #"""
        ytcfg.set({"LOGGED_IN":true,"DATASYNC_ID":"100200300||","SESSION_INDEX":"0","VISITOR_DATA":"CgtSession123","INNERTUBE_CLIENT_VERSION":"1.20260801.01.00"});
        """#
        let shell = InnerTubeClient.parseSessionShell(html: signedInHTML)
        #expect(shell.loggedIn)
        #expect(shell.dataSyncId == "100200300")
        #expect(shell.visitorData == "CgtSession123")
        #expect(shell.clientVersion == "1.20260801.01.00")

        let signedOutHTML = #"""
        ytcfg.set({"LOGGED_IN":false,"DATASYNC_ID":"stale_anon||","INNERTUBE_CLIENT_VERSION":"1.20260801.01.00"});
        """#
        let anonShell = InnerTubeClient.parseSessionShell(html: signedOutHTML)
        #expect(!anonShell.loggedIn)
        #expect(anonShell.dataSyncId == nil)
        #expect(anonShell.pageId == nil)
        #expect(anonShell.clientVersion == "1.20260801.01.00")
    }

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

        let tierHigh = OnlineMusicStore.addonQualityTier(for: .high, dolbyAtmos: false)
        let tierMed = OnlineMusicStore.addonQualityTier(for: .medium, dolbyAtmos: false)
        let tierAtmos = OnlineMusicStore.addonQualityTier(for: .high, dolbyAtmos: true)
        #expect(tierHigh == "HI_RES_LOSSLESS")
        #expect(tierMed == "HIGH")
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
