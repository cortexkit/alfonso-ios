import Foundation
import SubcFed
import Testing
@testable import Alfonso

/// A computer that installs programs. It keeps one installation for each program whoever asks for it, as the
/// real one does, and records what it was sent.
actor ProgramComputer: ManagementClient {
    enum Answer: Sendable {
        /// The row, as the computer has it once the request has arrived.
        case row
        case refused(String, reason: String? = nil)
        /// The request arrives and its answer doesn't.
        case lost
        /// The request never arrives.
        case notSent
    }

    nonisolated let computerID: String?
    private(set) var statusReads = 0
    private(set) var installs: [String] = []
    private(set) var isAway = false
    private var rows: [String: [String: any Sendable]]
    private var answer = Answer.row
    private var settled: Result<Data, any Error> = .failure(FedSettledOutcomeError.unknownEffect)
    private var offered: Set<String>
    private var others: [String: Data] = [:]
    private var statusRefusal: String?
    private var statusGate: ConnectionLatch?
    private var installGate: ConnectionLatch?

    init(computerID: String? = nil, offered: Set<String> = HarnessInstallWire.operations) {
        self.computerID = computerID
        self.offered = offered
        rows = Dictionary(uniqueKeysWithValues: [("claude-code", "oauth:anthropic"), ("antigravity", "antigravity:google"),
                                                 ("opencode", "apikey:opencode-zen")].map { name, signIn in
            (name, ["harness": name, "state": "not_installed", "can_install": true, "sign_ins": [signIn], "download_bytes": 231_000_000])
        })
    }

    func set(_ members: [String: any Sendable]) { set(.claudeCode, members) }
    func set(_ program: HarnessProgram, _ members: [String: any Sendable]) {
        rows[program.rawValue, default: [:]].merge(members) { $1 }
    }

    func answer(with answer: Answer) { self.answer = answer }
    func settle(_ result: Result<Data, any Error>) { settled = result }
    /// Answers another read, such as the vault's list, always with `body`.
    func serve(_ operation: FedOperation, _ body: Data) { others[operation.rawValue] = body }
    func go(away: Bool) { isAway = away }
    func refuseStatus(_ code: String?) { statusRefusal = code }
    func holdNextStatus(_ gate: ConnectionLatch) { statusGate = gate }
    func holdInstalls(_ gate: ConnectionLatch) { installGate = gate }
    func body(of program: HarnessProgram) throws -> Data { try JSONSerialization.data(withJSONObject: rows[program.rawValue] ?? [:]) }

    func isOperationAvailable(_ method: String) async -> Bool { offered.contains(method) || others[method] != nil }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if let body = others[method] { return body }
        guard method == FedOperation.harnessStatus.rawValue else { throw ManagementCallError(message: "no reply for \(method)") }
        statusReads += 1
        if isAway { throw FedFailure.disconnected }
        if let statusRefusal { throw FedFailure.moduleError(code: statusRefusal, message: "words that decide nothing") }
        let body = try JSONSerialization.data(withJSONObject: ["harnesses": Array(rows.values)])
        if let gate = statusGate {
            statusGate = nil
            await gate.wait()
        }
        return body
    }

    func callTracked(method: String, params: [String: any Sendable],
                     dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        guard method == FedOperation.harnessInstall.rawValue, let program = params["harness"] as? String, params.count == 1 else {
            throw ManagementTrackedCallError(effect: nil, underlying: ManagementCallError(message: "no reply for \(method)"))
        }
        installs.append(program)
        await installGate?.wait()
        func start() { if rows[program]?["state"] as? String != "installing" { rows[program]?["state"] = "installing" } }
        switch answer {
        case .row:
            start()
            return ManagementTrackedReply(body: try JSONSerialization.data(withJSONObject: rows[program] ?? [:]), effect: "effect")
        case .refused(let code, let reason):
            throw ManagementTrackedCallError(effect: "effect", underlying: FedFailure.moduleError(
                code: code, message: "words", detail: reason.map { .object(FedJSONObject(["reason": .string($0)])) }))
        case .lost:
            throw ManagementTrackedCallError(effect: "effect", underlying: FedFailure.disconnected)
        case .notSent:
            throw ManagementTrackedCallError(effect: nil, underlying: UndispatchedCallError(FedFailure.disconnected))
        }
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data { try settled.get() }
}

