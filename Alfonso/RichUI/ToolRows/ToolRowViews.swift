import UIKit

/// Shared leaves use the app's text and palette inside the prepared box.
@MainActor
final class ToolRowLeafView: ToolMeasuredView {
    private let measured: ToolRowNode
    private(set) var progressFraction: CGFloat = 0

    init(measured: ToolRowNode, profile: OccipitalToolTemplateProfile = .row, isStatusContent: Bool = false) {
        self.measured = measured
        super.init(box: measured.box.size)
        let node = measured.node, props = node["p"]
        let name = node["c"]?.string
        let tone = props?["tone"]?.string.flatMap(RichTone.init(rawValue:)) ?? (name == "Progress" ? .info : .neutral)
        accessibilityIdentifier = "tool-row-" + (name ?? "unknown")

        func text(_ value: String, style: OccipitalTextStyle, y: CGFloat, height: CGFloat? = nil,
                  lines: Int? = 1, color: UIColor = RichPalette.inkSoft, inset: CGFloat = 0,
                  alignment: NSTextAlignment = .natural) {
            let view = RichTextView(spec: .init(text: value, style: style, maxLines: lines, tone: color,
                                               alignment: alignment, typography: .tool))
            // The transcript row speaks as one button. On the page these
            // drawn glyphs have no enclosing label to read them aloud.
            if profile == .page, !value.isEmpty {
                view.isAccessibilityElement = true
                view.accessibilityLabel = value
                view.accessibilityTraits = .staticText
            }
            view.frame = CGRect(x: inset, y: y, width: max(0, bounds.width - inset * 2),
                                height: height ?? RichLayout.lineHeight(style, typography: .tool))
            addSubview(view)
        }
        switch name {
        case "TextContent":
            let style = Self.textContentStyle(props)
            let cap = Int(Self.scalar(props?["maxLines"]) ?? "24") ?? 24
            text(props?["text"]?.string ?? "", style: style, y: 0, height: bounds.height,
                 lines: profile == .page ? nil : min(cap, measured.visibleLines ?? cap))
        case "ToolText":
            let toolText = ToolText(props: props)
            text(toolText.text, style: toolText.style, y: 0, height: bounds.height,
                 lines: profile == .page ? nil : toolText.cappedLines(measured.visibleLines),
                 color: toolText.tone.ink, alignment: isStatusContent ? .right : .natural)
        case "InlineCode":
            backgroundColor = RichPalette.bubble; layer.cornerRadius = 4
            text(RichLayout.clip(props?["code"]?.string ?? "", 256), style: .monoFootnote,
                 y: RichLayout.chipPadV, inset: RichLayout.chipPadH)
        case "Stat":
            text(props?["label"]?.string ?? "", style: .footnote, y: 0)
            let valueY = RichLayout.lineHeight(.footnote) + RichLayout.gapXS
            text(Self.scalar(props?["value"]) ?? "", style: .title2, y: valueY, color: tone.ink)
            if let caption = props?["caption"]?.string {
                text(caption, style: .caption1, y: valueY + RichLayout.lineHeight(.title2) + RichLayout.gapXS,
                     color: RichPalette.inkFaint)
            }
        case "Progress":
            if let label = props?["label"]?.string { text(label, style: .footnote, y: 0) }
            let y = props?["label"] == nil ? 0 : RichLayout.lineHeight(.footnote) + RichLayout.gapXS
            let track = UIView(frame: CGRect(x: 0, y: y, width: bounds.width, height: max(0, bounds.height - y)))
            track.backgroundColor = RichPalette.hairline; track.layer.cornerRadius = track.bounds.height / 2
            track.clipsToBounds = true
            progressFraction = CGFloat(min(100, max(0, Double(Self.scalar(props?["value"]) ?? "") ?? 0))) / 100
            let fill = UIView(frame: CGRect(x: 0, y: 0, width: track.bounds.width * progressFraction, height: track.bounds.height))
            fill.backgroundColor = tone.ink
            track.addSubview(fill); addSubview(track)
        case "Divider":
            let rule = UIView(frame: CGRect(x: 0, y: RichLayout.gapM, width: bounds.width,
                                           height: max(0, bounds.height - RichLayout.gapM * 2)))
            rule.backgroundColor = RichPalette.hairline; addSubview(rule)
        default: break
        }
    }

