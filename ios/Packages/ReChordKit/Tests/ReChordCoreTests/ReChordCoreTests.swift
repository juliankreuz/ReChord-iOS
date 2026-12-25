import Foundation
import Testing
@testable import ReChordCore
import ReChordSkinMath

@Suite("ReChordCore Domain & Math")
struct ReChordCoreTests {

    private func sampleSong(_ id: String, title: String? = nil) -> Song {
        Song(
            videoId: id,
            title: title ?? "Track \(id)",
            artist: "Test Artist",
            durationSeconds: 180,
            codecName: "FLAC",
            sampleRateHz: 96_000,
            bitDepth: 24
        )
    }

    // MARK: - Audio Fidelity Tests

    @Test("USB DAC with native rate match, bypassed DSP, unity volume scores 100 Bit-Perfect")
    func usbDacNativeBitPerfect() {
        let assessment = AudioFidelity.assess(AudioFidelity.Inputs(
            routeKind: .usbDAC,
            outputPortName: "FiiO KA17",
            sourceSampleRateHz: 192_000,
            outputSampleRateHz: 192_000,
            sourceBitDepth: 24,
            outputBitDepth: 32,
            dspBypassed: true,
            equalizerActive: true,
            replayGainActive: true,
            systemOutputVolume: 1.0,
            purePathRequested: true
        ))

        #expect(assessment.score == 100)
        #expect(assessment.verification == .nativeRateMatch)
        #expect(assessment.isBitPerfectCandidate)
        #expect(assessment.deductions.isEmpty)
        #expect(assessment.activeEffects.isEmpty)
        #expect(assessment.outputLabel == "CoreAudio USB (Bit-Exact)")
    }

    @Test("USB DAC with DoP active reports DoP without DSD decimation penalty")
    func usbDacDoPActive() {
        let assessment = AudioFidelity.assess(AudioFidelity.Inputs(
            routeKind: .usbDAC,
            outputPortName: "Chord Mojo 2",
            sourceSampleRateHz: 176_400,
            outputSampleRateHz: 176_400,
            sourceBitDepth: 24,
            outputBitDepth: 32,
            dspBypassed: true,
            isDSD: true,
            isDoPActive: true,
            systemOutputVolume: 1.0,
            purePathRequested: true
        ))

        #expect(assessment.score == 100)
        #expect(assessment.verification == .nativeRateMatch)
        #expect(assessment.outputLabel == "CoreAudio USB (DoP)")
    }

    @Test("USB DAC standard PCM at comfortable UAC2 hardware volume stays Bit-Perfect, while DoP/MQA and in-app software gain deduct")
    func usbDacVolumeAttenuation() {
        // Standard PCM on iOS UAC2 USB DAC: system volume controls the DAC hardware Feature Unit (Apple TN3190).
        let pcmHardwareVol = AudioFidelity.assess(AudioFidelity.Inputs(
            routeKind: .usbDAC,
            outputPortName: "FiiO KA17",
            sourceSampleRateHz: 44_100,
            outputSampleRateHz: 44_100,
            sourceBitDepth: 16,
            outputBitDepth: 32,
            dspBypassed: true,
            systemOutputVolume: 0.20,
            inAppSoftwareVolume: 1.0,
            directOutputGraphActive: true,
            purePathRequested: true
        ))
        #expect(pcmHardwareVol.score == 100)
        #expect(pcmHardwareVol.verification == .nativeRateMatch)
        #expect(pcmHardwareVol.isBitPerfectCandidate)
        #expect(pcmHardwareVol.verificationDetail.contains("Direct output"))
        #expect(pcmHardwareVol.verificationDetail.contains("20%"))

        // DoP / MQA streams still require strict 100% unity volume to preserve DoP markers / MQA bits.
        let dopReducedVol = AudioFidelity.assess(AudioFidelity.Inputs(
            routeKind: .usbDAC,
            outputPortName: "FiiO KA17",
            sourceSampleRateHz: 176_400,
            outputSampleRateHz: 176_400,
            sourceBitDepth: 24,
            outputBitDepth: 32,
            dspBypassed: true,
            isDSD: true,
            isDoPActive: true,
            systemOutputVolume: 0.75,
            purePathRequested: true
        ))
        #expect(dopReducedVol.score == 96)
        #expect(dopReducedVol.verification == .modified)
        #expect(!dopReducedVol.isBitPerfectCandidate)

        // Genuine in-app software volume attenuation deducts regardless of route.
        let appSoftwareVol = AudioFidelity.assess(AudioFidelity.Inputs(
            routeKind: .usbDAC,
            outputPortName: "FiiO KA17",
            sourceSampleRateHz: 96_000,
            outputSampleRateHz: 96_000,
            sourceBitDepth: 24,
            outputBitDepth: 32,
            dspBypassed: true,
            systemOutputVolume: 1.0,
            inAppSoftwareVolume: 0.75,
            purePathRequested: true
        ))
        #expect(appSoftwareVol.score == 96)
        #expect(appSoftwareVol.verification == .modified)
        #expect(!appSoftwareVol.isBitPerfectCandidate)
    }

    @Test("Bluetooth wireless + resampling + active EQ applies cumulative deductions")
    func bluetoothResampledWithEq() {
        let assessment = AudioFidelity.assess(AudioFidelity.Inputs(
            routeKind: .bluetooth,
            sourceSampleRateHz: 96_000,
            outputSampleRateHz: 48_000,
            sourceBitDepth: 24,
            outputBitDepth: 24,
            dspBypassed: false,
            equalizerActive: true,
            isDSD: true,
            isDoPActive: false
        ))

        // 100 - 12 (BT) - 6 (DSD->PCM) - 8 (resample) - 8 (EQ) = 66
        #expect(assessment.score == 66)
        #expect(assessment.verification == .modified)
        #expect(assessment.deductions.count == 4)
    }

    // MARK: - Equalizer Curve & Preset Parity Tests

    @Test("12-band EQ manual curve computes negative auto-preamp when boosting")
    func equalizerAutoPreamp() {
        let boosted = EqCurve.manual(bandsDb: EqualizerPreset.bassBoost.bandsDb, autoPreamp: true)
        #expect(boosted.gainsDb.count == EqLayout.slotCount)
        #expect(boosted.qs.count == EqLayout.slotCount)
        #expect(boosted.preampDb < -1.0)
        #expect(EqualizerPreset.matching(bandsDb: EqualizerPreset.bassBoost.bandsDb) == .bassBoost)
    }

    @Test("Legacy 7-band EQ migrates cleanly onto 12 bands with 0.5 dB snapping")
    func legacy7To12Migration() {
        let legacy: [Float] = [6, 4, 2, 0, -2, -4, -6]
        let migrated = EqCurve.migrateBands(legacy)
        #expect(migrated.count == EqLayout.manualCount)
        #expect(migrated.first == 6.0)
        #expect(migrated.last == -6.0)
        for value in migrated {
            #expect(abs((value * 2).rounded() - value * 2) < 1e-4)
        }
    }

    @Test("Tone Pad maps X tilt and Y contour into slots 12...14")
    func tonePadCurve() {
        let brightScooped = EqCurve.tone(x: 3, y: -2, focused: true)
        #expect(abs(brightScooped.gainsDb[EqLayout.toneLow] - (-3.6)) < 1e-4)
        #expect(abs(brightScooped.gainsDb[EqLayout.toneHigh] - 3.6) < 1e-4)
        #expect(abs(brightScooped.gainsDb[EqLayout.toneMid] - (-2.4)) < 1e-4)
        #expect(abs(brightScooped.qs[EqLayout.toneMid] - 2.2) < 1e-4)
    }

    // MARK: - 4-Tier Queue Engine Tests

    @Test("4-tier queue places Play Next at head and Add to Queue FIFO in .userQueue before Context")
    func fourTierQueueOrdering() {
        let songs = (1...3).map { sampleSong("ctx-\($0)") }
        var state = QueueEngine.startContext(songs: songs, startIndex: 0)
        state = QueueEngine.playNext(sampleSong("next-1"), in: state)
        state = QueueEngine.playNext(sampleSong("next-2"), in: state)
        state = QueueEngine.addToQueue(sampleSong("append-1"), in: state)

        let ids = state.items.map(\.videoId)
        #expect(ids == ["ctx-1", "next-2", "next-1", "append-1", "ctx-2", "ctx-3"])
        #expect(state.items[1].queueTier == .userQueue)
        #expect(state.items[2].queueTier == .userQueue)
        #expect(state.items[3].queueTier == .userQueue)
        #expect(state.items[4].queueTier == .context)
    }

    @Test("Toggle shuffle off restores original unshuffled context order while keeping current track")
    func shuffleRoundTripRestoresOrder() {
        let songs = (1...12).map { sampleSong("s-\($0)") }
        let initial = QueueEngine.startContext(songs: songs, startIndex: 3)
        let currentId = initial.currentSong?.videoId
        let shuffled = QueueEngine.toggleShuffle(in: initial)
        #expect(shuffled.isShuffled)
        #expect(shuffled.currentSong?.videoId == currentId)

        let restored = QueueEngine.toggleShuffle(in: shuffled)
        #expect(!restored.isShuffled)
        #expect(restored.currentSong?.videoId == currentId)
        #expect(restored.items.map(\.videoId) == songs.map(\.videoId))
    }

    @Test("Removing and moving queue items keeps currentIndex pointing to active track")
    func removeAndMovePreserveCurrentTrack() {
        let songs = (1...5).map { sampleSong("m-\($0)") }
        var state = QueueEngine.startContext(songs: songs, startIndex: 2) // m-3
        #expect(state.currentSong?.videoId == "m-3")

        state = QueueEngine.remove(at: 0, in: state) // removes m-1
        #expect(state.currentSong?.videoId == "m-3")
        #expect(state.currentIndex == 1)

        state = QueueEngine.move(from: 1, to: 3, in: state)
        #expect(state.currentSong?.videoId == "m-3")
        #expect(state.currentIndex == 3)
    }

    // MARK: - AppSettings Parity, Custom EQ Presets, Likes & Backup Tests

