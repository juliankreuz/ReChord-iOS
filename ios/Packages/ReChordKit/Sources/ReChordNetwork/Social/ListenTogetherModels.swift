import CryptoKit
import Foundation
import Observation
import ReChordCore
import Synchronization

// MARK: - Listen Together ServerClock & WebSocket Sync Client

/// NTP-style monotonic server clock estimator keeping party playback synchronized within ~30ms.
public struct ServerClock: Sendable, Equatable {
    public private(set) var offsetMs: Double = 0
    public private(set) var bestRttMs: Double = .infinity
    public private(set) var sampleCount: Int = 0

    public init() {}

    /// Incorporates one ping/pong exchange (`t0` client send, `serverTimeMs`, `t1` client receive).
    public mutating func recordSample(clientSendMs: Double, serverTimeMs: Double, clientReceiveMs: Double) {
        let rtt = max(0, clientReceiveMs - clientSendMs)
        let midpoint = clientSendMs + rtt / 2.0
        let sampleOffset = serverTimeMs - midpoint
        sampleCount += 1

        if sampleCount == 1 || rtt <= bestRttMs {
            bestRttMs = rtt
            offsetMs = sampleOffset
        } else {
            // Exponentially smooth higher-RTT samples so occasional jitter never pulls the clock off
            offsetMs = offsetMs * 0.85 + sampleOffset * 0.15
        }
    }

    public func estimatedServerTimeMs(clientNowMs: Double) -> Double {
        clientNowMs + offsetMs
    }

    /// Computes where this device should be right now given a party anchor `(positionMs, serverTimeMs, isPlaying)`.
    public func expectedPositionMs(
        anchorPositionMs: Double,
        anchorServerTimeMs: Double,
        isPlaying: Bool,
        clientNowMs: Double
    ) -> Double {
        guard isPlaying else { return max(0, anchorPositionMs) }
        let elapsed = max(0, estimatedServerTimeMs(clientNowMs: clientNowMs) - anchorServerTimeMs)
        return max(0, anchorPositionMs + elapsed)
    }
}

public enum ListenTogetherURLValidation: Sendable, Equatable {
    case valid(URL)
    case invalid(String)
}

public enum ListenTogetherConnectionState: String, Sendable, Equatable {
    case disconnected
    case connecting
    case connected
    case error
}

public struct PartyMember: Identifiable, Sendable, Equatable {
    public let id: String
    public var name: String
    public var isHost: Bool
    public var avatarURL: URL?

    public init(id: String = UUID().uuidString, name: String, isHost: Bool = false, avatarURL: URL? = nil) {
        self.id = id
        self.name = name
        self.isHost = isHost
        self.avatarURL = avatarURL
    }
}

public struct PartyActivityItem: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let message: String
    public let timestamp: Date

    public init(id: UUID = UUID(), message: String, timestamp: Date = Date()) {
        self.id = id
        self.message = message
        self.timestamp = timestamp
    }
}

public struct PartyPreview: Sendable, Equatable {
    public let code: String
    public let hostName: String
    public let memberCount: Int
    public let maxMembers: Int
    public let isFull: Bool
    public let currentTrackTitle: String?
    public let currentTrackArtist: String?

    public init(
        code: String,
        hostName: String,
        memberCount: Int,
        maxMembers: Int,
        isFull: Bool = false,
        currentTrackTitle: String? = nil,
        currentTrackArtist: String? = nil
    ) {
        self.code = code
        self.hostName = hostName
        self.memberCount = memberCount
        self.maxMembers = maxMembers
        self.isFull = isFull
        self.currentTrackTitle = currentTrackTitle
        self.currentTrackArtist = currentTrackArtist
    }
}

public enum PartyServerHealth: Sendable, Equatable {
    case unknown
    case checking
    case online(latencyMs: Int, isFallback: Bool)
    case offline
}

public enum PartyServerConnectionState: Sendable, Equatable {
    case checking
    case defaultOnline(latencyMs: Int)
    case customOnline(latencyMs: Int)
    case customFallback(latencyMs: Int)
    case offline
}

public struct PartySyncState: Sendable, Equatable {
    public var roomCode: String
    public var videoId: String?
    public var trackTitle: String?
    public var trackArtist: String?
    public var anchorPositionMs: Double
    public var anchorServerTimeMs: Double
    public var isPlaying: Bool
    public var members: [String]

    public init(
        roomCode: String = "",
        videoId: String? = nil,
        trackTitle: String? = nil,
        trackArtist: String? = nil,
        anchorPositionMs: Double = 0,
        anchorServerTimeMs: Double = 0,
        isPlaying: Bool = false,
        members: [String] = []
    ) {
        self.roomCode = roomCode
        self.videoId = videoId
        self.trackTitle = trackTitle
        self.trackArtist = trackArtist
        self.anchorPositionMs = anchorPositionMs
        self.anchorServerTimeMs = anchorServerTimeMs
        self.isPlaying = isPlaying
        self.members = members
    }
}
