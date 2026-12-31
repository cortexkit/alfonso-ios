import Foundation
import SubcChatAskSupport

/// One `flow.overview` reply: the flows a computer's basal module holds, as
/// they stood at `asOfMs`, ordered by flow id.
///
/// basal replies in snake_case, and the reply reaches the decoder exactly as
/// served (`FedManagementClient.verbatimReplyOperations`), so the keys below
/// are basal's own.
struct FlowOverview: Decodable, Equatable, Sendable {
    let asOfMs: Int64
    private(set) var flows: [FlowSummary]
    /// Present only on a read for one agent, and only when basal couldn't
    /// read which workspace the agent belongs to; `"unavailable"` is the one
    /// value basal sends.
    let workspaceMembership: String?
    let removedCount: Int?
    let removedNextCursor: String?
    /// The rows that this build can't read, by id. They are left out of `flows`.
    private(set) var unreadableIDs: Set<String> = []
    /// Those whose id can't be read either.
    private(set) var unreadableWithoutID = 0

    var unreadable: Int { unreadableIDs.count + unreadableWithoutID }

    init(asOfMs: Int64 = 0, flows: [FlowSummary], workspaceMembership: String? = nil,
         removedCount: Int? = nil, removedNextCursor: String? = nil) {
        self.asOfMs = asOfMs
        self.flows = flows
        self.workspaceMembership = workspaceMembership
        self.removedCount = removedCount
        self.removedNextCursor = removedNextCursor
    }

    /// basal couldn't tell which workspace the agent is in, so flows that
    /// reach it only through its workspace are missing from `flows`. The page
    /// must say so rather than show the shorter list as complete.
    var membershipUnavailable: Bool { workspaceMembership == "unavailable" }

    func mapRows(_ change: (FlowSummary) -> FlowSummary) -> FlowOverview {
        var overview = self
        overview.flows = flows.map(change)
        return overview
    }

    /// A row that can't be read costs only itself.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        asOfMs = try container.decode(Int64.self, forKey: .asOfMs)
        workspaceMembership = try container.decodeIfPresent(String.self, forKey: .workspaceMembership)
        removedCount = try container.decodeIfPresent(Int.self, forKey: .removedCount)
        removedNextCursor = try container.decodeIfPresent(String.self, forKey: .removedNextCursor)
        flows = []
        for row in try container.decode([Row].self, forKey: .flows) {
            switch row {
            case let .read(flow): flows.append(flow)
            case let .unreadable(id?): unreadableIDs.insert(id)
            case .unreadable(nil): unreadableWithoutID += 1
            }
        }
    }

    private enum Row: Decodable {
        case read(FlowSummary)
        case unreadable(id: String?)

        private struct ID: Decodable {
            let flowID: String
            enum CodingKeys: String, CodingKey { case flowID = "flow_id" }
        }

        init(from decoder: any Decoder) throws {
            do { self = .read(try FlowSummary(from: decoder)) }
            catch { self = .unreadable(id: try? ID(from: decoder).flowID) }
        }
    }

    /// This list with the rows of `changed` in the place of those with their
    /// ids, and without the `gone` ones, in basal's order.
    func applying(_ changed: FlowOverview, gone: [String]) -> FlowOverview {
        let replaced = Set(gone).union(changed.flows.map(\.flowId)).union(changed.unreadableIDs)
        var next = FlowOverview(
            asOfMs: changed.asOfMs, flows: flows.filter { !replaced.contains($0.flowId) } + changed.flows,
            workspaceMembership: workspaceMembership, removedCount: changed.removedCount,
            removedNextCursor: changed.removedNextCursor)
        next.flows.sort { $0.flowId < $1.flowId }
        next.unreadableIDs = unreadableIDs.subtracting(replaced).union(changed.unreadableIDs)
        next.unreadableWithoutID = unreadableWithoutID + changed.unreadableWithoutID
        return next
    }

    private enum CodingKeys: String, CodingKey {
        case asOfMs = "as_of_ms", flows, workspaceMembership = "workspace_membership"
        case removedCount = "removed_count", removedNextCursor = "removed_next_cursor"
    }
}

