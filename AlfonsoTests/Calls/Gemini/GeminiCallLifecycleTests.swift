import Foundation
import SubcFed
import Synchronization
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
    private let state = Mutex(State())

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
                                  pairingGeneration: proof.pairingGeneration)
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
    nonisolated let wallShift = Mutex<Int64>(0)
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

    static func make() async throws -> GeminiCallHarness {
        let fixture = try await GeminiGateFixture.connected()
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

/// Starts `companion` in the background and returns the task.
@MainActor
func startInBackground(_ companion: GeminiCallCompanion) -> Task<Result<Void, GeminiStartFailure>, Never> {
    Task { await companion.start() }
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

/// Lets main-actor tasks and the stand-in computer's off-actor work run.
private func settle() async {
    for _ in 0..<5 {
        for _ in 0..<40 { await Task.yield() }
        try? await Task.sleep(for: .milliseconds(5))
    }
}

func startFailure(_ result: Result<Void, GeminiStartFailure>) -> GeminiStartFailure? {
    if case let .failure(failure) = result { return failure }
    return nil
}

@MainActor
@Suite(.serialized)
struct GeminiCallLifecycleTests {
    private typealias H = GeminiCallHarness

    // MARK: Start

    @Test func oneTokenOneOfferAndOneCallStartedCarryTheOriginalReference() async throws {
        let h = try await H.make()
        let companion = try await h.attached()
        #expect(h.computer.count(.realtimeToken) == 1)
        let token = try #require(h.computer.sent(.realtimeToken).first)
        #expect(token["protocols"] == .array([.string("gemini_live")]))
        #expect(token["decision_id"] == .string("synthetic-decision"))
        let peer = try #require(h.peers.first)
        #expect(h.peers.count == 1)
        #expect(peer.posts.map(\.absoluteString) == ["https://synthetic.invalid/connect/1"])
        #expect(h.computer.count(.realtimeCallStarted) == 1)
        let started = try #require(h.computer.sent(.realtimeCallStarted).first)
        #expect(started["call_id"] == .string(H.callID))
        #expect(started["token_ref"] == .string(GeminiCallComputer.tokenRef))
        #expect(started["vendor_session_id"] == .string(GeminiCallComputer.interactionID))
        #expect(!peer.everEnabledAudio, "no audio until CallKit allows it")
        companion.setAudioAllowed(true)
        #expect(peer.microphoneSending && peer.remotePlaying && companion.audioStarted)

        companion.end(.hangUp)
        #expect(peer.mediaStopped && !peer.microphoneSending && !peer.remotePlaying)
        #expect(try peer.sentTypes() == ["interaction.complete"])
        h.advance(to: 3)
        try #require(await realtimeEventually { h.finals.count == 1 })
        #expect(h.bareEnds.isEmpty, "a confirmed call ends with its final, never bare")
        #expect(peer.closed)
        try #require(await realtimeEventually { companion.finalOwnerForTesting.isDone })
        #expect(h.background.active == 0)
        await h.tearDown()
    }

    @Test(arguments: [true, false])
    func aToolCallBeforeConfirmationTimesOutAndIsAnsweredOnceAfterIt(confirmed: Bool) async throws {
        let h = try await H.make()
        h.modes = [.manual]
        h.computer.script(.realtimeToken, [.reply(try GeminiCallComputer.token(expiresAtMs: h.epoch(120)))])
        h.computer.script(.realtimeCallStarted, [.hold])
        let companion = h.companion()
        let start = startInBackground(companion)
        try #require(await realtimeEventually { h.peers.first?.isWaitingToOpen == true })
        let peer = h.peers[0]
        h.advance(to: 1)
        try peer.deliver(H.functionCall("synthetic-tool"))
        try #require(await realtimeEventually { h.asks == [true] })
        h.advance(to: 14)
        try peer.deliver(H.connected)
        peer.becomeReady()
        try #require(await realtimeEventually { h.computer.isHolding(.realtimeCallStarted) })
        h.advance(to: 18)
        #expect(peer.sent.isEmpty, "nothing reaches the vendor before confirmation")
        #expect(h.asks == [true, false], "the result was computed at the deadline")

        if confirmed {
            h.computer.release(.realtimeCallStarted, with: .reply(try GeminiCallComputer.standardReply(
                method: FedOperation.realtimeCallStarted.rawValue,
                params: try #require(h.computer.sent(.realtimeCallStarted).first))))
            #expect(await start.value.isSuccess)
            try #require(await realtimeEventually { peer.sent.count == 1 })
            #expect(try SentFunctionResult(try #require(try peer.sentEvents().first)) == SentFunctionResult(
                callID: "synthetic-tool", name: "ask", isError: true,
                text: "Lookup timed out. Offer to look into it properly instead."))
            h.advance(to: 40)
            #expect(peer.sent.count == 1)
            companion.end(.hangUp)
        } else {
            h.advance(to: 19)
            #expect(startFailure(await start.value) == .failed)
            companion.end(.hangUp)
            h.computer.release(.realtimeCallStarted, with: .reply(try GeminiCallComputer.standardReply(
                method: FedOperation.realtimeCallStarted.rawValue,
                params: try #require(h.computer.sent(.realtimeCallStarted).first))))
            try #require(await realtimeEventually { h.bareEnds.count == 1 })
            #expect(peer.sent.isEmpty && peer.closed)
            #expect(!peer.everEnabledAudio)
        }
        #expect(h.computer.count(.realtimeToolCall) == 0)
        #expect(h.computer.count(.realtimeCallStarted) == 1)
        await h.tearDown()
    }

    /// A module that restarts leaves the computer's catalog for a moment. A
    /// call started just then waits for it, and gives up after ten seconds.
    @Test(arguments: [true, false])
    func aCallWaitsForTheComputersCatalog(comesBack: Bool) async throws {
        let h = try await H.make()
        h.computer.setConnected(false)
        h.computer.script(.realtimeToken, [.reply(try GeminiCallComputer.token(expiresAtMs: h.epoch(120)))])
        let companion = h.companion()
        let start = startInBackground(companion)
        // Asked at once, and again when the wait begins to listen.
        try #require(await realtimeEventually { h.computer.proofs >= 2 })
        await settle()
        h.advance(to: 9.9)
        await settle()
        #expect(h.computer.count(.realtimeToken) == 0)
        if comesBack {
            h.computer.setConnected(true)
            #expect(await start.value.isSuccess)
            #expect(h.computer.count(.realtimeToken) == 1 && h.computer.count(.realtimeCallStarted) == 1)
        } else {
            h.advance(to: 10)
            #expect(startFailure(await start.value) == .unreachable)
        }
        companion.end(.hangUp)
        await settle()
        #expect(h.computer.count(.realtimeToken) == (comesBack ? 1 : 0))
        #expect(comesBack || h.computer.count(.realtimeCallEnded) == 0, "nothing was asked for, so nothing is ended")
        await h.tearDown()
    }

    /// Another module's restart replaces the catalog while the call starts.
    /// The request held back by it never left, so it is prepared again.
    @Test(arguments: [FedOperation.realtimeToken, .realtimeCallStarted])
    func aRequestHeldBackByANewCatalogIsPreparedAgain(_ operation: FedOperation) async throws {
        let h = try await H.make()
        let token = GeminiCallComputer.Answer.reply(try GeminiCallComputer.token(expiresAtMs: h.epoch(120)))
        let heldBack = GeminiCallComputer.Answer.failure(UndispatchedCallError(ManagementDispatchVeto()))
        h.computer.script(.realtimeToken, operation == .realtimeToken ? [heldBack, token] : [token])
        if operation == .realtimeCallStarted { h.computer.script(.realtimeCallStarted, [heldBack]) }
        let companion = h.companion()
        #expect(await companion.start().isSuccess)
        #expect(h.computer.count(operation) == 2)
        #expect(h.peers.count == 1 && h.peers[0].posts.count == 1)
        companion.end(.hangUp)
        await h.tearDown()
    }

    @Test func aTerminalEventBeforeReadinessAbortsWithoutCallStarted() async throws {
        let h = try await H.make()
        h.modes = [.manual]
        h.computer.script(.realtimeToken, [.reply(try GeminiCallComputer.token(expiresAtMs: h.epoch(120)))])
        let companion = h.companion()
        let start = startInBackground(companion)
        try #require(await realtimeEventually { h.peers.first?.isWaitingToOpen == true })
        try h.peers[0].deliver(H.event("interaction.completed", ["interaction_id": GeminiCallComputer.interactionID]))
        #expect(startFailure(await start.value) == .failed)
        companion.end(.hangUp)
        try #require(await realtimeEventually { h.bareEnds.count == 1 })
        #expect(h.computer.count(.realtimeCallStarted) == 0)
        #expect(h.peers[0].closed && !h.peers[0].everEnabledAudio)
        await h.tearDown()
    }

    /// Loss after the offer, loss while call_started waits for a reply that
    /// later succeeds, and a failure before any offer after a possible mint.
    @Test(arguments: ["lossBeforeReadiness", "lossDuringAttach", "noAddress"])
    func aFailureBeforeConfirmationSendsOneGatedBareEnd(_ variant: String) async throws {
        let h = try await H.make()
        let address: String? = variant == "noAddress" ? nil : "https://synthetic.invalid/connect/1"
        h.computer.script(.realtimeToken, [.reply(try GeminiCallComputer.token(expiresAtMs: h.epoch(120), address: address))])
        if variant == "lossBeforeReadiness" { h.modes = [.fail] }
        if variant == "lossDuringAttach" { h.computer.script(.realtimeCallStarted, [.hold]) }
        let companion = h.companion()
        let start = startInBackground(companion)
        if variant == "lossDuringAttach" {
            try #require(await realtimeEventually { h.computer.isHolding(.realtimeCallStarted) })
            h.peers[0].lose()
        }
        #expect(startFailure(await start.value) == .failed)
        companion.end(.hangUp)
        if variant == "lossDuringAttach" {
            h.computer.release(.realtimeCallStarted, with: .reply(try GeminiCallComputer.standardReply(
                method: FedOperation.realtimeCallStarted.rawValue,
                params: try #require(h.computer.sent(.realtimeCallStarted).first))))
        }
        try #require(await realtimeEventually { h.bareEnds.count == 1 })
        h.advance(to: 30)
        #expect(h.computer.count(.realtimeToken) == 1)
        #expect(h.peers.flatMap(\.posts).count == (variant == "noAddress" ? 0 : 1))
        #expect(h.computer.count(.realtimeCallStarted) == (variant == "lossDuringAttach" ? 1 : 0))
        #expect(h.computer.count(.realtimeCallEnded) == 1)
        #expect(h.bareEnds.first?["call_id"] == .string(H.callID))
        #expect(h.peers.allSatisfy { !$0.everEnabledAudio })
        await h.tearDown()
    }

    @Test func aRemovedPairingVetoesTheBareEnd() async throws {
        let h = try await H.make()
        h.modes = [.fail]
        h.computer.script(.realtimeToken, [.reply(try GeminiCallComputer.token(expiresAtMs: h.epoch(120)))])
        let companion = h.companion()
        #expect(startFailure(await companion.start()) == .failed)
        try h.fixture.store.retain(only: [])
        companion.end(.hangUp)
        h.advance(to: 10)
        try await Task.sleep(for: .milliseconds(100))
        #expect(h.computer.count(.realtimeCallEnded) == 0)
        await h.tearDown()
    }

    struct FirstRefusal: Sendable, CustomTestStringConvertible {
        let code: String
        let refusalClass: String?
        let ends: Int
        var testDescription: String { "\(code) \(refusalClass ?? "-") → \(ends)" }
    }

    @Test(arguments: [
        FirstRefusal(code: "protocol_unsupported", refusalClass: "permanent", ends: 0),
        FirstRefusal(code: "front_unavailable", refusalClass: nil, ends: 0),
        FirstRefusal(code: "unknown_agent", refusalClass: "permanent", ends: 0),
        FirstRefusal(code: "invalid_params", refusalClass: "permanent", ends: 0),
        FirstRefusal(code: "spend_limit_reached", refusalClass: nil, ends: 0),
        FirstRefusal(code: "routing_refused", refusalClass: "permanent", ends: 0),
        FirstRefusal(code: "call_id_reuse", refusalClass: "permanent", ends: 0),
        FirstRefusal(code: "unavailable", refusalClass: "transient", ends: 1),
        FirstRefusal(code: "admission_lapsed", refusalClass: "transient", ends: 1),
        FirstRefusal(code: "admission_lapsed", refusalClass: "permanent", ends: 1),
        FirstRefusal(code: "synthetic_unlisted", refusalClass: nil, ends: 1),
    ])
    func aRefusedFirstTokenOpensNothingAndEndsOnlyAPossibleBinding(_ refusal: FirstRefusal) async throws {
        let h = try await H.make()
        h.computer.script(.realtimeToken, [.failure(try GeminiCallComputer.refusal(refusal.code, class: refusal.refusalClass))])
        let companion = h.companion()
        let failure = startFailure(await companion.start())
        guard case let .refused(received)? = failure else {
            Issue.record("expected a refusal, got \(String(describing: failure))")
            return
        }
        #expect(received.code == refusal.code)
        companion.end(.hangUp)
        if refusal.ends > 0 { try #require(await realtimeEventually { h.bareEnds.count == refusal.ends }) }
        h.advance(to: 10)
        try await Task.sleep(for: .milliseconds(50))
        #expect(h.computer.count(.realtimeCallEnded) == refusal.ends)
        #expect(h.computer.count(.realtimeToken) == 1)
        #expect(h.peers.isEmpty && h.computer.count(.realtimeCallStarted) == 0)
        await h.tearDown()
    }

    @Test(arguments: ["notSent", "lost", "malformed"])
    func anUnreadFirstTokenEndsOnlyWhenItMayHaveBeenSent(_ variant: String) async throws {
        let h = try await H.make()
        let answer: GeminiCallComputer.Answer = switch variant {
        case "notSent": .failure(UndispatchedCallError(ManagementDispatchVeto()))
        case "lost": .lost
        default: .reply(Data(#"{"protocol":"gemini_live","expires_at_ms":1.0}"#.utf8))
        }
        // A request that never left is prepared again, up to three times.
        h.computer.script(.realtimeToken, Array(repeating: answer, count: 4))
        let companion = h.companion()
        #expect(startFailure(await companion.start()) == .failed)
        #expect(h.computer.count(.realtimeToken) == (variant == "notSent" ? 3 : 1))
        companion.end(.hangUp)
        let expected = variant == "notSent" ? 0 : 1
        if expected > 0 { try #require(await realtimeEventually { h.bareEnds.count == 1 }) }
        h.advance(to: 10)
        try await Task.sleep(for: .milliseconds(50))
        #expect(h.computer.count(.realtimeCallEnded) == expected)
        #expect(h.peers.isEmpty)
        await h.tearDown()
    }

    // MARK: Renewal

    @Test(arguments: [100, 120])
    func aRenewalSchedulesTheNextQueryAtHalfTheRemainingTime(_ expiry: Int) async throws {
        let h = try await H.make()
        let companion = try await h.attached(cutoff: 120)
        let pass = try GeminiCallComputer.token(expiresAtMs: h.epoch(expiry), address: "https://synthetic.invalid/connect/2")
        h.computer.script(.realtimeToken, [.reply(pass), .hold])
        h.speak(at: 50, companion)
        h.advance(to: 59.9)
        #expect(h.computer.count(.realtimeToken) == 1)
        h.advance(to: 60)
        // The renewal is sent and answered on its own task. An equal expiry
        // leaves the cutoff where it was, so wait for the query itself, then
        // let its reply schedule the next one before the clock moves on.
        try #require(await realtimeEventually { h.computer.count(.realtimeToken) == 2 })
        try await Task.sleep(for: .milliseconds(50))
        try #require(await realtimeEventually { companion.passCutoffForTesting == h.instant(Double(expiry)) })
        let next: Double = expiry == 100 ? 80 : 90
        h.advance(to: next - 0.1)
        #expect(h.computer.count(.realtimeToken) == 2)
        h.advance(to: next)
        try #require(await realtimeEventually { h.computer.count(.realtimeToken) == 3 })
        #expect(h.peers.count == 1 && h.peers[0].posts.count == 1, "a renewal alone never opens a peer")
        companion.end(.hangUp)
        await h.tearDown()
    }

    @Test func anEqualRenewalChangesNothingAndAWallClockChangeMovesNoDeadline() async throws {
        let h = try await H.make()
        let companion = try await h.attached(cutoff: 120)
        h.wallShift.withLock { $0 = 3_600_000 }
        h.computer.script(.realtimeToken, [.reply(try GeminiCallComputer.token(expiresAtMs: h.epoch(120)))])
        h.speak(at: 50, companion)
        h.advance(to: 60)
        try #require(await realtimeEventually { h.computer.count(.realtimeToken) == 2 })
        try await Task.sleep(for: .milliseconds(50))
        #expect(companion.passCutoffForTesting == h.instant(120))
        #expect(companion.end == nil)
        companion.end(.hangUp)
        await h.tearDown()
    }

    /// Cutoff 120, a renewal at 60 shortens it to 100, and a renewal in
    /// flight at hang-up answers later with 150: no report or final leaves at
    /// or after 100.
    @Test func theReportingCutoffIsTheOneInForceWhenTheCallEnded() async throws {
        let h = try await H.make()
        let companion = try await h.attached(cutoff: 120)
        h.computer.script(.realtimeToken, [
            .reply(try GeminiCallComputer.token(expiresAtMs: h.epoch(100))), .hold,
        ])
        h.computer.script(.realtimeCallEnded, [.lost, .lost, .lost, .lost])
        h.speak(at: 50, companion)
        h.advance(to: 60)
        try #require(await realtimeEventually { companion.passCutoffForTesting == h.instant(100) })
        h.advance(to: 80)
        try #require(await realtimeEventually { h.computer.isHolding(.realtimeToken) })
        h.advance(to: 85)
        companion.end(.hangUp)
        h.computer.release(.realtimeToken, with: .reply(try GeminiCallComputer.token(expiresAtMs: h.epoch(150))))
        #expect(companion.reportDeadlineForTesting == h.instant(100))
        h.advance(to: 88)
        try #require(await realtimeEventually { h.finals.count == 1 })
        h.advance(to: 98)
        try #require(await realtimeEventually { h.finals.count == 2 })
        h.advance(to: 140)
        try await Task.sleep(for: .milliseconds(50))
        let late = h.computer.sent.filter {
            ($0.method == FedOperation.realtimeCallEnded.rawValue || $0.method == FedOperation.realtimeCallReport.rawValue)
                && $0.at >= h.instant(100)
        }
        #expect(late.isEmpty)
        #expect(h.finals.count == 2)
        #expect(companion.reportDeadlineForTesting == h.instant(100))
        await h.tearDown()
    }

    @Test(arguments: ["transient", "permanent"])
    func anAdmissionLapseIsTerminalWhateverItsClass(_ refusalClass: String) async throws {
        let h = try await H.make()
        let companion = try await h.attached(cutoff: 120)
        h.computer.script(.realtimeToken, [.failure(try GeminiCallComputer.refusal("admission_lapsed", class: refusalClass))])
        h.speak(at: 50, companion)
        h.advance(to: 55)
        try h.peers[0].deliver(H.usage(1))
        h.advance(to: 60)
        try #require(await realtimeEventually { h.ends == [.admissionLapsed] })
        #expect(h.peers[0].mediaStopped && h.peers[0].closed)
        h.advance(to: 75)
        try await Task.sleep(for: .milliseconds(50))
        #expect(h.computer.count(.realtimeCallReport) == 0)
        #expect(h.computer.count(.realtimeCallEnded) == 0)
        #expect(h.computer.count(.realtimeToken) == 2)
        _ = companion
        await h.tearDown()
    }

    struct RenewalRefusal: Sendable, CustomTestStringConvertible {
        let code: String
        let refusalClass: String?
        let end: GeminiCallEnd?
        var testDescription: String { "\(code) \(refusalClass ?? "-")" }
    }

    @Test(arguments: [
        RenewalRefusal(code: "queue_full", refusalClass: "transient", end: nil),
        // Only this renewal: the call has its permission until that runs out.
        RenewalRefusal(code: "routing_refused", refusalClass: "permanent", end: nil),
        RenewalRefusal(code: "call_id_reuse", refusalClass: "permanent", end: .attachedFailure),
        RenewalRefusal(code: "unavailable", refusalClass: "permanent", end: .attachedFailure),
        RenewalRefusal(code: "unavailable", refusalClass: nil, end: .attachedFailure),
        RenewalRefusal(code: "unavailable", refusalClass: "synthetic", end: .attachedFailure),
        RenewalRefusal(code: "protocol_unsupported", refusalClass: "transient", end: .attachedFailure),
        RenewalRefusal(code: "spend_limit_reached", refusalClass: nil, end: .renewalRefused(.spendingLimit())),
    ])
    func aRefusedRenewalRetriesOnlyATransientClass(_ refusal: RenewalRefusal) async throws {
        let h = try await H.make()
        let companion = try await h.attached(cutoff: 120)
        h.computer.script(.realtimeToken, [
            .failure(try GeminiCallComputer.refusal(refusal.code, class: refusal.refusalClass)),
            .reply(try GeminiCallComputer.token(expiresAtMs: h.epoch(110))),
        ])
        h.speak(at: 50, companion)
        h.advance(to: 60)
        try #require(await realtimeEventually { h.computer.count(.realtimeToken) == 2 })
        if let end = refusal.end {
            try #require(await realtimeEventually { h.ends == [end] })
            h.advance(to: 75)
            #expect(h.computer.count(.realtimeToken) == 2)
        } else {
            try await Task.sleep(for: .milliseconds(50))
            #expect(h.ends.isEmpty)
            h.advance(to: 69.9)
            #expect(h.computer.count(.realtimeToken) == 2)
            h.advance(to: 70)
            try #require(await realtimeEventually { companion.passCutoffForTesting == h.instant(110) })
            #expect(h.computer.count(.realtimeToken) == 3)
            #expect(h.peers.count == 1, "a recovered renewal makes no new offer")
            companion.end(.hangUp)
        }
        await h.tearDown()
    }

    @Test func aRenewalForAnotherInteractionEndsTheCall() async throws {
        let h = try await H.make()
        let companion = try await h.attached(cutoff: 120)
        h.computer.script(.realtimeToken, [.reply(try GeminiCallComputer.token(
            expiresAtMs: h.epoch(150), interactionID: "synthetic-other-interaction"))])
        h.speak(at: 50, companion)
        h.advance(to: 60)
        try #require(await realtimeEventually { h.ends == [.attachedFailure] })
        #expect(companion.passCutoffForTesting == h.instant(120), "a mismatched pass buys no time")
        await h.tearDown()
    }

    // MARK: Reconnect

    @Test(arguments: [100, 120, 150])
    func aLostPeerReopensTheSameInteractionWithTheNewestUnusedPass(_ expiry: Int) async throws {
        let h = try await H.make()
        let companion = try await h.attached(cutoff: 120)
        companion.setMuted(true)
        companion.setAudioAllowed(true)
        h.computer.script(.realtimeToken, [.reply(try GeminiCallComputer.token(
            expiresAtMs: h.epoch(expiry), address: "https://synthetic.invalid/connect/2"))])
        h.speak(at: 50, companion)
        h.advance(to: 60)
        try #require(await realtimeEventually { companion.passCutoffForTesting == h.instant(Double(expiry)) })
        #expect(h.peers.count == 1 && h.peers[0].posts.count == 1, "no offer while connected")
        h.advance(to: 61)
        h.peers[0].lose()
        try #require(await realtimeEventually { h.peers.count == 2 && h.peers[1].isOpen })
        #expect(h.previousPeerClosedAtCreation == [true, true], "the old peer closed before the new one")
        #expect(h.peers[1].posts.map(\.absoluteString) == ["https://synthetic.invalid/connect/2"])
        #expect(h.computer.count(.realtimeCallStarted) == 1)
        #expect(h.computer.count(.realtimeToken) == 2)
        #expect(h.peers[1].microphoneMuted && h.peers[1].remotePlaying, "mute carries over; audio resumes")
        #expect(!h.peers[0].remotePlaying)
        companion.end(.hangUp)
        await h.tearDown()
    }

    @Test func aReconnectWithoutAPassAsksForOneAndAFailedReopenEndsTheCall() async throws {
        let h = try await H.make()
        let companion = try await h.attached(cutoff: 120)
        h.modes = [.fail]
        h.computer.script(.realtimeToken, [.reply(try GeminiCallComputer.token(
            expiresAtMs: h.epoch(120), address: "https://synthetic.invalid/connect/2"))])
        h.advance(to: 20)
        h.peers[0].lose()
        try #require(await realtimeEventually { h.ends == [.attachedFailure] })
        #expect(h.computer.count(.realtimeToken) == 2)
        #expect(h.peers.count == 2 && h.peers[1].posts.count == 1, "one reopen, no loop")
        #expect(h.computer.count(.realtimeCallStarted) == 1)
        h.advance(to: 3)
        _ = companion
        await h.tearDown()
    }

    // MARK: Ending

    @Test(arguments: ["error", "mismatch"])
    func aVendorFailureClosesThePeerAtOnceAndSendsOnlyAcceptedReports(_ variant: String) async throws {
        let h = try await H.make()
        _ = try await h.attached()
        let peer = h.peers[0]
        h.advance(to: 1)
        try peer.deliver(H.usage(7))
        try peer.deliver(variant == "error"
            ? H.event("error", ["message": "SYNTHETIC VENDOR TEXT"])
            : H.event("interaction.status_update", ["interaction_id": "synthetic-other-interaction"]))
        try #require(await realtimeEventually { h.ends == [.vendorFailure] })
        #expect(peer.closed && peer.sent.isEmpty, "no interaction.complete and no grace")
        try #require(await realtimeEventually { h.finals.count == 1 })
        let final = try #require(h.finals.first)
        guard case let .object(body)? = final["final"], case let .array(reports)? = body["reports"],
              case let .object(report)? = reports.first, case let .array(usage)? = report["usage"] else {
            Issue.record("the final carries no report")
            return
        }
        #expect(reports.count == 1 && usage.count == 1)
        await h.tearDown()
    }

    @Test func aGoogleEndContributesItsUsageToTheFinal() async throws {
        let h = try await H.make()
        _ = try await h.attached()
        let peer = h.peers[0]
        h.advance(to: 2)
        try peer.deliver(H.usage(3, type: "interaction.completed"))
        try #require(await realtimeEventually { h.ends == [.ordinary] })
        #expect(peer.sent.isEmpty, "no interaction.complete after the vendor's own end")
        try #require(await realtimeEventually { h.finals.count == 1 })
        guard case let .object(body)? = h.finals[0]["final"], case let .array(reports)? = body["reports"],
              case let .object(report)? = reports.first, case let .array(usage)? = report["usage"],
              case let .object(event)? = usage.first else {
            Issue.record("the final carries no usage")
            return
        }
        #expect(event["event_type"] == .string("interaction.completed"))
        await h.tearDown()
    }

    @Test func theTerminalGraceAdmitsOnlyUsageForThreeSeconds() async throws {
        let h = try await H.make()
        let companion = try await h.attached()
        let peer = h.peers[0]
        h.advance(to: 5)
        companion.end(.hangUp)
        #expect(try peer.sentTypes() == ["interaction.complete"])
        try peer.deliver(H.functionCall("synthetic-late-tool"))
        try peer.deliver(H.usage(4))
        try await Task.sleep(for: .milliseconds(50))
        #expect(!peer.closed)
        h.advance(to: 7.9)
        #expect(h.finals.isEmpty)
        h.advance(to: 8)
        #expect(peer.closed)
        try #require(await realtimeEventually { h.finals.count == 1 })
        #expect(h.computer.count(.realtimeToolCall) == 0)
        #expect(try peer.sentTypes() == ["interaction.complete"], "no result on an ending call")
        await h.tearDown()
    }

    @Test func aComputerEndedCallGetsNoFurtherWrites() async throws {
        let h = try await H.make()
        _ = try await h.attached()
        try #require(await realtimeEventually { h.computer.watchOpens == 1 })
        try h.peers[0].deliver(H.usage(2))
        try await Task.sleep(for: .milliseconds(20))
        try h.computer.push(["call_id": H.callID, "type": "ended", "at_ms": 1])
        try #require(await realtimeEventually { h.ends == [.computerEnded(cause: nil)] })
        h.advance(to: 40)
        try await Task.sleep(for: .milliseconds(50))
        #expect(h.computer.count(.realtimeCallEnded) == 0)
        #expect(h.computer.count(.realtimeCallReport) == 0)
        await h.tearDown()
    }

    @Test(arguments: [50.0, 130.0])
    func aReturnToTheForegroundResumesTheSameFinalOnlyBeforeTheCutoff(_ returnAt: Double) async throws {
        let h = try await H.make()
        let companion = try await h.attached(cutoff: 120)
        h.advance(to: 5)
        try h.peers[0].deliver(H.usage(5))
        try await Task.sleep(for: .milliseconds(20))
        h.computer.setConnected(false)
        try await Task.sleep(for: .milliseconds(20))
        companion.end(.hangUp)
        h.advance(to: 8)
        try #require(await realtimeEventually { h.background.active == 1 })
        h.background.expire()
        #expect(h.background.active == 0)
        h.computer.setConnected(true)
        h.advance(to: returnAt)
        h.background.returnToForeground()
        if returnAt < 120 {
            try #require(await realtimeEventually { h.finals.count == 1 }, """
            \(h.finals.count) finals, \(h.computer.count(.realtimeCallEnded)) sent, background tasks \(h.background.begun) begun, \
            \(h.background.active) active
            """)
            #expect(h.computer.count(.realtimeCallReport) == 0)
        } else {
            try await Task.sleep(for: .milliseconds(100))
            #expect(h.computer.count(.realtimeCallEnded) == 0)
        }
        #expect(h.background.ended.count == h.background.begun, "each background task ends exactly once")
        await h.tearDown()
    }

    // MARK: Activity

    @Test func usageAloneDoesNotKeepACallAliveButSpeechDoes() async throws {
        let h = try await H.make()
        let companion = try await h.attached(cutoff: 600)
        h.advance(to: 30)
        try h.peers[0].deliver(H.usage(1))
        try h.peers[0].deliver(H.event("interaction.status_update", ["status": "synthetic"]))
        h.advance(to: 50)
        companion.noteActivity()
        h.advance(to: 109.9)
        #expect(h.ends.isEmpty)
        h.advance(to: 110)
        #expect(h.ends == [.ordinary])
        await h.tearDown()
    }

    @Test func theOneHourLimitHoldsWhileReconnectingWithoutResettingItsOrigin() async throws {
        let h = try await H.make()
        let companion = try await h.attached(cutoff: 4_000)
        h.computer.script(.realtimeToken, [.hold])
        h.speak(at: 50, companion)
        h.advance(to: 100)
        h.peers[0].lose()
        try #require(await realtimeEventually { h.computer.isHolding(.realtimeToken) })
        var second = 150.0
        while second < 3_600 {
            companion.noteActivity()
            h.advance(to: second)
            second += 50
        }
        companion.noteActivity()
        h.advance(to: 3_599.9)
        #expect(h.ends.isEmpty)
        h.advance(to: 3_600)
        #expect(h.ends == [.ordinary])
        #expect(companion.elapsedSeconds == 3_600)
        await h.tearDown()
    }

    // MARK: Pairing and account

    @Test(arguments: ["pairing", "account"])
    func losingThePairingOrAccountStopsAnIdleCallAndVetoesItsWrites(_ variant: String) async throws {
        let h = try await H.make()
        let companion = try await h.attached()
        companion.setAudioAllowed(true)
        try h.peers[0].deliver(H.usage(1))
        try await Task.sleep(for: .milliseconds(20))
        if variant == "pairing" {
            try h.fixture.store.retain(only: [])
        } else {
            let deletion = h.fixture.client.accountDeletionGate
            deletion.reportDeleted(accountID: nil, generation: try deletion.activeGeneration())
        }
        try #require(await realtimeEventually { h.ends == [.pairingLost] })
        #expect(h.peers[0].mediaStopped && !h.peers[0].microphoneSending)
        h.advance(to: 60)
        try await Task.sleep(for: .milliseconds(50))
        #expect(h.computer.count(.realtimeCallReport) == 0)
        #expect(h.computer.count(.realtimeCallEnded) == 0)
        await h.tearDown()
    }
}

// MARK: - Pass clock

@Suite struct GeminiPassClockTests {
    private let anchor = ContinuousClock.now
    private let epoch: UInt64 = 1_800_000_000_000

    @Test func deadlinesComeFromOneAnchorAndIgnoreLaterWallClockReads() {
        var clock = GeminiPassClock(anchor: anchor, anchorEpochMs: epoch)
        #expect(clock.instant(forEpochMs: epoch + 120_000) == anchor + .seconds(120))
        #expect(clock.epochMs(at: anchor + .seconds(30)) == epoch + 30_000)
        // `accept` is mutating, which #expect can't call directly.
        let expired = clock.accept(expiresAtMs: epoch + 10_000, at: anchor + .seconds(10))
        #expect(!expired, "an expired pass is refused")
        #expect(clock.cutoff == nil)
        let live = clock.accept(expiresAtMs: epoch + 120_000, at: anchor)
        #expect(live)
        #expect(clock.cutoff == anchor + .seconds(120))
    }

    @Test func renewalsMoveTheCutoffEitherWayAndScheduleAtHalfTheRemainingTime() {
        var clock = GeminiPassClock(anchor: anchor, anchorEpochMs: epoch)
        _ = clock.accept(expiresAtMs: epoch + 120_000, at: anchor)
        #expect(clock.nextRenewal(after: anchor) == anchor + .seconds(60))
        _ = clock.accept(expiresAtMs: epoch + 100_000, at: anchor + .seconds(60))
        #expect(clock.cutoff == anchor + .seconds(100))
        #expect(clock.nextRenewal(after: anchor + .seconds(60)) == anchor + .seconds(80))
        _ = clock.accept(expiresAtMs: epoch + 120_000, at: anchor + .seconds(60))
        #expect(clock.nextRenewal(after: anchor + .seconds(60)) == anchor + .seconds(90))
        _ = clock.accept(expiresAtMs: epoch + 120_000, at: anchor + .seconds(110))
        #expect(clock.nextRenewal(after: anchor + .seconds(110)) == anchor + .seconds(120),
                "never sooner than ten seconds after the reply")
        #expect(clock.nextRenewal(after: anchor + .seconds(120)) == nil)
    }
}

extension Result where Success == Void {
    var isSuccess: Bool {
        if case .success = self { return true }
        return false
    }
}
