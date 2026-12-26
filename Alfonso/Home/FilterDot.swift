import UIKit

/// The small dot on the filter's button while a filter hides Fonsos. Without it
/// nothing on the page would say why some of them are missing.
final class FilterDot: UIView {
    private static let side: CGFloat = 9
    /// How far the dot stays inside the button's top and trailing edges, so that
    /// the round end of the button's glass still holds all of it.
    private static let inset: CGFloat = 6

    init() {
        super.init(frame: .zero)
        backgroundColor = AgentPagePalette.UIColors.amber
        layer.cornerRadius = Self.side / 2
        isUserInteractionEnabled = false
        isHidden = true
    }

    required init?(coder: NSCoder) { nil }

    /// Shows or hides the dot, and has VoiceOver say "Filter, on".
    func show(_ isOn: Bool, on button: UIButton) {
        isHidden = !isOn || button.isHidden
        button.accessibilityValue = isOn ? "on" : nil
    }

    /// Puts the dot on the corner of a button, whose frame is in the dot's superview.
    func place(onButtonAt frame: CGRect) {
        self.frame = CGRect(x: frame.maxX - Self.side - Self.inset, y: frame.minY + Self.inset, width: Self.side, height: Self.side)
    }
}
