# ReChord iOS SwiftUI & Design Parity Rules

This file is the **single source of truth** for iOS UI, visual design, navigation, Now Playing skins, Settings, `SongActionsMenu`, and artwork loading rules. Both Xcode-scoped agents and repo-root glob rules defer here. **Every iOS screen must match ReChord Android's current UI standards, visual tokens, and layouts.**

## Modern Apple APIs & Xcode Workflow
- Before implementing Liquid Glass effects, `FoundationModels` integrations, or evolving SwiftUI modifiers, run `DocumentationSearch` via `xcode-tools` to confirm current Apple APIs rather than guessing legacy view representables.
- Match ReChord's monochrome + Liquid Glass aesthetic with a **crisp solid fallback** whenever `reduceDynamicBlur` is enabled (never broken semi-transparent bars).
- Use SwiftUI `@State private var` for local view state and `@Observable` stores for shared state. Avoid Combine.

## Strict ReChord Monochrome Palette & Typography (`Theme.kt` Parity — Hard)
Match Android `app/src/main/java/com/music/bitchord/ui/theme/Theme.kt` exactly across **Light**, **Dark**, and **AMOLED Black**:
- **Primary / OnPrimary:** Monochrome (`#FFFFFF` / `#000000` in Dark & AMOLED; `#000000` / `#FFFFFF` in Light).
- **Dark Surface Tokens:** `background #000000`, `surface #0D0D0F`, `surfaceVariant #1C1C1E`, `onSurfaceVariant #8E8E93`, `surfaceContainerLowest #000000`, `surfaceContainerLow #0D0D0F`, `surfaceContainer #141416`, `surfaceContainerHigh #1C1C1E`, `surfaceContainerHighest #242426`, `primaryContainer #2C2C2E`, `secondary #D1D1D6`, `secondaryContainer #242426`, `tertiary #AEAEB2`, `tertiaryContainer #1C1C1E`, `outline #2C2C2E`.
- **AMOLED Surface Tokens:** Pure `#000000` for `background`, `surface`, `surfaceVariant`, and **all** `surfaceContainer*` layers, with `#2C2C2E` hairline `outline` and readable white / `#8E8E93` text.
- **Light Surface Tokens:** `background #FFFFFF`, `surface #F7F7F9`, `surfaceVariant #F2F2F7`, `onSurfaceVariant #6E6E73`, `surfaceContainerLowest #FFFFFF`, `surfaceContainerLow #F7F7F9`, `surfaceContainer #F2F2F7`, `surfaceContainerHigh #ECECF0`, `surfaceContainerHighest #E5E5EA`, `primaryContainer #E5E5EA`, `secondary #3A3A3C`, `secondaryContainer #ECECF0`, `tertiary #636366`, `tertiaryContainer #F2F2F7`, `outline #E5E5EA`.
- **AccentRed (`#FA2D48`):** Reserved strictly for Replay rank badges, destructive actions, and liked heart states where Android uses it.
- **Typography Weight Calibration (`SFProDisplay`):** Match Apple Music's slightly lighter visual hierarchy—titles use Semibold where Material defaults feel Bold, metadata uses Medium/Regular cleanly, and body text stays Regular.
- **BANNED Colors & Accents:** Never introduce purple, violet, or indigo accents (`#8B5CF6`, `.indigo`, `.purple`), hardcoded purple player `MeshGradient`s, or unstyled stock blue `.tint` on buttons, sliders, toggles, tabs, or badges.
- **Brand Identity:** Keep **Obsidian Vinyl R** icon/branding consistent year-round (no seasonal/festive overlays).
- **AutoMix Artwork Gating:** Enable AutoMix artwork transitions only on the **Default** skin when Video Mode and layout previews are inactive (off on Vinyl, Poster, Tape Deck, Speaker, and Video Mode). Display the tappable monochrome `AutomixStatusBadgeView` (with solid fallback when `reduceDynamicBlur` is active) opening `AutoMixOverviewSheet` across supported skins and landscape layouts when `automixEnabled && automixLiveBadge`.

