import UIKit

/// File excerpts, search hits and stream fragments share one horizontal
/// scroller per group. No view or layout constraint per source line.
struct ToolPageSource: Equatable, Sendable {
    struct Line {
        let text: String
        var number: Int?
        var marks: [NSRange] = []
    }

    let text: String
    let marks: [NSRange]
    let numbers: [NSRange]
    let height: CGFloat
    let error: Bool

    init(_ lines: [Line], gaps: Bool = false, error: Bool = false) {
        self.error = error
        let gutter = lines.compactMap(\.number).map { String($0).count }.max() ?? 0
        var text = "", marks: [NSRange] = [], numbers: [NSRange] = []
        var count = 0, offset = 0, previous: Int?
        for line in lines {
            if count > 0 { text += "\n"; offset += 1 }
            if gaps, let previous, let number = line.number, previous == Int.max || number != previous + 1 {
                text += "⋮\n"; offset += 2; count += 1
            }
            previous = line.number
            if gutter > 0 {
                let number = line.number.map(String.init) ?? ""
                numbers.append(NSRange(location: offset, length: gutter))
                text += String(repeating: " ", count: gutter - number.count) + number + "  "
                offset += gutter + 2
            }
            marks += line.marks.map { NSRange(location: $0.location + offset, length: $0.length) }
            text += line.text
            offset += line.text.utf16.count
            count += 1
        }
        self.text = text
        self.numbers = numbers
        self.marks = marks
        height = CGFloat(count) * RichLayout.lineHeight(.mono) + 2 * RichLayout.codePad
    }

    static func lines(_ text: String, start: Int? = nil) -> [Line] {
        guard !text.isEmpty else { return [] }
        var slices = text.utf8.split(separator: 10, omittingEmptySubsequences: false)
        let terminated = text.utf8.last == 10
        if terminated { slices.removeLast() }
        return slices.enumerated().map { index, slice in
            let crlf = (terminated || index + 1 < slices.count) && slice.last == 13
            let number = start.flatMap { $0 <= Int.max - index ? $0 + index : nil }
            return Line(text: String(decoding: crlf ? slice.dropLast() : slice, as: UTF8.self), number: number)
        }
    }

    static func hit(_ fields: RichJSON) -> Line? {
        guard let text = fields["text"]?.string else { return nil }
        let spans = fields["how"]?.string == "meaning" ? [] : fields["spans"]?.array ?? []
        let marks = spans.compactMap { span -> NSRange? in
            guard let item = span["record"], let start = item.integer("start"), let end = item.integer("end"),
                  start >= 0, end > start else { return nil }
            return ReviewableSourceView.textRange(bytes: start..<end, file: text)
        }
        return Line(text: text, number: fields.integer("n"), marks: marks)
    }
}

private extension RichJSON {
    func integer(_ key: String) -> Int? {
        ToolRowLeafView.scalar(self[key]).flatMap(Int.init)
    }
}

extension ToolPageBlock.Plan {
    private static func lineCount(_ count: Int) -> String {
        String(localized: .RichUI.stepLines(count: String(count), amount: count))
    }

    private mutating func source(_ lines: [ToolPageSource.Line], gaps: Bool = false, error: Bool = false) {
        guard !lines.isEmpty else { return }
        let body = ToolPageSource(lines, gaps: gaps, error: error)
        place(.source(body), top: next, width: width, height: body.height)
    }

    mutating func file(_ props: RichJSON, sparse: Bool) {
        line(props["path"]?.string, style: .monoFootnote, color: RichPalette.inkSoft)
        if sparse {
            let entries = props["lines"]?.array ?? []
            source(entries.compactMap { $0["record"].flatMap(ToolPageSource.hit) }, gaps: true)
            return
        }
        let lines = ToolPageSource.lines(props["text"]?.string ?? "", start: props.integer("start"))
        if let first = lines.first?.number, let last = lines.last?.number {
            let range: LocalizedStringResource = switch (first == last, props.integer("total")) {
            case (true, nil): .RichUI.stepReadLine(line: String(first))
            case (true, let total?): .RichUI.fileLineOf(line: String(first), total: String(total))
            case (false, nil): .RichUI.stepReadLines(first: String(first), last: String(last))
            case (false, let total?): .RichUI.fileLinesOf(first: String(first), last: String(last), total: String(total))
            }
            line(String(localized: range), style: .subheadline)
        } else if lines.isEmpty {
            line(String(localized: .RichUI.cardNoLines), style: .subheadline, color: RichPalette.inkSoft)
        }
        source(lines)
    }

