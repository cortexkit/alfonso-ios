import Foundation
import SubcFed
import Testing
@testable import Alfonso

/// The recorded calls of a move, by the name of each case.
enum MoveSamples {
    static let folder = TestFolders.fixtures
        .appendingPathComponent("agent-move-v1", isDirectory: true)
    static let waitingFolder = folder.deletingLastPathComponent().appendingPathComponent("agent-move-waiting-v1", isDirectory: true)
    static let agentID = "agent_0000000000000042"
    static let a = String(repeating: "a", count: 32), b = String(repeating: "b", count: 32)
    static let c = String(repeating: "c", count: 32), d = String(repeating: "d", count: 32)
    static let files = ["admission", "progress", "outcomes", "participant-refused", "diverged-advanced-reason", "diverged-advanced",
                        "diverged-unknown", "targets", "moves-list", "folder-missing"] + importFiles
    static let waitingFiles = ["waiting", "late-import", "carried", "retire"]
    /// Moves that the new computer stops while it takes the data over.
    static let importFiles = ["diverged-import-local-advanced", "diverged-import-local-advanced-no-ref", "import-participant-failed"]

    struct Case {
        let name: String
        let method: String
        let params: [String: Any]
        let isRefusal: Bool
        let bytes: Data

        var answer: MovingComputer.Answer { isRefusal ? .refusal(bytes) : .reply(bytes) }
    }