/// A second that passes when the test says so.
@MainActor
final class SecondHand {
    private var waiting: [UUID: CheckedContinuation<Void, any Error>] = [:]
    var isWaiting: Bool { !waiting.isEmpty }
    var waiters: Int { waiting.count }

    nonisolated init() {}

    func sleep() async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled { continuation.resume(throwing: CancellationError()) } else { self.waiting[id] = continuation }
            }
        } onCancel: {
            Task { @MainActor in self.waiting.removeValue(forKey: id)?.resume(throwing: CancellationError()) }
        }
    }

    func tick() {
        let all = waiting
        waiting = [:]
        for continuation in all.values { continuation.resume() }
    }
}

@MainActor
@Suite struct ComputerProgramsTests {
    private let computer = ProgramComputer()
    private let seconds = SecondHand()
    private let programs: ComputerPrograms

    init() {
        programs = ComputerPrograms(client: computer) { [seconds] _ in try await seconds.sleep() }
    }

    private var state: ProgramRow.State? { programs.rows[.claudeCode]?.state }

    /// `prefetch` runs at every return to the app. It asks the computer until it has answered once.
    @Test func aheadOfTimeItAsksUntilTheComputerHasAnswered() async throws {
        await computer.go(away: true)
        await programs.prefetch()
        #expect(programs.offersInstalling == nil)
        await computer.go(away: false)
        for _ in 0..<2 { await programs.prefetch() }
        #expect(programs.offersInstalling == true && programs.rows[.claudeCode]?.state == .notInstalled)
        let reads = await computer.statusReads
        await programs.prefetch()
        #expect(await computer.statusReads == reads)
        #expect(await computer.installs.isEmpty)
    }

    // MARK: One press, one installation

    @Test func aDoubleTapInstallsOnce() async throws {
        await programs.read()
        let press = try #require(programs.install(.claudeCode))
        #expect(programs.install(.claudeCode) == nil)
        #expect(programs.isSending(.claudeCode))
        await press.value
        #expect(state == .installing && !programs.isSending(.claudeCode))
        #expect(programs.install(.claudeCode) == nil, "nor while it runs")
        #expect(await computer.installs == ["claude-code"])
    }

    @Test func nothingIsInstalledWithoutAPress() async throws {
        let watch = ProgramWatch(programs, .claudeCode)
        watch.start()
        defer { watch.stop() }
        try await readTestProgress { watch.isChecked }
        #expect(programs.install(.antigravity) != nil)
        try await readTestProgress { programs.rows[.antigravity]?.state == .installing }
        #expect(await computer.installs == ["antigravity"])
    }

    @Test func aLostAnswerIsFollowedByOneReadThatFindsItRunning() async throws {
        await programs.read()
        await computer.answer(with: .lost)
        await computer.set(["state": "installing", "received_bytes": 1_000_000, "total_bytes": 231_000_000])
        let press = try #require(programs.install(.claudeCode))
        await press.value
        #expect(state == .installing && programs.troubles.isEmpty)
        #expect(programs.receivedBytes[.claudeCode] == 1_000_000)
        #expect(await computer.statusReads == 2, "one before the press, one after it")
        #expect(await computer.installs == ["claude-code"], "nothing is sent again by itself")
    }

    @Test func aLostAnswerWithNothingRunningSaysHowMuchIsKnown() async throws {
        await programs.read()
        await computer.answer(with: .lost)
        await programs.install(.claudeCode)?.value
        #expect(programs.troubles[.claudeCode] == .nothingStarted, "the transport has no more to say, and the computer runs nothing")

        await computer.settle(.failure(FedSettledOutcomeError.timedOut))
        await programs.install(.claudeCode)?.value
        #expect(programs.troubles[.claudeCode] == .unknown, "the person may still be asked to verify it's them")

        await computer.settle(.failure(FedSettledOutcomeError.unknownEffect))
        await computer.go(away: true)
        await programs.install(.claudeCode)?.value
        #expect(programs.troubles[.claudeCode] == .unknown && state == .notInstalled)
        #expect(await computer.installs.count == 3, "one for each press")
    }

