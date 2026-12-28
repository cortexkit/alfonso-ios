import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// What is asked of which computer, and what the list says about those that
/// don't answer.
@MainActor
struct AnswerHistoryModelTests: AsyncPredicateTestWaits {
    private typealias Computer = AnswerHistoryComputer

    private static func model(_ computers: [(String, Computer)], patience: AnswerHistoryPatience = .init(),
                              fingerprint: String? = nil) -> AnswerHistoryModel {
        AnswerHistoryModel(
            computers: computers.map { .init(id: $0.1.computerID ?? "", name: $0.0, client: $0.1) }, fleet: PermissionsFleetContext(),
            ownKind: "iPhone", sleep: { _ in try await patience.wait() }, readFingerprint: { fingerprint })
    }

    private func ids(_ model: AnswerHistoryModel) -> [String] { model.answers.map(\.entry.id) }

    /// Two computers with 130 and 70 answers at interleaved times, read to the end as a person would.
    @Test func twoComputersReadAsOneListPageByPage() async {
        let times = (0..<200).map { Int64(10_000 - $0) }
        func entries(_ prefix: String, _ mine: (Int) -> Bool) -> [[String: any Sendable]] {
            times.enumerated().filter { mine($0.offset) }.map { Computer.entry("\(prefix)\($0.element)", at: $0.element) }
        }
        let isHome: (Int) -> Bool = { $0 % 20 < 13 }
        let home = Computer("home", entries("h", isHome)), studio = Computer("studio", entries("s") { !isHome($0) })
        let model = Self.model([("Home", home), ("Studio", studio)])
        await model.refresh()
        let expected = times.enumerated().map { (isHome($0.offset) ? "h" : "s") + "\($0.element)" }
        var lists = [ids(model)]
        while ids(model).count < 200 {
            let count = ids(model).count
            #expect(count > 0 && !model.isLoading)
            model.readOn()
            guard await eventually({ self.ids(model).count > count }) else { Issue.record("nothing more came after \(count)"); return }
            lists.append(ids(model))
        }
        #expect(lists.allSatisfy { $0 == Array(expected.prefix($0.count)) } && lists.count > 2)
        #expect(await eventually { !model.isReadingOn })
        #expect(await home.questions.map(\.before) == [nil, "50", "100"])
        #expect(await studio.questions.map(\.before) == [nil, "50"])
        #expect(await home.questions.allSatisfy { $0.limit == 50 && $0.answeredBy == "person" && $0.agentID == nil })
        model.readOn()
        #expect(!model.isReadingOn && !model.isEmpty && model.absences.isEmpty)
    }

    @Test func aSlowComputerHoldsTheListOnlyForAWhile() async {
        let gate = SecretTestGate(), patience = AnswerHistoryPatience()
        let home = Computer("home", [Computer.entry("h1", at: 10)]), studio = Computer("studio", [Computer.entry("s1", at: 20)])
        await home.hold(on: gate)
        let model = Self.model([("Home", home), ("Studio", studio)], patience: patience)
        let first = Task { await model.refresh() }
        await gate.waitUntilEntered()
        #expect(await eventually { await studio.questions.count == 1 })
        // Studio's page is taken in before the limit ends.
        try? await Task.sleep(for: .milliseconds(50))
        #expect(model.isLoading && model.answers.isEmpty && !model.isEmpty)
        await patience.end()
        await first.value
        #expect(ids(model) == ["s1"])
        #expect(model.absences == ["Home doesn’t answer. Its history isn’t in this list."])
        await gate.release()
        #expect(await eventually { self.ids(model) == ["s1", "h1"] }, "a late answer is taken in")
        #expect(model.absences.isEmpty && !model.isLoading)
        #expect(await home.questions.count == 1)
    }

    /// Nobody answered a refresh in time. The older list stays until a late answer makes a new one.
    @Test func aLateAnswerToARefreshReplacesTheOlderList() async {
        let gate = SecretTestGate(), patience = AnswerHistoryPatience()
        let home = Computer("home", [Computer.entry("h1", at: 10)])
        let model = Self.model([("Home", home)], patience: patience)
        await model.refresh()
        await home.add(Computer.entry("h2", at: 20))
        await home.hold(on: gate)
        let refresh = Task { await model.refresh() }
        await gate.waitUntilEntered()
        await patience.end()
        await refresh.value
        #expect(ids(model) == ["h1"] && model.absences == ["Couldn't refresh. Showing the last list."])
        await gate.release()
        #expect(await eventually { self.ids(model) == ["h2", "h1"] })
        #expect(model.absences.isEmpty)
    }

