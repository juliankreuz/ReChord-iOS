// ReChordCoreTests — Unit tests for ReChord v1.32.4 parity features:
// AddonUrlCodec, FavoriteLocalArtist, AutomixModels, SmartQueueOrderer,
// TrackMatcher video fallback & query cleaning, and ReChordBackupCodec v1 round-trip.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Testing
@testable import ReChordCore

@Suite("ReChord v1.32.4 Core Parity")
struct UpstreamV1324ParityTests {

    // MARK: - AddonUrlCodec (Android #127 Parity)

    @Test("AddonUrlCodec encodes/decodes share codes, share links, fragments, query params, and JSON payloads")
    func addonUrlCodecRoundTrip() {
        let baseURL = "https://music-addon.example.com/api/v1"
        let code = AddonUrlCodec.encode(baseURL)
        #expect(!code.isEmpty)
        #expect(!code.contains("=")) // unpadded base64url
        #expect(AddonUrlCodec.decode(code) == baseURL)

        let shareLink = AddonUrlCodec.encodeShareLink(baseURL)
        #expect(shareLink == "rechord-addon://\(code)")
        #expect(AddonUrlCodec.decode(shareLink) == baseURL)
        #expect(AddonUrlCodec.resolve(shareLink) == baseURL)

        // Legacy share link scheme and web fragment/query link formats
        #expect(AddonUrlCodec.decode("bitchord-addon://\(code)") == baseURL)
        #expect(AddonUrlCodec.decode("https://rechord.app/import#\(code)") == baseURL)
        #expect(AddonUrlCodec.decode("https://rechord.app/import?foo=1&c=\(code)#ignored") == baseURL)

        // Raw JSON snippets (both "url" and "baseUrl" keys)
        #expect(AddonUrlCodec.decode(#"{"url":"https://one.example.com"}"#) == "https://one.example.com")
        #expect(AddonUrlCodec.decode(#"{"baseUrl":"https://two.example.com/addon"}"#) == "https://two.example.com/addon")

        // Standard padded base64 with '+' and '/' plus percent-encoding
        let stdBase64 = Data(#"{"url":"https://plus.example.com/?a=1+2"}"#.utf8).base64EncodedString()
        #expect(AddonUrlCodec.decode(stdBase64) == "https://plus.example.com/?a=1+2")
        let percentEncoded = stdBase64.replacingOccurrences(of: "=", with: "%3D")
        #expect(AddonUrlCodec.decode("https://rechord.app/#\(percentEncoded)") == "https://plus.example.com/?a=1+2")

        // Rejects unsafe schemes and leaves plain URLs untouched via resolve(_:)
        let fileBlob = Data(#"{"url":"file:///etc/passwd"}"#.utf8).base64EncodedString()
        let jsBlob = Data(#"{"url":"javascript:alert(1)"}"#.utf8).base64EncodedString()
        #expect(AddonUrlCodec.decode(fileBlob) == nil)
        #expect(AddonUrlCodec.decode(jsBlob) == nil)
        #expect(AddonUrlCodec.decode(baseURL) == nil)
        #expect(AddonUrlCodec.resolve(baseURL) == baseURL)
    }

    // MARK: - FavoriteLocalArtist (Android #136 Parity)

    @Test("FavoriteLocalArtist validates IDs, deduplicates, toggles newest-first, and round-trips JSON")
    func favoriteLocalArtistHelpers() {
        #expect(FavoriteLocalArtist.isValidArtistBrowseId("artist::Daft Punk") == true)
        #expect(FavoriteLocalArtist.isValidArtistBrowseId("albumArtist::Miles Davis") == true)
        #expect(FavoriteLocalArtist.isValidArtistBrowseId("local_artist:Radiohead") == true)
        #expect(FavoriteLocalArtist.isValidArtistBrowseId("local_album_artist:Boards of Canada") == true)
        #expect(FavoriteLocalArtist.isValidArtistBrowseId("artist::") == false)
        #expect(FavoriteLocalArtist.isValidArtistBrowseId("album::Random Access Memories") == false)
        #expect(FavoriteLocalArtist.isValidArtistBrowseId("   ") == false)

        let a = FavoriteLocalArtist(browseId: "artist::Daft Punk", title: "Daft Punk")
        let b = FavoriteLocalArtist(browseId: "albumArtist::Miles Davis", title: "Miles Davis")
        let bad = FavoriteLocalArtist(browseId: "invalid::Foo", title: "Foo")
        let blank = FavoriteLocalArtist(browseId: "artist::Empty", title: "   ")

        let sanitized = FavoriteLocalArtist.sanitize([a, bad, a, blank, b])
        #expect(sanitized == [a, b])

        var list: [FavoriteLocalArtist] = []
        list = FavoriteLocalArtist.toggled(in: list, artist: a)
        #expect(list == [a])
        list = FavoriteLocalArtist.toggled(in: list, artist: b)
        #expect(list == [b, a]) // newest first
        list = FavoriteLocalArtist.toggled(in: list, artist: a)
        #expect(list == [b]) // removed on second toggle

        let encoded = FavoriteLocalArtist.encodeJSONString([b, a])
        let decoded = FavoriteLocalArtist.decodeJSONString(encoded)
        #expect(decoded == [b, a])
        #expect(FavoriteLocalArtist.decodeJSONString("not-json") == [])
    }

    // MARK: - AutomixModels Live Phases

    @Test("AutomixLiveStatus resolves fade and loop phases accurately")
    func automixLiveStatusPhases() {
        let bassSwap = AutomixLiveStatus.resolveFade(
            progress: 0.50,
            style: .djBlend,
            preset: .clubBlend,
            bassSwap: true,
            bassSwapFraction: 0.5,
            filterActive: false,
            vocalClash: 0.1,
            loudnessActive: true,
            outgoingBpm: 122.4,
            incomingBpm: 124.2,
            harmonicMatch: true
        )
        #expect(bassSwap.phase == .swappingBass)
        #expect(bassSwap.bassSwapActive == true)
        #expect(bassSwap.hasTempoRamp == true)
        #expect(bassSwap.outgoingBpm == 122)
        #expect(bassSwap.incomingBpm == 124)
        #expect(bassSwap.harmonicMatch == true)

        let handingOver = AutomixLiveStatus.resolveFade(
            progress: 0.85,
            style: .equalPowerFade,
            preset: .fade,
            bassSwap: false,
            filterActive: false,
            vocalClash: 0.0,
            loudnessActive: false,
            outgoingBpm: 120,
            incomingBpm: 120,
            harmonicMatch: false
        )
        #expect(handingOver.phase == .handingOver)
        #expect(handingOver.hasTempoRamp == false)

        let vocalClear = AutomixLiveStatus.resolveFade(
            progress: 0.40,
            style: .equalPowerFade,
            preset: .smooth,
            bassSwap: false,
            filterActive: false,
            vocalClash: 0.65,
            loudnessActive: false,
            outgoingBpm: 100,
            incomingBpm: 102,
            harmonicMatch: false
        )
        #expect(vocalClear.phase == .clearingVocals)

        let filterSweep = AutomixLiveStatus.resolveFade(
            progress: 0.30,
            style: .djFilter,
            preset: .rise,
            bassSwap: false,
            filterActive: true,
            vocalClash: 0.0,
            loudnessActive: false,
            outgoingBpm: 126,
            incomingBpm: 128,
            harmonicMatch: true
        )
        #expect(filterSweep.phase == .filterSweep)
        #expect(filterSweep.filterActive == true)

        let loopEarly = AutomixLiveStatus.resolveLoop(
            mixSeconds: 1.0,
            rampStartSeconds: 3.0,
            swapSeconds: 6.0,
            exitStartSeconds: 9.0,
            releaseSeconds: 12.0,
            outgoingBpm: 124,
            incomingBpm: 128,
            harmonicMatch: true
        )
        #expect(loopEarly.phase == .loopingBeat)

        let loopRamp = AutomixLiveStatus.resolveLoop(
            mixSeconds: 4.0,
            rampStartSeconds: 3.0,
            swapSeconds: 6.5,
            exitStartSeconds: 9.0,
            releaseSeconds: 12.0,
            outgoingBpm: 124,
            incomingBpm: 128,
            harmonicMatch: true
        )
        #expect(loopRamp.phase == .rampingTempo)

        let loopSwap = AutomixLiveStatus.resolveLoop(
            mixSeconds: 6.4,
            rampStartSeconds: 3.0,
            swapSeconds: 6.5,
            exitStartSeconds: 9.0,
            releaseSeconds: 12.0,
            outgoingBpm: 124,
            incomingBpm: 128,
            harmonicMatch: true
        )
        #expect(loopSwap.phase == .swappingBass)
    }

    // MARK: - SmartQueueOrderer (Android #133 Parity)

    @Test("SmartQueueOrderer folds tempo octaves, scores harmonic compatibility, and orders by flow")
    func smartQueueOrdererBehavior() {
        #expect(abs(SmartQueueOrderer.alignTempoOctave(outgoingBpm: 140, incomingBpm: 70) - 140) < 0.01)
        #expect(abs(SmartQueueOrderer.alignTempoOctave(outgoingBpm: 72, incomingBpm: 144) - 72) < 0.01)

        // Camelot / Circle-of-fifths harmonic scoring
        #expect(SmartQueueOrderer.harmonicCompatibilityScore("C major", "C major") == 1.0)
        #expect(SmartQueueOrderer.areHarmonicallyCompatible("C major", "G major") == true)
        #expect(SmartQueueOrderer.areHarmonicallyCompatible("C major", "A minor") == true)
        #expect(SmartQueueOrderer.areHarmonicallyCompatible("C major", "F# major") == false)

        let anchor = SmartQueueTrackAnalysis(bpm: 120, key: "C major", keyConfidence: 0.9)
        let clashFar = SmartQueueOrderer.Entry(
            item: "far",
            analysis: SmartQueueTrackAnalysis(bpm: 168, key: "F# major", keyConfidence: 0.9)
        )
        let closeMatch = SmartQueueOrderer.Entry(
            item: "close",
            analysis: SmartQueueTrackAnalysis(bpm: 121, key: "G major", keyConfidence: 0.9)
        )
        let midMatch = SmartQueueOrderer.Entry(
            item: "mid",
            analysis: SmartQueueTrackAnalysis(bpm: 124, key: "D major", keyConfidence: 0.9)
        )
        let unanalyzed = SmartQueueOrderer.Entry(item: "un", analysis: nil)

        let ordered = SmartQueueOrderer.order(anchor: anchor, upcoming: [clashFar, unanalyzed, midMatch, closeMatch])
        #expect(ordered.first == "close")
        #expect(ordered.last == "un") // unanalyzed stays at the end in relative order
    }

    // MARK: - TrackMatcher Video Fallback & Query Cleaning

    @Test("TrackMatcher cleans titleQuery and matches YouTube video fallbacks within 90s tolerance")
    func trackMatcherVideoFallbackAndTitleQuery() {
        let target = TrackMatcher.Target(
            title: "Midnight City (Official Video)",
            artist: "M83",
            durationSeconds: 243
        )
        let cleaned = TrackMatcher.titleQuery(target)
        #expect(cleaned.lowercased().contains("midnight city"))
        #expect(!cleaned.lowercased().contains("official video"))

        let videoCandidate = TrackMatcher.Candidate(
            id: "ytvid1",
            title: "M83 - Midnight City (Official Music Video)",
            artist: "M83VEVO",
            durationSeconds: 288 // +45s intro/outro within 90s video tolerance
        )
        let tooLongVideo = TrackMatcher.Candidate(
            id: "ytvid2",
            title: "M83 - Midnight City (1 Hour Loop)",
            artist: "M83",
            durationSeconds: 3600
        )
        let coverVideo = TrackMatcher.Candidate(
            id: "ytvid3",
            title: "Midnight City (Acoustic Cover)",
            artist: "Random Cover Channel",
            durationSeconds: 245
        )

        let matched = TrackMatcher.bestVideoFallback(
            candidates: [tooLongVideo, coverVideo, videoCandidate],
            target: target
        )
        #expect(matched?.id == "ytvid1")
    }

    // MARK: - Backup Codec v1 Round-Trip (Automix + Favorite Local Artists)

    @Test("ReChordBackupCodec v1 round-trips Automix settings and favoriteLocalArtists")
    @MainActor
    func backupRoundTripV1324Settings() throws {
        let suiteA = "rechord.v1324.backup.a.\(UUID().uuidString)"
        let suiteB = "rechord.v1324.backup.b.\(UUID().uuidString)"
        let defaultsA = UserDefaults(suiteName: suiteA) ?? .standard
        let defaultsB = UserDefaults(suiteName: suiteB) ?? .standard
        defer {
            defaultsA.removePersistentDomain(forName: suiteA)
            defaultsB.removePersistentDomain(forName: suiteB)
        }

        let source = AppSettings(defaults: defaultsA)
        source.automixEnabled = true
        source.automixStylePreset = .clubBlend
        source.automixLoudnessMatch = false
        source.automixHarmonicAware = true
        source.automixLiveBadge = false
        source.automixSmartQueueOrder = true
        let fav = FavoriteLocalArtist(browseId: "artist::Nujabes", title: "Nujabes")
        source.toggleFavoriteLocalArtist(fav)

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("rechord_v1324_backup_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let sourceStats = ListeningStatsStore(storageURL: tempDir.appendingPathComponent("src_stats.json"))
        let snapshot = ReChordBackupCodec.exportSnapshot(settings: source, stats: sourceStats)
        let data = try ReChordBackupCodec.encode(snapshot)
        let decoded = try ReChordBackupCodec.decode(data)
        let dest = AppSettings(defaults: defaultsB)
        let destStats = ListeningStatsStore(storageURL: tempDir.appendingPathComponent("dst_stats.json"))
        _ = ReChordBackupCodec.apply(decoded, to: dest, stats: destStats)

        #expect(dest.automixEnabled == true)
        #expect(dest.automixStylePreset == .clubBlend)
        #expect(dest.automixLoudnessMatch == false)
        #expect(dest.automixHarmonicAware == true)
        #expect(dest.automixLiveBadge == false)
        #expect(dest.automixSmartQueueOrder == true)
        #expect(dest.favoriteLocalArtists == [fav])
    }

    @Test("SmartQueueOrderer uses true circle-of-fifths Camelot wheel distances")
    func smartQueueCamelotHarmonicRegression() {
        #expect(SmartQueueOrderer.harmonicCompatibilityScore("C major", "A minor") == 0.80)
        #expect(SmartQueueOrderer.areHarmonicallyCompatible("C major", "A minor") == true)
        #expect(SmartQueueOrderer.harmonicCompatibilityScore("C major", "8B") == 1.0)
        #expect(SmartQueueOrderer.harmonicCompatibilityScore("A minor", "8A") == 1.0)
        #expect(SmartQueueOrderer.harmonicCompatibilityScore("C major", "C# major") == 0.1)
        #expect(SmartQueueOrderer.areHarmonicallyCompatible("C major", "C# major") == false)
        #expect(SmartQueueOrderer.harmonicCompatibilityScore("C major", "C# minor") == 0.1)
        #expect(SmartQueueOrderer.areHarmonicallyCompatible("C major", "C# minor") == false)
        #expect(SmartQueueOrderer.areHarmonicallyCompatible("C major", "Eb minor") == false)
    }

    @Test("TrackMatcher preserves trailing version tags on artist segments")
    func trackMatcherPreservesLiveTagOnArtistSegment() {
        let target = TrackMatcher.Target(title: "Cruel Summer", artist: "Taylor Swift", durationSeconds: 178)
        let studio = TrackMatcher.Candidate(id: "studio", title: "Cruel Summer", artist: "Taylor Swift", durationSeconds: 178)
        let live = TrackMatcher.Candidate(id: "live", title: "Cruel Summer - Taylor Swift (Live)", artist: "Taylor Swift", durationSeconds: 180)
        let chosen = TrackMatcher.best(candidates: [live, studio], target: target)
        #expect(chosen?.id == "studio")
    }

    @Test("FavoriteLocalArtist canonicalizes Android prefixes to prevent duplicate favorites")
    func favoriteLocalArtistAndroidPrefixCanonicalization() {
        let androidEntry = FavoriteLocalArtist(browseId: "local_artist:Nujabes", title: "Nujabes")
        let sanitized = FavoriteLocalArtist.sanitize([androidEntry])
        #expect(sanitized.count == 1)
        #expect(sanitized.first?.browseId == "artist::Nujabes")
        let toggledOff = FavoriteLocalArtist.toggled(
            in: sanitized,
            artist: FavoriteLocalArtist(browseId: "artist::Nujabes", title: "Nujabes")
        )
        #expect(toggledOff.isEmpty)
    }

    @Test("AudioFidelity MQA unity-volume warning applies only on USB Pure Path")
    func audioFidelityMqaUnityVolumeScope() {
        let usbMqaAttenuated = AudioFidelity.assess(AudioFidelity.Inputs(
            routeKind: .usbDAC,
            outputPortName: "FiiO KA17",
            sourceSampleRateHz: 48_000,
            outputSampleRateHz: 48_000,
            dspBypassed: true,
            systemOutputVolume: 0.8,
            inAppSoftwareVolume: 1.0,
            purePathRequested: true,
            isMqa: true
        ))
        #expect(usbMqaAttenuated.score == 100)
        #expect(usbMqaAttenuated.isMqaPassthrough == false)
        #expect(usbMqaAttenuated.mqaNeedsUnityVolume == true)

        let bluetoothMqa = AudioFidelity.assess(AudioFidelity.Inputs(
            routeKind: .bluetooth,
            sourceSampleRateHz: 48_000,
            outputSampleRateHz: 48_000,
            dspBypassed: true,
            systemOutputVolume: 0.8,
            inAppSoftwareVolume: 0.8,
            isMqa: true
        ))
        #expect(bluetoothMqa.isMqaPassthrough == false)
        #expect(bluetoothMqa.mqaNeedsUnityVolume == false)
    }

    @Test("AudioFidelity penalizes DoP when in-app software volume is attenuated below unity")
    func audioFidelityDoPRequiresInAppUnityVolume() {
        let dopAttenuated = AudioFidelity.assess(AudioFidelity.Inputs(
            routeKind: .usbDAC,
            outputPortName: "FiiO KA17",
            sourceSampleRateHz: 176_400,
            outputSampleRateHz: 176_400,
            dspBypassed: true,
            isDSD: true,
            isDoPActive: true,
            systemOutputVolume: 1.0,
            inAppSoftwareVolume: 0.75,
            purePathRequested: true
        ))
        #expect(dopAttenuated.score < 100)
        #expect(dopAttenuated.isBitPerfectCandidate == false)
        #expect(dopAttenuated.verification == .modified)
        #expect(!dopAttenuated.deductions.isEmpty)
    }

    @Test("TrackMatcher strips brackets before trailing Title - Artist matching for videos and live targets")
    func trackMatcherBracketBeforeArtistStrip() {
        let studioTarget = TrackMatcher.Target(title: "Cruel Summer", artist: "Taylor Swift", durationSeconds: 178)
        let videoCandidate = TrackMatcher.Candidate(
            id: "vid_official",
            title: "Cruel Summer - Taylor Swift (Official Music Video)",
            artist: "Taylor Swift",
            durationSeconds: 190
        )
        #expect(TrackMatcher.best(candidates: [videoCandidate], target: studioTarget)?.id == "vid_official")
        #expect(TrackMatcher.bestVideoFallback(candidates: [videoCandidate], target: studioTarget)?.id == "vid_official")

        let liveTarget = TrackMatcher.Target(title: "Cruel Summer (Live)", artist: "Taylor Swift", durationSeconds: 185)
        let liveCandidate = TrackMatcher.Candidate(
            id: "live_track",
            title: "Cruel Summer - Taylor Swift (Live)",
            artist: "Taylor Swift",
            durationSeconds: 186
        )
        #expect(TrackMatcher.best(candidates: [liveCandidate], target: liveTarget)?.id == "live_track")
        #expect(TrackMatcher.best(candidates: [liveCandidate], target: studioTarget) == nil)
    }

    @Test("AddonUrlCodec rejects blank, non-HTTP, and userinfo URLs and falls back from blank url to baseUrl")
    func addonUrlCodecValidationHardening() {
        #expect(AddonUrlCodec.encode("") == "")
        #expect(AddonUrlCodec.encode("   ") == "")
        #expect(AddonUrlCodec.encodeShareLink("   ") == "")
        #expect(AddonUrlCodec.encode("file:///etc/passwd") == "")
        #expect(AddonUrlCodec.encode("https://user:pass@example.com/addon") == "")
        #expect(AddonUrlCodec.decode(#"{"url":"https://user:pass@example.com/addon"}"#) == nil)
        #expect(AddonUrlCodec.decode(#"{"url":"","baseUrl":"https://fallback.example.com/v2"}"#) == "https://fallback.example.com/v2")
    }

    @Test("ReChordBackupCodec preserves existing favoriteLocalArtists on malformed JSON")
    @MainActor
    func backupPreservesFavoriteLocalArtistsOnMalformedJson() throws {
        let suite = "rechord.v1324.backup.malformed.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        let existing = FavoriteLocalArtist(browseId: "artist::Nujabes", title: "Nujabes")
        settings.favoriteLocalArtists = [existing]

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("rechord_malformed_fav_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let stats = ListeningStatsStore(storageURL: tempDir.appendingPathComponent("stats.json"))

        let corruptedBackup = ReChordBackupFile(
            versionName: "1.32.4",
            settings: ["favorite_local_artists_json": .string("{not-valid-json")]
        )
        _ = ReChordBackupCodec.apply(corruptedBackup, to: settings, stats: stats)
        #expect(settings.favoriteLocalArtists == [existing])

        let explicitEmptyBackup = ReChordBackupFile(
            versionName: "1.32.4",
            settings: ["favorite_local_artists_json": .string("[]")]
        )
        _ = ReChordBackupCodec.apply(explicitEmptyBackup, to: settings, stats: stats)
        #expect(settings.favoriteLocalArtists.isEmpty)
    }

    @Test("AutomixLiveStatus and SmartQueueOrderer remain finite on NaN and infinity inputs")
    func automixAndSmartQueueNonFiniteSafety() {
        let status = AutomixLiveStatus.resolveFade(
            progress: .nan,
            style: .djBlend,
            preset: .auto,
            bassSwap: true,
            bassSwapFraction: .nan,
            filterActive: false,
            vocalClash: .nan,
            loudnessActive: false,
            outgoingBpm: .nan,
            incomingBpm: .infinity,
            harmonicMatch: false
        )
        #expect(status.progress.isFinite)
        #expect(status.progress == 0)

        let loopStatus = AutomixLiveStatus.resolveLoop(
            mixSeconds: .nan,
            rampStartSeconds: .nan,
            swapSeconds: .nan,
            exitStartSeconds: .nan,
            releaseSeconds: .nan,
            outgoingBpm: 120,
            incomingBpm: 122,
            harmonicMatch: true
        )
        #expect(loopStatus.progress.isFinite)

        let score = SmartQueueOrderer.transitionFlowScore(
            outgoing: SmartQueueTrackAnalysis(bpm: .infinity),
            incoming: SmartQueueTrackAnalysis(bpm: .infinity)
        )
        #expect(score.isFinite)
    }
}
