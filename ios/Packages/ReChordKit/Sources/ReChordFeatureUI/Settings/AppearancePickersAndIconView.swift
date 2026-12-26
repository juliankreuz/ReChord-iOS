// Settings — App Icon picker, Font style picker, and Now Playing Layout & per-skin subpages.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordDesignSystem
import ReChordPlayerUI
import SwiftUI
#if os(iOS)
import UIKit
#endif

// MARK: - App Icon Picker Grid (iOS Alternate App Icons)

struct AppIconPickerSection: View {
    let settings: AppSettings
    let colors: ReChordColors
    @State private var selectedIcon: AppIconOption = .default
    @State private var iconError: String?
    @State private var isApplying = false

    private let columns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
    ]

    var body: some View {
        ReChordSettingsGroup(
            header: ReChordL10n.string("app_icon", fallback: "App icon"),
            footer: ReChordL10n.string(
                "app_icon_footer",
                fallback: "Choose the icon shown on your Home Screen."
            ),
            colors: colors
        ) {
            LazyVGrid(columns: columns, spacing: 14) {
                ForEach(AppIconOption.allCases) { option in
                    let isSelected = selectedIcon == option
                    Button {
                        applyIcon(option)
                    } label: {
                        VStack(spacing: 7) {
                            ZStack(alignment: .bottomTrailing) {
                                Image(option.previewImageName, bundle: .main)
                                    .resizable()
                                    .interpolation(.high)
                                    .aspectRatio(contentMode: .fit)
                                    .frame(width: 64, height: 64)
                                    .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 15, style: .continuous)
                                            .stroke(
                                                isSelected ? colors.primary : colors.outline.opacity(0.6),
                                                lineWidth: isSelected ? 2.5 : 0.75
                                            )
                                    )
                                    .shadow(color: .black.opacity(0.18), radius: 4, y: 2)

                                if isSelected {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 18, weight: .semibold))
                                        .foregroundStyle(colors.onPrimary, colors.primary)
                                        .offset(x: 4, y: 4)
                                }
                            }

                            Text(option.displayName)
                                .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular))
                                .foregroundStyle(isSelected ? colors.onBackground : colors.onSurfaceVariant)
                                .lineLimit(2)
                                .multilineTextAlignment(.center)
                                .minimumScaleFactor(0.85)
                                .frame(minHeight: 28, alignment: .top)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isApplying)
                    .accessibilityLabel(option.displayName)
                    .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 16)
        }
        .onAppear {
            syncCurrentIcon()
        }
        .alert(
            ReChordL10n.string("app_icon", fallback: "App icon"),
            isPresented: Binding(
                get: { iconError != nil },
                set: { if !$0 { iconError = nil } }
            )
        ) {
            Button(ReChordL10n.string("ok", fallback: "OK"), role: .cancel) {
                iconError = nil
            }
        } message: {
            Text(iconError ?? "")
        }
    }

    private func syncCurrentIcon() {
        #if os(iOS)
        let current = AppIconOption.fromAlternateIconName(UIApplication.shared.alternateIconName)
        selectedIcon = current
        if settings.appIconOption != current {
            settings.appIconOption = current
        }
        #else
        selectedIcon = settings.appIconOption
        #endif
    }

    private func applyIcon(_ option: AppIconOption) {
        guard option != selectedIcon else { return }
        #if os(iOS)
        guard UIApplication.shared.supportsAlternateIcons else {
            iconError = ReChordL10n.string(
                "app_icon_unsupported",
                fallback: "Alternate app icons are not supported on this device."
            )
            return
        }
        isApplying = true
        Task { @MainActor in
            defer { isApplying = false }
            do {
                try await UIApplication.shared.setAlternateIconName(option.alternateIconName)
                selectedIcon = option
                settings.appIconOption = option
                if settings.hapticFeedback {
                    UISelectionFeedbackGenerator().selectionChanged()
                }
            } catch {
                syncCurrentIcon()
                iconError = error.localizedDescription
            }
        }
        #else
        selectedIcon = option
        settings.appIconOption = option
        #endif
    }
}

// MARK: - App Font Style Picker

