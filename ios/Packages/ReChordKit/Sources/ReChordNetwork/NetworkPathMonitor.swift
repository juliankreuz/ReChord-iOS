// ReChordNetwork — Shared NWPathMonitor single source of truth for Wi-Fi vs Cellular detection.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import Foundation
import Network
import Observation
import Synchronization

/// Active network transport classification used by streaming quality badges and Wi-Fi-only download enforcement.
public enum ActiveNetworkKind: String, Sendable, Equatable {
    case wifi
    case cellular
    case offline
    case other
}

/// Shared observable wrapper around a single `NWPathMonitor` instance so UI badges and download guards
/// read from one source of truth instead of spinning up duplicate path monitors.
@MainActor
@Observable
public final class NetworkPathMonitor {
    public static let shared = NetworkPathMonitor()

    private final class SequenceCounter: Sendable {
        private let lock = Mutex<UInt64>(0)

        func next() -> UInt64 {
            lock.withLock { value in
                value &+= 1
                return value
            }
        }
    }

    public private(set) var activeKind: ActiveNetworkKind = .other
    public private(set) var isExpensive: Bool = false
    public private(set) var isConstrained: Bool = false

    /// True when the active route is cellular or marked expensive by the OS (e.g. Personal Hotspot).
    public var isOnCellularOrExpensive: Bool {
        activeKind == .cellular || isExpensive
    }

    private let monitor: NWPathMonitor
    private let queue: DispatchQueue
    @ObservationIgnored
    private let sequenceCounter = SequenceCounter()
    @ObservationIgnored
    private var appliedSequence: UInt64 = 0

    public init(startImmediately: Bool = true) {
        let mon = NWPathMonitor()
        let q = DispatchQueue(label: "com.rechord.network.pathmonitor", qos: .utility)
        self.monitor = mon
        self.queue = q

        if startImmediately {
            let counter = self.sequenceCounter
            mon.pathUpdateHandler = { [weak self] path in
                let kind: ActiveNetworkKind
                if path.status != .satisfied {
                    kind = .offline
                } else if path.usesInterfaceType(.cellular) {
                    kind = .cellular
                } else if path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet) {
                    kind = .wifi
                } else {
                    kind = .other
                }
                let expensive = path.isExpensive
                let constrained = path.isConstrained
                let sequence = counter.next()
                Task { @MainActor [weak self] in
                    guard let self, sequence > self.appliedSequence else { return }
                    self.appliedSequence = sequence
                    if self.activeKind != kind { self.activeKind = kind }
                    if self.isExpensive != expensive { self.isExpensive = expensive }
                    if self.isConstrained != constrained { self.isConstrained = constrained }
                }
            }
            mon.start(queue: q)
        }
    }

    deinit {
        monitor.cancel()
    }
}
