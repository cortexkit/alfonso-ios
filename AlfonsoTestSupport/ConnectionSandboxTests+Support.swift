import Foundation
import SubcFed
import Testing
@testable import Alfonso

actor SandboxComputer: ModuleRoutingClient {
    enum Reply: Sendable { case body(Data), refusal(Data), offline }

    nonisolated let id: String
    nonisolated var computerID: String? { id }
    nonisolated var source: PermissionsComputer { .init(id: id, name: id, client: self) }
    nonisolated let key: ConnectionKey
    private let kind: String
    private let server: String
    private let state: String
    private let offersWatch: Bool
    private var reply: Reply
    private var heldRead: ConnectionLatch?
    private var vaultAvailable = true
    private var adapterAvailable = true
    private(set) var listModules: [String] = []
    private(set) var listProbeModules: [String] = []
    private(set) var watchModules: [String] = []
    private(set) var openedWatch: ScriptedWatch?

    init(_ id: String, reply: Reply, kind: String = "local", server: String = "notes", state: String = "active",
         offersWatch: Bool = false) {
        self.id = id
        self.reply = reply
        self.kind = kind
        self.server = server
        self.state = state
        self.offersWatch = offersWatch
        key = ConnectionKey(computerID: id, connectionID: "plugin-added__\(server)")
    }

    func setReply(_ reply: Reply) { self.reply = reply }
    func holdNextRead(_ gate: ConnectionLatch) { heldRead = gate }
    func setAvailability(vault: Bool, adapter: Bool) {
        vaultAvailable = vault
        adapterAvailable = adapter
    }

    func isOperationAvailable(_ method: String) async -> Bool {
        if method == FedOperation.connectionsOverview.rawValue { return true }
        return isAvailable(method, source: FedManagementClient.moduleSource(for: method))
    }

    func isOperationAvailable(_ method: String, module: String) async -> Bool {
        isAvailable(method, source: FedManagementClient.moduleSource(for: method, module: module))
    }

    private func isAvailable(_ method: String, source: ManagementModuleSource) -> Bool {
        if method == FedOperation.connectorsList.rawValue {
            listProbeModules.append(source.moduleID)
            switch source.moduleID {
            case "claustrum": return vaultAvailable
            case "mcp-stdio-adapter": return adapterAvailable
            default: return false
            }
        }
        return method == FedOperation.connectorsWatch.rawValue && source.moduleID == "mcp-stdio-adapter" && offersWatch
    }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        if method == FedOperation.connectionsOverview.rawValue {
            var row = ConnectionsFixture.row(id: key.connectionID, name: server.capitalized, state: state)
            row["kind"] = kind
            row["server"] = server
            return ConnectionsFixture.overview([row])
        }
        let destination = FedManagementClient.moduleSource(for: method)
        return try await call(method: method, params: params, module: destination.moduleID)
    }

    func call(method: String, params: [String: any Sendable], module: String) async throws -> Data {
        guard method == FedOperation.connectorsList.rawValue else { throw FedFailure.disconnected }
        let request = try Self.wireBody(method: method, params: params)
        #expect(request == Data("{}".utf8))
        listModules.append(module)
        let source = FedManagementClient.moduleSource(for: method, module: module)
        let response: Data
        switch module {
        case "claustrum" where vaultAvailable:
            response = Data(#"{"result":{"rows":[{"id":"apikey:example","incarnation":"fixture","kind":"api_key","name":"Example","status":{"state":"ok"}}]}}"#.utf8)
        case "mcp-stdio-adapter" where adapterAvailable:
            let reply = self.reply
            let gate = heldRead
            heldRead = nil
            await gate?.wait()
            switch reply {
            case .body(let body): response = body
            case .refusal(let body):
                let refusal = try ConnectionSandboxTestsHelpers.object(body)
                let code = try #require(refusal["code"] as? String)
                throw source.attributing(FedFailure.moduleError(code: code, message: refusal["message"] as? String, detail: nil))
            case .offline: throw FedFailure.disconnected
            }
        default: throw FedFailure.disconnected
        }
        return try FedManagementClient.decodeReply(body: response, method: method, source: source)
    }

    func watch(method: String, params: [String: any Sendable], module: String) async throws -> any ManagementWatch {
        watchModules.append(module)
        guard module == "mcp-stdio-adapter", method == FedOperation.connectorsWatch.rawValue, offersWatch else {
            throw ManagementWatchEnd(reason: ManagementWatchEnd.notExposed)
        }
        let request = try Self.wireBody(method: method, params: params)
        #expect(request == Data("{}".utf8))
        let watch = ScriptedWatch()
        openedWatch = watch
        return watch
    }

    static func wireBody(method: String, params: [String: any Sendable]) throws -> Data {
        try FedManagementClient.wireParams(params, harness: "test", sessionID: "test", callerDirectory: "/test",
                                           method: method).jsonData()
    }
}
