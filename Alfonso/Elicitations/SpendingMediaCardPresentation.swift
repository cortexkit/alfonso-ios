import UIKit

/// The words a media spending card shows, built only from the typed facts the
/// Spending Tracker filed and from display names. An id is only ever a lookup
/// key: a name this phone doesn't know gets a neutral word.
@MainActor
struct SpendingMediaCardWords {
    typealias Artwork = BudgetsPresentation.Artwork

    struct Row {
        let name: String
        let detail: String
        let artwork: Artwork
    }

    static let spendingLimit = "Spending limit"
    static let unanswerable = "This request can't be answered here."

    /// Whether the request may cost more than its estimate: the tracker
    /// files a higher amount to reserve. That amount is only what is held, not
    /// a cap on what the provider charges.
    private var reservesMore: Bool { card.reservationNanos > card.estimateNanos }

    static let footnote = "Approve once covers this request only."
    var priceWarning: String? {
        reservesMore ? "The provider may charge more than the reserved amount." : nil
    }

    let card: SpendingMediaCard
    let names: BudgetNames
    let directory: AgentCreatureDirectory

    private var media: BudgetMediaPresentation { BudgetMediaPresentation(names: names) }

    // MARK: Who

    private func agent(_ id: String) -> (name: String, creature: UIImage?)? {
        if let agent = names.agents[id] { return (agent.name, agent.creature) }
        if let entry = directory.entry(agentID: id), let name = BudgetNames.displayName(entry.name, id: id) {
            return (name, entry.creature)
        }
        return nil
    }

    private func project(_ id: String) -> String? {
        names.projects[id]?.name ?? directory.projectsByAgentID.values.first { $0.id == id }
            .flatMap { BudgetNames.displayName($0.name, id: id) }
    }

    private func who(_ rule: SpendingMediaCard.Rule) -> (name: String, artwork: Artwork) {
        switch rule.scope {
        case "alfonso":
            let found = rule.id.flatMap(agent)
            return (found?.name ?? "A Fonso", .creature(found?.creature))
        case "project":
            return (rule.id.flatMap(project) ?? "A project", .symbol("folder"))
        default:
            let named = media.who(BudgetMediaRule(ruleId: rule.ruleID, scope: rule.scope, id: rule.id,
                covers: rule.covers, mode: rule.mode, period: rule.period, limitNanos: rule.limitNanos,
                spentNanos: rule.spentNanos, remainingNanos: rule.remainingNanos))
            return (named.name, named.artwork)
        }
    }

    // MARK: Facts

    /// "CMO wants to make one 8-second video".
    var title: String {
        "\(agent(card.agentID)?.name ?? "A Fonso") wants to make \(card.output)"
    }

    /// The model as filed and the provider by its display name.
    var model: String {
        "\(card.model) · \(ProviderNames.byID[card.provider] ?? card.provider)"
    }

    /// "Estimated cost" when the tracker reserves more than the estimate,
    /// otherwise "Cost".
    var costLabel: String { reservesMore ? "Estimated cost" : "Cost" }

    /// "$1.12", or "$1.12 · $1.68 to reserve" when the tracker will hold more
    /// than the estimate once the request is approved.
    var cost: String {
        let estimate = SpendingMediaCard.dollars(card.estimateNanos)
        guard reservesMore, let maximum = card.maximumNanos else { return estimate }
        return "\(estimate) · \(SpendingMediaCard.dollars(maximum)) to reserve"
    }

    /// The bell's summary: the same cost the card shows, then the
    /// agent and output, never the served prompt. The cost comes first, each
    /// amount after its own label, because the bell cuts a long row at its
    /// end, and an amount must never lose the word saying what it is.
    var attentionHeadline: String {
        let estimate = SpendingMediaCard.dollars(card.estimateNanos)
        let name = agent(card.agentID)?.name
        guard reservesMore else { return String(localized: .Elicitations.mediaBellCost(cost: estimate, name: name, output: card.output)) }
        let reserve = SpendingMediaCard.dollars(card.reservationNanos)
        return String(localized: .Elicitations.mediaBellEstimate(estimate: estimate, reserve: reserve, name: name, output: card.output))
    }

    /// Nil when the request names no project.
    var project: String? {
        card.projectID.map { project($0) ?? "A project" }
    }

    /// The rule that asked, as filed; never the rule list as it stands now.
    var askedBy: String {
        switch card.reason {
        case .defaultAsk:
            return BudgetMediaPresentation.defaultDecision
        case .limit:
            return Self.spendingLimit
        case .ruleAsk, .allowance:
            guard let rule = card.rule else { return BudgetMediaPresentation.unshown }
            let subject = "\(who(rule).name) · \(media.what(rule.covers))"
            if rule.mode == "ask" { return "\(subject) · \(BudgetMediaPresentation.askEveryTime)" }
            return [subject, allowance(rule), left(rule)].compactMap { $0 }.joined(separator: " · ")
        }
    }

