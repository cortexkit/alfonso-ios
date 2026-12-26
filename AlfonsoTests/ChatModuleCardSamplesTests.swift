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
        let (store, card, _) = try await opened(check: ConsentAuthenticatorStub(approve: false))
        let view = ElicitationCardView(store: store, record: card, factsExpanded: true, computerNames: ["studio"])
        view.refreshContent()
        view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        view.layoutIfNeeded()
        let texts = UIKitComparison.visibleTexts(in: view)
        for text in ["Allow \"key-guard\" in your chats?", card.prompt, "key-guard isn't used in any chat.", "Don't allow",
                     "Can stop a tool call before it runs (only bash)", "/Users/zoe/modules/key-guard/bin/key-guard"] {
            #expect(texts.contains(text), "missing \(text)")
        }
        #expect(!texts.contains { $0.contains("Expire") })
    }

    private func opened(check: ConsentAuthenticatorStub) async throws
        -> (store: ElicitationStore, card: ElicitationRecord, computer: ServedCardComputer) {
        let computer = ServedCardComputer(list: try Self.bytes("phone-approval-phone-list-reply"))
        let store = ElicitationStore(clients: [computer], consentAuthenticator: check)
        await store.refresh()
        return (store, try #require(store.pending.first), computer)
    }

    /// The recorded answer names no card features. The phone adds its own.
    private func expectSent(_ answer: [String: any Sendable]?, as file: String) throws {
        var sent = try #require(answer)
        #expect(sent.removeValue(forKey: ElicitationWireKeys.paramClientFeatures) as? [String] == CingulateClientFeatures.declared)
        let recorded = try #require(try Self.samples.object(file)["params"] as? Samples.Object)
        #expect(sameJSON(sent, recorded), "\(file)")
    }

    @Test func withoutTheCheckNothingIsSent() async throws {
        let check = ConsentAuthenticatorStub(approve: false)
        let (store, card, computer) = try await opened(check: check)
        await store.tap(try #require(card.option(id: "allow")), on: card)
        #expect(await check.attempts == 1)
        #expect(await computer.answers.isEmpty)
        #expect(store.pending == [card] && store.canAnswer(card))
    }

    /// Approvals refuses an allow whose check it can't see and keeps the card
    /// open, so the person can try again.
    @Test func aRefusedAllowLeavesTheCardOpenForTheNextOne() async throws {
        let (store, card, computer) = try await opened(check: ConsentAuthenticatorStub(approve: true))
        let allow = try #require(card.option(id: "allow"))
        await computer.serve(answer: try Self.bytes("phone-approval-phone-answer-without-check-reply"))
        await store.tap(allow, on: card)
        #expect(store.pending == [card] && store.canAnswer(card) && store.localState(id: card.id) == .none)
        #expect(store.failure?.text == ElicitationFailure.presenceRequiredLine)

        await computer.serve(answer: try Self.bytes("phone-approval-phone-answer-reply"))
        await store.tap(allow, on: card)
        #expect(await computer.answers.count == 2)
        try expectSent(await computer.answers.last, as: "phone-approval-phone-answer-request")
        #expect(store.pending.isEmpty && store.localState(id: card.id) == .answeredHere)
        let settled = try #require(store.records[card.id])
        #expect(ElicitationCardPresentation.outcomeLine(settled, local: .answeredHere) == "You chose: Allow")
    }

    @Test func theNoGoesOutWithoutACheck() async throws {
        let check = ConsentAuthenticatorStub(approve: false)
        let (store, card, computer) = try await opened(check: check)
        await computer.serve(answer: try Self.bytes("decline-phone-answer-reply"))
        await store.tap(try #require(card.option(id: "deny")), on: card)
        #expect(await check.attempts == 0)
        try expectSent(await computer.answers.first, as: "decline-phone-answer-request")
        let settled = try #require(store.records[card.id])
        #expect(ElicitationCardPresentation.outcomeLine(settled, local: store.localState(id: card.id)) == "You chose: Don't allow")
        #expect(store.pending.isEmpty)
    }

    /// The module changed what it asks for: a new card takes the old one's
    /// place. These cards don't name the older one, only the list drops it.
    @Test func aChangedQuestionReplacesTheCard() async throws {
        let (store, card, computer) = try await opened(check: ConsentAuthenticatorStub(approve: false))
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
        let (store, card, computer) = try await opened(check: ConsentAuthenticatorStub(approve: false))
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
