import Foundation
import Testing
import UIKit
@testable import Alfonso
@testable import AlfonsoTestSupport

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

    @Test func everyReadShowsTheSameOpenCardWithoutAnEnd() throws {
        for (member, round) in [("operator_reads", UInt64(0)), ("operator_reads_asked_again", 1)] {
            let cards = try Self.reads(member)
            let card = try #require(cards.first)
            #expect(cards.allSatisfy { $0 == card }, "\(member)")
            #expect(card.isPending && card.expiresAtMs == nil && card.round == round && card.replaces.isEmpty)
            #expect(card.unverified == (round == 0 ? nil : .init(code: "time", reportedAtMs: 259_210_000)))
            #expect(card.isConfigPlan && card.served != nil)
        }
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
        #expect(store.pending == [try #require(cards.last)])
    }
}
