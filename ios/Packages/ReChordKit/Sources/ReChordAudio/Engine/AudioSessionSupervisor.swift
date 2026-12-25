// ReChordAudio — CoreAudio / AVAudioSession route, sample-rate, and interruption supervisor.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import AVFAudio
import Foundation
import os
import ReChordCore

/// Snapshot of the current iOS CoreAudio hardware route and sample rate.
public struct AudioRouteSnapshot: Sendable, Equatable {
    public let routeKind: AudioRouteKind
    public let portName: String
    public let hardwareSampleRateHz: Int
    /// Sample rate most recently requested by ReChord when native rate matching is enabled, if any.
    public let requestedSampleRateHz: Int?
    public let outputChannels: Int
    public let systemOutputVolume: Float
    public let outputLatencySeconds: Double
    public let ioBufferDurationSeconds: Double

    public var isHardwareRateMatched: Bool {
        guard let req = requestedSampleRateHz, req > 0 else { return false }
        return hardwareSampleRateHz == req
    }

    public init(
        routeKind: AudioRouteKind = .speaker,
        portName: String = "Speaker",
        hardwareSampleRateHz: Int = 48_000,
        requestedSampleRateHz: Int? = nil,
        outputChannels: Int = 2,
        systemOutputVolume: Float = 1.0,
        outputLatencySeconds: Double = 0,
        ioBufferDurationSeconds: Double = 0
    ) {
        self.routeKind = routeKind
        self.portName = portName
        self.hardwareSampleRateHz = hardwareSampleRateHz
        self.requestedSampleRateHz = requestedSampleRateHz
        self.outputChannels = outputChannels
        self.systemOutputVolume = systemOutputVolume
        self.outputLatencySeconds = outputLatencySeconds
        self.ioBufferDurationSeconds = ioBufferDurationSeconds
    }
}

/// Abstract CoreAudio session seam so native UAC2 sample-rate switching can be deterministically unit-tested.
internal protocol AudioSessionBackend: Sendable {
    func configurePlaybackCategory() throws
    func setPreferredSampleRate(_ sampleRate: Double) throws
    func setActive(_ active: Bool, notifyOthers: Bool) throws
    func readSnapshot(requestedSampleRateHz: Int?) -> AudioRouteSnapshot
    func waitForHardwareClockSettle()
}

private struct SystemAudioSessionBackend: AudioSessionBackend {
    func configurePlaybackCategory() throws {
        #if os(iOS)
        try AVAudioSession.sharedInstance().setCategory(
            .playback,
            mode: .default,
            policy: .longFormAudio,
            options: []
        )
        #endif
    }

    func setPreferredSampleRate(_ sampleRate: Double) throws {
        #if os(iOS)
        try AVAudioSession.sharedInstance().setPreferredSampleRate(sampleRate)
        #endif
    }

    func setActive(_ active: Bool, notifyOthers: Bool) throws {
        #if os(iOS)
        if active {
            try AVAudioSession.sharedInstance().setActive(true)
        } else {
            let options: AVAudioSession.SetActiveOptions = notifyOthers ? .notifyOthersOnDeactivation : []
            try AVAudioSession.sharedInstance().setActive(false, options: options)
        }
        #endif
    }

    func readSnapshot(requestedSampleRateHz: Int?) -> AudioRouteSnapshot {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        let output = session.currentRoute.outputs.first
        let kind = Self.mapPortType(output?.portType)
        let portName = output?.portName ?? kind.displayName
        let rate = Int(session.sampleRate.rounded())
        let channels = max(1, session.outputNumberOfChannels)
        return AudioRouteSnapshot(
            routeKind: kind,
            portName: portName,
            hardwareSampleRateHz: rate > 0 ? rate : 48_000,
            requestedSampleRateHz: requestedSampleRateHz,
            outputChannels: channels,
            systemOutputVolume: session.outputVolume,
            outputLatencySeconds: max(0, session.outputLatency),
            ioBufferDurationSeconds: max(0, session.ioBufferDuration)
        )
        #else
        return AudioRouteSnapshot(
            routeKind: .speaker,
            portName: "Mac Output",
            hardwareSampleRateHz: 48_000,
            requestedSampleRateHz: requestedSampleRateHz,
            outputChannels: 2,
            systemOutputVolume: 1.0,
            outputLatencySeconds: 0,
            ioBufferDurationSeconds: 0
        )
        #endif
    }

    func waitForHardwareClockSettle() {
        #if os(iOS)
        // Brief bounded pause on the serial sessionQueue so UAC2 USB DACs finish re-clocking.
        Thread.sleep(forTimeInterval: 0.06)
        #endif
    }

