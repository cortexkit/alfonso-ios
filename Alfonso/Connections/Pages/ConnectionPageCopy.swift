import AvatarKit
import UIKit

enum ConnectionPageCopy {
    static let missing = "This connection is no longer available."
    static func unpaired(_ computer: String?) -> String {
        let name = computer.flatMap { $0.isEmpty ? nil : $0 } ?? HiringWords.unnamedComputer
        return "\(name) is no longer paired."
    }
    static let policiesFailed = "Couldn't load the settings and rules."
    static let historyFailed = "Couldn't load the history."
    static let historyPartial = "Some entries couldn't be read."
    static let historyEmpty = "Nothing yet. Each time a Fonso uses this connection, it shows here."

    static func offline(_ computer: String) -> String {
        "\(computer) isn't answering. Changes are unavailable."
    }

    static func unavailable(_ computer: String, rules: Bool) -> String {
        "This phone can't change \(rules ? "rules" : "settings") on \(computer)."
    }

    struct Feedback {
        let line: String
        var underField = false
        var refresh = false
        var spinning = false
    }

    static func feedback(_ feedback: ConnectionMutationFeedback, operation: FedOperation?, computer: String,
                         draft: ConnectionRuleDraft? = nil) -> Feedback? {
        if operation == .connectionsToolsApprove { return toolFeedback(feedback, computer: computer) }
        let adding = operation == .rulesAdd
        let notSaved = adding ? "Not added." : "Not changed."
        switch feedback {
        case .saving: return .init(line: "Saving…", spinning: true)
        case .checking: return .init(line: "Checking whether the change was saved…", refresh: true, spinning: true)
        case .unconfirmed: return .init(line: "Couldn't confirm the change. Check the latest list before trying again.", refresh: true)
        case .saved: return nil
        case .savedRefreshUnavailable: return .init(line: "Saved. Couldn't refresh the list.", refresh: true)
        case .unchanged: return .init(line: "That rule is already there.")
        case .declined, .checkUnavailable: return .init(line: "\(notSaved) \(VerificationWords.incomplete)")
        case .toolsChanged, .toolsStillWaiting: return toolFeedback(feedback, computer: computer)
        case .removalUnverifiable: return .init(line: PermissionRuleRemovalCopy.unverifiable)
        case .removalChanged: return .init(line: PermissionRuleRemovalCopy.changed)
        case .removalPending(let grant, let message): return .init(line: message ?? PermissionRuleRemovalCopy.pending(for: grant))
        case .failed(let code, let field):
            if adding, let draft, let kind = draft.kind {
                if code == "public_mail_domain", kind == .email, draft.domain, !draft.trimmedInput.isEmpty {
                    return .init(line: "Many people share \(draft.trimmedInput), so only an exact address can be allowed.",
                                 underField: true)
                }
                if code == "invalid_target_value" || (code == "invalid_request" && field == .targetValue) {
                    return .init(line: kind == .email ? "This isn't an address." : "This isn't a site.", underField: true)
                }
            }
            let line: String = switch code {
            case "caller_not_allowed": unavailable(computer, rules: adding || operation == .permissionsRevoke)
            case "unknown_action": "This action is no longer available."
            case "action_unavailable": "\(notSaved) This action is unavailable."
            case "email_rule_required" where adding || operation == .policiesSet:
                "\(notSaved) This action needs a rule that names the sending account."
            case "unknown_connection": missing
            case "invalid_request": adding ? "Check the rule and try again." : "Check the setting and try again."
            default: "\(notSaved) Try again."
            }
            return .init(line: line)
        }
    }
}

extension ConnectionsWire.PolicyEffect {
    var title: String {
        switch self {
        case .askFirst: "Ask first"
        case .allow: "Allow"
        case .block: "Block"
        }
    }
}

