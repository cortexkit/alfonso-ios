import Foundation

/// What a connected computer answers to this phone's signed statement about a new one.
struct AddComputerTold: Decodable, Equatable, Sendable {
    /// `granted`, `waiting` or `refused`. The shared rules know the rest of its words.
    let state: String
    let reason: String?
    let worksAt: Int64?

    /// It can still change without this phone: the computer hasn't heard from the account yet, or somebody there has to agree.
    var isOpen: Bool { state == "waiting" && reason != "time" }

    private enum CodingKeys: String, CodingKey { case state, reason, worksAt = "works_at_ms" }
}

/// The two calls that a phone makes to a computer it's connected with. Both come with one version of Connected Devices.
enum AddComputerOthers {
    private struct Readiness: Decodable { let ready: Bool }

    /// Whether this computer takes such a statement from this phone. An older one doesn't know the question, and that's a no. Nil when it
    /// didn't answer.
    static func isReady(_ client: any PairedComputerClient) async -> Bool? {
        let method = FedOperation.computerApprovalReady.rawValue
        guard await client.isOperationAvailable(method) else { return client.reachabilitySnapshot.state == .ready ? false : nil }
        guard let reply = try? await client.call(method: method, params: [:]) else { return nil }
        return (try? JSONDecoder().decode(Readiness.self, from: reply))?.ready ?? false
    }

    /// The computer gives the same answer to the same text again, so asking a second time only says how it stands now.
    static func tell(_ client: any PairedComputerClient, _ statements: String) async -> AddComputerTold? {
        guard client.reachabilitySnapshot.state == .ready,
              let reply = try? await client.callTracked(method: FedOperation.computerApprovalDeliver.rawValue, params: ["statements": statements])
        else { return nil }
        return try? JSONDecoder().decode(AddComputerTold.self, from: reply.body)
    }

    /// Waits until this phone is connected with the computer. False when its client has ended before that.
    static func connected(_ client: any PairedComputerClient) async -> Bool {
        let changes = await client.reachabilityChanges()
        if client.reachabilitySnapshot.state == .ready { return true }
        for await _ in changes where client.reachabilitySnapshot.state == .ready { return true }
        return false
    }
}
