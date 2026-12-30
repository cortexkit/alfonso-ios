import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

/// An email card with "Always allow", the one choice on it that asks the
/// person to verify it's them, as Cingulate's own handler answers.
@MainActor
struct OptionPresenceTests {
    private func step(_ name: String, in file: String = "phone") throws -> [String: Any] {
        let folder = ConfigConsentSamples.fixtures.appendingPathComponent("option-presence-v1")
        var sample = try ConfigConsentSamples.json(folder, file + ".json")
        if let phone = sample["phone"] as? [String: Any] { sample = phone }
        return try #require(sample[name] as? [String: Any])
    }

    private func card() throws -> ElicitationRecord {
        try ElicitationRecord(wire: #require((step("get")["reply"] as? [String: Any])?["result"]))
    }

    @Test func onlyTheLastingChoiceAsksForTheCheck() throws {
        let record = try card()
        #expect(record.options.map(\.label) == ["Send", "Always allow emails to zoe@example.com", "Don't send"])
        #expect(!record.requirePresence)
        #expect(record.options.map(record.requiresPresence(for:)) == [false, true, false])
        // A computer that doesn't know this phone can ask leaves the choice out.
        let old = try #require((step("old_reader_get")["reply"] as? [String: Any])?["result"])
        #expect(try ElicitationRecord(wire: old).options.map(\.id) == ["approve", "deny"])
    }

    /// The card as Service Connections files it for a real Gmail send, and the
    /// rule that the lasting choice leaves behind.
    @Test func theCardServiceConnectionsFilesOffersTheRuleThatPermissionsThenLists() async throws {
        let sample = try ConfigConsentSamples.json(ConfigConsentSamples.fixtures.appendingPathComponent("email-send-v1"),
                                                   "always-allow.json")
        let filed = try #require((sample["consent_request"] as? [String: Any])?["params"] as? [String: Any])
        // Approvals serves the filed members unchanged and keeps the email out of the card.
        var served = try #require((step("get")["reply"] as? [String: Any])?["result"] as? [String: Any])
        for key in ["prompt", "title", "options", "facts", "target", "scope", "kind", "default", "everyday"] { served[key] = try #require(filed[key]) }
        let record = try ElicitationRecord(wire: served)
        #expect(record.title == "Send email with Gmail" && record.prompt == "Send this email with Gmail?")
        #expect(record.options.map(\.label) == ["Send", "Always allow this Fonso to email zoe@example.com", "Don't send"])
        #expect(record.options.map(record.requiresPresence(for:)) == [false, true, false])
        #expect((sample["answer"] as? [String: String]) == ["answered_choice_id": record.options[1].id, "presence": "verified"])

        let list = try #require((sample["permissions_list"] as? [String: Any])?["reply"] as? [String: Any])
        let rows = try #require((list["result"] as? [String: Any])?["grants"] as? [[String: Any]])
        let body = ConnectionsFixture.permissionList(rows)
        let input = await PermissionsDesignFixture.recorded(body, now: Date(timeIntervalSince1970: 1_767_484_810))
        let row = try #require(input.driver.holder(.fonso(id: "agent-mail"))?.rows.first)
        let says = PermissionSays(now: input.hands.now)
        #expect(says.whole(row.title).text.contains("Gmail"))
        #expect(row.lines.flatMap { says($0.says) }.contains { $0.text.contains("zoe@example.com") })
        #expect((rows.first?["email_scope"] as? [String: Any])?["connection_id"] as? String == "gmail-work")
    }

    /// A requirement this phone can't read is still a requirement.
    @Test(arguments: [("true", true), ("false", false), ("1", true), ("null", true), ("\"no\"", true)])
    func onlyAnExplicitFalseRelaxesTheChoice(_ value: String, _ asks: Bool) throws {
        var wire = try #require((step("get")["reply"] as? [String: Any])?["result"] as? [String: Any])
        var options = try #require(wire["options"] as? [[String: Any]])
        options[1]["require_presence"] = try JSONSerialization.jsonObject(with: Data(value.utf8), options: .fragmentsAllowed)
        wire["options"] = options
        #expect(try ElicitationRecord(wire: wire).options[1].requirePresence == asks)
    }

    /// The words drawn on the button may break inside a long address; the ones VoiceOver reads never change.
    @Test func aLongAddressBreaksAtItsParts() {
        let normal = UITraitCollection(preferredContentSizeCategory: .large)
        let largest = UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge)
        let short = "Always allow emails to zoe@example.com"
        #expect(ApprovalUI.breakingLongAddresses(short, traits: normal) == short)
        #expect(ApprovalUI.breakingLongAddresses(short, traits: largest) == "Always allow emails to zoe\u{200B}@example.\u{200B}com")
        #expect(ApprovalUI.breakingLongAddresses("Always allow emails to deliveries@north.example.com", traits: normal)
            == "Always allow emails to deliveries\u{200B}@north.\u{200B}example.\u{200B}com")
        #expect(ApprovalUI.breakingLongAddresses("Use version 1.2.3 for a while", traits: largest) == "Use version 1.2.3 for a while")
    }

}
