// ReChordUI — Now Playing screen (Android NowPlayingScreen.kt, PlayerControls.kt & AlternateNowPlaying.kt parity).
// Supports all 4 authentic ReChord skins (Default, Vinyl, Poster, Tape Deck), Synced Lyrics,
// live Music Video playback, universal SongActionsMenu, Sleep Timer, Song Info, and Nerd Stats.
// Uses isolated PlaybackClock so scrub ticks never invalidate artwork or chrome.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import AVFoundation
import CoreGraphics
#if os(iOS)
import MediaPlayer
import UIKit
#endif
import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordNetwork
import SwiftUI

public struct NowPlayingView: View {
    public let player: ReChordPlayerEngine
    public let online: OnlineMusicStore?

    @Environment(\.dismiss) private var dismiss
    @State private var showAudioPipeline = false
    @State private var showEqualizer = false
    @State private var showQueue = false
    @State private var showLyrics = false
    @State private var showMusicVideo = false
    @State private var isVideoReady = false
    @State private var videoFillAspect = false
    @State private var showSleepTimer = false
    @State private var showSongInfo = false
    @State private var showLyricsOffsetSheet = false
    @State private var lyricsStore = LyricsStore()
    @State private var tintSample: ArtworkTintSample = .neutral
    @State private var dragDismissOffset: CGFloat = 0

    public init(player: ReChordPlayerEngine, online: OnlineMusicStore? = nil) {
        self.player = player
        self.online = online
    }

    private var skin: NowPlayingSkin {
        player.settings.nowPlayingSkin
    }

    private var reduceMotion: Bool {
        player.settings.reduceAnimation || player.settings.highPerformanceMode
    }

    private var isLiked: Bool {
        player.settings.isLiked(player.currentSong)
    }

    private var playbackOriginText: String? {
        guard !player.settings.hideSongStatus, let song = player.currentSong else { return nil }
        let addonName = (player.activeStreamSourceKind == .addon) ? player.activeStreamSourceName : nil
        if let album = song.albumName, !album.isEmpty {
            if let addonName, !addonName.isEmpty {
                return "Playing from \(album) · \(addonName)"
            }
            return "Playing from \(album)"
        }
        if let addonName, !addonName.isEmpty {
            return "Playing from \(addonName)"
        }
        switch player.activeStreamSourceKind ?? song.sourceKind {
        case .local: return "Playing from Local Hi-Res"
        case .download: return "Playing from Downloads"
        case .youtube: return "Playing from YouTube Music"
        case .jiosaavn: return "Playing from JioSaavn"
        case .addon: return "Playing from Add-on"
        case .webdav: return "Playing from WebDAV"
        case .smb: return "Playing from SMB"
        }
    }

