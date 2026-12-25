// ReChordCore — Observable settings store (single source of truth for iOS preferences).
// Mirrors Android ReChord's complete 12-category Settings hierarchy.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Observation

/// Observable user settings persisted atomically to UserDefaults.
@MainActor
@Observable
public final class AppSettings {
    private let defaults: UserDefaults
    @ObservationIgnored
    private var lockedCorruptKeys: Set<String> = []

    /// Keys whose persisted JSON failed to decode at launch and are write-locked to prevent clobbering.
    public var corruptedKeys: Set<String> { lockedCorruptKeys }

    // MARK: - App Mode (Online & Local vs Local Only)
    public var appMode: AppMode {
        didSet { defaults.set(appMode.rawValue, forKey: Keys.appMode) }
    }

    // MARK: - Account & Scrobbling (non-secret preferences; tokens live exclusively in KeychainStore)
    public var listenBrainzEnabled: Bool {
        didSet { defaults.set(listenBrainzEnabled, forKey: Keys.listenBrainzEnabled) }
    }
    public var scrobblePrimaryArtistOnly: Bool {
        didSet { defaults.set(scrobblePrimaryArtistOnly, forKey: Keys.scrobblePrimaryArtistOnly) }
    }
    public var discordRpcEnabled: Bool {
        didSet { defaults.set(discordRpcEnabled, forKey: Keys.discordRpcEnabled) }
    }
    public var discordUsername: String {
        didSet { defaults.set(discordUsername, forKey: Keys.discordUsername) }
    }
    public var discordStatus: String {
        didSet { defaults.set(discordStatus, forKey: Keys.discordStatus) }
    }
    public var discordActivityKind: String {
        didSet { defaults.set(discordActivityKind, forKey: Keys.discordActivityKind) }
    }
    public var discordArtworkSource: String {
        didSet { defaults.set(discordArtworkSource, forKey: Keys.discordArtworkSource) }
    }
    public var discordShowOutputDevice: Bool {
        didSet { defaults.set(discordShowOutputDevice, forKey: Keys.discordShowOutputDevice) }
    }

    // MARK: - Audio Quality & Sources
    public var directSourceStream: Bool {
        didSet {
            defaults.set(directSourceStream, forKey: Keys.directSourceStream)
            if directSourceStream && seamlessQualityUpgrade {
                seamlessQualityUpgrade = false
            }
        }
    }
    public var seamlessQualityUpgrade: Bool {
        didSet {
            defaults.set(seamlessQualityUpgrade, forKey: Keys.seamlessQualityUpgrade)
            if seamlessQualityUpgrade && directSourceStream {
                directSourceStream = false
            }
        }
    }
    public var wifiAudioQuality: StreamingAudioQuality {
        didSet { defaults.set(wifiAudioQuality.rawValue, forKey: Keys.wifiAudioQuality) }
    }
    public var mobileAudioQuality: StreamingAudioQuality {
        didSet { defaults.set(mobileAudioQuality.rawValue, forKey: Keys.mobileAudioQuality) }
    }
    public var dolbyAtmosSpatial: Bool {
        didSet { defaults.set(dolbyAtmosSpatial, forKey: Keys.dolbyAtmosSpatial) }
    }
    public var jioSaavnEnabled: Bool {
        didSet { defaults.set(jioSaavnEnabled, forKey: Keys.jioSaavnEnabled) }
    }

    // MARK: - Downloads
    public var downloadQuality: DownloadQuality {
        didSet { defaults.set(downloadQuality.rawValue, forKey: Keys.downloadQuality) }
    }
    public var downloadWifiOnly: Bool {
        didSet { defaults.set(downloadWifiOnly, forKey: Keys.downloadWifiOnly) }
    }
    public var downloadSaveMode: DownloadSaveMode {
        didSet { defaults.set(downloadSaveMode.rawValue, forKey: Keys.downloadSaveMode) }
    }
    public var downloadFolderBookmarkData: Data? {
        didSet {
            if let data = downloadFolderBookmarkData {
                defaults.set(data, forKey: Keys.downloadFolderBookmarkData)
            } else {
                defaults.removeObject(forKey: Keys.downloadFolderBookmarkData)
            }
        }
    }
    public var downloadFolderDisplayName: String {
        didSet { defaults.set(downloadFolderDisplayName, forKey: Keys.downloadFolderDisplayName) }
    }
    public var downloadTemplate: String {
        didSet { defaults.set(downloadTemplate, forKey: Keys.downloadTemplate) }
    }
    public var downloadPlaylistTemplate: String {
        didSet { defaults.set(downloadPlaylistTemplate, forKey: Keys.downloadPlaylistTemplate) }
    }
    public var syncDownloadedPlaylists: Bool {
        didSet { defaults.set(syncDownloadedPlaylists, forKey: Keys.syncDownloadedPlaylists) }
    }
    public var autoDownloadLiked: Bool {
        didSet { defaults.set(autoDownloadLiked, forKey: Keys.autoDownloadLiked) }
    }

    // MARK: - Audio & CoreAudio Pure Path (Playback)
    public var purePathBitPerfect: Bool {
        didSet { defaults.set(purePathBitPerfect, forKey: Keys.purePathBitPerfect) }
    }
    /// Automatically engages Pure Path (DSP bypass) whenever an external USB DAC is connected,
    /// preserving the user's EQ & sound settings for Bluetooth, speaker, and wired headphones.
    public var usbDacAutoPurePath: Bool {
        didSet { defaults.set(usbDacAutoPurePath, forKey: Keys.usbDacAutoPurePath) }
    }
    public var nativeSampleRateMatching: Bool {
        didSet { defaults.set(nativeSampleRateMatching, forKey: Keys.nativeSampleRateMatching) }
    }
    public var enableDoP: Bool {
        didSet { defaults.set(enableDoP, forKey: Keys.enableDoP) }
    }
    public var replayGainEnabled: Bool {
        didSet {
            defaults.set(replayGainEnabled, forKey: Keys.replayGainEnabled)
            if replayGainEnabled && replayGainMode == .off {
                replayGainMode = .track
            } else if !replayGainEnabled && replayGainMode != .off {
                replayGainMode = .off
            }
        }
    }
    public var replayGainMode: ReplayGainMode {
        didSet {
            defaults.set(replayGainMode.rawValue, forKey: Keys.replayGainMode)
            let shouldEnable = replayGainMode != .off
            if replayGainEnabled != shouldEnable {
                replayGainEnabled = shouldEnable
            }
        }
    }
    public var replayGainPreampDb: Float {
        didSet { defaults.set(replayGainPreampDb, forKey: Keys.replayGainPreampDb) }
    }
    public var replayGainPreventClipping: Bool {
        didSet { defaults.set(replayGainPreventClipping, forKey: Keys.replayGainPreventClipping) }
    }
    public var crossfadeSeconds: Double {
        didSet { defaults.set(crossfadeSeconds, forKey: Keys.crossfadeSeconds) }
    }
    public var gaplessPlayback: Bool {
        didSet { defaults.set(gaplessPlayback, forKey: Keys.gaplessPlayback) }
    }
    public var skipSilence: Bool {
        didSet { defaults.set(skipSilence, forKey: Keys.skipSilence) }
    }
    public var audioNormalization: Bool {
        didSet { defaults.set(audioNormalization, forKey: Keys.audioNormalization) }
    }
    public var playResetsShuffle: Bool {
        didSet { defaults.set(playResetsShuffle, forKey: Keys.playResetsShuffle) }
    }
    public var continueNextAlbum: Bool {
        didSet { defaults.set(continueNextAlbum, forKey: Keys.continueNextAlbum) }
    }
    public var playbackFade: Bool {
        didSet { defaults.set(playbackFade, forKey: Keys.playbackFade) }
    }
    public var sleepTimerFadeOut: Bool {
        didSet { defaults.set(sleepTimerFadeOut, forKey: Keys.sleepTimerFadeOut) }
    }

