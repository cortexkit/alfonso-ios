import Observation
import SignedKit
import UIKit

@MainActor
struct AttentionClock {
    let now: () -> Date
    let sleep: (Duration) async throws -> Void
    static let live = Self(now: { .now }, sleep: { try await Task.sleep(for: $0) })
}

/// A frame-laid list: each row is measured at its final width before it is
/// inserted. Request and notice cards mount only near the viewport.
final class AttentionListController: UIViewController, UIScrollViewDelegate {
    typealias Item = AgentPagePresentation.NeedsYouItem
    struct Account {
        /// Everything the section shows, also requests that have ended.
        let count: @MainActor () -> Int
        /// Only what waits for the person, for the numbers.
        var waiting: (@MainActor () -> Int)?
        let makeScreen: @MainActor () -> DeviceApprovalScreenModel
    }

    private typealias Ink = AgentPagePalette.UIColors
    private let model: AttentionModel
    private let account: Account?
    private let accountDeletion: AccountDeletionCenter?
    private let clock: AttentionClock
    private let open: (Item) -> Void
    private let openAgent: (String) -> Void
    private let close: () -> Void
    private let pressNewComputer: (AddPage.Page.Button, AddComputers.Card) -> Void
    private let titleLabel = UILabel()
    private let titleGlass: UIVisualEffectView
    private let orderButton = UIButton(type: .system)
    private let closeButton = UIButton(type: .system)
    private let chips = UIScrollView()
    private let scroll = UIScrollView()
    let topFade = PaperScrollFade(edge: .top, color: Ink.paper)
    private let canvas = UIView()
    private var accountScreen: DeviceApprovalScreenModel?
    private var accountCards: DeviceApprovalAccountCards?
    var accountViewsReconfigured: Int { accountCards?.viewsReconfigured ?? 0 }
    private var chipsKey: ChipKey?
    private var layoutKey: LayoutKey?
    private var snapshot: Snapshot?
    private var now: Date
    private var ticker: Task<Void, Never>?
    private var deletionRead: Task<Void, Never>?
    private var listIsVisible = false
    private var plans: [RowPlan] = []
    private var mounted: [Int: UIView] = [:]
    private var attachmentActions: [NoticeKey: NoticeAttachmentActions] = [:]
    private var dirtyNoticeKeys = Set<NoticeKey>()
    private(set) var snapshotsApplied = 0
    private(set) var rowsConfigured = 0

