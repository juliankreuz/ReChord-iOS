// ReChordAudio — CoreAudio / AVAudioSession route, sample-rate, and interruption supervisor.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import AudioToolbox
import AVFAudio
import Foundation
import os
import ReChordCore

/// Resolved iOS system spatial / Dolby rendering mode reported by `AVAudioSession.renderingMode`.
public enum AudioSpatialRenderingMode: String, Sendable, Equatable {
    case notApplicable
    case monoStereo
    case surround
    case spatialAudio
    case dolbyAudio
    case dolbyAtmos

    /// True when iOS is actively rendering Dolby Atmos, Dolby Audio, surround, or Apple Spatial Audio.
    public var isSpatialOrAtmos: Bool {
        switch self {
        case .dolbyAtmos, .dolbyAudio, .spatialAudio, .surround:
            return true
        case .notApplicable, .monoStereo:
            return false
        }
    }

    /// Concise user-facing label for Audio Output & Audio Pipeline sheets.
    public var displayLabel: String? {
        switch self {
        case .dolbyAtmos: return "Dolby Atmos"
        case .dolbyAudio: return "Dolby Audio"
        case .spatialAudio: return "Apple Spatial Audio"
        case .surround: return "Surround"
        case .monoStereo, .notApplicable: return nil
        }
    }
}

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
    /// True when the active iOS output port (e.g. AirPods, Beats, built-in speakers) has Apple Spatial Audio enabled.
    public let isSpatialAudioEnabled: Bool
    /// Active system rendering mode reported by `AVAudioSession.renderingMode` (iOS 17.2+ / iOS 18+).
    public let renderingMode: AudioSpatialRenderingMode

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
        ioBufferDurationSeconds: Double = 0,
        isSpatialAudioEnabled: Bool = false,
        renderingMode: AudioSpatialRenderingMode = .notApplicable
    ) {
        self.routeKind = routeKind
        self.portName = portName
        self.hardwareSampleRateHz = hardwareSampleRateHz
        self.requestedSampleRateHz = requestedSampleRateHz
        self.outputChannels = outputChannels
        self.systemOutputVolume = systemOutputVolume
        self.outputLatencySeconds = outputLatencySeconds
        self.ioBufferDurationSeconds = ioBufferDurationSeconds
        self.isSpatialAudioEnabled = isSpatialAudioEnabled
        self.renderingMode = renderingMode
    }
}

/// Abstract CoreAudio session seam so native UAC2 sample-rate switching can be deterministically unit-tested.
internal protocol AudioSessionBackend: Sendable {
    func configurePlaybackCategory() throws
    /// Route-aware playback category configuration: uses `.default` route-sharing policy on
    /// clock-switchable direct hardware routes (USB DAC, wired, HDMI) so iOS CoreAudio does not
    /// pin the hardware clock at 48 kHz via `.longFormAudio`, while keeping `.longFormAudio`
    /// on AirPlay, Bluetooth, speaker, and CarPlay routes.
    func configurePlaybackCategory(useDirectHardwarePolicy: Bool) throws
    func setPreferredSampleRate(_ sampleRate: Double) throws
    func setActive(_ active: Bool, notifyOthers: Bool) throws
    func readSnapshot(requestedSampleRateHz: Int?) -> AudioRouteSnapshot
    func waitForHardwareClockSettle()
    /// Queries CoreAudio's live output-node hardware sample rate when `AVAudioSession.sampleRate`
    /// lags behind a newly switched UAC2 USB DAC clock (known iOS 18+ `AVAudioSession` quirk).
    func probeHardwareOutputSampleRateHz() -> Int?
}

extension AudioSessionBackend {
    func configurePlaybackCategory(useDirectHardwarePolicy: Bool) throws {
        try configurePlaybackCategory()
    }
    func probeHardwareOutputSampleRateHz() -> Int? { nil }
}

private struct SystemAudioSessionBackend: AudioSessionBackend {
    func configurePlaybackCategory() throws {
        try configurePlaybackCategory(useDirectHardwarePolicy: false)
    }

