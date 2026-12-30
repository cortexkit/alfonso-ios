import UIKit

/// A page block gets its width from the catalog. Measure its contents on the
/// page preparer, and give the drawing code the very same runs and frames.
struct ToolPageBlock: Equatable, Sendable {
    enum Element: Equatable, Sendable {
        case text(RichTextSpec)
        case markdown(String)
        case mark(symbol: String, tone: RichTone)
        /// `name` stands there for a Fonso that this phone doesn't know.
        case agent(String, name: String? = nil)
        case disclosure(id: String, label: String)
        case fileButton(ToolPageFile, label: String, pill: CGRect)
        case showAll(path: String, expanded: Bool)
        case source(ToolPageSource)
        case diff(ToolDiff)
        /// The words a button copies, and what VoiceOver calls the button.
        case copy(String, label: String)
        case card
        case open(id: String, label: String)
        case picture(ToolResultFile)
    }

    struct Placement: Equatable, Sendable {
        let element: Element
        let frame: CGRect
    }

    let elements: [Placement]
    let height: CGFloat

    enum Kind: String, Sendable {
        case facts = "Facts", state = "State", hint = "Hint", rows = "Rows", parties = "Parties", fold = "Fold"
        case output = "Output", fileLines = "FileLines", sparseLines = "SparseLines", matches = "Matches"
        case fileChanges = "FileChanges", picture = "Picture"
    }

    static func openTargetList(_ node: RichJSON) -> String? {
        switch node["c"]?.string {
        case "Rows": "rows"
        case "Matches": "groups"
        default: nil
        }
    }

    /// Omit a value that repeats the title, not a matching label. Keep the
    /// fact when its detail adds information the title doesn't show.
    static func visibleFacts(_ node: RichJSON, title: String?) -> [Fact] {
        (node["k"]?.array ?? []).compactMap { Fact($0, title: title) }
    }

    struct Fact {
        let label: String
        let text: String
        let detail: String

        init(label: String, text: String, detail: String) {
            self.label = label
            self.text = text
            self.detail = detail
        }

