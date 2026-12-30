import Observation
import UIKit

struct PadAgentSummary: Equatable {
    let state: AgentPagePresentation.StateLine
    let isWorking: Bool
    let status: String?
}

enum PadGridFilter: String, CaseIterable {
    // The raw values are parts of the buttons' identifiers and never shown.
    case all = "All"
    case needsYou = "Needs you"
    case working = "Working"
    case idle = "Idle"

    var title: String {
        switch self {
        case .all: String(localized: .Home.deskFilterAll)
        case .needsYou: String(localized: .Home.deskNeedsYou)
        case .working: String(localized: .Home.deskFilterWorking)
        case .idle: String(localized: .Home.deskFilterIdle)
        }
    }
}

@MainActor
@Observable
final class PadShellChrome {
    var fleet: [DockItem] = []
    var emptyState: HomeEmptyState?
    var summaries: [String: PadAgentSummary] = [:]
    var focusedID: String?
    var gridSelected = true
    var bellCount = 0
    var filter = PadGridFilter.all
    /// Whether the filter drawer's choices leave out Fonsos, unlike `filter`,
    /// the grid's own pills.
    var fleetFilterMark = FilterMark.none
    var query = ""
    var searches = false
    var gridTitleMinimumLeading: CGFloat = 0
    var railMinimumTop: CGFloat = 0
}

struct PadGridContent {
    struct AskRow: Identifiable, Equatable {
        var id: String { item.id }
        let agentID: String?
        let item: AgentPagePresentation.NeedsYouItem
    }

    let items: [DockItem]
    let summaries: [String: PadAgentSummary]
    let asks: [AskRow]

    static let minimumCardWidth: CGFloat = 280
    static let asksWidth: CGFloat = 320
    static let columnDividerWidth: CGFloat = 1
    static func showsAsksColumn(contentWidth: CGFloat) -> Bool { contentWidth >= 1_000 }

    static func cardsWidth(contentWidth: CGFloat) -> CGFloat {
        showsAsksColumn(contentWidth: contentWidth) ? contentWidth - asksWidth - columnDividerWidth : contentWidth
    }

    func waitingCount(for agentID: String) -> Int { waitingByAgent[agentID, default: 0] }

    private let waitingByAgent: [String: Int]

    @MainActor
    init(items: [DockItem], summaries: [String: PadAgentSummary], attention: AttentionModel) {
        self.items = items
        self.summaries = summaries
        let groups = attention.shownAskGroups
        waitingByAgent = Dictionary(groups.map { ($0.agentID, $0.items.count(where: \.countsAsWaiting)) }, uniquingKeysWith: +)
        asks = groups.flatMap { group in group.items.map { AskRow(agentID: group.agentID, item: $0) } }
            + attention.shownOtherAsks.map { AskRow(agentID: nil, item: $0) }
    }

    func agents(_ filter: PadGridFilter, query: String = "") -> [DockItem] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return items.filter { item in
            let working = summaries[item.agentID]?.isWorking == true
            let matches = switch filter {
            case .all: true
            case .needsYou: waitingCount(for: item.agentID) > 0
            case .working: working
            case .idle: !working
            }
            return matches && (query.isEmpty || item.displayName.localizedStandardContains(query))
        }
    }

    func foldedAsks(query: String) -> [AskRow] {
        let visibleIDs = Set(agents(.needsYou, query: query).map(\.agentID))
        return asks.filter { $0.agentID.map(visibleIDs.contains) == true }
    }
}


/// A measured grid with a separate asks list when the iPad has room for it.
final class PadAgentGrid: UIViewController {
    private struct CardRow {
        let frame: CGRect
        let card: MenuBox
        let element: PadCardAccessibilityElement
    }

    private struct Input: Equatable {
        let fleet: [DockItem]
        let summaries: [String: PadAgentSummary]
        let asks: [PadGridContent.AskRow]
        let faces: [String: UIImage]
        let filter: PadGridFilter
        let fleetFilterMark: FilterMark
        let emptyState: HomeEmptyState?
        let query: String
        let searches: Bool
        let titleLeading: CGFloat
        let width: CGFloat
        let category: UIContentSizeCategory
        let ages: [String?]
    }