    public var body: some View {
        ZStack(alignment: .top) {
            backdropLayer
                .ignoresSafeArea()

            if showLyrics {
                lyricsModeLayout
                    .transition(.opacity)
            } else if showMusicVideo {
                musicVideoLayout
                    .transition(.opacity)
            } else if skin == .default {
                defaultSkinLayout
            } else {
                alternateSkinLayout
            }

            // Minimal ReChord top drag handle (32 × 3.5 pt capsule clearing Dynamic Island / safe area)
            topDragHandle
        }
        .offset(y: max(0, dragDismissOffset))
        .gesture(
            DragGesture(minimumDistance: 24)
                .onChanged { value in
                    if value.translation.height > 0 && abs(value.translation.height) > abs(value.translation.width) * 1.4 {
                        dragDismissOffset = value.translation.height * 0.6
                    }
                }
                .onEnded { value in
                    if value.translation.height > 110 {
                        dismiss()
                    } else {
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                            dragDismissOffset = 0
                        }
                    }
                }
        )
        .preferredColorScheme(.dark)
        #if os(iOS)
        .statusBarHidden(player.settings.hideStatusBarInPlayer)
        #endif
        .animation(reduceMotion ? nil : .snappy(duration: 0.28), value: showLyrics)
        .animation(reduceMotion ? nil : .snappy(duration: 0.28), value: showMusicVideo)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.45), value: tintSample)
        .task(id: player.currentSong?.id) {
            if player.settings.syncedLyricsEnabled {
                lyricsStore.loadIfNeeded(for: player.currentSong)
            }
            if !player.hasActiveVideoTrack {
                showMusicVideo = false
                isVideoReady = false
            }
            player.setVideoDisplayActive(showMusicVideo && !showLyrics)
            await updateBackdropTint(for: player.currentSong)
        }
        .onChange(of: player.settings.syncedLyricsEnabled) { _, enabled in
            if enabled {
                lyricsStore.loadIfNeeded(for: player.currentSong)
            }
        }
        .onChange(of: player.hasActiveVideoTrack) { _, hasVideo in
            if !hasVideo && showMusicVideo {
                showMusicVideo = false
                isVideoReady = false
            }
        }
        .onChange(of: showMusicVideo) { _, visible in
            if !visible {
                isVideoReady = false
            }
            player.setVideoDisplayActive(visible && !showLyrics)
        }
        .onChange(of: showLyrics) { _, lyricsOpen in
            player.setVideoDisplayActive(showMusicVideo && !lyricsOpen)
        }
        .onDisappear {
            player.setVideoDisplayActive(false)
            player.setSpectrumActive(false)
        }
        .sheet(isPresented: $showAudioPipeline) {
            AudioPipelineSheet(player: player)
        }
        .sheet(isPresented: $showEqualizer) {
            EqualizerSheet(player: player)
        }
        .sheet(isPresented: $showQueue) {
            QueueSheet(player: player, online: online)
        }
        .sheet(isPresented: $showSleepTimer) {
            SleepTimerSheet(player: player)
        }
        .sheet(isPresented: $showSongInfo) {
            if let song = player.currentSong {
                SongInfoSheet(song: song, activeFormat: player.activeFormat)
            }
        }
        .sheet(isPresented: $showLyricsOffsetSheet) {
            LyricsOffsetSheet(store: lyricsStore)
        }
    }

    // MARK: - Dynamic Artwork-Driven Backdrop (Zero Hardcoded Purple)

    @ViewBuilder
    private var backdropLayer: some View {
        let effectiveTint = player.settings.dynamicArtworkTint ? tintSample : .neutral
        let primary = Color(
            red: effectiveTint.primaryRed,
            green: effectiveTint.primaryGreen,
            blue: effectiveTint.primaryBlue
        )
        let secondary = Color(
            red: effectiveTint.secondaryRed,
            green: effectiveTint.secondaryGreen,
            blue: effectiveTint.secondaryBlue
        )
        let deepBase = Color(white: 0.045)

        if player.settings.highPerformanceMode || player.settings.reduceDynamicBlur {
            LinearGradient(
                colors: [secondary, deepBase],
                startPoint: .top,
                endPoint: .bottom
            )
        } else {
            MeshGradient(
                width: 3,
                height: 3,
                points: [
                    [0, 0], [0.5, 0], [1, 0],
                    [0, 0.5], [0.5, 0.5], [1, 0.5],
                    [0, 1], [0.5, 1], [1, 1],
                ],
                colors: [
                    primary, secondary, primary.opacity(0.85),
                    secondary, primary.opacity(0.9), deepBase,
                    deepBase, Color(white: 0.055), deepBase,
                ]
            )
            .overlay(Color.black.opacity(0.28))
        }
    }

    private func updateBackdropTint(for song: Song?) async {
        guard player.settings.dynamicArtworkTint,
              let song,
              song.localURL != nil || song.thumbnailURL != nil else {
            tintSample = .neutral
            return
        }
        let key = song.localURL?.absoluteString ?? song.thumbnailURL?.absoluteString ?? song.videoId
        if let cgImage = await ArtworkCache.shared.thumbnail(
            forAudioURL: song.localURL,
            remoteURL: song.thumbnailURL,
            maxPixelSize: 160
        ) {
            let sample = await ArtworkCache.shared.tintSample(forKey: key, image: cgImage)
            if !Task.isCancelled {
                tintSample = sample
            }
        } else {
            tintSample = .neutral
        }
    }

    // MARK: - Minimal Top Handle (Android AlternateNowPlaying.kt 32 × 3.5 pt Pill)

    private var topDragHandle: some View {
        Button {
            dismiss()
        } label: {
            Capsule(style: .continuous)
                .fill(.white.opacity(0.26))
                .frame(width: 32, height: 3.5)
                .padding(.top, 10)
                .padding(.bottom, 12)
                .padding(.horizontal, 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Close Now Playing")
    }

    // MARK: - 1. Default Skin (Android NowPlayingScreen.kt + PlayerControls.kt Layout Grammar)

    private var defaultSkinLayout: some View {
        GeometryReader { geo in
            let artSide = min(geo.size.width - 48, min(geo.size.height * 0.42, 356))

            VStack(spacing: 0) {
                Spacer(minLength: 28)

                // Generous centered square album art with gentle pause scale-down
                SongArtworkView(
                    song: player.currentSong,
                    size: max(180, artSide),
                    cornerRadius: 12,
                    showBorder: true
                )
                .shadow(color: .black.opacity(player.isPlaying ? 0.48 : 0.30), radius: player.isPlaying ? 26 : 14, y: player.isPlaying ? 14 : 8)
                .scaleEffect(player.isPlaying ? 1.0 : 0.88)
                .animation(reduceMotion ? nil : .spring(response: 0.48, dampingFraction: 0.78), value: player.isPlaying)

                if player.settings.showNerdStats {
                    nerdStatsStrip
                        .padding(.top, 10)
                }

                Spacer(minLength: 16)

                // Title + Artist + Origin on left; circular frosted Favorite + More on right
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(player.currentSong?.title ?? "Not Playing")
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(player.currentSong?.artist ?? "—")
                            .font(.system(size: 16, weight: .regular))
                            .foregroundStyle(.white.opacity(0.68))
                            .lineLimit(1)
                        if let origin = playbackOriginText {
                            Text(origin)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.white.opacity(0.46))
                                .lineLimit(1)
                                .padding(.top, 1)
                        }
                    }
                    Spacer(minLength: 8)
                    circularControlButton(
                        systemImage: isLiked ? "heart.fill" : "heart",
                        tint: isLiked ? ReChordPalette.accentRed : .white,
                        accessibilityLabel: isLiked ? "Remove from Liked" : "Like"
                    ) {
                        if let song = player.currentSong {
                            player.settings.toggleLike(song)
                        }
                    }
                    moreOptionsMenu {
                        Circle()
                            .fill(.white.opacity(0.14))
                            .frame(width: 34, height: 34)
                            .overlay(
                                Image(systemName: "ellipsis")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(.white)
                            )
                    }
                }
                .padding(.bottom, 10)

                // Single-line live lyric preview strip between Credits and Scrubber
                if player.settings.syncedLyricsEnabled && !player.settings.hideLyricsPreview {
                    if let result = lyricsStore.result, result.isSynced {
                        Button {
                            showMusicVideo = false
                            showLyrics = true
                        } label: {
                            InlineLiveLyricLine(
                                clock: player.clock,
                                lyrics: result,
                                offsetMs: lyricsStore.offsetMs,
                                fontSize: 13.5,
                                lineLimit: 1
                            )
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .frame(height: 24, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        .padding(.bottom, 6)
                    } else if lyricsStore.isLoading {
                        AnimatedLyricsDots(
                            dotSize: 5.5,
                            spacing: 5,
                            tint: .white.opacity(0.75),
                            reduceAnimation: reduceMotion
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .frame(height: 24, alignment: .leading)
                        .padding(.bottom, 6)
                    }
                }

                // Ultra-thin borderless Apple Music / ReChord progress scrubber + understated quality label
                ThinScrubberRow(
                    player: player,
                    showQualityLabel: true,
                    showTotalDuration: player.settings.showTotalDuration
                ) {
                    showAudioPipeline = true
                }

                // Exact Android hideVolumeBar vertical centering so artwork & title never jump
                if player.settings.hideVolumeBar {
                    Spacer(minLength: 10)
                    defaultTransportRow
                    Spacer(minLength: 10)
                } else {
                    defaultTransportRow
                        .padding(.top, 18)
                        .padding(.bottom, 18)

                    ThinVolumeRow()
                        .padding(.bottom, 14)
                }

                // Optical 3-slot ReChord bottom action row (Lyrics · Output · Queue)
                playerActionRow
            }
            .padding(.horizontal, 24)
            .padding(.top, 10)
            .padding(.bottom, 12)
        }
    }

    private var nerdStatsStrip: some View {
        let fmt = player.activeFormat
        let rateStr = fmt.sourceSampleRateHz.map { String(format: "%.1f kHz", Double($0) / 1000.0) } ?? "—"
        let bitsStr = fmt.sourceBitDepth.map { "\($0)-bit" } ?? "—"
        let text = "\(fmt.codecName ?? "PCM") · \(bitsStr) / \(rateStr) → \(fmt.outputPortName) (\(player.fidelityAssessment.score)/100)"
        return Text(text)
            .font(.system(size: 11, weight: .medium).monospacedDigit())
            .foregroundStyle(.white.opacity(0.70))
            .lineLimit(1)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Color.white.opacity(0.10), in: Capsule())
    }

    /// Full-width SpaceAround transport row matching Android `PlayerControls.kt` `TransportRow`
    /// with larger ReChord glyphs (`32 pt` skip, `46 pt` play/pause) and soft `60 pt` press circle.
    private var defaultTransportRow: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)

            Button {
                player.skipPrevious()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 32, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 56, height: 56)
            }
            .buttonStyle(TransportPressButtonStyle())
            .accessibilityLabel("Previous")

            Spacer(minLength: 0)

            Button {
                player.togglePlayPause()
            } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 46, weight: .bold))
                    .foregroundStyle(.white)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 76, height: 76)
            }
            .buttonStyle(TransportPressButtonStyle(circleSize: 70))
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")

            Spacer(minLength: 0)

            Button {
                player.skipNext(manual: true)
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 32, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 56, height: 56)
            }
            .buttonStyle(TransportPressButtonStyle())
            .accessibilityLabel("Next")

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - 2. Alternate Skins Layout: Vinyl, Poster, Tape Deck (Android AlternateNowPlaying.kt Parity)

    private var alternateSkinLayout: some View {
        GeometryReader { geo in
            let stageHeight = skin == .poster ? geo.size.height * 0.52 : geo.size.height * 0.55

            VStack(spacing: 0) {
                // Full-bleed upper stage (Vinyl platter / Poster curved cover / Tape Deck open reels)
                Group {
                    switch skin {
                    case .vinyl:
                        VinylSkinView(
                            song: player.currentSong,
                            isPlaying: player.isPlaying,
                            finish: player.settings.vinylFinish,
                            reduceAnimation: reduceMotion,
                            wholeDisc: player.settings.vinylFullDisc,
                            tintSample: tintSample,
                            clock: player.clock,
                            onSeek: { player.seek(to: $0) }
                        )
                    case .poster:
                        PosterSkinView(
                            song: player.currentSong,
                            isPlaying: player.isPlaying,
                            spectrum: player.spectrumAnalyzer,
                            reduceAnimation: reduceMotion,
                            showVisualizer: player.settings.posterVisualizer,
                            showTotalDuration: player.settings.showTotalDuration,
                            clock: player.clock,
                            lyrics: lyricsStore.result,
                            lyricsOffsetMs: lyricsStore.offsetMs,
                            onSeek: { player.seek(to: $0) },
                            onSpectrumActiveChange: { active in
                                player.setSpectrumActive(active)
                            }
                        )
                    case .tapeDeck:
                        TapeDeckSkinView(
                            song: player.currentSong,
                            isPlaying: player.isPlaying,
                            finish: player.settings.tapeDeckFinish,
                            reduceAnimation: reduceMotion,
                            clock: player.clock,
                            wholeReels: player.settings.tapeDeckWholeReels,
                            onSeek: { player.seek(to: $0) }
                        )
                    case .default:
                        EmptyView()
                    }
                }
                .frame(width: geo.size.width, height: stageHeight)
                .ignoresSafeArea(edges: .top)

                // Two-column deck: Left credits (+ mid-stage Poster lyrics or below-artist Vinyl/Tape lyric) & Right 5-pill rail
                ZStack(alignment: .bottomTrailing) {
                    VStack(alignment: .leading, spacing: 0) {
                        // Poster mid-stage interactive lyrics directly under curved rim (clears right 5-pill rail)
                        if skin == .poster,
                           player.settings.syncedLyricsEnabled,
                           player.settings.posterInteractiveLyrics,
                           !player.settings.hideLyricsPreview {
                            if let result = lyricsStore.result, result.isSynced {
                                Button {
                                    showMusicVideo = false
                                    showLyrics = true
                                } label: {
                                    PosterMidStageLyrics(
                                        clock: player.clock,
                                        lyrics: result,
                                        offsetMs: lyricsStore.offsetMs
                                    )
                                }
                                .buttonStyle(.plain)
                                .padding(.top, 4)
                                .padding(.trailing, 62)
                            } else if lyricsStore.isLoading {
                                AnimatedLyricsDots(
                                    dotSize: 6.5,
                                    spacing: 6,
                                    tint: .white.opacity(0.75),
                                    reduceAnimation: reduceMotion
                                )
                                .padding(.top, 12)
                                .padding(.trailing, 62)
                            }
                        }

                        Spacer(minLength: 8)

                        // Exact Android order: Title (24 pt bold) → Artist (15 pt) → Origin → Live Lyric Line (below Artist!)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(player.currentSong?.title ?? "Not Playing")
                                .font(.system(size: 24, weight: .bold))
                                .foregroundStyle(.white)
                                .lineLimit(2)

                            Text(player.currentSong?.artist ?? "—")
                                .font(.system(size: 15, weight: .regular))
                                .foregroundStyle(.white.opacity(0.74))
                                .lineLimit(1)

                            if let origin = playbackOriginText {
                                Text(origin)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.46))
                                    .lineLimit(1)
                                    .padding(.top, 1)
                            }

                            if skin != .poster,
                               player.settings.syncedLyricsEnabled,
                               !player.settings.hideLyricsPreview {
                                if let result = lyricsStore.result, result.isSynced {
                                    Button {
                                        showMusicVideo = false
                                        showLyrics = true
                                    } label: {
                                        InlineLiveLyricLine(
                                            clock: player.clock,
                                            lyrics: result,
                                            offsetMs: lyricsStore.offsetMs,
                                            fontSize: 14,
                                            lineLimit: 2
                                        )
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .frame(minHeight: 32, alignment: .topLeading)
                                    }
                                    .buttonStyle(.plain)
                                    .padding(.top, 6)
                                } else if lyricsStore.isLoading {
                                    AnimatedLyricsDots(
                                        dotSize: 5.5,
                                        spacing: 5,
                                        tint: .white.opacity(0.75),
                                        reduceAnimation: reduceMotion
                                    )
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .frame(minHeight: 32, alignment: .leading)
                                    .padding(.top, 6)
                                }
                            }
                        }
                        .padding(.trailing, 64)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .padding(.leading, 20)
                    .padding(.trailing, 14)

                    // Vertical 5-pill transport rail matching Android AlternateNowPlaying.kt PlaybackPillFrame
                    VStack(spacing: 4) {
                        moreOptionsMenu {
                            playbackPillBody(systemImage: "ellipsis", tint: .white)
                        }

                        playbackPillButton(
                            systemImage: isLiked ? "heart.fill" : "heart",
                            tint: isLiked ? ReChordPalette.accentRed : .white,
                            accessibilityLabel: isLiked ? "Remove from Liked" : "Like"
                        ) {
                            if let song = player.currentSong {
                                player.settings.toggleLike(song)
                            }
                        }

                        playbackPillButton(
                            systemImage: "backward.fill",
                            tint: .white,
                            accessibilityLabel: "Previous"
                        ) {
                            player.skipPrevious()
                        }

                        playbackPillButton(
                            systemImage: player.isPlaying ? "pause.fill" : "play.fill",
                            tint: .white,
                            accessibilityLabel: player.isPlaying ? "Pause" : "Play"
                        ) {
                            player.togglePlayPause()
                        }

                        playbackPillButton(
                            systemImage: "forward.fill",
                            tint: .white,
                            accessibilityLabel: "Next"
                        ) {
                            player.skipNext(manual: true)
                        }
                    }
                    .padding(.trailing, 14)
                }
                .padding(.bottom, 10)
                .frame(maxHeight: .infinity, alignment: .bottom)

                // Footer: Optional Nerd Stats + Optional Volume Bar + Understated Quality Label + 3-slot PlayerActionRow
                VStack(spacing: 8) {
                    if player.settings.showNerdStats {
                        nerdStatsStrip
                    }

                    if !player.settings.hideVolumeBar {
                        ThinVolumeRow()
                            .padding(.horizontal, 4)
                    }

                    HStack(spacing: 8) {
                        playbackQualityLabel
                        if let timerLabel = player.sleepTimerStatusLabel {
                            Button {
                                showSleepTimer = true
                            } label: {
                                Label(timerLabel, systemImage: "moon.zzz.fill")
                                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.80))
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 3)
                                    .background(Color.white.opacity(0.12), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    playerActionRow
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
            }
        }
    }

    // MARK: - 3. Synced Lyrics Overlay Layout

    private var lyricsModeLayout: some View {
        VStack(spacing: 12) {
            // Compact mini track header matching Android PlayerPane.Lyrics
            HStack(spacing: 12) {
                SongArtworkView(song: player.currentSong, size: 42, cornerRadius: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text(player.currentSong?.title ?? "Not Playing")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(player.currentSong?.artist ?? "—")
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.68))
                        .lineLimit(1)
                }
                Spacer()
                moreOptionsMenu {
                    Circle()
                        .fill(.white.opacity(0.14))
                        .frame(width: 34, height: 34)
                        .overlay(
                            Image(systemName: "ellipsis")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.white)
                        )
                }
            }
            .padding(.top, 30)

            SyncedLyricsView(player: player, store: lyricsStore)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            ThinScrubberRow(
                player: player,
                showQualityLabel: false,
                showTotalDuration: player.settings.showTotalDuration
            ) {}
            defaultTransportRow
            playerActionRow
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 12)
    }

    // MARK: - 4. Music Video Layout (Crisp 16:9 Stage + Default-Aligned Controls)

    private var musicVideoLayout: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 32)

            ZStack(alignment: .bottomTrailing) {
                if let videoPlayer = player.activeVideoPlayer {
                    MusicVideoPlayerView(
                        player: videoPlayer,
                        videoGravity: videoFillAspect ? .resizeAspectFill : .resizeAspect,
                        onReadyForDisplayChange: { ready in
                            isVideoReady = ready
                        }
                    )
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .background(Color.black)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay {
                        if !isVideoReady {
                            ZStack {
                                SongArtworkView(song: player.currentSong, size: nil, cornerRadius: 16, showBorder: false)
                                    .opacity(0.35)
                                ProgressView("Loading Video…")
                                    .tint(.white)
                                    .foregroundStyle(.white)
                                    .font(.caption.weight(.semibold))
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        }
                    }
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(.white.opacity(0.16), lineWidth: 0.75)
                    )
                    .onTapGesture {
                        withAnimation(.snappy(duration: 0.2)) {
                            videoFillAspect.toggle()
                        }
                    }

                    // Compact Video mode overlay controls (Aspect Fit/Fill + Switch to Audio)
                    HStack(spacing: 8) {
                        Button {
                            withAnimation(.snappy(duration: 0.2)) {
                                videoFillAspect.toggle()
                            }
                        } label: {
                            Image(systemName: videoFillAspect ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(7)
                                .background(Color.black.opacity(0.62), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(videoFillAspect ? "Fit Video" : "Fill Video")

                        Button {
                            showMusicVideo = false
                        } label: {
                            Label("Audio", systemImage: "music.note")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Color.black.opacity(0.62), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(10)
                } else {
                    ZStack {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Color.black.opacity(0.55))
                        ProgressView("Attaching Music Video…")
                            .tint(.white)
                            .foregroundStyle(.white)
                    }
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, 16)

            if player.settings.showNerdStats {
                nerdStatsStrip
                    .padding(.top, 10)
            }

            Spacer(minLength: 16)

            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(player.currentSong?.title ?? "Not Playing")
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(player.currentSong?.artist ?? "—")
                            .font(.system(size: 16))
                            .foregroundStyle(.white.opacity(0.68))
                            .lineLimit(1)
                        if let origin = playbackOriginText {
                            Text(origin)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.white.opacity(0.46))
                                .lineLimit(1)
                                .padding(.top, 1)
                        }
                    }
                    Spacer(minLength: 8)
                    circularControlButton(
                        systemImage: isLiked ? "heart.fill" : "heart",
                        tint: isLiked ? ReChordPalette.accentRed : .white,
                        accessibilityLabel: isLiked ? "Remove from Liked" : "Like"
                    ) {
                        if let song = player.currentSong {
                            player.settings.toggleLike(song)
                        }
                    }
                    moreOptionsMenu {
                        Circle()
                            .fill(.white.opacity(0.14))
                            .frame(width: 34, height: 34)
                            .overlay(
                                Image(systemName: "ellipsis")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(.white)
                            )
                    }
                }
                .padding(.bottom, 10)

                if player.settings.syncedLyricsEnabled && !player.settings.hideLyricsPreview {
                    if let result = lyricsStore.result, result.isSynced {
                        Button {
                            showMusicVideo = false
                            showLyrics = true
                        } label: {
                            InlineLiveLyricLine(
                                clock: player.clock,
                                lyrics: result,
                                offsetMs: lyricsStore.offsetMs,
                                fontSize: 13.5,
                                lineLimit: 1
                            )
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .frame(height: 24, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        .padding(.bottom, 6)
                    } else if lyricsStore.isLoading {
                        AnimatedLyricsDots(
                            dotSize: 5.5,
                            spacing: 5,
                            tint: .white.opacity(0.75),
                            reduceAnimation: reduceMotion
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .frame(height: 24, alignment: .leading)
                        .padding(.bottom, 6)
                    }
                }

                ThinScrubberRow(
                    player: player,
                    showQualityLabel: true,
                    showTotalDuration: player.settings.showTotalDuration
                ) {
                    showAudioPipeline = true
                }

                if player.settings.hideVolumeBar {
                    Spacer(minLength: 10)
                    defaultTransportRow
                    Spacer(minLength: 10)
                } else {
                    defaultTransportRow
                        .padding(.top, 16)
                        .padding(.bottom, 16)

                    ThinVolumeRow()
                        .padding(.bottom, 14)
                }

                playerActionRow
            }
            .padding(.horizontal, 24)
        }
        .padding(.bottom, 12)
    }

    // MARK: - Shared Controls (Android PlayerControls.kt Parity)

    /// Unified understated audio quality label (matches Android `PlaybackQualityLabel`: clean 11.5 pt typography, no bulky pill box).
    private var playbackQualityLabel: some View {
        let badge = player.activeFormat.technicalBadgeText
            ?? player.currentSong?.technicalBadgeText
            ?? "Audio Pipeline"
        return Button {
            showAudioPipeline = true
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "waveform")
                    .font(.system(size: 10, weight: .medium))
                Text(badge)
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
            }
            .foregroundStyle(.white.opacity(0.72))
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Audio quality: \(badge)")
    }

    /// Balanced inward optical 3-slot triad matching Android `PlayerControls.kt` `PlayerActionRow`:
    /// `compactInset = max(0, (width - 88 - 128) / 4)` with `44 pt` targets & `35 × 35 pt` (7 pt radius) active tile.
    private var playerActionRow: some View {
        GeometryReader { geo in
            let compactInset = max(12, (geo.size.width - 88 - 128) / 4)

            HStack(spacing: 0) {
                // Left: Lyrics toggle
                Button {
                    showMusicVideo = false
                    showLyrics.toggle()
                } label: {
                    Image(systemName: showLyrics ? "quote.bubble.fill" : "quote.bubble")
                        .font(.system(size: 21, weight: .medium))
                        .foregroundStyle(showLyrics ? .black : .white.opacity(0.74))
                        .frame(width: 35, height: 35)
                        .background(
                            showLyrics ? Color.white.opacity(0.88) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                        )
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(showLyrics ? "Close Lyrics" : "Open Lyrics")

                Spacer(minLength: 0)

                // Center: AirPlay / Audio Output route picker
                AirPlayRoutePicker()
                    .frame(width: 44, height: 44)
                    .accessibilityLabel("Audio Output")

                Spacer(minLength: 0)

                // Right: Up Next Queue
                Button {
                    showQueue = true
                } label: {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 21, weight: .medium))
                        .foregroundStyle(.white.opacity(0.74))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Up Next Queue")
            }
            .padding(.horizontal, compactInset)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(height: 44)
    }

    /// Exact Android `PlaybackPillFrame`: `52 × 46 pt` hit slot holding a `46 × 38 pt` frosted capsule pill.
    private func playbackPillBody(systemImage: String, tint: Color) -> some View {
        Capsule(style: .continuous)
            .fill(.white.opacity(0.13))
            .frame(width: 46, height: 38)
            .overlay(
                Image(systemName: systemImage)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(tint)
            )
            .frame(width: 52, height: 44)
            .contentShape(Rectangle())
    }

    private func playbackPillButton(
        systemImage: String,
        tint: Color,
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            playbackPillBody(systemImage: systemImage, tint: tint)
        }
        .buttonStyle(ScalePressButtonStyle())
        .accessibilityLabel(accessibilityLabel)
    }

    private func circularControlButton(
        systemImage: String,
        tint: Color,
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Circle()
                .fill(.white.opacity(0.14))
                .frame(width: 34, height: 34)
                .overlay(
                    Image(systemName: systemImage)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(tint)
                )
        }
        .buttonStyle(ScalePressButtonStyle())
        .accessibilityLabel(accessibilityLabel)
    }

    /// Unified More (`⋯`) menu in EXACT Android `SongActionsMenu.kt` order.
    private func moreOptionsMenu<LabelContent: View>(@ViewBuilder label: () -> LabelContent) -> some View {
        Menu {
            if let song = player.currentSong {
                SongActionsMenuItems(
                    song: song,
                    player: player,
                    online: online,
                    fromQueue: false,
                    isNowPlayingContext: true,
                    onSelectSkin: { candidate in
                        withAnimation(reduceMotion ? nil : .snappy) {
                            player.settings.nowPlayingSkin = candidate
                            showLyrics = false
                            showMusicVideo = false
                        }
                    },
                    onToggleVideoMode: {
                        showLyrics = false
                        showMusicVideo.toggle()
                    },
                    isVideoModeActive: showMusicVideo,
                    onOpenEqualizer: { showEqualizer = true },
                    onOpenAudioPipeline: { showAudioPipeline = true },
                    onOpenSongInfo: { showSongInfo = true },
                    onOpenSleepTimer: { showSleepTimer = true },
                    onLyricsOffset: { showLyricsOffsetSheet = true },
                    onCopyDiagnosticLog: { copyPlaybackDiagnosticLog(player: player) }
                )
            } else {
                Button {
                    showEqualizer = true
                } label: {
                    Label("Equalizer", systemImage: "slider.vertical.3")
                }
                Button {
                    showAudioPipeline = true
                } label: {
                    Label("Audio Pipeline", systemImage: "waveform.path.ecg")
                }
            }
        } label: {
            label()
        }
        .accessibilityLabel("More Options")
    }
}

