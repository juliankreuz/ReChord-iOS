import Foundation
import Observation

// MARK: - Cross-Platform ReChord BackupFile v1

public struct BackupPrefValue: Codable, Sendable, Equatable {
    public let type: String
    public let value: String?
    public let values: [String]?

    public init(type: String, value: String? = nil, values: [String]? = nil) {
        self.type = type
        self.value = value
        self.values = values
    }

    public static func bool(_ v: Bool) -> BackupPrefValue { BackupPrefValue(type: "bool", value: v ? "true" : "false") }
    public static func int(_ v: Int) -> BackupPrefValue { BackupPrefValue(type: "int", value: String(v)) }
    public static func float(_ v: Float) -> BackupPrefValue { BackupPrefValue(type: "float", value: String(v)) }
    public static func string(_ v: String) -> BackupPrefValue { BackupPrefValue(type: "string", value: v) }
    public static func stringSet(_ v: [String]) -> BackupPrefValue { BackupPrefValue(type: "stringSet", values: v) }

    public var boolValue: Bool? {
        guard type == "bool", let v = value?.lowercased() else { return nil }
        if v == "true" { return true }
        if v == "false" { return false }
        return nil
    }
    public var intValue: Int? { type == "int" ? value.flatMap(Int.init) : nil }
    public var floatValue: Float? { type == "float" ? value.flatMap(Float.init) : nil }
    public var stringValue: String? { type == "string" ? value : nil }
}

public struct ReChordBackupFile: Codable, Sendable, Equatable {
    public static let schemaVersion = 1
    public static let appTag = "rechord"

    public let app: String
    public let version: Int
    public let versionName: String
    public let exportedAt: String
    public let settings: [String: BackupPrefValue]
    public let listening: [ListeningMonthBucket]

    public init(
        app: String = ReChordBackupFile.appTag,
        version: Int = ReChordBackupFile.schemaVersion,
        versionName: String = ReChordVersion.backupVersionName,
        exportedAt: String = ISO8601DateFormatter().string(from: Date()),
        settings: [String: BackupPrefValue] = [:],
        listening: [ListeningMonthBucket] = []
    ) {
        self.app = app
        self.version = version
        self.versionName = versionName
        self.exportedAt = exportedAt
        self.settings = settings
        self.listening = listening
    }
}

public enum BackupError: Error, Sendable, Equatable {
    case invalidFormat
    case unsupportedSchemaVersion(Int)
    case foreignBackup
}

public enum BackupListeningRestoreMode: String, Sendable, Equatable {
    case merge
    case replace
}

public struct BackupImportSummary: Sendable, Equatable {
    public let months: Int
    public let settingsCount: Int
    public let versionName: String
    public let exportedAt: String
}

public enum ReChordBackupCodec {
    public static func suggestedFilename(date: Date = Date()) -> String {
        let fmt = DateFormatter()
        fmt.calendar = Calendar(identifier: .gregorian)
        fmt.dateFormat = "yyyy-MM-dd"
        return "rechord-backup-\(fmt.string(from: date)).json"
    }

