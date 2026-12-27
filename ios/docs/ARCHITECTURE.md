# ReChord iOS Architecture & Concurrency Guide

This document defines the module boundaries, ownership model, Swift 6 concurrency rules, and Android-to-iOS mapping for `ios/`. Read alongside [AGENTS.md](../AGENTS.md).

## Module Dependency Graph

```text
ReChordApp (App/ReChordApp.swift <= 250 lines)
  └── ReChordUI (ReChordRootView + ReChordAppContainer)
        ├── ReChordFeatureUI (Home, Library, LocalMusic, Search, Settings, Integrations, Replay)
        │     ├── ReChordPlayerUI (NowPlayingView, 5 Skins, Lyrics & Music Video)
        │     │     ├── ReChordDesignSystem (Theme, Components, Sheet Chrome & Orientation)
        │     │     └── ReChordDSP ──► ReChordCore, ReChordAnalyzerC, ReChordLoopMixC
        │     └── ReChordDesignSystem
        ├── ReChordAudio ──► ReChordCore, ReChordDSP
        ├── ReChordLibrary ──► ReChordCore
        ├── ReChordNetwork ──► ReChordCore
        ├── ReChordSkinMath ──► ReChordCore
        └── ReChordCore (pure domain, zero UI/AVFoundation/Combine deps)
```

Keep dependencies strictly acyclic (enforced automatically by `ArchitectureGuardrailTests`):
- `ReChordCore` and `ReChordSkinMath` must stay free of `SwiftUI`, `UIKit`, `AppKit`, `AVFoundation`, `AVFAudio`, `AVKit`, `MediaPlayer`, `Combine`, and network clients so they compile and test fast on both iOS and macOS.
- `ReChordAnalyzerC` and `ReChordLoopMixC` expose pure C ABIs (`include/rechord_analyzer.h`, `include/rechord_dsp_rt.h`) over shared C++17 code in repo-root `native/` and `native/third_party/`.
- Never import any UI target (`ReChordDesignSystem`, `ReChordPlayerUI`, `ReChordFeatureUI`, `ReChordUI`) into `Core`, `SkinMath`, `DSP`, `Audio`, `Library`, or `Network`.
- Keep UI layering one-way: `ReChordDesignSystem` → `ReChordPlayerUI` → `ReChordFeatureUI` → `ReChordUI`. Cross-layer sheets (such as `ListenTogetherView` and `TagEditorSheet` presented from `NowPlayingView`) are injected as view-builder closures by `ReChordRootView`.

## Module Responsibilities & Key Types

