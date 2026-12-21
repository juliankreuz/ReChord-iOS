import Foundation
import Testing
@testable import ReChordCore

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

    @Test("USB DAC in Pure Path with volume below 100% deducts software attenuation points")
    func usbDacVolumeAttenuation() {
        let assessment = AudioFidelity.assess(AudioFidelity.Inputs(
            routeKind: .usbDAC,
            outputPortName: "FiiO KA17",
            sourceSampleRateHz: 96_000,
            outputSampleRateHz: 96_000,
            sourceBitDepth: 24,
            outputBitDepth: 32,
            dspBypassed: true,
            systemOutputVolume: 0.75,
            purePathRequested: true
        ))

        #expect(assessment.score == 96)
        #expect(assessment.verification == .modified)
        #expect(!assessment.isBitPerfectCandidate)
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

    @Test("4-tier queue preserves Play Next before Context and Add to Queue before Autoplay")
    func fourTierQueueOrdering() {
        let songs = (1...3).map { sampleSong("ctx-\($0)") }
        var state = QueueEngine.startContext(songs: songs, startIndex: 0)
        state = QueueEngine.playNext(sampleSong("next-1"), in: state)
        state = QueueEngine.playNext(sampleSong("next-2"), in: state)
        state = QueueEngine.addToQueue(sampleSong("append-1"), in: state)

        let ids = state.items.map(\.videoId)
        #expect(ids == ["ctx-1", "next-1", "next-2", "ctx-2", "ctx-3", "append-1"])
        #expect(state.items[1].queueTier == .userQueue)
        #expect(state.items[2].queueTier == .userQueue)
        #expect(state.items[5].queueTier == .appendQueue)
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

    @Test("VinylPlatterPhysics preserves phase on pause and VinylTonearmGeometry round-trips progress")
    func vinylPhysicsAndTonearmGeometry() {
        var physics = VinylPlatterPhysics()
        for _ in 0..<60 {
            physics.step(dt: 1.0 / 60.0, isPlaying: true)
        }
        let angleBeforePause = physics.angleDegrees
        #expect(angleBeforePause > 15.0)
        #expect(physics.angularVelocityDegPerSec > 35.0)

        // Pausing must coast forward gently without ever snapping back to 0°
        for _ in 0..<90 {
            physics.step(dt: 1.0 / 60.0, isPlaying: false)
        }
        #expect(physics.angleDegrees >= angleBeforePause)
        #expect(physics.angularVelocityDegPerSec < 5.0)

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
            for p in stride(from: 0.0, through: 1.0, by: 0.25) {
                let pts = geo.tapeRibbonPoints(progress: p)
                #expect(pts.count >= 5)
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
}