    // MARK: - 12-Band Equalizer & Tone Pad
    public var eqEnabled: Bool {
        didSet { defaults.set(eqEnabled, forKey: Keys.eqEnabled) }
    }
    public var eqUseTonePad: Bool {
        didSet { defaults.set(eqUseTonePad, forKey: Keys.eqUseTonePad) }
    }
    public var eqBandsDb: [Float] {
        didSet { saveCodable(eqBandsDb, forKey: Keys.eqBandsDb) }
    }
    public var eqPreampDb: Float {
        didSet { defaults.set(eqPreampDb, forKey: Keys.eqPreampDb) }
    }
    public var eqAutoPreamp: Bool {
        didSet { defaults.set(eqAutoPreamp, forKey: Keys.eqAutoPreamp) }
    }
    public var eqToneX: Int {
        didSet { defaults.set(eqToneX, forKey: Keys.eqToneX) }
    }
    public var eqToneY: Int {
        didSet { defaults.set(eqToneY, forKey: Keys.eqToneY) }
    }
    public var eqToneFocused: Bool {
        didSet { defaults.set(eqToneFocused, forKey: Keys.eqToneFocused) }
    }
    public var eqLimiterEnabled: Bool {
        didSet { defaults.set(eqLimiterEnabled, forKey: Keys.eqLimiterEnabled) }
    }
    public var eqBalance: Float {
        didSet { defaults.set(eqBalance, forKey: Keys.eqBalance) }
    }
    public var customEqPresets: [CustomEqualizerPreset] {
        didSet { saveCodable(customEqPresets, forKey: Keys.customEqPresets) }
    }

    // MARK: - Content Preferences & Home Sections
    public var contentLanguage: String {
        didSet { defaults.set(contentLanguage, forKey: Keys.contentLanguage) }
    }
    public var contentRegion: String {
        didSet { defaults.set(contentRegion, forKey: Keys.contentRegion) }
    }
    public var hideExplicitContent: Bool {
        didSet { defaults.set(hideExplicitContent, forKey: Keys.hideExplicitContent) }
    }
    public var preferAudioOnly: Bool {
        didSet { defaults.set(preferAudioOnly, forKey: Keys.preferAudioOnly) }
    }
    public var hideHomeVideos: Bool {
        didSet { defaults.set(hideHomeVideos, forKey: Keys.hideHomeVideos) }
    }
    public var showHomeRadio: Bool {
        didSet {
            defaults.set(showHomeRadio, forKey: Keys.showHomeRadio)
            if homeSectionOverrides[HomeSections.radio] != showHomeRadio {
                homeSectionOverrides[HomeSections.radio] = showHomeRadio
            }
        }
    }
    public var homeSectionOverrides: [String: Bool] {
        didSet {
            saveCodable(homeSectionOverrides, forKey: Keys.homeSectionOverrides)
            let radioVisible = HomeSections.visible(HomeSections.radio, overrides: homeSectionOverrides)
            if showHomeRadio != radioVisible {
                showHomeRadio = radioVisible
            }
        }
    }
    public var squareVideoThumbnails: Bool {
        didSet { defaults.set(squareVideoThumbnails, forKey: Keys.squareVideoThumbnails) }
    }

    // MARK: - Now Playing Appearance
    public var nowPlayingSkin: NowPlayingSkin {
        didSet { defaults.set(nowPlayingSkin.rawValue, forKey: Keys.nowPlayingSkin) }
    }
    public var vinylFinish: VinylFinish {
        didSet { defaults.set(vinylFinish.rawValue, forKey: Keys.vinylFinish) }
    }
    public var vinylFullDisc: Bool {
        didSet { defaults.set(vinylFullDisc, forKey: Keys.vinylFullDisc) }
    }
    public var vinylCustomColorHex: String? {
        didSet {
            if let hex = vinylCustomColorHex, !hex.isEmpty {
                defaults.set(hex, forKey: Keys.vinylCustomColorHex)
            } else {
                defaults.removeObject(forKey: Keys.vinylCustomColorHex)
            }
        }
    }
    public var tapeDeckFinish: TapeDeckFinish {
        didSet { defaults.set(tapeDeckFinish.rawValue, forKey: Keys.tapeDeckFinish) }
    }
    public var tapeDeckCustomColorHex: String? {
        didSet {
            if let hex = tapeDeckCustomColorHex, !hex.isEmpty {
                defaults.set(hex, forKey: Keys.tapeDeckCustomColorHex)
            } else {
                defaults.removeObject(forKey: Keys.tapeDeckCustomColorHex)
            }
        }
    }
    public var speakerConeFinish: SpeakerConeFinish {
        didSet { defaults.set(speakerConeFinish.rawValue, forKey: Keys.speakerConeFinish) }
    }
    public var speakerColorMode: SpeakerColorMode {
        didSet { defaults.set(speakerColorMode.rawValue, forKey: Keys.speakerColorMode) }
    }
    public var speakerCustomColorHex: String? {
        didSet {
            if let hex = speakerCustomColorHex, !hex.isEmpty {
                defaults.set(hex, forKey: Keys.speakerCustomColorHex)
            } else {
                defaults.removeObject(forKey: Keys.speakerCustomColorHex)
            }
        }
    }
    public var speakerFullView: Bool {
        didSet { defaults.set(speakerFullView, forKey: Keys.speakerFullView) }
    }
    public var speakerMoveWithMusic: Bool {
        didSet { defaults.set(speakerMoveWithMusic, forKey: Keys.speakerMoveWithMusic) }
    }
    public var videoAspectSquare: Bool {
        didSet { defaults.set(videoAspectSquare, forKey: Keys.videoAspectSquare) }
    }
    public var lyricsStyle: LyricsStyle {
        didSet { defaults.set(lyricsStyle.rawValue, forKey: Keys.lyricsStyle) }
    }
    public var syncedLyricsEnabled: Bool {
        didSet { defaults.set(syncedLyricsEnabled, forKey: Keys.syncedLyricsEnabled) }
    }
    public var hideLyricsPreview: Bool {
        didSet { defaults.set(hideLyricsPreview, forKey: Keys.hideLyricsPreview) }
    }
    public var blurUnfocusedLyrics: Bool {
        didSet { defaults.set(blurUnfocusedLyrics, forKey: Keys.blurUnfocusedLyrics) }
    }
    public var posterInteractiveLyrics: Bool {
        didSet { defaults.set(posterInteractiveLyrics, forKey: Keys.posterInteractiveLyrics) }
    }
    public var autoRomanizeLyrics: Bool {
        didSet { defaults.set(autoRomanizeLyrics, forKey: Keys.autoRomanizeLyrics) }
    }
    public nonisolated static let minLyricsOffsetMs: Int = -5_000
    public nonisolated static let maxLyricsOffsetMs: Int = 5_000

