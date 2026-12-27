# ReChord iOS Testing, Review & Release Guide

Standard verification order, review policy, Simulator checks, and distribution workflow for `ios/`. Read alongside [AGENTS.md](../AGENTS.md) and repo-root [../.agents/workflows/neon-review.md](../../.agents/workflows/neon-review.md).

## Test Stack (`Packages/ReChordKit/Tests/`)
All test targets use Apple's **Swift Testing** framework (`import Testing`, `@Test`, `#expect`). Keep unit tests deterministic, offline-safe, under `1,000` lines per file, and free of flaky network dependencies (`663` tests across `5` targets).

| Test Target | Test Files & Coverage |
| --- | --- |
| `ReChordCoreTests` | `ArchitectureGuardrailTests` (line caps, acyclic target imports, pure-module isolation, zero Combine, `-fno-fast-math`, iOS 18.0 alignment across `Package.swift`/`pbxproj`/`xcconfig`), `LocalizableCatalogTests` (`2,428` keys × `20` locales across all 4 UI targets + `App`, format-specifier parity), `ReChordVersionTests` (version, channel, Prod/Preview `Info.plist` parity), `ReChordCoreTests` + `ReChordCoreTests+SkinGeometry` + `ReChordCoreTests+FormatProbeAndHistory`, `AccountAndAudioFidelityParityTests`, `AudioOutputAndTapePreviewTests`, `CanvasArtworkAndOneOffQueueTests`, `CoreBackupAndStateHardeningTests`, `CoreCrashAndBoundsHardeningTests`, `CorePlaybackSettingsParityTests`, `DeepLinkParserSecurityTests`, `GestureNavigationMathTests`, `KeyboardDismissPolicyTests`, `LandscapeSkinsAndVideoQueueTests`, `LibraryParityTests`, `LyricsTranslationAndSortParityTests`, `NowPlayingSheetMotionTests`, `ReleaseDateAndFidelityV1326Tests` (`ReleaseDateParser`, full release-date sorting, DSD software-volume fidelity verdict), `ResponsiveChromeAndQuickJumpTests`, `SpeakerAndPosterGeometryTests`, `SpeakerSkinAndSecureDnsParityTests`, `TapeDeckAndDownloadsTests`, `UpstreamV1324ParityTests` (`AddonUrlCodec`, `SmartQueueOrderer`, `FavoriteLocalArtist`, `TrackMatcher`, `AutomixModels`, MQA unity volume), `UpstreamV1325Phase1Tests` (`PeqProfile`, AutoEQ/Poweramp parsing, `PlaybackTuning`, `DetailTrackPlaybackResolver`, `LyricsSerializer`, `AudioFidelity` PEQ/Speed deductions), `V1327SheetQualityAndFidelityTests` (sheet interruption recovery, `AudioQualityTierBadge` upgrading policy, wired-dongle/speaker fidelity honesty) |
| `ReChordDSPTests` | `ReChordDSPTests` (`RealtimeDsp`, `TrackAnalyzer`), `DsdAndAutoMixEngineTests` (`DsdEngine`, `AutoMixEngine`), `DspRealtimeSafetyHardeningTests`, `AutoMixV1324Tests` (presets, loudness sentinel, harmonic matching), `ObjCExceptionGuardTests` (`ReChordObjCExceptionGuard` / `rechord_objc_try_block`), `ParametricEqDspTests` (20-slot SVF PEQ filter types, clamping, real-time safety) |
| `ReChordLibraryTests` | `ReChordLibraryTests` (`CueSheetParser`, `PlaylistParser`, `LocalLibraryScanner`, `ArtworkCache`), `ArtworkCacheContainmentTests`, `AudioTagEditorExtendedFormatTests` (RFC 3533 Ogg Vorbis/Opus + `METADATA_BLOCK_PICTURE`, `M4B`/`ALAC`, ID3v2.3 `TYER`+`TDAT`, `BatchAlbumTagPatch`), `DynamicPaletteTests`, `LibraryAndTagEditorHardeningTests`, `LibraryTagAndArtworkParityTests`, `LocalArtworkWriterAndActionsTests`, `TagEditorTests` (`AudioTagEditor`), `TolerantFlacParserTests`, `UpstreamV1325Phase3LibraryTests` (`LocalLyricsWriter` sidecar & FLAC/MP3 embedded lyrics) |
| `ReChordAudioTests` | `ReChordAudioTests` (`ReChordPlayerEngine`, `AudioSessionSupervisor`, `NowPlayingBridge`, `PlaybackRenderState`, `RemoteStreamPlayer`), `AudioAndOpusCrashHardeningTests`, `AudioEngineSkipSilenceAndCacheTests`, `AudioLifecycleAndInterruptionTests`, `AudioQueueActionsAndSnapshotTests`, `BitPerfectUsbDacTests`, `DownloadedWebMPlaybackTests`, `LocalOnlyAndLifecycleTests`, `OneOffPlaybackAndBackfillTests`, `PersistedQueueStoreTests` (cold-start queue persistence, paused restore gate, `Local Only` filtering), `StopAfterAndAutomixEngineTests`, `UpstreamV1325Phase2AudioTests` (20-band PEQ, Speed/Pitch/Tuning, Automix `#140` reliability, Audio Pipeline deductions), `V1327AudioSessionAndLatencyTests` (USB DAC 15 s unsupported-rate cooldown, AUHAL probe spatial preservation, badge/latency safety), `WebMOpusStreamerTests` |
| `ReChordNetworkTests` | `ReChordNetworkTests` + `ReChordNetworkTests+InnerTubeAndAddons`, `CanvasMatchingAndSearchFilteringTests`, `DeepLinkNetworkIsolationTests`, `DownloadReliabilityTests` + `DownloadChunkedRangeTests`, `DownloadsAndMemoryHardeningTests`, `InnerTubeBrowseAndLyricsParityTests`, `JellyfinTests`, `ListenTogetherProtocolTests`, `LyricsEngineTests` (`LyricsService`, `LyricsRomanizer`), `NetworkAndDownloadHardeningTests`, `NetworkAuthAndSandboxHardeningTests`, `OpusAndPartyTests`, `PlaylistLinkImportAndCreationTests`, `SearchCardArtistTests`, `SearchCategorizationParityTests`, `SecureDnsAndIntegrationsParityTests`, `SocialReplayAndBackupTests`, `StreamResolverAndProxyTests`, `UpstreamV1325Phase3NetworkTests` (WebDAV/Jellyfin scan & transport hardening), `V1324NetworkParityTests` (add-on 429 cooldown, share link resolution, playlist import), `V1326PlaylistAndMetadataTests` (Deezer/Qobuz/Spotify/Apple/YouTube link parsing & positive-only singleflight match cache, Qobuz/Jellyfin `releaseDate`), `WebDAVTests`, `WebDAVUploadValidationTests` |

