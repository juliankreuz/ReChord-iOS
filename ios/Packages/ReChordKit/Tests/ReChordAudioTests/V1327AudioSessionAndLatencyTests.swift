// ReChordAudioTests — Regression tests for USB DAC unsupported-rate cooldown expiry,
// spatial capability preservation during AUHAL probe reconciliation, and latency/badge safety.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import os
import Testing
@testable import ReChordAudio
@testable import ReChordCore

private final class CooldownMockBackend: AudioSessionBackend, @unchecked Sendable {
    struct State: Sendable {
        var routeKind: AudioRouteKind = .usbDAC
        var portName: String = "MFiIAP2Device"
        var hardwareSampleRateHz: Int = 48_000
        var supportedRates: Set<Int> = [48_000]
        var isActive: Bool = true
        var failDeactivate: Bool = false
        var probedHardwareRateHz: Int? = nil
        var isSpatialAudioEnabled: Bool = true
        var renderingMode: AudioSpatialRenderingMode = .spatialAudio
        var outputLatencySeconds: TimeInterval = 0.01
        var ioBufferDurationSeconds: TimeInterval = 0.005
        var setPreferredCalls: [Int] = []
    }

    private let lock: OSAllocatedUnfairLock<State>

    init(_ configure: (inout State) -> Void = { _ in }) {
        var initial = State()
        configure(&initial)
        self.lock = OSAllocatedUnfairLock(initialState: initial)
    }

    func update(_ mutate: @Sendable (inout State) -> Void) {
        lock.withLock { mutate(&$0) }
    }

    var preferredCalls: [Int] {
        lock.withLock { $0.setPreferredCalls }
    }

    func configurePlaybackCategory() throws {}
    func configurePlaybackCategory(useDirectHardwarePolicy: Bool) throws {}

    func setPreferredSampleRate(_ sampleRate: Double) throws {
        let hz = Int(sampleRate.rounded())
        lock.withLock { state in
            state.setPreferredCalls.append(hz)
            if state.supportedRates.contains(hz) && !state.isActive {
                state.hardwareSampleRateHz = hz
            }
        }
    }

    func setActive(_ active: Bool, notifyOthers: Bool) throws {
        try lock.withLock { state in
            if !active && state.failDeactivate {
                throw NSError(domain: NSOSStatusErrorDomain, code: 560030580) // AVAudioSessionErrorCodeIsBusy
            }
            state.isActive = active
        }
    }

    func readSnapshot(requestedSampleRateHz: Int?) -> AudioRouteSnapshot {
        lock.withLock { state in
            AudioRouteSnapshot(
                routeKind: state.routeKind,
                portName: state.portName,
                hardwareSampleRateHz: state.hardwareSampleRateHz,
                requestedSampleRateHz: requestedSampleRateHz,
                outputChannels: 2,
                systemOutputVolume: 1.0,
                outputLatencySeconds: state.outputLatencySeconds,
                ioBufferDurationSeconds: state.ioBufferDurationSeconds,
                isSpatialAudioEnabled: state.isSpatialAudioEnabled,
                renderingMode: state.renderingMode
            )
        }
    }

    func waitForHardwareClockSettle() {}

    func probeHardwareOutputSampleRateHz() -> Int? {
        lock.withLock { $0.probedHardwareRateHz }
    }
}

@Suite("AudioSession Cooldown, Spatial Preservation & Badge Safety")
@MainActor
struct V1327AudioSessionAndLatencyTests {

    @Test("Failed rate switch enters bounded 15 s cooldown and retries cleanly after cooldown expires")
    func unsupportedRateCooldownExpiresAfterWindow() async {
        let nowBox = OSAllocatedUnfairLock<TimeInterval>(initialState: 100.0)
        let backend = CooldownMockBackend { state in
            state.supportedRates = [48_000]
            state.hardwareSampleRateHz = 48_000
        }
        let supervisor = AudioSessionSupervisor(
            backend: backend,
            nowProvider: { nowBox.withLock { $0 } }
        )

        // First attempt at 96 kHz fails because DAC only accepts 48 kHz -> enters 15 s cooldown.
        let first = await supervisor.activateAsync(preferredSampleRateHz: 96_000, matchNativeRate: true)
        #expect(first.hardwareSampleRateHz == 48_000)
        let callsAfterFirst = backend.preferredCalls.count
        #expect(callsAfterFirst >= 1)

        // Immediate retry within cooldown skips redundant renegotiation.
        nowBox.withLock { $0 = 105.0 }
        _ = await supervisor.activateAsync(preferredSampleRateHz: 96_000, matchNativeRate: true)
        #expect(backend.preferredCalls.count == callsAfterFirst)

        // Advance past 15 s cooldown and make DAC accept 96 kHz -> retries and locks cleanly!
        backend.update { $0.supportedRates.insert(96_000) }
        nowBox.withLock { $0 = 116.0 }
        let afterExpiry = await supervisor.activateAsync(preferredSampleRateHz: 96_000, matchNativeRate: true)
        #expect(afterExpiry.hardwareSampleRateHz == 96_000)
        #expect(backend.preferredCalls.count > callsAfterFirst)
    }

