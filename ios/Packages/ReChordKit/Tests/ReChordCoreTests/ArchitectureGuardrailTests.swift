// ReChordCoreTests — Automated iOS module architecture, line-cap, and import-purity guardrails.
// Prevents regressions of the acyclic SwiftPM target graph, pure domain modules, and C++ IEEE-exact flags.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Testing

@Suite("iOS Architecture Guardrails")
struct ArchitectureGuardrailTests {
    private static func iosRootURL() throws -> URL {
        var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        while dir.path != "/" {
            let packageManifest = dir.appendingPathComponent("Packages/ReChordKit/Package.swift")
            let xcodeProject = dir.appendingPathComponent("ReChord.xcodeproj/project.pbxproj")
            if FileManager.default.fileExists(atPath: packageManifest.path),
               FileManager.default.fileExists(atPath: xcodeProject.path) {
                return dir
            }
            dir.deleteLastPathComponent()
        }
        throw NSError(domain: "ArchitectureGuardrailTests", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "Could not locate ios/ root containing Packages/ReChordKit/Package.swift",
        ])
    }

    private static func swiftFiles(under directory: URL) throws -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey]
        ) else {
            return []
        }
        var result: [URL] = []
        for case let fileURL as URL in enumerator where fileURL.pathExtension == "swift" {
            result.append(fileURL)
        }
        return result.sorted { $0.path < $1.path }
    }

    /// Strips `//` line comments and nested `/* ... */` block comments in a single pass while properly
    /// lexing standard (`"..."`), multiline (`"""..."""`), raw (`#"..."#`, `#"""..."""#`), and interpolated
    /// (`\(...)` / `\#(...)`) Swift strings.
    /// When `blankStrings` is true, non-newline characters inside string literals and their interpolations
    /// are replaced with spaces so string contents (such as `"foo; import Combine"`) cannot mimic `import` lines.
    private static func stripSwiftComments(in source: String, blankStrings: Bool = false) -> String {
        struct StringFrame {
            let hashes: Int
            let multiline: Bool
            var interpParenDepth: Int
        }

        var result = ""
        result.reserveCapacity(source.count)
        let chars = Array(source)
        let count = chars.count
        var i = 0
        var blockDepth = 0
        var inLineComment = false
        var stringStack: [StringFrame] = []

        func hasQuotes(at index: Int, count quoteCount: Int) -> Bool {
            guard index + quoteCount <= count else { return false }
            for offset in 0..<quoteCount where chars[index + offset] != "\"" {
                return false
            }
            return true
        }

        func hasHashes(at index: Int, count hashCount: Int) -> Bool {
            guard index + hashCount <= count else { return false }
            for offset in 0..<hashCount where chars[index + offset] != "#" {
                return false
            }
            return true
        }

        while i < count {
            let c = chars[i]
            let next: Character? = (i + 1 < count) ? chars[i + 1] : nil

            if inLineComment {
                if c.isNewline {
                    inLineComment = false
                    result.append(c)
                }
                i += 1
                continue
            }

            if blockDepth > 0 {
                if c == "/" && next == "*" {
                    blockDepth += 1
                    i += 2
                    continue
                } else if c == "*" && next == "/" {
                    blockDepth -= 1
                    if blockDepth == 0 {
                        // Separate adjacent tokens (e.g. `import/*c*/Combine`).
                        result.append(" ")
                    }
                    i += 2
                    continue
                } else if c.isNewline {
                    result.append(c)
                }
                i += 1
                continue
            }

            if let top = stringStack.last, top.interpParenDepth == 0 {
                // Handle backslash escape or string interpolation (`\` + `top.hashes` `#` chars + next char).
                if c == "\\" && hasHashes(at: i + 1, count: top.hashes) && i + 1 + top.hashes < count {
                    let advance = 2 + top.hashes
                    let isInterpolation = chars[i + 1 + top.hashes] == "("
                    for offset in 0..<advance {
                        let ch = chars[i + offset]
                        result.append(blankStrings && !ch.isNewline ? " " : ch)
                    }
                    if isInterpolation {
                        stringStack[stringStack.count - 1].interpParenDepth = 1
                    }
                    i += advance
                    continue
                }
                // Check closing delimiter (`"""` or `"` followed by `top.hashes` `#` chars).
                let quoteCount = top.multiline ? 3 : 1
                if hasQuotes(at: i, count: quoteCount) && hasHashes(at: i + quoteCount, count: top.hashes) {
                    let delimLen = quoteCount + top.hashes
                    for offset in 0..<delimLen {
                        result.append(blankStrings ? " " : chars[i + offset])
                    }
                    stringStack.removeLast()
                    i += delimLen
                    continue
                }
                result.append(blankStrings && !c.isNewline ? " " : c)
                i += 1
                continue
            }

            if c == "/" && next == "/" {
                inLineComment = true
                i += 2
                continue
            }
            if c == "/" && next == "*" {
                blockDepth = 1
                i += 2
                continue
            }

            // Detect raw or standard string literal opening: zero or more `#` followed by `"""` or `"`.
            var hashes = 0
            while i + hashes < count && chars[i + hashes] == "#" {
                hashes += 1
            }
            if i + hashes < count && chars[i + hashes] == "\"" {
                let isMultiline = hasQuotes(at: i + hashes, count: 3)
                let quoteCount = isMultiline ? 3 : 1
                let delimLen = hashes + quoteCount
                for offset in 0..<delimLen {
                    result.append(blankStrings ? " " : chars[i + offset])
                }
                stringStack.append(StringFrame(hashes: hashes, multiline: isMultiline, interpParenDepth: 0))
                i += delimLen
                continue
            }

            if !stringStack.isEmpty {
                if c == "(" {
                    stringStack[stringStack.count - 1].interpParenDepth += 1
                } else if c == ")" {
                    stringStack[stringStack.count - 1].interpParenDepth -= 1
                }
                result.append(blankStrings && !c.isNewline ? " " : c)
                i += 1
                continue
            }

            result.append(c)
            i += 1
        }
        return result
    }

    /// Extracts top-level `import <Module>` names after single-pass comment stripping & string blanking,
    /// supporting SE-0409 modifiers and `;`-chained statements.
    private static func importedModules(in source: String) -> Set<String> {
        let stripped = stripSwiftComments(in: source, blankStrings: true)
        var modules: Set<String> = []
        let pattern = #"^(?:@[A-Za-z_]+\s+|public\s+|internal\s+|private\s+|fileprivate\s+|package\s+)*import\s+(?:typealias\s+|struct\s+|class\s+|enum\s+|protocol\s+|let\s+|var\s+|func\s+)?([A-Za-z_][A-Za-z0-9_]*)"#
        for rawLine in stripped.components(separatedBy: .newlines) {
            for statement in rawLine.split(separator: ";") {
                let line = statement.trimmingCharacters(in: .whitespaces)
                if let range = line.range(of: pattern, options: .regularExpression) {
                    let matched = String(line[range])
                    if let moduleName = matched.split(whereSeparator: { $0.isWhitespace }).last {
                        modules.insert(String(moduleName))
                    }
                }
            }
        }
        return modules
    }

    /// Scans forward over `.target(...)` declarations in comment-stripped `Package.swift` text and returns
    /// the balanced block whose leading `name:` argument matches `targetName`.
    private static func targetBlock(named targetName: String, in strippedManifest: String) -> String? {
        let escapedName = NSRegularExpression.escapedPattern(for: targetName)
        let headerPattern = #"^\.target\(\s*name:\s*""# + escapedName + #"""#
        var searchStart = strippedManifest.startIndex

        while let callRange = strippedManifest.range(
            of: ".target(",
            range: searchStart..<strippedManifest.endIndex
        ) {
            let blockStart = callRange.lowerBound
            var depth = 0
            var inString = false
            var idx = blockStart
            var blockEnd: String.Index?

            while idx < strippedManifest.endIndex {
                let c = strippedManifest[idx]
                let nextIdx = strippedManifest.index(after: idx)
                if inString {
                    if c == "\\" && nextIdx < strippedManifest.endIndex {
                        idx = strippedManifest.index(after: nextIdx)
                        continue
                    } else if c == "\"" {
                        inString = false
                    }
                } else {
                    if c == "\"" {
                        inString = true
                    } else if c == "(" {
                        depth += 1
                    } else if c == ")" {
                        depth -= 1
                        if depth == 0 {
                            blockEnd = idx
                            break
                        }
                    }
                }
                idx = nextIdx
            }

            guard let blockEnd else { break }
            let block = String(strippedManifest[blockStart...blockEnd])
            if block.range(of: headerPattern, options: .regularExpression) != nil {
                return block
            }
            searchStart = strippedManifest.index(after: blockEnd)
        }
        return nil
    }

    private static func lineCount(of fileURL: URL) throws -> Int {
        let content = try String(contentsOf: fileURL, encoding: .utf8)
        guard !content.isEmpty else { return 0 }
        return content.components(separatedBy: .newlines).count - (content.hasSuffix("\n") ? 1 : 0)
    }

    @Test("All Swift source files in ReChordKit/Sources stay under 1,000 lines and ReChordApp stays thin (<= 250 lines)")
    func sourceFilesUnderLineCaps() throws {
        let iosRoot = try Self.iosRootURL()
        let sourcesRoot = iosRoot.appendingPathComponent("Packages/ReChordKit/Sources")
        let files = try Self.swiftFiles(under: sourcesRoot)
        #expect(files.count >= 200)

        var oversized: [String] = []
        for fileURL in files {
            let lines = try Self.lineCount(of: fileURL)
            if lines >= 1_000 {
                let rel = fileURL.path.replacingOccurrences(of: sourcesRoot.path + "/", with: "")
                oversized.append("\(rel) (\(lines) lines)")
            }
        }
        #expect(oversized.isEmpty, "Source files >= 1,000 lines found: \(oversized)")

        let appEntry = iosRoot.appendingPathComponent("App/ReChordApp.swift")
        let appLines = try Self.lineCount(of: appEntry)
        #expect(appLines <= 250, "App/ReChordApp.swift grew to \(appLines) lines (cap: 250; keep composition in ReChordAppContainer)")
    }

    @Test("All Swift test files in ReChordKit/Tests stay under 1,000 lines")
    func testFilesUnderLineCap() throws {
        let iosRoot = try Self.iosRootURL()
        let testsRoot = iosRoot.appendingPathComponent("Packages/ReChordKit/Tests")
        let files = try Self.swiftFiles(under: testsRoot)
        #expect(files.count >= 40)

        var oversized: [String] = []
        for fileURL in files {
            let lines = try Self.lineCount(of: fileURL)
            if lines >= 1_000 {
                let rel = fileURL.path.replacingOccurrences(of: testsRoot.path + "/", with: "")
                oversized.append("\(rel) (\(lines) lines)")
            }
        }
        #expect(oversized.isEmpty, "Test files >= 1,000 lines found: \(oversized)")
    }

    @Test("Multi-folder SwiftPM targets have zero loose root Swift files")
    func multiFolderTargetsHaveNoLooseRootFiles() throws {
        let iosRoot = try Self.iosRootURL()
        let sourcesRoot = iosRoot.appendingPathComponent("Packages/ReChordKit/Sources")
        let folderizedTargets = [
            "ReChordCore",
            "ReChordAudio",
            "ReChordLibrary",
            "ReChordNetwork",
            "ReChordDesignSystem",
            "ReChordPlayerUI",
            "ReChordFeatureUI",
        ]

        var looseFiles: [String] = []
        let fm = FileManager.default
        for target in folderizedTargets {
            let targetDir = sourcesRoot.appendingPathComponent(target)
            let entries = try fm.contentsOfDirectory(at: targetDir, includingPropertiesForKeys: nil)
            for entry in entries where entry.pathExtension == "swift" {
                looseFiles.append("\(target)/\(entry.lastPathComponent)")
            }
        }
        #expect(looseFiles.isEmpty, "Found loose root Swift files in folderized targets: \(looseFiles)")
    }

    @Test("ReChordCore and ReChordSkinMath stay free of UI, AVFoundation, and Combine frameworks")
    func pureModulesStayFrameworkPure() throws {
        let iosRoot = try Self.iosRootURL()
        let sourcesRoot = iosRoot.appendingPathComponent("Packages/ReChordKit/Sources")
        let forbidden: Set<String> = [
            "SwiftUI", "UIKit", "AppKit", "AVFoundation", "AVFAudio", "AVKit",
            "MediaPlayer", "Combine",
            "ReChordDesignSystem", "ReChordPlayerUI", "ReChordFeatureUI", "ReChordUI",
        ]

        var violations: [String] = []
        for pureTarget in ["ReChordCore", "ReChordSkinMath"] {
            let files = try Self.swiftFiles(under: sourcesRoot.appendingPathComponent(pureTarget))
            #expect(!files.isEmpty)
            for fileURL in files {
                let imports = Self.importedModules(in: try String(contentsOf: fileURL, encoding: .utf8))
                let bad = imports.intersection(forbidden).sorted()
                if !bad.isEmpty {
                    let rel = fileURL.path.replacingOccurrences(of: sourcesRoot.path + "/", with: "")
                    violations.append("\(rel): \(bad)")
                }
            }
        }
        #expect(violations.isEmpty, "Pure-module import violations: \(violations)")
    }

    @Test("SwiftPM module import graph stays strictly acyclic across all 10 Swift targets")
    func moduleImportGraphIsStrictlyAcyclic() throws {
        let iosRoot = try Self.iosRootURL()
        let sourcesRoot = iosRoot.appendingPathComponent("Packages/ReChordKit/Sources")

        let allowedReChordImports: [String: Set<String>] = [
            "ReChordCore": [],
            "ReChordSkinMath": ["ReChordCore"],
            "ReChordDSP": ["ReChordCore", "ReChordAnalyzerC", "ReChordLoopMixC"],
            "ReChordAudio": ["ReChordCore", "ReChordDSP"],
            "ReChordLibrary": ["ReChordCore"],
            "ReChordNetwork": ["ReChordCore"],
            "ReChordDesignSystem": ["ReChordCore", "ReChordSkinMath", "ReChordAudio", "ReChordLibrary", "ReChordNetwork"],
            "ReChordPlayerUI": [
                "ReChordCore", "ReChordSkinMath", "ReChordDSP", "ReChordAudio",
                "ReChordLibrary", "ReChordNetwork", "ReChordDesignSystem",
            ],
            "ReChordFeatureUI": [
                "ReChordCore", "ReChordSkinMath", "ReChordAudio", "ReChordLibrary",
                "ReChordNetwork", "ReChordDesignSystem", "ReChordPlayerUI",
            ],
            "ReChordUI": [
                "ReChordCore", "ReChordSkinMath", "ReChordAudio", "ReChordLibrary",
                "ReChordNetwork", "ReChordDesignSystem", "ReChordPlayerUI", "ReChordFeatureUI",
            ],
        ]

        let discoveredDirs = Set(
            try FileManager.default.contentsOfDirectory(
                at: sourcesRoot,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .map(\.lastPathComponent)
        )
        let expectedDirs = Set(allowedReChordImports.keys).union(["ReChordAnalyzerC", "ReChordLoopMixC"])
        #expect(
            discoveredDirs == expectedDirs,
            "Sources/ targets diverged from architecture guardrail matrix (discovered: \(discoveredDirs.sorted()), expected: \(expectedDirs.sorted()))"
        )

        var violations: [String] = []
        for (target, allowed) in allowedReChordImports.sorted(by: { $0.key < $1.key }) {
            let files = try Self.swiftFiles(under: sourcesRoot.appendingPathComponent(target))
            #expect(!files.isEmpty, "Target \(target) unexpectedly empty")
            for fileURL in files {
                let imports = Self.importedModules(in: try String(contentsOf: fileURL, encoding: .utf8))
                let rechordImports = imports.filter { $0.hasPrefix("ReChord") }
                let unexpected = rechordImports.subtracting(allowed).sorted()
                if !unexpected.isEmpty {
                    let rel = fileURL.path.replacingOccurrences(of: sourcesRoot.path + "/", with: "")
                    violations.append("\(rel) imports forbidden module(s): \(unexpected)")
                }
            }
        }
        #expect(violations.isEmpty, "Module dependency violations: \(violations)")
    }

    @Test("Production Swift sources avoid Combine in favor of async/await and @Observable")
    func zeroCombineImportsInProductionSources() throws {
        let iosRoot = try Self.iosRootURL()
        let searchRoots = [
            iosRoot.appendingPathComponent("Packages/ReChordKit/Sources"),
            iosRoot.appendingPathComponent("App"),
        ]

        var violations: [String] = []
        for root in searchRoots {
            for fileURL in try Self.swiftFiles(under: root) {
                let imports = Self.importedModules(in: try String(contentsOf: fileURL, encoding: .utf8))
                if imports.contains("Combine") {
                    violations.append(fileURL.lastPathComponent)
                }
            }
        }
        #expect(violations.isEmpty, "Unexpected Combine imports: \(violations)")
    }

    @Test("C++ DSP & analyzer targets keep -fno-fast-math and forbid fast-math flags")
    func cppTargetsPreserveNoFastMath() throws {
        let iosRoot = try Self.iosRootURL()
        let rawManifest = try String(
            contentsOf: iosRoot.appendingPathComponent("Packages/ReChordKit/Package.swift"),
            encoding: .utf8
        )
        let manifest = Self.stripSwiftComments(in: rawManifest)

        let analyzerBlock = try #require(
            Self.targetBlock(named: "ReChordAnalyzerC", in: manifest),
            "Could not locate ReChordAnalyzerC target block in Package.swift"
        )
        let loopMixBlock = try #require(
            Self.targetBlock(named: "ReChordLoopMixC", in: manifest),
            "Could not locate ReChordLoopMixC target block in Package.swift"
        )

        #expect(analyzerBlock.contains("\"-fno-fast-math\""), "ReChordAnalyzerC must keep -fno-fast-math")
        #expect(analyzerBlock.contains("\"-ffp-contract=off\""), "ReChordAnalyzerC must keep -ffp-contract=off")
        #expect(loopMixBlock.contains("\"-fno-fast-math\""), "ReChordLoopMixC must keep -fno-fast-math")

        let forbiddenFlags = [
            "\"-ffast-math\"",
            "\"-Ofast\"",
            "\"-funsafe-math-optimizations\"",
            "\"-ffinite-math-only\"",
            "\"-ffp-contract=fast\"",
        ]
        for flag in forbiddenFlags {
            #expect(!manifest.contains(flag), "Found forbidden fast-math flag \(flag) in Package.swift")
        }
    }

    @Test("Deployment target stays aligned on iOS 18.0 across Package.swift, project.pbxproj, and xcconfig")
    func deploymentTargetAlignedOnIOS18() throws {
        let iosRoot = try Self.iosRootURL()
        let rawManifest = try String(
            contentsOf: iosRoot.appendingPathComponent("Packages/ReChordKit/Package.swift"),
            encoding: .utf8
        )
        let manifest = Self.stripSwiftComments(in: rawManifest, blankStrings: true)
        let iosPlatformRegex = try NSRegularExpression(pattern: #"\.iOS\(\s*([^)]+)\s*\)"#)
        let manifestNS = manifest as NSString
        let iosPlatforms = iosPlatformRegex
            .matches(in: manifest, range: NSRange(location: 0, length: manifestNS.length))
            .map { manifestNS.substring(with: $0.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines) }
        #expect(iosPlatforms == [".v18"], "Package.swift must declare .iOS(.v18) only (found: \(iosPlatforms))")

        let pbxproj = try String(
            contentsOf: iosRoot.appendingPathComponent("ReChord.xcodeproj/project.pbxproj"),
            encoding: .utf8
        )
        let regex = try NSRegularExpression(pattern: #"IPHONEOS_DEPLOYMENT_TARGET = ([0-9.]+);"#)
        let ns = pbxproj as NSString
        let matches = regex.matches(in: pbxproj, range: NSRange(location: 0, length: ns.length))
        #expect(matches.count >= 4, "Expected project + app target Debug/Release deployment targets")
        let values = matches.map { ns.substring(with: $0.range(at: 1)) }
        #expect(values.allSatisfy { $0 == "18.0" }, "Mismatched IPHONEOS_DEPLOYMENT_TARGET values: \(values)")

        let xcconfigRegex = try NSRegularExpression(
            pattern: #"(?m)^\s*IPHONEOS_DEPLOYMENT_TARGET(?:\[[^\]]*\])?\s*=\s*(.*?)\s*(?://.*)?$"#
        )
        let baseConfig = try String(
            contentsOf: iosRoot.appendingPathComponent("Config/Base.xcconfig"),
            encoding: .utf8
        )
        let baseNS = baseConfig as NSString
        let baseValues = xcconfigRegex
            .matches(in: baseConfig, range: NSRange(location: 0, length: baseNS.length))
            .map { baseNS.substring(with: $0.range(at: 1)).trimmingCharacters(in: .whitespaces) }
        #expect(baseValues == ["18.0"], "Config/Base.xcconfig IPHONEOS_DEPLOYMENT_TARGET must be 18.0 (found: \(baseValues))")
        for flavorConfig in ["Config/Prod.xcconfig", "Config/Preview.xcconfig"] {
            let text = try String(
                contentsOf: iosRoot.appendingPathComponent(flavorConfig),
                encoding: .utf8
            )
            let flavorNS = text as NSString
            let flavorValues = xcconfigRegex
                .matches(in: text, range: NSRange(location: 0, length: flavorNS.length))
                .map { flavorNS.substring(with: $0.range(at: 1)).trimmingCharacters(in: .whitespaces) }
            #expect(
                flavorValues.allSatisfy { $0 == "18.0" },
                "\(flavorConfig) overrides IPHONEOS_DEPLOYMENT_TARGET to \(flavorValues)"
            )
        }
    }

    @Test("Import parser handles raw/multiline/interpolated strings, block comments, fileprivate, and semicolon chains")
    func importParserEdgeCases() {
        let sample = #"""
        // Comment with /* opener that must not swallow following imports
        fileprivate import Combine
        import Foundation; import SwiftUI
        import/*comment*/AppKit
        /* block comment with import UIKit and /* nested import AVFoundation */ */
        let raw1 = #"say "hi" /* not a comment */"#
        let raw2 = #"trailing backslash\"#
        let fake = "foo; import MediaPlayer"
        let interpEscapedQuote = "arg=\(value ?? "\"")"
        let interpCommentOpener = "path=\(fallback ?? "/*")"
        let interpFakeImport = "note: \(label ?? "foo; import UIKit")"
        let interpWithComment = "a \(/* " ) */ x)"
        let rawInterp = #"raw \#("nested")"#
        let multi = """
        say "hi
        import AVKit
        """
        @testable import ReChordCore
        """#
        let parsed = Self.importedModules(in: sample)
        #expect(parsed == ["Combine", "Foundation", "SwiftUI", "AppKit", "ReChordCore"])

        let crlfSample = "// CRLF comment\r\nimport Combine\r\nlet s = \"\"\"\r\nimport UIKit\r\n\"\"\"\r\nimport Foundation\r\n"
        #expect(Self.importedModules(in: crlfSample) == ["Combine", "Foundation"])
    }
}
