// ReChordNetworkTests — Deep-link round-trip & Local Only isolation tests.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import ReChordCore
import Testing
@testable import ReChordNetwork

@Suite("Priority 3 — Deep-Link Network Round-Trip & Local Only Isolation")
@MainActor
struct Priority3DeepLinkNetworkTests {

    @Test("ListenTogetherStore.inviteLink round-trips through ReChordDeepLink.parse for default and custom servers")
    func listenTogetherInviteLinkRoundTrip() throws {
        let suiteName = "com.rechord.tests.deeplink.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = ListenTogetherStore(defaults: defaults)

        // Default server link omits ?server=
        let defaultLink = store.inviteLink(for: "ab34cd")
        let defaultURL = try #require(URL(string: defaultLink))
        #expect(ReChordDeepLink.parse(defaultURL) == .party(code: "AB34CD", serverURL: nil))

        // Custom server link encodes ?server= and validates cleanly
        store.customServerURL = "https://party.example.com"
        let customLink = store.inviteLink(for: "xy98zw")
        let customURL = try #require(URL(string: customLink))
        let parsed = ReChordDeepLink.parse(customURL)
        #expect(parsed == .party(code: "XY98ZW", serverURL: "https://party.example.com"))
        if case .party(_, let serverURL) = parsed, let serverURL {
            if case .valid(let validated) = ListenTogetherStore.validateServerURL(serverURL) {
                #expect(validated.scheme == "wss")
                #expect(validated.host == "party.example.com")
            } else {
                Issue.record("Expected custom server URL to pass ListenTogetherStore.validateServerURL")
            }
        } else {
            Issue.record("Expected parsed party deep link with serverURL")
        }
    }

    @Test("OnlineMusicStore.resolveSongForDeepLink fails closed in Local Only mode and on empty IDs")
    func resolveSongForDeepLinkRespectsLocalOnly() async throws {
        let suiteName = "com.rechord.tests.deeplink.online.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = OnlineMusicStore(defaults: defaults, deferStartupIO: true)
        store.isLocalOnlyMode = true

        let blocked = await store.resolveSongForDeepLink(videoId: "dQw4w9WgXcQ")
        #expect(blocked == nil)

        store.isLocalOnlyMode = false
        let blank = await store.resolveSongForDeepLink(videoId: "   ")
        #expect(blank == nil)
    }
}