// MARK: - Lyrics Offset Adjustment Sheet

private struct LyricsOffsetSheet: View {
    let store: LyricsStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        NavigationStack {
            VStack(spacing: 20) {
                Text(String(format: "%+.2f s", Double(store.offsetMs) / 1000.0))
                    .font(.system(size: 32, weight: .bold).monospacedDigit())
                    .foregroundStyle(colors.onBackground)

                HStack(spacing: 12) {
                    offsetButton("-0.5s", delta: -500, colors: colors)
                    offsetButton("-0.1s", delta: -100, colors: colors)
                    offsetButton("Reset", delta: nil, colors: colors)
                    offsetButton("+0.1s", delta: 100, colors: colors)
                    offsetButton("+0.5s", delta: 500, colors: colors)
                }

                Text("Adjust timing if synced lyrics appear ahead or behind the audio.")
                    .font(.footnote)
                    .foregroundStyle(colors.onSurfaceVariant)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(colors.background.ignoresSafeArea())
            .navigationTitle("Lyrics Offset")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .tint(colors.primary)
        .presentationDetents([.height(260)])
    }

    private func offsetButton(_ label: String, delta: Int64?, colors: ReChordColors) -> some View {
        Button(label) {
            if let delta {
                store.nudgeOffset(by: delta)
            } else {
                store.resetOffset()
            }
        }
        .font(.system(size: 13, weight: .semibold).monospacedDigit())
        .foregroundStyle(colors.onBackground)
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(colors.surfaceVariant, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .buttonStyle(.plain)
    }
}

// MARK: - ThinSlider Progress Scrubber (Android ThinSlider.kt Parity)

private struct ThinScrubberRow: View {
    let player: ReChordPlayerEngine
    let showQualityLabel: Bool
    let showTotalDuration: Bool
    let onTapQuality: () -> Void

    @State private var isDragging = false
    @State private var dragFraction: Double = 0

    var body: some View {
        let duration = max(0, player.clock.duration)
        let current = isDragging ? (duration * dragFraction) : player.clock.currentTime
        let progress = duration > 0 ? min(1, max(0, current / duration)) : 0
        let remaining = max(0, duration - current)

        VStack(spacing: 6) {
            GeometryReader { geo in
                let trackHeight: CGFloat = isDragging ? 10 : 6
                ZStack(alignment: .leading) {
                    Capsule(style: .continuous)
                        .fill(.white.opacity(0.22))
                        .frame(height: trackHeight)

                    Capsule(style: .continuous)
                        .fill(.white.opacity(isDragging ? 1.0 : 0.86))
                        .frame(width: max(trackHeight, geo.size.width * progress), height: trackHeight)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard duration > 0 else { return }
                            isDragging = true
                            dragFraction = min(1, max(0, Double(value.location.x / max(1, geo.size.width))))
                        }
                        .onEnded { value in
                            guard duration > 0 else {
                                isDragging = false
                                return
                            }
                            let frac = min(1, max(0, Double(value.location.x / max(1, geo.size.width))))
                            isDragging = false
                            player.seek(to: duration * frac)
                        }
                )
                .animation(.easeOut(duration: 0.14), value: isDragging)
            }
            .frame(height: 22)

            HStack(alignment: .center) {
                Text(Self.formatTime(current))
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.58))

                Spacer()

                if showQualityLabel {
                    Button(action: onTapQuality) {
                        HStack(spacing: 4) {
                            Image(systemName: "waveform")
                                .font(.system(size: 9.5, weight: .medium))
                            Text(player.activeFormat.technicalBadgeText ?? player.currentSong?.technicalBadgeText ?? "Audio Pipeline")
                                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                        }
                        .foregroundStyle(.white.opacity(0.72))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Spacer()
                }

                Text(showTotalDuration ? Self.formatTime(duration) : "-\(Self.formatTime(remaining))")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.58))
            }
        }
    }

    private static func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded(.down))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - Interactive Draggable Volume Row (Android PlayerControls.kt VolumeRow Parity)