| Target | Key Folders / Types | Role |
| --- | --- | --- |
| `ReChordCore` | `Models/`, `Lyrics/`, `PlaybackAndMatching/`, `SecurityAndSystem/`, `SettingsAndBackup/` (`AppSettings`, `ReChordVersion`, `ReChordSafeMath`, `ReChordDeepLink`, `AddonUrlCodec`, `SecureDnsConfig`, `StreamFormatProbe`, `QueueEngine`, `DetailTrackPlaybackResolver`, `PlaybackTuning`, `SmartQueueOrderer`, `TrackMatcher`, `AutomixModels`, `FavoriteLocalArtist`, `AudioFidelity`, `ReleaseDateParser`, `Equalizer`, `PeqProfile`, `KeychainStore`, `LibrarySort`, `LyricsParser`, `LyricsSerializer`, `ImportedPlaylistStore`, `ListeningStatsStore`, `ReChordBackupCodec`) | Pure domain models, enums, safe numeric/time helpers, full release-date parsing/sorting, DSD software-volume fidelity assessment, 20-band PEQ & Speed/Pitch/Tuning math, AutoMix & Camelot queue logic, filtered-detail queue resolution, add-on share codec, format probing, persistence & backup v1 schemas |
| `ReChordSkinMath` | `VideoBoxLayoutMath`, `VinylPlatterPhysics`, `PosterRimGeometry`, `PosterExpressiveMath`, `TapeReelsGeometry`, `SpeakerDriverGeometry`, `SpeakerSpringPhysics`, `NowPlayingSheetMotionMath`, `LandscapeChromeLayoutMath`, `GestureNavigationMath`, `KeyboardDismissPolicy`, `PlayerOrientationOverride` | Pure geometry, physics, gesture arbitration, keyboard-dismissal policy, and responsive chrome math for all 5 Now Playing skins |
| `ReChordAnalyzerC` | `ReChordAnalysisResultC`, `rechord_resample_mono` | Offline C++17 audio analysis (tempo, beats, phrases, mel/vocal spectrogram, loudness; IEEE-exact `-fno-fast-math -ffp-contract=off`) |
| `ReChordLoopMixC` | `ReChordRingBuffer`, `ReChordEqEngine`, `ReChordEqSlotC`, `rechord_objc_try_block` | Real-time lock-free SPSC ring buffer, 20-slot SVF EQ / PEQ + PeakLimiter, LoopMix renderer, DSD decimator (`-fno-fast-math`, `Accelerate`), and `NS_NOESCAPE` ObjC exception bridge |
| `ReChordDSP` | `RealtimeEqualizer`, `AudioRingBuffer`, `SpectrumAnalyzer`, `AtomicTransportCounters`, `DsdFormat`, `DsdPcmDecimator`, `DoPFramer`, `TrackAnalyzer`, `AutoMixPlanner`, `LoopMixRendererBridge`, `ReChordObjCExceptionGuard` | Safe Swift 6 wrappers over C++17 DSP and ObjC exception guards |
| `ReChordAudio` | `Engine/` (`ReChordPlayerEngine` + focused extensions incl. `+Automix`, Speed/Pitch/Tuning, & Stop After This Track, `PersistedQueueStore`, `PlaybackClock`, `AudioSessionSupervisor`, `NowPlayingBridge`, `PlaybackRenderState`, `SkipSilenceProcessor`), `Streaming/` (`RemoteStreamPlayer`, `ProgressiveLosslessStream`, `ProgressiveWebMOpusStream`, `CoreAudioOpusDecoder`, `WebMOpusDemuxer`, `StreamAudioCache`) | Dual-deck playback, 20-band PEQ, Speed/Pitch/Concert Tuning, AutoMix transitions, cold-start paused queue persistence (`queue_state_v1.json`), route/interruption monitoring & native clock matching, lock-screen controls, HLS/MP4/lossless/WebM-Opus streaming |
| `ReChordLibrary` | `Scanner/` (`LocalLibraryScanner`, `TolerantFlacMetadataParser`, `CueSheetParser`, `PlaylistParser`), `Metadata/` (`AudioTagEditor` + `+Ogg`/`+Batch`, `LocalLyricsWriter`), `Artwork/` (`ArtworkCache`, `ArtworkPaletteExtractor`) | Folder scanning, tolerant FLAC parsing, security-scoped bookmarks, `.cue`/`.m3u8`/`.pls`, single & bulk album tag editing (`MP3`/`FLAC`/`M4A`/`M4B`/`ALAC`/`OGG`/`Opus`), local lyrics writing (`.lrc`/`.txt`, FLAC VorbisComment, MP3 ID3v2), artwork cache |
| `ReChordNetwork` | `YouTube/`, `Providers/` (`JioSaavnClient`, `AddonClient`, `JavaScriptModuleRuntime`), `Coordinator/` (`OnlineMusicStore`, `StreamResolver`, `PlaylistLinkImporter` + `+Services`/`+Matching`, `PlaylistMembershipIndex`), `LyricsAndCanvas/`, `Downloads/`, `SelfHosted/` (`WebDAV`, `Jellyfin`), `Transport/` (`SecureDnsManager`), `Social/` (`DiscordOAuthClient`, `ListenBrainz`, `ListenTogether`) | Online streaming, playlist CRUD/privacy & cover upload, 5-service playlist link import (Spotify/Qobuz/Deezer/Apple/YouTube) with positive-only singleflight match cache, open add-ons sandbox & 429 cooldown, lyrics & romanization, Secure DNS (DoH), Discord OAuth2 PKCE, downloads, WebDAV, Jellyfin, scrobbling, Listen Together |
| `ReChordDesignSystem` | `Theme/` (`ReChordTheme`), `Components/` (`MiniPlayerAccessory`, `SongActionsMenu`, `SongInfoSheet`, `PlaylistLinkImportSheet`, `ReChordKeyboardDismiss`, `SongArtworkView`, `MeshBackdropView`, `DetailHeroHeader`, `SettingsPrimitives`, `AirPlayRoutePicker`, `ReChordL10n`, `PlaylistPickerSheet`, `SquareCropSheet`), `Chrome/` (`NowPlayingSheetController`, `NowPlayingSheetGestureAndDock`, `PlayerOrientationController`) | Shared Liquid Glass design tokens, reusable UI components, interactive sheet motion (incl. interruption reconciliation) & orientation chrome |
| `ReChordPlayerUI` | `Core/` (`NowPlayingView` + extensions, `NowPlayingSheetHost`, `AutomixStatusBadgeView`, `AudioOutputSheet`, `AudioPipelineSheet`, `AudioPipelineVerdictHelpers`, `EqualizerSheet`, `PeqEditorSection`, `SpeedAndPitchSheet`, `QueueSheet`), `LyricsAndVideo/` (`SyncedLyricsView`, `MusicVideoPlayerView`, `CanvasArtworkPlayerView`), `Skins/` (`Vinyl`, `Poster` incl. `PosterAutoMixOverlay` & `PosterLyricsLayoutEngine`, `TapeDeck`, `Speaker`, `Shared` incl. `AudioQualityTierBadge`) | Now Playing experience, unified fixed-height quality tier badge, 5 skins, 3-way Equalizer (incl. 20-band PEQ), Speed & Pitch sheet, live AutoMix badge & overview, DSD software-volume pipeline verdict, skin appearance editors, multi-layer synced lyrics & Music Video |
| `ReChordFeatureUI` | `Home/`, `Library/`, `LocalMusic/` (incl. `LocalBatchTagEditorSheet`), `Search/`, `Settings/` (incl. `AutomixSettingsView`), `Integrations/`, `Replay/` | Tab screens, Favorite Local Artists shelf, bulk album tag editor, detail pages (with context-preserving filtered search), Settings hub & submenus, Listen Together, Replay, account & remote library integrations |
| `ReChordUI` | `ReChordRootView.swift`, `AppContainer/ReChordAppContainer.swift` | Thin app composition root owning store lifecycle, deep-link routing, and cross-target sheet wiring |

