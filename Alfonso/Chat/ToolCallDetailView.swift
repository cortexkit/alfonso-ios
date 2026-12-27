import UIKit
import Observation

/// A sheet over the conversation, with one timeline position shared by all tabs.
@MainActor
final class ToolCallDetailViewController: UIViewController {
    typealias Prepare = @MainActor (AgentToolCall, CGFloat, UIContentSizeCategory) async -> ToolCallPageContent

    private(set) var call: AgentToolCall
    private(set) var selectedTab: ToolCallPageTab
    private(set) var templatePage: ToolPageViewController?
    private var exact: AgentToolCall?
    /// The heading that the call's page brings along.
    private var pageTitle: String?
    private let noticeStore: SessionNoticesStore?
    private let display: ToolDisplayStore?
    private var search: ResumedSearch?
    private var followedSearchKey: String?
    private var searchTask: Task<Void, Never>?
    private let author: String?
    private let contextDetails: ToolContextDetailsStore?
    private let messages: (@MainActor () -> [AgentTranscriptMessage])?
    private let prepare: Prepare?
    private let needsInitialRead: Bool
    /// The chat's pages cut a call's arguments and carry none of its output,
    /// so the sheet reads the whole call once and says how that went.
    private enum WholeRead { case notAsked, reading, read, failed }
    private var wholeRead: WholeRead
    private var history = ToolCallPageHistory()
    private var historyTask: Task<Void, Never>?
    private var factsTask: Task<Void, Never>?
    private var noticeTask: Task<Void, Never>?
    private var loadTask: Task<Void, Never>?
    /// Counts the seconds of a call that runs.
    private var runningClock: Task<Void, Never>?
    private var appeared = false

