import UIKit

/// Parses and measures the Markdown on a background task, using the room
/// transcript's frame-based drawing (`RoomRowDrawing`), so the main thread only
/// installs finished frames. The scroll view installs only the blocks that touch
/// its viewport.
final class AskAttachmentMarkdownScroll: UIScrollView {
    private struct Layout: Equatable, Sendable {
        let width: CGFloat
        let category: UIContentSizeCategory
        let scale: CGFloat
    }

    private struct Input: @unchecked Sendable {
        let markdown: String
        let mentions: MentionDisplaySnapshot
        let layout: Layout
        let firstScreen: CGFloat
    }

    private enum Row: Sendable {
        case markdown(RoomRowDrawing)
        case diagram(ChatDiagram, CGRect)

        var frame: CGRect {
            switch self {
            case .markdown(let drawing): drawing.frame
            case .diagram(_, let frame): frame
            }
        }
    }

    nonisolated private static let codeWash = UIColor { traits in
        let secondary = UIColor.secondaryLabel.resolvedColor(with: traits)
        // Apply opacity to the resolved color without replacing its existing alpha.
        return secondary.withAlphaComponent(secondary.cgColor.alpha * 0.12)
    }

    private let markdown: String
    private let mentions: MentionDisplaySnapshot
    private let pagesForAccessibility: Bool
    private var request: Layout?
    private var displayedLayout: Layout?
    private var worker: Task<Void, Never>?
    private var rows: [Row] = []
    private var visible: [Int: UIView] = [:]
    private var lastAccessibilityOrder: [Int] = []
    var isViewportVisible = false {
        didSet { if oldValue != isViewportVisible { setNeedsLayout() } }
    }
    private(set) var layoutInstallations = 0
    private(set) var blocksMounted = 0

