import Foundation

/// One project attached to an agent by the fleet census.
struct AgentFleetProject: Codable, Equatable, Sendable {
    /// Stable project identity. A canonical root is display metadata, not identity.
    let id: String
    let name: String?
    let canonicalRoot: String?
    var roots: [String]? = nil
    var repository: ProjectInformation.Repository? = nil

    var information: ProjectInformation {
        ProjectInformation(id: id, name: name, roots: roots, repository: repository)
    }

    /// Preserve identity-only metadata only when both sources name the same project.
    func merging(core: AgentFleetProject?) -> AgentFleetProject {
        guard let core else { return self }
        guard id == core.id else { return core }
        return AgentFleetProject(
            id: id, name: core.name ?? name, canonicalRoot: core.canonicalRoot ?? canonicalRoot,
            roots: core.roots ?? roots, repository: core.repository ?? repository)
    }
}

/// One workspace attached to an agent by the fleet census.
struct AgentFleetWorkspace: Codable, Equatable, Sendable {
    let id: String
    let name: String?
}

/// A named reporting link in the verbatim fleet and details replies.
struct AgentReportingLink: Codable, Equatable, Sendable {
    let agentId: String
    let name: String

    private enum CodingKeys: String, CodingKey {
        case agentId = "agent_id"
        case name
    }
}

/// The agent's current location when the producer can establish one.
struct AgentFleetResidence: Codable, Equatable, Sendable {
    let harness: String
    /// Kept verbatim so a producer-added state cannot make the fleet undecodable.
    let state: String
    /// Absent when the producer knows the agent's harness and state but no host
    /// session. The residence object itself still means running, even sleeping.
    let session: String?
}

/// The latest board projection when the agent has posted one.
struct AgentFleetBoard: Codable, Equatable, Sendable {
    let statusText: String?
    let statusState: String?
    let updatedAtMs: Int64?
    var lanes: [Lane]? = nil
    var truncated: Bool? = nil

    struct Lane: Codable, Equatable, Sendable {
        let laneId: String
        let title: String
        let active: Int
        let blocked: Int
        let done: Int
        let onUser: Int
        let pending: Int
    }
}

/// Counts of delegated work, absent on older prefrontal instances.
struct AgentFleetWork: Codable, Equatable, Sendable {
    let masons: Int?
    let sidekicks: Int?
    let consults: Int?
    let campaigns: Int?
}

struct AgentFleetRelease: Codable, Equatable, Sendable {
    let atMs: Int64
    let reason: String

    var hasMoved: Bool { ["held_elsewhere", "moved"].contains(reason) }
}

/// A turn that stands still and goes on by itself, for example when the usage limit of the Fonso's account is over.
struct AgentFleetPause: Codable, Equatable, Sendable {
    /// Kept as the wire's word, because more reasons follow.
    let reason: String?
    /// When the chat's program looks again. That's no promise that it goes on then.
    let nextMs: Int64?

    private enum CodingKeys: String, CodingKey { case reason, nextMs = "next_ms" }

    /// The next try, for a reason whose time means that. Nobody knows what the time of a newer reason stands for. The shared rule is
    /// `transcript::FonsoPaused` in alfonso-rules.
    var nextTryMs: Int64? { ["account_limit", "spend_limit"].contains(reason) ? nextMs : nil }

    /// Only that it's paused counts. A member that can't be read is left out.
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        reason = try? values.decodeIfPresent(String.self, forKey: .reason)
        nextMs = try? values.decodeIfPresent(Int64.self, forKey: .nextMs)
    }
}

/// A runner head's plan change that waits to apply, as prefrontal reports it
/// on the fleet row (`plan`). Absent while no plan change waits, and absent
/// for a waiting model change alone, which applies with the next message.
/// A watch patch sends `plan: null` once the plan applies.
struct AgentFleetPlan: Codable, Equatable, Sendable {
    /// The gap between accepted and applied generations, not an edit count.
    let pending: Int
    /// True when only details the model never reads changed, such as the
    /// cache policy.
    let internalOnly: Bool?
    let modelChange: Bool?
    /// When it applies: "rebuild", or "next_run" once Apply now sent it.
    /// Kept as the wire's word, so a word added later doesn't drop the plan.
    let applies: String?
    let sinceMs: Int64?
    var pendingGeneration: Int? = nil
    var applyMode: String? = nil