## Exact Root Navigation, Unified Top Bar & Tab Bar Order (`AppChromeBars.kt` Parity — Hard)
- **Online & Local mode:** Bottom tabs MUST be in the exact order: **`Home` · `Library` · `Local` · `Search`**.
- **Local Only mode:** Bottom tabs MUST be in the exact order: **`Local` · `Library` · `Search`**.
- **Settings is NEVER a bottom tab.** Open Settings from the top-right Account/Profile button in the navigation bar across tabs (matching Android `TopBarAccountButton`). Library also exposes the top-right `History` button.
- **Radio placement:** Keep Radio under Home below Explore (toggleable home section), never as a 5th bottom tab.
- **Unified Top Bar & Profile Visibility:**
  - Keep the top-bar **Profile** button visible whenever fewer than 3 other actions occupy the pill (`showProfile = nonProfileActionCount < 3`), hiding Profile only when `[Search] [Sort] [•••]` already fill 3 slots or inside Settings.
  - Keep Online Artist, Local Artist, and Library "Show all" grids unified on `[Search] [Sort] [Profile]`.
  - Hide the frosted top bar whenever a sub-mode draws its own header.

## Now Playing 5-Skin, Lyrics Loading & Music Video Parity (Hard)
Matches `NowPlayingScreen.kt`, `AlternateNowPlaying.kt`, `VinylRecord.kt`, `TapeDeck.kt`, `SpeakerNowPlaying.kt`, and `PlayerControls.kt`:
- **Shared Chrome & Sheet Recovery:** Minimal top drag handle (`36 × 4.5 pt`, no cluttered top menus or score pills); dynamic artwork-derived dark backdrop (never hardcoded purple; neutral charcoal fallback when no art or `reduceDynamicBlur` is enabled); clean 3-slot bottom bar (`Lyrics` · `Audio Output` · `Queue`); unified fixed-height [`AudioQualityTierBadge`](../Packages/ReChordKit/Sources/ReChordPlayerUI/Skins/Shared/AudioQualityTierBadge.swift) (`26 pt` standard / `22 pt` compact, reserving exact vertical height even when empty to prevent layout shift, and showing pulsing `waveform.badge.plus` + `"Upgrading quality"` while fetching/buffering remote sources or upgrading quality) opening `AudioPipelineSheet`; tappable `AutomixStatusBadgeView` opening `AutoMixOverviewSheet` during active transitions. Keep `NowPlayingSheetController.reconcileAfterSystemInterruption()` wired on foreground return and audio interruptions so a stranded sheet never blocks restoring from `MiniPlayerAccessory`.
- **Default Skin:** Centered square album art (`12 pt` corner radius, subtle pause scale), left-aligned Title + Artist with circular frosted `Favorite` and `More (⋯)` buttons on the right, ultra-thin borderless progress scrubber (`6 pt` idle → `10 pt` active, elapsed & remaining/total timestamps), clean bare `Previous` / large `Play-Pause` / `Next` transport glyphs, optional thin Volume row (respecting `hideVolumeBar`), and 3-slot bottom row.
- **Vinyl Skin:** Oversized cropped spinning grooved platter anchored upper-left (`VinylTonearmGeometry` proportions) with all `16` finishes (`VinylFinish`), micro-grooves, specular sheen, center album artwork label (`0.516 × radius`) + spindle hole, upper-right pivoting turntable tonearm (clearing status bar), left-aligned Title / Artist / live lyric line, and a vertical right-side column of circular frosted playback pill controls (`⋯`, `♥`, `⏮`, `▶/⏸`, `⏭`).
- **Poster Skin:** Edge-to-edge full-bleed top album artwork clipped along the bottom with ReChord's parabolic curved edge, a curved rim progress scrubber with rotated elapsed/remaining timestamps at its endpoints, toggleable outward-radiating curved rim spectrum bars (`posterVisualizer`), `PosterAutoMixOverlay` when live AutoMix is active, live lyric line (including simultaneous Original + Romanization + Translation expressive layers, with `PosterLyricsLayoutEngine` degenerate-size guarding) + Title / Artist on the left, and the vertical right-side transport rail.
- **Tape Deck Skin:** Open reel-to-reel transport (NOT a boxed cassette card) with two large staggered 3-window metallic reels (`5` finishes in `TapeDeckFinish`: Brushed Silver, Matte Graphite, Champagne Gold, Raw Titanium, Midnight Anodized, plus `tapeDeckWholeReels` option), dynamically wound brown/black magnetic tape packs reflecting playback progress, center album artwork on the reel hub, polished steel guide rollers, optical tape sensor with status LED, magnetic tape head + felt pressure pad + bronze leaf spring, left-aligned Title / Artist, and the vertical right-side transport rail.
- **Speaker Skin (`SpeakerSkinView.swift`):** Woofer driver rendered with metallic mounting flange, 8 countersunk bolts, rubber surround, 3 cone finishes (`SpeakerConeFinish`: Paper, Woven, Brushed aluminum), 3 color modes (`SpeakerColorMode`: Graphite, Match album art, Custom hex), optional `speakerFullView` ("Show the whole speaker") framing, curved arc scrubber along the outer bezel that clears the top pull handle (`SpeakerDriverGeometry` / `SpeakerArc`), and bass-reactive spring/follower cone excursion (`speakerMoveWithMusic`, `SpeakerSpringPhysics`, `SpeakerFollowerPhysics`, `SpeakerBeatDetector`) honoring `reduceAnimation`, plus full portrait and landscape layouts. Keep static chassis/cone `ImageRenderer` rasterization strictly outside SwiftUI `View.body` (async `.task(id:)` with live canvas fallback) so palette updates never re-enter AttributeGraph layout passes.
- **Unified Lyrics Loading Cue:** Across **all 5** Now Playing skins, show the animated pulsing lyrics dots cue (`AnimatedLyricsDots` / `LYRICS_LOADING_SENTINEL` parity) while lyrics load—honoring `reduceAnimation`, RTL, and VoiceOver. Never render static `"..."` text or random loading/intro phrases.
- **Switch to Music Video (Reliability Rule):** `ReChordPlayerEngine` MUST expose `@Observable`-backed `activeVideoPlayer` and `hasActiveVideoTrack` state so toggling Music Video immediately updates SwiftUI and mounts `MusicVideoPlayerView` with live frames, supporting portrait/landscape square-vs-original aspect ratio (`videoAspectSquare`, `VideoBoxLayoutMath`). See [AUDIO-DSP-RULES.md](AUDIO-DSP-RULES.md) for HLS reuse and MP4 probing rules.

