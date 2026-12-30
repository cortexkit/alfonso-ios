import SignedKit
import UIKit

/// Why an automation stands still, a run failed or a request was refused, in the words that all Alfonso apps share.
///
/// A cause only says something. What the app offers and what it counts as done go by the state, the outcome and the refusal's own code.
extension Trouble {
    /// The id of the part of CortexKit that runs automations.
    static let automations = "basal"

    init?(automations causes: Causes?, on computer: String?, changes: Bool = false) {
        self.init(causes, module: Self.automations, on: computer, changes: changes)
    }
}

private extension Trouble.Causes {
    var codes: [String] {
        let all = (try? JSONSerialization.jsonObject(with: object) as? [String: Any])?["causes"] as? [[String: Any]]
        return (all ?? []).compactMap { $0["code"] as? String }
    }
}

extension FlowSummary {
    /// What became of the approval that a paused automation needs before it goes on. The computer says it in the row, and it's newer than why
    /// the automation was paused.
    private static let approvalCodes: Set<String> = ["waiting_for_card", "waiting_for_key", "approval_declined", "approval_expired", "key_not_granted"]

    /// Whether the computer says that a request for the person's approval stands open.
    var waitsForApproval: Bool { causes?.codes.contains(FlowRefusal.waitingForCard) == true }

    /// Why the flow is off or waits. Else the disable says it more exactly than the row.
    func trouble(on computer: String?) -> Trouble? {
        guard state != FlowState.removed else { return nil }
        if let causes, causes.codes.contains(where: Self.approvalCodes.contains), let trouble = Trouble(automations: causes, on: computer) { return trouble }
        var off = disabled?.causes
        off?.message = disabled?.reason
        return Trouble(automations: off, on: computer) ?? Trouble(automations: causes, on: computer)
    }

    /// Why a removed flow ended although nobody removed it. It's part of the history, so there is nothing to press. The computer's own
    /// words stand in for a cause that the shared words don't know yet.
    func endedBecause(on computer: String?, words: CauseText = CauseText()) -> String? {
        guard state == FlowState.removed, let overReason else { return nil }
        guard let trouble = Trouble(automations: causes, on: computer), trouble.unknownCode == nil else {
            return PushPayloadReader.displayText(overReason, limit: 400)
        }
        return words.string(trouble.first.says)
    }
}

extension FlowRun {
    func trouble(on computer: String?) -> Trouble? {
        var said = causes
        said?.message = error
        return Trouble(automations: said, on: computer)
    }

    /// The error line below the outcome. `hasReason` is whether a sentence about the run stands there already: then only the words of
    /// the automation's own script stay, because no shared sentence can know them.
    func errorLine(hasReason: Bool) -> String? {
        hasReason && errorKind != "script" ? nil : FlowPresentation.runError(error)
    }
}

extension FlowActionLedger.Notice {
    func trouble(on computer: String?) -> Trouble? {
        switch self {
        case let .refused(_, causes): Trouble(automations: causes, on: computer, changes: true)
        // A request has been filed, so nothing is left open: no cause may add here that the automation may have gone on.
        case .waitsForCard: Trouble(automations: .init(object: Data(#"{"causes":[{"code":"waiting_for_card","group":"wait"}]}"#.utf8)), on: computer)
        case .notSent, .unsure: nil
        }
    }

    /// The very request that the automation waits for.
    func place(on computerID: String) -> TroublePlace? {
        if case let .waitsForCard(id) = self { .approval(computerKey: computerID, id: id) } else { nil }
    }
}

extension FlowUninstallOutcome {
    func trouble(on computer: String?) -> Trouble? {
        guard case let .refused(_, causes) = self else { return nil }
        return Trouble(automations: causes, on: computer, changes: true)
    }
}

extension FlowPresentation {
    /// Whether a flow is off in a way that its state alone doesn't explain: paused, declined, or stopped after a move. Only then its row
    /// says the reason. "Waiting for approval" and "Last run failed" are reasons already.
    static func isOff(_ flow: FlowSummary) -> Bool {
        switch flow.state {
        case FlowState.disabled: true
        case FlowState.pendingApproval: flow.installDeclineReason != nil || stayedStoppedAfterMove(flow)
        default: false
        }
    }

    /// A line below a list, with the sentence in it that can be in another language than the app.
    struct ListNote: Equatable {
        let text: String
        var reason: SharedSentence?
    }
}

extension MenuBox {
    /// Gives VoiceOver `label` with the language of `reason`, which is a part of it.
    func speaking(_ label: String, reason: SharedSentence?, text: CauseText) -> MenuBox {
        guard let reason else { return self }
        let spoken = NSMutableAttributedString(string: label)
        let range = (label as NSString).range(of: text.string(reason), options: .backwards)
        if range.location != NSNotFound { spoken.addAttribute(.accessibilitySpeechLanguage, value: reason.language, range: range) }
        return MenuBox(size: size) {
            let view = make()
            view.accessibilityAttributedLabel = spoken
            return view
        }
    }
}
