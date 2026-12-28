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
    ///
    /// `model_from` and `model_basis` only go to a computer that offers the costs. An older one refuses members it doesn't know.
    static func setModelParams(agentID: String, change: ModelChange.Sent) -> [String: any Sendable] {
        var params = costsParams(agentID: agentID, pick: change.pick)
        if let from = change.from { params["model_from"] = from }
        if let basis = change.basis { params["model_basis"] = basis }
        return params
    }

    /// `runner_head.model_change_costs`: the change as it would be sent, without a moment.
    static func costsParams(agentID: String, pick: HeadModelPick) -> [String: any Sendable] {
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
