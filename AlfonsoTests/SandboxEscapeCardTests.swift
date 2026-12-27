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
    func aQuickSessionsCardNamesTheSession(_ kind: String) throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/session-cards-v1/\(kind)-phone-get-reply.json")
        let body = try FedManagementClient.decodeReply(body: Data(contentsOf: url), method: FedOperation.consentGet.rawValue)
        let card = try ElicitationRecord(wire: JSONSerialization.jsonObject(with: body))
        let asker = AskAsker.resolve(card, in: AgentCreatureDirectory(), computerNames: ["Studio", "Laptop"])
        #expect(asker.title == (kind == "sandbox" ? "Quick session" : "Quick session asks"))
        #expect(card.requesterName == "Agent Foundational Toolkit")
    }

    /// A card that lost the line about its command must not offer to run it.
    @Test func aCardWithAnUnreadableNoteIsRefused() throws {
        var wire = try F.pending()
        wire["commandNote"] = "Some files aren't shown."
        #expect(try ApprovalPageTests.Phone(ConsentFixture.data(wire)).page?.what?.command?.note?.text == "Some files aren't shown.")
        for value: Any in ["", "One line\nand another", String(repeating: "a", count: 501), 7, NSNull()] {
            wire["commandNote"] = value
            let phone = try ApprovalPageTests.Phone(ConsentFixture.data(wire))
            #expect(phone.page?.options.contains(where: \.allows) != true)
        }
    }

    @Test func pinnedReadsOnlyOfferAlwaysProgramsWithTheFeature() throws {
        let record = try ElicitationRecord(wire: F.pending(in: "always", name: "get-with-feature"))
        let phone = try ApprovalPageTests.Phone(record, at: F.nowMs)
        let offer = try #require(phone.page?.programs)
        #expect(offer.project.text == "/example/orchard")
        #expect(offer.programs.map(\.text) == ["/example/bin/inventory", "/example/bin/report"])
        #expect(offer.worktrees?.folders.map(\.text) == ["/example/orchard-spring", "/example/orchard-autumn"])
        #expect(record.option(id: "always_programs")?.effect.isGrant == true)
        #expect(try sharedChoices(record) == ["run_once", "always_programs", "decline"])
        let withoutFeature = try ElicitationRecord(wire: F.pending(in: "always", name: "get-without-feature"))
        #expect(try ApprovalPageTests.Phone(withoutFeature, at: F.nowMs).page?.programs == nil)
        #expect(withoutFeature.option(id: "always_programs") == nil)
        #expect(try sharedChoices(withoutFeature) == ["run_once", "decline"])
        let withoutWorktrees = try ElicitationRecord(wire: F.pendingAlways(answer: "always-without-checkbox"))
        let noWorktrees = try ApprovalPageTests.Phone(withoutWorktrees, at: F.nowMs)
        #expect(try #require(noWorktrees.page?.programs).worktrees == nil)
        #expect(try sharedChoices(withoutWorktrees) == ["run_once", "always_programs", "decline"])
    }

    @Test func anUnreadableAlwaysProgramsMemberDoesNotHideTheOneRunRequest() throws {
        var wire = try F.pendingWithAlwaysPrograms()
        var body = try #require(wire["sandboxEscape"] as? [String: Any])
        body["always_programs"] = ["project_root": "/example/orchard", "programs": "/not/an/array"]
        wire["sandboxEscape"] = body
        let record = try ElicitationRecord(wire: wire)
        let phone = try ApprovalPageTests.Phone(record, at: F.nowMs)
        #expect(phone.page?.programs == nil)
        #expect(phone.page?.what?.command?.text.text == F.command)
        #expect(try sharedChoices(record) == ["run_once", "decline"])
    }

    private func sharedChoices(_ record: ElicitationRecord) throws -> [String] {
        let phone = try ApprovalPageTests.Phone(record, at: F.nowMs)
        return try #require(phone.page).options.map(\.id)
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
                #expect((raw["sandbox_escape"] as? [String: Any])?["command"] as? String == F.command)
                continue
            }
            let record = if sample["method"] as? String == "consent.answer" {
                try #require(ElicitationReplyParser.answerOutcome(data: body).record)
            } else {
                try ElicitationRecord(wire: result)
            }
            let phone = try ApprovalPageTests.Phone(record, at: F.nowMs)
            let request = try #require(phone.page?.what?.command)
            #expect(record.state == states[name], "\(name)")
            #expect(record.title == "Run one command outside the sandbox?")
            #expect(SandboxEscapeCard.title == record.title)
            #expect(request.level == "standard" && request.keepsRunning)
            #expect(request.text.text.utf8.elementsEqual(F.command.utf8))
            #expect(request.folder.text == "/example/orchard")
            #expect(request.shell.text == "/example/bin/sh")
            #expect(request.reason.text == "Show the inventory report in the example folder.")
            #expect(record.expiresAtMs == 1_800_000_600_000)
            #expect(record.defaultChoiceID == "decline")
            let worker = !isDevelopment && ["phone-get", "run-once", "desktop-get"].contains(name)
            #expect(SandboxEscapeCard.headerAgentLine(record.subject) == (worker ? "Lark asks" : "Lark"), "\(name)")
            #expect(ElicitationCardPresentation.workerLine(record.subject) == (worker ? "A worker asked." : nil))
            if states[name] == "pending" {
                #expect(try sharedChoices(record) == ["run_once", "decline"], "\(name)")
            }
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

    @Test func listAndGetDeclareTheFeatureOnlyOnDeviceBuilds() async throws {
        let client = SandboxEscapeClient(wire: try F.reply("phone-get"), answer: Data())
        let page = try #require(try await client.pendingConsents().page)
        let listed = try #require(page.records.first)
        #expect(try ApprovalPageTests.Phone(listed, at: F.nowMs).page?.what?.command?.text.text == F.command)
        let record = try #require(try await client.elicitation(id: "el_1"))
        #expect(try ApprovalPageTests.Phone(record, at: F.nowMs).page?.what?.command?.text.text == F.command)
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
