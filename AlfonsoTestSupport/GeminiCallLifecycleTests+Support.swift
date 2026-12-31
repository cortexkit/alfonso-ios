import Foundation
import SubcFed
import Testing
@testable import Alfonso

// MARK: - Support

/// The paired computer for one Gemini call, scripted per method. It runs the
/// dispatch check before and after building the parameters, as the real
/// selected-session path does, and records only requests that passed both:
/// a request it records is one the phone actually let through. The real path
/// is exercised against the loopback computer in the gate tests.
final class GeminiCallComputer: GeminiCallCapability, GPTLiveCallCapability {
    enum Answer: Sendable {
        case reply(Data)
        /// A refusal or other error, as the transport would throw it.
        case failure(any Error)
        /// The request may have been sent; its reply was lost.
        case lost
        /// Waits until the test releases it with `release(_:with:)`.
        case hold
    }

    struct Request: Sendable {
        let method: String
        let params: FedJSONObject
        /// When the request passed the last dispatch check.
        let at: ContinuousClock.Instant
    }

    private struct State {
        var connected = true
        var answers: [String: [Answer]] = [:]
        var sent: [Request] = []
        var vetoes = 0
        var held: [String: [CheckedContinuation<Answer, Never>]] = [:]
        var proofs = 0
        var reconnects = 0
        var watchOpens = 0
        var watches: [AsyncStream<ManagementWatchEvent>.Continuation] = []
        var reachability: [AsyncStream<Void>.Continuation] = []
        var sessionsReplaced: UInt64 = 0
        var settles: [SettledMutation] = []
        var readBacks: [ReadBack] = []
        var needs: [GPTLiveCatalogNeed] = []
    }

    /// One lookup of a lost reply, on the session with this serial.
    struct ReadBack: Equatable, Sendable {
        let effect: String
        let serial: UInt64
    }

    static let interactionID = "synthetic-interaction"
    static let tokenRef = "synthetic-token-reference"

    let proof: GeminiCatalogProof
    let pairingLifetime: PushPairingLifetime
    let accountDeletionGate: AccountDeletionGate
    private let accountGeneration: UUID?
    private let now: @Sendable () -> ContinuousClock.Instant
    private let state = LockedValue(State())

    init(fixture: GeminiGateFixture, proof: GeminiCatalogProof,
         now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) {
        self.proof = proof
        self.now = now
        pairingLifetime = fixture.client.pairingLifetime
        accountDeletionGate = fixture.client.accountDeletionGate
        accountGeneration = try? fixture.client.accountDeletionGate.activeGeneration()
    }

    var computerID: String? { "synthetic-computer" }
    var sent: [Request] { state.withLock { $0.sent } }
    var vetoes: Int { state.withLock { $0.vetoes } }
    var reconnects: Int { state.withLock { $0.reconnects } }
    /// How often the computer's catalog was asked for a proof.
    var proofs: Int { state.withLock { $0.proofs } }
    var watchOpens: Int { state.withLock { $0.watchOpens } }
    var readBacks: [ReadBack] { state.withLock { $0.readBacks } }
    /// What each GPT-Live proof was asked for, in order.
    var needs: [GPTLiveCatalogNeed] { state.withLock { $0.needs } }

    /// The proof of the session installed now.
    var currentProof: GeminiCatalogProof {
        let replaced = state.withLock { $0.sessionsReplaced }
        return GeminiCatalogProof(serial: proof.serial + replaced, stamp: proof.stamp,
                                  pairingGeneration: proof.pairingGeneration, takesLanguage: proof.takesLanguage)
    }

    /// Another session of the same pairing takes the installed one's place.
    func replaceSession() { state.withLock { $0.sessionsReplaced += 1 } }

    /// Answers the next lookups of lost replies. Without a script the
    /// outcome stays unknown.
    func scriptReadBacks(_ outcomes: [SettledMutation]) { state.withLock { $0.settles = outcomes } }

    func sent(_ operation: FedOperation) -> [FedJSONObject] {
        sent.filter { $0.method == operation.rawValue }.map(\.params)
    }

