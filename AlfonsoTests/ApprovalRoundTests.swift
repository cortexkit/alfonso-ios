import CryptoKit
import Foundation
import SubcFed
import SwiftUI
import Testing
import UIKit
import UserNotifications
@testable import Alfonso

private enum RoundSamples {
    static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/config-plan-v1")

    static func object(_ name: String) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(contentsOf:
            directory.appendingPathComponent(name + ".json"))) as? [String: Any])
    }

    static func reply(_ name: String) throws -> Data {
        ConsentFixture.data(try #require(object(name)["reply"]))
    }

    static func record(_ name: String) throws -> ElicitationRecord {
        let reply = try #require(object(name)["reply"] as? [String: Any])
        return try ElicitationRecord(wire: #require(reply["result"]))
    }

    /// The sample card with another kind, for the round rules every card
    /// shares, such as arming, which a settings-change approve never uses.
    static func record(_ name: String, kind: String) throws -> ElicitationRecord {
        let reply = try #require(object(name)["reply"] as? [String: Any])
        var card = try #require(reply["result"] as? [String: Any])
        card["kind"] = kind
        return try ElicitationRecord(wire: card)
    }

    /// The approve sample's statement and signature, which Cingulate carries
    /// without reading.
    static func signed() throws -> ConfigConsentSignedAnswer {
        let params = try #require(object("approve")["params"] as? [String: Any])
        return ConfigConsentSignedAnswer(
            statement: try ConfigConsentSamples.bytes(params["statement"]),
            signature: try ConfigConsentSamples.bytes(params["signature_b64url"]))
    }
}

private actor RoundClient: ManagementClient {
    nonisolated let computerID: String? = "round-computer"
    private var replies: [String: [Data]] = [:]
    private(set) var answers = 0
    private var answerRefusal: String?

    func refuseAnswer(_ code: String) { answerRefusal = code }

    func enqueue(_ method: String, _ data: Data) { replies[method, default: []].append(data) }
    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if method == "consent.answer" { answers += 1 }
        if method == "consent.answer", let code = answerRefusal {
            throw FedFailure.moduleError(code: code, message: "arbitrary network wording")
        }
        guard replies[method]?.isEmpty == false else { throw URLError(.notConnectedToInternet) }
        return try FedManagementClient.decodeReply(body: replies[method]!.removeFirst(), method: method)
    }
}