/// One flow, as both `flow.overview` and `flow.details` describe it.
///
/// States, audience kinds, disable actors and run outcomes decode as plain
/// strings, so a value a newer basal adds shows as itself rather than
/// failing the row or the list.
struct FlowSummary: Decodable, Equatable, Sendable, Identifiable {
    let flowId: String
    /// The approved title, else the newest pending request's, else the flow
    /// id; basal always sends one.
    let title: String
    /// Null for a flow with no stored manifest.
    let purpose: String?
    /// The serving version for an approved copy; an initial install can have a display version without approval.
    let version: Int?
    let updatePending: FlowPendingUpdate?
    /// Only true for an overview row that has no stored copy to open or uninstall.
    let projected: Bool?
    let waitingOn: String?
    let connectNeeded: [FlowKeyNeed]?
    let installDeclineReason: String?
    /// The agent id of the agent that wrote this version, or null for one the
    /// person or an unverified local caller installed.
    let owner: String?
    /// Which agents the flow serves; null when its manifest names none.
    let audience: FlowAudience?
    /// `FlowState`'s values, or one this build doesn't know.
    var state: String
    /// The recorded disable, which can stand beside `removed`.
    var disabled: FlowDisable?
    /// Why the flow waits or needs the person, only to say it. A disable has its own.
    var causes: Trouble.Causes?
    /// Why a removed flow ended although nobody removed it, in basal's English words. Only such a flow has it, with ``causes`` beside it.
    var overReason: String?
    /// What a review after a restore holds back, for the shared rules to read (`AutomationReviews`). Nil for every other flow.
    var restore: Data?
    /// What the computer lets an app offer for this flow, without the words
    /// this build doesn't know. Null when the member is missing, as an older
    /// basal sends it.
    var allowedActions: Set<FlowAction>?
    let installHold: FlowInstallHold?
    /// One plain line, such as `every 5 minutes` or `on plexus
    /// pull_request_review`; null for a flow with no stored manifest.
    let trigger: String?
    let when: FlowTrigger?
    /// What the author says ends the flow, independent of how often the trigger fires.
    let ends: String?
    /// The latest finished run, by finish time.
    let lastRun: FlowLastRun?
    /// Only on template instances: the template's name and when the instance
    /// expires.
    let template: String?
    let expiresAtMs: Int64?
    let icon: String?
    let name: FlowName?
    let persona: FlowPersona?
    let params: [String: JSONValue]?
    let madeBy: FlowMaker?
    /// Who keeps this copy in place: a persona (`kind: "persona"` with its
    /// `persona_id` and title) or a module (`kind: "module"` with its id).
    /// Absent for an Alfonso's own copy. The kind decodes as a plain string,
    /// so a value a newer basal adds still hides Uninstall rather than
    /// failing the row or the list.
    let managedBy: FlowManagedBy?
    /// Which automations it belongs to, under every package name that one kind has had. An older computer doesn't say it, and
    /// then the persona's package or the template stands in (`AutomationFacts`).
    let kind: FlowKind?
    /// Its purpose in one short line, in its author's words.
    let summary: String?
    /// When it runs next. Missing for one that waits for an event.
    let nextRunAtMs: Int64?

    var id: String { flowId }

    var keyNeeds: [FlowKeyNeed] {
        guard state != FlowState.removed else { return [] }
        if waitingOn == "keys" { return connectNeeded ?? [] }
        if installDeclineReason == nil, updatePending?.waitingOn == "keys" { return updatePending?.connectNeeded ?? [] }
        return []
    }

    var opensDetails: Bool { projected != true || !keyNeeds.isEmpty }