    @Test func aLostAnswerThatWasKeptIsRead() async throws {
        await programs.read()
        await computer.answer(with: .lost)
        await computer.settle(.success(try JSONSerialization.data(withJSONObject: [
            "harness": "claude-code", "state": "installing", "can_install": true])))
        await programs.install(.claudeCode)?.value
        #expect(state == .installing)
        #expect(await computer.statusReads == 1)

        await computer.settle(.failure(FedFailure.moduleError(code: "busy")))
        await programs.install(.openCode)?.value
        #expect(programs.troubles[.openCode] == .refused(code: "busy", message: nil))
        await computer.settle(.failure(FedFailure.mutationNotSent(code: "expired")))
        await programs.install(.antigravity)?.value
        #expect(programs.troubles[.antigravity] == .notSent)
    }

    @Test func aFailureSinceThePressIsItsAnswer() async throws {
        await programs.read()
        await computer.answer(with: .lost)
        await computer.set(["state": "failed", "reason_code": "disk_full"])
        await programs.install(.claudeCode)?.value
        #expect(state == .failed && programs.troubles.isEmpty)
        await programs.install(.claudeCode)?.value
        #expect(programs.troubles[.claudeCode] == .nothingStarted, "the same failure as before says nothing about this press")
    }

    @Test func aRequestThatNeverLeftIsntLookedFor() async throws {
        await programs.read()
        await computer.answer(with: .notSent)
        await programs.install(.claudeCode)?.value
        #expect(programs.troubles[.claudeCode] == .notSent)
        #expect(await computer.statusReads == 1)
    }

    /// The sheet is closed while the computer waits for "Verify it's you", and opened again.
    @Test func closingTheSheetEndsNothingAndOpeningItFindsTheSame() async throws {
        let gate = ConnectionLatch()
        await computer.holdInstalls(gate)
        let first = ProgramWatch(programs, .claudeCode)
        first.start()
        try await readTestProgress { first.isChecked }
        let press = try #require(programs.install(.claudeCode))
        try await readTestProgress { await computer.installs.count == 1 }
        first.stop()

        let second = ProgramWatch(programs, .claudeCode)
        second.start()
        defer { second.stop() }
        try await readTestProgress { second.isChecked }
        #expect(programs.isSending(.claudeCode) && programs.install(.claudeCode) == nil)
        await gate.release()
        await press.value
        #expect(state == .installing)
        #expect(await computer.installs.count == 1)
    }

    @Test func twoDevicesShareOneInstallation() async throws {
        await programs.read()
        // The other device's press isn't known here yet, so this one joins it.
        await computer.set(["state": "installing", "received_bytes": 84_000_000, "total_bytes": 231_000_000])
        await programs.install(.claudeCode)?.value
        #expect(state == .installing && programs.receivedBytes[.claudeCode] == 84_000_000)

        let other = ComputerPrograms(client: computer)
        await other.read()
        #expect(other.rows[.claudeCode]?.state == .installing)
        #expect(other.install(.claudeCode) == nil, "what runs already isn't asked for again")
    }

    /// The other device's installation also answers a press that was refused here.
    @Test func whatRunsSinceEndsAnEarlierRefusal() async throws {
        await programs.read()
        await computer.answer(with: .refused("busy"))
        await programs.install(.claudeCode)?.value
        #expect(programs.troubles[.claudeCode] == .refused(code: "busy", message: "words"))
        await computer.set(["state": "installing"])
        await programs.read()
        #expect(programs.troubles.isEmpty && state == .installing)
    }

    /// "Busy" is also what a computer answers while it still waits for the person. Only an answer there helps then.
    @Test(arguments: [("already_asking", true), ("too_many_questions", true), ("in_use", false)])
    func anEarlierQuestionIsNamed(_ reason: String, isQuestion: Bool) async throws {
        await programs.read()
        await computer.answer(with: .refused("busy", reason: reason))
        await programs.install(.claudeCode)?.value
        #expect(programs.troubles[.claudeCode] == (isQuestion ? .asksAlready : .refused(code: "busy", message: "words")))
        let page = ProgramPage(.claudeCode, on: "Studio", .init(row: programs.rows[.claudeCode], trouble: programs.troubles[.claudeCode]))
        #expect(page.paragraphs.first?.contains("earlier question") == isQuestion && page.buttons.map(\.action) == [.install, .close])
    }

    @Test(arguments: ["operator_declined", "operator_presence_unavailable", "operator_confirmation_busy"])
    func aNoIsNoFailure(_ code: String) async throws {
        await programs.read()
        await computer.answer(with: .refused(code))
        await programs.install(.claudeCode)?.value
        #expect(programs.troubles[.claudeCode] == .notVerified && state == .notInstalled)
        programs.forgetTrouble(.claudeCode)
        #expect(programs.troubles.isEmpty && programs.offersInstalling == true)
    }

