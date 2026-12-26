import UIKit

/// A read-only view of the fleet's paid usage and limits.
final class BudgetsPage: MenuScrollPage {
    enum Anchor { case computers, alfonsos, fold, projects, media, atLimit }

    let model: BudgetsModel
    let names: BudgetNames
    private let vault: SecretsHomeModel?
    private let machineIDs: () -> [String: String]
    private let cardIsOpen: (String, String) -> Bool
    private var active: Bool
    private var visible = false
    private var follow: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var namesTask: Task<Void, Never>?
    private var alfonsoExpanded = false
    private var projectExpanded = false
    private var initialAnchor: Anchor?
    private var anchorOffsets: [Anchor: CGFloat] = [:]
    private let pull = UIRefreshControl()
    var openQuotas: (() -> Void)?
    var openCard: ((String, String) -> Void)?
    /// Opens where a key's payment is set: the key's id, and the computer
    /// whose tracker doesn't know it.
    var sayHowPaid: ((String, String) -> Void)?
    /// Opens the media check over this page's model and names.
    var openMediaCheck: (() -> Void)?

    override var sides: CGFloat { 18 }
    override var topPadding: CGFloat { 8 }
    override var bottomPadding: CGFloat { 36 }

    init(model: BudgetsModel, names: BudgetNames, vault: SecretsHomeModel? = nil, sceneState: UIScene.ActivationState,
         clock: MenuPageClock = MenuPageClock(), anchor: Anchor? = nil, expanded: Bool = false,
         machineIDs: @escaping () -> [String: String] = { ComputerMachineIDs.load() },
         cardIsOpen: @escaping (String, String) -> Bool = { _, _ in false }) {
        self.model = model
        self.names = names
        self.vault = vault
        self.machineIDs = machineIDs
        self.cardIsOpen = cardIsOpen
        active = sceneState == .foregroundActive
        initialAnchor = anchor
        alfonsoExpanded = expanded
        super.init(clock: clock, cadence: .periodic(60))
    }