    func count(_ operation: FedOperation) -> Int { sent(operation).count }

    func isHolding(_ operation: FedOperation) -> Bool {
        state.withLock { !($0.held[operation.rawValue] ?? []).isEmpty }
    }

    func script(_ operation: FedOperation, _ answers: [Answer]) {
        state.withLock { $0.answers[operation.rawValue] = answers }
    }

    func release(_ operation: FedOperation, with answer: Answer) {
        let next: CheckedContinuation<Answer, Never>? = state.withLock {
            guard var waiting = $0.held[operation.rawValue], !waiting.isEmpty else { return nil }
            let first = waiting.removeFirst()
            $0.held[operation.rawValue] = waiting
            return first
        }
        guard let next else {
            Issue.record("no \(operation.rawValue) is held")
            return
        }
        next.resume(returning: answer)
    }

    /// Answers every held request as lost, so no test leaves one waiting.
    func releaseAll() {
        let waiting = state.withLock {
            let all = $0.held.values.flatMap { $0 }
            $0.held = [:]
            return all
        }
        waiting.forEach { $0.resume(returning: .lost) }
    }

    /// The installed session went away or came back.
    func setConnected(_ connected: Bool) {
        let observers = state.withLock {
            $0.connected = connected
            return $0.reachability
        }
        observers.forEach { $0.yield() }
    }

    /// The computer's watch sends `event` to every open watch.
    func push(_ event: [String: any Sendable]) throws {
        let data = try FedJSONObject.snapshot(event).jsonData()
        state.withLock { $0.watches }.forEach { $0.yield(.notice(data)) }
    }

    func checkAccount() throws {
        guard let accountGeneration else { throw FedFailure.accountDeleted }
        try accountDeletionGate.check(accountGeneration)
    }
    func presenceSessionSerial() -> UInt64? { state.withLock { $0.connected ? proof.serial + $0.sessionsReplaced : nil } }

    func proveGeminiCatalog() async -> GeminiCatalogProof? {
        let current = currentProof
        return state.withLock {
            $0.proofs += 1
            return $0.connected ? current : nil
        }
    }

    func proveGPTLiveCatalog(for need: GPTLiveCatalogNeed) async -> GeminiCatalogProof? {
        state.withLock { $0.needs.append(need) }
        return await proveGeminiCatalog()
    }

    func openGPTLiveWatch(params: [String: any Sendable], installedSerial: UInt64, requireCatalog: FedCatalogStamp,
                          dispatchAllowed: @escaping @Sendable () -> Bool) async throws -> any ManagementWatch {
        try await openGeminiWatch(params: params, installedSerial: installedSerial, requireCatalog: requireCatalog,
                                  dispatchAllowed: dispatchAllowed)
    }

    func settledGPTLiveEnd(effect: String, timeout: Duration, installedSerial: UInt64) async -> SettledMutation {
        await installedSettledMutation(effect: effect, method: FedOperation.realtimeCallEnded.rawValue,
                                       timeout: timeout, installedSerial: installedSerial)
    }

    func installedGeminiOperation(method: String, proof: GeminiCatalogProof) async -> GeminiOperationKind? {
        .mutation
    }