    public var swapTranslatedLyrics: Bool {
        didSet { defaults.set(swapTranslatedLyrics, forKey: Keys.swapTranslatedLyrics) }
    }
    public var globalLyricsOffsetMs: Int {
        didSet {
            let clamped = Self.clampLyricsOffsetMs(globalLyricsOffsetMs)
            if globalLyricsOffsetMs != clamped {
                globalLyricsOffsetMs = clamped
                return
            }
            defaults.set(clamped, forKey: Keys.globalLyricsOffsetMs)
        }
    }

    public nonisolated static func clampLyricsOffsetMs(_ ms: Int) -> Int {
        max(minLyricsOffsetMs, min(maxLyricsOffsetMs, ms))
    }

    public nonisolated static func clampLyricsOffsetMs(_ ms: Int64) -> Int64 {
        max(Int64(minLyricsOffsetMs), min(Int64(maxLyricsOffsetMs), ms))
    }

    /// Combines the global lyrics timing offset with a per-song offset, clamped to ±5,000 ms.
    public func effectiveLyricsOffsetMs(perSongMs: Int64) -> Int64 {
        let clampedSong = Self.clampLyricsOffsetMs(perSongMs)
        return Self.clampLyricsOffsetMs(Int64(globalLyricsOffsetMs) + clampedSong)
    }
    public var preferredTheme: AppThemePreference {
        didSet { defaults.set(preferredTheme.rawValue, forKey: Keys.preferredTheme) }
    }
    public var hideVolumeBar: Bool {
        didSet { defaults.set(hideVolumeBar, forKey: Keys.hideVolumeBar) }
    }
    public var showTotalDuration: Bool {
        didSet { defaults.set(showTotalDuration, forKey: Keys.showTotalDuration) }
    }
    public var hideStatusBarInPlayer: Bool {
        didSet { defaults.set(hideStatusBarInPlayer, forKey: Keys.hideStatusBarInPlayer) }
    }
    public var posterVisualizer: Bool {
        didSet { defaults.set(posterVisualizer, forKey: Keys.posterVisualizer) }
    }
    public var tapeDeckWholeReels: Bool {
        didSet { defaults.set(tapeDeckWholeReels, forKey: Keys.tapeDeckWholeReels) }
    }
    public var tapeDeckReelsLevel: Bool {
        didSet { defaults.set(tapeDeckReelsLevel, forKey: Keys.tapeDeckReelsLevel) }
    }
    public var dynamicArtworkTint: Bool {
        didSet { defaults.set(dynamicArtworkTint, forKey: Keys.dynamicArtworkTint) }
    }
    public var fullBleedArtwork: Bool {
        didSet { defaults.set(fullBleedArtwork, forKey: Keys.fullBleedArtwork) }
    }
    public var nativeAspectArtwork: Bool {
        didSet { defaults.set(nativeAspectArtwork, forKey: Keys.nativeAspectArtwork) }
    }
    public var fullBleedDetailArtwork: Bool {
        didSet { defaults.set(fullBleedDetailArtwork, forKey: Keys.fullBleedDetailArtwork) }
    }
    public var detailMeshBackground: Bool {
        didSet { defaults.set(detailMeshBackground, forKey: Keys.detailMeshBackground) }
    }
    public var qobuzEnabled: Bool {
        didSet { defaults.set(qobuzEnabled, forKey: Keys.qobuzEnabled) }
    }
    public var animatedCoverArt: Bool {
        didSet { defaults.set(animatedCoverArt, forKey: Keys.animatedCoverArt) }
    }
    public var posterAnimatedArtwork: Bool {
        didSet { defaults.set(posterAnimatedArtwork, forKey: Keys.posterAnimatedArtwork) }
    }
    public var canvasOverCellular: Bool {
        didSet { defaults.set(canvasOverCellular, forKey: Keys.canvasOverCellular) }
    }

    // MARK: - Performance
    public var highPerformanceMode: Bool {
        didSet { defaults.set(highPerformanceMode, forKey: Keys.highPerformanceMode) }
    }
    public var reduceDynamicBlur: Bool {
        didSet { defaults.set(reduceDynamicBlur, forKey: Keys.reduceDynamicBlur) }
    }
    public var reduceAnimation: Bool {
        didSet { defaults.set(reduceAnimation, forKey: Keys.reduceAnimation) }
    }
    public var preloadNextTrack: Bool {
        didSet { defaults.set(preloadNextTrack, forKey: Keys.preloadNextTrack) }
    }

    // MARK: - Local Music
    public var localMusicLayout: LocalMusicLayout {
        didSet { defaults.set(localMusicLayout.rawValue, forKey: Keys.localMusicLayout) }
    }
    public var localIgnoreArticles: LocalIgnoreArticlesMode {
        didSet { defaults.set(localIgnoreArticles.rawValue, forKey: Keys.localIgnoreArticles) }
    }
    public var localMinDurationSeconds: Int {
        didSet { defaults.set(localMinDurationSeconds, forKey: Keys.localMinDurationSeconds) }
    }
    public var autoScanLocalOnLaunch: Bool {
        didSet { defaults.set(autoScanLocalOnLaunch, forKey: Keys.autoScanLocalOnLaunch) }
    }
    public var localHubHiddenCategories: Set<String> {
        didSet { saveCodable(Array(localHubHiddenCategories).sorted(), forKey: Keys.localHubHiddenCategories) }
    }
    public var localViewMode: LocalViewMode {
        didSet { defaults.set(localViewMode.rawValue, forKey: Keys.localViewMode) }
    }
    public var localHiResOnly: Bool {
        didSet { defaults.set(localHiResOnly, forKey: Keys.localHiResOnly) }
    }

    // MARK: - Storage
    public var maxArtworkCacheMb: Int {
        didSet { defaults.set(maxArtworkCacheMb, forKey: Keys.maxArtworkCacheMb) }
    }
    public var cacheStreamedAudio: Bool {
        didSet { defaults.set(cacheStreamedAudio, forKey: Keys.cacheStreamedAudio) }
    }
    public var maxStreamAudioCacheMb: Int {
        didSet {
            let clamped = Self.clampStreamAudioCacheMb(maxStreamAudioCacheMb)
            if maxStreamAudioCacheMb != clamped {
                maxStreamAudioCacheMb = clamped
                return
            }
            defaults.set(clamped, forKey: Keys.maxStreamAudioCacheMb)
        }
    }

    public nonisolated static func clampStreamAudioCacheMb(_ value: Int) -> Int {
        max(128, min(10_240, value))
    }

    // MARK: - Miscellaneous & Language
    public var keepScreenOnMode: KeepScreenOnMode {
        didSet { defaults.set(keepScreenOnMode.rawValue, forKey: Keys.keepScreenOnMode) }
    }
    public var playNextOnSwipe: Bool {
        didSet { defaults.set(playNextOnSwipe, forKey: Keys.playNextOnSwipe) }
    }
    public var dontRepeatSongs: Bool {
        didSet { defaults.set(dontRepeatSongs, forKey: Keys.dontRepeatSongs) }
    }
    public var showQueueHistory: Bool {
        didSet { defaults.set(showQueueHistory, forKey: Keys.showQueueHistory) }
    }
    public var hideSongStatus: Bool {
        didSet { defaults.set(hideSongStatus, forKey: Keys.hideSongStatus) }
    }
    public var showNerdStats: Bool {
        didSet { defaults.set(showNerdStats, forKey: Keys.showNerdStats) }
    }
    public var hapticFeedback: Bool {
        didSet { defaults.set(hapticFeedback, forKey: Keys.hapticFeedback) }
    }
    public var secureDnsMode: SecureDnsMode {
        didSet { defaults.set(secureDnsMode.rawValue, forKey: Keys.secureDnsMode) }
    }
    public var secureDnsCustomUrl: String {
        didSet { defaults.set(secureDnsCustomUrl, forKey: Keys.secureDnsCustomUrl) }
    }
    public var appLanguageCode: String {
        didSet { defaults.set(appLanguageCode, forKey: Keys.appLanguageCode) }
    }

