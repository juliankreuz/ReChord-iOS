# ReChord iOS Data, Networking & Local Library Rules

Covers `ReChordCore` persistence, `ReChordLibrary`, and `ReChordNetwork`. Read alongside [AGENTS.md](../AGENTS.md) and [ARCHITECTURE.md](ARCHITECTURE.md).

## Single Write Owner, Caching & Concurrency
- **Single Write Owner:** Route each store/cache mutation through its owning `actor` or store (`AppSettings`, `LocalLibraryStore`, `OnlineMusicStore`, `LyricsStore`, `DownloadStore`, `RemoteLibraryStore`, `ListeningStatsStore`, `ListenTogetherStore`, `ArtworkCache`).
- **Singleflight Coalescing:** Deduplicate concurrent identical fetches (artwork, stream resolution, lyrics, add-on requests) by key so multiple views or rows trigger only one network/disk request.
- **Transient Failure Hygiene:** Never cache offline errors, timeouts, or malformed/partial responses over valid cached data. Retain valid caches across transient failures.
- **Memory & Downsampling Hygiene:** Cap in-memory caches and use bounded `ImageIO` downsampling (`CGImageSourceCreateThumbnailAtIndex` + safe RGBA redraw to prevent `-6680` pixel buffer failures) inside `ArtworkCache`. Never decode full-resolution artwork into small list thumbnails.
- **Task Cancellation:** Cancel obsolete fetches on track change, search query update, account switch, or view disappearance. Guard late results by track ID / request key so stale responses never flash onto the current item.
- **Compute Once & Avoid `O(n²)`:** Index large libraries by unique track ID (`Dictionary` / `Set`) instead of repeated linear array scans inside loops. Derive sorted/filtered projections once on state change, never inside SwiftUI `body`.

## Secrets, Privacy & Diagnostics
- **Secrets in Keychain Only:** Store tokens, sign-in credentials, WebDAV/server secrets, and ListenBrainz tokens exclusively in `KeychainStore`—never in `UserDefaults`, `AppSettings`, logs, or source code.
- **No Hardcoded Endpoints/Keys:** Never hardcode private hosting URLs, API secrets, or personal accounts in Swift or C++.
- **Privacy Manifest:** Keep `App/PrivacyInfo.xcprivacy` updated whenever adding APIs that require privacy reason declarations.
- **Local Network Permission:** Preserve `NSAllowsLocalNetworking` and `NSLocalNetworkUsageDescription` in `App/Info.plist` for WebDAV/SMB servers, local add-ons, and Listen Together.
- **Redacted Diagnostics:** Diagnostics logs and `Copy Diagnostic Log` must stay opt-in, bounded, and redacted—never include credentials, cookies, signed stream URLs, tokens, or private local file paths.

## Local Music, Bookmarks & Split `.cue` Safety (`ReChordLibrary`)
- **Security-Scoped Bookmarks (`BookmarkedFolder` / `LocalLibraryStore`):** Always pair `startAccessingSecurityScopedResource()` with `defer { stopAccessingSecurityScopedResource() }`. Handle stale or revoked bookmarks gracefully without crashing or wiping user library entries.
- **Supported Files & Document Opening:** Keep `SupportedAudioFiles` aligned with `CFBundleDocumentTypes` in `App/Info.plist` (`public.audio`, FLAC, MP3, M4A, WAV, M3U) and keep `UIFileSharingEnabled` / `LSSupportsOpeningDocumentsInPlace` intact.
- **Split `.cue` Container Safety (`CueSheetParser`):** Tracks clipped from a single physical image file share one `localURL`. Key overrides, hides, and metadata references by unique track ID—never allow deleting or rewriting the shared backing audio file from a single split `.cue` track. Match `.m3u8`/`.pls` (`PlaylistParser`) entries carefully against raw unsplit songs.
- **Tag Editing (`AudioTagEditor`):** Fail closed on unsupported or read-only containers; validate writes so failed edits never corrupt the original audio file. Preserve `AudioTagEditorError` surfacing to the user.
- **Multi-Disc & Sorting Parity:** Preserve `LocalIgnoreArticlesMode` and clean disc/track ordering inside `LocalAlbumGroup` and `LocalLibrarySnapshot`.

## Online Providers, Add-Ons & Sandbox (`ReChordNetwork`)
- **YouTube Music (`InnerTubeClient` / `InnerTubeParser`) & JioSaavn (`JioSaavnClient`):**
  - Keep watch-history intact during lossless upgrades while isolating `Local Only` / local file playback strictly on-device.
  - Validate decoded payloads and handle missing fields, rate limits, and auth expiry without crashing.
- **Open Add-Ons & `JavaScriptCore` Sandbox (`AddonClient` / `JavaScriptModuleRuntime`):**
  - Enforce `ModuleSandboxPolicy` on all JS-backed add-on executions; fail closed with `ModuleSandboxError` / `AddonError`.
  - Preserve `q`-only add-on compatibility (ranking up to 15 candidates) and structured metadata decoding (`AddonManifest`, `AddonTrack`, `AddonSearchResponse`, `AddonStreamResponse`).
  - Keep bulk add-on import (`BulkAddonImportResult`) resilient—one invalid line must not discard valid add-ons.
- **Remote Libraries (`WebDAVClient` / `RemoteLibraryStore`):**
  - Close/cancel URLSession tasks and file streams cleanly on every error, cancellation, or early-exit path.
  - Keep server credentials in `KeychainStore` (not plain `RemoteServerConfig` JSON).
- **Downloads (`DownloadStore`):** Track states deterministically (`DownloadState`), write atomically to final destination only after completion, and avoid losing already-downloaded tracks on failed retries.
- **Lyrics & Translation (`LyricsService` / `LyricsStore` / `LyricsParser`):** Retain original lyrics in memory when displaying translations, keep timestamps/alignment (`LyricLine`, `LyricWord`, `LyricSyllable`) intact, batch translation slots cleanly, cancel pending requests on song/locale change, discard partial/malformed responses without overwriting valid lyrics, project word-synced progress proportionally onto translated text, honor `reduceAnimation` with instant swap, and keep any translation cache bounded (memory + compressed disk).
- **Social & Listen Together (`ListenBrainzClient` / `ListenTogetherStore`):**
  - Validate Listen Together URLs (`ListenTogetherURLValidation`) and keep server clock sync (`ServerClock`) isolated from audio playback failures.
  - Queue failed scrobbles safely (`PendingScrobble`) and handle `ScrobbleSubmissionOutcome` cleanly.

## Backups & Schema Compatibility (`ReChordBackupCodec`)
- Preserve cross-platform `ReChordBackupFile` v1 compatibility with Android `BackupFile` (`SCHEMA_VERSION = 1`, defaulted optional fields, strict app-key validation, `DEVICE_LOCAL` exclusion, and per-key type-mismatch isolation on import so one bad preference never aborts the whole restore).
- Never drop or silently overwrite user settings, custom EQ presets (`CustomEqualizerPreset`), or listening stats (`ListeningStatsStore`) on schema migration.
- Seed new-install defaults safely without clobbering existing user preferences.
