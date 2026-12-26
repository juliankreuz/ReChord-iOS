// ReChordUI — Universal SongActionsMenu (exact Android SongActionsMenu.kt group order),
// SleepTimerSheet, SongInfoSheet, and shared TopBarAccountButton.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordNetwork
import SwiftUI
#if os(iOS)
import UIKit
#endif

// MARK: - Top Bar Account / Settings Button (Android AppChromeBars.kt TopBarAccountButton parity)

/// Top-right Account / Settings button shown across root tabs (Settings is NEVER a bottom tab).
/// Shows the signed-in Google account's circular avatar photo (matching Android `TopBarAccountButton`),
/// supports vertical swipe to step between saved accounts/channels, and falls back to monochrome icon when signed out.
public struct TopBarSettingsButton: View {
    public let isSignedIn: Bool
    public let avatarURL: URL?
    public let colors: ReChordColors
    public let onSwipeProfile: ((Bool) -> Bool)?
    public let action: () -> Void

    @State private var swipeBounceOffset: CGFloat = 0

    public init(
        isSignedIn: Bool = false,
        avatarURL: URL? = nil,
        colors: ReChordColors,
        onSwipeProfile: ((Bool) -> Bool)? = nil,
        action: @escaping () -> Void
    ) {
        self.isSignedIn = isSignedIn
        self.avatarURL = avatarURL
        self.colors = colors
        self.onSwipeProfile = onSwipeProfile
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Group {
                if isSignedIn, let avatarURL {
                    SongArtworkView(
                        remoteURL: avatarURL,
                        size: 30,
                        cornerRadius: 15,
                        placeholderSymbol: "person.crop.circle.fill",
                        showBorder: false
                    )
                    .overlay(
                        Circle()
                            .stroke(colors.outline.opacity(0.65), lineWidth: 0.75)
                    )
                } else {
                    Image(systemName: isSignedIn ? "person.crop.circle.fill" : "gearshape")
                        .font(.system(size: isSignedIn ? 22 : 18, weight: .medium))
                        .foregroundStyle(colors.onBackground)
                }
            }
            .frame(width: 32, height: 32)
            .offset(y: swipeBounceOffset)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .simultaneousGesture(
            DragGesture(minimumDistance: 14)
                .onEnded { value in
                    guard isSignedIn, let onSwipeProfile else { return }
                    let dy = value.translation.height
                    guard abs(dy) > abs(value.translation.width), abs(dy) >= 18 else { return }
                    let forward = dy > 0
                    let stepped = onSwipeProfile(forward)
                    let nudge: CGFloat = forward ? (stepped ? 4 : 6) : (stepped ? -4 : -6)
                    withAnimation(.spring(response: 0.22, dampingFraction: 0.55)) {
                        swipeBounceOffset = nudge
                    }
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(140))
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.72)) {
                            swipeBounceOffset = 0
                        }
                    }
                }
        )
        .accessibilityLabel(isSignedIn ? "Account" : "Settings")
    }
}

// MARK: - Universal SongActionsMenu Content (Exact Android SongActionsMenu.kt Group Order)

/// Reusable menu items matching Android `SongActionsMenu.kt` exact group ordering.
/// Use inside `Menu { ... }` (for `⋯` buttons) or `.contextMenu { ... }` (for long-press rows).
public struct SongActionsMenuItems: View {
    public let song: Song
    public let player: ReChordPlayerEngine
    public let online: OnlineMusicStore?
    public let fromQueue: Bool
    public let isNowPlayingContext: Bool

    // Optional Now Playing / contextual callbacks
    public var onSelectSongs: (() -> Void)?
    public var onSelectSkin: ((NowPlayingSkin) -> Void)?
    public var onToggleVideoMode: (() -> Void)?
    public var isVideoModeActive: Bool
    public var onOpenEqualizer: (() -> Void)?
    public var onOpenSpeedPitch: (() -> Void)?
    public var onOpenAudioPipeline: (() -> Void)?
    public var isStopAfterTrack: Bool
    public var onStopAfterTrack: (() -> Void)?
    public var onRemoveFromQueue: (() -> Void)?
    public var onRemoveFromHistory: (() -> Void)?
    public var onAddToPlaylist: (() -> Void)?
    public var onRemoveFromPlaylist: (() -> Void)?
    public var onUploadToWebDAV: (() -> Void)?
    public var onEditTags: (() -> Void)?
    public var onChangeArtwork: (() -> Void)?
    public var onSaveLyrics: (() -> Void)?
    public var onRemoveFromLibrary: (() -> Void)?
    public var onDeleteFromDevice: (() -> Void)?
    public var onOpenAlbum: (() -> Void)?
    public var onOpenArtist: (() -> Void)?
    public var onOpenFolder: (() -> Void)?
    public var onOpenSongInfo: (() -> Void)?
    public var onOpenSleepTimer: (() -> Void)?
    public var onOpenAutoMixOverview: (() -> Void)?
    public var onLyricsOffset: (() -> Void)?
    public var onCopyDiagnosticLog: (() -> Void)?