    private let heading = UILabel()
    private let facts = UILabel()
    private let standing = UILabel()
    private let seal = UILabel()
    private let scroll = UIScrollView()
    private let stack = UIStackView()
    private let pane = UIView()
    private let tabs = UISegmentedControl(items: ToolCallPageTab.allCases.map(\.title))
    let toolBody: ToolCallContextTab
    private let count = UILabel()
    private lazy var previousButton = pageButton(symbol: "chevron.left", name: String(localized: .Chat.stepBefore), action: #selector(previousCall))
    private lazy var nextButton = pageButton(symbol: "chevron.right", name: String(localized: .Chat.stepNext), action: #selector(nextCall))
    private var noticeStack: UIStackView?
    private var noticesToDraw: [SessionNotice] = []
    private var noticeWidth: CGFloat = 0
    private var noticePreparation: Task<Void, Never>?
    var openNoticePage: ((NoticeCardSource, UIViewController) -> Void)?
    private var cards: [UIView] = []
    /// Called once the sheet has closed, by its Close button or by a swipe
    /// down. A swipe that is let go and springs back never calls it.
    var onDismiss: (() -> Void)?

    fileprivate enum Row {
        /// A field or sender name above its value.
        case caption(String)
        /// Monospaced, selectable words: a field's value or the raw arguments.
        case value(String)
        /// Plain, selectable prose in the system body font.
        case prose(String)
        /// A labelled fact: the caption on the left, the answer on the right.
        case fact(caption: String, value: String)
        /// A note with a glyph, for the one thing the reader must not miss.
        case note(String)
    }

    private struct Section {
        let title: String?
        let rows: [Row]
    }

    init(call: AgentToolCall, notices: SessionNoticesStore? = nil, content: ToolCallPageContent? = nil,
         author: String? = nil, contextDetails: ToolContextDetailsStore? = nil,
         display: ToolDisplayStore? = nil, computerName: String? = nil,
         readContext: @escaping ToolCallContextTab.Read = { .missingOperation },
         messages: (@MainActor () -> [AgentTranscriptMessage])? = nil, prepare: Prepare? = nil) {
        self.call = call
        toolBody = ToolCallContextTab(call: call, computerName: computerName, read: readContext)
        noticeStore = notices
        self.display = display
        self.author = author
        self.contextDetails = contextDetails
        self.messages = messages
        self.prepare = prepare
        // A chat that couldn't read the whole call leaves the sheet to try.
        // A call that still runs has no result to read: the sheet draws what
        // the chat holds, and reads the call when it has ended (`follow`), as
        // the desktop's call dialog does.
        needsInitialRead = prepare != nil && content?.exact == nil && call.messageOrdinal != nil && call.phase != .running
        wholeRead = content?.exact != nil ? .read : needsInitialRead ? .reading : .notAsked
        exact = content?.exact
        templatePage = content?.template
        pageTitle = content?.title
        selectedTab = .initial
        super.init(nibName: nil, bundle: nil)
    }

    deinit {
        searchTask?.cancel()
        historyTask?.cancel()
        factsTask?.cancel()
        noticeTask?.cancel()
        noticePreparation?.cancel()
        loadTask?.cancel()
        runningClock?.cancel()
    }

    private func observeNotices() {
        guard let noticeStore else { return }
        noticeTask?.cancel()
        let call = call
        noticesToDraw = noticeStore.notices(for: call)
        prepareNotices()
        noticeTask = Task { [weak self] in
            for await notices in Observations({ @MainActor in
                _ = AgentCreatureDirectory.shared.entries
                return noticeStore.notices(for: call)
            }) {
                guard let self, !Task.isCancelled else { return }
                noticesToDraw = notices
                prepareNotices()
            }
        }
    }

    private func startFollowingHistory() {
        guard let messages else { return }
        historyTask = Task { [weak self] in
            for await snapshot in Observations(messages) {
                // Enumerating a chat's full history should not delay live updates.
                let indexed = await Task.detached { ToolCallPageHistory(snapshot) }.value
                guard let self, !Task.isCancelled else { return }
                history = indexed
                if let now = history.item(for: call)?.call, now.messageOrdinal != nil, now.phase != .running,
                   call.messageOrdinal == nil || call.phase == .running {
                    follow(now)
                }
                updatePosition()
                observeFacts()
            }
        }
    }

    /// The title remains visible on every tab, even when the sheet covers
    /// the chat. Keep its record current without replacing the raw input.
    private func followSearch() {
        let isResume = ResumedSearch.matches(call) || ResumedSearch.matches(shownCall)
        guard isResume else {
            search = nil
            stopFollowingSearch()
            return
        }
        // A whole-call read can match by ordinal and call id alone. In that
        // case it has no record key of its own; keep the tapped row's key.
        let key = call.callKey ?? shownCall.callKey
        let search = ResumedSearch(key: key, records: display?.cache.records ?? [:], starts: display?.cache.starts ?? [:])
        self.search = search
        showTitle(search.title)
        guard followedSearchKey != key else { return }
        stopFollowingSearch()
        guard appeared, let display, let key, !key.isEmpty else { return }
        followedSearchKey = key
        display.setPageOnScreen(true)
        searchTask = Task { [weak self] in
            for await current in Observations({ @MainActor in
                ResumedSearch(key: key, records: display.cache.records, starts: display.cache.starts)
            }) {
                guard let self, !Task.isCancelled else { return }
                guard current != self.search else { continue }
                self.search = current
                showTitle(current.title)
                if selectedTab == .view { drawTab() }
            }
        }
    }

    private func stopFollowingSearch() {
        guard let searchTask else { return }
        searchTask.cancel()
        followedSearchKey = nil
        self.searchTask = nil
        display?.setPageOnScreen(false)
    }

    private func showTitle(_ words: String) {
        title = words
        heading.text = words
        heading.largeContentTitle = words
        // The entire query is selectable in the scrollable View tab.
        heading.numberOfLines = search == nil ? 0 : 1
    }

    private func observeFacts() {
        factsTask?.cancel()
        let item = history.item(for: call)
        let call = item?.call ?? call
        let contextDetails = contextDetails
        let messageID = item?.messageID
        templatePage?.showReads(in: messageID)
        updateFacts(for: call, details: messageID.flatMap { contextDetails?.details(for: call, messageID: $0) })
        guard let contextDetails, let messageID else { return }
        factsTask = Task { [weak self] in
            for await details in Observations({ @MainActor in contextDetails.details(for: call, messageID: messageID) }) {
                guard let self, !Task.isCancelled else { return }
                updateFacts(for: call, details: details)
            }
        }
    }

    private func updateFacts(for call: AgentToolCall, details: ToolContextDetails?) {
        let fileTitle = call.pageFileTitle ?? self.call.pageFileTitle
        let header = ToolCallPageHeader(call: call, title: fileTitle?.name ?? call.name,
                                        subtitle: fileTitle?.folder, author: author)
        showTitle(search?.title ?? pageTitle ?? header.title)
        let tokens: String?
        if details?.notSent == true {
            tokens = String(localized: .Chat.stepNotSent)
        } else {
            tokens = details?.tokens.flatMap { $0 >= 0 ? $0 : nil }.map {
                String(localized: .Chat.stepTokens(
                    number: (details?.isEstimated == true ? "~" : "") + ChatFold.thousands(UInt64($0)), count: Int(clamping: $0)))
            }
        }
        facts.text = [header.clock, header.duration.map { String(localized: .Chat.stepDuration(duration: $0)) }, header.author, tokens]
            .compactMap { $0 }.joined(separator: " · ")
        facts.isHidden = facts.text?.isEmpty != false
        standing.text = header.outcome.flatMap { outcome in
            if outcome == .running { return [outcome.label, header.elapsed].compactMap { $0 }.joined(separator: " · ") }
            return outcome.isDanger ? outcome.label : nil
        }
        runningClock?.cancel()
        runningClock = header.outcome != .running ? nil : call.startedAtMs.map { began in
            ChatRunningTime.follow(began: began) { [weak self] words in
                self?.standing.text = [ToolCallPageHeader.Outcome.running.label, words].compactMap { $0 }.joined(separator: " · ")
                return self != nil
            }
        }
        standing.isHidden = standing.text == nil
        standing.textColor = header.outcome?.isDanger == true ? .systemRed : AgentPagePalette.UIColors.inkSoft
        seal.isHidden = details?.notSent != false || details?.isStamped != true || details?.isDropped == true
    }

    private func updatePosition() {
        let position = history.position(of: call)
        count.text = position.label
        previousButton.isEnabled = position.before != nil
        nextButton.isEnabled = position.after != nil
    }

    @objc private func previousCall() { step(-1) }
    @objc private func nextCall() { step(1) }

    @objc private func swipeCall(_ gesture: UISwipeGestureRecognizer) {
        step(gesture.direction == .left ? 1 : -1)
    }

    private func step(_ direction: Int) {
        let position = history.position(of: call)
        guard let item = direction < 0 ? position.before : position.after else { return }
        loadTask?.cancel()
        setTemplate(nil)
        pageTitle = nil
        call = item.call
        toolBody.setCall(item.call)
        exact = nil
        wholeRead = prepare == nil ? .notAsked : .reading
        noticesToDraw = []
        drawNotices([], measured: [:])
        scroll.setContentOffset(.zero, animated: false)
        updatePosition()
        followSearch()
        observeFacts()
        drawTab()
        observeNotices()
        loadContent(for: item.call)
    }

    /// A call that ran has ended and is stored: the sheet draws it, and reads
    /// the whole call, which then takes the place of what the chat held.
    /// Nothing else moves: the tab, the scroll position and the notices stay.
    private func follow(_ stored: AgentToolCall) {
        loadTask?.cancel()
        call = stored
        toolBody.setCall(stored)
        exact = nil
        wholeRead = prepare == nil ? .notAsked : .reading
        followSearch()
        drawTab()
        loadContent(for: stored)
    }

    private func loadContent(for call: AgentToolCall) {
        guard let prepare else { return }
        let width = max(1, view.bounds.width - 40)
        let category = traitCollection.preferredContentSizeCategory
        loadTask = Task { [weak self] in
            let content = await prepare(call, width, category)
            guard let self, !Task.isCancelled else { return }
            exact = content.exact
            pageTitle = content.title
            if let title = content.title, search == nil { showTitle(title) }
            wholeRead = content.exact != nil ? .read : call.phase == .running ? .notAsked : .failed
            setTemplate(content.template)
            followSearch()
            drawTab()
        }
    }

    private func setTemplate(_ page: ToolPageViewController?) {
        if let old = templatePage, old.parent != nil {
            old.willMove(toParent: nil)
            if appeared { old.beginAppearanceTransition(false, animated: false) }
            old.view.removeFromSuperview()
            if appeared { old.endAppearanceTransition() }
            old.removeFromParent()
        }
        templatePage = page
        if let page { mountTemplate(page) }
    }

    private func mountTemplate(_ page: ToolPageViewController) {
        page.dismissBeforeOpening = { [weak self] action in self?.dismiss(animated: true, completion: action) }
        page.openDetails = { [weak self] in self?.showDetails() }
        // Before any appearance: a page mounted under Raw or Tool must not
        // start reading as it appears.
        page.setTabShown(selectedTab == .view)
        addChild(page)
        if appeared { page.beginAppearanceTransition(true, animated: false) }
        installInPane(page.view)
        page.didMove(toParent: self)
        if appeared { page.endAppearanceTransition() }
    }

    private func prepareNotices() {
        noticePreparation?.cancel()
        let notices = noticesToDraw
        let width = max(0, view.bounds.width - 40)
        noticeWidth = width
        guard notices.contains(where: { $0.cardSource?.row != nil }) else {
            drawNotices(notices, measured: [:])
            return
        }
        guard width > 0 else { return }
        noticePreparation = Task { [weak self] in
            var measured: [Int: ToolRowMeasurement] = [:]
            for (index, notice) in notices.enumerated() {
                guard !Task.isCancelled else { return }
                if let source = notice.cardSource {
                    measured[index] = await NoticeCardView.prepare(source, width: width, textSize: RichTextStyleTable.contentSizeCategory)
                }
            }
            guard !Task.isCancelled else { return }
            self?.drawNotices(notices, measured: measured)
        }
    }

    private func drawNotices(_ notices: [SessionNotice], measured: [Int: ToolRowMeasurement]) {
        guard let noticeStack else { return }
        for view in noticeStack.arrangedSubviews {
            noticeStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        guard !notices.isEmpty else { return }
        let heading = UILabel()
        heading.text = String(localized: .Chat.stepNotices)
        heading.font = .preferredFont(forTextStyle: .subheadline)
        heading.textColor = AgentPagePalette.UIColors.inkSoft
        heading.accessibilityTraits = .header
        noticeStack.addArrangedSubview(heading)
        for (index, notice) in notices.enumerated() {
            if let measurement = measured[index], let source = notice.cardSource {
                let open: (() -> Void)? = source.page == nil || openNoticePage == nil ? nil : { [weak self] in
                    guard let self else { return }
                    openNoticePage?(source, navigationController ?? self)
                }
                noticeStack.addArrangedSubview(NoticeCardView(measurement: measurement, open: open))
                continue
            }
            let card = UIStackView()
            card.axis = .vertical
            card.backgroundColor = AgentPagePalette.UIColors.card
            card.layer.cornerRadius = 18
            let identity = notice.speaksFor.map { TranscriptAgentIdentity.resolve($0.agentId) }
            for row: Row in [.caption(identity.map { $0.name ?? String(localized: .Chat.anotherFonso) } ?? notice.senderName), .prose(TranscriptInjectedBlockFilter.unwrapNotice(notice.text))] {
                let detail = ToolCallDetailRowView()
                detail.configure(row: row)
                if case .caption = row, let identity {
                    detail.isAccessibilityElement = true
                    detail.accessibilityLabel = identity.voiceName
                }
                card.addArrangedSubview(detail)
            }
            noticeStack.addArrangedSubview(card)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if noticeStack != nil, noticeWidth != max(0, view.bounds.width - 40) { prepareNotices() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = AgentPagePalette.UIColors.paper

        let close = pageButton(symbol: "xmark", name: String(localized: .Chat.stepClose), action: #selector(closePage))
        close.accessibilityIdentifier = "call-page-close"
        configure(heading, style: .title2)
        heading.font = UIFontMetrics(forTextStyle: .title2).scaledFont(
            for: .systemFont(ofSize: 22, weight: .semibold), compatibleWith: traitCollection)
        heading.maximumContentSizeCategory = .extraExtraExtraLarge
        heading.accessibilityTraits = .header
        heading.accessibilityIdentifier = "call-page-title"
        heading.showsLargeContentViewer = true
        heading.isUserInteractionEnabled = true
        heading.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let bar = UIStackView(arrangedSubviews: [close, heading])
        bar.spacing = 12
        bar.alignment = .center
        bar.addInteraction(UILargeContentViewerInteraction())

        configure(facts, style: .footnote, color: AgentPagePalette.UIColors.inkSoft)
        facts.accessibilityIdentifier = "call-page-facts"
        configure(standing, style: .footnote)
        configure(seal, style: .footnote, color: AgentPagePalette.UIColors.brick)
        // The seal the chat's row carries, at the size of the words beside it.
        let mark = NSTextAttachment(image: ChatWorkMarks.seal)
        let side = ceil(UIFont.preferredFont(forTextStyle: .footnote).lineHeight)
        mark.bounds = CGRect(x: 0, y: -side / 4, width: side, height: side)
        let drop = NSMutableAttributedString(attachment: mark)
        drop.append(NSAttributedString(string: "  \(String(localized: .Chat.chatDropped))"))
        seal.attributedText = drop
        seal.accessibilityLabel = String(localized: .Chat.chatDropped)
        tabs.selectedSegmentIndex = selectedTab.rawValue
        tabs.accessibilityIdentifier = "call-page-tabs"
        tabs.addTarget(self, action: #selector(tabChanged), for: .valueChanged)

        let top = UIStackView(arrangedSubviews: [bar, divider(), facts, standing, seal, tabs, divider()])
        top.axis = .vertical
        top.spacing = 10
        top.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(top)

        pane.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(pane)
        installInPane(scroll)
        installInPane(toolBody)
        toolBody.accessibilityIdentifier = "call-page-tool-body"
        stack.axis = .vertical
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        for direction: UISwipeGestureRecognizer.Direction in [.left, .right] {
            let swipe = UISwipeGestureRecognizer(target: self, action: #selector(swipeCall(_:)))
            swipe.direction = direction
            view.addGestureRecognizer(swipe)
        }

        previousButton.accessibilityIdentifier = "call-page-previous"
        nextButton.accessibilityIdentifier = "call-page-next"
        configure(count, style: .footnote, color: AgentPagePalette.UIColors.inkSoft)
        count.textAlignment = .center
        count.accessibilityIdentifier = "call-page-position"
        let pager = UIStackView(arrangedSubviews: [previousButton, count, nextButton])
        pager.spacing = 8
        pager.alignment = .center
        let footer = UIStackView(arrangedSubviews: [divider(), pager])
        footer.axis = .vertical
        footer.spacing = 8
        footer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(footer)

        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: safe.topAnchor, constant: 14),
            top.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 20),
            top.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -20),
            pane.topAnchor.constraint(equalTo: top.bottomAnchor),
            pane.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            pane.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            pane.bottomAnchor.constraint(equalTo: footer.topAnchor),
            footer.leadingAnchor.constraint(equalTo: top.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: top.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -8),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 12),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -20),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -40),
        ])
        if noticeStore != nil {
            let notices = UIStackView()
            notices.axis = .vertical
            notices.spacing = 10
            noticeStack = notices
        }
        if let templatePage { mountTemplate(templatePage) }
        updatePosition()
        followSearch()
        observeFacts()
        drawTab()
        observeNotices()
        startFollowingHistory()
        if needsInitialRead { loadContent(for: call) }
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: ToolCallDetailViewController, _: UITraitCollection) in
            self.updateBorders()
        }
    }

    @objc private func closePage() {
        toolBody.setShown(false)
        dismiss(animated: true)
    }

    /// "Details" stands at the foot of a tool's own page, where the tabs may
    /// have scrolled out of mind. It leads to the same place as Raw.
    private func showDetails() {
        tabs.selectedSegmentIndex = ToolCallPageTab.raw.rawValue
        tabChanged()
        UIAccessibility.post(notification: .layoutChanged, argument: tabs)
    }

    @objc private func tabChanged() {
        guard let tab = ToolCallPageTab(rawValue: tabs.selectedSegmentIndex) else { return }
        selectedTab = tab
        scroll.setContentOffset(.zero, animated: false)
        drawTab()
        toolBody.setShown(appeared && tab == .tool)
    }

    private func configure(_ label: UILabel, style: UIFont.TextStyle, color: UIColor = AgentPagePalette.UIColors.ink) {
        label.font = .preferredFont(forTextStyle: style)
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        label.textColor = color
    }

    private func pageButton(symbol: String, name: String, action: Selector) -> UIButton {
        var config = pillConfiguration()
        config.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .medium))
        let button = UIButton(configuration: config)
        button.accessibilityLabel = name
        button.maximumContentSizeCategory = .large
        button.addTarget(self, action: action, for: .touchUpInside)
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        button.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        return button
    }

    private func pillConfiguration() -> UIButton.Configuration {
        var config = UIButton.Configuration.bordered()
        config.baseForegroundColor = AgentPagePalette.UIColors.ink
        config.baseBackgroundColor = AgentPagePalette.UIColors.card
        config.background.strokeColor = AgentPagePalette.UIColors.hairline
        config.background.strokeWidth = 1
        config.cornerStyle = .capsule
        return config
    }

    private func divider() -> UIView {
        let line = UIView()
        line.backgroundColor = AgentPagePalette.UIColors.hairline
        line.heightAnchor.constraint(equalToConstant: 1).isActive = true
        return line
    }

    private func installInPane(_ content: UIView) {
        content.translatesAutoresizingMaskIntoConstraints = false
        pane.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: pane.topAnchor),
            content.bottomAnchor.constraint(equalTo: pane.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: pane.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: pane.trailingAnchor),
        ])
    }

    private func drawTab() {
        let showsTemplate = selectedTab == .view && templatePage != nil
        templatePage?.view.isHidden = !showsTemplate
        templatePage?.showReads(in: history.item(for: call)?.messageID)
        // Switching tabs sends the page no appearance callbacks.
        templatePage?.setTabShown(showsTemplate)
        toolBody.isHidden = selectedTab != .tool
        scroll.isHidden = showsTemplate || selectedTab == .tool
        guard !scroll.isHidden else { return }

        for view in stack.arrangedSubviews { view.removeFromSuperview() }
        cards.removeAll()
        for section in selectedTab == .raw ? rawSections() : buildSections() {
            if let title = section.title {
                let label = UILabel()
                label.text = title
                configure(label, style: .headline)
                label.accessibilityTraits = .header
                stack.addArrangedSubview(label)
            }
            let card = UIStackView()
            card.axis = .vertical
            card.backgroundColor = selectedTab == .raw ? AgentPagePalette.UIColors.transcriptCard : AgentPagePalette.UIColors.card
            card.layer.cornerRadius = 18
            card.layer.cornerCurve = .continuous
            card.layer.borderWidth = selectedTab == .raw ? 0 : 0.75
            for row in section.rows {
                let detail = ToolCallDetailRowView()
                detail.configure(row: row)
                card.addArrangedSubview(detail)
            }
            cards.append(card)
            stack.addArrangedSubview(card)
        }
        if let noticeStack { stack.addArrangedSubview(noticeStack) }
        updateBorders()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true, animated: false)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        appeared = true
        let previous = search
        followSearch()
        if search != previous && selectedTab == .view { drawTab() }
        toolBody.setShown(selectedTab == .tool)
    }

    private func updateBorders() {
        for card in cards {
            card.layer.borderColor = AgentPagePalette.UIColors.hairline.resolvedColor(with: traitCollection).cgColor
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        appeared = false
        stopFollowingSearch()
        toolBody.setShown(false)
        // Shown inside a navigation controller, which is what gets dismissed.
        if isBeingDismissed || navigationController?.isBeingDismissed == true {
            loadTask?.cancel()
            historyTask?.cancel()
            factsTask?.cancel()
            noticeTask?.cancel()
            noticePreparation?.cancel()
            onDismiss?()
        }
    }

    /// "Reading the whole call…" while the read is out, as on the desktop, and
    /// a plain line when it couldn't be read.
    private var wholeReadNote: [Section] {
        switch wholeRead {
        case .reading: [Section(title: nil, rows: [.prose(String(localized: .Chat.stepReading))])]
        case .failed: [Section(title: nil, rows: [.note(String(localized: .Chat.stepWholeFailed))])]
        case .notAsked, .read: []
        }
    }

    private func rawSections() -> [Section] {
        let raw = ToolCallPageRaw(row: call, exact: templatePage?.wholeCall ?? exact)
        var sections = wholeReadNote
        sections.append(Section(title: String(localized: .Chat.stepInput), rows: [.value(raw.input.isEmpty ? String(localized: .Chat.stepNoArguments) : raw.input)]))
        if let output = raw.output {
            sections.append(Section(title: String(localized: .Chat.stepOutput), rows: [.value(output)]))
        } else if let bytes = raw.outputBytes {
            sections.append(Section(title: String(localized: .Chat.stepOutput), rows: [.prose(String(localized: .Chat.stepKept(size: ToolCallPageRaw.size(bytes))))]))
        }
        if raw.shortened { sections.append(shortenedNote) }
        return sections
    }

    private var shortenedNote: Section {
        Section(title: nil, rows: [
            .note(String(localized: .Chat.stepShortenedNote)),
        ])
    }

    /// The whole call once it has been read; until then, the row's copy,
    /// whose arguments may be cut and which carries no output.
    private var shownCall: AgentToolCall { templatePage?.wholeCall ?? exact ?? call }

    private func buildSections() -> [Section] {
        // The chat's own shortened call would only show for a moment until the whole one replaces it.
        if wholeRead == .reading { return wholeReadNote }
        let call = shownCall
        var facts: [Row] = [.fact(caption: String(localized: .Chat.stepTool), value: search == nil ? call.name : ResumedSearch.fallback)]
        // Until the whole call has been read, only the output's size, which
        // the computer holds.
        let output = call.output
        if output == nil, let bytes = call.outputBytes {
            facts.append(.fact(
                caption: String(localized: .Chat.stepOutput),
                value: String(localized: .Chat.stepKept(size: AgentTranscriptDecoder.byteLabel(bytes)))))
        }

        var sections = wholeReadNote + [Section(title: nil, rows: facts)]
        if let search {
            if let terms = search.terms {
                sections.append(Section(title: String(localized: .Chat.stepSearchTerms), rows: [.prose(terms)]))
            }
        } else {
            sections.append(Section(title: fieldSectionTitle, rows: argumentRows))
        }
        if let output {
            sections.append(Section(title: String(localized: .Chat.stepOutput), rows: [.value(output.isEmpty ? String(localized: .Chat.stepNoOutput) : output)]))
        }
        if call.argumentsTruncated { sections.append(shortenedNote) }
        return sections
    }

    private var argumentRows: [Row] {
        let call = shownCall
        let fields = self.fields
        if fields.isEmpty {
            // The raw JSON, for a tool with no custom rendering or one whose
            // arguments could not be parsed. Shown rather than hidden: the
            // text is the whole record of what ran, and a reader who opened
            // this screen came to see it.
            let arguments = call.argumentsJSON.isEmpty ? call.input ?? "" : call.argumentsJSON
            return [.value(arguments.isEmpty ? String(localized: .Chat.stepNoArguments) : arguments)]
        }
        return fields.flatMap { [.caption($0.label), .value($0.value)] }
    }

    private var fieldSectionTitle: String {
        shownCall.argumentsTruncated ? String(localized: .Chat.stepArgumentsShortened) : String(localized: .Chat.stepArguments)
    }

    /// One labelled argument.
    private struct Field {
        let label: String
        let value: String
    }

    /// The arguments a reader of this tool would look for first.
    ///
    /// Per-tool rather than uniform because the interesting field differs: a shell
    /// call is its command, a read is its path and line range. Ordered so the
    /// answer to "what did it do" is the first line rather than somewhere in an
    /// alphabetical list.
    ///
    /// Any tool without a case here, and any call whose JSON does not parse, falls
    /// through to the raw text above.
    private var fields: [Field] {
        guard let object = parsedArguments else { return [] }
        return Self.fieldOrder(for: call.name).compactMap { key in
            guard let value = object[key], let rendered = render(value) else { return nil }
            return Field(label: label(for: key), value: rendered)
        }
    }

    /// Which arguments to show, and in what order, for a tool this app knows.
    ///
    /// Ordered so the answer to "what did it do" is the first line: the command for
    /// a shell call, the path for a read, the query for a search. An alphabetical
    /// or wire-order list buries that behind whatever happens to sort first.
    ///
    /// Keys are the ones these tools actually send, taken from real transcripts
    /// rather than from their documentation — a key that is never present renders
    /// nothing, while a key that is present under another name would be missed.
    ///
    /// An unlisted tool falls through to its raw arguments, which is why this can
    /// grow without any other change.
    static func fieldOrder(for tool: String) -> [String] {
        switch tool {
        case "bash": return ["command", "workdir", "description", "timeout"]
        // OpenCode's file tools name the file `filePath`; Broca's name it `path`.
        case "read": return ["filePath", "path", "startLine", "endLine", "offset", "limit"]
        case "edit": return ["filePath", "path", "symbol", "edits"]
        case "write": return ["filePath", "path", "content"]
        case "move": return ["path", "destination"]
        case "bash_status", "bash_watch": return ["taskId"]
        case "ask": return ["question"]
        case "sidekick": return ["title", "request"]
        case "inspect": return ["scope", "sections"]
        case "grep": return ["pattern", "path", "include"]
        case "glob": return ["pattern", "path"]
        case "search", "aft_search": return ["query", "path", "topK", "includeTests"]
        case "zoom", "aft_zoom": return ["path", "symbols", "targets", "contextLines"]
        case "outline", "aft_outline": return ["target", "files", "includeTests"]
        case "callgraph", "aft_callgraph": return ["op", "symbol", "path", "toSymbol"]
        case "webfetch": return ["url", "format"]
        case "todowrite": return ["todos"]
        case "peer_send": return ["agent", "agent_id", "reply_to_pmid", "peer_name", "session_id", "urgency", "message"]
        case "task": return ["subagent_type", "description", "prompt"]
        default: return []
        }
    }

    /// The arguments as an object, when they parse.
    ///
    /// Truncated arguments usually do NOT parse, which is intended: the raw text is
    /// then shown instead, and a partial command is more useful than a set of
    /// fields silently missing the ones that were cut off.
    private var parsedArguments: [String: Any]? {
        let call = shownCall
        let arguments = call.argumentsJSON.isEmpty ? call.input ?? "" : call.argumentsJSON
        guard let data = arguments.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return object
    }

    /// Renders one argument value.
    ///
    /// Nested values are re-encoded rather than described: an `edits` array is the
    /// substance of an edit call, and "2 items" tells the reader nothing about what
    /// changed.
    private func render(_ value: Any) -> String? {
        switch value {
        case let text as String: return text.isEmpty ? nil : text
        case let number as NSNumber: return number.stringValue
        default:
            guard let data = try? JSONSerialization.data(
                withJSONObject: value, options: [.prettyPrinted, .sortedKeys]),
                let text = String(data: data, encoding: .utf8)
            else { return nil }
            return text
        }
    }

    /// The words a reader uses, rather than the wire's key names.
    private func label(for key: String) -> String { Self.label(for: key) }

    static func label(for key: String) -> String {
        switch key {
        case "filePath": return String(localized: .Chat.argumentFile)
        case "startLine": return String(localized: .Chat.argumentFromLine)
        case "endLine": return String(localized: .Chat.argumentToLine)
        case "workdir": return String(localized: .Chat.argumentFolder)
        case "include": return String(localized: .Chat.argumentInclude)
        case "topK": return String(localized: .Chat.argumentResults)
        case "includeTests": return String(localized: .Chat.argumentIncludeTests)
        case "subagent_type": return String(localized: .Chat.argumentWorker)
        case "session_id": return String(localized: .Chat.argumentChat)
        case "peer_name": return String(localized: .Chat.argumentPeer)
        case "agent", "agent_id": return String(localized: .Chat.argumentTo)
        case "reply_to_pmid": return String(localized: .Chat.argumentReplyingTo)
        case "contextLines": return String(localized: .Chat.argumentContextLines)
        default: return key.prefix(1).uppercased() + key.dropFirst()
        }
    }

    /// The one or two lines worth seeing without opening anything.
    ///
    /// The tool's leading argument — a command, a path, a query — because that is
    /// what a reader is checking when they hold a chip. Falls back to the raw text
    /// for a tool with no known shape, which is still more use than the tool's name
    /// repeated.
    static func summary(for call: AgentToolCall) -> String? {
        // The conversation cache keeps projected input, not whole arguments.
        // Use that retained row input so restored chips keep their labels and sizes.
        let arguments = call.argumentsJSON.isEmpty ? call.input ?? "" : call.argumentsJSON
        guard !arguments.isEmpty else { return nil }
        guard let data = arguments.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return arguments
        }
        for key in fieldOrder(for: call.name) {
            if let text = object[key] as? String, !text.isEmpty { return text }
            if let number = object[key] as? NSNumber { return number.stringValue }
        }
        return arguments
    }
}

