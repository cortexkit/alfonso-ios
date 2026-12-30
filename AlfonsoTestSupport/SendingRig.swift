import CryptoKit
import Foundation
import SignedKit
import SubcFed
import Testing
@testable import Alfonso
@testable import AlfonsoBase

/// A phone that sends by the shared rules, with its storage in a folder of its own, a clock that the test turns, and pretend computers.
@MainActor
final class SendingRig {
    typealias Rules = SendingRules

    let folder: URL
    let clock = TurnedClock()
    let studio = PretendSendingComputer("studio")
    let laptop = PretendSendingComputer("laptop")
    /// Where the Fonsos are. One that isn't in it can't be placed yet.
    var fonsos: [String: Rules.Place] = ["mila": .at(chat: .init(computer: "studio", harness: "opencode2", session: "ses_1"))]
    private(set) var store: WrittenStore
    private(set) var drafts: UnsentDraftStore
    private(set) var computers: SendingComputers
    private(set) var driver: OutboxDriver
    private(set) var woken: [String] = []

    init(protectedDataAvailable: Bool = true) {
        folder = FileManager.default.temporaryDirectory.appending(path: "sending-\(UUID().uuidString)", directoryHint: .isDirectory)
        store = WrittenStore(directory: folder, protectedDataAvailable: protectedDataAvailable)
        drafts = UnsentDraftStore(storage: store)
        computers = SendingComputers(hasEnded: { _ in false })
        driver = OutboxDriver(store: store, drafts: drafts, computers: computers, clock: clock.sending)
        connect()
    }

    private func connect() {
        driver.hands.place = { [weak self] in self?.fonsos[$0] }
        driver.hands.draft = { [weak self] in
            guard case let .at(chat)? = self?.fonsos[$0] else { return nil }
            return .init(computer: chat.computer, place: .chat, id: chat.session)
        }
        driver.hands.wake = { [weak self] fonso, _ in self?.woken.append(fonso) }
        computers.follow([studio, laptop])
    }

    /// Lets the six seconds go by after which a page says that a message waits. To be called while it's under way.
    func showsWaits(after operation: String) async throws {
        try #require(await eventually { studio.asked(operation).count == 1 && clock.isWaitedFor })
        clock.turn(by: 6_000)
    }

    /// The first chat's list has these messages as refused, and its computer can send them again as a whole. Keep the result for as long
    /// as the test needs that: without it the outbox knows no open chat.
    func chatOffersAgain(_ ids: String..., by outbox: OutboxDriver? = nil) -> ChatOwnMessages {
        let own = ChatOwnMessages(outbox: outbox ?? driver, store: .scratch(),
                                  chat: .init(computer: "studio", harness: "opencode2", session: "ses_1"), fonso: "mila")
        own.open()
        own.list(Self.refuses(ids))
        return own
    }

    static func refuses(_ ids: [String]) -> ChatOwnMessages.Listed {
        let entries = ChatListSample.read(ids.map { .waiting("Words", id: $0, state: "refused", ["reason": "runner_unavailable"]) })
        return .init(entries: entries, givesBack: true, retryModel: .init(provider: "sample", model: "green"), isSure: true, opening: 1)
    }

    /// iOS ends the app, and the person opens it again. The storage has got everything by then that it was asked to keep.
    func endAndOpenAgain() async {
        _ = await eventually { !driver.isWriting }
        store = WrittenStore(directory: folder)
        drafts = UnsentDraftStore(storage: store)
        computers = SendingComputers(hasEnded: { _ in false })
        driver = OutboxDriver(store: store, drafts: drafts, computers: computers, clock: clock.sending)
        connect()
        await driver.start()
    }

    static func letter(_ text: String, to fonso: String = "mila", id: String = OutboxDriver.newID(), files: [Rules.File] = [],
                       written: Int64 = TurnedClock.begin) -> Rules.Letter {
        .init(id: id, to: .fonso(fonso: fonso, mode: .steer), text: text, files: files, written: written)
    }

    /// A photo as the composer hands it over, with its bytes.
    static func photo(_ bytes: Data = Data(repeating: 7, count: 300)) -> (file: Rules.File, new: WrittenStore.NewFile) {
        let id = UUID().uuidString, sha = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let new = WrittenStore.NewFile(id: id, bytes: .data(bytes), name: "sea.jpg", mime: "image/jpeg", size: bytes.count, sha256: sha, longSide: 40)
        return (.init(id: id, storedAs: "", name: "sea.jpg", mime: "image/jpeg", size: UInt64(bytes.count), sha256: sha, longSide: 40), new)
    }

    func eventually(_ condition: @MainActor () async -> Bool) async -> Bool { await WatchTestSupport.eventually(condition) }
}

