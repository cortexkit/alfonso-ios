import Foundation
import Testing
import UIKit
@testable import Alfonso

/// What Approvals recorded for settings cards that have no end: one that is
/// answered three days later and asked again, and one that gives way to a newer
/// card twice.
@MainActor @Suite(.serialized)
struct ConfigPlanWaitingSamplesTests {
    private typealias Samples = ServedSampleFolder
    private static let samples = Samples(name: "config-plan-waiting-v1",
                                         manifest: "7dd9cddfa153e37155090576b6ee5f5106e676dc86dc2dc5155b01336cb031b1")

    @Test func theSamplesAreTheRecordedOnes() throws { try Self.samples.checkManifest() }

    /// The card in each of the nine recorded reads: list, detail and watch, on
    /// the phone, a paired computer and the computer itself.
    private static func reads(_ member: String) throws -> [ElicitationRecord] {
        let reads = try #require(try samples.object("waiting-card")[member] as? [Samples.Object])
        #expect(reads.count == 9)
        return try reads.map { read in
            if let item = read["item"] as? Samples.Object { return try Samples.card(watch: item) }
            let reply = try #require(read["reply"] as? Samples.Object)
            if read["method"] as? String == FedOperation.consentGet.rawValue { return try Samples.card(get: reply) }
            let cards = try Samples.cards(list: reply)
            #expect(cards.count == 1)
            return try #require(cards.first)
        }
    }

