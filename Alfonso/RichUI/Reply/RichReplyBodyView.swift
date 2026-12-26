import UIKit

/// Lays out a prepared reply's segments: prose sections through the
/// Markdown path and component blocks through their component views, each
/// at its prepared size (a prose section's measured height, or the box the
/// rich UI language library measured for a component), separated by the
/// reply's block gap. The
/// single function both the height and the drawing use, so the laid-out
/// row cannot disagree with what was promised before insertion.
enum RichReplyLayout {
    static func frames(
        segments: [RichReplySegment], width: CGFloat
    ) -> (frames: [CGRect], height: CGFloat) {
        var frames: [CGRect] = []
        var y: CGFloat = 0
        for segment in segments {
            let size: CGSize
            switch segment {
            case let .prose(section):
                size = CGSize(width: width, height: section.height)
            case let .markdown(_, height):
                size = CGSize(width: width, height: height)
            case let .block(block):
                size = block.box.size
            }
            frames.append(CGRect(origin: CGPoint(x: 0, y: y), size: size))
            y += size.height + ReplySpacing.block
        }
        let height = segments.isEmpty ? 0 : ceil(y - ReplySpacing.block)
        return (frames, height)
    }
}

/// A prose section's subviews at their prepared frames. Text views draw
/// the exact strings they were measured from; code, tables and rules use
/// the same views today's rows use.
@MainActor
final class RichProseView: UIView {
    private var section: RichProseSection
    private var width: CGFloat
    private let maxLines: Int?
    private let itemAction: ((String, UIView) -> (() -> Void)?)?
    private var textViews: [(view: SelectableMarkdownTextView, text: RichProseSection.RichProseText)] = []

    /// The conversation's link checks, handed to each prose view so files
    /// and artifacts open through the conversation's client.
    var linkScope: ChatLinkScope? {
        didSet {
            guard linkScope !== oldValue else { return }
            for (view, _) in textViews { view.linkScope = linkScope }
        }
    }

    init(section: RichProseSection, width: CGFloat, maxLines: Int? = nil,
         itemAction: ((String, UIView) -> (() -> Void)?)? = nil) {
        self.section = section
        self.width = width
        self.maxLines = maxLines
        self.itemAction = itemAction
        super.init(frame: .zero)
        isOpaque = false
        build()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: RichProseView, _) in
            view.restring()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    /// Construct the next text view while a component or the screen is being
    /// prepared, rather than paying UIKit's first-layout cost on a word tick.
    static func editor(width: CGFloat) -> RichProseView {
        let string = MarkdownAttributedText.inline(" ", font: .systemFont(ofSize: RichProseBuilder.pointSize),
                                                   lineSpacing: RichProseBuilder.lineSpacing)
        let height = ceil(RichProseScratch.measure(string, width: width))
        let text = RichProseSection.RichProseText(blocks: [], attachments: [], tones: [], string: string, height: height)
        let view = RichProseView(section: .init(parts: [.text(text)], height: height), width: width)
        view.frame = CGRect(x: 0, y: 0, width: width, height: height)
        view.layoutIfNeeded()
        _ = view.textViews.first?.view.sizeThatFits(CGSize(width: width, height: CGFloat.greatestFiniteMagnitude))
        return view
    }

    func updateText(_ section: RichProseSection, width: CGFloat) -> Bool {
        guard section.parts.count == subviews.count, textViews.count == section.parts.count else { return false }
        var texts: [RichProseSection.RichProseText] = []
        for part in section.parts {
            guard case let .text(text) = part else { return false }
            texts.append(text)
        }
        self.section = section
        self.width = width
        var y: CGFloat = 0
        for (index, text) in texts.enumerated() {
            let view = textViews[index].view
            view.setLinkedText(text.string, retention: .transient)
            view.copyTextOverride = text.copyPlainText
            view.frame = CGRect(x: 0, y: y, width: width, height: text.height)
            textViews[index].text = text
            y += text.height + RichProseBuilder.blockSpacing
        }
        return true
    }

