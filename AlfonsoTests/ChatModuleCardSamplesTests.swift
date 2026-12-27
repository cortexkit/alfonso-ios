import Foundation
import Testing
import UIKit
@testable import Alfonso

/// What Approvals recorded for the card that asks whether a module the person
/// installed may work in their chats.
@MainActor @Suite(.serialized)
struct ChatModuleCardSamplesTests {
    private typealias Samples = ServedSampleFolder
    private static let samples = Samples(name: "consent-requester-prefrontal-v1",
                                         manifest: "11bd697a3ddc209f55cd27ef87f78d8b9ca7803cef7d1ea89a36507a3cbad14d")

    @Test func theSamplesAreTheRecordedOnes() throws { try Self.samples.checkManifest() }

    private static func bytes(_ file: String) throws -> Data { try Samples.bytes(samples.object(file)) }

    @Test func everyReadShowsTheSameCard() throws {
        let card = try Samples.card(get: Self.samples.object("phone-approval-phone-get-reply"))
        #expect(try Samples.cards(list: Self.samples.object("phone-approval-phone-list-reply")) == [card])
        for file in ["phone-approval-paired-get-reply", "phone-approval-desktop-get-reply", "paired-approval-paired-get-reply",
                     "desktop-approval-desktop-get-reply", "replace-phone-get-before-reply"] {
            #expect(try Samples.card(get: Self.samples.object(file)) == card, "\(file)")
        }
        // The requester has two spellings of its id. The phone shows neither.
        #expect(try Samples.card(get: Self.samples.object("core-alias-phone-get-reply")) == card)

        #expect(card.isPending && card.expiresAtMs == nil && card.subject.headAgentID == nil)
        let allow = try #require(card.option(id: "allow")), refuse = try #require(card.option(id: "deny"))
        #expect(allow.effect.isGrant && card.requiresPresence(for: allow))
        #expect(refuse.effect.isDecline && !card.requiresPresence(for: refuse) && card.defaultOption == refuse)
        #expect(AskAsker.resolve(card, in: AgentCreatureDirectory()).title == "Agent Coordination asks")
    }

    @Test func thePageShowsTheQuestionTheFactsAndBothAnswers() async throws {
        let (_, card, _) = try await opened()
        let phone = try ApprovalPageTests.Phone(card, factsExpanded: true)
        let view = try #require(phone.view)
        view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        view.layoutIfNeeded()
        let texts = UIKitComparison.visibleTexts(in: view)
        for text in ["Allow \"key-guard\" in your chats?", card.prompt, "key-guard isn't used in any chat.", "Don't allow",
                     "Can stop a tool call before it runs (only bash)", "/Users/zoe/modules/key-guard/bin/key-guard"] {
            #expect(texts.contains(text), "missing \(text)")
        }
        #expect(!texts.contains { $0.contains("Expire") })
    }

