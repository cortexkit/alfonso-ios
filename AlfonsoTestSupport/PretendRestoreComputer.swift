import Foundation
import Testing
@testable import Alfonso

/// A paired computer for the pages about its return and its automations. A test decides what it offers and answers, and can stop a
/// change just before it leaves the phone or before its answer comes back.
actor PretendRestoreComputer: RestoreConnection {
    enum Point: Hashable, Sendable { case leaving(Int), answer(Int) }

    struct Sent: Equatable, Sendable {
        let method: String
        let params: String
    }

    private var offers: RestoreOffers?
    private var overview: Data
    private var answers: [String: [Result<Data, any Error>]] = [:]
    private var watches: [ScriptedWatch] = []
    private var observers: [UUID: AsyncStream<Void>.Continuation] = [:]
    private var held: Set<Point> = []
    private var stopped: [Point: CheckedContinuation<Void, Never>] = [:]
    private(set) var reads: [Sent] = []
    /// The changes that left the phone.
    private(set) var changes: [Sent] = []
    private(set) var attempts = 0
    private(set) var watchesOpened = 0

    init(_ offers: RestoreOffers?, overview: Data = FlowComputer.overview([])) {
        self.offers = offers
        self.overview = overview
    }

    static let everything = RestoreOffers(session: 1, reads: true, watches: true, ticks: true, reviews: true, choices: true)

    func restoreOffers() async -> RestoreOffers? { offers }

    func reachabilityChanges(includeSessionReplacements: Bool, includeCatalogChanges: Bool) async -> AsyncStream<Void> {
        #expect(includeSessionReplacements && includeCatalogChanges)
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
        continuation.onTermination = { [weak self] _ in Task { await self?.forget(id) } }
        observers[id] = continuation
        continuation.yield()
        return stream
    }

    private func forget(_ id: UUID) { observers[id] = nil }

    func change(_ offers: RestoreOffers?) {
        self.offers = offers
        for observer in observers.values { observer.yield() }
    }

    func serve(_ overview: Data) { self.overview = overview }
    /// What this call answers next. The last answer stays.
    func answer(_ operation: FedOperation, _ answer: Result<Data, any Error>) { answers[operation.rawValue, default: []].append(answer) }
    func open(_ watch: ScriptedWatch) { watches.append(watch) }

    func isOperationAvailable(_ method: String) async -> Bool {
        [FedOperation.flowOverview, .flowEnable, .flowDisable].map(\.rawValue).contains(method)
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        guard method == FedOperation.restoreWatch.rawValue, params.isEmpty, !watches.isEmpty else {
            throw ManagementWatchEnd(reason: ManagementWatchEnd.notWatch)
        }
        watchesOpened += 1
        return watches.removeFirst()
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if method == FedOperation.flowOverview.rawValue { return overview }
        reads.append(.init(method: method, params: try Self.text(params)))
        return try next(method)
    }

    func callTracked(method: String, params: [String: any Sendable],
                     dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        let allowed = try #require(dispatchAllowed)
        attempts += 1
        let attempt = attempts
        await pause(at: .leaving(attempt))
        guard allowed(), offers != nil else {
            throw ManagementTrackedCallError(effect: nil, underlying: UndispatchedCallError(ManagementDispatchVeto()))
        }
        changes.append(.init(method: method, params: try Self.text(params)))
        await pause(at: .answer(attempt))
        do { return .init(body: try next(method), effect: "effect-\(attempt)") } catch {
            throw ManagementTrackedCallError(effect: "effect-\(attempt)", underlying: error)
        }
    }

    /// The connection can't say either what became of a change whose answer was lost.
    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data { throw URLError(.timedOut) }

    func hold(_ point: Point) { held.insert(point) }
    func release(_ point: Point) {
        held.remove(point)
        stopped.removeValue(forKey: point)?.resume()
    }

    private func pause(at point: Point) async {
        if held.contains(point) { await withCheckedContinuation { stopped[point] = $0 } }
    }

    private func next(_ method: String) throws -> Data {
        guard var left = answers[method], let answer = left.first else { throw URLError(.networkConnectionLost) }
        if left.count > 1 { left.removeFirst() }
        answers[method] = left
        return try answer.get()
    }

    private static func text(_ params: [String: any Sendable]) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: params, options: .sortedKeys), as: UTF8.self)
    }
}

/// The recordings of a computer's return and of the review of its automations, as the services wrote them.
enum RestoreSamples {
    private static func json(_ folder: String) throws -> Any {
        let url = TestFolders.repository.appendingPathComponent("Packages/SignedKit/bridge/fixtures/\(folder)/cases.json")
        return try JSONSerialization.jsonObject(with: Data(contentsOf: url))
    }

    static func data(_ object: Any?) throws -> Data { try JSONSerialization.data(withJSONObject: #require(object)) }

    /// A reading of `callosum.restore_read`, changed by `edit`.
    static func status(_ name: String, edit: (inout [String: Any]) -> Void = { _ in }) throws -> Data {
        let cases = try #require(try json("restore-status-v1") as? [[String: Any]])
        var reading = try #require(cases.first { $0["case"] as? String == name }?["response"] as? [String: Any])
        edit(&reading)
        return try data(reading)
    }

    /// One choice with everything around it. The first keeps all automations off, the second switches them back on.
    static func receipt(_ index: Int) throws -> [String: Any] {
        try #require(try json("restore-receipts-v1-pretag") as? [[String: Any]])[index]
    }

    static func review(_ name: String) throws -> [String: Any] {
        try #require((try json("restore-review-v1-pretag2") as? [String: Any])?[name] as? [String: Any])
    }
}
