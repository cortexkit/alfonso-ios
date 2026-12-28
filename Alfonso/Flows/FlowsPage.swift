import UIKit

/// An agent the Flows filter offers. Only its computer serves the flows that reach it.
struct FlowsAgentChoice: Identifiable, Equatable {
    let id: String
    let name: String
    let computerID: String?
}

/// Every flow on the paired computers, filtered at the existing model.
final class FlowsPage: MenuScrollPage {
    override var reusesTextMeasurements: Bool { true }
    private enum Placeholder: Equatable {
        case reading
        case failed
        case unavailable(String)
    }

    let model: FlowsModel
    private let catalog: FlowCatalog
    private let agents: [FlowsAgentChoice]
    private let agentName: (String) -> String?
    private let avatar: (String?) -> UIImage?
    private let personaName: (String) -> String
    private let zoneID: () -> String?
    private var sceneState: UIScene.ActivationState
    private var shown = false
    private var templateRead: Task<Void, Never>?
    private var selectedTab: FlowBrowserTab = .flows
    private var queries: [FlowBrowserTab: String] = [:]
    private var filter: FlowListFilter = .all
    private lazy var controls = FlowBrowserControls(onTab: { [weak self] in self?.selectTab($0) }, onQuery: { [weak self] in
        guard let self, queries[selectedTab] != $0 else { return }
        queries[selectedTab] = $0
        refresh()
    })

    init(model: FlowsModel, agents: [FlowsAgentChoice] = [], sceneState: UIScene.ActivationState = .foregroundActive,
          agentName: @escaping (String) -> String? = { AgentCreatureDirectory.shared.entry(agentID: $0)?.name },
         avatar: @escaping (String?) -> UIImage? = { AgentCreatureDirectory.shared.entry(agentID: $0)?.creature },
         personaName: @escaping (String) -> String = { $0 }, zoneID: @escaping () -> String? = { nil },
         catalog: FlowCatalog = FlowCatalog(),
          clock: MenuPageClock = MenuPageClock()) {
        self.model = model
        self.catalog = catalog
        self.agents = agents
        self.sceneState = sceneState
        let names = Dictionary(agents.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        self.agentName = { names[$0] ?? agentName($0) }
        self.avatar = avatar
        self.personaName = personaName
        self.zoneID = zoneID
        super.init(clock: clock, cadence: .minuteBoundary)
    }

    required init?(coder: NSCoder) { nil }
    override var topPadding: CGFloat { 8 }
    override var bottomPadding: CGFloat { 40 }
    override var sides: CGFloat { 18 }

    override func viewDidLoad() {
        super.viewDidLoad()
        scroll.rowGap = 10
        scroll.keyboardDismissMode = .interactive
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardFrameChanged(_:)),
            name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
    }

    @objc private func keyboardFrameChanged(_: Notification) {
        if shown { view.setNeedsLayout() }
    }

    override func scrollFrame(in content: CGRect) -> CGRect {
        guard controls.searchIsEditing else { return content }
        let keyboard = view.keyboardLayoutGuide.layoutFrame
        guard keyboard.height > view.safeAreaInsets.bottom else { return content }
        return CGRect(x: content.minX, y: content.minY, width: content.width,
                      height: max(0, min(content.maxY, keyboard.minY) - content.minY))
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        model.setSceneActive(sceneState == .foregroundActive)
        model.setInView(true)
        shown = true
        refreshCatalog()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        model.setInView(false)
        shown = false
        templateRead?.cancel()
        templateRead = nil
    }

    func setSceneState(_ state: UIScene.ActivationState) {
        sceneState = state
        model.setSceneActive(state == .foregroundActive)
        if state == .foregroundActive {
            refreshCatalog()
        } else {
            templateRead?.cancel()
            templateRead = nil
        }
    }

    private var placeholder: Placeholder? {
        let inScope = model.computersInScope
        let served = inScope.map { model.served[$0.id] }
        if served.contains(where: { $0?.overview != nil }) { return nil }
        if !served.isEmpty, served.allSatisfy({ $0?.unavailable == true }) {
            return .unavailable(inScope.count == 1
                ? String(localized: .Flows.flowNoteClosed(computer: inScope.first?.name))
                : String(localized: .Flows.flowNoteClosedAll))
        }
        if served.contains(where: { $0?.lastReadFailed == true }) { return .failed }
        return .reading
    }