private struct ThinVolumeRow: View {
    @State private var volume: Double = Self.readSystemVolume()
    @State private var isDragging = false

    private static func readSystemVolume() -> Double {
        #if os(iOS)
        Double(AVAudioSession.sharedInstance().outputVolume)
        #else
        0.75
        #endif
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "speaker.fill")
                .font(.system(size: 13))
                .foregroundStyle(.white.opacity(0.58))

            GeometryReader { geo in
                let trackHeight: CGFloat = isDragging ? 10 : 6
                ZStack(alignment: .leading) {
                    Capsule(style: .continuous)
                        .fill(.white.opacity(0.20))
                        .frame(height: trackHeight)
                    Capsule(style: .continuous)
                        .fill(.white.opacity(isDragging ? 0.96 : 0.78))
                        .frame(width: max(trackHeight, geo.size.width * min(1, max(0, volume))), height: trackHeight)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            isDragging = true
                            let next = min(1, max(0, Double(value.location.x / max(1, geo.size.width))))
                            volume = next
                            SystemVolumeBridge.shared.setVolume(Float(next))
                        }
                        .onEnded { value in
                            let next = min(1, max(0, Double(value.location.x / max(1, geo.size.width))))
                            volume = next
                            SystemVolumeBridge.shared.setVolume(Float(next))
                            isDragging = false
                        }
                )
                .animation(.easeOut(duration: 0.14), value: isDragging)
            }
            .frame(height: 22)

            Image(systemName: "speaker.wave.3.fill")
                .font(.system(size: 13))
                .foregroundStyle(.white.opacity(0.58))
        }
        .background {
            #if os(iOS)
            HiddenSystemVolumeHost()
                .frame(width: 1, height: 1)
                .opacity(0.001)
                .allowsHitTesting(false)
            #endif
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("AVSystemController_SystemVolumeDidChangeNotification"))) { _ in
            if !isDragging {
                volume = Self.readSystemVolume()
            }
        }
    }
}