    @Test("Deactivation .isBusy failure does not permanently blacklist a supported rate")
    func busyDeactivationDoesNotBlacklistRate() async {
        let backend = CooldownMockBackend { state in
            state.supportedRates = [48_000, 96_000]
            state.hardwareSampleRateHz = 48_000
            state.failDeactivate = true
        }
        let supervisor = AudioSessionSupervisor(backend: backend)

        // First call fails deactivation with .isBusy -> cannot switch yet, must NOT blacklist 96 kHz.
        let busyResult = await supervisor.activateAsync(preferredSampleRateHz: 96_000, matchNativeRate: true)
        #expect(busyResult.hardwareSampleRateHz == 48_000)

        // Immediately once session is no longer busy, next call switches to 96 kHz without waiting for cooldown.
        backend.update { $0.failDeactivate = false }
        let recovered = await supervisor.activateAsync(preferredSampleRateHz: 96_000, matchNativeRate: true)
        #expect(recovered.hardwareSampleRateHz == 96_000)
    }

    @Test("Hardware probe reconciliation preserves spatial audio flags and renderingMode")
    func hardwareProbePreservesSpatialCapabilities() async {
        let backend = CooldownMockBackend { state in
            state.hardwareSampleRateHz = 48_000
            state.probedHardwareRateHz = 96_000
            state.isSpatialAudioEnabled = true
            state.renderingMode = .dolbyAtmos
        }
        let supervisor = AudioSessionSupervisor(backend: backend)
        let snap = await supervisor.activateAsync(preferredSampleRateHz: 96_000, matchNativeRate: true)
        #expect(snap.hardwareSampleRateHz == 96_000)
        #expect(snap.isSpatialAudioEnabled == true)
        #expect(snap.renderingMode == .dolbyAtmos)
    }

    @Test("Player engine exposes upgrading badge state and sanitizes non-finite/huge output latency safely")
    func playerEngineBadgeAndLatencySafety() async {
        let backend = CooldownMockBackend { state in
            state.outputLatencySeconds = .infinity
            state.ioBufferDurationSeconds = .nan
        }
        let supervisor = AudioSessionSupervisor(backend: backend)
        let engine = ReChordPlayerEngine(
            settings: AppSettings(),
            sessionSupervisor: supervisor,
            deferAudioSetup: true
        )

        engine.isUpgradingQuality = false
        engine.isBuffering = true
        engine.activeFormat = PlaybackAudioFormat()
        #expect(engine.isShowingUpgradingQualityBadge)

        engine.activeFormat = PlaybackAudioFormat(codecName: "FLAC", sourceSampleRateHz: 96_000, sourceBitDepth: 24)
        #expect(!engine.isShowingUpgradingQualityBadge)

        engine.isUpgradingQuality = true
        engine.isBuffering = false
        #expect(engine.isShowingUpgradingQualityBadge)

        // Activate supervisor with non-finite latency -> syncOutputLatency() must sanitize to 0 without trapping.
        _ = await supervisor.activateAsync(preferredSampleRateHz: 48_000, matchNativeRate: false)
        #expect(supervisor.currentRoute.outputLatencySeconds.isInfinite)
        engine.syncOutputLatency()
        #expect(engine.renderState.outputLatencyUs == 0)

        // Huge finite latency clamps cleanly to 5 s (5_000_000 us).
        backend.update {
            $0.outputLatencySeconds = 999.0
            $0.ioBufferDurationSeconds = 0.01
        }
        _ = await supervisor.activateAsync(preferredSampleRateHz: 48_000, matchNativeRate: false)
        engine.syncOutputLatency()
        #expect(engine.renderState.outputLatencyUs == 5_000_000)

        // Healthy finite latency propagates accurately (25 ms -> 25_000 us).
        backend.update { $0.outputLatencySeconds = 0.025 }
        _ = await supervisor.activateAsync(preferredSampleRateHz: 48_000, matchNativeRate: false)
        engine.syncOutputLatency()
        #expect(engine.renderState.outputLatencyUs == 25_000)
    }