    func callTracked(
        method: String, installedSerial: UInt64, requireCatalog: FedCatalogStamp,
        dispatchAllowed: @escaping @Sendable () -> Bool,
        makeParams: @escaping @Sendable () throws -> [String: any Sendable]
    ) async throws -> ManagementTrackedReply {
        let veto = ManagementTrackedCallError(effect: nil, underlying: UndispatchedCallError(ManagementDispatchVeto()))
        guard installedSerial == currentProof.serial, requireCatalog == proof.stamp,
              presenceSessionSerial() == installedSerial, dispatchAllowed() else {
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
        let at = now()
        let scripted: Answer? = state.withLock {
            $0.sent.append(Request(method: method, params: object, at: at))
            guard var answers = $0.answers[method], !answers.isEmpty else { return nil }
            let first = answers.removeFirst()
            $0.answers[method] = answers
            return first
        }
        var answer = try scripted ?? .reply(Self.standardReply(method: method, params: object))
        if case .hold = answer {
            answer = await withCheckedContinuation { continuation in
                state.withLock { $0.held[method, default: []].append(continuation) }
            }
        }
        let effect = "synthetic-effect-\(UUID().uuidString)"
        switch answer {
        case let .reply(body): return ManagementTrackedReply(body: body, effect: effect)
        case let .failure(error): throw ManagementTrackedCallError(effect: nil, underlying: error)
        case .lost, .hold: throw ManagementTrackedCallError(effect: effect, underlying: URLError(.networkConnectionLost))
        }
    }

    func installedSettledMutation(effect: String, method: String, timeout: Duration,
                                  installedSerial: UInt64) async -> SettledMutation {
        state.withLock {
            $0.readBacks.append(ReadBack(effect: effect, serial: installedSerial))
            return $0.settles.isEmpty ? .unknown(FedSettledOutcomeError.timedOut) : $0.settles.removeFirst()
        }
    }

    func openGeminiWatch(params: [String: any Sendable], installedSerial: UInt64, requireCatalog: FedCatalogStamp,
                         dispatchAllowed: @escaping @Sendable () -> Bool) async throws -> any ManagementWatch {
        guard dispatchAllowed(), presenceSessionSerial() == installedSerial else {
            throw ManagementWatchEnd(reason: ManagementWatchEnd.sessionLost)
        }
        let (events, continuation) = AsyncStream.makeStream(of: ManagementWatchEvent.self)
        state.withLock {
            $0.watchOpens += 1
            $0.watches.append(continuation)
        }
        return Watch(events: events, continuation: continuation)
    }

    func reachabilityChanges(includeSessionReplacements: Bool, includeCatalogChanges: Bool) async -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        continuation.yield()
        state.withLock { $0.reachability.append(continuation) }
        return stream
    }

    func retryGeminiConnection() async {
        state.withLock { $0.reconnects += 1 }
    }

    private struct Watch: ManagementWatch {
        let events: AsyncStream<ManagementWatchEvent>
        let continuation: AsyncStream<ManagementWatchEvent>.Continuation
        func cancel() async { continuation.finish() }
    }

    // MARK: Replies

    static func standardReply(method: String, params: FedJSONObject) throws -> Data {
        let callID = params["call_id"] ?? .null
        let result: FedJSONObject = switch FedOperation(rawValue: method) {
        case .realtimeCallStarted: ["call_id": callID, "vendor_session_id": params["vendor_session_id"] ?? .null]
        case .realtimeCallReport: ["acked_seq": params["seq"] ?? .null]
        case .realtimeToolCall: ["result": .string("Synthetic result"), "is_error": .boolean(false)]
        default: ["call_id": callID, "status": .string("ended")]
        }
        return try result.jsonData()
    }

    /// A synthetic Gemini pass expiring at `expiresAtMs`. `address` nil
    /// leaves connect_url out.
    static func token(expiresAtMs: UInt64, address: String? = "https://synthetic.invalid/connect/1",
                      interactionID: String = GeminiCallComputer.interactionID,
                      model: String = "gemini-live-1") throws -> Data {
        var result: [String: FedJSONValue] = [
            "protocol": .string("gemini_live"), "provider": .string("google"), "model": .string(model),
            "interaction_id": .string(interactionID), "expires_at_ms": .integer(expiresAtMs),
            "token": .string("synthetic-pass"), "token_ref": .string(tokenRef),
        ]
        if let address { result["connect_url"] = .string(address) }
        return try FedJSONObject(result).jsonData()
    }

    /// A Voice and Media refusal attributed as the transport attributes it.
    static func refusal(_ code: String, class refusalClass: String? = nil, reason: String? = nil,
                        method: FedOperation = .realtimeToken) throws -> any Error {
        var detail: [String: FedJSONValue] = [:]
        if let refusalClass { detail["class"] = .string(refusalClass) }
        if let reason { detail["reason"] = .string(reason) }
        let object = try FedJSONObject(detail)
        return FedManagementClient.moduleSource(for: method.rawValue).attributing(
            FedFailure.moduleError(code: code, message: "Synthetic refusal", detail: .object(object)))
    }
}

