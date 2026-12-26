// ReChordAudio — Apple Watch WatchConnectivity bridge (SideStore-safe iOS companion status & Now Playing sync).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Observation
import ReChordCore
#if canImport(WatchConnectivity) && os(iOS)
import WatchConnectivity
#endif

/// Observable Apple Watch companion state & Now Playing context publisher using `WatchConnectivity`.
/// Runs strictly inside the iOS app (no extra watchOS App ID required, preserving SideStore compatibility).
@MainActor
@Observable
public final class AppleWatchBridge: NSObject {
    public enum Status: String, Sendable, Equatable {
        case unsupported
        case activating
        case notPaired
        case watchAppNotInstalled
        case connected
        case reachable

        public var shortLabel: String {
            switch self {
            case .unsupported: return "Unavailable"
            case .activating: return "Checking…"
            case .notPaired: return "None"
            case .watchAppNotInstalled: return "Paired"
            case .connected: return "Connected"
            case .reachable: return "Reachable"
            }
        }
    }

    public static let shared = AppleWatchBridge()

    public private(set) var isSupported: Bool = false
    public private(set) var isPaired: Bool = false
    public private(set) var isWatchAppInstalled: Bool = false
    public private(set) var isReachable: Bool = false
    public private(set) var status: Status = .unsupported
    public private(set) var lastSyncedAt: Date?
    public private(set) var lastError: String?

    /// Remote command callback invoked when a paired Watch sends a playback control message.
    @ObservationIgnored
    public var onRemoteCommand: (@MainActor (String) -> Void)?

    public override init() {
        super.init()
        activateIfSupported()
    }

    public func refresh() {
        activateIfSupported()
        updateSnapshotFromSession()
    }

    public func activateIfSupported() {
        #if canImport(WatchConnectivity) && os(iOS)
        guard WCSession.isSupported() else {
            isSupported = false
            status = .unsupported
            return
        }
        isSupported = true
        let session = WCSession.default
        if session.delegate == nil {
            session.delegate = self
        }
        if session.activationState != .activated {
            status = .activating
            session.activate()
        } else {
            updateSnapshotFromSession()
        }
        #else
        isSupported = false
        status = .unsupported
        #endif
    }

    /// Publishes the active Now Playing track snapshot to a paired Apple Watch via `updateApplicationContext`.
    public func syncNowPlaying(
        song: Song?,
        isPlaying: Bool,
        positionSeconds: Double,
        durationSeconds: Double,
        activeLyricLine: String? = nil,
        includeLyrics: Bool = true
    ) {
        #if canImport(WatchConnectivity) && os(iOS)
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated,
              session.isPaired,
              session.isWatchAppInstalled else {
            return
        }
        var payload: [String: Any] = [
            "isPlaying": isPlaying,
            "positionSeconds": positionSeconds.isFinite ? max(0, positionSeconds) : 0,
            "durationSeconds": durationSeconds.isFinite ? max(0, durationSeconds) : 0,
            "updatedAt": Date().timeIntervalSince1970,
        ]
        if let song {
            payload["videoId"] = song.videoId
            payload["title"] = song.title
            payload["artist"] = song.artist
            if let album = song.albumName, !album.isEmpty {
                payload["album"] = album
            }
        }
        if includeLyrics, let lyric = activeLyricLine, !lyric.isEmpty {
            payload["activeLyric"] = lyric
        }
        do {
            try session.updateApplicationContext(payload)
            lastSyncedAt = Date()
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
        #endif
    }

    private func updateSnapshotFromSession() {
        #if canImport(WatchConnectivity) && os(iOS)
        guard WCSession.isSupported() else {
            isSupported = false
            isPaired = false
            isWatchAppInstalled = false
            isReachable = false
            status = .unsupported
            return
        }
        isSupported = true
        let session = WCSession.default
        guard session.activationState == .activated else {
            status = .activating
            return
        }
        isPaired = session.isPaired
        isWatchAppInstalled = session.isWatchAppInstalled
        isReachable = session.isReachable
        if !isPaired {
            status = .notPaired
        } else if !isWatchAppInstalled {
            status = .watchAppNotInstalled
        } else if isReachable {
            status = .reachable
        } else {
            status = .connected
        }
        #else
        isSupported = false
        isPaired = false
        isWatchAppInstalled = false
        isReachable = false
        status = .unsupported
        #endif
    }
}

#if canImport(WatchConnectivity) && os(iOS)
extension AppleWatchBridge: WCSessionDelegate {
    nonisolated public func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: (any Error)?
    ) {
        let errorMessage = error?.localizedDescription
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.lastError = errorMessage
            self.updateSnapshotFromSession()
        }
    }

    nonisolated public func sessionDidBecomeInactive(_ session: WCSession) {
        Task { @MainActor [weak self] in
            self?.updateSnapshotFromSession()
        }
    }

    nonisolated public func sessionDidDeactivate(_ session: WCSession) {
        // Required for multi-Apple Watch switching per Apple WatchConnectivity docs.
        session.activate()
        Task { @MainActor [weak self] in
            self?.updateSnapshotFromSession()
        }
    }

    nonisolated public func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor [weak self] in
            self?.updateSnapshotFromSession()
        }
    }

    nonisolated public func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor [weak self] in
            self?.updateSnapshotFromSession()
        }
    }

    nonisolated public func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        guard let command = message["command"] as? String else { return }
        Task { @MainActor [weak self] in
            self?.onRemoteCommand?(command)
        }
    }
}
#endif
