// Settings — Per-skin Now Playing layout customization subpages matching Android `SettingsChoicePages.kt` 1:1
// (Default, Vinyl, Poster, Tape deck, and Speaker) + retained iOS `Full disc in landscape`.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordDesignSystem
import ReChordPlayerUI
import SwiftUI

// MARK: - 1. Default Layout Settings

struct DefaultSkinSettingsView: View {
    let player: ReChordPlayerEngine
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            VStack(spacing: 0) {
                ReChordSettingsGroup(
                    header: ReChordL10n.string("skin_default_settings", fallback: "Default layout"),
                    colors: colors
                ) {
                    ReChordSettingsToggleRow(
                        icon: "speaker.slash",
                        title: ReChordL10n.string("hide_volume_bar", fallback: "Hide volume bar"),
                        subtitle: ReChordL10n.string(
                            "hide_volume_bar_subtitle",
                            fallback: "Hide the volume slider row and center transport controls"
                        ),
                        isOn: Binding(
                            get: { player.settings.hideVolumeBar(for: .default) },
                            set: { player.settings.setHideVolumeBar($0, for: .default) }
                        ),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "photo.fill",
                        title: ReChordL10n.string("full_screen_cover_art", fallback: "Full-screen cover art"),
                        subtitle: ReChordL10n.string(
                            "full_screen_cover_art_subtitle",
                            fallback: "Stretch album artwork edge-to-edge in Now Playing"
                        ),
                        isOn: Binding(
                            get: { player.settings.fullBleedArtwork },
                            set: { player.settings.fullBleedArtwork = $0 }
                        ),
                        colors: colors
                    )
                    if !player.settings.fullBleedArtwork {
                        ReChordSettingsSubRow(
                            icon: "aspectratio",
                            title: ReChordL10n.string("native_aspect_cover_art", fallback: "Original cover aspect ratio"),
                            subtitle: ReChordL10n.string(
                                "native_aspect_cover_art_subtitle",
                                fallback: "Show non-square artwork in its original shape on the Default layout"
                            ),
                            isOn: Binding(
                                get: { player.settings.nativeAspectArtwork },
                                set: { player.settings.nativeAspectArtwork = $0 }
                            ),
                            colors: colors
                        )
                    }
                    ReChordRowDivider(colors: colors)
                    VStack(alignment: .leading, spacing: 0) {
                        ReChordSettingsRow(
                            icon: "paintpalette",
                            title: ReChordL10n.string("player_theme", fallback: "Player theme"),
                            subtitle: ReChordL10n.string(
                                player.settings.playerTheme.subtitleL10nKey,
                                fallback: player.settings.playerTheme.subtitleFallback
                            ),
                            value: ReChordL10n.string(
                                player.settings.playerTheme.l10nKey,
                                fallback: player.settings.playerTheme.displayName
                            ),
                            colors: colors
                        )
                        Picker("", selection: Binding(
                            get: { player.settings.playerTheme },
                            set: { newTheme in
                                ReChordHaptics.tick(enabled: player.settings.hapticFeedback)
                                player.settings.playerTheme = newTheme
                                player.settings.dynamicArtworkTint = (newTheme != .simple)
                            }
                        )) {
                            ForEach(PlayerTheme.allCases) { theme in
                                Text(ReChordL10n.string(theme.l10nKey, fallback: theme.displayName))
                                    .tag(theme)
                            }
                        }
                        .pickerStyle(.segmented)
                        .padding(.leading, 52)
                        .padding(.trailing, 16)
                        .padding(.bottom, 14)
                    }
                }

                if player.settings.appMode != .localOnly {
                    ReChordSettingsGroup(
                        header: ReChordL10n.string("animated_cover_art", fallback: "Animated cover art"),
                        colors: colors
                    ) {
                        ReChordSettingsToggleRow(
                            icon: "play.square.stack",
                            title: ReChordL10n.string("animated_cover_art", fallback: "Animated cover art"),
                            subtitle: ReChordL10n.string(
                                "animated_cover_art_subtitle",
                                fallback: "Loop motion artwork when available on Default and Poster skins"
                            ),
                            isOn: Binding(
                                get: { player.settings.animatedCoverArt },
                                set: { player.settings.animatedCoverArt = $0 }
                            ),
                            colors: colors
                        )
                        if player.settings.animatedCoverArt {
                            ReChordRowDivider(startInset: 52, colors: colors)
                            NavigationLink {
                                SpotifyConnectView()
                            } label: {
                                ReChordSettingsRow(
                                    icon: "sparkles.tv",
                                    title: ReChordL10n.string("integrate_spotify_canvas", fallback: "Integrate Spotify Canvas"),
                                    subtitle: ReChordL10n.string(
                                        "integrate_spotify_canvas_subtitle",
                                        fallback: "Connect Spotify to unlock official looping Canvas clips"
                                    ),
                                    showChevron: true,
                                    colors: colors
                                )
                                .padding(.leading, 16)
                            }
                            .buttonStyle(.plain)

                            ReChordSettingsSubRow(
                                icon: "cellularbars",
                                title: ReChordL10n.string("animated_cover_cellular", fallback: "Load on mobile data"),
                                isOn: Binding(
                                    get: { player.settings.canvasOverCellular },
                                    set: { player.settings.canvasOverCellular = $0 }
                                ),
                                colors: colors
                            )
                            ReChordSettingsSubRow(
                                icon: "eye.slash",
                                title: ReChordL10n.string("spotify_canvas_auto_hide", fallback: "Auto-hide controls"),
                                subtitle: ReChordL10n.string(
                                    "spotify_canvas_auto_hide_subtitle",
                                    fallback: "Fade out player controls after a moment while animated cover art is playing"
                                ),
                                isOn: Binding(
                                    get: { player.settings.spotifyCanvasAutoHide },
                                    set: { player.settings.spotifyCanvasAutoHide = $0 }
                                ),
                                colors: colors
                            )
                        }
                    }
                }
            }
            .padding(.bottom, 24)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle(ReChordL10n.string("skin_default_settings", fallback: "Default layout"))
    }
}

