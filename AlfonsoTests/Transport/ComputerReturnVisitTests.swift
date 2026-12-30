import Foundation
import SignedKit
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// A computer's page while that computer takes over from a lost one, with the real shared rules and the service's recordings.
@MainActor @Suite
struct ComputerReturnVisitTests {
    private let seen = NSObject()

    private func visit(_ computer: PretendRestoreComputer) -> ComputerReturnVisit {
        ComputerReturnVisit(computer: "studio", connection: computer, languages: ["en"])
    }

    private func eventually(_ holds: @escaping @MainActor () async -> Bool) async -> Bool { await WatchTestSupport.eventually(holds) }

    @Test func thePageFollowsTheWatchAndStopsWithThePage() async throws {
        let computer = PretendRestoreComputer(PretendRestoreComputer.everything), watch = ScriptedWatch()
        await computer.open(watch)
        let visit = visit(computer)
        visit.appear(seen)
        watch.send(.notice(try RestoreSamples.status("running")))
        try #require(await eventually { visit.page?.run?.heading == "Bringing back Fern Study" })
        let run = try #require(visit.page?.run)
        #expect(run.progress == 0.25 && !run.hasStopped && run.wayOn == nil)
        #expect(run.lines.contains("It goes on by itself.") && run.lines.first?.hasPrefix("Downloading · ") == true)
        #expect(run.parts.map(\.isBack) == [false, false])

        watch.send(.notice(try RestoreSamples.status("partial-with-todo")))
        try #require(await eventually { visit.page?.run?.hasStopped == true })
        #expect(visit.page?.run?.wayOn == "You can go on with it in Alfonso on studio.")
        #expect(visit.page?.run?.parts.last?.isBack == true && visit.page?.run?.parts.last?.detail == nil)
        #expect(visit.page?.tasks.map(\.id) == ["todo_1"])

        visit.disappear(seen)
        #expect(await eventually { watch.readerStopped })
        #expect(visit.page?.tasks.count == 1, "the way back shows what stood there")
        #expect(await computer.reads.isEmpty)
    }

    @Test func aTickGoesOutOnceAndARefusalTakesItBack() async throws {
        let computer = PretendRestoreComputer(.init(session: 1, reads: true, ticks: true))
        await computer.answer(.restoreRead, .success(try RestoreSamples.status("partial-with-todo")))
        await computer.answer(.restoreTodoSet, .failure(ManagementCallError(message: "no such task", code: "todo_not_found")))
        await computer.hold(.answer(1))
        let visit = visit(computer)
        visit.appear(seen)
        try #require(await eventually { visit.page?.tasks.first?.canTick == true })
        visit.tick(try #require(visit.page?.tasks.first), true)
        #expect(visit.page?.tasks.first?.isDone == true)
        try #require(await eventually { await computer.changes.count == 1 })
        #expect(await computer.changes.first == .init(method: "callosum.restore_todo_set", params: #"{"done":true,"id":"todo_1"}"#))

        await computer.release(.answer(1))
        try #require(await eventually { visit.page?.refusedTick != nil })
        #expect(visit.page?.tasks.first?.isDone == false)
        #expect(await computer.changes.count == 1)
    }

    /// Somebody who ticks and goes back at once has ticked.
    @Test func aTickLeavesAlsoWhenThePageClosesFirst() async throws {
        let computer = PretendRestoreComputer(PretendRestoreComputer.everything), watch = ScriptedWatch()
        await computer.open(watch)
        await computer.answer(.restoreTodoSet, .success(Data("{}".utf8)))
        await computer.answer(.restoreRead, .success(try RestoreSamples.status("done")))
        await computer.hold(.leaving(1))
        weak var gone: ComputerReturnVisit?
        do {
            let visit = visit(computer)
            gone = visit
            visit.appear(seen)
            watch.send(.notice(try RestoreSamples.status("done")))
            try #require(await eventually { visit.page?.tasks.first?.canTick == true })
            visit.tick(try #require(visit.page?.tasks.first), true)
            try #require(await eventually { await computer.attempts == 1 })
            visit.disappear(seen)
        }
        await computer.release(.leaving(1))
        #expect(await eventually { await computer.changes.count == 1 })
        #expect(await eventually { gone == nil })
    }

    /// The list on the screen belongs to one restore. A tick from it never reaches the list of the next one, although the ids are the same.
    @Test func aWaitingTickDoesNotReachAnotherList() async throws {
        let computer = PretendRestoreComputer(PretendRestoreComputer.everything), watch = ScriptedWatch()
        await computer.open(watch)
        await computer.answer(.restoreRead, .success(try RestoreSamples.status("done")))
        await computer.hold(.leaving(1))
        let visit = visit(computer)
        visit.appear(seen)
        watch.send(.notice(try RestoreSamples.status("done")))
        try #require(await eventually { visit.page?.tasks.first?.canTick == true })
        let old = try #require(visit.page?.tasks.first)
        visit.tick(old, true)
        try #require(await eventually { await computer.attempts == 1 })
        watch.send(.notice(try RestoreSamples.status("done") {
            var list = $0["todo"] as? [String: Any]
            list?["run"] = "rr_another"
            $0["todo"] = list
        }))
        try #require(await eventually { visit.page?.tasks.first?.key != old.key })
        await computer.release(.leaving(1))
        #expect(await eventually { visit.page?.tasks.first.map { !$0.isDone } == true })
        visit.tick(old, true)
        for _ in 0..<20 { await Task.yield() }
        #expect(await computer.changes.isEmpty)
        #expect(await computer.attempts == 1)
    }

    @Test func aComputerThatDoesNotOfferItHasNoCard() async throws {
        let computer = PretendRestoreComputer(.init(session: 1))
        let visit = visit(computer)
        visit.appear(seen)
        for _ in 0..<20 { await Task.yield() }
        #expect(visit.page == nil)
        #expect(await computer.reads.isEmpty)
        #expect(await computer.watchesOpened == 0)
    }
}
