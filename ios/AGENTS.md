# ReChord iOS Agent Instructions

Canonical rules for all work under `ios/` (Xcode workspace root). Repo-wide rules still apply via [../AGENTS.md](../AGENTS.md) and [../docs/RECHORD-STANDARDS.md](../docs/RECHORD-STANDARDS.md).

## Architecture Map (`ReChordKit`)
- **Language & Tools:** Swift 6 (`swift-tools-version: 6.2`, `.swiftLanguageMode(.v6)`), C++17 (`ReChordAnalyzerC`, `ReChordLoopMixC`), SwiftUI + `AVAudioEngine` + CoreAudio.
- **App Shell:** `App/ReChordApp.swift`, `App/Info.plist` (`rechord-auth://` OAuth2 + `rechord://` deep links), `App/Localizable.xcstrings` (`2,137` keys × `20` locales), `App/PrivacyInfo.xcprivacy`, `App/Assets.xcassets`.
- **SwiftPM Targets (`Packages/ReChordKit/Package.swift`):**
  - `ReChordCore`: Domain models (`PlaylistPrivacy`), `AppSettings`, `ReChordVersion` (`1.32.0`), `ReChordSafeMath`, `ReChordDeepLink`, `SecureDnsConfig`, `StreamFormatProbe`, `Equalizer`, `AudioFidelity`, `KeychainStore`, `LibrarySort`, `LyricsModels`, `QueueEngine`, `TrackMatcher`, `NowPlayingSkinMath`, `ImportedPlaylistStore`, `ListeningStatsAndBackup` (zero UI/AVFoundation deps).
  - `ReChordAnalyzerC`: C++17 offline audio analyzer (`rechord_analyzer.h`, IEEE-exact `-fno-fast-math`).
  - `ReChordLoopMixC`: C++17 lock-free real-time DSP, SPSC ring buffer, 15-slot SVF EQ, LoopMix, DSD decimator (`rechord_dsp_rt.h`, `Accelerate`).
  - `ReChordDSP`: Swift 6 wrappers (`RealtimeDsp`, `AutoMixEngine`, `DsdEngine`, `TrackAnalyzer`).
  - `ReChordAudio`: `ReChordPlayerEngine`, `AudioSessionSupervisor`, `NowPlayingBridge`, `PlaybackRenderState`, `RemoteStreamPlayer`, `RemoteLosslessStreamer`, `WebMOpusStreamer`.
  - `ReChordLibrary`: `LocalLibraryScanner`, `CueSheetParser`, `PlaylistParser`, `AudioTagEditor`, `ArtworkCache`.
  - `ReChordNetwork`: `InnerTubeClient`, `JioSaavnClient`, `AddonClient`, `JavaScriptModuleRuntime`, `StreamResolver`, `OnlineMusicCoordinator`, `PlaylistLinkImporter`, `PlaylistMembershipIndex`, `LyricsService`, `LyricsRomanizer`, `DownloadManager`, `RemoteLibraryClient`, `JellyfinClient`, `SecureDnsManager`, `DiscordOAuthClient`, `SocialServices`.
  - `ReChordUI`: SwiftUI views, Liquid Glass chrome (with side-by-side landscape floating bar + MiniPlayer), 5 Now Playing skins (`Default`, `Vinyl`, `Poster`, `Tape Deck`, `Speaker`), `SpeakerSkinView`, `SkinAppearanceEditors`, `ReplayCreditCardView`, `PlaylistLinkImportSheet`, `PlaylistPickerSheet`, `SquareCropSheet`, `MultiSelectBottomBar`, theme, and shared components.
- **Tests (`Packages/ReChordKit/Tests/`):** Swift Testing (`import Testing`) across `ReChordCoreTests`, `ReChordDSPTests`, `ReChordLibraryTests`, `ReChordAudioTests`, `ReChordNetworkTests`.

## Preferred Build & Verification Commands
Inside Xcode, prefer `xcode-tools` MCP tools (`XcodeRead`, `XcodeWrite`, `XcodeGrep`, `XcodeGlob`, `XcodeRefreshCodeIssuesInFile`, `BuildProject`, `DocumentationSearch`, `RunSomeTests`, `RunAllTests`) before shell commands.
- **Fast file diagnostics:** `XcodeRefreshCodeIssuesInFile`
- **Full app build:** `BuildProject` (scheme `ReChord`)
- **Latest Apple API lookup:** `DocumentationSearch` (always check before using Liquid Glass, `FoundationModels`, or new SwiftUI APIs)
- **CLI SwiftPM tests:** `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --package-path Packages/ReChordKit`
- **Sideload IPA (unsigned Release):** `./scripts/build-sidestore-ipa.sh`
- **TestFlight upload:** `./scripts/publish-testflight.sh <TEAM_ID> [BUNDLE_ID] [BUILD_NUMBER]`

## Working Rules
- **Ask vs. Act:** Questions are not approval. Stay read-only until the user approves `/plan` or explicitly asks to proceed.
- **Evidence First:** Inspect actual files, diagnostics, build logs, or Simulator output before naming a root cause. Check top imports and existing helpers before adding symbols.
- **Limit Scope:** Change only what was requested; do not refactor unrelated Swift files, Xcode settings, or Android modules.
- **Code Style:** 4-space indentation, PascalCase types, camelCase properties/methods, `@State private var` for local SwiftUI state, `let` for constants, avoid force unwrapping (`!`), prefer `async`/`await` over Combine, and use Swift Testing (`@Test` / `#expect`).
- **Pre-Commit Review Order:** After edits + tests, run the cross-model read-only diff review (see [TESTING-AND-RELEASE.md](docs/TESTING-AND-RELEASE.md)), fix confirmed defects, then compile/test and run Simulator 3-way verification.
- **No Attribution & Clean Naming:** Never add AI author/co-author trailers to commits or PRs. Never mention the upstream fork name (any case) in Git branch names, commit messages, or PR titles; keep attribution in `README.md`, `NOTICE`, and `docs/UPSTREAM-SYNC-POLICY.md`.
- **Plain Chat:** Keep user-facing chat concise and in plain English.

