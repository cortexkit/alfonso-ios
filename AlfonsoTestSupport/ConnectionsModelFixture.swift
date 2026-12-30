import Foundation
import SubcFed
import Testing
@testable import Alfonso

enum ConnectionsFixture {
    /// A permission-list row for the connection rule in `rule()`.
    static func permissionRow(id: String = "rule", scope: String = "target_rule") -> [String: Any] {
        ["id": id, "module": "plexus", "holder": ["kind": "any"], "subject_label": "Send mail",
         "scope": scope, "scope_label": "To case@example.test", "granted_at_ms": 1_000_000]
    }

    static func permissionList(_ rows: [[String: Any]], version: String = "v", status: String = "ok") -> Data {
        data(["version": version, "modules": [["module": "plexus", "status": status, "grants": rows]]])
    }

    @MainActor static func permissionDriver(_ client: ConnectionsFixtureClient) -> PermissionDriver {
        let hands = AppPermissionHands(client: { $0 == client.id ? client : nil }, clock: { _ in nil }, registry: .shared)
        return PermissionDriver(computers: [.init(id: client.id, name: client.id.capitalized)], hands: hands)
    }

    static func unavailableAction(_ example: String, operation: FedOperation = .policiesList) throws -> Data {
        typealias Object = [String: Any]
        let file = TestFolders.fixtures
            .appendingPathComponent("person-action-rules-v1/unavailable-actions.json")
        let samples = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Object])
        let sample = try #require(samples[example])
        let request = try #require(sample["request"] as? Object)
        try #require(request["method"] as? String == operation.rawValue)
        let reply = try #require(sample["reply"] as? Object)
        let body = try #require(reply["body"] as? Object)
        let source = FedManagementClient.moduleSource(for: operation.rawValue)
        if reply["type"] as? String == "Error" {
            let code = try #require(body["code"] as? String)
            throw source.attributing(FedFailure.moduleError(code: code, message: nil, detail: nil))
        }
        try #require(reply["type"] as? String == "Response")
        return try FedManagementClient.decodeReply(body: data(body), method: operation.rawValue, source: source)
    }

    static let key = ConnectionKey(computerID: "home", connectionID: "connection")
    static let emptyAudit = data(["entries": [], "next_cursor": NSNull()])

    static func row(id: String = "connection", name: String = "Mail", account: String = "account",
                    owner: String = "direct", state: String = "active") -> [String: String] {
        ["connection_id": id, "app_key": "mail", "name": name, "account": account, "owner": owner, "state": state]
    }

    static func overview(_ rows: [[String: String]] = [row()]) -> Data { data(["connections": rows]) }

    static func searchOverview(_ search: [[String: Any]]) -> Data {
        data(["connections": [row()], "search": search])
    }

    static func searchLink(_ credential: String, connected: Bool = true, connectionID: String = "connection") -> [String: Any] {
        ["credential": credential, "connected": connected, "connection_id": connectionID]
    }

    static func policy(action: String = "send", setting: String? = nil, targets: [String] = ["email"]) -> [String: Any] {
        ["action": action, "title": "Send mail", "targets": targets, "in_force": "block", "default": "block",
         "words": ["to": "send mail to"], "setting": setting as Any? ?? NSNull()]
    }

    static func policies(_ rows: [[String: Any]] = [policy(), policy(action: "*", targets: [])],
                         rules: [[String: Any]] = [], omitted: Bool = false) -> Data {
        var body: [String: Any] = ["policies": rows, "rules": rules]
        if omitted { body["rules_omitted"] = 1 }
        return data(body)
    }

    static func rule(holder: [String: String] = ["kind": "any_local"], effect: String = "deny",
                     action: String = "send", target: String? = "Case@Example.test") -> [String: Any] {
        var rule: [String: Any] = ["id": "rule", "action": action, "title": "Send mail", "holder": holder, "effect": effect]
        if let target { rule["target"] = ["kind": "email", "scope": "exact", "value": target] }
        return rule
    }

    static func audit(_ id: Int, next: Int?) -> Data {
        data(["entries": [["journal_id": id, "ts": 100, "title": "Send mail", "targets": [],
                           "verdict_code": "allowed", "outcome_code": "failed"]], "next_cursor": next as Any? ?? NSNull()])
    }

    static func data(_ object: Any) -> Data { FleetTestReplies.data(object) }

    /// `permissions` are what the page offers removals from. The caller keeps them.
    @MainActor static func open(_ computer: ConnectionsFixtureClient, permissions: PermissionDriver? = nil) async throws -> ConnectionsModel {
        let model = ConnectionsModel()
        model.permissions = permissions
        model.updateComputers([computer.source], accountID: "signed-in")
        model.open()
        model.show(.init(computerID: computer.id, connectionID: "connection"))
        try await readTestProgress("initial Connections reads did not finish") {
            model.policies.value != nil && !model.isCheckingEditOperations
        }
        return model
    }
}

