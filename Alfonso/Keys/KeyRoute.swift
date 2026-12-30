import Foundation

/// One key that something on a computer still waits for.
struct KeyNeed: Equatable, Sendable {
    /// Who waits for it, byte for byte: an automation in exactly one version, or a review of packages.
    let owner: [Data]
    /// The vault puts the key where this leads.
    let connectRef: String
    let provider: String
    let expiresAtMs: Int64?
    /// The vault that has to get it.
    let vault: String?

    func matches(_ other: Self) -> Bool {
        owner == other.owner && connectRef.utf8.elementsEqual(other.connectRef.utf8) && provider == other.provider
    }

    func isUnexpired(at now: Int64) -> Bool { expiresAtMs.map { now < $0 } ?? true }
}

/// Where a key is needed. What waits for it is read there, and the key goes to the same computer.
struct KeyRoute: Sendable {
    enum Place: Equatable, Sendable {
        case flow(id: Data)
        case review
    }

    let place: Place
    let computerID: String
    let computerName: String
    let client: any ManagementClient
    let binding: PairedLease?
    /// Everything that waits for a key there now. After an error nobody knows.
    let read: @MainActor @Sendable () async throws -> [KeyNeed]

    var bindingIsLive: Bool {
        guard let binding, binding.computerKey == computerID, binding.client === (client as AnyObject) else { return false }
        return binding.isLive && (client as? FedManagementClient)?.pairingLifetime.isCurrent != false
    }

    var displayName: String {
        (computerID == "fixture" ? nil : FlowRow.trimmed(computerName)) ?? HiringWords.unnamedComputer
    }

    func provider(_ id: String) async throws -> SignInStatuses.Provider? {
        guard bindingIsLive else { return nil }
        let request = SignInStatuses.Request(addresses: [], providers: [id])
        var status = SignInStatuses()
        try status.receive(await client.connectionStatus(request), for: request, forFlowNeed: place != .review)
        return status.providers[id]
    }

    func namesVault(_ vault: String?) -> Bool {
        guard let vault, client.computerID == computerID,
              let memberID = ComputerFingerprint.vaultMember(computerID: computerID) else { return false }
        return vault == memberID
    }
}