// MARK: - 2. Vinyl Layout Settings

struct VinylSkinSettingsView: View {
    let player: ReChordPlayerEngine
    let previewSong: Song?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            ReChordSettingsGroup(
                header: ReChordL10n.string("layout_vinyl", fallback: "Vinyl"),
                colors: colors
            ) {
                NavigationLink {
                    VinylAppearanceEditorView(
                        settings: player.settings,
                        song: previewSong
                    )
                } label: {
                    ReChordSettingsRow(
                        icon: "opticaldisc",
                        title: ReChordL10n.string("vinyl_appearance", fallback: "Vinyl appearance"),
                        value: ReChordL10n.string(
                            player.settings.vinylFinish.l10nKey,
                            fallback: player.settings.vinylFinish.displayName
                        ),
                        showChevron: true,
                        colors: colors
                    )
                }
                .buttonStyle(.plain)

                ReChordRowDivider(colors: colors)

                ReChordSettingsToggleRow(
                    icon: "speaker.slash",
                    title: ReChordL10n.string("hide_volume_bar", fallback: "Hide volume bar"),
                    subtitle: ReChordL10n.string(
                        "hide_volume_bar_subtitle",
                        fallback: "Hide the volume slider row and center transport controls"
                    ),
                    isOn: Binding(
                        get: { player.settings.hideVolumeBar(for: .vinyl) },
                        set: { player.settings.setHideVolumeBar($0, for: .vinyl) }
                    ),
                    colors: colors
                )

                ReChordRowDivider(colors: colors)

                ReChordSettingsToggleRow(
                    icon: "rectangle.landscape.rotate",
                    title: ReChordL10n.string("vinyl_landscape_full_disc", fallback: "Full disc in landscape"),
                    subtitle: ReChordL10n.string(
                        "vinyl_landscape_full_disc_subtitle",
                        fallback: "Show the whole record in landscape instead of the cropped portrait style"
                    ),
                    isOn: Binding(
                        get: { player.settings.vinylFullDisc },
                        set: { player.settings.vinylFullDisc = $0 }
                    ),
                    colors: colors
                )
            }
            .padding(.bottom, 24)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle(ReChordL10n.string("layout_vinyl", fallback: "Vinyl"))
    }
}