## Exact Settings Hub & 12-Category Ordering (Hard)
Matches `SettingsSheet.kt`, `SettingsPrimitives.kt`, `SettingsChoicePages.kt`, and `AutomixSettingsScreen.kt`:
- Use ReChord's monochrome inset card grammar (`14 pt` corner radius, `16 pt` horizontal inset, `22 pt` monochrome `onBackground` icons, `0.5 pt` inset dividers, uppercase section headers, clean monochrome switches & chevrons) with live cross-category Settings search at top.
- Prefix output-specific controls cleanly (`"USB only"`, `"CoreAudio USB"`, `"Headphone jack only"`) and label per-DAC values clearly (`"Saved for this DAC"` where applicable).
- **Top Hub Sections in Exact Android Order:**
  1. **App Mode** segmented card (`Online & Local` / `Local Only`)
  2. **Account & Integrations** (YouTube Music, Spotify, Discord OAuth2 PKCE + legacy token fallback, ListenBrainz) + **Listen Together**
  3. **Audio Quality & Sources** (`Sources` with manifest URL / `rechord-addon://` share link / share code single & bulk import, `Direct Source Stream`, `Seamless Quality Upgrade`, `On Wi-Fi` quality picker, `On Mobile Data` quality picker, `Dolby Atmos / Spatial`, `Audio Pipeline`)
  4. **All 12 Settings Categories in Exact `SettingsCategory` Order** (hide `Downloads` and `Content Preferences` in `Local Only` mode):
     1. `Downloads`
     2. `Playback` (includes Equalizer / 20-Band Parametric EQ, Speed & Pitch / Concert Tuning, and dedicated monochrome `AutomixSettingsView` subpage with 5 curve previews, loudness/harmonic/smart-queue toggles, and live badge preview)
     3. `Content Preferences`
     4. `Appearance`
     5. `Performance`
     6. `Local Music`
     7. `Storage`
     8. `Your Data`
     9. `Miscellaneous` (includes **Network → Secure DNS**)
     10. `Diagnostics`
     11. `Language`
     12. `Credits`
  5. **Colophon:** Preserve `ReChordVersion.displayLabel` (`ReChord 1.32.6`) and `https://github.com/juliankreuz/ReChord-iOS`.

