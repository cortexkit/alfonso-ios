import UIKit

/// Draws one row per block or tight list run. Its source offsets stay with the row when the cell is reused.
@MainActor
struct ReviewableMarkdownRows {
    let model: ReviewReaderModel
    let marks: [ReviewMark]
    let note: (ReviewNoteKind, MarkdownAnchor) -> Void
    let openMark: (ReviewMark) -> Void

    nonisolated static let margin: CGFloat = 20
    nonisolated static func inside(_ width: CGFloat) -> CGFloat { max(1, width - 2 * margin) }

    func draw(_ item: ReviewMarkdownItem, width: CGFloat, height: CGFloat, category: UIContentSizeCategory) -> UIView {
        let block = item.block
        let local = marks.filter { $0.byteRange?.overlaps(block.span.byteRange) == true }
        let row: ReviewRow
        if let run = item.run, let list = block.block.list {
            row = listRow(run, list: list, block: block, marks: local)
        } else {
            let body: ReviewRow
            switch block.block {
            case .paragraph where block.texts.count == 1:
                body = text(block.texts[0], style: .body, block: block, marks: local, measuredHeight: height)
            case let .heading(level, _) where block.texts.count == 1:
                body = text(block.texts[0], style: .heading(level), block: block, marks: local, measuredHeight: height)
            default: body = item.diagram.map { diagram($0, block: block) } ?? fallback(block)
            }
            row = dots(local.filter { $0.byteRange.map { block.span.byteRange.contains($0.lowerBound) } ?? false }, on: body, in: block, isDrawn: item.diagram != nil)
        }
        return row.make(width, category)
    }

    private func text(_ source: MarkdownSourceText, style: ReviewableTextView.Style,
                      block: MarkdownSourcedBlock, marks: [ReviewMark], measuredHeight: CGFloat? = nil) -> ReviewRow {
        let model = model
        let note = note
        let noted = marks.compactMap(\.byteRange)
        let whole = { try? MarkdownAnchor.make(file: model.file, block: block) }
        func height(_ width: CGFloat) -> CGFloat {
            measuredHeight ?? ReviewableTextView.measure(source, style: style, width: width)
        }
        return ReviewRow { width, _ in
            height(width)
        } make: { width, _ in
            let drawn = ReviewableTextView.drawn(source, style: style, noted: noted)
            let view = ReviewableTextView(text: drawn.text, writable: { model.canWrite }, anchor: { range in
                ReviewableTextView.anchor(selection: range, map: drawn.map, source: source, file: model.file, wholeBlock: whole)
            }, note: note)
            view.map = drawn.map
            view.lineHeight = style.font.lineHeight
            view.frame.size = CGSize(width: width, height: height(width))
            return view
        }
    }

    private func listRow(_ run: Range<Int>, list: MarkdownList, block: MarkdownSourcedBlock, marks: [ReviewMark]) -> ReviewRow {
        let markers = run.map { list.marker(at: $0) }
        let markerWidth = Self.markerWidth(markers)
        let rows = run.enumerated().map { index, item in
            let passage = text(block.texts[item], style: .body, block: block, marks: marks)
            return ReviewRow { width, category in
                passage.measure(max(1, width - markerWidth - 6), category)
            } make: { width, category in
                let parent = UIView()
                let marker = ReviewRow.label(markers[index], font: .monospacedDigitSystemFont(ofSize: 17, weight: .regular),
                                             color: PaperPalette.inkSoft).make(markerWidth, category)
                marker.frame.origin.x = markerWidth - marker.frame.width
                let label = passage.make(max(1, width - markerWidth - 6), category)
                label.frame.origin.x = markerWidth + 6
                parent.addSubview(marker)
                parent.addSubview(label)
                return parent
            }
        }
        let bytes = block.itemSpans[run.lowerBound].start..<block.itemSpans[run.upperBound - 1].end
        return dots(marks.filter { $0.byteRange.map { bytes.contains($0.lowerBound) } ?? false }, on: .column(rows, spacing: 4), in: block)
    }