extension ConnectionsWire.Policy {
    var displayTitle: String { action == "*" ? "Other actions" : title }
    func addTitle(excludingEmail: Bool) -> String {
        guard action == "*" else { return title }
        return excludingEmail ? "Every action except sending email" : "Every action"
    }

    var settingTitle: String {
        if !available { return "Change" }
        guard setting != .unknown else { return "Unknown" }
        // A broad Allow never authorizes sending mail. Some computers report
        // that inherited setting instead of the check performed at send time.
        if sendsEmail, inForce == .allow { return ConnectionWire.PolicyEffect.askFirst.title }
        if action != "*" { return inForce?.title ?? "Unknown" }
        if case .explicit(let effect) = setting { return effect.title }
        return "Default"
    }
}

extension ConnectionsWire.TargetKind {
    var fieldTitle: String { self == .email ? "Address" : "Site" }

    var domainTitle: String {
        self == .email ? "Anyone at this domain" : "This domain and its subdomains"
    }
}

extension ConnectionsWire.Rule {
    var subjectTitle: String {
        switch subject {
        case .wholeAction: action == "*" ? "Every action" : "Every time"
        case .unavailable: "Target unavailable"
        case .targeted(let target):
            switch (target.kind, target.scope) {
            case (.email, .domain): "Anyone at \(target.value)"
            case (.webHost, .domain): "\(target.value) and its subdomains"
            default: target.value
            }
        }
    }

    func subtitle(holder: String, excludingEmail: Bool = false) -> String {
        if action != "*" { return "\(holder) · \(title)" }
        if subject == .wholeAction { return holder }
        return excludingEmail ? "\(holder) · Every action except sending email" : "\(holder) · Every action"
    }

    var effectLabel: (String, UIColor) {
        guard holder != .unknown, subject != .unavailable else { return ("Unknown", PaperPalette.inkSoft) }
        switch effect {
        case .allow: return ("Allowed", PaperPalette.moss)
        case .deny: return ("Not allowed", PaperPalette.brick)
        case nil: return ("Unknown", PaperPalette.inkSoft)
        }
    }
}

extension ConnectionPageLayout {
    func holderIcon(_ holder: ConnectionWire.Holder, agent: AgentFleetAvatarRow?) -> MenuBox {
        switch holder {
        case .agent:
            let side: CGFloat = 34
            let size = CGSize(width: side, height: side)
            guard let avatar = agent?.displayAvatar else { return .icon("person", size: 23) }
            return MenuBox(size: size) {
                let fallback = UIImage(systemName: "person")
                let view = UIImageView(image: fallback)
                view.tintColor = PaperPalette.inkSoft
                view.contentMode = .scaleAspectFit
                view.accessibilityElementsHidden = true
                let request = AvatarRenderer.Request(avatar: avatar, size: size,
                    scale: max(1, UITraitCollection.current.displayScale), mood: .neutral, withoutGroundShadow: false)
                if let image = AvatarRenderer.shared.image(request) { view.image = image }
                else {
                    Task { [weak view] in
                        if let image = await AvatarRenderer.shared.render(request) { view?.image = image }
                    }
                }
                return view
            }
        case .anyLocal: return .icon("person.2", size: 24)
        case .module: return .icon("cube", size: 23)
        case .paired: return .icon("desktopcomputer", size: 23)
        case .unknown: return .dot(6, color: PaperPalette.inkFaint)
        }
    }

    func feedback(_ status: ConnectionPageCopy.Feedback, id: String, refresh: @escaping () -> Void) -> [MenuBox] {
        var boxes: [MenuBox] = []
        let message = note(status.line)
        if status.spinning {
            let busy = MenuBox.spinner(category: category)
            boxes.append(.line([busy, note(status.line, width: max(1, width - busy.size.width - 10))], gap: 10))
        } else {
            boxes.append(message)
        }
        if status.refresh { boxes.append(link("Refresh", id: "\(id)-refresh", perform: refresh)) }
        return boxes
    }
}
