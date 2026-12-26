import Foundation
import SubcFed
import Synchronization
import Testing
@testable import Alfonso

// MARK: - Support

/// A monotonic clock a test moves by hand. `advance` runs due callbacks in
/// deadline order on the main actor; `shift` only moves time, for a test hook
/// running off the main actor inside a paused operation. The relay's
/// parameter builder and the gate read the same instant through `read`.
@MainActor
final class ManualRelayClock: CallReportClock {
    private struct Entry {
        let id: Int
        let at: ContinuousClock.Instant
        let action: @MainActor () -> Void
        let timer: CallReportTimer
    }

    nonisolated let instant = Mutex(ContinuousClock.now)
    private var entries: [Entry] = []
    private var nextID = 0

    var now: ContinuousClock.Instant { read() }

    nonisolated func read() -> ContinuousClock.Instant { instant.withLock { $0 } }

    nonisolated var sendableNow: @Sendable () -> ContinuousClock.Instant { { self.read() } }

    nonisolated func shift(by duration: Duration) {
        instant.withLock { $0 += duration }
    }

    func schedule(at deadline: ContinuousClock.Instant, _ action: @escaping @MainActor () -> Void) -> CallReportTimer {
        let timer = CallReportTimer()
        nextID += 1
        entries.append(Entry(id: nextID, at: deadline, action: action, timer: timer))
        return timer
    }

    func advance(by duration: Duration) {
        let target = read() + duration
        while true {
            entries.removeAll { $0.timer.isCancelled }
            let due = entries.filter { $0.at <= target }
            guard let next = due.min(by: { ($0.at, $0.id) < ($1.at, $1.id) }) else { break }
            entries.removeAll { $0.id == next.id }
            instant.withLock { $0 = max($0, next.at) }
            next.action()
        }
        instant.withLock { $0 = target }
    }
}

/// Stands in for the vendor's events channel and records what it took.
@MainActor
final class FakeOutboundChannel: GeminiOutboundChannel {
    let outboundChannelID: GeminiOutboundChannelID
    let interactionID: String
    var isOpen = true
    var accepting = true
    private(set) var accepted: [Data] = []
    private(set) var rejections = 0
    private var writable: (@MainActor () -> Void)?

    init(id: UInt64, interactionID: String = RelayHarness.interactionID) {
        outboundChannelID = GeminiOutboundChannelID(value: id)
        self.interactionID = interactionID
    }

    var hasWritableHandler: Bool { writable != nil }

    func send(_ event: Data) -> GeminiOutboundSend {
        guard accepting, isOpen else {
            rejections += 1
            return .rejected
        }
        accepted.append(event)
        return .enqueued
    }

    func setWritableHandler(_ handler: (@MainActor () -> Void)?) {
        writable = handler
    }

    func signalWritable() {
        writable?()
    }

    func events() throws -> [FedJSONObject] {
        try accepted.map { try FedJSONObject(jsonData: $0) }
    }
}

/// One function_result read back from the channel's bytes.
struct SentFunctionResult: Equatable {
    let callID: String
    let name: String
    let isError: Bool
    let text: String

    init(callID: String, name: String, isError: Bool, text: String) {
        self.callID = callID
        self.name = name
        self.isError = isError
        self.text = text
    }

    /// Requires exactly the documented members, no more.
    init(_ object: FedJSONObject) throws {
        guard Set(object.keys) == ["event_type", "call_id", "name", "is_error", "result"],
              object["event_type"] == .string("function_result"),
              case let .string(callID)? = object["call_id"], case let .string(name)? = object["name"],
              case let .boolean(isError)? = object["is_error"], case let .object(result)? = object["result"],
              Set(result.keys) == ["text"], case let .string(text)? = result["text"] else {
            throw CallsStrictReply.malformed
        }
        self.init(callID: callID, name: name, isError: isError, text: text)
    }
}

/// A capability whose tool calls wait until the test answers them. It runs
/// the dispatch check before and after building the parameters, as the real
/// selected-session path does, and records only requests that passed both.
/// The real path is exercised separately against the loopback computer.
final class FakeToolComputer: GeminiCallCapability {
    enum ReadBack: Sendable {
        case unknown, reply(String), indeterminate, refused, notSent
    }

    private struct State {
        var sent: [FedJSONObject] = []
        var vetoes = 0
        var waiting: [CheckedContinuation<Result<ManagementTrackedReply, any Error>, Never>] = []
        var readBacks: [String] = []
        var readBack = ReadBack.unknown
        var sessionsReplaced: UInt64 = 0
    }

    private let firstProof: GeminiCatalogProof
    let pairingLifetime: PushPairingLifetime
    let accountDeletionGate: AccountDeletionGate
    private let state = Mutex(State())

    init(proof: GeminiCatalogProof, client: FedManagementClient) {
        firstProof = proof
        pairingLifetime = client.pairingLifetime
        accountDeletionGate = client.accountDeletionGate
    }

    var computerID: String? { "synthetic-computer" }
    var sent: [FedJSONObject] { state.withLock { $0.sent } }
    var vetoes: Int { state.withLock { $0.vetoes } }
    var waitingCount: Int { state.withLock { $0.waiting.count } }
    var readBacks: [String] { state.withLock { $0.readBacks } }

    /// The proof of the connection installed now.
    var proof: GeminiCatalogProof {
        GeminiCatalogProof(serial: firstProof.serial + state.withLock { $0.sessionsReplaced }, stamp: firstProof.stamp,
                           pairingGeneration: firstProof.pairingGeneration)
    }

    /// Another connection to the same computer takes this one's place.
    func replaceSession() { state.withLock { $0.sessionsReplaced += 1 } }

    func setReadBack(_ answer: ReadBack) { state.withLock { $0.readBack = answer } }

    func answerNext(_ result: Result<ManagementTrackedReply, any Error>) {
        let next = state.withLock { $0.waiting.isEmpty ? nil : $0.waiting.removeFirst() }
        guard let next else {
            Issue.record("no tool call is waiting for an answer")
            return
        }
        next.resume(returning: result)
    }

    func answerNext(result text: String, isError: Bool = false) {
        let body = try! FedJSONObject(["result": .string(text), "is_error": .boolean(isError)]).jsonData()
        answerNext(.success(ManagementTrackedReply(body: body, effect: "synthetic-effect")))
    }

    func checkAccount() throws {}
    func presenceSessionSerial() -> UInt64? { proof.serial }
    func proveGeminiCatalog() async -> GeminiCatalogProof? { proof }
    func installedGeminiOperation(method: String, proof: GeminiCatalogProof) async -> GeminiOperationKind? { .mutation }

