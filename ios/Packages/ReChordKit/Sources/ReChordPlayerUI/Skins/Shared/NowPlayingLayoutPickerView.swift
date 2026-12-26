// ReChordUI — Visual Now Playing Layout Picker matching Android `NowPlayingLayoutPicker.kt`.
// Live scaled miniature previews (408×776 portrait / 776×408 landscape) inside a centered
// snapping horizontal pager with peeking neighbors, bidirectional 4-segment PillSegmentedControl,
// Settings hint caption, and monochrome Cancel / Apply footer.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordSkinMath
import ReChordLibrary
import ReChordDesignSystem
import SwiftUI

public struct NowPlayingLayoutPickerView: View {
    public let player: ReChordPlayerEngine
    public let tintSample: ArtworkTintSample
    public let openedFromSettings: Bool
    public let onApply: (NowPlayingSkin) -> Void

    @Environment(\.dismiss) var dismiss
    @Environment(\.colorScheme) var colorScheme
    @Environment(\.rechordThemePreference) var themePreference
    @Environment(\.rechordSystemColorScheme) var systemColorScheme

    @State var selectedSkin: NowPlayingSkin
    @State var scrolledSkinID: NowPlayingSkin?
    @State var showVinylEditor = false
    @State var showTapeEditor = false
    @State var showSpeakerEditor = false
    @State var extractedTintSample: ArtworkTintSample? = nil

    var effectiveTintSample: ArtworkTintSample {
        if tintSample != .neutral { return tintSample }
        return extractedTintSample ?? .neutral
    }

    /// Inherits artwork and metadata from the active track first, then the queue,
    /// then liked songs (covering Qobuz, YouTube Music, Add-ons, and Local tracks)
    /// before falling back to a studio sample track.
    var previewSong: Song {
        if let current = player.currentSong {
            return current
        }
        if let queued = player.queue.items.first(where: { $0.localURL != nil || $0.effectiveThumbnailURL != nil }) {
            return queued
        }
        if let liked = player.settings.likedSongs.first(where: { $0.localURL != nil || $0.effectiveThumbnailURL != nil }) {
            return liked
        }
        return Song(
            videoId: "preview",
            title: "Midnight Echoes",
            artist: "ReChord Studio",
            durationSeconds: 234,
            albumName: "Master Tape",
            codecName: "FLAC",
            sampleRateHz: 96_000,
            bitDepth: 24
        )
    }

    var previewArtworkTaskKey: String {
        let song = previewSong
        return "\(song.videoId)|\(song.localURL?.absoluteString ?? "")|\(song.effectiveThumbnailURL?.absoluteString ?? "")"
    }

    public init(
        player: ReChordPlayerEngine,
        tintSample: ArtworkTintSample = .neutral,
        openedFromSettings: Bool = false,
        onApply: @escaping (NowPlayingSkin) -> Void
    ) {
        self.player = player
        self.tintSample = tintSample
        self.openedFromSettings = openedFromSettings
        self.onApply = onApply
        let initial = player.settings.nowPlayingSkin
        self._selectedSkin = State(initialValue: initial)
        self._scrolledSkinID = State(initialValue: initial)
    }

    var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    var reduceMotion: Bool {
        player.settings.reduceAnimation || player.settings.highPerformanceMode
    }