    init(flowId: String, title: String? = nil, purpose: String? = nil, version: Int? = 1,
         owner: String? = nil, audience: FlowAudience? = nil, state: String = FlowState.enabled,
         disabled: FlowDisable? = nil, trigger: String? = nil, lastRun: FlowLastRun? = nil,
         template: String? = nil, expiresAtMs: Int64? = nil, installHold: FlowInstallHold? = nil,
         icon: String? = nil, name: FlowName? = nil, persona: FlowPersona? = nil,
         params: [String: JSONValue]? = nil, madeBy: FlowMaker? = nil, managedBy: FlowManagedBy? = nil,
         updatePending: FlowPendingUpdate? = nil, when: FlowTrigger? = nil, ends: String? = nil,
          projected: Bool? = nil, waitingOn: String? = nil, installDeclineReason: String? = nil,
          connectNeeded: [FlowKeyNeed]? = nil, allowedActions: Set<FlowAction>? = nil, causes: Trouble.Causes? = nil,
          overReason: String? = nil, restore: Data? = nil, kind: FlowKind? = nil, summary: String? = nil, nextRunAtMs: Int64? = nil) {
        self.flowId = flowId
        self.title = title ?? flowId
        self.purpose = purpose
        self.version = version
        self.updatePending = updatePending
        self.projected = projected
        self.waitingOn = waitingOn
        self.connectNeeded = connectNeeded
        self.installDeclineReason = installDeclineReason
        self.owner = owner
        self.audience = audience
        self.state = state
        self.disabled = disabled
        self.causes = causes
        self.overReason = overReason
        self.restore = restore
        self.installHold = installHold
        self.trigger = trigger
        self.when = when
        self.ends = ends
        self.lastRun = lastRun
        self.template = template
        self.expiresAtMs = expiresAtMs
        self.icon = icon
        self.name = name
        self.persona = persona
        self.params = params
        self.madeBy = madeBy
        self.managedBy = managedBy
        self.allowedActions = allowedActions
        self.kind = kind
        self.summary = summary
        self.nextRunAtMs = nextRunAtMs
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        flowId = try container.decode(String.self, forKey: .flowId)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? flowId
        purpose = try container.decodeIfPresent(String.self, forKey: .purpose)
        version = try container.decodeIfPresent(Int.self, forKey: .version)
        // An unfamiliar update format must not make the serving copy unreadable.
        updatePending = try? container.decodeIfPresent(FlowPendingUpdate.self, forKey: .updatePending)
        projected = try container.decodeIfPresent(Bool.self, forKey: .projected)
        waitingOn = try container.decodeIfPresent(String.self, forKey: .waitingOn)
        connectNeeded = try container.decodeIfPresent([FlowKeyNeed].self, forKey: .connectNeeded)
        installDeclineReason = try container.decodeIfPresent(String.self, forKey: .installDeclineReason)
        owner = try container.decodeIfPresent(String.self, forKey: .owner)
        audience = try container.decodeIfPresent(FlowAudience.self, forKey: .audience)
        state = try container.decode(String.self, forKey: .state)
        disabled = try container.decodeIfPresent(FlowDisable.self, forKey: .disabled)
        causes = try? container.decodeIfPresent(Trouble.Causes.self, forKey: .causes)
        overReason = try? container.decodeIfPresent(String.self, forKey: .overReason)
        restore = try? container.decodeIfPresent(KeptJSON.self, forKey: .restore)?.data()
        installHold = try container.decodeIfPresent(FlowInstallHold.self, forKey: .installHold)
        trigger = try container.decodeIfPresent(String.self, forKey: .trigger)
        // A new trigger format must not hide an installed flow or its controls.
        when = try? container.decodeIfPresent(FlowTrigger.self, forKey: .when)
        ends = try? container.decodeIfPresent(String.self, forKey: .ends)
        lastRun = try container.decodeIfPresent(FlowLastRun.self, forKey: .lastRun)
        template = try container.decodeIfPresent(String.self, forKey: .template)
        expiresAtMs = try container.decodeIfPresent(Int64.self, forKey: .expiresAtMs)
        icon = try container.decodeIfPresent(String.self, forKey: .icon)
        name = try container.decodeIfPresent(FlowName.self, forKey: .name)
        persona = try container.decodeIfPresent(FlowPersona.self, forKey: .persona)
        params = try container.decodeIfPresent([String: JSONValue].self, forKey: .params)
        madeBy = try container.decodeIfPresent(FlowMaker.self, forKey: .madeBy)
        managedBy = try container.decodeIfPresent(FlowManagedBy.self, forKey: .managedBy)
        // These three only arrange and word the row, so a value that this version can't read must not hide the automation.
        kind = try? container.decodeIfPresent(FlowKind.self, forKey: .kind)
        summary = try? container.decodeIfPresent(String.self, forKey: .summary)
        nextRunAtMs = try? container.decodeIfPresent(Int64.self, forKey: .nextRunAtMs)
        // A list that can't be read offers nothing, rather than what an older basal would allow.
        allowedActions = container.contains(.allowedActions)
            ? Set(((try? container.decode([JSONValue].self, forKey: .allowedActions)) ?? []).compactMap {
                if case let .string(word) = $0 { FlowAction(rawValue: word) } else { nil }
            }) : nil
    }