    // MARK: - Library & Local Sort Preferences
    public var likedSongsSort: LibrarySortOption {
        didSet { saveCodable(likedSongsSort, forKey: Keys.likedSongsSort) }
    }
    public var downloadsSort: LibrarySortOption {
        didSet { saveCodable(downloadsSort, forKey: Keys.downloadsSort) }
    }
    public var localSongsSort: LibrarySortOption {
        didSet { saveCodable(localSongsSort, forKey: Keys.localSongsSort) }
    }
    public var localAlbumsSort: LibrarySortOption {
        didSet { saveCodable(localAlbumsSort, forKey: Keys.localAlbumsSort) }
    }
    public var localArtistsSort: LibrarySortOption {
        didSet { saveCodable(localArtistsSort, forKey: Keys.localArtistsSort) }
    }
    public var localFoldersSort: LibrarySortOption {
        didSet { saveCodable(localFoldersSort, forKey: Keys.localFoldersSort) }
    }

    // MARK: - Liked, Disliked & Pinned Library State
    public private(set) var likedSongs: [Song] {
        didSet { saveCodable(likedSongs, forKey: Keys.likedSongs) }
    }
    public private(set) var dislikedSongIds: Set<String> {
        didSet { saveCodable(Array(dislikedSongIds), forKey: Keys.dislikedSongIds) }
    }
    public private(set) var pinnedPlaylistIds: [String] {
        didSet { saveCodable(pinnedPlaylistIds, forKey: Keys.pinnedPlaylistIds) }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults

        self.appMode = defaults.string(forKey: Keys.appMode).flatMap(AppMode.init) ?? .onlineAndLocal
        self.listenBrainzEnabled = defaults.object(forKey: Keys.listenBrainzEnabled) as? Bool ?? false
        self.scrobblePrimaryArtistOnly = defaults.object(forKey: Keys.scrobblePrimaryArtistOnly) as? Bool ?? false
        self.discordRpcEnabled = defaults.object(forKey: Keys.discordRpcEnabled) as? Bool ?? false
        self.discordUsername = defaults.string(forKey: Keys.discordUsername) ?? ""
        self.discordStatus = defaults.string(forKey: Keys.discordStatus) ?? "online"
        self.discordActivityKind = defaults.string(forKey: Keys.discordActivityKind) ?? "listening"
        self.discordArtworkSource = defaults.string(forKey: Keys.discordArtworkSource) ?? "auto"
        self.discordShowOutputDevice = defaults.object(forKey: Keys.discordShowOutputDevice) as? Bool ?? true

        let savedDirect = defaults.object(forKey: Keys.directSourceStream) as? Bool
        let savedSeamless = defaults.object(forKey: Keys.seamlessQualityUpgrade) as? Bool
        let resolvedDirect = savedDirect ?? true
        let resolvedSeamless = resolvedDirect ? false : (savedSeamless ?? false)
        self.directSourceStream = resolvedDirect
        self.seamlessQualityUpgrade = resolvedSeamless
        self.wifiAudioQuality = defaults.string(forKey: Keys.wifiAudioQuality).flatMap(StreamingAudioQuality.init) ?? .high
        self.mobileAudioQuality = defaults.string(forKey: Keys.mobileAudioQuality).flatMap(StreamingAudioQuality.init) ?? .medium
        self.dolbyAtmosSpatial = defaults.object(forKey: Keys.dolbyAtmosSpatial) as? Bool ?? false
        self.jioSaavnEnabled = defaults.object(forKey: Keys.jioSaavnEnabled) as? Bool ?? true

        self.downloadQuality = defaults.string(forKey: Keys.downloadQuality).flatMap(DownloadQuality.init) ?? .high
        self.downloadWifiOnly = defaults.object(forKey: Keys.downloadWifiOnly) as? Bool ?? true
        self.downloadSaveMode = defaults.string(forKey: Keys.downloadSaveMode).flatMap(DownloadSaveMode.init) ?? .documentsFiles
        self.downloadFolderBookmarkData = defaults.data(forKey: Keys.downloadFolderBookmarkData)
        self.downloadFolderDisplayName = defaults.string(forKey: Keys.downloadFolderDisplayName) ?? ""
        self.downloadTemplate = defaults.string(forKey: Keys.downloadTemplate) ?? DownloadPathTemplate.defaultTemplate
        self.downloadPlaylistTemplate = defaults.string(forKey: Keys.downloadPlaylistTemplate) ?? DownloadPathTemplate.defaultPlaylistTemplate
        self.syncDownloadedPlaylists = defaults.object(forKey: Keys.syncDownloadedPlaylists) as? Bool ?? false
        self.autoDownloadLiked = defaults.object(forKey: Keys.autoDownloadLiked) as? Bool ?? false

        self.purePathBitPerfect = defaults.object(forKey: Keys.purePathBitPerfect) as? Bool ?? false
        self.usbDacAutoPurePath = defaults.object(forKey: Keys.usbDacAutoPurePath) as? Bool ?? true
        self.nativeSampleRateMatching = defaults.object(forKey: Keys.nativeSampleRateMatching) as? Bool ?? true
        self.enableDoP = defaults.object(forKey: Keys.enableDoP) as? Bool ?? false
        let savedRGEnabled = defaults.object(forKey: Keys.replayGainEnabled) as? Bool
        let savedRGMode = defaults.string(forKey: Keys.replayGainMode).flatMap(ReplayGainMode.init)
        let resolvedRGMode: ReplayGainMode
        if let savedRGMode {
            resolvedRGMode = savedRGMode
        } else if savedRGEnabled == true {
            resolvedRGMode = .track
        } else {
            resolvedRGMode = .off
        }
        self.replayGainEnabled = resolvedRGMode != .off
        self.replayGainMode = resolvedRGMode
        self.replayGainPreampDb = defaults.object(forKey: Keys.replayGainPreampDb) as? Float ?? 0.0
        self.replayGainPreventClipping = defaults.object(forKey: Keys.replayGainPreventClipping) as? Bool ?? true
        self.crossfadeSeconds = defaults.object(forKey: Keys.crossfadeSeconds) as? Double ?? 0.0
        self.gaplessPlayback = defaults.object(forKey: Keys.gaplessPlayback) as? Bool ?? true
        self.skipSilence = defaults.object(forKey: Keys.skipSilence) as? Bool ?? false
        self.audioNormalization = defaults.object(forKey: Keys.audioNormalization) as? Bool ?? false
        self.playResetsShuffle = defaults.object(forKey: Keys.playResetsShuffle) as? Bool ?? false
        self.continueNextAlbum = defaults.object(forKey: Keys.continueNextAlbum) as? Bool ?? false
        self.playbackFade = defaults.object(forKey: Keys.playbackFade) as? Bool ?? true
        self.sleepTimerFadeOut = defaults.object(forKey: Keys.sleepTimerFadeOut) as? Bool ?? true

        self.eqEnabled = defaults.object(forKey: Keys.eqEnabled) as? Bool ?? false
        self.eqUseTonePad = defaults.object(forKey: Keys.eqUseTonePad) as? Bool ?? false
        var corruptKeys: Set<String> = []
        let loadedBands: [Float] = Self.loadLossyArray(defaults, forKey: Keys.eqBandsDb, corruptKeys: &corruptKeys) ?? EqualizerPreset.flat.bandsDb
        self.eqBandsDb = EqCurve.migrateBands(loadedBands)
        self.eqPreampDb = defaults.object(forKey: Keys.eqPreampDb) as? Float ?? 0.0
        self.eqAutoPreamp = defaults.object(forKey: Keys.eqAutoPreamp) as? Bool ?? true
        self.eqToneX = defaults.object(forKey: Keys.eqToneX) as? Int ?? 0
        self.eqToneY = defaults.object(forKey: Keys.eqToneY) as? Int ?? 0
        self.eqToneFocused = defaults.object(forKey: Keys.eqToneFocused) as? Bool ?? false
        self.eqLimiterEnabled = defaults.object(forKey: Keys.eqLimiterEnabled) as? Bool ?? true
        self.eqBalance = defaults.object(forKey: Keys.eqBalance) as? Float ?? 0.0
        self.customEqPresets = Self.loadLossyArray(defaults, forKey: Keys.customEqPresets, corruptKeys: &corruptKeys) ?? []

        self.contentLanguage = defaults.string(forKey: Keys.contentLanguage) ?? "System"
        self.contentRegion = defaults.string(forKey: Keys.contentRegion) ?? "Auto"
        self.hideExplicitContent = defaults.object(forKey: Keys.hideExplicitContent) as? Bool ?? false
        self.preferAudioOnly = defaults.object(forKey: Keys.preferAudioOnly) as? Bool ?? false
        self.hideHomeVideos = defaults.object(forKey: Keys.hideHomeVideos) as? Bool ?? false
        var loadedHomeOverrides: [String: Bool] = Self.loadCodableGuarded(defaults, forKey: Keys.homeSectionOverrides, corruptKeys: &corruptKeys) ?? [:]
        let legacyShowRadio = defaults.object(forKey: Keys.showHomeRadio) as? Bool
        if let legacyShowRadio, loadedHomeOverrides[HomeSections.radio] == nil {
            loadedHomeOverrides[HomeSections.radio] = legacyShowRadio
        }
        self.homeSectionOverrides = loadedHomeOverrides
        self.showHomeRadio = HomeSections.visible(HomeSections.radio, overrides: loadedHomeOverrides)
        self.squareVideoThumbnails = defaults.object(forKey: Keys.squareVideoThumbnails) as? Bool ?? false

        self.nowPlayingSkin = defaults.string(forKey: Keys.nowPlayingSkin).flatMap(NowPlayingSkin.init) ?? .default
        self.vinylFinish = defaults.string(forKey: Keys.vinylFinish).flatMap(VinylFinish.init) ?? .classicBlack
        self.vinylFullDisc = defaults.object(forKey: Keys.vinylFullDisc) as? Bool ?? false
        self.vinylCustomColorHex = defaults.string(forKey: Keys.vinylCustomColorHex)
        self.tapeDeckFinish = defaults.string(forKey: Keys.tapeDeckFinish).flatMap(TapeDeckFinish.init) ?? .brushedSilver
        self.tapeDeckCustomColorHex = defaults.string(forKey: Keys.tapeDeckCustomColorHex)
        self.speakerConeFinish = defaults.string(forKey: Keys.speakerConeFinish).flatMap(SpeakerConeFinish.init) ?? .paper
        self.speakerColorMode = defaults.string(forKey: Keys.speakerColorMode).flatMap(SpeakerColorMode.init) ?? .graphite
        self.speakerCustomColorHex = defaults.string(forKey: Keys.speakerCustomColorHex)
        self.speakerFullView = defaults.object(forKey: Keys.speakerFullView) as? Bool ?? false
        self.speakerMoveWithMusic = defaults.object(forKey: Keys.speakerMoveWithMusic) as? Bool ?? true
        self.videoAspectSquare = defaults.object(forKey: Keys.videoAspectSquare) as? Bool ?? false
        self.lyricsStyle = defaults.string(forKey: Keys.lyricsStyle).flatMap(LyricsStyle.init) ?? .default
        self.syncedLyricsEnabled = defaults.object(forKey: Keys.syncedLyricsEnabled) as? Bool ?? true
        self.hideLyricsPreview = defaults.object(forKey: Keys.hideLyricsPreview) as? Bool ?? false
        self.blurUnfocusedLyrics = defaults.object(forKey: Keys.blurUnfocusedLyrics) as? Bool ?? true
        self.posterInteractiveLyrics = defaults.object(forKey: Keys.posterInteractiveLyrics) as? Bool ?? true
        self.autoRomanizeLyrics = defaults.object(forKey: Keys.autoRomanizeLyrics) as? Bool ?? true
        self.swapTranslatedLyrics = defaults.object(forKey: Keys.swapTranslatedLyrics) as? Bool ?? false
        self.globalLyricsOffsetMs = Self.clampLyricsOffsetMs(
            defaults.object(forKey: Keys.globalLyricsOffsetMs) as? Int ?? 0
        )
        self.preferredTheme = defaults.string(forKey: Keys.preferredTheme).flatMap(AppThemePreference.init) ?? .system
        self.hideVolumeBar = defaults.object(forKey: Keys.hideVolumeBar) as? Bool ?? false
        self.showTotalDuration = defaults.object(forKey: Keys.showTotalDuration) as? Bool ?? false
        self.hideStatusBarInPlayer = defaults.object(forKey: Keys.hideStatusBarInPlayer) as? Bool ?? false
        self.posterVisualizer = defaults.object(forKey: Keys.posterVisualizer) as? Bool ?? true
        self.tapeDeckWholeReels = defaults.object(forKey: Keys.tapeDeckWholeReels) as? Bool ?? false
        self.tapeDeckReelsLevel = defaults.object(forKey: Keys.tapeDeckReelsLevel) as? Bool ?? false
        self.dynamicArtworkTint = defaults.object(forKey: Keys.dynamicArtworkTint) as? Bool ?? true
        self.fullBleedArtwork = defaults.object(forKey: Keys.fullBleedArtwork) as? Bool ?? true
        self.nativeAspectArtwork = defaults.object(forKey: Keys.nativeAspectArtwork) as? Bool ?? false
        self.fullBleedDetailArtwork = defaults.object(forKey: Keys.fullBleedDetailArtwork) as? Bool ?? true
        self.detailMeshBackground = defaults.object(forKey: Keys.detailMeshBackground) as? Bool ?? true
        self.qobuzEnabled = defaults.object(forKey: Keys.qobuzEnabled) as? Bool ?? true
        self.animatedCoverArt = defaults.object(forKey: Keys.animatedCoverArt) as? Bool ?? true
        self.posterAnimatedArtwork = defaults.object(forKey: Keys.posterAnimatedArtwork) as? Bool ?? true
        self.canvasOverCellular = defaults.object(forKey: Keys.canvasOverCellular) as? Bool ?? false

        self.highPerformanceMode = defaults.object(forKey: Keys.highPerformanceMode) as? Bool ?? false
        self.reduceDynamicBlur = defaults.object(forKey: Keys.reduceDynamicBlur) as? Bool ?? false
        self.reduceAnimation = defaults.object(forKey: Keys.reduceAnimation) as? Bool ?? false
        self.preloadNextTrack = defaults.object(forKey: Keys.preloadNextTrack) as? Bool ?? true

        self.localMusicLayout = defaults.string(forKey: Keys.localMusicLayout).flatMap(LocalMusicLayout.init) ?? .hub
        self.localIgnoreArticles = defaults.string(forKey: Keys.localIgnoreArticles).flatMap(LocalIgnoreArticlesMode.init) ?? .the
        self.localMinDurationSeconds = defaults.object(forKey: Keys.localMinDurationSeconds) as? Int ?? 15
        self.autoScanLocalOnLaunch = defaults.object(forKey: Keys.autoScanLocalOnLaunch) as? Bool ?? true
        let loadedHiddenLocal: [String] = Self.loadLossyArray(defaults, forKey: Keys.localHubHiddenCategories, corruptKeys: &corruptKeys) ?? []
        let validRawIds = Set(LocalMusicCategory.allCases.map(\.rawValue))
        var sanitizedHidden = Set(loadedHiddenLocal.filter { validRawIds.contains($0) })
        if sanitizedHidden.count >= LocalMusicCategory.allCases.count {
            sanitizedHidden.remove(LocalMusicCategory.songs.rawValue)
        }
        self.localHubHiddenCategories = sanitizedHidden
        self.localViewMode = defaults.string(forKey: Keys.localViewMode).flatMap(LocalViewMode.init) ?? .list
        self.localHiResOnly = defaults.object(forKey: Keys.localHiResOnly) as? Bool ?? false

        self.maxArtworkCacheMb = defaults.object(forKey: Keys.maxArtworkCacheMb) as? Int ?? 128
        self.cacheStreamedAudio = defaults.object(forKey: Keys.cacheStreamedAudio) as? Bool ?? false
        self.maxStreamAudioCacheMb = Self.clampStreamAudioCacheMb(
            defaults.object(forKey: Keys.maxStreamAudioCacheMb) as? Int ?? 512
        )

        self.keepScreenOnMode = defaults.string(forKey: Keys.keepScreenOnMode).flatMap(KeepScreenOnMode.init) ?? .off
        self.playNextOnSwipe = defaults.object(forKey: Keys.playNextOnSwipe) as? Bool ?? true
        self.dontRepeatSongs = defaults.object(forKey: Keys.dontRepeatSongs) as? Bool ?? false
        self.showQueueHistory = defaults.object(forKey: Keys.showQueueHistory) as? Bool ?? true
        self.hideSongStatus = defaults.object(forKey: Keys.hideSongStatus) as? Bool ?? false
        self.showNerdStats = defaults.object(forKey: Keys.showNerdStats) as? Bool ?? false
        self.hapticFeedback = defaults.object(forKey: Keys.hapticFeedback) as? Bool ?? true
        self.secureDnsMode = SecureDnsMode.fromStored(defaults.string(forKey: Keys.secureDnsMode))
        self.secureDnsCustomUrl = defaults.string(forKey: Keys.secureDnsCustomUrl) ?? ""
        self.appLanguageCode = defaults.string(forKey: Keys.appLanguageCode) ?? "system"

        self.likedSongsSort = Self.loadCodable(defaults, forKey: Keys.likedSongsSort)
            ?? LibrarySortOption(field: .dateAdded, direction: .descending)
        self.downloadsSort = Self.loadCodable(defaults, forKey: Keys.downloadsSort)
            ?? LibrarySortOption(field: .dateAdded, direction: .descending)
        self.localSongsSort = Self.loadCodable(defaults, forKey: Keys.localSongsSort)
            ?? LibrarySortOption(field: .title, direction: .ascending)
        self.localAlbumsSort = Self.loadCodable(defaults, forKey: Keys.localAlbumsSort)
            ?? LibrarySortOption(field: .title, direction: .ascending)
        self.localArtistsSort = Self.loadCodable(defaults, forKey: Keys.localArtistsSort)
            ?? LibrarySortOption(field: .title, direction: .ascending)
        self.localFoldersSort = Self.loadCodable(defaults, forKey: Keys.localFoldersSort)
            ?? LibrarySortOption(field: .title, direction: .ascending)

        self.likedSongs = Self.loadLossyArray(defaults, forKey: Keys.likedSongs, corruptKeys: &corruptKeys) ?? []
        let loadedDisliked: [String] = Self.loadLossyArray(defaults, forKey: Keys.dislikedSongIds, corruptKeys: &corruptKeys) ?? []
        self.dislikedSongIds = Set(loadedDisliked)
        self.pinnedPlaylistIds = Self.loadLossyArray(defaults, forKey: Keys.pinnedPlaylistIds, corruptKeys: &corruptKeys) ?? []
        self.lockedCorruptKeys = corruptKeys
    }

