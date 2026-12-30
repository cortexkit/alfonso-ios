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

    var showComputers: Bool { model.computers.count > 1 }

    func lookup(now: Date) -> FlowLookup {
        FlowLookup(catalog: catalog.index(computers: model.computers), dates: FlowDateText(now: now, zoneID: zoneID()),
                   agentName: agentName)
    }

    func groups(lookup: FlowLookup, unfiltered: Bool = false, only id: FlowGroupID? = nil) -> [FlowDisplayGroup] {
        lookup.groups(locatedFlows(unfiltered: unfiltered).filter { id == nil || $0.group == id })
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

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        browser.model.setInView(true, page: ObjectIdentifier(self))
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        browser.model.setInView(false, page: ObjectIdentifier(self))
    }
}

final class FlowGroupPage: FlowChildPage {
    private let initial: FlowDisplayGroup
    private let catalogItem: FlowCatalogIndex.Listed?

    init(group: FlowDisplayGroup, browser: FlowBrowserData, clock: MenuPageClock,
         catalogItem: FlowCatalogIndex.Listed? = nil) {
        initial = group
        self.catalogItem = catalogItem
        super.init(browser: browser, clock: clock)
    }

    required init?(coder: NSCoder) { nil }
    override var sides: CGFloat { 18 }
    override var topPadding: CGFloat { 8 }
    override var bottomPadding: CGFloat { 40 }

    override func viewDidLoad() {
        super.viewDidLoad()
        setBar(initial.title)
        scroll.rowGap = 10
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let layout = FlowBrowserLayout(width: width, category: category)
        var empty = initial
        empty.copies = []
        let lookup = browser.lookup(now: now)
        let group = if let catalogItem {
            lookup.group(for: catalogItem, rows: browser.locatedFlows(unfiltered: true))
        } else {
            browser.groups(lookup: lookup, unfiltered: true, only: initial.id).first ?? empty
        }
        let badge = group.badge(personaName: browser.personaName).map { layout.badge($0, width: width) }
        let purpose = group.purpose.map { MenuBox.text($0, layout.bodyFont, PaperPalette.inkSoft, width: width) }
        let header = MenuBox.column([badge, purpose].compactMap { $0 }, gap: 8).inset(bottom: 8)
        let rows = group.copies.map { copy in
            layout.copy(copy, lookup: lookup, personaName: browser.personaName, style: .group, now: now,
                        showComputer: browser.showComputers, groupPurpose: group.purpose, avatar: browser.avatar) {
                [weak self] in
                guard let self else { return }
                browser.open(copy, from: self)
            }
        }
        return [header] + (rows.isEmpty ? [layout.note(String(localized: .Flows.flowsNone))] : rows)
    }
}

final class FlowTemplatePage: FlowChildPage {
    private let item: FlowCatalogIndex.Listed

    init(item: FlowCatalogIndex.Listed, browser: FlowBrowserData, clock: MenuPageClock) {
        self.item = item
        super.init(browser: browser, clock: clock)
    }

    required init?(coder: NSCoder) { nil }
    override var sides: CGFloat { 18 }
    override var topPadding: CGFloat { 8 }
    override var bottomPadding: CGFloat { 40 }

    override func viewDidLoad() {
        super.viewDidLoad()
        setBar(item.title)
        scroll.rowGap = 10
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let layout = FlowBrowserLayout(width: width, category: category)
        let template = item.template
        let lookup = browser.lookup(now: now)
        let group = lookup.group(for: item, rows: browser.locatedFlows(unfiltered: true))
        let monospace = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: PaperText.font(12, design: .monospaced),
                            compatibleWith: UITraitCollection(preferredContentSizeCategory: category))
        var rows: [MenuBox] = [.text(item.id, monospace, PaperPalette.inkSoft, width: width)]
        if let purpose = template.purpose { rows.append(.text(purpose, layout.bodyFont, PaperPalette.inkSoft, width: width)) }
        var facts: [(String, [AgentNameLine])] = []
        if !template.params.isEmpty {
            facts.append((String(localized: .Flows.flowTemplateAsks), template.params.map { AgentNameLine($0.title ?? $0.name) }))
        }
        facts.append((String(localized: .Flows.flowTemplateMakers), [AgentNameLine(FlowPresentation.makers(template.madeBy, personaName: browser.personaName))]))
        facts.append((String(localized: .Flows.flowVersionLabel), [AgentNameLine("\(template.version)")]))
        rows.append(layout.facts(facts))
        rows.append(.section(String(localized: .Flows.flowTemplateCopies(count: String(item.copies))), width: width, category: category, scales: true, header: true).inset(top: 5))
        for copy in group.copies.prefix(3) {
            rows.append(layout.copy(copy, lookup: lookup, personaName: browser.personaName, style: .preview, now: now,
                showComputer: browser.showComputers, groupPurpose: group.purpose, avatar: browser.avatar) { [weak self] in
                    guard let self else { return }
                    browser.open(copy, from: self)
                })
        }
        rows.append(.capsule(String(localized: .Flows.flowTemplateShow), font: layout.badgeFont, width: width, fullWidth: true) { [weak self] in
            guard let self else { return }
            openFlowPage(FlowGroupPage(group: group, browser: browser, clock: clock, catalogItem: item))
        })
        return rows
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
    override var sides: CGFloat { 18 }
    override var topPadding: CGFloat { 8 }
    override var bottomPadding: CGFloat { 40 }

    override func viewDidLoad() {
        super.viewDidLoad()
        setBar(String(localized: .Flows.flowsRemovedTitle))
        scroll.rowGap = 10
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
        let lookup = browser.lookup(now: now)
        let sections = model.sections
        footers.removeAll(keepingCapacity: true)
        var rows: [MenuBox] = []
        var y = topPadding
        func append(_ box: MenuBox) {
            rows.append(box)
            y += box.size.height + scroll.rowGap
        }
        for section in sections {
            if sections.count > 1 { append(layout.heading(section.name)) }
            for copy in section.rows {
                append(layout.copy(copy, lookup: lookup, personaName: browser.personaName, style: .removed, now: now,
                                   showComputer: false, avatar: browser.avatar) { [weak self] in
                    guard let self else { return }
                    browser.open(copy, from: self)
                })
            }
            if let footer = section.footer {
                if !section.failed && !section.loading { footers.append((section.id, y)) }
                append(layout.note(footer).inset(top: 4))
            }
            if section.unreadable > 0 {
                append(layout.note(FlowPresentation.unreadable(section.unreadable, computerName: section.name)))
            }
            if section.failed {
                append(Trouble(automations: section.causes, on: section.name).map {
                    TroubleView.box($0, look: .line(.footnote, PaperPalette.inkSoft), width: width, category: category,
                                    text: CauseText(now: now), open: browser.openPlace)
                } ?? layout.note(String(localized: .Flows.flowsUnread)))
                append(.capsule(String(localized: .Flows.tryAgain), font: layout.badgeFont, width: width) { [weak self] in self?.load(section.id) })
            } else if !section.started {
                append(.spinner(category: category))
            }
        }
        if rows.isEmpty { append(layout.note(String(localized: .Flows.flowsNoneHere))) }
        return rows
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
