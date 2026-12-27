import Foundation
import SignedKit
import Testing
import UIKit
@testable import Alfonso

/// A saved login whose yes also lets the computer press the website's sign-in button, and an hour that counts from the yes on a
/// Fonso's own card: Approvals' recorded cards, as a paired phone gets them.
@MainActor
struct SavedLoginSignInTests {
    private typealias Object = [String: Any]
    private static let pressed = "The Fonso never sees the password. The computer types it into the sign-in form and presses the sign-in button."

    @Test func theWorkersStatementSaysThatItSignsIn() throws {
        let statement = try SecretUseStatement(bytes: Self.statement())
        #expect(statement.signsIn && statement.isFleet)
        #expect(SecretUseCard.explanation(try Self.items([Self.statement()])) == Self.pressed)
    }

    /// The vault leaves the member out where it means no, and only a website has such a button.
    @Test func aStatementThatSaysItInAnotherWayIsRefused() throws {
        for value in [false, 1, "true"] as [Any] {
            #expect(throws: SecretReplyFault.self) { try SecretUseStatement(bytes: Self.statement { $0["sign_in"] = value }) }
        }
        #expect(throws: SecretReplyFault.self) {
            try SecretUseStatement(bytes: Self.statement {
                $0["secret"] = ["kind": "agent_api_key", "name": "example", "incarnation": String(repeating: "0", count: 32)]
                $0["use"] = ["host": "api.example.test", "path_prefix": "", "location": "authorization_bearer"]
            })
        }
        #expect(try !SecretUseStatement(bytes: Self.statement { $0["sign_in"] = nil }).signsIn)
    }

    /// Where only one of two logins is also submitted, the card says so at that one.
    @Test func aCardWithBothKindsSaysItAtTheRequest() throws {
        let typed = try Self.statement { $0["sign_in"] = nil; $0["request_id"] = "01HF7YAT000000000000000002" }
        let items = try Self.items([Self.statement(), typed])
        #expect(SecretUseCard.explanation(items) == "The Fonso never sees the password. The computer types it into the sign-in form.")
        #expect(SecretUseCard.signingIn(items) == 1)
    }

    @Test func aFonsosOwnCardSaysItToo() throws {
        let card = try Self.permissionCard("secret-sign-in-v1/permission-card.json")
        #expect(card.rows.map(\.signsIn) == [true])
        #expect(card.secretsExplanation == Self.pressed)
        #expect(card.secretsHeading == "Sign in to login.example.test with the saved login “example-login”?")
        #expect(SecretGrantCardModel().lengths(card.choices) == [.once, .session, .permanent])
    }

    /// "For an hour" beside the lasting permission: the page has its chip, and the bytes to sign are the recorded ones.
    @Test func anHourFromTheYesIsOfferedAndSigned() throws {
        let card = try Self.permissionCard("secret-hour-v1/main-agent-card.json")
        #expect(SecretGrantCardModel().lengths(card.choices) == [.once, .hour, .session, .permanent])
        let hour = try #require(card.choices.first { $0.length == .hour })
        #expect(hour.lasts == .hourFromNow && hour.hasSecretWords)
        let recorded = try #require((Self.route("secret-hour-v1/main-agent-card.json")["answer"] as? Object)?["params"] as? Object)
        let envelope = try Self.decoded(recorded["envelope_b64url"])
        let fields = try #require(JSONSerialization.jsonObject(with: envelope) as? Object)
        let toSign = try Self.signedCard("secret-hour-v1/main-agent-card.json").prepare(.init(
            choice: hour.id, nowMs: #require((fields["issued_at_ms"] as? NSNumber)?.int64Value), clock: .computer,
            key: #require(fields["device_fingerprint"] as? String)))
        #expect(toSign.bytes == envelope)
        #expect((fields["grant_expires_at_ms"] as? NSNumber)?.int64Value == 1_700_003_600_000)
    }

    // MARK: Samples

    private static func route(_ file: String) throws -> Object {
        let data = try Data(contentsOf: SignedSample.fixtures.appendingPathComponent(file))
        return try #require((JSONSerialization.jsonObject(with: data) as? Object)?["paired-phone"] as? Object)
    }

    private static func served(_ file: String) throws -> Object {
        try #require(((route(file)["get"] as? Object)?["reply"] as? Object)?["result"] as? Object)
    }

    private static func permissionCard(_ file: String) throws -> PermissionCard {
        let wire = try served(file)
        return try #require(ElicitationRecord(wire: wire, vault: SignedSample.home(wire)).permissionCard)
    }

    private static func signedCard(_ file: String) throws -> SignedCard {
        let wire = try served(file)
        return try SignedCard(JSONSerialization.data(withJSONObject: wire),
                              place: .init(thisComputer: nil, thisVault: SignedSample.home(wire), fonsos: .judgedByApp))
    }

    private static func statement(_ change: (inout Object) -> Void = { _ in }) throws -> Data {
        let items = try #require((served("secret-sign-in-v1/worker-card.json")["secretUse"] as? Object)?["items"] as? [Object])
        var statement = try #require(JSONSerialization.jsonObject(with: decoded(items.first?["statement_b64url"])) as? Object)
        change(&statement)
        return try #require(SecretCanonicalJSON.encode(statement))
    }

    private static func items(_ statements: [Data]) throws -> [SecretUseCardItem] {
        var wire = try served("secret-sign-in-v1/worker-card.json")
        var use = try #require(wire["secretUse"] as? Object)
        use["items"] = try statements.map { bytes -> Object in
            ["request_id": try SecretUseStatement(bytes: bytes).requestID, "statement_b64url": Base64URL.encode(bytes)]
        }
        wire["secretUse"] = use
        let record = try ElicitationRecord(wire: wire, vault: SignedSample.home(wire))
        return SecretUseCard.items(record, members: SecretVaultMembers(memberIDs: [SignedSample.home(wire)]))
    }

    private static func decoded(_ base64: Any?) throws -> Data {
        try #require((base64 as? String).flatMap(Base64URL.decode))
    }
}