## Exact Universal `SongActionsMenu` Ordering (Hard)
Every song row across Home, Library, Local, Search, Queue, and Now Playing `⋯` MUST expose the unified actions menu matching Android `SongActionsMenu.kt` group order (showing context-applicable items):
1. **Queue & Selection (when in Queue):** `Select Songs`, `Remove from Queue`
2. **Player controls (when on Now Playing):** `Now Playing Layout` (+ active Vinyl/Tape/Speaker finish), `Switch to Music Video` / `Switch to Audio`, `Equalizer` (with active preset / Parametric EQ value), `Speed & Pitch` (with active speed/pitch/tuning badge), `Audio Pipeline`
3. **Quick actions:** `Like`, `Dislike` (online), `Share`
4. **Source & Version actions (when applicable):** `Upgrade Quality` / `Revert to Original`, `Convert to Video` / `Convert to Audio`
5. **Queue & Library:** `Add to Playlist`, `Remove from Playlist` (when in playlist), `Start Radio`, `Play Next`, `Add to Queue`, `Stop After This Track` (when playing), `Download` / `Saved to Downloads` (with cancel/retry/delete states), `Upload to WebDAV` (when configured), `Remove from Cache`, `Remove from History` (when in History), `Save Lyrics` (local), `Edit Audio Tags` (local), `Change Artwork` (local), `Remove from Library` / `Delete from Device` (local)
6. **Navigation & Info:** `Open Album`, `Open Artist`, `Open Folder` (local), `Song Info`
7. **Now Playing tools:** `Sleep Timer` (`Off`, `End of Track` / `Stop after this track`, `5/10/15/30/45/60 min`, `Custom`, plus `Fade out` toggle), `AutoMix Overview`, `Lyrics Offset`, `Copy Diagnostic Log`

## Data-Driven Sort Menus & Other Screens Parity
- **Data-Driven Sort Menus:** Every Sort menu (Online, Library, Local, Downloads, Cache) MUST dynamically show only applicable metadata fields that exist and vary on that page (no dead/constant fields, while preserving any active saved sort), including full release-date sorting (`ReleaseDateParser` `YYYY-MM-DD`) when release dates vary. Use **`Name`** (not `"Title"`) on Artists, Album Artists, Subscriptions, Genres, and Folders.
- **Collection & Hub Screens (`HomeView`, `LibraryView`, `LocalMusicView`, `SearchView`):** Bold display headers, equal monochrome `Play` / `Shuffle` buttons, subtle `0.5 pt` thumbnail borders (`thumbnailBorder`), monochrome inverted active pills, context-preserving full playlist/album queue playback when tapping a filtered search result (`DetailTrackPlaybackResolver`), Library **Favorite Local Artists** shelf (synced with local artist & album artist detail star toggles), Local Music Hub rows (`Songs`, `Hi-Res`, `Albums`, `Artists`, `Folders`), local album **Edit album tags** (`LocalBatchTagEditorSheet`, preserving mixed untouched fields), editable playlist toolbar actions (**Change cover** via `SquareCropSheet`, **Rename playlist**, **Delete playlist**), Downloads multi-select bulk **Add to playlist**, and local detail screens reusing online header/artwork layout grammar.
- **Sheets & Components (`MiniPlayerAccessory`, `QueueSheet`, `EqualizerSheet`, `PeqEditorSection`, `SpeedAndPitchSheet`, `AudioPipelineSheet`, `SongInfoSheet`, `PlaylistLinkImportSheet`, `LocalBatchTagEditorSheet`, `SyncedLyricsView`, `PlaylistPickerSheet`, `SquareCropSheet`):** 3-way `EqualizerSheet` (`12-Band`, interactive 2D `Tone Pad`, and 20-band `Parametric EQ` with AutoEQ `.txt` / Poweramp `.json` import), `SpeedAndPitchSheet` (`0.50×–2.00×`, `±12 st`, `440/432/528 Hz`), `AudioPipelineSheet` (including DSD-as-PCM software-volume explanation via `AudioPipelineVerdictHelpers`), refreshed `PlaylistLinkImportSheet` (5 services, Paste, cover preview, YouTube Music / On this device destination pills, Copy list, Retry loose match), `SongInfoSheet`, simultaneous Original + Romanization + Translation in `SyncedLyricsView`, monochrome `MiniPlayerAccessory` chrome, dark `InlineQueuePaneView` with upward/downward drag-to-reorder and single-line `Stop after this track` pill, and single-line ellipsis (`lineLimit(1)`) on pill, tab, and action labels.