    init(model: AttentionModel, account: Account? = nil, accountDeletion: AccountDeletionCenter? = nil,
         clock: AttentionClock = .live,
         open: @escaping (Item) -> Void, openAgent: @escaping (String) -> Void,
         pressNewComputer: @escaping (AddPage.Page.Button, AddComputers.Card) -> Void = { _, _ in }, close: @escaping () -> Void = {}) {
        self.model = model
        self.pressNewComputer = pressNewComputer
        self.account = account
        self.accountDeletion = accountDeletion
        self.clock = clock
        self.open = open
        self.openAgent = openAgent
        self.close = close
        now = clock.now()
        let glass = UIGlassEffect(style: .regular)
        glass.isInteractive = true
        titleGlass = UIVisualEffectView(effect: glass)
        super.init(nibName: nil, bundle: nil)
        navigationItem.title = String(localized: .Home.bellTitle)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Constructed with the attention model") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Ink.paper
        view.accessibilityViewIsModal = true
        for scroll in [chips, scroll] {
            scroll.contentInsetAdjustmentBehavior = .never
            scroll.showsVerticalScrollIndicator = false
            scroll.showsHorizontalScrollIndicator = false
            view.addSubview(scroll)
        }
        scroll.addSubview(canvas)
        scroll.delegate = self
        view.addSubview(topFade)
        titleLabel.text = String(localized: .Home.bellTitle)
        titleLabel.textColor = Ink.ink
        titleLabel.accessibilityTraits = [.header, .staticText]
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 0
        view.addSubview(titleLabel)
        view.addSubview(titleGlass)
        titleGlass.contentView.addSubview(orderButton)
        titleGlass.contentView.addSubview(closeButton)
        titleGlass.cornerConfiguration = .capsule()
        for (button, glyph, label) in [(orderButton, "arrow.up.arrow.down", String(localized: .Home.bellOrder)), (closeButton, "xmark", String(localized: .Home.pkgClose))] {
            // Scale only the glyph, not the 44-by-40 touch target.
            let icon = UIImageView(frame: CGRect(x: 0, y: 0, width: 44, height: 40))
            icon.image = BellDrawing.image(glyph, pointSize: 16, weight: .semibold, symbolScale: .medium)
            icon.contentMode = .center
            icon.tintColor = Ink.ink
            icon.isUserInteractionEnabled = false
            button.addSubview(icon)
            button.accessibilityLabel = label
        }
        orderButton.showsMenuAsPrimaryAction = true
        closeButton.addAction(UIAction { [weak self] _ in self?.close() }, for: .touchUpInside)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: AttentionListController, _) in
            self.view.setNeedsLayout()
        }
        observe()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        listIsVisible = true
        readDeletionForVisibleTab()
        guard ticker == nil else { return }
        let sleep = clock.sleep
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                do { try await sleep(.seconds(60)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                updateClock()
            }
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        listIsVisible = false
        deletionRead?.cancel()
        deletionRead = nil
    }

    deinit {
        ticker?.cancel()
        deletionRead?.cancel()
    }

    private func readDeletionForVisibleTab() {
        guard listIsVisible, let accountDeletion else { return }
        deletionRead?.cancel()
        // A deletion hold can clear without a server notice, moving the scheduled time.
        deletionRead = Task { await accountDeletion.refresh() }
    }

    private func observe() {
        withObservationTracking {
            refresh()
        } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
    }

    func updateClock() {
        let date = clock.now()
        guard now != date else { return }
        now = date
        prepare()
    }

    /// Observation invalidates the input, not the cells. Redundant changes
    /// to the same values stop here before sizing or configuring a row.
    func refresh() {
        let count = account?.count() ?? 0
        accountScreen = count > 0 && model.tab == .all ? account?.makeScreen() : nil
        // Every observation pass reads the cards, even before layout knows their width.
        let accountContent = accountScreen.map { DeviceApprovalAccountCards.State(screen: $0, now: now) }
        let next = Snapshot(model: model, accountCount: accountScreen?.waitingCount ?? account?.waiting?() ?? count,
                            showsAccount: (accountScreen?.shownCount ?? count) > 0, deletion: accountDeletion?.presentation)
        guard next != snapshot else {
            if let layoutKey, updateAccount(shown: next.rows.contains { $0.row == .account }, width: layoutKey.width - 32, state: accountContent) {
                prepare()
            }
            return
        }
        let changedPage = next.page != snapshot?.page
        let changedTab = next.page.tab != snapshot?.page.tab
        snapshot = next
        if changedPage { scroll.setContentOffset(.zero, animated: false) }
        if changedTab { readDeletionForVisibleTab() }
        prepare()
        view.setNeedsLayout()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard let snapshot else { return }
        let category = traitCollection.preferredContentSizeCategory
        let width = view.bounds.width
        let top = view.safeAreaInsets.top + AskPageHeader.topPadding(underSheetHandle: true)
        let font = PaperText.font(.headline, category: category, weight: .semibold)
        // Reserve both buttons even on Notices so switching tabs never moves
        // the title. Shift it left before wrapping it at large text sizes.
        titleLabel.font = font
        let trailing = width - 16 - 88 - 8
        let available = max(1, trailing - 16)
        let natural = BellDrawing.size(String(localized: .Home.bellTitle), font, .greatestFiniteMagnitude).width
        let titleWidth = min(available, natural)
        let titleHeight = natural <= available ? BellDrawing.line(font)
            : titleLabel.sizeThatFits(CGSize(width: available, height: .greatestFiniteMagnitude)).height
        let barHeight = max(40, titleHeight)
        let titleX = min((width - titleWidth) / 2, trailing - titleWidth)
        titleLabel.frame = CGRect(x: titleX, y: top + (barHeight - titleHeight) / 2,
                                  width: titleWidth, height: titleHeight)
        let showOrder = snapshot.page.tab != .notices
        titleGlass.frame = CGRect(x: width - 16 - (showOrder ? 88 : 44), y: top + (barHeight - 40) / 2,
                                  width: showOrder ? 88 : 44, height: 40)
        orderButton.isHidden = !showOrder
        orderButton.frame = CGRect(x: 0, y: 0, width: 44, height: 40)
        closeButton.frame = CGRect(x: showOrder ? 44 : 0, y: 0, width: 44, height: 40)
        view.accessibilityElements = [titleLabel] + (showOrder ? [orderButton, closeButton] : [closeButton]) + [chips, scroll]

        let chipHeight = BellDrawing.line(PaperText.font(.footnote, category: category, weight: .semibold, design: .rounded)) + 16
        chips.frame = CGRect(x: 0, y: top + barHeight + 12, width: width, height: chipHeight)
        layoutChips(snapshot, category: category, width: width, height: chipHeight)
        let start = chips.frame.maxY + 6
        scroll.setFrameKeepingBounce(CGRect(x: 0, y: start, width: width, height: max(0, view.bounds.height - start)))
        scroll.verticalScrollIndicatorInsets.bottom = view.safeAreaInsets.bottom
        topFade.frame = CGRect(x: 0, y: start, width: width, height: PaperScrollFade.height)
        topFade.show(hidden: scroll.contentOffset.y)
        let key = LayoutKey(width: width, category: category, scale: traitCollection.displayScale)
        if layoutKey != key {
            layoutKey = key
            prepare()
        }
        mountVisibleRows()
    }

    private struct ChipKey: Equatable {
        let titles: [String]
        let width: CGFloat
        let category: UIContentSizeCategory
        let tab: AttentionTab
        let order: AgentPagePresentation.NeedsYouOrder
    }

    private func layoutChips(_ snapshot: Snapshot, category: UIContentSizeCategory, width: CGFloat, height: CGFloat) {
        let key = ChipKey(titles: snapshot.titles, width: width, category: category, tab: snapshot.page.tab, order: snapshot.order)
        let sizes = snapshot.titles.map { PaperChip.size(for: $0, width: .greatestFiniteMagnitude, category: category) }
        if chipsKey != key {
            let previousTab = chipsKey?.tab
            chipsKey = key
            chips.subviews.forEach { $0.removeFromSuperview() }
            var x: CGFloat = 16
            var selected = CGRect.zero
            for (index, tab) in AttentionTab.allCases.enumerated() {
                let chip = PaperChip(snapshot.titles[index], selected: tab == snapshot.page.tab, action: { [weak self] in
                    self?.select(tab)
                })
                let scale = max(1, traitCollection.displayScale)
                let size = sizes[index]
                let w = (size.width * scale).rounded(.up) / scale
                chip.frame = CGRect(x: x, y: 0, width: w, height: height)
                if tab == snapshot.page.tab { selected = chip.frame }
                chips.addSubview(chip)
                x += w + 8
            }
            chips.contentSize = CGSize(width: x + 8, height: height)
            if previousTab != snapshot.page.tab, !selected.isEmpty {
                let offset = chips.contentOffset.x
                let target = max(0, min(selected.minX, max(offset, selected.maxX - width)))
                chips.setContentOffset(CGPoint(x: target, y: 0), animated: previousTab != nil && view.window != nil)
            }
            orderButton.accessibilityValue = snapshot.order.title
            orderButton.menu = UIMenu(title: String(localized: .Home.bellOrder), children: AgentPagePresentation.NeedsYouOrder.allCases.map { order in
                UIAction(title: order.title, state: order == snapshot.order ? .on : .off) { [weak self] _ in self?.model.order = order }
            })
        }
    }

    private func select(_ tab: AttentionTab) {
        if model.tab != tab { Haptics.play(.selection) }
        if tab == .notices { model.showNoticeList() }
        else {
            model.tab = tab
            model.notices?.opened = nil
            model.showsMutedNotices = false
        }
    }

    @discardableResult
    private func updateAccount(shown: Bool, width: CGFloat, state: DeviceApprovalAccountCards.State? = nil) -> Bool {
        if !shown || accountCards?.screen !== accountScreen {
            if let old = accountCards {
                old.removeFromSuperview()
                mounted = mounted.filter { $0.value !== old }
            }
            accountCards = shown ? accountScreen.map(DeviceApprovalAccountCards.init(screen:)) : nil
        }
        guard let cards = accountCards, width > 0 else { return false }
        let height = cards.contentHeight
        let state = state ?? DeviceApprovalAccountCards.State(screen: cards.screen, now: now)
        traitCollection.performAsCurrent { cards.prepare(width: width, state: state, presenter: self) }
        return height != cards.contentHeight
    }

    func showsApprovalAccount(_ screen: DeviceApprovalScreenModel) -> Bool {
        model.tab == .all && accountScreen === screen
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        topFade.show(hidden: scrollView.contentOffset.y)
        mountVisibleRows()
    }

    #if DEBUG
    private(set) var rowMeasurementsForTesting = 0

    var visibleNoticeFramesForTesting: [NoticeKey: CGRect] {
        Dictionary(uniqueKeysWithValues: mounted.compactMap { index, view in
            guard plans.indices.contains(index), let key = plans[index].noticeKey else { return nil }
            return (key, view.frame)
        })
    }
    #endif
}

