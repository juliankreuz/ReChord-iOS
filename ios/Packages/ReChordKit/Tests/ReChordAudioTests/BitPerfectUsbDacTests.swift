// ReChordAudioTests — Deterministic unit tests for CoreAudio UAC2 USB DAC native sample-rate switching,
// Auto Pure Path on USB DAC, direct-output policy, and backward-compatible settings backup.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import os
import Testing
@testable import ReChordAudio
@testable import ReChordCore

private final class MockAudioSessionBackend: AudioSessionBackend, @unchecked Sendable {
    enum Op: Equatable, Sendable {
        case configurePlayback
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
        var ops: [Op] = []
    }

    private let lock: OSAllocatedUnfairLock<State>

    init(_ configure: (inout State) -> Void = { _ in }) {
        var initial = State()
        configure(&initial)
        self.lock = OSAllocatedUnfairLock(initialState: initial)
    }

    var recordedOps: [Op] {
        lock.withLock { $0.ops }
    }

    func configurePlaybackCategory() throws {
        lock.withLock { $0.ops.append(.configurePlayback) }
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
        lock.withLock { state in
            state.ops.append(.setActive(active, notifyOthers: notifyOthers))
            state.isActive = active
            if active, let pending = state.pendingRateHz {
                if state.settleDelayReadsBeforeLock == 0 {
                    state.hardwareSampleRateHz = pending
                    state.pendingRateHz = nil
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
}
