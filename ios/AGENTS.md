# ReChord iOS Agent Instructions

Canonical rules for all work under `ios/` (Xcode workspace root). Repo-wide rules still apply via [../AGENTS.md](../AGENTS.md) and [../docs/RECHORD-STANDARDS.md](../docs/RECHORD-STANDARDS.md).

## Architecture Map (`ReChordKit`)
- **Language & Tools:** Swift 6 (`swift-tools-version: 6.2`, `.swiftLanguageMode(.v6)`), C++17 (`ReChordAnalyzerC`, `ReChordLoopMixC`), SwiftUI + `AVAudioEngine` + CoreAudio.
- **App Shell (`App/`):** Thin `ReChordApp.swift` (`<= 250` lines; composition lives in `ReChordAppContainer`), `Info.plist` (Prod `com.music.rechord`) & `Info-Preview.plist` (Preview `com.rechord.preview`, side-by-side install via `Config/Prod.xcconfig` / `Config/Preview.xcconfig`), `Localizable.xcstrings` (`2,428` keys × `20` locales), `PrivacyInfo.xcprivacy`, `Assets.xcassets`.
- **SwiftPM Targets (`Packages/ReChordKit/Package.swift` — 12 strictly acyclic targets):**
  - `ReChordCore`: Pure domain models (`Models/` incl. `PeqProfile`, `AutomixModels`, `FavoriteLocalArtist`, `AudioFidelity`, `ReleaseDateParser`), lyrics parsing & serialization (`Lyrics/` incl. `LyricsSerializer`), playback/matching (`PlaybackAndMatching/` incl. `PlaybackTuning`, `DetailTrackPlaybackResolver`, `SmartQueueOrderer`, `TrackMatcher`), security/deep links/DNS (`SecurityAndSystem/` incl. `AddonUrlCodec`), settings/stats/backups (`SettingsAndBackup/`) — zero UI/AVFoundation/Combine deps.
  - `ReChordSkinMath`: Pure Now Playing skin physics, gesture arbitration, and responsive chrome geometry (`VideoBoxLayoutMath`, `VinylPlatterPhysics`, `PosterRimGeometry`, `TapeReelsGeometry`, `SpeakerDriverGeometry`, `NowPlayingSheetMotionMath`, `LandscapeChromeLayoutMath`, `GestureNavigationMath`, `KeyboardDismissPolicy`) — depends only on `ReChordCore`, zero UI/AVFoundation/Combine deps.
  - `ReChordAnalyzerC`: C++17 offline audio analyzer (`rechord_analyzer.h`, IEEE-exact `-fno-fast-math`, `-ffp-contract=off`).
  - `ReChordLoopMixC`: C++17 lock-free real-time DSP, SPSC ring buffer, 20-slot SVF EQ / PEQ, LoopMix, DSD decimator (`rechord_dsp_rt.h`, `-fno-fast-math`, `Accelerate`), plus `rechord_objc_try.mm` ObjC exception bridge.
  - `ReChordDSP`: Swift 6 wrappers (`RealtimeDsp`, `AutoMixEngine`, `DsdEngine`, `TrackAnalyzer`, `ObjCExceptionGuard`).
  - `ReChordAudio`: `Engine/` (`ReChordPlayerEngine` split across focused extensions incl. `+Automix`, Speed/Pitch/Tuning, and Stop After This Track, `PersistedQueueStore`, `AudioSessionSupervisor`, `NowPlayingBridge`, `PlaybackRenderState`, `SkipSilenceProcessor`) and `Streaming/` (`RemoteStreamPlayer`, `ProgressiveLosslessStream`, `ProgressiveWebMOpusStream`, `CoreAudioOpusDecoder`, `WebMOpusDemuxer`, `StreamAudioCache`).
  - `ReChordLibrary`: `Scanner/` (`LocalLibraryScanner`, `CueSheetParser`, `PlaylistParser`, `TolerantFlacMetadataParser`), `Metadata/` (`AudioTagEditor` + `+Ogg`/`+Batch`, `LocalLyricsWriter`), `Artwork/` (`ArtworkCache`, `ArtworkPaletteExtractor`).
  - `ReChordNetwork`: `YouTube/`, `Providers/` (`JioSaavnClient`, `AddonClient`, `JavaScriptModuleRuntime`), `Coordinator/` (`OnlineMusicStore`, `StreamResolver`, `PlaylistLinkImporter` + `+Services`/`+Matching`, `PlaylistMembershipIndex`), `LyricsAndCanvas/`, `Downloads/`, `SelfHosted/` (`WebDAV`, `Jellyfin`), `Transport/` (`SecureDnsManager`), `Social/` (`DiscordOAuthClient`, `ListenBrainz`, `ListenTogether`).
  - `ReChordDesignSystem`: `Theme/`, `Components/` (incl. `SongInfoSheet`, `PlaylistLinkImportSheet`, `ReChordKeyboardDismiss`), and `Chrome/` (`NowPlayingSheetController`, `NowPlayingSheetGestureAndDock`, `PlayerOrientationController`) — zero `ReChordDSP` or Player/Feature dependencies.
  - `ReChordPlayerUI`: `Core/` (`NowPlayingView` + extensions, `NowPlayingSheetHost`, `AutomixStatusBadgeView`, `AudioOutputSheet`, `AudioPipelineSheet`, `AudioPipelineVerdictHelpers`, `EqualizerSheet`, `PeqEditorSection`, `SpeedAndPitchSheet`, `QueueSheet`), `LyricsAndVideo/` (`SyncedLyricsView`, `MusicVideoPlayerView`, `CanvasArtworkPlayerView`), `Skins/` (`Vinyl`, `Poster` incl. `PosterAutoMixOverlay` & `PosterLyricsLayoutEngine`, `TapeDeck`, `Speaker`, `Shared` incl. `AudioQualityTierBadge`).
  - `ReChordFeatureUI`: `Home/`, `Library/`, `LocalMusic/` (incl. `LocalBatchTagEditorSheet`), `Search/`, `Settings/` (incl. `AutomixSettingsView`), `Integrations/`, `Replay/`.
  - `ReChordUI`: Thin composition root (`ReChordRootView.swift` + `AppContainer/ReChordAppContainer.swift`) wiring `ReChordDesignSystem`, `ReChordPlayerUI`, and `ReChordFeatureUI`.
