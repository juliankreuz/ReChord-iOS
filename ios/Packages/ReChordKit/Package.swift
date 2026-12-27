// swift-tools-version: 6.2
// ReChord iOS modular package — native Swift 6 + C++17 DSP + AVAudioEngine + Liquid Glass UI.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE in repository root).

import Foundation
import PackageDescription

private let packageDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
private let repoRoot = packageDir
    .deletingLastPathComponent() // Packages
    .deletingLastPathComponent() // ios
    .deletingLastPathComponent() // repo root
private let nativeDir = repoRoot.appendingPathComponent("native").path
private let thirdPartyDir = repoRoot.appendingPathComponent("native/third_party").path

let package = Package(
    name: "ReChordKit",
    defaultLocalization: "en",
    platforms: [
        .iOS(.v18),
        .macOS(.v15),
    ],
    products: [
        .library(name: "ReChordCore", targets: ["ReChordCore"]),
        .library(name: "ReChordSkinMath", targets: ["ReChordSkinMath"]),
        .library(name: "ReChordDSP", targets: ["ReChordDSP"]),
        .library(name: "ReChordAudio", targets: ["ReChordAudio"]),
        .library(name: "ReChordLibrary", targets: ["ReChordLibrary"]),
        .library(name: "ReChordNetwork", targets: ["ReChordNetwork"]),
        .library(name: "ReChordDesignSystem", targets: ["ReChordDesignSystem"]),
        .library(name: "ReChordPlayerUI", targets: ["ReChordPlayerUI"]),
        .library(name: "ReChordFeatureUI", targets: ["ReChordFeatureUI"]),
        .library(name: "ReChordUI", targets: ["ReChordUI"]),
    ],
    targets: [
        // MARK: - Domain & Settings (zero UI/AVFoundation dependencies)
        .target(
            name: "ReChordCore",
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),

        // MARK: - Pure Now Playing Skin, Gesture & Responsive Chrome Geometry (zero UI/AVFoundation dependencies)
        .target(
            name: "ReChordSkinMath",
            dependencies: [
                "ReChordCore",
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),

        // MARK: - C++17 Offline Audio Analyzer (IEEE-exact: NO -ffast-math, NO FP contraction)
        .target(
            name: "ReChordAnalyzerC",
            publicHeadersPath: "include",
            cxxSettings: [
                .unsafeFlags([
                    "-O3",
                    "-fno-fast-math",
                    "-ffp-contract=off",
                    "-I\(nativeDir)",
                ]),
            ]
        ),

        // MARK: - C++17 Real-Time DSP & LoopMix (lock-free SPSC ring, 15-slot SVF EQ, Signalsmith Stretch, DSD)
        .target(
            name: "ReChordLoopMixC",
            publicHeadersPath: "include",
            cxxSettings: [
                .unsafeFlags([
                    "-O3",
                    "-fno-fast-math",
                    "-Wno-unused-parameter",
                    "-I\(nativeDir)",
                    "-I\(thirdPartyDir)",
                ]),
            ],
            linkerSettings: [
                .linkedFramework("Accelerate"),
                .linkedFramework("Foundation"),
            ]
        ),

        // MARK: - Swift 6 DSP Wrapper
        .target(
            name: "ReChordDSP",
            dependencies: [
                "ReChordCore",
                "ReChordAnalyzerC",
                "ReChordLoopMixC",
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ],
            linkerSettings: [
                .linkedFramework("Accelerate"),
            ]
        ),

        // MARK: - AVAudioEngine Dual-Deck Playback, CoreAudio USB Rate Matching, Remote Streaming, Now Playing
        .target(
            name: "ReChordAudio",
            dependencies: [
                "ReChordCore",
                "ReChordDSP",
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ],
            linkerSettings: [
                .linkedFramework("AVFAudio"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("MediaPlayer"),
                .linkedFramework("Accelerate"),
            ]
        ),

        // MARK: - Local Hi-Res Library, Security-Scoped Bookmarks, .cue / .m3u8 / .pls, Fast Metadata
        .target(
            name: "ReChordLibrary",
            dependencies: [
                "ReChordCore",
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ],
            linkerSettings: [
                .linkedFramework("AVFoundation"),
                .linkedFramework("AudioToolbox"),
            ]
        ),

        // MARK: - Online Streaming: YouTube Music InnerTube, JioSaavn, Open Add-ons (HTTP + JavaScriptCore), Downloads
        .target(
            name: "ReChordNetwork",
            dependencies: [
                "ReChordCore",
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ],
            linkerSettings: [
                .linkedFramework("JavaScriptCore"),
                .linkedFramework("CryptoKit"),
                .linkedFramework("NaturalLanguage"),
            ]
        ),

        // MARK: - Liquid Glass Design System, Shared Components & Sheet Chrome
        .target(
            name: "ReChordDesignSystem",
            dependencies: [
                "ReChordCore",
                "ReChordSkinMath",
                "ReChordAudio",
                "ReChordLibrary",
                "ReChordNetwork",
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),

        // MARK: - Now Playing Player Chrome, 5 Skins, Synced Lyrics & Music Video
        .target(
            name: "ReChordPlayerUI",
            dependencies: [
                "ReChordCore",
                "ReChordSkinMath",
                "ReChordDSP",
                "ReChordAudio",
                "ReChordLibrary",
                "ReChordNetwork",
                "ReChordDesignSystem",
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),

        // MARK: - Feature Screens (Home, Library, Local Music, Search, Settings, Integrations, Replay)
        .target(
            name: "ReChordFeatureUI",
            dependencies: [
                "ReChordCore",
                "ReChordSkinMath",
                "ReChordAudio",
                "ReChordLibrary",
                "ReChordNetwork",
                "ReChordDesignSystem",
                "ReChordPlayerUI",
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),

        // MARK: - App Composition Root (Root TabView Shell & App Container)
        .target(
            name: "ReChordUI",
            dependencies: [
                "ReChordCore",
                "ReChordSkinMath",
                "ReChordAudio",
                "ReChordLibrary",
                "ReChordNetwork",
                "ReChordDesignSystem",
                "ReChordPlayerUI",
                "ReChordFeatureUI",
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),

        // MARK: - Swift Testing Suites
        .testTarget(
            name: "ReChordCoreTests",
            dependencies: ["ReChordCore", "ReChordSkinMath"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "ReChordDSPTests",
            dependencies: ["ReChordDSP", "ReChordCore", "ReChordSkinMath"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "ReChordLibraryTests",
            dependencies: ["ReChordLibrary", "ReChordCore"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "ReChordAudioTests",
            dependencies: ["ReChordAudio", "ReChordCore", "ReChordDSP"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "ReChordNetworkTests",
            dependencies: ["ReChordNetwork", "ReChordCore", "ReChordSkinMath"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ],
    cxxLanguageStandard: .cxx17
)