    public init(
        song: Song,
        player: ReChordPlayerEngine,
        online: OnlineMusicStore? = nil,
        fromQueue: Bool = false,
        isNowPlayingContext: Bool = false,
        onSelectSongs: (() -> Void)? = nil,
        onSelectSkin: ((NowPlayingSkin) -> Void)? = nil,
        onToggleVideoMode: (() -> Void)? = nil,
        isVideoModeActive: Bool = false,
        onOpenEqualizer: (() -> Void)? = nil,
        onOpenSpeedPitch: (() -> Void)? = nil,
        onOpenAudioPipeline: (() -> Void)? = nil,
        isStopAfterTrack: Bool = false,
        onStopAfterTrack: (() -> Void)? = nil,
        onRemoveFromQueue: (() -> Void)? = nil,
        onRemoveFromHistory: (() -> Void)? = nil,
        onAddToPlaylist: (() -> Void)? = nil,
        onRemoveFromPlaylist: (() -> Void)? = nil,
        onUploadToWebDAV: (() -> Void)? = nil,
        onEditTags: (() -> Void)? = nil,
        onChangeArtwork: (() -> Void)? = nil,
        onSaveLyrics: (() -> Void)? = nil,
        onRemoveFromLibrary: (() -> Void)? = nil,
        onDeleteFromDevice: (() -> Void)? = nil,
        onOpenAlbum: (() -> Void)? = nil,
        onOpenArtist: (() -> Void)? = nil,
        onOpenFolder: (() -> Void)? = nil,
        onOpenSongInfo: (() -> Void)? = nil,
        onOpenSleepTimer: (() -> Void)? = nil,
        onOpenAutoMixOverview: (() -> Void)? = nil,
        onLyricsOffset: (() -> Void)? = nil,
        onCopyDiagnosticLog: (() -> Void)? = nil
    ) {
        self.song = song
        self.player = player
        self.online = online
        self.fromQueue = fromQueue
        self.isNowPlayingContext = isNowPlayingContext
        self.onSelectSongs = onSelectSongs
        self.onSelectSkin = onSelectSkin
        self.onToggleVideoMode = onToggleVideoMode
        self.isVideoModeActive = isVideoModeActive
        self.onOpenEqualizer = onOpenEqualizer
        self.onOpenSpeedPitch = onOpenSpeedPitch
        self.onOpenAudioPipeline = onOpenAudioPipeline
        self.isStopAfterTrack = isStopAfterTrack
        self.onStopAfterTrack = onStopAfterTrack
        self.onRemoveFromQueue = onRemoveFromQueue
        self.onRemoveFromHistory = onRemoveFromHistory
        self.onAddToPlaylist = onAddToPlaylist
        self.onRemoveFromPlaylist = onRemoveFromPlaylist
        self.onUploadToWebDAV = onUploadToWebDAV
        self.onEditTags = onEditTags
        self.onChangeArtwork = onChangeArtwork
        self.onSaveLyrics = onSaveLyrics
        self.onRemoveFromLibrary = onRemoveFromLibrary
        self.onDeleteFromDevice = onDeleteFromDevice
        self.onOpenAlbum = onOpenAlbum
        self.onOpenArtist = onOpenArtist
        self.onOpenFolder = onOpenFolder
        self.onOpenSongInfo = onOpenSongInfo
        self.onOpenSleepTimer = onOpenSleepTimer
        self.onOpenAutoMixOverview = onOpenAutoMixOverview
        self.onLyricsOffset = onLyricsOffset
        self.onCopyDiagnosticLog = onCopyDiagnosticLog
    }

    private var isOnlineCatalogTrack: Bool {
        song.isYouTubeTrack || song.sourceKind == .jiosaavn || song.sourceKind == .addon
    }