*(There is currently no `XCUIAutomation` UI test target; UI behavior is verified via Simulator inspection.)*

## Post-Coding Order (Avoid Duplicate Builds)
1. **Cross-Model Pre-Commit Review:** After code edits and new/updated unit tests, run a read-only diff review using the **other** model (`--effort medium` in plan mode; see [../.agents/workflows/neon-review.md](../../.agents/workflows/neon-review.md)). Brief the reviewer on full user intent, invariants, affected screens/modules, and edge cases. Fix confirmed findings and re-review the updated diff until clean. If the CLI reviewer is unavailable, perform a structured self-audit against `ios/docs/` and state that no second model reviewed.
2. **Optional 2nd-Pass Review (Approval-Gated):** For C++/DSP, concurrency, state machines, or multi-file refactors, recommend a 2nd-pass review and wait for user approval before running it.
3. **Fast Diagnostics & Build:**
   - Inside Xcode: run `XcodeRefreshCodeIssuesInFile` for edited Swift files, then `BuildProject` (`ReChord` scheme).
   - Check latest Apple docs via `DocumentationSearch` if any Liquid Glass / SwiftUI API issue appears.
4. **Unit Tests:**
   - Inside Xcode: `RunSomeTests` (targeted) or `RunAllTests`.
   - CLI: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --package-path Packages/ReChordKit` (add `--filter <TargetName>` for fast iteration).
5. **Localization Check:** When `App/Localizable.xcstrings` changes, verify valid JSON and parity across all `20` locales (`de`, `en`, `es`, `fr`, `he`, `hi`, `id`, `it`, `ja`, `ko`, `pl`, `pt`, `ru`, `th`, `tr`, `vi`, `zh-HK`, `zh-Hans`, `zh-Hant`, `zh-TW`).

## 3-Way iOS Simulator Verification (Hard Gate for UI / Playback Changes)
Complete all 3 checks before reporting user-facing work done:
1. **Visual (Settled Screenshots):** Build and launch on an iOS Simulator (use `-xcconfig Config/Preview.xcconfig` when verifying the side-by-side `com.rechord.preview` flavor). Wait until transitions, sheet presentations, artwork fades, spinners, and menus have **fully settled** (never capture mid-animation). Capture real PNGs and inspect critically for:
   - Monochrome palette accuracy (zero invented purple/violet/indigo or unstyled stock blue tints) across Light, Dark, and AMOLED.
   - Exact tab order (`Home · Library · Local · Search`, or `Local · Library · Search` in `Local Only`), no Settings bottom tab.
   - Alignment, padding, overlap, Dynamic Type, safe-area / Dynamic Island / landscape side-by-side chrome clearance.
   - Real local **and** remote album artwork loading across Home, Library, Local, Search, MiniPlayer, Queue, and all 5 Now Playing skins (**Default**, **Vinyl**, **Poster**, **Tape Deck**, **Speaker**).
   - Live **Music Video** frames (portrait/landscape square vs. original toggle) when switching modes on video-capable streams.
   - Settings hub + submenus (including **Playback → Equalizer / Parametric EQ, Speed & Pitch, Automix**, **Sources → Add addon / Bulk import**, **Account & Integrations → Discord**, **Appearance → Speaker appearance**, and **Miscellaneous → Secure DNS**) + Equalizer + Speed & Pitch + Audio Pipeline + `SongActionsMenu` ordering + `SongInfoSheet` + single & bulk album Tag Editors + `PlaylistLinkImportSheet` + multi-select bar + `rechord://` deep-link sheets (`xcrun simctl openurl`).