/// One vendor peer, standing in for the WebRTC connection. It records each
/// offer it posts, what it sends on the events channel and its media.
@MainActor
final class FakeGeminiPeer: GeminiCallPeer {
    enum OpenMode { case ready, manual, fail }

    let outboundChannelID: GeminiOutboundChannelID
    let interactionID: String
    let messages: AsyncStream<GeminiChannelDelivery>
    private let continuation: AsyncStream<GeminiChannelDelivery>.Continuation
    private let budget: CallPayloadBudget
    private let now: @Sendable () -> ContinuousClock.Instant
    private var opening: CheckedContinuation<Void, any Error>?
    private var lossHandler: (@MainActor (GeminiOutboundChannelID, GeminiVendorLoss) -> Void)?
    private var writable: (@MainActor () -> Void)?
    private var opened = false
    let mode: OpenMode

    private(set) var posts: [URL] = []
    private(set) var sent: [Data] = []
    private(set) var audioEnabled = false
    private(set) var everEnabledAudio = false
    private(set) var microphoneMuted = false
    private(set) var mediaStopped = false
    private(set) var closed = false

    private static var nextID: UInt64 = 1_000

    init(interactionID: String, budget: CallPayloadBudget, now: @escaping @Sendable () -> ContinuousClock.Instant,
         mode: OpenMode) {
        Self.nextID += 1
        outboundChannelID = GeminiOutboundChannelID(value: Self.nextID)
        self.interactionID = interactionID
        self.budget = budget
        self.now = now
        self.mode = mode
        let (stream, continuation) = AsyncStream.makeStream(of: GeminiChannelDelivery.self)
        messages = stream
        self.continuation = continuation
    }

    var isOpen: Bool { opened && !closed }
    var isWaitingToOpen: Bool { opening != nil }
    var microphoneSending: Bool { audioEnabled && !microphoneMuted && !mediaStopped && !closed }
    var remotePlaying: Bool { audioEnabled && !mediaStopped && !closed }

    func open(url: URL) async throws {
        posts.append(url)
        switch mode {
        case .ready:
            opened = true
        case .fail:
            closed = true
            throw GeminiConnectionError.openTimedOut
        case .manual:
            try await withCheckedThrowingContinuation { opening = $0 }
        }
    }

    func becomeReady() {
        opened = true
        opening?.resume()
        opening = nil
    }

    func failOpen() {
        closed = true
        opening?.resume(throwing: GeminiConnectionError.openTimedOut)
        opening = nil
    }

    /// Delivers one events-channel message, captured as the connection does.
    func deliver(_ event: [String: any Sendable]) throws {
        deliver(bytes: try FedJSONObject.snapshot(event).jsonData())
    }

    func deliver(bytes: Data) {
        do {
            continuation.yield(.message(try GeminiRawMessage.capture(bytes, budget: budget, now: now)))
        } catch {
            continuation.yield(.oversized(error))
        }
    }

    func lose() { lossHandler?(outboundChannelID, .peerFailed) }

    func send(_ event: Data) -> GeminiOutboundSend {
        guard isOpen else { return .rejected }
        sent.append(event)
        return .enqueued
    }

    func sentEvents() throws -> [FedJSONObject] { try sent.map { try FedJSONObject(jsonData: $0) } }

    func sentTypes() throws -> [String] {
        try sentEvents().map { if case let .string(type)? = $0["event_type"] { type } else { "?" } }
    }

    func setWritableHandler(_ handler: (@MainActor () -> Void)?) { writable = handler }
    func setVendorLossHandler(_ handler: (@MainActor (GeminiOutboundChannelID, GeminiVendorLoss) -> Void)?) {
        lossHandler = handler
    }

    func setAudioEnabled(_ enabled: Bool) {
        audioEnabled = enabled
        if enabled && !mediaStopped && !closed { everEnabledAudio = true }
    }