    // MARK: What a computer offers

    @Test func aComputerWithoutTheOperationsIsAskedNothing() async {
        for offered in [Set<String>(), [FedOperation.harnessStatus.rawValue], [FedOperation.harnessInstall.rawValue]] {
            let computer = ProgramComputer(offered: offered)
            let programs = ComputerPrograms(client: computer)
            #expect(programs.offersInstalling == nil)
            #expect(await programs.read() == .notOffered)
            #expect(programs.offersInstalling == false && programs.rows.isEmpty)
            #expect(programs.install(.claudeCode) == nil)
            #expect(await computer.statusReads == 0)
        }
    }

    @Test func aPhoneThatIsntAdmittedIsOfferedNothing() async {
        await programs.read()
        #expect(programs.offersInstalling == true)
        await computer.refuseStatus("caller_forbidden")
        #expect(await programs.read() == .notOffered)
        #expect(programs.offersInstalling == false && programs.rows.isEmpty)
        await computer.refuseStatus(nil)
        await programs.read()
        #expect(programs.offersInstalling == true, "a computer may admit it later")
        await computer.answer(with: .refused("caller_forbidden"))
        await programs.install(.claudeCode)?.value
        #expect(programs.offersInstalling == false && programs.rows.isEmpty, "a refused press takes the offer away too")
    }

    @Test func anyOtherRefusalToReadSaysOnlyThatThereWasNoAnswer() async {
        await computer.refuseStatus("fed_target_unavailable")
        #expect(await programs.read() == .unanswered)
        #expect(programs.offersInstalling == nil && programs.isUnanswered)
    }

    // MARK: When it's read

    @Test func itIsReadEachSecondOnlyWhileSomethingRunsInSight() async throws {
        let watch = ProgramWatch(programs, .claudeCode)
        watch.start()
        try await readTestProgress { watch.isChecked }
        #expect(watch.state == .notInstalled)
        for _ in 0..<50 { await Task.yield() }
        #expect(!seconds.isWaiting && programs.offersInstalling == true)
        #expect(await computer.statusReads == 1, "nothing runs, so nothing is read again")

        await programs.install(.claudeCode)?.value
        try await readTestProgress { seconds.isWaiting }
        let before = await computer.statusReads
        await computer.set(["received_bytes": 84_000_000, "total_bytes": 231_000_000])
        seconds.tick()
        try await readTestProgress { programs.receivedBytes[.claudeCode] == 84_000_000 && seconds.isWaiting }
        #expect(await computer.statusReads == before + 1)

        // Every byte is there, and that isn't "ready" yet.
        await computer.set(["received_bytes": 231_000_000])
        seconds.tick()
        try await readTestProgress { programs.receivedBytes[.claudeCode] == 231_000_000 && seconds.isWaiting }
        #expect(watch.state == .installing)
        await computer.set(["state": "ready"])
        seconds.tick()
        try await readTestProgress { watch.state == .ready }
        for _ in 0..<50 { await Task.yield() }
        #expect(!seconds.isWaiting && programs.receivedBytes.isEmpty, "it's ready, so the reading ends")
        watch.stop()
        #expect(watch.state == nil, "what is known now may no longer hold when the place comes back")
    }

    @Test func theReadingEndsWhenThePlaceLeavesTheScreen() async throws {
        await computer.set(["state": "installing"])
        let watch = ProgramWatch(programs, .claudeCode)
        watch.start()
        try await readTestProgress { seconds.isWaiting }
        watch.stop()
        try await readTestProgress { !seconds.isWaiting }
        let reads = await computer.statusReads
        seconds.tick()
        for _ in 0..<50 { await Task.yield() }
        #expect(await computer.statusReads == reads)

        watch.start()
        try await readTestProgress { seconds.isWaiting }
        watch.setForeground(false)
        try await readTestProgress { !seconds.isWaiting }
        watch.setForeground(true)
        try await readTestProgress { seconds.isWaiting }
        watch.stop()
    }

