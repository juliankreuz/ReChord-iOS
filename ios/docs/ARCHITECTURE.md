# ReChord iOS Architecture & Concurrency Guide

This document defines the module boundaries, ownership model, Swift 6 concurrency rules, and Android-to-iOS mapping for `ios/`. Read alongside [AGENTS.md](../AGENTS.md).

## Module Dependency Graph

```text
ReChordApp (App/)
  └── ReChordUI
        ├── ReChordCore
        ├── ReChordDSP ──► ReChordCore, ReChordAnalyzerC, ReChordLoopMixC
        ├── ReChordAudio ──► ReChordCore, ReChordDSP
        ├── ReChordLibrary ──► ReChordCore
        └── ReChordNetwork ──► ReChordCore
```

Keep dependencies strictly acyclic:
- `ReChordCore` must stay free of `SwiftUI`, `UIKit`, `AVFoundation`, and network clients so it compiles and tests fast on both iOS and macOS.
- `ReChordAnalyzerC` and `ReChordLoopMixC` expose pure C ABIs (`include/rechord_analyzer.h`, `include/rechord_dsp_rt.h`) over shared C++17 code in repo-root `native/` and `native/third_party/`.
- Never import `ReChordUI` into `Core`, `DSP`, `Audio`, `Library`, or `Network`.

## Module Responsibilities & Key Types

| Target | Key Types | Role |
| | | |
| `ReChordCore` | `AppSettings`, `QueueEngine`, `QueueState`, `AudioFidelity`, `EqLayout`, `EqCurve`, `EqualizerPreset`, `KeychainStore`, `LyricsParser`, `LyricLine`, `ListeningStatsStore`, `ReChordBackupCodec`, `ReChordBackupFile` | Domain models, enums (`AppMode`, `NowPlayingSkin`, `VinylFinish`, `TapeDeckFinish`, `StreamingAudioQuality`), persistence schemas |
| `ReChordAnalyzerC` | `ReChordAnalysisResultC`, `rechord_resample_mono` | Offline C++17 audio analysis (tempo, beats, phrases, mel/vocal spectrogram, loudness) |
| `ReChordLoopMixC` | `ReChordRingBuffer`, `ReChordEqEngine`, `ReChordEqSlotC` | Real-time lock-free SPSC ring buffer, 15-slot SVF EQ + PeakLimiter, LoopMix renderer, DSD decimator |
| `ReChordDSP` | `RealtimeEqualizer`, `AudioRingBuffer`, `SpectrumAnalyzer`, `AtomicTransportCounters`, `DsdFormat`, `DsdPcmDecimator`, `DoPFramer`, `TrackAnalyzer`, `AutoMixPlanner`, `LoopMixRendererBridge` | Safe Swift 6 wrappers over C++17 DSP |
| `ReChordAudio` | `ReChordPlayerEngine`, `PlaybackClock`, `AudioSessionSupervisor`, `AudioRouteSnapshot`, `NowPlayingBridge`, `RemoteCommandHandlers`, `PlaybackRenderState`, `AudioTrackDecoder`, `RemoteStreamPlayer` | Dual-deck playback, route/interruption monitoring, lock-screen controls, HLS/MP4 streaming |
| `ReChordLibrary` | `LocalLibraryScanner`, `LocalLibraryStore`, `BookmarkedFolder`, `LocalAlbumGroup`, `LocalLibrarySnapshot`, `CueSheetParser`, `PlaylistParser`, `AudioTagEditor`, `ArtworkCache` | Folder scanning, security-scoped bookmarks, `.cue`/`.m3u8`/`.pls`, metadata editing, artwork cache |
| `ReChordNetwork` | `InnerTubeClient`, `JioSaavnClient`, `AddonClient`, `JavaScriptModuleRuntime`, `StreamResolver`, `OnlineMusicStore`, `LyricsService`, `LyricsStore`, `DownloadStore`, `WebDAVClient`, `RemoteLibraryStore`, `ListenBrainzClient`, `ListenTogetherStore` | Online streaming, open add-ons sandbox, lyrics fetching, downloads, WebDAV, scrobbling, Listen Together |
| `ReChordUI` | `ReChordRootView`, `HomeView`, `LibraryView`, `LocalMusicView`, `SearchView`, `NowPlayingView`, `VinylSkinView`, `PosterSkinView`, `TapeDeckSkinView`, `MusicVideoPlayerView`, `SyncedLyricsView`, `SettingsView`, `SettingsSubmenus`, `EqualizerSheet`, `AudioPipelineSheet`, `QueueSheet`, `SongActionsMenu`, `SongArtworkView`, `ReChordTheme` | Monochrome + Liquid Glass SwiftUI presentation layer |

## Android → iOS Concept Mapping