extension AttentionListController {
    @MainActor
    final class PlanCache {
        fileprivate struct NoteID: Hashable {
            let itemID: String
            let approval: Bool
        }

        fileprivate struct Note {
            let item: Item
            let project: ProjectInformation?
            let prose: NSAttributedString
            let layout: NeedsYouNoteView.Layout
        }

        fileprivate struct Notice {
            let row: Row
            let age: String
            let layout: NoticeRowLayout
        }

        private var key: LayoutKey?
        fileprivate var notes: [NoteID: Note] = [:]
        fileprivate var notices: [NoticeKey: Notice] = [:]

        fileprivate func prepare(for key: LayoutKey, model: AttentionModel) {
            guard self.key == key else {
                self.key = key
                notes.removeAll()
                notices.removeAll()
                return
            }
            if !notes.isEmpty {
                var ids = Set(model.approvals.map { NoteID(itemID: $0.id, approval: true) })
                for group in model.askGroups {
                    ids.formUnion(group.items.map { NoteID(itemID: $0.id, approval: false) })
                }
                ids.formUnion(model.otherAsks.map { NoteID(itemID: $0.id, approval: false) })
                notes = notes.filter { ids.contains($0.key) }
            }
            if !notices.isEmpty {
                let ids = Set(model.notices?.notices.map(\.id) ?? [])
                notices = notices.filter { ids.contains($0.key) }
            }
        }
    }
}

private extension AttentionListController {
    fileprivate struct LayoutKey: Equatable {
        let width: CGFloat
        let category: UIContentSizeCategory
        let scale: CGFloat
    }

    struct Page: Equatable {
        let tab: AttentionTab
        let opened: NoticeKey?
        let muted: Bool
    }

    fileprivate enum Row: Equatable {
        case message(String, padding: CGFloat, centered: Bool = false)
        case heading(String, count: Int, style: Heading, readsAll: Bool = false)
        case agent(AgentPagePresentation.NeedsYouGroup, UIImage?)
        case otherRequests
        case note(Item, approval: Bool, project: ProjectInformation?)
        case problem(ComputerProblem)
        case account
        case newComputer(AddComputers.Card)
        case deletion(AccountDeletionPresentation)
        case notice(LocatedNotice, expanded: Bool, unread: Bool, busy: Bool, name: String?, face: UIImage?, project: ProjectInformation?)
        case returnToNotices
        case moreNotices(disabled: Bool)
        case mutedNav(Int)
        case mutedHeading(Int)
        case muted(LocatedNoticeMute, String, disabled: Bool)
        case allNotices(fromUnreadSection: Bool)

        enum Heading: Equatable { case account, computers, approvals, asks, notices }
    }

    struct Entry: Equatable {
        let row: Row
        let gap: CGFloat
    }

    struct Snapshot: Equatable {
        let page: Page
        let order: AgentPagePresentation.NeedsYouOrder
        let titles: [String]
        let rows: [Entry]