    @Test func aComputerThatFailsComesInWithTheNextRefresh() async {
        let home = Computer("home", [Computer.entry("h1", at: 30), Computer.entry("h2", at: 10)])
        let studio = Computer("studio", [Computer.entry("s1", at: 20)])
        await home.setOffline(true)
        let model = Self.model([("Home", home), ("Studio", studio)])
        await model.refresh()
        #expect(ids(model) == ["s1"] && model.absences.count == 1)
        await home.setOffline(false)
        model.readOn()
        #expect(ids(model) == ["s1"], "nothing is read behind the person's back")
        await model.refresh()
        #expect(ids(model) == ["h1", "s1", "h2"] && model.absences.isEmpty)
        await home.setOffline(true)
        await studio.setOffline(true)
        await model.refresh()
        #expect(ids(model) == ["h1", "s1", "h2"], "a refresh that nobody answers keeps the list")
        #expect(model.absences.count == 2)
        await home.setOffline(false)
        await studio.setOffline(false)
        await model.refresh()
        #expect(ids(model) == ["h1", "s1", "h2"] && model.absences.isEmpty)
    }

    @Test func aComputerThatStopsInTheMiddleSaysThatAPartIsMissing() async {
        let home = Computer("home", (0..<60).map { Computer.entry("h\($0)", at: Int64(1_000 - $0)) })
        let studio = Computer("studio", [Computer.entry("s1", at: 5)])
        let model = Self.model([("Home", home), ("Studio", studio)])
        await model.refresh()
        #expect(ids(model).count == 50)
        await home.setOffline(true)
        model.readOn()
        #expect(await eventually { self.ids(model).last == "s1" })
        #expect(model.absences == ["Home doesn’t answer. Some of its history isn’t in this list."])
    }

    @Test func nobodyAnsweringIsNotAnEmptyHistory() async {
        let home = Computer("home", [])
        await home.setOffline(true)
        let model = Self.model([("Home", home)])
        await model.refresh()
        #expect(!model.isEmpty && !model.isLoading && model.absences.isEmpty)
        #expect(model.unreachable == "Couldn’t reach Home. Pull to try again.")
        await home.setOffline(false)
        await model.refresh()
        #expect(model.isEmpty && model.unreachable == nil)
    }

    @Test func anOlderComputerIsntAsked() async {
        let old = Computer("old", [Computer.entry("o1", at: 9)], offers: false)
        let alone = Self.model([("Old", old)])
        await alone.findOffers()
        #expect(!alone.isOffered && alone.deletable.isEmpty)
        let home = Computer("home", [Computer.entry("h1", at: 9)])
        let model = Self.model([("Old", old), ("Home", home)])
        await model.findOffers()
        #expect(model.isOffered && model.deletable == ["home"])
        await model.refresh()
        #expect(ids(model) == ["h1"] && model.absences == ["Old doesn’t keep a history yet."])
        #expect(await old.questions.isEmpty)
    }

