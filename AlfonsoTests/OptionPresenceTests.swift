import Foundation
import Testing
import UIKit
@testable import Alfonso

/// An email card with "Always allow", the one choice on it that asks the
/// person to verify it's them, as Cingulate's own handler answers.
@MainActor
struct OptionPresenceTests {
    private static let clock: @Sendable () -> Date = { Date(timeIntervalSince1970: 10) }

    private func step(_ name: String, in file: String = "phone") throws -> [String: Any] {
        let folder = ConfigConsentSamples.fixtures.appendingPathComponent("option-presence-v1")
        var sample = try ConfigConsentSamples.json(folder, file + ".json")
        if let phone = sample["phone"] as? [String: Any] { sample = phone }
        return try #require(sample[name] as? [String: Any])
    }

    private func reply(_ step: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: #require(step["reply"]))
    }

    private func card() throws -> ElicitationRecord {
        try ElicitationRecord(wire: #require((step("get")["reply"] as? [String: Any])?["result"]))
    }

    /// Opens the recorded card with its text shown, over a computer that gives `answer`.
    private func opened(_ answer: [String: Any], owner: ConsentAuthenticatorStub) async throws
        -> (client: TransientPreviewTestClient, store: ElicitationStore, record: ElicitationRecord) {
        let client = TransientPreviewTestClient()
        await client.always(.consentGet, .framed(try reply(step("get"))))
        await client.always(.consentPreviewOpen, .framed(try reply(step("preview_open"))))
        await client.script(.consentAnswer, .framed(try reply(answer)))
        let store = ElicitationStore(clients: [client], now: Self.clock, consentAuthenticator: owner,
                                     notifications: NotificationCenter())
        let record = try #require(await store.loadRecord(id: "el_1"))
        await store.openTransientPreview(record)
        try #require(store.transientPreview.openedToken(for: record) != nil)
        return (client, store, record)
    }

    /// The parameters of a call without its features, which this app sends in full.
    private func params(_ data: Data) throws -> NSDictionary {
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["clientFeatures"] = nil
        return object as NSDictionary
    }

    private func params(_ step: [String: Any]) throws -> NSDictionary {
        try params(JSONSerialization.data(withJSONObject: #require(step["params"])))
    }

    @Test func onlyTheLastingChoiceAsksForTheCheck() throws {
        let record = try card()
        #expect(record.options.map(\.label) == ["Send", "Always allow emails to zoe@example.com", "Don't send"])
        #expect(!record.requirePresence)
        #expect(record.options.map(record.requiresPresence(for:)) == [false, true, false])
        #expect(CingulateClientFeatures.device.contains(ElicitationWireKeys.featureOptionPresence))
        // A computer that doesn't know this phone can ask leaves the choice out.
        let old = try #require((step("old_reader_get")["reply"] as? [String: Any])?["result"])
        #expect(try ElicitationRecord(wire: old).options.map(\.id) == ["approve", "deny"])
    }

    /// The card as Service Connections files it for a real Gmail send, and the
    /// rule that the lasting choice leaves behind.
    @Test func theCardServiceConnectionsFilesOffersTheRuleThatPermissionsThenLists() throws {
        let sample = try ConfigConsentSamples.json(ConfigConsentSamples.fixtures.appendingPathComponent("email-send-v1"),
                                                   "always-allow.json")
        let filed = try #require((sample["consent_request"] as? [String: Any])?["params"] as? [String: Any])
        // Approvals serves the filed members unchanged and keeps the email out of the card.
        var served = try #require((step("get")["reply"] as? [String: Any])?["result"] as? [String: Any])
        for key in ["prompt", "title", "options", "facts", "target", "scope", "kind", "default", "everyday"] { served[key] = try #require(filed[key]) }
        let record = try ElicitationRecord(wire: served)
        #expect(record.title == "Send email with Gmail" && record.prompt == "Send this email with Gmail?")
        #expect(record.options.map(\.label) == ["Send", "Always allow emails to zoe@example.com", "Don't send"])
        #expect(record.options.map(record.requiresPresence(for:)) == [false, true, false])
        #expect((sample["answer"] as? [String: String]) == ["answered_choice_id": record.options[1].id, "presence": "verified"])

        let list = try #require((sample["permissions_list"] as? [String: Any])?["reply"] as? [String: Any])
        let rows = try #require((list["result"] as? [String: Any])?["grants"] as? [[String: Any]])
        let inventory = try EmailScopeRecordings.inventory(["version": "v1", "modules": [EmailScopeRecordings.module("plexus", rows: rows)]])
        let scope = try #require(inventory.modules.flatMap(\.grants).first?.emailScope)
        #expect(scope.method == .gmail && scope.connectionID == "gmail-work")
        #expect(scope.recipients == .exact("zoe@example.com"))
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

    @Test func alwaysAllowSendsTheCheckedAnswerAfterOneCheck() async throws {
        let owner = ConsentAuthenticatorStub(approve: true)
        let (client, store, record) = try await opened(step("answer"), owner: owner)
        await store.tap(record.options[1], on: record)
        #expect(await owner.attempts == 1)
        let sent = await client.sent(.consentAnswer)
        try #require(sent.count == 1)
        #expect(try params(sent[0]) == params(step("answer")))
        #expect(store.localState(id: record.id) == .answeredHere)
        let open = try #require(await client.sent(.consentPreviewOpen).first)
        #expect(try JSONSerialization.jsonObject(with: open) as? NSDictionary == step("preview_open")["params"] as? NSDictionary)
    }

    @Test func aFailedCheckSendsNothingAndLeavesTheCardOpen() async throws {
        let owner = ConsentAuthenticatorStub(approve: false)
        let (client, store, record) = try await opened(step("answer"), owner: owner)
        await store.tap(record.options[1], on: record)
        #expect(await owner.attempts == 1)
        #expect(await client.sent(.consentAnswer).isEmpty)
        #expect(store.canAnswer(record))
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

    @Test func sendStaysOnePressWithoutACheck() async throws {
        let owner = ConsentAuthenticatorStub(approve: true)
        let recorded = try step("answer", in: "send-without-check")
        let (client, store, record) = try await opened(recorded, owner: owner)
        await store.tap(record.options[0], on: record)
        #expect(await owner.attempts == 0)
        let sent = await client.sent(.consentAnswer)
        try #require(sent.count == 1)
        #expect(try params(sent[0]) == params(recorded))
    }
}
