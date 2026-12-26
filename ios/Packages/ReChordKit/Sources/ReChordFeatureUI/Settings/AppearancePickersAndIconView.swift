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
    /// Stable preview song captured on appear so live playback ticks never recreate pushed skin editors.
    @State private var snapshottedPreviewSong: Song? = nil

    private func resolvePreviewSong() -> Song? {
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
                        VinylSkinSettingsView(
                            player: player,
                            previewSong: snapshottedPreviewSong
                        )
                    } label: {
                        ReChordSettingsRow(
                            icon: "opticaldisc",
                            title: ReChordL10n.string("layout_vinyl", fallback: "Vinyl"),
                            subtitle: ReChordL10n.string(
                                "vinyl_layout_settings_subtitle",
                                fallback: "Record finish, colors, volume bar, and landscape disc"
                            ),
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
                        TapeDeckSkinSettingsView(
                            player: player,
                            previewSong: snapshottedPreviewSong
                        )
                    } label: {
                        ReChordSettingsRow(
                            icon: "recordingtape",
                            title: ReChordL10n.string("layout_tape_deck", fallback: "Tape deck"),
                            subtitle: ReChordL10n.string(
                                "tape_deck_layout_settings_subtitle",
                                fallback: "Reel finish, cover placement, tape color, and landscape reels"
                            ),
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

                    NavigationLink {
                        SpeakerSkinSettingsView(
                            player: player,
                            previewSong: snapshottedPreviewSong
                        )
                    } label: {
                        ReChordSettingsRow(
                            icon: "hifispeaker",
                            title: ReChordL10n.string("layout_speaker", fallback: "Speaker"),
                            subtitle: ReChordL10n.string(
                                "speaker_layout_settings_subtitle",
                                fallback: "Cone finish, color, excursion, and volume bar"
                            ),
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
        .onAppear {
            if snapshottedPreviewSong == nil {
                snapshottedPreviewSong = resolvePreviewSong()
            }
        }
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
