import UIKit

extension FlowPresentation.Tone {
    var color: UIColor {
        switch self {
        case .working: PaperPalette.moss
        case .attention: PaperPalette.amber
        case .problem: PaperPalette.brick
        case .paused, .removed: PaperPalette.inkFaint
        case .other: PaperPalette.inkSoft
        }
    }
}

@MainActor
enum FlowRow {
    static var meta: UIFont { PaperText.font(12, weight: .medium, design: .rounded, monoDigits: true) }

    static func box(flow: FlowSummary, audience: String, lastRun: String, computerName: String? = nil, width: CGFloat,
                    open: @escaping () -> Void) -> MenuBox {
        let tone = FlowPresentation.tone(flow.state)
        let arrow = MenuBox.icon("chevron.right", size: 12, weight: .semibold)
        let inner = width - 32 - 8 - 36 - arrow.size.width
        let title = MenuBox.text(flow.title, PaperText.font(16, weight: .semibold, design: .rounded),
                                 tone == .removed ? PaperPalette.inkSoft : PaperPalette.ink, width: inner, lines: 2)
        var lines = [title]
        var copy = [flow.title]
        if let purpose = trimmed(flow.purpose) {
            lines.append(.text(purpose, PaperText.font(14), PaperPalette.inkSoft, width: inner, lines: 2))
            copy.append(purpose)
        }
        let state = FlowPresentation.stateLabel(flow.state)
        let status = MenuBox.text(state, meta, tone.color, width: inner)
        let bullet = MenuBox.text("·", meta, PaperPalette.inkFaint, width: inner)
        let reaches = MenuBox.text(audience, meta, PaperPalette.inkFaint,
                                   width: inner - status.size.width - bullet.size.width - 10, lines: 1, middle: true)
        lines.append(.line([status, bullet, reaches], gap: 5))
        lines.append(.text(lastRun, meta, flow.lastRun?.outcome == "failed" ? PaperPalette.brick : PaperPalette.inkFaint, width: inner))
        copy += [state, "·", audience, lastRun]
        if let hold = flow.installHold {
            let line = FlowPresentation.holdLine(hold, computerName: computerName)
            lines.append(.text(line, meta, PaperPalette.inkFaint, width: inner))
            copy.append(line)
        }
        let text = MenuBox.column(lines, gap: 4)
        let dot = MenuBox.dot(8, color: tone.color)
        return MenuBox.positioned([(dot, CGPoint(x: 16, y: 20)), (text, CGPoint(x: 36, y: 13)),
                                   (arrow, CGPoint(x: width - 16 - arrow.size.width, y: 18))],
                                  width: width, height: text.size.height + 26).action(copy.joined(separator: ", "), perform: open)
    }

    static func separated(_ boxes: [MenuBox], width: CGFloat, dividerInset: CGFloat = 36) -> [MenuBox] {
        let pixel = 1 / max(1, UITraitCollection.current.displayScale)
        let divider = MenuBox(size: CGSize(width: width - dividerInset, height: pixel)) {
            let line = UIView()
            line.backgroundColor = PaperPalette.hairline
            return line
        }.inset(x: dividerInset, width: width)
        return boxes.enumerated().map { index, box in
            index == 0 ? box : .column([divider, box], gap: 0)
        }
    }

    static func card(_ boxes: [MenuBox], width: CGFloat, radius: CGFloat = 22, dividerInset: CGFloat = 36) -> MenuBox {
        .column(separated(boxes, width: width, dividerInset: dividerInset), gap: 0, width: width).card(.warm(radius: radius))
    }

    nonisolated static func trimmed(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }
}

/// One automation: what it is, what holds it up, three facts and how its runs went. Its runs one by one and everything technical are
/// pages of their own behind it (`FlowSheetPages.swift`). The list's row stays visible while the details are read.
final class FlowSheet: MenuScrollPage {
    private struct RenderToken: Equatable {
        let summary: FlowSummary
        let details: FlowDetails?
        let buttons: [FlowAction]
        let underway: FlowAction?
        let switchNotice: FlowActionLedger.Notice?
        let keyNotice: String?
        let keyNeedsVisible: [FlowKeyNeed]
        let keyBindingIsLive: Bool
        let loadFailed: Bool
        let loadCauses: Trouble.Causes?
        let outcome: FlowUninstallOutcome?
        let manifestOpen: Bool
        let purposeOpen: Bool
        let ages: [String]
        let zone: String?
        let minute: Double
        let creatures: [ObjectIdentifier?]
    }

