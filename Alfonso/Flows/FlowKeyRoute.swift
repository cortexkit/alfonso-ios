import Foundation

/// A flow's status and key deposit both use the computer that served that copy.
struct FlowKeyRoute: Sendable {
    let flowID: String
    let computerID: String
    let computerName: String
    let client: any ManagementClient
    let projectedQuery: FlowOverviewQuery?
    let binding: PairedLease?

    /// Every read through it also shows whether an unsettled save still has a need.
    var key: KeyRoute {
        KeyRoute(place: .flow(id: Data(flowID.utf8)), computerID: computerID, computerName: computerName, client: client, binding: binding) {
            try await read()?.flow.keyNeeds.map(\.need) ?? []
        }
    }

    var bindingIsLive: Bool { key.bindingIsLive }
    var displayName: String { key.displayName }
    func namesVault(_ vault: String?) -> Bool { key.namesVault(vault) }

    func read() async throws -> FlowDetails? {
        // A first install has no stored details yet; its overview row is the status read.
        if let projectedQuery {
            let overview = try await client.flowOverview(projectedQuery)
            // The flow is still in the list, so it mustn't look as if somebody had taken its request back.
            guard !overview.unreadableIDs.contains(flowID) else {
                throw ManagementCallError(message: "flow.overview: the row of \(flowID) can't be read")
            }
            return overview.flows.first { $0.flowId.utf8.elementsEqual(flowID.utf8) }.map { FlowDetails(flow: $0) }
        }
        do {
            let details = try await client.flowDetails(flowID: flowID)
            return details.flow.flowId.utf8.elementsEqual(flowID.utf8) ? details : nil
        } catch where error.managementCode == "not_found" {
            return nil
        }
    }
}

extension FlowKeyNeed {
    var need: KeyNeed {
        .init(owner: [Data(install.id.utf8), Data("\(install.version)".utf8), Data(install.codeHash.utf8)], connectRef: connectRef, provider: provider,
              expiresAtMs: expiresAtMs, vault: vault)
    }

    func matches(_ other: Self) -> Bool { need.matches(other.need) }
}