    @Test("Stereo direct-hardware clamp applies only to 2ch USB DACs, preserving wired Atmos and multichannel USB")
    func stereoClampPolicyPreservesWiredAndMultichannelUsb() {
        #expect(
            AudioSessionSupervisor.shouldClampStereoDirectHardware(
                useDirectHardwarePolicy: true,
                routeKind: .usbDAC,
                maxOutputChannels: 2
            )
        )
        #expect(
            !AudioSessionSupervisor.shouldClampStereoDirectHardware(
                useDirectHardwarePolicy: true,
                routeKind: .usbDAC,
                maxOutputChannels: 8
            )
        )
        #expect(
            !AudioSessionSupervisor.shouldClampStereoDirectHardware(
                useDirectHardwarePolicy: true,
                routeKind: .wiredHeadphones,
                maxOutputChannels: 2
            )
        )
        #expect(
            !AudioSessionSupervisor.shouldClampStereoDirectHardware(
                useDirectHardwarePolicy: true,
                routeKind: .hdmi,
                maxOutputChannels: 2
            )
        )
        #expect(
            !AudioSessionSupervisor.shouldClampStereoDirectHardware(
                useDirectHardwarePolicy: false,
                routeKind: .usbDAC,
                maxOutputChannels: 2
            )
        )
    }

    @Test("Late hardware clock lock clears stale unsupported-rate cooldown and preserves probed rate")
    func lateHardwareClockLockClearsStaleCooldown() async {
        let nowBox = OSAllocatedUnfairLock<TimeInterval>(initialState: 200.0)
        let backend = CooldownMockBackend { state in
            state.supportedRates = [48_000]
            state.hardwareSampleRateHz = 48_000
        }
        let supervisor = AudioSessionSupervisor(
            backend: backend,
            nowProvider: { nowBox.withLock { $0 } }
        )

        // Initial 96 kHz request fails within poll window -> enters 15 s cooldown.
        let initial = await supervisor.activateAsync(preferredSampleRateHz: 96_000, matchNativeRate: true)
        #expect(initial.hardwareSampleRateHz == 48_000)

        // 2 seconds later (still inside cooldown), DAC finishes locking to 96 kHz while AVAudioSession lags at 48 kHz.
        backend.update { state in
            state.supportedRates = [48_000, 96_000]
            state.hardwareSampleRateHz = 48_000
            state.probedHardwareRateHz = 96_000
        }
        nowBox.withLock { $0 = 202.0 }

        let reconciled = await supervisor.activateAsync(preferredSampleRateHz: 96_000, matchNativeRate: true)
        #expect(reconciled.hardwareSampleRateHz == 96_000)

        // Because stale cooldown was cleared, a later drop back to 48 kHz retries 96 kHz immediately without waiting 15 s.
        backend.update { state in
            state.hardwareSampleRateHz = 48_000
            state.probedHardwareRateHz = nil
        }
        nowBox.withLock { $0 = 204.0 }
        let switched = await supervisor.activateAsync(preferredSampleRateHz: 96_000, matchNativeRate: true)
        #expect(switched.hardwareSampleRateHz == 96_000)
    }

    @Test("negotiateAudioSessionForTrack syncs currentRouteSnapshot for all transports and lateHardwareRateLock checks configured graph rate")
    func negotiateSyncsRouteSnapshotAndLateClockLockLogic() async {
        let backend = CooldownMockBackend { state in
            state.routeKind = .bluetooth
            state.portName = "AirPods Pro"
            state.hardwareSampleRateHz = 48_000
            state.isSpatialAudioEnabled = true
            state.renderingMode = .dolbyAtmos
        }
        let supervisor = AudioSessionSupervisor(backend: backend)
        let engine = ReChordPlayerEngine(
            settings: AppSettings(),
            sessionSupervisor: supervisor,
            deferAudioSetup: true
        )

        let negotiated = await engine.negotiateAudioSessionForTrack(
            preferredSampleRateHz: 48_000,
            matchNativeRate: false,
            preserveRemoteTransport: true
        )
        #expect(negotiated.routeKind == .bluetooth)
        #expect(engine.currentRouteSnapshot.routeKind == .bluetooth)
        #expect(engine.currentRouteSnapshot.portName == "AirPods Pro")
        #expect(engine.currentRouteSnapshot.isSpatialAudioEnabled == true)
        #expect(engine.currentRouteSnapshot.renderingMode == .dolbyAtmos)

        // Late UAC2 hardware clock lock triggers when hardware jumped to desired rate while configured graph is still at 48 kHz.
        #expect(
            ReChordPlayerEngine.shouldTriggerLateHardwareRateLock(
                routeSwitched: false,
                matchRate: true,
                desiredRateHz: 96_000,
                snapshotRateHz: 96_000,
                configuredGraphRateHz: 48_000
            )
        )
        // Does NOT trigger when configured graph already matches 96 kHz or when route switched / native match disabled.
        #expect(
            !ReChordPlayerEngine.shouldTriggerLateHardwareRateLock(
                routeSwitched: false,
                matchRate: true,
                desiredRateHz: 96_000,
                snapshotRateHz: 96_000,
                configuredGraphRateHz: 96_000
            )
        )
        #expect(
            !ReChordPlayerEngine.shouldTriggerLateHardwareRateLock(
                routeSwitched: true,
                matchRate: true,
                desiredRateHz: 96_000,
                snapshotRateHz: 96_000,
                configuredGraphRateHz: 48_000
            )
        )
        #expect(
            !ReChordPlayerEngine.shouldTriggerLateHardwareRateLock(
                routeSwitched: false,
                matchRate: false,
                desiredRateHz: 96_000,
                snapshotRateHz: 96_000,
                configuredGraphRateHz: 48_000
            )
        )
    }
}
