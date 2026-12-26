import UIKit

/// Words for generated-media rules. Names come from BudgetNames; an id is
/// only ever a lookup key, and a missing name gets a neutral word.
@MainActor
struct BudgetMediaPresentation {
    typealias Artwork = BudgetsPresentation.Artwork

    struct RuleRow {
        let name: String
        let detail: String
        let artwork: Artwork
    }

    struct Kind {
        let key: String
        let title: String
        let symbol: String
    }

    struct KindRow {
        let title: String
        let symbol: String
        let namedLines: [AgentNameLine]
        var lines: [String] { namedLines.map(\.text) }
    }

    /// The five kinds, in the order the check lists them.
    static let kinds = [
        Kind(key: "image", title: "Images", symbol: "photo"),
        Kind(key: "video", title: "Video", symbol: "video"),
        Kind(key: "speech", title: "Speech", symbol: "waveform"),
        Kind(key: "transcription", title: "Transcription", symbol: "text.quote"),
        Kind(key: "music", title: "Music", symbol: "music.note"),
    ]

    static let unshown = "Can't be shown on this phone"
    static let askEveryTime = "Ask every time"
    static let defaultDecision = "No allowance set · Ask every time (default)"

    let names: BudgetNames

    func what(_ covers: String) -> String {
        if covers == "media" { return "All generated media" }
        return Self.kinds.first { $0.key == covers }?.title ?? "Other media"
    }

    func who(_ rule: BudgetMediaRule) -> (name: String, artwork: Artwork) {
        switch rule.scope {
        case "alfonso":
            let agent = rule.id.flatMap { names.agents[$0] }
            return (agent?.name ?? "A Fonso", .creature(agent?.creature))
        case "project":
            return (rule.id.flatMap { names.projects[$0]?.name } ?? "A project", .symbol("folder"))
        case "workspace":
            return (rule.id.flatMap { names.workspaces[$0] } ?? "A workspace", .symbol("square.stack"))
        case "overall":
            return ("Everyone", .symbol("person.2"))
        default:
            return ("Some Fonsos", .symbol("person.2"))
        }
    }

    /// "Ask every time", "$20.00 a month", "$5.00 a day" or "One-off $20.00".
    func allowance(_ rule: BudgetMediaRule) -> String? {
        switch rule.mode {
        case "ask":
            return Self.askEveryTime
        case "limit":
            guard let limit = rule.limitNanos else { return nil }
            let amount = BudgetsPresentation.Period.money(Decimal(limit))
            switch rule.period {
            case "day": return "\(amount) a day"
            case "month": return "\(amount) a month"
            case "once": return "One-off \(amount)"
            default: return nil
            }
        default:
            return nil
        }
    }

    /// What's left of a limit. The check serves it; for the status list it is
    /// the limit less what was spent, never below zero.
    func left(_ rule: BudgetMediaRule) -> String? {
        guard rule.mode == "limit" else { return nil }
        let nanos: UInt64
        if let remaining = rule.remainingNanos {
            nanos = remaining
        } else if let limit = rule.limitNanos, let spent = rule.spentNanos {
            nanos = limit > spent ? limit - spent : 0
        } else {
            return nil
        }
        return "\(BudgetsPresentation.Period.money(Decimal(nanos))) left"
    }

    private func subject(_ rule: BudgetMediaRule, name: String? = nil) -> String {
        "\(name ?? who(rule).name) · \(what(rule.covers))"
    }

    func row(_ rule: BudgetMediaRule) -> RuleRow {
        let allowance = allowance(rule)
        let detail = allowance.map { [$0, left(rule)].compactMap { $0 }.joined(separator: " · ") } ?? Self.unshown
        return RuleRow(name: subject(rule), detail: detail, artwork: who(rule).artwork)
    }

    /// One kind's lines from a media check reply. The deciding rule is the
    /// one the tracker named; nothing is inferred from a missing field. A
    /// decision whose fields disagree (a default that also names a rule, an
    /// unknown mode, a named limit that isn't a limit on this kind) reads as
    /// "can't be shown" rather than as an allowance or an ask.
    /// An ask rule has no limit entry, so its name comes from the status
    /// snapshot of the same computer, and only while that rule still asks,
    /// covers this kind and targets this Alfonso, project or workspace.
    func kind(_ kind: Kind, check: BudgetMediaCheck, snapshot: [BudgetMediaRule],
              agentID: String, projectID: String?) -> KindRow {
        guard let decision = check.media[kind.key]?.value else {
            return KindRow(title: kind.title, symbol: kind.symbol, namedLines: [AgentNameLine(Self.unshown)])
        }
        func covers(_ rule: BudgetMediaRule) -> Bool { rule.covers == kind.key || rule.covers == "media" }
        func targets(_ rule: BudgetMediaRule) -> Bool {
            switch rule.scope {
            case "alfonso": rule.id == agentID
            case "project": projectID != nil && rule.id == projectID
            case "workspace": projectID != nil && check.workspaceId != nil && rule.id == check.workspaceId
            case "overall": true
            default: false
            }
        }
        let entries = decision.limits ?? []
        // The check names a workspace only through a selected project. Never
        // show another selection's balance, even as an additional limit.
        let limits = entries.compactMap(\.value).filter { $0.mode == "limit" && covers($0) && targets($0) }
        var lines: [AgentNameLine] = []
        /// One line for a rule, starting with whom it's for, and marking the name when that is a Fonso.
        func add(_ rule: BudgetMediaRule?, _ details: [String?], prefix: String = "") {
            lines.append(AgentNameLine.write { names in
                let subject = rule.map {
                    subject($0, name: names.mark(who($0).name, as: $0.scope == "alfonso" ? $0.id : nil))
                } ?? "A rule"
                return prefix + ([subject] + details.compactMap { $0 }).joined(separator: " · ")
            })
        }
        switch (decision.mode, decision.default == true, decision.ruleId) {
        case ("ask", true, nil) where entries.isEmpty:
            lines.append(AgentNameLine(Self.defaultDecision))
        case ("limit", false, let id?):
            guard let rule = limits.first(where: { $0.ruleId == id }), let allowance = allowance(rule) else {
                return KindRow(title: kind.title, symbol: kind.symbol, namedLines: [AgentNameLine(Self.unshown)])
            }
            add(rule, [allowance, left(rule)])
        case ("ask", false, let id?):
            let rule = snapshot.first { $0.ruleId == id && $0.mode == "ask" && covers($0) && targets($0) }
            add(rule, [Self.askEveryTime])
        default:
            lines.append(AgentNameLine(Self.unshown))
        }
        for limit in limits where decision.ruleId == nil || limit.ruleId != decision.ruleId {
            let amount = left(limit) ?? allowance(limit) ?? Self.unshown
            add(limit, [amount], prefix: "Also applies: ")
        }
        let unreadable = entries.count - limits.count
        if unreadable > 0 {
            lines.append(AgentNameLine(unreadable == 1 ? "Another limit can't be shown on this phone."
                : "\(unreadable) other limits can't be shown on this phone."))
        }
        return KindRow(title: kind.title, symbol: kind.symbol, namedLines: lines)
    }
}