    private func build() {
        var y: CGFloat = 0
        let typography = section.typography
        for part in section.parts {
            let partHeight = RichProseBuilder.height(of: part, width: width, typography: typography)
            switch part {
            case let .text(text):
                let view = SelectableMarkdownTextView()
                view.toolItemAction = itemAction
                view.isSelectable = true
                if let maxLines {
                    view.textContainer.maximumNumberOfLines = maxLines
                    view.textContainer.lineBreakMode = .byTruncatingTail
                }
                view.linkScope = linkScope
                view.setLinkedText(text.string)
                view.copyTextOverride = text.copyPlainText
                view.frame = CGRect(x: 0, y: y, width: width, height: partHeight)
                addSubview(view)
                textViews.append((view, text))
            case let .mermaid(drawing):
                let view = ChatDiagramView(drawing)
                let diagramWidth = drawing.size(fitting: width).width
                view.frame = CGRect(x: (width - diagramWidth) / 2, y: y, width: diagramWidth, height: partHeight)
                addSubview(view)
            case let .code(code, language):
                let view = AgentCodeBlockScrollView(
                    code: code, language: language, pointSize: typography.bodyPointSize,
                    lineSpacing: RichProseBuilder.lineSpacing)
                view.frame = CGRect(x: 0, y: y, width: width, height: partHeight)
                addSubview(view)
            case let .table(header, rows):
                let view = AgentTableBlockScrollView(
                    header: header, rows: rows,
                    alignments: [MarkdownTableAlignment](
                        repeating: .unspecified,
                        count: max(header.count, rows.map(\.count).max() ?? 0)),
                    pointSize: typography.bodyPointSize,
                    lineSpacing: RichProseBuilder.lineSpacing)
                view.frame = CGRect(x: 0, y: y, width: width, height: partHeight)
                addSubview(view)
            case .rule:
                let view = AgentRuleView()
                view.frame = CGRect(x: 0, y: y, width: width, height: partHeight)
                addSubview(view)
            }
            y += partHeight + RichProseBuilder.blockSpacing
        }
    }

    /// Draws every text part's string again for a new appearance. Chip
    /// images are baked pixels, so they must be drawn anew for the new
    /// traits; the boxes — and therefore the heights — do not change.
    private func restring() {
        traitCollection.performAsCurrent {
            for (view, text) in textViews {
                guard let string = RichProseBuilder.restring(text) else { continue }
                view.setLinkedText(string)
            }
        }
    }

    func refreshInlineImages() { restring() }

    func refreshItemLinks() { textViews.forEach { $0.view.restyleLinks() } }
}

/// A rich row whose laid-out content disagrees with its committed body
/// height. In production a trip is an assertionFailure; tests set `onTrip`
/// to record trips instead of crashing, since a firing tripwire would
/// otherwise take the test host down with it.
enum RichReplyTripwire {
    /// Records trips in tests; nil in production, where a trip is an
    /// assertionFailure. Test-only unsynchronized access: every read and
    /// write happens on the main actor.
    nonisolated(unsafe) static var onTrip: ((String) -> Void)?

    static func trip(_ details: String) {
        if let onTrip {
            onTrip(details)
        } else {
            assertionFailure(details)
        }
    }
}

/// A prepared reply's body: its segments at their prepared frames. The
/// owner gives it the prepared size as its frame; a laid-out height that
/// differs from the committed one is a defect the debug tripwire names.
@MainActor
final class RichReplyBodyView: UIView {
    private var prepared: RichReplyPrepared
    private let contentWidth: CGFloat
    private var proseEditor: RichProseView?
    var onQuote: ((String) -> Void)? {
        didSet { configureQuotes(in: self) }
    }

    private func configureQuotes(in root: UIView) {
        if let text = root as? SelectableMarkdownTextView { text.onQuote = onQuote }
        for child in root.subviews { configureQuotes(in: child) }
    }

    var linkScope: ChatLinkScope? {
        didSet {
            guard linkScope !== oldValue else { return }
            for case let prose as RichProseView in subviews { prose.linkScope = linkScope }
            for case let markdown as AgentTurnBodyView in subviews { markdown.linkScope = linkScope }
        }
    }

