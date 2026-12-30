import Foundation

/// A paired computer and the client that alone may change its grants.
struct PermissionsComputer: Sendable {
    let id: String
    let name: String
    let client: any ManagementClient

    var isCurrentRuleSource: Bool {
        if let sourceID = client.computerID, sourceID != id { return false }
        guard client is FedManagementClient else { return true }
        return PairedComputerList.load().contains { $0.id == id && $0.isComplete }
    }
}