/// One row of the tool-call detail: a caption above selectable monospaced
/// words, a labelled fact, or a note. The words are the record of what ran,
/// so wherever they appear they can be pressed and copied — which a label
/// cannot offer, so the selectable pieces are non-scrolling text views.
@MainActor
private final class ToolCallDetailRowView: UIView {
    private let captionLabel = UILabel()
    private let noteIcon = UIImageView()
    private let valueView = ToolCallDetailTextView()
    private let row = UIStackView()

    init() {
        super.init(frame: .zero)

        captionLabel.numberOfLines = 0
        captionLabel.adjustsFontForContentSizeCategory = true
        noteIcon.contentMode = .center
        noteIcon.tintColor = AgentPagePalette.UIColors.inkSoft

        row.axis = .horizontal
        row.spacing = 8
        row.alignment = .top
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(
                equalTo: topAnchor, constant: 11),
            row.bottomAnchor.constraint(
                equalTo: bottomAnchor, constant: -11),
            row.leadingAnchor.constraint(
                equalTo: leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(
                equalTo: trailingAnchor, constant: -16),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    func configure(row: ToolCallDetailViewController.Row) {
        for arranged in self.row.arrangedSubviews {
            self.row.removeArrangedSubview(arranged)
            arranged.removeFromSuperview()
        }
        captionLabel.isHidden = true
        noteIcon.isHidden = true
        valueView.isHidden = true

        switch row {
        case let .fact(caption, value):
            captionLabel.isHidden = false
            captionLabel.text = caption
            captionLabel.font = .preferredFont(forTextStyle: .body)
            captionLabel.textColor = AgentPagePalette.UIColors.ink
            captionLabel.setContentHuggingPriority(.required, for: .horizontal)
            valueView.isHidden = false
            valueView.setText(value, font: .preferredFont(forTextStyle: .body))
            valueView.textColor = AgentPagePalette.UIColors.inkSoft
            valueView.textAlignment = .right
            self.row.addArrangedSubview(captionLabel)
            self.row.addArrangedSubview(valueView)
        case let .caption(text):
            captionLabel.isHidden = false
            captionLabel.text = text
            captionLabel.font = .preferredFont(forTextStyle: .caption2)
            captionLabel.textColor = AgentPagePalette.UIColors.inkSoft
            self.row.addArrangedSubview(captionLabel)
        case let .value(text):
            valueView.isHidden = false
            valueView.setText(
                text,
                font: .monospacedSystemFont(
                    ofSize: UIFont.preferredFont(forTextStyle: .caption1).pointSize,
                    weight: .regular))
            valueView.textColor = AgentPagePalette.UIColors.ink
            valueView.textAlignment = .left
            self.row.addArrangedSubview(valueView)
        case let .prose(text):
            valueView.isHidden = false
            valueView.setText(text, font: .preferredFont(forTextStyle: .body))
            valueView.textColor = AgentPagePalette.UIColors.ink
            valueView.textAlignment = .left
            self.row.addArrangedSubview(valueView)
        case let .note(text):
            noteIcon.isHidden = false
            noteIcon.image = UIImage(systemName: "scissors")
            captionLabel.isHidden = false
            captionLabel.text = text
            captionLabel.font = .preferredFont(forTextStyle: .caption1)
            captionLabel.textColor = AgentPagePalette.UIColors.inkSoft
            self.row.addArrangedSubview(noteIcon)
            self.row.addArrangedSubview(captionLabel)
        }
    }
}

/// A selectable, non-scrolling run of text. The detail's words are the record
/// of what ran, so a reader presses and copies them; a text view offers that
/// where a label does not. It sizes to its content so the card grows around it.
@MainActor
private final class ToolCallDetailTextView: UITextView {
    private var lastLayoutWidth: CGFloat = 0

    init() {
        super.init(frame: .zero, textContainer: nil)
        isEditable = false
        adjustsFontForContentSizeCategory = true
        isSelectable = true
        isScrollEnabled = false
        backgroundColor = .clear
        textContainerInset = .zero
        textContainer.lineFragmentPadding = 0
        dataDetectorTypes = []
        translatesAutoresizingMaskIntoConstraints = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    func setText(_ text: String, font: UIFont) {
        self.font = font
        self.text = text
        invalidateIntrinsicContentSize()
    }

    override var intrinsicContentSize: CGSize {
        guard bounds.width > 0 else {
            return CGSize(width: UIView.noIntrinsicMetric, height: UIView.noIntrinsicMetric)
        }
        let fitted = sizeThatFits(
            CGSize(width: bounds.width, height: .greatestFiniteMagnitude))
        return CGSize(width: UIView.noIntrinsicMetric, height: ceil(fitted.height))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // The height the text needs is a function of the width it is given, so a
        // width change is the only thing that can stale the size this view
        // reports. Recomputed from the text at the new width — never read back
        // from whatever the view was laid out as tall.
        if bounds.width != lastLayoutWidth {
            lastLayoutWidth = bounds.width
            invalidateIntrinsicContentSize()
        }
    }
}
