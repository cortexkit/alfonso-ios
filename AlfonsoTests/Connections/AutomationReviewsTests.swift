import Foundation
import SignedKit
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// The choice about a computer's automations, with the real shared rules and the service's recordings.
@MainActor @Suite
struct AutomationReviewsTests {
    private func eventually(_ holds: @escaping @MainActor () async -> Bool) async -> Bool { await WatchTestSupport.eventually(holds) }

    private func reviews(_ computer: PretendRestoreComputer) -> AutomationReviews {
        AutomationReviews(computers: [.init(id: "studio", name: "studio", client: computer)], languages: ["en"])
    }

    private func card(_ reviews: AutomationReviews) -> AutomationReview.Card? { reviews.open["studio"]?.card }

    @Test func theChoiceGoesOutOnceAndNothingMovesMeanwhile() async throws {
        let recorded = try RestoreSamples.receipt(1), computer = PretendRestoreComputer(PretendRestoreComputer.everything)
        await computer.answer(.flowRestoreStatus, .success(try RestoreSamples.data(recorded["pending"])))
        await computer.answer(.flowRestoreResume, .success(try RestoreSamples.data(recorded["receipt"])))
        await computer.hold(.answer(1))
        let reviews = reviews(computer)
        reviews.setInView(true)
        try #require(await eventually { card(reviews)?.canPress == true })
        let shown = try #require(card(reviews)), on = try #require(shown.buttons.first)
        #expect(shown.heading == "studio was brought back" && on.title == "Switch 1 back on" && on.isPrimary)
        #expect(shown.canGoOn?.count == 1 && shown.toCheck == nil)

        reviews.press(on, on: "studio")
        reviews.press(on, on: "studio")
        let sending = try #require(card(reviews))
        #expect(sending.buttons.map(\.isWorking) == [true, false] && !sending.canPress)
        #expect(sending.heading == shown.heading && sending.lead == shown.lead && sending.footnote == shown.footnote)
        #expect(sending.buttons.map(\.title) == shown.buttons.map(\.title) && reviews.open["studio"]?.notice == nil)
        try #require(await eventually { await computer.changes.count == 1 })
        let sent = try #require(await computer.changes.first), submit = try RestoreSamples.data(recorded["submit"])
        #expect(sent.method == "flow.restore_resume")
        #expect(try JSONSerialization.jsonObject(with: Data(sent.params.utf8)) as? NSDictionary == JSONSerialization.jsonObject(with: submit) as? NSDictionary)

        await computer.release(.answer(1))
        try #require(await eventually { card(reviews) == nil })
        #expect(reviews.open["studio"]?.notice?.text == "Choice recorded: Switch back on.")
        #expect(await computer.changes.count == 1)
    }