    private let flow: FlowSummary
    private let audience: String
    private let computerName: String?
    private let showsComputer: Bool
    private let ownerName: String?
    private let agentName: (String) -> String?
    private let creature: (String) -> UIImage?
    private let template: FlowTemplate?
    private let personaName: (String) -> String
    private let zoneID: () -> String?
    private let showsClose: Bool
    private let loadDetails: () async throws -> FlowDetails
    private let uninstall: (() async -> FlowUninstallOutcome)?
    private var details: FlowDetails?
    private var loadFailed = false
    /// Why the details couldn't be read, if the computer has said it.
    private var loadCauses: Trouble.Causes?
    private var uninstalling = false
    private var outcome: FlowUninstallOutcome?
    private var manifestOpen = false
    private var purposeOpen = false
    /// The page of runs or details that lies over this one.
    private weak var part: FlowSheetPart?
    private var read: Task<Void, Never>?
    private var readAgain: Task<Void, Never>?
    private var lastRead: ContinuousClock.Instant?
    /// The newest description of the flow, from its details or from a list,
    /// and the ledger's moment when it was asked for.
    private var latest: (flow: FlowSummary, asked: Int)?
    private var seenRow: FlowSummary?
    /// What the details were last read again for, so one change starts one read.
    private var readFor: DetailsStamp?
    private var openingKey: Task<Void, Never>?
    private weak var keyForm: KeyPage?
    private var keyStatusMissing = false
    private var withdrawnNeed: FlowKeyNeed?
    private var keyNotice: String?
    var keyRoute: FlowKeyRoute?
    /// The model's side of the buttons. Without it, as in fixtures, the page
    /// can only uninstall.
    var controls: FlowControls? { didSet { seenRow = controls?.row() } }
    var onDismiss: (() -> Void)?
    /// Opens a place where the person can do something about a reason. It has to close this sheet first.
    var openPlace: ((TroublePlace) -> Void)?
    var configurationTarget: ((FlowSummary) -> (ConfigurationClient, ConfigurationModel.Agent)?)?

    init(flow: FlowSummary, audience: String, computerName: String? = nil, showsComputer: Bool = true,
         ownerName: String? = nil, agentName: @escaping (String) -> String? = { _ in nil },
         creature: @escaping (String) -> UIImage? = { _ in nil },
         template: FlowTemplate? = nil, personaName: @escaping (String) -> String = { $0 },
         zoneID: @escaping () -> String? = { nil }, showsClose: Bool = false,
         loadDetails: @escaping () async throws -> FlowDetails, uninstall: (() async -> FlowUninstallOutcome)?,
         clock: MenuPageClock = MenuPageClock()) {
        self.flow = flow
        self.audience = audience
        self.computerName = computerName
        self.showsComputer = showsComputer
        self.ownerName = ownerName
        self.agentName = agentName
        self.creature = creature
        self.template = template
        self.personaName = personaName
        self.zoneID = zoneID
        self.showsClose = showsClose
        self.loadDetails = loadDetails
        self.uninstall = uninstall
        super.init(clock: clock, cadence: .minuteBoundary)
    }

