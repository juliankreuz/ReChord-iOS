// ReChordPlayerUI — Visual Vinyl Appearance Editor matching Android `VinylAppearanceEditor.kt`
// with retained iOS `Full disc in landscape` toggle.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordCore
import ReChordDesignSystem
import ReChordLibrary
import SwiftUI

public struct VinylAppearanceEditorView: View {
    public let settings: AppSettings
    public let song: Song?
    public let tintSample: ArtworkTintSample

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @State private var primaryHexDraft: String = ""
    @State private var secondaryHexDraft: String = ""
    @State private var extractedTintSample: ArtworkTintSample? = nil

    /// Exact Android `VinylAppearanceEditor.kt` primary record swatches.
    private static let primaryPresets: [(name: String, hex: String)] = [
        ("Obsidian", "14161A"),
        ("Crimson", "C53C54"),
        ("Amber", "D39433"),
        ("Emerald", "278170"),
        ("Cobalt", "33668D"),
        ("Violet", "704D99"),
        ("Cream", "E3D8BE"),
    ]

    /// Exact Android `VinylAppearanceEditor.kt` accent/secondary wax swatches.
    private static let accentPresets: [(name: String, hex: String)] = [
        ("Ivory", "F2ECE1"),
        ("Rose", "E05A72"),
        ("Gold", "E8B75B"),
        ("Mint", "4BB5A0"),
        ("Sky", "669FD4"),
        ("Lavender", "B084E6"),
    ]