    private enum CodingKeys: String, CodingKey {
        case pending, applies
        case internalOnly = "internal_only"
        case modelChange = "model_change"
        case sinceMs = "since_ms"
        case pendingGeneration = "pending_generation"
        case applyMode = "apply_mode"
    }
}

/// The part of a chat start status meant for the person, not its diagnostic fields.
struct AgentChatStartStatus: Codable, Equatable, Sendable {
    enum State: String, Codable, Sendable { case waiting, failed }

    let state: State
    let text: String
    /// Why, when the computer has a word for it. Nil in what an older one sent.
    let code: String?
    /// The same for the shared words. Nil in what an older one sent.
    let causes: Trouble.Causes?
    /// Why a Fonso that has a chat takes no messages: its computer was replaced, or its data restored, and something is still open.
    /// Nil when it's about a chat's first start. `code` can't tell the two apart, because both know a folder that isn't approved.
    let admissionReason: String?
    /// The chat was brought over from another program, and its program here can't use the chat's model. Another one can start it.
    let needsAnotherModel: ImportedChat?

    /// The chat can't start before the person allows a module that it needs. In every other wait it starts by itself.
    var waitsForAPermission: Bool { admissionReason == nil && state == .waiting && ["waiting_for_permission", "not_allowed"].contains(code) }

    private enum CodingKeys: String, CodingKey { case state, text, code, causes, importedChat = "import" }

    private struct Cause: Decodable {
        struct Values: Decodable { let reason: String? }
        let code: String
        let values: Values?
    }

    func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(state, forKey: .state)
        try fields.encode(text, forKey: .text)
        try fields.encodeIfPresent(code, forKey: .code)
        try fields.encodeIfPresent(causes, forKey: .causes)
        try fields.encodeIfPresent(needsAnotherModel, forKey: .importedChat)
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        // A state that this app doesn't know has a reason to read, too, and reads like a wait.
        state = State(rawValue: try fields.decode(String.self, forKey: .state)) ?? .waiting
        let raw = try fields.decode(String.self, forKey: .text)
        guard let cleaned = PushPayloadReader.displayText(raw, limit: 500) else {
            throw DecodingError.dataCorruptedError(forKey: .text, in: fields,
                                                   debugDescription: "No displayable chat start text")
        }
        text = cleaned
        code = try? fields.decode(String.self, forKey: .code)
        causes = try? fields.decode(Trouble.Causes.self, forKey: .causes)
        let reasons = (try? fields.decode([Cause].self, forKey: .causes)) ?? []
        admissionReason = reasons.first { $0.code == "fonso_admission_wait" }.map { $0.values?.reason ?? "" }
        needsAnotherModel = state == .failed && reasons.contains { $0.code == "import_model_not_usable" }
            ? try? fields.decode(ImportedChat.self, forKey: .importedChat) : nil
    }
}

/// The last reply of a Fonso's chat ended in an error. The computer drops it
/// with the next reply that ends well. Why it failed, in the provider's words,
/// is only for the chat, so it isn't read here.
struct AgentTurnFailure: Codable, Equatable, Sendable {
    let atMs: Int64

    private enum CodingKeys: String, CodingKey { case atMs = "at_ms" }
}

