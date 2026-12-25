import Foundation
import Observation

extension AppSettings {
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

    // MARK: - Favorite Local Music Artists (Android v1.32.4 #135 Parity)

    public func isFavoriteLocalArtist(_ browseId: String) -> Bool {
        let canonical = FavoriteLocalArtist.canonicalBrowseId(browseId)
        return favoriteLocalArtists.contains { FavoriteLocalArtist.canonicalBrowseId($0.browseId) == canonical }
    }

    @discardableResult
    public func toggleFavoriteLocalArtist(_ artist: FavoriteLocalArtist) -> Bool {
        let updated = FavoriteLocalArtist.toggled(in: favoriteLocalArtists, artist: artist)
        if updated != favoriteLocalArtists {
            favoriteLocalArtists = updated
        }
        return isFavoriteLocalArtist(artist.browseId)
    }

    /// Convenience snapshot of current user-configurable AutoMix options.
    public var automixOptions: AutomixOptions {
        AutomixOptions(
            preset: automixStylePreset,
            loudnessMatchEnabled: automixLoudnessMatch,
            harmonicAwareEnabled: automixHarmonicAware
        )
    }

    func saveCodable<T: Encodable>(_ value: T, forKey key: String) {
        guard !lockedCorruptKeys.contains(key) else { return }
        if let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: key)
        }
    }

    static func loadCodable<T: Decodable>(_ defaults: UserDefaults, forKey key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    static func loadCodableGuarded<T: Decodable>(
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

    static func loadLossyArray<Element: Decodable & Sendable>(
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

    enum Keys {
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
        static let automixEnabled = "rechord.audio.automixEnabled"
        static let automixStylePreset = "rechord.audio.automixStylePreset"
        static let automixLoudnessMatch = "rechord.audio.automixLoudnessMatch"
        static let automixHarmonicAware = "rechord.audio.automixHarmonicAware"
        static let automixLiveBadge = "rechord.audio.automixLiveBadge"
        static let automixSmartQueueOrder = "rechord.audio.automixSmartQueueOrder"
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
        static let favoriteLocalArtists = "rechord.library.favoriteLocalArtists"
    }
}