    required init?(coder: NSCoder) { nil }
    override var sides: CGFloat { 18 }
    override var topPadding: CGFloat { 26 }
    override var bottomPadding: CGFloat { 40 }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        load()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        read?.cancel()
        read = nil
        readAgain?.cancel()
        readAgain = nil
        openingKey?.cancel()
        openingKey = nil
        guard isBeingDismissed || presentingViewController == nil else { return }
        controls?.forgetNotice()
        let callback = onDismiss
        onDismiss = nil
        callback?()
    }

    private var summary: FlowSummary {
        let (flow, asked) = latest ?? (flow, 0)
        return controls?.corrected(flow, asked: asked) ?? flow
    }
    private var underway: FlowAction? { uninstalling ? .uninstall : controls?.underway }
    private var offered: [FlowAction] {
        guard !isRemoved else { return [] }
        // An older computer doesn't say what it allows, and would put a persona's flow back.
        if summary.allowedActions == nil, summary.persona != nil { return [] }
        let offered = controls?.offered(summary) ?? [.uninstall]
        return uninstall == nil ? offered.filter { $0 != .uninstall } : offered
    }
    /// Pause or Resume, then Uninstall. A list can already show the new state
    /// while the answer is still awaited; the button that was tapped stays
    /// until then.
    private var shownButtons: [FlowAction] {
        let change = [underway, offered.first].compactMap { $0 }.first { $0 != .uninstall }
        return [change].compactMap { $0 } + offered.filter { $0 == .uninstall }
    }
    private var visibleKeyNeeds: [FlowKeyNeed] {
        guard let route = keyRoute, !isRemoved, !keyStatusMissing else { return [] }
        return summary.keyNeeds.filter { withdrawnNeed?.matches($0) != true || !route.namesVault($0.vault) }
    }
    private var isRemoved: Bool { outcome?.changedTheList == true || summary.state == FlowState.removed }
    /// Which rows need new details: a finished run, another version or another state.
    private struct DetailsStamp: Equatable {
        let state: String
        let version: Int?
        let lastRun: FlowLastRun?

        init(_ flow: FlowSummary) { (state, version, lastRun) = (flow.state, flow.version, flow.lastRun) }
    }

    /// Runs whenever the model's lists change, since drawing the page reads them.
    override func refresh() {
        followRow()
        super.refresh()
        part?.refresh()
    }

    private func followRow() {
        guard let controls else { return }
        if let row = controls.row(), row != seenRow {
            seenRow = row
            latest = (row, controls.moment)
        }
        let stamp = DetailsStamp(summary)
        guard let details, stamp != DetailsStamp(details.flow), stamp != readFor, readAgain == nil,
              viewIfLoaded?.window != nil else { return }
        readFor = stamp
        readAgain = Task { [weak self] in
            // A flow that runs all the time must not have its details read all the time.
            if let last = self?.lastRead { try? await Task.sleep(until: last + .seconds(3)) }
            await self?.read?.value
            guard !Task.isCancelled else { return }
            self?.readAgain = nil
            self?.load()
        }
    }

    private var dates: FlowDateText { FlowDateText(now: now, zoneID: zoneID()) }
    private var words: AutomationWords { AutomationWords(now: now, zoneID: zoneID()) }
    /// The Fonso the audience names. The audience was worded from the flow the page opened with.
    private var audienceAgent: String? {
        audience == FlowPresentation.thisAgent ? nil : FlowPresentation.agentReached(flow)
    }
    private var displayName: String { FlowPresentation.name(summary, template: template, dates: dates) }

    override func renderToken() -> MenuRenderToken {
        let times = [summary.lastRun?.atMs].compactMap(\.self) + (details?.runs.compactMap { $0.endedAtMs ?? $0.admittedAtMs } ?? [])
            + (details?.installs.compactMap { $0.decidedAtMs ?? $0.requestedAtMs } ?? [])
        // A creature can arrive after the page opened, so it counts as a change to redraw for.
        let named = [audienceAgent, summary.owner, summary.madeBy?.agentID] + (details?.installs.map(\.requestedBy) ?? [])
        return MenuRenderToken(RenderToken(summary: summary, details: details, buttons: shownButtons, underway: underway,
            switchNotice: controls?.notice, keyNotice: keyNotice, keyNeedsVisible: visibleKeyNeeds,
            keyBindingIsLive: keyRoute?.bindingIsLive == true, loadFailed: loadFailed,
            loadCauses: loadCauses, outcome: outcome, manifestOpen: manifestOpen, purposeOpen: purposeOpen,
            ages: times.map { FlowPresentation.age(of: $0, now: now) }, zone: zoneID(), minute: floor(now.timeIntervalSince1970 / 60),
            creatures: named.map { $0.flatMap(creature).map(ObjectIdentifier.init) }))
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let layout = FlowBrowserLayout(width: width, category: category)
        var boxes = header(layout)
        // What holds it up and the way out come before every fact.
        let reasons = reasons(layout)
        if !reasons.isEmpty { boxes += [.column(reasons, gap: 10, width: width), .empty(18)] }
        boxes += [facts(layout), .empty(20)]
        boxes += runs(layout)
        if let buttons = buttons(layout) { boxes += [buttons, .empty(14)] }
        if summary.persona?.off != true, let settings = settingsLink(layout) { boxes.append(settings) }
        let title = String(localized: .Flows.flowDetails)
        let arrow = MenuBox.icon("chevron.right", size: 10, weight: .semibold, color: PaperPalette.inkSoft)
        let link = MenuBox.line([.text(title, layout.smallFont, PaperPalette.inkSoft, width: width - 24), arrow], gap: 5)
        let padding = max(0, (44 - link.size.height) / 2)
        boxes.append(link.inset(x: 4, top: padding, bottom: padding).action(title) { [weak self] in self?.open(.details) })
        return boxes
    }

    /// The settings are where the person turns an automation of a persona off and on.
    private func settingsLink(_ layout: FlowBrowserLayout) -> MenuBox? {
        guard let persona = summary.persona, let (client, target) = configurationTarget?(summary) else { return nil }
        let title = String(localized: .Flows.flowOpenSettings(name: target.name))
        let link = MenuBox.text(title, layout.bodyFont, PaperPalette.info, width: layout.width - 8)
        let padding = max(0, (44 - link.size.height) / 2)
        return link.inset(x: 4, top: padding, bottom: padding, width: layout.width).action(title) { [weak self] in
            self?.openConfiguration(client, target: target, persona: persona)
        }
    }

    private func open(_ kind: FlowSheetPart.Kind) {
        guard presentedViewController == nil, view.window != nil else { return }
        let page = FlowSheetPart(kind, clock: clock, token: { [weak self] in self?.renderToken() }) { [weak self] layout in
            guard let self else { return [] }
            return kind == .runs ? runPage(layout) : detailPage(layout)
        }
        page.close = { [weak page] in page?.dismiss(animated: true) }
        PaperSheetStyle.apply(to: page)
        part = page
        present(page, animated: true)
    }

    private func openConfiguration(_ client: ConfigurationClient, target: ConfigurationModel.Agent, persona: FlowPersona) {
        let currentTarget = { [weak self] in self.flatMap { $0.configurationTarget?($0.summary) } }
        guard presentedViewController == nil, ConfigurationModel.TargetBinding(client, target).matches(currentTarget()) else { return }
        var target = target
        target.persona = persona.title
        ConfigurationPage.open(.init(client: client, agent: target, currentTarget: currentTarget),
                               from: self, initialTab: .flows, flowZoneID: zoneID)
    }

    private func header(_ layout: FlowBrowserLayout) -> [MenuBox] {
        let width = layout.width, value = summary
        let font = layout.font(21, .title2, weight: .bold)
        let title = MenuBox.text(displayName, font, PaperPalette.ink, width: width - 4 - (showsClose ? 56 : 0), header: true)
        let tone = if value.persona?.off == true { PaperPalette.inkFaint }
            else if FlowPresentation.isWaiting(value) { PaperPalette.amber }
            else if value.state == FlowState.enabled, value.lastRun?.outcome == "failed" { PaperPalette.brick }
            else { FlowPresentation.tone(value.state).color }
        let state = AgentNameLine.write(agentName: agentName) { names in
            FlowPresentation.stateAndRun(value, audience: names.mark(audience, as: audienceAgent), agentName: names.name, now: now)
        }
        // Beside the round button where the name has one line only.
        let room = width - 8 - (showsClose && title.size.height < 34 ? 52 : 0)
        let status = MenuBox.line([.dot(8, color: tone), layout.meta(state, font: layout.font(14, .subheadline), width: room - 15, creature: creature)], gap: 7)
        var pieces = [(title, CGPoint(x: 4, y: 0))]
        var height = title.size.height
        if showsClose {
            let side: CGFloat = 44
            let close = MenuBox.icon("xmark", size: 14, weight: .semibold, color: PaperPalette.ink)
            let round = MenuBox.positioned([(close, CGPoint(x: (side - close.size.width) / 2, y: (side - close.size.height) / 2))], width: side, height: side)
                .card(.warm(radius: side / 2)).action(String(localized: .Flows.verifyClose)) { [weak self] in self?.dismiss(animated: true) }
            pieces.append((round, CGPoint(x: width - side + 2, y: -6)))
            height = max(height, side - 6)
        }
        // The state goes right below the name, also where the round button is taller than one line of it.
        pieces.append((status, CGPoint(x: 4, y: title.size.height + 5)))
        var boxes = [MenuBox.positioned(pieces, width: width, height: max(height, title.size.height + 5 + status.size.height)), .empty(14)]
        if let purpose = FlowRow.trimmed(FlowPresentation.purposeBelowTitle(value)) {
            boxes += [layout.folded(purpose, isOpen: purposeOpen) { [weak self] in
                self?.purposeOpen = true
                self?.refresh()
            }, .empty(16)]
        }
        return boxes
    }

    /// What holds it up, each with its button.
    private func reasons(_ layout: FlowBrowserLayout) -> [MenuBox] {
        let value = summary, inner = layout.width - 8
        func line(_ text: String, _ color: UIColor = PaperPalette.inkSoft) -> MenuBox {
            .text(text, layout.smallFont, color, width: inner)
        }
        var items: [MenuBox] = []
        if let hold = value.installHold { items.append(line(FlowPresentation.holdDetail(hold, computerName: computerName))) }
        if let held = controls?.held() {
            items.append(line([held.label, held.reason].compactMap(\.self).joined(separator: "\n")))
        } else if let ended = value.endedBecause(on: computerName) {
            items.append(line(ended))
        } else if let trouble = value.trouble(on: computerName) {
            items.append(reason(trouble, PaperPalette.inkSoft, width: inner, category: layout.category))
        } else if let moved = AgentNameLine.writeIfAny(agentName: agentName, { names in
            FlowPresentation.movedDetail(value, computerName: computerName, agentName: names.name)
        }) { items.append(layout.meta(moved, font: layout.smallFont, width: inner, creature: creature)) }
        if !isRemoved, let update = FlowPresentation.updateNotice(value, namesVersion: false) {
            items.append(line(update.text, update.tone == .warning ? PaperPalette.warning : PaperPalette.brick))
        }
        items = items.map { $0.inset(x: 4, width: layout.width) }
        if let keys = keyRows(layout) { items.append(keys) }
        if value.persona?.off == true, let settings = settingsLink(layout) { items.append(settings) }
        return items
    }

    private func facts(_ layout: FlowBrowserLayout) -> MenuBox {
        let summary = summary
        // What an automation of a Fonso does is wake it. For several, the word is wider.
        let reaches: LocalizedStringResource = FlowPresentation.agentReached(flow) == nil ? .Flows.flowReaches : .Flows.flowWakes
        var facts = [(String(localized: reaches), [AgentNameLine(name: audience, agentID: audienceAgent)])]
        if let trigger = FlowPresentation.scheduleText(summary, dates: dates) {
            facts.append((String(localized: .Flows.flowWhen), [AgentNameLine(trigger)]))
        }
        if let maker = AgentNameLine.writeIfAny(agentName: named, { names in
            FlowPresentation.setUpBy(summary, personaName: personaName, agentName: names.name)
        }) { facts.append((String(localized: .Flows.flowSetUpBy), [maker])) }
        if let computerName, showsComputer { facts.append((String(localized: .Flows.flowComputer), [AgentNameLine(computerName)])) }
        return layout.facts(facts, creature: creature)
    }

    private func named(_ agentID: String) -> String? {
        agentID == summary.owner ? ownerName ?? agentName(agentID) : agentName(agentID)
    }

    /// The version, where it came from and what became of its updates.
    private func detailFacts(_ layout: FlowBrowserLayout) -> MenuBox? {
        var facts: [(String, [AgentNameLine])] = []
        if let origin = AgentNameLine.writeIfAny(agentName: named, { names in
            FlowPresentation.cameFrom(summary, template: template, personaName: personaName, agentName: names.name,
                                      installs: details?.installs ?? [], dates: dates)
        }) { facts.append((String(localized: .Flows.flowCameFrom), [origin])) }
        if let stop = FlowPresentation.stopText(summary) { facts.append((String(localized: .Flows.flowStops), [AgentNameLine(stop)])) }
        if isRemoved {
            if let version = summary.version { facts.append((String(localized: .Flows.flowVersionLabel), [AgentNameLine("\(version)")])) }
            return facts.isEmpty ? nil : layout.facts(facts, creature: creature)
        }
        let version = FlowPresentation.currentVersion(summary), update = FlowPresentation.updateNotice(summary)
        guard !facts.isEmpty || version != nil || update != nil else { return nil }
        return layout.facts(facts, currentVersion: version, update: update, creature: creature)
    }

    /// Everything that only somebody asks for who looks after the automation itself.
    private func detailPage(_ layout: FlowBrowserLayout) -> [MenuBox] {
        let width = layout.width
        var sections = [detailFacts(layout), layout.identifier(summary.flowId)].compactMap(\.self)
        // Where the settings open, they say it themselves.
        if let persona = summary.persona, configurationTarget?(summary) == nil {
            let module = ModuleNames.name(for: persona.module ?? "prefrontal")
            sections.append(layout.note(String(localized: .Flows.flowKeptBy(module: module))).inset(x: 4, width: width))
        }
        if let changes = details?.changes { sections.append(authorText(String(localized: .Flows.flowHeadChanges), changes, layout)) }
        if let explanation = details?.explanation { sections.append(authorText(String(localized: .Flows.flowHeadExplanation), explanation, layout)) }
        if let installs = details?.installs, !installs.isEmpty {
            sections.append(.column([section(String(localized: .Flows.flowHeadInstalls), layout),
                FlowRow.card(installs.map { installRow($0, width) }, width: width, radius: 18, dividerInset: 0)], gap: 10))
        }
        if let text = details?.manifestText { sections.append(manifest(text, layout)) }
        if details == nil { sections.append(contentsOf: unread(layout)) }
        return sections.flatMap { [$0, MenuBox.empty(20)] }
    }

    private func runPage(_ layout: FlowBrowserLayout) -> [MenuBox] {
        guard let runs = details?.runs, !runs.isEmpty else { return [] }
        return [FlowRow.card(runs.map { runRow($0, layout.width) }, width: layout.width, radius: 18, dividerInset: 0)]
    }

    private func authorText(_ title: String, _ text: String, _ layout: FlowBrowserLayout) -> MenuBox {
        let width = layout.width
        // Author-provided text is literal, including punctuation that looks like markup.
        let body = MenuBox.text(text, PaperText.font(15), PaperPalette.ink, width: width - 28, selectable: true)
            .inset(x: 14, top: 14, bottom: 14, width: width).card(.warm(radius: 18))
        return .column([section(title, layout), body], gap: 8)
    }
}

