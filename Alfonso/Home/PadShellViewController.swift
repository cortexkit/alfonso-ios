import UIKit

final class PadShellViewController: UIViewController, HomeShell, UIAdaptivePresentationControllerDelegate, UIGestureRecognizerDelegate {
    static let railWidth: CGFloat = 72
    static let retainedChatCount = 3

    private(set) lazy var keyboardShortcuts = HomeKeyboardCommandTarget(
        agentIDs: { [weak self] in self?.railItems.map(\.agentID) ?? [] },
        focusedAgentID: { [weak self] in self?.focusedAgentID },
        openAgent: { [weak self] in self?.openBoard($0) },
        openGrid: { [weak self] in self?.openGrid() },
        openBell: { [weak self] in self?.onBell?() })
    override var keyCommands: [UIKeyCommand]? { keyboardShortcuts.commands }

    var makeSectionPage: ((HomeSection) -> UIViewController?)?
    var onMenu: (() -> Void)?
    var onFilter: (() -> Void)?
    var onEmptyAction: ((HomeEmptyState.Action) -> Void)?
    var onBell: (() -> Void)?
    var onSettings: (() -> Void)?
    var onVisibilityChanged: ((Bool) -> Void)?
    var onSectionChanged: ((HomeSection) -> Void)?
    var onChatMounted: ((String) -> Void)?
    var onPresenceChatChanged: ((String?) -> Void)?
    var onChatLeft: ((String) -> Void)?
    private var shownChat: String?

    private let attention: AttentionModel
    private let openAsk: (AskRoute) -> Void
    private weak var pageProvider: HomePageProviding?
    let chrome = PadShellChrome()
    var drawerCard: UIView { surface }
    var railItems: [DockItem] { chrome.fleet }
    var focusedAgentID: String? { chrome.focusedID }
    var showsGrid: Bool { chrome.gridSelected }
    var boardPageShowing: Bool { section == .alfonsos && showsGrid }
    private(set) var section: HomeSection = .alfonsos
    var selection: HomeShellSelection {
        let pane: HomeAgentPane
        if detailsSheet != nil || pendingDetails { pane = .details }
        else if section == .alfonsos, !showsGrid, Self.hasFirstResponder(in: chat) { pane = .chat }
        else { pane = phonePane }
        return HomeShellSelection(agentID: focusedAgentID, section: section, pane: pane, showsGrid: showsGrid)
    }

    private let surface = UIView()
    private let content = UIView()
    private let desk = UIView()
    private let board = UIView()
    private let chat = UIView()
    private let chatTitle = UIButton(configuration: .glass())
    private let checkingTitle = ConversationFreshnessTitleView(frame: .zero)
    private var checkingTitleWidth: NSLayoutConstraint?
    private var checkingTitleHeight: NSLayoutConstraint?
    private var checkingTitleContentWidth: NSLayoutConstraint?
    private let searchButton = UIButton(configuration: .glass())
    private let chatDetailButton = UIButton(configuration: .glass())
    private lazy var chatDetail = ChatDetailGear(button: chatDetailButton, host: self)
    private var chatColumn: ChatDetailColumn?
    private let infoButton = UIButton(configuration: .glass())
    private let sectionTitle = UILabel()
    private let sectionAdd = UIButton(configuration: .glass())
    private var sectionAddAction: (() -> Void)?
    private var boardWidth: NSLayoutConstraint?
    private(set) var gridPage: PadAgentGrid?
    private var sectionPage: UIViewController?
    private var boardPage: UIViewController?
    private var chatPage: UIViewController?
    private var mountedAgentID: String?
    private var detailsSheet: PadDetailsSheet?
    private var pendingDetails = false
    private var phonePane = HomeAgentPane.board
    private var isCovered = false
    private var isOnscreen = false
    private var presenceChat: String?