        init?(_ child: RichJSON, title: String?) {
            guard child["c"]?.string == "Fact", let fields = child["p"],
                  let label = fields["label"]?.string, !label.isEmpty,
                  let text = try? FactFormatting.pageText(fields, title: title) else { return nil }
            self.label = label
            self.text = text
            detail = fields["detail"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
    }

    static func measure(_ kind: Kind, node: RichJSON, path: String, width: CGFloat, page: ToolPageLayout) -> Self {
        var plan = Plan(width: width)
        let props = node["p"]
        switch kind {
        case .fileChanges:
            plan.files(props?["files"]?.array ?? [])
        case .picture:
            // A template's media id alone is not evidence that the call returned an image.
            if let id = props?["media"]?.string, let file = page.resultFiles.first(where: { $0.id == id }),
               file.mime.hasPrefix("image/"), page.resultFiles.allSatisfy({ $0.id != id || $0 == file }) {
                let height: CGFloat
                if let w = file.width, let h = file.height {
                    height = min(320, max(80, ceil(width * CGFloat(h) / CGFloat(w))))
                } else { height = 180 }
                plan.place(.picture(file), top: 0, width: width, height: height)
                var facts = [String(file.mime.dropFirst(6)).uppercased()]
                if let w = file.width, let h = file.height { facts.append("\(w) × \(h)") }
                if let bytes = file.bytes { facts.append(AgentTranscriptDecoder.byteLabel(bytes)) }
                plan.line(facts.joined(separator: " · "), style: .subheadline, color: RichPalette.inkSoft)
            } else {
                plan.line(String(localized: .RichUI.cardNoPicture), style: .subheadline, color: RichPalette.inkSoft)
            }
        case .fileLines, .sparseLines:
            if let props { plan.file(props, sparse: kind == .sparseLines) }
        case .matches:
            if let props { plan.matches(props, files: page.fileScope) }
        case .output:
            if let props { plan.output(props) }
        case .hint:
            plan.line(props?["text"]?.string, style: .subheadline, color: RichPalette.inkSoft)
        case .state:
            plan.state(props, x: 0, width: width)
        case .facts:
            for fact in visibleFacts(node, title: page.title) {
                plan.fact(fact, stacked: page.category.isAccessibilityCategory)
            }
        case .rows:
            for row in props?["rows"]?.array ?? [] {
                if let fields = row["record"] { plan.row(fields, files: page.fileScope) }
            }
        case .parties:
            if let from = props?["from"]?.string { plan.agent(from) }
            if let room = props?["room"]?.string {
                plan.line(room, x: 28, style: .headline)
            }
            for to in props?["to"]?.array ?? [] {
                if let id = to.string { plan.agent(id, incoming: true) }
            }
            plan.line(props?["note"]?.string, style: .subheadline, color: RichPalette.inkSoft)
        case .fold:
            if let text = props?["text"]?.string {
                plan.fold(text, markdown: props?["markdown"] == .bool(true), path: path, page: page)
            }
        }
        return Self(elements: plan.parts, height: plan.y)
    }

    struct Plan {
        let width: CGFloat
        let metrics = RichTextMeasurer(typography: .tool)
        var parts: [Placement] = []
        var y: CGFloat = 0

        mutating func place(_ element: Element, x: CGFloat = 0, top: CGFloat, width: CGFloat, height: CGFloat) {
            guard width > 0, height > 0 else { return }
            let frame = CGRect(x: x, y: top, width: width, height: height)
            parts.append(Placement(element: element, frame: frame))
            y = max(y, frame.maxY)
        }

        mutating func line(_ value: String?, x: CGFloat = 0, top: CGFloat? = nil, space: CGFloat? = nil,
                           style: OccipitalTextStyle = .body, color: UIColor = RichPalette.ink,
                           alignment: NSTextAlignment = .natural, limit: Int? = nil) {
            guard let value, !value.isEmpty else { return }
            let available = space ?? (width - x)
            guard available > 0 else { return }
            let spec = RichTextSpec(text: value, style: style, maxLines: limit, tone: color,
                                    alignment: alignment, typography: .tool)
            let height = metrics.measure(spec, width: available).height
            place(.text(spec), x: x, top: top ?? next, width: available, height: height)
        }

        var next: CGFloat { y > 0 ? y + RichLayout.gapM : 0 }

        mutating func agent(_ id: String, incoming: Bool = false) {
            let top = next
            if incoming {
                place(.mark(symbol: "arrow.right", tone: .muted), top: top, width: 20, height: 24)
            }
            place(.agent(id), x: 28, top: top, width: width - 28, height: 24)
        }

        mutating func fact(_ fact: Fact, stacked: Bool) {
            let detail = fact.detail
            if stacked {
                line(fact.label, style: .subheadline, color: RichPalette.inkSoft)
                line(fact.text, top: y + RichLayout.gapXS)
                line(detail, top: y + RichLayout.gapXS, style: .monoFootnote, color: RichPalette.inkSoft)
                return
            }
            let top = next
            let left = min(ceil(metrics.tw(fact.label, style: .subheadline)), floor(width * 0.35))
            let x = left + RichLayout.gapM
            // The smaller words stand on the line of the text beside them.
            func beside(_ style: OccipitalTextStyle) -> CGFloat { top + metrics.baseline(.body) - metrics.baseline(style) }
            line(fact.label, top: beside(.subheadline), space: left, style: .subheadline, color: RichPalette.inkSoft)
            let trailing = ceil(metrics.tw(detail, style: .monoFootnote))
            let inline = !detail.isEmpty && metrics.tw(fact.text, style: .body) + x + trailing + RichLayout.gapM <= width
            let space = width - x - (inline ? trailing + RichLayout.gapM : 0)
            line(fact.text, x: x, top: top, space: space)
            if !detail.isEmpty {
                line(detail, x: inline ? width - trailing : x, top: inline ? beside(.monoFootnote) : y + RichLayout.gapXS,
                     style: .monoFootnote, color: RichPalette.inkSoft, alignment: .right)
            }
        }

        mutating func state(_ fields: RichJSON?, x: CGFloat, width: CGFloat, top: CGFloat? = nil) {
            guard let text = fields?["text"]?.string, !text.isEmpty else { return }
            let mark: (String, RichTone)?
            let ended = fields?["delivery"] == .bool(true) ? "shippingbox" : "checkmark.circle"
            switch fields?["kind"]?.string {
            case "running": mark = ("clock", .info)
            case "ended": mark = (ended, .neutral)
            case "accepted": mark = (ended, .success)
            case "failed": mark = ("xmark.circle", .danger)
            default: mark = nil
            }
            let origin = top ?? next
            let indent: CGFloat = mark == nil || width < 40 ? 0 : 22
            if let mark, indent > 0 {
                place(.mark(symbol: mark.0, tone: mark.1), x: x, top: origin, width: 17, height: metrics.l(.subheadline))
            }
            line(text, x: x + indent, top: origin, space: width - indent, style: .subheadline,
                 color: mark?.1.ink ?? RichPalette.inkSoft)
        }

        mutating func row(_ fields: RichJSON, files: ToolPageFileScope?) {
            guard let name = fields["label"]?.string else { return }
            let top = next
            let status = fields["state"]?["record"]
            let detail = fields["detail"]?.string
            let statusText = status?["text"]?.string ?? ""
            let id = fields["open"]?.string
            let spoken = [name, detail, statusText].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
            if let file = files?.file(id: id, line: fields.integer("line")) {
                fileHeader(name, detail: detail, spoken: spoken, file: file) { plan, x, space, top in
                    plan.state(status, x: x, width: space, top: top)
                }
                return
            }
            let end = ceil(metrics.tw(statusText, style: .subheadline)) + 22
            let inline = !statusText.isEmpty && end + RichLayout.gapM + metrics.tw(name, style: .body) <= width
            let available = inline ? width - end - RichLayout.gapM : width
            line(name, top: top, space: available)
            line(detail, top: y + RichLayout.gapXS, space: available, style: .subheadline, color: RichPalette.inkSoft)
            state(status, x: inline ? width - end : 0, width: inline ? end : width, top: inline ? top : y + RichLayout.gapXS)
            if let id, !ToolPageFileScope.isFileID(id) {
                place(.disclosure(id: id, label: spoken), top: top, width: width, height: max(44, y - top))
            }
        }

        mutating func fileHeader(_ title: String, detail: String?, spoken: String, file: ToolPageFile,
                                 trailing: ((inout Self, CGFloat, CGFloat, CGFloat) -> Void)? = nil) {
            let top = next
            let pad: CGFloat = 12
            let words = String(localized: .Pages.pageOpen)
            let pillWidth = min(max(1, width - 2 * pad), ceil(metrics.tw(words, style: .subheadline)) + 2 * pad)
            let pillHeight = max(30, metrics.l(.subheadline) + 10)
            let beside = width - pillWidth - 3 * pad
            let inline = beside >= 72
            let room = inline ? beside : width - 2 * pad
            line(title, x: pad, top: top + 8, space: room, style: .headline)
            line(detail, x: pad, top: y + RichLayout.gapXS, space: room, style: .footnote, color: RichPalette.inkSoft)
            let trailingTop = y + RichLayout.gapXS
            trailing?(&self, pad, room, trailingTop)
            let textHeight = y - top + 8
            let height = inline ? max(44, textHeight, pillHeight + 12) : max(44, textHeight + pillHeight + 8)
            let pill = CGRect(x: width - pad - pillWidth, y: inline ? (height - pillHeight) / 2 : textHeight,
                              width: pillWidth, height: pillHeight)
            place(.fileButton(file, label: "\(words) \(spoken)", pill: pill), top: top, width: width, height: height)
        }

        mutating func fold(_ text: String, markdown: Bool, path: String, page: ToolPageLayout) {
            guard !text.isEmpty else { return }
            let expanded = page.expanded.contains(path)
            let folded: Bool
            if markdown {
                let full = MarkdownProseView.height(markdown: text, width: width, category: page.category)
                let preview = 8 * metrics.l(.body)
                folded = full > preview
                place(.markdown(text), top: 0, width: width, height: expanded ? full : min(preview, full))
            } else {
                let preview = metrics.measure(.init(text: text, style: .body, maxLines: 8, typography: .tool), width: width)
                // At a paragraph break TextKit can leave the next paragraph
                // out entirely rather than truncate the last visible line.
                folded = preview.isTruncated || preview.laidOutGlyphCount < preview.totalGlyphCount
                line(text, limit: expanded ? nil : 8)
            }
            if folded { place(.showAll(path: path, expanded: expanded), top: y, width: width, height: 44) }
        }
    }
}

@MainActor
final class ToolPageBlockView: ToolMeasuredView {
    init(box: CGSize, block: ToolPageBlock, context: ToolComponentContext) {
        super.init(box: box)
        for part in block.elements {
            let view: UIView
            switch part.element {
            case .diff(let diff):
                view = ToolDiffView(box: part.frame.size, diff: diff, scrollByFile: true)
            case .source(let source):
                view = ToolPageSourceView(size: part.frame.size, source: source, openFile: context.openFile)
            case let .fileButton(file, label, pill):
                guard let open = context.openFile else { continue }
                let button = UIButton(type: .system)
                button.accessibilityLabel = label
                let border = UIView(frame: pill)
                border.backgroundColor = AgentPagePalette.UIColors.hairline
                border.layer.cornerRadius = pill.height / 2
                border.isUserInteractionEnabled = false
                let title = UILabel(frame: border.bounds.insetBy(dx: 1, dy: 1))
                title.font = RichTextStyleTable.font(for: .subheadline, typography: .tool)
                title.text = String(localized: .Pages.pageOpen)
                title.textAlignment = .center
                title.textColor = RichPalette.ink
                title.backgroundColor = AgentPagePalette.UIColors.card
                title.layer.cornerRadius = title.bounds.height / 2
                title.layer.masksToBounds = true
                title.isAccessibilityElement = false
                border.addSubview(title)
                button.addSubview(border)
                button.addAction(UIAction { [weak button] _ in if let button { open(file, button) } }, for: .primaryActionTriggered)
                for child in subviews.reversed() {
                    guard child.frame.minY >= part.frame.minY else { break }
                    child.accessibilityElementsHidden = true
                }
                view = button
            case .picture(let file):
                let picture = ToolPagePictureView(file: file)
                context.registerPicture?(picture)
                view = picture
            case .card:
                view = UIView()
                view.backgroundColor = AgentPagePalette.UIColors.card
                view.layer.cornerRadius = AgentCodeBlockScrollView.cornerRadius
                view.layer.cornerCurve = .continuous
                view.isUserInteractionEnabled = false
            case let .open(id, label):
                guard let open = context.itemAction(id: id) else { continue }
                let button = UIButton(type: .system)
                button.contentHorizontalAlignment = .leading
                button.setTitle(label, for: .normal)
                button.addAction(UIAction { _ in open() }, for: .primaryActionTriggered)
                view = button
            case let .copy(words, label):
                let button = UIButton(type: .system)
                button.setImage(UIImage(systemName: "doc.on.doc"), for: .normal)
                button.setPreferredSymbolConfiguration(.init(pointSize: 14), forImageIn: .normal)
                button.tintColor = AgentPagePalette.UIColors.inkSoft
                button.accessibilityLabel = label
                button.addAction(UIAction { [weak button] _ in
                    context.copyText(words)
                    button?.setImage(UIImage(systemName: "checkmark"), for: .normal)
                    button?.accessibilityLabel = String(localized: .RichUI.copiedSaid)
                }, for: .primaryActionTriggered)
                view = button
            case .text(let spec):
                let text = RichTextView(spec: spec)
                text.isAccessibilityElement = true
                text.accessibilityLabel = spec.text
                view = text
            case .markdown(let words):
                let prose = MarkdownProseView(markdown: words)
                prose.clipsToBounds = true
                view = prose
            case let .mark(symbol, tone):
                let image = UIImageView(image: UIImage(systemName: symbol))
                image.tintColor = tone.ink
                image.contentMode = .scaleAspectFit
                image.isAccessibilityElement = false
                view = image
            case let .agent(id, name):
                view = ToolIdentityView(box: part.frame.size, agentID: id, name: name, directory: context.directory)
            case let .showAll(path, expanded):
                let button = UIButton(type: .system)
                button.contentHorizontalAlignment = .leading
                button.setTitle(expanded ? String(localized: .RichUI.showLess) : String(localized: .RichUI.showAll), for: .normal)
                button.addAction(UIAction { _ in context.setExpanded(path, !expanded) }, for: .primaryActionTriggered)
                view = button
            case let .disclosure(id, label):
                // A row's title is still readable when this phone has no route for its id.
                let button = UIButton(type: .system)
                guard let open = context.itemAction(id: id, source: button) else { continue }
                button.accessibilityLabel = label
                button.addAction(UIAction { _ in open() }, for: .primaryActionTriggered)
                for child in subviews.reversed() {
                    guard child.frame.minY >= part.frame.minY else { break }
                    child.accessibilityElementsHidden = true
                }
                let rule = UIView(frame: CGRect(x: 0, y: part.frame.height - 1, width: part.frame.width, height: 1))
                rule.backgroundColor = RichTone.info.ink
                rule.isUserInteractionEnabled = false
                button.addSubview(rule)
                view = button
            }
            view.frame = part.frame
            addSubview(view)
        }
    }
}

/// A tool page asks for its thumbnails only while its View tab is on screen.
/// The result's dimensions reserve the space before the first byte arrives.
@MainActor
final class ToolPagePictureView: UIView {
    typealias Load = @Sendable (String) async throws -> TranscriptAttachmentThumbnailReply
    let file: ToolResultFile
    let preview = UIImageView()
    /// Opens the picture over the whole screen. It's asked only once the
    /// thumbnail is here, which the opening picture grows out of.
    var open: ((ToolPagePictureView) -> Void)?
    private(set) var thumbnail: TranscriptAttachmentThumbnail?
    private let spinner = UIActivityIndicatorView(style: .medium)
    private var task: Task<Void, Never>?

