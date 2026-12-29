import Observation
import UIKit

@MainActor
final class ConfigurationPage: UIViewController, GuardedPageDismissal {
    typealias V = ConfigurationViews
    typealias W = ConfigurationWords
    typealias Wire = ConfigurationWire
    let model: ConfigurationModel
    var openCatalog: ((String?) -> Void)?
    /// The Alfonso's own colour for the tab item, or the neutral one when it has none yet.
    let tint: CreatureTint
    private let strip = ConfigurationTabStrip()
    private let subtitle = V.stack([])
    private let tabArea = UIView()
    let abilityGroup = V.stack([], gap: 7)
    let abilityCard = V.card([])
    var abilityPickLists: [String: ConfigurationAbilityPickList] = [:]
    var abilityFields: [String: ConfigurationAddressField] = [:]
    private var tabAreaHeight: CGFloat = 0
    /// One scroll view per tab, so each keeps its own position while the person moves between tabs.
    private var tabPages: [ConfigurationTab: (scroll: UIScrollView, body: UIStackView)] = [:]
    /// Tabs whose content was drawn before the last change and is redrawn when next shown.
    private var staleTabs = Set<ConfigurationTab>()
    let initialTab: ConfigurationTab
    private(set) var selectedTab: ConfigurationTab
    private(set) var toolsHelpOpen = false
    private let footer = V.stack([], gap: 5)
    private var footerContainer: UIView?
    private var previousPop: Bool?
    /// Where this page has last said whether it can be swiped away. It isn't in there any more when it has left.
    private weak var heldNavigation: UINavigationController?
    /// Asks before a swipe down closes the sheet that this page is in.
    private lazy var swipeGuard = SheetSwipeGuard { [weak self] in self?.attemptedGuardedDismissal() }
    private var startRead: Bool
    /// The flows that reach this Alfonso, read from the same computer as its settings, and only while the Flows
    /// tab shows with the app in the foreground. Nil in a hire preview, which reads nothing.
    let flows: AgentFlowsModel?
    /// The time zone flow names and dates use, from Personalization.
    var flowZoneID: () -> String? = { nil }
    /// Reads the time zone setting if it hasn't been read yet; called once, when the Flows tab first shows.
    var prepareFlowZone: (() -> Void)?
    var flowsState = ConfigurationFlowsState()
    /// This phone's own names for the computers on the sheet that turns plugins on.
    var signingNames: () -> ComputerDisplayNames = {
        ComputerDisplayNames(names: Dictionary(PairedComputerList.load().map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first }))
    }
    var signingDirectory = AgentCreatureDirectory.shared
    var signingCheck: () -> DeviceOwnerCheck = { .current() }
    private var appeared = false
    private var sceneActive = false

    init(model: ConfigurationModel, startRead: Bool = true, tint: CreatureTint = .neutral, initialTab: ConfigurationTab = .tools,
         flows: AgentFlowsModel? = nil) {
        self.model = model
        self.initialTab = initialTab
        self.selectedTab = initialTab
        self.startRead = startRead
        self.tint = tint
        self.flows = flows ?? model.client.flatMap { client in
            model.agent.map { AgentFlowsModel(agentID: $0.id, client: client.management) }
        }
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    static func open(_ model: ConfigurationModel, from presenter: UIViewController, catalog: ((String?) -> Void)? = nil,
                     tint: CreatureTint = .neutral, initialTab: ConfigurationTab = .tools,
                     flowZoneID: @escaping () -> String? = { nil }, prepareFlowZone: (() -> Void)? = nil) {
        let page = ConfigurationPage(model: model, tint: tint, initialTab: initialTab)
        page.openCatalog = catalog
        page.flowZoneID = flowZoneID
        page.prepareFlowZone = prepareFlowZone
        presenter.view.endEditing(true)
        if let navigation = presenter.navigationController {
            navigation.pushViewController(page, animated: true)
        } else {
            let navigation = UINavigationController(rootViewController: page)
            navigation.setNavigationBarHidden(true, animated: false)
            navigation.modalPresentationStyle = .fullScreen
            presenter.present(navigation, animated: true)
        }
    }

    /// The Alfonso's name for the page's sentences, which have a form of their own when it isn't known.
    var fonsoName: String? { model.agent?.name ?? model.previewName }
    /// The sentences of the Flows pages only take a name, so a Fonso without one is called "the Fonso" there.
    var displayName: String { fonsoName ?? String(localized: .Configuration.theFonso) }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = PaperPalette.paper
        strip.select = { [weak self] in self?.select($0) }
        let top = V.stack([Self.header(model.title) { [weak self] in self?.back() }, subtitle, strip], gap: 10)
        top.setCustomSpacing(12, after: subtitle)
        let header = V.inset(top, .init(top: 5, left: 16, bottom: 4, right: 16))
        tabArea.setContentHuggingPriority(.init(1), for: .vertical)
        tabArea.setContentCompressionResistancePriority(.init(1), for: .vertical)
        let bar = V.inset(footer, .init(top: 0, left: 16, bottom: 0, right: 16))
        footerContainer = bar
        let layout = V.stack([header, tabArea, bar])
        layout.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(layout)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            layout.topAnchor.constraint(equalTo: safe.topAnchor), layout.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            layout.trailingAnchor.constraint(equalTo: safe.trailingAnchor), layout.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
        ])
        model.onChange = { [weak self] in
            self?.redraw()
            self?.model.onChildChange?()
        }
        model.showSigning = { [weak self] in self?.show($0) ?? false }
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: Self, _) in self.redraw() }
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(sceneDidActivate(_:)), name: UIScene.didActivateNotification, object: nil)
        center.addObserver(self, selector: #selector(sceneWillDeactivate(_:)), name: UIScene.willDeactivateNotification, object: nil)
        observeFlows()
        redraw()
    }

    /// The keyboard takes a part of the list. The field that brought it stays in sight.
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard tabArea.bounds.height != tabAreaHeight else { return }
        tabAreaHeight = tabArea.bounds.height
        guard let field = abilityFields.values.first(where: { $0.field.isEditing }), let scroll = tabPages[selectedTab]?.scroll,
              field.isDescendant(of: scroll) else { return }
        scroll.layoutIfNeeded()
        scroll.scrollRectToVisible(field.convert(field.bounds, to: scroll), animated: false)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true, animated: animated)
        if startRead { model.start() }
        appeared = true
        sceneActive = view.window?.windowScene?.activationState == .foregroundActive
        updateFlowReads()
        redraw()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        previousPop = navigationController?.interactivePopGestureRecognizer?.isEnabled
        swipeGuard.watch(self)
        syncNavigation()
        // The page may not be in a window yet when it is about to appear, so the scene is read again here.
        sceneActive = view.window?.windowScene?.activationState == .foregroundActive
        updateFlowReads()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if let previousPop { navigationController?.interactivePopGestureRecognizer?.isEnabled = previousPop }
        previousPop = nil
        appeared = false
        updateFlowReads()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if hasLeftNavigation { hasLeft() }
    }

    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        if parent == nil { hasLeft() }
    }

    private func hasLeft() {
        model.stop()
        heldNavigation?.isModalInPresentation = false
        swipeGuard.end()
    }

    /// Save can also be pressed on a page that this one has opened, so the sheet comes from whichever is in front.
    private func show(_ signing: PluginSigning) -> Bool {
        let front = navigationController?.topViewController ?? self
        guard front.viewIfLoaded?.window != nil, front.presentedViewController == nil else { return false }
        let sheet = PermissionSigningSheet(signing, names: signingNames, directory: signingDirectory, ownerCheck: signingCheck())
        sheet.present(from: front)
        // UIKit can refuse, for example while something else closes, and says so only this way.
        return front.presentedViewController === sheet
    }

    private func syncNavigation() {
        let asksFirst = model.discardTitle != nil || !model.canLeave || model.awaitingReadBack
        if let previousPop, navigationController?.topViewController === self {
            navigationController?.interactivePopGestureRecognizer?.isEnabled = previousPop && !asksFirst
        }
        isModalInPresentation = asksFirst
        navigationController?.isModalInPresentation = asksFirst
        if let navigationController { heldNavigation = navigationController }
        swipeGuard.holds(asksFirst)
    }

    static func header(_ title: String, back: @escaping () -> Void) -> UIView {
        var config = UIButton.Configuration.filled()
        config.image = UIImage(systemName: "chevron.left", withConfiguration: UIImage.SymbolConfiguration(weight: .semibold))
        config.baseBackgroundColor = PaperPalette.card
        config.baseForegroundColor = PaperPalette.ink
        config.cornerStyle = .capsule
        let button = UIButton(configuration: config, primaryAction: UIAction { _ in back() })
        button.accessibilityLabel = String(localized: .Configuration.makeupBack)
        button.widthAnchor.constraint(equalToConstant: 44).isActive = true
        button.heightAnchor.constraint(equalToConstant: 44).isActive = true
        let label = V.label(title, style: .headline, weight: .semibold)
        V.cap(label, style: .headline, weight: .semibold, largest: 27)
        label.textAlignment = .center
        label.accessibilityTraits.insert(.header)
        let spacer = UIView()
        spacer.widthAnchor.constraint(equalToConstant: 44).isActive = true
        let row = V.stack([button, label, spacer], axis: .horizontal, gap: 6)
        row.alignment = .center
        return row
    }

    func back() { confirmDiscard { [weak self] in self?.leave() } }

    /// Also from a page that this one has opened.
    func attemptedGuardedDismissal() {
        confirmDiscard(from: navigationController?.topViewController) { [weak self] in self?.leave() }
    }

    private func leave() {
        guard let navigationController, let place = navigationController.viewControllers.firstIndex(of: self) else { return }
        if place == 0 { navigationController.dismiss(animated: true) }
        else if navigationController.topViewController === self { navigationController.popViewController(animated: true) }
        else { navigationController.popToViewController(navigationController.viewControllers[place - 1], animated: true) }
    }

    func confirmDiscard(from presenter: UIViewController? = nil, then finish: @escaping () -> Void) {
        let presenter = presenter ?? self
        guard model.canLeave, presenter.presentedViewController == nil else { return }
        // Nobody knows what became of the last change, so the page can't go on without it. It can only be left.
        if model.awaitingReadBack {
            let prompt = PaperConfirmationContent.Prompt(
                title: W.leaveTitle, message: W.leaveMessage(model.computer, dropsChanges: model.hasUnsentChanges), confirmTitle: W.leave, cancelTitle: W.stay)
            PaperConfirmationController(prompt) { [weak self] in
                self?.model.discard()
                self?.leave()
            }.present(from: presenter)
            return
        }
        guard let title = model.discardTitle else { finish(); return }
        let sheet = PaperConfirmationController(.init(title: title, confirmTitle: String(localized: .Configuration.makeupDiscardYes), cancelTitle: String(localized: .Configuration.makeupKeepEditing))) { [weak self] in
            self?.model.discard()
            finish()
        }
        sheet.present(from: presenter)
    }

    private func redraw() {
        guard isViewLoaded else { return }
        traitCollection.performAsCurrent { drawAll() }
    }

    private func drawAll() {
        syncNavigation()
        clear(subtitle)
        if let text = model.subtitle {
            let label = V.label(text, style: .footnote, color: PaperPalette.inkSoft)
            V.cap(label, style: .footnote, largest: 22)
            label.textAlignment = .center
            subtitle.addArrangedSubview(label)
        }
        subtitle.isHidden = model.subtitle == nil
        let tabs = availableTabs
        if !tabs.contains(selectedTab) { selectedTab = .tools }
        strip.show(tabs, selected: selectedTab, tint: tint)
        staleTabs = Set(ConfigurationTab.allCases)
        fill(selectedTab)
        redrawFooter()
        updateFlowReads()
    }

    /// Shows another tab. Its content and scroll position are the ones it had when it was last shown,
    /// redrawn first if anything changed meanwhile.
    func select(_ tab: ConfigurationTab) {
        guard tab != selectedTab, availableTabs.contains(tab) else { return }
        Haptics.play(.selection)
        selectedTab = tab
        strip.show(availableTabs, selected: tab, tint: tint)
        if staleTabs.contains(tab) { fill(tab) } else { showOnly(tab) }
        updateFlowReads()
    }

    @objc private func sceneDidActivate(_ notification: Notification) {
        guard notification.object as? UIScene === view.window?.windowScene else { return }
        sceneActive = true
        updateFlowReads()
    }

    @objc private func sceneWillDeactivate(_ notification: Notification) {
        guard notification.object as? UIScene === view.window?.windowScene else { return }
        sceneActive = false
        updateFlowReads()
    }

    /// Flows are read only while their tab shows on a page in view with the app in the foreground. Leaving the
    /// tab, the page or the foreground stops the reads at once.
    private func updateFlowReads() {
        guard let flows else { return }
        let reads = startRead && appeared && selectedTab == .flows
        flows.setSceneActive(sceneActive)
        flows.setInView(reads)
        if reads && sceneActive, let prepare = prepareFlowZone {
            prepareFlowZone = nil
            prepare()
        }
    }

    /// Redraws the Flows tab when a read changes what it shows, keeping its place, its open headings and any
    /// staged change. Another tab shown now redraws it when it is next chosen.
    private func observeFlows() {
        guard let flows else { return }
        withObservationTracking {
            _ = (flows.phase, flows.flows, flows.lastReadFailed, flows.membershipUnavailable, flows.computerServesUninstall)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if selectedTab == .flows { fill(.flows) } else { staleTabs.insert(.flows) }
                observeFlows()
            }
        }
    }

    func toggleToolsHelp() {
        toolsHelpOpen.toggle()
        fill(.tools)
    }

    private func page(_ tab: ConfigurationTab) -> (scroll: UIScrollView, body: UIStackView) {
        if let page = tabPages[tab] { return page }
        let scroll = UIScrollView()
        scroll.alwaysBounceVertical = true
        scroll.accessibilityIdentifier = "configuration-\(tab.rawValue)"
        let body = V.stack([], gap: 22)
        let content = V.inset(body, .init(top: 14, left: 16, bottom: 24, right: 16))
        content.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(content)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        tabArea.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: tabArea.topAnchor), scroll.bottomAnchor.constraint(equalTo: tabArea.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: tabArea.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: tabArea.trailingAnchor),
            content.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            content.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            content.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
        ])
        tabPages[tab] = (scroll, body)
        return (scroll, body)
    }

    /// Rows read the text size while they are built, so they are built with this page's traits.
    func fill(_ tab: ConfigurationTab) {
        traitCollection.performAsCurrent { fillNow(tab) }
    }

    private func fillNow(_ tab: ConfigurationTab) {
        let (scroll, body) = page(tab)
        var parts: [UIView] = []
        if model.unreachable, let read = model.lastRead {
            let time = SentenceValues().time(read)
            parts.append(V.card([V.paragraph(String(localized: .Configuration.makeupSaidAt(computer: model.computer, time: time)))]))
        }
        V.update(body, with: parts + content(for: tab))
        staleTabs.remove(tab)
        showOnly(tab)
        // Shorter content after a redraw can leave the old position past its end.
        tabArea.layoutIfNeeded()
        let end = max(-scroll.adjustedContentInset.top,
                      scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height)
        if scroll.contentOffset.y > end { scroll.contentOffset.y = end }
    }

    private func showOnly(_ tab: ConfigurationTab) {
        for (key, page) in tabPages { page.scroll.isHidden = key != tab }
    }

    private func redrawFooter() {
        clear(footer)
        let rows = saveBarContent(from: self)
        footerContainer?.isHidden = rows.isEmpty
        for row in rows { footer.addArrangedSubview(row) }
    }

    func saveBarContent(from presenter: UIViewController) -> [UIView] {
        guard !model.readOnly else { return [] }
        var rows: [UIView] = []
        // A refused save can leave choices to make again, which hold the next save. That instruction doesn't say
        // the last save failed, so both lines show.
        if !model.awaitingReadBack, model.hold != nil, model.status == W.notSaved {
            rows.append(V.paragraph(W.notSaved, color: PaperPalette.inkSoft))
        }
        let line = model.awaitingReadBack ? W.checking : (model.hold ?? model.status)
        if let line { rows.append(V.paragraph(line, color: model.hold == nil ? PaperPalette.inkSoft : PaperPalette.brick)) }
        if model.awaitingReadBack, !model.saving {
            rows.append(V.button(W.checkAgain, primary: false, enabled: !model.checking) { [weak model] in Task { await model?.checkAgain() } })
        }
        let n = model.draft.count
        guard n > 0 else { return rows }
        let endsElsewhere = model.draft.plugins.count { !$0.value && model.draft.pluginRows[$0.key]?.shared == true }
        if endsElsewhere > 0 { rows.append(V.paragraph(W.alsoTurnsOffElsewhere(endsElsewhere), color: PaperPalette.inkSoft)) }
        let cancel = V.button(String(localized: .Configuration.cancel), primary: false, enabled: model.canLeave) { [weak self, weak presenter] in
            guard let presenter else { return }
            self?.confirmDiscard(from: presenter) {}
        }
        let saveTitle = model.saving ? String(localized: .Configuration.makeupSaving) : model.draft.saveTitle()
        let symbol = model.draft.needsCheck ? DeviceOwnerCheck.current().symbol : nil
        let save = V.button(saveTitle, primary: true, enabled: model.canSave, symbol: symbol) { [weak model] in
            Task { await model?.save() }
        }
        let text = V.label(W.changes(n), style: .footnote, weight: .semibold)
        text.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        let larger = presenter.traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        let buttons = V.stack([cancel, save], axis: larger ? .vertical : .horizontal, gap: 8)
        if larger {
            // The bar stays on screen under the list, so at accessibility sizes its words stop growing at
            // the persona line's size and leave the list room on a short phone.
            V.cap(text, style: .footnote, weight: .semibold, largest: 22)
            for button in [cancel, save] { V.capTitle(button, largest: 22) }
            rows.append(V.stack([text, buttons], gap: 4))
        } else {
            let line = V.stack([text, UIView(), buttons], axis: .horizontal, gap: 4)
            line.alignment = .center
            rows.append(line)
        }
        return rows
    }

    private func clear(_ stack: UIStackView) {
        for view in stack.arrangedSubviews { view.removeFromSuperview() }
    }
}
