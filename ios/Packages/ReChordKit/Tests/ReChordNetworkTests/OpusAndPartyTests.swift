// ReChordNetworkTests — Unit tests for Opus-first StreamResolver candidate ranking
// and ListenTogetherStore validation, room code generation, capacity clamping, and privacy invariants.

import Foundation
import Testing
@testable import ReChordNetwork

@Suite("Opus Stream Ranking & Listen Together Store")
struct OpusAndPartyTests {

    @Test("StreamResolver ranks Opus (itag 251 / 774) strictly ahead of AAC when preferOpus is true")
    func opusRankedAheadOfAAC() {
        let formats: [[String: Any]] = [
            [
                "itag": 141,
                "url": "https://example.com/aac256",
                "mimeType": "audio/mp4; codecs=\"mp4a.40.2\"",
                "bitrate": 256_000,
                "audioSampleRate": "44100",
            ],
            [
                "itag": 251,
                "url": "https://example.com/opus160",
                "mimeType": "audio/webm; codecs=\"opus\"",
                "bitrate": 160_000,
                "audioSampleRate": "48000",
            ],
            [
                "itag": 774,
                "url": "https://example.com/mp4opus256",
                "mimeType": "audio/mp4; codecs=\"opus\"",
                "bitrate": 256_000,
                "audioSampleRate": "48000",
            ],
        ]

        let opusPreferred = StreamResolver.selectBestAudioCandidates(
            from: formats,
            maxKbps: 320,
            preferOpus: true
        )
        #expect(opusPreferred.count == 3)
        #expect(opusPreferred[0].isOpus == true)
        #expect(opusPreferred[0].codecName == "OPUS")
        #expect(opusPreferred[1].isOpus == true)
        #expect(opusPreferred[2].isOpus == false)
        #expect(opusPreferred[2].codecName == "AAC")

        // When WebM/Opus (160k) competes against AAC (256k), Opus still wins when preferOpus == true
        let webmVsAAC = StreamResolver.selectBestAudioCandidates(
            from: [formats[0], formats[1]],
            maxKbps: 320,
            preferOpus: true
        )
        #expect(webmVsAAC.first?.codecName == "OPUS")
        #expect(webmVsAAC.first?.mimeType.contains("webm") == true)

        // When preferOpus == false (MP4/AAC fallback), AAC is chosen and WebM is excluded
        let aacFallback = StreamResolver.selectBestAudioCandidates(
            from: formats,
            maxKbps: 320,
            preferOpus: false
        )
        #expect(aacFallback.first?.codecName == "AAC")
        #expect(aacFallback.first?.isOpus == false)
    }

    @Test("ListenTogetherStore validates URLs and normalizes https -> wss")
    @MainActor
    func listenTogetherURLValidation() {
        switch ListenTogetherStore.validateServerURL("https://party.example.com") {
        case .valid(let url):
            #expect(url.scheme == "wss")
            #expect(url.host == "party.example.com")
        case .invalid(let reason):
            Issue.record("Expected valid URL, got error: \(reason)")
        }

        if case .valid = ListenTogetherStore.validateServerURL("https://party.example.com?token=1") {
            Issue.record("URLs with query parameters should be rejected")
        }
        if case .valid = ListenTogetherStore.validateServerURL("not a url") {
            Issue.record("URLs with whitespace should be rejected")
        }
        if case .valid = ListenTogetherStore.validateServerURL("ftp://party.example.com") {
            Issue.record("Unsupported schemes should be rejected")
        }
        if case .valid = ListenTogetherStore.validateServerURL("ws://party.example.com") {
            Issue.record("Cleartext ws:// on public hosts should be rejected")
        }
        if case .valid = ListenTogetherStore.validateServerURL("http://party.example.com") {
            Issue.record("Cleartext http:// on public hosts should be rejected")
        }
        if case .valid = ListenTogetherStore.validateServerURL("https://user:pass@party.example.com") {
            Issue.record("URLs with embedded credentials should be rejected")
        }
        if case .valid = ListenTogetherStore.validateServerURL("http://169.254.169.254") {
            Issue.record("Link-local metadata addresses should be rejected")
        }
        switch ListenTogetherStore.validateServerURL("http://192.168.1.50:8080") {
        case .valid(let url):
            #expect(url.scheme == "ws")
            #expect(url.host == "192.168.1.50")
            #expect(url.port == 8080)
        case .invalid(let reason):
            Issue.record("Local LAN http:// server should be allowed, got: \(reason)")
        }
        switch ListenTogetherStore.validateServerURL("ws://localhost:8080") {
        case .valid(let url):
            #expect(url.scheme == "ws")
            #expect(url.host == "localhost")
        case .invalid(let reason):
            Issue.record("Localhost ws:// server should be allowed, got: \(reason)")
        }
    }

    @Test("ListenTogetherStore room code generation omits ambiguous characters")
    @MainActor
    func roomCodeGeneration() {
        let forbidden = Set(["0", "O", "1", "I", "L"])
        let expectedLen = ListenTogetherStore.codeLength
        for _ in 0..<50 {
            let code = ListenTogetherStore.generateRoomCode()
            #expect(code.count == expectedLen)
            #expect(code == code.uppercased())
            for ch in code {
                #expect(!forbidden.contains(String(ch)))
            }
        }
    }

    @Test("ListenTogetherStore keeps default server private in customServerURL and invite links")
    @MainActor
    func defaultServerPrivacyAndCapacity() {
        let suiteName = "rechord.test.party.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = ListenTogetherStore(defaults: defaults)
        #expect(store.customServerURL.isEmpty)
        #expect(store.inviteLink(for: "abc234") == "rechord://party/ABC234")

        store.customServerURL = "https://party.example.com"
        #expect(store.inviteLink(for: "abc234").contains("rechord://party/ABC234?server="))

        store.setCapacity(99)
        #expect(store.maxMembers == 10)
        store.setCapacity(1)
        #expect(store.maxMembers == 2)
    }
}
