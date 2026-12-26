import UIKit

extension RichTone {
    /// The tones in marker order, matching `RichReplyMarkdown`'s tone
    /// markers. Defined here (rather than beside the enum) because the
    /// markers belong to the reply layer, not the component catalogue.
    static var ordered: [RichTone] {
        [.neutral, .info, .success, .warning, .danger, .muted]
    }
}

extension RichJSON {
    /// A JSON number as an integer, for node fields the tree writes
    /// numerically (heading levels, list starts). Nil for anything else.
    var numberValue: Int? {
        if case .number(let text) = self { return Int(text) }
        return nil
    }
}

/// Renders one inline chip to the image a prose attachment shows. The chip
/// is the reply component view at its measured box, so an inline badge reads
/// exactly like the same badge drawn as a block.
@MainActor
enum RichChipImage {
    static func toolRowImage(_ attachment: RichInlineAttachment) -> UIImage? {
        let box = attachment.box.size
        guard ["Elapsed", "Agent", "Model"].contains(attachment.node["c"]?.string ?? ""),
              box.width > 0, box.height > 0, box.width <= 2048, box.height <= 2048,
              let view = RichComponentViews.makeTool(node: attachment.node, box: attachment.box, context: .init()) else { return nil }
        view.overrideUserInterfaceStyle = UITraitCollection.current.userInterfaceStyle
        view.layoutIfNeeded()
        return UIGraphicsImageRenderer(size: box).image { view.layer.render(in: $0.cgContext) }
    }

    static func image(
        component: RichComponent, box: CGSize, state: RichComponentState,
        typography: RichTextTypography = .reply
    ) -> UIImage? {
        // A nonsense box would allocate a nonsense bitmap, so it refuses
        // the image so the prose builder can use the block's text form.
        guard box.width > 0, box.height > 0, box.width <= 2048, box.height <= 2048 else { return nil }
        let view = RichComponentViews.make(component, box: box, state: state, typography: typography)
        view.overrideUserInterfaceStyle = UITraitCollection.current.userInterfaceStyle
        view.frame = CGRect(origin: .zero, size: box)
        view.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        return UIGraphicsImageRenderer(size: box, format: format).image { context in
            // Appearance changes rebuild inline images before these temporary
            // views join a window. drawHierarchy can return transparent pixels
            // there; rendering their laid-out layers does not need a window.
            view.layer.render(in: context.cgContext)
        }
    }
}

/// One measurer for prepared and live prose. Stored trees use a detached
/// scratch view; word ticks can measure their resident text view, retaining
/// its laid-out prefix instead of doing the same TextKit work twice. Both
/// views use the same class, insets, string and width before drawing.
@MainActor
enum RichProseScratch {
    private static let scratch = SelectableMarkdownTextView()
    private static let toolRowScratch = SelectableMarkdownTextView()

    static func measureToolRow(_ string: NSAttributedString, width: CGFloat, maxLines: Int) -> CGFloat {
        guard width > 0, string.length > 0 else { return 0 }
        toolRowScratch.textContainer.maximumNumberOfLines = maxLines
        toolRowScratch.textContainer.lineBreakMode = .byTruncatingTail
        toolRowScratch.setLinkedText(string)
        return toolRowScratch.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
    }

    static func measure(_ string: NSAttributedString, width: CGFloat, retention: AgentProseCache.Retention = .retained,
                        in liveView: SelectableMarkdownTextView? = nil) -> CGFloat {
        guard width > 0, string.length > 0 else { return 0 }
        let view = liveView ?? scratch
        view.setLinkedText(string, retention: retention)
        return view.sizeThatFits(
            CGSize(width: width, height: .greatestFiniteMagnitude)).height
    }
}
