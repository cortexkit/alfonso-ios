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
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/sandbox-escape-v1/\(file).json")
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

    /// What the phone sends for a recorded answer once the person's check went through, which the recorded computer never asked for.
    static func checkedAnswer(_ recorded: [String: Any]) throws -> [String: Any] {
        try ConsentFixture.answerParams(recorded).merging([ElicitationWireKeys.paramUserPresence: "verified"]) { $1 }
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

final class SandboxEscapeTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var time = SandboxEscapeSamples.now

    func now() -> Date { lock.withLock { time } }
    func advance(_ seconds: TimeInterval) { lock.withLock { time.addTimeInterval(seconds) } }
}

@MainActor @Suite
struct SandboxEscapeCardTests {
    typealias F = SandboxEscapeSamples

    @Test(arguments: ["access", "sandbox"])
    func quickSessionCardsHaveNoLastingOptionEvenWithFeatureSupport(_ kind: String) async throws {
        func read(_ name: String, _ operation: FedOperation) throws -> Data {
            let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .appendingPathComponent("Fixtures/session-cards-v1/\(kind)-\(name)-reply.json")
            return try FedManagementClient.decodeReply(body: Data(contentsOf: url), method: operation.rawValue)
        }
        let isSandbox = kind == "sandbox"
        let choices = isSandbox ? ["run_once", "decline"] : ["allow_once", "deny"]
        let pending = try read("phone-get", .consentGet)
        let receipt = try read("answer-once", .consentAnswer)
        let client = SandboxEscapeClient(wire: pending, answer: receipt)
        let store = ElicitationStore(clients: [client], now: { Date(timeIntervalSince1970: 10) }, supportsSandboxEscapeAlways: true)
        let card = try #require(await store.loadRecord(id: isSandbox ? "el_2" : "acc_1"))
        try #require(card.isPending && !card.optionsIncomplete && card.options.map(\.id) == choices)
        if isSandbox {
            #expect(store.sandboxEscapeChoices(card, nowMs: 10_000) == [.runOnce, .decline])
            #expect(card.sandboxEscape?.alwaysPrograms == nil)
            store.armSandboxEscapeAlways(on: card, includeWorktrees: nil)
            #expect(!store.isSandboxEscapeAlwaysArmed(on: card, includeWorktrees: nil))
            await store.answerSandboxEscape(.alwaysPrograms, on: card) { _ in
                Issue.record("An unoffered choice must not ask for a device check")
                return false
            }
        } else {
            #expect(card.option(id: "allow_scope") == nil)
        }
        #expect(await client.bodies("consent.answer").isEmpty)
        let refused = try read("answer-lasting", .consentAnswer)
        #expect(throws: ManagementCallError.self) { try ElicitationReplyParser.answerOutcome(data: refused) }
        guard case let .settled(result) = try ElicitationReplyParser.answerOutcome(data: receipt) else {
            Issue.record("The one-time choice should settle the matching card")
            return
        }
        #expect(result.answeredChoiceID == choices.first && !result.isPending)
        #expect(result.options.map(\.id) == choices)
    }

