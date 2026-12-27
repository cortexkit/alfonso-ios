import AvatarKit
import SignedKit
import UIKit

enum ConnectionPageCopy {
    static let missing = String(localized: .Connections.connGone)
    static func unpaired(_ computer: String?) -> String {
        let name = computer.flatMap { $0.isEmpty ? nil : $0 } ?? HiringWords.unnamedComputer
        return String(localized: .Connections.connUnpaired(computer: name))
    }
    static let policiesFailed = String(localized: .Connections.connPoliciesFailed)
    static let historyFailed = String(localized: .Connections.connHistoryFailed)
    static let historyPartial = String(localized: .Connections.connHistoryPartial)
    static let historyEmpty = String(localized: .Connections.connHistoryEmpty)

    static func offline(_ computer: String) -> String {
        String(localized: .Connections.connOfflineChanges(computer: computer))
    }

    static func unavailable(_ computer: String, rules: Bool) -> String {
        String(localized: rules ? .Connections.connRefCantRules(computer: computer)
            : .Connections.connRefCantSettings(computer: computer))
    }

    struct Feedback {
        let note: TroubleNote
        var underField = false
        var refresh = false
        var spinning = false

        /// The app's own sentence.
        var line: String { note.text }

        init(note: TroubleNote, underField: Bool = false) { (self.note, self.underField) = (note, underField) }

        init(line: String, refresh: Bool = false, spinning: Bool = false) {
            (note, self.refresh, self.spinning) = (TroubleNote(line), refresh, spinning)
        }
    }

    /// - Parameter fonsos: The names of Fonsos by their ids, for a reason that is about one of them.
    static func feedback(_ feedback: ConnectionMutationFeedback, operation: FedOperation?, computer: String,
                         draft: ConnectionRuleDraft? = nil, fonsos: [String: String] = [:]) -> Feedback? {
        if operation == .connectionsToolsApprove { return toolFeedback(feedback, computer: computer) }
        let adding = operation == .rulesAdd
        switch feedback {
        case .saving: return .init(line: String(localized: .Connections.connSaving), spinning: true)
        case .checking: return .init(line: String(localized: .Connections.connChangeChecking), refresh: true, spinning: true)
        case .unconfirmed: return .init(line: String(localized: .Connections.connChangeUnconfirmed), refresh: true)
        case .saved: return nil
        case .savedRefreshUnavailable: return .init(line: String(localized: .Connections.connChangeSavedUnread), refresh: true)
        case .unchanged: return .init(line: String(localized: .Connections.connChangeWasThere))
        case .declined, .checkUnavailable:
            return .init(line: String(localized: adding ? .Connections.connNotAddedVerify : .Connections.connNotChangedVerify))
        case .toolsChanged, .toolsStillWaiting: return toolFeedback(feedback, computer: computer)
        case .removalUnverifiable: return .init(line: PermissionRuleRemovalCopy.unverifiable)
        case .removalChanged: return .init(line: PermissionRuleRemovalCopy.changed)
        case .removalPending(let grant, let answer): return .init(note: answer.note(for: grant, on: computer))
        case .failed(let code, let field, let causes):
            func note(_ text: String, after lead: String?) -> TroubleNote {
                TroubleNote(text, causes.map {
                    // Approvals answers a removal, and Service Connections all other changes.
                    .init(causes: $0, module: operation == .permissionsRevoke ? PermissionNotes.module : ConnectionWire.moduleID,
                          computer: computer, changes: true, lead: lead, names: .init(fonsos: fonsos))
                })
            }
            if adding, let draft, let kind = draft.kind {
                if code == "public_mail_domain", kind == .email, draft.domain, !draft.trimmedInput.isEmpty {
                    return .init(note: note(String(localized: .Connections.connDomainShared(domain: draft.trimmedInput)), after: nil),
                                 underField: true)
                }
                if code == "invalid_target_value" || (code == "invalid_request" && field == .targetValue) {
                    return .init(note: note(String(localized: kind == .email ? .Connections.connRefAddr : .Connections.connRefSite), after: nil),
                                 underField: true)
                }
            }
            let line: String = switch code {
            case "caller_not_allowed": unavailable(computer, rules: adding || operation == .permissionsRevoke)
            case "unknown_action": String(localized: .Connections.connRefActionGone)
            case "action_unavailable": String(localized: adding ? .Connections.connRefOffAdd : .Connections.connRefOffSet)
            case "email_rule_required" where adding || operation == .policiesSet:
                String(localized: adding ? .Connections.connRefMailAdd : .Connections.connRefMailSet)
            case "unknown_connection": missing
            case "invalid_request": adding ? String(localized: .Connections.connRefRuleWrong) : String(localized: .Connections.connRefSettingWrong)
            default: String(localized: adding ? .Connections.connOtherAdd : .Connections.connOtherSet)
            }
            // That nothing was added or changed is what the app knows itself. The reason follows it.
            let outcome = String(localized: adding ? .Connections.connNotAdded : .Connections.connNotChanged)
            return .init(note: note(line, after: outcome + " "))
        }
    }
}

