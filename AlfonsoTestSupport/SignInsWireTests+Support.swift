import CryptoKit
import Foundation
import Testing
@testable import Alfonso
import SubcFed

/// The vault's `manage-phone-v1.1` samples, copied byte for
/// byte into `Fixtures/manage-phone-v1` with their `SHA256SUMS`.
/// Every recorded reply goes
/// through `FedManagementClient.decodeReply`, the path a live reply takes,
/// and then through the Sign-ins & keys decoders; every request is built by
/// the production builders and compared with the recorded one.
enum ManageSamples {
    static let folder = TestFolders.fixtures
        .appendingPathComponent("manage-phone-v1")

    struct Case {
        let operation: String
        let group: String
        let name: String
        let params: [String: Any]
        let reply: [String: Any]
        let confirm: [String: Any]?
    }

    static func root() throws -> [String: Any] {
        let data = try Data(contentsOf: folder.appendingPathComponent("cases.json"))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    static func json(_ value: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys])
    }

    /// The reply body as the transport hands it to a caller.
    static func body(_ reply: [String: Any], method: String) throws -> Data {
        let frame = try #require(reply["body"])
        return try FedManagementClient.decodeReply(body: json(frame), method: method)
    }

    static func listBody() throws -> Data {
        let list = try #require(try root()["connectors_list"] as? [String: Any])
        let reply = try #require(list["reply"] as? [String: Any])
        return try body(reply, method: FedOperation.connectorsList.rawValue)
    }

    static func list() throws -> SignInList { try SignInList.decode(listBody()) }

    static func row(_ id: String) throws -> SignInRow {
        try #require(try list().rows.first { $0.id == id })
    }

    static func cases() throws -> [Case] {
        let ops = try #require(try root()["ops"] as? [String: [String: [String: [String: Any]]]])
        var cases: [Case] = []
        for (operation, groups) in ops.sorted(by: { $0.key < $1.key }) {
            for (group, named) in groups.sorted(by: { $0.key < $1.key }) {
                for (name, recorded) in named.sorted(by: { $0.key < $1.key }) {
                    let request = try #require(recorded["request"] as? [String: Any])
                    #expect(request["method"] as? String == operation)
                    cases.append(Case(operation: operation, group: group, name: name,
                                      params: try #require(request["params"] as? [String: Any]),
                                      reply: try #require(recorded["reply"] as? [String: Any]),
                                      confirm: recorded["confirm"] as? [String: Any]))
                }
            }
        }
        return cases
    }

    static func recorded(_ operation: FedOperation, _ group: String, _ name: String) throws -> Case {
        try #require(try cases().first { $0.operation == operation.rawValue && $0.group == group && $0.name == name })
    }

    /// The bytes the transport would send for `change`.
    static func sent(_ change: SignInChange) throws -> NSDictionary {
        let body = try FedManagementClient.wireParams(change.params, harness: "unused", sessionID: "unused",
                                                      callerDirectory: "/unused", method: change.method).jsonData()
        return try #require(try JSONSerialization.jsonObject(with: body) as? NSDictionary)
    }
}