        @MainActor init(model: AttentionModel, accountCount: Int, showsAccount: Bool, deletion: AccountDeletionPresentation?) {
            let store = model.notices
            let tab = model.tab
            let opened = tab == .notices ? store?.opened : nil
            let muted = tab == .notices && model.showsMutedNotices
            page = Page(tab: tab, opened: opened, muted: muted)
            order = model.order
            let deletionCount = deletion == nil ? 0 : 1
            // Each number counts what stands below its own tab. The card about the account's deletion stands above every tab's list, but
            // belongs to none of them, so only "All" counts it.
            titles = AttentionTab.allCases.map { tab in
                let count = model.count(for: tab, accountCount: accountCount) + (tab == .all ? deletionCount : 0)
                return count == 0 ? tab.title : "\(tab.title) \(count)"
            }
            var rows: [Entry] = []
            var nextGap: CGFloat = 12
            func append(_ row: Row, gap: CGFloat? = nil) {
                rows.append(.init(row: row, gap: rows.isEmpty ? 0 : gap ?? nextGap))
            }
            func notice(_ row: LocatedNotice, unread: Bool, expanded: Bool = false, gap: CGFloat? = nil) {
                let agent = row.notice.attributedAgentID
                let project = agent.flatMap { AgentCreatureDirectory.shared.projectsByAgentID[$0] }
                append(.notice(row, expanded: expanded, unread: unread, busy: expanded && store?.busy.contains(row.id) == true,
                               name: row.notice.senderKind == "agent" ? model.noticeNames[row.notice.senderId] : nil,
                               face: agent.flatMap { model.noticeFaces[$0] }, project: project), gap: gap)
            }
            if tab == .notices, store != nil, opened != nil || muted {
                append(.returnToNotices)
            } else if let deletion {
                append(.deletion(deletion))
                if tab != .notices { nextGap = 26 }
            }
            if let sentence = store?.sentence { append(.message(sentence, padding: 0)) }
            if tab == .all || tab == .notices {
                // The tab with notices alone shows no computer's card.
                for sentence in tab == .all ? model.noticeReadFailures : store?.readFailureSentences ?? [] {
                    append(.message(sentence, padding: 0, centered: tab == .notices && store?.notices.isEmpty == true))
                }
            }
            if tab == .notices {
                if let store {
                    if let opened, let row = store.notice(opened) {
                        notice(row, unread: false, expanded: true)
                    } else if muted {
                        append(.mutedHeading(store.mutes.count))
                        for row in store.mutes {
                            append(.muted(row, NoticeMuteCopy.muted(row, notices: store.notices), disabled: store.busy.contains(row.id)), gap: 16)
                        }
                    } else {
                        let unread = store.visibleUnreadKeys
                        for row in store.notices { notice(row, unread: unread.contains(row.id)) }
                        if store.showsEmptyNotices { append(.message(String(localized: .Home.noticesNone), padding: 14)) }
                        if store.hasMore { append(.moreNotices(disabled: !store.loading.isEmpty)) }
                        if !store.mutes.isEmpty { append(.mutedNav(store.mutes.count)) }
                    }
                } else { append(.message(String(localized: .Home.noticesNone), padding: 14)) }
            } else {
                func section(_ title: String, count: Int, style: Row.Heading, readsAll: Bool = false) {
                    append(.heading(title, count: count, style: style, readsAll: readsAll))
                    nextGap = 26
                }
                let newComputers = tab == .all ? model.newComputerCards : []
                if tab == .all, showsAccount || !newComputers.isEmpty {
                    section(String(localized: .Home.bellHeadingAccount), count: accountCount + newComputers.count, style: .account)
                    if showsAccount { append(.account, gap: 10) }
                    for card in newComputers { append(.newComputer(card), gap: 10) }
                }
                let problems = model.visibleProblems
                if tab == .all, !problems.isEmpty {
                    section(String(localized: .Home.bellHeadingComputers), count: problems.count, style: .computers)
                    for problem in problems { append(.problem(problem), gap: 10) }
                }
                let approvalCount = model.approvals.count
                if tab != .asks, approvalCount > 0 {
                    section(String(localized: .Home.bellSectionApprovals), count: approvalCount, style: .approvals)
                    for item in model.shownApprovals { append(.note(item, approval: true, project: nil), gap: 10) }
                }
                if tab != .approvals {
                    let hasAsks = model.hasAsks
                    if hasAsks { section(String(localized: .Home.bellSectionAsks), count: model.askCount, style: .asks) }
                    enum AskHeading: Equatable { case agent(String), otherRequests }
                    var lastHeading: AskHeading?
                    var afterAskHeading = hasAsks
                    func askHeading(_ key: AskHeading, _ row: Row) {
                        guard key != lastHeading else { return }
                        append(row, gap: afterAskHeading ? 12 : nil)
                        lastHeading = key
                        afterAskHeading = false
                    }
                    for parked in [false, true] {
                        for group in model.shownAskGroups(parked: parked) {
                            askHeading(.agent(group.agentID), .agent(group, model.faces[group.agentID]))
                            let project = AgentCreatureDirectory.shared.projectsByAgentID[group.agentID]
                            for item in group.items { append(.note(item, approval: false, project: project), gap: 10) }
                        }
                        if model.otherAsks.contains(where: { ($0.parkMark != nil) == parked }) {
                            askHeading(.otherRequests, .otherRequests)
                            for item in model.shownOtherAsks(parked: parked) { append(.note(item, approval: false, project: nil), gap: 10) }
                        }
                    }
                }
                if tab == .all, let store, model.unreadNoticeCount > 0 || !store.remainingUnread.isEmpty {
                    let remaining = store.remainingUnread
                    section(String(localized: .Home.bellSectionUnread), count: model.unreadNoticeCount, style: .notices,
                            readsAll: !remaining.isEmpty)
                    let unread = store.visibleUnreadKeys
                    for row in remaining.prefix(3) { notice(row, unread: unread.contains(row.id), gap: 10) }
                    append(.allNotices(fromUnreadSection: true), gap: 10)
                }
                if tab == .approvals, approvalCount == 0 { append(.message(String(localized: .Home.bellNoApprovals), padding: 14)) }
                if tab == .asks, !model.hasAsks { append(.message(String(localized: .Home.bellNoAsks), padding: 14)) }
                if tab == .all {
                    if model.hasAnything || showsAccount || deletionCount > 0 {
                        if model.allCount == 0, !model.hasAsks, !showsAccount, deletionCount == 0 { append(.allNotices(fromUnreadSection: false)) }
                    } else { append(.message(String(localized: .Home.bellNothing), padding: 14)) }
                }
            }
            self.rows = rows
        }
    }

