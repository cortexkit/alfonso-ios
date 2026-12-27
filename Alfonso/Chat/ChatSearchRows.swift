import Observation
import UIKit

@MainActor
enum ChatSearchRows {
    static func inset(_ child: UIView, width: CGFloat, height: CGFloat) -> UIView {
        let row = UIView()
        child.frame = CGRect(x: 20, y: 0, width: width, height: height)
        row.addSubview(child)
        return row
    }

    static func action(_ title: String, perform: @escaping () -> Void) -> PaperButton {
        PaperButton(title, style: .init(kind: .primary), action: perform)
    }

    static func actionSize(_ title: String, width: CGFloat, category: UIContentSizeCategory) -> CGSize {
        PaperButton.size(for: title, width: width, category: category, style: .init(kind: .primary))
    }

    static func actionRow(_ title: String, width: CGFloat, category: UIContentSizeCategory, perform: @escaping () -> Void) -> ChatSideRow {
        let size = actionSize(title, width: width, category: category)
        return ChatSideRow(id: title, height: size.height) {
            inset(action(title, perform: perform), width: size.width, height: size.height)
        }
    }

    static func notice(_ message: String, width: CGFloat, category: UIContentSizeCategory) -> ChatSideRow {
        let text = ChatSideText(text: message, font: PaperText.font(.body, category: category), color: AgentPagePalette.UIColors.inkSoft)
        let height = text.size(width - 32).height + 32
        return ChatSideRow(id: message, height: height) {
            let card = PaperSurface(style: .paper)
            text.add(to: card.content, x: 16, y: 16, width: width - 32)
            return inset(card, width: width, height: height)
        }
    }
}

final class ChatSearchResultRow: UIControl {
    struct Layout: Sendable {
        let author: String
        let date: String
        let authorFont: UIFont
        let dateFont: UIFont
        let snippet: Snippet
        let snippetFont: UIFont
        let markedFont: UIFont
        let width: CGFloat
        let titleHeight: CGFloat
        let authorSize: CGSize
        let dateSize: CGSize
        let snippetHeight: CGFloat

