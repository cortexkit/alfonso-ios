import CryptoKit
import Foundation
import Testing
@testable import Alfonso

/// The `permissions-secret-fleet-served-v1` samples (Approvals tag at commit
/// 2c02d253), copied byte for byte and checked against the `SHA256SUMS`
/// recorded with them. Approvals (Cingulate) served the Credential Vault's fleet
/// permission rows through its real `permissions.list_all` and
/// `permissions.revoke` handlers, in the `permissions-fleet-v1` shape: each
/// file is one frame with its `request` and the `reply` as the handler
/// returned it, the `result` body the phone receives.
enum ServedFleetPermissionSamples {
    static let folder = TestFolders.fixtures
        .appendingPathComponent("permissions-secret-fleet-served-v1")
    /// The digest of `SHA256SUMS` itself, which covers every other file.
    static let sumsSHA256 = "65fafb8babbc158ec80324741ec0b0f4aa158b186348de38f431df877a9478e1"
    static let files: Set<String> = [
        "README.md", "list-all.json", "list-all-agent.json", "non-home-list-and-revoke.json",
        "non-home-revoke-legacy.json", "revoke-legacy.json", "revoke-local.json", "revoke-local-legacy.json",
        "revoke-repeated.json", "revoke-targets-this-computer.json",
    ]
    /// The vault's provider module, which every recorded row names.
    static let module = "claustrum"
    /// The two local `once` rows the full lists open with: saved-key
    /// permissions granted on the computer that serves the list, with no
    /// fleet record.
    static let sudoID = "03QCPC7PZ80000000000000001"
    static let sshID = "03QCPC7PZ80000000000000002"
    static let localScopes: Set<String> = ["local_sudo", "local_ssh_sign"]
    /// The fleet rows `list-all.json` lists after the local ones.
    static let teamID = "fleet:agent+workers:agent_example_a|secret:search-key|*"
    static let aloneID = "fleet:agent:agent_example_a|secret:search-key|*"

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    static func object(_ value: Any?) throws -> [String: Any] {
        try #require(value as? [String: Any])
    }

    static func frame(_ name: String) throws -> [String: Any] {
        try object(try JSONSerialization.jsonObject(with: data(name)))
    }

    /// The files that record a revoke together with the list read after it.
    static let revokesWithListAfter = [
        "revoke-targets-this-computer.json", "revoke-local.json", "revoke-local-legacy.json",
        "non-home-revoke-legacy.json",
    ]

    /// The `permissions.list_all` frame recorded after the revoke in `name`.
    static func listAfter(_ name: String) throws -> [String: Any] {
        try object(try frame(name)["list_after"])
    }

    /// The recorded `permissions.list_all` frames: each file's own list, and
    /// every list read after a revoke.
    static func listFrames() throws -> [(String, [String: Any])] {
        try ["list-all.json", "list-all-agent.json", "non-home-list-and-revoke.json"].map { ($0, try frame($0)) }
            + revokesWithListAfter.map { ("\($0) list_after", try listAfter($0)) }
    }

    /// A recorded reply as the phone's transport hands it on: wrapped in the
    /// `result` envelope and decoded by the production reply decoder, which
    /// camelizes every permissions reply.
    static func served(_ reply: Any?, method: FedOperation) throws -> String {
        let envelope = try JSONSerialization.data(withJSONObject: ["result": try object(reply)], options: [.sortedKeys])
        return String(decoding: try FedManagementClient.decodeReply(body: envelope, method: method.rawValue), as: UTF8.self)
    }

    /// The recorded rows of a `permissions.list_all` reply's one module.
    static func rows(_ frame: [String: Any]) throws -> [[String: Any]] {
        let modules = try #require(try object(frame["reply"])["modules"] as? [[String: Any]])
        try #require(modules.count == 1 && modules[0]["module"] as? String == module && modules[0]["status"] as? String == "ok")
        return try #require(modules[0]["grants"] as? [[String: Any]])
    }

    /// A recorded `permissions.list_all` frame through the production reader:
    /// the reply, and the one module's rows, which must all decode.
    static func reading(_ name: String, frame: [String: Any]) throws -> (PermissionsListReply, [PermissionGrant]) {
        let data = Data(try served(frame["reply"], method: .permissionsListAll).utf8)
        let reply = try PermissionsReplyParser.listReply(from: data)
        guard case let .inventory(_, modules, _) = reply else {
            Issue.record("\(name): read as unchanged")
            throw CancellationError()
        }
        try #require(modules.count == 1, "\(name)")
        guard case let .listed(grants, unreadableRows) = modules[0].state else {
            Issue.record("\(name): \(module) read as \(modules[0].state)")
            throw CancellationError()
        }
        #expect(modules[0].module == module, "\(name)")
        #expect(unreadableRows == 0, "\(name): \(unreadableRows) unreadable rows")
        return (reply, grants)
    }
}