actor ConnectionsFixtureClient: ManagementClient, ConfigConsentSessions, GrantBatchSessionSnapshot {
    enum Reply: Sendable {
        case queueFull
        /// The whole recorded refusal, with its detail.
        case refusal(Data)
        case body(Data), offline, malformedOverview, lost(String?), notSent, refused(String), lookupUnknown, lookupIndeterminate

        func read() throws -> Data {
            switch self {
            case .body(let data): data
            case .queueFull: throw ManagementTrackedCallError(effect: nil, underlying: FedFailure.admissionQueueFull)
            case .offline: throw FedFailure.disconnected
            case .malformedOverview:
                try FedManagementClient.decodeReply(body: Data("[]".utf8), method: FedOperation.connectionsOverview.rawValue)
            case .lost(let effect): throw ManagementTrackedCallError(effect: effect, underlying: FedFailure.disconnected)
            case .notSent: throw UndispatchedCallError(FedFailure.disconnected)
            case .refused(let code):
                throw ManagementModuleSource(moduleID: "plexus", prefrontalModuleID: "prefrontal")
                    .attributing(FedFailure.moduleError(code: code, message: "not for display", detail: nil))
            case .refusal(let data):
                struct Frame: Decodable { let code: String, message: String?, detail: FedJSONValue? }
                let frame = try JSONDecoder().decode(Frame.self, from: data)
                throw ManagementModuleSource(moduleID: "plexus", prefrontalModuleID: "prefrontal")
                    .attributing(FedFailure.moduleError(code: frame.code, message: frame.message, detail: frame.detail))
            case .lookupUnknown: throw FedSettledOutcomeError.timedOut
            case .lookupIndeterminate: throw FedSettledOutcomeError.unknownEffect
            }
        }
    }

    struct Call: Sendable {
        let method: String
        let params: [String: any Sendable]
    }

    nonisolated let id: String
    nonisolated let computerID: String?
    nonisolated let sessionsInstalled = AsyncStream<Void> { $0.finish() }
    nonisolated let sessionsEnded = AsyncStream<Void> { $0.finish() }
    nonisolated let catalogsChanged = AsyncStream<Void> { $0.finish() }
    nonisolated func presenceSessionSerial() -> UInt64? { computerID == nil ? nil : 1 }
    func liveSessionSerial() async -> UInt64? { presenceSessionSerial() }
    nonisolated var source: PermissionsComputer { .init(id: id, name: id.capitalized, client: self) }
    private var replies: [String: Reply] = [:]
    private var queue: [String: [(Reply, ConnectionLatch?)]] = [:]
    private var firstPages: [String: (Reply, ConnectionLatch)] = [:]
    private var roster: [(id: String, name: String)] = []
    private var blocked: Set<String> = []
    private var dispatchGate: ConnectionLatch?
    private var retryGate: ConnectionLatch?
    private var replyGate: ConnectionLatch?
    private(set) var calls: [Call] = []
    private(set) var writes: [Call] = []
    private(set) var dispatchAttempts = 0
    private(set) var retryDispatchAttempts = 0
    private(set) var completedDispatchAttempts = 0
    private(set) var lookups = 0

    init(_ id: String = "home", withSession: Bool = false) {
        self.id = id
        computerID = withSession ? id : nil
    }

    func respond(_ operation: FedOperation, _ reply: Reply) { replies[operation.rawValue] = reply }
    /// With `limit` only to the reads that ask for as many rows from the start: a page's own reads go on beside those of the page above it.
    func respond(_ operation: FedOperation, _ reply: Reply, gate: ConnectionLatch, limit: UInt64) {
        firstPages[Self.key(operation.rawValue, limit, nil)] = (reply, gate)
    }
    func enqueue(_ operation: FedOperation, _ reply: Reply, gate: ConnectionLatch? = nil) {
        queue[operation.rawValue, default: []].append((reply, gate))
    }
    /// Only for the reads that go on after `cursor` with as many rows.
    func enqueue(_ operation: FedOperation, _ reply: Reply, limit: UInt64, cursor: UInt64) {
        queue[Self.key(operation.rawValue, limit, cursor), default: []].append((reply, nil))
    }
    private static func key(_ method: String, _ limit: UInt64?, _ cursor: UInt64?) -> String {
        "\(method)#\(limit.map(String.init) ?? "")@\(cursor.map(String.init) ?? "")"
    }
    func agents(_ agents: [(String, String)]) { roster = agents }
    func deny(_ operation: FedOperation) { blocked.insert(operation.rawValue) }
    func holdDispatch(_ gate: ConnectionLatch) { dispatchGate = gate }
    func holdRetryDispatch(_ gate: ConnectionLatch) { retryGate = gate }
    func holdReply(_ gate: ConnectionLatch) { replyGate = gate }

    func isOperationAvailable(_ method: String) async -> Bool {
        guard !blocked.contains(method) else { return false }
        // Existing connection fixtures speak the older service unless they supply a preparation reply.
        return method != FedOperation.rulesPrepare.rawValue || replies[method] != nil || queue[method]?.isEmpty == false
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        calls.append(.init(method: method, params: params))
        let page = Self.key(method, params["limit"] as? UInt64, params["cursor"] as? UInt64)
        if let first = firstPages[page] {
            await first.1.wait()
            return try first.0.read()
        }
        for key in [page, method] {
            guard let next = queue[key]?.first else { continue }
            queue[key]?.removeFirst()
            await next.1?.wait()
            return try next.0.read()
        }
        if let reply = replies[method] { return try reply.read() }
        switch method {
        case FedOperation.connectionsOverview.rawValue: return ConnectionsFixture.overview()
        case FedOperation.policiesList.rawValue: return ConnectionsFixture.policies()
        case FedOperation.auditList.rawValue: return ConnectionsFixture.emptyAudit
        case FedOperation.permissionsListAll.rawValue:
            return ConnectionsFixture.data(["version": "v", "modules": [["module": "plexus", "status": "ok", "grants": [[String: Any]]()]]])
        case FedOperation.agentFleetIdentity.rawValue, FedOperation.fleetStatus.rawValue:
            return FleetTestReplies.half(roster.map { ["agentId": $0.id, "displayName": $0.name] }, method: method)
        default: throw FedFailure.disconnected
        }
    }

    func callTracked(method: String, params: [String: any Sendable],
                     dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        #expect(dispatchAllowed != nil)
        return try await tracked(method: method, params: params, dispatchAllowed: dispatchAllowed)
    }

    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        try await tracked(method: method, params: params, dispatchAllowed: nil)
    }

    private func tracked(method: String, params: [String: any Sendable],
                         dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        dispatchAttempts += 1
        defer { completedDispatchAttempts += 1 }
        let dispatch = dispatchGate
        dispatchGate = nil
        await dispatch?.wait()
        guard dispatchAllowed?() != false else { throw UndispatchedCallError(ManagementDispatchVeto()) }
        if let retry = retryGate {
            // The first attempt never left the client. A fresh session checks
            // the same dispatch predicate again before it can send the retry.
            retryGate = nil
            retryDispatchAttempts += 1
            await retry.wait()
            guard dispatchAllowed?() != false else { throw UndispatchedCallError(ManagementDispatchVeto()) }
        }
        let next = queue[method]?.first
        if next != nil { queue[method]?.removeFirst() }
        let reply = next?.0 ?? replies[method] ?? .body(ConnectionsFixture.data(["outcome": "set"]))
        switch reply {
        case .notSent, .queueFull: break
        default: writes.append(.init(method: method, params: params))
        }
        let wait = replyGate
        replyGate = nil
        await wait?.wait()
        await next?.1?.wait()
        return .init(body: try reply.read(), effect: "effect")
    }

    func enqueueLookup(_ reply: Reply, gate: ConnectionLatch? = nil) {
        queue["lookup", default: []].append((reply, gate))
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        #expect(effect == "effect")
        lookups += 1
        guard let next = queue["lookup"]?.first else { throw FedSettledOutcomeError.timedOut }
        queue["lookup"]?.removeFirst()
        await next.1?.wait()
        return try next.0.read()
    }
}

actor ConnectionLatch {
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var released = false

    func wait() async {
        if !released { await withCheckedContinuation { waiting.append($0) } }
    }

    func release() {
        released = true
        waiting.forEach { $0.resume() }
        waiting = []
    }
}