    mutating func matches(_ props: RichJSON) {
        for group in props["groups"]?.array ?? [] {
            guard let fields = group["record"], let title = fields["title"]?.string else { continue }
            let top = next
            line(title, style: .headline)
            line(fields["subtitle"]?.string, top: y + RichLayout.gapXS, style: .footnote, color: RichPalette.inkSoft)
            if let id = fields["open"]?.string {
                place(.disclosure(id: id, label: [title, fields["subtitle"]?.string].compactMap { $0 }.joined(separator: ", ")),
                      top: top, width: width, height: max(44, y - top))
            }
            source((fields["lines"]?.array ?? []).compactMap { $0["record"].flatMap(ToolPageSource.hit) })
        }
        if let shown = props.integer("shown"), let total = props.integer("total") {
            line(String(localized: .RichUI.cardShowing(shown: String(shown), total: String(total))), style: .footnote, color: RichPalette.inkSoft)
        }
    }

    mutating func output(_ props: RichJSON) {
        let streams = (props["streams"]?.array ?? []).compactMap { $0["record"] }
        guard !streams.isEmpty else {
            line(String(localized: .RichUI.cardNoOutput), style: .subheadline, color: RichPalette.inkSoft)
            return
        }
        var caption = [String(localized: .RichUI.stepOutput)]
        if let count = props.integer("lines") { caption.append(Self.lineCount(count)) }
        if let code = props.integer("exitCode") { caption.append(String(localized: .RichUI.shellsExit(code: String(code)))) }
        else if props["running"] == .bool(true) { caption.append(String(localized: .RichUI.stepRunning)) }
        let tag = caption.joined(separator: " · ")
        let top = next
        let headingHeight = metrics.t(tag, style: .subheadline, width: max(1, width - 48), maxLines: nil)
        line(tag, top: top + max(0, (44 - headingHeight) / 2), space: width - 48, style: .subheadline)
        y = max(y, top + 44)
        var copy = ""
        func separate() { if !copy.isEmpty && !copy.hasSuffix("\n") { copy += "\n" } }
        for stream in streams {
            let error = stream["name"]?.string == "err"
            let start = stream["start"]?.string ?? ""
            if error {
                let title = String(localized: .RichUI.cardErrorOutput)
                line(title, style: .subheadline, color: RichPalette.brick)
                separate(); copy += "\(title)\n"
            }
            source(ToolPageSource.lines(start), error: error)
            copy += start
            guard let end = stream["end"]?.string else { continue }
            let lines = stream.integer("omittedLines").map(Self.lineCount)
            let bytes = stream.integer("omittedBytes").map {
                String(localized: .RichUI.sizeBytes(count: String($0), amount: $0))
            }
            let count = [lines, bytes].compactMap { $0 }.joined(separator: " · ")
            let gap = count.isEmpty ? String(localized: .RichUI.cardOutputOmitted) : String(localized: .RichUI.cardOmitted(count: count))
            line(gap, style: .footnote, color: RichPalette.inkSoft, alignment: .center)
            source(ToolPageSource.lines(end), error: error)
            separate(); copy += "[… \(gap) …]\n" + end
        }
        place(.copy(copy, label: String(localized: .RichUI.copyOutput)), x: max(0, width - 44), top: top, width: min(width, 44), height: 44)
    }
}

@MainActor
final class ToolPageSourceView: ToolSourceScroller {
    init(size: CGSize, source: ToolPageSource, insideCodeBlock: Bool = false) {
        super.init(frame: CGRect(origin: .zero, size: size))
        contentInsetAdjustmentBehavior = .never
        showsVerticalScrollIndicator = false
        isDirectionalLockEnabled = true
        if !insideCodeBlock {
            backgroundColor = source.error ? RichTone.danger.wash : RichPalette.bubble
            layer.cornerRadius = AgentCodeBlockScrollView.cornerRadius
        }
        let pitch = RichLayout.lineHeight(.mono)
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = pitch
        paragraph.maximumLineHeight = pitch
        paragraph.lineBreakMode = .byClipping
        let string = NSMutableAttributedString(string: source.text, attributes: [
            .font: RichTextStyleTable.font(for: insideCodeBlock ? .mono : .monoFootnote),
            .foregroundColor: RichPalette.ink, .paragraphStyle: paragraph,
        ])
        for gutter in source.numbers { string.addAttribute(.foregroundColor, value: RichPalette.inkSoft, range: gutter) }
        for mark in source.marks { string.addAttribute(.backgroundColor, value: AgentPagePalette.UIColors.amberWash, range: mark) }
        let pad = RichLayout.codePad
        let vertical = insideCodeBlock ? 0 : pad
        let height = max(0, size.height - 2 * vertical)
        if height > 32 * pitch || (string.length > ToolSourceWindow.chunkLength &&
            source.text.split(separator: "\n").contains { $0.utf16.count > ToolSourceWindow.chunkLength }) {
            let run = sourceWindow(string, height: height)
            run.frame.origin = CGPoint(x: pad, y: vertical)
            addSubview(run)
            contentSize = CGSize(width: max(size.width, run.frame.maxX + pad), height: size.height)
            return
        }
        let label = UILabel()
        label.numberOfLines = 0
        label.attributedText = string
        label.lineBreakMode = .byClipping
        let natural = label.sizeThatFits(CGSize(width: RichTextMeasurer.unlimitedWidth, height: .greatestFiniteMagnitude))
        let w = max(size.width - 2 * pad, ceil(natural.width) + 1)
        label.frame = CGRect(x: pad, y: vertical, width: w, height: min(height, ceil(natural.height)))
        addSubview(label)
        contentSize = CGSize(width: w + 2 * pad, height: size.height)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
}

/// A tool page scrolls vertically. A source excerpt inside it scrolls horizontally.
/// Only large excerpts need a new set of labels when either viewport moves.
@MainActor
final class ToolPageScrollView: UIScrollView {
    let sources = NSHashTable<ToolSourceScroller>.weakObjects()