    private var hasEnabledUpgradeAddon: Bool {
        online?.addons.contains(where: \.enabled) == true
    }

    private var shareText: String {
        if song.isYouTubeTrack {
            return "https://music.youtube.com/watch?v=\(song.videoId)"
        }
        return "\(song.title) — \(song.artist)"
    }

    public var body: some View {
        // Group 1: Queue & Selection (matches Android SongActionsMenu.kt L250)
        if onSelectSongs != nil || onStopAfterTrack != nil || onRemoveFromQueue != nil {
            if let onSelectSongs {
                Button(action: onSelectSongs) {
                    Label(ReChordL10n.string("select_songs", fallback: "Select songs"), systemImage: "checkmark.circle")
                }
            }
            if let onStopAfterTrack {
                Button(action: onStopAfterTrack) {
                    Label(
                        isStopAfterTrack
                            ? ReChordL10n.string("cancel_stop_after_track", fallback: "Cancel stop after track")
                            : ReChordL10n.string("stop_after_this_track", fallback: "Stop after this track"),
                        systemImage: isStopAfterTrack ? "stop.circle.fill" : "stop.circle"
                    )
                }
            }
            if let onRemoveFromQueue {
                Button(role: .destructive, action: onRemoveFromQueue) {
                    Label(ReChordL10n.string("remove_from_queue", fallback: "Remove from Queue"), systemImage: "trash")
                }
            }
            Divider()
        }

        // Group 2: Now Playing Controls (Layout, Video Mode, Equalizer, Audio Pipeline)
        if isNowPlayingContext {
            if let onSelectSkin {
                Menu {
                    ForEach(NowPlayingSkin.allCases) { candidate in
                        Button {
                            onSelectSkin(candidate)
                        } label: {
                            Label(
                                candidate.displayName,
                                systemImage: player.settings.nowPlayingSkin == candidate ? "checkmark" : skinIcon(candidate)
                            )
                        }
                    }
                } label: {
                    Label(ReChordL10n.string("now_playing_layout", fallback: "Now Playing layout"), systemImage: "square.grid.2x2")
                }
            }

            if let onToggleVideoMode, player.hasActiveVideoTrack {
                Button(action: onToggleVideoMode) {
                    Label(
                        ReChordL10n.string("video_mode", fallback: "Video mode"),
                        systemImage: isVideoModeActive ? "music.note" : "play.rectangle"
                    )
                }
            }

            if let onOpenEqualizer {
                Button(action: onOpenEqualizer) {
                    Label("\(ReChordL10n.string("equalizer", fallback: "Equalizer")) · \(player.activeEqualizerStatusLabel)", systemImage: "slider.vertical.3")
                }
            }

            if let onOpenSpeedPitch {
                Button(action: onOpenSpeedPitch) {
                    Label("\(ReChordL10n.string("speed_pitch_title", fallback: "Speed & Pitch")) · \(player.activeSpeedPitchStatusLabel)", systemImage: "gauge.with.needle")
                }
            }

            if let onOpenAudioPipeline {
                Button(action: onOpenAudioPipeline) {
                    Label(ReChordL10n.string("audio_pipeline", fallback: "Audio Pipeline"), systemImage: "waveform.path.ecg")
                }
            }

            Divider()
        }

        // Group 3: Quick Actions (Like, Dislike for online, Share)
        let liked = player.settings.isLiked(song)
        Button {
            player.settings.toggleLike(song)
        } label: {
            Label(liked ? "Remove Like" : ReChordL10n.string("like", fallback: "Like"), systemImage: liked ? "heart.fill" : "heart")
        }

        if isOnlineCatalogTrack {
            let disliked = player.settings.isDisliked(song)
            Button {
                player.settings.toggleDislike(song)
            } label: {
                Label(disliked ? "Remove Dislike" : ReChordL10n.string("dislike", fallback: "Dislike"), systemImage: disliked ? "heart.slash.fill" : "heart.slash")
            }
        }

        ShareLink(item: shareText) {
            Label(ReChordL10n.string("share", fallback: "Share"), systemImage: "square.and.arrow.up")
        }

        // Group 4: Source & Version Actions (Upgrade Quality / Revert, Convert to Video / Audio)
        let isLocalOnly = player.settings.appMode == .localOnly
        let isUpgraded = player.isTrackUpgraded(song)
        let canToggleQuality = !isLocalOnly && song.localURL == nil && song.isYouTubeTrack
            && (isUpgraded || (hasEnabledUpgradeAddon && player.seamlessUpgradeResolver != nil))
        let canConvertMedia = !isLocalOnly && song.localURL == nil && song.isYouTubeTrack
            && player.trackVersionConverter != nil

        if canToggleQuality || canConvertMedia {
            Divider()
            if canToggleQuality {
                if isUpgraded {
                    Button {
                        player.revertToOriginal(for: song)
                    } label: {
                        Label(
                            ReChordL10n.string("revert_to_original", fallback: "Revert to original"),
                            systemImage: "arrow.uturn.backward"
                        )
                    }
                } else {
                    Button {
                        player.upgradeQuality(for: song)
                    } label: {
                        Label(
                            ReChordL10n.string("upgrade_quality", fallback: "Upgrade quality"),
                            systemImage: "sparkles"
                        )
                    }
                }
            }
            if canConvertMedia {
                let targetVideo = !song.isVideo
                Button {
                    Task {
                        _ = await player.convertTrackMediaMode(for: song, toVideo: targetVideo)
                    }
                } label: {
                    Label(
                        targetVideo
                            ? ReChordL10n.string("convert_to_video", fallback: "Convert to video")
                            : ReChordL10n.string("convert_to_audio", fallback: "Convert to audio"),
                        systemImage: targetVideo ? "play.rectangle" : "music.note"
                    )
                }
            }
        }

        Divider()

        // Group 5: Queue & Library Actions
        if !isLocalOnly, let onAddToPlaylist, online != nil, isOnlineCatalogTrack {
            Button(action: onAddToPlaylist) {
                Label(
                    ReChordL10n.string("add_to_playlist", fallback: "Add to playlist"),
                    systemImage: "text.badge.plus"
                )
            }
        }

        if let onRemoveFromPlaylist {
            Button(role: .destructive, action: onRemoveFromPlaylist) {
                Label(
                    ReChordL10n.string("remove_from_playlist", fallback: "Remove from this playlist"),
                    systemImage: "text.badge.minus"
                )
            }
        }

        if !isLocalOnly && isOnlineCatalogTrack {
            Button {
                startRadio(for: song)
            } label: {
                Label(ReChordL10n.string("start_radio", fallback: "Start radio"), systemImage: "dot.radiowaves.left.and.right")
            }
        }

        if !fromQueue {
            Button {
                player.playNext(song)
            } label: {
                Label(ReChordL10n.string("play_next", fallback: "Play next"), systemImage: "text.insert")
            }

            Button {
                player.addToQueue(song)
            } label: {
                Label(ReChordL10n.string("add_to_queue", fallback: "Add to queue"), systemImage: "text.append")
            }
        }

        if let online, isOnlineCatalogTrack || song.sourceKind == .download {
            let downloaded = online.downloads.localSong(for: song.videoId) != nil
            if downloaded {
                Button(role: .destructive) {
                    online.downloads.deleteDownload(videoId: song.videoId)
                } label: {
                    Label("Remove Download", systemImage: "trash")
                }
            } else if !isLocalOnly && isOnlineCatalogTrack {
                Button {
                    Task { try? await online.downloadTrack(song, settings: player.settings) }
                } label: {
                    Label(ReChordL10n.string("download", fallback: "Download"), systemImage: "arrow.down.circle")
                }
            }
        }

        if let onUploadToWebDAV, song.localURL != nil, !song.isCueSplitTrack {
            Button(action: onUploadToWebDAV) {
                Label(ReChordL10n.string("upload_to_webdav", fallback: "Upload to WebDAV"), systemImage: "icloud.and.arrow.up")
            }
        }

        if StreamAudioCacheStatus.shared.isCached(videoId: song.videoId) {
            Button(role: .destructive) {
                let vid = song.videoId
                Task { await StreamAudioCache.shared.remove(videoId: vid) }
            } label: {
                Label(ReChordL10n.string("remove_from_cache", fallback: "Remove from cache"), systemImage: "xmark.bin")
            }
        }

        if let onRemoveFromHistory {
            Button(role: .destructive, action: onRemoveFromHistory) {
                Label("Remove from History", systemImage: "clock.arrow.circlepath")
            }
        }

        if let onEditTags, AudioTagEditor.canEditTags(for: song) {
            Button(action: onEditTags) {
                Label(ReChordL10n.string("local_edit_tags", fallback: "Edit tags"), systemImage: "pencil")
            }
        }

        if let onChangeArtwork, AudioTagEditor.canEditTags(for: song) {
            Button(action: onChangeArtwork) {
                Label(ReChordL10n.string("change_artwork", fallback: "Change artwork"), systemImage: "photo")
            }
        }

        if let onSaveLyrics, song.localURL != nil {
            Button(action: onSaveLyrics) {
                Label(ReChordL10n.string("local_save_lyrics", fallback: "Save lyrics"), systemImage: "text.alignleft")
            }
        }

        if let onRemoveFromLibrary, song.localURL != nil {
            Button(action: onRemoveFromLibrary) {
                Label(ReChordL10n.string("remove_from_library", fallback: "Remove from library"), systemImage: "minus.circle")
            }
        }

        if let onDeleteFromDevice, song.localURL != nil, !song.isCueSplitTrack {
            Button(role: .destructive, action: onDeleteFromDevice) {
                Label(ReChordL10n.string("local_delete_from_device", fallback: "Delete from device"), systemImage: "trash")
            }
        }

        // Group 6: Navigation & Info (Open Album, Open Artist, Open Folder, Song Info)
        let hasFolderAction = onOpenFolder != nil && song.localURL != nil
        if onOpenAlbum != nil || onOpenArtist != nil || hasFolderAction || onOpenSongInfo != nil {
            Divider()
            if let onOpenAlbum, let album = song.albumName, !album.isEmpty {
                Button(action: onOpenAlbum) {
                    Label(ReChordL10n.string("open_album", fallback: "Open album"), systemImage: "square.stack")
                }
            }
            if let onOpenArtist, !song.artist.isEmpty {
                Button(action: onOpenArtist) {
                    Label(ReChordL10n.string("open_artist", fallback: "Open artist"), systemImage: "person.wave.2")
                }
            }
            if let onOpenFolder, song.localURL != nil {
                Button(action: onOpenFolder) {
                    Label(ReChordL10n.string("local_open_folder", fallback: "Open folder"), systemImage: "folder")
                }
            }
            if let onOpenSongInfo {
                Button(action: onOpenSongInfo) {
                    Label(ReChordL10n.string("song_info", fallback: "Song info"), systemImage: "info.circle")
                }
            }
        }

        // Group 7: Player Tools (Sleep Timer, AutoMix Overview, Lyrics Offset, Copy Log)
        if onOpenSleepTimer != nil || onOpenAutoMixOverview != nil || onLyricsOffset != nil || onCopyDiagnosticLog != nil {
            Divider()

            if let onOpenSleepTimer {
                let status = player.sleepTimerStatusLabel.map { " (\($0))" } ?? ""
                Button(action: onOpenSleepTimer) {
                    Label("\(ReChordL10n.string("sleep_timer", fallback: "Sleep timer"))\(status)", systemImage: "moon.zzz")
                }
            }

            if let onOpenAutoMixOverview {
                Button(action: onOpenAutoMixOverview) {
                    Label(ReChordL10n.string("automix_overview", fallback: "AutoMix overview"), systemImage: "waveform.path")
                }
            }

            if let onLyricsOffset {
                Button(action: onLyricsOffset) {
                    Label(ReChordL10n.string("lyrics_offset", fallback: "Lyrics offset"), systemImage: "slider.horizontal.3")
                }
            }

            if let onCopyDiagnosticLog {
                Button(action: onCopyDiagnosticLog) {
                    Label(ReChordL10n.string("copy_log", fallback: "Copy log"), systemImage: "doc.on.clipboard")
                }
            }
        }
    }