    @Test("AppSettings persists expanded Android-parity settings, custom EQ presets, and likes/dislikes")
    @MainActor
    func appSettingsParityAndLikes() {
        let suiteName = "rechord.settings.parity.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        settings.appMode = .localOnly
        settings.wifiAudioQuality = .high
        settings.mobileAudioQuality = .medium
        settings.replayGainMode = .album
        settings.hideVolumeBar = true
        settings.showTotalDuration = true
        settings.localMusicLayout = .tabs
        settings.keepScreenOnMode = .always
        settings.eqLimiterEnabled = false
        settings.eqBalance = 0.25
        settings.scrobblePrimaryArtistOnly = true
        settings.jioSaavnEnabled = false
        settings.replayGainPreampDb = 3.5
        settings.replayGainPreventClipping = false
        settings.playResetsShuffle = true
        settings.continueNextAlbum = true
        settings.playbackFade = false
        settings.sleepTimerFadeOut = false
        settings.hideHomeVideos = true
        settings.squareVideoThumbnails = true
        settings.vinylFullDisc = true
        settings.syncedLyricsEnabled = false
        settings.hideLyricsPreview = true
        settings.blurUnfocusedLyrics = false
        settings.posterInteractiveLyrics = false
        settings.playNextOnSwipe = false
        settings.dontRepeatSongs = true
        settings.showQueueHistory = false
        settings.hideSongStatus = true

        settings.applyPreset(.vocal)
        let saved = settings.saveCustomPreset(name: "Studio Vocal")
        #expect(saved != nil)
        #expect(settings.customEqPresets.count == 1)

        let track = sampleSong("like-1", title: "Fav Track")
        settings.toggleLike(track)
        #expect(settings.isLiked(track))
        #expect(!settings.isDisliked(track))

        settings.toggleDislike(track)
        #expect(!settings.isLiked(track))
        #expect(settings.isDisliked(track))

        // Reload from same UserDefaults suite and confirm persistence
        let reloaded = AppSettings(defaults: defaults)
        #expect(reloaded.appMode == .localOnly)
        #expect(reloaded.wifiAudioQuality == .high)
        #expect(reloaded.mobileAudioQuality == .medium)
        #expect(reloaded.replayGainMode == .album)
        #expect(reloaded.hideVolumeBar)
        #expect(reloaded.showTotalDuration)
        #expect(reloaded.localMusicLayout == .tabs)
        #expect(reloaded.keepScreenOnMode == .always)
        #expect(!reloaded.eqLimiterEnabled)
        #expect(abs(reloaded.eqBalance - 0.25) < 1e-4)
        #expect(reloaded.scrobblePrimaryArtistOnly)
        #expect(!reloaded.jioSaavnEnabled)
        #expect(abs(reloaded.replayGainPreampDb - 3.5) < 1e-4)
        #expect(!reloaded.replayGainPreventClipping)
        #expect(reloaded.playResetsShuffle)
        #expect(reloaded.continueNextAlbum)
        #expect(!reloaded.playbackFade)
        #expect(!reloaded.sleepTimerFadeOut)
        #expect(reloaded.hideHomeVideos)
        #expect(reloaded.squareVideoThumbnails)
        #expect(reloaded.vinylFullDisc)
        #expect(!reloaded.syncedLyricsEnabled)
        #expect(reloaded.hideLyricsPreview)
        #expect(!reloaded.blurUnfocusedLyrics)
        #expect(!reloaded.posterInteractiveLyrics)
        #expect(!reloaded.playNextOnSwipe)
        #expect(reloaded.dontRepeatSongs)
        #expect(!reloaded.showQueueHistory)
        #expect(reloaded.hideSongStatus)
        #expect(reloaded.customEqPresets.count == 1)
        #expect(reloaded.isDisliked(track))

        if let preset = reloaded.customEqPresets.first {
            reloaded.deleteCustomPreset(id: preset.id)
        }
        #expect(reloaded.customEqPresets.isEmpty)
    }

    @Test("ListeningStatsStore tracks chronological recentPlays and ReChordBackupCodec round-trips expanded settings")
    @MainActor
    func listeningHistoryAndBackupRoundTrip() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("rechord_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let statsURL = tempDir.appendingPathComponent("stats.json")
        let stats = ListeningStatsStore(storageURL: statsURL)
        let now = Date()
        let songA = sampleSong("hist-a", title: "Alpha")
        let songB = sampleSong("hist-b", title: "Beta")

        stats.recordPlay(song: songA, listenedSeconds: 120, at: now.addingTimeInterval(-60))
        stats.recordPlay(song: songB, listenedSeconds: 180, at: now)
        #expect(stats.recentPlays.count == 2)
        #expect(stats.recentPlays.first?.song.videoId == "hist-b")

        if let firstId = stats.recentPlays.first?.id {
            stats.removeRecentPlay(id: firstId)
        }
        #expect(stats.recentPlays.count == 1)
        #expect(stats.recentPlays.first?.song.videoId == "hist-a")

        stats.clearHistory()
        #expect(stats.recentPlays.isEmpty)

        // Backup codec round-trip
        let suiteA = "rechord.backup.a.\(UUID().uuidString)"
        let suiteB = "rechord.backup.b.\(UUID().uuidString)"
        let defaultsA = UserDefaults(suiteName: suiteA) ?? .standard
        let defaultsB = UserDefaults(suiteName: suiteB) ?? .standard
        defer {
            defaultsA.removePersistentDomain(forName: suiteA)
            defaultsB.removePersistentDomain(forName: suiteB)
        }

        let srcSettings = AppSettings(defaults: defaultsA)
        srcSettings.appMode = .localOnly
        srcSettings.wifiAudioQuality = .low
        srcSettings.replayGainMode = .album
        srcSettings.hideVolumeBar = true
        srcSettings.keepScreenOnMode = .nowPlaying
        srcSettings.showNerdStats = true
        srcSettings.localMinDurationSeconds = 30

        let exported = ReChordBackupCodec.exportSnapshot(settings: srcSettings, stats: stats)
        let encoded = try ReChordBackupCodec.encode(exported)
        let decoded = try ReChordBackupCodec.decode(encoded)

        let dstSettings = AppSettings(defaults: defaultsB)
        let dstStats = ListeningStatsStore(storageURL: tempDir.appendingPathComponent("dst_stats.json"))
        let summary = ReChordBackupCodec.apply(decoded, to: dstSettings, stats: dstStats)

        #expect(summary.settingsCount >= 30)
        #expect(dstSettings.appMode == .localOnly)
        #expect(dstSettings.wifiAudioQuality == .low)
        #expect(dstSettings.replayGainMode == .album)
        #expect(dstSettings.hideVolumeBar)
        #expect(dstSettings.keepScreenOnMode == .nowPlaying)
        #expect(dstSettings.showNerdStats)
        #expect(dstSettings.localMinDurationSeconds == 30)
    }

    // MARK: - Dynamic Data-Driven Sort & Home Radio Settings Tests

    @Test("LibrarySortEngine omits non-varying fields, preserves saved active field, and uses Name on name-based scopes")
    func dynamicSortDiscoveryAndNaming() {
        let uniformSongs = [
            Song(videoId: "s1", title: "The Zephyr", artist: "Same Artist", durationSeconds: 200),
            Song(videoId: "s2", title: "A Day", artist: "Same Artist", durationSeconds: 200),
        ]

        // Only title varies; artist/album/duration/dateAdded/year should be omitted, while saved activeField (.year) is preserved
        let fields = LibrarySortEngine.availableSongFields(for: uniformSongs, activeField: .year)
        #expect(fields.contains(.year))
        #expect(fields.contains(.title))
        #expect(!fields.contains(.artist))
        #expect(!fields.contains(.duration))
        #expect(!fields.contains(.album))

        // Name-based scopes MUST label .title as "Name"; song/album scopes MUST use "Title"
        #expect(LibrarySortField.title.displayName(for: .artists) == "Name")
        #expect(LibrarySortField.title.displayName(for: .albumArtists) == "Name")
        #expect(LibrarySortField.title.displayName(for: .subscriptions) == "Name")
        #expect(LibrarySortField.title.displayName(for: .genres) == "Name")
        #expect(LibrarySortField.title.displayName(for: .folders) == "Name")
        #expect(LibrarySortField.title.displayName(for: .songs) == "Title")
        #expect(LibrarySortField.title.displayName(for: .albums) == "Title")

        // Ignore articles sorting ("A Day" -> "Day", "The Zephyr" -> "Zephyr")
        let sortedCommon = LibrarySortEngine.sortSongs(
            uniformSongs,
            by: LibrarySortOption(field: .title, direction: .ascending),
            ignoreArticles: .common
        )
        #expect(sortedCommon.map(\.videoId) == ["s2", "s1"])
    }

    @Test("AppSettings persists showHomeRadio and all Library/Local sort preferences")
    @MainActor
    func sortAndHomeRadioPersistence() {
        let suiteName = "rechord.sort.radio.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        #expect(settings.showHomeRadio)
        settings.showHomeRadio = false
        settings.likedSongsSort = LibrarySortOption(field: .artist, direction: .ascending)
        settings.downloadsSort = LibrarySortOption(field: .duration, direction: .descending)
        settings.localSongsSort = LibrarySortOption(field: .year, direction: .descending)
        settings.localAlbumsSort = LibrarySortOption(field: .trackCount, direction: .descending)
        settings.localArtistsSort = LibrarySortOption(field: .trackCount, direction: .descending)
        settings.localFoldersSort = LibrarySortOption(field: .title, direction: .descending)

        let reloaded = AppSettings(defaults: defaults)
        #expect(!reloaded.showHomeRadio)
        #expect(!reloaded.isHomeSectionVisible(HomeSections.radio))
        #expect(reloaded.likedSongsSort == LibrarySortOption(field: .artist, direction: .ascending))
        #expect(reloaded.downloadsSort == LibrarySortOption(field: .duration, direction: .descending))
        #expect(reloaded.localSongsSort == LibrarySortOption(field: .year, direction: .descending))
        #expect(reloaded.localAlbumsSort == LibrarySortOption(field: .trackCount, direction: .descending))
        #expect(reloaded.localArtistsSort == LibrarySortOption(field: .trackCount, direction: .descending))
        #expect(reloaded.localFoldersSort == LibrarySortOption(field: .title, direction: .descending))
    }

