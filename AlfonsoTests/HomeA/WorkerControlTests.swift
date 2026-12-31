import Foundation
import SignedKit
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// What leaves the phone when somebody pauses, resumes or stops a worker, and which answers count.
@MainActor
struct WorkerControlTests {
    private let clock = WorkerTestClock()
    @MainActor private final class Reads { var count = 0 }
    private let reads = Reads()

    private func control(_ computer: WorkerComputer) -> WorkerControl {
        WorkerControl(client: computer, timing: clock.timing) { [reads] in reads.count += 1 }
    }

    /// An open card whose computer has given its first answer.
    private func opened(_ computer: WorkerComputer, _ entry: AgentWorkEntry? = nil) async throws -> WorkerControl {
        let control = control(computer)
        control.show(try entry ?? WorkerWork.entry())
        control.open()
        try #require(await WatchTestSupport.eventually { control.reading == .answered })
        return control
    }

    private func press(_ action: WorkerRules.Action, _ control: WorkerControl) { control.press(action, drawnFor: control.view.mark) }

    // MARK: Which worker

    @Test func theNewestExecutionWithAnIDIsControlled() throws {
        let file = TestFolders.fixtures
            .appendingPathComponent("agent-persona-v1/details-builtin.json")
        let sample = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let body = try JSONSerialization.data(withJSONObject: try #require(sample["reply"]))
        let page = try JSONDecoder().decode(AgentDetailsPage.self, from: FedManagementClient.decodeReply(
            body: body, method: FedOperation.agentDetails.rawValue))
        let recorded = try #require(page.work.first { $0.id == "wi_bg_broca" })
        #expect(recorded.executions?.map(\.executionId) == ["bg_broca"])
        #expect(WorkerControl.execution(of: recorded) == "bg_broca")

        #expect(try WorkerControl.execution(of: WorkerWork.entry(executions: ["bg_one", "bg_two", nil])) == "bg_two")
        #expect(try WorkerControl.execution(of: WorkerWork.entry(status: "paused")) == "bg_one")
        #expect(try WorkerControl.execution(of: WorkerWork.entry(executions: [nil])) == nil)
        #expect(try WorkerControl.execution(of: WorkerWork.entry(status: "delivered")) == nil)
        #expect(try WorkerControl.execution(of: WorkerWork.entry(status: "cancelled")) == nil)
        #expect(try WorkerControl.execution(of: WorkerWork.entry(extra: ["kind": "sidekick"])) == nil)
    }

    @Test func theTwoOperationsAreSentAsTheContractSays() throws {
        #expect(FedOperation.workerControl.isMutation && !FedOperation.workerControl.schedulesAsRead)
        #expect(FedOperation.workerControlState.schedulesAsRead && !FedOperation.workerControlState.isMutation)
        for operation in [FedOperation.workerControl, .workerControlState] {
            #expect(FedManagementClient.moduleOverrides[operation.rawValue] == nil, "Agent Coordination serves both")
            #expect(FedManagementClient.verbatimReplyOperations.contains(operation.rawValue))
            let wire = try FedManagementClient.wireParams(["worker": "bg_one"], harness: "h", sessionID: "s", callerDirectory: "/tmp/x",
                                                          method: operation.rawValue)
            #expect(try JSONSerialization.jsonObject(with: wire.jsonData()) as? [String: String] == ["worker": "bg_one"])
        }
    }

    // MARK: Once and only once

    @Test func aPressGoesOutOnceAlsoWhenItsReplyIsLost() async throws {
        let paused = WorkerComputer.Answer.state("paused", ["resume", "cancel"], by: "person")
        let computer = WorkerComputer(states: [.state("running", ["pause", "cancel"]), paused, paused], changes: [.lost()])
        let control = try await opened(computer)
        press(.pause, control)
        press(.pause, control)
        #expect(control.view.sending == .pause)
        await clock.advance(by: 19_999)
        #expect(control.view.notice == nil && control.view.sending == .pause)
        await clock.advance(by: 1)
        // The state that is read right after it takes the note away again. On a slow machine it can be here first.
        try #require(await WatchTestSupport.eventually { control.view.notice == .noAnswer || control.view.state == .pausedByYou })
        try #require(await WatchTestSupport.eventually { control.view.state == .pausedByYou })
        await clock.advance(by: 60_000)
        #expect(await computer.sent == [["worker": "bg_one", "action": "pause"]])
        // On a slow machine the loss is noticed only after the 20 seconds, and then the state is read once more.
        #expect(await [2, 3].contains(computer.asked.count))
    }

    @Test func aLostReplyIsLookedUpAndNotSentAgain() async throws {
        let computer = WorkerComputer(states: [.state("running", ["pause"]), .state("paused", ["resume"], by: "person")],
                                      changes: [.lost(effect: "effect-1")], record: .state("paused"))
        let control = try await opened(computer)
        press(.pause, control)
        try #require(await WatchTestSupport.eventually { control.view.actions == [.resume] })
        #expect(control.view.notice == nil && reads.count == 1)
        #expect(await computer.lookups == ["effect-1"])
        #expect(await computer.sent.count == 1)
    }

    @Test func aChangeIsFollowedToItsEndWhenTheCardCloses() async throws {
        let computer = WorkerComputer(states: [.state("running", ["pause", "cancel"])], changes: [.held])
        var control: WorkerControl? = try await opened(computer)
        press(.pause, try #require(control))
        try #require(await WatchTestSupport.eventually { await computer.holding == 1 })
        control?.close()
        control = nil
        await computer.release(.state("paused"))
        #expect(await WatchTestSupport.eventually { reads.count == 1 }, "the list behind the card is read again")
        await clock.advance(by: 60_000)
        #expect(await computer.sent.count == 1)
        #expect(await computer.asked.count == 1, "nobody needs the buttons any more")
        #expect(clock.waiting == 0)
    }

    @Test func aBusyComputerIsNotTriedAgainAfterTheCardHasClosed() async throws {
        let computer = WorkerComputer(states: [.state("running", ["pause"])], changes: [.held])
        let control = try await opened(computer)
        press(.pause, control)
        try #require(await WatchTestSupport.eventually { await computer.holding == 1 })
        control.close()
        await computer.release(.refused(code: "worker_busy", retryAfter: 1_000))
        await WatchTestSupport.settle()
        await clock.advance(by: 5_000)
        #expect(await computer.sent.count == 1)
    }

    @Test func aBusyComputerIsTriedAgainWhenItSaid() async throws {
        let computer = WorkerComputer(states: [.state("running", ["pause"]), .state("paused", ["resume"], by: "person")],
                                      changes: [.refused(code: "worker_busy", retryAfter: 1_000), .state("paused")])
        let control = try await opened(computer)
        press(.pause, control)
        try #require(await WatchTestSupport.eventually { clock.nextWake == 1_000 })
        await clock.advance(by: 999)
        #expect(await computer.sent.count == 1)
        #expect(control.view.sending == .pause)
        await clock.advance(by: 1)
        #expect(await WatchTestSupport.eventually { control.view.actions == [.resume] })
        #expect(await computer.sent.count == 2)
    }

    @Test func aChangeStillInThePhoneDoesNotLeaveOnceThePersonWasToldThatNothingCame() async throws {
        let computer = WorkerComputer(states: [.state("running", ["cancel"], loses: (0, false)), .state("running", ["cancel"], loses: (0, false))],
                                      changes: [.held])
        let control = try await opened(computer)
        press(.cancel, control)
        try #require(await WatchTestSupport.eventually { control.view.question?.ready == true })
        control.confirm(try #require(control.view.question))
        try #require(await WatchTestSupport.eventually { await computer.holding == 1 })
        #expect(await computer.mayLeave?() == true)
        control.close()
        #expect(await computer.mayLeave?() == true, "whoever pressed Stop wants it stopped")
        await clock.advance(by: 20_000)
        #expect(await computer.mayLeave?() == false)
        await computer.release(.lost())
        await WatchTestSupport.settle()
        #expect(await computer.sent == [["worker": "bg_one", "action": "cancel"]])
    }

    // MARK: Which answers count

    @Test func anAnswerForAnEarlierExecutionChangesNothing() async throws {
        let computer = WorkerComputer(states: [.held, .held])
        let control = control(computer)
        control.show(try WorkerWork.entry())
        control.open()
        try #require(await WatchTestSupport.eventually { await computer.holding == 1 })
        control.show(try WorkerWork.entry(executions: ["bg_one", "bg_two"]))
        try #require(await WatchTestSupport.eventually { await computer.holding == 2 })
        await computer.release(.state("running", of: "bg_one", ["pause", "cancel"]))
        await WatchTestSupport.settle()
        #expect(control.view.actions.isEmpty && control.reading == .asked)
        await computer.release(.state("running", of: "bg_two", ["cancel"]))
        #expect(await WatchTestSupport.eventually { control.view.actions == [.cancel] })
        #expect(await computer.asked == ["bg_one", "bg_two"])
    }

    @Test func anOldButtonDoesNotReachANewExecution() async throws {
        let computer = WorkerComputer(states: [.state("running", ["pause"]), .state("running", of: "bg_two", ["pause"])])
        let control = try await opened(computer)
        let old = control.view.mark
        control.show(try WorkerWork.entry(executions: ["bg_one", "bg_two"]))
        try #require(await WatchTestSupport.eventually { control.view.actions == [.pause] })
        control.press(.pause, drawnFor: old)
        await WatchTestSupport.settle()
        #expect(await computer.sent.isEmpty)
    }

    @Test func aPressAfterTheLossGrewSendsNothing() async throws {
        let computer = WorkerComputer(states: [
            .state("running", ["cancel"], loses: (1, false)), .state("running", ["cancel"], loses: (1, false)),
            .state("running", ["cancel"], loses: (3, false)),
        ], changes: [.state("cancelled")])
        let control = try await opened(computer)
        press(.cancel, control)
        try #require(await WatchTestSupport.eventually { control.view.question?.ready == true })
        let read = try #require(control.view.question)
        #expect(read.loss == .init(commits: 1, uncommitted: false))
        // A new connection asks again, and more would be lost by now.
        await computer.connect(2)
        try #require(await WatchTestSupport.eventually { control.view.question?.loss?.commits == 3 })
        control.confirm(read)
        await WatchTestSupport.settle()
        #expect(await computer.sent.isEmpty)
        control.confirm(try #require(control.view.question))
        #expect(await WatchTestSupport.eventually { await computer.sent == [["worker": "bg_one", "action": "cancel"]] })
        #expect(control.view.question == nil)
    }

    // MARK: The connection

    @Test func aNewSessionAsksAgain() async throws {
        let computer = WorkerComputer(states: [.state("running", ["pause"]), .state("paused", ["resume"])])
        let control = try await opened(computer)
        await computer.connect(nil)
        #expect(await WatchTestSupport.eventually { control.view.actions.isEmpty })
        #expect(control.view.reserves, "the row keeps its room")
        await computer.connect(2)
        #expect(await WatchTestSupport.eventually { control.view.actions == [.resume] })
        #expect(await computer.asked.count == 2)
    }

    @Test func aComputerWithoutTheControlsIsNotAsked() async throws {
        let computer = WorkerComputer(provides: false, states: [.state("running", ["pause"])])
        let control = control(computer)
        control.show(try WorkerWork.entry())
        control.open()
        await WatchTestSupport.settle()
        #expect(control.view == WorkerRules.View(mark: control.view.mark))
        #expect(await computer.asked.isEmpty)
    }

    @Test func aPhoneThatMayOnlyLookGetsNoButtons() async throws {
        let listed = WorkerComputer(listsChange: false, states: [.state("running", ["pause", "cancel"])])
        let control = try await opened(listed)
        #expect(control.view.actions.isEmpty && control.view.notice == .onlyLooks)

        // Another computer says so only when a change comes. Then the next card on the same connection knows it, and one on a new
        // connection finds out by itself.
        let refusing = WorkerComputer(states: Array(repeating: .state("running", ["pause"]), count: 4),
                                      changes: [.refused(code: "operator_carrier_required")])
        let first = try await opened(refusing)
        press(.pause, first)
        #expect(await WatchTestSupport.eventually { first.view.notice == .onlyLooks && first.view.actions.isEmpty })
        first.close()
        let second = try await opened(refusing)
        #expect(second.view.actions.isEmpty && second.view.notice == .onlyLooks)
        await refusing.connect(2)
        #expect(await WatchTestSupport.eventually { second.view.actions == [.pause] && second.view.notice == nil })
        #expect(await refusing.sent.count == 1)
    }

    // MARK: Time

    @Test func aWorkerThatGoesOnIsAskedAboutEveryThreeSeconds() async throws {
        let computer = WorkerComputer(states: [.state("resuming", ["cancel"]), .state("resuming", ["cancel"]), .state("running", ["pause", "cancel"])])
        let control = try await opened(computer)
        try #require(await WatchTestSupport.eventually { clock.waiting == 1 })
        await clock.advance(by: 2_999)
        #expect(await computer.asked.count == 1)
        await clock.advance(by: 1)
        try #require(await WatchTestSupport.eventually { await computer.asked.count == 2 && control.reading == .answered && clock.waiting == 1 })
        await clock.advance(by: 3_000)
        #expect(await WatchTestSupport.eventually { control.view.state == .running })
        await clock.advance(by: 60_000)
        #expect(await computer.asked.count == 3, "nothing is asked for again while it runs")
        #expect(clock.waiting == 0)
    }

    @Test func theQuestionWaitsThreeSecondsAndThenNoLongerPromisesWhatIsLost() async throws {
        let computer = WorkerComputer(states: [.state("running", ["cancel"], loses: (0, false)), .held], changes: [.state("cancelled")])
        let control = try await opened(computer)
        press(.cancel, control)
        try #require(await WatchTestSupport.eventually { clock.waiting == 1 })
        #expect(control.view.question?.ready == false)
        #expect(control.view.question?.loss == .init(commits: 0, uncommitted: false))
        await clock.advance(by: 2_999)
        #expect(control.view.question?.ready == false)
        await clock.advance(by: 1)
        let question = try #require(control.view.question)
        #expect(question.ready && question.loss == nil)
        control.confirm(question)
        #expect(await WatchTestSupport.eventually { await computer.sent.count == 1 })
        await computer.release(.lost())
    }
}