    private func startRadio(for seed: Song) {
        if let online, seed.sourceKind != .local {
            Task {
                let radioQueue = await online.fetchRadioQueue(
                    for: seed,
                    existingQueue: [seed],
                    limit: 25,
                    preferAudioOnly: player.settings.preferAudioOnly,
                    inParty: player.isInListenTogetherParty
                )
                let queue = radioQueue.isEmpty ? [seed] : radioQueue
                player.playCollection(queue, startIndex: 0, shuffle: false)
            }
        } else {
            player.playCollection([seed], startIndex: 0, shuffle: false)
        }
    }

    private func skinIcon(_ candidate: NowPlayingSkin) -> String {
        switch candidate {
        case .default: return "square.inset.filled"
        case .vinyl: return "opticaldisc"
        case .poster: return "photo"
        case .tapeDeck: return "recordingtape"
        case .speaker: return "hifispeaker"
        }
    }
}

/// Compact trailing `⋯` button placed on track rows across Home, Library, Local, Search, and Queue.
public struct SongRowOverflowButton: View {
    public let song: Song
    public let player: ReChordPlayerEngine
    public let online: OnlineMusicStore?
    public let fromQueue: Bool
    public let colors: ReChordColors
    public var onSelectSongs: (() -> Void)?
    public var isStopAfterTrack: Bool
    public var onStopAfterTrack: (() -> Void)?
    public var onRemoveFromQueue: (() -> Void)?
    public var onRemoveFromPlaylist: (() -> Void)?
    public var onRemoveFromHistory: (() -> Void)?
    public var onUploadToWebDAV: (() -> Void)?
    public var onEditTags: (() -> Void)?
    public var onChangeArtwork: (() -> Void)?
    public var onSaveLyrics: (() -> Void)?
    public var onRemoveFromLibrary: (() -> Void)?
    public var onDeleteFromDevice: (() -> Void)?
    public var onOpenAlbum: (() -> Void)?
    public var onOpenArtist: (() -> Void)?
    public var onOpenFolder: (() -> Void)?
    public var onOpenSongInfo: (() -> Void)?
    @State private var showPlaylistPicker = false

