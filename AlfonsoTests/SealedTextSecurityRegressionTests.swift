import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

@MainActor
struct SealedTextSecurityRegressionTests {
    private func loaded(_ wire: [String: Any], busy: Int = 0, retryAfterMs: UInt64 = 1_000) throws
        -> (ElicitationStore, ElicitationRecord, SealedSecurityClient) {
        let client = try SealedSecurityClient(card: ConsentFixture.data(wire), busy: busy, retryAfterMs: retryAfterMs)
        let store = ElicitationStore(client: client)
        let record = try ElicitationRecord(wire: wire)
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        return (store, record, client)
    }

    @Test func confirmingAfterListWithdrawalNeitherSealsNorSends() async throws {
        let (store, record, client) = try loaded(SealedTextSamples.card(live: true))
        var seals = 0
        let entry = SealedTextEntry { input, text, card, round in
            seals += 1
            return try input.seal(text, card: card, round: round)
        }
        entry.text = "invented-secret"
        let grant = try #require(record.option(id: "allow_once"))
        await store.tap(grant, on: record, sealedText: entry)
        #expect(store.isArmed(choiceID: grant.id, cardKey: record.id))
        store.apply(page: ElicitationListPage(records: [], unreadable: []))
        #expect(!store.canAnswer(record))
        #expect(store.armed == nil)
        #expect(entry.text.isEmpty)
        await store.tap(grant, on: record, sealedText: entry)
        #expect(seals == 0)
        #expect(await client.requests.isEmpty)
    }

    @Test func sameRoundDisplayChangesWipeAndRejectTheOldSnapshot() async throws {
        for change in ["title", "prompt", "facts", "target", "requester", "options", "expiry"] {
            var wire = try SealedTextSamples.card(live: true)
            let (store, record, client) = try loaded(wire)
            let entry = SealedTextEntry(); entry.text = "invented-secret"
            let grant = try #require(record.option(id: "allow_once"))
            await store.tap(grant, on: record, sealedText: entry)
            switch change {
            case "title": wire["title"] = "A different title"
            case "prompt": wire["prompt"] = "A different prompt"
            case "facts": wire["facts"] = [["label": "Command", "value": "a different command"]]
            case "target": wire["target"] = ["kind": "machine", "label": "Another computer"]
            case "requester": wire["requesterName"] = "Another requester"
            case "options": wire["options"] = [["id": "deny", "label": "Decline", "effect": "decline"]]
            default: wire["expiresAtMs"] = 1
            }
            let updated = try ElicitationRecord(wire: wire)
            store.apply(page: ElicitationListPage(records: [updated], unreadable: []))
            #expect(entry.text.isEmpty, "\(change) kept typed text")
            #expect(store.armed == nil, "\(change) kept an armed grant")
            #expect(!store.canAnswer(record), "\(change) accepted the old snapshot")
            await store.tap(grant, on: record, sealedText: entry)
            #expect(await client.requests.isEmpty, "\(change) sent the old snapshot")
            #expect(store.record(id: record.id) == updated, "\(change) restored the old record")
        }
    }

    @Test func manifestApprovalPausedBeforeUnreadableRereadSendsNothing() async throws {
        let helper = ManifestBindingCardTests()
        let security = ManifestBindingSecurityTests()
        let client = ManifestCardTestClient()
        await helper.scriptHome(client)
        let gate = SecretTestGate()
        await client.vault.hold(.manifestApprove, on: gate)
        await client.vault.script(.manifestApprove, .body(String(decoding: try ManifestBindingSamples.body("approve.reply"), as: UTF8.self)))
        await client.vault.script(.consentAnswer, .body(String(decoding: try ManifestCardSamples.body("phone-answer-allow"), as: UTF8.self)))
        let store = helper.setup(clients: [client])
        let card = try ManifestCardSamples.record()
        let task = Task { await store.manifestBindingModel(for: card).allow(card, store: store) }
        await gate.waitUntilEntered()
        var raw = try ManifestCardSamples.rawCard(); raw["inputs"] = []
        try await security.publish(raw, client: client, store: store)
        await gate.release()
        await task.value
        #expect(await client.bodies(.consentAnswer).isEmpty)
    }

