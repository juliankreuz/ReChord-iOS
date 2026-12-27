# ReChord iOS Data, Networking & Local Library Rules

Covers `ReChordCore` persistence, `ReChordLibrary`, and `ReChordNetwork`. Read alongside [AGENTS.md](../AGENTS.md) and [ARCHITECTURE.md](ARCHITECTURE.md).

## Single Write Owner, Caching & Concurrency
- **Single Write Owner:** Route each store/cache mutation through its owning `actor` or store (`AppSettings`, `LocalLibraryStore`, `OnlineMusicStore`, `LyricsStore`, `DownloadStore`, `RemoteLibraryStore`, `JellyfinStore`, `ListeningStatsStore`, `ListenTogetherStore`, `ArtworkCache`, `PlaylistMembershipIndex`).
- **Singleflight Coalescing:** Deduplicate concurrent identical fetches (artwork, stream resolution, lyrics, add-on requests) by key so multiple views or rows trigger only one network/disk request.
- **Transient Failure Hygiene:** Never cache offline errors, timeouts, or malformed/partial responses over valid cached data. Retain valid caches across transient failures.
- **Memory & Downsampling Hygiene:** Cap in-memory caches and use bounded `ImageIO` downsampling (`CGImageSourceCreateThumbnailAtIndex` + safe RGBA redraw to prevent `-6680` pixel buffer failures) inside `ArtworkCache`. Pin `URLCache` explicitly to `FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)` (never a relative `diskPath` that leaks into CWD during tests). Never decode full-resolution artwork into small list thumbnails.
- **Task Cancellation:** Cancel obsolete fetches on track change, search query update, account switch, or view disappearance. Guard late results by track ID / request key so stale responses never flash onto the current item.
- **Compute Once & Avoid `O(n²)`:** Index large libraries by unique track ID (`Dictionary` / `Set`) instead of repeated linear array scans inside loops. Derive sorted/filtered projections once on state change, never inside SwiftUI `body`.

## Secrets, Privacy, Secure DNS & Diagnostics
- **Secrets in Keychain Only:** Store YouTube/Spotify cookies, Discord OAuth2 PKCE & legacy tokens (`DiscordOAuthClient`), WebDAV/Jellyfin/server secrets, and ListenBrainz tokens exclusively in `KeychainStore`—never in `UserDefaults`, `AppSettings`, backups, logs, or source code.
- **No Hardcoded Endpoints/Keys:** Never hardcode private hosting URLs, API secrets, or personal accounts in Swift or C++.
- **Secure DNS (DNS-over-HTTPS — `SecureDnsConfig` / `SecureDnsManager`):**
  - Configure encrypted DNS natively via Apple `Network.framework` (`NWParameters.PrivacyContext.default`) without requiring a VPN profile or Network Extension.
  - Validate custom DoH URLs strictly via `SecureDnsConfig.normalizeCustomURL(_:)` (HTTPS only, no embedded credentials) and preserve LAN/local-address bypass (`shouldBypassSecureDns(host:customDoHHost:)`).
  - Apply saved Secure DNS configuration at app launch in `ReChordAppContainer.runPostLaunchBootstrapIfNeeded()` (`ReChordUI/AppContainer/ReChordAppContainer.swift`) and immediately on provider change in **Settings → Miscellaneous → Secure DNS**.
- **Single-App-ID Deep Links (`ReChordDeepLink` / `rechord://`):**
  - Register `rechord://` in `App/Info.plist` alongside `rechord-auth://` (zero App Extensions).
  - Parse strictly and fail closed in `ReChordDeepLink.parse(_:)`: validate 6-char alphanumeric party codes, safe track/collection identifiers (no `..` or extra path segments), and `http(s)` import URLs without embedded credentials.
  - Validate optional Listen Together `?server=` overrides with `ListenTogetherStore.validateServerURL(_:)`.
  - Never auto-join a Listen Together party or auto-import a playlist from an external link—always present the confirmation sheet (`ListenTogetherView` preview or pre-populated `PlaylistLinkImportSheet`).
  - Strictly block online routes (`requiresOnlineMode == true`) when `AppMode == .localOnly` with a localized alert (`deep_link_local_only_title` / `deep_link_local_only_message`) and zero network calls.
- **Privacy Manifest:** Keep `App/PrivacyInfo.xcprivacy` updated whenever adding APIs that require privacy reason declarations.
- **Local Network Permission:** Preserve `NSAllowsLocalNetworking` and `NSLocalNetworkUsageDescription` in `App/Info.plist` for WebDAV/SMB/Jellyfin servers, local add-ons, and Listen Together.
- **Redacted Diagnostics:** Diagnostics logs and `Copy Diagnostic Log` must stay opt-in, bounded, and redacted—never include credentials, cookies, signed stream URLs, tokens, or private local file paths.