extension OutboxDriver {
    /// For a chat that a test sends nothing in. Its storage is a folder of its own, and it knows no computer.
    static func scratch() -> OutboxDriver {
        let store = WrittenStore(directory: FileManager.default.temporaryDirectory.appending(path: "sending-\(UUID().uuidString)", directoryHint: .isDirectory))
        return OutboxDriver(store: store, drafts: UnsentDraftStore(storage: store), computers: SendingComputers(hasEnded: { _ in false }))
    }
}

extension SendingRules.Message {
    /// Whether a page says that it waits for a session with this computer. By then it's known where its Fonso is.
    func isWaiting(for computer: String) -> Bool { if case .waiting(what: .computer(computer), _, _) = state { true } else { false } }
}

/// A clock that stands until the test turns it.
final class TurnedClock: Sendable {
    /// An invented day in 2027.
    static let begin: Int64 = 1_800_000_000_000

    private struct State {
        var now: Int64 = 0
        var sleepers: [UUID: (until: Int64, wake: CheckedContinuation<Void, any Error>)] = [:]
    }

    private let state = LockedValue(State())

    var sending: SendingClock {
        SendingClock(steady: { self.state.withLock { $0.now } },
                     real: { Date(timeIntervalSince1970: Double(Self.begin + self.state.withLock { $0.now }) / 1000) },
                     wait: { try await self.sleep($0) })
    }

    var isWaitedFor: Bool { state.withLock { !$0.sleepers.isEmpty } }

    /// Whether somebody waits for a moment that is at most this far away. A test that turns the clock to the next try has to ask for this one:
    /// as long as a refusal hasn't been read, the outbox waits for a later moment, and the next try would then be counted from the turned time.
    func isWaitedFor(within milliseconds: Int64) -> Bool { state.withLock { state in state.sleepers.values.contains { $0.until <= state.now + milliseconds } } }

    func turn(by milliseconds: Int64) {
        state.withLock { state -> [CheckedContinuation<Void, any Error>] in
            state.now += milliseconds
            let due = state.sleepers.filter { $0.value.until <= state.now }
            for id in due.keys { state.sleepers[id] = nil }
            return due.values.map(\.wake)
        }.forEach { $0.resume() }
    }

    private func sleep(_ milliseconds: Int64) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (wake: CheckedContinuation<Void, any Error>) in
                let isOver = state.withLock { state in
                    if Task.isCancelled { return true }
                    state.sleepers[id] = (state.now + milliseconds, wake)
                    return false
                }
                if isOver { wake.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            state.withLock { $0.sleepers.removeValue(forKey: id) }?.wake.resume(throwing: CancellationError())
        }
    }
}

/// A paired computer that answers what the test says, and keeps what it was asked.
final class PretendSendingComputer: SendingComputer, ModuleRoutingClient {
    struct Asked: Sendable {
        let service: String
        let operation: String
        let params: Data
        let piece: Data?

        /// A member of the parameters.
        subscript(_ name: String) -> Any? { (try? JSONSerialization.jsonObject(with: params) as? [String: Any])?[name] }
    }

    enum Answer: Sendable {
        case body(String)
        case refused(String, detail: String? = nil)
        case notRun(String)
        case lost
        /// The receipt for the message that the request names, which now waits at the computer.
        case accepted
        /// The same receipt, once the test lets go of it with `letGo`.
        case acceptedLater
        /// A recorded receipt, with the id of the message that the request names in the place of the recorded one.
        case recorded(receipt: String)
        /// Waits until the test lets go of it with `letGo`.
        case held(then: String)
    }

    private struct State {
        var session: SendingSession?
        var listeners: [AsyncStream<Void>.Continuation] = []
        var asked: [Asked] = []
        var answers: [String: [Answer]] = [:]
        var held: [CheckedContinuation<Void, Never>] = []
        var reaches = 0
        var chat: ChatListComputer?
        var takesUploads = false
        var holdsBack = false
    }

    let computerID: String?
    private let state = LockedValue(State())
    /// Serves the chats of this computer, for a test that opens one.
    var chat: ChatListComputer? {
        get { state.withLock { $0.chat } }
        set { state.withLock { $0.chat = newValue } }
    }

    init(_ id: String) { computerID = id }

    var asked: [Asked] { state.withLock { $0.asked } }
    var reaches: Int { state.withLock { $0.reaches } }
    func asked(_ operation: String) -> [Asked] { asked.filter { $0.operation == operation } }

    /// Takes every file that is brought in one piece, however large it is.
    func takesUploads() { state.withLock { $0.takesUploads = true } }

    /// The next request stands right before it leaves until the test lets go of it with `letGo`.
    func holdsBack() { state.withLock { $0.holdsBack = true } }
    var isHoldingBack: Bool { state.withLock { !$0.held.isEmpty } }

    /// The next answers to an operation. The last one stays.
    func answers(_ operation: String, _ answers: Answer...) { state.withLock { $0.answers[operation] = answers } }

