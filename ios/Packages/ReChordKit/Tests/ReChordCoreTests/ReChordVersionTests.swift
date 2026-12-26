// ReChordCoreTests — Unit tests for ReChordVersion channel detection and Prod/Preview Info.plist parity.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Testing
@testable import ReChordCore

@Suite("ReChordVersion & Build Channel Parity")
struct ReChordVersionTests {

    @Test("Build channel resolver distinguishes prod vs preview cleanly")
    func buildChannelResolution() {
        #expect(ReChordVersion.resolveBuildChannel(infoChannel: "prod", bundleIdentifier: "com.music.rechord") == "prod")
        #expect(ReChordVersion.resolveBuildChannel(infoChannel: "preview", bundleIdentifier: "com.rechord.preview") == "preview")
        #expect(ReChordVersion.resolveBuildChannel(infoChannel: "  PREVIEW \n", bundleIdentifier: "com.music.rechord") == "preview")
        #expect(ReChordVersion.resolveBuildChannel(infoChannel: nil, bundleIdentifier: "com.rechord.preview") == "preview")
        #expect(ReChordVersion.resolveBuildChannel(infoChannel: nil, bundleIdentifier: "com.music.rechord") == "prod")
        #expect(ReChordVersion.resolveBuildChannel(infoChannel: "unknown", bundleIdentifier: "com.music.rechord") == "prod")
    }

    @Test("Display label formats Prod and Preview builds cleanly without Unofficial prefix")
    func displayLabelFormatting() {
        let prodLabel = ReChordVersion.displayLabel(marketingVersion: "1.32.3", isPreview: false)
        let previewLabel = ReChordVersion.displayLabel(marketingVersion: "1.32.3", isPreview: true)
        #expect(prodLabel == "ReChord 1.32.3")
        #expect(previewLabel == "ReChord 1.32.3 Preview")
        #expect(!prodLabel.localizedCaseInsensitiveContains("unofficial"))
        #expect(!previewLabel.localizedCaseInsensitiveContains("unofficial"))
        #expect(ReChordVersion.userAgent.hasPrefix("ReChord/v"))
        #expect(ReChordVersion.backupVersionName.hasSuffix("-ios"))
    }

    @Test("App Info.plist and Info-Preview.plist stay in parity on shared keys and differ only on flavor keys")
    func infoPlistParity() throws {
        let testFileURL = URL(fileURLWithPath: #filePath)
        // Tests/ReChordCoreTests/ReChordVersionTests.swift -> Packages/ReChordKit -> Packages -> ios
        let iosDir = testFileURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let prodURL = iosDir.appendingPathComponent("App/Info.plist")
        let previewURL = iosDir.appendingPathComponent("App/Info-Preview.plist")

        let prodData = try Data(contentsOf: prodURL)
        let previewData = try Data(contentsOf: previewURL)

        let prodPlist = try #require(
            try PropertyListSerialization.propertyList(from: prodData, format: nil) as? [String: Any]
        )
        let previewPlist = try #require(
            try PropertyListSerialization.propertyList(from: previewData, format: nil) as? [String: Any]
        )

        #expect(prodPlist["CFBundleDisplayName"] as? String == "ReChord")
        #expect(previewPlist["CFBundleDisplayName"] as? String == "ReChord Preview")
        #expect(prodPlist["RECHORD_BUILD_CHANNEL"] as? String == "prod")
        #expect(previewPlist["RECHORD_BUILD_CHANNEL"] as? String == "preview")

        // Ensure both declare the exact same set of top-level keys
        #expect(Set(prodPlist.keys) == Set(previewPlist.keys))

        // Shared non-flavor keys must remain identical
        let sharedStringKeys = [
            "CFBundleIdentifier",
            "CFBundleShortVersionString",
            "CFBundleVersion",
            "NSLocalNetworkUsageDescription",
            "RECHORD_LISTEN_TOGETHER_SERVER",
        ]
        for key in sharedStringKeys {
            #expect(prodPlist[key] as? String == previewPlist[key] as? String, "Mismatch for \(key)")
        }

        // Verify URL schemes: both keep rechord-auth, while deep-link scheme splits rechord vs rechord-preview
        let prodSchemes = Self.extractURLSchemes(from: prodPlist)
        let previewSchemes = Self.extractURLSchemes(from: previewPlist)
        #expect(prodSchemes == ["rechord", "rechord-auth"])
        #expect(previewSchemes == ["rechord-auth", "rechord-preview"])
    }

    private static func extractURLSchemes(from plist: [String: Any]) -> [String] {
        guard let urlTypes = plist["CFBundleURLTypes"] as? [[String: Any]] else {
            return []
        }
        return urlTypes
            .flatMap { ($0["CFBundleURLSchemes"] as? [String]) ?? [] }
            .sorted()
    }
}