## Local Music, Bookmarks, Tolerant FLAC & Split `.cue` Safety (`ReChordLibrary`)
- **Security-Scoped Bookmarks (`BookmarkedFolder` / `LocalLibraryStore`):** Always pair `startAccessingSecurityScopedResource()` with `defer { stopAccessingSecurityScopedResource() }`. Handle stale or revoked bookmarks gracefully without crashing or wiping user library entries.
- **Tolerant FLAC Metadata Parsing (`TolerantFlacMetadataParser` / `FlacParsedMetadata`):** Skip prepended ID3v2 tags or leading zero padding before `fLaC` headers, extract STREAMINFO and Vorbis comments safely, and validate frame sync with RFC 9639 CRC-8 when containers have non-standard preambles.
- **Supported Files & Document Opening:** Keep `SupportedAudioFiles` aligned with `CFBundleDocumentTypes` in `App/Info.plist` (`public.audio`, FLAC, MP3, M4A, WAV, M3U) and keep `UIFileSharingEnabled` / `LSSupportsOpeningDocumentsInPlace` intact.
- **Split `.cue` Container Safety (`CueSheetParser`):** Tracks clipped from a single physical image file share one `localURL`. Key overrides, hides, and metadata references by unique track ID—never allow deleting or rewriting the shared backing audio file from a single split `.cue` track. Match `.m3u8`/`.pls` (`PlaylistParser`) entries carefully against raw unsplit songs.
- **Tag Editing & Local Lyrics Saving (`AudioTagEditor` + `+Ogg`/`+Batch`, `LocalLyricsWriter`):** Fail closed on unsupported or read-only containers; validate writes so failed edits never corrupt the original audio file. Support single-track and bulk album tag editing (`BatchAlbumTagPatch`, preserving untouched mixed fields) across `MP3` (incl. ID3v2.3 `TYER`+`TDAT`), `FLAC`, `M4A`/`M4B`/`ALAC`, and RFC 3533 `OGG` Vorbis / `Opus` (incl. `METADATA_BLOCK_PICTURE`), plus saving fetched/edited lyrics to `.lrc`/`.txt` sidecars and embedded FLAC / Ogg Vorbis / Opus VorbisComment and MP3 ID3v2 (`USLT`/`SYLT`) tags (with read-only folder export fallback), preserving `AudioTagEditorError` surfacing to the user.
- **Favorite Local Artists (`FavoriteLocalArtist`):** Persist favorite local artists/album artists in `AppSettings` and `ReChordBackupCodec`, normalize Android `local_artist:` / `local_album_artist:` browse IDs via `canonicalBrowseId`, and trigger a local library scan on cold launch when `favoriteLocalArtists` is non-empty so Library cards resolve cleanly.
- **Multi-Disc & Sorting Parity:** Preserve `LocalIgnoreArticlesMode`, full release-date parsing and sorting (`ReleaseDateParser` / `Song.effectiveReleaseDate` across local, Qobuz, and Jellyfin metadata), and clean disc/track ordering inside `LocalAlbumGroup` and `LocalLibrarySnapshot`.

## Online Providers, Playlists, Add-Ons & Sandbox (`ReChordNetwork`)
- **YouTube Music (`InnerTubeClient` / `InnerTubeParser`) & JioSaavn (`JioSaavnClient`):**
  - Keep watch-history intact during lossless upgrades while isolating `Local Only` / local file playback strictly on-device.
  - Validate decoded payloads and handle missing fields, rate limits, and auth expiry without crashing.
- **Playlist Lifecycle, Membership & Custom Covers (`PlaylistMembershipIndex` / `SquareCropSheet`):**
  - Track loaded playlist membership with `PlaylistMembershipIndex` (45 s TTL optimistic pending overlay so duplicate-add warnings and membership checkmarks update immediately across `PlaylistPickerSheet`, `SongActionsMenu`, and bulk Downloads).
  - Support editable playlist add/remove/rename/delete and 2-step Scotty custom cover upload (`InnerTubeClient.parseScottyBlobId` must strip Google XSSI `)]}'` prefixes before decoding JSON), using `SquareCropSheet` for interactive square cover cropping and refreshing via `OnlineMusicStore.loadLibrary(force: true)`.