/// Rows follow Entorhinal's identity order, with prefrontal's residence merged in by
/// agentId. residenceIsKnown is tracked separately from the nullable residence:
/// no prefrontal row means unknown to prefrontal, while a prefrontal row with null residence means
/// known to be stopped. The UI must not collapse the two.
struct AgentFleetRow: Codable, Equatable, Identifiable, Sendable {
    let agentId: String
    let displayName: String?
    let tag: String?
    /// Kept verbatim so a producer-added role cannot remove this row from the list.
    let role: String?
    /// The fingerprint identifies immutable genome bytes fetched separately in batches.
    let avatar: AgentAvatar?
    let project: AgentFleetProject?
    let workspace: AgentFleetWorkspace?
    let seat: String?
    let reportsTo: AgentReportingLink?
    let supervisorAgentId: String?
    let residence: AgentFleetResidence?
    let residenceIsKnown: Bool
    let releasedHere: AgentFleetRelease?
    let chatStartStatus: AgentChatStartStatus?
    /// Nil also once the person has opened the chat (`FailedTurnsSeen`).
    var lastTurnFailure: AgentTurnFailure?
    let harnessMove: HarnessMoveSummary?
    let board: AgentFleetBoard?
    /// Nil means the count could not be computed; zero means it was computed empty.
    let pendingAskCount: Int?
    let latestActivityMs: Int64?
    /// Whether the agent's head is in a turn (`AgentFleetCoreRow.activity`).
    let activity: String?
    /// When that activity began (`AgentFleetCoreRow.activityAtMs`).
    let activityAtMs: Int64?
    let paused: AgentFleetPause?
    var quietLayers: [AgentQuietLayer]
    let work: AgentFleetWork?
    let unavailableGroups: [String]
    /// The runner head's waiting plan (`AgentFleetCoreRow.plan`).
    let plan: AgentFleetPlan?
    /// User-authored labels, empty when unlabelled.
    let labels: [String]
    /// Its open move to another computer, from the answer of the computer it leaves. Not kept on disk: it can be over by the next start.
    var computerMove: AgentComputerMove?

    var id: String { agentId }
    /// `activity`, where a turn that stands still isn't work.
    var activityNow: String? { paused == nil ? activity : "paused" }
    var isMoving: Bool { harnessMove != nil || computerMove != nil }
    /// A Fonso that is working again says that instead.
    var saysStoppedByError: Bool { lastTurnFailure != nil && state == .running && activity != "busy" && paused == nil }
    var projectInformation: ProjectInformation? { project?.information }

    enum State: String { case running, notRunning = "not_running", unknown }
    var state: State {
        residence != nil ? .running : (residenceIsKnown ? .notRunning : .unknown)
    }

    init(identity: AgentFleetIdentityRow, core: AgentFleetCoreRow?) {
        agentId = identity.agentId
        displayName = identity.displayName
        tag = identity.tag
        role = identity.role
        avatar = identity.avatar
        project = identity.project.map { $0.merging(core: core?.project) } ?? core?.project
        if let current = core?.workspace {
            workspace = .init(id: current.id, name: current.name ?? (identity.workspace?.id == current.id ? identity.workspace?.name : nil))
        } else {
            workspace = identity.workspace
        }
        seat = core?.seat
        reportsTo = core?.reportsTo
        supervisorAgentId = core?.supervisorAgentId
        labels = identity.labels
        residence = core?.residence
        residenceIsKnown = core != nil
        releasedHere = core?.releasedHere
        chatStartStatus = core?.chatStartStatus
        lastTurnFailure = core?.lastTurnFailure
        harnessMove = core?.harnessMove
        board = core?.board
        pendingAskCount = core?.pendingAskCount
        latestActivityMs = core?.latestActivityMs
        activity = core?.activity
        activityAtMs = core?.activityAtMs
        paused = core?.paused
        quietLayers = core?.quietLayers ?? []
        work = core?.work
        unavailableGroups = core?.unavailableGroups ?? []
        plan = core?.plan
    }