    private enum CodingKeys: String, CodingKey {
        case flowId = "flow_id", title, purpose, version, owner, audience, state, disabled, causes, restore, trigger
        case when, ends
        case updatePending = "update_pending"
        case projected, waitingOn = "waiting_on", installDeclineReason = "install_decline_reason"
        case connectNeeded = "connect_needed"
        case lastRun = "last_run", template, expiresAtMs = "expires_at_ms"
        case overReason = "over_reason", installHold = "install_hold", allowedActions = "allowed_actions"
        case icon, name, persona, params, madeBy = "made_by", managedBy = "managed_by"
        case kind, summary, nextRunAtMs = "next_run_at_ms"
    }
}

/// What automations of one kind have in common: the id of their package or template, and the words of the version that the
/// computer has installed.
struct FlowKind: Decodable, Equatable, Sendable {
    let id: String
    var title: String? = nil
    var summary: String? = nil
}

struct FlowTrigger: Decodable, Equatable, Sendable {
    struct Schedule: Decodable, Equatable, Sendable {
        let cron: String?
        let tz: String?
        let interval: String?
        let at: String?
    }

    struct Event: Decodable, Equatable, Sendable {
        let module: String
        let name: String
    }

    let schedule: Schedule?
    let events: [Event]?
    let repeats: Bool

    /// A time and an event can both start the same flow. Only a lone time is one-shot.
    var singleTime: String? {
        guard !repeats, events?.isEmpty != false, let schedule, schedule.cron == nil,
              schedule.interval == nil, let time = schedule.at, !time.isEmpty else { return nil }
        return time
    }
}

struct FlowPendingUpdate: Decodable, Equatable, Sendable {
    let version: Int
    let cardID: String?
    let code: String?
    let waitingOn: String?
    let connectNeeded: [FlowKeyNeed]?

    init(version: Int, cardID: String?, code: String?, waitingOn: String? = nil, connectNeeded: [FlowKeyNeed]? = nil) {
        self.version = version
        self.cardID = cardID
        self.code = code
        self.waitingOn = waitingOn
        self.connectNeeded = connectNeeded
    }

    private enum CodingKeys: String, CodingKey {
        case version, cardID = "card_id", code, waitingOn = "waiting_on", connectNeeded = "connect_needed"
    }
}

struct FlowKeyNeed: Decodable, Equatable, Sendable {
    struct Install: Decodable, Equatable, Sendable {
        let id: String
        let version: Int
        let codeHash: String

        private enum CodingKeys: String, CodingKey {
            case id = "flow_install_id", version = "flow_version", codeHash = "flow_code_hash"
        }
    }

    let install: Install
    let connectRef: String
    let provider: String
    let name: String
    let expiresAtMs: Int64?
    let vault: String?

    private enum CodingKeys: String, CodingKey {
        case install, connectRef = "connect_ref", provider, name, expiresAtMs = "expires_at_ms", vault
    }

    func isUnexpired(at now: Int64) -> Bool { expiresAtMs.map { now < $0 } ?? true }
}

extension FlowKeyNeed {
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        install = try container.decode(Install.self, forKey: .install)
        connectRef = try container.decode(String.self, forKey: .connectRef)
        provider = try container.decode(String.self, forKey: .provider)
        name = try container.decode(String.self, forKey: .name)
        expiresAtMs = try container.decodeIfPresent(Int64.self, forKey: .expiresAtMs)
        // A malformed vault cannot authorize a save, but the need still explains why the flow is waiting.
        vault = try? container.decodeIfPresent(String.self, forKey: .vault)
    }
}

struct FlowName: Decodable, Equatable, Sendable {
    struct Part: Decodable, Equatable, Sendable {
        var text: String? = nil
        var timeMs: Int64? = nil

        private enum CodingKeys: String, CodingKey { case text, timeMs = "time_ms" }
    }

    let text: String
    let parts: [Part]?
}

struct FlowPersona: Decodable, Equatable, Sendable {
    let id: String
    let package: String
    var module: String? = nil
    var off: Bool? = nil
    var reason: String? = nil
    var sourceKind: String? = nil
    var title: String? = nil

    private enum CodingKeys: String, CodingKey { case id, package, module, off, reason, title, sourceKind = "source_kind" }
}

