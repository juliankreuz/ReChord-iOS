// ReChordNetworkTests — Unit tests for v1.32.4 network parity:
// AddonClient 429 Retry-After parsing, share-link normalization, bulk import fragment preservation,
// and PlaylistLinkImporter SONGS -> VIDEOS fallback gating.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Testing
@testable import ReChordCore
@testable import ReChordNetwork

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

        // Bulk parser preserves #<encoded> share fragments while stripping regular # comments
        let bulkText = """
        # Comment line to ignore
        \(fragmentLink)
        \(shareLink)
        https://plain.example.com # trailing comment
        """
        let parsed = OnlineMusicStore.parseBulkAddonURLs(bulkText)
        #expect(parsed.count == 3)
        #expect(parsed[0] == fragmentLink)
        #expect(parsed[1] == shareLink)
        #expect(parsed[2] == "https://plain.example.com")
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
