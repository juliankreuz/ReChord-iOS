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

    /// Extracts top-level `import <Module>` names while stripping `/* ... */` block comments and `//` line comments.
    private static func importedModules(in source: String) -> Set<String> {
        let strippedBlockComments = source.replacingOccurrences(
            of: #"/\*[\s\S]*?\*/"#,
            with: "",
            options: .regularExpression
        )
        var modules: Set<String> = []
        for rawLine in strippedBlockComments.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.hasPrefix("//") else { continue }
            // Match `import Module`, `@testable import Module`, `@_exported import Module`, `public import Module`
            if let range = line.range(
                of: #"^(?:@[A-Za-z_]+\s+|public\s+|internal\s+|private\s+|package\s+)*import\s+(?:typealias\s+|struct\s+|class\s+|enum\s+|protocol\s+|let\s+|var\s+|func\s+)?([A-Za-z_][A-Za-z0-9_]*)"#,
                options: .regularExpression
            ) {
                let matched = String(line[range])
                if let moduleName = matched.split(whereSeparator: { $0.isWhitespace }).last {
                    modules.insert(String(moduleName))
                }
            }
        }
        return modules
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

    @Test("C++ DSP & analyzer targets keep -fno-fast-math and forbid -ffast-math")
    func cppTargetsPreserveNoFastMath() throws {
        let iosRoot = try Self.iosRootURL()
        let manifest = try String(
            contentsOf: iosRoot.appendingPathComponent("Packages/ReChordKit/Package.swift"),
            encoding: .utf8
        )
        let noFastMathCount = manifest.components(separatedBy: "\"-fno-fast-math\"").count - 1
        #expect(noFastMathCount >= 2, "Expected -fno-fast-math on both ReChordAnalyzerC and ReChordLoopMixC")
        #expect(!manifest.contains("\"-ffast-math\""), "Found forbidden -ffast-math flag in Package.swift")
        #expect(manifest.contains("\"-ffp-contract=off\""), "Expected -ffp-contract=off on ReChordAnalyzerC")
    }

    @Test("Deployment target stays aligned on iOS 18.0 across Package.swift and project.pbxproj")
    func deploymentTargetAlignedOnIOS18() throws {
        let iosRoot = try Self.iosRootURL()
        let manifest = try String(
            contentsOf: iosRoot.appendingPathComponent("Packages/ReChordKit/Package.swift"),
            encoding: .utf8
        )
        #expect(manifest.contains(".iOS(.v18)"), "Package.swift must declare .iOS(.v18)")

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
    }
}