struct FlowMaker: Decodable, Equatable, Sendable {
    let kind: String
    var module: String? = nil
    var agentID: String? = nil

    private enum CodingKeys: String, CodingKey { case kind, module, agentID = "agent_id" }
}

/// Who keeps a flow's copy in place. A persona keeps its copy with
/// `kind: "persona"`, its `persona_id` and title; a module keeps its copy
/// with `kind: "module"` and its id. Unknown kinds decode as themselves,
/// so a newer basal still hides Uninstall for them.
struct FlowManagedBy: Decodable, Equatable, Sendable {
    let kind: String
    var personaID: String? = nil
    var title: String? = nil
    var module: String? = nil

    private enum CodingKeys: String, CodingKey { case kind, personaID = "persona_id", title, module }
}

struct FlowTemplates: Decodable, Equatable, Sendable {
    /// The ones that this app can read. Another one costs only itself.
    let templates: [FlowTemplate]

    init(from decoder: any Decoder) throws {
        struct Row: Decodable {
            let template: FlowTemplate?
            init(from decoder: any Decoder) { template = try? FlowTemplate(from: decoder) }
        }
        let rows = try decoder.container(keyedBy: CodingKeys.self).decode([Row].self, forKey: .templates)
        templates = rows.compactMap(\.template)
    }

    private enum CodingKeys: String, CodingKey { case templates }
}

struct FlowTemplate: Decodable, Equatable, Sendable, Identifiable {
    struct Makers: Decodable, Equatable, Sendable {
        var agents: Bool? = nil
        var personas: [String]? = nil
        var personaTitles: [String: String]? = nil

        private enum CodingKeys: String, CodingKey { case agents, personas, personaTitles = "persona_titles" }
    }

    /// What it asks for. Which values it takes isn't read here: the page only names it, and each kind of value writes its limits
    /// in its own way.
    struct Parameter: Decodable, Equatable, Sendable {
        let name: String
        let title: String?
    }

    let name: String
    let title: String?
    let purpose: String?
    let icon: String?
    let version: Int
    let copies: Int
    let params: [Parameter]
    let madeBy: Makers
    /// The purpose in one short line. An older computer sends none.
    var summary: String? = nil

    var id: String { name }

    private enum CodingKeys: String, CodingKey {
        case name, title, purpose, icon, version, copies, params, madeBy = "made_by", summary
    }
}

extension FlowTemplate {
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        purpose = try container.decodeIfPresent(String.self, forKey: .purpose)
        icon = try container.decodeIfPresent(String.self, forKey: .icon)
        version = try container.decode(Int.self, forKey: .version)
        copies = try container.decode(Int.self, forKey: .copies)
        params = try container.decode([Parameter].self, forKey: .params)
        madeBy = try container.decode(Makers.self, forKey: .madeBy)
        // A short line that this version can't read must not hide the template.
        summary = try? container.decodeIfPresent(String.self, forKey: .summary)
    }
}

struct FlowInstallHold: Decodable, Equatable, Sendable {
    let reason: String
    let sinceMs: Int64?

    init(reason: String, sinceMs: Int64? = nil) {
        self.reason = reason
        self.sinceMs = sinceMs
    }

    private enum CodingKeys: String, CodingKey { case reason, sinceMs = "since_ms" }
}

/// A flow's state in basal's overview, by its precedence: removed, then
/// waiting for approval (no approved version), then disabled, then needing
/// reconciliation (a run stopped on a call whose outcome can't be proven),
/// then enabled.
enum FlowState {
    static let removed = "removed"
    static let pendingApproval = "pending_approval"
    static let disabled = "disabled"
    static let needsReconcile = "needs_reconcile"
    static let enabled = "enabled"
}

/// Which agents a flow serves: `{kind:"global"}`, `{kind:"workspace", id,
/// name}` or `{kind:"agent", id}`. A workspace's name is null when basal
/// couldn't read it.
struct FlowAudience: Decodable, Equatable, Sendable {
    static let global = "global"
    static let workspace = "workspace"
    static let agent = "agent"

    let kind: String
    let id: String?
    let name: String?

    init(kind: String, id: String? = nil, name: String? = nil) {
        self.kind = kind
        self.id = id
        self.name = name
    }
}

