import Foundation
@testable import Alfonso
@testable import AlfonsoBase

/// Gives a room read fixture a paired sending session on the same computer.
/// The real outbox sends to the fixture that also serves the room's reads.
@MainActor
final class RoomSendingFixture {
    let store: WrittenStore
    let drafts: UnsentDraftStore
    let computers: SendingComputers
    let outbox: OutboxDriver

    init(_ clients: [any ManagementClient], keys: [String]? = nil, directory: URL? = nil,
         clock: SendingClock = .init(), beforeDiskChange: @escaping @Sendable (WrittenStore.Step) throws -> Void = { _ in }) {
        let keys = keys ?? clients.indices.map { "computer \($0)" }
        precondition(keys.count == clients.count)
        store = WrittenStore(directory: directory ?? FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
                             beforeDiskChange: beforeDiskChange)
        drafts = UnsentDraftStore(storage: store)
        computers = SendingComputers(hasEnded: { _ in false })
        computers.follow(zip(clients, keys).map { RoomSendingComputer(base: $0.0, computerID: $0.1) })
        outbox = OutboxDriver(store: store, drafts: drafts, computers: computers, clock: clock)
    }
}

private final class RoomSendingComputer: SendingComputer {
    let base: any ManagementClient
    let computerID: String?

    init(base: any ManagementClient, computerID: String) {
        self.base = base
        self.computerID = computerID
    }

    func reachabilityChanges(includeSessionReplacements: Bool, includeCatalogChanges: Bool) async -> AsyncStream<Void> {
        AsyncStream { changes in changes.yield(()); changes.finish() }
    }

    func sendingSession() async -> SendingSession? { .init(serial: 1) }
    func reach() async {}

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        try await base.call(method: method, params: params)
    }

    func callTracked(method: String, params: [String: any Sendable], dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        try await base.callTracked(method: method, params: params, dispatchAllowed: dispatchAllowed)
    }
}
