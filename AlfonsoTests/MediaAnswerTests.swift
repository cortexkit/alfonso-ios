import Foundation
import SubcFed
import Testing
@testable import Alfonso

/// A pending media card can change its deadline or its owner check without changing its id.
@MainActor @Suite(.serialized)
struct MediaAnswerTests {
    private typealias Samples = SpendingMediaCardTests

    @Test func expiryEndsTheFirstTapAndBlocksEitherChoice() async throws {
        let client = SpendingMediaConsentClient()
        let clock = ManualClock(10_000_000_000)
        let store = ElicitationStore(clients: [client], now: { Date(timeIntervalSince1970: Double(clock.now) / 1e9) })
        let card = try await Samples.pending(Samples.bytes(.defaultAsk, "list-reply"), client: client, store: store)
        let allow = try #require(card.option(id: "allow_once"))
        await store.tap(allow, on: card)
        try #require(store.isArmed(choiceID: allow.id, cardKey: card.id))
        clock.advance(seconds: 86_400)
        await store.tap(allow, on: card)
        #expect(store.armed == nil)
        await store.tap(try #require(card.option(id: "deny")), on: card)
        #expect(await client.answers.isEmpty)
    }

    @Test(arguments: ["allow_once", "deny", "unreadable-deny"])
    func aNewDeadlineVetoesAnAnswerBeforeDispatch(_ choice: String) async throws {
        let client = SpendingMediaConsentClient()
        let store = ElicitationStore(clients: [client], now: { Samples.filedAt })
        var wire = try Samples.served(.defaultAsk)
        if choice == "unreadable-deny" { wire["target"] = ["kind": "other", "label": "Other"] }
        let card = try await Samples.pending(Samples.listReply(wire), client: client, store: store)
        try #require(card.inputsUnreadable == (choice == "unreadable-deny"))
        let option = try #require(card.option(id: choice == "allow_once" ? choice : "deny"))
        if option.effect.isGrant { await store.tap(option, on: card) }
        await client.holdAnswers()
        let task = Task { await store.tap(option, on: card) }
        let held = await WatchTestSupport.eventually(seconds: 5) { await client.isHoldingAnswer }
        wire["expiresAtMs"] = 9_999
        let page = try Samples.listReply(wire)
        await client.enqueue(.consentListPending, page)
        let refreshed = await store.refresh()
        await client.release()
        await task.value
        try #require(held && refreshed)
        #expect(await client.vetoes == 1)
        #expect(await client.answers.isEmpty)
        #expect(store.failure?.text == "Nothing was sent. This request expired.")
    }

    @Test(arguments: ["elicitation_presence_required", "elicitation_card_changed"])
    func aNewRequirementDoesNotPretendAnOwnerCheckRan(_ code: String) async throws {
        let client = SpendingMediaConsentClient()
        let store = ElicitationStore(clients: [client], now: { Samples.filedAt })
        let card = try await Samples.pending(Samples.bytes(.defaultAsk, "list-reply"), client: client, store: store)
        let allow = try #require(card.option(id: "allow_once"))
        try #require(!card.requirePresence)
        var changed = try Samples.served(.defaultAsk)
        changed["requirePresence"] = true
        let refusal: [String: Any] = ["ok": false, "code": code, "elicitation": changed]
        await client.enqueue(.consentAnswer, try JSONSerialization.data(withJSONObject: ["result": refusal]))
        await store.tap(allow, on: card)
        await store.tap(allow, on: card)
        #expect(await client.answers.count == 1)
        #expect(store.localState(id: card.id) == .none)
        #expect(store.pending.first?.requirePresence == true)
        #expect(store.failure?.text == (code == "elicitation_presence_required"
            ? "Nothing was approved. This request now needs your confirmation."
            : "The request changed. Review it again."))
        await store.tap(allow, on: card)
        #expect(!store.isArmed(choiceID: allow.id, cardKey: card.id))
        #expect(await client.answers.count == 1)
    }

    private enum Delivery: CaseIterable, Sendable { case direct, lost, retained }

    private actor Host: ManagementClient {
        let delivery: Delivery
        let reply: Data
        let detail: Data
        private(set) var writes = 0
        private(set) var reads = 0

        init(_ delivery: Delivery, reply: Data, detail: Data) {
            self.delivery = delivery
            self.reply = reply
            self.detail = detail
        }

        func call(method: String, params: [String: any Sendable]) async throws -> Data {
            try #require(method == FedOperation.consentGet.rawValue)
            reads += 1
            return try FedManagementClient.decodeReply(body: detail, method: method)
        }

        func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
            try #require(method == FedOperation.consentAnswer.rawValue)
            writes += 1
            if delivery == .direct {
                return .init(body: try FedManagementClient.decodeReply(body: reply, method: method), effect: "direct")
            }
            throw ManagementTrackedCallError(effect: delivery == .retained ? "saved" : nil, underlying: FedFailure.disconnected)
        }

        func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
            try #require(effect == "saved" && method == FedOperation.consentAnswer.rawValue)
            return try FedManagementClient.decodeReply(body: reply, method: method)
        }
    }

    /// A price change normally gets another card id. Even a contradictory answer under
    /// the original id must not attribute another price to this phone's approval.
    @Test func theResultMustMatchTheReviewedPriceBeforeItCanBeOurs() async throws {
        let bytes = try Samples.bytes(.defaultAsk, "answer-reply")
        let object = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let result = try #require(object["result"] as? [String: Any])
        let submitted = try ElicitationRecord(wire: Samples.served(.defaultAsk))
        let option = try #require(submitted.option(id: "allow_once"))
        for changed in [true, false] {
            var returned = try #require(result["elicitation"] as? [String: Any])
            var scope = try #require(returned["scope"] as? [String: Any])
            var media = try #require(scope["media"] as? [String: Any])
            if changed { media["max_cost_nanos"] = 1_680_000_001 }
            scope["media"] = media
            returned["scope"] = scope
            let detail = try JSONSerialization.data(withJSONObject: ["result": returned])
            let reply = try JSONSerialization.data(withJSONObject: ["result": ["ok": true, "elicitation": returned]])
            for delivery in Delivery.allCases {
                let host = Host(delivery, reply: reply, detail: detail)
                let store = ElicitationStore(clients: [host], now: { Samples.filedAt })
                store.apply(page: .init(records: [submitted], unreadable: []))
                await store.tap(option, on: submitted)
                await store.tap(option, on: submitted)
                #expect(await host.writes == 1)
                #expect(await host.reads == (changed || delivery == .lost ? 1 : 0))
                #expect(store.localState(id: submitted.id) == (changed ? .alreadySettled : .answeredHere))
                #expect(store.pending.isEmpty)
            }
        }
    }
}