    nonisolated static func markerWidth(_ markers: [String]) -> CGFloat {
        switch markers.map(\.count).max() ?? 1 {
        case ...1: 10
        case 2: 20
        default: 30
        }
    }

    /// A note on a diagram is about the whole of it.
    private func diagram(_ diagram: ChatDiagram, block: MarkdownSourcedBlock) -> ReviewRow {
        ReviewRow { width, _ in
            diagram.size(fitting: width).height
        } make: { width, _ in
            let size = diagram.size(fitting: width)
            let parent = UIView(), drawing = ChatDiagramView(diagram)
            drawing.frame = CGRect(origin: CGPoint(x: (width - size.width) / 2, y: 0), size: size)
            drawing.pageActions = { [model, note] in
                guard model.canWrite else { return [] }
                return ReviewNoteKind.actions { kind in
                    guard model.canWrite, let passage = try? MarkdownAnchor.make(file: model.file, block: block) else { return }
                    note(kind, passage)
                }
            }
            parent.addSubview(drawing)
            return parent
        }
    }

    private func fallback(_ block: MarkdownSourcedBlock) -> ReviewRow {
        let file = model.file
        let canWrite = { model.canWrite }
        let note = note
        if case let .code(text, _) = block.block {
            return ReviewRow { _, category in
                ReviewCodeBlock.contentSize(text, category: category).height + 16
            } make: { width, category in
                let parent = ReviewBlockMenuView(writable: canWrite,
                    anchor: { try? MarkdownAnchor.make(file: file, block: block) }, note: note)
                let code = ReviewCodeBlock(text, category: category)
                code.frame.size = code.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
                parent.addSubview(code)
                return parent
            }
        }
        func drawings(_ width: CGFloat, _ category: UIContentSizeCategory) -> [RoomRowDrawing] {
            RoomMarkdownDrawing.blocks([block.block], measuring: [], mentions: .init(), width: width,
                                       category: category, style: .page(AttachmentReaderProse.body))
        }
        return ReviewRow { width, category in
            drawings(width, category).reduce(0) { $0 + $1.height }
        } make: { width, category in
            let parent = ReviewBlockMenuView(writable: canWrite, anchor: { try? MarkdownAnchor.make(file: file, block: block) }, note: note)
            var y: CGFloat = 0
            for drawing in drawings(width, category) {
                parent.addSubview(RoomRowView.make(drawing.at(0, y), traits: UITraitCollection(preferredContentSizeCategory: category), perform: { _ in }))
                y += drawing.height
            }
            return parent
        }
    }

    /// How far down `content` the middle of the line is on which `mark`'s
    /// passage begins. A passage in a table, a quote or a diagram, which have
    /// no selectable lines, counts as beginning on the first.
    private func firstLine(of mark: ReviewMark, in content: UIView, block: MarkdownSourcedBlock, isDrawn: Bool,
                           category: UIContentSizeCategory) -> CGFloat {
        guard !isDrawn, let passage = mark.byteRange else { return ReviewNoteMargin.top }
        if case .code = block.block {
            // The line that opens the fence isn't drawn.
            let start = block.span.byteRange.lowerBound
            let before = model.file.utf8.dropFirst(start).prefix(passage.lowerBound - start)
            let line = max(0, before.count { $0 == UInt8(ascii: "\n") } - 1)
            return ReviewCodeBlock.middle(ofLine: line, category: category)
        }
        for text in Self.texts(in: content) {
            guard let start = text.map?.renderedRange(overlapping: passage)?.lowerBound, let middle = text.middle(ofLineAt: start) else { continue }
            return text.convert(CGPoint(x: 0, y: middle), to: content.superview).y
        }
        return ReviewNoteMargin.top
    }

    private static func texts(in view: UIView) -> [ReviewableTextView] {
        if let text = view as? ReviewableTextView { return [text] }
        return view.subviews.flatMap(texts)
    }

