// ReChordPlayerUI — Visual Tape Deck Appearance Editor matching Android `TapeDeckAppearanceEditor.kt`
// with all 4 categories: Reel finish (5), Album cover (3), Reel color (3 + swatches/hex), Tape color (2).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordCore
import ReChordDesignSystem
import ReChordLibrary
import SwiftUI

public struct TapeDeckAppearanceEditorView: View {
    public let settings: AppSettings
    public let song: Song?
    public let tintSample: ArtworkTintSample?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @State private var customHexDraft: String = ""
    @State private var extractedTintSample: ArtworkTintSample? = nil

    /// Exact Android `TapeDeckAppearanceEditor.kt` custom reel color swatches.
    private static let reelCustomPresets: [(name: String, hex: String)] = [
        ("Crimson", "C53C54"),
        ("Amber", "D39433"),
        ("Emerald", "278170"),
        ("Cobalt", "33668D"),
        ("Violet", "704D99"),
        ("Cream", "E3D8BE"),
        ("Obsidian", "14161A"),
    ]

    public init(settings: AppSettings, song: Song? = nil, tintSample: ArtworkTintSample? = nil) {
        self.settings = settings
        self.song = song
        self.tintSample = tintSample
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private var effectiveTintSample: ArtworkTintSample? {
        if let tintSample, tintSample != .neutral { return tintSample }
        return extractedTintSample
    }

    private var customSwatches: [(name: String, hex: String)] {
        SkinAppearanceHelpers.buildSwatches(presets: Self.reelCustomPresets, tintSample: effectiveTintSample)
    }

    public var body: some View {
        GeometryReader { geo in
            let isLandscape = geo.size.width >= 520 && geo.size.width > geo.size.height
            Group {
                if isLandscape {
                    HStack(spacing: 16) {
                        showcaseCard(landscape: true)
                            .frame(width: geo.size.width * 0.46)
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
                        showcaseCard(landscape: true)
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
        .navigationTitle(ReChordL10n.string("tape_deck_appearance", fallback: "Tape deck appearance"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onAppear {
            customHexDraft = settings.tapeDeckCustomColorHex ?? ""
        }
        .task(id: SkinAppearanceHelpers.artworkTaskKey(for: song)) {
            guard (tintSample == nil || tintSample == .neutral), let song else {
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
            TapeDeckSkinView(
                song: song,
                isPlaying: false,
                finish: settings.tapeDeckFinish,
                cover: settings.tapeDeckCover,
                colorMode: settings.tapeDeckColorMode,
                customColorHex: settings.tapeDeckCustomColorHex,
                tapeColor: settings.tapeColor,
                reduceAnimation: settings.reduceAnimation,
                wholeReels: true,
                reelsLevel: true,
                landscape: landscape,
                tintSample: effectiveTintSample,
                previewOnly: true
            )
            .padding(6)
            .allowsHitTesting(false)
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
    }

    private var controlsColumn: some View {
        VStack(alignment: .leading, spacing: 18) {
            // 1. Reel finish (5 finishes with live 52pt TapeReelFinishSwatch tiles)
            VStack(alignment: .leading, spacing: 10) {
                Text(ReChordL10n.string("tape_deck_reel_finish", fallback: "Reel finish"))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(colors.onBackground)

                let columns = [GridItem(.adaptive(minimum: 94, maximum: 120), spacing: 10)]
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(TapeDeckFinish.allCases) { finish in
                        let selected = settings.tapeDeckFinish == finish
                        Button {
                            ReChordHaptics.tick(enabled: settings.hapticFeedback)
                            settings.tapeDeckFinish = finish
                        } label: {
                            VStack(spacing: 8) {
                                TapeReelFinishSwatch(
                                    finish: finish,
                                    colorMode: settings.tapeDeckColorMode,
                                    customColorHex: settings.tapeDeckCustomColorHex,
                                    tapeColor: settings.tapeColor,
                                    tintSample: effectiveTintSample,
                                    size: 52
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

            // 2. Album cover (Center / Whole reel / Full cover)
            VStack(alignment: .leading, spacing: 10) {
                Text(ReChordL10n.string("tape_deck_album_cover", fallback: "Album cover"))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(colors.onBackground)

                Picker("", selection: Binding(
                    get: { settings.tapeDeckCover },
                    set: {
                        ReChordHaptics.tick(enabled: settings.hapticFeedback)
                        settings.tapeDeckCover = $0
                    }
                )) {
                    ForEach(TapeReelCover.allCases) { mode in
                        Text(ReChordL10n.string(mode.l10nKey, fallback: mode.displayName))
                            .tag(mode)
                    }
                }
                .pickerStyle(.segmented)
            }

            // 3. Reel color (Natural / Match album art / Custom)
            VStack(alignment: .leading, spacing: 10) {
                Text(ReChordL10n.string("tape_deck_reel_color", fallback: "Reel color"))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(colors.onBackground)

                Picker("", selection: Binding(
                    get: { settings.tapeDeckColorMode },
                    set: {
                        ReChordHaptics.tick(enabled: settings.hapticFeedback)
                        settings.tapeDeckColorMode = $0
                        if $0 == .custom, (settings.tapeDeckCustomColorHex ?? "").isEmpty {
                            let initial = TapeDeckFinishPalette.defaultCustomHex
                            settings.tapeDeckCustomColorHex = initial
                            customHexDraft = initial
                        }
                    }
                )) {
                    Text(ReChordL10n.string("tape_deck_color_natural", fallback: "Natural"))
                        .tag(TapeReelColorMode.natural)
                    Text(ReChordL10n.string("vinyl_album", fallback: "Match album art"))
                        .tag(TapeReelColorMode.album)
                    Text(ReChordL10n.string("vinyl_custom", fallback: "Custom"))
                        .tag(TapeReelColorMode.custom)
                }
                .pickerStyle(.segmented)

                if settings.tapeDeckColorMode == .custom {
                    SkinCustomColorPickerCard(
                        swatches: customSwatches,
                        selectedHex: settings.tapeDeckCustomColorHex ?? TapeDeckFinishPalette.defaultCustomHex,
                        hexDraft: $customHexDraft,
                        hapticsEnabled: settings.hapticFeedback,
                        colors: colors
                    ) { hex in
                        settings.tapeDeckCustomColorHex = hex
                    }
                }
            }

            // 4. Tape color (Classic brown / Jet black)
            VStack(alignment: .leading, spacing: 10) {
                Text(ReChordL10n.string("tape_deck_tape_color", fallback: "Tape color"))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(colors.onBackground)

                Picker("", selection: Binding(
                    get: { settings.tapeColor },
                    set: {
                        ReChordHaptics.tick(enabled: settings.hapticFeedback)
                        settings.tapeColor = $0
                    }
                )) {
                    ForEach(TapeColor.allCases) { tone in
                        Text(ReChordL10n.string(tone.l10nKey, fallback: tone.displayName))
                            .tag(tone)
                    }
                }
                .pickerStyle(.segmented)
            }
        }
    }
}
