// ReChordCore — Observable settings store (single source of truth for iOS preferences).
// Mirrors Android ReChord's complete 12-category Settings hierarchy.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Observation

/// Observable user settings persisted atomically to UserDefaults.
@MainActor
@Observable
public final class AppSettings {
    let defaults: UserDefaults
    @ObservationIgnored
    var lockedCorruptKeys: Set<String> = []

    /// Keys whose persisted JSON failed to decode at launch and are write-locked to prevent clobbering.
    public var corruptedKeys: Set<String> { lockedCorruptKeys }

    // MARK: - App Mode & Onboarding (Online & Local vs Local Only)
    public var appMode: AppMode {
        didSet { defaults.set(appMode.rawValue, forKey: Keys.appMode) }
    }
    /// True once the listener has completed the initial welcome/onboarding flow.
    public var hasCompletedOnboarding: Bool {
        didSet { defaults.set(hasCompletedOnboarding, forKey: Keys.hasCompletedOnboarding) }
    }
    /// Listener display name captured during onboarding (shared with Listen Together).
    public var userDisplayName: String {
        didSet { defaults.set(userDisplayName, forKey: Keys.userDisplayName) }
    }

    // MARK: - Account & Scrobbling (non-secret preferences; tokens live exclusively in KeychainStore)
    public var listenBrainzEnabled: Bool { didSet { defaults.set(listenBrainzEnabled, forKey: Keys.listenBrainzEnabled) } }
    public var scrobblePrimaryArtistOnly: Bool { didSet { defaults.set(scrobblePrimaryArtistOnly, forKey: Keys.scrobblePrimaryArtistOnly) } }
    public var discordRpcEnabled: Bool { didSet { defaults.set(discordRpcEnabled, forKey: Keys.discordRpcEnabled) } }
    public var discordUsername: String { didSet { defaults.set(discordUsername, forKey: Keys.discordUsername) } }
    public var discordDisplayName: String { didSet { defaults.set(discordDisplayName, forKey: Keys.discordDisplayName) } }
    public var discordAvatarHash: String { didSet { defaults.set(discordAvatarHash, forKey: Keys.discordAvatarHash) } }
    public var discordStatus: String { didSet { defaults.set(discordStatus, forKey: Keys.discordStatus) } }
    public var discordActivityKind: String { didSet { defaults.set(discordActivityKind, forKey: Keys.discordActivityKind) } }
    public var discordActivityName: String { didSet { defaults.set(discordActivityName, forKey: Keys.discordActivityName) } }
    public var discordArtworkSource: String { didSet { defaults.set(discordArtworkSource, forKey: Keys.discordArtworkSource) } }
    public var discordUseDetails: Bool { didSet { defaults.set(discordUseDetails, forKey: Keys.discordUseDetails) } }
    public var discordShowAudioQuality: Bool { didSet { defaults.set(discordShowAudioQuality, forKey: Keys.discordShowAudioQuality) } }
    public var discordShowOutputDevice: Bool { didSet { defaults.set(discordShowOutputDevice, forKey: Keys.discordShowOutputDevice) } }
    public var discordAdvancedMode: Bool { didSet { defaults.set(discordAdvancedMode, forKey: Keys.discordAdvancedMode) } }
    public var discordButton1Text: String { didSet { defaults.set(discordButton1Text, forKey: Keys.discordButton1Text) } }
    public var discordButton1Visible: Bool { didSet { defaults.set(discordButton1Visible, forKey: Keys.discordButton1Visible) } }
    public var discordButton2Text: String { didSet { defaults.set(discordButton2Text, forKey: Keys.discordButton2Text) } }
    public var discordButton2Visible: Bool { didSet { defaults.set(discordButton2Visible, forKey: Keys.discordButton2Visible) } }
    public var discordInfoDismissed: Bool { didSet { defaults.set(discordInfoDismissed, forKey: Keys.discordInfoDismissed) } }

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
    /// In-app ReChord stereo-widener spatial effect (bypassed in Pure Path or Dolby Atmos).
    public var spatialAudio: Bool {
        didSet { defaults.set(spatialAudio, forKey: Keys.spatialAudio) }
    }
    public var jioSaavnEnabled: Bool {
        didSet { defaults.set(jioSaavnEnabled, forKey: Keys.jioSaavnEnabled) }
    }
    public var sourceUpgradeSlackSeconds: Int {
        didSet {
            let clamped = max(0, min(30, sourceUpgradeSlackSeconds))
            if sourceUpgradeSlackSeconds != clamped {
                sourceUpgradeSlackSeconds = clamped
                return
            }
            defaults.set(clamped, forKey: Keys.sourceUpgradeSlackSeconds)
        }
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
    public var crossfadeSeconds: Double { didSet { defaults.set(crossfadeSeconds, forKey: Keys.crossfadeSeconds) } }
    public var automixEnabled: Bool { didSet { defaults.set(automixEnabled, forKey: Keys.automixEnabled) } }
    public var automixStylePreset: AutomixStylePreset { didSet { defaults.set(automixStylePreset.rawValue, forKey: Keys.automixStylePreset) } }
    public var automixPerformanceMode: AutomixPerformanceMode { didSet { defaults.set(automixPerformanceMode.rawValue, forKey: Keys.automixPerformanceMode) } }
    public var automixLoudnessMatch: Bool { didSet { defaults.set(automixLoudnessMatch, forKey: Keys.automixLoudnessMatch) } }
    public var automixHarmonicAware: Bool { didSet { defaults.set(automixHarmonicAware, forKey: Keys.automixHarmonicAware) } }
    public var automixLiveBadge: Bool { didSet { defaults.set(automixLiveBadge, forKey: Keys.automixLiveBadge) } }
    public var automixSmartQueueOrder: Bool { didSet { defaults.set(automixSmartQueueOrder, forKey: Keys.automixSmartQueueOrder) } }
    public var automixArtTransition: Bool { didSet { defaults.set(automixArtTransition, forKey: Keys.automixArtTransition) } }
    public var automixMiniArtTransition: Bool { didSet { defaults.set(automixMiniArtTransition, forKey: Keys.automixMiniArtTransition) } }
    public var gaplessPlayback: Bool { didSet { defaults.set(gaplessPlayback, forKey: Keys.gaplessPlayback) } }
    public var skipSilence: Bool { didSet { defaults.set(skipSilence, forKey: Keys.skipSilence) } }
    public var audioNormalization: Bool { didSet { defaults.set(audioNormalization, forKey: Keys.audioNormalization) } }
    public var loudnessOffOnSpeaker: Bool { didSet { defaults.set(loudnessOffOnSpeaker, forKey: Keys.loudnessOffOnSpeaker) } }
    public var playResetsShuffle: Bool { didSet { defaults.set(playResetsShuffle, forKey: Keys.playResetsShuffle) } }
    public var continueNextAlbum: Bool { didSet { defaults.set(continueNextAlbum, forKey: Keys.continueNextAlbum) } }
    public var playbackFadeMs: Int {
        didSet {
            let sanitized = Self.sanitizePlaybackFadeMs(playbackFadeMs)
            if playbackFadeMs != sanitized {
                playbackFadeMs = sanitized
                return
            }
            defaults.set(sanitized, forKey: Keys.playbackFadeMs)
            defaults.set(sanitized > 0, forKey: Keys.playbackFade)
        }
    }
    public var sleepTimerFadeOut: Bool { didSet { defaults.set(sleepTimerFadeOut, forKey: Keys.sleepTimerFadeOut) } }

    // MARK: - 12-Band Equalizer, Tone Pad & Parametric EQ (PEQ)
    public var eqEnabled: Bool {
        didSet { defaults.set(eqEnabled, forKey: Keys.eqEnabled) }
    }
    public var eqMode: EqualizerMode {
        didSet {
            defaults.set(eqMode.rawValue, forKey: Keys.eqMode)
            let shouldUseTonePad = eqMode == .dynamic
            if eqUseTonePad != shouldUseTonePad {
                eqUseTonePad = shouldUseTonePad
            }
        }
    }
    public var eqUseTonePad: Bool {
        didSet {
            defaults.set(eqUseTonePad, forKey: Keys.eqUseTonePad)
            if eqUseTonePad && eqMode != .dynamic {
                eqMode = .dynamic
            } else if !eqUseTonePad && eqMode == .dynamic {
                eqMode = .manual
            }
        }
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
    public var peqProfiles: [PeqProfile] {
        didSet { saveCodable(peqProfiles, forKey: Keys.peqProfiles) }
    }
    public var activePeqProfileId: String? {
        didSet {
            if let id = activePeqProfileId, !id.isEmpty {
                defaults.set(id, forKey: Keys.activePeqProfileId)
            } else {
                defaults.removeObject(forKey: Keys.activePeqProfileId)
            }
        }
    }

    // MARK: - Playback Speed, Pitch & Concert Tuning
    public var playbackSpeed: Float {
        didSet {
            let clamped = PlaybackTuning.clampSpeed(playbackSpeed)
            if playbackSpeed != clamped {
                playbackSpeed = clamped
                return
            }
            defaults.set(clamped, forKey: Keys.playbackSpeed)
        }
    }
    public var playbackPitchSemitones: Float {
        didSet {
            let clamped = PlaybackTuning.clampSemitones(playbackPitchSemitones)
            if playbackPitchSemitones != clamped {
                playbackPitchSemitones = clamped
                return
            }
            defaults.set(clamped, forKey: Keys.playbackPitchSemitones)
        }
    }
    public var concertTuning: ConcertTuning {
        didSet { defaults.set(concertTuning.rawValue, forKey: Keys.concertTuning) }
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
    public var nowPlayingSkin: NowPlayingSkin { didSet { defaults.set(nowPlayingSkin.rawValue, forKey: Keys.nowPlayingSkin) } }
    public var vinylFinish: VinylFinish { didSet { defaults.set(vinylFinish.rawValue, forKey: Keys.vinylFinish) } }
    public var vinylColorMode: VinylColorMode { didSet { defaults.set(vinylColorMode.rawValue, forKey: Keys.vinylColorMode) } }
    public var vinylFullDisc: Bool { didSet { defaults.set(vinylFullDisc, forKey: Keys.vinylFullDisc) } }
    public var vinylCustomColorHex: String? {
        didSet {
            if let hex = vinylCustomColorHex, !hex.isEmpty { defaults.set(hex, forKey: Keys.vinylCustomColorHex) }
            else { defaults.removeObject(forKey: Keys.vinylCustomColorHex) }
        }
    }
    public var vinylSecondaryColorHex: String? {
        didSet {
            if let hex = vinylSecondaryColorHex, !hex.isEmpty { defaults.set(hex, forKey: Keys.vinylSecondaryColorHex) }
            else { defaults.removeObject(forKey: Keys.vinylSecondaryColorHex) }
        }
    }
    public var tapeDeckFinish: TapeDeckFinish { didSet { defaults.set(tapeDeckFinish.rawValue, forKey: Keys.tapeDeckFinish) } }
    public var tapeDeckCover: TapeReelCover { didSet { defaults.set(tapeDeckCover.rawValue, forKey: Keys.tapeDeckCover) } }
    public var tapeDeckColorMode: TapeReelColorMode { didSet { defaults.set(tapeDeckColorMode.rawValue, forKey: Keys.tapeDeckColorMode) } }
    public var tapeColor: TapeColor { didSet { defaults.set(tapeColor.rawValue, forKey: Keys.tapeColor) } }
    public var tapeDeckCustomColorHex: String? {
        didSet {
            if let hex = tapeDeckCustomColorHex, !hex.isEmpty { defaults.set(hex, forKey: Keys.tapeDeckCustomColorHex) }
            else { defaults.removeObject(forKey: Keys.tapeDeckCustomColorHex) }
        }
    }
    public var speakerConeFinish: SpeakerConeFinish { didSet { defaults.set(speakerConeFinish.rawValue, forKey: Keys.speakerConeFinish) } }
    public var speakerColorMode: SpeakerColorMode { didSet { defaults.set(speakerColorMode.rawValue, forKey: Keys.speakerColorMode) } }
    public var speakerCustomColorHex: String? {
        didSet {
            if let hex = speakerCustomColorHex, !hex.isEmpty { defaults.set(hex, forKey: Keys.speakerCustomColorHex) }
            else { defaults.removeObject(forKey: Keys.speakerCustomColorHex) }
        }
    }
    public var speakerFullView: Bool { didSet { defaults.set(speakerFullView, forKey: Keys.speakerFullView) } }
    public var speakerMoveWithMusic: Bool { didSet { defaults.set(speakerMoveWithMusic, forKey: Keys.speakerMoveWithMusic) } }
    public var playerTheme: PlayerTheme { didSet { defaults.set(playerTheme.rawValue, forKey: Keys.playerTheme) } }
    public var spotifyCanvasAutoHide: Bool { didSet { defaults.set(spotifyCanvasAutoHide, forKey: Keys.spotifyCanvasAutoHide) } }
    public var videoAspectSquare: Bool { didSet { defaults.set(videoAspectSquare, forKey: Keys.videoAspectSquare) } }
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
    public var preferredTheme: AppThemePreference {
        didSet { defaults.set(preferredTheme.rawValue, forKey: Keys.preferredTheme) }
    }
    public var appFontStyle: AppFontStyle {
        didSet { defaults.set(appFontStyle.rawValue, forKey: Keys.appFontStyle) }
    }
    public var disableBlendEffects: Bool {
        didSet { defaults.set(disableBlendEffects, forKey: Keys.disableBlendEffects) }
    }
    public var liquidGlassEnabled: Bool {
        didSet { defaults.set(liquidGlassEnabled, forKey: Keys.liquidGlassEnabled) }
    }
    public var artistSignaturesEnabled: Bool {
        didSet { defaults.set(artistSignaturesEnabled, forKey: Keys.artistSignaturesEnabled) }
    }
    public var appIconOption: AppIconOption {
        didSet { defaults.set(appIconOption.rawValue, forKey: Keys.appIconOption) }
    }
    public var hideVolumeBar: Bool { didSet { defaults.set(hideVolumeBar, forKey: Keys.hideVolumeBar) } }
    public var hideVolumeBarVinyl: Bool { didSet { defaults.set(hideVolumeBarVinyl, forKey: Keys.hideVolumeBarVinyl) } }
    public var hideVolumeBarPoster: Bool { didSet { defaults.set(hideVolumeBarPoster, forKey: Keys.hideVolumeBarPoster) } }
    public var hideVolumeBarTapeDeck: Bool { didSet { defaults.set(hideVolumeBarTapeDeck, forKey: Keys.hideVolumeBarTapeDeck) } }
    public var hideVolumeBarSpeaker: Bool { didSet { defaults.set(hideVolumeBarSpeaker, forKey: Keys.hideVolumeBarSpeaker) } }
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
    public var libraryScrollStyle: LibraryScrollStyle {
        didSet { defaults.set(libraryScrollStyle.rawValue, forKey: Keys.libraryScrollStyle) }
    }
    public var localIgnoreArticles: LocalIgnoreArticlesMode {
        didSet { defaults.set(localIgnoreArticles.rawValue, forKey: Keys.localIgnoreArticles) }
    }
    public var filterNonMusicAudio: Bool {
        didSet { defaults.set(filterNonMusicAudio, forKey: Keys.filterNonMusicAudio) }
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
    public var localCategorySorts: [String: LocalMusicSort] {
        didSet { saveCodable(localCategorySorts, forKey: Keys.localCategorySorts) }
    }
    public var localCategoryViewModes: [String: LocalViewMode] {
        didSet { saveCodable(localCategoryViewModes, forKey: Keys.localCategoryViewModes) }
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
    public var streamAudioCacheUnlimited: Bool {
        didSet { defaults.set(streamAudioCacheUnlimited, forKey: Keys.streamAudioCacheUnlimited) }
    }
    public var showCacheFolder: Bool {
        didSet { defaults.set(showCacheFolder, forKey: Keys.showCacheFolder) }
    }

    // MARK: - Backup & Replay, Miscellaneous, Language & Apple Watch
    public var replayGenresEnabled: Bool {
        didSet { defaults.set(replayGenresEnabled, forKey: Keys.replayGenresEnabled) }
    }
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
    public var smartVersionAlignment: Bool {
        didSet { defaults.set(smartVersionAlignment, forKey: Keys.smartVersionAlignment) }
    }
    public var showBestPart: Bool {
        didSet { defaults.set(showBestPart, forKey: Keys.showBestPart) }
    }
    /// Disabled on iOS — retained as a computed no-op flag for v1 backup compatibility.
    public var showNerdStats: Bool {
        get { false }
        set { defaults.set(false, forKey: Keys.showNerdStats) }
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
    public var appleWatchSyncEnabled: Bool {
        didSet { defaults.set(appleWatchSyncEnabled, forKey: Keys.appleWatchSyncEnabled) }
    }
    public var appleWatchShowLyrics: Bool {
        didSet { defaults.set(appleWatchShowLyrics, forKey: Keys.appleWatchShowLyrics) }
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
    public internal(set) var likedSongs: [Song] {
        didSet { saveCodable(likedSongs, forKey: Keys.likedSongs) }
    }
    public internal(set) var dislikedSongIds: Set<String> {
        didSet { saveCodable(Array(dislikedSongIds), forKey: Keys.dislikedSongIds) }
    }
    public internal(set) var pinnedPlaylistIds: [String] {
        didSet { saveCodable(pinnedPlaylistIds, forKey: Keys.pinnedPlaylistIds) }
    }
    public internal(set) var favoriteLocalArtists: [FavoriteLocalArtist] {
        didSet { saveCodable(favoriteLocalArtists, forKey: Keys.favoriteLocalArtists) }
    }

    /// Optional hook fired whenever the user adds a song to Liked Songs (used for `autoDownloadLiked`).
    @ObservationIgnored
    public var onSongLiked: (@MainActor (Song) -> Void)?

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults

        self.appMode = defaults.string(forKey: Keys.appMode).flatMap(AppMode.init) ?? .onlineAndLocal
        self.hasCompletedOnboarding = defaults.object(forKey: Keys.hasCompletedOnboarding) as? Bool ?? false
        self.userDisplayName = defaults.string(forKey: Keys.userDisplayName) ?? ""
        self.listenBrainzEnabled = defaults.object(forKey: Keys.listenBrainzEnabled) as? Bool ?? false
        self.scrobblePrimaryArtistOnly = defaults.object(forKey: Keys.scrobblePrimaryArtistOnly) as? Bool ?? false
        self.discordRpcEnabled = defaults.object(forKey: Keys.discordRpcEnabled) as? Bool ?? true
        self.discordUsername = defaults.string(forKey: Keys.discordUsername) ?? ""
        self.discordDisplayName = defaults.string(forKey: Keys.discordDisplayName) ?? ""
        self.discordAvatarHash = defaults.string(forKey: Keys.discordAvatarHash) ?? ""
        self.discordStatus = defaults.string(forKey: Keys.discordStatus) ?? "online"
        self.discordActivityKind = defaults.string(forKey: Keys.discordActivityKind) ?? "listening"
        self.discordActivityName = defaults.string(forKey: Keys.discordActivityName) ?? ""
        self.discordArtworkSource = defaults.string(forKey: Keys.discordArtworkSource) ?? "auto"
        self.discordUseDetails = defaults.object(forKey: Keys.discordUseDetails) as? Bool ?? false
        self.discordShowAudioQuality = defaults.object(forKey: Keys.discordShowAudioQuality) as? Bool ?? true
        self.discordShowOutputDevice = defaults.object(forKey: Keys.discordShowOutputDevice) as? Bool ?? true
        self.discordAdvancedMode = defaults.object(forKey: Keys.discordAdvancedMode) as? Bool ?? false
        self.discordButton1Text = defaults.string(forKey: Keys.discordButton1Text) ?? ""
        self.discordButton1Visible = defaults.object(forKey: Keys.discordButton1Visible) as? Bool ?? true
        self.discordButton2Text = defaults.string(forKey: Keys.discordButton2Text) ?? ""
        self.discordButton2Visible = defaults.object(forKey: Keys.discordButton2Visible) as? Bool ?? true
        self.discordInfoDismissed = defaults.object(forKey: Keys.discordInfoDismissed) as? Bool ?? false

        let savedDirect = defaults.object(forKey: Keys.directSourceStream) as? Bool
        let savedSeamless = defaults.object(forKey: Keys.seamlessQualityUpgrade) as? Bool
        let resolvedDirect = savedDirect ?? true
        let resolvedSeamless = resolvedDirect ? false : (savedSeamless ?? false)
        self.directSourceStream = resolvedDirect
        self.seamlessQualityUpgrade = resolvedSeamless
        self.wifiAudioQuality = StreamingAudioQuality.fromStored(defaults.string(forKey: Keys.wifiAudioQuality)) ?? .lossless
        self.mobileAudioQuality = StreamingAudioQuality.fromStored(defaults.string(forKey: Keys.mobileAudioQuality)) ?? .medium
        self.dolbyAtmosSpatial = defaults.object(forKey: Keys.dolbyAtmosSpatial) as? Bool ?? false
        self.spatialAudio = defaults.object(forKey: Keys.spatialAudio) as? Bool ?? false
        self.jioSaavnEnabled = defaults.object(forKey: Keys.jioSaavnEnabled) as? Bool ?? false
        self.sourceUpgradeSlackSeconds = max(0, min(30, defaults.object(forKey: Keys.sourceUpgradeSlackSeconds) as? Int ?? 5))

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
        let savedRGMode = ReplayGainMode.fromStored(defaults.string(forKey: Keys.replayGainMode))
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
        self.automixEnabled = defaults.object(forKey: Keys.automixEnabled) as? Bool ?? false
        self.automixStylePreset = defaults.string(forKey: Keys.automixStylePreset).flatMap(AutomixStylePreset.init) ?? .auto
        self.automixPerformanceMode = AutomixPerformanceMode.fromStored(defaults.string(forKey: Keys.automixPerformanceMode)) ?? .balanced
        self.automixLoudnessMatch = defaults.object(forKey: Keys.automixLoudnessMatch) as? Bool ?? true
        self.automixHarmonicAware = defaults.object(forKey: Keys.automixHarmonicAware) as? Bool ?? true
        self.automixLiveBadge = defaults.object(forKey: Keys.automixLiveBadge) as? Bool ?? true
        self.automixSmartQueueOrder = defaults.object(forKey: Keys.automixSmartQueueOrder) as? Bool ?? false
        self.automixArtTransition = defaults.object(forKey: Keys.automixArtTransition) as? Bool ?? true
        self.automixMiniArtTransition = defaults.object(forKey: Keys.automixMiniArtTransition) as? Bool ?? true
        self.gaplessPlayback = defaults.object(forKey: Keys.gaplessPlayback) as? Bool ?? true
        self.skipSilence = defaults.object(forKey: Keys.skipSilence) as? Bool ?? false
        self.audioNormalization = defaults.object(forKey: Keys.audioNormalization) as? Bool ?? false
        self.loudnessOffOnSpeaker = defaults.object(forKey: Keys.loudnessOffOnSpeaker) as? Bool ?? true
        self.playResetsShuffle = defaults.object(forKey: Keys.playResetsShuffle) as? Bool ?? false
        self.continueNextAlbum = defaults.object(forKey: Keys.continueNextAlbum) as? Bool ?? false
        if let storedFadeMs = defaults.object(forKey: Keys.playbackFadeMs) as? Int {
            self.playbackFadeMs = Self.sanitizePlaybackFadeMs(storedFadeMs)
        } else if let legacyFade = defaults.object(forKey: Keys.playbackFade) as? Bool {
            self.playbackFadeMs = legacyFade ? 200 : 0
        } else {
            self.playbackFadeMs = 0
        }
        self.sleepTimerFadeOut = defaults.object(forKey: Keys.sleepTimerFadeOut) as? Bool ?? true

        self.eqEnabled = defaults.object(forKey: Keys.eqEnabled) as? Bool ?? false
        let savedUseTonePad = defaults.object(forKey: Keys.eqUseTonePad) as? Bool
        let resolvedEqMode: EqualizerMode
        if let storedMode = EqualizerMode.fromStored(defaults.string(forKey: Keys.eqMode)) {
            resolvedEqMode = storedMode
        } else if let savedUseTonePad {
            resolvedEqMode = savedUseTonePad ? .dynamic : .manual
        } else {
            resolvedEqMode = .dynamic
        }
        self.eqMode = resolvedEqMode
        self.eqUseTonePad = resolvedEqMode == .dynamic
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
        self.peqProfiles = Self.loadLossyArray(defaults, forKey: Keys.peqProfiles, corruptKeys: &corruptKeys) ?? []
        self.activePeqProfileId = defaults.string(forKey: Keys.activePeqProfileId)

        let loadedSpeed = defaults.object(forKey: Keys.playbackSpeed) as? Float ?? PlaybackTuning.speedDefault
        self.playbackSpeed = PlaybackTuning.clampSpeed(loadedSpeed)
        let loadedPitch = defaults.object(forKey: Keys.playbackPitchSemitones) as? Float ?? PlaybackTuning.pitchSemitonesDefault
        self.playbackPitchSemitones = PlaybackTuning.clampSemitones(loadedPitch)
        if let storedTuning = ConcertTuning.fromStored(defaults.string(forKey: Keys.concertTuning)) {
            self.concertTuning = storedTuning
        } else if (defaults.object(forKey: Keys.legacyTuning432Hz) as? Bool) == true {
            self.concertTuning = .a4_432
        } else {
            self.concertTuning = .standard440
        }

        self.contentLanguage = defaults.string(forKey: Keys.contentLanguage) ?? "System"
        self.contentRegion = defaults.string(forKey: Keys.contentRegion) ?? "Auto"
        self.hideExplicitContent = defaults.object(forKey: Keys.hideExplicitContent) as? Bool ?? false
        self.preferAudioOnly = defaults.object(forKey: Keys.preferAudioOnly) as? Bool ?? true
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
        let rawVinylFinish = defaults.string(forKey: Keys.vinylFinish)
        let savedVinylMode = VinylColorMode.fromStored(defaults.string(forKey: Keys.vinylColorMode))
        let savedVinylHex = defaults.string(forKey: Keys.vinylCustomColorHex)
        if savedVinylMode == nil, let legacy = VinylFinish.migrateLegacyPreset(rawVinylFinish) {
            self.vinylFinish = legacy.finish
            self.vinylColorMode = legacy.colorMode ?? (savedVinylHex != nil ? .custom : .black)
            self.vinylCustomColorHex = savedVinylHex ?? legacy.customHex
        } else {
            self.vinylFinish = VinylFinish.fromStored(rawVinylFinish) ?? .plain
            self.vinylColorMode = savedVinylMode ?? (savedVinylHex != nil ? .custom : .black)
            self.vinylCustomColorHex = savedVinylHex
        }
        self.vinylFullDisc = defaults.object(forKey: Keys.vinylFullDisc) as? Bool ?? false
        self.vinylSecondaryColorHex = defaults.string(forKey: Keys.vinylSecondaryColorHex)
        let savedTapeHex = defaults.string(forKey: Keys.tapeDeckCustomColorHex)
        self.tapeDeckFinish = TapeDeckFinish.fromStored(defaults.string(forKey: Keys.tapeDeckFinish)) ?? .aluminum
        self.tapeDeckCover = TapeReelCover.fromStored(defaults.string(forKey: Keys.tapeDeckCover)) ?? .center
        self.tapeDeckColorMode = TapeReelColorMode.fromStored(defaults.string(forKey: Keys.tapeDeckColorMode)) ?? (savedTapeHex != nil ? .custom : .natural)
        self.tapeColor = TapeColor.fromStored(defaults.string(forKey: Keys.tapeColor)) ?? .brown
        self.tapeDeckCustomColorHex = savedTapeHex
        self.speakerConeFinish = SpeakerConeFinish.fromStored(defaults.string(forKey: Keys.speakerConeFinish)) ?? .paper
        self.speakerColorMode = SpeakerColorMode.fromStored(defaults.string(forKey: Keys.speakerColorMode)) ?? .graphite
        self.speakerCustomColorHex = defaults.string(forKey: Keys.speakerCustomColorHex)
        self.speakerFullView = defaults.object(forKey: Keys.speakerFullView) as? Bool ?? false
        self.speakerMoveWithMusic = defaults.object(forKey: Keys.speakerMoveWithMusic) as? Bool ?? true
        self.playerTheme = PlayerTheme.fromStored(defaults.string(forKey: Keys.playerTheme)) ?? .default
        self.spotifyCanvasAutoHide = defaults.object(forKey: Keys.spotifyCanvasAutoHide) as? Bool ?? true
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
        self.appFontStyle = defaults.string(forKey: Keys.appFontStyle).flatMap(AppFontStyle.init) ?? .default
        self.disableBlendEffects = defaults.object(forKey: Keys.disableBlendEffects) as? Bool ?? false
        self.liquidGlassEnabled = defaults.object(forKey: Keys.liquidGlassEnabled) as? Bool ?? true
        self.artistSignaturesEnabled = defaults.object(forKey: Keys.artistSignaturesEnabled) as? Bool ?? true
        self.appIconOption = defaults.string(forKey: Keys.appIconOption).flatMap(AppIconOption.init) ?? .default
        let legacyHideVolume = defaults.object(forKey: Keys.hideVolumeBar) as? Bool ?? false
        self.hideVolumeBar = legacyHideVolume
        self.hideVolumeBarVinyl = defaults.object(forKey: Keys.hideVolumeBarVinyl) as? Bool ?? legacyHideVolume
        self.hideVolumeBarPoster = defaults.object(forKey: Keys.hideVolumeBarPoster) as? Bool ?? legacyHideVolume
        self.hideVolumeBarTapeDeck = defaults.object(forKey: Keys.hideVolumeBarTapeDeck) as? Bool ?? legacyHideVolume
        self.hideVolumeBarSpeaker = defaults.object(forKey: Keys.hideVolumeBarSpeaker) as? Bool ?? legacyHideVolume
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
        self.libraryScrollStyle = defaults.string(forKey: Keys.libraryScrollStyle).flatMap(LibraryScrollStyle.init) ?? .alphabet
        self.localIgnoreArticles = defaults.string(forKey: Keys.localIgnoreArticles).flatMap(LocalIgnoreArticlesMode.init) ?? .the
        self.filterNonMusicAudio = defaults.object(forKey: Keys.filterNonMusicAudio) as? Bool ?? true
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
        self.localCategorySorts = Self.loadCodable(defaults, forKey: Keys.localCategorySorts) ?? [:]
        self.localCategoryViewModes = Self.loadCodable(defaults, forKey: Keys.localCategoryViewModes) ?? [:]

        self.maxArtworkCacheMb = defaults.object(forKey: Keys.maxArtworkCacheMb) as? Int ?? 128
        self.cacheStreamedAudio = defaults.object(forKey: Keys.cacheStreamedAudio) as? Bool ?? false
        self.maxStreamAudioCacheMb = Self.clampStreamAudioCacheMb(
            defaults.object(forKey: Keys.maxStreamAudioCacheMb) as? Int ?? 512
        )
        self.streamAudioCacheUnlimited = defaults.object(forKey: Keys.streamAudioCacheUnlimited) as? Bool ?? false
        self.showCacheFolder = defaults.object(forKey: Keys.showCacheFolder) as? Bool ?? false

        self.replayGenresEnabled = defaults.object(forKey: Keys.replayGenresEnabled) as? Bool ?? true
        self.keepScreenOnMode = defaults.string(forKey: Keys.keepScreenOnMode).flatMap(KeepScreenOnMode.init) ?? .off
        self.playNextOnSwipe = defaults.object(forKey: Keys.playNextOnSwipe) as? Bool ?? true
        self.dontRepeatSongs = defaults.object(forKey: Keys.dontRepeatSongs) as? Bool ?? false
        self.showQueueHistory = defaults.object(forKey: Keys.showQueueHistory) as? Bool ?? true
        self.hideSongStatus = defaults.object(forKey: Keys.hideSongStatus) as? Bool ?? false
        self.smartVersionAlignment = defaults.object(forKey: Keys.smartVersionAlignment) as? Bool ?? true
        self.showBestPart = defaults.object(forKey: Keys.showBestPart) as? Bool ?? true
        if defaults.bool(forKey: Keys.showNerdStats) {
            defaults.set(false, forKey: Keys.showNerdStats)
        }
        self.hapticFeedback = defaults.object(forKey: Keys.hapticFeedback) as? Bool ?? true
        self.secureDnsMode = SecureDnsMode.fromStored(defaults.string(forKey: Keys.secureDnsMode))
        self.secureDnsCustomUrl = defaults.string(forKey: Keys.secureDnsCustomUrl) ?? ""
        self.appLanguageCode = defaults.string(forKey: Keys.appLanguageCode) ?? "system"
        self.appleWatchSyncEnabled = defaults.object(forKey: Keys.appleWatchSyncEnabled) as? Bool ?? true
        self.appleWatchShowLyrics = defaults.object(forKey: Keys.appleWatchShowLyrics) as? Bool ?? true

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
        let loadedFavoriteArtists: [FavoriteLocalArtist] = Self.loadLossyArray(defaults, forKey: Keys.favoriteLocalArtists, corruptKeys: &corruptKeys) ?? []
        self.favoriteLocalArtists = FavoriteLocalArtist.sanitize(loadedFavoriteArtists)
        self.lockedCorruptKeys = corruptKeys
    }
}
