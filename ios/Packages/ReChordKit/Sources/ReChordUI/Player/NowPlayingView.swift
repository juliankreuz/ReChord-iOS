// ReChordUI — Now Playing screen (Android NowPlayingScreen.kt, PlayerControls.kt,
// AlternateNowPlaying.kt, SongActionsMenu.kt & NowPlayingLayoutPicker.kt parity).
// Supports Default, Vinyl, Poster, Tape Deck (portrait & landscape), inline Queue pane with
// animated 3-mode Shuffle/Repeat/Autoplay capsule, Synced Lyrics, Music Video, floating glass
// context menu, and visual Now Playing layout picker.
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

private struct RelatedBrowseRequest: Identifiable {
    let id = UUID()
    let title: String
    let query: String
}

private struct SharePayload: Identifiable {
    let id = UUID()
    let text: String
}

private struct NowPlayingFolderRequest: Identifiable {
    let id = UUID()
    let folderURL: URL
}

public struct NowPlayingView: View {
    public let player: ReChordPlayerEngine
    public let online: OnlineMusicStore?
    public let listenTogether: ListenTogetherStore?
    public let library: LocalLibraryStore?
    public let remoteLibraries: RemoteLibraryStore?
    public let sheetController: NowPlayingSheetController?
    public let onDismiss: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.rechordReduceDynamicBlur) private var envReduceDynamicBlur
    @Environment(\.rechordSystemColorScheme) private var systemColorScheme
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.nowPlayingSheetSafeAreaInsets) private var sheetSafeAreaInsets

    @State private var showAudioOutput = false
    @State private var showAudioPipeline = false
    @State private var showListenTogether = false
    @State private var showEqualizer = false
    @State private var showQueue = false
    @State private var showLyrics = false
    @State private var showMusicVideo = false
    @State private var isVideoReady = false
    @State private var showSleepTimer = false
    @State private var showSongInfo = false
    @State private var showLyricsOffsetSheet = false
    @State private var showLayoutPicker = false
    @State private var showContextMenu = false
    @State private var showAutoMixOverview = false
    @State private var editingTagSong: Song?
    @State private var playlistPickerSong: Song?
    @State private var webdavUploadSong: Song?
    @State private var changeArtworkSong: Song?
    @State private var openFolderRequest: NowPlayingFolderRequest?
    @State private var pendingDeleteSong: Song?
    @State private var actionErrorMessage: String?
    @State private var artworkReloadNonce: UInt64 = 0
    @State private var relatedBrowse: RelatedBrowseRequest?
    @State private var sharePayload: SharePayload?
    @State private var infoSongOverride: Song?

    @State private var lyricsStore = LyricsStore()
    @State private var tintSample: ArtworkTintSample = .neutral
    @State private var defaultArtLoaded = false
    @State private var defaultArtAspect: Double = 1.0
    @State private var sheetGestureState = NowPlayingSheetGestureState()
    @GestureState private var isHandleDragAlive = false
    @GestureState private var isBodyDragAlive = false
    @State private var fallbackDismissOffset: CGFloat = 0
    @State private var defaultSwipeState = TrackSwipeState()
    @State private var prevNudge: CGFloat = 0
    @State private var nextNudge: CGFloat = 0
    @State private var heartPopScale: CGFloat = 1.0
    @State private var skipNudgeTask: Task<Void, Never>?
    @State private var heartPopTask: Task<Void, Never>?
    @State private var alternatePortraitCreditsTopY: CGFloat? = nil
    @State private var vinylSkipDirection: Int = 0
    @State private var vinylSkipNonce: UInt64 = 0

    public init(
        player: ReChordPlayerEngine,
        online: OnlineMusicStore? = nil,
        listenTogether: ListenTogetherStore? = nil,
        library: LocalLibraryStore? = nil,
        remoteLibraries: RemoteLibraryStore? = nil,
        sheetController: NowPlayingSheetController? = nil,
        onDismiss: (() -> Void)? = nil
    ) {
        self.player = player
        self.online = online
        self.listenTogether = listenTogether
        self.library = library
        self.remoteLibraries = remoteLibraries
        self.sheetController = sheetController
        self.onDismiss = onDismiss
    }

    private var skin: NowPlayingSkin {
        player.settings.nowPlayingSkin
    }

    private var reduceMotion: Bool {
        systemReduceMotion || player.settings.reduceAnimation || player.settings.highPerformanceMode
    }

    private var reduceBlur: Bool {
        envReduceDynamicBlur || player.settings.reduceDynamicBlur || player.settings.highPerformanceMode
    }

    private var isLiked: Bool {
        player.settings.isLiked(player.currentSong)
    }

    private var hapticsEnabled: Bool {
        player.settings.hapticFeedback
    }

    private var shouldRunSpectrum: Bool {
        let posterNeeds = skin == .poster && player.settings.posterVisualizer
        let speakerNeeds = skin == .speaker && player.settings.speakerMoveWithMusic && !reduceMotion
        return (posterNeeds || speakerNeeds) && !showLyrics && !showMusicVideo && !showQueue
    }

    private var canShowAnimatedCoverArt: Bool {
        player.settings.appMode != .localOnly
            && player.settings.animatedCoverArt
            && !reduceMotion
            && !showLyrics
            && !showQueue
            && !showMusicVideo
    }

    private var isCanvasPausedForTransition: Bool {
        sheetController?.isDockFlightVisible == true
            || sheetController?.isClosing == true
            || sheetController?.isDragging == true
    }

    private var playbackOriginText: String? {
        guard !player.settings.hideSongStatus, let song = player.currentSong else { return nil }
        let addonName = (player.activeStreamSourceKind == .addon || player.activeStreamSourceKind == .qobuz)
            ? player.activeStreamSourceName
            : nil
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
        case .qobuz: return "Playing from Qobuz"
        case .webdav: return "Playing from WebDAV"
        case .jellyfin: return "Playing from Jellyfin"
        case .smb: return "Playing from SMB"
        }
    }

    public var body: some View {
        ZStack(alignment: .top) {
            Color.clear
                .background {
                    // Bleed beyond all safe-area edges so translating the sheet downward via `.offset(y:)`
                    // never shrinks SwiftUI's `.ignoresSafeArea()` backdrop away from the rounded top edge.
                    backdropLayer
                        .ignoresSafeArea()
                        .padding(sheetController != nil ? -120 : 0)
                }
                .allowsHitTesting(false)

            if showLyrics {
                lyricsModeLayout
                    .transition(.opacity)
            } else if showQueue {
                inlineQueueModeLayout
                    .transition(.opacity)
            } else if showMusicVideo {
                musicVideoLayout
                    .transition(.opacity)
            } else if skin == .default {
                defaultSkinLayout
            } else {
                alternateSkinLayout
            }

            // ReChord top drag handle (36 × 4.5 pt continuous capsule matching Android PlayerChrome.kt)
            NowPlayingTopDragHandle(
                sheetController: sheetController,
                sheetGestureState: sheetGestureState,
                fallbackDismissOffset: fallbackDismissOffset,
                reduceMotion: reduceMotion,
                isBlocked: hasBlockingOverlay,
                onDismissTap: { dismissPlayer() },
                dragGesture: handleSheetDragGesture
            )

            // Floating 256pt IosMenu glass context menu (exact Android SongActionsMenu.kt order)
            if showContextMenu {
                NowPlayingContextMenuOverlay(
                    song: player.currentSong,
                    player: player,
                    online: online,
                    isVideoModeActive: showMusicVideo,
                    lyricsOffsetMs: lyricsStore.offsetMs,
                    reduceMotion: reduceMotion,
                    reduceDynamicBlur: reduceBlur,
                    callbacks: menuCallbacks,
                    onDismiss: { showContextMenu = false }
                )
                .zIndex(100)
            }

            // Audio Output frosted bottom drawer (Android AudioOutputSheet.kt parity)
            if showAudioOutput {
                AudioOutputDrawerOverlay(
                    player: player,
                    listenTogether: listenTogether,
                    reduceMotion: reduceMotion,
                    reduceDynamicBlur: reduceBlur,
                    onOpenListenTogether: listenTogether != nil ? { showListenTogether = true } : nil,
                    onOpenAudioPipeline: { showAudioPipeline = true },
                    onDismiss: { showAudioOutput = false }
                )
                .zIndex(105)
            }

            // Centered frosted Audio Pipeline pop-up card (Android AudioPipelineDialog.kt parity)
            if showAudioPipeline {
                AudioPipelinePopupOverlay(
                    player: player,
                    reduceMotion: reduceMotion,
                    reduceDynamicBlur: reduceBlur,
                    onDismiss: { showAudioPipeline = false }
                )
                .zIndex(110)
            }
        }
        .environment(\.nowPlayingSheetGestureState, sheetGestureState)
        .contentShape(Rectangle())
        .offset(y: sheetController == nil ? max(0, fallbackDismissOffset) : 0)
        .simultaneousGesture(
            bodySheetDragGesture,
            isEnabled: !showLyrics && !showQueue && !hasBlockingOverlay
        )
        .onChange(of: isHandleDragAlive) { _, _ in
            settleInterruptedSheetDragIfNeeded()
        }
        .onChange(of: isBodyDragAlive) { _, _ in
            settleInterruptedSheetDragIfNeeded()
        }
        .environment(\.colorScheme, .dark)
        .modifier(StandaloneDarkSchemeModifier(enabled: sheetController == nil))
        #if os(iOS)
        .modifier(
            StandaloneStatusBarHiddenModifier(
                enabled: sheetController == nil,
                hidden: player.settings.hideStatusBarInPlayer
            )
        )
        #endif
        .animation(reduceMotion ? nil : .snappy(duration: 0.26), value: showLyrics)
        .animation(reduceMotion ? nil : .snappy(duration: 0.26), value: showQueue)
        .animation(reduceMotion ? nil : .snappy(duration: 0.26), value: showMusicVideo)
        .task(id: backdropTintTaskKey) {
            lyricsStore.isLocalOnlyMode = (player.settings.appMode == .localOnly)
            lyricsStore.syncGlobalOffset(ms: player.settings.globalLyricsOffsetMs)
            lyricsStore.setAutoRomanize(
                player.settings.autoRomanizeLyrics,
                targetLanguageTag: effectiveLyricsLanguageTag
            )
            if player.settings.syncedLyricsEnabled {
                lyricsStore.loadIfNeeded(for: player.currentSong)
            }
            if let song = player.currentSong,
               song.isVideo,
               !player.settings.preferAudioOnly,
               !player.isInListenTogetherParty {
                showMusicVideo = true
            } else if !player.hasActiveVideoTrack {
                showMusicVideo = false
                isVideoReady = false
            }
            player.setVideoDisplayActive(showMusicVideo && !showLyrics && !showQueue)
            player.setSpectrumActive(shouldRunSpectrum)
            await updateBackdropTint(for: player.currentSong)
            if let nextTrack = player.queue.nextSong {
                await ArtworkCache.shared.prefetch(
                    forAudioURL: nextTrack.localURL,
                    remoteURL: nextTrack.thumbnailURL,
                    maxPixelSize: 1024
                )
            }
            if let prevTrack = player.queue.previousSong {
                await ArtworkCache.shared.prefetch(
                    forAudioURL: prevTrack.localURL,
                    remoteURL: prevTrack.thumbnailURL,
                    maxPixelSize: 1024
                )
            }
        }
        .onChange(of: shouldRunSpectrum) { _, active in
            player.setSpectrumActive(active)
        }
        .onChange(of: player.settings.appMode) { _, mode in
            lyricsStore.isLocalOnlyMode = (mode == .localOnly)
            if player.settings.syncedLyricsEnabled, let song = player.currentSong {
                lyricsStore.reload(for: song)
            }
        }
        .onChange(of: player.settings.syncedLyricsEnabled) { _, enabled in
            lyricsStore.isLocalOnlyMode = (player.settings.appMode == .localOnly)
            if enabled {
                lyricsStore.loadIfNeeded(for: player.currentSong)
            }
        }
        .onChange(of: player.settings.autoRomanizeLyrics) { _, enabled in
            lyricsStore.setAutoRomanize(enabled, targetLanguageTag: effectiveLyricsLanguageTag)
        }
        .onChange(of: player.settings.globalLyricsOffsetMs) { _, ms in
            lyricsStore.syncGlobalOffset(ms: ms)
        }
        .onChange(of: player.hasActiveVideoTrack) { _, hasVideo in
            if !hasVideo && showMusicVideo {
                showMusicVideo = false
                isVideoReady = false
            }
        }
        .onChange(of: showMusicVideo) { _, visible in
            if !visible { isVideoReady = false }
            player.setVideoDisplayActive(visible && !showLyrics && !showQueue)
        }
        .onChange(of: showLyrics) { _, open in
            if open { showQueue = false }
            player.setVideoDisplayActive(showMusicVideo && !open && !showQueue)
        }
        .onChange(of: showQueue) { _, open in
            if open { showLyrics = false }
            player.setVideoDisplayActive(showMusicVideo && !showLyrics && !open)
        }
        .onChange(of: skin) { _, newSkin in
            if newSkin == .default {
                PlayerOrientationController.shared.reset()
            }
        }
        .onDisappear {
            sheetGestureState.resetAll()
            player.setVideoDisplayActive(false)
            player.setSpectrumActive(false)
            PlayerOrientationController.shared.reset()
        }
        .sheet(isPresented: $showLayoutPicker) {
            NowPlayingLayoutPickerView(
                player: player,
                tintSample: tintSample,
                openedFromSettings: false
            ) { chosen in
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.26)) {
                    player.settings.nowPlayingSkin = chosen
                    showLyrics = false
                    showQueue = false
                    showMusicVideo = false
                }
            }
            .environment(\.rechordThemePreference, player.settings.preferredTheme)
            .environment(\.rechordReduceDynamicBlur, reduceBlur)
            .preferredColorScheme(player.settings.preferredTheme.resolvedColorScheme(systemFallback: systemColorScheme))
        }
        .sheet(isPresented: $showListenTogether) {
            if let listenTogether {
                NavigationStack {
                    ListenTogetherView(
                        store: listenTogether,
                        player: player,
                        avatarURL: online?.activeAvatarURL,
                        defaultDisplayName: online?.activeAccountDisplayName
                    )
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(ReChordL10n.string("done", fallback: "Done")) {
                                showListenTogether = false
                            }
                        }
                    }
                    .rechordInteractiveBackNavigation()
                }
                .environment(\.rechordThemePreference, player.settings.preferredTheme)
                .environment(\.rechordReduceDynamicBlur, reduceBlur)
                .preferredColorScheme(player.settings.preferredTheme.resolvedColorScheme(systemFallback: systemColorScheme))
                .presentationDragIndicator(.visible)
            }
        }
        .sheet(isPresented: $showEqualizer) {
            EqualizerSheet(player: player)
                .environment(\.rechordThemePreference, player.settings.preferredTheme)
                .environment(\.rechordReduceDynamicBlur, reduceBlur)
                .preferredColorScheme(player.settings.preferredTheme.resolvedColorScheme(systemFallback: systemColorScheme))
        }
        .sheet(isPresented: $showSleepTimer) {
            SleepTimerSheet(player: player)
                .environment(\.rechordThemePreference, player.settings.preferredTheme)
                .environment(\.rechordReduceDynamicBlur, reduceBlur)
                .preferredColorScheme(player.settings.preferredTheme.resolvedColorScheme(systemFallback: systemColorScheme))
        }
        .sheet(isPresented: $showSongInfo) {
            if let song = infoSongOverride ?? player.currentSong {
                SongInfoSheet(song: song, activeFormat: player.activeFormat)
                    .environment(\.rechordThemePreference, player.settings.preferredTheme)
                    .environment(\.rechordReduceDynamicBlur, reduceBlur)
                    .preferredColorScheme(player.settings.preferredTheme.resolvedColorScheme(systemFallback: systemColorScheme))
            }
        }
        .sheet(isPresented: $showLyricsOffsetSheet) {
            LyricsOffsetSheet(store: lyricsStore, settings: player.settings)
                .environment(\.rechordThemePreference, player.settings.preferredTheme)
                .environment(\.rechordReduceDynamicBlur, reduceBlur)
                .preferredColorScheme(player.settings.preferredTheme.resolvedColorScheme(systemFallback: systemColorScheme))
        }
        .sheet(isPresented: $showAutoMixOverview) {
            AutoMixOverviewSheet(player: player)
                .environment(\.rechordThemePreference, player.settings.preferredTheme)
                .environment(\.rechordReduceDynamicBlur, reduceBlur)
                .preferredColorScheme(player.settings.preferredTheme.resolvedColorScheme(systemFallback: systemColorScheme))
        }
        .sheet(item: $editingTagSong) { song in
            if AudioTagEditor.canEditTags(for: song) {
                TagEditorSheet(song: song, library: library) {
                    artworkReloadNonce &+= 1
                }
                .environment(\.rechordThemePreference, player.settings.preferredTheme)
                .environment(\.rechordReduceDynamicBlur, reduceBlur)
                .preferredColorScheme(player.settings.preferredTheme.resolvedColorScheme(systemFallback: systemColorScheme))
            }
        }
        .sheet(item: $playlistPickerSong) { song in
            if let online {
                PlaylistPickerSheet(songs: [song], online: online)
                    .environment(\.rechordThemePreference, player.settings.preferredTheme)
                    .environment(\.rechordReduceDynamicBlur, reduceBlur)
                    .preferredColorScheme(player.settings.preferredTheme.resolvedColorScheme(systemFallback: systemColorScheme))
            }
        }
        .sheet(item: $webdavUploadSong) { song in
            if let remoteLibraries {
                WebDAVUploadSheet(song: song, library: library, remoteLibraries: remoteLibraries)
                    .environment(\.rechordThemePreference, player.settings.preferredTheme)
                    .environment(\.rechordReduceDynamicBlur, reduceBlur)
                    .preferredColorScheme(player.settings.preferredTheme.resolvedColorScheme(systemFallback: systemColorScheme))
            }
        }
        .sheet(item: $changeArtworkSong) { song in
            if AudioTagEditor.canEditTags(for: song) {
                SquareCropSheet(
                    playlistTitle: song.title,
                    navigationTitle: ReChordL10n.string("change_artwork", fallback: "Change artwork")
                ) { jpegData in
                    try await saveEmbeddedArtwork(jpegData, for: song)
                }
                .environment(\.rechordThemePreference, player.settings.preferredTheme)
                .environment(\.rechordReduceDynamicBlur, reduceBlur)
                .preferredColorScheme(player.settings.preferredTheme.resolvedColorScheme(systemFallback: systemColorScheme))
            }
        }
        .sheet(item: $openFolderRequest) { request in
            if let library {
                LocalFolderTracksSheet(folderURL: request.folderURL, library: library, player: player)
                    .environment(\.rechordThemePreference, player.settings.preferredTheme)
                    .environment(\.rechordReduceDynamicBlur, reduceBlur)
                    .preferredColorScheme(player.settings.preferredTheme.resolvedColorScheme(systemFallback: systemColorScheme))
            }
        }
        .confirmationDialog(
            ReChordL10n.string("local_delete_from_device", fallback: "Delete from device"),
            isPresented: Binding(
                get: { pendingDeleteSong != nil },
                set: { if !$0 { pendingDeleteSong = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let song = pendingDeleteSong, let library, !song.isCueSplitTrack {
                Button(ReChordL10n.string("local_delete_from_device", fallback: "Delete from device"), role: .destructive) {
                    let target = song
                    pendingDeleteSong = nil
                    Task { @MainActor in
                        do {
                            try await library.deleteSongFromDevice(target)
                            player.removeSongsFromQueue(matching: target)
                        } catch {
                            actionErrorMessage = error.localizedDescription
                        }
                    }
                }
            }
            Button(ReChordL10n.string("cancel", fallback: "Cancel"), role: .cancel) {
                pendingDeleteSong = nil
            }
        } message: {
            Text(ReChordL10n.string(
                "delete_from_device_confirm_message",
                fallback: "Permanently move this audio file to Trash and remove it from your library?"
            ))
        }
        .environment(\.rechordArtworkReloadNonce, artworkReloadNonce)
        .alert(
            ReChordL10n.string("error", fallback: "Error"),
            isPresented: Binding(
                get: { actionErrorMessage != nil },
                set: { if !$0 { actionErrorMessage = nil } }
            )
        ) {
            Button(ReChordL10n.string("ok", fallback: "OK"), role: .cancel) {}
        } message: {
            Text(actionErrorMessage ?? "")
        }
        .sheet(item: $relatedBrowse) { request in
            NowPlayingRelatedTracksSheet(
                title: request.title,
                query: request.query,
                player: player,
                online: online
            )
            .environment(\.rechordThemePreference, player.settings.preferredTheme)
            .environment(\.rechordReduceDynamicBlur, reduceBlur)
            .preferredColorScheme(player.settings.preferredTheme.resolvedColorScheme(systemFallback: systemColorScheme))
        }
        #if os(iOS)
        .sheet(item: $sharePayload) { payload in
            ActivityShareSheet(text: payload.text)
                .presentationDetents([.medium, .large])
                .preferredColorScheme(player.settings.preferredTheme.resolvedColorScheme(systemFallback: systemColorScheme))
        }
        #endif
    }

    private func saveEmbeddedArtwork(_ jpegData: Data, for song: Song) async throws {
        guard AudioTagEditor.canEditTags(for: song), let url = song.localURL else {
            throw AudioTagEditorError.cueSplitTrackUnsupported
        }
        if let library {
            try await library.withFolderAccess(for: url) {
                try await AudioTagEditor.writeArtwork(jpegData, to: url, for: song)
            }
        } else {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            try await AudioTagEditor.writeArtwork(jpegData, to: url, for: song)
        }
        await ArtworkCache.shared.invalidate(forAudioURL: url)
        artworkReloadNonce &+= 1
    }

    private var menuCallbacks: NowPlayingMenuCallbacks {
        let song = player.currentSong
        let isLocalTrack = song?.localURL != nil
        let isOnlineCatalogTrack = song.map {
            !$0.videoId.isEmpty && ($0.isYouTubeTrack || $0.sourceKind == .jiosaavn || $0.sourceKind == .addon)
        } ?? false
        let hasWebDAVServer = remoteLibraries?.servers.contains(where: { $0.kind == .webdav && $0.enabled }) == true
        let canEditLocal = song.map(AudioTagEditor.canEditTags(for:)) == true
        let canDeleteLocal = library != nil && isLocalTrack && song?.isCueSplitTrack == false

        return NowPlayingMenuCallbacks(
            onOpenLayoutPicker: { showLayoutPicker = true },
            onToggleVideoMode: {
                showLyrics = false
                showQueue = false
                showMusicVideo.toggle()
            },
            onOpenEqualizer: { showEqualizer = true },
            onOpenAudioPipeline: { showAudioPipeline = true },
            onAddToPlaylist: (online != nil && isOnlineCatalogTrack && player.settings.appMode != .localOnly)
                ? { if let song { playlistPickerSong = song } }
                : nil,
            onUploadToWebDAV: (hasWebDAVServer && isLocalTrack && song?.isCueSplitTrack == false)
                ? { if let song { webdavUploadSong = song } }
                : nil,
            onEditTags: canEditLocal ? { if let song { editingTagSong = song } } : nil,
            onChangeArtwork: canEditLocal ? { if let song { changeArtworkSong = song } } : nil,
            onRemoveFromLibrary: (library != nil && isLocalTrack) ? {
                if let song, let library {
                    library.removeSongFromLibrary(song)
                    player.removeSongsFromQueue(matching: song)
                }
            } : nil,
            onDeleteFromDevice: canDeleteLocal ? { if let song { pendingDeleteSong = song } } : nil,
            onOpenAlbum: {
                guard let album = song?.albumName, !album.isEmpty else { return nil }
                return {
                    relatedBrowse = RelatedBrowseRequest(title: album, query: "\(song?.artist ?? "") \(album)")
                }
            }(),
            onOpenArtist: {
                guard let artist = song?.artist, !artist.isEmpty else { return nil }
                return {
                    relatedBrowse = RelatedBrowseRequest(title: artist, query: artist)
                }
            }(),
            onOpenFolder: (library != nil && isLocalTrack) ? {
                if let folderURL = song?.localURL?.deletingLastPathComponent() {
                    openFolderRequest = NowPlayingFolderRequest(folderURL: folderURL)
                }
            } : nil,
            onOpenSongInfo: {
                infoSongOverride = nil
                showSongInfo = true
            },
            onOpenAutoMixOverview: { showAutoMixOverview = true },
            onOpenLyricsOffset: { showLyricsOffsetSheet = true },
            onCopyLog: { copyPlaybackDiagnosticLog(player: player) },
            onShare: { text in
                #if os(iOS)
                sharePayload = SharePayload(text: text)
                #endif
            },
            onMediaModeConverted: { nowVideo in
                showLyrics = false
                showQueue = false
                showMusicVideo = nowVideo
            }
        )
    }

    // MARK: - Dynamic Artwork-Driven Backdrop & Lyrics Accent (Android MeshGradient.kt + ArtworkPalette.kt Parity)

    private var backdropTintTaskKey: String {
        let song = player.currentSong
        return "\(song?.videoId ?? "")|\(song?.localURL?.absoluteString ?? "")|\(song?.thumbnailURL?.absoluteString ?? "")|\(player.settings.dynamicArtworkTint)|\(artworkReloadNonce)"
    }

    private var dynamicLyricAccent: Color {
        player.settings.dynamicArtworkTint ? tintSample.lyricAccent : .white
    }

    private var backdropLayer: some View {
        let effectiveTint = player.settings.dynamicArtworkTint ? tintSample : .neutral
        return DynamicMeshBackdropView(
            tint: effectiveTint,
            reduceBlur: reduceBlur
        )
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.45), value: effectiveTint)
    }

    private func updateBackdropTint(for song: Song?) async {
        guard player.settings.dynamicArtworkTint,
              let song,
              song.localURL != nil || song.thumbnailURL != nil else {
            if !Task.isCancelled {
                tintSample = .neutral
            }
            return
        }
        // Hold the previous song's palette while the new artwork decodes (zero neutral flash between skips).
        let key = "v3:\(song.localURL?.absoluteString ?? song.thumbnailURL?.absoluteString ?? song.videoId)"
        if let cgImage = await ArtworkCache.shared.thumbnail(
            forAudioURL: song.localURL,
            remoteURL: song.thumbnailURL,
            maxPixelSize: 160
        ) {
            let sample = await ArtworkCache.shared.tintSample(forKey: key, image: cgImage)
            if !Task.isCancelled {
                tintSample = sample
            }
        } else if !Task.isCancelled {
            tintSample = .neutral
        }
    }

    // MARK: - Interactive Sheet Drag Arbitration (Android PlayerSheetMotion Parity)

    private var hasBlockingOverlay: Bool {
        showContextMenu || showAudioOutput || showAudioPipeline
            || showLayoutPicker || showListenTogether || showEqualizer
            || showSleepTimer || showSongInfo || showLyricsOffsetSheet
            || showAutoMixOverview || editingTagSong != nil
            || playlistPickerSong != nil || webdavUploadSong != nil
            || changeArtworkSong != nil || openFolderRequest != nil
            || pendingDeleteSong != nil || actionErrorMessage != nil
            || relatedBrowse != nil || sharePayload != nil
    }

    private var currentSheetOffsetY: CGFloat {
        sheetController?.offsetY ?? fallbackDismissOffset
    }

    private func dismissPlayer(velocityY: CGFloat = 0) {
        if let sheetController {
            sheetController.close(
                animated: !reduceMotion,
                velocityY: velocityY,
                reduceMotion: reduceMotion
            )
        } else if let onDismiss {
            onDismiss()
        } else {
            dismiss()
        }
    }

    private var handleSheetDragGesture: some Gesture {
        DragGesture(
            minimumDistance: CGFloat(NowPlayingSheetMotionMath.handleTouchSlop),
            coordinateSpace: .global
        )
        .updating($isHandleDragAlive) { _, alive, _ in
            alive = true
        }
        .onChanged { value in
            handleSheetDragChanged(value, startedOnHandle: true)
        }
        .onEnded { value in
            handleSheetDragEnded(value, startedOnHandle: true)
        }
    }

    private var bodySheetDragGesture: some Gesture {
        DragGesture(
            minimumDistance: CGFloat(NowPlayingSheetMotionMath.bodyTouchSlop),
            coordinateSpace: .global
        )
        .updating($isBodyDragAlive) { _, alive, _ in
            alive = true
        }
        .onChanged { value in
            handleSheetDragChanged(value, startedOnHandle: false)
        }
        .onEnded { value in
            handleSheetDragEnded(value, startedOnHandle: false)
        }
    }

    private func handleSheetDragChanged(_ value: DragGesture.Value, startedOnHandle: Bool) {
        guard !hasBlockingOverlay else { return }

        if !startedOnHandle {
            // Handle drag owns the gesture if started on the pill or compact header.
            if sheetGestureState.activeDragStartedOnHandle || isHandleDragAlive { return }
            // Lyrics and Queue panes scroll vertically inside their bodies; only the top handle
            // and compact header drag down to minimize when those panes are active.
            if showLyrics || showQueue { return }
        }

        if sheetGestureState.activeDragAxis == .undecided {
            if !startedOnHandle && sheetGestureState.hasActiveChildGesture {
                sheetGestureState.activeDragAxis = .rejected
                sheetGestureState.activeDragStartedOnHandle = false
                return
            }

            let resolved = NowPlayingSheetMotionMath.resolveDragAxis(
                dx: Double(value.translation.width),
                dy: Double(value.translation.height),
                startedOnHandle: startedOnHandle
            )
            guard resolved != .undecided else { return }

            sheetGestureState.activeDragAxis = resolved
            sheetGestureState.activeDragStartedOnHandle = startedOnHandle

            if resolved == .dismiss {
                let slop = CGFloat(
                    startedOnHandle
                        ? NowPlayingSheetMotionMath.handleTouchSlop
                        : NowPlayingSheetMotionMath.bodyTouchSlop
                )
                sheetController?.beginDrag()
                sheetGestureState.dragOriginOffsetY = currentSheetOffsetY
                sheetGestureState.dragStartTranslationY = min(value.translation.height, slop)
                sheetGestureState.isSheetDragging = true
            } else {
                return
            }
        }

        guard sheetGestureState.activeDragAxis == .dismiss,
              sheetGestureState.activeDragStartedOnHandle == startedOnHandle else {
            return
        }

        let deltaY = value.translation.height - sheetGestureState.dragStartTranslationY
        let nextOffset = max(0, sheetGestureState.dragOriginOffsetY + deltaY)
        sheetGestureState.lastDragOffsetY = nextOffset

        if let sheetController {
            sheetController.updateDrag(offset: nextOffset)
        } else {
            fallbackDismissOffset = nextOffset
        }
    }

    private func handleSheetDragEnded(_ value: DragGesture.Value, startedOnHandle: Bool) {
        guard sheetGestureState.activeDragStartedOnHandle == startedOnHandle
                || sheetGestureState.activeDragAxis == .undecided else {
            return
        }

        let wasDismissing = (sheetGestureState.activeDragAxis == .dismiss)
        let origin = sheetGestureState.dragOriginOffsetY
        let startTranslation = sheetGestureState.dragStartTranslationY

        sheetGestureState.activeDragAxis = .undecided
        sheetGestureState.activeDragStartedOnHandle = false
        sheetGestureState.dragStartTranslationY = 0
        sheetGestureState.isSheetDragging = false

        guard wasDismissing else { return }

        let finalOffset = max(0, origin + (value.translation.height - startTranslation))
        let velocityY = value.velocity.height
        sheetGestureState.lastDragOffsetY = finalOffset

        if let sheetController {
            sheetController.endDrag(
                offset: finalOffset,
                velocityY: velocityY,
                reduceMotion: reduceMotion
            )
        } else {
            let shouldDismiss = NowPlayingSheetMotionMath.shouldDismiss(
                offset: Double(finalOffset),
                velocityY: Double(velocityY),
                travel: 852
            )
            if shouldDismiss {
                dismissPlayer(velocityY: velocityY)
            } else if reduceMotion {
                fallbackDismissOffset = 0
            } else {
                withAnimation(.spring(response: 0.42, dampingFraction: 1.0)) {
                    fallbackDismissOffset = 0
                }
            }
        }
    }

    private func settleInterruptedSheetDragIfNeeded() {
        guard !isHandleDragAlive && !isBodyDragAlive else { return }
        guard sheetGestureState.activeDragAxis != .undecided || sheetGestureState.isSheetDragging else { return }

        let wasDismissing = (sheetGestureState.activeDragAxis == .dismiss) || sheetGestureState.isSheetDragging
        let lastOffset = sheetGestureState.lastDragOffsetY
        sheetGestureState.activeDragAxis = .undecided
        sheetGestureState.activeDragStartedOnHandle = false
        sheetGestureState.dragStartTranslationY = 0
        sheetGestureState.isSheetDragging = false

        guard wasDismissing else { return }

        if let sheetController {
            sheetController.endDrag(
                offset: lastOffset,
                velocityY: 0,
                reduceMotion: reduceMotion
            )
        } else if reduceMotion {
            fallbackDismissOffset = 0
        } else {
            withAnimation(.spring(response: 0.42, dampingFraction: 1.0)) {
                fallbackDismissOffset = 0
            }
        }
    }

    // MARK: - 1. Default Skin (Portrait + Landscape Parity — Full-Bleed Hero & Framed Square)

    private var defaultSkinLayout: some View {
        GeometryReader { geo in
            let safeAreaInsets = sheetSafeAreaInsets ?? geo.safeAreaInsets
            let isLandscape = geo.size.width > geo.size.height * 1.15
            if isLandscape {
                defaultLandscapeLayout(size: geo.size, safeAreaInsets: safeAreaInsets)
            } else {
                defaultPortraitLayout(size: geo.size, topSafeArea: safeAreaInsets.top)
            }
        }
    }

    private func defaultFullBleedFeatherGradient(startPoint: UnitPoint, endPoint: UnitPoint) -> LinearGradient {
        let stops = PosterExpressiveMath.smootherStepFeatherStops().map { stop in
            Gradient.Stop(color: Color.white.opacity(stop.opacity), location: stop.location)
        }
        return LinearGradient(stops: stops, startPoint: startPoint, endPoint: endPoint)
    }

    /// Exact Android `LandscapePlayer.kt` right-edge dissolve (`LANDSCAPE_FULL_BLEED_RIGHT_FADE = 0.28f`).
    private func defaultLandscapeFullBleedMask() -> LinearGradient {
        var stops: [Gradient.Stop] = [
            .init(color: .white, location: 0.0),
            .init(color: .white, location: 0.72),
        ]
        let steps = 10
        for i in 1...steps {
            let t = Double(i) / Double(steps)
            let alpha = 1.0 - PosterExpressiveMath.smootherstep(t)
            stops.append(.init(color: .white.opacity(alpha), location: 0.72 + 0.28 * t))
        }
        return LinearGradient(stops: stops, startPoint: .leading, endPoint: .trailing)
    }

    @ViewBuilder
    private func defaultUnloadedArtTile(side: CGFloat) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.black.opacity(0.18))
            Image(systemName: "music.note")
                .font(.system(size: 40, weight: .medium))
                .foregroundStyle(.white.opacity(0.35))
        }
        .frame(width: side, height: side)
    }

    private func defaultPortraitLayout(size: CGSize, topSafeArea: CGFloat = 0) -> some View {
        let isFullBleed = player.settings.fullBleedArtwork
        let framedSide = max(180, min(size.width - 24, min(size.height * 0.44, 560)))
        let placeholderSide = max(150, min(size.width - 72, min(size.height * 0.34, 260)))

        return VStack(spacing: 0) {
            if isFullBleed {
                // Full-bleed edge-to-edge hero artwork with smootherStep bottom feather & top status scrim
                ZStack {
                    if !defaultArtLoaded {
                        defaultUnloadedArtTile(side: placeholderSide)
                            .padding(.top, 28)
                    }

                    ZStack {
                        SongArtworkView(
                            song: player.currentSong,
                            size: nil,
                            cornerRadius: 0,
                            showsPlaceholderSymbol: false,
                            placeholderColor: .clear,
                            showBorder: false,
                            preservePreviousDuringLoad: true,
                            onImageLoaded: { defaultArtLoaded = ($0 != nil) }
                        )
                        CanvasArtworkOverlay(
                            song: player.currentSong,
                            isPlaying: player.isPlaying,
                            isActive: canShowAnimatedCoverArt,
                            isPausedForTransition: isCanvasPausedForTransition,
                            enabled: player.settings.animatedCoverArt && player.settings.appMode != .localOnly,
                            allowCellular: player.settings.canvasOverCellular,
                            preferPortrait: true,
                            reduceAnimation: reduceMotion
                        )
                    }
                    .frame(width: size.width)
                    .frame(maxHeight: .infinity)
                    .mask(defaultFullBleedFeatherGradient(startPoint: .top, endPoint: .bottom))
                }
                .frame(width: size.width)
                .frame(maxHeight: .infinity)
                .nowPlayingDockTarget(
                    cornerRadius: 0,
                    usesCustomShapeMask: true,
                    enabled: !showLyrics && !showQueue && !showMusicVideo
                )
                .overlay(alignment: .top) {
                    LinearGradient(
                        colors: [Color.black.opacity(0.32), .clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 80)
                    .allowsHitTesting(false)
                }
                .padding(.top, sheetController != nil ? -topSafeArea : 0)
                .ignoresSafeArea(edges: sheetController == nil ? .top : [])
                .offset(x: defaultSwipeState.offsetX * 0.65)
                .alternateTrackSwipe(
                    enabled: !showContextMenu,
                    reduceMotion: reduceMotion,
                    hapticEnabled: hapticsEnabled,
                    state: $defaultSwipeState,
                    onSkipNext: { player.skipNext(manual: true) },
                    onSkipPrevious: { player.skipPrevious() }
                )

                if player.settings.showNerdStats {
                    nerdStatsStrip
                        .padding(.bottom, 8)
                }
            } else {
                let useNativeAspect = player.settings.nativeAspectArtwork
                let artBox: CGSize = {
                    if useNativeAspect {
                        let fitted = NativeCoverAspectMath.fitNativeAspectBox(
                            maxWidth: Double(framedSide),
                            maxHeight: Double(framedSide),
                            aspect: defaultArtAspect
                        )
                        return CGSize(width: max(80, fitted.width), height: max(80, fitted.height))
                    }
                    return CGSize(width: framedSide, height: framedSide)
                }()

                Spacer(minLength: 28)

                // Clean framed cover art (8 pt TileShape, native aspect ratio when enabled, zero hairline border, shadow ONLY when loaded, 0.86 pause scale)
                ZStack {
                    if !defaultArtLoaded {
                        defaultUnloadedArtTile(side: min(artBox.width, artBox.height))
                    }
                    SongArtworkView(
                        song: player.currentSong,
                        size: useNativeAspect ? nil : framedSide,
                        cornerRadius: 8,
                        showsPlaceholderSymbol: false,
                        placeholderColor: .clear,
                        showBorder: false,
                        preservePreviousDuringLoad: true,
                        onImageLoaded: { img in
                            defaultArtLoaded = (img != nil)
                            if let img, img.width > 0, img.height > 0 {
                                defaultArtAspect = Double(img.width) / Double(img.height)
                            } else if img == nil {
                                defaultArtAspect = 1.0
                            }
                        }
                    )
                    CanvasArtworkOverlay(
                        song: player.currentSong,
                        isPlaying: player.isPlaying,
                        isActive: canShowAnimatedCoverArt,
                        isPausedForTransition: isCanvasPausedForTransition,
                        enabled: player.settings.animatedCoverArt && player.settings.appMode != .localOnly,
                        allowCellular: player.settings.canvasOverCellular,
                        preferPortrait: false,
                        reduceAnimation: reduceMotion
                    )
                    .frame(width: artBox.width, height: artBox.height)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .frame(width: artBox.width, height: artBox.height)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: artBox)
                .shadow(
                    color: defaultArtLoaded ? .black.opacity(player.isPlaying ? 0.44 : 0.28) : .clear,
                    radius: defaultArtLoaded ? (player.isPlaying ? 22 : 12) : 0,
                    y: defaultArtLoaded ? (player.isPlaying ? 10 : 6) : 0
                )
                .scaleEffect(player.isPlaying ? 1.0 : PosterExpressiveMath.pausedArtScale)
                .nowPlayingDockTarget(
                    cornerRadius: 8,
                    usesCustomShapeMask: false,
                    targetScale: player.isPlaying ? 1.0 : CGFloat(PosterExpressiveMath.pausedArtScale),
                    enabled: !showLyrics && !showQueue && !showMusicVideo
                )
                .offset(x: defaultSwipeState.offsetX * 0.65)
                .animation(reduceMotion ? nil : .spring(response: 0.48, dampingFraction: 0.78), value: player.isPlaying)
                .alternateTrackSwipe(
                    enabled: !showContextMenu,
                    reduceMotion: reduceMotion,
                    hapticEnabled: hapticsEnabled,
                    state: $defaultSwipeState,
                    onSkipNext: { player.skipNext(manual: true) },
                    onSkipPrevious: { player.skipPrevious() }
                )

                if player.settings.showNerdStats {
                    nerdStatsStrip
                        .padding(.top, 10)
                }

                Spacer(minLength: 20)
            }

            VStack(spacing: 0) {
                defaultCreditsRow
                    .padding(.bottom, 6)

                // Fixed-height inline live lyric preview (never causes vertical layout jumps)
                defaultInlineLyricsSlot

                // Ultra-thin borderless progress scrubber with 44pt touch height, shimmer & quality/sleep badge
                ThinScrubberRow(
                    player: player,
                    showQualityLabel: true,
                    showTotalDuration: player.settings.showTotalDuration,
                    reduceMotion: reduceMotion,
                    hapticEnabled: hapticsEnabled,
                    onTapQuality: { showAudioPipeline = true },
                    onTapSleepTimer: { showSleepTimer = true },
                    onToggleDurationMode: {
                        ReChordHaptics.tick(enabled: hapticsEnabled)
                        player.settings.showTotalDuration.toggle()
                    }
                )

                if player.settings.hideVolumeBar {
                    Spacer(minLength: 8)
                    defaultTransportRow(compact: false)
                    Spacer(minLength: 8)
                } else {
                    defaultTransportRow(compact: false)
                        .padding(.top, 12)
                        .padding(.bottom, 12)

                    ThinVolumeRow(hapticEnabled: hapticsEnabled)
                        .padding(.bottom, 8)
                }

                playerActionRow
            }
            .padding(.horizontal, 30)
            .padding(.bottom, 12)
        }
        .padding(.top, isFullBleed ? 0 : 10)
    }

    private func defaultLandscapeLayout(size: CGSize, safeAreaInsets: EdgeInsets) -> some View {
        let isFullBleed = player.settings.fullBleedArtwork
        let artSide = max(160, min(size.height - 48, size.width * 0.44))
        let leftPaneWidth = size.width * 0.50
        let bleedWidth = leftPaneWidth + safeAreaInsets.leading
        let bleedHeight = size.height + safeAreaInsets.top + safeAreaInsets.bottom

        return HStack(spacing: isFullBleed ? 0 : 28) {
            if isFullBleed {
                // Edge-to-edge left half bleeding seamlessly behind leading/top/bottom safe areas
                // with Android's 28% smootherStep right-edge dissolve (zero cropping or black gutters).
                Color.clear
                    .frame(width: leftPaneWidth, height: size.height)
                    .overlay(alignment: .topLeading) {
                        ZStack {
                            if !defaultArtLoaded {
                                defaultUnloadedArtTile(side: min(artSide, 220))
                            }
                            ZStack {
                                SongArtworkView(
                                    song: player.currentSong,
                                    size: nil,
                                    cornerRadius: 0,
                                    showsPlaceholderSymbol: false,
                                    placeholderColor: .clear,
                                    showBorder: false,
                                    preservePreviousDuringLoad: true,
                                    onImageLoaded: { defaultArtLoaded = ($0 != nil) }
                                )
                                CanvasArtworkOverlay(
                                    song: player.currentSong,
                                    isPlaying: player.isPlaying,
                                    isActive: canShowAnimatedCoverArt,
                                    isPausedForTransition: isCanvasPausedForTransition,
                                    enabled: player.settings.animatedCoverArt && player.settings.appMode != .localOnly,
                                    allowCellular: player.settings.canvasOverCellular,
                                    preferPortrait: false,
                                    reduceAnimation: reduceMotion
                                )
                            }
                            .frame(width: bleedWidth, height: bleedHeight)
                            .mask(defaultLandscapeFullBleedMask())
                        }
                        .frame(width: bleedWidth, height: bleedHeight)
                        .offset(x: -safeAreaInsets.leading + defaultSwipeState.offsetX * 0.6, y: -safeAreaInsets.top)
                    }
                    .contentShape(Rectangle())
                    .alternateTrackSwipe(
                        enabled: !showContextMenu,
                        reduceMotion: reduceMotion,
                        hapticEnabled: hapticsEnabled,
                        state: $defaultSwipeState,
                        onSkipNext: { player.skipNext(manual: true) },
                        onSkipPrevious: { player.skipPrevious() }
                    )
            } else {
                let useNativeAspect = player.settings.nativeAspectArtwork
                let artBox: CGSize = {
                    if useNativeAspect {
                        let fitted = NativeCoverAspectMath.fitNativeAspectBox(
                            maxWidth: Double(artSide),
                            maxHeight: Double(artSide),
                            aspect: defaultArtAspect
                        )
                        return CGSize(width: max(80, fitted.width), height: max(80, fitted.height))
                    }
                    return CGSize(width: artSide, height: artSide)
                }()

                VStack(spacing: 8) {
                    ZStack {
                        if !defaultArtLoaded {
                            defaultUnloadedArtTile(side: min(artBox.width, artBox.height))
                        }
                        SongArtworkView(
                            song: player.currentSong,
                            size: useNativeAspect ? nil : artSide,
                            cornerRadius: 10,
                            showsPlaceholderSymbol: false,
                            placeholderColor: .clear,
                            showBorder: false,
                            preservePreviousDuringLoad: true,
                            onImageLoaded: { img in
                                defaultArtLoaded = (img != nil)
                                if let img, img.width > 0, img.height > 0 {
                                    defaultArtAspect = Double(img.width) / Double(img.height)
                                } else if img == nil {
                                    defaultArtAspect = 1.0
                                }
                            }
                        )
                        CanvasArtworkOverlay(
                            song: player.currentSong,
                            isPlaying: player.isPlaying,
                            isActive: canShowAnimatedCoverArt,
                            isPausedForTransition: isCanvasPausedForTransition,
                            enabled: player.settings.animatedCoverArt && player.settings.appMode != .localOnly,
                            allowCellular: player.settings.canvasOverCellular,
                            preferPortrait: false,
                            reduceAnimation: reduceMotion
                        )
                        .frame(width: artBox.width, height: artBox.height)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .frame(width: artBox.width, height: artBox.height)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: artBox)
                    .shadow(
                        color: defaultArtLoaded ? .black.opacity(player.isPlaying ? 0.44 : 0.28) : .clear,
                        radius: defaultArtLoaded ? 20 : 0,
                        y: defaultArtLoaded ? 10 : 0
                    )
                    .scaleEffect(player.isPlaying ? 1.0 : PosterExpressiveMath.pausedArtScale)
                    .offset(x: defaultSwipeState.offsetX * 0.6)
                    .animation(reduceMotion ? nil : .spring(response: 0.45, dampingFraction: 0.78), value: player.isPlaying)
                    .alternateTrackSwipe(
                        enabled: !showContextMenu,
                        reduceMotion: reduceMotion,
                        hapticEnabled: hapticsEnabled,
                        state: $defaultSwipeState,
                        onSkipNext: { player.skipNext(manual: true) },
                        onSkipPrevious: { player.skipPrevious() }
                    )

                    if player.settings.showNerdStats {
                        nerdStatsStrip
                    }
                }
                .frame(maxHeight: .infinity)
            }

            VStack(spacing: 0) {
                Spacer(minLength: 8)
                if isFullBleed && player.settings.showNerdStats {
                    nerdStatsStrip
                        .padding(.bottom, 6)
                }
                defaultCreditsRow
                    .padding(.bottom, 4)
                defaultInlineLyricsSlot
                ThinScrubberRow(
                    player: player,
                    showQualityLabel: true,
                    showTotalDuration: player.settings.showTotalDuration,
                    reduceMotion: reduceMotion,
                    hapticEnabled: hapticsEnabled,
                    onTapQuality: { showAudioPipeline = true },
                    onTapSleepTimer: { showSleepTimer = true },
                    onToggleDurationMode: {
                        ReChordHaptics.tick(enabled: hapticsEnabled)
                        player.settings.showTotalDuration.toggle()
                    }
                )
                defaultTransportRow(compact: true)
                    .padding(.vertical, 6)
                if !player.settings.hideVolumeBar {
                    ThinVolumeRow(hapticEnabled: hapticsEnabled)
                        .padding(.bottom, 4)
                }
                playerActionRow
                Spacer(minLength: 4)
            }
            .padding(.horizontal, isFullBleed ? 24 : 0)
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, isFullBleed ? 0 : 28)
        .padding(.vertical, isFullBleed ? 0 : 16)
    }

    private var defaultCreditsRow: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                MarqueeText(
                    player.currentSong?.title ?? "Not Playing",
                    font: .system(size: 20, weight: .bold),
                    color: .white,
                    reduceMotion: reduceMotion
                )

                Button {
                    if let artist = player.currentSong?.artist, !artist.isEmpty {
                        relatedBrowse = RelatedBrowseRequest(title: artist, query: artist)
                    }
                } label: {
                    MarqueeText(
                        player.currentSong?.artist ?? "—",
                        font: .system(size: 16, weight: .regular),
                        color: .white.opacity(0.68),
                        reduceMotion: reduceMotion
                    )
                }
                .buttonStyle(.plain)

                if let origin = playbackOriginText {
                    Button {
                        if let album = player.currentSong?.albumName, !album.isEmpty {
                            relatedBrowse = RelatedBrowseRequest(title: album, query: "\(player.currentSong?.artist ?? "") \(album)")
                        }
                    } label: {
                        Text(origin)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white.opacity(0.46))
                            .lineLimit(1)
                            .padding(.top, 1)
                    }
                    .buttonStyle(.plain)
                }
            }

            Spacer(minLength: 6)

            // 44×44 pt touch target wrapping 36 pt circular frosted button
            circularControlButton(
                systemImage: isLiked ? "heart.fill" : "heart",
                tint: isLiked ? ReChordPalette.accentRed : .white,
                accessibilityLabel: isLiked ? "Remove from Liked" : "Like",
                extraScale: heartPopScale
            ) {
                ReChordHaptics.tap(enabled: hapticsEnabled)
                triggerHeartPop()
                if let song = player.currentSong {
                    player.settings.toggleLike(song)
                }
            }

            circularControlButton(
                systemImage: "ellipsis",
                tint: .white,
                accessibilityLabel: "More Options"
            ) {
                ReChordHaptics.tap(enabled: hapticsEnabled)
                showContextMenu = true
            }
        }
    }

    @ViewBuilder
    private var defaultInlineLyricsSlot: some View {
        if player.settings.syncedLyricsEnabled && !player.settings.hideLyricsPreview {
            ZStack(alignment: .leading) {
                if let result = lyricsStore.displayedResult, result.isSynced {
                    Button {
                        showMusicVideo = false
                        showQueue = false
                        showLyrics = true
                    } label: {
                        InlineLiveLyricLine(
                            clock: player.clock,
                            lyrics: result,
                            offsetMs: lyricsStore.offsetMs,
                            fontSize: 13.5,
                            lineLimit: 1,
                            accentColor: dynamicLyricAccent,
                            reduceMotion: reduceMotion
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                } else if lyricsStore.isLoading {
                    AnimatedLyricsDots(
                        dotSize: 5.5,
                        spacing: 5,
                        tint: dynamicLyricAccent.opacity(0.82),
                        reduceAnimation: reduceMotion
                    )
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 24)
            .padding(.bottom, 4)
        }
    }

    @ViewBuilder
    private var nerdStatsStrip: some View {
        let fmt = player.activeFormat
        if let text = fmt.nerdStatsSummary(fidelityScore: player.fidelityAssessment.score)
            ?? player.currentSong?.technicalBadgeText {
            Text(text)
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(.white.opacity(0.72))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Color.white.opacity(0.10), in: Capsule())
        }
    }

    /// Full-width transport row matching Android `PlayerControls.kt` `TransportRow`:
    /// loading spinner during buffering, large Play/Pause glyph (`64 pt` / `52 pt` compact in `90 pt` hit box),
    /// directional skip motion (`PlayerSkipMotion`), and haptics.
    private func defaultTransportRow(compact: Bool) -> some View {
        let playFontSize: CGFloat = compact ? 50 : 60
        let skipFontSize: CGFloat = compact ? 28 : 34
        let playTarget: CGFloat = compact ? 76 : 90

        return HStack(spacing: 0) {
            Spacer(minLength: 0)

            Button {
                ReChordHaptics.tap(enabled: hapticsEnabled)
                triggerSkipNudge(isNext: false)
                player.skipPrevious()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: skipFontSize, weight: .semibold))
                    .foregroundStyle(.white)
                    .offset(x: prevNudge)
                    .frame(width: 60, height: 60)
            }
            .buttonStyle(TransportPressButtonStyle())
            .accessibilityLabel("Previous")

            Spacer(minLength: 0)

            Button {
                ReChordHaptics.medium(enabled: hapticsEnabled)
                player.togglePlayPause()
            } label: {
                ZStack {
                    if player.isBuffering {
                        ProgressView()
                            .tint(.white)
                            .scaleEffect(1.35)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: playFontSize, weight: .bold))
                            .foregroundStyle(.white)
                            .contentTransition(.symbolEffect(.replace))
                    }
                }
                .frame(width: playTarget, height: playTarget)
            }
            .buttonStyle(TransportPressButtonStyle(circleSize: playTarget - 8))
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")

            Spacer(minLength: 0)

            Button {
                ReChordHaptics.tap(enabled: hapticsEnabled)
                triggerSkipNudge(isNext: true)
                player.skipNext(manual: true)
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: skipFontSize, weight: .semibold))
                    .foregroundStyle(.white)
                    .offset(x: nextNudge)
                    .frame(width: 60, height: 60)
            }
            .buttonStyle(TransportPressButtonStyle())
            .accessibilityLabel("Next")

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - 2. Alternate Skins Layout: Vinyl, Poster, Tape Deck (Portrait + Landscape Parity)

    private var alternateSkinLayout: some View {
        GeometryReader { geo in
            let size = geo.size
            let safeAreaInsets = sheetSafeAreaInsets ?? geo.safeAreaInsets
            let isLandscape = size.width > size.height * 1.15
            let fullHeight = size.height + safeAreaInsets.top + safeAreaInsets.bottom

            let compactRail = size.height < 650
            let estimatedFooter: CGFloat = (player.settings.showNerdStats ? 156 : 128)
                - (player.settings.hideVolumeBar ? 44 : 0)

            let posterMetrics = PosterRimGeometry.portraitStageMetrics(
                fullHeight: Double(fullHeight),
                stageWidth: Double(size.width),
                bottomSafeInset: Double(safeAreaInsets.bottom),
                estimatedFooterHeight: Double(estimatedFooter),
                compact: compactRail
            )
            let fullPosterStageHeight = CGFloat(posterMetrics.stageHeight)
            let visiblePosterLayoutHeight = max(120, fullPosterStageHeight - safeAreaInsets.top)

            let fallbackCreditsHeight: CGFloat = 112
            let fallbackPortraitStageBottom = max(
                size.width * 0.72,
                fullHeight - safeAreaInsets.bottom - estimatedFooter - fallbackCreditsHeight - 24
            )
            let resolvedPortraitStageBottom: CGFloat = {
                if let measuredTopY = alternatePortraitCreditsTopY,
                   measuredTopY > 180,
                   measuredTopY < fullHeight - 80 {
                    return max(160, measuredTopY - 8)
                }
                return fallbackPortraitStageBottom
            }()

            let narrowLandscape = size.width < 680
            let landscapeStageWidth: CGFloat = {
                switch skin {
                case .speaker:
                    return size.width * (narrowLandscape ? 0.45 : 0.50)
                case .tapeDeck:
                    return size.width * (narrowLandscape ? 0.50 : 0.54)
                default:
                    return size.width * 0.54
                }
            }()

            let stageWidth = isLandscape ? landscapeStageWidth : size.width
            let stageHeight: CGFloat = {
                if isLandscape {
                    return fullHeight
                }
                return skin == .poster ? fullPosterStageHeight : fullHeight
            }()
            let stageOffsetY: CGFloat = -safeAreaInsets.top
            let stageLeftBleed: CGFloat = (isLandscape && skin == .poster) ? safeAreaInsets.leading : 0
            let stageMountTopInset: CGFloat = {
                if isLandscape {
                    return skin == .vinyl ? max(12, safeAreaInsets.top) : 0
                }
                return skin == .poster ? 0 : safeAreaInsets.top
            }()
            let stageMaxBottom: CGFloat? = (!isLandscape && skin != .poster) ? resolvedPortraitStageBottom : nil
            let clipTrailing = isLandscape && (skin == .vinyl || skin == .tapeDeck)
            let trailingAllowance: CGFloat = skin == .vinyl ? 18 : 0

            ZStack(alignment: .topLeading) {
                // Single persistent skin stage across Portrait ↔ Landscape so Vinyl, Tape Deck,
                // Speaker, and Poster keep 100% of their physics, angles, and mounted artwork
                // through every rotation with zero destruction/remount flicker.
                Color.clear
                    .frame(width: stageWidth, height: size.height)
                    .overlay(alignment: .topLeading) {
                        alternateSkinStage(
                            landscape: isLandscape,
                            leftBleed: stageLeftBleed,
                            mountTopInset: stageMountTopInset,
                            maxStageBottom: stageMaxBottom,
                            posterCurveHeight: isLandscape ? nil : posterMetrics.curveHeight
                        )
                        .frame(width: stageWidth, height: stageHeight)
                        .clipShape(
                            LandscapeStageTrailingClip(
                                enabled: clipTrailing,
                                trailingAllowance: trailingAllowance
                            )
                        )
                        .offset(y: stageOffsetY)
                    }

                if isLandscape {
                    HStack(spacing: 0) {
                        Color.clear
                            .frame(width: stageWidth, height: size.height)
                            .allowsHitTesting(false)
                        alternateLandscapeControlsColumn(size: size)
                    }
                } else {
                    alternatePortraitChromeOverlay(
                        size: size,
                        safeAreaInsets: safeAreaInsets,
                        fullHeight: fullHeight,
                        compactRail: compactRail,
                        visiblePosterLayoutHeight: visiblePosterLayoutHeight
                    )
                }
            }
            .coordinateSpace(name: "AlternatePortraitStage")
            .onChange(of: skin) { oldSkin, newSkin in
                if oldSkin == .poster || newSkin == .poster {
                    alternatePortraitCreditsTopY = nil
                }
            }
            .onChange(of: isLandscape) { _, _ in
                alternatePortraitCreditsTopY = nil
            }
        }
    }

    @ViewBuilder
    private func alternatePortraitChromeOverlay(
        size: CGSize,
        safeAreaInsets: EdgeInsets,
        fullHeight: CGFloat,
        compactRail: Bool,
        visiblePosterLayoutHeight: CGFloat
    ) -> some View {
        let railTrailingClearance: CGFloat = compactRail ? 124 : 72

        if skin == .poster {
            VStack(spacing: 0) {
                ZStack(alignment: .bottomTrailing) {
                    VStack(spacing: 0) {
                        Color.clear
                            .frame(width: size.width, height: visiblePosterLayoutHeight)
                            .allowsHitTesting(false)

                        VStack(alignment: .leading, spacing: 6) {
                            if player.settings.syncedLyricsEnabled && !player.settings.hideLyricsPreview {
                                posterLyricsSlot
                                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                                    .padding(.leading, 20)
                                    .padding(.trailing, railTrailingClearance)
                                    .padding(.top, 2)
                            } else {
                                Spacer(minLength: 8)
                            }

                            alternateCreditsBlock(includeInlineLyric: false)
                                .padding(.leading, 20)
                                .padding(.trailing, railTrailingClearance)
                                .padding(.bottom, 12)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    }

                    alternatePortraitPillRail(compact: compactRail)
                        .padding(.trailing, 14)
                        .padding(.bottom, 12)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                alternatePortraitFooter
            }
        } else {
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                    .allowsHitTesting(false)

                HStack(alignment: .bottom, spacing: 10) {
                    alternateCreditsBlock(includeInlineLyric: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.bottom, 4)
                        .onGeometryChange(for: CGFloat.self) { proxy in
                            proxy.frame(in: .named("AlternatePortraitStage")).minY
                        } action: { newTopY in
                            guard size.height > size.width else { return }
                            let fullScreenTopY = newTopY + safeAreaInsets.top
                            guard fullScreenTopY > 180, fullScreenTopY < fullHeight - 80 else { return }
                            if let prev = alternatePortraitCreditsTopY, abs(prev - fullScreenTopY) <= 1.5 {
                                return
                            }
                            alternatePortraitCreditsTopY = fullScreenTopY
                        }

                    alternatePortraitPillRail(compact: compactRail)
                }
                .padding(.leading, 20)
                .padding(.trailing, 14)
                .padding(.bottom, 10)

                alternatePortraitFooter
            }
        }
    }

    private var alternatePortraitFooter: some View {
        // Footer: Nerd Stats + Volume + Quality/Sleep Timer + 3-slot Action Row
        VStack(spacing: 6) {
            if player.settings.showNerdStats {
                nerdStatsStrip
            }

            if !player.settings.hideVolumeBar {
                ThinVolumeRow(hapticEnabled: hapticsEnabled)
                    .padding(.horizontal, 2)
            }

            HStack(spacing: 8) {
                playbackQualityLabel
                sleepTimerPill
            }

            playerActionRow
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 12)
    }

    @ViewBuilder
    private func alternateCreditsBlock(includeInlineLyric: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            MarqueeText(
                player.currentSong?.title ?? "Not Playing",
                font: .system(size: 23, weight: .bold),
                color: .white,
                reduceMotion: reduceMotion
            )

            Button {
                if let artist = player.currentSong?.artist, !artist.isEmpty {
                    relatedBrowse = RelatedBrowseRequest(title: artist, query: artist)
                }
            } label: {
                MarqueeText(
                    player.currentSong?.artist ?? "—",
                    font: .system(size: 15.5, weight: .regular),
                    color: .white.opacity(0.74),
                    reduceMotion: reduceMotion
                )
            }
            .buttonStyle(.plain)

            if let origin = playbackOriginText {
                Text(origin)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.46))
                    .lineLimit(1)
                    .padding(.top, 1)
            }

            if includeInlineLyric,
               player.settings.syncedLyricsEnabled,
               !player.settings.hideLyricsPreview {
                ZStack(alignment: .leading) {
                    if let result = lyricsStore.displayedResult, result.isSynced {
                        Button {
                            showMusicVideo = false
                            showQueue = false
                            showLyrics = true
                        } label: {
                            InlineLiveLyricLine(
                                clock: player.clock,
                                lyrics: result,
                                offsetMs: lyricsStore.offsetMs,
                                fontSize: 13.5,
                                lineLimit: 2,
                                accentColor: dynamicLyricAccent,
                                reduceMotion: reduceMotion
                            )
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                    } else if lyricsStore.isLoading {
                        AnimatedLyricsDots(
                            dotSize: 5.5,
                            spacing: 5,
                            tint: dynamicLyricAccent.opacity(0.82),
                            reduceAnimation: reduceMotion
                        )
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 32, alignment: .leading)
                .padding(.top, 4)
            }
        }
    }

    /// Android `rotatePill` action (nil when the device cannot rotate on demand, e.g. iPad).
    private func rotatePlayerAction(currentlyLandscape: Bool) -> (() -> Void)? {
        guard PlayerOrientationController.isRotationAvailable else { return nil }
        return { PlayerOrientationController.shared.toggle(currentlyLandscape: currentlyLandscape) }
    }

    private func alternatePortraitPillRail(compact: Bool) -> some View {
        let rotate = rotatePlayerAction(currentlyLandscape: false)
        // Poster (and every compact rail) carries the rotate pill inside the rail;
        // Vinyl & Tape Deck float a single pill just above it (Android parity).
        let railHoldsRotate = skin == .poster || compact
        return VerticalPlaybackPillRail(
            isLiked: isLiked,
            isPlaying: player.isPlaying,
            isBuffering: player.isBuffering,
            compact: compact,
            reduceMotion: reduceMotion,
            hapticEnabled: hapticsEnabled,
            onToggleLike: {
                if let song = player.currentSong {
                    player.settings.toggleLike(song)
                }
            },
            onSkipPrevious: {
                if skin == .vinyl {
                    vinylSkipDirection = 1
                    vinylSkipNonce &+= 1
                }
                player.skipPrevious()
            },
            onTogglePlayPause: { player.togglePlayPause() },
            onSkipNext: {
                if skin == .vinyl {
                    vinylSkipDirection = -1
                    vinylSkipNonce &+= 1
                }
                player.skipNext(manual: true)
            },
            onRotate: railHoldsRotate ? rotate : nil
        ) {
            Button {
                ReChordHaptics.tap(enabled: hapticsEnabled)
                showContextMenu = true
            } label: {
                FrostedPlaybackPill(systemImage: "ellipsis", tint: .white)
            }
            .buttonStyle(PlaybackPillPressStyle(reduced: reduceMotion))
            .accessibilityLabel("More Options")
        }
        .overlay(alignment: .topTrailing) {
            if !railHoldsRotate, let rotate {
                RotatePlayerPillButton(
                    reduceMotion: reduceMotion,
                    hapticEnabled: hapticsEnabled,
                    action: rotate
                )
                .offset(y: -48)
            }
        }
    }

    @ViewBuilder
    private func alternateLandscapeControlsColumn(size: CGSize) -> some View {
        // Right half: Expressive lyrics / Credits / Adaptive pill row / Volume / Action Row
        if skin == .speaker {
                let shortLandscape = size.height < 420
                let controlsSpacing: CGFloat = shortLandscape ? 6 : 8
                VStack(spacing: 0) {
                    Spacer(minLength: 8)

                    VStack(alignment: .leading, spacing: controlsSpacing) {
                        VStack(alignment: .leading, spacing: 2) {
                            MarqueeText(
                                player.currentSong?.title ?? "Not Playing",
                                font: .system(size: 22, weight: .bold),
                                color: .white,
                                reduceMotion: reduceMotion
                            )
                            Button {
                                if let artist = player.currentSong?.artist, !artist.isEmpty {
                                    relatedBrowse = RelatedBrowseRequest(title: artist, query: artist)
                                }
                            } label: {
                                MarqueeText(
                                    player.currentSong?.artist ?? "—",
                                    font: .system(size: 15, weight: .regular),
                                    color: .white.opacity(0.74),
                                    reduceMotion: reduceMotion
                                )
                            }
                            .buttonStyle(.plain)

                            if let origin = playbackOriginText {
                                Text(origin)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.46))
                                    .lineLimit(1)
                                    .padding(.top, 1)
                            }
                        }

                        if player.settings.syncedLyricsEnabled && !player.settings.hideLyricsPreview {
                            ZStack(alignment: .leading) {
                                if let result = lyricsStore.displayedResult, result.isSynced {
                                    Button {
                                        showMusicVideo = false
                                        showQueue = false
                                        showLyrics = true
                                    } label: {
                                        InlineLiveLyricLine(
                                            clock: player.clock,
                                            lyrics: result,
                                            offsetMs: lyricsStore.offsetMs,
                                            fontSize: 13.5,
                                            lineLimit: 1,
                                            accentColor: dynamicLyricAccent,
                                            reduceMotion: reduceMotion
                                        )
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .buttonStyle(.plain)
                                } else if lyricsStore.isLoading {
                                    AnimatedLyricsDots(
                                        dotSize: 5.5,
                                        spacing: 5,
                                        tint: dynamicLyricAccent.opacity(0.82),
                                        reduceAnimation: reduceMotion
                                    )
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .frame(height: 24, alignment: .leading)
                        }

                        AdaptivePlaybackPillBar(
                            isLiked: isLiked,
                            isPlaying: player.isPlaying,
                            isBuffering: player.isBuffering,
                            reduceMotion: reduceMotion,
                            hapticEnabled: hapticsEnabled,
                            onToggleLike: {
                                if let song = player.currentSong {
                                    player.settings.toggleLike(song)
                                }
                            },
                            onSkipPrevious: { player.skipPrevious() },
                            onTogglePlayPause: { player.togglePlayPause() },
                            onSkipNext: { player.skipNext(manual: true) },
                            onRotate: rotatePlayerAction(currentlyLandscape: true)
                        ) { pillW, pillH, iconSz in
                            Button {
                                ReChordHaptics.tap(enabled: hapticsEnabled)
                                showContextMenu = true
                            } label: {
                                FrostedPlaybackPill(
                                    systemImage: "ellipsis",
                                    tint: .white,
                                    pillWidth: pillW,
                                    pillHeight: pillH,
                                    iconSize: iconSz
                                )
                            }
                            .buttonStyle(PlaybackPillPressStyle(reduced: reduceMotion))
                            .accessibilityLabel("More Options")
                        }

                        if player.settings.showNerdStats {
                            nerdStatsStrip
                                .frame(maxWidth: .infinity, alignment: .center)
                        }

                        if !player.settings.hideVolumeBar {
                            ThinVolumeRow(hapticEnabled: hapticsEnabled)
                        }

                        HStack(spacing: 8) {
                            playbackQualityLabel
                            sleepTimerPill
                        }
                        .frame(maxWidth: .infinity, alignment: .center)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Spacer(minLength: 8)

                    playerActionRow
                        .padding(.bottom, 6)
                }
                .padding(.leading, 14)
                .padding(.trailing, 20)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Spacer(minLength: 10)

                    if skin == .poster,
                       player.settings.syncedLyricsEnabled,
                       !player.settings.hideLyricsPreview {
                        posterLyricsSlot
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        MarqueeText(
                            player.currentSong?.title ?? "Not Playing",
                            font: .system(size: 22, weight: .bold),
                            color: .white,
                            reduceMotion: reduceMotion
                        )
                        MarqueeText(
                            player.currentSong?.artist ?? "—",
                            font: .system(size: 15, weight: .regular),
                            color: .white.opacity(0.74),
                            reduceMotion: reduceMotion
                        )
                    }

                    AdaptivePlaybackPillBar(
                        isLiked: isLiked,
                        isPlaying: player.isPlaying,
                        isBuffering: player.isBuffering,
                        reduceMotion: reduceMotion,
                        hapticEnabled: hapticsEnabled,
                        onToggleLike: {
                            if let song = player.currentSong {
                                player.settings.toggleLike(song)
                            }
                        },
                        onSkipPrevious: {
                            if skin == .vinyl {
                                vinylSkipDirection = 1
                                vinylSkipNonce &+= 1
                            }
                            player.skipPrevious()
                        },
                        onTogglePlayPause: { player.togglePlayPause() },
                        onSkipNext: {
                            if skin == .vinyl {
                                vinylSkipDirection = -1
                                vinylSkipNonce &+= 1
                            }
                            player.skipNext(manual: true)
                        },
                        onRotate: rotatePlayerAction(currentlyLandscape: true)
                    ) { pillW, pillH, iconSz in
                        Button {
                            ReChordHaptics.tap(enabled: hapticsEnabled)
                            showContextMenu = true
                        } label: {
                            FrostedPlaybackPill(
                                systemImage: "ellipsis",
                                tint: .white,
                                pillWidth: pillW,
                                pillHeight: pillH,
                                iconSize: iconSz
                            )
                        }
                        .buttonStyle(PlaybackPillPressStyle(reduced: reduceMotion))
                        .accessibilityLabel("More Options")
                    }

                    if player.settings.showNerdStats {
                        nerdStatsStrip
                            .frame(maxWidth: .infinity, alignment: .center)
                    }

                    if !player.settings.hideVolumeBar {
                        ThinVolumeRow(hapticEnabled: hapticsEnabled)
                    }

                    HStack(spacing: 8) {
                        playbackQualityLabel
                        sleepTimerPill
                    }
                    .frame(maxWidth: .infinity, alignment: .center)

                    playerActionRow
                    Spacer(minLength: 6)
                }
                .padding(.horizontal, 22)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
    }

    @ViewBuilder
    private func alternateSkinStage(
        landscape: Bool,
        leftBleed: CGFloat = 0,
        mountTopInset: CGFloat = 0,
        maxStageBottom: CGFloat? = nil,
        posterCurveHeight: Double? = nil
    ) -> some View {
        let activeTint: ArtworkTintSample? = player.settings.dynamicArtworkTint ? tintSample : nil
        switch skin {
        case .vinyl:
            VinylSkinView(
                song: player.currentSong,
                previousSong: player.queue.previousSong,
                nextSong: player.queue.nextSong,
                skipSignalDirection: vinylSkipDirection,
                skipSignalNonce: vinylSkipNonce,
                isPlaying: player.isPlaying,
                isBuffering: player.isBuffering,
                finish: player.settings.vinylFinish,
                reduceAnimation: reduceMotion,
                wholeDisc: landscape ? player.settings.vinylFullDisc : false,
                customColorHex: player.settings.vinylCustomColorHex,
                landscape: landscape,
                mountTopInset: mountTopInset,
                maxDiscBottom: maxStageBottom,
                tintSample: activeTint ?? .neutral,
                clock: player.clock,
                hapticEnabled: hapticsEnabled,
                onSeek: { player.seek(to: $0) },
                onSkipNext: { player.skipNext(manual: true) },
                onSkipPrevious: { player.skipPrevious() }
            )
        case .poster:
            PosterSkinView(
                song: player.currentSong,
                isPlaying: player.isPlaying,
                isBuffering: player.isBuffering,
                isUsingRemoteTransport: player.isUsingRemoteTransport,
                showVisualizer: player.settings.posterVisualizer,
                reduceAnimation: reduceMotion,
                sideways: landscape,
                leftBleed: leftBleed,
                referenceCurveHeight: posterCurveHeight,
                tintSample: activeTint,
                showTotalDuration: player.settings.showTotalDuration,
                clock: player.clock,
                spectrumAnalyzer: player.spectrumAnalyzer,
                hapticEnabled: hapticsEnabled,
                animatedArtworkEnabled: canShowAnimatedCoverArt && player.settings.posterAnimatedArtwork,
                allowCanvasOverCellular: player.settings.canvasOverCellular,
                isCanvasPausedForTransition: isCanvasPausedForTransition,
                onSeek: { player.seek(to: $0) },
                onSkipNext: { player.skipNext(manual: true) },
                onSkipPrevious: { player.skipPrevious() }
            )
        case .tapeDeck:
            TapeDeckSkinView(
                song: player.currentSong,
                isPlaying: player.isPlaying,
                isBuffering: player.isBuffering,
                finish: player.settings.tapeDeckFinish,
                customColorHex: player.settings.tapeDeckCustomColorHex,
                reduceAnimation: reduceMotion,
                wholeReels: player.settings.tapeDeckWholeReels,
                reelsLevel: player.settings.tapeDeckReelsLevel,
                landscape: landscape,
                maxBottom: maxStageBottom,
                tintSample: activeTint,
                clock: player.clock,
                hapticEnabled: hapticsEnabled,
                onSeek: { player.seek(to: $0) },
                onSkipNext: { player.skipNext(manual: true) },
                onSkipPrevious: { player.skipPrevious() }
            )
        case .speaker:
            SpeakerSkinView(
                song: player.currentSong,
                isPlaying: player.isPlaying,
                clock: player.clock,
                finish: player.settings.speakerConeFinish,
                colorMode: player.settings.speakerColorMode,
                customColorHex: player.settings.speakerCustomColorHex,
                fullView: player.settings.speakerFullView,
                moveWithMusic: player.settings.speakerMoveWithMusic,
                reduceAnimation: reduceMotion,
                landscape: landscape,
                tintSample: activeTint ?? .neutral,
                previewOnly: false,
                centeredPreview: false,
                mountTopInset: Double(mountTopInset),
                maxDiscBottom: maxStageBottom.map(Double.init),
                sampleBassEnergy: { [weak player] in
                    player?.sampleBassEnergy() ?? -1
                },
                hapticEnabled: hapticsEnabled,
                onSeekProgress: { [weak player] frac in
                    guard let player else { return }
                    let dur = player.clock.duration
                    if dur > 0 {
                        player.seek(to: dur * frac)
                    }
                },
                onSkipNext: { player.skipNext(manual: true) },
                onSkipPrevious: { player.skipPrevious() }
            )
        case .default:
            EmptyView()
        }
    }

    private var effectiveLyricsLanguageTag: String {
        let configured = player.settings.appLanguageCode.trimmingCharacters(in: .whitespacesAndNewlines)
        if !configured.isEmpty, configured != "system" {
            return configured
        }
        return Locale.current.language.languageCode?.identifier ?? "en"
    }

    @ViewBuilder
    private var posterLyricsSlot: some View {
        let songId = player.currentSong?.videoId ?? ""
        let resolved = lyricsStore.resolvedLines(swapped: player.settings.swapTranslatedLyrics)
        let hasSynced = lyricsStore.result?.isSynced == true
        let primaryLyrics = LyricsResult(
            songId: songId,
            lines: hasSynced ? resolved.primary : [],
            provider: lyricsStore.result?.provider ?? .auto
        )
        PosterExpressiveLyricsView(
            songTitle: player.currentSong?.title ?? "",
            tintSample: player.settings.dynamicArtworkTint ? tintSample : nil,
            clock: player.clock,
            lyrics: primaryLyrics,
            subLines: hasSynced ? resolved.subLines : nil,
            subAlpha: lyricsStore.subAlpha,
            displayedLines: hasSynced ? lyricsStore.displayedLines : nil,
            offsetMs: lyricsStore.offsetMs,
            isPlaying: player.isPlaying,
            interactive: player.settings.posterInteractiveLyrics,
            blurUnfocused: player.settings.blurUnfocusedLyrics,
            reduceMotion: reduceMotion,
            reduceBlur: reduceBlur,
            hapticEnabled: hapticsEnabled,
            onSeek: { player.seek(to: $0) },
            onOpenLyrics: {
                showMusicVideo = false
                showQueue = false
                showLyrics = true
            }
        )
    }

    // MARK: - 3. Synced Lyrics Overlay Layout

    private var lyricsModeLayout: some View {
        VStack(spacing: 12) {
            compactPaneHeader(onReturnToCover: {
                ReChordHaptics.tick(enabled: hapticsEnabled)
                showLyrics = false
            })
            .padding(.horizontal, 24)
            SyncedLyricsView(player: player, store: lyricsStore, accentColor: dynamicLyricAccent)
                .padding(.horizontal, 24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .rechordLeadingEdgeBackSwipe(
                    isEnabled: !hasBlockingOverlay,
                    reduceMotion: reduceMotion,
                    hapticEnabled: hapticsEnabled
                ) {
                    showLyrics = false
                }
            ThinScrubberRow(
                player: player,
                showQualityLabel: false,
                showTotalDuration: player.settings.showTotalDuration,
                reduceMotion: reduceMotion,
                hapticEnabled: hapticsEnabled,
                onTapQuality: {},
                onTapSleepTimer: { showSleepTimer = true },
                onToggleDurationMode: { player.settings.showTotalDuration.toggle() }
            )
            .padding(.horizontal, 24)
            defaultTransportRow(compact: true)
                .padding(.horizontal, 24)
            playerActionRow
                .padding(.horizontal, 24)
        }
        .padding(.bottom, 12)
    }

    // MARK: - 4. Inline Queue Pane Layout (Android PlayerPane.Queue Parity)

    private var inlineQueueModeLayout: some View {
        VStack(spacing: 10) {
            compactPaneHeader(onReturnToCover: {
                ReChordHaptics.tick(enabled: hapticsEnabled)
                showQueue = false
            })
            .padding(.horizontal, 20)
            InlineQueuePaneView(player: player, online: online) { song in
                infoSongOverride = song
                showSongInfo = true
            }
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .rechordLeadingEdgeBackSwipe(
                isEnabled: !hasBlockingOverlay,
                reduceMotion: reduceMotion,
                hapticEnabled: hapticsEnabled
            ) {
                showQueue = false
            }
            playerActionRow
                .padding(.horizontal, 20)
        }
        .padding(.bottom, 12)
    }

    private func compactPaneHeader(onReturnToCover: @escaping () -> Void) -> some View {
        let trackTitle = player.currentSong?.title ?? "Not Playing"
        let trackArtist = player.currentSong?.artist ?? "—"
        return HStack(spacing: 12) {
            Button(action: onReturnToCover) {
                HStack(spacing: 12) {
                    SongArtworkView(
                        song: player.currentSong,
                        size: 42,
                        cornerRadius: 8,
                        preservePreviousDuringLoad: true
                    )
                    VStack(alignment: .leading, spacing: 2) {
                        Text(trackTitle)
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(trackArtist)
                            .font(.system(size: 13))
                            .foregroundStyle(.white.opacity(0.68))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(trackTitle), \(trackArtist)")
            .accessibilityHint(ReChordL10n.string("back", fallback: "Back"))

            circularControlButton(
                systemImage: "ellipsis",
                tint: .white,
                accessibilityLabel: "More Options"
            ) {
                ReChordHaptics.tap(enabled: hapticsEnabled)
                showContextMenu = true
            }
        }
        .padding(.top, 28)
        .contentShape(Rectangle())
        .simultaneousGesture(handleSheetDragGesture, isEnabled: !hasBlockingOverlay)
    }

    // MARK: - 5. Music Video Layout

    private var activeVideoAspectRatio: Double {
        if let size = player.activeVideoPlayer?.currentItem?.presentationSize,
           size.width > 0, size.height > 0 {
            return Double(size.width / size.height)
        }
        return 16.0 / 9.0
    }

    private var musicVideoLayout: some View {
        GeometryReader { geo in
            let isLandscape = geo.size.width > geo.size.height
            let square = player.settings.videoAspectSquare
            if isLandscape {
                HStack(spacing: 16) {
                    musicVideoStage(
                        maxWidth: max(180, geo.size.width * 0.54 - 24),
                        maxHeight: max(160, geo.size.height - 28),
                        square: square
                    )
                    .frame(width: geo.size.width * 0.54, height: geo.size.height)

                    VStack(spacing: 0) {
                        Spacer(minLength: 8)
                        defaultCreditsRow
                            .padding(.bottom, 6)
                        ThinScrubberRow(
                            player: player,
                            showQualityLabel: true,
                            showTotalDuration: player.settings.showTotalDuration,
                            reduceMotion: reduceMotion,
                            hapticEnabled: hapticsEnabled,
                            onTapQuality: { showAudioPipeline = true },
                            onTapSleepTimer: { showSleepTimer = true },
                            onToggleDurationMode: { player.settings.showTotalDuration.toggle() }
                        )
                        defaultTransportRow(compact: true)
                            .padding(.vertical, 8)
                        playerActionRow
                        Spacer(minLength: 8)
                    }
                    .padding(.trailing, 20)
                }
            } else {
                VStack(spacing: 0) {
                    Spacer(minLength: 32)

                    musicVideoStage(
                        maxWidth: max(180, geo.size.width - 32),
                        maxHeight: max(180, geo.size.height * 0.48),
                        square: square
                    )
                    .padding(.horizontal, 16)

                    if player.settings.showNerdStats {
                        nerdStatsStrip
                            .padding(.top, 10)
                    }

                    Spacer(minLength: 14)

                    VStack(spacing: 0) {
                        defaultCreditsRow
                            .padding(.bottom, 6)
                        defaultInlineLyricsSlot
                        ThinScrubberRow(
                            player: player,
                            showQualityLabel: true,
                            showTotalDuration: player.settings.showTotalDuration,
                            reduceMotion: reduceMotion,
                            hapticEnabled: hapticsEnabled,
                            onTapQuality: { showAudioPipeline = true },
                            onTapSleepTimer: { showSleepTimer = true },
                            onToggleDurationMode: { player.settings.showTotalDuration.toggle() }
                        )

                        if player.settings.hideVolumeBar {
                            Spacer(minLength: 10)
                            defaultTransportRow(compact: false)
                            Spacer(minLength: 10)
                        } else {
                            defaultTransportRow(compact: false)
                                .padding(.vertical, 12)
                            ThinVolumeRow(hapticEnabled: hapticsEnabled)
                                .padding(.bottom, 8)
                        }

                        playerActionRow
                    }
                    .padding(.horizontal, 24)
                }
                .padding(.bottom, 12)
            }
        }
    }

    @ViewBuilder
    private func musicVideoStage(maxWidth: CGFloat, maxHeight: CGFloat, square: Bool) -> some View {
        let fitted = VideoBoxLayoutMath.computeVideoBoxSize(
            maxWidth: Double(maxWidth),
            maxHeight: Double(maxHeight),
            videoAspect: activeVideoAspectRatio,
            square: square
        )
        ZStack(alignment: .bottomTrailing) {
            if let videoPlayer = player.activeVideoPlayer {
                MusicVideoPlayerView(
                    player: videoPlayer,
                    videoGravity: square ? .resizeAspectFill : .resizeAspect,
                    onReadyForDisplayChange: { ready in
                        isVideoReady = ready
                    }
                )
                .frame(width: fitted.width, height: fitted.height)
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
                    ReChordHaptics.tap(enabled: hapticsEnabled)
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                        player.settings.videoAspectSquare.toggle()
                    }
                }
                .offset(x: defaultSwipeState.offsetX * 0.55)
                .alternateTrackSwipe(
                    enabled: !hasBlockingOverlay,
                    reduceMotion: reduceMotion,
                    hapticEnabled: hapticsEnabled,
                    state: $defaultSwipeState,
                    onSkipNext: { player.skipNext(manual: true) },
                    onSkipPrevious: { player.skipPrevious() }
                )

                HStack(spacing: 8) {
                    Button {
                        ReChordHaptics.tap(enabled: hapticsEnabled)
                        withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                            player.settings.videoAspectSquare.toggle()
                        }
                    } label: {
                        Label(
                            square
                                ? ReChordL10n.string("video_aspect_original", fallback: "Original")
                                : ReChordL10n.string("video_aspect_square", fallback: "Square"),
                            systemImage: square ? "rectangle.arrowtriangle.2.outward" : "square"
                        )
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.black.opacity(0.62), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(square ? "Original video aspect" : "Square video aspect")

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
                .frame(width: fitted.width, height: fitted.height)
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }

    // MARK: - Shared Controls (Android PlayerControls.kt Parity)

    private var playbackQualityLabel: some View {
        AudioQualityTierBadge(
            format: player.activeFormat,
            fallbackFormatText: player.currentSong?.technicalBadgeText,
            isUpgrading: player.isUpgradingQuality,
            compact: false,
            reduceMotion: reduceMotion,
            hapticEnabled: hapticsEnabled,
            onTap: { showAudioPipeline = true }
        )
    }

    @ViewBuilder
    private var sleepTimerPill: some View {
        if let timerLabel = player.sleepTimerStatusLabel {
            Button {
                showSleepTimer = true
            } label: {
                Label(player.sleepTimerEndOfTrack ? ReChordL10n.string("after_this_song", fallback: "After this song") : timerLabel, systemImage: "moon.zzz.fill")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.84))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3.5)
                    .background(Color.white.opacity(0.12), in: Capsule())
            }
            .buttonStyle(.plain)
        }
    }

    /// Balanced 3-slot bottom dock matching Android `PlayerControls.kt` `PlayerActionRow`:
    /// When `showQueue` is active, center slot smoothly expands into the 3-mode Queue capsule (Shuffle · Repeat · Clear)!
    private var playerActionRow: some View {
        GeometryReader { geo in
            let compactInset = showQueue ? 8 : max(12, (geo.size.width - 88 - 128) / 4)

            HStack(spacing: 0) {
                // Left: Lyrics toggle
                Button {
                    ReChordHaptics.tap(enabled: hapticsEnabled)
                    showMusicVideo = false
                    showQueue = false
                    showLyrics.toggle()
                } label: {
                    Image(systemName: showLyrics ? "quote.bubble.fill" : "quote.bubble")
                        .font(.system(size: 21, weight: .medium))
                        .foregroundStyle(showLyrics ? .black : .white.opacity(0.74))
                        .frame(width: 35, height: 35)
                        .background(
                            showLyrics ? Color.white.opacity(0.90) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(showLyrics ? "Close Lyrics" : "Open Lyrics")

                Spacer(minLength: 0)

                // Center: Either animated 3-mode Queue capsule (Shuffle · Repeat · Clear) OR AirPlay Route Picker
                if showQueue {
                    HStack(spacing: 4) {
                        queueModePillButton(
                            systemImage: "shuffle",
                            isActive: player.queue.isShuffled,
                            accessibilityLabel: "Shuffle"
                        ) {
                            ReChordHaptics.tap(enabled: hapticsEnabled)
                            player.toggleShuffle()
                        }

                        queueModePillButton(
                            systemImage: player.queue.repeatMode == .one ? "repeat.1" : "repeat",
                            isActive: player.queue.repeatMode != .off,
                            accessibilityLabel: "Repeat"
                        ) {
                            ReChordHaptics.tap(enabled: hapticsEnabled)
                            player.cycleRepeatMode()
                        }

                        queueModePillButton(
                            systemImage: "infinity",
                            isActive: !player.settings.dontRepeatSongs,
                            accessibilityLabel: "Autoplay"
                        ) {
                            ReChordHaptics.tap(enabled: hapticsEnabled)
                            player.settings.dontRepeatSongs.toggle()
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.12), in: Capsule(style: .continuous))
                    .overlay(Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 0.75))
                    .transition(.scale(scale: 0.88).combined(with: .opacity))
                } else {
                    Button {
                        ReChordHaptics.tap(enabled: hapticsEnabled)
                        showAudioOutput = true
                    } label: {
                        Image(systemName: "airplayaudio")
                            .font(.system(size: 21, weight: .medium))
                            .foregroundStyle(showAudioOutput ? .black : .white.opacity(0.74))
                            .frame(width: 35, height: 35)
                            .background(
                                showAudioOutput ? Color.white.opacity(0.90) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(ReChordL10n.string("audio_output", fallback: "Audio output"))
                    .transition(.opacity)
                }

                Spacer(minLength: 0)

                // Right: Inline Queue toggle
                Button {
                    ReChordHaptics.tap(enabled: hapticsEnabled)
                    showLyrics = false
                    showMusicVideo = false
                    showQueue.toggle()
                } label: {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 21, weight: .medium))
                        .foregroundStyle(showQueue ? .black : .white.opacity(0.74))
                        .frame(width: 35, height: 35)
                        .background(
                            showQueue ? Color.white.opacity(0.90) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(showQueue ? "Close Queue" : "Up Next Queue")
            }
            .padding(.horizontal, compactInset)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.80), value: showQueue)
        }
        .frame(height: 44)
    }

    private func queueModePillButton(
        systemImage: String,
        isActive: Bool,
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(isActive ? .black : .white.opacity(0.76))
                .frame(width: 34, height: 30)
                .background(isActive ? Color.white : Color.clear, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
    }

    private func circularControlButton(
        systemImage: String,
        tint: Color,
        accessibilityLabel: String,
        extraScale: CGFloat = 1.0,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Circle()
                .fill(.white.opacity(0.14))
                .overlay(Circle().strokeBorder(.white.opacity(0.12), lineWidth: 0.75))
                .frame(width: 36, height: 36)
                .overlay(
                    Image(systemName: systemImage)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(tint)
                )
                .scaleEffect(extraScale)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(ScalePressButtonStyle())
        .accessibilityLabel(accessibilityLabel)
    }

    private func triggerSkipNudge(isNext: Bool) {
        guard !reduceMotion else { return }
        skipNudgeTask?.cancel()
        withAnimation(.spring(response: 0.16, dampingFraction: 0.56)) {
            if isNext { nextNudge = 6 } else { prevNudge = -6 }
        }
        skipNudgeTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            withAnimation(.spring(response: 0.28, dampingFraction: 0.72)) {
                if isNext { nextNudge = 0 } else { prevNudge = 0 }
            }
        }
    }

    private func triggerHeartPop() {
        guard !reduceMotion else { return }
        heartPopTask?.cancel()
        withAnimation(.spring(response: 0.20, dampingFraction: 0.45)) {
            heartPopScale = 1.24
        }
        heartPopTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled else { return }
            withAnimation(.spring(response: 0.28, dampingFraction: 0.72)) {
                heartPopScale = 1.0
            }
        }
    }
}

// MARK: - Lyrics Offset Adjustment Sheet (Upstream v1.32.0 Global + Per-Song Parity)

private enum LyricsOffsetScope: String, CaseIterable, Identifiable {
    case song
    case global

    var id: String { rawValue }
}

private struct LyricsOffsetSheet: View {
    let store: LyricsStore
    let settings: AppSettings
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    @State private var scope: LyricsOffsetScope = .song

    private var activeOffsetMs: Int64 {
        scope == .song ? store.songOffsetMs : store.globalOffsetMs
    }

    private func formatOffset(_ ms: Int64) -> String {
        if ms == 0 { return "0.00 s" }
        return String(format: "%+.2f s", Double(ms) / 1000.0)
    }

    private var combinedNote: String? {
        switch scope {
        case .song:
            guard store.globalOffsetMs != 0 else { return nil }
            let template = ReChordL10n.string(
                "lyrics_offset_global_combined",
                fallback: "All songs %1$@ · Total %2$@"
            )
            return String(format: template, formatOffset(store.globalOffsetMs), formatOffset(store.offsetMs))
        case .global:
            guard store.songOffsetMs != 0 else { return nil }
            let template = ReChordL10n.string(
                "lyrics_offset_song_combined",
                fallback: "This song %1$@ · Total %2$@"
            )
            return String(format: template, formatOffset(store.songOffsetMs), formatOffset(store.offsetMs))
        }
    }

    var body: some View {
        let colors = ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
        NavigationStack {
            VStack(spacing: 16) {
                Picker("Scope", selection: $scope) {
                    Text(ReChordL10n.string("lyrics_offset_scope_song", fallback: "This song"))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .tag(LyricsOffsetScope.song)
                    Text(ReChordL10n.string("lyrics_offset_scope_global", fallback: "All songs"))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .tag(LyricsOffsetScope.global)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 20)

                VStack(spacing: 4) {
                    Text(formatOffset(activeOffsetMs))
                        .font(.system(size: 32, weight: .bold).monospacedDigit())
                        .foregroundStyle(colors.onBackground)

                    if let combinedNote {
                        Text(combinedNote)
                            .font(.system(size: 12, weight: .medium).monospacedDigit())
                            .foregroundStyle(colors.onSurfaceVariant)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .padding(.horizontal, 16)
                    }
                }

                HStack(spacing: 8) {
                    offsetButton("-0.5s", delta: -500, colors: colors)
                    offsetButton("-0.1s", delta: -100, colors: colors)
                    offsetButton(ReChordL10n.string("reset", fallback: "Reset"), delta: nil, colors: colors)
                    offsetButton("+0.1s", delta: 100, colors: colors)
                    offsetButton("+0.5s", delta: 500, colors: colors)
                }
                .padding(.horizontal, 12)

                Text(
                    scope == .global
                        ? ReChordL10n.string(
                            "lyrics_offset_global_description",
                            fallback: "Applies to every song. Combines with any per-song adjustment."
                        )
                        : ReChordL10n.string(
                            "lyrics_offset_description",
                            fallback: "Adjust timing if synced lyrics appear ahead or behind the audio."
                        )
                )
                .font(.footnote)
                .foregroundStyle(colors.onSurfaceVariant)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            }
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(colors.background.ignoresSafeArea())
            .navigationTitle(ReChordL10n.string("lyrics_offset", fallback: "Lyrics offset"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(ReChordL10n.string("done", fallback: "Done")) { dismiss() }
                }
            }
        }
        .tint(colors.primary)
        .presentationDetents([.height(310)])
        .presentationDragIndicator(.visible)
        .onAppear {
            store.syncGlobalOffset(ms: settings.globalLyricsOffsetMs)
        }
    }

    private func offsetButton(_ label: String, delta: Int64?, colors: ReChordColors) -> some View {
        Button {
            if let delta {
                if scope == .song {
                    store.nudgeOffset(by: delta)
                } else {
                    store.nudgeGlobalOffset(by: delta, settings: settings)
                }
            } else {
                if scope == .song {
                    store.resetOffset()
                } else {
                    store.resetGlobalOffset(settings: settings)
                }
            }
        } label: {
            Text(label)
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .lineLimit(1)
                .truncationMode(.tail)
                .minimumScaleFactor(0.85)
                .foregroundStyle(colors.onBackground)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 6)
                .padding(.vertical, 10)
                .background(colors.surfaceVariant, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - ThinSlider Progress Scrubber (44pt Hit Target, Shimmer, Haptics, Tappable Duration & Badges)

private struct ThinScrubberRow: View {
    let player: ReChordPlayerEngine
    let showQualityLabel: Bool
    let showTotalDuration: Bool
    let reduceMotion: Bool
    let hapticEnabled: Bool
    let onTapQuality: () -> Void
    let onTapSleepTimer: () -> Void
    let onToggleDurationMode: () -> Void

    @Environment(\.nowPlayingSheetGestureState) private var sheetGestureState
    @GestureState private var isDragging = false
    @State private var scrubGestureToken = UUID()
    @State private var dragFraction: Double = 0
    @State private var shimmerPhase: CGFloat = -0.5

    var body: some View {
        let duration = max(0, player.clock.duration.isFinite ? player.clock.duration : 0)
        let rawCurrent = player.clock.currentTime.isFinite ? player.clock.currentTime : 0
        let current = isDragging ? (duration * dragFraction) : rawCurrent
        let progress = duration > 0 ? min(1, max(0, current / duration)) : 0
        let remaining = max(0, duration - current)

        VStack(spacing: 0) {
            GeometryReader { geo in
                let trackHeight: CGFloat = isDragging ? 10 : 6
                ZStack(alignment: .leading) {
                    Capsule(style: .continuous)
                        .fill(.white.opacity(0.22))
                        .frame(height: trackHeight)

                    if player.isBuffering && !reduceMotion {
                        Capsule(style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [.clear, .white.opacity(0.45), .clear],
                                    startPoint: UnitPoint(x: shimmerPhase, y: 0.5),
                                    endPoint: UnitPoint(x: shimmerPhase + 0.5, y: 0.5)
                                )
                            )
                            .frame(height: trackHeight)
                            .onAppear {
                                shimmerPhase = -0.5
                                withAnimation(.linear(duration: 1.1).repeatForever(autoreverses: false)) {
                                    shimmerPhase = 1.2
                                }
                            }
                            .onDisappear {
                                shimmerPhase = -0.5
                            }
                    }

                    Capsule(style: .continuous)
                        .fill(.white.opacity(isDragging ? 1.0 : 0.88))
                        .frame(width: max(trackHeight, geo.size.width * progress), height: trackHeight)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .updating($isDragging) { _, state, _ in
                            guard duration > 0, sheetGestureState?.isSheetDragging != true else { return }
                            if !state {
                                ReChordHaptics.tap(enabled: hapticEnabled)
                            }
                            state = true
                        }
                        .onChanged { value in
                            guard duration > 0, sheetGestureState?.isSheetDragging != true else {
                                sheetGestureState?.setChildGestureActive(false, token: scrubGestureToken)
                                return
                            }
                            sheetGestureState?.setChildGestureActive(true, token: scrubGestureToken)
                            dragFraction = min(1, max(0, Double(value.location.x / max(1, geo.size.width))))
                        }
                        .onEnded { value in
                            sheetGestureState?.setChildGestureActive(false, token: scrubGestureToken)
                            guard duration > 0, sheetGestureState?.isSheetDragging != true else { return }
                            let frac = min(1, max(0, Double(value.location.x / max(1, geo.size.width))))
                            player.seek(to: duration * frac)
                        }
                )
                .onChange(of: isDragging) { _, nowDragging in
                    if nowDragging && sheetGestureState?.isSheetDragging != true {
                        sheetGestureState?.setChildGestureActive(true, token: scrubGestureToken)
                    } else {
                        sheetGestureState?.setChildGestureActive(false, token: scrubGestureToken)
                    }
                }
                .onDisappear {
                    sheetGestureState?.setChildGestureActive(false, token: scrubGestureToken)
                }
                .animation(.easeOut(duration: 0.14), value: isDragging)
            }
            .frame(height: 44)
            .padding(.vertical, -10)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Playback position")
            .accessibilityValue("\(Self.formatTime(current)) of \(Self.formatTime(duration))")
            .accessibilityAdjustableAction { direction in
                guard duration > 0 else { return }
                let step = max(5.0, min(15.0, duration * 0.05))
                switch direction {
                case .increment:
                    player.seek(to: min(duration, rawCurrent + step))
                case .decrement:
                    player.seek(to: max(0, rawCurrent - step))
                @unknown default:
                    break
                }
            }

            HStack(alignment: .center, spacing: 6) {
                Text(Self.formatTime(current))
                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.58))

                Spacer(minLength: 4)

                if showQualityLabel {
                    HStack(spacing: 6) {
                        AudioQualityTierBadge(
                            format: player.activeFormat,
                            fallbackFormatText: player.currentSong?.technicalBadgeText,
                            isUpgrading: player.isUpgradingQuality,
                            compact: true,
                            reduceMotion: reduceMotion,
                            hapticEnabled: hapticEnabled,
                            onTap: onTapQuality
                        )

                        if let timerLabel = player.sleepTimerStatusLabel {
                            Button(action: onTapSleepTimer) {
                                Label(player.sleepTimerEndOfTrack ? "End" : timerLabel, systemImage: "moon.zzz.fill")
                                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.84))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2.5)
                                    .background(Color.white.opacity(0.12), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    Spacer(minLength: 4)
                }

                // Tappable right timestamp toggles remaining ↔ total duration
                Button(action: onToggleDurationMode) {
                    Text(showTotalDuration ? Self.formatTime(duration) : "-\(Self.formatTime(remaining))")
                        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.58))
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Toggle remaining or total duration")
            }
            .padding(.top, 2)
        }
    }

    private static func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "0:00" }
        let total = ReChordSafeMath.safeInt(seconds.rounded(.down), min: 0, max: 359_999)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// ThinVolumeRow & SystemVolumeBridge live in AirPlayRoutePicker.swift (shared with AudioOutputSheet).

// MARK: - Dynamic 4-Blob Mesh Backdrop (Android MeshGradient.kt Parity)

@MainActor
public final class MeshBackdropCache: NSObject {
    public static let shared = MeshBackdropCache(maxEntries: 8)

    private struct Key: Hashable {
        let b1: UInt32
        let b2: UInt32
        let b3: UInt32
        let b4: UInt32
        let base: UInt32
    }

    private let maxEntries: Int
    private var entries: [Key: CGImage] = [:]
    private var order: [Key] = []

    init(maxEntries: Int = 8) {
        self.maxEntries = max(1, maxEntries)
        super.init()
        #if canImport(UIKit)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleMemoryWarning),
            name: UIApplication.didReceiveMemoryWarningNotification,
            object: nil
        )
        #endif
    }

    deinit {
        #if canImport(UIKit)
        NotificationCenter.default.removeObserver(self)
        #endif
    }

    #if canImport(UIKit)
    @objc private func handleMemoryWarning() {
        purgeAll()
    }
    #endif

    public func purgeAll() {
        entries.removeAll(keepingCapacity: false)
        order.removeAll(keepingCapacity: false)
    }

    func backdropImage(for tint: ArtworkTintSample) -> CGImage? {
        let key = Key(
            b1: Self.pack(tint.blob1Red, tint.blob1Green, tint.blob1Blue),
            b2: Self.pack(tint.blob2Red, tint.blob2Green, tint.blob2Blue),
            b3: Self.pack(tint.blob3Red, tint.blob3Green, tint.blob3Blue),
            b4: Self.pack(tint.blob4Red, tint.blob4Green, tint.blob4Blue),
            base: Self.pack(tint.meshBaseRed, tint.meshBaseGreen, tint.meshBaseBlue)
        )
        if let cached = entries[key] {
            if let idx = order.firstIndex(of: key) {
                order.remove(at: idx)
            }
            order.append(key)
            return cached
        }
        guard let image = Self.renderBackdrop(for: tint) else { return nil }
        entries[key] = image
        order.append(key)
        while order.count > maxEntries {
            let evicted = order.removeFirst()
            entries.removeValue(forKey: evicted)
        }
        return image
    }

    private static func pack(_ r: Double, _ g: Double, _ b: Double) -> UInt32 {
        let ri = UInt32(max(0, min(255, Int((r * 255.0).rounded()))))
        let gi = UInt32(max(0, min(255, Int((g * 255.0).rounded()))))
        let bi = UInt32(max(0, min(255, Int((b * 255.0).rounded()))))
        return (ri << 16) | (gi << 8) | bi
    }

    /// Pre-rasterizes the 4 smootherStep radial blobs + dimmed base + top-to-bottom vignette into
    /// a compact 160x240 sRGB CGImage (~150 KB VRAM, < 0.5 ms CPU) so GPU never runs a 64pt full-screen blur.
    private static func renderBackdrop(for tint: ArtworkTintSample) -> CGImage? {
        let width = 160
        let height = 240
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 255, count: bytesPerRow * height)

        // Anchors scaled identically to the former .scaleEffect(1.3) around (0.5, 0.5)
        let anchors: [(Double, Double)] = [
            (0.20, 0.25),
            (0.80, 0.20),
            (0.75, 0.80),
            (0.25, 0.75),
        ]
        let blobs: [(Double, Double, Double)] = [
            (tint.blob1Red, tint.blob1Green, tint.blob1Blue),
            (tint.blob2Red, tint.blob2Green, tint.blob2Blue),
            (tint.blob3Red, tint.blob3Green, tint.blob3Blue),
            (tint.blob4Red, tint.blob4Green, tint.blob4Blue),
        ]
        // Effective blur-softened radius in aspect-normalized space
        let aspect = Double(width) / Double(height)
        let invRadius = 1.0 / 0.88
        let blobAlpha = 0.82

        for y in 0..<height {
            let ny = (Double(y) + 0.5) / Double(height)
            // Inverse of 1.3 scale around center (0.5, 0.5)
            let sy = 0.5 + (ny - 0.5) / 1.3
            // Top-to-bottom readability vignette (0.10 -> 0.38 black overlay)
            let vignetteKeep = 1.0 - (0.10 + 0.28 * ny)
            let rowOffset = y * bytesPerRow

            for x in 0..<width {
                let nx = (Double(x) + 0.5) / Double(width)
                let sx = 0.5 + (nx - 0.5) / 1.3

                var r = tint.meshBaseRed
                var g = tint.meshBaseGreen
                var b = tint.meshBaseBlue

                for i in 0..<4 {
                    let dx = (sx - anchors[i].0) * aspect
                    let dy = sy - anchors[i].1
                    let d = (dx * dx + dy * dy).squareRoot() * invRadius
                    if d < 1.0 {
                        let s = d * d * d * (d * (d * 6.0 - 15.0) + 10.0)
                        let a = blobAlpha * (1.0 - s)
                        let invA = 1.0 - a
                        r = blobs[i].0 * a + r * invA
                        g = blobs[i].1 * a + g * invA
                        b = blobs[i].2 * a + b * invA
                    }
                }

                r *= vignetteKeep
                g *= vignetteKeep
                b *= vignetteKeep

                let idx = rowOffset + x * 4
                pixels[idx] = UInt8(max(0, min(255, Int(r * 255.0))))
                pixels[idx + 1] = UInt8(max(0, min(255, Int(g * 255.0))))
                pixels[idx + 2] = UInt8(max(0, min(255, Int(b * 255.0))))
                pixels[idx + 3] = 255
            }
        }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let data = Data(pixels)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }
}

private struct DynamicMeshBackdropView: View {
    let tint: ArtworkTintSample
    let reduceBlur: Bool

    var body: some View {
        Group {
            if reduceBlur {
                ZStack {
                    LinearGradient(
                        colors: [tint.blob1, tint.blob2, tint.blob3, tint.meshBase],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    LinearGradient(
                        colors: [Color.black.opacity(0.14), Color.black.opacity(0.42)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
            } else if let meshImage = MeshBackdropCache.shared.backdropImage(for: tint) {
                Image(decorative: meshImage, scale: 1.0)
                    .resizable()
                    .interpolation(.high)
            } else {
                tint.meshBase
            }
        }
    }
}

// MARK: - Live Lyric Preview Line (Smooth Crossfade via .id)

private struct InlineLiveLyricLine: View {
    let clock: PlaybackClock
    let lyrics: LyricsResult
    let offsetMs: Int64
    let fontSize: CGFloat
    let lineLimit: Int
    let accentColor: Color
    let reduceMotion: Bool

    var body: some View {
        let posMs = ReChordSafeMath.safeRoundedInt64(clock.currentTime * 1_000.0, min: 0, max: 86_400_000 * 7)
        let activeIdx = lyrics.activeLineIndex(at: posMs, offsetMs: offsetMs)
        let activeLine = activeIdx.flatMap { $0 < lyrics.lines.count ? lyrics.lines[$0] : nil }
        let lineText = (activeLine?.isGap == false) ? (activeLine?.text ?? "") : ""

        ZStack(alignment: .leading) {
            if !lineText.isEmpty {
                Text(lineText)
                    .font(.system(size: fontSize, weight: .semibold))
                    .foregroundStyle(accentColor.opacity(0.90))
                    .lineLimit(lineLimit)
                    .id(activeIdx ?? -1)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: activeIdx)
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
/// Clips only the trailing boundary toward the landscape controls column when `enabled` is true,
/// leaving top, bottom, and leading edges unclipped (matching Android `landscapeReelBounds`).
/// Keeps a stable `Shape` type across Portrait ↔ Landscape so SwiftUI never tears down the stage.
private struct LandscapeStageTrailingClip: Shape {
    var enabled: Bool = true
    var trailingAllowance: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let bleed: CGFloat = 1200
        let trailing = enabled ? trailingAllowance : bleed
        return Path(
            CGRect(
                x: -bleed,
                y: -bleed,
                width: rect.width + bleed + trailing,
                height: rect.height + bleed * 2
            )
        )
    }
}

// MARK: - Isolated Top Drag Handle & Standalone Presentation Modifiers

/// Isolated subview so 120Hz `sheetController.offsetY` updates animate only the top pill
/// without forcing a full rebuild of `NowPlayingView.body`.
private struct NowPlayingTopDragHandle<DragG: Gesture>: View {
    let sheetController: NowPlayingSheetController?
    let sheetGestureState: NowPlayingSheetGestureState
    let fallbackDismissOffset: CGFloat
    let reduceMotion: Bool
    let isBlocked: Bool
    let onDismissTap: () -> Void
    let dragGesture: DragG

    var body: some View {
        let dragging = (sheetController?.isDragging ?? false) || sheetGestureState.isSheetDragging
        let offset = Double(sheetController?.offsetY ?? fallbackDismissOffset)
        let pillWidth = CGFloat(
            NowPlayingSheetMotionMath.pillWidth(
                offset: offset,
                isDragging: dragging,
                reduceMotion: reduceMotion
            )
        )
        let pillOpacity = NowPlayingSheetMotionMath.pillOpacity(
            offset: offset,
            isDragging: dragging,
            reduceMotion: reduceMotion
        )

        ZStack(alignment: .top) {
            Capsule(style: .continuous)
                .fill(.white.opacity(pillOpacity))
                .frame(width: pillWidth, height: CGFloat(NowPlayingSheetMotionMath.pillHeight))
                .shadow(color: .black.opacity(0.28), radius: 2, y: 1)
                .padding(.top, 10)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: dragging)
        }
        .frame(width: 156, height: 44, alignment: .top)
        .contentShape(Rectangle())
        .onTapGesture {
            guard !isBlocked else { return }
            onDismissTap()
        }
        .highPriorityGesture(dragGesture, isEnabled: !isBlocked)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Close Now Playing")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            guard !isBlocked else { return }
            onDismissTap()
        }
    }
}

/// Applies `.preferredColorScheme(.dark)` only when `NowPlayingView` is presented standalone
/// (e.g., macOS sheet) so an in-tree `NowPlayingSheetHost` sibling never overrides `ReChordRootView`'s
/// Light Mode preference.
private struct StandaloneDarkSchemeModifier: ViewModifier {
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.preferredColorScheme(.dark)
        } else {
            content
        }
    }
}

#if os(iOS)
/// Applies `.statusBarHidden` only when `NowPlayingView` is presented standalone so
/// `ReChordRootView` remains the sole `.statusBarHidden` preference owner on iOS.
private struct StandaloneStatusBarHiddenModifier: ViewModifier {
    let enabled: Bool
    let hidden: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.statusBarHidden(hidden)
        } else {
            content
        }
    }
}
#endif


