import UIKit

/// What a message says below its bubble while its computer has it and its Fonso doesn't.
@MainActor
final class HeldSendStatusView: UIView {
    private let presentation: HeldSendPresentation
    private let label = UILabel()
    private let button = UIButton(type: .system)
    private var measuredHeight: NSLayoutConstraint!
    private static let font = UIFont.systemFont(ofSize: 13)
    private static let actionHeight: CGFloat = 30
    private static let gap: CGFloat = 4

    init(presentation: HeldSendPresentation, sendAgain: @escaping (UIView) -> Void) {
        self.presentation = presentation
        super.init(frame: .zero)
        label.text = presentation.text
        label.font = Self.font
        label.textAlignment = .right
        label.numberOfLines = 0
        label.textColor = presentation.isStopped ? .systemRed : AgentPagePalette.UIColors.inkSoft
        addSubview(label)
        if presentation.canSendAgain {
            button.setTitle(String(localized: .Chat.offerSendAgain), for: .normal)
            button.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
            button.tintColor = .systemRed
            button.accessibilityIdentifier = "held-send-again"
            button.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                sendAgain(self)
            }, for: .touchUpInside)
            addSubview(button)
        }
        measuredHeight = heightAnchor.constraint(equalToConstant: 0)
        measuredHeight.isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    static func height(for presentation: HeldSendPresentation, width: CGFloat) -> CGFloat {
        guard width > 0 else { return 0 }
        let textHeight = ceil((presentation.text as NSString).boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font], context: nil).height)
        return (presentation.text.isEmpty ? 0 : textHeight)
            + (presentation.canSendAgain ? (presentation.text.isEmpty ? 0 : gap) + actionHeight : 0)
    }

    func setWidth(_ width: CGFloat) {
        measuredHeight.constant = Self.height(for: presentation, width: width)
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let textHeight = Self.height(for: presentation, width: bounds.width)
            - (presentation.canSendAgain ? (presentation.text.isEmpty ? 0 : Self.gap) + Self.actionHeight : 0)
        label.frame = CGRect(x: 0, y: 0, width: bounds.width, height: textHeight)
        if presentation.canSendAgain {
            let width = min(bounds.width, ceil(button.sizeThatFits(bounds.size).width))
            button.frame = CGRect(x: bounds.width - width, y: textHeight + (presentation.text.isEmpty ? 0 : Self.gap),
                                  width: width, height: Self.actionHeight)
        }
    }
}
