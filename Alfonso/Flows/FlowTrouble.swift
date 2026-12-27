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

extension FlowSummary {
    /// Why the flow is off or waits. The disable says it more exactly than the row.
    func trouble(on computer: String?) -> Trouble? {
        guard state != FlowState.removed else { return nil }
        var off = disabled?.causes
        off?.message = disabled?.reason
        return Trouble(automations: off, on: computer) ?? Trouble(automations: causes, on: computer)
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
        guard case let .refused(_, causes) = self else { return nil }
        return Trouble(automations: causes, on: computer, changes: true)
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
        var reason: CauseWords.Sentence?
    }
}

extension MenuBox {
    /// Gives VoiceOver `label` with the language of `reason`, which is a part of it.
    func speaking(_ label: String, reason: CauseWords.Sentence?, text: CauseText) -> MenuBox {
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