## Android → iOS Concept Mapping

| Android Concept | iOS Equivalent |
| --- | --- |
| `StateFlow` / `MutableStateFlow` | `@Observable` stores (UI state) + `actor` isolation (async I/O) |
| Coroutines (`viewModelScope`, `IO`, `Default`) | Swift structured concurrency (`Task`, `async let`, `TaskGroup`, `.task` modifier) |
| `PlaybackService` + dual ExoPlayers | `ReChordPlayerEngine` + `RemoteStreamPlayer` + `ProgressiveLosslessStream` + `ProgressiveWebMOpusStream` + `AudioSessionSupervisor` |
| `QueueStore.kt` | `ReChordAudio/Engine/PersistedQueueStore.swift` (`queue_state_v1.json`) |
| `MediaSession` / notification controls | `NowPlayingBridge` (`MPNowPlayingInfoCenter` / `MPRemoteCommandCenter`) |
| `EncryptedSharedPreferences` | `KeychainStore` |
| `strings.xml` (20 catalogs) | `App/Localizable.xcstrings` (`2,428` keys × `20` locales) |
| `BackupFile` v1 (`Backup.kt`) | `ReChordBackupFile` + `ReChordBackupCodec` |
| `Theme.kt` | `ReChordDesignSystem/Theme/ReChordTheme.swift` |
| `Haze` blur / Liquid Glass | Native SwiftUI materials / Liquid Glass (honoring `reduceDynamicBlur` & `reduceAnimation`) |
| `SettingsSheet.kt` / `AutomixSettingsScreen.kt` | `ReChordFeatureUI/Settings/` (`SettingsView` + focused submenu files incl. `AutomixSettingsView`) |
| `SongActionsMenu.kt` | `ReChordDesignSystem/Components/SongActionsMenu.swift` + `PlaylistPickerSheet.swift` + `SongInfoSheet.swift` |
| `LocalMediaRepository.kt` | `ReChordLibrary/Scanner/LocalLibraryScanner.swift` + `LocalLibraryStore` |
| `AddonSource.kt` / `AddonClient.kt` / `AddonUrlCodec.kt` | `ReChordCore/SecurityAndSystem/AddonUrlCodec.swift` + `ReChordNetwork/Providers/AddonClient.swift` + `JavaScriptModuleRuntime.swift` |
| `StreamResolver.kt` | `ReChordNetwork/Coordinator/StreamResolver.swift` |
| OkHttp DoH (`SecureDns`) | `SecureDnsConfig` + `SecureDnsManager` (`NWParameters.PrivacyContext.default`) |
| Discord Social SDK OAuth2 PKCE | `DiscordOAuthClient` + `ASWebAuthenticationSession` (`rechord-auth://discord/callback`) |
| Deep Links (`Intent` URI filters) | `ReChordDeepLink` + `rechord://` URL scheme (`App/Info.plist` → `ReChordAppContainer` → `ReChordRootView`) |