    private struct RenderState: Equatable {
        let served: [String: FlowsModel.Served]
        let unfiltered: [String: FlowOverview]
        let answered: Set<String>
        let watched: Set<String>
        let catalog: [String: FlowCatalog.Entry]
        let modelFilter: FlowsModel.Filter
        let listFilter: FlowListFilter
        let tab: FlowBrowserTab
        let query: String
        let minute: Double
        let zone: String?
    }

    private var query: String { queries[selectedTab, default: ""] }

    override func renderToken() -> MenuRenderToken {
        MenuRenderToken(RenderState(served: model.served, unfiltered: model.unfilteredOverviews,
            answered: model.answeredComputers, watched: model.watched, catalog: catalog.entries, modelFilter: model.filter,
            listFilter: filter, tab: selectedTab, query: query, minute: floor(now.timeIntervalSince1970 / 60), zone: zoneID()))
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let layout = FlowBrowserLayout(width: width, category: category)
        let height = controls.configure(layout: layout, tab: selectedTab, query: query, filterTitle: filterTitle, menu: filterMenu())
        let tools = MenuBox(size: CGSize(width: width, height: height)) { [controls] in controls }
            .retainingView(for: "flow-browser-controls")
        if selectedTab == .templates, !model.answeredComputers.isEmpty || !catalog.index(computers: model.computers).listed.isEmpty {
            return [tools] + templates(layout)
        }
        if let placeholder { return [tools, placeholderBox(placeholder, width: width).inset(top: 108)] }
        if selectedTab == .templates { return [tools] + templates(layout) }
        return [tools] + flows(layout)
    }

    private func flows(_ layout: FlowBrowserLayout) -> [MenuBox] {
        var rows: [MenuBox] = []
        if let checked = model.served.values.compactMap({ $0.overview?.asOfMs }).max(), checked > 0 {
            // An open watch would have said what changed since its last frame.
            let isCurrent = model.computersInScope.contains { model.watched.contains($0.id) && model.served[$0.id]?.overview != nil }
            let date = isCurrent ? now : Date(timeIntervalSince1970: Double(checked) / 1_000)
            rows.append(layout.note(PermissionsPresentation.checked(date, now: now)).inset(bottom: 3))
        }
        let search = PermissionSearch(query)
        let lookup = browser.lookup(now: now)
        let groups = browser.groups(lookup: lookup)
        let narrowed = !search.isEmpty || filter != .all || model.filter != .none
        var hasResults = false
        for group in groups {
            let located = group.copies.filter { filter.includes($0.flow) && lookup.matches($0, group: group, search: search) }
            guard !located.isEmpty else { continue }
            hasResults = true
            if group.id.order == 2, let copy = located.first {
                rows.append(copyCard(copy, style: .standalone, layout: layout, lookup: lookup, search: search))
            } else if narrowed {
                let heading = layout.heading(group.title, search: search)
                let label = filter == .failed ? layout.note(String(localized: .Flows.flowsFailedOf(count: String(located.count), all: String(group.copies.count)))) : nil
                rows.append(MenuBox.column([heading, label].compactMap { $0 }, gap: 4).inset(top: 10))
                rows += located.map { copyCard($0, style: .search, layout: layout, lookup: lookup, search: search) }
            } else {
                rows.append(layout.group(group, personaName: personaName, showComputer: model.computers.count > 1) {
                    [weak self] in self?.openGroup(group)
                })
            }
        }
        if !hasResults {
            if !search.isEmpty { rows.append(layout.note(String(localized: .Flows.flowsNoMatch(query: query)))) }
            else if groups.isEmpty, model.unreadable.isEmpty { rows.append(layout.note(emptyText)) }
        }
        rows += model.unreadable.map { layout.note(FlowPresentation.unreadable($0.count, computerName: $0.computer.name)) }
        if model.membershipUnavailable {
            let scope = model.computersInScope
            rows.append(layout.note(Self.membershipNote(computerName: scope.count == 1 ? scope.first?.name : nil)))
        }
        for computer in model.computersInScope {
            guard let served = model.served[computer.id] else { continue }
            if let gap = FlowPresentation.gap(served, computerName: computer.name, showComputer: model.computers.count > 1, now: now) {
                rows.append(layout.note(gap.text).speaking(gap.text, reason: gap.reason, text: CauseText(now: now)))
            }
        }
        if !narrowed {
            let counts = model.unfilteredOverviews.compactMapValues(\.removedCount)
            let total = counts.values.reduce(0, +)
            if total > 0 {
                let title = String(localized: .Flows.flowsRemoved(total: String(total)))
                let arrow = MenuBox.icon("chevron.right", size: 12, weight: .semibold)
                let label = MenuBox.text(title, layout.titleFont, PaperPalette.ink, width: layout.width - 44)
                let content = MenuBox.line([label, arrow], gap: 8).inset(x: 14, top: 11, bottom: 11, width: layout.width)
                rows.append(content.card(FlowBrowserLayout.panel).action(title) { [weak self] in self?.openRemoved(counts) })
            }
        }
        return rows
    }