    private func dots(_ marks: [ReviewMark], on row: ReviewRow, in block: MarkdownSourcedBlock, isDrawn: Bool = false) -> ReviewRow {
        let open = openMark
        return ReviewRow(measure: row.measure) { width, category in
            let parent = ReviewNoteMargin()
            let content = row.make(width - 2 * Self.margin, category)
            if content.frame == .zero { content.frame.size = CGSize(width: width - 2 * Self.margin, height: row.measure(width - 2 * Self.margin, category)) }
            content.frame.origin.x += Self.margin
            parent.addSubview(content)
            let lines = marks.map { firstLine(of: $0, in: content, block: block, isDrawn: isDrawn, category: category) }
            var order: [UIView] = []
            for (mark, y) in zip(marks, ReviewNoteMargin.places(beside: lines)) {
                let dot = ReviewNoteDot(mark: mark, size: ReviewNoteMargin.side) { open(mark) }
                dot.frame.origin = CGPoint(x: 2, y: y)
                parent.addSubview(dot)
                order.append(dot)
            }
            parent.accessibilityElements = order + [content]
            return parent
        }.measuringWithMargins(Self.margin)
    }
}

/// Keeps all the lines of a code block selectable in the same horizontal reader.
final class ReviewCodeBlock: UIView {
    private let scroll = UIScrollView()
    private let passage: ReviewSelectionTextView
    private let size: CGSize

