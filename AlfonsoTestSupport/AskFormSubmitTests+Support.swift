import Foundation
import SubcChatAskSupport
import Testing
@testable import Alfonso

/// Plays prefrontal for one form ask: serves its record and the pending list, keeps
/// every answer the phone sends, and answers each with the next scripted
/// reply.
actor FormTestClient: ManagementClient {
    enum Reply: Sendable {
        case json(Data)
        case delayed(Data, until: AsyncStream<Void>)
        case transportFailure
    }

    private var record: Data
    private var replies: [Reply]
    private(set) var sentParams: [[String: any Sendable]] = []
    private(set) var getCalls = 0

    init(record: Data, replies: [Reply]) {
        self.record = record
        self.replies = replies
    }

    func setRecord(_ record: Data) { self.record = record }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch method {
        case FedOperation.askGet.rawValue:
            getCalls += 1
            return record
        case FedOperation.askListPendingForUser.rawValue:
            return Data("[".utf8) + record + Data("]".utf8)
        case FedOperation.askPersistAnswer.rawValue:
            sentParams.append(params)
            guard !replies.isEmpty else { throw ManagementCallError(message: "no reply scripted") }
            switch replies.removeFirst() {
            case let .json(data): return data
            case let .delayed(data, gate):
                for await _ in gate { break }
                return data
            case .transportFailure: throw ManagementCallError(message: "connection lost")
            }
        default:
            throw ManagementCallError(message: "\(method): not served by FormTestClient")
        }
    }

    func isOperationAvailable(_ method: String) async -> Bool {
        method != FedOperation.askKeepForLater.rawValue
    }
}