    func callTracked(
        method: String, installedSerial: UInt64, requireCatalog: FedCatalogStamp,
        dispatchAllowed: @escaping @Sendable () -> Bool,
        makeParams: @escaping @Sendable () throws -> [String: any Sendable]
    ) async throws -> ManagementTrackedReply {
        let veto = ManagementTrackedCallError(effect: nil, underlying: UndispatchedCallError(ManagementDispatchVeto()))
        guard method == FedOperation.realtimeToolCall.rawValue, installedSerial == proof.serial,
              requireCatalog == proof.stamp, dispatchAllowed() else {
            state.withLock { $0.vetoes += 1 }
            throw veto
        }
        let params: [String: any Sendable]
        do { params = try makeParams() } catch {
            state.withLock { $0.vetoes += 1 }
            throw ManagementTrackedCallError(effect: nil, underlying: UndispatchedCallError(error))
        }
        guard dispatchAllowed() else {
            state.withLock { $0.vetoes += 1 }
            throw veto
        }
        let object = try FedJSONObject.snapshot(params)
        let result = await withCheckedContinuation { continuation in
            state.withLock {
                $0.sent.append(object)
                $0.waiting.append(continuation)
            }
        }
        return try result.get()
    }

    func installedSettledMutation(effect: String, method: String, timeout: Duration,
                                  installedSerial: UInt64) async -> SettledMutation {
        let answer = state.withLock {
            $0.readBacks.append(effect)
            return $0.readBack
        }
        switch answer {
        case .unknown: return .unknown(FedSettledOutcomeError.timedOut)
        case let .reply(text):
            return .reply(try! FedJSONObject(["result": .string(text), "is_error": .boolean(false)]).jsonData())
        case .indeterminate: return .indeterminate(FedSettledOutcomeError.unknownEffect)
        case .refused: return .refused(ManagementCallError(message: "Synthetic refusal", code: "invalid_params"))
        case .notSent: return .notSent(UndispatchedCallError(ManagementDispatchVeto()))
        }
    }

    func openGeminiWatch(params: [String: any Sendable], installedSerial: UInt64, requireCatalog: FedCatalogStamp,
                         dispatchAllowed: @escaping @Sendable () -> Bool) async throws -> any ManagementWatch {
        throw ManagementWatchEnd(reason: ManagementWatchEnd.sessionLost)
    }

    func reachabilityChanges(includeSessionReplacements: Bool, includeCatalogChanges: Bool) async -> AsyncStream<Void> {
        AsyncStream { $0.finish() }
    }

    func retryGeminiConnection() async {}
}

/// One call's relay wired the way the call owner wires it: decoded events in
/// delivery order, the real transcript assembler feeding the real report
/// queue first and then the relay, and one shared outbound queue.
@MainActor
final class RelayHarness {
    static let callID = "synthetic-relay-call"
    static let interactionID = "synthetic-interaction"

    let fixture: GeminiGateFixture
    let proof: GeminiCatalogProof
    let clock = ManualRelayClock()
    let budget: CallPayloadBudget
    let reportComputer = ReportComputerFake(callID: RelayHarness.callID)
    let reports: CallReportQueue
    let outbound: GeminiOutboundQueue
    let computer: FakeToolComputer
    let gate: GeminiGateState
    let relay: GeminiToolRelay
    let channel = FakeOutboundChannel(id: 1)
    private(set) var assembler: GeminiTranscriptAssembler
    private(set) var incompletes = 0
    private(set) var askChanges: [Bool] = []
    private var nextOrdinal: UInt64 = 1

    /// `real` sends tool calls through the loopback computer's selected
    /// session instead of the stand-in.
    static func make(budget: CallPayloadBudget = CallPayloadBudget(), confirmed: Bool = true,
                     real: Bool = false) async throws -> RelayHarness {
        let fixture = try await GeminiGateFixture.connected()
        let proof = try #require(await fixture.client.proveGeminiCatalog())
        let harness = try RelayHarness(fixture: fixture, proof: proof, budget: budget, real: real)
        if confirmed { harness.confirm() }
        return harness
    }

    private init(fixture: GeminiGateFixture, proof: GeminiCatalogProof, budget: CallPayloadBudget, real: Bool) throws {
        self.fixture = fixture
        self.proof = proof
        self.budget = budget
        assembler = GeminiTranscriptAssembler(budget: budget)
        reports = try CallReportQueue(callID: Self.callID, budget: budget, clock: clock,
                                      transport: reportComputer.transport)
        outbound = GeminiOutboundQueue(interactionID: Self.interactionID, budget: budget, clock: clock)
        computer = FakeToolComputer(proof: proof, client: fixture.client)
        gate = GeminiGateState(pairingLifetime: fixture.client.pairingLifetime, deadline: clock.read() + .seconds(3_600),
                               now: clock.sendableNow)
        gate.updateProof(proof, installedSerial: proof.serial)
        let capability: any GeminiCallCapability = real ? fixture.client : computer
        relay = GeminiToolRelay(callID: Self.callID, capability: capability, gate: gate,
                                budget: budget, reports: reports, outbound: outbound, clock: clock,
                                now: clock.sendableNow)
        relay.updateProof(proof)
        relay.onLocallyIncomplete = { [unowned self] in incompletes += 1 }
        relay.onAskOutstandingChange = { [unowned self] in askChanges.append($0) }
        outbound.attach(channel)
    }

    func confirm() {
        relay.confirmAttachment()
        outbound.confirmAttachment()
    }

    /// The phone is on another connection to the computer.
    func replaceConnection() {
        computer.replaceSession()
        gate.updateProof(computer.proof, installedSerial: computer.proof.serial)
        relay.updateProof(computer.proof)
    }

    func tearDown() async {
        relay.discard()
        outbound.close()
        reports.close()
        await fixture.client.disconnect()
    }

    // MARK: Events

    func event(_ kind: GeminiEvent.Kind, bytes: Int = 0) throws -> GeminiEvent {
        let reservation = try budget.reserve(.bytes(bytes), for: .decodedEvents)
        defer { nextOrdinal += 1 }
        return GeminiEvent(ordinal: nextOrdinal, receivedAt: clock.now, kind: kind, reservation: reservation)
    }

    private func transcript(_ phase: GeminiTranscriptEvent.Phase, _ id: String, _ source: GeminiTranscriptEvent.Source,
                            text: String? = nil) throws {
        let transcript = GeminiTranscriptEvent(
            phase: phase, transcriptID: GeminiTranscriptID(id), source: source,
            transcriptionType: phase == .delta ? .final : .absent, text: text, hasMalformedMember: false)
        let decoded = try event(.transcript(transcript), bytes: text?.utf8.count ?? 0)
        let update = assembler.apply(decoded)
        reports.applyTranscript(update.resolutions, openLines: assembler.openLines)
        relay.transcriptChanged(assembler)
    }

