// ReChordCoreTests — Automated 20-locale Localizable.xcstrings integrity & Wave 3 core regression tests.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import ReChordCore
import Testing

@Suite("Localizable.xcstrings 20-Locale Integrity")
struct LocalizableCatalogTests {
    private static let requiredLocales: Set<String> = [
        "de", "en", "es", "fr", "he", "hi", "id", "it", "ja", "ko",
        "pl", "pt", "ru", "th", "tr", "vi", "zh-HK", "zh-Hans", "zh-Hant", "zh-TW",
    ]

    private static func iosRootURL() -> URL {
        // #filePath = .../ios/Packages/ReChordKit/Tests/ReChordCoreTests/LocalizableCatalogTests.swift
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // ReChordCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // ReChordKit
            .deletingLastPathComponent() // Packages
            .deletingLastPathComponent() // ios
    }

    private static func loadCatalog() throws -> [String: Any] {
        let url = iosRootURL().appendingPathComponent("App/Localizable.xcstrings")
        let data = try Data(contentsOf: url)
        let obj = try JSONSerialization.jsonObject(with: data)
        guard let root = obj as? [String: Any] else {
            throw NSError(domain: "LocalizableCatalogTests", code: 1)
        }
        return root
    }

    /// Extracts normalized printf/NSString format specifiers (ignoring `%%`), preserving length modifiers
    /// and sorting by positional index so valid locale word-order changes pass while ABI mismatches fail.
    private static func formatSpecifiers(in text: String) -> [String] {
        // Matches e.g. %@, %1$@, %d, %lld, %1$lld, %.1f, %02d, etc., skipping escaped %% and prose like "40 % de".
        let pattern = #"(?<!%)(?:%%)*%(?:(\d+)\$)?[-+#0]*(?:\d+|\*)?(?:\.(?:\d+|\*))?(hh|h|ll|l|q|L|z|t|j)?([@dDiIuUxXoOeEfFgGaAcCsSp])"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        var specs: [String] = []
        for (idx, match) in matches.enumerated() {
            let posRange = match.range(at: 1)
            let lenRange = match.range(at: 2)
            let typeRange = match.range(at: 3)
            let pos = posRange.location != NSNotFound ? ns.substring(with: posRange) : "\(idx + 1)"
            let lengthMod = lenRange.location != NSNotFound ? ns.substring(with: lenRange) : ""
            let specType = ns.substring(with: typeRange)
            specs.append("\(pos):\(lengthMod)\(specType)")
        }
        return specs.sorted()
    }

    @Test("Catalog is valid JSON with all 20 locales, zero empty values, and zero stale keys")
    func catalogCompletenessAndNoStale() throws {
        let root = try Self.loadCatalog()
        #expect((root["sourceLanguage"] as? String) == "en")

        let strings = try #require(root["strings"] as? [String: [String: Any]])
        #expect(strings.count >= 2_000)

        var staleKeys: [String] = []
        var incompleteKeys: [String] = []
        var emptyValues: [String] = []
        var formatMismatches: [String] = []

        for (key, entry) in strings {
            if (entry["extractionState"] as? String) == "stale" {
                staleKeys.append(key)
            }
            let localizations = entry["localizations"] as? [String: [String: Any]] ?? [:]
            let presentLocales = Set(localizations.keys)
            if presentLocales != Self.requiredLocales {
                let missing = Self.requiredLocales.subtracting(presentLocales).sorted()
                let extra = presentLocales.subtracting(Self.requiredLocales).sorted()
                incompleteKeys.append("\(key) (missing: \(missing), extra: \(extra))")
            }

            let enValue = (localizations["en"]?["stringUnit"] as? [String: Any])?["value"] as? String ?? ""
            let enSpecs = Self.formatSpecifiers(in: enValue)

            for loc in Self.requiredLocales {
                let value = (localizations[loc]?["stringUnit"] as? [String: Any])?["value"] as? String
                if value == nil || value?.isEmpty == true {
                    emptyValues.append("\(key)[\(loc)]")
                    continue
                }
                if loc != "en", let val = value {
                    let locSpecs = Self.formatSpecifiers(in: val)
                    if locSpecs != enSpecs {
                        formatMismatches.append("\(key)[\(loc)]: expected \(enSpecs), got \(locSpecs)")
                    }
                }
            }
        }

        #expect(staleKeys.isEmpty, "Found stale keys: \(staleKeys.prefix(10))")
        #expect(incompleteKeys.isEmpty, "Found incomplete keys: \(incompleteKeys.prefix(10))")
        #expect(emptyValues.isEmpty, "Found empty values: \(emptyValues.prefix(10))")
        #expect(formatMismatches.isEmpty, "Found format specifier mismatches: \(formatMismatches.prefix(10))")
    }

