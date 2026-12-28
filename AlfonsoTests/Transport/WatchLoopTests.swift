import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

/// A client whose watches open or are refused as scripted, one per attempt.
private actor WatchingClient: ManagementClient {
    private var outcomes: [Result<ScriptedWatch, ManagementWatchEnd>]
    private(set) var attempts: [String] = []

    init(_ outcomes: [Result<ScriptedWatch, ManagementWatchEnd>]) { self.outcomes = outcomes }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        throw ManagementCallError(message: "reads aren't part of these tests")
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        attempts.append(params["token"] as? String ?? "")
        guard !outcomes.isEmpty else { throw ManagementWatchEnd(reason: ManagementWatchEnd.unsupported) }
        return try outcomes.removeFirst().get()
    }
}

/// A client whose first subscribe throws a cancellation the caller's task
/// didn't ask for, and whose later ones open.
private actor CancellingClient: ManagementClient {
    private(set) var attempts = 0

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        throw ManagementCallError(message: "reads aren't part of these tests")
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        attempts += 1
        if attempts == 1 { throw CancellationError() }
        return ScriptedWatch()
    }
}

/// Builds a loop whose reader records what it applies and when the watch
/// opens, resumes from the last notice it applied, and reads a clock the
/// test moves.
@MainActor
private final class LoopRecorder {
    var applied: [String] = []
    var openChanges: [Bool] = []
    var token = "t0"
    var time = Date(timeIntervalSince1970: 1_800_000_000)
    /// A notice with this text can't be read.
    let unreadable = "unreadable"

    func loop(_ client: any ManagementClient) -> WatchLoop {
        WatchLoop(client: client, request: { [unowned self] in
            (FedOperation.agentFleetIdentityWatch.rawValue, ["token": self.token])
        }, apply: { [unowned self] body in
            let text = String(decoding: body, as: UTF8.self)
            if text == self.unreadable { throw ManagementCallError(message: "unreadable notice") }
            self.applied.append(text)
            self.token = text
        }, openChanged: { [unowned self] open in
            self.openChanges.append(open)
        }, now: { [unowned self] in self.time })
    }

    /// Moves the clock past the time that earns the next resubscribe.
    func passHealthyTime() { time += WatchLoop.healthyOpenTime + 1 }
}

private func notice(_ text: String) -> ManagementWatchEvent { .notice(Data(text.utf8)) }

private func ended(_ reason: String, code: String? = nil) -> ManagementWatchEvent {
    WatchTestSupport.ended(reason, code: code)
}

@MainActor
private func eventually(_ condition: @MainActor () async -> Bool) async -> Bool {
    await WatchTestSupport.eventually(condition)
}

private func settle() async { await WatchTestSupport.settle() }

@MainActor
struct WatchLoopTests {
    @Test func aRefusedOpenWaitsForARetryInsteadOfATimer() async {
        let client = WatchingClient([.failure(ManagementWatchEnd(reason: "not_watch")), .success(ScriptedWatch())])
        let recorder = LoopRecorder()
        let loop = recorder.loop(client)
        let task = Task { await loop.run() }
        #expect(await eventually { await client.attempts.count == 1 })
        await settle()
        #expect(await client.attempts.count == 1, "a refused watch was tried again without a retry")
        #expect(recorder.openChanges.isEmpty)
        loop.retry()
        #expect(await eventually { recorder.openChanges == [true] })
        #expect(await client.attempts.count == 2)
        task.cancel()
        await task.value
    }

