import Foundation
import SubcFed

/// The calls behind the creature panel's model picker: routing's
/// `route.head_choices`, and prefrontal's `runner_head.set_model` with its
/// read-back through `agent.details`.
///
/// Both requests have closed bodies (`FedManagementClient.identityFreeOperations`)
/// and both replies are decoded as served
/// (`FedManagementClient.verbatimReplyOperations`), as their published samples
/// spell them: routing's `route-head-choices-vectors-v1.4` and prefrontal's
/// `runner-head-set-model-vectors-v1.4`.
enum HeadModelWire {
    /// `route.head_choices` for the head's runner, narrowed to the harness
    /// the head runs in when prefrontal names one.
    static func choicesParams(runnerModule: String, harness: String?) -> [String: any Sendable] {
        var params: [String: any Sendable] = ["runner_module": runnerModule]
        if let harness, !harness.isEmpty { params["harness"] = harness }
        return params
    }

    /// `runner_head.set_model`: the agent and the model, with the level and
    /// speed only when the pick names them.
    static func setModelParams(agentID: String, pick: HeadModelPick) -> [String: any Sendable] {
        var model: [String: any Sendable] = ["provider": pick.provider, "model": pick.model]
        if let variant = pick.variant { model["variant"] = variant }
        if let tier = pick.serviceTier { model["service_tier"] = tier }
        return ["agent_id": agentID, "model": model]
    }

    /// `agent.details` for the panel: the head's model and the pending plan
    /// change, which prefrontal puts on the first page of every read.
    static func detailsParams(agentID: String) -> [String: any Sendable] {
        ["agentId": agentID]
    }

    static func setModelReply(_ data: Data) throws -> SetModelReply {
        try JSONDecoder().decode(SetModelReply.self, from: data)
    }
}

/// Prefrontal's answer to `runner_head.set_model`.
struct SetModelReply: Decodable, Equatable, Sendable {
    let agentID: String
    /// False when the head already ran this model: nothing changed.
    let changed: Bool
    let model: RunnerHeadModel
    /// How the runner takes the change; null when nothing changed.
    let refresh: Refresh?

    struct Refresh: Decodable, Equatable, Sendable {
        let generation: Int
        /// `accepted`, or another outcome prefrontal may add. Open.
        let outcome: String
        /// `immediately`, or another policy prefrontal may add. Open.
        let policy: String
        let appliesFromNextRun: Bool

        private enum CodingKeys: String, CodingKey {
            case generation, outcome, policy, appliesFromNextRun = "applies_from_next_run"
        }
    }

    private enum CodingKeys: String, CodingKey {
        case agentID = "agent_id", changed, model, refresh
    }
}

/// What the panel says when a model change didn't go through, in plain
/// words: never a raw code or the computer's own text.
enum HeadModelFailure {
    /// The computer refused the change, by its code and, for a refused
    /// parameter, the reason prefrontal gives in its detail.
    static func refusalSentence(code: String, reason: String? = nil, computer: String = HiringWords.unnamedComputer) -> String {
        switch code {
        case "operator_required":
            return "Only the person who runs \(computer) can change a Fonso's model."
        case "runner_head_not_runner_head":
            return "This Fonso can't switch models from the phone."
        case "runner_head_head_selection_unadvertised", "runner_head_session_change_unadvertised":
            return "This Fonso's runner can't switch models yet."
        case "runner_head_scope_mismatch":
            return "This Fonso moved to a new session, so the model wasn't changed. Open the list again."
        case "invalid_params" where reason == "unsupported_tier":
            return "That speed isn't available for this model, so the Fonso keeps its current one."
        case "invalid_params" where reason == "unsupported_model":
            return "This Fonso can't run that model, so it keeps its current one."
        default:
            return "The computer didn't change the model."
        }
    }

    /// The sentence for `error`: a refusal by its code, a call that never left
    /// the phone, or one whose fate is unknown.
    static func sentence(for error: any Error, computer: String = HiringWords.unnamedComputer) -> String {
        if let code = error.managementCode {
            return refusalSentence(code: code, reason: detailReason(error), computer: computer)
        }
        if error.provedNotSent {
            return notSent
        }
        return "The connection dropped, so it's not known whether the model changed."
    }

    /// The change provably never reached the computer.
    static let notSent = "The phone couldn't reach the computer, so the model wasn't changed."
    /// The lost change's outcome is final and the head runs another model.
    static let notChanged = "The model wasn't changed. Pick it again to retry."
    /// The lost change hasn't settled yet and the head doesn't run it yet.
    static let notKnownYet = "It's not known yet whether the model changed. Open the panel again to check."

    /// The `reason` prefrontal puts in a refusal's detail, such as `unsupported_model`.
    static func detailReason(_ error: any Error) -> String? {
        guard case let .object(detail)? = error.managementDetail,
              case let .string(reason)? = detail["reason"] else { return nil }
        return reason
    }

    /// Shown while a change whose reply was lost is looked up.
    static let checking = "Checking whether the model changed\u{2026}"
}
