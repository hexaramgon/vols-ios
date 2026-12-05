//
//  NetworkMonitor.swift
//  Volspire
//
//  The app's one view of the network (offline mode, read-ahead depth, the
//  Wi-Fi-only download rule). One `NWPathMonitor` for everything: the player's
//  read-ahead used to run its own.
//
//  `shared` is observable: views and stores react when the connection drops
//  or returns. `currentPath`-style reads off the main actor (the player's
//  read-ahead) use `snapshot`, which is thread-safe.
//

import Foundation
import Network
import Observation
import Synchronization

@MainActor @Observable
public final class NetworkMonitor {
    public static let shared = NetworkMonitor()

    /// What the network looks like right now.
    public struct Status: Sendable, Equatable {
        /// A usable route exists (not airplane mode / no signal).
        public var isOnline: Bool
        /// Cellular or a hotspot — metered.
        public var isExpensive: Bool
        /// Low Data Mode is on.
        public var isConstrained: Bool

        public static let unknown = Status(isOnline: true, isExpensive: false, isConstrained: false)
    }

    /// Observable on the main actor.
    public private(set) var status: Status = .unknown

    public var isOnline: Bool { status.isOnline }

    /// The latest status from any thread (the monitor's own queue writes it).
    public nonisolated static var snapshot: Status { latest.withLock { $0 } }

    private nonisolated static let latest = Mutex(Status.unknown)
    private let monitor = NWPathMonitor()

    private init() {
        monitor.pathUpdateHandler = { path in
            let status = Status(
                isOnline: path.status == .satisfied,
                isExpensive: path.isExpensive,
                isConstrained: path.isConstrained
            )
            NetworkMonitor.latest.withLock { $0 = status }
            Task { @MainActor in
                let shared = NetworkMonitor.shared
                if shared.status != status { shared.status = status }
            }
        }
        monitor.start(queue: DispatchQueue(label: "volspire.network-monitor", qos: .utility))
    }

    /// Starts watching early (app launch), so the first reads are real.
    public static func start() { _ = shared }
}