    init(pageProvider: HomePageProviding, attention: AttentionModel, openAsk: @escaping (AskRoute) -> Void) {
        self.pageProvider = pageProvider
        self.attention = attention
        self.openAsk = openAsk
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        surface.backgroundColor = AgentPagePalette.UIColors.paper
        Self.pin(surface, in: view)
        let rail = PadAgentRail(
            chrome: chrome, openMenu: { [weak self] in self?.onMenu?() },
            openGrid: { [weak self] in self?.openGrid() }, openAgent: { [weak self] in self?.openBoard($0) },
            openBell: { [weak self] in self?.onBell?() }, openSettings: { [weak self] in self?.onSettings?() })
        addChild(rail)
        for child in [rail.view!, content] {
            child.translatesAutoresizingMaskIntoConstraints = false
            surface.addSubview(child)
            NSLayoutConstraint.activate([
                child.topAnchor.constraint(equalTo: surface.topAnchor),
                child.bottomAnchor.constraint(equalTo: surface.bottomAnchor),
            ])
        }
        NSLayoutConstraint.activate([
            rail.view.leadingAnchor.constraint(equalTo: surface.leadingAnchor),
            rail.view.widthAnchor.constraint(equalToConstant: Self.railWidth),
            content.leadingAnchor.constraint(equalTo: rail.view.trailingAnchor),
            content.trailingAnchor.constraint(equalTo: surface.trailingAnchor),
        ])
        rail.didMove(toParent: self)
        installDesk()
        updateContent()
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        boardWidth?.constant = view.bounds.width > view.bounds.height ? 360 : 340
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let margins = view.homeWindowCornerMargins()
        // The rail is too narrow to move Menu sideways, so it clears the
        // controls vertically. The grid title can sit beside them.
        let railTop = max(0, margins.top - view.safeAreaInsets.top)
        let leading = view.effectiveUserInterfaceLayoutDirection == .rightToLeft ? margins.right : margins.left
        let gridLeading = max(0, leading - Self.railWidth)
        if chrome.railMinimumTop != railTop { chrome.railMinimumTop = railTop }
        if chrome.gridTitleMinimumLeading != gridLeading { chrome.gridTitleMinimumLeading = gridLeading }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        onVisibilityChanged?(true)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        isOnscreen = true
        updatePageVisibility()
        if pendingDetails {
            pendingDetails = false
            presentDetails()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        // A tool presented by the chat still belongs to that chat.
        guard presentedViewController == nil else { return }
        isOnscreen = false
        updatePageVisibility()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        onVisibilityChanged?(false)
    }

    func setFleet(_ items: [DockItem], focusedID: String?, mainAgentID: String?) {
        let previous = focusedAgentID
        chrome.fleet = items
        chrome.focusedID = [focusedID, previous, mainAgentID].compactMap { $0 }
            .first { id in items.contains { $0.agentID == id } } ?? items.first?.agentID
        if previous != focusedAgentID {
            dismissDetails()
            if focusedAgentID == nil { chrome.gridSelected = true }
            if isViewLoaded, section == .alfonsos { updateContent() }
        }
        updateChatTitle()
    }

    func setAttention(count: Int, showsBell: Bool) { chrome.bellCount = count }
    func setFilterMark(_ mark: FilterMark) { chrome.fleetFilterMark = mark }
    func fleetPolled() {}

    func setCovered(_ covered: Bool) {
        isCovered = covered
        updatePageVisibility()
    }

    func setSectionAddAction(_ action: (() -> Void)?) {
        sectionAddAction = action
        sectionAdd.isHidden = action == nil
    }

    func show(_ next: HomeSection) {
        guard next != section else { return }
        section = next
        dismissDetails()
        setSectionAddAction(nil)
        loadViewIfNeeded()
        updateContent()
        onSectionChanged?(next)
    }

    func openGrid() {
        chrome.gridSelected = true
        phonePane = .board
        dismissDetails()
        if section != .alfonsos { show(.alfonsos) } else { updateContent() }
    }

    func openBoard(_ agentID: String) {
        guard chrome.fleet.contains(where: { $0.agentID == agentID }) else { return }
        dismissDetails()
        chrome.focusedID = agentID
        chrome.gridSelected = false
        phonePane = .board
        loadViewIfNeeded()
        if section != .alfonsos { show(.alfonsos) } else { updateContent() }
    }

    func openChat(_ agentID: String) -> AlfonChatViewController? {
        openBoard(agentID)
        guard focusedAgentID == agentID, !showsGrid else { return nil }
        phonePane = .chat
        return chatPage as? AlfonChatViewController
    }

    func rebuildChat(for agentID: String) {
        guard agentID == mountedAgentID else { return }
        unmountChat()
        mountChat(agentID)
        updatePageVisibility()
    }

    func restoreSelection(_ selection: HomeShellSelection) {
        chrome.gridSelected = selection.showsGrid || focusedAgentID == nil
        phonePane = selection.pane == .chat ? .chat : .board
        if selection.section != section { show(selection.section) } else { updateContent() }
        pendingDetails = selection.pane == .details && !showsGrid && section == .alfonsos
    }

    func releasePages() {
        dismissDetails()
        unmountDesk()
        removeSection()
    }

    private func installDesk() {
        Self.pin(desk, in: content)
        // Watch where touches begin without recognizing or delaying a touch.
        let touchObserver = UITapGestureRecognizer()
        touchObserver.cancelsTouchesInView = false
        touchObserver.delaysTouchesBegan = false
        touchObserver.delaysTouchesEnded = false
        touchObserver.delegate = self
        desk.addGestureRecognizer(touchObserver)
        for child in [board, chat] {
            desk.addSubview(child)
            child.translatesAutoresizingMaskIntoConstraints = false
        }
        let width = board.widthAnchor.constraint(equalToConstant: 340)
        boardWidth = width
        let divider = UIView()
        divider.backgroundColor = AgentPagePalette.UIColors.hairline
        divider.translatesAutoresizingMaskIntoConstraints = false
        desk.addSubview(divider)

        configure(chatTitle, title: "", action: { [weak self] in self?.presentDetails() })
        configure(searchButton, symbol: "magnifyingglass", label: String(localized: .Home.chatSearchButton), action: { [weak self] in
            (self?.chatPage as? AlfonChatViewController)?.openHistorySearch()
        })
        searchButton.isEnabled = false
        configure(infoButton, symbol: "info.circle", label: String(localized: .Home.deskDetails), action: { [weak self] in self?.presentDetails() })
        configure(chatDetailButton, symbol: ChatDetailGear.symbol, label: ChatDetailGear.accessibilityLabel)
        chatDetail.follow(nil)
        registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (controller: Self, _) in
            controller.chatColumn?.updateLimit()
        }
        let actions = UIStackView(arrangedSubviews: [searchButton, chatDetailButton, infoButton])
        actions.spacing = 4
        let space = UIView()
        space.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)
        let header = UIStackView(arrangedSubviews: [chatTitle, space, actions])
        header.alignment = .center
        header.spacing = 4
        installCheckingTitle(in: header)
        chatTitle.setContentHuggingPriority(.required, for: .horizontal)
        chatTitle.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        actions.arrangedSubviews.forEach { control in
            control.widthAnchor.constraint(equalToConstant: 40).isActive = true
        }
        header.translatesAutoresizingMaskIntoConstraints = false
        desk.addSubview(header)

