import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

private enum Lengths {
    typealias Object = [String: Any]
    /// The vault that the recorded card's own request names.
    static let vault = "fed-computer:10000000000000000000000000000000"
    static func recording() throws -> Object {
        let file = SignedSample.fixtures.appendingPathComponent("grant-card-alternatives-v1/cases.json")
        return try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? Object)
    }

    static func object(_ value: Any?, _ path: String...) throws -> Object {
        try #require(path.reduce(value) { ($0 as? Object)?[$1] } as? Object, "\(path)")
    }

    static func served() throws -> Object { try object(recording(), "served", "get", "reply", "result") }

    @MainActor static func directory(creature: UIImage? = nil) -> AgentCreatureDirectory { SecretUseSamples.directory(creature: creature) }

    /// A `secret_use` card for the same secret, Fonso and place. The vault that files these for a fleet offers only "Once"
    /// and "For a day", so the lasting one is a statement of a vault for one computer.
    static func secretUse() throws -> Object {
        let card = try served()
        let grant = try object(card["grant"])
        let raw = try #require((grant["local_statement_b64url"] as? String).flatMap(Base64URL.decode))
        let statement = try #require(JSONSerialization.jsonObject(with: raw) as? Object)
        let bytes = try #require(SecretCanonicalJSON.encode(statement))
        var wire = try SecretUseSamples.recordObject(items: [(statement["request_id"] as? String, bytes)])
        wire["elicitationId"] = "el_9"
        for name in ["createdAtMs", "expiresAtMs"] { wire[name] = card[name] }
        return wire
    }
}

/// A Fonso asks for a saved secret, and the vault offers permissions of different lengths for it.
@MainActor @Suite(.serialized)
struct SecretGrantCardTests {
    private typealias Object = Lengths.Object

    @Test func theBellAndTheTopBarReadAsForASecretUseCard() throws {
        let creature = UIImage()
        let directory = Lengths.directory(creature: creature)
        func summary(_ wire: Object) throws -> [String] {
            let said = try ElicitationScreen.attentionSummary(ElicitationRecord(wire: wire, vault: Lengths.vault), directory: directory,
                members: SecretVaultMembers(memberIDs: ["fed-computer:10000000000000000000000000000000"]), computerNames: ["Studio"])
            return [said.asker, said.title, "\(String(describing: said.question))", "\(said.expiresAtMs ?? 0)"]
        }
        let (new, today) = try (summary(Lengths.served()), summary(Lengths.secretUse()))
        #expect(new == today, "\(new) \(today)")
        #expect(new.first == "ALE asks")
        let card = try #require(ElicitationRecord(wire: Lengths.served(), vault: Lengths.vault).permissionCard)
        #expect(card.secretAsker { directory.entry(agentID: $0) }.creature === creature)
    }
}
