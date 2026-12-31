import UIKit

@MainActor
struct FlowBrowserData {
    let model: FlowsModel
    let catalog: FlowCatalog
    let zoneID: () -> String?
    let agentName: (String) -> String?
    let personaName: (String) -> String
    let avatar: (String?) -> UIImage?
    var configurationTarget: ((String, String) -> (ConfigurationClient, ConfigurationModel.Agent)?)? = nil
    var openPlace: ((TroublePlace) -> Void)? = nil
    /// Whether the app is in front. Nothing is read in the background.
    var isActive: () -> Bool = { true }

    var showComputers: Bool { model.computers.count > 1 }

    func lookup(now: Date) -> FlowLookup {
        FlowLookup(catalog: catalog.index(computers: model.computers), dates: FlowDateText(now: now, zoneID: zoneID()),
                   agentName: agentName)
    }

    func words(now: Date) -> AutomationWords { AutomationWords(now: now, zoneID: zoneID()) }

    /// A page that draws often passes the rules that it keeps, so that they don't sort everything again each time.
    func rows(_ flows: [LocatedFlow], now: Date, places: AutomationPlaces? = nil) -> AutomationRowMaker {
        AutomationRowMaker(flows, lookup: lookup(now: now), now: now, zoneID: zoneID(), showsComputer: showComputers, places: places)
    }

    /// The pictures of the Fonsos in these rows. One can arrive after the page opened, and then its rows are drawn again.
    func pictures(of cards: [AutomationCard]) -> [ObjectIdentifier?] {
        var seen: Set<String> = []
        return cards.flatMap(\.rows).compactMap { row -> String? in
            guard case let .fonso(id?, _, _) = row.picture, seen.insert(id).inserted else { return nil }
            return id
        }.map { avatar($0).map(ObjectIdentifier.init) }
    }

    func open(_ target: AutomationRow.Target, from controller: MenuScrollPage) {
        switch target {
        case let .kind(id, title): controller.openFlowPage(AutomationKindPage(kind: id, title: title, browser: self, clock: controller.clock))
        case let .automation(id):
            guard let copy = locatedFlows(unfiltered: false).first(where: { $0.id == id })
                ?? locatedFlows(unfiltered: true).first(where: { $0.id == id }) else { return }
            open(copy, from: controller)
        case let .template(id):
            guard let item = catalog.index(computers: model.computers).listed.first(where: { $0.id == id }) else { return }
            controller.openFlowPage(FlowTemplatePage(item: item, browser: self, clock: controller.clock))
        case .paused, .removed, .templates: break
        }
    }

    func locatedFlows(unfiltered: Bool) -> [LocatedFlow] {
        model.computers.flatMap { computer -> [LocatedFlow] in
            let overview = unfiltered ? model.unfilteredOverviews[computer.id] : model.served[computer.id]?.overview
            return (overview?.flows ?? []).map {
                LocatedFlow(flow: $0, computerID: computer.id, computerName: computer.name, held: model.reviews.held[computer.id]?[$0.flowId])
            }
        }
    }

    func open(_ copy: LocatedFlow, from controller: MenuScrollPage) {
        guard copy.flow.opensDetails, controller.presentedViewController == nil,
              controller.view.window != nil else { return }
        let flow = copy.flow
        let lookup = lookup(now: controller.now)
        let sheet = FlowSheet(flow: flow, audience: lookup.audience(copy), computerName: copy.computerName,
            showsComputer: showComputers, ownerName: flow.owner.flatMap(agentName), agentName: agentName, creature: avatar,
            template: lookup.template(for: copy), personaName: personaName, zoneID: zoneID, showsClose: true,
            loadDetails: { try await model.details(flowID: flow.flowId, computerID: copy.computerID) },
            uninstall: { await model.uninstall(flowID: flow.flowId, computerID: copy.computerID) }, clock: controller.clock)
        sheet.controls = model.controls(flowID: flow.flowId, computerID: copy.computerID)
        if let computer = model.computers.first(where: { $0.id == copy.computerID }) {
            sheet.keyRoute = FlowKeyRoute(flowID: flow.flowId, computerID: computer.id, computerName: computer.name,
                client: computer.client, projectedQuery: flow.projected == true ? model.query(for: computer) : nil,
                binding: computer.keyBinding)
        }
        sheet.configurationTarget = { flow in
            guard let id = flow.owner ?? FlowPresentation.agentReached(flow) else { return nil }
            return configurationTarget?(id, copy.computerID)
        }
        if let openPlace {
            sheet.openPlace = { [weak controller] place in controller?.dismiss(animated: true) { openPlace(place) } }
        }
        PaperSheetStyle.apply(to: sheet)
        controller.present(sheet, animated: true)
    }
}

