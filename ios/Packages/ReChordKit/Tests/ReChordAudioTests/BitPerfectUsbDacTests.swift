// ReChordAudioTests — Deterministic unit tests for CoreAudio UAC2 USB DAC native sample-rate switching,
// Auto Pure Path on USB DAC, direct-output policy, and backward-compatible settings backup.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import MediaPlayer
import os
import Testing
@testable import ReChordAudio
@testable import ReChordCore

private final class MockAudioSessionBackend: AudioSessionBackend, @unchecked Sendable {
    enum Op: Equatable, Sendable {
        case configurePlayback
        case configurePlaybackPolicy(directHardware: Bool)
        case setPreferredSampleRate(Int)
        case setActive(Bool, notifyOthers: Bool)
        case waitForSettle
    }

    struct State: Sendable {
        var routeKind: AudioRouteKind = .usbDAC
        var portName: String = "FiiO KA17"
        var hardwareSampleRateHz: Int = 48_000
        var systemOutputVolume: Float = 0.20
        var supportedRates: Set<Int> = [44_100, 48_000, 88_200, 96_000, 176_400, 192_000]
        var requireDeactivateBeforeRateSwitch: Bool = true
        var settleDelayReadsBeforeLock: Int = 0
        var isActive: Bool = true
        var pendingRateHz: Int? = nil
        var probedHardwareRateHz: Int? = nil
        /// Simulates an inactive session cache reporting a stale rate that drifts to 48 kHz on first `setActive(true)`.
        var coldStartWakeupRateHz: Int? = nil
        /// Optional 1-based `setActive(true)` call index that throws an error (e.g. interrupted mid-reclock).
        var failActivateOnAttempt: Int? = nil
        var activateTrueAttempts: Int = 0
        /// Simulates `AVAudioSessionErrorCodeIsBusy` when `setActive(false)` is rejected.
        var failDeactivate: Bool = false
        /// When true, `AVAudioSession.sampleRate` stays stuck at `hardwareSampleRateHz` while AUHAL
        /// (`probedHardwareRateHz`) updates only when `setPreferredSampleRate` is followed by inactive->active.
        var staleSessionTracksProbedHardware: Bool = false
        var ops: [Op] = []
    }

    private let lock: OSAllocatedUnfairLock<State>

    init(_ configure: (inout State) -> Void = { _ in }) {
        var initial = State()
        configure(&initial)
        self.lock = OSAllocatedUnfairLock(initialState: initial)
    }

    func updateState(_ mutate: @Sendable (inout State) -> Void) {
        lock.withLock { mutate(&$0) }
    }

    var recordedOps: [Op] {
        lock.withLock { $0.ops }
    }

    func configurePlaybackCategory() throws {
        lock.withLock { $0.ops.append(.configurePlayback) }
    }

    func configurePlaybackCategory(useDirectHardwarePolicy: Bool) throws {
        lock.withLock {
            $0.ops.append(.configurePlayback)
            $0.ops.append(.configurePlaybackPolicy(directHardware: useDirectHardwarePolicy))
        }
    }

    func setPreferredSampleRate(_ sampleRate: Double) throws {
        let hz = Int(sampleRate.rounded())
        lock.withLock { state in
            state.ops.append(.setPreferredSampleRate(hz))
            guard state.supportedRates.contains(hz) else { return }
            if !state.requireDeactivateBeforeRateSwitch || !state.isActive {
                state.pendingRateHz = hz
            }
        }
    }

    func setActive(_ active: Bool, notifyOthers: Bool) throws {
        try lock.withLock { state in
            state.ops.append(.setActive(active, notifyOthers: notifyOthers))
            if !active && state.failDeactivate {
                throw NSError(domain: "MockAudioSessionBackend", code: -2)
            }
            if active {
                state.activateTrueAttempts += 1
                if state.failActivateOnAttempt == state.activateTrueAttempts {
                    throw NSError(domain: "MockAudioSessionBackend", code: -1)
                }
            }
            state.isActive = active
            if active {
                if let drift = state.coldStartWakeupRateHz {
                    state.coldStartWakeupRateHz = nil
                    state.hardwareSampleRateHz = drift
                    state.pendingRateHz = nil
                    return
                }
                if let pending = state.pendingRateHz {
                    if state.settleDelayReadsBeforeLock == 0 {
                        if state.staleSessionTracksProbedHardware {
                            state.probedHardwareRateHz = pending
                        } else {
                            state.hardwareSampleRateHz = pending
                        }
                        state.pendingRateHz = nil
                    }
                }
            }
        }
    }

