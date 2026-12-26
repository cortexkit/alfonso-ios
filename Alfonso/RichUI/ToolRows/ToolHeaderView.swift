import UIKit

enum ToolIcon: String, CaseIterable {
    case edit, terminal, file, search, message, question, globe, window, agent, task, tool, room
    case checklist, worker, reader, stamp, memory

    var symbol: String {
        switch self {
        case .edit: "pencil"
        case .terminal: "terminal"
        case .file: "doc.text"
        case .search: "magnifyingglass"
        case .message: "bubble.left"
        case .question: "questionmark.bubble"
        case .globe: "globe"
        case .window: "rectangle.on.rectangle"
        case .agent: "person.crop.circle"
        case .task: "checklist"
        case .tool: "wrench.and.screwdriver"
        case .room: "bubble.left.and.bubble.right"
        case .checklist: "list.bullet.clipboard"
        case .worker: "person.2"
        case .reader: "book"
        case .stamp: "checkmark.seal"
        case .memory: "brain"
        }
    }
}

struct ToolHeaderLayout: Equatable, Sendable {
    let icon: CGRect
    let title: CGRect
    let subtitle: CGRect
    let slot: CGRect
    let titleText: String

    init(size: CGSize, slot slotSize: CGSize, props: RichJSON?) {
        func line(x: CGFloat, width: CGFloat, height: CGFloat) -> CGRect {
            CGRect(x: x, y: (size.height - height) / 2, width: width, height: height)
        }
        // The Slot keeps its library width even when the other pieces have
        // no room. The subtitle's cap is based on the width after the icon.
        let slotWidth = min(size.width, slotSize.width)
        slot = line(x: size.width - slotWidth, width: slotWidth, height: slotSize.height)
        let iconSide = RichLayout.lineHeight(.body, typography: .tool)
        icon = line(x: 0, width: iconSide, height: iconSide)
        let textStart = min(slot.minX, iconSide + RichLayout.gapS)
        let remainder = slot.minX - textStart
        let measurer = RichTextMeasurer(typography: .tool)
        let subtitleWidth = min(remainder * 0.4, measurer.tw(Self.subtitleText(props), style: .footnote))
        let text = RichLayout.clip(props?["title"]?.string ?? "", RichLayout.clipTitle)
        let titleBudget = remainder - subtitleWidth
        let gap = !text.isEmpty && subtitleWidth > 0 && titleBudget > RichLayout.gapS ? RichLayout.gapS : 0
        let titleLimit = titleBudget - gap
        titleText = props?["truncate"]?.string == "middle"
            ? Self.middleEllipsis(text, width: titleLimit, measurer: measurer) : text
        let titleWidth = min(titleLimit, measurer.tw(titleText, style: .headline))
        title = line(x: textStart, width: titleWidth, height: RichLayout.lineHeight(.headline, typography: .tool))
        // Keep the full truncation width for TextKit, but start the subtitle
        // after the visible title rather than after any unused title space.
        let drawnWidth = subtitleWidth > 0 && titleWidth == titleLimit && titleWidth > 0
            ? min(titleWidth, measurer.measure(.init(text: titleText, style: .headline, maxLines: 1, typography: .tool),
                                             width: titleWidth).width)
            : titleWidth
        subtitle = line(x: textStart + drawnWidth + (drawnWidth > 0 ? gap : 0),
                        width: subtitleWidth, height: RichLayout.lineHeight(.footnote))
    }

    static func subtitleText(_ props: RichJSON?) -> String {
        RichLayout.clip(props?["subtitle"]?.string ?? "", RichLayout.clipTitle)
    }