extension MenuScrollPage {
    func openFlowPage(_ page: MenuScrollPage) {
        guard presentedViewController == nil, view.window != nil else { return }
        view.endEditing(true)
        if let navigationController {
            page.close = { [weak page, weak navigationController] in
                guard navigationController?.topViewController === page else { return }
                navigationController?.popViewController(animated: true)
            }
            navigationController.pushViewController(page, animated: true)
        } else {
            page.close = { [weak page] in page?.dismiss(animated: true) }
            page.modalPresentationStyle = .fullScreen
            present(page, animated: true)
        }
    }
}

/// A page that the list opens. The list goes on being watched under it.
class FlowChildPage: MenuScrollPage {
    let browser: FlowBrowserData

    init(browser: FlowBrowserData, clock: MenuPageClock) {
        self.browser = browser
        super.init(clock: clock, cadence: .minuteBoundary)
    }

    required init?(coder: NSCoder) { nil }
    override var reusesTextMeasurements: Bool { true }
    override var sides: CGFloat { 18 }
    override var topPadding: CGFloat { 8 }
    override var bottomPadding: CGFloat { 40 }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        browser.model.setInView(true, page: ObjectIdentifier(self))
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        browser.model.setInView(false, page: ObjectIdentifier(self))
    }

    func open(_ target: AutomationRow.Target) { browser.open(target, from: self) }

    func boxes(_ cards: [AutomationCard], _ layout: FlowBrowserLayout) -> [MenuBox] {
        AutomationRowLayout(layout: layout, causes: browser.words(now: now).causes, avatar: browser.avatar) { [weak self] in self?.open($0) }.boxes(cards)
    }
}

/// A page whose rows are values, so that a new minute draws nothing while it changes none of its words.
class AutomationCardsPage: FlowChildPage {
    struct Shown: Equatable {
        var about: String?
        var cards: [AutomationCard] = []
        /// Stands there in the place of rows.
        var empty: String?
        var isOpen = false
        var pictures: [ObjectIdentifier?] = []
    }

    private var prepared: Shown?
    /// The whole description is shown.
    private var isOpen = false
    let places = AutomationPlaces()

    func prepare() -> Shown { Shown() }

    final override func renderToken() -> MenuRenderToken {
        var shown = prepare()
        shown.isOpen = isOpen
        shown.pictures = browser.pictures(of: shown.cards)
        prepared = shown
        return MenuRenderToken(shown)
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let shown = prepared ?? prepare(), layout = FlowBrowserLayout(width: width, category: category)
        var boxes: [MenuBox] = []
        if let about = shown.about {
            boxes += [layout.folded(about, isOpen: shown.isOpen) { [weak self] in
                self?.isOpen = true
                self?.refresh()
            }, .empty(18)]
        }
        if let empty = shown.empty { boxes.append(layout.note(empty).inset(x: 4, width: width)) }
        return boxes + self.boxes(shown.cards, layout)
    }
}

/// The automations of one kind.
final class AutomationKindPage: AutomationCardsPage {
    private let kind: String
    private let name: String
    /// Those that a filter leaves out, too: a template's page speaks of all that were made from it.
    private let everywhere: Bool

    init(kind: String, title: String, everywhere: Bool = false, browser: FlowBrowserData, clock: MenuPageClock) {
        self.kind = kind
        name = title
        self.everywhere = everywhere
        super.init(browser: browser, clock: clock)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        setBar(name)
    }

    override func prepare() -> Shown {
        guard let kind = browser.rows(browser.locatedFlows(unfiltered: everywhere), now: now, places: places).kind(kind) else {
            return Shown(empty: String(localized: .Flows.flowsNoneHere))
        }
        return Shown(about: kind.about, cards: kind.cards)
    }
}

