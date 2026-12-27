import UIKit

/// Read-only: which rule decides each kind of generated media for one
/// Alfonso, optionally in one project, as the computer behind the Budgets
/// snapshot resolves it. It runs no job and saves nothing.
final class BudgetMediaCheckPage: MenuScrollPage {
    let model: BudgetMediaCheckModel
    let names: BudgetNames

    override var sides: CGFloat { 18 }
    override var topPadding: CGFloat { 8 }
    override var bottomPadding: CGFloat { 36 }

    init(model: BudgetMediaCheckModel, names: BudgetNames, clock: MenuPageClock = MenuPageClock()) {
        self.model = model
        self.names = names
        super.init(clock: clock)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        setBar(String(localized: .Budgets.budgetCheck))
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        // A snapshot from another computer makes the last answer stale.
        model.follow()
        let layout = BudgetsLayout(width: width, category: category)
        let reading = model.budgets.reading
        let introduction = String(localized: .Budgets.budgetCheckIntro(computer: reading?.computer.name))
        var boxes = [layout.paragraph(introduction).inset(x: 2, top: 12, width: width), MenuBox.empty(16)]
        boxes.append(layout.card([alfonsoPicker(layout), projectPicker(layout)]))
        boxes.append(.empty(16))
        switch model.state {
        case .idle:
            let words = reading == nil ? String(localized: .Budgets.budgetCheckNoComputer)
                : model.agentID != nil ? ""
                : names.agents.isEmpty ? String(localized: .Budgets.budgetCheckNoFonsos)
                : String(localized: .Budgets.budgetCheckChoose)
            if !words.isEmpty { boxes.append(layout.note(words).inset(x: 2, top: 4, width: width)) }
        case .checking:
            boxes.append(.spinner(category: category).inset(top: 20, width: width, centered: true))
        case .unreadable:
            boxes.append(layout.note(String(localized: .Budgets.budgetCheckUnreadable)).inset(x: 2, top: 4, width: width))
        case .failed(let kind):
            let computer = reading?.computer.name
            let words = switch kind {
            case .older: computer.map { String(localized: .Budgets.budgetCheckOlder(computer: $0, again: $0)) } ?? String(localized: .Budgets.budgetCheckOlderTheComputer)
            case .notOffered: String(localized: .Budgets.budgetCheckClosed(computer: computer))
            case .trackerDown: String(localized: .Budgets.budgetCheckDown(computer: computer))
            case .notAnswering: String(localized: .Budgets.budgetCheckSilent(computer: computer))
            }
            boxes.append(layout.note(words).inset(x: 2, top: 4, width: width))
        case .checked(let check):
            let words = BudgetMediaPresentation(names: names)
            let snapshot = reading?.status.media?.rules ?? []
            let agentID = model.agentID ?? ""
            boxes.append(layout.card(BudgetMediaPresentation.kinds.map { kind in
                let row = words.kind(kind, check: check, snapshot: snapshot, agentID: agentID, projectID: model.projectID)
                return layout.plain(row.title, lines: row.namedLines, creature: { names.agents[$0]?.creature },
                                    artwork: .symbol(row.symbol))
            }))
        }
        return boxes
    }

    private func alfonsoPicker(_ layout: BudgetsLayout) -> MenuBox {
        let agents = names.agents.sorted { $0.value.name.localizedStandardCompare($1.value.name) == .orderedAscending }
        let selected = model.agentID.flatMap { names.agents[$0] }
        let title = model.agentID == nil ? String(localized: .Budgets.budgetChooseFonso) : selected?.name ?? String(localized: .Budgets.aFonsoFirst)
        let actions = agents.map { id, agent in
            UIAction(title: agent.name, image: agent.creature, state: id == model.agentID ? .on : .off) { [weak self] _ in
                self?.model.select(agent: id)
            }
        }
        let artwork: BudgetsPresentation.Artwork = model.agentID == nil ? .symbol("person") : .creature(selected?.creature)
        return picker(layout, title: title, role: "Fonso", artwork: artwork, actions: actions, enabled: !actions.isEmpty)
    }

    private func projectPicker(_ layout: BudgetsLayout) -> MenuBox {
        let projects = names.projects.sorted { $0.value.name.localizedStandardCompare($1.value.name) == .orderedAscending }
        let title = model.projectID == nil ? String(localized: .Budgets.budgetNoProject) : model.projectID.flatMap { names.projects[$0]?.name } ?? String(localized: .Budgets.budgetAProject)
        let none = UIAction(title: String(localized: .Budgets.budgetNoProject), state: model.projectID == nil ? .on : .off) { [weak self] _ in
            self?.model.select(project: nil)
        }
        let actions = projects.map { id, project in
            UIAction(title: project.name, subtitle: project.workspace, state: id == model.projectID ? .on : .off) { [weak self] _ in
                self?.model.select(project: id)
            }
        }
        // "No project" alone is no choice, so the button opens only when a
        // project is known.
        return picker(layout, title: title, role: String(localized: .Budgets.budgetCheckProject), artwork: .symbol("folder"), actions: [none] + actions,
            enabled: !actions.isEmpty)
    }

    private func picker(_ layout: BudgetsLayout, title: String, role: String, artwork: BudgetsPresentation.Artwork,
                        actions: [UIAction], enabled: Bool) -> MenuBox {
        let chevron: MenuBox? = enabled ? .icon("chevron.up.chevron.down", size: 13, weight: .semibold, color: PaperPalette.inkSoft) : nil
        let row = layout.plain(title, lines: [role], artwork: artwork, trailing: chevron)
        return row.action(role, value: title, enabled: enabled, menu: UIMenu(title: role, options: .singleSelection, children: actions))
    }
}