- **Tests (`Packages/ReChordKit/Tests/`):** Swift Testing (`import Testing`, `667` tests across `ReChordCoreTests`, `ReChordDSPTests`, `ReChordLibraryTests`, `ReChordAudioTests`, `ReChordNetworkTests`), including automated `ArchitectureGuardrailTests` and 20-locale `LocalizableCatalogTests`.

## Preferred Build & Verification Commands
Inside Xcode, prefer `xcode-tools` MCP tools (`XcodeRead`, `XcodeWrite`, `XcodeGrep`, `XcodeGlob`, `XcodeRefreshCodeIssuesInFile`, `BuildProject`, `DocumentationSearch`, `RunSomeTests`, `RunAllTests`) before shell commands.
- **Fast file diagnostics:** `XcodeRefreshCodeIssuesInFile`
- **Full app build:** `BuildProject` (scheme `ReChord`)
- **Latest Apple API lookup:** `DocumentationSearch` (always check before using Liquid Glass, `FoundationModels`, or new SwiftUI APIs)
- **CLI SwiftPM tests:** `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --package-path Packages/ReChordKit`
- **Sideload IPA (unsigned Release, Prod or Preview):** `./scripts/build-sidestore-ipa.sh` (`--channel preview` for `com.rechord.preview`)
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
- **Automated Architecture Guardrails (`ArchitectureGuardrailTests`):** Enforced on every `swift test` and `ios-check.yml` run:
  - Every `.swift` file in `Packages/ReChordKit/Sources/` and `Packages/ReChordKit/Tests/` stays **strictly `< 1,000` lines**; `App/ReChordApp.swift` stays **`<= 250` lines**. Split into domain sibling/extension files before crossing the cap.
  - Multi-folder targets (`ReChordCore`, `ReChordAudio`, `ReChordLibrary`, `ReChordNetwork`, `ReChordDesignSystem`, `ReChordPlayerUI`, `ReChordFeatureUI`) stay organized in domain subfolders with zero loose root Swift files.
  - `ReChordCore` and `ReChordSkinMath` remain free of `SwiftUI`, `UIKit`, `AppKit`, `AVFoundation`, `AVFAudio`, `AVKit`, `MediaPlayer`, and `Combine`.
  - Target dependencies remain strictly acyclic (`DesignSystem → PlayerUI → FeatureUI → ReChordUI`; zero UI imports in non-UI targets; zero `Combine` in production sources).
- **Strict Real-Time Audio Safety:** Zero heap allocations, zero blocking locks, zero disk/network calls inside C++17 `*_process` / `*_read` / `*_write` callbacks or `AVAudioEngine` render blocks.
- **Strict C++ Math Flags:** Keep `-fno-fast-math` on `ReChordAnalyzerC` (`-ffp-contract=off`) and `ReChordLoopMixC` (exact IEEE). Do not add `-ffast-math` to analysis or DSD code.
- **Secrets & User Data:** Never hardcode credentials, tokens, or private base URLs. Store secrets only in `KeychainStore`. Never break `ReChordBackupCodec` v1 compatibility or discard user bookmarks/downloads/settings.
- **Localization:** Whenever adding or renaming user-facing strings, update `App/Localizable.xcstrings` for all `20` locales (`de`, `en`, `es`, `fr`, `he`, `hi`, `id`, `it`, `ja`, `ko`, `pl`, `pt`, `ru`, `th`, `tr`, `vi`, `zh-HK`, `zh-Hans`, `zh-Hant`, `zh-TW`). Verified across all 4 UI targets + `App/` by `LocalizableCatalogTests`.
- **Deployment Target:** `ReChord.xcodeproj/project.pbxproj` (project + app target Debug/Release), `Config/Base.xcconfig`, and `Package.swift` are aligned on **iOS 18.0** (`.iOS(.v18)` / `.macOS(.v15)`). Guard any post-iOS 18 APIs with `#available` / `@available` checks.

## Documentation Map
Read the matching doc before editing files in its area:
- **Quickstart & Build:** [README.md](README.md)
- **Architecture & Concurrency:** [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)
- **Audio, Video & C++17 DSP:** [docs/AUDIO-DSP-RULES.md](docs/AUDIO-DSP-RULES.md)
- **UI, Themes & Design Parity (Canonical):** [docs/UI-SWIFTUI-RULES.md](docs/UI-SWIFTUI-RULES.md)
- **Data, Network, Library & Local Files:** [docs/DATA-NETWORK-LIBRARY.md](docs/DATA-NETWORK-LIBRARY.md)
- **Testing, Simulator QA & Release:** [docs/TESTING-AND-RELEASE.md](docs/TESTING-AND-RELEASE.md)