    #if os(iOS)
    private static func mapPortType(_ portType: AVAudioSession.Port?) -> AudioRouteKind {
        guard let portType else { return .unknown }
        switch portType {
        case .usbAudio:
            return .usbDAC
        case .headphones, .lineOut, .headsetMic:
            return .wiredHeadphones
        case .bluetoothA2DP, .bluetoothLE, .bluetoothHFP:
            return .bluetooth
        case .airPlay:
            return .airPlay
        case .HDMI, .displayPort:
            return .hdmi
        case .carAudio:
            return .carAudio
        case .builtInSpeaker, .builtInReceiver:
            return .speaker
        default:
            return .unknown
        }
    }
    #endif
}

public enum AudioSessionEvent: Sendable {
    case routeChanged(snapshot: AudioRouteSnapshot, shouldPauseForDisconnect: Bool)
    case interruptionBegan
    case interruptionEnded(shouldResume: Bool)
    case mediaServicesReset
    case volumeChanged(Float)
}

/// Manages `AVAudioSession` activation, CoreAudio USB DAC native sample-rate switching,
/// route changes, and interruptions cleanly without ever crashing on hardware disconnect.
@MainActor
public final class AudioSessionSupervisor {
    public private(set) var currentRoute: AudioRouteSnapshot = AudioRouteSnapshot()
    public var onEvent: ((AudioSessionEvent) -> Void)?

    private let backend: any AudioSessionBackend
    private nonisolated let sessionStateLock = OSAllocatedUnfairLock<Bool>(initialState: false)
    private nonisolated let lastRequestedRateLock = OSAllocatedUnfairLock<Int?>(initialState: nil)

    #if os(iOS)
    private nonisolated(unsafe) var notificationTokens: [NSObjectProtocol] = []
    private nonisolated(unsafe) var volumeObservation: NSKeyValueObservation?
    #endif

    public init() {
        self.backend = SystemAudioSessionBackend()
    }

    internal init(backend: any AudioSessionBackend) {
        self.backend = backend
    }

    deinit {
        #if os(iOS)
        let center = NotificationCenter.default
        for token in notificationTokens {
            center.removeObserver(token)
        }
        notificationTokens.removeAll()
        volumeObservation?.invalidate()
        volumeObservation = nil
        #endif
    }

    public func startObserving() {
        #if os(iOS)
        stopObserving()
        let session = AVAudioSession.sharedInstance()
        let center = NotificationCenter.default

        notificationTokens.append(
            center.addObserver(
                forName: AVAudioSession.routeChangeNotification,
                object: session,
                queue: .main
            ) { [weak self] notification in
                let rawReason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
                let reason = rawReason.flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
                let disconnected = (reason == .oldDeviceUnavailable)
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let snapshot = await self.refreshRouteSnapshotAsync()
                    self.onEvent?(.routeChanged(snapshot: snapshot, shouldPauseForDisconnect: disconnected))
                }
            }
        )

