import SubcFed

extension FedManagementClient {
    /// Read the replacement's hello before checking the ready session ID
    /// again. If it dropped during these reads, neither fact is published.
    struct SessionHello: Sendable {
        let machineID: String?
        let shareV1: Bool

        static func read(_ client: SubcFedClient) async -> Self {
            Self(machineID: await client.peerMachineID, shareV1: await shareV1Advertised(by: client))
        }
    }

    enum ConnectionPath: String, Sendable {
        case lanDirect = "LAN-direct"
        case wanDirect = "direct over WAN"
        case relay = "via relay"

        init(_ candidate: FedPeerCandidate) {
            switch candidate.candidateClass.connectedRung {
            case .publicDirect: self = .wanDirect
            case .relay: self = .relay
            case .lanDirect: self = .lanDirect
            }
        }
    }

    /// An instant dial can complete before its observer sees a winner. Only
    /// use a fallback if every candidate would give the same answer.
    static func connectionPath(winner: String?, candidates: [FedPeerCandidate]) -> ConnectionPath? {
        if let winner {
            return candidates.first { $0.candidateID == winner }.map(ConnectionPath.init)
        }
        guard let first = candidates.first else { return nil }
        let path = ConnectionPath(first)
        return candidates.allSatisfy { ConnectionPath($0) == path } ? path : nil
    }

    /// SubcFed reselects candidates on each automatic reconnect. Keep only the
    /// route information for this cycle, not the relay grant or older addresses.
    struct ReconnectPath {
        private var paths: [String: ConnectionPath] = [:]
        private let addresses: [String: String]
        private var lastCandidate: String?
        private var triedLocal = false

        init(candidates: [FedPeerCandidate] = [], addresses: [String: String] = [:]) {
            self.addresses = addresses
            for candidate in candidates { paths[candidate.candidateID] = ConnectionPath(candidate) }
        }

        mutating func offerRelay(_ id: String) { paths[id] = .relay }

        /// The ordered state stream reports the winning candidate before ready,
        /// including after a race. Ready itself only names the new session.
        mutating func observe(_ state: FedConnectionState) ->
            (id: String, kind: ConnectionPath, address: String?, lostLocal: Bool)? {
            if let candidate = FedManagementClient.candidateID(of: state) {
                lastCandidate = candidate
                if paths[candidate] == .lanDirect { triedLocal = true }
                return nil
            }
            defer { lastCandidate = nil; triedLocal = false }
            guard case let .ready(id) = state, let lastCandidate, let kind = paths[lastCandidate] else { return nil }
            return (id, kind, kind == .relay ? nil : addresses[lastCandidate], triedLocal && kind != .lanDirect)
        }
    }
}
