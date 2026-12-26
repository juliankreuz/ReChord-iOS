// ReChordPlayerUI — Visual Speaker Appearance Editor matching Android `SpeakerAppearanceEditor.kt` 1:1.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordCore
import ReChordDesignSystem
import ReChordLibrary
import SwiftUI

public struct SpeakerAppearanceEditorView: View {
    public let settings: AppSettings
    public let song: Song?
    public let tintSample: ArtworkTintSample

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @State private var customHexDraft: String = ""
    @State private var extractedTintSample: ArtworkTintSample? = nil

    /// Exact Android `SpeakerAppearanceEditor.kt` custom color preset swatches.
    private static let androidCustomPresets: [(name: String, hex: String)] = [
        ("Indigo Slate", "4B4E6D"),
        ("Deep Navy", "2E3A4F"),
        ("Plum", "5B3A4A"),
        ("Forest", "2F4A3E"),
        ("Bronze", "6B5B3A"),
        ("Silver Mist", "B9BBC6"),
        ("Obsidian", "14161A"),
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

    private var customSwatches: [(name: String, hex: String)] {
        SkinAppearanceHelpers.buildSwatches(presets: Self.androidCustomPresets, tintSample: effectiveTintSample)
    }

    public var body: some View {
        GeometryReader { geo in
            let isLandscape = geo.size.width >= 520 && geo.size.width > geo.size.height
            Group {
                if isLandscape {
                    HStack(spacing: 16) {
                        showcaseCard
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
                    let previewHeight = min(220.0, max(140.0, geo.size.height * 0.36))
                    VStack(spacing: 14) {
                        showcaseCard
                            .frame(maxWidth: .infinity)
                            .frame(height: previewHeight)
                            .padding(.horizontal, 16)
                            .padding(.top, 12)
                        ScrollView {
                            controlsColumn
                                .padding(.horizontal, 16)
                                .padding(.bottom, 20)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
            .background(colors.background.ignoresSafeArea())
        }
        .navigationTitle(ReChordL10n.string("speaker_appearance", fallback: "Speaker appearance"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onAppear {
            customHexDraft = settings.speakerCustomColorHex ?? ""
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

    private var showcaseCard: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        let backdropBase = Color(red: 0x14 / 255.0, green: 0x14 / 255.0, blue: 0x17 / 255.0)
        return ZStack {
            LinearGradient(
                colors: [SkinAppearanceHelpers.backdropTopColor(for: effectiveTintSample), backdropBase],
                startPoint: .top,
                endPoint: .bottom
            )
            SpeakerSkinView(
                song: song,
                isPlaying: !settings.reduceAnimation,
                progress: 0.38,
                finish: settings.speakerConeFinish,
                colorMode: settings.speakerColorMode,
                customColorHex: settings.speakerCustomColorHex,
                fullView: true,
                moveWithMusic: settings.speakerMoveWithMusic,
                reduceAnimation: settings.reduceAnimation,
                landscape: false,
                tintSample: effectiveTintSample,
                previewOnly: false,
                centeredPreview: true
            )
            .padding(10)
            .allowsHitTesting(false)
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
    }

    private var controlsColumn: some View {
        VStack(alignment: .leading, spacing: 16) {
            // 1. Cone finish: Paper / Woven / Brushed aluminum
            VStack(alignment: .leading, spacing: 10) {
                Text(ReChordL10n.string("speaker_cone_finish", fallback: "Cone finish"))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(colors.onBackground)
                HStack(spacing: 10) {
                    ForEach(SpeakerConeFinish.allCases) { finish in
                        let selected = settings.speakerConeFinish == finish
                        Button {
                            ReChordHaptics.tick(enabled: settings.hapticFeedback)
                            settings.speakerConeFinish = finish
                        } label: {
                            VStack(spacing: 8) {
                                SpeakerFinishSwatch(
                                    finish: finish,
                                    colorMode: settings.speakerColorMode,
                                    customColorHex: settings.speakerCustomColorHex,
                                    tintSample: effectiveTintSample,
                                    size: 52
                                )
                                Text(finishLabel(for: finish))
                                    .font(.system(size: 12, weight: selected ? .semibold : .medium))
                                    .multilineTextAlignment(.center)
                                    .lineLimit(2)
                                    .minimumScaleFactor(0.75)
                                    .foregroundStyle(colors.onBackground)
                                    .frame(minHeight: 28, alignment: .top)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 12)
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

            // 2. Cone color: Graphite / Match album art / Custom
            VStack(alignment: .leading, spacing: 10) {
                Text(ReChordL10n.string("speaker_color", fallback: "Cone color"))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(colors.onBackground)
                Picker("", selection: Binding(
                    get: { settings.speakerColorMode },
                    set: {
                        ReChordHaptics.tick(enabled: settings.hapticFeedback)
                        settings.speakerColorMode = $0
                    }
                )) {
                    Text(ReChordL10n.string("speaker_color_graphite", fallback: "Graphite"))
                        .tag(SpeakerColorMode.graphite)
                    Text(ReChordL10n.string("vinyl_album", fallback: "Match album art"))
                        .tag(SpeakerColorMode.album)
                    Text(ReChordL10n.string("vinyl_custom", fallback: "Custom"))
                        .tag(SpeakerColorMode.custom)
                }
                .pickerStyle(.segmented)

                if settings.speakerColorMode == .custom {
                    SkinCustomColorPickerCard(
                        swatches: customSwatches,
                        selectedHex: settings.speakerCustomColorHex,
                        hexDraft: $customHexDraft,
                        hapticsEnabled: settings.hapticFeedback,
                        colors: colors
                    ) { hex in
                        settings.speakerCustomColorHex = hex
                    }
                }
            }

            // 3. Show the whole speaker + Move with the music toggles
            VStack(spacing: 12) {
                Toggle(isOn: Binding(
                    get: { settings.speakerFullView },
                    set: { settings.speakerFullView = $0 }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(ReChordL10n.string("speaker_show_whole", fallback: "Show the whole speaker"))
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(colors.onBackground)
                        Text(ReChordL10n.string("speaker_show_whole_subtitle", fallback: "Fit all of it on screen instead of a close-up"))
                            .font(.caption)
                            .foregroundStyle(colors.onSurfaceVariant)
                    }
                }
                .tint(colors.isDark ? Color(white: 0.45) : .black)

                Divider()

                Toggle(isOn: Binding(
                    get: { settings.speakerMoveWithMusic },
                    set: { settings.speakerMoveWithMusic = $0 }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(ReChordL10n.string("speaker_move_with_music", fallback: "Move with the music"))
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(colors.onBackground)
                        Text(ReChordL10n.string("speaker_move_with_music_subtitle", fallback: "The cone pumps with the bass"))
                            .font(.caption)
                            .foregroundStyle(colors.onSurfaceVariant)
                    }
                }
                .tint(colors.isDark ? Color(white: 0.45) : .black)
            }
            .padding(14)
            .background(colors.surfaceVariant, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    private func finishLabel(for finish: SpeakerConeFinish) -> String {
        switch finish {
        case .paper: return ReChordL10n.string("speaker_finish_paper", fallback: "Paper")
        case .woven: return ReChordL10n.string("speaker_finish_woven", fallback: "Woven")
        case .aluminum: return ReChordL10n.string("tape_deck_finish_aluminum", fallback: "Brushed aluminum")
        }
    }
}
