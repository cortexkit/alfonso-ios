import Foundation
import Testing
@testable import Alfonso

/// The pinned `secret-use-fleet-statements-v1` set (tag
/// `secret-use-fleet-statements-v1.9`), read as the computer recorded it.
enum SecretFleetStatementSamples {
    private typealias F = SecretFleetReaderSamples

    static let folder = TestFolders.fixtures
        .appendingPathComponent("secret-use-fleet-statements-v1")

    static func file(_ name: String) throws -> [String: Any] {
        try F.object(try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent(name))))
    }

    /// A recorded call's `reply.result`.
    static func result(_ name: String) throws -> [String: Any] {
        try result(of: file(name))
    }

    static func result(of call: [String: Any]) throws -> [String: Any] {
        try F.object(try F.object(call["reply"])["result"])
    }

    /// A recorded `consent.get` reply, through the production reply path
    /// and record decoder.
    static func record(_ name: String) throws -> ElicitationRecord {
        let reply = try JSONSerialization.data(withJSONObject: try F.object(try file(name)["reply"]))
        let body = try FedManagementClient.decodeReply(body: reply, method: FedOperation.consentGet.rawValue)
        return try ElicitationRecord(wire: JSONSerialization.jsonObject(with: body))
    }

    /// The one statement a `consent.request` call's params file.
    static func filedStatement(_ params: [String: Any]) throws -> Data {
        let use = try F.object(params["secret_use"])
        let items = try #require(use["items"] as? [[String: Any]])
        try #require(items.count == 1)
        return try F.bytes(items[0]["statement_b64url"])
    }

    /// The one statement a served card carries, as the card read it.
    static func servedStatement(_ record: ElicitationRecord) throws -> Data {
        let items = try #require(record.secretUseItems)
        try #require(items.count == 1)
        return try #require(items[0].statementB64URL.flatMap(Base64URL.decode))
    }

    /// The card a `get` file serves, with its one item carrying `statement`
    /// instead: the card the computer would have served had it filed it.
    static func record(_ name: String, carrying statement: Data) throws -> ElicitationRecord {
        var object = try result(name)
        var use = try F.object(object["secretUse"])
        let items = try #require(use["items"] as? [[String: Any]])
        try #require(items.count == 1)
        var item = items[0]
        item["statement_b64url"] = Base64URL.encode(statement)
        use["items"] = [item]
        object["secretUse"] = use
        return try ElicitationRecord(wire: object)
    }

    /// The code a refused `consent.request` reply carries, read through the
    /// production reply path, which throws it as the call's error.
    static func refusalCode(_ reply: Any?) throws -> String? {
        let body = try JSONSerialization.data(withJSONObject: try F.object(reply))
        do {
            _ = try FedManagementClient.decodeReply(body: body, method: "consent.request")
        } catch {
            return error.managementCode
        }
        Issue.record("a refused filing read as a result")
        return nil
    }

    /// The fixture's paired static-key fingerprint, not its daemon machine ID.
    static let vaultMemberID = "fed-computer:11111111111111111111111111111111"
    static let members = SecretVaultMembers(memberIDs: [vaultMemberID])

}