    struct RowPlan {
        let row: Row
        let key: LayoutKey
        let frame: CGRect
        let time: Date?
        let makeView: () -> UIView

        enum Mounting { case eager, visibleNotice, preloadedRequest }

        var mounting: Mounting {
            switch row {
            case .notice(_, false, _, _, _, _, _): .visibleNotice
            case .note: .preloadedRequest
            default: .eager
            }
        }

        var noticeKey: NoticeKey? {
            if case .notice(let row, _, _, _, _, _, _) = self.row { return row.id }
            return nil
        }
    }

    func prepare() {
        guard let snapshot, let layoutKey, layoutKey.width > 40 else { return }
        let width = layoutKey.width - 32
        updateAccount(shown: snapshot.rows.contains { $0.row == .account }, width: width)
        let cache = model.rowPlanCache
        cache.prepare(for: layoutKey, model: model)
        let old = plans
        var y: CGFloat = 12
        traitCollection.performAsCurrent {
            plans = snapshot.rows.map { entry in
                y += entry.gap
                let (height, time, makeView) = plan(entry.row, width: width, category: layoutKey.category, cache: cache)
                let frame = CGRect(x: 16, y: y, width: width, height: height)
                y += height
                return RowPlan(row: entry.row, key: layoutKey, frame: frame, time: time, makeView: makeView)
            }
        }
        snapshotsApplied += 1
        for i in Array(mounted.keys) {
            let reusable = old.indices.contains(i) && plans.indices.contains(i) && old[i].row == plans[i].row
                && old[i].key == plans[i].key && old[i].time == plans[i].time
                && !(old[i].noticeKey.map { dirtyNoticeKeys.contains($0) } ?? false)
            if reusable || (old.indices.contains(i) && plans.indices.contains(i) && old[i].row == .account && plans[i].row == .account) {
                mounted[i]?.frame = plans[i].frame
            } else {
                unmount(i, old: old, keepingActions: plans.indices.contains(i) && old.indices.contains(i)
                        && plans[i].noticeKey == old[i].noticeKey)
            }
        }
        dirtyNoticeKeys.removeAll()
        scroll.contentSize = CGSize(width: layoutKey.width, height: y + 12 + view.safeAreaInsets.bottom)
        canvas.frame = CGRect(origin: .zero, size: scroll.contentSize)
        mountVisibleRows()
    }

    func unmount(_ index: Int, old: [RowPlan], keepingActions: Bool = false) {
        if old.indices.contains(index), let key = old[index].noticeKey, !keepingActions {
            attachmentActions.removeValue(forKey: key)?.disappear()
        }
        mounted.removeValue(forKey: index)?.removeFromSuperview()
    }

    func mountVisibleRows() {
        guard scroll.bounds.width > 0, !plans.isEmpty else {
            canvas.accessibilityElements = []
            return
        }
        let visible = CGRect(origin: scroll.contentOffset, size: scroll.bounds.size)
        let preload = visible.insetBy(dx: 0, dy: -120)
        var accessibility: [UIView] = []
        for (index, plan) in plans.enumerated() {
            let mounting = plan.mounting
            if mounting != .eager && !preload.intersects(plan.frame) {
                if mounted[index] != nil { unmount(index, old: plans) }
                continue
            }
            let row: UIView
            if let existing = mounted[index] { row = existing }
            else {
                row = plan.makeView()
                row.frame = plan.frame
                mounted[index] = row
                if row.superview == nil { canvas.addSubview(row) }
                rowsConfigured += 1
            }
            // The neighboring request controls give VoiceOver a focus target past the viewport edge.
            if mounting != .visibleNotice || visible.intersects(plan.frame) { accessibility.append(row) }
        }
        canvas.accessibilityElements = accessibility
    }

    func actions(for row: LocatedNotice) -> NoticeAttachmentActions? {
        guard !(row.notice.attachments ?? []).isEmpty else { return nil }
        if let actions = attachmentActions[row.id], actions.row == row { return actions }
        attachmentActions[row.id]?.disappear()
        let actions = NoticeAttachmentActions(row: row, model: model)
        attachmentActions[row.id] = actions
        actions.didChange = { [weak self] in
            self?.dirtyNoticeKeys.insert(row.id)
            self?.prepare()
        }
        return actions
    }
}