final class PausedAutomationsPage: AutomationCardsPage {
    override func viewDidLoad() {
        super.viewDidLoad()
        setBar(String(localized: .Flows.flowsPausedTitle))
    }

    override func prepare() -> Shown {
        let cards = browser.rows(browser.locatedFlows(unfiltered: false), now: now, places: places).pausedCards
        return Shown(cards: cards, empty: cards.isEmpty ? String(localized: .Flows.flowsNoneHere) : nil)
    }
}

/// What Fonsos can set up: the templates of all computers.
final class AutomationTemplatesPage: FlowChildPage {
    private var reading: Task<Void, Never>?

    override func viewDidLoad() {
        super.viewDidLoad()
        setBar(String(localized: .Flows.flowsCanSetUp))
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        read()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        reading?.cancel()
        reading = nil
    }

    func read() {
        guard browser.isActive(), reading == nil else { return }
        reading = Task { [weak self, browser] in
            await browser.catalog.refresh(browser.model.computers)
            if !Task.isCancelled { self?.reading = nil }
        }
    }

    private func tryAgain() {
        // Another computer may keep the reading open for long.
        reading?.cancel()
        reading = nil
        read()
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let layout = FlowBrowserLayout(width: width, category: category), catalog = browser.catalog, computers = browser.model.computers
        let rows = catalog.index(computers: computers).listed.map { item in
            AutomationRow(target: .template(item.id), picture: .icon(item.template.icon), title: item.title,
                          small: AutomationFacts.line(item.template.summary, purpose: item.template.purpose),
                          trailing: SentenceValues().count(item.copies))
        }
        func names(_ entry: FlowCatalog.Entry?) -> [String] { catalog.names(entry, computers: computers, answered: browser.model.answeredComputers) }
        func note(_ text: String) -> [MenuBox] { [layout.note(text).inset(x: 4, width: width), .empty(12)] }
        var boxes = rows.isEmpty ? [] : self.boxes([AutomationCard(rows: rows)], layout)
        if rows.isEmpty {
            if !names(nil).isEmpty {
                let words = MenuBox.text(String(localized: .Flows.flowsReadingTemplates), layout.metaFont, PaperPalette.inkSoft, width: width)
                return [.column([.spinner(category: category), words], gap: 12, centered: true, width: width).inset(top: 118)]
            }
            if catalog.entries.values.contains(where: { if case .available = $0 { true } else { false } }) {
                boxes += note(String(localized: .Flows.flowsNoTemplates))
            }
        }
        boxes += names(.unavailable).flatMap { note(String(localized: .Flows.flowNoteNoTemplates(computer: $0))) }
        let unread = names(.failed)
        boxes += unread.flatMap { note(String(localized: .Flows.flowsTemplatesUnread(computer: $0))) }
        if !unread.isEmpty {
            boxes.append(.capsule(String(localized: .Flows.tryAgain), font: layout.badgeFont, width: width) { [weak self] in self?.tryAgain() })
        }
        return boxes
    }
}

final class FlowTemplatePage: FlowChildPage {
    private let item: FlowCatalogIndex.Listed
    private let places = AutomationPlaces()

    init(item: FlowCatalogIndex.Listed, browser: FlowBrowserData, clock: MenuPageClock) {
        self.item = item
        super.init(browser: browser, clock: clock)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        setBar(item.title)
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let layout = FlowBrowserLayout(width: width, category: category)
        let template = item.template
        let copies = browser.rows(browser.locatedFlows(unfiltered: true), now: now, places: places).kind(item.id)
        var boxes: [MenuBox] = []
        if let purpose = template.purpose {
            boxes += [.text(purpose, layout.bodyFont, PaperPalette.inkSoft, width: width - 8).inset(x: 4, width: width), .empty(18)]
        }
        var facts: [(String, [AgentNameLine])] = []
        if !template.params.isEmpty {
            facts.append((String(localized: .Flows.flowTemplateAsks), template.params.map { AgentNameLine($0.title ?? $0.name) }))
        }
        facts.append((String(localized: .Flows.flowTemplateMakers), [AgentNameLine(FlowPresentation.makers(template.madeBy, personaName: browser.personaName))]))
        facts.append((String(localized: .Flows.flowVersionLabel), [AgentNameLine("\(template.version)")]))
        boxes += [layout.facts(facts), .empty(20)]
        boxes.append(layout.section(String(localized: .Flows.flowTemplateCopies(count: String(item.copies)))))
        if let copies, !copies.first.isEmpty { boxes += self.boxes([AutomationCard(rows: copies.first)], layout) }
        boxes += [.capsule(String(localized: .Flows.flowTemplateShow), font: layout.badgeFont, width: width, fullWidth: true) { [weak self] in
            guard let self else { return }
            openFlowPage(AutomationKindPage(kind: item.id, title: item.title, everywhere: true, browser: browser, clock: clock))
        }, .empty(16), layout.identifier(item.id)]
        return boxes
    }
}