    func configurePlaybackCategory(useDirectHardwarePolicy: Bool) throws {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        let policy: AVAudioSession.RouteSharingPolicy = useDirectHardwarePolicy ? .default : .longFormAudio
        try session.setCategory(
            .playback,
            mode: .default,
            policy: policy,
            options: []
        )
        let currentOutputPort = session.currentRoute.outputs.first?.portType
        let currentRouteKind = Self.mapPortType(currentOutputPort)
        let maxChannels = session.maximumOutputNumberOfChannels
        let isStereoDirectHardware = AudioSessionSupervisor.shouldClampStereoDirectHardware(
            useDirectHardwarePolicy: useDirectHardwarePolicy,
            routeKind: currentRouteKind,
            maxOutputChannels: maxChannels
        )
        if isStereoDirectHardware {
            // Keep stereo direct hardware paths strictly 2-channel so iOS CoreAudio does not
            // force a multichannel spatial mixer onto a stereo UAC2 USB DAC.
            try? session.setSupportsMultichannelContent(false)
            if maxChannels >= 1 {
                try? session.setPreferredOutputNumberOfChannels(min(2, maxChannels))
            }
        } else {
            // Enable multichannel & Dolby Atmos / Apple Spatial Audio output on AirPods,
            // built-in spatial speakers, AirPlay, CarPlay, and HDMI per Apple AVFAudio guidelines.
            try? session.setSupportsMultichannelContent(true)
            if maxChannels >= 1 {
                try? session.setPreferredOutputNumberOfChannels(maxChannels)
            }
        }
        #endif
    }

    func setPreferredSampleRate(_ sampleRate: Double) throws {
        #if os(iOS)
        try AVAudioSession.sharedInstance().setPreferredSampleRate(sampleRate)
        #endif
    }

    func setActive(_ active: Bool, notifyOthers: Bool) throws {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        if active {
            try session.setActive(true)
        } else {
            let options: AVAudioSession.SetActiveOptions = notifyOthers ? .notifyOthersOnDeactivation : []
            do {
                try session.setActive(false, options: options)
            } catch let error as NSError where
                error.domain == NSOSStatusErrorDomain
                && error.code == AVAudioSession.ErrorCode.isBusy.rawValue {
                // Retry once after a brief bounded yield so newly torn-down audio units finish
                // releasing I/O; rethrow if still busy so callers never mistake a busy session
                // for an unsupported DAC sample rate.
                Thread.sleep(forTimeInterval: 0.035)
                try session.setActive(false, options: options)
            }
        }
        #endif
    }