    /// The filters go to the computers, and an answer to the older question changes nothing.
    @Test func anotherFilterDropsTheAnswerToTheOlderOne() async {
        let gate = SecretTestGate()
        let entries = [Computer.entry("mine", at: 30), Computer.entry("fonso", at: 20, by: "fonso"),
                       Computer.entry("marble", at: 10, by: "fonso", agent: "marble")]
        let home = Computer("home", entries, names: ["cedar": "Cedar", "marble": "Marble"])
        let model = Self.model([("Home", home)])
        await home.hold(on: gate)
        let first = Task { await model.refresh() }
        await gate.waitUntilEntered()
        let second = Task { await model.choose(.fonsos) }
        #expect(await eventually { await home.questions.count == 2 })
        #expect(model.isLoading && model.answers.isEmpty)
        await gate.release()
        await first.value
        await second.value
        try? await Task.sleep(for: .milliseconds(30))
        #expect(ids(model) == ["fonso", "marble"])
        #expect(model.fonsos.map(\.name) == ["Cedar", "Marble"])
        await model.choose(fonsoID: "marble")
        #expect(ids(model) == ["marble"])
        await model.choose(.person)
        #expect(ids(model).isEmpty && model.isEmpty)
        await model.choose(fonsoID: nil)
        await model.choose(.everybody)
        #expect(ids(model) == ["mine", "fonso", "marble"])
        #expect(await home.questions.map { [$0.answeredBy, $0.agentID] }
            == [["person", nil], ["fonso", nil], ["fonso", "marble"], ["person", "marble"], ["person", nil], [nil, nil]])
    }

    /// What stands there stays until every computer has answered the refresh.
    @Test func aRefreshReplacesTheListAtOnce() async {
        let gate = SecretTestGate()
        let home = Computer("home", [Computer.entry("h1", at: 10)]), studio = Computer("studio", [Computer.entry("s1", at: 20)])
        let model = Self.model([("Home", home), ("Studio", studio)])
        await model.refresh()
        await home.add(Computer.entry("h2", at: 40))
        await studio.add(Computer.entry("s2", at: 50))
        await studio.hold(on: gate)
        let refresh = Task { await model.refresh() }
        await gate.waitUntilEntered()
        #expect(await eventually { await home.questions.count == 2 })
        #expect(ids(model) == ["s1", "h1"] && !model.isLoading)
        await gate.release()
        await refresh.value
        #expect(ids(model) == ["s2", "h2", "s1", "h1"])
    }

    // MARK: Deleting

    private static func deletion(_ id: String = "gone") -> [String: any Sendable] {
        Computer.entry(id, at: 99, title: "History deleted", answer: "Deleted")
    }

    @Test func deletingAsksOnceAndReadsTheListAgain() async throws {
        let home = Computer("home", [Computer.entry("h1", at: 10)]), studio = Computer("studio", [Computer.entry("s1", at: 20)])
        await studio.deletes(.done, leaving: Self.deletion())
        let model = Self.model([("Home", home), ("Studio", studio)])
        await model.refresh()
        #expect(await model.delete(on: model.computers[1]) == .deleted)
        #expect(ids(model) == ["gone", "h1"])
        #expect(await studio.deletions == 1)
        #expect(await home.deletions == 0)
    }

    /// Each way a deletion can end. A lost answer is settled by what the list says, never by sending it again.
    @Test func aLostAnswerIsSettledByTheList() async {
        let cases: [(Computer.Deletion, AnswerHistoryModel.Deletion, [String])] = [
            (.lostAfter, .deleted, ["gone"]), (.lostBefore, .unconfirmed, ["s1"]),
            (.refused, .refused, ["s1"]), (.notSent, .notSent, ["s1"]),
        ]
        for (deletion, outcome, left) in cases {
            let studio = Computer("studio", [Computer.entry("s1", at: 20)])
            await studio.deletes(deletion, leaving: Self.deletion())
            let model = Self.model([("Studio", studio)])
            await model.refresh()
            #expect(await model.delete(on: model.computers[0]) == outcome, "\(deletion)")
            #expect(ids(model) == left, "\(deletion)")
            #expect(await studio.deletions == 1, "\(deletion)")
        }
    }

    /// The computer went away with the answer. Trying again looks first, and doesn't delete a second time.
    @Test func tryingAgainLooksFirst() async {
        let studio = Computer("studio", [Computer.entry("s1", at: 20)])
        await studio.deletes(.lostAndOffline, leaving: Self.deletion())
        let back = SecretTestGate()
        let model = AnswerHistoryModel(computers: [.init(id: "studio", name: "Studio", client: studio)], fleet: PermissionsFleetContext(),
                                       ownKind: "iPhone", readFingerprint: { nil }, waitForReturn: { _ in await back.wait(); return true })
        await model.refresh()
        #expect(await model.delete(on: model.computers[0]) == .unconfirmed)
        #expect(await model.delete(on: model.computers[0]) == .unconfirmed, "an earlier one may have taken place")
        #expect(ids(model) == ["s1"])
        await studio.setOffline(false)
        await back.release()
        #expect(await eventually { self.ids(model) == ["gone"] }, "the list is read when the computer is back")
        #expect(await model.delete(on: model.computers[0]) == .deleted)
        #expect(await studio.deletions == 1)
    }
}