    init(prepared: RichReplyPrepared, width: CGFloat, reusing previous: RichReplyBodyView? = nil,
         prepareProse: Bool = false) {
        self.prepared = prepared
        self.contentWidth = width
        super.init(frame: .zero)
        isOpaque = false
        backgroundColor = .clear
        build(reusing: previous)
        let endsWithBlock: Bool
        if case .block = prepared.segments.last { endsWithBlock = true } else { endsWithBlock = false }
        if prepareProse, prepared.segments.isEmpty || endsWithBlock {
            self.proseEditor = RichProseView.editor(width: width)
            self.proseEditor?.isHidden = true
            if let editor = self.proseEditor { addSubview(editor) }
        }
        // An exported Markdown reply uses the ordinary body's own accessible
        // text, links and controls, rather than flattening them into a label.
        if case .markdown = prepared.segments.first { return }
        // VoiceOver reads the prepared row as one text: the reply's words
        // with each component in its text form, the same words the
        // Markdown row it replaces would have read. The parts below stay
        // silent so nothing reads twice; the code scroller's copy button
        // goes quiet with them, which the plain label cannot offer.
        isAccessibilityElement = true
        accessibilityLabel = Self.accessibilityText(for: prepared)
        if prepared.diagrams != nil {
            let drawings = subviews.compactMap { $0 as? RichProseView }.flatMap { prose in
                prose.subviews.compactMap { $0 as? ChatDiagramView }
            }
            if !drawings.isEmpty { accessibilityHint = ChatDiagramView.openViewerHint }
            accessibilityCustomActions = drawings.enumerated().flatMap { index, view in
                let number = drawings.count > 1 ? index + 1 : nil
                return [view.openAction(number: number), view.copyAction(number: number)]
            }
        }
        silence(subviews)
    }

    /// Reads the parts in order, with inline chips as their text forms.
    private static func accessibilityText(for prepared: RichReplyPrepared) -> String {
        if let plain = prepared.plainText { return plain }
        return prepared.segments.map { segment -> String in
            switch segment {
            case let .prose(section):
                return section.parts.map(prosePartText).joined(separator: "\n")
            case .markdown:
                return ""
            case let .block(block):
                return block.component.textForm(body: block.proseText)
            }
        }
        .filter { !$0.isEmpty }
        .joined(separator: "\n")
    }

    private static func prosePartText(_ part: RichProseSection.Part) -> String {
        switch part {
        case let .text(text):
            var output = text.string.string
            for attachment in text.attachments {
                guard let component = RichComponent(
                    node: attachment.node, citationIndex: attachment.citationIndex),
                    let range = output.range(of: "\u{FFFC}")
                else { continue }
                output.replaceSubrange(range, with: component.textForm())
            }
            return output
        case let .mermaid(drawing):
            return drawing.label
        case let .code(code, _):
            return code
        case let .table(header, rows):
            return ([header] + rows).map { $0.joined(separator: " ") }.joined(separator: "\n")
        case .rule:
            return ""
        }
    }

