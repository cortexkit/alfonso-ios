import Foundation
import SubcFed
import Testing
@testable import Alfonso

enum SandboxEscapeSamples {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static let nowMs: Int64 = 1_800_000_000_000
    static let command = "  printf '%s\\n' 'Garden inventory'\n\tprintf '%s\\n' 'End of example'  "
    static let proofExampleFingerprint = "0123456789abcdef0123456789abcdef"

    static func cases(_ file: String = "cases") throws -> [String: [String: Any]] {
        let url = TestFolders.fixtures
            .appendingPathComponent("sandbox-escape-v1/\(file).json")
        return try #require(checked(JSONSerialization.jsonObject(with: Data(contentsOf: url))) as? [String: [String: Any]])
    }

    /// The recorded computer takes a tap for "Run once". These tests are about the person's check, so they read the same cards as a computer
    /// that asks for it sends them.
    private static func checked(_ value: Any) -> Any {
        if let list = value as? [Any] { return list.map(checked) }
        guard var object = (value as? [String: Any])?.mapValues(checked) else { return value }
        if object["requirePresence"] != nil { object["requirePresence"] = true }
        return object
    }

    static func reply(_ name: String, in file: String = "cases") throws -> Data {
        let sample = try #require(cases(file)[name])
        return try decode(sample)
    }

    static func decode(_ sample: [String: Any]) throws -> Data {
        let method = try #require(sample["method"] as? String)
        let reply = try JSONSerialization.data(withJSONObject: #require(sample["reply"]))
        return try FedManagementClient.decodeReply(body: reply, method: method)
    }

    static func pending(in file: String = "cases", name: String = "phone-get") throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: reply(name, in: file)) as? [String: Any])
    }

    static func pendingAlways(answer sample: String = "always-with-checkbox") throws -> [String: Any] {
        if sample == "always-with-checkbox" { return try pending(in: "always", name: "get-with-feature") }
        // The vectors show the no-worktrees card in its answer reply, not in a separate read.
        var wire = try answeredAlways(answer: sample)
        wire["state"] = "pending"
        for key in ["answeredAtMs", "answeredChoiceId", "answeredDevice", "includeWorktrees"] { wire[key] = nil }
        return wire
    }

    static func answeredAlways(answer sample: String = "always-with-checkbox") throws -> [String: Any] {
        let decoded = try #require(JSONSerialization.jsonObject(with: reply(sample, in: "always")) as? [String: Any])
        return try #require(decoded["elicitation"] as? [String: Any])
    }

    static let otherWorktrees = ["/example/orchard-review", "/example/orchard-hotfix"]
    static let longProgram = "/example/tools/integration-suite/bin/run-integration-suite-with-coverage-and-retries"

    static func pendingWithAlwaysPrograms(worktrees: [String]? = nil, longPaths: Bool = false) throws -> [String: Any] {
        var wire = try pending()
        var body = try #require(wire["sandboxEscape"] as? [String: Any])
        var options = try #require(wire["options"] as? [[String: Any]])
        let programs = ["/example/bin/gh", "/example/bin/git"] + (longPaths ? [longProgram] : [])
        var offer: [String: Any] = ["project_root": "/example/orchard", "programs": programs]
        if let worktrees { offer["worktrees"] = worktrees }
        body["always_programs"] = offer
        options.insert(["id": "always_programs", "effect": "grant", "label": "Always allow these programs for this project"], at: 1)
        wire["sandboxEscape"] = body
        wire["options"] = options
        return wire
    }

    static func unverifiedRunOnceClient() throws -> SandboxEscapeClient {
        let sample = try #require(cases()["unverified-run-once-refused"])
        let refusal = try JSONSerialization.data(withJSONObject: #require(sample["reply"]))
        var declined = try pending()
        declined["state"] = "answered"
        declined["answeredChoiceId"] = "decline"
        let answer = ConsentFixture.data(["ok": true, "alreadyAnswered": false, "elicitation": declined])
        return SandboxEscapeClient(wire: try reply("phone-get"), answer: answer, grantReply: refusal)
    }
}