    init(file: ToolResultFile) {
        self.file = file
        super.init(frame: .zero)
        backgroundColor = .secondarySystemFill
        clipsToBounds = true
        // Screenshots reach into their corners, so they are rounded no more than the boxes around them.
        layer.cornerRadius = AgentCodeBlockScrollView.cornerRadius
        preview.contentMode = .scaleAspectFit
        addSubview(preview)
        addSubview(spinner)
        isAccessibilityElement = true
        accessibilityTraits = .image
        accessibilityLabel = String(localized: .RichUI.picture)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
    }

    required init?(coder: NSCoder) { nil }
    deinit { task?.cancel() }

    @objc private func tapped() { _ = accessibilityActivate() }

    override func accessibilityActivate() -> Bool {
        guard thumbnail != nil, let open else { return false }
        open(self)
        return true
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        preview.frame = bounds
        spinner.center = CGPoint(x: bounds.midX, y: bounds.midY)
    }

    func stop() {
        task?.cancel()
        task = nil
        spinner.stopAnimating()
    }

    func show(using load: @escaping Load) {
        guard task == nil, preview.image == nil else { return }
        spinner.startAnimating()
        task = Task { [weak self, file] in
            guard !Task.isCancelled else { return }
            let result = try? await load(file.id)
            guard let self, !Task.isCancelled else { return }
            spinner.stopAnimating()
            guard case .available(let thumbnail) = result, thumbnail.video == nil,
                  let image = UIImage(data: thumbnail.bytes) else {
                preview.contentMode = .center
                preview.tintColor = .secondaryLabel
                preview.image = UIImage(systemName: "photo.badge.exclamationmark")
                accessibilityLabel = String(localized: .RichUI.pictureUnavailable)
                return
            }
            self.thumbnail = thumbnail
            preview.image = image
            if open != nil { accessibilityTraits = [.image, .button] }
        }
    }
}