// MARK: - 3. Poster Layout Settings

struct PosterSkinSettingsView: View {
    let player: ReChordPlayerEngine
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            ReChordSettingsGroup(
                header: ReChordL10n.string("poster_appearance", fallback: "Poster options"),
                colors: colors
            ) {
                ReChordSettingsToggleRow(
                    icon: "speaker.slash",
                    title: ReChordL10n.string("hide_volume_bar", fallback: "Hide volume bar"),
                    subtitle: ReChordL10n.string(
                        "hide_volume_bar_subtitle",
                        fallback: "Hide the volume slider row and center transport controls"
                    ),
                    isOn: Binding(
                        get: { player.settings.hideVolumeBar(for: .poster) },
                        set: { player.settings.setHideVolumeBar($0, for: .poster) }
                    ),
                    colors: colors
                )
                ReChordRowDivider(colors: colors)
                ReChordSettingsToggleRow(
                    icon: "waveform.path",
                    title: ReChordL10n.string("poster_visualizer", fallback: "Curved rim visualizer"),
                    subtitle: ReChordL10n.string(
                        "poster_visualizer_subtitle",
                        fallback: "Show live spectrum bars along the curved Poster edge"
                    ),
                    isOn: Binding(
                        get: { player.settings.posterVisualizer },
                        set: { player.settings.posterVisualizer = $0 }
                    ),
                    colors: colors
                )
                ReChordRowDivider(colors: colors)
                ReChordSettingsToggleRow(
                    icon: "captions.bubble",
                    title: ReChordL10n.string("synced_lyrics", fallback: "Synced lyrics"),
                    subtitle: ReChordL10n.string(
                        "poster_live_lyrics_subtitle",
                        fallback: "Show live synced lyrics directly beneath the curved artwork"
                    ),
                    isOn: Binding(
                        get: { player.settings.syncedLyricsEnabled },
                        set: { player.settings.syncedLyricsEnabled = $0 }
                    ),
                    colors: colors
                )
                ReChordRowDivider(colors: colors)
                ReChordSettingsToggleRow(
                    icon: "text.bubble",
                    title: ReChordL10n.string("poster_interactive_lyrics", fallback: "Poster interactive lyrics"),
                    subtitle: ReChordL10n.string(
                        "poster_interactive_lyrics_subtitle",
                        fallback: "Tap or scrub synced lyrics directly on the Poster layout"
                    ),
                    isOn: Binding(
                        get: { player.settings.syncedLyricsEnabled && player.settings.posterInteractiveLyrics },
                        set: { player.settings.posterInteractiveLyrics = $0 }
                    ),
                    disabled: !player.settings.syncedLyricsEnabled,
                    colors: colors
                )
                if player.settings.appMode != .localOnly {
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "sparkles.tv",
                        title: ReChordL10n.string("poster_animated_artwork", fallback: "Animated artwork on Poster"),
                        subtitle: ReChordL10n.string(
                            "poster_animated_artwork_subtitle",
                            fallback: "Show looping motion artwork inside the curved Poster frame"
                        ),
                        isOn: Binding(
                            get: { player.settings.animatedCoverArt && player.settings.posterAnimatedArtwork },
                            set: { player.settings.posterAnimatedArtwork = $0 }
                        ),
                        disabled: !player.settings.animatedCoverArt,
                        colors: colors
                    )
                }
            }
            .padding(.bottom, 24)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle(ReChordL10n.string("poster_appearance", fallback: "Poster options"))
    }
}

// MARK: - 4. Tape Deck Layout Settings

