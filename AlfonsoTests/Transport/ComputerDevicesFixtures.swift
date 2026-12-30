import Foundation
import Testing
@testable import Alfonso
@testable import AlfonsoTestSupport

enum DevicePageRecording {
    static let computer = "8cc5e76e360c2208d19ea6a490354c2f"
    static let phone = "fbb9909c372069e8fb2edcbd4ef1f17a"
    static let target = "f607f61561f553af45ab936be7baa672"
    static let lostTarget = "daba700a7d933651835618c4a927d9ed"
    static let unregisteredTarget = "7f343b4e27b5f5b85a5c9ec725811987"
    static let unpair = "unpair-yes-to-check-and-new-signed-effect"
    static let lost = "unpair-lost-reply-readback-only"
    static let introduce = "introduction-confirmed-with-duplicate-in-flight"
    static let leave = "leave-then-old-pairing-id-on-new-pairing"
    static let main = "peer-is-main-read-and-watch"

    static func steps(_ id: String) throws -> [[String: Any]] {
        let url = TestFolders.repository.appendingPathComponent("AlfonsoTests/Fixtures/computer-page-v1/vectors.json")
        let book = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: [[String: Any]]])
        return try #require(book["cases"]?.first { $0["id"] as? String == id }?["steps"] as? [[String: Any]])
    }

    static func body(_ id: String, _ index: Int = 0, field: String = "reply",
                     edit: (inout [String: Any]) -> Void = { _ in }) throws -> Data {
        var object = try #require((try steps(id)[index]["outcome"] as? [String: Any])?[field] as? [String: Any])
        edit(&object)
        return try data(object)
    }

    static func params(_ id: String, _ index: Int) throws -> Data {
        try data(#require((try steps(id)[index]["request"] as? [String: Any])?["params"]))
    }

    static func refusal(_ id: String, _ index: Int = 0) throws -> ManagementCallError {
        let object = try #require((try steps(id)[index]["outcome"] as? [String: Any])?["error"] as? [String: String])
        return .init(message: try #require(object["message"]), code: try #require(object["code"]))
    }

    static func data(_ object: Any) throws -> Data { try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) }
}

/// Stalls at the actual write check or after a frame went out, independently of the page and its tasks.
actor DevicePageTestComputer: ComputerDevicesConnection {
    enum Point: Hashable, Sendable { case write, answer }
    enum Finish: Sendable { case answer(Data), error(ManagementCallError), lost, unsent }

    struct Request: Equatable, Sendable {
        let method: String
        let params: Data
    }

    private let live = LockedValue<UInt64?>(19)
    private var observers: [UUID: AsyncStream<Void>.Continuation] = [:]
    private var page: Data
    private var proof: Data
    private let operations: Set<String>
    private var finish: Finish = .answer(Data("{}".utf8))
    private var proofReads = 0
    private var held: Set<Point> = []
    private var waiting: [Point: CheckedContinuation<Void, Never>] = [:]
    private var watchToOpen: ScriptedWatch?
    private(set) var changes: [Request] = []
    private(set) var attempts = 0
    private(set) var ends = 0
    private(set) var reads = 0
    private(set) var checks = 0
    private(set) var duplicateWrites = 0
    private(set) var lookedUp: [String] = []
    private var settlement: Data?

    init(page: Data, proof: Data = Data(#"{"state":"accepted","session_proven":true}"#.utf8),
         offers: [FedOperation] = [.computerPageRead, .phoneUnpair, .phoneIntroduce, .phoneRename, .phoneLeave],
         watch: ScriptedWatch? = nil) {
        self.page = page
        self.proof = proof
        self.operations = Set((offers + (watch == nil ? [] : [.computerPageWatch]) + [.ownProofRead]).map(\.rawValue))
        watchToOpen = watch
    }

    func liveSessionSerial() async -> UInt64? { presenceSessionSerial() }
    nonisolated func presenceSessionSerial() -> UInt64? { live.withLock { $0 } }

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
    func setSession(_ session: UInt64?) {
        live.withLock { $0 = session }
        for observer in observers.values { observer.yield() }
    }

    func serve(_ page: Data) { self.page = page }
    func result(_ finish: Finish) { self.finish = finish }
    func recordSettledReply(_ body: Data) { settlement = body }
    func installationWasRead() -> Bool { proofReads > 0 && checks >= 7 }
    func hold(_ point: Point) { held.insert(point) }
    func release(_ point: Point) {
        held.remove(point)
        waiting.removeValue(forKey: point)?.resume()
    }

    private func pause(_ point: Point) async {
        if held.contains(point) { await withCheckedContinuation { waiting[point] = $0 } }
    }

    func isOperationAvailable(_ method: String) async -> Bool {
        checks += 1
        return operations.contains(method)
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        #expect(params.isEmpty)
        if method == FedOperation.ownProofRead.rawValue {
            proofReads += 1
            return proof
        }
        #expect(method == FedOperation.computerPageRead.rawValue)
        reads += 1
        return page
    }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        #expect(method == FedOperation.computerPageWatch.rawValue && params.isEmpty)
        guard let watch = watchToOpen else { throw ManagementWatchEnd(reason: ManagementWatchEnd.notWatch) }
        watchToOpen = nil
        return watch
    }

    func callTracked(method: String, params: [String: any Sendable],
                     dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        let allowed = try #require(dispatchAllowed)
        attempts += 1
        let effect = "device-effect-\(attempts)"
        defer { ends += 1 }
        await pause(.write)
        guard allowed() else { throw ManagementTrackedCallError(effect: nil, underlying: UndispatchedCallError(ManagementDispatchVeto())) }
        if case .unsent = finish {
            // A transport that considers writing a second time must ask again.
            if allowed() { duplicateWrites += 1 }
            throw ManagementTrackedCallError(effect: nil, underlying: UndispatchedCallError(ManagementDispatchVeto()))
        }
        changes.append(.init(method: method, params: try DevicePageRecording.data(params)))
        await pause(.answer)
        switch finish {
        case .answer(let body): return .init(body: body, effect: effect)
        case .error(let error): throw ManagementTrackedCallError(effect: effect, underlying: error)
        case .lost, .unsent: throw ManagementTrackedCallError(effect: effect, underlying: URLError(.networkConnectionLost))
        }
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        lookedUp.append(effect)
        if let settlement { return settlement }
        throw URLError(.timedOut)
    }
}
