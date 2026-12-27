# ReChord iOS

Native SwiftUI, `AVAudioEngine`, CoreAudio, and C++17 DSP port of ReChord (`v1.32.6`). Licensed under GNU GPL-3.0-or-later (see `LICENSE` and `NOTICE` in the repository root).

## Requirements
- Xcode with Swift 6.2 tools (`swift-tools-version: 6.2` in `Packages/ReChordKit/Package.swift`).
- macOS 15+ (for running SwiftPM unit tests locally) and iOS 18+ SDK.
- Optional: Apple Developer Program account for TestFlight uploads (free Apple ID sideloading works via SideStore/AltStore).

> **Deployment target:** `ReChord.xcodeproj/project.pbxproj` (project + app target Debug/Release), `Config/Base.xcconfig`, and `ReChordKit/Package.swift` are aligned on **iOS 18.0** (`.iOS(.v18)` / `.macOS(.v15)`).

## Project Layout

| Path | Responsibility |
| --- | --- |
| `App/` | Thin SwiftUI app entry (`ReChordApp.swift`), `Info.plist` (Prod `com.music.rechord`) & `Info-Preview.plist` (Preview `com.rechord.preview`), `Localizable.xcstrings` (`2,428` keys × `20` locales), `PrivacyInfo.xcprivacy`, `Assets.xcassets` |
| `Config/` | `Base.xcconfig`, `Prod.xcconfig` & `Preview.xcconfig` for side-by-side Prod/Preview builds without duplicating Xcode targets |
| `Packages/ReChordKit/Sources/ReChordCore/` | Pure domain models (`PeqProfile`, `AutomixModels`, `FavoriteLocalArtist`, `AudioFidelity`, `ReleaseDateParser`), `ReChordVersion`, `ReChordSafeMath`, `ReChordDeepLink`, `AddonUrlCodec`, `AppSettings`, `SecureDnsConfig`, `StreamFormatProbe`, EQ/PEQ curves, `PlaybackTuning`, `DetailTrackPlaybackResolver`, `LibrarySort`, `TrackMatcher`, `SmartQueueOrderer`, `ImportedPlaylistStore`, lyrics parser & serializer, queue engine, Keychain, Replay stats & backups |
| `Packages/ReChordKit/Sources/ReChordSkinMath/` | Pure Now Playing skin physics, gesture arbitration, keyboard-dismissal policy, and responsive chrome geometry (zero UI/AVFoundation deps) |
| `Packages/ReChordKit/Sources/ReChordAnalyzerC/` | C++17 offline audio analyzer (`-fno-fast-math`, `-ffp-contract=off`, exact IEEE) |
| `Packages/ReChordKit/Sources/ReChordLoopMixC/` | C++17 lock-free real-time DSP, ring buffer, 20-slot SVF EQ / PEQ, LoopMix, DSD decimator (`-fno-fast-math`, `Accelerate`), plus `rechord_objc_try.mm` ObjC exception bridge |
| `Packages/ReChordKit/Sources/ReChordDSP/` | Swift 6 bridges over `ReChordAnalyzerC` and `ReChordLoopMixC` (incl. `ObjCExceptionGuard`) |
| `Packages/ReChordKit/Sources/ReChordAudio/` | `AVAudioEngine` dual-deck playback, 20-band PEQ, Speed/Pitch/Tuning, AutoMix transitions, Stop After This Track, `PersistedQueueStore` (cold-start paused queue restore), CoreAudio route supervision & native clock matching, Now Playing bridge, HLS/MP4, remote lossless, and WebM/Opus streaming |
| `Packages/ReChordKit/Sources/ReChordLibrary/` | Local folder scanning, tolerant FLAC parsing, security-scoped bookmarks, `.cue`/`.m3u8`/`.pls`, single & bulk album tag editor (`AudioTagEditor` + `+Ogg`/`+Batch` for MP3/FLAC/M4A/M4B/ALAC/OGG/Opus), local lyrics sidecar & embedded writer (`.lrc`/`.txt`, FLAC VorbisComment, MP3 ID3v2, Ogg Vorbis/Opus), artwork cache |
| `Packages/ReChordKit/Sources/ReChordNetwork/` | YouTube Music InnerTube (with playlist CRUD, privacy & custom cover upload), 5-service `PlaylistLinkImporter` (Spotify incl. private `sp_dc`, Qobuz, Deezer, Apple Music, YouTube Music), JioSaavn, open add-ons (`JavaScriptCore`, share links/codes & HTTP 429 cooldown), lyrics & romanization, Secure DNS (DoH), Discord OAuth2 PKCE, WebDAV, Jellyfin, downloads, Listen Together & scrobbling |
| `Packages/ReChordKit/Sources/ReChordDesignSystem/` | Monochrome + Liquid Glass design tokens, shared components (`MiniPlayer`, `SongActionsMenu`, `SongInfoSheet`, `PlaylistLinkImportSheet`, `ReChordKeyboardDismiss`), interactive sheet & orientation chrome |
| `Packages/ReChordKit/Sources/ReChordPlayerUI/` | Now Playing chrome, unified fixed-height `AudioQualityTierBadge`, 5 skins (**Default**, **Vinyl**, **Poster**, **Tape Deck**, **Speaker**), 3-way Equalizer (`12-Band` / `Tone Pad` / `20-Band Parametric EQ`), `SpeedAndPitchSheet`, live AutoMix badge & overview, skin appearance editors, multi-layer synced lyrics & Music Video |
| `Packages/ReChordKit/Sources/ReChordFeatureUI/` | Home, Library (including Favorite Local Artists), Local Music (including `LocalBatchTagEditorSheet` bulk album tag editor), Search, Settings hub & submenus (including AutoMix, Speed & Pitch, and Parametric EQ), Listen Together, Replay, account & remote library integrations |
| `Packages/ReChordKit/Sources/ReChordUI/` | Thin app composition root (`ReChordRootView` + `ReChordAppContainer`) |
| `Packages/ReChordKit/Tests/` | 5 Swift Testing targets (`663` tests across `ReChordCoreTests`, `ReChordDSPTests`, `ReChordLibraryTests`, `ReChordAudioTests`, `ReChordNetworkTests`) including automated `ArchitectureGuardrailTests` |
| `scripts/` | `build-sidestore-ipa.sh` (unsigned sideload IPA, Prod/Preview), `generate-altstore-source.py` (AltStore/SideStore feed JSON), and `publish-testflight.sh` (App Store Connect upload) |
| `docs/` | Detailed iOS engineering rules and checklists |