    @Test func unreadableSpecializedDeclinesRejectAdvisoryChoiceIDsAndBlockedModels() async throws {
        for kind in ["manifest_binding", "secret_use", "flow_install", "config_plan"] {
            for blocked in [false, true] {
                var wire = try SealedTextSamples.card(live: true)
                wire["kind"] = kind; wire["inputs"] = []
                if kind == "flow_install" { wire["flowInstall"] = ["secrets": []] }
                wire["options"] = [
                    ["id": "decline", "label": "Decline", "effect": "decline"],
                    ["id": "advisory-decline", "label": "Not the decline", "effect": "decline"],
                ]
                let (store, card, client) = try loaded(wire)
                if blocked {
                    let approval = SecretUnconfirmedApproval(envelope: Data(), requestIDs: ["test"], duration: .once, effect: "pending")
                    switch kind {
                    case "manifest_binding": store.manifestBindingModel(for: card).block()
                    case "secret_use": store.secretUseModel(for: card).restore(approval, for: card, items: [], sentTo: 0)
                    case "flow_install":
                        let model = store.flowSecretsModel(for: card)
                        model.restore(approval, for: card, sentTo: 0, members: store.secretVaultMembers)
                        try #require(model.stage == .unconfirmed)
                    default: continue
                    }
                }
                let option = try #require(card.option(id: blocked ? "decline" : "advisory-decline"))
                await store.tap(option, on: card)
                #expect(await client.requests.isEmpty, "\(kind) bypassed its decline guards")
            }
        }
    }

    @Test func unreadableConfigFallbackUsesGuardedDeclinePath() throws {
        let store = try source("Alfonso/Elicitations/ElicitationStore.swift")
        let start = try #require(store.range(of: "func tap(_ option:"))
        let end = try #require(store.range(of: "private func send(", range: start.upperBound..<store.endIndex))
        let tap = String(store[start.lowerBound..<end.lowerBound])
        #expect(tap.contains("await declineConfigPlan(record)"))
        let decline = try #require(store.range(of: "func declineConfigPlan("))
        #expect(store[decline.lowerBound...].contains("configPlanModel(for: record).offersDecline"))
    }

    @Test func nativeEditsDisarmSynchronouslyWithoutASecretComparison() async throws {
        let (store, record, _) = try loaded(SealedTextSamples.card(live: true))
        let entry = SealedTextEntry(); entry.text = "invented-secret"
        let grant = try #require(record.option(id: "allow_once"))
        await store.tap(grant, on: record, sealedText: entry)
        #expect(store.isArmed(choiceID: grant.id, cardKey: record.id))
        let field = UITextField(); field.text = "another-invented-value"
        entry.field = field
        SealedTextSecureField.Coordinator(entry: entry).changed(field)
        #expect(store.armed == nil)
        #expect(entry.text == "another-invented-value")
        entry.wipe()
        #expect(entry.text.isEmpty)
        #expect(field.text == "")
    }

    @Test func sealedAnswerHeldDuringConnectionPreparationExpiresWithoutAFrame() async throws {
        for withdrawn in [false, true] {
            let peer = SealedDispatchPeer()
            let session = try await peer.session()
            let gate = SecretTestGate()
            let manager = try FedManagementClient(
                computer: PairedComputer(peerPublicKeyHex: String(repeating: "07", count: 32), name: "sealed-test-peer"),
                account: FedSettings(), dialOverride: { await gate.wait(); return session })
            var wire = try SealedTextSamples.card(live: true)
            wire["expiresAtMs"] = Int64(Date().timeIntervalSince1970 * 1_000) + 300
            let card = try ElicitationRecord(wire: wire)
            let store = ElicitationStore(client: manager)
            store.apply(page: ElicitationListPage(records: [card], unreadable: []))
            let entry = SealedTextEntry(); entry.text = "invented-secret"
            let grant = try #require(card.option(id: "allow_once"))
            await store.tap(grant, on: card, sealedText: entry)
            let task = Task { await store.tap(grant, on: card, sealedText: entry) }
            await gate.waitUntilEntered()
            if withdrawn { store.apply(page: ElicitationListPage(records: [], unreadable: [])) }
            else { try await Task.sleep(for: .milliseconds(350)) }
            await gate.release()
            await task.value
            #expect(await peer.answerFrames == 0, "a late sealed frame left the phone")
            await manager.disconnect()
        }
    }