    @Test("HomeSections visibility defaults, localized shelf key mapping, and AppSettings override persistence")
    @MainActor
    func homeSectionsParityAndPersistence() {
        #expect(HomeSections.visible(HomeSections.recents, overrides: [:]))
        #expect(HomeSections.visible(HomeSections.explore, overrides: [:]))
        #expect(HomeSections.visible(HomeSections.radio, overrides: [:]))
        #expect(HomeSections.visible(HomeSections.quickPicks, overrides: [:]))
        #expect(HomeSections.visible(HomeSections.moods, overrides: [:]))
        #expect(!HomeSections.visible(HomeSections.topSongs, overrides: [:]))
        #expect(!HomeSections.visible(HomeSections.trending, overrides: [:]))
        #expect(HomeSections.visible(HomeSections.trending, overrides: [HomeSections.trending: true]))

        #expect(HomeSections.key(title: "Recently played") == HomeSections.recents)
        #expect(HomeSections.key(title: "Lựa chọn nhanh") == HomeSections.quickPicks)
        #expect(HomeSections.key(title: "Mixed for you") == "feed:mixed for you")
        #expect(HomeSections.removed(title: "New music videos"))
        #expect(!HomeSections.removed(title: "Quick picks"))
        #expect(TopPickMood.coreMoods.count == 7)
        #expect(TopPickMood.allCases.count == 28)

        let suiteName = "rechord.home.sections.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        settings.setHomeSectionVisible(HomeSections.trending, true)
        settings.setHomeSectionVisible(HomeSections.moods, false)
        settings.setHomeSectionVisible(HomeSections.radio, false)
        #expect(!settings.showHomeRadio)

        let reloaded = AppSettings(defaults: defaults)
        #expect(reloaded.isHomeSectionVisible(HomeSections.trending))
        #expect(!reloaded.isHomeSectionVisible(HomeSections.moods))
        #expect(!reloaded.isHomeSectionVisible(HomeSections.radio))
        #expect(!reloaded.showHomeRadio)
    }

