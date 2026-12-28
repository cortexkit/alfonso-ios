import Foundation
import SubcFed
import Testing
@testable import Alfonso

actor ProfileComputer: ManagementClient {
    enum Failure: Error { case noReply }
    enum Write: Sendable { case answer(Data), loseReplyThenRead(Data) }
    struct Sent: Sendable { let key: String?; let field: String? }

    private let operations: Set<FedOperation>
    private let write: Write?
    private var read: Data?
    private let inventory: Data?
    private var replyGate: CheckedContinuation<Void, Never>?
    private(set) var reads: [String?] = []
    private(set) var writes: [Sent] = []
    private(set) var inventoryReads = 0

    init(read: Data?, operations: Set<FedOperation>, write: Write? = nil, inventory: Data? = nil) {
        self.read = read
        self.operations = operations
        self.write = write
        self.inventory = inventory
    }

    func setRead(_ data: Data?) { read = data }
    func loseReply() { replyGate?.resume(); replyGate = nil }
    func isOperationAvailable(_ method: String) async -> Bool { FedOperation(rawValue: method).map(operations.contains) ?? false }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.userGet.rawValue:
            reads.append(params["token"] as? String)
            guard let read else { throw Failure.noReply }
            return read
        case FedOperation.userScopeInventory.rawValue:
            inventoryReads += 1
            guard let inventory else { throw Failure.noReply }
            return inventory
        default: throw Failure.noReply
        }
    }

    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        guard method == FedOperation.userSet.rawValue, let write else { throw Failure.noReply }
        writes.append(Sent(key: params["request_key"] as? String, field: params["field"] as? String))
        switch write {
        case let .answer(body): return ManagementTrackedReply(body: body, effect: "tracked")
        case let .loseReplyThenRead(body):
            await withCheckedContinuation { replyGate = $0 }
            read = body
            throw ManagementTrackedCallError(effect: "tracked", underlying: Failure.noReply)
        }
    }
}