    @Test func aWatchThatIsLetGoStopsReading() async throws {
        await computer.set(["state": "installing"])
        var watch: ProgramWatch? = ProgramWatch(programs, .claudeCode)
        watch?.start()
        try await readTestProgress { seconds.isWaiting }
        watch = nil
        #expect(watch == nil)
        try await readTestProgress { !seconds.isWaiting }
    }

    @Test func anInstallationOutOfSightIsntRead() async throws {
        await computer.set(["state": "installing"])
        let watch = ProgramWatch(programs, watching: [])
        watch.start()
        defer { watch.stop() }
        try await readTestProgress { watch.isChecked }
        for _ in 0..<50 { await Task.yield() }
        #expect(!seconds.isWaiting && state == .installing)
        watch.watched = [.claudeCode]
        try await readTestProgress { seconds.isWaiting }
        watch.watched = []
        seconds.tick()
        for _ in 0..<50 { await Task.yield() }
        #expect(!seconds.isWaiting)
    }

    /// A sheet over the page that opened it.
    @Test func twoPlacesReadOnceASecond() async throws {
        await computer.set(["state": "installing"])
        let page = ProgramWatch(programs, .claudeCode), sheet = ProgramWatch(programs, .claudeCode)
        page.start()
        try await readTestProgress { page.isChecked }
        sheet.start()
        try await readTestProgress { sheet.isChecked && seconds.waiters == 2 }
        let before = await computer.statusReads
        seconds.tick()
        try await readTestProgress { await computer.statusReads == before + 1 && seconds.isWaiting }
        for _ in 0..<50 { await Task.yield() }
        #expect(await computer.statusReads == before + 1)
        page.stop()
        // The place that stopped has to be gone. Otherwise the other one still leaves this second's read to it.
        try await readTestProgress { seconds.waiters == 1 }
        for _ in 0..<50 { await Task.yield() }
        seconds.tick()
        try await readTestProgress("the place that is left reads on") { await computer.statusReads == before + 2 }
        sheet.stop()
    }

    @Test func aRefusalIsFollowedByARead() async throws {
        let watch = ProgramWatch(programs, .claudeCode)
        watch.start()
        defer { watch.stop() }
        try await readTestProgress { watch.isChecked }
        await computer.answer(with: .refused("update_required"))
        await computer.set(["can_install": false])
        await programs.install(.claudeCode)?.value
        try await readTestProgress { programs.rows[.claudeCode]?.canInstall == false }
        #expect(await computer.statusReads == 2)
        #expect(programs.troubles[.claudeCode] == .refused(code: "update_required", message: "words"))
    }

    @Test func aComputerThatGoesAwayInTheMiddleIsAskedOnAndInstallsOnce() async throws {
        let watch = ProgramWatch(programs, .claudeCode)
        watch.start()
        defer { watch.stop() }
        try await readTestProgress { watch.isChecked }
        await programs.install(.claudeCode)?.value
        try await readTestProgress { seconds.isWaiting }
        await computer.go(away: true)
        seconds.tick()
        try await readTestProgress { programs.isUnanswered && seconds.isWaiting }
        #expect(state == .installing && watch.state == nil, "it isn't known to run, and not called failed either")
        await computer.go(away: false)
        await computer.set(["state": "ready"])
        seconds.tick()
        try await readTestProgress { watch.state == .ready }
        #expect(!programs.isUnanswered)
        #expect(await computer.installs.count == 1)
    }

    @Test func aReadFromBeforeTheAnswerDoesntTakeItBack() async throws {
        await programs.read()
        let gate = ConnectionLatch()
        await computer.holdNextStatus(gate)
        let old = Task { await programs.read() }
        try await readTestProgress { await computer.statusReads == 2 }
        await programs.install(.claudeCode)?.value
        #expect(state == .installing)
        await gate.release()
        _ = await old.value
        #expect(state == .installing)
    }

    // MARK: One object for each computer

    @Test func everyScreenSharesAComputersPrograms() throws {
        let key = UUID().uuidString
        defer { AppStores.current.computerPrograms[key] = nil }
        let client = ProgramComputer(computerID: key)
        let shared = ComputerPrograms.shared(by: client)
        #expect(ComputerPrograms.shared(by: client) === shared)
        #expect(ComputerPrograms.shared(by: ProgramComputer(computerID: key)) !== shared, "another connection starts anew")
        let unnamed = ProgramComputer()
        #expect(ComputerPrograms.shared(by: unnamed) !== ComputerPrograms.shared(by: unnamed))
    }
}
