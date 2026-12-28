import Foundation
import Testing
import UIKit
@testable import Alfonso
import SubcFed

/// A computer's vault that answers from the recorded samples and records
/// every call it is sent.
actor RecordedVault: ManagementClient {
    struct Sent: Equatable, Sendable {
        let method: String
        /// The request body as the transport would send it.
        let body: Data

        var params: NSDictionary { ((try? JSONSerialization.jsonObject(with: body)) as? NSDictionary) ?? [:] }
    }

    private(set) var sent: [Sent] = []
    private let list: Data
    private var replies: [String: Data]
    private let offered: Bool

    init(list: Data, replies: [String: Data] = [:], offered: Bool = true) {
        self.list = list
        self.replies = replies
        self.offered = offered
    }

    func answer(_ method: String, with body: Data) { replies[method] = body }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        let body = try FedManagementClient.wireParams(params, harness: "h", sessionID: "s", callerDirectory: "/",
                                                      method: method).jsonData()
        sent.append(Sent(method: method, body: body))
        if method == FedOperation.connectorsList.rawValue { return list }
        guard let reply = replies[method] else { throw ManagementCallError(message: "no recorded reply for \(method)") }
        return reply
    }

    nonisolated func isOperationAvailable(_ method: String) async -> Bool {
        method == FedOperation.connectorsList.rawValue || offered
    }
}