/// Who disabled a flow: `operator`, `owner`, `auto`, `core`, or `move` for one that came with its Fonso from another computer.
struct FlowDisable: Decodable, Equatable, Sendable {
    let by: String
    /// After a move a sentence to the person, unless the flow waits for them. Otherwise a code, or a sentence for the Fonso.
    let reason: String?
    /// Why a flow that came along with a move doesn't run.
    let code: String?
    /// The same for the shared words, only to say it. An older basal sends none.
    var causes: Trouble.Causes?

    init(by: String, reason: String? = nil, code: String? = nil, causes: Trouble.Causes? = nil) {
        self.by = by
        self.reason = reason
        self.code = code
        self.causes = causes
    }
}

/// When a flow's latest finished run finished, and how it ended: basal's
/// stored run state, such as `succeeded`, `failed` or `cancelled`.
struct FlowLastRun: Decodable, Equatable, Sendable {
    let atMs: Int64
    let outcome: String

    init(atMs: Int64, outcome: String) {
        self.atMs = atMs
        self.outcome = outcome
    }

    private enum CodingKeys: String, CodingKey { case atMs = "at_ms", outcome }
}

/// One `flow.details` reply: the overview's row for the flow (removed flows
/// included), plus its manifest, its installs and its newest runs.
struct FlowDetails: Equatable, Sendable {
    /// How many runs a details read asks for. basal takes 1 through 50.
    static let runsPerRead = 20

    let flow: FlowSummary
    /// The approved manifest, or the newest installed request when nothing is
    /// approved, as JSON with its keys exactly as basal stores them. Author
    /// prose is also available separately for reading alongside the flow facts.
    let manifest: Data?
    /// Newest version first.
    let installs: [FlowInstall]
    /// Newest admission first.
    let runs: [FlowRun]

    init(flow: FlowSummary, manifest: Data? = nil, installs: [FlowInstall] = [], runs: [FlowRun] = []) {
        self.flow = flow
        self.manifest = manifest
        self.installs = installs
        self.runs = runs
    }

    /// Reads a reply as served. The manifest is arbitrary JSON, so it is kept
    /// as bytes rather than decoded into a type.
    init(reply data: Data) throws {
        struct Lists: Decodable {
            let installs: [FlowInstall]?
            let runs: [FlowRun]?
        }
        let decoder = JSONDecoder()
        flow = try decoder.decode(FlowSummary.self, from: data)
        let lists = try decoder.decode(Lists.self, from: data)
        installs = lists.installs ?? []
        runs = lists.runs ?? []
        let root = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        if let value = root?["manifest"], !(value is NSNull) {
            manifest = try JSONSerialization.data(
                withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed, .withoutEscapingSlashes])
        } else {
            manifest = nil
        }
    }

    /// The manifest laid out for reading, keys sorted.
    var manifestText: String? {
        guard let manifest,
              let value = try? JSONSerialization.jsonObject(with: manifest, options: .fragmentsAllowed),
              let text = try? JSONSerialization.data(
                  withJSONObject: value,
                  options: [.prettyPrinted, .sortedKeys, .fragmentsAllowed, .withoutEscapingSlashes])
        else { return nil }
        return String(decoding: text, as: UTF8.self)
    }

    var explanation: String? { authorText("explanation") }
    var changes: String? { authorText("changes") }

    private func authorText(_ key: String) -> String? {
        guard let manifest,
              let value = try? JSONSerialization.jsonObject(with: manifest) as? [String: Any],
              let text = value[key] as? String,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return text
    }
}

/// One installed version of a flow and how it was decided.
struct FlowInstall: Decodable, Equatable, Sendable {
    let version: Int
    /// Hex SHA-256 of the version's code.
    let codeHash: String?
    /// The author agent's id, `operator` or `local`.
    let requestedBy: String?
    let requestedAtMs: Int64?
    let approval: FlowApproval?
    /// `pending`, `approved`, `declined`, `expired`, `rejected` or `stale`.
    let state: String
    /// Present only when basal stored a decision time.
    let decidedAtMs: Int64?
    var reason: String? = nil

    private enum CodingKeys: String, CodingKey {
        case version, codeHash = "code_hash", requestedBy = "requested_by"
        case requestedAtMs = "requested_at_ms", approval, state, decidedAtMs = "decided_at_ms", reason
    }
}

/// How a version was approved: `card`, `policy` (with its rule) or
/// `unknown` when prefrontal didn't say.
struct FlowApproval: Decodable, Equatable, Sendable {
    let kind: String
    let rule: String?
}

