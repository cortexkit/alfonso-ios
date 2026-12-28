import CryptoKit
import Foundation
import Testing
@testable import Alfonso

enum FlowInstallGrantsSamples {
    static let folder = TestFolders.fixtures
        .appendingPathComponent("flow-install-grants-v1")

    /// The digest of the folder's `SHA256SUMS`, as the producer published it.
    static let sumsSHA256 = "53b0d78b9286244730d6c68301ed26d99dd4439e985545870d39be0a589b0bcf"

    /// Every file the tag holds besides `SHA256SUMS`.
    static let inventory: Set<String> = [
        "README.md", "filing-refusals.json", "old-reader.json", "one-key.json",
        "requester-reads.json", "saved-key-and-connection.json", "vault-declared.json",
        "fleet-connect-only.json", "fleet-bound-credential.json", "fleet-refusals.json",
    ]

    static let connectOnly = "fleet-connect-only.json"
    static let boundCredential = "fleet-bound-credential.json"
    static let fleetFiles = [connectOnly, boundCredential]
    static let fleetMember = "fed-computer:0000000000000000000000000000000a"

    static let readableFiles = ["one-key.json", "vault-declared.json"]
    /// The card with a saved credential and a connection described as a
    /// prepared grant rather than a connection statement.
    static let unshowable = "saved-key-and-connection.json"

    static func bytes(_ name: String) throws -> Data {
        try Data(contentsOf: folder.appendingPathComponent(name))
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func object(_ value: Any?) throws -> [String: Any] {
        try #require(value as? [String: Any])
    }

    /// One sample file's top-level object.
    static func file(_ name: String) throws -> [String: Any] {
        try object(try JSONSerialization.jsonObject(with: bytes(name)))
    }

    static func route(_ name: String, _ route: String) throws -> [String: Any] {
        try object(try object(try file(name)["routes"])[route])
    }

    static func phoneRoute(_ name: String) throws -> [String: Any] {
        try route(name, "paired-phone")
    }

    /// One recorded call on the paired phone's route.
    static func phoneCall(_ name: String, _ call: String) throws -> [String: Any] {
        try object(try phoneRoute(name)[call])
    }

    /// A recorded call's `reply.result`.
    static func result(_ name: String, _ call: String) throws -> [String: Any] {
        try object(try object(try phoneCall(name, call)["reply"])["result"])
    }

    /// Decode the recorded reply at the same seam as the transport.
    static func replyBody(_ call: [String: Any]) throws -> Data {
        let method = try #require(call["method"] as? String)
        let reply = try JSONSerialization.data(withJSONObject: try object(call["reply"]))
        return try FedManagementClient.decodeReply(body: reply, method: method)
    }

    static func phoneRecord(_ name: String) throws -> ElicitationRecord {
        let card = try JSONSerialization.jsonObject(with: replyBody(phoneCall(name, "get")))
        return try ElicitationRecord(wire: card, vault: SignedSample.home(card))
    }
}
