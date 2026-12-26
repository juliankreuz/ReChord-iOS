// ReChordUI — Visual Vinyl & Tape Deck Appearance Editors matching Android
// `VinylAppearanceEditor.kt` and `TapeDeckAppearanceEditor.kt`.
// Features live portrait/landscape showcase preview cards, 56pt VinylFinishSwatch / 52pt
// TapeReelFinishSwatch visual grids, custom color presets + hex input, and landscape layout toggles.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordCore
import ReChordLibrary
import ReChordDesignSystem
import SwiftUI

// MARK: - Vinyl Appearance Editor (Android VinylAppearanceEditor.kt Parity)

public struct VinylAppearanceEditorView: View {
    public let settings: AppSettings
    public let song: Song?
    public let tintSample: ArtworkTintSample

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @State private var selectedTab: Int = 0 // 0 = Finishes, 1 = Custom color
    @State private var customHexDraft: String = ""
    @State private var extractedTintSample: ArtworkTintSample? = nil

    private var effectiveTintSample: ArtworkTintSample {
        if tintSample != .neutral { return tintSample }
        return extractedTintSample ?? .neutral
    }

    private var artworkTaskKey: String {
        "\(song?.videoId ?? "")|\(song?.localURL?.absoluteString ?? "")|\(song?.effectiveThumbnailURL?.absoluteString ?? "")"
    }

    private let customPresets: [(name: String, hex: String)] = [
        ("Charcoal", "1A1A1E"),
        ("Ivory", "ECEAE4"),
        ("Burgundy", "6D1426"),
        ("Forest", "104632"),
        ("Navy", "122A5C"),
        ("Ochre", "9A5E14"),
        ("Rose", "AE6478"),
        ("Steel", "5B6B7C"),
    ]