    init(markdown: String, pagesForAccessibility: Bool = false) {
        self.markdown = markdown
        self.pagesForAccessibility = pagesForAccessibility
        mentions = MentionDisplay.current
        super.init(frame: .zero)
        contentInsetAdjustmentBehavior = .never
        alwaysBounceVertical = true
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in view.setNeedsLayout() }
    }

    required init?(coder: NSCoder) { nil }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil, worker != nil {
            worker?.cancel()
            worker = nil
            request = nil
        } else if newWindow != nil {
            setNeedsLayout()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard window != nil, bounds.width > 40 else { return }
        let layout = Layout(width: bounds.width - 40, category: traitCollection.preferredContentSizeCategory,
                            scale: max(1, traitCollection.displayScale))
        if request != layout { prepare(layout) }
        mountViewport()
    }

    override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        guard pagesForAccessibility else { return super.accessibilityScroll(direction) }
        let shown = lastAccessibilityOrder.filter { visible[$0]?.frame.intersects(bounds) == true }
        let overlap = shown.compactMap { visible[$0]?.bounds.height }.max() ?? 20
        guard scrollReaderPage(for: direction, overlap: overlap) else { return super.accessibilityScroll(direction) }
        let next = lastAccessibilityOrder.filter { !shown.contains($0) && visible[$0]?.frame.intersects(bounds) == true }
        let backward = direction == .up || direction == .previous
        if let target = (backward ? next.last : next.first).flatMap({ visible[$0] }) {
            UIAccessibility.post(notification: .layoutChanged, argument: target)
        }
        return true
    }

    private func prepare(_ layout: Layout) {
        worker?.cancel()
        request = layout
        let input = Input(markdown: markdown, mentions: mentions, layout: layout, firstScreen: bounds.height + 80)
        worker = Task.detached(priority: .userInitiated) { [weak self] in
            let blocks = MarkdownBlock.parse(input.markdown, lineBreaks: .joined)
            let diagrams = await AskProseDiagrams.prepare(input.markdown, width: input.layout.width, blocks: blocks)
            var fences = (diagrams?.fences ?? [])[...]
            let style = MarkdownProseStyle.page(ProseStyle(font: .systemFont(ofSize: 17), color: AgentPagePalette.UIColors.ink))
            var prepared: [Row] = []
            var repeated: [String: RoomRowDrawing] = [:]
            var firstInstalled = false
            var y: CGFloat = 18
            for (index, block) in blocks.enumerated() {
                guard !Task.isCancelled else { return }
                let key: String? = if case .code(let text, _) = block { text } else { nil }
                let row: Row
                if key != nil, let slot = fences.popFirst(), let diagram = slot {
                    let size = AskProseLayout.size(of: diagram, width: input.layout.width)
                    let x = 20 + (input.layout.width - size.width) / 2
                    row = .diagram(diagram, CGRect(origin: CGPoint(x: x, y: y), size: size))
                } else {
                    // Run logs often repeat exactly the same fenced status block.
                    let measured = key.flatMap { repeated[$0] } ?? RoomMarkdownDrawing.blocks([block], measuring: [],
                        mentions: input.mentions, width: input.layout.width, category: input.layout.category, style: style).first
                    guard let measured else { continue }
                    let plan = key.flatMap { repeated[$0] } ?? Self.aligned(measured, block: block, layout: input.layout)
                    if let key, repeated.count < 32 { repeated[key] = plan }
                    row = .markdown(plan.at(20, y))
                }
                prepared.append(row)
                y = row.frame.maxY + 6
                // Publish a diagram document at its full measured height, even
                // when a diagram lies below the first screen. Logs still get
                // their first screen early without mounting the rest.
                if diagrams == nil, !firstInstalled, y >= input.firstScreen, index + 1 < blocks.count {
                    firstInstalled = true
                    await self?.install(prepared, for: input.layout, complete: false)
                }
            }
            guard !Task.isCancelled else { return }
            await self?.install(prepared, for: input.layout, complete: true)
        }
    }

    private func install(_ prepared: [Row], for layout: Layout, complete: Bool) {
        guard !Task.isCancelled, request == layout else { return }
        // Completion appends an off-screen suffix without disturbing the first screen.
        if displayedLayout != layout {
            displayedLayout = layout
            for view in visible.values { view.removeFromSuperview() }
            visible.removeAll(keepingCapacity: true)
            lastAccessibilityOrder = []
        }
        layoutInstallations += 1
        rows = prepared
        contentSize = CGSize(width: bounds.width, height: max(bounds.height, (prepared.last?.frame.maxY ?? 0) + 18))
        if complete { worker = nil }
        mountViewport()
    }

    private func mountViewport() {
        guard isViewportVisible else {
            guard !visible.isEmpty else { return }
            for view in visible.values { view.removeFromSuperview() }
            visible.removeAll(keepingCapacity: true)
            lastAccessibilityOrder = []
            accessibilityElements = []
            return
        }
        guard !rows.isEmpty else { return }
        let viewport = bounds.insetBy(dx: 0, dy: -56)
        var start = 0, end = rows.count
        while start < end {
            let midpoint = (start + end) / 2
            if rows[midpoint].frame.maxY < viewport.minY { start = midpoint + 1 } else { end = midpoint }
        }
        var shown: [Int] = []
        for index in start..<rows.count {
            guard rows[index].frame.minY <= viewport.maxY else { break }
            shown.append(index)
            if visible[index] == nil {
                let view = draw(rows[index])
                addSubview(view)
                visible[index] = view
                blocksMounted += 1
            }
        }
        for index in Array(visible.keys) where !shown.contains(index) {
            visible.removeValue(forKey: index)?.removeFromSuperview()
        }
        if shown != lastAccessibilityOrder {
            lastAccessibilityOrder = shown
            accessibilityElements = shown.compactMap { visible[$0] }
        }
    }

    private func draw(_ row: Row) -> UIView {
        switch row {
        case .markdown(let drawing):
            return draw(drawing)
        case .diagram(let diagram, let frame):
            let view = ChatDiagramView(diagram)
            view.frame = frame
            return view
        }
    }

    private func draw(_ drawing: RoomRowDrawing) -> UIView {
        var shell = drawing
        shell.children = []
        let view: UIView
        if case .prose(let text) = shell.graphic, !Self.hasAttachmentOrLink(text) {
            let prose = AskAttachmentTextView(text: text.string, font: .systemFont(ofSize: 17), color: AgentPagePalette.UIColors.ink)
            prose.attributedText = text
            prose.frame = shell.frame
            view = prose
        } else {
            view = RoomRowView.make(shell, traits: traitCollection, perform: { _ in })
        }
        for child in drawing.children { view.addSubview(draw(child)) }
        return view
    }

    private static func hasAttachmentOrLink(_ text: NSAttributedString) -> Bool {
        var found = false
        text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attributes, _, stop in
            found = attributes[.attachment] != nil || attributes[.link] != nil
            if found { stop.pointee = true }
        }
        return found
    }

    nonisolated private static func aligned(_ drawing: RoomRowDrawing, block: MarkdownBlock, layout: Layout) -> RoomRowDrawing {
        let scale = layout.scale
        func roundUp(_ value: CGFloat) -> CGFloat { ceil(value * scale) / scale }
        var plan = drawing
        if block.list != nil {
            // A marker shares the baseline of the first line, not an integral-point row of its own.
            var y: CGFloat = 0
            for run in plan.children.indices {
                var group = plan.children[run]
                var lineY: CGFloat = 0
                for item in group.children.indices {
                    var line = group.children[item]
                    let height = roundUp(line.children[1].height)
                    line.children[0].frame.size.height = min(line.children[0].height, height)
                    line.frame.origin.y = lineY
                    line.frame.size.height = height
                    lineY = line.frame.maxY + 3
                    group.children[item] = line
                }
                group.frame.origin.y = y
                group.frame.size.height = max(0, lineY - 3)
                y = group.frame.maxY + 6
                plan.children[run] = group
            }
            plan.frame.size.height = max(0, y - 6)
        } else if case .paragraph = block {
            // Each SwiftUI prose block occupies whole display pixels. Keep
            // one block's fractional measurement from shifting every row below it.
            plan.frame.size.height = roundUp(plan.height)
        } else if case .code(let code, _) = block, var viewport = plan.children.first, var text = viewport.children.first,
                  case .prose(let glyphs) = text.graphic {
            // The reader's footnote style adds leading between lines. Putting it
            // below the text instead would compress every line of a long log.
            let leading: CGFloat = layout.category.isAccessibilityCategory ? 0.4 : 2.5
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = leading
            let spaced = NSMutableAttributedString(attributedString: glyphs)
            spaced.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: spaced.length))
            text.graphic = .prose(spaced)
            let lines = code.utf8.reduce(1) { $1 == 10 ? $0 + 1 : $0 }
            let height = roundUp(text.height + CGFloat(lines - 1) * leading)
            text.frame.size.height = height
            viewport.frame.size = CGSize(width: max(1, layout.width - 16), height: height)
            viewport.children = [text]
            plan.frame.size = CGSize(width: layout.width, height: height + 16)
            plan.graphic = .group(fill: Self.codeWash, radius: 6)
            plan.children = [viewport]
        }
        return plan
    }
}