        NSLayoutConstraint.activate([
            board.leadingAnchor.constraint(equalTo: desk.leadingAnchor), width,
            board.topAnchor.constraint(equalTo: desk.topAnchor), board.bottomAnchor.constraint(equalTo: desk.bottomAnchor),
            divider.leadingAnchor.constraint(equalTo: board.trailingAnchor), divider.widthAnchor.constraint(equalToConstant: 1),
            divider.topAnchor.constraint(equalTo: desk.topAnchor), divider.bottomAnchor.constraint(equalTo: desk.bottomAnchor),
            header.leadingAnchor.constraint(equalTo: divider.trailingAnchor, constant: 12),
            header.trailingAnchor.constraint(equalTo: desk.trailingAnchor, constant: -12),
            header.topAnchor.constraint(equalTo: desk.safeAreaLayoutGuide.topAnchor),
            header.heightAnchor.constraint(equalToConstant: 52),
            chat.leadingAnchor.constraint(equalTo: divider.trailingAnchor), chat.trailingAnchor.constraint(equalTo: desk.trailingAnchor),
            chat.topAnchor.constraint(equalTo: header.bottomAnchor), chat.bottomAnchor.constraint(equalTo: desk.bottomAnchor),
        ])
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if touch.view?.isDescendant(of: chat) == true {
            phonePane = .chat
        } else if touch.view?.isDescendant(of: board) == true {
            phonePane = .board
        }
        return false
    }

    private static func hasFirstResponder(in view: UIView) -> Bool {
        view.isFirstResponder || view.subviews.contains { hasFirstResponder(in: $0) }
    }

    private func configure(_ button: UIButton, title: String? = nil, symbol: String? = nil,
                           label: String? = nil, action: (() -> Void)? = nil) {
        button.configuration?.title = title
        // The phone's title row draws a fixed 17-pt medium symbol that keeps
        // its size when text grows; a scaling symbol would outgrow these
        // controls at the accessibility sizes.
        button.configuration?.image = symbol.flatMap {
            UIImage(systemName: $0, withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .medium))
        }
        button.configuration?.baseForegroundColor = AgentPagePalette.UIColors.ink
        button.configuration?.titleLineBreakMode = .byTruncatingTail
        button.accessibilityLabel = label
        // A long press at the accessibility sizes shows this button in the
        // system's large content viewer, as the title rows do.
        button.largeContentImage = button.configuration?.image
        button.largeContentTitle = label
        if let action { button.addAction(UIAction { _ in action() }, for: .touchUpInside) }
    }

    private func updateContent() {
        guard isViewLoaded else { return }
        if section != .alfonsos {
            unmountDesk()
            unmountGrid()
            desk.isHidden = true
            installSection()
        } else if showsGrid || focusedAgentID == nil {
            unmountDesk()
            removeSection()
            desk.isHidden = true
            mountGrid()
        } else if let agentID = focusedAgentID {
            unmountGrid()
            removeSection()
            desk.isHidden = false
            mountDesk(agentID)
        }
        updatePageVisibility()
    }

    private func mountGrid() {
        guard gridPage == nil else { return }
        let page = PadAgentGrid(
            chrome: chrome, attention: attention,
            openAgent: { [weak self] in self?.openBoard($0) }, openAsk: openAsk,
            openFilter: { [weak self] in self?.onFilter?() },
            onEmptyAction: { [weak self] in self?.onEmptyAction?($0) })
        gridPage = page
        mount(page, in: content)
    }

    private func unmountGrid() {
        let page = gridPage
        gridPage = nil
        unmount(page)
    }

    private func mountDesk(_ agentID: String) {
        guard mountedAgentID != agentID else { return }
        unmountDesk()
        mountedAgentID = agentID
        if let page = pageProvider?.boardController(for: agentID) {
            (page as? HomeBoardPage)?.isInView = false
            boardPage = page
            mount(page, in: board)
        }
        mountChat(agentID)
        updateChatTitle()
    }

    private func mountChat(_ agentID: String) {
        guard let page = pageProvider?.chatController(for: agentID) else { return }
        chatPage = page
        chatDetailButton.isHidden = !(page is AlfonChatViewController || page is EmptyChatPane)
        chatDetail.follow(page as? AlfonChatViewController)
        checkingTitle.follow((page as? AlfonChatViewController)?.freshness) { [weak self] in
            self?.updateChatTitle(animated: true)
        }
        if let page = page as? AlfonChatViewController {
            page.onSearchAvailabilityChanged = { [weak self] in self?.updateChatSearch() }
        }
        (page as? HomeChatPage)?.paintsFirstPageGradually = false
        if let page = page as? AlfonChatViewController {
            addChild(page)
            page.additionalSafeAreaInsets = .zero
            let body = page.view!
            body.translatesAutoresizingMaskIntoConstraints = false
            chat.addSubview(body)
            NSLayoutConstraint.activate([
                body.topAnchor.constraint(equalTo: chat.topAnchor),
                body.bottomAnchor.constraint(equalTo: chat.bottomAnchor),
            ])
            chatColumn = ChatDetailColumn(chat: page, in: self, available: chat.safeAreaLayoutGuide)
            page.didMove(toParent: self)
        } else {
            mount(page, in: chat)
        }
        updateChatTitle()
        updateChatSearch()
        onChatMounted?(agentID)
    }

    private func unmountChat() {
        let page = chatPage
        chatPage = nil
        chatDetail.follow(nil)
        chatColumn?.detach()
        chatColumn = nil
        checkingTitle.stopFollowing()
        updateChatTitle()
        (page as? HomeChatPage)?.isInView = false
        (page as? AlfonChatViewController)?.onSearchAvailabilityChanged = nil
        unmount(page)
        if let page = page as? AlfonChatViewController {
            // The compact pager frames this cached view directly when it is reparented.
            page.view.translatesAutoresizingMaskIntoConstraints = true
        }
    }

    private func unmountDesk() {
        mountedAgentID = nil
        let page = boardPage
        boardPage = nil
        (page as? HomeBoardPage)?.isInView = false
        unmount(page)
        pageProvider?.boardDidDetach()
        unmountChat()
    }

    private func installCheckingTitle(in header: UIStackView) {
        checkingTitle.nameLabel.textColor = AgentPagePalette.UIColors.ink
        checkingTitle.nameLabel.lineBreakMode = .byTruncatingTail
        checkingTitle.translatesAutoresizingMaskIntoConstraints = false
        chatTitle.addSubview(checkingTitle)
        NSLayoutConstraint.activate([
            checkingTitle.centerXAnchor.constraint(equalTo: chatTitle.centerXAnchor),
            checkingTitle.centerYAnchor.constraint(equalTo: chatTitle.centerYAnchor),
        ])
        checkingTitleContentWidth = checkingTitle.widthAnchor.constraint(lessThanOrEqualTo: chatTitle.widthAnchor)
        let width = chatTitle.widthAnchor.constraint(equalToConstant: 0)
        width.priority = .defaultHigh
        checkingTitleWidth = width
        checkingTitleHeight = chatTitle.heightAnchor.constraint(equalTo: header.heightAnchor)
        header.addInteraction(UILargeContentViewerInteraction())
        updateCheckingTitleFonts()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (controller: Self, _) in
            controller.updateCheckingTitleFonts()
        }
    }

    private func updateCheckingTitleFonts() {
        let nameFont = ConversationTitleTypography.nameFont(compatibleWith: traitCollection)
        checkingTitle.nameLabel.font = nameFont
        chatTitle.configuration?.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer {
            var attributes = $0
            attributes.font = nameFont
            return attributes
        }
        checkingTitle.updateCaptionFont(compatibleWith: traitCollection)
        let showsLargeContent = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        chatTitle.showsLargeContentViewer = showsLargeContent
        // The header hosts the large content viewer interaction; the glyphs
        // join it where the title does, at the accessibility sizes.
        searchButton.showsLargeContentViewer = showsLargeContent
        chatDetailButton.showsLargeContentViewer = showsLargeContent
        infoButton.showsLargeContentViewer = showsLargeContent
        sizeCheckingTitle()
    }

    private func updateChatTitle(animated: Bool = false) {
        let name = chrome.fleet.first { $0.agentID == focusedAgentID }?.displayName
        let shows = (chatPage as? AlfonChatViewController)?.freshness.isCheckingConversationFreshness == true
        let changed = checkingTitle.isHidden == shows
        checkingTitle.nameLabel.text = name
        checkingTitle.isHidden = !shows
        chatTitle.configuration?.title = shows ? nil : name
        chatTitle.accessibilityLabel = name.map { String(localized: .Home.titleButtonSpoken(name: $0)) }
        checkingTitle.updateAccessibility(of: chatTitle)
        sizeCheckingTitle()
        if changed && animated && view.window != nil {
            UIView.animate(withDuration: 0.25, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.view.layoutIfNeeded()
            }
        }
    }

    private func sizeCheckingTitle() {
        let shows = !checkingTitle.isHidden
        if shows {
            let insets = chatTitle.configuration?.contentInsets ?? .zero
            let size = checkingTitle.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
            checkingTitleWidth?.constant = ceil(size.width) + insets.leading + insets.trailing
        }
        checkingTitleWidth?.isActive = shows
        checkingTitleHeight?.isActive = shows
        checkingTitleContentWidth?.isActive = shows
        chatTitle.setContentHuggingPriority(shows ? .defaultLow : .required, for: .horizontal)
        view.setNeedsLayout()
    }

    private func updateChatSearch() {
        searchButton.isEnabled = (chatPage as? AlfonChatViewController)?.searchAvailability.isVisible == true
    }

    private func updatePageVisibility() {
        let deskVisible = isOnscreen && section == .alfonsos && !showsGrid && !isCovered && detailsSheet == nil
        (boardPage as? HomeBoardPage)?.isInView = deskVisible
        (chatPage as? HomeChatPage)?.isInView = deskVisible
        let shown = section == .alfonsos && !showsGrid && !isCovered && chatPage != nil ? focusedAgentID : nil
        if shown != shownChat {
            let left = shownChat
            shownChat = shown
            if let left { onChatLeft?(left) }
        }
        let next = deskVisible && chatPage != nil ? focusedAgentID : nil
        if next != presenceChat {
            presenceChat = next
            onPresenceChatChanged?(next)
        }
    }

    private func installSection() {
        removeSection()
        guard let page = makeSectionPage?(section) else { return }
        sectionPage = page
        mount(page, in: content)
        sectionTitle.text = section.title
        sectionTitle.font = .preferredFont(forTextStyle: .headline)
        sectionTitle.textColor = AgentPagePalette.UIColors.ink
        sectionTitle.accessibilityTraits.insert(.header)
        configure(sectionAdd, symbol: "plus", label: String(localized: .Home.deskAddRoom))
        sectionAdd.removeAction(identifiedBy: UIAction.Identifier("pad-section-add"), for: .touchUpInside)
        sectionAdd.addAction(UIAction(identifier: UIAction.Identifier("pad-section-add")) { [weak self] _ in
            self?.sectionAddAction?()
        }, for: .touchUpInside)
        let bar = UIStackView(arrangedSubviews: [sectionTitle, UIView(), sectionAdd])
        bar.alignment = .center
        bar.backgroundColor = AgentPagePalette.UIColors.paper
        bar.translatesAutoresizingMaskIntoConstraints = false
        page.view.addSubview(bar)
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: page.view.leadingAnchor, constant: 20),
            bar.trailingAnchor.constraint(equalTo: page.view.trailingAnchor, constant: -20),
            bar.topAnchor.constraint(equalTo: content.safeAreaLayoutGuide.topAnchor),
            bar.heightAnchor.constraint(equalToConstant: 52),
        ])
        page.additionalSafeAreaInsets.top = 52
        sectionAdd.isHidden = sectionAddAction == nil
    }

    private func removeSection() {
        let page = sectionPage
        sectionPage = nil
        unmount(page)
    }

    func presentDetails() {
        guard isOnscreen, !isCovered, presentedViewController == nil, section == .alfonsos, !showsGrid,
              let agentID = focusedAgentID, let page = pageProvider?.detailsController(for: agentID) else { return }
        let sheet = PadDetailsSheet(page: page)
        sheet.modalPresentationStyle = .formSheet
        sheet.presentationController?.delegate = self
        sheet.onClose = { [weak self] in self?.dismissDetails(animated: true) }
        detailsSheet = sheet
        updatePageVisibility()
        present(sheet, animated: true)
    }

    func dismissDetails(animated: Bool = false) {
        pendingDetails = false
        guard let sheet = detailsSheet else { return }
        sheet.stopShowingPage()
        sheet.dismiss(animated: animated) { [weak self, weak sheet] in
            if let sheet { self?.finishDetails(sheet) }
        }
        if !animated { finishDetails(sheet) }
    }

    private func finishDetails(_ sheet: PadDetailsSheet) {
        guard detailsSheet === sheet else { return }
        sheet.releasePage()
        detailsSheet = nil
        pageProvider?.detailsDidDetach()
        updatePageVisibility()
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        guard let sheet = presentationController.presentedViewController as? PadDetailsSheet else { return }
        finishDetails(sheet)
    }

    private func mount(_ page: UIViewController, in host: UIView) {
        addChild(page)
        page.additionalSafeAreaInsets = .zero
        Self.pin(page.view, in: host)
        page.didMove(toParent: self)
    }

    private func unmount(_ page: UIViewController?) {
        guard let page else { return }
        page.willMove(toParent: nil)
        page.view.removeFromSuperview()
        page.removeFromParent()
    }

    fileprivate static func pin(_ child: UIView, in host: UIView) {
        host.addSubview(child)
        child.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            child.topAnchor.constraint(equalTo: host.topAnchor), child.bottomAnchor.constraint(equalTo: host.bottomAnchor),
            child.leadingAnchor.constraint(equalTo: host.leadingAnchor), child.trailingAnchor.constraint(equalTo: host.trailingAnchor),
        ])
    }
}