    private enum CodingKeys: String, CodingKey {
        case agentId
        case displayName
        case tag
        case role
        case avatar
        case project
        case workspace
        case seat, supervisorAgentId
        case reportsTo = "reports_to"
        case residence
        case releasedHere
        case chatStartStatus = "status"
        case lastTurnFailure = "last_turn_failed"
        case harnessMove = "switch"
        case quietLayers = "dnd_layers"
        case board
        case pendingAskCount
        case latestActivityMs
        case activity
        case activityAtMs
        case paused
        case work
        case unavailableGroups
        case plan
        case labels
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        agentId = try container.decode(String.self, forKey: .agentId)
        // Rows read back from the on-disk cache tolerate an unreadable optional
        // display field, since an older cache must not blank the fleet. Live
        // replies are validated by the strict decoders before anything is saved.
        displayName = Self.lenient(String.self, .displayName, in: container)
        tag = Self.lenient(String.self, .tag, in: container)
        role = Self.lenient(String.self, .role, in: container)
        avatar = Self.lenient(AgentAvatar.self, .avatar, in: container)
        project = Self.lenient(AgentFleetProject.self, .project, in: container)
        workspace = Self.lenient(AgentFleetWorkspace.self, .workspace, in: container)
        seat = Self.lenient(String.self, .seat, in: container)
        reportsTo = Self.lenient(AgentReportingLink.self, .reportsTo, in: container)
        supervisorAgentId = Self.lenient(String.self, .supervisorAgentId, in: container)
        residence = Self.lenient(AgentFleetResidence.self, .residence, in: container)
        residenceIsKnown = container.contains(.residence)
        releasedHere = Self.lenient(AgentFleetRelease.self, .releasedHere, in: container)
        chatStartStatus = Self.lenient(AgentChatStartStatus.self, .chatStartStatus, in: container)
        lastTurnFailure = Self.lenient(AgentTurnFailure.self, .lastTurnFailure, in: container)
        harnessMove = Self.lenient(HarnessMoveSummary.self, .harnessMove, in: container)
        board = Self.lenient(AgentFleetBoard.self, .board, in: container)
        pendingAskCount = Self.lenient(Int.self, .pendingAskCount, in: container)
        latestActivityMs = Self.lenient(Int64.self, .latestActivityMs, in: container)
        activity = Self.lenient(String.self, .activity, in: container)
        activityAtMs = Self.lenient(Int64.self, .activityAtMs, in: container)
        paused = Self.lenient(AgentFleetPause.self, .paused, in: container)
        quietLayers = Self.lenient([AgentQuietLayer].self, .quietLayers, in: container) ?? []
        work = Self.lenient(AgentFleetWork.self, .work, in: container)
        unavailableGroups = Self.lenient([String].self, .unavailableGroups, in: container) ?? []
        plan = Self.lenient(AgentFleetPlan.self, .plan, in: container)
        labels = Self.lenient([String].self, .labels, in: container) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(agentId, forKey: .agentId)
        try container.encodeIfPresent(displayName, forKey: .displayName)
        try container.encodeIfPresent(tag, forKey: .tag)
        try container.encodeIfPresent(role, forKey: .role)
        try container.encodeIfPresent(avatar, forKey: .avatar)
        try container.encodeIfPresent(project, forKey: .project)
        try container.encodeIfPresent(workspace, forKey: .workspace)
        try container.encodeIfPresent(seat, forKey: .seat)
        try container.encodeIfPresent(reportsTo, forKey: .reportsTo)
        try container.encodeIfPresent(supervisorAgentId, forKey: .supervisorAgentId)
        try container.encode(labels, forKey: .labels)
        if residenceIsKnown { try container.encode(residence, forKey: .residence) }
        try container.encodeIfPresent(releasedHere, forKey: .releasedHere)
        try container.encodeIfPresent(chatStartStatus, forKey: .chatStartStatus)
        try container.encodeIfPresent(lastTurnFailure, forKey: .lastTurnFailure)
        try container.encodeIfPresent(harnessMove, forKey: .harnessMove)
        try container.encodeIfPresent(board, forKey: .board)
        try container.encodeIfPresent(pendingAskCount, forKey: .pendingAskCount)
        try container.encodeIfPresent(latestActivityMs, forKey: .latestActivityMs)
        try container.encodeIfPresent(activity, forKey: .activity)
        try container.encodeIfPresent(activityAtMs, forKey: .activityAtMs)
        try container.encodeIfPresent(paused, forKey: .paused)
        if !quietLayers.isEmpty { try container.encode(quietLayers, forKey: .quietLayers) }
        try container.encodeIfPresent(work, forKey: .work)
        if !unavailableGroups.isEmpty { try container.encode(unavailableGroups, forKey: .unavailableGroups) }
        try container.encodeIfPresent(plan, forKey: .plan)
    }

    private static func lenient<Value: Decodable>(
        _ type: Value.Type, _ key: CodingKeys,
        in container: KeyedDecodingContainer<CodingKeys>
    ) -> Value? {
        (try? container.decodeIfPresent(type, forKey: key)) ?? nil
    }
}