#if os(iOS)
private struct HiddenSystemVolumeHost: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        SystemVolumeBridge.shared.volumeView
    }

    func updateUIView(_ uiView: MPVolumeView, context: Context) {}
}
#endif

/// Lightweight main-actor bridge updating iOS system output volume cleanly via a mounted hidden `MPVolumeView` slider.
@MainActor
private final class SystemVolumeBridge {
    static let shared = SystemVolumeBridge()

    #if os(iOS)
    fileprivate lazy var volumeView: MPVolumeView = {
        let view = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        view.alpha = 0.001
        return view
    }()
    #endif

    func setVolume(_ value: Float) {
        #if os(iOS)
        let clamped = min(1, max(0, value))
        if let slider = volumeView.subviews.first(where: { $0 is UISlider }) as? UISlider {
            slider.value = clamped
            slider.sendActions(for: .valueChanged)
        }
        #endif
    }
}

// MARK: - Live Lyric Previews (Default, Vinyl/Tape Deck, and Poster Mid-Stage)

/// Single/two-line live lyric preview displayed on Default (above scrubber) and Vinyl / Tape Deck (below Artist).
private struct InlineLiveLyricLine: View {
    let clock: PlaybackClock
    let lyrics: LyricsResult
    let offsetMs: Int64
    let fontSize: CGFloat
    let lineLimit: Int

