import Foundation

/// The calls behind a runner head's New plan sheet: prefrontal's
/// `runner_head.pending_changes`, which says what the waiting plan changes
/// and when it applies, and `runner_head.flush`, which asks for it to apply
/// now or at the head's next context reduction.
///
/// Both go to one agent at a time (`{agent_id}`), never as a batch, and both
/// replies are decoded as served (`FedManagementClient.verbatimReplyOperations`),
/// as prefrontal's `plan-change-view-v1` and `runner-head-flush-v1` samples
/// spell them.
enum NextPlanWire {
    /// When a flush asks the waiting plan to apply.
    enum When: String, Equatable, Sendable {
        /// Apply now: the runner takes the plan with the head's next message,
        /// after any turn in progress.
        case now
        /// Wait for the head's next context reduction.
        case nextView = "next_view"
    }

    static func pendingParams(agentID: String) -> [String: any Sendable] {
        ["agent_id": agentID]
    }

    /// The refusal a conditional flush gets when the waiting plan is no
    /// longer the one the person saw. Nothing was applied; only the code is
    /// read, never the generation its detail names, and the plan is read again.
    static let pendingChangedCode = "pending_changed"

    /// The flush is conditional on the waiting plan the person saw:
    /// `pending_generation` is the `generation` of the read the sheet
    /// showed, so prefrontal applies nothing if another plan has replaced it
    /// since. There is no unconditional form, and `when` is always named.
    static func flushParams(agentID: String, when: When, pendingGeneration: Int) -> [String: any Sendable] {
        ["agent_id": agentID, "when": when.rawValue, "pending_generation": pendingGeneration]
    }

    static func pendingReply(_ data: Data, agentID: String) throws -> NextPlanChanges {
        try NextPlanChanges(data, agentID: agentID)
    }

    static func flushReply(_ data: Data, agentID: String) throws -> NextPlanFlushReply {
        let reply = try JSONDecoder().decode(NextPlanFlushReply.self, from: data)
        guard reply.agentID == agentID else { throw NextPlanReplyError.otherAgent }
        return reply
    }
}

/// A reply this build can't trust for the agent it asked about.
enum NextPlanReplyError: Error, Equatable {
    case malformed(String)
    case otherAgent
}

/// Prefrontal's answer to `runner_head.flush` for one agent.
struct NextPlanFlushReply: Decodable, Equatable, Sendable {
    let agentID: String
    /// Keep unknown outcomes readable. The sheet checks the current plan after any reply.
    let outcome: String
    let generation: Int?
    let appliedGeneration: Int?
    let appliesFromNextRun: Bool?
    /// Whether the head was in a turn when the flush was accepted.
    let runInProgress: Bool?

    private enum CodingKeys: String, CodingKey {
        case agentID = "agent_id", outcome, generation
        case appliedGeneration = "applied_generation"
        case appliesFromNextRun = "applies_from_next_run"
        case runInProgress = "run_in_progress"
    }
}

/// What a runner head's waiting plan changes, as `runner_head.pending_changes`
/// reports it. Held in memory only, for as long as the sheet shows it.
struct NextPlanChanges: Equatable, Sendable {
    /// How the waiting plan is set to start (`apply_mode`).
    enum ApplyMode: String, Equatable, Sendable {
        /// At a step that already discards the prompt cache (a cache rebuild),
        /// or, after `next_view_at_ms`, also at a context reduction.
        case freePoints = "free_points"
        /// At the next context reduction, as Apply on next context reduction asked.
        case nextView = "next_view"
        /// With the next message, because the runner can't wait for a
        /// context reduction.
        case nextRun = "next_run"
        /// With the next message, as Apply now asked.
        case now

        /// A fallback can still say `applies: rebuild`. Prefer the finer
        /// timing shared by the fleet summary and the open sheet.
        static func startsWithNextMessage(_ mode: Self?, applies: String?) -> Bool {
            switch mode {
            case .now, .nextRun: true
            case .nextView, .freePoints: false
            case nil: applies == "next_run"
            }
        }
    }

    enum Change: Equatable, Sendable { case added, changed, removed }

    struct Tool: Equatable, Sendable {
        let name: String
        /// The module that provides the tool, when the computer names it.
        let module: String?
        let change: Change
        /// The tool's definition before and after, as pretty-printed JSON,
        /// only when the computer sent both.
        let before: String?
        let after: String?
    }

    /// One line of a changed instruction's diff.
    struct DiffLine: Equatable, Sendable {
        enum Kind: Equatable, Sendable { case deletion, addition }
        let kind: Kind
        let text: String
    }

    struct Instruction: Equatable, Sendable {
        /// The instruction's preset (`head` for the head's own instructions).
        let preset: String?
        /// A title the computer supplied for the instruction, if any.
        let title: String?
        let module: String?
        let change: Change
        /// The diff's deletions and additions; nil when the computer sent no
        /// diff, such as for text over its retention cap.
        let lines: [DiffLine]?
        let truncated: Bool
    }