private extension FlowSheet {
    /// Why something is as it is. Most of this page keeps its size at every text size, and a reason between such texts does, too.
    func reason(_ trouble: Trouble, _ color: UIColor, width: CGFloat, category: UIContentSizeCategory = .large, place: TroublePlace? = nil) -> MenuBox {
        TroubleView.box(trouble, look: .line(.footnote, color), width: width, category: category, text: CauseText(now: now), place: place, open: openPlace)
    }

    func keyRows(_ layout: FlowBrowserLayout) -> MenuBox? {
        guard let route = keyRoute else { return nil }
        var boxes: [MenuBox] = []
        if let keyNotice { boxes.append(layout.note(keyNotice)) }
        let bindingIsLive = route.bindingIsLive
        let rows = visibleKeyNeeds.map { need in
            let open: (() -> Void)? = bindingIsLive && route.namesVault(need.vault) ? { [weak self] in self?.openKey(need) } : nil
            return layout.keyNeed(need, computer: route.displayName, open: open)
        }
        if !rows.isEmpty {
            boxes.append(.section(String(localized: .Flows.flowKeyNeeded), width: layout.width, category: layout.category, scales: true, header: true))
            boxes.append(FlowRow.card(rows, width: layout.width, radius: 18, dividerInset: 14))
        }
        return boxes.isEmpty ? nil : .column(boxes, gap: 8, width: layout.width)
    }

