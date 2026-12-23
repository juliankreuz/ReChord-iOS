// ReChordAudio — CoreAudio / AVAudioSession route, sample-rate, and interruption supervisor.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import AVFAudio
import Foundation
import ReChordCore

/// Snapshot of the current iOS CoreAudio hardware route and sample rate.
public struct AudioRouteSnapshot: Sendable, Equatable {
    public let routeKind: AudioRouteKind
    public let portName: String
    public let hardwareSampleRateHz: Int
    public let outputChannels: Int
    public let systemOutputVolume: Float
    public let outputLatencySeconds: Double
    public let ioBufferDurationSeconds: Double

    public init(
        routeKind: AudioRouteKind = .speaker,
        portName: String = "Speaker",
        hardwareSampleRateHz: Int = 48_000,
        outputChannels: Int = 2,
        systemOutputVolume: Float = 1.0,
        outputLatencySeconds: Double = 0,
        ioBufferDurationSeconds: Double = 0
    ) {
        self.routeKind = routeKind
        self.portName = portName
        self.hardwareSampleRateHz = hardwareSampleRateHz
        self.outputChannels = outputChannels
        self.systemOutputVolume = systemOutputVolume
        self.outputLatencySeconds = outputLatencySeconds
        self.ioBufferDurationSeconds = ioBufferDurationSeconds
    }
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

    #if os(iOS)
    private nonisolated(unsafe) var notificationTokens: [NSObjectProtocol] = []
    private nonisolated(unsafe) var volumeObservation: NSKeyValueObservation?
    #endif

    public init() {}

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
    @discardableResult
    public func activateAsync(
        preferredSampleRateHz: Int?,
        matchNativeRate: Bool
    ) async -> AudioRouteSnapshot {
        let snapshot = await withCheckedContinuation { continuation in
            Self.sessionQueue.async {
                let result = Self.performActivate(
                    preferredSampleRateHz: preferredSampleRateHz,
                    matchNativeRate: matchNativeRate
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
        matchNativeRate: Bool
    ) -> AudioRouteSnapshot {
        let snapshot = Self.performActivate(
            preferredSampleRateHz: preferredSampleRateHz,
            matchNativeRate: matchNativeRate
        )
        currentRoute = snapshot
        return snapshot
    }

    public func deactivate() {
        #if os(iOS)
        Self.sessionQueue.async {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        #endif
    }

    public func refreshRouteSnapshot() {
        currentRoute = Self.readRouteSnapshot()
    }

    /// Reads the current CoreAudio hardware route snapshot off `@MainActor` on the serial session queue
    /// so cold launch and background observer updates never block the UI thread on `mediaserverd` XPC.
    @discardableResult
    public func refreshRouteSnapshotAsync() async -> AudioRouteSnapshot {
        let snapshot = await withCheckedContinuation { continuation in
            Self.sessionQueue.async {
                continuation.resume(returning: Self.readRouteSnapshot())
            }
        }
        currentRoute = snapshot
        return snapshot
    }

    nonisolated private static func performActivate(
        preferredSampleRateHz: Int?,
        matchNativeRate: Bool
    ) -> AudioRouteSnapshot {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(
                .playback,
                mode: .default,
                policy: .longFormAudio,
                options: []
            )
            if matchNativeRate, let rate = preferredSampleRateHz, rate >= 8_000 {
                try? session.setPreferredSampleRate(Double(rate))
            }
            try session.setActive(true)
        } catch {
            // Fail closed: keep playing on whatever active hardware format CoreAudio grants.
        }
        #endif
        return readRouteSnapshot()
    }

    nonisolated private static func readRouteSnapshot() -> AudioRouteSnapshot {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        let output = session.currentRoute.outputs.first
        let kind = mapPortType(output?.portType)
        let portName = output?.portName ?? kind.displayName
        let rate = Int(session.sampleRate.rounded())
        let channels = max(1, session.outputNumberOfChannels)
        return AudioRouteSnapshot(
            routeKind: kind,
            portName: portName,
            hardwareSampleRateHz: rate > 0 ? rate : 48_000,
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
            outputChannels: 2,
            systemOutputVolume: 1.0,
            outputLatencySeconds: 0,
            ioBufferDurationSeconds: 0
        )
        #endif
    }

    #if os(iOS)
    nonisolated private static func mapPortType(_ portType: AVAudioSession.Port?) -> AudioRouteKind {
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