    public init(
        song: Song,
        player: ReChordPlayerEngine,
        online: OnlineMusicStore? = nil,
        fromQueue: Bool = false,
        colors: ReChordColors,
        onSelectSongs: (() -> Void)? = nil,
        isStopAfterTrack: Bool = false,
        onStopAfterTrack: (() -> Void)? = nil,
        onRemoveFromQueue: (() -> Void)? = nil,
        onRemoveFromPlaylist: (() -> Void)? = nil,
        onRemoveFromHistory: (() -> Void)? = nil,
        onUploadToWebDAV: (() -> Void)? = nil,
        onEditTags: (() -> Void)? = nil,
        onChangeArtwork: (() -> Void)? = nil,
        onSaveLyrics: (() -> Void)? = nil,
        onRemoveFromLibrary: (() -> Void)? = nil,
        onDeleteFromDevice: (() -> Void)? = nil,
        onOpenAlbum: (() -> Void)? = nil,
        onOpenArtist: (() -> Void)? = nil,
        onOpenFolder: (() -> Void)? = nil,
        onOpenSongInfo: (() -> Void)? = nil
    ) {
        self.song = song
        self.player = player
        self.online = online
        self.fromQueue = fromQueue
        self.colors = colors
        self.onSelectSongs = onSelectSongs
        self.isStopAfterTrack = isStopAfterTrack
        self.onStopAfterTrack = onStopAfterTrack
        self.onRemoveFromQueue = onRemoveFromQueue
        self.onRemoveFromPlaylist = onRemoveFromPlaylist
        self.onRemoveFromHistory = onRemoveFromHistory
        self.onUploadToWebDAV = onUploadToWebDAV
        self.onEditTags = onEditTags
        self.onChangeArtwork = onChangeArtwork
        self.onSaveLyrics = onSaveLyrics
        self.onRemoveFromLibrary = onRemoveFromLibrary
        self.onDeleteFromDevice = onDeleteFromDevice
        self.onOpenAlbum = onOpenAlbum
        self.onOpenArtist = onOpenArtist
        self.onOpenFolder = onOpenFolder
        self.onOpenSongInfo = onOpenSongInfo
    }