    func canOpenKey(_ need: FlowKeyNeed, on route: FlowKeyRoute) -> Bool {
        route.bindingIsLive && route.namesVault(need.vault)
            && visibleKeyNeeds.contains { $0.matches(need) && route.namesVault($0.vault) }
    }

    func openKey(_ need: FlowKeyNeed) {
        guard let route = keyRoute, openingKey == nil, view.window != nil, presentedViewController == nil,
              canOpenKey(need, on: route) else { return }
        openingKey = Task { [weak self, clock] in
            let provider: SignInStatuses.Provider?
            let failure: KeySave.Failure?
            let milliseconds = Int64(clock.now().timeIntervalSince1970 * 1000)
            if KeyDeposits.current(on: route.key)?.deposit(for: need.need, at: milliseconds) != nil {
                // An unsettled save opens as itself, even when the computer can't be reached.
                provider = nil
                failure = nil
            } else {
                do { provider = try await route.key.provider(need.provider); failure = nil }
                catch { provider = nil; failure = KeySave.isTransport(error) ? .connectionUnavailable : .setupRequired }
            }
            guard !Task.isCancelled, let self else { return }
            openingKey = nil
            guard view.window != nil, presentedViewController == nil, canOpenKey(need, on: route) else { return }
            keyNotice = nil
            refresh()
            let save = KeySave(route: route.key, need: need.need, provider: provider, origins: [displayName], failure: failure,
                changed: { [weak self] in self?.keyRequestChanged(need) }, saved: { [weak self] in self?.reloadKeyStatus() })
            let page = KeyPage(save: save) { [weak self] in self?.dismiss(animated: true) }
            let navigation = UINavigationController(rootViewController: page)
            navigation.setNavigationBarHidden(true, animated: false)
            PaperSheetStyle.apply(to: navigation, detents: [.large()])
            keyForm = page
            present(navigation, animated: true)
        }
    }