    func readSnapshot(requestedSampleRateHz: Int?) -> AudioRouteSnapshot {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        let output = session.currentRoute.outputs.first
        let kind = Self.mapPortType(output?.portType)
        let portName = output?.portName ?? kind.displayName
        let rawRate = session.sampleRate
        let rate = (rawRate.isFinite && rawRate >= 8_000 && rawRate <= 1_536_000)
            ? Int(rawRate.rounded())
            : 48_000
        let channels = max(1, session.outputNumberOfChannels)
        let outputLatency = session.outputLatency.isFinite ? max(0, session.outputLatency) : 0
        let ioBufferDuration = session.ioBufferDuration.isFinite ? max(0, session.ioBufferDuration) : 0
        return AudioRouteSnapshot(
            routeKind: kind,
            portName: portName,
            hardwareSampleRateHz: rate,
            requestedSampleRateHz: requestedSampleRateHz,
            outputChannels: channels,
            systemOutputVolume: session.outputVolume,
            outputLatencySeconds: outputLatency,
            ioBufferDurationSeconds: ioBufferDuration,
            isSpatialAudioEnabled: output?.isSpatialAudioEnabled ?? false,
            renderingMode: Self.mapRenderingMode(session.renderingMode)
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
        // Bounded 75 ms poll slice on the serial sessionQueue so slower UAC2 USB DACs finish
        // re-clocking (4 polls = 300 ms per pass) without blocking longer once the clock locks.
        Thread.sleep(forTimeInterval: 0.075)
        #endif
    }

    func probeHardwareOutputSampleRateHz() -> Int? {
        #if os(iOS)
        // Lightweight non-competing CoreAudio device sample-rate query: avoids spinning up a
        // second AVAudioEngine whose prepare()/stop() can destabilize an active UAC2 render graph.
        var asbd = AudioStreamBasicDescription(
            mSampleRate: 48_000,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 8,
            mFramesPerPacket: 1,
            mBytesPerFrame: 8,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        var queue: AudioQueueRef?
        let status = AudioQueueNewOutput(
            &asbd,
            { _, _, _ in },
            nil,
            nil,
            nil,
            0,
            &queue
        )
        guard status == noErr, let queue else { return nil }
        defer { AudioQueueDispose(queue, true) }

        var deviceRate: Float64 = 0
        var propSize = UInt32(MemoryLayout<Float64>.size)
        let propStatus = AudioQueueGetProperty(
            queue,
            kAudioQueueDeviceProperty_SampleRate,
            &deviceRate,
            &propSize
        )
        guard propStatus == noErr,
              deviceRate.isFinite,
              deviceRate >= 8_000,
              deviceRate <= 1_536_000 else {
            return nil
        }
        return Int(deviceRate.rounded())
        #else
        return nil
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

    private static func mapRenderingMode(_ mode: AVAudioSession.RenderingMode) -> AudioSpatialRenderingMode {
        switch mode {
        case .notApplicable:
            return .notApplicable
        case .monoStereo:
            return .monoStereo
        case .surround:
            return .surround
        case .spatialAudio:
            return .spatialAudio
        case .dolbyAudio:
            return .dolbyAudio
        case .dolbyAtmos:
            return .dolbyAtmos
        @unknown default:
            return .notApplicable
        }
    }
    #endif
}

public enum AudioSessionEvent: Sendable {
    case routeChanged(snapshot: AudioRouteSnapshot, shouldPauseForDisconnect: Bool)
    case spatialCapabilitiesChanged(snapshot: AudioRouteSnapshot)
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

    private struct UnsupportedRateKey: Hashable, Sendable {
        let routeKind: AudioRouteKind
        let portName: String
        let rateHz: Int
    }

    private let backend: any AudioSessionBackend
    private nonisolated let nowProvider: @Sendable () -> TimeInterval
    private nonisolated let sessionStateLock = OSAllocatedUnfairLock<Bool>(initialState: false)
    private nonisolated let lastRequestedRateLock = OSAllocatedUnfairLock<Int?>(initialState: nil)
    private nonisolated let unsupportedRatesLock = OSAllocatedUnfairLock<[UnsupportedRateKey: TimeInterval]>(initialState: [:])
    internal nonisolated static let unsupportedRateCooldownSeconds: TimeInterval = 15.0

    #if os(iOS)
    private nonisolated(unsafe) var notificationTokens: [NSObjectProtocol] = []
    private nonisolated(unsafe) var volumeObservation: NSKeyValueObservation?
    #endif

    public init() {
        self.backend = SystemAudioSessionBackend()
        self.nowProvider = { ProcessInfo.processInfo.systemUptime }
    }

    internal init(
        backend: any AudioSessionBackend,
        nowProvider: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.backend = backend
        self.nowProvider = nowProvider
    }

    /// Marks the supervisor's tracked audio-session state as inactive (e.g. when iOS interrupts
    /// playback or resets `mediaserverd`) so the next activation runs full cold-start verification.
    internal func markSessionInactive() {
        sessionStateLock.withLock { $0 = false }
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
                let deviceTopologyChanged = (reason == .newDeviceAvailable || reason == .oldDeviceUnavailable)
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let previousRoute = self.currentRoute
                    let snapshot = await self.refreshRouteSnapshotAsync()
                    if deviceTopologyChanged
                        || snapshot.routeKind != previousRoute.routeKind
                        || snapshot.portName != previousRoute.portName {
                        self.unsupportedRatesLock.withLock { $0.removeAll() }
                    }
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
                        self.markSessionInactive()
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
                    self.markSessionInactive()
                    self.unsupportedRatesLock.withLock { $0.removeAll() }
                    // mediaserverd reset invalidates existing KVO observers — re-register outputVolume KVO.
                    self.reattachVolumeObservation()
                    _ = await self.refreshRouteSnapshotAsync()
                    self.onEvent?(.mediaServicesReset)
                }
            }
        )

        notificationTokens.append(
            center.addObserver(
                forName: AVAudioSession.spatialPlaybackCapabilitiesChangedNotification,
                object: session,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let snapshot = await self.refreshRouteSnapshotAsync()
                    self.onEvent?(.spatialCapabilitiesChanged(snapshot: snapshot))
                }
            }
        )

