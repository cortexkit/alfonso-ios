import Foundation
import SubcFed
import Testing
import UIKit
@testable import Alfonso

enum ConfigurationSamples {
    static let folder = TestFolders.fixtures
    static let configurationCorpus = "agent-configuration-v1/samples.json"
    static func data(_ path: String) throws -> Data { try Data(contentsOf: folder.appendingPathComponent(path)) }
    static func json(_ path: String) throws -> Any { try JSONSerialization.jsonObject(with: data(path)) }
    static func dictionary(_ path: String) throws -> [String: Any] { try #require(json(path) as? [String: Any]) }

    static func reply(_ object: Any, _ op: FedOperation) throws -> Data {
        try FedManagementClient.decodeReply(body: JSONSerialization.data(withJSONObject: object), method: op.rawValue)
    }

    static func configurationBody(_ name: String, _ op: FedOperation = .agentConfiguration) throws -> Data {
        let item = try configurationEntry(name)
        return try reply(try #require(item["reply"]), op)
    }

    static func snapshot(_ name: String = "fresh") throws -> ConfigurationWire.Snapshot {
        try ConfigurationClient.decode(configurationBody(name))
    }

    static func configurationEntry(_ name: String) throws -> [String: Any] {
        try #require(dictionary(configurationCorpus)[name] as? [String: Any])
    }

    static func skill(_ id: String = "fixture-notes", title: String = "Fixture notes", source: String = "Shared folder",
                      kind: String = "shared", effective: String? = "search", allowed: [String] = ["off", "search", "pinned"],
                      defaultDelivery: String = "search", saved: String? = nil, pin: String = "absent", reason: String? = nil,
                      says: String? = nil, need: String? = nil) -> [String: Any] {
        var row: [String: Any] = ["id": id, "title": title, "source": ["kind": kind, "label": source,
                                 "reference": "test-source:\(source)"], "effective": effective.map { $0 as Any } ?? NSNull(),
                                 "default": defaultDelivery, "allowed": allowed, "override": saved.map { $0 as Any } ?? NSNull(), "pinState": pin]
        row["reasonCode"] = reason
        row["reason"] = says
        row["personaNeed"] = need
        return row
    }

    static func skillInventory(_ revision: String, _ items: [[String: Any]], unavailable: [[String: String]] = []) -> [String: Any] {
        ["revision": revision, "items": items, "unavailableSources": unavailable]
    }

    static func skillBody(_ inventory: [String: Any]?, revision: Int = 6) throws -> Data {
        let fresh = try configurationEntry("fresh")
        let envelope = try #require(fresh["reply"] as? [String: Any])
        var result = try #require(envelope["result"] as? [String: Any])
        result["revision"] = revision
        result["skillInventory"] = inventory
        return try reply(["result": result], .agentConfiguration)
    }

    static func flowSnapshot(revision: Int, package: String, checked: Bool, inventory: [String: Any]? = nil) throws -> Data {
        let fresh = try configurationEntry("fresh")
        let envelope = try #require(fresh["reply"] as? [String: Any])
        var result = try #require(envelope["result"] as? [String: Any])
        var flows = try #require(result["flows"] as? [[String: Any]])
        // Start from the requested state, even for a package already in the initial read.
        flows.removeAll { $0["package"] as? String == package }
        flows.append(["package": package, "title": package, "checked": checked, "locked": false,
                      "state": checked ? "on" : "off", "runs": "automatic"])
        result["flows"] = flows
        result["revision"] = revision
        result["skillInventory"] = inventory
        return try reply(["result": result], .agentConfiguration)
    }

    static func catalogGroupBody(checked: Bool = true, state: String = "catalog_unavailable", revision: Int = 2,
                                 locked: Bool = false, need: String = "recommended", delivery: String = "pinned",
                                 deliveries: [String] = ["direct", "pinned", "search"]) throws -> Data {
        let group: [String: Any] = [
            "tag": "test:catalog/v1", "title": "Test tool group", "checked": checked,
            "state": state, "locked": locked, "need": need, "delivery": delivery,
            "deliveries": deliveries, "served_by": "test-provider",
            "candidates": ["test-provider", "alt-provider"], "tools": [["name": "cached_read", "unticked": true]],
        ]
        return try reply(["result": ["revision": revision, "persona": ["id": "@test/catalog"],
                                     "capabilities": [group], "flows": [], "skills": []]], .agentConfiguration)
    }

    static func plugin(_ file: String, _ name: String) throws -> Any {
        try #require(dictionary("plugin-access-v1/\(file).json")[name])
    }

    static func ability(_ stem: String, _ op: FedOperation) throws -> Data {
        try FedManagementClient.decodeReply(body: data("ability-access-v1/management/\(stem).reply.json"), method: op.rawValue)
    }
}

actor ConfigurationTestHost: ManagementClient {
    typealias S = ConfigurationSamples
    enum AbilityRevokeReply: Sendable { case envelope(Data), lost(recorded: Data?) }
    /// A whole recorded answer to a save, with the page the computer shows from then on, or an answer that never arrives.
    enum ConfigureReply: Sendable { case envelope(Data, nextPage: Data?), lost }
    private var current = "fresh"
    private var configurationOverride: Data?
    private var configurationEnvelope: Data?
    private var configureReplies: [ConfigureReply] = []
    private var configurationReplies: [String] = []
    private var configurationRefusal: String?
    private var configureGate: ConfigurationReplyGate?
    private var abilityList: Data?
    private var abilityRefusals: [FedOperation: Data] = [:]
    private var abilityRevocations: [AbilityRevokeReply] = []
    private var recordedAbilityRevocation: Data?
    let refusePlugin: Bool
    let loseConfigurationReply: Bool
    let commits: Bool
    let grantedAbility: Bool
    private(set) var writes: [FedOperation] = []
    private(set) var requestKeys: [String] = []
    private(set) var configureRequests: [FedJSONObject] = []
    private(set) var abilityRevokeRequests: [FedJSONObject] = []
    private(set) var configurationReads = 0
    private(set) var settlementReads = 0
    private(set) var configuredParams: FedJSONObject?
    private var watchContinuation: AsyncStream<ManagementWatchEvent>.Continuation?
    var hasConfigurationWatch: Bool { watchContinuation != nil }

    init(refusePlugin: Bool = false, loseConfigurationReply: Bool = false, commits: Bool = true, grantedAbility: Bool = false) {
        self.refusePlugin = refusePlugin
        self.loseConfigurationReply = loseConfigurationReply
        self.commits = commits
        self.grantedAbility = grantedAbility
    }

    func serve(_ name: String) { current = name }

    func serveConfiguration(_ body: Data) { configurationOverride = body }

    /// Answers every page read with a whole recorded reply, a refusal included, read the way a computer's reply is.
    func serveConfigurationEnvelope(_ reply: Data) { configurationEnvelope = reply }
    func scriptConfigureReplies(_ replies: [ConfigureReply]) { configureReplies = replies }

    func scriptConfigurationReplies(_ names: [String]) { configurationReplies = names }
    func refuseConfigurationOnce(_ code: String) { configurationRefusal = code }
    func holdConfigureReply(_ gate: ConfigurationReplyGate) { configureGate = gate }

    func serveAbilityList(_ reply: Data) { abilityList = reply }

    func serveAbilityRefusal(_ reply: Data, for operation: FedOperation) { abilityRefusals[operation] = reply }

    func serveAbilityRevocations(_ replies: [AbilityRevokeReply]) { abilityRevocations = replies }

    func watch(method: String, params: [String: any Sendable]) async throws -> any ManagementWatch {
        #expect(method == FedOperation.agentConfigurationWatch.rawValue)
        #expect(params["agentId"] as? String == "agent_00000002")
        let stream = AsyncStream<ManagementWatchEvent>.makeStream()
        watchContinuation = stream.continuation
        return ConfigurationTestWatch(events: stream.stream, continuation: stream.continuation)
    }

    func sendConfigurationNotice() throws {
        let hint = try S.configurationEntry("watch_hint")
        let reply = try #require(hint["reply"] as? [String: Any])
        let changed = try #require(reply["changed"])
        watchContinuation?.yield(.notice(try JSONSerialization.data(withJSONObject: changed)))
    }

    func sendConfigurationNotice(_ body: Data) { watchContinuation?.yield(.notice(body)) }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        switch FedOperation(rawValue: method) {
        case .agentConfiguration:
            configurationReads += 1
            if let configurationEnvelope {
                return try FedManagementClient.decodeReply(body: configurationEnvelope, method: method)
            }
            if let configurationOverride { return configurationOverride }
            return try S.configurationBody(current)
        case .pluginAccessList: return try S.reply(S.plugin("list", "granted"), .pluginAccessList)
        case .abilityAccessList: return try abilityList ?? S.ability(grantedAbility ? "list.granted" : "list.none", .abilityAccessList)
        case .abilityAccessChoices:
            if let reply = abilityRefusals[.abilityAccessChoices] {
                return try FedManagementClient.decodeReply(body: reply, method: method)
            }
            return try S.ability(grantedAbility ? "choices.granted" : "choices.ungranted", .abilityAccessChoices)
        case .flowTemplates: return try FlowSamples.served("templates.json", method: .flowTemplates)
        case .workerRoles: return try S.reply(S.json("worker-roles-v1/persona-delegate.json"), .workerRoles)
        default: throw ManagementCallError(message: "Unexpected read \(method)")
        }
    }

    func callTracked(method: String, params: [String: any Sendable]) async throws -> ManagementTrackedReply {
        let operation = try #require(FedOperation(rawValue: method))
        writes.append(operation)
        let body: Data
        switch operation {
        case .agentConfigure:
            requestKeys.append(try #require(params["requestKey"] as? String))
            let wire = try FedManagementClient.wireParams(params, harness: "unused", sessionID: "unused",
                                                          callerDirectory: "unused", method: method)
            configuredParams = wire
            configureRequests.append(wire)
            if let gate = configureGate {
                configureGate = nil
                await gate.wait()
            }
            if let code = configurationRefusal {
                configurationRefusal = nil
                throw FedFailure.moduleError(code: code, message: "Untrusted detail")
            }
            if !configureReplies.isEmpty {
                do {
                    guard case let .envelope(reply, nextPage) = configureReplies.removeFirst() else { throw FedFailure.disconnected }
                    if let nextPage { configurationEnvelope = nextPage }
                    body = try FedManagementClient.decodeReply(body: reply, method: method)
                } catch {
                    throw ManagementTrackedCallError(effect: "effect", underlying: error)
                }
                break
            }
            if !configurationReplies.isEmpty {
                let entry = try S.configurationEntry(configurationReplies.removeFirst())
                body = try S.reply(try #require(entry["reply"]), operation)
                break
            }
            if commits { current = "after_changes" }
            if loseConfigurationReply { throw ManagementTrackedCallError(effect: "effect", underlying: FedFailure.disconnected) }
            body = try S.configurationBody("configure", .agentConfigure)
        case .pluginAccessGrant:
            #expect(Set(params.keys) == ["agent_id", "package"])
            body = if refusePlugin {
                try S.reply(S.plugin("switch-confirmation-refusals", "operator_declined"), operation)
            } else { try S.reply(S.plugin("switch", "grant"), operation) }
        case .abilityAccessGrant:
            #expect(Set(params.keys) == ["agent_id", "ability", "reach_digest", "picks"])
            body = if let reply = abilityRefusals[operation] {
                try FedManagementClient.decodeReply(body: reply, method: method)
            } else { try S.ability("grant", operation) }
        case .abilityAccessRevoke:
            #expect(Set(params.keys) == ["agent_id", "ability"])
            abilityRevokeRequests.append(try FedJSONObject.snapshot(params))
            if abilityRevocations.isEmpty {
                body = try S.ability("revoke", operation)
            } else {
                switch abilityRevocations.removeFirst() {
                case .envelope(let envelope): body = try FedManagementClient.decodeReply(body: envelope, method: method)
                case .lost(let recorded):
                    recordedAbilityRevocation = recorded
                    throw ManagementTrackedCallError(effect: "effect", underlying: FedFailure.disconnected)
                }
            }
        default: throw ManagementCallError(message: "Unexpected write \(method)")
        }
        return ManagementTrackedReply(body: body, effect: "effect")
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        settlementReads += 1
        if method == FedOperation.abilityAccessRevoke.rawValue, let recordedAbilityRevocation {
            return try FedManagementClient.decodeReply(body: recordedAbilityRevocation, method: method)
        }
        throw FedFailure.indeterminateMutation
    }
}

struct ConfigurationReplyGate: Sendable {
    private let events: AsyncStream<Void>
    private let open: AsyncStream<Void>.Continuation

    init() { (events, open) = AsyncStream.makeStream() }

    func wait() async { for await _ in events {} }
    func release() { open.finish() }
}

private struct ConfigurationTestWatch: ManagementWatch {
    let events: AsyncStream<ManagementWatchEvent>
    let continuation: AsyncStream<ManagementWatchEvent>.Continuation
    func cancel() async { continuation.finish() }
}