2. **Logical:** Verify pure logic invariants via SwiftPM tests, plus live toggles (`Online & Local` ↔ `Local Only`, `reduceDynamicBlur`, `reduceAnimation`, Light/Dark/AMOLED, Repeat vs Autoplay, 20-band PEQ, Speed/Pitch/Tuning, AutoMix presets & Stop After This Track, cold-start paused queue restore, full release-date sorting, skin switching across all 5 skins, Secure DNS mode switching, portrait/landscape rotation, `rechord://` deep links, offline/reconnect handling, background audio controls).
3. **Logs:** Inspect Xcode console output (`GetConsoleOutput`) / Simulator logs and `~/Library/Logs/DiagnosticReports` for zero crashes, zero Swift concurrency/data-race warnings, zero `-6680` pixel buffer failures, zero uncaught decoding errors, and zero leaked secrets or URLs.

State explicitly in the walkthrough what was **not** tested on physical hardware (e.g., external USB DACs, hardware CoreAudio rate switching, live MQA DAC unfolding, AirPlay speakers, cellular handoff, live Discord OAuth2 browser redirect, live YouTube Music cover upload, live DoH traffic on Wi-Fi/cellular, live third-party add-on 429 endpoints, lock-screen backgrounding over extended sessions).

## Distribution & Release Checklist

### SideStore / AltStore Unsigned IPA (Prod & Preview)
Run:
```bash
# Prod (com.music.rechord)
./scripts/build-sidestore-ipa.sh

# Side-by-side Preview (com.rechord.preview)
./scripts/build-sidestore-ipa.sh --channel preview
```
Verify before distributing the IPA:
- Built with `Release`, `arm64`, `CODE_SIGNING_ALLOWED=NO`, `ENABLE_DEBUG_DYLIB=NO`.
- `plutil -lint` passes on `Info.plist` and `CFBundleIcons` exists.
- No `debug.dylib` linked in `ReChord`.
- No unintended `PlugIns/` extensions (preserves single-App-ID free sideloading).
- `_CodeSignature` and `embedded.mobileprovision` are stripped cleanly.
- AltStore / SideStore feed JSON can be generated via `./scripts/generate-altstore-source.py`.

### TestFlight / App Store Connect
Run:
```bash
./scripts/publish-testflight.sh <APPLE_TEAM_ID> [BUNDLE_ID] [BUILD_NUMBER]
```
Verify before uploading:
- `MARKETING_VERSION` (`1.32.6`) and `CURRENT_PROJECT_VERSION` (`5`) are bumped appropriately and match `ReChordVersion`.
- Intended `IPHONEOS_DEPLOYMENT_TARGET` (`18.0`) is confirmed across project, app targets, and `Config/Base.xcconfig`.
- `App/PrivacyInfo.xcprivacy`, `App/Info.plist` (including `rechord-auth` and `rechord` URL schemes), and `ITSAppUsesNonExemptEncryption` match the shipped features.
- Release notes follow the plain-English, customer-first standard in repo-root [../docs/RECHORD-STANDARDS.md](../../docs/RECHORD-STANDARDS.md).

## Git & Commit Hygiene
- Check `git branch --show-current` and `git status --short`; do not switch branches or commit unrelated files without approval.
- Never add AI author/co-author trailers to commits or PRs.
- Never mention the upstream fork name (any case) in branch names, commit messages, or PR titles.
- Use `[skip ci]` for docs-only commits when pushing.