actor SandboxEscapeClient: ManagementClient {
    private var wire: Data
    private let answer: Data
    private let refusal: String?
    private let grantReply: Data?
    private let wireAfterAnswer: Data?
    private var calls: [(method: String, body: Data)] = []
    private var nextList: (Data, SecretTestGate)?
    private var nextGetGate: SecretTestGate?
    private var nextDispatchGate: SecretTestGate?
    private var nextReplyGate: SecretTestGate?
    private var failGet = false
    private var loseReply = false
    private var recovered: SecretFakeVault.Settled = .lookupFailed(.timedOut)
    private(set) var recoveryCount = 0
    private(set) var replyWasCancelled = false

    init(wire: Data, answer: Data, refusal: String? = nil, grantReply: Data? = nil, wireAfterAnswer: Data? = nil) {
        self.wire = wire
        self.answer = answer
        self.refusal = refusal
        self.grantReply = grantReply
        self.wireAfterAnswer = wireAfterAnswer
    }

    func isOperationAvailable(_ method: String) async -> Bool { method.hasPrefix("consent.") }

    func setWire(_ data: Data) { wire = data }
    func setGetFails() { failGet = true }
    func holdList(_ data: Data, on gate: SecretTestGate) { nextList = (data, gate) }
    func holdGet(on gate: SecretTestGate) { nextGetGate = gate }
    func holdDispatch(on gate: SecretTestGate) { nextDispatchGate = gate }
    func holdReply(on gate: SecretTestGate) { nextReplyGate = gate }
    func setLostReply() { loseReply = true }
    func recover(_ outcome: SecretFakeVault.Settled) { recovered = outcome }

    func call(method: String, params: [String: any Sendable]) async throws -> Data {
        calls.append((method, try JSONSerialization.data(withJSONObject: params, options: .sortedKeys)))
        switch method {
        case "consent.list_pending":
            if let (data, gate) = nextList {
                nextList = nil
                await gate.wait()
                return data
            }
            return ConsentFixture.list([try #require(JSONSerialization.jsonObject(with: wire) as? [String: Any])])
        case "consent.get":
            if let gate = nextGetGate { nextGetGate = nil; await gate.wait() }
            if failGet { throw ManagementCallError(message: "No read available") }
            return wire
        default: throw ManagementCallError(message: "Unexpected call: \(method)")
        }
    }

    func callTracked(method: String, params: [String: any Sendable],
                     dispatchAllowed: (@Sendable () -> Bool)?) async throws -> ManagementTrackedReply {
        #expect(method == "consent.answer")
        if let gate = nextDispatchGate { nextDispatchGate = nil; await gate.wait() }
        guard dispatchAllowed?() != false else {
            throw ManagementTrackedCallError(effect: "vetoed", underlying: UndispatchedCallError(ManagementDispatchVeto()))
        }
        calls.append((method, try JSONSerialization.data(withJSONObject: params, options: .sortedKeys)))
        if let gate = nextReplyGate {
            nextReplyGate = nil
            await gate.wait()
            replyWasCancelled = Task.isCancelled
        }
        if let wireAfterAnswer { wire = wireAfterAnswer }
        if loseReply {
            throw ManagementTrackedCallError(effect: "lost", underlying: ManagementCallError(message: "Lost reply"))
        }
        if let refusal { throw ManagementCallError(message: "Refused", code: refusal) }
        if let grantReply, params["choiceId"] as? String != "decline" {
            return ManagementTrackedReply(body: try FedManagementClient.decodeReply(body: grantReply, method: method), effect: nil)
        }
        return ManagementTrackedReply(body: answer, effect: nil)
    }

    func settledOutcome(ofEffect effect: String, method: String, timeout: Duration) async throws -> Data {
        recoveryCount += 1
        switch recovered {
        case let .body(text): return Data(text.utf8)
        case let .moduleError(code): throw ManagementCallError(message: "Refused", code: code)
        case .notSent: throw FedFailure.mutationNotSent(code: "session_lost_before_write")
        case .indeterminate: throw FedFailure.indeterminateMutation
        case let .lookupFailed(error): throw error
        }
    }

    func bodies(_ method: String) -> [Data] { calls.filter { $0.method == method }.map(\.body) }
    var methods: [String] { calls.map(\.method) }
}
