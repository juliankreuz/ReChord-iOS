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
import ReChordDesignSystem
import SwiftUI

struct RelatedBrowseRequest: Identifiable {
    let id = UUID()
    let title: String
    let query: String
}

struct SharePayload: Identifiable {
    let id = UUID()
    let text: String
}

struct NowPlayingFolderRequest: Identifiable {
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
    public let makeListenTogetherSheet: ((@escaping () -> Void) -> AnyView)?
    public let makeTagEditorSheet: ((Song, @escaping () -> Void) -> AnyView)?

    @Environment(\.dismiss) var dismiss
    @Environment(\.scenePhase) var scenePhase
    @Environment(\.rechordReduceDynamicBlur) var envReduceDynamicBlur
    @Environment(\.rechordSystemColorScheme) var systemColorScheme
    @Environment(\.accessibilityReduceMotion) var systemReduceMotion
    @Environment(\.nowPlayingSheetSafeAreaInsets) var sheetSafeAreaInsets

    @State var showAudioOutput = false
    @State var showAudioPipeline = false
    @State var showListenTogether = false
    @State var showEqualizer = false
    @State var showSpeedPitch = false
    @State var showQueue = false
    @State var showLyrics = false
    @State var showMusicVideo = false
    @State var isVideoReady = false
    @State var lastVideoTrackId: String?
    @State var showSleepTimer = false
    @State var showSongInfo = false
    @State var showLyricsOffsetSheet = false
    @State var showLayoutPicker = false
    @State var showContextMenu = false
    @State var showAutoMixOverview = false
    @State var editingTagSong: Song?
    @State var pendingTagEditSong: Song?
    @State var playlistPickerSong: Song?
    @State var webdavUploadSong: Song?
    @State var changeArtworkSong: Song?
    @State var saveLyricsSong: Song?
    @State var openFolderRequest: NowPlayingFolderRequest?
    @State var pendingDeleteSong: Song?
    @State var actionErrorMessage: String?
    @State var artworkReloadNonce: UInt64 = 0
    @State var relatedBrowse: RelatedBrowseRequest?
    @State var sharePayload: SharePayload?
    @State var infoSongOverride: Song?

    @State var lyricsStore = LyricsStore()
    @State var tintSample: ArtworkTintSample = .neutral
    @State var defaultArtLoaded = false
    @State var defaultArtAspect: Double = 1.0
    @State var defaultCanvasReady = false
    @State var canvasControlsHidden = false
    @State var canvasAutoHideNonce: UInt64 = 0
    @State var sheetGestureState = NowPlayingSheetGestureState()
    @GestureState var isHandleDragAlive = false
    @GestureState var isBodyDragAlive = false
    @State var fallbackDismissOffset: CGFloat = 0
    @State var defaultSwipeState = TrackSwipeState()
    @State var prevNudge: CGFloat = 0
    @State var nextNudge: CGFloat = 0
    @State var heartPopScale: CGFloat = 1.0
    @State var skipNudgeTask: Task<Void, Never>?
    @State var heartPopTask: Task<Void, Never>?
    @State var alternatePortraitCreditsTopY: CGFloat? = nil
    @State var vinylSkipDirection: Int = 0
    @State var vinylSkipNonce: UInt64 = 0

    public init(
        player: ReChordPlayerEngine,
        online: OnlineMusicStore? = nil,
        listenTogether: ListenTogetherStore? = nil,
        library: LocalLibraryStore? = nil,
        remoteLibraries: RemoteLibraryStore? = nil,
        sheetController: NowPlayingSheetController? = nil,
        onDismiss: (() -> Void)? = nil,
        makeListenTogetherSheet: ((@escaping () -> Void) -> AnyView)? = nil,
        makeTagEditorSheet: ((Song, @escaping () -> Void) -> AnyView)? = nil
    ) {
        self.player = player
        self.online = online
        self.listenTogether = listenTogether
        self.library = library
        self.remoteLibraries = remoteLibraries
        self.sheetController = sheetController
        self.onDismiss = onDismiss
        self.makeListenTogetherSheet = makeListenTogetherSheet
        self.makeTagEditorSheet = makeTagEditorSheet
    }

    var skin: NowPlayingSkin {
        player.settings.nowPlayingSkin
    }

    var reduceMotion: Bool {
        systemReduceMotion || player.settings.reduceAnimation || player.settings.highPerformanceMode
    }

    var reduceBlur: Bool {
        envReduceDynamicBlur || player.settings.reduceDynamicBlur || player.settings.highPerformanceMode
    }

    var isLiked: Bool {
        player.settings.isLiked(player.currentSong)
    }