    nonisolated static func textContentStyle(_ props: RichJSON?) -> OccipitalTextStyle {
        switch props?["size"]?.string {
        case "small": .footnote
        case "large": .title3
        default: .body
        }
    }

    nonisolated static func scalar(_ value: RichJSON?) -> String? {
        switch value {
        case .number(let text)?, .string(let text)?: return text
        default: return value?["number"]?.string
        }
    }
}

@MainActor
final class ToolRowProseView: ToolMeasuredView {
    private let body: RichProseView
    private let hasNativeAttachments: Bool
    let hasShellItems: Bool
    private var ticker: Task<Void, Never>?

    init(prose: ToolRowProse, box: CGSize, context: ToolComponentContext = .init(), alignsToTrailingEdge: Bool = false) {
        let itemAction: ((String, UIView) -> (() -> Void)?)?
        if context.profile == .page {
            itemAction = { id, source in context.itemAction(id: id, source: source) }
        } else {
            itemAction = nil
        }
        body = RichProseView(section: prose.section, width: box.width, maxLines: prose.maxLines,
                             itemAction: itemAction)
        hasShellItems = prose.section.parts.contains { part in
            guard case .text(let text) = part else { return false }
            return text.attachments.contains { attachment in
                guard case .openItem(let id, _) = ToolTemplateComponent(node: attachment.node) else { return false }
                return ToolComponentContext.shellTaskID(id) != nil
            }
        }
        hasNativeAttachments = prose.section.parts.contains { part in
            guard case .text(let text) = part else { return false }
            return text.attachments.contains { ["Elapsed", "Agent", "Model"].contains($0.node["c"]?.string ?? "") }
        }
        super.init(box: box)
        body.frame = bounds; addSubview(body)
        if alignsToTrailingEdge {
            for case let text as SelectableMarkdownTextView in body.subviews { text.textAlignment = .right }
        }
    }

    deinit { ticker?.cancel() }

    func refreshItemLinks() { body.refreshItemLinks() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        ticker?.cancel(); ticker = nil
        guard window != nil, hasNativeAttachments else { return }
        // Native inline images keep their fixed attachment boxes while clocks
        // tick and the app resolves agent names and portraits.
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                self?.body.refreshInlineImages()
            }
        }
    }
}

@MainActor
final class ToolCodeBlockView: ToolMeasuredView {
    private nonisolated static func captionHeight(_ language: String?, width: CGFloat) -> CGFloat {
        guard let language, !language.isEmpty else { return 0 }
        return RichTextMeasurer().t(language, style: .caption1, width: max(0, width - 2 * RichLayout.codePad), maxLines: nil)
    }

    nonisolated static func height(code: String, language: String?, width: CGFloat) -> CGFloat {
        let caption = captionHeight(language, width: width)
        return 2 * RichLayout.codePad + CGFloat(ToolPageSource.lines(code).count) * RichLayout.lineHeight(.mono)
            + (caption > 0 ? caption + RichLayout.gapXS : 0)
    }

    init(box: CGSize, code: String, language: String?) {
        super.init(box: box)
        accessibilityIdentifier = "tool-page-CodeBlock"
        backgroundColor = RichPalette.bubble
        layer.cornerRadius = AgentCodeBlockScrollView.cornerRadius

        let pad = RichLayout.codePad
        let innerWidth = max(0, box.width - 2 * pad)
        var y = pad
        let caption = Self.captionHeight(language, width: box.width)
        if let language, caption > 0 {
            let view = RichTextView(spec: .init(text: language, style: .caption1, tone: RichPalette.inkSoft))
            view.frame = CGRect(x: pad, y: y, width: innerWidth, height: caption)
            view.isAccessibilityElement = true
            view.accessibilityLabel = language
            addSubview(view)
            y = view.frame.maxY + RichLayout.gapXS
        }
        // Source and code blocks share one horizontal scroller, not a view and
        // a TextKit stack for every line of a long file.
        let body = ToolPageSource(ToolPageSource.lines(code))
        let scroll = ToolPageSourceView(size: CGSize(width: box.width, height: body.height - 2 * pad),
                                        source: body, insideCodeBlock: true)
        scroll.frame.origin.y = y
        addSubview(scroll)
    }
}