    /// Fit an explicit ellipsis so the one-line view keeps both ends of the
    /// title. Cut at Character boundaries to keep composed characters intact.
    private static func middleEllipsis(_ text: String, width: CGFloat, measurer: RichTextMeasurer) -> String {
        guard measurer.tw(text, style: .headline) > width else { return text }
        guard measurer.tw("…", style: .headline) <= width else { return "" }
        var low = 0, high = text.count - 1
        var fitted = "…"
        while low <= high {
            let count = (low + high) / 2
            let candidate = String(text.prefix((count + 1) / 2)) + "…" + String(text.suffix(count / 2))
            if measurer.tw(candidate, style: .headline) <= width {
                fitted = candidate
                low = count + 1
            } else {
                high = count - 1
            }
        }
        return fitted
    }
}

@MainActor
final class ToolHeaderView: ToolMeasuredView {
    private let image = UIImageView()
    private let titleView: RichTextView
    private let spokenText: [String]

    static func spokenText(_ props: RichJSON?) -> [String] {
        [props?["title"]?.string, props?["subtitle"]?.string].compactMap { $0 }.filter { !$0.isEmpty }
    }

    init(measured: ToolRowNode, layout: ToolHeaderLayout, content: UIView) {
        let props = measured.node["p"]
        spokenText = Self.spokenText(props)
        titleView = RichTextView(spec: .init(text: layout.titleText, style: .headline, maxLines: 1,
                                           tone: RichPalette.ink, alignment: .left, typography: .tool))
        super.init(box: measured.box.size)
        accessibilityIdentifier = "tool-row-ToolHeader"

        let icon = ToolIcon(rawValue: props?["icon"]?.string ?? "") ?? .tool
        let configuration = UIImage.SymbolConfiguration(pointSize: RichTextTypography.tool.bodyPointSize,
                                                        weight: .regular, scale: .medium)
        image.image = UIImage(systemName: icon.symbol, withConfiguration: configuration)
        image.contentMode = .scaleAspectFit
        image.frame = layout.icon
        // Keep the whole icon or none of it when the Slot leaves too little room.
        image.isHidden = layout.slot.minX < layout.icon.maxX
        addSubview(image)

        titleView.frame = layout.title
        titleView.isAccessibilityElement = true
        titleView.accessibilityTraits = .header
        addSubview(titleView)

        let subtitle = RichTextView(spec: .init(text: ToolHeaderLayout.subtitleText(props), style: .footnote,
                                               maxLines: 1, tone: RichPalette.inkSoft, alignment: .left))
        subtitle.frame = layout.subtitle
        addSubview(subtitle)
        addSubview(content)
        updateFailed(props?["failed"] == .bool(true))
    }

    func updateFailed(_ failed: Bool) {
        image.tintColor = failed ? RichTone.danger.ink : AgentPagePalette.UIColors.inkSoft
        titleView.accessibilityLabel = (spokenText + (failed ? ["failed"] : [])).joined(separator: " ")
    }
}

@MainActor
final class ToolCardHeaderView: ToolMeasuredView {
    init(box: CGSize, title: String, subtitle: String?) {
        super.init(box: box)
        accessibilityIdentifier = "tool-page-CardHeader"
        isAccessibilityElement = true
        accessibilityTraits = .header
        accessibilityLabel = [title, subtitle].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")

        let titleSpec = RichTextSpec(text: title, style: .title3, maxLines: 2, tone: RichPalette.ink)
        let titleView = RichTextView(spec: titleSpec)
        titleView.frame = bounds
        addSubview(titleView)
        guard let subtitle else { return }

        // Occipital measures the whole box. Use the same text measurer that
        // supplies its font metrics to find where the subtitle starts.
        let titleHeight = RichTextMeasurer().measure(titleSpec, width: box.width).height
        titleView.frame.size.height = min(titleHeight, box.height)
        let y = titleView.frame.maxY + RichLayout.gapXS
        let subtitleView = RichTextView(spec: .init(text: subtitle, style: .subheadline, maxLines: 2, tone: RichPalette.inkSoft))
        subtitleView.frame = CGRect(x: 0, y: y, width: box.width, height: max(0, box.height - y))
        addSubview(subtitleView)
    }
}