    /// Returns whether a Home section key is currently enabled.
    public func isHomeSectionVisible(_ key: String) -> Bool {
        HomeSections.visible(key, overrides: homeSectionOverrides)
    }

    /// Updates a Home section visibility toggle and persists it atomically.
    public func setHomeSectionVisible(_ key: String, _ visible: Bool) {
        var next = homeSectionOverrides
        next[key] = visible
        homeSectionOverrides = next
    }

    // MARK: - Local Music Hub Category Visibility (Android LocalHubCustomizeDialog Parity)

    public var visibleLocalCategories: [LocalMusicCategory] {
        let visible = LocalMusicCategory.allCases.filter { !localHubHiddenCategories.contains($0.rawValue) }
        return visible.isEmpty ? [.songs] : visible
    }

    public func isLocalCategoryVisible(_ category: LocalMusicCategory) -> Bool {
        !localHubHiddenCategories.contains(category.rawValue)
    }

    /// Toggles visibility of a Local Music category while always guaranteeing at least one category remains visible.
    public func setLocalCategoryVisible(_ category: LocalMusicCategory, _ visible: Bool) {
        var next = localHubHiddenCategories
        if visible {
            next.remove(category.rawValue)
        } else {
            let currentlyVisibleCount = LocalMusicCategory.allCases.count - next.count
            guard currentlyVisibleCount > 1 else { return }
            next.insert(category.rawValue)
        }
        localHubHiddenCategories = next
    }

