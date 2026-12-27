import Foundation
import SignedKit
import SubcFed
import Synchronization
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
        var wire = try SealedTextSamples.card(live: true)
        let (store, record, client) = try loaded(wire)
        let approval = OpenApprovalForTest(record, in: store)
        defer { approval.close() }
        let page = try await approval.ready()
        let field = try #require(page.what?.field)
        approval.desk.tell(.fieldChanged(version: field.version, bytes: 15))
        try #require(await WatchTestSupport.eventually { approval.desk.showing.page?.options.contains { $0.id == "allow_once" && $0.isReady } == true })
        let shown = try #require(approval.desk.showing.page)
        approval.entry.text = "invented-secret"
        wire["state"] = "withdrawn"
        await client.serve(ConsentFixture.data(wire))
        await store.refresh()
        #expect(!store.canAnswer(record))
        try #require(await WatchTestSupport.eventually {
            guard let page = approval.desk.showing.page else { return false }
            if case .open = page.state { return false }
            return true
        })
        approval.desk.tell(.send(.init(version: shown.version, choices: shown.choices, option: "allow_once")))
        #expect(await client.requests.isEmpty)
    }

    @Test func sameRoundDisplayChangesWipeAndRejectTheOldSnapshot() async throws {
        for change in ["title", "prompt", "facts", "target", "requester", "options", "expiry"] {
            var wire = try SealedTextSamples.card(live: true)
            let (store, record, client) = try loaded(wire)
            let phone = try ApprovalPageTests.Phone(record)
            let field = try #require(phone.page?.what?.field)
            phone.tell(.fieldChanged(version: field.version, bytes: 15))
            let shown = try #require(phone.page)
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
            phone.receive(try ConsentFixture.data(wire))
            #expect(phone.page?.what?.field?.cleared != false, "\(change) kept typed text")
            #expect(!store.canAnswer(record), "\(change) accepted the old snapshot")
            phone.tellObsolete(.send(.init(version: shown.version, choices: shown.choices, option: "allow_once")))
            #expect(phone.asked.allSatisfy { if case .seal = $0 { false } else { true } }, "\(change) sealed on an old tap")
            #expect(await client.requests.isEmpty, "\(change) sent the old snapshot")
            #expect(store.record(id: record.id) == updated, "\(change) restored the old record")
        }
    }

    @Test func unreadableSpecializedDeclinesRejectAdvisoryChoiceIDsAndBlockedModels() async throws {
        for kind in ["secret_use", "flow_install", "config_plan"] {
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
                    case "secret_use": store.secretUseModel(for: card).restore(approval, for: card, items: [], sentTo: 0)
                    case "flow_install":
                        let model = store.flowSecretsModel(for: card)
                        model.restore(approval, for: card, sentTo: 0, members: store.secretVaultMembers)
                        try #require(model.stage == .unconfirmed)
                    default: continue
                    }
                }
                if blocked {
                    #expect(store.hasOpenSpecializedAnswer(card))
                    if kind == "secret_use" {
                        expectSpecializedApprovalScreen(card, in: store, body: SecretUseCardView.self)
                        #expect(!store.secretUseModel(for: card).offersDecline)
                    } else {
                        expectSpecializedApprovalScreen(card, in: store, body: FlowSecretsCardView.self)
                        #expect(!store.flowSecretsModel(for: card).offersDecline)
                    }
                } else {
                    let phone = try ApprovalPageTests.Phone(card)
                    try phone.tap("advisory-decline")
                    #expect(phone.asked.allSatisfy { if case .answer = $0 { false } else { true } })
                }
                #expect(await client.requests.isEmpty, "\(kind) bypassed its decline guards")
            }
        }
    }

    @Test func nativeEditsReportByteCountSynchronouslyWithoutASecretComparison() {
        let entry = SealedTextEntry()
        let field = SealedTextSecureField(title: "Password", entry: entry)
        var counts: [Int] = []
        field.valueDidChange = { counts.append(field.text?.utf8.count ?? 0) }
        field.text = "é"
        counts.removeAll()
        field.sendActions(for: .editingChanged)
        #expect(counts == [2])
        #expect(entry.text == "é")
        field.text = "ab"
        counts.removeAll()
        field.sendActions(for: .editingChanged)
        #expect(counts == [2])
        #expect(entry.text == "ab")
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
            let wire = try SealedTextSamples.card()
            let phone = try ApprovalPageTests.Phone(ConsentFixture.data(wire))
            let (number, call, _) = try prepareSealedAnswer(on: phone)
            guard case let .answer(_, _, until, _, _)? = phone.asked.last else { Issue.record("No answer to send"); return }
            let now = phone.now
            // As the driver asks it: the answer has a time of its own, and the rules know what has become of the card.
            func isAllowed() -> Bool { phone.now.steady < until && phone.mayLeave(number) }
            let mayLeave = Synchronization.Mutex(isAllowed())
            #expect(mayLeave.withLock { $0 })
            let calls = ApprovalCalls(client: { _ in manager }, clock: { _ in nil }, now: { now }, clockAhead: { 0 })
            let task = Task { await calls.answer(call, mayLeave: { mayLeave.withLock { $0 } }) }
            await gate.waitUntilEntered()
            if withdrawn { phone.tell(.listed(.init(computer: "studio", cards: [], age: phone.age))) }
            else { phone.advance(300_000) }
            let allowed = isAllowed()
            #expect(!allowed)
            mayLeave.withLock { $0 = allowed }
            await gate.release()
            guard case .notSent = await task.value else { Issue.record("The connection did not rule out sending"); continue }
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
        let (_, record, client) = try loaded(SealedTextSamples.card(live: true), busy: 1)
        let phone = try ApprovalPageTests.Phone(record)
        try await refuseBusy(phone, client: client)
        #expect(phone.asked.filter { if case .seal = $0 { true } else { false } }.count == 1)
        #expect(phone.asked.filter { if case .answer = $0 { true } else { false } }.count == 1)
    }

    @Test func cingulateBusyShowsTheRefusalEvenWithALongRetryHint() async throws {
        let (_, record, client) = try loaded(SealedTextSamples.card(live: true), busy: 99, retryAfterMs: 30_000)
        let phone = try ApprovalPageTests.Phone(record)
        try await refuseBusy(phone, client: client)
        #expect(phone.page?.line != nil)
    }

    private func refuseBusy(_ phone: ApprovalPageTests.Phone, client: SealedSecurityClient) async throws {
        let (number, call, entry) = try prepareSealedAnswer(on: phone)
        let now = phone.now
        let calls = ApprovalCalls(client: { _ in client }, clock: { _ in nil }, now: { now }, clockAhead: { 0 })
        let end = await calls.answer(call, mayLeave: { true })
        guard case .refused(code: "store_busy", message: _) = end else { Issue.record("The adapter did not pass the busy code"); return }
        phone.tell(.answered(number: number, end: end))
        #expect(!UIKitComparison.visibleTexts(in: phone.view).contains { $0.contains("untrusted server wording") })
        #expect(await client.requests.count == 1)
        #expect(entry.text.isEmpty)
        if case .settled? = phone.page?.state { Issue.record("A refused answer was shown as settled") }
    }

    private func prepareSealedAnswer(on phone: ApprovalPageTests.Phone) throws -> (UInt64, ApprovalMachine.Call, SealedTextEntry) {
        let entry = SealedTextEntry(), box = ApprovalField()
        box.entry = entry
        entry.text = "invented-secret"
        let (version, key, info, maxBytes) = try phone.requestSeal(bytes: entry.text.utf8.count)
        let sealed = try #require(box.seal(to: key, info: info, maxBytes: maxBytes))
        phone.tell(.sealed(version: version, sealed: sealed))
        guard case let .answer(number, call, _, _, _)? = phone.asked.last else {
            Issue.record("No action sent the sealed answer"); throw CocoaError(.coderInvalidValue)
        }
        return (number, call, entry)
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
        let view = try source("Alfonso/Approvals/ApprovalPageView.swift")
        let entry = try source("Alfonso/Elicitations/SealedTextInput.swift")
        #expect(!view.contains("fieldEntry.text"), "The page must not read the entry's plaintext to compare render states")
        #expect(view.contains("input.valueDidChange ="))
        #expect(view.contains(".fieldChanged(version: field.version, bytes:"))
        #expect(entry.contains("@ObservationIgnored var text"))
    }

    @Test func sealZeroesItsOwnedMutablePlaintextBuffer() throws {
        let input = try source("Alfonso/Approvals/AppApprovalHands.swift")
        let start = try #require(input.range(of: "final class ApprovalField"))
        let seal = String(input[start.lowerBound...])
        #expect(!seal.contains("sender.seal(Data(entry.text.utf8)"))
        #expect(seal.contains("var plain = Data(entry.text.utf8)"))
        #expect(seal.contains("defer { plain.resetBytes(in: 0..<plain.count) }"))
        #expect(seal.contains("sender.seal(plain, authenticating: Data())"))
    }
}