    func comes(_ session: SendingSession = .init(serial: 1, wakesSleeping: true, pieceBytes: 100, photos: .pieces(maxBytes: 100))) { stands(session) }
    func goes() { stands(nil) }

    private func stands(_ session: SendingSession?) {
        state.withLock { state in
            state.session = session
            return state.listeners
        }.forEach { $0.yield() }
    }

    func letGo() {
        state.withLock { state in
            defer { state.held = [] }
            return state.held
        }.forEach { $0.resume() }
    }

    func reachabilityChanges(includeSessionReplacements: Bool, includeCatalogChanges: Bool) async -> AsyncStream<Void> {
        let (stream, listener) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        state.withLock { $0.listeners.append(listener) }
        listener.yield()
        return stream
    }

    func sendingSession() async -> SendingSession? { state.withLock { $0.session } }
    func reach() async { state.withLock { $0.reaches += 1 } }

    private func answer(_ service: String, _ operation: String, _ params: [String: any Sendable], _ piece: Data?,
                        _ mayLeave: (@Sendable () -> Bool)?) async throws -> Data {
        if let chat, ChatListHost.isOfTheChat(operation) { return try await chat.call(method: operation, params: params) }
        guard state.withLock({ $0.session }) != nil else { throw UndispatchedCallError(FedFailure.disconnected) }
        if mayLeave != nil, state.withLock({ state in defer { state.holdsBack = false }; return state.holdsBack }) { await isLetGo() }
        guard mayLeave?() != false else { throw UndispatchedCallError(ManagementDispatchVeto()) }
        let asked = Asked(service: service, operation: operation, params: try JSONSerialization.data(withJSONObject: params, options: .sortedKeys), piece: piece)
        let answer = state.withLock { state -> Answer in
            state.asked.append(asked)
            if state.takesUploads, state.answers[operation] == nil {
                switch operation {
                case "upload.begin": return .body(#"{"upload_id":"upload","chunk_bytes":1048576,"destination":"prompt"}"#)
                case "upload.chunk": return .body(#"{"committed":\#((asked["offset"] as? Int ?? 0) + (piece?.count ?? 0))}"#)
                case "upload.finish": return .body(#"{"attachment_id":"upload","size":1}"#)
                default: break
                }
            }
            let known = state.answers[operation] ?? [.body(#"{"ok":true}"#)]
            if known.count > 1 { state.answers[operation]?.removeFirst() }
            return known[0]
        }
        switch answer {
        case let .body(text): return Data(text.utf8)
        case let .refused(code, detail):
            throw FedFailure.moduleError(code: code, detail: try detail.map { try JSONDecoder().decode(FedJSONValue.self, from: Data($0.utf8)) })
        case let .notRun(code): throw FedFailure.mutationNotSent(code: code)
        case .lost: throw FedFailure.indeterminateMutation
        case .accepted: return try receipt(for: asked)
        case let .recorded(text):
            var receipt = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] ?? [:]
            receipt["clientMessageId"] = asked["clientMessageId"]
            return try JSONSerialization.data(withJSONObject: receipt)
        case .acceptedLater:
            await isLetGo()
            return try receipt(for: asked)
        case let .held(text):
            await isLetGo()
            return Data(text.utf8)
        }
    }

    private func isLetGo() async { await withCheckedContinuation { wait in state.withLock { $0.held.append(wait) } } }

    /// It names the message, because one without its name proves nothing.
    private func receipt(for asked: Asked) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["ok": true, "duplicate": false, "held": true,
                                                    "clientMessageId": asked["clientMessageId"] as? String ?? ""])
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data { try await answer("prefrontal", method, params, nil, nil) }
    func call(method: String, params: [String: any Sendable], payload: Data) async throws -> Data { try await answer("prefrontal", method, params, payload, nil) }
    func call(method: String, params: [String: any Sendable], module: String) async throws -> Data { try await answer(module, method, params, nil, nil) }
    func callTracked(method: String, params: [String: any Sendable], dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        .init(body: try await answer("prefrontal", method, params, nil, dispatchAllowed), effect: nil)
    }
    func callTracked(method: String, params: [String: any Sendable], module: String, dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        .init(body: try await answer(module, method, params, nil, dispatchAllowed), effect: nil)
    }
    func uploadCall(method: String, params: [String: any Sendable], payload: Data?, module: String, dispatchAllowed: (@Sendable () -> Bool)?) async throws -> Data {
        try await answer(module, method, params, payload, dispatchAllowed)
    }
    func watch(method: String, params: [String: any Sendable], module: String) async throws -> any ManagementWatch { try await watch(method: method, params: params) }
    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        guard let chat, ChatListHost.isOfTheChat(method) else { throw CancellationError() }
        return try await chat.watch(method: method, params: params)
    }
    func isOperationAvailable(_ method: String) async -> Bool { true }
    func isOperationAvailable(_ method: String, module: String) async -> Bool { true }
}