## Swift 6 Concurrency & State Rules
- **Strict Concurrency:** All targets compile with `.swiftLanguageMode(.v6)`. Prefer value types (`struct` / `enum`) conforming to `Sendable` and `Equatable`.
- **Single Write Owner:** Keep state mutations inside the owning store or `actor`. Expose read-only computed views or controlled mutating methods—do not scatter duplicate state across SwiftUI views.
- **Avoid Combine:** Use Swift `async`/`await`, `AsyncStream`, and `@Observable` instead of introducing Combine pipelines (enforced by `ArchitectureGuardrailTests`).
- **Cancellation Hygiene:** Always check or propagate `Task.isCancelled` / `CancellationError` in async fetchers and library scans. Do not swallow `CancellationError` in broad `catch` blocks. Guard late async results against current track ID, route snapshot, or account identity so stale results never overwrite active state.
- **Main Thread Hygiene:** Never perform disk scanning, file hashing, image decoding, tag rewriting, or synchronous networking on `@MainActor`.
- **Bounded Fan-Out & Singleflight:** Never spawn unbounded `withTaskGroup` child tasks over thousands of tracks. Coalesce concurrent identical network/artwork/resolver fetches by key.
- **`@unchecked Sendable` Gate:** Only use `@unchecked Sendable` on explicit lock-free/C-backed wrappers (such as `RealtimeEqualizer`, `AudioRingBuffer`, `DsdPcmDecimator`, `LoopMixRendererBridge`, `SpectrumAnalyzer`, `AtomicTransportCounters`) with documented thread ownership.
- **Mode Isolation:** Respect `AppMode` (`Online & Local` vs `Local Only`) end-to-end. Hide online-only tabs/settings (`Home`, `Downloads`, `Content Preferences`), purge online queue items when switching to `Local Only`, block online `rechord://` deep links with a localized alert, and prevent local playback from leaking into online history or quality-upgrade paths.

## File Size & Split Guidance
- **Hard automated cap (`ArchitectureGuardrailTests`):** Every Swift file in `Packages/ReChordKit/Sources/` and `Packages/ReChordKit/Tests/` must stay **strictly `< 1,000` lines**, and `App/ReChordApp.swift` must stay **`<= 250` lines**.
- **Proactive split target:** Aim to split files crossing ~400–600 lines or mixing unrelated layers before adding substantial new features.
- **Folder organization:** Multi-folder targets keep files grouped in domain subfolders with zero loose root Swift files.

## Intentionally Omitted Features & Policy Parity
Matches repo-root [`docs/UPSTREAM-SYNC-POLICY.md`](../../docs/UPSTREAM-SYNC-POLICY.md):
- **No Radio Bottom Tab:** Radio lives under Home below Explore (toggleable section), never as a 5th bottom tab.
- **No Seasonal / Festive Overlays:** Keep **Obsidian Vinyl R** branding consistent year-round.
- **No Manual YouTube Premium Audio Toggle:** Keep audio quality/auth handling automatic and account-safe.
- **AutoMix Artwork Transitions:** Gate strictly to the **Default** Now Playing skin when Video Mode and layout previews are inactive (off on Vinyl, Poster, Tape Deck, Speaker, and Video Mode).
- **Bundled / Offline-Safe Behavior:** Avoid reintroducing brittle external downloads for core audio analysis features.

## Known Project Constraints (Verify Before Changing)
- **Deployment Target:** `ReChord.xcodeproj/project.pbxproj` (project + app target Debug/Release), `Config/Base.xcconfig`, and `Package.swift` (`.iOS(.v18)` / `.macOS(.v15)`) are aligned on **iOS 18.0**.
- **Side-by-Side Prod & Preview Flavors:** Controlled via `Config/Prod.xcconfig` (`com.music.rechord`) and `Config/Preview.xcconfig` (`com.rechord.preview`) without duplicating Xcode targets.
- **Single App ID Sideloading:** Keep the app free of unnecessary App Extensions / PlugIns so free Apple ID sideloading (SideStore/AltStore) continues to consume only 1 App ID.
- **No UI Test Target Yet:** All 5 SwiftPM test targets are unit/integration tests; add an `XCUIAutomation` target only when requested.