/// One run of a flow. Values are null while the run hasn't finished or when
/// it didn't fail.
struct FlowRun: Decodable, Equatable, Sendable, Identifiable {
    let runId: String
    /// `schedule`, the event's name, or `manual`.
    let trigger: String?
    /// When basal admitted the run. This is not when its script started: a
    /// run can wait for a free slot after admission, and basal stores no start
    /// time.
    let admittedAtMs: Int64?
    let endedAtMs: Int64?
    /// basal's stored run state.
    let outcome: String?
    let errorKind: String?
    /// One plain line of at most 200 UTF-8 bytes.
    let error: String?
    /// Why the run ended as it did, only to say it.
    var causes: Trouble.Causes?

    var id: String { runId }

    init(runId: String, trigger: String? = nil, admittedAtMs: Int64? = nil, endedAtMs: Int64? = nil,
         outcome: String? = nil, errorKind: String? = nil, error: String? = nil, causes: Trouble.Causes? = nil) {
        self.runId = runId
        self.trigger = trigger
        self.admittedAtMs = admittedAtMs
        self.endedAtMs = endedAtMs
        self.outcome = outcome
        self.errorKind = errorKind
        self.error = error
        self.causes = causes
    }

    private enum CodingKeys: String, CodingKey {
        case runId = "run_id", trigger, admittedAtMs = "admitted_at_ms", endedAtMs = "ended_at_ms"
        case outcome, errorKind = "error_kind", error, causes
    }
}

/// One `flow.uninstall` reply. `changed` is false when the flow was already
/// removed, as it is for a repeat of a request whose reply was lost.
struct FlowUninstallReply: Decodable, Equatable, Sendable {
    let flowId: String
    let removed: Bool
    let changed: Bool

    private enum CodingKeys: String, CodingKey { case flowId = "flow_id", removed, changed }
}

/// The filters of one `flow.overview` read. basal combines them with AND
/// and refuses any key it doesn't document, so only the ones set are sent.
struct FlowOverviewQuery: Equatable, Sendable {
    /// A stable `agent_…` id: the flows that reach this agent.
    var agentID: String?
    /// Only flows whose audience is this workspace; global flows are not
    /// included.
    var workspaceID: String?
    /// basal leaves removed flows out unless asked.
    var includeRemoved = false
    /// Only a page of the removed flows, without the live ones.
    var onlyRemoved = false
    var removedLimit: Int?
    var removedCursor: String?

    var params: [String: any Sendable] {
        var params: [String: any Sendable] = [:]
        if let agentID { params["agent_id"] = agentID }
        if let workspaceID { params["workspace_id"] = workspaceID }
        if includeRemoved || onlyRemoved {
            params[onlyRemoved ? "only_removed" : "include_removed"] = true
            if let removedLimit { params["removed_limit"] = removedLimit }
            if let removedCursor { params["removed_cursor"] = removedCursor }
        }
        return params
    }
}

extension ManagementClient {
    func flowTemplates() async throws -> FlowTemplates {
        let data = try await call(method: FedOperation.flowTemplates.rawValue, params: [:])
        return try JSONDecoder().decode(FlowTemplates.self, from: data)
    }

    /// Reads the flows a computer's basal module holds, filtered by `query`.
    func flowOverview(_ query: FlowOverviewQuery = FlowOverviewQuery()) async throws -> FlowOverview {
        let data = try await call(method: FedOperation.flowOverview.rawValue, params: query.params)
        return try JSONDecoder().decode(FlowOverview.self, from: data)
    }

    /// Reads one flow's manifest, installs and newest `runs` runs.
    func flowDetails(flowID: String, runs: Int = FlowDetails.runsPerRead) async throws -> FlowDetails {
        let data = try await call(
            method: FedOperation.flowDetails.rawValue, params: ["flow_id": flowID, "runs": runs])
        return try FlowDetails(reply: data)
    }

    /// Uninstalls one flow. basal keeps its history, and a repeat answers
    /// `changed: false`, so sending again after a lost reply is safe.
    func uninstallFlow(flowID: String) async throws -> FlowUninstallReply {
        let data = try await call(method: FedOperation.flowUninstall.rawValue, params: ["flow_id": flowID])
        return try JSONDecoder().decode(FlowUninstallReply.self, from: data)
    }
}