    func start(_ id: String, _ source: GeminiTranscriptEvent.Source = .user) throws {
        try transcript(.start, id, source)
    }

    func words(_ id: String, _ text: String, _ source: GeminiTranscriptEvent.Source = .unstated) throws {
        try transcript(.delta, id, source, text: text)
    }

    func stop(_ id: String, _ source: GeminiTranscriptEvent.Source = .unstated) throws {
        try transcript(.stop, id, source)
    }

    /// A whole intact line: start, final text and stop.
    func line(_ id: String, _ text: String, _ source: GeminiTranscriptEvent.Source = .user) throws {
        try start(id, source)
        try words(id, text)
        try stop(id)
    }

    func replacePeer() {
        let update = assembler.replacePeer()
        reports.applyTranscript(update.resolutions, openLines: assembler.openLines)
        relay.transcriptChanged(assembler)
    }

    func call(_ name: String, id: String, arguments: FedJSONObject = [:]) throws {
        relay.receive(try callEvent(name, id: id, arguments: arguments))
    }

    /// A decoded function call, holding its reservation, not yet delivered.
    func callEvent(_ name: String, id: String, arguments: FedJSONObject = [:]) throws -> GeminiEvent {
        let address = try #require(GeminiToolAddress(callID: .string(id), name: .string(name)))
        return try event(.functionCall(GeminiFunctionCall(address: address, arguments: arguments)),
                         bytes: try arguments.jsonData().count)
    }

    func rejectedCall(_ name: String, id: String, _ rejection: GeminiToolRejection) throws {
        let address = try #require(GeminiToolAddress(callID: .string(id), name: .string(name)))
        relay.receive(try event(.functionCallRejected(address, rejection)))
    }

    // MARK: Observations

    func results() throws -> [SentFunctionResult] {
        try channel.events().map(SentFunctionResult.init)
    }

    /// The transcript texts of every ordinary report the computer received,
    /// one array per report, in send order.
    func reportedLines() throws -> [[String]] {
        try reportComputer.reportSends.map { request in
            let params = try FedJSONObject.snapshot(request.params)
            guard case let .array(lines)? = params["transcript"] else { throw CallsStrictReply.malformed }
            return lines.compactMap { line in
                guard case let .object(object) = line, case let .string(text)? = object["text"] else { return nil }
                return text
            }
        }
    }

    func toolCallIDs() -> [String] {
        computer.sent.compactMap { if case let .string(id)? = $0["tool_call_id"] { id } else { nil } }
    }

    // MARK: Time

    /// Lets main-actor tasks and the stand-in computer's off-actor work run.
    func settle() async {
        for _ in 0..<5 {
            for _ in 0..<40 { await Task.yield() }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    func eventually(_ what: String, _ condition: () throws -> Bool) async {
        for _ in 0..<1_000 {
            if (try? condition()) == true { return }
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(2))
        }
        Issue.record("timed out waiting for \(what)")
    }

    func advance(_ seconds: Double) async {
        clock.advance(by: .milliseconds(Int64((seconds * 1_000).rounded())))
        await settle()
    }
}

private func expectExact(_ results: [SentFunctionResult], _ expected: [SentFunctionResult],
                         sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(results == expected, sourceLocation: sourceLocation)
    // String equality is canonical equivalence; the bytes must match exactly.
    #expect(results.map { Array($0.text.utf8) } == expected.map { Array($0.text.utf8) },
            sourceLocation: sourceLocation)
}

private func localRow(_ id: String, _ name: String, _ text: String) -> SentFunctionResult {
    SentFunctionResult(callID: id, name: name, isError: true, text: text)
}

private enum Row {
    static let unreachable = "The computer can't be reached right now."
    static let notConfirmed = "Delivery not confirmed."
    static let lostLine = "Not passed on: part of what the person said was lost. Ask them to say it again."
    static let lookupFailed = "The lookup failed."
    static let lookupTimedOut = "Lookup timed out. Offer to look into it properly instead."
    static let noAnswerNow = "Couldn't look for an answer just now. Check again in a moment."
    static let unavailable = "That tool isn't available."

    static func rejected(_ name: String) -> String {
        switch name {
        case "hand_off": notConfirmed
        case "ask": lookupFailed
        case "check_replies": noAnswerNow
        default: unavailable
        }
    }

    static func timedOut(_ name: String) -> String {
        switch name {
        case "hand_off": notConfirmed
        case "ask": lookupTimedOut
        case "check_replies": noAnswerNow
        default: unavailable
        }
    }
}

private func refusal() -> ManagementTrackedCallError {
    ManagementTrackedCallError(effect: "synthetic-effect",
                               underlying: ManagementCallError(message: "Synthetic refusal", code: "invalid_params"))
}

private func lostReply(effect: String? = "synthetic-lost-effect") -> ManagementTrackedCallError {
    ManagementTrackedCallError(effect: effect, underlying: FedFailure.disconnected)
}

private func notSent() -> ManagementTrackedCallError {
    ManagementTrackedCallError(effect: nil, underlying: UndispatchedCallError(FedFailure.disconnected))
}

// MARK: - Tests

/// One name of each kind the relay distinguishes: hand-off, ask, Duplex's look
/// for answers, and any other.
private let toolNames = ["hand_off", "ask", "check_replies", "invented_tool"]