@MainActor
struct ApprovalRoundTests {
    @Test func configPlanSamplesMatchTheVerifiedManifest() throws {
        let manifest = try Data(contentsOf: RoundSamples.directory.appendingPathComponent("SHA256SUMS"))
        let digest = SHA256.hash(data: manifest).map { String(format: "%02x", $0) }.joined()
        #expect(digest == "7050c048711e1ce5a7816a50338d24de1864dff8d7968501bf6c7cd811658fd3")
        let rows = try #require(String(data: manifest, encoding: .utf8)).split(whereSeparator: \.isNewline)
        #expect(rows.count == 16)
        for row in rows {
            let parts = row.split(separator: " ", omittingEmptySubsequences: true)
            let name = String(try #require(parts.last))
            let bytes = try Data(contentsOf: RoundSamples.directory.appendingPathComponent(name))
            #expect(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() == String(parts[0]))
        }
    }

    @Test func servedSamplesDecodeWithoutAdvertisingConfigPlanOrChangingAnswerParams() async throws {
        let client = RoundClient()
        await client.enqueue("consent.list_pending", try RoundSamples.reply("phone-list"))
        let page = try #require(try await client.pendingConsents(ifRevision: nil).page)
        #expect(page.records.count == 1)
        #expect(page.records.first?.round == 0)
        await client.enqueue("consent.get", try RoundSamples.reply("phone-get"))
        #expect(try await client.elicitation(id: "el_1")?.round == 0)
        await client.enqueue("consent.get", try RoundSamples.reply("phone-reopened"))
        let reopened = try #require(try await client.elicitation(id: "el_1"))
        #expect(reopened.round == 1 && reopened.isPending)
        #expect(reopened.unverified?.code == "signature")
        #expect(reopened.unverified?.reportedAtMs == 10_000)
        for (name, round) in [("approve", UInt64(0)), ("second-answer", UInt64(1))] {
            let params = try #require(RoundSamples.object(name)["params"] as? [String: Any])
            #expect(params["round"] == nil)
            await client.enqueue("consent.answer", try RoundSamples.reply(name))
            #expect(try await client.answerElicitation(id: "el_1", choiceID: "approve").record?.round == round)
        }
        #expect(!CingulateClientFeatures.declared.contains("config-plan"))
    }

    @Test func aHigherRoundSupersedesTerminalAndClearsTheLocalOutcome() async throws {
        let client = RoundClient()
        let store = ElicitationStore(clients: [client], now: { Date(timeIntervalSince1970: 10) })
        let initial = try RoundSamples.record("phone-get")
        let reopened = try RoundSamples.record("phone-reopened")
        store.apply(page: ElicitationListPage(records: [initial], unreadable: []))
        await client.enqueue("consent.answer", try RoundSamples.reply("approve"))
        // A settings-change approval is sent only with its signed statement.
        await store.answerConfigPlan(initial, signed: try RoundSamples.signed())
        #expect(store.localState(id: initial.id) == .answeredHere)
        store.apply(page: ElicitationListPage(records: [initial], unreadable: []))
        #expect(store.pending.isEmpty)
        store.apply(page: ElicitationListPage(records: [reopened], unreadable: []))
        #expect(store.record(id: initial.id)?.round == 1)
        #expect(store.pending == [reopened])
        #expect(store.localState(id: initial.id) == .none)
        #expect(store.canAnswer(reopened))
        #expect(!store.canAnswer(initial))
        await client.enqueue("consent.get", try RoundSamples.reply("phone-get"))
        #expect(await store.loadRecord(id: initial.id)?.round == 1)
        await client.enqueue("consent.answer", try RoundSamples.reply("second-answer"))
        await store.answerConfigPlan(reopened, signed: try RoundSamples.signed())
        store.apply(page: ElicitationListPage(records: [reopened, initial], unreadable: []))
        #expect(store.record(id: initial.id)?.isPending == false)
        #expect(store.pending.isEmpty)
    }

    @Test func reopeningClearsArmingAndSettledElsewhere() async throws {
        // Arming is the generic two-tap path, which a settings-change approve
        // never takes, so the round rule is shown on the same card served as
        // a generic kind.
        let store = ElicitationStore(client: RoundClient())
        let initial = try RoundSamples.record("phone-get", kind: "consent")
        let reopened = try RoundSamples.record("phone-reopened", kind: "consent")
        store.apply(page: ElicitationListPage(records: [initial], unreadable: []))
        await store.tap(try #require(initial.option(id: "approve")), on: initial)
        #expect(store.armed != nil)
        store.apply(page: ElicitationListPage(records: [], unreadable: []))
        #expect(store.isSettledElsewhere(initial.id))
        store.apply(page: ElicitationListPage(records: [reopened], unreadable: []))
        #expect(store.armed == nil)
        #expect(!store.isSettledElsewhere(initial.id))
        #expect(store.canAnswer(reopened))
    }

    @Test func aRefusedAnswerReloadsTheReopenedCardWithoutResending() async throws {
        let client = RoundClient()
        let store = ElicitationStore(clients: [client], now: { Date(timeIntervalSince1970: 10) })
        let initial = try RoundSamples.record("phone-get")
        store.apply(page: ElicitationListPage(records: [initial], unreadable: []))
        await client.refuseAnswer("elicitation_already_settled")
        await client.enqueue("consent.get", try RoundSamples.reply("phone-reopened"))
        await store.answerConfigPlan(initial, signed: try RoundSamples.signed())
        #expect(await client.answers == 1)
        #expect(store.record(id: initial.id)?.round == 1)
        #expect(store.localState(id: initial.id) == .none)
        #expect(store.pending.first?.isPending == true)
    }

    @Test func aGenericApproveTapOnASettingsChangeSendsNothing() async throws {
        let client = RoundClient()
        let store = ElicitationStore(client: client)
        let card = try RoundSamples.record("phone-get")
        store.apply(page: ElicitationListPage(records: [card], unreadable: []))
        await client.enqueue("consent.answer", try RoundSamples.reply("approve"))
        let approve = try #require(card.option(id: "approve"))
        await store.tap(approve, on: card)
        await store.tap(approve, on: card)
        #expect(await client.answers == 0)
        #expect(store.armed == nil)
        #expect(store.canAnswer(card))
    }

    @Test func anOlderInFlightAnswerCannotSettleTheReopenedCard() async throws {
        let client = ScriptedConsentClient()
        let store = ElicitationStore(client: client)
        let initial = try ElicitationRecord(wire: ConsentFixture.record())
        var reopened = initial
        reopened.round = 1
        store.apply(page: ElicitationListPage(records: [initial], unreadable: []))
        await client.setAnswer(ConsentFixture.answered("deny"))
        await client.holdNextAnswer()
        let answer = Task { await store.tap(initial.options[1], on: initial) }
        while await client.answerCount() == 0 { await Task.yield() }
        store.apply(page: ElicitationListPage(records: [reopened], unreadable: []))
        await client.releaseAnswer()
        await answer.value
        #expect(store.record(id: initial.id) == reopened)
        #expect(store.localState(id: initial.id) == .none)
        #expect(store.pending == [reopened])
    }

    @Test func invalidPresentRoundsAreNotReadAsTheInitialRound() throws {
        for value: Any in [0, -1, 1.5, true, "1", NSNull()] {
            var fields = ConsentFixture.record()
            fields["round"] = value
            #expect(throws: ElicitationDecodeError.self) { try ElicitationRecord(wire: fields) }
            let plaintext = ConsentFixture.data(["elicitationId": "el_1", "round": value])
            #expect(PushPayloadReader.subject(inPlaintext: plaintext) == nil)
        }
    }

    @Test func aColdLaunchDiscardsAnOlderSecretApprovalButRestoresTheSameRound() async throws {
        for round in [UInt64(0), UInt64(1)] {
            let fixture = SecretSessionFixture()
            defer { try? FileManager.default.removeItem(at: fixture.journalFolder) }
            let before = ElicitationStore(clients: [fixture.vault], makeSecretSession: { _ in fixture.session() })
            var initial = try SecretUseSamples.record("single-phone-get.json")
            initial.round = round
            before.apply(page: ElicitationListPage(records: [initial], unreadable: []))
            await fixture.vault.setTracksEffects(true)
            await fixture.vault.script(.secretApprove, .lost)
            let model = before.secretUseModel(for: initial)
            model.chosenDuration = .hour
            await model.allow(initial, store: before, computer: "Studio", now: SecretSessionFixture.issuedAt)
            #expect(model.stage == .unconfirmed)
            #expect(fixture.journal.entries().count == 1)
            #expect((fixture.journal.entries().first?.round ?? 0) == round)
            var reopened = initial
            reopened.round = 1
            let relaunched = ElicitationStore(clients: [fixture.vault], makeSecretSession: { _ in fixture.session() })
            var object = try SecretUseSamples.singleObject()
            object["round"] = 1
            await fixture.vault.script(.consentGet, .body(String(decoding: ConsentFixture.data(object), as: UTF8.self)))
            await relaunched.resolveJournaledSecretApprovals()
            #expect(relaunched.record(id: reopened.id)?.round == 1)
            let restored = relaunched.secretUseModel(for: reopened)
            #expect(restored.stage == (round == 0 ? .choosing : .unconfirmed))
            #expect(fixture.journal.entries().count == (round == 0 ? 0 : 1))
            #expect(await fixture.vault.calls(.consentAnswer).isEmpty)
            #expect(await fixture.vault.calls(.secretApprove).count == 1)
        }
    }

    @Test func aColdLaunchDiscardsAnOlderManifestApproval() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("round-manifest-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let journal = ManifestBindingJournal(folder: folder)
        let entry = ManifestBindingJournal.Entry(cardComputerKey: "round-computer", cardID: "el_1",
            vaultComputerKey: "round-computer", envelope: ConsentFixture.data(["proposal_id": "proposal"]),
            effect: "effect", approved: true)
        try journal.save(entry)
        let relaunched = ElicitationStore(clients: [RoundClient()], manifestBindingJournal: journal)
        let reopened = try RoundSamples.record("phone-reopened")
        #expect(relaunched.manifestBindingModel(for: reopened).pending == nil)
        #expect(journal.entries().isEmpty)
        var current = entry
        current.round = 1
        try journal.save(current)
        try journal.save(entry)
        journal.remove(entry)
        #expect(journal.entries() == [current])
    }

    @Test func lateRoundZeroRetractionIsRefusedAndCannotRemoveRoundOneBanner() throws {
        let harness = AuthenticatedPushHarness()
        let service = harness.service()
        func deliver(_ name: String) throws -> (identifier: String, banner: UNNotificationContent) {
            let bytes = try PushPlaintextVectorCorpus.bytes(name + ".jcs")
            let identifier = try #require(PushPlaintextVectorCorpus.notificationID(in: bytes))
            let content = UNMutableNotificationContent()
            content.userInfo = [PushPayloadKeys.sealedBlob: try harness.seal(bytes).base64EncodedString(),
                                PushPayloadKeys.round: 999]
            var banner: UNNotificationContent?
            service.didReceive(UNNotificationRequest(identifier: identifier, content: content, trigger: nil)) {
                banner = $0
            }
            #expect(banner?.userInfo[PushPayloadKeys.extensionStage] as? String == PushExtensionStage.openedElicitation)
            return (identifier, try #require(banner))
        }
        let first = try deliver("card-round-0-delivery")
        let late = try PushPlaintextVectorCorpus.bytes("card-round-0-retraction.jcs")
        let lateBlob = try harness.seal(late)
        #expect(try harness.open(lateBlob) == late)
        let (identifier, banner) = try deliver("card-round-1-delivery")
        #expect(identifier == first.identifier)
        #expect((banner.userInfo[PushPayloadKeys.round] as? NSNumber)?.uint64Value == 1)
        let refused = AppPushOpening.open(lateBlob, sealingKeys: { [harness.phone] },
            senderComputers: { try harness.computers() }, marks: harness.marks)
        #expect(refused == .refused(PushExtensionStage.replay))
        let delivered = [DeliveredNotification(id: identifier, askID: nil, elicitationID: "el_reopened", round: 1,
                                               verifiedComputerID: harness.computerID)]
        let retraction = try #require(PushPayloadReader.retraction(inPlaintext: late))
        let lateScope = try #require(PushPlaintextVectorCorpus.notificationID(in: late))
        #expect(lateScope == identifier)
        #expect(NotificationReconcile.notificationIDs(clearedBy: retraction, delivered: delivered,
            round: try #require(PushPayloadReader.cardRound(inPlaintext: late)), computerID: harness.computerID,
            notificationID: lateScope).isEmpty)
        let current = try PushPlaintextVectorCorpus.bytes("card-round-1-retraction.jcs")
        #expect(try harness.open(harness.seal(current)) == current)
        let currentScope = try #require(PushPlaintextVectorCorpus.notificationID(in: current))
        #expect(NotificationReconcile.notificationIDs(clearedBy: retraction, delivered: delivered,
            round: try #require(PushPayloadReader.cardRound(inPlaintext: current)), computerID: harness.computerID,
            notificationID: currentScope) == [identifier])
    }

    @Test func unverifiedTextUsesMeasuredContentAndNeverTheCode() throws {
        var record = try RoundSamples.record("phone-reopened")
        let line = try #require(ElicitationUnverifiedLine.view(record))
        let size = CGSize(width: 320, height: 10_000)
        let first = line.sizeThatFits(size)
        #expect(first.height > 0)
        #expect(ElicitationUnverifiedLine.message == "The last approval couldn't be verified. Nothing was changed.")
        let expected = UIHostingController(rootView: Text("The last approval couldn't be verified. Nothing was changed.")
            .font(Font(AgentBoardRow.Font.meta.ui)).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading))
        #expect(abs(first.height - expected.sizeThatFits(in: size).height) < 0.5)
        record.unverified = .init(code: String(repeating: "private-error", count: 100), reportedAtMs: 20_000)
        let changed = try #require(ElicitationUnverifiedLine.view(record) as? UILabel)
        #expect(changed.sizeThatFits(size) == first)
        #expect(changed.text == ElicitationUnverifiedLine.message)
        record.unverified = nil
        #expect(ElicitationUnverifiedLine.view(record) == nil)
    }
}