    public var body: some View {
        Menu {
            SongActionsMenuItems(
                song: song,
                player: player,
                online: online,
                fromQueue: fromQueue,
                isNowPlayingContext: false,
                onSelectSongs: onSelectSongs,
                isStopAfterTrack: isStopAfterTrack,
                onStopAfterTrack: onStopAfterTrack,
                onRemoveFromQueue: onRemoveFromQueue,
                onRemoveFromHistory: onRemoveFromHistory,
                onAddToPlaylist: (online != nil && song.sourceKind != .local) ? { showPlaylistPicker = true } : nil,
                onRemoveFromPlaylist: onRemoveFromPlaylist,
                onUploadToWebDAV: onUploadToWebDAV,
                onEditTags: onEditTags,
                onChangeArtwork: onChangeArtwork,
                onSaveLyrics: onSaveLyrics,
                onRemoveFromLibrary: onRemoveFromLibrary,
                onDeleteFromDevice: onDeleteFromDevice,
                onOpenAlbum: onOpenAlbum,
                onOpenArtist: onOpenArtist,
                onOpenFolder: onOpenFolder,
                onOpenSongInfo: onOpenSongInfo
            )
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(colors.onSurfaceVariant)
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("More actions for \(song.title)")
        .sheet(isPresented: $showPlaylistPicker) {
            if let online {
                PlaylistPickerSheet(songs: [song], online: online)
            }
        }
    }
}

// MARK: - Sleep Timer Sheet (Android SongActionsMenu.kt SleepTimerPicker Parity)

public struct SleepTimerSheet: View {
    public let player: ReChordPlayerEngine
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference
    @State private var customMinutes: Int = 20