    func readSnapshot(requestedSampleRateHz: Int?) -> AudioRouteSnapshot {
        lock.withLock { state in
            if state.isActive, let pending = state.pendingRateHz {
                if state.settleDelayReadsBeforeLock <= 0 {
                    state.hardwareSampleRateHz = pending
                    state.pendingRateHz = nil
                }
            }
            return AudioRouteSnapshot(
                routeKind: state.routeKind,
                portName: state.portName,
                hardwareSampleRateHz: state.hardwareSampleRateHz,
                requestedSampleRateHz: requestedSampleRateHz,
                outputChannels: 2,
                systemOutputVolume: state.systemOutputVolume,
                outputLatencySeconds: 0.005,
                ioBufferDurationSeconds: 0.005
            )
        }
    }

    func waitForHardwareClockSettle() {
        lock.withLock { state in
            state.ops.append(.waitForSettle)
            if state.settleDelayReadsBeforeLock > 0 {
                state.settleDelayReadsBeforeLock -= 1
            }
            if state.settleDelayReadsBeforeLock == 0, let pending = state.pendingRateHz {
                state.hardwareSampleRateHz = pending
                state.pendingRateHz = nil
            }
        }
    }

    func probeHardwareOutputSampleRateHz() -> Int? {
        lock.withLock { $0.probedHardwareRateHz }
    }
}

@Suite("Bit-Perfect USB DAC Sample-Rate & Auto Pure Path")
struct BitPerfectUsbDacTests {

    @Test("Switching USB DAC from 48 kHz to 44.1 kHz cycles inactive before setPreferredSampleRate and locks to 44.1 kHz")
    @MainActor
    func usbDacReclocksFrom48kTo441k() async {
        let backend = MockAudioSessionBackend { state in
            state.routeKind = .usbDAC
            state.hardwareSampleRateHz = 48_000
            state.isActive = true
            state.requireDeactivateBeforeRateSwitch = true
        }
        let supervisor = AudioSessionSupervisor(backend: backend)

        let route = await supervisor.activateAsync(preferredSampleRateHz: 44_100, matchNativeRate: true)

        #expect(route.hardwareSampleRateHz == 44_100)
        #expect(route.requestedSampleRateHz == 44_100)
        #expect(route.isHardwareRateMatched)

        let ops = backend.recordedOps
        let deactivateIdx = ops.firstIndex(of: .setActive(false, notifyOthers: false))
        let preferredIdx = ops.firstIndex(of: .setPreferredSampleRate(44_100))
        let activateIdx = ops.firstIndex(of: .setActive(true, notifyOthers: false))

        #expect(deactivateIdx != nil)
        #expect(preferredIdx != nil)
        #expect(activateIdx != nil)
        if let d = deactivateIdx, let p = preferredIdx, let a = activateIdx {
            #expect(d < p)
            #expect(p < a)
        }
    }

    @Test("Same-rate track transition skips audio session deactivation to keep gapless playback seamless")
    @MainActor
    func sameRateTransitionSkipsDeactivation() async {
        let backend = MockAudioSessionBackend { state in
            state.routeKind = .usbDAC
            state.hardwareSampleRateHz = 44_100
            state.isActive = true
        }
        let supervisor = AudioSessionSupervisor(backend: backend)

        let route = await supervisor.activateAsync(preferredSampleRateHz: 44_100, matchNativeRate: true)

        #expect(route.hardwareSampleRateHz == 44_100)
        #expect(route.isHardwareRateMatched)
        #expect(!backend.recordedOps.contains(.setActive(false, notifyOthers: false)))
    }

    @Test("Slow UAC2 USB DAC that settles after bounded delay still locks cleanly to 44.1 kHz")
    @MainActor
    func slowUac2DacSettlesAfterBoundedWait() async {
        let backend = MockAudioSessionBackend { state in
            state.routeKind = .usbDAC
            state.hardwareSampleRateHz = 48_000
            state.settleDelayReadsBeforeLock = 1
        }
        let supervisor = AudioSessionSupervisor(backend: backend)

        let route = await supervisor.activateAsync(preferredSampleRateHz: 44_100, matchNativeRate: true)

        #expect(route.hardwareSampleRateHz == 44_100)
        #expect(route.isHardwareRateMatched)
        #expect(backend.recordedOps.contains(.waitForSettle))
    }