    public var body: some View {
        GeometryReader { geo in
            let isLandscape = geo.size.width > geo.size.height * 1.15
            let stageWidth: CGFloat = isLandscape
                ? CGFloat(NowPlayingLayoutPreviewMetrics.landscapeWidth)
                : CGFloat(NowPlayingLayoutPreviewMetrics.portraitWidth)
            let stageHeight: CGFloat = isLandscape
                ? CGFloat(NowPlayingLayoutPreviewMetrics.landscapeHeight)
                : CGFloat(NowPlayingLayoutPreviewMetrics.portraitHeight)
            let cardAspect = stageWidth / stageHeight

            // Compute card dimensions so neighboring cards peek cleanly on both sides
            let maxCardH = isLandscape
                ? min(geo.size.height * 0.56, 230)
                : min(geo.size.height * 0.58, 430)
            let maxCardW = geo.size.width * (isLandscape ? 0.68 : 0.62)
            let cardH = min(maxCardH, maxCardW / cardAspect)
            let cardW = cardH * cardAspect
            let sideInset = max(24, (geo.size.width - cardW) * 0.5)

            VStack(spacing: 0) {
                // Header
                Text(ReChordL10n.string("now_playing_layout", fallback: "Now Playing layout"))
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(colors.onBackground)
                    .padding(.top, isLandscape ? 14 : 20)
                    .padding(.bottom, isLandscape ? 10 : 16)

                // Centered snapping HorizontalPager of live scaled previews
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 16) {
                            ForEach(NowPlayingSkin.allCases) { skin in
                                let isSelected = skin == selectedSkin
                                Button {
                                    selectSkin(skin)
                                } label: {
                                    livePreviewCard(
                                        for: skin,
                                        cardWidth: cardW,
                                        cardHeight: cardH,
                                        stageWidth: stageWidth,
                                        stageHeight: stageHeight,
                                        landscape: isLandscape,
                                        isSelected: isSelected
                                    )
                                    .scaleEffect(isSelected ? 1.0 : 0.94)
                                    .opacity(isSelected ? 1.0 : 0.72)
                                    .animation(reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.80), value: selectedSkin)
                                }
                                .buttonStyle(.plain)
                                .id(skin)
                            }
                        }
                        .scrollTargetLayout()
                        .padding(.vertical, 6)
                    }
                    .contentMargins(.horizontal, sideInset, for: .scrollContent)
                    .scrollTargetBehavior(.viewAligned)
                    .scrollPosition(id: $scrolledSkinID, anchor: .center)
                    .onAppear {
                        proxy.scrollTo(selectedSkin, anchor: .center)
                    }
                    .onChange(of: scrolledSkinID) { _, newValue in
                        if let newValue, newValue != selectedSkin {
                            ReChordHaptics.tick(enabled: player.settings.hapticFeedback)
                            selectedSkin = newValue
                        }
                    }
                }
                .frame(height: cardH + 16)

                // 4-segment PillSegmentedControl bidirectionally synced with pager
                pillSegmentedControl
                    .padding(.horizontal, 20)
                    .padding(.top, isLandscape ? 10 : 18)

                // Settings hint (from Now Playing) or quick customization trigger (from Settings)
                if openedFromSettings {
                    settingsInlineActions
                        .padding(.horizontal, 20)
                        .padding(.top, 12)
                } else {
                    Text(
                        ReChordL10n.string(
                            "now_playing_layout_settings_hint",
                            fallback: "Customize Vinyl, Tape deck, and Poster in Settings › Appearance."
                        )
                    )
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundStyle(colors.onSurfaceVariant)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
                    .padding(.top, 12)
                }

                Spacer(minLength: 10)

                // Footer: Cancel + Apply
                HStack(spacing: 12) {
                    Button {
                        dismiss()
                    } label: {
                        Text(ReChordL10n.string("cancel", fallback: "Cancel"))
                    }
                    .buttonStyle(ReChordActionButtonStyle(prominent: false))

                    Button {
                        ReChordHaptics.medium(enabled: player.settings.hapticFeedback)
                        onApply(selectedSkin)
                        dismiss()
                    } label: {
                        Text(ReChordL10n.string("artwork_apply", fallback: "Apply"))
                    }
                    .buttonStyle(ReChordActionButtonStyle(prominent: true))
                }
                .padding(.horizontal, 20)
                .padding(.bottom, max(16, geo.safeAreaInsets.bottom + 8))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(colors.background.ignoresSafeArea())
        }
        .presentationDragIndicator(.visible)
        .sheet(isPresented: $showVinylEditor) {
            NavigationStack {
                VinylAppearanceEditorView(
                    settings: player.settings,
                    song: previewSong,
                    tintSample: effectiveTintSample
                )
                .rechordInteractiveBackNavigation()
            }
            .environment(\.rechordThemePreference, player.settings.preferredTheme)
            .preferredColorScheme(player.settings.preferredTheme.resolvedColorScheme(systemFallback: systemColorScheme))
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showTapeEditor) {
            NavigationStack {
                TapeDeckAppearanceEditorView(
                    settings: player.settings,
                    song: previewSong,
                    tintSample: effectiveTintSample
                )
                .rechordInteractiveBackNavigation()
            }
            .environment(\.rechordThemePreference, player.settings.preferredTheme)
            .preferredColorScheme(player.settings.preferredTheme.resolvedColorScheme(systemFallback: systemColorScheme))
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showSpeakerEditor) {
            NavigationStack {
                SpeakerAppearanceEditorView(
                    settings: player.settings,
                    song: previewSong,
                    tintSample: effectiveTintSample
                )
                .rechordInteractiveBackNavigation()
            }
            .environment(\.rechordThemePreference, player.settings.preferredTheme)
            .preferredColorScheme(player.settings.preferredTheme.resolvedColorScheme(systemFallback: systemColorScheme))
            .presentationDragIndicator(.visible)
        }
        .task(id: previewArtworkTaskKey) {
            guard tintSample == .neutral else {
                extractedTintSample = nil
                return
            }
            let song = previewSong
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

    func selectSkin(_ skin: NowPlayingSkin) {
        ReChordHaptics.tick(enabled: player.settings.hapticFeedback)
        if reduceMotion {
            selectedSkin = skin
            scrolledSkinID = skin
        } else {
            withAnimation(.spring(response: 0.30, dampingFraction: 0.82)) {
                selectedSkin = skin
                scrolledSkinID = skin
            }
        }
    }

    // MARK: - 4-Segment PillSegmentedControl

    var pillSegmentedControl: some View {
        HStack(spacing: 4) {
            ForEach(NowPlayingSkin.allCases) { skin in
                let active = skin == selectedSkin
                Button {
                    selectSkin(skin)
                } label: {
                    Text(shortLabel(for: skin))
                        .font(.system(size: 13, weight: active ? .semibold : .medium))
                        .foregroundStyle(active ? colors.onPrimary : colors.onSurfaceVariant)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(
                            active ? colors.primary : Color.clear,
                            in: Capsule(style: .continuous)
                        )
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(colors.surfaceVariant, in: Capsule(style: .continuous))
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(colors.outline.opacity(0.65), lineWidth: 0.75)
        )
    }

    func shortLabel(for skin: NowPlayingSkin) -> String {
        switch skin {
        case .default: return ReChordL10n.string("player_theme_default", fallback: "Default")
        case .vinyl: return ReChordL10n.string("layout_vinyl", fallback: "Vinyl")
        case .poster: return ReChordL10n.string("layout_poster", fallback: "Poster")
        case .tapeDeck: return ReChordL10n.string("layout_tape_deck", fallback: "Tape deck")
        case .speaker: return ReChordL10n.string("layout_speaker", fallback: "Speaker")
        }
    }

    @ViewBuilder
    var settingsInlineActions: some View {
        switch selectedSkin {
        case .vinyl:
            Button {
                showVinylEditor = true
            } label: {
                Label(
                    ReChordL10n.string("vinyl_appearance", fallback: "Vinyl appearance"),
                    systemImage: "opticaldisc"
                )
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(colors.onBackground)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(colors.surfaceVariant, in: Capsule())
            }
            .buttonStyle(.plain)
        case .tapeDeck:
            Button {
                showTapeEditor = true
            } label: {
                Label(
                    ReChordL10n.string("tape_deck_appearance", fallback: "Tape deck appearance"),
                    systemImage: "recordingtape"
                )
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(colors.onBackground)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(colors.surfaceVariant, in: Capsule())
            }
            .buttonStyle(.plain)
        case .speaker:
            let appearancePill = Button {
                showSpeakerEditor = true
            } label: {
                Label(
                    ReChordL10n.string("speaker_appearance", fallback: "Speaker appearance"),
                    systemImage: "hifispeaker"
                )
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .foregroundStyle(colors.onBackground)
                .padding(.horizontal, 12)
                .frame(height: 44)
                .background(colors.surfaceVariant, in: Capsule())
            }
            .buttonStyle(.plain)

            let hideVolumePill = Toggle(isOn: Binding(
                get: { player.settings.hideVolumeBar(for: .speaker) },
                set: { player.settings.setHideVolumeBar($0, for: .speaker) }
            )) {
                Text(ReChordL10n.string("hide_volume_bar", fallback: "Hide volume bar"))
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .tint(colors.isDark ? Color(white: 0.45) : .black)
            .padding(.horizontal, 12)
            .frame(height: 44)
            .background(colors.surfaceVariant, in: Capsule())

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    appearancePill
                        .fixedSize(horizontal: true, vertical: false)
                    hideVolumePill
                        .fixedSize(horizontal: true, vertical: false)
                }
                VStack(spacing: 8) {
                    appearancePill
                    hideVolumePill
                }
            }
        case .poster:
            HStack(spacing: 10) {
                Toggle(isOn: Binding(
                    get: { player.settings.posterVisualizer },
                    set: { player.settings.posterVisualizer = $0 }
                )) {
                    Text(ReChordL10n.string("poster_visualizer", fallback: "Curved rim visualizer"))
                        .font(.system(size: 13, weight: .medium))
                }
                .tint(colors.isDark ? Color(white: 0.45) : .black)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(colors.surfaceVariant, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        case .default:
            VStack(spacing: 6) {
                HStack(spacing: 10) {
                    Toggle(isOn: Binding(
                        get: { player.settings.fullBleedArtwork },
                        set: { player.settings.fullBleedArtwork = $0 }
                    )) {
                        Text(ReChordL10n.string("full_screen_cover_art", fallback: "Full-screen cover art"))
                            .font(.system(size: 13, weight: .medium))
                    }
                    .tint(colors.isDark ? Color(white: 0.45) : .black)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(colors.surfaceVariant, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                if !player.settings.fullBleedArtwork {
                    HStack(spacing: 10) {
                        Toggle(isOn: Binding(
                            get: { player.settings.nativeAspectArtwork },
                            set: { player.settings.nativeAspectArtwork = $0 }
                        )) {
                            Text(ReChordL10n.string("native_aspect_cover_art", fallback: "Original cover aspect ratio"))
                                .font(.system(size: 13, weight: .medium))
                        }
                        .tint(colors.isDark ? Color(white: 0.45) : .black)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(colors.surfaceVariant, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
        }
    }

}
