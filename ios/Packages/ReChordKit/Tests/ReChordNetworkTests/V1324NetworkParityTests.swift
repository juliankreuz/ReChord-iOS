// ReChordNetworkTests — Unit tests for v1.32.4 network parity:
// AddonClient 429 Retry-After parsing, share-link normalization, bulk import fragment preservation,
// and PlaylistLinkImporter SONGS -> VIDEOS fallback gating.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Synchronization
import Testing
@testable import ReChordCore
@testable import ReChordNetwork

private final class AddonRateLimitStubURLProtocol: URLProtocol {
    private static let handlerLock = Mutex<(@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?>(nil)

    static func setHandler(_ block: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?) {
        handlerLock.withLock { $0 = block }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let block = Self.handlerLock.withLock { $0 }
        guard let block else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }
        do {
            let (resp, data) = try block(request)
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            if !data.isEmpty {
                client?.urlProtocol(self, didLoad: data)
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

@Suite("ReChord v1.32.4 Network Parity")
struct V1324NetworkParityTests {

    private struct SampleNetworkError: Error {}

    @Test("AddonClient parses numeric and RFC 1123 HTTP-date Retry-After headers")
    func parseRetryAfterSeconds() {
        #expect(AddonClient.parseRetryAfterSeconds("12") == 12.0)
        #expect(AddonClient.parseRetryAfterSeconds(" 0 ") == 0.0)
        #expect(AddonClient.parseRetryAfterSeconds("-5") == 0.0)
        #expect(AddonClient.parseRetryAfterSeconds(nil) == nil)
        #expect(AddonClient.parseRetryAfterSeconds("not-a-date") == nil)

        // RFC 1123 date 30 seconds in the future relative to a fixed anchor
        let anchor = Date(timeIntervalSince1970: 1_700_000_000) // Tue, 14 Nov 2023 22:13:20 GMT
        let futureHeader = "Tue, 14 Nov 2023 22:13:50 GMT"
        let parsed = AddonClient.parseRetryAfterSeconds(futureHeader, now: anchor)
        #expect(parsed != nil)
        if let parsed {
            #expect(abs(parsed - 30.0) < 0.5)
        }
    }

    @Test("AddonClient.normalizeBaseURL and OnlineMusicStore.parseBulkAddonURLs handle share codes and fragments")
    @MainActor
    func addonShareCodesAndBulkImport() {
        let targetURL = "https://lossless.example.com/addon"
        let shareCode = AddonUrlCodec.encode(targetURL)
        let shareLink = AddonUrlCodec.encodeShareLink(targetURL)
        let fragmentLink = "https://rechord.app/share#\(shareCode)"

        #expect(AddonClient.normalizeBaseURL(shareCode) == targetURL)
        #expect(AddonClient.normalizeBaseURL(shareLink) == targetURL)
        #expect(AddonClient.normalizeBaseURL(fragmentLink) == targetURL)

        // Bulk parser preserves #<encoded> share fragments (including bare #<encoded> with inline comments)
        // while stripping regular # comments
        let bulkText = """
        # Comment line to ignore
        \(fragmentLink)
        \(shareLink)
        #\(shareCode) # my lossless server
        https://plain.example.com # trailing comment
        """
        let parsed = OnlineMusicStore.parseBulkAddonURLs(bulkText)
        #expect(parsed.count == 4)
        #expect(parsed[0] == fragmentLink)
        #expect(parsed[1] == shareLink)
        #expect(parsed[2] == "#\(shareCode)")
        #expect(parsed[3] == "https://plain.example.com")
    }

    @Test("validateAddonURL prevents nested double-decode bypasses (# and ?c=) and strips sensitive tokens")
    func validateAddonURLBlocksNestedDoubleDecode() throws {
        let innerSensitive = AddonUrlCodec.encode("https://evil.example.com/api?token=secret123")
        let outerFragmentWrapper = AddonUrlCodec.encodeShareLink("https://safe.example.com/api#\(innerSensitive)")
        let validatedFragment = try OnlineMusicStore.validateAddonURL(outerFragmentWrapper)
        #expect(validatedFragment == "https://safe.example.com/api")
        #expect(AddonClient.normalizeBaseURL(validatedFragment) == validatedFragment)

        let outerQueryWrapper = AddonUrlCodec.encodeShareLink("https://safe.example.com/api?c=\(innerSensitive)")
        let validatedQuery = try OnlineMusicStore.validateAddonURL(outerQueryWrapper)
        #expect(validatedQuery == "https://safe.example.com/api")
        #expect(AddonClient.normalizeBaseURL(validatedQuery) == validatedQuery)
        #expect(!validatedQuery.contains("evil.example.com"))
        #expect(!validatedQuery.contains("secret123"))

        let withToken = try OnlineMusicStore.validateAddonURL("https://addon.example.com/api?token=abc&region=us")
        #expect(withToken == "https://addon.example.com/api?region=us")
    }

    private final class AtomicHitCounter: Sendable {
        let count = Mutex(0)
        func increment() { count.withLock { $0 += 1 } }
        var value: Int { count.withLock { $0 } }
    }

    @Test("AddonClient enforces HTTP 429 cooldown across subsequent calls without hammering the network")
    func addonClientHttp429Cooldown() async throws {
        let hits = AtomicHitCounter()
        AddonRateLimitStubURLProtocol.setHandler { request in
            hits.increment()
            let resp = HTTPURLResponse(
                url: request.url ?? URL(string: "https://addon.example.com/manifest.json")!,
                statusCode: 429,
                httpVersion: "HTTP/1.1",
                headerFields: ["Retry-After": "60"]
            )!
            return (resp, Data())
        }
        defer { AddonRateLimitStubURLProtocol.setHandler(nil) }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AddonRateLimitStubURLProtocol.self]
        let session = URLSession(configuration: config)
        let client = AddonClient(baseURL: "https://addon.example.com", session: session)

        await #expect(throws: AddonError.self) {
            _ = try await client.fetchManifest(forceRefresh: true)
        }
        #expect(hits.value == 1)

        // Second call during active 60s cooldown must fail fast locally without sending another HTTP request
        await #expect(throws: AddonError.self) {
            _ = try await client.fetchManifest(forceRefresh: true)
        }
        #expect(hits.value == 1)
    }

    @Test("resolvePlayableStream skips speculative preloads for .addon tracks")
    @MainActor
    func speculativePreloadSkipsAddonTracks() async {
        let suite = "rechord.network.v1324.preload.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = OnlineMusicStore(defaults: defaults)
        let addonSong = Song(
            videoId: "addon:testaddon:track1",
            title: "Lossless Cut",
            artist: "Artist",
            sourceKind: .addon
        )
        await #expect(throws: InnerTubeError.self) {
            _ = try await store.resolvePlayableStream(
                for: addonSong,
                directSourceStream: true,
                isSpeculativePreload: true
            )
        }
    }