    var facts: [ElicitationRecord.Fact] {
        var facts = [
            ElicitationRecord.Fact(label: "Model", value: model),
            ElicitationRecord.Fact(label: costLabel, value: cost),
        ]
        if let project { facts.append(.init(label: "Project", value: project)) }
        facts.append(.init(label: "Asked by", value: askedBy))
        return facts
    }

    // MARK: Crossed allowances and limits

    /// "$20.00 a month", "$5.00 a day" or "One-off $20.00", exact to the nanodollar.
    private func allowance(_ rule: SpendingMediaCard.Rule) -> String? {
        guard let limit = rule.limitNanos else { return nil }
        let amount = SpendingMediaCard.dollars(limit)
        switch rule.period {
        case "day": return "\(amount) a day"
        case "month": return "\(amount) a month"
        case "once": return "One-off \(amount)"
        default: return nil
        }
    }

    /// What was left when the request was filed: the filed balance, or the
    /// limit less what was spent, never below zero.
    private func left(_ rule: SpendingMediaCard.Rule) -> String? {
        let nanos: UInt64
        if let remaining = rule.remainingNanos {
            nanos = remaining
        } else if let limit = rule.limitNanos, let spent = rule.spentNanos {
            nanos = limit > spent ? limit - spent : 0
        } else {
            return nil
        }
        return "\(SpendingMediaCard.dollars(nanos)) left"
    }

    /// Every crossed allowance, then every crossed ordinary limit, as filed.
    var crossed: [Row] {
        let allowances = card.allowances.map { rule in
            Row(name: "\(who(rule).name) · \(media.what(rule.covers))",
                detail: [allowance(rule), left(rule)].compactMap { $0 }.joined(separator: " · "),
                artwork: who(rule).artwork)
        }
        let limits = card.limits.map { limit in
            let owner: (String, Artwork) = switch limit.scope {
            case "alfonso":
                (agent(card.agentID)?.name ?? "A Fonso", .creature(agent(card.agentID)?.creature))
            case "project":
                (card.projectID.flatMap(project) ?? "A project", .symbol("folder"))
            case "sign_in":
                ("A sign-in", .symbol("key"))
            default:
                ("Everyone", .symbol("person.2"))
            }
            let period = limit.period == "day" ? "a day" : "a month"
            return Row(name: "\(owner.0) · \(Self.spendingLimit)",
                       detail: "\(SpendingMediaCard.dollars(limit.limitNanos)) \(period) · \(SpendingMediaCard.dollars(limit.remainingNanos)) left",
                       artwork: owner.1)
        }
        return allowances + limits
    }

    /// "This request exceeds two allowances.", "This request exceeds a
    /// spending limit." or "This request exceeds an allowance and a spending
    /// limit."; nil when nothing is crossed.
    var crossedLine: String? {
        func count(_ number: Int, _ one: String, _ many: String, article: String) -> String? {
            guard number > 0 else { return nil }
            if number == 1 { return "\(article) \(one)" }
            let words = ["two", "three", "four", "five", "six", "seven", "eight", "nine", "ten"]
            let amount = number <= 10 ? words[number - 2] : String(number)
            return "\(amount) \(many)"
        }
        let parts = [count(card.allowances.count, "allowance", "allowances", article: "an"),
                     count(card.limits.count, "spending limit", "spending limits", article: "a")].compactMap { $0 }
        guard !parts.isEmpty else { return nil }
        return "This request exceeds \(parts.joined(separator: " and "))."
    }
}

/// A Budgets-style card hosted among the approval card's rows. The rows are
/// measured for the width the card is given and rebuilt when it changes.
final class SpendingMediaRowsView: UIView {
    private let rows: [SpendingMediaCardWords.Row]
    private var built: (width: CGFloat, category: UIContentSizeCategory, view: UIView)?

    init(_ rows: [SpendingMediaCardWords.Row]) {
        self.rows = rows
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    private func box(width: CGFloat) -> MenuBox {
        let layout = BudgetsLayout(width: width, category: traitCollection.preferredContentSizeCategory)
        return layout.card(rows.map { layout.plain($0.name, lines: [$0.detail], artwork: $0.artwork) })
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        CGSize(width: size.width, height: box(width: max(1, size.width)).size.height)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let category = traitCollection.preferredContentSizeCategory
        guard bounds.width > 0, built?.width != bounds.width || built?.category != category else { return }
        built?.view.removeFromSuperview()
        let box = box(width: bounds.width)
        let view = box.make()
        view.frame = CGRect(origin: .zero, size: box.size)
        addSubview(view)
        accessibilityElements = [view]
        built = (bounds.width, category, view)
    }
}
