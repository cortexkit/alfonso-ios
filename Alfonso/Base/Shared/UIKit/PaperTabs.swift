import UIKit

/// The switch between the parts of a page: equal segments on a recessed track, with the chosen one raised.
@MainActor
package final class PaperTabs: UIView {
    private static let fill = UIColor(light: UIColor(red: 0.865, green: 0.853, blue: 0.828, alpha: 1),
                                      dark: UIColor(red: 0.255, green: 0.245, blue: 0.234, alpha: 1))
    package let buttons: [UIButton]
    private let titles: [String]
    private let track = PaperSurface(style: .init(radius: 22, fill: fill, border: .init(width: 0, color: .clear), shadow: nil))

    package init(_ titles: [String], select: @escaping (Int) -> Void) {
        self.titles = titles
        buttons = titles.map { _ in UIButton(type: .custom) }
        super.init(frame: .zero)
        addSubview(track)
        for (index, button) in buttons.enumerated() {
            button.setTitle(titles[index], for: .normal)
            button.setTitleColor(PaperPalette.ink, for: .normal)
            button.titleLabel?.adjustsFontSizeToFitWidth = true
            button.titleLabel?.minimumScaleFactor = 0.6
            button.titleLabel?.textAlignment = .center
            button.addAction(UIAction { _ in select(index) }, for: .touchUpInside)
            addSubview(button)
        }
        accessibilityElements = buttons
    }

    package required init?(coder: NSCoder) { nil }

    /// Returns the height the tabs need at this width.
    package func configure(selected: Int, font: UIFont, width: CGFloat) -> CGFloat {
        for (index, button) in buttons.enumerated() {
            button.titleLabel?.font = font
            button.backgroundColor = index == selected ? PaperPalette.card : .clear
            button.accessibilityTraits = index == selected ? [.button, .selected] : .button
        }
        setNeedsLayout()
        return max(40, titles.map {
            MenuBox.text($0, font, PaperPalette.ink, width: width / CGFloat(titles.count) - 8).size.height + 8
        }.max() ?? 40)
    }

    package override func layoutSubviews() {
        super.layoutSubviews()
        track.frame = bounds
        let segment = (bounds.width - 4) / CGFloat(max(1, buttons.count))
        for (index, button) in buttons.enumerated() {
            button.frame = CGRect(x: 2 + segment * CGFloat(index), y: 2, width: segment, height: bounds.height - 4)
            button.layer.cornerRadius = min(22, (bounds.height - 4) / 2)
        }
    }
}