    public init(settings: AppSettings, song: Song? = nil, tintSample: ArtworkTintSample = .neutral) {
        self.settings = settings
        self.song = song
        self.tintSample = tintSample
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private var effectiveTintSample: ArtworkTintSample {
        if tintSample != .neutral { return tintSample }
        return extractedTintSample ?? .neutral
    }

    private var primarySwatches: [(name: String, hex: String)] {
        SkinAppearanceHelpers.buildSwatches(presets: Self.primaryPresets, tintSample: effectiveTintSample)
    }

    private var accentSwatches: [(name: String, hex: String)] {
        SkinAppearanceHelpers.buildSwatches(presets: Self.accentPresets, tintSample: effectiveTintSample)
    }

    public var body: some View {
        GeometryReader { geo in
            let isLandscape = geo.size.width >= 520 && geo.size.width > geo.size.height
            Group {
                if isLandscape {
                    HStack(spacing: 16) {
                        showcaseCard(landscape: true)
                            .frame(width: geo.size.width * 0.44)
                            .frame(maxHeight: .infinity)
                        ScrollView {
                            controlsColumn
                                .padding(.vertical, 12)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                } else {
                    let previewHeight = min(230.0, max(150.0, geo.size.height * 0.34))
                    VStack(spacing: 14) {
                        showcaseCard(landscape: false)
                            .frame(maxWidth: .infinity)
                            .frame(height: previewHeight)
                            .padding(.horizontal, 16)
                            .padding(.top, 12)
                        ScrollView {
                            controlsColumn
                                .padding(.horizontal, 16)
                                .padding(.bottom, 24)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
            .background(colors.background.ignoresSafeArea())
        }
        .navigationTitle(ReChordL10n.string("vinyl_appearance", fallback: "Vinyl appearance"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onAppear {
            primaryHexDraft = settings.vinylCustomColorHex ?? ""
            secondaryHexDraft = settings.vinylSecondaryColorHex ?? ""
        }
        .task(id: SkinAppearanceHelpers.artworkTaskKey(for: song)) {
            guard tintSample == .neutral, let song else {
                extractedTintSample = nil
                return
            }
            guard song.localURL != nil || song.effectiveThumbnailURL != nil else {
                extractedTintSample = nil
                return
            }
            if let img = await ArtworkCache.shared.thumbnail(
                forAudioURL: song.localURL,
                remoteURL: song.effectiveThumbnailURL,
                maxPixelSize: 256
            ) {
                extractedTintSample = ArtworkCache.extractTintSample(from: img)
            } else {
                extractedTintSample = nil
            }
        }
    }

    private func showcaseCard(landscape: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        let backdropBase = Color(red: 0x14 / 255.0, green: 0x14 / 255.0, blue: 0x17 / 255.0)
        return ZStack {
            LinearGradient(
                colors: [SkinAppearanceHelpers.backdropTopColor(for: effectiveTintSample), backdropBase],
                startPoint: .top,
                endPoint: .bottom
            )
            VinylSkinView(
                song: song,
                isPlaying: !settings.reduceAnimation,
                finish: settings.vinylFinish,
                colorMode: settings.vinylColorMode,
                reduceAnimation: settings.reduceAnimation,
                wholeDisc: landscape ? settings.vinylFullDisc : false,
                customColorHex: settings.vinylCustomColorHex,
                secondaryColorHex: settings.vinylSecondaryColorHex,
                landscape: landscape,
                tintSample: effectiveTintSample,
                previewOnly: true
            )
            .allowsHitTesting(false)
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
    }

    private var controlsColumn: some View {
        VStack(alignment: .leading, spacing: 18) {
            // 1. Record finish (16 procedural finishes with live swatch previews)
            VStack(alignment: .leading, spacing: 10) {
                Text(ReChordL10n.string("vinyl_finish", fallback: "Record finish"))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(colors.onBackground)

                let columns = [GridItem(.adaptive(minimum: 84, maximum: 112), spacing: 10)]
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(VinylFinish.allCases) { finish in
                        let selected = settings.vinylFinish == finish
                        Button {
                            ReChordHaptics.tick(enabled: settings.hapticFeedback)
                            settings.vinylFinish = finish
                        } label: {
                            VStack(spacing: 8) {
                                VinylFinishSwatch(
                                    finish: finish,
                                    colorMode: settings.vinylColorMode,
                                    customColorHex: settings.vinylCustomColorHex,
                                    secondaryColorHex: settings.vinylSecondaryColorHex,
                                    tintSample: effectiveTintSample,
                                    song: song,
                                    size: 56
                                )
                                Text(ReChordL10n.string(finish.l10nKey, fallback: finish.displayName))
                                    .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                                    .foregroundStyle(colors.onBackground)
                                    .multilineTextAlignment(.center)
                                    .lineLimit(2)
                                    .frame(minHeight: 28, alignment: .top)
                            }
                            .padding(.vertical, 10)
                            .padding(.horizontal, 6)
                            .frame(maxWidth: .infinity)
                            .background(
                                selected ? colors.surfaceContainerHigh : colors.surfaceVariant,
                                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(
                                        selected ? colors.primary : colors.outline.opacity(0.4),
                                        lineWidth: selected ? 1.8 : 0.75
                                    )
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // 2. Record color (Black / Match album art / Custom) — active for color-editable finishes
            if settings.vinylFinish.isColorEditable {
                VStack(alignment: .leading, spacing: 10) {
                    Text(ReChordL10n.string("vinyl_color", fallback: "Record color"))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(colors.onBackground)

                    Picker("", selection: Binding(
                        get: { settings.vinylColorMode },
                        set: {
                            ReChordHaptics.tick(enabled: settings.hapticFeedback)
                            settings.vinylColorMode = $0
                            if $0 == .custom, (settings.vinylCustomColorHex ?? "").isEmpty {
                                let initial = VinylFinishPalette.defaultCustomHex
                                settings.vinylCustomColorHex = initial
                                primaryHexDraft = initial
                            }
                        }
                    )) {
                        Text(ReChordL10n.string("vinyl_black", fallback: "Black"))
                            .tag(VinylColorMode.black)
                        Text(ReChordL10n.string("vinyl_album", fallback: "Match album art"))
                            .tag(VinylColorMode.album)
                        Text(ReChordL10n.string("vinyl_custom", fallback: "Custom"))
                            .tag(VinylColorMode.custom)
                    }
                    .pickerStyle(.segmented)

                    if settings.vinylColorMode == .custom {
                        SkinCustomColorPickerCard(
                            swatches: primarySwatches,
                            selectedHex: settings.vinylCustomColorHex ?? VinylFinishPalette.defaultCustomHex,
                            hexDraft: $primaryHexDraft,
                            hapticsEnabled: settings.hapticFeedback,
                            colors: colors
                        ) { hex in
                            settings.vinylCustomColorHex = hex
                        }

                        if settings.vinylFinish.usesAccentColor {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(ReChordL10n.string("vinyl_accent_color", fallback: "Accent color"))
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(colors.onSurfaceVariant)

                                SkinCustomColorPickerCard(
                                    swatches: accentSwatches,
                                    selectedHex: settings.vinylSecondaryColorHex,
                                    hexDraft: $secondaryHexDraft,
                                    hapticsEnabled: settings.hapticFeedback,
                                    colors: colors,
                                    allowAutoReset: true
                                ) { hex in
                                    settings.vinylSecondaryColorHex = hex
                                }
                            }
                        }
                    }
                }
            }

            // 3. Retained iOS toggle: Full disc in landscape
            Toggle(isOn: Binding(
                get: { settings.vinylFullDisc },
                set: { settings.vinylFullDisc = $0 }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(ReChordL10n.string("vinyl_landscape_full_disc", fallback: "Full disc in landscape"))
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(colors.onBackground)
                    Text(ReChordL10n.string("vinyl_landscape_full_disc_subtitle", fallback: "Show the whole record in landscape instead of the cropped portrait style"))
                        .font(.caption)
                        .foregroundStyle(colors.onSurfaceVariant)
                }
            }
            .tint(colors.isDark ? Color(white: 0.45) : .black)
            .padding(14)
            .background(colors.surfaceVariant, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }
}