    @Test func specializedGrantExpiredUnderItsVaultFixtureClockSendsNothing() async throws {
        var wire = try SecretUseSamples.singleObject()
        wire["expiresAtMs"] = Int64(SecretSessionFixture.issuedAt.timeIntervalSince1970 * 1_000) - 1
        let client = try SealedSecurityClient(card: ConsentFixture.data(wire))
        let store = ElicitationStore(clients: [client], now: { SecretSessionFixture.issuedAt })
        let record = try ElicitationRecord(wire: wire)
        store.apply(page: ElicitationListPage(records: [record], unreadable: []))
        let golden = try SecretGolden.object(SecretGolden.approveRequest)
        let encoded = try #require(golden["envelope_b64url"])
        let envelope = try #require(Base64URL.decode(encoded))
        _ = await store.answerSecretUse(record, envelope: envelope)
        #expect(await client.requests.isEmpty)
    }

    @Test func cingulateBusyDoesNotResendOrResealTheAnswer() async throws {
        let (store, record, client) = try loaded(SealedTextSamples.card(live: true), busy: 1)
        var seals = 0
        let entry = SealedTextEntry { input, text, card, round in
            seals += 1
            return try input.seal(text, card: card, round: round)
        }
        entry.text = "invented-secret"
        let grant = try #require(record.option(id: "allow_once"))
        await store.tap(grant, on: record, sealedText: entry)
        await store.tap(grant, on: record, sealedText: entry)
        let requests = await client.requests
        #expect(requests.count == 1)
        #expect(seals == 1)
        #expect(entry.text.isEmpty)
        #expect(store.localState(id: record.id) != .answeredHere)
    }

    @Test func cingulateBusyShowsTheRefusalEvenWithALongRetryHint() async throws {
        let (store, record, client) = try loaded(SealedTextSamples.card(live: true), busy: 99, retryAfterMs: 30_000)
        let entry = SealedTextEntry(); entry.text = "invented-secret"
        let grant = try #require(record.option(id: "allow_once"))
        await store.tap(grant, on: record, sealedText: entry)
        await store.tap(grant, on: record, sealedText: entry)
        #expect(await client.requests.count == 1)
        #expect(entry.text.isEmpty)
        #expect(store.failure?.text == ElicitationFailure.notAnsweredLine)
    }

    private func source(_ relativePath: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(relativePath), encoding: .utf8)
    }

    @Test func roundRejectsFloatingPointNumbers() throws {
        var wire = try SealedTextSamples.card(live: true)
        wire["round"] = NSNumber(value: 1.0)
        #expect(throws: ElicitationDecodeError.self) { try ElicitationRecord(wire: wire) }
    }

    @Test func secretValueIsNeverAViewChangeComparison() throws {
        let view = try source("Alfonso/Elicitations/ElicitationCardView.swift")
        #expect(!view.contains("sealedText.text"), "Tracking the entry's observable plaintext would make every key press a view invalidation")
        #expect(view.contains("field.valueDidChange ="))
        #expect(view.contains("block.replaceTrailingRows(after: 2"))
    }

    @Test func sealZeroesItsOwnedMutablePlaintextBuffer() throws {
        let input = try source("Alfonso/Elicitations/SealedTextInput.swift")
        let start = try #require(input.range(of: "func seal(_ text: String"))
        let end = try #require(input.range(of: "enum SealedTextError", range: start.upperBound..<input.endIndex))
        let seal = String(input[start.lowerBound..<end.lowerBound])
        #expect(!seal.contains("sender.seal(Data(text.utf8)"))
        #expect(seal.contains("var plaintext = Data(text.utf8)"))
        #expect(seal.contains("defer { plaintext.resetBytes(in: 0..<plaintext.count) }"))
        #expect(seal.contains("sender.seal(plaintext, authenticating: Data())"))
    }
}