    init(_ code: String, category: UIContentSizeCategory) {
        size = Self.contentSize(code, category: category)
        passage = ReviewSelectionTextView(text: Self.attributed(code, category: category))
        super.init(frame: .zero)
        backgroundColor = UIColor.secondaryLabel.withAlphaComponent(0.12)
        layer.cornerRadius = 6
        layer.cornerCurve = .continuous
        scroll.showsHorizontalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        addSubview(scroll)
        scroll.addSubview(passage)
        passage.accessibilityCopyBounds = CGRect(origin: .zero, size: size)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    nonisolated static func contentSize(_ code: String, category: UIContentSizeCategory) -> CGSize {
        let size = attributed(code, category: category).boundingRect(
            with: CGSize(width: 100_000, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).size
        return CGSize(width: ceil(size.width * 3) / 3, height: ceil(size.height * 3) / 3)
    }

    nonisolated private static func font(_ category: UIContentSizeCategory) -> UIFont {
        PaperText.font(.footnote, category: category, design: .monospaced)
    }

    nonisolated private static let lineSpacing: CGFloat = 2

    /// How far below the block's top the middle of its line `line` is, counted
    /// from 0. Code never wraps, so its lines are all one height apart.
    static func middle(ofLine line: Int, category: UIContentSizeCategory) -> CGFloat {
        let height = font(category).lineHeight
        return 8 + CGFloat(line) * (height + lineSpacing) + height / 2
    }

    nonisolated private static func attributed(_ code: String, category: UIContentSizeCategory) -> NSAttributedString {
        let font = font(category)
        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineSpacing
        return NSAttributedString(string: code, attributes: [.font: font, .foregroundColor: PaperPalette.ink, .paragraphStyle: style])
    }

    override func sizeThatFits(_ offer: CGSize) -> CGSize {
        CGSize(width: min(offer.width, size.width + 16), height: size.height + 16)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        scroll.setFrameKeepingBounce(bounds.insetBy(dx: 8, dy: 8))
        scroll.contentSize = size
        passage.frame = CGRect(origin: .zero, size: size)
    }
}

private extension ReviewRow {
    func measuringWithMargins(_ margin: CGFloat) -> Self {
        Self(measure: { measure(max(1, $0 - 2 * margin), $1) }, make: make)
    }
}

extension ReviewNoteKind {
    /// The kinds a reader writes. Findings are written by agents.
    static let written: [ReviewNoteKind] = [.comment, .question, .change]

    /// A menu's entries for writing a note of each kind.
    @MainActor static func actions(_ write: @escaping (ReviewNoteKind) -> Void) -> [UIAction] {
        written.map { kind in UIAction(title: kind.title, image: UIImage(systemName: kind.symbol)) { _ in write(kind) } }
    }

    var symbol: String {
        switch self {
        case .comment: "text.bubble"
        case .question: "questionmark.bubble"
        case .change: "pencil.line"
        case .finding: "exclamationmark.bubble"
        }
    }
}

/// One selectable, rendered passage; the map converts UIKit's UTF-16 selection back to source bytes.
final class ReviewableTextView: ReviewSelectionTextView {
    /// Where the drawn characters are in the file.
    var map: MarkdownCharacterMap?

    enum Style: Equatable, Sendable {
        case body
        case heading(Int)

        var font: UIFont {
            switch self {
            case .body: PaperText.font(17)
            case let .heading(level): PaperText.font(level <= 2 ? 21 : 19, weight: .semibold)
            }
        }
    }

    nonisolated private static func plain(_ string: String, style: Style) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 2
        return NSAttributedString(string: string, attributes: [
            .font: style.font, .foregroundColor: PaperPalette.ink, .paragraphStyle: paragraph,
        ])
    }

    nonisolated static func measure(_ source: MarkdownSourceText, style: Style, width: CGFloat) -> CGFloat {
        let plain = source.text.rangeOfCharacter(from: CharacterSet(charactersIn: "*_`[~\\<&!")) == nil
        let text = plain ? Self.plain(source.text, style: style) : drawn(source, style: style, noted: []).text
        return max(1, ceil(text.boundingRect(with: CGSize(width: max(1, width), height: .greatestFiniteMagnitude),
                                     options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).height))
    }

    nonisolated static func drawn(
        _ source: MarkdownSourceText, style: Style, noted: [Range<Int>]
    ) -> (text: NSAttributedString, map: MarkdownCharacterMap?) {
        guard let map = try? MarkdownCharacterMap(source) else {
            return (NSAttributedString(string: source.text, attributes: [.font: style.font, .foregroundColor: PaperPalette.ink]), nil)
        }
        let text = NSMutableAttributedString(
            attributedString: MarkdownAttributedText.drawn(map.rendered, font: style.font, lineSpacing: 2))
        let whole = NSRange(location: 0, length: text.length)
        text.enumerateAttribute(.foregroundColor, in: whole) { value, range, _ in
            if (value as? UIColor) == UIColor.label {
                text.addAttribute(.foregroundColor, value: PaperPalette.ink, range: range)
            }
        }
        for byteRange in noted {
            guard let span = map.renderedRange(overlapping: byteRange) else { continue }
            let range = NSRange(location: span.lowerBound, length: span.count)
            guard NSMaxRange(range) <= text.length else { continue }
            text.addAttributes(noteHighlight, range: range)
        }
        return (text, map)
    }

    static func anchor(
        selection: NSRange, map: MarkdownCharacterMap?, source: MarkdownSourceText, file: String,
        wholeBlock: () -> MarkdownAnchor?
    ) -> MarkdownAnchor? {
        guard map != nil, selection.length > 0 else { return wholeBlock() }
        return (try? MarkdownAnchor.make(
            file: file, renderedRange: selection.location..<NSMaxRange(selection), in: source))
            ?? wholeBlock()
    }
}

/// Code, tables and rules have no selectable source map; their context menu uses the whole block.
private final class ReviewBlockMenuView: UIView, UIContextMenuInteractionDelegate {
    private let writable: () -> Bool
    private let anchor: () -> MarkdownAnchor?
    private let note: (ReviewNoteKind, MarkdownAnchor) -> Void

    init(writable: @escaping () -> Bool, anchor: @escaping () -> MarkdownAnchor?,
         note: @escaping (ReviewNoteKind, MarkdownAnchor) -> Void) {
        self.writable = writable
        self.anchor = anchor
        self.note = note
        super.init(frame: .zero)
        addInteraction(UIContextMenuInteraction(delegate: self))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard writable() else { return nil }
        return UIContextMenuConfiguration(actionProvider: { [weak self] _ in
            UIMenu(children: ReviewNoteKind.actions { kind in
                guard let self, self.writable(), let passage = self.anchor() else { return }
                self.note(kind, passage)
            })
        })
    }
}