    public func resetLocalHubCategories() {
        localHubHiddenCategories = []
    }

    /// Returns true when Pure Path (DSP bypass) is active for the given hardware route:
    /// either global Pure Path is turned on, or Auto Pure Path on USB DAC is active on a `.usbDAC` route.
    public func isPurePathEffective(for routeKind: AudioRouteKind) -> Bool {
        purePathBitPerfect || (usbDacAutoPurePath && routeKind == .usbDAC)
    }

    /// Returns true when CoreAudio should match hardware sample rate to the active track's source rate.
    /// Fixed-clock outputs (built-in speaker, Bluetooth, AirPlay, CarPlay) return false so they never
    /// undergo unnecessary audio-session deactivation or engine teardown on 44.1 kHz tracks.
    public func shouldMatchNativeSampleRate(for routeKind: AudioRouteKind) -> Bool {
        guard routeKind.supportsNativeClockSwitching else { return false }
        return nativeSampleRateMatching || isPurePathEffective(for: routeKind)
    }

    /// Computes the active `EqCurve` based on current manual/tone-pad settings.
    public var activeEqCurve: EqCurve {
        guard eqEnabled && !purePathBitPerfect else { return .flat }
        if eqUseTonePad {
            return EqCurve.tone(x: eqToneX, y: eqToneY, focused: eqToneFocused)
        }
        return EqCurve.manual(bandsDb: eqBandsDb, manualPreampDb: eqPreampDb, autoPreamp: eqAutoPreamp)
    }