    /// The cases of one file that are a call of one of the move's operations and its one answer.
    static func cases(_ file: String, in folder: URL = folder) throws -> [Case] {
        let raw = try Data(contentsOf: folder.appendingPathComponent(file + ".json"))
        let entries = try #require(JSONSerialization.jsonObject(with: raw) as? [[String: Any]])
        return try entries.compactMap { entry in
            guard let request = entry["request_bytes"] as? String, let reply = entry["reply_bytes"] as? String,
                  let outcome = entry["outcome"] as? String, ["response", "error"].contains(outcome) else { return nil }
            let call = try #require(JSONSerialization.jsonObject(with: Data(request.utf8)) as? [String: Any])
            let method = try #require(call["method"] as? String)
            guard ComputerMoveWire.operations.contains(method) else { return nil }
            return Case(name: try #require(entry["case"] as? String), method: method,
                        params: try #require(call["params"] as? [String: Any]), isRefusal: outcome == "error", bytes: Data(reply.utf8))
        }
    }

    static func named(_ name: String, in file: String, folder: URL = folder) throws -> Case {
        try #require(try cases(file, in: folder).first { $0.name == name }, "no case \(name) in \(file)")
    }

    static func record(_ name: String, in file: String, folder: URL = folder) throws -> ComputerMoveRecord {
        let sample = try named(name, in: file, folder: folder)
        let body = try FedManagementClient.decodeReply(body: sample.bytes, method: sample.method)
        if sample.method == FedOperation.agentMoves.rawValue { return try #require(try ComputerMoveWire.moves(body).moves.first) }
        return try ComputerMoveWire.record(body)
    }

    /// The recorded move while it waits, with `changes` in place of its members.
    static func move(_ changes: [String: Any] = [:]) throws -> [String: Any] {
        let sample = try named("status-published", in: "progress")
        let reply = try #require(JSONSerialization.jsonObject(with: sample.bytes) as? [String: Any])
        return try #require(reply["result"] as? [String: Any]).merging(changes) { $1 }
    }

    static func result(_ value: Any) throws -> MovingComputer.Answer {
        .reply(try JSONSerialization.data(withJSONObject: ["result": value]))
    }

    static func moves(_ moves: [[String: Any]]) throws -> MovingComputer.Answer { try result(["moves": moves]) }

    static func refusal(_ code: String, detail: Any? = nil) throws -> MovingComputer.Answer {
        var body: [String: Any] = ["code": code, "message": "words that are never shown"]
        if let detail { body["detail"] = detail }
        return .refusal(try JSONSerialization.data(withJSONObject: body))
    }

    /// The JSON of `object` in one fixed spelling, to compare requests by.
    static func text(_ object: Any) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
    }
}

/// A paired computer that answers the calls of a move as it's told to, and remembers what it was asked.
actor MovingComputer: ManagementClient {
    enum Answer: Sendable {
        /// The bytes the module replied with, in their envelope.
        case reply(Data)
        /// The module's error body.
        case refusal(Data)
        /// The request may have arrived, and no answer came.
        case lost
        /// The same, for a call the transport can still say something about.
        case lostWithEffect(String)
        case notSent
    }

    struct Call: Equatable, Sendable {
        let method: String
        let params: String
    }

    nonisolated let computerID: String?
    private var offered = ComputerMoveWire.operations
    private var answers: [String: [Answer]] = [:]
    private var settled: [String: Answer] = [:]
    private(set) var calls: [Call] = []
    private var held: Set<String> = []
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(_ computerID: String = "studio-key") { self.computerID = computerID }

    func offer(_ operations: Set<String>) { offered = operations }
    /// The answers to `operation`, one after the other. The last one stands.
    func answer(_ operation: FedOperation, _ next: Answer...) { answers[operation.rawValue] = next }
    func settle(_ effect: String, _ answer: Answer) { settled[effect] = answer }
    func hold(_ operation: FedOperation) { held.insert(operation.rawValue) }
    func release() {
        held.removeAll()
        waiting.forEach { $0.resume() }
        waiting.removeAll()
    }

    func count(_ operation: FedOperation) -> Int { calls.filter { $0.method == operation.rawValue }.count }
    private func sent(_ operation: FedOperation) -> [String] { calls.filter { $0.method == operation.rawValue }.map(\.params) }
    nonisolated func requests(_ operation: FedOperation) async throws -> sending [[String: Any]] {
        var requests: [[String: Any]] = []
        for text in await sent(operation) {
            requests.append(try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]))
        }
        return requests
    }
    nonisolated func keys(_ operation: FedOperation) async throws -> [String] {
        try await requests(operation).compactMap { $0["request_key"] as? String }
    }

    func isOperationAvailable(_ method: String) async -> Bool { offered.contains(method) }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        do { return try await callTracked(method: method, params: params).body } catch let error as ManagementTrackedCallError {
            throw error.underlying
        }
    }

    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        calls.append(Call(method: method, params: try MoveSamples.text(params)))
        if held.contains(method) { await withCheckedContinuation { waiting.append($0) } }
        guard var queue = answers[method], let answer = queue.first else {
            throw ManagementTrackedCallError(effect: nil, underlying: URLError(.unsupportedURL))
        }
        if queue.count > 1 { queue.removeFirst(); answers[method] = queue }
        if case .lostWithEffect(let effect) = answer {
            throw ManagementTrackedCallError(effect: effect, underlying: FedFailure.indeterminateMutation)
        }
        do { return ManagementTrackedReply(body: try Self.body(answer, method: method), effect: nil) } catch {
            throw ManagementTrackedCallError(effect: nil, underlying: error)
        }
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        guard let answer = settled[effect] else { throw FedSettledOutcomeError.timedOut }
        return try Self.body(answer, method: method)
    }

    private static func body(_ answer: Answer, method: String) throws -> Data {
        switch answer {
        case .reply(let data): return try FedManagementClient.decodeReply(body: data, method: method)
        case .refusal(let data):
            struct Refusal: Decodable { let code: String; let message: String; let detail: FedJSONValue? }
            let refusal = try JSONDecoder().decode(Refusal.self, from: data)
            throw FedFailure.moduleError(code: refusal.code, message: refusal.message, detail: refusal.detail)
        case .lost, .lostWithEffect: throw FedFailure.indeterminateMutation
        case .notSent: throw FedFailure.mutationNotSent(code: "not_sent")
        }
    }
}

/// Time that stands still until the test lets it go on.
final class MovePauses: Sendable {
    private struct State {
        var asked: [Duration] = []
        var waiting: [Int: CheckedContinuation<Void, any Error>] = [:]
    }

    private let state = LockedValue(State())

    var asked: [Duration] { state.withLock { $0.asked } }
    var isWaiting: Bool { state.withLock { !$0.waiting.isEmpty } }

    func pause(_ duration: Duration) async throws {
        let id = state.withLock { state in
            state.asked.append(duration)
            return state.asked.count
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                state.withLock { $0.waiting[id] = continuation }
                if Task.isCancelled { end(id) }
            }
        } onCancel: { end(id) }
    }

    /// Ends the pause that is running.
    func pass() {
        let waiting = state.withLock { state in
            defer { state.waiting.removeAll() }
            return Array(state.waiting.values)
        }
        waiting.forEach { $0.resume() }
    }

    private func end(_ id: Int) {
        state.withLock { $0.waiting.removeValue(forKey: id) }?.resume(throwing: CancellationError())
    }
}