    let agentID: String
    let pending: Bool
    /// `rebuild` or `next_run`, kept as the wire's word.
    let applies: String?
    /// The recognized `apply_mode`; nil when absent or unrecognized.
    let applyMode: ApplyMode?
    let nextViewAtMs: Int64?
    /// Whether the runner can wait for a context reduction; nil when the
    /// computer didn't say.
    let nextViewSupported: Bool?
    let modelBefore: RunnerHeadModel?
    let modelAfter: RunnerHeadModel?
    let tools: [Tool]
    let instructions: [Instruction]
    let noticeTemplatesChanged: Bool
    let otherPlanDetailsChanged: Bool
    /// The waiting plan's generation (`generation`), which a flush names as
    /// `pending_generation` so that only this plan can be applied. Nil when
    /// the reply doesn't name it, and then nothing is offered to apply.
    let generation: Int?
    /// The plan generation the runner was last seen to apply
    /// (`applied_generation`); nil when absent or not a whole number of zero
    /// or more. Only ever used as proof that a lost flush's plan applied.
    let appliedGeneration: Int?

    var toolsChanged: Bool { !tools.isEmpty }
    var instructionsChanged: Bool { !instructions.isEmpty }
    var modelChanged: Bool {
        guard let modelBefore, let modelAfter else { return false }
        return modelBefore != modelAfter
    }

    init(_ data: Data, agentID: String) throws {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NextPlanReplyError.malformed("not an object")
        }
        guard let agent = object["agent_id"] as? String else { throw NextPlanReplyError.malformed("agent_id") }
        guard agent == agentID else { throw NextPlanReplyError.otherAgent }
        guard let pending = try Self.flag("pending", in: object) else { throw NextPlanReplyError.malformed("pending") }
        self.agentID = agent
        self.pending = pending
        applies = try Self.optional(String.self, "applies", in: object)
        let mode = try Self.optional(String.self, "apply_mode", in: object)
        applyMode = mode.flatMap(ApplyMode.init(rawValue:))
        nextViewAtMs = try Self.nonnegativeInteger("next_view_at_ms", in: object)
        nextViewSupported = try Self.flag("next_view_supported", in: object)
        modelBefore = try Self.model("model_before", in: object)
        modelAfter = try Self.model("model_after", in: object)
        noticeTemplatesChanged = try Self.flag("notice_templates_changed", in: object) ?? false
        otherPlanDetailsChanged = try Self.flag("other_plan_details_changed", in: object) ?? false
        generation = try Self.nonnegativeInteger("generation", in: object)
        // Prefrontal may also echo the waiting plan's generation as
        // `pending_generation`. It never stands in for `generation`, and a
        // waiting plan whose two numbers differ can't say which plan it is.
        let echoed: Int? = try Self.nonnegativeInteger("pending_generation", in: object)
        if pending, let generation, let echoed, echoed != generation {
            throw NextPlanReplyError.malformed("pending_generation")
        }
        // Proof only: a malformed value proves nothing, but it doesn't make
        // the rest of the plan unreadable.
        let applied: Int? = try? Self.nonnegativeInteger("applied_generation", in: object)
        appliedGeneration = applied

        let modules = try Self.optional([String: Any].self, "tool_modules", in: object) ?? [:]
        var toolModules: [String: String] = [:]
        for (name, value) in modules {
            guard let module = value as? String else { throw NextPlanReplyError.malformed("tool_modules") }
            toolModules[name] = module
        }
        let schemasAvailable = (object["schemas"] as? String) != "unavailable"
        var tools: [Tool] = []
        for entry in try Self.optional([Any].self, "tools_changed", in: object) ?? [] {
            guard let tool = entry as? [String: Any], let name = tool["name"] as? String else {
                throw NextPlanReplyError.malformed("tools_changed")
            }
            let before = try schemasAvailable ? Self.schema(tool["before_schema"]) : nil
            let after = try schemasAvailable ? Self.schema(tool["after_schema"]) : nil
            let both = before != nil && after != nil
            tools.append(Tool(name: name, module: tool["module"] as? String ?? toolModules[name], change: .changed,
                              before: both ? before : nil, after: both ? after : nil))
        }
        for (key, change) in [("tools_added", Change.added), ("tools_removed", .removed)] {
            for entry in try Self.optional([Any].self, key, in: object) ?? [] {
                guard let name = entry as? String else { throw NextPlanReplyError.malformed(key) }
                tools.append(Tool(name: name, module: toolModules[name], change: change, before: nil, after: nil))
            }
        }
        self.tools = tools