private extension AttentionListController {
    typealias Measured = (height: CGFloat, time: Date?, makeView: () -> UIView)

    func recordRowMeasurement() {
        #if DEBUG
        rowMeasurementsForTesting += 1
        #endif
    }

    func plan(_ row: Row, width: CGFloat, category: UIContentSizeCategory, cache: PlanCache) -> Measured {
        var subheadline: UIFont { PaperText.font(.subheadline, category: category) }
        var body: UIFont { PaperText.font(.body, category: category) }
        var headline: UIFont { PaperText.font(.headline, category: category, weight: .semibold) }
        let heading = BellDrawing.heading

        func text(_ text: String, font: UIFont, color: UIColor = Ink.inkSoft, padding: CGFloat = 0, centered: Bool = false,
                  traits: UIAccessibilityTraits = .staticText) -> Measured {
            let size = BellDrawing.size(text, font, width)
            return (size.height + 2 * padding, nil, {
                let row = UIView()
                row.addSubview(BellDrawing.label(text, font: font, color: color,
                    frame: CGRect(origin: CGPoint(x: centered ? (width - size.width) / 2 : 0, y: padding), size: size), traits: traits))
                return row
            })
        }
        func button(_ title: String, font: UIFont, padding: CGFloat = 0, centered: Bool = false,
                    wholeRow: Bool = false, symbol: String? = nil, enabled: Bool = true,
                    action: @escaping () -> Void) -> Measured {
            let label = BellDrawing.size(title, font, width)
            let icon = symbol.flatMap { BellDrawing.image($0, font: font) }
            let buttonWidth = wholeRow ? width : label.width + (icon.map { $0.size.width + 6 } ?? 0)
            let length = max(label.height, icon?.size.height ?? 0)
            return (length + 2 * padding, nil, {
                let container = UIView()
                let frame = CGRect(x: centered ? (width - buttonWidth) / 2 : 0, y: padding, width: buttonWidth, height: length)
                let control = BellDrawing.button(title, font: font, frame: frame, symbol: symbol, action: action)
                control.isEnabled = enabled
                if wholeRow {
                    control.contentHorizontalAlignment = .leading
                    container.addSubview(control)
                    let chevron = BellDrawing.symbol("chevron.right", font: .systemFont(ofSize: 12, weight: .semibold),
                        color: Ink.inkSoft, frame: CGRect(x: width - 12, y: padding, width: 12, height: length))
                    container.addSubview(chevron)
                } else { container.addSubview(control) }
                return container
            })
        }

        switch row {
        case let .message(message, padding, centered): return text(message, font: subheadline, padding: padding, centered: centered)
        case let .heading(title, count, style, readsAll):
            let color: UIColor = switch style {
            case .account: Ink.ink
            case .computers: Ink.brick
            case .approvals, .asks: Ink.amber
            case .notices: Ink.inkSoft
            }
            let font = AgentBoardRow.Font.section.ui
            // Under the account only an ended request may be left, and that waits for nobody.
            let number = count == 0 ? "" : "\(count)"
            let titleSize = BellDrawing.size(title, font, width, tracking: 1.1)
            let countSize = BellDrawing.size(number, font, width, tracking: 1.1)
            let x: CGFloat = style == .asks ? 0 : 2
            let readAll = String(localized: .Home.bellReadAll), readAllFont = AgentBoardRow.Font.chip.ui
            let readAllSize = readsAll ? BellDrawing.size(readAll, readAllFont, width - 2) : .zero
            // A long translation stands below the heading.
            let isBeside = x + titleSize.width + 6 + countSize.width + 12 + readAllSize.width <= width - 2
            let readAllY = isBeside ? (titleSize.height - readAllSize.height) / 2 : titleSize.height + 8
            return (isBeside ? titleSize.height : readAllY + readAllSize.height, nil, { [weak self] in
                let group = BellHeadingView(frame: CGRect(x: 0, y: 0, width: width, height: titleSize.height))
                if readsAll {
                    let button = BellDrawing.button(readAll, font: readAllFont, color: Ink.info,
                        frame: CGRect(x: isBeside ? width - 2 - readAllSize.width : x, y: readAllY,
                                      width: readAllSize.width, height: readAllSize.height)) { self?.model.readAllNotices() }
                    button.accessibilityLabel = String(localized: .Home.bellReadAllSpoken)
                    group.addSubview(button)
                    group.button = button
                }
                let pair = UIView(frame: CGRect(x: x, y: 0, width: titleSize.width + 6 + countSize.width, height: titleSize.height))
                let titleLabel = BellDrawing.label(title, font: font, color: color, frame: CGRect(origin: .zero, size: titleSize))
                let countLabel = BellDrawing.label(number, font: font, color: color.withAlphaComponent(0.6),
                    frame: CGRect(origin: CGPoint(x: titleSize.width + 6, y: 0), size: countSize))
                for (label, string) in [(titleLabel, title), (countLabel, number)] {
                    label.attributedText = NSAttributedString(string: string, attributes: [.font: font, .kern: 1.1])
                    pair.addSubview(label)
                }
                if style != .asks {
                    pair.isAccessibilityElement = true
                    pair.accessibilityLabel = count == 0 ? title : "\(title), \(count)"
                    pair.accessibilityTraits = [.header, .staticText]
                }
                group.addSubview(pair)
                return group
            })
        case let .agent(group, face):
            let size = BellDrawing.size(group.name, heading, width)
            let height = max(size.height, face == nil ? 0 : 30)
            let textX: CGFloat = face == nil ? 0 : 40
            return (height, nil, { [weak self] in
                let view = UIView()
                let control = BellDrawing.button(group.name, font: heading, color: Ink.ink,
                    frame: CGRect(x: 0, y: 0, width: min(width, textX + size.width + 20), height: height),
                    action: { [weak self] in self?.openAgent(group.agentID) })
                control.setTitle(nil, for: .normal)
                control.accessibilityTraits = [.button, .header]
                control.accessibilityHint = String(localized: .Home.bellBoardHint(name: group.name))
                if let face {
                    let image = UIImageView(image: face)
                    image.frame = CGRect(x: 0, y: 0, width: 30, height: 30)
                    control.addSubview(image)
                }
                let label = BellDrawing.label(group.name, font: heading, frame: CGRect(x: textX, y: (height - size.height) / 2,
                    width: size.width, height: size.height))
                control.addSubview(label)
                control.addSubview(BellDrawing.symbol("chevron.right", font: .systemFont(ofSize: 13, weight: .semibold),
                    color: Ink.inkFaint, frame: CGRect(x: textX + size.width + 10, y: 0, width: 9, height: height)))
                view.addSubview(control)
                return view
            })
        case .otherRequests:
            return text(String(localized: .Home.bellHeadingOthers), font: heading, color: Ink.ink, traits: [.header, .staticText])
        case let .note(item, approval, project):
            // The bell ticks once a minute, so don't show a countdown in seconds.
            let age = approval ? ElicitationCardPresentation.expiryLine(expiresAtMs: item.approvalExpiry,
                nowMs: Int64(now.timeIntervalSince1970 * 1_000), showsSeconds: false)
                : item.raisedAtMs.map { AgentPagePresentation.compactAge($0, now: now) }
            let id = PlanCache.NoteID(itemID: item.id, approval: approval)
            let measured: PlanCache.Note
            if let cached = cache.notes[id], cached.item == item, cached.project == project {
                measured = cached
            } else {
                recordRowMeasurement()
                let prose: NSAttributedString
                if approval, item.opens || item.approvalQuestion != nil {
                    let cardWidth = view.bounds.width - view.safeAreaInsets.left - view.safeAreaInsets.right
                    let headline = item.approvalQuestion?.headline(cardWidth: cardWidth, traits: traitCollection) ?? item.question
                    prose = BellDrawing.standardLineBreaks(NSAttributedString(string: headline,
                        attributes: [.font: BellDrawing.question, .foregroundColor: Ink.ink]))
                } else {
                    prose = BellDrawing.prose(item.question, project: project, font: BellDrawing.question, color: Ink.ink, underlined: true)
                }
                let content = NeedsYouNoteView.Content(item: item, question: prose, approvalStyle: approval)
                measured = .init(item: item, project: project, prose: prose, layout: .init(content, width: width))
                cache.notes[id] = measured
            }
            let content = NeedsYouNoteView.Content(item: item, question: measured.prose, age: age, approvalStyle: approval)
            return (measured.layout.height, age == nil ? nil : now, { [weak self] in
                let view = NeedsYouNoteView(approvalStyle: approval)
                view.configure(content, width: width, layout: measured.layout) { [weak self] in self?.open($0) }
                view.bringIntoViewOnFocus = { [weak self] frame in self?.scroll.scrollRectToVisible(frame, animated: false) }
                return view
            })
        case let .problem(problem):
            let since = AgentPagePresentation.clockText(Int64(problem.since.timeIntervalSince1970 * 1_000), now: now,
                                                        calendar: .current, locale: .current)
            let detail = [problem.detail, String(localized: .Home.bellSince(time: since))].compactMap { $0 }.joined(separator: " ")
            let labelWidth = max(1, width - 62)
            let title = BellDrawing.size(problem.title, heading, labelWidth)
            let description = BellDrawing.size(detail, BellDrawing.meta, labelWidth)
            let buttonY = 16 + title.height + 4 + description.height + 12
            let buttonHeight = BellDrawing.line(BellDrawing.meta) + 14
            return (buttonY + buttonHeight + 16, now, { [weak self] in
                let card = PaperSurface(style: .warm(radius: 18))
                let isOffline = problem.kind == .notAnswering
                let icon = UIView(frame: CGRect(x: 17, y: 17.667, width: 18, height: 16))
                icon.addSubview(BellDrawing.symbol(isOffline ? "wifi.exclamationmark" : "exclamationmark.triangle.fill",
                    font: .systemFont(ofSize: 15, weight: .semibold), color: Ink.brick, frame: icon.bounds))
                icon.isAccessibilityElement = true
                icon.accessibilityTraits = .image
                icon.accessibilityLabel = isOffline ? String(localized: .Home.bellSignOffline) : String(localized: .Home.contextWarning)
                card.content.addSubview(icon)
                card.content.addSubview(BellDrawing.label(problem.title, font: heading,
                    frame: CGRect(origin: CGPoint(x: 46, y: 16), size: title)))
                card.content.addSubview(BellDrawing.label(detail, font: BellDrawing.meta, color: Ink.inkSoft,
                    frame: CGRect(origin: CGPoint(x: 46, y: 20 + title.height), size: description)))
                var x: CGFloat = 16
                let actions: [(String, () -> Void)] = problem.kind == .unconfirmed || problem.kind == .unpaired
                    ? [(String(localized: .Home.openComputers), { [weak self] in self?.model.onOpenComputer?(problem.computerKey) })]
                    : [(String(localized: .Home.tryAgain), { [weak self] in self?.model.onRetry?() }),
                       (String(localized: .Home.bellHideComputer), { [weak self] in self?.model.hideUntilBack(problem.computerKey) })]
                for (label, action) in actions {
                    let inset: CGFloat = category.isAccessibilityCategory ? 36 : 24
                    let w = BellDrawing.size(label, BellDrawing.meta, width).width + inset
                    let control = BellDrawing.button(label, font: BellDrawing.meta, color: Ink.ink,
                        frame: CGRect(x: x, y: buttonY, width: w, height: buttonHeight), action: action)
                    control.backgroundColor = Ink.ink.withAlphaComponent(0.11)
                    control.layer.cornerRadius = buttonHeight / 2
                    card.content.addSubview(control)
                    x += w + 10
                }
                return card
            })
        case .account:
            return (accountCards?.contentHeight ?? 0, nil, { [weak self] in self?.accountCards ?? UIView() })
        case let .newComputer(card):
            let box = card.box(width: width) { [weak self] in self?.pressNewComputer($0, card) }
            return (box.size.height, nil, box.make)
        case let .deletion(deletion):
            let box = deletion.approvalCard(width: width) { [weak accountDeletion] in
                Task { await accountDeletion?.cancel() }
            }
            return (box.size.height, nil, box.make)
        case let .notice(located, expanded, unread, busy, _, _, _):
            let card = NoticeCard(row: located, model: model, now: now, expanded: expanded, unread: unread)
            let store = model.notices
            let actions = attachmentActions[located.id]
            // Attachment titles and errors can change while a card is mounted.
            let cacheable = !expanded && actions == nil
            let age = card.age(located.notice.updatedAt)
            let layout: NoticeRowLayout
            if cacheable, let cached = cache.notices[located.id], cached.row == row, cached.age == age {
                layout = cached.layout
            } else {
                recordRowMeasurement()
                layout = NoticeRowLayout(content: card, width: width, disabled: busy, actions: actions, category: category)
                if cacheable {
                    cache.notices[located.id] = .init(row: row, age: age, layout: layout)
                }
            }
            return (layout.height, now, { [weak self] in
                guard let self else { return UIView() }
                let actions = self.actions(for: located)
                let open: (() -> Void)? = expanded ? nil : { [weak self] in
                    guard let self else { return }
                    model.tab = .notices
                    Task { await store?.open(located.id) }
                }
                let view = layout.makeView(attachments: actions, open: open, mute: { [weak self] in
                    guard let self, let store else { return }
                    present(NoticeMuteSheet(row: located, senderName: card.name, store: store), animated: true)
                }, dismiss: { [weak self] in
                    Task { await self?.model.notices?.dismiss(located.id) }
                })
                actions?.appear()
                return view
            })
        case .returnToNotices:
            let font = PaperText.font(.subheadline, category: category, weight: .medium)
            let length = BellDrawing.size(String(localized: .Home.noticesTitle), font, width)
            let x = font.pointSize / 15
            let glyph = BellDrawing.image("chevron.left", font: font)
            let icon = glyph?.size.width ?? 9
            let spacing: CGFloat = category.isAccessibilityCategory ? 6 : 6.5
            return (length.height + 12, nil, { [weak self] in
                let row = UIView()
                let control = BellDrawing.labelledSymbolButton(String(localized: .Home.noticesTitle), font: font,
                    frame: CGRect(x: x, y: 6, width: length.width + icon + spacing, height: length.height), symbol: "chevron.left",
                    iconFrame: CGRect(x: 0, y: 0, width: icon, height: length.height),
                    titleFrame: CGRect(x: icon + spacing, y: 0, width: length.width, height: length.height), multiline: false) {
                    [weak self] in self?.model.showNoticeList()
                }
                row.addSubview(control)
                return row
            })
        case let .moreNotices(disabled):
            return button(String(localized: .Home.noticesMore), font: body, enabled: !disabled) { [weak self] in
                Task { await self?.model.notices?.loadMore() }
            }
        case let .mutedNav(count):
            return button(String(localized: .Home.noticesMuted(count: String(count))), font: subheadline, padding: 12, wholeRow: true) { [weak self] in
                self?.model.showsMutedNotices = true
            }
        case let .mutedHeading(count): return text(String(localized: .Home.noticesMuted(count: String(count))), font: headline, color: Ink.ink)
        case let .muted(row, message, disabled):
            let size = BellDrawing.size(message, body, max(1, width - 32))
            let b = PaperButton.size(for: String(localized: .Home.noticesUnmute), width: width - 32, category: category)
            return (32 + size.height + 12 + b.height, nil, { [weak self] in
                let card = PaperSurface(style: .warm())
                card.content.addSubview(BellDrawing.label(message, font: body,
                    frame: CGRect(origin: CGPoint(x: 16, y: 16), size: size)))
                let button = PaperButton(String(localized: .Home.noticesUnmute)) { [weak self] in Task { await self?.model.notices?.unmute(row) } }
                button.frame = CGRect(origin: CGPoint(x: 16, y: 28 + size.height), size: b)
                button.isEnabled = !disabled
                card.content.addSubview(button)
                return card
            })
        case let .allNotices(fromUnread):
            return button(String(localized: .Home.noticesAll), font: fromUnread ? subheadline : body, padding: fromUnread ? 7.5 : 0,
                          centered: !fromUnread) { [weak self] in
                self?.model.tab = .notices
                if fromUnread { self?.model.notices?.opened = nil }
            }
        }
    }
}
