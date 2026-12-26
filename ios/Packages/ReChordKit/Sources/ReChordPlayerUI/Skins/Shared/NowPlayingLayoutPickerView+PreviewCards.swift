// NowPlayingLayoutPickerView — Live scaled miniature preview cards for all 5 Now Playing skins.
import ReChordAudio
import ReChordCore
import ReChordSkinMath
import ReChordLibrary
import ReChordDesignSystem
import SwiftUI

extension NowPlayingLayoutPickerView {
    // MARK: - Live Scaled Miniature Preview Card (408×776 Portrait / 776×408 Landscape)

    func livePreviewCard(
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
        let sampleSong = previewSong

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
    func miniatureStage(for skin: NowPlayingSkin, song: Song, landscape: Bool) -> some View {
        let activeTint = player.settings.dynamicArtworkTint ? effectiveTintSample : ArtworkTintSample.neutral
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
    func miniDefaultPreview(song: Song, landscape: Bool) -> some View {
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

    func miniDefaultControls(song: Song) -> some View {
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
    func miniVinylPreview(song: Song, landscape: Bool) -> some View {
        let activeTint = player.settings.dynamicArtworkTint ? effectiveTintSample : ArtworkTintSample.neutral
        let showRotate = PlayerOrientationController.isRotationAvailable
        if landscape {
            HStack(spacing: 0) {
                VinylSkinView(
                    song: song,
                    isPlaying: false,
                    finish: player.settings.vinylFinish,
                    colorMode: player.settings.vinylColorMode,
                    reduceAnimation: true,
                    wholeDisc: player.settings.vinylFullDisc,
                    customColorHex: player.settings.vinylCustomColorHex,
                    secondaryColorHex: player.settings.vinylSecondaryColorHex,
                    landscape: true,
                    tintSample: activeTint,
                    previewOnly: true
                )
                .frame(width: 440)
                miniAlternateInfoColumn(song: song, skin: .vinyl, showRotatePill: showRotate)
            }
        } else {
            // Full-stage ZStack matching real portrait `NowPlayingView` & Android `AlternateNowPlaying`:
            // gives VinylTonearmGeometry the full 408×776 stage and `maxDiscBottom` so the disc
            // renders at actual portrait scale instead of shrinking inside a cramped VStack.
            let maxDiscBottom = CGFloat(
                NowPlayingLayoutPreviewMetrics.portraitDeckMaxBottom(hideVolumeBar: player.settings.hideVolumeBar(for: .vinyl))
            )
            ZStack(alignment: .top) {
                VinylSkinView(
                    song: song,
                    isPlaying: false,
                    finish: player.settings.vinylFinish,
                    colorMode: player.settings.vinylColorMode,
                    reduceAnimation: true,
                    wholeDisc: false,
                    customColorHex: player.settings.vinylCustomColorHex,
                    secondaryColorHex: player.settings.vinylSecondaryColorHex,
                    landscape: false,
                    mountTopInset: 0,
                    maxDiscBottom: maxDiscBottom,
                    tintSample: activeTint,
                    previewOnly: true
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                miniAlternatePortraitBody(song: song, skin: .vinyl, showRotatePill: showRotate)
            }
        }
    }

    @ViewBuilder
    func miniPosterPreview(song: Song, landscape: Bool) -> some View {
        let activeTint: ArtworkTintSample? = player.settings.dynamicArtworkTint ? effectiveTintSample : nil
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
                miniAlternateInfoColumn(song: song, skin: .poster, showRotatePill: showRotate)
            }
        } else {
            // Full-stage ZStack matching real portrait `NowPlayingView` & Android `AlternateNowPlaying`:
            // sizes full-width Poster artwork via `PosterRimGeometry.portraitStageMetrics` so the sloped
            // curved rim extends down near the orientation button while leaving clean room for lyrics & credits.
            let posterMetrics = NowPlayingLayoutPreviewMetrics.portraitPosterMetrics(
                hideVolumeBar: player.settings.hideVolumeBar(for: .poster)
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

                    miniPortraitFooter(song: song, skin: .poster)
                }
            }
        }
    }

    @ViewBuilder
    func miniTapePreview(song: Song, landscape: Bool) -> some View {
        let activeTint: ArtworkTintSample? = player.settings.dynamicArtworkTint ? effectiveTintSample : nil
        let showRotate = PlayerOrientationController.isRotationAvailable
        if landscape {
            HStack(spacing: 0) {
                TapeDeckSkinView(
                    song: song,
                    isPlaying: false,
                    finish: player.settings.tapeDeckFinish,
                    cover: player.settings.tapeDeckCover,
                    colorMode: player.settings.tapeDeckColorMode,
                    customColorHex: player.settings.tapeDeckCustomColorHex,
                    tapeColor: player.settings.tapeColor,
                    reduceAnimation: true,
                    wholeReels: player.settings.tapeDeckWholeReels,
                    reelsLevel: player.settings.tapeDeckReelsLevel,
                    landscape: true,
                    tintSample: activeTint,
                    previewOnly: true
                )
                .frame(width: 419)
                miniAlternateInfoColumn(song: song, skin: .tapeDeck, showRotatePill: showRotate)
            }
        } else {
            // Full-stage ZStack matching actual portrait `NowPlayingView`:
            // anchors take-up reel directly above the credits block (`maxBottom >= 543` keeps full `0.40 * w` reel radius
            // and exact ~43° diagonal geometry without clipping reel shadows or leaving a dead void).
            let maxReelBottom = CGFloat(
                NowPlayingLayoutPreviewMetrics.portraitDeckMaxBottom(hideVolumeBar: player.settings.hideVolumeBar(for: .tapeDeck))
            )
            ZStack(alignment: .top) {
                TapeDeckSkinView(
                    song: song,
                    isPlaying: false,
                    finish: player.settings.tapeDeckFinish,
                    cover: player.settings.tapeDeckCover,
                    colorMode: player.settings.tapeDeckColorMode,
                    customColorHex: player.settings.tapeDeckCustomColorHex,
                    tapeColor: player.settings.tapeColor,
                    reduceAnimation: true,
                    wholeReels: false,
                    reelsLevel: false,
                    landscape: false,
                    maxBottom: maxReelBottom,
                    tintSample: activeTint,
                    previewOnly: true
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                miniAlternatePortraitBody(song: song, skin: .tapeDeck, showRotatePill: showRotate)
            }
        }
    }

    func miniAlternatePortraitBody(
        song: Song,
        skin: NowPlayingSkin,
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

            miniPortraitFooter(song: song, skin: skin, showQualityBadge: showQualityBadge)
        }
    }

    @ViewBuilder
    func miniPortraitFooter(song: Song, skin: NowPlayingSkin, showQualityBadge: Bool = true) -> some View {
        if !player.settings.hideVolumeBar(for: skin) {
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
    func miniSpeakerPreview(song: Song, landscape: Bool) -> some View {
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
                miniAlternateInfoColumn(song: song, skin: .speaker, showRotatePill: showRotate, includeSpeakerFooter: true)
            }
        } else {
            let maxDiscBottom = NowPlayingLayoutPreviewMetrics.portraitDeckMaxBottom(
                hideVolumeBar: player.settings.hideVolumeBar(for: .speaker)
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

                miniAlternatePortraitBody(song: song, skin: .speaker, showRotatePill: showRotate, showQualityBadge: false)
            }
        }
    }

    var miniVerticalPillRail: some View {
        miniVerticalPillRail(showRotatePill: false)
    }

    func miniVerticalPillRail(showRotatePill: Bool) -> some View {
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

    var miniBottomBar: some View {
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

    func miniAlternateInfoColumn(
        song: Song,
        skin: NowPlayingSkin,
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
            if includeSpeakerFooter && !player.settings.hideVolumeBar(for: skin) {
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
