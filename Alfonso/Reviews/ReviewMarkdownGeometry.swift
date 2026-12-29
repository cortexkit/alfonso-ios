import UIKit

/// Immutable source and geometry cross the measurement task; note state and views do not.
struct ReviewMarkdownItem: Sendable {
    let block: MarkdownSourcedBlock
    let run: Range<Int>?
    /// A Mermaid fence as it's drawn. Without one, the fence shows its code.
    var diagram: ChatDiagram? = nil

    /// `diagrams` has a slot for each fenced block, in order.
    static func items(_ blocks: [MarkdownSourcedBlock], diagrams: AskProseDiagrams? = nil) -> [Self] {
        var fences = (diagrams?.fences ?? [])[...]
        return blocks.flatMap { block in
            if case .code = block.block { return [Self(block: block, run: nil, diagram: fences.popFirst() ?? nil)] }
            guard let list = block.block.list, block.texts.count == list.items.count,
                  block.itemSpans.count == list.items.count else { return [Self(block: block, run: nil)] }
            return list.tightRuns.map { Self(block: block, run: $0) }
        }
    }

    func height(width: CGFloat, category: UIContentSizeCategory) -> CGFloat {
        let inside = ReviewableMarkdownRows.inside(width)
        if let diagram { return diagram.size(fitting: inside).height }
        if let run, let list = block.block.list {
            let indent = ReviewableMarkdownRows.markerWidth(run.map { list.marker(at: $0) }) + 6
            return run.reduce(CGFloat.zero) { height, index in
                height + ReviewableTextView.measure(block.texts[index], style: .body, width: inside - indent)
            } + CGFloat(max(0, run.count - 1)) * 4
        }
        switch block.block {
        case .paragraph where block.texts.count == 1:
            return ReviewableTextView.measure(block.texts[0], style: .body, width: inside)
        case let .heading(level, _) where block.texts.count == 1:
            return ReviewableTextView.measure(block.texts[0], style: .heading(level), width: inside)
        case let .code(text, _):
            return ReviewCodeBlock.contentSize(text, category: category).height + 16
        default:
            return RoomMarkdownDrawing.blocks([block.block], measuring: [], mentions: .init(), width: inside,
                                              category: category, style: .page(AttachmentReaderProse.body))
                .reduce(0) { $0 + $1.height }
        }
    }
}

/// Installs an exactly measured viewport before computing the offscreen suffix.
@MainActor
final class ReviewMarkdownGeometry {
    private struct Layout: Equatable, Sendable {
        let width: CGFloat
        let category: UIContentSizeCategory
    }

    let list = ChatSideList()
    private let blocks: [MarkdownSourcedBlock]
    /// The text that `blocks` were read from.
    private let text: String
    private var items: [ReviewMarkdownItem]
    /// The width that the diagrams in `items` were laid out for.
    private var diagramWidth: CGFloat?
    private let draw: (ReviewMarkdownItem, CGFloat, CGFloat, UIContentSizeCategory) -> UIView
    private var layout: Layout?
    private var chrome: [ChatSideRow] = []
    private var content: [ChatSideRow] = []
    private var worker: Task<Void, Never>?
    private var generation = 0
    private(set) var complete = false
    private(set) var firstRowsMeasured = 0
    private static let trailing = ChatSideRow(id: "review-end", height: 8, makeView: nil)

    init(blocks: [MarkdownSourcedBlock], text: String, draw: @escaping (ReviewMarkdownItem, CGFloat, CGFloat, UIContentSizeCategory) -> UIView) {
        self.blocks = blocks
        self.text = text
        items = ReviewMarkdownItem.items(blocks)
        self.draw = draw
        list.gap = 10
    }

    deinit { worker?.cancel() }

    func setChrome(_ rows: [ChatSideRow]) {
        chrome = rows
        guard let layout, layout.width == list.bounds.width,
              layout.category == list.traitCollection.preferredContentSizeCategory else { return }
        replaceRows()
    }

    func updateViewport() {
        guard list.bounds.width > 40, list.bounds.height > 0 else { return }
        let new = Layout(width: list.bounds.width, category: list.traitCollection.preferredContentSizeCategory)
        guard new != layout else { return }
        layout = new
        worker?.cancel()
        generation += 1
        let token = generation, inside = ReviewableMarkdownRows.inside(new.width)
        guard ChatDiagrams.mayContainDiagram(text), diagramWidth != inside else { return measure(new) }
        // The diagrams come first, so that no row changes its height when they're ready. Until then the page stays as it was.
        worker = Task { [weak self, text, blocks] in
            let diagrams = await AskProseDiagrams.prepare(text, width: inside, blocks: blocks.map(\.block))
            guard !Task.isCancelled, let self, generation == token else { return }
            items = ReviewMarkdownItem.items(blocks, diagrams: diagrams)
            diagramWidth = inside
            measure(new)
        }
    }

    private func measure(_ new: Layout) {
        let token = generation
        let budget = list.bounds.height + 80
        var extent = chrome.reduce(CGFloat.zero) { $0 + $1.height + list.gap }
        var prefix: [CGFloat] = []
        for item in items {
            let height = item.height(width: new.width, category: new.category)
            prefix.append(height)
            extent += height + list.gap
            if extent >= budget { break }
        }
        firstRowsMeasured = prefix.count
        content = makeRows(prefix, start: 0, layout: new)
        complete = prefix.count == items.count
        replaceRows()
        guard !complete else { return }
        let rest = items[prefix.count...]
        let start = prefix.count
        worker = Task.detached(priority: .userInitiated) { [weak self] in
            var heights: [CGFloat] = []
            heights.reserveCapacity(rest.count)
            for item in rest {
                guard !Task.isCancelled else { return }
                heights.append(item.height(width: new.width, category: new.category))
            }
            await self?.install(heights, start: start, layout: new, generation: token)
        }
    }

    private func replaceRows() {
        let anchor = list.contentOffset.y > 0.5 ? list.firstViewportRow?.id : nil
        list.replace(with: chrome + content + (complete ? [Self.trailing] : []), keeping: anchor)
    }

    private func install(_ heights: [CGFloat], start: Int, layout: Layout, generation: Int) {
        guard !Task.isCancelled, self.generation == generation else { return }
        let suffix = makeRows(heights, start: start, layout: layout)
        content.append(contentsOf: suffix)
        list.appendMeasuredRows(suffix + [Self.trailing])
        complete = true
        worker = nil
    }

    private func makeRows(_ heights: [CGFloat], start: Int, layout: Layout) -> [ChatSideRow] {
        heights.enumerated().map { offset, height in
            let index = start + offset
            return ChatSideRow(id: "review-block-\(index)", height: height) { [weak self] in
                guard let self else { return UIView() }
                return draw(items[index], layout.width, height, layout.category)
            }
        }
    }
}