        init(hit: ChatSearchHit, agentName: String, width: CGFloat, category: UIContentSizeCategory, now: Date, scale: CGFloat) {
            let available = max(1, width - 32)
            author = hit.author(agentName: agentName)
            date = hit.when(now: now)
            authorFont = PaperText.font(.subheadline, category: category, weight: .semibold)
            dateFont = PaperText.font(.caption1, category: category)
            snippetFont = PaperText.font(.body, category: category)
            markedFont = PaperText.font(.body, category: category, weight: .semibold)
            snippet = Snippet(hit)
            dateSize = ChatSideText.measure(date, font: dateFont, width: available, scale: scale)
            authorSize = ChatSideText.measure(author, font: authorFont, width: max(1, available - dateSize.width - 8), scale: scale)
            titleHeight = max(authorSize.height, dateSize.height)
            let lines = snippet.attributed(font: snippetFont, marked: markedFont).boundingRect(
                with: CGSize(width: available, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            let rawHeight = snippetFont.lineHeight
            let count = max(1, (lines.height / rawHeight).rounded())
            if category.isAccessibilityCategory {
                snippetHeight = count * ceil(rawHeight)
            } else {
                let leading: CGFloat = 5 / 3
                snippetHeight = ceil((lines.height + (count - 1) * leading) * scale - 0.00001) / scale
            }
            self.width = width
        }

        var height: CGFloat { 32 + titleHeight + 8 + snippetHeight }
    }

    private let surface = PaperSurface(style: .paper)

    init(layout: Layout, action: @escaping () -> Void) {
        super.init(frame: .zero)
        addSubview(surface)
        surface.isUserInteractionEnabled = false
        let width = layout.width - 32
        let authorWidth = max(1, width - layout.dateSize.width - 8)
        let author = ChatSideText(text: layout.author, font: layout.authorFont)
        let date = ChatSideText(text: layout.date, font: layout.dateFont, color: AgentPagePalette.UIColors.inkSoft)
        author.add(to: surface.content, x: 16, y: 16 + (layout.titleHeight - layout.authorSize.height) / 2, width: authorWidth)
        date.add(to: surface.content, x: 16, y: 16 + (layout.titleHeight - layout.dateSize.height) / 2, width: width, alignment: .right)
        let snippet = UILabel(frame: CGRect(x: 16, y: 24 + layout.titleHeight, width: width, height: layout.snippetHeight))
        snippet.numberOfLines = 0
        snippet.attributedText = layout.snippet.attributed(font: layout.snippetFont, marked: layout.markedFont, ink: AgentPagePalette.UIColors.ink)
        surface.content.addSubview(snippet)
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = [layout.author, layout.date, layout.snippet.text].joined(separator: ", ")
        addAction(UIAction { _ in action() }, for: .touchUpInside)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func layoutSubviews() { super.layoutSubviews(); surface.frame = bounds }

    override func accessibilityActivate() -> Bool {
        sendActions(for: .touchUpInside)
        return true
    }

    static func highlighted(_ hit: ChatSearchHit, category: UIContentSizeCategory = .large) -> NSAttributedString {
        Snippet(hit).attributed(font: PaperText.font(.body, category: category),
                                marked: PaperText.font(.body, category: category, weight: .semibold), ink: AgentPagePalette.UIColors.ink)
    }

    struct Snippet: Sendable {
        let text: String
        let ranges: [NSRange]

        init(_ hit: ChatSearchHit) {
            let map = try? MarkdownCharacterMap(markdown: hit.snippet)
            let plain = map.map { String($0.rendered.characters) } ?? String(MarkdownBlock.inline(hit.snippet).characters)
            text = plain
            ranges = hit.highlightRanges.compactMap { range in
                let utf8 = hit.snippet.utf8
                let bytes = utf8.distance(from: utf8.startIndex, to: range.lowerBound)..<utf8.distance(from: utf8.startIndex, to: range.upperBound)
                guard let rendered = map?.renderedRange(overlapping: bytes) else { return nil }
                let range = NSRange(location: rendered.lowerBound, length: rendered.count)
                return Range(range, in: plain) == nil ? nil : range
            }
        }

        func attributed(font: UIFont, marked: UIFont, ink: UIColor? = nil) -> NSAttributedString {
            var base: [NSAttributedString.Key: Any] = [.font: font]
            var highlight: [NSAttributedString.Key: Any] = [.font: marked]
            if let ink {
                base[.foregroundColor] = ink
                highlight[.backgroundColor] = ink.withAlphaComponent(0.10)
            }
            let string = NSMutableAttributedString(string: text, attributes: base)
            for range in ranges { string.addAttributes(highlight, range: range) }
            return string
        }
    }
}

final class ChatSearchAnchorScreen: ChatSidePage {
    private struct Content: Equatable {
        let rows: [ChatSearchAnchorReader.Row]
        let messageID: String?
        let foundRow: String?
        let hasBefore: Bool
        let hasAfter: Bool
        let loading: Bool
        let failed: Bool
    }

    let reader: ChatSearchAnchorReader
    private let agentName: String
    private let openNewest: () -> Void
    private let back: () -> Void
    private var content: Content?
    private var initialRead: Task<Void, Never>?
    private var centerPending = false
    private var firstID: String?

    init(reader: ChatSearchAnchorReader, agentName: String, openNewest: @escaping () -> Void, back: @escaping () -> Void = {}) {
        self.reader = reader
        self.agentName = agentName
        self.openNewest = openNewest
        self.back = back
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override func viewDidLoad() {
        super.viewDidLoad()
        bar = PaperSheetBarView(title: agentName, leading: .init(title: String(localized: .Chat.searchBack), symbol: "chevron.left", perform: back))
        footer = ChatSearchFooter(openNewest: openNewest)
        topPadding = 20
        bottomPadding = 20
        list.gap = 16
        refresh()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        initialRead = Task { [weak self, reader] in
            await reader.around()
            guard !Task.isCancelled, let self else { return }
            centerPending = true
            refresh()
            invalidateRows()
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        initialRead?.cancel()
        initialRead = nil
    }

    func refresh() {
        let next = withObservationTracking {
            Content(rows: reader.rows, messageID: reader.messageID, foundRow: reader.foundRow, hasBefore: reader.hasBefore,
                    hasAfter: reader.hasAfter, loading: reader.loading, failed: reader.failed)
        } onChange: { [weak self] in Task { @MainActor in self?.refresh() } }
        guard content != next else { return }
        content = next
        invalidateRows()
    }

    override func placeRows(width: CGFloat, category: UIContentSizeCategory, geometryChanged: Bool) {
        guard let content else { return }
        let inside = max(1, width - 40)
        let before = content.hasBefore ? [ChatSearchRows.actionRow(String(localized: .Chat.searchEarlier), width: inside, category: category) { [reader] in
            Task { await reader.before() }
        }] : []
        var rows: [ChatSideRow] = []
        if content.hasAfter {
            rows.append(ChatSearchRows.actionRow(String(localized: .Chat.searchLater), width: inside, category: category) { [reader] in Task { await reader.after() } })
        }
        if content.loading {
            let side = DiagnosticsRowStyle.spinnerSide(category)
            rows.append(.init(id: "loading", height: side) {
                let wrapper = UIView()
                let spinner = DiagnosticsRowStyle.spinner(side: side)
                spinner.center = CGPoint(x: side / 2, y: side / 2)
                wrapper.addSubview(spinner)
                return ChatSearchRows.inset(wrapper, width: side, height: side)
            })
        }
        if content.failed {
            let text = ChatSideText(text: String(localized: .Chat.chatMessageFailed), font: PaperText.font(.body, category: category), color: AgentPagePalette.UIColors.inkSoft)
            rows.append(.init(id: "failure", height: text.size(inside).height) {
                let view = UIView()
                text.add(to: view, x: 20, y: 0, width: inside)
                return view
            })
            rows.append(ChatSearchRows.actionRow(String(localized: .Chat.searchTryAgain), width: inside, category: category) { [reader] in Task { await reader.retry() } })
        }
        let start: RowStart? = centerPending ? content.foundRow.map { .row($0, at: list.bounds.midY - list.bounds.minY) } : nil
        let anchor = centerPending ? nil : list.firstViewportRow?.id ?? firstID
        let bodyWidth = max(1, inside - 36 - 32)
        let authorFont = PaperText.font(.subheadline, category: category, weight: .semibold)
        let scale = ChatSideText.displayScale
        let focusID = content.messageID
        placeMeasuredRows(before: before, inputs: content.rows, after: rows, id: { $0.id }, estimate: 94, startingAt: start, keeping: anchor,
                          measurement: .batched { [agentName] input in
            let message = input.message
            let author = ChatSideText(text: message.isFromUser ? String(localized: .Chat.searchYou) : agentName, font: authorFont)
            let bodyHeight = AgentTurnBodyView.height(for: message.text, width: bodyWidth)
            return (author, author.size(bodyWidth, scale: scale).height, bodyHeight)
        }, draw: { input, measured in
            let (author, titleHeight, bodyHeight) = measured
            let message = input.message
            let height = 32 + titleHeight + 8 + bodyHeight
            let selected = focusID != nil && message.messageID == focusID
            return ChatSideRow(id: input.id, height: height) {
                let border: PaperBorder = selected ? .init(width: 2, color: AgentPagePalette.UIColors.ink.withAlphaComponent(0.5)) : .hairline
                let surface = PaperSurface(style: .init(radius: 18, fill: message.isFromUser ? PaperPalette.bubble : PaperPalette.card,
                                                        border: border, shadow: nil))
                author.add(to: surface.content, x: 16, y: 16, width: bodyWidth)
                let body = AgentTurnBodyView()
                body.render(text: message.text)
                body.frame = CGRect(x: 16, y: titleHeight + 24, width: bodyWidth, height: bodyHeight)
                surface.content.addSubview(body)
                let wrapper = UIView()
                surface.frame = CGRect(x: message.isFromUser ? 56 : 20, y: 0, width: inside - 36, height: height)
                wrapper.addSubview(surface)
                return wrapper
            }
        })
        firstID = content.rows.first?.id
        if centerPending {
            centerPending = false
            if let id = content.foundRow { _ = list.center(id) }
        }
    }
}

private final class ChatSearchFooter: UIView {
    private static let title = String(localized: .Chat.chatToNewest)
    private let button: PaperButton

    init(openNewest: @escaping () -> Void) {
        button = ChatSearchRows.action(Self.title, perform: openNewest)
        super.init(frame: .zero)
        backgroundColor = AgentPagePalette.UIColors.paper
        addSubview(button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    private func measured(_ width: CGFloat) -> CGSize {
        ChatSearchRows.actionSize(Self.title, width: max(1, width - 32), category: traitCollection.preferredContentSizeCategory)
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize { CGSize(width: size.width, height: measured(size.width).height + 32) }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = measured(bounds.width)
        button.frame = CGRect(x: (bounds.width - size.width) / 2, y: 16, width: size.width, height: size.height)
    }
}
