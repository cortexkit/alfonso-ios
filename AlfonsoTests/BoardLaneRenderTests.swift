import Foundation
import Testing
import SubcChatAskSupport
@testable import Alfonso

/// What a reader sees of a board's thread lanes.
///
/// The lanes are where an agent keeps its open threads, so the two things that
/// must hold are that a lane blocked on the reader surfaces above busier lanes,
/// and that nothing here re-derives what the module decorated.
@Suite struct BoardLaneRenderTests {

    @Test func lanesWaitingOnTheReaderComeFirstThenMostRecent() {
        let entries: [BoardLaneEntry] = [
            .lane(lane(id: "ln_busy", title: "busy", updated: 9_000, items: [item(state: "active")])),
            .lane(lane(id: "ln_old_user", title: "old", updated: 1_000, items: [
                item(state: "blocked", wait: wait(on: "user")),
            ])),
            .lane(lane(id: "ln_recent", title: "recent", updated: 9_500, items: [item(state: "done")])),
            .lane(lane(id: "ln_ci", title: "ci", updated: 9_900, items: [
                item(state: "blocked", wait: wait(on: "ci")),
            ])),
        ]

        let order = BoardLanePresentation.ordered(entries).map(\.id)

        #expect(order == ["ln_old_user", "ln_ci", "ln_recent", "ln_busy"], """
            a lane the reader can act on must outrank newer lanes: got \(order)
            """)
    }

    /// An opaque entry is a thread this build cannot read. It is counted so the
    /// screen can say so, and never silently dropped.
    @Test func unreadableLanesAreCountedRatherThanDropped() {
        let entries: [BoardLaneEntry] = [
            .lane(lane(id: "ln_ok", title: "ok", updated: 1, items: [])),
            .opaque(id: "ln_bad"),
            .opaque(id: nil),
        ]

        #expect(BoardLanePresentation.ordered(entries).map(\.id) == ["ln_ok"])
        #expect(BoardLanePresentation.unreadableCount(entries) == 2)
    }

    /// A state this build does not know must not be drawn as one it does. The
    /// failure that matters is showing unfinished work as finished.
    @Test func anUnknownItemStateIsNotMappedOntoAKnownOne() {
        #expect(BoardLanePresentation.state(of: item(state: "quarantined")) == nil)
        #expect(BoardLanePresentation.state(of: item(state: "done")) == .done)
    }

    /// A wait has ended when the board module says what it waits on finished,
    /// or calls it rotten; a wait on something still open has not.
    @Test func theModulesVerdictEndsAWait() {
        var open = wait(on: "user")
        open.ref = "ask:ask_0123abcd"
        open.refState = "pending"
        #expect(!BoardLanePresentation.waitHasEnded(open))

        var finished = open
        finished.refState = "terminal"
        #expect(BoardLanePresentation.waitHasEnded(finished))

        var rotten = open
        rotten.rotten = true
        #expect(BoardLanePresentation.waitHasEnded(rotten))

        // A wait without a reference names nothing the board could report as
        // finished, so it hasn't ended.
        #expect(!BoardLanePresentation.waitHasEnded(wait(on: "user")))
    }

    /// An ask the reader already answered no longer waits on them: the item
    /// doesn't count as theirs, and its lane doesn't lead.
    @Test func anEndedWaitOnTheReaderNoLongerLeads() {
        var answered = wait(on: "user")
        answered.ref = "ask:ask_0123abcd"
        answered.refState = "terminal"
        let entries: [BoardLaneEntry] = [
            .lane(lane(id: "ln_answered", title: "answered", updated: 1_000, items: [
                item(state: "blocked", wait: answered),
            ])),
            .lane(lane(id: "ln_recent", title: "recent", updated: 9_000, items: [item(state: "active")])),
        ]
        #expect(!BoardLanePresentation.waitsOnReader(item(state: "blocked", wait: answered)))
        #expect(BoardLanePresentation.ordered(entries).map(\.id) == ["ln_recent", "ln_answered"])
    }

    /// Only an `ask:` reference names an ask.
    @Test func onlyAskReferencesNameAnAsk() {
        var w = wait(on: "user")
        w.ref = "ask:ask_0123abcd"
        #expect(BoardLanePresentation.askReference(w) == "ask_0123abcd")
        w.ref = "work:wi_0123abcd"
        #expect(BoardLanePresentation.askReference(w) == nil)
        w.ref = "ask:"
        #expect(BoardLanePresentation.askReference(w) == nil)
        w.ref = nil
        #expect(BoardLanePresentation.askReference(w) == nil)
    }

    @Test func futureETAAndFreshnessUseCompactRelativeLabels() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let item = try itemWithDetails(
            etaMs: Int64((now.timeIntervalSince1970 + 2 * 3_600) * 1_000),
            changedAtMs: Int64((now.timeIntervalSince1970 - 3 * 3_600) * 1_000))

        let details = BoardLanePresentation.details(for: item, now: now)

        #expect(details.eta?.text == "due in 2h")
        #expect(details.eta?.tone == .muted)
        #expect(details.freshness == "updated 3h ago")
    }

    @Test func aPastETAIsOverdueAndWarning() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let boundaryPast = try itemWithDetails(
            etaMs: Int64(now.timeIntervalSince1970 * 1_000) - 1)
        let fortyMinutesPast = try itemWithDetails(
            etaMs: Int64((now.timeIntervalSince1970 - 40 * 60) * 1_000))

        let boundaryETA = BoardLanePresentation.details(for: boundaryPast, now: now).eta
        let overdueETA = BoardLanePresentation.details(for: fortyMinutesPast, now: now).eta

        #expect(boundaryETA?.text == "overdue 1m")
        #expect(boundaryETA?.tone == .warning)
        #expect(overdueETA?.text == "overdue 40m")
        #expect(overdueETA?.tone == .warning)
    }

    @Test func etaAtTheBoundaryIsDueUntilItsTimePasses() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let justDue = try itemWithDetails(etaMs: Int64(now.timeIntervalSince1970 * 1_000))
        let justFuture = try itemWithDetails(
            etaMs: Int64(now.timeIntervalSince1970 * 1_000) + 1)

        #expect(BoardLanePresentation.details(for: justDue, now: now).eta?.text == "due now")
        #expect(BoardLanePresentation.details(for: justFuture, now: now).eta?.text == "due in 1m")
    }

    @Test func doneItemsHideFreshnessAndETA() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let item = try itemWithDetails(
            state: "done",
            etaMs: Int64((now.timeIntervalSince1970 - 60) * 1_000),
            changedAtMs: Int64((now.timeIntervalSince1970 - 3 * 3_600) * 1_000))

        let details = BoardLanePresentation.details(for: item, now: now)

        #expect(details.eta == nil)
        #expect(details.freshness == nil)
    }

    @Test func followUpIsReturnedVerbatimForAnyItemState() throws {
        let followUp = "  Keep the exact wording, punctuation, and line breaks.\nThen check again.  "
        let item = try itemWithDetails(state: "blocked", followUp: followUp)

        #expect(BoardLanePresentation.details(for: item, now: Date(timeIntervalSince1970: 1_700_000_000))
            .followUp == followUp)
    }

    @Test func absentItemDetailsStayAbsent() throws {
        let item = try itemWithDetails()

        let details = BoardLanePresentation.details(for: item, now: Date(timeIntervalSince1970: 1_700_000_000))

        #expect(details.eta == nil)
        #expect(details.freshness == nil)
        #expect(details.followUp == nil)
        #expect(!details.hasCaption)
    }

    /// The pinned producer fixture decodes into lanes this screen can draw:
    /// the wire shape and the renderer are checked against the same bytes.
    @Test func theProducerFixtureRendersAsThreeLanesAndOneUnreadable() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/board-wire-v3.json")
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
        let root = try #require(json as? [String: Any])
        let laneValues = try #require(root["laneBlocks"])
        let entries = try JSONDecoder().decode(
            [BoardLaneEntry].self,
            from: JSONSerialization.data(withJSONObject: laneValues))

        // The release lane's wait on the user names an ask that has finished,
        // so no lane still waits on the user, and the lanes are ordered by
        // their last update, newest first.
        let lanes = BoardLanePresentation.ordered(entries)
        #expect(lanes.map(\.title) == ["release", "delegations", "wire edges"], "\(lanes.map(\.title))")
        #expect(!lanes.contains { BoardLanePresentation.waitsOnReader($0) })
        #expect(BoardLanePresentation.unreadableCount(entries) == 1)

        let blocked = try #require(lanes.first?.items.first { $0.wait?.on == BoardLanePresentation.waitOnUser })
        let wait = try #require(blocked.wait)
        #expect(BoardLanePresentation.waitHasEnded(wait))
        // Read at the lane's own update time, a little under three hours after
        // the ask finished.
        let readAt = Date(timeIntervalSince1970: 1_700_000_400)
        #expect(AgentPagePresentation.meta(for: blocked, now: readAt)
            == .waitEnded(label: "No longer waiting on you", ago: "2h"))
    }

    // MARK: Fixtures

    private func lane(
        id: String, title: String, updated: Int64, items: [BoardLaneItem],
        attached: [BoardLaneAttachment]? = nil
    ) -> BoardLaneBlock {
        BoardLaneBlock(
            id: id, title: title, status: "status", updatedAtMs: updated,
            items: items, attached: attached)
    }

    private func item(state: String, wait: BoardLaneWait? = nil) -> BoardLaneItem {
        BoardLaneItem(id: UUID().uuidString, text: "item", state: state, wait: wait)
    }

    private func itemWithDetails(
        state: String = "active", etaMs: Int64? = nil,
        changedAtMs: Int64? = nil, followUp: String? = nil
    ) throws -> BoardLaneItem {
        var object: [String: Any] = ["id": "item", "text": "item", "state": state]
        if let etaMs { object["etaMs"] = etaMs }
        if let changedAtMs { object["changedAtMs"] = changedAtMs }
        if let followUp { object["followUp"] = followUp }
        let data = try JSONSerialization.data(withJSONObject: object)
        return try JSONDecoder().decode(BoardLaneItem.self, from: data)
    }

    private func wait(on: String) -> BoardLaneWait {
        BoardLaneWait(on: on, sinceMs: Int64(Date().timeIntervalSince1970 * 1_000) - 60_000)
    }
}
