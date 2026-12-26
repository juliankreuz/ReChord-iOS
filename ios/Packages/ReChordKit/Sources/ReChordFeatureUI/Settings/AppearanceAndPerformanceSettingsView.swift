// Settings — Appearance, Lyrics Style & Performance category submenus.
// Matches Android SettingsGeneralSections.kt hierarchy with native iOS HIG controls.
import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordNetwork
import ReChordDesignSystem
import ReChordPlayerUI
import SwiftUI

// MARK: - Category 4: Appearance (Android SettingsGeneralSections.kt + iOS App Icon Parity)

struct AppearanceSettingsSubmenu: View {
    let player: ReChordPlayerEngine
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    private var isLocalOnly: Bool {
        player.settings.appMode == .localOnly
    }

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            VStack(spacing: 0) {
                // 1. Theme, Keep Screen On, Font
                ReChordSettingsGroup(header: ReChordL10n.string("theme", fallback: "Theme"), colors: colors) {
                    VStack(spacing: 0) {
                        ReChordSettingsRow(
                            icon: "circle.lefthalf.filled",
                            title: ReChordL10n.string("theme", fallback: "Theme"),
                            value: player.settings.preferredTheme.displayName,
                            colors: colors
                        )
                        segmentedPillControl(
                            options: AppThemePreference.allCases.map { themeShortLabel($0) },
                            selectedIndex: AppThemePreference.allCases.firstIndex(of: player.settings.preferredTheme) ?? 0,
                            colors: colors
                        ) { idx in
                            withAnimation(.snappy(duration: 0.2)) {
                                player.settings.preferredTheme = AppThemePreference.allCases[idx]
                            }
                        }
                    }

                    ReChordRowDivider(colors: colors)

                    VStack(spacing: 0) {
                        ReChordSettingsRow(
                            icon: "sun.max",
                            title: ReChordL10n.string("keep_screen_on", fallback: "Keep screen on"),
                            subtitle: ReChordL10n.string(
                                "keep_screen_on_subtitle",
                                fallback: "Prevent the screen from dimming while playing"
                            ),
                            colors: colors
                        )
                        segmentedPillControl(
                            options: KeepScreenOnMode.allCases.map { $0.displayName },
                            selectedIndex: KeepScreenOnMode.allCases.firstIndex(of: player.settings.keepScreenOnMode) ?? 0,
                            colors: colors
                        ) { idx in
                            withAnimation(.snappy(duration: 0.2)) {
                                player.settings.keepScreenOnMode = KeepScreenOnMode.allCases[idx]
                            }
                        }
                    }

                    ReChordRowDivider(colors: colors)

                    NavigationLink {
                        AppFontPickerView(
                            selection: Binding(
                                get: { player.settings.appFontStyle },
                                set: { player.settings.appFontStyle = $0 }
                            ),
                            hapticsEnabled: player.settings.hapticFeedback
                        )
                    } label: {
                        ReChordSettingsRow(
                            icon: "textformat",
                            title: ReChordL10n.string("font", fallback: "Font"),
                            subtitle: player.settings.appFontStyle.detail,
                            value: player.settings.appFontStyle.displayName,
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)
                }

                // 2. Visual Effects (Reduce animations, Dynamic blur, Blend effects, Liquid Glass)
                ReChordSettingsGroup(
                    header: ReChordL10n.string("visual_effects", fallback: "Visual effects"),
                    colors: colors
                ) {
                    ReChordSettingsToggleRow(
                        icon: "figure.walk.motion",
                        title: ReChordL10n.string("reduce_animation", fallback: "Reduce animation"),
                        subtitle: ReChordL10n.string(
                            "reduce_animation_subtitle",
                            fallback: "Minimize spring transitions and platter spin"
                        ),
                        isOn: Binding(
                            get: { player.settings.reduceAnimation },
                            set: { player.settings.reduceAnimation = $0 }
                        ),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "circle.dotted",
                        title: ReChordL10n.string("reduce_dynamic_blur", fallback: "Reduce dynamic blur"),
                        subtitle: ReChordL10n.string(
                            "reduce_dynamic_blur_subtitle",
                            fallback: "Use clean gradients instead of multi-point mesh blur"
                        ),
                        isOn: Binding(
                            get: { player.settings.reduceDynamicBlur },
                            set: { player.settings.reduceDynamicBlur = $0 }
                        ),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "square.on.square.intersection.dashed",
                        title: ReChordL10n.string("disable_blend_effects", fallback: "Disable blend effects"),
                        subtitle: ReChordL10n.string(
                            "disable_blend_effects_subtitle",
                            fallback: "Turn off translucent compositing overlays for crisp contrast"
                        ),
                        isOn: Binding(
                            get: { player.settings.disableBlendEffects },
                            set: { player.settings.disableBlendEffects = $0 }
                        ),
                        colors: colors
                    )
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "drop.halffull",
                        title: ReChordL10n.string("liquid_glass", fallback: "Liquid Glass"),
                        subtitle: ReChordL10n.string(
                            "liquid_glass_subtitle",
                            fallback: "Enable translucent glass chrome across bars and floating controls"
                        ),
                        isOn: Binding(
                            get: { player.settings.liquidGlassEnabled },
                            set: { player.settings.liquidGlassEnabled = $0 }
                        ),
                        colors: colors
                    )
                }

                // 3. Pages & Now Playing
                ReChordSettingsGroup(
                    header: ReChordL10n.string("pages_and_now_playing", fallback: "Pages & Now Playing"),
                    colors: colors
                ) {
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
                    if !isLocalOnly {
                        ReChordRowDivider(colors: colors)
                        ReChordSettingsToggleRow(
                            icon: "signature",
                            title: ReChordL10n.string("artist_signatures", fallback: "Artist signatures"),
                            subtitle: ReChordL10n.string(
                                "artist_signatures_subtitle",
                                fallback: "Show stylized artist headers when available on artist pages"
                            ),
                            isOn: Binding(
                                get: { player.settings.artistSignaturesEnabled },
                                set: { player.settings.artistSignaturesEnabled = $0 }
                            ),
                            colors: colors
                        )
                        ReChordRowDivider(colors: colors)
                        NavigationLink {
                            HomeSectionsSettingsSubmenu(settings: player.settings)
                        } label: {
                            ReChordSettingsRow(
                                icon: "rectangle.grid.1x2",
                                title: ReChordL10n.string("Home Sections", fallback: "Home sections"),
                                subtitle: ReChordL10n.string(
                                    "home_sections_subtitle",
                                    fallback: "Choose which Featured cards and Home shelves appear"
                                ),
                                showChevron: true,
                                colors: colors
                            )
                        }
                        .buttonStyle(.plain)
                    }
                    ReChordRowDivider(colors: colors)
                    NavigationLink {
                        NowPlayingLayoutSettingsView(player: player)
                    } label: {
                        ReChordSettingsRow(
                            icon: "square.inset.filled",
                            title: ReChordL10n.string("now_playing_layout", fallback: "Now Playing layout"),
                            subtitle: ReChordL10n.string(
                                "now_playing_layout_subtitle",
                                fallback: "Choose skin and customize Vinyl, Poster, Tape deck, and Speaker"
                            ),
                            value: player.settings.nowPlayingSkin.displayName,
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)
                    ReChordRowDivider(colors: colors)
                    ReChordSettingsToggleRow(
                        icon: "clock",
                        title: ReChordL10n.string("show_total_duration", fallback: "Show total duration"),
                        subtitle: ReChordL10n.string(
                            "show_total_duration_subtitle",
                            fallback: "Show track length instead of remaining countdown"
                        ),
                        isOn: Binding(
                            get: { player.settings.showTotalDuration },
                            set: { player.settings.showTotalDuration = $0 }
                        ),
                        colors: colors
                    )
                }

                // 4. Lyrics Customization (indented sub-rows when Synced Lyrics is enabled)
                ReChordSettingsGroup(header: ReChordL10n.string("open_lyrics", fallback: "Lyrics"), colors: colors) {
                    ReChordSettingsToggleRow(
                        icon: "captions.bubble",
                        title: ReChordL10n.string("synced_lyrics", fallback: "Synced lyrics"),
                        subtitle: ReChordL10n.string(
                            "synced_lyrics_subtitle",
                            fallback: "Fetch and synchronize time-stamped lyrics during playback"
                        ),
                        isOn: Binding(
                            get: { player.settings.syncedLyricsEnabled },
                            set: { player.settings.syncedLyricsEnabled = $0 }
                        ),
                        colors: colors
                    )
                    if player.settings.syncedLyricsEnabled {
                        ReChordSettingsSubRow(
                            icon: "eye.slash",
                            title: ReChordL10n.string("hide_lyrics_preview", fallback: "Hide lyrics preview"),
                            subtitle: ReChordL10n.string(
                                "hide_lyrics_preview_subtitle",
                                fallback: "Hide the inline live lyric line in Now Playing"
                            ),
                            isOn: Binding(
                                get: { player.settings.hideLyricsPreview },
                                set: { player.settings.hideLyricsPreview = $0 }
                            ),
                            colors: colors
                        )
                        ReChordRowDivider(startInset: 52, colors: colors)
                        NavigationLink {
                            LyricsStylePickerView(player: player)
                        } label: {
                            ReChordSettingsRow(
                                icon: "quote.bubble",
                                title: ReChordL10n.string("lyrics_style", fallback: "Lyrics style"),
                                value: player.settings.lyricsStyle.displayName,
                                showChevron: true,
                                colors: colors
                            )
                            .padding(.leading, 16)
                        }
                        .buttonStyle(.plain)
                        ReChordSettingsSubRow(
                            icon: "drop",
                            title: ReChordL10n.string("blur_unfocused_lyrics", fallback: "Blur unfocused lyrics"),
                            subtitle: ReChordL10n.string(
                                "blur_unfocused_lyrics_subtitle",
                                fallback: "Softly defocus surrounding lines in full-screen synced lyrics"
                            ),
                            isOn: Binding(
                                get: { player.settings.blurUnfocusedLyrics },
                                set: { player.settings.blurUnfocusedLyrics = $0 }
                            ),
                            colors: colors
                        )
                        ReChordSettingsSubRow(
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
                        ReChordSettingsSubRow(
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
                }

                // 5. App Icon Grid (iOS Alternate App Icons)
                AppIconPickerSection(settings: player.settings, colors: colors)
            }
            .padding(.bottom, 24)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle(ReChordL10n.string("appearance", fallback: "Appearance"))
    }

    private func themeShortLabel(_ theme: AppThemePreference) -> String {
        switch theme {
        case .system: return ReChordL10n.string("system", fallback: "System")
        case .light: return ReChordL10n.string("light", fallback: "Light")
        case .dark: return ReChordL10n.string("dark", fallback: "Dark")
        case .amoled: return ReChordL10n.string("theme_amoled", fallback: "AMOLED")
        }
    }

    private func segmentedPillControl(
        options: [String],
        selectedIndex: Int,
        colors: ReChordColors,
        onSelect: @escaping (Int) -> Void
    ) -> some View {
        HStack(spacing: 4) {
            ForEach(Array(options.enumerated()), id: \.offset) { idx, label in
                let selected = idx == selectedIndex
                Button {
                    onSelect(idx)
                } label: {
                    Text(label)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(selected ? colors.onPrimary : colors.onSurfaceVariant)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .padding(.horizontal, 4)
                        .background(
                            Capsule().fill(selected ? colors.primary : Color.clear)
                        )
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(
            Capsule()
                .fill(colors.onBackground.opacity(0.06))
                .overlay(Capsule().stroke(colors.outline, lineWidth: 0.75))
        )
        .padding(.leading, 52)
        .padding(.trailing, 16)
        .padding(.bottom, 14)
    }
}

struct LyricsStylePickerView: View {
    let player: ReChordPlayerEngine
    @Environment(\.dismiss) private var dismiss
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
                        dismiss()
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