    public init(settings: AppSettings, song: Song? = nil, tintSample: ArtworkTintSample = .neutral) {
        self.settings = settings
        self.song = song
        self.tintSample = tintSample
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    public var body: some View {
        GeometryReader { geo in
            let isLandscape = geo.size.width > geo.size.height * 1.15
            Group {
                if isLandscape {
                    HStack(spacing: 18) {
                        showcaseCard(landscape: true)
                            .frame(width: geo.size.width * 0.44)
                        ScrollView {
                            controlsColumn
                                .padding(.vertical, 12)
                        }
                    }
                    .padding(.horizontal, 16)
                } else {
                    ScrollView {
                        VStack(spacing: 18) {
                            showcaseCard(landscape: false)
                                .frame(height: 240)
                            controlsColumn
                        }
                        .padding(16)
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
            if let hex = settings.vinylCustomColorHex, !hex.isEmpty {
                selectedTab = 1
                customHexDraft = hex
            }
        }
        .task(id: artworkTaskKey) {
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
        return ZStack {
            LinearGradient(
                colors: [effectiveTintSample.primary.opacity(0.75), Color(white: 0.06)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            VinylSkinView(
                song: song,
                isPlaying: true,
                finish: settings.vinylFinish,
                reduceAnimation: settings.reduceAnimation,
                wholeDisc: landscape ? settings.vinylFullDisc : false,
                customColorHex: settings.vinylCustomColorHex,
                landscape: landscape,
                tintSample: effectiveTintSample,
                previewOnly: true
            )
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(colors.outline.opacity(0.6), lineWidth: 0.75))
    }

    private var controlsColumn: some View {
        VStack(alignment: .leading, spacing: 18) {
            // Segmented mode bar (Finishes · Custom color)
            Picker("", selection: $selectedTab) {
                Text("Finishes").tag(0)
                Text("Custom color").tag(1)
            }
            .pickerStyle(.segmented)

            if selectedTab == 0 {
                // 16 visual 56pt vinyl finish swatch tiles
                let columns = [GridItem(.adaptive(minimum: 84, maximum: 112), spacing: 10)]
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(VinylFinish.allCases) { finish in
                        let selected = settings.vinylCustomColorHex == nil && settings.vinylFinish == finish
                        Button {
                            ReChordHaptics.tick(enabled: settings.hapticFeedback)
                            settings.vinylCustomColorHex = nil
                            settings.vinylFinish = finish
                        } label: {
                            VStack(spacing: 8) {
                                VinylFinishSwatch(finish: finish, tintSample: effectiveTintSample, size: 56)
                                Text(finish.displayName)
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
                                    .strokeBorder(selected ? colors.primary : colors.outline.opacity(0.4), lineWidth: selected ? 1.8 : 0.75)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else {
                // Custom color dots + hex code field
                VStack(alignment: .leading, spacing: 14) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 12)], spacing: 12) {
                        ForEach(customPresets, id: \.hex) { preset in
                            let selected = settings.vinylCustomColorHex?.uppercased() == preset.hex
                            Button {
                                ReChordHaptics.tick(enabled: settings.hapticFeedback)
                                customHexDraft = preset.hex
                                settings.vinylCustomColorHex = preset.hex
                            } label: {
                                Circle()
                                    .fill(Color(hexString: preset.hex) ?? .gray)
                                    .frame(width: 40, height: 40)
                                    .overlay(
                                        Circle()
                                            .strokeBorder(selected ? colors.primary : .white.opacity(0.25), lineWidth: selected ? 2.5 : 1.0)
                                    )
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(preset.name)
                        }
                    }

                    HStack(spacing: 10) {
                        Text("#")
                            .font(.system(size: 16, weight: .semibold).monospaced())
                            .foregroundStyle(colors.onSurfaceVariant)
                        TextField("RRGGBB", text: $customHexDraft)
                            .font(.system(size: 15, weight: .medium).monospaced())
                            .autocorrectionDisabled()
                            #if os(iOS)
                            .textInputAutocapitalization(.characters)
                            #endif
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(colors.surfaceVariant, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        Button("Apply") {
                            let cleaned = customHexDraft.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "#", with: "").uppercased()
                            if Color(hexString: cleaned) != nil {
                                settings.vinylCustomColorHex = cleaned
                            }
                        }
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(colors.onPrimary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(colors.primary, in: Capsule())
                    }

                    if settings.vinylCustomColorHex != nil {
                        Button("Reset to Finish Preset") {
                            settings.vinylCustomColorHex = nil
                            customHexDraft = ""
                        }
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(colors.onSurfaceVariant)
                    }
                }
                .padding(14)
                .background(colors.surfaceVariant.opacity(0.6), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }

            // Full disc in landscape toggle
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

// MARK: - Speaker Appearance Editor (Upstream v1.31.0 SpeakerAppearanceEditor.kt Parity)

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

    private var activePaletteHex: String? {
        guard effectiveTintSample != .neutral else { return nil }
        let r = ReChordSafeMath.safeRoundedInt(effectiveTintSample.primaryRed * 255.0, min: 0, max: 255)
        let g = ReChordSafeMath.safeRoundedInt(effectiveTintSample.primaryGreen * 255.0, min: 0, max: 255)
        let b = ReChordSafeMath.safeRoundedInt(effectiveTintSample.primaryBlue * 255.0, min: 0, max: 255)
        return String(format: "%02X%02X%02X", r, g, b)
    }

    private var customSwatches: [(name: String, hex: String)] {
        var list: [(name: String, hex: String)] = []
        var seen: Set<String> = []
        if let albumHex = activePaletteHex {
            list.append(("Album", albumHex))
            seen.insert(albumHex)
        }
        for preset in Self.androidCustomPresets where !seen.contains(preset.hex) {
            list.append(preset)
            seen.insert(preset.hex)
        }
        return list
    }

    private var backdropTopColor: Color {
        let baseR = 0x14 / 255.0
        let baseG = 0x14 / 255.0
        let baseB = 0x17 / 255.0
        let accentR: Double
        let accentG: Double
        let accentB: Double
        if effectiveTintSample != .neutral {
            accentR = effectiveTintSample.primaryRed
            accentG = effectiveTintSample.primaryGreen
            accentB = effectiveTintSample.primaryBlue
        } else {
            accentR = 0x5E / 255.0
            accentG = 0x5F / 255.0
            accentB = 0x70 / 255.0
        }
        return Color(
            red: baseR + (accentR - baseR) * 0.30,
            green: baseG + (accentG - baseG) * 0.30,
            blue: baseB + (accentB - baseB) * 0.30
        )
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
        .task(id: "\(song?.videoId ?? "")|\(song?.localURL?.absoluteString ?? "")|\(song?.effectiveThumbnailURL?.absoluteString ?? "")") {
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
                colors: [backdropTopColor, backdropBase],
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
            // Cone texture selector: Paper / Woven / Aluminum with real 52pt SpeakerFinishSwatch previews
            VStack(alignment: .leading, spacing: 10) {
                Text(ReChordL10n.string("speaker_cone_finish", fallback: "Cone material"))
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
                                    .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.75)
                                    .foregroundStyle(colors.onBackground)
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

            // Color mode selector: Graphite / Album / Custom
            VStack(alignment: .leading, spacing: 10) {
                Text(ReChordL10n.string("speaker_color", fallback: "Speaker color"))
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
                    Text(ReChordL10n.string("vinyl_album", fallback: "Album"))
                        .tag(SpeakerColorMode.album)
                    Text(ReChordL10n.string("vinyl_custom", fallback: "Custom"))
                        .tag(SpeakerColorMode.custom)
                }
                .pickerStyle(.segmented)

                if settings.speakerColorMode == .custom {
                    VStack(alignment: .leading, spacing: 12) {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 42), spacing: 8)], spacing: 8) {
                            ForEach(customSwatches, id: \.hex) { preset in
                                let selected = settings.speakerCustomColorHex?.uppercased() == preset.hex
                                Button {
                                    ReChordHaptics.tick(enabled: settings.hapticFeedback)
                                    customHexDraft = preset.hex
                                    settings.speakerCustomColorHex = preset.hex
                                } label: {
                                    Circle()
                                        .fill(Color(hexString: preset.hex) ?? .gray)
                                        .frame(width: 38, height: 38)
                                        .overlay(
                                            Circle()
                                                .strokeBorder(selected ? colors.primary : .white.opacity(0.25), lineWidth: selected ? 2.5 : 1.0)
                                        )
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("\(preset.name) #\(preset.hex)")
                            }
                        }

                        HStack(spacing: 10) {
                            Text("#")
                                .font(.system(size: 15, weight: .semibold).monospaced())
                                .foregroundStyle(colors.onSurfaceVariant)
                            TextField("RRGGBB", text: $customHexDraft)
                                .font(.system(size: 14.5, weight: .medium).monospaced())
                                .autocorrectionDisabled()
                                #if os(iOS)
                                .textInputAutocapitalization(.characters)
                                #endif
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .background(colors.surfaceVariant, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            Button(ReChordL10n.string("artwork_apply", fallback: "Apply")) {
                                let cleaned = customHexDraft
                                    .trimmingCharacters(in: .whitespacesAndNewlines)
                                    .replacingOccurrences(of: "#", with: "")
                                    .uppercased()
                                if Color(hexString: cleaned) != nil {
                                    settings.speakerCustomColorHex = cleaned
                                }
                            }
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(colors.onPrimary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .background(colors.primary, in: Capsule())
                        }
                    }
                    .padding(12)
                    .background(colors.surfaceVariant.opacity(0.65), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }

            // Full speaker view + Move with music toggles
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
                        Text(ReChordL10n.string("speaker_move_with_music", fallback: "Move with music"))
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(colors.onBackground)
                        Text(ReChordL10n.string("speaker_move_with_music_subtitle", fallback: "Pulse the speaker cone in time with the bass"))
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
        case .aluminum: return ReChordL10n.string("tape_deck_finish_aluminum", fallback: "Aluminum")
        }
    }
}

// MARK: - Tape Deck Appearance Editor (Android TapeDeckAppearanceEditor.kt Parity)

public struct TapeDeckAppearanceEditorView: View {
    public let settings: AppSettings
    public let song: Song?
    public let tintSample: ArtworkTintSample?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @State private var customHexDraft: String = ""
    @State private var extractedTintSample: ArtworkTintSample? = nil

    private var effectiveTintSample: ArtworkTintSample? {
        if let tintSample, tintSample != .neutral { return tintSample }
        return extractedTintSample
    }

    private var artworkTaskKey: String {
        "\(song?.videoId ?? "")|\(song?.localURL?.absoluteString ?? "")|\(song?.effectiveThumbnailURL?.absoluteString ?? "")"
    }

    private let customPresets: [(name: String, hex: String)] = [
        ("Silver", "C2C2C2"),
        ("Graphite", "3C3C40"),
        ("Gold", "CCB070"),
        ("Midnight", "263554"),
        ("Copper", "9E5A38"),
        ("Sage", "5E7262"),
    ]

    public init(settings: AppSettings, song: Song? = nil, tintSample: ArtworkTintSample? = nil) {
        self.settings = settings
        self.song = song
        self.tintSample = tintSample
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    public var body: some View {
        GeometryReader { geo in
            let isLandscape = geo.size.width > geo.size.height * 1.15
            Group {
                if isLandscape {
                    HStack(spacing: 18) {
                        showcaseCard(landscape: true)
                            .frame(width: geo.size.width * 0.46)
                        ScrollView {
                            controlsColumn
                                .padding(.vertical, 12)
                        }
                    }
                    .padding(.horizontal, 16)
                } else {
                    ScrollView {
                        VStack(spacing: 18) {
                            showcaseCard(landscape: true)
                                .frame(height: 230)
                            controlsColumn
                        }
                        .padding(16)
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
        .task(id: artworkTaskKey) {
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
        return ZStack {
            LinearGradient(
                colors: [
                    effectiveTintSample?.primary.opacity(0.60) ?? Color(white: 0.14),
                    Color(white: 0.05)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            TapeDeckSkinView(
                song: song,
                isPlaying: false,
                finish: settings.tapeDeckFinish,
                customColorHex: settings.tapeDeckCustomColorHex,
                reduceAnimation: settings.reduceAnimation,
                wholeReels: settings.tapeDeckWholeReels,
                reelsLevel: settings.tapeDeckReelsLevel,
                landscape: landscape,
                tintSample: effectiveTintSample,
                previewOnly: true
            )
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(colors.outline.opacity(0.6), lineWidth: 0.75))
    }

    private var controlsColumn: some View {
        VStack(alignment: .leading, spacing: 16) {
            // 5 visual 52pt TapeReelFinishSwatch tiles
            let columns = [GridItem(.adaptive(minimum: 94, maximum: 120), spacing: 10)]
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(TapeDeckFinish.allCases) { finish in
                    let selected = settings.tapeDeckCustomColorHex == nil && settings.tapeDeckFinish == finish
                    Button {
                        ReChordHaptics.tick(enabled: settings.hapticFeedback)
                        settings.tapeDeckCustomColorHex = nil
                        settings.tapeDeckFinish = finish
                    } label: {
                        VStack(spacing: 8) {
                            TapeReelFinishSwatch(finish: finish, size: 52)
                            Text(finish.displayName)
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
                                .strokeBorder(selected ? colors.primary : colors.outline.opacity(0.4), lineWidth: selected ? 1.8 : 0.75)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            // Custom anodized color dots
            VStack(alignment: .leading, spacing: 10) {
                Text("Custom anodized tint")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(colors.onSurfaceVariant)
                HStack(spacing: 12) {
                    ForEach(customPresets, id: \.hex) { preset in
                        let selected = settings.tapeDeckCustomColorHex?.uppercased() == preset.hex
                        Button {
                            ReChordHaptics.tick(enabled: settings.hapticFeedback)
                            customHexDraft = preset.hex
                            settings.tapeDeckCustomColorHex = preset.hex
                        } label: {
                            Circle()
                                .fill(Color(hexString: preset.hex) ?? .gray)
                                .frame(width: 34, height: 34)
                                .overlay(
                                    Circle()
                                        .strokeBorder(selected ? colors.primary : .white.opacity(0.25), lineWidth: selected ? 2.5 : 1.0)
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(preset.name)
                    }
                    Spacer()
                    if settings.tapeDeckCustomColorHex != nil {
                        Button("Clear") {
                            settings.tapeDeckCustomColorHex = nil
                            customHexDraft = ""
                        }
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(colors.onSurfaceVariant)
                    }
                }
            }
            .padding(14)
            .background(colors.surfaceVariant, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            // Whole reels in landscape + Line up reels side by side (exact Android TapeDeckAppearanceEditor.kt)
            VStack(spacing: 12) {
                Toggle(isOn: Binding(
                    get: { settings.tapeDeckWholeReels },
                    set: { settings.tapeDeckWholeReels = $0 }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(ReChordL10n.string("tape_deck_whole_reels", fallback: "Whole reels in landscape"))
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(colors.onBackground)
                        Text(ReChordL10n.string("tape_deck_whole_reels_subtitle", fallback: "In landscape, show both reels whole instead of cropped by the screen edges"))
                            .font(.caption)
                            .foregroundStyle(colors.onSurfaceVariant)
                    }
                }
                .tint(colors.isDark ? Color(white: 0.45) : .black)

                Divider()

                Toggle(isOn: Binding(
                    get: { settings.tapeDeckReelsLevel },
                    set: { settings.tapeDeckReelsLevel = $0 }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(ReChordL10n.string("tape_deck_reels_level", fallback: "Line up reels side by side"))
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(settings.tapeDeckWholeReels ? colors.onBackground : colors.onSurfaceVariant)
                        Text(ReChordL10n.string("tape_deck_reels_level_subtitle", fallback: "Place the whole reels level with each other instead of staggered"))
                            .font(.caption)
                            .foregroundStyle(colors.onSurfaceVariant)
                    }
                }
                .tint(colors.isDark ? Color(white: 0.45) : .black)
                .disabled(!settings.tapeDeckWholeReels)
                .opacity(settings.tapeDeckWholeReels ? 1.0 : 0.55)
            }
            .padding(14)
            .background(colors.surfaceVariant, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }
}