    private func templates(_ layout: FlowBrowserLayout) -> [MenuBox] {
        let search = PermissionSearch(query)
        let index = catalog.index(computers: model.computers)
        var rows = index.listed.compactMap { item -> MenuBox? in
            let makers = FlowPresentation.makers(item.template.madeBy, personaName: personaName)
            let fields = [item.title, item.id, item.template.purpose ?? "", makers]
            guard search.matches(fields.joined(separator: " ")) else { return nil }
            return layout.template(item, makers: makers, showComputer: model.computers.count > 1, search: search) {
                [weak self] in self?.openTemplate(item)
            }
        }
        if rows.isEmpty {
            let answered = catalog.entries.values.contains { if case .available = $0 { return true }; return false }
            if answered { rows.append(layout.note(search.isEmpty ? String(localized: .Flows.flowsNoTemplates) : String(localized: .Flows.flowsNoTemplateMatch(query: query)))) }
        }
        rows += catalog.unavailableNames(computers: model.computers, answered: model.answeredComputers).map {
            layout.note(String(localized: .Flows.flowNoteNoTemplates(computer: $0)))
        }
        return rows
    }

    private var filterTitle: String {
        let alfonso: String? = switch model.filter {
        case .none: nil
        case let .agent(id, _): agentName(id) ?? id
        case let .workspace(id): model.workspaces.first { $0.id == id }?.name ?? String(localized: .Flows.flowAWorkspace)
        }
        if filter == .all { return alfonso ?? String(localized: .Flows.flowsAll) }
        return [filter.title, alfonso].compactMap { $0 }.joined(separator: " · ")
    }

    private func filterMenu() -> UIMenu {
        let states = FlowListFilter.allCases.map { choice in
            UIAction(title: choice.title, state: choice == filter ? .on : .off) { [weak self] _ in
                self?.selectState(choice)
            }
        }
        func option(_ title: String, _ choice: FlowsModel.Filter) -> UIAction {
            UIAction(title: title, state: model.filter == choice ? .on : .off) { [weak self] _ in
                self?.model.setFilter(choice)
                self?.refresh()
            }
        }
        let alfonsos = [option(String(localized: .Flows.flowEveryFonso), .none)] + agents.map {
            option($0.name, .agent(id: $0.id, computerID: $0.computerID))
        }
        return UIMenu(children: [UIMenu(options: .displayInline, children: states), UIMenu(options: .displayInline, children: alfonsos)])
    }

    func selectState(_ state: FlowListFilter) {
        guard state != filter else { return }
        filter = state
        refresh()
    }

    /// Why no computer's list could be read, or nothing if none of them has said it.
    private func unreadReasons(width: CGFloat) -> [MenuBox] {
        let failed = model.computersInScope.filter { model.served[$0.id]?.lastReadFailed == true }
        let text = CauseText(now: now)
        let reasons = failed.map { Trouble(automations: model.served[$0.id]?.causes, on: $0.name) }
        guard reasons.contains(where: { $0 != nil }) else { return [] }
        if model.computers.count == 1, let reason = reasons.first.flatMap({ $0 }) {
            // The texts here keep their size at every text size.
            return [TroubleView.box(reason, look: .line(.subheadline, PaperPalette.inkSoft), width: width, category: .large, text: text,
                                    open: openPlace)]
        }
        return zip(failed, reasons).map { computer, reason in
            let line = reason.map { TroubleLine($0, after: computer.name, text: text).text }
                ?? String(localized: .Flows.flowNoteNoAnswer(computer: computer.name))
            return MenuBox.text(line, PaperText.font(15), PaperPalette.inkSoft, width: width)
                .speaking(line, reason: reason?.short, text: text)
        }
    }

