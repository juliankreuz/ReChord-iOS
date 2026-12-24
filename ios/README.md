# ReChord iOS

Native SwiftUI, `AVAudioEngine`, CoreAudio, and C++17 DSP port of ReChord (`v1.32.0`). Licensed under GNU GPL-3.0-or-later (see `LICENSE` and `NOTICE` in the repository root).

## Requirements
- Xcode with Swift 6.2 tools (`swift-tools-version: 6.2` in `Packages/ReChordKit/Package.swift`).
- macOS 15+ (for running SwiftPM unit tests locally) and iOS 18+ SDK.
- Optional: Apple Developer Program account for TestFlight uploads (free Apple ID sideloading works via SideStore/AltStore).

> **Deployment target:** `ReChord.xcodeproj/project.pbxproj` (project + app target Debug/Release) and `ReChordKit/Package.swift` are aligned on **iOS 18.0** (`.iOS(.v18)` / `.macOS(.v15)`).

## Project Layout

| Path | Responsibility |
| --- | --- |
| `App/` | SwiftUI app entry (`ReChordApp.swift`), `Info.plist` (`rechord-auth://` OAuth2 callback + `rechord://` single-App-ID deep links), `Localizable.xcstrings` (`2,137` keys × `20` locales), `PrivacyInfo.xcprivacy`, `Assets.xcassets` |
| `Packages/ReChordKit/Sources/ReChordCore/` | Pure domain models, `ReChordVersion`, `ReChordSafeMath`, `ReChordDeepLink`, `AppSettings`, `SecureDnsConfig`, `StreamFormatProbe`, EQ curves, fidelity scoring, `LibrarySort`, `NowPlayingSkinMath`, `TrackMatcher`, `ImportedPlaylistStore`, lyrics parser, queue engine, Keychain, Replay stats & backups |
| `Packages/ReChordKit/Sources/ReChordAnalyzerC/` | C++17 offline audio analyzer (`-fno-fast-math`, exact IEEE) |
| `Packages/ReChordKit/Sources/ReChordLoopMixC/` | C++17 lock-free real-time DSP, ring buffer, 15-slot EQ, LoopMix, DSD decimator (`Accelerate`) |
| `Packages/ReChordKit/Sources/ReChordDSP/` | Swift 6 bridges over `ReChordAnalyzerC` and `ReChordLoopMixC` |
| `Packages/ReChordKit/Sources/ReChordAudio/` | `AVAudioEngine` dual-deck playback, CoreAudio route supervision, Now Playing bridge, HLS/MP4, remote lossless, and WebM/Opus streaming |
| `Packages/ReChordKit/Sources/ReChordLibrary/` | Local folder scanning, tolerant FLAC parsing, security-scoped bookmarks, `.cue`/`.m3u8`/`.pls`, tag editor, artwork cache |
| `Packages/ReChordKit/Sources/ReChordNetwork/` | YouTube Music InnerTube (with playlist CRUD, privacy & custom cover upload), multi-service `PlaylistLinkImporter` (Spotify / Apple Music / YouTube Music), JioSaavn, open add-ons (`JavaScriptCore`), lyrics & romanization, Secure DNS (DoH), Discord OAuth2 PKCE, WebDAV (including file uploads), Jellyfin, downloads, Listen Together & scrobbling |
| `Packages/ReChordKit/Sources/ReChordUI/` | Monochrome + Liquid Glass SwiftUI interface (with side-by-side landscape bottom bar), 5 Now Playing skins (**Default**, **Vinyl**, **Poster**, **Tape Deck**, **Speaker**), skin appearance editors, multi-select action bar, Replay credit cards, playlist link importer, playlist picker & cover cropper, Settings hub, reusable components |
| `Packages/ReChordKit/Tests/` | 5 Swift Testing targets (`ReChordCoreTests`, `ReChordDSPTests`, `ReChordLibraryTests`, `ReChordAudioTests`, `ReChordNetworkTests`) |
| `scripts/` | `build-sidestore-ipa.sh` (unsigned sideload IPA) and `publish-testflight.sh` (App Store Connect upload) |
| `docs/` | Detailed iOS engineering rules and checklists |

## Building & Testing

### In Xcode
Open `ReChord.xcodeproj` (or your local workspace), select the `ReChord` scheme, and build/run on an iOS Simulator or device. Package schemes (`ReChordCore`, `ReChordDSP`, `ReChordAudio`, `ReChordLibrary`, `ReChordNetwork`, `ReChordUI`) are also available for targeted builds.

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
./scripts/build-sidestore-ipa.sh
```
Produces `ios/build/ReChord-iOS.ipa` (unsigned Release `arm64`, single App ID, no paid-only entitlements, strips stale signatures and checks `Info.plist` + `CFBundleIcons` + absence of `debug.dylib`).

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