    /// Keeps the body's descendants out of the accessibility tree, so the
    /// body's own label is the row's one stop.
    private func silence(_ views: [UIView]) {
        for view in views {
            view.isAccessibilityElement = false
            silence(view.subviews)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    /// Keep the prepared prefix and its component views. Only the trailing
    /// prose view receives a new measured string on a word-clock tick.
    func applyProse(_ next: RichReplyPrepared) -> Bool {
        guard let index = next.liveProseIndex, prepared.entryID == next.entryID,
              prepared.width == next.width, index <= subviews.count,
              prepared.segments.count <= index + 1, next.segments.count <= index + 1,
              prepared.segmentKeys.prefix(index) == next.segmentKeys.prefix(index) else { return false }
        let oldHeight = prepared.height
        if next.segments.indices.contains(index), case let .prose(section) = next.segments[index] {
            if let view = subviews.indices.contains(index) ? subviews[index] as? RichProseView : nil,
               view.updateText(section, width: contentWidth) {
                // The text view and all earlier component views stay in place.
            } else {
                if subviews.indices.contains(index) { subviews[index].removeFromSuperview() }
                let view: RichProseView
                if let editor = proseEditor, editor.updateText(section, width: contentWidth) {
                    view = editor
                    proseEditor = nil
                } else { view = RichProseView(section: section, width: contentWidth) }
                view.linkScope = linkScope
                addSubview(view)
                silence([view])
            }
            let frames = RichReplyLayout.frames(segments: next.segments, width: contentWidth).frames
            subviews[index].frame = frames[index]
            subviews[index].isHidden = false
            if subviews[index] === proseEditor { proseEditor = nil }
        } else if subviews.indices.contains(index) {
            if subviews[index] !== proseEditor { subviews[index].removeFromSuperview() }
        }
        prepared = next
        configureQuotes(in: self)
        accessibilityLabel = Self.accessibilityText(for: next)
        if oldHeight != next.height, !translatesAutoresizingMaskIntoConstraints { invalidateIntrinsicContentSize() }
        return true
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: contentWidth, height: prepared.height)
    }

    /// The height the segments occupy, rounded up from their bottom edge.
    /// Frames include the reply's block gaps and are set from the entry's
    /// preparation in `build()`, so this answers the drawn content's own
    /// height whatever bounds the row is passing through — a reused cell
    /// lays the body out inside the previous entry's row before the cell
    /// resizes, and that passing state must never read as a defect.
    var laidOutContentHeight: CGFloat {
        ceil(renderedSegmentViews.map(\.frame.maxY).max() ?? 0)
    }

    /// Hidden editors are prepared UI, not drawn reply segments.
    var renderedSegmentViews: [UIView] { Array(subviews.prefix(prepared.segments.count)) }

    func proseTextView(segment: Int, part: Int, width: CGFloat) -> SelectableMarkdownTextView? {
        guard width == contentWidth, subviews.indices.contains(segment),
              let prose = subviews[segment] as? RichProseView, prose.subviews.indices.contains(part) else { return nil }
        return prose.subviews[part] as? SelectableMarkdownTextView
    }

    /// The height the transcript committed for this body.
    var committedBodyHeight: CGFloat { prepared.height }

    private func build(reusing previous: RichReplyBodyView?) {
        let (frames, _) = RichReplyLayout.frames(
            segments: prepared.segments, width: contentWidth)
        let oldViews = previous?.renderedSegmentViews ?? []
        for (index, pair) in zip(prepared.segments, frames).enumerated() {
            let (segment, frame) = pair
            // Completed segments keep their measured views as the tail grows.
            // Evaluated properties are part of the key, not just layout inputs.
            if let previous, previous.contentWidth == contentWidth,
               previous.prepared.diagrams === prepared.diagrams,
               previous.prepared.segmentKeys.indices.contains(index),
               prepared.segmentKeys.indices.contains(index), oldViews.indices.contains(index),
               previous.prepared.segmentKeys[index] == prepared.segmentKeys[index],
               oldViews[index].frame.size == frame.size {
                let view = oldViews[index]
                view.frame = frame
                addSubview(view)
                continue
            }
            switch segment {
            case let .prose(section):
                let view: RichProseView
                if prepared.liveProseIndex == index, let editor = proseEditor,
                   editor.updateText(section, width: contentWidth) {
                    view = editor
                    proseEditor = nil
                } else { view = RichProseView(section: section, width: contentWidth) }
                view.linkScope = linkScope
                view.frame = frame
                addSubview(view)
            case let .markdown(text, _):
                let view = AgentTurnBodyView(frame: frame)
                view.linkScope = linkScope
                view.render(text: text, diagrams: prepared.diagrams)
                addSubview(view)
            case let .block(block):
                let view: RichComponentView
                if case .callout = block.component, let prose = block.prose {
                    let proseView = RichProseView(
                        section: prose, width: RichCalloutView.contentWidth(frame.width))
                    proseView.linkScope = linkScope
                    view = RichComponentViews.make(
                        block.component, box: block.box.size, state: block.box.state,
                        network: block.network, prose: proseView, proseText: block.proseText)
                } else {
                    view = RichComponentViews.make(
                        block.component, box: block.box.size, state: block.box.state,
                        network: block.network)
                }
                view.frame = frame
                addSubview(view)
            }
        }
    }
}