struct TapeDeckSkinSettingsView: View {
    let player: ReChordPlayerEngine
    let previewSong: Song?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            ReChordSettingsGroup(
                header: ReChordL10n.string("layout_tape_deck", fallback: "Tape deck"),
                colors: colors
            ) {
                NavigationLink {
                    TapeDeckAppearanceEditorView(
                        settings: player.settings,
                        song: previewSong
                    )
                } label: {
                    ReChordSettingsRow(
                        icon: "recordingtape",
                        title: ReChordL10n.string("tape_deck_appearance", fallback: "Tape deck appearance"),
                        value: ReChordL10n.string(
                            player.settings.tapeDeckFinish.l10nKey,
                            fallback: player.settings.tapeDeckFinish.displayName
                        ),
                        showChevron: true,
                        colors: colors
                    )
                }
                .buttonStyle(.plain)

                ReChordRowDivider(colors: colors)

                ReChordSettingsToggleRow(
                    icon: "speaker.slash",
                    title: ReChordL10n.string("hide_volume_bar", fallback: "Hide volume bar"),
                    subtitle: ReChordL10n.string(
                        "hide_volume_bar_subtitle",
                        fallback: "Hide the volume slider row and center transport controls"
                    ),
                    isOn: Binding(
                        get: { player.settings.hideVolumeBar(for: .tapeDeck) },
                        set: { player.settings.setHideVolumeBar($0, for: .tapeDeck) }
                    ),
                    colors: colors
                )

                ReChordRowDivider(colors: colors)

                ReChordSettingsToggleRow(
                    icon: "rectangle.landscape.rotate",
                    title: ReChordL10n.string("tape_deck_whole_reels", fallback: "Whole reels in landscape"),
                    subtitle: ReChordL10n.string(
                        "tape_deck_whole_reels_subtitle",
                        fallback: "Fit both reels completely on screen when rotated sideways"
                    ),
                    isOn: Binding(
                        get: { player.settings.tapeDeckWholeReels },
                        set: { player.settings.tapeDeckWholeReels = $0 }
                    ),
                    colors: colors
                )

                ReChordRowDivider(colors: colors)

                ReChordSettingsToggleRow(
                    icon: "arrow.left.and.right",
                    title: ReChordL10n.string("tape_deck_reels_level", fallback: "Line up reels side by side"),
                    subtitle: ReChordL10n.string(
                        "tape_deck_reels_level_subtitle",
                        fallback: "Place both reels horizontally level instead of diagonally staggered"
                    ),
                    isOn: Binding(
                        get: { player.settings.tapeDeckReelsLevel },
                        set: { player.settings.tapeDeckReelsLevel = $0 }
                    ),
                    colors: colors
                )
            }
            .padding(.bottom, 24)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle(ReChordL10n.string("layout_tape_deck", fallback: "Tape deck"))
    }
}

// MARK: - 5. Speaker Layout Settings

struct SpeakerSkinSettingsView: View {
    let player: ReChordPlayerEngine
    let previewSong: Song?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            ReChordSettingsGroup(
                header: ReChordL10n.string("layout_speaker", fallback: "Speaker"),
                colors: colors
            ) {
                NavigationLink {
                    SpeakerAppearanceEditorView(
                        settings: player.settings,
                        song: previewSong
                    )
                } label: {
                    ReChordSettingsRow(
                        icon: "hifispeaker",
                        title: ReChordL10n.string("speaker_appearance", fallback: "Speaker appearance"),
                        value: player.settings.speakerConeFinish.displayName,
                        showChevron: true,
                        colors: colors
                    )
                }
                .buttonStyle(.plain)

                ReChordRowDivider(colors: colors)

                ReChordSettingsToggleRow(
                    icon: "speaker.slash",
                    title: ReChordL10n.string("hide_volume_bar", fallback: "Hide volume bar"),
                    subtitle: ReChordL10n.string(
                        "hide_volume_bar_subtitle",
                        fallback: "Hide the volume slider row and center transport controls"
                    ),
                    isOn: Binding(
                        get: { player.settings.hideVolumeBar(for: .speaker) },
                        set: { player.settings.setHideVolumeBar($0, for: .speaker) }
                    ),
                    colors: colors
                )
            }
            .padding(.bottom, 24)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle(ReChordL10n.string("layout_speaker", fallback: "Speaker"))
    }
}
