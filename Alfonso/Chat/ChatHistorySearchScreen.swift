import Observation
import UIKit

/// Search owns its full-screen navigation stack. Opening a hit never changes
/// the root stack or the live transcript's reading position.
final class ChatHistorySearchScreen: UINavigationController, UINavigationControllerDelegate {
    enum Route: Equatable {
        case anchor(messageID: String?)
    }

    private let search: ChatHistorySearch
    private let agentName: String
    private let openNewest: () -> Void
    let results: ChatSearchResults

    init(search: ChatHistorySearch, agentName: String, openNewest: @escaping () -> Void, initialQuery: String = "", now: @escaping () -> Date = { .now }) {
        self.search = search
        self.agentName = agentName
        self.openNewest = openNewest
        results = ChatSearchResults(search: search, agentName: agentName, initialQuery: initialQuery, now: now)
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
        delegate = self
        setNavigationBarHidden(true, animated: false)
        results.close = { [weak self] in self?.dismiss(animated: true) }
        results.open = { [weak self] route in self?.open(route) }
        setViewControllers([results], animated: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func viewDidLoad() {
        super.viewDidLoad()
        for gesture in [interactivePopGestureRecognizer, interactiveContentPopGestureRecognizer].compactMap({ $0 }) {
            gesture.delegate = EdgeSwipeBackDelegate.shared
            gesture.isEnabled = true
        }
    }

    func open(_ route: Route) {
        guard topViewController === results, transitionCoordinator == nil else { return }
        switch route {
        case let .anchor(messageID):
            let reader = ChatSearchAnchorReader(client: search.client, harness: search.harness, session: search.session, messageID: messageID)
            let page = ChatSearchAnchorScreen(reader: reader, agentName: agentName, openNewest: openNewest) { [weak self] in
                self?.popViewController(animated: true)
            }
            pushViewController(page, animated: true)
        }
    }

    func navigationController(_ navigationController: UINavigationController, willShow controller: UIViewController, animated: Bool) {
        setNavigationBarHidden(true, animated: animated)
    }
}

final class ChatSearchResults: ChatSidePage {
    private struct Content: Equatable {
        let state: ChatHistorySearch.State
        let hits: [ChatSearchHit]
        let hasMore: Bool
        let gap: String?
    }

    private let search: ChatHistorySearch
    private let agentName: String
    private let now: () -> Date
    private let initialQuery: String
    private var header: ChatSearchHeader?
    private let keyboardEdge = UIView()
    private var content: Content?
    private var debounce: Task<Void, Never>?
    var close: (() -> Void)?
    var open: ((ChatHistorySearchScreen.Route) -> Void)?

    init(search: ChatHistorySearch, agentName: String, initialQuery: String = "", now: @escaping () -> Date = { .now }) {
        self.search = search
        self.agentName = agentName
        self.initialQuery = initialQuery
        self.now = now
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func viewDidLoad() {
        super.viewDidLoad()
        let header = ChatSearchHeader(title: String(localized: .Chat.searchTitle(name: agentName)), query: initialQuery) { [weak self] in self?.close?() }
        header.onQueryChange = { [weak self] in self?.scheduleSearch($0) }
        self.header = header
        bar = header
        topPadding = 20
        bottomPadding = 20
        list.gap = 12
        list.keyboardDismissMode = .onDrag
        keyboardEdge.isHidden = true
        keyboardEdge.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(keyboardEdge)
        NSLayoutConstraint.activate([
            keyboardEdge.topAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            keyboardEdge.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            keyboardEdge.widthAnchor.constraint(equalToConstant: 0),
            keyboardEdge.heightAnchor.constraint(equalToConstant: 0),
        ])
        refresh()
    }

    override var bottomSafeInset: CGFloat {
        let keyboard = view.keyboardLayoutGuide.layoutFrame
        guard !keyboard.isEmpty else { return super.bottomSafeInset }
        return max(super.bottomSafeInset, view.bounds.maxY - keyboard.minY)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        scheduleSearch(header?.query ?? initialQuery)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        debounce?.cancel()
        debounce = nil
    }

    private func scheduleSearch(_ query: String) {
        debounce?.cancel()
        debounce = Task { [search] in
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            await search.search(query)
        }
    }

    func refresh() {
        let next = withObservationTracking {
            Content(state: search.state, hits: search.hits, hasMore: search.nextCursor != nil, gap: search.gap)
        } onChange: { [weak self] in Task { @MainActor in self?.refresh() } }
        guard content != next else { return }
        let becameUnavailable = content != nil && next.state == .unavailable
        content = next
        invalidateRows()
        if becameUnavailable { close?() }
    }

    override func placeRows(width: CGFloat, category: UIContentSizeCategory, geometryChanged: Bool) {
        guard let content else { return }
        let instant = now()
        let inside = max(1, width - 40)
        var rows: [ChatSideRow] = []
        switch content.state {
        case .ready where content.hits.isEmpty:
            let words = [String(localized: .Chat.searchNothing), content.gap].compactMap(\.self).joined(separator: "\n\n")
            rows.append(ChatSearchRows.notice(words, width: inside, category: category))
        case .idle:
            rows.append(ChatSearchRows.notice(String(localized: .Chat.searchEmpty), width: inside, category: category))
        case .loading:
            let side = DiagnosticsRowStyle.spinnerSide(category)
            rows.append(.init(id: "loading", height: side + 32) {
                let card = PaperSurface(style: .paper)
                let spinner = DiagnosticsRowStyle.spinner(side: side)
                spinner.center = CGPoint(x: inside / 2, y: 16 + side / 2)
                card.content.addSubview(spinner)
                return ChatSearchRows.inset(card, width: inside, height: side + 32)
            })
        case .failed:
            let text = ChatSideText(text: String(localized: .Chat.searchFailed), font: PaperText.font(.subheadline, category: category), color: AgentPagePalette.UIColors.inkSoft)
            let contentWidth = max(1, inside - 32)
            let textHeight = text.size(contentWidth).height
            let button = ChatSearchRows.actionSize(String(localized: .Chat.searchTryAgain), width: contentWidth, category: category)
            let height = 32 + textHeight + button.height + 12
            rows.append(.init(id: "failure", height: height) { [search] in
                let card = PaperSurface(style: .paper)
                text.add(to: card.content, x: 16, y: 16, width: contentWidth)
                let retry = ChatSearchRows.action(String(localized: .Chat.searchTryAgain)) { Task { await search.retry() } }
                retry.frame = CGRect(x: 16, y: 28 + textHeight, width: button.width, height: button.height)
                card.content.addSubview(retry)
                return ChatSearchRows.inset(card, width: inside, height: height)
            })
        case .ready:
            // Below everything that was found.
            if let gap = content.gap, !content.hasMore { rows.append(ChatSearchRows.notice(gap, width: inside, category: category)) }
            guard content.hasMore else { break }
            rows.append(ChatSearchRows.actionRow(String(localized: .Chat.searchMore), width: inside, category: category) { [search] in Task { await search.more() } })
        case .unavailable:
            break
        }
        let scale = ChatSideText.displayScale
        placeMeasuredRows(inputs: content.hits, after: rows, id: \.id, estimate: 92, measurement: .detached { [agentName] hit in
            ChatSearchResultRow.Layout(hit: hit, agentName: agentName, width: inside, category: category, now: instant, scale: scale)
        }, draw: { [weak self] hit, layout in
            ChatSideRow(id: hit.id, height: layout.height) {
                let cell = ChatSearchResultRow(layout: layout) { self?.open?(.anchor(messageID: hit.messageID)) }
                return ChatSearchRows.inset(cell, width: inside, height: layout.height)
            }
        })
    }
}

private final class ChatSearchHeader: UIView {
    private let titleBar: PaperSheetBarView
    private let surface = PaperSurface(style: .warm(radius: 14))
    private let field = SearchEntryField()
    private let clear = ClearSearchButton()
    private let icon = UIImageView()
    var onQueryChange: ((String) -> Void)?
    var query: String { field.text ?? "" }

    init(title: String, query: String, done: @escaping () -> Void) {
        titleBar = PaperSheetBarView(title: title, trailing: .init(title: String(localized: .Chat.searchDone), style: .init(kind: .primary), perform: done),
                                     trailingKeepsNaturalWidth: true)
        super.init(frame: .zero)
        backgroundColor = AgentPagePalette.UIColors.paper
        addSubview(titleBar)
        addSubview(surface)
        surface.content.addSubview(icon)
        surface.content.addSubview(field)
        surface.content.addSubview(clear)
        icon.tintColor = AgentPagePalette.UIColors.inkFaint
        icon.contentMode = .center
        field.text = query
        field.placeholder = String(localized: .Chat.searchField)
        field.textColor = AgentPagePalette.UIColors.ink
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.returnKeyType = .search
        field.addAction(UIAction { [weak self] _ in self?.changed() }, for: .editingChanged)
        field.addAction(UIAction { [weak self] _ in self?.field.resignFirstResponder() }, for: .editingDidEndOnExit)
        clear.accessibilityLabel = String(localized: .Chat.searchClear)
        clear.tintColor = AgentPagePalette.UIColors.inkFaint
        clear.addAction(UIAction { [weak self] _ in
            self?.field.text = ""
            self?.changed()
        }, for: .touchUpInside)
        clear.isHidden = query.isEmpty
        accessibilityElements = [titleBar, field, clear]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    private func changed() {
        clear.isHidden = query.isEmpty
        setNeedsLayout()
        superview?.setNeedsLayout()
        onQueryChange?(query)
    }

    private var font: UIFont { PaperText.font(.subheadline, category: traitCollection.preferredContentSizeCategory) }
    private var iconFont: UIFont { PaperText.font(.body, category: traitCollection.preferredContentSizeCategory) }
    private var fieldHeight: CGFloat { max(48, ChatSideText.lineHeight(font) + 2, iconFont.pointSize) }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        CGSize(width: size.width, height: titleBar.sizeThatFits(size).height + fieldHeight + 24)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let titleHeight = titleBar.sizeThatFits(bounds.size).height
        titleBar.frame = CGRect(x: 0, y: 0, width: bounds.width, height: titleHeight)
        let width = max(1, bounds.width - 40)
        surface.frame = CGRect(x: 20, y: titleHeight + 12, width: width, height: fieldHeight)
        icon.image = UIImage(systemName: "magnifyingglass", withConfiguration: UIImage.SymbolConfiguration(font: iconFont))
        let iconWidth = icon.image?.size.width ?? 20
        icon.frame = CGRect(x: 14, y: 0, width: iconWidth, height: fieldHeight)
        let x = 14 + iconWidth + 8
        field.font = font
        let textHeight = ChatSideText.lineHeight(font) + (query.isEmpty ? (font.pointSize > 24 ? 0 : 4) : 2)
        let glyph = UIImage(systemName: "xmark.circle.fill", withConfiguration: UIImage.SymbolConfiguration(font: iconFont))
        let side = max(28, glyph?.size.width ?? 0)
        field.frame = CGRect(x: x, y: (fieldHeight - textHeight) / 2,
                             width: max(1, width - x - 14 - (query.isEmpty ? 0 : side + 8)), height: textHeight)
        clear.glyphSide = iconFont.pointSize
        clear.setImage(glyph, for: .normal)
        clear.frame = CGRect(x: width - 14 - side, y: (fieldHeight - side) / 2, width: side, height: side)
    }
}

private final class SearchEntryField: UITextField {
    override var accessibilityValue: String? {
        get { text?.isEmpty == false ? text : placeholder }
        set { super.accessibilityValue = newValue }
    }
}

private final class ClearSearchButton: UIButton {
    var glyphSide: CGFloat = 17

    override var accessibilityFrame: CGRect {
        get {
            UIAccessibility.convertToScreenCoordinates(CGRect(x: bounds.midX - glyphSide / 2, y: bounds.midY - glyphSide / 2,
                                                              width: glyphSide, height: glyphSide), in: self)
        }
        set { super.accessibilityFrame = newValue }
    }
}