    public static func encode(_ file: ReChordBackupFile) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(file)
    }

    public static func decode(_ data: Data) throws -> ReChordBackupFile {
        guard let file = try? JSONDecoder().decode(ReChordBackupFile.self, from: data) else {
            throw BackupError.invalidFormat
        }
        let lowerApp = file.app.lowercased()
        let recognized = lowerApp == "rechord" || lowerApp == "bitchord"
        let hasPayload = !file.settings.isEmpty || !file.listening.isEmpty
        guard recognized || hasPayload else {
            throw BackupError.foreignBackup
        }
        guard (1...ReChordBackupFile.schemaVersion).contains(file.version) else {
            throw BackupError.unsupportedSchemaVersion(file.version)
        }
        return file
    }

    @MainActor
    public static func exportSnapshot(settings: AppSettings, stats: ListeningStatsStore) -> ReChordBackupFile {
        var map: [String: BackupPrefValue] = [:]
        map["appMode"] = .string(settings.appMode.rawValue)
        map["hasCompletedOnboarding"] = .bool(settings.hasCompletedOnboarding)
        if !settings.userDisplayName.isEmpty {
            map["userDisplayName"] = .string(settings.userDisplayName)
        }
        map["directSourceStream"] = .bool(settings.directSourceStream)
        map["seamlessQualityUpgrade"] = .bool(settings.seamlessQualityUpgrade)
        map["wifiAudioQuality"] = .string(settings.wifiAudioQuality.rawValue)
        map["mobileAudioQuality"] = .string(settings.mobileAudioQuality.rawValue)
        map["dolbyAtmosSpatial"] = .bool(settings.dolbyAtmosSpatial)
        map["downloadQuality"] = .string(settings.downloadQuality.rawValue)
        map["downloadWifiOnly"] = .bool(settings.downloadWifiOnly)
        map["downloadSaveMode"] = .string(settings.downloadSaveMode.rawValue)
        map["downloadTemplate"] = .string(settings.downloadTemplate)
        map["downloadPlaylistTemplate"] = .string(settings.downloadPlaylistTemplate)
        map["syncDownloadedPlaylists"] = .bool(settings.syncDownloadedPlaylists)
        map["autoDownloadLiked"] = .bool(settings.autoDownloadLiked)
        map["purePathBitPerfect"] = .bool(settings.purePathBitPerfect)
        map["usbDacAutoPurePath"] = .bool(settings.usbDacAutoPurePath)
        map["nativeSampleRateMatching"] = .bool(settings.nativeSampleRateMatching)
        map["enableDoP"] = .bool(settings.enableDoP)
        map["replayGainEnabled"] = .bool(settings.replayGainEnabled)
        map["replayGainMode"] = .string(settings.replayGainMode.rawValue)
        map["replayGainPreampDb"] = .float(settings.replayGainPreampDb)
        map["replayGainPreventClipping"] = .bool(settings.replayGainPreventClipping)
        map["crossfadeSeconds"] = .float(Float(settings.crossfadeSeconds))
        map["automixEnabled"] = .bool(settings.automixEnabled)
        map["automixStylePreset"] = .string(settings.automixStylePreset.rawValue)
        map["automixPerformanceMode"] = .string(settings.automixPerformanceMode.rawValue)
        map["automixLoudnessMatch"] = .bool(settings.automixLoudnessMatch)
        map["automixHarmonicAware"] = .bool(settings.automixHarmonicAware)
        map["automixLiveBadge"] = .bool(settings.automixLiveBadge)
        map["automixSmartQueueOrder"] = .bool(settings.automixSmartQueueOrder)
        map["automixArtTransition"] = .bool(settings.automixArtTransition)
        map["automixMiniArtTransition"] = .bool(settings.automixMiniArtTransition)
        map["gaplessPlayback"] = .bool(settings.gaplessPlayback)
        map["skipSilence"] = .bool(settings.skipSilence)
        map["audioNormalization"] = .bool(settings.audioNormalization)
        map["loudnessOffOnSpeaker"] = .bool(settings.loudnessOffOnSpeaker)
        map["playResetsShuffle"] = .bool(settings.playResetsShuffle)
        map["continueNextAlbum"] = .bool(settings.continueNextAlbum)
        map["playbackFadeMs"] = .int(settings.playbackFadeMs)
        map["sleepTimerFadeOut"] = .bool(settings.sleepTimerFadeOut)
        map["eqEnabled"] = .bool(settings.eqEnabled)
        map["eqMode"] = .string(settings.eqMode.androidRawValue)
        map["eqUseTonePad"] = .bool(settings.eqUseTonePad)
        map["eqBandsDb"] = .string(settings.eqBandsDb.map { String(format: "%.2f", $0.isFinite ? $0 : 0) }.joined(separator: ","))
        map["eqPreampDb"] = .float(settings.eqPreampDb)
        map["eqAutoPreamp"] = .bool(settings.eqAutoPreamp)
        map["eqToneX"] = .int(settings.eqToneX)
        map["eqToneY"] = .int(settings.eqToneY)
        map["eqToneFocused"] = .bool(settings.eqToneFocused)
        map["eqLimiterEnabled"] = .bool(settings.eqLimiterEnabled)
        map["eqBalance"] = .float(settings.eqBalance)
        if !settings.peqProfiles.isEmpty {
            map["equalizer_peq_profiles"] = .string(PeqProfile.encodeAndroidJSONString(settings.peqProfiles))
        }
        if let activePeqId = settings.activePeqProfileId, !activePeqId.isEmpty {
            map["equalizer_active_peq_id"] = .string(activePeqId)
        }
        map["playbackSpeed"] = .float(settings.playbackSpeed)
        map["playbackPitchSemitones"] = .float(settings.playbackPitchSemitones)
        map["concertTuning"] = .string(settings.concertTuning.androidRawValue)
        map["contentLanguage"] = .string(settings.contentLanguage)
        map["contentRegion"] = .string(settings.contentRegion)
        map["hideExplicitContent"] = .bool(settings.hideExplicitContent)
        map["preferAudioOnly"] = .bool(settings.preferAudioOnly)
        map["nowPlayingSkin"] = .string(settings.nowPlayingSkin.rawValue)
        map["vinylFinish"] = .string(settings.vinylFinish.rawValue)
        map["vinylColorMode"] = .string(settings.vinylColorMode.rawValue)
        map["vinylFullDisc"] = .bool(settings.vinylFullDisc)
        if let hex = settings.vinylCustomColorHex, !hex.isEmpty {
            map["vinylCustomColorHex"] = .string(hex)
        }
        if let hex = settings.vinylSecondaryColorHex, !hex.isEmpty {
            map["vinylSecondaryColorHex"] = .string(hex)
        }
        map["tapeDeckFinish"] = .string(settings.tapeDeckFinish.rawValue)
        map["tapeDeckCover"] = .string(settings.tapeDeckCover.rawValue)
        map["tapeDeckColorMode"] = .string(settings.tapeDeckColorMode.rawValue)
        map["tapeColor"] = .string(settings.tapeColor.rawValue)
        if let hex = settings.tapeDeckCustomColorHex, !hex.isEmpty {
            map["tapeDeckCustomColorHex"] = .string(hex)
        }
        map["speakerConeFinish"] = .string(settings.speakerConeFinish.rawValue)
        map["speakerColorMode"] = .string(settings.speakerColorMode.rawValue)
        if let hex = settings.speakerCustomColorHex, !hex.isEmpty {
            map["speakerCustomColorHex"] = .string(hex)
        }
        map["speakerFullView"] = .bool(settings.speakerFullView)
        map["speakerMoveWithMusic"] = .bool(settings.speakerMoveWithMusic)
        map["playerTheme"] = .string(settings.playerTheme.rawValue)
        map["spotifyCanvasAutoHide"] = .bool(settings.spotifyCanvasAutoHide)
        map["videoAspectSquare"] = .bool(settings.videoAspectSquare)
        map["secureDnsMode"] = .string(settings.secureDnsMode.rawValue)
        if !settings.secureDnsCustomUrl.isEmpty {
            map["secureDnsCustomUrl"] = .string(settings.secureDnsCustomUrl)
        }
        map["listenBrainzEnabled"] = .bool(settings.listenBrainzEnabled)
        map["scrobblePrimaryArtistOnly"] = .bool(settings.scrobblePrimaryArtistOnly)
        map["discordRpcEnabled"] = .bool(settings.discordRpcEnabled)
        map["discordStatus"] = .string(settings.discordStatus)
        map["discordActivityKind"] = .string(settings.discordActivityKind)
        if !settings.discordActivityName.isEmpty {
            map["discordActivityName"] = .string(settings.discordActivityName)
        }
        map["discordArtworkSource"] = .string(settings.discordArtworkSource)
        map["discordUseDetails"] = .bool(settings.discordUseDetails)
        map["discordShowAudioQuality"] = .bool(settings.discordShowAudioQuality)
        map["discordShowOutputDevice"] = .bool(settings.discordShowOutputDevice)
        map["discordAdvancedMode"] = .bool(settings.discordAdvancedMode)
        if !settings.discordButton1Text.isEmpty {
            map["discordButton1Text"] = .string(settings.discordButton1Text)
        }
        map["discordButton1Visible"] = .bool(settings.discordButton1Visible)
        if !settings.discordButton2Text.isEmpty {
            map["discordButton2Text"] = .string(settings.discordButton2Text)
        }
        map["discordButton2Visible"] = .bool(settings.discordButton2Visible)
        map["lyricsStyle"] = .string(settings.lyricsStyle.rawValue)
        map["preferredTheme"] = .string(settings.preferredTheme.rawValue)
        map["hideVolumeBar"] = .bool(settings.hideVolumeBar)
        map["hideVolumeBarVinyl"] = .bool(settings.hideVolumeBarVinyl)
        map["hideVolumeBarPoster"] = .bool(settings.hideVolumeBarPoster)
        map["hideVolumeBarTapeDeck"] = .bool(settings.hideVolumeBarTapeDeck)
        map["hideVolumeBarSpeaker"] = .bool(settings.hideVolumeBarSpeaker)
        map["showTotalDuration"] = .bool(settings.showTotalDuration)
        map["hideStatusBarInPlayer"] = .bool(settings.hideStatusBarInPlayer)
        map["posterVisualizer"] = .bool(settings.posterVisualizer)
        map["posterInteractiveLyrics"] = .bool(settings.posterInteractiveLyrics)
        map["autoRomanizeLyrics"] = .bool(settings.autoRomanizeLyrics)
        map["swapTranslatedLyrics"] = .bool(settings.swapTranslatedLyrics)
        map["globalLyricsOffsetMs"] = .int(settings.globalLyricsOffsetMs)
        map["tapeDeckWholeReels"] = .bool(settings.tapeDeckWholeReels)
        map["tapeDeckReelsLevel"] = .bool(settings.tapeDeckReelsLevel)
        map["dynamicArtworkTint"] = .bool(settings.dynamicArtworkTint)
        map["fullBleedArtwork"] = .bool(settings.fullBleedArtwork)
        map["nativeAspectArtwork"] = .bool(settings.nativeAspectArtwork)
        map["fullBleedDetailArtwork"] = .bool(settings.fullBleedDetailArtwork)
        map["detailMeshBackground"] = .bool(settings.detailMeshBackground)
        map["qobuzEnabled"] = .bool(settings.qobuzEnabled)
        map["jioSaavnEnabled"] = .bool(settings.jioSaavnEnabled)
        map["spatialAudio"] = .bool(settings.spatialAudio)
        map["appIconOption"] = .string(settings.appIconOption.rawValue)
        map["animatedCoverArt"] = .bool(settings.animatedCoverArt)
        map["posterAnimatedArtwork"] = .bool(settings.posterAnimatedArtwork)
        map["canvasOverCellular"] = .bool(settings.canvasOverCellular)
        map["highPerformanceMode"] = .bool(settings.highPerformanceMode)
        map["reduceDynamicBlur"] = .bool(settings.reduceDynamicBlur)
        map["reduceAnimation"] = .bool(settings.reduceAnimation)
        map["preloadNextTrack"] = .bool(settings.preloadNextTrack)
        map["localMusicLayout"] = .string(settings.localMusicLayout.rawValue)
        map["localIgnoreArticles"] = .string(settings.localIgnoreArticles.rawValue)
        map["libraryScrollStyle"] = .string(settings.libraryScrollStyle.rawValue)
        map["filterNonMusicAudio"] = .bool(settings.filterNonMusicAudio)
        map["localMinDurationSeconds"] = .int(settings.localMinDurationSeconds)
        map["autoScanLocalOnLaunch"] = .bool(settings.autoScanLocalOnLaunch)
        map["maxArtworkCacheMb"] = .int(settings.maxArtworkCacheMb)
        map["cacheStreamedAudio"] = .bool(settings.cacheStreamedAudio)
        map["maxStreamAudioCacheMb"] = .int(settings.maxStreamAudioCacheMb)
        map["streamAudioCacheUnlimited"] = .bool(settings.streamAudioCacheUnlimited)
        map["showCacheFolder"] = .bool(settings.showCacheFolder)
        map["sourceUpgradeSlackSeconds"] = .int(settings.sourceUpgradeSlackSeconds)
        map["appFontStyle"] = .string(settings.appFontStyle.rawValue)
        map["disableBlendEffects"] = .bool(settings.disableBlendEffects)
        map["liquidGlassEnabled"] = .bool(settings.liquidGlassEnabled)
        map["artistSignaturesEnabled"] = .bool(settings.artistSignaturesEnabled)
        map["replayGenresEnabled"] = .bool(settings.replayGenresEnabled)
        map["keepScreenOnMode"] = .string(settings.keepScreenOnMode.rawValue)
        map["smartVersionAlignment"] = .bool(settings.smartVersionAlignment)
        map["showBestPart"] = .bool(settings.showBestPart)
        map["showNerdStats"] = .bool(settings.showNerdStats)
        map["hapticFeedback"] = .bool(settings.hapticFeedback)
        map["appLanguageCode"] = .string(settings.appLanguageCode)
        map["appleWatchSyncEnabled"] = .bool(settings.appleWatchSyncEnabled)
        map["appleWatchShowLyrics"] = .bool(settings.appleWatchShowLyrics)
        if !settings.favoriteLocalArtists.isEmpty {
            map["favorite_local_artists_json"] = .string(FavoriteLocalArtist.encodeJSONString(settings.favoriteLocalArtists))
        }
        return ReChordBackupFile(settings: map, listening: stats.buckets)
    }

    @MainActor
    public static func apply(
        _ file: ReChordBackupFile,
        to settings: AppSettings,
        stats: ListeningStatsStore,
        listeningMode: BackupListeningRestoreMode = .merge
    ) -> BackupImportSummary {
        let s = file.settings
        if let v = s["appMode"]?.stringValue.flatMap(AppMode.init) { settings.appMode = v }
        if let v = s["hasCompletedOnboarding"]?.boolValue { settings.hasCompletedOnboarding = v }
        if let v = s["userDisplayName"]?.stringValue { settings.userDisplayName = v }
        if let v = s["directSourceStream"]?.boolValue { settings.directSourceStream = v }
        if let v = s["seamlessQualityUpgrade"]?.boolValue { settings.seamlessQualityUpgrade = v }
        if let v = StreamingAudioQuality.fromStored(s["wifiAudioQuality"]?.stringValue) { settings.wifiAudioQuality = v }
        if let v = StreamingAudioQuality.fromStored(s["mobileAudioQuality"]?.stringValue) { settings.mobileAudioQuality = v }
        if let v = s["dolbyAtmosSpatial"]?.boolValue { settings.dolbyAtmosSpatial = v }
        if let v = s["downloadQuality"]?.stringValue.flatMap(DownloadQuality.init) { settings.downloadQuality = v }
        if let v = s["downloadWifiOnly"]?.boolValue { settings.downloadWifiOnly = v }
        if let v = s["downloadSaveMode"]?.stringValue.flatMap(DownloadSaveMode.init) {
            if v == .customFolder && settings.downloadFolderBookmarkData == nil {
                settings.downloadSaveMode = .documentsFiles
            } else {
                settings.downloadSaveMode = v
            }
        }
        if let v = s["downloadTemplate"]?.stringValue,
           DownloadPathTemplate.validate(v, isPlaylist: false).isValid {
            settings.downloadTemplate = v
        }
        if let v = s["downloadPlaylistTemplate"]?.stringValue,
           DownloadPathTemplate.validate(v, isPlaylist: true).isValid {
            settings.downloadPlaylistTemplate = v
        }
        if let v = s["syncDownloadedPlaylists"]?.boolValue { settings.syncDownloadedPlaylists = v }
        if let v = s["autoDownloadLiked"]?.boolValue { settings.autoDownloadLiked = v }
        if let v = s["purePathBitPerfect"]?.boolValue { settings.purePathBitPerfect = v }
        if let v = s["usbDacAutoPurePath"]?.boolValue { settings.usbDacAutoPurePath = v }
        if let v = s["nativeSampleRateMatching"]?.boolValue { settings.nativeSampleRateMatching = v }
        if let v = s["enableDoP"]?.boolValue { settings.enableDoP = v }
        if let v = s["replayGainEnabled"]?.boolValue { settings.replayGainEnabled = v }
        if let v = ReplayGainMode.fromStored((s["replayGainMode"] ?? s["replaygain_mode"])?.stringValue) {
            settings.replayGainMode = v
        }
        if let v = (s["replayGainPreampDb"] ?? s["replaygain_preamp_db"])?.floatValue, v.isFinite {
            settings.replayGainPreampDb = max(-6.0, min(6.0, v))
        }
        if let v = (s["replayGainPreventClipping"] ?? s["replaygain_prevent_clipping"])?.boolValue {
            settings.replayGainPreventClipping = v
        }
        if let v = s["crossfadeSeconds"]?.floatValue, v.isFinite {
            settings.crossfadeSeconds = max(0.0, min(12.0, Double(v)))
        }
        if let v = (s["automixEnabled"] ?? s["automix_enabled"])?.boolValue { settings.automixEnabled = v }
        if let v = (s["automixStylePreset"] ?? s["automix_style_preset"])?.stringValue.flatMap(AutomixStylePreset.init) {
            settings.automixStylePreset = v
        }
        if let v = AutomixPerformanceMode.fromStored((s["automixPerformanceMode"] ?? s["automix_performance_mode"])?.stringValue) {
            settings.automixPerformanceMode = v
        }
        if let v = (s["automixLoudnessMatch"] ?? s["automix_loudness_match"])?.boolValue {
            settings.automixLoudnessMatch = v
        }
        if let v = (s["automixHarmonicAware"] ?? s["automix_harmonic_aware"])?.boolValue {
            settings.automixHarmonicAware = v
        }
        if let v = (s["automixLiveBadge"] ?? s["automix_live_badge"])?.boolValue {
            settings.automixLiveBadge = v
        }
        if let v = (s["automixSmartQueueOrder"] ?? s["automix_smart_queue_order"])?.boolValue {
            settings.automixSmartQueueOrder = v
        }
        if let v = (s["automixArtTransition"] ?? s["automix_art_transition"])?.boolValue {
            settings.automixArtTransition = v
        }
        if let v = (s["automixMiniArtTransition"] ?? s["automix_mini_art_transition"])?.boolValue {
            settings.automixMiniArtTransition = v
        }
        if let v = s["gaplessPlayback"]?.boolValue { settings.gaplessPlayback = v }
        if let v = s["skipSilence"]?.boolValue { settings.skipSilence = v }
        if let v = s["audioNormalization"]?.boolValue { settings.audioNormalization = v }
        if let v = (s["loudnessOffOnSpeaker"] ?? s["loudness_off_on_speaker"])?.boolValue {
            settings.loudnessOffOnSpeaker = v
        }
        if let v = (s["playResetsShuffle"] ?? s["play_resets_shuffle"])?.boolValue {
            settings.playResetsShuffle = v
        }
        if let v = (s["continueNextAlbum"] ?? s["continue_next_album"])?.boolValue {
            settings.continueNextAlbum = v
        }
        if let v = (s["playbackFadeMs"] ?? s["playback_fade_ms"])?.intValue {
            settings.playbackFadeMs = AppSettings.sanitizePlaybackFadeMs(v)
        } else if let legacyFade = s["playbackFade"]?.boolValue {
            settings.playbackFadeMs = legacyFade ? 200 : 0
        }
        if let v = (s["sleepTimerFadeOut"] ?? s["sleep_timer_fade_out"])?.boolValue {
            settings.sleepTimerFadeOut = v
        }
        if let v = (s["eqEnabled"] ?? s["equalizer_enabled"])?.boolValue { settings.eqEnabled = v }
        if let v = (s["eqMode"] ?? s["equalizer_mode"])?.stringValue.flatMap(EqualizerMode.fromStored) {
            settings.eqMode = v
        } else if let useTonePad = s["eqUseTonePad"]?.boolValue {
            settings.eqMode = useTonePad ? .dynamic : .manual
        }
        if let rawBands = s["eqBandsDb"]?.stringValue, !rawBands.isEmpty {
            let parsed = rawBands.split(separator: ",").compactMap { token -> Float? in
                guard let f = Float(token.trimmingCharacters(in: .whitespaces)), f.isFinite else { return nil }
                return max(-EqLayout.manualRangeDb, min(EqLayout.manualRangeDb, f))
            }
            if !parsed.isEmpty {
                settings.eqBandsDb = EqCurve.migrateBands(parsed)
            }
        }
        if let v = s["eqPreampDb"]?.floatValue, v.isFinite {
            settings.eqPreampDb = max(-EqLayout.preampRangeDb, min(EqLayout.preampRangeDb, v))
        }
        if let v = s["eqAutoPreamp"]?.boolValue { settings.eqAutoPreamp = v }
        if let v = s["eqToneX"]?.intValue {
            settings.eqToneX = max(-EqLayout.toneSteps, min(EqLayout.toneSteps, v))
        }
        if let v = s["eqToneY"]?.intValue {
            settings.eqToneY = max(-EqLayout.toneSteps, min(EqLayout.toneSteps, v))
        }
        if let v = s["eqToneFocused"]?.boolValue { settings.eqToneFocused = v }
        if let v = s["eqLimiterEnabled"]?.boolValue { settings.eqLimiterEnabled = v }
        if let v = s["eqBalance"]?.floatValue, v.isFinite {
            settings.eqBalance = max(-1.0, min(1.0, v))
        }
        var peqProfilesFailedDecode = false
        var peqProfilesUpdated = false
        if let rawPeq = (s["equalizer_peq_profiles"] ?? s["peqProfiles"])?.stringValue {
            if let decodedPeq = PeqProfile.decodeAndroidJSONStringStrict(rawPeq) {
                settings.peqProfiles = decodedPeq
                peqProfilesUpdated = true
            } else {
                peqProfilesFailedDecode = true
            }
        }
        var activePeqUpdated = false
        if !peqProfilesFailedDecode,
           let activePeqId = (s["equalizer_active_peq_id"] ?? s["activePeqProfileId"])?.stringValue {
            let trimmed = activePeqId.trimmingCharacters(in: .whitespacesAndNewlines)
            settings.activePeqProfileId = trimmed.isEmpty ? nil : trimmed
            activePeqUpdated = true
        }
        if peqProfilesUpdated || activePeqUpdated {
            if let currentActive = settings.activePeqProfileId {
                if !settings.peqProfiles.contains(where: { $0.id == currentActive }) {
                    settings.activePeqProfileId = settings.peqProfiles.first?.id
                }
            } else if peqProfilesUpdated {
                settings.activePeqProfileId = settings.peqProfiles.first?.id
            }
        }
        if let v = (s["playbackSpeed"] ?? s["playback_speed"])?.floatValue, v.isFinite {
            settings.playbackSpeed = PlaybackTuning.clampSpeed(v)
        }
        if let v = (s["playbackPitchSemitones"] ?? s["playback_pitch_semitones"])?.floatValue, v.isFinite {
            settings.playbackPitchSemitones = PlaybackTuning.clampSemitones(v)
        }
        if let rawTuning = (s["concertTuning"] ?? s["playback_concert_tuning"])?.stringValue,
           let parsedTuning = ConcertTuning.fromStored(rawTuning) {
            settings.concertTuning = parsedTuning
        } else if let legacy432 = s["playback_tuning_432hz"]?.boolValue {
            settings.concertTuning = legacy432 ? .a4_432 : .standard440
        }
        if let v = s["contentLanguage"]?.stringValue { settings.contentLanguage = v }
        if let v = s["contentRegion"]?.stringValue { settings.contentRegion = v }
        if let v = s["hideExplicitContent"]?.boolValue { settings.hideExplicitContent = v }
        if let v = s["preferAudioOnly"]?.boolValue { settings.preferAudioOnly = v }
        if let v = s["nowPlayingSkin"]?.stringValue.flatMap(NowPlayingSkin.init) { settings.nowPlayingSkin = v }
        let rawVinylFinish = (s["vinylFinish"] ?? s["vinyl_finish"])?.stringValue
        let rawVinylMode = (s["vinylColorMode"] ?? s["vinyl_color_mode"])?.stringValue
        if rawVinylMode == nil, let legacy = VinylFinish.migrateLegacyPreset(rawVinylFinish) {
            settings.vinylFinish = legacy.finish
            if let mode = legacy.colorMode { settings.vinylColorMode = mode }
            if let hex = legacy.customHex { settings.vinylCustomColorHex = hex }
        } else {
            if let v = VinylFinish.fromStored(rawVinylFinish) { settings.vinylFinish = v }
            if let v = VinylColorMode.fromStored(rawVinylMode) { settings.vinylColorMode = v }
        }
        if let v = (s["vinylFullDisc"] ?? s["vinyl_landscape_full_disc"])?.boolValue { settings.vinylFullDisc = v }
        if let v = (s["vinylCustomColorHex"] ?? s["vinyl_custom_color_hex"])?.stringValue { settings.vinylCustomColorHex = v }
        if let v = (s["vinylSecondaryColorHex"] ?? s["vinyl_secondary_color_hex"])?.stringValue { settings.vinylSecondaryColorHex = v }
        if let v = TapeDeckFinish.fromStored((s["tapeDeckFinish"] ?? s["tape_deck_finish"])?.stringValue) { settings.tapeDeckFinish = v }
        if let v = TapeReelCover.fromStored((s["tapeDeckCover"] ?? s["tape_deck_reel_cover"])?.stringValue) { settings.tapeDeckCover = v }
        if let v = TapeReelColorMode.fromStored((s["tapeDeckColorMode"] ?? s["tape_deck_color_mode"])?.stringValue) { settings.tapeDeckColorMode = v }
        if let v = TapeColor.fromStored((s["tapeColor"] ?? s["tape_deck_tape_color"])?.stringValue) { settings.tapeColor = v }
        if let v = (s["tapeDeckCustomColorHex"] ?? s["tape_deck_custom_color_hex"])?.stringValue { settings.tapeDeckCustomColorHex = v }
        if let v = SpeakerConeFinish.fromStored((s["speakerConeFinish"] ?? s["speaker_cone_finish"])?.stringValue) { settings.speakerConeFinish = v }
        if let v = SpeakerColorMode.fromStored((s["speakerColorMode"] ?? s["speaker_color_mode"])?.stringValue) { settings.speakerColorMode = v }
        if let v = (s["speakerCustomColorHex"] ?? s["speaker_custom_color_hex"])?.stringValue { settings.speakerCustomColorHex = v }
        if let v = (s["speakerFullView"] ?? s["speaker_full_view"])?.boolValue { settings.speakerFullView = v }
        if let v = (s["speakerMoveWithMusic"] ?? s["speaker_move_with_music"])?.boolValue { settings.speakerMoveWithMusic = v }
        if let v = PlayerTheme.fromStored((s["playerTheme"] ?? s["player_theme"])?.stringValue) { settings.playerTheme = v }
        if let v = (s["spotifyCanvasAutoHide"] ?? s["spotify_canvas_auto_hide"])?.boolValue { settings.spotifyCanvasAutoHide = v }
        if let v = s["videoAspectSquare"]?.boolValue { settings.videoAspectSquare = v }
        if let v = s["secureDnsCustomUrl"]?.stringValue {
            let trimmed = v.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                settings.secureDnsCustomUrl = ""
            } else if let valid = SecureDnsConfig.normalizeCustomURL(trimmed) {
                settings.secureDnsCustomUrl = valid.absoluteString
            }
        }
        if let v = s["secureDnsMode"]?.stringValue {
            let parsedMode = SecureDnsMode.fromStored(v)
            if parsedMode == .custom && SecureDnsConfig.normalizeCustomURL(settings.secureDnsCustomUrl) == nil {
                settings.secureDnsMode = .off
            } else {
                settings.secureDnsMode = parsedMode
            }
        }
        if let v = (s["listenBrainzEnabled"] ?? s["listenbrainz_enabled"])?.boolValue {
            settings.listenBrainzEnabled = v
        }
        if let v = (s["scrobblePrimaryArtistOnly"] ?? s["scrobble_primary_artist_only"])?.boolValue {
            settings.scrobblePrimaryArtistOnly = v
        }
        if let v = (s["discordRpcEnabled"] ?? s["discord_rpc_enabled"])?.boolValue {
            settings.discordRpcEnabled = v
        }
        if let v = (s["discordStatus"] ?? s["discord_status"])?.stringValue, !v.isEmpty {
            settings.discordStatus = v
        }
        if let v = (s["discordActivityKind"] ?? s["discord_activity_type"])?.stringValue, !v.isEmpty {
            settings.discordActivityKind = v
        }
        if let v = (s["discordActivityName"] ?? s["discord_activity_name"])?.stringValue {
            settings.discordActivityName = v
        }
        if let v = (s["discordArtworkSource"] ?? s["discord_artwork_source"])?.stringValue, !v.isEmpty {
            settings.discordArtworkSource = v
        }
        if let v = (s["discordUseDetails"] ?? s["discord_use_details"])?.boolValue {
            settings.discordUseDetails = v
        }
        if let v = (s["discordShowAudioQuality"] ?? s["discord_show_audio_quality"])?.boolValue {
            settings.discordShowAudioQuality = v
        }
        if let v = (s["discordShowOutputDevice"] ?? s["discord_show_output_device"])?.boolValue {
            settings.discordShowOutputDevice = v
        }
        if let v = (s["discordAdvancedMode"] ?? s["discord_advanced_mode"])?.boolValue {
            settings.discordAdvancedMode = v
        }
        if let v = (s["discordButton1Text"] ?? s["discord_button1_text"])?.stringValue {
            settings.discordButton1Text = v
        }
        if let v = (s["discordButton1Visible"] ?? s["discord_button1_visible"])?.boolValue {
            settings.discordButton1Visible = v
        }
        if let v = (s["discordButton2Text"] ?? s["discord_button2_text"])?.stringValue {
            settings.discordButton2Text = v
        }
        if let v = (s["discordButton2Visible"] ?? s["discord_button2_visible"])?.boolValue {
            settings.discordButton2Visible = v
        }
        if let v = s["lyricsStyle"]?.stringValue.flatMap(LyricsStyle.init) { settings.lyricsStyle = v }
        if let v = s["preferredTheme"]?.stringValue.flatMap(AppThemePreference.init) { settings.preferredTheme = v }
        if let v = s["hideVolumeBar"]?.boolValue {
            settings.hideVolumeBar = v
            if s["hideVolumeBarVinyl"] == nil { settings.hideVolumeBarVinyl = v }
            if s["hideVolumeBarPoster"] == nil { settings.hideVolumeBarPoster = v }
            if s["hideVolumeBarTapeDeck"] == nil { settings.hideVolumeBarTapeDeck = v }
            if s["hideVolumeBarSpeaker"] == nil { settings.hideVolumeBarSpeaker = v }
        }
        if let v = (s["hideVolumeBarVinyl"] ?? s["hide_volume_bar_vinyl"])?.boolValue { settings.hideVolumeBarVinyl = v }
        if let v = (s["hideVolumeBarPoster"] ?? s["hide_volume_bar_poster"])?.boolValue { settings.hideVolumeBarPoster = v }
        if let v = (s["hideVolumeBarTapeDeck"] ?? s["hide_volume_bar_tape_deck"])?.boolValue { settings.hideVolumeBarTapeDeck = v }
        if let v = (s["hideVolumeBarSpeaker"] ?? s["hide_volume_bar_speaker"])?.boolValue { settings.hideVolumeBarSpeaker = v }
        if let v = s["showTotalDuration"]?.boolValue { settings.showTotalDuration = v }
        if let v = s["hideStatusBarInPlayer"]?.boolValue { settings.hideStatusBarInPlayer = v }
        if let v = s["posterVisualizer"]?.boolValue { settings.posterVisualizer = v }
        if let v = s["posterInteractiveLyrics"]?.boolValue { settings.posterInteractiveLyrics = v }
        if let v = s["autoRomanizeLyrics"]?.boolValue { settings.autoRomanizeLyrics = v }
        if let v = s["swapTranslatedLyrics"]?.boolValue { settings.swapTranslatedLyrics = v }
        if let v = (s["globalLyricsOffsetMs"] ?? s["lyrics_offset_ms"])?.intValue {
            settings.globalLyricsOffsetMs = AppSettings.clampLyricsOffsetMs(v)
        }
        if let v = s["tapeDeckWholeReels"]?.boolValue { settings.tapeDeckWholeReels = v }
        if let v = s["tapeDeckReelsLevel"]?.boolValue { settings.tapeDeckReelsLevel = v }
        if let v = s["dynamicArtworkTint"]?.boolValue { settings.dynamicArtworkTint = v }
        if let v = s["fullBleedArtwork"]?.boolValue { settings.fullBleedArtwork = v }
        if let v = (s["nativeAspectArtwork"] ?? s["native_aspect_artwork"])?.boolValue { settings.nativeAspectArtwork = v }
        if let v = (s["fullBleedDetailArtwork"] ?? s["full_bleed_detail_artwork"])?.boolValue { settings.fullBleedDetailArtwork = v }
        if let v = (s["detailMeshBackground"] ?? s["detail_mesh_background"])?.boolValue { settings.detailMeshBackground = v }
        if let v = (s["qobuzEnabled"] ?? s["qobuz_enabled"])?.boolValue { settings.qobuzEnabled = v }
        if let v = (s["jioSaavnEnabled"] ?? s["jiosaavn_enabled"])?.boolValue { settings.jioSaavnEnabled = v }
        if let v = (s["spatialAudio"] ?? s["spatial_audio"])?.boolValue { settings.spatialAudio = v }
        if let v = s["appIconOption"]?.stringValue.flatMap(AppIconOption.init) { settings.appIconOption = v }
        if let v = (s["animatedCoverArt"] ?? s["animated_canvas"])?.boolValue { settings.animatedCoverArt = v }
        if let v = (s["posterAnimatedArtwork"] ?? s["poster_animated_artwork"])?.boolValue { settings.posterAnimatedArtwork = v }
        if let v = (s["canvasOverCellular"] ?? s["canvas_over_cellular"])?.boolValue { settings.canvasOverCellular = v }
        if let v = s["highPerformanceMode"]?.boolValue { settings.highPerformanceMode = v }
        if let v = s["reduceDynamicBlur"]?.boolValue { settings.reduceDynamicBlur = v }
        if let v = s["reduceAnimation"]?.boolValue { settings.reduceAnimation = v }
        if let v = s["preloadNextTrack"]?.boolValue { settings.preloadNextTrack = v }
        if let v = s["localMusicLayout"]?.stringValue.flatMap(LocalMusicLayout.init) { settings.localMusicLayout = v }
        if let v = s["localIgnoreArticles"]?.stringValue.flatMap(LocalIgnoreArticlesMode.init) { settings.localIgnoreArticles = v }
        if let v = s["libraryScrollStyle"]?.stringValue.flatMap(LibraryScrollStyle.init) { settings.libraryScrollStyle = v }
        if let v = s["filterNonMusicAudio"]?.boolValue { settings.filterNonMusicAudio = v }
        if let v = s["localMinDurationSeconds"]?.intValue {
            settings.localMinDurationSeconds = max(0, min(600, v))
        }
        if let v = s["autoScanLocalOnLaunch"]?.boolValue { settings.autoScanLocalOnLaunch = v }
        if let v = s["maxArtworkCacheMb"]?.intValue {
            settings.maxArtworkCacheMb = max(32, min(2048, v))
        }
        if let v = s["cacheStreamedAudio"]?.boolValue { settings.cacheStreamedAudio = v }
        if let v = s["maxStreamAudioCacheMb"]?.intValue {
            settings.maxStreamAudioCacheMb = AppSettings.clampStreamAudioCacheMb(v)
        }
        if let v = s["streamAudioCacheUnlimited"]?.boolValue { settings.streamAudioCacheUnlimited = v }
        if let v = s["showCacheFolder"]?.boolValue { settings.showCacheFolder = v }
        if let v = s["sourceUpgradeSlackSeconds"]?.intValue { settings.sourceUpgradeSlackSeconds = max(0, min(30, v)) }
        if let v = s["appFontStyle"]?.stringValue.flatMap(AppFontStyle.init) { settings.appFontStyle = v }
        if let v = s["disableBlendEffects"]?.boolValue { settings.disableBlendEffects = v }
        if let v = s["liquidGlassEnabled"]?.boolValue { settings.liquidGlassEnabled = v }
        if let v = s["artistSignaturesEnabled"]?.boolValue { settings.artistSignaturesEnabled = v }
        if let v = s["replayGenresEnabled"]?.boolValue { settings.replayGenresEnabled = v }
        if let v = s["keepScreenOnMode"]?.stringValue.flatMap(KeepScreenOnMode.init) { settings.keepScreenOnMode = v }
        if let v = s["smartVersionAlignment"]?.boolValue { settings.smartVersionAlignment = v }
        if let v = s["showBestPart"]?.boolValue { settings.showBestPart = v }
        if let v = s["showNerdStats"]?.boolValue { settings.showNerdStats = v }
        if let v = s["hapticFeedback"]?.boolValue { settings.hapticFeedback = v }
        if let v = s["appLanguageCode"]?.stringValue { settings.appLanguageCode = v }
        if let v = s["appleWatchSyncEnabled"]?.boolValue { settings.appleWatchSyncEnabled = v }
        if let v = s["appleWatchShowLyrics"]?.boolValue { settings.appleWatchShowLyrics = v }
        if let rawFavs = (s["favorite_local_artists_json"] ?? s["favoriteLocalArtists"])?.stringValue,
           let decodedFavs = FavoriteLocalArtist.decodeJSONStringStrict(rawFavs) {
            settings.favoriteLocalArtists = decodedFavs
        }

        if !file.listening.isEmpty {
            switch listeningMode {
            case .merge:
                stats.mergeAll(with: file.listening)
            case .replace:
                stats.replaceAll(with: file.listening)
            }
        }
        return BackupImportSummary(
            months: file.listening.count,
            settingsCount: file.settings.count,
            versionName: file.versionName,
            exportedAt: file.exportedAt
        )
    }
}
