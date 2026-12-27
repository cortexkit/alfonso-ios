import UIKit

/// The reason that a computer gives, in the middle of a page that has one sentence there: an empty chat, or a call that couldn't
/// start. It scrolls when a large text size makes it taller than its place.
@MainActor
final class CenteredReasonView: UIScrollView {
    struct Content: Equatable {
        let trouble: Trouble
        /// What stands above the reason, such as the sign and the title of an empty chat, or what became of the call.
        var symbol: String?
        var title: String?
        var titleStyle = UIFont.TextStyle.headline
        var titleColor = UIColor.label
        var style = UIFont.TextStyle.subheadline
        var color = UIColor.secondaryLabel
    }

    private(set) var content: Content?
    /// Opens a place of the app where the person can do something about it. Without it the reason has no button for a step.
    var openPlace: ((TroublePlace) -> Void)?
    /// The empty space on each side of the words.
    var inset = NSDirectionalEdgeInsets(top: 16, leading: 24, bottom: 16, trailing: 24)

    private var drawn: (content: Content, width: CGFloat, category: UIContentSizeCategory, size: CGSize)?
    private var box: UIView?

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentInsetAdjustmentBehavior = .never
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in view.setNeedsLayout() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Keeps the views while the content is the same: the page calls this on every redraw, and new ones would move VoiceOver away.
    func show(_ content: Content) {
        guard content != self.content else { return }
        self.content = content
        contentOffset = .zero
        setNeedsLayout()
    }

    /// How tall the words are at this width, with the space above and below them.
    func height(width: CGFloat) -> CGFloat {
        guard let content else { return 0 }
        return Self.box(content, width: textWidth(in: width), category: traitCollection.preferredContentSizeCategory, open: nil).size.height
            + inset.top + inset.bottom
    }

    private func textWidth(in width: CGFloat) -> CGFloat { max(1, width - inset.leading - inset.trailing) }

    private static func box(_ content: Content, width: CGFloat, category: UIContentSizeCategory,
                            open: ((TroublePlace) -> Void)?) -> MenuBox {
        var parts: [MenuBox] = []
        if let symbol = content.symbol { parts.append(.icon(symbol, size: 40, color: content.color)) }
        if let title = content.title {
            parts.append(.text(title, PaperText.font(content.titleStyle, category: category, weight: .semibold), content.titleColor,
                               width: width, alignment: .center))
        }
        parts.append(TroubleView.box(content.trouble, look: .line(content.style, content.color, isCentered: true), width: width,
                                     category: category, open: open))
        return .column(parts, gap: 8, centered: true, width: width)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let content, bounds.width > 0 else { return }
        let width = textWidth(in: bounds.width), category = traitCollection.preferredContentSizeCategory
        if drawn?.content != content || drawn?.width != width || drawn?.category != category {
            let open: ((TroublePlace) -> Void)? = openPlace == nil ? nil : { [weak self] place in self?.openPlace?(place) }
            let made = Self.box(content, width: width, category: category, open: open)
            box?.removeFromSuperview()
            let view = made.make()
            addSubview(view)
            box = view
            drawn = (content, width, category, made.size)
        }
        guard let box, let size = drawn?.size else { return }
        // In the middle of the whole place, and below its safe area when there's no room for that.
        let top = max((bounds.height - size.height) / 2, safeAreaInsets.top + inset.top)
        box.frame = CGRect(origin: CGPoint(x: inset.leading, y: top), size: size)
        let needed = CGSize(width: bounds.width, height: max(bounds.height, top + size.height + inset.bottom))
        if contentSize != needed { contentSize = needed }
    }
}