    func keyRequestChanged(_ need: FlowKeyNeed) {
        let message = String(localized: .Flows.flowKeyChanged)
        withdrawnNeed = need
        keyNotice = message
        refresh()
        let navigation = keyForm?.navigationController
        keyForm?.hide()
        keyForm = nil
        navigation?.dismiss(animated: true) { UIAccessibility.post(notification: .announcement, argument: message) }
        reloadKeyStatus()
    }

    func reloadKeyStatus() {
        read?.cancel()
        read = nil
        load()
    }

    func section(_ title: String, _ layout: FlowBrowserLayout) -> MenuBox {
        MenuBox.section(title, width: layout.width - 8, category: layout.category, scales: true, header: true).inset(x: 4)
    }

    /// How the runs went, in a few words. The runs themselves are a page behind it.
    func runs(_ layout: FlowBrowserLayout) -> [MenuBox] {
        var boxes = [layout.section(String(localized: .Flows.flowRunsHead))]
        guard let runs = details?.runs else { return boxes + unread(layout) + [.empty(20)] }
        guard !runs.isEmpty else {
            return boxes + [.text(String(localized: .Flows.flowNeverRan), layout.bodyFont, PaperPalette.inkSoft, width: layout.width - 8)
                .inset(x: 4, width: layout.width), .empty(20)]
        }
        let failed = runs.filter { $0.outcome == "failed" || $0.outcome == "needs_reconcile" }
        var rows: [MenuBox]
        if runs.count == 1 {
            let outcome = runs[0].outcome.map(FlowPresentation.runOutcomeLabel) ?? String(localized: .Flows.flowRunRunning)
            rows = [layout.fact(String(localized: .Flows.flowRunsLastOne), [AgentNameLine(outcome)])]
        } else {
            rows = [layout.fact(String(localized: .Flows.flowRunsLast(count: SentenceValues().count(runs.count))), [AgentNameLine(
                failed.isEmpty ? String(localized: .Flows.flowRunsFine) : String(localized: .Flows.flowGroupFailed(count: failed.count)))])]
        }
        // The newest one comes first.
        if let last = failed.first, let time = last.endedAtMs ?? last.admittedAtMs {
            rows.append(layout.fact(String(localized: .Flows.flowLastFailure), [AgentNameLine(words.moment(time))]))
        }
        rows.append(layout.link(String(localized: .Flows.flowAllRuns)) { [weak self] in self?.open(.runs) })
        boxes += [layout.card(rows), .empty(20)]
        return boxes
    }

    /// In place of what the details would say, while they are read and when they couldn't be.
    func unread(_ layout: FlowBrowserLayout) -> [MenuBox] {
        let width = layout.width
        guard loadFailed else {
            let text = MenuBox.text(String(localized: .Flows.flowDetailsReading), layout.smallFont, PaperPalette.inkSoft, width: width - 40)
            return [MenuBox.line([.spinner(category: layout.category), text], gap: 8).inset(x: 4)]
        }
        let retry = MenuBox.text(String(localized: .Flows.tryAgain), layout.font(15, .subheadline, weight: .semibold, rounded: true), PaperPalette.ink, width: width)
            .action(String(localized: .Flows.tryAgain)) { [weak self] in self?.load() }
        let why = Trouble(automations: loadCauses, on: computerName).map { reason($0, PaperPalette.inkSoft, width: width - 8, category: layout.category) }
            ?? .text(String(localized: .Flows.flowDetailsUnread), layout.smallFont, PaperPalette.inkSoft, width: width - 8)
        return [.column([why.inset(x: 4), retry.inset(x: 4)], gap: 8)]
    }

    func runRow(_ run: FlowRun, _ width: CGFloat) -> MenuBox {
        let visibleWidth = width - 32
        let label = run.outcome.map(FlowPresentation.runOutcomeLabel) ?? String(localized: .Flows.flowRunRunning)
        let age = (run.endedAtMs ?? run.admittedAtMs).map { FlowPresentation.age(of: $0, now: now) }
        let tint: UIColor = switch run.outcome {
        case "succeeded": PaperPalette.moss
        case "failed", "needs_reconcile": PaperPalette.brick
        case nil: PaperPalette.amber
        default: PaperPalette.inkSoft
        }
        let left = MenuBox.text(label, PaperText.font(15, weight: .semibold, design: .rounded), tint, width: visibleWidth)
        var pieces = [heading(left, age: age, width: visibleWidth)]
        var copy = [label, age].compactMap { $0 }
        // The page says when it runs, so only an event is news.
        if let trigger = FlowRow.trimmed(run.trigger), !["schedule", "manual"].contains(trigger) {
            pieces.append(.text(trigger, PaperText.font(12, design: .monospaced), PaperPalette.inkSoft, width: visibleWidth, lines: 1))
            copy.append(trigger)
        }
        let trouble = run.trouble(on: computerName)
        let errorColor = run.outcome == "failed" ? PaperPalette.brick : PaperPalette.inkSoft
        let error = run.errorLine(hasReason: trouble != nil).map {
            ($0, MenuBox.text($0, PaperText.font(13), errorColor, width: visibleWidth, lines: 3))
        }
        if let trouble {
            // The reason can have a button, so the row can't be one element for VoiceOver.
            let facts = MenuBox.column(pieces, gap: 4).combined(copy.joined(separator: ", "))
            let parts = [facts, reason(trouble, errorColor, width: visibleWidth), error?.1].compactMap { $0 }
            return MenuBox.column(parts, gap: 4).inset(x: 16, top: 12, bottom: 12, width: width)
        }
        if let (words, box) = error {
            pieces.append(box)
            copy.append(words)
        }
        return MenuBox.column(pieces, gap: 4).inset(x: 16, top: 12, bottom: 12, width: width).combined(copy.joined(separator: ", "))
    }

