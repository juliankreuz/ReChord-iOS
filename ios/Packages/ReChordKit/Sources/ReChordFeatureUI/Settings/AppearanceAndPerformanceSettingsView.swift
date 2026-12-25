// Settings — Appearance, Lyrics Style & Performance category submenus.
import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordNetwork
import ReChordDesignSystem
import ReChordPlayerUI
import SwiftUI

// MARK: - Category 4: Appearance (Theme + Now Playing Skins & Finishes + Player Chrome)

struct AppearanceSettingsSubmenu: View {
    let player: ReChordPlayerEngine
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @State private var showLayoutPicker = false

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            VStack(spacing: 0) {
                ReChordSettingsGroup(header: "Theme", colors: colors) {
                    ForEach(Array(AppThemePreference.allCases.enumerated()), id: \.element.id) { idx, theme in
                        if idx > 0 {
                            ReChordRowDivider(startInset: 16, colors: colors)
                        }
                        Button {
                            player.settings.preferredTheme = theme
                        } label: {
                            HStack {
                                Text(theme.displayName)
                                    .font(.system(size: 16))
                                    .foregroundStyle(colors.onBackground)
                                Spacer()
                                if player.settings.preferredTheme == theme {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(colors.primary)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }

                // Visual Now Playing Layout Picker (Default / Vinyl / Poster / Tape deck)
                ReChordSettingsGroup(header: ReChordL10n.string("now_playing_layout", fallback: "Now Playing layout"), colors: colors) {
                    Button {
                        showLayoutPicker = true
                    } label: {
                        ReChordSettingsRow(
                            icon: skinIcon(player.settings.nowPlayingSkin),
                            title: ReChordL10n.string("now_playing_layout", fallback: "Now Playing layout"),
                            subtitle: skinSubtitle(player.settings.nowPlayingSkin),
                            value: player.settings.nowPlayingSkin.displayName,
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)
                }

                // Vinyl, Poster & Tape Deck Customization
                ReChordSettingsGroup(header: "Skin Finishes", colors: colors) {
                    NavigationLink {
                        VinylAppearanceEditorView(
                            settings: player.settings,
                            song: player.currentSong
                        )
                    } label: {
                        ReChordSettingsRow(
                            icon: "opticaldisc",
                            title: ReChordL10n.string("vinyl_appearance", fallback: "Vinyl appearance"),
                            value: player.settings.vinylCustomColorHex != nil ? "Custom" : player.settings.vinylFinish.displayName,
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)
                    ReChordRowDivider(colors: colors)
                    NavigationLink {
                        TapeDeckAppearanceEditorView(
                            settings: player.settings,
                            song: player.currentSong
                        )
                    } label: {
                        ReChordSettingsRow(
                            icon: "recordingtape",
                            title: ReChordL10n.string("tape_deck_appearance", fallback: "Tape deck appearance"),
                            value: player.settings.tapeDeckCustomColorHex != nil ? "Custom" : player.settings.tapeDeckFinish.displayName,
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)
                    ReChordRowDivider(colors: colors)
                    NavigationLink {
                        SpeakerAppearanceEditorView(
                            settings: player.settings,
                            song: player.currentSong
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
                        icon: "waveform.path",
                        title: "Poster Rim Visualizer",
                        subtitle: "Show live spectrum bars along the curved Poster edge",
                        isOn: Binding(
                            get: { player.settings.posterVisualizer },
                            set: { player.settings.posterVisualizer = $0 }
                        ),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "text.bubble",
                        title: "Poster Interactive Lyrics",
                        subtitle: "Show live synced lyrics directly beneath the curved Poster artwork",
                        isOn: Binding(
                            get: { player.settings.posterInteractiveLyrics },
                            set: { player.settings.posterInteractiveLyrics = $0 }
                        ),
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
                            colors: colors
                        )
                        .disabled(!player.settings.animatedCoverArt)
                        .opacity(player.settings.animatedCoverArt ? 1.0 : 0.45)
                    }
                }

                // Lyrics Customization
                ReChordSettingsGroup(header: "Lyrics", colors: colors) {
                    ReChordSettingsToggleRow(
                        icon: "captions.bubble",
                        title: "Synced Lyrics",
                        subtitle: "Fetch and synchronize time-stamped lyrics during playback",
                        isOn: Binding(
                            get: { player.settings.syncedLyricsEnabled },
                            set: { player.settings.syncedLyricsEnabled = $0 }
                        ),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    NavigationLink {
                        LyricsStylePickerView(player: player)
                    } label: {
                        ReChordSettingsRow(
                            icon: "quote.bubble",
                            title: "Lyrics Style",
                            value: player.settings.lyricsStyle.displayName,
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "eye.slash",
                        title: "Hide Lyrics Preview",
                        subtitle: "Hide the inline live lyric line in Now Playing",
                        isOn: Binding(
                            get: { player.settings.hideLyricsPreview },
                            set: { player.settings.hideLyricsPreview = $0 }
                        ),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "drop",
                        title: "Blur Unfocused Lyrics",
                        subtitle: "Softly defocus surrounding lines in full-screen synced lyrics",
                        isOn: Binding(
                            get: { player.settings.blurUnfocusedLyrics },
                            set: { player.settings.blurUnfocusedLyrics = $0 }
                        ),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "character.book.closed",
                        title: ReChordL10n.string("auto_romanize_lyrics", fallback: "Auto-romanize lyrics"),
                        subtitle: ReChordL10n.string(
                            "auto_romanize_lyrics_subtitle",
                            fallback: "Automatically show romanized pronunciation for non-Latin lyrics"
                        ),
                        isOn: Binding(
                            get: { player.settings.autoRomanizeLyrics },
                            set: { player.settings.autoRomanizeLyrics = $0 }
                        ),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "arrow.up.arrow.down",
                        title: ReChordL10n.string("swap_translated_lyrics", fallback: "Swap translated lyrics"),
                        subtitle: ReChordL10n.string(
                            "swap_translated_lyrics_subtitle",
                            fallback: "Show translated or romanized lyrics as the main text with the original underneath"
                        ),
                        isOn: Binding(
                            get: { player.settings.swapTranslatedLyrics },
                            set: { player.settings.swapTranslatedLyrics = $0 }
                        ),
                        colors: colors
                    )
                }

                // Player Chrome options (Android Appearance toggles)
                ReChordSettingsGroup(header: "Now Playing Display", colors: colors) {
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
                        ReChordRowDivider(colors: colors)
                        ReChordSettingsToggleRow(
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
                    ReChordSettingsToggleRow(
                        icon: "rectangle.portrait.tophalf.inset.filled",
                        title: ReChordL10n.string("full_screen_detail_cover", fallback: "Full-screen detail cover"),
                        subtitle: ReChordL10n.string(
                            "full_screen_detail_cover_subtitle",
                            fallback: "Stretch cover artwork edge-to-edge on album, artist, and folder pages"
                        ),
                        isOn: Binding(
                            get: { player.settings.fullBleedDetailArtwork },
                            set: { player.settings.fullBleedDetailArtwork = $0 }
                        ),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "circle.hexagongrid.fill",
                        title: ReChordL10n.string("detail_mesh_background", fallback: "Artwork mesh background"),
                        subtitle: ReChordL10n.string(
                            "detail_mesh_background_subtitle",
                            fallback: "Use Now Playing's multi-color artwork mesh behind album and artist pages"
                        ),
                        isOn: Binding(
                            get: { player.settings.detailMeshBackground },
                            set: { player.settings.detailMeshBackground = $0 }
                        ),
                        colors: colors
                    )
                    if player.settings.appMode != .localOnly {
                        ReChordRowDivider(colors: colors)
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
                            ReChordSettingsSubRow(
                                icon: "cellularbars",
                                title: ReChordL10n.string("animated_cover_cellular", fallback: "Load on mobile data"),
                                isOn: Binding(
                                    get: { player.settings.canvasOverCellular },
                                    set: { player.settings.canvasOverCellular = $0 }
                                ),
                                colors: colors
                            )
                        }
                    }
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "paintpalette",
                        title: "Dynamic Artwork Backdrop",
                        subtitle: "Derive dark player backdrop tones from active album cover",
                        isOn: Binding(
                            get: { player.settings.dynamicArtworkTint },
                            set: { player.settings.dynamicArtworkTint = $0 }
                        ),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "speaker.slash",
                        title: "Hide Volume Bar",
                        subtitle: "Hide the volume slider row and center transport controls",
                        isOn: Binding(
                            get: { player.settings.hideVolumeBar },
                            set: { player.settings.hideVolumeBar = $0 }
                        ),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "clock",
                        title: "Show Total Duration",
                        subtitle: "Show track length instead of remaining countdown",
                        isOn: Binding(
                            get: { player.settings.showTotalDuration },
                            set: { player.settings.showTotalDuration = $0 }
                        ),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "rectangle.topthird.inset.filled",
                        title: "Hide Status Bar in Player",
                        subtitle: "Full-bleed immersive Now Playing view",
                        isOn: Binding(
                            get: { player.settings.hideStatusBarInPlayer },
                            set: { player.settings.hideStatusBarInPlayer = $0 }
                        ),
                        colors: colors
                    )
                }
            }
            .padding(.bottom, 24)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle("Appearance")
        .sheet(isPresented: $showLayoutPicker) {
            NowPlayingLayoutPickerView(
                player: player,
                openedFromSettings: true
            ) { chosen in
                player.settings.nowPlayingSkin = chosen
            }
            .environment(\.rechordThemePreference, player.settings.preferredTheme)
            .preferredColorScheme(player.settings.preferredTheme.preferredColorScheme)
        }
    }

    private func skinIcon(_ skin: NowPlayingSkin) -> String {
        switch skin {
        case .default: return "square.inset.filled"
        case .vinyl: return "opticaldisc"
        case .poster: return "photo"
        case .tapeDeck: return "recordingtape"
        case .speaker: return "hifispeaker"
        }
    }

    private func skinSubtitle(_ skin: NowPlayingSkin) -> String {
        switch skin {
        case .default: return "Full artwork with dynamic backdrop"
        case .vinyl: return "Spinning record platter & turntable tonearm"
        case .poster: return "Full-bleed curved cover with rim visualizer"
        case .tapeDeck: return "Open reel-to-reel deck with magnetic tape transport"
        case .speaker: return "Acoustic driver with live bass excursion & curved arc"
        }
    }
}

struct LyricsStylePickerView: View {
    let player: ReChordPlayerEngine
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            ReChordSettingsGroup(header: "Synced Lyrics Animation", colors: colors) {
                ForEach(Array(LyricsStyle.allCases.enumerated()), id: \.element.id) { idx, style in
                    if idx > 0 {
                        ReChordRowDivider(startInset: 16, colors: colors)
                    }
                    Button {
                        player.settings.lyricsStyle = style
                    } label: {
                        HStack {
                            Text(style.displayName)
                                .font(.system(size: 16))
                                .foregroundStyle(colors.onBackground)
                            Spacer()
                            if player.settings.lyricsStyle == style {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(colors.primary)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 13)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.bottom, 24)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle("Lyrics Style")
    }
}

// MARK: - Category 5: Performance

struct PerformanceSettingsSubmenu: View {
    let player: ReChordPlayerEngine
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            VStack(spacing: 0) {
                ReChordSettingsGroup(
                    header: "Motion & Rendering",
                    footer: "High-Performance Mode simplifies player backdrops and pauses continuous reel/vinyl motion for maximum battery life.",
                    colors: colors
                ) {
                    ReChordSettingsToggleRow(
                        icon: "bolt",
                        title: "High-Performance Mode",
                        subtitle: "Prefer lightweight surfaces and low power draw",
                        isOn: Binding(
                            get: { player.settings.highPerformanceMode },
                            set: { player.settings.highPerformanceMode = $0 }
                        ),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "circle.dotted",
                        title: "Reduce Dynamic Blur",
                        subtitle: "Use clean gradients instead of multi-point mesh blur",
                        isOn: Binding(
                            get: { player.settings.reduceDynamicBlur },
                            set: { player.settings.reduceDynamicBlur = $0 }
                        ),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "figure.walk.motion",
                        title: "Reduce Animations",
                        subtitle: "Minimize spring transitions and platter spin",
                        isOn: Binding(
                            get: { player.settings.reduceAnimation },
                            set: { player.settings.reduceAnimation = $0 }
                        ),
                        colors: colors
                    )
                }

                ReChordSettingsGroup(header: "Streaming", colors: colors) {
                    ReChordSettingsToggleRow(
                        icon: "forward.frame",
                        title: "Preload Next Track",
                        subtitle: "Warm up the next queued track for instant skip & gapless handoff",
                        isOn: Binding(
                            get: { player.settings.preloadNextTrack },
                            set: { player.settings.preloadNextTrack = $0 }
                        ),
                        colors: colors
                    )
                }
            }
            .padding(.bottom, 24)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle("Performance")
    }
}
