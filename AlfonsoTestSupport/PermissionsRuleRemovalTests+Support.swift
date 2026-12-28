import Foundation
import SubcFed
import Testing
@testable import Alfonso

enum RemovalInventoryFixture {
    static func row(id: String = "rule", scope: String = "target_rule") -> [String: Any] {
        ["id": id, "module": "plexus", "holder": ["kind": "any"], "subject_label": "Send mail",
         "scope": scope, "scope_label": "To private-target@example.test", "granted_at_ms": 1_000_000]
    }

    static func list(_ rows: [[String: Any]], version: String = "v", status: String = "ok") throws -> Data {
        let module: [String: Any] = ["module": "plexus", "status": status, "grants": rows]
        return try JSONSerialization.data(withJSONObject: ["result": ["version": version, "modules": [module]]])
    }
}

actor RemovalFixtureClient: ManagementClient {
    enum RevokeReply: Sendable { case pending, lost, refused, notSent, moduleUnreachable }

    nonisolated let computerID: String?

    private(set) var versions: [String?] = []
    private(set) var writes: [String] = []
    private(set) var checkedEffects: [String] = []
    private var inventories: [Data] = []
    private var settlements: [Result<Data, any Error>] = []
    private var reply: RevokeReply = .lost
    private var nextReadGate: RemovalTestGate?
    private var nextDispatchGate: RemovalTestGate?
    private var nextReplyGate: RemovalTestGate?

    init(computerID: String? = nil) { self.computerID = computerID }

    func enqueue(_ list: Data, gate: RemovalTestGate? = nil) {
        inventories.append(list)
        if let gate { nextReadGate = gate }
    }

    func respond(_ reply: RevokeReply, dispatchGate: RemovalTestGate? = nil, replyGate: RemovalTestGate? = nil) {
        self.reply = reply
        nextDispatchGate = dispatchGate
        nextReplyGate = replyGate
    }

    func settle(with result: Result<Data, any Error>) { settlements.append(result) }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        #expect(method == FedOperation.permissionsRevoke.rawValue)
        checkedEffects.append(effect)
        guard !settlements.isEmpty else { throw FedSettledOutcomeError.timedOut }
        return try settlements.removeFirst().get()
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        #expect(method == FedOperation.permissionsListAll.rawValue)
        versions.append(params["since_version"] as? String)
        guard !inventories.isEmpty else { throw FedFailure.disconnected }
        let data = inventories.removeFirst()
        let gate = nextReadGate
        nextReadGate = nil
        await gate?.pause()
        return try FedManagementClient.decodeReply(body: data, method: method)
    }

    func callTracked(method: String, params: [String: any Sendable],
                     dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        #expect(method == FedOperation.permissionsRevoke.rawValue)
        #expect(Set(params.keys) == ["id", "module"] && params["module"] as? String == "plexus")
        let id = try #require(params["id"] as? String)
        let dispatchGate = nextDispatchGate
        nextDispatchGate = nil
        await dispatchGate?.pause()
        guard dispatchAllowed?() != false else { throw UndispatchedCallError(ManagementDispatchVeto()) }
        let replyGate = nextReplyGate
        let outcome = reply
        nextReplyGate = nil
        if outcome != .notSent { writes.append(id) }
        let lostEffect = "lost-effect-\(writes.count)"
        await replyGate?.pause()
        switch outcome {
        case .pending: return .init(body: Data(#"{"outcome":"pending"}"#.utf8), effect: "effect")
        case .lost: throw ManagementTrackedCallError(effect: lostEffect, underlying: FedFailure.disconnected)
        case .refused: return .init(body: Data(#"{"outcome":"refused"}"#.utf8), effect: "effect")
        case .notSent: throw UndispatchedCallError(FedFailure.disconnected)
        case .moduleUnreachable: return .init(body: Data(#"{"outcome":"module_unreachable"}"#.utf8), effect: "effect")
        }
    }
}

actor RemovalTestGate {
    private var arrival: CheckedContinuation<Void, Never>?
    private var suspension: CheckedContinuation<Void, Never>?
    private var arrived = false

    func pause() async {
        await withCheckedContinuation { suspension = $0; arrived = true; arrival?.resume(); arrival = nil }
    }

    func waitForArrival() async {
        if !arrived { await withCheckedContinuation { arrival = $0 } }
    }

    func resume() { suspension?.resume(); suspension = nil }
}