    /// The bytes of the phone's own recorded read by `method`.
    private static func phone(_ member: String, _ method: FedOperation) throws -> Data {
        let reads = try #require(try samples.object("waiting-card")[member] as? [Samples.Object])
        let read = try #require(reads.first { $0["route"] as? String == "phone" && $0["method"] as? String == method.rawValue })
        return try Samples.bytes(try #require(read["reply"]))
    }

    @Test func everyReadShowsTheSameOpenCardWithoutAnEnd() throws {
        for (member, round) in [("operator_reads", UInt64(0)), ("operator_reads_asked_again", 1)] {
            let cards = try Self.reads(member)
            let card = try #require(cards.first)
            #expect(cards.allSatisfy { $0 == card }, "\(member)")
            #expect(card.isPending && card.expiresAtMs == nil && card.round == round && card.replaces.isEmpty)
            #expect(card.unverified == (round == 0 ? nil : .init(code: "time", reportedAtMs: 259_210_000)))
            #expect(try ConfigPlanCard.isFullyShown(#require(card.configPlan)))
        }
    }

    private func texts(_ record: ElicitationRecord, _ store: ElicitationStore) -> [String] {
        let view = ConfigPlanCardView(store: store, record: record, computerName: "studio", clock: { store.time(on: 0) })
        view.refreshContent()
        view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        view.layoutIfNeeded()
        return UIKitComparison.visibleTexts(in: view)
    }

    /// The card was filed at ten seconds after 1970 on the recording's clock.
    @Test func theCardIsApprovedThreeDaysLaterAndAgainWhenItIsAskedAgain() async throws {
        let harness = try await ConfigPlanCardTests.harness()
        let (client, store) = (harness.client, harness.store)
        harness.clock.date = Date(timeIntervalSince1970: 259_210)
        await client.script(.consentListPending, .body(try Self.phone("operator_reads", .consentListPending)))
        await store.refresh()
        let card = try #require(store.pending.first)
        let model = store.configPlanModel(for: card)
        #expect(!store.configPlanExpired(card) && ConfigPlanCard.status(card, store: store) == nil)
        #expect(model.offersApprove(card, store: store) && model.offersDecline)
        #expect(!texts(card, store).contains { $0.contains("Expire") })

        for _ in 0..<2 { await client.script(.consentGet, .body(try Self.phone("operator_reads", .consentGet))) }
        let recorded = try Self.samples.object("waiting-card", ["answer"])
        await client.script(.consentAnswer, .body(try Samples.bytes(try #require(recorded["reply"]))))
        await model.approve(card, store: store)
        #expect(harness.maker.signatures == 1 && model.notice == nil)
        let sent = try #require(await client.calls(.consentAnswer).first)
        let params = try #require(recorded["params"] as? Samples.Object)
        #expect(Set(sent.keys) == Set(params.keys))
        for key in ["elicitationId", "choiceId", "expectedRound"] { #expect(sameJSON(sent[key]!, params[key]!), "\(key)") }
        #expect(store.localState(id: card.id) == .answeredHere && store.pending.isEmpty)
        #expect(ConfigPlanCard.status(card, store: store) == ConfigPlanCard.approved)

        // The requester couldn't verify the answer, so the card asks again.
        // That one has no end either.
        harness.clock.date = Date(timeIntervalSince1970: 2 * 259_210)
        await client.script(.consentListPending, .body(try Self.phone("operator_reads_asked_again", .consentListPending)))
        await store.refresh()
        let again = try #require(store.pending.first)
        #expect(again.id == card.id && again.round == 1 && store.localState(id: again.id) == .none)
        #expect(!store.configPlanExpired(again) && ConfigPlanCard.status(again, store: store) == nil)
        #expect(store.configPlanModel(for: again).offersApprove(again, store: store))
        #expect(texts(again, store).contains(ElicitationUnverifiedLine.message))
    }

    /// Core can end such a card without an answer, for example for a newer one. Nobody has said no then.
    @Test func aWaitingCardThatEndedUnansweredSaysThatTheChangesStillWait() async throws {
        let harness = try await ConfigPlanCardTests.harness()
        await harness.client.script(.consentListPending, .body(try Self.phone("operator_reads", .consentListPending)))
        await harness.store.refresh()
        let card = try #require(harness.store.pending.first)
        var ended = try Samples.parsed(try Self.phone("operator_reads", .consentGet))
        var result = try #require(ended["result"] as? Samples.Object)
        result["state"] = "expired"
        ended["result"] = result
        await harness.client.script(.consentGet, .body(try Samples.bytes(ended)))
        let record = try #require(await harness.store.loadRecord(id: card.id))
        #expect(record.state == "expired" && ConfigPlanCard.status(record, store: harness.store) == ConfigPlanCard.endedUnanswered)
        #expect(texts(record, harness.store).contains(ConfigPlanCard.endedUnanswered))
    }

    @Test func onlyTheNewestCardIsListedAndTheOlderPageSaysItWasWithdrawn() async throws {
        let items = try #require(try Self.samples.object("replaced-card", ["open_page"])["items"] as? [Samples.Object])
        let cards = try items.map { try Samples.card(watch: $0) }
        #expect(cards.map(\.elicitationID) == ["el_1", "el_1", "el_2", "el_2", "el_3"])
        #expect(cards.map(\.state) == ["pending", "withdrawn", "pending", "withdrawn", "pending"])
        #expect(cards.map(\.replaces) == [[], [], ["el_1"], ["el_1"], ["el_2", "el_1"]])
        let listNow = try Self.samples.object("replaced-card", ["list_now", "reply"])
        #expect(try Samples.cards(list: listNow) == [try #require(cards.last)])

        // The recording holds no list from before the changes, nor the detail
        // read of the newest card, so both are built from the watch's cards.
        func reply(_ result: Any) throws -> Data { try Samples.bytes(["result": result]) }
        let before = try reply(["records": [try #require(items[0]["card"])], "revision": "before"])
        let computer = ServedCardComputer(list: before)
        let store = ElicitationStore(clients: [computer])
        await store.refresh()
        let first = try #require(store.pending.first)
        #expect(first.elicitationID == "el_1" && store.canAnswer(first))

        // A notification opens the newest card before any new list arrives.
        await computer.serve(card: try reply(try #require(items[4]["card"])))
        await store.loadRecord(id: ElicitationRecord.key("el_3", computer: 0))
        #expect(store.pending == [try #require(cards.last)])
        #expect(!store.canAnswer(first))
        await computer.serve(list: try Samples.bytes(listNow))
        await store.refresh()
        #expect(store.pending == [try #require(cards.last)])

        // The page that still shows the first card reads it again.
        await computer.serve(card: try Samples.bytes(try Self.samples.object("replaced-card", ["first_card_now", "reply"])))
        let ended = try #require(await store.loadRecord(id: first.id))
        #expect(ended == cards[1])
        let texts = texts(ended, store)
        #expect(texts.contains(ConfigPlanCard.withdrawn) && !texts.contains("Decline"))
        #expect(store.pending == [try #require(cards.last)])
    }
}