    private func opened() async throws
        -> (store: ElicitationStore, card: ElicitationRecord, computer: ServedCardComputer) {
        let computer = ServedCardComputer(list: try Self.bytes("phone-approval-phone-list-reply"))
        await computer.serve(card: try Self.bytes("phone-approval-phone-get-reply"))
        let store = ElicitationStore(clients: [computer], now: { Date(timeIntervalSince1970: 11) })
        await store.refresh()
        return (store, try #require(store.pending.first), computer)
    }

    /// The recorded answer names no card features. The phone adds its own.
    private func expectSent(_ answer: [String: any Sendable]?, as file: String) throws {
        var sent = try #require(answer)
        #expect((sent.removeValue(forKey: ElicitationWireKeys.paramClientFeatures) as? [String])?.contains(ElicitationWireKeys.featureServedTime) == true)
        let recorded = try #require(try Self.samples.object(file)["params"] as? Samples.Object)
        #expect(sameJSON(sent, recorded), "\(file)")
    }

    @Test func withoutTheCheckNothingIsSent() async throws {
        let (store, card, computer) = try await opened()
        let phone = try ApprovalPageTests.Phone(card)
        phone.advance(1_000)
        try phone.tap("allow")
        guard case let .check(number, _)? = phone.asked.last else { Issue.record("No owner check"); return }
        phone.tell(.checked(number: number, end: .cancelled, at: phone.now.steady))
        #expect(!phone.asked.contains { if case .answer = $0 { true } else { false } })
        #expect(await computer.answers.isEmpty)
        #expect(store.pending == [card] && store.canAnswer(card))
    }

    /// Approvals refuses an allow whose check it can't see and keeps the card
    /// open, so the person can try again.
    @Test func aRefusedAllowLeavesTheCardOpenForTheNextOne() async throws {
        let (_, card, computer) = try await opened()
        let phone = try ApprovalPageTests.Phone(card)
        for reply in ["phone-approval-phone-answer-without-check-reply", "phone-approval-phone-answer-reply"] {
            await computer.serve(answer: try Self.bytes(reply))
            try phone.press("allow")
            guard case let .check(number, _)? = phone.asked.last else { Issue.record("No owner check"); return }
            phone.tell(.checked(number: number, end: .verified, at: phone.now.steady))
            guard case let .answer(answer, call, _, _, _)? = phone.asked.last else { Issue.record("The check did not send the approval"); return }
            let now = phone.now
            let adapter = ApprovalCalls(client: { _ in computer }, clock: { _ in nil }, now: { now }, clockAhead: { 0 })
            phone.tell(.answered(number: answer, end: await adapter.answer(call, mayLeave: { true })))
            if reply.contains("without-check") {
                // This call already carried a successful check, so the refusal is about the phone rather than the person.
                guard case .phoneNotAccepted? = phone.page?.line else { Issue.record("The refusal did not explain why it rejected the checked phone"); return }
                guard case .open? = phone.page?.state else { Issue.record("The refusal closed the approval"); return }
            }
        }
        #expect(await computer.answers.count == 2)
        try expectSent(await computer.answers.last, as: "phone-approval-phone-answer-request")
        guard case let .settled(receipt)? = phone.page?.state,
              case let .allowed(option) = receipt.how else { Issue.record("No settled approval"); return }
        #expect(receipt.by == .thisPhone && option?.text == "Allow")
    }

    @Test func theNoGoesOutWithoutACheck() async throws {
        let (store, card, computer) = try await opened()
        await computer.serve(answer: try Self.bytes("decline-phone-answer-reply"))
        let approval = OpenApprovalForTest(card, in: store)
        defer { approval.close() }
        approval.tap("deny", on: try await approval.ready())
        try #require(await WatchTestSupport.eventually { store.pending.isEmpty })
        try expectSent(await computer.answers.first, as: "decline-phone-answer-request")
        guard case let .settled(receipt)? = store.desk.showing.page?.state,
              case let .declined(option) = receipt.how else { Issue.record("No settled decline"); return }
        #expect(option?.text == "Don't allow")
    }

    /// The module changed what it asks for: a new card takes the old one's
    /// place. These cards don't name the older one, only the list drops it.
    @Test func aChangedQuestionReplacesTheCard() async throws {
        let (store, card, computer) = try await opened()
        await computer.serve(list: try Self.bytes("replace-phone-list-reply"))
        await store.refresh()
        let newer = try #require(store.pending.first)
        #expect(store.pending.count == 1 && newer.elicitationID == "el_2" && newer.replaces.isEmpty)
        #expect(newer.facts.contains(.init(label: "Tool calls", value: "Can stop a tool call before it runs (all tools)")))
        #expect(store.isSettledElsewhere(card.id) && !store.canAnswer(card))
    }

    /// Only the requester's read of a withdrawn card is recorded. Its two
    /// changed members are put on the phone's recorded read of the same card.
    @Test func aWithdrawnCardLeavesTheListAndItsPageSaysSo() async throws {
        let (store, card, computer) = try await opened()
        let ended = try Self.samples.object("withdraw-requester-get-reply", ["result"])
        var read = try Self.samples.object("phone-approval-phone-get-reply", ["result"])
        read["state"] = try #require(ended["state"])
        read["answeredAtMs"] = try #require(ended["answered_at_ms"])
        await computer.serve(card: try Samples.bytes(["result": read]))
        let withdrawn = try #require(await store.loadRecord(id: card.id))
        #expect(ElicitationCardPresentation.outcomeLine(withdrawn, local: store.localState(id: card.id)) == "Withdrawn before you answered")
        #expect(store.pending.isEmpty && !store.canAnswer(card))
    }
}