/// One Fonso's move with fake computers, a fixed clock and stored starts of its own.
@MainActor
final class MoveRig {
    nonisolated static let now = Date(timeIntervalSince1970: 1_796_428_800)
    let studio = MovingComputer("studio-key")
    let home = MovingComputer("home-key")
    let pauses = MovePauses()
    let model: ComputerMoveModel
    let starts: ComputerMoveStarts
    var fleet: ComputerMoveFleet
    private(set) var placeChecks = 0
    private let clock: Clock
    private let suite = "computer-move-\(UUID().uuidString)"

    private final class Clock { var now = MoveRig.now; var keys = 0 }

    /// Studio, where the Fonso lives, is computer A of the recordings, and Home is computer B.
    init(homeIsPaired: Bool = true) {
        let clock = Clock()
        self.clock = clock
        starts = ComputerMoveStarts(defaults: UserDefaults(suiteName: suite)!)
        model = ComputerMoveModel(agentID: MoveSamples.agentID, name: "Cedar", starts: starts, now: { clock.now }, makeKey: {
            clock.keys += 1
            return "key-\(clock.keys)"
        }, pause: { [pauses] in try await pauses.pause($0) })
        fleet = ComputerMoveFleet(computers: [
            .init(client: studio, member: MoveSamples.a, name: "Studio", isConnected: true),
        ], holder: 0, confirmedMember: MoveSamples.a)
        if homeIsPaired { fleet.computers.append(.init(client: home, member: MoveSamples.b, name: "Home", isConnected: true)) }
        model.checkPlace = { [weak self] in self?.placeChecks += 1 }
    }

    deinit { UserDefaults.standard.removePersistentDomain(forName: suite) }

    /// The computer offers the move and holds none, and lists the recorded computers.
    func ready() async throws {
        await studio.answer(.agentMoves, try MoveSamples.moves([]))
        await studio.answer(.agentArchiveTargets, try targets())
        await studio.answer(.agentMove, try MoveSamples.named("move-accepted", in: "progress").answer)
        publish()
    }

    /// The person's computers in the recorded shape, with this story's names.
    func targets(_ changes: [String: [String: Any]] = [:]) throws -> MovingComputer.Answer {
        let sample = try MoveSamples.named("live-targets", in: "targets")
        let reply = try #require(JSONSerialization.jsonObject(with: sample.bytes) as? [String: Any])
        var result = try #require(reply["result"] as? [String: Any])
        let names = [MoveSamples.a: "Studio", MoveSamples.b: "Home", MoveSamples.c: "Workshop", MoveSamples.d: "Laptop"]
        result["targets"] = try #require(result["targets"] as? [[String: Any]]).map { target in
            let member = target["box"] as? String ?? ""
            return target.merging(["name": names[member] ?? ""]) { $1 }.merging(changes[member] ?? [:]) { $1 }
        }
        return try MoveSamples.result(result)
    }

    func publish() { model.update(name: "Cedar", fleet: fleet) }
    func pass(_ seconds: TimeInterval) { clock.now += seconds }

    /// Opens the Setup tab and waits until the row can stand there.
    func open() async throws {
        model.setVisible(true)
        try #require(await WatchTestSupport.eventually { self.model.canChoose })
    }

    func tile(_ member: String) async throws -> ComputerMoveModel.Tile {
        await model.readTargets()
        return try #require(model.tiles(now: Self.now).first { $0.member == member })
    }

    /// Lets the page's next read happen and waits for it.
    func tick() async throws {
        try #require(await WatchTestSupport.eventually { self.pauses.isWaiting })
        pauses.pass()
    }

    func action() -> ComputerMoveCard.Action? {
        if case .moving(_, _, _, let action, _)? = model.card { return action }
        return nil
    }

    func note() -> String? {
        if case .moving(_, _, _, _, let note)? = model.card { return note }
        return nil
    }

    func steps() -> [ComputerMoveCard.Step] {
        if case .moving(_, _, let steps, _, _)? = model.card { return steps }
        return []
    }
}