    func setMicrophoneMuted(_ muted: Bool) { microphoneMuted = muted }
    func stopMedia() { mediaStopped = true }
    func level() async -> CGFloat { 0 }
    func remoteLevel() async -> CGFloat { 0 }

    func close() {
        closed = true
        opening?.resume(throwing: GeminiConnectionError.closed)
        opening = nil
        continuation.finish()
    }
}

/// Background time the test grants and takes back by hand.
@MainActor
final class FakeBackgroundExecution: GeminiBackgroundExecution {
    private(set) var begun = 0
    private(set) var ended: [Int] = []
    private var expirations: [Int: @MainActor @Sendable () -> Void] = [:]
    private var foreground: [ObjectIdentifier: @MainActor @Sendable () -> Void] = [:]

    var active: Int { expirations.count }

    func beginTask(onExpiration: @escaping @MainActor @Sendable () -> Void) -> Int? {
        begun += 1
        expirations[begun] = onExpiration
        return begun
    }

    func endTask(_ task: Int) {
        ended.append(task)
        expirations[task] = nil
    }

    func observeForeground(_ handler: @escaping @MainActor @Sendable () -> Void) -> AnyObject {
        let token = NSObject()
        foreground[ObjectIdentifier(token)] = handler
        return token
    }

    func stopObserving(_ token: AnyObject) { foreground[ObjectIdentifier(token)] = nil }

    /// iOS takes the background time back.
    func expire() { expirations.values.forEach { $0() } }

    func returnToForeground() { foreground.values.forEach { $0() } }
}

/// One Gemini call's companion wired to stand-ins: a manual clock that also
/// drives the projected wall clock, the scripted computer and fake peers.
@MainActor
final class GeminiCallHarness {
    nonisolated static let callID = "synthetic-call"
    nonisolated static let epochBase: UInt64 = 1_800_000_000_000

    let fixture: GeminiGateFixture
    nonisolated let clock: ManualRelayClock
    let computer: GeminiCallComputer
    let background = FakeBackgroundExecution()
    nonisolated let start: ContinuousClock.Instant
    /// Moves the phone's wall clock without moving monotonic time.
    nonisolated let wallShift = LockedValue<Int64>(0)
    var modes: [FakeGeminiPeer.OpenMode] = []
    private(set) var peers: [FakeGeminiPeer] = []
    /// For each peer made, whether the one before it was already closed.
    private(set) var previousPeerClosedAtCreation: [Bool] = []
    private(set) var ends: [GeminiCallEnd] = []
    private(set) var asks: [Bool] = []
    /// Every companion made here. In the app the call's session owns its
    /// companion; the harness stands in for that owner, so a test that keeps
    /// no reference of its own still has a live call.
    private var companions: [GeminiCallCompanion] = []

    static func make(catalog: GeminiGateFixture.Catalog = .full) async throws -> GeminiCallHarness {
        let fixture = try await GeminiGateFixture.connected(catalog: catalog)
        let proof = try #require(await fixture.client.proveGeminiCatalog())
        return GeminiCallHarness(fixture: fixture, proof: proof)
    }

    private init(fixture: GeminiGateFixture, proof: GeminiCatalogProof) {
        self.fixture = fixture
        let clock = ManualRelayClock()
        self.clock = clock
        computer = GeminiCallComputer(fixture: fixture, proof: proof, now: clock.sendableNow)
        start = clock.read()
    }

    /// The phone's wall clock: the harness's epoch base plus monotonic time
    /// since the harness began, plus any shift a test applied.
    nonisolated func epochNow() -> UInt64 {
        let elapsed = (clock.read() - start).components
        let ms = elapsed.seconds * 1_000 + elapsed.attoseconds / 1_000_000_000_000_000
        return UInt64(Int64(Self.epochBase) + ms + wallShift.withLock { $0 })
    }