struct AppFontPickerView: View {
    @Binding var selection: AppFontStyle
    var hapticsEnabled: Bool = true
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            ReChordSettingsGroup(
                header: ReChordL10n.string("font", fallback: "Font"),
                footer: ReChordL10n.string(
                    "app_font_footer",
                    fallback: "Choose between ReChord's modern lighter typography or the denser legacy style."
                ),
                colors: colors
            ) {
                ForEach(Array(AppFontStyle.allCases.enumerated()), id: \.element.id) { idx, style in
                    if idx > 0 {
                        ReChordRowDivider(startInset: 16, colors: colors)
                    }
                    Button {
                        selection = style
                        #if os(iOS)
                        if hapticsEnabled {
                            UISelectionFeedbackGenerator().selectionChanged()
                        }
                        #endif
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(style.displayName)
                                    .font(.system(size: 16))
                                    .foregroundStyle(colors.onBackground)
                                Text(style.detail)
                                    .font(.system(size: 13))
                                    .foregroundStyle(colors.onSurfaceVariant)
                            }
                            Spacer()
                            if selection == style {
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
        .navigationTitle(ReChordL10n.string("font", fallback: "Font"))
    }
}

// MARK: - Now Playing Layout & Per-Skin Settings Subpage

struct NowPlayingLayoutSettingsView: View {
    let player: ReChordPlayerEngine
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @State private var showLayoutPicker = false

    private var previewSong: Song? {
        if let current = player.currentSong { return current }
        if let queued = player.queue.items.first(where: { $0.localURL != nil || $0.effectiveThumbnailURL != nil }) {
            return queued
        }
        return player.settings.likedSongs.first(where: { $0.localURL != nil || $0.effectiveThumbnailURL != nil })
    }

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            VStack(spacing: 0) {
                ReChordSettingsGroup(
                    header: ReChordL10n.string("now_playing_layout", fallback: "Now Playing layout"),
                    colors: colors
                ) {
                    Button {
                        showLayoutPicker = true
                    } label: {
                        ReChordSettingsRow(
                            icon: skinIcon(player.settings.nowPlayingSkin),
                            title: ReChordL10n.string("choose_layout_preview", fallback: "Visual layout picker"),
                            subtitle: skinSubtitle(player.settings.nowPlayingSkin),
                            value: player.settings.nowPlayingSkin.displayName,
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)
                }

                ReChordSettingsGroup(
                    header: ReChordL10n.string("skin_customization", fallback: "Skin customization"),
                    colors: colors
                ) {
                    NavigationLink {
                        DefaultSkinSettingsView(player: player)
                    } label: {
                        ReChordSettingsRow(
                            icon: "square.inset.filled",
                            title: ReChordL10n.string("skin_default_settings", fallback: "Default layout"),
                            subtitle: ReChordL10n.string(
                                "skin_default_settings_subtitle",
                                fallback: "Cover art, animated artwork, backdrop, and volume bar"
                            ),
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)

                    ReChordRowDivider(colors: colors)

                    NavigationLink {
                        VinylAppearanceEditorView(
                            settings: player.settings,
                            song: previewSong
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
                        PosterSkinSettingsView(player: player)
                    } label: {
                        ReChordSettingsRow(
                            icon: "photo",
                            title: ReChordL10n.string("poster_appearance", fallback: "Poster options"),
                            subtitle: ReChordL10n.string(
                                "poster_appearance_subtitle",
                                fallback: "Rim visualizer, interactive lyrics, and motion art"
                            ),
                            showChevron: true,
                            colors: colors
                        )
                    }
                    .buttonStyle(.plain)

                    ReChordRowDivider(colors: colors)

                    NavigationLink {
                        TapeDeckAppearanceEditorView(
                            settings: player.settings,
                            song: previewSong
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
                }
            }
            .padding(.bottom, 24)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle(ReChordL10n.string("now_playing_layout", fallback: "Now Playing layout"))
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

// MARK: - Default & Poster Skin Settings Subpages

struct DefaultSkinSettingsView: View {
    let player: ReChordPlayerEngine
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        ScrollView {
            ReChordSettingsGroup(
                header: ReChordL10n.string("skin_default_settings", fallback: "Default layout"),
                colors: colors
            ) {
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
                    title: ReChordL10n.string("dynamic_artwork_backdrop", fallback: "Dynamic artwork backdrop"),
                    subtitle: ReChordL10n.string(
                        "dynamic_artwork_backdrop_subtitle",
                        fallback: "Derive dark player backdrop tones from active album cover"
                    ),
                    isOn: Binding(
                        get: { player.settings.dynamicArtworkTint },
                        set: { player.settings.dynamicArtworkTint = $0 }
                    ),
                    colors: colors
                )
                ReChordRowDivider(colors: colors)
                ReChordSettingsToggleRow(
                    icon: "speaker.slash",
                    title: ReChordL10n.string("hide_volume_bar", fallback: "Hide volume bar"),
                    subtitle: ReChordL10n.string(
                        "hide_volume_bar_subtitle",
                        fallback: "Hide the volume slider row and center transport controls"
                    ),
                    isOn: Binding(
                        get: { player.settings.hideVolumeBar },
                        set: { player.settings.hideVolumeBar = $0 }
                    ),
                    colors: colors
                )
            }
            .padding(.bottom, 24)
        }
        .background(colors.background.ignoresSafeArea())
        .navigationTitle(ReChordL10n.string("skin_default_settings", fallback: "Default layout"))
    }
}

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
                    icon: "waveform.path",
                    title: ReChordL10n.string("poster_visualizer", fallback: "Poster rim visualizer"),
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
                    icon: "text.bubble",
                    title: ReChordL10n.string("poster_interactive_lyrics", fallback: "Poster interactive lyrics"),
                    subtitle: ReChordL10n.string(
                        "poster_interactive_lyrics_subtitle",
                        fallback: "Show live synced lyrics directly beneath the curved Poster artwork"
                    ),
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