        notificationTokens.append(
            center.addObserver(
                forName: AVAudioSession.interruptionNotification,
                object: session,
                queue: .main
            ) { [weak self] notification in
                let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                let rawOptions = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
                MainActor.assumeIsolated {
                    guard let self else { return }
                    guard let rawType, let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }
                    switch type {
                    case .began:
                        self.onEvent?(.interruptionBegan)
                    case .ended:
                        let options = rawOptions.map(AVAudioSession.InterruptionOptions.init(rawValue:)) ?? []
                        self.onEvent?(.interruptionEnded(shouldResume: options.contains(.shouldResume)))
                    @unknown default:
                        break
                    }
                }
            }
        )

        notificationTokens.append(
            center.addObserver(
                forName: AVAudioSession.mediaServicesWereResetNotification,
                object: session,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    // mediaserverd reset invalidates existing KVO observers — re-register outputVolume KVO.
                    self.reattachVolumeObservation()
                    _ = await self.refreshRouteSnapshotAsync()
                    self.onEvent?(.mediaServicesReset)
                }
            }
        )

        reattachVolumeObservation()
        #endif
    }

    #if os(iOS)
    private func reattachVolumeObservation() {
        volumeObservation?.invalidate()
        let session = AVAudioSession.sharedInstance()
        volumeObservation = Self.observeOutputVolume(on: session) { [weak self] newVolume in
            guard let supervisor = self else { return }
            Task { @MainActor in
                _ = await supervisor.refreshRouteSnapshotAsync()
                supervisor.onEvent?(.volumeChanged(newVolume))
            }
        }
    }
    /// Registers `AVAudioSession.outputVolume` KVO strictly outside `@MainActor` isolation so
    /// CoreAudio/mediaserverd background KVO callbacks never trigger a Swift 6 main-queue assertion.
    nonisolated internal static func observeOutputVolume(
        on session: AVAudioSession,
        onChange: @escaping @Sendable (Float) -> Void
    ) -> NSKeyValueObservation {
        session.observe(\.outputVolume, options: [.new]) { _, change in
            guard let newVolume = change.newValue else { return }
            onChange(newVolume)
        }
    }
    #endif

    public func stopObserving() {
        #if os(iOS)
        let center = NotificationCenter.default
        for token in notificationTokens {
            center.removeObserver(token)
        }
        notificationTokens.removeAll()
        volumeObservation?.invalidate()
        volumeObservation = nil
        #endif
    }

    private static let sessionQueue = DispatchQueue(
        label: "com.rechord.audio.session",
        qos: .userInitiated
    )

    /// Configures and activates the iOS audio session off the main thread on a dedicated serial queue
    /// to prevent UI hang-risk faults while keeping CoreAudio activation/deactivation strictly ordered.
    ///
    /// When `matchNativeRate` is true and the desired sample rate differs from the active hardware clock
    /// (or `forceRateRenegotiation` is true), the session is cleanly deactivated before applying
    /// `setPreferredSampleRate` and reactivated so iOS CoreAudio UAC2 actually re-clocks USB DACs.
    @discardableResult
    public func activateAsync(
        preferredSampleRateHz: Int?,
        matchNativeRate: Bool,
        forceRateRenegotiation: Bool = false
    ) async -> AudioRouteSnapshot {
        await activateAsync(
            preferredSampleRateHz: preferredSampleRateHz,
            matchNativeRate: matchNativeRate,
            matchNativeRateForRoute: nil,
            forceRateRenegotiation: forceRateRenegotiation
        )
    }

    /// Evaluates native rate-matching policy against the live CoreAudio route read on `sessionQueue`,
    /// avoiding cold-start races when `currentRoute` has not yet refreshed.
    @discardableResult
    internal func activateAsync(
        preferredSampleRateHz: Int?,
        matchNativeRateForRoute: @escaping @Sendable (AudioRouteKind) -> Bool,
        forceRateRenegotiation: Bool = false
    ) async -> AudioRouteSnapshot {
        await activateAsync(
            preferredSampleRateHz: preferredSampleRateHz,
            matchNativeRate: false,
            matchNativeRateForRoute: matchNativeRateForRoute,
            forceRateRenegotiation: forceRateRenegotiation
        )
    }

    private func activateAsync(
        preferredSampleRateHz: Int?,
        matchNativeRate: Bool,
        matchNativeRateForRoute: (@Sendable (AudioRouteKind) -> Bool)?,
        forceRateRenegotiation: Bool
    ) async -> AudioRouteSnapshot {
        let backend = self.backend
        let stateLock = self.sessionStateLock
        let rateLock = self.lastRequestedRateLock
        let snapshot = await withCheckedContinuation { continuation in
            Self.sessionQueue.async {
                let result = Self.performActivate(
                    backend: backend,
                    sessionStateLock: stateLock,
                    lastRequestedRateLock: rateLock,
                    preferredSampleRateHz: preferredSampleRateHz,
                    matchNativeRate: matchNativeRate,
                    matchNativeRateForRoute: matchNativeRateForRoute,
                    forceRateRenegotiation: forceRateRenegotiation,
                    allowSettleWait: true
                )
                continuation.resume(returning: result)
            }
        }
        currentRoute = snapshot
        return snapshot
    }

    /// Synchronous convenience wrapper kept for compatibility; prefer `activateAsync` on `@MainActor`.
    @discardableResult
    public func activate(
        preferredSampleRateHz: Int?,
        matchNativeRate: Bool,
        forceRateRenegotiation: Bool = false
    ) -> AudioRouteSnapshot {
        let backend = self.backend
        let stateLock = self.sessionStateLock
        let rateLock = self.lastRequestedRateLock
        let snapshot = Self.sessionQueue.sync {
            Self.performActivate(
                backend: backend,
                sessionStateLock: stateLock,
                lastRequestedRateLock: rateLock,
                preferredSampleRateHz: preferredSampleRateHz,
                matchNativeRate: matchNativeRate,
                matchNativeRateForRoute: nil,
                forceRateRenegotiation: forceRateRenegotiation,
                allowSettleWait: false
            )
        }
        currentRoute = snapshot
        return snapshot
    }

    public func deactivate() {
        let backend = self.backend
        let stateLock = self.sessionStateLock
        Self.sessionQueue.async {
            if (try? backend.setActive(false, notifyOthers: true)) != nil {
                stateLock.withLock { $0 = false }
            }
        }
    }

    public func refreshRouteSnapshot() {
        let lastReq = lastRequestedRateLock.withLock { $0 }
        currentRoute = backend.readSnapshot(requestedSampleRateHz: lastReq)
    }

    /// Reads the current CoreAudio hardware route snapshot off `@MainActor` on the serial session queue
    /// so cold launch and background observer updates never block the UI thread on `mediaserverd` XPC.
    @discardableResult
    public func refreshRouteSnapshotAsync() async -> AudioRouteSnapshot {
        let backend = self.backend
        let rateLock = self.lastRequestedRateLock
        let snapshot = await withCheckedContinuation { continuation in
            Self.sessionQueue.async {
                let lastReq = rateLock.withLock { $0 }
                continuation.resume(returning: backend.readSnapshot(requestedSampleRateHz: lastReq))
            }
        }
        currentRoute = snapshot
        return snapshot
    }

    nonisolated private static func performActivate(
        backend: any AudioSessionBackend,
        sessionStateLock: OSAllocatedUnfairLock<Bool>,
        lastRequestedRateLock: OSAllocatedUnfairLock<Int?>,
        preferredSampleRateHz: Int?,
        matchNativeRate: Bool,
        matchNativeRateForRoute: (@Sendable (AudioRouteKind) -> Bool)?,
        forceRateRenegotiation: Bool,
        allowSettleWait: Bool
    ) -> AudioRouteSnapshot {
        let before = backend.readSnapshot(requestedSampleRateHz: nil)
        let policyAllowsMatch = matchNativeRateForRoute?(before.routeKind) ?? matchNativeRate
        let validPreferredRate: Int? = {
            guard policyAllowsMatch,
                  before.routeKind.supportsNativeClockSwitching,
                  let rate = preferredSampleRateHz,
                  rate >= 8_000, rate <= 768_000 else {
                return nil
            }
            return rate
        }()

        let previousRequestedRate = lastRequestedRateLock.withLock { current -> Int? in
            let prev = current
            current = validPreferredRate
            return prev
        }

        let wasActive = sessionStateLock.withLock { $0 }
        let rateDiffers: Bool = {
            guard let target = validPreferredRate else { return false }
            return abs(before.hardwareSampleRateHz - target) >= 1
        }()
        let needsReclockCycle = validPreferredRate != nil
            && before.routeKind.supportsNativeClockSwitching
            && (rateDiffers || forceRateRenegotiation)

        do {
            if needsReclockCycle, let targetRate = validPreferredRate {
                // CoreAudio UAC2 USB DACs routinely ignore setPreferredSampleRate while the audio session
                // stays active at an old clock (e.g. 48 kHz -> 44.1 kHz). Cycle inactive -> rate -> active
                // without notifying other apps so our own playback stays exclusive.
                if wasActive || rateDiffers || forceRateRenegotiation {
                    if (try? backend.setActive(false, notifyOthers: false)) != nil {
                        sessionStateLock.withLock { $0 = false }
                    }
                }
                try backend.configurePlaybackCategory()
                try? backend.setPreferredSampleRate(Double(targetRate))
                try backend.setActive(true, notifyOthers: false)
                sessionStateLock.withLock { $0 = true }

                var after = backend.readSnapshot(requestedSampleRateHz: targetRate)
                if allowSettleWait
                    && after.routeKind.supportsNativeClockSwitching
                    && abs(after.hardwareSampleRateHz - targetRate) >= 1 {
                    backend.waitForHardwareClockSettle()
                    after = backend.readSnapshot(requestedSampleRateHz: targetRate)
                    if after.routeKind.supportsNativeClockSwitching
                        && abs(after.hardwareSampleRateHz - targetRate) >= 1 {
                        // One bounded retry for slower UAC2 USB DACs that need a second renegotiation pass.
                        if (try? backend.setActive(false, notifyOthers: false)) != nil {
                            sessionStateLock.withLock { $0 = false }
                        }
                        try? backend.setPreferredSampleRate(Double(targetRate))
                        if (try? backend.setActive(true, notifyOthers: false)) != nil {
                            sessionStateLock.withLock { $0 = true }
                        }
                        after = backend.readSnapshot(requestedSampleRateHz: targetRate)
                    }
                }
                if !after.routeKind.supportsNativeClockSwitching {
                    lastRequestedRateLock.withLock { $0 = nil }
                    try? backend.setPreferredSampleRate(0)
                    return backend.readSnapshot(requestedSampleRateHz: nil)
                }
                return after
            }

            try backend.configurePlaybackCategory()
            if let targetRate = validPreferredRate {
                // Hardware is already at the requested rate; keep session active for gapless continuity.
                try? backend.setPreferredSampleRate(Double(targetRate))
            } else if previousRequestedRate != nil {
                // Unpin any previously requested hardware sample rate when native matching is disabled
                // or playback moved to a fixed-clock route.
                try? backend.setPreferredSampleRate(0)
            }
            try backend.setActive(true, notifyOthers: false)
            sessionStateLock.withLock { $0 = true }
        } catch {
            // Fail closed: keep playing on whatever active hardware format CoreAudio grants.
        }
        return backend.readSnapshot(requestedSampleRateHz: validPreferredRate)
    }
}