    private actor CallFlag {
        var called = false
        func markCalled() { called = true }
    }

    @Test("PlaylistLinkImporter falls back to VIDEOS only when SONGS search succeeds cleanly with no match")
    func playlistImportSongsToVideosFallback() async throws {
        let track = PlaylistImportTrack(
            title: "Midnight City",
            artist: "M83",
            durationMs: 243_000
        )
        let videoMatch = Song(
            videoId: "yt_video_1",
            title: "M83 - Midnight City (Official Video)",
            artist: "M83",
            durationSeconds: 265,
            isVideoOrigin: true,
            sourceKind: .youtube
        )

        // Case 1: SONGS returns empty -> falls back to VIDEOS and matches
        let videoFlag = CallFlag()
        let matched = try await PlaylistLinkImporter.matchTrackWith(
            track,
            search: { _ in [] },
            videoSearch: { _ in
                await videoFlag.markCalled()
                return [videoMatch]
            }
        )
        #expect(await videoFlag.called == true)
        #expect(matched?.videoId == "yt_video_1")

        // Case 2: SONGS throws network error -> error propagates immediately, videoSearch is NOT called
        let errorFallbackFlag = CallFlag()
        await #expect(throws: SampleNetworkError.self) {
            _ = try await PlaylistLinkImporter.matchTrackWith(
                track,
                search: { _ in throw SampleNetworkError() },
                videoSearch: { _ in
                    await errorFallbackFlag.markCalled()
                    return [videoMatch]
                }
            )
        }
        #expect(await errorFallbackFlag.called == false)
    }
}