## Responsive Layouts, Safe Areas, RTL & Accessibility
- **Portrait & Landscape:** Keep `FloatingBottomBar` and `MiniPlayer` side by side in landscape (capped total bar width matching Android `<= 880 dp` behavior) with an untinted `32 pt` A–Z quick-jump rail on long alphabetical lists.
- **2-Column Landscape Pickers/Editors:** Use 2-column landscape layouts for `NowPlayingLayoutPickerView`, skin appearance editors (`VinylAppearanceEditorView`, `SpeakerAppearanceEditorView`, `TapeDeckAppearanceEditorView`), and Local Tag Editor sheet.
- **Sheets & Keyboard Avoidance:** Make dialogs/sheets with `> 4` items vertically scrollable. Keep Search bars, Tag Editor fields, and Save buttons reachable above the soft keyboard in compact/landscape viewports, and preserve tap-outside keyboard dismissal (`ReChordKeyboardDismiss` / `KeyboardDismissPolicy`) across root tabs and presented sheets.
- **Safe Areas & Cutouts:** Respect horizontal and bottom safe areas / Dynamic Island / home indicator on root chrome and inside every sheet, popover, and dialog.
- **RTL, Touch Targets & Dynamic Type:** Use `Leading`/`Trailing` (never hardcoded `Left`/`Right`) for full RTL support (`he` locale), maintain `>= 44 pt` minimum touch targets (`48 dp` Android parity), support Dynamic Type scaling (`1.3×–2.0×`), and provide clear VoiceOver labels.

## Mandatory Album Artwork Pipeline (Hard)
- `SongArtworkView` and `ArtworkCache` MUST load and display real album art for **both** local embedded audio metadata (`localURL`) **and** remote URLs (`thumbnailURL`) across Home, Library, Local Music, Search, MiniPlayer, Queue, and all 5 Now Playing skins.
- Use singleflight deduplication, bounded `ImageIO` downsampling (`CGImageSourceCreateThumbnailAtIndex` + safe RGBA redraw to prevent `-6680` pixel buffer failures), high-res YouTube thumbnail normalization where appropriate, and task keys incorporating track identity + URL + target size so cell reuse never displays stale art.

## Localization (`App/Localizable.xcstrings`)
- Keep all `20` locales synchronized when adding or renaming user-facing strings (`de`, `en`, `es`, `fr`, `he`, `hi`, `id`, `it`, `ja`, `ko`, `pl`, `pt`, `ru`, `th`, `tr`, `vi`, `zh-HK`, `zh-Hans`, `zh-Hant`, `zh-TW`).
- Verify `Localizable.xcstrings` parses cleanly and has no missing keys before merging.

## Visual Verification Gate (Hard)
Before reporting iOS UI work done, follow the 3-way Simulator verification in [TESTING-AND-RELEASE.md](TESTING-AND-RELEASE.md): capture **settled** PNG screenshots (never mid-transition) of affected screens, skins, themes, orientations, and toggles; inspect critically for optical alignment, padding waste, overlap, contrast, and real artwork; and confirm clean console logs.

## Known Code Gaps to Align Later (Tracked Backlog)
All previously tracked Priority 1 & Priority 2 UI/UX parity items (including upstream `v1.32.6` 5-service playlist link import, full release-date sorting, single & bulk album tag editing across MP3/FLAC/M4A/M4B/ALAC/OGG/Opus, `SongInfoSheet`, cold-start paused queue restore, DSD software-volume pipeline explanation, and `PosterLyricsLayoutEngine` degenerate-size guarding, plus `v1.32.5` 20-band Parametric EQ, Speed/Pitch/Concert Tuning, Save Local Lyrics, simultaneous Original + Romanization + Translation lyrics, AutoMix reliability, and context-preserving filtered detail playback) are wired and verified.
- No open tracked SwiftUI parity gaps remain; add any newly introduced Android features here as upstream evolves.