    func installRow(_ install: FlowInstall, _ width: CGFloat) -> MenuBox {
        let visibleWidth = width - 32
        let version = String(localized: .Flows.flowVersion(version: String(install.version)))
        let state = FlowPresentation.installStateLabel(install)
        let age = (install.decidedAtMs ?? install.requestedAtMs).map { FlowPresentation.age(of: $0, now: now) }
        let left = MenuBox.line([.text(version, PaperText.font(15, weight: .semibold, design: .rounded), PaperPalette.ink, width: visibleWidth),
            .text("·", PaperText.font(17), PaperPalette.inkFaint, width: 16),
            .text(state, PaperText.font(14), PaperPalette.inkSoft, width: visibleWidth - 100)], gap: 6)
        var pieces = [heading(left, age: age, width: visibleWidth)]
        var copy = [version, "·", state, age].compactMap { $0 }
        if let line = AgentNameLine.writeIfAny(agentName: agentName, { names in
            FlowPresentation.installLine(install, requestedBy: FlowPresentation.requester(install.requestedBy, agentName: names.name))
        }) {
            // This row's text keeps its size at every text size, so the creature does too.
            pieces.append(.text(line, PaperText.font(13), PaperPalette.inkSoft, width: visibleWidth,
                                side: InlineCreature.side, creature: creature))
            copy.append(line.text)
        }
        return MenuBox.column(pieces, gap: 4).inset(x: 16, top: 12, bottom: 12, width: width).combined(copy.joined(separator: ", "))
    }

    func heading(_ leading: MenuBox, age: String?, width: CGFloat) -> MenuBox {
        guard let age else { return leading }
        let ageBox = MenuBox.text(age, FlowRow.meta, PaperPalette.inkFaint, width: width)
        let height = max(leading.size.height, ageBox.size.height)
        return .positioned([(leading, CGPoint(x: 0, y: (height - leading.size.height) / 2)),
            (ageBox, CGPoint(x: width - ageBox.size.width, y: (height - ageBox.size.height) / 2))], width: width, height: height)
    }

    func manifest(_ text: String, _ layout: FlowBrowserLayout) -> MenuBox {
        let width = layout.width, inside = width - 32
        let title = MenuBox.text(String(localized: .Flows.flowManifest), layout.font(15, .headline, weight: .semibold, rounded: true), PaperPalette.ink, width: inside - 28)
        let icon = MenuBox.icon(manifestOpen ? "chevron.down" : "chevron.right", size: 12, weight: .semibold)
        let line = MenuBox.line([title, icon], gap: 8)
        let padding = max(0, (26 - line.size.height) / 2)
        let header = line.inset(top: padding, bottom: padding, width: inside)
            .action(String(localized: .Flows.flowManifest)) { [weak self] in
                guard let self else { return }
                manifestOpen.toggle()
                refresh()
            }
        var rows = [header]
        if manifestOpen {
            let font = PaperText.font(12, design: .monospaced)
            let longest = text.split(separator: "\n").map { (String($0) as NSString).size(withAttributes: [.font: font]).width }.max() ?? inside
            let prose = MenuBox.text(text, font, PaperPalette.ink, width: max(inside, PaperText.drawingWidth(longest)), selectable: true)
            rows.append(MenuBox(size: CGSize(width: inside, height: prose.size.height + 16)) {
                let scroll = UIScrollView()
                scroll.showsHorizontalScrollIndicator = false
                let view = prose.make()
                view.frame = CGRect(origin: CGPoint(x: 0, y: 8), size: prose.size)
                scroll.addSubview(view)
                scroll.contentSize = CGSize(width: prose.size.width, height: prose.size.height + 16)
                return scroll
            })
        }
        return .column(rows, gap: 0).inset(x: 16, top: 8, bottom: 8, width: width).card(.warm(radius: 20))
    }