    /// A cancellation the loop's task didn't ask for, thrown while opening,
    /// sends the reader back to polling like any other failure to open.
    /// Returning instead would leave a loop neither open nor waiting, and a
    /// reader that skips its reads while its watch subscribes would read
    /// nothing.
    @Test func aCancellationTheTaskDidNotAskForWaitsForARetry() async {
        let client = CancellingClient()
        let recorder = LoopRecorder()
        let loop = recorder.loop(client)
        let task = Task { await loop.run() }
        #expect(await eventually { loop.isWaitingToRetry },
                "the loop ended instead of waiting for a retry")
        loop.retry()
        #expect(await eventually { recorder.openChanges == [true] })
        #expect(await client.attempts == 2)
        task.cancel()
        await task.value
    }

    @Test func noticesApplyInOrderWhileTheWatchIsOpen() async {
        let watch = ScriptedWatch([notice("a"), notice("b")])
        let client = WatchingClient([.success(watch)])
        let recorder = LoopRecorder()
        let task = Task { await recorder.loop(client).run() }
        #expect(await eventually { recorder.applied == ["a", "b"] })
        #expect(recorder.openChanges == [true])
        task.cancel()
        await task.value
        #expect(recorder.openChanges == [true, false])
        #expect(watch.readerStopped, "cancelling the loop's task left the watch open")
    }

    /// A watch that ends soon after opening is resubscribed once, from the
    /// reader's applied state. When the resubscribed watch also ends soon, the
    /// loop waits for a retry.
    @Test func twoQuickEndsInARowWaitForARetry() async {
        let client = WatchingClient([
            .success(ScriptedWatch([notice("t1"), ended("lagged")])),
            .success(ScriptedWatch([ended("lagged")])),
            .success(ScriptedWatch()),
        ])
        let recorder = LoopRecorder()
        let loop = recorder.loop(client)
        let task = Task { await loop.run() }
        #expect(await eventually { await client.attempts == ["t0", "t1"] })
        #expect(await eventually { recorder.openChanges == [true, false, true, false] })
        await settle()
        #expect(await client.attempts.count == 2, "a second quick end was resubscribed")
        loop.retry()
        #expect(await eventually { await client.attempts.count == 3 })
        task.cancel()
        await task.value
    }

    /// A watch that stayed open a minute earns the next resubscribe, however
    /// many came before it; quick ends still stop at two in a row.
    @Test func aWatchOpenAMinuteEarnsTheNextResubscribe() async {
        let first = ScriptedWatch()
        let second = ScriptedWatch()
        let third = ScriptedWatch()
        let client = WatchingClient([
            .success(first), .success(second), .success(third),
            .success(ScriptedWatch([ended("lagged")])), .success(ScriptedWatch()),
        ])
        let recorder = LoopRecorder()
        let task = Task { await recorder.loop(client).run() }
        #expect(await eventually { await client.attempts.count == 1 })
        recorder.passHealthyTime()
        first.send(ended("lagged"))
        #expect(await eventually { await client.attempts.count == 2 })
        recorder.passHealthyTime()
        second.send(ended("module_restarted"))
        #expect(await eventually { await client.attempts.count == 3 })
        third.send(ended("lagged"))
        #expect(await eventually { await client.attempts.count == 4 })
        await settle()
        #expect(await client.attempts.count == 4, "two quick ends in a row were resubscribed")
        task.cancel()
        await task.value
    }

    /// A module that refuses the watch, such as one at its watch limit, ends
    /// it at once, before any notice; the loop doesn't resubscribe.
    @Test func aModuleRefusalWaitsForARetry() async {
        let client = WatchingClient([
            .success(ScriptedWatch([ended(ManagementWatchEnd.moduleError, code: "watch_capacity")])),
            .success(ScriptedWatch()),
        ])
        let recorder = LoopRecorder()
        let loop = recorder.loop(client)
        let task = Task { await loop.run() }
        #expect(await eventually { recorder.openChanges == [true, false] })
        await settle()
        #expect(await client.attempts.count == 1, "a module's refusal was retried at once")
        loop.retry()
        #expect(await eventually { await client.attempts.count == 2 })
        task.cancel()
        await task.value
    }

    @Test func aModuleErrorAfterANoticeResubscribes() async {
        let client = WatchingClient([
            .success(ScriptedWatch([notice("t1"), ended(ManagementWatchEnd.moduleError, code: "internal")])),
            .success(ScriptedWatch()),
        ])
        let recorder = LoopRecorder()
        let task = Task { await recorder.loop(client).run() }
        #expect(await eventually { await client.attempts == ["t0", "t1"] })
        task.cancel()
        await task.value
    }

    /// A watch resumed at the current point sends nothing. Ending it with a
    /// module error after it has been open a while is not a refusal.
    @Test func aQuietWatchOpenAMinuteResubscribesAfterAModuleError() async {
        let quiet = ScriptedWatch()
        let client = WatchingClient([.success(quiet), .success(ScriptedWatch())])
        let recorder = LoopRecorder()
        let task = Task { await recorder.loop(client).run() }
        #expect(await eventually { recorder.openChanges == [true] })
        recorder.passHealthyTime()
        quiet.send(ended(ManagementWatchEnd.moduleError, code: "module_draining"))
        #expect(await eventually { await client.attempts.count == 2 })
        task.cancel()
        await task.value
    }

    @Test func losingAccessWaitsForARetry() async {
        for reason in [ManagementWatchEnd.notExposed, ManagementWatchEnd.revoked] {
            let client = WatchingClient([.success(ScriptedWatch([notice("t1"), ended(reason)])), .success(ScriptedWatch())])
            let recorder = LoopRecorder()
            let task = Task { await recorder.loop(client).run() }
            #expect(await eventually { recorder.openChanges == [true, false] })
            await settle()
            #expect(await client.attempts.count == 1, "\(reason) was followed by a resubscribe")
            task.cancel()
            await task.value
        }
    }

    /// A notice the reader can't apply closes the watch, and nothing after it
    /// is applied.
    @Test func aNoticeThatCantBeAppliedClosesTheWatch() async {
        let recorder = LoopRecorder()
        let watch = ScriptedWatch([notice("t1"), notice(recorder.unreadable), notice("t2")])
        let client = WatchingClient([.success(watch), .success(ScriptedWatch())])
        let loop = recorder.loop(client)
        let task = Task { await loop.run() }
        #expect(await eventually { recorder.openChanges == [true, false] })
        #expect(recorder.applied == ["t1"])
        #expect(watch.cancelCalled)
        await settle()
        #expect(await client.attempts.count == 1)
        loop.retry()
        #expect(await eventually { await client.attempts == ["t0", "t1"] })
        task.cancel()
        await task.value
    }

    /// A retry sent while the watch is open is not remembered, so a later
    /// refusal still waits for a retry of its own.
    @Test func aRetryWhileOpenIsNotRemembered() async {
        let watch = ScriptedWatch()
        let client = WatchingClient([.success(watch), .success(ScriptedWatch())])
        let recorder = LoopRecorder()
        let loop = recorder.loop(client)
        let task = Task { await loop.run() }
        #expect(await eventually { recorder.openChanges == [true] })
        loop.retry()
        watch.send(ended(ManagementWatchEnd.moduleError, code: "watch_capacity"))
        #expect(await eventually { recorder.openChanges == [true, false] })
        await settle()
        #expect(await client.attempts.count == 1, "a retry sent while the watch was open reopened it later")
        task.cancel()
        await task.value
    }

    /// A read answered by the watch's computer retries a loop whose open found
    /// no session, but not a loop whose watch that computer refused
    /// (`not_exposed`).
    @Test func aReconnectRetriesALoopThatLostItsSessionButNotOneTheComputerRefused() async {
        let lost = WatchingClient([.failure(ManagementWatchEnd(reason: ManagementWatchEnd.sessionLost)), .success(ScriptedWatch())])
        let lostRecorder = LoopRecorder()
        let lostLoop = lostRecorder.loop(lost)
        let lostTask = Task { await lostLoop.run() }
        #expect(await eventually { await lost.attempts.count == 1 })
        lostLoop.retryAfterReconnect()
        #expect(await eventually { lostRecorder.openChanges == [true] })

        let refused = WatchingClient([.failure(ManagementWatchEnd(reason: ManagementWatchEnd.notExposed)), .success(ScriptedWatch())])
        let refusedRecorder = LoopRecorder()
        let refusedLoop = refusedRecorder.loop(refused)
        let refusedTask = Task { await refusedLoop.run() }
        #expect(await eventually { await refused.attempts.count == 1 })
        refusedLoop.retryAfterReconnect()
        await settle()
        #expect(await refused.attempts.count == 1, "a reconnect retried a watch the computer refused")

        lostTask.cancel()
        refusedTask.cancel()
        await lostTask.value
        await refusedTask.value
    }

    /// A watch the phone ruled out itself because its session didn't negotiate
    /// watches is tried again when the watch's computer answers a read, since
    /// a new session after that computer updates can negotiate them.
    @Test func aReconnectRetriesALoopWhoseSessionDidNotNegotiateWatches() async {
        await expectReconnectRetries(after: ManagementWatchEnd.unsupported)
    }

    /// A watch the phone ruled out itself because its session's catalog didn't
    /// list the operation as a watch is tried again when the watch's computer
    /// answers a read, since a new session after that computer restarts can
    /// list it.
    @Test func aReconnectRetriesALoopWhoseCatalogDidNotListTheWatch() async {
        await expectReconnectRetries(after: ManagementWatchEnd.notWatch)
    }

    @Test func aComputerAnswerRetriesAWatchWhoseCatalogIsUnavailable() async {
        for endedAfterOpen in [false, true] {
            await expectCatalogRetry(endedAfterOpen: endedAfterOpen)
        }
    }

    private func expectCatalogRetry(endedAfterOpen: Bool) async {
        let reason = "catalog_unavailable"
        let initial: [Result<ScriptedWatch, ManagementWatchEnd>] = endedAfterOpen
            ? [.success(ScriptedWatch([ended(reason)])), .success(ScriptedWatch([ended(reason)]))]
            : [.failure(ManagementWatchEnd(reason: reason))]
        let client = WatchingClient(initial + [.success(ScriptedWatch())])
        let watches = ComputerWatchLoops()
        var loop: WatchLoop?
        let task = Task {
            await watches.run([0]) { _, openChanged in
                let made = WatchLoop(client: client, request: {
                    (FedOperation.agentFleetIdentityWatch.rawValue, [:])
                }, apply: { _ in }, openChanged: openChanged)
                loop = made
                return made
            }
        }
        #expect(await eventually { loop?.isWaitingToRetry == true })
        await settle()
        #expect(await client.attempts.count == initial.count)
        watches.computerAnswered(0)
        #expect(await eventually {
            let attempts = await client.attempts.count
            return attempts == initial.count + 1 && watches.isOpen(0)
        }, "a read the computer answered didn't retry a catalog_unavailable watch")
        task.cancel()
        await task.value
    }

    /// A watch refused while the module serving it restarted is tried again
    /// when the computer answers a read, not only when the app returns to the
    /// foreground. On 24 October a prefrontal restart left the asks, board and
    /// agent-list watches closed for minutes this way.
    @Test(arguments: ["fed_target_unavailable", "fed_busy"])
    func aReconnectRetriesALoopRefusedWhileItsModuleRestarted(_ reason: String) async {
        await expectReconnectRetries(after: reason)
    }

    private func expectReconnectRetries(after reason: String) async {
        let client = WatchingClient([.failure(ManagementWatchEnd(reason: reason)), .success(ScriptedWatch())])
        let recorder = LoopRecorder()
        let loop = recorder.loop(client)
        let task = Task { await loop.run() }
        #expect(await eventually { await client.attempts.count == 1 })
        await settle()
        #expect(await client.attempts.count == 1, "the loop tried again before anything happened")
        loop.retryAfterReconnect()
        #expect(await eventually { recorder.openChanges == [true] }, "a read the computer answered didn't retry a \(reason) watch")
        task.cancel()
        await task.value
    }

    /// A computer stays watched until every watch open on it has closed, so
    /// an older run's watch closing can't mark a computer unwatched while a
    /// newer run's watch on it is still open.
    @Test func aComputerStaysWatchedUntilEveryOpenWatchCloses() {
        var watches = OpenWatches()
        watches.changed(0, open: true)
        watches.changed(0, open: true)
        watches.changed(0, open: false)
        #expect(watches.contains(0), "one watch closing hid another still open")
        watches.changed(0, open: false)
        #expect(!watches.contains(0))
        #expect(!watches.contains(1))
    }

    @Test func cancellingTheTaskStopsALoopThatIsWaiting() async {
        let client = WatchingClient([.failure(ManagementWatchEnd(reason: ManagementWatchEnd.unsupported))])
        let recorder = LoopRecorder()
        let task = Task { await recorder.loop(client).run() }
        #expect(await eventually { await client.attempts.count == 1 })
        task.cancel()
        await task.value
        #expect(await client.attempts.count == 1)
    }
}