    @Test("USB DAC that rejects 44.1 kHz fails closed to actual 48 kHz hardware rate without hanging")
    @MainActor
    func unsupportedSampleRateFailsClosedToHardwareClock() async {
        let backend = MockAudioSessionBackend { state in
            state.routeKind = .usbDAC
            state.hardwareSampleRateHz = 48_000
            state.supportedRates = [48_000, 96_000]
        }
        let supervisor = AudioSessionSupervisor(backend: backend)

        let route = await supervisor.activateAsync(preferredSampleRateHz: 44_100, matchNativeRate: true)

        #expect(route.hardwareSampleRateHz == 48_000)
        #expect(route.requestedSampleRateHz == 44_100)
        #expect(!route.isHardwareRateMatched)
    }

    @Test("Auto Pure Path on USB DAC bypasses 12-band EQ on USB DAC plug-in, achieves 100/100 Bit-Perfect at 20% UAC2 volume, and restores EQ on unplug")
    @MainActor
    func autoUsbPurePathTogglesWithRouteWithoutErasingEqPreset() {
        let suiteName = "rechord.test.usbAutoPurePath.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        #expect(settings.usbDacAutoPurePath == true)
        #expect(settings.purePathBitPerfect == false)
        settings.applyPreset(.bassBoost)
        #expect(settings.eqEnabled == true)

        let backend = MockAudioSessionBackend()
        let supervisor = AudioSessionSupervisor(backend: backend)
        let player = ReChordPlayerEngine(settings: settings, sessionSupervisor: supervisor, deferAudioSetup: true)

        // Start on iPhone speaker with 16-bit / 44.1 kHz FLAC: EQ is active.
        player.activeFormat = PlaybackAudioFormat(
            codecName: "FLAC",
            sourceSampleRateHz: 44_100,
            outputSampleRateHz: 48_000,
            sourceBitDepth: 16,
            outputBitDepth: 32,
            bitrateKbps: 1033,
            channelCount: 2,
            routeKind: .speaker,
            outputPortName: "Speaker",
            systemOutputVolume: 0.50
        )
        player.syncDspSettings()
        #expect(!player.isEffectivePurePathActive)
        #expect(!player.isAutoUsbPurePathActive)
        #expect(player.activeEqualizerStatusLabel == EqualizerPreset.bassBoost.displayName)
        #expect(player.fidelityAssessment.verification == .modified)

        // Plug in USB DAC at native 44.1 kHz with comfortable 20% UAC2 hardware volume.
        let usbSnapshot = AudioRouteSnapshot(
            routeKind: .usbDAC,
            portName: "FiiO KA17",
            hardwareSampleRateHz: 44_100,
            requestedSampleRateHz: 44_100,
            outputChannels: 2,
            systemOutputVolume: 0.20
        )
        player.handleAudioSessionEvent(.routeChanged(snapshot: usbSnapshot, shouldPauseForDisconnect: false))

        #expect(player.isEffectivePurePathActive)
        #expect(player.isAutoUsbPurePathActive)
        #expect(player.activeEqualizerStatusLabel == "Bypassed")
        #expect(settings.eqEnabled == true) // User's EQ preference is preserved!
        #expect(player.fidelityAssessment.score == 100)
        #expect(player.fidelityAssessment.verification == .nativeRateMatch)
        #expect(player.fidelityAssessment.isBitPerfectCandidate)
        #expect(player.fidelityAssessment.grade == "Bit-Perfect (CoreAudio)")

        // User opts out of Auto Pure Path on USB DAC: EQ immediately re-engages.
        settings.usbDacAutoPurePath = false
        player.applyOutputRoutingSettings()
        #expect(!player.isEffectivePurePathActive)
        #expect(player.activeEqualizerStatusLabel == EqualizerPreset.bassBoost.displayName)
        #expect(player.fidelityAssessment.verification == .modified)
        #expect(player.fidelityAssessment.activeEffects.contains("12-Band Equalizer"))

        // Re-enable Auto Pure Path, then unplug USB DAC -> speaker restores EQ automatically.
        settings.usbDacAutoPurePath = true
        player.applyOutputRoutingSettings()
        #expect(player.isEffectivePurePathActive)

        let speakerSnapshot = AudioRouteSnapshot(
            routeKind: .speaker,
            portName: "Speaker",
            hardwareSampleRateHz: 48_000,
            systemOutputVolume: 0.50
        )
        player.handleAudioSessionEvent(.routeChanged(snapshot: speakerSnapshot, shouldPauseForDisconnect: true))
        #expect(!player.isEffectivePurePathActive)
        #expect(player.activeEqualizerStatusLabel == EqualizerPreset.bassBoost.displayName)
    }