- **5-Service Playlist Link Import (`PlaylistLinkImporter` + `+Services`/`+Matching`):**
  - Parse and import playlists from **Spotify** (including private playlists authenticated via Keychain `sp_dc` cookie), **Qobuz**, **Deezer** (including short links validated safely via `SafeImportRedirectDelegate`), **Apple Music**, and **YouTube Music**.
  - Deduplicate track resolution with a positive-only singleflight match cache (never caching transient misses) and support saving imported playlists either to YouTube Music or on-device (`ImportedPlaylistStore`).
- **Open Add-Ons, Share Codes & `JavaScriptCore` Sandbox (`AddonUrlCodec` / `AddonClient` / `JavaScriptModuleRuntime`):**
  - Enforce `ModuleSandboxPolicy` on all JS-backed add-on executions; fail closed with `ModuleSandboxError` / `AddonError`.
  - Support `rechord-addon://` share links, `?c=<encoded>` query links, raw base64/JSON share codes, and bare `#<encoded>` fragment lines via `AddonUrlCodec` across single add, bulk import (preserving whitespace-preceded inline `#` comments), and copy-share-link actions.
  - Honor per-addon HTTP `429` cooldown with monotonic backoff deadlines so rate-limited add-ons fail fast without hammering servers or dropping active cooldowns across actor reentrancy.
  - Preserve `q`-only add-on compatibility (ranking up to 15 candidates with strict live/remix/artist-only filtering in `TrackMatcher`) and structured metadata decoding (`AddonManifest`, `AddonTrack`, `AddonSearchResponse`, `AddonStreamResponse`).
  - Keep bulk add-on import (`BulkAddonImportResult`) resilient—one invalid line must not discard valid add-ons.
- **Remote Libraries (`WebDAVClient` / `RemoteLibraryStore` / `JellyfinClient`):**
  - Close/cancel URLSession tasks and file streams cleanly on every error, cancellation, or early-exit path, with hardened scan/transport recovery.
  - Keep server credentials in `KeychainStore` (not plain `RemoteServerConfig` JSON).
  - Validate WebDAV upload paths strictly and keep uploads off `@MainActor`.
- **Downloads (`DownloadStore`):** Track states deterministically (`DownloadState`), write atomically to final destination only after completion, and avoid losing already-downloaded tracks on failed retries.
- **Lyrics, Translation & Romanization (`LyricsService` / `LyricsStore` / `LyricsParser` / `LyricsSerializer` / `LyricsQueryHelper` / `LyricsRomanizer`):** Clean search titles/artists while preserving recording markers (such as `(Remastered)`), support karaoke fallback queries, retain original lyrics in memory and support simultaneous Original + Romanization + Translation rendering, keep timestamps/alignment (`LyricLine`, `LyricWord`, `LyricSyllable`) intact, batch translation slots cleanly, cancel pending requests on song/locale change, discard partial/malformed responses without overwriting valid lyrics, project word-synced progress proportionally onto translated text, honor `reduceAnimation` with instant swap, and keep any translation cache bounded (memory + compressed disk).
- **Social, Discord OAuth2 & Listen Together (`DiscordOAuthClient` / `ListenBrainzClient` / `ListenTogetherStore`):**
  - Use Discord OAuth2 PKCE (S256) with `ASWebAuthenticationSession` and callback scheme `rechord-auth://discord/callback` (`App/Info.plist`), storing access/refresh tokens strictly in `KeychainStore` with clean token refresh and legacy user-token fallback, plus compact output device formatting (`DiscordPresenceFormatter` / `discordShowOutputDevice`).
  - Validate Listen Together URLs (`ListenTogetherURLValidation`), honor host-controlled `partyAutoplayEnabled` (`QueueTier.isSharedInParty(partyAutoplayEnabled:)` keeps `.context` private), and keep server clock sync (`ServerClock`) isolated from audio playback failures.
  - Queue failed scrobbles safely (`PendingScrobble`) and handle `ScrobbleSubmissionOutcome` cleanly.

## Backups & Schema Compatibility (`ReChordBackupCodec`)
- Preserve cross-platform `ReChordBackupFile` v1 compatibility with Android `BackupFile` (`SCHEMA_VERSION = 1`, `ReChordVersion.backupVersionName`, defaulted optional fields, strict app-key validation, `DEVICE_LOCAL` exclusion, `favoriteLocalArtists` browse-ID normalization, PEQ/Speed/Pitch/Tuning preference keys, and per-key type-mismatch isolation on import so one bad preference never aborts the whole restore).
- Never drop or silently overwrite user settings, custom EQ/PEQ presets (`CustomEqualizerPreset`, `PeqProfile`), or listening stats (`ListeningStatsStore`) on schema migration.
- Seed new-install defaults safely without clobbering existing user preferences.
