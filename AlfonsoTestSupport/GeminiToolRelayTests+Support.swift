import Foundation
import SubcFed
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

    nonisolated let instant = LockedValue(ContinuousClock.now)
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
    private let state = LockedValue(State())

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

func notSent() -> ManagementTrackedCallError {
    ManagementTrackedCallError(effect: nil, underlying: UndispatchedCallError(FedFailure.disconnected))
}
