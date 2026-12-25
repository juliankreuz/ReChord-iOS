// ReChordUI — Visual Now Playing Layout Picker matching Android `NowPlayingLayoutPicker.kt`.
// Live scaled miniature previews (408×776 portrait / 776×408 landscape) inside a centered
// snapping horizontal pager with peeking neighbors, bidirectional 4-segment PillSegmentedControl,
// Settings hint caption, and monochrome Cancel / Apply footer.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordLibrary
import SwiftUI

public struct NowPlayingLayoutPickerView: View {
    public let player: ReChordPlayerEngine
    public let tintSample: ArtworkTintSample
    public let openedFromSettings: Bool
    public let onApply: (NowPlayingSkin) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @Environment(\.rechordSystemColorScheme) private var systemColorScheme

    @State private var selectedSkin: NowPlayingSkin
    @State private var scrolledSkinID: NowPlayingSkin?
    @State private var showVinylEditor = false
    @State private var showTapeEditor = false
    @State private var showSpeakerEditor = false
    @State private var extractedTintSample: ArtworkTintSample? = nil

    private var effectiveTintSample: ArtworkTintSample {
        if tintSample != .neutral { return tintSample }
        return extractedTintSample ?? .neutral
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

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    private var reduceMotion: Bool {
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
                    song: player.currentSong,
                    tintSample: tintSample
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
                    song: player.currentSong,
                    tintSample: tintSample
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
                    song: player.currentSong,
                    tintSample: effectiveTintSample
                )
                .rechordInteractiveBackNavigation()
            }
            .environment(\.rechordThemePreference, player.settings.preferredTheme)
            .preferredColorScheme(player.settings.preferredTheme.resolvedColorScheme(systemFallback: systemColorScheme))
            .presentationDragIndicator(.visible)
        }
        .task(id: player.currentSong?.id) {
            guard tintSample == .neutral, let song = player.currentSong else {
                extractedTintSample = nil
                return
            }
            if let img = await ArtworkCache.shared.thumbnail(
                forAudioURL: song.localURL,
                remoteURL: song.thumbnailURL,
                maxPixelSize: 256
            ) {
                extractedTintSample = ArtworkCache.extractTintSample(from: img)
            } else {
                extractedTintSample = nil
            }
        }
    }

    private func selectSkin(_ skin: NowPlayingSkin) {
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

    private var pillSegmentedControl: some View {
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

    private func shortLabel(for skin: NowPlayingSkin) -> String {
        switch skin {
        case .default: return ReChordL10n.string("player_theme_default", fallback: "Default")
        case .vinyl: return ReChordL10n.string("layout_vinyl", fallback: "Vinyl")
        case .poster: return ReChordL10n.string("layout_poster", fallback: "Poster")
        case .tapeDeck: return ReChordL10n.string("layout_tape_deck", fallback: "Tape deck")
        case .speaker: return ReChordL10n.string("layout_speaker", fallback: "Speaker")
        }
    }

    @ViewBuilder
    private var settingsInlineActions: some View {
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
                get: { player.settings.hideVolumeBar },
                set: { player.settings.hideVolumeBar = $0 }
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

    // MARK: - Live Scaled Miniature Preview Card (408×776 Portrait / 776×408 Landscape)

    private func livePreviewCard(
        for skin: NowPlayingSkin,
        cardWidth: CGFloat,
        cardHeight: CGFloat,
        stageWidth: CGFloat,
        stageHeight: CGFloat,
        landscape: Bool,
        isSelected: Bool
    ) -> some View {
        let scale = cardWidth / stageWidth
        let cardShape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        let sampleSong = player.currentSong ?? Song(
            videoId: "preview",
            title: "Midnight Echoes",
            artist: "ReChord Studio",
            durationSeconds: 234,
            albumName: "Master Tape",
            codecName: "FLAC",
            sampleRateHz: 96_000,
            bitDepth: 24
        )

        return ZStack {
            miniatureStage(for: skin, song: sampleSong, landscape: landscape)
                .frame(width: stageWidth, height: stageHeight)
                .scaleEffect(scale)
                .frame(width: cardWidth, height: cardHeight)
                .allowsHitTesting(false)
        }
        .clipShape(cardShape)
        .overlay(
            cardShape.strokeBorder(
                isSelected ? colors.primary : colors.outline.opacity(0.65),
                lineWidth: isSelected ? 2.0 : 1.0
            )
        )
        .shadow(color: .black.opacity(isSelected ? 0.34 : 0.16), radius: isSelected ? 16 : 6, y: isSelected ? 8 : 3)
    }

    @ViewBuilder
    private func miniatureStage(for skin: NowPlayingSkin, song: Song, landscape: Bool) -> some View {
        let activeTint = player.settings.dynamicArtworkTint ? tintSample : ArtworkTintSample.neutral
        ZStack(alignment: .top) {
            LinearGradient(
                colors: [
                    activeTint.primary.opacity(0.75),
                    activeTint.secondary.opacity(0.45),
                    Color(white: 0.05),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            switch skin {
            case .default:
                miniDefaultPreview(song: song, landscape: landscape)
            case .vinyl:
                miniVinylPreview(song: song, landscape: landscape)
            case .poster:
                miniPosterPreview(song: song, landscape: landscape)
            case .tapeDeck:
                miniTapePreview(song: song, landscape: landscape)
            case .speaker:
                miniSpeakerPreview(song: song, landscape: landscape)
            }

            if !landscape && skin != .default {
                Capsule()
                    .fill(.white.opacity(0.28))
                    .frame(width: 36, height: 4.5)
                    .padding(.top, 10)
            }
        }
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private func miniDefaultPreview(song: Song, landscape: Bool) -> some View {
        let fullBleed = player.settings.fullBleedArtwork
        if landscape {
            if fullBleed {
                ZStack(alignment: .trailing) {
                    GeometryReader { geo in
                        SongArtworkView(
                            song: song,
                            size: max(geo.size.width * 0.56, geo.size.height),
                            cornerRadius: 0
                        )
                        .frame(width: geo.size.width * 0.56, height: geo.size.height)
                        .clipped()
                        .mask(
                            LinearGradient(
                                stops: PosterExpressiveMath.smootherStepFeatherStops(fadeStart: 0.72, steps: 10).map {
                                    Gradient.Stop(color: .white.opacity($0.opacity), location: $0.location)
                                },
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                    }
                    miniDefaultControls(song: song)
                        .frame(width: 380)
                        .padding(.trailing, 30)
                }
            } else {
                HStack(spacing: 28) {
                    SongArtworkView(song: song, size: 280, cornerRadius: 8)
                        .shadow(color: .black.opacity(0.45), radius: 18, y: 10)
                    miniDefaultControls(song: song)
                }
                .padding(32)
            }
        } else {
            if fullBleed {
                ZStack(alignment: .bottom) {
                    VStack(spacing: 0) {
                        ZStack(alignment: .top) {
                            SongArtworkView(song: song, size: 408, cornerRadius: 0)
                                .frame(width: 408, height: 408)
                                .clipped()
                                .mask(
                                    LinearGradient(
                                        stops: PosterExpressiveMath.smootherStepFeatherStops(fadeStart: 0.64, steps: 10).map {
                                            Gradient.Stop(color: .white.opacity($0.opacity), location: $0.location)
                                        },
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                            LinearGradient(
                                colors: [.black.opacity(0.42), .clear],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                            .frame(height: 64)
                            Capsule().fill(.white.opacity(0.30)).frame(width: 36, height: 4.5).padding(.top, 18)
                        }
                        Spacer(minLength: 0)
                    }
                    miniDefaultControls(song: song)
                        .padding(.horizontal, 28)
                        .padding(.bottom, 28)
                }
            } else {
                VStack(spacing: 0) {
                    Capsule().fill(.white.opacity(0.30)).frame(width: 36, height: 4.5).padding(.top, 18)
                    Spacer(minLength: 26)
                    SongArtworkView(song: song, size: 320, cornerRadius: 8)
                        .shadow(color: .black.opacity(0.45), radius: 22, y: 12)
                    Spacer(minLength: 28)
                    miniDefaultControls(song: song)
                }
                .padding(.horizontal, 28)
                .padding(.bottom, 28)
            }
        }
    }

    private func miniDefaultControls(song: Song) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text(song.title).font(.system(size: 22, weight: .bold)).foregroundStyle(.white).lineLimit(1)
                Text(song.artist).font(.system(size: 16)).foregroundStyle(.white.opacity(0.68)).lineLimit(1)
            }
            VStack(spacing: 6) {
                Capsule().fill(.white.opacity(0.24)).frame(height: 4)
                    .overlay(alignment: .leading) {
                        Capsule().fill(.white).frame(width: 120, height: 4)
                    }
                HStack {
                    Text("1:12").font(.caption2.monospacedDigit()).foregroundStyle(.white.opacity(0.55))
                    Spacer()
                    Text("FLAC · 24-bit / 96 kHz").font(.caption2.weight(.medium)).foregroundStyle(.white.opacity(0.72))
                    Spacer()
                    Text("-2:42").font(.caption2.monospacedDigit()).foregroundStyle(.white.opacity(0.55))
                }
            }
            HStack {
                Spacer()
                Image(systemName: "backward.fill").font(.system(size: 30)).foregroundStyle(.white)
                Spacer()
                Image(systemName: "pause.fill").font(.system(size: 46)).foregroundStyle(.white)
                Spacer()
                Image(systemName: "forward.fill").font(.system(size: 30)).foregroundStyle(.white)
                Spacer()
            }
            .padding(.vertical, 8)
            HStack {
                Image(systemName: "quote.bubble").font(.system(size: 20)).foregroundStyle(.white.opacity(0.72))
                Spacer()
                Image(systemName: "airplayaudio").font(.system(size: 20)).foregroundStyle(.white.opacity(0.72))
                Spacer()
                Image(systemName: "list.bullet").font(.system(size: 20)).foregroundStyle(.white.opacity(0.72))
            }
            .padding(.horizontal, 26)
        }
    }

    @ViewBuilder
    private func miniVinylPreview(song: Song, landscape: Bool) -> some View {
        let activeTint = player.settings.dynamicArtworkTint ? tintSample : ArtworkTintSample.neutral
        let showRotate = PlayerOrientationController.isRotationAvailable
        if landscape {
            HStack(spacing: 0) {
                VinylSkinView(
                    song: song,
                    isPlaying: false,
                    finish: player.settings.vinylFinish,
                    reduceAnimation: true,
                    wholeDisc: player.settings.vinylFullDisc,
                    customColorHex: player.settings.vinylCustomColorHex,
                    landscape: true,
                    tintSample: activeTint,
                    previewOnly: true
                )
                .frame(width: 440)
                miniAlternateInfoColumn(song: song, showRotatePill: showRotate)
            }
        } else {
            // Full-stage ZStack matching real portrait `NowPlayingView` & Android `AlternateNowPlaying`:
            // gives VinylTonearmGeometry the full 408×776 stage and `maxDiscBottom` so the disc
            // renders at actual portrait scale instead of shrinking inside a cramped VStack.
            let maxDiscBottom = CGFloat(
                NowPlayingLayoutPreviewMetrics.portraitDeckMaxBottom(hideVolumeBar: player.settings.hideVolumeBar)
            )
            ZStack(alignment: .top) {
                VinylSkinView(
                    song: song,
                    isPlaying: false,
                    finish: player.settings.vinylFinish,
                    reduceAnimation: true,
                    wholeDisc: false,
                    customColorHex: player.settings.vinylCustomColorHex,
                    landscape: false,
                    mountTopInset: 0,
                    maxDiscBottom: maxDiscBottom,
                    tintSample: activeTint,
                    previewOnly: true
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                miniAlternatePortraitBody(song: song, showRotatePill: showRotate)
            }
        }
    }

    @ViewBuilder
    private func miniPosterPreview(song: Song, landscape: Bool) -> some View {
        let activeTint: ArtworkTintSample? = player.settings.dynamicArtworkTint ? tintSample : nil
        let showRotate = PlayerOrientationController.isRotationAvailable
        if landscape {
            HStack(spacing: 0) {
                PosterSkinView(
                    song: song,
                    isPlaying: false,
                    showVisualizer: player.settings.posterVisualizer,
                    reduceAnimation: true,
                    sideways: true,
                    tintSample: activeTint,
                    showTotalDuration: player.settings.showTotalDuration,
                    previewOnly: true
                )
                .frame(width: 420)
                miniAlternateInfoColumn(song: song, showRotatePill: showRotate)
            }
        } else {
            // Full-stage ZStack matching real portrait `NowPlayingView` & Android `AlternateNowPlaying`:
            // sizes full-width Poster artwork via `PosterRimGeometry.portraitStageMetrics` so the sloped
            // curved rim extends down near the orientation button while leaving clean room for lyrics & credits.
            let posterMetrics = NowPlayingLayoutPreviewMetrics.portraitPosterMetrics(
                hideVolumeBar: player.settings.hideVolumeBar
            )
            let posterStageHeight = CGFloat(posterMetrics.stageHeight)
            ZStack(alignment: .top) {
                PosterSkinView(
                    song: song,
                    isPlaying: false,
                    showVisualizer: player.settings.posterVisualizer,
                    reduceAnimation: true,
                    sideways: false,
                    referenceCurveHeight: posterMetrics.curveHeight,
                    tintSample: activeTint,
                    showTotalDuration: player.settings.showTotalDuration,
                    previewOnly: true
                )
                .frame(maxWidth: .infinity)
                .frame(height: posterStageHeight)

                VStack(spacing: 0) {
                    Color.clear
                        .frame(height: posterStageHeight)

                    VStack(alignment: .leading, spacing: 6) {
                        if player.settings.syncedLyricsEnabled && !player.settings.hideLyricsPreview {
                            Spacer(minLength: 4)
                            VStack(alignment: .leading, spacing: -2) {
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    Text("Every")
                                        .font(.system(size: 30, weight: .heavy))
                                        .foregroundStyle(.white)
                                    Text("note")
                                        .font(.system(size: 40, weight: .black))
                                        .foregroundStyle(.white)
                                }
                                Text("echoes through")
                                    .font(.system(size: 27, weight: .heavy))
                                    .foregroundStyle(.white.opacity(0.80))
                                Text("the midnight air")
                                    .font(.system(size: 27, weight: .heavy))
                                    .foregroundStyle(.white.opacity(0.48))
                            }
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                        }

                        Spacer(minLength: 6)

                        VStack(alignment: .leading, spacing: 3) {
                            Text(song.title)
                                .font(.system(size: 23, weight: .bold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            Text(song.artist)
                                .font(.system(size: 15.5, weight: .regular))
                                .foregroundStyle(.white.opacity(0.74))
                                .lineLimit(1)
                        }
                        .padding(.bottom, 6)
                    }
                    .padding(.leading, 20)
                    .padding(.trailing, 72)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .overlay(alignment: .bottomTrailing) {
                        miniVerticalPillRail(showRotatePill: showRotate)
                            .padding(.trailing, 14)
                            .padding(.bottom, 4)
                    }

                    miniPortraitFooter(song: song)
                }
            }
        }
    }

    @ViewBuilder
    private func miniTapePreview(song: Song, landscape: Bool) -> some View {
        let activeTint: ArtworkTintSample? = player.settings.dynamicArtworkTint ? tintSample : nil
        let showRotate = PlayerOrientationController.isRotationAvailable
        if landscape {
            HStack(spacing: 0) {
                TapeDeckSkinView(
                    song: song,
                    isPlaying: false,
                    finish: player.settings.tapeDeckFinish,
                    customColorHex: player.settings.tapeDeckCustomColorHex,
                    reduceAnimation: true,
                    wholeReels: player.settings.tapeDeckWholeReels,
                    reelsLevel: player.settings.tapeDeckReelsLevel,
                    landscape: true,
                    tintSample: activeTint,
                    previewOnly: true
                )
                .frame(width: 419)
                miniAlternateInfoColumn(song: song, showRotatePill: showRotate)
            }
        } else {
            // Full-stage ZStack matching actual portrait `NowPlayingView`:
            // anchors take-up reel directly above the credits block (`maxBottom >= 543` keeps full `0.40 * w` reel radius
            // and exact ~43° diagonal geometry without clipping reel shadows or leaving a dead void).
            let maxReelBottom = CGFloat(
                NowPlayingLayoutPreviewMetrics.portraitDeckMaxBottom(hideVolumeBar: player.settings.hideVolumeBar)
            )
            ZStack(alignment: .top) {
                TapeDeckSkinView(
                    song: song,
                    isPlaying: false,
                    finish: player.settings.tapeDeckFinish,
                    customColorHex: player.settings.tapeDeckCustomColorHex,
                    reduceAnimation: true,
                    wholeReels: false,
                    reelsLevel: false,
                    landscape: false,
                    maxBottom: maxReelBottom,
                    tintSample: activeTint,
                    previewOnly: true
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                miniAlternatePortraitBody(song: song, showRotatePill: showRotate)
            }
        }
    }

    private func miniAlternatePortraitBody(
        song: Song,
        showRotatePill: Bool = false,
        showQualityBadge: Bool = true
    ) -> some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(song.title)
                        .font(.system(size: 23, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                    Text(song.artist)
                        .font(.system(size: 15.5, weight: .regular))
                        .foregroundStyle(.white.opacity(0.74))
                        .lineLimit(1)
                    if player.settings.syncedLyricsEnabled && !player.settings.hideLyricsPreview {
                        Text("Every note echoes through the midnight air")
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.62))
                            .lineLimit(2)
                            .padding(.top, 4)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 4)

                miniVerticalPillRail(showRotatePill: showRotatePill)
            }
            .padding(.leading, 20)
            .padding(.trailing, 14)
            .padding(.bottom, 8)

            miniPortraitFooter(song: song, showQualityBadge: showQualityBadge)
        }
    }

    @ViewBuilder
    private func miniPortraitFooter(song: Song, showQualityBadge: Bool = true) -> some View {
        if !player.settings.hideVolumeBar {
            HStack(spacing: 10) {
                Image(systemName: "speaker.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.55))
                Capsule()
                    .fill(.white.opacity(0.24))
                    .frame(height: 5)
                    .overlay(alignment: .leading) {
                        Capsule()
                            .fill(.white.opacity(0.85))
                            .frame(width: 170, height: 5)
                    }
                Image(systemName: "speaker.wave.3.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.55))
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 8)
        }

        if showQualityBadge {
            Text(song.technicalBadgeText ?? "FLAC · 24-bit / 96 kHz")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.72))
                .padding(.horizontal, 10)
                .padding(.vertical, 3.5)
                .background(.white.opacity(0.10), in: Capsule())
                .padding(.bottom, 8)
        }

        miniBottomBar
    }

    @ViewBuilder
    private func miniSpeakerPreview(song: Song, landscape: Bool) -> some View {
        let activeTint = player.settings.dynamicArtworkTint ? effectiveTintSample : ArtworkTintSample.neutral
        let showRotate = PlayerOrientationController.isRotationAvailable
        if landscape {
            HStack(spacing: 0) {
                SpeakerSkinView(
                    song: song,
                    isPlaying: false,
                    progress: 0.38,
                    finish: player.settings.speakerConeFinish,
                    colorMode: player.settings.speakerColorMode,
                    customColorHex: player.settings.speakerCustomColorHex,
                    fullView: player.settings.speakerFullView,
                    moveWithMusic: false,
                    reduceAnimation: true,
                    landscape: true,
                    tintSample: activeTint,
                    previewOnly: true,
                    mountTopInset: 0
                )
                .frame(width: 388)
                miniAlternateInfoColumn(song: song, showRotatePill: showRotate, includeSpeakerFooter: true)
            }
        } else {
            let maxDiscBottom = NowPlayingLayoutPreviewMetrics.portraitDeckMaxBottom(
                hideVolumeBar: player.settings.hideVolumeBar
            )
            ZStack(alignment: .top) {
                SpeakerSkinView(
                    song: song,
                    isPlaying: false,
                    progress: 0.38,
                    finish: player.settings.speakerConeFinish,
                    colorMode: player.settings.speakerColorMode,
                    customColorHex: player.settings.speakerCustomColorHex,
                    fullView: player.settings.speakerFullView,
                    moveWithMusic: false,
                    reduceAnimation: true,
                    landscape: false,
                    tintSample: activeTint,
                    previewOnly: true,
                    mountTopInset: 0,
                    maxDiscBottom: maxDiscBottom
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                miniAlternatePortraitBody(song: song, showRotatePill: showRotate, showQualityBadge: false)
            }
        }
    }

    private var miniVerticalPillRail: some View {
        miniVerticalPillRail(showRotatePill: false)
    }

    private func miniVerticalPillRail(showRotatePill: Bool) -> some View {
        VStack(spacing: 0) {
            ForEach(["ellipsis", "heart", "backward.fill", "pause.fill", "forward.fill"], id: \.self) { icon in
                Capsule()
                    .fill(.white.opacity(0.13))
                    .frame(width: 46, height: 39)
                    .overlay(
                        Image(systemName: icon)
                            .font(.system(size: icon == "pause.fill" ? 23 : 21, weight: .semibold))
                            .foregroundStyle(.white)
                    )
                    .frame(width: 52, height: 48)
            }
        }
        .overlay(alignment: .top) {
            if showRotatePill {
                Capsule()
                    .fill(.white.opacity(0.13))
                    .frame(width: 46, height: 39)
                    .overlay(
                        Image(systemName: "rotate.right")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(.white)
                    )
                    .frame(width: 52, height: 48)
                    .offset(y: -48)
            }
        }
    }

    private var miniBottomBar: some View {
        HStack {
            Image(systemName: "quote.bubble").foregroundStyle(.white.opacity(0.74))
            Spacer()
            Image(systemName: "airplayaudio").foregroundStyle(.white.opacity(0.74))
            Spacer()
            Image(systemName: "list.bullet").foregroundStyle(.white.opacity(0.74))
        }
        .font(.system(size: 21))
        .frame(height: 44)
        .padding(.horizontal, 26)
        .padding(.bottom, 12)
    }

    private func miniAlternateInfoColumn(
        song: Song,
        showRotatePill: Bool = false,
        includeSpeakerFooter: Bool = false
    ) -> some View {
        let icons = showRotatePill
            ? ["backward.fill", "pause.fill", "forward.fill", "heart", "ellipsis", "rotate.right"]
            : ["backward.fill", "pause.fill", "forward.fill", "heart", "ellipsis"]
        return VStack(alignment: .leading, spacing: includeSpeakerFooter ? 12 : 18) {
            Spacer(minLength: 8)
            VStack(alignment: .leading, spacing: 4) {
                Text(song.title).font(.system(size: 22, weight: .bold)).foregroundStyle(.white).lineLimit(2)
                Text(song.artist).font(.system(size: 16)).foregroundStyle(.white.opacity(0.68)).lineLimit(1)
                if includeSpeakerFooter && player.settings.syncedLyricsEnabled && !player.settings.hideLyricsPreview {
                    Text("Every note echoes through the midnight air")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.62))
                        .lineLimit(1)
                        .padding(.top, 4)
                }
            }
            HStack(spacing: 6) {
                ForEach(icons, id: \.self) { icon in
                    Capsule()
                        .fill(.white.opacity(0.13))
                        .frame(maxWidth: .infinity)
                        .frame(height: 38)
                        .overlay(Image(systemName: icon).font(.system(size: 16, weight: .semibold)).foregroundStyle(.white))
                }
            }
            if includeSpeakerFooter && !player.settings.hideVolumeBar {
                HStack(spacing: 10) {
                    Image(systemName: "speaker.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.55))
                    Capsule()
                        .fill(.white.opacity(0.24))
                        .frame(height: 5)
                        .overlay(alignment: .leading) {
                            Capsule()
                                .fill(.white.opacity(0.85))
                                .frame(width: 140, height: 5)
                        }
                    Image(systemName: "speaker.wave.3.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
            Spacer(minLength: 6)
            if includeSpeakerFooter {
                HStack {
                    Image(systemName: "quote.bubble").foregroundStyle(.white.opacity(0.74))
                    Spacer()
                    Image(systemName: "airplayaudio").foregroundStyle(.white.opacity(0.74))
                    Spacer()
                    Image(systemName: "list.bullet").foregroundStyle(.white.opacity(0.74))
                }
                .font(.system(size: 20))
                .frame(height: 36)
                .padding(.bottom, 6)
            }
        }
        .padding(.horizontal, 24)
    }
}
