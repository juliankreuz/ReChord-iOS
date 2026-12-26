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

    // MARK: - Per-Category Local Music Sort & View Mode (Android LocalMusicViewPrefs Parity)

    /// Returns the persisted sort order for a Local Music category, falling back to legacy settings and category defaults.
    public func localSort(for category: LocalMusicCategory) -> LocalMusicSort {
        if let saved = localCategorySorts[category.rawValue] {
            return saved
        }
        switch category {
        case .songs:
            return LocalMusicSort.fromLegacy(localSongsSort)
        case .albums:
            return LocalMusicSort.fromLegacy(localAlbumsSort)
        case .artists, .albumArtists:
            return LocalMusicSort.fromLegacy(localArtistsSort)
        case .folders:
            return LocalMusicSort.fromLegacy(localFoldersSort)
        default:
            return category.defaultSort
        }
    }

    /// Persists a Local Music category's sort order.
    public func setLocalSort(_ sort: LocalMusicSort, for category: LocalMusicCategory) {
        var updated = localCategorySorts
        updated[category.rawValue] = sort
        localCategorySorts = updated
    }

    /// Returns the persisted List/Grid view mode for a Local Music category, falling back to `localViewMode`.
    public func localViewMode(for category: LocalMusicCategory) -> LocalViewMode {
        guard category.supportsGridView else { return .list }
        return localCategoryViewModes[category.rawValue] ?? localViewMode
    }

    /// Persists List/Grid view mode for a Local Music category.
    public func setLocalViewMode(_ mode: LocalViewMode, for category: LocalMusicCategory) {
        guard category.supportsGridView else { return }
        var updated = localCategoryViewModes
        updated[category.rawValue] = mode
        localCategoryViewModes = updated
    }

    /// Returns whether the volume bar is hidden for the given Now Playing skin.
    public func hideVolumeBar(for skin: NowPlayingSkin) -> Bool {
        switch skin {
        case .default: return hideVolumeBar
        case .vinyl: return hideVolumeBarVinyl
        case .poster: return hideVolumeBarPoster
        case .tapeDeck: return hideVolumeBarTapeDeck
        case .speaker: return hideVolumeBarSpeaker
        }
    }

    /// Updates the per-skin hide-volume-bar preference.
    public func setHideVolumeBar(_ hidden: Bool, for skin: NowPlayingSkin) {
        switch skin {
        case .default: hideVolumeBar = hidden
        case .vinyl: hideVolumeBarVinyl = hidden
        case .poster: hideVolumeBarPoster = hidden
        case .tapeDeck: hideVolumeBarTapeDeck = hidden
        case .speaker: hideVolumeBarSpeaker = hidden
        }
    }

    /// Effective minimum audio duration threshold for local music scanning (0 when non-music filtering is disabled).
    public var effectiveLocalMinDurationSeconds: Int {
        filterNonMusicAudio ? localMinDurationSeconds : 0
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

    /// Computes the active `EqCurve` based on current tone-pad, 12-band, or parametric EQ settings.
    public var activeEqCurve: EqCurve {
        activeEqCurve(for: .unknown)
    }

    /// Route-aware active `EqCurve` (returns `.flat` when Auto Pure Path suspends DSP on USB DAC).
    public func activeEqCurve(for routeKind: AudioRouteKind) -> EqCurve {
        guard eqEnabled && !isPurePathEffective(for: routeKind) else { return .flat }
        switch eqMode {
        case .dynamic:
            return EqCurve.tone(x: eqToneX, y: eqToneY, focused: eqToneFocused)
        case .manual:
            return EqCurve.manual(bandsDb: eqBandsDb, manualPreampDb: eqPreampDb, autoPreamp: eqAutoPreamp)
        case .parametric:
            return EqCurve.parametric(profile: activePeqProfile, autoPreamp: eqAutoPreamp)
        }
    }

    public var activePeqProfile: PeqProfile? {
        if let id = activePeqProfileId,
           let matched = peqProfiles.first(where: { $0.id == id }) {
            return matched
        }
        return peqProfiles.first
    }

    /// Imports one or more PEQ profiles, replacing case-insensitive name duplicates in place and selecting the first imported profile.
    @discardableResult
    public func importPeqProfiles(_ incoming: [PeqProfile]) -> PeqProfile? {
        guard !incoming.isEmpty else { return nil }
        var current = peqProfiles
        var firstImported: PeqProfile?
        for raw in incoming {
            let trimmed = raw.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedName = trimmed.isEmpty ? "Imported PEQ" : trimmed
            let existingIdx = current.firstIndex {
                $0.name.caseInsensitiveCompare(resolvedName) == .orderedSame
            }
            let profile: PeqProfile
            if let existingIdx {
                profile = PeqProfile(
                    id: current[existingIdx].id,
                    name: resolvedName,
                    preampDb: raw.preampDb,
                    bands: raw.bands
                )
                current.remove(at: existingIdx)
            } else {
                let rawTrimmedId = raw.id.trimmingCharacters(in: .whitespacesAndNewlines)
                let baseId = rawTrimmedId.isEmpty
                    ? PeqProfileParser.defaultProfileId(name: resolvedName, index: current.count)
                    : rawTrimmedId
                let resolvedId: String
                if current.contains(where: { $0.id == baseId }) {
                    resolvedId = "\(baseId)_\(UUID().uuidString.prefix(8))"
                } else {
                    resolvedId = baseId
                }
                profile = PeqProfile(
                    id: resolvedId,
                    name: resolvedName,
                    preampDb: raw.preampDb,
                    bands: raw.bands
                )
            }
            current.insert(profile, at: 0)
            if firstImported == nil || firstImported?.id == profile.id {
                firstImported = profile
            }
        }
        peqProfiles = current
        if let firstImported {
            setActivePeqProfile(firstImported.id)
        }
        return firstImported
    }

    public func setActivePeqProfile(_ id: String?) {
        activePeqProfileId = id
    }

    @discardableResult
    public func renamePeqProfile(id: String, newName: String) -> Bool {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let duplicateExists = peqProfiles.contains {
            $0.id != id && $0.name.caseInsensitiveCompare(trimmed) == .orderedSame
        }
        guard !duplicateExists else { return false }
        guard peqProfiles.contains(where: { $0.id == id }) else { return false }
        peqProfiles = peqProfiles.map { profile in
            guard profile.id == id else { return profile }
            return PeqProfile(id: profile.id, name: trimmed, preampDb: profile.preampDb, bands: profile.bands)
        }
        return true
    }

    public func deletePeqProfile(id: String) {
        let updated = peqProfiles.filter { $0.id != id }
        peqProfiles = updated
        if activePeqProfileId == id {
            setActivePeqProfile(updated.first?.id)
        }
    }

    public var activeEqualizerLabel: String {
        activeEqualizerLabel(for: .unknown)
    }

    /// Route-aware equalizer summary label (shows "Bypassed" when Auto Pure Path suspends EQ on USB DAC).
    public func activeEqualizerLabel(for routeKind: AudioRouteKind) -> String {
        if isPurePathEffective(for: routeKind) { return "Bypassed" }
        if !eqEnabled { return "Off" }
        switch eqMode {
        case .dynamic:
            return "Tone Pad"
        case .manual:
            if let custom = customEqPresets.first(where: { $0.matches(bandsDb: eqBandsDb, preampDb: eqPreampDb) }) {
                return custom.name
            }
            return EqualizerPreset.matching(bandsDb: eqBandsDb).displayName
        case .parametric:
            return activePeqProfile?.name ?? "PEQ"
        }
    }

    /// Route-aware equalizer menu status for Now Playing overflow and Audio Output sheets.
    public func activeEqualizerMenuStatus(for routeKind: AudioRouteKind = .unknown) -> (value: String, description: String?) {
        if isPurePathEffective(for: routeKind) { return ("Bypassed", nil) }
        if !eqEnabled { return ("Off", nil) }
        switch eqMode {
        case .dynamic:
            return ("Tone Pad", nil)
        case .manual:
            let detail: String
            if let custom = customEqPresets.first(where: { $0.matches(bandsDb: eqBandsDb, preampDb: eqPreampDb) }) {
                detail = custom.name
            } else {
                detail = EqualizerPreset.matching(bandsDb: eqBandsDb).displayName
            }
            return ("12-Band", detail)
        case .parametric:
            return ("PEQ", activePeqProfile?.name)
        }
    }

    public var effectivePlaybackPitch: Float {
        PlaybackTuning.effectivePitch(semitones: playbackPitchSemitones, tuning: concertTuning)
    }

    public var effectivePlaybackPitchCents: Float {
        PlaybackTuning.effectivePitchCents(semitones: playbackPitchSemitones, tuning: concertTuning)
    }

    public var isPlaybackTuningActive: Bool {
        !PlaybackTuning.isDefault(
            speed: playbackSpeed,
            semitones: playbackPitchSemitones,
            tuning: concertTuning
        )
    }

    public func activeSpeedPitchLabel(for routeKind: AudioRouteKind = .unknown) -> String {
        if isPurePathEffective(for: routeKind) { return "Bypassed" }
        return PlaybackTuning.formatSummary(
            speed: playbackSpeed,
            semitones: playbackPitchSemitones,
            tuning: concertTuning
        )
    }

    public func resetPlaybackTuning() {
        playbackSpeed = PlaybackTuning.speedDefault
        playbackPitchSemitones = PlaybackTuning.pitchSemitonesDefault
        concertTuning = .standard440
    }

    public func applyPreset(_ preset: EqualizerPreset) {
        guard preset != .custom else { return }
        eqMode = .manual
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
        eqMode = .manual
        eqBandsDb = EqCurve.migrateBands(preset.bandsDb)
        eqPreampDb = preset.preampDb
        if !eqEnabled { eqEnabled = true }
    }

    public func deleteCustomPreset(id: String) {
        customEqPresets.removeAll { $0.id == id }
    }

    @discardableResult
    public func renameCustomPreset(id: String, newName: String) -> Bool {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let duplicateExists = customEqPresets.contains {
            $0.id != id && $0.name.caseInsensitiveCompare(trimmed) == .orderedSame
        }
        guard !duplicateExists else { return false }
        guard customEqPresets.contains(where: { $0.id == id }) else { return false }
        customEqPresets = customEqPresets.map { preset in
            guard preset.id == id else { return preset }
            return CustomEqualizerPreset(
                id: preset.id,
                name: trimmed,
                bandsDb: preset.bandsDb,
                preampDb: preset.preampDb
            )
        }
        return true
    }

    /// Clamps and snaps playback fade duration to Android's 100 ms steps (`0`, `100`…`1000` ms).
    public nonisolated static func sanitizePlaybackFadeMs(_ ms: Int) -> Int {
        guard ms > 0 else { return 0 }
        let clamped = min(1_000, ms)
        let snapped = ((clamped + 50) / 100) * 100
        return max(100, min(1_000, snapped))
    }

    public nonisolated static let minLyricsOffsetMs: Int = -5_000
    public nonisolated static let maxLyricsOffsetMs: Int = 5_000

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

    public nonisolated static func clampStreamAudioCacheMb(_ value: Int) -> Int {
        max(128, min(10_240, value))
    }

    /// Backward-compatible boolean view over `playbackFadeMs` (`> 0` is enabled; setting `true` uses 200 ms).
    public var playbackFade: Bool {
        get { playbackFadeMs > 0 }
        set { playbackFadeMs = newValue ? 200 : 0 }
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
        static let discordDisplayName = "rechord.discord.displayName"
        static let discordAvatarHash = "rechord.discord.avatarHash"
        static let discordStatus = "rechord.discord.status"
        static let discordActivityKind = "rechord.discord.activityKind"
        static let discordActivityName = "rechord.discord.activityName"
        static let discordArtworkSource = "rechord.discord.artworkSource"
        static let discordUseDetails = "rechord.discord.useDetails"
        static let discordShowAudioQuality = "rechord.discord.showAudioQuality"
        static let discordShowOutputDevice = "rechord.discord.showOutputDevice"
        static let discordAdvancedMode = "rechord.discord.advancedMode"
        static let discordButton1Text = "rechord.discord.button1Text"
        static let discordButton1Visible = "rechord.discord.button1Visible"
        static let discordButton2Text = "rechord.discord.button2Text"
        static let discordButton2Visible = "rechord.discord.button2Visible"
        static let discordInfoDismissed = "rechord.discord.infoDismissed"

        static let directSourceStream = "rechord.sources.directSourceStream"
        static let seamlessQualityUpgrade = "rechord.sources.seamlessQualityUpgrade"
        static let wifiAudioQuality = "rechord.audio.wifiQuality"
        static let mobileAudioQuality = "rechord.audio.mobileQuality"
        static let dolbyAtmosSpatial = "rechord.audio.dolbyAtmosSpatial"
        static let spatialAudio = "rechord.audio.spatialAudio"
        static let jioSaavnEnabled = "rechord.sources.jioSaavnEnabled"
        static let sourceUpgradeSlackSeconds = "rechord.sources.upgradeSlackSeconds"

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
        static let automixPerformanceMode = "rechord.audio.automixPerformanceMode"
        static let automixLoudnessMatch = "rechord.audio.automixLoudnessMatch"
        static let automixHarmonicAware = "rechord.audio.automixHarmonicAware"
        static let automixLiveBadge = "rechord.audio.automixLiveBadge"
        static let automixSmartQueueOrder = "rechord.audio.automixSmartQueueOrder"
        static let automixArtTransition = "rechord.audio.automixArtTransition"
        static let automixMiniArtTransition = "rechord.audio.automixMiniArtTransition"
        static let gaplessPlayback = "rechord.audio.gaplessPlayback"
        static let skipSilence = "rechord.audio.skipSilence"
        static let audioNormalization = "rechord.audio.normalization"
        static let loudnessOffOnSpeaker = "rechord.audio.loudnessOffOnSpeaker"
        static let playResetsShuffle = "rechord.audio.playResetsShuffle"
        static let continueNextAlbum = "rechord.audio.continueNextAlbum"
        static let playbackFade = "rechord.audio.playbackFade"
        static let playbackFadeMs = "rechord.audio.playbackFadeMs"
        static let sleepTimerFadeOut = "rechord.audio.sleepTimerFadeOut"

        static let eqEnabled = "rechord.eq.enabled"
        static let eqMode = "rechord.eq.mode"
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
        static let peqProfiles = "rechord.eq.peqProfiles"
        static let activePeqProfileId = "rechord.eq.activePeqProfileId"

        static let playbackSpeed = "rechord.playback.speed"
        static let playbackPitchSemitones = "rechord.playback.pitchSemitones"
        static let concertTuning = "rechord.playback.concertTuning"
        static let legacyTuning432Hz = "rechord.playback.tuning432Hz"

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
        static let vinylColorMode = "rechord.ui.vinylColorMode"
        static let vinylFullDisc = "rechord.ui.vinylFullDisc"
        static let vinylCustomColorHex = "rechord.ui.vinylCustomColorHex"
        static let vinylSecondaryColorHex = "rechord.ui.vinylSecondaryColorHex"
        static let tapeDeckFinish = "rechord.ui.tapeDeckFinish"
        static let tapeDeckCover = "rechord.ui.tapeDeckCover"
        static let tapeDeckColorMode = "rechord.ui.tapeDeckColorMode"
        static let tapeColor = "rechord.ui.tapeColor"
        static let tapeDeckCustomColorHex = "rechord.ui.tapeDeckCustomColorHex"
        static let speakerConeFinish = "rechord.ui.speakerConeFinish"
        static let speakerColorMode = "rechord.ui.speakerColorMode"
        static let speakerCustomColorHex = "rechord.ui.speakerCustomColorHex"
        static let speakerFullView = "rechord.ui.speakerFullView"
        static let speakerMoveWithMusic = "rechord.ui.speakerMoveWithMusic"
        static let playerTheme = "rechord.ui.playerTheme"
        static let spotifyCanvasAutoHide = "rechord.ui.spotifyCanvasAutoHide"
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
        static let appFontStyle = "rechord.ui.appFontStyle"
        static let disableBlendEffects = "rechord.ui.disableBlendEffects"
        static let liquidGlassEnabled = "rechord.ui.liquidGlassEnabled"
        static let artistSignaturesEnabled = "rechord.ui.artistSignaturesEnabled"
        static let appIconOption = "rechord.ui.appIconOption"
        static let hideVolumeBar = "rechord.ui.hideVolumeBar"
        static let hideVolumeBarVinyl = "rechord.ui.hideVolumeBarVinyl"
        static let hideVolumeBarPoster = "rechord.ui.hideVolumeBarPoster"
        static let hideVolumeBarTapeDeck = "rechord.ui.hideVolumeBarTapeDeck"
        static let hideVolumeBarSpeaker = "rechord.ui.hideVolumeBarSpeaker"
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
        static let libraryScrollStyle = "rechord.local.scrollStyle"
        static let localIgnoreArticles = "rechord.local.ignoreArticles"
        static let filterNonMusicAudio = "rechord.local.filterNonMusicAudio"
        static let localMinDurationSeconds = "rechord.local.minDurationSeconds"
        static let autoScanLocalOnLaunch = "rechord.local.autoScanLocalOnLaunch"
        static let localHubHiddenCategories = "rechord.local.hubHiddenCategories"
        static let localViewMode = "rechord.local.viewMode"
        static let localHiResOnly = "rechord.local.hiResOnly"
        static let localCategorySorts = "rechord.local.categorySorts"
        static let localCategoryViewModes = "rechord.local.categoryViewModes"

        static let maxArtworkCacheMb = "rechord.storage.maxArtworkCacheMb"
        static let cacheStreamedAudio = "rechord.storage.cacheStreamedAudio"
        static let maxStreamAudioCacheMb = "rechord.storage.maxStreamAudioCacheMb"
        static let streamAudioCacheUnlimited = "rechord.storage.streamAudioCacheUnlimited"
        static let showCacheFolder = "rechord.storage.showCacheFolder"

        static let replayGenresEnabled = "rechord.data.replayGenresEnabled"

        static let keepScreenOnMode = "rechord.misc.keepScreenOnMode"
        static let playNextOnSwipe = "rechord.misc.playNextOnSwipe"
        static let dontRepeatSongs = "rechord.misc.dontRepeatSongs"
        static let showQueueHistory = "rechord.misc.showQueueHistory"
        static let hideSongStatus = "rechord.misc.hideSongStatus"
        static let smartVersionAlignment = "rechord.misc.smartVersionAlignment"
        static let showBestPart = "rechord.misc.showBestPart"
        static let showNerdStats = "rechord.misc.showNerdStats"
        static let hapticFeedback = "rechord.misc.hapticFeedback"
        static let secureDnsMode = "rechord.misc.secureDnsMode"
        static let secureDnsCustomUrl = "rechord.misc.secureDnsCustomUrl"
        static let appLanguageCode = "rechord.lang.code"

        static let appleWatchSyncEnabled = "rechord.watch.syncEnabled"
        static let appleWatchShowLyrics = "rechord.watch.showLyrics"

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
        static let hasCompletedOnboarding = "rechord.onboarding.completed"
        static let userDisplayName = "rechord.onboarding.displayName"
    }
}