    /// Pause or Resume and Remove side by side, with what the first one does below them. While one of them is under way, none can be
    /// tapped.
    func buttons(_ layout: FlowBrowserLayout) -> MenuBox? {
        let shown = shownButtons, width = layout.width, gap: CGFloat = 10
        let half = (width - gap) / 2
        let isRow = shown.count == 2 && !layout.category.isAccessibilityCategory && shown.allSatisfy { action in
            [action.title, action.underwayTitle].allSatisfy { PaperText.size($0, font: buttonFont(layout), width: width, wraps: false).width <= half - 56 }
        }
        var rows: [MenuBox] = isRow ? [.line(shown.map { button($0, layout, width: half) }, gap: gap)] : shown.map { button($0, layout, width: width) }
        // VoiceOver reads the line with its button, so it is no element of its own.
        for note in shown.compactMap(\.note) {
            let line = MenuBox.text(note, layout.smallFont, PaperPalette.inkSoft, width: width - 8).inset(x: 4, width: width)
            rows.append(MenuBox(size: line.size) {
                let view = line.make()
                view.accessibilityElementsHidden = true
                return view
            })
        }
        func line(_ text: String, _ color: UIColor) -> MenuBox { .text(text, layout.font(14, .subheadline), color, width: width - 8) }
        if let notice = controls?.notice {
            let place = controls.flatMap { notice.place(on: $0.key.computerID) }
            // A wait for the person is no failure.
            let color = place == nil ? PaperPalette.brick : PaperPalette.inkSoft
            rows.append((notice.trouble(on: computerName).map { reason($0, color, width: width - 8, category: layout.category, place: place) }
                ?? line(notice.message(computerName: computerName), PaperPalette.brick)).inset(x: 4))
        }
        if let outcome {
            rows.append((outcome.trouble(on: computerName).map { reason($0, PaperPalette.brick, width: width - 8, category: layout.category) }
                ?? line(outcome.message(computerName: computerName), outcome.changedTheList ? PaperPalette.inkSoft : PaperPalette.brick)).inset(x: 4))
        }
        return rows.isEmpty ? nil : .column(rows, gap: gap)
    }

    private func buttonFont(_ layout: FlowBrowserLayout) -> UIFont { layout.font(16, .callout, weight: .semibold) }

    func button(_ action: FlowAction, _ layout: FlowBrowserLayout, width: CGFloat) -> MenuBox {
        let isUnderway = underway == action
        let title = isUnderway ? action.underwayTitle : action.title
        let label = MenuBox.text(title, buttonFont(layout), action == .uninstall ? PaperPalette.brick : PaperPalette.ink, width: width - 44)
        let content = isUnderway ? MenuBox.line([.spinner(), label], gap: 8) : label
        let padding = max(13, (48 - content.size.height) / 2)
        let button = content.inset(top: padding, bottom: padding, width: width, centered: true)
            .card(.init(radius: 24, fill: PaperPalette.card, border: .hairline, shadow: nil))
            .action(title, enabled: underway == nil) { [weak self] in
                if action == .uninstall { self?.confirmUninstall() } else { self?.change(action) }
            }
        return MenuBox(size: button.size) {
            let view = button.make()
            view.accessibilityHint = action.note
            return view
        }
    }

    func change(_ action: FlowAction) {
        guard let controls, underway == nil else { return }
        outcome = nil
        // The button that VoiceOver was on is drawn anew, so what it says now is spoken.
        UIAccessibility.post(notification: .announcement, argument: action.underwayTitle)
        Task { await controls.change(action) }
    }

    func load() {
        guard read == nil else { return }
        loadFailed = false
        loadCauses = nil
        refresh()
        let loadDetails = loadDetails
        let keyRoute = keyRoute
        let clock = clock
        let asked = controls?.moment ?? 0
        let rowWhenAsked = seenRow
        lastRead = .now
        read = Task { [weak self] in
            do {
                let result: FlowDetails?
                if let keyRoute {
                    result = try await keyRoute.read()
                    let milliseconds = Int64(clock.now().timeIntervalSince1970 * 1000)
                    KeyDeposits.current(on: keyRoute.key)?.receive(result?.flow.keyNeeds.map(\.need) ?? [], on: keyRoute.key, at: milliseconds)
                } else {
                    result = try await loadDetails()
                }
                guard !Task.isCancelled else { return }
                if let self, let result {
                    details = result
                    // A row that came meanwhile is the newer one.
                    if seenRow == rowWhenAsked { latest = (result.flow, asked) }
                }
                self?.keyStatusMissing = result == nil
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled {
                    self?.loadFailed = true
                    self?.loadCauses = Trouble.Causes(refusal: error)
                }
            }
            guard !Task.isCancelled else { return }
            self?.read = nil
            self?.refresh()
        }
    }

    func confirmUninstall() {
        guard presentedViewController == nil, underway == nil, offered.contains(.uninstall) else { return }
        let confirmation = PaperConfirmationController(Self.uninstallPrompt(title: displayName, computerName: computerName, isGlobal: summary.audience?.kind == FlowAudience.global), regularForm: Self.confirmationForm) { [weak self] in
            self?.runUninstall()
        }
        confirmation.present(from: self)
    }

    func runUninstall() {
        guard let uninstall, underway == nil, offered.contains(.uninstall) else { return }
        uninstalling = true
        refresh()
        Task { [weak self] in
            let result = await uninstall()
            self?.outcome = result
            self?.uninstalling = false
            self?.refresh()
        }
    }
}

extension FlowSheet {
    static func uninstallPrompt(title: String, computerName: String?, isGlobal: Bool = false) -> PaperConfirmationContent.Prompt {
        let message = isGlobal
            ? String(localized: .Flows.flowUninstallStopsEvery(computer: computerName))
            : String(localized: .Flows.flowUninstallStops(computer: computerName))
        return .init(title: String(localized: .Flows.flowUninstallAsk(title: title)),
            message: message, confirmTitle: String(localized: .Flows.flowUninstall))
    }

    static func date(_ epochMs: Int64) -> String {
        SentenceValues().dayAndTime(Date(timeIntervalSince1970: Double(epochMs) / 1_000), year: .always)
    }
}