    private let chrome: PadShellChrome
    private let attention: AttentionModel
    private let openAgent: (String) -> Void
    private let openAsk: (AskRoute) -> Void
    private let clock: MenuPageClock
    private var now: Date
    private var tick: Task<Void, Never>?
    private let titleLabel = PaperText.label(String(localized: .Home.menuFonsos), header: true)
    private let pills = UIScrollView()
    private let icons = PadGlassControls.glass()
    private let filterButton: UIButton
    private let filterDot = FilterDot()
    private let searchField = UITextField()
    let cards = PadCardScrollView()
    private let emptyView: HomeEmptyView
    private let asksColumn = UIScrollView()
    private let divider = UIView()
    private var tracking = false
    private var lastInput: Input?
    private var headerHeight: CGFloat = 0
    private var cardPrefix: [UIView] = []
    private var cardRows: [CardRow] = []
    private var mountedCards: [Int: UIView] = [:]
    private var orderedAsks: [UIView] = []
    private(set) var snapshotsApplied = 0
    private(set) var viewsConfigured = 0

    init(chrome: PadShellChrome, attention: AttentionModel, clock: MenuPageClock = MenuPageClock(),
         openAgent: @escaping (String) -> Void, openAsk: @escaping (AskRoute) -> Void, openFilter: @escaping () -> Void,
         onEmptyAction: @escaping (HomeEmptyState.Action) -> Void) {
        self.chrome = chrome
        self.attention = attention
        self.openAgent = openAgent
        self.openAsk = openAsk
        emptyView = HomeEmptyView(onAction: onEmptyAction)
        self.clock = clock
        now = clock.now()
        filterButton = PadGlassControls.button("line.3.horizontal.decrease", label: String(localized: .Home.deskFilterFonsos), action: openFilter)
        super.init(nibName: nil, bundle: nil)
        let search = PadGlassControls.button("magnifyingglass", label: String(localized: .Home.deskSearchFonsos)) { [weak self] in self?.toggleSearch() }
        search.frame = CGRect(x: 0, y: 0, width: 44, height: 44)
        filterButton.frame = CGRect(x: 44, y: 0, width: 44, height: 44)
        filterDot.place(onButtonAt: filterButton.frame)
        icons.contentView.addSubview(search)
        icons.contentView.addSubview(filterButton)
        icons.contentView.addSubview(filterDot)
        icons.accessibilityElements = [search, filterButton]
    }
    required init?(coder: NSCoder) { nil }
    deinit { tick?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = PaperPalette.paper
        for scroll in [pills, cards, asksColumn] {
            scroll.contentInsetAdjustmentBehavior = .never
            view.addSubview(scroll)
        }
        pills.showsHorizontalScrollIndicator = false
        cards.keyboardDismissMode = .interactive
        cards.onLayout = { [weak self] in self?.mountVisibleCards() }
        emptyView.isHidden = true
        view.addSubview(emptyView)
        asksColumn.backgroundColor = PaperPalette.bubble.withAlphaComponent(0.55)
        asksColumn.accessibilityIdentifier = "pad-asks-column"
        divider.backgroundColor = PaperPalette.hairline
        divider.isUserInteractionEnabled = false
        titleLabel.numberOfLines = 1
        searchField.placeholder = String(localized: .Home.deskSearchFonsos)
        searchField.borderStyle = .roundedRect
        searchField.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            chrome.query = searchField.text ?? ""
        }, for: .editingChanged)
        for child in [titleLabel, icons, searchField, divider] { view.addSubview(child) }
        view.accessibilityElements = [titleLabel, pills, icons, searchField, cards, emptyView, asksColumn]
        view.registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: UIView, _) in view.setNeedsLayout() }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        refresh()
        placeScrollViews()
        mountVisibleCards()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        now = clock.now()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        let opened = now
        let clock = clock
        tick = Task { [weak self] in
            let cadence = MenuPageClock.Cadence.periodic(60)
            var deadline = cadence.next(after: opened, opened: opened)
            while !Task.isCancelled {
                do { try await clock.sleep(deadline) } catch { return }
                guard !Task.isCancelled, let self else { return }
                let time = clock.now()
                guard time >= deadline else { continue }
                now = time
                refresh()
                deadline = cadence.next(after: time, opened: opened)
            }
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        tick?.cancel()
        tick = nil
    }

    func refresh() {
        guard viewIfLoaded?.bounds.width ?? 0 > 0 else { return }
        if tracking { draw(); return }
        tracking = true
        withObservationTracking {
            draw()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.tracking = false
                self?.refresh()
            }
        }
    }

    private func draw() {
        let grid = PadGridContent(items: chrome.fleet, summaries: chrome.summaries, attention: attention)
        let safe = view.safeAreaLayoutGuide.layoutFrame
        let category = traitCollection.preferredContentSizeCategory
        let input = Input(fleet: grid.items, summaries: grid.summaries, asks: grid.asks, faces: attention.faces,
            filter: chrome.filter, fleetFilterMark: chrome.fleetFilterMark, emptyState: chrome.emptyState, query: chrome.query,
            searches: chrome.searches, titleLeading: chrome.gridTitleMinimumLeading,
            width: safe.width, category: category, ages: grid.asks.map { $0.item.raisedAtMs.map { AgentPagePresentation.compactAge($0, now: now) } })
        guard input != lastInput else { return }
        lastInput = input
        snapshotsApplied += 1
        filterDot.show(input.fleetFilterMark, on: filterButton, size: PadGlassControls.symbolSize)
        title(grid, input: input)
        placeScrollViews()
        body(grid, input: input)
    }

    private func title(_ grid: PadGridContent, input: Input) {
        let left = max(20, input.titleLeading)
        let safe = view.safeAreaLayoutGuide.layoutFrame
        let titleFont = PaperText.font(.title2, category: input.category, weight: .bold)
        let font = PaperText.font(.subheadline, category: input.category, weight: .medium)
        let title = MenuBox.text(String(localized: .Home.menuFonsos), titleFont, PaperPalette.ink, width: max(1, input.width - 150), lines: 1)
        let filters = PadGridFilter.allCases.map { filter in
            let label = "\(filter.title) \(grid.agents(filter).count)"
            let selected = filter == input.filter
            let words = MenuBox.text(label, font, selected ? PaperPalette.paper : PaperPalette.ink, width: 400, lines: 1)
            let bubble = words.inset(x: 12, top: 7, bottom: 7)
                .card(MenuFurnitureLayout.edge(selected ? 0 : 1, radius: (words.size.height + 14) / 2,
                    fill: selected ? PaperPalette.ink : PaperPalette.card, shadow: false))
                .action(label, selected: selected) { [weak self] in self?.chrome.filter = filter }
            return MenuBox(size: bubble.size) {
                let button = bubble.make()
                button.accessibilityIdentifier = "pad-filter-\(filter.rawValue)"
                return button
            }
        }
        let strip = MenuBox.line(filters, gap: 6).inset(top: 4, bottom: 4)
        let height = max(44, title.size.height, strip.size.height)
        let y = safe.minY + 10
        titleLabel.font = titleFont
        titleLabel.frame = CGRect(x: safe.minX + left, y: y + (height - title.size.height) / 2,
                                  width: title.size.width, height: title.size.height)
        icons.frame = CGRect(x: safe.maxX - 108, y: y + (height - 44) / 2, width: 88, height: 44)
        let pillsX = titleLabel.frame.maxX + 14
        pills.frame = CGRect(x: pillsX, y: y + (height - strip.size.height) / 2,
                             width: max(0, icons.frame.minX - 14 - pillsX), height: strip.size.height)
        pills.subviews.forEach { $0.removeFromSuperview() }
        add(strip, to: pills, at: .zero)
        pills.contentSize = strip.size
        let fieldFont = PaperText.font(.body, category: input.category)
        let fieldHeight = max(34, MenuFurnitureLayout.align(fieldFont.lineHeight + 10))
        searchField.isHidden = !input.searches
        searchField.font = fieldFont
        if searchField.text != input.query { searchField.text = input.query }
        searchField.accessibilityLabel = input.query.isEmpty ? String(localized: .Home.deskSearchFonsos) : nil
        searchField.frame = CGRect(x: safe.minX + left, y: y + height + 8, width: max(0, input.width - left - 20), height: fieldHeight)
        headerHeight = height + 20 + (input.searches ? 8 + fieldHeight : 0)
    }

    private func toggleSearch() {
        chrome.searches.toggle()
        if !chrome.searches { chrome.query = ""; searchField.resignFirstResponder() }
        refresh()
        if chrome.searches { searchField.becomeFirstResponder() }
    }

    private func placeScrollViews() {
        let safe = view.safeAreaLayoutGuide.layoutFrame
        let wide = PadGridContent.showsAsksColumn(contentWidth: safe.width)
        let width = PadGridContent.cardsWidth(contentWidth: safe.width)
        let y = safe.minY + headerHeight
        let height = max(0, view.bounds.maxY - y)
        cards.frame = CGRect(x: safe.minX, y: y, width: width, height: height)
        emptyView.frame = CGRect(x: safe.minX, y: y, width: width, height: max(0, safe.maxY - y))
        asksColumn.frame = CGRect(x: cards.frame.maxX + 1, y: y, width: PadGridContent.asksWidth, height: height)
        divider.frame = CGRect(x: cards.frame.maxX, y: y, width: 1, height: height)
        asksColumn.isHidden = !wide
        divider.isHidden = !wide
        let inset = view.safeAreaInsets.bottom
        if cards.contentInset.bottom != inset { cards.contentInset.bottom = inset }
        if asksColumn.contentInset.bottom != inset { asksColumn.contentInset.bottom = inset }
    }

    private func body(_ grid: PadGridContent, input: Input) {
        let width = PadGridContent.cardsWidth(contentWidth: input.width)
        let wide = PadGridContent.showsAsksColumn(contentWidth: input.width)
        cardPrefix.forEach { $0.removeFromSuperview() }
        mountedCards.values.forEach { $0.removeFromSuperview() }
        orderedAsks.forEach { $0.removeFromSuperview() }
        cardPrefix = []
        cardRows = []
        mountedCards = [:]
        orderedAsks = []
        cards.isHidden = input.emptyState != nil
        emptyView.isHidden = input.emptyState == nil
        if let state = input.emptyState { emptyView.state = state }
        var y: CGFloat = 0
        if input.emptyState == nil, !wide, input.filter == .needsYou {
            let folded = askList(grid.foldedAsks(query: input.query), grid: grid, width: width - 40, faces: input.faces)
            cardPrefix.append(add(folded, to: cards, at: CGPoint(x: 20, y: y)))
            y += folded.size.height + 20
        }
        let visible = input.emptyState != nil ? [] : grid.agents(input.filter, query: input.query)
        if input.emptyState == nil, visible.isEmpty {
            let font = PaperText.font(.body, category: input.category)
            let empty = MenuBox.text(String(localized: .Home.deskNone), font, PaperPalette.inkSoft, width: width - 48)
            cardPrefix.append(add(empty, to: cards, at: CGPoint(x: (width - empty.size.width) / 2, y: y + 24)))
            y += empty.size.height + 48
        }
        let inside = max(1, width - 40)
        let columns = max(1, Int((inside + 14) / (PadGridContent.minimumCardWidth + 14)))
        let cardWidth = (inside - CGFloat(columns - 1) * 14) / CGFloat(columns)
        var tallest: CGFloat = 0
        for (index, agent) in visible.enumerated() {
            let column = index % columns
            if index > 0, column == 0 { y += tallest + 14; tallest = 0 }
            let row = agentCard(agent, summary: grid.summaries[agent.agentID], waiting: grid.waitingCount(for: agent.agentID),
                                width: cardWidth, category: input.category)
            let frame = CGRect(origin: CGPoint(x: 20 + CGFloat(column) * (cardWidth + 14), y: y), size: row.box.size)
            let element = PadCardAccessibilityElement(scroll: cards, frame: frame, label: row.label,
                identifier: "pad-card-\(agent.agentID)") { [weak self] in self?.openAgent(agent.agentID) }
            cardRows.append(.init(frame: frame, card: row.box, element: element))
            tallest = max(tallest, row.box.size.height)
        }
        cards.accessibilityElements = (cardPrefix as [Any]) + (cardRows.map(\.element) as [Any])
        cards.contentSize = CGSize(width: width, height: y + tallest + 20)
        mountVisibleCards()
        if wide {
            let asks = askList(grid.asks, grid: grid, width: PadGridContent.asksWidth - 32, faces: input.faces)
            orderedAsks = [add(asks, to: asksColumn, at: CGPoint(x: 16, y: 16))]
            asksColumn.contentSize = CGSize(width: PadGridContent.asksWidth, height: asks.size.height + 32)
        }
        asksColumn.accessibilityElements = orderedAsks
    }

    private func mountVisibleCards() {
        let visible = Set(cardRows.indices.filter { cards.bounds.intersects(cardRows[$0].frame) })
        for index in mountedCards.keys where !visible.contains(index) {
            mountedCards.removeValue(forKey: index)?.removeFromSuperview()
        }
        for index in visible.sorted() where mountedCards[index] == nil {
            let row = cardRows[index]
            mountedCards[index] = add(row.card, to: cards, at: row.frame.origin)
            viewsConfigured += 1
        }
    }

    private func agentCard(_ agent: DockItem, summary: PadAgentSummary?, waiting: Int, width: CGFloat,
                           category: UIContentSizeCategory) -> (box: MenuBox, label: String) {
        let inside = width - 28
        let badge: MenuBox?
        let waitingText = String(localized: .Home.deskWaitingCount(waiting: waiting))
        if waiting > 0 {
            let font = PaperText.font(.caption1, category: category, weight: .semibold)
            let words = MenuBox.text(waitingText, font, PaperPalette.ink, width: max(1, inside - 64), lines: 1)
            let size = words.size.height + 6
            badge = words.inset(x: 7, top: 3, bottom: 3)
                .card(MenuFurnitureLayout.edge(0, radius: size / 2, fill: PaperPalette.amberWash, shadow: false))
        } else { badge = nil }
        let available = max(1, inside - 56 - (badge.map { $0.size.width + 10 } ?? 0))
        let headline = PaperText.font(.headline, category: category, weight: .semibold)
        var words: [MenuBox] = [.text(agent.displayName, headline, PaperPalette.ink, width: available, lines: 1)]
        var labels = [agent.displayName]
        if let state = summary?.state {
            let font = PaperText.font(.caption1, category: category)
            let fault = state.tone == .fault
            let dot = MenuBox.dot(6, color: fault ? PaperPalette.brick : state.tone == .working ? PaperPalette.moss : PaperPalette.inkFaint)
            let ink = fault ? PaperPalette.brick : PaperPalette.inkSoft
            words.append(.line([dot, .text(state.text, font, ink, width: available - 10, lines: 1)], gap: 4))
            labels.append(state.text)
        }
        if waiting > 0 { labels.append(waitingText) }
        if let mark = agent.quietMark { labels.append(mark.name) }
        let face = MenuFurnitureLayout.face(agent.avatar, size: 46, quiet: agent.quietMark)
        let left = MenuBox.line([face, .column(words, gap: 2)], gap: 10)
        let header: MenuBox
        if let badge {
            let height = max(left.size.height, badge.size.height)
            header = .positioned([(left, CGPoint(x: 0, y: (height - left.size.height) / 2)),
                (badge, CGPoint(x: inside - badge.size.width, y: (height - badge.size.height) / 2))], width: inside, height: height)
        } else { header = left }
        var rows = [header]
        if let status = summary?.status {
            rows.append(.text(status, MenuFurnitureLayout.question, PaperPalette.ink, width: inside, lines: 3))
            labels.append(status)
        }
        let content = MenuBox.column(rows, gap: 10, width: inside).inset(x: 14, top: 14, bottom: 14)
        let height = max(146, content.size.height)
        let card = MenuBox.positioned([(content, .zero)], width: width, height: height)
            .card(MenuFurnitureLayout.edge(1, radius: 16, shadow: false))
        let spoken = labels.joined(separator: ", ")
        let touch = card.action(spoken) { [weak self] in self?.openAgent(agent.agentID) }
        let box = MenuBox(size: touch.size) {
            let button = touch.make()
            // The stable accessibility element owns focus even before the button is drawn.
            button.accessibilityElementsHidden = true
            return button
        }
        return (box, spoken)
    }

    private func askList(_ rows: [PadGridContent.AskRow], grid: PadGridContent, width: CGFloat, faces: [String: UIImage]) -> MenuBox {
        let portraits = Dictionary(uniqueKeysWithValues: grid.items.compactMap { item in item.avatar.map { (item.agentID, $0) } })
        let heading = MenuBox.text(String(localized: .Home.deskNeedsYouCount(count: String(rows.count))), MenuFurnitureLayout.rounded(12, .bold),
                                   PaperPalette.inkSoft, width: width, header: true)
        let boxes = rows.map { row -> MenuBox in
            let face = row.agentID.flatMap { faces[$0] ?? portraits[$0] }
            let question = MenuBox.text(row.item.question, MenuFurnitureLayout.question, PaperPalette.ink, width: width - 56)
            var marks: [MenuBox] = []
            let age = row.item.raisedAtMs.map { AgentPagePresentation.compactAge($0, now: now) }
            if let age { marks.append(.text(age, MenuFurnitureLayout.meta, PaperPalette.inkSoft, width: width - 70)) }
            if row.item.opens { marks.append(.icon("arrow.right", size: 12, weight: .medium, color: PaperPalette.inkSoft)) }
            let footer = MenuBox.line(marks, gap: 4)
            let footerRow = MenuBox.positioned([(footer, CGPoint(x: width - 56 - footer.size.width, y: 0))],
                                                width: width - 56, height: footer.size.height)
            let body = MenuBox.column([question, footerRow], gap: 6, width: width - 56).inset(x: 10, top: 10, bottom: 10)
                .card(MenuFurnitureLayout.edge(1, radius: 12, fill: PaperPalette.amberWash, border: PaperPalette.amberLine, shadow: false))
            let box = MenuBox.line([MenuFurnitureLayout.face(face, size: 28), body], gap: 8, centered: false)
            if case let .ask(requestID) = row.item.source {
                return box.action([row.item.question, age].compactMap { $0 }.joined(separator: ", ")) { [weak self] in
                    self?.openAsk(AskRoute(requestID: requestID))
                }
            }
            return box
        }
        return .column([heading] + boxes, gap: 10, width: width)
    }

    @discardableResult
    private func add(_ box: MenuBox, to parent: UIView, at origin: CGPoint) -> UIView {
        let child = box.make()
        child.frame = CGRect(origin: origin, size: box.size)
        parent.addSubview(child)
        return child
    }
}

final class PadCardScrollView: UIScrollView {
    var onLayout: (() -> Void)?

    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?()
    }
}

/// One VoiceOver item per measured card, independent of the visible buttons.
final class PadCardAccessibilityElement: UIAccessibilityElement {
    private weak var scroll: UIScrollView?
    let contentFrame: CGRect
    private let open: () -> Void

    init(scroll: UIScrollView, frame: CGRect, label: String, identifier: String, open: @escaping () -> Void) {
        self.scroll = scroll
        contentFrame = frame
        self.open = open
        super.init(accessibilityContainer: scroll)
        accessibilityFrameInContainerSpace = frame
        accessibilityTraits = .button
        accessibilityLabel = label
        accessibilityIdentifier = identifier
    }

    override func accessibilityElementDidBecomeFocused() {
        super.accessibilityElementDidBecomeFocused()
        scroll?.scrollRectToVisible(contentFrame, animated: false)
        scroll?.layoutIfNeeded()
    }

    override func accessibilityActivate() -> Bool {
        open()
        return true
    }
}