## Hard Guardrails
- **Large Files (Read in Targeted Ranges, Never Full Unless Required):**
  - `Packages/ReChordKit/Sources/ReChordAudio/ReChordPlayerEngine.swift` (`~3,144` lines)
  - `Packages/ReChordKit/Sources/ReChordUI/Player/NowPlayingView.swift` (`~2,920` lines)
  - `Packages/ReChordKit/Sources/ReChordUI/Screens/SettingsView.swift` (`~2,690` lines)
  - `Packages/ReChordKit/Sources/ReChordCore/NowPlayingSkinMath.swift` (`~2,617` lines)
  - `Packages/ReChordKit/Sources/ReChordUI/Screens/LocalMusicView.swift` (`~2,577` lines)
  - `Packages/ReChordKit/Sources/ReChordNetwork/OnlineMusicCoordinator.swift` (`~2,245` lines)
  - `Packages/ReChordKit/Sources/ReChordUI/Screens/HomeView.swift` (`~2,153` lines)
  - `Packages/ReChordKit/Sources/ReChordUI/Screens/LibraryView.swift` (`~2,116` lines)
  - `Packages/ReChordKit/Sources/ReChordUI/Screens/SocialAndBackupView.swift` (`~2,112` lines)
  - `Packages/ReChordKit/Sources/ReChordAudio/WebMOpusStreamer.swift` (`~1,811` lines)
  - `Packages/ReChordKit/Sources/ReChordUI/Player/VinylSkinView.swift` (`~1,781` lines)
  - `Packages/ReChordKit/Sources/ReChordLibrary/LocalLibraryScanner.swift` (`~1,771` lines)
  - `Packages/ReChordKit/Sources/ReChordUI/Screens/SearchView.swift` (`~1,750` lines)
  - `Packages/ReChordKit/Sources/ReChordNetwork/InnerTubeClient.swift` (`~1,692` lines)
  - `Packages/ReChordKit/Sources/ReChordUI/Screens/SettingsSubmenus.swift` (`~1,616` lines)
  - `Packages/ReChordKit/Sources/ReChordUI/Player/SpeakerSkinView.swift` (`~1,575` lines)
  - `Packages/ReChordKit/Sources/ReChordUI/Player/TapeDeckSkinView.swift` (`~1,566` lines)
  - `Packages/ReChordKit/Sources/ReChordNetwork/InnerTubeParser.swift` (`~1,457` lines)
  - `Packages/ReChordKit/Sources/ReChordCore/ListeningStatsAndBackup.swift` (`~1,450` lines)
  - `Packages/ReChordKit/Sources/ReChordLibrary/AudioTagEditor.swift` (`~1,343` lines)
  - `Packages/ReChordKit/Sources/ReChordNetwork/JellyfinClient.swift` (`~1,322` lines)
  - `Packages/ReChordKit/Sources/ReChordUI/Player/PosterExpressiveLyricsView.swift` (`~1,193` lines)
  - `Packages/ReChordKit/Sources/ReChordNetwork/AddonClient.swift` (`~1,175` lines)
  - `Packages/ReChordKit/Sources/ReChordNetwork/SocialServices.swift` (`~1,123` lines)
- **Strict Real-Time Audio Safety:** Zero heap allocations, zero blocking locks, zero disk/network calls inside C++17 `*_process` / `*_read` / `*_write` callbacks or `AVAudioEngine` render blocks.
- **Strict C++ Math Flags:** Keep `-fno-fast-math` on `ReChordAnalyzerC` (exact IEEE). Do not add `-ffast-math` to analysis or DSD code.
- **Secrets & User Data:** Never hardcode credentials, tokens, or private base URLs. Store secrets only in `KeychainStore`. Never break `ReChordBackupCodec` v1 compatibility or discard user bookmarks/downloads/settings.
- **Localization:** Whenever adding or renaming user-facing strings, update `App/Localizable.xcstrings` for all `20` locales (`de`, `en`, `es`, `fr`, `he`, `hi`, `id`, `it`, `ja`, `ko`, `pl`, `pt`, `ru`, `th`, `tr`, `vi`, `zh-HK`, `zh-Hans`, `zh-Hant`, `zh-TW`).
- **Deployment Target:** `ReChord.xcodeproj/project.pbxproj` (project + app target Debug/Release) and `Package.swift` are aligned on **iOS 18.0** (`.iOS(.v18)` / `.macOS(.v15)`). Guard any post-iOS 18 APIs with `#available` / `@available` checks.

## Documentation Map
Read the matching doc before editing files in its area:
- **Quickstart & Build:** [README.md](README.md)
- **Architecture & Concurrency:** [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)
- **Audio, Video & C++17 DSP:** [docs/AUDIO-DSP-RULES.md](docs/AUDIO-DSP-RULES.md)
- **UI, Themes & Design Parity (Canonical):** [docs/UI-SWIFTUI-RULES.md](docs/UI-SWIFTUI-RULES.md)
- **Data, Network, Library & Local Files:** [docs/DATA-NETWORK-LIBRARY.md](docs/DATA-NETWORK-LIBRARY.md)
- **Testing, Simulator QA & Release:** [docs/TESTING-AND-RELEASE.md](docs/TESTING-AND-RELEASE.md)