    var body: some View {
        let posMs = Int64((clock.currentTime * 1_000.0).rounded())
        if let idx = lyrics.activeLineIndex(at: posMs, offsetMs: offsetMs),
           idx < lyrics.lines.count {
            let line = lyrics.lines[idx]
            if !line.isGap && !line.text.isEmpty {
                Text(line.text)
                    .font(.system(size: fontSize, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.84))
                    .lineLimit(lineLimit)
                    .transition(.opacity)
            }
        }
    }
}

/// Expressive two-line mid-stage live lyrics displayed directly beneath Poster's curved artwork rim.
private struct PosterMidStageLyrics: View {
    let clock: PlaybackClock
    let lyrics: LyricsResult
    let offsetMs: Int64

    var body: some View {
        let posMs = Int64((clock.currentTime * 1_000.0).rounded())
        let activeIdx = lyrics.activeLineIndex(at: posMs, offsetMs: offsetMs)
        let activeLine = activeIdx.flatMap { $0 < lyrics.lines.count ? lyrics.lines[$0] : nil }
        let nextLine: LyricLine? = {
            guard let activeIdx else { return nil }
            for idx in (activeIdx + 1)..<lyrics.lines.count {
                let candidate = lyrics.lines[idx]
                if !candidate.isGap && !candidate.text.isEmpty {
                    return candidate
                }
            }
            return nil
        }()

        VStack(alignment: .leading, spacing: 6) {
            if let activeLine, !activeLine.isGap && !activeLine.text.isEmpty {
                Text(activeLine.text)
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(.white.opacity(0.94))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            if let nextLine {
                Text(nextLine.text)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white.opacity(0.46))
                    .lineLimit(1)
                    .multilineTextAlignment(.leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .transition(.opacity)
    }
}

// MARK: - Button Styles

private struct TransportPressButtonStyle: ButtonStyle {
    var circleSize: CGFloat = 60

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                Circle()
                    .fill(.white.opacity(configuration.isPressed ? 0.18 : 0.0))
                    .frame(width: circleSize, height: circleSize)
            )
            .scaleEffect(configuration.isPressed ? 0.90 : 1.0)
            .animation(.spring(response: 0.22, dampingFraction: 0.68), value: configuration.isPressed)
    }
}

private struct ScalePressButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.86 : 1.0)
            .opacity(configuration.isPressed ? 0.74 : 1.0)
            .animation(.spring(response: 0.22, dampingFraction: 0.65), value: configuration.isPressed)
    }
}