    var hapticsEnabled: Bool {
        player.settings.hapticFeedback
    }

    var shouldRunSpectrum: Bool {
        let posterNeeds = skin == .poster && player.settings.posterVisualizer
        let speakerNeeds = skin == .speaker && player.settings.speakerMoveWithMusic && !reduceMotion
        return (posterNeeds || speakerNeeds) && !showLyrics && !showMusicVideo && !showQueue
    }

    var canShowAnimatedCoverArt: Bool {
        player.settings.appMode != .localOnly
            && player.settings.animatedCoverArt
            && !reduceMotion
            && !showLyrics
            && !showQueue
            && !showMusicVideo
    }

    var isCanvasPausedForTransition: Bool {
        sheetController?.isDockFlightVisible == true
            || sheetController?.isClosing == true
            || sheetController?.isDragging == true
    }

    var playbackOriginText: String? {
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
                    onOpenListenTogether: (listenTogether != nil && makeListenTogetherSheet != nil) ? { showListenTogether = true } : nil,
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
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase != .active {
                settleInterruptedSheetDragIfNeeded(force: true)
            }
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
            let currentTrackId = player.currentSong?.id
            if currentTrackId != lastVideoTrackId {
                lastVideoTrackId = currentTrackId
                if let song = player.currentSong,
                   song.isVideo,
                   !player.settings.preferAudioOnly,
                   !player.isInListenTogetherParty {
                    showMusicVideo = true
                } else if !player.hasActiveVideoTrack {
                    showMusicVideo = false
                    isVideoReady = false
                }
            }
            player.setVideoDisplayActive(showMusicVideo && !showLyrics && !showQueue)
            player.setSpectrumActive(shouldRunSpectrum)
            await updateBackdropTint(for: player.currentSong)
            if let nextTrack = player.queue.nextSong {
                await ArtworkCache.shared.prefetch(
                    forAudioURL: nextTrack.localURL,
                    remoteURL: nextTrack.effectiveThumbnailURL,
                    maxPixelSize: 1024
                )
            }
            if let prevTrack = player.queue.previousSong {
                await ArtworkCache.shared.prefetch(
                    forAudioURL: prevTrack.localURL,
                    remoteURL: prevTrack.effectiveThumbnailURL,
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
            if listenTogether != nil, let makeListenTogetherSheet {
                makeListenTogetherSheet {
                    showListenTogether = false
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
        .sheet(isPresented: $showSpeedPitch) {
            SpeedAndPitchSheet(player: player)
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
        .sheet(isPresented: $showSongInfo, onDismiss: {
            if let pending = pendingTagEditSong {
                pendingTagEditSong = nil
                editingTagSong = pending
            }
        }) {
            if let song = infoSongOverride ?? player.currentSong {
                let canEdit = AudioTagEditor.canEditTags(for: song) && makeTagEditorSheet != nil
                SongInfoSheet(
                    song: song,
                    activeFormat: player.activeFormat,
                    onEditTags: canEdit ? {
                        pendingTagEditSong = song
                        showSongInfo = false
                    } : nil
                )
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
            if AudioTagEditor.canEditTags(for: song), let makeTagEditorSheet {
                makeTagEditorSheet(song) {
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
        .sheet(item: $saveLyricsSong) { song in
            SaveLocalLyricsSheet(
                song: song,
                library: library,
                lyricsStore: lyricsStore,
                isLocalOnlyMode: player.settings.appMode == .localOnly
            )
            .environment(\.rechordThemePreference, player.settings.preferredTheme)
            .environment(\.rechordReduceDynamicBlur, reduceBlur)
            .preferredColorScheme(player.settings.preferredTheme.resolvedColorScheme(systemFallback: systemColorScheme))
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

    func saveEmbeddedArtwork(_ jpegData: Data, for song: Song) async throws {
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

    var menuCallbacks: NowPlayingMenuCallbacks {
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
            onOpenSpeedPitch: { showSpeedPitch = true },
            onAddToPlaylist: (online != nil && isOnlineCatalogTrack && player.settings.appMode != .localOnly)
                ? { if let song { playlistPickerSong = song } }
                : nil,
            onUploadToWebDAV: (hasWebDAVServer && isLocalTrack && song?.isCueSplitTrack == false)
                ? { if let song { webdavUploadSong = song } }
                : nil,
            onEditTags: (canEditLocal && makeTagEditorSheet != nil) ? { if let song { editingTagSong = song } } : nil,
            onChangeArtwork: canEditLocal ? { if let song { changeArtworkSong = song } } : nil,
            onSaveLyrics: isLocalTrack ? { if let song { saveLyricsSong = song } } : nil,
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

}