## Building & Testing

### In Xcode
Open `ReChord.xcodeproj` (or your local workspace), select the `ReChord` scheme, and build/run on an iOS Simulator or device. Package targets (`ReChordCore`, `ReChordSkinMath`, `ReChordDSP`, `ReChordAudio`, `ReChordLibrary`, `ReChordNetwork`, `ReChordDesignSystem`, `ReChordPlayerUI`, `ReChordFeatureUI`, `ReChordUI`) are also available for targeted builds.

### From CLI
```bash
# Run all SwiftPM unit tests (macOS 15+ host)
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --package-path Packages/ReChordKit

# Run a single test target
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --package-path Packages/ReChordKit --filter ReChordCoreTests
```

## Distribution Scripts

### Unsigned IPA for SideStore / AltStore / Sideloadly / TrollStore
```bash
# Stable (com.music.rechord)
./scripts/build-sidestore-ipa.sh

# Side-by-side Preview (com.rechord.preview)
./scripts/build-sidestore-ipa.sh --channel preview
```
Produces an unsigned Release `arm64` IPA (single App ID, no paid-only entitlements, strips stale signatures and checks `Info.plist` + `CFBundleIcons` + absence of `debug.dylib`).

### TestFlight Upload
```bash
./scripts/publish-testflight.sh <APPLE_TEAM_ID> [BUNDLE_ID] [BUILD_NUMBER]
```
Archives `ReChord` for `generic/platform=iOS`, enables automatic signing with symbols, and uploads to App Store Connect (internal testing only).

## Engineering Docs
- [AGENTS.md](AGENTS.md) — Agent rules, build commands, guardrails
- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) — Module boundaries, concurrency, Android→iOS map
- [docs/AUDIO-DSP-RULES.md](docs/AUDIO-DSP-RULES.md) — `AVAudioEngine`, CoreAudio, Music Video, WebM/Opus, C++17 DSP
- [docs/UI-SWIFTUI-RULES.md](docs/UI-SWIFTUI-RULES.md) — Canonical monochrome theme, 5 skins, Settings & menu parity
- [docs/DATA-NETWORK-LIBRARY.md](docs/DATA-NETWORK-LIBRARY.md) — Keychain, Secure DNS, Discord OAuth2, deep links, bookmarks, `.cue`, caching, add-ons, backups
- [docs/TESTING-AND-RELEASE.md](docs/TESTING-AND-RELEASE.md) — Swift Testing, Simulator 3-way checks, reviews, release checklist

## Attribution & License
Built on the ReChord / BitChord lineage and licensed under GNU GPL-3.0-or-later. See root `README.md`, `NOTICE`, and `LICENSE` for full upstream and contributor credits.