    /// The reply was lost, and somebody else had chosen the other way. Only what the computer has recorded counts.
    @Test func aLostReplyIsLookedUpAndNeverSentAgain() async throws {
        let recorded = try RestoreSamples.receipt(0), computer = PretendRestoreComputer(PretendRestoreComputer.everything)
        await computer.answer(.flowRestoreStatus, .success(try RestoreSamples.data(recorded["pending"])))
        await computer.answer(.flowRestoreStatus, .success(try RestoreSamples.data(recorded["readback"])))
        let reviews = reviews(computer)
        reviews.setInView(true)
        try #require(await eventually { card(reviews)?.canPress == true })
        reviews.press(try #require(card(reviews)?.buttons.first), on: "studio")
        #expect(await eventually { reviews.open["studio"]?.notice?.text == "Choice recorded: Keep all off." })
        #expect(await computer.changes.count == 1)
        #expect(await computer.reads.last?.params == #"{"run":"finish-repeat"}"#)
    }

    @Test func aButtonOfAnOlderReviewDoesNothing() async throws {
        let sample = try RestoreSamples.review("deadline"), computer = PretendRestoreComputer(PretendRestoreComputer.everything)
        func status(_ name: String) throws -> Data { try RestoreSamples.data((sample[name] as? [String: Any])?["status"]) }
        func list(_ name: String) throws -> [FlowSummary] {
            let row = try #require((sample[name] as? [String: Any])?["row"])
            return [FlowSummary(flowId: "reminder", restore: try RestoreSamples.data(row))]
        }
        await computer.answer(.flowRestoreStatus, .success(try status("before")))
        await computer.answer(.flowRestoreStatus, .success(try status("after")))
        let reviews = reviews(computer)
        reviews.setInView(true)
        try #require(await eventually { card(reviews)?.canPress == true })
        let old = try #require(card(reviews)?.buttons)
        #expect(old.count == 2)

        // The time for the automations is over, and only the reminders are left.
        reviews.listed(try list("after"), on: "studio")
        #expect(await eventually { card(reviews)?.toCheck?.count == 1 && card(reviews)?.canPress == true })
        #expect(card(reviews)?.buttons.map(\.title) == ["Done"])
        #expect(reviews.open["studio"]?.notice?.isCaution == true)
        for button in old { reviews.press(button, on: "studio") }
        for _ in 0..<20 { await Task.yield() }
        #expect(await computer.attempts == 0)
    }

    @Test func aLongListOfRemindersIsReadToItsEnd() async throws {
        let sample = try RestoreSamples.review("pagination"), computer = PretendRestoreComputer(PretendRestoreComputer.everything)
        await computer.answer(.flowRestoreStatus, .success(try RestoreSamples.data(sample["status"])))
        for page in try #require(sample["pages"] as? [Any]) {
            await computer.answer(.flowRestoreStatus, .success(try RestoreSamples.data(page)))
        }
        let reviews = reviews(computer)
        reviews.setInView(true)
        try #require(await eventually { card(reviews)?.canPress == true })
        reviews.openDetail(.toCheck, try #require(card(reviews)?.toCheck), on: "studio")
        #expect(await eventually { card(reviews)?.detail?.reminders.count == 101 })
        #expect(card(reviews)?.detail?.incomplete == nil)
        #expect(await computer.reads.count == 3)
    }

    @Test func aHeldFlowSaysWhyAndOffersNoResume() async throws {
        let sample = try RestoreSamples.review("mixed"), computer = PretendRestoreComputer(PretendRestoreComputer.everything)
        await computer.answer(.flowRestoreStatus, .success(try RestoreSamples.data(sample["status"])))
        let rows = try #require(sample["rows"] as? [String: Any]).sorted { $0.key < $1.key }
        await computer.serve(FlowComputer.overview(rows.map { id, restore in
            var flow = FlowComputer.flow(id, state: FlowState.disabled)
            flow["restore"] = restore
            flow["allowed_actions"] = ["resume", "uninstall"]
            return flow
        }))
        let model = FlowsModel(computers: [.init(id: "studio", name: "studio", client: computer)], reviews: reviews(computer))
        model.reviews.setInView(true)
        await model.refresh()
        try #require(await eventually { model.reviews.held["studio"]?["automation-ready"]?.canGoOn == true })
        let held = try #require(model.reviews.held["studio"])
        #expect(held.filter(\.value.canGoOn).map(\.key) == ["automation-ready"])
        #expect(held.values.allSatisfy { $0.label == "Off since studio was brought back" })
        #expect(held["automation-ready"]?.reason == nil && held["automation-blocked"]?.reason != nil)
        let flow = try #require(model.served["studio"]?.overview?.flows.first)
        #expect(!FlowPresentation.offered(flow, served: Set(FlowAction.allCases)).contains(.resume))
        var free = flow
        free.restore = nil
        #expect(FlowPresentation.offered(free, served: Set(FlowAction.allCases)).contains(.resume))
    }

    /// The rows as a computer serves them while its review waits.
    @Test func aRecordedRowIsHeldInTheListAndOnItsPage() async throws {
        func recorded(_ name: String) throws -> Data {
            try Data(contentsOf: TestFolders.fixtures.appendingPathComponent("restore-rows-v1-pretag/\(name).json"))
        }
        let computer = PretendRestoreComputer(PretendRestoreComputer.everything)
        await computer.answer(.flowRestoreStatus, .success(try RestoreSamples.data(RestoreSamples.review("mixed")["status"])))
        await computer.serve(try recorded("overview"))
        let model = FlowsModel(computers: [.init(id: "studio", name: "studio", client: computer)], reviews: reviews(computer))
        model.reviews.setInView(true)
        await model.refresh()
        try #require(await eventually { model.reviews.held["studio"]?["restore-review-sample"] != nil })
        let held = try #require(model.reviews.held["studio"]?["restore-review-sample"])
        #expect(!held.canGoOn && held.label == "Off since studio was brought back")
        #expect(held.reason == "The restored computer couldn’t verify this automation.")

        let row = try #require(model.served["studio"]?.overview?.flows.first)
        let page = try FlowDetails(reply: recorded("details")).flow
        for flow in [row, page] {
            #expect(flow.restore != nil)
            #expect(!FlowPresentation.offered(flow, served: Set(FlowAction.allCases)).contains(.resume))
        }
    }
}