        var instructions: [Instruction] = []
        for entry in try Self.optional([Any].self, "system_text", in: object) ?? [] {
            guard let text = entry as? [String: Any] else { throw NextPlanReplyError.malformed("system_text") }
            let item = text["item"] as? [String: Any]
            let change: Change = switch (text["change"] as? String) ?? "" {
            case "added": .added
            case "removed": .removed
            default: .changed
            }
            instructions.append(Instruction(
                preset: item?["preset"] as? String, title: item?["title"] as? String,
                module: text["module"] as? String, change: change,
                lines: (text["diff"] as? String).map(Self.diffLines),
                truncated: text["truncated"] as? Bool ?? false))
        }
        self.instructions = instructions
    }

    /// The deletions and additions of a unified diff. File headers (`---`,
    /// `+++`) are recognized only outside a hunk, so a deleted or added line
    /// whose own text starts with `--` or `++` is kept; each hunk ends after
    /// the line counts its `@@` header names. Unchanged context lines, `\`
    /// markers and other headers are left out. Lines may end in CRLF.
    static func diffLines(_ diff: String) -> [DiffLine] {
        var result: [DiffLine] = []
        // Lines still due in the current hunk, from the old and new side; nil
        // outside a hunk. A header without counts runs to the next `@@`.
        var remaining: (old: Int, new: Int)?
        for raw in diff.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" }) {
            var line = Substring(raw)
            if line.hasSuffix("\r") { line = line.dropLast() }
            if line.hasPrefix("@@") {
                remaining = hunkCounts(line) ?? (old: .max, new: .max)
                continue
            }
            guard var counts = remaining else { continue }
            if line.hasPrefix("-") {
                result.append(DiffLine(kind: .deletion, text: String(line.dropFirst())))
                counts.old -= 1
            } else if line.hasPrefix("+") {
                result.append(DiffLine(kind: .addition, text: String(line.dropFirst())))
                counts.new -= 1
            } else if line.hasPrefix("\\") {
                continue
            } else {
                counts.old -= 1
                counts.new -= 1
            }
            remaining = counts.old <= 0 && counts.new <= 0 ? nil : counts
        }
        return result
    }

    /// The old and new line counts of a `@@ -a,b +c,d @@` hunk header; a
    /// missing count is one line.
    private static func hunkCounts(_ header: Substring) -> (old: Int, new: Int)? {
        let fields = header.split(separator: " ")
        guard fields.count >= 3, fields[1].hasPrefix("-"), fields[2].hasPrefix("+") else { return nil }
        func count(_ range: Substring) -> Int? {
            let parts = range.dropFirst().split(separator: ",", omittingEmptySubsequences: false)
            guard parts.count <= 2, let start = Int(parts[0]), start >= 0 else { return nil }
            guard parts.count == 2 else { return 1 }
            guard let length = Int(parts[1]), length >= 0 else { return nil }
            return length
        }
        guard let old = count(fields[1]), let new = count(fields[2]) else { return nil }
        return (old, new)
    }

    /// A schema as readable JSON, its property names and values exactly as
    /// sent; nil when the member is absent or null.
    private static func schema(_ value: Any?) throws -> String? {
        guard let value, !(value is NSNull) else { return nil }
        guard JSONSerialization.isValidJSONObject(value) else { throw NextPlanReplyError.malformed("schema") }
        let data = try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }

    /// A member that may be absent or null, but must have `type` when present.
    private static func optional<T>(_ type: T.Type, _ key: String, in object: [String: Any]) throws -> T? {
        guard let value = object[key], !(value is NSNull) else { return nil }
        guard let typed = value as? T else { throw NextPlanReplyError.malformed(key) }
        return typed
    }

    /// The phone echoes the generation in its apply request. Rounding or
    /// wrapping it could name a different plan from the one on the sheet.
    private static func nonnegativeInteger<T: FixedWidthInteger>(_ key: String, in object: [String: Any]) throws -> T? {
        guard let value = try optional(NSNumber.self, key, in: object) else { return nil }
        guard CFGetTypeID(value) != CFBooleanGetTypeID(), let result = T(value.stringValue), result >= 0 else {
            throw NextPlanReplyError.malformed(key)
        }
        return result
    }

    /// A true or false member. JSON numbers also bridge to `Bool`, so the
    /// member's own type is checked.
    private static func flag(_ key: String, in object: [String: Any]) throws -> Bool? {
        guard let value = try optional(NSNumber.self, key, in: object) else { return nil }
        guard CFGetTypeID(value) == CFBooleanGetTypeID() else { throw NextPlanReplyError.malformed(key) }
        return value.boolValue
    }

    private static func model(_ key: String, in object: [String: Any]) throws -> RunnerHeadModel? {
        guard let value = try optional([String: Any].self, key, in: object) else { return nil }
        let data = try JSONSerialization.data(withJSONObject: value)
        do { return try JSONDecoder().decode(RunnerHeadModel.self, from: data) }
        catch { throw NextPlanReplyError.malformed(key) }
    }
}