    var environment: GeminiCallEnvironment {
        let read = clock.sendableNow
        return GeminiCallEnvironment(
            clock: clock, now: read,
            epochMs: { [self] in epochNow() },
            makePeer: { [unowned self] interactionID, budget in
                let mode = modes.isEmpty ? .ready : modes.removeFirst()
                previousPeerClosedAtCreation.append(peers.last?.closed ?? true)
                let peer = FakeGeminiPeer(interactionID: interactionID, budget: budget, now: read, mode: mode)
                peers.append(peer)
                return peer
            },
            background: background)
    }

    func companion(callID: String = GeminiCallHarness.callID) -> GeminiCallCompanion {
        let companion = GeminiCallCompanion(callID: callID, agentID: "synthetic-agent",
                                            decisionID: "synthetic-decision", model: "gemini-live-1",
                                            capability: computer,
                                            environment: environment)
        companion.onEnded = { [unowned self] in ends.append($0) }
        companion.onAskOutstandingChange = { [unowned self] in asks.append($0) }
        companions.append(companion)
        return companion
    }

    /// The epoch millisecond `seconds` after the harness began.
    func epoch(_ seconds: Int) -> UInt64 { Self.epochBase + UInt64(seconds) * 1_000 }

    var elapsed: Duration { clock.read() - start }

    /// Moves to `seconds` after the harness began, running due timers.
    func advance(to seconds: Double) {
        let target = start + .milliseconds(Int64(seconds * 1_000))
        let now = clock.read()
        if target > now { clock.advance(by: target - now) }
    }

    func tearDown() async {
        computer.releaseAll()
        await fixture.client.disconnect()
    }

    // MARK: Events

    static func event(_ type: String, _ members: [String: any Sendable] = [:]) -> [String: any Sendable] {
        members.merging(["event_type": type]) { $1 }
    }

    static let connected = event("interaction.connected")

    static func usage(_ tokens: Int, type: String = "usage_update") -> [String: any Sendable] {
        event(type, ["interaction_id": GeminiCallComputer.interactionID, "usage": ["total_tokens": tokens]])
    }

    static func functionCall(_ id: String, name: String = "ask") -> [String: any Sendable] {
        event("function_call", ["call_id": id, "name": name, "arguments": [String: any Sendable]()])
    }

    static func transcript(_ phase: String, _ id: String, source: String? = nil, text: String? = nil)
        -> [String: any Sendable] {
        var members: [String: any Sendable] = ["transcript_id": id]
        if let source { members["source"] = source }
        if let text {
            members["text"] = text
            members["transcription_type"] = "final"
        }
        return event("output.transcript.\(phase)", members)
    }
}

extension GeminiCallHarness {
    func instant(_ seconds: Double) -> ContinuousClock.Instant { start + .milliseconds(Int64(seconds * 1_000)) }

    /// Moves to `seconds` and has the person speak then. A call ends after a
    /// minute without speech, so a test that runs a call past a minute says
    /// when someone spoke.
    func speak(at seconds: Double, _ companion: GeminiCallCompanion) {
        advance(to: seconds)
        companion.noteActivity()
    }

    /// Scripts the first pass and starts a call that the computer confirms.
    func attached(cutoff: Int = 120) async throws -> GeminiCallCompanion {
        computer.script(.realtimeToken, [.reply(try GeminiCallComputer.token(expiresAtMs: epoch(cutoff)))])
        let companion = companion()
        let result = await companion.start()
        guard case .success = result else {
            Issue.record("the call was not confirmed: \(result)")
            throw CancellationError()
        }
        return companion
    }

    /// call_ended requests carrying only the call id.
    var bareEnds: [FedJSONObject] {
        computer.sent(.realtimeCallEnded).filter { Set($0.keys) == ["call_id"] }
    }

    var finals: [FedJSONObject] {
        computer.sent(.realtimeCallEnded).filter { $0["final"] != nil }
    }
}

func startFailure(_ result: Result<Void, GeminiStartFailure>) -> GeminiStartFailure? {
    if case let .failure(failure) = result { return failure }
    return nil
}

extension Result where Success == Void {
    var isSuccess: Bool {
        if case .success = self { return true }
        return false
    }
}
