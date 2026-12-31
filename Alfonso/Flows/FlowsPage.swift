import UIKit

/// An agent the Flows filter offers. Only its computer serves the flows that reach it.
struct FlowsAgentChoice: Identifiable, Equatable {
    let id: String
    let name: String
    let computerID: String?
}

/// The automations on the paired computers: what needs the person, then what runs, in one row for each kind. The shared rules say what
/// stands where (``AutomationRowMaker``), and this page draws it.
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
    private weak var templatesPage: AutomationTemplatesPage?
    private var query = ""
    private let places = AutomationPlaces()
    private lazy var controls = FlowBrowserControls { [weak self] in
        guard let self, query != $0 else { return }
        query = $0
        refresh()
    }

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
        model.reviews.fonsos = names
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
            templatesPage?.read()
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

    /// Everything that the page shows. A new minute draws nothing while it changes none of the words.
    private struct Shown: Equatable {
        var placeholder: Placeholder?
        var unreadReasons: [String: Trouble.Causes] = [:]
        var reviews: [AutomationReview] = []
        var notes: [FlowPresentation.ListNote] = []
        var cards: [AutomationCard] = []
        /// Why there are no rows.
        var empty: String?
        var below: [String] = []
        var filter: FlowsModel.Filter
        var filterTitle: String
        var workspaces: [FlowsModel.WorkspaceChoice]
        let query: String
        var pictures: [ObjectIdentifier?] = []
    }

    private var prepared: Shown?

    override func renderToken() -> MenuRenderToken {
        let shown = prepare()
        prepared = shown
        return MenuRenderToken(shown)
    }

    private func prepare() -> Shown {
        var shown = Shown(filter: model.filter, filterTitle: filterTitle, workspaces: model.workspaces, query: query)
        shown.placeholder = placeholder
        guard shown.placeholder == nil else {
            shown.unreadReasons = model.served.compactMapValues(\.causes)
            return shown
        }
        // The cards stand there under every filter: until the choice is made, none of that computer's automations runs.
        shown.reviews = model.computers.compactMap { model.reviews.open[$0.id] }
        shown.notes = notesAbove
        let rows = browser.locatedFlows(unfiltered: false), search = PermissionSearch(query)
        let maker = browser.rows(rows, now: now, places: places)
        if search.isEmpty {
            let removed = model.filter == .none && model.unfilteredOverviews.values.contains { ($0.removedCount ?? 0) > 0 }
            let main = maker.main(removed: removed, links: true)
            shown.cards = main.cards
            if main.isEmpty, !removed, model.unreadable.isEmpty { shown.empty = emptyText }
        } else {
            shown.cards = maker.foundCards(query)
            if shown.cards.isEmpty { shown.empty = String(localized: .Flows.flowsNoMatch(query: query)) }
        }
        shown.below = model.unreadable.map { FlowPresentation.unreadable($0.count, computerName: $0.computer.name) }
        if model.membershipUnavailable {
            let scope = model.computersInScope
            shown.below.append(Self.membershipNote(computerName: scope.count == 1 ? scope.first?.name : nil))
        }
        shown.pictures = browser.pictures(of: shown.cards)
        return shown
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let shown = prepared ?? prepare(), layout = FlowBrowserLayout(width: width, category: category)
        let height = controls.configure(layout: layout, query: query, filterTitle: shown.filterTitle,
                                        isFiltered: shown.filter != .none, menu: filterMenu())
        let tools = MenuBox(size: CGSize(width: width, height: height)) { [controls] in controls }
            .retainingView(for: "flow-browser-controls")
        if let placeholder = shown.placeholder { return [tools, placeholderBox(placeholder, width: width).inset(top: 118)] }
        var boxes = [tools, .empty(20)]
        for review in shown.reviews { boxes += [reviewCard(review, layout: layout), .empty(20)] }
        let causes = CauseText(now: now)
        for note in shown.notes {
            boxes += [layout.note(note.text).speaking(note.text, reason: note.reason, text: causes).inset(x: 4, width: width), .empty(12)]
        }
        // A heading comes next. So close to it, the last note would look like its first line.
        if !shown.notes.isEmpty { boxes.append(.empty(8)) }
        if let empty = shown.empty {
            boxes += [MenuBox.text(empty, layout.bodyFont, PaperPalette.inkSoft, width: width - 8).inset(x: 4, width: width), .empty(20)]
        }
        boxes += AutomationRowLayout(layout: layout, search: PermissionSearch(query), causes: browser.words(now: now).causes, avatar: avatar) {
            [weak self] in self?.open($0)
        }.boxes(shown.cards)
        return boxes + shown.below.flatMap { [layout.note($0).inset(x: 4, width: width), .empty(12)] }
    }

    /// How old the list is, and which computers it lacks.
    private var notesAbove: [FlowPresentation.ListNote] {
        var notes: [FlowPresentation.ListNote] = []
        if let checked = model.served.values.compactMap({ $0.overview?.asOfMs }).max(), checked > 0 {
            // An open watch would have said what changed since its last frame.
            let isCurrent = model.computersInScope.contains { model.watched.contains($0.id) && model.served[$0.id]?.overview != nil }
            let date = isCurrent ? now : Date(timeIntervalSince1970: Double(checked) / 1_000)
            if now.timeIntervalSince(date) >= CheckedTime.saysItsAge { notes.append(.init(text: CheckedTime.checked(date, now: now))) }
        }
        return notes + model.computersInScope.compactMap { computer in
            model.served[computer.id].flatMap {
                FlowPresentation.gap($0, computerName: computer.name, showComputer: model.computers.count > 1, now: now)
            }
        }
    }

    private func reviewCard(_ review: AutomationReview, layout: FlowBrowserLayout) -> MenuBox {
        let reviews = model.reviews, computer = review.computerID
        return AutomationReviewLayout(layout: layout).card(review, taps: .init(
            open: { [weak self] in self?.openReview($0, $1, on: computer) },
            press: { reviews.press($0, on: computer) }, checkAgain: { reviews.checkAgain(on: computer) }))
    }

    private func openReview(_ part: AutomationReview.Part, _ row: AutomationReview.Row, on computer: String) {
        let browser = browser, reviews = model.reviews
        reviews.openDetail(part, row, on: computer)
        openFlowPage(AutomationReviewPage(part, title: row.title, browser: browser, clock: clock, review: { reviews.open[computer] }) {
            browser.locatedFlows(unfiltered: true).filter { $0.computerID == computer && $0.held?.canGoOn == true }
        } notListed: { reviews.notListed($0, of: $1, on: computer) })
    }

    private var filterTitle: String {
        switch model.filter {
        case .none: String(localized: .Flows.flowEveryFonso)
        case let .agent(id, _): agentName(id) ?? id
        case let .workspace(id): name(ofWorkspace: model.workspaces.first { $0.id == id })
        }
    }

    private func name(ofWorkspace choice: FlowsModel.WorkspaceChoice?) -> String {
        FlowPresentation.displayText(choice?.name) ?? String(localized: .Flows.flowAWorkspace)
    }

    private func filterMenu() -> UIMenu {
        func option(_ title: String, _ choice: FlowsModel.Filter) -> UIAction {
            UIAction(title: title, state: model.filter == choice ? .on : .off) { [weak self] _ in
                self?.model.setFilter(choice)
                self?.refresh()
            }
        }
        let fonsos = [option(String(localized: .Flows.flowEveryFonso), .none)] + agents.map {
            option($0.name, .agent(id: $0.id, computerID: $0.computerID))
        }
        let workspaces = model.workspaces.map { option(name(ofWorkspace: $0), .workspace(id: $0.id)) }
        return UIMenu(children: [fonsos, workspaces].filter { !$0.isEmpty }.map { UIMenu(options: .displayInline, children: $0) })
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
                + [tryAgain(width) { [model] in Task { await model.refresh() } }]
        }
        return .column(content, gap: 12, centered: reasons.isEmpty, width: width)
    }

    private func tryAgain(_ width: CGFloat, perform: @escaping () -> Void) -> MenuBox {
        MenuBox.text(String(localized: .Flows.tryAgain), PaperText.font(15, weight: .semibold, design: .rounded), PaperPalette.ink, width: width)
            .action(String(localized: .Flows.tryAgain), perform: perform)
    }

    private var browser: FlowBrowserData {
        FlowBrowserData(model: model, catalog: catalog, zoneID: zoneID, agentName: agentName,
                        personaName: personaName, avatar: avatar, configurationTarget: configurationTarget, openPlace: openPlace,
                        isActive: { [weak self] in self?.sceneState == .foregroundActive })
    }

    /// Opens the place of a button beside a reason. Without it there are no such buttons.
    var openPlace: ((TroublePlace) -> Void)?

    var configurationTarget: ((String, String) -> (ConfigurationClient, ConfigurationModel.Agent)?)?

    private func refreshCatalog() {
        guard shown, sceneState == .foregroundActive, templateRead == nil else { return }
        templateRead = Task { [weak self, catalog, model] in
            await catalog.refresh(model.computers)
            if !Task.isCancelled { self?.templateRead = nil }
        }
    }

    private func open(_ target: AutomationRow.Target) {
        switch target {
        case .removed:
            let counts = model.unfilteredOverviews.compactMapValues(\.removedCount)
            openFlowPage(RemovedFlowsPage(model: RemovedFlowsModel(computers: model.computers, counts: counts, older: model.older),
                                          browser: browser, clock: clock))
        case .paused: openFlowPage(PausedAutomationsPage(browser: browser, clock: clock))
        case .templates:
            let page = AutomationTemplatesPage(browser: browser, clock: clock)
            templatesPage = page
            openFlowPage(page)
        case .kind, .automation, .template: browser.open(target, from: self)
        }
    }

    nonisolated static func membershipNote(computerName: String?) -> String {
        String(localized: .Flows.makeupFlowsIncomplete(computer: computerName))
    }

    private var emptyText: String {
        switch model.filter {
        case .none: String(localized: model.showRemoved ? .Flows.flowsNoneHere : .Flows.flowsNoneYet)
        case .workspace: String(localized: .Flows.flowsNoneReachWorkspace)
        case .agent: String(localized: .Flows.flowsNoneReach)
        }
    }

}