@MainActor
@Suite(.serialized)
struct GeminiToolRelayTests {
    @Test(arguments: toolNames)
    func everyLocalRowIsAnExactFunctionResult(name: String) async throws {
        let h = try await RelayHarness.make()

        try h.rejectedCall(name, id: "rejected", .oversized)

        try h.call(name, id: "refused")
        await h.eventually("refused dispatch") { h.computer.waitingCount == 1 }
        h.computer.answerNext(.failure(refusal()))
        await h.eventually("refused result") { try h.results().count == 2 }

        try h.call(name, id: "malformed")
        await h.eventually("malformed dispatch") { h.computer.waitingCount == 1 }
        h.computer.answerNext(.success(ManagementTrackedReply(body: Data(#"{"result":"No flag"}"#.utf8), effect: "e")))
        await h.eventually("malformed result") { try h.results().count == 3 }

        try h.call(name, id: "unsent")
        await h.eventually("unsent dispatch") { h.computer.waitingCount == 1 }
        h.computer.answerNext(.failure(notSent()))
        await h.settle()
        await h.advance(4.9)
        #expect(try h.results().count == 3)
        await h.advance(0.1)
        await h.eventually("unsent result") { try h.results().count == 4 }

        try h.call(name, id: "late")
        await h.eventually("late dispatch") { h.computer.waitingCount == 1 }
        await h.advance(15)

        expectExact(try h.results(), [
            localRow("rejected", name, Row.rejected(name)),
            localRow("refused", name, Row.rejected(name)),
            localRow("malformed", name, Row.rejected(name)),
            localRow("unsent", name, Row.unreachable),
            localRow("late", name, Row.timedOut(name)),
        ])
        #expect(h.toolCallIDs() == ["refused", "malformed", "unsent", "late"])
        h.computer.answerNext(result: "Too late")
        await h.settle()
        #expect(try h.results().count == 5)
        await h.tearDown()
    }

    @Test(arguments: toolNames)
    func noReachableComputerAnswersAfterFiveSecondsWithoutForwarding(name: String) async throws {
        let h = try await RelayHarness.make()
        h.relay.updateProof(nil)
        try h.call(name, id: "offline")
        await h.settle()
        await h.advance(4.9)
        #expect(try h.results().isEmpty)
        await h.advance(0.1)
        expectExact(try h.results(), [localRow("offline", name, Row.unreachable)])
        #expect(h.computer.sent.isEmpty)
        #expect(h.computer.vetoes == 0)
        await h.tearDown()
    }

    @Test func gateVetoBeforeTheWriteIsUnreachableAndNeverSent() async throws {
        let h = try await RelayHarness.make()
        h.gate.close()
        try h.call("ask", id: "vetoed")
        await h.settle()
        await h.advance(5)
        await h.eventually("veto result") { try h.results().count == 1 }
        expectExact(try h.results(), [localRow("vetoed", "ask", Row.unreachable)])
        #expect(h.computer.sent.isEmpty)
        #expect(h.computer.vetoes == 1)
        await h.tearDown()
    }

    @Test func computerAnswerIsPassedOnExactlyWithTheOriginalAddress() async throws {
        let h = try await RelayHarness.make()
        let arguments: FedJSONObject = ["question": .string("Ist das fertig? ✓"), "share": .number(0.5),
                                        "count": .integer(0), "flag": .boolean(false)]
        try h.call("ask", id: "ask-1", arguments: arguments)
        await h.eventually("dispatch") { h.computer.waitingCount == 1 }
        let sent = try #require(h.computer.sent.first)
        #expect(Set(sent.keys) == ["call_id", "tool_call_id", "name", "arguments", "elapsed_ms"])
        #expect(sent["call_id"] == .string(RelayHarness.callID))
        #expect(sent["tool_call_id"] == .string("ask-1"))
        #expect(sent["name"] == .string("ask"))
        #expect(sent["arguments"] == .object(arguments))
        #expect(sent["elapsed_ms"] == .integer(0))
        #expect(h.relay.isAskOutstanding)

        h.computer.answerNext(result: "The release is ready. ✓", isError: false)
        await h.eventually("result") { try h.results().count == 1 }
        expectExact(try h.results(), [SentFunctionResult(callID: "ask-1", name: "ask", isError: false,
                                                         text: "The release is ready. ✓")])
        #expect(!h.relay.isAskOutstanding)
        #expect(h.askChanges == [true, false])
        await h.tearDown()
    }

    @Test func handOffResultsAreNeverInterpreted() async throws {
        let h = try await RelayHarness.make()
        let answers: [(String, Bool)] = [
            ("Passed on. The answer will be read out on this call when it comes.", false),
            ("Nothing new to pass on.", false),
            ("Delivery failed.", true),
        ]
        for (index, answer) in answers.enumerated() {
            try h.call("hand_off", id: "hand-off-\(index)")
            await h.eventually("dispatch \(index)") { h.computer.waitingCount == 1 }
            h.computer.answerNext(result: answer.0, isError: answer.1)
            await h.eventually("result \(index)") { try h.results().count == index + 1 }
        }
        expectExact(try h.results(), answers.enumerated().map {
            SentFunctionResult(callID: "hand-off-\($0.offset)", name: "hand_off", isError: $0.element.1, text: $0.element.0)
        })
        #expect(h.askChanges.isEmpty)
        await h.tearDown()
    }

    @Test func repeatsShareTheFirstCallAndGetNoSecondDispatchOrResult() async throws {
        let h = try await RelayHarness.make()
        try h.call("ask", id: "same", arguments: ["question": .string("first")])
        await h.eventually("dispatch") { h.computer.waitingCount == 1 }
        try h.call("ask", id: "same", arguments: ["question": .string("first")])
        try h.call("ask", id: "same", arguments: ["question": .string("changed")])
        try h.call("hand_off", id: "same")
        await h.settle()
        #expect(h.computer.sent.count == 1)
        h.computer.answerNext(result: "Answer")
        await h.eventually("result") { try h.results().count == 1 }
        try h.call("ask", id: "same", arguments: ["question": .string("after")])
        await h.settle()
        #expect(h.computer.sent.count == 1)
        expectExact(try h.results(), [SentFunctionResult(callID: "same", name: "ask", isError: false, text: "Answer")])
        await h.tearDown()
    }

    @Test func unaddressableCallsGetNoForwardAndNoReply() async throws {
        let h = try await RelayHarness.make()
        #expect(GeminiToolAddress(callID: .string(String(repeating: "i", count: 257)), name: .string("ask")) == nil)
        #expect(GeminiToolAddress(callID: .string(""), name: .string("ask")) == nil)
        #expect(GeminiToolAddress(callID: .string("id"), name: .string("")) == nil)
        #expect(GeminiToolAddress(callID: .integer(7), name: .string("ask")) == nil)
        h.relay.receive(try h.event(.functionCallUnaddressable))
        try h.call("ask", id: String(repeating: "i", count: 256))
        await h.eventually("dispatch") { h.computer.waitingCount == 1 }
        h.computer.answerNext(result: "Answer")
        await h.eventually("result") { try h.results().count == 1 }
        #expect(h.computer.sent.count == 1)
        #expect(h.budget.used(by: .decodedEvents) == .zero)
        await h.tearDown()
    }

    @Test func oversizedParamsWithSmallArgumentsAreNeverForwarded() async throws {
        let h = try await RelayHarness.make()
        let name = String(repeating: "n", count: GeminiCallWire.paramsByteLimit)
        try h.call(name, id: "long-name")
        await h.settle()
        #expect(h.computer.sent.isEmpty)
        #expect(h.computer.vetoes == 0)
        expectExact(try h.results(), [localRow("long-name", name, Row.unavailable)])
        await h.tearDown()
    }

    @Test func expiredDeadlineWinsAndALateAnswerAddsNothing() async throws {
        let h = try await RelayHarness.make()
        try h.call("ask", id: "slow")
        await h.eventually("dispatch") { h.computer.waitingCount == 1 }
        await h.advance(14.999)
        #expect(try h.results().isEmpty)
        await h.advance(0.001)
        expectExact(try h.results(), [localRow("slow", "ask", Row.lookupTimedOut)])
        h.computer.answerNext(result: "Late answer")
        await h.settle()
        #expect(try h.results().count == 1)
        #expect(h.computer.sent.count == 1)
        #expect(h.computer.readBacks.isEmpty)
        await h.tearDown()
    }

    @Test func lostReplyRecoveredBeforeTheDeadlineUsesTheAnswer() async throws {
        let h = try await RelayHarness.make()
        h.computer.setReadBack(.reply("Recovered answer"))
        try h.call("ask", id: "lost")
        await h.eventually("dispatch") { h.computer.waitingCount == 1 }
        h.computer.answerNext(.failure(lostReply()))
        await h.eventually("result") { try h.results().count == 1 }
        expectExact(try h.results(), [SentFunctionResult(callID: "lost", name: "ask", isError: false,
                                                         text: "Recovered answer")])
        #expect(h.computer.readBacks == ["synthetic-lost-effect"])
        #expect(h.computer.sent.count == 1)
        await h.tearDown()
    }

    // MARK: Another connection in the middle of a call

    /// The person's phone changes its connection while the computer works on
    /// the question. The answer went to the old connection and is lost.
    @Test(arguments: toolNames, [true, false])
    func aCallLostWithItsConnectionIsAskedAgainOnTheNextOne(name: String, connectsFirst: Bool) async throws {
        let h = try await RelayHarness.make()
        let arguments: FedJSONObject = ["question": .string("Is it done?")]
        try h.call(name, id: "lost", arguments: arguments)
        await h.eventually("dispatch") { h.computer.waitingCount == 1 }
        await h.advance(4)
        // The phone can be on the next connection before it learns that the
        // reply was lost, or after.
        if connectsFirst { h.replaceConnection() }
        h.computer.answerNext(.failure(lostReply()))
        await h.settle()
        if !connectsFirst { h.replaceConnection() }
        await h.eventually("second dispatch") { h.computer.waitingCount == 1 }
        let (first, second) = (h.computer.sent[0], h.computer.sent[1])
        #expect(h.computer.sent.count == 2)
        for member in ["call_id", "tool_call_id", "name", "arguments"] { #expect(first[member] == second[member]) }
        #expect(second["elapsed_ms"] == .integer(4_000))
        h.computer.answerNext(result: "It is done.")
        await h.eventually("result") { try h.results().count == 1 }
        await h.advance(30)
        expectExact(try h.results(), [SentFunctionResult(callID: "lost", name: name, isError: false, text: "It is done.")])
        #expect(h.computer.sent.count == 2)
        await h.tearDown()
    }

    @Test func aLostCallIsAskedAgainOncePerConnectionAndNeverAfterItsDeadline() async throws {
        let h = try await RelayHarness.make()
        try h.call("ask", id: "lost")
        for count in 1...3 {
            await h.eventually("dispatch \(count)") { h.computer.waitingCount == 1 }
            h.computer.answerNext(.failure(lostReply()))
            await h.settle()
            // The same connection with a newer catalog is no reason to repeat.
            h.relay.updateProof(h.computer.proof)
            await h.settle()
            #expect(h.computer.sent.count == count)
            if count < 3 { h.replaceConnection() }
        }
        await h.advance(15)
        expectExact(try h.results(), [localRow("lost", "ask", Row.lookupTimedOut)])
        h.replaceConnection()
        await h.settle()
        #expect(h.computer.sent.count == 3)
        await h.tearDown()
    }

    /// The computer has given the Fonso's answer out to a check whose reply was lost, and the phone was away for the rest of
    /// the 15 seconds. The next check would hear "No answer yet.", so it gets the first one's answer.
    @Test func anAnswerThatACheckLostGoesToTheVoicesNextCheck() async throws {
        let h = try await RelayHarness.make()
        try h.call("check_replies", id: "c1")
        await h.eventually("dispatch") { h.computer.waitingCount == 1 }
        h.computer.answerNext(.failure(lostReply(effect: nil)))
        await h.settle()
        await h.advance(40)
        let told = localRow("c1", "check_replies", "Couldn't look for an answer just now. Check again in a moment.")
        expectExact(try h.results(), [told])
        h.replaceConnection()
        await h.eventually("second dispatch") { h.computer.waitingCount == 1 }
        #expect(h.toolCallIDs() == ["c1", "c1"])
        #expect(h.computer.sent[1]["elapsed_ms"] == .integer(40_000))
        h.computer.answerNext(result: "The release is ready.")
        await h.settle()
        expectExact(try h.results(), [told])

        try h.call("check_replies", id: "c2")
        let given = SentFunctionResult(callID: "c2", name: "check_replies", isError: false, text: "The release is ready.")
        await h.eventually("the kept answer") { try h.results().count == 2 }
        expectExact(try h.results(), [told, given])
        #expect(h.toolCallIDs() == ["c1", "c1"], "the computer isn't asked for it")
        // It was given once. The next check asks the computer again.
        try h.call("check_replies", id: "c3")
        await h.eventually("third dispatch") { h.toolCallIDs() == ["c1", "c1", "c3"] }
        await h.tearDown()
    }

    /// Without another connection the first request can still be answered late, or its recorded outcome read back.
    @Test(arguments: ["late reply", "read back", "late error", "refused"])
    func whatACheckHearsLate(_ way: String) async throws {
        let h = try await RelayHarness.make()
        try h.call("check_replies", id: "c1")
        await h.eventually("dispatch") { h.computer.waitingCount == 1 }
        if way == "read back" {
            h.computer.answerNext(.failure(lostReply()))
            await h.settle()
        }
        await h.advance(16)
        #expect(try h.results().count == 1)
        switch way {
        case "late reply": h.computer.answerNext(result: "Step 2 of 3. No answer yet.")
        case "read back":
            h.computer.setReadBack(.reply("Step 2 of 3. No answer yet."))
            await h.advance(10)
        case "late error": h.computer.answerNext(result: "timed out", isError: true)
        default: h.computer.answerNext(.failure(refusal()))
        }
        await h.settle()
        #expect(try h.results().count == 1)
        try h.call("check_replies", id: "c2")
        if ["late reply", "read back"].contains(way) {
            await h.eventually("the kept answer") { try h.results().count == 2 }
            #expect(try h.results().last == SentFunctionResult(callID: "c2", name: "check_replies", isError: false,
                                                               text: "Step 2 of 3. No answer yet."))
            #expect(h.toolCallIDs() == ["c1"])
        } else {
            await h.eventually("second dispatch") { h.toolCallIDs() == ["c1", "c2"] }
        }
        await h.tearDown()
    }

    /// A check that is at the computer when an older one's answer comes gets its own answer. The older one waits for the next.
    @Test func aCheckThatIsUnderWayKeepsItsOwnAnswer() async throws {
        let h = try await RelayHarness.make()
        try h.call("check_replies", id: "c1")
        await h.eventually("dispatch") { h.computer.waitingCount == 1 }
        h.computer.answerNext(.failure(lostReply(effect: nil)))
        await h.advance(16)
        try h.call("check_replies", id: "c2")
        await h.eventually("c2") { h.computer.waitingCount == 1 }
        h.replaceConnection()
        await h.eventually("c1 again") { h.computer.waitingCount == 2 }
        h.computer.answerNext(result: "No answer yet.")
        h.computer.answerNext(result: "The release is ready.")
        await h.eventually("c2's own") { try h.results().count == 2 }
        #expect(try h.results().last?.text == "No answer yet.")
        try h.call("check_replies", id: "c3")
        await h.eventually("the kept answer") { try h.results().count == 3 }
        #expect(try h.results().last == SentFunctionResult(callID: "c3", name: "check_replies", isError: false,
                                                           text: "The release is ready."))
        #expect(h.toolCallIDs() == ["c1", "c2", "c1"])
        await h.tearDown()
    }

    /// A repeat that never left says nothing about the first request, which
    /// may still be running: the hand-off keeps its barrier.
    @Test func aRepeatThatNeverLeftLeavesTheFirstRequestOpen() async throws {
        let h = try await RelayHarness.make()
        try h.call("hand_off", id: "h1")
        await h.eventually("dispatch") { h.computer.waitingCount == 1 }
        h.computer.answerNext(.failure(lostReply()))
        await h.settle()
        h.replaceConnection()
        await h.eventually("second dispatch") { h.computer.waitingCount == 1 }
        h.computer.answerNext(.failure(notSent()))
        await h.settle()
        try h.call("hand_off", id: "h2")
        await h.settle()
        #expect(try h.results().isEmpty)
        #expect(h.toolCallIDs() == ["h1", "h1"])
        h.computer.setReadBack(.reply("Passed on."))
        await h.advance(10)
        await h.eventually("h2 dispatch") { h.toolCallIDs() == ["h1", "h1", "h2"] }
        expectExact(try h.results(), [SentFunctionResult(callID: "h1", name: "hand_off", isError: false, text: "Passed on.")])
        h.computer.answerNext(result: "Passed on.")
        await h.eventually("h2 result") { try h.results().count == 2 }
        await h.tearDown()
    }

    @Test(arguments: toolNames)
    func aCallMadeBetweenTwoConnectionsWaitsForTheNextOne(name: String) async throws {
        let h = try await RelayHarness.make()
        h.relay.updateProof(nil)
        try h.call(name, id: "between")
        await h.advance(4)
        #expect(try h.results().isEmpty)
        #expect(h.computer.sent.isEmpty)
        h.replaceConnection()
        await h.eventually("dispatch") { h.computer.waitingCount == 1 }
        #expect(h.computer.sent[0]["elapsed_ms"] == .integer(4_000))
        await h.advance(2)
        #expect(try h.results().isEmpty, "the wait for a connection is over")
        h.computer.answerNext(result: "Answer")
        await h.eventually("result") { try h.results().count == 1 }
        expectExact(try h.results(), [SentFunctionResult(callID: "between", name: name, isError: false, text: "Answer")])
        await h.tearDown()
    }

    @Test func unknownReadBackLeavesTheResultToTheDeadline() async throws {
        let h = try await RelayHarness.make()
        try h.call("ask", id: "lost")
        await h.eventually("dispatch") { h.computer.waitingCount == 1 }
        h.computer.answerNext(.failure(lostReply()))
        await h.settle()
        #expect(try h.results().isEmpty)
        await h.advance(10)
        #expect(h.computer.readBacks.count == 2)
        await h.advance(5)
        expectExact(try h.results(), [localRow("lost", "ask", Row.lookupTimedOut)])
        await h.advance(30)
        // Nothing depends on a late outcome of an ask, so read-back stops.
        #expect(h.computer.readBacks.count == 2)
        #expect(h.computer.sent.count == 1)
        await h.tearDown()
    }

    @Test func deadlineBeforeConfirmationGivesOneHeldTimeoutRow() async throws {
        let h = try await RelayHarness.make(confirmed: false)
        await h.advance(1)
        try h.call("ask", id: "early")
        await h.advance(10)
        try h.call("ask", id: "early")
        await h.advance(5)
        #expect(h.computer.sent.isEmpty)
        #expect(h.channel.accepted.isEmpty)
        await h.advance(2)
        h.confirm()
        await h.settle()
        expectExact(try h.results(), [localRow("early", "ask", Row.lookupTimedOut)])
        #expect(h.computer.sent.isEmpty)
        h.confirm()
        await h.settle()
        #expect(h.channel.accepted.count == 1)
        await h.tearDown()
    }

    @Test func abortBeforeConfirmationEnqueuesNothing() async throws {
        let h = try await RelayHarness.make(confirmed: false)
        try h.call("ask", id: "early")
        try h.call("hand_off", id: "hand-off")
        await h.advance(16)
        h.relay.close()
        h.outbound.close()
        h.outbound.confirmAttachment()
        await h.settle()
        #expect(h.channel.accepted.isEmpty)
        #expect(h.computer.sent.isEmpty)
        #expect(h.budget.used(by: .waitingResults) == .zero)
        await h.tearDown()
    }

    @Test func callReceivedBeforeConfirmationIsSentAfterItWithItsOriginalReceipt() async throws {
        let h = try await RelayHarness.make(confirmed: false)
        try h.call("ask", id: "buffered")
        await h.advance(4.25)
        #expect(h.computer.sent.isEmpty)
        h.confirm()
        await h.eventually("dispatch") { h.computer.waitingCount == 1 }
        #expect(h.computer.sent.first?["elapsed_ms"] == .integer(4_250))
        await h.advance(10.75)
        expectExact(try h.results(), [localRow("buffered", "ask", Row.lookupTimedOut)])
        h.computer.answerNext(result: "Late")
        await h.tearDown()
    }

    @Test func endSendsNoResultAndCancelsPendingCalls() async throws {
        let h = try await RelayHarness.make()
        try h.call("ask", id: "pending")
        await h.eventually("dispatch") { h.computer.waitingCount == 1 }
        #expect(h.relay.isAskOutstanding)
        h.relay.close()
        #expect(!h.relay.isAskOutstanding)
        try h.call("ask", id: "after-end")
        h.computer.answerNext(result: "Answer")
        await h.advance(20)
        #expect(h.channel.accepted.isEmpty)
        #expect(h.computer.sent.count == 1)
        await h.tearDown()
    }

    @Test func ledgerOverflowEndsLocallyIncompleteWithoutEvictingAnEntry() async throws {
        let budget = CallPayloadBudget(limit: CallPayloadAmount(bytes: 1 << 24, batches: 1_024, ledgerEntries: 2))
        let h = try await RelayHarness.make(budget: budget)
        h.relay.updateProof(nil)
        try h.call("ask", id: "one")
        try h.call("ask", id: "two")
        await h.settle()
        await h.advance(5)
        #expect(try h.results().count == 2)
        // Decoded while the budget still has room: once it overflows, no new
        // event can be decoded, so a repeat that arrives later is one that was
        // already queued.
        let repeated = try h.callEvent("ask", id: "one")
        try h.call("ask", id: "three")
        await h.settle()
        #expect(h.incompletes == 1)
        #expect(try h.results().count == 2)
        #expect(budget.used(by: .toolLedger).ledgerEntries == 2)
        h.relay.receive(repeated)
        await h.settle()
        #expect(try h.results().count == 2)
        #expect(h.computer.sent.isEmpty)
        await h.tearDown()
    }

    // MARK: Hand-offs

    @Test func handOffWaitsForAnEarlierUnacknowledgedReport() async throws {
        let h = try await RelayHarness.make()
        h.reportComputer.manual = true
        try h.line("a", "Line A")
        await h.advance(10)
        #expect(h.reportComputer.waitingSendCount == 1)
        try h.call("hand_off", id: "h1")
        await h.settle()
        #expect(h.computer.sent.isEmpty)
        h.reportComputer.completeNext(.reply(Data(#"{"acked_seq":1}"#.utf8)))
        await h.eventually("dispatch") { h.computer.sent.count == 1 }
        #expect(try h.reportedLines() == [["Line A"]])
        h.computer.answerNext(result: "Passed on.")
        await h.eventually("result") { try h.results().count == 1 }
        await h.tearDown()
    }

    @Test func onlyLinesStartedBeforeTheCutGoWithTheHandOff() async throws {
        let h = try await RelayHarness.make()
        try h.start("a")
        try h.words("a", "Line A")
        try h.call("hand_off", id: "h1")
        try h.line("b", "Line B")
        await h.settle()
        #expect(h.computer.sent.isEmpty)
        try h.stop("a")
        await h.eventually("dispatch") { h.computer.sent.count == 1 }
        #expect(try h.reportedLines() == [["Line A"]])
        h.computer.answerNext(result: "Passed on.")
        await h.eventually("result") { try h.results().count == 1 }
        await h.advance(10)
        #expect(try h.reportedLines() == [["Line A"], ["Line B"]])
        await h.tearDown()
    }

    @Test func conflictingStopAfterTheCutMakesZeroWrites() async throws {
        let h = try await RelayHarness.make()
        try h.start("a", .model)
        try h.words("a", "Line A")
        try h.call("hand_off", id: "h1")
        try h.stop("a", .user)
        await h.advance(20)
        #expect(h.computer.sent.isEmpty)
        #expect(h.reportComputer.sent.isEmpty)
        expectExact(try h.results(), [localRow("h1", "hand_off", Row.lostLine)])
        await h.tearDown()
    }

    @Test func consistentModelStopAfterTheCutIsDispatched() async throws {
        let h = try await RelayHarness.make()
        try h.start("a", .model)
        try h.words("a", "Line A")
        try h.call("hand_off", id: "h1")
        await h.settle()
        #expect(h.computer.sent.isEmpty)
        try h.stop("a", .model)
        await h.eventually("dispatch") { h.computer.sent.count == 1 }
        // A voice line is no person-line debt, so nothing had to be acknowledged first.
        #expect(h.reportComputer.sent.isEmpty)
        h.computer.answerNext(result: "Nothing new to pass on.")
        await h.eventually("result") { try h.results().count == 1 }
        await h.tearDown()
    }

    @Test func lineStillOpenAtTheDeadlineJoinsTheNextHandOffInStartOrder() async throws {
        let h = try await RelayHarness.make()
        try h.start("a")
        try h.words("a", "Line A")
        try h.call("hand_off", id: "h1")
        try h.line("b", "Line B")
        await h.advance(15)
        expectExact(try h.results(), [localRow("h1", "hand_off", Row.notConfirmed)])
        #expect(h.computer.sent.isEmpty)
        #expect(h.reportComputer.sent.isEmpty)
        try h.stop("a")
        try h.call("hand_off", id: "h2")
        await h.eventually("dispatch") { h.computer.sent.count == 1 }
        #expect(try h.reportedLines() == [["Line A", "Line B"]])
        #expect(h.toolCallIDs() == ["h2"])
        h.computer.answerNext(result: "Passed on.")
        await h.eventually("result") { try h.results().count == 2 }
        await h.tearDown()
    }

    @Test func eachHandOffCarriesExactlyItsOwnLinesWithDelayedAcks() async throws {
        let h = try await RelayHarness.make()
        h.reportComputer.manual = true
        try h.line("a", "Line A")
        try h.call("hand_off", id: "h1")
        try h.line("b", "Line B")
        try h.call("hand_off", id: "h2")
        await h.settle()
        #expect(h.reportComputer.waitingSendCount == 1)
        #expect(try h.reportedLines() == [["Line A"]])
        #expect(h.computer.sent.isEmpty)
        h.reportComputer.completeNext(.reply(Data(#"{"acked_seq":1}"#.utf8)))
        await h.eventually("h1 dispatch") { h.computer.sent.count == 1 }
        await h.settle()
        #expect(h.reportComputer.sent.count == 1)
        h.computer.answerNext(result: "Passed on.")
        await h.eventually("second report") { h.reportComputer.waitingSendCount == 1 }
        #expect(try h.reportedLines() == [["Line A"], ["Line B"]])
        #expect(h.computer.sent.count == 1)
        h.reportComputer.completeNext(.reply(Data(#"{"acked_seq":2}"#.utf8)))
        await h.eventually("h2 dispatch") { h.computer.sent.count == 2 }
        #expect(h.toolCallIDs() == ["h1", "h2"])
        h.computer.answerNext(result: "Passed on.")
        await h.eventually("results") { try h.results().count == 2 }
        await h.tearDown()
    }

    @Test func unresolvedSendKeepsTheBarrierUntilADefinitiveReadBack() async throws {
        let h = try await RelayHarness.make()
        try h.line("a", "Line A")
        try h.call("hand_off", id: "h1")
        await h.eventually("h1 dispatch") { h.computer.waitingCount == 1 }
        h.computer.answerNext(.failure(lostReply()))
        try h.line("b", "Line B")
        await h.advance(15)
        expectExact(try h.results(), [localRow("h1", "hand_off", Row.notConfirmed)])

        // A later hand-off is blocked and later person lines stay held.
        try h.call("hand_off", id: "h2")
        await h.advance(15)
        #expect(h.toolCallIDs() == ["h1"])
        #expect(try h.results().last == localRow("h2", "hand_off", Row.notConfirmed))
        #expect(try h.reportedLines() == [["Line A"]])
        #expect(h.reports.heldLineCountForTesting == 1)
        let unknownReadBacks = h.computer.readBacks.count
        #expect(unknownReadBacks >= 2)

        h.computer.setReadBack(.reply("Passed on."))
        await h.advance(10)
        // The late settlement releases the barrier, with no second result or send.
        #expect(try h.results().count == 2)
        #expect(h.reports.heldLineCountForTesting == 0)
        try h.call("hand_off", id: "h3")
        await h.eventually("h3 dispatch") { h.computer.sent.count == 2 }
        #expect(try h.reportedLines() == [["Line A"], ["Line B"]])
        #expect(h.toolCallIDs() == ["h1", "h3"])
        h.computer.answerNext(result: "Passed on.")
        await h.eventually("h3 result") { try h.results().count == 3 }
        await h.tearDown()
    }

    /// A line without a speaker can be the person's. The voice hears that it's
    /// lost and has the person say it again, and that goes out with the next one.
    @Test func aLostLineStopsOnlyTheNextHandOff() async throws {
        let h = try await RelayHarness.make()
        try h.line("a", "Line A")
        try h.call("hand_off", id: "h0")
        try h.start("b", .unstated)
        try h.words("b", "Line B")
        try h.stop("b")
        await h.eventually("h0 dispatch") { h.computer.sent.count == 1 }
        h.computer.answerNext(result: "Passed on.")
        await h.eventually("h0 result") { try h.results().count == 1 }

        try h.call("hand_off", id: "h1")
        h.replacePeer()
        try h.line("c", "Line C")
        try h.call("hand_off", id: "h2")
        await h.eventually("h2 dispatch") { h.computer.sent.count == 2 }
        h.computer.answerNext(result: "Passed on.")
        await h.eventually("h2 result") { try h.results().count == 3 }
        #expect(h.toolCallIDs() == ["h0", "h2"])
        expectExact(try h.results(), [
            SentFunctionResult(callID: "h0", name: "hand_off", isError: false, text: "Passed on."),
            localRow("h1", "hand_off", Row.lostLine),
            SentFunctionResult(callID: "h2", name: "hand_off", isError: false, text: "Passed on."),
        ])
        #expect(try h.reportedLines().flatMap { $0 } == ["Line A", "Line C"])
        await h.tearDown()
    }

    // MARK: Real selected session

    @Test func elapsedTimeIncludesThePauseInsideTheRealPreparation() async throws {
        let h = try await RelayHarness.make(confirmed: false, real: true)
        try h.call("ask", id: "timed")
        await h.advance(1.25)
        let clock = h.clock
        await h.fixture.client.setBeforeTrackedSendForTesting { _ in clock.shift(by: .milliseconds(2_345)) }
        h.confirm()
        await h.eventually("result") { try h.results().count == 1 }
        let request = try #require(await h.fixture.peer.requests.first)
        #expect(request.method == "realtime.tool_call")
        #expect(request.params["elapsed_ms"] == .integer(3_595))
        #expect(request.params["tool_call_id"] == .string("timed"))
        expectExact(try h.results(), [SentFunctionResult(callID: "timed", name: "ask", isError: false,
                                                         text: "Synthetic result")])
        #expect(h.fixture.dials.count == 0)
        await h.tearDown()
    }

    @Test func pausedWriterPastTheDeadlineOnlyVetoes() async throws {
        let h = try await RelayHarness.make(real: true)
        let clock = h.clock
        try await GeminiTrackedPreparation.$submissionForTesting.withValue({
            client, target, method, params, stamp, check in
            #expect(params["elapsed_ms"] == .integer(0))
            clock.shift(by: .seconds(15))
            return try await GeminiTrackedPreparation.submitToSDK(client, target, method, params, stamp, check)
        }) {
            try h.call("ask", id: "stuck")
            await h.eventually("result") { try h.results().count == 1 }
        }
        #expect(await h.fixture.peer.requests.isEmpty)
        expectExact(try h.results(), [localRow("stuck", "ask", Row.lookupTimedOut)])
        #expect(h.fixture.dials.count == 0)
        await h.tearDown()
    }

    @Test func noncooperativeReplyGetsTheLocalResultAndHoldsTheBarrier() async throws {
        let h = try await RelayHarness.make(real: true)
        let (release, releaser) = AsyncStream<Void>.makeStream()
        await h.fixture.peer.setBeforeReply { for await _ in release {} }
        try h.call("hand_off", id: "h1")
        await peerRequests(h, count: 1)
        await h.advance(15)
        expectExact(try h.results(), [localRow("h1", "hand_off", Row.notConfirmed)])

        // The send may have happened, so a later hand-off is not sent.
        try h.call("hand_off", id: "h2")
        await h.advance(15)
        #expect(await h.fixture.peer.requests.count == 1)
        #expect(try h.results().last == localRow("h2", "hand_off", Row.notConfirmed))

        // The late answer settles it: the barrier lifts, with no second
        // result for it and nothing sent again.
        releaser.finish()
        await h.settle()
        #expect(try h.results().count == 2)
        try h.call("hand_off", id: "h3")
        await peerRequests(h, count: 2)
        #expect(await h.fixture.peer.requests.map { $0.params["tool_call_id"] } == [.string("h1"), .string("h3")])
        await h.eventually("h3 result") { try h.results().count == 3 }
        #expect(try h.results().last == SentFunctionResult(callID: "h3", name: "hand_off", isError: false,
                                                           text: "Synthetic result"))
        #expect(h.fixture.dials.count == 0)
        await h.tearDown()
    }

    private func peerRequests(_ h: RelayHarness, count: Int) async {
        for _ in 0..<1_000 {
            if await h.fixture.peer.requests.count >= count { return }
            try? await Task.sleep(for: .milliseconds(2))
        }
        Issue.record("the loopback computer did not receive \(count) requests")
    }
}