    public var activeEqualizerLabel: String {
        activeEqualizerLabel(for: .unknown)
    }

    /// Route-aware equalizer summary label (shows "Bypassed" when Auto Pure Path suspends EQ on USB DAC).
    public func activeEqualizerLabel(for routeKind: AudioRouteKind) -> String {
        if isPurePathEffective(for: routeKind) { return "Bypassed" }
        if !eqEnabled { return "Off" }
        if eqUseTonePad { return "Tone Pad" }
        let matched = EqualizerPreset.matching(bandsDb: eqBandsDb)
        return matched.displayName
    }

    public func applyPreset(_ preset: EqualizerPreset) {
        guard preset != .custom else { return }
        eqUseTonePad = false
        eqBandsDb = preset.bandsDb
        if !eqEnabled { eqEnabled = true }
    }

    @discardableResult
    public func saveCustomPreset(name: String) -> CustomEqualizerPreset? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let entry = CustomEqualizerPreset(
            name: trimmed,
            bandsDb: eqBandsDb,
            preampDb: eqPreampDb
        )
        customEqPresets.removeAll { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }
        customEqPresets.append(entry)
        return entry
    }

    public func applyCustomPreset(_ preset: CustomEqualizerPreset) {
        eqUseTonePad = false
        eqBandsDb = EqCurve.migrateBands(preset.bandsDb)
        eqPreampDb = preset.preampDb
        if !eqEnabled { eqEnabled = true }
    }

    public func deleteCustomPreset(id: String) {
        customEqPresets.removeAll { $0.id == id }
    }

    // MARK: - Like / Dislike / Pin Helpers

    public func isLiked(_ song: Song?) -> Bool {
        guard let song else { return false }
        return likedSongs.contains { $0.videoId == song.videoId }
    }

    public func isDisliked(_ song: Song?) -> Bool {
        guard let song else { return false }
        return dislikedSongIds.contains(song.videoId)
    }

    /// Optional hook fired whenever the user adds a song to Liked Songs (used for `autoDownloadLiked`).
    @ObservationIgnored
    public var onSongLiked: (@MainActor (Song) -> Void)?

    public func toggleLike(_ song: Song) {
        if let idx = likedSongs.firstIndex(where: { $0.videoId == song.videoId }) {
            likedSongs.remove(at: idx)
        } else {
            likedSongs.insert(song, at: 0)
            dislikedSongIds.remove(song.videoId)
            onSongLiked?(song)
        }
    }

    public func toggleDislike(_ song: Song) {
        if dislikedSongIds.contains(song.videoId) {
            dislikedSongIds.remove(song.videoId)
        } else {
            dislikedSongIds.insert(song.videoId)
            likedSongs.removeAll { $0.videoId == song.videoId }
        }
    }

    public func isPlaylistPinned(_ id: String) -> Bool {
        pinnedPlaylistIds.contains(id)
    }

    public func togglePinnedPlaylist(_ id: String) {
        if let idx = pinnedPlaylistIds.firstIndex(of: id) {
            pinnedPlaylistIds.remove(at: idx)
        } else {
            pinnedPlaylistIds.insert(id, at: 0)
        }
    }

    private func saveCodable<T: Encodable>(_ value: T, forKey key: String) {
        guard !lockedCorruptKeys.contains(key) else { return }
        if let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: key)
        }
    }

    private static func loadCodable<T: Decodable>(_ defaults: UserDefaults, forKey key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private static func loadCodableGuarded<T: Decodable>(
        _ defaults: UserDefaults,
        forKey key: String,
        corruptKeys: inout Set<String>
    ) -> T? {
        guard let data = defaults.data(forKey: key), !data.isEmpty else { return nil }
        if let decoded = try? JSONDecoder().decode(T.self, from: data) {
            return decoded
        }
        ReChordPersistenceCodable.quarantineCorruptDefaultsBlob(data, forKey: key, in: defaults)
        corruptKeys.insert(key)
        return nil
    }

    private static func loadLossyArray<Element: Decodable & Sendable>(
        _ defaults: UserDefaults,
        forKey key: String,
        corruptKeys: inout Set<String>
    ) -> [Element]? {
        guard let data = defaults.data(forKey: key), !data.isEmpty else { return nil }
        switch ReChordPersistenceCodable.decodeLossyArray(Element.self, from: data) {
        case .empty:
            return nil
        case .loaded(let items, let dropped):
            if dropped > 0 {
                ReChordPersistenceCodable.quarantineCorruptDefaultsBlob(data, forKey: key, in: defaults)
            }
            return items
        case .corrupt:
            ReChordPersistenceCodable.quarantineCorruptDefaultsBlob(data, forKey: key, in: defaults)
            corruptKeys.insert(key)
            return nil
        }
    }

    private enum Keys {
        static let appMode = "rechord.app.mode"
        static let listenBrainzEnabled = "rechord.scrobble.listenBrainzEnabled"
        static let scrobblePrimaryArtistOnly = "rechord.scrobble.primaryArtistOnly"
        static let discordRpcEnabled = "rechord.discord.rpcEnabled"
        static let discordUsername = "rechord.discord.username"
        static let discordStatus = "rechord.discord.status"
        static let discordActivityKind = "rechord.discord.activityKind"
        static let discordArtworkSource = "rechord.discord.artworkSource"
        static let discordShowOutputDevice = "rechord.discord.showOutputDevice"

        static let directSourceStream = "rechord.sources.directSourceStream"
        static let seamlessQualityUpgrade = "rechord.sources.seamlessQualityUpgrade"
        static let wifiAudioQuality = "rechord.audio.wifiQuality"
        static let mobileAudioQuality = "rechord.audio.mobileQuality"
        static let dolbyAtmosSpatial = "rechord.audio.dolbyAtmosSpatial"
        static let jioSaavnEnabled = "rechord.sources.jioSaavnEnabled"

        static let downloadQuality = "rechord.downloads.quality"
        static let downloadWifiOnly = "rechord.downloads.wifiOnly"
        static let downloadSaveMode = "rechord.downloads.saveMode"
        static let downloadFolderBookmarkData = "rechord.downloads.folderBookmarkData"
        static let downloadFolderDisplayName = "rechord.downloads.folderDisplayName"
        static let downloadTemplate = "rechord.downloads.template"
        static let downloadPlaylistTemplate = "rechord.downloads.playlistTemplate"
        static let syncDownloadedPlaylists = "rechord.downloads.syncDownloadedPlaylists"
        static let autoDownloadLiked = "rechord.downloads.autoDownloadLiked"

        static let purePathBitPerfect = "rechord.audio.purePathBitPerfect"
        static let usbDacAutoPurePath = "rechord.audio.usbDacAutoPurePath"
        static let nativeSampleRateMatching = "rechord.audio.nativeSampleRateMatching"
        static let enableDoP = "rechord.audio.enableDoP"
        static let replayGainEnabled = "rechord.audio.replayGainEnabled"
        static let replayGainMode = "rechord.audio.replayGainMode"
        static let replayGainPreampDb = "rechord.audio.replayGainPreampDb"
        static let replayGainPreventClipping = "rechord.audio.replayGainPreventClipping"
        static let crossfadeSeconds = "rechord.audio.crossfadeSeconds"
        static let gaplessPlayback = "rechord.audio.gaplessPlayback"
        static let skipSilence = "rechord.audio.skipSilence"
        static let audioNormalization = "rechord.audio.normalization"
        static let playResetsShuffle = "rechord.audio.playResetsShuffle"
        static let continueNextAlbum = "rechord.audio.continueNextAlbum"
        static let playbackFade = "rechord.audio.playbackFade"
        static let sleepTimerFadeOut = "rechord.audio.sleepTimerFadeOut"

        static let eqEnabled = "rechord.eq.enabled"
        static let eqUseTonePad = "rechord.eq.useTonePad"
        static let eqBandsDb = "rechord.eq.bandsDb"
        static let eqPreampDb = "rechord.eq.preampDb"
        static let eqAutoPreamp = "rechord.eq.autoPreamp"
        static let eqToneX = "rechord.eq.toneX"
        static let eqToneY = "rechord.eq.toneY"
        static let eqToneFocused = "rechord.eq.toneFocused"
        static let eqLimiterEnabled = "rechord.eq.limiterEnabled"
        static let eqBalance = "rechord.eq.balance"
        static let customEqPresets = "rechord.eq.customPresets"

        static let contentLanguage = "rechord.content.language"
        static let contentRegion = "rechord.content.region"
        static let hideExplicitContent = "rechord.content.hideExplicit"
        static let preferAudioOnly = "rechord.content.preferAudioOnly"
        static let hideHomeVideos = "rechord.content.hideHomeVideos"
        static let showHomeRadio = "rechord.content.showHomeRadio"
        static let homeSectionOverrides = "rechord.home.sectionOverrides"
        static let squareVideoThumbnails = "rechord.content.squareVideoThumbnails"

        static let nowPlayingSkin = "rechord.ui.nowPlayingSkin"
        static let vinylFinish = "rechord.ui.vinylFinish"
        static let vinylFullDisc = "rechord.ui.vinylFullDisc"
        static let vinylCustomColorHex = "rechord.ui.vinylCustomColorHex"
        static let tapeDeckFinish = "rechord.ui.tapeDeckFinish"
        static let tapeDeckCustomColorHex = "rechord.ui.tapeDeckCustomColorHex"
        static let speakerConeFinish = "rechord.ui.speakerConeFinish"
        static let speakerColorMode = "rechord.ui.speakerColorMode"
        static let speakerCustomColorHex = "rechord.ui.speakerCustomColorHex"
        static let speakerFullView = "rechord.ui.speakerFullView"
        static let speakerMoveWithMusic = "rechord.ui.speakerMoveWithMusic"
        static let videoAspectSquare = "rechord.ui.videoAspectSquare"
        static let lyricsStyle = "rechord.ui.lyricsStyle"
        static let syncedLyricsEnabled = "rechord.ui.syncedLyricsEnabled"
        static let hideLyricsPreview = "rechord.ui.hideLyricsPreview"
        static let blurUnfocusedLyrics = "rechord.ui.blurUnfocusedLyrics"
        static let posterInteractiveLyrics = "rechord.ui.posterInteractiveLyrics"
        static let autoRomanizeLyrics = "rechord.ui.autoRomanizeLyrics"
        static let swapTranslatedLyrics = "rechord.ui.swapTranslatedLyrics"
        static let globalLyricsOffsetMs = "rechord.lyrics.globalOffsetMs"
        static let preferredTheme = "rechord.ui.preferredTheme"
        static let hideVolumeBar = "rechord.ui.hideVolumeBar"
        static let showTotalDuration = "rechord.ui.showTotalDuration"
        static let hideStatusBarInPlayer = "rechord.ui.hideStatusBarInPlayer"
        static let posterVisualizer = "rechord.ui.posterVisualizer"
        static let tapeDeckWholeReels = "rechord.ui.tapeDeckWholeReels"
        static let tapeDeckReelsLevel = "rechord.ui.tapeDeckReelsLevel"
        static let dynamicArtworkTint = "rechord.ui.dynamicArtworkTint"
        static let fullBleedArtwork = "rechord.ui.fullBleedArtwork"
        static let nativeAspectArtwork = "rechord.ui.nativeAspectArtwork"
        static let fullBleedDetailArtwork = "rechord.ui.fullBleedDetailArtwork"
        static let detailMeshBackground = "rechord.ui.detailMeshBackground"
        static let qobuzEnabled = "rechord.sources.qobuzEnabled"
        static let animatedCoverArt = "rechord.ui.animatedCoverArt"
        static let posterAnimatedArtwork = "rechord.ui.posterAnimatedArtwork"
        static let canvasOverCellular = "rechord.ui.canvasOverCellular"

        static let highPerformanceMode = "rechord.ui.highPerformanceMode"
        static let reduceDynamicBlur = "rechord.ui.reduceDynamicBlur"
        static let reduceAnimation = "rechord.ui.reduceAnimation"
        static let preloadNextTrack = "rechord.perf.preloadNextTrack"

        static let localMusicLayout = "rechord.local.layout"
        static let localIgnoreArticles = "rechord.local.ignoreArticles"
        static let localMinDurationSeconds = "rechord.local.minDurationSeconds"
        static let autoScanLocalOnLaunch = "rechord.local.autoScanLocalOnLaunch"
        static let localHubHiddenCategories = "rechord.local.hubHiddenCategories"
        static let localViewMode = "rechord.local.viewMode"
        static let localHiResOnly = "rechord.local.hiResOnly"

        static let maxArtworkCacheMb = "rechord.storage.maxArtworkCacheMb"
        static let cacheStreamedAudio = "rechord.storage.cacheStreamedAudio"
        static let maxStreamAudioCacheMb = "rechord.storage.maxStreamAudioCacheMb"

        static let keepScreenOnMode = "rechord.misc.keepScreenOnMode"
        static let playNextOnSwipe = "rechord.misc.playNextOnSwipe"
        static let dontRepeatSongs = "rechord.misc.dontRepeatSongs"
        static let showQueueHistory = "rechord.misc.showQueueHistory"
        static let hideSongStatus = "rechord.misc.hideSongStatus"
        static let showNerdStats = "rechord.misc.showNerdStats"
        static let hapticFeedback = "rechord.misc.hapticFeedback"
        static let secureDnsMode = "rechord.misc.secureDnsMode"
        static let secureDnsCustomUrl = "rechord.misc.secureDnsCustomUrl"
        static let appLanguageCode = "rechord.lang.code"

        static let likedSongsSort = "rechord.sort.likedSongs"
        static let downloadsSort = "rechord.sort.downloads"
        static let localSongsSort = "rechord.sort.localSongs"
        static let localAlbumsSort = "rechord.sort.localAlbums"
        static let localArtistsSort = "rechord.sort.localArtists"
        static let localFoldersSort = "rechord.sort.localFolders"

        static let likedSongs = "rechord.library.likedSongs"
        static let dislikedSongIds = "rechord.library.dislikedSongIds"
        static let pinnedPlaylistIds = "rechord.library.pinnedPlaylistIds"
    }
}