extension ConnectionsWire.Connection {
    /// Why the service can't be reached. Nil if the computer hasn't said it in a way that the app can show.
    func problemNote(on computer: String?) -> TroubleNote? {
        let note = TroubleNote(problem ?? "", problemCauses.map { .init(causes: $0, module: ConnectionWire.moduleID, computer: computer) })
        return problem != nil || note.trouble() != nil ? note : nil
    }
}

extension ConnectionsWire.PolicyEffect {
    var title: String {
        switch self {
        case .askFirst: String(localized: .Connections.connEffectAsk)
        case .allow: String(localized: .Connections.connEffectAllow)
        case .block: String(localized: .Connections.connEffectBlock)
        }
    }
}

extension ConnectionsWire.Policy {
    var displayTitle: String { action == "*" ? String(localized: .Connections.connOtherActions) : title }
    func addTitle(excludingEmail: Bool) -> String {
        guard action == "*" else { return title }
        return excludingEmail ? String(localized: .Connections.connEveryExcept) : String(localized: .Connections.connEveryAction)
    }

    var settingTitle: String {
        if !available { return String(localized: .Connections.connSettingChange) }
        guard setting != .unknown else { return String(localized: .Connections.connUnknown) }
        // A broad Allow never authorizes sending mail. Some computers report
        // that inherited setting instead of the check performed at send time.
        if sendsEmail, inForce == .allow { return ConnectionWire.PolicyEffect.askFirst.title }
        if action != "*" { return inForce?.title ?? String(localized: .Connections.connUnknown) }
        if case .explicit(let effect) = setting { return effect.title }
        return String(localized: .Connections.connDefault)
    }
}

extension ConnectionsWire.TargetKind {
    var fieldTitle: String { self == .email ? String(localized: .Connections.connFieldAddress) : String(localized: .Connections.connFieldSite) }

    var domainTitle: String {
        self == .email ? String(localized: .Connections.connDomainAnyone) : String(localized: .Connections.connDomainSub)
    }
}

extension ConnectionsWire.Rule {
    var subjectTitle: String {
        switch subject {
        case .wholeAction: action == "*" ? String(localized: .Connections.connEveryAction) : String(localized: .Connections.connReachEveryTime)
        case .unavailable: String(localized: .Connections.connTargetUnavailable)
        case .targeted(let target):
            switch (target.kind, target.scope) {
            case (.email, .domain): String(localized: .Connections.connSubjectAnyoneAt(domain: target.value))
            case (.webHost, .domain): String(localized: .Connections.connSubjectSiteBelow(site: target.value))
            default: target.value
            }
        }
    }

    func subtitle(holder: String, excludingEmail: Bool = false) -> String {
        if action != "*" { return "\(holder) · \(title)" }
        if subject == .wholeAction { return holder }
        let scope = excludingEmail ? String(localized: .Connections.connEveryExcept) : String(localized: .Connections.connEveryAction)
        return "\(holder) · \(scope)"
    }

    var effectLabel: (String, UIColor) {
        guard holder != .unknown, subject != .unavailable else { return (String(localized: .Connections.connUnknown), PaperPalette.inkSoft) }
        switch effect {
        case .allow: return (String(localized: .Connections.connRuleAllowed), PaperPalette.moss)
        case .deny: return (String(localized: .Connections.connRuleNotAllowed), PaperPalette.brick)
        case nil: return (String(localized: .Connections.connUnknown), PaperPalette.inkSoft)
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

    /// The quiet text of ``note(_:width:color:)``, with a reason in its place if there is one.
    func noted(_ note: TroubleNote, width: CGFloat? = nil, color: UIColor = PaperPalette.inkSoft,
               places: [TroublePlace: () -> Void] = [:]) -> MenuBox {
        note.box(.footnote, color, width: width ?? self.width, category: category, places: places) {
            self.note($0, width: width, color: color)
        }
    }

    func feedback(_ status: ConnectionPageCopy.Feedback, id: String, places: [TroublePlace: () -> Void] = [:],
                  refresh: @escaping () -> Void) -> [MenuBox] {
        var boxes: [MenuBox] = []
        let message = noted(status.note, places: places)
        if status.spinning {
            let busy = MenuBox.spinner(category: category)
            boxes.append(.line([busy, note(status.line, width: max(1, width - busy.size.width - 10))], gap: 10))
        } else {
            boxes.append(message)
        }
        if status.refresh { boxes.append(link(String(localized: .Connections.connRefresh), id: "\(id)-refresh", perform: refresh)) }
        return boxes
    }
}
