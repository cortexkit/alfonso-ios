import UIKit

final class ApprovalIconRow: UIView {
    private let icon: UIView
    private let content: UIView
    private let width: CGFloat
    private let gap: CGFloat
    private let iconHeight: CGFloat
    private let centered: Bool
    private let fitIcon: Bool

    init(_ icon: UIView, content: UIView, width: CGFloat, gap: CGFloat, iconHeight: CGFloat? = nil,
         centered: Bool = false, fitIcon: Bool = false) {
        self.icon = icon
        self.content = content
        self.width = width
        self.gap = gap
        self.iconHeight = iconHeight ?? width
        self.centered = centered
        self.fitIcon = fitIcon
        super.init(frame: .zero)
        addSubview(icon)
        addSubview(content)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let fitted = content.sizeThatFits(CGSize(width: max(0, size.width - width - gap), height: size.height))
        return CGSize(width: width + gap + fitted.width, height: max(iconHeight, fitted.height))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let available = max(0, bounds.width - width - gap)
        let fit = content.sizeThatFits(CGSize(width: available, height: CGFloat.greatestFiniteMagnitude))
        let symbol = fitIcon ? icon.sizeThatFits(CGSize(width: width, height: iconHeight)) : CGSize(width: width, height: iconHeight)
        icon.frame = CGRect(x: (width - symbol.width) / 2, y: (centered || fitIcon) ? (bounds.height - symbol.height) / 2 : 0,
                            width: symbol.width, height: symbol.height)
        content.frame = CGRect(x: width + gap, y: centered ? (bounds.height - fit.height) / 2 : 0,
                               width: content is UILabel ? min(available, fit.width) : available, height: fit.height)
    }
}