        notificationTokens.append(
            center.addObserver(
                forName: AVAudioSession.renderingModeChangeNotification,
                object: session,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let snapshot = await self.refreshRouteSnapshotAsync()
                    self.onEvent?(.spatialCapabilitiesChanged(snapshot: snapshot))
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
        let nowProvider = self.nowProvider
        let stateLock = self.sessionStateLock
        let rateLock = self.lastRequestedRateLock
        let unsupportedLock = self.unsupportedRatesLock
        let snapshot = await withCheckedContinuation { continuation in
            Self.sessionQueue.async {
                let result = Self.performActivate(
                    backend: backend,
                    nowProvider: nowProvider,
                    sessionStateLock: stateLock,
                    lastRequestedRateLock: rateLock,
                    unsupportedRatesLock: unsupportedLock,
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
        let nowProvider = self.nowProvider
        let stateLock = self.sessionStateLock
        let rateLock = self.lastRequestedRateLock
        let unsupportedLock = self.unsupportedRatesLock
        let snapshot = Self.sessionQueue.sync {
            Self.performActivate(
                backend: backend,
                nowProvider: nowProvider,
                sessionStateLock: stateLock,
                lastRequestedRateLock: rateLock,
                unsupportedRatesLock: unsupportedLock,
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
        let isActive = sessionStateLock.withLock { $0 }
        let raw = backend.readSnapshot(requestedSampleRateHz: lastReq)
        currentRoute = isActive
            ? Self.reconcileSnapshotWithHardwareProbe(raw, expectedRateHz: lastReq, backend: backend)
            : raw
    }

    /// Reads the current CoreAudio hardware route snapshot off `@MainActor` on the serial session queue
    /// so cold launch and background observer updates never block the UI thread on `mediaserverd` XPC.
    @discardableResult
    public func refreshRouteSnapshotAsync() async -> AudioRouteSnapshot {
        let backend = self.backend
        let rateLock = self.lastRequestedRateLock
        let stateLock = self.sessionStateLock
        let snapshot = await withCheckedContinuation { continuation in
            Self.sessionQueue.async {
                let lastReq = rateLock.withLock { $0 }
                let isActive = stateLock.withLock { $0 }
                let raw = backend.readSnapshot(requestedSampleRateHz: lastReq)
                let reconciled = isActive
                    ? Self.reconcileSnapshotWithHardwareProbe(raw, expectedRateHz: lastReq, backend: backend)
                    : raw
                continuation.resume(returning: reconciled)
            }
        }
        currentRoute = snapshot
        return snapshot
    }

    nonisolated private static func performActivate(
        backend: any AudioSessionBackend,
        nowProvider: @Sendable () -> TimeInterval,
        sessionStateLock: OSAllocatedUnfairLock<Bool>,
        lastRequestedRateLock: OSAllocatedUnfairLock<Int?>,
        unsupportedRatesLock: OSAllocatedUnfairLock<[UnsupportedRateKey: TimeInterval]>,
        preferredSampleRateHz: Int?,
        matchNativeRate: Bool,
        matchNativeRateForRoute: (@Sendable (AudioRouteKind) -> Bool)?,
        forceRateRenegotiation: Bool,
        allowSettleWait: Bool
    ) -> AudioRouteSnapshot {
        var before = backend.readSnapshot(requestedSampleRateHz: nil)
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
        // On iOS 18+, AVAudioSession.sampleRate can remain stuck at 48 kHz after CoreAudio AUHAL
        // already locked to 96/192 kHz (or 44.1 kHz). Reconcile against the live AUHAL probe
        // whenever the reported session rate disagrees with EITHER the new target rate OR the
        // previously requested rate so both 192 kHz -> 192 kHz (gapless) and 192 kHz -> 48 kHz
        // (reclock back down to 48 kHz) observe the true hardware clock.
        var detectedStaleSessionRate = false
        if wasActive && before.routeKind.supportsNativeClockSwitching {
            let disagreesWithTarget = validPreferredRate.map { abs(before.hardwareSampleRateHz - $0) >= 1 } ?? false
            let disagreesWithPrevious = previousRequestedRate.map { abs(before.hardwareSampleRateHz - $0) >= 1 } ?? false
            if (disagreesWithTarget || disagreesWithPrevious),
               let probedRate = backend.probeHardwareOutputSampleRateHz(),
               abs(probedRate - before.hardwareSampleRateHz) >= 1 {
                before = snapshotWithHardwareRate(before, rateHz: probedRate)
                detectedStaleSessionRate = true
            }
        }
        let rateDiffers: Bool = {
            guard let target = validPreferredRate else { return false }
            return abs(before.hardwareSampleRateHz - target) >= 1
        }()
        let unsupportedKey: UnsupportedRateKey? = validPreferredRate.map {
            UnsupportedRateKey(routeKind: before.routeKind, portName: before.portName, rateHz: $0)
        }
        let knownUnsupportedRate: Bool = {
            guard !forceRateRenegotiation, let key = unsupportedKey else { return false }
            let now = nowProvider()
            return unsupportedRatesLock.withLock { dict in
                guard let recordedAt = dict[key] else { return false }
                if now - recordedAt < Self.unsupportedRateCooldownSeconds {
                    return true
                }
                dict.removeValue(forKey: key)
                return false
            }
        }()
        let needsReclockCycle = validPreferredRate != nil
            && before.routeKind.supportsNativeClockSwitching
            && !knownUnsupportedRate
            && (rateDiffers || forceRateRenegotiation)

        do {
            if needsReclockCycle, let targetRate = validPreferredRate {
                // CoreAudio UAC2 USB DACs routinely ignore setPreferredSampleRate while the audio session
                // stays active at an old clock (e.g. 48 kHz -> 44.1 kHz). Cycle inactive -> rate -> active
                // without notifying other apps so our own playback stays exclusive.
                var didDeactivateBeforeRequest = false
                if wasActive || rateDiffers || forceRateRenegotiation {
                    if (try? backend.setActive(false, notifyOthers: false)) != nil {
                        sessionStateLock.withLock { $0 = false }
                        didDeactivateBeforeRequest = true
                    }
                }
                try backend.configurePlaybackCategory(useDirectHardwarePolicy: true)
                try? backend.setPreferredSampleRate(Double(targetRate))
                try backend.setActive(true, notifyOthers: false)
                sessionStateLock.withLock { $0 = true }

                var after = settleAndVerifySnapshot(
                    backend: backend,
                    targetRate: targetRate,
                    allowSettleWait: allowSettleWait,
                    maxPolls: 4,
                    preferHardwareProbe: detectedStaleSessionRate
                )
                if allowSettleWait
                    && after.routeKind.supportsNativeClockSwitching
                    && abs(after.hardwareSampleRateHz - targetRate) >= 1 {
                    // One bounded retry for slower UAC2 USB DACs that need a second renegotiation pass.
                    if (try? backend.setActive(false, notifyOthers: false)) != nil {
                        sessionStateLock.withLock { $0 = false }
                        didDeactivateBeforeRequest = true
                    }
                    try? backend.setPreferredSampleRate(Double(targetRate))
                    if (try? backend.setActive(true, notifyOthers: false)) != nil {
                        sessionStateLock.withLock { $0 = true }
                        after = settleAndVerifySnapshot(
                            backend: backend,
                            targetRate: targetRate,
                            allowSettleWait: true,
                            maxPolls: 4,
                            preferHardwareProbe: detectedStaleSessionRate
                        )
                    } else {
                        after = backend.readSnapshot(requestedSampleRateHz: targetRate)
                    }
                }
                if !after.routeKind.supportsNativeClockSwitching {
                    lastRequestedRateLock.withLock { $0 = nil }
                    try? backend.setPreferredSampleRate(0)
                    return backend.readSnapshot(requestedSampleRateHz: nil)
                }
                let resultKey = UnsupportedRateKey(
                    routeKind: after.routeKind,
                    portName: after.portName,
                    rateHz: targetRate
                )
                if abs(after.hardwareSampleRateHz - targetRate) < 1 {
                    unsupportedRatesLock.withLock { _ = $0.removeValue(forKey: resultKey) }
                } else if allowSettleWait && didDeactivateBeforeRequest && sessionStateLock.withLock({ $0 }) {
                    let recordedAt = nowProvider()
                    unsupportedRatesLock.withLock { $0[resultKey] = recordedAt }
                }
                return after
            }

            let useDirectPolicy = validPreferredRate != nil && before.routeKind.supportsNativeClockSwitching
            try backend.configurePlaybackCategory(useDirectHardwarePolicy: useDirectPolicy)
            if let targetRate = validPreferredRate {
                // Hardware already appears at the requested rate (or rate is known unsupported on this DAC).
                if !knownUnsupportedRate {
                    try? backend.setPreferredSampleRate(Double(targetRate))
                }
            } else if previousRequestedRate != nil {
                // Unpin any previously requested hardware sample rate when native matching is disabled
                // or playback moved to a fixed-clock route.
                try? backend.setPreferredSampleRate(0)
            }
            try backend.setActive(true, notifyOthers: false)
            sessionStateLock.withLock { $0 = true }

            if let targetRate = validPreferredRate {
                if knownUnsupportedRate {
                    let snap = backend.readSnapshot(requestedSampleRateHz: targetRate)
                    let sameRoute = snap.routeKind == before.routeKind && snap.portName == before.portName
                    let lockedRate = abs(snap.hardwareSampleRateHz - targetRate) < 1
                        ? snap.hardwareSampleRateHz
                        : (sameRoute && abs(before.hardwareSampleRateHz - targetRate) < 1 ? before.hardwareSampleRateHz : nil)
                    if snap.routeKind.supportsNativeClockSwitching, let lockedRate {
                        let resultKey = UnsupportedRateKey(
                            routeKind: snap.routeKind,
                            portName: snap.portName,
                            rateHz: targetRate
                        )
                        unsupportedRatesLock.withLock { _ = $0.removeValue(forKey: resultKey) }
                        return snapshotWithHardwareRate(snap, rateHz: lockedRate)
                    }
                    return snap
                }
                var postActivate = settleAndVerifySnapshot(
                    backend: backend,
                    targetRate: targetRate,
                    allowSettleWait: allowSettleWait && !wasActive,
                    maxPolls: 3,
                    preferHardwareProbe: detectedStaleSessionRate
                )
                // Cold-start & interruption drift guard: an inactive or preempted AVAudioSession cache
                // can report a stale rate before activation and wake up at 48 kHz. Because `before`
                // matched `targetRate`, any mismatch after `setActive(true)` indicates unexpected drift.
                var didDeactivateForDrift = false
                if postActivate.routeKind.supportsNativeClockSwitching
                    && abs(postActivate.hardwareSampleRateHz - targetRate) >= 1 {
                    if (try? backend.setActive(false, notifyOthers: false)) != nil {
                        sessionStateLock.withLock { $0 = false }
                        didDeactivateForDrift = true
                    }
                    try? backend.setPreferredSampleRate(Double(targetRate))
                    if (try? backend.setActive(true, notifyOthers: false)) != nil {
                        sessionStateLock.withLock { $0 = true }
                        postActivate = settleAndVerifySnapshot(
                            backend: backend,
                            targetRate: targetRate,
                            allowSettleWait: allowSettleWait,
                            maxPolls: 4,
                            preferHardwareProbe: detectedStaleSessionRate
                        )
                    } else {
                        postActivate = backend.readSnapshot(requestedSampleRateHz: targetRate)
                    }
                }
                if !postActivate.routeKind.supportsNativeClockSwitching {
                    lastRequestedRateLock.withLock { $0 = nil }
                    try? backend.setPreferredSampleRate(0)
                    return backend.readSnapshot(requestedSampleRateHz: nil)
                }
                let resultKey = UnsupportedRateKey(
                    routeKind: postActivate.routeKind,
                    portName: postActivate.portName,
                    rateHz: targetRate
                )
                if abs(postActivate.hardwareSampleRateHz - targetRate) < 1 {
                    unsupportedRatesLock.withLock { _ = $0.removeValue(forKey: resultKey) }
                } else if allowSettleWait && didDeactivateForDrift && sessionStateLock.withLock({ $0 }) {
                    let recordedAt = nowProvider()
                    unsupportedRatesLock.withLock { $0[resultKey] = recordedAt }
                }
                return postActivate
            }
        } catch {
            // Fail closed: keep playing on whatever active hardware format CoreAudio grants.
        }
        return backend.readSnapshot(requestedSampleRateHz: validPreferredRate)
    }

    nonisolated private static func reconcileSnapshotWithHardwareProbe(
        _ snapshot: AudioRouteSnapshot,
        expectedRateHz: Int?,
        backend: any AudioSessionBackend
    ) -> AudioRouteSnapshot {
        guard snapshot.routeKind.supportsNativeClockSwitching,
              let expected = expectedRateHz,
              abs(snapshot.hardwareSampleRateHz - expected) >= 1,
              let probedRate = backend.probeHardwareOutputSampleRateHz(),
              abs(probedRate - expected) < 1 else {
            return snapshot
        }
        return snapshotWithHardwareRate(snapshot, rateHz: probedRate)
    }

    nonisolated private static func settleAndVerifySnapshot(
        backend: any AudioSessionBackend,
        targetRate: Int,
        allowSettleWait: Bool,
        maxPolls: Int,
        preferHardwareProbe: Bool = false
    ) -> AudioRouteSnapshot {
        func readEffectiveSnapshot() -> AudioRouteSnapshot {
            let raw = backend.readSnapshot(requestedSampleRateHz: targetRate)
            if preferHardwareProbe,
               raw.routeKind.supportsNativeClockSwitching,
               let probed = backend.probeHardwareOutputSampleRateHz() {
                return snapshotWithHardwareRate(raw, rateHz: probed)
            }
            return raw
        }

        var snapshot = readEffectiveSnapshot()
        var didEarlyProbe = false
        if allowSettleWait
            && snapshot.routeKind.supportsNativeClockSwitching
            && abs(snapshot.hardwareSampleRateHz - targetRate) >= 1 {
            let polls = max(0, maxPolls)
            for pollIndex in 0..<polls {
                backend.waitForHardwareClockSettle()
                snapshot = readEffectiveSnapshot()
                if !snapshot.routeKind.supportsNativeClockSwitching
                    || abs(snapshot.hardwareSampleRateHz - targetRate) < 1 {
                    break
                }
                // On iOS 18+, AVAudioSession.sampleRate can stay stuck at 48 kHz even after CoreAudio
                // AUHAL has already locked to the target UAC2 rate. Probe once after the first settle
                // slice so we reconcile immediately without burning all remaining polls.
                if !preferHardwareProbe && pollIndex == 0 {
                    didEarlyProbe = true
                    if let probedRate = backend.probeHardwareOutputSampleRateHz(),
                       abs(probedRate - targetRate) < 1 {
                        return snapshotWithHardwareRate(snapshot, rateHz: probedRate)
                    }
                }
            }
        }
        // Final reconciliation against live CoreAudio AUHAL output rate when AVAudioSession.sampleRate lags.
        let shouldFinalProbe = !preferHardwareProbe && !(didEarlyProbe && maxPolls <= 1)
        if shouldFinalProbe
            && snapshot.routeKind.supportsNativeClockSwitching
            && abs(snapshot.hardwareSampleRateHz - targetRate) >= 1,
           let probedRate = backend.probeHardwareOutputSampleRateHz(),
           abs(probedRate - targetRate) < 1 {
            return snapshotWithHardwareRate(snapshot, rateHz: probedRate)
        }
        return snapshot
    }

    /// Clamps output to stereo 2ch only on stereo UAC2 USB DACs under direct hardware policy so
    /// wired headphones (binaural Atmos/Spatial Audio), HDMI, and multichannel (>2ch) USB DACs stay multichannel.
    nonisolated internal static func shouldClampStereoDirectHardware(
        useDirectHardwarePolicy: Bool,
        routeKind: AudioRouteKind,
        maxOutputChannels: Int
    ) -> Bool {
        useDirectHardwarePolicy && routeKind == .usbDAC && maxOutputChannels <= 2
    }

    nonisolated private static func snapshotWithHardwareRate(
        _ snapshot: AudioRouteSnapshot,
        rateHz: Int
    ) -> AudioRouteSnapshot {
        AudioRouteSnapshot(
            routeKind: snapshot.routeKind,
            portName: snapshot.portName,
            hardwareSampleRateHz: rateHz,
            requestedSampleRateHz: snapshot.requestedSampleRateHz,
            outputChannels: snapshot.outputChannels,
            systemOutputVolume: snapshot.systemOutputVolume,
            outputLatencySeconds: snapshot.outputLatencySeconds,
            ioBufferDurationSeconds: snapshot.ioBufferDurationSeconds,
            isSpatialAudioEnabled: snapshot.isSpatialAudioEnabled,
            renderingMode: snapshot.renderingMode
        )
    }
}
