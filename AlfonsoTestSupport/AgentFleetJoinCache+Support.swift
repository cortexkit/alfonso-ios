import Foundation
@testable import Alfonso

/// One computer's agents without the common list of several (`JoinedLists`), for what a test says about a reply alone.
extension AgentFleetJoinCache {
    var snapshot: AgentFleetSnapshot? {
        guard let identity, let core else { return nil }
        let cores = Dictionary(core.map { ($0.agentId, $0) }, uniquingKeysWith: { first, _ in first })
        let place = Dictionary(identity.map { ($0.agentId, 0) }, uniquingKeysWith: { first, _ in first })
        return AgentFleetSnapshot(rows: identity.map { AgentFleetRow(identity: $0, core: cores[$0.agentId]) }, staleSources: [],
                                  holders: place, identitySources: place)
    }

    mutating func update(identity: Result<Data, Error>, residence: Result<Data, Error>) throws -> AgentFleetSnapshot {
        let failures = apply(identity: identity, residence: residence)
        if let invalid = failures.first(where: { $0.1 is AgentFleetInvalidResponse }) { throw invalid.1 }
        guard let snapshot else { throw failures.first?.1 ?? AgentFleetInvalidResponse(message: "no full reply") }
        return AgentFleetSnapshot(rows: snapshot.rows, staleSources: Set(failures.map(\.0)),
                                  holders: snapshot.holders, identitySources: snapshot.identitySources)
    }
}