    @Test("Every static ReChordL10n key in UI targets and App exists in Localizable.xcstrings")
    func allStaticReChordL10nKeysExist() throws {
        let root = try Self.loadCatalog()
        let strings = try #require(root["strings"] as? [String: [String: Any]])
        let catalogKeys = Set(strings.keys)

        let iosRoot = Self.iosRootURL()
        let searchRoots = [
            iosRoot.appendingPathComponent("Packages/ReChordKit/Sources/ReChordDesignSystem"),
            iosRoot.appendingPathComponent("Packages/ReChordKit/Sources/ReChordPlayerUI"),
            iosRoot.appendingPathComponent("Packages/ReChordKit/Sources/ReChordFeatureUI"),
            iosRoot.appendingPathComponent("Packages/ReChordKit/Sources/ReChordUI"),
            iosRoot.appendingPathComponent("App"),
        ]
        let regex = try NSRegularExpression(
            pattern: #"ReChordL10n\.(?:string|format)\(\s*"([^"]+)""#,
            options: [.dotMatchesLineSeparators]
        )

        var referencedKeys: Set<String> = []
        let fm = FileManager.default
        for dir in searchRoots {
            var isDirectory: ObjCBool = false
            #expect(
                fm.fileExists(atPath: dir.path, isDirectory: &isDirectory) && isDirectory.boolValue,
                "Expected localization scan directory to exist: \(dir.lastPathComponent)"
            )
            guard let enumerator = fm.enumerator(at: dir, includingPropertiesForKeys: nil) else {
                Issue.record("Could not enumerate localization scan directory: \(dir.lastPathComponent)")
                continue
            }
            var swiftFileCount = 0
            for case let fileURL as URL in enumerator where fileURL.pathExtension == "swift" {
                swiftFileCount += 1
                let source = try String(contentsOf: fileURL, encoding: .utf8)
                let ns = source as NSString
                for match in regex.matches(in: source, range: NSRange(location: 0, length: ns.length)) {
                    let key = ns.substring(with: match.range(at: 1))
                    referencedKeys.insert(key)
                }
            }
            #expect(swiftFileCount > 0, "Expected Swift files inside \(dir.lastPathComponent)")
        }

        #expect(referencedKeys.count >= 300)
        let missing = referencedKeys.subtracting(catalogKeys).sorted()
        #expect(missing.isEmpty, "Missing Localizable.xcstrings keys referenced in Swift: \(missing)")
    }
}

@Suite("Wave 3 Core Low-Polish Regressions")
struct Wave3CorePolishTests {
    @Test("L1: AppSettings.init keeps replayGainEnabled synchronized with replayGainMode == .off")
    @MainActor
    func replayGainEnabledSyncedWithOffMode() {
        let suiteName = "com.rechord.tests.wave3.rg.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set(true, forKey: "rechord.audio.replayGainEnabled")
        defaults.set(ReplayGainMode.off.rawValue, forKey: "rechord.audio.replayGainMode")

        let settings = AppSettings(defaults: defaults)
        #expect(settings.replayGainMode == .off)
        #expect(settings.replayGainEnabled == false)
    }

    @Test("L2: SecureDnsConfig.isIPLiteral rejects host:port and accepts strict IPv4/IPv6 literals")
    func secureDnsIsIPLiteral() {
        #expect(SecureDnsConfig.isIPLiteral("1.1.1.1") == true)
        #expect(SecureDnsConfig.isIPLiteral("2606:4700:4700::1111") == true)
        #expect(SecureDnsConfig.isIPLiteral("[2606:4700:4700::1111]") == true)
        #expect(SecureDnsConfig.isIPLiteral("fe80::1%en0") == true)
        #expect(SecureDnsConfig.isIPLiteral("example.com:443") == false)
        #expect(SecureDnsConfig.isIPLiteral("dns.google:853") == false)
        #expect(SecureDnsConfig.isIPLiteral("[::1") == false)
        #expect(SecureDnsConfig.isIPLiteral("") == false)
    }

    @Test("L4: StreamFormatProbe parses WAV with a valid 0-byte JUNK chunk before fmt")
    func streamFormatProbeZeroByteWavChunk() {
        // RIFF header (12 bytes) + 0-byte JUNK chunk (8 bytes) + fmt chunk (24 bytes, 2ch 48kHz 24-bit PCM)
        var bytes: [UInt8] = []
        bytes.append(contentsOf: "RIFF".utf8)
        bytes.append(contentsOf: [36, 0, 0, 0]) // file size
        bytes.append(contentsOf: "WAVE".utf8)
        // 0-byte JUNK chunk
        bytes.append(contentsOf: "JUNK".utf8)
        bytes.append(contentsOf: [0, 0, 0, 0])
        // fmt  chunk (16-byte payload)
        bytes.append(contentsOf: "fmt ".utf8)
        bytes.append(contentsOf: [16, 0, 0, 0])
        bytes.append(contentsOf: [1, 0])          // PCM formatTag = 1
        bytes.append(contentsOf: [2, 0])          // channels = 2
        bytes.append(contentsOf: [0x80, 0xBB, 0, 0]) // 48000 Hz LE
        bytes.append(contentsOf: [0, 0, 0, 0])    // byteRate
        bytes.append(contentsOf: [6, 0])          // blockAlign
        bytes.append(contentsOf: [24, 0])         // bitsPerSample = 24

        let probed = StreamFormatProbe.probe(data: Data(bytes))
        #expect(probed?.codecName == "WAV")
        #expect(probed?.sampleRateHz == 48_000)
        #expect(probed?.bitDepth == 24)
        #expect(probed?.channelCount == 2)
        #expect(probed?.isLossless == true)
    }
}
