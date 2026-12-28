import Foundation
import Network

/// One network path the observer delivers.
package struct NetworkPathEvent: Sendable, Equatable {
    /// Whether the path can reach anything.
    package let satisfied: Bool
    /// Whether this path replaces an earlier one. The first path after the
    /// observer starts is where the device already is, not a hop.
    package let isHop: Bool

    package init(satisfied: Bool, isHop: Bool) {
        self.satisfied = satisfied
        self.isHop = isHop
    }
}

/// Watches the device's network path (WiFi ↔ cellular ↔ none) and yields a
/// debounced event per meaningful change. Phones hop networks constantly, and
/// the transport reacts to a hop by dropping its sessions so the next call
/// redials on the new path.
package final class NetworkPathObserver: Sendable {
    /// One event per interface-set change, coalesced: NWPathMonitor fires
    /// several updates during a single hop, and each redial is expensive. The
    /// monitor also reports the current path as soon as it starts; that first
    /// event comes with `isHop` false.
    package static func changes() -> AsyncStream<NetworkPathEvent> {
        AsyncStream { continuation in
            let monitor = NWPathMonitor()
            // Interface signature of the last delivered path; used to drop
            // updates that change nothing the transport cares about.
            let state = LockedValue<(signature: String, path: ConnectionLog.Path)?>(nil)
            monitor.pathUpdateHandler = { path in
                let signature = path.availableInterfaces
                    .map { "\($0.type)-\($0.name)" }
                    .sorted()
                    .joined(separator: ",") + "|\(path.status)"
                let loggedPath = logPath(path)
                let (event, previous) = state.withLock { last -> (NetworkPathEvent?, ConnectionLog.Path?) in
                    let event = Self.event(
                        after: last?.signature, signature: signature, satisfied: path.status == .satisfied)
                    let previous = last?.path
                    last = (signature, loggedPath)
                    return (event, previous)
                }
                if let event {
                    ConnectionLog.app.record(.path(old: previous, new: loggedPath, hop: event.isHop))
                    continuation.yield(event)
                }
            }
            monitor.start(queue: DispatchQueue(label: "network-path-observer"))
            continuation.onTermination = { _ in
                monitor.cancel()
            }
        }
    }

    private static func logPath(_ path: NWPath) -> ConnectionLog.Path {
        // The index distinguishes interfaces of the same kind without logging
        // the interface name or address.
        let interfaces = Set(path.availableInterfaces.map { interface -> ConnectionLog.Interface in
            let kind: ConnectionLog.InterfaceKind
            switch interface.type {
            case .wifi: kind = .wifi
            case .cellular: kind = .cellular
            case .wiredEthernet: kind = .wiredEthernet
            case .loopback: kind = .loopback
            default: kind = .other
            }
            return .init(kind: kind, index: interface.index)
        }).sorted { ($0.kind.rawValue, $0.index) < ($1.kind.rawValue, $1.index) }
        let status: ConnectionLog.Status
        switch path.status {
        case .satisfied: status = .satisfied
        case .unsatisfied: status = .unsatisfied
        case .requiresConnection: status = .requiresConnection
        @unknown default: status = .unknown
        }
        return .init(interfaces: interfaces, status: status)
    }

    /// The event for a path whose signature is `signature`, given the last
    /// delivered one: nil when nothing the transport cares about changed.
    package static func event(after last: String?, signature: String, satisfied: Bool) -> NetworkPathEvent? {
        guard last != signature else { return nil }
        return NetworkPathEvent(satisfied: satisfied, isHop: last != nil)
    }

    package init() {}
}