    /// No Fonso runs a quick session, so its cards name the session.
    @Test(arguments: ["access", "sandbox"])
    func aQuickSessionsCardNamesTheSession(_ kind: String) throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/session-cards-v1/\(kind)-phone-get-reply.json")
        let body = try FedManagementClient.decodeReply(body: Data(contentsOf: url), method: FedOperation.consentGet.rawValue)
        let card = try ElicitationRecord(wire: JSONSerialization.jsonObject(with: body))
        let asker = AskAsker.resolve(card, in: AgentCreatureDirectory(), computerNames: ["Studio", "Laptop"])
        #expect(asker.title == (kind == "sandbox" ? "Quick session" : "Quick session asks"))
        #expect(ElicitationCardPresentation.moduleLine(card) == "From Agent Foundational Toolkit")
    }

    /// A card that lost the line about its command must not offer to run it.
    @Test func aCardWithAnUnreadableNoteIsRefused() throws {
        var wire = try F.pending()
        wire["commandNote"] = "Some files aren't shown."
        #expect(try ElicitationRecord(wire: wire).commandNote == "Some files aren't shown.")
        for value: Any in ["", "One line\nand another", String(repeating: "a", count: 501), 7, NSNull()] {
            wire["commandNote"] = value
            #expect(throws: ElicitationDecodeError.self) { try ElicitationRecord(wire: wire) }
        }
    }

    @Test func pinnedReadsOnlyOfferAlwaysProgramsWithTheFeature() throws {
        let record = try ElicitationRecord(wire: F.pending(in: "always", name: "get-with-feature"))
        let offer = try #require(record.sandboxEscape?.alwaysPrograms)
        #expect(offer.projectRoot == "/example/orchard")
        #expect(offer.programs == ["/example/bin/inventory", "/example/bin/report"])
        #expect(offer.worktrees == ["/example/orchard-spring", "/example/orchard-autumn"])
        #expect(record.option(id: "always_programs")?.effect.isGrant == true)
        #expect(SandboxEscapeCard.choices(record, nowMs: F.nowMs) == [.runOnce, .alwaysPrograms, .decline])
        let withoutFeature = try ElicitationRecord(wire: F.pending(in: "always", name: "get-without-feature"))
        #expect(withoutFeature.sandboxEscape?.alwaysPrograms == nil)
        #expect(withoutFeature.option(id: "always_programs") == nil)
        #expect(SandboxEscapeCard.choices(withoutFeature, nowMs: F.nowMs) == [.runOnce, .decline])
        let withoutWorktrees = try ElicitationRecord(wire: F.pendingAlways(answer: "always-without-checkbox"))
        #expect(try #require(withoutWorktrees.sandboxEscape?.alwaysPrograms).worktrees == nil)
        #expect(SandboxEscapeCard.choices(withoutWorktrees, nowMs: F.nowMs) == [.runOnce, .alwaysPrograms, .decline])
    }

    @Test(arguments: ["no-always-option", "no-grant-effect", "no-always-part", "null-worktrees",
                      "no-run-once", "unfaithful-command", "no-expiry", "expired"])
    func lastingGrantRequiresTheOneRunChoiceAndItsOwnOffer(_ change: String) throws {
        var wire = try F.pendingAlways()
        var body = try #require(wire["sandboxEscape"] as? [String: Any])
        let options = try #require(wire["options"] as? [[String: Any]])
        switch change {
        case "no-always-option": wire["options"] = options.filter { $0["id"] as? String != "always_programs" }
        case "no-grant-effect":
            wire["options"] = options.map { option in
                var option = option
                if option["id"] as? String == "always_programs" { option["effect"] = "decline" }
                return option
            }
        case "no-always-part": body["always_programs"] = nil
        case "null-worktrees":
            var always = try #require(body["always_programs"] as? [String: Any])
            always["worktrees"] = NSNull()
            body["always_programs"] = always
        case "no-run-once": wire["options"] = options.filter { $0["id"] as? String != "run_once" }
        case "unfaithful-command": body["command"] = "printf '\u{202E}'"
        case "no-expiry": wire["expiresAtMs"] = nil
        case "expired": wire["expiresAtMs"] = F.nowMs
        default: Issue.record("Unknown test case \(change)")
        }
        wire["sandboxEscape"] = body
        let record = try ElicitationRecord(wire: wire)
        let expected: [SandboxEscapeCard.Choice] = switch change {
        case "expired": []
        case "no-run-once", "unfaithful-command", "no-expiry": [.decline]
        default: [.runOnce, .decline]
        }
        #expect(SandboxEscapeCard.choices(record, nowMs: F.nowMs) == expected)
    }

    @Test(arguments: ["project_root", "programs", "worktrees"],
          ["relative/path", "/example/\u{202E}path", "/example//path", "/example/./path", "/example/../path", "/example/path/", "/"])
    func eachLastingGrantPathMustBePlainAndDisplayable(_ field: String, _ path: String) throws {
        var wire = try F.pendingAlways()
        var body = try #require(wire["sandboxEscape"] as? [String: Any])
        var always = try #require(body["always_programs"] as? [String: Any])
        if field == "project_root" { always[field] = path } else { always[field] = [path] }
        body["always_programs"] = always
        wire["sandboxEscape"] = body
        let record = try ElicitationRecord(wire: wire)
        #expect(record.sandboxEscape?.alwaysPrograms?.isFaithful == false)
        #expect(SandboxEscapeCard.choices(record, nowMs: F.nowMs) == [.runOnce, .decline])
    }

    @Test(arguments: ["duplicate-programs", "duplicate-worktrees", "root-as-worktree"])
    func lastingGrantRejectsRepeatedEntries(_ name: String) async throws {
        let producer = try #require(F.cases("always")[name]?["params"] as? [String: Any])
        let badRequest = try #require(producer["sandbox_escape"] as? [String: Any])
        var wire = try F.pendingAlways()
        wire["sandboxEscape"] = badRequest
        let client = SandboxEscapeClient(wire: ConsentFixture.data(wire), answer: Data())
        let store = ElicitationStore(clients: [client], now: { F.now }, supportsSandboxEscapeAlways: true)
        let record = try #require(await store.loadRecord(id: "el_1"))
        #expect(store.sandboxEscapeChoices(record, nowMs: F.nowMs) == [.runOnce, .decline])
        let scope = record.sandboxEscape?.alwaysPrograms?.worktrees.map { _ in false }
        store.armSandboxEscapeAlways(on: record, includeWorktrees: scope)
        #expect(store.armed == nil)
        #expect(await client.bodies("consent.answer").isEmpty)
    }

    @Test func anUnreadableAlwaysProgramsMemberDoesNotHideTheOneRunRequest() throws {
        var wire = try F.pendingWithAlwaysPrograms()
        var body = try #require(wire["sandboxEscape"] as? [String: Any])
        body["always_programs"] = ["project_root": "/example/orchard", "programs": "/not/an/array"]
        wire["sandboxEscape"] = body
        let record = try ElicitationRecord(wire: wire)
        let request = try #require(record.sandboxEscape)
        #expect(request.alwaysPrograms == nil)
        #expect(request.command == F.command)
        #expect(SandboxEscapeCard.choices(record, nowMs: F.nowMs) == [.runOnce, .decline])
    }

    @Test func everyPinnedReplyUsesTheProductionDecoders() throws {
        let refusals: [String: String] = [
            "answer-at-expiry": "elicitation_expired",
            "desktop-answer-refused": "elicitation_sandbox_escape_approval_required",
            "head-answer-refused": "elicitation_operator_required",
            "unverified-run-once-refused": "peer_build_not_production",
            "unsupported-get": "elicitation_not_found",
            "wrong-filer": "elicitation_requester_refused", "missing-agent-stamp": "elicitation_requester_refused",
            "control-character": "elicitation_invalid_request", "long-command": "elicitation_invalid_request",
            "long-expiry": "elicitation_invalid_request", "relative-cwd": "elicitation_invalid_request",
            "text-direction": "elicitation_invalid_request", "unknown-key": "elicitation_invalid_request",
        ]
        let states: [String: String] = [
            "desktop-get": "pending", "phone-get": "pending", "decline": "answered",
            "run-once": "answered", "desktop-run-once": "answered",
            "report-execution": "answered", "requester-expired": "expired", "withdraw": "withdrawn",
        ]
        let requesterOnly = ["report-execution", "requester-expired", "withdraw"]
        let cases = try F.cases()
        let development = try F.cases("development")
        #expect(Set(cases.keys) == Set(refusals.keys).union(states.keys).subtracting(["desktop-run-once"])
            .union(["file-worker", "replay"]))
        #expect(Set(development.keys) == ["desktop-get", "desktop-run-once"])
        let samples = cases.map { ($0.key, $0.value, false) } + development.map { ($0.key, $0.value, true) }
        for (name, sample, isDevelopment) in samples {
            if let code = refusals[name] {
                do {
                    _ = try F.decode(sample)
                    Issue.record("\(name) was not refused")
                } catch {
                    #expect(error.managementCode == code, "\(name)")
                }
                continue
            }
            let body = try F.decode(sample)
            let result = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            if name == "file-worker" || name == "replay" {
                #expect(result["elicitationId"] as? String == "el_1", "\(name)")
                continue
            }
            if requesterOnly.contains(name) {
                // This requester-side response is never accepted as a phone card.
                #expect(result["state"] as? String == states[name])
                let raw = try #require((sample["reply"] as? [String: Any])?["result"] as? [String: Any])
                #expect(throws: ElicitationDecodeError.self) { try ElicitationRecord(wire: raw) }
                #expect(SandboxEscapeCard.Request.read(raw["sandbox_escape"])?.command == F.command)
                continue
            }
            let record = if sample["method"] as? String == "consent.answer" {
                try #require(ElicitationReplyParser.answerOutcome(data: body).record)
            } else {
                try ElicitationRecord(wire: result)
            }
            let request = try #require(record.sandboxEscape)
            #expect(record.state == states[name], "\(name)")
            #expect(record.title == "Run one command outside the sandbox?")
            #expect(SandboxEscapeCard.title == record.title)
            #expect(request.warning == "Runs outside the standard sandbox, with full access to your logins and files.")
            #expect(request.backgroundNote == "Keeps running after you answer.")
            #expect(request.command.utf8.elementsEqual(F.command.utf8))
            #expect(request.cwd == "/example/orchard")
            #expect(request.shell == "/example/bin/sh")
            #expect(request.reason == "Show the inventory report in the example folder.")
            #expect(record.expiresAtMs == 1_800_000_600_000)
            #expect(record.defaultChoiceID == "decline")
            let worker = !isDevelopment && ["phone-get", "run-once", "desktop-get"].contains(name)
            #expect(SandboxEscapeCard.headerAgentLine(record.subject) == (worker ? "Lark asks" : "Lark"), "\(name)")
            #expect(ElicitationCardPresentation.workerLine(record.subject) == (worker ? "A worker asked." : nil))
            #expect(SandboxEscapeCard.choices(record, nowMs: F.nowMs).map(\.label)
                == (states[name] == "pending" ? ["Run once", "Don't run"] : []), "\(name)")
        }
    }

    @Test func listsNameTheCardAndWorkerInsteadOfRepeatingTheWarning() throws {
        let record = try ElicitationRecord(wire: F.pending())
        let lark = AgentCreatureDirectory()
        lark.update([.init(agentID: "agent-lark", name: "Lark", harness: "opencode", session: "ses-lark", creature: nil)])
        let notes = AgentPagePresentation.attentionApprovals(consents: [record], unreadable: [], directory: lark)
        let note = try #require(notes.first)
        #expect(note.question == "Run one command outside the sandbox?")
        #expect(note.byline == "A worker of Lark")
        // The computer says the name of a Fonso that this phone doesn't know, so its id stands beside it.
        let unknown = AgentPagePresentation.attentionApprovals(consents: [record], unreadable: [], directory: AgentCreatureDirectory())
        #expect(unknown.first?.byline == "A worker of Lark ‹agent-lark›")
        #expect(note.source == .consent(cardKey: record.id))
    }

    @Test func aSandboxWorkerTitleNeedsDaemonAttribution() throws {
        var wire = try F.pending()
        var subject = try #require(wire["subject"] as? [String: Any])
        subject["workerTitle"] = "Inspect reports"
        wire["subject"] = subject
        let worker = try ElicitationRecord(wire: wire)
        #expect(SandboxEscapeCard.headerAgentLine(worker.subject) == "Lark asks")
        #expect(ElicitationCardPresentation.workerLine(worker.subject) == "A worker asked: ‹Inspect reports›.")
        subject["agentId"] = nil
        wire["subject"] = subject
        let unattributed = try ElicitationRecord(wire: wire)
        #expect(ElicitationCardPresentation.workerLine(unattributed.subject) == nil)
    }

    @Test func foregroundWarningNamesTheLevelAndOmitsTheBackgroundLine() throws {
        var wire = try F.pending(in: "development", name: "desktop-get")
        var request = try #require(wire["sandboxEscape"] as? [String: Any])
        request["background"] = false
        for raw in ["strict", "credentials"] {
            request["escapes_level"] = raw
            wire["sandboxEscape"] = request
            let record = try ElicitationRecord(wire: wire)
            #expect(record.sandboxEscape?.warning == "Runs outside the \(raw) sandbox, with full access to your logins and files.")
            #expect(record.sandboxEscape?.backgroundNote == nil)
            #expect(SandboxEscapeCard.agentLine(record.subject) == "Lark")
        }
    }

    @Test(arguments: ["command", "cwd", "shell", "reason"])
    func invisibleCharactersLeaveOnlyDecline(field: String) async throws {
        for scalar in ["\u{001B}", "\u{200B}", "\u{202E}", "\u{2028}", "\u{2029}", "\r"] {
            var wire = try F.pending()
            var request = try #require(wire["sandboxEscape"] as? [String: Any])
            request[field] = try #require(request[field] as? String) + scalar
            wire["sandboxEscape"] = request
            let record = try ElicitationRecord(wire: wire)
            #expect(record.sandboxEscape?.isFaithful == false)
            #expect(SandboxEscapeCard.choices(record, nowMs: F.nowMs).map(\.label) == ["Don't run"])
            let client = SandboxEscapeClient(wire: ConsentFixture.data(wire), answer: Data())
            let store = ElicitationStore(clients: [client], now: { F.now })
            await store.answerSandboxEscape(.runOnce, on: record) { _ in
                Issue.record("A command the phone can't show asked for an unlock")
                return true
            }
            #expect(await client.bodies("consent.answer").isEmpty)
        }
        #expect(SandboxEscapeCard.cannotShow
            == "This command has characters the phone can't show, so it can't be run from here.")
    }

    @Test func markedDisplayTextExposesEachUnsafeScalarWithoutChangingOrdinaryText() {
        let raw = "a\u{200B}b\u{202E}c\u{2028}d\u{001B}e\u{E0001}f"
        let shown = SandboxEscapeCard.MarkedText(raw)
        #expect(shown.string == "a⟨U+200B⟩b⟨U+202E⟩c⟨U+2028⟩d⟨U+001B⟩e⟨U+E0001⟩f")
        #expect(shown.parts.filter(\.isMarker).map(\.text)
            == ["⟨U+200B⟩", "⟨U+202E⟩", "⟨U+2028⟩", "⟨U+001B⟩", "⟨U+E0001⟩"])
        #expect(shown.parts.filter { !$0.isMarker }.map(\.text).joined() == "abcdef")
        #expect(SandboxEscapeCard.MarkedText("\t x ", allowsTab: true).string == "\t x ")
        #expect(SandboxEscapeCard.MarkedText("x\ty").string == "x⟨U+0009⟩y")
    }

    @Test(arguments: ["\u{00A0}", "\u{2002}", "\u{E000}", "\u{0378}", String(Unicode.Scalar(0xFDD0)!), "\u{FE0F}",
                      "\u{115F}", "\u{2800}", " \u{0332}", "e\u{0301}\u{0300}\u{0302}"])
    func deceptiveScalarsInAnyCodeFieldLeaveOnlyDecline(_ text: String) throws {
        for field in ["command", "cwd", "shell"] {
            var wire = try F.pending()
            var request = try #require(wire["sandboxEscape"] as? [String: Any])
            request[field] = "/example/-" + text
            wire["sandboxEscape"] = request
            let record = try ElicitationRecord(wire: wire)
            #expect(SandboxEscapeCard.choices(record, nowMs: F.nowMs) == [.decline], "\(field): \(text.debugDescription)")
        }
        var wire = try F.pending()
        var request = try #require(wire["sandboxEscape"] as? [String: Any])
        request["reason"] = "Words: " + text
        wire["sandboxEscape"] = request
        let record = try ElicitationRecord(wire: wire)
        #expect(SandboxEscapeCard.choices(record, nowMs: F.nowMs).contains(.runOnce))
    }

    @Test func lettersAndNumbersCanCarryUpToTwoOrdinaryCombiningMarks() throws {
        var wire = try F.pending()
        var request = try #require(wire["sandboxEscape"] as? [String: Any])
        request["command"] = "printf 'e\u{0301}\u{0300} 2\u{0301} а א > ב'"
        wire["sandboxEscape"] = request
        let record = try ElicitationRecord(wire: wire)
        #expect(SandboxEscapeCard.choices(record, nowMs: F.nowMs).contains(.runOnce))
    }

    @Test func theDeclineButtonIsLastAndTheUnreadableCardOnlyDeclines() throws {
        var wire = try F.pending()
        let normal = try ElicitationRecord(wire: wire)
        #expect(SandboxEscapeCard.choices(normal, nowMs: F.nowMs) == [.runOnce, .decline])
        wire["sandboxEscape"] = ["command": false]
        let unreadable = try ElicitationRecord(wire: wire)
        #expect(SandboxEscapeCard.choices(unreadable, nowMs: F.nowMs) == [.decline])
    }

    @Test func expiredAndWithdrawnCardsHaveNoAnswersEvenIfTheyStillCarryOptions() async throws {
        var wire = try F.pending()
        let pending = try ElicitationRecord(wire: wire)
        let expiry = try #require(pending.expiresAtMs)
        let deadline = Date(timeIntervalSince1970: Double(expiry) / 1_000)
        #expect(SandboxEscapeCard.expiryLine(pending, now: F.now)?.hasPrefix("Expires at ") == true)
        #expect(SandboxEscapeCard.expiryLine(pending, now: deadline) == nil)
        #expect(SandboxEscapeCard.choices(pending, nowMs: expiry).isEmpty)
        #expect(SandboxEscapeCard.status(pending, local: .none, nowMs: expiry) == "Expired without an answer")
        let client = SandboxEscapeClient(wire: ConsentFixture.data(wire), answer: Data())
        let store = ElicitationStore(clients: [client], now: { Date(timeIntervalSince1970: Double(expiry) / 1_000) })
        await store.answerSandboxEscape(.decline, on: pending)
        #expect(await client.bodies("consent.answer").isEmpty)
        for (state, status) in [("expired", "Expired without an answer"), ("withdrawn", "Withdrawn before you answered")] {
            wire["state"] = state
            let record = try ElicitationRecord(wire: wire)
            #expect(SandboxEscapeCard.choices(record, nowMs: F.nowMs).isEmpty)
            #expect(SandboxEscapeCard.status(record, local: .none, nowMs: F.nowMs) == status)
            if state == "expired" {
                #expect(SandboxEscapeCard.expiryLine(record, now: F.now) == nil)
            }
        }
    }

    @Test func runOnceCannotUseGenericTapAndFailedUnlockNeverSends() async throws {
        let wire = try F.reply("phone-get")
        let client = SandboxEscapeClient(wire: wire, answer: Data())
        let store = ElicitationStore(clients: [client], now: { F.now })
        let record = try #require(await store.loadRecord(id: "el_1"))
        let option = try #require(record.option(id: "run_once"))
        await store.tap(option, on: record)
        await store.tap(option, on: record)
        #expect(await client.bodies("consent.answer").isEmpty)

        var checks = 0
        await store.answerSandboxEscape(.runOnce, on: record) { _ in
            checks += 1
            return false
        }
        #expect(checks == 1)
        #expect(await client.bodies("consent.answer").isEmpty)
    }

    @Test func approvalOfOneSequenceOfBytesCannotApproveACanonicallyEquivalentReplacement() async throws {
        var wire = try F.pending()
        var request = try #require(wire["sandboxEscape"] as? [String: Any])
        request["command"] = "printf 'caf\u{00E9}'"
        wire["sandboxEscape"] = request
        let record = try ElicitationRecord(wire: wire)
        let client = SandboxEscapeClient(wire: ConsentFixture.data(wire), answer: Data())
        let store = ElicitationStore(clients: [client], now: { F.now })
        store.apply(page: .init(records: [record], unreadable: []))

        request["command"] = "printf 'cafe\u{0301}'"
        wire["sandboxEscape"] = request
        let replacement = try ElicitationRecord(wire: wire)
        #expect(record.sandboxEscape?.command == replacement.sandboxEscape?.command)
        await store.answerSandboxEscape(.runOnce, on: record) { _ in
            store.apply(page: .init(records: [replacement], unreadable: []))
            return true
        }
        #expect(await client.bodies("consent.answer").isEmpty)
    }

    @Test(arguments: ["run-once", "decline"], [false, true])
    func sendsTheExactAnswerShape(name: String, hasWorktrees: Bool) async throws {
        let sample = try #require(F.cases()[name])
        let expected = try #require(sample["params"] as? [String: Any])
        var wire = try hasWorktrees ? F.pendingAlways() : F.pending()
        wire["elicitationId"] = expected["elicitationId"]
        let client = SandboxEscapeClient(wire: ConsentFixture.data(wire), answer: try F.decode(sample))
        let store = ElicitationStore(clients: [client], now: { F.now })
        await store.refresh()
        let record = try #require(store.pending.first)

        let choice: SandboxEscapeCard.Choice = name == "run-once" ? .runOnce : .decline
        var authChecks = 0
        await store.answerSandboxEscape(choice, on: record, includeWorktrees: hasWorktrees ? true : nil) { reason in
            authChecks += 1
            #expect(reason == "Run one command outside the sandbox?")
            #expect(await client.bodies("consent.answer").isEmpty)
            return true
        }
        let bodies = await client.bodies("consent.answer")
        let sent = try choice == .runOnce ? F.checkedAnswer(expected) : ConsentFixture.answerParams(expected)
        #expect(bodies == [try JSONSerialization.data(withJSONObject: sent, options: .sortedKeys)])
        #expect(authChecks == (choice == .runOnce ? 1 : 0))
        #expect(store.localState(id: record.id) == .answeredHere)
    }

    @Test(arguments: ["always-with-checkbox", "always-without-checkbox"])
    func alwaysAnswerCapturesTheExactCheckboxShapeAndShowsItsOutcome(_ name: String) async throws {
        let sample = try #require(F.cases("always")[name])
        let pinned = try #require(sample["params"] as? [String: Any])
        let id = try #require(pinned["elicitationId"] as? String)
        let checked = pinned["includeWorktrees"] as? Bool
        let wire = ConsentFixture.data(try F.pendingAlways(answer: name))
        let client = SandboxEscapeClient(wire: wire, answer: try F.decode(sample))
        let clock = SandboxEscapeTestClock()
        let store = ElicitationStore(clients: [client], now: clock.now, supportsSandboxEscapeAlways: true)
        let record = try #require(await store.loadRecord(id: id))
        await store.answerSandboxEscape(.alwaysPrograms, on: record, includeWorktrees: checked) { _ in
            Issue.record("An unarmed choice must not ask for Face ID")
            return true
        }
        store.armSandboxEscapeAlways(on: record, includeWorktrees: checked)
        clock.advance(0.5)
        await store.answerSandboxEscape(.alwaysPrograms, on: record, includeWorktrees: checked == nil ? true : nil) { _ in
            Issue.record("The checkbox must be supplied exactly when worktrees are listed")
            return true
        }
        #expect(await client.bodies("consent.answer").isEmpty)

        var authChecks = 0
        await store.answerSandboxEscape(.alwaysPrograms, on: record, includeWorktrees: checked) { reason in
            authChecks += 1
            #expect(reason == (name == "always-with-checkbox" ? "Always allow these programs for this project and its other worktrees?"
                : "Always allow these programs for this project?"))
            #expect(await client.bodies("consent.answer").isEmpty)
            return true
        }
        #expect(await client.bodies("consent.answer") == [try JSONSerialization.data(
            withJSONObject: F.checkedAnswer(pinned), options: .sortedKeys)])
        #expect(authChecks == 1)
        let settled = try #require(store.record(id: record.id))
        #expect(settled.answeredOption?.label == "Always allow these programs for this project")
        #expect(settled.includeWorktrees == checked)
        #expect(ElicitationCardPresentation.outcomeLine(settled, local: store.localState(id: record.id))
            == "You chose: Always allow these programs for this project")
    }

    @Test func alwaysConfirmationWaitsForHalfASecondAndKeepsTheArmedScope() async throws {
        let wire = ConsentFixture.data(try F.pendingAlways())
        var answered = try F.answeredAlways()
        answered["includeWorktrees"] = false
        let receipt = ConsentFixture.data(["ok": true, "alreadyAnswered": false, "elicitation": answered])
        let client = SandboxEscapeClient(wire: wire, answer: receipt)
        let clock = SandboxEscapeTestClock()
        let store = ElicitationStore(clients: [client], now: clock.now, supportsSandboxEscapeAlways: true)
        let record = try #require(await store.loadRecord(id: "el_1"))
        store.armSandboxEscapeAlways(on: record, includeWorktrees: false)

        clock.advance(0.499)
        await store.answerSandboxEscape(.alwaysPrograms, on: record, includeWorktrees: false) { _ in
            Issue.record("A double tap must not ask for Face ID")
            return true
        }
        #expect(store.isArmed(choiceID: "always_programs", cardKey: record.id))
        clock.advance(0.001)
        await store.answerSandboxEscape(.alwaysPrograms, on: record, includeWorktrees: true) { _ in
            Issue.record("An arm for one scope must not unlock a different scope")
            return true
        }
        #expect(store.isArmed(choiceID: "always_programs", cardKey: record.id))
        #expect(await client.methods == ["consent.get"])

        await store.answerSandboxEscape(.alwaysPrograms, on: record, includeWorktrees: false) { reason in
            #expect(reason == "Always allow these programs for this project?")
            return true
        }
        let writes = await client.bodies("consent.answer")
        try #require(writes.count == 1)
        let written = try #require(writes.first)
        let params = try #require(JSONSerialization.jsonObject(with: written) as? [String: Any])
        #expect(params["includeWorktrees"] as? Bool == false)
        #expect(store.localState(id: record.id) == .answeredHere)
        #expect(store.armed == nil)
    }

    enum AlwaysReplyPath: CaseIterable {
        case receipt, recoveredReceipt, readBack, unreadableReply
    }

    @Test(arguments: AlwaysReplyPath.allCases)
    func onlyARecordedScopeThatMatchesTheAttemptShowsYouChose(_ path: AlwaysReplyPath) async throws {
        let cases: [(sent: Bool?, recorded: Bool?, confirms: Bool)] = [
            (true, true, true), (true, false, false), (true, nil, false),
            (false, true, false), (false, false, true), (false, nil, true),
            (nil, true, false), (nil, false, false), (nil, nil, true),
        ]
        for (sent, recorded, confirms) in cases {
            let fixture = sent == nil ? "always-without-checkbox" : "always-with-checkbox"
            let pending = try F.pendingAlways(answer: fixture)
            var answered = try F.answeredAlways(answer: fixture)
            answered["includeWorktrees"] = recorded
            let result = ConsentFixture.data(answered)
            let receipt = ConsentFixture.data(["ok": true, "alreadyAnswered": false, "elicitation": answered])
            let client = SandboxEscapeClient(wire: ConsentFixture.data(pending),
                answer: path == .unreadableReply ? Data() : receipt, wireAfterAnswer: path == .readBack ? nil : result)
            if path == .recoveredReceipt || path == .readBack { await client.setLostReply() }
            if path == .recoveredReceipt { await client.recover(.body(String(decoding: receipt, as: UTF8.self))) }

            let clock = SandboxEscapeTestClock()
            let store = ElicitationStore(clients: [client], now: clock.now, supportsSandboxEscapeAlways: true)
            let id = try #require(pending["elicitationId"] as? String)
            let record = try #require(await store.loadRecord(id: id))
            store.armSandboxEscapeAlways(on: record, includeWorktrees: sent)
            clock.advance(0.5)
            await store.answerSandboxEscape(.alwaysPrograms, on: record, includeWorktrees: sent) { _ in true }
            if path == .readBack {
                #expect(store.localState(id: record.id) == .settling)
                await client.setWire(result)
                await store.resolveAwaitedAnswer(id: record.id)
            }

            let expectedReads = path == .readBack ? 4 : (confirms && path != .unreadableReply ? 2 : 3)
            #expect(await client.bodies("consent.get").count == expectedReads)
            #expect(await client.bodies("consent.answer").count == 1)
            let settled = try #require(store.record(id: record.id))
            #expect(settled.includeWorktrees == recorded)
            let local = store.localState(id: record.id)
            #expect(local == (confirms ? .answeredHere : .alreadySettled))
            let prefix = confirms ? "You chose" : "Already answered"
            #expect(SandboxEscapeCard.status(settled, local: local, nowMs: F.nowMs)
                == "\(prefix): Always allow these programs for this project")
        }
    }

    @Test(arguments: ["project_root", "programs", "worktrees"])
    func changedLastingGrantBytesVetoTheAnswerAfterFaceID(_ field: String) async throws {
        var wire = try F.pendingAlways()
        var body = try #require(wire["sandboxEscape"] as? [String: Any])
        var always = try #require(body["always_programs"] as? [String: Any])
        func replacePath(with path: String) {
            if field == "project_root" { always[field] = path } else { always[field] = [path] }
            body["always_programs"] = always
            wire["sandboxEscape"] = body
        }
        replacePath(with: "/example/caf\u{00E9}")
        let client = SandboxEscapeClient(wire: ConsentFixture.data(wire), answer: try F.reply("always-with-checkbox", in: "always"))
        let clock = SandboxEscapeTestClock()
        let store = ElicitationStore(clients: [client], now: clock.now, supportsSandboxEscapeAlways: true)
        let record = try #require(await store.loadRecord(id: "el_1"))
        replacePath(with: "/example/cafe\u{0301}")
        let changed = try ElicitationRecord(wire: wire)
        let oldPart = try #require(record.sandboxEscape?.alwaysPrograms)
        let newPart = try #require(changed.sandboxEscape?.alwaysPrograms)
        #expect(oldPart.projectRoot == newPart.projectRoot && oldPart.programs == newPart.programs && oldPart.worktrees == newPart.worktrees)
        #expect(oldPart != newPart)

        store.armSandboxEscapeAlways(on: record, includeWorktrees: true)
        clock.advance(0.5)
        var authChecks = 0
        await store.answerSandboxEscape(.alwaysPrograms, on: record, includeWorktrees: true) { _ in
            authChecks += 1
            await client.setWire(ConsentFixture.data(wire))
            return true
        }
        #expect(authChecks == 1)
        #expect(await client.methods == ["consent.get", "consent.get"])
        #expect(store.failure?.text == "Nothing was sent. The card changed while you unlocked.")
    }

    @Test func listAndGetDeclareTheFeatureOnlyOnDeviceBuilds() async throws {
        let client = SandboxEscapeClient(wire: try F.reply("phone-get"), answer: Data())
        let page = try #require(try await client.pendingConsents().page)
        #expect(page.records.first?.sandboxEscape?.command == F.command)
        let record = try #require(try await client.elicitation(id: "el_1"))
        #expect(record.sandboxEscape?.command == F.command)
        for method in ["consent.list_pending", "consent.get"] {
            let encoded = try #require(await client.bodies(method).first)
            let params = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
            let declared = try #require(params["clientFeatures"] as? [String])
            #if targetEnvironment(simulator)
            #expect(!declared.contains("sandbox-escape-approval"))
            #expect(!declared.contains("sandbox-escape-always"))
            #else
            #expect(declared.contains("sandbox-escape-approval"))
            #expect(declared.contains("sandbox-escape-always"))
            #endif
            #expect(declared.contains("option-group"))
        }
    }

    @Test func aRefusalReloadsTheCardAndDoesNotResend() async throws {
        let client = SandboxEscapeClient(wire: try F.reply("phone-get"), answer: Data(),
                                         refusal: "elicitation_sandbox_escape_approval_required")
        let store = ElicitationStore(clients: [client], now: { F.now })
        let record = try #require(await store.loadRecord(id: "el_1"))
        await store.answerSandboxEscape(.decline, on: record)
        #expect(await client.bodies("consent.answer").count == 1)
        #expect(await client.bodies("consent.get").count == 2)
        #expect(store.failure?.cardKey == record.id)
    }

    @Test func unverifiedAlwaysAnswerShowsTheSameProofRefusalAsRunOnce() async throws {
        let sample = try #require(F.cases("always")["unverified-phone-refused"])
        let refusal = try JSONSerialization.data(withJSONObject: #require(sample["reply"]))
        let client = SandboxEscapeClient(wire: try F.reply("get-with-feature", in: "always"), answer: Data(), grantReply: refusal)
        let clock = SandboxEscapeTestClock()
        let store = ElicitationStore(clients: [client], now: clock.now, supportsSandboxEscapeAlways: true)
        let record = try #require(await store.loadRecord(id: "el_1"))
        store.armSandboxEscapeAlways(on: record, includeWorktrees: true)
        clock.advance(0.5)
        await store.answerSandboxEscape(.alwaysPrograms, on: record, includeWorktrees: true) { _ in true }
        #expect(store.failure == ElicitationFailure(cardKey: record.id, text: SandboxEscapeCard.cannotProveApp, requiresProductionPhone: true))
        #expect(await client.methods == ["consent.get", "consent.get", "consent.answer", "consent.get"])
    }

    /// Opening the same card can start a second read while the read after
    /// unlock is in flight. Only matching copies can finish that review.
    @Test(arguments: ["same", "changed", "withdrawn", "unreadable", "timeout"])
    func aSecondReadDuringTheUnlockCheckMustAgree(_ newer: String) async throws {
        let client = try F.unverifiedRunOnceClient()
        let store = ElicitationStore(clients: [client], now: { F.now })
        let shown = try #require(await store.loadRecord(id: "el_1"))
        let gate = SecretTestGate()
        await client.holdGet(on: gate)
        let review = Task { await store.answerSandboxEscape(.runOnce, on: shown) { _ in true } }
        await gate.waitUntilEntered()
        var wire = try F.pending()
        switch newer {
        case "changed": wire["expiresAtMs"] = F.nowMs + 100_000
        case "withdrawn": wire["state"] = "withdrawn"
        case "unreadable": wire = [:]
        default: break
        }
        await client.setWire(ConsentFixture.data(wire))
        let latest = await store.loadRecord(id: shown.id)
        // The delayed read either returns the copy reviewed or fails. The
        // latest copy alone must never stand in for a failed read.
        if newer == "timeout" { await client.setGetFails() }
        await client.setWire(try F.reply("phone-get"))
        await gate.release()
        await review.value
        #expect(store.records[shown.id] == latest)
        #expect(await client.bodies("consent.answer").count == (newer == "same" ? 1 : 0))
        if newer == "same" {
            #expect(store.failure?.requiresProductionPhone == true)
        }
    }

    @Test func aDelayedReviewReadKeepsTheNewerWaitingClock() async throws {
        let client = SandboxEscapeClient(wire: try F.reply("phone-get"), answer: try F.reply("run-once"))
        let store = ElicitationStore(clients: [client], now: { F.now })
        let shown = try #require(await store.loadRecord(id: "el_1"))
        var wire = try F.pending()
        wire["blockUntilMs"] = F.nowMs + 30_000
        let latest = try ElicitationRecord(wire: wire)
        let read = SecretTestGate(), answer = SecretTestGate()
        await client.holdGet(on: read)
        await client.holdReply(on: answer)
        let review = Task { await store.answerSandboxEscape(.runOnce, on: shown) { _ in true } }
        #expect(await WatchTestSupport.eventually { await client.bodies("consent.get").count == 2 })
        store.apply(page: .init(records: [latest], unreadable: []))
        await read.release()
        #expect(await WatchTestSupport.eventually { await client.bodies("consent.answer").count == 1 })
        #expect(store.records[shown.id] == latest && store.pending == [latest])
        await answer.release()
        await review.value
        #expect(await client.bodies("consent.answer").count == 1)
    }

    @Test(arguments: ["started", "renewed", "ended", "changed-expiry"])
    func onlyTheWaitersDeadlineCanChangeDuringUnlock(_ change: String) async throws {
        var wire = try F.pending()
        wire["blockUntilMs"] = change == "started" ? nil : F.nowMs + 5_000
        let other = SandboxEscapeClient(wire: ConsentFixture.data(wire), answer: Data())
        let serving = SandboxEscapeClient(wire: ConsentFixture.data(wire), answer: try F.reply("run-once"))
        let store = ElicitationStore(clients: [other, serving], now: { F.now })
        let key = ElicitationRecord.key("el_1", computer: 1)
        let original = try #require(await store.loadRecord(id: key))
        #expect(original.computer == 1)
        wire["blockUntilMs"] = change == "ended" ? nil : F.nowMs + 10_000
        if change == "changed-expiry" { wire["expiresAtMs"] = F.nowMs + 15_000 }
        let refreshed = ConsentFixture.data(wire)
        var checks = 0
        await store.answerSandboxEscape(.runOnce, on: original) { _ in
            checks += 1
            await serving.setWire(refreshed)
            return true
        }
        #expect(checks == 1)
        #expect(await other.methods.isEmpty)
        #expect(await serving.bodies("consent.get").count == 2)
        #expect(await serving.bodies("consent.answer").count == (change == "changed-expiry" ? 0 : 1))
    }

    @Test func unverifiedRunOnceExplainsProofAndLeavesTheCardAnswerable() async throws {
        let client = try F.unverifiedRunOnceClient()
        let store = ElicitationStore(clients: [client], now: { F.now })
        let record = try #require(await store.loadRecord(id: "el_1"))
        await store.answerSandboxEscape(.runOnce, on: record) { _ in true }

        let failure = try #require(store.failure)
        #expect(failure.cardKey == record.id)
        let unsupported = SandboxEscapeCardView.failureLine(
            failure, computerName: "Orchard", appAttestSupported: false, fingerprint: nil)
        #expect(unsupported.string == "This device can't prove that it runs the official Alfonso app, so it can't approve running this command. You can still decline.")
        let supported = SandboxEscapeCardView.failureLine(
            failure, computerName: "Orchard", appAttestSupported: true, fingerprint: F.proofExampleFingerprint)
        #expect(supported.string == "Orchard runs this command only after this phone proves it runs the official Alfonso app. On Orchard, run ck callosum pair --qr --attest 0123456789abcdef0123456789abcdef and scan the code. You can still decline.")
        #expect(await client.methods == ["consent.get", "consent.get", "consent.answer", "consent.get"])
        let reloaded = try #require(store.records[record.id])
        #expect(reloaded.isPending)
        #expect(store.canAnswer(reloaded))

        await store.answerSandboxEscape(.decline, on: reloaded) { _ in
            Issue.record("Declining must not ask for an unlock")
            return false
        }
        #expect(await client.bodies("consent.answer").count == 2)
        #expect(store.localState(id: record.id) == .answeredHere)
    }

    @Test(arguments: ["failure", "withdrawn", "new-unshown-field", "changed-and-returned", "omitted-and-returned"])
    func anUnlockCannotAuthorizeAnUnverifiedOrChangedCard(change: String) async throws {
        let wire = try F.pending()
        let client = SandboxEscapeClient(wire: ConsentFixture.data(wire), answer: try F.reply("run-once"))
        let otherClient = SandboxEscapeClient(wire: ConsentFixture.data(wire), answer: Data())
        let store = ElicitationStore(clients: [client, otherClient], now: { F.now })
        let id = ElicitationRecord.key("el_1", computer: 0)
        let shown = try #require(await store.loadRecord(id: id))
        var replaced = wire
        var request = try #require(wire["sandboxEscape"] as? [String: Any])
        request["call_key"] = "different-reviewed-request"
        replaced["sandboxEscape"] = request
        var withdrawn = wire
        withdrawn["state"] = "withdrawn"
        var differentCommand = wire
        request["command"] = "printf 'Different example'"
        differentCommand["sandboxEscape"] = request
        let different = try ElicitationRecord(wire: differentCommand)

        await store.answerSandboxEscape(.runOnce, on: shown) { _ in
            switch change {
            case "failure": await client.setGetFails()
            case "withdrawn": await client.setWire(ConsentFixture.data(withdrawn))
            case "new-unshown-field": await client.setWire(ConsentFixture.data(replaced))
            case "changed-and-returned":
                store.apply(page: .init(records: [different], unreadable: []))
                store.apply(page: .init(records: [shown], unreadable: []))
            case "omitted-and-returned":
                store.apply(page: .init(records: [], unreadable: []))
                store.apply(page: .init(records: [shown], unreadable: []))
            default: break
            }
            return true
        }

        #expect(await client.bodies("consent.get").count == 2)
        #expect(await otherClient.bodies("consent.get").isEmpty)
        #expect(await client.bodies("consent.answer").isEmpty)
        if change == "withdrawn" {
            #expect(store.records[shown.id]?.state == "withdrawn")
            #expect(store.failure == nil)
        } else {
            #expect(store.failure?.text == "Nothing was sent. The card changed while you unlocked.")
        }
    }

    @Test(arguments: ["store_busy", "elicitation_expired", "not-sent"])
    func recoveredDefiniteFailureShowsTheLocalMessageAndReadsTheCard(refusal: String) async throws {
        let client = SandboxEscapeClient(wire: try F.reply("phone-get"), answer: Data())
        await client.setLostReply()
        await client.recover(refusal == "not-sent" ? .notSent : .moduleError(refusal))
        let store = ElicitationStore(clients: [client], now: { F.now })
        let record = try #require(await store.loadRecord(id: "el_1"))
        await store.answerSandboxEscape(.decline, on: record)
        #expect(await client.bodies("consent.answer").count == 1)
        #expect(await client.bodies("consent.get").count == 2)
        #expect(store.failure?.text == ElicitationFailure.notAnsweredLine)
        #expect(store.canAnswer(record))
    }

    @Test func recoveryWithAMalformedReplyKeepsTheGenericAnswerGateClosedThroughReadback() async throws {
        let wire = ConsentFixture.record()
        let client = SandboxEscapeClient(wire: ConsentFixture.data(wire), answer: Data())
        await client.setLostReply()
        let store = ElicitationStore(clients: [client], now: { F.now })
        let record = try #require(await store.loadRecord(id: "eli_1"))
        let decline = try #require(record.option(id: "deny"))
        await store.tap(decline, on: record)
        #expect(store.localState(id: record.id) == .settling)

        let get = SecretTestGate()
        await client.holdGet(on: get)
        await client.recover(.body("{malformed"))
        let lookup = Task { await store.resolveAwaitedAnswer(id: record.id) }
        await get.waitUntilEntered()
        #expect(store.localState(id: record.id) == .settling)
        await store.tap(decline, on: record)
        #expect(await client.bodies("consent.answer").count == 1)
        await get.release()
        await lookup.value
    }

    @Test(arguments: ["pending", "wrong-choice", "wrong-id", "wrong-round"])
    func inconsistentSuccessRequiresReadback(mismatch: String) async throws {
        let wire = try F.pending()
        var returned = wire
        returned["state"] = mismatch == "pending" ? "pending" : "answered"
        returned["answeredChoiceId"] = mismatch == "wrong-choice" ? "run_once" : "decline"
        if mismatch == "wrong-round" { returned["round"] = 2 }
        if mismatch == "wrong-id" { returned["elicitationId"] = "el_other" }
        let answer = ConsentFixture.data(["ok": true, "alreadyAnswered": false, "elicitation": returned])
        let client = SandboxEscapeClient(wire: ConsentFixture.data(wire), answer: answer)
        let store = ElicitationStore(clients: [client], now: { F.now })
        let shown = try #require(await store.loadRecord(id: "el_1"))
        await store.answerSandboxEscape(.decline, on: shown)
        #expect(await client.bodies("consent.get").count == 2)
        #expect(await client.bodies("consent.answer").count == 1)
        #expect(store.records[shown.id] == shown)
        #expect(store.records.count == 1)
        #expect(store.canAnswer(shown))
    }

    @Test func aPendingReadbackRestoresTheCardToTheListWhenRecoveryEnds() async throws {
        let client = SandboxEscapeClient(wire: try F.reply("phone-get"), answer: Data())
        await client.setLostReply()
        let store = ElicitationStore(clients: [client], now: { F.now })
        let record = try #require(await store.loadRecord(id: "el_1"))
        await store.answerSandboxEscape(.decline, on: record)
        store.apply(page: .init(records: [record], unreadable: []))
        #expect(store.pending.isEmpty)
        await client.recover(.indeterminate)
        await store.resolveAwaitedAnswer(id: record.id)
        #expect(store.canAnswer(record))
        #expect(store.pending.map(\.id) == [record.id])
    }

    @Test func aPendingListReadDuringAnUncertainGenericAnswerSurvivesNotSentRecovery() async throws {
        let client = SandboxEscapeClient(wire: ConsentFixture.data(ConsentFixture.record()), answer: Data())
        await client.setLostReply()
        let store = ElicitationStore(clients: [client], now: { F.now })
        let record = try #require(await store.loadRecord(id: "eli_1"))
        await store.tap(try #require(record.option(id: "deny")), on: record)
        store.apply(page: .init(records: [record], unreadable: []))
        #expect(store.pending.isEmpty)
        await client.recover(.notSent)
        await store.resolveAwaitedAnswer(id: record.id)
        #expect(store.canAnswer(record))
        #expect(store.pending.map(\.id) == [record.id])
    }

    @Test func leavingBeforeTheLastWriteSendsNothingAndDoesNotLookUpAVeto() async throws {
        let gate = SecretTestGate()
        let client = SandboxEscapeClient(wire: try F.reply("phone-get"), answer: Data())
        await client.holdDispatch(on: gate)
        let store = ElicitationStore(clients: [client], now: { F.now })
        let card = try #require(await store.loadRecord(id: "el_1"))
        let task = Task { await store.answerSandboxEscape(.runOnce, on: card) { _ in true } }
        await gate.waitUntilEntered()
        task.cancel()
        await gate.release()
        await task.value
        #expect(await client.bodies("consent.answer").isEmpty)
        #expect(await client.recoveryCount == 0)
    }

    @Test func leavingAfterTheWriteDoesNotCancelReconciliation() async throws {
        let gate = SecretTestGate()
        let client = SandboxEscapeClient(wire: try F.reply("phone-get"), answer: Data())
        await client.holdReply(on: gate)
        await client.setLostReply()
        let store = ElicitationStore(clients: [client], now: { F.now })
        let card = try #require(await store.loadRecord(id: "el_1"))
        let task = Task { await store.answerSandboxEscape(.runOnce, on: card) { _ in true } }
        await gate.waitUntilEntered()
        task.cancel()
        await gate.release()
        await task.value
        #expect(await !client.replyWasCancelled)
        #expect(SandboxEscapeCard.status(card, local: store.localState(id: card.id), nowMs: F.nowMs) == "Checking your answer…")
        let settled = try #require((try JSONSerialization.jsonObject(with: F.reply("run-once")) as? [String: Any])?["elicitation"])
        await client.setWire(ConsentFixture.data(settled))
        await store.resolveAwaitedAnswer(id: card.id)
        #expect(store.localState(id: card.id) == .answeredHere)
        #expect(await client.bodies("consent.answer").count == 1)
    }

    @Test func anOlderEmptyListCannotSettleACardReadPendingWhileTheListWasInFlight() async throws {
        let gate = SecretTestGate()
        let client = SandboxEscapeClient(wire: ConsentFixture.data(ConsentFixture.record()), answer: Data())
        await client.holdList(ConsentFixture.list([]), on: gate)
        let store = ElicitationStore(clients: [client], now: { F.now })
        let refresh = Task { await store.refresh() }
        await gate.waitUntilEntered()
        let record = try #require(await store.loadRecord(id: "eli_1"))
        await gate.release()
        _ = await refresh.value
        let fresh = try #require(await store.loadRecord(id: "eli_1"))
        #expect(fresh == record)
        #expect(!store.isSettledElsewhere(fresh.id))
        #expect(store.canAnswer(fresh))
        #expect(store.pending.map(\.id) == [fresh.id])
    }

    @Test(arguments: [true, false])
    func anUncertainAnswerCannotBeResentBeforeReadback(tracksEffect: Bool) async throws {
        var pending = try F.pending()
        pending["elicitationId"] = "el_2"
        let client = LostCardClient(card: ConsentFixture.data(pending), tracksEffects: tracksEffect)
        await client.scriptAnswer(.lost)
        await client.settle(LostAnswerClient.effect(1), .lookupFailed(.timedOut))
        let store = ElicitationStore(clients: [client], now: { F.now })
        let record = try #require(await store.loadRecord(id: "el_2"))
        await client.setCardFails(true)
        await store.answerSandboxEscape(.decline, on: record)
        #expect(!store.canAnswer(record))
        #expect(SandboxEscapeCard.status(record, local: store.localState(id: record.id), nowMs: F.nowMs)
            == "Checking your answer…")
        await store.answerSandboxEscape(.decline, on: record)
        #expect(await client.answerCount == 1)

        let answered = try #require(ElicitationReplyParser.answerOutcome(data: F.reply("decline")).record)
        let result = try #require(JSONSerialization.jsonObject(with: F.reply("decline")) as? [String: Any])
        await client.setCard(ConsentFixture.data(try #require(result["elicitation"])))
        await client.setCardFails(false)
        let reopened = try #require(await store.loadRecord(id: "el_2"))
        #expect(reopened == answered)
        #expect(store.localState(id: record.id) == .answeredHere)
        #expect(await client.answerCount == 1)
    }

    @Test func lockScreenUsesOnlyTheSealedAgentName() throws {
        var push: [String: Any] = [
            "kind": "elicitation", "elicitationId": "el_1", "cardKind": "sandbox_escape",
            "agentName": " La\u{202E}rk\u{200B} ", "subject": "UNTRUSTED SUBJECT",
            "command": "UNTRUSTED COMMAND", "cwd": "UNTRUSTED PATH", "reason": "UNTRUSTED REASON",
        ]
        #expect(PushPayloadReader.deliveryBody(inPlaintext: ConsentFixture.data(push))
            == "Lark asks to run a command outside its sandbox")
        push["agentName"] = nil
        #expect(PushPayloadReader.deliveryBody(inPlaintext: ConsentFixture.data(push))
            == "A Fonso asks to run a command outside its sandbox")
    }
}
