import Foundation

/// A flow's status and key deposit both use the computer that served that copy.
struct FlowKeyRoute: Sendable {
    let flowID: String
    let computerID: String
    let computerName: String
    let client: any ManagementClient
    let projectedQuery: FlowOverviewQuery?
    let binding: CatalogReviewStore.Binding?

    var bindingIsLive: Bool {
        guard let binding, binding.installed.computerKey == computerID,
              binding.client === (client as AnyObject) else { return false }
        return binding.isLive
    }

    var displayName: String {
        (computerID == "fixture" ? nil : FlowRow.trimmed(computerName)) ?? HiringWords.unnamedComputer
    }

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

    func provider(_ id: String) async throws -> CatalogSignIns.Provider? {
        guard bindingIsLive else { return nil }
        let request = CatalogSignIns.Request(addresses: [], providers: [id])
        var status = CatalogSignIns()
        try status.receive(await client.connectionStatus(request), for: request, forFlowNeed: true)
        return status.providers[id]
    }

    func namesVault(_ vault: String?) -> Bool {
        guard let vault, client.computerID == computerID,
              let memberID = ComputerFingerprint.vaultMember(computerID: computerID) else { return false }
        return vault == memberID
    }
}