| Android Concept | iOS Equivalent |
| | |
| `StateFlow` / `MutableStateFlow` | `@Observable` stores (UI state) + `actor` isolation (async I/O) |
| Coroutines (`viewModelScope`, `IO`, `Default`) | Swift structured concurrency (`Task`, `async let`, `TaskGroup`, `.task` modifier) |
| `PlaybackService` + dual ExoPlayers | `ReChordPlayerEngine` + `RemoteStreamPlayer` + `AudioSessionSupervisor` |
| `MediaSession` / notification controls | `NowPlayingBridge` (`MPNowPlayingInfoCenter` / `MPRemoteCommandCenter`) |
| `EncryptedSharedPreferences` | `KeychainStore` |
| `strings.xml` (20 catalogs) | `App/Localizable.xcstrings` (`1,672` keys × `20` locales) |
| `BackupFile` v1 (`Backup.kt`) | `ReChordBackupFile` + `ReChordBackupCodec` |
| `Theme.kt` | `ReChordTheme.swift` |
| `Haze` blur / Liquid Glass | Native SwiftUI materials / Liquid Glass (honoring `reduceDynamicBlur` & `reduceAnimation`) |
| `SettingsSheet.kt` | `SettingsView.swift` + `SettingsSubmenus.swift` |
| `SongActionsMenu.kt` | `SongActionsMenu.swift` |
| `LocalMediaRepository.kt` | `LocalLibraryScanner.swift` + `LocalLibraryStore` |
| `AddonSource.kt` / `AddonClient.kt` | `AddonClient.swift` + `JavaScriptModuleRuntime.swift` |
| `StreamResolver.kt` | `StreamResolver.swift` |

## Swift 6 Concurrency & State Rules
- **Strict Concurrency:** All targets compile with `.swiftLanguageMode(.v6)`. Prefer value types (`struct` / `enum`) conforming to `Sendable` and `Equatable`.
- **Single Write Owner:** Keep state mutations inside the owning store or `actor`. Expose read-only computed views or controlled mutating methods—do not scatter duplicate state across SwiftUI views.
- **Avoid Combine:** Use Swift `async`/`await`, `AsyncStream`, and `@Observable` instead of introducing Combine pipelines.
- **Cancellation Hygiene:** Always check or propagate `Task.isCancelled` / `CancellationError` in async fetchers and library scans. Do not swallow `CancellationError` in broad `catch` blocks. Guard late async results against current track ID, route snapshot, or account identity so stale results never overwrite active state.
- **Main Thread Hygiene:** Never perform disk scanning, file hashing, image decoding, tag rewriting, or synchronous networking on `@MainActor`.
- **Bounded Fan-Out & Singleflight:** Never spawn unbounded `withTaskGroup` child tasks over thousands of tracks. Coalesce concurrent identical network/artwork/resolver fetches by key.
- **`@unchecked Sendable` Gate:** Only use `@unchecked Sendable` on explicit lock-free/C-backed wrappers (such as `RealtimeEqualizer`, `AudioRingBuffer`, `DsdPcmDecimator`, `LoopMixRendererBridge`, `SpectrumAnalyzer`, `AtomicTransportCounters`) with documented thread ownership.
- **Mode Isolation:** Respect `AppMode` (`Online & Local` vs `Local Only`) end-to-end. Hide online-only tabs/settings (`Home`, `Downloads`, `Content Preferences`) and prevent local playback from leaking into online history or quality-upgrade paths.

## File Size & Split Guidance
- Aim to split files crossing ~400–500 lines or mixing unrelated layers before adding substantial new features.
- Current large files (read in targeted line ranges, never rewrite whole files casually):
  - `ReChordUI/Screens/SettingsView.swift` (`~2,145` lines)
  - `ReChordUI/Player/NowPlayingView.swift` (`~1,401` lines)
  - `ReChordAudio/ReChordPlayerEngine.swift` (`~839` lines)
  - `ReChordCore/LyricsModels.swift` (`~815` lines)
  - `ReChordUI/Screens/AddonsAndDownloadsView.swift` (`~790` lines)
  - `ReChordUI/Screens/LocalMusicView.swift` (`~739` lines)
  - `ReChordUI/Screens/SettingsSubmenus.swift` (`~677` lines)
  - `ReChordUI/Player/SyncedLyricsView.swift` (`~648` lines)
  - `ReChordUI/Components/SongActionsMenu.swift` (`~641` lines)

## Intentionally Omitted Features & Policy Parity
Matches repo-root [`docs/UPSTREAM-SYNC-POLICY.md`](../../docs/UPSTREAM-SYNC-POLICY.md):
- **No Radio Bottom Tab:** Radio lives under Home below Explore (toggleable section), never as a 5th bottom tab.
- **No Seasonal / Festive Overlays:** Keep **Obsidian Vinyl R** branding consistent year-round.
- **No Manual YouTube Premium Audio Toggle:** Keep audio quality/auth handling automatic and account-safe.
- **AutoMix Artwork Transitions:** Gate strictly to the **Default** Now Playing skin when Video Mode and layout previews are inactive (off on Vinyl, Poster, Tape Deck, and Video Mode).
- **Bundled / Offline-Safe Behavior:** Avoid reintroducing brittle external downloads for core audio analysis features.

## Known Project Constraints (Verify Before Changing)
- **Deployment Target Mismatch:** `ReChord.xcodeproj/project.pbxproj` sets `IPHONEOS_DEPLOYMENT_TARGET = 18.0` at project level and `27.0` on the app target, while `Package.swift` declares `.iOS(.v18)` / `.macOS(.v15)`. Reconcile only when explicitly authorized.
- **Single App ID Sideloading:** Keep the app free of unnecessary App Extensions / PlugIns so free Apple ID sideloading (SideStore/AltStore) continues to consume only 1 App ID.
- **No UI Test Target Yet:** All 5 SwiftPM test targets are unit/integration tests; add an `XCUIAutomation` target only when requested.