    @Test("ReChordBackupCodec v1 persists usbDacAutoPurePath and defaults legacy backups safely to true")
    @MainActor
    func backupRoundTripUsbDacAutoPurePath() throws {
        let suiteA = "rechord.test.backupA.\(UUID().uuidString)"
        let suiteB = "rechord.test.backupB.\(UUID().uuidString)"
        let defaultsA = UserDefaults(suiteName: suiteA)!
        let defaultsB = UserDefaults(suiteName: suiteB)!
        defer {
            defaultsA.removePersistentDomain(forName: suiteA)
            defaultsB.removePersistentDomain(forName: suiteB)
        }

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("rechord-backup-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let settingsA = AppSettings(defaults: defaultsA)
        settingsA.usbDacAutoPurePath = false
        let statsA = ListeningStatsStore(storageURL: tempDir.appendingPathComponent("a.json"), deferDiskLoad: true)

        let encoded = try ReChordBackupCodec.encode(ReChordBackupCodec.exportSnapshot(settings: settingsA, stats: statsA))
        let decoded = try ReChordBackupCodec.decode(encoded)
        #expect(decoded.settings["usbDacAutoPurePath"]?.boolValue == false)

        let settingsB = AppSettings(defaults: defaultsB)
        let statsB = ListeningStatsStore(storageURL: tempDir.appendingPathComponent("b.json"), deferDiskLoad: true)
        #expect(settingsB.usbDacAutoPurePath == true)
        _ = ReChordBackupCodec.apply(decoded, to: settingsB, stats: statsB)
        #expect(settingsB.usbDacAutoPurePath == false)

        // Legacy v1 backup without usbDacAutoPurePath key preserves default `true`.
        let legacySuite = "rechord.test.backupLegacy.\(UUID().uuidString)"
        let legacyDefaults = UserDefaults(suiteName: legacySuite)!
        defer { legacyDefaults.removePersistentDomain(forName: legacySuite) }
        let legacySettings = AppSettings(defaults: legacyDefaults)
        let legacyStats = ListeningStatsStore(storageURL: tempDir.appendingPathComponent("legacy.json"), deferDiskLoad: true)
        let legacyFile = ReChordBackupFile(settings: ["purePathBitPerfect": .bool(false)], listening: [])
        _ = ReChordBackupCodec.apply(legacyFile, to: legacySettings, stats: legacyStats)
        #expect(legacySettings.usbDacAutoPurePath == true)
    }

    @Test("Fixed-clock routes (Bluetooth, Speaker) never call setActive(false) for 44.1 kHz tracks")
    @MainActor
    func fixedClockRoutesNeverCycleInactive() async {
        for fixedRoute in [AudioRouteKind.bluetooth, AudioRouteKind.speaker, AudioRouteKind.airPlay] {
            let backend = MockAudioSessionBackend { state in
                state.routeKind = fixedRoute
                state.portName = fixedRoute.displayName
                state.hardwareSampleRateHz = 48_000
                state.isActive = true
            }
            let supervisor = AudioSessionSupervisor(backend: backend)

            let route = await supervisor.activateAsync(
                preferredSampleRateHz: 44_100,
                matchNativeRate: true,
                forceRateRenegotiation: true
            )

            #expect(route.hardwareSampleRateHz == 48_000)
            #expect(route.requestedSampleRateHz == nil)
            #expect(!backend.recordedOps.contains(.setActive(false, notifyOthers: false)))
            #expect(!backend.recordedOps.contains(.setPreferredSampleRate(44_100)))
        }
    }

    @Test("Disabling native sample-rate matching unpins a sticky sample rate by requesting 0 Hz")
    @MainActor
    func disablingRateMatchingResetsStickyPreferredRate() async {
        let backend = MockAudioSessionBackend { state in
            state.routeKind = .usbDAC
            state.hardwareSampleRateHz = 48_000
            state.isActive = true
        }
        let supervisor = AudioSessionSupervisor(backend: backend)

        let matched = await supervisor.activateAsync(preferredSampleRateHz: 44_100, matchNativeRate: true)
        #expect(matched.hardwareSampleRateHz == 44_100)

        let unmatched = await supervisor.activateAsync(preferredSampleRateHz: 44_100, matchNativeRate: false)
        #expect(unmatched.requestedSampleRateHz == nil)
        #expect(backend.recordedOps.contains(.setPreferredSampleRate(0)))
    }

    @Test("Slow UAC2 USB DAC requiring multiple settle polls still locks to 96 kHz without resampling")
    @MainActor
    func slowUac2DacMultiPollLocksTo96k() async {
        let backend = MockAudioSessionBackend { state in
            state.routeKind = .usbDAC
            state.hardwareSampleRateHz = 48_000
            state.settleDelayReadsBeforeLock = 4
        }
        let supervisor = AudioSessionSupervisor(backend: backend)

        let route = await supervisor.activateAsync(preferredSampleRateHz: 96_000, matchNativeRate: true)

        #expect(route.hardwareSampleRateHz == 96_000)
        #expect(route.isHardwareRateMatched)
        let settleCount = backend.recordedOps.filter { $0 == .waitForSettle }.count
        #expect(settleCount == 4)
    }

    @Test("Stale iOS AVAudioSession.sampleRate reconciles against CoreAudio AUHAL hardware clock probe")
    @MainActor
    func staleSessionRateReconcilesWithHardwareProbe() async {
        let backend = MockAudioSessionBackend { state in
            state.routeKind = .usbDAC
            state.hardwareSampleRateHz = 48_000
            // Simulate iOS 18+ AVAudioSession.sampleRate staying stuck at 48 kHz while AUHAL locked to 192 kHz.
            state.supportedRates = [48_000]
            state.probedHardwareRateHz = 192_000
        }
        let supervisor = AudioSessionSupervisor(backend: backend)

        let route = await supervisor.activateAsync(preferredSampleRateHz: 192_000, matchNativeRate: true)

        #expect(route.hardwareSampleRateHz == 192_000)
        #expect(route.requestedSampleRateHz == 192_000)
        #expect(route.isHardwareRateMatched)
        // Early AUHAL probe reconciles after the first settle slice instead of burning all polls.
        let settleCount = backend.recordedOps.filter { $0 == .waitForSettle }.count
        #expect(settleCount == 1)

        // Consecutive same-rate gapless transition & refresh must reconcile against AUHAL without deactivating or polling.
        backend.updateState { $0.ops.removeAll() }
        let refreshed = await supervisor.refreshRouteSnapshotAsync()
        #expect(refreshed.hardwareSampleRateHz == 192_000)

        let nextTrackRoute = await supervisor.activateAsync(preferredSampleRateHz: 192_000, matchNativeRate: true)
        #expect(nextTrackRoute.hardwareSampleRateHz == 192_000)
        #expect(nextTrackRoute.isHardwareRateMatched)
        #expect(!backend.recordedOps.contains(.setActive(false, notifyOthers: false)))
        #expect(!backend.recordedOps.contains(.waitForSettle))
    }

    @Test("Stale 48 kHz AVAudioSession.sampleRate still re-clocks USB DAC back down from 192 kHz to 48 kHz")
    @MainActor
    func staleSessionRateReclocksBackTo48kFrom192k() async {
        let backend = MockAudioSessionBackend { state in
            state.routeKind = .usbDAC
            state.hardwareSampleRateHz = 48_000
            state.probedHardwareRateHz = 48_000
            state.supportedRates = [44_100, 48_000, 96_000, 192_000]
            state.requireDeactivateBeforeRateSwitch = true
            state.staleSessionTracksProbedHardware = true
        }
        let supervisor = AudioSessionSupervisor(backend: backend)

        // Track 1: 192 kHz locks AUHAL to 192 kHz while AVAudioSession.sampleRate stays stuck at 48 kHz.
        let hiResRoute = await supervisor.activateAsync(preferredSampleRateHz: 192_000, matchNativeRate: true)
        #expect(hiResRoute.hardwareSampleRateHz == 192_000)
        #expect(backend.probeHardwareOutputSampleRateHz() == 192_000)

        // Track 2: 48 kHz must detect stale 48 kHz session rate via AUHAL probe, cycle inactive, and re-clock AUHAL to 48 kHz.
        backend.updateState { $0.ops.removeAll() }
        let backTo48k = await supervisor.activateAsync(preferredSampleRateHz: 48_000, matchNativeRate: true)
        #expect(backTo48k.hardwareSampleRateHz == 48_000)
        #expect(backTo48k.isHardwareRateMatched)
        #expect(backend.probeHardwareOutputSampleRateHz() == 48_000)
        #expect(backend.recordedOps.contains(.setActive(false, notifyOthers: false)))
    }

    @Test("Audio interruption immediately marks hardware suspended so manual resume reactivates session")
    @MainActor
    func interruptionBeganSuspendsHardwareForManualResume() {
        let suiteName = "rechord.test.interruptionSuspend.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        let player = ReChordPlayerEngine(settings: settings, deferAudioSetup: true)
        #expect(!player.isAudioHardwareSuspendedForIdle)

        player.handleAudioSessionEvent(.interruptionBegan)
        #expect(player.isAudioHardwareSuspendedForIdle)
    }

    @Test("Transient setActive(false) IsBusy error does not poison unsupported-rate cache")
    @MainActor
    func failedDeactivationDoesNotBlacklistSupportedRate() async {
        let backend = MockAudioSessionBackend { state in
            state.routeKind = .usbDAC
            state.portName = "FiiO KA17"
            state.hardwareSampleRateHz = 48_000
            state.isActive = true
            state.requireDeactivateBeforeRateSwitch = true
            state.failDeactivate = true
        }
        let supervisor = AudioSessionSupervisor(backend: backend)

        // First attempt fails to deactivate (IsBusy) -> stays at 48 kHz, but must NOT cache 96 kHz as unsupported.
        let busyRoute = await supervisor.activateAsync(preferredSampleRateHz: 96_000, matchNativeRate: true)
        #expect(busyRoute.hardwareSampleRateHz == 48_000)

        // Once the transient busy condition clears, 96 kHz must still reclock cleanly.
        backend.updateState { state in
            state.failDeactivate = false
            state.ops.removeAll()
        }
        let recovered = await supervisor.activateAsync(preferredSampleRateHz: 96_000, matchNativeRate: true)
        #expect(recovered.hardwareSampleRateHz == 96_000)
        #expect(recovered.isHardwareRateMatched)
    }

    @Test("Cold-start stale inactive rate that wakes at 48 kHz re-clocks cleanly to 44.1 kHz")
    @MainActor
    func coldStartStaleCacheReclocksToNativeRate() async {
        let backend = MockAudioSessionBackend { state in
            state.routeKind = .usbDAC
            state.isActive = false
            state.hardwareSampleRateHz = 44_100
            state.coldStartWakeupRateHz = 48_000
            state.requireDeactivateBeforeRateSwitch = true
        }
        let supervisor = AudioSessionSupervisor(backend: backend)

        let route = await supervisor.activateAsync(preferredSampleRateHz: 44_100, matchNativeRate: true)

        #expect(route.hardwareSampleRateHz == 44_100)
        #expect(route.isHardwareRateMatched)
        #expect(backend.recordedOps.contains(.setActive(false, notifyOthers: false)))
    }

    @Test("Post-interruption reactivation that wakes at 48 kHz still re-clocks back to 44.1 kHz")
    @MainActor
    func postInterruptionDriftReclocksToNativeRate() async {
        let backend = MockAudioSessionBackend { state in
            state.routeKind = .usbDAC
            state.isActive = true
            state.hardwareSampleRateHz = 44_100
            state.requireDeactivateBeforeRateSwitch = true
        }
        let supervisor = AudioSessionSupervisor(backend: backend)

        let first = await supervisor.activateAsync(preferredSampleRateHz: 44_100, matchNativeRate: true)
        #expect(first.hardwareSampleRateHz == 44_100)

        // Simulate iOS interruption deactivating the session and waking hardware at 48 kHz.
        supervisor.markSessionInactive()
        backend.updateState { state in
            state.isActive = false
            state.coldStartWakeupRateHz = 48_000
            state.ops.removeAll()
        }

        let resumed = await supervisor.activateAsync(preferredSampleRateHz: 44_100, matchNativeRate: true)
        #expect(resumed.hardwareSampleRateHz == 44_100)
        #expect(resumed.isHardwareRateMatched)
        #expect(backend.recordedOps.contains(.setActive(false, notifyOthers: false)))
    }

    @Test("Known unsupported USB DAC rate skips repeat deactivation and polling on subsequent tracks")
    @MainActor
    func unsupportedRateCachesAndSkipsRepeatCycling() async {
        let backend = MockAudioSessionBackend { state in
            state.routeKind = .usbDAC
            state.portName = "USB-C Dongle"
            state.hardwareSampleRateHz = 48_000
            state.supportedRates = [48_000]
        }
        let supervisor = AudioSessionSupervisor(backend: backend)

        let first = await supervisor.activateAsync(preferredSampleRateHz: 96_000, matchNativeRate: true)
        #expect(first.hardwareSampleRateHz == 48_000)
        #expect(!first.isHardwareRateMatched)

        backend.updateState { $0.ops.removeAll() }

        // Second 96 kHz track on the same dongle should not deactivate or stall polling again.
        let second = await supervisor.activateAsync(preferredSampleRateHz: 96_000, matchNativeRate: true)
        #expect(second.hardwareSampleRateHz == 48_000)
        #expect(!backend.recordedOps.contains(.setActive(false, notifyOthers: false)))
        #expect(!backend.recordedOps.contains(.waitForSettle))
    }

    @Test("Retry skips settle polling when setActive(true) throws during renegotiation")
    @MainActor
    func retrySkipsPollingWhenReactivationFails() async {
        let backend = MockAudioSessionBackend { state in
            state.routeKind = .usbDAC
            state.hardwareSampleRateHz = 48_000
            state.supportedRates = [48_000]
            state.failActivateOnAttempt = 2
        }
        let supervisor = AudioSessionSupervisor(backend: backend)

        let route = await supervisor.activateAsync(preferredSampleRateHz: 96_000, matchNativeRate: true)
        #expect(route.hardwareSampleRateHz == 48_000)
        // Only pass 1 (4 polls) should run; retry threw on setActive(true) so zero retry polls occur.
        let settleCount = backend.recordedOps.filter { $0 == .waitForSettle }.count
        #expect(settleCount == 4)
    }

    @Test("Pure Path AVAudioUnitTimePitch omission honors fresh preferDirectOutput instead of stale activeFormat")
    @MainActor
    func purePathTimePitchOmissionUsesFreshRoutePolicy() throws {
        let suiteName = "rechord.test.timePitchRoute.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        settings.usbDacAutoPurePath = true
        settings.purePathBitPerfect = false
        let player = ReChordPlayerEngine(settings: settings, deferAudioSetup: true)
        defer { player.teardownEngine() }

        // Stale activeFormat still says .usbDAC, but new route is Speaker (preferDirectOutput: false).
        player.activeFormat = PlaybackAudioFormat(routeKind: .usbDAC, outputPortName: "FiiO KA17")
        _ = try player.ensureEngineConfigured(sampleRate: 48_000, startImmediately: false, preferDirectOutput: false)
        #expect(player.timePitchNode != nil)

        // Stale activeFormat says .speaker, but new route is USB DAC (preferDirectOutput: true).
        player.activeFormat = PlaybackAudioFormat(routeKind: .speaker, outputPortName: "Speaker")
        _ = try player.ensureEngineConfigured(sampleRate: 48_000, startImmediately: false, preferDirectOutput: true)
        #expect(player.timePitchNode == nil)
    }

    @Test("Background idle release does not drop audio while buffering and cancels on quick foreground return")
    @MainActor
    func backgroundIdleReleaseLifecycleSafety() async throws {
        let suiteName = "rechord.test.bgIdleLifecycle.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        let player = ReChordPlayerEngine(settings: settings, deferAudioSetup: true)
        player.idleHardwareReleaseDelay = .seconds(8)
        player.backgroundIdleHardwareReleaseDelay = .milliseconds(150)

        // 1. Buffering for active playback intent in background must NOT trigger idle suspension.
        player.wantsPlayback = true
        player.isBuffering = true
        player.isPlaying = false
        player.setAppForeground(false)
        try await Task.sleep(for: .milliseconds(220))
        #expect(!player.isAudioHardwareSuspendedForIdle)

        // 2. Quick app-switch while paused: returning to foreground replaces the 150 ms background timer.
        player.setAppForeground(true)
        player.wantsPlayback = false
        player.isBuffering = false
        player.setAppForeground(false)
        try await Task.sleep(for: .milliseconds(20))
        player.setAppForeground(true)
        try await Task.sleep(for: .milliseconds(220))
        #expect(!player.isAudioHardwareSuspendedForIdle)
    }

    @Test("NowPlayingBridge publishes Dynamic Island audio mediaType, default rate, live-stream flag, and playback rate")
    func nowPlayingInfoIncludesDynamicIslandMetadataKeys() {
        let song = Song(
            videoId: "track-di-1",
            title: "Midnight Groove",
            artist: "Test Artist",
            durationSeconds: 245.0,
            albumName: "Hi-Res Sessions"
        )

        let playingInfo = NowPlayingBridge.buildNowPlayingInfo(
            song: song,
            elapsedSeconds: 42.5,
            durationSeconds: 245.0,
            isPlaying: true,
            playbackRate: 1.25
        )
        #expect(playingInfo[MPMediaItemPropertyTitle] as? String == "Midnight Groove")
        #expect(playingInfo[MPMediaItemPropertyArtist] as? String == "Test Artist")
        #expect(playingInfo[MPMediaItemPropertyAlbumTitle] as? String == "Hi-Res Sessions")
        #expect(playingInfo[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double == 42.5)
        #expect(playingInfo[MPMediaItemPropertyPlaybackDuration] as? Double == 245.0)
        #expect(playingInfo[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 1.25)
        #expect(playingInfo[MPNowPlayingInfoPropertyDefaultPlaybackRate] as? Double == 1.0)
        #expect(playingInfo[MPNowPlayingInfoPropertyMediaType] as? UInt == MPNowPlayingInfoMediaType.audio.rawValue)
        #expect(playingInfo[MPNowPlayingInfoPropertyIsLiveStream] as? Bool == false)

        let pausedInfo = NowPlayingBridge.buildNowPlayingInfo(
            song: song,
            elapsedSeconds: 42.5,
            durationSeconds: 245.0,
            isPlaying: false,
            playbackRate: 1.25
        )
        #expect(pausedInfo[MPNowPlayingInfoPropertyPlaybackRate] as? Double == 0.0)
        #expect(pausedInfo[MPNowPlayingInfoPropertyDefaultPlaybackRate] as? Double == 1.0)
    }

    @Test("Direct hardware routes (USB DAC, wired) use default routing policy while speaker/AirPlay/Bluetooth retain longFormAudio")
    @MainActor
    func routeAwareAudioSessionPolicySelection() async {
        // USB DAC must use direct hardware policy (.default) so CoreAudio honors 44.1 kHz instead of locking to 48 kHz
        let usbBackend = MockAudioSessionBackend { state in
            state.routeKind = .usbDAC
            state.hardwareSampleRateHz = 48_000
        }
        let usbSupervisor = AudioSessionSupervisor(backend: usbBackend)
        _ = await usbSupervisor.activateAsync(preferredSampleRateHz: 44_100, matchNativeRate: true)
        #expect(usbBackend.recordedOps.contains(.configurePlaybackPolicy(directHardware: true)))

        // AirPlay / Speaker / Bluetooth keep longFormAudio policy (directHardware == false)
        for routeKind in [AudioRouteKind.speaker, .airPlay, .bluetooth] {
            let backend = MockAudioSessionBackend { state in
                state.routeKind = routeKind
                state.hardwareSampleRateHz = 48_000
            }
            let supervisor = AudioSessionSupervisor(backend: backend)
            _ = await supervisor.activateAsync(preferredSampleRateHz: 44_100, matchNativeRate: true)
            #expect(backend.recordedOps.contains(.configurePlaybackPolicy(directHardware: false)))
            #expect(!backend.recordedOps.contains(.configurePlaybackPolicy(directHardware: true)))
        }
    }
}
