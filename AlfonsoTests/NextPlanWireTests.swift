import CryptoKit
import Foundation
import SubcFed
import Testing
@testable import Alfonso

/// These recordings cover the waiting plan and the request to apply it.
/// `scripts/check-sample-pins.py` checks the tags and compares the fixture bytes
/// with the producer's files. These tests read the copied fixtures.
enum NextPlanSamples {
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures")
    static let viewFolder = fixtures.appendingPathComponent("plan-change-view-v1")
    static let flushFolder = fixtures.appendingPathComponent("runner-head-flush-v1")
    static let viewSumsDigest = "d7f74456c8274f1cb053f2a4dceaa1b146be7f954944f443f641e6609b52ed61"
    static let flushSumsDigest = "04b73258aac51d24c7e1772ec697b5fd2a0440b92573cc2078b75179e1dde03a"

    static func object(_ url: URL) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    /// A `plan-change-view-v1` sample: its request and ordered replies.
    static func view(_ name: String) throws -> (request: [String: Any], replies: [[String: Any]]) {
        let sample = try object(viewFolder.appendingPathComponent("\(name).json"))
        return (try #require(sample["request"] as? [String: Any]), try #require(sample["replies"] as? [[String: Any]]))
    }

    /// A `runner-head-flush-v1` sample: its request and its one reply.
    static func flush(_ name: String) throws -> (request: [String: Any], reply: [String: Any]) {
        let sample = try object(flushFolder.appendingPathComponent("\(name).json"))
        return (try #require(sample["request"] as? [String: Any]), try #require(sample["reply"] as? [String: Any]))
    }

    /// A success reply as the transport hands it over: unwrapped from its
    /// `result` envelope with the operation's own key handling.
    static func body(_ reply: [String: Any], _ method: FedOperation) throws -> Data {
        try FedManagementClient.decodeReply(
            body: JSONSerialization.data(withJSONObject: ["result": reply]), method: method.rawValue)
    }

    /// A pending sample's reply as the sheet decodes it.
    static func pending(_ name: String, from folder: URL = viewFolder) throws -> NextPlanChanges {
        let reply: [String: Any]
        if folder == viewFolder {
            reply = try #require(try view(name).replies.first)
        } else {
            reply = try flush(name).reply
        }
        return try NextPlanWire.pendingReply(body(reply, .runnerHeadPendingChanges),
                                             agentID: try #require(reply["agent_id"] as? String))
    }

    /// A pending sample's reply with some members replaced (`NSNull` removes one).
    static func pendingBody(_ name: String, changing changes: [String: Any] = [:]) throws -> Data {
        var reply = try #require(try view(name).replies.first)
        for (key, value) in changes {
            if value is NSNull { reply.removeValue(forKey: key) } else { reply[key] = value }
        }
        return try body(reply, .runnerHeadPendingChanges)
    }
}

@Suite struct NextPlanWireTests {
    // MARK: - Published sample manifests

    @Test(arguments: [
        (NextPlanSamples.viewFolder, NextPlanSamples.viewSumsDigest, 30),
        (NextPlanSamples.flushFolder, NextPlanSamples.flushSumsDigest, 17),
    ])
    func thePublishedSamplesMatchTheirSums(folder: URL, digest: String, count: Int) throws {
        func sha256(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
        let sums = try Data(contentsOf: folder.appendingPathComponent("SHA256SUMS"))
        #expect(sha256(sums) == digest)
        var listed: Set<String> = []
        for line in String(decoding: sums, as: UTF8.self).split(separator: "\n") {
            let fields = line.split(whereSeparator: \.isWhitespace)
            try #require(fields.count == 2)
            listed.insert(String(fields[1]))
            #expect(sha256(try Data(contentsOf: folder.appendingPathComponent(String(fields[1])))) == String(fields[0]),
                    "\(fields[1])")
        }
        let files = Set(try FileManager.default.contentsOfDirectory(atPath: folder.path))
        // The flush manifest lists only JSON, but the published set also includes its README.
        #expect(files == listed.union(["SHA256SUMS", "README.md"]))
        #expect(listed.filter { $0.hasSuffix(".json") }.count == count)
    }

    // MARK: - The fleet row's plan

    @Test(arguments: [
        ("internal-only", true, 1, 1, "free_points", "rebuild"),
        ("model-visible", false, 1, 1, "free_points", "rebuild"),
        ("idle-apply-now", false, 2, 2, "now", "next_run"),
        ("next-view-fallback", false, 1, 1, "next_run", "next_run"),
        ("inherited-automatic", false, 13, 189, "next_run", "next_run"),
        ("inherited-explicit", false, 13, 189, "now", "next_run"),
    ])
    func publishedFleetStatusKeepsPendingPlanFields(_ name: String, internalOnly: Bool, pending: Int,
                                                    generation: Int, applyMode: String, applies: String) throws {
        let url = NextPlanSamples.fixtures.appendingPathComponent("fleet-status-v1/response.pending-plan-\(name).json")
        let data = try NextPlanSamples.body(NextPlanSamples.object(url), .fleetStatus)
        let core = try JSONDecoder().decode(AgentFleetResidenceReply.self, from: data)
        #expect(!core.unchanged)
        #expect(core.agents?.count == 1)
        let plan = try #require(core.agents?.first?.plan)
        #expect(plan.internalOnly == internalOnly)
        #expect(plan.modelChange == false)
        #expect(plan.pending == pending)
        #expect(plan.pendingGeneration == generation)
        #expect(plan.applyMode == applyMode)
        #expect(plan.applies == applies)
        #expect(plan.sinceMs == 1_700_000_000_000)
    }

    /// The fleet row carries the waiting plan as prefrontal reports it: the
    /// row's own `plan`, not a count read from somewhere else.
    @Test(arguments: [
        ("fleet-status", false as Bool?, "Waiting" as String?),
        ("fleet-status-internal-only", true as Bool?, "Internal changes" as String?),
        ("fleet-status-notice-templates", false as Bool?, "Waiting" as String?),
        // A waiting model change alone leaves the plan out: it applies with
        // the next message, and the model line's note says so.
        ("fleet-status-model-change", nil as Bool?, nil as String?),
    ])
    func theFleetRowCarriesThePlan(_ name: String, internalOnly: Bool?, value: String?) throws {
        let reply = try #require(try NextPlanSamples.view(name).replies.first)
        let data = try FedManagementClient.decodeReply(
            body: JSONSerialization.data(withJSONObject: ["result": reply]), method: FedOperation.fleetStatus.rawValue)
        let core = try JSONDecoder().decode(AgentFleetResidenceReply.self, from: data)
        let row = try #require(core.agents?.first)
        #expect(row.plan?.internalOnly == internalOnly)
        #expect(NextPlanWords.rowValue(row.plan) == value)
        if let plan = row.plan {
            #expect(plan.pending == 1)
            #expect(plan.pendingGeneration == 1 && plan.applyMode == "free_points")
            #expect(plan.applies == "rebuild")
            #expect(plan.modelChange == false)
            #expect(plan.sinceMs == 1_700_000_000_000)
        }
        // The joined row keeps it, and so does the copy saved on the phone.
        let identity = AgentFleetIdentityRow(agentId: row.agentId, displayName: "ALF", tag: "alf", labels: [],
                                             role: "assistant", avatar: nil, project: nil, workspace: nil)
        let joined = AgentFleetRow(identity: identity, core: row)
        #expect(joined.plan == row.plan)
        let saved = try JSONDecoder().decode(AgentFleetRow.self, from: JSONEncoder().encode(joined))
        #expect(saved.plan == row.plan)
        #expect(saved == joined)
    }

    /// The watch's resync brings the plan, and its `plan: null` patch removes
    /// it when the plan applies, keeping the rest of the row.
    @Test(arguments: ["fleet-status-watch", "fleet-status-watch-internal-only", "fleet-status-watch-notice-templates"])
    func theWatchRemovesThePlanWithNull(_ name: String) throws {
        let replies = try NextPlanSamples.view(name).replies
        try #require(replies.count == 2)
        var state = FleetStatusWatch()
        let resync = try #require(try state.apply(JSONSerialization.data(withJSONObject: replies[0])))
        #expect(resync.first?.plan?.pending == 1)
        let applied = try #require(try state.apply(JSONSerialization.data(withJSONObject: replies[1])))
        #expect(applied.count == 1)
        #expect(applied.first?.plan == nil)
        #expect(applied.first?.residence?.harness == "opencode2", "the rest of the row stays")
        #expect(applied.first?.activity == "unknown")
    }

    @Test func theModelChangeWatchNeverShowsAPlan() throws {
        var state = FleetStatusWatch()
        var applied = 0
        for reply in try NextPlanSamples.view("fleet-status-watch-model-change").replies {
            let rows = try #require(try state.apply(JSONSerialization.data(withJSONObject: reply)),
                                    "every recorded batch is final")
            #expect(!rows.isEmpty)
            #expect(rows.allSatisfy { $0.plan == nil })
            applied += rows.count
        }
        #expect(applied > 0, "the watch delivered rows to check")
    }

    /// A plan shape this build can't read leaves the fleet readable.
    @Test func anUnreadablePlanLeavesTheRowReadable() throws {
        let row = try JSONDecoder().decode(AgentFleetCoreRow.self, from: Data(
            #"{"agentId":"a","residence":null,"plan":{"pending":"many"}}"#.utf8))
        #expect(row.plan == nil)
        #expect(NextPlanWords.rowValue(AgentFleetPlan(pending: 0, internalOnly: nil, modelChange: nil,
                                                      applies: nil, sinceMs: nil)) == nil)
        #expect(NextPlanWords.rowValue(AgentFleetPlan(pending: 3, internalOnly: false, modelChange: false,
                                                      applies: "rebuild", sinceMs: nil)) == "Waiting")
    }

    // MARK: - Requests

    /// The transport frames a request's parameters as the samples spell them,
    /// without this device's identity fields.
    static func framed(_ method: FedOperation, _ params: [String: any Sendable]) throws -> Any {
        let wire = try FedManagementClient.wireParams(
            params, harness: "ck-app", sessionID: "ambient", callerDirectory: "/ambient", method: method.rawValue)
        return try JSONSerialization.jsonObject(with: wire.jsonData())
    }

    @Test(arguments: ["pending-model", "pending-next-view", "pending-tool-schema", "pending-templates-only",
                      "pending-facts-only", "pending-none", "pending-after-idle-apply-now"])
    func thePendingRequestEqualsTheSample(_ name: String) throws {
        let request = try NextPlanSamples.view(name).request
        #expect(request["method"] as? String == FedOperation.runnerHeadPendingChanges.rawValue)
        let params = try #require(request["params"] as? [String: Any])
        let built = try Self.framed(.runnerHeadPendingChanges, NextPlanWire.pendingParams(agentID: "agent_00000011"))
        #expect(NSDictionary(dictionary: try #require(built as? [String: Any])).isEqual(to: params))
        #expect(FedManagementClient.identityFreeOperations.contains(FedOperation.runnerHeadPendingChanges.rawValue))
        #expect(FedManagementClient.verbatimReplyOperations.contains(FedOperation.runnerHeadPendingChanges.rawValue))
        #expect(FedManagementClient.moduleOverrides[FedOperation.runnerHeadPendingChanges.rawValue] == nil, "served by core")
        #expect(FedOperation.runnerHeadPendingChanges.schedulesAsRead)
    }

    /// One agent per flush, with the timing the samples name, and always the
    /// generation of the plan the person saw. Only the explicit-now recording
    /// omits the condition, which the phone supplies for both choices.
    @Test(arguments: [
        ("flush-explicit-now", NextPlanWire.When.now),
        ("flush-next-view", NextPlanWire.When.nextView),
    ])
    func theFlushRequestMatchesTheSample(_ name: String, when: NextPlanWire.When) throws {
        let request = try NextPlanSamples.view(name).request
        #expect(request["method"] as? String == FedOperation.runnerHeadFlush.rawValue)
        var params = try #require(request["params"] as? [String: Any])
        let pending = try NextPlanSamples.pending(when == .now ? "pending-tool-schema" : "pending-templates-only")
        let generation = try #require(pending.generation)
        if when == .now { params["pending_generation"] = generation }
        let built = try #require(try Self.framed(
            .runnerHeadFlush, NextPlanWire.flushParams(agentID: pending.agentID, when: when, pendingGeneration: generation))
            as? [String: Any])
        #expect(Set(built.keys) == ["agent_id", "when", "pending_generation"])
        #expect(NSDictionary(dictionary: built).isEqual(to: params))
        #expect(FedManagementClient.identityFreeOperations.contains(FedOperation.runnerHeadFlush.rawValue))
        #expect(FedManagementClient.verbatimReplyOperations.contains(FedOperation.runnerHeadFlush.rawValue))
        #expect(FedOperation.runnerHeadFlush.isMutation)
    }

    // MARK: - Pending replies

    /// The plan's tool definitions and module map arrive with their exact
    /// keys: the transport doesn't rename `new_tool` or a schema's properties.
    @Test func toolNamesAndSchemasKeepTheirExactKeys() throws {
        let schema = try NextPlanSamples.pending("pending-tool-schema")
        #expect(schema.pending)
        #expect(schema.applyMode == .freePoints)
        #expect(schema.nextViewSupported == false)
        #expect(schema.nextViewAtMs == 21_600_003)
        #expect(schema.generation == 2)
        let tool = try #require(schema.tools.first)
        #expect(schema.tools.count == 1)
        #expect(tool.name == "example")
        #expect(tool.module == "example-tools")
        #expect(tool.change == .changed)
        #expect(tool.before?.contains("\"limit\"") == true)
        #expect(tool.after?.contains("\"maximum\" : 10") == true)

        let modules = try NextPlanSamples.pending("pending-tools-only", from: NextPlanSamples.flushFolder)
        #expect(modules.tools.map(\.name) == ["new_tool", "old_tool"])
        #expect(modules.tools.map(\.change) == [.added, .removed])
        #expect(modules.tools.map(\.module) == ["tools-provider", "tools-provider"])
        #expect(modules.tools.allSatisfy { $0.before == nil && $0.after == nil }, "schemas are unavailable")
    }

    @Test func anInstructionDiffBecomesItsDeletionsAndAdditions() throws {
        let text = try NextPlanSamples.pending("pending-tools-and-text", from: NextPlanSamples.flushFolder)
        let instruction = try #require(text.instructions.first)
        #expect(instruction.preset == "head")
        #expect(instruction.module == "prefrontal")
        #expect(instruction.lines == [.init(kind: .deletion, text: "Old instruction."),
                                      .init(kind: .addition, text: "New instruction.")])
        let hashOnly = try NextPlanSamples.pending("pending-hash-only", from: NextPlanSamples.flushFolder)
        #expect(hashOnly.instructions.first?.lines == nil, "over the retention cap: no diff")
    }

    /// File headers count only outside a hunk: a deleted or added line whose
    /// own text starts with `--` or `++` is kept, a second file's headers after
    /// a finished hunk are not, and CRLF line ends read the same as LF.
    @Test(arguments: ["\n", "\r\n"])
    func diffLinesKeepTextStartingWithDashesOrPluses(_ end: String) {
        let diff = [
            "--- applied", "+++ pending", "@@ -1,3 +1,3 @@", " Keep this line.",
            "--- old rule", "-Old instruction.", "+++ new rule", "+New instruction.",
            "\\ No newline at end of file",
            "--- applied-2", "+++ pending-2", "@@ -1 +1 @@", "-x", "+y", "",
        ].joined(separator: end)
        #expect(NextPlanChanges.diffLines(diff) == [
            .init(kind: .deletion, text: "-- old rule"), .init(kind: .deletion, text: "Old instruction."),
            .init(kind: .addition, text: "++ new rule"), .init(kind: .addition, text: "New instruction."),
            .init(kind: .deletion, text: "x"), .init(kind: .addition, text: "y"),
        ])
    }

    /// `applied_generation` is proof only: a malformed value is no proof, and
    /// it doesn't make the rest of the reply unreadable.
    @Test func theAppliedGenerationIsReadAsProofOnly() throws {
        func applied(_ value: Any) throws -> Int? {
            try NextPlanWire.pendingReply(NextPlanSamples.pendingBody("pending-none", changing: ["applied_generation": value]),
                                          agentID: "agent_00000011").appliedGeneration
        }
        #expect(try applied(3) == 3)
        #expect(try applied(0) == 0)
        #expect(try applied("3") == nil)
        #expect(try applied(-1) == nil)
        #expect(try applied(2.5) == nil)
        #expect(try applied(true) == nil)
        #expect(try NextPlanSamples.pending("pending-none").appliedGeneration == 0)
        #expect(try applied(NSNull()) == nil)
    }

    @Test(arguments: [
        ("pending-model", false), ("pending-none", false), ("pending-next-view", true),
        ("pending-templates-only", true), ("pending-facts-only", true), ("pending-tool-schema", true),
    ])
    func everyPendingReplyDecodes(_ name: String, pending: Bool) throws {
        #expect(try NextPlanSamples.pending(name).pending == pending)
    }

    @Test func idleApplyIsScheduledButNotYetApplied() throws {
        let waiting = try NextPlanSamples.pending("pending-after-idle-apply-now")
        #expect(waiting.pending && waiting.applyMode == .now && waiting.applies == "next_run")
        #expect(waiting.generation == 2 && waiting.appliedGeneration == 0)
    }

    @Test(arguments: [("automatic", "next_run"), ("explicit", "now")])
    func anInheritedPlanKeepsItsScheduleUntilTheWatchClearsIt(_ kind: String, _ mode: String) throws {
        let changes = try NextPlanSamples.pending("pending-inherited-\(kind)")
        #expect(changes.pending && changes.applies == "next_run")
        #expect(changes.generation == 189 && changes.appliedGeneration == 176)
        #expect(changes.applyMode?.rawValue == mode)
        let replies = try NextPlanSamples.view("fleet-status-watch-inherited-\(kind)").replies
        try #require(replies.count == 2)
        var state = FleetStatusWatch()
        let before = try state.apply(JSONSerialization.data(withJSONObject: replies[0]))
        let plan = try #require(before?.first?.plan)
        #expect(plan.pending == 13 && plan.pendingGeneration == changes.generation)
        #expect(plan.applyMode == mode && NextPlanWords.rowValue(plan) == nil)
        let after = try state.apply(JSONSerialization.data(withJSONObject: replies[1]))
        let agent = try #require(after?.first)
        #expect(agent.agentId == changes.agentID && agent.plan == nil)
    }

    @Test func aReplyForAnotherAgentOrWithoutPendingIsRefused() throws {
        let data = try NextPlanSamples.pendingBody("pending-next-view")
        #expect(throws: NextPlanReplyError.otherAgent) { try NextPlanWire.pendingReply(data, agentID: "agent_99") }
        let missing = try NextPlanSamples.pendingBody("pending-next-view", changing: ["pending": NSNull()])
        #expect(throws: NextPlanReplyError.malformed("pending")) {
            try NextPlanWire.pendingReply(missing, agentID: "agent_00000011")
        }
        let numberFlag = try NextPlanSamples.pendingBody("pending-next-view", changing: ["next_view_supported": 1])
        #expect(throws: NextPlanReplyError.malformed("next_view_supported")) {
            try NextPlanWire.pendingReply(numberFlag, agentID: "agent_00000011")
        }
        let unknownMode = try NextPlanWire.pendingReply(
            NextPlanSamples.pendingBody("pending-next-view", changing: ["apply_mode": "later"]), agentID: "agent_00000011")
        #expect(unknownMode.applyMode == nil, "an unrecognized mode is kept out, not guessed")
    }

    // MARK: - Flush replies

    @Test(arguments: [("pending-changed", "pending_changed", "accepted"),
                      ("next-view-unsupported", "next_view_unsupported", "unchanged")])
    func aBatchCannotConfirmTheSinglePlanShownOnThePhone(_ name: String, _ code: String, _ other: String) throws {
        let replies = try NextPlanSamples.view("flush-batch-\(name)").replies
        let batch = try #require(replies.first)
        let rows = try #require(batch["results"] as? [[String: Any]])
        #expect(rows.compactMap { $0["outcome"] as? String } == ["refused", other])
        #expect(rows.first?["code"] as? String == code)
        let data = try NextPlanSamples.body(batch, .runnerHeadFlush)
        #expect(throws: DecodingError.self) { try NextPlanWire.flushReply(data, agentID: "agent_00000011") }
    }

    @Test func planConditionsAreNeverRoundedOrReadAsFlags() throws {
        for value: Any in [true, -1, 2.75, UInt64.max] {
            let data = try NextPlanSamples.pendingBody("pending-tool-schema", changing: ["pending_generation": value])
            #expect(throws: NextPlanReplyError.malformed("pending_generation")) {
                try NextPlanWire.pendingReply(data, agentID: "agent_00000011")
            }
        }
        let data = try NextPlanSamples.pendingBody("pending-tool-schema", changing: ["pending": 1])
        #expect(throws: NextPlanReplyError.malformed("pending")) {
            try NextPlanWire.pendingReply(data, agentID: "agent_00000011")
        }
        for value: Any in [true, -1, 2.75, UInt64.max] {
            let data = try NextPlanSamples.pendingBody("pending-tool-schema", changing: ["generation": value])
            #expect(throws: NextPlanReplyError.malformed("generation")) {
                try NextPlanWire.pendingReply(data, agentID: "agent_00000011")
            }
        }
    }

    /// A waiting plan names itself once by `generation`. An echoed
    /// `pending_generation` that disagrees can't say which plan is waiting,
    /// so the reply is refused; with nothing waiting there is nothing to name.
    @Test func aWaitingPlanWhoseTwoNumbersDifferIsRefused() throws {
        let differ = try NextPlanSamples.pendingBody("pending-tool-schema", changing: ["pending_generation": 3])
        #expect(throws: NextPlanReplyError.malformed("pending_generation")) {
            try NextPlanWire.pendingReply(differ, agentID: "agent_00000011")
        }
        let generationOnly = try NextPlanWire.pendingReply(NextPlanSamples.pendingBody(
            "pending-tool-schema", changing: ["pending_generation": NSNull()]), agentID: "agent_00000011")
        #expect(generationOnly.generation == 2)
        let echoOnly = try NextPlanWire.pendingReply(NextPlanSamples.pendingBody(
            "pending-tool-schema", changing: ["generation": NSNull()]), agentID: "agent_00000011")
        #expect(echoOnly.generation == nil, "the echo never stands in for the plan's generation")
        let nothingWaits = try NextPlanWire.pendingReply(NextPlanSamples.pendingBody(
            "pending-tool-schema", changing: ["pending": false, "pending_generation": 3]), agentID: "agent_00000011")
        #expect(!nothingWaits.pending)
    }

    @Test(arguments: [
        ("flush-idle", "accepted", false), ("flush-running", "accepted", true), ("flush-explicit-now", "accepted", true),
        ("flush-parked", "accepted", false), ("flush-unchanged", "unchanged", false), ("flush-next-view", "accepted", false),
    ])
    func everyFlushReplyDecodes(_ name: String, outcome: String, running: Bool) throws {
        let reply = try #require(try NextPlanSamples.view(name).replies.first)
        let decoded = try NextPlanWire.flushReply(NextPlanSamples.body(reply, .runnerHeadFlush), agentID: "agent_00000011")
        #expect(decoded.outcome == outcome)
        #expect(decoded.runInProgress == running)
        #expect(throws: NextPlanReplyError.otherAgent) {
            try NextPlanWire.flushReply(NextPlanSamples.body(reply, .runnerHeadFlush), agentID: "agent_00000022")
        }
    }

    @Test(arguments: [("changed", "accepted"), ("configured-persona", "accepted"),
                      ("unchanged", "unchanged"), ("already_pending", "already_pending"),
                      ("already_pending_next_view", "already_pending")])
    func theFlushSetsRepliesDecode(_ name: String, outcome: String) throws {
        let reply = try NextPlanSamples.flush(name).reply
        let decoded = try NextPlanWire.flushReply(NextPlanSamples.body(reply, .runnerHeadFlush), agentID: "agent_00000011")
        #expect(decoded.outcome == outcome)
        if outcome == "already_pending" { #expect(decoded.appliesFromNextRun == (name == "already_pending")) }
    }

    /// Refusals arrive coded and are worded plainly, never with the code or
    /// the computer's own text.
    @Test(arguments: [
        // flush-refused names an unknown agent, which prefrontal reports
        // with the not-a-runner-head code.
        ("view", "flush-refused", "This Fonso no longer has a plan to change."),
        ("flush", "refused-non-operator", "You don’t have permission to change when this plan starts."),
        ("flush", "refused-plugin-head", "This Fonso no longer has a plan to change."),
    ])
    func refusalsAreWordedByCode(_ set: String, _ name: String, sentence: String) throws {
        let reply = set == "view" ? try #require(try NextPlanSamples.view(name).replies.first)
            : try NextPlanSamples.flush(name).reply
        var thrown: (any Error)?
        do {
            _ = try FedManagementClient.decodeReply(body: JSONSerialization.data(withJSONObject: reply),
                                                    method: FedOperation.runnerHeadFlush.rawValue)
        } catch { thrown = error }
        let error = try #require(thrown)
        let code = try #require(reply["code"] as? String)
        #expect(error.managementCode == code)
        let words = NextPlanWords.failure(error)
        #expect(words == sentence)
        #expect(!words.contains(code))
        #expect(!words.contains(try #require(reply["message"] as? String)))
        #expect(NextPlanWords.refusal(code: "something_new") == "The computer didn’t accept the change.")
    }
}
