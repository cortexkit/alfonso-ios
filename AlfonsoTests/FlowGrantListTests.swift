import CryptoKit
import Foundation
import Testing
import UIKit
@testable import Alfonso

/// An automation's card with several signed things, approved through the
/// production store: the owner is asked once, the phone signs once, the vault
/// hears it first and Approvals second, both with the same signature.
@MainActor @Suite(.serialized)
struct FlowGrantListTests: AsyncPredicateTestWaits {
    private typealias S = SignatureListSamples
    private typealias F = FlowInstallGrantsSamples
    private static let connectionID = "01MCC5RM000000000000000001"
    private static let secondConnectionID = "01MCC5RM000000000000000002"

    /// The recorded card on a computer whose vault is in fleet mode. The
    /// samples' phone key isn't this one, so signatures are made and checked
    /// here, and their texts against the recordings in `SignatureListTests`.
    private func harness(_ sample: S = .twoKeysAndConnection, edit: (inout S.Object) throws -> Void = { _ in }) async throws
        -> FlowGrantsHarness {
        var card = try sample.served()
        try edit(&card)
        let h = try await FlowGrantsHarness.make("one-key.json", card: card, machineID: sample.machineID,
                                                 vaultMemberID: S.vaultMemberID)
        await h.computer.scriptHome(#"{"home":true,"mode":"fleet"}"#)
        await h.computer.scriptAnswer(.body(try JSONSerialization.data(
            withJSONObject: S.object(sample.recorded(), "answer", "reply"))))
        return h
    }

    /// Adds a second connection to the card, after the first.
    private static func addConnection(_ card: inout S.Object) throws {
        try F.editEntries(&card) { entries in
            var entry = try #require(entries.last)
            var statement = try F.object(try JSONSerialization.jsonObject(with: F.decoded(entry["statement_b64url"])))
            statement["request_id"] = secondConnectionID
            statement["connect"] = ["connect_ref": "second-key", "name": "second", "provider": "anthropic"]
            entry["request_id"] = secondConnectionID
            entry["statement_b64url"] = Base64URL.encode(try #require(SecretCanonicalJSON.encode(statement)))
            entries.append(entry)
        }
    }

    private func proof(_ write: [String: any Sendable]?) throws -> S.Object {
        try #require(write?["grantListSignature"] as? S.Object)
    }

    @Test func keysAloneAreSignedOnceAndAnswered() async throws {
        let h = try await harness(.twoKeys)
        await h.store.approveFlowInstallGrants(h.record)
        #expect(await h.computer.approvalMethods == ["consent.answer"])
        #expect(h.maker.signatures == 1 && h.maker.ownerChecks.asked == 1)
        #expect(h.maker.signingReason == "Approve the automation daily-fetch? (2 keys)")
        let write = try #require(await h.computer.writes.first)
        let recorded = try ConsentFixture.answerParams(S.object(S.twoKeys.recorded(), "answer", "params"))
        #expect(Set(write.keys) == Set(recorded.keys))
        #expect(write["choiceId"] as? String == "install")
        #expect(write["clientFeatures"] as? [String] == recorded["clientFeatures"] as? [String])
        let body = try #require(h.store.flowInstallGrants(h.record))
        try expectSigned(proof(write), things: body.items.map(\.permission.served.record), by: h)
        #expect(await h.computer.gets == 2, "the card is read before the signature and before the answer")
        #expect(h.store.localState(id: h.record.id) == .answeredHere)
    }

    /// Two connections go to the vault in one envelope, in the card's order.
    @Test(arguments: [1, 2])
    func theVaultGrantsEveryConnectionBeforeTheAnswerWithTheSameSignature(connections: Int) async throws {
        let h = try await harness { if connections == 2 { try Self.addConnection(&$0) } }
        let body = try #require(h.store.flowInstallGrants(h.record))
        try #require(body.connections.count == connections)
        await h.store.approveFlowInstallGrants(h.record)

        #expect(await h.computer.approvalMethods == ["secret.home", "secret.approve", "consent.answer"])
        #expect(h.maker.signatures == 1 && h.maker.ownerChecks.asked == 1 && h.approvalMaker.signatures == 0)
        #expect(h.maker.signingReason == (connections == 1
            ? "Approve the automation daily-fetch? (2 keys, 1 connection)"
            : "Approve the automation daily-fetch? (2 keys, 2 connections)"))
        let call = try #require(await h.computer.vaultCalls.first)
        #expect(Set(call.keys) == ["digests", "envelope_b64url", "signature_b64url"])
        let envelope = try F.decoded(call["envelope_b64url"])
        let fields = try F.object(try JSONSerialization.jsonObject(with: envelope))
        #expect(fields["device_fingerprint"] as? String == h.fingerprint)
        #expect(fields["items"] as? [[String: String]] == body.connections.map {
            ["request_id": $0.requestID, "statement_sha256": $0.request.statementSHA256]
        })
        let answer = try #require(await h.computer.writes.first)
        #expect(answer["envelope_b64url"] == nil && answer["grantSignatures"] == nil)
        let proof = try proof(answer)
        #expect(proof["digests"] as? [String] == call["digests"] as? [String])
        #expect(proof["signature_b64url"] as? String == call["signature_b64url"] as? String)
        try expectSigned(proof, things: body.items.map(\.permission.served.record) + [envelope], by: h)
        #expect(h.store.localState(id: h.record.id) == .answeredHere)
        #expect(h.journal.entries().isEmpty && h.store.flowSecretsModel(for: h.record).listApproval == nil)
    }

    private func expectSigned(_ proof: S.Object, things: [Data], by h: FlowGrantsHarness) throws {
        #expect(Set(proof.keys) == ["signer", "digests", "signature_b64url"])
        #expect(proof["signer"] as? String == h.fingerprint)
        let digests = things.map { Hex.lowercase(Data(SHA256.hash(data: $0))) }.sorted()
        #expect(proof["digests"] as? [String] == digests)
        let text = try #require(SecretCanonicalJSON.encode([
            "kind": "signature-list/v1", "digests": digests, "signer": ["key": "device", "fingerprint": h.fingerprint],
        ] as S.Object))
        #expect(SecretSignature.isValid(try F.decoded(proof["signature_b64url"]), for: text, publicKey: h.publicKey))
    }

    // MARK: The vault says no

    @Test func oneRefusedConnectionOfTwoKeepsTheCard() async throws {
        let h = try await harness { try Self.addConnection(&$0) }
        await h.computer.refuseRequest(Self.secondConnectionID, code: "approval_key_unknown")
        await h.store.approveFlowInstallGrants(h.record)
        #expect(await h.computer.approvalMethods == ["secret.home", "secret.approve"])
        #expect(await h.computer.writes.isEmpty)
        #expect(h.store.failure?.text == "The computer refused the request.")
        #expect(h.store.canAnswer(h.record) && h.store.flowSecretsModel(for: h.record).offersDecline)

        // Allow works again, and asks again: the refused envelope is spent.
        await h.computer.refuseRequest(nil)
        await h.store.approveFlowInstallGrants(h.record)
        #expect(h.maker.signatures == 2)
        #expect(h.store.localState(id: h.record.id) == .answeredHere)
    }

    // MARK: The vault's answer is lost

    @Test func aLostVaultAnswerIsFetchedWithTheSameBytesAndOneCheck() async throws {
        let h = try await harness()
        await h.computer.loseConnectionReplies(1)
        await h.store.approveFlowInstallGrants(h.record)
        try await expectOneSignatureInEveryCall(h, vaultCalls: 2)
        #expect(h.store.localState(id: h.record.id) == .answeredHere)
        #expect(h.journal.entries().isEmpty)
    }

    @Test func aTwiceLostAnswerWaitsForThePersonAndNeverAsksAgain() async throws {
        let h = try await harness()
        await h.computer.loseConnectionReplies(2)
        await h.store.approveFlowInstallGrants(h.record)
        #expect(await h.computer.vaultCalls.count == 2)
        #expect(await h.computer.writes.isEmpty)
        #expect(h.store.failure?.text == "The approval couldn't be confirmed.")
        #expect(h.journal.entries().count == 1)
        #expect(h.store.flowSecretsModel(for: h.record).listApproval?.isGranted == false)
        // A decline would answer only the card, and leave what the vault may have granted.
        await h.store.declineSecretUse(h.record)
        #expect(await h.computer.writes.isEmpty)
        #expect(try await buttons(h.store, h.record) == ["Check again"])

        await h.store.approveFlowInstallGrants(h.record)
        try await expectOneSignatureInEveryCall(h, vaultCalls: 3)
        #expect(h.store.localState(id: h.record.id) == .answeredHere)
        #expect(h.journal.entries().isEmpty)
    }

    /// The card's own answer failed after the vault's yes. Only that answer is
    /// sent again.
    @Test func aRefusedCardAnswerIsSentAgainWithoutTheVaultOrTheOwner() async throws {
        let h = try await harness()
        await h.computer.scriptAnswer(.refusal("consent_unavailable"))
        await h.store.approveFlowInstallGrants(h.record)
        #expect(h.store.flowSecretsModel(for: h.record).listApproval?.isGranted == true)
        #expect(try await buttons(h.store, h.record) == ["Send the answer again"])
        await h.computer.scriptAnswer(.body(try JSONSerialization.data(
            withJSONObject: S.object(S.twoKeysAndConnection.recorded(), "answer", "reply"))))
        await h.store.approveFlowInstallGrants(h.record)
        #expect(await h.computer.approvalMethods == ["secret.home", "secret.approve", "consent.answer", "consent.answer"])
        try await expectOneSignatureInEveryCall(h, vaultCalls: 1)
        #expect(h.store.localState(id: h.record.id) == .answeredHere)
    }

    private func expectOneSignatureInEveryCall(_ h: FlowGrantsHarness, vaultCalls: Int) async throws {
        #expect(h.maker.signatures == 1 && h.maker.ownerChecks.asked == 1, "the owner was asked again")
        let calls = await h.computer.vaultCalls
        try #require(calls.count == vaultCalls)
        #expect(calls.allSatisfy { $0 as NSDictionary == calls[0] as NSDictionary })
        for write in await h.computer.writes {
            #expect(try proof(write)["signature_b64url"] as? String == calls[0]["signature_b64url"] as? String)
        }
        #expect(await !h.computer.writes.isEmpty)
    }

    /// After a relaunch the transport's record of the call can hold the
    /// vault's answer. The card is answered with it, and the vault hears nothing.
    @Test func aRelaunchFinishesFromTheTransportsRecord() async throws {
        let h = try await harness()
        await h.computer.loseConnectionReplies(2)
        await h.store.approveFlowInstallGrants(h.record)
        let entry = try #require(h.journal.entries().first)
        let sent = try #require(await h.computer.connectionWrites.last)
        await h.computer.settle(entry.effect, try await h.computer.vaultReply(to: sent))

        let store = try await h.relaunched()
        await store.resolveJournaledSecretApprovals()
        #expect(await h.computer.settledLookups == [entry.effect])
        try await expectOneSignatureInEveryCall(h, vaultCalls: 2)
        #expect(store.localState(id: h.record.id) == .answeredHere)
        #expect(h.journal.entries().isEmpty)
    }

    /// The vault granted the connection, but the card's answer failed and the
    /// app was closed. The kept signature finishes the card, and the vault
    /// hears nothing more.
    @Test func aRelaunchFinishesWhatTheVaultGranted() async throws {
        let h = try await harness()
        await h.computer.scriptAnswer(.refusal("store_busy"))
        await h.store.approveFlowInstallGrants(h.record)
        let kept = try #require(h.journal.entries().first)
        #expect(kept.granted == [Self.connectionID] && kept.listSignature != nil)

        let store = try await h.relaunched()
        #expect(!store.flowSecretsModel(for: h.record).offersDecline)
        await h.computer.scriptAnswer(.body(try JSONSerialization.data(
            withJSONObject: S.object(S.twoKeysAndConnection.recorded(), "answer", "reply"))))
        await store.resolveJournaledSecretApprovals()
        #expect(await h.computer.settledLookups.isEmpty)
        try await expectOneSignatureInEveryCall(h, vaultCalls: 1)
        #expect(store.localState(id: h.record.id) == .answeredHere)
        #expect(h.journal.entries().isEmpty)
    }

    @Test func aRelaunchThatLearnsNothingSendsNothingUntilThePersonAsks() async throws {
        let h = try await harness()
        await h.computer.loseConnectionReplies(2)
        await h.store.approveFlowInstallGrants(h.record)
        let store = try await h.relaunched()
        await store.resolveJournaledSecretApprovals()
        #expect(await h.computer.vaultCalls.count == 2)
        #expect(await h.computer.writes.isEmpty)
        #expect(try await buttons(store, h.record) == ["Check again"])
        // Lost again, twice: still one approval, and still one entry for it.
        await h.computer.loseConnectionReplies(2)
        await store.approveFlowInstallGrants(h.record)
        #expect(h.journal.entries().count == 1)
        #expect(await h.computer.writes.isEmpty)
        await store.approveFlowInstallGrants(h.record)
        try await expectOneSignatureInEveryCall(h, vaultCalls: 5)
        #expect(store.localState(id: h.record.id) == .answeredHere)
    }

    /// An entry that isn't this phone's signature over exactly this card is
    /// neither sent nor believed, even when the vault's yes to it is recorded.
    @Test(arguments: ["no signature", "damaged signature", "other envelope", "unreadable file"])
    func anApprovalOnDiskThatDoesntFitTheCardIsNeverUsed(damage: String) async throws {
        let h = try await harness()
        await h.computer.loseConnectionReplies(2)
        await h.store.approveFlowInstallGrants(h.record)
        var entry = try #require(h.journal.entries().first)
        let envelope: Data
        switch damage {
        case "other envelope":
            let request = SecretUseRequest(requestID: Self.connectionID, statement: Data("{}".utf8), expiresAtMillis: 0)
            envelope = try SecretApproval.envelope([request], decision: .allow, duration: .version,
                                                   deviceFingerprint: h.fingerprint, now: S.recordedNow)
        default: envelope = entry.envelope
        }
        var signature = entry.listSignature
        if damage == "no signature" { signature = nil }
        if damage == "damaged signature" { signature?[10] ^= 1 }
        entry = .init(effect: entry.effect, computerKey: entry.computerKey, cardID: entry.cardID, envelope: envelope,
                      cardComputerKey: entry.cardComputerKey, round: entry.round, listSignature: signature)
        try h.journal.save(entry)
        if damage == "unreadable file" {
            for file in try FileManager.default.contentsOfDirectory(at: h.journal.folder, includingPropertiesForKeys: nil) {
                try Data(#"{"effect":1}"#.utf8).write(to: file)
            }
        }
        await h.computer.settle(entry.effect, try await h.computer.vaultReply(to: ["envelope_b64url": Base64URL.encode(envelope)]))

        let store = try await h.relaunched()
        await store.resolveJournaledSecretApprovals()
        #expect(await h.computer.vaultCalls.count == 2)
        #expect(await h.computer.writes.isEmpty)
        #expect(h.maker.signatures == 1)
        // What is left is a card to approve anew, with a question of its own.
        #expect(store.flowSecretsModel(for: h.record).listApproval == nil)
        #expect(try await buttons(store, h.record) == [VerificationWords.approve, "Decline"])
    }

    // MARK: Nothing is sent for a card that isn't the one on screen

    /// Each happens while the system asks its question, so the signature is
    /// made and then thrown away.
    @Test(arguments: ["card changed", "list no longer taken", "new session", "deadline", "another key"], [true, false])
    func whatChangesDuringTheCheckSendsNothing(_ change: String, connection: Bool) async throws {
        let sample: S = connection ? .twoKeysAndConnection : .twoKeys
        let h = try await harness(sample)
        let (computer, clock) = (h.computer, h.clock)
        var card = try sample.served()
        switch change {
        case "card changed":
            card["expiresAtMs"] = try #require(h.record.expiresAtMs) - 1
            try await computer.serve(card, afterGets: 1)
        case "list no longer taken":
            card["signatureList"] = false
            try await computer.serve(card, afterGets: 1)
        case "new session": h.maker.onSignature = { computer.publishSession(2) }
        case "deadline":
            let deadline = Date(timeIntervalSince1970: Double(try #require(h.record.expiresAtMs)) / 1_000)
            h.maker.onSignature = { clock.date = deadline }
        default: h.maker.strayKeySeed = Data(repeating: 0x33, count: 32)
        }
        await h.store.approveFlowInstallGrants(h.record)
        #expect(h.maker.signatures == 1)
        #expect(await computer.vaultCalls.isEmpty)
        #expect(await computer.writes.isEmpty)
        #expect(h.store.failure?.cardKey == h.record.id)
        #expect(h.store.signingGrantID == nil && h.journal.entries().isEmpty)
        #expect(h.store.flowSecretsModel(for: h.record).listApproval == nil)
    }

    /// The vault said yes, and the card then turns out to be another one.
    @Test func aCardThatChangesAfterTheVaultsYesIsNotAnswered() async throws {
        let h = try await harness()
        var card = try S.twoKeysAndConnection.served()
        card["expiresAtMs"] = try #require(h.record.expiresAtMs) - 1
        try await h.computer.serve(card, afterGets: 2)
        await h.store.approveFlowInstallGrants(h.record)
        #expect(await h.computer.vaultCalls.count == 1)
        #expect(await h.computer.writes.isEmpty)
        #expect(h.store.failure?.text == ConfigPlanCard.changed)
    }

    /// A refused answer, one of each kind that Approvals recorded, leaves the
    /// card open with nothing recorded.
    @Test(arguments: ["digest-of-a-record-missing", "malformed-signature", "repeated-digest", "with-grant-signatures"])
    func anAnswerApprovalsRefusesLeavesTheCardOpen(refusal: String) async throws {
        let recorded = try S.object(S.file("flow-install-grants-v2", "refusals"), refusal)
        let code = try #require(S.object(recorded, "error")["code"] as? String)
        #expect(code == ElicitationStore.invalidAnswerCode)
        let h = try await harness(.twoKeys)
        await h.computer.scriptAnswer(.refusal(code))
        await h.store.approveFlowInstallGrants(h.record)
        #expect(await h.computer.writes.count == 1)
        #expect(h.store.failure?.text == ElicitationFailure.notAnsweredLine)
        #expect(h.store.localState(id: h.record.id) == .none && h.store.canAnswer(h.record))
    }

    // MARK: When Allow is offered

    @Test(arguments: ["missing", "false", #""true""#, "1"])
    func withoutTheListThereIsNoAllow(flag: String) async throws {
        for sample in [S.twoKeys, .twoKeysAndConnection] {
            let h = try await harness(sample) { card in
                card["signatureList"] = flag == "missing" ? nil
                    : try JSONSerialization.jsonObject(with: Data(flag.utf8), options: .fragmentsAllowed)
            }
            let card = FlowSecretsCardView(store: h.store, record: h.record, computerName: "Studio",
                                           clock: { S.recordedNow })
            let words = card.rows().flatMap { UIKitComparison.visibleTexts(in: $0) }
            #expect(words.contains("Update CortexKit on Studio to approve this here."))
            #expect(try await buttons(h.store, h.record) == ["Decline"])
            await h.tryEveryApproval()
            #expect(h.maker.signatures == 0)
            #expect(await h.computer.approvalMethods.isEmpty)

            let decline = try S.object(S.file(sample.folder, sample.card), "decline", "answer")
            await h.computer.scriptAnswer(.body(try JSONSerialization.data(withJSONObject: S.object(decline, "reply"))))
            await h.store.declineSecretUse(h.record)
            let sent = try #require(await h.computer.writes.first)
            #expect(sent as NSDictionary == (try ConsentFixture.answerParams(S.object(decline, "params"))) as NSDictionary)
            #expect(h.store.localState(id: h.record.id) == .answeredHere)
        }
    }

    @Test func aCardWithOneKeyNeedsNoList() async throws {
        let h = try await harness(.oneKey) { $0["signatureList"] = nil }
        #expect(try await buttons(h.store, h.record) == [VerificationWords.approve, "Decline"])
        await h.store.approveFlowInstallGrants(h.record)
        let write = try #require(await h.computer.writes.first)
        #expect((write["grantSignatures"] as? [[String: String]])?.count == 1 && write["grantListSignature"] == nil)
        #expect(h.maker.signatures == 1)
    }

    private func buttons(_ store: ElicitationStore, _ record: ElicitationRecord) async throws -> [String] {
        func found(_ view: UIView) -> [String] {
            (view as? AskPageButton).map { [$0.accessibilityLabel ?? ""] } ?? view.subviews.flatMap(found)
        }
        let card = FlowSecretsCardView(store: store, record: store.records[record.id] ?? record, computerName: "Studio",
                                       clock: { S.recordedNow })
        defer { card.disappeared() }
        return card.rows().flatMap(found).map { String($0.prefix { $0 != "," }) }
    }
}
