import Foundation
import SubcChatAskSupport
import Testing
@testable import Alfonso

@MainActor
struct BoardLaterTests {
    private let nowMs: Int64 = 1_700_000_000_000
    private var now: Date { Date(timeIntervalSince1970: Double(nowMs) / 1_000) }
    private let dayMs: Int64 = 86_400_000

    @Test func timerSampleFoldsOnlyTheFarDatedLaneThroughTheProductionDecoder() throws {
        let state = try sample("board-wire-v3-timer-waits")
        let lanes = BoardLanePresentation.ordered(state.laneBlocks)
        #expect(BoardLanePresentation.unreadableCount(state.laneBlocks) == 0)
        #expect(lanes.count == 2)
        let dated = try #require(lanes.first { $0.id == "ln_55555555" })
        let current = try #require(lanes.first { $0.id == "ln_66666666" })
        let sampleNowMs = try #require(dated.items.first?.changedAtMs)
        #expect(sampleNowMs == nowMs)
        let sampleNow = Date(timeIntervalSince1970: Double(sampleNowMs) / 1_000)

        #expect(dated.items.map(\.etaSource) == ["wait", "wait", nil])
        #expect(dated.items.last?.state == "done")
        #expect(BoardLanePresentation.laterDate(dated, now: sampleNow)
            == Date(timeIntervalSince1970: 1_700_172_800))
        #expect(BoardLanePresentation.laterDate(current, now: sampleNow) == nil)
        #expect(current.items.map(\.etaSource) == ["wait", "manual"])
    }

    @Test func exactlyTwentyFourHoursStaysCurrentButOneMillisecondMoreFolds() throws {
        let boundary = lane([try item(etaMs: nowMs + dayMs)])
        let beyond = lane([try item(etaMs: nowMs + dayMs + 1)])
        #expect(BoardLanePresentation.laterDate(boundary, now: now) == nil)
        #expect(BoardLanePresentation.laterDate(beyond, now: now) != nil)
        #expect(BoardLanePresentation.laterDate(beyond, now: now.addingTimeInterval(0.001)) == nil)
    }

    @Test func pendingActiveAndUnknownOpenStatesNeverFold() throws {
        for state in ["pending", "active", "future-state"] {
            let mixed = lane([
                try item(etaMs: nowMs + dayMs * 2),
                try item(state: state, etaMs: nowMs + dayMs * 3),
            ])
            #expect(BoardLanePresentation.laterDate(mixed, now: now) == nil)
        }
    }

    @Test func onlyWaitSourcesWithAFarDateFold() throws {
        for source in ["manual", "unknown-source", "WAIT", "", nil] as [String?] {
            #expect(BoardLanePresentation.laterDate(
                lane([try item(source: source, etaMs: nowMs + dayMs * 2)]), now: now) == nil)
        }
        for eta in [nil, nowMs - 1, nowMs, nowMs + 3_600_000] as [Int64?] {
            #expect(BoardLanePresentation.laterDate(lane([try item(etaMs: eta)]), now: now) == nil)
        }
    }

    @Test func doneItemsDoNotCountAndALaneNeedsAnOpenItem() throws {
        let done = try item(state: "done", source: nil, etaMs: nowMs - dayMs)
        #expect(BoardLanePresentation.laterDate(lane([]), now: now) == nil)
        #expect(BoardLanePresentation.laterDate(lane([done]), now: now) == nil)
        #expect(BoardLanePresentation.laterDate(lane([
            done, try item(etaMs: nowMs + dayMs * 2),
        ]), now: now) == Date(timeIntervalSince1970: 1_700_172_800))
    }

    /// An open question gives its item a date, too: the day by which it needs
    /// an answer. However far off that is, the person can answer it now.
    @Test func aQuestionForThePersonStaysInSightUntilItIsAnsweredOrParked() throws {
        func waiting(on wait: [String: Any]) throws -> BoardLaneBlock {
            lane([try item(etaMs: nowMs + dayMs * 3), try item(etaMs: nowMs + dayMs * 4, wait: wait)])
        }
        let question: [String: Any] = ["on": "user", "ref": "ask:ask_1", "refState": "pending", "sinceMs": nowMs]
        let asked = try waiting(on: question)
        #expect(BoardLanePresentation.laterDate(asked, now: now) == nil)
        #expect(BoardLanePresentation.laterDate(asked, now: now, parked: ["ask_2"]) == nil)
        #expect(BoardLanePresentation.laterDate(asked, now: now, parked: ["ask_1"]) != nil)
        let answered = try waiting(on: question.merging(["refState": "terminal"]) { $1 })
        #expect(BoardLanePresentation.laterDate(answered, now: now) != nil)
        let chain = try waiting(on: ["on": "agent_peer", "ref": "item:agent_peer/it_1", "refState": "pending", "sinceMs": nowMs,
                                     "root": ["kind": "ask", "ref": "ask:ask_1", "sinceMs": nowMs,
                                              "ask": ["id": "ask_1", "question": "Ready?", "askedAtMs": nowMs]]])
        #expect(BoardLanePresentation.laterDate(chain, now: now) == nil)
        #expect(BoardLanePresentation.laterDate(chain, now: now, parked: ["ask_1"]) != nil)
        let unnamed = try waiting(on: ["on": "user", "sinceMs": nowMs])
        #expect(BoardLanePresentation.laterDate(unnamed, now: now, parked: ["ask_1"]) == nil)
    }

    @Test func nextDateIsTheEarliestOpenItemRegardlessOfItemOrder() throws {
        let mixed = lane([
            try item(etaMs: nowMs + dayMs * 4),
            try item(state: "done", etaMs: nowMs - dayMs),
            try item(etaMs: nowMs + dayMs * 2),
            try item(etaMs: nowMs + dayMs * 3),
        ])
        #expect(BoardLanePresentation.laterDate(mixed, now: now)
            == Date(timeIntervalSince1970: 1_700_172_800))
    }

    @Test func dateLabelsUseDayMonthAndOnlyAddADifferentYear() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let locale = Locale(identifier: "en_GB")
        #expect(BoardLanePresentation.laterDateLabel(
            Date(timeIntervalSince1970: 1_700_172_800), now: now, calendar: calendar, locale: locale) == "16 Nov")
        #expect(BoardLanePresentation.laterDateLabel(
            Date(timeIntervalSince1970: 1_735_689_600), now: now, calendar: calendar, locale: locale) == "1 Jan 2025")
    }

    @Test func ownItemChainSampleStillDecodesThroughTheProductionDecoder() throws {
        let state = try sample("board-wire-v3-own-item-chain")
        #expect(BoardLanePresentation.unreadableCount(state.laneBlocks) == 0)
        let lanes = BoardLanePresentation.ordered(state.laneBlocks)
        #expect(lanes.count == 1)
        let chain = try #require(lanes.first)
        #expect(chain.items.map(\.id) == ["6c0736b1", "4d270ff0", "534f5bc4"])
        #expect(chain.items.map(\.etaSource) == ["wait", "wait", "manual"])
        #expect(chain.items.allSatisfy { $0.wait?.ref == "peer:agent_chain_peer" })
        #expect(BoardLanePresentation.laterDate(chain, now: now) == nil)
    }

    private func sample(_ name: String) throws -> BoardStatePresentation {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/board-wire-v3-dated-waits-v1/\(name).json")
        let root = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let envelope: [String: Any] = [
            "roomId": "rm_fixture", "sessionId": "ses_fixture", "vocabulary": "board.v1",
            "servedSeq": 1, "lanes": ["status"], "blocks": [],
            "laneBlocks": try #require(root["laneBlocks"]),
        ]
        return try BoardStateDecoding.presentation(
            from: JSONSerialization.data(withJSONObject: JSONKeyNormalizer.camelize(envelope)))
    }

    private func lane(_ items: [BoardLaneItem]) -> BoardLaneBlock {
        BoardLaneBlock(id: "lane", title: "Dated events", status: "Waiting", updatedAtMs: nowMs, items: items)
    }

    private func item(
        state: String = "blocked", source: String? = "wait", etaMs: Int64?, wait: [String: Any]? = nil
    ) throws -> BoardLaneItem {
        var object: [String: Any] = ["id": UUID().uuidString, "text": "Event", "state": state]
        if let source { object["etaSource"] = source }
        if let etaMs { object["etaMs"] = etaMs }
        if let wait { object["wait"] = wait }
        return try JSONDecoder().decode(BoardLaneItem.self, from: JSONSerialization.data(withJSONObject: object))
    }
}