    @Test("ReplayYearRule shows Replay pill only in December and ListeningStatsStore builds annual summary")
    @MainActor
    func replayYearRuleAndSummary() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0) ?? .current

        let decDate = cal.date(from: DateComponents(year: 2026, month: 12, day: 15))!
        let novDate = cal.date(from: DateComponents(year: 2026, month: 11, day: 30))!
        let janDate = cal.date(from: DateComponents(year: 2027, month: 1, day: 1))!

        #expect(ReplayYearRule.yearShown(on: decDate, calendar: cal) == 2026)
        #expect(ReplayYearRule.yearShown(on: novDate, calendar: cal) == nil)
        #expect(ReplayYearRule.yearShown(on: janDate, calendar: cal) == nil)
        #expect(ReplayYearRule.pillLabel(for: 2026) == "REPLAY'26")

        let tempFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("replay_stats_\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempFile) }

        let store = ListeningStatsStore(storageURL: tempFile)
        let artURL = URL(string: "https://lh3.googleusercontent.com/cover1")!
        let songA = Song(videoId: "vidA", title: "Midnight City", artist: "M83", thumbnailURL: artURL, durationSeconds: 243)
        let songB = Song(videoId: "vidB", title: "Intro", artist: "The xx", durationSeconds: 127)

        // Fallback starter summary when local plays are empty
        let fallbackSummary = store.yearSummary(for: 2026, fallbackSongs: [songA, songB])
        #expect(!fallbackSummary.isEmpty)
        #expect(fallbackSummary.uniqueTrackCount == 2)
        #expect(fallbackSummary.leadArtworkURL == artURL)

        // Real plays in 2026 override fallback
        store.recordPlay(song: songA, listenedSeconds: 243, at: decDate)
        store.recordPlay(song: songA, listenedSeconds: 243, at: decDate)
        store.recordPlay(song: songB, listenedSeconds: 127, at: novDate)

        let annual = store.yearSummary(for: 2026)
        #expect(annual.year == 2026)
        #expect(annual.summary.totalPlays == 3)
        #expect(annual.uniqueTrackCount == 2)
        #expect(annual.uniqueArtistCount == 2)
        #expect(annual.summary.topTracks.first?.videoId == "vidA")
        #expect(annual.summary.topTracks.first?.playCount == 2)
        #expect(annual.leadArtworkURL == artURL)
        #expect(annual.monthTops.count == 2)
        #expect(annual.monthTops.first?.monthNumber == 11)
        #expect(annual.monthTops.last?.monthNumber == 12)
    }

    @Test("AccountSessionsHelper orders profiles and steps across personal, brand, and multi-account sessions")
    func accountSessionsOrderingAndStepping() throws {
        let personal = YouTubeProfile(profileId: "sync1", name: "Personal", handle: "@me", dataSyncId: "sync1", isBrandAccount: false)
        let brand = YouTubeProfile(profileId: "page1", name: "Studio", handle: "@studio", pageId: "page1", dataSyncId: "page1", isBrandAccount: true)
        let second = YouTubeProfile(profileId: "sync2", name: "Work", handle: "@work", dataSyncId: "sync2", isBrandAccount: false)

        let acc1 = GoogleAccountSession(accountId: "a1", cookie: "SAPISID=1", name: "Me", email: "me@example.com", profiles: [personal, brand], activeProfileId: personal.profileId)
        let acc2 = GoogleAccountSession(accountId: "a2", cookie: "SAPISID=2", name: "Work", email: "work@example.com", profiles: [second], activeProfileId: second.profileId)
        let accounts = [acc1, acc2]

        let flat = AccountSessionsHelper.flattenedProfiles(accounts)
        #expect(flat.count == 3)
        #expect(AccountSessionsHelper.adjacentProfile(in: accounts, accountId: "a1", profileId: "sync1", forward: false) == nil)
        #expect(AccountSessionsHelper.adjacentProfile(in: accounts, accountId: "a1", profileId: "sync1", forward: true) == .init(accountId: "a1", profileId: "page1"))
        #expect(AccountSessionsHelper.adjacentProfile(in: accounts, accountId: "a1", profileId: "page1", forward: true) == .init(accountId: "a2", profileId: "sync2"))
        #expect(AccountSessionsHelper.adjacentProfile(in: accounts, accountId: "a2", profileId: "sync2", forward: true) == nil)
        #expect(AccountSessionsHelper.adjacentProfile(in: accounts, accountId: "a2", profileId: "sync2", forward: false) == .init(accountId: "a1", profileId: "page1"))

        let snapshot = SavedAccountSessionsSnapshot(accounts: accounts, activeAccountId: "a1", activeProfileId: "page1")
        let encoded = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(SavedAccountSessionsSnapshot.self, from: encoded)
        #expect(decoded == snapshot)
    }

    @Test("TrackMatcher rejects wrong versions/previews/artists and ranks exact Hi-Res recordings first")
    func trackMatcherRejectsWrongVersionsAndPrefersExactHiRes() {
        let target = TrackMatcher.Target(
            title: "Midnight City (Official Music Video)",
            artist: "M83",
            albumName: "Hurry Up, We're Dreaming",
            durationSeconds: 243
        )

        let queries = TrackMatcher.queries(for: target)
        #expect(queries.first == "m83 midnight city")

        let remix = TrackMatcher.Candidate(
            id: "remix",
            title: "Midnight City (Eric Prydz Remix)",
            artist: "M83",
            durationSeconds: 243,
            isLossless: true,
            isHiRes: true
        )
        let instrumental = TrackMatcher.Candidate(
            id: "inst",
            title: "Midnight City Instrumental",
            artist: "M83",
            durationSeconds: 243,
            isLossless: true
        )
        let preview = TrackMatcher.Candidate(
            id: "preview",
            title: "Midnight City",
            artist: "M83",
            durationSeconds: 30,
            isLossless: true
        )
        let wrongArtist = TrackMatcher.Candidate(
            id: "cover",
            title: "Midnight City",
            artist: "Piano Tribute Players",
            durationSeconds: 238,
            isLossless: true
        )
        let cdLossless = TrackMatcher.Candidate(
            id: "cd",
            title: "Midnight City (Album Version)",
            artist: "M83",
            albumName: "Hurry Up, We're Dreaming (Deluxe)",
            durationSeconds: 244,
            isLossless: true,
            isHiRes: false
        )
        let hiRes = TrackMatcher.Candidate(
            id: "hires",
            title: "Midnight City",
            artist: "M83",
            albumName: "Hurry Up, We're Dreaming",
            durationSeconds: 243,
            isLossless: true,
            isHiRes: true
        )

        let ranked = TrackMatcher.ranked(
            candidates: [remix, instrumental, preview, wrongArtist, cdLossless, hiRes],
            target: target
        )
        #expect(ranked.map(\.id) == ["hires", "cd"])
        #expect(TrackMatcher.best(candidates: [remix, instrumental, preview, wrongArtist], target: target) == nil)
    }

    @Test("AppSettings enforces Direct Source / Seamless mutual exclusivity, pins playlists, and formats live PlaybackAudioFormat")
    @MainActor
    func streamModeMutualExclusivityAndPinnedPlaylists() {
        let suite = "rechord.direct.exclusivity.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        #expect(settings.directSourceStream)
        #expect(!settings.seamlessQualityUpgrade)

        settings.seamlessQualityUpgrade = true
        #expect(settings.seamlessQualityUpgrade)
        #expect(!settings.directSourceStream)

        settings.directSourceStream = true
        #expect(settings.directSourceStream)
        #expect(!settings.seamlessQualityUpgrade)

        settings.togglePinnedPlaylist("PL_123")
        #expect(settings.isPlaylistPinned("PL_123"))

        let reloaded = AppSettings(defaults: defaults)
        #expect(reloaded.directSourceStream)
        #expect(!reloaded.seamlessQualityUpgrade)
        #expect(reloaded.isPlaylistPinned("PL_123"))

        let hiResFmt = PlaybackAudioFormat(
            codecName: "FLAC",
            sourceSampleRateHz: 96_000,
            sourceBitDepth: 24,
            bitrateKbps: 2800
        )
        #expect(hiResFmt.isLossless)
        #expect(hiResFmt.isHiRes)
        #expect(hiResFmt.technicalBadgeText == "FLAC · 24-bit · 96 kHz")

        let lossyFmt = PlaybackAudioFormat(
            codecName: "AAC",
            sourceSampleRateHz: 48_000,
            sourceBitDepth: 16,
            bitrateKbps: 128
        )
        #expect(!lossyFmt.isLossless)
        #expect(lossyFmt.technicalBadgeText == "AAC · 128 kbps")
    }

    @Test("LocalMusicCategory has all 12 Android-parity categories, Song decodes legacy JSON without albumArtist/genre, and AppSettings persists hub customization with >= 1 visible guard")
    @MainActor
    func localMusicCategoriesSongCodableAndSettingsPersistence() throws {
        #expect(LocalMusicCategory.allCases.count == 12)
        #expect(LocalMusicCategory.albums.supportsGridView)
        #expect(LocalMusicCategory.artists.supportsGridView)
        #expect(LocalMusicCategory.albumArtists.supportsGridView)
        #expect(LocalMusicCategory.genres.supportsGridView)
        #expect(LocalMusicCategory.years.supportsGridView)
        #expect(LocalMusicCategory.folders.supportsGridView)
        #expect(LocalMusicCategory.playlists.supportsGridView)
        #expect(!LocalMusicCategory.songs.supportsGridView)
        #expect(!LocalMusicCategory.hiRes.supportsGridView)
        #expect(!LocalMusicCategory.recentlyAdded.supportsGridView)
        #expect(!LocalMusicCategory.recentlyPlayed.supportsGridView)
        #expect(!LocalMusicCategory.mostPlayed.supportsGridView)

        // Legacy Song JSON missing newly-added albumArtist & genre must decode cleanly
        let baselineSong = Song(
            videoId: "legacy-local-1",
            title: "Old Track",
            artist: "Classic Artist",
            sourceKind: .local
        )
        let encodedBaseline = try JSONEncoder().encode(baselineSong)
        var rawDict = try #require(JSONSerialization.jsonObject(with: encodedBaseline) as? [String: Any])
        rawDict.removeValue(forKey: "albumArtist")
        rawDict.removeValue(forKey: "genre")
        let legacySongJSON = try JSONSerialization.data(withJSONObject: rawDict)
        let decodedLegacy = try JSONDecoder().decode(Song.self, from: legacySongJSON)
        #expect(decodedLegacy.videoId == "legacy-local-1")
        #expect(decodedLegacy.albumArtist == nil)
        #expect(decodedLegacy.genre == nil)

        // Round-trip Song with albumArtist & genre
        let enriched = Song(
            videoId: "local-2",
            title: "Giorgio by Moroder",
            artist: "Daft Punk",
            albumName: "Random Access Memories",
            albumArtist: "Daft Punk",
            genre: "Electronic",
            sourceKind: .local
        )
        let roundTripped = try JSONDecoder().decode(Song.self, from: JSONEncoder().encode(enriched))
        #expect(roundTripped.albumArtist == "Daft Punk")
        #expect(roundTripped.genre == "Electronic")

        // AppSettings Local Hub customization & persistence
        let suite = "rechord.localhub.prefs.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        #expect(settings.visibleLocalCategories.count == 12)
        #expect(settings.localViewMode == .list)
        #expect(!settings.localHiResOnly)

        // Hide 11 categories, leaving only .songs visible
        for category in LocalMusicCategory.allCases where category != .songs {
            settings.setLocalCategoryVisible(category, false)
        }
        #expect(settings.visibleLocalCategories == [.songs])

        // Attempting to hide the last remaining category must be ignored
        settings.setLocalCategoryVisible(.songs, false)
        #expect(settings.visibleLocalCategories == [.songs])

        settings.localViewMode = .grid
        settings.localHiResOnly = true

        let reloaded = AppSettings(defaults: defaults)
        #expect(reloaded.visibleLocalCategories == [.songs])
        #expect(reloaded.localViewMode == .grid)
        #expect(reloaded.localHiResOnly)

        reloaded.resetLocalHubCategories()
        #expect(reloaded.visibleLocalCategories.count == 12)
        #expect(reloaded.localHubHiddenCategories.isEmpty)
    }

    // MARK: - Now Playing Skin Settings, Backup v1 Compatibility & Physics/Geometry Tests

    @Test("AppSettings and ReChordBackupCodec v1 round-trip skin appearance prefs and tolerate legacy snapshots")
    @MainActor
    func skinSettingsAndBackupV1Compatibility() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("rechord_skin_backup_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteSrc = "rechord.skin.src.\(UUID().uuidString)"
        let suiteDst = "rechord.skin.dst.\(UUID().uuidString)"
        let defaultsSrc = UserDefaults(suiteName: suiteSrc) ?? .standard
        let defaultsDst = UserDefaults(suiteName: suiteDst) ?? .standard
        defer {
            defaultsSrc.removePersistentDomain(forName: suiteSrc)
            defaultsDst.removePersistentDomain(forName: suiteDst)
        }

        let src = AppSettings(defaults: defaultsSrc)
        src.nowPlayingSkin = .tapeDeck
        src.vinylFullDisc = true
        src.vinylCustomColorHex = "#C2412D"
        src.tapeDeckWholeReels = true
        src.tapeDeckReelsLevel = true
        src.tapeDeckCustomColorHex = "#2E6A8E"
        src.posterInteractiveLyrics = false

        let reloaded = AppSettings(defaults: defaultsSrc)
        #expect(reloaded.vinylFullDisc)
        #expect(reloaded.vinylCustomColorHex == "#C2412D")
        #expect(reloaded.tapeDeckReelsLevel)
        #expect(reloaded.tapeDeckCustomColorHex == "#2E6A8E")
        #expect(!reloaded.posterInteractiveLyrics)

        let stats = ListeningStatsStore(storageURL: tempDir.appendingPathComponent("stats.json"))
        let exported = ReChordBackupCodec.exportSnapshot(settings: src, stats: stats)
        let data = try ReChordBackupCodec.encode(exported)
        let decoded = try ReChordBackupCodec.decode(data)

        let dst = AppSettings(defaults: defaultsDst)
        let dstStats = ListeningStatsStore(storageURL: tempDir.appendingPathComponent("dst_stats.json"))
        _ = ReChordBackupCodec.apply(decoded, to: dst, stats: dstStats)

        #expect(dst.nowPlayingSkin == .tapeDeck)
        #expect(dst.vinylFullDisc)
        #expect(dst.vinylCustomColorHex == "#C2412D")
        #expect(dst.tapeDeckWholeReels)
        #expect(dst.tapeDeckReelsLevel)
        #expect(dst.tapeDeckCustomColorHex == "#2E6A8E")
        #expect(!dst.posterInteractiveLyrics)

        // Legacy v1 JSON without the new optional keys must still decode cleanly
        var jsonObj = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        if var settingsDict = jsonObj["settings"] as? [String: Any] {
            settingsDict.removeValue(forKey: "vinylFullDisc")
            settingsDict.removeValue(forKey: "vinylCustomColorHex")
            settingsDict.removeValue(forKey: "tapeDeckCustomColorHex")
            settingsDict.removeValue(forKey: "posterInteractiveLyrics")
            settingsDict.removeValue(forKey: "tapeDeckReelsLevel")
            jsonObj["settings"] = settingsDict
        }
        let legacyData = try JSONSerialization.data(withJSONObject: jsonObj)
        let legacyDecoded = try ReChordBackupCodec.decode(legacyData)
        #expect(legacyDecoded.settings["tapeDeckReelsLevel"] == nil)
        #expect(legacyDecoded.settings["vinylCustomColorHex"] == nil)
    }

    @Test("VinylPlatterPhysics preserves phase on pause, matches Android 28 deg/s cadence, and VinylTonearmGeometry round-trips progress")
    func vinylPhysicsAndTonearmGeometry() {
        #expect(VinylPlatterPhysics.nominalVelocityDegPerSec == 28.0)
        var physics = VinylPlatterPhysics()
        for _ in 0..<60 {
            physics.step(dt: 1.0 / 60.0, isPlaying: true)
        }
        let angleBeforePause = physics.angleDegrees
        #expect(angleBeforePause > 15.0)
        #expect(angleBeforePause < 28.5)
        #expect(physics.angularVelocityDegPerSec > 27.0)
        #expect(physics.angularVelocityDegPerSec <= 28.05)

        // Pausing must coast forward gently without ever snapping back to 0°
        for _ in 0..<90 {
            physics.step(dt: 1.0 / 60.0, isPlaying: false)
        }
        #expect(physics.angleDegrees >= angleBeforePause)
        #expect(physics.angularVelocityDegPerSec == 0.0)

        // Tonearm geometry: stylus points at outer & inner groove radii and round-trips progress
        for (size, landscape, fullDisc) in [
            (SkinSize(width: 390, height: 500), false, false),
            (SkinSize(width: 780, height: 360), true, false),
            (SkinSize(width: 780, height: 360), true, true),
        ] {
            let geo = VinylTonearmGeometry(stageSize: size, landscape: landscape, fullDisc: fullDisc)
            let outerTip = geo.stylusPoint(forProgress: 0.0)
            let midTip = geo.stylusPoint(forProgress: 0.5)
            let innerTip = geo.stylusPoint(forProgress: 1.0)

            #expect(abs(outerTip.distance(to: geo.pivot) - geo.armLength) < 1e-4)
            #expect(abs(innerTip.distance(to: geo.pivot) - geo.armLength) < 1e-4)
            #expect(abs(geo.progress(forTouchPoint: outerTip) - 0.0) < 0.02)
            #expect(abs(geo.progress(forTouchPoint: midTip) - 0.5) < 0.02)
            #expect(abs(geo.progress(forTouchPoint: innerTip) - 1.0) < 0.02)
            #expect(geo.isInTonearmScrubZone(point: midTip, currentProgress: 0.5))
            // Far left side of platter must NOT claim tonearm scrub so track-swipe works
            let farLeft = SkinPoint(x: 8, y: size.height * 0.5)
            #expect(!geo.isInTonearmScrubZone(point: farLeft, currentProgress: 0.5))
        }
    }

    @Test("PosterRimGeometry projects touches accurately and emits outward unit normals")
    func posterRimGeometryPortraitAndSideways() {
        let portrait = PosterRimGeometry(size: SkinSize(width: 390, height: 480), sideways: false)
        let midPt = portrait.point(at: 0.5)
        let proj = portrait.project(SkinPoint(x: midPt.x, y: midPt.y + 8.0))
        #expect(abs(proj.progress - 0.5) < 0.02)
        #expect(proj.distance <= PosterRimGeometry.touchTolerance)

        let farAway = portrait.project(SkinPoint(x: 195, y: 120))
        #expect(farAway.distance > PosterRimGeometry.touchTolerance)

        let anchors = portrait.visualizerAnchors(count: 32)
        #expect(anchors.count == 32)
        for anchor in anchors {
            let normLen = (anchor.nx * anchor.nx + anchor.ny * anchor.ny).squareRoot()
            #expect(abs(normLen - 1.0) < 1e-4)
            #expect(anchor.ny > 0) // Portrait rim bars point downward away from artwork
        }

        let sideways = PosterRimGeometry(size: SkinSize(width: 420, height: 360), sideways: true)
        let sideAnchors = sideways.visualizerAnchors(count: 32)
        #expect(sideAnchors.count == 32)
        for anchor in sideAnchors {
            let normLen = (anchor.nx * anchor.nx + anchor.ny * anchor.ny).squareRoot()
            #expect(abs(normLen - 1.0) < 1e-4)
            #expect(anchor.nx > 0) // Landscape sideways rim bars point rightward away from artwork
        }
    }

    @Test("PosterRimGeometry portrait rim is a sloped sweep (lowest left, rising right), not a symmetric U")
    func posterRimGeometryIsSlopedNotU() {
        let rim = PosterRimGeometry(size: SkinSize(width: 390, height: 420), sideways: false)
        let left = rim.point(at: 0.0)
        let mid = rim.point(at: 0.5)
        let right = rim.point(at: 1.0)
        #expect(abs(left.x - 0) < 1e-6)
        #expect(abs(right.x - 390) < 1e-6)
        // Lowest at the left (largest y), rising monotonically toward the right.
        #expect(left.y > mid.y)
        #expect(mid.y > right.y)
        #expect(left.y - right.y > 40)
        var previousY = left.y
        for i in 1...20 {
            let y = rim.point(at: Double(i) / 20.0).y
            #expect(y <= previousY + 1e-6)
            previousY = y
        }
        // Outward normal stays unit length and points downward away from the cover.
        let n = rim.outwardNormal(at: 0.5)
        #expect(abs((n.x * n.x + n.y * n.y).squareRoot() - 1.0) < 1e-6)
        #expect(n.y > 0)
        // Rim must never dip past the stage bottom (footer reserved for timestamps).
        #expect(left.y < 420 - PosterRimGeometry.portraitFooter(forHeight: 420) + 1e-6)
    }

    @Test("PosterRimGeometry sideways rim runs bottom to top, leaning toward the left at the bottom")
    func posterRimGeometrySidewaysRunsBottomToTop() {
        let rim = PosterRimGeometry(size: SkinSize(width: 420, height: 360), sideways: true)
        let start = rim.point(at: 0.0)
        let end = rim.point(at: 1.0)
        let coverW = 420.0 - PosterRimGeometry.sidewaysGutter
        #expect(abs(start.y - 360) < 1e-6)
        #expect(abs(end.y - 0) < 1e-6)
        #expect(abs(end.x - coverW * 0.90) < 1e-6)
        #expect(abs(start.x - coverW * 0.66) < 1e-6)
        #expect(start.x < end.x)
        // Tangent points upward (negative y) and normal points right.
        #expect(rim.unitTangent(at: 0.5).y < 0)
        #expect(rim.outwardNormal(at: 0.5).x > 0)
    }

    @Test("PosterRimGeometry offsets seek rim outward by 9 pt and projects touches onto the offset curve")
    func posterRimGeometrySeekGapAndProjection() {
        let portrait = PosterRimGeometry(size: SkinSize(width: 390, height: 420), sideways: false)
        let coverMid = portrait.point(at: 0.5)
        let seekMid = portrait.seekPoint(at: 0.5)
        #expect(abs(seekMid.x - coverMid.x) < 1e-6)
        #expect(abs((seekMid.y - coverMid.y) - PosterRimGeometry.seekRimGap) < 1e-6)
        let projP = portrait.projectSeekRim(seekMid)
        #expect(abs(projP.progress - 0.5) < 0.02)
        #expect(projP.distance < 0.5)

        let anchorsP = portrait.visualizerAnchors(count: 16, seekGap: PosterRimGeometry.seekRimGap)
        #expect(anchorsP.count == 16)
        let firstCover = portrait.point(at: 0.04 + (0.96 - 0.04) * 0.5 / 16.0)
        #expect(abs((anchorsP[0].y - firstCover.y) - PosterRimGeometry.seekRimGap) < 1e-6)

        let sideways = PosterRimGeometry(size: SkinSize(width: 420, height: 360), sideways: true)
        let sideCover = sideways.point(at: 0.5)
        let sideSeek = sideways.seekPoint(at: 0.5)
        #expect(abs((sideSeek.x - sideCover.x) - PosterRimGeometry.seekRimGap) < 1e-6)
        #expect(abs(sideSeek.y - sideCover.y) < 1e-6)
        let projS = sideways.projectSeekRim(sideSeek)
        #expect(abs(projS.progress - 0.5) < 0.02)
        #expect(projS.distance < 0.5)
    }

    @Test("PlayerOrientationOverride toggles cleanly and restores upright portrait when resetting from landscape")
    func playerOrientationOverrideTransitions() {
        #expect(PlayerOrientationOverride.toggled(currentlyLandscape: false) == .landscape)
        #expect(PlayerOrientationOverride.toggled(currentlyLandscape: true) == .portrait)

        // Resetting when already automatic is a no-op.
        #expect(PlayerOrientationOverride.none.resetRestoreTarget(deviceIsLandscape: false) == nil)
        #expect(PlayerOrientationOverride.none.resetRestoreTarget(deviceIsLandscape: true) == nil)

        // Resetting an active landscape lock while device is upright/unknown restores portrait.
        #expect(PlayerOrientationOverride.landscape.resetRestoreTarget(deviceIsLandscape: false) == .portrait)
        #expect(PlayerOrientationOverride.landscape.resetRestoreTarget(deviceIsLandscape: true) == .landscape)

        // Resetting an active portrait lock follows physical device orientation.
        #expect(PlayerOrientationOverride.portrait.resetRestoreTarget(deviceIsLandscape: true) == .landscape)
        #expect(PlayerOrientationOverride.portrait.resetRestoreTarget(deviceIsLandscape: false) == .portrait)
    }

    @Test("TapeReelsGeometry never crosses tape ribbon across all 4 layouts and TapeDeckPhysics/Scrub behave accurately")
    func tapeDeckGeometryPhysicsAndScrub() {
        func segmentsCross(_ a: SkinPoint, _ b: SkinPoint, _ c: SkinPoint, _ d: SkinPoint) -> Bool {
            func ccw(_ p1: SkinPoint, _ p2: SkinPoint, _ p3: SkinPoint) -> Bool {
                (p3.y - p1.y) * (p2.x - p1.x) > (p2.y - p1.y) * (p3.x - p1.x)
            }
            return (ccw(a, c, d) != ccw(b, c, d)) && (ccw(a, b, c) != ccw(a, b, d))
        }

        #expect(TapeReelLayoutMode.resolve(landscape: false, wholeReels: true, reelsLevel: true) == .portrait)
        #expect(TapeReelLayoutMode.resolve(landscape: true, wholeReels: false, reelsLevel: true) == .cropped)
        #expect(TapeReelLayoutMode.resolve(landscape: true, wholeReels: true, reelsLevel: false) == .staggered)
        #expect(TapeReelLayoutMode.resolve(landscape: true, wholeReels: true, reelsLevel: true) == .level)

        let configs: [(TapeReelLayoutMode, SkinSize)] = [
            (.portrait, SkinSize(width: 390, height: 520)),
            (.cropped, SkinSize(width: 800, height: 400)),
            (.staggered, SkinSize(width: 800, height: 400)),
            (.level, SkinSize(width: 800, height: 400)),
        ]

        for (mode, size) in configs {
            let geo = TapeReelsGeometry(stageSize: size, layout: mode)
            let expectedMinPoints = (mode == .staggered || mode == .cropped) ? 4 : 5
            for p in stride(from: 0.0, through: 1.0, by: 0.25) {
                let pts = geo.tapeRibbonPoints(progress: p)
                #expect(pts.count >= expectedMinPoints)
                for i in 0..<(pts.count - 1) where i + 2 < pts.count - 1 {
                    for j in (i + 2)..<(pts.count - 1) {
                        #expect(!segmentsCross(pts[i], pts[i + 1], pts[j], pts[j + 1]))
                    }
                }
            }
        }

        // TapeDeckPhysics: near start (progress = 0.05), take-up pack is smaller so take-up spins faster than supply
        let levelGeo = TapeReelsGeometry(stageSize: SkinSize(width: 800, height: 400), layout: .level)
        var tapePhysics = TapeDeckPhysics()
        for _ in 0..<60 {
            tapePhysics.step(dt: 1.0 / 60.0, isPlaying: true, isScrubbing: false, progress: 0.05, geometry: levelGeo)
        }
        #expect(abs(tapePhysics.takeUpAngleDeg) > abs(tapePhysics.supplyAngleDeg))
        let supplyBeforePause = tapePhysics.supplyAngleDeg
        for _ in 0..<60 {
            tapePhysics.step(dt: 1.0 / 60.0, isPlaying: false, isScrubbing: false, progress: 0.05, geometry: levelGeo)
        }
        // Continues gently without resetting to 0°
        #expect(abs(tapePhysics.supplyAngleDeg) >= abs(supplyBeforePause))
        #expect(tapePhysics.linearSpeed < 5.0)

        // TapeReelScrubSession: hit-test, horizontal swipe yield, and multi-revolution unwrapped scrub
        let hit = TapeReelScrubSession.reelAt(point: levelGeo.supply + SkinPoint(x: 20, y: 0), geometry: levelGeo)
        #expect(hit?.0 == .supply)

        // Pure horizontal drag on the horizontal midline must yield to track-swipe (returns false)
        let midlinePoint = levelGeo.supply + SkinPoint(x: levelGeo.radius * 0.7, y: 0)
        #expect(!TapeReelScrubSession.turnsReel(
            delta: SkinPoint(x: 30, y: 2),
            touchPoint: midlinePoint,
            reelCenter: levelGeo.supply
        ))

        // Vertical tangential drag on the right edge of the reel must claim rotational scrub (returns true)
        #expect(TapeReelScrubSession.turnsReel(
            delta: SkinPoint(x: 2, y: -24),
            touchPoint: midlinePoint,
            reelCenter: levelGeo.supply
        ))

        // Multi-revolution counter-clockwise scrub across ±π advances progress cleanly
        let r = levelGeo.radius * 0.7
        var session = TapeReelScrubSession(
            reel: .supply,
            reelCenter: levelGeo.supply,
            touchPoint: levelGeo.supply + SkinPoint(x: r, y: 0),
            startProgress: 0.25
        )
        for stepIdx in 1...36 {
            let theta = -Double(stepIdx) * (2.0 * .pi / 36.0) // 1 full CCW revolution
            let pt = SkinPoint(x: levelGeo.supply.x + cos(theta) * r, y: levelGeo.supply.y + sin(theta) * r)
            _ = session.update(touchPoint: pt)
        }
        let expected = 0.25 + (1.0 / TapeReelScrubSession.revolutionsPerFullTrack)
        #expect(abs(session.currentProgress - expected) < 0.02)
    }

    // MARK: - Full-Bleed Artwork, SearchHistoryStore & PosterExpressiveMath Tests

    @Test("AppSettings.fullBleedArtwork defaults to true, persists, and stays v1 backup compatible")
    @MainActor
    func fullBleedArtworkPersistenceAndBackupCompatibility() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord_fullbleed_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteA = "rechord.fullbleed.a.\(UUID().uuidString)"
        let suiteB = "rechord.fullbleed.b.\(UUID().uuidString)"
        let suiteLegacy = "rechord.fullbleed.legacy.\(UUID().uuidString)"
        let defaultsA = UserDefaults(suiteName: suiteA) ?? .standard
        let defaultsB = UserDefaults(suiteName: suiteB) ?? .standard
        let defaultsLegacy = UserDefaults(suiteName: suiteLegacy) ?? .standard
        defer {
            defaultsA.removePersistentDomain(forName: suiteA)
            defaultsB.removePersistentDomain(forName: suiteB)
            defaultsLegacy.removePersistentDomain(forName: suiteLegacy)
        }

        let src = AppSettings(defaults: defaultsA)
        #expect(src.fullBleedArtwork)
        src.fullBleedArtwork = false

        let reloaded = AppSettings(defaults: defaultsA)
        #expect(!reloaded.fullBleedArtwork)

        let stats = ListeningStatsStore(storageURL: tempDir.appendingPathComponent("stats.json"))
        let exported = ReChordBackupCodec.exportSnapshot(settings: src, stats: stats)
        let data = try ReChordBackupCodec.encode(exported)
        let decoded = try ReChordBackupCodec.decode(data)

        let dst = AppSettings(defaults: defaultsB)
        #expect(dst.fullBleedArtwork)
        _ = ReChordBackupCodec.apply(decoded, to: dst, stats: ListeningStatsStore(storageURL: tempDir.appendingPathComponent("dst.json")))
        #expect(!dst.fullBleedArtwork)

        // Legacy v1 snapshot without "fullBleedArtwork" preserves default true
        var raw = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        if var settingsDict = raw["settings"] as? [String: Any] {
            settingsDict.removeValue(forKey: "fullBleedArtwork")
            raw["settings"] = settingsDict
        }
        let legacyData = try JSONSerialization.data(withJSONObject: raw)
        let legacyDecoded = try ReChordBackupCodec.decode(legacyData)
        let legacyDst = AppSettings(defaults: defaultsLegacy)
        _ = ReChordBackupCodec.apply(legacyDecoded, to: legacyDst, stats: ListeningStatsStore(storageURL: tempDir.appendingPathComponent("legacy.json")))
        #expect(legacyDst.fullBleedArtwork)
    }

    @Test("SearchHistoryStore deduplicates case-insensitively, caps at 30, separates queries, and persists")
    @MainActor
    func searchHistoryStoreBehaviorAndPersistence() {
        let suite = "rechord.search.history.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = SearchHistoryStore(defaults: defaults)
        #expect(store.entries.isEmpty)

        store.recordQuery("   ") // ignored
        #expect(store.entries.isEmpty)

        store.recordQuery("Daft Punk", nowMs: 1000)
        store.recordSong(sampleSong("vid-1", title: "Instant Crush"), nowMs: 2000)
        store.recordBrowse(
            type: .album,
            browseId: "MPREb_123",
            title: "Random Access Memories",
            subtitle: "Daft Punk",
            thumbnailURL: "https://example.com/ram.jpg",
            nowMs: 3000
        )
        // Re-recording query with different casing moves it to the top without duplicating
        store.recordQuery("daft punk", nowMs: 4000)

        #expect(store.entries.count == 3)
        #expect(store.entries.first?.type == .query)
        #expect(store.entries.first?.title == "daft punk")
        #expect(store.recentQueries.count == 1)
        #expect(store.entries[1].type == .album)
        #expect(store.entries[2].type == .song)

        // Reload from UserDefaults
        let reloaded = SearchHistoryStore(defaults: defaults)
        #expect(reloaded.entries.count == 3)
        #expect(reloaded.entries.first?.title == "daft punk")

        // Cap at 30 items
        for i in 1...35 {
            reloaded.recordQuery("query-\(i)", nowMs: Int64(5000 + i))
        }
        #expect(reloaded.entries.count == SearchHistoryStore.maxEntries)
        #expect(reloaded.entries.first?.title == "query-35")

        // Remove single entry and clearAll
        if let firstId = reloaded.entries.first?.id {
            reloaded.remove(id: firstId)
        }
        #expect(reloaded.entries.count == SearchHistoryStore.maxEntries - 1)

        reloaded.clearAll()
        #expect(reloaded.entries.isEmpty)
        #expect(SearchHistoryStore(defaults: defaults).entries.isEmpty)
    }

    @Test("PosterExpressiveMath sizes typography, emphasizes words, balances wrapping, clamps stack scale, and detects interludes")
    func posterExpressiveMathParity() {
        // 1. maxBaseFontSize bounds
        #expect(PosterExpressiveMath.maxBaseFontSize(width: 40, height: 60) == 14.0)
        #expect(PosterExpressiveMath.maxBaseFontSize(width: 40, height: 120) == 22.0)
        #expect(PosterExpressiveMath.maxBaseFontSize(width: 1000, height: 1000) == 116.0)
        let normalStage = PosterExpressiveMath.maxBaseFontSize(width: 340, height: 220)
        #expect(normalStage > 80.0 && normalStage <= 116.0)

        // 2. wordScales: first shortest >= 3 chars gets 1.55x; >= 9 gets 0.86x; >= 11 gets 0.74x; single word stays 1.0x
        #expect(PosterExpressiveMath.wordScales(for: ["Echoes"]) == [1.0])
        let scales = PosterExpressiveMath.wordScales(for: ["In", "the", "moonlight", "extraordinary", "sky"])
        // "the" is the first word with len >= 3 and len == 3 ("sky" is also 3, first wins)
        #expect(scales == [1.0, 1.55, 0.86, 0.74, 1.0])

        // 3. balancedPosterWrap avoids awkward orphans when splitting 4 equal words across 2 rows
        let rows = PosterExpressiveMath.balancedPosterWrap(
            wordWidths: [90, 90, 90, 90],
            space: 10,
            fitWidth: 300
        )
        // Greedy would put 3 on row 0 and orphan 1 on row 1; DP balances 2 + 2
        #expect(rows == [0, 0, 1, 1])

        // 4. binarySearchMaxFit converges tightly near threshold
        let fitted = PosterExpressiveMath.binarySearchMaxFit(minSize: 10, maxSize: 100, iterations: 10) { $0 <= 42.5 }
        #expect(fitted <= 42.5 && fitted >= 42.0)

        // 5. stackFitScale clamps within 0.35...1.0
        #expect(PosterExpressiveMath.stackFitScale(heights: [80, 80], holds: [1.0, 1.0], gap: 16, containerHeight: 200) == 1.0)
        let shrunk = PosterExpressiveMath.stackFitScale(heights: [150, 150], holds: [1.0, 1.0], gap: 20, containerHeight: 160)
        #expect(abs(shrunk - 0.5) < 0.01)
        let floored = PosterExpressiveMath.stackFitScale(heights: [500, 500], holds: [1.0, 1.0], gap: 20, containerHeight: 100)
        #expect(floored == 0.35)

        // 6. smootherStepFeatherStops monotonically decreases from 1.0 to 0.0
        let stops = PosterExpressiveMath.smootherStepFeatherStops(fadeStart: 0.58, steps: 10)
        #expect(stops.first?.location == 0.0 && stops.first?.opacity == 1.0)
        #expect(stops.last?.location == 1.0 && stops.last?.opacity == 0.0)
        for i in 1..<stops.count {
            #expect(stops[i].location >= stops[i - 1].location)
            #expect(stops[i].opacity <= stops[i - 1].opacity + 1e-9)
        }

        // 7. RTL detection & CJK sungLength
        #expect(PosterExpressiveMath.isRtlText("مرحبا بالعالم"))
        #expect(!PosterExpressiveMath.isRtlText("Hello world"))
        #expect(PosterExpressiveMath.sungLength("東京") == 6)
        #expect(PosterExpressiveMath.sungLength("Hi") == 2)

        // 8. Interlude detection for >= 4000 ms intro and mid-track gaps
        let entries = PosterExpressiveMath.prepareLines(lines: [
            LyricLine(timeMs: 6_000, text: "First line", sungUntilMs: 8_000),
            LyricLine(timeMs: 15_000, text: "Second line", sungUntilMs: 18_000),
        ])
        let ends: [Int64] = [8_000, 18_000]
        let enterAts = PosterExpressiveMath.enterTimes(for: entries)
        let interludes = PosterExpressiveMath.interludes(
            entries: entries,
            ends: ends,
            enterAts: enterAts,
            duet: false,
            rtl: false
        )
        #expect(interludes.count == 2)
        #expect(interludes[0].afterIndex == -1)
        #expect(interludes[1].afterIndex == 0)
    }

    @Test("StreamFormatProbe parses real FLAC/ALAC/WAV/AAC/Atmos/MP3 headers and rejects HTML or JSON error bodies")
    func streamFormatProbeVerification() {
        // 1. FLAC STREAMINFO: 24-bit / 96 kHz / 2ch
        var flac24_96 = Data([0x66, 0x4C, 0x61, 0x43, 0x80, 0x00, 0x00, 0x22]) // "fLaC" + last-block STREAMINFO len 34
        flac24_96.append(contentsOf: [UInt8](repeating: 0, count: 10)) // min/max block & frame sizes
        // 20-bit sampleRate (96000 = 0x17700), 3-bit channels-1 (1), 5-bit bps-1 (23 = 0x17), 36-bit totalSamples
        let sr96: UInt32 = 96_000
        let b0 = UInt8((sr96 >> 12) & 0xFF)
        let b1 = UInt8((sr96 >> 4) & 0xFF)
        let b2 = UInt8(((sr96 & 0x0F) << 4) | (1 << 1) | ((23 >> 4) & 0x01))
        let b3 = UInt8((23 & 0x0F) << 4)
        flac24_96.append(contentsOf: [b0, b1, b2, b3, 0, 0, 0, 0])
        flac24_96.append(contentsOf: [UInt8](repeating: 0, count: 16)) // MD5
        let probedFlacHiRes = StreamFormatProbe.probe(data: flac24_96)
        #expect(probedFlacHiRes?.codecName == "FLAC")
        #expect(probedFlacHiRes?.isLossless == true)
        #expect(probedFlacHiRes?.sampleRateHz == 96_000)
        #expect(probedFlacHiRes?.bitDepth == 24)
        #expect(probedFlacHiRes?.channelCount == 2)

        // 2. FLAC STREAMINFO: 16-bit / 44.1 kHz / 2ch
        var flac16_44 = Data([0x66, 0x4C, 0x61, 0x43, 0x80, 0x00, 0x00, 0x22])
        flac16_44.append(contentsOf: [UInt8](repeating: 0, count: 10))
        let sr44: UInt32 = 44_100
        flac16_44.append(contentsOf: [
            UInt8((sr44 >> 12) & 0xFF),
            UInt8((sr44 >> 4) & 0xFF),
            UInt8(((sr44 & 0x0F) << 4) | (1 << 1) | ((15 >> 4) & 0x01)),
            UInt8((15 & 0x0F) << 4),
            0, 0, 0, 0,
        ])
        flac16_44.append(contentsOf: [UInt8](repeating: 0, count: 16))
        let probedFlacCD = StreamFormatProbe.probe(data: flac16_44)
        #expect(probedFlacCD?.codecName == "FLAC")
        #expect(probedFlacCD?.isLossless == true)
        #expect(probedFlacCD?.sampleRateHz == 44_100)
        #expect(probedFlacCD?.bitDepth == 16)

        // 3. MP4 with ALAC box + ALACSpecificConfig (24-bit / 48 kHz / 2ch)
        var alacMP4 = Data([0x00, 0x00, 0x00, 0x18])
        alacMP4.append(contentsOf: "ftypM4A ".utf8)
        alacMP4.append(contentsOf: [0, 0, 0, 0])
        alacMP4.append(contentsOf: "M4A ".utf8)
        alacMP4.append(contentsOf: [0x00, 0x00, 0x00, 0x24])
        alacMP4.append(contentsOf: "alac".utf8)
        alacMP4.append(contentsOf: [0, 0, 0, 0]) // fullbox version/flags
        alacMP4.append(contentsOf: [0x00, 0x00, 0x10, 0x00]) // frameLength = 4096
        alacMP4.append(contentsOf: [0x00, 24, 40, 10, 14, 2]) // compatibleVersion, bitDepth=24, pb, mb, kb, numChannels=2
        alacMP4.append(contentsOf: [0x00, 0xFF, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]) // maxRun, maxFrameBytes, avgBitRate
        alacMP4.append(contentsOf: [0x00, 0x00, 0xBB, 0x80]) // sampleRate = 48000
        let probedAlac = StreamFormatProbe.probe(data: alacMP4)
        #expect(probedAlac?.codecName == "ALAC")
        #expect(probedAlac?.isLossless == true)
        #expect(probedAlac?.bitDepth == 24)
        #expect(probedAlac?.sampleRateHz == 48_000)
        #expect(probedAlac?.channelCount == 2)

        // 4. MP4 with mp4a (AAC) MUST report lossy AAC, never lossless
        var aacMP4 = Data([0x00, 0x00, 0x00, 0x14])
        aacMP4.append(contentsOf: "ftypisom".utf8)
        aacMP4.append(contentsOf: [0, 0, 0, 0])
        aacMP4.append(contentsOf: "mp4a".utf8)
        let probedAac = StreamFormatProbe.probe(data: aacMP4, contentType: "audio/mp4")
        #expect(probedAac?.codecName == "AAC")
        #expect(probedAac?.isLossless == false)

        // 5. MP4 with ec-3 (Dolby Atmos / E-AC-3)
        var atmosMP4 = Data([0x00, 0x00, 0x00, 0x14])
        atmosMP4.append(contentsOf: "ftypmp42".utf8)
        atmosMP4.append(contentsOf: [0, 0, 0, 0])
        atmosMP4.append(contentsOf: "ec-3".utf8)
        let probedAtmos = StreamFormatProbe.probe(data: atmosMP4)
        #expect(probedAtmos?.isDolbyAtmos == true)
        #expect(probedAtmos?.isLossless == false)

        // 6. WAV 24-bit / 48 kHz
        var wav = Data("RIFF".utf8)
        wav.append(contentsOf: [0x24, 0x00, 0x00, 0x00])
        wav.append(contentsOf: "WAVEfmt ".utf8)
        wav.append(contentsOf: [16, 0, 0, 0, 1, 0, 2, 0]) // PCM, 2ch
        wav.append(contentsOf: [0x80, 0xBB, 0x00, 0x00]) // 48000 Hz
        wav.append(contentsOf: [0x00, 0x65, 0x04, 0x00, 6, 0, 24, 0]) // byteRate, blockAlign=6, bits=24
        let probedWav = StreamFormatProbe.probe(data: wav)
        #expect(probedWav?.codecName == "WAV")
        #expect(probedWav?.isLossless == true)
        #expect(probedWav?.sampleRateHz == 48_000)
        #expect(probedWav?.bitDepth == 24)

        // 7. ID3 MP3
        let mp3 = Data("ID3\u{03}\u{00}\u{00}\u{00}\u{00}\u{00}\u{00}padding_bytes".utf8)
        let probedMp3 = StreamFormatProbe.probe(data: mp3)
        #expect(probedMp3?.codecName == "MP3")
        #expect(probedMp3?.isLossless == false)

        // 8. HTML / JSON error bodies MUST return nil even if URL ends in .flac
        let htmlErr = Data("<!DOCTYPE html><html><body>403 Forbidden</body></html>".utf8)
        let jsonErr = Data(#"{"error":"rate limited","status":429}"#.utf8)
        let flacURL = URL(string: "https://cdn.example.com/track.flac")
        #expect(StreamFormatProbe.probe(data: htmlErr, contentType: "audio/flac", url: flacURL) == nil)
        #expect(StreamFormatProbe.probe(data: jsonErr, contentType: "audio/flac", url: flacURL) == nil)
    }

    @Test("PlaybackAudioFormat.qualityTier classifies Upgrading, Hi-Res Lossless, Lossless, Dolby Atmos, High Quality, and hidden low-bitrate lossy")
    func audioQualityTierClassification() {
        let hiRes24 = PlaybackAudioFormat(codecName: "FLAC", sourceSampleRateHz: 48_000, sourceBitDepth: 24)
        #expect(hiRes24.qualityTier(isUpgrading: false) == .hiResLossless)
        #expect(hiRes24.qualityTier(isUpgrading: true) == .upgrading)

        let hiRes96 = PlaybackAudioFormat(codecName: "ALAC", sourceSampleRateHz: 96_000, sourceBitDepth: 16)
        #expect(hiRes96.qualityTier(isUpgrading: false) == .hiResLossless)

        let cdLossless = PlaybackAudioFormat(codecName: "FLAC", sourceSampleRateHz: 44_100, sourceBitDepth: 16)
        #expect(cdLossless.qualityTier(isUpgrading: false) == .lossless)

        let atmos = PlaybackAudioFormat(codecName: "E-AC-3", sourceSampleRateHz: 48_000, sourceBitDepth: 16, bitrateKbps: 768, isDolbyAtmos: true)
        #expect(atmos.qualityTier(isUpgrading: false) == .dolbyAtmos)

        let highAac = PlaybackAudioFormat(codecName: "AAC", sourceSampleRateHz: 44_100, sourceBitDepth: 16, bitrateKbps: 320)
        #expect(highAac.qualityTier(isUpgrading: false) == .highQuality)

        let highMp3 = PlaybackAudioFormat(codecName: "MP3", sourceSampleRateHz: 44_100, sourceBitDepth: 16, bitrateKbps: 256)
        #expect(highMp3.qualityTier(isUpgrading: false) == .highQuality)

        let lowAac = PlaybackAudioFormat(codecName: "AAC", sourceSampleRateHz: 44_100, sourceBitDepth: 16, bitrateKbps: 128)
        #expect(lowAac.qualityTier(isUpgrading: false) == .none)
        #expect(PlaybackAudioFormat.empty.qualityTier(isUpgrading: false) == .none)
    }

    @Test("VinylTonearmGeometry matches Android RecordGeometry proportions, top-flush portrait disc, and maxDiscBottom cap")
    func vinylLabelAndGrooveRatios() {
        let fullStage = SkinSize(width: 402, height: 874)
        let geo = VinylTonearmGeometry(
            stageSize: fullStage,
            landscape: false,
            fullDisc: false,
            mountTopInset: 62,
            maxDiscBottom: 568
        )
        #expect(abs(geo.labelRadius - geo.platterRadius * 0.516) < 1e-6)
        #expect(abs(geo.innerGrooveRadius - geo.platterRadius * 0.565) < 1e-6)
        #expect(abs(geo.outerGrooveRadius - geo.platterRadius * 0.952) < 1e-6)
        // Android portrait RecordGeometry: large 0.703*w disc starting flush at y = 0, cropped off left edge
        #expect(abs(geo.platterRadius - fullStage.width * 0.703) < 0.5)
        #expect(abs(geo.platterCenter.y - geo.platterRadius) < 1e-6)
        #expect(geo.platterCenter.x - geo.platterRadius < 0)
        #expect(abs(geo.armLength - geo.platterRadius * 1.39) < 1e-6)
        #expect(geo.pivot.y > 62)

        // Tighter maxDiscBottom caps the portrait disc cleanly above Track Name
        let capped = VinylTonearmGeometry(
            stageSize: fullStage,
            landscape: false,
            fullDisc: false,
            mountTopInset: 62,
            maxDiscBottom: 460
        )
        #expect(abs(capped.platterRadius - 230.0) < 1e-6)
        #expect(abs(capped.platterCenter.y + capped.platterRadius - 460.0) < 1e-6)
    }

    @Test("LyricsLineResolver swaps primary/secondary cleanly and PosterExpressiveMath carries subText & subAlpha")
    func posterRomanizationResolutionAndPrepareLines() {
        let original = [
            LyricLine(
                id: 0,
                timeMs: 1_000,
                text: "夜に駆ける",
                background: LyricLine(id: 100, timeMs: 1_500, text: "ほら", alignment: .end)
            ),
            LyricLine(id: 1, timeMs: 4_000, text: "Yeah"),
        ]
        let romanized = [
            LyricLine(
                id: 0,
                timeMs: 1_000,
                text: "Yoru ni kakeru",
                background: LyricLine(id: 100, timeMs: 1_500, text: "Hora", alignment: .end)
            ),
            LyricLine(id: 1, timeMs: 4_000, text: "Yeah"),
        ]

        let noSec = LyricsLineResolver.resolve(original: original, activeSecondary: nil, swap: true)
        #expect(noSec.primary == original)
        #expect(noSec.subLines == nil)

        let defRes = LyricsLineResolver.resolve(original: original, activeSecondary: romanized, swap: false)
        #expect(defRes.primary == original)
        #expect(defRes.subLines == romanized)

        let swapRes = LyricsLineResolver.resolve(original: original, activeSecondary: romanized, swap: true)
        #expect(swapRes.primary == romanized)
        #expect(swapRes.subLines == original)

        let entries = PosterExpressiveMath.prepareLines(
            lines: defRes.primary,
            subLines: defRes.subLines,
            subAlpha: 0.74
        )
        #expect(entries.count == 3) // Lead 0, Background 0, Lead 1
        #expect(entries[0].line.text == "夜に駆ける")
        #expect(entries[0].subText == "Yoru ni kakeru")
        #expect(abs(entries[0].subAlpha - 0.74) < 1e-9)
        #expect(entries[1].isBackground)
        #expect(entries[1].line.text == "ほら")
        #expect(entries[1].subText == "Hora")
        // Identical subText ("Yeah" == "Yeah") must be suppressed
        #expect(entries[2].line.text == "Yeah")
        #expect(entries[2].subText == nil)
    }

    @Test("AppSettings autoRomanizeLyrics & swapTranslatedLyrics default, persist, and round-trip in v1 backups")
    @MainActor
    func lyricsRomanizationSettingsPersistenceAndBackup() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rechord-rom-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteSrc = "rechord.rom.src.\(UUID().uuidString)"
        let suiteDst = "rechord.rom.dst.\(UUID().uuidString)"
        let defaultsSrc = UserDefaults(suiteName: suiteSrc) ?? .standard
        let defaultsDst = UserDefaults(suiteName: suiteDst) ?? .standard
        defer {
            defaultsSrc.removePersistentDomain(forName: suiteSrc)
            defaultsDst.removePersistentDomain(forName: suiteDst)
        }

        let src = AppSettings(defaults: defaultsSrc)
        // Fresh-install defaults match Android
        #expect(src.autoRomanizeLyrics == true)
        #expect(src.swapTranslatedLyrics == false)

        src.autoRomanizeLyrics = false
        src.swapTranslatedLyrics = true
        let reloaded = AppSettings(defaults: defaultsSrc)
        #expect(reloaded.autoRomanizeLyrics == false)
        #expect(reloaded.swapTranslatedLyrics == true)

        let stats = ListeningStatsStore(storageURL: tempDir.appendingPathComponent("stats.json"))
        let exported = ReChordBackupCodec.exportSnapshot(settings: src, stats: stats)
        let encoded = try ReChordBackupCodec.encode(exported)
        let decoded = try ReChordBackupCodec.decode(encoded)

        let dst = AppSettings(defaults: defaultsDst)
        let dstStats = ListeningStatsStore(storageURL: tempDir.appendingPathComponent("dst_stats.json"))
        _ = ReChordBackupCodec.apply(decoded, to: dst, stats: dstStats)
        #expect(dst.autoRomanizeLyrics == false)
        #expect(dst.swapTranslatedLyrics == true)
    }

    @Test("TapeReelsGeometry matches Android portrait corner/bottom anchors and preserves landscape unclipped transport")
    func tapeDeckWidenedEndGapsAndUnclippedTransport() {
        let portraitStage = SkinSize(width: 402, height: 874)
        let maxBottom = 568.0
        let portrait = TapeReelsGeometry(stageSize: portraitStage, layout: .portrait, maxBottom: maxBottom)
        // Supply reel sits flush in the upper-right corner (y = radius, cropped off right edge)
        #expect(abs(portrait.supply.y - portrait.radius) < 1e-6)
        #expect(portrait.supply.x + portrait.radius > portraitStage.width)
        // Take-up reel sits directly above Track Name on the lower-left (bottom == maxBottom, cropped off left edge)
        #expect(abs((portrait.takeUp.y + portrait.radius) - maxBottom) < 1e-6)
        #expect(portrait.takeUp.x - portrait.radius < 0)
        // Reels never overlap each other
        #expect(portrait.takeUp.distance(to: portrait.supply) >= portrait.radius * 2.04 - 1e-4)

        for mode in [TapeReelLayoutMode.level, .staggered, .cropped] {
            let size = SkinSize(width: 420, height: 340)
            let geo = TapeReelsGeometry(stageSize: size, layout: mode)
            #expect(geo.hasTransport)
            #expect(geo.takeUp.distance(to: geo.supply) >= geo.radius * 2.0)
            // Transport pinch roller stays strictly inside bottom edge with margin
            if let pinch = geo.pinch {
                #expect(pinch.y + geo.pinchRadius <= size.height - 7.5)
            }
            if mode == .level || mode == .staggered {
                // Whole-reel modes keep positive breathing clearance on both left and right ends
                #expect(geo.supply.x - geo.radius > 0)
                #expect(geo.takeUp.x + geo.radius < size.width)
            }
        }
    }

    @Test("QueueBuilder prefers music over videos, deduplicates recordings across IDs, and caps per-artist repetition")
    func queueBuilderMusicOnlyDedupeAndCaps() {
        let seed = Song(videoId: "s0", title: "Blinding Lights", artist: "The Weeknd", isVideo: false)
        let dupVideoSameRecording = Song(videoId: "v0", title: "Blinding Lights (Official Music Video)", artist: "The Weeknd", isVideo: true)
        let dupReversedArtists = Song(videoId: "a0", title: "Save Your Tears", artist: "Ariana Grande & The Weeknd", isVideo: false)
        let dupReversedArtists2 = Song(videoId: "a1", title: "Save Your Tears (Official Audio)", artist: "The Weeknd, Ariana Grande", isVideo: false)
        let otherVideo = Song(videoId: "v1", title: "Starboy (Official Video)", artist: "The Weeknd", isVideo: true)
        let otherMusic1 = Song(videoId: "m1", title: "After Hours", artist: "Other Artist", isVideo: false)
        let otherMusic2 = Song(videoId: "m2", title: "Faith", artist: "Other Artist", isVideo: false)
        let otherMusic3 = Song(videoId: "m3", title: "Hardest To Love", artist: "Other Artist", isVideo: false)

        let built = QueueBuilder.extend(
            existing: [seed],
            candidates: [
                dupVideoSameRecording,
                dupReversedArtists,
                dupReversedArtists2,
                otherVideo,
                otherMusic1,
                otherMusic2,
                otherMusic3,
            ],
            limit: 10,
            preferVideos: false
        )

        // All videos filtered out when preferVideos == false; same recording deduped; non-seed artist capped at 2
        #expect(built.allSatisfy { !$0.isVideo })
        #expect(built.map(\.videoId) == ["a0", "m1", "m2"])

        var state = QueueEngine.startContext(songs: [seed])
        state = QueueEngine.appendAutoplay(built, in: state)
        #expect(state.items.count == 4)
        #expect(state.items[1].queueTier == .autoplay)
        #expect(state.items[3].queueTier == .autoplay)
    }

    @Test("PlaybackAudioFormat technicalBadgeText and nerdStatsSummary cover standard, lossless, hi-res, and empty formats")
    func playbackAudioFormatBadgeAndNerdStats() {
        let hiRes = PlaybackAudioFormat(
            codecName: "FLAC",
            sourceSampleRateHz: 96_000,
            outputSampleRateHz: 96_000,
            sourceBitDepth: 24,
            outputBitDepth: 24,
            bitrateKbps: 2850,
            channelCount: 2,
            routeKind: .usbDAC,
            outputPortName: "FiiO KA17"
        )
        #expect(hiRes.qualityTier() == .hiResLossless)
        #expect(hiRes.technicalBadgeText == "FLAC · 24-bit · 96 kHz")
        let hiResStats = hiRes.nerdStatsSummary(fidelityScore: 100)
        #expect(hiResStats == "FLAC · 24-bit · 96.0 kHz · 2850 kbps · Stereo → FiiO KA17 (100/100)")

        let standardYT = PlaybackAudioFormat(
            codecName: "AAC",
            sourceSampleRateHz: 44_100,
            bitrateKbps: 128,
            channelCount: 2,
            routeKind: .speaker,
            outputPortName: "iPhone Speaker"
        )
        #expect(standardYT.qualityTier() == .none)
        #expect(standardYT.technicalBadgeText == "AAC · 128 kbps")
        let ytStats = standardYT.nerdStatsSummary()
        #expect(ytStats == "AAC · 44.1 kHz · 128 kbps · Stereo → iPhone Speaker")
        #expect(ytStats?.contains("—") == false)

        let empty = PlaybackAudioFormat.empty
        #expect(empty.qualityTier() == .none)
        #expect(empty.technicalBadgeText == nil)
        #expect(empty.nerdStatsSummary() == nil)
    }

    @Test("Local Music models match Android labels, scan modes, and localization keys")
    func localMusicAndroidParityModels() throws {
        // Scan mode Codable round-trip
        for mode in LocalMusicScanMode.allCases {
            let encoded = try JSONEncoder().encode(mode)
            let decoded = try JSONDecoder().decode(LocalMusicScanMode.self, from: encoded)
            #expect(decoded == mode)
        }
        #expect(LocalMusicScanMode.notConfigured.rawValue == "notConfigured")
        #expect(LocalMusicScanMode.allFolders.rawValue == "allFolders")
        #expect(LocalMusicScanMode.specificFolders.rawValue == "specificFolders")

        // Layout names & keys match Android ("Menu" / "Tabs")
        #expect(LocalMusicLayout.hub.displayName == "Menu")
        #expect(LocalMusicLayout.hub.localizationKey == "local_music_layout_hub")
        #expect(LocalMusicLayout.tabs.displayName == "Tabs")
        #expect(LocalMusicLayout.tabs.localizationKey == "local_music_layout_tabs")

        // Ignore leading articles names & keys match Android ("Off" / "The" / "The, A, An")
        #expect(LocalIgnoreArticlesMode.none.displayName == "Off")
        #expect(LocalIgnoreArticlesMode.none.localizationKey == "local_ignore_articles_off")
        #expect(LocalIgnoreArticlesMode.the.displayName == "The")
        #expect(LocalIgnoreArticlesMode.the.localizationKey == "local_ignore_articles_the")
        #expect(LocalIgnoreArticlesMode.common.displayName == "The, A, An")
        #expect(LocalIgnoreArticlesMode.common.localizationKey == "local_ignore_articles_all")

        // All 12 Local Music categories have unique non-empty localization keys
        let categoryKeys = LocalMusicCategory.allCases.map(\.localizationKey)
        #expect(categoryKeys.count == 12)
        #expect(categoryKeys.allSatisfy { !$0.isEmpty })
        #expect(Set(categoryKeys).count == 12)
        #expect(LocalMusicCategory.hiRes.localizationKey == "local_tab_hi_res")
        #expect(LocalMusicCategory.albumArtists.localizationKey == "local_album_artists")
        #expect(LocalMusicCategory.recentlyAdded.localizationKey == "local_recently_added")
        #expect(LocalMusicCategory.recentlyPlayed.localizationKey == "local_recently_played")
        #expect(LocalMusicCategory.mostPlayed.localizationKey == "local_most_played")
    }
}
