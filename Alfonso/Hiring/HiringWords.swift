enum HiringWords {
    static let formUnavailable = "The hire form couldn't open. Try again."
    static let folderSetup = "Set this workspace's folder on its computer first."
    static let unknown = "The hire couldn't be made."
    static let lost = "The phone lost the answer. Try again; it won't hire twice."
    static let unnamedComputer = "Unnamed computer"

    struct Context {
        let name: String
        let harness: String
        let model: String
        let head: String?
        var computerName: String? = nil

        var computer: String {
            guard let computerName, !computerName.isEmpty else { return HiringWords.unnamedComputer }
            return computerName
        }
    }

    /// The app's own sentence for a refusal. Two codes cover causes that only
    /// the computer can tell apart, such as which Fonso already has the place.
    /// It then sends a sentence along, and the person gets that one.
    static func refusal(_ code: String?, detail: String? = nil, in hire: Context) -> String {
        if code == "placement_taken" || code == "start_failed", let detail, detail.contains(" "),
           let sentence = PushPayloadReader.displayText(detail, limit: 500) { return sentence }
        return switch code {
        case "caller_not_admitted": "This app isn't allowed to hire on \(hire.computer)."
        case "folder_missing": "The project's folder can't be found on \(hire.computer)."
        case "folder_not_on_this_computer":
            "The project folder isn’t on \(hire.computer). Choose a computer that has the folder."
        case "folder_not_approved": "The project's folder isn't approved yet. Approve it in Projects first."
        case "harness_not_supported": "\(hire.harness) can't run a hired Fonso. Pick another."
        case "hire_catalog_activation_pending": "Its persona isn't active on \(hire.computer) yet. Try again in a moment."
        case "hire_catalog_pick_required": "This persona asks you to choose options when it's installed. Install it from the Catalog first, then hire it."
        case "install_review_pending": "Another installation on \(hire.computer) hasn't finished yet. Try again once it has."
        case "identity_key_conflict": "This hire clashes with an earlier one. Close this and start the hire again."
        case "identity_pending": "\(hire.name)'s name isn't confirmed yet. Try again in a moment."
        case "identity_refused" where detail == "name_taken", "name_conflict": "Another Fonso in this workspace already has that name."
        case "identity_refused": "\(hire.name) couldn't be made under that name."
        case "invalid_params": "This hire couldn't be read. Close this and start the hire again."
        case "invalid_supervisor": "It can't report to that Fonso: a workspace head reports only to a head in its own workspace."
        case "model_not_offered": "\(hire.harness) doesn't offer \(hire.model) right now."
        case "persona_failed": "Its persona couldn't be set."
        case "persona_not_head_persona": "That persona can’t be used for a Fonso. Pick another persona."
        case "placement_taken": "That place already has a Fonso in it."
        case "project_has_no_head": "The project has no head for it to report to. Hire the head first."
        case "proposal_not_open": "The proposal is no longer open, so this hire can't answer it."
        case "purpose_required": "Say what it is in charge of."
        case "request_key_conflict", "request_key_reserved": "This hire can't be sent as it is. Close this and start the hire again."
        case "runner_unsupported": "\(hire.harness) can't run \(hire.model) for this account right now."
        case "start_failed": "Its first chat didn't start."
        case "rootless_workspace_unavailable": "Its own working folder couldn't be made on \(hire.computer), so its first chat didn't start. Try again."
        case "store_error": "The hire couldn't be saved. Try again in a moment."
        case "note_failed": "Its first note didn't arrive."
        case "notice_failed": "\(hire.head ?? "Its head") wasn't told."
        case "unknown_op": "Who it reports to can't be set on \(hire.computer) yet."
        case "placement_root_changed": "The project's folders changed while it was hired. Try again."
        case "supervisor_cycle": "It can't report to that Fonso: that would make a loop in who reports to whom."
        case "workspace_head_hierarchy_unavailable": "A workspace head can't report to another workspace head yet."
        case "workspace_root_not_approved": "The workspace's folder isn't approved yet. Approve it in Projects first."
        case "workspace_root_not_on_this_computer": "The workspace's folder is on another computer. Hire its workspace head there."
        case "workspace_root_unset": folderSetup
        case "hire_abandoned": "This hire was stopped, so it won't carry on."
        default: unknown
        }
    }

    static func failedRow(_ step: String?) -> Int? {
        switch step {
        case "a", "b": 0
        case "c": 1
        case "d": 2
        case "e", "f": 3
        default: nil
        }
    }

    static func remainingState(_ reply: HiringWire.Reply, name: String) -> String? {
        guard reply.agentId != nil else { return nil }
        switch failedRow(reply.step) {
        case 0, 1, 2: return "\(name) exists, with no chat yet."
        case 3: return "\(name) exists, and its chat has started."
        default: return "\(name) exists."
        }
    }
}