private final class PadDetailsSheet: UIViewController {
    private var page: UIViewController?
    var onClose: (() -> Void)?

    init(page: UIViewController) {
        self.page = page
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = AgentPagePalette.UIColors.paper
        guard let page else { return }
        addChild(page)
        page.additionalSafeAreaInsets = UIEdgeInsets(top: 48, left: 0, bottom: 0, right: 0)
        PadShellViewController.pin(page.view, in: view)
        page.didMove(toParent: self)
        let close = UIButton(configuration: .glass())
        close.configuration?.image = UIImage(systemName: "xmark")
        close.accessibilityLabel = String(localized: .Home.pkgClose)
        close.addAction(UIAction { [weak self] _ in self?.onClose?() }, for: .touchUpInside)
        close.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(close)
        NSLayoutConstraint.activate([
            close.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 4),
            close.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
            close.widthAnchor.constraint(equalToConstant: 44), close.heightAnchor.constraint(equalToConstant: 44),
        ])
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        (page as? HomeDetailsPage)?.isInView = true
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        stopShowingPage()
    }

    func stopShowingPage() { (page as? HomeDetailsPage)?.isInView = false }

    func releasePage() {
        stopShowingPage()
        guard let page, page.parent === self else { return }
        self.page = nil
        page.willMove(toParent: nil)
        page.view.removeFromSuperview()
        page.removeFromParent()
    }
}