final class RemovedFlowsPage: FlowChildPage, UIScrollViewDelegate {
    private let model: RemovedFlowsModel
    private var pages: [String: Task<Void, Never>] = [:]
    private var firstPages: Task<Void, Never>?
    private var footers: [(id: String, y: CGFloat)] = []

    init(model: RemovedFlowsModel, browser: FlowBrowserData, clock: MenuPageClock) {
        self.model = model
        super.init(browser: browser, clock: clock)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        setBar(String(localized: .Flows.flowsRemovedTitle))
        scroll.delegate = self
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        guard firstPages == nil else { return }
        firstPages = Task { [weak self, model] in
            await model.loadFirstPages()
            if !Task.isCancelled { self?.firstPages = nil }
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        firstPages?.cancel()
        firstPages = nil
        for read in pages.values { read.cancel() }
        pages.removeAll()
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let layout = FlowBrowserLayout(width: width, category: category)
        let lookup = browser.lookup(now: now), maker = browser.rows([], now: now)
        let sections = model.sections
        footers.removeAll(keepingCapacity: true)
        var rows: [MenuBox] = []
        var y = topPadding
        func append(_ box: MenuBox) {
            rows.append(box)
            y += box.size.height
        }
        for section in sections {
            if sections.count > 1 { append(layout.heading(section.name).inset(x: 4, bottom: 8, width: width)) }
            if !section.rows.isEmpty { boxes([AutomationCard(rows: section.rows.map { maker.removed($0, lookup: lookup) })], layout).forEach(append) }
            if let footer = section.footer {
                if !section.failed && !section.loading { footers.append((section.id, y)) }
                append(layout.note(footer).inset(x: 4, bottom: 14, width: width))
            }
            if section.unreadable > 0 {
                append(layout.note(FlowPresentation.unreadable(section.unreadable, computerName: section.name)).inset(x: 4, bottom: 14, width: width))
            }
            if section.failed {
                append(Trouble(automations: section.causes, on: section.name).map {
                    TroubleView.box($0, look: .line(.footnote, PaperPalette.inkSoft), width: width, category: category,
                                    text: CauseText(now: now), open: browser.openPlace)
                } ?? layout.note(String(localized: .Flows.flowsUnread)))
                append(MenuBox.capsule(String(localized: .Flows.tryAgain), font: layout.badgeFont, width: width) { [weak self] in self?.load(section.id) }
                    .inset(top: 10, bottom: 14))
            } else if !section.started {
                append(.spinner(category: category))
            }
        }
        if rows.isEmpty { append(layout.note(String(localized: .Flows.flowsNoneHere))) }
        return rows
    }

    /// A removed one stands in none of the lists that the other pages open their rows from.
    override func open(_ target: AutomationRow.Target) {
        guard case let .automation(id) = target, let row = model.sections.lazy.flatMap(\.rows).first(where: { $0.id == id }) else { return }
        browser.open(row, from: self)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard view.window != nil, scrollView.contentOffset.y > 0 else { return }
        let top = scrollView.contentOffset.y
        let bottom = top + scrollView.bounds.height - scrollView.adjustedContentInset.bottom
        for (id, y) in footers where y >= top - 40 && y <= bottom + 32 { load(id) }
    }

    private func load(_ id: String) {
        guard pages[id] == nil else { return }
        pages[id] = Task { [weak self, model] in
            await model.loadPage(id)
            if !Task.isCancelled { self?.pages[id] = nil }
        }
    }
}