    public init(player: ReChordPlayerEngine) {
        self.player = player
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    if let activeStatus = player.sleepTimerStatusLabel {
                        ReChordSettingsGroup(header: "Active Timer", colors: colors) {
                            ReChordSettingsRow(
                                icon: player.sleepTimerStopAfterEntryId != nil ? "stop.circle.fill" : "moon.zzz.fill",
                                title: player.sleepTimerStopAfterEntryId != nil
                                    ? ReChordL10n.string("stop_after_badge", fallback: "Stop after")
                                    : "Playback pauses in",
                                value: player.sleepTimerStopAfterTitle ?? activeStatus,
                                colors: colors
                            )
                            ReChordRowDivider(colors: colors)
                            Button {
                                player.cancelSleepTimer()
                                dismiss()
                            } label: {
                                Text("Turn Off Sleep Timer")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(ReChordPalette.accentRed)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 13)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    ReChordSettingsGroup(header: "Timer Options", colors: colors) {
                        ReChordSettingsToggleRow(
                            icon: "speaker.wave.2",
                            title: "Fade Out",
                            subtitle: "Gradually lower volume before pausing playback",
                            isOn: Binding(
                                get: { player.settings.sleepTimerFadeOut },
                                set: { player.settings.sleepTimerFadeOut = $0 }
                            ),
                            colors: colors
                        )
                    }

                    ReChordSettingsGroup(header: "Stop Playback", colors: colors) {
                        Button {
                            player.setSleepTimer(.endOfTrack)
                            dismiss()
                        } label: {
                            ReChordSettingsRow(
                                icon: "stop.circle",
                                title: "End of Current Track",
                                value: player.sleepTimerEndOfTrack ? "Active" : nil,
                                colors: colors
                            )
                        }
                        .buttonStyle(.plain)

                        ForEach(SleepTimerPreset.minuteOptions, id: \.self) { mins in
                            ReChordRowDivider(colors: colors)
                            Button {
                                player.setSleepTimer(.minutes(mins))
                                dismiss()
                            } label: {
                                ReChordSettingsRow(
                                    icon: "timer",
                                    title: "\(mins) Minutes",
                                    colors: colors
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    ReChordSettingsGroup(header: "Custom", colors: colors) {
                        HStack(spacing: 12) {
                            Image(systemName: "clock.badge.checkmark")
                                .font(.system(size: 17, weight: .regular))
                                .foregroundStyle(colors.onBackground)
                                .frame(width: 26, alignment: .center)

                            Stepper(value: $customMinutes, in: 1...240, step: 5) {
                                Text("\(customMinutes) min")
                                    .font(.system(size: 16, weight: .regular).monospacedDigit())
                                    .foregroundStyle(colors.onBackground)
                            }
                            .tint(colors.primary)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)

                        ReChordRowDivider(colors: colors)

                        Button {
                            player.setSleepTimer(.minutes(customMinutes))
                            dismiss()
                        } label: {
                            Text("Start Custom Timer")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(colors.onBackground)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 13)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.bottom, 24)
            }
            .background(colors.background.ignoresSafeArea())
            .navigationTitle("Sleep Timer")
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
        .presentationDetents([.medium, .large])
    }
}

// MARK: - Song Info Sheet (Android SongInfoDialog.kt Parity)

public struct SongInfoSheet: View {
    public let song: Song
    public let activeFormat: PlaybackAudioFormat?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.rechordThemePreference) private var themePreference

    public init(song: Song, activeFormat: PlaybackAudioFormat? = nil) {
        self.song = song
        self.activeFormat = activeFormat
    }

    private var colors: ReChordColors {
        ReChordColors.resolve(colorScheme: colorScheme, preference: themePreference)
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    HStack(spacing: 14) {
                        SongArtworkView(song: song, size: 68, cornerRadius: 10)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(song.title)
                                .font(.system(size: 17, weight: .bold))
                                .foregroundStyle(colors.onBackground)
                                .lineLimit(2)
                            Text(song.artist)
                                .font(.system(size: 14))
                                .foregroundStyle(colors.onSurfaceVariant)
                                .lineLimit(1)
                            if let album = song.albumName, !album.isEmpty {
                                Text(album)
                                    .font(.system(size: 13))
                                    .foregroundStyle(colors.onSurfaceVariant.opacity(0.85))
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 16)

                    ReChordSettingsGroup(header: "Track Details", colors: colors) {
                        infoRow("Source", value: song.sourceKind.rawValue.uppercased())
                        ReChordRowDivider(startInset: 16, colors: colors)
                        infoRow("Duration", value: song.formattedDuration)
                        if let year = song.year {
                            ReChordRowDivider(startInset: 16, colors: colors)
                            infoRow("Year", value: "\(year)")
                        }
                        if let track = song.trackNumber {
                            ReChordRowDivider(startInset: 16, colors: colors)
                            infoRow("Track #", value: "\(track)")
                        }
                    }

                    ReChordSettingsGroup(header: "Audio Stream", colors: colors) {
                        let codec = song.codecName ?? activeFormat?.codecName ?? "AAC"
                        infoRow("Codec", value: codec.uppercased())
                        if let rate = song.sampleRateHz ?? activeFormat?.sourceSampleRateHz {
                            ReChordRowDivider(startInset: 16, colors: colors)
                            infoRow("Sample Rate", value: String(format: "%.1f kHz", Double(rate) / 1000.0))
                        }
                        if let bits = song.bitDepth ?? activeFormat?.sourceBitDepth {
                            ReChordRowDivider(startInset: 16, colors: colors)
                            infoRow("Bit Depth", value: "\(bits)-bit")
                        }
                        if let kbps = song.bitrateKbps {
                            ReChordRowDivider(startInset: 16, colors: colors)
                            infoRow("Bitrate", value: "\(kbps) kbps")
                        }
                        if let rg = song.replayGainTrackDb {
                            ReChordRowDivider(startInset: 16, colors: colors)
                            infoRow("ReplayGain", value: String(format: "%+.1f dB", rg))
                        }
                    }

                    ReChordSettingsGroup(header: "Identifier", colors: colors) {
                        infoRow(
                            song.localURL != nil ? "File" : "Track ID",
                            value: song.localURL?.lastPathComponent ?? song.videoId
                        )
                    }
                }
                .padding(.bottom, 24)
            }
            .background(colors.background.ignoresSafeArea())
            .navigationTitle("Song Info")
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
        .presentationDetents([.medium, .large])
    }

    private func infoRow(_ title: String, value: String) -> some View {
        ReChordSettingsRow(title: title, value: value, colors: colors)
    }
}

/// Copies a clean diagnostic snapshot of current playback to the system clipboard.
@MainActor
public func copyPlaybackDiagnosticLog(player: ReChordPlayerEngine) {
    let songTitle = player.currentSong?.title ?? "None"
    let artist = player.currentSong?.artist ?? "—"
    let source = player.currentSong?.sourceKind.rawValue ?? "none"
    let fmt = player.activeFormat
    let assessment = player.fidelityAssessment
    let lines = [
        "ReChord iOS Diagnostic Snapshot (\(ReChordVersion.marketingVersion))",
        "Track: \(songTitle) — \(artist) [\(source)]",
        "Codec: \(fmt.codecName ?? "Unknown") · Source: \(fmt.sourceSampleRateHz ?? 0) Hz / \(fmt.sourceBitDepth ?? 0)-bit",
        "Output: \(fmt.outputPortName) (\(fmt.routeKind.displayName)) @ \(fmt.outputSampleRateHz ?? 0) Hz",
        "Fidelity Score: \(assessment.score)/100 (\(assessment.outputLabel))",
        "Pure Path: \(player.isEffectivePurePathActive ? (player.isAutoUsbPurePathActive ? "Auto (USB)" : "On") : "Off") · Direct Output: \(player.isDirectOutputGraphActive) · EQ: \(player.activeEqualizerStatusLabel)",
        "Video Available: \(player.hasActiveVideoTrack) · Skin: \(player.settings.nowPlayingSkin.displayName)",
    ].joined(separator: "\n")
    #if os(iOS)
    UIPasteboard.general.string = lines
    #endif
}