    required init?(coder: NSCoder) { nil }
    deinit { follow?.cancel(); refreshTask?.cancel(); namesTask?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        setBar("Budgets")
        pull.addTarget(self, action: #selector(pulled), for: .valueChanged)
        scroll.refreshControl = pull
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        visible = true
        updateFollow()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        visible = false
        updateFollow()
    }

    func setSceneState(_ state: UIScene.ActivationState) {
        active = state == .foregroundActive
        updateFollow()
    }

    private func updateFollow() {
        if active, visible {
            guard follow == nil else { return }
            follow = Task { [model] in await model.follow() }
            reloadNames()
        } else {
            follow?.cancel()
            follow = nil
            namesTask?.cancel()
            namesTask = nil
            refreshTask?.cancel()
            refreshTask = nil
            pull.endRefreshing()
        }
    }

    private func reloadNames() {
        guard let vault else { return }
        namesTask?.cancel()
        namesTask = Task { [names, model] in
            async let signIns: Void = names.readSignIns(home: vault)
            async let projects: Void = names.readProjects(from: model.computers.map(\.client))
            _ = await (signIns, projects)
        }
    }

    @objc private func pulled() {
        guard active else { pull.endRefreshing(); return }
        guard refreshTask == nil else { return }
        reloadNames()
        refreshTask = Task { [weak self, model] in
            await model.refresh()
            guard !Task.isCancelled else { return }
            self?.pull.endRefreshing()
            self?.refreshTask = nil
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if let anchor = initialAnchor, let offset = anchorOffsets[anchor], view.window != nil {
            initialAnchor = nil
            let maxOffset = max(0, scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height)
            scroll.setContentOffset(CGPoint(x: 0, y: min(max(0, offset), maxOffset)), animated: false)
        }
    }

    override func render(width: CGFloat, category: UIContentSizeCategory) -> [MenuBox] {
        let layout = BudgetsLayout(width: width, category: category)
        anchorOffsets.removeAll(keepingCapacity: true)
        let fleet = model.reading.map {
            BudgetsPresentation(reading: $0, names: names, paired: model.computers, machineIDs: machineIDs(), now: now)
        }
        var boxes: [MenuBox] = []
        var y = topPadding
        func append(_ box: MenuBox) { boxes.append(box); y += box.size.height }
        func section(_ title: String, anchor: Anchor? = nil, top: CGFloat = 32) {
            append(.empty(top))
            if let anchor { anchorOffsets[anchor] = y - 8 }
            append(layout.section(title))
        }

        if let failure = model.failure {
            let lastTime = fleet.map { $0.dateText($0.reading.readAt, format: "HH:mm") }
            let words = BudgetsPresentation.unavailable(failure, computerCount: model.computers.count, lastTime: lastTime)
            if fleet == nil { return [layout.paragraph(words).inset(x: 2, top: 16, bottom: 4, width: width)] }
            append(layout.note(words).inset(x: 2, top: 12, width: width))
        }
        guard let fleet else { return [.spinner(category: category).inset(top: 36, width: width, centered: true)] }
        let computer = fleet.reading.computer.name
        if fleet.noLimits {
            append(layout.note("No general spending limits are set on \(computer). Media rules are separate.")
                .inset(x: 2, top: 12, width: width))
        }
        append(layout.paragraph("Limits on money that is really charged: API keys, gateways, prepaid credit, paid media and paid searches. A call on a subscription counts as $0, because the plan's fee is fixed.")
            .inset(x: 2, top: 12, width: width))
        append(layout.paragraph("These limits apply on \(computer). Totals include spending that other computers reported for the same day or month. \(fleet.zoneSentence)")
            .inset(x: 2, top: 8, width: width))
        for name in fleet.differingLimits {
            append(layout.note("Limits differ on \(name).", color: PaperPalette.warning).inset(x: 2, top: 10, width: width))
        }
        let uncounted = fleet.uncountedKeys
        if !uncounted.isEmpty {
            let key = fleet.reading.computer.key
            append(layout.uncounted(uncounted) { [weak self] in self?.sayHowPaid?($0, key) }.inset(top: 16, width: width))
        }
        section("Overall", top: 28)
        append(layout.card([layout.row(fleet.overall, asksFirst: fleet.asksFirst)]))
        let status = fleet.reading.status
        let held = status.overall.day.spend.heldNanos
        if held > 0 {
            let amount = BudgetsLayout.Period.money(Decimal(held))
            append(layout.note("\(amount) of today's amount is held for jobs that are running now. It is counted until their real cost is known.")
                .inset(x: 2, top: 10, width: width))
        }
        if status.unresolvedUnmatchedMeteredCalls > 0 {
            let count = status.unresolvedUnmatchedMeteredCalls
            let calls = count == 1 ? "1 paid call isn't" : "\(count) paid calls aren't"
            append(layout.note("\(calls) priced yet, so today's amounts may rise.").inset(x: 2, top: 10, width: width))
        }

        let computers = fleet.computerRows
        if !computers.isEmpty {
            section("By computer", anchor: .computers)
            append(layout.card(computers.map { layout.row($0.row, share: true, notes: $0.notes) }))
        }
        section("Fonsos", anchor: .alfonsos)
        let alfonsos = fleet.alfonsos
        let visible = [layout.row(fleet.defaults)] + alfonsos.visible.map { layout.row($0, asksFirst: fleet.asksFirst) }
        anchorOffsets[.fold] = y + visible.dropLast().reduce(0) { $0 + $1.size.height + MenuFurnitureLayout.hairline } - 8
        append(layout.card(visible + folded(alfonsos, layout: layout, projects: false)))
        let projects = fleet.projects
        if !projects.visible.isEmpty || !projects.folded.isEmpty {
            section("Projects", anchor: .projects)
            let visible = projects.visible.map { layout.row($0, asksFirst: fleet.asksFirst) }
            append(layout.card(visible + folded(projects, layout: layout, projects: true)))
        }
        let signIns = fleet.signIns
        if !signIns.isEmpty {
            section("Sign-ins that charge per use")
            append(layout.card(signIns.map { layout.row($0, asksFirst: fleet.asksFirst) }))
            append(layout.link("A subscription isn't listed. Its usage limits are on the Quotas page.") { [weak self] in
                self?.openQuotas?()
            }.inset(top: 10, width: width))
        }

        // An older tracker serves no media rules: leave the section out rather
        // than suggest that none are set.
        if let media = status.media {
            section("Generated media", anchor: .media)
            let scope = switch media.countsAcrossComputers {
            case true: "Media made by Fonsos counts across computers with the same rule and period. "
            case false: "Media allowances count only spending on \(computer). "
            case nil: ""
            }
            append(layout.paragraph("These rules apply on \(computer). \(scope)Voice messages, dictation and calls don't count.")
                .inset(x: 2, bottom: 12, width: width))
            let words = BudgetMediaPresentation(names: names)
            if media.listUnreadable {
                append(layout.note("The rules for generated media can't be shown on this phone.").inset(x: 2, width: width))
            } else if media.rules.isEmpty, media.unreadable == 0 {
                append(layout.card([layout.plain("Ask every time (default)", lines: ["Applies when no rule matches."])]))
            } else if !media.rules.isEmpty {
                append(layout.card(media.rules.map { rule in
                    let row = words.row(rule)
                    return layout.plain(row.name, lines: [row.detail], artwork: row.artwork)
                }))
            }
            if media.unreadable > 0 {
                let count = media.unreadable == 1 ? "One rule" : "\(media.unreadable) rules"
                append(layout.note("\(count) can't be shown on this phone.").inset(x: 2, top: 10, width: width))
            }
            append(layout.link("Check a Fonso") { [weak self] in self?.openMediaCheck?() }.inset(top: 12, width: width))
            append(layout.note("They are changed on a computer, not from the phone.").inset(x: 2, top: 10, width: width))
        }

        append(.empty(22))
        anchorOffsets[.atLimit] = y - 8
        if status.atLimit == "refuse" || fleet.asksFirst {
            append(layout.atLimit(asksFirst: fleet.asksFirst))
            append(layout.note("Change this setting in Alfonso on \(computer).")
                .inset(x: 2, top: 10, width: width))
        }
        if status.whenUnreachable == "keep_going" || fleet.stopPaidWork {
            append(layout.whenUnreachable(computer: computer, stopPaidWork: fleet.stopPaidWork,
                                          sharedMedia: status.media?.countsAcrossComputers == true)
                .inset(top: 12, width: width))
        }
        if !fleet.noLimits {
            let key = fleet.reading.computer.key
            let events = fleet.events { cardIsOpen($0, key) }
            if !events.isEmpty {
                section("Limits reached")
                append(layout.card(events.map { event in
                    layout.event(event, openCard: event.cardID.map { id in { [weak self] in self?.openCard?(id, key) } })
                }))
            }
        }
        return boxes
    }

    private func folded(_ fold: BudgetsPresentation.Fold, layout: BudgetsLayout, projects: Bool) -> [MenuBox] {
        guard !fold.folded.isEmpty else { return [] }
        let expanded = projects ? projectExpanded : alfonsoExpanded
        let toggle = layout.fold(fold.title, unfolded: expanded) { [weak self] in
            guard let self else { return }
            if projects { projectExpanded.toggle() } else { alfonsoExpanded.toggle() }
            refresh()
        }
        return [toggle] + (expanded ? fold.folded.map { layout.inactive($0.name) } : [])
    }
}