    override func layoutSubviews() {
        super.layoutSubviews()
        for source in sources.allObjects { source.updateVisibleText() }
    }
}

@MainActor
class ToolSourceScroller: UIScrollView {
    private var excerpts: [ToolSourceWindow] = []
    private weak var page: ToolPageScrollView?

    func sourceWindow(_ text: NSAttributedString, height: CGFloat) -> ToolSourceWindow {
        let excerpt = ToolSourceWindow(text, height: height)
        excerpts.append(excerpt)
        return excerpt
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        page?.sources.remove(self)
        page = nil
        guard window != nil, !excerpts.isEmpty else { return }
        var ancestor = superview
        while let view = ancestor {
            if let parent = view as? ToolPageScrollView {
                page = parent
                parent.sources.add(self)
                break
            }
            ancestor = view.superview
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateVisibleText()
    }

    fileprivate func updateVisibleText() {
        guard !excerpts.isEmpty else { return }
        let viewport = page.map { bounds.intersection(convert($0.bounds, from: $0)) } ?? bounds
        for excerpt in excerpts {
            excerpt.show(viewport.isNull ? .null : convert(viewport, to: excerpt))
        }
    }
}

/// A single line can fill the entire tool reply. Keep the text and mark ranges
/// intact, but never allocate a label or backing image as wide as that line.
@MainActor
final class ToolSourceWindow: UIView {
    static let chunkLength = 160
    private struct Chunk {
        let frame: CGRect
        let range: NSRange
    }
    private let source: NSAttributedString
    private var chunks: [Chunk] = []
    private var rows: [Range<Int>] = []
    private var mounted: [Int: UILabel] = [:]

    init(_ text: NSAttributedString, height: CGFloat) {
        source = text
        super.init(frame: .zero)
        let string = text.string as NSString
        let pitch = RichLayout.lineHeight(.mono)
        var start = 0, width: CGFloat = 0, y: CGFloat = 0
        while start < string.length {
            var next = 0, end = 0
            string.getLineStart(nil, end: &next, contentsEnd: &end, for: NSRange(location: start, length: 0))
            let first = chunks.count
            var x: CGFloat = 0
            while start < end {
                // A mark and an emoji can both straddle a nominal chunk edge.
                let raw = NSRange(location: start, length: min(end - start, Self.chunkLength))
                let range = string.rangeOfComposedCharacterSequences(for: raw)
                let size = text.attributedSubstring(from: range).size()
                let frame = CGRect(x: x, y: y, width: ceil(size.width) + 1, height: pitch)
                chunks.append(Chunk(frame: frame, range: range))
                x += size.width
                start = NSMaxRange(range)
            }
            rows.append(first..<chunks.count)
            width = max(width, x)
            start = next
            y += pitch
        }
        frame.size = CGSize(width: ceil(width) + 1, height: height)
        isAccessibilityElement = true
        accessibilityLabel = text.string
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    fileprivate func show(_ visible: CGRect) {
        let area = visible.isNull ? CGRect.null : visible.insetBy(dx: -128, dy: -64)
        for (index, label) in mounted where !area.intersects(chunks[index].frame) {
            label.removeFromSuperview()
            mounted[index] = nil
        }
        let region = area.intersection(bounds)
        guard !region.isEmpty else { return }
        // Jump directly to the visible lines, then to the first visible column
        // of each line. Even one line can span thousands of screens.
        let pitch = RichLayout.lineHeight(.mono)
        let first = min(rows.count, Int(region.minY / pitch))
        let last = min(rows.count, Int(ceil(region.maxY / pitch)))
        for row in rows[first..<last] {
            var lower = row.lowerBound, upper = row.upperBound
            while lower < upper {
                let middle = (lower + upper) / 2
                if chunks[middle].frame.maxX <= region.minX { lower = middle + 1 } else { upper = middle }
            }
            for index in lower..<row.upperBound {
                let chunk = chunks[index]
                if chunk.frame.minX >= region.maxX { break }
                guard mounted[index] == nil else { continue }
                let label = UILabel(frame: chunk.frame)
                label.attributedText = source.attributedSubstring(from: chunk.range)
                label.lineBreakMode = .byClipping
                label.isAccessibilityElement = false
                addSubview(label)
                mounted[index] = label
            }
        }
    }
}