    private func placeholderBox(_ placeholder: Placeholder, width: CGFloat) -> MenuBox {
        let reasons = placeholder == .failed ? unreadReasons(width: width) : []
        let content: [MenuBox] = switch placeholder {
        case .reading:
            [.spinner(), .text(String(localized: .Flows.flowsReading), FlowRow.meta, PaperPalette.inkSoft, width: width)]
        case .unavailable(let message):
            [.workflowIcon(),
             .text(message, PaperText.font(15), PaperPalette.inkSoft, width: width, alignment: .center)]
        case .failed:
            (reasons.isEmpty
                ? [MenuBox.text(String(localized: .Flows.flowsUnread), PaperText.font(15), PaperPalette.inkSoft, width: width)] : reasons)
                + [MenuBox.text(String(localized: .Flows.tryAgain), PaperText.font(15, weight: .semibold, design: .rounded),
                                PaperPalette.ink, width: width)
                    .action(String(localized: .Flows.tryAgain)) { [model] in Task { await model.refresh() } }]
        }
        return .column(content, gap: 12, centered: reasons.isEmpty, width: width)
    }

    private var browser: FlowBrowserData {
        FlowBrowserData(model: model, catalog: catalog, zoneID: zoneID, agentName: agentName,
                        personaName: personaName, avatar: avatar, configurationTarget: configurationTarget, openPlace: openPlace)
    }

    /// Opens the place of a button beside a reason. Without it there are no such buttons.
    var openPlace: ((TroublePlace) -> Void)?

    var configurationTarget: ((String, String) -> (ConfigurationClient, ConfigurationModel.Agent)?)?

    private func copyCard(_ copy: LocatedFlow, style: FlowBrowserLayout.CopyStyle, layout: FlowBrowserLayout,
                          lookup: FlowLookup, search: PermissionSearch) -> MenuBox {
        layout.copy(copy, lookup: lookup, personaName: personaName, style: style, now: now,
                    showComputer: model.computers.count > 1, search: search, avatar: avatar) { [weak self] in
            guard let self else { return }
            browser.open(copy, from: self)
        }
    }

    private func selectTab(_ tab: FlowBrowserTab) {
        guard selectedTab != tab else { return }
        selectedTab = tab
        if tab == .templates { refreshCatalog() }
        scroll.setContentOffset(.zero, animated: false)
        refresh()
    }

    private func refreshCatalog() {
        guard shown, sceneState == .foregroundActive, templateRead == nil else { return }
        templateRead = Task { [weak self, catalog, model] in
            await catalog.refresh(model.computers)
            if !Task.isCancelled { self?.templateRead = nil }
        }
    }

    private func openGroup(_ group: FlowDisplayGroup) {
        openFlowPage(FlowGroupPage(group: group, browser: browser, clock: clock))
    }

    private func openTemplate(_ item: FlowCatalogIndex.Listed) {
        openFlowPage(FlowTemplatePage(item: item, browser: browser, clock: clock))
    }

    private func openRemoved(_ counts: [String: Int]) {
        let model = RemovedFlowsModel(computers: model.computers, counts: counts, older: model.older)
        openFlowPage(RemovedFlowsPage(model: model, browser: browser, clock: clock))
    }

    nonisolated static func membershipNote(computerName: String?) -> String {
        String(localized: .Flows.makeupFlowsIncomplete(computer: computerName))
    }

    private var emptyText: String {
        switch model.filter {
        case .none: model.showRemoved ? String(localized: .Flows.flowsNoneHere) : String(localized: .Flows.flowsNone)
        case .workspace: String(localized: .Flows.flowsNoneReachWorkspace)
        case .agent: String(localized: .Flows.flowsNoneReach)
        }
    }

}
